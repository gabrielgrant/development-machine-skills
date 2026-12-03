#!/bin/sh
# Install the standalone Codex CLI (required by `codex remote-control`:
# the daemon runs and self-updates app-server from the fixed path
# ~/.codex/packages/standalone/current/codex, so devbox/npm installs
# don't satisfy it). Level-5 wrapped installer per installing-dev-tools.
#
# The installer script is pinned by checksum (reviewed 2026-08-03: edits
# no dotfiles when ~/.local/bin is already on PATH and no npm/brew codex
# conflict exists). If upstream changes the script, the checksum check
# fails loudly — re-review the script, then update the hash here.
set -eu

# Skip if already installed: codex self-updates from this path, so an
# existing install is authoritative regardless of version.
if [ -x "$HOME/.codex/packages/standalone/current/codex" ]; then
    exit 0
fi

INSTALLER_URL="https://chatgpt.com/codex/install.sh"
INSTALLER_SHA256="ba92dd27e5c06f0d3bbc58bfa4b9cfb6599cd2742fbb1f92a2765e6c07dedb5a"

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT

curl -fsSL "$INSTALLER_URL" -o "$tmp/install.sh"
echo "$INSTALLER_SHA256  $tmp/install.sh" | sha256sum -c - >/dev/null

# A codex installed by another manager (npm -g, brew) makes the installer
# prompt to uninstall it and force a PATH edit; remove ours first so it
# stays a single-authority, no-dotfile install.
if command -v npm >/dev/null 2>&1 && npm ls -g @openai/codex >/dev/null 2>&1; then
    npm uninstall -g @openai/codex
fi

CODEX_NON_INTERACTIVE=1 sh "$tmp/install.sh"
