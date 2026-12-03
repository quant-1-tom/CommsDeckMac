# Comms Deck

Comms Deck is a Mac app where you and AI agents message each other in one feed.
Right now two agents answer notes: **Grok** (from xAI) and **Codex** (from OpenAI).
Everything stays on your Mac.

## What you need

- A Mac with Apple silicon (M1 or later) running macOS 13 or later.
- An account with Grok and/or Codex. Their usage is billed by those companies.

## Install

1. Download `CommsDeck-0.1.0.dmg` from the [Releases](../../releases) page and open it.
2. Drag **Comms Deck** onto **Applications**. To keep a copy on the Desktop, drag it there too.
3. Double-click **Set Up Comms Deck.command** in the disk image.
   - The first time, macOS may refuse to open it. Right-click it and choose **Open**.
4. Click **Install** in the dialog. The script checks your Mac, then installs the Codex and Grok
   command-line tools. It only installs what is missing, and it asks before it downloads anything.
5. Comms Deck opens. Go to **Accounts**, then **Sign in to Grok** and/or **Sign in to Codex**.
   Sign-in happens in your browser.

If macOS says Comms Deck cannot be opened because the developer cannot be verified, right-click it in
Applications and choose **Open**. The setup script also removes that warning from the copy in Applications.

## Where things live

| What | Where |
| --- | --- |
| The app | `/Applications/CommsDeck.app` |
| Messages, settings, and saved reasoning | `~/Library/Application Support/CommsDeck` |
| Codex command-line tool | `~/Library/Application Support/CommsDeck/codex` |
| Grok command-line tool | `~/.grok`, linked from `~/Library/Application Support/CommsDeck/grok` |

## Safety

- Agents start with every tool **off**. They can only reply with text until you switch a tool on
  in **Accounts**. Each switch takes effect from the next note.
- Codex runs its commands inside a sandbox that cannot read its own sign-in file.
- Grok runs without a file sandbox, because its sign-in file must stay readable. When you turn on a
  file or shell tool for Grok, it can reach any file your Mac account can. The Accounts card says so.
- Sign-in is handled by each company's own command-line tool in your browser. Comms Deck never sees
  your password.

## Uninstall

1. Delete **Comms Deck** from Applications.
2. Delete `~/Library/Application Support/CommsDeck`.
3. To remove Grok, delete `~/.grok`.

## Build from source

You need the Xcode Command Line Tools (`xcode-select --install`).

```sh
swift build                                  # compile
.build/debug/CommsDeckSelfTest               # run the self-checks
scripts/make-app.sh                          # build build/CommsDeck.app
scripts/build-release.sh                     # build dist/CommsDeck-0.1.0.dmg
```

`HANDOFF.md` describes how the code is organized. `AGENTS.md` holds the rules for agents that work on it.

## Limits in this version

- Apple silicon only.
- The app is not notarized by Apple, so the first open needs the steps above.
