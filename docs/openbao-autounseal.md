# OpenBao auto-unseal on VPS boot — runbook

Replaces the 60-second "paste 3 unseal keys" interruption on every container
restart with an unattended boot-time unseal that fetches 3 of 5 Shamir shards
from Infomaniak Barbican (an OpenStack Key Manager service).

Shipped for Task #17 on 2027-01-01.

## Architecture

```
VPS boot
  ↓
docker.service comes up
  ↓
raetia-openbao-1 container starts (sealed)
  ↓
openbao-autounseal.service (systemd oneshot) fires
  ↓
/usr/local/bin/openbao-autounseal.sh
  ├─ waits for container + bao HTTP
  ├─ if already unsealed → exit 0
  ├─ openstack --os-cloud=raetia-barbican secret get → 3 shards
  ├─ for each shard: `bao operator unseal -` via docker exec stdin
  └─ verify sealed=false, exit 0
  ↓
raetia-service (compose restart policy) reconnects
  ↓
api.raetia.swiss/health = 200 within ~30 s of boot
```

**What's on the VPS vs what's in Barbican vs what's in 1Password:**

| Thing | VPS | Barbican | 1Password |
| --- | --- | --- | --- |
| 3 unseal shards | no | yes | yes (same 3) |
| Other 2 unseal shards (break-glass) | no | no | yes |
| OpenBao root token | no | no | yes ("Raetia OpenBao — root") |
| OpenStack Application Credential ID + secret | `/etc/openstack/clouds.yaml` (0600 root) | n/a | yes ("Raetia Barbican app-credential") |
| User password for the Infomaniak Public Cloud project | no | n/a | yes ("Infomaniak OpenStack — raetia-kms") |

If the VPS is ever compromised, the attacker holds the application credential
scoped to Barbican `creator`. They can read the 3 shards — which by themselves
don't unseal OpenBao (3 of 5 threshold, but the attacker has all 3 that went
to Barbican, so actually yes they can). This is the accepted trade-off for
unattended boot. Mitigations:

1. Shards in Barbican rotate only with OpenBao unseal-key rotation, which is
   itself an operator-attended event — not a silent background rotation.
2. The 2 of 5 break-glass shards stay offline in 1Password. If the Barbican
   side is somehow wiped or the app credential revoked, operator uses any 3
   of the 5 from 1Password via the interactive `scripts/openbao-unseal.sh`.
3. `access_rules` on the app credential can further restrict it to GET on
   exactly one secret UUID — see § Future hardening below.

## VPS install (one-time, run as root)

Assumes the VPS already has Docker, OpenBao configured in raft mode, and
`/opt/raetia-deploy` cloned. Everything else is this runbook.

### 1. Install the OpenStack CLI

```bash
apt-get update
apt-get install -y python3-openstackclient python3-barbicanclient
```

Verify:

```bash
openstack --version
# expected: openstack 6.x or newer with "barbican" entry in `openstack --help`
```

### 2. Write `/etc/openstack/clouds.yaml` (0600 root:root)

This file carries the application credential ID and secret. It never goes
to git. Copy the template and fill the secret from 1Password ("Raetia
Barbican app-credential"):

```bash
install -d -m 0700 -o root -g root /etc/openstack
cat > /etc/openstack/clouds.yaml <<'YAML'
clouds:
  raetia-barbican:
    auth_type: v3applicationcredential
    auth:
      auth_url: https://api.pub1.infomaniak.cloud/identity/v3
      application_credential_id: d8ea6aa46560427ab0540a03cf120710
      application_credential_secret: PASTE_FROM_1PASSWORD
    identity_api_version: 3
    interface: public
    region_name: dc3-a
YAML
chmod 0600 /etc/openstack/clouds.yaml
chown root:root /etc/openstack/clouds.yaml
```

Replace `PASTE_FROM_1PASSWORD` with the 86-char application_credential_secret.

Smoke-test auth without touching OpenBao yet:

```bash
openstack --os-cloud=raetia-barbican secret list -f json
# expected: [] with one secret listed (raetia-openbao-unseal-shards)
```

### 3. Install the fetcher script and systemd unit

```bash
install -m 0755 -o root -g root \
  /opt/raetia-deploy/scripts/openbao-autounseal.sh \
  /usr/local/bin/openbao-autounseal.sh

install -m 0644 -o root -g root \
  /opt/raetia-deploy/systemd/openbao-autounseal.service \
  /etc/systemd/system/openbao-autounseal.service

systemctl daemon-reload
```

### 4. Enable on boot + test now

```bash
systemctl enable openbao-autounseal.service
systemctl start openbao-autounseal.service
journalctl -u openbao-autounseal.service --no-pager
```

Expected journal (abridged):

```
[openbao-autounseal] waiting for container raetia-openbao-1 (up to 120s)
[openbao-autounseal] waiting for OpenBao HTTP to respond
[openbao-autounseal] OpenBao already unsealed — nothing to do
```

The "already unsealed" short-circuit fires because the container is running
and was manually unsealed. That's the idempotent path — successful no-op.

### 5. Real test: restart OpenBao and watch auto-unseal

```bash
docker restart raetia-openbao-1
sleep 2
systemctl start openbao-autounseal.service
journalctl -u openbao-autounseal.service --no-pager -n 30
curl -s https://api.raetia.swiss/health
```

Expected: journal shows "fetching Shamir shards from Barbican" and
"OpenBao unsealed successfully". `/health` returns 200 within ~30s.

## Rotation — OpenBao unseal keys

Happens on `openbao-init.sh` re-runs (rare). When it does:

1. New 5 shards appear on stdout of the re-init.
2. Update 1Password entry "Raetia OpenBao — root" with all 5 new shards.
3. On laptop, re-upload 3 of 5 to Barbican (overwriting the existing
   secret at UUID `19025d00-…`):

```zsh
# From laptop, OpenStack CLI authenticated as raetia-kms user
openstack --os-cloud=raetia-kms secret delete \
  https://api.pub1.infomaniak.cloud/keymanager/v1/secrets/19025d00-1863-40b7-9e24-d59a5ca910c8

# Upload the 3 new shards — follow the same read -s / mktemp / secret store
# flow in raetia-service/docs/DEPLOY.md § OpenBao auto-unseal
# (the new URL's UUID will change; update SECRET_HREF in
# scripts/openbao-autounseal.sh and re-deploy raetia-deploy).
```

4. On VPS, `systemctl start openbao-autounseal.service` to confirm the
   new shards work.

## Rotation — OpenStack Application Credential

Expire / rotate annually (or immediately on any VPS compromise suspicion):

```bash
# On laptop:
openstack --os-cloud=raetia-kms application credential delete raetia-openbao-autounseal
openstack --os-cloud=raetia-kms application credential create \
  raetia-openbao-autounseal \
  --description "VPS auto-unseal rotation $(date -I)" \
  --role creator \
  --format yaml
```

Copy the new `id` + `secret` to the 1Password entry. On the VPS, update
`/etc/openstack/clouds.yaml` with the new ID and secret. Run
`systemctl start openbao-autounseal.service` to confirm.

## Future hardening — `access_rules` on the application credential

The current credential has `Access Rules: []` — it can call any OpenStack
API the `creator` role permits. Tighten to GET on exactly one Barbican
secret UUID:

```bash
openstack --os-cloud=raetia-kms application credential create \
  raetia-openbao-autounseal-scoped \
  --description "Boot-time unseal — READ ONLY on one secret" \
  --role creator \
  --access-rules '[
    {"method": "GET", "path": "/v1/secrets/19025d00-1863-40b7-9e24-d59a5ca910c8", "service": "key-manager"},
    {"method": "GET", "path": "/v1/secrets/19025d00-1863-40b7-9e24-d59a5ca910c8/payload", "service": "key-manager"}
  ]'
```

Then swap the credential on the VPS and delete the old broader one.
Infomaniak's Keystone version must support Access Rules API (most current
Yoga+ do); confirm before relying on this.

## What this runbook doesn't cover

- **HA**: if the VPS is down, nothing else restarts it. This auto-unseal
  only helps for routine reboots — OS upgrades, OpenBao image bumps,
  occasional crash recovery. A true HA story is Phase C·H (parked).
- **Barbican unreachable**: if Infomaniak Barbican is down at boot, the
  script exits nonzero and OpenBao stays sealed. `openbao-seal-watch.yml`
  (raetia-service/.github/workflows) alerts kChat + email within 5 min,
  giving the operator a chance to fall back to `scripts/openbao-unseal.sh`
  with any 3 of the 5 shards from 1Password.
- **Disaster recovery**: if both Barbican and 1Password are gone, the
  vault is unrecoverable. That's true for any Shamir-based vault —
  auto-unseal doesn't change the worst-case story.
