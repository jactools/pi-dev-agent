#!/usr/bin/env bash
# T03 baseline: run the same fixtures against the llama.cpp server that
# start_llama_server.sh serves (port 1234, UD-Q4_K_XL Qwen4-35B-A3B).
# Prerequisite: llama-server running (sudo systemctl start llama-server) and
# Radiance stopped — one shared GPU; the measurement windows must not overlap.
#
# Usage: scripts/radiance/measure-baseline.sh [smoke|bench]
source "$(dirname -- "${BASH_SOURCE[0]}")/common.sh"
rad_log t03-measure-baseline

: "${LLAMA_BASE_URL:=http://127.0.0.1:1234/v1}"
case "$LLAMA_BASE_URL" in
  http://127.0.0.1:*/v1|https://*/v1) ;;
  *) rad_die 'LLAMA_BASE_URL must be a loopback HTTP or HTTPS endpoint ending in /v1' ;;
esac

# llama-server's OpenAI-compatible listing is the source of truth for the model
# ID; fail early with the actual IDs rather than guessing.
models=$(curl -fsS --max-time 10 "$LLAMA_BASE_URL/models") || rad_die "Cannot reach $LLAMA_BASE_URL/models — is llama-server running?"
# Parse in the same interpreter that will do the membership check, so a parsing
# difference cannot make a listed model look unlisted.
model_id=$(printf '%s' "$models" | python3 -c 'import json,sys; rows=json.load(sys.stdin)["data"]; print(rows[0]["id"] if rows else "")') || rad_die 'Cannot parse /v1/models response'
[ -n "$model_id" ] || rad_die 'llama-server listed no models'
printf 'llama endpoint: %s\nmodel id: [%s]\nlisted ids: %s\n' "$LLAMA_BASE_URL" "$model_id" \
  "$(printf '%s' "$models" | python3 -c 'import json,sys; print([r["id"] for r in json.load(sys.stdin)["data"]])')"

# Same fixtures, same measurement code as the Radiance run — only the endpoint
# and model ID differ, so the two evidence sets are directly comparable.
# Hand the resolved values to measure.sh via files, pointed at by RAD_HANDOFF.
# measure.sh calls rad_log, which mktemps its OWN run dir, so $RAD_RUN will NOT
# match this one — pass the directory explicitly rather than relying on it.
printf '%s' "$LLAMA_BASE_URL" > "$RAD_RUN/endpoint"
printf '%s' "$model_id" > "$RAD_RUN/model_id"
RAD_HANDOFF=$RAD_RUN exec "$(dirname -- "${BASH_SOURCE[0]}")/measure.sh" "${1:-bench}"