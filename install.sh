#!/bin/bash
# Installs claude-accounts: the `claude-account` command, the `claude` wrapper,
# the VS Code hook and (on macOS with Xcode tools) the menu bar app.
# Safe to run again to update. Your accounts and logins are never touched.
set -euo pipefail
DIR="$(cd "$(dirname "$0")" && pwd)"
ROOT="$HOME/.claude-accounts"
say() { printf '\033[1m==>\033[0m %s\n' "$*"; }

command -v claude >/dev/null || { echo "Claude Code isn't installed: https://docs.claude.com/en/docs/claude-code" >&2; exit 1; }

say "Installing commands to $ROOT/bin"
mkdir -p "$ROOT/bin"
install -m 755 "$DIR"/bin/claude-account "$DIR"/bin/claude "$DIR"/bin/claude-vscode-wrapper "$ROOT/bin/"
"$ROOT/bin/claude-account" list >/dev/null   # creates the registry; your current login becomes account "main"

LINE='export PATH="$HOME/.claude-accounts/bin:$PATH"'
for rc in "$HOME/.zshrc" "$HOME/.bashrc"; do
  [ -f "$rc" ] || [ "$rc" = "$HOME/.zshrc" -a "${SHELL##*/}" = zsh ] || continue
  if ! grep -qF "$LINE" "$rc" 2>/dev/null; then
    printf '\n# claude-accounts (https://github.com/vish4395/claude-accounts)\n%s\n' "$LINE" >> "$rc"
    say "Added the wrapper to PATH in ${rc/#$HOME/~}"
  fi
done

VSCODE="$HOME/Library/Application Support/Code/User/settings.json"
[ "$(uname)" = Linux ] && VSCODE="$HOME/.config/Code/User/settings.json"
if [ -f "$VSCODE" ]; then
  if python3 - "$VSCODE" "$ROOT/bin/claude-vscode-wrapper" <<'PY'
import json, sys
path, wrapper = sys.argv[1], sys.argv[2]
try:
    data = json.load(open(path))
except ValueError:
    sys.exit(1)  # has comments or trailing commas: leave it alone
data["claudeCode.claudeProcessWrapper"] = wrapper
json.dump(data, open(path, "w"), indent=4)
PY
  then say "VS Code: Claude Code now follows your default account and project pins"
  else say "VS Code: add this to your settings.json by hand:  \"claudeCode.claudeProcessWrapper\": \"$ROOT/bin/claude-vscode-wrapper\""
  fi
fi

if [ "$(uname)" = Darwin ] && [ "${1:-}" != "--no-app" ]; then
  # /usr/bin/swiftc exists even without the tools (it only offers to install them), so ask xcode-select
  if xcode-select -p >/dev/null 2>&1 && xcrun --find swiftc >/dev/null 2>&1; then
    say "Building the menu bar app"
    "$DIR/app/build.sh"
    open "$HOME/Applications/Claude Accounts.app"
  else
    say "Skipping the app: install Xcode command line tools first (xcode-select --install)"
  fi
fi

say "Done. Open a new terminal and run:  claude-account help"
