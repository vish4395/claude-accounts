#!/bin/bash
# Removes the app, the wrapper and the VS Code hook. Keeps ~/.claude and your
# accounts in ~/.claude-accounts (delete that folder yourself to remove them).
set -uo pipefail
pkill -x ClaudeAccounts 2>/dev/null
rm -rf "$HOME/Applications/Claude Accounts.app"
rm -rf "$HOME/.claude-accounts/bin"
for rc in "$HOME/.zshrc" "$HOME/.bashrc"; do
  [ -f "$rc" ] && sed -i.bak -e '/# claude-accounts (https/d' -e '/\.claude-accounts\/bin:\$PATH/d' "$rc"
done
for f in "$HOME/Library/Application Support/Code/User/settings.json" "$HOME/.config/Code/User/settings.json"; do
  [ -f "$f" ] && python3 - "$f" <<'PY' 2>/dev/null
import json, sys
d = json.load(open(sys.argv[1])); d.pop("claudeCode.claudeProcessWrapper", None)
json.dump(d, open(sys.argv[1], "w"), indent=4)
PY
done
echo "Uninstalled. Accounts are still in ~/.claude-accounts; plain 'claude' uses ~/.claude again."
