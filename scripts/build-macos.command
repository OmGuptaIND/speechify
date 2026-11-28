#!/bin/zsh
set -eu
cd -- "${0:A:h}/.."

# The 0.3 release contains the matched Pocket TTS runtime and Kindle extension.
# Reuse either the installed release or an explicitly supplied release bundle.
components="$PWD/.data/pocket-release-components"
if [[ ! -d "$components" || -n "${SPEECHIFY_BASE_APP:-}" ]]; then
  base_app="${SPEECHIFY_BASE_APP:-/Applications/Speechify.app}"
  resources="$base_app/Contents/Resources"
  if [[ "$(/usr/libexec/PlistBuddy -c 'Print CFBundleIdentifier' "$base_app/Contents/Info.plist")" != local.speechify.desktop ]] ||
     [[ ! -x "$base_app/Contents/Helpers/Reader.app/Contents/MacOS/SpeechifyService" ]] ||
     ! /usr/bin/grep -q 'Pocket TTS' "$resources/ABOUT.txt" ||
     ! /usr/bin/grep -q '/v1/kindle/recognize' "$resources/BrowserExtension/panel.js"; then
    echo 'Set SPEECHIFY_BASE_APP to a Speechify release containing Pocket TTS and Kindle support.' >&2
    exit 1
  fi
  codesign --verify --deep --strict "$base_app"
  mkdir -p .data
  imported=$(mktemp -d "$PWD/.data/.components-XXXXXXXX")
  ditto "$resources" "$imported/Resources"
  ditto "$base_app/Contents/Helpers" "$imported/Helpers"
  if [[ -d "$components" ]]; then
    # A caller can build against another supplied release without changing the default cache.
    components="$imported"
  else
    mv "$imported" "$components"
    imported=''
  fi
fi
swift build --package-path macos --scratch-path .data/swift-build -c release
bin_dir=$(swift build --package-path macos --scratch-path .data/swift-build -c release --show-bin-path)
mkdir -p .data/standalone
staging=$(mktemp -d "$PWD/.data/standalone/.build-XXXXXXXX")
trap 'rm -rf -- "$staging"; if [[ -n "${imported:-}" ]]; then rm -rf -- "$imported"; fi' EXIT
app="$staging/Speechify.app"
mkdir -p "$app/Contents/MacOS"
ditto "$components/Resources" "$app/Contents/Resources"
ditto "$components/Helpers" "$app/Contents/Helpers"
cp "$bin_dir/SpeechifyDesktop" "$app/Contents/MacOS/SpeechifyDesktop"
cp macos/Info.plist "$app/Contents/Info.plist"
# App icon: rendered from scripts/app-icon.swift so the bundle never depends on a cached icon.
icon_dir="$staging/icon"
mkdir -p "$icon_dir/Speechify.iconset"
swiftc -O -o "$icon_dir/app-icon" scripts/app-icon.swift
"$icon_dir/app-icon" "$icon_dir/icon-1024.png"
for size in 16 32 128 256 512; do
  sips -z "$size" "$size" "$icon_dir/icon-1024.png" --out "$icon_dir/Speechify.iconset/icon_${size}x${size}.png" >/dev/null
  double=$((size * 2))
  sips -z "$double" "$double" "$icon_dir/icon-1024.png" --out "$icon_dir/Speechify.iconset/icon_${size}x${size}@2x.png" >/dev/null
done
iconutil -c icns "$icon_dir/Speechify.iconset" -o "$app/Contents/Resources/Speechify.icns"
identity="${SPEECHIFY_CODESIGN_IDENTITY:-}"
if [[ -z "$identity" ]]; then
  identity=$(security find-identity -v -p codesigning 2>/dev/null | awk -F'"' '/Apple Development|Developer ID Application/ {print $2; exit}')
fi
codesign --force --sign "${identity:--}" "$app"
codesign --verify --deep --strict "$app"
destination="$PWD/.data/standalone/Speechify.app"
if [[ -e "$destination" ]]; then mv "$destination" "$staging/previous.app"; fi
if ! mv "$app" "$destination"; then
  if [[ -d "$staging/previous.app" ]]; then mv "$staging/previous.app" "$destination"; fi
  exit 1
fi
echo "$destination"
