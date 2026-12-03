# direnv helper: activate a personal Devbox overlay kept outside the repo.
# Usage in .envrc:  use_personal_devbox github.com/owner/repo
use_personal_devbox() {
    local project="$1"
    local config="${SERVER_CONFIG_DIR:-$HOME/server-config}/environments/$project"
    if [ ! -f "$config/devbox.json" ]; then
        echo "Missing personal Devbox config: $config/devbox.json" >&2
        return 1
    fi
    eval "$(devbox generate direnv --print-envrc --config "$config")"
}
