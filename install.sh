#!/usr/bin/env bash
#
# Dotfiles install script. DevPod runs this on every `bin/dpod create` /
# `rebuild`, after cloning this repo to $HOME/dotfiles inside the container.
#
# Purpose: make a chosen set of Claude Code plugins present AND active in every
# DevPod. Plugin state lives in ~/.claude/ on the per-workspace PVC, so it does
# not carry to a new pod on its own — re-installing here is what makes it
# durable.
#
# Installing a plugin is not the same as switching it on. A plugin whose
# behaviour is gated behind a flag file (i-have-adhd's always-on SessionStart
# hook) stays dormant until that file exists, so ALWAYS_ON_FLAGS below is what
# turns it on.
#
# Deliberately non-fatal throughout: a dotfiles failure must not stop a pod
# from coming up.
set -uo pipefail

# One entry per plugin: "<marketplace-source> <plugin>@<marketplace>"
# marketplace-source is anything `claude plugin marketplace add` accepts
# (owner/repo, URL, or path).
PLUGINS=(
  "ayghri/i-have-adhd i-have-adhd@i-have-adhd"
  "betterup/betterup-claude-code-toolkit jane-code@betterup-engineering"
)

# Flag files created under the Claude config dir. A plugin hook that gates on
# its own flag file reads these; creating one is the opt-in.
#   i-have-adhd: .i-have-adhd-always makes the SessionStart hook inject the
#   ruleset from message one of every session, instead of waiting for the
#   /i-have-adhd skill to be invoked by hand.
ALWAYS_ON_FLAGS=(
  ".i-have-adhd-always"
)

# Private companion repo holding personal skills whose content can't be public.
# See the skills block below for why the split exists.
PRIVATE_SKILLS_REPO="joryclements/claude-skills"

CLAUDE_DIR="${CLAUDE_CONFIG_DIR:-$HOME/.claude}"

# Only the Claude Code steps need the claude CLI; everything else (pi, herdr,
# shell) must still run on a machine that has moved to pi.
HAVE_CLAUDE=false
command -v claude >/dev/null 2>&1 && HAVE_CLAUDE=true

if $HAVE_CLAUDE; then
  for entry in "${PLUGINS[@]}"; do
    read -r source plugin <<<"$entry"

    echo "dotfiles: adding marketplace $source"
    claude plugin marketplace add "$source" || true

    echo "dotfiles: installing plugin $plugin"
    claude plugin install "$plugin" --scope user || true
  done
else
  echo "dotfiles: claude CLI not on PATH, skipping Claude Code plugin install"
fi

# ccstatusline widget config — the statusLine command merged into settings.json
# below reads this, so copying it keeps pods rendering the same line as local.
# Clobber on purpose: this repo is the source of truth for pod appearance.
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
if [ -f "$SCRIPT_DIR/ccstatusline/settings.json" ]; then
  mkdir -p "$HOME/.config/ccstatusline"
  cp "$SCRIPT_DIR/ccstatusline/settings.json" "$HOME/.config/ccstatusline/settings.json" || true
  echo "dotfiles: installed ccstatusline config"
fi

# pi extensions — global extensions load from ~/.pi/agent/extensions/.
# Clobber per file, never the whole dir: it also holds extensions installed by
# other tools (git-ai) that this repo knows nothing about.
if [ -d "$SCRIPT_DIR/pi/extensions" ]; then
  mkdir -p "$HOME/.pi/agent/extensions"
  for ext in "$SCRIPT_DIR/pi/extensions"/*.ts; do
    [ -f "$ext" ] || continue
    cp "$ext" "$HOME/.pi/agent/extensions/" || true
    echo "dotfiles: installed pi extension $(basename "$ext")"
  done
  # Superseded by statusline.ts; two footer extensions would fight.
  rm -f "$HOME/.pi/agent/extensions/git-changes.ts" || true
fi

# pi prompt templates (slash commands such as /code-review). Clobber per file.
if [ -d "$SCRIPT_DIR/pi/prompts" ]; then
  mkdir -p "$HOME/.pi/agent/prompts"
  cp "$SCRIPT_DIR/pi/prompts"/*.md "$HOME/.pi/agent/prompts/" 2>/dev/null || true
  echo "dotfiles: installed pi prompt templates"
fi

# pi themes — dark-daltonized matches the Claude Code theme of the same name.
if [ -d "$SCRIPT_DIR/pi/themes" ]; then
  mkdir -p "$HOME/.pi/agent/themes"
  cp "$SCRIPT_DIR/pi/themes"/*.json "$HOME/.pi/agent/themes/" 2>/dev/null || true
  echo "dotfiles: installed pi themes"
fi

# pi MCP servers (Chrome DevTools for browser QA). Seed only when absent: a
# user-level mcp.json may hold servers added by hand that this repo must keep.
if [ -f "$SCRIPT_DIR/pi/mcp.json" ] && [ ! -e "$HOME/.pi/agent/mcp.json" ]; then
  mkdir -p "$HOME/.pi/agent"
  cp "$SCRIPT_DIR/pi/mcp.json" "$HOME/.pi/agent/mcp.json" || true
  echo "dotfiles: installed pi mcp.json"
fi

# pi-slack: read-only Slack MCP. Merge the server entry instead of seeding the
# whole file, because mcp.json above is only written when absent. The token is
# never in this repo: the entry references ${SLACK_MCP_XOXP_TOKEN}, which comes
# from the workspace .env.devpod. Pi skips the server while it is unset.
if command -v pi >/dev/null 2>&1; then
  pi install npm:@betterup/pi-slack || true
  python3 - "$HOME/.pi/agent/mcp.json" <<'PY' || true
import json, os, sys, tempfile

path = sys.argv[1]
try:
    with open(path) as f:
        data = json.load(f)
except FileNotFoundError:
    data = {}

servers = data.setdefault("mcpServers", {})
if "slack" in servers:
    sys.exit(0)

servers["slack"] = {
    "command": "node",
    "args": [
        "~/.pi/agent/npm/node_modules/@betterup/pi-slack/node_modules/slack-mcp-server/bin/index.js",
        "--transport",
        "stdio",
    ],
    "env": {"SLACK_MCP_XOXP_TOKEN": "${SLACK_MCP_XOXP_TOKEN}"},
    "exposure": "codemode",
}
os.makedirs(os.path.dirname(path), exist_ok=True)
fd, tmp = tempfile.mkstemp(dir=os.path.dirname(path), suffix=".tmp")
with os.fdopen(fd, "w") as f:
    json.dump(data, f, indent=2)
    f.write("\n")
os.replace(tmp, path)
print("dotfiles: added slack server to pi mcp.json")
PY
fi

# i-have-adhd ships a native pi package; its flag file lives in pi's agent dir,
# separate from the Claude Code one in ALWAYS_ON_FLAGS.
if command -v pi >/dev/null 2>&1; then
  pi install git:github.com/ayghri/i-have-adhd || true
  mkdir -p "$HOME/.pi/agent"
  touch "$HOME/.pi/agent/.i-have-adhd-always" || true
  echo "dotfiles: installed i-have-adhd for pi (always on)"
fi

# pi preferences that match the Claude Code ones (theme, thinking effort).
# Merge in place: the BetterUp toolkit owns the rest of this file.
python3 - "$HOME/.pi/agent/settings.json" <<'PY' || true
import json, os, sys, tempfile

path = sys.argv[1]
try:
    with open(path) as f:
        data = json.load(f)
except FileNotFoundError:
    data = {}

wanted = {
    "theme": "dark-daltonized",
    "defaultThinkingLevel": "medium",
}
wanted_models = {
    "anthropic/claude-fable-5-1": "high",
    "anthropic/claude-opus-5": "high",
}
levels = data.get("modelThinkingLevels", {})
if all(data.get(k) == v for k, v in wanted.items()) and all(levels.get(k) == v for k, v in wanted_models.items()):
    sys.exit(0)

data.update(wanted)
data["modelThinkingLevels"] = {**levels, **wanted_models}
os.makedirs(os.path.dirname(path), exist_ok=True)
fd, tmp = tempfile.mkstemp(dir=os.path.dirname(path), suffix=".tmp")
with os.fdopen(fd, "w") as f:
    json.dump(data, f, indent=2)
    f.write("\n")
os.replace(tmp, path)
print("dotfiles: set pi theme and thinking levels")
PY

# ~/.zshenv — puts mise's shims (npm, npx, yarn) on PATH for every zsh, so the
# ccstatusline command below and npx-based MCP servers can start from a pod SSH
# shell; the image only exposes them through Docker ENV, which SSH never sees.
# Seed only when absent: a pod has no ~/.zshenv, a laptop may have its own.
if [ -f "$SCRIPT_DIR/zsh/zshenv" ] && [ ! -e "$HOME/.zshenv" ]; then
  cp "$SCRIPT_DIR/zsh/zshenv" "$HOME/.zshenv" || true
  echo "dotfiles: installed ~/.zshenv (mise shims on PATH)"
fi

# Pods seeded before the herdr-core guard was added to zsh/zshenv keep their old
# ~/.zshenv (it lives on the PVC), so append the guard when it is missing. Pods
# only: the autostart script it turns off exists only in the DevPod image.
HC_GUARD="$(grep -m1 '^\[ -n .*HC_TERMINAL_ID' "$SCRIPT_DIR/zsh/zshenv" 2>/dev/null || true)"
if [ -n "$HC_GUARD" ] && [ -r /usr/local/share/dpod-tmux-autostart.sh ] \
  && [ -f "$HOME/.zshenv" ] && ! grep -qF 'HC_TERMINAL_ID' "$HOME/.zshenv"; then
  printf '\n%s\n' "$HC_GUARD" >> "$HOME/.zshenv" || true
  echo "dotfiles: added the herdr-core guard to ~/.zshenv"
fi

# Same for the pi-slack token loader: pods seeded before it keep their old
# ~/.zshenv, so append it when missing.
SLACK_LOADER="$(grep -m1 'export SLACK_MCP_XOXP_TOKEN=' "$SCRIPT_DIR/zsh/zshenv" 2>/dev/null || true)"
if [ -n "$SLACK_LOADER" ] && [ -f "$HOME/.zshenv" ] \
  && ! grep -qF 'SLACK_MCP_XOXP_TOKEN' "$HOME/.zshenv"; then
  printf '\n%s\n' "$SLACK_LOADER" >> "$HOME/.zshenv" || true
  echo "dotfiles: added the pi-slack token loader to ~/.zshenv"
fi

# herdr config — the image seeds none, so without this every pod defaults to
# mouse_capture = true and drag-select stops copying out of nested herdr panes.
# Seed only when absent, unlike the clobbering copy above: a fresh pod has no
# config, while a laptop running this has a hand-tuned one worth keeping.
if [ -f "$SCRIPT_DIR/herdr/config.toml" ] && [ ! -e "$HOME/.config/herdr/config.toml" ]; then
  mkdir -p "$HOME/.config/herdr"
  cp "$SCRIPT_DIR/herdr/config.toml" "$HOME/.config/herdr/config.toml" || true
  echo "dotfiles: installed herdr config"
fi

# herdr-plugins helper — a small CLI to see and update the GitHub herdr plugins
# you have installed (herdr v1 has no `plugin update`; it wraps the standard
# `herdr plugin install --ref`), and to reload the mirror binary into running
# streamers after an update. Clobber-copy onto PATH: this repo is the source of
# truth for it. It only ever acts on herdr plugins you installed yourself, so on
# a pod that has none it simply reports nothing.
if [ -f "$SCRIPT_DIR/bin/herdr-plugins" ]; then
  mkdir -p "$HOME/.local/bin"
  cp "$SCRIPT_DIR/bin/herdr-plugins" "$HOME/.local/bin/herdr-plugins" || true
  chmod +x "$HOME/.local/bin/herdr-plugins" || true
  echo "dotfiles: installed herdr-plugins helper"
fi

# Personal skills from the private companion repo. They carry real content -
# verbatim quotes, account names, internal schema - so they cannot live in this
# repo, which is public by necessity (DevPod's agent clones it before in-pod
# GitHub auth is guaranteed). This script runs later, after on-create has run
# `gh auth setup-git`, so by here `gh` is usable and the private clone works.
# Non-fatal like everything else: no auth, no network, or no access just means a
# pod without these skills, never a pod that fails to start.
if command -v gh >/dev/null 2>&1; then
  SKILLS_TMP="$(mktemp -d)"
  if gh repo clone "$PRIVATE_SKILLS_REPO" "$SKILLS_TMP/repo" -- --depth 1 --quiet 2>/dev/null; then
    # Global instructions, shared by pi (AGENTS.md) and Claude Code (CLAUDE.md
    # links to it). Private repo because they name internal repos and workflows.
    if [ -f "$SKILLS_TMP/repo/AGENTS.md" ]; then
      mkdir -p "$HOME/.pi/agent" "$CLAUDE_DIR"
      cp "$SKILLS_TMP/repo/AGENTS.md" "$HOME/.pi/agent/AGENTS.md" || true
      ln -sfn "$HOME/.pi/agent/AGENTS.md" "$CLAUDE_DIR/CLAUDE.md" || true
      echo "dotfiles: installed global AGENTS.md"
    fi
    if [ -d "$SKILLS_TMP/repo/skills" ]; then
      # ~/.agents/skills is the shared Agent Skills location pi reads; Claude
      # Code gets a symlink per skill because it only reads its own dir.
      SKILLS_DIR="$HOME/.agents/skills"
      mkdir -p "$SKILLS_DIR" "$CLAUDE_DIR/skills"
      # Sync per skill, never the whole skills dir: it also holds symlinks to
      # locally-installed skills (git-ai, herdr) that this repo knows nothing
      # about and must not disturb. --delete is scoped to one skill dir so a
      # file dropped upstream disappears here too. --checksum because the
      # default size+mtime quick check silently skips a same-size edit, which
      # is a realistic way to revise prose; these files are tiny so hashing
      # them costs nothing. cp is the fallback when rsync is absent.
      for skill in "$SKILLS_TMP/repo/skills"/*/; do
        [ -d "$skill" ] || continue
        name="$(basename "$skill")"
        dest="$SKILLS_DIR/$name"
        mkdir -p "$dest"
        if command -v rsync >/dev/null 2>&1; then
          rsync -a --checksum --delete "$skill" "$dest/" || true
        else
          cp -R "$skill." "$dest/" || true
        fi
        # Older installs put a real copy here; replace it with the link.
        [ -L "$CLAUDE_DIR/skills/$name" ] || rm -rf "$CLAUDE_DIR/skills/$name"
        ln -sfn "$dest" "$CLAUDE_DIR/skills/$name" || true
        echo "dotfiles: installed skill $name"
      done
    fi
  else
    echo "dotfiles: could not clone $PRIVATE_SKILLS_REPO (no auth or no access), skipping personal skills"
  fi
  # -f is required, not cosmetic: git writes objects under .git/objects/ read-only,
  # and `rm -r` alone prompts before deleting a write-protected file. With stderr
  # sent to /dev/null the prompt is invisible, so the script blocks forever on a
  # question nobody can see. It only bites when stdin is a TTY, which is why a
  # DevPod-run install is fine and a hand-run `./install.sh` hangs.
  rm -rf "$SKILLS_TMP" || true
fi

$HAVE_CLAUDE || exit 0

mkdir -p "$CLAUDE_DIR"
for flag in "${ALWAYS_ON_FLAGS[@]}"; do
  echo "dotfiles: enabling always-on flag $flag"
  touch "$CLAUDE_DIR/$flag" || true
done

# `claude plugin install` is expected to record enabledPlugins itself. Assert it
# rather than trust it: an install that half-succeeds leaves a plugin present but
# switched off, which looks identical to a working pod until a session starts
# without the ruleset. Merge in place — never rewrite settings.json wholesale,
# because the prebuild baseline's statusline, clipboard hook, and
# betterup-engineering marketplace live in the same file (see README).
python3 - "$CLAUDE_DIR/settings.json" "${PLUGINS[@]}" <<'PY' || true
import json
import os
import sys
import tempfile

path, entries = sys.argv[1], sys.argv[2:]

try:
    with open(path) as f:
        data = json.load(f)
    if not isinstance(data, dict):
        data = {}
except (OSError, ValueError):
    data = {}

enabled = data.get("enabledPlugins")
if not isinstance(enabled, dict):
    enabled = {}

changed = False
for entry in entries:
    plugin = entry.split()[1]
    if enabled.get(plugin) is not True:
        enabled[plugin] = True
        changed = True
        print(f"dotfiles: enabling {plugin} in settings.json")

# ccstatusline (github.com/sirmalloc/ccstatusline) replaces the prebuild
# baseline's dpod statusline. npx caches the package after the first render.
statusline = {"type": "command", "command": "npx -y ccstatusline@latest"}
if data.get("statusLine") != statusline:
    data["statusLine"] = statusline
    changed = True
    print("dotfiles: setting statusLine to ccstatusline in settings.json")

if not changed:
    sys.exit(0)

data["enabledPlugins"] = enabled

# Atomic write: never leave settings.json truncated if interrupted, since
# Claude Code may read it before this script re-runs.
fd, tmp = tempfile.mkstemp(dir=os.path.dirname(path) or ".", suffix=".tmp")
try:
    with os.fdopen(fd, "w") as f:
        json.dump(data, f, indent=2)
        f.write("\n")
    os.replace(tmp, path)
except BaseException:
    os.unlink(tmp)
    raise
PY

echo "dotfiles: done"
