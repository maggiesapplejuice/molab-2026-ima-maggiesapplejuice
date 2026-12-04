#!/usr/bin/env bash
# One-time setup on a fresh Debian 12 VM (Google Cloud e2-micro). Run as a sudo-capable user:
#   bash setup.sh your.hostname
set -euo pipefail
HOST="${1:?usage: setup.sh <hostname>}"

sudo apt-get update
sudo apt-get install -y python3 python3-venv gnupg sqlite3 debian-keyring debian-archive-keyring apt-transport-https curl
# Caddy (automatic HTTPS)
curl -1sLf 'https://dl.cloudsmith.io/public/caddy/stable/gpg.key' | sudo gpg --dearmor -o /usr/share/keyrings/caddy-stable-archive-keyring.gpg
curl -1sLf 'https://dl.cloudsmith.io/public/caddy/stable/debian.deb.txt' | sudo tee /etc/apt/sources.list.d/caddy-stable.list
sudo apt-get update && sudo apt-get install -y caddy

# 1 GB RAM is tight; a small swap file keeps the nightly GTFS rebuild safe.
if [ ! -f /swapfile ]; then
  sudo fallocate -l 1G /swapfile && sudo chmod 600 /swapfile && sudo mkswap /swapfile && sudo swapon /swapfile
  echo '/swapfile none swap sw 0 0' | sudo tee -a /etc/fstab
fi

sudo useradd --system --home /opt/leavenow --shell /usr/sbin/nologin leavenow 2>/dev/null || true
sudo mkdir -p /opt/leavenow/data
sudo cp -r "$(dirname "$0")/.." /opt/leavenow/backend
sudo python3 -m venv /opt/leavenow/backend/.venv
sudo /opt/leavenow/backend/.venv/bin/pip install -q -r /opt/leavenow/backend/requirements.txt
[ -f /opt/leavenow/.env ] || sudo cp /opt/leavenow/backend/.env.example /opt/leavenow/.env
sudo chown -R leavenow:leavenow /opt/leavenow

sudo cp /opt/leavenow/backend/deploy/leavenow.service /etc/systemd/system/
sed "s/YOUR_HOSTNAME/$HOST/" /opt/leavenow/backend/deploy/Caddyfile | sudo tee /etc/caddy/Caddyfile >/dev/null
sudo systemctl daemon-reload
sudo systemctl enable --now leavenow caddy
sudo systemctl reload caddy

# Nightly backup of the database to a dated copy (point it at Cloud Storage if you like).
echo "15 4 * * * leavenow sqlite3 /opt/leavenow/data/leavenow.db \".backup /opt/leavenow/data/backup-\$(date +\%a).db\" 2>/dev/null || cp /opt/leavenow/data/leavenow.db /opt/leavenow/data/backup-\$(date +\%a).db" | sudo tee /etc/cron.d/leavenow-backup >/dev/null

echo "Done. Edit /opt/leavenow/.env (APNs key), copy your .p8 key to /opt/leavenow/, then: sudo systemctl restart leavenow"
echo "Check: curl https://$HOST/health"
