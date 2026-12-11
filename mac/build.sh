#!/bin/zsh
# Build Genesis.app into ./build. Usage: mac/build.sh [--open | --install | --package]
#   --open     run the freshly built copy (development)
#   --install  install it as /Applications/Genesis.app and run it under launchd (starts at login, relaunched after a crash)
#   --package  a self-contained app and build/Genesis.dmg for friends testing it: its own Node, the bundled engine, the
#              Agent SDK, uv, whisper-server and ffmpeg inside (scripts/build-tools.sh), the user's data in
#              ~/Library/Application Support/Genesis, the voice and speech models downloaded in setup. It thinks with
#              the user's own Claude Console account ("Sign in with Claude" in setup). Signed ad hoc unless
#              GENESIS_SIGN_ID names a "Developer ID Application" certificate: then it's signed for the hardened runtime
#              and, with GENESIS_NOTARY_PROFILE (a profile saved by `xcrun notarytool store-credentials`), notarized
#              and stapled, so it opens like any downloaded app. Ad hoc, friends open it once past Gatekeeper
#              ("How to open Genesis.txt" in the disk image).
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
APP="$ROOT/build/Genesis.app"
# This Mac's own build settings, if any (local/build.env, not in the public repo): e.g. GENESIS_BUNDLE_ID.
[[ -f "$ROOT/local/build.env" ]] && source "$ROOT/local/build.env"
# The app's identity. Keep it the same between builds: macOS ties its permissions (microphone, screen…) to it.
BUNDLE_ID="${GENESIS_BUNDLE_ID:-local.genesis.app}"
PACKAGE=false
if [[ "${1:-}" == "--package" ]]; then
  PACKAGE=true
  BUNDLE_ID="${GENESIS_PACKAGE_ID:-local.genesis.package}" # not this Mac's own identity; set yours in local/build.env
  APP="$ROOT/build/package/Genesis.app" # kept apart from the development copy in build/
fi
AGENT="$BUNDLE_ID.agent"

swift build -c release --package-path "$ROOT/mac" 2>&1 | grep -E "error|warning: unre|Compiling|Build complete" || true
BIN="$(swift build -c release --package-path "$ROOT/mac" --show-bin-path)/Genesis"
[[ -x "$BIN" ]] || { echo "build failed"; exit 1; }

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/Genesis"
[[ -f "$ROOT/mac/AppIcon.icns" ]] && cp "$ROOT/mac/AppIcon.icns" "$APP/Contents/Resources/"
cp "$ROOT/mac/Resources/"* "$APP/Contents/Resources/" # head.bin: the speaking face (scripts/bake-head.py)

# launchd job for "start at login" and "relaunch if it crashes" (registered by the app with SMAppService).
# KeepAlive/SuccessfulExit=false: a crash brings Genesis back; choosing Quit (a clean exit) doesn't.
mkdir -p "$APP/Contents/Library/LaunchAgents"
cat > "$APP/Contents/Library/LaunchAgents/$AGENT.plist" <<LAUNCHJOB
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>Label</key><string>$AGENT</string>
  <key>BundleProgram</key><string>Contents/MacOS/Genesis</string>
  <key>AssociatedBundleIdentifiers</key><array><string>$BUNDLE_ID</string></array>
  <key>RunAtLoad</key><true/>
  <key>KeepAlive</key><dict><key>SuccessfulExit</key><false/></dict>
  <key>ThrottleInterval</key><integer>10</integer>
  <key>ProcessType</key><string>Interactive</string>
  <key>LimitLoadToSessionType</key><string>Aqua</string>
</dict></plist>
LAUNCHJOB

cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleName</key><string>Genesis</string>
  <key>CFBundleDisplayName</key><string>Genesis</string>
  <key>CFBundleIdentifier</key><string>$BUNDLE_ID</string>
  <key>CFBundleExecutable</key><string>Genesis</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>2.0</string>
  <key>CFBundleVersion</key><string>1</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>LSMinimumSystemVersion</key><string>26.0</string>
  <key>LSUIElement</key><true/>
  <key>NSMicrophoneUsageDescription</key><string>Genesis listens for its name and keeps today's transcript on this Mac.</string>
  <key>NSCalendarsFullAccessUsageDescription</key><string>The Genesis bar shows what's next on your calendar and adds events you type.</string>
  <key>NSAppleEventsUsageDescription</key><string>The Genesis bar uses System Events and Finder for Mac controls like dark mode and emptying the Trash.</string>
  <key>NSSpeechRecognitionUsageDescription</key><string>Genesis transcribes speech on this Mac to hear commands and keep today's transcript.</string>
  <key>CFBundleURLTypes</key><array><dict>
    <key>CFBundleURLName</key><string>$BUNDLE_ID</string>
    <key>CFBundleURLSchemes</key><array><string>genesis</string></array>
  </dict></array>
$($PACKAGE || echo "  <key>GenesisRoot</key><string>$ROOT</string>")
</dict></plist>
PLIST

# --package: the engine and everything it runs with, inside the app (Contents/Resources/engine).
NODE_VERSION=24.22.3 # LTS
UV_VERSION=0.13.7
CACHE="$ROOT/build/cache"
fetch() { [[ -f "$2" ]] || { curl -fsSL "$1" -o "$2.part" && mv "$2.part" "$2"; }; }
stage_engine() {
  local E="$APP/Contents/Resources/engine"
  mkdir -p "$E/bin" "$E/dist" "$E/tts" "$E/models" "$CACHE"
  # The engine as one file (its packages stay outside: the SDK finds its Claude Code binary next to it).
  "$ROOT/node_modules/.bin/esbuild" "$ROOT/src/core.ts" --bundle --platform=node --format=esm --target=node24 \
    --packages=external --log-level=warning --outfile="$E/dist/core.js"
  cp "$ROOT/package.json" "$ROOT/package-lock.json" "$E/"
  (cd "$E" && npm ci --omit=dev --no-audit --no-fund --loglevel=error)
  # Node, checked against the published checksums.
  local node=node-v$NODE_VERSION-darwin-arm64
  fetch "https://nodejs.org/dist/v$NODE_VERSION/$node.tar.gz" "$CACHE/$node.tar.gz"
  fetch "https://nodejs.org/dist/v$NODE_VERSION/SHASUMS256.txt" "$CACHE/node-v$NODE_VERSION-SHASUMS256.txt"
  (cd "$CACHE" && grep " $node.tar.gz\$" "node-v$NODE_VERSION-SHASUMS256.txt" | shasum -a 256 -c - >/dev/null) || { echo "Node checksum mismatch"; exit 1; }
  tar -xzf "$CACHE/$node.tar.gz" -C "$CACHE" "$node/bin/node"
  cp "$CACHE/$node/bin/node" "$E/bin/node"
  # uv: fetches the voice's Python and packages on first launch.
  local uv=uv-aarch64-apple-darwin
  fetch "https://github.com/astral-sh/uv/releases/download/$UV_VERSION/$uv.tar.gz" "$CACHE/$uv-$UV_VERSION.tar.gz"
  fetch "https://github.com/astral-sh/uv/releases/download/$UV_VERSION/$uv.tar.gz.sha256" "$CACHE/$uv-$UV_VERSION.sha256"
  [[ "$(shasum -a 256 "$CACHE/$uv-$UV_VERSION.tar.gz" | cut -d' ' -f1)" == "$(cut -d' ' -f1 "$CACHE/$uv-$UV_VERSION.sha256")" ]] || { echo "uv checksum mismatch"; exit 1; }
  tar -xzf "$CACHE/$uv-$UV_VERSION.tar.gz" -C "$CACHE" "$uv/uv"
  cp "$CACHE/$uv/uv" "$E/bin/uv"
  # The voice server, its pinned packages, the voiceprint model, and the blank settings a new user starts from.
  cp "$ROOT/tts/server.py" "$ROOT/tts/requirements.txt" "$E/tts/"
  [[ -f "$ROOT/models/speaker-campplus-en.onnx" ]] || { echo "models/speaker-campplus-en.onnx is missing (see README)"; exit 1; }
  cp "$ROOT/models/speaker-campplus-en.onnx" "$E/models/"
  cp "$ROOT/genesis.config.example.json" "$E/"
  # Telegram voice notes: whisper-server and a small ffmpeg, built from pinned source (cached after the first time).
  "$ROOT/scripts/build-tools.sh" "$E/bin"
}

# Sign with a stable identity so macOS keeps the Documents and Microphone permissions across rebuilds.
# Ad-hoc signing ("-") looks like a brand-new app every build and re-triggers every permission prompt.
SIGN_ID="${GENESIS_SIGN_ID:-$(security find-identity -v -p codesigning | awk '/Apple Development/{print $2; exit}')}"
# The download is signed ad hoc unless a certificate is named.
$PACKAGE && SIGN_ID="${GENESIS_SIGN_ID:--}"
# A Developer ID certificate: everything is signed for the hardened runtime with a secure timestamp (notarization
# requires both), and the app asks for what the hardened runtime otherwise blocks.
DEVID=false
[[ "$SIGN_ID" != "-" ]] && security find-identity -v -p codesigning | grep -F "$SIGN_ID" | grep -q "Developer ID Application" && DEVID=true
HARDEN=()
$DEVID && HARDEN=(--options runtime --timestamp)
ENTITLEMENTS="$ROOT/build/Genesis.entitlements"
cat > "$ENTITLEMENTS" <<ENT
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>com.apple.security.device.audio-input</key><true/>
  <key>com.apple.security.automation.apple-events</key><true/>
  <key>com.apple.security.personal-information.calendars</key><true/>
</dict></plist>
ENT
if $PACKAGE; then
  stage_engine
  # Programs inside the engine that aren't signed already (Node and the Claude Code binary come signed by their makers;
  # with a Developer ID, anything not signed for the hardened runtime is re-signed so notarization accepts it).
  find "$APP/Contents/Resources/engine" -type f \( -perm -u+x -o -name "*.node" -o -name "*.dylib" \) | while read -r f; do
    file -b "$f" | grep -q Mach-O || continue
    if $DEVID; then
      codesign -dv "$f" 2>&1 | grep -q "flags=.*runtime" && codesign -dv "$f" 2>&1 | grep -q "Timestamp=" && continue
    else
      codesign -v "$f" 2>/dev/null && continue
    fi
    codesign --force "${HARDEN[@]}" --sign "${SIGN_ID:--}" "$f" >/dev/null
  done
fi
codesign --force "${HARDEN[@]}" --entitlements "$ENTITLEMENTS" --sign "${SIGN_ID:--}" --identifier $BUNDLE_ID "$APP" >/dev/null
echo "Signed with ${SIGN_ID:-ad-hoc}"
echo "Built $APP"
quit_genesis() {
  # A clean quit (exit 0), so launchd doesn't bring it straight back.
  osascript -e "tell application id \"$BUNDLE_ID\" to quit" >/dev/null 2>&1 || true
  for _ in {1..20}; do pgrep -x Genesis >/dev/null || break; sleep 0.25; done
  pkill -x Genesis 2>/dev/null || true
}

case "${1:-}" in
  --open)
    quit_genesis
    open "$APP"
    ;;
  --package)
    DMG="$ROOT/build/Genesis.dmg"
    STAGE="$(mktemp -d)"
    ditto "$APP" "$STAGE/Genesis.app"
    ln -s /Applications "$STAGE/Applications"
    $DEVID || cp "$ROOT/mac/How to open Genesis.txt" "$STAGE/" # only needed when it isn't notarized
    rm -f "$DMG"
    hdiutil create -quiet -volname Genesis -srcfolder "$STAGE" -format ULFO "$DMG"
    rm -rf "$STAGE"
    codesign --force "${HARDEN[@]}" --sign "${SIGN_ID:--}" "$DMG" >/dev/null
    if $DEVID && [[ -n "${GENESIS_NOTARY_PROFILE:-}" ]]; then
      echo "Sending it to Apple to notarize (a few minutes)…"
      xcrun notarytool submit "$DMG" --keychain-profile "$GENESIS_NOTARY_PROFILE" --wait | tee "$ROOT/build/notary.log"
      grep -q "status: Accepted" "$ROOT/build/notary.log" || { echo "Apple didn't accept it: xcrun notarytool log <id> --keychain-profile $GENESIS_NOTARY_PROFILE says why"; exit 1; }
      xcrun stapler staple "$DMG"
      spctl -a -t open --context context:primary-signature -v "$DMG"
      echo "Packaged $DMG ($(du -h "$DMG" | cut -f1)): signed with your Developer ID, notarized and stapled"
    elif $DEVID; then
      echo "Packaged $DMG ($(du -h "$DMG" | cut -f1)): signed with your Developer ID, not notarized (set GENESIS_NOTARY_PROFILE)"
    else
      echo "Packaged $DMG ($(du -h "$DMG" | cut -f1)): signed ad hoc for friends testing it, not notarized"
    fi
    ;;
  --install)
    quit_genesis
    rm -rf /Applications/Genesis.app
    ditto "$APP" /Applications/Genesis.app
    echo "Installed /Applications/Genesis.app"
    # Run it as the launchd job if it's registered already; otherwise open it and it registers itself.
    launchctl kickstart "gui/$(id -u)/$AGENT" 2>/dev/null || open /Applications/Genesis.app
    ;;
esac
true
