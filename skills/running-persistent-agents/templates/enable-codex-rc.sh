#!/usr/bin/env bash
# Host script: keep Codex's remote-control daemon running (codex-rc.service).
# Drop into $SERVER_CONFIG_DIR/host/scripts.d/ — apply.sh runs it. Idempotent.
#
# The unit file is dotfile-layer state (chezmoi); enabling it and linger are
# not, so they live here. Nothing per repo: one Codex daemon serves every
# project. Codex must be installed and signed in (`codex login
# --device-auth`) and paired once (`codex remote-control pair`); until then
# the unit just logs the failed start every minute.
set -euo pipefail

UNIT="$HOME/.config/systemd/user/codex-rc.service"

if [ ! -f "$UNIT" ]; then
    echo "==> codex-rc.service not present yet (run chezmoi apply first); skipping"
    exit 0
fi

if [ "$(loginctl show-user "$USER" -p Linger --value 2>/dev/null)" != "yes" ]; then
    echo "==> Enabling linger for $USER"
    loginctl enable-linger "$USER"
fi

if systemctl --user is-active --quiet codex-rc; then
    exit 0
fi
if systemctl --user is-failed --quiet codex-rc; then
    systemctl --user reset-failed codex-rc
fi
echo "==> Enabling codex-rc"
systemctl --user enable --now codex-rc
