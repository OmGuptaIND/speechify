import SwiftUI

struct SettingsView: View {
  @EnvironmentObject private var model: AppModel
  @EnvironmentObject private var voice: VoiceModel
  @Environment(\.dismiss) private var dismiss
  @State private var confirmRemove = false

  var body: some View {
    NavigationStack {
      List {
        Section("Listening") {
          Picker("Sleep timer", selection: $model.preferences.sleepTimer) {
            ForEach(SleepTimer.allCases) { Text($0.label).tag($0) }
          }
          Picker("Skip", selection: $model.preferences.skipSeconds) {
            Text("10 s").tag(10)
            Text("15 s").tag(15)
            Text("30 s").tag(30)
          }
          HStack {
            Text("Default speed")
            Spacer()
            Text(AppModel.rateLabel(model.preferences.rate)).foregroundStyle(UI.muted)
          }
          Toggle("Pause when headphones come off", isOn: $model.preferences.pauseWhenHeadphonesRemoved)
        }
        Section("Reading") {
          HStack(spacing: 14) {
            Text("Theme")
            Spacer()
            ForEach(ReadingTheme.allCases) { theme in
              Button { model.preferences.theme = theme } label: {
                Circle().fill(swatch(theme)).frame(width: 28, height: 28)
                  .overlay(Circle().strokeBorder(model.preferences.theme == theme ? UI.ink : UI.line, lineWidth: model.preferences.theme == theme ? 2 : 1))
              }.buttonStyle(.plain)
            }
          }
          HStack {
            Text("Text size")
            Slider(value: $model.preferences.textSize, in: 0.85...1.3, step: 0.05)
          }
          Toggle("Pages turn with the voice", isOn: $model.preferences.autoTurn)
        }
        Section {
          HStack {
            Text("Amazon account")
            Spacer()
            Text(model.preferences.signedIn ? "Signed in" : "Not signed in").foregroundStyle(UI.muted)
          }
          Button("Open Kindle library") { dismiss(); model.signIn() }
          Button("Refresh library") { model.kindle.openLibrary() }
        } header: { Text("Kindle") } footer: {
          Text("Kindle for Web runs inside the app. Your password goes to Amazon only; this app never sees it.")
        }
        Section {
          HStack {
            Text("Voice model and voices")
            Spacer()
            Text(voiceSize).foregroundStyle(UI.muted)
          }
          HStack {
            Text("Speechify")
            Spacer()
            Text(ByteCountFormatter.string(fromByteCount: Storage.size(of: Bundle.main.bundleURL), countStyle: .file)).foregroundStyle(UI.muted)
          }
          if voice.state.isReady {
            Button("Remove the voice", role: .destructive) { confirmRemove = true }
          } else if case .missing = voice.state {
            Button("Download the voice") { voice.download() }
          }
        } header: { Text("Storage") } footer: {
          Text("Pocket TTS by Kyutai (CC BY 4.0), running through the FluidAudio Core ML port (Apache 2.0). Everything stays on this iPhone.")
        }
      }
      .listStyle(.insetGrouped)
      .scrollContentBackground(.hidden)
      .background(UI.page)
      .navigationTitle("Settings")
      .navigationBarTitleDisplayMode(.large)
      .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
      .confirmationDialog("Remove the voice model?", isPresented: $confirmRemove, titleVisibility: .visible) {
        Button("Remove \(voiceSize)", role: .destructive) { voice.remove() }
      } message: { Text("Reading needs the voice. You can download it again from Books.") }
    }
    .tint(UI.ink)
  }

  private var voiceSize: String {
    voice.bytesOnDisk > 0 ? ByteCountFormatter.string(fromByteCount: voice.bytesOnDisk, countStyle: .file) : "Not downloaded"
  }

  private func swatch(_ theme: ReadingTheme) -> Color {
    switch theme {
    case .paper: ReadingPalette.paper.background
    case .white: .white
    case .dark: ReadingPalette.dark.background
    case .system: UI.fill
    }
  }
}
