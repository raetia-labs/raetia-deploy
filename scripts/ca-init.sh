#!/usr/bin/env bash
#
# One-time bootstrap for the Raetia Root CA.
#
# Generates an Ed25519 CA keypair + self-signed root certificate and writes
# them to /opt/raetia-deploy/data/pki/. Idempotent: refuses to overwrite an
# existing CA (you don't want that — it would invalidate every tenant cert
# the old CA ever issued). To rotate the CA, you need to re-issue every
# tenant cert under the new one; that's a Phase B·H operation with a proper
# plan.
#
# Why local file and not OpenBao transit for the CA key: Phase B is a PoC,
# OpenBao already holds tenant signing keys so the attack surface is already
# bounded by the service host, and using transit to sign arbitrary DER (as
# required for X.509 issuance) means hand-assembling TBSCertificate +
# signature — real work that doesn't change the trust posture materially
# for Phase B. Phase C migrates this to OpenBao's PKI secrets engine or
# an HSM-backed CA, at which point the trust anchor stays the same (same
# root cert, same fingerprint) and tenant certs issued under the old key
# keep validating until their natural expiry.
#
# Usage (on the VPS):
#   sudo bash /opt/raetia-deploy/scripts/ca-init.sh

set -euo pipefail

PKI_DIR="${PKI_DIR:-/opt/raetia-deploy/data/pki}"
CA_KEY="$PKI_DIR/raetia-ca-root.key.pem"
CA_CERT="$PKI_DIR/raetia-ca-root.pem"

CA_CN="${CA_CN:-Raetia Root CA}"
CA_O="${CA_O:-Raetia Labs AG}"
CA_C="${CA_C:-CH}"
CA_DAYS="${CA_DAYS:-3650}"      # 10 years for the root

mkdir -p "$PKI_DIR"
chmod 0750 "$PKI_DIR"

if [ -f "$CA_KEY" ] || [ -f "$CA_CERT" ]; then
  echo "ERROR: Raetia Root CA already exists in $PKI_DIR" >&2
  echo "       Delete those files and re-run only if you know what you are doing." >&2
  exit 1
fi

if ! command -v openssl >/dev/null 2>&1; then
  echo "ERROR: openssl not found on PATH" >&2
  exit 1
fi

echo "generating Ed25519 keypair for Raetia Root CA…"
openssl genpkey -algorithm ed25519 -out "$CA_KEY" >/dev/null
chmod 0400 "$CA_KEY"

echo "issuing self-signed root certificate (validity ${CA_DAYS}d)…"
openssl req -x509 -new -key "$CA_KEY" -out "$CA_CERT" -days "$CA_DAYS" \
  -subj "/C=${CA_C}/O=${CA_O}/CN=${CA_CN}" \
  -addext "basicConstraints=critical,CA:TRUE,pathlen:1" \
  -addext "keyUsage=critical,keyCertSign,cRLSign" \
  -addext "subjectKeyIdentifier=hash" \
  >/dev/null
chmod 0644 "$CA_CERT"

echo
echo "────────────────────────────────────────────────────────────"
echo "Raetia Root CA ready."
echo
echo "  private key: $CA_KEY  (0400)"
echo "  root cert  : $CA_CERT  (0644, publishable)"
echo
echo "Fingerprint (SHA-256):"
openssl x509 -in "$CA_CERT" -noout -fingerprint -sha256 | sed 's/^/  /'
echo
echo "Subject:"
openssl x509 -in "$CA_CERT" -noout -subject | sed 's/^/  /'
echo
echo "The cert will be served at:  https://api.raetia.swiss/.well-known/raetia-ca-root.pem"
echo "once the service is wired to it (task #5)."
echo "────────────────────────────────────────────────────────────"
