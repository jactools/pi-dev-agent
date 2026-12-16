#!/usr/bin/env bash
source "$(dirname -- "${BASH_SOURCE[0]}")/common.sh"
rad_log t01-preflight
uname -srm
[ "$(uname -s)" = Linux ] && [ -c /dev/kfd ] || rad_die 'Run on the Ubuntu AMD GPU host: /dev/kfd unavailable'
ls -l /dev/kfd /dev/dri/renderD*
: "${MODEL_DIR:?Set MODEL_DIR to the existing model directory}"
free -h
lsblk -d -o NAME,SIZE,MODEL,TRAN,ROTA,TYPE
findmnt -T "$MODEL_DIR" -o SOURCE,TARGET,FSTYPE
df -h "$MODEL_DIR"
if command -v rocminfo >/dev/null; then
  rocminfo | grep gfx1201
else
  printf '%s\n' 'rocminfo unavailable; verify the GPU architecture in the server startup log'
fi
if command -v docker >/dev/null; then docker version --format '{{.Server.Version}}'; fi
