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

  /// One recognised stretch of a text line: its text and each word's range (in `text`)
  /// and box. Boxes are fractions of the whole page, origin at the bottom left.
  private struct Line {
    var box: CGRect
    var text: String
    var tokens: [(range: NSRange, box: CGRect)]

    /// Cut at a token boundary, keeping punctuation with the words it follows.
    func split(before index: Int) -> (Line, Line) {
      let cut = tokens[index].range.location
      let ns = text as NSString
      let leftTokens = Array(tokens[..<index])
      let rightTokens = tokens[index...].map { (range: NSRange(location: $0.range.location - cut, length: $0.range.length), box: $0.box) }
      let leftBox = leftTokens.map(\.box).reduce(leftTokens.first?.box ?? box) { $0.union($1) }
      let rightBox = rightTokens.map(\.box).reduce(rightTokens.first?.box ?? box) { $0.union($1) }
      return (
        Line(box: leftBox, text: ns.substring(to: cut).trimmingCharacters(in: .whitespaces), tokens: leftTokens),
        Line(box: rightBox, text: ns.substring(from: cut), tokens: rightTokens)
      )
    }

    /// The stretches of one text line, left to right, as a single line.
    static func joined(_ pieces: [Line]) -> Line {
      var result = Line(box: pieces[0].box, text: "", tokens: [])
      for piece in pieces {
        let leading = piece.text.prefix { $0 == " " }.utf16.count
        let text = piece.text.trimmingCharacters(in: .whitespaces)
        if !result.text.isEmpty { result.text += " " }
        let start = result.text.utf16.count - leading
        result.text += text
        result.box = result.box.union(piece.box)
        for token in piece.tokens where token.range.location >= leading && start + NSMaxRange(token.range) <= result.text.utf16.count {
          result.tokens.append((NSRange(location: start + token.range.location, length: token.range.length), token.box))
        }
      }
      return result
    }
  }

  /// Run the recogniser over `image`, which shows the part `region` of the page.
  private static func read(_ image: CGImage, level: VNRequestTextRecognitionLevel, region: CGRect = CGRect(x: 0, y: 0, width: 1, height: 1)) throws -> [Line] {
    let request = VNRecognizeTextRequest()
    request.recognitionLevel = level
    request.usesLanguageCorrection = level == .accurate
    request.minimumTextHeight = region.height >= 1 ? 0.006 : 0
    try VNImageRequestHandler(cgImage: image).perform([request])
    func placed(_ box: CGRect) -> CGRect {
      CGRect(
        x: region.minX + box.minX * region.width, y: region.minY + box.minY * region.height,
        width: box.width * region.width, height: box.height * region.height)
    }
    var lines: [Line] = []
    for observation in request.results ?? [] {
      guard let candidate = observation.topCandidates(1).first else { continue }
      let string = candidate.string
      guard !string.trimmingCharacters(in: .whitespaces).isEmpty else { continue }
      var tokens: [(NSRange, CGRect)] = []
      for match in tokens_(in: string) {
        guard let range = Range(match, in: string), let word = try? candidate.boundingBox(for: range)?.boundingBox else { continue }
        tokens.append((match, placed(word)))
      }
      lines.append(Line(box: placed(observation.boundingBox), text: string, tokens: tokens))
    }
    return lines
  }

  private static func tokens_(in string: String) -> [NSRange] {
    tokens.matches(in: string, range: NSRange(string.startIndex..., in: string)).map(\.range)
  }

  /// Places on the page that carry print but that no recognised line accounts for.
  /// The recogniser passes over whole lines and line ends now and then, depending on
  /// nothing more than how the page sits in the picture; the pixels show where.
  /// Returned as fractions of the page, origin at the bottom left, with a little margin.
  private static func unreadPrint(in image: CGImage, besides lines: [Line]) -> [CGRect] {
    let width = image.width
    let height = image.height
    guard !lines.isEmpty, width > 8, height > 8,
      let context = CGContext(
        data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width,
        space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue)
    else { return [] }
    context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
    guard let data = context.data else { return [] }
    let grey = UnsafeBufferPointer(start: data.assumingMemoryBound(to: UInt8.self), count: width * height)  // Rows run top to bottom.

    // The paper is the commonest shade; print stands well clear of it in any Kindle theme.
    var shades = [Int](repeating: 0, count: 256)
    for value in grey { shades[Int(value)] += 1 }
    let paper = shades.indices.max { shades[$0] < shades[$1] } ?? 255
    let heights = lines.map { $0.box.height * CGFloat(height) }.sorted()
    let lineHeight = max(6, Int(heights[heights.count / 2]))

    // Print inside or right beside a recognised line is accounted for.
    var read = [Bool](repeating: false, count: width * height)
    var top = height, bottom = 0, left = width, right = 0
    for line in lines {
      let x0 = max(0, Int(line.box.minX * CGFloat(width)) - lineHeight / 2)
      let x1 = min(width - 1, Int(line.box.maxX * CGFloat(width)) + lineHeight / 2)
      let y0 = max(0, Int((1 - line.box.maxY) * CGFloat(height)) - lineHeight / 6)
      let y1 = min(height - 1, Int((1 - line.box.minY) * CGFloat(height)) + lineHeight / 6)
      guard x0 <= x1, y0 <= y1 else { continue }
      for y in y0...y1 { for x in x0...x1 { read[y * width + x] = true } }
      top = min(top, y0); bottom = max(bottom, y1); left = min(left, x0); right = max(right, x1)
    }
    // Look a few lines beyond what was read, where a first or last line may have been passed over.
    top = max(0, top - lineHeight * 3); bottom = min(height - 1, bottom + lineHeight * 3)
    left = max(0, left - lineHeight * 2); right = min(width - 1, right + lineHeight * 2)
    guard top < bottom, left < right else { return [] }
    func unread(_ x: Int, _ y: Int) -> Bool { !read[y * width + x] && abs(Int(grey[y * width + x]) - paper) > 70 }
    func printed(_ y: Int) -> Bool { (left...right).contains { unread($0, y) } }
    // Never stop halfway up a line: half a line reads as nonsense.
    while top > 0, printed(top) { top -= 1 }
    while bottom < height - 1, printed(bottom) { bottom += 1 }

    var found: [CGRect] = []
    var y = top
    while y <= bottom {
      // A band of rows that all carry unread print.
      guard printed(y) else { y += 1; continue }
      var end = y
      while end + 1 <= bottom, printed(end + 1) { end += 1 }
      // Within the band, stretches of print with no wide gap between them.
      var columns: [Int] = []
      for x in left...right where (y...end).contains(where: { unread(x, $0) }) { columns.append(x) }
      var runs: [ClosedRange<Int>] = []
      for x in columns {
        if let last = runs.last, x - last.upperBound <= lineHeight * 6 / 5 { runs[runs.count - 1] = last.lowerBound...x } else { runs.append(x...x) }
      }
      for run in runs {
        let rows = (y...end).filter { row in run.contains(where: { unread($0, row) }) }
        guard let first = rows.first, let last = rows.last else { continue }
        // Anything smaller than a short word is a stray mark: an accent, a comma, a quote.
        guard last - first + 1 >= lineHeight * 9 / 20, run.count >= lineHeight * 2 / 5 else { continue }
        let x0 = max(0, run.lowerBound - lineHeight), x1 = min(width, run.upperBound + 1 + lineHeight)
        let y0 = max(0, first - lineHeight / 3), y1 = min(height, last + 1 + lineHeight / 3)
        found.append(CGRect(
          x: CGFloat(x0) / CGFloat(width), y: 1 - CGFloat(y1) / CGFloat(height),
          width: CGFloat(x1 - x0) / CGFloat(width), height: CGFloat(y1 - y0) / CGFloat(height)))
      }
      y = end + 1
    }
    return Array(found.prefix(40))
  }

  /// A strip of print cut into pieces no wider than twelve times its height, each cut
  /// in the middle of a space between words. Rectangles in the strip's own pixels.
  private static func parts(of strip: CGImage) -> [CGRect] {
    let width = strip.width
    let height = strip.height
    let whole = [CGRect(x: 0, y: 0, width: width, height: height)]
    let count = Int((Double(width) / Double(max(1, height) * 12)).rounded(.up))
    guard count > 1,
      let context = CGContext(
        data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width,
        space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue)
    else { return whole }
    context.draw(strip, in: CGRect(x: 0, y: 0, width: width, height: height))
    guard let data = context.data else { return whole }
    let grey = UnsafeBufferPointer(start: data.assumingMemoryBound(to: UInt8.self), count: width * height)
    var shades = [Int](repeating: 0, count: 256)
    for value in grey { shades[Int(value)] += 1 }
    let paper = shades.indices.max { shades[$0] < shades[$1] } ?? 255
    let blank = (0..<width).map { x in !(0..<height).contains { abs(Int(grey[$0 * width + x]) - paper) > 70 } }
    var edges = [0]
    for part in 1..<count {
      // The widest space within reach of an even cut.
      let target = width * part / count
      let reach = width / count / 3
      var best = (width: 0, middle: target)
      var x = max(edges[edges.count - 1] + 1, target - reach)
      let limit = min(width - 1, target + reach)
      while x < limit {
        guard blank[x] else { x += 1; continue }
        var end = x
        while end + 1 < limit, blank[end + 1] { end += 1 }
        if end - x + 1 > best.width { best = (end - x + 1, (x + end) / 2) }
        x = end + 1
      }
      edges.append(best.middle)
    }
    edges.append(width)
    return zip(edges, edges.dropFirst()).filter { $0.1 > $0.0 }.map { CGRect(x: $0.0, y: 0, width: $0.1 - $0.0, height: height) }
  }

  /// Every line the recogniser can be brought to read: the page as a whole first,
  /// then each place where print was passed over, on its own.
  private static func lines(of source: CGImage, level: VNRequestTextRecognitionLevel) throws -> [Line] {
    let image = downscale(source, maxWidth: 1600)
    var lines = try read(image, level: level)
    var tried: [CGRect] = []
    for _ in 0..<3 {
      let gaps = unreadPrint(in: image, besides: lines).filter { gap in
        // A place that gave nothing once will give nothing again.
        !tried.contains { $0.intersection(gap).width * $0.intersection(gap).height > 0.5 * gap.width * gap.height }
      }
      guard !gaps.isEmpty else { break }
      tried += gaps
      for gap in gaps {
        let pixels = CGRect(
          x: gap.minX * CGFloat(source.width), y: (1 - gap.maxY) * CGFloat(source.height),
          width: gap.width * CGFloat(source.width), height: gap.height * CGFloat(source.height)
        ).integral
        guard let strip = source.cropping(to: pixels) else { continue }
        // A long line is what the recogniser passes over; a few words at a time it reads.
        for part in parts(of: strip) {
          let frame = part.offsetBy(dx: pixels.minX, dy: pixels.minY)
          guard let piece = source.cropping(to: frame) else { continue }
          let region = CGRect(
            x: frame.minX / CGFloat(source.width), y: 1 - frame.maxY / CGFloat(source.height),
            width: frame.width / CGFloat(source.width), height: frame.height / CGFloat(source.height))
          for line in try read(piece, level: level, region: region) {
            // The margin of a piece can show part of a line that is already read.
            let known = lines.contains { $0.box.intersection(line.box).width * $0.box.intersection(line.box).height > 0.4 * line.box.width * line.box.height }
            if !known { lines.append(line) }
          }
        }
      }
    }
    return lines
  }

  /// Recognise the text on a Kindle for Web page. Handles the one- and two-column
  /// layouts, keeps reading order inside each column, and separates Kindle's own
  /// header and footer from the book.
  static func recognise(_ source: CGImage, size: CGSize, level: VNRequestTextRecognitionLevel = .accurate) throws -> KindlePage {
    var header: [Line] = []
    var footer: [Line] = []
    var body: [Line] = []
    for line in try lines(of: source, level: level) {
      let text = line.text.trimmingCharacters(in: .whitespaces)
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
    var lines = body.filter { !chrome.contains($0.text.trimmingCharacters(in: .whitespaces).lowercased()) }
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
          let (left, right) = line.split(before: index)
          cut.append(left)
          cut.append(right)
        } else {
          cut.append(line)
        }
      }
      lines = cut
    }
    /// Top to bottom; stretches of the same text line go left to right and become one line.
    func rows(_ pieces: [Line]) -> [Line] {
      var rows: [[Line]] = []
      for piece in pieces.sorted(by: { $0.box.midY > $1.box.midY }) {
        if let last = rows.last?.last, abs(last.box.midY - piece.box.midY) < min(last.box.height, piece.box.height) * 0.5 {
          rows[rows.count - 1].append(piece)
        } else {
          rows.append([piece])
        }
      }
      return rows.map { row in
        let pieces = row.sorted { $0.box.minX < $1.box.minX }
        // A letter or two standing well apart from the rest of its line is not part of it:
        // the edge of a neighbouring column, or one of Kindle's own controls.
        let kept = pieces.enumerated().filter { index, piece in
          guard pieces.count > 1, piece.text.trimmingCharacters(in: .whitespaces).count <= 2 else { return true }
          let reach = piece.box.height * 2.5 * size.height / max(size.width, 1)
          let before = index > 0 ? piece.box.minX - pieces[index - 1].box.maxX : .infinity
          let after = index + 1 < pieces.count ? pieces[index + 1].box.minX - piece.box.maxX : .infinity
          return min(before, after) <= reach
        }.map(\.element)
        return Line.joined(kept)
      }
    }
    let ordered = (twoColumns ? rows(lines.filter { $0.box.midX < 0.5 }) + rows(lines.filter { $0.box.midX >= 0.5 }) : rows(lines))
      .filter { $0.text.count > 1 }

    var passage = ""
    var words: [LocatedWord] = []
    var previousEndedWithHyphen = false
    for line in ordered {
      var used = line.text
      let endsWithHyphen = used.hasSuffix("-") && used.count > 1
      if endsWithHyphen { used.removeLast() }
      if !passage.isEmpty && !previousEndedWithHyphen { passage += " " }
      let lineStart = passage.utf16.count
      passage += used
      previousEndedWithHyphen = endsWithHyphen
      for token in line.tokens {
        guard NSMaxRange(token.range) <= used.utf16.count else { continue }
        let rect = CGRect(
          x: token.box.minX * size.width, y: (1 - token.box.maxY) * size.height,
          width: token.box.width * size.width, height: token.box.height * size.height)
        words.append(LocatedWord(range: NSRange(location: lineStart + token.range.location, length: token.range.length), bounds: rect))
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
