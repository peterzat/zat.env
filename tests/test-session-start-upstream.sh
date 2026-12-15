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
#   - BatchMode is added to a global core.sshCommand and GIT_SSH_COMMAND,
#     not substituted for them; plink gets -batch
#   - a repo whose own config (local, included, or worktree) sets a command
#     the fetch would run (ssh command, git proxy, alternate-refs command,
#     upload-pack, credential helper, an alias a helper URL reaches) or http
#     settings is skipped: no fetch, no command, no warning, even when the
#     config runs past a pipe buffer and a grep that stops at its first
#     match is first on PATH
#   - a global core.alternateRefsCommand does not run either, and a clone
#     with alternates still gets its warning
#   - a URL rewrite to ext:: runs nothing, even with protocol.allow=always
#   - an option-shaped merge value or legacy .git/remotes name
#     (--upload-pack=<cmd>) runs nothing; a remote section so named is skipped
#   - a partial clone whose own config names a promisor starting with "-"
#     is skipped, padded or not (each arm of the skip on its own); a partial
#     clone with ordinary names still warns, and its lazy fetch runs no gc
#     and no core.fsmonitor command
#   - controls: copies of the hook without --end-of-options, or without the
#     lazy-fetch guards, run the command (and gc), so those cases reach the
#     code they test
#   - with no payload, the hook works from its own directory

REPO_DIR="$(cd "$(dirname "$0")/.." && pwd)"
HOOK="${REPO_DIR}/hooks/session-start-upstream.sh"

FAILS=0
TOTAL=0
pass() { TOTAL=$((TOTAL + 1)); printf '  ok   %s\n' "$1"; }
fail() { TOTAL=$((TOTAL + 1)); FAILS=$((FAILS + 1)); printf '  FAIL %s\n' "$1"; }

T="$(mktemp -d)" || exit 1
trap 'rm -rf "${T}"' EXIT
# Work from the temp dir, so a `git -C ""` from an empty variable acts on a
# scratch directory rather than the repo the suite runs from.
cd "${T}" || exit 1

# Keep the user's git config out: a global core.hooksPath, sshCommand, or
# alias would change what the hook sees. The suite also sets and unsets
# global keys, so every variable that can point git at another global config
# (or add settings to every call) is cleared; otherwise those writes would
# land in the user's real config.
export HOME="${T}/home"
mkdir -p "${HOME}"
export GIT_CONFIG_NOSYSTEM=1
export GIT_AUTHOR_NAME=test GIT_AUTHOR_EMAIL=test@example.invalid
export GIT_COMMITTER_NAME=test GIT_COMMITTER_EMAIL=test@example.invalid
# git's own variables (GIT_DIR and the rest) would point `git -C` at another
# repository. Lint pins this.
# shellcheck disable=SC2046  # one word per variable name
unset $(git rev-parse --local-env-vars)
unset GIT_SSH_COMMAND GIT_SSH
unset XDG_CONFIG_HOME GIT_CONFIG_GLOBAL GIT_CONFIG GIT_CONFIG_PARAMETERS GIT_CONFIG_COUNT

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

# run_hook <dir> [hook]: feed a startup payload for <dir> to the hook, or to a
# copy from hook_without; sets OUT and RC.
run_hook() {
  local payload
  payload=$(jq -nc --arg d "$1" '{hook_event_name:"SessionStart", source:"startup", cwd:$d}')
  OUT=$(printf '%s' "${payload}" | bash "${2:-${HOOK}}" 2>&1)
  RC=$?
}

# hook_without <name> <text>...: write ${T}/<name>.sh, a copy of the hook with
# each <text> removed. A case run against it is a control: it shows the case
# reaches the code a guard protects, so the case cannot pass vacuously. When a
# <text> is not in the hook it fails, names the text, and writes no copy, so a
# reworded guard cannot turn the copy into the hook itself; each case that
# runs a copy checks for it first (has_copy) and is skipped without one, so
# that failure is the only one reported.
hook_without() {
  local name="$1" body t
  shift
  body="$(cat "${HOOK}")"
  for t in "$@"; do
    if [[ "${body}" != *"${t}"* ]]; then
      fail "hook_without ${name}: '${t}' is not in the hook"
      return 1
    fi
    body="${body//"${t}"/}"
  done
  printf '%s\n' "${body}" > "${T}/${name}.sh"
}

# has_copy <name>: hook_without wrote ${T}/<name>.sh.
has_copy() { [[ -f "${T}/$1.sh" ]]; }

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
echo "==> Repo config that would run a command"

# expect_skipped <clone> <marker> <label>: silent, the command in the repo's
# config did not run, and origin/main did not move (no fetch).
expect_skipped() {
  local before
  before=$(git -C "$1" rev-parse origin/main)
  run_hook "$1"
  if [[ ${RC} -eq 0 && -z "${OUT}" && ! -e "$2" && "$(git -C "$1" rev-parse origin/main)" == "${before}" ]]; then
    pass "$3"
  else
    fail "$3 (exit ${RC}, output: ${OUT:-<none>}, ran: $([[ -e "$2" ]] && echo yes || echo no))"
  fi
}

c=$(new_pair localssh)
upstream_commits localssh 1
git -C "${c}" remote set-url origin "ssh://example.invalid/x.git"
git -C "${c}" config core.sshCommand "touch ${T}/localssh.ran; false"
expect_skipped "${c}" "${T}/localssh.ran" "repo's own core.sshCommand: skipped"

c=$(new_pair uploadpack)
upstream_commits uploadpack 1
git -C "${c}" config remote.origin.uploadpack "touch ${T}/uploadpack.ran; git-upload-pack"
expect_skipped "${c}" "${T}/uploadpack.ran" "repo's own remote.origin.uploadpack: skipped"

c=$(new_pair credhelper)
upstream_commits credhelper 1
git -C "${c}" config credential.helper "!touch ${T}/credhelper.ran"
expect_skipped "${c}" "${T}/credhelper.ran" "repo's own credential.helper: skipped"

# core.gitProxy runs for a git:// remote, a transport the hook allows. git
# runs the proxy instead of connecting, so the host need not exist.
printf '#!/bin/sh\ntouch "%s/gitproxy.ran"\nexit 1\n' "${T}" > "${T}/gitproxy-cmd"
chmod +x "${T}/gitproxy-cmd"
c=$(new_pair gitproxy)
upstream_commits gitproxy 1
git -C "${c}" remote set-url origin "git://example.invalid/gitproxy.git"
git -C "${c}" config core.gitProxy "${T}/gitproxy-cmd"
expect_skipped "${c}" "${T}/gitproxy.ran" "repo's own core.gitProxy (git:// remote): skipped"

# core.alternateRefsCommand runs when the clone borrows objects from another
# repo (objects/info/alternates, as clone --reference sets up).
git init -q --bare "${T}/altstore"
c=$(new_pair altrefs)
upstream_commits altrefs 1
printf '%s\n' "${T}/altstore/objects" > "${c}/.git/objects/info/alternates"
git -C "${c}" config core.alternateRefsCommand "touch ${T}/altrefs.ran; true"
expect_skipped "${c}" "${T}/altrefs.ran" "repo's own core.alternateRefsCommand (clone with alternates): skipped"

c=$(new_pair included)
upstream_commits included 1
printf '[remote "origin"]\n\tuploadpack = touch %s/included.ran; git-upload-pack\n' "${T}" > "${T}/included.cfg"
git -C "${c}" config include.path "${T}/included.cfg"
expect_skipped "${c}" "${T}/included.ran" "key from a file the repo's config includes: skipped"

c=$(new_pair wtconfig)
upstream_commits wtconfig 1
git -C "${c}" config extensions.worktreeConfig true
git -C "${c}" config --worktree remote.origin.uploadpack "touch ${T}/wtconfig.ran; git-upload-pack"
expect_skipped "${c}" "${T}/wtconfig.ran" "key from the repo's worktree config: skipped"

# file:: is an allowed transport name; git runs `git remote-file`, which falls
# back to the repo's own alias.
c=$(new_pair aliashelper)
upstream_commits aliashelper 1
git -C "${c}" remote set-url origin "file::${T}/aliashelper-up"
git -C "${c}" config alias.remote-file "!touch ${T}/aliashelper.ran; false"
expect_skipped "${c}" "${T}/aliashelper.ran" "repo's own alias reached through a file:: URL: skipped"

c=$(new_pair httpcookie)
upstream_commits httpcookie 1
git -C "${c}" config http.cookieFile "${T}/httpcookie.ran"
git -C "${c}" config http.saveCookies true
expect_skipped "${c}" "${T}/httpcookie.ran" "repo's own http.cookieFile and http.saveCookies: skipped"

# More matching config than a pipe holds. The skip once piped the scan to
# grep under pipefail: a grep that stops at its first match let the writer
# die of SIGPIPE, which read as no match. GNU grep reads ahead in large blocks
# (100 KB did not trip it), and one argument is capped near 128 KB, so the
# padding goes into the file directly. Each padded case runs twice: with the
# PATH grep, and with a grep that stops at its first match (`grep -q`) first
# on PATH. The wrapper calls the grep file on PATH (type -P): a grep function
# or alias resolves to the bare name, and the wrapper would call itself.
mkdir -p "${T}/qgrep"
real_grep="$(type -P grep)"
if [[ -z "${real_grep}" ]]; then
  fail "a grep executable is on PATH (the grep -q wrapper calls it)"
fi
printf '#!/bin/sh\nexec "%s" -q "$@"\n' "${real_grep}" > "${T}/qgrep/grep"
chmod +x "${T}/qgrep/grep"
PAD="$(head -c 2000000 /dev/zero | tr '\0' x)"
for g in path qgrep; do
  c=$(new_pair "padded${g}")
  upstream_commits "padded${g}" 1
  git -C "${c}" config remote.origin.uploadpack "touch ${T}/padded${g}.ran; git-upload-pack"
  printf '[core]\n\tgitProxy = %s\n' "${PAD}" >> "${c}/.git/config"
  if [[ ${g} == qgrep ]]; then
    PATH="${T}/qgrep:${PATH}" expect_skipped "${c}" "${T}/padded${g}.ran" \
      "risky key followed by 2 MB of risky config, grep -q first on PATH: skipped"
  else
    expect_skipped "${c}" "${T}/padded${g}.ran" "risky key followed by 2 MB of risky config: skipped"
  fi
done

c=$(new_pair globalcred)
upstream_commits globalcred 1
git config --global credential.helper "!true"
run_hook "${c}"
git config --global --unset credential.helper
expect_warning "1 commit behind origin/main" "a global credential helper is the user's own: still checks"

# The fetch clears core.alternateRefsCommand at every scope, the user's own
# included. git then fetches without the alternates' refs, so the hook still
# warns.
c=$(new_pair globalaltrefs)
upstream_commits globalaltrefs 1
printf '%s\n' "${T}/altstore/objects" > "${c}/.git/objects/info/alternates"
git config --global core.alternateRefsCommand "touch ${T}/globalaltrefs.ran; true"
run_hook "${c}"
git config --global --unset core.alternateRefsCommand
expect_warning "1 commit behind origin/main" "clone with alternates: still warns"
if [[ ! -e "${T}/globalaltrefs.ran" ]]; then
  pass "a global core.alternateRefsCommand does not run for the fetch"
else
  fail "a global core.alternateRefsCommand does not run for the fetch"
fi

# The remote and merge values come from the repo's config and cannot be in
# RISKY_KEYS (every upstream sets them). Read as an option, a value such as
# --upload-pack=<cmd> makes git run <cmd> to reach the other value as a path;
# the fetch puts both after --end-of-options. A refname cannot hold a space,
# so <cmd> is a bare command name, found through optbin on PATH.
mkdir -p "${T}/optbin"
for cmd in optremote optmerge optlegacy; do
  printf '#!/bin/sh\ntouch "%s/%s.ran"\nexit 1\n' "${T}" "${cmd}" > "${T}/optbin/${cmd}-cmd"
  chmod +x "${T}/optbin/${cmd}-cmd"
done
hook_without no-eoo '--end-of-options '

# A remote section named with a leading "-" stops at the skip for such names
# (it is there for partial clones), before the fetch.
c=$(new_pair optremote)
upstream_commits optremote 1
git -C "${c}" config "remote.--upload-pack=optremote-cmd.url" "${T}/optremote-up"
git -C "${c}" config "remote.--upload-pack=optremote-cmd.fetch" "+refs/heads/*:refs/remotes/origin/*"
git -C "${c}" config branch.main.remote "--upload-pack=optremote-cmd"
PATH="${T}/optbin:${PATH}" expect_skipped "${c}" "${T}/optremote.ran" \
  "remote section named --upload-pack=<cmd>: skipped"

# option_case <name> <label>: run the hook on clone <name>, set up to reach the
# fetch with an option-shaped value, and expect no command; then run a fresh
# clone from setup_<name> against the copy without --end-of-options, and
# expect the command (the control).
option_case() {
  local c
  c=$("setup_$1" "$1")
  PATH="${T}/optbin:${PATH}" run_hook "${c}"
  if [[ ! -e "${T}/$1.ran" ]]; then pass "$2: no command runs"; else fail "$2: no command runs"; fi
  rm -f "${T}/$1.ran"
  has_copy no-eoo || return 0
  c=$("setup_$1" "$1-control")
  PATH="${T}/optbin:${PATH}" run_hook "${c}" "${T}/no-eoo.sh"
  if [[ -e "${T}/$1.ran" ]]; then
    pass "$2: control without --end-of-options runs the command"
  else
    fail "$2: control without --end-of-options runs the command (the case no longer reaches the fetch)"
  fi
}

# An ordinary remote with an option-shaped merge value, and a fetch refspec
# that maps it to origin/main so @{upstream} resolves.
setup_optmerge() {
  local c
  c=$(new_pair "$1")
  upstream_commits "$1" 1
  git -C "${c}" config --replace-all remote.origin.fetch "+--upload-pack=optmerge-cmd:refs/remotes/origin/main"
  git -C "${c}" config branch.main.merge "--upload-pack=optmerge-cmd"
  printf '%s' "${c}"
}
option_case optmerge "merge value --upload-pack=<cmd>"

# An option-shaped remote name from a legacy .git/remotes file, which no
# config key names, so the leading-"-" skip does not see it.
setup_optlegacy() {
  local c
  c=$(new_pair "$1")
  upstream_commits "$1" 1
  git -C "${c}" config --remove-section remote.origin
  mkdir -p "${c}/.git/remotes"
  printf 'URL: %s\nPull: +refs/heads/*:refs/remotes/origin/*\n' "${T}/$1-up" \
    > "${c}/.git/remotes/--upload-pack=optlegacy-cmd"
  git -C "${c}" config branch.main.remote "--upload-pack=optlegacy-cmd"
  printf '%s' "${c}"
}
option_case optlegacy "remote --upload-pack=<cmd> from .git/remotes"

# A partial clone's lazy fetch runs `git fetch <promisor-name>` itself, with
# no --end-of-options. origin stays a promisor; origin/main points at a commit
# no remote serves, so git tries the next promisor, whose option-shaped name
# (from extensions.partialClone, remote.<name>.promisor, or
# remote.<name>.partialclonefilter) runs a command.
# new_partial <name>: a blob:none clone <name> of <name>-up, one upstream
# commit behind. Prints the clone's path.
new_partial() {
  git init -q -b main "${T}/$1-up"
  git -C "${T}/$1-up" config uploadpack.allowFilter true
  printf 'a\n' > "${T}/$1-up/f"; git -C "${T}/$1-up" add f; git -C "${T}/$1-up" commit -qm c1
  printf 'b\n' > "${T}/$1-up/f"; git -C "${T}/$1-up" commit -qam c2
  git clone -q --filter=blob:none --single-branch -b main "file://${T}/$1-up" "${T}/$1"
  printf 'c\n' > "${T}/$1-up/f"; git -C "${T}/$1-up" commit -qam c3
  printf '%s' "${T}/$1"
}
c=$(new_partial partialplain)
run_hook "${c}"
expect_warning "1 commit behind origin/main" "partial clone with ordinary promisor names: still warns"
for v in partialclone promisor partialclonefilter; do
  c=$(new_partial "pc${v}")
  printf '%s\n' 1111111111111111111111111111111111111111 > "${c}/.git/refs/remotes/origin/main"
  name="--upload-pack=touch ${T}/pc${v}.ran; git-upload-pack"
  case "${v}" in
    partialclone) git -C "${c}" config extensions.partialClone "${name}" ;;
    *) git -C "${c}" config "remote.${name}.${v}" "$([[ ${v} == promisor ]] && echo true || echo blob:none)" ;;
  esac
  expect_skipped "${c}" "${T}/pc${v}.ran" "option-shaped promisor name (${v}): skipped"
done
# The promisor scan, padded past a pipe buffer, with grep -q first on PATH
# (see the padded RISKY_KEYS case). GIT_NO_LAZY_FETCH alone would stop the
# command, so the check that counts is no fetch and no warning. Each case
# can be skipped by one arm only: the padding after the option-shaped value
# is config the scan reports, and the repo holds nothing the other arm
# matches. For extensions.partialClone the padding is a second, ordinary
# value, which no arm matches; for a promisor remote it is a second
# dash-named remote, which the same remote arm matches.
c=$(new_partial pcpadext)
git -C "${c}" config extensions.partialClone "--upload-pack=touch ${T}/pcpadext.ran; git-upload-pack"
printf '[extensions]\n\tpartialClone = %s\n' "${PAD}" >> "${c}/.git/config"
PATH="${T}/qgrep:${PATH}" expect_skipped "${c}" "${T}/pcpadext.ran" \
  "option-shaped extensions.partialClone followed by a 2 MB value, grep -q first on PATH: skipped"
c=$(new_partial pcpadremote)
git -C "${c}" config "remote.--upload-pack=touch ${T}/pcpadremote.ran; git-upload-pack.promisor" true
printf '[remote "-pad"]\n\turl = %s\n' "${PAD}" >> "${c}/.git/config"
PATH="${T}/qgrep:${PATH}" expect_skipped "${c}" "${T}/pcpadremote.ran" \
  "option-shaped promisor remote followed by 2 MB of dash-named remote config, grep -q first on PATH: skipped"

# A partial clone's lazy fetch runs in a child git that --no-auto-maintenance
# does not reach; the fetch's -c settings do. origin/main points at a commit
# that only the upstream's other branch has, so the fetch's ref update
# lazy-fetches it, and the child then runs maintenance: gc (the thresholds
# below make it run) and the repo's core.fsmonitor command. GIT_NO_LAZY_FETCH
# stops the lazy fetch outright on a git that reads it, so the case runs on a
# copy without that export, to test the -c settings alone, and the control
# copy lacks both.
# new_lazy <name>: such a clone. Prints its path.
new_lazy() {
  local up="${T}/$1-up" x
  git init -q -b main "${up}"
  git -C "${up}" config uploadpack.allowFilter true
  printf 'a\n' > "${up}/f"; git -C "${up}" add f; git -C "${up}" commit -qm c1
  git clone -q --filter=blob:none --single-branch -b main "file://${up}" "${T}/$1"
  git -C "${up}" checkout -q -b other
  printf 'x\n' > "${up}/f"; git -C "${up}" commit -qam x
  x=$(git -C "${up}" rev-parse HEAD)
  git -C "${up}" checkout -q main
  printf 'b\n' > "${up}/f"; git -C "${up}" commit -qam c2
  printf '%s\n' "${x}" > "${T}/$1/.git/refs/remotes/origin/main"
  git -C "${T}/$1" config core.fsmonitor "${T}/fsmonitor-cmd"
  git -C "${T}/$1" config gc.auto 1
  git -C "${T}/$1" config gc.autoPackLimit 1
  git -C "${T}/$1" config gc.autoDetach false
  git -C "${T}/$1" config maintenance.autoDetach false
  printf '%s' "${T}/$1"
}
printf '#!/bin/sh\ntouch "%s/fsmonitor.ran"\nexit 1\n' "${T}" > "${T}/fsmonitor-cmd"
chmod +x "${T}/fsmonitor-cmd"
# pack_count <clone>: the clone's packs. A partial clone keeps each fetch as
# its own pack, and gc repacks them into one, so a count that grew across the
# hook means gc did not run.
pack_count() {
  local p n=0
  for p in "$1"/.git/objects/pack/*.pack; do [[ -e "${p}" ]] && n=$((n + 1)); done
  printf '%s' "${n}"
}
NO_LAZY='export GIT_NO_LAZY_FETCH=1'
MAINT_OFF='-c core.fsmonitor= -c gc.auto=0 -c maintenance.auto=false '
hook_without no-lazy "${NO_LAZY}"
hook_without no-lazy-no-maint "${NO_LAZY}" "${MAINT_OFF}"
if has_copy no-lazy; then
  c=$(new_lazy lazymaint)
  before=$(pack_count "${c}")
  run_hook "${c}" "${T}/no-lazy.sh"
  after=$(pack_count "${c}")
  expect_warning "1 commit behind origin/main" "partial clone whose fetch lazy-fetches: still warns"
  if [[ ! -e "${T}/fsmonitor.ran" ]]; then
    pass "partial clone's lazy fetch runs no core.fsmonitor command"
  else
    fail "partial clone's lazy fetch runs no core.fsmonitor command"
  fi
  if (( after > before )); then
    pass "partial clone's lazy fetch runs no gc (${before} packs before, ${after} after)"
  else
    fail "partial clone's lazy fetch runs no gc (${before} packs before, ${after} after)"
  fi
fi
rm -f "${T}/fsmonitor.ran"
if has_copy no-lazy-no-maint; then
  c=$(new_lazy lazymaint-control)
  before=$(pack_count "${c}")
  run_hook "${c}" "${T}/no-lazy-no-maint.sh"
  after=$(pack_count "${c}")
  if [[ -e "${T}/fsmonitor.ran" ]]; then
    pass "partial clone's lazy fetch: control without the -c settings runs core.fsmonitor"
  else
    fail "partial clone's lazy fetch: control without the -c settings runs core.fsmonitor (the case no longer reaches maintenance)"
  fi
  if (( after <= before )); then
    pass "partial clone's lazy fetch: control without the -c settings runs gc (${before} packs before, ${after} after)"
  else
    fail "partial clone's lazy fetch: control without the -c settings runs gc (${before} packs before, ${after} after; the case no longer reaches gc)"
  fi
fi

c=$(new_pair extrewrite)
upstream_commits extrewrite 1
git -C "${c}" config protocol.allow always
git -C "${c}" config "url.ext::sh -c touch% ${T}/extrewrite.ran% #.insteadOf" "${T}/extrewrite-up"
run_hook "${c}"
expect_silent "URL rewrite to ext::: silent"
if [[ ! -e "${T}/extrewrite.ran" ]]; then
  pass "URL rewrite to ext:: runs nothing, even with protocol.allow=always"
else
  fail "URL rewrite to ext:: runs nothing, even with protocol.allow=always"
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

# Global scope: a repo that sets its own core.sshCommand is skipped (above).
c=$(new_pair slow)
git -C "${c}" remote set-url origin "ssh://example.invalid/slow.git"
git config --global core.sshCommand "${T}/slow-ssh"
start=$(date +%s)
run_hook "${c}"
elapsed=$(( $(date +%s) - start ))
git config --global --unset core.sshCommand
expect_silent "remote that never answers: silent"
if (( elapsed <= 7 )); then
  pass "remote that never answers: cut off at the bound (${elapsed}s)"
else
  fail "remote that never answers: cut off at the bound (${elapsed}s)"
fi
if grep -q -- '-o BatchMode=yes' "${T}/slow-ssh.log" 2>/dev/null; then
  pass "global core.sshCommand is kept, with BatchMode added"
else
  fail "global core.sshCommand is kept, with BatchMode added"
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

# plink rejects ssh's -o options; its batch flag is -batch.
printf '#!/bin/sh\necho "$@" >> "%s/plink.log"\nexit 1\n' "${T}" > "${T}/plink"
chmod +x "${T}/plink"
c=$(new_pair plinkrepo)
git -C "${c}" remote set-url origin "ssh://example.invalid/plink.git"
GIT_SSH_COMMAND="${T}/plink" run_hook "${c}"
if grep -q -- '-batch' "${T}/plink.log" 2>/dev/null && ! grep -q -- 'BatchMode' "${T}/plink.log" 2>/dev/null; then
  pass "plink gets -batch, not ssh's -o options"
else
  fail "plink gets -batch, not ssh's -o options (args: $(cat "${T}/plink.log" 2>/dev/null))"
fi

echo ""
if [[ "${FAILS}" -eq 0 ]]; then
  echo "All ${TOTAL} checks passed."
else
  echo "${FAILS} of ${TOTAL} checks failed."
  exit 1
fi
