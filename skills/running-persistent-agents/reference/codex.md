# Connect to Codex on a remote server

Use ordinary SSH from a terminal for [bootstrap and host administration](../../setting-up-dev-machine/SKILL.md).
After setup, use Remote Control for Codex chats from desktop or mobile.
Keep the app's SSH connection as a fallback when pairing is unavailable.

Install Codex and sign in as the account that will run it on the server.
With device code login enabled, run `codex login --device-auth` on the
server and complete sign-in in your browser. [Headless sign-in](https://learn.chatgpt.com/docs/auth#login-on-headless-devices)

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
host and verify that you can reconnect after closing the SSH session.
Check again after a reboot if you need unattended access. [Codex CLI pairing implementation](https://github.com/openai/codex/blob/main/codex-rs/cli/src/remote_control_cmd.rs)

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
