# Layer resolution, shared by apply.sh, machine-audit.sh, enable-claude-rc.sh
# and new-project. Source it with SERVER_CONFIG_DIR set, then call
# sc_resolve_layers. See base/README.md for the model.
#
# A layer is a directory with any of: host/apt-packages.txt,
# host/scripts.d/*.sh, host/skip.txt, devbox-global/packages.txt,
# devbox-global/skip.txt, chezmoi/externals.toml. Layers apply in order:
#
#   1. base           $SERVER_CONFIG_DIR/base/base (the pinned submodule)
#   2. extra layers   each line of the machine layer's layers.txt, a path
#                     relative to $SERVER_CONFIG_DIR (mixins, a common repo)
#   3. the repo root  only when the machine layer is machines/<name>/: the
#                     part every machine sharing this repo gets
#   4. machine layer  machines/<name>/ if this machine has a name, else the
#                     repo root
#
# The machine's name comes from $SERVER_CONFIG_MACHINE or
# ~/.config/server-config/machine. With no name, the repo root is the
# machine layer: one repo per machine, as before layers were generalized.

# Files only the machine layer may hold.
SC_MACHINE_ONLY=(host/apt-baseline.txt host/claude-rc-repos.txt
    devbox-global/devbox.json devbox-global/devbox.lock)

# Sets SC_MACHINE (name or empty), SC_MACHINE_DIR, SC_LAYERS (absolute
# paths, base first, machine last) and SC_LAYER_ERRORS (problems that make
# the layout ambiguous; apply.sh refuses to run with any).
# shellcheck disable=SC2034  # the SC_* variables are this function's output
sc_resolve_layers() {
    local root="${SERVER_CONFIG_DIR:-$HOME/server-config}" name file line dir real f
    local -a seen
    name="${SERVER_CONFIG_MACHINE:-}"
    file="${XDG_CONFIG_HOME:-$HOME/.config}/server-config/machine"
    if [ -z "$name" ] && [ -f "$file" ]; then
        name="$(tr -d '[:space:]' < "$file")"
    fi
    SC_MACHINE="$name"
    SC_LAYER_ERRORS=()
    SC_LAYERS=("$root/base/base")
    if [ -n "$name" ]; then
        if [[ ! "$name" =~ ^[A-Za-z0-9][A-Za-z0-9._-]*$ ]]; then
            SC_LAYER_ERRORS+=("machine name '$name' (from \$SERVER_CONFIG_MACHINE or $file) must be letters, digits, '.', '_' or '-'")
            name=""
            SC_MACHINE=""
        fi
    fi
    if [ -n "$name" ]; then
        SC_MACHINE_DIR="$root/machines/$name"
        for f in "${SC_MACHINE_ONLY[@]}"; do
            [ -e "$root/$f" ] &&
                SC_LAYER_ERRORS+=("$root/$f belongs to one machine: move it to machines/$name/$f")
        done
    else
        SC_MACHINE_DIR="$root"
        [ -d "$root/machines" ] &&
            SC_LAYER_ERRORS+=("$root/machines/ exists but this machine has no name: write it to $file")
    fi
    seen=("$(realpath -m "$root/base/base")" "$(realpath -m "$root")" "$(realpath -m "$SC_MACHINE_DIR")")
    if [ -f "$SC_MACHINE_DIR/layers.txt" ]; then
        while IFS= read -r line || [ -n "$line" ]; do
            line="${line%%#*}"
            line="$(printf '%s' "$line" | sed 's/^[[:space:]]*//; s/[[:space:]]*$//; s:/*$::')"
            [ -n "$line" ] || continue
            dir="$root/$line"
            real="$(realpath -m "$dir")"
            if [ ! -d "$dir" ]; then
                SC_LAYER_ERRORS+=("layers.txt lists $line, which is not a directory under $root (submodule not checked out?)")
            elif printf '%s\n' "${seen[@]}" | grep -xF -- "$real" >/dev/null; then
                SC_LAYER_ERRORS+=("layers.txt lists $line, which is already a layer (base, the repo root and the machine layer are implicit)")
            else
                SC_LAYERS+=("$dir")
                seen+=("$real")
            fi
        done < "$SC_MACHINE_DIR/layers.txt"
    fi
    [ "$SC_MACHINE_DIR" != "$root" ] && SC_LAYERS+=("$root")
    SC_LAYERS+=("$SC_MACHINE_DIR")
    return 0
}

# A layer's path relative to the repo root, for messages.
sc_layer_label() {
    local root="${SERVER_CONFIG_DIR:-$HOME/server-config}"
    case "$1" in
        "$root") echo "(repo root)" ;;
        "$root"/*) echo "${1#"$root"/}" ;;
        *) echo "$1" ;;
    esac
}

# Non-comment, trimmed lines of the named files (missing files ignored).
# Safe under set -e/pipefail: a file of only comments is not a failure.
# (Under pipefail, never end a pipeline with grep -q: it exits at the first
# match, the writer can die of SIGPIPE, and the pipeline then reads as false.
# grep ... >/dev/null reads all its input.)
sc_list() {
    local f
    for f in "$@"; do
        [ -f "$f" ] || continue
        { grep -vE '^[[:space:]]*(#|$)' "$f" || true; } |
            sed 's/^[[:space:]]*//; s/[[:space:]]*$//'
    done
}

# sc_skipped_after <layer index> <host|devbox> <item>: true if a layer after
# the given one skips the item. Host skips (host/skip.txt, or the older
# host/base-skip.txt) match apt package and host script names exactly;
# Devbox skips (devbox-global/skip.txt) match the package name before '@'.
sc_skipped_after() {
    local i="$1" kind="$2" item="$3" j
    for ((j = i + 1; j < ${#SC_LAYERS[@]}; j++)); do
        if [ "$kind" = host ]; then
            sc_list "${SC_LAYERS[j]}/host/skip.txt" "${SC_LAYERS[j]}/host/base-skip.txt" |
                grep -xF -- "$item" >/dev/null && return 0
        else
            sc_list "${SC_LAYERS[j]}/devbox-global/skip.txt" | sed 's/@.*//' |
                grep -xF -- "${item%@*}" >/dev/null && return 0
        fi
    done
    return 1
}

# The effective apt list: every layer's host/apt-packages.txt, less what a
# later layer skips. Sorted, unique.
sc_apt_wanted() {
    local i pkg
    for ((i = 0; i < ${#SC_LAYERS[@]}; i++)); do
        while IFS= read -r pkg; do
            sc_skipped_after "$i" host "$pkg" || printf '%s\n' "$pkg"
        done < <(sc_list "${SC_LAYERS[i]}/host/apt-packages.txt")
    done | sort -u
}

# The effective Devbox Global list, one "<entry>\t<layer label>" per line:
# every layer's devbox-global/packages.txt, less what a later layer skips.
# A name listed by several layers appears once, with the last layer's entry
# (so a later layer can change the version), at the first one's position.
sc_devbox_wanted() {
    local i pkg label
    for ((i = 0; i < ${#SC_LAYERS[@]}; i++)); do
        label="$(sc_layer_label "${SC_LAYERS[i]}")"
        while IFS= read -r pkg; do
            sc_skipped_after "$i" devbox "$pkg" || printf '%s\t%s\n' "$pkg" "$label"
        done < <(sc_list "${SC_LAYERS[i]}/devbox-global/packages.txt")
    done | awk -F'\t' '{ n = $1; sub(/@.*/, "", n)
                         if (!(n in e)) order[++k] = n; e[n] = $0 }
                       END { for (i = 1; i <= k; i++) print e[order[i]] }'
}

# The package entries ("name@version" or "name") of a devbox.json, which
# Devbox writes either as a list or as an object keyed by name.
sc_devbox_installed() {
    [ -f "$1" ] || return 0
    python3 - "$1" <<'EOF'
import json, sys
pkgs = json.load(open(sys.argv[1])).get("packages") or []
if isinstance(pkgs, dict):
    for name, spec in pkgs.items():
        if isinstance(spec, dict):
            spec = spec.get("version", "")
        print(f"{name}@{spec}" if spec else name)
else:
    for p in pkgs:
        print(p)
EOF
}

# Host scripts to run, in order: each layer's host/scripts.d/*.sh unless a
# later layer has one of the same name (which replaces it) or skips it.
sc_host_scripts() {
    local i j script name replaced
    for ((i = 0; i < ${#SC_LAYERS[@]}; i++)); do
        for script in "${SC_LAYERS[i]}"/host/scripts.d/*.sh; do
            [ -e "$script" ] || continue
            name="$(basename "$script")"
            replaced=0
            for ((j = i + 1; j < ${#SC_LAYERS[@]}; j++)); do
                [ -e "${SC_LAYERS[j]}/host/scripts.d/$name" ] && { replaced=1; break; }
            done
            [ "$replaced" -eq 1 ] && continue
            sc_skipped_after "$i" host "$name" && continue
            printf '%s\n' "$script"
        done
    done
}
