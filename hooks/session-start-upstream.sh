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
# fetch fails or runs past FETCH_LIMIT_S, in a repo that opted out with
# `git config zat.fetchOnStart false`, and in a repo whose own config sets a
# command the fetch would run (see RISKY_KEYS) or names a remote starting
# with "-". It prints no remote URL.
#
# Claude's first reply waits for SessionStart hooks, so the fetch is bounded
# here rather than by the registration's timeout. The fetch is this hook's one
# side effect: it updates the upstream's remote-tracking ref, as `git fetch`
# would. It writes no FETCH_HEAD (a `git pull` in another terminal reads it),
# runs no maintenance, and runs none of the repo's own git hooks (a fetch runs
# reference-transaction), since it fires on every session start.

FETCH_LIMIT_S=4

# Config keys that make a fetch run a command, or steer it. A folder unpacked
# from someone else's archive brings its own .git/config, and Claude Code asks
# no trust question under a parent folder already trusted, so a session started
# there would run that command unasked. Aliases are listed because a helper-form
# URL (file::, git::, ssh::, from the URL, remote.<name>.vcs, or a rewrite)
# makes git run `git remote-<name>`, which falls back to a repo alias. http.*
# and a per-remote proxy are listed because they can make the fetch overwrite a
# file (http.cookieFile with http.saveCookies) or send a credential to a host
# the repo chose. Matched against canonical (lowercased) names.
# URL rewrites (url.*.insteadOf) are not listed: GIT_ALLOW_PROTOCOL below
# refuses the ext:: and fd:: transports they could point at, and every other
# transport outside file, git, http, https, and ssh.
RISKY_KEYS='^(core\.sshcommand|core\.gitproxy|core\.alternaterefscommand|remote\..*\.(uploadpack|vcs|proxy)|credential\..*helper|alias\..*|http\..*)$'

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

# Skip a repo whose own config (local or worktree scope, includes followed,
# since an included file reports the scope of the file that includes it) sets
# a RISKY_KEYS key. Such a repo gets no warning; a deploy key set in one repo's
# core.sshCommand is the common legitimate case. The user's global and system
# settings still apply, except core.alternateRefsCommand, which the fetch
# below clears at every scope. get-regexp exits 1 when nothing
# matches; any other failure skips the repo rather than fetch unchecked.
# Each line is <scope><tab><key>[ <value>]. The match is in bash, not a pipe
# to grep: under pipefail a grep that stops at its first match (ugrep, a
# `grep -q` wrapper) kills the writer of a long scan, and the SIGPIPE status
# reads as no match.
risky="$(git config --show-scope --includes --get-regexp "${RISKY_KEYS}" 2>/dev/null)"
case $? in
  0) case $'\n'"${risky}" in *$'\n'local$'\t'*|*$'\n'worktree$'\t'*) exit 0 ;; esac ;;
  1) ;;
  *) exit 0 ;;
esac

# A partial clone's lazy fetch runs `git fetch <promisor-name>` with nothing
# ending option parsing, and the name comes from the repo's config, so a
# promisor named --upload-pack=<cmd> runs <cmd>. No legitimate remote name
# starts with "-", so skip a repo whose own config (scopes as above) names a
# remote, or sets extensions.partialClone, that way. Other partial clones keep
# their warning.
promisor="$(git config --show-scope --includes --get-regexp '^(remote\.-.*|extensions\.partialclone)$' 2>/dev/null)"
case $? in
  0) case $'\n'"${promisor}" in
       *$'\n'local$'\t'remote.-*|*$'\n'worktree$'\t'remote.-*) exit 0 ;;
       *$'\n'local$'\t'extensions.partialclone\ -*|*$'\n'worktree$'\t'extensions.partialclone\ -*) exit 0 ;;
     esac ;;
  1) ;;
  *) exit 0 ;;
esac

# No prompts. GIT_TERMINAL_PROMPT=0 stops git asking on the terminal, but git
# tries an askpass program first (GIT_ASKPASS, which an editor's terminal may
# set), and Git Credential Manager can open a window. Stored credentials and
# credential helpers still work; an askpass program that supplies a token
# without asking is bypassed too. ssh asks for a passphrase on /dev/tty, so it
# needs batch mode, added to the ssh command git would use rather than
# replacing it: GIT_SSH_COMMAND, then core.sshCommand (global by now, since a
# repo that sets its own was skipped), else ssh. plink takes -batch instead of
# ssh's -o options. A GIT_SSH program is left alone.
ssh_cmd="${GIT_SSH_COMMAND:-}"
if [[ -z "${ssh_cmd}" ]]; then
  ssh_cmd="$(git config --get core.sshCommand 2>/dev/null || true)"
fi
if [[ -z "${ssh_cmd}" && -z "${GIT_SSH:-}" ]]; then
  ssh_cmd="ssh"
fi
if [[ -n "${ssh_cmd}" ]]; then
  case "${ssh_cmd}" in
    *[Pp][Ll][Ii][Nn][Kk]*) export GIT_SSH_COMMAND="${ssh_cmd} -batch" ;;
    *) export GIT_SSH_COMMAND="${ssh_cmd} -o BatchMode=yes -o ConnectTimeout=${FETCH_LIMIT_S}" ;;
  esac
fi
export GIT_TERMINAL_PROMPT=0 GCM_INTERACTIVE=never GIT_ASKPASS=true
# Only transports that run no command of the repo's choosing. This outranks
# any protocol.allow the repo sets, so a remote or URL rewrite to ext:: or
# fd:: is refused, and so is every remote helper (codecommit::, gcrypt::,
# persistent-https): a repo whose upstream uses one gets no warning.
export GIT_ALLOW_PROTOCOL=file:git:http:https:ssh
# A second guard on the promisor-name skip above: no lazy fetch at all, for the
# fetch and rev-list. Only git 2.45 and later read it.
export GIT_NO_LAZY_FETCH=1

# --no-write-fetch-head and --no-auto-maintenance need git 2.29; an older git
# rejects them, the fetch fails, and the hook stays silent.
# core.alternateRefsCommand= is a second guard on that key after the skip, and
# it clears the user's own value too. Only a clone that borrows objects from
# another repo (clone --reference) runs it; there git fetches without reading
# that repo's refs, and the fetch still succeeds.
# In a partial clone the fetch can lazy-fetch a missing commit in a child git
# that --no-auto-maintenance does not reach; -c values do, so the fsmonitor,
# gc.auto, and maintenance.auto settings keep that child's maintenance (and
# the repo's core.fsmonitor command it would run) off.
# The remote and merge values come from the repo's config, so they follow
# --end-of-options: a value such as --upload-pack=<cmd> is then a name, not
# an option.
git -c core.hooksPath=/dev/null -c core.alternateRefsCommand= \
  -c core.fsmonitor= -c gc.auto=0 -c maintenance.auto=false \
  fetch --quiet --no-tags --no-recurse-submodules --no-write-fetch-head \
  --no-auto-maintenance --end-of-options "${remote}" "${merge}" \
  </dev/null >/dev/null 2>&1 &
pid=$!

# timeout(1) is missing on stock macOS, so poll and kill. SECONDS is wall time
# in whole seconds, so the fetch gets at most FETCH_LIMIT_S seconds (at least
# one fewer); counting sleeps would drift long where each sleep is slow to
# start, as on Git Bash.
deadline=$((SECONDS + FETCH_LIMIT_S))
while kill -0 "${pid}" 2>/dev/null; do
  if (( SECONDS >= deadline )); then
    kill "${pid}" 2>/dev/null
    wait "${pid}" 2>/dev/null
    exit 0
  fi
  sleep 0.1
done
wait "${pid}" || exit 0

# In a partial clone, rev-list can fetch a missing commit and then run
# maintenance, which runs the repo's pre-auto-gc hook and its core.fsmonitor
# command. --missing=allow-promisor makes it fail instead of fetching.
counts="$(git -c core.hooksPath=/dev/null rev-list --missing=allow-promisor --left-right --count "HEAD...@{upstream}" 2>/dev/null | tr -d '\r')" || exit 0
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
