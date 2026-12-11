# Birdsong app: notes for Claude

Flutter app (macOS first, iPhone later) that listens for birds and shows
them as a vintage natural-history plate. Owner and designer: Ed.

**Start here:** `docs/flutter-refactor.md` (short: where things stand and
what's next). Then open only the doc the task needs; `docs/README.md` says
which. Don't read them all.

Rules in brief:
- **Use `git worktree` for parallel feature branches:** keep `/Users/ed/birdsongs.ai`
  on the main active branch (`codex` / `main`) and never run `git checkout -b`
  in place when another chat or test may be using the folder. Instead run
  `git worktree add ../birdsongs-<branch> -b <branch>` (or `<branch>` if it
  exists), work inside that sibling folder, and tell Ed the path. Clean up
  merged worktrees with `git worktree remove ../birdsongs-<branch>`.
- Commit on the current branch; push every branch. `git add` by name.
- Never auto-merge PRs — leave every PR open for Ed and CodeRabbit, and keep each PR ≤ 90 reviewable files (splitting larger branches into stacked PRs).
- Ask Ed before large or visual decisions, and before starting the next
  piece of the refactor. Show an idea or a small test first. The look is
  vintage: paper, sepia ink, serif, engraved plates. Never modern or
  cartoon. Check `docs/decisions.md` before proposing a look.
- A faithful port: never remove a function or a design choice.
- Ed builds with `Build on Mac.command` (writes `build-log.txt`). A failed
  build still opens the previous app, so read the log first.
- Run `flutter analyze` and `flutter test` before saying it's done; the
  analyzer alone has missed compile errors here.
- No iPhone builds unless Ed asks.
- Never commit secrets, `.env`, signing files or the app's user data. The
  repo is public.
- Replies: short, plain British English.

## Visual & UI Rules

- **Monochrome ink palette:** Use black `ink` for standard controls, text, active states, chips, icons, export dialogs, period switchers, and delete/ignore actions. Never use orange/red (`madder`) on standard UI controls.
- **`heartRed` strictly reserved:** Only use `heartRed` (`0xFFC82820`) for heart icons (Field Notes / Heard by me) and live recording indicators.
- **Close buttons:** Always use a top-right `✕` (`Symbols.close`) icon button instead of `"Close"` or `"Done"` text buttons.
- **Icon-first minimalism ("less is more"):** Use crisp monochrome icons (with tooltips) instead of text labels wherever the icon is clear (e.g. share, download, custom date range, star/favourites, delete, ignore).

## Cost (Ed's standing instruction: `docs/cost.md`)

Development has cost too much. So:
- **Delegate reading and routine work to the agents in `.claude/agents/`**,
  which run on cheaper models. Ed asks for this: use them without being
  asked again. `scout` (find code), `build-log` (read the build log),
  `checker` (analyze and test), `data-prober` (measure a data source),
  `doc-keeper` (update docs) are Haiku; `implementer`, `test-writer`,
  `reviewer` are Sonnet.
- The main session keeps: talking to Ed, design, the brief, the verdict.
  Do a small edit directly; an agent starts cold and costs its own tokens.
- Never read a large file whole (`walk_map.dart`, `native_plate.dart`):
  find the lines, then read the range. Filter command output.
- Don't load a skill unless the task needs it. This app makes no Claude API
  calls: never load `claude-api` here.
- When a piece of work is done, say so and suggest a new session for the
  next one: long sessions re-send their whole history every turn.

## EGM (Elephant-Goldfish Model)

EGM artifact directory: .dev/docs

- Approved design specs and pre-EGM doc index: `docs/designs/SITEMAP.md`
- Elephant project context skill: `_agents/skills/birdsongs_elephant/SKILL.md`
- Scratch briefs, drafts, and review reports go in `.dev/docs/` (gitignored); commit approved specs under `docs/designs/`.
