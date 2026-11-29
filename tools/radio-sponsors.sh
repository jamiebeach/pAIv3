#!/bin/sh
# Copy the operator's sponsor segments to the shared room (src/api/room-radio.lisp).
# Write them in private/room-radio-sponsors.txt: the sponsor's name on one line,
# the read below it, and a line of --- between segments. The room reads the
# file fresh at each bulletin, so no restart is needed.
set -eu
export MSYS_NO_PATHCONV=1
cd "$(dirname "$0")/.."
src=private/room-radio-sponsors.txt
[ -f "$src" ] || { echo "No $src yet."; exit 1; }
docker cp "$src" pai-room:/home/pai/radio-sponsors.txt
docker exec -u 0 pai-room chmod 644 /home/pai/radio-sponsors.txt
n=$(grep -c '^---' "$src" || true)
echo "Copied to the shared room: $((n + 1)) segment(s), separated by ---."
