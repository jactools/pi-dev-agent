# Lessons Learned — Platform-Dev Cluster Connectivity from Agent Container

**Date**: 2026-12-02  
**Topic**: pi-dev-agent container unable to connect to platform-dev cluster services (e.g., keycloak.dev.jac.dot:10443, kong.dev.jac.dot:10443) via the Squid egress proxy, returning 403 Forbidden; direct connections also failed with connection refused  
**Related**: `docker/pi-dev-agent/proxy/squid.conf`, `docker/pi-dev-agent/proxy/wekan-hosts-entrypoint.sh`, `docker/pi-dev-agent/entrypoint.sh`, `docker-compose/pi-dev-agent.yml`

## What Happened (Symptom)

The pi-dev-agent container could not reach any platform-dev cluster service on port 10443:

- **Via egress proxy** (`172.31.0.2:3128`): CONNECT tunnel failed with HTTP 403 Forbidden — host not allowlisted
- **Direct (noproxy)**: Connection refused — no local listener and no route to the kind cluster from the container

Services affected: `keycloak.dev.jac.dot:10443`, `kong.dev.jac.dot:10443`, `kong-admin.dev.jac.dot:10443`, `kong-manager.dev.jac.dot:10443`, `grafana.dev.jac.dot:10443`, and all other `.dev.jac.dot` services exposed through the platform-dev kind cluster ingress (port 443 → host port 10443).

## Root Cause

The pi-dev-agent container enforces **strict network egress** through a Squid proxy with layered access controls:

1. **Squid ACL gap**: The proxy's `squid.conf` only had an explicit exception for `wekan.dev.jac.dot:10443`. The `http_access deny !SSL_ports` rule (which blocks all ports except 443) caught every other `.dev.jac.dot` service on port 10443, returning 403 Forbidden.

2. **DNS resolution gap**: The proxy's `/etc/hosts` (managed by `wekan-hosts-entrypoint.sh`) only contained an entry for `wekan.dev.jac.dot`. All other `.dev.jac.dot` hostnames were unresolved, causing connection failures even if the ACL had permitted them.

3. **Missing CA trust**: The agent container's system trust store did not include the `platform-dev-rootCA.pem` certificate. Even if traffic reached the services, TLS validation would have failed without `-k` / `NODE_TLS_REJECT_UNAUTHORIZED=0`.

4. **Partial proxy restart**: The `scripts/pi_dev_agent.sh restart` command only recreates the `pi-dev-agent` container, not the `pi-dev-agent-proxy` container. Since `squid.conf` is bind-mounted, the running proxy continued to use the old configuration until explicitly restarted.

## Resolution

### 1. Squid ACL — Allow All `.dev.jac.dot` on Port 10443

Updated `squid.conf` to allow all platform-dev services via a **wildcard domain ACL**:

```acl
# Platform-dev cluster services served on port 10443 (not 443) via ingress-nginx.
# All .dev.jac.dot subdomains on port 10443 are allowed through the proxy.
# This matches any service hosted in the platform-dev kind cluster.
acl platform_dev_hosts dstdomain .dev.jac.dot
acl platform_dev_port port 10443

http_access deny blocked_domains
http_access allow platform_dev_hosts platform_dev_port
http_access deny !SSL_ports
# ... rest of rules unchanged
```

Using `.dev.jac.dot` (with leading dot) matches **all subdomains** of `dev.jac.dot`. This is future-proof: new services added to the platform-dev cluster automatically inherit access without further configuration changes.

### 2. Proxy DNS — Add Hosts Entries for All Platform-Dev Services

Updated `wekan-hosts-entrypoint.sh` to dynamically add `/etc/hosts` entries for **every known platform-dev service** on container start:

```bash
# List of all .dev.jac.dot services with certificates in platform-foundation/certs/dev/
for service in wekan keycloak grafana kong kong-admin kong-manager loki prometheus \
              tempo pushgateway otel-collector container-metrics redis ai-stor \
              dq-api dq-engine dq-made-easy vantage; do
  printf '%s\t%s.dev.jac.dot\n' "$gw" "$service" >> /etc/hosts
```

Each entry points to the current Docker host gateway IP (resolved via `getent ahostsv4 host.docker.internal`), ensuring the proxy can resolve and route to the kind cluster regardless of Docker Desktop VM bridge IP changes.

### 3. CA Trust — Install Platform-Dev Root CA

Added `install_platform_dev_ca()` to `entrypoint.sh`:

```bash
install_platform_dev_ca() {
  local source_cert="${gitrepos_dir}/platform-foundation/certs/dev/platform-dev-rootCA.pem"
  local target="/usr/local/share/ca-certificates/platform-dev-rootCA.crt"

  if [[ -f "$source_cert" ]]; then
    cp "$source_cert" "$target" && update-ca-certificates
  fi
}
```

This copies the root CA from the bind-mounted `platform-foundation` repo into the Debian/Ubuntu system trust store, allowing curl, Python requests, Node.js HTTPS, and all other clients to validate platform-dev TLS certificates without disabling verification.

### 4. Deployment — Restart Both Containers

The bind-mounted `squid.conf` requires the **proxy container** to be restarted (not just the agent):

```bash
# Restart proxy to reload squid.conf
docker compose -f docker-compose/pi-dev-agent.yml rm -f -s -v pi-dev-agent-proxy
docker compose -f docker-compose/pi-dev-agent.yml up -d --no-build pi-dev-agent-proxy

# Restart agent to install the CA
./scripts/pi_dev_agent.sh restart --local --env dev
```

## Prevention / Takeaway

- **Squid ACLs are order-sensitive and deny-by-default for non-443 ports**: New service hostnames/ports exposed through non-standard ports (≠ 443) **must** have explicit `http_access allow` rules before the `deny !SSL_ports` rule. Wildcard domain ACLs (e.g., `.dev.jac.dot`) scale better than enumerating every hostname.
- **Bind-mounted proxy configs require explicit proxy restarts**: `docker compose up --force-recreate` for the agent container does **not** restart its dependencies. The proxy container must be restarted separately to reload bind-mounted `squid.conf`. Consider scripting this into `scripts/pi_dev_agent.sh restart` or using a Compose profile that groups both services.
- **Container CA trust must be populated from bind-mounted sources**: Certificates cannot be baked into images (AGENTS.md forbids committing secrets/certs). Instead, install them at runtime from bind-mounted repos (e.g., `platform-foundation/certs/dev/`). This keeps images portable while supporting local/corporate CA requirements.
- **DNS resolution in the proxy is /etc/hosts-based, not external DNS**: The kind cluster's ingress hostnames are not publicly resolvable; they are only valid inside the Docker host network. The proxy must have explicit `/etc/hosts` entries pointing to the Docker gateway (`host.docker.internal`). The `wekan-hosts-entrypoint.sh` wrapper pattern (resolve gateway IP on every start, then write entries) handles Docker Desktop VM bridge IP changes gracefully.
- **Direct connectivity (NO_PROXY) is intentionally blocked**: The `.dev` TLD is **not** in `NO_PROXY` by design. All `.dev.jac.dot` traffic **must** go through the proxy, which enforces the ACL and TLD allowlist. Do not add `.dev.jac.dot` to `NO_PROXY`; fix the proxy config instead.
- **Test proxy configs with `squid -k parse` before deployment**: This catches syntax errors and empty ACL warnings (e.g., from missing bind-mounted files) before they block traffic in production.
