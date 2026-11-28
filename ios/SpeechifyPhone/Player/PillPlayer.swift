import SwiftUI

/// The 52 pt pill: voice avatar, skip back, play or pause, skip forward, speed. Tap elsewhere to open the player.
struct PillPlayer: View {
  @EnvironmentObject private var model: AppModel
  @EnvironmentObject private var playback: Playback
  let palette: ReadingPalette

  var body: some View {
    ZStack(alignment: .top) {
      HStack(spacing: 0) {
        Button { model.showVoices = true } label: {
          Text(String(Voice.named(playback.voice).prefix(1))).font(.system(size: 14, weight: .bold))
            .foregroundStyle(.white).frame(width: 32, height: 32).background(UI.brand, in: Circle())
        }.buttonStyle(.plain).padding(.leading, 10)
        Spacer(minLength: 0)
        Button { playback.skip(seconds: -Double(model.preferences.skipSeconds)) } label: {
          Image(systemName: "gobackward.\(model.preferences.skipSeconds)").font(.system(size: 19, weight: .medium))
        }.buttonStyle(.plain).frame(width: 44, height: 52)
        Button { playback.toggle() } label: {
          Group {
            if playback.phase == .preparing { ProgressView().tint(palette.pillText) } else {
              Image(systemName: playback.playing ? "pause.fill" : "play.fill").font(.system(size: 21, weight: .bold))
            }
          }.frame(width: 48, height: 52)
        }.buttonStyle(.plain)
        Button { playback.skip(seconds: Double(model.preferences.skipSeconds)) } label: {
          Image(systemName: "goforward.\(model.preferences.skipSeconds)").font(.system(size: 19, weight: .medium))
        }.buttonStyle(.plain).frame(width: 44, height: 52)
        Spacer(minLength: 0)
        Button { model.showVoices = true } label: {
          Text(AppModel.rateLabel(model.preferences.rate)).font(.system(size: 13, weight: .semibold)).monospacedDigit()
            .padding(.horizontal, 10).frame(height: 30).overlay(Capsule().strokeBorder(palette.pillText.opacity(0.35)))
        }.buttonStyle(.plain).padding(.trailing, 11)
      }
      .foregroundStyle(palette.pillText)
      .frame(height: 52)
      .background(palette.pill, in: Capsule())
      .contentShape(Capsule())
      .onTapGesture { model.showPlayer = true }
      .shadow(color: .black.opacity(0.18), radius: 14, y: 6)
      GeometryReader { geometry in
        Capsule().fill(palette.pillText.opacity(0.8))
          .frame(width: max(0, geometry.size.width - 36) * fraction, height: 2)
          .offset(x: 18, y: 0)
      }.frame(height: 2).allowsHitTesting(false)
    }
  }

  private var fraction: Double {
    guard !playback.chunks.isEmpty else { return 0 }
    let within = playback.duration > 0 ? playback.elapsed / playback.duration : 0
    return (Double(playback.index) + within) / Double(playback.chunks.count)
  }
}
