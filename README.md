<div align="center">

<img src="docs/icon.png" width="128" alt="claude-accounts icon">

# claude-accounts

**Run several Claude Code accounts on one Mac, stay signed in to all of them, and see every account's live usage at a glance.**

Switch accounts in one click when one hits its limit · Pin projects to accounts · One shared config for all of them

[![macOS 13+](https://img.shields.io/badge/macOS-13%2B-black?logo=apple)](#requirements)
[![Claude Code](https://img.shields.io/badge/for-Claude%20Code-D97757)](https://docs.claude.com/en/docs/claude-code)
[![License: MIT](https://img.shields.io/badge/license-MIT-blue)](LICENSE)
[![Swift](https://img.shields.io/badge/SwiftUI-native-F05138?logo=swift&logoColor=white)](app/main.swift)

<img src="docs/screenshots/overview.png" width="880" alt="claude-accounts overview: four accounts with live 5-hour and weekly usage">

</div>

---

## Why

You have more than one Claude account: work and personal, a team seat and a client's, or a second subscription for when the first runs out. Claude Code only knows one login at a time, so switching means `/logout`, `/login`, a browser round-trip, and losing track of which account has room left.

**claude-accounts keeps every account signed in side by side** and lets you pick the one to use, per terminal, per project, or for everything at once. Settings, skills, plugins, `CLAUDE.md` and memory stay shared, so every account feels like the same Claude Code.

## Features

- 🔐 **Every account stays signed in.** Each login lives in its own keychain entry. Switching never logs anything out.
- 📊 **Live usage for every account.** 5-hour and weekly limits straight from Anthropic, refreshed in the background. Usage from other devices counts too.
- 🔁 **One-click switching.** Change the default for every terminal and VS Code at once, from the menu bar or with `claude-account use work`.
- 📌 **Project pins.** `~/code/client-x` always uses the client's account, whatever the default is.
- 🧭 **Suggests where to go.** When your default runs hot, it points to the account with the most room. Optional **auto-switch** does it for you.
- ⏰ **No surprise sign-outs.** Warns you before a sign-in expires, with a one-click **Renew**. Notifies you if an account gets signed out.
- 🧩 **One shared config.** Settings, skills, agents, plugins, hooks, memory and history are linked, not copied.
- 🖥️ **Menu bar widget + full app**, light and dark, plus a plain CLI if you never want to see a window.
- 🧑‍💻 **Works in VS Code** too: the Claude Code extension follows the same default and pins.
- 🪶 **No dependencies.** A bash script and a single-file SwiftUI app. Nothing runs in the cloud, no telemetry.

<table>
<tr>
<td width="50%"><img src="docs/screenshots/menubar.png" alt="Menu bar widget"><p align="center"><sub>Menu bar widget</sub></p></td>
<td width="50%"><img src="docs/screenshots/account.png" alt="Account details"><p align="center"><sub>Account details: usage gauges, sign-in status, pinned projects</sub></p></td>
</tr>
<tr>
<td><img src="docs/screenshots/sign-in.png" alt="Sign in with subscription, Console or SSO"><p align="center"><sub>Sign in with a subscription, Console or SSO, no terminal needed</sub></p></td>
<td><img src="docs/screenshots/overview-dark.png" alt="Dark mode"><p align="center"><sub>Dark mode</sub></p></td>
</tr>
</table>

## Install

```bash
git clone https://github.com/vish4395/claude-accounts.git
cd claude-accounts
./install.sh
```

That installs:

| What | Where |
|---|---|
| `claude-account` command and the `claude` wrapper | `~/.claude-accounts/bin`, added to your `PATH` in `~/.zshrc` / `~/.bashrc` |
| VS Code hook (`claudeCode.claudeProcessWrapper`) | your VS Code user settings |
| **Claude Accounts.app** (menu bar + window) | `~/Applications` |

Your current login becomes the account **main**. Nothing about it changes. Open a new terminal afterwards.

CLI only, no app: `./install.sh --no-app`.

### Requirements

- [Claude Code](https://docs.claude.com/en/docs/claude-code) installed (`claude` on your `PATH`)
- For the app: macOS 13 Ventura or later, on Apple silicon or Intel, and the Xcode command line tools (`xcode-select --install`). The app is built as a universal binary.

## Quick start

```bash
claude-account add personal          # create an account (shares your config)
claude-account login personal        # sign it in (or click "Sign in…" in the app)

claude-account use personal          # make it the default everywhere
claude                               # …now runs as personal

claude-account pin work ~/code/acme  # this project always uses "work"
claude-account current               # which account would run here, and why
claude-account list                  # all accounts, emails, default and pins
```

<details>
<summary><b>All commands</b></summary>

| Command | What it does |
|---|---|
| `list` | Accounts, their emails, the default, and project pins |
| `current` | Which account `claude` uses in this folder, and why |
| `add <name>` | New account that shares your config |
| `login <name>` | Open Claude as that account so you can run `/login` |
| `auth <name> login\|logout\|status` | Sign in or out without opening a session |
| `use <name>` | Set the default account for terminals and VS Code |
| `pin <name> [folder]` | Always use `<name>` in this folder and below |
| `unpin [folder]` | Remove a pin |
| `run <name> [args]` | One-off: run `claude` as `<name>` |
| `rename <old> <new>` | Rename (stays signed in) |
| `remove <name>` | Delete an account and sign it out (asks first) |

</details>

## How it works

Claude Code reads its config folder from `CLAUDE_CONFIG_DIR` and keeps each folder's login in its own macOS keychain entry. claude-accounts gives every account a small folder in `~/.claude-accounts/<id>` that links back to your real `~/.claude`:

```
~/.claude/                       ← your config, shared by every account
~/.claude-accounts/
├── bin/                         ← claude-account, claude wrapper, VS Code wrapper
├── accounts.tsv                 ← id → name   (ids never change, so renames keep the login)
├── active                       ← the default account
├── pins.tsv                     ← folder → account
└── personal/                    ← one folder per extra account
    ├── .claude.json             ← its own login state and usage
    ├── settings.json → ~/.claude/settings.json
    ├── skills/       → ~/.claude/skills/
    └── …
```

When you type `claude`, the wrapper picks the account in this order and starts the real binary:

1. `CLAUDE_CONFIG_DIR`, if you set it yourself
2. `CLAUDE_ACCOUNT=<name>` for one command
3. the closest **project pin** above the current folder
4. the **default** (`claude-account use`)

**Live usage** comes from running Claude Code's built-in `/usage` command as each account in the background. Claude Code handles the request and the login, and the app reads the result. The check sends no prompt, so it doesn't use your limits. It skips MCP servers, plugins and hooks, and saves no session.

<details>
<summary><b>What's shared and what isn't</b></summary>

**Shared** (linked from `~/.claude`): `settings.json`, `CLAUDE.md`, `keybindings.json`, `agents/`, `skills/`, `commands/`, `plugins/`, `output-styles/`, `hooks/`, `plans/`, `projects/` (memory and sessions, so `claude -c` resumes across accounts), `history.jsonl`.

To share more, list the extra names in `~/.claude-accounts/shared.txt`, one per line. New accounts pick them up.

**Per account:** the login, usage, org-managed settings, and user-scope MCP servers (copied once when the account is created, because they live next to the login).

</details>

## Safety

- **The app never reads or writes login tokens.** Everything goes through Claude Code's own `claude auth` and `/usage` commands.
- **Anything that could end a login asks first:** Sign out, Remove, and signing in over an existing login.
- **Logins expire on a fixed schedule** (about four weeks) on Anthropic's side, and no tool can stop that. claude-accounts checks every login every 10 minutes, warns you 5 days ahead, and renews in one click.
- **Removing the app keeps your logins.** `./uninstall.sh` removes the app, the wrapper and the VS Code hook. Your accounts stay in `~/.claude-accounts`.

## FAQ

<details>
<summary><b>Does checking usage cost me anything?</b></summary>

No. `/usage` is a built-in command, so it doesn't send a prompt to the model. The default interval is 5 minutes, and you can change it in Settings.
</details>

<details>
<summary><b>Will switching interrupt a session that's running?</b></summary>

No. Switching changes the account for <i>new</i> sessions. Sessions already running keep their account.
</details>

<details>
<summary><b>Can I use it without the app?</b></summary>

Yes. The `claude-account` command does everything except notifications. It's plain bash. It's tested on macOS; Linux should work but is untested (there `remove` can't clear a keychain entry).
</details>

<details>
<summary><b>It says "Sign-in ends in 3 days". Why?</b></summary>

Claude Code logins last about four weeks. Click <b>Renew</b>, approve in the browser, and the clock resets. Your sessions and settings are untouched.
</details>

<details>
<summary><b>How do I check which account a project uses?</b></summary>

Run `claude-account current` in that folder, or `/status` inside a Claude session.
</details>

## Uninstall

```bash
./uninstall.sh                 # app, wrapper, VS Code hook
rm -rf ~/.claude-accounts      # also delete the extra accounts (signs nothing out on the server)
```

## Contributing

Issues and pull requests are welcome. The whole app is [`app/main.swift`](app/main.swift); the CLI is [`bin/claude-account`](bin/claude-account).

```bash
app/build.sh                                         # build + install the app
~/Applications/Claude\ Accounts.app/Contents/MacOS/ClaudeAccounts \
  --snapshot out.png --window --page overview --demo # render a screen with demo data
```

Ideas: a Linux tray app, usage history charts, Windows support, Homebrew formula.

If claude-accounts saves you a `/logout` dance, a ⭐ helps others find it.

---

<sub>claude-accounts is an independent, community project. It is not affiliated with, endorsed by, or sponsored by Anthropic. Claude and Claude Code are trademarks of Anthropic, PBC.</sub>
