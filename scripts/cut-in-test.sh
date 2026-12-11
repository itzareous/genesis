#!/bin/zsh
# Cutting in without the name while Genesis talks: your voice (3+ words) stops it and becomes the next request;
# someone else's voice and "yeah, yeah" don't. Uses the running Genesis app and your voiceprint.
#   scripts/cut-in-test.sh you.wav other.wav yeah.wav
# you.wav: a few seconds of you talking; other.wav: someone else talking; yeah.wav: "yeah, yeah".
# The Mac plays the clips out loud over Genesis, so echo cancellation (which removes the Mac's own sound from the mic)
# is switched off for the test and always switched back on after; Genesis's own voice is silenced meanwhile, as echo
# cancellation would remove it from the mic.
set -e
cd "$(dirname "$0")/.."
[ -f local/build.env ] && source local/build.env
AGENT="${GENESIS_BUNDLE_ID:-local.genesis.app}.agent"
YOU=$1 OTHER=$2 YEAH=$3
W=$(mktemp -d)
CONFIG=genesis.config.json
LOG=data/ear.log
cp $CONFIG $W/config.json
restore() {
  open "genesis://stop"
  cp $W/config.json $CONFIG
  launchctl kickstart -k gui/$(id -u)/$AGENT
  rm -rf $W
}
trap restore EXIT
python3 - <<'PY'
import json
p = "genesis.config.json"
c = json.load(open(p))
c.setdefault("voice", {})["echoCancellation"] = False
open(p, "w").write(json.dumps(c, indent=2, sort_keys=True, ensure_ascii=False) + "\n")
PY
launchctl kickstart -k gui/$(id -u)/$AGENT
for i in {1..30}; do grep -q "listening (en" $LOG 2>/dev/null && break; sleep 1; done
sleep 4
# Genesis "speaks" silently, so the mic hears the clip over it as echo cancellation would leave it (restart restores).
open "genesis://test/voice-volume?v=0"
sleep 1
fails=0
check() { if eval "$2"; then echo "PASS  $1"; else echo "FAIL  $1"; fails=$((fails+1)); fi; }
# Genesis starts a long spoken answer; wait until its voice is playing.
speak() {
  open "genesis://say?q=$(python3 -c 'import urllib.parse;print(urllib.parse.quote("Explain in about eight sentences how bicycle gears work."))')"
  for i in {1..30}; do tail -n +$1 $LOG | grep -q "other audio down" && break; sleep 0.5; done
  sleep 2
}
scene() { # name clip expect(cut|other|yeah)
  local start=$(wc -l < $LOG | tr -d ' ')
  echo "== $1"
  speak $start
  afplay $2
  sleep 6
  local seen=$(tail -n +$start $LOG)
  print -r -- "$seen" | grep -E "cut-in|command “|barge" | cut -c1-140
  case $3 in
    cut)
      check "your voice stopped Genesis" "print -r -- \$seen | grep -q 'cut-in at'"
      check "…and what you said became the request" "print -r -- \$seen | grep -E 'command “' | grep -qiE 'mac'" ;;
    other)
      check "the other voice was heard and checked: not you" "print -r -- \$seen | grep -q 'cut-in check.*not cutting in'"
      check "Genesis kept talking" "! print -r -- \$seen | grep -q 'cut-in at'" ;;
    yeah)
      check "“yeah, yeah” was heard" "print -r -- \$seen | grep -qi '~ yeah'"
      check "…without even a voiceprint check" "! print -r -- \$seen | grep -q 'cut-in check'"
      check "Genesis kept talking" "! print -r -- \$seen | grep -q 'cut-in at'" ;;
  esac
  open "genesis://stop"
  sleep 4
}
scene "you, over Genesis" $YOU cut
scene "someone else, over Genesis" $OTHER other
scene "“yeah, yeah”, over Genesis" $YEAH yeah
echo
[ $fails -eq 0 ] && echo "all passed" || echo "$fails FAILED"
