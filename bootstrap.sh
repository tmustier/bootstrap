#!/bin/bash
# Set up a Mac for Pi with Vibes, Thomas's apps and preferences.
#
#   /bin/bash -c "$(curl -fsSL https://raw.githubusercontent.com/tmustier/bootstrap/main/bootstrap.sh)"
#
# Asks for the Mac password once, Accessibility for this terminal and the Claude sign-in, then
# starts Pi on /onboard, which finishes the setup. Everything else runs as background jobs that each
# wait only for the jobs they need. Safe to rerun: finished steps are skipped and config is relinked.
# BOOTSTRAP_NO_PI=1 skips what needs a person, waits for every job and stops before Pi (for tests).
set -euo pipefail

REPO_URL="https://github.com/tmustier/bootstrap.git"
NVM_VERSION="v0.40.8"
# A git that runs without Apple's command line tools (GitHub Desktop's), used only until they are in.
GIT_URL="https://github.com/desktop/dugite-native/releases/download/v2.56.1-1/dugite-native-v2.56.1-43cd244-macOS-arm64.tar.gz"
GIT_SHA256="50d3cc0c2370304a137f52083912607b458fd05b2e1fed323379a8d264b5582a"
PI_AGENT_DIR="$HOME/.pi/agent"
VIBES="$PI_AGENT_DIR/git/github.com/tmustier/vibes"
UI_HARNESS="$PI_AGENT_DIR/vibes-ui-harness"
LOGS="$HOME/Library/Logs"
export NVM_DIR="$HOME/.nvm"
export HOMEBREW_NO_ASK=1 HOMEBREW_NO_ENV_HINTS=1 HOMEBREW_NO_AUTO_UPDATE=1 HOMEBREW_NO_INSTALL_UPGRADE=1
# Homebrew tidies its downloads after each install, and fails if another brew is using them.
export HOMEBREW_NO_INSTALL_CLEANUP=1
# Trust the certificates this Mac trusts, as curl does: a company network that inspects traffic uses its own.
export NODE_USE_SYSTEM_CA=1

step() { printf '\n\033[1m== %s\033[0m\n' "$1"; }
note() { printf '  %s\n' "$1"; }
fail() { printf '\nbootstrap: %s\n' "$1" >&2; exit 1; }

[ "$(uname -s)" = Darwin ] || fail "this script is for macOS"
[ "$(uname -m)" = arm64 ] || fail "this script is for Macs with Apple silicon"
[ "$(id -u)" != 0 ] || fail "run it as your normal user, not with sudo"

# Background jobs. `job <name>` runs job_<name>, logging to ~/Library/Logs/bootstrap-<name>.log.
# `later <name>` does the same at low priority, for jobs Pi can start without.
# `need <name>…` waits for those jobs and fails if one failed.
STATE="$(mktemp -d)"
TIMINGS="$LOGS/bootstrap-timings.log"
JOBS=""
mkdir -p "$LOGS"
: >"$TIMINGS"
job() {
  local name="$1"
  JOBS="$JOBS $name"
  # Without errexit, so each job decides what is fatal to it.
  (
    set +e
    # What this subshell starts inherits its priority. macOS's bash has no $BASHPID.
    # shellcheck disable=SC2016
    [ -z "${PRIORITY:-}" ] || renice "$PRIORITY" "$(exec sh -c 'echo $PPID')"
    if "job_$name"; then result=ok; else result=failed; fi
    printf '%4ds  %s: %s\n' "$SECONDS" "$name" "$result" >>"$TIMINGS"
    touch "$STATE/$name.$result"
  ) >"$LOGS/bootstrap-$name.log" 2>&1 </dev/null &
}
later() { PRIORITY=10 job "$1"; }
need() {
  local name
  for name in "$@"; do
    until [ -e "$STATE/$name.ok" ]; do
      [ ! -e "$STATE/$name.failed" ] || { echo "needs $name, which failed (see $LOGS/bootstrap-$name.log)"; return 1; }
      sleep 0.2
    done
  done
}

# Symlink target → source, moving anything else that is there aside first.
link() {
  local source="$1" target="$2"
  [ -L "$target" ] && [ "$(readlink "$target")" = "$source" ] && return 0
  mkdir -p "$(dirname "$target")"
  if [ -L "$target" ]; then
    rm "$target"
  elif [ -e "$target" ]; then
    mv "$target" "$target.before-bootstrap.$(date +%Y%m%d%H%M%S)"
  fi
  ln -s "$source" "$target"
  note "linked $target"
}

step "Mac password"
if sudo -n true 2>/dev/null; then
  note "not needed"
else
  echo "Homebrew needs administrator rights. Type your Mac password (nothing appears as you type)."
  sudo -v </dev/tty
fi
# Keep sudo alive while jobs that need it run, so nothing asks again. Pi doesn't inherit it.
(while [ ! -e "$STATE/no-sudo" ]; do sudo -n true; sleep 5; done; sudo -k) >/dev/null 2>&1 &

step "Accessibility"
ax_on() { [ "$(osascript -l JavaScript -e 'ObjC.import("ApplicationServices"); $.AXIsProcessTrusted()' 2>/dev/null)" = true ]; }
# Pi can click and type for you once the terminal it runs in has Accessibility. Asking now adds
# this terminal to the list in System Settings and shows macOS's prompt, so it can be switched on
# while everything installs.
ax_trusted="$(osascript -l JavaScript -e 'ObjC.import("ApplicationServices"); $.AXIsProcessTrustedWithOptions($({AXTrustedCheckOptionPrompt: true}))' 2>/dev/null || true)"
if [ "$ax_trusted" = true ]; then
  note "already on for this terminal"
else
  echo "macOS is asking about Accessibility. Choose Open System Settings and switch this terminal on. Installing carries on meanwhile."
fi

# Nothing that opens a window may cover that prompt, so Chrome opens and Tailscale installs after it.
until_accessibility() { [ "${BOOTSTRAP_NO_PI:-}" = 1 ] || until ax_on || skipped; do sleep 0.5; done; }
# A company may block these permissions, so the user can go on without them (below).
skipped() { [ -e "$STATE/skipped-permissions" ]; }

touch "$HOME/.zprofile" "$HOME/.zshrc"

step "Installing, in the background"
note "logs: $LOGS/bootstrap-*.log"

# Apple's command line tools take its installer 3 to 4 minutes, nearly all of it recording files, and
# that slows everything else down. So download them, check Apple's signature and unpack them into
# their usual place at once (compiler). Apple's installer goes over them once the rest is done
# (tools), which registers them with Software Update and Homebrew.
TOOLS=/Library/Developer/CommandLineTools
have_tools() { xcode-select -p >/dev/null 2>&1; }
tools_registered() { pkgutil --pkg-info com.apple.pkg.CLTools_Executables >/dev/null 2>&1 || { have_tools && [ "$(xcode-select -p)" != "$TOOLS" ]; }; }
job_compiler() {
  tools_registered && return 0
  local label dir package unpacked="$STATE/tools"
  sudo touch /tmp/.com.apple.dt.CommandLineTools.installondemand.in-progress
  label="$(softwareupdate -l 2>/dev/null | sed -n 's/^\* Label: //p' | grep '^Command Line Tools' | sort -V | tail -1)"
  [ -n "$label" ] || return 1
  echo "$label" >"$STATE/tools-label"
  have_tools && return 0
  sudo softwareupdate -d "$label" || return 1
  dir="$(dirname "$(ls /Library/Updates/*/CLTools_Executables*.pkg)")"
  mkdir "$unpacked"
  for package in "$dir"/CLTools_Executables*.pkg "$dir"/CLTools_macOSNMOS_SDK.pkg "$dir"/CLTools_macOS_SDK.pkg; do
    grep -q 'signed Apple Software' <<<"$(pkgutil --check-signature "$package")" || return 1
    pkgutil --expand-full "$package" "$unpacked/$(basename "$package" .pkg)" &
  done
  wait
  mkdir -p "$unpacked/CommandLineTools/SDKs"
  mv "$unpacked"/CLTools_Executables*/Payload/Library/Developer/CommandLineTools/* "$unpacked/CommandLineTools/" &&
    mv "$unpacked"/CLTools_macOS*/Payload/Library/Developer/CommandLineTools/SDKs/* "$unpacked/CommandLineTools/SDKs/" &&
    sudo chown -R root:wheel "$unpacked/CommandLineTools" &&
    sudo mkdir -p /Library/Developer && sudo mv "$unpacked/CommandLineTools" "$TOOLS" &&
    xcrun --show-sdk-path
}
job_tools() {
  tools_registered && return 0
  # Started as root now, so that sudo needn't stay open until it is this job's turn. If unpacking
  # failed, it goes ahead at once.
  # shellcheck disable=SC2016
  sudo sh -c '
    until [ -e "$1/compiler.ok" ] || [ -e "$1/compiler.failed" ]; do sleep 1; done
    [ -e "$1/compiler.failed" ] || until [ -e "$1/vibes_update.ok" ] || [ -e "$1/vibes_update.failed" ]; do sleep 1; done
    softwareupdate -i "$(cat "$1/tools-label")"
    rm -f /tmp/.com.apple.dt.CommandLineTools.installondemand.in-progress' sh "$STATE"
  tools_registered
}
# For jobs that use Apple's compiler, git or Python.
tools_env() { have_tools || need compiler || need tools; }
job compiler
job tools

# Until those are in, /usr/bin/git only opens Apple's installer, so everything here uses its own copy.
USUAL_PATH="$PATH"
if ! have_tools; then
  mkdir -p "$STATE/git" "$STATE/bin"
  curl -fsSL "$GIT_URL" -o "$STATE/git.tar.gz"
  echo "$GIT_SHA256  $STATE/git.tar.gz" | shasum -a 256 -c --quiet || fail "the git download doesn't match its checksum"
  tar xzf "$STATE/git.tar.gz" -C "$STATE/git"
  printf '#!/bin/sh\nexport GIT_EXEC_PATH="%s" GIT_TEMPLATE_DIR="%s"\nexec "%s" "$@"\n' \
    "$STATE/git/libexec/git-core" "$STATE/git/share/git-core/templates" "$STATE/git/bin/git" >"$STATE/bin/git"
  chmod +x "$STATE/bin/git"
  export PATH="$STATE/bin:$PATH" HOMEBREW_GIT_PATH="$STATE/bin/git"
fi

here="$(cd "$(dirname "${BASH_SOURCE[0]:-.}")" 2>/dev/null && pwd || true)"
if [ -n "$here" ] && [ -f "$here/Brewfile" ] && [ -f "$here/bootstrap.sh" ]; then
  REPO="$here"
else
  REPO="$HOME/bootstrap"
  # Leave a different folder of that name alone.
  if [ -n "$(ls -A "$REPO" 2>/dev/null)" ] && [ ! -f "$REPO/scripts/macos-access.js" ]; then REPO="$HOME/tmustier-bootstrap"; fi
  if [ -d "$REPO/.git" ]; then
    git -C "$REPO" pull --ff-only --quiet || note "could not update $REPO; using it as it is"
  else
    git clone --quiet "$REPO_URL" "$REPO"
  fi
fi
ACCESS="$REPO/scripts/macos-access.js"

# Homebrew's own installer stops until Apple's tools are in. Homebrew itself doesn't need them for
# apps and prebuilt tools, so put it where the installer would.
job_homebrew() {
  if [ ! -x /opt/homebrew/bin/brew ]; then
    sudo mkdir -p /opt/homebrew && sudo chown "$USER:admin" /opt/homebrew && sudo chmod 775 /opt/homebrew || return 1
    git clone --quiet https://github.com/Homebrew/brew /opt/homebrew || return 1
  else
    # One that was already here may be too old to know today's apps.
    /opt/homebrew/bin/brew update --quiet
  fi
  # shellcheck disable=SC2016
  grep -qs 'brew shellenv' "$HOME/.zprofile" || echo 'eval "$(/opt/homebrew/bin/brew shellenv)"' >>"$HOME/.zprofile"
  # Homebrew fetches its own Ruby on first use, and commands running at once would collide over it.
  /opt/homebrew/bin/brew vendor-install ruby
  /opt/homebrew/bin/brew --version
}
job homebrew
brew_env() { need homebrew && eval "$(PATH="/usr/bin:/bin" /opt/homebrew/bin/brew shellenv)" && export PATH="$STATE/bin:$PATH"; }

# The command-line tools Vibes and /onboard install, plus tmux, which vibes check uses. gog
# has no prebuilt package, so Homebrew wants Apple's tools installed.
job_core_tools() { brew_env && brew install --quiet tmux ripgrep jq uv gh zsh-autosuggestions; }
job_media_tools() { need core_tools; brew_env && brew install --quiet ffmpeg imagemagick poppler; }
# Vibes keeps its sign-ins in gog's encrypted file, whose password job_settings makes on a new Mac.
job_gog() {
  need tools media_tools settings
  brew_env && brew install --quiet openclaw/tap/gogcli || return 1
  [ ! -e "$STATE/new-gog" ] || gog auth keyring file
}
# Vibes' terminal browser, with the skill that teaches agents to use it.
job_terminal_browser() {
  need core_tools claude
  brew_env && node_env || return 1
  command -v terminal-browser || brew install --cask --quiet terminal-browser || return 1
  # The command is a script that starts an app beside it, so check the app and every other program there.
  local folder path
  folder="$(dirname "$(dirname "$(readlink -f "$(command -v terminal-browser)")")")"
  while IFS= read -r path; do trust "$path"; done < <(
    find "$folder" -name '*.app' -prune -print -o -type f -perm +111 -exec sh -c 'file -b "$1" | grep -q Mach-O' _ {} \; -print)
  [ -e "$HOME/.agents/skills/terminal-browser" ] ||
    # It asks on the terminal, where the Claude sign-in is waiting for a code, so start it without one.
    echo y | perl -MPOSIX -e 'POSIX::setsid(); exec @ARGV' terminal-browser setup
}
later core_tools
later media_tools

job_node() {
  if [ ! -s "$NVM_DIR/nvm.sh" ]; then
    git -c advice.detachedHead=false clone --quiet --depth 1 --branch "$NVM_VERSION" https://github.com/nvm-sh/nvm.git "$NVM_DIR" || return 1
  fi
  # shellcheck disable=SC2016
  grep -qs 'NVM_DIR/nvm.sh' "$HOME/.zshrc" ||
    printf '\nexport NVM_DIR="$HOME/.nvm"\n[ -s "$NVM_DIR/nvm.sh" ] && . "$NVM_DIR/nvm.sh"\n' >>"$HOME/.zshrc"
  # shellcheck disable=SC1091
  . "$NVM_DIR/nvm.sh"
  local node_major
  # The Node major Vibes is tested on.
  node_major="$(curl -fsSL https://raw.githubusercontent.com/tmustier/vibes/main/.node-version | tr -dc '0-9')"
  nvm install "$node_major" && nvm alias default "$node_major" >/dev/null || return 1
  curl -fsSL https://raw.githubusercontent.com/tmustier/vibes/main/package.json -o "$STATE/vibes-package.json"
}
job node
# shellcheck disable=SC1091
node_env() { need node && . "$NVM_DIR/nvm.sh"; }
pinned() { node -p "const p = require('$STATE/vibes-package.json'); $1"; }

# Claude Code and Pi at the versions Vibes pins, installed as Vibes installs them; Vibes keeps them
# current.
job_claude() {
  node_env || return 1
  command -v claude ||
    npm install -g --ignore-scripts=false --allow-scripts=@anthropic-ai/claude-code "@anthropic-ai/claude-code@$(pinned p.claudeCodeMinimum)"
}
job_vibes() {
  node_env || return 1
  local version
  version="$(pinned 'p.devDependencies["@earendil-works/pi-coding-agent"]')"
  [ "$(pi --version 2>/dev/null)" = "$version" ] ||
    npm install -g --before "$(pinned p.piDependencyCutoff)" "@earendil-works/pi-coding-agent@$version" || return 1
  mkdir -p "$PI_AGENT_DIR"
  # Vibes features: the same choices on every Mac. The link means a change made on any Mac
  # shows up as a change in this repo.
  link "$REPO/config/vibes.json" "$PI_AGENT_DIR/vibes.json"
  local fresh=1
  [ ! -e "$PI_AGENT_DIR/settings.json" ] || fresh=""
  [ -d "$VIBES/.git" ] || pi install git:github.com/tmustier/vibes || return 1
  link "$VIBES/scripts/vibes" "$HOME/.local/bin/vibes"
  # What /onboard does with Vibes' templates on a Mac that had no Pi settings.
  if [ -n "$fresh" ]; then cp "$VIBES/settings.template.json" "$PI_AGENT_DIR/settings.json"; fi
  [ -e "$PI_AGENT_DIR/fast-mode.json" ] || cp "$VIBES/fast-mode.template.json" "$PI_AGENT_DIR/fast-mode.json"
}
job claude
job vibes

# Vibes' other packages, its guidance file and the connectors every Mac gets.
job_pi_config() {
  need vibes && node_env || return 1
  if [ ! -e "$PI_AGENT_DIR/AGENTS.md" ]; then
    cp "$REPO/config/AGENTS.md" "$PI_AGENT_DIR/AGENTS.md"
    shasum -a 256 "$VIBES/AGENTS.template.md" | cut -d' ' -f1 >"$PI_AGENT_DIR/vibes-agents-reviewed"
  fi
  node -e '
    const fs = require("fs");
    const [add, path] = process.argv.slice(1);
    const current = fs.existsSync(path) ? JSON.parse(fs.readFileSync(path, "utf8")) : {};
    current.mcpServers ??= {};
    for (const [name, server] of Object.entries(JSON.parse(fs.readFileSync(add, "utf8")).mcpServers)) {
      if (current.mcpServers[name]) continue;
      current.mcpServers[name] = server;
      console.log(`  added connector ${name}`);
    }
    fs.writeFileSync(path, JSON.stringify(current, null, 2) + "\n");
  ' "$REPO/config/mcp.json" "$PI_AGENT_DIR/mcp.json"
  # The rest of Vibes' templates, for what this Mac has no settings for yet.
  mkdir -p "$PI_AGENT_DIR/extensions/subagent"
  [ -e "$PI_AGENT_DIR/pi-live-voice.json" ] || cp "$VIBES/pi-live-voice.template.json" "$PI_AGENT_DIR/pi-live-voice.json"
  [ -e "$PI_AGENT_DIR/extensions/subagent/config.json" ] || cp "$VIBES/subagent-config.template.json" "$PI_AGENT_DIR/extensions/subagent/config.json"
  [ -e "$PI_AGENT_DIR/web-search.json" ] || [ -e "$HOME/.pi/web-search.json" ] || cp "$VIBES/web-search.template.json" "$PI_AGENT_DIR/web-search.json"
  local source
  for source in $(node -p 'require(process.argv[1]).packages.map((p) => p.source ?? p).filter((p) => !p.endsWith("/vibes")).join("\n")' "$VIBES/settings.template.json"); do
    (cd "$HOME" && pi update --extension "$source") || return 1
  done
  # Pi compiles its extensions the first time it opens. Do that now, so that it opens quickly.
  (cd "$HOME" && pi --list-models >/dev/null 2>&1) || true
}
job pi_config

# UI Harness lets Pi click and type, and Pi loads it only at start. Vibes downloads a prebuilt copy.
# If it has none, compile it: Vibes builds its two halves one after the other, so fetch what they need
# while Apple's compiler is on its way and compile both at once into Go's cache. Vibes' own build then
# has little left to do.
job_ui_harness() {
  need vibes && node_env || return 1
  if node "$VIBES/scripts/ui-harness-helper.mjs" download; then
    # macOS scans each new program the first time it runs, one after another. Get these two in before
    # the apps, whose scans can hold them up for a minute. With no input, both exit at once.
    "$UI_HARNESS/bin/ui-harness" --version </dev/null
    "$UI_HARNESS/UI Harness Mac Tools.app/Contents/MacOS/ui-harness-mac-tools" </dev/null
    return 0
  fi
  brew_env && brew install --quiet go || return 1
  if [ ! -e "$UI_HARNESS/bin/ui-harness" ]; then
    local source="$UI_HARNESS/source" pin
    pin="$(node --input-type=module -e 'const m = await import(process.argv[1]); console.log(m.REPOSITORY, m.PINNED_COMMIT)' "$VIBES/lib/ui-harness.ts")"
    mkdir -p "$source" && git -C "$source" init --quiet && git -C "$source" remote add origin "${pin% *}" &&
      git -C "$source" fetch --quiet --depth 1 origin "${pin#* }" && git -C "$source" checkout --quiet --force FETCH_HEAD
    go -C "$source/go" mod download &
    go -C "$source/desktop/macos" mod download &
    wait
    tools_env || return 1
    go -C "$source/go" build -o /dev/null ./cmd/ui-harness &
    go -C "$source/desktop/macos" build -trimpath -o /dev/null . &
    wait
    note "compiled ahead"
  fi
  tools_env && node "$VIBES/scripts/ui-harness-helper.mjs" install
}
job ui_harness

# Vibes' Mac app takes minutes to compile. Compile it from a copy, because vibes update replaces
# Vibes' folder while it runs, so that neither has to wait for the other.
job_mac_app() {
  need vibes || return 1
  mkdir "$STATE/vibes" && cp -Rc "$VIBES/mac" "$VIBES/scripts" "$STATE/vibes/" && tools_env || return 1
  if [ -d "$HOME/Applications/Vibes.app" ]; then "$STATE/vibes/mac/build" --update "$HOME/Applications/Vibes.app"; else "$STATE/vibes/mac/build" "$HOME/Applications"; fi
}
later mac_app

install_from_feed() {
  local name="$1" feed="$2" app="/Applications/$1.app" url tmp mount
  if [ -d "$app" ]; then note "$name already installed"; return 0; fi
  url="$(curl -fsSL "$feed" | grep -o 'url="[^"]*\.dmg"' | head -1 | sed 's/^url="//; s/"$//')"
  [ -n "$url" ] || { note "$name: no download in $feed"; return 0; }
  tmp="$(mktemp -d)"
  curl -fsSL "$url" -o "$tmp/app.dmg"
  mount="$(hdiutil attach -nobrowse -readonly "$tmp/app.dmg" | awk -F'\t' '/\/Volumes\//{print $NF}' | tail -1)"
  ditto "$mount/$name.app" "$app"
  hdiutil detach -quiet "$mount"
  rm -rf "$tmp"
  note "installed $name"
}

# The first time a downloaded app or tool opens, macOS asks whether to open it, and whatever opened
# it (Pi, a script, an update) waits until someone answers. Run Apple's notarization check now, and
# clear the download flag from each app and tool that passes, so it opens straight away. One that
# fails keeps the flag, and macOS still asks.
trust() {
  local path="$1" name
  name="$(basename "$path")"
  [ -e "$path" ] || return 0
  # codesign rather than spctl, which waits its turn behind every other scan macOS is doing: minutes,
  # during this setup. --deep, because without it a changed file inside an app's frameworks passes.
  if ! codesign --verify --deep --check-notarization -R=notarized "$path" 2>/dev/null; then
    note "$name: not notarized by Apple, so macOS asks before it first opens"
    return 0
  fi
  xattr -p com.apple.quarantine "$path" >/dev/null 2>&1 || return 0
  xattr -dr com.apple.quarantine "$path" && note "$name: notarized, opens without asking"
}
# The apps and command-line tools each Homebrew app in the Brewfile installed.
brewfile_paths() {
  # shellcheck disable=SC2046
  brew info --cask --json=v2 $(brew bundle list --cask --file="$REPO/Brewfile") | /usr/bin/python3 -c '
import json, os, sys
prefix = sys.argv[1]
for cask in json.load(sys.stdin)["casks"]:
    for artifact in cask["artifacts"]:
        if not isinstance(artifact, dict):
            continue
        for kind, items in artifact.items():
            if kind not in ("app", "binary") or not items:
                continue
            target = items[1].get("target") if len(items) > 1 and isinstance(items[1], dict) else None
            name = os.path.basename(target or items[0])
            print(f"/Applications/{name}" if kind == "app" else os.path.realpath(f"{prefix}/bin/{name}"))
' "$(brew --prefix)"
}


later gog
later terminal_browser

# Chrome on its own, since Pi's browser control waits for it. Before it first opens, skip its welcome
# screens and allow remote debugging (the chrome://inspect setting).
job_chrome() {
  local dir="$HOME/Library/Application Support/Google/Chrome"
  if [ ! -e "$dir/Local State" ]; then
    mkdir -p "$dir"
    touch "$dir/First Run"
    echo '{"devtools":{"remote_debugging":{"user-enabled":true}}}' >"$dir/Local State"
  fi
  [ -d "/Applications/Google Chrome.app" ] || { brew_env && brew install --cask google-chrome; } || return 1
  trust "/Applications/Google Chrome.app"
  # Its first start is slow, so begin now.
  until_accessibility
  [ "${BOOTSTRAP_NO_PI:-}" = 1 ] || open -g -a "/Applications/Google Chrome.app"
}
job chrome

job_apps() {
  need homebrew && brew_env || return 1
  install_from_feed Rex https://blob.superlogical.com/public/rex-app/stable-arm64/appcast.xml &
  install_from_feed Amp https://static.ampcode.com/mac/appcast.xml &
  # Antigravity's command line (agy), from Google's installer into ~/.local/bin; it updates itself.
  if [ -x "$HOME/.local/bin/agy" ]; then note "agy already installed"; else curl -fsSL https://antigravity.google/cli/install.sh | bash; fi &
  # One command, so Homebrew downloads them all at once. One app failing doesn't stop the rest.
  # --adopt: an app that is already here stays as it is and Homebrew takes it on, rather than failing.
  # shellcheck disable=SC2046
  brew install --cask --adopt $(brew bundle list --cask --file="$REPO/Brewfile" | grep -vxE 'google-chrome|tailscale-app') ||
    note "some Homebrew installs failed (see above)"
  until_accessibility
  # Its installer would run over one that is already here, which may be signed in, or the App Store's.
  if [ -d /Applications/Tailscale.app ]; then
    note "Tailscale already installed"
  else
    touch "$STATE/new-tailscale"
    brew install --cask tailscale-app || { note "Tailscale failed (see above)"; touch "$STATE/tailscale-not-installed"; }
  fi
  wait
  need chrome && tools_env || return 1
  { brewfile_paths; printf '%s\n' /Applications/Rex.app /Applications/Amp.app "$HOME/.local/bin/agy"; } |
    { while IFS= read -r path; do trust "$path" & done; wait; }
  /usr/bin/python3 "$REPO/scripts/configure-dock.py" --apply --config "$REPO/config/dock.json"
}
later apps

job_settings() {
  link "$REPO/config/ghostty/config" "$HOME/.config/ghostty/config"
  link "$REPO/config/ghostty/config" "$HOME/Library/Application Support/com.mitchellh.ghostty/config"
  "$REPO/scripts/configure-trackpad.sh"
  # Checks each push from this Mac for anything private.
  [ ! -d "$REPO/.git" ] || git -C "$REPO" config core.hooksPath .githooks
  [ -n "$(git config --global user.name)" ] || git config --global user.name "Thomas Mustier"
  [ -n "$(git config --global user.email)" ] || git config --global user.email "6326440+tmustier@users.noreply.github.com"
  local gog="$HOME/.config/gogcli"
  if [ ! -e "$gog/keyring-password" ] && [ ! -d "$HOME/Library/Application Support/gogcli" ]; then
    mkdir -p "$gog" && chmod 700 "$gog"
    (umask 077; openssl rand -hex 32 >"$gog/keyring-password")
    # shellcheck disable=SC2016
    printf '\n# Unlocks gog'"'"'s encrypted sign-ins (Google Workspace)\nexport GOG_KEYRING_PASSWORD="$(/bin/cat "$HOME/.config/gogcli/keyring-password")"\n' >>"$HOME/.zshenv"
    touch "$STATE/new-gog"
  fi
  # After Node's lines, so ~/.zshrc isn't written by two jobs at once.
  need node
  local line="[ -f \"$REPO/config/zshrc\" ] && source \"$REPO/config/zshrc\""
  grep -Fqx "$line" "$HOME/.zshrc" || printf '\n# Shell defaults from %s\n%s\n' "$REPO" "$line" >>"$HOME/.zshrc"
  tools_env && "$REPO/scripts/configure-rex.sh" "$REPO/config/rex-themes.json"
}
job settings

# Vibes' remaining tools, its shell extras and nightly update jobs. It needs Apple's tools, and
# finding Homebrew's tools and UI Harness already in place leaves it little to do.
job_vibes_update() {
  need vibes pi_config core_tools media_tools ui_harness settings terminal_browser || true
  need vibes homebrew && tools_env || return 1
  # Exit code 75: Vibes' hourly job, which Pi sets up when it first opens, holds the lock briefly.
  local code
  while true; do
    # job_mac_app has the Mac app. Vibes skips a folder that isn't its app, so give it one.
    VIBES_APP_PATH="$STATE" PATH="$USUAL_PATH" "$HOME/.local/bin/vibes" update
    code=$?
    [ "$code" = 75 ] || return "$code"
    sleep 1
  done
}
later vibes_update

if [ "${BOOTSTRAP_NO_PI:-}" != 1 ]; then
  # Once this terminal has Accessibility: switch on the other two permissions Pi needs. They apply
  # to this terminal straight away or the next time it opens.
  job_permissions() {
    until_accessibility
    skipped && return 0
    local app permission granting
    app="$(TERMINAL_ID="${__CFBundleIdentifier:-com.apple.Terminal}" osascript -l JavaScript -e 'ObjC.import("AppKit"); $.NSWorkspace.sharedWorkspace.URLForApplicationWithBundleIdentifier($.NSProcessInfo.processInfo.environment.objectForKey("TERMINAL_ID")).path.js')" || return 1
    for permission in screen-recording full-disk-access; do
      osascript -l JavaScript "$ACCESS" grant "$permission" "$app" &
      granting=$!
      while kill -0 "$granting" 2>/dev/null; do
        skipped && { kill "$granting"; return 0; }
        sleep 0.2
      done
      wait "$granting" || return 1
    done
    osascript -l JavaScript -e 'ObjC.import("AppKit"); const apps = $.NSRunningApplication.runningApplicationsWithBundleIdentifier("com.apple.systempreferences"); if (Number(apps.count)) apps.objectAtIndex(0).terminate'
  }
  job permissions

  job_connect_chrome() {
    need permissions chrome ui_harness && node_env || return 1
    skipped && return 0
    node "$REPO/scripts/connect-chrome.mjs" "$UI_HARNESS" "$ACCESS"
    local code=$?
    # 3: Chrome takes no connections, because someone has used it here without allowing them.
    [ "$code" = 3 ] || return "$code"
    touch "$STATE/chrome-not-connected"
  }
  job connect_chrome

  # Tailscale's installer opens the app, which asks macOS to add its VPN configuration and its network
  # extension. macOS shows each as a box (twice over: the installer opens the app twice) that blocks
  # clicks meant for other apps. Allow the VPN configuration, which does nothing until you sign in to
  # Tailscale, and close the extension box. Switching the extension on in System Settings → Login
  # Items & Extensions stays with you: macOS ignores scripted clicks there.
  # Only Accessibility, not the other permissions: a box here could cover the password sheet they wait for.
  job_tailscale() {
    until_accessibility
    ax_on || return 0
    until [ -e "$STATE/new-tailscale" ] || [ -e "$STATE/apps.ok" ] || [ -e "$STATE/apps.failed" ]; do sleep 1; done
    # One that was already here has had its first launch.
    [ -e "$STATE/new-tailscale" ] || return 0
    local answered
    while true; do
      answered=""
      osascript -l JavaScript "$ACCESS" answer com.apple.UserNotificationCenter "VPN Configurations" Allow 2>/dev/null && answered=1
      osascript -l JavaScript "$ACCESS" answer com.apple.UserNotificationCenter "network extension" OK 2>/dev/null && answered=1
      if [ -z "$answered" ] && grep -q '"Tailscale"' <<<"$(scutil --nc list)" &&
        grep -qE 'io.tailscale.ipn.macsys.network-extension.*(waiting for user|activated enabled)' <<<"$(systemextensionsctl list 2>/dev/null)"; then
        return 0
      fi
      [ -z "$answered" ] && [ -e "$STATE/tailscale-not-installed" ] && return 1
      sleep 0.5
    done
  }
  job tailscale
fi
# The last jobs that use sudo.
(until [ -e "$STATE/compiler.ok" ] || [ -e "$STATE/compiler.failed" ]; do sleep 1; done
until [ -e "$STATE/apps.ok" ] || [ -e "$STATE/apps.failed" ]; do sleep 1; done; touch "$STATE/no-sudo") >/dev/null 2>&1 &

if [ "${BOOTSTRAP_NO_PI:-}" = 1 ]; then
  step "Waiting for every job"
  failed=""
  for name in $JOBS; do need "$name" || failed="$failed $name"; done
  cat "$TIMINGS"
  for name in $failed; do echo "--- $name"; tail -40 "$LOGS/bootstrap-$name.log"; done
  [ -z "$failed" ] || fail "failed:$failed"
  exit 0
fi

step "Permissions"
# Pi can work without these, and a company may block them, so don't insist. The sign-in page below
# would cover macOS's boxes, so it waits for them.
if [ ! -e "$STATE/permissions.ok" ] && [ ! -e "$STATE/permissions.failed" ]; then
  ax_on || echo "Waiting for you to switch on Accessibility for this terminal (System Settings → Privacy & Security → Accessibility)."
  echo "Bootstrap then switches on Screen Recording and Full Disk Access. If System Settings asks for your password or Touch ID, answer it."
  echo "If your company blocks any of these, type skip and press Return: Pi then can't see or click on your screen."
fi
until [ -e "$STATE/permissions.ok" ] || [ -e "$STATE/permissions.failed" ]; do
  answer=""
  read -r -t 1 answer </dev/tty || true
  [ "$answer" != skip ] || touch "$STATE/skipped-permissions"
done
if skipped; then note "skipped"; elif [ -e "$STATE/permissions.ok" ]; then note "on"; else note "not all on; Pi will look into it"; fi

step "Claude sign-in"
# Pi's Claude models run through Claude Code, so this sign-in is what lets Pi start /onboard.
claude_signed_in() { grep -q '"loggedIn": true' <<<"$(claude auth status 2>/dev/null)"; }
claude_account() { claude auth status 2>/dev/null | node -p 'const s = JSON.parse(require("fs").readFileSync(0)); [s.email, s.orgName, s.subscriptionType ?? s.authMethod].filter(Boolean).join(", ")'; }
if ! need claude; then
  note "run /login in Pi"
else
  node_env
  if claude_signed_in; then
    # It may be a work account, or someone else's.
    while true; do
      account="$(claude_account)"
      echo "Claude Code on this Mac is signed in: $account."
      read -r -p "Use this account for Pi? [Y/n] " answer </dev/tty
      case "$answer" in [Nn]*) ;; *) break ;; esac
      echo "Sign in to the other account in the browser page that opens. Claude Code on this Mac will use it too."
      claude auth login || true
      [ "$(claude_account)" = "$account" ] || break
      note "the account hasn't changed"
    done
  else
    echo "Sign in to Claude in the browser page that opens; everything else carries on meanwhile."
    claude auth login || true
    claude_signed_in || note "not signed in; run /login in Pi"
  fi
fi
printf '%4ds  signed in\n' "$SECONDS" >>"$TIMINGS"

step "Pi, Vibes and UI Harness"
need vibes || { tail -20 "$LOGS/bootstrap-vibes.log"; fail "Pi or Vibes didn't install; the logs are $LOGS/bootstrap-node.log and bootstrap-vibes.log"; }
for name in pi_config ui_harness connect_chrome; do need "$name" || true; done
# Pi, unlike the jobs above, uses Apple's git.
export PATH="$USUAL_PATH"
tools_env || true
unset HOMEBREW_GIT_PATH
# Pi sets up Vibes' update jobs when it first opens, and they update at once unless an update has
# just begun. Record that one has: job_vibes_update, which waits for the jobs that an update would
# trip over.
[ -e "$STATE/vibes_update.ok" ] || /usr/bin/python3 "$VIBES/scripts/refresh" begin-update || true
unset HOMEBREW_NO_AUTO_UPDATE HOMEBREW_NO_INSTALL_UPGRADE HOMEBREW_NO_INSTALL_CLEANUP
node_env
export PATH="$HOME/.local/bin:$PATH"
[ ! -x /opt/homebrew/bin/brew ] || eval "$(/opt/homebrew/bin/brew shellenv)"
[ ! -r "$HOME/.config/gogcli/keyring-password" ] || GOG_KEYRING_PASSWORD="$(cat "$HOME/.config/gogcli/keyring-password")"
export GOG_KEYRING_PASSWORD
printf '%4ds  Pi starts\n' "$SECONDS" >>"$TIMINGS"
cat "$TIMINGS"

# What each job covers, for /onboard, so Pi doesn't spend turns finding it out.
covers() {
  if skipped; then
    case "$1" in
      permissions) echo "nothing for macOS permissions: THE USER SKIPPED THEM, as their company may block them. Leave them off unless they ask"; return 0 ;;
      connect_chrome) echo "nothing for Chrome. LEFT FOR YOU AND THE USER, now: connecting it (step 10 of /onboard) without screen control, so ask them to tick the box and choose Allow"; return 0 ;;
    esac
    [ "$1" != tailscale ] || ax_on || { echo "nothing for Tailscale's first boxes: if it was just installed, the user answers them"; return 0; }
  fi
  case "$1" in
    core_tools) echo "tmux, ripgrep, jq, uv, gh and zsh-autosuggestions, from Homebrew" ;;
    media_tools) echo "ffmpeg, imagemagick and poppler, from Homebrew" ;;
    gog) echo "gog, from Homebrew, using its encrypted file for sign-ins (password in ~/.config/gogcli, loaded by ~/.zshenv); not signed in" ;;
    terminal_browser) echo "terminal-browser and its agent skill" ;;
    mac_app) echo "Vibes' Mac app" ;;
    tools) echo "Apple's installer registering its command line tools for updates (they already work)" ;;
    pi_config) echo "all of Vibes' templates (settings, fast mode, voice, subagents, web search, and AGENTS.md, personalised), its skill packages, the MCP broker feature, and the knowledge-base connector, not signed in. This Mac has no workspace repository or telemetry destination" ;;
    settings) echo "git name and email, shell defaults, Ghostty, Rex and trackpad settings" ;;
    permissions) echo "Screen Recording and Full Disk Access for this terminal, as well as Accessibility" ;;
    ui_harness) echo "UI Harness" ;;
    connect_chrome) [ ! -e "$STATE/chrome-not-connected" ] || { echo "UI Harness's full-screen screenshot worked. LEFT FOR YOU, now: connecting Chrome (step 10 of /onboard), as it was already in use here without remote debugging"; return 0; }
      echo "Chrome past its first run, connected to UI Harness; a page read and a full-screen screenshot both worked" ;;
    apps) echo "the apps in $REPO/Brewfile, Rex, Amp and agy, and the Dock, where any apps the user had added stay" ;;
    tailscale) echo "Tailscale's first boxes" ;;
    vibes_update) echo "vibes update (its log is $LOGS/pi-update.log), which ends with vibes check" ;;
    *) return 1 ;;
  esac
}
state() {
  local name what running=""
  for name in $JOBS; do
    what="$(covers "$name")" || continue
    if [ -e "$STATE/$name.ok" ]; then echo "- done: $what"
    elif [ -e "$STATE/$name.failed" ]; then echo "- FAILED: $what (see $LOGS/bootstrap-$name.log)"
    else
      echo "- still running: $what"
      running=1
    fi
  done
  [ -z "$running" ] || cat <<TEXT
What is still running carries on by itself, for several minutes. Don't wait for it, check it or work around it. Instead, call wake with path $STATE/settled, which appears when it has all finished or as soon as something fails, and in the same turn do anything that is left. Then finish: give the user their list and the tour, saying what is still installing and that you will report back when it is done.
When that wakes you, read the file. If something failed, fix it and tell the user. If nothing did, there is nothing to check, as vibes update tests that Pi starts cleanly: say in a line or two that everything is installed and that /reload picks it up.
TEXT
}
# The user's list of sign-ins, so that Pi needn't check each one.
sign_ins() {
  local missing=""
  grep -qs '"openai-codex"' "$PI_AGENT_DIR/auth.json" || missing="$missing
- ChatGPT, for the GPT models and voice: /login openai-codex in Pi"
  gh auth status >/dev/null 2>&1 || missing="$missing
- GitHub: gh auth login in a terminal"
  grep -qs 'knowledge-base\|kb.mustier.ai' "$PI_AGENT_DIR/mcp-auth.json" || missing="$missing
- the knowledge base: pi mcp login knowledge-base in a terminal"
  [ -e "$HOME/.local/share/amp/secrets.json" ] || missing="$missing
- Amp: amp login in a terminal, once vibes update has finished"
  grep -q '(Connected).*Tailscale' <<<"$(scutil --nc list)" || missing="$missing
- Tailscale: in its app, which then asks them to switch on its extension. Its command line hangs until then, so don't run it"
  [ -d "$HOME/Library/Application Support/gogcli" ] && [ -e "$HOME/Library/Application Support/gogcli/credentials.json" ] || missing="$missing
- Google Workspace (gog): needs their own OAuth client, so ask which Google account to use"
  echo "Claude is signed in. Checked just now, so don't check again; not signed in yet:${missing:- nothing}"
  echo "Ask which other services (step 8 of /onboard) they use. Apart from anything above that failed, nothing else is left to check or set up before you answer."
}
# For Pi, above: appears when every job has finished, or one has failed.
settled() {
  local name failed="" pending=1
  while [ -n "$pending" ] && [ -z "$failed" ]; do
    sleep 1
    pending=""
    for name in $JOBS; do
      if [ -e "$STATE/$name.failed" ]; then failed="$failed $name"; elif [ ! -e "$STATE/$name.ok" ]; then pending="$pending $name"; fi
    done
  done
  {
    [ -z "$failed" ] && echo "Everything finished without failures."
    for name in $failed; do echo "FAILED: $name (see $LOGS/bootstrap-$name.log)"; done
    [ -z "$pending" ] || echo "Still running:$pending. Each writes $STATE/<job>.ok or .failed when it ends."
  } >"$STATE/settled.part"
  mv "$STATE/settled.part" "$STATE/settled"
}

cd "$HOME"
if claude_signed_in; then
  echo "Pi starts now and finishes setting up this Mac (/onboard)."
  # Name Vibes' default model, in case this Mac's settings choose another provider.
  model="$(node -p 'const s = require(process.argv[1]); `${s.defaultProvider}/${s.defaultModel}`' "$VIBES/settings.template.json")"
  settled >/dev/null 2>&1 </dev/null &
  exec pi --model "$model" "/onboard A setup script ($REPO/bootstrap.sh) did most of this on a new Mac just now and checked it as it went:
$(state)
$(sign_ins)" </dev/tty
fi
cat <<'MSG'
Pi starts now. Run /login and sign in to Claude or ChatGPT, then ask Pi to finish
setting up this Mac (/onboard).
MSG
exec pi </dev/tty
