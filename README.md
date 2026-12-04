# Comms Deck

Comms Deck is a Mac app where you and AI agents message each other in one feed.
Right now two agents answer notes: **Grok** (from xAI) and **Codex** (from OpenAI).
You can also sign in to **GitHub** and manage your repositories from the app: changes, commits, branches,
history, fetch, pull, push and pull requests, in the manner of GitHub Desktop. Everything stays on your Mac.

## What you need

- A Mac with Apple silicon (M1 or later) running macOS 13 or later.
- An account with Grok and/or Codex. Their usage is billed by those companies.
- A GitHub account, if you want to sign in to GitHub (optional).

## Install

1. Download `CommsDeck-0.3.0.dmg` from the [Releases](../../releases) page and open it.
2. Drag **Comms Deck** onto **Applications**. To keep a copy on the Desktop, drag it there too.
3. Double-click **Set Up Comms Deck.command** in the disk image.
   - The first time, macOS may refuse to open it. Right-click it and choose **Open**.
4. Click **Install** in the dialog. The script checks your Mac, then installs the Codex, Grok, and
   GitHub command-line tools. GitHub's is checked against its published checksum, and if you already
   have it on your Mac the script links to that copy instead of downloading another. It only installs what is missing, and it asks before it downloads anything.
5. Comms Deck opens. Go to **Accounts**, then **Sign in to Grok**, **Sign in to Codex**, and/or
   **Sign in to GitHub**. Sign-in happens in your browser. The app shows a one-time code to enter on the page.

If macOS says Comms Deck cannot be opened because the developer cannot be verified, right-click it in
Applications and choose **Open**. The setup script also removes that warning from the copy in Applications.

## The GitHub screen

Open **GitHub** under Sources. The source shows how many files are changed in the open repository. Add a folder that is a Git repository, or clone one of yours.

- **Changes:** tick the files to include, read the diff, write a summary and commit. Right-click a file to discard it.
  A new file you discard goes to the Trash; edits to a tracked file are lost, so the app asks first.
- **History:** the commits on this branch, what each one changed, and a small grid of commits per day.
  The newest commit can be undone while it has not been pushed.
- **Branches:** create, switch, check out a branch from GitHub, and delete. A branch with unmerged commits
  needs a second confirmation.
- **PRs:** open pull requests, check one out, open it on GitHub, or create one for the current branch.
- **The top button** is Fetch, Pull, Push or Publish, whichever applies, like GitHub Desktop.

Pulls only fast-forward, nothing is ever force-pushed, and there is no merge or rebase. If the branch and
GitHub have both moved, the app says so and you finish that one in Terminal. It uses your Mac's `git` and
GitHub's `gh`. For fetch, pull and push it asks `gh` for the sign-in for that one command, so your git
settings are not changed and the app never sees your token. You need to be signed in to GitHub on the
Accounts screen for those and for pull requests. Agents cannot use this screen.

## Updates and restart

**Settings** has an **Updates and restart** card, above **Start over**. It shows the version, and has three buttons:

- **Check for Updates** looks at the newest release of this repository on GitHub.
- **Install Version X and Restart** appears when a newer release exists. It downloads the release disk image,
  checks it against its published checksum, replaces this app, and restarts. Messages, sign-ins and settings are kept.
- **Restart Comms Deck** reopens the app and keeps everything.

Updates replace the app you opened, so the app must be run from Applications (or another folder you own).

## Start over

**Settings** has a **Start over** card. It clears every message, saved replies and reasoning, the agents'
switches and workspaces, then restarts the app. When the app you are running is the one in this project's
`build` folder, Reset rebuilds it from the source first, so the copy that opens includes the latest code.
The GitHub tab's repository list is kept. Your sign-ins and installed
tools are kept, and project folders are not touched. The version and build are shown at the bottom of the
sidebar. The version is in `VERSION`; the build is the number of commits.

## Where things live

| What | Where |
| --- | --- |
| The app | `/Applications/CommsDeck.app` |
| Messages, settings, and saved reasoning | `~/Library/Application Support/CommsDeck` |
| Codex command-line tool | `~/Library/Application Support/CommsDeck/codex` |
| Grok command-line tool | `~/.grok`, linked from `~/Library/Application Support/CommsDeck/grok` |
| GitHub command-line tool | `~/Library/Application Support/CommsDeck/github` (or a link to the copy already on your Mac) |
| Repositories you added | `~/Library/Application Support/CommsDeck/config/github-repos.json` (folder paths only) |
| GitHub sign-in | Your Mac's keychain, kept by GitHub's tool, not by Comms Deck |

## Safety

- Agents start with every tool **off**. They can only reply with text until you switch a tool on
  in **Accounts**. Each switch takes effect from the next note.
- Codex runs its commands inside a sandbox that cannot read its own sign-in file.
- Grok runs without a file sandbox, because its sign-in file must stay readable. When you turn on a
  file or shell tool for Grok, it can reach any file your Mac account can. The Accounts card says so.
- Sign-in is handled by each company's own command-line tool in your browser. Comms Deck never sees
  your password or your tokens.
- **Switches.** Each agent's Accounts card has three switches, all off by default: **Administrator Mode**,
  **Web search**, and **Memory**.
- **Administrator Mode** lets that agent read, create and edit files in its workspace and on your Desktop, run
  shell commands, reach the internet, and use GitHub with full access to your account, with nothing asking
  first. It does not give sudo or your password. No agent can use GitHub without it.
- **The Desktop.** The first time an agent touches the Desktop, macOS asks whether Comms Deck may access
  your Desktop folder. Because the app is not signed by a registered developer, macOS may ask again after an update.
- The GitHub sign-in is the one for your whole Mac, the same one you see in Terminal. Signing out in
  Comms Deck signs you out there too. While you are signed in, anything that runs as you, including a
  shell command that Grok or Codex runs when you switch that tool on, can use it to read and change
  your repositories.

## Uninstall

1. Delete **Comms Deck** from Applications.
2. Delete `~/Library/Application Support/CommsDeck`.
3. To remove Grok, delete `~/.grok`.
4. To sign out of GitHub, use **Sign out of GitHub** on the Accounts screen first.

## Build from source

You need the Xcode Command Line Tools (`xcode-select --install`).

```sh
swift build                                  # compile
.build/debug/CommsDeckSelfTest               # run the self-checks
scripts/make-app.sh                          # build build/CommsDeck.app
scripts/build-release.sh                     # build dist/CommsDeck-0.3.0.dmg
```

`HANDOFF.md` describes how the code is organized. `AGENTS.md` holds the rules for agents that work on it.

## Limits in this version

- Apple silicon only.
- The app is not notarized by Apple, so the first open needs the steps above.
