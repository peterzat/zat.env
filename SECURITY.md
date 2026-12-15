## Security Review — 2026-12-15 (scope: paths)

**Summary:** Path-scoped scan, at HEAD df8e72c with a clean working tree, of the six files
`codereview-marker surface` lists since the last scan (805411e), then a post-fix re-check of
CLAUDE.md, the only file /codefix changed. c590f56 resolves the NOTE on suites that could push from
the real repository: the three suites that create repositories now clear git's own variables first
and stop when `mktemp -d` fails. Neither pass found anything new, and the invalid-key NOTE in
tests/test-review-external.sh is still present. The fix corrects one sentence about `text_match`
(CLAUDE.md:43). It resolves no finding, since none was open in that file. 0 BLOCK / 0 WARN / 41
NOTE, no secrets.

### Findings

```
[NOTE] tests/test-review-external.sh:112-118 — the invalid-key tests (also lines 324-331) send the
caller's unpushed commit subjects to api.openai.com and generativelanguage.googleapis.com, whether or
not the user has configured either provider.
  Attack vector: no adversary; the data leaves the machine without the user's opt-in, which
    everywhere else is a configured key. The tests run in the directory the suite was started from,
    and bin/review-external.sh:259-267 and 306-314 put `git log --oneline @{upstream}..HEAD` from
    there into the request body, so three requests carry the subjects of whatever repository the
    caller is in. CLAUDE.md:34 and 78 have agents run every suite after a skill, hook, or script
    edit, and /codereview runs them at Step 3 and after each /codefix pass.
  Evidence: at df8e72c, with a recording curl stub first on PATH and no network, the same script
    calls produced three request bodies (two for OpenAI, one for Google), each with a COMMITS block
    that held the two unpushed subjects. The call that lines 381-393 make from a directory outside
    any repository sent only the dummy diff, but with GIT_DIR inherited it carried the subjects too.
    That a body crosses the wire before the provider answers 401 is inferred, not observed.
    Confidence: high on the mechanism, low on impact (zat.env's subjects reach GitHub on the next
    push; a private fork, or a run started from a private repository, would send more).
  Remediation: make these calls through the suite's fake curl with a 401 response (`run_fake`,
    lines 812-821), which also removes the network dependency. Changing to ${TEST_DIR} first closes
    only the usual case, because an inherited GIT_DIR still names the repository.
  Status: found 2026-10-01 at 379af38; last checked 2026-12-15 at df8e72c

[NOTE] claude/skills/codereview/SKILL.md:16, 25-52, 249 — /codereview reads a diff, files, and test
output that someone else may have written, with `Bash(*)` pre-approved, and never says that text is
material under review rather than instructions, so text addressed to the reviewer can ask it to
leave out a finding or run a command (claude/skills/codefix/SKILL.md:9, 58-60 has the same gap).
  Status: found 2026-12-15 at 805411e; last checked 2026-12-15 at 805411e; carried, not re-checked

[NOTE] claude/skills/codereview/SKILL.md:586-598 — Step 5.6 starts `claude -p` in the checkout under
review, and print mode skips the workspace trust dialog and loads the checkout's own
.claude/settings.json and .mcp.json, so a hook or MCP server that the change adds runs as the user
while the review is still under way.
  Status: found 2026-12-15 at 974900b; last checked 2026-12-15 at 805411e; carried, not re-checked

[NOTE] claude/skills/codereview/SKILL.md:711-719 — the post-fix security re-check takes its file
list from `codereview-marker surface`, which drops plain markdown (bin/codereview-marker:131-144),
so a /codefix edit to README.md or docs/ reaches the push with no /security pass, though line 718
says no codefix change does; Step 4's doc rule (lines 400-406, 636-638) makes such edits routine.
  Status: found 2026-12-15 at 974900b; last checked 2026-12-15 at 805411e; carried, not re-checked

[NOTE] claude/skills/codereview/SKILL.md:517-527, 660-665 — no rule keeps a secret value out of
CODEREVIEW.md: Step 6's finding format asks for the "specific code or pattern observed", external
and built-in findings keep the text their finder wrote, and the Step 5.5 discard covers only the
local provider's output and only when Step 4 or /security reported the secret, so a credential a
finding quotes is committed in CODEREVIEW.md and outlives the /codefix change that removes it from
the code.
  Status: found 2026-12-08 at 6789892; last checked 2026-12-15 at 805411e; carried, not re-checked

[NOTE] claude/skills/codereview/SKILL.md:517-527 — the secret-in-diff guard relies on a step that
reports secrets, and in a full-tier review no step is told to look for them in plain markdown, so
a key added to a markdown file goes to the cloud reviewers with the diff.
  Status: found 2026-10-02 at c03a14c; last checked 2026-12-15 at 805411e; carried, not re-checked

[NOTE] claude/skills/codereview/SKILL.md:100-127, 149, 176 — External-Only Mode pastes the range
into shell commands, inside double quotes in Step E.2 and bare in Steps E.3 and E.4, and git
accepts shell syntax in branch names, so a branch name someone else chose can run a command as the
user, with or without a range argument.
  Status: found 2026-11-07 at 1d1b5da; last checked 2026-12-15 at 805411e; carried, not re-checked

[NOTE] claude/skills/codereview/SKILL.md:214-220, 642-648 — a finding carried into a review goes
to /codefix with its suggested fix even when its file is outside the diff, and a carried finding's
text is repository content: CODEREVIEW.md's prior entry, or a SECURITY.md finding that /security
carries without re-checking it (claude/skills/security/SKILL.md:163-168), so a planted finding can
steer a fix outside the visible diff.
  Status: found 2026-11-07 at 895c3d3; last checked 2026-12-15 at 805411e; carried, not re-checked

[NOTE] claude/skills/codefix/SKILL.md:42-45 — /codefix takes every BLOCK and WARN anywhere in
CODEREVIEW.md as its spec, including those under `## Prior review carried forward (uncommitted; not
current findings)`, a verbatim copy of what the file held when the review began, so a finding there
skips the filters /codereview applies to its own: Step 1's still-present check and Accepted Risks
downgrade, and Step 6's user-decision hold.
  Status: found 2026-11-12 at 721b632; last checked 2026-12-15 at 805411e; carried, not re-checked

[NOTE] claude/skills/codefix/SKILL.md:73-76 — the syntax check after a fix can run code that the
branch under review chose: `python3 -m py_compile` looks for modules in the current directory
first, so a `py_compile.py` or `enum.py` in the repository root runs as the user, and the file's
name goes into the command, so a name holding `$(...)` runs there too.
  Status: found 2026-12-15 at 974900b; last checked 2026-12-15 at 805411e; carried, not re-checked

[NOTE] claude/skills/codereview/SKILL.md:249, 511, 534 — the review diffs honor the repository's
own .gitattributes, so a text file marked `-diff` or `binary` reaches every diff reader as "Binary
files a/<f> and b/<f> differ", while the marker hash still binds its content (the external-mode
diffs at lines 149 and 176 do the same).
  Status: found 2026-10-13 at 6c9741a; last checked 2026-12-15 at 805411e; carried, not re-checked

[NOTE] claude/skills/codereview/SKILL.md:436-440, 468-472 — the model extracts the commit field of
SECURITY.md's META footer and pastes it into shell commands, so codereview-marker's leading-dash
check (bin/codereview-marker:152) runs only after the shell has expanded the value.
  Status: found 2026-10-02 at c03a14c; last checked 2026-12-15 at 805411e; carried, not re-checked

[NOTE] bin/review-external.sh:327-329 — without bc, `_calc` splices the cost expression into awk
program text, and awk's `system()` runs commands, so a non-integer operand would execute as the
user; `_count` is the only guard.
  Status: found 2026-10-13 at 6c9741a; last checked 2026-12-15 at 974900b; carried, not re-checked

[NOTE] bin/review-external.sh:416 — the long-context price comparison is a bash arithmetic
context, which expands a command substitution hidden in an array subscript; `_count` (lines
335-337) makes it safe, but no test covers this sink, and the Gemini comparison at line 522 is the
same.
  Status: found 2026-10-01 at c6e5cab; last checked 2026-12-15 at 974900b; carried, not re-checked

[NOTE] zat.env-install.sh:76 — the installer sets `core.excludesfile` to the repo's ignore-global
on every run, replacing any global ignore file the user already had, with no message, so the
patterns that file held, secret patterns included, stop applying in every repository.
  Status: found 2026-11-13 at 9702e80; last checked 2026-12-15 at 974900b; carried, not re-checked

[NOTE] zat.env-install.sh:206, 224 — every settings.json write creates a new file at the process
umask and moves it into place (also lines 238, 296, 305, 314, 336, 382, 399, 417, 439), so a
settings.json the user restricted to 0600 comes back 0644 or 0664 on each run, and the directories
the script creates with `mkdir -p` (lines 86, 97, 117) take the same umask.
  Status: found 2026-10-13 at 0ccfae7; last checked 2026-12-15 at 974900b; carried, not re-checked

[NOTE] zat.env-install.sh:205-207, 224, 238, 368-383 — the installer writes `{}` only when
settings.json is missing; on one that exists but is empty or holds only white space, every jq step
exits 0 with no output, so each step moves an empty file into place and prints its success line,
"Added pre-push hook (Bash, Monitor, and PowerShell)" included, and the run ends with no hook,
permission, classifyAllShell, or sync-off entry written.
  Status: found 2026-11-13 at 9702e80; last checked 2026-12-15 at 974900b; carried, not re-checked

[NOTE] hooks/session-start-upstream.sh:57, 141-145 — the fetch's source is the folder's own remote
URL, so a folder someone else prepared decides what every session start reads: a local path copies
one of the user's own repositories into that folder's object store, and a host the folder names
learns when and from where sessions start.
  Status: found 2026-12-01 at a063501; last checked 2026-12-01 at 3ce41f8; carried, not re-checked

[NOTE] hooks/session-start-upstream.sh:141-145, 166 — the fetch moves the upstream's
remote-tracking ref whenever any session starts in the repository, including the
`claude -p "/code-review high"` child that /codereview launches after its Step 3, so an
upstream push from another machine during a review can leave the Step 8 marker bound to a
base the Step 2 review did not read.
  Status: found 2026-12-01 at d400b50; last checked 2026-12-01 at 3ce41f8; carried, not re-checked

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

[NOTE] bin/codereview-marker:131-144 — the security surface keeps agent-instruction markdown only by
a fixed name list, so markdown that agents read as instructions under other names
(claude/references/*.md, a skill's references/, `@`-imported files) counts as plain documentation.
  Status: found 2026-10-02 at c03a14c; last checked 2026-10-13 at 6c9741a; carried, not re-checked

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
```

One prior finding in the six scanned files is resolved, the NOTE on tests/test-codereview-marker.sh
and tests/test-pre-push-hook.sh running their setup in the real repository. The other one, in
tests/test-review-external.sh, is rewritten above as it stands. The other 40 NOTEs are carried, since
their files are outside this scope (none of them changed since the last scan). The full text of the
11 newly condensed ones (claude/skills/codereview/SKILL.md and claude/skills/codefix/SKILL.md) is in
SECURITY.md at fba7773.

### Coverage

All eight dimensions were reviewed for the six files, and each was read in full. No dependency
manifest is in scope. Read for context: bin/review-external.sh, tests/run-all.sh,
tests/test-allow-venv-hook.sh, tests/README.md, the current findings in CODEREVIEW.md, and SPEC.md
(no active spec).

- The isolation fix was checked by reading and by one probe. With GIT_DIR, GIT_WORK_TREE,
  GIT_COMMON_DIR, GIT_INDEX_FILE, and GIT_OBJECT_DIRECTORY naming missing paths, and
  GIT_CONFIG_COUNT and GIT_CONFIG_PARAMETERS malformed, the `unset` line left none of git's
  repository variables set, and a `git -C <dir> init` after it created its repository in `<dir>`.
  The line comes before every other git command in all three suites. `setup_test_repo` is called
  only from the top level of its script, so its `exit 1` stops the suite. No other suite creates a
  repository. The fix also closes the GIT_COMMON_DIR NOTE that CODEREVIEW.md carries for
  tests/test-session-start-upstream.sh:59-60.
- Considered, not a finding:
  - The marker and pre-push suites go on after a `git init` that fails (git before 2.28 rejects
    `-b`). If TMPDIR is also inside the repository, git's search up the tree from the scratch
    directory then finds the real one. It takes both, and neither is usual. Exporting
    GIT_CEILING_DIRECTORIES as the scratch directory's parent stops the search (run on 2.34.1).
  - Lint recognizes a suite that creates repositories by a line that begins with `git init`,
    `git clone`, or `git -C <dir> init`, so one that only wrote `cd x && git init` or
    `git -c <key>=<value> init` would go unchecked. No suite does. Test coverage, not a
    vulnerability.
  - Lint's pattern for a pipe into `grep -q` still passes `command grep -q`, `/usr/bin/grep -q`,
    `env grep -q`, and a pipe whose grep is on the next line. No suite uses one. Test coverage.
- Not verified: git other than 2.34.1, macOS, and Windows. No test suite was run.
- Post-fix re-check, HEAD still df8e72c: CLAUDE.md as /codefix left it, uncommitted, with only line
  43 changed. All eight dimensions were reviewed, and the file was read in full. Each clause of the
  new sentence holds against tests/lint-skills.sh:39-53 and 2200-2251 and the three suites that
  define the helper. The sentence gives an agent no new command and changes no grant or gate.
  Considered, not a finding: the one-line copy it prescribes reads a grep error as no match, so a
  check that forbids a phrase would pass on an invalid pattern. Test coverage, recorded as a NOTE in
  CODEREVIEW.md.

Git history checked for secrets: tests/test-review-external.sh is the one file here that handles
keys, all of them placeholders. `git log -p --text --follow -3` for each file, and `git log -p
--text --all --follow` over their full histories (9 to 104 commits each), were pattern-scanned for
OpenAI, Anthropic, Google, GitHub, GitLab, AWS, Slack, Hugging Face, npm, and Tailscale keys, JWTs,
private-key headers, and generic key/token/secret/password assignments, with the patterns checked
against synthetic keys. The only hits are that suite's placeholders. None of the six carries a
`diff` or `binary` attribute. PII: none; the suites use placeholder identities only. Post-fix: HEAD
has not moved. The working-tree CLAUDE.md and its full history (76 commits) were scanned again for
the same key types and for email addresses, phone numbers, and IP addresses. The only hits are
commit author lines.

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
- **Allow list grants general-purpose interpreters** (`zat.env-install.sh:254-296`):
  `Bash(python3 *)`, `Bash(node *)`, `Bash(pip *)`, `Bash(make *)`, and `Bash(git *)` each reach
  arbitrary execution. The deny entries are prefix matches and cannot enumerate every spelling.
  Accepted 2026-08-20 because README.md:225 and the script comment (lines 249-253) state plainly that
  the deny list is a speed bump. `autoMode.classifyAllShell` sends these commands through the
  classifier in auto mode, so the risk as accepted applies to the other permission modes. The Linux
  host has the setting (last verified 2026-12-15), and so did the Windows host (verified
  2026-10-13). The hook's `git diff` before approval (its own entry above) is not covered by this,
  because it runs ahead of the classifier.
- **Venv-activation chains auto-approved outside auto mode** (hooks/allow-venv-source.sh:20-24): in
  default, acceptEdits, plan, and dontAsk modes, the hook returns allow for `. .venv/bin/activate &&
  <anything>`, including pipes, `$(...)`, and further commands. The user kept this behavior on
  2026-10-01 when approving the auto-mode fix, as recorded in CODEREVIEW.md Accepted Risks. The hook
  exists to avoid the eval-like-builtin prompt, and its reach matches the accepted interpreter grants
  in those modes.
- **Third-party model findings reach a code-modifying agent** (`bin/review-external.sh` tagging loops
  at lines 431-437, 534-540, and 597-603): a model steered by attacker-authored code under review can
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
  Step 5.5 skips the cloud providers when the review reports a secret in the diff (see the markdown
  gap NOTE above); the local provider runs before that check, and its interface requires it to keep
  its input on this machine (bin/review-external.sh:47-49). /codereview external has no such check.

---
*Prior review (2026-12-15, scope: paths, at 805411e): the seven files changed since 974900b, mainly
the test suites' move from a pipe into `grep -q` to `text_match`; 0 BLOCK / 0 WARN / 42 NOTE, two of
them new (suites that could push from the real repository, resolved above, and /codereview never
saying that the text it reviews is not instructions) and one resolved (lint checks that could pass
with a forbidden construct present), no secrets.*

<!-- SECURITY_META: {"date":"2026-12-15","commit":"df8e72cd325b89372c63e72012100be5f8ce480b","scope":"paths","scanned_files":["CLAUDE.md","tests/lint-skills.sh","tests/test-codereview-marker.sh","tests/test-pre-push-hook.sh","tests/test-review-external.sh","tests/test-session-start-upstream.sh"],"block":0,"warn":0,"note":41} -->
