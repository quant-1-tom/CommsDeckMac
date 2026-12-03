# Rules for agents working on Comms Deck

Read `HANDOFF.md` first. It describes the layout, the commands, and the open items.

## Never

- Read, print, copy, or store the Grok or Codex sign-in tokens, or any file that holds them
  (`grok/auth.json`, `codex/auth.json`, and similar). Do not paste them into notes, logs, or code.
- Write a sign-in link or one-time code to a log, a note, a file in the repository, or a commit.
- Use the owner's GitHub sign-in to push, force-push, delete a branch, repository or release, change
  repository visibility, or edit settings, unless the owner asked for that action. Never run
  `gh auth token`, `gh auth status --show-token`, or anything else that prints the token.
- Turn on tools for an agent that the owner did not ask for. Tools start off by default.
- Install or run a third-party script or program without the owner's explicit confirmation.
  This includes the installers at `chatgpt.com/codex` and `x.ai/cli`.
- Delete files with wildcards. Name the files.
- Change another worktree, or any folder outside this repository, unless the owner asks.
- Commit build output (`build/`, `dist/`, `.build/`) or local settings (`config/`, the app's data folder).

## Always

- Run the self-checks before reporting a change as done: `swift build --disable-sandbox`, then
  `.build/debug/CommsDeckSelfTest`. Every check must pass.
- Keep the self-checks in step with the code. A changed rule gets a changed check.
- Say which parts you could not verify (for example, the GUI, or a clean Mac install).
- Keep agent-facing wording neutral: a tool or setting should not name one agent unless it only applies to that agent.
- Ask the owner before changing the sandbox, the tool switches' defaults, or what an agent can see.

## Conventions

- Swift 5 language mode, SwiftPM tools 5.9, macOS 13 minimum. Core code has no UI imports.
- New behaviour that can be tested offline gets a check in `Sources/CommsDeckSelfTest`. Tests use a
  fake CLI shell script in a temporary folder, never the real CLIs or the owner's data.
