# iPhone app

`ios/` is the Kindle-only iPhone companion, designed from the canvas
(https://claude.ai/artifact/LWf2pgTHg5qCaeMrEnTUsF, "Speechify for iPhone").
Version 1 does one thing: your Kindle books, read aloud, with the place kept and
the phone usable or locked while it reads. Documents, web pages and pasted text are
parked for later.

## Screens

- **Books**: Continue card, the Kindle library grid, a voice chip and settings.
  First open shows one explanation and "Sign in to Amazon"; Kindle for Web opens
  inside the app and the password goes to Amazon only.
- **Reading view**: Kindle for Web's own page with the sentence being read washed
  over it, a location line and the 52 pt pill player. Tapping a sentence reads from it.
- **Player**: the passage on paper (design A). Previous sentence faded, current
  sentence washed, the spoken word inverted when the voice supplies word timings,
  next sentence waiting. −10 s, pause, +10 s, speed, "Stop after this page", AirPlay.
- **Voice and speed sheet**, **Settings** (sleep timer, skip, theme, text size,
  auto page turn, Kindle account, storage with attribution).
- **Lock Screen / Control Centre** through Now Playing; **Dynamic Island / Lock
  Screen Live Activity** from the `SpeechifyPhoneWidgets` extension.

## How it works

- `Kindle/KindleReader.swift` hosts `read.amazon.com` in a `WKWebView`, snapshots
  the page, recognises it with Vision (`KindlePage.swift`, the same code as the Mac),
  reads it in sentence-sized parts (`TextChunks.swift`, the Mac splitter) and turns
  the page when the voice finishes: next button, arrow key, synthetic swipe, right
  margin, then reveal Kindle's controls and retry. The library grid comes from the
  library page's DOM (covers, titles, ASINs).
- `Speech/Playback.swift` is the Mac's gapless player on `AVAudioEngine`, fed by a
  `SpeechEngine` that returns PCM and optional word timings. The word mark is only
  shown when the engine returns model timings; otherwise the sentence is marked.
- `Speech/PocketEngine.swift` runs Kyutai Pocket TTS through FluidAudio's Core ML
  port (`FluidAudio` Swift package, Apache 2.0; model weights CC BY 4.0). Voices
  `azelma` (default) and `alba`. The English pack is downloaded once into
  `Application Support/Speechify/Voice` with the int8 transformer, about 550 MB.
  FluidAudio returns no word timings.
- Background audio (`UIBackgroundModes: audio`), `MPNowPlayingInfoCenter` and
  `MPRemoteCommandCenter` in `System/NowPlaying.swift`; ActivityKit in
  `System/LiveActivity.swift` with the attributes and `PlaybackIntent` shared with
  the widget extension through `ios/Shared/`.
- Launch with `--sample` to see every screen with a sample passage and book, without
  signing in or downloading the voice.

## Building and testing

```bash
make ios          # Debug build for the iPhone 17 Pro simulator into .data/ios-build
make ios-check    # unit tests through scripts/ios-test.command
```

Xcode's test manager cannot attach to simulators on this machine (the test host
stays suspended at `_dyld_start`), so `scripts/ios-test.command` builds for testing,
installs the app on an iOS 18 simulator and injects the XCTest bundle with
`libXCTestBundleInject`. Signing is disabled for simulator builds; device builds use
the automatic team in the project.

## Known gaps

- Word-level highlight needs an engine with model timings. The Mac gets them from
  Pocket TTS Timestamped (attention heads); its Rust port is the path to the same on
  iPhone, which would also bring the download back to the Mac's 209 MB weights.
- Page turning on Kindle for Web's phone layout is attempted several ways and
  verified by watching the screen change; it has not been exercised on a real book
  from this build yet.
- No app icon yet.
