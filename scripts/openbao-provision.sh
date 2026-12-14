#!/usr/bin/env sh
# One-time provisioning after `openbao-init.sh` + three unseals.
#
# What this does:
#   1. Authenticates with the root token (prompted).
#   2. Enables the `transit` secrets engine (Ed25519 signing lives here).
#   3. Writes a least-privilege policy `raetia-service`:
#        - may create/read/update keys under transit/
#        - may sign under transit/
#        - may NOT mount new engines, NOR issue tokens, NOR read other paths
#   4. Mints a periodic token for the service with that policy, printed once.
#
# RUN:
#   docker exec -it raetia-openbao-1 sh /openbao/scripts/openbao-provision.sh
#
# Then copy the printed service token into /opt/raetia-deploy/.env as
#   OPENBAO_TOKEN=<that-value>
# and `docker compose up -d service` to restart.

set -eu

BAO_ADDR=http://127.0.0.1:8200
export BAO_ADDR

printf "Root token: "
stty -echo
read -r ROOT
stty echo
echo ""
if [ -z "$ROOT" ]; then
  echo "No root token given, aborting." >&2
  exit 1
fi
BAO_TOKEN="$ROOT"
export BAO_TOKEN

echo ""
echo "Checking seal status..."
bao status | grep -E "Sealed|Initialized"

echo ""
echo "Enabling transit engine (ignoring 'already in use')..."
bao secrets enable -path=transit transit 2>&1 \
  | grep -vE "already in use|already enabled" || true

echo ""
echo "Writing policy 'raetia-service'..."
cat <<'POLICY' | bao policy write raetia-service -
# Service may manage its own transit keys and sign with them.
path "transit/keys/*" {
  capabilities = ["create", "read", "update", "list"]
}
path "transit/sign/*" {
  capabilities = ["create", "update"]
}
path "transit/verify/*" {
  capabilities = ["create", "update"]
}
# Allow the service to read sys/mounts for its startup self-check.
path "sys/mounts" {
  capabilities = ["read"]
}
path "sys/mounts/transit" {
  capabilities = ["read"]
}
POLICY

echo ""
echo "Minting service token (periodic, 72h TTL, renewable)..."
echo "============================================================"
bao token create \
  -policy=raetia-service \
  -period=72h \
  -display-name=raetia-service \
  -format=table
echo "============================================================"
echo ""
echo "Copy the 'token' value above into /opt/raetia-deploy/.env:"
echo "  OPENBAO_TOKEN=<that-value>"
echo ""
echo "Then from the host (not inside this container):"
echo "  cd /opt/raetia-deploy"
echo "  docker compose -f compose/docker-compose.yml --env-file .env up -d service"
echo ""
echo "The root token should be used ONLY for occasional admin tasks."
echo "Store it in your password manager; do NOT put it in .env."
