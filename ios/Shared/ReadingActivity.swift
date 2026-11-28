import ActivityKit
import AppIntents
import Foundation

/// What the Lock Screen and Dynamic Island show while a book is being read.
struct ReadingActivityAttributes: ActivityAttributes {
  struct ContentState: Codable, Hashable {
    var sentence: String
    var location: String
    var playing: Bool
    var progress: Double
    var voice: String
  }
  var title: String
  var author: String
}

/// Playback commands from the Live Activity, handled in the app process.
struct PlaybackIntent: LiveActivityIntent {
  static let title: LocalizedStringResource = "Speechify playback"
  static let isDiscoverable = false

  @Parameter(title: "Action") var action: String

  init() {}
  init(action: String) { self.action = action }

  func perform() async throws -> some IntentResult {
    let action = self.action
    await MainActor.run { PlaybackControl.handler?(action) }
    return .result()
  }
}

@MainActor
enum PlaybackControl {
  static let toggle = "toggle"
  static let back = "back"
  static let forward = "forward"
  static var handler: ((String) -> Void)?
}
