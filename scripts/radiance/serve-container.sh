#!/usr/bin/env bash
# T02: serve the pinned Radiance container on loopback with a per-run config.
source "$(dirname -- "${BASH_SOURCE[0]}")/common.sh"
rad_log t02-serve-container
: "${MODEL_DIR:?Set MODEL_DIR to the directory containing the .rad model}"
: "${RAD_IMAGE_REF:?Set RAD_IMAGE_REF to the pinned image reference pulled by install-container.sh}"
placement=${1:-disk}
port=${RAD_PORT:-8000}
[[ "$placement" == disk || "$placement" == ram ]] || rad_die 'Placement must be disk or ram'
[ -f "$MODEL_DIR/$RAD_MODEL" ] || rad_die 'Reviewed model file not found; run download-model.sh'
config="$RAD_RUN/radiance.yaml"
printf '%s\n' 'server:' '  host: "127.0.0.1"' "  port: $port" 'models:' '  qwen4-35b-a3b:' \
  "    model: /models/$RAD_MODEL" '    tp: 1' '    max-model-len: 32768' '    kv-cache-dtype: i8' \
  "    ngram-placement: $placement" '    max-num-seqs: 1' > "$config"
printf 'server: %s\nport: %s\nplacement: %s\n' "$RAD_IMAGE_REF" "$port" "$placement"
docker run --rm --name radiance-qwen4-pilot --init --network host \
  --device /dev/kfd --device /dev/dri --security-opt seccomp=unconfined \
  --ulimit memlock=-1 \
  --group-add "$(getent group render | cut -d: -f3)" \
  --group-add "$(getent group video | cut -d: -f3)" \
  --mount "type=bind,src=$MODEL_DIR,dst=/models,readonly" \
  --mount "type=bind,src=$config,dst=/etc/radiance/radiance.yaml,readonly" \
  "$RAD_IMAGE_REF" --config /etc/radiance/radiance.yaml
