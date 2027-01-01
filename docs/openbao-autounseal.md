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
  ├─ for each shard: `docker exec raetia-openbao-1 bao operator unseal KEY` (argv)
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

## One-time Infomaniak setup (operator's laptop)

Done once on the laptop before the VPS install. If you're rebuilding from
scratch or onboarding a new operator, walk through all five steps. If the
Barbican KMS already exists (check: `openstack --os-cloud=raetia-kms
secret list -f json` from the laptop returns a non-empty list), skip to
"VPS install".

### A. Order the Infomaniak Public Cloud product

Infomaniak manager → `manager.infomaniak.com/v3/2660913/ng/public-cloud`
→ **Order** → pick "Public Cloud" at the lowest resource tier. A product
named "Raetia" (or whatever you choose) is created in the account's
billing container. It goes operational within minutes; you'll get a
"Public Cloud - Raetia : operational since …" email.

Note: this is just the billing shell — there's no OpenStack project yet.
Billing starts immediately (the free CHF 0 grace period expired by
2026-12-31). Barbican + one application credential costs a few CHF/month
at most.

### B. Create the OpenStack project inside the product

In the same Public Cloud dashboard, click the 3-dots menu on your Raetia
row → **Projects** → **New project**. Fill:

- **Project name**: `raetia-kms`
- **Access name**: leave as the auto-generated `PCU-XXXXXXX`
- **Description**: `Barbican KMS for OpenBao Shamir-shard auto-unseal`
- **OpenStack access password**: choose `Create now` (not "Send procedure
  by email"), type a strong password meeting the shown rules (1 lower / 1
  upper / 1 digit / 1 special / 8 chars min).

**Save the password to 1Password immediately** as "Infomaniak OpenStack —
raetia-kms" before clicking Create. You won't see it again on-screen
after creation, and the VPS never needs it — but you'll need it on the
laptop for the next two steps.

The resulting project has an Infomaniak project ID (`57008` here), an
OpenStack project ID (`PCP-XXXXXXX`), and a user ID (`PCU-XXXXXXX`).

### C. Configure `~/.config/openstack/clouds.yaml` on the laptop

From the project's dashboard → 3-dots menu on the PCU access row →
**Download the clouds.yaml file**. The file lands in `~/Downloads/` as
`PCU-XXXXXXX-clouds.yaml`. Move it into the standard location:

```zsh
mkdir -p ~/.config/openstack
mv ~/Downloads/PCU-*-clouds.yaml ~/.config/openstack/clouds.yaml
```

Optionally, rename the default keys (`PCP-XXXXXXX-dc3-a`, `…-dc4-a`) to
friendly aliases (`raetia-kms`, `raetia-kms-zurich`) so CLI invocations
read naturally. The file carries no secret (password field is empty) —
you supply the password via `OS_PASSWORD` env var or the interactive
prompt.

Smoke-test auth from the laptop (one-time `openstackclient` install):

```zsh
brew install openstackclient    # or: pipx install python-openstackclient

read -s "OS_PASSWORD?OpenStack password: "; export OS_PASSWORD; echo
openstack --os-cloud=raetia-kms catalog list --format value -c Name -c Type
# expected output includes: identity, key-manager (that's Barbican), compute, ...
```

If `key-manager` is in the catalogue, Barbican is available on this
project. If it's missing, check the dashboard — some Infomaniak account
tiers hide Barbican behind an additional enable step.

### D. Create a scoped Application Credential

Scope it to Barbican `creator` only so if the VPS is compromised the
attacker gets read/write on Barbican, not whole-project access:

```zsh
openstack --os-cloud=raetia-kms application credential create \
  raetia-openbao-autounseal \
  --description "VPS auto-unseal — reads OpenBao Shamir shards from Barbican at boot" \
  --role creator \
  --format yaml
```

The `Secret` field is shown **once, right now, never again**. Copy both
`ID` (credential UUID) and `Secret` (86-char value) into a new 1Password
entry called "Raetia Barbican app-credential". If you lose the secret
you rotate the credential — there's no recovery.

Also save the `ID` in memory notes (`raetia-infra.md`): this is what the
VPS-side clouds.yaml will carry as `application_credential_id`. The
secret stays in 1Password only.

### E. Upload 3 of 5 Shamir shards to Barbican

From 1Password → "Raetia OpenBao — root" — pick any 3 of the 5 unseal
keys (not the root token, not the service token). The other 2 stay
offline in 1Password as break-glass.

```zsh
# Prove the app credential itself works before trusting it with secrets
unset OS_PASSWORD
export OS_AUTH_TYPE=v3applicationcredential
export OS_APPLICATION_CREDENTIAL_ID=<UUID from step D>
export OS_AUTH_URL=https://api.pub1.infomaniak.cloud/identity/v3
export OS_REGION_NAME=dc3-a
export OS_INTERFACE=public
export OS_IDENTITY_API_VERSION=3
read -s "OS_APPLICATION_CREDENTIAL_SECRET?Barbican app-cred secret: "
export OS_APPLICATION_CREDENTIAL_SECRET; echo
openstack secret list -f json
# expected: []  (auth works, nothing stored yet)

# Silent-read the 3 shards (no echo, no shell history, no ps-visible argv)
read -s "S1?Shamir shard 1: "; echo
read -s "S2?Shamir shard 2: "; echo
read -s "S3?Shamir shard 3: "; echo

# Write to a 0700 tmpfile just long enough to upload
umask 077
tmpfile=$(mktemp -t raetia-shards)
printf '%s\n%s\n%s\n' "$S1" "$S2" "$S3" > "$tmpfile"

openstack secret store \
  --name raetia-openbao-unseal-shards \
  --payload-content-type text/plain \
  --file "$tmpfile"

# Scrub tmpfile and shell variables immediately
rm -P "$tmpfile" 2>/dev/null || rm "$tmpfile"
unset S1 S2 S3 tmpfile
```

The output prints `Secret href` — a URL ending in a UUID. Record the
UUID in memory (`raetia-infra.md`) and in the fetcher script's
`SECRET_HREF` constant. You've now got everything the VPS needs.

Verify the round-trip works before moving to the VPS:

```zsh
HREF=<Secret href from above>
openstack secret get --payload "$HREF" --payload_content_type text/plain -f value \
  | awk '{ printf "line %d: len=%d\n", NR, length }'
# expected: three lines, each len=44 (for OpenBao's unpadded-base64 33-byte shards)
```

If you see 3 lines of expected length, the Barbican side is done. Move
on to the VPS.

## VPS install (one-time)

Assumes the VPS already has Docker, OpenBao configured in raft mode, and
`/opt/raetia-deploy` cloned. SSH in as the `raetia` user (passwordless
sudo is already configured by the bootstrap); every step below uses
`sudo` explicitly so it's clear which needs elevation. No one logs in
as root directly.

### 1. Install the OpenStack CLI

```bash
sudo apt-get update
sudo apt-get install -y python3-openstackclient python3-barbicanclient
```

Verify (no sudo needed):

```bash
openstack --version
# expected: openstack 6.x or newer with "barbican" entry in `openstack --help`
```

### 2. Write `/etc/openstack/clouds.yaml` (0600 root:root)

This file carries the application credential ID and secret. It never goes
to git. Create the directory with 0700 root-only perms (so even `ls`
refuses for the `raetia` user), then open an editor under sudo and paste
the YAML. You'll replace `PASTE_FROM_1PASSWORD` with the 86-char
**application_credential_secret** from 1Password → "Raetia Barbican
app-credential" → `secret` field. That is NOT the OpenStack user password
— they're two different secrets. The user password only exists on the
operator's laptop. The VPS uses the scoped application credential and
knows nothing about the user login.

```bash
sudo install -d -m 0700 -o root -g root /etc/openstack
sudo nano /etc/openstack/clouds.yaml
```

Paste:

```yaml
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
```

Save (`Ctrl-O`, `Enter`, `Ctrl-X`), then lock the file down:

```bash
sudo chmod 0600 /etc/openstack/clouds.yaml
sudo chown root:root /etc/openstack/clouds.yaml
sudo ls -la /etc/openstack/clouds.yaml
# expected: -rw------- 1 root root  <size>  <date>
```

Smoke-test auth without touching OpenBao yet. `sudo` is required because
only root can read the file:

```bash
sudo openstack --os-cloud=raetia-barbican secret list -f json
# expected: one entry — raetia-openbao-unseal-shards at
# https://api.pub1.infomaniak.cloud/keymanager/v1/secrets/19025d00-...
```

### 3. Install the fetcher script and systemd unit

```bash
sudo install -m 0755 -o root -g root \
  /opt/raetia-deploy/scripts/openbao-autounseal.sh \
  /usr/local/bin/openbao-autounseal.sh

sudo install -m 0644 -o root -g root \
  /opt/raetia-deploy/systemd/openbao-autounseal.service \
  /etc/systemd/system/openbao-autounseal.service

sudo systemctl daemon-reload
```

### 4. Enable on boot + test now

```bash
sudo systemctl enable openbao-autounseal.service
sudo systemctl start openbao-autounseal.service
sudo journalctl -u openbao-autounseal.service --no-pager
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
sudo systemctl start openbao-autounseal.service
sudo journalctl -u openbao-autounseal.service --no-pager -n 30
curl -s https://api.raetia.swiss/health
```

(`docker restart` doesn't need sudo because the `raetia` user is in the
`docker` group.)

Expected: journal shows "fetching Shamir shards from Barbican", "received
3 shards", "OpenBao unsealed successfully". `/health` returns
`{"db":true,"status":"healthy"}` within ~5s. Live-fire on 2027-01-01
measured ~4s from `systemctl start` to unsealed.

### Live-fire lessons (2027-01-01)

Two bugs shaped the final working script:

1. **Shard passed via stdin had a trailing newline.** The first version
   of the script piped each shard into `bao operator unseal -` to keep the
   key out of argv. OpenBao 2.x's `-` reader includes the trailing \n, so
   the Vault REST API validator saw a 45-char input and rejected it with
   `'key' must be a valid hex or base64 string` (HTTP 400). Fix: pass as
   argv — `docker exec CONTAINER bao operator unseal "$shard"`. The key is
   briefly visible via `ps` inside the container for the ~100ms per call;
   accepted because no other processes run inside that container and the
   Docker daemon is root-only.

2. **`scripts/openbao-unseal.sh` (the manual break-glass script) calls
   `bao` on the host.** The `bao` binary isn't installed on the VPS host
   — it only lives inside the openbao container. Manual unseal must use
   `docker exec -it raetia-openbao-1 bao operator unseal` three times
   interactively. Follow-up PR to fix that script tracked in memory.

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
