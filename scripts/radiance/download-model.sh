#!/usr/bin/env bash
# T02: download the pinned Radiance container into MODEL_DIR (host curl; no Docker needed).
source "$(dirname -- "${BASH_SOURCE[0]}")/common.sh"
rad_log t02-download-model
: "${MODEL_DIR:?Set MODEL_DIR to the SATA-backed model directory}"
: "${RAD_HF_REVISION:?Set RAD_HF_REVISION to the reviewed 40-character Hugging Face commit}"
: "${RAD_MODEL_SHA256:?Set RAD_MODEL_SHA256 to the reviewed file SHA-256}"
[[ "$RAD_HF_REVISION" =~ ^[0-9a-f]{40}$ && "$RAD_MODEL_SHA256" =~ ^[0-9a-f]{64}$ ]] || rad_die 'Expected full commit and SHA-256 hashes'
mkdir -p "$MODEL_DIR"
cd -- "$MODEL_DIR"
url="https://huggingface.co/StillDeadcode/qwen4-35b-a3b-iqr-v4/resolve/$RAD_HF_REVISION/$RAD_MODEL"
if [ -f "$RAD_MODEL" ]; then
  printf '%s  %s\n' "$RAD_MODEL_SHA256" "$RAD_MODEL" | sha256sum --check
  exit 0
fi
# -C - resumes interrupted transfers; pin to the immutable commit so resume stays consistent.
partial=$(mktemp "./$RAD_MODEL.partial.XXXXXX")
trap 'rc=$?; [ -f "${partial:-}" ] || rm -f -- "${partial:-}"; exit "$rc"' EXIT
curl --fail --location --silent --show-error --retry 2 --continue-at - --output "$partial" "$url"
printf '%s  %s\n' "$RAD_MODEL_SHA256" "$partial" | sha256sum --check
mv -n -- "$partial" "$RAD_MODEL"
trap - EXIT
ls -l "$RAD_MODEL"
