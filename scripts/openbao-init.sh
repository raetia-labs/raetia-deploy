#!/usr/bin/env sh
# First-time OpenBao initialization.
#
# Run ONCE, after the first `docker compose up -d openbao` in production mode.
#
# WHAT IT PRINTS:
#   - 5 unseal keys
#   - 1 root token
#
# YOU MUST copy these into your password manager BEFORE this script exits.
# They cannot be recovered.
#
# HOW TO RUN:
#   ssh raetia@<vps>
#   docker exec -it raetia-openbao-1 sh /openbao/scripts/openbao-init.sh
#
# WHAT HAPPENS NEXT:
#   - The vault is still SEALED after init. You must unseal with 3 of 5 keys
#     using openbao-unseal.sh.
#   - Then use the root token to mount transit + create a service-scoped token
#     via openbao-provision.sh.

set -eu

BAO_ADDR=http://127.0.0.1:8200
export BAO_ADDR

echo "Checking OpenBao status..."
if bao status 2>/dev/null | grep -q "Initialized.*true"; then
  echo ""
  echo "OpenBao is already initialized. Nothing to do."
  echo "If you want to start over, delete the raft data on the host:"
  echo "  docker compose down openbao"
  echo "  sudo rm -rf /opt/raetia-deploy/compose/data/openbao/*"
  echo "  docker compose up -d openbao"
  exit 1
fi

echo ""
echo "Initializing OpenBao with 5 unseal keys, threshold 3..."
echo "============================================================"
bao operator init -key-shares=5 -key-threshold=3
echo "============================================================"
echo ""
echo "COPY EVERY LINE ABOVE INTO YOUR PASSWORD MANAGER NOW."
echo ""
echo "Next steps:"
echo "  1. Unseal with three of the five keys:"
echo "     docker exec -it raetia-openbao-1 sh /openbao/scripts/openbao-unseal.sh"
echo "  2. Provision transit mount + service token (uses the root token):"
echo "     docker exec -it raetia-openbao-1 sh /openbao/scripts/openbao-provision.sh"
echo "  3. Put the service token into /opt/raetia-deploy/.env as OPENBAO_TOKEN"
echo "     and restart the service container."
