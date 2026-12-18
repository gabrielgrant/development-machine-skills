# Base layer

What every machine that follows these skills needs, applied mechanically
rather than copied by hand. A machine's server-config pins this repo as a
git submodule at `server-config/base` and layers its own choices on top.
Updating a machine means moving the pin and rerunning `host/apply.sh`.
Fixes made here then reach every machine, instead of each machine keeping
whatever copy it was set up with.

Base is the first of a machine's [layers](#layers). Others can sit
between it and the machine's own: a part shared by several machines, or
an opt-in mixin.

## What's in it

| Part | Applied by | Contents |
|---|---|---|
| `host/apt-packages.txt` | `apply.sh` (union with the other layers' lists) | packages the pattern needs: etckeeper, direnv, the repo-env build deps, bubblewrap for Codex's sandbox |
| `host/scripts.d/` | `apply.sh` (before later layers' scripts) | enabling the Claude and Codex supervisors (links to the skill templates); enabling Nix flakes for flake-based repos |
| `devbox-global/packages.txt` | `apply.sh` adds any missing to Devbox Global | rustup (with `RUSTUP_HOME=$HOME/.rustup`), the default Node, and fnm for repos with `.nvmrc`/`.node-version` |
| `chezmoi/externals.toml` | chezmoi, via `chezmoi/layer-externals.tmpl` and the machine's `dotfiles/.chezmoiexternal.toml.tmpl` stub | shell snippets, direnv helper, global git ignore, `new-project`, supervisor units and the `claude-rc-run` wrapper, the Codex hook |
| `chezmoi/stubs/` | `apply.sh` copies each into `dotfiles/`, and keeps unmodified ones in step | one-line chezmoi stubs that `include` base files: the `.bashrc`/`.profile` loaders, the externals of every layer, and the repo-env and Codex installers |
| `lib/layers.sh` | sourced by `apply.sh`, the audit, `enable-claude-rc.sh` and `new-project` | resolving the layers and merging their lists |
| `skills/setting-up-dev-machine/scripts/apply.sh`, `skills/auditing-dev-machine/scripts/machine-audit.sh` | `host/apply.sh` and `host/machine-audit.sh` are wrappers | the converge and audit tools themselves |

Files the skills already ship (units, hook, `new-project`, enable scripts)
are referenced where they live, so each has a single copy.

## What stays in server-config (personal)

The machine's own choices and data: extra apt packages and host scripts,
Devbox Global's tool list and config, `.gitconfig`, Claude settings
(`modify_settings.json`; set `cleanupPeriodDays` there), the
`claude-rc-repos.txt` list, `agent-skills.txt`, per-repo environments,
and inventories.

## Rules

- **Additive and choice-free.** Base holds what the pattern needs to
  work, not preferences. Base code reads personal data (e.g.
  `enable-claude-rc.sh` reads `host/claude-rc-repos.txt`) rather than
  embedding it.
- **Opting out.** List a base package or host script name in
  `host/skip.txt` (`host/base-skip.txt` also works), and a Devbox
  Global package in `devbox-global/skip.txt`; list a base dotfile's
  target in `dotfiles/.chezmoiignore`; replace a host script by giving
  a personal one the same name; replace a stub by editing the copy in
  `dotfiles/`. A Claude-only machine, for example, skips
  `enable-codex-rc.sh`, the `.codex/*` and `codex-rc.service` targets,
  and the Codex installer stub.
- **Pin, don't track.** The submodule pins a reviewed commit. To update,
  read the diff (`git -C base log -p <old>..<new> -- base skills/*/templates
  skills/*/scripts`), move the pin, commit, and rerun `host/apply.sh`.
- **Pushed commits only.** Another machine can fetch only commits that
  exist on the remote.

## Layers

`base/lib/layers.sh` resolves a machine's layers, and `apply.sh` applies
them in this order:

1. **base**: `server-config/base/base`, this directory.
2. **extra layers**: each line of the machine layer's `layers.txt`, a
   path relative to server-config, in order. These are mixins, or a
   shared repo pinned as a submodule.
3. **the repo root**: only when the machine layer is `machines/<name>/`.
   It is the part that every machine sharing the repo gets.
4. **the machine layer**: `machines/<name>/` when the machine has a
   name, otherwise server-config itself.

The name comes from `$SERVER_CONFIG_MACHINE` or
`~/.config/server-config/machine`. With no name, server-config is one
machine's repo, as it was before layers were generalized, and the layer
list is base plus the repo root.

### What a layer holds

Any layer may have these:

| File | Merge rule |
|---|---|
| `host/apt-packages.txt` | union |
| `host/scripts.d/*.sh` | run in layer order; a later layer's script of the same name replaces it |
| `host/skip.txt` (or `host/base-skip.txt`) | apt packages and host scripts that earlier layers add but this machine leaves out; a later layer can list them again |
| `devbox-global/packages.txt` | union; for a name listed twice, the later layer's version wins |
| `devbox-global/skip.txt` | Devbox Global packages from earlier layers to leave out, by name |
| `chezmoi/externals.toml` | a chezmoi template included after base's; `{{ .layerDir }}` is the layer's absolute path, for `file://` URLs |

Some state has exactly one owner, so it can't be merged:

| State | Owner |
|---|---|
| `host/apt-baseline.txt`, `host/claude-rc-repos.txt` | the machine layer |
| Devbox Global's `devbox.json` and `devbox.lock` (the tracked copy, in `devbox-global/`) | the machine layer. Other layers contribute package names, and `apply.sh` only adds them. A package dropped from every list stays installed until it's removed by hand, and the audit reports it as `unlisted` |
| the chezmoi source dir, `dotfiles/` | server-config. Other layers contribute externals, not source files. Stubs come from base only, so a mixin installs through a host script rather than a chezmoi `run_` script |
| `environments/`, `packages/`, the base pin | server-config. Overlays are keyed by repo, not by machine, so machines sharing a repo share them |

`apply.sh` refuses to run when the layout is ambiguous. That happens
when `machines/` exists but this machine has no name, when the repo
root holds a file that only one machine should own, or when
`layers.txt` lists a directory that is missing.

### Several machines

There are two ways to keep several machines' tooling in step:

- **One shared repo** (the default). Each machine clones the same
  server-config, has a name, and keeps its own files in
  `machines/<name>/`. Shared choices go at the repo root, where
  `host/`, `devbox-global/packages.txt` and `dotfiles/` serve every
  machine. A shared change is one commit, and other machines pick it up
  with `git pull` and `host/apply.sh`. Where a shared dotfile must
  differ, it's a chezmoi template on `{{ .machine }}`, which `apply.sh`
  writes to chezmoi's config.
- **A repo per machine, plus a shared repo.** Each server-config is one
  machine's repo, with no name set, and its `layers.txt` lists the
  shared repo pinned as a submodule. Use this when one machine is less
  trusted: in a shared repo, every machine's deploy key can read every
  other machine's config. The cost is moving a pin on each machine for
  every shared change.

To add a machine to a shared repo, clone it with `--recurse-submodules`,
write the name to `~/.config/server-config/machine`, and run
`host/apply.sh`. That creates `machines/<name>/` and snapshots its apt
baseline. To rebuild or replace a machine, do the same with its existing
name, so `apply.sh` picks up its `machines/<name>/`. To turn a one-machine repo into a shared one, move its
machine-only files (the table above, plus anything in `host/` or
`devbox-global/packages.txt` that the other machines shouldn't get) into
`machines/<name>/`, then name the machine and rerun `apply.sh`.

### Mixins

A mixin is a layer kept in its own repo, pinned as a submodule and
listed in `layers.txt`. It goes through the same review as base:
read the diff before moving the pin. A layer runs host scripts with
sudo and writes shell startup files, so adding someone else's mixin is
a supply-chain decision. Layers don't pull in other layers: only the
machine layer's `layers.txt` is read.
