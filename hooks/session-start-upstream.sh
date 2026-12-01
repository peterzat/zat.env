#!/usr/bin/env bash
set -uo pipefail

# SessionStart hook: warn when the clone is behind its upstream.
#
# A session that starts on a clone behind its upstream works from stale files,
# and the conflict shows only at push time. On startup and resume (the matcher
# zat.env-install.sh registers), this fetches the current branch's upstream and,
# when HEAD is behind it or has diverged from it, tells the user (systemMessage)
# and Claude (additionalContext). Plain stdout would reach Claude only.
#
# It never blocks, and it stays silent outside a work tree, on a detached HEAD,
# with no upstream or a local one, when up to date or only ahead, when the
# fetch fails or runs past FETCH_LIMIT_S, and in a repo that opted out with
# `git config zat.fetchOnStart false`. It prints no remote URL.
#
# Claude's first reply waits for SessionStart hooks, so the fetch is bounded
# here rather than by the registration's timeout. The fetch is this hook's one
# side effect: it updates the upstream's remote-tracking ref, as `git fetch`
# would. It writes no FETCH_HEAD (a `git pull` in another terminal reads it),
# runs no maintenance, and runs none of the repo's own git hooks (a fetch runs
# reference-transaction), since it fires on every session start.

FETCH_LIMIT_S=4

# The payload's cwd is the session's directory. Without jq or a payload, use
# the directory the hook was started in.
dir=""
if command -v jq >/dev/null 2>&1; then
  dir="$(jq -r '.cwd // empty' 2>/dev/null | tr -d '\r')"
fi
if [[ -n "${dir}" ]]; then
  cd -- "${dir}" 2>/dev/null || exit 0
fi

[[ "$(git rev-parse --is-inside-work-tree 2>/dev/null)" == "true" ]] || exit 0
if [[ "$(git config --bool --get zat.fetchOnStart 2>/dev/null)" == "false" ]]; then
  exit 0
fi
branch="$(git symbolic-ref --quiet --short HEAD 2>/dev/null)" || exit 0
remote="$(git config --get "branch.${branch}.remote" 2>/dev/null)" || exit 0
merge="$(git config --get "branch.${branch}.merge" 2>/dev/null)" || exit 0
[[ "${remote}" != "." ]] || exit 0
upstream="$(git rev-parse --abbrev-ref --symbolic-full-name '@{upstream}' 2>/dev/null)" || exit 0

# No prompts. GIT_TERMINAL_PROMPT=0 stops git asking on the terminal, but git
# tries an askpass program first (GIT_ASKPASS, which an editor's terminal may
# set), and Git Credential Manager can open a window. Stored credentials still
# work. ssh asks for a passphrase on /dev/tty, so it needs BatchMode, added to
# the ssh command git would use rather than replacing it: GIT_SSH_COMMAND,
# then core.sshCommand, else ssh. A GIT_SSH program such as plink takes other
# options and is left alone.
ssh_cmd="${GIT_SSH_COMMAND:-}"
if [[ -z "${ssh_cmd}" ]]; then
  ssh_cmd="$(git config --get core.sshCommand 2>/dev/null || true)"
fi
if [[ -z "${ssh_cmd}" && -z "${GIT_SSH:-}" ]]; then
  ssh_cmd="ssh"
fi
if [[ -n "${ssh_cmd}" ]]; then
  export GIT_SSH_COMMAND="${ssh_cmd} -o BatchMode=yes -o ConnectTimeout=${FETCH_LIMIT_S}"
fi
export GIT_TERMINAL_PROMPT=0 GCM_INTERACTIVE=never GIT_ASKPASS=true

# --no-write-fetch-head and --no-auto-maintenance need git 2.29; an older git
# rejects them, the fetch fails, and the hook stays silent.
git -c core.hooksPath=/dev/null \
  fetch --quiet --no-tags --no-recurse-submodules --no-write-fetch-head \
  --no-auto-maintenance "${remote}" "${merge}" \
  </dev/null >/dev/null 2>&1 &
pid=$!

# timeout(1) is missing on stock macOS, so poll and kill.
ticks=0
while kill -0 "${pid}" 2>/dev/null; do
  if (( ticks >= FETCH_LIMIT_S * 10 )); then
    kill "${pid}" 2>/dev/null
    wait "${pid}" 2>/dev/null
    exit 0
  fi
  sleep 0.1
  ticks=$((ticks + 1))
done
wait "${pid}" || exit 0

counts="$(git rev-list --left-right --count "HEAD...@{upstream}" 2>/dev/null | tr -d '\r')" || exit 0
ahead="${counts%%[[:space:]]*}"
behind="${counts##*[[:space:]]}"
[[ "${ahead}" =~ ^[0-9]+$ && "${behind}" =~ ^[0-9]+$ ]] || exit 0
(( behind > 0 )) || exit 0

commits() { if [[ "$1" == "1" ]]; then printf '1 commit'; else printf '%s commits' "$1"; fi; }

if (( ahead == 0 )); then
  user_msg="This clone is $(commits "${behind}") behind ${upstream}. Pull before working."
  state="was $(commits "${behind}") behind its upstream ${upstream}"
else
  user_msg="This clone has diverged from ${upstream}: ${ahead} ahead, ${behind} behind. Reconcile before working."
  state="had diverged from its upstream ${upstream} (${ahead} ahead, ${behind} behind)"
fi
# Claude gets the state, not the instruction: in auto mode "pull before
# working" could read as a request to pull.
context="At session start, branch ${branch} ${state}, per a fetch just now. Files in the working tree may be out of date. The user has been told. Do not pull, merge, or rebase unless the user asks."

jq -nc --arg msg "${user_msg}" --arg ctx "${context}" \
  '{systemMessage: $msg, hookSpecificOutput: {hookEventName: "SessionStart", additionalContext: $ctx}}'
exit 0
