# development-machine-skills

Agent skills for setting up and maintaining an Ubuntu development server.
You choose how to connect and what to work on. The agent handles setup,
tool installs, migrations, and drift cleanup using a versioned
`~/server-config` repository.

## Get started

- **Fresh server.** Give an agent this checkout and ordinary SSH access to
  the server. It can run the base setup before the target has an agent or
  language toolchains. [Fresh-server setup](skills/setting-up-dev-machine/SKILL.md)
- **Existing server.** Inventory the current state before adopting the
  layer model or moving to a new host. [Migration](skills/migrating-dev-machine/SKILL.md)

An agent can read the skills directly from the checkout. To install the
pack on a machine with Node and npm, run:

```bash
npx skills add gabrielgrant/development-machine-skills --global
```

On a managed machine, [record the pack in server-config](skills/installing-dev-tools/SKILL.md#agent-skills-and-global-agent-config)
so it can be restored.

## Work on a project

Run `repo-env setup` once in a checkout to configure its environment.
For a repo without an origin, the default is a committable Devbox config.
For a repo with an origin, the default is a private overlay. Use
`--in-repo` for an existing repo you own. Direnv activates the environment
when you enter the checkout. [Install repo-env and set up projects](skills/using-project-envs/SKILL.md)

## Launch a persistent agent session

- **Claude:** A remote-controllable claude process allows multiple threads
  to be opened in [claude.ai/code](https://claude.ai/code) or the
  native app. For a new or existing repo, run

  ```bash
  new-project --serve <repo>
  ```

  It opens `claude` once for you to accept workspace trust (if the
  repo isn't trusted yet), closes it, and enables `claude-rc@<repo>`.
  Plain `new-project <repo>` asks whether to do this.

  Each thread will get its own worktree session on the machine and will
  survive across crashes and reboots.

  To see which repos are being served (these are *user* units — plain
  `systemctl` without `--user` lists none of them):

  ```bash
  systemctl --user list-units 'claude-rc@*' --all     # running / failed
  systemctl --user list-unit-files 'claude-rc@*'      # enabled at boot
  journalctl --user -u claude-rc@<repo> -n 50 --no-pager
  ```

  For a session you also want to sit in
  locally, run `claude --remote-control` in tmux from the repo.

  More details in the
  [running-persistent-agents skill](skills/running-persistent-agents/SKILL.md)
  and the [Claude docs](https://code.claude.com/docs/en/remote-control).
- **Codex:** one daemon serves the whole machine, so nothing is set up
  per repo. [Pair once](skills/running-persistent-agents/reference/codex.md),
  then enable `codex-rc.service` so it survives reboots and crashes.
- **Containerized agents:** [Run a project in a container](https://github.com/gabrielgrant/opencode-docker-glibc)
  with its own environment.

## Maintain the machine

The host package manifest, chezmoi dotfiles, Devbox Global packages,
and per-repo overlays each own a different layer of configuration.
The private `server-config` repo records how to rebuild those layers.
See [the layer model and conventions](skills/managing-dev-machine/SKILL.md).
Several machines can share one server-config, each with its own
`machines/<name>/` beside what they share, and opt-in mixins can be
layered in. See [layers](base/README.md#layers).

| Task | Skill |
|---|---|
| Pick the right layer for a tool and record the install | [Installing dev tools](skills/installing-dev-tools/SKILL.md) |
| Reconcile installer edits to shell startup files | [Normalizing dotfiles](skills/normalizing-dotfiles/SKILL.md) |
| Find live state missing from config | [Auditing the machine](skills/auditing-dev-machine/SKILL.md) |
| Decide what to back up and what to rebuild | [Backing up the machine](skills/backing-up-dev-machine/SKILL.md) |
