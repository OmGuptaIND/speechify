import Foundation

public struct Workspace: Sendable {
  public let root: URL
  public let data: URL
  public let standalone: Bool
  public init(root: URL) {
    self.root = root.standardizedFileURL
    self.data = self.root.appendingPathComponent(".data")
    self.standalone = false
  }
  public init(resources: URL, support: URL) {
    root = resources.standardizedFileURL
    data = support.standardizedFileURL
    standalone = true
  }
  public static var applicationSupport: URL {
    FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
      .appendingPathComponent("Speechify", isDirectory: true)
  }
  public var backend: URL { root.appendingPathComponent("backend") }
  public var models: URL { data.appendingPathComponent("models") }
  public var serviceExecutable: URL {
    root.deletingLastPathComponent().appendingPathComponent(
      "Helpers/Reader.app/Contents/MacOS/SpeechifyService")
  }
  public var bundledExtension: URL { root.appendingPathComponent("BrowserExtension") }
  public var extensionBuild: URL {
    standalone
      ? data.appendingPathComponent("BrowserExtension")
      : root.appendingPathComponent("extension/dist")
  }
  public var keyFile: URL { data.appendingPathComponent("backend.key") }
  public var valid: Bool {
    if standalone {
      return FileManager.default.isExecutableFile(atPath: serviceExecutable.path)
        && FileManager.default.fileExists(
          atPath: bundledExtension.appendingPathComponent("manifest.json").path)
    }
    return FileManager.default.fileExists(
      atPath: backend.appendingPathComponent("pyproject.toml").path)
      && FileManager.default.fileExists(
        atPath: root.appendingPathComponent("extension/package.json").path)
  }
  public var runtimeEnvironment: [String: String] {
    // Finder launches need no shell, developer tools, Python or Homebrew paths.
    var environment = ProcessInfo.processInfo.environment.filter { key, _ in
      !key.hasPrefix("PYTHON") && !key.hasPrefix("DYLD_") && !key.hasPrefix("UV_")
        && key != "VIRTUAL_ENV" && key != "PHONEMIZER_ESPEAK_LIBRARY" && key != "SSL_CERT_FILE"
    }
    environment["PATH"] = "/usr/bin:/bin:/usr/sbin:/sbin"
    environment["SPEECHIFY_DATA_DIR"] = data.path
    environment["PYTHONUNBUFFERED"] = "1"
    environment["PYTHONNOUSERSITE"] = "1"
    return environment
  }

  public func prepareDirectories() throws {
    try FileManager.default.createDirectory(
      at: data, withIntermediateDirectories: true,
      attributes: [.posixPermissions: 0o700])
  }

  public func prepareExtension() throws {
    guard standalone else { return }
    let manager = FileManager.default
    for name in ["manifest.json", "background.js", "panel.js"] {
      guard manager.fileExists(atPath: bundledExtension.appendingPathComponent(name).path) else {
        throw DesktopError.message(
          "The app’s browser extension is incomplete. Reinstall Speechify from the installer.")
      }
    }
    let marker = "build-id.txt"
    if extensionReady,
      let current = try? Data(contentsOf: extensionBuild.appendingPathComponent(marker)),
      current == (try? Data(contentsOf: bundledExtension.appendingPathComponent(marker)))
    {
      return
    }
    try prepareDirectories()
    let pending = data.appendingPathComponent(".extension-" + UUID().uuidString)
    let backup = data.appendingPathComponent(".extension-backup-" + UUID().uuidString)
    defer {
      try? manager.removeItem(at: pending)
      try? manager.removeItem(at: backup)
    }
    try manager.copyItem(at: bundledExtension, to: pending)
    let existed = manager.fileExists(atPath: extensionBuild.path)
    if existed { try manager.moveItem(at: extensionBuild, to: backup) }
    do { try manager.moveItem(at: pending, to: extensionBuild) } catch {
      if existed { try? manager.moveItem(at: backup, to: extensionBuild) }
      throw error
    }
  }
  public var modelReady: Bool {
    ["pocket-english.safetensors", "tokenizer.json", "azelma.safetensors", "alba.safetensors"].allSatisfy {
      let url = models.appendingPathComponent($0)
      return ((try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) > 0
    }
  }
  public var extensionReady: Bool {
    ["manifest.json", "background.js", "panel.js"].allSatisfy {
      FileManager.default.fileExists(atPath: extensionBuild.appendingPathComponent($0).path)
    }
  }
  public func connectionKey() throws -> String {
    let value = try String(contentsOf: keyFile, encoding: .utf8).trimmingCharacters(
      in: .whitespacesAndNewlines)
    guard value.count >= 24 else {
      throw DesktopError.message("Start the local reader to create a connection key.")
    }
    return value
  }

  public static var toolEnvironment: [String: String] {
    var value = ProcessInfo.processInfo.environment
    let home = FileManager.default.homeDirectoryForCurrentUser.path
    value["PATH"] =
      "\(home)/.local/bin:/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin:"
      + (value["PATH"] ?? "")
    value["PYTHONUNBUFFERED"] = "1"
    return value
  }
  public static func executable(_ name: String) -> URL? {
    for directory in (toolEnvironment["PATH"] ?? "").split(separator: ":") {
      let url = URL(fileURLWithPath: String(directory)).appendingPathComponent(name)
      if FileManager.default.isExecutableFile(atPath: url.path) { return url }
    }
    return nil
  }
}

public enum DesktopError: LocalizedError {
  case message(String)
  case busy
  public var errorDescription: String? {
    switch self {
    case .message(let text): text
    case .busy: "The reader is finishing another section. Pause other playback and try again."
    }
  }
}

public enum TextChunks {
  /// For each chunk, whether the source text had a line break in the gap before it.
  /// The first chunk is never a break. Chunks are located in order within `text`.
  public static func paragraphBreaks(in text: String, chunks: [String]) -> [Bool] {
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
  public static let limit = 240

  public static func split(_ text: String) -> [String] {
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
