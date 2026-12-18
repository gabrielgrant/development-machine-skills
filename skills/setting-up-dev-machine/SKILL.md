---
name: setting-up-dev-machine
description: Bootstraps a fresh Ubuntu machine into the managed dev-machine pattern (etckeeper, server-config repo with host package manifest, chezmoi dotfile loaders, Devbox Global, direnv). Use when setting up a new dev server/VM from scratch, or when asked to "set up this machine", "bootstrap the dev box", or install the baseline tooling on a clean install. For machines with existing state, use migrating-dev-machine instead.
---

# Setting up a dev machine

Use this workflow for a new Ubuntu server. For a machine with existing
state, follow [migrating-dev-machine](../migrating-dev-machine/SKILL.md).

## Before you start

Use an Ubuntu account with a writable home directory, Bash, sudo access,
and network access to apt repositories and installer downloads. Start an
agent on a machine that can run ordinary `ssh` commands to the target.
Give it this checkout. If the server lacks Git, transfer the setup script
and its templates over SSH.

Run the setup commands as the target user so chezmoi and the generated
shell files land in the right home directory. Set `SERVER_CONFIG_DIR`
in the shell where you run the commands. The default is
`export SERVER_CONFIG_DIR="$HOME/server-config"`.

If the server requires Tailscale before SSH is reachable, establish
that connection first. [Tailscale first access](reference/tailscale-first-access.md)

## Bootstrap the managed base

### 1. Record the baseline

Take a provider snapshot if available. Record `cat /etc/os-release`,
`id`, and `df -hT` under
`$SERVER_CONFIG_DIR/inventories/<host>-baseline/`.

### 2. Apply the host configuration

Run `bash scripts/apply.sh` from this skill's directory on the target.
It starts with Git and etckeeper so the later package and service
changes are recorded under `/etc`. It initializes the config repo and
adds this repo as its [base layer](../../base/README.md): a submodule at
`$SERVER_CONFIG_DIR/base`, pinned to the commit you're running from,
which must be pushed. It then installs the base and personal apt
packages, runs the base and personal host scripts, installs chezmoi in
`~/.local/bin` and Devbox in `/usr/local/bin`, and applies the dotfiles.

From then on, `$SERVER_CONFIG_DIR/host/apply.sh` is a wrapper around the
pinned base copy. For machine-specific changes, edit
`host/apt-packages.txt`, `host/scripts.d/` or `dotfiles/` and rerun it.
To pick up base fixes, review the diff, move the submodule pin, commit,
and rerun it.

For a machine that joins a server-config shared with other machines,
clone that repo with `--recurse-submodules` instead, write the machine's
name to `~/.config/server-config/machine`, and run its `host/apply.sh`.
Its own files then go in `machines/<name>/` instead of `host/`. To
rebuild a machine that already has a `machines/<name>/`, reuse that
name.
[Several machines](../../base/README.md#several-machines)

Open a fresh Bash login shell after the first apply. Before committing,
check `git -C "$SERVER_CONFIG_DIR" var GIT_AUTHOR_IDENT`. Set
`user.name` and `user.email` in that repository if they are missing.

### 3. Check the shell configuration

The base layer supplies the shell configuration through chezmoi: the
`.bashrc`/`.profile` loader blocks (modify scripts that preserve the
surrounding startup files), the numbered snippets in
`~/.config/shell/{bashrc,profile}.d/`, the direnv helper, and the
global git ignore. `apply.sh` adds one-line stubs and an
`.chezmoiexternal.toml.tmpl` to `$SERVER_CONFIG_DIR/dotfiles/` that
pull them from the pinned base. Confirm `chezmoi diff` is empty and a
fresh login shell has `~/.local/bin` and Devbox Global on PATH.

The chezmoi config uses umask `022` so files get consistent
permissions however chezmoi is run. Add machine-specific snippets and
dotfiles with `chezmoi add` as usual; skip a base one by listing its
target in `dotfiles/.chezmoiignore`. Triage later
installer edits with [normalizing-dotfiles](../normalizing-dotfiles/SKILL.md).

On a rebuild, use the recorded chezmoi sources and restore any
prerequisites for their installer scripts before applying them. Restore
tools such as `repo-env` before enabling services that run them.
[Rebuild workflow](../migrating-dev-machine/reference/new-server.md)

### 4. Add any required host services

Use idempotent scripts in `$SERVER_CONFIG_DIR/host/scripts.d/` for
setup that needs an apt repository, keyring, or checked binary download.
The Docker template shows how to let the script register a repository
and let the apt manifest own the packages. [Docker template](templates/install-docker.sh)

### 5. Set up Devbox Global

List the tools in the machine layer's `devbox-global/packages.txt` (a
shared repo's root `devbox-global/packages.txt` for tools every machine
gets), then rerun `host/apply.sh`, which adds what is missing and copies
`devbox.json` and `devbox.lock` into the machine layer's
`devbox-global/`:

```bash
printf '%s\n' ripgrep@latest jq@latest fd@latest fzf@latest bat@latest gh@latest \
    >> "$SERVER_CONFIG_DIR/devbox-global/packages.txt"
devbox global add ripgrep@latest      # apply.sh skips Devbox until Nix exists
"$SERVER_CONFIG_DIR/host/apply.sh"
```

The first Devbox package operation installs Nix if it is missing. On a
fresh server this needs sudo and changes system configuration. Review
`sudo etckeeper vcs status --short` and record the installer changes
with `sudo etckeeper commit "Install Nix for Devbox Global"` if needed.
Commit the list and both Devbox files to server-config so the resolved
package versions are available for a rebuild.

### 6. Verify

In a fresh Bash login shell, confirm that `devbox`, `direnv`,
`chezmoi`, and `rg` each resolve. Check that `chezmoi diff` and
`sudo etckeeper vcs status --short` are clean. Rerun
`$SERVER_CONFIG_DIR/host/apply.sh` and look for `No changes`. Commit
each configuration change to server-config as you go.

## Add the tools you need

The base setup requires Bash and the SSH handoff. It can finish before
installing an agent or any language toolchain on the target.

- Install the agent CLI and its dependencies through
  [installing-dev-tools](../installing-dev-tools/SKILL.md). The whole
  agent setup, with its manual steps marked, is in
  [reference/agent-setup.md](reference/agent-setup.md).
- Install the skill pack. Until then, agents read the skills from the
  checkout. The Skills CLI needs Node with npm/npx in a login shell, so
  provision Node first, then follow the
  [skill-pack instructions](../installing-dev-tools/SKILL.md#agent-skills-and-global-agent-config)
  to record and replay the pack.
- For Codex, install and approve the
  [repo-environment hook](../using-project-envs/SKILL.md#codex-threads).
- Install a Rust toolchain with Cargo before enabling the pinned
  `repo-env` installer. Follow the
  [project environment setup](../using-project-envs/SKILL.md#install-repo-env).
- Record any other runtime installers and their shell
  integration in server-config. Put any shell integration in a
  chezmoi-managed snippet.

## Why a shell script and manifest, not Ansible

The declarative **manifest is the asset**, not the tool: `apt install`
is already idempotent, and drift detection is a `comm` against
`apt-mark showmanual` (built into apply.sh and the audit). Several
machines are covered by [layers](../../base/README.md#layers): each
machine applies the union of its layers' lists. Reintroduce Ansible (or
similar) if machines need to be driven from one place rather than each
applying itself, or for templated system config files, or more than a
handful of managed services. At that point, translate the layers'
`apt-packages.txt` and `scripts.d/` into roles and keep the same layer
boundaries.
