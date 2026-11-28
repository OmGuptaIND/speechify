import SwiftUI

/// Voice and speed in one sheet: two rows, one slider.
struct VoicesSheet: View {
  @EnvironmentObject private var model: AppModel
  @EnvironmentObject private var voice: VoiceModel
  @StateObject private var preview = PreviewPlayer()

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      Text("Voice").font(.system(size: 22, weight: .bold)).foregroundStyle(UI.ink).padding(.top, 22)
      VStack(spacing: 0) {
        ForEach(Voice.all) { item in
          HStack(spacing: 14) {
            Text(String(item.name.prefix(1))).font(.system(size: 16, weight: .bold)).foregroundStyle(.white)
              .frame(width: 40, height: 40).background(UI.brand, in: Circle())
            VStack(alignment: .leading, spacing: 2) {
              Text(item.name).font(.system(size: 16, weight: .semibold)).foregroundStyle(UI.ink)
              Text(item.note + (preview.voice == item.id ? " · playing" : " · tap to hear a line")).font(.system(size: 12.5)).foregroundStyle(UI.muted)
            }
            Spacer()
            Button {
              preview.toggle(item) { try await voice.engine() }
            } label: {
              Group {
                if preview.loading && preview.voice == item.id { ProgressView() } else {
                  Image(systemName: preview.voice == item.id ? "stop.fill" : "play.fill").font(.system(size: 13, weight: .bold))
                }
              }.foregroundStyle(UI.ink).frame(width: 36, height: 36).background(UI.fill, in: Circle())
            }.buttonStyle(.plain).disabled(!voice.state.isReady)
            if model.preferences.voice == item.id {
              Image(systemName: "checkmark").font(.system(size: 15, weight: .bold)).foregroundStyle(UI.ink).frame(width: 24)
            } else { Color.clear.frame(width: 24) }
          }
          .padding(.vertical, 12)
          .contentShape(Rectangle())
          .onTapGesture { model.preferences.voice = item.id }
          if item.id != Voice.all.last?.id { Divider() }
        }
      }
      .padding(.top, 8)
      Text("Speed").font(.system(size: 22, weight: .bold)).foregroundStyle(UI.ink).padding(.top, 26)
      VStack(spacing: 16) {
        HStack {
          stepButton("minus") { model.preferences.rate = max(0.7, model.preferences.rate - 0.1) }
          Spacer()
          Text(AppModel.rateLabel(model.preferences.rate)).font(.system(size: 30, weight: .bold)).monospacedDigit().foregroundStyle(UI.ink)
          Spacer()
          stepButton("plus") { model.preferences.rate = min(2.5, model.preferences.rate + 0.1) }
        }
        Slider(value: $model.preferences.rate, in: 0.7...2.5, step: 0.1).tint(UI.ink)
      }
      .padding(18).background(UI.fill, in: RoundedRectangle(cornerRadius: 18)).padding(.top, 10)
      Text(footnote).font(.system(size: 12.5)).foregroundStyle(UI.muted).padding(.top, 16)
      if let error = preview.error { Text(error).font(.system(size: 12.5)).foregroundStyle(.red).padding(.top, 6) }
      Spacer()
    }
    .padding(.horizontal, 22)
    .background(UI.page)
    .onDisappear { preview.stop() }
  }

  private func stepButton(_ symbol: String, action: @escaping () -> Void) -> some View {
    Button(action: action) {
      Image(systemName: symbol).font(.system(size: 17, weight: .semibold)).foregroundStyle(UI.ink)
        .frame(width: 44, height: 44).background(UI.page, in: Circle())
    }.buttonStyle(.plain)
  }

  private var footnote: String {
    switch voice.state {
    case .ready:
      let size = ByteCountFormatter.string(fromByteCount: voice.bytesOnDisk, countStyle: .file)
      return "Both voices share one \(size) model on this iPhone. Manage it in Settings."
    case .downloading(let fraction): return "Downloading the voice · \(Int(fraction * 100))%. Previews work once it is ready."
    case .loading: return "Loading the voice."
    case .missing: return "The voice is not on this iPhone yet. Download it from Books."
    case .failed(let message): return message
    }
  }
}
