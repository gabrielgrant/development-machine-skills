# How agent harnesses get a repo's environment

A repo's environment (devbox packages, `.envrc` exports) is loaded by
direnv, and direnv only loads it from an interactive shell's prompt hook.
Agents rarely run commands from such a shell, so each harness needs the
environment delivered another way. Claude Code and Codex differ because
of how many repos one process serves.

Observed on Claude Code 2.1 and Codex CLI 0.172 (December 2026), from
running processes, shell snapshots and the Codex source.

## Claude Code: one process per repo, environment inherited

Each `claude-rc@<repo>` unit (running-persistent-agents) launches
`repo-env exec claude remote-control` at the repo root. The supervisor
process therefore starts with the repo's environment. Every session it
spawns, worktree sessions included, inherits that environment as plain
process environment. That works even though a worktree has no `.envrc`
of its own: in overlay mode `.envrc` is git-ignored, so worktrees lack it.

Claude's Bash tool runs commands from a shell snapshot. The snapshot is
captured inside the session, so it exports the inherited PATH with the
repo's `.devbox/nix/profile/default/bin` first. Checked on live worktree
sessions of southamptonlanding.ca-v2 and lake-ontario-transport.

What Claude needs:

1. **Launch through `repo-env exec`.** The unit does this. A `claude`
   started any other way, such as from a shell without the direnv hook,
   has no repo environment.
2. **Workspace trust once per repo.** `new-project --serve` handles it.
3. **A restart after environment changes.** The environment is fixed
   when the supervisor starts. After `devbox add`, new binaries
   usually appear anyway, because PATH points at a profile directory
   that updates in place. New or changed variables and `.envrc` edits
   need `systemctl --user restart claude-rc@<repo>`.

## Codex: one daemon for every repo, environment applied per command

Codex remote control runs a single machine-wide app server
(running-persistent-agents/reference/codex.md), started from `~`, and
threads in any repo come from it. No single launch environment can be
right for all of them, so inheritance cannot help.

Each thread's shell is built from a snapshot of an interactive login
shell started in the thread's directory. `.bashrc` runs, which brings
in nvm and Devbox Global. direnv's hook runs only when a prompt is
shown, which never happens in a snapshot, so the repo environment never
loads. Before the hook, agents sometimes added `repo-env exec` by hand
(about two thirds of Cargo calls in one repo's sessions). When they
didn't, they used throwaway `/tmp` virtualenvs instead of the repo's
declared tools.

Codex has no per-project environment or init-script setting:

- `SessionStart` hooks can only add model context, not set variables.
- `shell_environment_policy` sets static variables only.

A `PreToolUse` hook can rewrite the command, though. The shell tool is
exposed to hooks as `Bash` with `{"command": …}`. A response of
`permissionDecision: "allow"` plus `updatedInput` replaces the command.
`allow` here only carries the rewrite: the outcome is still block or
continue, and Codex's approval policy applies to the new command.

`codex-repo-env-hook` (installed per the SKILL.md "Codex threads"
section) wraps the command as `repo-env exec bash -c '<command>'` only
when:

- the command's directory is in a git repo with a root `.envrc`;
- direnv has allowed that `.envrc` (`direnv status --json`,
  `foundRC.allowed == 0`). With a blocked `.envrc`, `direnv exec`
  refuses to run the command at all;
- the command isn't already wrapped.

Everything else passes through unchanged. The hook runs only in Codex
threads, not in other bash shells on the machine.

What Codex needs:

1. **The hook, installed and approved.** Codex runs a non-managed hook
   only after the user trusts it in the `/hooks` review screen. The
   interactive UI shows "N hook(s) need review"; `codex exec` skips
   unapproved hooks without any warning. The approval is a hash stored
   in `~/.codex/config.toml`, which chezmoi doesn't track, so a rebuild
   must approve it again. The hash covers the hook's *entry* in
   `hooks.json` (event, matcher, command string), not the script it
   runs. Editing `hooks.json` requires approving it again; editing
   the script does not.
2. **Nothing for worktrees, yet.** In overlay mode, a worktree's git
   root has no `.envrc`, so commands there would pass through
   unwrapped. Codex hasn't used worktrees here so far: there is no
   `~/.codex/worktrees`, and every recorded thread ran in a repo root.
   Revisit if that changes. The hook would then need to find the
   main checkout's `.envrc`.

The same script also answers `SessionStart` and `SubagentStart`, so
each thread and subagent is told once whether its commands are wrapped.
Subagents' shell commands go through `PreToolUse` like any other, so
they get the wrapping either way. Only the explanation needs the
separate event.

## Caveats common to both

- A command that changes into another repo (`cd ../other && make`)
  keeps the starting repo's environment, or none at all. Tool versions
  can then differ from what that repo declares.
- In devbox repos, loading the environment costs about 0.6 s per wrapped
  Codex command. Claude pays it once, at supervisor start.
- `direnv exec` prints `direnv: loading …` on stderr.
  `DIRENV_LOG_FORMAT=` did not silence it here.
- Codex's sandbox needs the system `bubblewrap` package on Ubuntu
  ([codex.md](../../running-persistent-agents/reference/codex.md)).
  Without it every sandboxed command fails, wrapped or not. Agents
  tend to blame the wrapper, because its command and `direnv: loading`
  line are what they see.
- Loading a devbox environment writes to the repo's `.devbox/`. In
  Codex's default `workspace-write` sandbox that's allowed, and wrapped
  commands work. In a `read-only` sandbox (e.g. `codex exec`'s default)
  they fail with `read-only file system`, and the agent has to escalate.
  Plain direnv repos without devbox don't need to write.
