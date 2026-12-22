# bootstrap

`bootstrap.sh` sets up a Mac for Pi with Vibes and Thomas's apps and preferences, with no sign-in. Read `README.md` for what it installs.

- This repo is public. Nothing private goes here: no secrets, account names, private repositories, scheduled jobs or notes. Connectors other than the knowledge base vary by Mac and are added there, not here.
- Keep it small. Add an app or setting only when every Mac Thomas sets up should get it; a tool only some tasks need is installed by Pi when needed, and anything most Vibes users need belongs in Vibes.
- `config/vibes.json` is linked into `~/.pi/agent/vibes.json` on each Mac, so changing a Vibes feature there changes this file. Commit those changes.
- The README's "What only you can do" list must stay true: only list a step Pi cannot do itself once UI Harness has its permissions. Prove a change on a fresh macOS VM (`tart clone ghcr.io/cirruslabs/macos-tahoe-vanilla:latest`) or in the GitHub workflow.
- Commit to `main` as `6326440+tmustier@users.noreply.github.com` and push. Add commits; don't amend or force-push ones already pushed, because GitHub keeps serving the old versions. `.githooks/pre-push` refuses that, private repository names and real email addresses; if it stops a push, fix the commit rather than skipping the check. `bootstrap.sh` switches it on; in another clone, run `git config core.hooksPath .githooks`.
