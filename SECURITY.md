## Security Review — 2026-12-01 (scope: paths)

**Summary:** Path-scoped scan, at HEAD 3ce41f8, of the four files `codereview-marker
surface` lists since a063501 (CLAUDE.md, hooks/session-start-upstream.sh,
tests/lint-skills.sh, tests/test-session-start-upstream.sh). The range holds
71642c0, which committed the tree the prior entry's second post-fix pass checked,
and 3ce41f8, which moves both repo-config skips from a pipe to grep onto bash
`case` matches and adds tests. 3ce41f8 resolves the grep-dependency NOTE: the hook
runs no grep, and with a `grep -q` shim first on PATH both padded repos were
skipped with no command run and no fetch. The remote-URL and mid-review ref-move
NOTEs still hold. One new NOTE, in the test suite: it keeps the user's git config
out only by moving HOME, so with `XDG_CONFIG_HOME` (and a git config under it) or
`GIT_CONFIG_GLOBAL` exported, its `git config --global` calls write to the user's
real global config and then delete the keys they set, and a run interrupted at the
wrong moment leaves `core.sshCommand` pointing into a deleted /tmp directory. No
secrets, no PII. Totals: 0 BLOCK / 0 WARN / 37 NOTE.

### Findings

```
[NOTE] tests/test-session-start-upstream.sh:48-55, 331-333, 342-344, 535-539 — the
suite keeps the user's git config out only by pointing HOME at a scratch directory
and setting GIT_CONFIG_NOSYSTEM; line 55 unsets GIT_SSH_COMMAND, GIT_SSH, GIT_DIR,
and GIT_WORK_TREE and nothing else. With `XDG_CONFIG_HOME` exported and
`$XDG_CONFIG_HOME/git/config` present, or `GIT_CONFIG_GLOBAL` exported, the three
`git config --global` set-then-unset pairs write to the user's real global config:
each run deletes any single-valued `credential.helper`, `core.alternateRefsCommand`,
or `core.sshCommand` the user keeps there, and the hook runs under test read the
rest of that file.
  Attack vector: no adversary for the lost settings, which go on every run under
    either variable. For code execution: a run interrupted during the
    unanswered-remote case (lines 535-539, about 4 s while the hook waits out its
    fetch bound) leaves `core.sshCommand = /tmp/tmp.XXXXXXXXXX/slow-ssh` in the
    user's real config after the EXIT trap (line 43) has deleted that directory.
    On a host with other local accounts, one that recreates the directory and
    plants `slow-ssh` runs it as the user at the user's next git-over-ssh command.
    That account can read the directory name from the config file where the home
    directory allows it, or watch /tmp for the suite's directory.
  Evidence: git-config(1) on this host: `--global` writes to
    `$XDG_CONFIG_HOME/git/config` "if this file exists and the ~/.gitconfig file
    doesn't", and nothing in the suite creates `${T}/home/.gitconfig`; global
    reads take both files. git(1): `GIT_CONFIG_GLOBAL` takes the place of both
    (git 2.32 and later). tests/run-all.sh:56 runs the suite with the caller's
    environment. A scratch probe of the write target was declined by the
    permission system, so this rests on git's documentation. This host exports
    neither variable and has no ~/.config/git/config, so its runs are unaffected.
    Confidence: high on the mechanism, low on likelihood (it needs one of the two
    variables exported; the code-execution leg also needs an interrupted run and a
    second local account).
  Remediation: add `XDG_CONFIG_HOME GIT_CONFIG_GLOBAL GIT_CONFIG` to the unset at
    line 55 (`GIT_CONFIG`, rarer still, sends every `git config` call in the suite
    to the file it names, the scratch repos' `core.fsmonitor`, `protocol.allow`,
    and `url.*.insteadOf` writes included), and `GIT_CONFIG_PARAMETERS
    GIT_CONFIG_COUNT` to keep command-scope settings out of the hook runs. Pin the
    unset in lint.
  Status: found 2026-12-01 at 3ce41f8; last checked 2026-12-01 at 3ce41f8

[NOTE] hooks/session-start-upstream.sh:57, 141-145 — the fetch's source is the
folder's own remote URL, so a folder someone else prepared decides what every
session start reads: a local path copies one of the user's own repositories (the
branch the folder's merge value names, with its history) into that folder's object
store, and a host the folder names learns when and from where sessions start. A
local path also runs `git-upload-pack` in the repository it names, under that
repository's own config and without the hook's `-c` values, so on git without the
May 2024 lazy-fetch fix (CVE-2024-32465) a crafted partial clone at that path runs
commands from its own config.
  Attack vector: a folder the other party can read again later (a shared or synced
    folder, or one the user sends back) sets `remote.origin.url` to a path the user
    can read, such as another repository under ~/src. Each session start in it
    fetches that repository's branch into the folder's .git/objects and moves
    origin/main, with no prompt; the hook prints its usual diverged warning. The
    URL is not a RISKY_KEYS key, and could not be. On an unpatched git, the same
    archive can carry a second repository and point the URL at it.
  Evidence: reproduced on git 2.34.1 against the HEAD hook in a scratch HOME: a
    file committed in a stand-in private repository was readable from the prepared
    folder (`git cat-file -p origin/main:notes.txt`) after one hook run, which
    printed the diverged warning. git's local transport unsets
    GIT_CONFIG_PARAMETERS before it starts git-upload-pack (GIT_TRACE on this
    host's git), so no `-c` value reaches it. `GIT_NO_LAZY_FETCH=1` (line 126)
    does not cover the unpatched-git case, since a git without the fix does not
    read it. Not run: the network case, and the unpatched-git case (this host's
    Ubuntu git carries the upload-pack fix). Confidence: high on the mechanism, low
    on likelihood (it needs a folder the other party can read back, or git older
    than the fix).
  Remediation: Optional. Say in hooks/README.md that the folder's own config
    chooses where the fetch goes and what it copies in; or drop `file` from
    GIT_ALLOW_PROTOCOL if local remotes are not a use case (the suite would then
    need its own override), which also closes the unpatched-git case.
  Status: found 2026-12-01 at a063501; last checked 2026-12-01 at 3ce41f8

[NOTE] hooks/session-start-upstream.sh:141-145, 166 — the fetch moves the
upstream's remote-tracking ref whenever any session starts in the repository,
including the `claude -p "/code-review high"` child that /codereview launches
after its Step 3 (the d400b50 review confirmed `-p` sessions run this SessionStart
hook, `hook_started SessionStart:startup`). That ref is the review base, which
bin/codereview-marker resolves by name on every call, so an upstream push from
another machine during a review leaves the Step 8 marker bound to a diff the Step
2 review did not read, and a `--force-with-lease` push no longer protects the
commits that arrived. Neither repo-config skip changes this: the zat.env repo
sets no risky key at local scope and names no remote starting with "-", so its
session-start fetch still moves origin/main mid-review.
  Attack vector: no adversary. Another machine (the case the hook exists for)
    pushes commit U while a review runs here. The child session's fetch moves
    origin/main, so /security's file list (Step 5), the external reviewers' diff
    (Step 5.5), and the marker (Step 8) use the new base while the inline review
    used the old one. The marker then covers the reviewed changes plus the reversal
    of U. A plain push is refused as non-fast-forward, but `git push
    --force-with-lease` now matches its lease and discards U, the case git-push(1)
    warns about. If the upstream was rewound instead, the marker vouches for
    commits the review did not read, and the push re-publishes them as a
    fast-forward.
  Evidence: claude/skills/codereview/SKILL.md Step 2 (the review diff), the child
    launch after Step 3 (line 532), and the Step 8 marker write;
    `codereview-marker base` prints `origin/main`, not a commit. The hook has no
    check for a non-interactive session and no environment opt-out, and zat.env's
    own config holds only global-scope RISKY_KEYS entries (aliases and a
    credential helper). Confidence: medium that a `-p` session moves the base
    mid-review, low on likelihood.
  Remediation: have /codereview record `git rev-parse "$(codereview-marker base)"`
    at Step 2 and refuse to write the marker when the base has moved by Step 8,
    telling the user to re-run; or give the hook an opt-out that /codereview sets
    when it launches the child. Name the force-with-lease interaction beside the
    hook in README.
  Status: found 2026-12-01 at d400b50; last checked 2026-12-01 at 3ce41f8

[NOTE] zat.env-install.sh:76 — the installer sets `core.excludesfile` to the
repo's ignore-global on every run, replacing any global ignore file the user
already had, with no message, so the patterns that file held, secret patterns
included, stop applying in every repository.
  Status: found 2026-11-13 at 9702e80; last checked 2026-12-01 at d400b50; carried, not re-checked

[NOTE] zat.env-install.sh:200, 218 — every settings.json write creates a new file
at the process umask and moves it into place (also lines 232, 290, 299, 308, 330,
376, 393, 411, 433), so a settings.json the user restricted to 0600 comes back
0644 or 0664 on each run, and the directories the script creates with `mkdir -p`
(lines 86, 97, 117) take the same umask.
  Status: found 2026-10-13 at 0ccfae7; last checked 2026-12-01 at d400b50; carried, not re-checked

[NOTE] zat.env-install.sh:199-201, 218, 232, 362-377 — the installer writes `{}`
only when settings.json is missing; on one that exists but is empty or holds only
white space, every jq step exits 0 with no output, so each step moves an empty
file into place and prints its success line, "Added pre-push hook (Bash, Monitor,
and PowerShell)" included, and the run ends with no hook, permission,
classifyAllShell, or sync-off entry written.
  Status: found 2026-11-13 at 9702e80; last checked 2026-12-01 at d400b50; carried, not re-checked

[NOTE] claude/references/networking.md:13-14 — the bind commands that replaced the 0.0.0.0 rule,
which claude/global-claude.md:108 points to, put `$(tailscale ip -4)` directly in the bind
argument, and that command prints nothing when the Tailscale daemon is stopped or unreachable, so
the service binds every interface instead.
  Status: found 2026-11-13 at 9702e80; last checked 2026-11-13 at 9702e80; carried, not re-checked

[NOTE] claude/global-claude.md:112 — the convention every session loads says "`.env` files are
globally gitignored", but the global excludes file the installer sets (zat.env-install.sh:76,
gitconfig/ignore-global:10) ignores only files named exactly `.env`, so `.env.local`,
`.env.production`, and similar names that frameworks use for secrets are not ignored.
  Status: found 2026-11-13 at 9702e80; last checked 2026-11-13 at 9702e80; carried, not re-checked

[NOTE] claude/skills/security/SKILL.md:91-93 — the secret-history step has the model paste a file
name into `git log -p --follow -3 <file>`, with no `--` before it, and the names come from the
repository, so a committed path that begins with `--output=` makes git empty a file of the
committer's choosing, and a name holding `$(...)`, a backtick span, or a single quote runs a command
when pasted inside quotes.
  Status: found 2026-11-12 at 721b632; last checked 2026-11-13 at 9afc578; carried, not re-checked

[NOTE] claude/skills/security/SKILL.md:67-68, 93 — the changes-only diffs and the secret-history
command read git's diff output, which honors the repository's own .gitattributes, so a text file
marked `-diff` or `binary` shows only as "Binary files a/<f> and b/<f> differ": a secret committed
and later removed in such a path never reaches the history check, and a changes-only scan cannot
see what changed in it.
  Status: found 2026-11-13 at 9afc578; last checked 2026-11-13 at 9afc578; carried, not re-checked

[NOTE] claude/skills/security/SKILL.md:19, 63-76 — the scope argument is substituted into the
skill's own prompt, inside a backtick code span at line 19 and again at line 63, and /codereview
fills it with repository file names, so a committed name that holds a backtick puts the rest of its
text among the scan's instructions, and a file named `post-fix` or `changes-only` switches the
scan's mode.
  Status: found 2026-11-12 at e3b6b5f; last checked 2026-11-13 at 9afc578; carried, not re-checked

[NOTE] claude/skills/security/SKILL.md:52-59, 185-205 — Step 1 reads SECURITY.md, CODEREVIEW.md,
and SPEC.md, and Step 5 writes SECURITY.md, by name, with no check that each is a regular file, so
a review file committed as a symlink points the scan's read, and any write that follows the link,
at a file outside the repository; bin/spec-backlog-apply.sh refuses exactly this for BACKLOG.md
(lines 60-62, 158-161).
  Status: found 2026-11-12 at e3b6b5f; last checked 2026-11-13 at 9afc578; carried, not re-checked

[NOTE] claude/skills/security/SKILL.md:159-168 — a carried NOTE is cut to one sentence and its
Status line, and when its file returns to a scan's scope the re-check starts from that sentence:
nothing tells the scan to read the finding's last full text (the cases its evidence lists, its
attack vector, its remediation) from SECURITY.md's history before re-checking it or reporting it
resolved.
  Status: found 2026-11-12 at 721b632; last checked 2026-11-13 at 9afc578; carried, not re-checked

[NOTE] claude/skills/codereview/SKILL.md:115-126, 148, 175 — External-Only Mode pastes the range
into shell commands, inside double quotes in Step E.2 and bare in Steps E.3 and E.4, and git
accepts shell syntax in branch names, so a branch name someone else chose can run a command as the
user.
  Status: found 2026-11-07 at 1d1b5da; last checked 2026-11-13 at 9afc578; carried, not re-checked

[NOTE] claude/skills/codereview/SKILL.md:213-219, 576-582 — a finding carried into a review goes to
/codefix with its suggested fix even when its file is outside the diff, and a carried finding's
text is repository content: CODEREVIEW.md's prior entry, or a SECURITY.md finding that /security
carries without re-checking it (claude/skills/security/SKILL.md:163-168), so a planted finding can
steer a fix outside the visible diff.
  Status: found 2026-11-07 at 895c3d3; last checked 2026-11-13 at 9afc578; carried, not re-checked

[NOTE] claude/skills/codereview/SKILL.md:248, 492 — the review diffs honor the repository's own
.gitattributes, so a text file marked `-diff` or `binary` reaches every diff reader as "Binary
files a/<f> and b/<f> differ", while the marker hash still binds its content (the external-mode
diffs at lines 148 and 175 do the same).
  Status: found 2026-10-13 at 6c9741a; last checked 2026-11-13 at 9afc578; carried, not re-checked

[NOTE] claude/skills/codereview/SKILL.md:481-485 — the secret-in-diff guard relies on a step that
reports secrets, and in a full-tier review no step is told to look for them in plain markdown, so a
key added to a markdown file goes to the external reviewers with the diff.
  Status: found 2026-10-02 at c03a14c; last checked 2026-11-13 at 9afc578; carried, not re-checked

[NOTE] claude/skills/codereview/SKILL.md:426-430, 458-462 — the model extracts the commit field of
SECURITY.md's META footer and pastes it into shell commands, so codereview-marker's leading-dash
check (bin/codereview-marker:152) runs only after the shell has expanded the value.
  Status: found 2026-10-02 at c03a14c; last checked 2026-11-13 at 9afc578; carried, not re-checked

[NOTE] claude/skills/codefix/SKILL.md:42-45 — /codefix takes every BLOCK and WARN anywhere in
CODEREVIEW.md as its spec, including those under `## Prior review carried forward (uncommitted; not
current findings)`, so a finding there skips the filters /codereview applies to its own.
  Status: found 2026-11-12 at 721b632; last checked 2026-11-12 at 721b632; carried, not re-checked

[NOTE] claude/skills/pr/SKILL.md:185, 200-210 — the read that condition 4 gives for pulled PR
changes (`git log -p "${REVIEWED_UP_TO}..HEAD"` or `/codereview external "${REVIEWED_UP_TO}"`, also
at README.md:470-472 and 838) can be emptied by the pulled commits themselves, through a `-diff`
attribute or a moved `reviewed_up_to`; the fix is deferred with BACKLOG
`pr-merge-reviewed-changes-hash`.
  Status: found 2026-11-07 at 03aacf2; last checked 2026-11-07 at 1d1b5da; carried, not re-checked

[NOTE] claude/skills/pr/SKILL.md:11, 159-176 — /pr status and inspect pass PR bodies, comments, and
review text, which anyone who can comment on the PR writes, into a fork whose `allowed-tools`
pre-approves `Bash(*)`, and the skill never says that text is data.
  Status: found 2026-11-07 at 03aacf2; last checked 2026-11-07 at 1d1b5da; carried, not re-checked

[NOTE] claude/skills/pr/SKILL.md:232-240 — the `--match-head-commit` guard ahead of the merge
applies only when `gh pr merge --help` lists the flag, and this host's gh 2.4.0 (Ubuntu 22.04's
package) does not, so a commit pushed between the head check and `gh pr merge` merges unreviewed.
  Status: found 2026-11-07 at 895c3d3; last checked 2026-11-07 at 1d1b5da; carried, not re-checked

[NOTE] bin/spec-backlog-apply.sh:64, 158-162 — the symlink guard checks only the last path
component, and the script resolves BACKLOG.md against the caller's working directory, so a run from
inside a tracked directory link creates and fills a BACKLOG.md outside the repo.
  Status: found 2026-11-07 at d12ce05; last checked 2026-11-07 at 1d1b5da; carried, not re-checked

[NOTE] hooks/pre-push-codereview.sh:80-137, 255-258, 272-273 — past the bounds 82379d2 put on its
heredoc tracking (16 quoted markers, 256-character delimiter words, the 1,024-character fallback
cutoff), and after a few delimiter spellings or a comment line that ends in a backslash, a push that
bash runs reads as no push.
  Status: found 2026-11-03 at f564cd4; last checked 2026-11-07 at d12ce05; carried, not re-checked

[NOTE] hooks/pre-push-codereview.sh:218-240, 247-277, 282-310, 330-398 — the walker misses a push in
some spellings that are not wrappers (quoted or escaped `git` and `push`, `coproc`, `timeout 1.5m`,
aliases, brace expansion, an escaped operator inside a word), and a statement can run before the
push inside a value the hook steps past.
  Status: found 2026-11-03 at 8e8dee7; last checked 2026-11-07 at d12ce05; carried, not re-checked

[NOTE] hooks/pre-push-codereview.sh:487-525 — two spellings make the hook judge a repo other than
the one git pushes from: a layout whose config sets `core.worktree`, and `git -C - push`, where
`cd -P -- -` goes to $OLDPWD.
  Status: found 2026-10-02 at c03a14c; last checked 2026-11-07 at d12ce05; carried, not re-checked

[NOTE] hooks/pre-push-codereview.sh:94-152, 188-240, 295-310 — the hook's run time grows with the
square of the command's length in a few shapes (a long quoted word it steps over, a long run of
trailing backslashes, many quoted heredoc markers), so a long command can outlast the 30 s timeout
and then runs, since the gate entries set no `onFailure` (accepted risk).
  Status: found 2026-10-13 at 6c9741a; last checked 2026-11-07 at d12ce05; carried, not re-checked

[NOTE] hooks/pre-push-codereview.sh:337, 461 — the walker treats only a token named `git`, or a
path ending in /git, as git, so `git.exe push` (which runs git in Git Bash) passes the gate, and
`gh` has the same gap; listed for a decision.
  Status: found 2026-10-13 at 6c9741a; last checked 2026-11-07 at d12ce05; carried, not re-checked

[NOTE] hooks/pre-push-codereview.sh:845-848 — the skip marker is honored at any age and for any
diff, ahead of push_sends_commits_outside_head, so a marker left by a tag-only or terminal push lets
a later unreviewed agent push through; deferred to BACKLOG.md (skip-marker-bound-to-diff).
  Status: found 2026-10-02 at c03a14c; last checked 2026-11-07 at d12ce05; carried, not re-checked

[NOTE] claude/skills/spec/SKILL.md:8-9 — since 6f43afe made the frontmatter parse, /spec is an
inline, model-invocable skill whose `allowed-tools` grants `Bash(*)`, Write, and Edit for the rest
of the turn that invokes it.
  Status: found 2026-10-02 at c03a14c; last checked 2026-11-07 at 1d1b5da; carried, not re-checked

[NOTE] bin/review-external.sh:276-278 — without bc, `_calc` splices the cost expression into awk
program text, and awk's `system()` runs commands, so a non-integer operand would execute as the
user; `_count` is the only guard.
  Status: found 2026-10-13 at 6c9741a; last checked 2026-10-13 at 6c9741a; carried, not re-checked

[NOTE] bin/codereview-marker:131-144 — the security surface keeps agent-instruction markdown only by
a fixed name list, so markdown that agents read as instructions under other names
(claude/references/*.md, a skill's references/, `@`-imported files) counts as plain documentation.
  Status: found 2026-10-02 at c03a14c; last checked 2026-10-13 at 6c9741a; carried, not re-checked

[NOTE] bin/review-external.sh:365 — the long-context price comparison is a bash arithmetic context,
which expands a command substitution hidden in an array subscript; `_count` (lines 284-286) makes
it safe, but no test covers this sink, and the Gemini comparison at line 471 is the same.
  Status: found 2026-10-01 at c6e5cab; last checked 2026-10-13 at 6c9741a; carried, not re-checked

[NOTE] bin/codereview-marker:104-109, 188 — marker_dir ignores mkdir and chmod failures and checks
neither the directory's owner nor whether it is a symlink, and `write` follows a symlinked marker
path; deferred to BACKLOG.md (marker-dir-ownership-check).
  Status: found 2026-10-02 at c03a14c; last checked 2026-10-13 at 6c9741a; carried, not re-checked

[NOTE] bin/codereview-marker:170-178 — the marker hashes only the net diff against the base, so a
secret committed and then deleted inside the pushed range ships in history without review; deferred
to BACKLOG.md (push-gate-net-diff-secret).
  Status: found 2026-10-02 at c03a14c; last checked 2026-10-13 at 6c9741a; carried, not re-checked

[NOTE] claude/skills/pr/SKILL.md:152 — the PR template puts free text derived from commit messages
inside double-quoted shell arguments, where backticks or `$(...)` run as commands under the skill's
`Bash(*)` grant.
  Status: found 2026-10-02 at c03a14c; last checked 2026-11-07 at 1d1b5da; carried, not re-checked

[NOTE] tests/test-review-external.sh:112-118 — the invalid-key tests (also lines 287-294) send the
caller's unpushed commit subjects to api.openai.com and generativelanguage.googleapis.com.
  Status: found 2026-10-01 at 379af38; last checked 2026-10-02 at c03a14c; carried, not re-checked
```

Resolved: the grep-dependency NOTE (hooks/session-start-upstream.sh:69-74, 82-87 at
a063501). 3ce41f8 matches each scan's output with a bash `case` (lines 73-78 and
86-94), so the hook runs no grep; tests/lint-skills.sh:2195-2221 pins the `case`
lines and forbids a pipe to grep, and the suite runs both padded repos with a
`grep -q` shim first on PATH (tests/test-session-start-upstream.sh:305-327,
449-456). Against the HEAD hook with that shim first on PATH, the padded
RISKY_KEYS repo and the padded option-shaped promisor repo were both skipped (no
output, no command, origin/main unmoved); the 2 MB scan took 160 ms. The `case`
patterns translate the old greps faithfully: the old promisor grep took any run of
white space before the leading `-` and the new pattern takes one space, but a value
that begins with white space reaches git's lazy fetch as an argument git does not
read as an option. 71642c0 committed the tree the prior entry's second post-fix
pass checked (the hook was 180 lines in both), so that pass's resolutions stand.
The comment at line 125 and CLAUDE.md:37 still say only git 2.45 and later read
`GIT_NO_LAZY_FETCH`, which understates where the second guard applies (this host's
Ubuntu git 2.34.1 reads it through a distro backport); not a finding. The new
test-suite NOTE predates this range: the `--global` writes arrived in f79334b
(credential.helper, core.sshCommand) and a063501 (core.alternateRefsCommand). The
remaining 34 NOTEs are carried with their Status lines unchanged; their files are
outside this scope.

### Coverage

All eight dimensions were reviewed for the four files at HEAD 3ce41f8; the working
tree was clean throughout.

- Read in full: hooks/session-start-upstream.sh (187 lines),
  tests/test-session-start-upstream.sh (587 lines), CLAUDE.md (85 lines; the range
  changed only line 37), and the a063501..HEAD diffs of all four files.
  tests/lint-skills.sh: read its helpers (lines 15-43) and its session-start
  section (lines 2148-2254). The range changed nothing else in it, and the prior
  scan's whole-file search for constructs that run repository content, reach the
  network, or write files covers the rest.
- Probe, under the scratchpad (script in scripts-3ce4, data in the new
  probe-3ce4-recheck directory), local file transport only, scratch HOME,
  `GIT_CONFIG_NOSYSTEM=1`: the padded RISKY_KEYS repo and the padded option-shaped
  promisor repo with a `grep -q` shim first on PATH, and the remote-URL copy
  against a stand-in private repository. No suite ran, no probe touched the live
  settings, git config, or HOME, and no probe made a network call. A second probe,
  of where `git config --global` writes under `XDG_CONFIG_HOME` and
  `GIT_CONFIG_GLOBAL` with a scratch HOME, was declined by the permission system
  and not retried; the test-suite NOTE rests on git-config(1) and git(1) as
  installed here.
- Considered, not a finding: the branch and upstream names reach Claude through
  additionalContext, and a prepared folder chooses both, but refnames hold no
  spaces, and the same folder's CLAUDE.md and project SessionStart hooks (which
  hooks/README.md says run alongside this one) reach the session with far more
  room. A merge value that carries a destination (`+refs/heads/x:refs/heads/y`)
  reaches the fetch as a refspec after `--end-of-options`; it can write only refs
  in the folder that set it. `GIT_CONFIG` in the user's environment points every
  `git config` call in the hook at the file it names (git-config(1)), so the scans
  would miss the repo's own keys, but the branch lookups at lines 57-58 read the
  same file, and unless it names the branch's remote and merge the hook exits
  before the fetch.
- Not verified: git other than 2.34.1, Windows, and macOS; the network legs and
  the unpatched-git leg of the remote-URL NOTE. `fetch.bundleURI`, which git
  versions with bundle-URI support read from the repo's config during a fetch, is
  not in RISKY_KEYS; this host's git predates bundle URIs, so what a repo-set value
  would fetch or contact was not checked.

Git history checked for secrets: `git log -p --text a063501..HEAD` for the four
files and `git log -p --text --follow -3 -- hooks/session-start-upstream.sh`,
pattern-scanned for OpenAI, Anthropic, Google, GitHub, AWS, Slack, and Tailscale
keys, private-key headers, and generic key/token/secret/password assignments. No
hits. None of the four files carries a `diff` or `binary` attribute. PII: none in
the four files; the suite's only address is test@example.invalid.

### Accepted Risks

- **`/pr merge` cannot tell reviewed commits from later ones** (claude/skills/pr/SKILL.md, review
  gate conditions 3 and 4): a commit pulled from the PR after the review, or pushed with
  `codereview-skip`, passes the gate. The skill and README state the gap and name a read for pulled
  changes. Deferred 2026-11-07 to BACKLOG `pr-merge-reviewed-changes-hash`.
- **Review files decide review depth** (claude/skills/codereview/SKILL.md, Steps 1, 2, 5, and 6):
  CODEREVIEW.md and SECURITY.md edits inside the reviewed commits can anchor a refresh, mark
  findings accepted, or skip a security scan, and the review diff excludes those files. Needs a
  hostile committer in the reviewed range. Deferred 2026-11-07 to BACKLOG
  `review-files-set-review-depth`.
- **Gate follows `git -C <path>` before approval** (hooks/pre-push-codereview.sh,
  `enter_push_target`): the hook runs `git diff` in the repo a `-C` names before the command is
  approved, so that repo's config (`core.fsmonitor`, `diff.external`) chooses what runs. Accepted
  2026-11-07, following the 2026-11-03 decision to stop patching the tokenizer: the next gate change
  is the heredoc-aware rewrite (BACKLOG `push-gate-quoted-text-false-positive`). If revisited,
  pinning `-c core.fsmonitor= -c diff.external=` on the hook's git calls is the small mitigation.
- **Gate judges only refs spelled on the command line** (hooks/pre-push-codereview.sh): fetched
  refs, refs chosen by config (`remote.<name>.push`, `push.default=matching`), git's abbreviated
  options, `--repo -d`, `--mirror`, and `--recurse-submodules=on-demand` can still send unreviewed
  commits. Accepted 2026-11-07 under the advisory-gate threat model of the detection entry below; a
  git-native pre-push hook, which receives the exact refs, is the structural fix.
- **No `onFailure: block` on the gate entries** (zat.env-install.sh): a hook that times out,
  crashes, or cannot start lets the command through. Accepted 2026-11-07: the hook runs on every
  shell command, so `block` would refuse every shell command while the script is missing, including
  the ones needed to fix it.
- **Submodule `ignore = all` hides pointer changes** (bin/codereview-marker): the marker hash, the
  uncommitted check, the security surface, and the review diff all miss a pointer change in such a
  submodule. Accepted 2026-11-07: zat.env has no submodules, and the setting has to be chosen in the
  repo's own config.
- **Allow list grants general-purpose interpreters** (`zat.env-install.sh:248-291`):
  `Bash(python3 *)`, `Bash(node *)`, `Bash(pip *)`, `Bash(make *)`, and `Bash(git *)` each reach
  arbitrary execution. The deny entries are prefix matches and cannot enumerate every spelling.
  Accepted 2026-08-20 because README.md:224 and the script comment (lines 243-247) state plainly that
  the deny list is a speed bump. `autoMode.classifyAllShell` sends these commands through the
  classifier in auto mode, so the risk as accepted applies to the other permission modes. The Linux
  host has the setting (verified 2026-10-01, 2026-10-13, 2026-11-03, 2026-11-07, 2026-11-13, and 2026-12-01),
  and so did the Windows host (verified 2026-10-13). The hook's `git diff` before approval (its own
  entry above) is not covered by this, because it runs ahead of the classifier.
- **Venv-activation chains auto-approved outside auto mode** (hooks/allow-venv-source.sh:20-24): in
  default, acceptEdits, plan, and dontAsk modes, the hook returns allow for `. .venv/bin/activate &&
  <anything>`, including pipes, `$(...)`, and further commands. The user kept this behavior on
  2026-10-01 when approving the auto-mode fix, as recorded in CODEREVIEW.md Accepted Risks. The hook
  exists to avoid the eval-like-builtin prompt, and its reach matches the accepted interpreter grants
  in those modes.
- **Third-party model findings reach a code-modifying agent** (`bin/review-external.sh` tagging loops
  at lines 380-386, 483-489, and 544-550): a model steered by attacker-authored code under review can
  emit a correctly tagged finding line that /codefix consumes as a spec. The own-tag demux added in
  379af38 closes the status channel only. It does not limit what a model writes on its own stdout.
- **PII in source files** (hw-bootstrap.sh, LICENSE, NOTICE, README.md, and other references to
  `peterzat`): inherent to a personal dotfiles repo. Reviewed and accepted.
- **Vendor `curl | bash` installers** (hw-bootstrap.sh: NodeSource line 86, Tailscale line 209, Claude
  Code line 217): remote code execution by design over HTTPS to first-party vendor domains, which is
  the documented purpose of a bootstrap script. Not checksum-pinned, consistent with first-party
  supply-chain trust on this box.
- **Predictable `/tmp/cuda-keyring.deb` path** (hw-bootstrap.sh:184-189): `curl -o` to a predictable
  path, then `sudo dpkg -i`. A TOCTOU vector only on a multi-user host; immaterial on the documented
  single-user target. The three service accounts on the Linux host run with PrivateTmp=yes and cannot
  reach it (verified 2026-10-01).
- **Pre-push gate detection is heuristic, not a shell parser** (hooks/pre-push-codereview.sh): the
  walker misses a push inside an interpreter (`bash -c`, `eval`), behind a wrapper that takes a
  non-numeric argument (`sudo -u bob`, `env -u X`, `xargs -a f`, `flock`), or behind a prefix whose
  quoted value holds whitespace (`GIT_SSH_COMMAND="ssh -i key" git push`). Each lets a push bypass the
  advisory codereview gate. Accepted under the advisory-gate threat model. The hook is intentionally
  simple and biased toward over-detection. Since 600d074 the plain `env`, `command`, `xargs`,
  absolute-path, and env-var-prefix spellings this entry used to list are detected, and since 49ecf37
  a `v[0-9]` branch no longer reads as a tag. Re-checked at f564cd4: the interpreter and wrapper
  examples still pass, and a prefix whose quoted value holds whitespace, mixed quotes included, is
  now detected (a prefix holding a substitution with nested quotes is still missed, walker NOTE; and
  after 82379d2, one after a token over 1,024 characters that holds both quote kinds or a
  backslash, or after a comment line that ends in a backslash, regression NOTE). This does not
  cover a recognized push checked against the wrong ref or the wrong repo (the command-line refs
  entry above and the target-repo NOTE), a spelling that is not a wrapper (the walker and regression
  NOTEs), or a recognized push whose hook times out or fails (the tokenizing NOTE and the
  `onFailure` entry above). Whether the Windows spelling `git.exe push` belongs here is open (NOTE
  above).
- **Diff content forwarded to third-party APIs** (`bin/review-external.sh`): when configured, the full
  git diff goes to OpenAI and Google, so any secrets in the diff would be exposed. Sending the diff is
  the script's explicit purpose, and the user opts in by configuring keys. Since 253ad52, /codereview
  Step 5.5 skips the providers when the review reports a secret in the diff (see the markdown gap NOTE
  above); /codereview external has no such check.

---
*Prior review (2026-12-01, scope: paths, at a063501, then post-fix on the tree
committed as 71642c0): the same four files for f79334b..a063501; 0 BLOCK / 0 WARN /
37 NOTE after two /codefix cycles, no secrets. It closed the three hook WARNs it
opened (the repo's remote and merge values reaching `git fetch` as options, a
partial clone's lazy-fetch child running maintenance and `core.fsmonitor`, and an
option-shaped promisor name reaching git's own lazy fetch) and opened the
grep-dependency NOTE this scan resolves.*

<!-- SECURITY_META: {"date":"2026-12-01","commit":"3ce41f8476b3aa75fee4b17a80fbc4c6aca7b167","scope":"paths","scanned_files":["CLAUDE.md","hooks/session-start-upstream.sh","tests/lint-skills.sh","tests/test-session-start-upstream.sh"],"block":0,"warn":0,"note":37} -->
