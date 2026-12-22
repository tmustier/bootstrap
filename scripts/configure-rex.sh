#!/bin/bash
# Rex appearance and behaviour. Leaves window positions, sessions and Rex's server,
# Tailscale-sharing and sync settings alone, because those belong to each Mac.
set -euo pipefail
themes="$1"
domain=com.superlogical.rex

set_pref() {  # key type value; defaults reads a bool back as 1 or 0
  local want="$3"
  [ "$2" = bool ] && { [ "$3" = true ] && want=1 || want=0; }
  if [ "$(defaults read "$domain" "$1" 2>/dev/null)" = "$want" ]; then return 0; fi
  defaults write "$domain" "$1" "-$2" "$3"
  echo "  Rex: $1 = $3"
}
set_pref Workspace.tabStyle string vertical
set_pref Workspace.sidebarPosition string left
set_pref Workspace.tabIconTintMode string off
set_pref Workspace.terminalOptionKeyBehavior string leftActsAsAlt
set_pref Workspace.inactivePaneFadeMode string both
set_pref Workspace.usesStandardInactiveWindowPaneStyles bool true
set_pref Workspace.activityGrouping string priority
set_pref Workspace.lightThemeID string merino-light

# The custom dark theme. Rex stores its custom themes as JSON in a data value.
theme_id="$(/usr/bin/python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))[0]["id"])' "$themes")"
hex="$(/usr/bin/python3 -c 'import json,sys; print(json.dumps(json.load(open(sys.argv[1])), separators=(",", ":"), ensure_ascii=False).encode().hex())' "$themes")"
current="$(defaults export "$domain" - 2>/dev/null | /usr/bin/python3 -c 'import plistlib,sys
try: print(plistlib.loads(sys.stdin.buffer.read()).get("Workspace.customThemes", b"").hex())
except Exception: print("")')"
if [ "$current" != "$hex" ]; then
  defaults write "$domain" Workspace.customThemes -data "$hex"
  echo "  Rex: custom themes"
fi
set_pref Workspace.darkThemeID string "$theme_id"
