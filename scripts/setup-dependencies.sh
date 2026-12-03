#!/bin/bash
#
# Set Up Comms Deck
#
# Checks this Mac, then installs the command-line tools that Comms Deck talks to:
# Codex (from OpenAI), Grok (from xAI), and GitHub's `gh`. It asks before installing
# anything and shows what it will download and where it will put it.
#
# It is copied into the Comms Deck disk image as "Set Up Comms Deck.command".
#
# Usage:
#   Set Up Comms Deck.command          install whatever is missing (asks first)
#   Set Up Comms Deck.command --check  only report what is installed
#

set -u

APP_NAME="CommsDeck"
SUPPORT_DIR="$HOME/Library/Application Support/CommsDeck"
CODEX_HOME_DIR="$SUPPORT_DIR/codex"
GROK_HOME_DIR="$SUPPORT_DIR/grok"
APP_PATH="/Applications/$APP_NAME.app"
CODEX_INSTALLER_URL="https://chatgpt.com/codex/install.sh"
GROK_INSTALLER_URL="https://x.ai/cli/unified/install.sh"
GITHUB_HOME_DIR="$SUPPORT_DIR/github"
GITHUB_RELEASE_API="https://api.github.com/repos/cli/cli/releases/latest"

CHECK_ONLY=0
if [ "${1:-}" = "--check" ]; then CHECK_ONLY=1; fi

WORK_DIR="$(mktemp -d "${TMPDIR:-/tmp}/commsdeck-setup.XXXXXX")"
trap 'rm -rf "$WORK_DIR"' EXIT

say() { printf '%s\n' "$*"; }

# A dialog the owner sees. Falls back to the terminal if dialogs are unavailable.
dialog_message() {
  /usr/bin/osascript -e "display dialog \"$1\" buttons {\"OK\"} default button \"OK\" with title \"Set Up Comms Deck\"" >/dev/null 2>&1 || true
}

# Asks before installing. Returns 0 only if the owner clicks Install.
ask_to_install() {
  local message="$1"
  if [ "$CHECK_ONLY" = 1 ]; then return 1; fi
  /usr/bin/osascript -e "display dialog \"$message\" buttons {\"Cancel\", \"Install\"} default button \"Install\" cancel button \"Cancel\" with title \"Set Up Comms Deck\"" >/dev/null 2>&1
}

fail() {
  say "Problem: $1"
  dialog_message "$1"
  exit 1
}

is_executable() { [ -n "${1:-}" ] && [ -x "$1" ]; }

codex_path() { echo "$CODEX_HOME_DIR/bin/codex"; }
grok_path() { echo "$GROK_HOME_DIR/bin/grok"; }
github_path() { echo "$GITHUB_HOME_DIR/bin/gh"; }

# MARK: - Checks

check_mac() {
  local version major arch
  version="$(sw_vers -productVersion 2>/dev/null || echo 0)"
  major="${version%%.*}"
  arch="$(uname -m)"
  if [ "$major" -lt 13 ] 2>/dev/null; then
    fail "Comms Deck needs macOS 13 or later. This Mac has macOS $version."
  fi
  if [ "$arch" != "arm64" ]; then
    fail "Comms Deck needs an Apple silicon Mac (M1 or later). This Mac reports $arch."
  fi
  say "macOS $version on Apple silicon: OK"
}

report_state() {
  if is_executable "$(codex_path)"; then say "Codex command-line tool: installed"; else say "Codex command-line tool: not installed"; fi
  if is_executable "$(grok_path)"; then say "Grok command-line tool: installed"; else say "Grok command-line tool: not installed"; fi
  if is_executable "$(github_path)"; then say "GitHub command-line tool: installed"; else say "GitHub command-line tool: not installed"; fi
  if [ -d "$APP_PATH" ]; then say "Comms Deck in Applications: yes"; else say "Comms Deck in Applications: no (drag it from the disk image first)"; fi
}

# MARK: - Installs

install_codex() {
  say "Downloading the Codex installer from $CODEX_INSTALLER_URL ..."
  curl -fsSL -o "$WORK_DIR/codex-install.sh" "$CODEX_INSTALLER_URL" || fail "Could not download the Codex installer. Check the internet connection and try again."
  mkdir -p "$CODEX_HOME_DIR/bin"
  say "Installing Codex into $CODEX_HOME_DIR ..."
  CODEX_HOME="$CODEX_HOME_DIR" CODEX_INSTALL_DIR="$CODEX_HOME_DIR/bin" CODEX_NON_INTERACTIVE=true \
    sh "$WORK_DIR/codex-install.sh" || fail "The Codex installer did not finish."
  is_executable "$(codex_path)" || fail "Codex did not appear at $(codex_path) after installing."
  say "Codex installed."
}

install_grok() {
  say "Downloading the Grok installer from $GROK_INSTALLER_URL ..."
  curl -fsSL -o "$WORK_DIR/grok-install.sh" "$GROK_INSTALLER_URL" || fail "Could not download the Grok installer. Check the internet connection and try again."
  say "Installing Grok ..."
  bash "$WORK_DIR/grok-install.sh" || fail "The Grok installer did not finish."

  # The Grok installer puts its program in the home folder. Comms Deck looks for it
  # inside its own folder, so link it there.
  local found=""
  for candidate in "$HOME/.grok/bin/grok" "$HOME/.local/bin/grok"; do
    if is_executable "$candidate"; then found="$candidate"; break; fi
  done
  [ -n "$found" ] || fail "Grok did not appear in ~/.grok/bin or ~/.local/bin after installing."
  mkdir -p "$GROK_HOME_DIR/bin"
  ln -sf "$found" "$(grok_path)"
  say "Grok installed."
}

# GitHub's tool is downloaded from its official release and checked against the
# checksum list published with that release before it is used.
install_github() {
  say "Looking up the latest GitHub command-line tool ..."
  curl -fsSL -o "$WORK_DIR/release.json" "$GITHUB_RELEASE_API" || fail "Could not reach GitHub. Check the internet connection and try again."
  local zip_url sums_url
  zip_url="$(grep -o 'https://[^"]*_macOS_arm64\.zip' "$WORK_DIR/release.json" | head -1)"
  sums_url="$(grep -o 'https://[^"]*_checksums\.txt' "$WORK_DIR/release.json" | head -1)"
  [ -n "$zip_url" ] && [ -n "$sums_url" ] || fail "Could not find the GitHub command-line tool for Apple silicon in the latest release."

  say "Downloading $zip_url ..."
  curl -fsSL -o "$WORK_DIR/gh.zip" "$zip_url" || fail "Could not download the GitHub command-line tool."
  curl -fsSL -o "$WORK_DIR/gh-checksums.txt" "$sums_url" || fail "Could not download the GitHub checksum list."

  local expected actual
  expected="$(grep "$(basename "$zip_url")" "$WORK_DIR/gh-checksums.txt" | awk '{print $1}' | head -1)"
  actual="$(shasum -a 256 "$WORK_DIR/gh.zip" | awk '{print $1}')"
  if [ -z "$expected" ] || [ "$expected" != "$actual" ]; then
    fail "The GitHub download did not match its published checksum, so it was not installed."
  fi

  mkdir -p "$WORK_DIR/gh" "$GITHUB_HOME_DIR/bin"
  unzip -q "$WORK_DIR/gh.zip" -d "$WORK_DIR/gh" || fail "Could not unpack the GitHub command-line tool."
  local unpacked
  unpacked="$(find "$WORK_DIR/gh" -type f -name gh | head -1)"
  [ -n "$unpacked" ] || fail "The GitHub download did not contain the gh program."
  cp "$unpacked" "$(github_path)" && chmod +x "$(github_path)"
  is_executable "$(github_path)" || fail "GitHub's tool did not appear at $(github_path) after installing."
  say "GitHub command-line tool installed."
}

# Links a GitHub tool that is already on this Mac, so a second copy is not downloaded.
link_existing_github() {
  local existing
  existing="$(command -v gh 2>/dev/null || true)"
  for candidate in "$existing" "$HOME/.local/bin/gh" "/opt/homebrew/bin/gh" "/usr/local/bin/gh"; do
    if is_executable "$candidate"; then
      mkdir -p "$GITHUB_HOME_DIR/bin"
      ln -sf "$candidate" "$(github_path)"
      say "Using the GitHub command-line tool already on this Mac: $candidate"
      return 0
    fi
  done
  return 1
}

clear_download_warning() {
  # The app is not signed by a registered developer, so macOS marks the download.
  # Removing that mark lets the app open. Only the app in Applications is touched.
  if [ -d "$APP_PATH" ]; then
    xattr -dr com.apple.quarantine "$APP_PATH" 2>/dev/null || true
  fi
}

# MARK: - Run

say "Set Up Comms Deck"
say "================"
check_mac
report_state

if [ "$CHECK_ONLY" = 1 ]; then exit 0; fi

need_codex=0; need_grok=0; need_github=0
is_executable "$(codex_path)" || need_codex=1
is_executable "$(grok_path)" || need_grok=1
if ! is_executable "$(github_path)"; then
  link_existing_github || need_github=1
fi

if [ "$need_codex" = 0 ] && [ "$need_grok" = 0 ] && [ "$need_github" = 0 ]; then
  say "All the tools are already installed."
else
  plan="This will download and install:"
  [ "$need_codex" = 1 ] && plan="$plan\\n\\n- Codex, from chatgpt.com, into Comms Deck's folder."
  [ "$need_grok" = 1 ] && plan="$plan\\n\\n- Grok, from x.ai, into your home folder (~/.grok), linked into Comms Deck's folder."
  [ "$need_github" = 1 ] && plan="$plan\\n\\n- GitHub's command-line tool, from github.com, into Comms Deck's folder."
  plan="$plan\\n\\nNothing else is changed. You need an account with each service to use it."
  if ! ask_to_install "$plan"; then
    say "Cancelled. Nothing was installed."
    exit 0
  fi
  [ "$need_codex" = 1 ] && install_codex
  [ "$need_grok" = 1 ] && install_grok
  [ "$need_github" = 1 ] && install_github
fi

clear_download_warning

if [ -d "$APP_PATH" ]; then
  say "Opening Comms Deck. Go to Accounts to sign in."
  open "$APP_PATH"
else
  say "Next: drag Comms Deck into Applications, then open it and go to Accounts to sign in."
fi
