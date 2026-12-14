#!/usr/bin/env sh
# Unseal OpenBao with three of the five unseal keys.
#
# After a container restart (or a VPS reboot) OpenBao comes up SEALED.
# All keys inside are encrypted and unusable. The service container will
# crash-loop until this script is run.
#
# RUN:
#   docker exec -it raetia-openbao-1 sh /openbao/scripts/openbao-unseal.sh
#
# You will be prompted to paste a key three times.

set -eu

BAO_ADDR=http://127.0.0.1:8200
export BAO_ADDR

status=$(bao status 2>/dev/null || true)
if echo "$status" | grep -q "Sealed.*false"; then
  echo "OpenBao is already unsealed. Nothing to do."
  exit 0
fi

echo "OpenBao is sealed. Paste 3 of the 5 unseal keys you saved at init."
i=1
while [ $i -le 3 ]; do
  printf "Unseal key %d/3: " "$i"
  # -s keeps the key off the tty history/scrollback
  stty -echo
  read -r key
  stty echo
  echo ""
  if [ -z "$key" ]; then
    echo "Empty input, try again."
    continue
  fi
  bao operator unseal -address="$BAO_ADDR" "$key" >/dev/null
  i=$((i + 1))
done

echo ""
bao status
echo ""
echo "If Sealed=false, the vault is open. Restart the service:"
echo "  docker compose -f compose/docker-compose.yml --env-file .env up -d service"
