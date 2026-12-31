# raetia-deploy

Infrastructure and bootstrap for the Raetia PoC VPS.

- Target: Infomaniak VPS Lite, Ubuntu 26.04 LTS, 4 vCPU / 8 GB / 160 GB
- Stack: Docker Compose — Postgres 16 + OpenBao + raetia-service + Caddy + Coraine (NGSI-LD broker)
- TLS: Let's Encrypt via Caddy, DNS pointed at this host
- Secrets: in `.env` (never committed); see `.env.example`

## Public endpoints

| Host | What it is |
|---|---|
| `api.raetia.swiss` | The service. OpenAPI 3.1 at `/openapi.json`; Swagger UI at `/docs`. Writes require `X-Raetia-Key`; verify + read are public. |
| `demo.raetia.swiss` | **Public sandbox** (Phase C·P2). No login. Each visitor gets a UUID in `localStorage` → an isolated tenant service-side. Caps: `SANDBOX_MAX_KEYS=20`, `SANDBOX_MAX_SIGNS_PER_KEY=200`. |
| `broker.raetia.swiss` | Coraine NGSI-LD context broker. GET is public; POST/PATCH/DELETE require `X-Raetia-Broker-Key`. |

See `raetia-website/how-it-works.html` for a figurative walkthrough of what the demo shows.

## Caddy reload after a sites.d change

`caddy/sites.d/*.caddy` is bind-mounted read-only into the running container; a `git pull` on the VPS updates the file on disk but Caddy keeps serving its last-loaded config. The deploy workflow handles this automatically — on every push to `main` it diffs the pull, and if any `caddy/sites.d/*.caddy` or `caddy/Caddyfile` changed, runs `docker exec raetia-caddy-1 caddy reload --config /etc/caddy/Caddyfile` (zero-downtime). Env-var changes in `compose/docker-compose.yml` still need a `--force-recreate caddy` because `caddy reload` re-reads the file but not the container's env block.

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
