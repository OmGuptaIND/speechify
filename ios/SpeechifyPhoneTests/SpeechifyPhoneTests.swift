import XCTest
@testable import SpeechifyPhone

final class TextChunksTests: XCTestCase {
  func testSentencesStayWholeAndWithinLimit() {
    let text = "Sleep is the single most effective thing we can do. Dr. Walker says so, and he is right! Is that all? Yes."
    let parts = TextChunks.split(text)
    XCTAssertEqual(parts, [text])
    let long = Array(repeating: "A reasonably long sentence about sleep that keeps going.", count: 12).joined(separator: " ")
    for part in TextChunks.split(long) {
      XCTAssertLessThanOrEqual(part.utf16.count, TextChunks.limit)
      XCTAssertNotNil(long.range(of: part), "every part is a literal substring")
    }
  }

  func testParagraphBreaksEndParts() {
    let parts = TextChunks.split("First paragraph.\nSecond paragraph.")
    XCTAssertEqual(parts, ["First paragraph.", "Second paragraph."])
  }

  func testOffsetsLocateEveryPart() {
    let text = Array(repeating: "Sentence number one goes here. Another sentence follows it closely.", count: 8).joined(separator: " ")
    let parts = TextChunks.split(text)
    let offsets = Playback.offsets(of: parts, in: text)
    XCTAssertEqual(offsets.count, parts.count)
    for (part, offset) in zip(parts, offsets) {
      let range = NSRange(location: offset, length: part.utf16.count)
      XCTAssertEqual((text as NSString).substring(with: range), part)
    }
  }
}

final class KindleTests: XCTestCase {
  func testSimilarityTellsPagesApart() {
    let a = "Sleep is the single most effective thing we can do to reset our brain and body health each day."
    let b = "Sleep is the single most effective thing we can do to reset our brain and body health each day!"
    let c = "The next page talks about caffeine, adenosine and the two factors that decide when we feel awake."
    XCTAssertGreaterThan(KindleReader.similarity(a, b), 0.9)
    XCTAssertLessThan(KindleReader.similarity(a, c), 0.3)
  }

  func testLineStripsMergeWordsOnOneLine() {
    let words = [CGRect(x: 10, y: 100, width: 40, height: 14), CGRect(x: 60, y: 101, width: 50, height: 14), CGRect(x: 10, y: 130, width: 80, height: 14)]
    let strips = KindleReader.lineStrips(words)
    XCTAssertEqual(strips.count, 2)
    XCTAssertEqual(strips[0].minX, 10)
    XCTAssertEqual(strips[0].maxX, 110)
  }

  func testBookURLUsesTheASIN() {
    let book = Book(id: "B0123456789", title: "Why We Sleep", author: "Matthew Walker", cover: nil, url: nil)
    XCTAssertEqual(book.readerURL.absoluteString, "https://read.amazon.com/?asin=B0123456789")
    let placed = Book(id: "B0123456789", title: "Why We Sleep", author: "", cover: nil, url: "https://read.amazon.com/?asin=B0123456789&location=412")
    XCTAssertEqual(placed.readerURL.absoluteString, "https://read.amazon.com/?asin=B0123456789&location=412")
  }
}

final class WAVTests: XCTestCase {
  func testHeaderAndLength() {
    let data = WAV.data(samples: [0, 0.5, -0.5, 1], sampleRate: 24000)
    XCTAssertEqual(data.count, 44 + 8)
    XCTAssertEqual(String(decoding: data.prefix(4), as: UTF8.self), "RIFF")
    XCTAssertEqual(String(decoding: data[8..<12], as: UTF8.self), "WAVE")
  }
}
