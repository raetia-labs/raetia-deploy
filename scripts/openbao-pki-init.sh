#!/usr/bin/env bash
#
# Phase B·E1a Stage 2 — one-time: bring up OpenBao's PKI secrets engine
# and import our existing Raetia Root CA into it. The fingerprint does
# NOT change: we pass the exact cert bytes OpenBao stores internally,
# so pilots that pinned our SHA-256 fingerprint keep validating without
# rotation.
#
# After this runs, the on-disk CA files in /opt/raetia-deploy/data/pki/
# are still the trust anchor pilots pin, but they become reference
# copies — the live CA material OpenBao uses is the imported bundle.
# Phase C deprecates the on-disk files entirely.
#
# Usage (on the VPS, after `bao login` as root):
#   bash /opt/raetia-deploy/scripts/openbao-pki-init.sh
#
# Idempotent: skips enable + import if already configured, re-writes the
# role every time (so the role template is kept in sync with the script).

set -euo pipefail

PKI_MOUNT="${PKI_MOUNT:-pki}"
PKI_DIR="${PKI_DIR:-/opt/raetia-deploy/data/pki}"
CA_CERT="$PKI_DIR/raetia-ca-root.pem"
CA_KEY="$PKI_DIR/raetia-ca-root.key.pem"
MAX_LEASE_TTL="${MAX_LEASE_TTL:-87600h}"        # 10 years, matches root cert
TENANT_CERT_TTL="${TENANT_CERT_TTL:-17520h}"    # 2 years, matches on-disk pki module default

COMPOSE="docker compose -f /opt/raetia-deploy/compose/docker-compose.yml --env-file /opt/raetia-deploy/.env"
bao() { $COMPOSE exec -T openbao bao "$@"; }

# --- sanity -----------------------------------------------------------------
if [ ! -r "$CA_CERT" ] || [ ! -r "$CA_KEY" ]; then
  echo "ERROR: CA files not readable at $PKI_DIR"              >&2
  echo "       expected $CA_CERT and $CA_KEY — run ca-init.sh first." >&2
  exit 1
fi
if ! bao token lookup >/dev/null 2>&1; then
  echo "ERROR: OpenBao not reachable, or current shell not logged in." >&2
  echo "       run: $COMPOSE exec openbao bao login -no-print"          >&2
  exit 1
fi

# --- 1. enable the pki engine (idempotent) ---------------------------------
echo "=== 1. enable pki secrets engine at $PKI_MOUNT/ ==="
if bao secrets list -format=json 2>/dev/null | jq -e --arg p "${PKI_MOUNT}/" '.[$p]' >/dev/null; then
  echo "  already enabled"
else
  bao secrets enable -path="$PKI_MOUNT" pki
  echo "  enabled"
fi

# --- 2. tune max lease TTL --------------------------------------------------
echo "=== 2. tune max_lease_ttl=$MAX_LEASE_TTL ==="
bao secrets tune -max-lease-ttl="$MAX_LEASE_TTL" "$PKI_MOUNT"

# --- 3. import existing CA (idempotent) ------------------------------------
# The cert + key must be submitted as a single PEM bundle to
# POST /pki/config/ca. OpenBao parses both and installs them.
echo "=== 3. import Raetia Root CA bundle (fingerprint preserved) ==="

# Compute the fingerprint of our on-disk cert so we can tell whether OpenBao
# already has the same material.
disk_fp=$(openssl x509 -in "$CA_CERT" -noout -fingerprint -sha256 | sed 's/^.*=//')
echo "  on-disk fingerprint:  $disk_fp"

existing=$(bao read -field=certificate "$PKI_MOUNT/cert/ca" 2>/dev/null || true)
if [ -n "$existing" ]; then
  current_fp=$(printf '%s' "$existing" | openssl x509 -noout -fingerprint -sha256 | sed 's/^.*=//')
  echo "  openbao fingerprint:  $current_fp"
  if [ "$disk_fp" = "$current_fp" ]; then
    echo "  already imported — skipping"
  else
    echo "ERROR: OpenBao PKI already has a DIFFERENT CA installed."     >&2
    echo "       Expected fingerprint $disk_fp, found $current_fp."     >&2
    echo "       Refusing to overwrite — this would break every pilot" >&2
    echo "       that pinned a different fingerprint."                  >&2
    exit 1
  fi
else
  # Submit the bundle. OpenBao expects cert + key concatenated in one PEM blob.
  bundle=$(cat "$CA_CERT" "$CA_KEY")
  # Pipe through stdin to avoid putting the key on the command line.
  printf '%s' "$bundle" \
    | bao write "$PKI_MOUNT/config/ca" pem_bundle=-
  echo "  imported"
fi

# --- 4. set the issuing URLs (so leaf certs carry AIA/CDP pointers) --------
echo "=== 4. configure URLs (AIA, CDP, OCSP pointers) ==="
bao write "$PKI_MOUNT/config/urls" \
  issuing_certificates="https://api.raetia.swiss/.well-known/raetia-ca-root.pem" \
  crl_distribution_points="https://api.raetia.swiss/.well-known/raetia-ca-crl.pem"

# --- 5. (re-)write the tenant-signer role ----------------------------------
# This is what the service hits via /pki/sign/tenant-signer when it issues
# a tenant cert. The role template is permissive on domains (we use SAN URIs
# pointing to GLEIF records, not DNS names), tight on usage.
#
# Stage 8B will submit CSRs whose subject looks like:
#   CN=<legal_name>, O=<legal_name>, C=CH,
#   2.5.4.97=LEIXG-<lei>
# Allow_any_name is TRUE because 'legal_name' is free text. The CA's real
# authority is that we only issue to CSRs whose public key was created in
# our transit mount, and we ensure the subject fields are populated from
# the GLEIF record we already validated at tenant creation.
echo "=== 5. (re)write tenant-signer role ==="
bao write "$PKI_MOUNT/roles/tenant-signer" \
  allow_any_name=true \
  enforce_hostnames=false \
  allow_bare_domains=true \
  server_flag=false \
  client_flag=false \
  code_signing_flag=false \
  email_protection_flag=false \
  key_type=any \
  key_bits=0 \
  signature_bits=0 \
  use_csr_common_name=true \
  use_csr_sans=true \
  require_cn=true \
  max_ttl="$TENANT_CERT_TTL" \
  ttl="$TENANT_CERT_TTL" \
  no_store=false \
  ou="Tenant" \
  organization="Raetia Labs AG" \
  country="CH"

echo
echo "────────────────────────────────────────────────────────────"
echo "OpenBao PKI engine ready at mount $PKI_MOUNT/"
echo
echo "  CA cert SHA-256  : $disk_fp"
echo "  tenant-signer TTL: $TENANT_CERT_TTL"
echo "  issuing URL      : https://api.raetia.swiss/.well-known/raetia-ca-root.pem"
echo
echo "Next: Stage 8B wires the Rust service to submit tenant CSRs via"
echo "      /pki/sign/tenant-signer."
echo "────────────────────────────────────────────────────────────"
