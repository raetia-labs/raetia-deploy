# raetia-deploy

Infrastructure and bootstrap for the Raetia PoC VPS.

- Target: Infomaniak VPS Lite, Ubuntu 26.04 LTS, 4 vCPU / 8 GB / 160 GB
- Stack: Docker Compose — Postgres 16 + OpenBao + raetia-service + Caddy
- TLS: Let's Encrypt via Caddy, DNS pointed at this host
- Secrets: in `.env` (never committed); see `.env.example`

## First-time setup (from a fresh Ubuntu 26.04 VPS)

```sh
# as root over SSH (fresh VPS)
curl -fsSL https://raw.githubusercontent.com/raetia-labs/raetia-deploy/main/bootstrap/00_system.sh | bash
# the script will:
#   - update + unattended-upgrades
#   - install docker + compose plugin
#   - create 'raetia' non-root user with your SSH key
#   - UFW: allow 22, 80, 443; deny rest
#   - install fail2ban
#   - clone this repo into /opt/raetia-deploy
#   - print next-steps

# then, as the 'raetia' user:
ssh raetia@<ip>
cd /opt/raetia-deploy
cp .env.example .env    # edit values
docker compose up -d    # starts postgres, openbao, caddy, service
```

## Layout

```
compose/        docker-compose.yml + service-specific overrides
bootstrap/      server hardening + first-time VPS setup scripts
caddy/          Caddyfile (reverse proxy + Let's Encrypt)
openbao/        OpenBao config (dev + prod)
postgres/       Postgres init + healthcheck
.env.example    all tunables
```

## License

Apache 2.0.
