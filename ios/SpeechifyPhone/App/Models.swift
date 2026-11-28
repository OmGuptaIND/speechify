import Foundation

enum SleepTimer: String, Codable, CaseIterable, Identifiable {
  case off, pageEnd, minutes15, minutes30, minutes60
  var id: String { rawValue }
  var label: String {
    switch self {
    case .off: "Off"
    case .pageEnd: "End of this page"
    case .minutes15: "15 minutes"
    case .minutes30: "30 minutes"
    case .minutes60: "60 minutes"
    }
  }
  var seconds: Double? {
    switch self {
    case .minutes15: 15 * 60
    case .minutes30: 30 * 60
    case .minutes60: 60 * 60
    default: nil
    }
  }
}

struct Preferences: Codable, Equatable {
  var voice = Voice.defaultID
  var rate: Double = 1.2
  var autoTurn = true
  var theme = ReadingTheme.paper
  var skipSeconds = 10
  var sleepTimer = SleepTimer.off
  var pauseWhenHeadphonesRemoved = true
  var textSize = 1.0
  var kindleURL: String?
  var signedIn = false
}

/// A book seen in the Kindle library, as the page shows it.
struct Book: Codable, Identifiable, Hashable {
  var id: String  // ASIN when the page exposes one
  var title: String
  var author: String
  var cover: String?
  var url: String?
  var readerURL: URL {
    if let url, let parsed = URL(string: url), parsed.host?.hasSuffix("amazon.com") == true,
      !url.contains("kindle-library")
    { return parsed }
    return URL(string: "https://read.amazon.com/?asin=\(id)")!
  }
}

/// Where the reader is in a book: the Kindle location plus the part of that page.
struct ReadingPlace: Codable, Equatable {
  var bookID: String
  var title: String
  var author: String
  var cover: String?
  var location: String
  var percent: Double?
  var part: Int
  var parts: Int
  var url: String?
  var updated: Date
}

struct Persisted: Codable {
  var preferences = Preferences()
  var books: [Book] = []
  var place: ReadingPlace?
  var booksUpdated: Date?
}

enum Storage {
  static var directory: URL {
    let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
    return base.appendingPathComponent("Speechify", isDirectory: true)
  }
  static var stateFile: URL { directory.appendingPathComponent("state.json") }
  static var voiceDirectory: URL { directory.appendingPathComponent("Voice", isDirectory: true) }

  static func load() -> Persisted {
    guard let data = try? Data(contentsOf: stateFile),
      let value = try? JSONDecoder().decode(Persisted.self, from: data)
    else { return Persisted() }
    return value
  }

  static func save(_ value: Persisted) {
    do {
      try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
      let encoder = JSONEncoder()
      encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
      try encoder.encode(value).write(to: stateFile, options: .atomic)
    } catch {
      // Losing a preference write is recoverable; the next change saves again.
    }
  }

  /// Bytes used by a folder, following the real files.
  static func size(of url: URL) -> Int64 {
    guard let files = FileManager.default.enumerator(at: url, includingPropertiesForKeys: [.fileSizeKey, .isRegularFileKey]) else { return 0 }
    var total: Int64 = 0
    for case let file as URL in files {
      let values = try? file.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
      if values?.isRegularFile == true { total += Int64(values?.fileSize ?? 0) }
    }
    return total
  }
}
