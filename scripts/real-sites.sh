#!/bin/sh
# Loads real websites in an invisible Chrome with throwaway profiles, then
# audits how Owlshade draws each one. Pages are kept, so later runs only repeat
# the audit; delete the folder to load them again.
#   real-sites.sh <Owlshade binary> <folder> [site list]
set -eu
export BIN="$1" OUT="$2"
LIST="${3:-$(dirname "$0")/top-sites.txt}"
mkdir -p "$OUT"
cat > "$OUT/.load.sh" <<'LOAD'
url="$1"
name=$(echo "$url" | sed -E 's|https?://(www\.)?||; s|[/?].*||')
[ -s "$OUT/$name.png" ] && exit 0
profile=$(mktemp -d)
"/Applications/Google Chrome.app/Contents/MacOS/Google Chrome" --headless=new --user-data-dir="$profile" \
    --no-first-run --mute-audio --hide-scrollbars --window-size=1280,800 --force-device-scale-factor=2 \
    --virtual-time-budget=9000 --timeout=20000 --screenshot="$OUT/$name.png" "$url" >/dev/null 2>&1 &
pid=$!
i=0
while kill -0 $pid 2>/dev/null && [ $i -lt 30 ]; do sleep 1; i=$((i + 1)); done
kill $pid 2>/dev/null || true
wait $pid 2>/dev/null || true
rm -rf "$profile" 2>/dev/null || true
LOAD
grep -v '^#' "$LIST" | nice -n 15 xargs -P 4 -n 1 sh "$OUT/.load.sh"
[ -n "${LOAD_ONLY:-}" ] || "$BIN" --audit "$OUT"
