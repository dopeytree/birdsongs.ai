# Agent Instructions — birdsongs.ai

Read [CLAUDE.md](CLAUDE.md) and [docs/flutter-refactor.md](docs/flutter-refactor.md) first for project context, visual rules, and build/test commands.

## Git Worktrees for Parallel Branches

Multiple AI chats (Antigravity, Claude Code, OpenCode, VS Code) may work on this repository at the same time. Switching branches inside `/Users/ed/birdsongs.ai` collides with other chats and mixes uncommitted edits.

- **Keep `/Users/ed/birdsongs.ai` on the main active branch** (`codex` or `main`). Do not run `git checkout -b <feature>` or `git switch <feature>` in place.
- **Always use a sibling `git worktree` for feature branches:**
  ```bash
  git worktree add ../birdsongs-<branch> -b <branch>
  # or for an existing branch:
  git worktree add ../birdsongs-<branch> <branch>
  ```
- Work inside `/Users/ed/birdsongs-<branch>` and report that path to Ed so he can build/test or open a dedicated chat there.
- Check `git status -sb` before editing; if unrelated uncommitted changes exist, stop and ask Ed.
- Clean up merged worktrees with `git worktree remove ../birdsongs-<branch>`.
- Never commit `.agents/`, `.harness/`, secrets, `.env`, signing files, `build-log.txt`, or user data.
