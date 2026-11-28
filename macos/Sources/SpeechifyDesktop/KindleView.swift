import AppKit
import Combine
import CoreImage
import DesktopCore
import OSLog
import SwiftUI
import Vision
import WebKit

/// Kindle for Web inside the app. A page is recognised on screen, read aloud,
/// and its words are marked over the page; the next page turns itself.
@MainActor
final class KindleReader: NSObject, ObservableObject, WKNavigationDelegate {
  static let library = URL(string: "https://read.amazon.com/kindle-library")!
  let webView: WKWebView
  @Published var title = "Kindle"
  @Published var location = ""
  @Published var percent: Double?
  @Published var inBook = false
  @Published var busy = false
  @Published var notice: String?
  /// Kindle is showing one of its own dialogs (sync prompt, menus) over the page.
  @Published var overlayShowing = false
  @Published private(set) var boxes: [LocatedWord] = []
  @Published private(set) var passage = ""
  /// Parts of the recognised page (same split the player uses) and their offsets.
  @Published private(set) var parts: [String] = []
  @Published private(set) var partOffsets: [Int] = []
  @Published var hoveredPart: Int?
  /// The text being played. While its page is on screen, `passage` is this same text.
  @Published private(set) var readingText = ""
  /// The view size `boxes` were measured for; they are stale at any other size.
  @Published private(set) var boxesSize = CGSize.zero
  private var lastPrint: [UInt8] = []
  private var pendingPrint: [UInt8]?
  private var scanTask: Task<Void, Never>?
  private var lastInspectedLocation = ""
  private static let progressKey = "kindlePageProgress"
  @Published private(set) var viewSize = CGSize(width: 1, height: 1)
  private var poll: Task<Void, Never>?
  private var turning = false
  private var phaseWatch: AnyCancellable?
  private var watchedPhase = ""
  private var lastPage = ""
  private let log = Logger(subsystem: "local.speechify.desktop", category: "Kindle")

  override init() {
    let config = WKWebViewConfiguration()
    config.websiteDataStore = .default()
    config.preferences.isFraudulentWebsiteWarningEnabled = true
    // Every frame, Kindle's reader frame included, gets the page-tone helper; frames ask their parent for the current tone.
    config.userContentController.addUserScript(
      WKUserScript(source: Self.toneHelper, injectionTime: .atDocumentStart, forMainFrameOnly: false))
    webView = WKWebView(frame: .zero, configuration: config)
    super.init()
    webView.navigationDelegate = self
    webView.allowsBackForwardNavigationGestures = true
    // Kindle always renders its light page; the app tones it to the reading surface itself.
    webView.appearance = NSAppearance(named: .aqua)
  }

  func start(at url: String?) {
    guard webView.url == nil else { return }
    var target = Self.library
    if let url, let saved = URL(string: url), saved.host?.hasSuffix("amazon.com") == true { target = saved }
    webView.load(URLRequest(url: target))
    poll = Task { [weak self] in
      while !Task.isCancelled {
        await self?.inspect()
        await self?.watchForPageChange()
        try? await Task.sleep(for: .seconds(1))
      }
    }
  }

  /// Turn the page from the player's own signal, independent of which view is on screen.
  func watch(playback: Playback, model: AppModel) {
    guard phaseWatch == nil else { return }
    phaseWatch = playback.$phase.removeDuplicates().receive(on: RunLoop.main).sink { [weak self, weak playback, weak model] phase in
      guard let self, let playback, let model else { return }
      self.watchedPhase = phase
      guard phase == "finished" else { return }
      SelectionLog.append("NOTICE Kindle: playback finished (kind \(playback.sessionKind.rawValue), autoTurn \(model.preferences.kindleAutoTurn), inBook \(self.inBook), turning \(self.turning))")
      guard playback.sessionKind == .kindle else { return }
      Task { await self.continueAfterPage(model: model, playback: playback) }
    }
  }

  func stop() {
    phaseWatch?.cancel()
    phaseWatch = nil
    poll?.cancel()
    poll = nil
    scanTask?.cancel()
    scanTask = nil
    boxes = []
    lastPrint = []
    pendingPrint = nil
  }

  var currentURL: String? { webView.url?.absoluteString }

  private var pageDark = false
  private var pageTint: String?

  /// Give Kindle's page the reading surface's tone: a paper wash laid over it, or inverted for dark.
  func setPageStyle(dark: Bool, tint: String?) {
    pageDark = dark
    pageTint = tint
    webView.underPageBackgroundColor = dark ? NSColor(red: 0.11, green: 0.10, blue: 0.09, alpha: 1) : .white
    applyPageStyle()
  }

  /// Installed in every frame: applies a tone to that document and passes it on to child frames.
  /// Filters never cross into a frame (WebKit drops the frame's drawing), so each frame tones itself,
  /// and only the largest iframe-free subtrees are filtered to avoid filtering twice.
  private static let toneHelper = """
    (function () {
      if (window.__spfyInstalled) return;
      window.__spfyInstalled = true;
      window.__spfyCSS = ''; window.__spfyMatrix = '';
      function send(target, css, matrix) { try { target.postMessage({ spfy: 'style', css: css, matrix: matrix }, '*'); } catch (e) {} }
      function apply(css, matrix) {
        window.__spfyCSS = css; window.__spfyMatrix = matrix;
        var root = document.documentElement;
        var head = document.head || root;
        var style = document.getElementById('spfy-page-style');
        if (!css) { if (style) style.remove(); }
        else {
          if (!style) { style = document.createElement('style'); style.id = 'spfy-page-style'; head.appendChild(style); }
          if (style.textContent !== css) style.textContent = css;
        }
        var holder = document.getElementById('spfy-tint-holder');
        if (!matrix) { if (holder) holder.remove(); }
        else {
          if (!holder) {
            holder = document.createElement('div'); holder.id = 'spfy-tint-holder';
            holder.style.cssText = 'position:absolute;width:0;height:0;overflow:hidden;pointer-events:none';
            holder.innerHTML = '<svg xmlns="http://www.w3.org/2000/svg" width="0" height="0" aria-hidden="true"><filter id="spfy-tint" color-interpolation-filters="sRGB"><feColorMatrix type="matrix" values=""/></filter></svg>';
            root.appendChild(holder);
          }
          var fe = holder.querySelector('feColorMatrix');
          if (fe.getAttribute('values') !== matrix) fe.setAttribute('values', matrix);
        }
        document.querySelectorAll('iframe').forEach(function (f) { if (f.contentWindow) send(f.contentWindow, css, matrix); });
      }
      window.__spfyApply = apply;
      window.addEventListener('message', function (e) {
        var d = e.data;
        if (!d || !d.spfy) return;
        if (d.spfy === 'style') apply(d.css || '', d.matrix || '');
        else if (d.spfy === 'ready' && e.source) send(e.source, window.__spfyCSS, window.__spfyMatrix);
      });
      if (window !== window.top) {
        try { window.parent.postMessage({ spfy: 'ready' }, '*'); } catch (e) {}
        document.addEventListener('DOMContentLoaded', function () { try { window.parent.postMessage({ spfy: 'ready' }, '*'); } catch (e) {} });
      }
    })()
    """

  private func applyPageStyle() {
    var css = ""
    var matrix = ""
    let filtered = ":has(iframe)>:not(:has(iframe)),html:not(:has(iframe))>body"
    if pageDark {
      css = "html{background:#1C1A17!important}:has(iframe){background:transparent!important}"
        + "\(filtered){filter:invert(0.9) hue-rotate(180deg) sepia(0.12)!important}"
    } else if let tint = pageTint, let (r, g, b) = Self.channels(tint) {
      // Multiplies every channel by the paper colour: white becomes paper, ink stays ink.
      matrix = String(format: "%.4f 0 0 0 0  0 %.4f 0 0 0  0 0 %.4f 0 0  0 0 0 1 0", r, g, b)
      css = "html{background:\(tint)!important}:has(iframe){background:transparent!important}"
        + "\(filtered){filter:url(#spfy-tint)!important}"
    }
    let script = """
      (function () {
        if (window.__spfyApply) window.__spfyApply(\(Self.jsString(css)), \(Self.jsString(matrix)));
        var frames = Array.from(document.querySelectorAll('iframe'));
        return frames.length + ' frames ' + frames.slice(0, 3).map(function (f) {
          var kind = 'cross'; try { if (f.contentDocument) kind = 'same'; } catch (e) {}
          return kind + ' ' + (f.src || f.id || '').slice(0, 60);
        }).join(' | ');
      })()
      """
    webView.evaluateJavaScript(script) { value, error in
      if let value = value as? String { SelectionLog.append("NOTICE Kindle tone (dark \(self.pageDark), tint \(self.pageTint ?? "none")): \(value)") }
      if let error { SelectionLog.append("NOTICE Kindle tone failed: \(error.localizedDescription)") }
    }
  }

  /// "#RRGGBB" as 0...1 channels.
  private static func channels(_ hex: String) -> (Double, Double, Double)? {
    var text = hex.hasPrefix("#") ? String(hex.dropFirst()) : hex
    guard text.count == 6, let value = UInt32(text, radix: 16) else { return nil }
    text = ""
    return (Double((value >> 16) & 0xFF) / 255, Double((value >> 8) & 0xFF) / 255, Double(value & 0xFF) / 255)
  }

  private static func jsString(_ value: String) -> String {
    let data = try? JSONSerialization.data(withJSONObject: [value])
    let text = data.flatMap { String(data: $0, encoding: .utf8) } ?? "[\"\"]"
    return String(text.dropFirst().dropLast())
  }

  /// OCR sees the page as printed: undo the dark inversion before recognising.
  private static func upright(_ image: CGImage, inverted: Bool) -> CGImage {
    guard inverted, let filter = CIFilter(name: "CIColorInvert") else { return image }
    filter.setValue(CIImage(cgImage: image), forKey: kCIInputImageKey)
    guard let output = filter.outputImage, let result = CIContext().createCGImage(output, from: output.extent) else { return image }
    return result
  }

  func openLibrary() { webView.load(URLRequest(url: Self.library)) }

  /// Title, location and whether a book is open, read from the page.
  private func inspect() async {
    let script = """
      (function () {
        var loc = document.querySelector('.reading-loc-element');
        var heading = document.querySelector('h1, h2');
        var overlay = Array.from(document.querySelectorAll('[role="dialog"], [role="alertdialog"], [class*="dialog"], [class*="modal"], [class*="popover"]')).some(function (el) {
          var s = getComputedStyle(el);
          if (s.display === 'none' || s.visibility === 'hidden' || parseFloat(s.opacity) === 0) return false;
          if (el.getAttribute('aria-hidden') === 'true' || !el.querySelector('button, [role="button"]')) return false;
          var r = el.getBoundingClientRect();
          return r.width > 40 && r.height > 40 && r.bottom > 0 && r.right > 0 && r.top < innerHeight && r.left < innerWidth
            && el.innerText.trim().length > 0;
        });
        return {
          location: loc ? loc.innerText.replace(/\\s+/g, ' ').trim() : '',
          title: heading ? heading.innerText.trim() : document.title,
          url: location.href,
          overlay: overlay
        };
      })()
      """
    guard let value = try? await webView.evaluateJavaScript(script) as? [String: Any] else { return }
    let loc = value["location"] as? String ?? ""
    if !loc.isEmpty { location = loc }
    let overlay = value["overlay"] as? Bool ?? false
    if overlay != overlayShowing {
      SelectionLog.append("NOTICE Kindle: dialog \(overlay ? "shown" : "dismissed")")
      overlayShowing = overlay
      if overlay { hoveredPart = nil } else { scanPageQuietly() }
    }
    let url = value["url"] as? String ?? ""
    if !loc.isEmpty, loc != lastInspectedLocation, !busy {
      lastInspectedLocation = loc
      scanPageQuietly()
    }
    let nowInBook = !loc.isEmpty || (url.contains("read.amazon.") && !url.contains("kindle-library") && !url.contains("/ap/"))
    if nowInBook != inBook { SelectionLog.append("NOTICE Kindle: inBook \(nowInBook) at \(url.prefix(80))") }
    inBook = nowInBook
    if let range = loc.range(of: #"(\d+)%"#, options: .regularExpression) {
      percent = Double(loc[range].dropLast()).map { $0 / 100 }
    }
  }

  func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
    applyPageStyle()
    Task { await inspect() }
  }

  func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
    guard let url = action.request.url, let host = url.host else { return .allow }
    // Keep sign-in and reading inside the app; anything else opens in the browser.
    if host.hasSuffix("amazon.com") || host.hasSuffix("amazon.co.uk") || host.hasSuffix("amazon.in")
      || host.hasSuffix("amazon.de") || host.hasSuffix("amazon.ca") || host.hasSuffix("amazon.com.au")
      || host.hasSuffix("a2z.com") || host.hasSuffix("media-amazon.com") || host.hasSuffix("ssl-images-amazon.com")
      || host.hasSuffix("amazonaws.com") || host.hasSuffix("cloudfront.net")
    {
      return .allow
    }
    if action.navigationType == .linkActivated { NSWorkspace.shared.open(url); return .cancel }
    return .allow
  }

  private func snapshot() async throws -> CGImage {
    let image: NSImage = try await withCheckedThrowingContinuation { continuation in
      webView.takeSnapshot(with: nil) { image, error in
        if let image { continuation.resume(returning: image) } else {
          continuation.resume(throwing: error ?? DesktopError.message("The page could not be captured."))
        }
      }
    }
    guard let cgImage = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
      throw DesktopError.message("The page could not be captured.")
    }
    return cgImage
  }

  /// Recognise the page on screen: title, location, text and word positions in view points.
  func recognisePage() async throws -> KindlePage {
    busy = true
    defer { busy = false }
    let cgImage = Self.upright(try await snapshot(), inverted: pageDark)
    let size = viewSize
    log.notice("Recognising page \(cgImage.width)x\(cgImage.height)")
    let started = Date()
    let page = try await withThrowingTaskGroup(of: KindlePage.self) { group in
      group.addTask(priority: .userInitiated) { try KindlePage.recognise(cgImage, size: size) }
      group.addTask {
        try await Task.sleep(for: .seconds(25))
        throw DesktopError.message("Reading the page took too long. Try again.")
      }
      let first = try await group.next()!
      group.cancelAll()
      return first
    }
    log.notice("Recognised \(page.passage.count) characters, \(page.words.count) words in \(Date().timeIntervalSince(started))s")
    if let title = page.title { self.title = title }
    if let location = page.location { self.location = location; inBook = true }
    if let percent = page.percent { self.percent = percent }
    return page
  }

  /// A screen that changed and then held still for a beat is a new page: recognise it for hovering.
  private func watchForPageChange() async {
    guard inBook, !turning, !busy, !overlayShowing else { return }
    if !boxes.isEmpty, !boxesFit, scanTask == nil { scanPageQuietly() }
    let now = await fingerprint()
    guard !now.isEmpty else { return }
    if lastPrint.isEmpty { lastPrint = now; return }
    guard Self.differs(now, lastPrint) else { pendingPrint = nil; return }
    if let pendingPrint, !Self.differs(now, pendingPrint) {
      lastPrint = now
      self.pendingPrint = nil
      scanPageQuietly()
    } else {
      pendingPrint = now
    }
  }

  /// The reading area changed size: Kindle lays the page out again, so measure it again.
  func resized(to size: CGSize) {
    guard size != viewSize else { return }
    viewSize = size
    if inBook, !boxes.isEmpty { scanPageQuietly() }
  }

  /// Word boxes are positions in the view, so they only hold at the size they were measured for.
  var boxesFit: Bool {
    abs(boxesSize.width - viewSize.width) < 0.5 && abs(boxesSize.height - viewSize.height) < 0.5
  }

  /// Turn to the next page: Kindle's own control when it can be found, else a real
  /// right-arrow key delivered through the web view. Returns what was used.
  @discardableResult
  /// Try each way of turning the page until the screen actually changes.
  func turnPage() async -> String {
    let before = await fingerprint()
    let attempts: [(String, () async -> Void)] = [
      ("arrow key", { self.sendArrowKey() }),
      ("next button", { _ = try? await self.webView.evaluateJavaScript(Self.clickNextScript) }),
      ("js arrow", { _ = try? await self.webView.evaluateJavaScript(Self.jsArrowScript) }),
      ("right margin", { _ = try? await self.webView.evaluateJavaScript(Self.rightMarginScript) }),
    ]
    for (name, attempt) in attempts {
      await attempt()
      if await waitForChange(from: before, timeout: 1.6) {
        try? await Task.sleep(for: .milliseconds(500))  // let the page images settle
        return name
      }
    }
    return "none"
  }

  private static let clickNextScript = """
    (function () {
      var selectors = ['[aria-label="Next page"]', '[aria-label="Next Page"]', '[aria-label="next page"]', 'button[aria-label*="ext page"]'];
      for (var i = 0; i < selectors.length; i++) {
        var nodes = document.querySelectorAll(selectors[i]);
        for (var j = 0; j < nodes.length; j++) {
          var r = nodes[j].getBoundingClientRect();
          if (r.width > 0 && r.height > 0) { nodes[j].click(); return 'clicked'; }
        }
      }
      var chevrons = document.querySelectorAll('[class*="chevron"], [class*="next"]');
      for (var k = 0; k < chevrons.length; k++) {
        var c = chevrons[k].getBoundingClientRect();
        if (c.width > 0 && c.height > 0 && c.left > window.innerWidth * 0.8 && c.top > window.innerHeight * 0.2 && c.bottom < window.innerHeight * 0.8) { chevrons[k].click(); return 'chevron'; }
      }
      return 'none';
    })()
    """
  private static let jsArrowScript = """
    (function () {
      var init = {key: 'ArrowRight', code: 'ArrowRight', keyCode: 39, which: 39, bubbles: true, cancelable: true};
      var targets = [document.activeElement, document.body, document, window];
      for (var i = 0; i < targets.length; i++) {
        if (!targets[i]) continue;
        targets[i].dispatchEvent(new KeyboardEvent('keydown', init));
        targets[i].dispatchEvent(new KeyboardEvent('keyup', init));
      }
      return 'sent';
    })()
    """
  private static let rightMarginScript = """
    (function () {
      var x = window.innerWidth - 24, y = Math.round(window.innerHeight / 2);
      var el = document.elementFromPoint(x, y);
      if (!el) return 'none';
      ['mousedown', 'mouseup', 'click'].forEach(function (type) {
        el.dispatchEvent(new MouseEvent(type, {bubbles: true, cancelable: true, clientX: x, clientY: y}));
      });
      return 'margin';
    })()
    """

  /// A trusted key event, the same as a press on the keyboard while the page has focus.
  private func sendArrowKey() {
    webView.window?.makeFirstResponder(webView)
    let flags: NSEvent.ModifierFlags = []
    for (type, string) in [(NSEvent.EventType.keyDown, "\u{F703}"), (.keyUp, "\u{F703}")] {
      if let event = NSEvent.keyEvent(
        with: type, location: .zero, modifierFlags: flags, timestamp: ProcessInfo.processInfo.systemUptime,
        windowNumber: webView.window?.windowNumber ?? 0, context: nil, characters: string,
        charactersIgnoringModifiers: string, isARepeat: false, keyCode: 124)
      {
        if type == .keyDown { webView.keyDown(with: event) } else { webView.keyUp(with: event) }
      }
    }
  }

  /// A coarse grey thumbnail of the page, enough to tell one page from the next.
  private func fingerprint() async -> [UInt8] {
    guard let image = try? await snapshot() else { return [] }
    let width = 48, height = 27
    guard let context = CGContext(
      data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width,
      space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue)
    else { return [] }
    context.interpolationQuality = .low
    context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
    guard let data = context.data else { return [] }
    return Array(UnsafeBufferPointer(start: data.assumingMemoryBound(to: UInt8.self), count: width * height))
  }

  private static func differs(_ a: [UInt8], _ b: [UInt8]) -> Bool {
    guard !a.isEmpty, a.count == b.count else { return !a.isEmpty || !b.isEmpty }
    var total = 0
    for i in a.indices { total += abs(Int(a[i]) - Int(b[i])) }
    return Double(total) / Double(a.count) > 4
  }

  /// Wait until the page looks different from `before`, up to `timeout` seconds.
  private func waitForChange(from before: [UInt8], timeout: Double) async -> Bool {
    let deadline = Date().addingTimeInterval(timeout)
    while Date() < deadline {
      try? await Task.sleep(for: .milliseconds(250))
      let now = await fingerprint()
      if Self.differs(before, now) { return true }
    }
    return false
  }

  /// Share of words two page captures have in common; captures of one page differ only in OCR noise.
  private static func similarity(_ a: String, _ b: String) -> Double {
    let wordsA = Set(a.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init))
    let wordsB = Set(b.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init))
    guard !wordsA.isEmpty, !wordsB.isEmpty else { return 0 }
    return Double(wordsA.intersection(wordsB).count) / Double(wordsA.union(wordsB).count)
  }

  /// Read the visible page, then keep turning pages while auto turn is on.
  /// Recognise the page as it appears, without reading, so sections can be hovered and resumed.
  private func scanPageQuietly() {
    scanTask?.cancel()
    scanTask = Task { [weak self] in
      try? await Task.sleep(for: .milliseconds(600))
      guard let self, !Task.isCancelled else { return }
      defer { if !Task.isCancelled { self.scanTask = nil } }
      guard !self.busy, !self.overlayShowing else { return }
      guard let page = try? await self.recognisePage(), !Task.isCancelled else { return }
      // A page with nothing to read (a picture, a blank) has no sections; the last page's must not linger over it.
      self.adopt(page.passage.count >= 40 ? page : KindlePage(passage: "", words: [], size: page.size))
    }
  }

  /// Take a recognised page as the one on screen. Every word of it has a box, because
  /// the text and the boxes come from the same recognition.
  private func adopt(_ page: KindlePage) {
    var page = page
    if !readingText.isEmpty, page.passage != readingText, Self.similarity(page.passage, readingText) >= 0.6 {
      // The page being read, seen again (resized, or recognised a touch differently):
      // keep the text the voice is following and move the fresh boxes onto it.
      page.words = page.words(onto: readingText)
      page.passage = readingText
    }
    passage = page.passage
    boxes = page.words
    boxesSize = page.size
    parts = TextChunks.split(page.passage)
    partOffsets = Playback.offsets(of: parts, in: page.passage)
    hoveredPart = nil
  }

  /// The page on screen becomes the page being read.
  private func beginReading(_ page: KindlePage) {
    readingText = page.passage
    lastPage = page.passage
    adopt(page)
  }

  /// True when the page on screen is the one being read.
  var visibleIsReading: Bool { !readingText.isEmpty && passage == readingText }

  /// A stable key for this page: its location when Kindle shows one, else the start of its text.
  private func pageKey(_ text: String) -> String {
    let where_ = location.isEmpty ? String(text.prefix(120)) : location
    return bookID + "|" + where_
  }

  private var progress: [String: Int] {
    get { UserDefaults.standard.dictionary(forKey: Self.progressKey) as? [String: Int] ?? [:] }
    set {
      var trimmed = newValue
      if trimmed.count > 400 { trimmed = Dictionary(uniqueKeysWithValues: Array(trimmed).suffix(300)) }
      UserDefaults.standard.set(trimmed, forKey: Self.progressKey)
    }
  }

  /// Remember how far into the current page the reader got.
  func rememberProgress(part: Int, of count: Int) {
    guard !passage.isEmpty else { return }
    var all = progress
    if part + 1 >= count { all.removeValue(forKey: pageKey(passage)) } else { all[pageKey(passage)] = part }
    progress = all
  }

  /// Read the page on screen, from a chosen part, or from where it was left off.
  func readPage(model: AppModel, playback: Playback, from chosen: Int? = nil) async {
    watch(playback: playback, model: model)
    guard !turning else { return }
    do {
      let page: KindlePage
      if chosen != nil, !passage.isEmpty, !parts.isEmpty {
        page = KindlePage(title: title, location: location, percent: percent, passage: passage, words: boxes, size: boxesSize)
      } else {
        page = try await recognisePage()
      }
      let text = page.passage
      guard text.count >= 40 else {
        notice = inBook ? "Nothing readable on this page." : "Open a book first."
        return
      }
      if chosen == nil, playback.finished, Self.similarity(text, lastPage) >= 0.6 { notice = "This looks like the same page."; return }
      beginReading(page)
      notice = nil
      let id = bookID
      let resume = chosen ?? progress[pageKey(text)] ?? 0
      try playback.readPassage(text, title: title, kind: .kindle, id: id, startingAt: resume, key: try model.workspace.connectionKey(), voice: model.preferences.voice)
      model.library.record(
        LibraryItem(
          id: id, kind: .kindle, title: title, subtitle: location.isEmpty ? "Kindle" : location,
          text: text, part: locationParts.0, parts: locationParts.1, updated: Date(), url: currentURL))
      model.preferences.kindleURL = currentURL
      model.save()
    } catch {
      notice = error.localizedDescription
    }
  }

  func continueAfterPage(model: AppModel, playback: Playback) async {
    guard model.preferences.kindleAutoTurn else { SelectionLog.append("NOTICE Kindle: auto turn is off"); return }
    guard !turning else { SelectionLog.append("NOTICE Kindle: already turning"); return }
    turning = true
    defer { turning = false }
    var page: KindlePage?
    if !passage.isEmpty, !visibleIsReading {
      // The reader turned ahead by hand: continue from the page on screen.
      SelectionLog.append("NOTICE Kindle: continuing on the page already shown")
      page = try? await recognisePage()
    } else {
      let how = await turnPage()
      SelectionLog.append("NOTICE Kindle page turn via \(how)")
      guard how != "none" else {
        notice = "Couldn't turn the page. Use Kindle's arrow, then press play."
        return
      }
      await inspect()
      page = try? await recognisePage()
    }
    guard let page else {
      notice = "Couldn't read the next page."
      return
    }
    let text = page.passage
    let overlap = Self.similarity(text, lastPage)
    SelectionLog.append("NOTICE Kindle next page: \(text.count) chars, overlap with previous \(Int(overlap * 100))%")
    guard text.count >= 40 else { notice = "Nothing readable on the next page."; return }
    guard overlap < 0.6 else {
      notice = "Kindle is still showing the same page."
      return
    }
    beginReading(page)
    do {
      try playback.readPassage(text, title: title, kind: .kindle, id: bookID, key: try model.workspace.connectionKey(), voice: model.preferences.voice)
      model.library.updateProgress(id: bookID, part: locationParts.0, parts: locationParts.1)
      model.preferences.kindleURL = currentURL
      model.save()
    } catch { notice = error.localizedDescription }
  }

  private var bookID: String {
    if let url = webView.url, let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
      let asin = components.queryItems?.first(where: { $0.name == "asin" || $0.name == "pa" })?.value, !asin.isEmpty
    {
      return "kindle-" + asin
    }
    return "kindle-" + title.lowercased().replacingOccurrences(of: " ", with: "-")
  }

  /// "Location 412 of 3,120" → (412, 3120)
  private var locationParts: (Int, Int) {
    let digits = location.replacingOccurrences(of: ",", with: "")
    guard let match = digits.range(of: #"(\d+) of (\d+)"#, options: .regularExpression) else {
      return (Int((percent ?? 0) * 1000), 1000)
    }
    let numbers = digits[match].split(separator: " ").compactMap { Int($0) }
    return numbers.count == 2 ? (numbers[0], numbers[1]) : (0, 0)
  }

  /// Merge word boxes into one strip per text line, so a part reads as a clean wash.
  static func lineStrips(_ rects: [CGRect]) -> [CGRect] {
    var strips: [CGRect] = []
    for rect in rects.sorted(by: { $0.midY < $1.midY }) {
      if let last = strips.last, abs(last.midY - rect.midY) < max(last.height, rect.height) * 0.6 {
        strips[strips.count - 1] = last.union(rect)
      } else {
        strips.append(rect)
      }
    }
    return strips
  }

  /// Line strips for any part of the recognised page.
  func strips(forPart part: Int) -> [CGRect] {
    guard boxesFit, parts.indices.contains(part), partOffsets.indices.contains(part) else { return [] }
    let range = NSRange(location: partOffsets[part], length: parts[part].utf16.count)
    return Self.lineStrips(boxes.filter { NSIntersectionRange($0.range, range).length > 0 }.map(\.bounds))
  }

  /// The part whose text sits under a point, if any.
  func part(at point: CGPoint) -> Int? {
    for part in parts.indices {
      if strips(forPart: part).contains(where: { $0.insetBy(dx: -4, dy: -3).contains(point) }) { return part }
    }
    return nil
  }

  /// Line strips for the current part and for the current word, in view points.
  /// A word broken over two lines by a hyphen has a strip on each.
  func marks(playback: Playback) -> (part: [CGRect], word: [CGRect]) {
    guard playback.hasSession, playback.sessionKind == .kindle, visibleIsReading, boxesFit,
      playback.text == readingText, playback.chunkOffsets.indices.contains(playback.index)
    else { return ([], []) }
    let start = playback.chunkOffsets[playback.index]
    let partRange = NSRange(location: start, length: playback.currentText.utf16.count)
    let part = Self.lineStrips(boxes.filter { NSIntersectionRange($0.range, partRange).length > 0 }.map(\.bounds))
    var word: [CGRect] = []
    if let range = playback.wordRange {
      let absolute = NSRange(location: start + range.location, length: range.length)
      word = Self.lineStrips(boxes.filter { NSIntersectionRange($0.range, absolute).length > 0 }.map(\.bounds))
    }
    return (part, word)
  }
}

struct KindleWebView: NSViewRepresentable {
  let reader: KindleReader
  func makeNSView(context: Context) -> WKWebView { reader.webView }
  func updateNSView(_ view: WKWebView, context: Context) {}
}

struct KindleView: View {
  @EnvironmentObject private var model: AppModel
  @EnvironmentObject private var playback: Playback
  @StateObject private var reader = KindleReader()
  @Environment(\.colorScheme) private var scheme
  @State private var showAppearance = false
  /// In reading mode the bar and player show only while the mouse is near the top or bottom edge.
  @State private var chromeVisible = true
  @State private var chromeReveal: Task<Void, Never>?
  private var palette: ReadingPalette { ReadingPalette.resolve(model.preferences.readingTheme, scheme) }
  private var reading: Bool { model.kindleReadingMode }

  var body: some View {
    ZStack(alignment: .bottom) {
      VStack(spacing: 0) {
        if !reading { bar }
        GeometryReader { geometry in
          ZStack(alignment: .topLeading) {
            KindleWebView(reader: reader)
            if !reader.overlayShowing {
              marks.allowsHitTesting(false)
              hoverLayer
            }
          }
          .onAppear { reader.resized(to: geometry.size) }
          .onChange(of: geometry.size) { _, size in reader.resized(to: size) }
        }
        if !reading {
          locationLine
          progressLine
        }
      }
      VStack(spacing: 10) {
        if let notice = reader.notice {
          InlineBar(text: notice, kind: .info, actionTitle: "Dismiss") { reader.notice = nil }.frame(maxWidth: 520)
        } else if !model.online && !model.working {
          InlineBar(text: "Reader is stopped.", actionTitle: "Start") { Task { await model.startReader() } }.frame(maxWidth: 520)
        }
        // The player is always there: play reads the page on screen, and auto page turn lives on it.
        PillPlayer(
          palette: palette,
          ownsSession: playback.hasSession && playback.sessionKind == .kindle,
          onPlay: { Task { await reader.readPage(model: model, playback: playback) } },
          busy: reader.busy
        )
      }
      .padding(.bottom, 22)
      .opacity(!reading || chromeVisible ? 1 : 0)
      .allowsHitTesting(!reading || chromeVisible)
    }
    .overlay(alignment: .top) {
      if reading && chromeVisible {
        bar.background(palette.background.opacity(0.96))
          .transition(.move(edge: .top).combined(with: .opacity))
      }
    }
    .animation(.easeOut(duration: 0.2), value: chromeVisible)
    .onContinuousHover { phase in
      guard reading else { return }
      switch phase {
      case .active(let point):
        let near = point.y < 64 || point.y > reader.viewSize.height - 130
        if near { chromeReveal?.cancel(); chromeVisible = true } else if chromeReveal == nil { chromeVisible = false }
      case .ended: break
      }
    }
    .onExitCommand { if reading { model.kindleReadingMode = false } }
    .onChange(of: model.kindleReadingMode) { _, on in
      chromeReveal?.cancel()
      chromeVisible = true
      guard on else { chromeReveal = nil; return }
      // Show the controls for a moment so it's clear where they went.
      chromeReveal = Task { @MainActor in
        try? await Task.sleep(for: .seconds(2.2))
        guard !Task.isCancelled else { return }
        chromeVisible = false
        chromeReveal = nil
      }
    }
    .background(palette.background)
    .onAppear {
      reader.start(at: model.preferences.kindleURL)
      reader.watch(playback: playback, model: model)
      reader.setPageStyle(dark: palette.isDark, tint: palette.pageTint)
    }
    .onChange(of: model.preferences.readingTheme) { _, _ in reader.setPageStyle(dark: palette.isDark, tint: palette.pageTint) }
    .onChange(of: scheme) { _, _ in reader.setPageStyle(dark: palette.isDark, tint: palette.pageTint) }
    .onDisappear {
      // Leaving the book ends the reading: the page the voice follows is no longer on screen.
      if playback.sessionKind == .kindle, playback.hasSession { playback.stop() }
      reader.stop()
      model.kindleReadingMode = false
    }
    .onChange(of: playback.index) { _, _ in
      if playback.sessionKind == .kindle, playback.hasSession {
        model.library.updateProgress(id: playback.sessionID ?? "", part: playback.index, parts: playback.chunks.count)
        if playback.text == reader.passage { reader.rememberProgress(part: playback.index, of: playback.chunks.count) }
      }
    }
  }

  private var bar: some View {
    FocusBar(palette: palette, backTitle: "Home", back: { model.destination = .home }, title: titleText) {
      Toggle(isOn: $model.preferences.kindleAutoTurn) {
        Text("Auto page turn").font(.system(size: 12.5, weight: .medium)).foregroundStyle(palette.line)
      }
      .toggleStyle(.switch).controlSize(.mini)
      .onChange(of: model.preferences.kindleAutoTurn) { _, _ in model.save() }
      Button("Library") { reader.openLibrary() }.buttonStyle(.plain)
        .font(.system(size: 12.5, weight: .medium)).foregroundStyle(palette.line).frame(height: 30)
      Button("Aa") { showAppearance.toggle() }
        .buttonStyle(.plain).font(.system(size: 13, weight: .semibold, design: .serif))
        .foregroundStyle(palette.line).frame(width: 30, height: 30)
        .popover(isPresented: $showAppearance, arrowEdge: .bottom) { AppearancePopover() }
        .accessibilityLabel("Appearance")
      Button { model.kindleReadingMode.toggle() } label: {
        Image(systemName: reading ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right")
          .font(.system(size: 12, weight: .semibold)).foregroundStyle(palette.line).frame(width: 30, height: 30)
      }
      .buttonStyle(.plain)
      .help(reading ? "Leave reading mode (⇧⌘R)" : "Reading mode: just the page (⇧⌘R)")
      .accessibilityLabel(reading ? "Leave reading mode" : "Reading mode")
    }
  }

  private var titleText: Text {
    Text(reader.title).fontWeight(.semibold).foregroundColor(palette.ink)
      + Text(reader.inBook ? " · Kindle" : " · Kindle for Web")
  }

  /// Hovering a section lights it; clicking reads from it. Only the text strips take the mouse.
  private var hoverLayer: some View {
    let shapes = reader.parts.indices.flatMap { reader.strips(forPart: $0) }.map { $0.insetBy(dx: -5, dy: -4) }
    let hovered = reader.hoveredPart.map { reader.strips(forPart: $0) } ?? []
    let isCurrent = playback.hasSession && playback.sessionKind == .kindle && reader.visibleIsReading && playback.text == reader.passage && reader.hoveredPart == playback.index
    return ZStack(alignment: .topLeading) {
      Color.clear
      if !isCurrent {
        ForEach(Array(hovered.enumerated()), id: \.offset) { _, rect in
          RoundedRectangle(cornerRadius: 5).fill(palette.accent.opacity(palette.markHover))
            .frame(width: rect.width + 10, height: rect.height + 8)
            .position(x: rect.midX, y: rect.midY)
        }
      }
    }
    .contentShape(StripsShape(rects: shapes))
    .onContinuousHover { phase in
      switch phase {
      case .active(let point): reader.hoveredPart = reader.part(at: point)
      case .ended: reader.hoveredPart = nil
      }
    }
    .onTapGesture { location in
      guard let part = reader.part(at: location) else { return }
      if playback.hasSession, playback.sessionKind == .kindle, playback.text == reader.passage {
        playback.jump(to: part)
      } else {
        // A different page, or the same page re-recognised: read from the chosen section.
        Task { await reader.readPage(model: model, playback: playback, from: part) }
      }
    }
    .allowsHitTesting(!reader.parts.isEmpty)
  }

  @ViewBuilder private var marks: some View {
    let found = reader.marks(playback: playback)
    if !playback.finished {
      ForEach(Array(found.part.enumerated()), id: \.offset) { _, rect in
        RoundedRectangle(cornerRadius: 5).fill(palette.accent.opacity(palette.markStrip))
          .frame(width: rect.width + 10, height: rect.height + 8)
          .position(x: rect.midX, y: rect.midY)
      }
      ForEach(Array(found.word.enumerated()), id: \.offset) { _, word in
        RoundedRectangle(cornerRadius: 4).fill(palette.accent.opacity(palette.markWord))
          .frame(width: word.width + 6, height: word.height + 8)
          .position(x: word.midX, y: word.midY)
      }
    }
  }

  private var locationLine: some View {
    HStack {
      Text(reader.location.isEmpty ? " " : reader.location.replacingOccurrences(of: "●", with: "·"))
      Spacer()
      if playback.hasSession && playback.sessionKind == .kindle {
        Text("Part \(playback.index + 1) of \(playback.chunks.count) on this page")
      }
    }
    .font(.system(size: 11.5)).monospacedDigit().foregroundStyle(palette.line)
    .frame(maxWidth: 620).padding(.top, 10).frame(maxWidth: .infinity)
  }

  private var progressLine: some View {
    GeometryReader { geometry in
      ZStack(alignment: .leading) {
        Rectangle().fill(palette.wash)
        Rectangle().fill(palette.line).frame(width: geometry.size.width * (reader.percent ?? 0))
      }
    }
    .frame(height: 2).padding(.top, 10)
  }
}

/// A hit-test shape made of the page's text strips, so clicks elsewhere reach Kindle.
struct StripsShape: Shape {
  let rects: [CGRect]
  func path(in rect: CGRect) -> Path {
    var path = Path()
    for r in rects { path.addRoundedRect(in: r, cornerSize: CGSize(width: 5, height: 5)) }
    return path
  }
}
