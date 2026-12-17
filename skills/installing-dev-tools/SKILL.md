---
name: installing-dev-tools
description: Decides where a new tool belongs on a managed dev machine (host manifest, Devbox Global, project overlay, nix flake, pinned binary, or wrapped curl|bash installer) and installs it reproducibly. Use when installing any CLI, runtime, language toolchain, or package on the dev machine, when a tool ships only a curl|bash installer, or when apt/npm -g/cargo install/pipx is about to be run ad hoc.
---

# Installing dev tools

Two decisions, in order: **which layer**, then **which install method**.
Every install ends with a commit to `$SERVER_CONFIG_DIR` recording what and
why — an install that isn't recorded is drift.

## 1. Which layer

| Requirement | Layer |
|---|---|
| Needed to administer/bootstrap the machine (docker, ssh, tmux) | host manifest (`$SERVER_CONFIG_DIR/host/apt-packages.txt` + apply.sh) |
| Useful in nearly every shell, outside any repo (rg, jq, gh, the default Node) | Devbox Global |
| Needed only for one checkout | Project overlay (see using-project-envs) |
| Project already declares it (`.nvmrc`, `rust-toolchain.toml`, `devbox.json`, `.devcontainer/`) | Use the project's mechanism |
| Requires OS/container isolation | Dev Container |
| One-time experiment | Temporary — don't persist; promote if it recurs |

One authority per runtime, no duplicates: if a project has `.nvmrc` or
`.node-version`, that file owns Node there (through fnm) — don't also pin
Node in devbox.

**Machine-wide, a runtime gets either a resolver or a default; per project,
whatever the project declares.** The deciding question is whether the
tool picks the project's version *when a command runs*, or needs a shell
to activate it first:

- **Rust:** rustup's `cargo`/`rustc` are proxies that read the current
  directory's `rust-toolchain.toml` on every invocation. Per-project
  versions therefore work in any context (systemd units, scripts, agent
  threads), and one global rustup serves every repo. Rust also has one
  official manager and one version file, which the official tools read.
- **Node:** there are no `node` proxies that read the version file on
  every run, and Node has competing version files (`.nvmrc`,
  `.node-version`, `engines`) that Node itself never reads. So the global
  layer provides a *default* Node, and a repo's version is applied by its
  environment: `repo-env setup` writes an `.envrc` that runs fnm for an
  `.nvmrc`/`.node-version` (installing the version on first use), or the
  repo pins `nodejs@<version>` in devbox. fnm replaced nvm here because
  nvm is a shell function that has to be sourced, so it does nothing in
  scripts and units, and nothing recorded how it was installed. fnm is a
  plain binary that Devbox Global installs.

rustup, fnm and the default Node are installed through Devbox Global, as
part of the base layer (`base/devbox-global/packages.txt`). Devbox's
rustup plugin moves `RUSTUP_HOME` into Devbox's own state, so apply.sh
sets it back to `~/.rustup`. Keep one shared toolchain store rather than
per-project toolchains: don't add `rustup` to a repo's devbox without
also setting `RUSTUP_HOME=$HOME/.rustup` there. A runtime with no
run-time resolver gets the Node treatment.

## 2. Which install method (escalation ladder)

Try each level; stop at the first that works.

1. **Nixpkgs**: `devbox search <tool>` → `devbox add <tool>@<version>`
   (or `devbox global add`).
2. **Upstream flake**: package entry `github:vendor/tool/v1.2.3`.
3. **Own local flake** in `$SERVER_CONFIG_DIR/packages/<tool>/` for tools
   shipping static binaries — pinned, checksummed, cleanly removable.
4. **Host-script-managed binary**: an idempotent script in
   `$SERVER_CONFIG_DIR/host/scripts.d/` — pinned URL, checksum verify,
   skip-if-present, symlink into `~/.local/bin`. For host-level tools.
5. **Wrapped official installer** — when the installer does real work
   (auth, platform detection, self-update). Codify, don't just run it:
   - download the script, read it, and pin a version if it takes one
   - record the SHA-256 of the script you read. The recorded invocation
     downloads to a temp file, checks that hash, and only then runs it,
     so a later run can't execute a script nobody reviewed. Never pipe a
     download straight into a shell. When upstream changes the script,
     the check fails: read the new version, then update the hash.
     Example: `base/dotfiles/scripts/install-codex-standalone.sh`
   - disable profile modification where supported
     (e.g. `PROFILE=/dev/null` or
     `PROFILE=~/.config/shell/bashrc.d/20-<tool>.sh`)
   - if it may still edit dotfiles: snapshot `.bashrc`/`.profile` first,
     diff after, then run the normalizing-dotfiles skill on the diff
   - record the exact invocation in `$SERVER_CONFIG_DIR` (chezmoi
     `run_onchange_` script for user tools; `host/scripts.d/` for host tools)
6. **Temporary unmanaged**: evaluation only. Note it somewhere visible;
   promote or remove before it becomes load-bearing.

Never install tools from a devbox `init_hook` (runs every shell entry).

## Agent skills and global agent config

For globally installed skill packs, record each source repo, one per line,
in `$SERVER_CONFIG_DIR/agent-skills.txt`. A line is either `owner/repo`,
which follows the default branch, or `owner/repo@<tag or full commit>`,
which pins it. Pin sources you don't control: `skills update` keeps a
pinned source at its commit, so nothing new from it runs until you have
read the upstream changes and moved the pin. Your own packs can follow
the default branch. Make Node, npm, and npx
available before replaying the list. This example installs for both
Codex and Claude Code. To target a different set of agents, edit the
list after `--agent`.

```bash
(
    while IFS= read -r repo; do
        [ -n "$repo" ] || continue
        npx -y skills add "$repo" --global --agent codex claude-code \
            --skill '*' --yes </dev/null || exit
    done < "$SERVER_CONFIG_DIR/agent-skills.txt"
)
```

Installed copies don't update themselves, so refresh them whenever the
packs change, and as part of a machine audit:

```bash
npx -y skills update --global
```

This refreshes the skills already installed. In a terminal, it asks
before installing an update that the skills.sh security audits flag.
Without a terminal, as in an agent's shell, it installs the update and
prints the warning, so read the output and report any flagged skill.

A skill that a source added after it was installed isn't installed by
`update`, only listed (`N new skills available from <source>: ...`; the
list is cut off after five names, and
`npx skills add <source> --list` shows them all). Read a new skill's
`SKILL.md` and scripts before installing it, then install it by name:

```bash
npx -y skills add <owner/repo> --global --agent codex claude-code \
    --skill <name> --yes </dev/null
```

Don't use `skills update --discover` for this. It installs every new
skill from every tracked source without asking, even in a terminal.

`--skill '*'` installs every skill the source repo exposes. The Skills
CLI finds skills under `skills/`, and also in the source repo's own
agent directories (`.agents/skills`, `.claude/skills`). Those are often
the repo's internal development skills, which you don't want. If a
listing shows any, name the skills you want with `--skill <name>`
instead. A source repo can hide internal skills by setting
`metadata: {internal: true}` in their frontmatter.

### Skills for one repo

A pack whose skills only matter in some repos belongs in those repos,
not the global list. Global skills are offered in every session, and a
skill with an eager description will act in repos that don't use its
workflow. In each repo that uses the pack, install without `--global`:

```bash
npx -y skills add <owner/repo> --agent codex claude-code \
    --skill <name> --yes </dev/null
```

This writes `.agents/skills/` (Codex), `.claude/skills/` (symlinks for
Claude Code) and `skills-lock.json`. Commit all three in repos you
own; `npx skills install` restores them and `npx skills update -p`
refreshes them. Don't commit them to third-party repos.

### Global agent configuration

Track hand-edited global agent configuration with chezmoi, such as
`~/.claude/CLAUDE.md`, `~/.claude/settings.json` and
`~/.codex/hooks.json`. The Codex hook that applies repo environments
([using-project-envs](../using-project-envs/SKILL.md#codex-threads))
also needs a one-time approval in Codex's `/hooks` screen on each
machine. Codex stores that approval in its own untracked config, so a
rebuild skips the hook without any warning until it is approved again.
Restore installed
skill copies from the pack list. Keep session state and credentials
in backups.

## After any install

1. Fresh login shell: `command -v <tool>` works.
2. `chezmoi diff` clean (or triaged via normalizing-dotfiles).
3. Rerun of the install step is a no-op.
4. If Devbox Global changed, record it: list the package in the machine
   layer's `devbox-global/packages.txt`, or in a shared layer's for a
   tool every machine should get, and sync the tracked copy. `devbox
   global add` edits only the live config, so otherwise the repo
   silently desyncs, and the audit reports the package as `unlisted`.
   Rerunning `host/apply.sh` does the sync, or copy by hand into the
   machine layer (`machines/<name>/devbox-global/` in a shared repo):
   ```bash
   cp ~/.local/share/devbox/global/default/devbox.{json,lock} \
      "$SERVER_CONFIG_DIR/devbox-global/"
   ```
   To remove one, `devbox global rm` it and take it out of the list. On
   other machines sharing the list, the audit then shows it as
   `unlisted` until it's removed there too.
5. Commit with provenance: method, version, reason.
