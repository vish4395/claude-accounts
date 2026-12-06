#!/bin/bash
# Builds "Claude Accounts.app" and installs it to ~/Applications.
set -euo pipefail
cd "$(dirname "$0")"
APP="build/Claude Accounts.app"
rm -rf build && mkdir -p "$APP/Contents/MacOS"

MIN_MACOS=13.0   # oldest macOS the app runs on (also stated in the README)

# The macOS 27 SDK turns SwiftUI's @State into a macro whose plugin (SwiftUIMacros)
# ships only with full Xcode. With just the Command Line Tools, build against the
# newest installed SDK that still declares @State as a plain property wrapper.
SDK_ARGS=()
iface() { echo "$1/System/Library/Frameworks/SwiftUICore.framework/Modules/SwiftUICore.swiftmodule/arm64e-apple-macos.swiftinterface"; }
CUR="$(xcrun --sdk macosx --show-sdk-path 2>/dev/null || true)"
DEV="$(xcode-select -p 2>/dev/null || true)"
if [ -n "$CUR" ] && grep -q 'macro State()' "$(iface "$CUR")" 2>/dev/null &&
   ! find "$DEV" -path '*host/plugins*' -iname '*SwiftUIMacros*' 2>/dev/null | grep -q .; then
  for sdk in $(ls -d "$(dirname "$CUR")"/MacOSX[0-9]*.sdk 2>/dev/null | sort -rV); do
    f="$(iface "$sdk")"
    if [ -f "$f" ] && ! grep -q 'macro State()' "$f"; then SDK_ARGS=(-sdk "$sdk"); echo "Using ${sdk##*/} (SwiftUI macro plugin not installed)"; break; fi
  done
  [ ${#SDK_ARGS[@]} -gt 0 ] || { echo "This SDK needs full Xcode to build the app. Install Xcode, or use ./install.sh --no-app" >&2; exit 1; }
fi

# Universal binary, so the same app runs on Apple silicon and Intel Macs.
# This Mac's architecture must build; the other one is skipped with a warning if it can't.
HOST="$(uname -m)"; [ "$HOST" = arm64 ] && OTHER=x86_64 || OTHER=arm64
compile() { swiftc -O -parse-as-library -swift-version 5 ${SDK_ARGS[@]+"${SDK_ARGS[@]}"} -target "$1-apple-macosx$MIN_MACOS" main.swift -o "build/ClaudeAccounts-$1"; }
compile "$HOST"
SLICES=("build/ClaudeAccounts-$HOST")
if compile "$OTHER" 2>/dev/null; then SLICES+=("build/ClaudeAccounts-$OTHER"); else echo "Note: built for $HOST only (the $OTHER build failed)"; fi
lipo -create "${SLICES[@]}" -output "$APP/Contents/MacOS/ClaudeAccounts"
cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleName</key><string>Claude Accounts</string>
  <key>CFBundleIdentifier</key><string>io.github.vish4395.claude-accounts</string>
  <key>CFBundleExecutable</key><string>ClaudeAccounts</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>1.0</string>
  <key>CFBundleVersion</key><string>1</string>
  <key>LSMinimumSystemVersion</key><string>$MIN_MACOS</string>
  <key>LSUIElement</key><true/>
  <key>CFBundleIconFile</key><string>AppIcon</string>
</dict></plist>
PLIST
# App icon
ICONSET=build/AppIcon.iconset; mkdir -p "$ICONSET" "$APP/Contents/Resources"
swift icon.swift build/icon-1024.png
for s in 16 32 128 256 512; do
  sips -z $s $s build/icon-1024.png --out "$ICONSET/icon_${s}x${s}.png" >/dev/null
  sips -z $((s*2)) $((s*2)) build/icon-1024.png --out "$ICONSET/icon_${s}x${s}@2x.png" >/dev/null
done
iconutil -c icns "$ICONSET" -o "$APP/Contents/Resources/AppIcon.icns"

# Login item: starts only the menu bar widget (--background)
mkdir -p "$APP/Contents/Library/LaunchAgents"
cat > "$APP/Contents/Library/LaunchAgents/io.github.vish4395.claude-accounts.login.plist" <<AGENT
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>Label</key><string>io.github.vish4395.claude-accounts.login</string>
  <key>BundleProgram</key><string>Contents/MacOS/ClaudeAccounts</string>
  <key>ProgramArguments</key><array><string>Contents/MacOS/ClaudeAccounts</string><string>--background</string></array>
  <key>RunAtLoad</key><true/>
  <key>LimitLoadToSessionType</key><string>Aqua</string>
  <key>ProcessType</key><string>Interactive</string>
</dict></plist>
AGENT

codesign --force --sign - "$APP"
mkdir -p ~/Applications
pkill -x ClaudeAccounts 2>/dev/null || true
rm -rf ~/Applications/"Claude Accounts.app" && cp -R "$APP" ~/Applications/
echo "Installed ~/Applications/Claude Accounts.app"
