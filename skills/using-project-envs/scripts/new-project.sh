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
# A personal host script of the same name replaces the base layer's copy.
ENABLE_SCRIPT="$SERVER_CONFIG_DIR/host/scripts.d/enable-claude-rc.sh"
[ -f "$ENABLE_SCRIPT" ] ||
    ENABLE_SCRIPT="$SERVER_CONFIG_DIR/base/base/host/scripts.d/enable-claude-rc.sh"
REPOS_FILE="$SERVER_CONFIG_DIR/host/claude-rc-repos.txt"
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
if ! grep -qxF "$repo" "$REPOS_FILE" 2>/dev/null; then
    echo "==> recording $repo in $REPOS_FILE"
    # Don't glue the name onto a last line that lacks its newline.
    if [ -s "$REPOS_FILE" ] && [ -n "$(tail -c1 "$REPOS_FILE")" ]; then
        echo >> "$REPOS_FILE"
    fi
    echo "$repo" >> "$REPOS_FILE"
    echo "    commit $SERVER_CONFIG_DIR when you're happy with it"
fi

bash "$ENABLE_SCRIPT"

if systemctl --user is-active --quiet "claude-rc@$repo"; then
    echo "==> claude-rc@$repo is running"
    systemctl --user is-enabled "claude-rc@$repo" >/dev/null && echo "    enabled at boot"
fi
