# Agent setup checklist

Everything a machine needs before coding agents work properly on it,
in order. Each step links to where it is explained. Steps marked
*manual* need a person at a terminal; a rebuild silently lacks them
until someone does them again.

## Both agents

1. **CLIs installed and signed in.** Install per
   [installing-dev-tools](../../installing-dev-tools/SKILL.md). Sign-in
   is *manual* (OAuth or device code); on a rebuild, expect each CLI to
   ask again.
2. **Node in login shells.** The Skills CLI runs through `npx`.
3. **Global skill pack.** Recorded in `agent-skills.txt` (third-party
   sources pinned to a commit), then replayed and kept fresh with
   `skills update --global`. Skills a source adds later are reviewed,
   then installed by name
   ([installing-dev-tools](../../installing-dev-tools/SKILL.md#agent-skills-and-global-agent-config)).
   Skills that only matter in some repos are installed in those repos
   instead.
4. **Global agent config in chezmoi:** `~/.claude/settings.json`,
   `~/.claude/CLAUDE.md`, `~/.codex/hooks.json`.
5. **repo-env installed**
   ([using-project-envs](../../using-project-envs/SKILL.md#install-repo-env)),
   since both agents depend on it for repo environments. Why the two
   agents need different handling:
   [agent-harnesses.md](../../using-project-envs/reference/agent-harnesses.md).

## Claude Code

6. **Recommended settings,** in `~/.claude/settings.json` (chezmoi):
   - `"cleanupPeriodDays": 99999`. Claude Code deletes session
     transcripts older than 30 days by default. Those transcripts are
     what recovery and resuming old threads rely on
     ([running-persistent-agents](../../running-persistent-agents/SKILL.md#when-something-breaks)),
     and what backups are for.
   - A machine-wide git ignore of `.claude/worktrees/` in
     `~/.config/git/ignore` (chezmoi). Supervisors spawn a worktree per
     session inside each repo, which otherwise shows up as untracked.
     Don't ignore all of `.claude/`: repos commit `.claude/skills` and
     `.claude/settings.json`.
7. **Supervisor unit template:** `claude-rc@.service` in chezmoi, with
   the enable script and its `claude-rc-repos.txt` list in the host
   layer
   ([running-persistent-agents](../../running-persistent-agents/SKILL.md#install)).
8. **Per repo:** `new-project --serve <repo>`. *Manual* when the repo
   isn't trusted yet: it opens `claude` for the workspace-trust dialog.
   The host script won't enable an untrusted repo.

## Codex

9. **Sandbox prerequisite:** the `bubblewrap` apt package. Without it,
   Codex's sandbox fails on Ubuntu
   ([codex.md](../../running-persistent-agents/reference/codex.md)).
   The setup template's apt manifest includes it.
10. **Pairing:** `codex remote-control pair`, *manual*, entered in the
   desktop app
   ([codex.md](../../running-persistent-agents/reference/codex.md#pair-the-server)).
11. **Keepalive:** `codex-rc.service` in chezmoi, enabled by
   `enable-codex-rc.sh`
   ([codex.md](../../running-persistent-agents/reference/codex.md#keep-it-running)).
   Nothing per repo; one daemon serves every project.
12. **Repo-environment hook:** script and `hooks.json`
    ([using-project-envs](../../using-project-envs/SKILL.md#codex-threads)).
    *Manual:* approve its entries in Codex's `/hooks` screen. Until
    then Codex skips the hook without any warning.

## Check

- `systemctl --user list-units 'claude-rc@*' codex-rc --all`: all
  running, none failed.
- `ls ~/.agents/skills`: the pack is present and up to date.
- In a repo with a devbox environment, a Codex thread can run one of
  its declared tools, and a Claude session's PATH starts with the
  repo's `.devbox/nix/profile/default/bin`.
