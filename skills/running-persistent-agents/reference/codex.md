# Connect to Codex on a remote server

Use ordinary SSH from a terminal for [bootstrap and host administration](../../setting-up-dev-machine/SKILL.md).
After setup, use Remote Control for Codex chats from desktop or mobile.
Keep the app's SSH connection as a fallback when pairing is unavailable.

Install Codex and sign in as the account that will run it on the server.
With device code login enabled, run `codex login --device-auth` on the
server and complete sign-in in your browser. [Headless sign-in](https://learn.chatgpt.com/docs/auth#login-on-headless-devices)

Install the `bubblewrap` package; it's in the setup template's apt
manifest. Codex sandboxes commands with bubblewrap, and recent Ubuntu
only lets `/usr/bin/bwrap` create the user namespaces that requires
(`kernel.apparmor_restrict_unprivileged_userns = 1`, with an AppArmor
exception named `bwrap-userns-restrict`). Without the package, Codex
falls back to its bundled copy, which is refused. Every sandboxed
command then fails with `bwrap: loopback: Failed RTM_NEWADDR: Operation
not permitted`, and threads escalate everything or stop. Codex warns at
startup that it "could not find bubblewrap on PATH". After installing,
restart the daemon (`codex app-server daemon restart`) so it picks up
the system copy.

## Pair the server

Remote Control uses OpenAI's relay for the app connection. The target
runs Codex and connects outbound to ChatGPT, so the controlling device
can reach it without a direct network route or inbound SSH. The target
must be running and online. [OpenAI remote connections guide](https://learn.chatgpt.com/docs/remote-connections) · [Codex relay transport](https://github.com/openai/codex/blob/main/codex-rs/app-server-transport/src/transport/remote_control/protocol.rs)

OpenAI's guide describes the desktop-host flow. On headless Linux, a
recent Codex CLI may also expose experimental pairing. As the signed-in
remote user, check `codex remote-control --help` for `pair`, then run:

```bash
codex remote-control start
codex remote-control pair
```

Enter the short-lived pairing code under **Settings → Coding →
Connections → Control other devices** in a compatible desktop app signed
in to the same ChatGPT account and workspace. Open a project on the
host and verify that you can reconnect after closing the SSH session. [Codex CLI pairing implementation](https://github.com/openai/codex/blob/main/codex-rs/cli/src/remote_control_cmd.rs)

## Keep it running

`start` launches Codex's managed daemon: one app server for the whole
machine (any project, chosen from the app) plus an updater loop that
restarts it for updates. The desktop app's SSH connection proxies to
the same daemon. Nothing brings it back after a reboot, and the updater
restarts the server only while it is running, so a crash also leaves
the machine unreachable until someone runs `start` again. [Daemon
lifecycle](https://github.com/openai/codex/tree/main/codex-rs/app-server-daemon/src)

`templates/codex-rc.service` closes both gaps. It runs `codex
remote-control start` every minute, which takes about 70 ms and does
nothing while the daemon is up. The daemon lives in the unit's cgroup,
so `systemctl --user stop codex-rc` shuts it down gracefully. Don't
use `--no-daemon` instead: it drops the updater and the control socket
that SSH clients use. Install it like the claude-rc unit, as dotfile
state, with enabling in the host layer:

```bash
SKILL=~/.agents/skills/running-persistent-agents
cp "$SKILL"/templates/codex-rc.service ~/.config/systemd/user/
chezmoi add ~/.config/systemd/user/codex-rc.service
cp "$SKILL"/templates/enable-codex-rc.sh "$SERVER_CONFIG_DIR/host/scripts.d/"
bash "$SERVER_CONFIG_DIR/host/scripts.d/enable-codex-rc.sh"
```

There is no per-repo step and no trust gate to script around. Codex
keeps project trust under `[projects."<path>"]` in
`~/.codex/config.toml`, and the app asks when it opens a project.

## Project environments

Codex threads do not get a repo's devbox/direnv environment. Each
thread's shell comes from a snapshot of an interactive login shell in
the thread's directory, so `.bashrc` (nvm, Devbox Global) applies, but
direnv only loads from the prompt hook, which a snapshot never reaches.
The global `PreToolUse` hook in
[using-project-envs](../../using-project-envs/SKILL.md#codex-threads)
wraps each shell command in `repo-env exec` where the repo has an
allowed `.envrc`. For why Claude Code needs no such hook, see
[agent-harnesses.md](../../using-project-envs/reference/agent-harnesses.md).

## Connect through the desktop app over SSH

Use this if Remote Control is unavailable on the server or in your app.

On the computer running the app, add a named host to `~/.ssh/config`.
Use the server's Tailscale hostname or IP if it lives on a tailnet.

```sshconfig
Host devbox
    HostName devbox.example-tailnet.ts.net
    User ubuntu
    IdentityFile ~/.ssh/id_ed25519
```

Confirm `ssh devbox` works and `codex` resolves in the remote user's
login shell.
In **Settings → Coding → Connections → SSH**, add or enable the alias and
open a project folder on the server. The desktop app starts the Codex app
server through SSH, so the app's computer needs a live network path
while connected. [OpenAI SSH connection guide](https://learn.chatgpt.com/docs/remote-connections#connect-to-an-ssh-host)

## Session storage and resuming chats

With either connection, the Codex app server on the remote host saves
persistent chats under the remote user's `CODEX_HOME` (normally
`~/.codex`). Session files are under `sessions/` and
`archived_sessions/`, and the server keeps a local SQLite index.
[Codex session storage](https://github.com/openai/codex/blob/main/codex-rs/rollout/src/lib.rs) · [SQLite configuration](https://github.com/openai/codex/blob/main/codex-rs/config/src/config_toml.rs)

Both connections can read the same saved history when they reach the
same remote user and Codex home. Sidebar visibility also depends on
which host and project the app has open and any account filters. Two
separate app-server processes can contend for ownership of the same
chat. Use the same connection method for a given chat unless you have
verified that both routes can resume it. [App-server history discovery](https://github.com/openai/codex/blob/main/codex-rs/app-server/README.md#local-history-by-account) · [Reported concurrent connection issue](https://github.com/openai/codex/issues/52675)

For sessions you want to run from a terminal, start `codex` in tmux on
the server and reattach over SSH.
