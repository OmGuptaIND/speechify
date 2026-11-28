import FluidAudio
import Foundation

/// The Pocket TTS voice model on this iPhone: downloaded once, loaded when a book starts.
@MainActor
final class VoiceModel: ObservableObject {
  enum State: Equatable {
    case missing, downloading(Double), loading, ready, failed(String)
    var isReady: Bool { self == .ready }
  }
  @Published private(set) var state: State
  @Published private(set) var bytesOnDisk: Int64 = 0
  private var manager: PocketTtsManager?
  private var downloadTask: Task<Void, Never>?
  private static var marker: URL { Storage.voiceDirectory.appendingPathComponent("ready.txt") }

  init() {
    state = FileManager.default.fileExists(atPath: Self.marker.path) ? .ready : .missing
    refreshSize()
  }

  func refreshSize() {
    let directory = Storage.voiceDirectory
    Task.detached(priority: .utility) {
      let size = Storage.size(of: directory)
      await MainActor.run { self.bytesOnDisk = size }
    }
  }

  /// Fetch the English pack (int8 transformer) into the app's own folder.
  func download() {
    guard downloadTask == nil, !state.isReady else { return }
    state = .downloading(0)
    downloadTask = Task {
      do {
        _ = try await PocketTtsResourceDownloader.ensureModels(
          language: .english, directory: Storage.voiceDirectory, precision: .int8, placement: .gpu,
          progressHandler: { progress in
            Task { @MainActor [weak self] in
              if case .downloading = self?.state { self?.state = .downloading(progress.fractionCompleted) }
            }
          })
        try FileManager.default.createDirectory(at: Storage.voiceDirectory, withIntermediateDirectories: true)
        try "ready".write(to: Self.marker, atomically: true, encoding: .utf8)
        state = .ready
        refreshSize()
      } catch is CancellationError {
        state = .missing
      } catch {
        state = .failed("The voice could not be downloaded. Check the connection and try again.")
      }
      downloadTask = nil
    }
  }

  func cancelDownload() {
    downloadTask?.cancel()
    downloadTask = nil
    state = .missing
  }

  /// The engine, loading the models on first use.
  func engine() async throws -> any SpeechEngine {
    guard state.isReady || state == .loading else { throw SpeechError.voiceNotReady }
    if let manager { return PocketEngine(manager: manager) }
    state = .loading
    do {
      let manager = PocketTtsManager(defaultVoice: Voice.defaultID, language: .english, directory: Storage.voiceDirectory, precision: .int8)
      try await manager.initialize()
      self.manager = manager
      state = .ready
      return PocketEngine(manager: manager)
    } catch {
      state = .failed("The voice could not be loaded. Remove it in Settings and download it again.")
      throw SpeechError.message("The voice could not be loaded.")
    }
  }

  func remove() {
    cancelDownload()
    manager = nil
    try? FileManager.default.removeItem(at: Storage.voiceDirectory)
    state = .missing
    bytesOnDisk = 0
  }
}

/// Kyutai Pocket TTS through FluidAudio's Core ML port. 24 kHz mono, no word timings.
struct PocketEngine: SpeechEngine {
  let manager: PocketTtsManager
  func speak(_ text: String, voice: String) async throws -> SpeechClip {
    let result = try await manager.synthesizeDetailed(text: text, voice: voice)
    return SpeechClip(samples: result.samples, sampleRate: Double(PocketTtsConstants.audioSampleRate), words: nil)
  }
}
