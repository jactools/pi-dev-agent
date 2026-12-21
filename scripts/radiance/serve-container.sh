#!/usr/bin/env bash
# T02: serve the pinned Radiance container with an operator-provided YAML config.
# The config is radiance.yaml in the repo root (gitignored); copy
# scripts/radiance/radiance.yaml.example to it and fill in the values.
source "$(dirname -- "${BASH_SOURCE[0]}")/common.sh"
rad_log t02-serve-container
: "${MODEL_DIR:?Set MODEL_DIR to the directory containing the .rad model}"
: "${RAD_IMAGE_REF:?Set RAD_IMAGE_REF to the pinned image reference pulled by install-container.sh}"
config="$RAD_ROOT/radiance.yaml"
[ -f "$config" ] || rad_die "Missing $config — copy scripts/radiance/radiance.yaml.example to it and fill in the values"
# Bind-mount sources must be absolute, single-line paths without quotes/colons
# (Docker mount options are comma/colon-delimited; spaces would split the spec).
model_dir=$(cd -- "$MODEL_DIR" && pwd)
if [[ "$model_dir" =~ [[:space:],] || "$model_dir" == *\'* || "$model_dir" == *\"* ]]; then
  rad_die 'MODEL_DIR contains characters unsupported in mount options'
fi
cat "$config"
printf 'image: %s\nconfig: %s\n' "$RAD_IMAGE_REF" "$config"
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
