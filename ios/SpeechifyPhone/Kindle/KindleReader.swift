import Combine
import OSLog
import SwiftUI
import Vision
import WebKit

/// Kindle for Web inside the app. A page is recognised on screen, read aloud,
/// its words are marked over the page, and the next page turns itself.
/// Ported from the Mac app; the page-turn gestures differ because a phone has no keyboard.
@MainActor
final class KindleReader: NSObject, ObservableObject, WKNavigationDelegate, WKUIDelegate {
  static let library = URL(string: "https://read.amazon.com/kindle-library")!
  let webView: WKWebView
  @Published var title = "Kindle"
  @Published var location = ""
  @Published var percent: Double?
  @Published var inBook = false
  @Published var onLibrary = false
  @Published var onSignIn = false
  @Published var busy = false
  @Published var notice: String?
  @Published var overlayShowing = false
  @Published private(set) var boxes: [LocatedWord] = []
  @Published private(set) var passage = ""
  @Published private(set) var parts: [String] = []
  @Published private(set) var partOffsets: [Int] = []
  @Published private(set) var readingText = ""
  @Published private(set) var readingBoxes: [LocatedWord] = []
  @Published private(set) var readingVisible = true
  /// Books found on the library page, in the order the page lists them.
  @Published private(set) var books: [Book] = []
  /// The book opened from Books, for titles and covers the page itself does not give.
  var currentBook: Book?
  var viewSize = CGSize(width: 1, height: 1)
  /// Called when the reader moves, so the app can keep the place.
  var placeChanged: ((ReadingPlace) -> Void)?
  var booksChanged: (([Book]) -> Void)?

  private var lastPrint: [UInt8] = []
  private var pendingPrint: [UInt8]?
  private var scanTask: Task<Void, Never>?
  private var lastInspectedLocation = ""
  private var poll: Task<Void, Never>?
  private var refresh: Task<Void, Never>?
  private var turning = false
  private var phaseWatch: AnyCancellable?
  private var lastPage = ""
  private var lastLibraryScan = Date.distantPast
  private static let progressKey = "kindlePageProgress"
  private let log = Logger(subsystem: "com.speechify.local.phone", category: "Kindle")

  override init() {
    let config = WKWebViewConfiguration()
    config.websiteDataStore = .default()
    config.allowsInlineMediaPlayback = true
    webView = WKWebView(frame: .zero, configuration: config)
    super.init()
    webView.navigationDelegate = self
    webView.uiDelegate = self
    webView.allowsBackForwardNavigationGestures = false
    webView.scrollView.contentInsetAdjustmentBehavior = .never
  }

  // MARK: Navigation

  func start(at url: String?) {
    if webView.url == nil {
      var target = Self.library
      if let url, let saved = URL(string: url), saved.host?.hasSuffix("amazon.com") == true { target = saved }
      webView.load(URLRequest(url: target))
    }
    guard poll == nil else { return }
    poll = Task { [weak self] in
      while !Task.isCancelled {
        await self?.inspect()
        await self?.watchForPageChange()
        try? await Task.sleep(for: .seconds(1))
      }
    }
  }

  func openLibrary() {
    books = []
    webView.load(URLRequest(url: Self.library))
  }

  func open(_ book: Book) {
    currentBook = book
    title = book.title
    lastPage = ""
    readingText = ""
    passage = ""
    webView.load(URLRequest(url: book.readerURL))
  }

  var currentURL: String? { webView.url?.absoluteString }

  func stopWatching() {
    phaseWatch?.cancel()
    phaseWatch = nil
    refresh?.cancel()
    refresh = nil
    boxes = []
    readingBoxes = []
    readingText = ""
    lastPrint = []
    pendingPrint = nil
  }

  /// Turn the page from the player's own signal, whichever screen is showing.
  func watch(playback: Playback, autoTurn: @escaping @MainActor () -> Bool, voice: @escaping @MainActor () -> String) {
    guard phaseWatch == nil else { return }
    phaseWatch = playback.$phase.removeDuplicates().receive(on: RunLoop.main).sink { [weak self, weak playback] phase in
      guard let self, let playback, phase == .finished, playback.source == .kindle else { return }
      Task { await self.continueAfterPage(playback: playback, autoTurn: autoTurn(), voice: voice()) }
    }
  }

  // MARK: Page state

  private func inspect() async {
    let script = """
      (function () {
        var loc = document.querySelector('.reading-loc-element');
        var heading = document.querySelector('h1, h2');
        var overlay = Array.from(document.querySelectorAll('[role="dialog"], [role="alertdialog"], [class*="modal"]')).some(function (el) {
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
      overlayShowing = overlay
      if !overlay { scanPageQuietly() }
    }
    let url = value["url"] as? String ?? ""
    onSignIn = url.contains("/ap/")
    onLibrary = url.contains("kindle-library")
    if onLibrary, Date().timeIntervalSince(lastLibraryScan) > 4 { await scrapeLibrary() }
    if !loc.isEmpty, loc != lastInspectedLocation, !busy {
      lastInspectedLocation = loc
      scanPageQuietly()
    }
    let nowInBook = !loc.isEmpty || (url.contains("read.amazon.") && !onLibrary && !onSignIn && url.count > 30)
    inBook = nowInBook
    if let heading = value["title"] as? String, nowInBook, currentBook == nil, heading.count > 2, heading != "Kindle" { title = heading }
    if let range = loc.range(of: #"(\d+)%"#, options: .regularExpression) {
      percent = Double(loc[range].dropLast()).map { $0 / 100 }
    }
  }

  /// Read the library page: covers, titles and ASINs as the page shows them.
  private func scrapeLibrary() async {
    lastLibraryScan = Date()
    let script = """
      (function () {
        var out = [], seen = {};
        var imgs = document.querySelectorAll('img');
        for (var i = 0; i < imgs.length; i++) {
          var img = imgs[i], r = img.getBoundingClientRect();
          if (r.width < 40 || r.height < 60) continue;
          var src = img.currentSrc || img.src || '';
          if (!/amazon|a2z|cloudfront|ssl-images/.test(src)) continue;
          var el = img, asin = '', href = '', title = img.alt || '';
          for (var d = 0; d < 8 && el; d++) {
            var ds = el.getAttribute && (el.getAttribute('data-asin') || el.getAttribute('data-id'));
            if (ds && !asin) asin = ds;
            if (el.tagName === 'A' && el.href && !href) href = el.href;
            if (!title && el.getAttribute) { var t = el.getAttribute('aria-label') || el.getAttribute('title'); if (t) title = t; }
            el = el.parentElement;
          }
          var m = /asin=([A-Z0-9]{10})/i.exec(href) || /\\/([A-Z0-9]{10})(?:[\\/?#]|$)/.exec(href);
          if (!asin && m) asin = m[1];
          if (!asin) { var ids = /([A-Z0-9]{10})/.exec(img.id || (img.parentElement && img.parentElement.id) || ''); if (ids) asin = ids[1]; }
          if (!asin || seen[asin]) continue;
          seen[asin] = 1;
          var card = img.closest('li, [class*="item"], [class*="card"], [class*="book"], a') || img.parentElement;
          var lines = card ? card.innerText.split('\\n').map(function (s) { return s.trim(); }).filter(Boolean) : [];
          if (!title && lines.length) title = lines[0];
          var author = '';
          for (var k = 0; k < lines.length; k++) { if (lines[k] !== title && lines[k].length < 60 && !/%|read|sample/i.test(lines[k])) { author = lines[k]; break; } }
          out.push({ asin: asin, title: title, author: author, cover: src, href: href });
        }
        return out;
      })()
      """
    guard let rows = try? await webView.evaluateJavaScript(script) as? [[String: Any]] else { return }
    let found = rows.compactMap { row -> Book? in
      guard let asin = row["asin"] as? String, let title = row["title"] as? String, !title.isEmpty else { return nil }
      return Book(id: asin, title: title, author: row["author"] as? String ?? "", cover: row["cover"] as? String, url: nil)
    }
    if !found.isEmpty, found != books {
      books = found
      booksChanged?(found)
      log.notice("Library: \(found.count) books")
    }
  }

  func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
    Task { await inspect() }
  }

  func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
    guard let url = action.request.url, let host = url.host else { return .allow }
    let allowed = ["amazon.com", "amazon.co.uk", "amazon.in", "amazon.de", "amazon.ca", "amazon.com.au", "a2z.com",
      "media-amazon.com", "ssl-images-amazon.com", "amazonaws.com", "cloudfront.net"]
    if allowed.contains(where: { host.hasSuffix($0) }) { return .allow }
    if action.navigationType == .linkActivated {
      await UIApplication.shared.open(url)
      return .cancel
    }
    return .allow
  }

  func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration, for action: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
    if let url = action.request.url { webView.load(URLRequest(url: url)) }
    return nil
  }

  // MARK: Recognition

  private func snapshot() async throws -> CGImage {
    let image: UIImage = try await withCheckedThrowingContinuation { continuation in
      webView.takeSnapshot(with: nil) { image, error in
        if let image { continuation.resume(returning: image) } else {
          continuation.resume(throwing: error ?? SpeechError.message("The page could not be captured."))
        }
      }
    }
    guard let cgImage = image.cgImage else { throw SpeechError.message("The page could not be captured.") }
    return cgImage
  }

  func recognisePage() async throws -> KindlePage {
    busy = true
    defer { busy = false }
    let cgImage = try await snapshot()
    let size = viewSize
    let started = Date()
    let page = try await withThrowingTaskGroup(of: KindlePage.self) { group in
      group.addTask(priority: .userInitiated) { try KindlePage.recognise(cgImage, size: size) }
      group.addTask {
        try await Task.sleep(for: .seconds(25))
        throw SpeechError.message("Reading the page took too long. Try again.")
      }
      let first = try await group.next()!
      group.cancelAll()
      return first
    }
    log.notice("Recognised \(page.passage.count) characters in \(Date().timeIntervalSince(started))s")
    if let title = page.title, currentBook == nil { self.title = title }
    if let location = page.location { self.location = location; inBook = true }
    if let percent = page.percent { self.percent = percent }
    return page
  }

  private func watchForPageChange() async {
    guard inBook, !turning, !busy, !overlayShowing else { return }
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

  private func keepBoxesFresh(for passage: String) {
    refresh?.cancel()
    refresh = Task { [weak self] in
      while !Task.isCancelled {
        try? await Task.sleep(for: .milliseconds(2000))
        guard let self, !Task.isCancelled, self.readingText == passage else { return }
        guard let image = try? await self.snapshot() else { continue }
        let size = self.viewSize
        let located = try? await Task.detached(priority: .utility) {
          try PageWordLocator.locate(passage, in: KindlePage.downscale(image, maxWidth: 1600), window: CGRect(origin: .zero, size: size))
        }.value
        guard let located, !Task.isCancelled, self.readingText == passage else { continue }
        let wordCount = max(1, passage.split { !$0.isLetter && !$0.isNumber }.count)
        let share = Double(located.count) / Double(wordCount)
        if share >= 0.3 {
          self.readingBoxes = located
          self.readingVisible = true
        } else {
          self.readingVisible = false
        }
      }
    }
  }

  // MARK: Page turning

  /// Try each way of turning the page until the screen actually changes.
  @discardableResult
  func turnPage() async -> String {
    let before = await fingerprint()
    let attempts: [(String, String)] = [
      ("next button", Self.clickNextScript),
      ("arrow key", Self.jsArrowScript),
      ("swipe", Self.swipeScript),
      ("right margin", Self.rightMarginScript),
      ("show controls", Self.revealControlsScript),
      ("next button", Self.clickNextScript),
    ]
    for (name, script) in attempts {
      _ = try? await webView.evaluateJavaScript(script)
      if await waitForChange(from: before, timeout: 1.6) {
        try? await Task.sleep(for: .milliseconds(500))
        return name
      }
    }
    return "none"
  }

  private static let clickNextScript = """
    (function () {
      var selectors = ['[aria-label="Next page"]', '[aria-label="Next Page"]', '[aria-label="next page"]', 'button[aria-label*="ext page"]', '.chevron.right'];
      for (var i = 0; i < selectors.length; i++) {
        var nodes = document.querySelectorAll(selectors[i]);
        for (var j = 0; j < nodes.length; j++) {
          var r = nodes[j].getBoundingClientRect();
          if (r.width > 0 && r.height > 0) { nodes[j].click(); return 'clicked'; }
        }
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
  private static let swipeScript = """
    (function () {
      var W = innerWidth, H = innerHeight, x0 = W * 0.85, x1 = W * 0.15, y = H * 0.5;
      var target = document.elementFromPoint(x0, y) || document.body;
      function touch(type, x) {
        try {
          var t = new Touch({identifier: 1, target: target, clientX: x, clientY: y, pageX: x, pageY: y});
          var ended = type === 'touchend';
          target.dispatchEvent(new TouchEvent(type, {cancelable: true, bubbles: true, touches: ended ? [] : [t], targetTouches: ended ? [] : [t], changedTouches: [t]}));
        } catch (e) {}
      }
      function ptr(type, x) {
        try { target.dispatchEvent(new PointerEvent(type, {bubbles: true, cancelable: true, clientX: x, clientY: y, pointerId: 1, pointerType: 'touch', isPrimary: true})); } catch (e) {}
      }
      ptr('pointerdown', x0); touch('touchstart', x0);
      for (var i = 1; i <= 6; i++) { var x = x0 + (x1 - x0) * i / 6; ptr('pointermove', x); touch('touchmove', x); }
      ptr('pointerup', x1); touch('touchend', x1);
      return 'swiped';
    })()
    """
  private static let rightMarginScript = """
    (function () {
      var x = window.innerWidth - 16, y = Math.round(window.innerHeight / 2);
      var el = document.elementFromPoint(x, y);
      if (!el) return 'none';
      ['pointerdown', 'pointerup'].forEach(function (type) {
        try { el.dispatchEvent(new PointerEvent(type, {bubbles: true, cancelable: true, clientX: x, clientY: y, pointerId: 1, pointerType: 'touch', isPrimary: true})); } catch (e) {}
      });
      ['mousedown', 'mouseup', 'click'].forEach(function (type) {
        el.dispatchEvent(new MouseEvent(type, {bubbles: true, cancelable: true, clientX: x, clientY: y}));
      });
      return 'margin';
    })()
    """
  private static let revealControlsScript = """
    (function () {
      var x = Math.round(window.innerWidth / 2), y = Math.round(window.innerHeight / 2);
      var el = document.elementFromPoint(x, y);
      if (!el) return 'none';
      ['mousedown', 'mouseup', 'click'].forEach(function (type) {
        el.dispatchEvent(new MouseEvent(type, {bubbles: true, cancelable: true, clientX: x, clientY: y}));
      });
      return 'tapped';
    })()
    """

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
  nonisolated static func similarity(_ a: String, _ b: String) -> Double {
    let wordsA = Set(a.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init))
    let wordsB = Set(b.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init))
    guard !wordsA.isEmpty, !wordsB.isEmpty else { return 0 }
    return Double(wordsA.intersection(wordsB).count) / Double(wordsA.union(wordsB).count)
  }

  // MARK: Reading

  private func scanPageQuietly() {
    scanTask?.cancel()
    scanTask = Task { [weak self] in
      try? await Task.sleep(for: .milliseconds(600))
      guard let self, !Task.isCancelled, !self.busy, !self.overlayShowing, self.inBook else { return }
      guard let page = try? await self.recognisePage(), page.passage.count >= 40 else { return }
      guard !Task.isCancelled else { return }
      self.adopt(page)
    }
  }

  private func adopt(_ page: KindlePage) {
    passage = page.passage
    boxes = page.words
    parts = TextChunks.split(page.passage)
    partOffsets = Playback.offsets(of: parts, in: page.passage)
  }

  private func beginReading(_ page: KindlePage) {
    adopt(page)
    readingText = page.passage
    readingBoxes = page.words
    readingVisible = true
    lastPage = page.passage
    keepBoxesFresh(for: page.passage)
  }

  var visibleIsReading: Bool {
    !readingText.isEmpty && (passage == readingText || Self.similarity(passage, readingText) >= 0.6)
  }

  private func pageKey(_ text: String) -> String {
    bookID + "|" + (location.isEmpty ? String(text.prefix(120)) : location)
  }

  private var progress: [String: Int] {
    get { UserDefaults.standard.dictionary(forKey: Self.progressKey) as? [String: Int] ?? [:] }
    set {
      var trimmed = newValue
      if trimmed.count > 400 { trimmed = Dictionary(uniqueKeysWithValues: Array(trimmed).suffix(300)) }
      UserDefaults.standard.set(trimmed, forKey: Self.progressKey)
    }
  }

  func rememberProgress(part: Int, of count: Int) {
    guard !passage.isEmpty else { return }
    var all = progress
    if part + 1 >= count { all.removeValue(forKey: pageKey(passage)) } else { all[pageKey(passage)] = part }
    progress = all
    placeChanged?(place(part: part, parts: count))
  }

  /// Read the page on screen, from a chosen part, or from where it was left off.
  func readPage(playback: Playback, voice: String, from chosen: Int? = nil) async {
    guard !turning else { return }
    do {
      let page: KindlePage
      if chosen != nil, !passage.isEmpty, !parts.isEmpty {
        page = KindlePage(title: title, location: location, percent: percent, passage: passage, words: boxes)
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
      let resume = chosen ?? progress[pageKey(text)] ?? 0
      try playback.readPassage(text, source: .kindle, startingAt: resume, voice: voice)
      placeChanged?(place(part: resume, parts: parts.count))
    } catch {
      notice = error.localizedDescription
    }
  }

  func continueAfterPage(playback: Playback, autoTurn: Bool, voice: String) async {
    guard autoTurn, !turning else { return }
    turning = true
    defer { turning = false }
    var page: KindlePage?
    if !passage.isEmpty, !visibleIsReading {
      page = try? await recognisePage()
    } else {
      let how = await turnPage()
      log.notice("Page turn via \(how)")
      guard how != "none" else {
        notice = "Couldn't turn the page. Swipe to the next page, then tap play."
        return
      }
      await inspect()
      page = try? await recognisePage()
    }
    guard let page else { notice = "Couldn't read the next page."; return }
    let text = page.passage
    guard text.count >= 40 else { notice = "Nothing readable on the next page."; return }
    guard Self.similarity(text, lastPage) < 0.6 else { notice = "Kindle is still showing the same page."; return }
    beginReading(page)
    do {
      try playback.readPassage(text, source: .kindle, startingAt: 0, voice: voice)
      placeChanged?(place(part: 0, parts: parts.count))
    } catch { notice = error.localizedDescription }
  }

  var bookID: String {
    if let book = currentBook { return book.id }
    if let url = webView.url, let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
      let asin = components.queryItems?.first(where: { $0.name == "asin" || $0.name == "pa" })?.value, !asin.isEmpty
    { return asin }
    return title.lowercased().replacingOccurrences(of: " ", with: "-")
  }

  private func place(part: Int, parts: Int) -> ReadingPlace {
    ReadingPlace(
      bookID: bookID, title: currentBook?.title ?? title, author: currentBook?.author ?? "", cover: currentBook?.cover,
      location: location, percent: percent, part: part, parts: parts, url: currentURL, updated: Date())
  }

  // MARK: Marks over the page

  nonisolated static func lineStrips(_ rects: [CGRect]) -> [CGRect] {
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

  func strips(forPart part: Int) -> [CGRect] {
    guard parts.indices.contains(part), partOffsets.indices.contains(part) else { return [] }
    let range = NSRange(location: partOffsets[part], length: parts[part].utf16.count)
    return Self.lineStrips(boxes.filter { NSIntersectionRange($0.range, range).length > 0 }.map(\.bounds))
  }

  func part(at point: CGPoint) -> Int? {
    for part in parts.indices {
      if strips(forPart: part).contains(where: { $0.insetBy(dx: -4, dy: -3).contains(point) }) { return part }
    }
    return nil
  }

  func marks(playback: Playback) -> (part: [CGRect], word: CGRect?) {
    guard playback.hasSession, playback.source == .kindle, readingVisible, visibleIsReading,
      playback.text == readingText, playback.chunkOffsets.indices.contains(playback.index)
    else { return ([], nil) }
    let start = playback.chunkOffsets[playback.index]
    let partRange = NSRange(location: start, length: playback.currentText.utf16.count)
    let part = Self.lineStrips(readingBoxes.filter { NSIntersectionRange($0.range, partRange).length > 0 }.map(\.bounds))
    var word: CGRect?
    if let range = playback.wordRange {
      let absolute = NSRange(location: start + range.location, length: range.length)
      let hits = readingBoxes.filter { NSIntersectionRange($0.range, absolute).length > 0 }.map(\.bounds)
      if let first = hits.first { word = hits.dropFirst().reduce(first) { $0.union($1) } }
    }
    return (part, word)
  }
}

struct KindleWebView: UIViewRepresentable {
  let reader: KindleReader
  func makeUIView(context: Context) -> WKWebView { reader.webView }
  func updateUIView(_ view: WKWebView, context: Context) {}
}
