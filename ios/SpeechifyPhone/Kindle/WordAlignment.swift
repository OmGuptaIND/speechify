// Copied from macos/Sources/DesktopCore/WordAlignment.swift.
import Foundation

/// Pairs up the words two readings of the same text have in common.
enum WordAlignment {
  /// Indices `(first, second)` of matching words, ascending in both sequences.
  /// A word only one reading has (a misread, a hyphen at a line break) is left out,
  /// and the words around it still pair up.
  static func pairs(_ first: [String], _ second: [String]) -> [(Int, Int)] {
    let left = first.map(fold)
    let right = second.map(fold)
    var removed = Set<Int>()
    var inserted = Set<Int>()
    for change in right.difference(from: left) {
      switch change {
      case .remove(let offset, _, _): removed.insert(offset)
      case .insert(let offset, _, _): inserted.insert(offset)
      }
    }
    var result: [(Int, Int)] = []
    var i = 0
    var j = 0
    while i < left.count, j < right.count {
      if removed.contains(i) {
        i += 1
      } else if inserted.contains(j) {
        j += 1
      } else {
        result.append((i, j))
        i += 1
        j += 1
      }
    }
    return result
  }

  private static func fold(_ word: String) -> String {
    word.lowercased().replacingOccurrences(of: "’", with: "'")
  }
}
