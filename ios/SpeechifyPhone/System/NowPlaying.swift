import Combine
import MediaPlayer
import UIKit

/// Lock Screen and Control Centre: title, artwork, scrubber and the four commands.
@MainActor
final class NowPlaying {
  private var bag: Set<AnyCancellable> = []
  private var artwork: MPMediaItemArtwork?
  private var artworkURL: String?
  private var heartbeat: Task<Void, Never>?

  func bind(playback: Playback, model: AppModel) {
    let center = MPRemoteCommandCenter.shared()
    center.playCommand.addTarget { [weak playback] _ in playback?.play(); return .success }
    center.pauseCommand.addTarget { [weak playback] _ in playback?.pause(); return .success }
    center.togglePlayPauseCommand.addTarget { [weak playback] _ in playback?.toggle(); return .success }
    center.skipForwardCommand.preferredIntervals = [NSNumber(value: model.preferences.skipSeconds)]
    center.skipBackwardCommand.preferredIntervals = [NSNumber(value: model.preferences.skipSeconds)]
    center.skipForwardCommand.addTarget { [weak playback, weak model] _ in
      playback?.skip(seconds: Double(model?.preferences.skipSeconds ?? 10)); return .success
    }
    center.skipBackwardCommand.addTarget { [weak playback, weak model] _ in
      playback?.skip(seconds: -Double(model?.preferences.skipSeconds ?? 10)); return .success
    }
    center.changePlaybackPositionCommand.addTarget { [weak playback] event in
      guard let event = event as? MPChangePlaybackPositionCommandEvent else { return .commandFailed }
      playback?.seek(event.positionTime)
      return .success
    }
    center.nextTrackCommand.isEnabled = false
    center.previousTrackCommand.isEnabled = false

    playback.$phase.removeDuplicates().sink { [weak self, weak playback, weak model] _ in
      guard let self, let playback, let model else { return }
      self.publish(playback: playback, model: model)
      self.beat(playback: playback, model: model)
    }.store(in: &bag)
    playback.$index.removeDuplicates().sink { [weak self, weak playback, weak model] _ in
      guard let self, let playback, let model else { return }
      self.publish(playback: playback, model: model)
    }.store(in: &bag)
  }

  private func beat(playback: Playback, model: AppModel) {
    heartbeat?.cancel()
    guard playback.playing else { return }
    heartbeat = Task { [weak self, weak playback, weak model] in
      while !Task.isCancelled {
        try? await Task.sleep(for: .seconds(1))
        guard let self, let playback, let model, playback.playing else { return }
        self.publish(playback: playback, model: model)
      }
    }
  }

  private func publish(playback: Playback, model: AppModel) {
    let center = MPNowPlayingInfoCenter.default()
    guard playback.hasSession else { center.nowPlayingInfo = nil; return }
    let place = model.place
    var info: [String: Any] = [
      MPMediaItemPropertyTitle: place?.title ?? model.kindle.title,
      MPMediaItemPropertyArtist: "Speechify · " + Voice.named(playback.voice),
      MPMediaItemPropertyAlbumTitle: place?.location.replacingOccurrences(of: "●", with: "·") ?? "",
      MPMediaItemPropertyPlaybackDuration: playback.duration,
      MPNowPlayingInfoPropertyElapsedPlaybackTime: playback.elapsed,
      MPNowPlayingInfoPropertyPlaybackRate: playback.phase == .playing ? Double(playback.rate) : 0,
      MPNowPlayingInfoPropertyDefaultPlaybackRate: Double(playback.rate),
      MPNowPlayingInfoPropertyMediaType: MPNowPlayingInfoMediaType.audio.rawValue,
      MPNowPlayingInfoPropertyIsLiveStream: false,
    ]
    if let artwork { info[MPMediaItemPropertyArtwork] = artwork }
    center.nowPlayingInfo = info
    center.playbackState = playback.phase == .playing ? .playing : (playback.phase == .paused ? .paused : .stopped)
    if let cover = place?.cover, cover != artworkURL { loadArtwork(cover, playback: playback, model: model) }
  }

  private func loadArtwork(_ cover: String, playback: Playback, model: AppModel) {
    artworkURL = cover
    guard let url = URL(string: cover) else { return }
    Task { [weak self, weak playback, weak model] in
      guard let (data, _) = try? await URLSession.shared.data(from: url), let image = UIImage(data: data) else { return }
      guard let self, let playback, let model else { return }
      self.artwork = MPMediaItemArtwork(boundsSize: image.size) { @Sendable _ in image }
      self.publish(playback: playback, model: model)
    }
  }
}
