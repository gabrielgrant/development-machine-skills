#!/usr/bin/env bash
# Converge the host + user layers of a managed dev machine.
# Bootstraps a fresh box AND is the ongoing apply tool. Idempotent: a clean
# second run is the reproducibility test.
#
# Two layers, applied together:
#   base      the pattern itself, pinned as the server-config/base submodule
#             (this repo): base/host/apt-packages.txt, base/host/scripts.d/,
#             and dotfiles via base/chezmoi/externals.toml.
#   personal  this machine's choices in server-config: host/apt-packages.txt,
#             host/scripts.d/, dotfiles/. A personal script with the same name
#             as a base one replaces it; host/base-skip.txt lists base
#             packages/scripts to leave out; dotfiles/.chezmoiignore skips base
#             dotfiles.
# Update the base by moving the submodule pin and rerunning this script.
set -euo pipefail
umask 022

SERVER_CONFIG_DIR="${SERVER_CONFIG_DIR:-$HOME/server-config}"
HOST_DIR="$SERVER_CONFIG_DIR/host"
BASE_DIR="$SERVER_CONFIG_DIR/base"
BASE_URL="${DEV_MACHINE_BASE_URL:-https://github.com/gabrielgrant/development-machine-skills}"
MANIFEST="$HOST_DIR/apt-packages.txt"
BASELINE="$HOST_DIR/apt-baseline.txt"
SKIPS="$HOST_DIR/base-skip.txt"
BIN_DIR="$HOME/.local/bin"
# The checkout this copy of the script came from (base or a bootstrap clone).
SCRIPT_REPO="$(cd "$(dirname "$(readlink -f "$0")")/../../.." && pwd)"

log() { printf '==> %s\n' "$*"; }
have() { command -v "$1" >/dev/null 2>&1; }
CHANGED=0

# --- 1. etckeeper first, so /etc history covers everything that follows ---
if ! have etckeeper || ! have git; then
    log "Installing git + etckeeper"
    sudo apt-get update -q
    sudo apt-get install -qy git etckeeper
    CHANGED=1
fi
if ! sudo test -d /etc/.git; then
    log "Initializing etckeeper"
    sudo etckeeper init
    sudo etckeeper commit "Initial /etc baseline" || true
    CHANGED=1
fi

# --- 2. server-config skeleton + manifests ---
mkdir -p "$HOST_DIR/scripts.d" \
    "$SERVER_CONFIG_DIR"/{dotfiles,devbox-global,environments,packages,inventories}
if [ ! -d "$SERVER_CONFIG_DIR/.git" ]; then
    log "Initializing $SERVER_CONFIG_DIR git repo"
    git -C "$SERVER_CONFIG_DIR" init -b main
    printf '%s\n' '*.secret' > "$SERVER_CONFIG_DIR/.gitignore"
    CHANGED=1
fi

# The base layer: this repo, pinned as a submodule at the commit of the
# checkout running the bootstrap (it must be pushed to $BASE_URL).
if [ ! -e "$BASE_DIR/.git" ]; then
    log "Adding the base layer as $BASE_DIR (submodule of $BASE_URL)"
    git -C "$SERVER_CONFIG_DIR" submodule add "$BASE_URL" base
    rev="$(git -C "$SCRIPT_REPO" rev-parse HEAD 2>/dev/null || true)"
    if [ -n "$rev" ] && git -C "$BASE_DIR" checkout -q "$rev" 2>/dev/null; then
        log "Pinned base to $rev"
    else
        log "Base left at the default branch; pin it to a reviewed commit"
    fi
    CHANGED=1
fi
[ -f "$BASE_DIR/base/host/apt-packages.txt" ] || {
    echo "$BASE_DIR has no base/ tree; check the submodule pin" >&2
    exit 1
}

# Baseline: what the image had marked manual before we chose anything.
# Drift later = showmanual - baseline - manifest.
if [ ! -f "$BASELINE" ]; then
    log "Snapshotting apt baseline (image-provided manual packages)"
    apt-mark showmanual | sort -u > "$BASELINE"
    CHANGED=1
fi

if [ ! -f "$MANIFEST" ]; then
    log "Seeding $MANIFEST"
    cat > "$MANIFEST" <<'EOF'
# Host-layer packages this machine adds to the base list
# (base/base/host/apt-packages.txt), one per line. Not language runtimes,
# not per-project deps (see installing-dev-tools). Apply with: host/apply.sh
EOF
    CHANGED=1
fi

skipped() { [ -f "$SKIPS" ] && grep -qxF "$1" "$SKIPS"; }
list() { grep -vhE '^[[:space:]]*(#|$)' "$@" | sed 's/[[:space:]]*$//' | sort -u; }

# --- 3. host scripts (apt repos/keyrings/binaries too fiddly for the manifest) ---
# Run BEFORE manifest convergence so a script can add an apt repo whose
# packages the manifest then declares (e.g. install-docker.sh + docker-ce).
# Each must be idempotent.
for script in "$BASE_DIR"/base/host/scripts.d/*.sh; do
    [ -e "$script" ] || continue
    name="$(basename "$script")"
    if skipped "$name" || [ -e "$HOST_DIR/scripts.d/$name" ]; then continue; fi
    log "Running base host script: $name"
    bash "$script"
done
for script in "$HOST_DIR"/scripts.d/*.sh; do
    [ -e "$script" ] || continue
    log "Running host script: $script"
    bash "$script"
done

# --- 4. converge packages from the manifest ---
mapfile -t wanted < <(list "$BASE_DIR/base/host/apt-packages.txt" "$MANIFEST")
missing=()
for pkg in "${wanted[@]}"; do
    skipped "$pkg" && continue
    dpkg -s "$pkg" >/dev/null 2>&1 || missing+=("$pkg")
done
if ((${#missing[@]})); then
    log "Installing from manifest: ${missing[*]}"
    sudo apt-get update -q
    sudo apt-get install -qy "${missing[@]}"
    CHANGED=1
else
    log "Manifest packages all present"
fi

# --- 5. chezmoi + devbox binaries ---
# Deliberate exception to installing-dev-tools' rule that a wrapped
# installer's script is checksummed before it runs: these run only when
# the tool is missing (a new machine), which should get the latest
# release, and both check the real binary against its release's
# checksums (devbox's launcher does so when it first runs).
mkdir -p "$BIN_DIR"
if ! have chezmoi && [ ! -x "$BIN_DIR/chezmoi" ]; then
    log "Installing chezmoi to $BIN_DIR"
    sh -c "$(curl -fsLS get.chezmoi.io)" -- -b "$BIN_DIR"
    CHANGED=1
fi
if ! have devbox && [ ! -x "$BIN_DIR/devbox" ]; then
    log "Installing devbox"
    curl -fsSL https://get.jetify.com/devbox | FORCE=1 bash
    CHANGED=1
fi

# --- 5b. Devbox Global packages the base needs (rustup, Node) ---
# Only once Nix exists: installing Nix is its own explicit setup step.
DEVBOX_GLOBAL="$HOME/.local/share/devbox/global/default/devbox.json"
if have nix && have devbox; then
    global_list="$(devbox global list 2>/dev/null || true)"
    while IFS= read -r pkg; do
        grep -qE "^\* ${pkg%@*}(@| |$)" <<<"$global_list" && continue
        log "Adding $pkg to Devbox Global (base)"
        devbox global add "$pkg"
        CHANGED=1
    done < <(list "$BASE_DIR/base/devbox-global/packages.txt")
    # Devbox's rustup plugin points RUSTUP_HOME inside Devbox's own state;
    # keep toolchains in the standard, shared ~/.rustup instead.
    if [ -f "$DEVBOX_GLOBAL" ] && python3 - "$DEVBOX_GLOBAL" <<'EOF'
import json, sys
p = sys.argv[1]
d = json.load(open(p))
if d.get("env", {}).get("RUSTUP_HOME") == "$HOME/.rustup":
    sys.exit(1)
d.setdefault("env", {})["RUSTUP_HOME"] = "$HOME/.rustup"
with open(p, "w") as f:
    json.dump(d, f, indent=2)
    f.write("\n")
EOF
    then
        log "Set RUSTUP_HOME=\$HOME/.rustup in Devbox Global"
        CHANGED=1
    fi
    # Keep the tracked copy in step (installing-dev-tools, "After any install").
    if [ -d "$SERVER_CONFIG_DIR/devbox-global" ] &&
       ! cmp -s "$DEVBOX_GLOBAL" "$SERVER_CONFIG_DIR/devbox-global/devbox.json"; then
        cp "${DEVBOX_GLOBAL%.json}".{json,lock} "$SERVER_CONFIG_DIR/devbox-global/"
        log "Synced Devbox Global's config into $SERVER_CONFIG_DIR/devbox-global"
        CHANGED=1
    fi
    # A fresh rustup has no toolchain, and the repo-env installer needs cargo.
    eval "$(devbox global shellenv 2>/dev/null)" || true
    hash -r
    if have rustup && ! rustup default 2>/dev/null | grep -q .; then
        log "Selecting rustup's stable toolchain as the default"
        rustup default stable
        CHANGED=1
    fi
else
    log "Nix/Devbox not present yet: skipping base Devbox Global packages"
fi

CHEZMOI_CFG="$HOME/.config/chezmoi/chezmoi.toml"
if [ ! -f "$CHEZMOI_CFG" ]; then
    mkdir -p "$(dirname "$CHEZMOI_CFG")"
    printf 'sourceDir = "%s"\numask = 0o22\n' "$SERVER_CONFIG_DIR/dotfiles" > "$CHEZMOI_CFG"
    CHANGED=1
elif ! grep -qE '^[[:space:]]*umask[[:space:]]*=' "$CHEZMOI_CFG"; then
    # Without it, chezmoi run from a umask-002 shell wants g+w on every file
    # this script (umask 022) wrote, and chezmoi diff never comes clean.
    log "Adding umask = 0o22 to $CHEZMOI_CFG"
    sed -i '1a umask = 0o22' "$CHEZMOI_CFG"
    CHANGED=1
fi

# --- 6. dotfiles: base stubs, then chezmoi apply ---
# chezmoi scripts and modify_ files must live in the source dir, so each base
# one gets a one-line stub that includes the pinned base copy; plain files
# come in as externals (base/chezmoi/externals.toml). A stub that is still a
# base stub (it includes from ../base/) is kept in step with base; one a
# machine replaced with its own content is left alone.
for stub in "$BASE_DIR"/base/chezmoi/stubs/* "$BASE_DIR"/base/chezmoi/stubs/.[!.]*; do
    [ -e "$stub" ] || continue
    target="$SERVER_CONFIG_DIR/dotfiles/$(basename "$stub")"
    if [ ! -e "$target" ] && [ ! -e "${target%.tmpl}" ]; then
        log "Adding base stub dotfiles/$(basename "$stub")"
        cp "$stub" "$target"
        CHANGED=1
    elif [ -e "$target" ] && grep -qE '^\{\{ include(Template)? "\.\./base/' "$target" &&
         ! cmp -s "$stub" "$target"; then
        log "Updating base stub dotfiles/$(basename "$stub")"
        cp "$stub" "$target"
        CHANGED=1
    fi
done
mkdir -p "$HOME/.config/shell/bashrc.d" "$HOME/.config/shell/profile.d"
PATH="$BIN_DIR:$PATH"
# Installers (run_onchange_) can fail until a prerequisite exists, e.g.
# repo-env before rustup; chezmoi reruns them next time, so don't abort.
if ! chezmoi apply --force; then
    log "chezmoi apply reported errors (see above); rerun after fixing"
fi

# --- 7. host/apply.sh and host/machine-audit.sh run the pinned base copies ---
write_wrapper() {
    local target="$1" rel="$2"
    local body
    body="#!/usr/bin/env bash
# Runs the base layer's copy (server-config/base, pinned): $rel
exec \"\${SERVER_CONFIG_DIR:-\$HOME/server-config}/base/$rel\" \"\$@\""
    if [ "$(cat "$target" 2>/dev/null)" != "$body" ]; then
        printf '%s\n' "$body" > "$target" && chmod +x "$target"
        log "Wrote $target (wrapper for base/$rel)"
        CHANGED=1
    fi
}
write_wrapper "$HOST_DIR/apply.sh" skills/setting-up-dev-machine/scripts/apply.sh
write_wrapper "$HOST_DIR/machine-audit.sh" skills/auditing-dev-machine/scripts/machine-audit.sh

# --- report ---
echo
if [ "$CHANGED" -eq 1 ]; then
    log "Changes made. Commit them: git -C $SERVER_CONFIG_DIR add -A && git -C $SERVER_CONFIG_DIR commit"
    log "Then open a NEW login shell and rerun — a clean run is the reproducibility test."
else
    log "No changes: machine matches the manifest."
fi
unrecorded=$(comm -23 <(apt-mark showmanual | sort -u) \
    <(list "$BASE_DIR/base/host/apt-packages.txt" "$MANIFEST" "$BASELINE") || true)
if [ -n "$unrecorded" ]; then
    log "Drift — manually installed but in neither manifest nor baseline:"
    printf '    %s\n' $unrecorded
fi
