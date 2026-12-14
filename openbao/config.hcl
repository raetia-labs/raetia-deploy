# OpenBao production config for Raetia PoC VPS.
#
# Storage: raft (on-disk, single node — can grow to multi-node later).
# Listener: TCP on the internal docker network; no TLS at this layer because
#           Caddy fronts us. The OpenBao API is never exposed to the internet.

storage "raft" {
  path    = "/openbao/data"
  node_id = "raetia-core-01"
}

listener "tcp" {
  address     = "0.0.0.0:8200"
  tls_disable = "true"
}

api_addr     = "http://openbao:8200"
cluster_addr = "http://openbao:8201"

ui = false

# OpenBao has dropped support for the `disable_mlock` directive; mlock is
# off by default. Protect the host by encrypting swap (ubuntu's
# unattended-upgrades-friendly path) or disabling swap entirely.
