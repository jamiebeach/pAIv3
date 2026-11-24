#!/bin/sh
# The in-page browser targeting (src/browser/page-targets.js) under a real
# browser: headless Chromium or Edge loads tests/browser/page-targets-test.html
# and the checks it prints are read back. Exit 1 on any FAIL.
set -eu
cd "$(dirname "$0")/.."
browser=${BROWSER:-}
for b in chromium chromium-browser google-chrome "/c/Program Files (x86)/Microsoft/Edge/Application/msedge.exe"; do
  [ -n "$browser" ] && break
  command -v "$b" >/dev/null 2>&1 && browser=$b
done
[ -n "$browser" ] || { echo "no Chromium-family browser found; set BROWSER"; exit 2; }
page="$(pwd -W 2>/dev/null || pwd)/tests/browser/page-targets-test.html"
out=$("$browser" --headless=new --disable-gpu --no-sandbox --allow-file-access-from-files --virtual-time-budget=3000 --dump-dom "file:///${page#/}" 2>/dev/null | sed -n '/^RESULTS/,/^END/p; /RESULTS$/,/^END/p' | grep -E '^(ok|FAIL)' | sort -u)
echo "$out"
[ -n "$out" ] || { echo "no results read"; exit 1; }
! echo "$out" | grep -q '^FAIL'
