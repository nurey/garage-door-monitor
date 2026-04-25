#!/usr/bin/env bash
set -euo pipefail

REMOTE_USER="${DEPLOY_USER:-ilia}"
REMOTE_HOST="${DEPLOY_HOST:-10.0.0.218}"
REMOTE_DIR="${DEPLOY_DIR:-devel/garage-door-monitor}"
REMOTE="${REMOTE_USER}@${REMOTE_HOST}"

echo "==> Syncing files to ${REMOTE}:~/${REMOTE_DIR}/"
rsync -avz --exclude '.git' --exclude 'test/' --exclude 'Gemfile*' --exclude 'Rakefile' --exclude '.bundle' \
  "$(dirname "$0")/" "${REMOTE}:~/${REMOTE_DIR}/"

echo "==> Setting up systemd user units"
ssh "${REMOTE}" bash -s <<SETUP
set -euo pipefail

REMOTE_DIR="${REMOTE_DIR}"
SYSTEMD_USER_DIR="\${HOME}/.config/systemd/user"

mkdir -p "\${SYSTEMD_USER_DIR}"

ln -sf "\${HOME}/\${REMOTE_DIR}/systemd/garage-door-monitor.service" "\${SYSTEMD_USER_DIR}/garage-door-monitor.service"
ln -sf "\${HOME}/\${REMOTE_DIR}/systemd/garage-door-monitor.timer" "\${SYSTEMD_USER_DIR}/garage-door-monitor.timer"

systemctl --user daemon-reload
systemctl --user enable --now garage-door-monitor.timer

echo ""
echo "==> Timer status:"
systemctl --user status garage-door-monitor.timer --no-pager || true

echo ""
echo "==> Recent logs:"
journalctl --user -u garage-door-monitor.service --no-pager -n 5 || true
SETUP

echo ""
echo "==> Deploy complete!"
