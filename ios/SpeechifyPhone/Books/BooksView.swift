import SwiftUI

/// The first screen: a Continue card, then the Kindle library. No tab bar.
struct BooksView: View {
  @EnvironmentObject private var model: AppModel
  @EnvironmentObject private var playback: Playback
  @EnvironmentObject private var voice: VoiceModel
  @EnvironmentObject private var kindle: KindleReader

  var body: some View {
    ZStack(alignment: .bottom) {
      ScrollView {
        VStack(alignment: .leading, spacing: 0) {
          header.padding(.top, 8)
          if model.books.isEmpty {
            EmptyShelf().padding(.top, 48)
          } else {
            if let book = model.continueBook, let place = model.place {
              ContinueCard(book: book, place: place).padding(.top, 22)
            }
            Text("Your Kindle library").font(.system(size: 17, weight: .semibold)).foregroundStyle(UI.ink).padding(.top, 30)
            grid.padding(.top, 14)
            Text("From your Amazon account · " + updatedLabel)
              .font(.system(size: 12.5)).foregroundStyle(UI.muted).padding(.top, 16)
          }
          Spacer(minLength: playback.hasSession ? 110 : 60)
        }
        .padding(.horizontal, 20)
      }
      .background(UI.page)
      if model.preferences.signedIn {
        // Keeps the Kindle session alive and the library fresh while Books is showing.
        KindleWebView(reader: kindle).frame(width: 1, height: 1).opacity(0.02).allowsHitTesting(false)
      }
      VStack(spacing: 10) {
        if !voice.state.isReady { VoiceDownloadLine() }
        if playback.hasSession { PillPlayer(palette: .paper) }
      }
      .padding(.horizontal, 20).padding(.bottom, 30)
    }
    .onAppear {
      if model.preferences.signedIn { kindle.start(at: nil) }
    }
  }

  private var header: some View {
    HStack(alignment: .center) {
      Text("Books").font(.system(size: 30, weight: .heavy)).foregroundStyle(UI.ink)
      Spacer()
      Button { model.showVoices = true } label: {
        Chip(text: model.voiceLine, icon: voice.state.isReady ? nil : "arrow.down.circle")
      }.buttonStyle(.plain)
      Button { model.showSettings = true } label: {
        Image(systemName: "gearshape").font(.system(size: 17, weight: .medium)).foregroundStyle(UI.ink)
          .frame(width: 36, height: 36).background(UI.fill, in: Circle())
      }.buttonStyle(.plain)
    }
  }

  private var grid: some View {
    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 14), count: 3), spacing: 18) {
      ForEach(model.books) { book in
        Button { model.open(book) } label: {
          VStack(alignment: .leading, spacing: 6) {
            Cover(url: book.cover, title: book.title).frame(height: 150)
            Text(book.title).font(.system(size: 12.5, weight: .medium)).foregroundStyle(UI.ink).lineLimit(2).multilineTextAlignment(.leading)
          }
        }.buttonStyle(.plain)
      }
    }
  }

  private var updatedLabel: String {
    guard let date = model.booksUpdated else { return "not updated yet" }
    let formatter = RelativeDateTimeFormatter()
    formatter.unitsStyle = .short
    let text = formatter.localizedString(for: date, relativeTo: Date())
    return text.hasPrefix("in ") || abs(date.timeIntervalSinceNow) < 60 ? "updated just now" : "updated " + text
  }
}

struct Cover: View {
  let url: String?
  let title: String
  var radius: CGFloat = 6
  var body: some View {
    GeometryReader { geometry in
      ZStack {
        RoundedRectangle(cornerRadius: radius).fill(UI.fill)
        if let url, let parsed = URL(string: url) {
          AsyncImage(url: parsed) { phase in
            if let image = phase.image { image.resizable().scaledToFill() } else { placeholder }
          }
        } else { placeholder }
      }
      .frame(width: geometry.size.width, height: geometry.size.height)
      .clipShape(RoundedRectangle(cornerRadius: radius))
      .overlay(RoundedRectangle(cornerRadius: radius).strokeBorder(UI.line, lineWidth: 0.5))
    }
  }
  private var placeholder: some View {
    Text(title).font(.reading(11, weight: .semibold)).foregroundStyle(UI.muted).padding(6).multilineTextAlignment(.center)
  }
}

struct ContinueCard: View {
  @EnvironmentObject private var model: AppModel
  let book: Book
  let place: ReadingPlace
  var body: some View {
    Button { model.continueReading() } label: {
      HStack(spacing: 16) {
        Cover(url: book.cover, title: book.title).frame(width: 72, height: 104)
        VStack(alignment: .leading, spacing: 5) {
          Text("Continue").font(.system(size: 11.5, weight: .semibold)).foregroundStyle(UI.muted).textCase(.uppercase).kerning(0.6)
          Text(book.title).font(.system(size: 17, weight: .semibold)).foregroundStyle(UI.ink).lineLimit(2)
          Text(placeLine).font(.system(size: 13)).foregroundStyle(UI.muted).lineLimit(1)
          GeometryReader { geometry in
            ZStack(alignment: .leading) {
              Capsule().fill(UI.line)
              Capsule().fill(UI.ink).frame(width: geometry.size.width * (place.percent ?? 0))
            }
          }.frame(height: 3).padding(.top, 6)
        }
        Spacer()
        Image(systemName: "play.fill").font(.system(size: 15, weight: .bold)).foregroundStyle(.white)
          .frame(width: 44, height: 44).background(UI.ink, in: Circle())
      }
      .padding(16).background(UI.fill, in: RoundedRectangle(cornerRadius: 18))
    }.buttonStyle(.plain)
  }
  private var placeLine: String {
    var parts: [String] = []
    if !place.location.isEmpty { parts.append(place.location.replacingOccurrences(of: "●", with: "·")) }
    else if let percent = place.percent { parts.append("\(Int(percent * 100))%") }
    return parts.isEmpty ? "Pick up where you left off" : parts.joined(separator: " · ")
  }
}

/// Books before any Kindle library has been seen: one explanation, one button.
struct EmptyShelf: View {
  @EnvironmentObject private var model: AppModel
  @EnvironmentObject private var kindle: KindleReader
  var body: some View {
    VStack(alignment: .leading, spacing: 18) {
      HStack(alignment: .bottom, spacing: 8) {
        ForEach(0..<4, id: \.self) { i in
          RoundedRectangle(cornerRadius: 4).fill(UI.fill).overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(UI.line))
            .frame(width: 52, height: [78, 70, 84, 66][i])
        }
      }
      Rectangle().fill(UI.line).frame(height: 2).frame(maxWidth: 232)
      Text(model.preferences.signedIn ? "Your Kindle books are loading" : "Your Kindle books will appear here")
        .font(.system(size: 22, weight: .bold)).foregroundStyle(UI.ink).padding(.top, 6)
      Text("Your books live in your Amazon account. Kindle for Web opens inside this app, and your password goes to Amazon only.")
        .font(.system(size: 15)).foregroundStyle(UI.muted).lineSpacing(3)
      Button { model.signIn() } label: {
        Text(model.preferences.signedIn ? "Open Kindle library" : "Sign in to Amazon")
          .font(.system(size: 16, weight: .semibold)).foregroundStyle(.white)
          .frame(maxWidth: .infinity).frame(height: 52).background(UI.ink, in: Capsule())
      }.buttonStyle(.plain).padding(.top, 6)
      Text("read.amazon.com, in the app · no account with us").font(.system(size: 12.5)).foregroundStyle(UI.muted)
        .frame(maxWidth: .infinity)
    }
  }
}

/// The pill-shaped download line at the bottom of Books.
struct VoiceDownloadLine: View {
  @EnvironmentObject private var voice: VoiceModel
  var body: some View {
    Button {
      switch voice.state {
      case .missing, .failed: voice.download()
      case .downloading: voice.cancelDownload()
      default: break
      }
    } label: {
      VStack(alignment: .leading, spacing: 0) {
        HStack {
          Image(systemName: icon).font(.system(size: 13, weight: .semibold))
          Text(label).font(.system(size: 13.5, weight: .medium)).lineLimit(1)
          Spacer()
          if case .downloading = voice.state { Text("Cancel").font(.system(size: 13, weight: .semibold)) }
        }
        .foregroundStyle(UI.ink).padding(.horizontal, 16).frame(height: 44)
        GeometryReader { geometry in
          ZStack(alignment: .leading) {
            Rectangle().fill(UI.line)
            Rectangle().fill(UI.ink).frame(width: geometry.size.width * fraction)
          }
        }.frame(height: 3)
      }
      .background(UI.fill).clipShape(RoundedRectangle(cornerRadius: 14))
    }.buttonStyle(.plain)
  }
  private var fraction: Double {
    switch voice.state {
    case .downloading(let value): value
    case .loading, .ready: 1
    default: 0
    }
  }
  private var icon: String {
    switch voice.state {
    case .downloading: "arrow.down.circle"
    case .failed: "exclamationmark.circle"
    default: "waveform"
    }
  }
  private var label: String {
    switch voice.state {
    case .missing: "Download the voice · about 550 MB · Wi‑Fi"
    case .downloading(let value): "Downloading the voice · \(Int(value * 100))%"
    case .loading: "Loading the voice"
    case .ready: "Voice ready"
    case .failed(let message): message
    }
  }
}

/// Kindle for Web, full screen, for signing in and browsing the library.
struct KindleWebScreen: View {
  @EnvironmentObject private var model: AppModel
  @EnvironmentObject private var kindle: KindleReader
  var body: some View {
    VStack(spacing: 0) {
      HStack {
        Button("Done") { model.route = .books }.font(.system(size: 16, weight: .semibold)).foregroundStyle(UI.ink)
        Spacer()
        Text(kindle.onSignIn ? "Amazon sign in" : "Kindle library").font(.system(size: 15, weight: .semibold)).foregroundStyle(UI.ink)
        Spacer()
        Button { kindle.openLibrary() } label: { Image(systemName: "books.vertical") }.foregroundStyle(UI.ink)
      }
      .padding(.horizontal, 20).frame(height: 52).background(UI.page)
      Divider()
      KindleWebView(reader: kindle)
        .onAppear { kindle.start(at: nil) }
      if !kindle.books.isEmpty {
        HStack {
          Text("\(kindle.books.count) books found").font(.system(size: 13.5)).foregroundStyle(UI.muted)
          Spacer()
          Button("Show in Books") { model.route = .books }.font(.system(size: 14, weight: .semibold)).foregroundStyle(UI.ink)
        }
        .padding(.horizontal, 20).frame(height: 44).background(UI.fill)
      }
    }
    .background(UI.page)
  }
}
