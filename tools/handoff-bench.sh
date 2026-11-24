#!/bin/sh
# Carried-commitment hand-off bench (bead v3-j2u.8; functional continuity only)
# for one agent, on a copy of its stores in a throwaway container: the live
# agent is never stopped or locked, and zero model calls are made.
#
#   tools/handoff-bench.sh <env-name> [since-ISO] [gap-minutes]
#   e.g. tools/handoff-bench.sh agent-dev 2026-11-15T00:00:00Z 60
set -eu
export MSYS_NO_PATHCONV=1
cd "$(dirname "$0")/.."
env_name=${1:?name the env file, as in private/NAME.env}
since=${2:-}
gap_min=${3:-60}
. "./private/$env_name.env"
volume=${PAI_DEV_VOLUME:?}; dir=${PAI_DEV_DIR:-/home/pai/agent}
name=$(basename "$dir")
agent_mount=""                                   # Beta and Alpha keep their key file under /agent
case "${PAI_DEV_ARGS:-}" in *":/agent"*) agent_mount="-v $volume:/agent:ro" ;; esac
docker run --rm -i -e HOME=/home/pai -e XDG_CACHE_HOME=/tmp/cache -e SINCE="$since" -e GAP_MIN="$gap_min" -e COPY="/tmp/$name/" -w /home/pai \
  -v "$volume:/home/pai:ro" -v "$(pwd -W 2>/dev/null || pwd):/repo:ro" $agent_mount pai-v3-dev:local sh -c "cat > /tmp/run.lisp && cp -r $dir /tmp/$name && rm -f /tmp/$name/runtime.lock* && sbcl --dynamic-space-size 1024 --noinform --non-interactive --load /opt/quicklisp/setup.lisp --load /tmp/run.lisp" <<'LISP' 2>&1 | grep -v '^;'
(push #p"/repo/" asdf:*central-registry*)
(handler-bind ((warning #'muffle-warning)) (ql:quickload "pai-v3-maintenance" :silent t))
(let ((h (pai-v3.host::open-agent (uiop:getenv "COPY"))))
  (unwind-protect
       (princ (pai-v3.maintenance:handoff-bench-text
               (pai-v3.maintenance:handoff-bench-report
                (pai-v3.host::agent-handle-kernel h)
                :since (or (uiop:getenv "SINCE") "")
                :gap-minutes (parse-integer (or (uiop:getenv "GAP_MIN") "60")))))
    (pai-v3.host::close-agent h)))
(terpri)
LISP
