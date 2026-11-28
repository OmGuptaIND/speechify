import AVFoundation
import Combine
import Foundation

enum ReadingSource: String { case kindle, sample }

/// One synthesised part, decoded and ready to schedule.
private struct PreparedPart: @unchecked Sendable {
  let index: Int
  let voice: String
  let clip: SpeechClip
  let buffer: AVAudioPCMBuffer
  /// Frames to play: trailing silence beyond 80 ms is dropped so parts join tightly.
  let frames: AVAudioFrameCount
  var duration: Double { Double(frames) / clip.sampleRate }
}

/// Gapless reader: one audio engine, parts scheduled back to back at sample level.
/// Ported from the Mac app; audio comes from an in-process engine instead of a local server.
@MainActor
final class Playback: NSObject, ObservableObject {
  enum Phase: String { case idle, preparing, playing, paused, finished }

  @Published var text = ""
  @Published var phase = Phase.idle
  @Published var chunks: [String] = []
  @Published var chunkOffsets: [Int] = []
  @Published var index = 0
  @Published var wordRange: NSRange?
  @Published var elapsed: Double = 0
  @Published var duration: Double = 0
  @Published var error: String?
  @Published var scrubbing = false
  @Published var level: Float = 0
  @Published var source = ReadingSource.kindle
  /// True when the current part came with model word timings.
  @Published private(set) var hasWordTimings = false
  /// Supplies the engine when a part is needed; may wait for the voice download.
  var engineProvider: (@MainActor () async throws -> any SpeechEngine)?
  var pauseWhenRouteLost = true

  private let engine = AVAudioEngine()
  private let node = AVAudioPlayerNode()
  private let pitch = AVAudioUnitTimePitch()
  private var connectedFormat: AVAudioFormat?
  private var tapInstalled = false
  private var sessionConfigured = false
  private var current: PreparedPart?
  private var queued: PreparedPart?
  private var prefetch: (index: Int, voice: String, task: Task<PreparedPart, Error>)?
  private var startTask: Task<Void, Never>?
  private var ticker: Task<Void, Never>?
  private var baseSample: AVAudioFramePosition = 0
  private var sampleRate: Double = 24000
  private var generation = 0
  private var seekOffset: Double = 0
  private var observers: [NSObjectProtocol] = []
  var voice = Voice.defaultID
  var rate: Float = 1 { didSet { pitch.rate = max(0.5, min(3, rate)) } }

  var hasSession: Bool { !chunks.isEmpty }
  var currentText: String { chunks.indices.contains(index) ? chunks[index] : "" }
  var playing: Bool { phase == .playing || phase == .preparing }
  var finished: Bool { phase == .finished }
  var previousText: String? { index > 0 && chunks.indices.contains(index - 1) ? chunks[index - 1] : nil }
  var nextText: String? { chunks.indices.contains(index + 1) ? chunks[index + 1] : nil }

  override init() {
    super.init()
    engine.attach(node)
    engine.attach(pitch)
    pitch.rate = 1
    let center = NotificationCenter.default
    observers.append(center.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { [weak self] note in
      let type = (note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt).flatMap(AVAudioSession.InterruptionType.init)
      Task { @MainActor [weak self] in if type == .began { self?.pause() } }
    })
    observers.append(center.addObserver(forName: AVAudioSession.routeChangeNotification, object: nil, queue: .main) { [weak self] note in
      let reason = (note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt).flatMap(AVAudioSession.RouteChangeReason.init)
      Task { @MainActor [weak self] in
        guard let self, reason == .oldDeviceUnavailable, self.pauseWhenRouteLost else { return }
        self.pause()
      }
    })
  }

  // MARK: Sessions

  /// Read a passage from one of its parts.
  func readPassage(_ passage: String, source: ReadingSource, startingAt part: Int = 0, voice: String) throws {
    guard !passage.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, passage.count <= 50_000 else {
      throw SpeechError.message("Text is limited to 50,000 characters.")
    }
    let parts = TextChunks.split(passage)
    guard !parts.isEmpty else { throw SpeechError.message("Nothing readable on this page.") }
    stop()
    text = passage
    chunks = parts
    chunkOffsets = Self.offsets(of: parts, in: passage)
    self.source = source
    index = min(max(0, part), parts.count - 1)
    self.voice = voice
    start(at: index, from: 0)
  }

  /// Hold a passage without playing it: the screens show it, play starts the voice.
  func load(_ passage: String, source: ReadingSource, voice: String) {
    stop()
    text = passage
    chunks = TextChunks.split(passage)
    chunkOffsets = Self.offsets(of: chunks, in: passage)
    self.source = source
    self.voice = voice
    phase = chunks.isEmpty ? .idle : .paused
  }

  nonisolated static func offsets(of parts: [String], in passage: String) -> [Int] {
    var offsets: [Int] = []
    var cursor = passage.startIndex
    for part in parts {
      if let span = passage.range(of: part, options: .literal, range: cursor..<passage.endIndex) {
        offsets.append(NSRange(span, in: passage).location)
        cursor = span.upperBound
      } else {
        offsets.append(offsets.last ?? 0)
      }
    }
    return offsets
  }

  // MARK: Transport

  func play() {
    error = nil
    if phase == .paused, current != nil {
      activateSession()
      node.play()
      phase = .playing
      tick()
      return
    }
    guard !chunks.isEmpty else { return }
    if phase == .finished { start(at: 0, from: 0); return }
    if phase == .paused || phase == .idle { start(at: index, from: 0) }
  }

  func toggle() { playing ? pause() : play() }

  func pause() {
    startTask?.cancel()
    node.pause()
    ticker?.cancel()
    level = 0
    if phase != .idle && phase != .finished { phase = .paused }
  }

  func stop() {
    generation += 1
    startTask?.cancel()
    ticker?.cancel()
    prefetch?.task.cancel()
    prefetch = nil
    node.stop()
    engine.stop()
    current = nil
    queued = nil
    chunks = []
    chunkOffsets = []
    index = 0
    wordRange = nil
    elapsed = 0
    duration = 0
    level = 0
    error = nil
    hasWordTimings = false
    phase = .idle
  }

  func move(_ delta: Int) { jump(to: index + delta) }

  func jump(to target: Int) {
    guard !chunks.isEmpty else { return }
    start(at: min(chunks.count - 1, max(0, target)), from: 0)
  }

  func seek(_ time: Double) {
    guard let current, duration > 0 else { return }
    let clamped = min(max(0, time), max(0, duration - 0.05))
    elapsed = clamped
    updateWord(at: clamped)
    guard phase == .playing || phase == .paused else { return }
    restart(current, from: clamped, paused: phase == .paused)
  }

  /// Move within the current part; crossing its edges moves to the neighbouring part.
  func skip(seconds: Double) {
    guard hasSession else { return }
    let target = elapsed + seconds
    if target < 0 && index > 0 && elapsed < 1.5 { move(-1); return }
    if duration > 0 && target > duration && index + 1 < chunks.count { move(1); return }
    if duration > 0 { seek(min(max(0, target), duration)) }
  }

  // MARK: Engine

  private func start(at target: Int, from offset: Double) {
    generation += 1
    let token = generation
    startTask?.cancel()
    ticker?.cancel()
    node.stop()
    if let queued, queued.index != target { self.queued = nil }
    let reusable = queued?.index == target ? queued : nil
    current = nil
    queued = nil
    index = target
    wordRange = nil
    elapsed = offset
    duration = 0
    let ready: Task<PreparedPart, Error>?
    if let reusable {
      ready = Task { reusable }
    } else if let prefetch, prefetch.index == target, prefetch.voice == voice {
      ready = prefetch.task
    } else {
      prefetch?.task.cancel()
      ready = nil
    }
    prefetch = nil
    phase = ready == nil ? .preparing : .playing
    startTask = Task {
      do {
        let part: PreparedPart
        if let ready { part = try await ready.value } else { part = try await prepare(index: target, voice: voice) }
        try Task.checkCancellation()
        guard token == generation else { return }
        current = part
        duration = part.duration
        hasWordTimings = part.clip.words != nil
        activateSession()
        try connect(part.buffer.format)
        baseSample = 0
        seekOffset = offset
        schedule(part, from: offset)
        node.play()
        phase = .playing
        tick()
        prefetchNext()
      } catch is CancellationError {
      } catch {
        guard token == generation else { return }
        self.error = error.localizedDescription
        phase = .paused
      }
    }
  }

  private func restart(_ part: PreparedPart, from offset: Double, paused: Bool) {
    generation += 1
    ticker?.cancel()
    node.stop()
    baseSample = 0
    queued = nil
    seekOffset = offset
    schedule(part, from: offset)
    if !paused {
      node.play()
      tick()
    }
    prefetchNext()
  }

  private func activateSession() {
    let session = AVAudioSession.sharedInstance()
    if !sessionConfigured {
      try? session.setCategory(.playback, mode: .spokenAudio, options: [])
      sessionConfigured = true
    }
    try? session.setActive(true)
  }

  private func connect(_ format: AVAudioFormat) throws {
    if connectedFormat != format {
      engine.disconnectNodeOutput(node)
      engine.disconnectNodeOutput(pitch)
      engine.connect(node, to: pitch, format: format)
      engine.connect(pitch, to: engine.mainMixerNode, format: format)
      connectedFormat = format
      sampleRate = format.sampleRate
    }
    if !tapInstalled {
      node.installTap(onBus: 0, bufferSize: 1024, format: nil) { @Sendable [weak self] buffer, _ in
        guard let data = buffer.floatChannelData?[0] else { return }
        let count = Int(buffer.frameLength)
        guard count > 0 else { return }
        var sum: Float = 0
        for i in 0..<count { sum += data[i] * data[i] }
        let rms = (sum / Float(count)).squareRoot()
        let decibels = 20 * log10(max(rms, 1e-6))
        let target = min(1, max(0, (decibels + 45) / 37))
        Task { @MainActor [weak self] in
          guard let self, self.phase == .playing else { return }
          self.level = self.level + (target - self.level) * (target > self.level ? 0.6 : 0.35)
        }
      }
      tapInstalled = true
    }
    if !engine.isRunning {
      engine.prepare()
      try engine.start()
    }
  }

  private func schedule(_ part: PreparedPart, from offset: Double) {
    let startFrame = AVAudioFrameCount(offset * part.clip.sampleRate)
    guard startFrame < part.frames, let slice = Self.slice(part.buffer, from: startFrame, count: part.frames - startFrame) else { return }
    let token = generation
    let finished = part.index
    node.scheduleBuffer(slice, at: nil, options: [], completionCallbackType: .dataPlayedBack) { @Sendable _ in
      Task { @MainActor [weak self] in self?.partDidFinish(finished, token: token) }
    }
  }

  private static func slice(_ buffer: AVAudioPCMBuffer, from start: AVAudioFrameCount, count: AVAudioFrameCount) -> AVAudioPCMBuffer? {
    guard count > 0, let out = AVAudioPCMBuffer(pcmFormat: buffer.format, frameCapacity: count),
      let src = buffer.floatChannelData?[0], let dst = out.floatChannelData?[0]
    else { return nil }
    dst.update(from: src + Int(start), count: Int(count))
    out.frameLength = count
    return out
  }

  private func partDidFinish(_ finished: Int, token: Int) {
    guard token == generation, let current, current.index == finished, phase == .playing else { return }
    baseSample += AVAudioFramePosition(current.frames) - AVAudioFramePosition(seekOffset * sampleRate)
    seekOffset = 0
    if let queued {
      self.current = queued
      self.queued = nil
      index = queued.index
      duration = queued.duration
      hasWordTimings = queued.clip.words != nil
      wordRange = nil
      prefetchNext()
      return
    }
    self.current = nil
    if index + 1 < chunks.count {
      start(at: index + 1, from: 0)
    } else {
      ticker?.cancel()
      phase = .finished
      wordRange = nil
      elapsed = duration
      level = 0
    }
  }

  private func prefetchNext() {
    let next = index + 1
    guard next < chunks.count, queued == nil else { return }
    if let prefetch, prefetch.index == next, prefetch.voice == voice { return }
    prefetch?.task.cancel()
    let voice = voice
    let token = generation
    let task = Task { try await self.prepare(index: next, voice: voice) }
    prefetch = (next, voice, task)
    Task { [weak self] in
      guard let part = try? await task.value, let self else { return }
      guard token == self.generation, self.queued == nil, self.current?.index == next - 1, self.phase == .playing || self.phase == .paused else { return }
      self.prefetch = nil
      self.queued = part
      self.schedule(part, from: 0)
    }
  }

  /// Ask the engine for a part and wrap it in a buffer for the player node.
  private func prepare(index: Int, voice: String) async throws -> PreparedPart {
    guard let engineProvider else { throw SpeechError.voiceNotReady }
    let text = chunks[index]
    let engine = try await engineProvider()
    let clip = try await engine.speak(text, voice: voice)
    guard !clip.samples.isEmpty, let format = AVAudioFormat(standardFormatWithSampleRate: clip.sampleRate, channels: 1),
      let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(clip.samples.count)),
      let data = buffer.floatChannelData?[0]
    else { throw SpeechError.message("The voice returned no audio for this part.") }
    clip.samples.withUnsafeBufferPointer { data.update(from: $0.baseAddress!, count: clip.samples.count) }
    buffer.frameLength = AVAudioFrameCount(clip.samples.count)
    var last = clip.samples.count - 1
    while last > 0 && abs(clip.samples[last]) < 0.004 { last -= 1 }
    let keep = Int(0.08 * clip.sampleRate)
    let frames = AVAudioFrameCount(min(clip.samples.count, last + keep))
    return PreparedPart(index: index, voice: voice, clip: clip, buffer: buffer, frames: frames)
  }

  // MARK: Timing

  private func currentTime() -> Double? {
    guard let nodeTime = node.lastRenderTime, let playerTime = node.playerTime(forNodeTime: nodeTime) else { return nil }
    return Double(playerTime.sampleTime - baseSample) / playerTime.sampleRate
  }

  private func updateWord(at time: Double) {
    guard let words = current?.clip.words else { wordRange = nil; return }
    let word = words.first { $0.start <= time && time < $0.end }
    wordRange = word.map { NSRange(location: $0.startChar, length: $0.endChar - $0.startChar) }
  }

  private func tick() {
    ticker?.cancel()
    ticker = Task { [weak self] in
      while !Task.isCancelled {
        guard let self, self.phase == .playing else { return }
        if !self.scrubbing, let time = self.currentTime() {
          let within = min(max(0, time + self.seekOffset), self.duration)
          self.elapsed = within
          self.updateWord(at: within)
        }
        try? await Task.sleep(for: .milliseconds(35))
      }
    }
  }
}

/// Plays one short line through its own player, for voice previews.
@MainActor
final class PreviewPlayer: NSObject, ObservableObject, AVAudioPlayerDelegate {
  @Published var voice: String?
  @Published var loading = false
  @Published var error: String?
  private var player: AVAudioPlayer?
  private var task: Task<Void, Never>?

  func toggle(_ voice: Voice, engine: @escaping @MainActor () async throws -> any SpeechEngine) {
    if self.voice == voice.id { stop(); return }
    stop()
    self.voice = voice.id
    loading = true
    task = Task {
      do {
        let clip = try await engine().speak("This is \(voice.name), reading a short line from your book.", voice: voice.id)
        try Task.checkCancellation()
        guard self.voice == voice.id else { return }
        let audio = try AVAudioPlayer(data: WAV.data(samples: clip.samples, sampleRate: Int(clip.sampleRate)))
        audio.delegate = self
        player = audio
        loading = false
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .spokenAudio)
        try? AVAudioSession.sharedInstance().setActive(true)
        if !audio.play() { throw SpeechError.message("Audio output is unavailable.") }
      } catch is CancellationError {
      } catch {
        self.error = error.localizedDescription
        self.voice = nil
        loading = false
      }
    }
  }

  func stop() {
    task?.cancel()
    player?.stop()
    player = nil
    voice = nil
    loading = false
  }

  nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
    Task { @MainActor [weak self] in
      self?.player = nil
      self?.voice = nil
    }
  }
}

enum WAV {
  /// 16-bit mono PCM WAV from float samples.
  static func data(samples: [Float], sampleRate: Int) -> Data {
    var data = Data()
    func append<T: FixedWidthInteger>(_ value: T) { withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) } }
    let byteCount = UInt32(samples.count * 2)
    data.append(contentsOf: Array("RIFF".utf8)); append(UInt32(36 + byteCount)); data.append(contentsOf: Array("WAVE".utf8))
    data.append(contentsOf: Array("fmt ".utf8)); append(UInt32(16)); append(UInt16(1)); append(UInt16(1))
    append(UInt32(sampleRate)); append(UInt32(sampleRate * 2)); append(UInt16(2)); append(UInt16(16))
    data.append(contentsOf: Array("data".utf8)); append(byteCount)
    for sample in samples { append(Int16(max(-1, min(1, sample)) * 32767)) }
    return data
  }
}
