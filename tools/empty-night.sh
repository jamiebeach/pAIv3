#!/bin/sh
# The empty-night probe (bead v3-j2u.8 part 2; Gamma's restlessness test,
# operator approved 2026-11-21). Samples one agent's drives and moods every 30
# minutes from outside, read-only, so the agent is never prompted or told
# mid-night and nothing it does is changed. Each sample is one JSON line:
# the drives and moods as of then, and how many thoughts began in the last 30
# minutes. Afterwards, the agent's own thoughts and tool calls in the window
# are read from its record (peek thoughts), and the two are compared: do the
# drives move with events, or only with the clock?
#
#   tools/empty-night.sh <env-name> [hours]   e.g. tools/empty-night.sh dev-agent 9
#
# Deferring the agent's non-urgent errands for the night is separate and is
# done by hand, with their consent, before starting; this script changes nothing.
set -eu
export MSYS_NO_PATHCONV=1
cd "$(dirname "$0")/.."
env_name=${1:?name the env file, as in private/NAME.env}
hours=${2:-9}
. "./private/$env_name.env"
name=${PAI_DEV_NAME:?}; port=${PAI_DEV_PORT:-8090}
out="private/empty-night-$name-$(date -u +%Y%m%dT%H%MZ).jsonl"
samples=$((hours * 2))
echo "Sampling $name every 30 minutes, $samples times, into $out"
i=0
while [ "$i" -lt "$samples" ]; do
  line=$(docker exec "$name" curl -s -m 10 "http://127.0.0.1:$port/v1/dev/peek?what=affect" || echo '{"error":"unreachable"}')
  printf '%s\n' "$line" >> "$out"
  i=$((i + 1))
  [ "$i" -lt "$samples" ] && sleep 1800
done
echo "Done: $out"
