#!/bin/zsh
set -eu
cd -- "${0:A:h}/.."
installed="/Applications/Speechify.app"
if [[ -x "$installed/Contents/MacOS/SpeechifyDesktop" ]] &&
   /usr/libexec/PlistBuddy -c 'Print NSServices:0:NSMessage' "$installed/Contents/Info.plist" 2>/dev/null | grep -qx readSelection; then
    exec open "$installed"
fi
if [[ ! -d .data/standalone/Speechify.app ]]; then
    ./scripts/build-macos.command
fi
exec open .data/standalone/Speechify.app
