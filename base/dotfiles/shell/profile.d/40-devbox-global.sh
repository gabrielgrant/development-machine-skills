# Devbox Global: expose globally-managed CLI tools in every shell.
# Plain shellenv (no --init-hook): hook scripts don't exist until a global
# profile is created, and global profiles rarely need init hooks anyway.
# Devbox's path stack makes the second eval (login+interactive) a no-op.
# Leave Nix installation to the explicit Devbox Global setup step.
if command -v nix >/dev/null 2>&1 &&
   command -v devbox >/dev/null 2>&1 &&
   __devbox_shellenv=$(devbox global shellenv 2>/dev/null); then
    eval "$__devbox_shellenv"
fi
unset __devbox_shellenv
