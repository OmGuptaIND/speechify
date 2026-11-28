import Foundation

/// One spoken word and where it sits in the text (UTF-16 offsets) and in the audio (seconds).
struct WordTiming: Sendable, Equatable {
  let text: String
  let startChar: Int
  let endChar: Int
  let start: Double
  let end: Double
}

/// Audio for one part of a passage. `words` is nil when the engine gives no
/// model timings; the player then marks the sentence, never a guessed word.
struct SpeechClip: Sendable {
  let samples: [Float]
  let sampleRate: Double
  let words: [WordTiming]?
  var duration: Double { Double(samples.count) / sampleRate }
}

protocol SpeechEngine: Sendable {
  func speak(_ text: String, voice: String) async throws -> SpeechClip
}

enum SpeechError: LocalizedError {
  case message(String)
  case voiceNotReady
  var errorDescription: String? {
    switch self {
    case .message(let text): text
    case .voiceNotReady: "The voice is still downloading. Reading starts as soon as it is ready."
    }
  }
}

struct Voice: Identifiable, Hashable {
  let id: String
  let name: String
  let note: String
  static let all = [
    Voice(id: "azelma", name: "Azelma", note: "Warm"),
    Voice(id: "alba", name: "Alba", note: "Clear"),
  ]
  static let defaultID = "azelma"
  static func named(_ id: String) -> String { all.first { $0.id == id }?.name ?? "Azelma" }
}
