#!/bin/sh
# The replay bench (bead v3-j2u.5) for one agent, on a copy of its
# stores in a throwaway container: the live agent is never stopped or locked.
#   tools/replay-bench.sh <env-name> [cases] [samples] [go]   e.g. tools/replay-bench.sh agent-dev 4 2   (estimate only; add go to spend)
set -eu
export MSYS_NO_PATHCONV=1
cd "$(dirname "$0")/.."
env_name=${1:?name the env file, as in private/NAME.env}
cases=${2:-4}; samples=${3:-2}; go=${4:-}
. "./private/$env_name.env"
volume=${PAI_DEV_VOLUME:?}; dir=${PAI_DEV_DIR:-/home/pai/agent}
name=$(basename "$dir")
agent_mount=""                                   # Beta and Alpha keep their key file under /agent
case "${PAI_DEV_ARGS:-}" in *":/agent"*) agent_mount="-v $volume:/agent:ro" ;; esac
docker run --rm -i -e HOME=/home/pai -e XDG_CACHE_HOME=/tmp/cache -e CASES="$cases" -e SAMPLES="$samples" -e GO="$go" -e ARMS="${ARMS:-}" -e COPY="/tmp/$name/" -w /home/pai \
  -v "$volume:/home/pai:ro" -v "$(pwd -W 2>/dev/null || pwd):/repo:ro" $agent_mount pai-v3-dev:local sh -c "cat > /tmp/run.lisp && cp -r $dir /tmp/$name && rm -f /tmp/$name/runtime.lock* && sbcl --dynamic-space-size 1024 --noinform --non-interactive --load /opt/quicklisp/setup.lisp --load /tmp/run.lisp" <<'LISP' 2>&1 | grep -v '^;'
(push #p"/repo/" asdf:*central-registry*)          ; this repo's code, not the agent's deployed copy
(handler-bind ((warning #'muffle-warning)) (ql:quickload "pai-v3-maintenance" :silent t))
(let ((h (pai-v3.host::open-agent (uiop:getenv "COPY"))))
  (unwind-protect
       (pai-v3.maintenance:replay-bench (pai-v3.host::agent-handle-kernel h) :cases (parse-integer (uiop:getenv "CASES")) :samples (parse-integer (uiop:getenv "SAMPLES")) :go (equal (uiop:getenv "GO") "go") :arms (if (equal (uiop:getenv "ARMS") "alarm") pai-v3.maintenance::*bench-alarm-arms* pai-v3.maintenance::*bench-arms*))
    (pai-v3.host::close-agent h)))
(terpri)
LISP
