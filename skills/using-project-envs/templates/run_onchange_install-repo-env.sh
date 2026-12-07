#!/bin/sh
# Install the repo-env CLI (tools/repo-env in development-machine-skills)
# into ~/.local/bin, built from the machine's pinned base checkout
# ($SERVER_CONFIG_DIR/base), so repo-env's version follows the base pin.
# `--root ~/.local` puts the binary in the machine's user-bin dir (on PATH
# for every login shell, including the claude-rc@ unit's `bash -lc`) and
# records it in ~/.local/.crates.toml, which machine-audit.sh reads.
#
# The base layer's chezmoi stub appends the hash of tools/repo-env's source
# tree, so this run_onchange_ script reruns exactly when the source changes.
# Upgrade: move the base pin and rerun host/apply.sh.
#
# Needs cargo: the base layer puts rustup in Devbox Global and apply.sh
# selects a default toolchain before running chezmoi. Until cargo exists
# this script fails, so chezmoi retries on the next apply instead of
# recording a silent no-op.
#
# On a machine without the base layer, install from GitHub at a pushed
# commit instead:
#   cargo install --git https://github.com/gabrielgrant/development-machine-skills \
#       --rev <commit> --root ~/.local --locked repo-env
set -eu

SRC="${SERVER_CONFIG_DIR:-$HOME/server-config}/base/tools/repo-env"
ROOT="$HOME/.local"

if [ ! -f "$SRC/Cargo.toml" ]; then
    echo "install-repo-env: $SRC missing — is the base submodule checked out?" >&2
    exit 1
fi
if ! command -v cargo >/dev/null 2>&1; then
    echo "install-repo-env: cargo not found — set up Devbox Global (rustup comes from the base layer), then rerun host/apply.sh" >&2
    exit 1
fi

# --force: rebuild even when the version number is unchanged (the source
# tree changed), and adopt a ~/.local/bin/repo-env cargo has no record of.
cargo install --path "$SRC" --root "$ROOT" --locked --force
