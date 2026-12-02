#!/bin/sh
# Runs BEFORE the image's own entrypoint (see compose `entrypoint:` override).
# Re-points all platform-dev cluster service FQDNs at the CURRENT Docker host gateway,
# IPv4 only.
#
# Why:
# - The VM bridge IP can change across Docker Desktop updates/reinstalls; a static
#   extra_hosts entry would go stale and break services with ERR_CONNECT_FAIL.
# - IPv4-only on purpose: the VM blackholes IPv6 to the host gateway, so a
#   dual-stack (host-gateway) entry makes squid try the dead AAAA address first.
set -eu

gw="$(getent ahostsv4 host.docker.internal | awk '{print $1; exit}' || true)"
if [ -n "$gw" ]; then
  # /etc/hosts is bind-mounted by Docker: sed -i (rename) fails with EBUSY,
  # so filter to a temp file and write back over the same inode.
  # Remove all existing .dev.jac.dot entries first
  grep -v '\.dev\.jac\.dot' /etc/hosts > /tmp/.hosts.new
  cat /tmp/.hosts.new > /etc/hosts
  rm -f /tmp/.hosts.new
  # Add all known platform-dev services (all .dev.jac.dot services route to
  # the kind cluster on the Docker host via port 10443/10080)
  # This list mirrors the certificates in platform-foundation/certs/dev/
  for service in wekan keycloak grafana kong kong-admin kong-manager loki prometheus tempo pushgateway otel-collector container-metrics redis ai-stor dq-api dq-engine dq-made-easy vantage; do
    printf '%s\t%s.dev.jac.dot\n' "$gw" "$service" >> /etc/hosts
  done
  echo "proxy-entrypoint: platform-dev services -> $gw (IPv4 only)"
else
  echo "proxy-entrypoint: WARNING: could not resolve host.docker.internal; platform-dev egress will fail until fixed" >&2
fi

exec /usr/local/bin/entrypoint.sh "$@"
