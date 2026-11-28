import AVFoundation
import Combine
import DesktopCore
import Foundation

struct Voice: Identifiable, Hashable {
  let id: String
  let name: String
  static let all = [
    Voice(id: "azelma", name: "Azelma"),
    Voice(id: "alba", name: "Alba"),
  ]
  static let defaultID = "azelma"
  static func named(_ id: String) -> String { all.first { $0.id == id }?.name ?? "Azelma" }
}

/// One synthesised part, decoded and ready to schedule.
private struct PreparedPart {
  let index: Int
  let voice: String
  let speech: Speech
  let file: AVAudioFile
  let url: URL
  /// Frames to play: trailing silence beyond 80 ms is dropped so parts join tightly.
  let frames: AVAudioFrameCount
}

/// Gapless reader: one audio engine, parts scheduled back to back at sample level.
@MainActor
final class Playback: NSObject, ObservableObject {
  @Published var text = ""
  @Published var phase = "idle"
  @Published var chunks: [String] = []
  /// True when the source text had a line break before this chunk.
  @Published var paragraphBreaks: [Bool] = []
  @Published var index = 0
  @Published var wordRange: NSRange?
  @Published var elapsed: Double = 0
  @Published var duration: Double = 0
  @Published var error: String?
  @Published var scrubbing = false
  /// Loudness of the voice right now, 0 to 1, for the speaking badge.
  @Published var level: Float = 0
  /// UTF-16 offset of each chunk inside `text`.
  @Published var chunkOffsets: [Int] = []
  /// Library entry this session belongs to, if any.
  @Published var sessionID: String?
  @Published var sessionTitle = ""
  @Published var sessionKind: LibraryKind = .pasted

  private let engine = AVAudioEngine()
  private let node = AVAudioPlayerNode()
  private let pitch = AVAudioUnitTimePitch()
  private var connectedFormat: AVAudioFormat?
  private var tapInstalled = false
  private var current: PreparedPart?
  private var queued: PreparedPart?
  private var prefetch: (index: Int, voice: String, task: Task<PreparedPart, Error>)?
  private var startTask: Task<Void, Never>?
  private var ticker: Task<Void, Never>?
  /// Sample position, in the node's timeline, where the current part begins.
  private var baseSample: AVAudioFramePosition = 0
  private var sampleRate: Double = 24000
  private var generation = 0
  private let highlight = ReadingHighlight()
  private var readingSource: ReadingSource?
  private var sourceOffsets: [Int] = []
  private var key = ""
  var voice = Voice.defaultID
  var port = 8767
  var rate: Float = 1 { didSet { pitch.rate = max(0.25, min(4, rate)) } }
  var hasSession: Bool { !chunks.isEmpty }
  var currentText: String { chunks.indices.contains(index) ? chunks[index] : "" }
  var playing: Bool { phase == "playing" || phase == "preparing" }
  var finished: Bool { phase == "finished" }

  override init() {
    super.init()
    engine.attach(node)
    engine.attach(pitch)
    pitch.rate = 1
  }

  // MARK: Sessions

  func readSelection(_ passage: String, from source: ReadingSource?, key: String, voice: String) throws {
    guard !passage.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, passage.count <= 50_000 else {
      throw DesktopError.message("Select a passage of 1 to 50,000 characters.")
    }
    let parts = TextChunks.split(passage)
    guard !parts.isEmpty else { throw DesktopError.message("Select a readable passage first.") }
    var offsets: [Int] = []
    var cursor = passage.startIndex
    for part in parts {
      guard let span = passage.range(of: part, options: .literal, range: cursor..<passage.endIndex) else {
        throw DesktopError.message("The selected text could not be located.")
      }
      offsets.append(NSRange(span, in: passage).location)
      cursor = span.upperBound
    }
    stop()
    text = passage
    chunks = parts
    paragraphBreaks = TextChunks.paragraphBreaks(in: passage, chunks: parts)
    readingSource = source
    sourceOffsets = offsets
    chunkOffsets = offsets
    sessionKind = source?.isWPS == true ? .document : .pasted
    sessionTitle = source?.windowTitle ?? Library.title(for: passage)
    sessionID = UUID().uuidString
    play(key: key, voice: voice)
  }

  /// Read a passage with no on-page source: pasted text, or a page of a Kindle book.
  func readPassage(_ passage: String, title: String, kind: LibraryKind, id: String? = nil,
    startingAt part: Int = 0, key: String, voice: String) throws
  {
    guard !passage.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, passage.count <= 50_000 else {
      throw DesktopError.message("Text is limited to 50,000 characters.")
    }
    let parts = TextChunks.split(passage)
    guard !parts.isEmpty else { throw DesktopError.message("Add some readable text first.") }
    stop()
    text = passage
    chunks = parts
    paragraphBreaks = TextChunks.paragraphBreaks(in: passage, chunks: parts)
    chunkOffsets = Self.offsets(of: parts, in: passage)
    sessionKind = kind
    sessionTitle = title
    sessionID = id ?? UUID().uuidString
    index = min(max(0, part), parts.count - 1)
    play(key: key, voice: voice)
  }

  static func offsets(of parts: [String], in passage: String) -> [Int] {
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

  private func mapCurrentPart() {
    guard let readingSource, sourceOffsets.indices.contains(index) else { return }
    highlight.prepare(currentText, offset: sourceOffsets[index], source: readingSource)
  }

  // MARK: Transport

  func play(key: String, voice: String) {
    error = nil
    self.key = key
    self.voice = voice
    if phase == "paused", current != nil {
      mapCurrentPart()
      node.play()
      phase = "playing"
      tick()
      return
    }
    if chunks.isEmpty {
      guard text.count <= 50000 else {
        error = "Text is limited to 50,000 characters."
        return
      }
      chunks = TextChunks.split(text)
      paragraphBreaks = TextChunks.paragraphBreaks(in: text, chunks: chunks)
      chunkOffsets = Self.offsets(of: chunks, in: text)
      if sessionID == nil {
        sessionKind = .pasted
        sessionTitle = Library.title(for: text)
        sessionID = UUID().uuidString
      }
      index = 0
    }
    guard !chunks.isEmpty else {
      error = "Add some readable text first."
      return
    }
    start(at: index, from: 0)
  }

  func pause() {
    highlight.clear()
    startTask?.cancel()
    node.pause()
    ticker?.cancel()
    level = 0
    phase = "paused"
  }

  func stop() {
    highlight.clear()
    generation += 1
    startTask?.cancel()
    ticker?.cancel()
    prefetch?.task.cancel()
    prefetch = nil
    node.stop()
    engine.stop()
    discard(current)
    discard(queued)
    current = nil
    queued = nil
    readingSource = nil
    sourceOffsets.removeAll()
    chunks = []
    paragraphBreaks = []
    chunkOffsets = []
    sessionID = nil
    sessionTitle = ""
    sessionKind = .pasted
    index = 0
    wordRange = nil
    elapsed = 0
    duration = 0
    level = 0
    error = nil
    phase = "idle"
  }

  func move(_ delta: Int) { jump(to: index + delta) }

  func jump(to target: Int) {
    guard !chunks.isEmpty else { return }
    let clamped = min(chunks.count - 1, max(0, target))
    start(at: clamped, from: 0)
  }

  func seek(_ time: Double) {
    guard let current, duration > 0 else { return }
    let clamped = min(max(0, time), max(0, duration - 0.05))
    elapsed = clamped
    updateWord(at: clamped)
    guard phase == "playing" || phase == "paused" else { return }
    let wasPaused = phase == "paused"
    restart(current, from: clamped, paused: wasPaused)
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

  /// Begin playing part `target`, synthesising it if it was not prepared ahead.
  private func start(at target: Int, from offset: Double) {
    generation += 1
    let token = generation
    startTask?.cancel()
    ticker?.cancel()
    node.stop()
    discard(current)
    if let queued, queued.index != target { discard(queued) }
    let reusable = queued?.index == target ? queued : nil
    current = nil
    queued = nil
    index = target
    mapCurrentPart()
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
    phase = ready == nil ? "preparing" : "playing"
    startTask = Task {
      do {
        let part: PreparedPart
        if let ready { part = try await ready.value } else { part = try await prepare(index: target, voice: voice) }
        try Task.checkCancellation()
        if readingSource != nil { try await highlight.waitForPageMap() }
        try Task.checkCancellation()
        guard token == generation else { discard(part); return }
        current = part
        duration = part.speech.duration
        try connect(part.file.processingFormat)
        baseSample = 0
        seekOffset = offset
        schedule(part, from: offset)
        node.play()
        phase = "playing"
        tick()
        prefetchNext()
      } catch is CancellationError {
        // A paused/stopped passage must never start playing after its request finishes.
      } catch {
        guard token == generation else { return }
        highlight.clear()
        self.error = error.localizedDescription
        phase = "paused"
      }
    }
  }

  private func restart(_ part: PreparedPart, from offset: Double, paused: Bool) {
    generation += 1
    ticker?.cancel()
    node.stop()
    baseSample = 0
    if let queued { discard(queued); self.queued = nil }
    seekOffset = offset
    schedule(part, from: offset)
    if !paused {
      node.play()
      tick()
    }
    prefetchNext()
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
      // Runs on the audio tap queue: must not touch main-actor state directly.
      node.installTap(onBus: 0, bufferSize: 1024, format: nil) { @Sendable [weak self] buffer, _ in
        guard let data = buffer.floatChannelData?[0] else { return }
        let count = Int(buffer.frameLength)
        guard count > 0 else { return }
        var sum: Float = 0
        for i in 0..<count { sum += data[i] * data[i] }
        let rms = (sum / Float(count)).squareRoot()
        // Speech sits roughly between -45 dB (silence between words) and -8 dB (stressed syllables).
        let decibels = 20 * log10(max(rms, 1e-6))
        let target = min(1, max(0, (decibels + 45) / 37))
        Task { @MainActor [weak self] in
          guard let self, self.phase == "playing" else { return }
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

  /// Queue a part on the node. The completion fires when its audio has been heard.
  private func schedule(_ part: PreparedPart, from offset: Double) {
    let startFrame = AVAudioFramePosition(offset * part.file.processingFormat.sampleRate)
    let total = AVAudioFramePosition(part.frames)
    guard startFrame < total else { return }
    let frames = AVAudioFrameCount(total - startFrame)
    let token = generation
    let finished = part.index
    node.scheduleSegment(part.file, startingFrame: startFrame, frameCount: frames, at: nil, completionCallbackType: .dataPlayedBack) { @Sendable [weak self] _ in
      Task { @MainActor [weak self] in self?.partDidFinish(finished, token: token) }
    }
  }

  private func partDidFinish(_ finished: Int, token: Int) {
    guard token == generation, let current, current.index == finished, phase == "playing" else { return }
    baseSample += AVAudioFramePosition(current.frames) - AVAudioFramePosition(seekOffset * sampleRate)
    seekOffset = 0
    discard(current)
    if let queued {
      // Already playing: the next part was scheduled behind this one.
      self.current = queued
      self.queued = nil
      index = queued.index
      duration = queued.speech.duration
      wordRange = nil
      mapCurrentPart()
      prefetchNext()
      return
    }
    self.current = nil
    if index + 1 < chunks.count {
      start(at: index + 1, from: 0)
    } else {
      highlight.clear()
      ticker?.cancel()
      phase = "finished"
      wordRange = nil
      elapsed = duration
      level = 0
    }
  }

  /// Synthesise the part after the current one and queue it behind, so the join is gapless.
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
      guard token == self.generation, self.queued == nil, self.current?.index == next - 1, self.phase == "playing" || self.phase == "paused" else {
        if self.prefetch?.index != next { self.discard(part) }
        return
      }
      self.prefetch = nil
      self.queued = part
      self.schedule(part, from: 0)
    }
  }

  /// Ask the reader for a part, write it to a temporary file and open it for the engine.
  private func prepare(index: Int, voice: String) async throws -> PreparedPart {
    let text = chunks[index]
    let api = ReaderAPI(key: key, port: port)
    let speech = try await api.speak(text, voice: voice)
    guard let data = Data(base64Encoded: speech.audio) else {
      throw DesktopError.message("The reader returned invalid audio.")
    }
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("speechify-part-\(UUID().uuidString).wav")
    try data.write(to: url, options: .atomic)
    let file = try AVAudioFile(forReading: url)
    let frames = try Self.trimmedLength(of: file)
    return PreparedPart(index: index, voice: voice, speech: speech, file: file, url: url, frames: frames)
  }

  /// Length without trailing silence beyond 80 ms, so parts join tightly.
  private static func trimmedLength(of file: AVAudioFile) throws -> AVAudioFrameCount {
    let total = AVAudioFrameCount(file.length)
    guard total > 0, let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: total) else { return total }
    file.framePosition = 0
    try file.read(into: buffer)
    file.framePosition = 0
    guard let data = buffer.floatChannelData?[0] else { return total }
    var last = Int(buffer.frameLength) - 1
    while last > 0 && abs(data[last]) < 0.004 { last -= 1 }
    let keep = Int(0.08 * file.processingFormat.sampleRate)
    return AVAudioFrameCount(min(Int(total), last + keep))
  }

  private func discard(_ part: PreparedPart?) {
    guard let part else { return }
    try? FileManager.default.removeItem(at: part.url)
  }

  // MARK: Timing

  private func currentTime() -> Double? {
    guard let nodeTime = node.lastRenderTime, let playerTime = node.playerTime(forNodeTime: nodeTime) else { return nil }
    let samples = Double(playerTime.sampleTime - baseSample)
    return samples / playerTime.sampleRate
  }

  private func updateWord(at time: Double) {
    let word = current?.speech.words.first { $0.start <= time && time < $0.end }
    if readingSource != nil { highlight.show(word: word) }
    wordRange = word.map { NSRange(location: $0.start_char, length: $0.end_char - $0.start_char) }
  }

  private func tick() {
    ticker?.cancel()
    ticker = Task { [weak self] in
      while !Task.isCancelled {
        guard let self, self.phase == "playing" else { return }
        if !self.scrubbing, let time = self.currentTime() {
          let within = min(max(0, time + self.seekOffset), self.duration)
          self.elapsed = within
          self.updateWord(at: within)
        }
        try? await Task.sleep(for: .milliseconds(35))
      }
    }
  }

  /// Seconds into the part that the node's timeline started from (after a seek).
  private var seekOffset: Double = 0
}

/// Plays short voice samples without touching the Listen session.
@MainActor
final class PreviewPlayer: NSObject, ObservableObject, AVAudioPlayerDelegate {
  @Published var voice: String?
  @Published var loading = false
  @Published var error: String?
  private var player: AVAudioPlayer?
  private var task: Task<Void, Never>?

  func toggle(_ voice: Voice, key: String, port: Int) {
    if self.voice == voice.id {
      stop()
      return
    }
    stop()
    self.voice = voice.id
    loading = true
    task = Task {
      do {
        let result = try await ReaderAPI(key: key, port: port).speak(
          "This is \(voice.name), reading a short sample.", voice: voice.id)
        try Task.checkCancellation()
        guard self.voice == voice.id, let data = Data(base64Encoded: result.audio) else { return }
        let audio = try AVAudioPlayer(data: data)
        audio.delegate = self
        player = audio
        loading = false
        if !audio.play() { throw DesktopError.message("Audio output is unavailable.") }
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
