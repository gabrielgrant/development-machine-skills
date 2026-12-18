#!/usr/bin/env bash
# Converge the host + user layers of a managed dev machine.
# Bootstraps a fresh box AND is the ongoing apply tool. Idempotent: a clean
# second run is the reproducibility test.
#
# Layers, applied in order (base/lib/layers.sh resolves them; the model is
# in base/README.md):
#   base      the pattern itself, pinned as the server-config/base submodule
#             (this repo).
#   extra     what the machine layer's layers.txt lists: mixins, a shared
#             repo pinned as a submodule.
#   root      server-config itself, when several machines share it and each
#             has a machines/<name>/ layer.
#   machine   machines/<name>/, or server-config itself for a repo per
#             machine (the default: no machine name set).
# Each layer may have host/apt-packages.txt, host/scripts.d/,
# devbox-global/packages.txt and chezmoi/externals.toml. Lists are unioned;
# a later layer's host script of the same name replaces an earlier one;
# host/skip.txt and devbox-global/skip.txt leave out earlier layers' items.
# The machine layer alone holds the apt baseline and Devbox Global's
# devbox.json/lock; server-config's dotfiles/ is the one chezmoi source.
# Update the base by moving the submodule pin and rerunning this script.
set -euo pipefail
umask 022

SERVER_CONFIG_DIR="${SERVER_CONFIG_DIR:-$HOME/server-config}"
export SERVER_CONFIG_DIR
HOST_DIR="$SERVER_CONFIG_DIR/host"
BASE_DIR="$SERVER_CONFIG_DIR/base"
BASE_URL="${DEV_MACHINE_BASE_URL:-https://github.com/gabrielgrant/development-machine-skills}"
BIN_DIR="$HOME/.local/bin"
# The checkout this copy of the script came from (base or a bootstrap clone).
SCRIPT_REPO="$(cd "$(dirname "$(readlink -f "$0")")/../../.." && pwd)"
# shellcheck source-path=SCRIPTDIR source=../../../base/lib/layers.sh
. "$SCRIPT_REPO/base/lib/layers.sh"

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

# --- 2b. resolve the layers; refuse an ambiguous layout ---
sc_resolve_layers
if ((${#SC_LAYER_ERRORS[@]})); then
    printf 'Layer layout problem: %s\n' "${SC_LAYER_ERRORS[@]}" >&2
    exit 1
fi
export SERVER_CONFIG_MACHINE="$SC_MACHINE"
MACHINE_DIR="$SC_MACHINE_DIR"
# chezmoi's config records the name too (step 5c); a mismatch means this
# home was set up as another machine, so stop before changing anything.
CHEZMOI_CFG="$HOME/.config/chezmoi/chezmoi.toml"
cfg_machine=""
[ -f "$CHEZMOI_CFG" ] && cfg_machine="$(sed -nE \
    's/^[[:space:]]*machine[[:space:]]*=[[:space:]]*"([^"]*)".*/\1/p' "$CHEZMOI_CFG" | head -n1)"
if [ -n "$SC_MACHINE" ] && [ -n "$cfg_machine" ] && [ "$cfg_machine" != "$SC_MACHINE" ]; then
    echo "This machine is named $SC_MACHINE, but $CHEZMOI_CFG says machine = \"$cfg_machine\"; fix one" >&2
    exit 1
fi
MANIFEST="$MACHINE_DIR/host/apt-packages.txt"
BASELINE="$MACHINE_DIR/host/apt-baseline.txt"
if [ ! -d "$MACHINE_DIR" ]; then
    log "Adding the machine layer $(sc_layer_label "$MACHINE_DIR")"
    CHANGED=1
fi
mkdir -p "$MACHINE_DIR/host/scripts.d" "$MACHINE_DIR/devbox-global"
for layer in "${SC_LAYERS[@]}"; do log "Layer: $(sc_layer_label "$layer")"; done
# chezmoi has one source dir (server-config/dotfiles), so the layer list it
# needs for each layer's chezmoi/externals.toml is written where its
# template (base/chezmoi/layer-externals.tmpl) reads it. Machine-local.
LAYERS_FILE="${XDG_CONFIG_HOME:-$HOME/.config}/server-config/layers"
layers_body="$(printf '%s\n' "${SC_LAYERS[@]:1}")"
if [ "$(cat "$LAYERS_FILE" 2>/dev/null)" != "$layers_body" ]; then
    mkdir -p "$(dirname "$LAYERS_FILE")"
    printf '%s\n' "$layers_body" > "$LAYERS_FILE"
    log "Wrote $LAYERS_FILE (the layers after base, for chezmoi)"
fi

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
# Host-layer packages this machine adds to the earlier layers' lists
# (base/base/host/apt-packages.txt and any others), one per line. Not
# language runtimes, not per-project deps (see installing-dev-tools).
# Apply with: host/apply.sh
EOF
    CHANGED=1
fi

# --- 3. host scripts (apt repos/keyrings/binaries too fiddly for the manifest) ---
# Run BEFORE manifest convergence so a script can add an apt repo whose
# packages the manifest then declares (e.g. install-docker.sh + docker-ce).
# Each must be idempotent.
mapfile -t scripts < <(sc_host_scripts)
for script in "${scripts[@]}"; do
    log "Running host script: $(sc_layer_label "$script")"
    bash "$script"
done

# --- 4. converge packages from the manifests ---
mapfile -t wanted < <(sc_apt_wanted)
missing=()
for pkg in "${wanted[@]}"; do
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

# --- 5b. Devbox Global: add what the layers list ---
# Only once Nix exists: installing Nix is its own explicit setup step.
# The machine layer owns devbox.json/lock (its tracked copy); the layers
# contribute package names, so this only adds. A tool removed from a list
# stays installed until removed by hand; machine-audit.sh reports it.
DEVBOX_GLOBAL="$HOME/.local/share/devbox/global/default/devbox.json"
DEVBOX_TRACKED="$MACHINE_DIR/devbox-global"
if have nix && have devbox; then
    global_list="$(devbox global list 2>/dev/null || true)"
    while IFS=$'\t' read -r pkg label; do
        [ -n "$pkg" ] || continue
        grep -qE "^\* ${pkg%@*}(@| |$)" <<<"$global_list" && continue
        log "Adding $pkg to Devbox Global ($label)"
        devbox global add "$pkg"
        CHANGED=1
    done < <(sc_devbox_wanted)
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
    if [ -f "$DEVBOX_GLOBAL" ] && ! cmp -s "$DEVBOX_GLOBAL" "$DEVBOX_TRACKED/devbox.json"; then
        cp "${DEVBOX_GLOBAL%.json}".{json,lock} "$DEVBOX_TRACKED/"
        log "Synced Devbox Global's config into $DEVBOX_TRACKED"
        CHANGED=1
    fi
    # The machine's own list: what it has that no other layer lists. Seeded
    # once from the live config; after that, a tool added by hand goes here
    # (or in a shared layer's list), or the audit reports it as unlisted.
    if [ ! -f "$DEVBOX_TRACKED/packages.txt" ]; then
        listed="$(sc_devbox_wanted | cut -f1 | sed 's/@.*//')"
        {
            echo "# Devbox Global packages this machine adds to the earlier layers'"
            echo "# lists (base/base/devbox-global/packages.txt and any others)."
            echo "# apply.sh adds what is missing; machine-audit.sh reports packages"
            echo "# installed but listed nowhere. See installing-dev-tools."
            sc_devbox_installed "$DEVBOX_GLOBAL" | while IFS= read -r entry; do
                grep -qxF -- "${entry%@*}" <<<"$listed" || printf '%s\n' "$entry"
            done
        } > "$DEVBOX_TRACKED/packages.txt"
        log "Seeded $DEVBOX_TRACKED/packages.txt from Devbox Global"
        CHANGED=1
    fi
    # A fresh rustup has no toolchain, and the repo-env installer needs cargo.
    eval "$(devbox global shellenv 2>/dev/null)" || true
    hash -r
    if have rustup && ! rustup default 2>/dev/null | grep . >/dev/null; then
        log "Selecting rustup's stable toolchain as the default"
        rustup default stable
        CHANGED=1
    fi
else
    log "Nix/Devbox not present yet: skipping Devbox Global packages"
fi

# --- 5c. chezmoi config ---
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
# The machine's name as template data ({{ .machine }}), so shared dotfiles
# can differ per machine where they must.
if [ -n "$SC_MACHINE" ] && [ -z "$cfg_machine" ]; then
    if grep -qE '^[[:space:]]*\[data\][[:space:]]*$' "$CHEZMOI_CFG"; then
        sed -i "/^[[:space:]]*\[data\][[:space:]]*\$/a\    machine = \"$SC_MACHINE\"" "$CHEZMOI_CFG"
    else
        printf '\n[data]\n    machine = "%s"\n' "$SC_MACHINE" >> "$CHEZMOI_CFG"
    fi
    log "Set machine = \"$SC_MACHINE\" in $CHEZMOI_CFG's [data]"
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
    <({ sc_apt_wanted; sc_list "$BASELINE"; } | sort -u) || true)
if [ -n "$unrecorded" ]; then
    log "Drift — manually installed but in neither manifest nor baseline:"
    printf '    %s\n' $unrecorded
fi
