import AppKit
import DesktopCore
@preconcurrency import ApplicationServices
import Carbon
import OSLog

/// Writes to the unified log and to diagnostics.log in app data, which is readable without log access.
struct SelectionLog {
  private let log = Logger(subsystem: "local.speechify.desktop", category: "Selection")
  func notice(_ message: String) { log.notice("\(message)"); Self.append("NOTICE " + message) }
  func error(_ message: String) { log.error("\(message)"); Self.append("ERROR  " + message) }
  static func append(_ line: String) {
    let url = Workspace.applicationSupport.appendingPathComponent("diagnostics.log")
    let stamp = ISO8601DateFormatter().string(from: Date())
    let data = Data((stamp + " " + line + "\n").utf8)
    if let handle = try? FileHandle(forWritingTo: url) {
      if (try? handle.seekToEnd()) ?? 0 > 200_000 { try? handle.truncate(atOffset: 0) }
      handle.write(data)
      try? handle.close()
    } else {
      try? data.write(to: url, options: .atomic)
    }
  }
}
let selectionLog = SelectionLog()

/// Carbon delivers just the registered chord, including when another app has focus.
@MainActor
final class SelectionShortcut {
  static let label = "⌃⌥R"
  private let action: () -> Void
  private var handler: EventHandlerRef?
  private var hotKey: EventHotKeyRef?
  private static let signature: OSType = 0x53705264 // SpRd

  init(action: @escaping () -> Void) { self.action = action }

  func register() -> Bool {
    var type = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyReleased))
    let installed = InstallEventHandler(GetApplicationEventTarget(), { _, event, context in
      guard let event, let context else { return OSStatus(eventNotHandledErr) }
      var id = EventHotKeyID()
      guard GetEventParameter(event, EventParamName(kEventParamDirectObject),
        EventParamType(typeEventHotKeyID), nil, MemoryLayout<EventHotKeyID>.size, nil, &id) == noErr,
        id.signature == SelectionShortcut.signature, id.id == 1 else { return OSStatus(eventNotHandledErr) }
      let shortcut = Unmanaged<SelectionShortcut>.fromOpaque(context).takeUnretainedValue()
      MainActor.assumeIsolated { shortcut.action() }
      return noErr
    }, 1, &type, Unmanaged.passUnretained(self).toOpaque(), &handler)
    guard installed == noErr else { return false }
    let id = EventHotKeyID(signature: Self.signature, id: 1)
    var result = RegisterEventHotKey(UInt32(kVK_ANSI_R), UInt32(controlKey | optionKey), id,
      GetApplicationEventTarget(), OptionBits(kEventHotKeyExclusive), &hotKey)
    if result != noErr {
      selectionLog.notice("Exclusive ⌃⌥R registration failed (\(result)); retrying shared")
      result = RegisterEventHotKey(UInt32(kVK_ANSI_R), UInt32(controlKey | optionKey), id,
        GetApplicationEventTarget(), OptionBits(kEventHotKeyNoOptions), &hotKey)
    }
    if result != noErr { unregister() }
    selectionLog.notice("⌃⌥R registered: \(result == noErr)")
    return result == noErr
  }

  func unregister() {
    if let hotKey { UnregisterEventHotKey(hotKey); self.hotKey = nil }
    if let handler { RemoveEventHandler(handler); self.handler = nil }
  }
}

enum SelectionError: LocalizedError {
  case accessibility(promptedBySystem: Bool)
  var errorDescription: String? {
    "Speechify needs Accessibility access to read what you selected. Allow it in System Settings → Privacy & Security → Accessibility, then press Control–Option–R again."
  }
}

@MainActor
enum FrontmostSelection {
  private static var promptedForAccessibility = false

  static func read() async throws -> (String, ReadingSource) {
    let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: !promptedForAccessibility] as CFDictionary
    let trusted = AXIsProcessTrustedWithOptions(options)
    selectionLog.notice("⌃⌥R pressed; accessibility trusted: \(trusted); frontmost: \(NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? "none")")
    guard trusted else {
      let first = !promptedForAccessibility
      promptedForAccessibility = true
      throw SelectionError.accessibility(promptedBySystem: first)
    }
    guard let app = NSWorkspace.shared.frontmostApplication else {
      throw DesktopError.message("Switch to your document and highlight a passage first.")
    }
    let target = AXUIElementCreateApplication(app.processIdentifier)
    var source = documentSource(for: app)
    var focus: CFTypeRef?
    if AXUIElementCopyAttributeValue(target, kAXFocusedUIElementAttribute as CFString, &focus) == .success,
      let focus, CFGetTypeID(focus) == AXUIElementGetTypeID() {
      var selected: CFTypeRef?
      let element = focus as! AXUIElement
      let status = AXUIElementCopyAttributeValue(element, kAXSelectedTextAttribute as CFString, &selected)
      selectionLog.notice("Focused element selected-text status \(status.rawValue), length \((selected as? String)?.count ?? -1)")
      if status == .success, let text = selected as? String, !text.isEmpty {
        var value: CFTypeRef?
        var range = CFRange()
        if AXUIElementCopyAttributeValue(element, kAXSelectedTextRangeAttribute as CFString, &value) == .success,
          let value, CFGetTypeID(value) == AXValueGetTypeID(), AXValueGetValue(value as! AXValue, .cfRange, &range),
          range.location >= 0, range.length == text.utf16.count {
          source.element = element
          source.selection = range
        }
        return (text, source)
      }
    }
    // WPS Writer's custom editing surface can omit AXSelectedText. Target its process
    // so a quick app switch cannot deliver a Copy command to a different app.
    guard app.bundleIdentifier?.hasPrefix("com.kingsoft.wpsoffice.") == true else {
      selectionLog.notice("No selection exposed and app is not WPS")
      throw DesktopError.message("Highlight some text first. If this app doesn’t expose its selection, use Read Copied Text.")
    }
    selectionLog.notice("Falling back to copying from WPS")
    return (try await copyFromWPS(app), source)
  }

  static func documentSource() -> ReadingSource? {
    guard AXIsProcessTrusted(), let app = NSWorkspace.shared.frontmostApplication,
      app.bundleIdentifier?.hasPrefix("com.kingsoft.wpsoffice.") == true else { return nil }
    return documentSource(for: app)
  }

  private static func documentSource(for app: NSRunningApplication) -> ReadingSource {
    let target = AXUIElementCreateApplication(app.processIdentifier)
    var source = ReadingSource(app: app)
    var window: CFTypeRef?
    if AXUIElementCopyAttributeValue(target, kAXFocusedWindowAttribute as CFString, &window) == .success,
      let window, CFGetTypeID(window) == AXUIElementGetTypeID() {
      var title: CFTypeRef?
      AXUIElementCopyAttributeValue(window as! AXUIElement, kAXTitleAttribute as CFString, &title)
      source.windowElement = (window as! AXUIElement)
      source.windowTitle = title as? String
    }
    return source
  }

  private static func copyFromWPS(_ app: NSRunningApplication) async throws -> String {
    let board = NSPasteboard.general
    let originalCount = board.changeCount
    let original = try (board.pasteboardItems ?? []).map { item in
      let copy = NSPasteboardItem()
      for type in item.types {
        guard let data = item.data(forType: type), copy.setData(data, forType: type) else {
          throw DesktopError.message("The current clipboard couldn’t be preserved. Copy the paragraph and choose Read Copied Text.")
        }
      }
      return copy
    }
    guard app.isActive, board.changeCount == originalCount,
      let source = CGEventSource(stateID: .privateState),
      let down = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(kVK_ANSI_C), keyDown: true),
      let up = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(kVK_ANSI_C), keyDown: false)
    else { throw DesktopError.message("Return to WPS and try the shortcut again.") }
    for event in [down, up] {
      event.flags = .maskCommand
      event.postToPid(app.processIdentifier)
    }
    for _ in 0..<75 {
      try await Task.sleep(for: .milliseconds(20))
      guard app.isActive else { throw DesktopError.message("Keep WPS in front while starting the reader.") }
      let copiedCount = board.changeCount
      guard copiedCount != originalCount else { continue }
      let text = board.string(forType: .string)
      if board.changeCount == copiedCount {
        board.clearContents()
        if !original.isEmpty { board.writeObjects(original) }
      }
      selectionLog.notice("WPS copy produced \(text?.count ?? -1) characters")
      guard let text, !text.isEmpty else { break }
      return text
    }
    selectionLog.notice("WPS copy produced nothing within 1.5 s")
    throw DesktopError.message("Highlight a paragraph in WPS, then press Control–Option–R.")
  }
}
