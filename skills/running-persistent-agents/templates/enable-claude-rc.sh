#!/usr/bin/env bash
# Host script: persistent Claude Remote Control supervisors (one per repo).
# Drop into $SERVER_CONFIG_DIR/host/scripts.d/ — apply.sh runs it. Idempotent.
#
# The claude-rc@.service template itself is dotfile-layer state (chezmoi).
# What is NOT dotfile state, and so lives in the host layer, is the linger
# flag and the list of repos that should have a supervisor. The list is data,
# kept apart in the machine layer's host/claude-rc-repos.txt (server-config's
# own host/, or machines/<name>/host/ in a shared repo), so this script is identical on every
# machine and updates by copying the template. See the
# running-persistent-agents skill.
#
# A supervisor refuses to start in a directory whose workspace trust has not
# been accepted, and that dialog needs a TTY. So on a rebuilt machine this
# script enables the unit only for repos already trusted, and tells you what
# to run for the rest instead of leaving a crashlooping unit behind.
set -euo pipefail

SERVER_CONFIG_DIR="${SERVER_CONFIG_DIR:-$HOME/server-config}"
MACHINE_DIR="$SERVER_CONFIG_DIR"
LAYERS_LIB="$SERVER_CONFIG_DIR/base/base/lib/layers.sh"
if [ -f "$LAYERS_LIB" ]; then
    # shellcheck source-path=SCRIPTDIR source=../../../base/lib/layers.sh
    . "$LAYERS_LIB"
    sc_resolve_layers
    MACHINE_DIR="$SC_MACHINE_DIR"
fi
# The manifest: directory names under ~/repos, one per line, # comments.
# It is the record of which repos are meant to have a supervisor;
# `new-project --serve <repo>` appends to it.
REPOS_FILE="$MACHINE_DIR/host/claude-rc-repos.txt"
REPOS=()
if [ -f "$REPOS_FILE" ]; then
    while read -r line; do
        line="${line%%#*}"
        line="${line//[[:space:]]/}"
        [ -n "$line" ] && REPOS+=("$line")
    done < "$REPOS_FILE"
fi

UNIT_TEMPLATE="$HOME/.config/systemd/user/claude-rc@.service"
CLAUDE_JSON="$HOME/.claude.json"

if [ ! -f "$UNIT_TEMPLATE" ]; then
    echo "==> claude-rc@.service not present yet (run chezmoi apply first); skipping"
    exit 0
fi

# Units must outlive logout and survive reboot.
if [ "$(loginctl show-user "$USER" -p Linger --value 2>/dev/null)" != "yes" ]; then
    echo "==> Enabling linger for $USER"
    loginctl enable-linger "$USER"
fi

trusted() {
    python3 - "$CLAUDE_JSON" "$HOME/repos/$1" <<'PY'
import json, sys
try:
    with open(sys.argv[1]) as f:
        d = json.load(f)
except (OSError, ValueError):
    sys.exit(1)
sys.exit(0 if d.get("projects", {}).get(sys.argv[2], {}).get("hasTrustDialogAccepted") else 1)
PY
}

failed=()
for repo in "${REPOS[@]+"${REPOS[@]}"}"; do
    # Same rule as new-project: other characters get escaped by systemd,
    # and %i would then not name the directory.
    case "$repo" in
        *[!A-Za-z0-9._-]*)
            echo "==> \"$repo\" in $REPOS_FILE: only letters, digits, '.', '_' and '-' are allowed; skipping" >&2
            continue ;;
    esac
    if [ ! -d "$HOME/repos/$repo" ]; then
        echo "==> ~/repos/$repo missing; skipping claude-rc@$repo"
        continue
    fi
    if ! trusted "$repo"; then
        echo "==> claude-rc@$repo: workspace not trusted yet."
        echo "    From a terminal, run:  new-project --serve $repo"
        echo "    (or: cd ~/repos/$repo && claude, accept, quit, rerun this script)"
        continue
    fi
    if systemctl --user is-active --quiet "claude-rc@$repo"; then
        continue
    fi
    # A failed unit (a failed preflight, or retries that hit the start
    # limit) stays down until reset; enable --now alone won't revive it.
    if systemctl --user is-failed --quiet "claude-rc@$repo"; then
        systemctl --user reset-failed "claude-rc@$repo"
    fi
    echo "==> Enabling claude-rc@$repo"
    # The start waits until the supervisor connects and fails if it can't
    # (claude-rc-run); report that and carry on with the other repos.
    if ! systemctl --user enable --now "claude-rc@$repo"; then
        echo "    claude-rc@$repo did not start. The reason: systemctl --user status claude-rc@$repo" >&2
        failed+=("$repo")
    fi
done
if [ "${#failed[@]}" -gt 0 ]; then
    echo "==> Failed to start: ${failed[*]}" >&2
    exit 1
fi
