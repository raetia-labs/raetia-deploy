#!/usr/bin/env bash
# openbao-autounseal.sh — boot-time auto-unseal for OpenBao on the VPS.
#
# Fetches 3 of 5 Shamir unseal shards from Infomaniak Barbican (KMS) and
# pipes each into `bao operator unseal` inside the raetia-openbao-1
# container. Replaces the manual `scripts/openbao-unseal.sh` that asks
# an operator to paste 3 keys after every container restart.
#
# Idempotent: if OpenBao is already unsealed (systemd ran this twice;
# operator unsealed manually before systemd got there), the script
# detects the sealed=false state and exits clean.
#
# Intended invocation: systemd oneshot (see systemd/openbao-autounseal.service).
# Runs as root so it can talk to Docker and read /etc/openstack/clouds.yaml
# (mode 0600, holds the OpenStack Application Credential that's scoped to
# Barbican `creator` only).
#
# Break-glass if this script fails: the 2 of 5 shards that did NOT go to
# Barbican are offline in 1Password ("Raetia OpenBao — root"). Paste any
# 3 of 5 using the interactive `scripts/openbao-unseal.sh` to get back to
# manual unseal.

set -euo pipefail

# --- Configuration (edit when rotating the secret or moving regions) ----------

CLOUDS_FILE="${CLOUDS_FILE:-/etc/openstack/clouds.yaml}"
CLOUD_NAME="${CLOUD_NAME:-raetia-barbican}"
# Infomaniak routes Barbican under `keymanager` (no hyphen) rather than
# the standard `key-manager`. The UUID at the end is the Barbican secret
# we created with `openstack secret store --name raetia-openbao-unseal-shards`.
SECRET_HREF="${SECRET_HREF:-https://api.pub1.infomaniak.cloud/keymanager/v1/secrets/19025d00-1863-40b7-9e24-d59a5ca910c8}"
CONTAINER="${CONTAINER:-raetia-openbao-1}"
# Max seconds to wait for the OpenBao container to appear after boot.
# Docker Compose services usually come up in <30s; 120 gives slack on a
# cold VPS boot where docker.service itself takes a while.
WAIT_SECS="${WAIT_SECS:-120}"

# --- Helpers ------------------------------------------------------------------

log() { printf '[openbao-autounseal] %s\n' "$*" >&2; }
die() { log "ERROR: $*"; exit 1; }

# --- Wait for the OpenBao container to be running -----------------------------

log "waiting for container ${CONTAINER} (up to ${WAIT_SECS}s)"
for _ in $(seq 1 "$WAIT_SECS"); do
  if docker ps --format '{{.Names}}' | grep -qx "$CONTAINER"; then
    break
  fi
  sleep 1
done
docker ps --format '{{.Names}}' | grep -qx "$CONTAINER" \
  || die "container ${CONTAINER} not running after ${WAIT_SECS}s — is docker.service up?"

# --- Wait for the OpenBao API to answer (sealed or otherwise) -----------------

# Any of these HTTP codes means OpenBao's HTTP server is up and responding:
#   200 = unsealed + active   429 = standby
#   472 = DR replication      473 = perf replication
#   501 = not initialized     503 = sealed
log "waiting for OpenBao HTTP to respond"
for _ in $(seq 1 30); do
  status=$(docker exec "$CONTAINER" bao status -format=json 2>/dev/null || true)
  if [ -n "$status" ]; then
    break
  fi
  sleep 1
done
[ -n "$status" ] || die "bao status never returned usable JSON — container may be crashlooping"

# --- Short-circuit if already unsealed ----------------------------------------

if printf '%s' "$status" | grep -q '"sealed": *false'; then
  log "OpenBao already unsealed — nothing to do"
  exit 0
fi

# --- Fetch the 3 shards from Barbican -----------------------------------------

log "fetching Shamir shards from Barbican at ${SECRET_HREF}"
export OS_CLIENT_CONFIG_FILE="$CLOUDS_FILE"

shards=$(openstack --os-cloud="$CLOUD_NAME" secret get \
            --payload "$SECRET_HREF" \
            --payload_content_type text/plain \
            -f value) \
  || die "failed to fetch shards from Barbican (app credential rotated? network? quota?)"

count=$(printf '%s\n' "$shards" | awk 'NF{n++} END{print n+0}')
log "received ${count} shards from Barbican"
[ "$count" -ge 3 ] \
  || die "expected at least 3 shards, got ${count} — Barbican secret corrupt?"

# --- Pipe shards into `bao operator unseal` -----------------------------------
#
# Shard is passed as argv to `docker exec CONTAINER bao operator unseal KEY`.
# The earlier design piped the shard into `bao operator unseal -` via stdin
# to keep it out of argv, but OpenBao 2.x's stdin reader for `-` includes
# the trailing newline in the key, which makes the Vault REST API reject it
# with "'key' must be a valid hex or base64 string" (400). Observed live on
# 2027-01-01 — fix is to pass the key as a CLI argument.
#
# Trade-off: the key is visible via `ps` inside the raetia-openbao-1
# container for the ~100 ms each `docker exec` call runs. Mitigations:
# the container has no other processes that could read its /proc, and
# the Docker daemon on the VPS is root-only anyway, so anyone who could
# `docker top` already controls the host.
#
# Each call returns the current sealed state; after the threshold (3),
# OpenBao unseals and subsequent calls become no-ops.

printf '%s\n' "$shards" | while IFS= read -r shard; do
  [ -z "$shard" ] && continue
  docker exec "$CONTAINER" bao operator unseal "$shard" >/dev/null \
    || die "bao operator unseal rejected a shard — wrong content stored in Barbican?"
done

# --- Verify ------------------------------------------------------------------

final=$(docker exec "$CONTAINER" bao status -format=json 2>/dev/null || true)
if printf '%s' "$final" | grep -q '"sealed": *false'; then
  log "OpenBao unsealed successfully"
  exit 0
fi

die "unseal loop completed but OpenBao still sealed — inspect 'docker exec ${CONTAINER} bao status'"
