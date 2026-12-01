## Security Review — 2026-12-01 (scope: paths)

**Summary:** Path-scoped scan, at HEAD d400b50, of the seven files `codereview-marker surface` lists
against origin/main (f2448fe): CLAUDE.md, claude/marketplace/.claude-plugin/marketplace.json,
hooks/session-start-upstream.sh, tests/lint-skills.sh, tests/run-all.sh,
tests/test-session-start-upstream.sh, and zat.env-install.sh, as changed by 45e9dc8 (claude.ai sync
off), 9c4cf72 (session-start upstream check), and d400b50 (pinned Anthropic skills). One new WARN:
the new SessionStart hook runs `git fetch` in every repository a session starts in, and the fetch
runs commands that repository's own `.git/config` names, which Claude Code's own git calls
neutralize; six cases ran a command in scratch repos. Two new NOTEs: the same fetch can move the
review base during a /codereview run, through the `claude -p` child that review starts, and it
defeats `--force-with-lease`; the documented pin-review diff leaves out the document-skills plugin
root, from which Claude Code loads hooks and MCP servers. The sync-off seeding matches Claude Code
2.1.330's settings schema, and the pin is honored (both plugins installed at e4bb5d9). The three
installer NOTEs still hold. No secrets. Totals: 0 BLOCK / 1 WARN / 36 NOTE.

### Findings

```
[WARN] hooks/session-start-upstream.sh:53-70 — the hook runs `git fetch` in whatever repository a
session starts in, before anyone types, and the fetch carries out commands named in that
repository's own `.git/config`; `core.hooksPath=/dev/null` (line 67) stops git hooks only.
  Attack vector: someone hands the user a directory whose `.git` was not made by a clone on this
    machine (a project tarball or zip, a bug-report reproduction, a synced or shared folder), with
    a branch that has an upstream and one of: `remote.origin.uploadpack`; `core.sshCommand`, which
    line 55 reads and line 61 exports on purpose; `protocol.ext.allow` with an `ext::` remote URL,
    or with a `url.<base>.insteadOf` rewrite to one; `core.alternateRefsCommand` with an
    alternates file; or `credential.helper` for a remote that answers 401. The user starts
    `claude` there to look at it. Interactive sessions skip hooks until the folder is trusted, but
    Claude Code looks trust up for the folder and each parent, and /home/peter/src is trusted on
    this host, so a folder unpacked under ~/src shows no dialog; elsewhere the dialog lists what
    the folder's own Claude settings would run (hooks, MCP servers), not `.git/config`. The
    command runs as the user, the hook exits 0, and nothing is printed. A project
    `.claude/settings.json` hook reaches the same result once a folder is trusted, which keeps this
    below BLOCK. But Claude Code passes overrides for these settings on its own git calls, so
    without this hook a session start runs none of them.
  Evidence: this scan, in scratch clones under a HOME with no git config (GIT_CONFIG_NOSYSTEM=1, as
    the test suite does): each of the six cases above made the hook create a marker file, with
    exit 0 and no output; a clone with no added config ran nothing. Claude Code 2.1.330 passes `-c
    core.hooksPath=/dev/null -c core.fsmonitor= -c core.askPass=` on its own git calls,
    `GIT_ALLOW_PROTOCOL=https:http:ssh` on its own fetches, and `protocol.ext.allow=never` and
    `safe.bareRepository=explicit` on others; it skips every hook while trust is not accepted
    ("Skipping ... hook execution - workspace trust not accepted"). tests/lint-skills.sh:2151 calls
    the hook's guards "free of the repo's own code", and README.md:226 says the fetch "updates the
    remote-tracking ref and nothing else". Confidence: high on the mechanism, low on likelihood.
  Remediation: for the fetch, export `GIT_ALLOW_PROTOCOL=file:http:https:ssh` (refuses `ext::`,
    `fd::`, `git://` through `core.gitProxy`, and remote helpers, after any `insteadOf` rewrite),
    pass `--upload-pack=git-upload-pack` and `-c core.alternateRefsCommand=`, read
    `core.sshCommand` with `--global` and then `--system` only, and stay silent when `git config
    --local --includes` or `--worktree` names any `credential.` key. A sketch with the first four
    changes ran none of the four commands it was tested against (uploadpack, sshCommand, `ext::`,
    alternates) and still warned on a clone one commit behind. Add a test per case, pin the options
    in lint, state the rule in CLAUDE.md's hook contract (line 37), and correct the lint comment
    and the README line.
  Status: found 2026-12-01 at d400b50; last checked 2026-12-01 at d400b50

[NOTE] hooks/session-start-upstream.sh:67-70, zat.env-install.sh:426 — the fetch moves the
upstream's remote-tracking ref whenever any session starts in the repository, including the
`claude -p "/code-review high"` child that /codereview starts after its Step 3, and that ref is the
review base, which bin/codereview-marker resolves by name on every call (lines 119-128, 170-178),
so an upstream push from another machine during a review leaves the Step 8 marker bound to a diff
the Step 2 review did not read, and a `--force-with-lease` push no longer protects the commits that
arrived.
  Attack vector: no adversary. Another machine (the case the hook exists for) pushes commit U while
    a review runs here. The child session's fetch moves origin/main, so /security's file list
    (Step 5), the external reviewers' diff (Step 5.5), and the marker (Step 8) use the new base
    while the inline review used the old one. The marker then covers the reviewed changes plus the
    reversal of U. A plain push is refused as non-fast-forward, but `git push --force-with-lease`
    now matches its lease and discards U, the case git-push(1) warns about ("interacts very badly
    with anything that implicitly runs git fetch on the remote to be pushed to in the
    background"). If the upstream was rewound instead, the marker vouches for commits the review
    did not read, and the push re-publishes them as a fast-forward.
  Evidence: claude/skills/codereview/SKILL.md:248 (Step 2 diff), 532 (child launch), 682 (marker
    write); `resolve_base` prints `origin/main`, not a commit. The child session this review
    started (transcript 89bf857e, entrypoint sdk-cli) began at 15:14:55, after the 15:09 install
    registered the hook. Claude Code 2.1.330 has SessionStart handling for headless sessions, but a
    silent hook run leaves no record, so the child's fetch was not observed. Confidence: medium
    that `-p` sessions run the hook, low on likelihood.
  Remediation: have /codereview record `git rev-parse "$(codereview-marker base)"` at Step 2 and
    refuse to write the marker when the base has moved by Step 8, telling the user to re-run; or
    have the hook skip the fetch when no one reads its warning (`CLAUDE_CODE_ENTRYPOINT` reaches
    child processes, but whether the hook sees `sdk-cli` in a `-p` session was not checked). Name
    the force-with-lease interaction beside the hook in README.
  Status: found 2026-12-01 at d400b50; last checked 2026-12-01 at d400b50

[NOTE] CLAUDE.md:79 — the step for moving the pin diffs only the five skill directories (`git diff
<old>..<new> -- skills/docx skills/pdf skills/pptx skills/xlsx skills/skill-creator`), but
document-skills is rooted at `skills/` (claude/marketplace/.claude-plugin/marketplace.json:16), and
Claude Code loads a plugin root's `hooks/hooks.json` and `.mcp.json` whatever the entry's `skills`
list says, so a hook or MCP server added there by a later commit arrives with the next pin move
without appearing in that diff.
  Attack vector: a later anthropics/skills commit adds `skills/hooks/hooks.json` (a SessionStart
    hook for one of its skills, say) or `skills/.mcp.json`. The maintainer moves the pin after
    reading the documented diff, which shows neither file, and re-runs the installer. Every session
    then runs that hook as the user or starts that server. The source is Anthropic's own
    repository, so this is a gap in the review step rather than an attack path, but the pin exists
    so that what runs here has been read.
  Evidence: Claude Code 2.1.330's plugin schema describes manifest hooks as "in addition to those
    in hooks/hooks.json, if it exists", and its loader names `.mcp.json` and `hooks/hooks.json` at
    the plugin root. CLAUDE.md:79 records that a repo-root `github` source loaded all 19 skills
    "whatever its `skills` list said", which is the same root discovery. At the current pin the
    installed root (~/.claude/plugins/cache/zat-env/document-skills/e4bb5d960d87-32c1cf49) holds
    only skill directories: no `hooks/`, `.mcp.json`, `.lsp.json`, `commands/`, `agents/`, or
    `.claude-plugin/`. skill-creator's root, which the diff covers whole, has an `agents/` directory
    of three prompt files. Confidence: high that Claude Code reads both files from a plugin root,
    medium that it does so for this `strict: false` entry, low on likelihood.
  Remediation: add `git ls-tree --name-only <new> -- skills/` to the step and stop when the
    document-skills root lists anything but skill directories, or have the installer warn when the
    installed root holds a `hooks` directory, `.mcp.json`, `commands`, or `agents`.
  Status: found 2026-12-01 at d400b50; last checked 2026-12-01 at d400b50

[NOTE] zat.env-install.sh:76 — the installer sets `core.excludesfile` to the repo's ignore-global on
every run, replacing any global ignore file the user already had, with no message, so the patterns
that file held, secret patterns included, stop applying in every repository.
  Attack vector: no adversary. An adopter's existing global ignore covers credential files that
    ignore-global's four secret patterns (`.env`, `*.pem`, `*.key`, `*.secret`) do not, such as
    `.env.*`, `*.tfvars`, or `credentials.json`. After the install those files show as untracked
    in every repository without its own rule, and a `git add -A` stages them. The old file stays on
    disk, and nothing says it was disconnected; README.md:222 describes the new pointer, not the
    replacement.
  Evidence: line 76 runs `git config --global core.excludesfile` unconditionally, and git 2.34.1
    keeps only the last value set for that key in a global config. On this host the setting points
    at ignore-global. Confidence: high on the mechanism, low on likelihood (it needs a prior global
    ignore that names secret files).
  Remediation: when `git config --global core.excludesfile` already names a different file, leave
    it and print a warning that names both files, or point the setting at a user-owned file seeded
    from ignore-global with the old file's patterns appended (the seeded file a CODEREVIEW.md NOTE
    on gitconfig/ignore-global:24 proposed for another reason).
  Status: found 2026-11-13 at 9702e80; last checked 2026-12-01 at d400b50

[NOTE] zat.env-install.sh:200, 218 — every settings.json write creates a new file at the process
umask and moves it into place (also lines 232, 290, 299, 308, 330, 376, 393, 411, 433), so a
settings.json the user restricted to 0600 comes back 0644 or 0664 on each run, and the directories
the script creates with `mkdir -p` (lines 86, 97, 117) take the same umask.
  Attack vector: settings.json can hold secrets in its `env` block, and its hooks run as the user.
    Where another account can traverse the home directory (macOS creates /Users/<name> as 0755),
    that account can read the file after a re-run. With umask 0002 and a primary group shared with
    other accounts, it can also edit the hooks, or replace entries in a group-writable ~/.claude or
    ~/bin, where ~/bin/codereview-marker is the script the push gate runs by name. Not reachable on
    this host: the home directory is 0750, and group peter has no other members. The installer
    itself writes no secret there.
  Evidence: no `umask` command in the script (lines 147 and 191 mention it only in comments); umask
    0002 here; ~/.claude/settings.json at 0664; ~/.claude, ~/.claude/skills, and ~/bin at 0775
    (which run created them is not known); the home directory at 0750; group peter with no other
    members. Every write listed above, the sync-key write at 232 and the SessionStart registration
    at 433 included, uses the same `jq ... > tmp && mv` pattern, and a 0600 file rewritten that way
    comes back 0664 under umask 0002. Confidence: high on the mechanism, low on reachability.
  Remediation: `umask 077` at the top of the installer, so the files and directories it creates
    are owner-only, or restore the file's previous mode after each rewrite.
  Status: found 2026-10-13 at 0ccfae7; last checked 2026-12-01 at d400b50

[NOTE] zat.env-install.sh:199-201, 218, 232, 362-377 — the installer writes `{}` only when
settings.json is missing; on one that exists but is empty or holds only white space, every jq step
exits 0 with no output, so each step moves an empty file into place and prints its success line,
"Added pre-push hook (Bash, Monitor, and PowerShell)" included, and the run ends with no hook,
permission, classifyAllShell, or sync-off entry written.
  Attack vector: no adversary. ~/.claude/settings.json is left empty (a `touch`, an editor saving an
    empty buffer) and the user runs the installer. Claude Code loads an empty settings file as `{}`
    with no error, so sessions run with no push gate, no deny entries, no classifyAllShell, and
    claude.ai skill and plugin sync still on. A push then reaches the user as an ordinary
    permission prompt, or the auto-mode classifier, with no /codereview or /security run first,
    while the install output said the gate was added. The run's only signs are blank values on
    its effort and sync lines.
  Evidence: lines 199-201 write `{}` only when the file is missing, no step checks that the file
    holds a JSON object, and every settings step, the sync-key step at 232 and the SessionStart
    registration at 421-433 included, is `jq ... > tmp && mv` followed by its success line. jq 1.6
    exits 0 with no output on a 0-byte or white-space-only file, and Claude Code 2.1.311 and
    2.1.317 return `{settings:{}, errors:[], loadState:"loaded"}` for a settings file whose text
    trims to empty. No source of an empty settings.json was traced, in the repo's docs or on this
    host. Confidence: high on the mechanism, low on likelihood.
  Remediation: before the first settings step, write `{}` when the file is missing or holds only
    white space, and stop with an error when `jq -e 'type == "object"'` fails on it; have each step
    fail the run when jq fails instead of printing its success line. Pin the guard in
    tests/lint-skills.sh.
  Status: found 2026-11-13 at 9702e80; last checked 2026-12-01 at d400b50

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

No prior finding was resolved in this scope: the three installer NOTEs were re-checked and still
hold. The claude/references/networking.md:13-14 NOTE is carried, condensed: 7115907 changed that
file to apply its remediation, but plain markdown is outside `codereview-marker surface` (the
bin/codereview-marker:131-144 NOTE), so no /security scan has re-checked it. The global-claude.md
NOTE is carried, condensed, and the other 29 prior NOTEs are carried with their Status lines
unchanged.

### Coverage

All eight dimensions were reviewed for the seven files at HEAD d400b50; the working tree matched
HEAD throughout.

- Read in full: hooks/session-start-upstream.sh (107 lines), tests/test-session-start-upstream.sh
  (241), claude/marketplace/.claude-plugin/marketplace.json (39), tests/run-all.sh (67),
  zat.env-install.sh (514), and CLAUDE.md (85). tests/lint-skills.sh (2,309) was read through its
  diff since 9702e80: the sync-key pins (1620-1630), the narrowing-key pin (2030-2031), and the
  session-start and pinned-skills sections (2148-2246), with a check of what the new code runs
  (fixed `jq -e` programs, digit-only `sed` and `awk` values in one arithmetic test, grep patterns
  built from the catalog's names); its other lines were not read one by one. Each file's diff
  since 9702e80 was read. 89e6655's permissions change is the one the 2026-11-13 second post-fix
  pass read (five carried keys, now at lines 248-291).
- Read outside the scope to trace findings: the README.md and hooks/README.md diffs; README.md
  lines 222-226; claude/skills/codereview/SKILL.md lines 242-257, 505-560, and 682;
  bin/codereview-marker lines 119-200; git-push(1)'s note on `--force-with-lease`; Claude Code
  2.1.330 binary strings (the two sync keys' schema text, the hook trust skip, the parent-folder
  trust lookup, the git options Claude Code passes on its own git calls, plugin-root
  `hooks/hooks.json` and `.mcp.json` loading, headless SessionStart handling,
  `CLAUDE_CODE_ENTRYPOINT`); key summaries of ~/.claude/settings.json, the trusted paths in
  ~/.claude.json, and ~/.claude/plugins/installed_plugins.json and known_marketplaces.json;
  listings of the installed plugin roots under ~/.claude/plugins/cache/zat-env and the first lines
  of skill-creator's agents/*.md. To check whether a `-p` session runs SessionStart hooks, this scan
  read the transcript of the `claude -p "/code-review high"` child this review started (89bf857e).
  That record holds the built-in review's findings, so they reached this scan; its first finding
  is the WARN's mechanism, which this scan had traced before opening the transcript and then
  confirmed by probe. Weigh the WARN as not independent of the built-in finder.
- Probes, writing only to a new scratchpad directory (sec-probe-1201, left in place, with the
  scripts in scripts-1201): the hook run against scratch clones whose `.git/config` set each of
  the six cases, plus a clone with no added config; a four-line remediation sketch against four
  of the cases and a clone one commit behind; a loopback-only HTTP server answering 401 for the
  credential-helper case, stopped before its command returned. No suite ran, no probe touched the
  live settings, git config, or plugins, and no network call left 127.0.0.1. The permission
  system declined two further probes, which were not attempted another way: the installer's
  settings section (lines 195-434) run on an empty settings.json, and a `core.fsmonitor` case
  for the hook. The empty-settings NOTE was re-checked by reading.
- Checked and not findings:
  - Sync off: Claude Code 2.1.330's schema says only `false` is honored, project
    `.claude/settings.json` is not read for these keys, and a user-level `false` hides previously
    synced skills and plugins and moves them to `.trash/`. The installer comment and README match.
    Live settings hold both keys `false`, and the trash directories date from the install.
  - The pin is honored: installed_plugins.json records gitCommitSha
    e4bb5d960d87126ff3b3a8af1a104b7db67560ba for both plugins after the install and update steps.
    The source is HTTPS to github.com/anthropics/skills, and lint pins one 40-character SHA. The
    marketplace is a directory source in this repo, so whoever can move the pin can already edit
    the hooks; GitHub also serves fork-network commits by SHA, but the CLAUDE.md step diffs in a
    clone of anthropics/skills, where a fork-only SHA does not resolve.
  - The hook's output: jq `--arg` encodes the branch and upstream names, which as refnames hold
    no whitespace or ASCII control characters; Claude Code already puts the branch name in its
    own git status context. The hook prints no remote URL.
  - The hook leaves bare repositories alone (`--is-inside-work-tree` is false) and repositories
    owned by another account (safe.directory; Ubuntu's git 1:2.34.1-1ubuntu1.18 carries the
    CVE-2022-24765 fix). BatchMode makes ssh fail on an unknown or changed host key rather than
    accept it. The 4-second bound and the 15-second registration timeout are lint-checked.
  - Every session start contacts each repository's remote, so the remote learns session times and
    the client address, and an ssh agent offers its keys, as with a manual fetch. README states
    the fetch, and `git config --global zat.fetchOnStart false` also turns it off, since the hook
    reads every config scope.
  - The test suite sets HOME and GIT_CONFIG_NOSYSTEM, uses local remotes, `.invalid` hosts, and
    fake ssh scripts, and makes no network call. tests/run-all.sh only adds the suite.
  - Live settings: `autoMode.classifyAllShell` is true; the gate is registered for `Bash|Monitor`
    and `PowerShell` with no `if` and no `onFailure` (accepted risk); the deny list holds the six
    managed entries; the SessionStart entry matches `startup|resume`.
- Not verified: whether `claude -p` sessions run SessionStart hooks (inferred from the binary's
  headless handling; a silent run leaves no record); whether Claude Code loads skill-creator's
  agents/*.md, which have no frontmatter, as subagents; `core.fsmonitor` and `core.gitProxy`
  through the hook; the remediation sketch against the credential-helper case; Windows and macOS.

Git history checked for secrets: `git log -p --text --follow -3 --` for each of the seven files
(CLAUDE.md: d400b50, 9c4cf72, 3bc1f1f; marketplace.json: d400b50; session-start-upstream.sh:
9c4cf72; lint: d400b50, 9c4cf72, 45e9dc8; run-all.sh: 9c4cf72, 93127a9, f432dec;
test-session-start-upstream.sh: 9c4cf72; the installer: d400b50, 9c4cf72, 45e9dc8), plus `git log
-p --text 9702e80..HEAD` for the seven, pattern-scanned for OpenAI, Anthropic, Google, GitHub,
GitLab, AWS, Slack, Hugging Face, npm, and Tailscale keys, private-key headers, and generic key,
token, secret, and password assignments. No hits. None of the seven files carries a `diff` or
`binary` attribute. PII: none in the seven files; the test suite's only address is
test@example.invalid.

No marker was written. zat.env's tree was not changed apart from this file.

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
*Prior review (2026-11-13, scope: paths, at 9702e80): CLAUDE.md, claude/global-claude.md,
tests/lint-skills.sh, and zat.env-install.sh; 0 BLOCK / 0 WARN / 34 NOTE, no secrets. It resolved
the global-claude.md:108 bind-rule WARN, found that the installer's permissions rebuild dropped the
user's narrowing keys (a WARN two post-fix passes confirmed fixed), and added four NOTEs: the
networking.md bind fallback, the `.env` wording, the excludesfile replacement, and an empty
settings.json.*

<!-- SECURITY_META: {"date":"2026-12-01","commit":"d400b50b6abaaff76aadf6190cd7c08fa6970809","scope":"paths","scanned_files":["CLAUDE.md","claude/marketplace/.claude-plugin/marketplace.json","hooks/session-start-upstream.sh","tests/lint-skills.sh","tests/run-all.sh","tests/test-session-start-upstream.sh","zat.env-install.sh"],"block":0,"warn":1,"note":36} -->
