#!/usr/bin/env bash
source "$(dirname -- "${BASH_SOURCE[0]}")/common.sh"
rad_log t02-serve
: "${MODEL_DIR:?Set MODEL_DIR}" "${RAD_BINARY:?Set RAD_BINARY to the approved native Radiance executable}" "${RAD_MODEL_SHA256:?Set model checksum}" "${RAD_BINARY_SHA256:?Set executable checksum}"
[[ "$RAD_BINARY" = /* && -x "$RAD_BINARY" ]] || rad_die 'RAD_BINARY must be an absolute executable path'
[ -c /dev/kfd ] || rad_die 'AMD GPU device unavailable'
placement=${1:-disk}
case "$placement" in
  disk) ;;
  ram) awk '/^MemAvailable:/ {ok=($2 >= 30*1024*1024)} END {exit !ok}' /proc/meminfo || rad_die 'RAM trial requires at least 30 GiB available before startup' ;;
  *) rad_die 'Placement must be disk or ram' ;;
esac
port=${RAD_PORT:-8000}
[[ "$port" =~ ^[1-9][0-9]{0,4}$ ]] && [ "$port" -le 65535 ] || rad_die 'Invalid port'
model=$(cd -- "$MODEL_DIR" && pwd)/$RAD_MODEL
[[ "$model" != *\'* && "$model" != *$'\n'* ]] || rad_die 'Unsupported quote or newline in model path'
for hash in "$RAD_BINARY_SHA256" "$RAD_MODEL_SHA256"; do
  [[ "$hash" =~ ^[0-9a-f]{64}$ ]] || rad_die 'Expected SHA-256 hashes'
done
printf '%s  %s\n' "$RAD_BINARY_SHA256" "$RAD_BINARY" "$RAD_MODEL_SHA256" "$model" | sha256sum --check
config="$RAD_RUN/$(basename "$RAD_RUN").yaml"
printf '%s\n' 'server:' '  host: "127.0.0.1"' "  port: $port" 'models:' '  qwen4-35b-a3b:' \
  "    model: '$model'" '    tp: 1' '    max-model-len: 32768' '    kv-cache-dtype: i8' \
  "    ngram-placement: $placement" '    num-speculative-tokens: 3' > "$config"
"$RAD_BINARY" --config "$config" --check
# Foreground: stop with Ctrl-C in this terminal before changing placement.
"$RAD_BINARY" --config "$config"
