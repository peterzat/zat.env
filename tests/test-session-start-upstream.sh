#!/usr/bin/env bash
set -uo pipefail

# Tests for hooks/session-start-upstream.sh, against local remotes in a temp dir.
#
# Covers:
#   - behind and diverged clones get a systemMessage for the user and
#     additionalContext for Claude, with singular and plural counts
#   - silence: not a repo, up to date, only ahead, no upstream, detached HEAD,
#     zat.fetchOnStart false (which also skips the fetch), a failed fetch
#   - the fetch writes no FETCH_HEAD and runs none of the repo's git hooks
#   - a remote that never answers is cut off at the hook's bound
#   - BatchMode is added to core.sshCommand and GIT_SSH_COMMAND, not
#     substituted for them
#   - with no payload, the hook works from its own directory

REPO_DIR="$(cd "$(dirname "$0")/.." && pwd)"
HOOK="${REPO_DIR}/hooks/session-start-upstream.sh"

FAILS=0
TOTAL=0
pass() { TOTAL=$((TOTAL + 1)); printf '  ok   %s\n' "$1"; }
fail() { TOTAL=$((TOTAL + 1)); FAILS=$((FAILS + 1)); printf '  FAIL %s\n' "$1"; }

T="$(mktemp -d)"
trap 'rm -rf "${T}"' EXIT

# Keep the user's git config out: a global core.hooksPath, sshCommand, or
# alias would change what the hook sees.
export HOME="${T}/home"
mkdir -p "${HOME}"
export GIT_CONFIG_NOSYSTEM=1
export GIT_AUTHOR_NAME=test GIT_AUTHOR_EMAIL=test@example.invalid
export GIT_COMMITTER_NAME=test GIT_COMMITTER_EMAIL=test@example.invalid
unset GIT_SSH_COMMAND GIT_SSH GIT_DIR GIT_WORK_TREE

# new_pair <name>: an upstream repo <name>-up with one commit, and a clone
# <name> tracking its main. Prints the clone's path.
new_pair() {
  git init -q -b main "${T}/$1-up"
  git -C "${T}/$1-up" commit -q --allow-empty -m base
  git clone -q "${T}/$1-up" "${T}/$1"
  printf '%s' "${T}/$1"
}

# upstream_commits <name> <n>: add n commits to <name>-up.
upstream_commits() {
  local i
  for ((i = 0; i < $2; i++)); do
    git -C "${T}/$1-up" commit -q --allow-empty -m "up ${i}"
  done
}

# run_hook <dir>: feed a startup payload for <dir>; sets OUT and RC.
run_hook() {
  local payload
  payload=$(jq -nc --arg d "$1" '{hook_event_name:"SessionStart", source:"startup", cwd:$d}')
  OUT=$(printf '%s' "${payload}" | bash "${HOOK}" 2>&1)
  RC=$?
}

# expect_silent <label>: the last run printed nothing and exited 0.
expect_silent() {
  if [[ ${RC} -eq 0 && -z "${OUT}" ]]; then pass "$1"; else fail "$1 (exit ${RC}, output: ${OUT})"; fi
}

# expect_warning <user-message-substring> <label>: the last run printed one
# JSON object with that systemMessage and the SessionStart context.
expect_warning() {
  local msg ctx event
  msg=$(jq -r '.systemMessage // empty' <<< "${OUT}" 2>/dev/null)
  ctx=$(jq -r '.hookSpecificOutput.additionalContext // empty' <<< "${OUT}" 2>/dev/null)
  event=$(jq -r '.hookSpecificOutput.hookEventName // empty' <<< "${OUT}" 2>/dev/null)
  if [[ ${RC} -eq 0 && "${msg}" == *"$1"* && "${event}" == "SessionStart" \
        && "${ctx}" == *"Do not pull, merge, or rebase unless the user asks."* ]]; then
    pass "$2"
  else
    fail "$2 (exit ${RC}, output: ${OUT})"
  fi
}

echo "==> Warnings"

c=$(new_pair behind)
upstream_commits behind 2
run_hook "${c}"
expect_warning "This clone is 2 commits behind origin/main. Pull before working." \
  "behind: user is told the count and the upstream"
ctx=$(jq -r '.hookSpecificOutput.additionalContext' <<< "${OUT}" 2>/dev/null)
if [[ "${ctx}" == *"branch main was 2 commits behind its upstream origin/main"* ]]; then
  pass "behind: Claude gets the state"
else
  fail "behind: Claude gets the state (context: ${ctx})"
fi
if [[ ! -e "${c}/.git/FETCH_HEAD" ]]; then
  pass "fetch writes no FETCH_HEAD (a pull in another terminal reads it)"
else
  fail "fetch writes no FETCH_HEAD (a pull in another terminal reads it)"
fi
if [[ "$(jq -s 'length' <<< "${OUT}" 2>/dev/null)" == "1" ]]; then
  pass "output is exactly one JSON object"
else
  fail "output is exactly one JSON object (output: ${OUT})"
fi

c=$(new_pair one)
upstream_commits one 1
run_hook "${c}"
expect_warning "This clone is 1 commit behind origin/main." "behind by one: singular"

c=$(new_pair diverged)
upstream_commits diverged 2
git -C "${c}" commit -q --allow-empty -m local
run_hook "${c}"
expect_warning "This clone has diverged from origin/main: 1 ahead, 2 behind. Reconcile before working." \
  "diverged: user is told both counts"

c=$(new_pair nopayload)
upstream_commits nopayload 1
OUT=$(cd "${c}" && bash "${HOOK}" < /dev/null 2>&1); RC=$?
expect_warning "1 commit behind origin/main" "no payload: works from the hook's own directory"

echo ""
echo "==> Silence"

mkdir -p "${T}/plain"
run_hook "${T}/plain"
expect_silent "not a git work tree"

run_hook "${T}/does-not-exist"
expect_silent "payload cwd that does not exist"

c=$(new_pair current)
run_hook "${c}"
expect_silent "up to date"

c=$(new_pair ahead)
git -C "${c}" commit -q --allow-empty -m local
run_hook "${c}"
expect_silent "only ahead"

c=$(new_pair noupstream)
upstream_commits noupstream 1
git -C "${c}" checkout -q -b topic
run_hook "${c}"
expect_silent "branch with no upstream"

c=$(new_pair detached)
upstream_commits detached 1
git -C "${c}" checkout -q --detach
run_hook "${c}"
expect_silent "detached HEAD"

c=$(new_pair optout)
upstream_commits optout 2
git -C "${c}" config zat.fetchOnStart false
before=$(git -C "${c}" rev-parse origin/main)
run_hook "${c}"
expect_silent "zat.fetchOnStart false: no warning"
if [[ "$(git -C "${c}" rev-parse origin/main)" == "${before}" ]]; then
  pass "zat.fetchOnStart false: no fetch"
else
  fail "zat.fetchOnStart false: no fetch (origin/main moved)"
fi

c=$(new_pair gone)
upstream_commits gone 1
git -C "${c}" remote set-url origin "${T}/missing-remote"
run_hook "${c}"
expect_silent "fetch fails: silent, exit 0"

echo ""
echo "==> Fetch side effects"

c=$(new_pair repohooks)
mkdir "${c}/.githooks"
printf '#!/bin/sh\necho ran >> "%s"\n' "${T}/repohooks.log" > "${c}/.githooks/reference-transaction"
chmod +x "${c}/.githooks/reference-transaction"
git -C "${c}" config core.hooksPath .githooks
upstream_commits repohooks 1
run_hook "${c}"
expect_warning "1 commit behind origin/main" "repo with its own hooks: still warns"
if [[ ! -e "${T}/repohooks.log" ]]; then
  pass "fetch runs none of the repo's git hooks (reference-transaction)"
else
  fail "fetch runs none of the repo's git hooks (reference-transaction)"
fi

echo ""
echo "==> SSH and the time bound"

# A fake ssh that records its arguments and never answers.
cat > "${T}/slow-ssh" <<EOF
#!/bin/sh
echo "\$@" >> "${T}/slow-ssh.log"
sleep 8
EOF
chmod +x "${T}/slow-ssh"

c=$(new_pair slow)
git -C "${c}" remote set-url origin "ssh://example.invalid/slow.git"
git -C "${c}" config core.sshCommand "${T}/slow-ssh"
start=$(date +%s)
run_hook "${c}"
elapsed=$(( $(date +%s) - start ))
expect_silent "remote that never answers: silent"
if (( elapsed <= 7 )); then
  pass "remote that never answers: cut off at the bound (${elapsed}s)"
else
  fail "remote that never answers: cut off at the bound (${elapsed}s)"
fi
if grep -q -- '-o BatchMode=yes' "${T}/slow-ssh.log" 2>/dev/null; then
  pass "core.sshCommand is kept, with BatchMode added"
else
  fail "core.sshCommand is kept, with BatchMode added"
fi

# GIT_SSH_COMMAND outranks core.sshCommand, so the hook must extend it.
cat > "${T}/env-ssh" <<EOF
#!/bin/sh
echo "\$@" >> "${T}/env-ssh.log"
exit 1
EOF
chmod +x "${T}/env-ssh"
c=$(new_pair envssh)
git -C "${c}" remote set-url origin "ssh://example.invalid/env.git"
GIT_SSH_COMMAND="${T}/env-ssh" run_hook "${c}"
expect_silent "GIT_SSH_COMMAND remote that fails: silent"
if grep -q -- '-o BatchMode=yes' "${T}/env-ssh.log" 2>/dev/null; then
  pass "GIT_SSH_COMMAND is kept, with BatchMode added"
else
  fail "GIT_SSH_COMMAND is kept, with BatchMode added"
fi

echo ""
if [[ "${FAILS}" -eq 0 ]]; then
  echo "All ${TOTAL} checks passed."
else
  echo "${FAILS} of ${TOTAL} checks failed."
  exit 1
fi
