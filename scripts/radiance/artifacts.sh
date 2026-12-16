#!/usr/bin/env bash
source "$(dirname -- "${BASH_SOURCE[0]}")/common.sh"
rad_log t02-artifacts
: "${MODEL_DIR:?Set MODEL_DIR to the existing model directory}"
: "${RAD_HF_REVISION:?Set RAD_HF_REVISION to the reviewed Hugging Face commit}"
: "${RAD_MODEL_SHA256:?Set RAD_MODEL_SHA256 to the reviewed file SHA-256}"
[[ "$RAD_HF_REVISION" =~ ^[0-9a-f]{40}$ && "$RAD_MODEL_SHA256" =~ ^[0-9a-f]{64}$ ]] || rad_die 'Expected full commit and SHA-256 hashes'
cd -- "$MODEL_DIR"
if [ ! -f "$RAD_MODEL" ]; then
  partial=$(mktemp "./$RAD_MODEL.partial.XXXXXX")
  trap 'rc=$?; [ -z "${partial:-}" ] || rm -f -- "$partial"; printf "\nexit_status=%s\n" "$rc"; exit "$rc"' EXIT
  curl --fail --location --silent --show-error --retry 2 --output "$partial" \
    "https://huggingface.co/StillDeadcode/qwen4-35b-a3b-iqr-v4/resolve/$RAD_HF_REVISION/$RAD_MODEL"
  printf '%s  %s\n' "$RAD_MODEL_SHA256" "$partial" | sha256sum --check
  mv -n -- "$partial" "$RAD_MODEL"
fi
printf '%s  %s\n' "$RAD_MODEL_SHA256" "$RAD_MODEL" | sha256sum --check
