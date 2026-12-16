#!/usr/bin/env bash
set -euo pipefail

if [[ "${EUID}" -eq 0 ]]; then
  echo "Run this as your normal user, not root."
  exit 1
fi

# Windows means Git Bash (MSYS), the shell Claude Code itself uses there.
case "$(uname -s)" in
  Darwin)               PLATFORM=macos ;;
  MINGW*|MSYS*|CYGWIN*) PLATFORM=windows ;;
  *)                    PLATFORM=linux ;;
esac

if ! command -v jq &>/dev/null; then
  case "${PLATFORM}" in
    macos)   echo "ERROR: jq is required. Install with: brew install jq" ;;
    windows) echo "ERROR: jq is required. Install with: winget install jqlang.jq" ;;
    *)       echo "ERROR: jq is required. Install with: sudo apt install jq" ;;
  esac
  exit 1
fi

REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
CLAUDE_DIR="${HOME}/.claude"

# git.exe is a native Windows program, and MSYS rewrites a POSIX path argument
# into drive-letter form on its way in, so git stores C:/... for a /c/... it
# was handed. Paths that are written to git config and read back go through
# winpath so the comparison sees the stored form. Identity elsewhere.
winpath() {
  if [[ "${PLATFORM}" == "windows" ]]; then
    cygpath -m "$1"
  else
    printf '%s' "$1"
  fi
}

# Windows: MSYS turns `ln -s` into a silent COPY unless asked for native
# symlinks. A copy goes stale on the next pull, and every later run skips it
# as "not a symlink". Native symlinks need Developer Mode (or an elevated
# shell), so probe once and stop rather than install copies.
if [[ "${PLATFORM}" == "windows" ]]; then
  export MSYS=winsymlinks:nativestrict
  PROBE_DIR="$(mktemp -d)"
  : > "${PROBE_DIR}/target"
  if ! ln -s "${PROBE_DIR}/target" "${PROBE_DIR}/link" 2>/dev/null || [[ ! -L "${PROBE_DIR}/link" ]]; then
    rm -rf "${PROBE_DIR}"
    echo "ERROR: this account cannot create symbolic links, and zat.env links"
    echo "its skills, hooks, and CLAUDE.md into ~/.claude. Turn on Developer Mode"
    echo "(Settings > System > For developers), open a new terminal, and re-run."
    exit 1
  fi
  rm -rf "${PROBE_DIR}"
fi

echo "==> zat.env-install: wiring repo config into the live system"
echo "    Repo: ${REPO_DIR}"

# --- git config ---
echo "==> Configuring git globals"
git config --global init.defaultBranch main

GIT_NAME="${GIT_NAME:-$(git config --global user.name 2>/dev/null || true)}"
while [[ -z "${GIT_NAME}" ]]; do
  read -rp "Git user.name: " GIT_NAME
done
git config --global user.name "${GIT_NAME}"

GIT_EMAIL="${GIT_EMAIL:-$(git config --global user.email 2>/dev/null || true)}"
while [[ -z "${GIT_EMAIL}" ]]; do
  read -rp "Git user.email: " GIT_EMAIL
done
git config --global user.email "${GIT_EMAIL}"
git config --global core.excludesfile "$(winpath "${REPO_DIR}/gitconfig/ignore-global")"

# include.path supports multiple values; only add if not already present. Not a
# pipe: grep stops at its match, and under pipefail a git killed mid-write would
# make a path that is there read as missing.
ALIASES_INCLUDE="$(winpath "${REPO_DIR}/gitconfig/aliases.gitconfig")"
if ! grep -qF -- "${ALIASES_INCLUDE}" < <(git config --global --get-all include.path); then
  git config --global --add include.path "${ALIASES_INCLUDE}"
fi

# --- ~/.claude/CLAUDE.md symlink ---
echo "==> Symlinking ~/.claude/CLAUDE.md -> ${REPO_DIR}/claude/global-claude.md"
mkdir -p "${CLAUDE_DIR}"
if [[ -L "${CLAUDE_DIR}/CLAUDE.md" ]]; then
  rm "${CLAUDE_DIR}/CLAUDE.md"
elif [[ -f "${CLAUDE_DIR}/CLAUDE.md" ]]; then
  echo "    WARNING: ${CLAUDE_DIR}/CLAUDE.md exists and is not a symlink — moving to CLAUDE.md.bak"
  mv "${CLAUDE_DIR}/CLAUDE.md" "${CLAUDE_DIR}/CLAUDE.md.bak"
fi
ln -s "${REPO_DIR}/claude/global-claude.md" "${CLAUDE_DIR}/CLAUDE.md"

# --- ~/.claude/skills/ symlinks ---
echo "==> Symlinking skills into ${CLAUDE_DIR}/skills/"
mkdir -p "${CLAUDE_DIR}/skills"

for skill_dir in "${REPO_DIR}/claude/skills"/*/; do
  skill_name="$(basename "${skill_dir}")"
  target="${CLAUDE_DIR}/skills/${skill_name}"

  if [[ -L "${target}" ]]; then
    rm "${target}"
  elif [[ -d "${target}" ]]; then
    echo "    WARNING: ${target} exists and is not a symlink — skipping ${skill_name}"
    continue
  fi

  ln -s "${skill_dir}" "${target}"
  echo "    ${skill_name} -> ${skill_dir}"
done

# --- ~/bin helper scripts ---
echo "==> Symlinking helper scripts into ~/bin/"
BIN_DIR="${HOME}/bin"
mkdir -p "${BIN_DIR}"

for script in "${REPO_DIR}/bin"/*; do
  script_name="$(basename "${script}")"
  target="${BIN_DIR}/${script_name}"

  if [[ -L "${target}" ]]; then
    rm "${target}"
  elif [[ -f "${target}" ]]; then
    echo "    WARNING: ${target} exists and is not a symlink — replacing with symlink"
    rm "${target}"
  fi

  ln -s "${script}" "${target}"
  echo "    ${script_name} -> ${script}"
done

# Remove links to scripts that have since been deleted from the repo.
for link in "${BIN_DIR}"/*; do
  if [[ -L "${link}" ]] && [[ ! -e "${link}" ]] && [[ "$(readlink "${link}")" == "${REPO_DIR}/bin/"* ]]; then
    rm "${link}"
    echo "    removed stale link $(basename "${link}")"
  fi
done

# --- external reviewer config template ---
echo "==> Ensuring external reviewer config template"
REVIEWER_ENV_DIR="${HOME}/.config/claude-reviewers"
REVIEWER_ENV="${REVIEWER_ENV_DIR}/.env"
mkdir -p "${REVIEWER_ENV_DIR}"
# This directory holds live API keys. mkdir/cat honour the process umask, which
# on a default macOS or Ubuntu account yields 0755/0644, so tighten explicitly.
chmod 700 "${REVIEWER_ENV_DIR}"

if [[ ! -f "${REVIEWER_ENV}" ]]; then
  cat > "${REVIEWER_ENV}" <<'ENVEOF'
# External code reviewer configuration for review-external.sh
# Uncomment and fill in keys/paths for providers you want to use.

# --- OpenAI ---
# OPENAI_API_KEY=sk-...
# OPENAI_MODEL=gpt-6.1-sol
# OPENAI_EFFORT=high

# --- Google ---
# GEMINI_API_KEY=...
# GEMINI_MODEL=gemini-3.1-pro-preview
# GEMINI_EFFORT=high   # thinking level low|medium|high, or a number for a 2.5 model's budget

# --- Local ---
# zat-localreview (https://github.com/peterzat/zat-localreview), tuned for a
# 20 GB RTX 4000 SFF Ada: clone to ~/src/zat-localreview and run ./setup.sh.
# Any script with the interface described in review-external.sh also works,
# if it keeps the diff on this machine (it runs before the secret check).
# LOCAL_REVIEW_SCRIPT=${HOME}/src/zat-localreview/review.py
# LOCAL_REVIEW_VENV=${HOME}/src/zat-localreview/.venv
# LOCAL_MODEL="Gemma 4 26B-A4B (3-sample union)"
ENVEOF
  echo "    Created ${REVIEWER_ENV} (all providers commented out)"
else
  # Append local section if not already present
  if ! grep -q 'LOCAL_REVIEW_SCRIPT' "${REVIEWER_ENV}"; then
    cat >> "${REVIEWER_ENV}" <<'ENVEOF'

# --- Local ---
# zat-localreview (https://github.com/peterzat/zat-localreview), tuned for a
# 20 GB RTX 4000 SFF Ada: clone to ~/src/zat-localreview and run ./setup.sh.
# Any script with the interface described in review-external.sh also works,
# if it keeps the diff on this machine (it runs before the secret check).
# LOCAL_REVIEW_SCRIPT=${HOME}/src/zat-localreview/review.py
# LOCAL_REVIEW_VENV=${HOME}/src/zat-localreview/.venv
# LOCAL_MODEL="Gemma 4 26B-A4B (3-sample union)"
ENVEOF
    echo "    Appended local reviewer section to ${REVIEWER_ENV}"
  else
    echo "    ${REVIEWER_ENV} already has local reviewer section"
  fi
fi

# Applied unconditionally, not just on creation: a file written by an earlier
# install under a looser umask is repaired on re-run. OPENAI_API_KEY and
# GEMINI_API_KEY live here, so it must not be group- or world-readable.
chmod 600 "${REVIEWER_ENV}"

# --- merge permissions and hooks into ~/.claude/settings.json ---
echo "==> Merging permissions and hooks into ${CLAUDE_DIR}/settings.json"
SETTINGS_FILE="${CLAUDE_DIR}/settings.json"

# jq prints nothing and exits 0 for an empty file, so start a blank one as {} and
# stop on anything else that is not one object. Each rewrite below is
# `jq ... ; mv`, not `&& mv`: set -e ignores a failure on the left of &&.
if [[ ! -f "${SETTINGS_FILE}" ]] || ! grep -q '[^[:space:]]' "${SETTINGS_FILE}"; then
  echo '{}' > "${SETTINGS_FILE}"
elif ! jq -es 'length == 1 and (.[0] | type == "object")' "${SETTINGS_FILE}" >/dev/null; then
  echo "ERROR: ${SETTINGS_FILE} is not a JSON object. Fix it, then re-run."
  exit 1
fi

# Seed effort to xhigh only when unset, so a level chosen with /effort survives
# re-runs. Claude Code applies a top-level effortLevel in user settings only to
# models released before Opus 5.5; Opus 5.5 and later read the level saved for
# them under modelSettings, else their own default (medium). So the top-level
# key covers older models and EFFORT_MODELS names the current daily and design
# models; update it when either changes (CLAUDE.md, Model baseline). Skills that
# need a fixed level set it in their own frontmatter; the rest inherit the
# session level. showThinkingSummaries makes the collapsed thinking readable
# with Ctrl+O.
#
# Seed the stable update channel only when unset, so a choice made in /config
# survives re-runs. On the default channel Claude Code updates itself as soon as
# a release ships. Homebrew, apt, dnf, and apk pick the channel by package, so
# the setting does nothing there.
EFFORT_MODELS='["claude-opus-5-5","claude-fable-5-2"]'
jq --argjson models "${EFFORT_MODELS}" '.effortLevel //= "xhigh" | reduce $models[] as $m (.; .modelSettings[$m].effortLevel //= "xhigh") | .autoUpdatesChannel //= "stable" | .showThinkingSummaries = true' "${SETTINGS_FILE}" > "${SETTINGS_FILE}.tmp"; mv "${SETTINGS_FILE}.tmp" "${SETTINGS_FILE}"
echo "    effortLevel: $(jq -r '.effortLevel' "${SETTINGS_FILE}"), per model: $(jq -r --argjson models "${EFFORT_MODELS}" '[$models[] as $m | "\($m)=\(.modelSettings[$m].effortLevel)"] | join(" ")' "${SETTINGS_FILE}" | tr -d '\r'), autoUpdatesChannel: $(jq -r '.autoUpdatesChannel' "${SETTINGS_FILE}"), showThinkingSummaries on"

# Turn off claude.ai skill and plugin sync only when unset. With sync on, a
# session signed in to claude.ai downloads the skills and plugins enabled for
# that account, unreviewed, on every machine where the account signs in; this
# harness's skills are the ones reviewed in this repo. Claude Code honors only
# false, and a false in user settings applies to every project: a project
# cannot turn sync back on. To keep sync, set both keys to true, which Claude
# Code treats as unset and //= leaves alone on re-runs. Turning sync off also
# stops loading what already synced (Claude Code moves it to .trash/ under
# ~/.claude/skills/ or ~/.claude/plugins/). Anthropic's document skills and
# skill-creator come back from a pinned commit of Anthropic's GitHub repo; see
# "Anthropic's skills, pinned" below.
jq '.syncClaudeAiSkills //= false | .syncClaudeAiPlugins //= false' "${SETTINGS_FILE}" > "${SETTINGS_FILE}.tmp"; mv "${SETTINGS_FILE}.tmp" "${SETTINGS_FILE}"
echo "    syncClaudeAiSkills: $(jq -r '.syncClaudeAiSkills' "${SETTINGS_FILE}"), syncClaudeAiPlugins: $(jq -r '.syncClaudeAiPlugins' "${SETTINGS_FILE}") (set both to true to keep claude.ai sync)"

# Allow list is replaced wholesale on each install to prevent
# session-accumulated cruft: allow entries widen what runs unprompted, so
# resetting them is the safe direction. Deny entries only narrow, so any
# hand-added ones are preserved by unioning them with the managed set. The
# other narrowing keys (ask, disableBypassPermissionsMode, disableAutoMode,
# blockReadsOutsideWorkingDirectories, blockWritesOutsideWorkingDirectories)
# are carried over unchanged when set.
#
# The deny list is a speed bump, not a security boundary. Entries are prefix
# matches, so listing `rm -rf` cannot cover every spelling, and the allow list
# already grants general-purpose interpreters (python3, node, make, git -c).
# In auto mode, classifyAllShell (below) sends those through the classifier;
# in the other permission modes anything reachable through them runs unprompted.
jq '
  ((.permissions.deny // []) + [
      "Bash(rm -rf *)",
      "Bash(rm -fr *)",
      "Bash(rm -r -f *)",
      "Bash(rm -f -r *)",
      "Bash(curl * | bash *)",
      "Bash(wget * | bash *)"
   ] | unique) as $deny |
  (.permissions // {}) as $old |
  .permissions = ({
    "defaultMode": "auto",
    "allow": [
      "Bash(git *)",
      "Bash(gh *)",
      "Bash(python3 *)",
      "Bash(pip *)",
      "Bash(npm *)",
      "Bash(node *)",
      "Bash(ls *)",
      "Bash(mkdir *)",
      "Bash(cp *)",
      "Bash(mv *)",
      "Bash(which *)",
      "Bash(command -v *)",
      "Bash(cat *)",
      "Bash(head *)",
      "Bash(tail *)",
      "Bash(wc *)",
      "Bash(diff *)",
      "Bash(jq *)",
      "Bash(bash -n *)",
      "Bash(make *)",
      "Bash(nvidia-smi)",
      "Bash(shellcheck *)",
      "Bash(. .venv/bin/activate && *)",
      "Skill(codereview)",
      "Skill(codefix)",
      "Skill(security)"
    ],
    "deny": $deny
  } + ($old | {ask, disableBypassPermissionsMode, disableAutoMode, blockReadsOutsideWorkingDirectories, blockWritesOutsideWorkingDirectories} | with_entries(select(.value != null))))
' "${SETTINGS_FILE}" > "${SETTINGS_FILE}.tmp"; mv "${SETTINGS_FILE}.tmp" "${SETTINGS_FILE}"
echo "    Set permissions (defaultMode, allow list reset, deny list merged; ask, disableBypassPermissionsMode, disableAutoMode, blockReadsOutsideWorkingDirectories, blockWritesOutsideWorkingDirectories preserved)"

# In auto mode, send every shell command through the classifier
# (hooks/allow-venv-source.sh makes no decision in auto mode). Claude Code
# resolves narrow allow rules before the classifier and suspends only broad ones
# such as Bash(*); if a rule such as Bash(git *) counts as narrow, a force push
# or `gh repo delete` would otherwise skip the check. The allow list still
# cuts prompts in the other permission modes. Other autoMode keys are left alone.
jq '.autoMode.classifyAllShell = true' "${SETTINGS_FILE}" > "${SETTINGS_FILE}.tmp"; mv "${SETTINGS_FILE}.tmp" "${SETTINGS_FILE}"
echo "    Set autoMode.classifyAllShell (auto mode classifies every shell command)"

# Windows: Bash (Git Bash) is the only shell tool. Claude Code there also has a
# PowerShell tool and treats it as the primary shell, but every skill, helper,
# and hook in zat.env is bash. Any Bash deny rule already turns PowerShell off
# for the session; this keeps that true if the deny list ever empties, and
# makes it a decision rather than a side effect. Linux and macOS are untouched.
if [[ "${PLATFORM}" == "windows" ]]; then
  jq '.env.CLAUDE_CODE_USE_POWERSHELL_TOOL = "0"' "${SETTINGS_FILE}" > "${SETTINGS_FILE}.tmp"; mv "${SETTINGS_FILE}.tmp" "${SETTINGS_FILE}"
  echo "    Set env.CLAUDE_CODE_USE_POWERSHELL_TOOL=0 (Bash is the only shell tool)"
fi

# Prune hooks that point at zat.env scripts that no longer exist on disk.
# This cleans up after hooks are removed from the repo (e.g., external reviewer hooks).
# tr: the native Windows jq ends each line with CRLF, and a CR left on a path
# makes a live hook look missing.
STALE_HOOKS=""
for event in PreToolUse PostToolUse SessionStart; do
  while IFS= read -r cmd; do
    # Extract the script path from "bash /path/to/script.sh" or
    # "bash \"/path/to/script.sh\"" (quoted so a path with a space survives).
    script="${cmd#bash }"
    script="${script#\"}"
    script="${script%\"}"
    if [[ "${script}" == "${REPO_DIR}/hooks/"* ]] && [[ ! -f "${script}" ]]; then
      STALE_HOOKS="${STALE_HOOKS} ${script}"
      basename_script="$(basename "${script}")"
      jq --arg pattern "${basename_script}" "
        .hooks.${event} = [.hooks.${event}[] | select(.hooks | map(.command // \"\" | test(\$pattern)) | any | not)] |
        if (.hooks.${event} // []) == [] then del(.hooks.${event}) else . end
      " "${SETTINGS_FILE}" > "${SETTINGS_FILE}.tmp"; mv "${SETTINGS_FILE}.tmp" "${SETTINGS_FILE}"
      echo "    Removed stale hook: ${basename_script}"
    fi
  done < <(jq -r ".hooks.${event} // [] | .[].hooks[]? | .command // empty" "${SETTINGS_FILE}" 2>/dev/null | tr -d '\r')
done

# Remove any existing pre-push-codereview entry, then add the current version.
# This keeps the hook config up to date on re-runs.
#
# There is no "if" filter, so the hook runs on every shell command and decides
# for itself. An earlier filter sat on the matcher entry rather than the hook
# handler, where the docs define it. The docs also call it best-effort and do
# not say how it treats a multi-line command, which is the shape a chained
# commit and push usually takes.
#
# One entry per shell tool. Claude Code on Windows also has a PowerShell tool,
# which a Bash matcher never sees; it is turned off above, and the PowerShell
# entry gates `git push` if it is ever turned back on. Linux and macOS have no
# PowerShell tool unless pwsh is installed and opted into, so there the entry
# never fires.
#
# The Bash entry also matches the Monitor tool, whose `command` runs in a
# shell the same way. Claude Code before 2.1.314 did not run Bash-matcher
# hooks for it, and the stable channel can hold an install there, so a push
# through Monitor went ungated. One entry for both keeps the hook to a single
# run per command on later versions, which do run Bash hooks for Monitor; two
# entries could run it twice, and the first run would consume the skip marker.
#
# The timeout leaves headroom for Windows, where the hook's git and bash
# processes are slow to start (about 2.5 s on a small repo, against well
# under a second on Linux).
HOOK_COMMAND="bash \"${REPO_DIR}/hooks/pre-push-codereview.sh\""
jq --arg cmd "${HOOK_COMMAND}" '
  .hooks //= {} |
  .hooks.PreToolUse //= [] |
  .hooks.PreToolUse = [.hooks.PreToolUse[] | select(.hooks | map(.command // "" | test("pre-push-codereview")) | any | not)] |
  .hooks.PreToolUse += [
    {
      "matcher": "Bash|Monitor",
      "hooks": [{ "type": "command", "command": $cmd, "timeout": 30 }]
    },
    {
      "matcher": "PowerShell",
      "hooks": [{ "type": "command", "command": $cmd, "timeout": 30 }]
    }
  ]
' "${SETTINGS_FILE}" > "${SETTINGS_FILE}.tmp"; mv "${SETTINGS_FILE}.tmp" "${SETTINGS_FILE}"
echo "    Added pre-push hook (Bash, Monitor, and PowerShell)"

# Remove any existing allow-venv-source entry, then add the current version.
VENV_HOOK_COMMAND="bash \"${REPO_DIR}/hooks/allow-venv-source.sh\""
jq --arg cmd "${VENV_HOOK_COMMAND}" '
  .hooks //= {} |
  .hooks.PreToolUse //= [] |
  .hooks.PreToolUse = [.hooks.PreToolUse[] | select(.hooks | map(.command // "" | test("allow-venv-source")) | any | not)] |
  .hooks.PreToolUse += [{
    "matcher": "Bash",
    "hooks": [{
      "type": "command",
      "command": $cmd,
      "timeout": 5
    }]
  }]
' "${SETTINGS_FILE}" > "${SETTINGS_FILE}.tmp"; mv "${SETTINGS_FILE}.tmp" "${SETTINGS_FILE}"
echo "    Added venv-source auto-approve hook"

# Remove any existing post-tool-exit-plan-mode entry, then add the current version.
# This is the /plan -> /spec plan handoff reminder. See hooks/README.md.
PLAN_EXIT_HOOK_COMMAND="bash \"${REPO_DIR}/hooks/post-tool-exit-plan-mode.sh\""
jq --arg cmd "${PLAN_EXIT_HOOK_COMMAND}" '
  .hooks //= {} |
  .hooks.PostToolUse //= [] |
  .hooks.PostToolUse = [.hooks.PostToolUse[] | select(.hooks | map(.command // "" | test("post-tool-exit-plan-mode")) | any | not)] |
  .hooks.PostToolUse += [{
    "matcher": "ExitPlanMode",
    "hooks": [{
      "type": "command",
      "command": $cmd,
      "timeout": 5
    }]
  }]
' "${SETTINGS_FILE}" > "${SETTINGS_FILE}.tmp"; mv "${SETTINGS_FILE}.tmp" "${SETTINGS_FILE}"
echo "    Added post-ExitPlanMode /spec plan reminder hook"

# Remove any existing session-start-upstream entry, then add the current
# version. It fetches the branch's upstream at session start and warns when the
# clone is behind or has diverged. Claude's first reply waits for SessionStart
# hooks, so it fires on startup and resume only: clear and fork come minutes
# into a session on the same machine, and compact mid-task. The script bounds
# its own fetch; the timeout is a backstop. See hooks/README.md.
UPSTREAM_HOOK_COMMAND="bash \"${REPO_DIR}/hooks/session-start-upstream.sh\""
jq --arg cmd "${UPSTREAM_HOOK_COMMAND}" '
  .hooks //= {} |
  .hooks.SessionStart //= [] |
  .hooks.SessionStart = [.hooks.SessionStart[] | select(.hooks | map(.command // "" | test("session-start-upstream")) | any | not)] |
  .hooks.SessionStart += [{
    "matcher": "startup|resume",
    "hooks": [{
      "type": "command",
      "command": $cmd,
      "timeout": 15
    }]
  }]
' "${SETTINGS_FILE}" > "${SETTINGS_FILE}.tmp"; mv "${SETTINGS_FILE}.tmp" "${SETTINGS_FILE}"
echo "    Added session-start upstream check (git config zat.fetchOnStart false turns it off per repo)"

# --- Anthropic's skills, pinned ---
# With claude.ai sync off (above), Anthropic's document skills and
# skill-creator come from Anthropic's GitHub repo instead, at the commit pinned
# in claude/marketplace/.claude-plugin/marketplace.json. Nothing an org
# publishes on claude.ai arrives, and Anthropic's skills change only when this
# repo moves the pin. Each step is a no-op when current; re-adding from a new
# path repoints the marketplace after the repo moves, and the update steps move
# installed plugins to a new pin. A failure warns and the install goes on: these
# skills are a convenience, not part of the push gate.
echo "==> Installing Anthropic's document skills and skill-creator (pinned)"
MARKETPLACE_NAME="zat-env"
ZAT_PLUGINS=(document-skills skill-creator)
if ! command -v claude >/dev/null 2>&1; then
  echo "    WARNING: claude is not on PATH, so they were skipped. Re-run after installing Claude Code."
elif ! claude plugin marketplace add "$(winpath "${REPO_DIR}/claude/marketplace")" >/dev/null 2>&1 \
    || ! claude plugin marketplace update "${MARKETPLACE_NAME}" >/dev/null 2>&1; then
  echo "    WARNING: could not register the ${MARKETPLACE_NAME} marketplace, so they were skipped. Check: claude plugin marketplace list"
else
  for plugin in "${ZAT_PLUGINS[@]}"; do
    if claude plugin install "${plugin}@${MARKETPLACE_NAME}" >/dev/null 2>&1 \
        && claude plugin update "${plugin}@${MARKETPLACE_NAME}" >/dev/null 2>&1; then
      echo "    ${plugin}@${MARKETPLACE_NAME} at $(claude plugin list --json 2>/dev/null | jq -r --arg id "${plugin}@${MARKETPLACE_NAME}" '.[] | select(.id == $id) | .version' | tr -d '\r')"
    else
      echo "    WARNING: could not install ${plugin}@${MARKETPLACE_NAME} (offline, or GitHub unreachable?). Re-run to retry."
    fi
  done
fi

# --- PATH check ---
# The pre-push gate resolves `codereview-marker` by bare name and fails closed
# when it is missing, so ~/bin must be on PATH. This script creates ~/bin, and
# a shell that started before it existed will not have picked it up (Ubuntu's
# ~/.profile only adds ~/bin when the directory already exists at login). Warn
# rather than edit the user's shell rc.
case ":${PATH}:" in
  *":${BIN_DIR}:"*)
    # Another codereview-marker earlier on PATH (another harness, a stale copy)
    # would serve the skills, and on Windows Git's bash.exe hands the hook this
    # repo's copy instead, so the review and the gate would disagree on the
    # marker and every push would be refused.
    FOUND_MARKER="$(command -v codereview-marker 2>/dev/null || true)"
    if [[ "${FOUND_MARKER}" != "${BIN_DIR}/codereview-marker" ]]; then
      echo
      echo "==> WARNING: codereview-marker resolves to ${FOUND_MARKER:-nothing},"
      echo "    not ${BIN_DIR}/codereview-marker. Remove the other copy or put"
      echo "    ${BIN_DIR} first on PATH, then open a new shell."
    fi
    ;;
  *)
    echo
    echo "==> WARNING: ${BIN_DIR} is not on your PATH"
    echo "    The pre-push review gate fails closed without it, so 'git push'"
    echo "    will be refused until this is fixed. Add to your shell rc:"
    echo
    echo "      export PATH=\"\${HOME}/bin:\${PATH}\""
    echo
    echo "    Then open a new shell and confirm: command -v codereview-marker"
    echo
    echo "    Also restart Claude Code. Hooks run in its process environment,"
    echo "    captured at launch, so a running instance keeps the old PATH and"
    echo "    will go on refusing pushes until it is restarted."
    ;;
esac

echo "==> Done"
echo
echo "==> Customize for your machine"
echo "claude/references/ml-gpu.md and networking.md carry machine-specific defaults"
echo "(GPU specs, Tailscale hostname, tailnet, public DNS, firewall). Review and"
echo "edit them to match your machine."
echo
echo "Verify:"
echo "  git st                                    # should work (alias from gitconfig)"
echo "  ls -la ~/.claude/CLAUDE.md                # should be a symlink"
echo "  ls -la ~/.claude/skills/                  # should show symlinks to repo skills/"
echo "  cat ~/.claude/skills/codereview/SKILL.md  # should resolve through symlink"
echo "  ls -la ~/bin/                             # should show symlinks to repo bin/"
echo "  jq .permissions ~/.claude/settings.json   # should show allow/deny lists"
echo "  jq .hooks ~/.claude/settings.json         # should show pre-push hook"
