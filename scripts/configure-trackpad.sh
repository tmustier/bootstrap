#!/bin/bash
# Pointer and trackpad: speed 3, light click, force click on, tap to click off.
set -euo pipefail
for host in "" "-currentHost"; do
  defaults $host write NSGlobalDomain com.apple.trackpad.scaling -float 3
  defaults $host write NSGlobalDomain com.apple.mouse.scaling -float 3
  defaults $host write NSGlobalDomain com.apple.trackpad.forceClick -bool true
done
for domain in com.apple.AppleMultitouchTrackpad com.apple.driver.AppleBluetoothMultitouch.trackpad; do
  defaults write "$domain" FirstClickThreshold -int 1
  defaults write "$domain" SecondClickThreshold -int 1
  defaults write "$domain" Clicking -bool false
done
echo "  pointer and trackpad set"

# macOS can keep a slower live acceleration until it is set again at login.
label=com.thomasmustier.pointer-acceleration
plist="$HOME/Library/LaunchAgents/$label.plist"
[ -f "$plist" ] && exit 0
mkdir -p "$(dirname "$plist")"
cat > "$plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key>
  <string>$label</string>
  <key>ProgramArguments</key>
  <array>
    <string>/usr/bin/hidutil</string>
    <string>property</string>
    <string>--set</string>
    <string>{"HIDMouseAcceleration":196608,"HIDTrackpadAcceleration":196608}</string>
  </array>
  <key>RunAtLoad</key>
  <true/>
</dict>
</plist>
EOF
launchctl bootstrap "gui/$(id -u)" "$plist" >/dev/null 2>&1 || true
echo "  pointer acceleration login job"
