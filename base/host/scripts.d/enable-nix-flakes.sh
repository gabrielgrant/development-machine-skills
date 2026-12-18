#!/usr/bin/env bash
# Host script (base layer): let the nix CLI use flakes.
# Flake-based repos (`use flake` in .envrc, `nix develop`) need it, and
# upstream Nix still labels flakes experimental. This only lets nix
# *understand* flake files; trusting a repo's environment stays per repo
# (`direnv allow`). Devbox already uses flakes internally, passing the flag
# itself. Idempotent. Skip via host/skip.txt.
set -euo pipefail

CONF=/etc/nix/nix.custom.conf   # the installer's file for local settings
LINE="extra-experimental-features = flakes"

command -v nix >/dev/null 2>&1 || { echo "==> nix not installed; skipping flakes"; exit 0; }
if nix config show experimental-features 2>/dev/null | grep -w flakes >/dev/null; then
    exit 0
fi
if [ ! -f "$CONF" ] || ! grep -q 'include nix.custom.conf' /etc/nix/nix.conf 2>/dev/null; then
    echo "==> /etc/nix/nix.conf doesn't include $CONF; enable flakes there by hand" >&2
    exit 0
fi
echo "==> Enabling Nix flakes in $CONF"
printf '\n# Flakes, for repos with flake.nix (dev-machine base layer).\n%s\n' "$LINE" |
    sudo tee -a "$CONF" >/dev/null
