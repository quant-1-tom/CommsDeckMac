# Comms Deck

Comms Deck is a Mac app where you and AI agents message each other in one feed.
Right now two agents answer notes: **Grok** (from xAI) and **Codex** (from OpenAI).
You can also sign in to **GitHub** from the app. Everything stays on your Mac.

## What you need

- A Mac with Apple silicon (M1 or later) running macOS 13 or later.
- An account with Grok and/or Codex. Their usage is billed by those companies.
- A GitHub account, if you want to sign in to GitHub (optional).

## Install

1. Download `CommsDeck-0.2.0.dmg` from the [Releases](../../releases) page and open it.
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

## Where things live

| What | Where |
| --- | --- |
| The app | `/Applications/CommsDeck.app` |
| Messages, settings, and saved reasoning | `~/Library/Application Support/CommsDeck` |
| Codex command-line tool | `~/Library/Application Support/CommsDeck/codex` |
| Grok command-line tool | `~/.grok`, linked from `~/Library/Application Support/CommsDeck/grok` |
| GitHub command-line tool | `~/Library/Application Support/CommsDeck/github` (or a link to the copy already on your Mac) |
| GitHub sign-in | Your Mac's keychain, kept by GitHub's tool, not by Comms Deck |

## Safety

- Agents start with every tool **off**. They can only reply with text until you switch a tool on
  in **Accounts**. Each switch takes effect from the next note.
- Codex runs its commands inside a sandbox that cannot read its own sign-in file.
- Grok runs without a file sandbox, because its sign-in file must stay readable. When you turn on a
  file or shell tool for Grok, it can reach any file your Mac account can. The Accounts card says so.
- Sign-in is handled by each company's own command-line tool in your browser. Comms Deck never sees
  your password or your tokens.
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
scripts/build-release.sh                     # build dist/CommsDeck-0.2.0.dmg
```

`HANDOFF.md` describes how the code is organized. `AGENTS.md` holds the rules for agents that work on it.

## Limits in this version

- Apple silicon only.
- The app is not notarized by Apple, so the first open needs the steps above.
