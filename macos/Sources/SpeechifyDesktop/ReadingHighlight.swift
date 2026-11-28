import AppKit
import DesktopCore
import ScreenCaptureKit
import OSLog

struct ReadingSource {
  let app: NSRunningApplication
  var element: AXUIElement?
  var selection: CFRange?
  var windowTitle: String?
  var windowElement: AXUIElement?
  var isWPS: Bool { app.bundleIdentifier?.hasPrefix("com.kingsoft.wpsoffice.") == true }

  func matchesFrame(_ frame: CGRect) -> Bool {
    guard let windowElement else { return false }
    var pos: CFTypeRef?
    var size: CFTypeRef?
    guard AXUIElementCopyAttributeValue(windowElement, kAXPositionAttribute as CFString, &pos) == .success,
      AXUIElementCopyAttributeValue(windowElement, kAXSizeAttribute as CFString, &size) == .success,
      let pos, let size, CFGetTypeID(pos) == AXValueGetTypeID(), CFGetTypeID(size) == AXValueGetTypeID() else { return false }
    var point = CGPoint.zero
    var extent = CGSize.zero
    guard AXValueGetValue(pos as! AXValue, .cgPoint, &point), AXValueGetValue(size as! AXValue, .cgSize, &extent) else { return false }
    return abs(point.x-frame.minX) < 3 && abs(point.y-frame.minY) < 3 &&
      abs(extent.width-frame.width) < 3 && abs(extent.height-frame.height) < 3
  }

  func sameWindowIsActive() -> Bool {
    guard app.isActive else { return false }
    guard let windowTitle else { return true }
    let target = AXUIElementCreateApplication(app.processIdentifier)
    var window: CFTypeRef?
    var title: CFTypeRef?
    guard AXUIElementCopyAttributeValue(target, kAXFocusedWindowAttribute as CFString, &window) == .success,
      let window, CFGetTypeID(window) == AXUIElementGetTypeID(),
      AXUIElementCopyAttributeValue(window as! AXUIElement, kAXTitleAttribute as CFString, &title) == .success
    else { return false }
    return title as? String == windowTitle
  }

  func bounds(for range: NSRange, matching word: String) -> CGRect? {
    guard let element, let selection, NSMaxRange(range) <= selection.length else { return nil }
    var absolute = CFRange(location: selection.location + range.location, length: range.length)
    guard let argument = AXValueCreate(.cfRange, &absolute) else { return nil }
    var actual: CFTypeRef?
    guard AXUIElementCopyParameterizedAttributeValue(element, kAXStringForRangeParameterizedAttribute as CFString,
      argument, &actual) == .success, actual as? String == word else { return nil }
    var value: CFTypeRef?
    guard AXUIElementCopyParameterizedAttributeValue(element, kAXBoundsForRangeParameterizedAttribute as CFString,
      argument, &value) == .success, let value, CFGetTypeID(value) == AXValueGetTypeID() else { return nil }
    var rect = CGRect.zero
    guard AXValueGetValue(value as! AXValue, .cgRect, &rect), rect.width > 0, rect.height > 0 else { return nil }
    return rect
  }
}


@MainActor
final class ReadingHighlight {
  private let mark = ReadingHighlight.panel()
  private let strip = ReadingHighlight.panel()
  private let label = NSTextField(wrappingLabelWithString: "")
  private let log = Logger(subsystem: "local.speechify.desktop", category: "PageHighlight")
  private var scan: Task<Void, Never>?
  private var initialScanFinished = false
  private var displayedPageMark = false
  private var boxes: [LocatedWord] = []
  private var source: ReadingSource?
  private var passage = ""
  private var offset = 0
  private var cachedCaptionRange: NSRange?
  private var captionInitialized = false
  /// Off when the mini player shows the passage instead.
  var showsCaption = true

  init() {
    let tint = NSView()
    tint.wantsLayer = true
    tint.layer?.cornerRadius = 4
    tint.layer?.backgroundColor = NSColor.systemYellow.withAlphaComponent(0.40).cgColor
    tint.layer?.borderWidth = 1.5
    tint.layer?.borderColor = NSColor.systemOrange.withAlphaComponent(0.85).cgColor
    mark.contentView = tint
    strip.backgroundColor = NSColor.windowBackgroundColor.withAlphaComponent(0.97)
    strip.hasShadow = true
    strip.contentView?.addSubview(label)
  }

  private static func panel() -> NSPanel {
    let p = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
    p.isOpaque = false
    p.backgroundColor = .clear
    p.hidesOnDeactivate = false
    p.ignoresMouseEvents = true
    p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
    p.level = .floating
    return p
  }

  func prepare(_ part: String, offset: Int, source: ReadingSource?) {
    clear()
    passage = part
    self.offset = offset
    self.source = source
    guard let source, source.isWPS else { return }
    guard CGPreflightScreenCaptureAccess() else {
      log.notice("Screen access unavailable for WPS page mapping")
      return
    }
    // Capture only the active document window. Refresh the boxes as the user scrolls or zooms.
    scan = Task {
      var windowID: CGWindowID?
      while !Task.isCancelled {
        do {
          guard source.sameWindowIsActive() else { boxes = []; try await Task.sleep(for: .milliseconds(500)); continue }
          let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
          let windows = content.windows.filter { $0.owningApplication?.processID == source.app.processIdentifier && $0.windowLayer == 0 }
          let window: SCWindow?
          if let windowID { window = windows.first { $0.windowID == windowID } }
          else {
            let titled = windows.filter { $0.title == source.windowTitle && source.windowTitle != nil }
            let framed = windows.filter { source.matchesFrame($0.frame) }
            window = titled.count == 1 ? titled.first : (framed.count == 1 ? framed.first : (windows.count == 1 ? windows.first : nil))
          }
          guard let window else {
            if !initialScanFinished { log.notice("Could not identify WPS document among \(windows.count) windows") }
            initialScanFinished = true
            boxes = []
            try await Task.sleep(for: .milliseconds(500))
            continue
          }
          windowID = window.windowID
          let frame = window.frame
          let filter = SCContentFilter(desktopIndependentWindow: window)
          let config = SCStreamConfiguration()
          let scale = min(CGFloat(filter.pointPixelScale), 3200 / max(frame.width, 1))
          config.width = max(1, Int((frame.width * scale).rounded()))
          config.height = max(1, Int((frame.height * scale).rounded()))
          config.ignoreShadowsSingleWindow = true
          config.showsCursor = false
          let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
          try Task.checkCancellation()
          let located = try await Task.detached(priority: .utility) { try PageWordLocator.locate(part, in: image, window: frame) }.value
          try Task.checkCancellation()
          if !initialScanFinished || boxes.isEmpty != located.isEmpty {
            log.notice("Mapped \(located.count) WPS word boxes")
          }
          initialScanFinished = true
          boxes = located
          try await Task.sleep(for: .milliseconds(750))
        } catch {
          guard !Task.isCancelled else { return }
          if !initialScanFinished { log.notice("Window capture or OCR failed with code \((error as NSError).code)") }
          boxes = []
          initialScanFinished = true
          try? await Task.sleep(for: .seconds(1))
        }
      }
    }
  }

  func waitForPageMap() async throws {
    guard scan != nil else { return }
    for _ in 0..<50 {
      if initialScanFinished { return }
      try await Task.sleep(for: .milliseconds(100))
    }
  }

  func show(word: WordTiming?) {
    guard source?.sameWindowIsActive() != false else { hide(); return }
    let range = word.map { NSRange(location: $0.start_char, length: $0.end_char - $0.start_char) }
    if let range, let local = Range(range, in: passage) {
      let absolute = NSRange(location: offset + range.location, length: range.length)
      let native = source?.bounds(for: absolute, matching: String(passage[local]))
      let found = boxes.filter { NSIntersectionRange($0.range, range).length > 0 }
      let screenRect = native ?? found.first.map { first in found.dropFirst().reduce(first.bounds) { $0.union($1.bounds) } }
      if let rect = screenRect, let top = NSScreen.screens.first?.frame.maxY {
        let frame = NSRect(x: rect.minX - 1, y: top - rect.maxY - 1, width: rect.width + 2, height: rect.height + 2)
        if NSScreen.screens.contains(where: { $0.frame.contains(frame) }) {
          if !displayedPageMark {
            displayedPageMark = true
            log.notice("Displaying synchronized WPS page marker")
          }
          strip.orderOut(nil)
          if mark.frame != frame { mark.setFrame(frame, display: true) }
          if !mark.isVisible { mark.orderFrontRegardless() }
          return
        }
      }
    }
    if source?.isWPS == true || (range == nil && (mark.isVisible || !boxes.isEmpty)) {
      hide()
      return
    }
    mark.orderOut(nil)
    guard showsCaption else { strip.orderOut(nil); return }
    if strip.isVisible && captionInitialized && cachedCaptionRange == range { return }
    cachedCaptionRange = range
    captionInitialized = true
    // During timing gaps keep the passage visible but leave every word unmarked.
    let string = NSMutableAttributedString(string: passage, attributes: [.font: NSFont.systemFont(ofSize: 17), .foregroundColor: NSColor.labelColor])
    if let range, Range(range, in: passage) != nil {
      string.addAttributes([.backgroundColor: NSColor.systemYellow, .foregroundColor: NSColor.black], range: range)
    }
    label.attributedStringValue = string
    guard let screen = NSScreen.screens.first(where: { $0.frame.contains(NSEvent.mouseLocation) }) ?? NSScreen.main else { return }
    let visible = screen.visibleFrame
    let width = min(600, visible.width - 32)
    let height = ceil(label.cell?.cellSize(forBounds: NSRect(x: 0, y: 0, width: width - 28, height: 500)).height ?? 50)
    label.frame = NSRect(x: 14, y: 10, width: width - 28, height: height)
    strip.setFrame(NSRect(x: visible.midX - width / 2, y: visible.minY + 24, width: width, height: height + 20), display: true)
    if !strip.isVisible { strip.orderFrontRegardless() }
  }

  func hide() { mark.orderOut(nil); strip.orderOut(nil) }

  func clear() {
    scan?.cancel()
    scan = nil
    boxes = []
    captionInitialized = false
    initialScanFinished = false
    displayedPageMark = false
    source = nil
    hide()
  }
}
