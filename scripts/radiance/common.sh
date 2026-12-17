#!/usr/bin/env bash
# Shared logging; source from a pilot script before doing any work.
set -euo pipefail
umask 077
RAD_ROOT=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.." && pwd)
RAD_LOG_DIR="$RAD_ROOT/logs/radiance"
RAD_ENV_FILE="$RAD_ROOT/.env.radiance"
if [ -f "$RAD_ENV_FILE" ]; then
  set -a
  # shellcheck source=/dev/null
  . "$RAD_ENV_FILE"
  set +a
fi
rad_die() {
  printf '%s\n' "$*" >&2
  # Always exit: after rad_log the EXIT trap records exit_status; without rad_log
  # there is no trap and plain exit 1 applies. Never return — callers rely on this.
  exit 1
}
rad_log() {
  mkdir -p "$RAD_LOG_DIR"
  RAD_RUN=$(mktemp -d "$RAD_LOG_DIR/$(date -u +%Y%m%dT%H%M%SZ)-$1.XXXXXX")
  RAD_LOG="$RAD_RUN/$(basename "$RAD_RUN").log"
  printf 'Evidence: %s\n' "${RAD_LOG#"$RAD_ROOT/"}"
  exec >>"$RAD_LOG" 2>&1
  trap 'rc=$?; printf "\nexit_status=%s\n" "$rc"; exit "$rc"' EXIT
  trap 'exit 130' INT
  trap 'exit 143' TERM
}
rad_endpoint() {
  : "${RADIANCE_BASE_URL:?Set RADIANCE_BASE_URL to the approved private endpoint, including /v1}"
  case "$RADIANCE_BASE_URL" in https://*/v1|http://127.0.0.1:*/v1) ;; *) rad_die 'Use HTTPS or the local loopback HTTP endpoint' ;; esac
  case "$RADIANCE_BASE_URL" in *[@\?\#]*) rad_die 'Do not put credentials or query parameters in the endpoint URL' ;; esac
}
RAD_MODEL=qwen4-35b-a3b-iq4r-v4-df2-1215.rad
