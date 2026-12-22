# bootstrap

Sets up a Mac for [Pi](https://github.com/earendil-works/pi) with [Vibes](https://github.com/tmustier/vibes), plus Thomas's apps and preferences. Open Terminal and run:

```bash
/bin/bash -c "$(curl -fsSL https://raw.githubusercontent.com/tmustier/bootstrap/main/bootstrap.sh)"
```

**Not Thomas?** This sets up his apps and settings, uses his name and email for git, and tells Pi that you are him. Fork it first, then change `tmustier/bootstrap` in the command above and in `bootstrap.sh`, the git name and email in `bootstrap.sh`, and [`config/AGENTS.md`](config/AGENTS.md).

It asks for the Mac password once, then installs and configures everything below and starts Pi. Everything installs at once in the background, each job waiting only for the ones it needs, so Pi starts within minutes. Logs are in `~/Library/Logs`: `bootstrap-<job>.log` for each job, `bootstrap-timings.log` for when each finished, and `pi-update.log` for the Vibes update. Nothing in it needs a GitHub account or any other sign-in. Rerunning it is safe, and so is running it on a Mac that is already in use: apps that are already there stay as they are, apps you added to the Dock stay in it, after these, and Pi connects a Chrome that has been used before.

## What only you can do

1. **Mac password**, once, at the start.
2. **Accessibility** for the terminal running bootstrap. Bootstrap asks macOS for it straight after the password: choose **Open System Settings** and switch the terminal on, while the rest installs. Until it's on, nothing can click or type for Pi.
3. **Mac password or Touch ID** when System Settings asks, as bootstrap then switches on Screen Recording and Full Disk Access for the terminal itself. If a company blocks any of these permissions, type `skip` when bootstrap waits for them: Pi then can't see or click on your screen.
4. **Claude sign-in**, in the browser page bootstrap opens once those permissions are on, while the rest installs. If Claude Code is already signed in, bootstrap shows the account and asks whether to use it.

Pi then starts on its own (`/onboard`), lists the sign-ins left for you, and reports back when the last installs finish.

## What it sets up

| What | Where it comes from |
|---|---|
| Homebrew | its GitHub repository, put where its installer would |
| Apple's command line tools | Apple's Software Update. Bootstrap checks Apple's signature and unpacks them itself so they work within about 2 minutes; Apple's own installer, which is slower, runs over them at the end. Until they are in, bootstrap uses GitHub Desktop's build of git, checked against a fixed checksum |
| Vibes' personal instructions file | [`config/AGENTS.md`](config/AGENTS.md), copied to `~/.pi/agent/AGENTS.md` if there is none |
| Chrome connected to Pi: on a Mac where Chrome has never opened, its welcome screens are skipped and remote debugging is allowed | [`scripts/connect-chrome.mjs`](scripts/connect-chrome.mjs) |
| `gog` (Google Workspace), its sign-ins kept in an encrypted file; not signed in | Homebrew |
| Chrome, ChatGPT, Ghostty, Granola, Linear, Notion, Slack, Tailscale, WhatsApp; the Codex command line | [`Brewfile`](Brewfile) |
| Rex and Amp | their own update feeds |
| Opening apps without the "downloaded from the Internet" question: each app and tool above that passes Apple's notarization check has its download flag cleared, so Pi and scripts can open it unattended | `codesign` and `xattr` in [`bootstrap.sh`](bootstrap.sh) |
| Screen Recording and Full Disk Access for the terminal, switched on in System Settings once it has Accessibility | [`scripts/macos-access.js`](scripts/macos-access.js) |
| Tailscale's first-launch boxes: its VPN configuration is allowed (it does nothing until you sign in) and the network-extension box is closed, so neither blocks Pi. When you first sign in to Tailscale, switch its extension on in System Settings → General → Login Items & Extensions: macOS ignores scripted clicks there | [`scripts/macos-access.js`](scripts/macos-access.js) |
| Antigravity's command line (`agy`) | Google's installer; it updates itself |
| Node (the version Vibes uses), the Pi version Vibes pins, Claude Code (`claude`) and Vibes, then `vibes update`: UI Harness, Vibes' tools and nightly updates | npm and GitHub |
| Vibes feature choices | [`config/vibes.json`](config/vibes.json), linked to `~/.pi/agent/vibes.json` |
| The knowledge-base connector (`kb.mustier.ai`) | [`config/mcp.json`](config/mcp.json), added to `~/.pi/agent/mcp.json` |
| Shell defaults: PATH, case-insensitive completion, and Node trusting the certificates this Mac trusts, as company networks need | [`config/zshrc`](config/zshrc) |
| Ghostty and Rex settings | [`config/`](config) |
| Trackpad feel and the Dock, which keeps any apps you added | [`scripts/`](scripts), [`config/dock.json`](config/dock.json) |

Other apps, tools and connectors differ by Mac: ask Pi to add them.

## Versions

Apps install at their latest version and update themselves. Pi and Node follow the versions Vibes pins and tests. A [weekly run on a fresh Mac](.github/workflows/test.yml) catches upstream changes, such as a renamed app, before they reach a real setup.
