import SwiftUI

@main
struct SpeechifyPhoneApp: App {
  @StateObject private var model = AppModel()
  var body: some Scene {
    WindowGroup {
      RootView()
        .environmentObject(model)
        .environmentObject(model.playback)
        .environmentObject(model.voiceModel)
        .environmentObject(model.kindle)
    }
  }
}

struct RootView: View {
  @EnvironmentObject private var model: AppModel
  var body: some View {
    ZStack {
      switch model.route {
      case .books: BooksView().transition(.opacity)
      case .kindleWeb: KindleWebScreen().transition(.move(edge: .bottom))
      case .reading: ReadView().transition(.move(edge: .trailing))
      }
    }
    .animation(.easeInOut(duration: 0.22), value: model.route)
    .fullScreenCover(isPresented: $model.showPlayer) { PlayerView() }
    // A view presents one modal at a time: while the player covers the screen, it hosts the voice sheet itself.
    .sheet(isPresented: Binding(get: { model.showVoices && !model.showPlayer }, set: { model.showVoices = $0 })) {
      VoicesSheet().presentationDetents([.medium, .large])
    }
    .sheet(isPresented: $model.showSettings) { SettingsView() }
    .preferredColorScheme(.light)
  }
}
