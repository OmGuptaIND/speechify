import Foundation
import XCTest

@testable import DesktopCore

final class DesktopCoreTests: XCTestCase {
  func testBundledAssetsRemainIndependentOfAppLocation() throws {
    let manager = FileManager.default
    let temporary = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? manager.removeItem(at: temporary) }
    let app = temporary.appendingPathComponent("Install/Speechify.app")
    let resources = app.appendingPathComponent("Contents/Resources")
    let support = temporary.appendingPathComponent("User Support")
    let install = Workspace(resources: resources, support: support)
    try manager.createDirectory(at: install.bundledExtension, withIntermediateDirectories: true)
    for name in ["manifest.json", "background.js", "panel.js", "build-id.txt"] {
      try Data("original".utf8).write(to: install.bundledExtension.appendingPathComponent(name))
    }
    try manager.createDirectory(
      at: install.serviceExecutable.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data("bundled executable".utf8).write(to: install.serviceExecutable)
    try manager.setAttributes(
      [.posixPermissions: 0o755], ofItemAtPath: install.serviceExecutable.path)
    XCTAssertTrue(install.valid)
    try install.prepareExtension()
    XCTAssertTrue(install.extensionReady)
    XCTAssertEqual(install.extensionBuild.deletingLastPathComponent().path, support.path)
    let relocated = temporary.appendingPathComponent("Moved App.app")
    try manager.moveItem(at: app, to: relocated)
    let moved = Workspace(
      resources: relocated.appendingPathComponent("Contents/Resources"), support: support)
    XCTAssertTrue(moved.valid)
    try Data("updated".utf8).write(
      to: moved.bundledExtension.appendingPathComponent("build-id.txt"))
    try Data("new script".utf8).write(to: moved.bundledExtension.appendingPathComponent("panel.js"))
    try moved.prepareExtension()
    XCTAssertEqual(
      try String(
        contentsOf: moved.extensionBuild.appendingPathComponent("panel.js"), encoding: .utf8),
      "new script")
    XCTAssertTrue(moved.runtimeEnvironment["PATH"]?.contains("homebrew") == false)
    XCTAssertEqual(moved.runtimeEnvironment["SPEECHIFY_DATA_DIR"], support.path)
  }

  func testChunksPreserveWordsAndRespectBothLimits() {
    let words = Array(repeating: "Hello 👋🏽 café 2026.", count: 80).joined(separator: " ")
    let chunks = TextChunks.split(words)
    XCTAssertGreaterThan(chunks.count, 1)
    XCTAssertTrue(chunks.allSatisfy { $0.utf16.count <= 240 && $0.unicodeScalars.count <= 240 })
    XCTAssertEqual(chunks.joined(separator: " "), words)
    XCTAssertEqual(TextChunks.split("   \n"), [])
  }

  func testChunksEndAtSentenceBoundaries() {
    let sentence = "The quick brown fox jumps over the lazy dog near the river bank today."  // 70 chars
    let text = Array(repeating: sentence, count: 6).joined(separator: " ")
    let chunks = TextChunks.split(text)
    XCTAssertTrue(chunks.allSatisfy { $0.hasSuffix(".") }, "every part ends a sentence: \(chunks)")
    XCTAssertTrue(chunks.allSatisfy { $0.utf16.count <= 240 })
    XCTAssertEqual(chunks.count, 2)
    XCTAssertEqual(chunks.joined(separator: " "), text)
    // Abbreviations, initials and decimals do not end a sentence.
    let tricky = "Dr. Smith met J. K. Rowling at 3.5 p.m. on Monday! Then they left? Yes."
    XCTAssertEqual(TextChunks.sentenceRanges(in: tricky).map { String(tricky[$0]).trimmingCharacters(in: .whitespaces) },
      ["Dr. Smith met J. K. Rowling at 3.5 p.m. on Monday!", "Then they left?", "Yes."])
    // A single over-long sentence is cut at clauses, never mid-word.
    let long = Array(repeating: "one two three four five six seven eight nine ten", count: 6).joined(separator: ", ") + "."
    let parts = TextChunks.split(long)
    XCTAssertGreaterThan(parts.count, 1)
    XCTAssertTrue(parts.dropLast().allSatisfy { $0.hasSuffix(",") }, "\(parts)")
    XCTAssertEqual(parts.joined(separator: " "), long)
  }
  func testInventorySkipsSymlinksAndPartialDownloads() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    try Data(repeating: 1, count: 123).write(to: root.appendingPathComponent("engine.onnx"))
    try Data(repeating: 1, count: 456).write(to: root.appendingPathComponent("voices.bin.part"))
    try FileManager.default.createSymbolicLink(
      atPath: root.appendingPathComponent("alias.onnx").path,
      withDestinationPath: root.appendingPathComponent("engine.onnx").path)
    let inventory = ModelInventory.scan(root)
    XCTAssertEqual(inventory.files.count, 1)
    XCTAssertEqual(inventory.bytes, 123)
    XCTAssertEqual(
      ModelInventory.distinctFolders([root, root.appendingPathComponent("nested"), root]).count, 1)
  }

  func testParagraphBreaksFollowSourceLineBreaks() {
    let first = String(repeating: "alpha ", count: 30)
    let second = String(repeating: "beta ", count: 60)
    let text = first.trimmingCharacters(in: .whitespaces) + "\n\n" + second + "gamma delta"
    let chunks = TextChunks.split(text)
    XCTAssertGreaterThan(chunks.count, 2)
    let breaks = TextChunks.paragraphBreaks(in: text, chunks: chunks)
    XCTAssertEqual(breaks.count, chunks.count)
    XCTAssertFalse(breaks[0])
    XCTAssertEqual(breaks.filter { $0 }.count, 1)
    XCTAssertTrue(breaks[1])
    XCTAssertEqual(TextChunks.paragraphBreaks(in: "", chunks: []), [])
  }

  func testWordAlignmentPairsSharedWordsAroundDifferences() {
    let read = "she told me that the preparation email I’d sent out to interviewees was bossy".split(separator: " ").map(String.init)
    // The same line seen again: one word misread, one split by a line-break hyphen, a capital changed.
    let seen = "She told me that the preparaton email I'd sent out to interview ees was bossy".split(separator: " ").map(String.init)
    let pairs = WordAlignment.pairs(read, seen)
    XCTAssertEqual(pairs.map(\.0), [0, 1, 2, 3, 4, 6, 7, 8, 9, 10, 12, 13])
    XCTAssertEqual(pairs.map(\.1), [0, 1, 2, 3, 4, 6, 7, 8, 9, 10, 13, 14])
  }

  func testWordAlignmentKeepsRepeatedPhrasesInOrder() {
    let read = "even had a chance to ask before we even had a chance to sit".split(separator: " ").map(String.init)
    let pairs = WordAlignment.pairs(read, read)
    XCTAssertEqual(pairs.map(\.0), Array(read.indices))
    XCTAssertEqual(pairs.map(\.1), Array(read.indices))
    XCTAssertTrue(WordAlignment.pairs(read, []).isEmpty)
    XCTAssertTrue(WordAlignment.pairs([], read).isEmpty)
  }
}
