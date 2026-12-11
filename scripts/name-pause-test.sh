#!/bin/zsh
# After just the name, Genesis waits for the rest: "Genesis." … a 2 s pause … "What's seven times six?" is one request
# (it used to answer "I'm listening" after 1 s, over the question), and the name on its own gets "I'm listening" after
# about 4 s. Uses the running Genesis app; the Mac speaks out loud, so echo cancellation (which removes the Mac's own
# sound from the mic) is switched off for the test and always switched back on after.
set -e
cd "$(dirname "$0")/.."
[ -f local/build.env ] && source local/build.env
AGENT="${GENESIS_BUNDLE_ID:-local.genesis.app}.agent"
W=$(mktemp -d)
CONFIG=genesis.config.json
LOG=data/ear.log
cp $CONFIG $W/config.json
restore() {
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
fails=0
check() { if eval "$2"; then echo "PASS  $1"; else echo "FAIL  $1"; fails=$((fails+1)); fi; }

echo "== 1: name, a 2 s pause, then the question"
start=$(wc -l < $LOG | tr -d ' ')
say -v Samantha "Genesis."
sleep 2
say -v Samantha "What's seven times six? Just the number."
for i in {1..20}; do tail -n +$start $LOG | grep -q 'command “' && break; sleep 1; done
sleep 1
tail -n +$start $LOG | grep -E 'attention|command “' | cut -c1-120
check "no “I'm listening” in the pause (no empty command)" "! tail -n +$start $LOG | grep -q 'command “”'"
check "the question arrived as the request" "tail -n +$start $LOG | grep -qiE 'command “[^”]*(seven|7)[^”]*(six|6)'"
sleep 8 # let it answer

echo "== 2: just the name"
start=$(wc -l < $LOG | tr -d ' ')
say -v Samantha "Genesis."
said=$(date +%s)
for i in {1..12}; do tail -n +$start $LOG | grep -q 'command “”' && break; sleep 1; done
waited=$(( $(date +%s) - said ))
tail -n +$start $LOG | grep -E 'attention|command “' | cut -c1-120
check "the name alone still gets an answer" "tail -n +$start $LOG | grep -q 'command “”'"
check "…after about 4 s, not 1 s (took ${waited} s)" "[ $waited -ge 4 ] && [ $waited -le 8 ]"
sleep 4
echo
[ $fails -eq 0 ] && echo "all passed" || echo "$fails FAILED"
