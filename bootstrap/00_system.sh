#!/usr/bin/env bash
# First-time bootstrap for a fresh Ubuntu 26.04 VPS (Infomaniak VPS Lite).
#
# Run as the default `ubuntu` user over SSH:
#   curl -fsSL https://raw.githubusercontent.com/raetia-labs/raetia-deploy/main/bootstrap/00_system.sh \
#     | sudo bash
#
# Idempotent — safe to re-run.

set -euo pipefail

echo "[1/9] apt update + upgrade"
export DEBIAN_FRONTEND=noninteractive
apt-get update -q
apt-get -yq upgrade

echo "[2/9] base packages"
apt-get -yq install \
  ca-certificates curl gnupg git ufw fail2ban unattended-upgrades \
  rsync htop jq zsh vim

# cosign for verifying cosign-signed container images from GHCR
if ! command -v cosign >/dev/null 2>&1; then
  COSIGN_VER="2.4.1"
  curl -fsSL -o /usr/local/bin/cosign \
    "https://github.com/sigstore/cosign/releases/download/v${COSIGN_VER}/cosign-linux-amd64"
  chmod +x /usr/local/bin/cosign
fi

echo "[3/9] 4 GB swapfile"
if [ ! -f /swapfile ]; then
  fallocate -l 4G /swapfile
  chmod 600 /swapfile
  mkswap /swapfile
  swapon /swapfile
  echo "/swapfile none swap sw 0 0" >> /etc/fstab
  # less aggressive swapping; OpenBao and Postgres prefer RAM
  sysctl -w vm.swappiness=10
  echo "vm.swappiness=10" > /etc/sysctl.d/99-raetia-swappiness.conf
fi

echo "[4/9] unattended-upgrades"
dpkg-reconfigure -f noninteractive unattended-upgrades

echo "[5/9] UFW firewall"
ufw --force reset
ufw default deny incoming
ufw default allow outgoing
ufw allow 22/tcp
ufw allow 80/tcp
ufw allow 443/tcp
ufw --force enable

echo "[6/9] fail2ban"
systemctl enable --now fail2ban

echo "[7/9] docker"
install -m 0755 -d /etc/apt/keyrings
if [ ! -f /etc/apt/keyrings/docker.gpg ]; then
  curl -fsSL https://download.docker.com/linux/ubuntu/gpg | gpg --dearmor -o /etc/apt/keyrings/docker.gpg
  chmod a+r /etc/apt/keyrings/docker.gpg
fi
cat > /etc/apt/sources.list.d/docker.list <<EOF
deb [arch=$(dpkg --print-architecture) signed-by=/etc/apt/keyrings/docker.gpg] https://download.docker.com/linux/ubuntu $(. /etc/os-release && echo "$VERSION_CODENAME") stable
EOF
apt-get update -q
apt-get -yq install docker-ce docker-ce-cli containerd.io docker-buildx-plugin docker-compose-plugin
systemctl enable --now docker

echo "[8/9] raetia non-root user"
if ! id -u raetia >/dev/null 2>&1; then
  adduser --disabled-password --gecos "" raetia
fi
usermod -aG docker raetia
install -d -m 700 -o raetia -g raetia /home/raetia/.ssh
# copy the ubuntu user's authorized_keys so the operator keeps access via raetia@
if [ -f /home/ubuntu/.ssh/authorized_keys ]; then
  install -m 600 -o raetia -g raetia /home/ubuntu/.ssh/authorized_keys /home/raetia/.ssh/authorized_keys
fi
# passwordless sudo for raetia (for CI deploy convenience; revisit later)
echo "raetia ALL=(ALL) NOPASSWD:ALL" > /etc/sudoers.d/90-raetia
chmod 440 /etc/sudoers.d/90-raetia

echo "[9/9] clone raetia-deploy"
install -d -o raetia -g raetia /opt/raetia-deploy
if [ ! -d /opt/raetia-deploy/.git ]; then
  sudo -u raetia git clone https://github.com/raetia-labs/raetia-deploy.git /opt/raetia-deploy
else
  sudo -u raetia git -C /opt/raetia-deploy pull
fi

echo ""
echo "============================================================"
echo "Bootstrap complete."
echo ""
echo "Next steps (from your Mac):"
echo "  ssh raetia@$(curl -s https://ipv4.icanhazip.com)"
echo "  cd /opt/raetia-deploy"
echo "  cp .env.example .env    # edit values"
echo "  docker compose -f compose/docker-compose.yml --env-file .env up -d"
echo ""
echo "You can now safely stop using the 'ubuntu' user for ops."
echo "============================================================"
