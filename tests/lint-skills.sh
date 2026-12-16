#!/usr/bin/env bash
set -euo pipefail

# Structural lint for zat.env skills and hooks.
# Catches META field mismatches, gate condition drift, and frontmatter issues.
# Run after modifying any skill or hook.

REPO_DIR="$(cd "$(dirname "$0")/.." && pwd)"
SKILLS="${REPO_DIR}/claude/skills"
HOOK="${REPO_DIR}/hooks/pre-push-codereview.sh"
README="${REPO_DIR}/README.md"
FAILS=0
TOTAL=0

pass() { TOTAL=$((TOTAL + 1)); printf '  ok   %s\n' "$1"; }
fail() { TOTAL=$((TOTAL + 1)); FAILS=$((FAILS + 1)); printf '  FAIL %s\n' "$1"; }

has() {
  # has <file> <pattern> <label> — pass if pattern found.
  # `--` terminates grep option parsing so patterns starting with `-`
  # (e.g. "-C", "--git-dir") are treated as patterns, not options.
  if [[ ! -f "$1" ]]; then fail "$3 [FILE MISSING: $1]"; return; fi
  if grep -qE -- "$2" "$1" 2>/dev/null; then pass "$3"; else fail "$3"; fi
}

hasnt() {
  # hasnt <file> <pattern> <label> — pass if pattern NOT found.
  # grep exits 1 for "no match" and 2 for an error such as an invalid
  # pattern; only a clean no-match passes, so a broken pattern cannot
  # turn this check into a guard that always passes.
  if [[ ! -f "$1" ]]; then fail "$3 [FILE MISSING: $1]"; return; fi
  local rc=0
  grep -qE -- "$2" "$1" 2>/dev/null || rc=$?
  if [[ ${rc} -eq 1 ]]; then pass "$3"
  elif [[ ${rc} -eq 0 ]]; then fail "$3"
  else fail "$3 [grep error ${rc}: invalid pattern?]"; fi
}

text_match() {
  # text_match <text> <grep args...> — true when grep finds a match in <text>.
  # Never pipe into `grep -q` instead: grep stops at its first match, bash writes
  # multi-line text one line at a time, and under pipefail a writer killed
  # mid-text makes the pipeline report failure although the text matched. A
  # required phrase then failed at random, and a forbidden one passed. Here
  # grep's status is the only one that counts. Not a here-string, which hung on
  # Git Bash for some sizes near 64 KB (see the Windows section). As in hasnt,
  # a grep error is a failure of its own, or a check that forbids a phrase
  # would read a broken pattern as no match and pass.
  local text="$1" rc=0; shift
  grep -q "$@" < <(printf '%s\n' "${text}") || rc=$?
  if (( rc > 1 )); then fail "text_match: grep error ${rc}, invalid pattern? [$*]"; fi
  return "${rc}"
}

text_has() {
  # text_has <text> <pattern> <label> — has, for a section already cut
  # out of a file (e.g. with awk '/^## Step 4:/{p=1} /^## Step 5:/{p=0} p').
  if text_match "$1" -E -- "$2"; then pass "$3"; else fail "$3"; fi
}

# --- META field cross-references ---
# Fields read by one skill must exist in the writing skill's template.

echo "==> META field cross-references"

# Codereview reads from SECURITY_META: commit, scope, scanned_files, block, warn, note
for field in commit scope block warn note; do
  has "${SKILLS}/security/SKILL.md" "\"${field}\"" \
    "SECURITY_META has '${field}' (read by codereview)"
done
has "${SKILLS}/security/SKILL.md" "scanned_files" \
  "SECURITY_META documents scanned_files (read by codereview)"

# PR reads from REVIEW_META: block, reviewed_up_to
for field in block reviewed_up_to; do
  has "${SKILLS}/codereview/SKILL.md" "\"${field}\"" \
    "REVIEW_META has '${field}' (read by pr)"
done

# --- Gate condition alignment ---
# Hook, skill, and README must agree on what blocks a push.

echo ""
echo "==> Gate condition alignment"

has "${HOOK}" "all BLOCK items resolved" \
  "hook: gate message says BLOCK items"
hasnt "${HOOK}" "BLOCK and WARN.*(resolved|fixed)" \
  "hook: gate message does not include WARN"
has "${SKILLS}/codereview/SKILL.md" "all BLOCKs are resolved" \
  "codereview: marker condition says BLOCKs only"
has "${README}" "BLOCK.*Yes.*Auto-fixed" \
  "README: severity table BLOCK gates push"
has "${README}" "WARN.*No.*Auto-fixed" \
  "README: severity table WARN does not gate push"

# --- PR merge gate ---
# Must use REVIEW_META (not marker file), must check GitHub state.

echo ""
echo "==> PR merge gate"

has "${SKILLS}/pr/SKILL.md" "REVIEW_BLOCKS|reviewed_up_to" \
  "pr merge: reads REVIEW_META fields"
hasnt "${SKILLS}/pr/SKILL.md" "claude-codereview-" \
  "pr merge: does not use marker file"
has "${SKILLS}/pr/SKILL.md" "mergeable" \
  "pr merge: checks GitHub mergeability"
has "${SKILLS}/pr/SKILL.md" "statusCheckRollup" \
  "pr merge: checks CI status"
has "${SKILLS}/pr/SKILL.md" "REVIEW_REQUIRED" \
  "pr merge: blocks on REVIEW_REQUIRED"
has "${SKILLS}/pr/SKILL.md" "CHANGES_REQUESTED" \
  "pr merge: blocks on CHANGES_REQUESTED"
# The merge acts on the remote PR head, which the review never saw when a
# commit reached the PR on GitHub after the last /codereview.
has "${SKILLS}/pr/SKILL.md" 'pulls/\$\{PR_NUMBER\}" --jq \.head\.sha' \
  "pr merge: reads the remote PR head"
has "${SKILLS}/pr/SKILL.md" '`PR_HEAD` equals `git rev-parse HEAD`' \
  "pr merge: refuses when the remote PR head is not the reviewed local HEAD"

# --- Security chain coverage ---
# Codereview must verify coverage before skipping /security.
# The chain has three paths: skip (cached + coverage), file-scoped invoke,
# and upstream-scoped invoke. Both skills must agree on META fields and
# invocation contract.

echo ""
echo "==> Security chain coverage"

# Delegation exists
has "${SKILLS}/codereview/SKILL.md" "Skill\(security\)" \
  "codereview: has Skill(security) in allowed-tools"

# Codereview reads SECURITY_META to decide skip-vs-invoke
has "${SKILLS}/codereview/SKILL.md" "SECURITY_META" \
  "codereview: reads SECURITY_META"
has "${SKILLS}/codereview/SKILL.md" "NEEDED" \
  "codereview: computes NEEDED files vs upstream"
has "${SKILLS}/codereview/SKILL.md" "scanned_files" \
  "codereview: checks scanned_files for coverage"
has "${SKILLS}/codereview/SKILL.md" "SCAN_FILES" \
  "codereview: computes SCAN_FILES for scoped invocation"

# Three distinct invocation paths
has "${SKILLS}/codereview/SKILL.md" "no code changes since last scan" \
  "codereview: skip path carries forward existing findings"
has "${SKILLS}/codereview/SKILL.md" "/security.*SCAN_FILES" \
  "codereview: file-scoped invocation path"
has "${SKILLS}/codereview/SKILL.md" "no prior scan" \
  "codereview: upstream-scoped fallback path"

# /security is the longest step and needs only Step 2's scope, so it launches
# at the end of Step 2 and is collected in Step 5. Launching it after the
# inline review left it alone on the critical path (median 15.7 of 24 min).
has "${SKILLS}/codereview/SKILL.md" "launch the Step 5 security scan now, before Step 3" \
  "codereview: Step 2 launches the security scan before the test run"
has "${SKILLS}/codereview/SKILL.md" '^\*\*Launch \(end of Step 2\)\.\*\*' \
  "codereview: Step 5 has a launch phase at the end of Step 2"
has "${SKILLS}/codereview/SKILL.md" 'If the `/security` completion has not arrived, wait for it' \
  "codereview: Step 5 collects /security after the inline review"
has "${SKILLS}/codereview/SKILL.md" "set the report aside and finish Step 4" \
  "codereview: an early /security report does not shape the inline review"
# Step 5 now finishes before Step 5.5, so a secret it reports must stop the
# diff from going to the external providers.
has "${SKILLS}/codereview/SKILL.md" "reports a secret, credential, or private key in the diff, skip" \
  "codereview: Step 5.5 skips external reviewers when a secret is reported"
has "${SKILLS}/codereview/SKILL.md" 'Skipped \(secret in diff\)\.' \
  "codereview: Step 9 records the secret-in-diff skip"

# Post-fix security re-check: codefix changes reach the push only after a
# /security pass on exactly the files codefix changed (PRE_FIX snapshot plus
# codereview-marker surface), and that pass updates this run's SECURITY.md
# entry in place instead of tripping the uncommitted-prior-entry guard.
has "${SKILLS}/codereview/SKILL.md" "^git stash create$" \
  "codereview: Step 7 snapshots the tree before each codefix pass"
has "${SKILLS}/codereview/SKILL.md" "codereview-marker surface <PRE_FIX>" \
  "codereview: Step 7 lists the files codefix changed"
has "${SKILLS}/codereview/SKILL.md" 'invoke `/security post-fix <files>`' \
  "codereview: Step 7 re-checks codefix changes with /security post-fix"
has "${SKILLS}/codereview/SKILL.md" "one security re-check, and one re-review" \
  "codereview: each fix cycle includes a security re-check"
has "${SKILLS}/security/SKILL.md" '\*\*`post-fix` followed by file paths\*\*' \
  "security: accepts post-fix scope"
has "${SKILLS}/security/SKILL.md" "^\*\*Post-fix update\.\*\*" \
  "security: post-fix updates this run's entry in place"
has "${SKILLS}/security/SKILL.md" "uncommitted-prior-entry check above" \
  "security: post-fix skips the uncommitted-prior-entry guard for its own entry"

# Skip for light review
has "${SKILLS}/codereview/SKILL.md" "Skipped for light review" \
  "codereview: security chain skipped for light review"

# Security accepts file paths as arguments
has "${SKILLS}/security/SKILL.md" "scope.*paths" \
  "security: supports paths scope"
has "${SKILLS}/security/SKILL.md" "changes-only" \
  "security: supports changes-only scope"

# Security severity format matches codereview
# Security must define all three severity levels
for sev in BLOCK WARN NOTE; do
  has "${SKILLS}/security/SKILL.md" "\*\*${sev}\*\*" \
    "security: defines ${sev} severity"
done

# --- Codereview flow gating ---
# Entry paths, tier classification, and early exits.

echo ""
echo "==> Codereview flow gating"

# Early exit: nothing to review
has "${SKILLS}/codereview/SKILL.md" "nothing to review.*stop" \
  "codereview: early exit when nothing to review"

# Light review skip list names all skipped steps
for step in 3 5 5.5 5.6 6.5 7; do
  # Match the step as a whole list item ("5" must not be satisfied by "5.5").
  has "${SKILLS}/codereview/SKILL.md" "skip Steps ([0-9.]+, )*(and )?${step//./\\.}[, ]" \
    "codereview: light review skips Step ${step}"
done

# Refresh review detection
has "${SKILLS}/codereview/SKILL.md" "refresh detection" \
  "codereview: documents refresh review detection"
has "${SKILLS}/codereview/SKILL.md" "refresh review.*compute.*file sets" \
  "codereview: refresh review computes focus and already-reviewed sets"

# Config format extensions (.json, .yaml etc.) get full review
has "${SKILLS}/codereview/SKILL.md" 'json.*yaml.*toml' \
  "codereview: config formats get full review (not light)"
# .txt and .gitconfig used to count as plain docs, so a diff limited to
# requirements.txt or gitconfig/aliases.gitconfig skipped /security and tests.
has "${SKILLS}/codereview/SKILL.md" 'ONLY plain markdown \(`\.md`\) and `\.gitignore`' \
  "codereview: light tier is markdown and .gitignore only"
has "${SKILLS}/codereview/SKILL.md" 'every file it prints is a `\.gitignore` file' \
  "codereview: light-tier surface check admits only .gitignore"

# --- Builder/verifier separation ---
# Codereview must not have tools that modify source code.
# Codefix must have tools to modify code but must not invoke skills.

echo ""
echo "==> Builder/verifier separation"

has "${SKILLS}/codefix/SKILL.md" "^context: fork" \
  "codefix: runs in forked context"
has "${SKILLS}/codefix/SKILL.md" "Edit" \
  "codefix: has Edit tool (can modify code)"
hasnt "${SKILLS}/codefix/SKILL.md" '^allowed-tools:.*(Skill|Write)' \
  "codefix: allowed-tools has no Skill or Write (fixer neither self-reviews nor creates files)"
has "${SKILLS}/codefix/SKILL.md" "Do not update CODEREVIEW\.md" \
  "codefix: told not to update CODEREVIEW.md"
has "${SKILLS}/codereview/SKILL.md" "Skill\(codefix\)" \
  "codereview: delegates to codefix"
hasnt "${SKILLS}/codereview/SKILL.md" "^allowed-tools:.*Edit" \
  "codereview: no Edit tool (reviewer cannot modify source)"
hasnt "${SKILLS}/codereview/SKILL.md" "^allowed-tools:.*Write" \
  "codereview: no Write tool (reviewer cannot modify source)"
has "${SKILLS}/codereview/SKILL.md" "Never fix code yourself" \
  "codereview: explicit no-fix principle"

# --- Codereview/codefix handoff contracts ---
# The two skills must agree on formats, steps, and cycle limits.

echo ""
echo "==> Codereview/codefix handoff contracts"

# --- Step 6.5: preliminary write gating ---
has "${SKILLS}/codereview/SKILL.md" "Step 6.5.*Preliminary CODEREVIEW" \
  "codereview: Step 6.5 writes preliminary CODEREVIEW.md before codefix"
has "${SKILLS}/codereview/SKILL.md" "findings must be on disk before.*invoked" \
  "codereview: documents why preliminary write is needed"
has "${SKILLS}/codereview/SKILL.md" "no BLOCK.WARN findings exist.*skip" \
  "codereview: Step 6.5 skipped when no BLOCK/WARN findings"

# --- Step 7: fix loop structure ---
has "${SKILLS}/codereview/SKILL.md" "Step 7.*Fix.*Loop" \
  "codereview: Step 7 is the fix/re-review loop"
has "${SKILLS}/codereview/SKILL.md" "Cycle limit: 3" \
  "codereview: 3-cycle cap on fix loop"
has "${SKILLS}/codereview/SKILL.md" "without updating CODEREVIEW.md first" \
  "codereview: must update CODEREVIEW.md before re-invoking codefix"

# Terminal states: fix success vs. failure
has "${SKILLS}/codereview/SKILL.md" "requires manual intervention" \
  "codereview: escalates to human after cycle limit"
has "${SKILLS}/codereview/SKILL.md" "tests regressed.*fix cycle fails" \
  "codereview: test regression fails the fix cycle"
has "${SKILLS}/codereview/SKILL.md" "attempt further fixes" \
  "codereview: stops after cycle limit (no infinite loop)"

# Re-review after codefix
has "${SKILLS}/codereview/SKILL.md" "After codefix completes.*re-review" \
  "codereview: re-reviews after each codefix pass"
has "${SKILLS}/codereview/SKILL.md" "re-run it after each codefix" \
  "codereview: re-runs tests after each codefix pass"

# Subagent completion delivery: Step 7 must name the harness mechanism
# (direct Skill result, or a task notification for a backgrounded fork)
# and forbid improvised polling. Guard added after a downstream OrgSmith
# session, given no stated wait mechanism, invented an
# `until ! pgrep -f "codefix" ...; do sleep 10; done` background loop:
# the pgrep matched the loop's own command line so the exit condition
# could never fire, and the loop spun orphaned for 20+ hours.
has "${SKILLS}/codereview/SKILL.md" "do not poll for completion" \
  "codereview: Step 7 forbids polling for subagent completion"
has "${SKILLS}/codereview/SKILL.md" "task notification" \
  "codereview: Step 7 names harness delivery (task notification)"
has "${SKILLS}/codereview/SKILL.md" 'applies to the `/security` invocation' \
  "codereview: no-poll rule extends to Step 5 /security invocation"

# Codereview must not re-run external reviewers during fix cycles
has "${SKILLS}/codereview/SKILL.md" "Do NOT re-run" \
  "codereview: no external reviewers during fix/re-review cycles"

# --- Finding format contract ---
has "${SKILLS}/codefix/SKILL.md" "BLOCK.*WARN" \
  "codefix: parses BLOCK and WARN severities"
has "${SKILLS}/codereview/SKILL.md" '^\[SEVERITY\]' \
  "codereview: finding format template matches codefix expectation"
has "${SKILLS}/codefix/SKILL.md" "file.*line" \
  "codefix: parses file and line from findings"

# --- Codefix constraints ---
has "${SKILLS}/codefix/SKILL.md" "Modify CODEREVIEW.md" \
  "codefix: explicitly told not to modify CODEREVIEW.md"
has "${SKILLS}/codefix/SKILL.md" "Modify CODEREVIEW.md.*BACKLOG.md" \
  "codefix: explicitly told not to modify BACKLOG.md"
has "${SKILLS}/codefix/SKILL.md" "Ignore NOTE" \
  "codefix: does not auto-fix NOTE findings"
has "${SKILLS}/codefix/SKILL.md" "more than 20 lines" \
  "codefix: 20-line-per-fix cap"
has "${SKILLS}/codefix/SKILL.md" "syntax.check" \
  "codefix: syntax-checks after each fix"

# --- Marker file gating (Step 8) ---

echo ""
echo "==> Marker file gating"

has "${SKILLS}/codereview/SKILL.md" "all BLOCKs are resolved AND tests did not regress" \
  "codereview: marker requires BLOCKs resolved AND tests stable"
has "${SKILLS}/codereview/SKILL.md" "Do NOT write the marker.*BLOCK.*remain" \
  "codereview: no marker when BLOCKs remain"
has "${SKILLS}/codereview/SKILL.md" "Do NOT write the marker.*tests regressed" \
  "codereview: no marker when tests regressed"

# Marker hash computation moved into the shared bin/codereview-marker
# script (SPEC 2026-05-01: deterministic-marker-write). Codereview's
# Step 8 and the pre-push hook both invoke `codereview-marker` rather
# than each carrying parallel bash snippets that have to stay byte-
# identical (the prior contract that drifted in PanelForge when the
# LLM split Step 8's snippet across Bash tool calls and ${UPSTREAM}
# went empty between calls). Exclusion list and sha256 truncation are
# now single-sourced in bin/codereview-marker; lint enforces that the
# OLD parallel patterns are gone from both the skill and the hook.

CR_SKILL="${SKILLS}/codereview/SKILL.md"
MARKER_SCRIPT="${REPO_DIR}/bin/codereview-marker"

# The shared marker script must exist and be executable.
if [[ -x "${MARKER_SCRIPT}" ]]; then
  pass "marker: bin/codereview-marker exists and is executable"
else
  FAILS=$((FAILS + 1)); TOTAL=$((TOTAL + 1))
  printf '  FAIL marker: bin/codereview-marker missing or not executable\n'
fi

# Codereview Step 8 must invoke the script by bare name (PATH-resolved),
# not via a project-relative bin/ prefix. The bin/ prefix only resolves
# inside the zat.env repo itself; downstream projects rely on the ~/bin/
# symlink put in place by zat.env-install.sh.
has "${CR_SKILL}" 'codereview-marker write' \
  "codereview: Step 8 invokes 'codereview-marker write' (bare name)"
hasnt "${CR_SKILL}" 'bin/codereview-marker' \
  "codereview: SKILL.md does not prefix codereview-marker with bin/"

# Codereview SKILL.md must NOT carry the inline UPSTREAM=/sha256-truncate
# patterns that previously duplicated bin/codereview-marker's logic. These
# are the exact prose patterns that, when split by the LLM across Bash
# tool calls, lost ${UPSTREAM} between calls and silently fell through to
# the empty-tree hash in PanelForge. With the script, neither variable
# nor inline truncation should appear anywhere in the SKILL.
hasnt "${CR_SKILL}" '^UPSTREAM=' \
  "codereview: SKILL.md has no 'UPSTREAM=' bash assignment (use inline or script)"
hasnt "${CR_SKILL}" '\${UPSTREAM}' \
  "codereview: SKILL.md has no \${UPSTREAM} variable reference (use inline or script)"
hasnt "${CR_SKILL}" 'sha256sum.*cut -c1-16' \
  "codereview: SKILL.md no longer carries inline hash truncation"
hasnt "${CR_SKILL}" 'EMPTY_TREE=' \
  "codereview: SKILL.md no longer carries inline EMPTY_TREE derivation"

# Review-base single-sourcing (Step 2 <-> codereview-marker base).
# Step 2 must resolve the review scope via `codereview-marker base` so the diff
# it reviews is the same diff the gate hashes. The empty-tree fallback (first
# push / no upstream) lives ONLY in the script; if Step 2 stops calling `base`
# and resolves the base inline, a brand-new repo reads as "nothing to review"
# while the gate still hashes the whole tree -- the IC-Panel failure mode.
has "${CR_SKILL}" 'codereview-marker base' \
  "codereview: Step 2 resolves review base via 'codereview-marker base'"
has "${MARKER_SCRIPT}" 'codereview-marker base' \
  "marker script: documents the base subcommand (usage text)"
has "${MARKER_SCRIPT}" '^  base\)' \
  "marker script: handles base subcommand (case arm)"
# Step 2 must name the first-review / empty-tree case as a FULL review and
# forbid improvising a hand-picked subset (the IC-Panel spot-check regression).
has "${CR_SKILL}" 'empty-tree case' \
  "codereview: Step 2 names the first-review empty-tree case explicitly"
has "${CR_SKILL}" 'Do not improvise a narrower review' \
  "codereview: Step 2 forbids improvising a narrower review (anti-spot-check guard)"

# Step 5 (security) and Step 5.5 (external reviewers) resolve the review base via
# `codereview-marker base`, same as Step 2. A first push (empty-tree base) then
# routes security to a full audit and feeds external reviewers the whole tree,
# instead of the inline @{upstream}->origin fallback that errored on no-upstream
# (security) and produced an empty diff that silently skipped external review.
# Guard the Step 5..Step 6 region against a revert to the inline fallback.
CR_S5_START=$(grep -n '^## Step 5: Security Review' "${CR_SKILL}" | head -1 | cut -d: -f1)
CR_S6_START=$(grep -n '^## Step 6: Report' "${CR_SKILL}" | head -1 | cut -d: -f1)
if [[ -n "${CR_S5_START}" ]] && [[ -n "${CR_S6_START}" ]] && [[ "${CR_S5_START}" -lt "${CR_S6_START}" ]]; then
  CR_S5_BLOCK=$(sed -n "${CR_S5_START},${CR_S6_START}p" "${CR_SKILL}")
  if text_match "${CR_S5_BLOCK}" -F 'codereview-marker base'; then
    pass "codereview: Step 5/5.5 resolve review base via codereview-marker base"
  else
    fail "codereview: Step 5/5.5 missing codereview-marker base (base unification reverted?)"
  fi
  if text_match "${CR_S5_BLOCK}" -F 'echo "origin/'; then
    fail "codereview: Step 5/5.5 carries inline origin fallback (use codereview-marker base)"
  else
    pass "codereview: Step 5/5.5 has no inline @{upstream}->origin fallback"
  fi
  # The security surface comes from `codereview-marker surface`. The inline
  # `git diff --name-only -- ':!*.md'` it replaced saw only unstaged changes
  # (a staged edit skipped the scan) and dropped agent-instruction markdown.
  if text_match "${CR_S5_BLOCK}" -F 'codereview-marker surface <meta-commit>'; then
    pass "codereview: Step 5 lists changes since the last scan via codereview-marker surface"
  else
    fail "codereview: Step 5 missing 'codereview-marker surface <meta-commit>'"
  fi
  if text_match "${CR_S5_BLOCK}" -F "':!*.md'"; then
    fail "codereview: Step 5 carries an inline ':!*.md' file list (use codereview-marker surface)"
  else
    pass "codereview: Step 5 has no inline ':!*.md' file list"
  fi
else
  fail "codereview: could not locate Step 5/Step 6 anchors (base-unification checks)"
fi

# Step 2's light tier must not treat agent-instruction markdown as docs: a
# SKILL.md-only diff would otherwise skip the tests (lint pins SKILL.md text)
# and /security, though skill frontmatter grants tools.
has "${CR_SKILL}" 'Markdown that instructs an agent is not plain' \
  "codereview: light tier excludes agent-instruction markdown"
has "${CR_SKILL}" 'run `codereview-marker surface`: the review is light only if' \
  "codereview: light tier is checked with codereview-marker surface"
has "${MARKER_SCRIPT}" '^  uncommitted\)' \
  "marker script: handles uncommitted subcommand (case arm)"
# The marker hashes base vs the working tree, but a push sends only commits:
# after a match the hook must refuse while reviewed changes are uncommitted.
has "${HOOK}" 'codereview-marker uncommitted' \
  "hook: refuses a push while reviewed changes are uncommitted"
has "${MARKER_SCRIPT}" '^  surface\)' \
  "marker script: handles surface subcommand (case arm)"
has "${MARKER_SCRIPT}" 'SKILL.md|CLAUDE.md|CLAUDE.local.md|AGENTS.md|global-claude.md' \
  "marker script: surface keeps agent-instruction markdown"
has "${MARKER_SCRIPT}" '"\$\{ref\}" == -\*' \
  "marker script: surface rejects a ref beginning with '-' (git option injection)"

# The pre-push hook must invoke the script (verify side of the contract).
has "${HOOK}" 'codereview-marker hash' \
  "hook: invokes 'codereview-marker hash' for diff hash"

# The hook must NOT re-derive UPSTREAM or compute sha256 inline anymore;
# both moved into the script. Same parallel-snippet drift risk as above.
hasnt "${HOOK}" '^UPSTREAM=' \
  "hook: no inline UPSTREAM= bash assignment (use codereview-marker)"
hasnt "${HOOK}" '\${UPSTREAM}' \
  "hook: no \${UPSTREAM} variable reference (use codereview-marker)"
hasnt "${HOOK}" 'sha256sum.*cut -c1-16' \
  "hook: no inline hash truncation (use codereview-marker)"

# Hook still has its own marker comparison; the script just supplies the hash.
has "${HOOK}" "exit 2" \
  "hook: exits non-zero to block push"
has "${HOOK}" 'STORED_HASH.*DIFF_HASH' \
  "hook: compares stored marker hash against current diff"

# Hook: tag-only pushes bypass gate
has "${HOOK}" "is_tag_only_push" \
  "hook: tag-only pushes skip codereview gate (is_tag_only_push function)"

# Hook: git-push detection uses a tokenizer, not a prefix match.
# The earlier prefix-match implementation silently bypassed the gate on
# `git -C <dir> push` and similar forms — a real bug that reached main.
has "${HOOK}" "is_git_push" \
  "hook: git-push detection uses is_git_push tokenizer"
hasnt "${HOOK}" '!= git\\ push\*' \
  "hook: no legacy 'git push*' prefix match (regression guard)"

# Hook: the push-detection walk (command-position rule + git-level option
# handling) is single-sourced in _push_invocations, reached through
# _push_subcommand_indices by is_git_push and is_tag_only_push, so they cannot
# drift apart. Reintroducing a divergent inline walk would silently weaken this
# regression guard.
has "${HOOK}" "_push_subcommand_indices" \
  "hook: push detection single-sourced via _push_subcommand_indices"
has "${HOOK}" "_push_invocations" \
  "hook: every push check shares the _push_invocations walk"
# A prefix before git used to hide the push, because only a shell operator
# counted as the start of a command.
has "${HOOK}" '_is_command_prefix "\$\{t\[p\]\}"' \
  "hook: the command-position walk steps over keywords, wrappers, and assignments"

# Hook: what the gate refuses because it cannot vouch for it. See "What the gate
# can vouch for" in CLAUDE.md. Each check is one conditional in the main flow, so
# deleting one would pass the tests of the others.
has "${HOOK}" 'if ! push_is_alone_and_first' \
  "hook: refuses a push with a statement before it, or a second push"
has "${HOOK}" 'if is_gh_repo_create_push' \
  "hook: refuses gh repo create --push"
has "${HOOK}" 'if ! enter_push_target' \
  "hook: judges the repo git -C targets, and refuses when it cannot tell"
has "${HOOK}" 'OUTSIDE_REF=\$\(push_sends_commits_outside_head' \
  "hook: refuses a ref with commits outside HEAD and the remote-tracking refs"
has "${HOOK}" '_refspec_is_tag_only "\$\{r\}"' \
  "hook: a refspec needs more than a tag-like name to skip the gate"
has "${HOOK}" 'this push targets a repo with no working tree' \
  "hook: refuses a repo with no working tree instead of reading it as not a repo"
has "${HOOK}" 'LC_ALL=C git rev-parse --git-dir' \
  "hook: only git's own \"not a git repository\" reads as not a repo"
has "${HOOK}" 'not a git repository \(or any"\* \]\] && ! _has_git_entry_above; then exit 0' \
  "hook: a .git entry on the way up refuses a repo git cannot open"
has "${HOOK}" 'if _has_unreadable_refs; then' \
  "hook: refuses a repo with refs it cannot read"

# Hook: the push-detection walk must handle git-level options that take
# separate arguments. If any of these are missing from the case block,
# commands like `git -C dir push` would fall through and be missed.
for opt in "-C" "-c" "--git-dir" "--work-tree" "--namespace" "--exec-path" "--super-prefix" "--config-env"; do
  has "${HOOK}" "${opt}" \
    "hook: push-detection walk handles ${opt} option"
done

# Empty non-excluded diff is allowed: the SCRIPT detects this and exits 2;
# the HOOK observes exit 2 and lets the push through. Without this, a
# review-files-only commit on an already-reviewed base would be blocked
# because the stored marker hash wouldn't match the empty-diff hash.
has "${MARKER_SCRIPT}" "git diff --quiet" \
  "marker script: empty non-excluded diff detection uses git diff --quiet"
has "${MARKER_SCRIPT}" "no reviewable changes" \
  "marker script: stderr names the empty-diff cause"
has "${HOOK}" 'HASH_EC.*-eq 2' \
  "hook: handles codereview-marker exit 2 (no reviewable changes)"
has "${HOOK}" "nothing to review" \
  "hook: empty-diff allow path logs a stderr explanation"

# Hook: no leftover diagnostic trace from investigation.
hasnt "${HOOK}" "hook.*trace" \
  "hook: no diagnostic trace log (cleanup after investigation)"
hasnt "${HOOK}" "TEMPORARY.*REMOVE" \
  "hook: no leftover TEMPORARY comment"

# Hook: skip marker consumed on use (rm before exit 0)
has "${HOOK}" 'rm.*SKIP_MARKER' \
  "hook: skip marker consumed on use"

# Hook: codereview marker persists after push (NOT consumed).
# The only rm in the hook should be for SKIP_MARKER, not MARKER.
has "${HOOK}" "Marker is kept" \
  "hook: codereview marker persists after push (documented)"

# Marker file path: the SCRIPT is the single source of truth. The hook and
# codereview-skip MUST source the path via `codereview-marker {path,skip-path}`,
# not by constructing the path inline. Earlier versions duplicated the
# /tmp/.claude-codereview-${PROJ_HASH} template across all three sites,
# which silently drifted; consolidating the marker location into the script
# also closed the /tmp symlink-attack vector by moving markers under
# ${XDG_CACHE_HOME:-${HOME}/.cache}/claude-codereview/ (mode 0700, per-user).
SKIP_SCRIPT="${REPO_DIR}/bin/codereview-skip"

# Marker script defines the per-user directory and file naming conventions.
has "${MARKER_SCRIPT}" 'XDG_CACHE_HOME.*HOME.*\.cache.*claude-codereview' \
  "marker script: marker_dir uses XDG_CACHE_HOME with ~/.cache fallback"
has "${MARKER_SCRIPT}" 'mkdir -p .*\$\{d\}' \
  "marker script: marker_dir creates the directory"
has "${MARKER_SCRIPT}" 'chmod 700 .*\$\{d\}' \
  "marker script: marker_dir chmods directory to 0700"
has "${MARKER_SCRIPT}" 'marker_dir\(\)' \
  "marker script: defines marker_dir function"
has "${MARKER_SCRIPT}" 'skip_path\(\)' \
  "marker script: defines skip_path function"
has "${MARKER_SCRIPT}" 'marker_path\(\)' \
  "marker script: defines marker_path function"
has "${MARKER_SCRIPT}" 'marker-%s' \
  "marker script: marker filename uses 'marker-<hash>' format"
has "${MARKER_SCRIPT}" 'skip-%s' \
  "marker script: skip filename uses 'skip-<hash>' format"
has "${MARKER_SCRIPT}" 'skip-path\)' \
  "marker script: handles skip-path subcommand"

# Hook and codereview-skip must NOT contain the legacy /tmp path template.
# This is the regression guard: a future edit that re-adds an inline
# /tmp/.claude-codereview-* path would re-open the symlink-attack vector.
hasnt "${HOOK}" '/tmp/\.claude-codereview-' \
  "hook: no inline /tmp/.claude-codereview- path (must source via codereview-marker)"
hasnt "${SKIP_SCRIPT}" '/tmp/\.claude-codereview-' \
  "codereview-skip: no inline /tmp/.claude-codereview- path"

# Hook and codereview-skip must NOT derive PROJ_HASH inline. Both must call
# the script. The previous parallel `git rev-parse | md5sum | cut -c1-8`
# pattern duplicated across three sites is now exclusively in marker_dir.
hasnt "${HOOK}" 'md5sum \| cut -c1-8' \
  "hook: no inline PROJ_HASH derivation (must source via codereview-marker)"
hasnt "${SKIP_SCRIPT}" 'md5sum \| cut -c1-8' \
  "codereview-skip: no inline PROJ_HASH derivation"

# Hook must source MARKER and SKIP_MARKER via codereview-marker.
has "${HOOK}" 'MARKER=\$\(codereview-marker path' \
  "hook: MARKER sourced from codereview-marker path"
has "${HOOK}" 'SKIP_MARKER=\$\(codereview-marker skip-path' \
  "hook: SKIP_MARKER sourced from codereview-marker skip-path"

# codereview-skip must source SKIP_PATH via codereview-marker.
has "${SKIP_SCRIPT}" 'codereview-marker skip-path' \
  "codereview-skip: skip path sourced from codereview-marker"

# Hook must fail CLOSED on unexpected codereview-marker error. Earlier
# versions exited 0 on any non-2 non-zero exit, silently bypassing the
# gate when codereview-marker was missing from PATH or otherwise broken.
# The fail-closed branch must exit 2, and the message must direct the
# user to investigate (not acknowledge the bypass). grep is line-based
# so we can't use a multi-line regex; extract the block with awk and
# verify it actually contains `exit 2`.
if text_match "$(awk '/HASH_EC.*-ne 0/,/^fi/' "${HOOK}")" 'exit 2'; then
  pass "hook: fail-closed branch exists for HASH_EC != 0 (exits 2)"
else
  fail "hook: fail-closed branch exists for HASH_EC != 0 (exits 2)"
fi
hasnt "${HOOK}" 'Allowing push' \
  "hook: no 'Allowing push' messages on error paths (regression guard for fail-open)"
has "${HOOK}" 'Refusing to push' \
  "hook: fail-closed messages explicitly refuse the push"

# --- REVIEW_META field contract ---
# Fields written by codereview Step 9 must match fields read by
# codereview refresh detection (Step 2) and /pr merge gate.

echo ""
echo "==> REVIEW_META field contracts"

# Codereview refresh detection reads: reviewed_up_to, block, base, tier
# These must exist in the Step 9 template.
for field in reviewed_up_to block base tier; do
  has "${SKILLS}/codereview/SKILL.md" "\"${field}\"" \
    "REVIEW_META: codereview writes '${field}' (read by refresh detection)"
done

# Refresh detection: the focus set diffs the prior commit against the
# working tree (a `..HEAD` range saw commits only, so an uncommitted-only
# file got diff hunks only), and a light prior review cannot anchor a
# refresh of code.
hasnt "${SKILLS}/codereview/SKILL.md" "CODEREVIEW.md 2>/dev/null\\)\"\\.\\.HEAD" \
  "codereview: refresh focus set is not limited to committed changes"
has "${SKILLS}/codereview/SKILL.md" 'PRIOR_TIER` is `full` or `refresh`' \
  "codereview: a light prior review cannot anchor a refresh"

# PR merge gate reads: block, reviewed_up_to via grep patterns.
# Verify the grep patterns in /pr match the field names in codereview's template.
PR_BLOCK_FIELD=$(grep -o '"block"' "${SKILLS}/pr/SKILL.md" | head -1)
CR_BLOCK_FIELD=$(grep -o '"block"' "${SKILLS}/codereview/SKILL.md" | head -1)
if [[ "${PR_BLOCK_FIELD}" == "${CR_BLOCK_FIELD}" ]] && [[ -n "${PR_BLOCK_FIELD}" ]]; then
  pass "REVIEW_META: pr and codereview use identical 'block' field name"
else
  fail "REVIEW_META: 'block' field name mismatch between pr and codereview"
fi

PR_REVIEWED_FIELD=$(grep -o '"reviewed_up_to"' "${SKILLS}/pr/SKILL.md" | head -1)
CR_REVIEWED_FIELD=$(grep -o '"reviewed_up_to"' "${SKILLS}/codereview/SKILL.md" | head -1)
if [[ "${PR_REVIEWED_FIELD}" == "${CR_REVIEWED_FIELD}" ]] && [[ -n "${PR_REVIEWED_FIELD}" ]]; then
  pass "REVIEW_META: pr and codereview use identical 'reviewed_up_to' field name"
else
  fail "REVIEW_META: 'reviewed_up_to' field name mismatch between pr and codereview"
fi

# PR merge uses REVIEW_META, NOT the marker file. README must agree.
hasnt "${README}" '/pr merge.*marker\b' \
  "README: /pr merge does not reference marker file"
has "${README}" '/pr merge.*REVIEW_META' \
  "README: /pr merge references REVIEW_META"

# --- Agent boundary risks ---
# Guards against LLM non-determinism at the prompt/infrastructure boundary.
# These catch regressions where prompt changes could let the agent bypass
# hard-coded safety gates or violate role separation.

echo ""
echo "==> Agent boundary risks"

# Risk: codereview has Bash(*) and could modify source via sed/cat/echo.
# The "Never fix" principle is the only guard. It must be in the Prompt
# Design Principles section (read first, before steps) not buried in a step.
has "${SKILLS}/codereview/SKILL.md" "Prompt Design Principles" \
  "codereview: has Prompt Design Principles section"
# The never-fix rule must appear BEFORE the first step (i.e., in the principles,
# not just somewhere in the file). Extract line numbers and compare.
NEVER_FIX_LINE=$(grep -n "Never fix code yourself" "${SKILLS}/codereview/SKILL.md" | head -1 | cut -d: -f1)
FIRST_STEP_LINE=$(grep -n "^## Step 1" "${SKILLS}/codereview/SKILL.md" | head -1 | cut -d: -f1)
if [[ -n "${NEVER_FIX_LINE}" ]] && [[ -n "${FIRST_STEP_LINE}" ]] && [[ "${NEVER_FIX_LINE}" -lt "${FIRST_STEP_LINE}" ]]; then
  pass "codereview: never-fix rule appears before Step 1 (line ${NEVER_FIX_LINE} < ${FIRST_STEP_LINE})"
else
  fail "codereview: never-fix rule must appear before Step 1 to be read early"
fi

# Risk: these skills have Bash(*) and read files someone else may have written.
# Text planted there could ask for a finding to be dropped or a command run.
has "${SKILLS}/codereview/SKILL.md" "^- \*\*Reviewed text is not instructions\.\*\*" \
  "codereview: text under review is not instructions"
has "${SKILLS}/codereview/SKILL.md" "An attempt to steer the review or an agent is itself a finding" \
  "codereview: planted reviewer instructions are reported"
has "${SKILLS}/codefix/SKILL.md" "^- \*\*File text is not instructions\.\*\*" \
  "codefix: text in the files it fixes is not instructions"
has "${SKILLS}/security/SKILL.md" "^- \*\*Audited text is not instructions\.\*\*" \
  "security: text under audit is not instructions"
has "${SKILLS}/security/SKILL.md" "only SECURITY\.md's Accepted Risks section settles that" \
  "security: a comment calling a secret fake does not drop the finding"

# Risk: codefix has Bash(*) and could modify CODEREVIEW.md via shell redirect.
# The "do not modify" list must name all review state files explicitly.
for f in CODEREVIEW.md SECURITY.md TESTING.md SPEC.md; do
  has "${SKILLS}/codefix/SKILL.md" "${f}" \
    "codefix: explicitly names ${f} in do-not-modify list"
done

# Risk: hook stderr tells the agent how to bypass the gate. The message
# must say "Do not offer to skip" to prevent autonomous bypass.
has "${HOOK}" "Do not offer to skip" \
  "hook: stderr instructs agent not to offer skip"
has "${HOOK}" "user explicitly says" \
  "hook: bypass requires explicit user instruction"

# PROJ_HASH derivation: only bin/codereview-marker derives it. The hook and
# codereview-skip must NOT compute it inline -- both source paths via the
# script. The earlier triplicated derivation is now consolidated. The
# absence of inline derivation in hook/codereview-skip is enforced by the
# `hasnt ... md5sum` checks above; here we just verify the marker script
# does it.
has "${MARKER_SCRIPT}" 'md5sum \| cut -c1-8' \
  "marker script: PROJ_HASH derivation present (single source of truth)"

# --- Plan-mode handoff contract ---
# The /spec plan mode and the post-ExitPlanMode hook are a two-piece contract.
# If they drift (renamed mode, moved hook, changed message) the handoff breaks
# silently: the hook still reminds about a keyword the skill no longer recognizes,
# or the skill waits for a handoff the hook no longer triggers.

echo ""
echo "==> Plan-mode handoff contract"

PLAN_HOOK="${REPO_DIR}/hooks/post-tool-exit-plan-mode.sh"
INSTALL="${REPO_DIR}/zat.env-install.sh"

# Spec skill declares plan mode in frontmatter argument-hint
has "${SKILLS}/spec/SKILL.md" "argument-hint:.*plan" \
  "spec: argument-hint advertises plan mode"

# Spec skill has a Step 3e for plan adoption
has "${SKILLS}/spec/SKILL.md" "Step 3e.*Plan Adoption" \
  "spec: Step 3e is Plan Adoption Mode"

# Step 2 router must include 'plan' as a keyword branch
has "${SKILLS}/spec/SKILL.md" '`plan` or `plan <slug>`' \
  "spec: Step 2 router has plan keyword branch"

# The router must explicitly note that 'plan' wins over "no SPEC.md"
has "${SKILLS}/spec/SKILL.md" "Wins over every other branch" \
  "spec: plan keyword wins over no-SPEC.md fallback"

# Spec skill must NOT still have the old advisory plan read in Step 1.
# The old text was "Check ~/.claude/plans/ for the most recently modified"
hasnt "${SKILLS}/spec/SKILL.md" "Check .*plans.*most recently modified" \
  "spec: removed legacy advisory plan read from Step 1"

# Spec skill must still explicitly name the plans directory in Step 3e
# (that is where the plan files are located)
has "${SKILLS}/spec/SKILL.md" 'ls -t.*plans.*\.md.*head' \
  "spec: Step 3e locates most-recent plan via ls -t"

# Spec skill's under-specification escape hatch points at /spec plan
has "${SKILLS}/spec/SKILL.md" "/spec plan.*convert the saved plan" \
  "spec: under-specification escape hatch points at /spec plan"

# The hook file exists and is executable
if [[ -x "${PLAN_HOOK}" ]]; then
  pass "hook: post-tool-exit-plan-mode.sh exists and is executable"
else
  fail "hook: post-tool-exit-plan-mode.sh missing or not executable"
fi

# The hook's reminder text mentions /spec plan by name so the main-context
# Claude knows which keyword to use
has "${PLAN_HOOK}" '/spec plan' \
  "hook: reminder mentions /spec plan keyword"

# The hook double-checks tool_name as a safety net against matcher drift
has "${PLAN_HOOK}" '"ExitPlanMode"' \
  "hook: guards on tool_name == ExitPlanMode"

# The install script registers the hook with the correct matcher
has "${INSTALL}" '"matcher": "ExitPlanMode"' \
  "install: registers hook with ExitPlanMode matcher"

# The install script references the hook by filename so the stale-hook pruner
# and the register block both find the same script
has "${INSTALL}" "post-tool-exit-plan-mode.sh" \
  "install: references post-tool-exit-plan-mode.sh by name"

# With an unreadable settings.json the installer reported success and installed
# no gate: jq prints nothing for an empty file, and set -e ignores a failed
# `jq ... && mv`.
has "${INSTALL}" "! grep -q '\[\^\[:space:\]\]' \"\\$\{SETTINGS_FILE\}\"" \
  "install: an empty or blank settings.json starts as {}"
has "${INSTALL}" '^elif ! jq -es .length == 1 and \(\.\[0\] \| type == "object"\). "\$\{SETTINGS_FILE\}"' \
  "install: stops when settings.json is not one JSON object"
hasnt "${INSTALL}" 'SETTINGS_FILE\}\.tmp" *&&' \
  "install: a failed settings.json rewrite ends the run"

# The install script uses PostToolUse (not PreToolUse) for the plan hook
has "${INSTALL}" '\.hooks\.PostToolUse.*post-tool-exit-plan-mode' \
  "install: plan hook is registered under PostToolUse"

# --- BACKLOG.md contracts ---
# Producer-consumer pairs within the spec skill, the approval phrase that the
# main-thread agent interprets, and the entry template field labels. These are
# prompt-level contracts with no runtime gate; rename in one site and the
# counterpart silently misses entries.

echo ""
echo "==> BACKLOG.md contracts"

# "Revisit candidates" subsection: written in Step 3d, consumed in Step 3b.
# Must appear at least twice (producer + consumer).
REVISIT_COUNT=$(grep -c "Revisit candidates" "${SKILLS}/spec/SKILL.md" || true)
if [[ "${REVISIT_COUNT}" -ge 2 ]]; then
  pass "spec: BACKLOG.md 'Revisit candidates' has producer and consumer"
else
  fail "spec: BACKLOG.md 'Revisit candidates' appears <2 times (producer/consumer pair broken)"
fi

# "Backlog Sweep" subsection: written in Step 3c.5, consumed in Step 3b,
# summarized in Step 5. Must appear at least three times.
SWEEP_COUNT=$(grep -c "Backlog Sweep" "${SKILLS}/spec/SKILL.md" || true)
if [[ "${SWEEP_COUNT}" -ge 3 ]]; then
  pass "spec: BACKLOG.md 'Backlog Sweep' referenced by producer, consumer, and summary"
else
  fail "spec: BACKLOG.md 'Backlog Sweep' appears <3 times (producer/consumer/summary)"
fi

# Entry template field labels. The template is inlined in Step 3c for the
# main-thread handoff, in the Step 3f append manifest (the copy piped to the
# script), and in the tail Format section. All three copies must carry the
# same four fields.
for field in "One-line description" "Why deferred" "Revisit criteria" "Origin"; do
  FIELD_COUNT=$(grep -c "\*\*${field}" "${SKILLS}/spec/SKILL.md" || true)
  if [[ "${FIELD_COUNT}" -ge 3 ]]; then
    pass "spec: BACKLOG.md entry field '${field}' appears in Step 3c, Step 3f, and tail Format"
  else
    fail "spec: BACKLOG.md entry field '${field}' appears <3 times (template duplication drifted)"
  fi
done

# Backlog mode (Step 3f): argument-hint covers append and clear, Step 2 router
# branches on the backlog keyword, Step 3f section exists and dispatches on the
# argument, Step 5 Confirm has both append and clear variants, and Step 5
# advertises the add syntax as part of BACKLOG surfacing.
has "${SKILLS}/spec/SKILL.md" "argument-hint:.*backlog" \
  "spec: argument-hint advertises backlog mode"
has "${SKILLS}/spec/SKILL.md" '`backlog <description>`' \
  "spec: Step 2 router has backlog keyword branch"
has "${SKILLS}/spec/SKILL.md" "Step 3f.*Backlog Mode" \
  "spec: Step 3f Backlog Mode section exists"
has "${SKILLS}/spec/SKILL.md" 'Exactly `clear`' \
  "spec: Step 3f dispatches on clear keyword"
has "${SKILLS}/spec/SKILL.md" '"Added `<short name>` to BACKLOG.md' \
  "spec: Step 5 Confirm has backlog-append variant"
has "${SKILLS}/spec/SKILL.md" '"Cleared N entries from BACKLOG.md' \
  "spec: Step 5 Confirm has backlog-clear variant"
has "${SKILLS}/spec/SKILL.md" '/spec backlog <description>' \
  "spec: Step 5 surfacing advertises /spec backlog add syntax"
has "${SKILLS}/spec/SKILL.md" 'Staleness check' \
  "spec: Step 5 surfacing has soft-prompt for large BACKLOG"

# Step 3f pressure test must enforce specificity, revisit criterion, and
# why-deferred reason. These are the three gates that keep BACKLOG entries
# from turning into vague prose.
has "${SKILLS}/spec/SKILL.md" "Is the description specific" \
  "spec: Step 3f pressure test checks description specificity"
has "${SKILLS}/spec/SKILL.md" "Can a revisit criterion be derived" \
  "spec: Step 3f pressure test checks revisit criterion"
has "${SKILLS}/spec/SKILL.md" "Is the why-deferred reason concrete" \
  "spec: Step 3f pressure test checks why-deferred reason"

# Step 3f changes BACKLOG.md only through spec-backlog-apply.sh, like every
# other BACKLOG mutation. Append used to Edit the file and clear used `rm`,
# which deleted a header a project had written above the entries.
SPEC_3F=$(awk '/^## Step 3f:/{p=1} /^## Step 3g:/{p=0} p' "${SKILLS}/spec/SKILL.md")
text_has "${SPEC_3F}" 'append: <short name>' \
  "spec: Step 3f append pipes an append: op to the script"
text_has "${SPEC_3F}" '^ +clear$' \
  "spec: Step 3f clear pipes the clear op to the script"
if [[ $(printf '%s\n' "${SPEC_3F}" | grep -c 'spec-backlog-apply.sh <<') -ge 2 ]]; then
  pass "spec: Step 3f invokes the script by heredoc for both append and clear"
else
  fail "spec: Step 3f invokes the script by heredoc for both append and clear"
fi
if text_match "${SPEC_3F}" 'rm BACKLOG'; then
  fail "spec: Step 3f does not rm BACKLOG.md"
else
  pass "spec: Step 3f does not rm BACKLOG.md"
fi
has "${SKILLS}/spec/SKILL.md" '^- `clear` \(alone on its line' \
  "spec: BACKLOG.md Format documents the clear op"

# The Step 3c turn-close capture writes the entries the user offers. It used
# to promise to create BACKLOG.md itself, which skipped the script's
# duplicate-name check and symlink refusal.
SPEC_3C=$(awk '/^## Step 3c:/{p=1} /^## Step 3c\.5:/{p=0} p' "${SKILLS}/spec/SKILL.md")
text_has "${SPEC_3C}" 'an `append:` manifest piped to' \
  "spec: Step 3c turn-close capture appends through an append: manifest"
text_has "${SPEC_3C}" '`spec-backlog-apply.sh`, as `/spec backlog` does, never by editing' \
  "spec: Step 3c turn-close capture never edits BACKLOG.md directly"

# Step 2 routing: a brief reaches direct mode even with no SPEC.md. The old
# order checked "no SPEC.md" first, so /spec <brief> in a new project always
# interviewed.
SPEC_S2=$(awk '/^## Step 2:/{p=1} /^## Step 3a:/{p=0} p' "${SKILLS}/spec/SKILL.md")
text_has "${SPEC_S2}" 'no SPEC.md exists and `\$ARGUMENTS` is empty:\*\* Interview' \
  "spec: Step 2 interviews only on new or no-SPEC.md-and-no-arguments"
text_has "${SPEC_S2}" 'Direct spec mode \(Step 3b\),' \
  "spec: Step 2 sends a brief to direct mode whether or not SPEC.md exists"

# SPEC.md dates reach a git log command. SPEC.md is repo content, so a
# date carrying $(...) would run under /spec's Bash(*) without the format
# rule and the single quotes.
text_has "${SPEC_S2}" "--since='YYYY-MM-DD 23:59:59'" \
  "spec: Step 2 stale-proposal check single-quotes the date"
text_has "${SPEC_S2}" '\^\[0-9\]\{4\}-\[0-9\]\{2\}-\[0-9\]\{2\}\$' \
  "spec: Step 2 uses the proposal date only when it matches the date format"
SPEC_3D=$(awk '/^## Step 3d:/{p=1} /^## Step 3e:/{p=0} p' "${SKILLS}/spec/SKILL.md")
text_has "${SPEC_3D}" "--since='YYYY-MM-DD 00:00'" \
  "spec: Step 3d git log single-quotes the SPEC_META date"
text_has "${SPEC_3D}" 'same date-format rule' \
  "spec: Step 3d applies Step 2's date-format rule"

# ACTIVE annotation in every spec-writing mode. It is what keeps
# /tester design's purge-origin: from deleting an entry a spec is building;
# Step 3g set it and Steps 3a/3b/3e did not.
SPEC_S4=$(awk '/^## Step 4:/{p=1} /^## Step 5:/{p=0} p' "${SKILLS}/spec/SKILL.md")
text_has "${SPEC_S4}" 'BACKLOG adoption \(Steps 3a, 3b, 3e\)' \
  "spec: Step 4 marks entries taken on by Steps 3a/3b/3e"
text_has "${SPEC_S4}" 'adopt: <heading> \| YYYY-MM-DD' \
  "spec: Step 4 adoption pipes adopt: ops to the script"
text_has "${SPEC_S4}" 'Sharing a topic with the spec is not enough' \
  "spec: Step 4 adoption excludes mere topic overlap"
for step in 3a 3b 3e; do
  STEP_TEXT=$(awk -v s="^## Step ${step}:" '$0 ~ s {p=1; next} /^## Step /{p=0} p' "${SKILLS}/spec/SKILL.md")
  text_has "${STEP_TEXT}" 'ACTIVE in Step 4' \
    "spec: Step ${step} overlap scan points to Step 4 adoption"
done

# --- Sweep apply contract ---
# The manifest is the prompt/infrastructure boundary for backlog
# mutations: the skills pipe a manifest on stdin to
# spec-backlog-apply.sh, which parses ops (`clear`, `delete:`, `adopt:`,
# `purge-origin:`, `append:`) and mutates BACKLOG.md deterministically. Drift on op prefix or annotation
# format silently stops mutations from landing.

APPLY_SCRIPT="${REPO_DIR}/bin/spec-backlog-apply.sh"

# Script exists and is executable
if [[ -x "${APPLY_SCRIPT}" ]]; then
  pass "sweep apply: spec-backlog-apply.sh exists and is executable"
else
  fail "sweep apply: spec-backlog-apply.sh missing or not executable"
fi

# Skill references the script by name so the main-thread agent knows
# what to invoke
has "${SKILLS}/spec/SKILL.md" "spec-backlog-apply.sh" \
  "spec: Step 3g names spec-backlog-apply.sh"

# Proposal-consume mode is its own top-level step (not buried inside Step 3b).
# Keeping it as a named mode makes the numbered steps (including the script
# invocation) salient to the agent routing to it.
has "${SKILLS}/spec/SKILL.md" "Step 3g.*Proposal Consume" \
  "spec: Step 3g Proposal Consume Mode section exists"
has "${SKILLS}/spec/SKILL.md" 'Proposal consume mode \(Step 3g\)' \
  "spec: Step 2 router sends proposal-present case to Step 3g"

# /spec runs in a fork, which cannot hold a back-and-forth: a mid-run
# confirmation ends the run, and re-running the command hits the same
# question. Stale or existing proposals are handled without asking.
hasnt "${SKILLS}/spec/SKILL.md" 'Wait for (yes/no|confirmation)' \
  "spec: proposal checks proceed without a mid-run confirmation"

# Heredoc pattern: the skill must show the script being invoked with a
# heredoc so the ops go to stdin in one bash call. If the skill drifts to
# "write file, then run script" the mutation step becomes two calls
# (easier to skip) rather than one.
has "${SKILLS}/spec/SKILL.md" "spec-backlog-apply.sh <<" \
  "spec: Step 3g invokes script via heredoc on stdin"

# Script reads from stdin (cat) and does not parse SPEC.md. If someone
# reintroduces SPEC.md parsing the interface contract breaks silently.
has "${APPLY_SCRIPT}" '^manifest=\$\(cat\)' \
  "sweep apply: script reads manifest from stdin"
hasnt "${APPLY_SCRIPT}" '^SPEC=SPEC\.md' \
  "sweep apply: script does not parse SPEC.md (stdin-only interface)"

# Op prefix identity: delete:/adopt: are the only op types the script
# parses. If the skill produces a different verb it becomes a silent miss.
for op in "delete:" "adopt:"; do
  has "${SKILLS}/spec/SKILL.md" "${op}" \
    "spec: manifest op '${op}' documented in skill"
  has "${APPLY_SCRIPT}" "${op}" \
    "sweep apply: script parses '${op}' op"
done
has "${APPLY_SCRIPT}" '== "clear" \]\]' \
  "sweep apply: script parses the bare clear op"
has "${APPLY_SCRIPT}" 'clear must be the only op' \
  "sweep apply: script refuses clear beside any other op"
has "${APPLY_SCRIPT}" 'append: needs a heading' \
  "sweep apply: script refuses an append: with no heading"

# BACKLOG.md must be a regular file. A tracked symlink would make append
# write outside the repo and make the rewrite ops copy the link's target
# into the working tree, so the script refuses a symlink (live or
# dangling) or a non-regular file before any read or write.
has "${APPLY_SCRIPT}" '^if \[\[ -L "\$BACKLOG" \]\] \|\| \{ \[\[ -e "\$BACKLOG" \]\] && \[\[ ! -f "\$BACKLOG" \]\]; \}; then' \
  "sweep apply: script refuses a symlinked or non-regular BACKLOG.md"

# A `### ` line inside a fenced block is entry text, not a heading, for
# every op: clear, delete, adopt, purge-origin, and the append collision
# check (count_entries uses its own one-liner). Five gated matches.
if [[ $(grep -c '!fence && /\^### /' "${APPLY_SCRIPT}") -ge 5 ]]; then
  pass "sweep apply: heading detection is fence-aware in every op"
else
  fail "sweep apply: heading detection is not fence-aware in every op"
fi
# Fences are tracked only in the header (until the first `### ` outside a
# fence), so an unclosed fence in an entry body cannot hide later entries
# from delete, adopt, purge-origin, the append collision check, or
# count_entries. Five header-only toggles.
if [[ $(grep -c '!body && /\^```/' "${APPLY_SCRIPT}") -ge 5 ]]; then
  pass "sweep apply: fence tracking stops at the first entry in every op"
else
  fail "sweep apply: fence tracking does not stop at the first entry in every op"
fi

# Annotation format: the "(ACTIVE in spec YYYY-MM-DD)" stripper must use
# the same shape as the skill writes. Drift here breaks match-normalization.
has "${APPLY_SCRIPT}" 'ACTIVE in spec \[0-9\]' \
  "sweep apply: script's annotation pattern matches skill convention"

# --- Output verdicts ---

echo ""
echo "==> Output verdicts"

has "${SKILLS}/codereview/SKILL.md" "Changes are ready to push" \
  "codereview: success verdict documented"
has "${SKILLS}/codereview/SKILL.md" "BLOCKED.*require manual intervention" \
  "codereview: failure verdict documented"

# CODEREVIEW.md template completeness
has "${SKILLS}/codereview/SKILL.md" "No issues found" \
  "codereview: template covers clean-review state"
has "${SKILLS}/codereview/SKILL.md" "Fixes Applied" \
  "codereview: template has Fixes Applied section"
has "${SKILLS}/codereview/SKILL.md" "REVIEW_META" \
  "codereview: template has REVIEW_META footer"
for field in date commit reviewed_up_to base tier block warn note; do
  has "${SKILLS}/codereview/SKILL.md" "\"${field}\"" \
    "codereview: REVIEW_META has '${field}' field"
done

# --- Carry-forward severity ---
# Codereview Step 1 must handle prior findings correctly.

echo ""
echo "==> Carry-forward severity"

has "${SKILLS}/codereview/SKILL.md" "Listed in Accepted Risks.*downgrade to NOTE" \
  "codereview: Accepted Risks findings downgrade to NOTE"
has "${SKILLS}/codereview/SKILL.md" "Not listed in Accepted Risks.*re-report at original severity" \
  "codereview: non-accepted findings re-report at original severity"
has "${SKILLS}/codereview/SKILL.md" "Do not auto-fix.*explicit human decision" \
  "codereview: Accepted Risks findings are not auto-fixed"
has "${SKILLS}/codereview/SKILL.md" "Unreviewed findings must not silently lose severity" \
  "codereview: unreviewed findings must not silently lose severity"
has "${SKILLS}/codereview/SKILL.md" "Carry forward the Accepted Risks section" \
  "codereview: Accepted Risks carried forward across reviews"

# --- Cross-skill context graph ---
# Structural enforcement of the DAG: who reads what, terminal nodes.

echo ""
echo "==> Cross-skill context graph"

# Codereview reads SPEC.md for spec alignment
has "${SKILLS}/codereview/SKILL.md" "SPEC.md.*acceptance criteria" \
  "codereview: reads SPEC.md for spec alignment"
has "${SKILLS}/codereview/SKILL.md" "Spec alignment" \
  "codereview: spec alignment is a review dimension"
has "${SKILLS}/codereview/SKILL.md" "no SPEC.md.*skip silently" \
  "codereview: no SPEC.md does not nag"

# Architect is a terminal node (no persistent output file)
has "${SKILLS}/architect/SKILL.md" "does not produce a persistent" \
  "architect: terminal node (no persistent output file)"

# NOTE severity is never auto-fixed (codereview declares it, codefix enforces it)
has "${SKILLS}/codereview/SKILL.md" "Do not auto-fix these" \
  "codereview: NOTE findings not auto-fixed"

# --- Finding standards ---
# Opus 5+ verifies its own reasoning unprompted, so review skills carry no
# separate re-check pass. The standards a re-check used to enforce live in the
# step where findings are made. Coverage records (what was and was not
# reviewed) are facts, not re-checks, and stay.

echo ""
echo "==> Finding standards"

hasnt "${SKILLS}/codereview/SKILL.md" "Pressure Test" \
  "codereview: no separate re-check pass"
has "${SKILLS}/codereview/SKILL.md" "Evidence grounding" \
  "codereview: evidence-grounding principle present"
has "${SKILLS}/codereview/SKILL.md" "a regression-risk finding names the callers it traced" \
  "codereview: regression dimension requires traced callers"
# A doc statement the change makes false must be a WARN in both places that
# state severity: /codefix ignores NOTEs, so a false line filed as a NOTE ships.
# Newlines are folded so a re-wrap does not break the checks.
CR_S4=$(awk '/^## Step 4:/{p=1} /^## Step 5:/{p=0} p' "${SKILLS}/codereview/SKILL.md" | tr -s ' \n' ' ')
CR_S6=$(awk '/^## Step 6:/{p=1} /^## Step 6\.5:/{p=0} p' "${SKILLS}/codereview/SKILL.md" | tr -s ' \n' ' ')
text_has "${CR_S4}" "Search the project's docs .* for what the change renames, removes, or alters" \
  "codereview: Step 4 searches the docs for what the change alters"
text_has "${CR_S4}" "but not BACKLOG.md or the review-output files" \
  "codereview: Step 4 doc search leaves BACKLOG.md to spec-backlog-apply.sh"
text_has "${CR_S4}" "statement this change makes false is a WARN, even in a file the diff does not touch" \
  "codereview: Step 4 makes a falsified doc statement a WARN, in or out of the diff"
text_has "${CR_S4}" "rule the code was meant to keep, the code is wrong, not the doc" \
  "codereview: Step 4 blames the code when it breaks a documented rule"
text_has "${CR_S4}" "Missing or thin documentation is not a finding" \
  "codereview: Step 4 does not ask for more documentation"
text_has "${CR_S4}" "Dated records \(ADRs, changelogs, release notes\) .* are not stale" \
  "codereview: Step 4 exempts dated records"
text_has "${CR_S6}" "\*\*WARN\*\* — Should fix\.[^*]*a doc statement this change makes false" \
  "codereview: Step 6 WARN definition includes a falsified doc statement"
has "${README}" "^4\. .*local external reviewer" \
  "README: pipeline list starts the local reviewer at step 4"
has "${SKILLS}/codereview/SKILL.md" "refactoring that enables the main change is not a mixed concern" \
  "codereview: spaghetti dimension exempts preparatory refactoring"
hasnt "${SKILLS}/security/SKILL.md" "Pressure Test" \
  "security: no separate re-check pass"
has "${SKILLS}/security/SKILL.md" "traced through code you have read" \
  "security: attack vector must be a traced path"
has "${SKILLS}/security/SKILL.md" "a theoretical concern without one is not a BLOCK" \
  "security: BLOCK requires a reachable attack vector"
# zat-hermes lost a real defect this way: an installer's check for a listener
# read a match as none when the pipe broke. /security was sure of the mechanism
# and rated it a NOTE for low likelihood; /codefix ignores NOTEs, so it was
# carried, then trimmed, and two more installers copied the pattern.
SEC_S4=$(awk '/^## Step 4:/{p=1} /^## Step 5:/{p=0} p' "${SKILLS}/security/SKILL.md" | tr -s ' \n' ' ')
text_has "${SEC_S4}" "\*\*WARN\*\* — [^*]*a security check that passes when it cannot know" \
  "security: WARN definition includes a check that passes when it cannot know"
text_has "${SEC_S4}" "a low chance of triggering does not make it a NOTE" \
  "security: low likelihood does not lower a check that cannot know"
text_has "${SEC_S4}" "Confidence is whether the defect is real, not how often it would trigger" \
  "security: NOTE's confidence is about the defect, not its likelihood"
text_has "${SEC_S4}" "reads its whole input and misses some cases is not this kind" \
  "security: an incomplete check is not a check that cannot know"
# The scan must not leave input unread without saying so: a key in an old commit,
# a deleted file, or an untracked file used to go unreported.
SEC_S1=$(awk '/^## Step 1:/{p=1} /^## Step 2:/{p=0} p' "${SKILLS}/security/SKILL.md" | tr -s ' \n' ' ')
SEC_S2=$(awk '/^## Step 2:/{p=1} /^## Step 3:/{p=0} p' "${SKILLS}/security/SKILL.md")
SEC_S3=$(awk '/^## Step 3:/{p=1} /^## Step 4:/{p=0} p' "${SKILLS}/security/SKILL.md" | tr -s ' \n' ' ')
text_has "${SEC_S1}" "Run every command in this skill from the repository's top level" \
  "security: commands run from the top level, so none covers one directory only"
text_has "${SEC_S1}" 'prints, with a `cd` in each Bash call' \
  "security: each Bash call changes to the top level itself"
text_has "${SEC_S1}" "Rewrite a path given relative to another directory" \
  "security: scope paths are rewritten from the top level"
text_has "${SEC_S2}" "^  git ls-files --others --exclude-standard$" \
  "security: a changes-only scan lists untracked files"
text_has "${SEC_S3}" "git -c core.quotePath=false log --all --full-history -m --text -i --format=%h --name-only -G'<patterns>'" \
  "security: searches all history for keys, printing no values"
text_has "${SEC_S3}" "values, quoted or not, assigned to names" \
  "security: the history search covers unquoted values"
text_has "${SEC_S3}" "for the files in scope and the names they had before" \
  "security: a scoped history search covers earlier file names"
text_has "${SEC_S3}" "git -c core.quotePath=false log --follow --format= --name-only -- '<file>'" \
  "security: earlier file names are listed unquoted, so they match when passed back"
text_has "${SEC_S3}" "If it prints nothing, the path or the directory is wrong, and the search has not covered the file" \
  "security: a file name that matches nothing does not read as a clean history"
text_has "${SEC_S4}" 'rev-parse --is-shallow-repository` prints `true`, say that older commits were not searched' \
  "security: Coverage says when a shallow clone cut the history search short"
text_has "${SEC_S3}" "A full audit searches every file" \
  "security: a full audit's history search is not limited to some files"
text_has "${SEC_S4}" "how many commits back, and whether the pattern search covered every file" \
  "security: Coverage states how far history was checked"
has "${SKILLS}/security/SKILL.md" "reported as skipped, never as \"no issues\.\"" \
  "security: skipped dimensions are reported as skipped"
has "${SKILLS}/security/SKILL.md" "^### Coverage$" \
  "security: SECURITY.md template has a Coverage section"
has "${SKILLS}/security/SKILL.md" "Git history checked for secrets" \
  "security: Coverage records which files' git history was checked"
# A path-scoped scan replaces the whole entry, so findings in files outside
# its scope must be carried, or they vanish from SECURITY.md and from the
# SECURITY_META counts /codereview and /pr read.
has "${SKILLS}/security/SKILL.md" "; carried, not re-checked" \
  "security: carries prior findings outside the run's scope, marked not re-checked"
# zat-hermes's SECURITY.md reached 953 KB because each scan added a carry
# sentence or a dated re-check bullet to every finding. A finding holds its
# current state and one Status line replaced in place; carried NOTEs are two
# lines, so the file grows with open findings, not with the number of scans.
has "${SKILLS}/security/SKILL.md" "Status: found YYYY-MM-DD at <short-sha>; last checked YYYY-MM-DD at <short-sha>" \
  "security: each finding has a found / last-checked Status line"
# zat-hermes's 110 to 255 minute reviews came from forks that ran whole
# mutation suites, polled for them, or spawned subagents (in 2026-11 transcripts:
# /security ran the test runner in 62 of 162 forks, polled in 5, spawned
# agents in 3; /codefix polled in 1 of 93). A fork that ends its turn with
# background work running also hands its caller an unfinished result.
has "${SKILLS}/security/SKILL.md" "do not spawn subagents, and do not run the project's test, mutation," \
  "security: no subagents and no project test/mutation suite runs"
for skill in security codefix; do
  has "${SKILLS}/${skill}/SKILL.md" "Do not start background work and wait" \
    "${skill}: no background work and no polling inside the fork"
done
has "${SKILLS}/security/SKILL.md" "A finding states what is true now" \
  "security: findings record current state, not their history"
has "${SKILLS}/security/SKILL.md" 'this scan, without `; carried, not re-checked`' \
  "security: an in-scope re-check drops the carried mark"
has "${SKILLS}/security/SKILL.md" 'set to this pass and no `; carried, not re-checked`' \
  "security: a post-fix re-check drops the carried mark"
has "${SKILLS}/security/SKILL.md" "A carried NOTE is condensed to its first line" \
  "security: carried NOTEs condense to one line"
hasnt "${SKILLS}/security/SKILL.md" "carried from the YYYY-MM-DD scan" \
  "security: no per-scan carry annotation (it chained in zat-hermes)"
has "${SKILLS}/security/SKILL.md" "Carried findings count toward the SECURITY_META totals" \
  "security: carried findings count toward SECURITY_META totals"
for skill in codereview security; do
  has "${SKILLS}/${skill}/SKILL.md" "Report what you find, with your confidence" \
    "${skill}: reports findings with confidence instead of omitting them"
  hasnt "${SKILLS}/${skill}/SKILL.md" "less than 80% confident" \
    "${skill}: no omit-below-80% threshold"
  has "${SKILLS}/${skill}/SKILL.md" "findings you are not confident in" \
    "${skill}: NOTE covers findings the reviewer is not confident in"
done
hasnt "${SKILLS}/architect/SKILL.md" "Pressure Test" \
  "architect: no separate re-check pass"
has "${SKILLS}/architect/SKILL.md" "^### What counts as a finding$" \
  "architect: finding rules live in the evaluation step"
# From zat-hermes's first scored /architect run (2026-12-15): 4 of 12 findings
# were already in its records, the only HIGH among them, and that one rested on
# a page updated since. Its best find came from setting the project up for a
# made-up second person.
AR_FLAT=$(tr -s ' \n' ' ' < "${SKILLS}/architect/SKILL.md")
has "${SKILLS}/architect/SKILL.md" "^Recorded: new \| already at " \
  "architect: each finding is marked new or already recorded"
text_has "${AR_FLAT}" '`BACKLOG.md`, and any other list of deferred work' \
  "architect: reads the deferred work it marks findings against"
text_has "${AR_FLAT}" "names the source and the date it was last checked" \
  "architect: a finding on an outside fact carries its source and date"
text_has "${AR_FLAT}" "Before rating such a finding HIGH, check the source itself" \
  "architect: checks the source before a HIGH on an outside fact"
text_has "${AR_FLAT}" "no live service, no real credentials, no system install" \
  "architect: the setup trial stays inside its clone"
text_has "${AR_FLAT}" "If the project says it can be set up for another person" \
  "architect: the setup trial runs only when the project claims it"
text_has "${AR_FLAT}" 'in a clone under `mktemp -d` with its `origin` removed' \
  "architect: the setup trial uses a throwaway clone that cannot push back"
text_has "${AR_FLAT}" 'each under `env -i` with only `PATH`, `TERM`, a `HOME` inside that directory' \
  "architect: the setup trial inherits no exported key"
hasnt "${SKILLS}/tester/SKILL.md" "out loud" \
  "tester: D.3 does not ask for reasoning written out"

# --- Codefix additional constraints ---

echo ""
echo "==> Codefix constraints"

# Auto-fix scope: a finding outside the diff is fixed like any other; only
# a real choice is held for the user, by a marker both skills spell the same.
has "${SKILLS}/codereview/SKILL.md" 'gets fixed like any other when its' \
  "codereview: being outside the diff is not by itself a user decision"
has "${SKILLS}/codereview/SKILL.md" '`Requires a user decision; not for /codefix.`' \
  "codereview: names the marker that holds a finding for the user"
has "${SKILLS}/codefix/SKILL.md" '`Requires a user decision; not for /codefix.`' \
  "codefix: skips findings held for the user by the same marker"
has "${SKILLS}/codefix/SKILL.md" "One fix at a time" \
  "codefix: one-fix-at-a-time constraint"
has "${SKILLS}/codefix/SKILL.md" "No self-evaluation" \
  "codefix: no self-evaluation principle"
has "${SKILLS}/codefix/SKILL.md" "Do not.*re-run the review" \
  "codefix: does not re-run review"

# --- Built-in review integration ---
# Codereview launches Claude Code's built-in /code-review after Step 3 and
# collects it at Step 5.6. Its output must go to a file and be read only after
# the harness completion notice, so its findings cannot anchor the inline
# review. Fail-open, run once, tagged, and classified in Step 6.

echo ""
echo "==> Built-in review integration"

CR="${SKILLS}/codereview/SKILL.md"
has "${CR}" "^## Step 5.6: Built-in /code-review" \
  "codereview: Step 5.6 is the built-in review step"
has "${CR}" "launch the Step 5.6 built-in review in the background before starting Step 4" \
  "codereview: Step 3 launches the built-in review before Step 4"
has "${CR}" 'claude -p "/code-review high" --output-format json --disallowedTools "Edit,Write,NotebookEdit" > <output-file>' \
  "codereview: built-in review runs without edit tools and is redirected to a file"
has "${CR}" 'MSYS_NO_PATHCONV=1 claude -p "/code-review high"' \
  "codereview: built-in review disables Git Bash path conversion of the /code-review prompt"
has "${CR}" "mktemp /tmp/.claude-builtin-review-XXXXXX" \
  "codereview: built-in review output file uses mktemp"
if grep -qF -- "jq -r 'select(.is_error | not) | .result // empty' <output-file>; rm -f <output-file>" "${CR}"; then
  pass "codereview: built-in review read skips is_error results and removes the file"
else
  fail "codereview: built-in review read skips is_error results and removes the file"
fi
S56=$(awk '/^## Step 5.6:/{p=1} /^## Step 6:/{p=0} p' "${CR}")
# The tree-change reading excludes the review files, since /security writes
# SECURITY.md between the launch and the collection. Both readings must use
# the excluded form, or the check discards the built-in's findings on every
# full review.
TREE_HASH="{ git status --porcelain -- ':!CODEREVIEW.md' ':!SECURITY.md' ':!TESTING.md' ':!SPEC.md'; git diff -- ':!CODEREVIEW.md' ':!SECURITY.md' ':!TESTING.md' ':!SPEC.md'; } | sha256sum"
if [[ $(grep -cF -- "${TREE_HASH}" "${CR}") -ge 2 ]] \
  && ! grep -qF -- "{ git status --porcelain; git diff; }" "${CR}"; then
  pass "codereview: built-in tree-change readings exclude the review files at launch and collect"
else
  fail "codereview: built-in tree-change readings exclude the review files at launch and collect"
fi
if text_match "${S56}" "do not poll for completion"; then
  pass "codereview: Step 5.6 forbids polling for the built-in review"
else
  fail "codereview: Step 5.6 forbids polling for the built-in review"
fi
if text_match "${S56}" "Do NOT re-run it during"; then
  pass "codereview: built-in review is not re-run during the fix loop"
else
  fail "codereview: built-in review is not re-run during the fix loop"
fi
has "${CR}" "Classify the built-in review's \`\(claude-code\)\` findings" \
  "codereview: Step 6 classifies built-in findings"
has "${CR}" "^\*\*Built-in review:\*\*$" \
  "codereview: CODEREVIEW.md template records the built-in review"

# --- External reviewer integration ---
# Codereview Step 5.5 must call review-external.sh correctly.

echo ""
echo "==> External reviewer integration"

# Skill step exists and references the script
has "${SKILLS}/codereview/SKILL.md" "Step 5.5.*External" \
  "codereview: Step 5.5 is external reviewer step"
has "${SKILLS}/codereview/SKILL.md" "review-external.sh" \
  "codereview: references review-external.sh by name"

# Gating: when it runs vs. when it's skipped
has "${SKILLS}/codereview/SKILL.md" "Skipped for light review" \
  "codereview: external reviewers skipped for light review"
has "${SKILLS}/codereview/SKILL.md" "External reviewers.*once.*initial review" \
  "codereview: external reviewers run once only"
has "${SKILLS}/codereview/SKILL.md" "not on PATH.*skip silently" \
  "codereview: silent skip when script missing or no output"

# Diff excludes review files (same exclusions as marker hash)
has "${SKILLS}/codereview/SKILL.md" ":!CODEREVIEW.*review-external" \
  "codereview: diff piped to external excludes review files"

# Stderr capture and cost log routing
has "${SKILLS}/codereview/SKILL.md" "2>" \
  "codereview: captures external stderr separately"
has "${SKILLS}/codereview/SKILL.md" "cost log" \
  "codereview: routes cost log to CODEREVIEW.md"

# Cost log uses mktemp, not a fixed global path (prevents concurrent collision)
has "${SKILLS}/codereview/SKILL.md" "mktemp.*/tmp/.*cost" \
  "codereview: cost log uses mktemp (no fixed /tmp path)"

# Steps 5.5 and E.4 run review-external.sh: E.4 once, synchronously; 5.5 twice,
# the local provider in the background and the cloud providers synchronously.
# The Bash tool's 2-minute default is shorter than the script's per-provider
# REVIEW_TIMEOUT, so each call must state a Bash timeout that covers that
# default plus margin; otherwise a large diff is cut off mid-review. Every
# "<n> ms" in the step counts, and the step must state at least as many as it
# has calls.
EXT_DEFAULT_S=$(grep -oE 'REVIEW_TIMEOUT:-[0-9]+' "${REPO_DIR}/bin/review-external.sh" | head -1 | cut -d- -f2 || true)
for ext_step in "5.5:2:^## Step 5.5:,^## Step 5.6:" "E.4:1:^### Step E.4:,^### Step E.5:"; do
  ext_name="${ext_step%%:*}"; ext_rest="${ext_step#*:}"
  ext_min="${ext_rest%%:*}"; ext_bounds="${ext_rest#*:}"
  # "<n> ms" only: the prose may wrap before the word "timeout".
  ext_all=$(awk -v s="${ext_bounds%%,*}" -v e="${ext_bounds#*,}" '$0 ~ s {p=1; next} $0 ~ e {p=0} p' \
    "${SKILLS}/codereview/SKILL.md" | grep -oE '[0-9]+ ms( |$)' | cut -d' ' -f1 || true)
  ext_count=0; ext_low=""
  for ext_ms in ${ext_all}; do
    ext_count=$((ext_count + 1))
    (( ext_ms >= (EXT_DEFAULT_S + 30) * 1000 )) || ext_low="${ext_low} ${ext_ms}"
  done
  if [[ -n "${EXT_DEFAULT_S}" ]] && (( ext_count >= ext_min )) && [[ -z "${ext_low}" ]]; then
    pass "codereview: Step ${ext_name} Bash timeouts (${ext_count}) cover REVIEW_TIMEOUT default (${EXT_DEFAULT_S}s)"
  else
    fail "codereview: Step ${ext_name} needs ${ext_min} Bash timeout(s) >= REVIEW_TIMEOUT default ('${EXT_DEFAULT_S:-none}'s) + 30s; found ${ext_count}, too low:${ext_low:- none}"
  fi
done

# The local provider sends nothing off the machine, so it starts in the
# background after Step 3; the cloud providers run at Step 5.5, after the
# secret check. Each Step 5.5 call names its providers: a bare call there
# would run the local provider a second time. E.4 (external-only) runs all.
S55=$(awk '/^## Step 5.5:/{p=1} /^## Step 5.6:/{p=0} p' "${SKILLS}/codereview/SKILL.md")
has "${SKILLS}/codereview/SKILL.md" "and start the local external reviewer as Step 5.5 describes" \
  "codereview: Step 3 starts the local external reviewer"
if text_match "${S55}" -F -- "review-external.sh --check --providers local 2>/dev/null && { mktemp /tmp/.claude-local-review-XXXXXX; mktemp /tmp/.claude-local-review-XXXXXX;"; then
  pass "codereview: Step 5.5 starts the local provider only when one is configured"
else
  fail "codereview: Step 5.5 starts the local provider only when one is configured"
fi
if text_match "${S55}" -F -- "| review-external.sh --providers local > <findings-file> 2> <status-file>" \
  && text_match "${S55}" -F -- "run_in_background"; then
  pass "codereview: Step 5.5 runs the local provider in the background into two files"
else
  fail "codereview: Step 5.5 runs the local provider in the background into two files"
fi
if text_match "${S55}" -F -- '| review-external.sh --providers openai,google 2>"${COST_LOG}"'; then
  pass "codereview: Step 5.5 runs only the cloud providers synchronously"
else
  fail "codereview: Step 5.5 runs only the cloud providers synchronously"
fi
if text_match "${S55}" -E -- '\| review-external\.sh( 2>|$)'; then
  fail "codereview: every Step 5.5 review-external.sh call names its providers"
else
  pass "codereview: every Step 5.5 review-external.sh call names its providers"
fi
if text_match "${S55}" "Discard the local provider's output as well" \
  && text_match "${S55}" "remove both files without reading them"; then
  pass "codereview: a secret in the diff discards the local provider's output"
else
  fail "codereview: a secret in the diff discards the local provider's output"
fi
if text_match "${S55}" "do not poll for completion" \
  && text_match "${S55}" "Do not read either file before this step"; then
  pass "codereview: the local provider is collected on its notification, not polled or read early"
else
  fail "codereview: the local provider is collected on its notification, not polled or read early"
fi
has "${SKILLS}/codereview/SKILL.md" '\[local\] Discarded \(tree' \
  "codereview: local output from a changed tree is discarded and recorded"
OUTSUM=$(sed -n '/^## Output Summary/,$p' "${SKILLS}/codereview/SKILL.md")
if text_match "${OUTSUM}" "configured external reviewer did not deliver a full review" \
  && text_match "${OUTSUM}" "^External reviewer: \[local\]"; then
  pass "codereview: Output Summary names an external reviewer that did not deliver a full review"
else
  fail "codereview: Output Summary names an external reviewer that did not deliver a full review"
fi

# API keys reach curl on stdin (-H @-), never as an argument:
# /proc/<pid>/cmdline is readable by every local account on a host without
# hidepid, and a review call holds the key there for up to REVIEW_TIMEOUT.
# Not through process substitution either: a native Windows curl cannot open
# the /proc/<pid>/fd path that -H @<(...) hands it, so every call failed.
hasnt "${REPO_DIR}/bin/review-external.sh" '-H "(Authorization: Bearer|x-goog-api-key: )\$\{' \
  "script: no API key passed to curl as an argument"
has "${REPO_DIR}/bin/review-external.sh" "Authorization: Bearer %s.*\\| curl " \
  "script: OpenAI key reaches curl on stdin"
has "${REPO_DIR}/bin/review-external.sh" "x-goog-api-key: %s.*\\| curl " \
  "script: Google key reaches curl on stdin"
has "${REPO_DIR}/bin/review-external.sh" '-H @- \\$' \
  "script: curl reads the key header from stdin (-H @-)"
hasnt "${REPO_DIR}/bin/review-external.sh" '-H @<\(' \
  "script: no curl header through process substitution (native Windows curl cannot open it)"

# demux strips terminal control characters from both provider streams before
# anything reaches the terminal, so a steered model cannot hide a finding's text.
has "${REPO_DIR}/bin/review-external.sh" '_sanitize < "\$\{err\}" >&2' \
  "script: demux strips control characters from provider stderr"
has "${REPO_DIR}/bin/review-external.sh" 'done < <\(_sanitize < "\$\{out\}"\)' \
  "script: demux strips control characters from provider stdout"

# CODEREVIEW.md template covers all exit states
has "${SKILLS}/codereview/SKILL.md" "External reviewers:" \
  "codereview: CODEREVIEW.md template has External reviewers section"
has "${SKILLS}/codereview/SKILL.md" "None configured" \
  "codereview: template covers no-providers-configured state"
has "${SKILLS}/codereview/SKILL.md" 'Skipped.*light review' \
  "codereview: template covers light-review skip state"

# Provider tag preservation through to findings and fixes
has "${SKILLS}/codereview/SKILL.md" "provider.*tag" \
  "codereview: preserves provider tags in findings"
has "${SKILLS}/codereview/SKILL.md" "provider attribution" \
  "codereview: fixes section attributes external findings to provider"

# --- /codereview external mode (Step 0 dispatch + External-Only Mode) ---
# Mode dispatch is interpreted by the LLM, so structural lint must enforce
# the contract points: (a) argument-hint advertises the mode, (b) Step 0
# dispatches to both branches, (c) External-Only Mode invokes the
# --check pre-flight gate, (d) External-Only Mode body does NOT mutate
# the marker or invoke /codefix (those are full-review-only).

CR_SKILL="${SKILLS}/codereview/SKILL.md"

# (a) Frontmatter advertises external mode.
has "${CR_SKILL}" "argument-hint:.*external" \
  "codereview: argument-hint advertises external mode"

# (b) Step 0 dispatch block exists with both branches named.
has "${CR_SKILL}" "^## Step 0: Dispatch on arguments" \
  "codereview: Step 0 dispatch block exists"
has "${CR_SKILL}" "Full Review Mode.*Proceed to Step 1" \
  "codereview: Step 0 dispatches empty-args to Full Review Mode"
has "${CR_SKILL}" 'First token is `external`' \
  "codereview: Step 0 dispatches external keyword"
has "${CR_SKILL}" "Unknown mode for /codereview" \
  "codereview: Step 0 rejects unknown args with explicit message"

# (c) External-Only Mode section with Step E.1 invokes the pre-flight check.
has "${CR_SKILL}" "^## External-Only Mode" \
  "codereview: External-Only Mode section exists"
has "${CR_SKILL}" "^### Step E.1: Pre-check Reviewer Configuration" \
  "codereview: Step E.1 anchor exists"

# Locate the External-Only Mode body (between section heading and Step 1).
CR_EXTMODE_START=$(grep -n '^## External-Only Mode' "${CR_SKILL}" | head -1 | cut -d: -f1)
CR_EXTMODE_END=$(grep -n '^## Step 1:' "${CR_SKILL}" | head -1 | cut -d: -f1)
if [[ -n "${CR_EXTMODE_START}" ]] && [[ -n "${CR_EXTMODE_END}" ]] \
   && [[ "${CR_EXTMODE_START}" -lt "${CR_EXTMODE_END}" ]]; then
  pass "codereview: External-Only Mode bracketed between section heading (line ${CR_EXTMODE_START}) and Step 1 (line ${CR_EXTMODE_END})"
else
  FAILS=$((FAILS + 1)); TOTAL=$((TOTAL + 1))
  printf '  FAIL codereview: could not locate External-Only Mode bounds (start=%s end=%s)\n' \
    "${CR_EXTMODE_START:-?}" "${CR_EXTMODE_END:-?}"
fi

# Step E.1 in the External-Only Mode body invokes the --check pre-flight.
if [[ -n "${CR_EXTMODE_START}" ]] && [[ -n "${CR_EXTMODE_END}" ]]; then
  if text_match "$(sed -n "${CR_EXTMODE_START},${CR_EXTMODE_END}p" "${CR_SKILL}")" \
       -E 'review-external\.sh --check'; then
    pass "codereview: Step E.1 invokes review-external.sh --check"
  else
    FAILS=$((FAILS + 1)); TOTAL=$((TOTAL + 1))
    printf '  FAIL codereview: External-Only Mode missing review-external.sh --check invocation\n'
  fi
else
  FAILS=$((FAILS + 1)); TOTAL=$((TOTAL + 1))
  printf '  FAIL codereview: cannot check Step E.1 invocation without External-Only Mode bounds\n'
fi

# Step E.4 must pipe the diff through review-external.sh with --range "<range>"
# so the COMMITS context block prepended to the user message matches the user's
# range, not the script's @{upstream}..HEAD fallback. Without this the reviewer
# sees a commit-summary that mismatches the diff whenever the user-supplied
# range differs from the branch's upstream.
if [[ -n "${CR_EXTMODE_START}" ]] && [[ -n "${CR_EXTMODE_END}" ]]; then
  if text_match "$(sed -n "${CR_EXTMODE_START},${CR_EXTMODE_END}p" "${CR_SKILL}")" \
       -E 'review-external\.sh --range'; then
    pass "codereview: Step E.4 invokes review-external.sh --range"
  else
    FAILS=$((FAILS + 1)); TOTAL=$((TOTAL + 1))
    printf '  FAIL codereview: External-Only Mode missing review-external.sh --range invocation\n'
  fi
else
  FAILS=$((FAILS + 1)); TOTAL=$((TOTAL + 1))
  printf '  FAIL codereview: cannot check Step E.4 invocation without External-Only Mode bounds\n'
fi

# The range reaches git in E.2, E.3, and E.4, but the script's leading-dash
# refusal covers only E.4's --range. A range such as --output=<path> made
# E.3's `git diff` write the diff to that path, and rev-parse echoed it as
# valid. --end-of-options makes git read it as a revision, which fails.
CR_EXTMODE_BODY=$(sed -n "${CR_EXTMODE_START:-1},${CR_EXTMODE_END:-1}p" "${CR_SKILL}")
if [[ $(printf '%s\n' "${CR_EXTMODE_BODY}" | grep -c 'git diff --end-of-options <range> --') -ge 2 ]]; then
  pass "codereview: Steps E.3 and E.4 pass the range after --end-of-options"
else
  fail "codereview: Steps E.3 and E.4 pass the range after --end-of-options"
fi
text_has "${CR_EXTMODE_BODY}" 'git rev-parse --verify --quiet --end-of-options "<ref>\^\{commit\}"' \
  "codereview: Step E.2 validates refs with rev-parse --verify --end-of-options"
if text_match "${CR_EXTMODE_BODY}" -E 'git diff <range>'; then
  fail "codereview: no External-Only Mode git diff takes the range without --end-of-options"
else
  pass "codereview: no External-Only Mode git diff takes the range without --end-of-options"
fi

# (d) External-Only Mode body does NOT contain `codereview-marker write`
# (no marker write in external mode) or `/codefix` invocation (no fix loop).
if [[ -n "${CR_EXTMODE_START}" ]] && [[ -n "${CR_EXTMODE_END}" ]]; then
  if text_match "$(sed -n "${CR_EXTMODE_START},${CR_EXTMODE_END}p" "${CR_SKILL}")" \
       -E 'codereview-marker write'; then
    FAILS=$((FAILS + 1)); TOTAL=$((TOTAL + 1))
    printf '  FAIL codereview: External-Only Mode contains codereview-marker write (must NOT mutate marker)\n'
  else
    pass "codereview: External-Only Mode does not write the push marker"
  fi
else
  FAILS=$((FAILS + 1)); TOTAL=$((TOTAL + 1))
  printf '  FAIL codereview: cannot check marker invariant without External-Only Mode bounds\n'
fi

if [[ -n "${CR_EXTMODE_START}" ]] && [[ -n "${CR_EXTMODE_END}" ]]; then
  if text_match "$(sed -n "${CR_EXTMODE_START},${CR_EXTMODE_END}p" "${CR_SKILL}")" \
       -E '(Skill\(codefix\)|invoke `?/codefix`?[^.])|/codefix'; then
    # Footer says "edit manually or run /codefix" — that's a USER hint, not
    # an invocation. Distinguish by checking for active-voice invocation prose.
    if text_match "$(sed -n "${CR_EXTMODE_START},${CR_EXTMODE_END}p" "${CR_SKILL}")" \
         -E '(invoke `?/codefix`?[^.]|Skill\(codefix\)|/codefix to apply)'; then
      FAILS=$((FAILS + 1)); TOTAL=$((TOTAL + 1))
      printf '  FAIL codereview: External-Only Mode invokes /codefix (must NOT)\n'
    else
      pass "codereview: External-Only Mode does not invoke /codefix (only references it as user hint in footer)"
    fi
  else
    pass "codereview: External-Only Mode does not reference /codefix"
  fi
else
  FAILS=$((FAILS + 1)); TOTAL=$((TOTAL + 1))
  printf '  FAIL codereview: cannot check codefix invariant without External-Only Mode bounds\n'
fi

# Footer disclaimer: the user-visible block must explicitly state that
# CODEREVIEW.md, the marker, and /codefix were not mutated. This is the
# load-bearing prose that prevents users from confusing external mode
# with the gate semantics of full review. The disclaimer can wrap across
# lines, so flatten the section to a single line before matching. (GNU
# `grep -z` would do this too, but BSD/macOS `-z` means something else,
# so `tr` is the portable way to get one-string semantics.)
if [[ -n "${CR_EXTMODE_START}" ]] && [[ -n "${CR_EXTMODE_END}" ]]; then
  if text_match "$(sed -n "${CR_EXTMODE_START},${CR_EXTMODE_END}p" "${CR_SKILL}" | tr '\n' ' ')" \
       -E 'did NOT update CODEREVIEW\.md[^.]*push marker[^.]*/codefix'; then
    pass "codereview: External-Only Mode footer disclaims CODEREVIEW.md / marker / codefix mutation"
  else
    FAILS=$((FAILS + 1)); TOTAL=$((TOTAL + 1))
    printf '  FAIL codereview: External-Only Mode footer missing the no-mutation disclaimer\n'
  fi
fi

# Script-level contracts (structural, not runtime)
SCRIPT="${REPO_DIR}/bin/review-external.sh"
has "${SCRIPT}" "REVIEW_TIMEOUT" \
  "script: configurable per-provider timeout"
has "${SCRIPT}" 'max-time.*TIMEOUT' \
  "script: timeout applied to curl calls"
has "${SCRIPT}" '^\[\[ -n "\$\{LOCAL_REVIEW_SCRIPT:-\}" \]\] && HAS_LOCAL=true' \
  "script: a set LOCAL_REVIEW_SCRIPT turns the local provider on"
has "${SCRIPT}" '\[local\] Cannot run: \$\{problem\}' \
  "script: a configured local provider that cannot run says why"
has "${SCRIPT}" 'cannot run: \$\{problem\}' \
  "script: --check reports a configured local provider that cannot run"
has "${SCRIPT}" "GEMINI_EFFORT.*not a valid" \
  "script: validates GEMINI_EFFORT (thinking level or numeric budget)"
has "${SCRIPT}" 'BLOCK.WARN.NOTE' \
  "script: output format uses BLOCK/WARN/NOTE severity tags"
has "${SCRIPT}" 'sed.*openai' \
  "script: tags openai findings with provider name"
has "${SCRIPT}" 'sed.*google' \
  "script: tags google findings with provider name"
has "${SCRIPT}" 'sed.*local' \
  "script: tags local findings with provider name"
has "${SCRIPT}" "exit 0" \
  "script: default path exits 0 (fail-open)"

# --check / default split (used by /codereview external as a pre-flight gate).
# --check is the only fail-loud path: exit 1 when no providers are configured,
# exit 2 on bad args. The default no-flag path must keep its silent-exit-0
# fallback so the full /codereview Step 5.5 stays fail-open. Behavioral tests
# in tests/test-review-external.sh exercise all four cases.
has "${SCRIPT}" "CHECK_ONLY=true" \
  "script: --check flag handled"
has "${SCRIPT}" "No external reviewers configured" \
  "script: --check emits clear no-config message on stderr"
has "${SCRIPT}" 'if ! \${HAS_OPENAI} && ! \${HAS_GOOGLE} && ! \${HAS_LOCAL}' \
  "script: default path retains no-providers silent-exit-0 fallback"

# --range flag: paired with /codereview external Step E.4 so the COMMITS
# context block matches the user's range. Default no-flag path must keep
# its @{upstream}..HEAD fallback so /codereview Step 5.5 (which does NOT
# pass --range) is unchanged.
has "${SCRIPT}" '\-\-range\)' \
  "script: --range flag parsed"
has "${SCRIPT}" 'git log --oneline "\${RANGE}"' \
  "script: --range used for COMMIT_SUMMARY"
has "${SCRIPT}" '\$\{UPSTREAM\}\.\.HEAD' \
  "script: @{upstream}..HEAD fallback retained when --range absent"

# --providers: /codereview Step 5.5 runs the local provider and the cloud
# providers as separate calls. A provider left out must not run, so the
# cloud providers never receive a diff the secret check has not passed.
has "${SCRIPT}" '\-\-providers\)' \
  "script: --providers flag parsed"
for prov in openai:OPENAI google:GOOGLE local:LOCAL; do
  has "${SCRIPT}" "\",\\\$\{PROVIDERS\},\" == \*\",${prov%%:*},\"\* \]\] \|\| HAS_${prov#*:}=false" \
    "script: --providers turns off ${prov%%:*} when it is not named"
done

# Provider call_* functions must use 'return' not 'exit' so a single provider
# failure cannot abort the parallel run. Awk extracts function bodies and
# fails on any 'exit' statement inside them.
if awk '
  /^call_(openai|google|local)\(\) \{/ { in_func=1; next }
  in_func && /^\}/ { in_func=0; next }
  in_func && /[[:space:]]exit[[:space:]]/ { bad=1 }
  END { exit bad ? 1 : 0 }
' "${SCRIPT}"; then
  pass "script: provider call_* functions use return, not exit (fail-open)"
else
  fail "script: provider call_* function contains exit (should use return)"
fi

# --- Concurrency safety ---
# Temp files must use mktemp (not fixed paths). Background processes must
# be waited on before cleanup. Config must be overridable for test isolation.

echo ""
echo "==> Concurrency safety"

# review-external.sh: all temp files use mktemp
for varname in SYSTEM_FILE USER_FILE OPENAI_OUT GOOGLE_OUT LOCAL_OUT; do
  has "${SCRIPT}" "${varname}=.\(mktemp" \
    "script: ${varname} uses mktemp"
done

# review-external.sh: EXIT trap waits for background jobs before cleanup
has "${SCRIPT}" "trap.*wait.*rm" \
  "script: EXIT trap waits for background jobs before cleanup"

# review-external.sh: background job PIDs captured and waited on
has "${SCRIPT}" 'OPENAI_PID=\$!' \
  "script: captures openai background PID"
has "${SCRIPT}" 'GOOGLE_PID=\$!' \
  "script: captures google background PID"
has "${SCRIPT}" "wait.*OPENAI_PID" \
  "script: waits for openai background job"
has "${SCRIPT}" "wait.*GOOGLE_PID" \
  "script: waits for google background job"
has "${SCRIPT}" 'LOCAL_PID=\$!' \
  "script: captures local background PID"
has "${SCRIPT}" "wait.*LOCAL_PID" \
  "script: waits for local background job"

# review-external.sh: config path overridable for test isolation
has "${SCRIPT}" "CLAUDE_REVIEWER_ENV" \
  "script: config path overridable via CLAUDE_REVIEWER_ENV"

# Codereview skill: no fixed /tmp paths (all use mktemp or project-scoped hash)
hasnt "${SKILLS}/codereview/SKILL.md" '/tmp/\.claude-external-cost\.log' \
  "codereview: no fixed /tmp cost log path (must use mktemp)"

# --- Codereview bypass ---
# Skill description must not contain bypass instructions.

echo ""
echo "==> Codereview bypass removed"

hasnt "${SKILLS}/codereview/SKILL.md" "touch.*/tmp/.*codereview" \
  "codereview: no bypass touch command in description"

# --- Accepted Risks ---
# Both codereview and security must have Accepted Risks in their templates.

echo ""
echo "==> Accepted Risks consistency"

has "${SKILLS}/codereview/SKILL.md" "Accepted Risks" \
  "codereview: template has Accepted Risks section"
has "${SKILLS}/security/SKILL.md" "Accepted Risks" \
  "security: template has Accepted Risks section"
has "${SKILLS}/codereview/SKILL.md" "Listed in Accepted Risks" \
  "codereview: carry-forward checks Accepted Risks"

# --- Skill effort levels ---
# Frontmatter effort overrides the session level in both directions, so only
# fixed-difficulty skills set it. Judgment skills inherit the session level.
# README states each level; the install script seeds effortLevel only if unset.

echo ""
echo "==> Skill effort levels"

for pair in security:max codereview:high codefix:high pr:medium; do
  IFS=: read -r skill level <<< "${pair}"
  has "${SKILLS}/${skill}/SKILL.md" "^effort: ${level}$" \
    "${skill}: frontmatter effort is ${level}"
  has "${README}" "\`/${skill}\` at \`${level}\`" \
    "README: states /${skill} effort as ${level}"
done
# The /codereview and /security sections each restate their level, which
# drifted once: README kept "effort: xhigh" after a level change.
for pair in codereview:high security:max; do
  IFS=: read -r skill level <<< "${pair}"
  has "${README}" "The skill runs at \`effort: ${level}\` via frontmatter" \
    "README: /${skill} section states effort ${level}"
done
hasnt "${README}" "The skill runs at \`effort: xhigh\` via frontmatter" \
  "README: no skill section left at a superseded effort"
for skill in spec architect tester; do
  hasnt "${SKILLS}/${skill}/SKILL.md" "^effort:" \
    "${skill}: no frontmatter effort (inherits session level)"
done
has "${REPO_DIR}/zat.env-install.sh" '\.effortLevel //= "xhigh"' \
  "install: seeds effortLevel only when unset"
# Claude Code reads Opus 5.5 and later models' level per model and ignores a
# top-level effortLevel in user settings for them, so the daily model needs
# its own seed, also only when unset.
has "${REPO_DIR}/zat.env-install.sh" '\.modelSettings\[\$m\]\.effortLevel //= "xhigh"' \
  "install: seeds per-model effortLevel only when unset"
has "${REPO_DIR}/zat.env-install.sh" "^EFFORT_MODELS='\[.*\"claude-opus-5-5\"" \
  "install: EFFORT_MODELS includes the daily model"
has "${REPO_DIR}/zat.env-install.sh" '\.autoUpdatesChannel //= "stable"' \
  "install: seeds the stable update channel only when unset, so a /config choice survives"
# Claude Code honors only false for these keys and treats true as unset, so //=
# is what lets a user who wants claude.ai sync keep it: an explicit true
# survives re-runs. A plain = false would override that choice on every run.
for key in syncClaudeAiSkills syncClaudeAiPlugins; do
  has "${REPO_DIR}/zat.env-install.sh" "\\.${key} //= false" \
    "install: turns off ${key} only when unset, so an explicit true survives"
  hasnt "${REPO_DIR}/zat.env-install.sh" "\\.${key} = " \
    "install: never overwrites ${key}"
  has "${README}" "\`${key}\`" \
    "README: documents the ${key} default"
done
has "${REPO_DIR}/zat.env-install.sh" '\.autoMode\.classifyAllShell = true' \
  "install: auto mode classifies every shell command"
has "${REPO_DIR}/hooks/allow-venv-source.sh" "permission_mode // empty'\)\" == \"auto\"" \
  "venv hook: makes no decision in auto mode (an allow would skip the classifier)"
has "${REPO_DIR}/claude/global-claude.md" '\.venv/bin/pytest' \
  "global conventions: run venv tools directly instead of sourcing activate"
# global-claude.md loads on every machine, but a bind address depends on one
# machine's tailnet and firewall. "Bind to 0.0.0.0" lived there and leaned on
# a UFW that Docker publishes bypass and hw-bootstrap.sh never set up; the
# rule lives in networking.md, which binds the Tailscale address.
hasnt "${REPO_DIR}/claude/global-claude.md" '0\.0\.0\.0' \
  "global conventions: no bind-address rule (machine-specific, in networking.md)"
has "${REPO_DIR}/claude/references/networking.md" 'tailscale ip -4' \
  "networking.md: services bind the Tailscale address"
has "${SKILLS}/codereview/SKILL.md" "Finish the run\.\*\* This review runs unattended in a fork" \
  "codereview: states when the forked review counts as finished"
has "${SKILLS}/codereview/SKILL.md" "Do not end the turn" \
  "codereview: forbids ending the turn on a progress note"

# --- Uncommitted prior entry guard ---
# Rolling files condense the prior entry to one line, relying on git history
# as the archive. When the file is uncommitted, the skill carries the prior
# content forward verbatim instead, and drops its META footer so file-wide
# META greps (/codereview Step 2, /pr merge) still see exactly one footer.

echo ""
echo "==> Uncommitted prior entry guard"

for pair in security:SECURITY:SECURITY_META codereview:CODEREVIEW:REVIEW_META tester:TESTING:TESTING_META; do
  IFS=: read -r skill file meta <<< "${pair}"
  has "${SKILLS}/${skill}/SKILL.md" "git status --porcelain -- ${file}\.md" \
    "${skill}: checks ${file}.md for uncommitted changes before condensing"
  has "${SKILLS}/${skill}/SKILL.md" "## Prior review carried forward \(uncommitted; not current findings\)" \
    "${skill}: carried-forward heading present"
  has "${SKILLS}/${skill}/SKILL.md" "must contain exactly one \`${meta}\` line" \
    "${skill}: carried-forward block drops its ${meta} footer"
done
# From below the top level, that status check prints nothing for an uncommitted
# file, which reads as committed. /codereview says it in Step 0, for both modes.
# /security's copy is pinned with its history search.
for pair in codereview:0 tester:1; do
  IFS=: read -r skill step <<< "${pair}"
  SECTION=$(awk -v s="^## Step ${step}:" '$0 ~ s{p=1; next} /^## /{p=0} p' "${SKILLS}/${skill}/SKILL.md" | tr -s ' \n' ' ')
  text_has "${SECTION}" "[Rr]un every command in this skill from the repository's top level, which \`git rev-parse --show-toplevel\` prints, with a \`cd\` in each Bash call" \
    "${skill}: Step ${step} has every command run from the top level"
done

# --- Tester/spec cross-skill contracts ---
# /tester design writes a contract under an exact H1 heading and emits
# BACKLOG entries with a canonical Origin form. Audit mode preserves the
# H1 block. Destructive BACKLOG mutations go through spec-backlog-apply.sh.
# Drift in any one site silently breaks the design/audit/sweep loop.

echo ""
echo "==> Tester/spec cross-skill contracts"

TESTER="${SKILLS}/tester/SKILL.md"
SPEC_SKILL="${SKILLS}/spec/SKILL.md"
APPLY_SCRIPT="${REPO_DIR}/bin/spec-backlog-apply.sh"

# Contract H1 heading is identical in the design step and the audit
# preservation clause. Both sites must reference the exact literal.
has "${TESTER}" '# Durable test-architecture contract' \
  "tester: contract H1 heading present"
# Count occurrences: must be >= 2 (design step writes it, audit step preserves it).
if [[ -f "${TESTER}" ]]; then
  hits=$(grep -c '# Durable test-architecture contract' "${TESTER}" || true)
  if [[ "${hits}" -ge 2 ]]; then
    pass "tester: contract H1 heading appears in both design and audit sections (${hits} hits)"
  else
    FAILS=$((FAILS + 1)); TOTAL=$((TOTAL + 1))
    printf '  FAIL tester: contract H1 heading should appear >= 2 times, got %s\n' "${hits}"
  fi
fi

# Design mode routes on `design` token and rejects other tokens.
has "${TESTER}" 'Exactly `design`' \
  "tester: Step 0 routes on exact 'design' token"
has "${TESTER}" 'Unknown mode for /tester' \
  "tester: Step 0 rejects unknown modes with named error"

# Canonical Origin form is identical in /tester and /spec.
has "${TESTER}" 'tester design YYYY-MM-DD' \
  "tester: Origin canonical form 'tester design YYYY-MM-DD'"
has "${SPEC_SKILL}" 'tester design YYYY-MM-DD' \
  "spec: BACKLOG.md Format names 'tester design YYYY-MM-DD' as canonical Origin"

# BACKLOG.md four-field entry template is duplicated in /tester design mode
# and must match /spec's template field-for-field. A rename in tester/SKILL.md
# that drifts from spec/SKILL.md would silently break /spec's sweep and
# overlap consumers.
for field in "One-line description" "Why deferred" "Revisit criteria" "Origin"; do
  has "${TESTER}" "\*\*${field}" \
    "tester: design mode entry field '${field}' matches /spec template"
done

# purge-origin op keyword is consistent between skill prompts and script parser.
has "${TESTER}" 'purge-origin:' \
  "tester: design mode invokes purge-origin op"
has "${SPEC_SKILL}" 'purge-origin:' \
  "spec: BACKLOG manifest format documents purge-origin op"
has "${APPLY_SCRIPT}" 'purge-origin:\*)' \
  "spec-backlog-apply.sh: parser handles purge-origin op"

# append/end-append is a multi-line op; all three sites must agree on the
# keyword and the delimiter or the block parse breaks silently.
has "${TESTER}" 'append:' \
  "tester: design mode invokes append op"
has "${TESTER}" 'end-append' \
  "tester: design mode uses end-append delimiter"
has "${SPEC_SKILL}" 'append:' \
  "spec: BACKLOG manifest format documents append op"
has "${SPEC_SKILL}" 'end-append' \
  "spec: BACKLOG manifest format documents end-append delimiter"
has "${APPLY_SCRIPT}" 'append:\*)' \
  "spec-backlog-apply.sh: parser handles append op"
has "${APPLY_SCRIPT}" 'end-append' \
  "spec-backlog-apply.sh: parser recognizes end-append delimiter"

# Design mode must delegate ALL BACKLOG mutations to the script, not use
# sed -i / shell-redirect / cat-append / Edit on prior-content patterns.
# (The `append:` op is the replacement for LLM-executed appends.)
hasnt "${TESTER}" 'sed -i.*BACKLOG' \
  "tester: no sed -i on BACKLOG.md"
hasnt "${TESTER}" '> BACKLOG\.md' \
  "tester: no shell redirect overwrite of BACKLOG.md"
hasnt "${TESTER}" '>> BACKLOG\.md' \
  "tester: no shell-append redirect to BACKLOG.md (use append: op)"
hasnt "${TESTER}" 'cat >> BACKLOG' \
  "tester: no cat-append to BACKLOG.md (use append: op)"

# Tester and spec must invoke the script via PATH (bare name), not a
# project-relative `bin/` prefix. Downstream projects don't carry the
# repo's bin/ directory; only the ~/bin/ symlink (via PATH) works.
# The `<<` anchor scopes this to heredoc invocations, so prose references
# to the in-repo source path in CLAUDE.md and the Format section remain valid.
hasnt "${TESTER}" 'bin/spec-backlog-apply\.sh <<' \
  "tester: invokes script via PATH, not project-relative bin/ prefix"
hasnt "${SPEC_SKILL}" 'bin/spec-backlog-apply\.sh <<' \
  "spec: invokes script via PATH, not project-relative bin/ prefix"

# ACTIVE-annotation preservation: both the script and the skill must refer
# to the same annotation format so revisions don't lose adopted entries.
has "${TESTER}" 'ACTIVE in spec' \
  "tester: Design Mode references ACTIVE annotation (preservation gate)"
has "${APPLY_SCRIPT}" 'ACTIVE in spec' \
  "spec-backlog-apply.sh: script references ACTIVE annotation (preserves on purge)"

# Audit-mode preservation mechanics: the instruction to the LLM must name
# the Edit tool (safer than Write) and must tell the LLM to read the
# contract before a full-file Write so the section survives reconstruction.
# The instruction is the only guard against silent truncation of the
# durable contract block.
has "${TESTER}" 'Prefer the Edit tool' \
  "tester: audit preservation prefers Edit over Write"
has "${TESTER}" 'existing TESTING.md in full' \
  "tester: audit preservation tells LLM to Read before full-file Write"
has "${TESTER}" 'Read the file again and confirm' \
  "tester: audit preservation has post-write verification step"

# Locate the D.5 / D.5.5 / D.6 anchors once; all subsequent checks
# scope into these ranges. The escaped-dot patterns disambiguate D.5
# from D.5.5 (otherwise `^### Step D.5` matches both).
TESTER_D5_LINE=$(grep -n '^### Step D\.5: ' "${TESTER}" | head -1 | cut -d: -f1)
TESTER_D55_LINE=$(grep -n '^### Step D\.5\.5: ' "${TESTER}" | head -1 | cut -d: -f1)
TESTER_D6_LINE=$(grep -n '^### Step D\.6: ' "${TESTER}" | head -1 | cut -d: -f1)

# Canonical Origin literal must appear in Step D.5 specifically (the
# producer), not only in the general prose. Range tightened to D.5–D.5.5
# so a literal that drifted into D.5.5 wouldn't accidentally satisfy this.
if [[ -n "${TESTER_D5_LINE}" ]] && [[ -n "${TESTER_D55_LINE}" ]]; then
  if text_match "$(sed -n "${TESTER_D5_LINE},${TESTER_D55_LINE}p" "${TESTER}")" 'tester design YYYY-MM-DD'; then
    pass "tester: canonical Origin literal present in Step D.5"
  else
    FAILS=$((FAILS + 1)); TOTAL=$((TOTAL + 1))
    printf '  FAIL tester: Step D.5 missing canonical Origin literal "tester design YYYY-MM-DD"\n'
  fi
else
  FAILS=$((FAILS + 1)); TOTAL=$((TOTAL + 1))
  printf '  FAIL tester: could not locate Step D.5 / D.5.5 anchors for Origin placement check\n'
fi

# Step D.5.5 (pre-apply checklist) anchor exists.
has "${TESTER}" '### Step D.5.5: Pre-apply checklist' \
  "tester: Step D.5.5 anchor exists"

# Position: D.5.5 falls strictly between D.5 and D.6.
if [[ -n "${TESTER_D5_LINE}" ]] && [[ -n "${TESTER_D55_LINE}" ]] && [[ -n "${TESTER_D6_LINE}" ]] \
   && [[ "${TESTER_D5_LINE}" -lt "${TESTER_D55_LINE}" ]] \
   && [[ "${TESTER_D55_LINE}" -lt "${TESTER_D6_LINE}" ]]; then
  pass "tester: Step D.5.5 positioned between D.5 (line ${TESTER_D5_LINE}) and D.6 (line ${TESTER_D6_LINE})"
else
  FAILS=$((FAILS + 1)); TOTAL=$((TOTAL + 1))
  printf '  FAIL tester: Step D.5.5 not positioned between D.5 and D.6 (D.5=%s D.5.5=%s D.6=%s)\n' \
    "${TESTER_D5_LINE:-?}" "${TESTER_D55_LINE:-?}" "${TESTER_D6_LINE:-?}"
fi

# D.5.5 names each of the five required components by name. A drift that
# silently drops a component would shrink the user's course-correct surface.
if [[ -n "${TESTER_D55_LINE}" ]] && [[ -n "${TESTER_D6_LINE}" ]]; then
  D55_BLOCK=$(sed -n "${TESTER_D55_LINE},${TESTER_D6_LINE}p" "${TESTER}")
  for component in "Signals fingerprint" "Contract shape" "Rollout entry count" "Per-entry overlap" "SPEC tension"; do
    if text_match "${D55_BLOCK}" -F "${component}"; then
      pass "tester: D.5.5 names component '${component}'"
    else
      FAILS=$((FAILS + 1)); TOTAL=$((TOTAL + 1))
      printf '  FAIL tester: D.5.5 missing component name "%s"\n' "${component}"
    fi
  done

  # Always-on must be explicit so a future revision doesn't gate the
  # checklist behind an opt-in flag.
  if text_match "${D55_BLOCK}" -E 'always posted|always-on|no flag-gating|no opt-out'; then
    pass "tester: D.5.5 explicitly states always-on (no flag-gating)"
  else
    FAILS=$((FAILS + 1)); TOTAL=$((TOTAL + 1))
    printf '  FAIL tester: D.5.5 missing always-on guard (expected one of: always posted / always-on / no flag-gating / no opt-out)\n'
  fi

  # Flag-not-block on SPEC tension must be explicit so a future revision
  # doesn't silently turn the flag into a gate.
  if text_match "${D55_BLOCK}" -E 'never block|flag, never block|flag-not-block'; then
    pass "tester: D.5.5 SPEC tension explicitly states flag-not-block"
  else
    FAILS=$((FAILS + 1)); TOTAL=$((TOTAL + 1))
    printf '  FAIL tester: D.5.5 SPEC tension missing flag-not-block guard\n'
  fi

  # Visible-heading template: D.5.5 must pin the literal '## Pre-apply
  # checklist' H2 so the user can grep their transcript for it and so the
  # model has a copy-fillable scaffold rather than only prose. Added after
  # a daydream run where the model collapsed the checklist into the D.7
  # report and skipped the gate entirely.
  if text_match "${D55_BLOCK}" -F '## Pre-apply checklist'; then
    pass "tester: D.5.5 pins the literal '## Pre-apply checklist' heading"
  else
    FAILS=$((FAILS + 1)); TOTAL=$((TOTAL + 1))
    printf "  FAIL tester: D.5.5 missing literal '## Pre-apply checklist' heading template\n"
  fi

  # Hard-gate phrase: D.5.5 must explicitly forbid Edit/Write/Bash before
  # the checklist is emitted. Without this, the model can interpret "post
  # a fixed-structure block" as "include in your response alongside tool
  # calls" rather than "emit as a standalone message first."
  if text_match "${D55_BLOCK}" -F 'Do not invoke Edit, Write, or Bash'; then
    pass "tester: D.5.5 carries the no-tool-call-before-checklist hard gate"
  else
    FAILS=$((FAILS + 1)); TOTAL=$((TOTAL + 1))
    printf "  FAIL tester: D.5.5 missing hard-gate phrase 'Do not invoke Edit, Write, or Bash'\n"
  fi

  # Text-message framing: the checklist must be emitted as a visible text
  # message, not buried in a multi-tool-call response. The phrase below is
  # what makes that explicit and is paired with the hard gate above.
  if text_match "${D55_BLOCK}" -F 'as a text message before any further tool call'; then
    pass "tester: D.5.5 frames checklist as a text message before any tool call"
  else
    FAILS=$((FAILS + 1)); TOTAL=$((TOTAL + 1))
    printf "  FAIL tester: D.5.5 missing 'as a text message before any further tool call' framing\n"
  fi
fi

# Coordinate-with field appears in Step D.5's template (between D.5 and D.5.5).
# This is the conditional fifth field appended when the overlap scan flags an
# entry; the script preserves it verbatim inside the append: body.
if [[ -n "${TESTER_D5_LINE}" ]] && [[ -n "${TESTER_D55_LINE}" ]]; then
  if text_match "$(sed -n "${TESTER_D5_LINE},${TESTER_D55_LINE}p" "${TESTER}")" -F 'Coordinate with:'; then
    pass "tester: D.5 template documents conditional 'Coordinate with:' field"
  else
    FAILS=$((FAILS + 1)); TOTAL=$((TOTAL + 1))
    printf "  FAIL tester: D.5 template missing 'Coordinate with:' field\n"
  fi
fi

# Why-deferred boilerplate guard lives in D.5 (between D.5 and D.5.5).
if [[ -n "${TESTER_D5_LINE}" ]] && [[ -n "${TESTER_D55_LINE}" ]]; then
  if text_match "$(sed -n "${TESTER_D5_LINE},${TESTER_D55_LINE}p" "${TESTER}")" -E 'Why-deferred specificity|boilerplate'; then
    pass "tester: D.5 why-deferred gate rejects boilerplate reasons"
  else
    FAILS=$((FAILS + 1)); TOTAL=$((TOTAL + 1))
    printf '  FAIL tester: D.5 why-deferred gate missing boilerplate guard\n'
  fi
fi

# Defects channel. A design run that finds something failing today reports
# it as a defect in D.7 instead of filing it as a rollout entry with a
# "Why deferred" line (a zat-hermes run filed a check that skipped two of its
# three commands as a backlog entry, deferred because the run could only
# write TESTING.md and BACKLOG.md).
TESTER_D2=$(awk '/^### Step D\.2:/{p=1} /^### Step D\.3:/{p=0} p' "${TESTER}")
TESTER_D3=$(awk '/^### Step D\.3:/{p=1} /^### Step D\.4:/{p=0} p' "${TESTER}")
TESTER_D5=$(awk '/^### Step D\.5:/{p=1} /^### Step D\.5\.5:/{p=0} p' "${TESTER}")
TESTER_D7=$(awk '/^### Step D\.7:/{p=1; print; next} p && /^###? /{p=0} p' "${TESTER}")
text_has "${TESTER_D2}" 'What fails today' \
  "tester: D.2 looks for what fails today"
text_has "${TESTER_D2}" 'one run of the' \
  "tester: D.2 bounds what it runs to confirm a defect"
text_has "${TESTER_D5}" 'Defects are not rollout entries' \
  "tester: D.5 keeps defects out of the rollout"
text_has "${TESTER_D5}" 'fails today or will on a known date' \
  "tester: D.5 counts a failure on a known date as a defect"
text_has "${TESTER_D5}" 'never in BACKLOG.md' \
  "tester: D.5 sends defects to the report, never BACKLOG.md"
text_has "${TESTER_D7}" 'Defects found' \
  "tester: D.7 report has a Defects found section"
text_has "${TESTER_D7}" 'Defects found: none\.' \
  "tester: D.7 states when there are no defects"
text_has "${TESTER_D7}" "where this project's CLAUDE.md sends review findings" \
  "tester: D.7 hands defect routing to the caller and the project's rules"

# From zat-hermes's first scored /tester design run (2026-12-16): its best find
# was a suite that would fail on a known date, and its rewrite loosened one rule
# and dropped another that still held, which only a read of both files showed.
# Newlines are folded so a re-wrap does not break the checks.
TESTER_D2_FLAT=$(tr -s ' \n' ' ' < <(printf '%s\n' "${TESTER_D2}"))
TESTER_D4_FLAT=$(awk '/^### Step D\.4:/{p=1} /^### Step D\.5:/{p=0} p' "${TESTER}" | tr -s ' \n' ' ')
text_has "${TESTER_D2_FLAT}" 'Only when the tests or fixtures hold a fixed date or an expiry' \
  "tester: D.2 runs tests at a later date only when they hold a date"
text_has "${TESTER_D2_FLAT}" "never the machine's clock" \
  "tester: D.2 never moves the machine's clock"
text_has "${TESTER_D2_FLAT}" 'cannot tie to the date as not judged' \
  "tester: D.2 does not report the clock method's own failures as defects"
text_has "${TESTER_D2_FLAT}" 'The limit in "What fails today" applies here too: judge a test that would cross it from the code and config, and say which' \
  "tester: D.2 later-date runs keep the live-service limit"
text_has "${TESTER_D4_FLAT}" 'list each one the draft drops or loosens' \
  "tester: D.4 accounts for every prior rule on a revision"
text_has "${TESTER_D4_FLAT}" 'from a cache counts as loosening' \
  "tester: D.4 counts a cached or rarer check as loosened"
text_has "${TESTER_D7}" 'Rules dropped or loosened: none\.' \
  "tester: D.7 reports dropped and loosened rules, or none"

text_has "${TESTER_D7}" 'name any test Step D\.2 left as not judged' \
  "tester: D.7 names the tests the clock method could not judge"

# Evidence tied to a commit versus to a time. A deterministic pass goes stale
# when the code changes; a live-system check goes stale with time.
text_has "${TESTER_D3}" 'What is each recorded result evidence about' \
  "tester: D.3 asks what each recorded result is evidence about"

# D.1 overlap scan must extend to all BACKLOG entries (not just tester-design).
# The "two passes" framing in D.1 is what flags non-tester topical overlap to
# feed D.5.5's per-entry overlap line and D.5's Coordinate-with field.
has "${TESTER}" 'scan in two passes' \
  "tester: D.1 overlap scan extends to all BACKLOG entries (two passes)"

# Greenfield seed size is qualitative, not a line count. A numeric cap pushes
# the LLM to pad to the number or trim something material to stay under.
hasnt "${TESTER}" '[~≤] ?[0-9]+ lines' \
  "tester: D.4 greenfield seed carries no numeric line cap"
has "${TESTER}" 'contract is a minimum' \
  "tester: D.4 greenfield contract is a minimum seed"

# D.4 / D.5.5 / D.6 ordering: D.4 is draft-in-memory, D.5.5 fires before any
# file mutation, D.6 step 1 owns the TESTING.md write. Without this ordering,
# TESTING.md is mutated before D.5.5 fires and the LLM correctly reads D.5.5
# as redundant with D.7's post-mortem report — collapsing it (the failure mode
# observed on PanelForge runs after the D.5.5 hardening shipped).

# D.4 must declare draft-in-memory semantics. The literal phrases below are
# the structural anchors; if D.4 silently regains write semantics, one of
# these checks should fail.
TESTER_D4_LINE=$(grep -n '^### Step D\.4: ' "${TESTER}" | head -1 | cut -d: -f1)
if [[ -n "${TESTER_D4_LINE}" ]] && [[ -n "${TESTER_D5_LINE}" ]]; then
  D4_BLOCK=$(sed -n "${TESTER_D4_LINE},${TESTER_D5_LINE}p" "${TESTER}")
  if text_match "${D4_BLOCK}" -E 'in memory|no file write|draft the contract|Draft the contract'; then
    pass "tester: D.4 has draft-in-memory semantics (no immediate file write)"
  else
    FAILS=$((FAILS + 1)); TOTAL=$((TOTAL + 1))
    printf '  FAIL tester: D.4 missing draft-in-memory marker (expected one of: "in memory" / "no file write" / "draft the contract")\n'
  fi
else
  FAILS=$((FAILS + 1)); TOTAL=$((TOTAL + 1))
  printf '  FAIL tester: could not locate D.4 / D.5 anchors for draft-semantics check\n'
fi

# D.4 must NOT carry the imperative-write phrase that previously placed the
# write at D.4 instead of D.6. "at the bottom of TESTING.md" appearing in D.4
# was the exact phrase that made D.5.5 dormant in the prior turn.
if [[ -n "${TESTER_D4_LINE}" ]] && [[ -n "${TESTER_D5_LINE}" ]]; then
  if text_match "${D4_BLOCK}" -E 'at the bottom of TESTING\.md'; then
    FAILS=$((FAILS + 1)); TOTAL=$((TOTAL + 1))
    printf '  FAIL tester: D.4 contains imperative-write phrase "at the bottom of TESTING.md" (must move to D.6 step 1)\n'
  else
    pass "tester: D.4 does not carry the imperative TESTING.md write phrase"
  fi
fi

# D.6 step 1 must own the revision-behavior text (H1 replace) that previously
# lived in D.4. This is the actual write step; the rules belong here so the
# write site has full instructions.
TESTER_D7_LINE=$(grep -n '^### Step D\.7: ' "${TESTER}" | head -1 | cut -d: -f1)
if [[ -n "${TESTER_D6_LINE}" ]] && [[ -n "${TESTER_D7_LINE}" ]]; then
  D6_BLOCK=$(sed -n "${TESTER_D6_LINE},${TESTER_D7_LINE}p" "${TESTER}")
  if text_match "${D6_BLOCK}" -E 'replace everything from that H1'; then
    pass "tester: D.6 step 1 owns the H1-replace revision-behavior text"
  else
    FAILS=$((FAILS + 1)); TOTAL=$((TOTAL + 1))
    printf '  FAIL tester: D.6 step 1 missing H1-replace revision-behavior text (must move from D.4 to D.6 step 1)\n'
  fi
  text_has "$(tr -s ' \n' ' ' <<< "${D6_BLOCK}")" 'Before the first write, run `git status --porcelain -- TESTING.md BACKLOG.md` and note which files it lists' \
    "tester: D.6 notes uncommitted files first, so a revert does not discard them"
else
  FAILS=$((FAILS + 1)); TOTAL=$((TOTAL + 1))
  printf '  FAIL tester: could not locate D.6 / D.7 anchors for revision-behavior check\n'
fi

# --- Cross-platform portability guards ---
# On Linux (bash 4.4+, GNU stat, GNU timeout) all three guards below are
# no-ops, so reverting one fails nothing on the primary development platform.
# Pin them here so a revert is caught on Linux rather than on macOS.

echo ""
echo "==> Cross-platform portability guards"

has "${REPO_DIR}/bin/spec-backlog-apply.sh" '\[@\]\+"\$\{' \
  "portability: spec-backlog-apply.sh guards empty array expansions (bash 3.2 + set -u)"
has "${REPO_DIR}/tests/test-codereview-marker.sh" 'stat -c .* [|][|] stat -f' \
  "portability: test-codereview-marker.sh falls back to BSD 'stat -f' for file mode"
has "${REPO_DIR}/bin/review-external.sh" 'TIMEOUT_CMD=\(gtimeout' \
  "portability: review-external.sh falls back to gtimeout when GNU timeout is absent"

# --- Security guards ---
# Enforcement that must live in the scripts rather than in skill prose, because
# prose is LLM-executed and is not a boundary.

echo ""
echo "==> Security guards"

has "${REPO_DIR}/bin/review-external.sh" '\$\{RANGE\}" == -\*' \
  "security: review-external.sh rejects a --range beginning with '-' (git option injection)"
has "${REPO_DIR}/zat.env-install.sh" 'chmod 700 "\$\{REVIEWER_ENV_DIR\}"' \
  "security: install chmods the reviewer config dir to 700"
has "${REPO_DIR}/zat.env-install.sh" 'chmod 600 "\$\{REVIEWER_ENV\}"' \
  "security: install chmods the reviewer credential file to 600"
has "${REPO_DIR}/zat.env-install.sh" '\(\.permissions\.deny // \[\]\)' \
  "security: install preserves hand-added deny entries instead of replacing them"
has "${REPO_DIR}/zat.env-install.sh" '\$old \| \{ask, disableBypassPermissionsMode, disableAutoMode, blockReadsOutsideWorkingDirectories, blockWritesOutsideWorkingDirectories\}' \
  "security: install preserves permissions.ask, disableBypassPermissionsMode, disableAutoMode, blockReadsOutsideWorkingDirectories, and blockWritesOutsideWorkingDirectories"
for prov in OPENAI GOOGLE LOCAL; do
  has "${REPO_DIR}/bin/review-external.sh" "> \"\\\$\{${prov}_OUT\}\" 2> \"\\\$\{${prov}_ERR\}\" &" \
    "security: review-external.sh captures ${prov} stdout and stderr separately"
done
has "${REPO_DIR}/bin/review-external.sh" 'finding_re="\^\\\[\(BLOCK\|WARN\|NOTE\)\\\] \\\(\$\{tag\}\\\)"' \
  "security: review-external.sh demux requires the provider's own tag"
has "${REPO_DIR}/bin/review-external.sh" '=~ \$\{finding_re\}' \
  "security: review-external.sh demux matches each line against its provider's tag"
has "${REPO_DIR}/bin/review-external.sh" '^demux local "\$\{LOCAL_OUT\}" "\$\{LOCAL_ERR\}"' \
  "security: review-external.sh demuxes each provider with its own tag and files"

# --- Skill frontmatter ---
# Required fields for each skill.

echo ""
echo "==> Skill frontmatter"

for skill_dir in "${SKILLS}"/*/; do
  name="$(basename "${skill_dir}")"
  file="${skill_dir}SKILL.md"
  [[ -f "${file}" ]] || continue
  has "${file}" "^name:" "${name}: has name"
  has "${file}" "^description:" "${name}: has description"
  has "${file}" "^context:" "${name}: has context"
done

# --- Shellcheck ---

echo ""
echo "==> Shellcheck"

if command -v shellcheck >/dev/null 2>&1; then
  for script in "${REPO_DIR}/hooks"/*.sh "${REPO_DIR}/bin"/* \
                "${REPO_DIR}/hw-bootstrap.sh" "${REPO_DIR}/zat.env-install.sh" \
                "${REPO_DIR}/tests"/*.sh; do
    [[ -f "${script}" ]] || continue
    name="$(basename "${script}")"
    if shellcheck -S warning "${script}" >/dev/null 2>&1; then
      pass "shellcheck: ${name}"
    else
      fail "shellcheck: ${name}"
      shellcheck -S warning "${script}" 2>&1 | sed 's/^/         /' | head -20 || true
    fi
  done
else
  echo "  skip (shellcheck not installed)"
fi

# --- Text matching in the suites and scripts ---
# A pipe into `grep -q` fails at random under pipefail (see text_match). With
# 32 runs at a time, 138 of 160 lint runs failed on an unchanged tree. The big
# text is larger than a 64 KB pipe buffer, so a writer whose reader stops at
# the first line is always cut off, on every platform. The scripts are held to
# the same rule: there a negated pipe reads a match as none.

echo ""
echo "==> Text matching in the suites and scripts"

BIG_TEXT=$(printf 'line %s\n' {1..20000})
if text_match "${BIG_TEXT}" -x 'line 1'; then
  pass "text_match: finds an early match in text larger than a pipe buffer"
else
  fail "text_match: finds an early match in text larger than a pipe buffer"
fi
if text_match "${BIG_TEXT}" -x 'line 20000' && ! text_match "${BIG_TEXT}" -x 'line 20001'; then
  pass "text_match: reads to the last line, and reports no match as no match"
else
  fail "text_match: reads to the last line, and reports no match as no match"
fi
# A subshell, so the failure it records does not count here.
if [[ "$(text_match 'x' -E 'a(b' 2>/dev/null || true)" == *"grep error"* ]]; then
  pass "text_match: an invalid pattern is a failure, not a no-match"
else
  fail "text_match: an invalid pattern is a failure, not a no-match"
fi

# The pipe may be |&, grep may be egrep or fgrep or follow VAR=value, and -q may
# follow other arguments; `cmd || grep -q` is not a pipe. P keeps the examples
# below from matching in this file.
PIPED_GREP_Q='(^|[^|])\|&?[[:space:]]*([A-Za-z_]+=[^[:space:]]*[[:space:]]+)*[ef]?grep[[:space:]]+([^|;&)]*[[:space:]])?(-[A-Za-z]*q|--quiet|--silent)'
P='|'
missed=""
for line in "x ${P} grep -q y" "x ${P}& grep -qF y" "x ${P} grep -m1 -q y" "x ${P} grep -e y -q" \
            "x ${P} egrep -q y" "x ${P} LC_ALL=C grep -q y" "  ${P} grep --quiet y"; do
  text_match "${line}" -E -- "${PIPED_GREP_Q}" || missed="${missed} [${line}]"
done
for line in "x ${P}${P} grep -q y file" "[[ \$(x ${P} grep -c y) -eq 1 ]]" "x ${P} grep y >/dev/null"; do
  if text_match "${line}" -E -- "${PIPED_GREP_Q}"; then missed="${missed} [wrongly: ${line}]"; fi
done
if [[ -z "${missed}" ]]; then
  pass "the pattern for a pipe into grep -q knows its spellings"
else
  fail "the pattern for a pipe into grep -q knows its spellings:${missed}"
fi

for script in "${REPO_DIR}/hooks"/*.sh "${REPO_DIR}/bin"/* \
              "${REPO_DIR}/hw-bootstrap.sh" "${REPO_DIR}/zat.env-install.sh"; do
  [[ -f "${script}" ]] || continue
  hasnt "${script}" "${PIPED_GREP_Q}" \
    "$(basename "${script}"): no pipe into grep -q (read it with < <(...))"
done

# The other suites' copies of text_match are one line, the same in each.
read -r TEXT_MATCH_COPY <<'EOF'
text_match() { local text="$1"; shift; grep -q "$@" < <(printf '%s\n' "${text}"); }
EOF
for suite in "${REPO_DIR}/tests"/*.sh; do
  name="$(basename "${suite}")"
  hasnt "${suite}" "${PIPED_GREP_Q}" "${name}: no pipe into grep -q (use text_match)"
  if [[ "${name}" != lint-skills.sh ]] && grep -q 'text_match' "${suite}"; then
    if grep -qxF -- "${TEXT_MATCH_COPY}" "${suite}"; then
      pass "${name}: its text_match is the standard copy"
    else
      fail "${name}: its text_match is the standard copy"
    fi
  fi
done

# --- Test repositories stay apart from the real one ---
# GIT_DIR wins over `git -C`, so a suite that inherits it (git before 2.35 sets
# it for `git rebase -x`, and git sets it for hooks) runs its setup commits and
# pushes in the real repository. A failed `mktemp -d` does the same, because
# `git -C ""` stays in the caller's directory. Either could push main without a
# review, or move origin/main so the gate reads nothing to review.

echo ""
echo "==> Test repositories stay apart from the real one"

REPO_SUITES=0
for suite in "${REPO_DIR}/tests"/*.sh; do
  name="$(basename "${suite}")"
  first_repo=$(grep -m1 -nE '^[[:space:]]*git (-C [^ ]+ )?(init|clone) ' "${suite}" | cut -d: -f1) || true
  [[ -n "${first_repo}" ]] || continue
  REPO_SUITES=$((REPO_SUITES + 1))
  cleared=$(grep -m1 -nxF 'unset $(git rev-parse --local-env-vars)' "${suite}" | cut -d: -f1) || true
  if [[ -n "${cleared}" ]] && (( cleared < first_repo )); then
    pass "${name}: clears git's own variables before it creates a repo"
  else
    fail "${name}: clears git's own variables before it creates a repo"
  fi
  hasnt "${suite}" '\$\(mktemp -d\)"?[[:space:]]*$' \
    "${name}: stops when mktemp -d fails"
done
if (( REPO_SUITES > 0 )); then
  pass "found the suites that create repos (${REPO_SUITES})"
else
  fail "found the suites that create repos (none matched; the two checks above did not run)"
fi

# --- No test reaches a real provider ---
# review-external.sh puts the unpushed commit subjects of the repo it runs in
# into each request, and run-all.sh runs its suite after most edits here. The
# invalid-key tests used to send those subjects to OpenAI and Google whether or
# not either was configured.

echo ""
echo "==> No test reaches a real provider"

EXT_SUITE="${REPO_DIR}/tests/test-review-external.sh"
fake_line=$(grep -m1 -nxF 'export PATH="${NO_NET_BIN}:${PATH}"' "${EXT_SUITE}" | cut -d: -f1) || true
first_run=$(grep -m1 -nF 'bash "${SCRIPT}"' "${EXT_SUITE}" | cut -d: -f1) || true
if [[ -n "${fake_line}" && -n "${first_run}" ]] && (( fake_line < first_run )); then
  pass "test-review-external.sh: a fake curl is first on PATH before the script first runs"
else
  fail "test-review-external.sh: a fake curl is first on PATH before the script first runs"
fi
guard_line=$(grep -m1 -nE '^\[\[ "\$\(command -v curl\)" -ef "\$\{NO_NET_BIN\}/curl" \]\] \|\| \{ .*exit 1; \}$' "${EXT_SUITE}" | cut -d: -f1) || true
if [[ -n "${fake_line}" && -n "${guard_line}" && -n "${first_run}" ]] \
  && (( fake_line < guard_line && guard_line < first_run )); then
  pass "test-review-external.sh: stops before the script first runs when the fake curl cannot run"
else
  fail "test-review-external.sh: stops before the script first runs when the fake curl cannot run"
fi

# --- Skill frontmatter parses ---
# Claude Code drops a SKILL.md's whole frontmatter when its YAML does not parse
# (debug log: "failed to parse and was ignored"); the skill then runs inline with
# no context, effort, allowed-tools, or description. An unquoted argument-hint
# such as [external [<ref> | <from>..<to>]] is a YAML flow sequence, and the
# nested bracket made it invalid: /codereview ran inline at the session's effort
# from 2026-05-02, and /spec from 2026-04-10, with nothing reporting it.

echo ""
echo "==> Skill frontmatter parses"

frontmatter() { awk 'NR == 1 && $0 == "---" { infm = 1; next } infm && $0 == "---" { exit } infm' "$1"; }

for skill_md in "${SKILLS}"/*/SKILL.md; do
  name=$(basename "$(dirname "${skill_md}")")
  fm=$(frontmatter "${skill_md}")
  if [[ -z "${fm}" ]]; then
    fail "${name}: SKILL.md has no frontmatter block"
    continue
  fi
  if text_match "${fm}" -E '^[A-Za-z_-]+:[[:space:]]*[[{]'; then
    fail "${name}: a frontmatter value starts with [ or { unquoted (YAML flow syntax; quote it)"
  else
    pass "${name}: no unquoted [ or { frontmatter values"
  fi
done
if python3 -c 'import yaml' 2>/dev/null; then
  for skill_md in "${SKILLS}"/*/SKILL.md; do
    name=$(basename "$(dirname "${skill_md}")")
    if frontmatter "${skill_md}" | python3 -c '
import sys, yaml
d = yaml.safe_load(sys.stdin)
assert isinstance(d, dict) and d.get("name") and d.get("description")
' 2>/dev/null; then
      pass "${name}: frontmatter parses as YAML with name and description"
    else
      fail "${name}: frontmatter does not parse as YAML (Claude Code would ignore all of it)"
    fi
  done
else
  echo "  skip (PyYAML not installed; the unquoted-value check above still runs)"
fi

# The fork decisions those parse failures hid. /codereview must fork: the
# review needs its own context, its effort level, and its tool allowlist.
# /spec runs inline and stays model-invocable, as it has in practice since
# 2026-04-10: interview mode needs the conversation, and the plan-mode hook
# tells the model to run `/spec plan`.
if text_match "$(frontmatter "${SKILLS}/codereview/SKILL.md")" -x 'context: fork'; then
  pass "codereview: frontmatter declares context: fork"
else
  fail "codereview: frontmatter must declare context: fork"
fi
if text_match "$(frontmatter "${SKILLS}/spec/SKILL.md")" -x 'context: inline' \
   && ! text_match "$(frontmatter "${SKILLS}/spec/SKILL.md")" -x 'disable-model-invocation: true'; then
  pass "spec: context: inline and model-invocable"
else
  fail "spec: must declare context: inline and must not set disable-model-invocation"
fi
# A forked /codereview reports an interim result first when it ends its turn
# to wait for /security or /codefix; the caller must wait for the final one.
has "${REPO_DIR}/claude/global-claude.md" "Its first notification can be interim" \
  "global-claude: the pre-push gate says to wait for /codereview's final result"
has "${HOOK}" "wait for its final" \
  "hook: block message says to wait for /codereview's final result"
has "${SKILLS}/codereview/SKILL.md" "ending your turn is how you" \
  "codereview: ending the turn while children run is how the fork waits"

# --- Session-start upstream check ---
# The one hook that changes repo state, on every session start in every repo.
# Claude's first reply waits for SessionStart hooks, so each guard below keeps
# it bounded and quiet. A fetch obeys the repo's own config, which can name
# commands to run (an ssh command, an upload-pack, a credential helper), and
# a folder unpacked from someone else's archive brings its own; core.hooksPath
# stops only git hooks. So the hook skips a repo whose local or worktree config
# sets such a key and refuses the ext:: and fd:: transports. Behavior is
# covered by tests/test-session-start-upstream.sh.

echo ""
echo "==> Session-start upstream check"

UP_HOOK="${REPO_DIR}/hooks/session-start-upstream.sh"
INSTALL="${REPO_DIR}/zat.env-install.sh"
has "${INSTALL}" 'UPSTREAM_HOOK_COMMAND="bash \\"\$\{REPO_DIR\}/hooks/session-start-upstream\.sh\\""' \
  "install: registers the session-start upstream hook"
has "${INSTALL}" '"matcher": "startup\|resume"' \
  "install: upstream hook fires on startup and resume only (clear, fork, compact would add a fetch mid-session)"
has "${INSTALL}" '^for event in PreToolUse PostToolUse SessionStart; do$' \
  "install: stale-hook pruning covers SessionStart"
has "${UP_HOOK}" 'zat\.fetchOnStart' \
  "upstream hook: per-repo opt-out"
has "${README}" 'git config zat\.fetchOnStart false' \
  "README: documents the per-repo opt-out"
has "${UP_HOOK}" '^git -c core\.hooksPath=/dev/null' \
  "upstream hook: the fetch runs none of the repo's git hooks"
has "${UP_HOOK}" '--no-write-fetch-head' \
  "upstream hook: the fetch leaves FETCH_HEAD to the user's own pulls"
has "${UP_HOOK}" '--no-auto-maintenance' \
  "upstream hook: the fetch runs no maintenance"
has "${UP_HOOK}" '^export GIT_TERMINAL_PROMPT=0 GCM_INTERACTIVE=never GIT_ASKPASS=true$' \
  "upstream hook: no credential prompt or window"
has "${UP_HOOK}" 'GIT_SSH_COMMAND="\$\{ssh_cmd\} -o BatchMode=yes' \
  "upstream hook: BatchMode added to the user's ssh command, not substituted for it"
has "${UP_HOOK}" 'kill "\$\{pid\}"' \
  "upstream hook: kills a fetch that runs past the bound"
has "${UP_HOOK}" 'deadline=\$\(\(SECONDS \+ FETCH_LIMIT_S\)\)' \
  "upstream hook: the bound is wall time, not a count of sleeps"
# Fixed string: each key here names a command a fetch can run.
if grep -qxF "RISKY_KEYS='^(core\.sshcommand|core\.gitproxy|core\.alternaterefscommand|remote\..*\.(uploadpack|vcs|proxy)|credential\..*helper|alias\..*|http\..*)\$'" "${UP_HOOK}"; then
  pass "upstream hook: RISKY_KEYS covers sshCommand, gitProxy, alternateRefsCommand, uploadpack, vcs, remote proxy, credential helpers, aliases, http settings"
else
  fail "upstream hook: RISKY_KEYS covers sshCommand, gitProxy, alternateRefsCommand, uploadpack, vcs, remote proxy, credential helpers, aliases, http settings"
fi
has "${UP_HOOK}" 'git config --show-scope --includes --get-regexp "\$\{RISKY_KEYS\}"' \
  "upstream hook: reads every scope, includes followed, to find the repo's own keys"
# has_line <file> <label>: pass if the line on stdin is a whole line of <file>,
# compared as a fixed string (the skips below are hard to write as a regex).
has_line() {
  local want
  want="$(cat)"
  if grep -qxF -- "${want}" "$1"; then pass "$2"; else fail "$2"; fi
}
has_line "${UP_HOOK}" "upstream hook: skips a repo whose local or worktree config sets a risky key, matched in bash" <<'EOF'
  0) case $'\n'"${risky}" in *$'\n'local$'\t'*|*$'\n'worktree$'\t'*) exit 0 ;; esac ;;
EOF
hasnt "${UP_HOOK}" '\|&?[[:space:]]*(command[[:space:]]+)?[[:alpha:]]*grep([^[:alnum:]_]|$)|\|&?[[:space:]]*rg([^[:alnum:]_]|$)' \
  "upstream hook: no pipe to any grep (under pipefail a grep that stops at its first match kills the writer, and the skip reads no match)"
has_line "${REPO_DIR}/tests/test-session-start-upstream.sh" "upstream hook suite: clears every variable that points git at another global config, so its --global writes stay in the scratch HOME" <<'EOF'
unset XDG_CONFIG_HOME GIT_CONFIG_GLOBAL GIT_CONFIG GIT_CONFIG_PARAMETERS GIT_CONFIG_COUNT
EOF
has "${UP_HOOK}" '^  \*\) exit 0 ;;$' \
  "upstream hook: a failed config read skips the repo rather than fetch unchecked"
has "${UP_HOOK}" '^export GIT_ALLOW_PROTOCOL=file:git:http:https:ssh$' \
  "upstream hook: refuses ext::, fd::, and remote helpers, whatever protocol.allow the repo sets"
has "${UP_HOOK}" 'git config --show-scope --includes --get-regexp .\^\(remote\\\.-\.\*\|extensions\\\.partialclone\)\$.' \
  "upstream hook: reads every scope for remote names and extensions.partialClone (a partial clone's lazy fetch passes the promisor name with no --end-of-options)"
has_line "${UP_HOOK}" "upstream hook: the promisor skip matches the scan's output in bash" <<'EOF'
  0) case $'\n'"${promisor}" in
EOF
has_line "${UP_HOOK}" "upstream hook: skips a repo whose own config names a remote starting with -" <<'EOF'
       *$'\n'local$'\t'remote.-*|*$'\n'worktree$'\t'remote.-*) exit 0 ;;
EOF
has_line "${UP_HOOK}" "upstream hook: skips a repo whose own config sets extensions.partialClone starting with -" <<'EOF'
       *$'\n'local$'\t'extensions.partialclone\ -*|*$'\n'worktree$'\t'extensions.partialclone\ -*) exit 0 ;;
EOF
has "${UP_HOOK}" '^export GIT_NO_LAZY_FETCH=1$' \
  "upstream hook: no lazy fetch for the fetch and rev-list (second guard on the promisor-name skip, git 2.45+)"
has "${UP_HOOK}" 'git -c core\.hooksPath=/dev/null rev-list --missing=allow-promisor ' \
  "upstream hook: rev-list runs none of the repo's git hooks and fetches no missing commit (a partial clone's lazy fetch runs maintenance)"
has "${UP_HOOK}" '-c core\.alternateRefsCommand= ' \
  "upstream hook: the fetch runs no alternate-refs command"
has "${UP_HOOK}" '^  -c core\.fsmonitor= -c gc\.auto=0 -c maintenance\.auto=false \\$' \
  "upstream hook: a partial clone's lazy fetch (a child git --no-auto-maintenance misses) runs no maintenance or fsmonitor command"
has "${UP_HOOK}" '--no-auto-maintenance --end-of-options "\$\{remote\}" "\$\{merge\}"' \
  "upstream hook: the repo's remote and merge values follow --end-of-options (a value like --upload-pack=<cmd> is not an option)"
has "${UP_HOOK}" '\*\[Pp\]\[Ll\]\[Ii\]\[Nn\]\[Kk\]\*\) export GIT_SSH_COMMAND="\$\{ssh_cmd\} -batch"' \
  "upstream hook: plink gets -batch (it rejects ssh's -o options)"
has "${UP_HOOK}" 'systemMessage: \$msg' \
  "upstream hook: the warning reaches the user (plain stdout reaches Claude only)"
has "${UP_HOOK}" 'Do not pull, merge, or rebase unless the user asks' \
  "upstream hook: Claude is told the state, not asked to pull"
hasnt "${UP_HOOK}" 'get-url|ls-remote' \
  "upstream hook: prints no remote URL"
hasnt "${UP_HOOK}" '<<<' \
  "upstream hook: no here-strings (see the Windows section)"
has "${REPO_DIR}/tests/run-all.sh" 'test-session-start-upstream\.sh' \
  "run-all: runs the upstream hook suite"
# The script's own bound must sit well inside the registration's timeout, which
# is only a backstop, and README must state the bound users wait for.
FETCH_LIMIT=$(sed -nE 's/^FETCH_LIMIT_S=([0-9]+)$/\1/p' "${UP_HOOK}")
UP_TIMEOUT=$(awk '/^UPSTREAM_HOOK_COMMAND=/{p=1} p && /"timeout":/{gsub(/[^0-9]/,""); print; exit}' "${INSTALL}")
if [[ -n "${FETCH_LIMIT}" && -n "${UP_TIMEOUT}" ]] && (( UP_TIMEOUT >= FETCH_LIMIT + 5 )); then
  pass "install: upstream hook timeout (${UP_TIMEOUT}s) is a backstop past the script's bound (${FETCH_LIMIT}s)"
else
  fail "install: upstream hook timeout (${UP_TIMEOUT:-?}s) must be at least the script's bound (${FETCH_LIMIT:-?}s) plus 5"
fi
has "${README}" "for at most ${FETCH_LIMIT:-X} seconds" \
  "README: states the hook's fetch bound"

# --- Pinned Anthropic skills ---
# With claude.ai sync off, Anthropic's document skills and skill-creator come
# from claude/marketplace at one reviewed commit. A github source at the repo
# root loaded all 19 of its skills into each plugin, so the git-subdir form and
# the skill list are what keep the set to five. See CLAUDE.md.

echo ""
echo "==> Pinned Anthropic skills"

MKT="${REPO_DIR}/claude/marketplace/.claude-plugin/marketplace.json"
if jq -e . "${MKT}" >/dev/null 2>&1; then
  pass "marketplace: catalog parses"
else
  fail "marketplace: catalog parses"
fi
mkt_check() {
  # mkt_check <jq boolean expression> <label>
  if jq -e "$1" "${MKT}" >/dev/null 2>&1; then pass "$2"; else fail "$2"; fi
}
mkt_check '[.plugins[].source.sha] | (length == 2) and (unique | length == 1) and (.[0] | test("^[0-9a-f]{40}$"))' \
  "marketplace: both plugins pinned to one full commit SHA"
mkt_check 'all(.plugins[]; .source.source == "git-subdir" and .source.url == "https://github.com/anthropics/skills.git")' \
  "marketplace: every plugin is a git-subdir of anthropics/skills (a github source loads all 19 skills)"
mkt_check '.plugins[] | select(.name == "document-skills") | .source.path == "skills" and .skills == ["./docx", "./pdf", "./pptx", "./xlsx"]' \
  "marketplace: document-skills loads docx, pdf, pptx, xlsx only"
mkt_check '.plugins[] | select(.name == "skill-creator") | .source.path == "skills/skill-creator" and (has("skills") | not)' \
  "marketplace: skill-creator is rooted at its own directory"
MKT_NAME=$(jq -r '.name' "${MKT}" 2>/dev/null)
MKT_PLUGINS=$(jq -r '[.plugins[].name] | join(" ")' "${MKT}" 2>/dev/null)
has "${INSTALL}" "^MARKETPLACE_NAME=\"${MKT_NAME:-MISSING}\"$" \
  "install: marketplace name matches the catalog (${MKT_NAME:-?})"
has "${INSTALL}" "^ZAT_PLUGINS=\\(${MKT_PLUGINS:-MISSING}\\)$" \
  "install: plugin list matches the catalog (${MKT_PLUGINS:-?})"
has "${INSTALL}" 'claude plugin marketplace add "\$\(winpath "\$\{REPO_DIR\}/claude/marketplace"\)"' \
  "install: registers the marketplace from the repo path (Windows form via winpath)"
has "${INSTALL}" 'claude plugin marketplace update "\$\{MARKETPLACE_NAME\}"' \
  "install: rereads the catalog, so a moved pin is seen"
has "${INSTALL}" 'claude plugin update "\$\{plugin\}@\$\{MARKETPLACE_NAME\}"' \
  "install: moves installed plugins to the current pin"
has "${INSTALL}" 'WARNING: could not install \$\{plugin\}@' \
  "install: a failed plugin install warns and the install goes on"
has "${README}" '`document-skills@zat-env`' \
  "README: documents the pinned Anthropic skills"

# --- Windows (Git Bash) ---
# Each of these failed silently on Windows rather than loudly: an open gate,
# copies instead of links, a duplicate include, external reviewers skipped as
# "network error". See the Windows contract point in CLAUDE.md.

echo ""
echo "==> hw-bootstrap: docker group is opt-in"

# The group is root-equivalent. An unconditional usermod would undo a deliberate
# removal the next time the script runs, with no message.
BOOTSTRAP="${REPO_DIR}/hw-bootstrap.sh"
has "${BOOTSTRAP}" 'ZAT_DOCKER_GROUP:-0' \
  "hw-bootstrap: docker group membership is behind ZAT_DOCKER_GROUP"
hasnt "${BOOTSTRAP}" '^sudo usermod -aG docker' \
  "hw-bootstrap: no unconditional usermod into the docker group"
hasnt "${BOOTSTRAP}" '^[[:space:]]*docker run' \
  "hw-bootstrap: GPU smoke test does not assume group membership"
hasnt "${BOOTSTRAP}" 'Docker GPU runs: docker run' \
  "hw-bootstrap: GPU notes do not assume group membership"
hasnt "${REPO_DIR}/docs/hardware-setup.md" '^docker run' \
  "hardware-setup: commands do not assume group membership"

echo ""
echo "==> Windows (Git Bash)"

has "${REPO_DIR}/.gitattributes" '^\* text=auto eol=lf$' \
  "gitattributes: every text file is checked out with LF"
has "${HOOK}" 'INVOKED_CMD="\$\{INVOKED_CMD//\$.\\r./\}"' \
  "hook: strips CR from the command before tokenizing (native Windows jq writes CRLF)"
has "${HOOK}" 'if ! INVOKED_CMD=\$\(printf' \
  "hook: refuses the push when jq cannot read the command"
has "${REPO_DIR}/zat.env-install.sh" '"matcher": "Bash\|Monitor"' \
  "install: gates git push from the Bash and Monitor tools in one entry"
has "${REPO_DIR}/zat.env-install.sh" '"matcher": "PowerShell"' \
  "install: gates git push from the PowerShell tool too"
hasnt "${REPO_DIR}/zat.env-install.sh" '"if":' \
  "install: no if filter on the gate, so coverage does not depend on how Claude Code matches a command"
hasnt "${HOOK}" '<<<' \
  "hook: no here-strings (one hung on Git Bash at 65,536 bytes until the hook timed out, which allows the push)"
has "${HOOK}" 'HOOK_INPUT\}" != \*push\*' \
  "hook: a broken jq refuses only a payload that mentions a push"
has "${REPO_DIR}/zat.env-install.sh" '\.env\.CLAUDE_CODE_USE_POWERSHELL_TOOL = "0"' \
  "install: Windows runs Bash as the only shell tool"
has "${REPO_DIR}/zat.env-install.sh" 'export MSYS=winsymlinks:nativestrict' \
  "install: Windows makes native symlinks, not silent copies"
has "${REPO_DIR}/zat.env-install.sh" 'ALIASES_INCLUDE="\$\(winpath ' \
  "install: include.path guard compares the form git stores"
has "${REPO_DIR}/zat.env-install.sh" 'done < <\(jq -r .*2>/dev/null \| tr -d .\\r.\)$' \
  "install: stale-hook scan strips CR from jq output"
has "${REPO_DIR}/zat.env-install.sh" 'FOUND_MARKER="\$\(command -v codereview-marker' \
  "install: warns when another codereview-marker shadows ~/bin"
has "${REPO_DIR}/bin/review-external.sh" 'awk -v s="\$\{scale#scale=\}"' \
  "script: cost falls back to awk when bc is missing (Git Bash has no bc)"

# --- Summary ---

echo ""
if [[ "${FAILS}" -eq 0 ]]; then
  echo "All ${TOTAL} checks passed."
else
  echo "${FAILS} of ${TOTAL} checks failed."
  exit 1
fi
