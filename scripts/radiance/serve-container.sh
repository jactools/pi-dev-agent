#!/usr/bin/env bash
# T02: serve the pinned Radiance container using the repo YAML template.
source "$(dirname -- "${BASH_SOURCE[0]}")/common.sh"
rad_log t02-serve-container
: "${MODEL_DIR:?Set MODEL_DIR to the directory containing the .rad model}"
: "${RAD_IMAGE_REF:?Set RAD_IMAGE_REF to the pinned image reference pulled by install-container.sh}"
placement=${1:-disk}
port=${RAD_PORT:-8000}
[[ "$placement" == disk || "$placement" == ram ]] || rad_die 'Placement must be disk or ram'
[[ "$port" =~ ^[1-9][0-9]{0,4}$ ]] && [ "$port" -le 65535 ] || rad_die 'Invalid port'
# RAM placement needs measured headroom (same rule as the native serve.sh).
if [ "$placement" == ram ]; then
  awk '/^MemAvailable:/ {ok=($2 >= 30*1024*1024)} END {exit !ok}' /proc/meminfo \
    || rad_die 'RAM trial requires at least 30 GiB available before startup'
fi
[ -f "$MODEL_DIR/$RAD_MODEL" ] || rad_die 'Reviewed model file not found; run download-model.sh'
# Bind-mount sources must be absolute, single-line paths without quotes/colons
# (Docker mount options are comma/colon-delimited; spaces would split the spec).
model_dir=$(cd -- "$MODEL_DIR" && pwd)
if [[ "$model_dir" =~ [[:space:],] || "$model_dir" == *\'* || "$model_dir" == *\"* ]]; then
  rad_die 'MODEL_DIR contains characters unsupported in mount options'
fi
# Optional top-level `placement:` key (e.g. expert_tiered). Left unset unless the
# operator supplies it: the required value must be confirmed against the pinned
# image's own default config (radiance docs/config schema), never guessed.
RAD_PLACEMENT=${RAD_PLACEMENT:-}
if [ -n "$RAD_PLACEMENT" ]; then
  [[ "$RAD_PLACEMENT" =~ ^[A-Za-z0-9_-]+$ ]] || rad_die 'RAD_PLACEMENT must be a single word'
fi
# Config layout lives in the repo (radiance.yaml.tmpl); this script only fills
# placeholders. Edit the template, not the printf below.
template="$RAD_ROOT/scripts/radiance/radiance.yaml.tmpl"
[ -f "$template" ] || rad_die 'Config template radiance.yaml.tmpl not found in repo'
# Context cap. Default 32768 (the pilot config); override RAD_MAX_MODEL_LEN to
# probe longer contexts (e.g. 180000) to exercise the SSD tier. The model reports
# a 1,048,576-token ceiling at startup, so anything up to that is servable.
max_model_len=${RAD_MAX_MODEL_LEN:-32768}
[[ "$max_model_len" =~ ^[1-9][0-9]{0,6}$ ]] && [ "$max_model_len" -le 1048576 ] \
  || rad_die 'RAD_MAX_MODEL_LEN must be an integer up to 1048576'
config="$RAD_RUN/radiance.yaml"
sed -e "s|__PORT__|$port|" \
    -e "s|__MODEL__|$RAD_MODEL|" \
    -e "s|__MAX_MODEL_LEN__|$max_model_len|" \
    -e "s|__NGRAM_PLACEMENT__|$placement|" \
    "$template" > "$config"
if [ -n "$RAD_PLACEMENT" ]; then
  # Uncomment the optional top-level placement key with the operator's value.
  sed -i "s|^# placement: __OPTIONAL_PLACEMENT__|placement: $RAD_PLACEMENT|" "$config"
else
  # Drop the commented placeholder line; keep the rendered config minimal.
  sed -i '/^# placement: __OPTIONAL_PLACEMENT__$/d' "$config"
fi
cat "$config"
printf 'image: %s\nport: %s\nmax-model-len: %s\nngram-placement: %s\nplacement: %s\n' \
  "$RAD_IMAGE_REF" "$port" "$max_model_len" "$placement" "${RAD_PLACEMENT:-<image default>}"
# --network host is ONLY safe because the config binds 127.0.0.1; the container
# shares the host network stack, so the app-level bind is the sole loopback guard
# (a bridge network with -p 127.0.0.1:$port:$port would enforce it in Docker).
name=radiance-qwen4-pilot
# --rm removes the container on clean exit; a crashed/Ctrl-C'd run can still leave
# the name occupied, so clear any stale container to keep retries idempotent.
docker rm -f "$name" >/dev/null 2>&1 || true
gpu_group_args=()
for grp in render video; do
  # getent exits non-zero for an unknown group; with pipefail + set -e that would
  # abort the script, so the lookup must tolerate a missing group.
  gid=$(getent group "$grp" 2>/dev/null | cut -d: -f3 || true)
  # An empty --group-add would abort docker run; skip groups the host lacks.
  [ -n "$gid" ] && gpu_group_args+=(--group-add "$gid")
done
docker run --rm --name "$name" --init --network host \
  --device /dev/kfd --device /dev/dri --security-opt seccomp=unconfined \
  --ulimit memlock=-1 \
  "${gpu_group_args[@]}" \
  --mount "type=bind,src=$model_dir,dst=/models,readonly" \
  --mount "type=bind,src=$config,dst=/etc/radiance/radiance.yaml,readonly" \
  "$RAD_IMAGE_REF" --config /etc/radiance/radiance.yaml
