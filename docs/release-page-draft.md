# Release page copy (draft)

Paste-ready copy for a release page on GitHub. Releases made from the app's GitHub tab get their notes
from `gh release create --generate-notes` (see `GitRepository.swift`). This draft is for editing a release by
hand afterwards. Replace `<version>` before pasting.

---

## Comms Deck <version>

Comms Deck is a Mac app where you and your AI coding agents work in one feed. A pilot agent answers your
notes and hands tasks to orbital agents. Everything runs on your Mac through each company's own tool, using
your own accounts.

### New since 0.13.5

- **Stop a running orbital.** While an orbital is working, its detail sheet (click it in the sidebar) has a **Stop** button next to **Close**.
- **Orbital results end with a result word:** PASSED, FAILED, TIMEOUT or CANCELLED, so the pilot and
  you can tell how a task ended at a glance.
- **Vibe, Gravity and Devin on the Accounts screen.** You can sign in to each of them through the tool's
  own browser or terminal sign-in. They don't answer notes yet.
- **Warp Core layout.** The layout of orbitals and suborbitals around the pilot has been reworked.

### Install

1. Download **CommsDeck-<version>.dmg** below and open it.
2. Drag **Comms Deck** onto **Applications**.
3. Double-click **Set Up Comms Deck.command** to install the Codex, Grok and GitHub command-line tools.
   It asks before downloading anything, then opens Comms Deck.
4. Go to **Accounts** and sign in to the agents you use.

Already have Comms Deck? Use **Settings → Check for Updates** instead.

To check the download, save both files below to Downloads, then run `cd ~/Downloads` and
`shasum -a 256 -c CommsDeck-<version>.dmg.sha256` in Terminal. It should print `OK`.

### Before you open it

- Apple silicon Macs, macOS 13 or later.
- The app is ad-hoc signed, not notarized. The first time, right-click it in Applications and choose **Open**.
- Agents start with every tool switched off. See [Safety](https://github.com/quant-1-tom/CommsDeckMac#safety)
  in the README before turning on Administrator Mode.
