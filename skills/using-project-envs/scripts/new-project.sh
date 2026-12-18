#!/usr/bin/env bash
# Stand up a repo as a working project: environment, first commit, and
# optionally a persistent agent. Deterministic — no agent needed to run it.
# Installed to ~/.local/bin/new-project by the base layer (base/README.md).
#
#   new-project <name>              ~/repos/<name>, created if absent
#   new-project <path>              any existing directory
#   new-project --serve <name>      also enable a claude-rc supervisor,
#                                   opening claude once for workspace trust
#   new-project --no-serve <name>   don't ask about serving
#   new-project --in-repo|--overlay pass through to `repo-env setup`
#
# Covers every entry shape, because they differ on only two axes that this
# script and repo-env split between them:
#
#   has a commit?  no  -> git init (repo-env --git-init) + initial commit here
#   has an origin? yes -> repo-env defaults to overlay, else in-repo
#
# So an empty dir, a dir with files but no git, a git repo with history, and
# a clone all converge here. A bare repo is not an entry shape: the unit sets
# WorkingDirectory to the repo and spawns worktrees, so clone it first.
#
# Ownership is NOT guessed. repo-env picks overlay when an origin exists
# (assumed third-party, config kept out of the repo); for a repo you own that
# already has an origin, pass --in-repo. See using-project-envs.
#
# Run from a terminal without --serve/--no-serve, it asks whether to serve.
set -euo pipefail

SERVER_CONFIG_DIR="${SERVER_CONFIG_DIR:-$HOME/server-config}"
# A later layer's host script of the same name replaces an earlier one's,
# and the served-repo list belongs to the machine layer (see base/README.md).
SC_LAYERS=("$SERVER_CONFIG_DIR/base/base" "$SERVER_CONFIG_DIR")
SC_MACHINE_DIR="$SERVER_CONFIG_DIR"
LAYERS_LIB="$SERVER_CONFIG_DIR/base/base/lib/layers.sh"
if [ -f "$LAYERS_LIB" ]; then
    # shellcheck source-path=SCRIPTDIR source=../../../base/lib/layers.sh
    . "$LAYERS_LIB"
    sc_resolve_layers
fi
ENABLE_SCRIPT="$SERVER_CONFIG_DIR/base/base/host/scripts.d/enable-claude-rc.sh"
for ((i = ${#SC_LAYERS[@]} - 1; i >= 0; i--)); do
    if [ -f "${SC_LAYERS[i]}/host/scripts.d/enable-claude-rc.sh" ]; then
        ENABLE_SCRIPT="${SC_LAYERS[i]}/host/scripts.d/enable-claude-rc.sh"
        break
    fi
done
REPOS_FILE="$SC_MACHINE_DIR/host/claude-rc-repos.txt"
CLAUDE_JSON="$HOME/.claude.json"

serve=""
mode=()
target=""
while [ $# -gt 0 ]; do
    case "$1" in
        --serve) serve=1 ;;
        --no-serve) serve=0 ;;
        --in-repo|--overlay) mode+=("$1") ;;
        -h|--help) sed -n '2,27p' "$0" | sed 's/^# \?//'; exit 0 ;;
        -*) echo "unknown flag: $1" >&2; exit 2 ;;
        *) [ -n "$target" ] && { echo "one target only" >&2; exit 2; }; target="$1" ;;
    esac
    shift
done
[ -n "$target" ] || { echo "usage: new-project [--serve|--no-serve] [--in-repo|--overlay] <name-or-path>" >&2; exit 2; }

# A bare name means ~/repos/<name>; anything path-shaped is taken as given.
case "$target" in
    */*|.|..) dir="$(cd "$(dirname "$target")" && pwd)/$(basename "$target")" ;;
    *) dir="$HOME/repos/$target" ;;
esac
repo="$(basename "$dir")"

[ -d "$dir" ] || { echo "==> creating $dir"; mkdir -p "$dir"; }
cd "$dir"

# repo-env owns git init, mode selection, .envrc/devbox.json, direnv allow.
echo "==> repo-env setup"
repo-env setup --git-init "${mode[@]+"${mode[@]}"}"

# An unborn HEAD passes every check and then breaks worktree spawning, so
# close it here rather than at the first thread from the app.
#
# Only the environment files go in. Adding everything would be the usual
# `git init` reflex, but this also runs on directories that already had
# content, where a blind `git add -A` on a repo with no .gitignore is how
# build output and secrets get committed. Anything else is reported instead.
if ! git rev-parse --verify -q HEAD >/dev/null; then
    echo "==> no commits yet; committing the environment files"
    for f in .envrc devbox.json devbox.lock; do
        [ -e "$f" ] && git add -- "$f"
    done
    git commit -q -m "Add devbox/direnv project environment

Created by new-project (using-project-envs). A repo needs at least one
commit before it can host worktree-spawning agents."
elif [ -n "$(git status --porcelain -- .envrc devbox.json devbox.lock)" ]; then
    # Pre-existing history: never commit into it unasked, but say so, since
    # repo-env's own advice is to commit these.
    echo "==> environment files are uncommitted (repo already had history):"
    git status --short -- .envrc devbox.json devbox.lock | sed 's/^/    /'
fi

git --no-pager log --oneline -1

if [ -n "$(git status --porcelain)" ]; then
    echo "==> still untracked/modified, left for you:"
    git status --short | sed 's/^/    /'
fi

if [ -z "$serve" ]; then
    serve=0
    if [ -t 0 ] && [ -t 1 ]; then
        read -r -p "==> Serve $repo with a persistent Claude agent (claude-rc@$repo)? [y/N] " ans
        case "$ans" in [yY]*) serve=1 ;; esac
    fi
fi
[ "$serve" -eq 1 ] || exit 0

# --- optional: persistent agent (running-persistent-agents) ---
# The name becomes a systemd instance (claude-rc@<name>) and a line in the
# manifest. Outside these characters systemd escapes the instance, so %i
# no longer names the directory, and a newline would add a second line.
case "$repo" in
    ''|*[!A-Za-z0-9._-]*)
        echo "can't serve \"$repo\": a served repo's directory name may contain only letters, digits, '.', '_' and '-'" >&2
        exit 1 ;;
esac
[ -f "$ENABLE_SCRIPT" ] || {
    echo "$ENABLE_SCRIPT missing — install running-persistent-agents first" >&2
    exit 1
}

# The supervisor refuses an untrusted directory, and the trust dialog needs
# a person at a terminal (claude -p skips the check without recording it;
# hand-editing ~/.claude.json races every live session). So open claude here
# for the person to accept, and close it as soon as the acceptance is on
# disk -- the dialog defaults to "No, exit", so nothing is accepted unless
# they choose it.
trusted() {
    python3 - "$CLAUDE_JSON" "$dir" <<'PY'
import json, sys
try:
    with open(sys.argv[1]) as f:
        d = json.load(f)
except (OSError, ValueError):
    sys.exit(1)
sys.exit(0 if d.get("projects", {}).get(sys.argv[2], {}).get("hasTrustDialogAccepted") else 1)
PY
}

if ! trusted; then
    [ -t 0 ] || {
        echo "$dir is not trusted by Claude Code; rerun this from a terminal" >&2
        exit 1
    }
    echo "==> opening claude to accept workspace trust for $dir"
    echo "    choose \"Yes, I trust this folder\"; it closes by itself afterwards"
    # Ctrl-C belongs to claude while it runs; dying here would orphan it.
    trap '' INT
    claude </dev/tty &
    cpid=$!
    while kill -0 "$cpid" 2>/dev/null; do
        if trusted; then
            sleep 1
            kill -TERM "$cpid" 2>/dev/null || true
            break
        fi
        sleep 0.5
    done
    wait "$cpid" 2>/dev/null || true
    trap - INT
    trusted || { echo "workspace trust not accepted; not enabling claude-rc@$repo" >&2; exit 1; }
    echo "==> trust recorded"
fi

# The manifest is the record of what should be served; the host script reads
# it and owns linger, the trust check and enabling. Add to it, then run the
# script, so enabling logic lives in exactly one place.
#
# The record is committed here, or a served repo stays uncommitted until
# someone remembers. The commit holds exactly one change, this repo's line,
# even when server-config has other uncommitted work, in this file or
# elsewhere: it is built in a temporary index from HEAD's copy of the file
# plus the line (the scripted equivalent of `add -p` for one line), so
# nothing else is swept in and nothing is stashed. Afterwards the real
# index gets the line too, and the working tree already has it, so other
# pending edits are left exactly as they were. (A stash would not do: the
# other edits are usually lines appended at the same end of the file, so
# popping them back conflicts.)
#
# The commit comes before enabling, because the record is what should be
# served: if the start fails, apply.sh retries it from the list. A rerun
# commits a line that an earlier run added but never committed.
REPOS_REL="${REPOS_FILE#"$SERVER_CONFIG_DIR"/}"

# stdin plus line $1 at the end (unless already a line), newline-terminated.
with_line() {
    local c
    c="$(cat; echo x)"; c="${c%x}"
    if printf '%s' "$c" | grep -xF -- "$1" >/dev/null; then printf '%s' "$c"; return; fi
    if [ -n "$c" ] && [ "${c: -1}" != $'\n' ]; then c+=$'\n'; fi
    printf '%s%s\n' "$c" "$1"
}

# Runs from an `if`, where set -e is off: every step checks itself.
commit_record() {
    local g=(git -C "$SERVER_CONFIG_DIR") head_blob blob idx_blob new_idx tmp
    "${g[@]}" rev-parse --git-dir >/dev/null 2>&1 ||
        { echo "    $SERVER_CONFIG_DIR is not a git repo; not committed"; return 0; }
    "${g[@]}" rev-parse -q --verify HEAD >/dev/null ||
        { echo "    $SERVER_CONFIG_DIR has no commits yet; not committed"; return 0; }
    head_blob="$("${g[@]}" rev-parse -q --verify "HEAD:$REPOS_REL" || true)"
    if [ -n "$head_blob" ] &&
       "${g[@]}" cat-file blob "$head_blob" | grep -xF -- "$repo" >/dev/null; then
        return 0    # already committed
    fi
    if [ -n "$head_blob" ]; then
        blob="$("${g[@]}" cat-file blob "$head_blob" | with_line "$repo" |
                "${g[@]}" hash-object -w --stdin)" || return 1
    else
        blob="$(printf '' | with_line "$repo" | "${g[@]}" hash-object -w --stdin)" || return 1
    fi
    tmp="$(mktemp)" && rm -f "$tmp" || return 1
    if ! { GIT_INDEX_FILE="$tmp" "${g[@]}" read-tree HEAD &&
           GIT_INDEX_FILE="$tmp" "${g[@]}" update-index --add \
               --cacheinfo "100644,$blob,$REPOS_REL" &&
           GIT_INDEX_FILE="$tmp" "${g[@]}" commit -q -m "Serve $repo with claude-rc

Recorded by new-project --serve (using-project-envs)."; }; then
        rm -f "$tmp"; return 1
    fi
    rm -f "$tmp"
    # Real index: if it matched the old HEAD (nothing staged here), it now
    # matches the new one; if something was staged, keep that plus the line;
    # a staged deletion stays staged.
    idx_blob="$("${g[@]}" ls-files -s -- "$REPOS_REL" | awk '{print $2}')"
    if [ "$idx_blob" = "$head_blob" ]; then
        new_idx="$blob"
    elif [ -n "$idx_blob" ]; then
        new_idx="$("${g[@]}" cat-file blob "$idx_blob" | with_line "$repo" |
                   "${g[@]}" hash-object -w --stdin)" || return 1
    else
        new_idx=""
    fi
    if [ -n "$new_idx" ]; then
        "${g[@]}" update-index --add --cacheinfo "100644,$new_idx,$REPOS_REL" || return 1
    fi
    echo "    committed in $SERVER_CONFIG_DIR: $("${g[@]}" log --oneline -1)"
    if [ -n "$("${g[@]}" status --porcelain -- "$REPOS_REL")" ]; then
        echo "    other uncommitted changes to $REPOS_REL, left as they were:"
        "${g[@]}" --no-pager diff HEAD -- "$REPOS_REL" |
            grep -E '^[-+][^-+]' | sed 's/^/      /' || true
    fi
}

if ! grep -qxF "$repo" "$REPOS_FILE" 2>/dev/null; then
    echo "==> recording $repo in $REPOS_FILE"
    mkdir -p "$(dirname "$REPOS_FILE")"
    # Don't glue the name onto a last line that lacks its newline.
    if [ -s "$REPOS_FILE" ] && [ -n "$(tail -c1 "$REPOS_FILE")" ]; then
        echo >> "$REPOS_FILE"
    fi
    echo "$repo" >> "$REPOS_FILE"
fi
if ! commit_record; then
    echo "    committing $repo's line failed; commit $REPOS_REL in $SERVER_CONFIG_DIR yourself" >&2
fi

bash "$ENABLE_SCRIPT"

if systemctl --user is-active --quiet "claude-rc@$repo"; then
    echo "==> claude-rc@$repo is running"
    systemctl --user is-enabled "claude-rc@$repo" >/dev/null && echo "    enabled at boot"
fi
