import Foundation

enum LibraryKind: String, Codable, CaseIterable, Identifiable {
  case pasted, document, kindle, web
  var id: String { rawValue }
  var label: String {
    switch self {
    case .pasted: "Pasted"
    case .document: "Documents"
    case .kindle: "Kindle"
    case .web: "Web pages"
    }
  }
}

/// One thing the user has listened to. The passage is kept so it can be resumed.
struct LibraryItem: Codable, Identifiable, Equatable {
  var id: String
  var kind: LibraryKind
  var title: String
  var subtitle: String
  var text: String
  var part: Int
  var parts: Int
  var updated: Date
  /// Kindle only: the reader address to reopen.
  var url: String?

  var progress: Double { parts > 1 ? Double(part) / Double(max(parts - 1, 1)) : 0 }
  var finished: Bool { parts > 0 && part >= parts - 1 }
}

/// Local history of listening sessions, newest first. Lives in desktop data as library.json.
@MainActor
final class Library: ObservableObject {
  @Published private(set) var items: [LibraryItem] = []
  private let url: URL
  private static let limit = 60

  init(folder: URL) {
    url = folder.appendingPathComponent("library.json")
    if let data = try? Data(contentsOf: url),
      let saved = try? JSONDecoder().decode([LibraryItem].self, from: data)
    {
      items = saved.sorted { $0.updated > $1.updated }
        .filter { !($0.kind == .kindle && ["sign in", "in", "kindle"].contains($0.title.lowercased())) }
    }
  }

  func item(id: String) -> LibraryItem? { items.first { $0.id == id } }
  func items(of kind: LibraryKind) -> [LibraryItem] { items.filter { $0.kind == kind } }

  /// Record a new or resumed session. Items with the same id are replaced.
  func record(_ item: LibraryItem) {
    items.removeAll { $0.id == item.id }
    items.insert(item, at: 0)
    if items.count > Self.limit { items = Array(items.prefix(Self.limit)) }
    persist()
  }

  func updateProgress(id: String, part: Int, parts: Int) {
    guard let index = items.firstIndex(where: { $0.id == id }) else { return }
    guard items[index].part != part || items[index].parts != parts else { return }
    items[index].part = part
    items[index].parts = parts
    items[index].updated = Date()
    let item = items.remove(at: index)
    items.insert(item, at: 0)
    persist()
  }

  func remove(id: String) {
    items.removeAll { $0.id == id }
    persist()
  }

  private func persist() {
    do {
      try FileManager.default.createDirectory(
        at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
      let data = try JSONEncoder().encode(items)
      try data.write(to: url, options: .atomic)
      try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    } catch {
      NSLog("Library could not be saved: %@", error.localizedDescription)
    }
  }

  /// A short title for a pasted passage: its first line or sentence.
  static func title(for text: String) -> String {
    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
    let firstLine = trimmed.split(whereSeparator: \.isNewline).first.map(String.init) ?? trimmed
    let sentence = firstLine.split(whereSeparator: { ".!?".contains($0) }).first.map(String.init) ?? firstLine
    let words = sentence.split(separator: " ").prefix(9).joined(separator: " ")
    return words.count < sentence.count ? words + "…" : words
  }
}
