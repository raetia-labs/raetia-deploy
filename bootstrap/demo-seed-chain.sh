#!/usr/bin/env bash
#
# Pre-seed the demo tenants' provenance chains with a handful of realistic
# historical sign events, so the demo page's timeline is not empty on first
# load. Safe to re-run — each run just appends more events.
#
# Looks tenants up by LEI (stable), not by display name (which may differ
# if a tenant with that LEI already existed when bootstrap ran).
#
# Required:
#   RAETIA_URL
#   RAETIA_WRITE_KEY

set -euo pipefail
: "${RAETIA_URL:?RAETIA_URL must be set}"
: "${RAETIA_WRITE_KEY:?RAETIA_WRITE_KEY must be set}"

API="${RAETIA_URL%/}"

LEI_NOVARTIS="${DEMO_LEI_NOVARTIS:-5493007HIVTX6SY6XD66}"
LEI_LONZA="${DEMO_LEI_LONZA:-549300EFW4H2TCZ71055}"
LEI_CLARIANT="${DEMO_LEI_CLARIANT:-529900VSEKBY7TMPP349}"
LEI_ZURICH="${DEMO_LEI_ZURICH:-529900QVNRBND50TXP03}"

# Single fetch of all tenants, reused across scenarios.
ALL_TENANTS=$(curl -sf "$API/v1/tenants" -H "X-Raetia-Key: $RAETIA_WRITE_KEY")

tenant_id_for_lei() {
  local lei="$1"
  echo "$ALL_TENANTS" | jq -r --arg lei "$lei" '.[] | select(.lei == $lei) | .tenant_id' | head -n1
}

sign_for_lei() {
  local lei="$1"; shift
  local actor="$1"; shift
  local policy="$1"; shift
  local note="$1"

  local tid; tid=$(tenant_id_for_lei "$lei")
  [ -n "$tid" ] || { echo "  no tenant for LEI $lei — run demo-bootstrap.sh first" >&2; return 1; }

  local kid
  kid=$(curl -sf "$API/v1/keys?tenant_id=$tid" -H "X-Raetia-Key: $RAETIA_WRITE_KEY" \
    | jq -r '.[0].key_id')

  local payload_b64
  payload_b64=$(printf '%s' "{\"seed\":true,\"note\":\"$note\",\"t\":\"$(date -u +%FT%TZ)\"}" | base64 | tr -d '\n')

  curl -sf -X POST "$API/v1/sign" \
    -H "X-Raetia-Key: $RAETIA_WRITE_KEY" \
    -H "Content-Type: application/json" \
    -d "$(jq -cn --arg k "$kid" --arg p "$payload_b64" --arg a "$actor" --arg pol "$policy" \
         '{key_id:$k, payload_b64:$p, actor:$a, policy:$pol}')" \
    | jq -r '.event.seq | "  seq=\(.)"'
}

echo "Seeding provenance chains…"
echo

echo "A · Novartis ($LEI_NOVARTIS)"
sign_for_lei "$LEI_NOVARTIS" "user:treasury@novartis"      "treasury-authorisation-v1" "prior settlement run"
sign_for_lei "$LEI_NOVARTIS" "user:cfo-approvals@novartis" "treasury-authorisation-v1" "CFO co-sign"
sign_for_lei "$LEI_NOVARTIS" "user:treasury@novartis"      "treasury-authorisation-v1" "prior settlement run"
echo

echo "B · Lonza ($LEI_LONZA)"
sign_for_lei "$LEI_LONZA" "qp:lonza-visp-qp-14"  "gmp-batch-release-v1" "batch LZ-API-2026-11-B4421"
sign_for_lei "$LEI_LONZA" "qp:lonza-basel-qp-07" "gmp-batch-release-v1" "batch LZ-API-2026-11-B4453"
sign_for_lei "$LEI_LONZA" "qp:lonza-visp-qp-14"  "gmp-batch-release-v1" "batch LZ-API-2026-12-B4468"
echo

echo "C · Clariant ($LEI_CLARIANT)"
sign_for_lei "$LEI_CLARIANT" "user:logistics@clariant" "chain-of-custody-v1" "ship → Barry Callebaut, Kilchberg"
sign_for_lei "$LEI_CLARIANT" "user:logistics@clariant" "chain-of-custody-v1" "ship → Emmi AG, Luzern"
sign_for_lei "$LEI_CLARIANT" "user:logistics@clariant" "chain-of-custody-v1" "ship → Migros Industrie"
sign_for_lei "$LEI_CLARIANT" "user:qa@clariant"        "chain-of-custody-v1" "COA release · batch HSE10-11"
sign_for_lei "$LEI_CLARIANT" "user:logistics@clariant" "chain-of-custody-v1" "ship → Richemont Fragrances"
sign_for_lei "$LEI_CLARIANT" "user:logistics@clariant" "chain-of-custody-v1" "ship → Bachem, Bubendorf"
echo

echo "D · Zurich Insurance ($LEI_ZURICH)"
sign_for_lei "$LEI_ZURICH" "user:reinsurance-settlements@zurich" "reinsurance-settlement-v1" "prior Swiss Re settlement"
sign_for_lei "$LEI_ZURICH" "user:claims-ops@zurich"              "claim-attestation-v1"      "claim attestation"
sign_for_lei "$LEI_ZURICH" "user:reinsurance-settlements@zurich" "reinsurance-settlement-v1" "prior Munich Re settlement"
echo

echo "Done. Open https://demo.raetia.swiss and the timelines should be populated."
