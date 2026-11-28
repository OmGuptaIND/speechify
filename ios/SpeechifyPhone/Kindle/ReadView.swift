import SwiftUI

/// The book: Kindle's own page with the sentence being read washed over it.
struct ReadView: View {
  @EnvironmentObject private var model: AppModel
  @EnvironmentObject private var playback: Playback
  @EnvironmentObject private var kindle: KindleReader
  @Environment(\.colorScheme) private var scheme
  private var palette: ReadingPalette { ReadingPalette.resolve(model.preferences.theme, scheme) }

  var body: some View {
    ZStack(alignment: .bottom) {
      VStack(spacing: 0) {
        header
        GeometryReader { geometry in
          ZStack(alignment: .topLeading) {
            KindleWebView(reader: kindle)
            if !kindle.overlayShowing {
              marks.allowsHitTesting(false)
              tapLayer
            }
          }
          .onAppear { kindle.viewSize = geometry.size }
          .onChange(of: geometry.size) { _, size in kindle.viewSize = size }
        }
        footer
      }
      VStack(spacing: 10) {
        if let notice = kindle.notice {
          NoticeBar(text: notice) { kindle.notice = nil }
        } else if let error = playback.error {
          NoticeBar(text: error) { playback.error = nil }
        }
        if playback.hasSession {
          PillPlayer(palette: palette)
        } else {
          Button { model.readVisiblePage() } label: {
            HStack(spacing: 8) {
              if kindle.busy { ProgressView().tint(palette.pillText) } else {
                Image(systemName: "play.fill").font(.system(size: 14, weight: .bold))
              }
              Text(kindle.inBook ? "Read this page" : "Open a book to start").font(.system(size: 15, weight: .semibold))
            }
            .foregroundStyle(palette.pillText).padding(.horizontal, 22).frame(height: 52)
            .background(palette.pill, in: Capsule()).shadow(color: .black.opacity(0.18), radius: 14, y: 6)
          }.buttonStyle(.plain).disabled(kindle.busy || !kindle.inBook)
        }
      }
      .padding(.horizontal, 20).padding(.bottom, 30)
    }
    .background(palette.background)
    .onAppear { kindle.start(at: model.preferences.kindleURL) }
  }

  private var header: some View {
    VStack(spacing: 8) {
      HStack(spacing: 12) {
        Button { model.leaveReading() } label: {
          HStack(spacing: 4) {
            Image(systemName: "chevron.left").font(.system(size: 15, weight: .semibold))
            Text("Books").font(.system(size: 15, weight: .medium))
          }.foregroundStyle(palette.ink)
        }.buttonStyle(.plain)
        Spacer()
        Text(kindle.title).font(.system(size: 14.5, weight: .semibold)).foregroundStyle(palette.ink).lineLimit(1)
        Spacer()
        Button { model.showSettings = true } label: {
          Text("Aa").font(.system(size: 15, weight: .semibold)).foregroundStyle(palette.ink)
        }.buttonStyle(.plain)
      }
      HStack {
        Button { model.preferences.autoTurn.toggle() } label: {
          Chip(text: model.preferences.autoTurn ? "Pages turn with the voice" : "Pages stay put",
            icon: model.preferences.autoTurn ? "arrow.right.doc.on.clipboard" : "hand.raised",
            fill: palette.wash, ink: palette.ink)
        }.buttonStyle(.plain)
        Spacer()
        if kindle.onLibrary {
          Text("Pick a book from your library").font(.system(size: 12.5)).foregroundStyle(palette.line)
        }
      }
    }
    .padding(.horizontal, 20).padding(.top, 8).padding(.bottom, 10)
  }

  private var footer: some View {
    VStack(spacing: 8) {
      HStack {
        Text(kindle.location.isEmpty ? " " : kindle.location.replacingOccurrences(of: "●", with: "·"))
        Spacer()
        if playback.hasSession && playback.source == .kindle {
          Text("Part \(playback.index + 1) of \(playback.chunks.count) on this page")
        }
      }
      .font(.system(size: 11.5)).monospacedDigit().foregroundStyle(palette.line).padding(.horizontal, 20)
      GeometryReader { geometry in
        ZStack(alignment: .leading) {
          Rectangle().fill(palette.wash)
          Rectangle().fill(palette.line).frame(width: geometry.size.width * (kindle.percent ?? 0))
        }
      }.frame(height: 2)
    }
    .padding(.top, 8).padding(.bottom, playback.hasSession ? 96 : 96)
  }

  /// Tapping a section reads from it. Only the text strips take the touch.
  private var tapLayer: some View {
    let shapes = kindle.parts.indices.flatMap { kindle.strips(forPart: $0) }.map { $0.insetBy(dx: -5, dy: -4) }
    return Color.clear
      .contentShape(StripsShape(rects: shapes))
      .onTapGesture { location in
        guard let part = kindle.part(at: location) else { return }
        if playback.hasSession, playback.source == .kindle, playback.text == kindle.passage {
          playback.jump(to: part)
        } else {
          model.readVisiblePage(from: part)
        }
      }
      .allowsHitTesting(!kindle.parts.isEmpty)
  }

  @ViewBuilder private var marks: some View {
    let found = kindle.marks(playback: playback)
    if !playback.finished {
      ForEach(Array(found.part.enumerated()), id: \.offset) { _, rect in
        RoundedRectangle(cornerRadius: 5).fill(palette.ink.opacity(0.1))
          .frame(width: rect.width + 10, height: rect.height + 8)
          .position(x: rect.midX, y: rect.midY)
      }
      if let word = found.word {
        RoundedRectangle(cornerRadius: 4).fill(palette.ink.opacity(0.3))
          .frame(width: word.width + 6, height: word.height + 8)
          .position(x: word.midX, y: word.midY)
      }
    }
  }
}

struct StripsShape: Shape {
  let rects: [CGRect]
  func path(in rect: CGRect) -> Path {
    var path = Path()
    for r in rects { path.addRoundedRect(in: r, cornerSize: CGSize(width: 5, height: 5)) }
    return path
  }
}

struct NoticeBar: View {
  let text: String
  let dismiss: () -> Void
  var body: some View {
    HStack(spacing: 12) {
      Text(text).font(.system(size: 13.5)).foregroundStyle(UI.ink).lineLimit(3)
      Spacer()
      Button("Dismiss", action: dismiss).font(.system(size: 13.5, weight: .semibold)).foregroundStyle(UI.ink)
    }
    .padding(.horizontal, 16).padding(.vertical, 12).background(UI.page, in: RoundedRectangle(cornerRadius: 14))
    .shadow(color: .black.opacity(0.12), radius: 10, y: 4)
  }
}
