// Copied from macos/Sources/DesktopCore/Workspace.swift so both apps split text the same way.
import Foundation

enum TextChunks {
  /// For each chunk, whether the source text had a line break in the gap before it.
  /// The first chunk is never a break. Chunks are located in order within `text`.
  static func paragraphBreaks(in text: String, chunks: [String]) -> [Bool] {
    var result: [Bool] = []
    var cursor = text.startIndex
    for chunk in chunks {
      guard let range = text.range(of: chunk, range: cursor..<text.endIndex) else {
        result.append(false)
        continue
      }
      let gap = text[cursor..<range.lowerBound]
      result.append(!result.isEmpty && gap.contains { $0.isNewline })
      cursor = range.upperBound
    }
    return result
  }

  /// Every part stays within 240 UTF-16 units (the reader's limit) and, wherever the
  /// text allows, ends at a sentence boundary so the voice's intonation resets where a
  /// reader would pause. Paragraph breaks always end a part. A sentence longer than the
  /// limit is cut at clause boundaries, and only then at spaces. Every part is a literal
  /// substring of the source, so callers can locate it with range(of:).
  static let limit = 240

  static func split(_ text: String) -> [String] {
    var result: [String] = []
    for line in text.split(omittingEmptySubsequences: true, whereSeparator: \.isNewline) {
      let paragraph = String(line).trimmingCharacters(in: .whitespaces)
      guard !paragraph.isEmpty else { continue }
      result += pack(paragraph, pieces: sentenceRanges(in: paragraph)) { sentence in
        pack(sentence, pieces: clauseRanges(in: sentence)) { clause in packWords(clause) }
      }
    }
    return result
  }

  /// Join consecutive pieces of `text` while they fit; a piece that never fits is handed to `overflow`.
  private static func pack(_ text: String, pieces: [Range<String.Index>], overflow: (String) -> [String]) -> [String] {
    var result: [String] = []
    var open: Range<String.Index>?
    func flush() {
      if let range = open {
        let part = String(text[range]).trimmingCharacters(in: .whitespaces)
        if !part.isEmpty { result.append(part) }
      }
      open = nil
    }
    for piece in pieces {
      let candidate = (open?.lowerBound ?? piece.lowerBound)..<piece.upperBound
      if fits(text[candidate]) {
        open = candidate
        continue
      }
      flush()
      if fits(text[piece]) {
        open = piece
      } else {
        result += overflow(String(text[piece]).trimmingCharacters(in: .whitespaces))
      }
    }
    flush()
    return result
  }

  private static func fits(_ text: Substring) -> Bool {
    text.trimmingCharacters(in: .whitespaces).utf16.count <= limit
  }

  private static let abbreviations: Set<String> = [
    "mr", "mrs", "ms", "dr", "prof", "sr", "jr", "st", "vs", "etc", "no", "fig", "inc", "ltd", "co",
    "e.g", "i.e", "u.s", "u.k", "a.m", "p.m", "ph.d",
  ]

  /// Ranges of sentences: text up to a terminator (. ! ? …) plus closing quotes, followed by a space.
  static func sentenceRanges(in text: String) -> [Range<String.Index>] {
    var ranges: [Range<String.Index>] = []
    var start = text.startIndex
    var index = text.startIndex
    while index < text.endIndex {
      let character = text[index]
      var next = text.index(after: index)
      guard ".!?…".contains(character) else { index = next; continue }
      // Swallow runs like "?!" or "..." and closing quotes or brackets.
      while next < text.endIndex, ".!?…".contains(text[next]) { next = text.index(after: next) }
      while next < text.endIndex, "\"'”’)]".contains(text[next]) { next = text.index(after: next) }
      let atEnd = next == text.endIndex
      guard atEnd || text[next].isWhitespace else { index = next; continue }
      if character == ".", isAbbreviation(before: index, in: text, from: start) { index = next; continue }
      ranges.append(start..<next)
      start = next
      index = next
    }
    if start < text.endIndex { ranges.append(start..<text.endIndex) }
    return ranges
  }

  /// "Mr." and initials like "J." never end a sentence.
  private static func isAbbreviation(before period: String.Index, in text: String, from start: String.Index) -> Bool {
    var wordStart = period
    while wordStart > start {
      let previous = text.index(before: wordStart)
      if text[previous].isWhitespace || text[previous] == "(" || text[previous] == "\"" { break }
      wordStart = previous
    }
    let word = text[wordStart..<period].lowercased()
    if word.count == 1, word.first?.isLetter == true { return true }
    return abbreviations.contains(word)
  }

  /// Ranges of clauses: text up to ; : — – , followed by a space.
  static func clauseRanges(in text: String) -> [Range<String.Index>] {
    var ranges: [Range<String.Index>] = []
    var start = text.startIndex
    var index = text.startIndex
    while index < text.endIndex {
      let next = text.index(after: index)
      if ";:—–,".contains(text[index]), next < text.endIndex, text[next].isWhitespace {
        ranges.append(start..<next)
        start = next
      }
      index = next
    }
    if start < text.endIndex { ranges.append(start..<text.endIndex) }
    return ranges
  }

  // Bound both Python's Unicode count and DOM/Swift UTF-16 offsets to 240.
  // Splitting on Character boundaries preserves emoji and composed characters.
  private static func packWords(_ text: String) -> [String] {
    var result: [String] = []
    var pending = text.trimmingCharacters(in: .whitespacesAndNewlines)
    while !pending.isEmpty {
      var end = pending.startIndex
      var breakAt: String.Index?
      var size = 0
      while end < pending.endIndex {
        let character = pending[end]
        let length = String(character).utf16.count
        if size + length > limit { break }
        size += length
        end = pending.index(after: end)
        if character.isWhitespace { breakAt = end }
      }
      if end == pending.startIndex {
        // A single pathological grapheme may exceed the API limit.
        // Reject it rather than silently dropping or breaking source text.
        return []
      }
      if end < pending.endIndex, let boundary = breakAt { end = boundary }
      let part = String(pending[..<end]).trimmingCharacters(in: .whitespacesAndNewlines)
      if !part.isEmpty { result.append(part) }
      pending = String(pending[end...]).trimmingCharacters(in: .whitespacesAndNewlines)
    }
    return result
  }
}
