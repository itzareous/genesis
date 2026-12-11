#!/bin/zsh
# type_into: types into the named window even with another app in front, never sends half a prompt, and says
# "not sent" (without pressing Return) when the words don't show up. Opens two throwaway Terminal windows and a
# blank TextEdit document as a decoy (anything typed in the wrong place lands there); closes them after.
set -e
cd "$(dirname "$0")/.."
W=$(mktemp -d)
mkdir -p $W/T.app/Contents/MacOS
swiftc -parse-as-library -o $W/T.app/Contents/MacOS/T scripts/type-into.swift mac/Sources/Genesis/Elements.swift mac/Sources/Genesis/Hands.swift
T=$W/T.app/Contents/MacOS/T
for name in test silent; do
  {
    echo '#!/bin/zsh'
    echo "printf '\\e]0;Genesis typing $name\\a'"
    [[ $name == silent ]] && echo 'stty -echo'
    echo "while IFS= read -r line; do print -r -- \"\$line\" >> $W/got-$name.txt; done"
  } > $W/$name.command
  chmod +x $W/$name.command
  open -a Terminal $W/$name.command
  sleep 2
done
: > $W/decoy.txt
fails=0
check() { if [[ "$2" == "$3" ]]; then echo "PASS  $1"; else echo "FAIL  $1  (got: $2)"; fails=$((fails+1)); fi; }
case_() { open -a TextEdit $W/decoy.txt; sleep 1.5; $T new "$1" "$2"; sleep 1; }
check "a prompt, with another app in front" "$(case_ 'Genesis typing test' 'probe: rank it (with reasons) — please.')" OK
check "a prompt with line breaks" "$(case_ 'Genesis typing test' $'line one\nline two\n\nline three')" OK
check "a short reply" "$(case_ 'Genesis typing test' ok)" OK
check "words that don't show up: not sent" "$(case_ 'Genesis typing silent' 'should not be sent')" "I typed it, but it didn't show up in that window, so I didn't press Return: it wasn't sent"
check "a window that isn't open" "$($T new 'No such window' x)" "NO WINDOW"
check "the window got each prompt, line breaks as spaces" "$(cat $W/got-test.txt | tr '\n' '|')" "probe: rank it (with reasons) — please.|line one line two line three|ok|"
check "nothing was sent in the silent window" "$(cat $W/got-silent.txt 2>/dev/null)" ""
check "nothing landed in the app in front" "$($T read TextEdit | grep -c probe || true)" "0"
pkill -f "$W/test.command" || true; pkill -f "$W/silent.command" || true; sleep 1
for t in "Genesis typing test" "Genesis typing silent"; do
  osascript -e "tell application \"System Events\" to tell process \"Terminal\" to click button 1 of (first window whose title contains \"$t\")" >/dev/null 2>&1 || true
done
osascript -e 'tell application "TextEdit" to quit saving no' >/dev/null 2>&1 || true
rm -rf $W
[[ $fails == 0 ]] && echo "\nall passed" || { echo "\n$fails FAILED"; exit 1; }
