---
name: using-project-envs
description: Sets up and uses per-repo development environments on a managed dev machine — personal Devbox overlays for third-party repos, direnv auto-activation, and direnv exec for coding agents and non-interactive launches. Use when starting work in a checkout, cloning a repo, launching an agent (claude/codex) inside a project, when tools are missing in a repo, or when a repo lacks devbox/devcontainer config that shouldn't be committed upstream.
---

# Using project environments

Two modes, chosen by ownership:

- **In-repo** (repos you control, and the default for new projects with no
  origin remote): committable `devbox.json` + `.envrc` in the repo itself.
  Works out of the box on any machine, nothing to migrate later.
- **Overlay** (third-party repos, the default when an origin exists): env
  config stored centrally in
  `$SERVER_CONFIG_DIR/environments/<host>/<owner>/<repo>/`, activated by a
  repo-local `.envrc` excluded via `.git/info/exclude` (never committed,
  never in `.gitignore` — that file is upstream's).

`repo-env setup` picks the default from the remote; override with
`--in-repo` / `--overlay`. For a repo you control that already has an
origin, prefer `--in-repo`.

## Install repo-env

`repo-env` is built from Rust source. The [base layer](../../base/README.md)
handles all of it: rustup in Devbox Global with a default toolchain, and a
chezmoi stub that runs the
[installer](templates/run_onchange_install-repo-env.sh) when `host/apply.sh`
runs. The installer builds the copy in the pinned base checkout, so
repo-env's version follows the base pin, and uses Cargo's
`--root ~/.local` to install into `~/.local/bin`. Cargo records the
install in `~/.local/.crates.toml`, which the audit reads. Check
`command -v repo-env` in a fresh login shell before enabling services that
use it.

To upgrade, move the machine's base pin and rerun `host/apply.sh`; the
installer reruns when repo-env's source changed. On an unmanaged machine,
`cargo install --git <this repo> --rev <commit> --root ~/.local --locked
repo-env` does the same from a pushed commit.

## Entering a repo for the first time

`new-project` (scripts/new-project.sh, installed to `~/.local/bin` by
the [base layer](../../base/README.md)) is the whole path in one
command, and needs no agent:

```bash
new-project my-thing            # ~/repos/my-thing, created if absent
new-project --serve my-thing    # ...and give it a persistent agent
new-project --serve existing    # serve a repo that's already set up
new-project --in-repo ~/repos/a-clone   # a repo you own that has an origin
```

It creates the directory if needed, runs `repo-env setup --git-init`,
and makes the initial commit if HEAD is unborn — that last step matters
because an unborn HEAD passes every check here and then breaks
worktree-spawning agents (running-persistent-agents). It commits only
the environment files: it also runs on directories that already have
content, where a blind `git add -A` on a repo with no `.gitignore` is
how build output and secrets get committed. Anything else is reported,
not staged. With `--serve` it first gets workspace trust — opening
`claude` for the person to accept the dialog (it defaults to "No"),
then closing it once `~/.claude.json` records the acceptance — and
then appends the repo to the machine layer's `host/claude-rc-repos.txt`,
commits that one file in server-config, and runs `enable-claude-rc.sh`, so
enabling lives in one place. The commit holds only that repo's line,
even when server-config has other uncommitted edits (in the list or
elsewhere); those are left as they were. Run from a terminal with neither `--serve` nor `--no-serve`,
it asks.

The four entry shapes — empty directory, directory with files but no
git, a repo with history, a clone — differ on only two axes: whether
there is a commit, and whether there is an origin. (A bare repo is not
one of them; clone it first.) The steps by hand:

```bash
cd ~/repos/some-project
repo-env setup        # offers git init if needed (--git-init to skip the
                      # prompt); then in-repo or overlay per the rules above
# in-repo:  devbox add <pkgs>            then commit devbox.json/.lock + .envrc
# overlay:  devbox add <pkgs> --config "$(repo-env path)"
#           then commit $SERVER_CONFIG_DIR
```

After that, `cd` into the repo auto-activates (direnv hook). `repo-env
doctor` verifies a checkout, including a stale overlay key after a remote
change. If the repo should also host a persistent remote agent:
`systemctl --user enable --now claude-rc@<repo>`
(running-persistent-agents). Without repo-env, the manual overlay equivalent is an `.envrc`
containing `use_personal_devbox <host>/<owner>/<repo>` (helper installed
by setting-up-dev-machine).

## Check that a repo declares what it uses

The machine has global tools (Devbox Global's Node, rustup, rg, jq…), so
a repo can work here while declaring nothing, then break on CI, another
machine, or for a collaborator. Before calling a repo's environment done,
run its build or test command with *only* what the repo declares:

```bash
repo-env check <build or test command>
```

It runs the command through the repo's `.envrc` (devbox, fnm for
`.nvmrc`, a flake) on a minimal PATH: system, Nix and Devbox's own
binary, plus the base layer's version resolvers (fnm, rustup and its
proxies). The repo declares a version (`.nvmrc`, `rust-toolchain.toml`),
and the resolver applies it, so the repo isn't expected to declare the
resolver itself.

A missing command there is a missing declaration. Add it to the repo's
environment (`devbox add`, an `.nvmrc`, a `rust-toolchain.toml`), not to
Devbox Global. `devbox run --pure` is stricter but ignores the `.envrc`,
so it wrongly fails repos whose runtime comes from `.nvmrc` or a flake.

**For agents:** if a project needs a tool, it belongs in the project's
environment, even when the command already works because the tool is
installed globally. Finding it on PATH doesn't mean the project declares
it.

## Runtime version authority

One authority per runtime — never two declarations:

| Project has | Authority |
|---|---|
| `.nvmrc` or `.node-version` | fnm (the `.envrc` runs `fnm install` and puts that version first on PATH) |
| `rust-toolchain.toml` | rustup (devbox may supply rustup itself) |
| `devbox.json` pinning a runtime | devbox |
| `flake.nix` with `use flake` in a committed `.envrc` | the flake. Review it, then `direnv allow`; the base layer enables flakes |
| `packageManager` field (pnpm/yarn) | the package manager in the repo's devbox (`devbox add pnpm@<major>`); pnpm switches itself to the exact `packageManager` version |
| nothing | pin in your overlay's devbox.json |

Outside any repo, Node comes from Devbox Global, so login shells,
systemd units and scripts have `node`/`npx`. A repo's own version comes
from its environment. Global CLIs run through `npx`. Anything a project calls by
name, like `pnpm`, goes in that project's environment, not a global
install or a machine-wide `corepack enable`. Before switching an
existing pnpm repo, match the pnpm major that created its
`node_modules` (`packageManager` in `node_modules/.modules.yaml`), or
pnpm will rebuild it.

## Launching agents / non-interactive commands

An interactive shell that has `cd`-ed into the repo has the environment,
and **every child process inherits it** — launching `claude` or `codex`
from a repo shell (e.g. inside tmux, with `claude --remote-control` for
remote steering) needs nothing special.

direnv's hook only fires around interactive prompts, so anything that
*bypasses* an interactive repo shell — systemd units, an agent portal,
editor tasks, cron, or a command run from outside the repo — must go
through:

```bash
repo-env exec claude          # = direnv exec <git-root> claude
repo-env exec npm test
```

The test is "did this process's ancestry pass through an interactive
shell prompt inside the repo?" — if unsure, `repo-env exec` is always
correct (direnv makes it a no-op when the env is already loaded).

Why Claude Code and Codex need different handling, and what each
needs, is in [reference/agent-harnesses.md](reference/agent-harnesses.md).

### Codex threads

Codex's remote-control daemon starts every thread without passing
through a repo prompt. Each thread's shell is a snapshot of an
interactive login shell, so `.bashrc` applies but direnv never loads.
A global `PreToolUse` hook rewrites each shell command to `repo-env exec
bash -c '<command>'`. It does this only when the command's directory is
in a git repo whose root `.envrc` direnv has allowed; anything else
passes through. A blocked `.envrc` would make `direnv exec` refuse to
run the command, so the hook skips it. It only runs under Codex, not in
other bash shells. Set `REPO_ENV_HOOK=0` in Codex's environment to
turn it off.

The same script is also registered for `SessionStart` and
`SubagentStart`, so each thread and each subagent is told once that its
commands are wrapped, and not to add `repo-env exec` or install tools
outside the environment. Where the `.envrc` is blocked, the agent is told
on every command to ask you to run `direnv allow`, because that is
exactly when its tools go missing. If the hook can't check the
environment, it says so. Where there is no environment it stays silent.

The [base layer](../../base/README.md) installs the script as
`~/.local/bin/codex-repo-env-hook` and `templates/codex-hooks.json` as
`~/.codex/hooks.json`, through chezmoi. A machine that keeps its own
Codex hooks lists `.codex/hooks.json` in `dotfiles/.chezmoiignore` and
merges the three entries into its own file.

Then approve it once per machine: open `codex` in a terminal, run
`/hooks`, and trust its three entries. Codex's interactive screens
show "hooks need review" until you do. Codex stores the approval as a hash in
`~/.codex/config.toml`, which Codex rewrites and chezmoi does not track.
An unapproved hook is skipped without any warning, so check after a
rebuild. The hash covers the hook's entry in `hooks.json`, not the
script, so editing the script needs no new approval.

The `permissionDecision: "allow"` it returns only carries the rewritten
command. Codex's approval policy still applies to that command. Rules
that match command prefixes now see `repo-env exec bash -c …`. Each
command in a devbox repo pays about 0.6 s of environment loading and
prints a `direnv: loading` line on stderr.

## Devbox overlay vs Dev Container

Default to the Devbox overlay. Reach for a Dev Container when you need OS
isolation, a specific distro/libc, compose-based services, or separated
agent credentials/home. Keep external devcontainer configs in the same
overlay dir (`.devcontainer/devcontainer.json`) and run
`devcontainer up --workspace-folder <repo> --config <overlay>/.devcontainer/devcontainer.json`.

## Upstreaming an overlay

Overlays are stored upstream-shaped, so proposing them is a copy:
`cp "$(repo-env path)"/devbox.json . && cp "$(repo-env path)"/devbox.lock .`
on a clean branch, review, PR. Don't use a long-lived personal branch in
the upstream repo as your environment store — it entangles env commits
with work branches and syncs poorly across machines.
