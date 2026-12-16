# Hooks

Reusable Claude Code hooks, installed globally via `zat.env-install.sh`.

Hooks are shell scripts registered in `~/.claude/settings.json` that fire at
specific points in the Claude Code lifecycle. Unlike skills (which are prompts),
hooks are deterministic — they always run regardless of Claude's judgment.

## pre-push-codereview.sh

Blocks `git push` commands unless `/codereview` has been run and passed on the
current diff.

**How it works:**
1. The `PreToolUse` hook fires on every shell command and passes through anything that is not a push. It has no `if` filter: the docs call that filter best-effort and do not say how it treats a multi-line command, so the hook decides for itself. The entry's matcher is `Bash|Monitor`: the Monitor tool runs its `command` in a shell too, and Claude Code before 2.1.314 ran no Bash-matcher hooks for it. One entry for both keeps the hook to one run per Monitor command on later versions, which do run Bash hooks for Monitor; two entries could run it twice and spend the skip marker on the first. A second entry covers Claude Code's PowerShell tool. zat.env turns that tool off on Windows, so the entry is a backstop for when it comes back on; Linux and macOS have no PowerShell tool unless one is opted into
2. The hook resolves the marker path via `codereview-marker path` (single source of truth). Markers live under `${XDG_CACHE_HOME:-${HOME}/.cache}/claude-codereview/marker-<project-hash>` (per-user, mode 0700)
3. The marker contains the diff hash (SHA-256, 16 chars) from the passing review
4. If the marker exists and the diff hash matches the current diff → push allowed
5. If no marker or hash mismatch → push blocked; Claude is instructed to run `/codereview`

**What it refuses without looking at the marker.** The hook runs once, before the
command, and describes the checked-out branch of one repo. It refuses what that
view cannot cover, and each refusal says what to run instead, except for a repo
it cannot read:

- A statement before the push, or a second push in the same command. A commit
  made earlier in the command does not exist yet when the hook looks. Run the
  other statements first, then push in a separate call.
- `gh repo create --push`, which runs git itself. Create the repo, then push.
- A target repo it cannot establish: `--git-dir`, `--work-tree`, `GIT_DIR` and
  its relatives, `env --chdir`, or a `-C` path that the shell would expand, that
  holds a space, or that does not exist. A literal `git -C <path> push` works, and is judged against
  that repo and its own marker. A repo with no working tree (bare, or inside
  `.git`) is refused too, since there is nothing to review.
- A repo it cannot read. Only git's own "not a git repository", with no `.git`
  entry or bare repo in the directories above, counts as a push outside any repo.
  Any other git error, and a ref file the hook's account cannot read (a push with
  `sudo` could still send it), is refused. `codereview-skip` does not pass these:
  fix the permissions or the git error, then retry.
- A ref with commits in neither HEAD nor any remote-tracking ref, such as
  `git push origin feature` from `main`. Check out that ref and review it there.

A `v<digit>` name skips review only when it is really a tag whose commits a remote
already has. A tag push sends the commits it points at, so a tag on an unpushed
commit goes to review like the branch does.

The tokenizer ignores quoting, so a commit message, heredoc, or quoted pattern
that reads like a push can be refused too. Put that text in a file and pass the
file.

The marker is per-project (project hash = `md5sum` of git root path) so multiple
projects don't share gate state. The codereview marker is content-addressed by
diff hash and persists across pushes (a failed network push or remote rejection
does not force a re-review; the next push of the same diff still passes the
gate). Only the one-shot bypass marker created by `codereview-skip` is consumed
on use. If `codereview-marker` is missing from PATH or otherwise broken, the
hook fails closed (exits 2) rather than silently allowing the push. The same
holds when `jq` cannot read a payload that mentions a push. Carriage returns
are stripped from the command before it is tokenized: the native Windows `jq`
writes CRLF, and a CR glued to `push` on any line but the last used to hide
the push from the walker.

**Flow:**
```
Claude attempts git push
  → PreToolUse hook fires
  → marker present + hash matches? → allow push (marker preserved)
  → otherwise → block, tell Claude to run /codereview
      → Claude runs /codereview
      → review passes → codereview writes marker with current diff hash
      → Claude retries git push → hook passes
```

## allow-venv-source.sh

Auto-approves `source .venv/bin/activate` and `. .venv/bin/activate` commands
(with optional `&& <next command>` chaining) that would otherwise trigger the
eval-like builtin safety prompt. In auto mode it makes no decision.

**How it works:**
1. Fires on every `Bash` tool invocation (no `"if"` filter, broad matcher)
2. If the input's `permission_mode` is `auto`, produces no output, so the auto-mode classifier judges the whole command. A hook `allow` skips the classifier and the permission rules, so in auto mode it would wave through anything chained after the activation.
3. Otherwise extracts the command string from the hook input JSON
4. If the command is an exact venv activation or a `venv activate && ...` chain, returns `permissionDecision: allow`
5. For any other command, produces no output (pass-through to normal permission handling)

The global convention (`claude/global-claude.md`, Python) prefers running venv tools directly (`.venv/bin/pytest`), which needs no activation at all. Behavior is covered by `tests/test-allow-venv-hook.sh`.

The settings.json `permissions.allow` list covers `. .venv/bin/activate && *` but
not the `source` synonym. This hook fills that gap.

## post-tool-exit-plan-mode.sh

Injects a reminder about `/spec plan` into the main conversation context
immediately after the user exits Claude Code's built-in plan mode.

**How it works:**
1. Fires as a `PostToolUse` hook scoped to `matcher: "ExitPlanMode"`
2. Reads the hook input JSON from stdin, double-checks `tool_name == ExitPlanMode`
3. Writes a plain-text reminder to stdout; plain stdout on `PostToolUse` is
   surfaced as additional context the next-turn model sees
4. Always exits 0 — the hook never blocks anything, it only reminds

**Why it exists:** Plan mode is built into Claude Code and its prompt cannot be
modified. Users who realize mid-plan-mode that their work is non-trivial need
a clear path to convert the saved plan into a persistent SPEC.md. This hook is
the deterministic reminder; the consumer is `/spec plan` (see the spec skill's
Step 3e). Without it, users would have to remember the handoff themselves.

**Why always-fires (not size-gated):** The reminder is one paragraph, and the
judgment about whether the work is "non-trivial enough" to spec belongs to the
user and the main-context Claude, not to a shell script trying to measure plan
size. Always-firing keeps the contract simple.

## session-start-upstream.sh

Warns at session start when the clone is behind its upstream. A session on a
stale clone works from old files, and the conflict shows only at push time,
often in append-only records such as CODEREVIEW.md. It matters most when one
repo is worked on from several machines.

**How it works:**
1. Fires as a `SessionStart` hook with matcher `startup|resume`. Claude's first
   reply waits for SessionStart hooks, so it skips `clear` and `fork` (minutes
   into a session on the same machine) and `compact` (mid-task)
2. Does nothing outside a git work tree, on a detached HEAD, when the branch
   has no upstream or a local one, in a repo with
   `git config zat.fetchOnStart false`, or in a repo whose own config sets a
   command the fetch would run (see Repo config below)
3. Fetches only the upstream branch and kills the fetch after at most 4
   seconds of wall time (`timeout(1)` is missing on stock macOS). It never
   prompts: `GIT_TERMINAL_PROMPT=0`, no askpass program or Git Credential
   Manager window, and `-o BatchMode=yes` added to the ssh command git would
   use (`-batch` for plink). Stored credentials, credential helpers, and ssh
   agents still work; an askpass program that supplies a token without asking
   is bypassed too. A failed or slow fetch is silent
4. Compares HEAD with the upstream. When it is behind or has diverged, the hook
   returns a `systemMessage` the user sees ("This clone is 3 commits behind
   origin/main. Pull before working.") and `additionalContext` that gives
   Claude the same state and tells it not to pull, merge, or rebase unless the
   user asks. Plain stdout would reach Claude only. Up to date and ahead-only
   are silent. No remote URL is printed

**Side effects.** The fetch updates the upstream's remote-tracking ref, as a
manual `git fetch` would; this is the one hook here that changes repo state.
It passes `--no-write-fetch-head` (a `git pull` running in another terminal
reads FETCH_HEAD) and `--no-auto-maintenance`, and sets
`core.fsmonitor=`, `gc.auto=0`, and `maintenance.auto=false` (a partial
clone's lazy fetch runs in a child git the flag does not reach) and
`core.hooksPath=/dev/null` for the fetch, so the repo's own git hooks do not
run on every session start (a fetch runs `reference-transaction`). It needs git
2.29 or later for those flags; on an older git the fetch fails and the hook
stays silent.

**Repo config.** Stopping git hooks is not enough on its own: a fetch obeys
the repo's own `.git/config`, and some keys there name a command to run. A
folder unpacked from someone else's archive brings its own `.git`, and Claude
Code asks no trust question under a parent folder already trusted, so a session
started there would run that command unasked. The hook therefore skips any repo
whose local or worktree config, includes followed, sets `core.sshCommand`,
`core.gitProxy`, `core.alternateRefsCommand`, `remote.<name>.uploadpack`,
`remote.<name>.vcs`, `remote.<name>.proxy`, a credential helper, any alias, or
any `http.*` setting. Aliases are on the list because a helper-form URL
(`file::`, `git::`, `ssh::`) makes git run `git remote-<name>`, which falls
back to a repo alias; `http.*` and a per-remote proxy because they can make the
fetch overwrite a file (`http.cookieFile` with `http.saveCookies`) or send a
credential to a host the repo chose. Such a repo gets no warning; a deploy key
set in one repo's own `core.sshCommand` is the common legitimate case, and a
repo with its own aliases or http settings makes the same trade. The same keys in your
global config still apply, except `core.alternateRefsCommand`: the fetch clears
it at every scope, so in a clone that borrows objects from another repo
(`git clone --reference`) git fetches without reading that repo's refs. The
fetch still works and the warning still shows. In a partial clone git can
start its own lazy fetch, which passes the promisor's name as an argument
with nothing ending option parsing, so the hook also skips a repo whose own
config names a remote, or sets `extensions.partialClone`, starting with `-`
(`--upload-pack=<cmd>` would run `<cmd>`), and sets `GIT_NO_LAZY_FETCH=1`,
which git 2.45 and later honor. Partial clones with ordinary remote names
still get the warning. The fetch also sets
`GIT_ALLOW_PROTOCOL=file:git:http:https:ssh`, which outranks any
`protocol.allow` the repo sets, so a remote or `url.*.insteadOf` rewrite to
`ext::` or `fd::` is refused. Every other transport is refused too, remote
helpers included (`codecommit::`, `gcrypt::`, `persistent-https`), so a repo
whose upstream uses one gets no warning.

User and project SessionStart hooks merge and run in parallel, so a project's
own SessionStart hook runs alongside this one. Behavior is covered by
`tests/test-session-start-upstream.sh`.

## Installing Hooks

Hooks are installed automatically by `zat.env-install.sh`. The install script
merges hook config into `~/.claude/settings.json` using `jq` (idempotent).

To verify the hook is registered:
```bash
jq '.hooks' ~/.claude/settings.json
```

To test the hook script directly:
```bash
# Should block (no marker)
echo '{}' | bash ~/src/zat.env/hooks/pre-push-codereview.sh 2>&1; echo "exit: $?"

# Should pass (correct marker). The path comes from codereview-marker so
# the test stays consistent with whatever the script computes.
codereview-marker write
echo '{}' | bash ~/src/zat.env/hooks/pre-push-codereview.sh; echo "exit: $?"
```

## Adding New Hooks

1. Add the script to this directory (`hooks/`)
2. Make it executable (`chmod +x`)
3. Add the hook config to the `jq` merge block in `zat.env-install.sh`
4. Document it here
5. Re-run `zat.env-install.sh` on each machine
