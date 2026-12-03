#!/bin/sh
# Model comparison for one agent (the operator, 2026-12-02), on a copy of its
# stores in a throwaway container: the live agent is never stopped or locked.
# Captured requests that went to MODEL are sent unchanged to TARGET at URL;
# each original answer and the new one are appended to private/model-compare/OUT.
#   tools/model-compare.sh <env-name> <model> <url> <target-model> <key-file|secret:NAME> <out> [cases] [origins]
# secret:NAME uses the agent's own stored secret, filled in by the egress guard
# for the host it is bound to. origins: comma-separated thought origins
# (introspection,reflection) to take only calls those thoughts made.
set -eu
export MSYS_NO_PATHCONV=1
cd "$(dirname "$0")/.."
env_name=${1:?env file name}; model=${2:?model as captured}; url=${3:?base url}; target=${4:?target model}
key_arg=${5:?key file or secret:NAME}; out=${6:?output file name}; cases=${7:-15}; origins=${8:-}
case "$key_arg" in secret:*) key=""; secret=${key_arg#secret:} ;; *) key=$(cat "$key_arg"); secret="" ;; esac
. "./private/$env_name.env"
volume=${PAI_DEV_VOLUME:?}; dir=${PAI_DEV_DIR:-/home/pai/agent}
name=$(basename "$dir")
agent_mount=""
case "${PAI_DEV_ARGS:-}" in *":/agent"*) agent_mount="-v $volume:/agent:ro" ;; esac
mkdir -p private/model-compare
docker run --rm -i -e HOME=/home/pai -e XDG_CACHE_HOME=/tmp/cache -e COPY="/tmp/$name/" \
  -e MODEL="$model" -e URL="$url" -e TARGET="$target" -e KEY="$key" -e SECRET="$secret" -e CASES="$cases" \
  -e ORIGINS="$origins" -e OUT="/out/$out" \
  -w /home/pai -v "$volume:/home/pai:ro" -v "$(pwd -W 2>/dev/null || pwd):/repo:ro" \
  -v "$(pwd -W 2>/dev/null || pwd)/private/model-compare:/out" $agent_mount pai-v3-dev:local \
  sh -c "cat > /tmp/run.lisp && cp -r $dir /tmp/$name && rm -f /tmp/$name/runtime.lock* && sbcl --dynamic-space-size 1024 --noinform --non-interactive --load /opt/quicklisp/setup.lisp --load /tmp/run.lisp" <<'LISP' 2>&1 | grep -v '^;'
(push #p"/repo/" asdf:*central-registry*)
(handler-bind ((warning #'muffle-warning)) (ql:quickload "pai-v3-maintenance" :silent t))
(let ((h (pai-v3.host::open-agent (uiop:getenv "COPY")))
      (blank (lambda (v) (and v (plusp (length v)) v))))
  (unwind-protect
       (pai-v3.maintenance:model-compare (pai-v3.host::agent-handle-kernel h)
                                         :model (uiop:getenv "MODEL") :base-url (uiop:getenv "URL")
                                         :target-model (uiop:getenv "TARGET")
                                         :key (funcall blank (uiop:getenv "KEY"))
                                         :secret (funcall blank (uiop:getenv "SECRET"))
                                         :origins (let ((o (funcall blank (uiop:getenv "ORIGINS")))) (and o (uiop:split-string o :separator ",")))
                                         :cases (parse-integer (uiop:getenv "CASES")) :out-file (uiop:getenv "OUT"))
    (pai-v3.host::close-agent h)))
(terpri)
LISP
