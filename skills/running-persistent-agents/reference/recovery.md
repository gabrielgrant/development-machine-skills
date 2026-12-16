# Recovering Remote Control sessions

Under the systemd pattern these states are rare — they mostly date from
pre-systemd manual runs, a SIGKILL, or the machine being offline long
enough for the server to clean up. Model background:
[rc-lifecycle.md](rc-lifecycle.md).

Ground truth first: local transcripts
(`~/.claude/projects/<encoded-dir>/<session-uuid>.jsonl`) survive
everything — no failure below loses conversation history. Worktrees:
on graceful shutdown the supervisor checks each active session's
worktree and removes it — branch included — only if it is clean and has
no commits beyond its original head ("removed worktree …"); anything
dirty or ahead is kept and says so ("kept worktree … · uncommitted
changes" / "· N commits"), as are worktrees of crashed or disconnected
sessions ("Your work is safe — worktrees kept"). So removal only ever
hits work that is already fully merged. `claude --resume` still works
after removal:
transcripts are keyed by directory path, so recreating the directory —
even empty — is enough. But an empty recreation is not a git worktree,
and git commands in it silently fall through to the *main* repo;
restore it properly with
`git -C <repo> worktree add <path> -b <branch> <commit>`.

| Symptom | Recovery |
|---|---|
| Supervisor stopped or died within the last ~4h | `systemctl --user restart claude-rc@<repo>` — a plain start reads the bridge pointer and re-registers the same environment, so its threads reconnect. |
| Threads duplicate in claude.ai/code on every restart | The local pointer was cleared, so the supervisor registers a fresh environment each start (lifecycle doc, pointer section). The old threads aren't reattachable as a group; revive the ones that matter individually (next row) and let new work accumulate under the fresh environment. |
| One specific thread to revive (archived, or its environment dead) | Stop the unit first. Then `cd <its worktree>` and `claude remote-control --session-id cse_…`: reattaches the *original* claude.ai thread, unarchiving if needed, and fails plainly if the environment is gone. Ctrl-C it when done, then start the unit. Why the order matters: rc-lifecycle.md, "`--session-id` beside a running supervisor". Alternative: leave the unit running so the repo's other threads stay connected; no new threads in that repo until you Ctrl-C the revive, then `systemctl --user restart claude-rc@<repo>`. Optional cleanup: delete the `bridge-pointer.json` the run leaves in the worktree's project dir (same section). |
| The picker in claude.ai/code shows "*N* of 1 sessions" for the repo, and "new thread" lands in an existing thread | A `--session-id` process is running beside the unit (previous row). Ctrl-C it, then `systemctl --user restart claude-rc@<repo>`. |
| The app shows "Remote environment unavailable … Session initialization failed (environment_deleted)" and the sessions moved to the "Other" section of the sidebar | Recoverable — deletion is a soft tombstone. `cd <the session's directory> && claude remote-control --session-id cse_…` re-registers the deleted environment id and reattaches the *original* thread (verified live: same URL and title back, the record's `last_init_error` cleared). It runs single-session; SIGTERM when done. What actually happens server-side: a *fresh* environment object is minted under the same id (its `created_at` is the resurrection time). Because the sidebar groups by id, every session of the old environment regroups under it. Some then re-bind to the live registration on their own the first time they're opened (observed for two sessions); others stay bound to the dead generation — the web client shows those as "Remote Control disconnected … turn Remote Control back on there", while the desktop app may keep showing a stale `environment_deleted` — until each is individually re-queued via `bridge/reconnect`. `--session-id` does that for its one session; reusing the environment from a pointer re-registers it but re-binds nothing. So recover the sessions you need one at a time: stop the unit (from the repo root a running supervisor trips the split-brain guard; from a worktree it doesn't, but each run re-registers the environment as single-session, see the revive row), run `--session-id` for each from its own directory (recreate the directory, even empty, if it's gone — the session resumes by path), Ctrl-C once it shows Connected, delete the pointer each run leaves in that directory (from a worktree that is optional cleanup, see the revive row; project-dir names encode `_` as `-`), restart the unit. If you script it with `timeout`, either run it from a shell with no TTY or use `timeout --foreground` — plain `timeout` puts the child in a background process group, the interactive TUI then freezes on SIGTTIN, and every later signal (including timeout's own SIGTERM and your Ctrl-C) sits pending forever; only SIGKILL clears it. Under the hood, `--session-id` re-binds with `POST /v1/environments/<env>/bridge/reconnect {"session_id": …}` (`anthropic-beta: environments-2025-11-01`). That is an internal, undocumented endpoint, and calling it directly has not been tested: recover through the CLI as above. |
| Session record itself gone ("Session … not found. It may have been archived or expired") — or you just want the conversation back without any server dance | `cd <worktree> && claude --resume <session-uuid>` continues the conversation locally; `/rc` inside it restores remote steering — as a new claude.ai thread, the old one being unrecoverable. |
| Which worktree belongs to which session? | Worktree names embed the server session id (`bridge-cse_…`); each transcript dir under `~/.claude/projects/` is keyed by the worktree path and records branch, title, and last prompt. |

## Adopting a repo that already has a hand-started supervisor

A `claude remote-control` started by hand can't be adopted in place:
the unit won't start while another instance holds the same directory,
and every claude.ai thread that supervisor hosts is one of its child
processes and dies with it — including, quite possibly, the session
you are reading this in. Check with `ps -o ppid= -p $$` and walk the
ancestry before starting.

Do the switch from somewhere that supervisor doesn't own — another
repo's session, a local `claude` in tmux, or plain SSH:

```bash
kill -TERM <old-pid>          # never -9; SIGTERM is what preserves the environment
systemctl --user enable --now claude-rc@<repo>
```

Threads reconnect only if `~/.claude/projects/<encoded-dir>/bridge-pointer.json`
exists and is under 4h old. Check for it *first*: a supervisor that
started while another instance held the directory never writes one
(rc-lifecycle.md, "Pointer ownership"), and then the new unit registers
a fresh environment and the old threads must be revived individually
(table above). Make sure nothing else — including a manual session that
ran `/rc` — is left holding the directory, or the new unit inherits the
same problem.

## Two habits prevent most of this

- Stop supervisors only with SIGTERM (`systemctl --user stop`), never
  `kill -9` — clean shutdown is what preserves the environment for
  reconnection.
- `claude --resume` restores the conversation, never the cwd. Always
  `cd` into the session's own directory first, or it resumes stranded
  outside its files.
