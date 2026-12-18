# Raetia service policy — attached to the service token that lives in
# /opt/raetia-deploy/.env. Apply on the VPS:
#
#   bao policy write raetia-service /opt/raetia-deploy/scripts/openbao-service-policy.hcl
#
# After update, mint a fresh token (the existing one picks the new policy
# up on next operation, but minting is cheaper to reason about):
#
#   bao token create -policy=raetia-service -period=72h -display-name=raetia-service
#
# Rotate the token in .env, then: docker compose up -d --force-recreate service

# --- transit ---------------------------------------------------------------
# One transit key per tenant-key pair. Create, sign, verify arbitrary bytes.
# The glob "tenant-*" matches tenant-<uuid>-key-<uuid> names produced by
# key_name() in src/openbao.rs.
path "transit/keys/tenant-*" {
  capabilities = ["create", "read", "update", "list"]
}
path "transit/sign/tenant-*" {
  capabilities = ["create", "update"]
}
path "transit/verify/tenant-*" {
  capabilities = ["create", "update"]
}

# --- pki -------------------------------------------------------------------
# Stage 8A boots the PKI mount; Stage 8B starts calling sign/tenant-signer.
# Grant the capabilities now so no policy churn when the Rust side ships.
path "pki/sign/tenant-signer" {
  capabilities = ["create", "update"]
}
# For verification / discovery flows — the service may need to fetch the
# CA cert to serve on /.well-known/raetia-ca-root.pem (task #5).
path "pki/cert/ca" {
  capabilities = ["read"]
}
path "pki/ca/pem" {
  capabilities = ["read"]
}

# --- token self-management -------------------------------------------------
# For the periodic self-renewal loop that keeps the 72h token alive.
path "auth/token/lookup-self" {
  capabilities = ["read"]
}
path "auth/token/renew-self" {
  capabilities = ["update"]
}

# --- sys self-check --------------------------------------------------------
# For the startup transit mount self-check in src/openbao.rs. Read-only.
path "sys/mounts" {
  capabilities = ["read"]
}
path "sys/mounts/transit" {
  capabilities = ["read"]
}
