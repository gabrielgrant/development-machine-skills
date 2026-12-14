# Base layer

What every machine that follows these skills needs, applied mechanically
rather than copied by hand. A machine's server-config pins this repo as a
git submodule at `server-config/base` and layers its own choices on top.
Updating a machine means moving the pin and rerunning `host/apply.sh`.
Fixes made here then reach every machine, instead of each machine keeping
whatever copy it was set up with.

## What's in it

| Part | Applied by | Contents |
|---|---|---|
| `host/apt-packages.txt` | `apply.sh` (union with the machine's list) | packages the pattern needs: etckeeper, direnv, the repo-env build deps, bubblewrap for Codex's sandbox |
| `host/scripts.d/` | `apply.sh` (before the machine's own scripts) | enabling the Claude and Codex supervisors (links to the skill templates); enabling Nix flakes for flake-based repos |
| `devbox-global/packages.txt` | `apply.sh` adds any missing to Devbox Global | rustup (with `RUSTUP_HOME=$HOME/.rustup`), the default Node, and fnm for repos with `.nvmrc`/`.node-version` |
| `chezmoi/externals.toml` | chezmoi, via the machine's `dotfiles/.chezmoiexternal.toml.tmpl` | shell snippets, direnv helper, global git ignore, `new-project`, supervisor units and the `claude-rc-run` wrapper, the Codex hook |
| `chezmoi/stubs/` | `apply.sh` copies each into `dotfiles/`, and keeps unmodified ones in step | one-line chezmoi stubs that `include` base scripts: the `.bashrc`/`.profile` loaders and the repo-env and Codex installers |
| `skills/setting-up-dev-machine/scripts/apply.sh`, `skills/auditing-dev-machine/scripts/machine-audit.sh` | `host/apply.sh` and `host/machine-audit.sh` are wrappers | the converge and audit tools themselves |

Files the skills already ship (units, hook, `new-project`, enable scripts)
are referenced where they live, so each has a single copy.

## What stays in server-config (personal)

The machine's own choices and data: extra apt packages and host scripts,
Devbox Global's tool list, `.gitconfig`, Claude settings
(`modify_settings.json`; set `cleanupPeriodDays` there), the
`claude-rc-repos.txt` list, `agent-skills.txt`, per-repo environments,
and inventories.

## Rules

- **Additive and choice-free.** Base holds what the pattern needs to
  work, not preferences. Base code reads personal data (e.g.
  `enable-claude-rc.sh` reads `host/claude-rc-repos.txt`) rather than
  embedding it.
- **Opting out.** List a base package or host script name in
  `host/base-skip.txt`; list a base dotfile's target in
  `dotfiles/.chezmoiignore`; replace a host script by giving a personal
  one the same name; replace a stub by editing the copy in `dotfiles/`.
  A Claude-only machine, for example, skips `enable-codex-rc.sh`, the
  `.codex/*` and `codex-rc.service` targets, and the Codex installer
  stub.
- **Pin, don't track.** The submodule pins a reviewed commit. To update,
  read the diff (`git -C base log -p <old>..<new> -- base skills/*/templates
  skills/*/scripts`), move the pin, commit, and rerun `host/apply.sh`.
- **Pushed commits only.** Another machine can fetch only commits that
  exist on the remote.
