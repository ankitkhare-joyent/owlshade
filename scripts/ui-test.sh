#!/bin/sh
# Runs entirely off-screen; see UITest.swift.
set -eu
BIN="$1"; OUT="$2"
rm -rf "$OUT"; mkdir -p "$OUT"
"$BIN" --ui-test "$OUT" >/dev/null 2>&1 &
PID=$!
for _ in $(seq 60); do [ -f "$OUT/result.txt" ] && break; kill -0 $PID 2>/dev/null || break; sleep 1; done
kill $PID 2>/dev/null || true
[ -f "$OUT/result.txt" ] || { cat "$OUT/progress.txt" 2>/dev/null || true; echo "UI test did not finish"; exit 1; }
cat "$OUT/result.txt"; echo
grep -q '^PASSED$' "$OUT/result.txt"
