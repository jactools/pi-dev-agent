#!/usr/bin/env bash
# T02: download the pinned Radiance container into MODEL_DIR (host curl; no Docker needed).
source "$(dirname -- "${BASH_SOURCE[0]}")/common.sh"
rad_log t02-download-model
: "${MODEL_DIR:?Set MODEL_DIR to the SATA-backed model directory}"
: "${RAD_HF_REVISION:?Set RAD_HF_REVISION to the reviewed 40-character Hugging Face commit}"
# RAD_MODEL_SHA256 may be left empty for the first download; the script then prints the
# publisher's hash for pinning. If set, it must be a full SHA-256 and is verified.
RAD_MODEL_SHA256=${RAD_MODEL_SHA256:-}
RAD_MODEL_SHA256_SET_BY_USER=0
if [ -n "$RAD_MODEL_SHA256" ] && [ "$RAD_MODEL_SHA256" != 0000000000000000000000000000000000000000000000000000000000000000 ]; then
  RAD_MODEL_SHA256_SET_BY_USER=1
fi
[[ "$RAD_HF_REVISION" =~ ^[0-9a-f]{40}$ ]] || rad_die 'Expected a full 40-character Hugging Face commit'
if [ -n "$RAD_MODEL_SHA256" ] && ! [[ "$RAD_MODEL_SHA256" =~ ^[0-9a-f]{64}$ ]]; then
  rad_die 'RAD_MODEL_SHA256 must be a full SHA-256 or empty'
fi
# A HEAD probe validates the commit/filename early (a wrong commit 404s in seconds
# instead of after a silent hang); the file hash is always computed locally after download.
headers="$(mktemp "$RAD_RUN/headers.XXXXXX")"
if [ "$RAD_MODEL_SHA256_SET_BY_USER" -eq 0 ]; then
  RAD_MODEL_SHA256=0000000000000000000000000000000000000000000000000000000000000000
fi
probe=$(curl --fail --silent --show-error --head --dump-header "$headers" \
  "https://huggingface.co/StillDeadcode/qwen4-35b-a3b-iqr-v4/resolve/$RAD_HF_REVISION/$RAD_MODEL" 2>&1) \
  || { printf '%s\n' "$probe"; cat "$headers"; rad_die 'HEAD probe failed — check RAD_HF_REVISION'; }
mkdir -p "$MODEL_DIR"
cd -- "$MODEL_DIR"
url="https://huggingface.co/StillDeadcode/qwen4-35b-a3b-iqr-v4/resolve/$RAD_HF_REVISION/$RAD_MODEL"
if [ -f "$RAD_MODEL" ]; then
  if [ "$RAD_MODEL_SHA256_SET_BY_USER" -eq 1 ]; then
    printf '%s  %s\n' "$RAD_MODEL_SHA256" "$RAD_MODEL" | sha256sum --check
  else
    printf 'RAD_MODEL present; RAD_MODEL_SHA256 not pinned, skipping check\n'
  fi
  exit 0
fi
# -C - resumes interrupted transfers; pin to the immutable commit so resume stays consistent.
# The partial file name is STABLE across runs (the commit-pinned URL never changes, so a
# resumed transfer always continues the same object). A mktemp name per run would resume
# an empty file and restart from byte 0, orphaning the bytes of previous runs.
partial="./$RAD_MODEL.partial"
trap 'rc=$?; [ -f "${partial:-}" ] && [ ! -s "${partial:-}" ] && rm -f -- "${partial:-}"; exit "$rc"' EXIT
# curl's progress bar buffers while writing to a redirected file, so the log would stay
# empty for the whole transfer. Stream the bytes to stdout instead and append progress to
# the log from a monitor that watches the partial file's size every 30 s.
rc=0
# The evidence log is this run's file only; point RAD_TAIL_AT at a file to also mirror
# progress there (e.g. a fixed path you tail -f from another shell).
RAD_TAIL_AT=${RAD_TAIL_AT:-}
monitor_log() {
  local last="" size rate target
  while :; do
    sleep "${RAD_PROGRESS_INTERVAL:-30}"
    size=$(stat -c %s "$partial" 2>/dev/null) || return 0
    [ -n "$size" ] || return 0
    if [ -n "$last" ] && [ "$size" -ge "$last" ]; then
      rate=$(( (size - last) / 30 ))
      target=$(printf 'progress: %.2f GiB downloaded, ~%d MiB/s\n' \
        "$(awk -v s="$size" 'BEGIN{print s/1073741824}')" "$(( rate / 1048576 ))")
    else
      target=$(printf 'progress: %.2f GiB downloaded\n' \
        "$(awk -v s="$size" 'BEGIN{print s/1073741824}')")
    fi
    printf '%s\n' "$target" >> "$RAD_LOG"
    if [ -n "$RAD_TAIL_AT" ]; then printf '%s\n' "$target" >> "$RAD_TAIL_AT" || true; fi
    last=$size
  done
}
monitor_log &
monitor_pid=$!
curl --fail --location --silent --show-error --retry 2 --continue-at - \
  --dump-header "$headers" --output "$partial" "$url" || rc=$?
kill "$monitor_pid" 2>/dev/null || true
wait "$monitor_pid" 2>/dev/null || true
if [ "$rc" -ne 0 ]; then grep -qi '^HTTP/.* 416' "$headers" && rc=0; fi
if [ "$rc" -ne 0 ]; then
  cat "$headers"
  rad_die "curl failed with status $rc"
fi
if [ ! -s "$partial" ]; then
  cat "$headers"
  rad_die 'curl wrote an empty file — the URL or commit is wrong; nothing was downloaded'
fi
# A user-set hash is always verified. Without one (or with the zero placeholder), the
# local computation is printed for pinning; X-Xet-Hash is a CAS object hash and is not
# used because Xet may split a file across objects.
if [ "$RAD_MODEL_SHA256_SET_BY_USER" -eq 1 ]; then
  printf '%s  %s\n' "$RAD_MODEL_SHA256" "$partial" | sha256sum --check
else
  computed=$(sha256sum "$partial" | awk '{print $1}')
  printf 'RAD_MODEL_SHA256=%s # derived locally; pin this in .env.radiance and it will be verified\n' "$computed"
fi
mv -n -- "$partial" "$RAD_MODEL"
trap - EXIT
ls -l "$RAD_MODEL"
