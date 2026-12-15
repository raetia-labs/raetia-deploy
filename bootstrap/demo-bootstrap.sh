#!/usr/bin/env bash
#
# One-time setup for the demo at demo.raetia.swiss. Creates three demo tenants,
# each bound to a live GLEIF LEI, and one Ed25519 signing key per tenant.
# The demo page reads these via GET /v1/tenants and /v1/keys at runtime, so
# re-running this script (or rotating keys later) does not require an HTML
# edit — just re-bootstrap and the page picks up the new ids.
#
# Scenarios:
#   demo-treasury-novartis      — B2B invoice payment authorisation
#   demo-batch-lonza            — GMP pharmaceutical batch release
#   demo-custody-clariant       — supply-chain chain-of-custody attestation
#
# Required:
#   RAETIA_URL          — e.g. https://api.raetia.swiss
#   RAETIA_WRITE_KEY    — service write key
#
# Optional: LEI overrides for jurisdictions where the default is wrong or an
# entity has rebranded — look them up at search.gleif.org and pass via env:
#   DEMO_LEI_NOVARTIS, DEMO_LEI_LONZA, DEMO_LEI_CLARIANT

set -euo pipefail

: "${RAETIA_URL:?RAETIA_URL must be set}"
: "${RAETIA_WRITE_KEY:?RAETIA_WRITE_KEY must be set}"

API="${RAETIA_URL%/}"

LEI_NOVARTIS="${DEMO_LEI_NOVARTIS:-5493007HIVTX6SY6XD66}"     # Novartis AG
LEI_LONZA="${DEMO_LEI_LONZA:-549300EFW4H2TCZ71055}"           # Lonza Group AG
LEI_CLARIANT="${DEMO_LEI_CLARIANT:-529900VSEKBY7TMPP349}"     # Clariant AG
LEI_ZURICH="${DEMO_LEI_ZURICH:-529900QVNRBND50TXP03}"         # Zurich Insurance Group AG

# Scenario table: display | lei
SCENARIOS=(
  "demo-treasury-novartis|$LEI_NOVARTIS"
  "demo-batch-lonza|$LEI_LONZA"
  "demo-custody-clariant|$LEI_CLARIANT"
  "demo-insurance-zurich|$LEI_ZURICH"
)

create_or_find_tenant() {
  local display="$1"
  local lei="$2"

  local tmp_h; tmp_h=$(mktemp)
  local body
  body=$(curl -s -D "$tmp_h" -X POST "$API/v1/tenants" \
    -H "X-Raetia-Key: $RAETIA_WRITE_KEY" \
    -H "Content-Type: application/json" \
    -d "$(jq -cn --arg d "$display" --arg l "$lei" '{display:$d, lei:$l}')")
  local status; status=$(awk 'NR==1{print $2}' "$tmp_h")
  rm -f "$tmp_h"

  local tid; tid=$(echo "$body" | jq -r '.tenant_id // empty' 2>/dev/null || true)
  if [ -z "$tid" ] && [ "$status" = "409" ]; then
    tid=$(curl -sf "$API/v1/tenants" -H "X-Raetia-Key: $RAETIA_WRITE_KEY" \
      | jq -r --arg lei "$lei" '.[] | select(.lei == $lei) | .tenant_id' \
      | head -n1)
  fi
  if [ -z "$tid" ]; then
    echo "ERROR creating tenant $display (HTTP $status): $body" >&2
    exit 1
  fi
  printf '%s' "$tid"
}

create_key() {
  local tid="$1"
  curl -sf -X POST "$API/v1/keys" \
    -H "X-Raetia-Key: $RAETIA_WRITE_KEY" \
    -H "Content-Type: application/json" \
    -d "$(jq -cn --arg t "$tid" '{tenant_id:$t, kty:"ed25519", purpose:"sign"}')"
}

echo
echo "Provisioning demo tenants on $API"
echo "──────────────────────────────────────────────────────────"

for row in "${SCENARIOS[@]}"; do
  IFS='|' read -r display lei <<<"$row"
  tid=$(create_or_find_tenant "$display" "$lei")
  key_resp=$(create_key "$tid")
  kid=$(echo "$key_resp" | jq -r '.key_id')
  pub=$(echo "$key_resp" | jq -r '.public_key_b64')
  printf "  %-30s tenant=%s\n" "$display" "$tid"
  printf "  %-30s key   =%s\n" ""       "$kid"
  printf "  %-30s pub   =%s\n" ""       "$pub"
  echo
done

echo "──────────────────────────────────────────────────────────"
echo "Done. The demo page reads these by display-name prefix, so no HTML"
echo "edits are needed. To rotate: delete+recreate the key under the"
echo "existing tenant, or (soon) use the key-rotation endpoint."
