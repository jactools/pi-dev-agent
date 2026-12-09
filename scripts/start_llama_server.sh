#!/usr/bin/env bash
set -euo pipefail

# Optional usage pattern:
#   source scripts/llama-server.profile.large-context.env && scripts/start_llama_server.sh
#   source scripts/llama-server.profile.q8-coding.env && scripts/start_llama_server.sh

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
LLAMA_PROFILE_FILE="$SCRIPT_DIR/llama-server.profile.qwen4.env"

if [[ ! -f "$LLAMA_PROFILE_FILE" ]]; then
  echo "Preset file not found: $LLAMA_PROFILE_FILE" >&2
  exit 1
fi

# shellcheck disable=SC1090
echo "Using $LLAMA_PROFILE_FILE"
source "$LLAMA_PROFILE_FILE"

LLAMA_SERVER_BIN="${LLAMA_CPP_ROOT}/build/bin/llama-server"

ROCM_ROOT="${ROCM_ROOT:-}"
if [[ -z "$ROCM_ROOT" ]]; then
  for rocm_candidate in /opt/rocm /opt/rocm-*; do
    if [[ -f "$rocm_candidate/lib/libhipblas.so.3" ]]; then
      ROCM_ROOT="$rocm_candidate"
      break
    fi
  done
fi

library_paths=("$LLAMA_CPP_ROOT/build/bin")
if [[ -n "$ROCM_ROOT" && -d "$ROCM_ROOT/lib" ]]; then
  library_paths=("$ROCM_ROOT/lib" "${library_paths[@]}")
fi

export LD_LIBRARY_PATH="$(IFS=:; echo "${library_paths[*]}")${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}"

# UD-Q4_K_M
#  -hf unsloth/Qwen4-35B-A3B-GGUF:UD-Q4_K_XL
args=(
  --load-mode mmap
  -ot per_layer_token_embd=CPU
  --lazy-mode on
  --port 1234
  --jinja
  --flash-attn on
  --cache-type-k q8_0
  --cache-type-v q8_0
  --parallel 1
  -t 4
  -c 100000
  -b 2048
  -ub 1024
  -lv 4
  -ngl 99
  --temp 1.0
  --top-p 0.95
  --top-k 20
  --min-p 0.0
  --spec-type draft-mtp
  --spec-draft-n-max 2
  -hf unsloth/Qwen4-35B-A3B-GGUF:UD-Q4_K_M
  --no-reasoning-preserve
)

echo "Starting server..."
echo "exec $LLAMA_SERVER_BIN ${args[@]} $@"
exec "$LLAMA_SERVER_BIN" "${args[@]}" "$@"
