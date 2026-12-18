#!/usr/bin/env bash
# Radiance counterpart to start_llama_server.sh, launched by radiance.service:
#   ExecStart=/bin/bash -ic /home/jac/scripts/start_radiance_server.sh
#
# Delegates to the pilot's serve-container.sh, which sources .env.radiance
# (model, image, port), validates inputs, writes the per-run config, and runs
# `docker run` in the foreground — so systemd tracks the container as the main
# PID. serve-container.sh's log entries flow to stdout/stderr and are captured
# by the unit into /var/log/radiance.log, same as manual pilot runs.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

exec "$SCRIPT_DIR/radiance/serve-container.sh" "${1:-disk}"