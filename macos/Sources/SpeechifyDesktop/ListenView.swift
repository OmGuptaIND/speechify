import AppKit
import DesktopCore
import SwiftUI

/// Pasted text, read in the same focus view as a Kindle book.
struct ListenView: View {
  @EnvironmentObject private var model: AppModel
  @EnvironmentObject private var playback: Playback
  @Environment(\.colorScheme) private var scheme
  @FocusState private var editing: Bool
  @State private var showAppearance = false

  private var palette: ReadingPalette { ReadingPalette.resolve(model.preferences.readingTheme, scheme) }
  private var size: CGFloat { CGFloat(model.preferences.readingSize) }

  var body: some View {
    VStack(spacing: 0) {
      VStack(spacing: 0) {
        FocusBar(palette: palette, backTitle: "Home", back: { model.destination = .home }, title: titleText) {
          if playback.hasSession {
            barButton("pencil", label: "Edit text") {
              let text = playback.text
              playback.stop()
              playback.text = text
              editing = true
            }
          }
          Button("Aa") { showAppearance.toggle() }
            .buttonStyle(.plain).font(.system(size: 13, weight: .semibold, design: .serif))
            .foregroundStyle(palette.line).frame(width: 30, height: 30)
            .popover(isPresented: $showAppearance, arrowEdge: .bottom) { AppearancePopover() }
            .accessibilityLabel("Text appearance")
          Button {
            playback.stop()
            playback.text = ""
            editing = true
          } label: {
            HStack(spacing: 6) {
              Image(systemName: "plus").font(.system(size: 11, weight: .bold))
              Text("New text").font(.system(size: 12.5, weight: .medium))
            }
            .foregroundStyle(palette.ink).padding(.horizontal, 12).frame(height: 30)
            .overlay(Capsule().stroke(palette.wash, lineWidth: 1))
          }
          .buttonStyle(.plain)
        }
        ScrollViewReader { proxy in
          ScrollView {
            surface
              .frame(maxWidth: 620)
              .padding(.top, 28).padding(.bottom, 32)
              .frame(maxWidth: .infinity)
          }
          .onChange(of: playback.index) { _, index in
            withAnimation(.easeInOut(duration: 0.25)) { proxy.scrollTo(index, anchor: .center) }
          }
        }
      }
      footerControls
      locationLine
      progressLine
    }
    .background(palette.background)
    .onAppear { if !playback.hasSession { editing = true } }
  }

  private var titleText: Text {
    if playback.hasSession {
      let kind = playback.sessionKind == .pasted ? "pasted text" : playback.sessionKind.label.lowercased()
      return Text(playback.sessionTitle).fontWeight(.semibold).foregroundColor(palette.ink)
        + Text(" · \(kind) · \(words) words")
    }
    return Text(playback.text.isEmpty ? "Pasted text" : "Pasted text · \(words) words")
  }
  private var words: Int { playback.text.split { $0.isWhitespace || $0.isNewline }.count }

  private func barButton(_ symbol: String, label: String, action: @escaping () -> Void) -> some View {
    Button(action: action) {
      Image(systemName: symbol).font(.system(size: 13, weight: .medium)).foregroundStyle(palette.line)
        .frame(width: 30, height: 30).contentShape(Rectangle())
    }
    .buttonStyle(.plain).accessibilityLabel(label)
  }

  // MARK: Reading surface

  @ViewBuilder private var surface: some View {
    if playback.hasSession {
      VStack(alignment: .leading, spacing: 0) {
        ForEach(playback.chunks.indices, id: \.self) { index in
          let current = index == playback.index && !playback.finished
          Text(attributed(index))
            .font(.system(size: size, design: .serif)).lineSpacing(size * 0.62)
            .foregroundStyle(colour(for: index))
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 6).padding(.vertical, 3)
            .background(current ? palette.wash : Color.clear, in: RoundedRectangle(cornerRadius: 6))
            .padding(.top, index > 0 && playback.paragraphBreaks[safe: index] == true ? size * 0.9 : 0)
            .contentShape(Rectangle())
            .onTapGesture { playback.jump(to: index) }
            .id(index)
            .accessibilityAddTraits(.isButton)
            .accessibilityHint("Reads from this part")
        }
      }
      .textSelection(.enabled)
      .padding(.horizontal, 10)
    } else {
      TextEditor(text: $playback.text)
        .font(.system(size: size, design: .serif)).lineSpacing(size * 0.62)
        .foregroundStyle(palette.ink)
        .scrollContentBackground(.hidden).scrollDisabled(true)
        .focused($editing)
        .frame(minHeight: 420, alignment: .topLeading)
        .padding(.horizontal, 10)
        .accessibilityLabel("Text to read")
        .overlay(alignment: .topLeading) {
          if playback.text.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
              Text("Paste or type something to listen to.")
                .font(.system(size: size, design: .serif)).foregroundStyle(palette.muted)
              Text("⌘V to paste. Press Space or the play button to start.")
                .font(.system(size: 12)).foregroundStyle(palette.muted)
            }
            .padding(.top, 2).padding(.leading, 15).allowsHitTesting(false)
          }
        }
        .overlay(alignment: .bottomTrailing) {
          if playback.text.count > 45000 {
            Text("\(playback.text.count) / 50,000")
              .font(.system(size: 11)).monospacedDigit()
              .foregroundStyle(playback.text.count > 50000 ? Color.errorText : palette.muted)
          }
        }
    }
  }

  private func colour(for index: Int) -> Color {
    if playback.finished { return palette.ink }
    if index == playback.index { return palette.ink }
    if index < playback.index { return palette.muted }
    return index == playback.index + 1 ? palette.dim : palette.muted
  }

  private func attributed(_ index: Int) -> AttributedString {
    let source = playback.chunks[index]
    var value = AttributedString(source)
    guard index == playback.index, let range = playback.wordRange, range.length > 0,
      let swiftRange = Range(range, in: source),
      let start = AttributedString.Index(swiftRange.lowerBound, within: value),
      let end = AttributedString.Index(swiftRange.upperBound, within: value)
    else { return value }
    value[start..<end].backgroundColor = palette.ink
    value[start..<end].foregroundColor = palette.background
    return value
  }

  // MARK: Footer

  private var locationLine: some View {
    HStack {
      Text(playback.hasSession ? "Part \(playback.index + 1) of \(playback.chunks.count)" : " ")
      Spacer()
      Text(timeLeft)
      Spacer()
      Text(playback.hasSession ? "\(Int(progress * 100))%" : " ")
    }
    .font(.system(size: 11.5)).monospacedDigit().foregroundStyle(palette.line)
    .frame(maxWidth: 620).padding(.top, 14).padding(.horizontal, 24).frame(maxWidth: .infinity)
  }

  private var timeLeft: String {
    guard playback.hasSession else { return playback.text.isEmpty ? " " : listeningTime(characters: playback.text.count, rate: model.preferences.rate) }
    let remaining = playback.chunks[playback.index...].reduce(0) { $0 + $1.count }
    return playback.finished ? "Finished" : "\(listeningTime(characters: remaining, rate: model.preferences.rate)) left"
  }

  private var progress: Double {
    guard playback.hasSession, playback.chunks.count > 0 else { return 0 }
    let partShare = playback.duration > 0 ? min(1, playback.elapsed / playback.duration) : 0
    return (Double(playback.index) + partShare) / Double(playback.chunks.count)
  }

  private var progressLine: some View {
    GeometryReader { geometry in
      ZStack(alignment: .leading) {
        Rectangle().fill(palette.wash)
        Rectangle().fill(palette.line).frame(width: geometry.size.width * progress)
      }
    }
    .frame(height: 2).padding(.top, 10)
    .accessibilityElement().accessibilityLabel("Progress \(Int(progress * 100)) percent")
  }

  @ViewBuilder private var footerControls: some View {
    VStack(spacing: 10) {
      if let error = playback.error {
        InlineBar(text: error, kind: .error, actionTitle: "Retry") { model.togglePlayback(playback) }
          .frame(maxWidth: 620)
      } else if !model.online && !model.working {
        InlineBar(text: "Reader is stopped.", actionTitle: "Start") { Task { await model.startReader() } }
          .frame(maxWidth: 620)
      }
      PillPlayer(palette: palette)
    }
    .padding(.top, 6)
  }
}

/// Theme and text size for the reading views.
struct AppearancePopover: View {
  @EnvironmentObject private var model: AppModel
  var body: some View {
    VStack(alignment: .leading, spacing: 14) {
      HStack {
        Text("App").font(.system(size: 12, weight: .semibold))
        Spacer()
        Picker("Appearance", selection: $model.preferences.appearance) {
          ForEach(Appearance.allCases) { appearance in Text(appearance.label).tag(appearance) }
        }
        .pickerStyle(.segmented).labelsHidden().controlSize(.small).frame(width: 160)
        .onChange(of: model.preferences.appearance) { _, _ in model.save() }
      }
      Text("Reading").font(.system(size: 12, weight: .semibold))
      HStack(spacing: 10) {
        ForEach(ReadingTheme.allCases) { theme in
          Button {
            model.preferences.readingTheme = theme
            model.save()
          } label: {
            VStack(spacing: 6) {
              ThemeSwatch(theme: theme)
                .frame(width: 34, height: 34)
                .overlay(Circle().stroke(model.preferences.readingTheme == theme ? Color.accent : Color.border, lineWidth: model.preferences.readingTheme == theme ? 2 : 1))
              Text(theme.label).font(.system(size: 10.5)).foregroundStyle(.secondary)
            }
          }
          .buttonStyle(.plain).accessibilityLabel(theme.label)
        }
      }
      HStack(spacing: 10) {
        Text("A").font(.system(size: 12, design: .serif))
        Slider(value: $model.preferences.readingSize, in: 15...26, step: 1) { editing in
          if !editing { model.save() }
        }
        .accessibilityLabel("Text size")
        Text("A").font(.system(size: 20, design: .serif))
      }
    }
    .padding(16).frame(width: 280)
  }
}

struct ThemeSwatch: View {
  let theme: ReadingTheme
  var body: some View {
    switch theme {
    case .paper: Circle().fill(ReadingPalette.paper.background)
    case .white: Circle().fill(ReadingPalette.white.background)
    case .dark: Circle().fill(ReadingPalette.dark.background)
    case .system:
      Circle().fill(
        LinearGradient(
          stops: [
            .init(color: ReadingPalette.paper.background, location: 0.5),
            .init(color: ReadingPalette.dark.background, location: 0.5),
          ], startPoint: .leading, endPoint: .trailing))
    }
  }
}

extension Array {
  subscript(safe index: Int) -> Element? {
    indices.contains(index) ? self[index] : nil
  }
}
