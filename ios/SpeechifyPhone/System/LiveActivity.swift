import ActivityKit
import Combine
import Foundation

/// Starts, updates and ends the reading Live Activity as the player moves.
@MainActor
final class LiveActivityController {
  private var activity: Activity<ReadingActivityAttributes>?
  private var bag: Set<AnyCancellable> = []
  private var lastState: ReadingActivityAttributes.ContentState?

  func bind(playback: Playback, model: AppModel) {
    PlaybackControl.handler = { [weak playback, weak model] action in
      guard let playback else { return }
      switch action {
      case PlaybackControl.back: playback.skip(seconds: -Double(model?.preferences.skipSeconds ?? 10))
      case PlaybackControl.forward: playback.skip(seconds: Double(model?.preferences.skipSeconds ?? 10))
      default: playback.toggle()
      }
    }
    playback.$phase.removeDuplicates().sink { [weak self, weak playback, weak model] _ in
      guard let self, let playback, let model else { return }
      self.sync(playback: playback, model: model)
    }.store(in: &bag)
    playback.$index.removeDuplicates().sink { [weak self, weak playback, weak model] _ in
      guard let self, let playback, let model else { return }
      self.sync(playback: playback, model: model)
    }.store(in: &bag)
  }

  private func sync(playback: Playback, model: AppModel) {
    guard ActivityAuthorizationInfo().areActivitiesEnabled else { return }
    guard playback.hasSession, playback.source == .kindle else { end(); return }
    let state = ReadingActivityAttributes.ContentState(
      sentence: playback.currentText,
      location: model.kindle.location.replacingOccurrences(of: "●", with: "·"),
      playing: playback.playing,
      progress: playback.chunks.isEmpty ? 0 : Double(playback.index) / Double(playback.chunks.count),
      voice: Voice.named(playback.voice))
    guard state != lastState else { return }
    lastState = state
    let content = ActivityContent(state: state, staleDate: nil)
    if let activity {
      let box = ActivityBox(activity: activity)
      Task.detached { await box.activity.update(content) }
    } else {
      let attributes = ReadingActivityAttributes(title: model.place?.title ?? model.kindle.title, author: model.place?.author ?? "")
      activity = try? Activity.request(attributes: attributes, content: content, pushType: nil)
    }
  }

  private func end() {
    guard let activity else { return }
    self.activity = nil
    lastState = nil
    let box = ActivityBox(activity: activity)
    Task.detached { await box.activity.end(nil, dismissalPolicy: .immediate) }
  }
}

/// `Activity` is not Sendable; its update and end calls are safe from any task.
private struct ActivityBox: @unchecked Sendable {
  let activity: Activity<ReadingActivityAttributes>
}
