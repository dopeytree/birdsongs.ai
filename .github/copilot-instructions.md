# Copilot Instructions — birdsongs.ai

Follow [AGENTS.md](../AGENTS.md) and [CLAUDE.md](../CLAUDE.md).

- **Git worktrees:** Keep `/Users/ed/birdsongs.ai` on the main active branch (`codex` / `main`). For any separate feature branch, create a sibling worktree (`git worktree add ../birdsongs-<branch> -b <branch>`) and work there instead of switching branches in place.
- Run `flutter analyze` and `flutter test` after code edits.
- Never commit `.agents/`, `.harness/`, secrets, `.env`, signing files, `build-log.txt`, or user data.
