// Copied from macos/Sources/SpeechifyDesktop/PageText.swift; Vision behaves the same on iOS.
import CoreGraphics
import DesktopCore
import Foundation
import Vision

struct LocatedWord: Sendable {
  let range: NSRange
  let bounds: CGRect  // Top-left origin, in the coordinate space the caller asked for.
}

enum PageWordLocator {
  private static let tokens = try! NSRegularExpression(pattern: #"[\p{L}\p{M}\p{N}]+"#)

  /// Locate unambiguous runs of words, including passages wrapped onto new lines.
  static func locate(_ passage: String, in image: CGImage, window: CGRect) throws -> [LocatedWord] {
    let request = VNRecognizeTextRequest()
    request.recognitionLevel = .fast
    request.usesLanguageCorrection = false
    request.minimumTextHeight = 0.004
    try VNImageRequestHandler(cgImage: image).perform([request])
    let fullRange = NSRange(passage.startIndex..., in: passage)
    let ranges = tokens.matches(in: passage, range: fullRange).map(\.range)
    let needle = ranges.map { (passage as NSString).substring(with: $0).lowercased() }
    guard !needle.isEmpty else { return [] }
    var visible: [(text: String, candidate: VNRecognizedText, range: Range<String.Index>)] = []
    for observation in request.results ?? [] {
      guard let line = observation.topCandidates(1).first else { continue }
      let string = line.string
      for token in tokens.matches(in: string, range: NSRange(string.startIndex..., in: string)) {
        guard let range = Range(token.range, in: string) else { continue }
        visible.append((String(string[range]).lowercased(), line, range))
      }
    }
    // A WPS gutter icon or an OCR typo can interrupt the paragraph. Match each
    // visible run by its surrounding words. Ambiguous phrases receive no mark.
    let starts = Dictionary(grouping: visible.indices, by: { visible[$0].text })
    let minimum = min(3, needle.count)
    var best = Array(repeating: 0, count: needle.count)
    var matched = Array<Int?>(repeating: nil, count: needle.count)
    for i in needle.indices {
      for j in starts[needle[i]] ?? [] {
        if i > 0 && j > 0 && needle[i-1] == visible[j-1].text { continue }
        var n = 1
        while i+n < needle.count && j+n < visible.count && needle[i+n] == visible[j+n].text { n += 1 }
        guard n >= minimum else { continue }
        for k in 0..<n {
          if n > best[i+k] { best[i+k] = n; matched[i+k] = j+k }
          else if n == best[i+k], matched[i+k] != j+k { matched[i+k] = nil }
        }
      }
    }
    return try ranges.enumerated().compactMap { offset, range in
      guard let index = matched[offset] else { return nil }
      let token = visible[index]
      guard let box = try token.candidate.boundingBox(for: token.range)?.boundingBox else { return nil }
      let rect = CGRect(x: window.minX + box.minX * window.width, y: window.minY + (1 - box.maxY) * window.height,
        width: box.width * window.width, height: box.height * window.height)
      return LocatedWord(range: range, bounds: rect)
    }
  }
}

/// One Kindle page as recognised from a snapshot of the reader.
struct KindlePage: Sendable {
  var title: String?
  var location: String?
  var percent: Double?
  var passage: String
  var words: [LocatedWord]
  /// The view size the word boxes were measured for.
  var size: CGSize = .zero

  /// This page's word boxes, re-addressed to `text`: an earlier reading of the same
  /// page whose wording differs here and there (the page was laid out again, or a
  /// word was recognised differently). Words the two readings share keep a box.
  func words(onto text: String) -> [LocatedWord] {
    func ranges(_ string: String) -> [NSRange] {
      Self.tokens.matches(in: string, range: NSRange(string.startIndex..., in: string)).map(\.range)
    }
    let target = ranges(text)
    let source = ranges(passage)
    let pairs = WordAlignment.pairs(
      target.map { (text as NSString).substring(with: $0) }, source.map { (passage as NSString).substring(with: $0) })
    var result: [LocatedWord] = []
    var next = 0  // Boxes are in reading order, as are the pairs.
    for (to, from) in pairs {
      while next < words.count, NSMaxRange(words[next].range) <= source[from].location { next += 1 }
      var index = next
      while index < words.count, words[index].range.location < NSMaxRange(source[from]) {
        result.append(LocatedWord(range: target[to], bounds: words[index].bounds))
        index += 1
      }
    }
    return result
  }

  private static let tokens = try! NSRegularExpression(pattern: #"[\p{L}\p{M}\p{N}]+['’]?[\p{L}\p{M}\p{N}]*"#)
  private static let chrome: [String] = ["kindle library", "learning reading speed", "sign in", "library"]

  /// Recognise the text on a Kindle for Web page. Handles the one- and two-column
  /// layouts, keeps reading order inside each column, and separates Kindle's own
  /// header and footer from the book.
  static func recognise(_ source: CGImage, size: CGSize, level: VNRequestTextRecognitionLevel = .accurate) throws -> KindlePage {
    let image = downscale(source, maxWidth: 1600)
    let request = VNRecognizeTextRequest()
    request.recognitionLevel = level
    request.usesLanguageCorrection = level == .accurate
    request.minimumTextHeight = 0.006
    try VNImageRequestHandler(cgImage: image).perform([request])

    /// One recognised line: its text and each word's range (in `text`) and box.
    struct Line {
      var box: CGRect
      var text: String
      var tokens: [(range: NSRange, box: CGRect)]
    }
    func line(from candidate: VNRecognizedText, box: CGRect) -> Line {
      let string = candidate.string
      var tokens: [(NSRange, CGRect)] = []
      for match in KindlePage.tokens.matches(in: string, range: NSRange(string.startIndex..., in: string)) {
        guard let swiftRange = Range(match.range, in: string),
          let word = try? candidate.boundingBox(for: swiftRange)?.boundingBox
        else { continue }
        tokens.append((match.range, word))
      }
      return Line(box: box, text: string, tokens: tokens)
    }
    /// Cut a line at a token boundary, keeping punctuation with the words it follows.
    func split(_ line: Line, before index: Int) -> (Line, Line) {
      let cut = line.tokens[index].range.location
      let ns = line.text as NSString
      let leftText = ns.substring(to: cut).trimmingCharacters(in: .whitespaces)
      let rightText = ns.substring(from: cut)
      let leftTokens = line.tokens[..<index].map { ($0.range, $0.box) }
      let rightTokens = line.tokens[index...].map { (NSRange(location: $0.range.location - cut, length: $0.range.length), $0.box) }
      let leftBox = leftTokens.map(\.1).reduce(leftTokens.first?.1 ?? line.box) { $0.union($1) }
      let rightBox = rightTokens.map(\.1).reduce(rightTokens.first?.1 ?? line.box) { $0.union($1) }
      return (Line(box: leftBox, text: leftText, tokens: leftTokens), Line(box: rightBox, text: rightText, tokens: rightTokens))
    }

    var header: [Line] = []
    var footer: [Line] = []
    var body: [Line] = []
    for observation in request.results ?? [] {
      guard let candidate = observation.topCandidates(1).first else { continue }
      let text = candidate.string.trimmingCharacters(in: .whitespaces)
      guard !text.isEmpty else { continue }
      let line = line(from: candidate, box: observation.boundingBox)
      // Kindle's own header and footer are short, centred or edge-hugging lines; a long
      // line in the top band is book text whose toolbar has been hidden.
      let centred = abs(line.box.midX - 0.5) < 0.08
      let short = (line.box.width < 0.35 && centred) || line.box.width < 0.2
      let lower = text.lowercased()
      let isChrome = chrome.contains(lower) || lower.hasPrefix("learning reading")
        || text.range(of: #"^(Page|Location|Loc\.?)\s*[\d,]+"#, options: [.regularExpression, .caseInsensitive]) != nil
        || text.range(of: #"^\d{1,3}\s*%$"#, options: .regularExpression) != nil
      if line.box.minY > 0.925 && (short || isChrome) { header.append(line) }
      else if line.box.maxY < 0.085 && (short || isChrome) { footer.append(line) }
      else { body.append(line) }
    }

    var page = KindlePage(passage: "", words: [])
    page.title = header.map { $0.text.trimmingCharacters(in: .whitespaces) }
      .filter { text in !chrome.contains(text.lowercased()) && text.count > 2 && text.rangeOfCharacter(from: .letters) != nil }
      .max { $0.count < $1.count }
      .map { $0 == $0.uppercased() ? $0.capitalized : $0 }
    let footerText = footer.map(\.text).joined(separator: " ")
    if let range = footerText.range(of: #"(Page|Location|Loc\.?)\s*[\d,]+\s*(of|/)\s*[\d,]+"#, options: [.regularExpression, .caseInsensitive]) {
      page.location = String(footerText[range])
    }
    if let range = footerText.range(of: #"\d{1,3}\s*%"#, options: .regularExpression) {
      page.percent = Double(footerText[range].filter(\.isNumber)).map { $0 / 100 }
    }

    // Two columns when a clear left group and right group both exist. A line that
    // Vision joined across the gutter is cut at the first word past the middle.
    var lines = body.filter { $0.text.trimmingCharacters(in: .whitespaces).count > 1 && !chrome.contains($0.text.lowercased()) }
    let spanning = lines.filter { $0.box.minX < 0.45 && $0.box.maxX > 0.55 }
    let narrowLeft = lines.filter { $0.box.maxX < 0.52 }
    let narrowRight = lines.filter { $0.box.minX > 0.48 }
    let twoColumns = narrowLeft.count >= 3 && narrowRight.count >= 3 && narrowLeft.count + narrowRight.count + spanning.count >= lines.count - 1
    if twoColumns {
      var cut: [Line] = []
      for line in lines {
        if line.box.minX < 0.45 && line.box.maxX > 0.55,
          let index = line.tokens.firstIndex(where: { $0.box.minX > 0.5 }), index > 0
        {
          let (left, right) = split(line, before: index)
          cut.append(left)
          cut.append(right)
        } else {
          cut.append(line)
        }
      }
      lines = cut
    }
    let ordered: [Line]
    if twoColumns {
      let left = lines.filter { $0.box.midX < 0.5 }.sorted { $0.box.midY > $1.box.midY }
      let right = lines.filter { $0.box.midX >= 0.5 }.sorted { $0.box.midY > $1.box.midY }
      ordered = left + right
    } else {
      ordered = lines.sorted { $0.box.midY > $1.box.midY }
    }

    var passage = ""
    var words: [LocatedWord] = []
    var previousEndedWithHyphen = false
    for line in ordered {
      var used = line.text.trimmingCharacters(in: .whitespaces)
      let endsWithHyphen = used.hasSuffix("-") && used.count > 1
      if endsWithHyphen { used.removeLast() }
      if !passage.isEmpty && !previousEndedWithHyphen { passage += " " }
      let lineStart = passage.utf16.count
      passage += used
      previousEndedWithHyphen = endsWithHyphen
      let trimmedLeading = line.text.prefix { $0 == " " }.count
      for token in line.tokens {
        let location = token.range.location - trimmedLeading
        guard location >= 0, location + token.range.length <= used.utf16.count else { continue }
        let rect = CGRect(
          x: token.box.minX * size.width, y: (1 - token.box.maxY) * size.height,
          width: token.box.width * size.width, height: token.box.height * size.height)
        words.append(LocatedWord(range: NSRange(location: lineStart + location, length: token.range.length), bounds: rect))
      }
    }
    page.passage = passage
    page.words = words
    page.size = size
    return page
  }

  static func downscale(_ image: CGImage, maxWidth: Int) -> CGImage {
    guard image.width > maxWidth else { return image }
    let factor = Double(maxWidth) / Double(image.width)
    let width = maxWidth
    let height = Int(Double(image.height) * factor)
    guard let context = CGContext(
      data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
    else { return image }
    context.interpolationQuality = .high
    context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
    return context.makeImage() ?? image
  }
}
