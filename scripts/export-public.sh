#!/bin/zsh
# Make the public copy of Genesis: the tracked code without anyone's personal settings, data or add-ons, and with no
# git history. It only writes a folder: it never creates, commits to or pushes any repository.
#   scripts/export-public.sh <empty folder>
#
# Left out: genesis.config.json (your settings), local/ (your build ID, watchers, scripts and this term list), data/
# (never tracked), and the private README. Put in: README.public.md as README.md, .gitignore.public as .gitignore.
# Then it scans the copy and fails if it finds any term from local/personal-terms.txt (one per line, whole words,
# any case), a /Users/… path, or an IP address.
set -e
cd "$(dirname "$0")/.."
OUT=$1
[ -n "$OUT" ] || { echo "usage: scripts/export-public.sh <empty folder>"; exit 2; }
mkdir -p "$OUT"
[ -z "$(ls -A "$OUT")" ] || { echo "$OUT isn't empty"; exit 2; }
OUT=$(cd "$OUT" && pwd)

# Tracked files only (so nothing ignored or half-made slips in), minus the personal ones.
git ls-files -z | while IFS= read -r -d '' f; do
  case "$f" in
    genesis.config.json|local/*|README.md|README.public.md|.gitignore|.gitignore.public) continue ;;
  esac
  [ -e "$f" ] || continue
  mkdir -p "$OUT/$(dirname "$f")"
  cp -p "$f" "$OUT/$f"
done
cp README.public.md "$OUT/README.md"
cp .gitignore.public "$OUT/.gitignore"
echo "Copied $(cd "$OUT" && find . -type f | wc -l | tr -d ' ') files to $OUT"

# The scan.
TERMS=local/personal-terms.txt
python3 - "$OUT" "$TERMS" <<'PY'
import os, re, sys
out, terms_file = sys.argv[1], sys.argv[2]
terms = []
if os.path.exists(terms_file):
    terms = [t.strip() for t in open(terms_file, encoding="utf8") if t.strip() and not t.startswith("#")]
else:
    print(f"(no {terms_file}: scanning for paths and IPs only)")
checks = [(t, re.compile(r"(?<![\w])" + re.escape(t) + r"(?![\w])", re.I)) for t in terms]
checks += [("a /Users/ path", re.compile(r"/Users/(?!<)[\w.-]+")),
           ("an IP address", re.compile(r"(?<![\w.])(?!127\.0\.0\.1)(?!0\.0\.0\.0)\d{1,3}\.\d{1,3}\.\d{1,3}\.\d{1,3}(?![\w.])"))]
found = 0
for root, _, files in os.walk(out):
    for name in files:
        path = os.path.join(root, name)
        try:
            text = open(path, encoding="utf8").read()
        except (UnicodeDecodeError, OSError):
            continue  # binary (e.g. mac/Resources/head.bin)
        for n, line in enumerate(text.splitlines(), 1):
            for label, rx in checks:
                if rx.search(line):
                    found += 1
                    print(f"  {os.path.relpath(path, out)}:{n}: {label}: {line.strip()[:140]}")
for f in ["genesis.config.json", "data", "local"]:
    if os.path.exists(os.path.join(out, f)):
        found += 1
        print(f"  {f} is in the copy")
if found:
    print(f"FAILED: {found} personal item(s) in the public copy")
    sys.exit(1)
print(f"Scan clean: no personal terms ({len(terms)} checked), no /Users/ paths, no IP addresses, no settings or data.")
PY
