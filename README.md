# Comms Deck

> **⚠️ Experimental test repository.** This is a personal experiment, not a finished product. It is unsupported, may break at any time, and is not meant for production use.

Comms Deck is a Mac app that puts you and several AI coding agents in one message feed. You write a note.
One agent, the **pilot**, answers it and can hand parts of the work to other agents, called **orbitals**.
Everything runs on your Mac through each company's own command-line tool, using your own accounts.

![The Warp Core: Claude is the pilot and one orbital, GrokFix, is working](docs/images/warp-core.png)

**[Download the latest release](https://github.com/quant-1-tom/CommsDeckMac/releases/latest)**

Per-provider capabilities and release provenance: [docs/CAPABILITY_MATRIX.md](docs/CAPABILITY_MATRIX.md) · [docs/RELEASE_PROVENANCE.md](docs/RELEASE_PROVENANCE.md).

## Why this exists

Each AI coding tool has its own terminal, its own window, and its own quota. If you use more than one, you end
up copying text between them and keeping track of who is doing what. Comms Deck gives them one place to work.
Every request and reply is a note in one feed. One agent leads, the others take tasks, and you can see who is
working, what each one has been allowed to do, and how much of each account's quota is left. It is built for a
single person who wants to run a small crew of agents on their own Mac, with every tool switched off until
they turn it on.

## What it does

- **One feed for every agent.** **Claude** (Claude Code), **Codex** (OpenAI), **Grok** (xAI), **Vibe**
  (Mistral) and **Devin** (Cognition) answer notes. **Gravity** can be signed in on the Accounts screen,
  but it doesn't answer notes yet.
- **Pilot and orbitals.** Your notes go to the agent you pick as pilot. The pilot can start orbitals
  (background agents of the answering kinds) with their own tasks. An orbital can start its own
  suborbitals, one level deep, within a shared budget of six orbitals, three suborbitals each and nine
  in total.
  Each one ends its report with PASSED, FAILED, TIMEOUT or CANCELLED. You can open any orbital to read its
  transcript, **Stop** it, or **Close** it. You can switch pilots at any time, and the new pilot takes over the
  open orbitals.
- **Warp Core.** A live picture of the crew: the pilot in the centre, orbitals around it, and a card for
  each one that is working.
- **Tasks.** The pilot keeps a board of its larger jobs (to do, doing, completed), and the board carries over
  when you switch pilots. **Flight Log** shows where the message log is stored on your Mac.
- **Account usage.** How much of each account's plan is left. The app works this out from the tools' own
  output and never spends a model turn on it.
- **GitHub screen.** Changes, commits, history, branches, fetch, pull, push and pull requests, in the
  manner of GitHub Desktop.
- **Attachments.** Drop files into the composer to hand them to an agent.
- **Updates from inside the app.** The app checks GitHub for a newer release, checks it against its
  checksum, and installs it.

<img src="docs/images/orbital-cards.png" width="360" alt="Orbital cards: three Claude orbitals and one Codex orbital working, each with its elapsed time and task">

_Screenshots are from version 0.13.5. Newer versions label these cards as orbitals._

## How a note moves through the app

```mermaid
flowchart LR
    You([You]) -->|note| Pilot["Pilot<br/>(Claude, Codex or Grok)"]
    Pilot -->|reply| Feed[(Comms feed)]
    Feed --> You
    Pilot -->|"[[subagent: …]] task"| O1["Orbital"]
    Pilot -->|task| O2["Orbital"]
    O1 -->|task| S1["Suborbital"]
    S1 -->|"result + PASSED / FAILED"| O1
    O1 -->|result| Pilot
    O2 -->|result| Pilot
    Pilot -.->|"[[task: …]]"| Tasks[[Tasks board]]
    You -.->|Stop / Close| O1
```

The pilot's turn ends as soon as it hands out work. When a result comes back, the app wakes the pilot, which
checks the result and replies to you. The feed's **Pilot** filter shows your conversation with the pilot,
and the Warp Core shows a card for each agent that is working. **All** shows every note.

## What you need

- A Mac with Apple silicon (M1 or later) running macOS 13 or later.
- An account with at least one of Claude, Codex or Grok. Those companies bill you for what you use.
- A GitHub account, if you want the GitHub screen (optional).

## Install

1. Download `CommsDeck-<version>.dmg` from the
   [latest release](https://github.com/quant-1-tom/CommsDeckMac/releases/latest) and open it.
   To check the download, also download `CommsDeck-<version>.dmg.sha256` from the same page, then in
   Terminal run `cd ~/Downloads` and `shasum -a 256 -c CommsDeck-<version>.dmg.sha256`. It should print `OK`.
2. Drag **Comms Deck** onto **Applications**.
3. Double-click **Set Up Comms Deck.command** in the disk image. If macOS won't open it, right-click it and
   choose **Open**.
4. If prompted, click **Install**. The script checks your Mac and installs whichever of the Codex, Grok and GitHub
   command-line tools are missing. It asks before downloading anything. GitHub's tool is checked against its
   published checksum, and if you already have a copy, the script links to it instead.
5. The script removes the download warning from the copy in Applications, then opens Comms Deck.
   If macOS still says Comms Deck can't be opened because the developer can't be verified, right-click it in
   Applications and choose **Open**. The app is not notarized by Apple.

## First run

1. Open **Accounts** in the sidebar. Each agent has a card. Click **Sign in to …** on the ones you use. Sign-in happens in your
   browser through the agent's own tool. When the tool shows a one-time code, the app shows it too.
   Accounts cards offer **Install in Terminal** for supported missing CLIs.
   For Claude, the card has an **Install Claude Code** button if the tool is missing.
2. Leave the switches off for now. Each agent starts with no tools, so it can only reply with text.
   Turn on **Administrator Mode**, **Web search**, **Memory** or **Sub-agents** for an agent only when
   you need them.
3. Choose a pilot: click the centre of the Warp Core ("Choose a pilot") and pick an agent. The sidebar shows who is pilot.
4. Open **Warp Core** in the sidebar, write a note in the box at the bottom, and press **Send**. The pilot answers in the feed.
5. Optional: open **GitHub**, sign in on the Accounts screen, and add a repository folder or clone one.

## Things you can use it for

- **Have a second agent check the work.** Ask the pilot to make a change, then have a Codex orbital review the
  diff and a Grok orbital run the build. The pilot reports back once both are done.
- **Work in parallel.** Split a job, for example design notes, a code review and a docs pass, across
  orbitals that run at the same time, and watch them on the Warp Core.
- **Spread work across quotas.** When one account's quota is nearly gone, the usage panel shows it. Swap the
  pilot to another agent without losing the open orbitals.
- **Manage a repository.** Commit, branch, push and open pull requests from the GitHub screen. Agents are
  told which repositories are in the GitHub tab and which one is open, so a note can just say "this repo".
- **Hand over files.** Attach logs, screenshots or specs to a note instead of pasting them in.

## The GitHub screen

Open **GitHub** under Sources. Add a folder that is a Git repository, or clone one of yours.

- **Changes:** tick the files to include, read the diff, write a summary and commit. Right-click a file to discard it.
  A new file you discard goes to the Trash. Discarding edits to a tracked file loses them, so the app asks first.
- **History:** the commits on this branch, what each one changed, and a small grid of commits per day.
  The newest commit can be undone while it has not been pushed.
- **Branches:** create, switch, check out a branch from GitHub, and delete. A branch with unmerged commits
  needs a second confirmation.
- **PRs:** open pull requests, check one out, open it on GitHub, or create one for the current branch.
- **The top button** is Fetch, Pull, Push or Publish, whichever applies.
- **Version on push:** choose whether the next push is a fix (0.13.7 → 0.13.8) or a feature (0.13.8 → 0.14.0).
  Pushing commits `VERSION`, then builds and publishes the release with the disk image and its checksum.

Pulls only fast-forward, nothing is ever force-pushed, and there is no merge or rebase. If the branch and
GitHub have both moved, the app tells you, and you finish that one in Terminal. The screen uses your Mac's `git`
and GitHub's `gh`. For fetch, pull and push it gets the sign-in from `gh` for that one command, so your git
settings are not changed and the app never sees your token.

## Updates and restart

**Settings** has an **Updates and restart** card:

- **Check for Updates** looks for the newest release of this repository on GitHub.
- **Install Version X and Restart** appears when there's a newer release. It downloads the disk image,
  checks it against its published checksum, replaces this app, and restarts. Messages, sign-ins and settings are kept.
- **Restart Comms Deck** reopens the app and keeps everything.

Updates replace the app you opened, so run it from Applications (or another folder you own). The checksum only
catches a damaged download. It doesn't prove who published the release.

## Start over

**Settings** has a **Start over** card. It clears every message, saved reply and reasoning, and the agents'
switches, workspaces and orbitals, then restarts the app. The GitHub tab's repository list, your sign-ins,
installed tools and project folders are kept.

## Where things live

| What | Where |
| --- | --- |
| The app | `/Applications/CommsDeck.app` |
| Messages, settings, orbitals and saved reasoning | `~/Library/Application Support/CommsDeck` |
| Codex command-line tool | `~/Library/Application Support/CommsDeck/codex` |
| Vibe, Devin and Gravity command-line tool homes | `~/Library/Application Support/CommsDeck/vibe`, `.../devin`, `.../gravity` |
| Grok command-line tool | `~/.grok`, linked from `~/Library/Application Support/CommsDeck/grok` |
| Claude Code settings for Comms Deck | `~/Library/Application Support/CommsDeck/config/claude` |
| GitHub command-line tool | `~/Library/Application Support/CommsDeck/github` (or a link to the copy already on your Mac) |
| Repositories you added | `~/Library/Application Support/CommsDeck/config/github-repos.json` (folder paths only) |
| GitHub sign-in | Your Mac's keychain, kept by GitHub's tool, not by Comms Deck |

## Safety

- Agents start with every switch **off** and can only reply with text. Each switch takes effect from the next note.
- **Administrator Mode** lets that agent read, create and edit files in its workspace and on your Desktop, run
  shell commands, reach the internet, and use GitHub with full access to your account, without asking first.
  It doesn't give sudo or your password.
- Codex runs its commands in a sandbox that can't read its own sign-in file.
- Claude Code and Grok have no file sandbox. With Administrator Mode on, they can reach any file your Mac
  account can, including the files where agents keep their sign-ins. The Accounts cards say so.
- Vibe and Devin run headless with tool permissions written for each turn from the switches: a tool no
  switch covers is denied. Vibe also refuses paths outside its workspace (plus your Desktop when its
  Desktop switch is on), and Devin has no Memory switch.
- Orbitals get only the tools that both they and the agent that started them have switched on.
- Sign-in is handled by each company's own tool in your browser. Comms Deck never sees your passwords or tokens.
- The GitHub sign-in is the one for your whole Mac. Signing out in Comms Deck signs you out in Terminal too.
- The first time an agent touches the Desktop, macOS asks whether Comms Deck may use your Desktop folder.
  Because the app is not signed by a registered developer, macOS may ask again after an update.

## Uninstall

1. If you want to sign out of GitHub, use **Sign out of GitHub** on the Accounts screen first.
2. Delete **Comms Deck** from Applications.
3. Delete `~/Library/Application Support/CommsDeck`.
4. To remove Grok, delete `~/.grok`.

## Build from source

You need the Xcode Command Line Tools (`xcode-select --install`).

```sh
swift build                                  # compile
.build/debug/CommsDeckSelfTest               # run the self-checks
scripts/make-app.sh                          # build build/CommsDeck.app
scripts/build-release.sh                     # build dist/CommsDeck-<version>.dmg and its .sha256
```

If you're building inside another sandbox, add `--disable-sandbox` to `swift build`, or put
`SWIFTPM_FLAGS="--disable-sandbox"` in front of the scripts.
`HANDOFF.md` explains how the code is organized, and `AGENTS.md` holds the rules for agents that work on it.

## Limits in this version

- Apple silicon only. Intel Macs are not built or tested.
- Not notarized by Apple, so the first open needs the steps above.
- Gravity can sign in but doesn't answer notes yet.
- Agents' workspaces are not walled off from each other. An agent with file access can read another agent's workspace.
