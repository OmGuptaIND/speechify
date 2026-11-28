import Combine
import SwiftUI

enum Route: Equatable { case books, kindleWeb, reading }

@MainActor
final class AppModel: ObservableObject {
  @Published var preferences: Preferences { didSet { if preferences != oldValue { apply(); save() } } }
  @Published private(set) var books: [Book]
  @Published private(set) var place: ReadingPlace?
  @Published private(set) var booksUpdated: Date?
  @Published var route = Route.books
  @Published var showPlayer = false
  @Published var showVoices = false
  @Published var showSettings = false
  @Published var stopAfterPage = false

  let playback = Playback()
  let voiceModel = VoiceModel()
  let kindle = KindleReader()
  private let nowPlaying = NowPlaying()
  private let liveActivity = LiveActivityController()
  private var sleepTask: Task<Void, Never>?
  private var bag: Set<AnyCancellable> = []

  init() {
    let saved = Storage.load()
    preferences = saved.preferences
    books = saved.books
    place = saved.place
    booksUpdated = saved.booksUpdated
    playback.engineProvider = { [voiceModel] in try await voiceModel.engine() }
    apply()
    nowPlaying.bind(playback: playback, model: self)
    liveActivity.bind(playback: playback, model: self)
    kindle.placeChanged = { [weak self] place in
      self?.place = place
      self?.preferences.kindleURL = place.url
      self?.save()
    }
    kindle.booksChanged = { [weak self] books in
      guard let self else { return }
      self.books = books
      self.booksUpdated = Date()
      if !self.preferences.signedIn { self.preferences.signedIn = true }
      self.save()
    }
    kindle.watch(playback: playback, autoTurn: { [weak self] in
      guard let self else { return false }
      if self.stopAfterPage { self.stopAfterPage = false; return false }
      return self.preferences.autoTurn && self.preferences.sleepTimer != .pageEnd
    }, voice: { [weak self] in self?.preferences.voice ?? Voice.defaultID })
    playback.$index.removeDuplicates().sink { [weak self] index in
      guard let self, self.playback.hasSession, self.playback.source == .kindle, self.playback.text == self.kindle.passage else { return }
      self.kindle.rememberProgress(part: index, of: self.playback.chunks.count)
    }.store(in: &bag)
    playback.$phase.removeDuplicates().sink { [weak self] phase in self?.sleepTimer(phase: phase) }.store(in: &bag)
    if CommandLine.arguments.contains("--sample") { loadSample() }
  }

  /// `--sample`: a page of text and a book card, so every screen can be seen without signing in.
  private func loadSample() {
    let book = Book(id: "sample", title: "Why We Sleep", author: "Matthew Walker",
      cover: "https://covers.openlibrary.org/b/isbn/9781501144318-L.jpg", url: nil)
    books = [book]
    booksUpdated = Date()
    place = ReadingPlace(bookID: book.id, title: book.title, author: book.author, cover: book.cover,
      location: "Location 412 of 3,120 · 13%", percent: 0.13, part: 2, parts: 9, url: nil, updated: Date())
    let passage = [
      "Sleep is the single most effective thing we can do to reset our brain and body health each day.",
      "It is not an optional lifestyle luxury.",
      "Within the brain, sleep enriches a diversity of functions, including our ability to learn, memorize, and make logical decisions and choices.",
      "It recalibrates our emotional brain circuits, allowing us to navigate next-day social and psychological challenges with cool-headed composure.",
      "Two main factors determine when you want to sleep and when you want to be awake.",
    ].joined(separator: " ")
    playback.load(passage, source: .sample, voice: preferences.voice)
    playback.jump(to: 2)
    playback.pause()
  }

  private func apply() {
    playback.rate = Float(preferences.rate)
    playback.voice = preferences.voice
    playback.pauseWhenRouteLost = preferences.pauseWhenHeadphonesRemoved
  }

  func save() {
    Storage.save(Persisted(preferences: preferences, books: books, place: place, booksUpdated: booksUpdated))
  }

  // MARK: Books

  var continueBook: Book? {
    guard let place else { return nil }
    return books.first { $0.id == place.bookID }
      ?? Book(id: place.bookID, title: place.title, author: place.author, cover: place.cover, url: place.url)
  }

  func open(_ book: Book) {
    kindle.open(book)
    route = .reading
  }

  func continueReading() {
    guard let book = continueBook else { return }
    var target = book
    if let url = place?.url { target.url = url }
    open(target)
  }

  func signIn() {
    kindle.currentBook = nil
    kindle.openLibrary()
    route = .kindleWeb
  }

  func leaveReading() {
    if playback.hasSession { playback.stop() }
    kindle.stopWatching()
    kindle.currentBook = nil
    kindle.openLibrary()
    route = .books
  }

  func readVisiblePage(from part: Int? = nil) {
    if !voiceModel.state.isReady, case .missing = voiceModel.state { voiceModel.download() }
    Task { await kindle.readPage(playback: playback, voice: preferences.voice, from: part) }
  }

  // MARK: Sleep timer

  private func sleepTimer(phase: Playback.Phase) {
    sleepTask?.cancel()
    guard phase == .playing, let seconds = preferences.sleepTimer.seconds else { return }
    sleepTask = Task { [weak self] in
      try? await Task.sleep(for: .seconds(seconds))
      guard let self, !Task.isCancelled else { return }
      self.playback.pause()
    }
  }

  var voiceLine: String {
    switch voiceModel.state {
    case .missing: "Voice not downloaded"
    case .downloading(let fraction): "Downloading the voice · \(Int(fraction * 100))%"
    case .loading: "Loading the voice"
    case .ready: Voice.named(preferences.voice) + " · " + Self.rateLabel(preferences.rate)
    case .failed(let message): message
    }
  }

  static func rateLabel(_ rate: Double) -> String {
    let rounded = (rate * 10).rounded() / 10
    return rounded == rounded.rounded() ? "\(Int(rounded))×" : String(format: "%.1f×", rounded)
  }
}
