---
name: running-persistent-agents
description: Runs persistent, remotely-accessible coding agents on the dev machine — one systemd-supervised claude remote-control per repo, surviving crashes and reboots and reconnecting to the same claude.ai threads. Day-to-day nothing is run on the machine — open claude.ai/code or the mobile app and work in the repo's environment; each thread gets its own worktree session there. Enabling an already-set-up machine for another repo is two commands, `claude` once in the repo to accept workspace trust, then systemctl --user enable --now claude-rc@<repo>. Use for first-time install on a machine, or to recover when something breaks — a thread died or duplicated in claude.ai/code, a worktree was orphaned, an old session needs reviving.
---

# Running persistent agents

For a Codex host (one machine-wide daemon, kept alive by `templates/codex-rc.service`), see [the Codex connection guide](reference/codex.md).

One systemd unit instance per repo runs `claude remote-control` as a
supervisor. Every thread opened in claude.ai/code or the mobile app
becomes its own session in its own git worktree on this machine; all
execution is local. After install, day-to-day use involves no commands
here — steer entirely from the app.

## Install

Once per machine. Prerequisite: `repo-env` installed *and recorded*
(using-project-envs — the `run_onchange_install-repo-env.sh` script in
`$SERVER_CONFIG_DIR/dotfiles/`, applied by `chezmoi apply`). The unit
finds it in `~/.local/bin` through `bash -lc`; a rebuild that restores
the unit without that script fails every start with "`repo-env` is not
on PATH".

The [base layer](../../base/README.md) supplies the rest: the
`claude-rc@.service` unit and its `claude-rc-run` wrapper (through
chezmoi) and `enable-claude-rc.sh` (run by `host/apply.sh`). All three
come from this skill's `templates/` and `scripts/` at the pinned base
commit. A machine supplies only the data, the list of repos to serve:

```bash
touch "$SERVER_CONFIG_DIR/host/claude-rc-repos.txt"     # one repo per line
```

In a server-config shared by several machines, the list is per machine:
`machines/<name>/host/claude-rc-repos.txt`
([layers](../../base/README.md#layers)).

On a machine without the base layer, copy `templates/claude-rc@.service`
to `~/.config/systemd/user/` and `scripts/claude-rc-run` to
`~/.local/bin/` (executable), `chezmoi add` both, and copy
`templates/enable-claude-rc.sh` to `$SERVER_CONFIG_DIR/host/scripts.d/`.

The linger flag and *which repos are enabled* aren't dotfile
state and would otherwise be pure drift — a rebuilt machine gets the
unit template back and no supervisors. Both live in the host layer
instead: `enable-claude-rc.sh` sets linger and enables the repos listed
in `host/claude-rc-repos.txt` (one per line, the record), and
`host/apply.sh` runs it. The script carries no machine state, so it
updates with the base pin. It enables
only repos whose workspace trust is already recorded and prints the
command for the rest, so a rebuild never leaves a crashlooping unit
behind (see the trust note below).

Once per repo, lazily — whenever a repo should first host a persistent
agent (its environment should already be set up per using-project-envs,
since the unit launches through `repo-env exec`). `new-project --serve
<repo>` (using-project-envs) does all of the below for a new or
existing repo: if the directory is untrusted it opens `claude` for you
to accept the dialog, closes it once the acceptance is recorded, then
records and enables the unit. By hand:

```bash
cd ~/repos/<repo> && claude    # once: accept the workspace trust dialog, then quit
systemctl --user enable --now claude-rc@<repo>   # %i = dir under ~/repos; waits until connected
systemctl --user status claude-rc@<repo>         # Status: "Connected (env_…), capacity 0/32"
```

The repo needs at least one commit. `--spawn=worktree` branches each
session from HEAD, so in a freshly `git init`ed repo the supervisor
connects but every thread fails: `Failed to create worktree for session
cse_…: Failed to resolve base branch "HEAD"` (verified 2026-12-14 on
2.1.346). `new-project` commits the environment files for you. By hand,
commit before enabling; the unit's preflight refuses to start without a
commit. Same-directory remote control (`/rc` in an interactive session)
doesn't need one.

Remote control refuses to start in an untrusted directory, and that
dialog needs a terminal — the unit can't accept it for you.

**Start and restart are synchronous.** The unit's wrapper,
`claude-rc-run`, holds `systemctl --user start|restart` until the
supervisor has registered with claude.ai, and the command exits non-zero
if it doesn't. Before starting the supervisor it checks for the known
misconfigurations: untrusted workspace, a blocked or denied `.envrc`, no
commits, another remote-control instance in the directory, and missing
`repo-env`/`claude`/`direnv`. Any of these fails the start at once with
exit 78. systemd doesn't retry those, and every problem found is listed,
each with its fix, on the unit's Status line. Fix them, then `systemctl
--user restart claude-rc@<repo>`:

```
$ systemctl --user restart claude-rc@<repo>
Job for claude-rc@<repo>.service failed because the control process exited with error code.
$ systemctl --user status claude-rc@<repo>
     Status: "Preflight failed: /home/…/<repo>/.envrc is blocked (new or changed since
             last approved). Review it, then: direnv allow … && systemctl --user restart …"
```

Other failures before the supervisor connects (it exits, or 5 minutes
pass) also fail the start, but are retried every 5s, since they may be
transient. A unit that hits its start limit ("Start request repeated too
quickly") stays down until `systemctl --user reset-failed
claude-rc@<repo>`.

The supervisor's output, filtered to the status screens that changed, is
in `journalctl --user -u claude-rc@<repo>`. If that comes back empty
for a unit that clearly ran, journald is probably writing only to its
volatile journal in `/run`. It does that after `/var` filled up (seen
on this pattern's first machine) and stays there until `sudo journalctl
--flush`. Read it with `sudo journalctl
_SYSTEMD_USER_UNIT=claude-rc@<repo>.service -n 50`, or for anything
older than the volatile journal keeps, `sudo grep … /var/log/syslog*`.

There is no headless way to accept trust, and one apparent way is a
trap: `claude -p '…'` in an untrusted directory *runs and exits 0*
while leaving `hasTrustDialogAccepted: false` in `~/.claude.json` — it
bypasses the check rather than recording consent, so the supervisor
still refuses. Nor is hand-editing that flag a shortcut worth taking:
it is a security boundary, the file is rewritten live by every running
session and every other supervisor, and an agent asked to do it should
expect to be blocked. Accept the dialog in a terminal.

**One remote-control owner per directory.** A supervisor that starts
while another instance (including a manual session that ran `/rc`) is
live in the same directory permanently gives up its bridge pointer, and
without one it can never reuse its environment — every restart then
strands the previous threads. A repo already running a hand-started
supervisor needs [reference/recovery.md](reference/recovery.md) first;
adoption isn't in-place.

## Day-to-day

Nothing to run on the machine. If you must stop or restart a
supervisor, only via `systemctl --user stop|restart claude-rc@<repo>`:
SIGTERM lets it hand its threads back for reconnection, `kill -9`
forfeits them. Restart is idempotent — the unit re-registers the same
environment and keeps worktree spawning. A graceful stop also tidies:
worktrees of actively-served sessions are removed if clean with no
extra commits, and kept (with a "kept worktree" message) if they hold
any uncommitted or unmerged work (reference/recovery.md).

Don't add `--continue` to the unit. It looks like the way to resume,
but it forces single-session mode and skips environment reuse
([reference/rc-lifecycle.md](reference/rc-lifecycle.md), "Why not
--continue").

The one thing systemd can't host is a session you also *sit in*
locally (there's no TTY to attach). For that, run `claude` in the repo
— `/rc` makes it remotely steerable too — inside tmux if it should
survive SSH disconnects. That's tmux's only remaining role here.

## When something breaks

Dead or duplicated threads, orphaned worktrees, reviving old sessions,
adopting a hand-started supervisor, the picker showing "*N* of 1
sessions":
[reference/recovery.md](reference/recovery.md). What resume does under
the covers — the pointer file, environment reuse, what each failure
message means: [reference/rc-lifecycle.md](reference/rc-lifecycle.md).
