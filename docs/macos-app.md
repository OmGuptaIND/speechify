# Speechify for Mac

Speechify 0.4 combines the desktop reader, WPS selection playback, and the browser reader in one Mac app. Leave Speechify running and press **Option + R** on selected text. The headphones menu can stop playback or reopen the main window. Closing that window keeps the shortcut available.

For WPS, grant **Speechify** access under Privacy & Security → Accessibility (Device Control and Data Access on newer macOS) and Screen & System Audio Recording. The latter lets Speechify locate words within the WPS document window. The click-through yellow marker follows Pocket TTS word timings. Unmatched words are skipped. WPS playback stays on the original page.

## Building the desktop app

Run `make macos` on your Mac. The first build imports the signed Pocket TTS runtime, notices, and Kindle-capable browser extension from an installed Speechify 0.3 or later release. To use another release bundle, set `SPEECHIFY_BASE_APP` to its path. The release components are cached under `.data/pocket-release-components`. Subsequent builds compile the desktop Swift sources and assemble `.data/standalone/Speechify.app` from those local components. Run `make installer` to package that bundle.

The installed app is self-contained. Voice files, settings, browser pairing, and the browser extension’s stable unpacked path remain under `~/Library/Application Support/Speechify`. The Pocket TTS English model is shared by Azelma and Alba. The repository's older Python and browser development trees are separate from the pinned runtime and extension used for this Mac release.
