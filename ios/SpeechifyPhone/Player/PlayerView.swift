import AVKit
import SwiftUI

/// The full player: the passage on paper. Previous sentence faded, the current one washed,
/// the spoken word inverted when the voice gives word timings, the next sentence waiting.
struct PlayerView: View {
  @EnvironmentObject private var model: AppModel
  @EnvironmentObject private var playback: Playback
  @EnvironmentObject private var kindle: KindleReader
  @Environment(\.dismiss) private var dismiss
  @Environment(\.colorScheme) private var scheme
  @State private var scrub: Double?
  private var palette: ReadingPalette { ReadingPalette.resolve(model.preferences.theme, scheme) }

  var body: some View {
    VStack(spacing: 0) {
      header
      bookLine.padding(.top, 18)
      Spacer(minLength: 12)
      passage
      Spacer(minLength: 12)
      scrubber
      controls.padding(.top, 22)
      chips.padding(.top, 20)
    }
    .padding(.horizontal, 24).padding(.top, 12).padding(.bottom, 28)
    .background(palette.background.ignoresSafeArea())
    .sheet(isPresented: $model.showVoices) { VoicesSheet().presentationDetents([.medium, .large]) }
  }

  private var header: some View {
    HStack {
      Button { dismiss() } label: {
        Image(systemName: "chevron.down").font(.system(size: 17, weight: .semibold)).foregroundStyle(palette.ink).frame(width: 36, height: 36)
      }.buttonStyle(.plain)
      Spacer()
      Text(headerTitle).font(.system(size: 14.5, weight: .semibold)).foregroundStyle(palette.ink).lineLimit(1)
      Spacer()
      Color.clear.frame(width: 36, height: 36)
    }
  }

  private var headerTitle: String {
    let title = model.place?.title ?? kindle.title
    return kindle.location.isEmpty ? title : title + " · " + kindle.location.replacingOccurrences(of: "●", with: "·")
  }

  private var bookLine: some View {
    Button { dismiss() } label: {
      HStack(spacing: 12) {
        Cover(url: model.place?.cover, title: model.place?.title ?? kindle.title, radius: 4).frame(width: 40, height: 58)
        VStack(alignment: .leading, spacing: 3) {
          Text(model.place?.title ?? kindle.title).font(.system(size: 15, weight: .semibold)).foregroundStyle(palette.ink).lineLimit(1)
          Text(subtitle).font(.system(size: 12.5)).foregroundStyle(palette.line).lineLimit(1)
          Text("Read along ›").font(.system(size: 12.5, weight: .semibold)).foregroundStyle(palette.ink).padding(.top, 2)
        }
        Spacer()
      }
    }.buttonStyle(.plain)
  }

  private var subtitle: String {
    var parts: [String] = []
    if let author = model.place?.author, !author.isEmpty { parts.append(author) }
    if !playback.chunks.isEmpty { parts.append("Part \(playback.index + 1) of \(playback.chunks.count) on this page") }
    return parts.joined(separator: " · ")
  }

  private var passage: some View {
    VStack(alignment: .leading, spacing: 14) {
      if let previous = playback.previousText {
        Text(previous).font(.reading(17)).foregroundStyle(palette.faded).lineSpacing(5).lineLimit(3)
      }
      current
        .padding(.horizontal, 10).padding(.vertical, 8)
        .background(palette.wash, in: RoundedRectangle(cornerRadius: 10))
        .padding(.horizontal, -10)
      if let next = playback.nextText {
        Text(next).font(.reading(17)).foregroundStyle(palette.line).lineSpacing(5).lineLimit(3)
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .animation(.easeInOut(duration: 0.2), value: playback.index)
  }

  private var current: Text {
    let text = playback.currentText
    var attributed = AttributedString(text)
    attributed.font = .reading(24 * model.preferences.textSize)
    attributed.foregroundColor = palette.ink
    if let range = playback.wordRange, let swift = Range(range, in: text),
      let lower = AttributedString.Index(swift.lowerBound, within: attributed),
      let upper = AttributedString.Index(swift.upperBound, within: attributed)
    {
      attributed[lower..<upper].backgroundColor = palette.wordBackground
      attributed[lower..<upper].foregroundColor = palette.wordText
    }
    return Text(attributed)
  }

  private var scrubber: some View {
    VStack(spacing: 8) {
      GeometryReader { geometry in
        let fraction = playback.duration > 0 ? (scrub ?? playback.elapsed) / playback.duration : 0
        ZStack(alignment: .leading) {
          Capsule().fill(palette.wash).frame(height: 3)
          Capsule().fill(palette.ink).frame(width: geometry.size.width * fraction, height: 3)
          Circle().fill(palette.ink).frame(width: 14, height: 14).offset(x: geometry.size.width * fraction - 7)
        }
        .frame(height: 24)
        .contentShape(Rectangle())
        .gesture(DragGesture(minimumDistance: 0)
          .onChanged { value in
            playback.scrubbing = true
            scrub = playback.duration * min(1, max(0, value.location.x / geometry.size.width))
          }
          .onEnded { _ in
            if let scrub { playback.seek(scrub) }
            scrub = nil
            playback.scrubbing = false
          })
      }.frame(height: 24)
      HStack {
        Text(Self.clock(scrub ?? playback.elapsed))
        Spacer()
        Text(remainingLine)
        Spacer()
        Text("−" + Self.clock(max(0, playback.duration - (scrub ?? playback.elapsed))))
      }
      .font(.system(size: 12)).monospacedDigit().foregroundStyle(palette.line)
    }
  }

  private var remainingLine: String {
    guard !playback.chunks.isEmpty else { return "" }
    let left = playback.chunks.count - playback.index - 1
    return left == 0 ? "Last part of this page" : "\(left) more on this page"
  }

  private var controls: some View {
    HStack(spacing: 0) {
      Button { model.showVoices = true } label: {
        Text(String(Voice.named(playback.voice).prefix(1))).font(.system(size: 17, weight: .bold)).foregroundStyle(.white)
          .frame(width: 44, height: 44).background(UI.brand, in: Circle())
      }.buttonStyle(.plain)
      Spacer()
      Button { playback.skip(seconds: -Double(model.preferences.skipSeconds)) } label: {
        Image(systemName: "gobackward.\(model.preferences.skipSeconds)").font(.system(size: 26, weight: .regular)).foregroundStyle(palette.ink).frame(width: 52, height: 52)
      }.buttonStyle(.plain)
      Spacer()
      Button { playback.toggle() } label: {
        ZStack {
          Circle().fill(palette.pill).shadow(color: .black.opacity(0.22), radius: 16, y: 8)
          if playback.phase == .preparing { ProgressView().tint(palette.pillText) } else {
            Image(systemName: playback.playing ? "pause.fill" : "play.fill").font(.system(size: 28, weight: .bold)).foregroundStyle(palette.pillText)
          }
        }.frame(width: 72, height: 72)
      }.buttonStyle(.plain)
      Spacer()
      Button { playback.skip(seconds: Double(model.preferences.skipSeconds)) } label: {
        Image(systemName: "goforward.\(model.preferences.skipSeconds)").font(.system(size: 26, weight: .regular)).foregroundStyle(palette.ink).frame(width: 52, height: 52)
      }.buttonStyle(.plain)
      Spacer()
      Button { model.showVoices = true } label: {
        Text(AppModel.rateLabel(model.preferences.rate)).font(.system(size: 13.5, weight: .semibold)).monospacedDigit().foregroundStyle(palette.ink)
          .frame(width: 44, height: 44).overlay(Circle().strokeBorder(palette.ink.opacity(0.4), lineWidth: 1.5))
      }.buttonStyle(.plain)
    }
  }

  private var chips: some View {
    HStack(spacing: 10) {
      Button { model.stopAfterPage.toggle() } label: {
        Chip(text: model.stopAfterPage ? "Stops after this page" : "Stop after this page",
          icon: model.stopAfterPage ? "moon.fill" : "moon",
          fill: model.stopAfterPage ? palette.ink : palette.wash, ink: model.stopAfterPage ? palette.background : palette.ink)
      }.buttonStyle(.plain)
      Button { model.preferences.autoTurn.toggle() } label: {
        Chip(text: model.preferences.autoTurn ? "Pages turn" : "Pages stay", icon: "book", fill: palette.wash, ink: palette.ink)
      }.buttonStyle(.plain)
      Spacer()
      RoutePicker(tint: palette.ink).frame(width: 30, height: 30)
    }
  }

  static func clock(_ seconds: Double) -> String {
    let total = Int(seconds.rounded())
    return String(format: "%d:%02d", total / 60, total % 60)
  }
}

/// The system AirPlay and output picker.
struct RoutePicker: UIViewRepresentable {
  let tint: Color
  func makeUIView(context: Context) -> AVRoutePickerView {
    let view = AVRoutePickerView()
    view.prioritizesVideoDevices = false
    view.tintColor = UIColor(tint)
    view.activeTintColor = UIColor(tint)
    return view
  }
  func updateUIView(_ view: AVRoutePickerView, context: Context) {}
}
