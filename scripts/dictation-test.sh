#!/bin/zsh
# Dictation (hold Control): the words go where you're typing, the clipboard comes back, a quick tap or a Control
# shortcut doesn't dictate, and no modifier is left held. Uses the running Genesis app.
#
# The Mac speaks the test sentence out loud, so echo cancellation (which removes the Mac's own sound from the mic)
# is switched off for the test and always switched back on after. Opens a throwaway Terminal window; closes it after.
set -e
cd "$(dirname "$0")/.."
[ -f local/build.env ] && source local/build.env
AGENT="${GENESIS_BUNDLE_ID:-local.genesis.app}.agent"
W=$(mktemp -d)
CONFIG=genesis.config.json
cp $CONFIG $W/config.json
restore() {
  cp $W/config.json $CONFIG
  launchctl kickstart -k gui/$(id -u)/$AGENT
  pkill -f "$W/recorder.command" || true
  osascript -e 'tell application "System Events" to tell process "Terminal" to click button 1 of (first window whose title contains "Genesis dictation test")' >/dev/null 2>&1 || true
  rm -rf $W
}
trap restore EXIT

# Helpers: the type_into driver (to give the window the keyboard), Control presses, and a modifier check.
mkdir -p $W/T.app/Contents/MacOS
swiftc -parse-as-library -o $W/T.app/Contents/MacOS/T scripts/type-into.swift mac/Sources/Genesis/Elements.swift mac/Sources/Genesis/Hands.swift
T=$W/T.app/Contents/MacOS/T
cat > $W/ctrl.swift <<'EOF'
import AppKit
func post(_ code: CGKeyCode, _ down: Bool, _ flags: CGEventFlags) {
    let e = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: down)!
    e.flags = flags
    e.post(tap: .cghidEventTap)
    usleep(30_000)
}
let a = CommandLine.arguments
switch a[1] {
case "down": post(59, true, .maskControl)
case "up": post(59, false, [])
case "tap": post(59, true, .maskControl); usleep(60_000); post(59, false, [])
case "a": post(0, true, .maskControl); post(0, false, .maskControl)
case "held": print(CGEventSource.flagsState(.hidSystemState).intersection([.maskControl, .maskCommand, .maskShift, .maskAlternate]).isEmpty ? "none" : "STUCK")
default: break
}
usleep(200_000)
EOF
swiftc -o $W/ctrl $W/ctrl.swift
C=$W/ctrl

# Echo cancellation off for the test, so the mic hears the Mac's own voice.
python3 - <<'EOF'
import json
c = json.load(open("genesis.config.json")); c["voice"]["echoCancellation"] = False
open("genesis.config.json", "w").write(json.dumps(c, indent=2, sort_keys=True, ensure_ascii=False) + "\n")
EOF
launchctl kickstart -k gui/$(id -u)/$AGENT
for i in $(seq 1 40); do sleep 1; tail -1 data/ear.log 2>/dev/null | grep -q "audio:" && break; done
sleep 2

{
  echo '#!/bin/zsh'
  echo "printf '\\e]0;Genesis dictation test\\a'"
  echo 'echo "Genesis dictation test: safe to close."'
  echo 'cat > /dev/null'
} > $W/recorder.command
chmod +x $W/recorder.command
open -a Terminal $W/recorder.command
sleep 2.5
line() { $T read Terminal "Genesis dictation test" | grep -v "^\s*$" | tail -1; }
fails=0
check() { if [[ "$2" == "$3" ]]; then echo "PASS  $1"; else echo "FAIL  $1  (got: $2)"; fails=$((fails+1)); fi; }

$T focus "Genesis dictation test" >/dev/null
printf 'CLIPBOARD-BEFORE' | pbcopy
$C down; sleep 0.8; say "Let us meet on Thursday at three to review the launch plan."; sleep 1.2; $C up; sleep 3
# Claude tidies it (clean-up on), so allow its small rewordings ("Let's", "3 PM"); the words must still be the ones said.
got=$(line)
check "hold Control and talk: the tidied words land at the cursor" "$([[ "$got" =~ "^Let('s| us) meet on Thursday at 3(:00)?( ?[Pp]\.?[Mm]\.?)? to review the launch plan\.$" ]] && echo ok || echo "$got")" "ok"
check "the clipboard comes back" "$(pbpaste)" "CLIPBOARD-BEFORE"
check "no modifier left held" "$($C held)" "none"
before=$(line)
$T focus "Genesis dictation test" >/dev/null
$C tap; sleep 2
check "a quick tap on Control does nothing" "$(line)" "$before"
$C down; sleep 0.6; say "this should not be typed" & sleep 0.8; $C a; $C up; wait; sleep 2
after=$(line)
check "Control+A while talking: the shortcut goes through, nothing is dictated" "$([[ "$after" == *"^A" && "$after" != *"typed"* ]] && echo ok || echo "$after")" "ok"
check "still no modifier left held" "$($C held)" "none"
[[ $fails == 0 ]] && echo "\nall passed" || { echo "\n$fails FAILED"; exit 1; }
