#!/bin/sh
# Makes the README's pictures and videos in dist/demo. Everything is drawn
# off-screen (see Demo.swift), so nothing from this Mac's screen is in them.
# Needs Google Chrome and ffmpeg.
set -eu
cd "$(dirname "$0")/.."
OUT="$PWD/dist/demo"; mkdir -p "$OUT"
CHROME="/Applications/Google Chrome.app/Contents/MacOS/Google Chrome"
# An invisible Chrome with a throwaway profile, without donation banners. It may
# not quit by itself.
shoot() {
    [ -s "$1" ] && return
    profile=$(mktemp -d)
    "$CHROME" --headless=new --user-data-dir="$profile" --no-first-run --mute-audio --hide-scrollbars \
        --host-resolver-rules="MAP meta.wikimedia.org 127.0.0.1" \
        --default-background-color=00000000 --window-size="$2" --force-device-scale-factor=2 \
        --virtual-time-budget=9000 --screenshot="$1" "$3" >/dev/null 2>&1 &
    pid=$!
    i=0; while kill -0 $pid 2>/dev/null && [ $i -lt 40 ]; do sleep 1; i=$((i + 1)); done
    kill $pid 2>/dev/null || true
    wait $pid 2>/dev/null || true
    rm -rf "$profile" 2>/dev/null || true
}
shoot "$OUT/page.png" 1120,2600 "https://en.wikipedia.org/wiki/Tawny_owl"
shoot "$OUT/download.png" 320,76 "file://$PWD/docs/download.svg"
cp docs/icon.png "$OUT/icon.png"
rm -f "$OUT"/*.done
swiftc -O -D DEMO -swift-version 5 -target "$(uname -m)-apple-macos13.0" Sources/Owlshade/*.swift scripts/Demo.swift -o "$OUT/demo"
export FFMPEG="$(command -v ffmpeg)"
for part in ${PARTS:-stills demo install}; do PART=$part "$OUT/demo" --ui-test "$OUT" & done
wait
for part in ${PARTS:-stills demo install}; do [ -f "$OUT/$part.done" ] || { echo "$part failed"; exit 1; }; done

# The README shows WebP, which plays by itself there; GitHub only offers the videos as downloads.
[ -z "${STEP:-}" ] || exit 0
command -v img2webp >/dev/null || { echo "img2webp is missing: brew install webp"; exit 1; }
for name in compare panel chalkboard pictures; do
    [ -s "$OUT/$name.png" ] && cwebp -quiet -q 86 -resize 1600 0 "$OUT/$name.png" -o "docs/$name.webp" &
done
for name in demo install; do (
    rm -rf "$OUT/$name-frames"; mkdir "$OUT/$name-frames"
    ffmpeg -loglevel error -i "$OUT/$name.mp4" -vf "fps=12,scale=1000:-1:flags=lanczos" "$OUT/$name-frames/%04d.png"
    img2webp -loop 0 -kmin 9 -kmax 60 -d 83 -lossy -q 62 -m 4 "$OUT/$name-frames"/*.png -o "docs/$name.webp" >/dev/null
    rm -rf "$OUT/$name-frames"
    cp "$OUT/$name.mp4" "docs/$name.mp4"
) & done
wait
