#!/bin/zsh
# Install the standalone build into /Applications and relaunch it.
# Quits the running app, waits for its reader to release port 8767 so the new
# instance can start its own, then copies the bundle and opens it.
set -eu
cd -- "${0:A:h}/.."
app=".data/standalone/Speechify.app"
[[ -d "$app" ]] || { echo "Build first: make macos" >&2; exit 1; }
pkill -f "Speechify.app/Contents/MacOS/SpeechifyDesktop" || true
for _ in {1..20}; do pgrep -f "Speechify.app/Contents/MacOS/SpeechifyDesktop" >/dev/null || break; sleep 0.5; done
for _ in {1..30}; do lsof -nP -iTCP:8767 -sTCP:LISTEN >/dev/null 2>&1 || break; sleep 0.5; done
rm -rf /Applications/Speechify.app
ditto "$app" /Applications/Speechify.app
codesign --verify --deep --strict /Applications/Speechify.app
open /Applications/Speechify.app
sleep 10
pgrep -fl "Speechify.app/Contents/MacOS/SpeechifyDesktop" || { echo "App is not running" >&2; exit 1; }
key="$HOME/Library/Application Support/Speechify/backend.key"
if [[ -r "$key" ]]; then
  curl -s -m 5 http://127.0.0.1:8767/v1/health -H "Authorization: Bearer $(cat "$key")" || echo "reader not answering yet"
  echo
fi
