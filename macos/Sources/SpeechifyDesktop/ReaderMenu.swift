import AppKit
import ApplicationServices
import SwiftUI

struct ReaderMenu: View {
  @ObservedObject var delegate: AppDelegate
  @EnvironmentObject private var model: AppModel
  @EnvironmentObject private var playback: Playback
  @Environment(\.openWindow) private var openWindow

  var body: some View {
    Text(model.operation ?? model.readerStatus)
    Button("Open Speechify") {
      openWindow(id: "main")
      NSApp.activate(ignoringOtherApps: true)
    }
    SettingsLink { Text("Settings…") }
    Divider()
    Text(delegate.shortcutRegistered ? "Read highlighted text    \(SelectionShortcut.label)" : "\(SelectionShortcut.label) is taken by another app")
    Text(AXIsProcessTrusted() ? "Accessibility: allowed" : "Accessibility: not allowed")
    Button("Read Copied Text") { delegate.readCopiedText() }
    Button("Stop Playback") { playback.stop() }.disabled(!playback.hasSession)
    Button("Enable On-Page Highlights…") { delegate.enablePageHighlights() }
    Divider()
    if model.ownsService {
      Button("Stop reader") {
        playback.stop()
        Task { await model.stopReader() }
      }
      .disabled(model.working)
    } else {
      Button("Start reader") { Task { await model.startReader() } }
        .disabled(model.online || model.working || !model.modelsReady)
    }
    Divider()
    Button("Quit Speechify") { NSApp.terminate(nil) }
      .keyboardShortcut("q")
      .disabled(model.operation != nil || model.maintenance)
  }
}
