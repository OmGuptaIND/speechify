import AppKit
import DesktopCore
import SwiftUI

struct SpeechifyApp: App {
  @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
  @StateObject private var model = AppModel()
  @StateObject private var playback = Playback()
  @StateObject private var preview = PreviewPlayer()

  var body: some Scene {
    Window("Speechify", id: "main") {
      ContentView()
        .environmentObject(model)
        .environmentObject(playback)
        .environmentObject(preview)
        .frame(minWidth: 860, minHeight: 600)
        .preferredColorScheme(model.preferences.appearance.scheme)
        .tint(.accent)
        .onAppear {
          playback.port = model.port
          playback.voice = model.preferences.voice
          playback.rate = model.preferences.rate
          delegate.model = model
          delegate.playback = playback
          delegate.preview = preview
          if delegate.badge == nil { delegate.badge = SpeakingBadgeController(model: model, playback: playback) }
          if !delegate.started {
            delegate.started = true
            model.launch()
          }
        }
    }
    .defaultSize(width: 1040, height: 720)
    .commands {
      CommandGroup(replacing: .newItem) {}
      CommandMenu("Reader") {
        Button("Start") { Task { await model.startReader() } }
          .disabled(model.online || model.working)
        Button("Stop") {
          playback.stop()
          Task { await model.stopReader() }
        }
        .disabled(!model.ownsService || model.working)
        Button("Manage here") {
          playback.stop()
          Task { await model.manageExistingReader() }
        }
        .disabled(!model.online || model.ownsService || model.working)
        Divider()
        Button(playback.playing ? "Pause" : "Play") { model.togglePlayback(playback) }
          .keyboardShortcut(playback.hasSession ? KeyboardShortcut(.space, modifiers: []) : nil)
          .disabled(!model.online || (!playback.hasSession && playback.text.isEmpty))
        Button("Previous part") { playback.move(-1) }
          .keyboardShortcut(.leftArrow, modifiers: .command)
          .disabled(!playback.hasSession || playback.index == 0)
        Button("Next part") { playback.move(1) }
          .keyboardShortcut(.rightArrow, modifiers: .command)
          .disabled(!playback.hasSession || playback.index + 1 >= playback.chunks.count)
        Button("Stop playback") { playback.stop() }
          .keyboardShortcut(".", modifiers: .command)
          .disabled(!playback.hasSession)
        Divider()
        Button("Open log") {
          model.reveal(model.workspace.data.appendingPathComponent("desktop-service.log"))
        }
      }
      CommandGroup(after: .sidebar) {
        Divider()
        ForEach(Array(Destination.allCases.enumerated()), id: \.element) { index, destination in
          Button(destination.rawValue) { model.destination = destination }
            .keyboardShortcut(KeyEquivalent(Character(String(index + 1))), modifiers: .command)
            .disabled(model.showSetup)
        }
        Divider()
        Button(model.kindleReadingMode ? "Exit Reading Mode" : "Reading Mode") { model.kindleReadingMode.toggle() }
          .keyboardShortcut("r", modifiers: [.command, .shift])
          .disabled(model.showSetup || model.destination != .kindle)
        Picker("Appearance", selection: Binding(get: { model.preferences.appearance }, set: { model.preferences.appearance = $0; model.save() })) {
          ForEach(Appearance.allCases) { Text($0.label).tag($0) }
        }
      }
      CommandGroup(replacing: .help) {
        Button("Chrome Setup") {
          model.showSetup = false
          model.destination = .browser
        }
        Button("Set Up Again…") { model.showSetup = true }.disabled(model.working)
      }
    }
    Settings {
      SettingsView().environmentObject(model).environmentObject(playback).preferredColorScheme(model.preferences.appearance.scheme)
    }
    MenuBarExtra("Speechify", systemImage: "headphones") {
      ReaderMenu(delegate: delegate).environmentObject(model).environmentObject(playback)
    }
  }
}

@main
enum SpeechifyEntry {
  @MainActor
  static func main() async {
    if CommandLine.arguments.contains("--check-installation") {
      let model = AppModel()
      await model.checkInstallation()
    } else {
      SpeechifyApp.main()
    }
  }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, ObservableObject {
  weak var model: AppModel?
  weak var playback: Playback?
  weak var preview: PreviewPlayer?
  var badge: SpeakingBadgeController?
  private lazy var shortcut = SelectionShortcut { [weak self] in self?.readHighlightedText() }
  @Published private(set) var shortcutRegistered = false
  private var capturing = false

  func applicationDidFinishLaunching(_ notification: Notification) {
    NSApp.servicesProvider = self
    NSUpdateDynamicServices()
    shortcutRegistered = shortcut.register()
  }

  func applicationWillTerminate(_ notification: Notification) { shortcut.unregister() }

  func readHighlightedText() {
    guard !capturing else { return }
    capturing = true
    badge?.beginRequest()
    Task {
      defer { capturing = false }
      do {
        let (text, source) = try await FrontmostSelection.read()
        try await read(text, source: source)
        badge?.endRequest()
      } catch {
        badge?.endRequest()
        showReadError(error)
      }
    }
  }

  @objc func readSelection(_ pasteboard: NSPasteboard, userData: String?, error: AutoreleasingUnsafeMutablePointer<NSString?>) {
    guard let text = pasteboard.string(forType: .string) else {
      error.pointee = "Select a passage first."
      return
    }
    let source = FrontmostSelection.documentSource()
    Task {
      do { try await read(text, source: source) } catch { showReadError(error) }
    }
  }

  func readCopiedText() {
    let text = NSPasteboard.general.string(forType: .string) ?? ""
    let source = FrontmostSelection.documentSource()
    badge?.beginRequest()
    Task {
      do { try await read(text, source: source) } catch { showReadError(error) }
      badge?.endRequest()
    }
  }

  private func read(_ text: String, source: ReadingSource?) async throws {
    selectionLog.notice("Reading \(text.count) characters from \(source?.app.bundleIdentifier ?? "clipboard")")
    guard let model, let playback else { throw DesktopError.message("Open the Speechify window to finish startup.") }
    if !model.online { await model.startReader() }
    guard model.online else { throw DesktopError.message(model.error ?? "Start the reader in Speechify and try again.") }
    preview?.stop()
    playback.port = model.port
    playback.rate = model.preferences.rate
    try playback.readSelection(text, from: source, key: model.workspace.connectionKey(), voice: model.preferences.voice)
  }

  private func showReadError(_ error: Error) {
    selectionLog.error("Read failed: \(error.localizedDescription)")
    // macOS already asked on the first attempt; a second alert on top of it only confuses.
    if case SelectionError.accessibility(let promptedBySystem) = error, promptedBySystem { return }
    let alert = NSAlert()
    alert.messageText = "Couldn’t read this selection"
    alert.informativeText = error.localizedDescription
    if case SelectionError.accessibility = error {
      alert.addButton(withTitle: "Open System Settings")
      alert.addButton(withTitle: "Cancel")
      NSApp.activate(ignoringOtherApps: true)
      if alert.runModal() == .alertFirstButtonReturn,
        let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")
      {
        NSWorkspace.shared.open(url)
      }
      return
    }
    NSApp.activate(ignoringOtherApps: true)
    alert.runModal()
  }

  func enablePageHighlights() {
    if !CGPreflightScreenCaptureAccess() {
      _ = CGRequestScreenCaptureAccess()
      if !CGPreflightScreenCaptureAccess(), let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
        NSWorkspace.shared.open(url)
      }
    }
  }
  var started = false
  func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
    if model?.operation != nil || model?.maintenance == true {
      model?.fail("Setup is still running", "Wait for it to finish, then quit.")
      return .terminateCancel
    }
    playback?.stop()
    model?.shutdown()
    return .terminateNow
  }
  // Closing the interface must not stop browser speech or the Listen session.
  // Explicit Quit still goes through applicationShouldTerminate and stops our reader.
  func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
}
