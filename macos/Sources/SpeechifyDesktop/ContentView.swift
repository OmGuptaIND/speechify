import DesktopCore
import SwiftUI

struct ContentView: View {
  @EnvironmentObject private var model: AppModel
  @EnvironmentObject private var playback: Playback
  var body: some View {
    Group {
      if model.showSetup {
        SetupView()
      } else if model.destination.isFocus {
        focus
      } else {
        HStack(spacing: 0) {
          Sidebar().layoutPriority(1)
          detail.frame(minWidth: 0, maxWidth: .infinity, maxHeight: .infinity).clipped()
        }
        .background(Color.surface)
      }
    }
    .sheet(isPresented: $model.showLog) { LogSheet() }
    .alert(
      model.errorTitle,
      isPresented: Binding(get: { model.error != nil }, set: { if !$0 { model.error = nil } })
    ) {
      Button("OK") { model.error = nil }
    } message: {
      Text(model.error ?? "")
    }
    .onChange(of: model.online) { _, online in if !online && playback.hasSession { playback.stop() }
    }
    .onChange(of: model.notice) { _, notice in
      guard notice != nil else { return }
      Task {
        try? await Task.sleep(for: .seconds(4))
        if model.notice == notice { withAnimation(.easeOut(duration: 0.2)) { model.notice = nil } }
      }
    }
    .onChange(of: playback.index) { _, index in
      if let id = playback.sessionID {
        model.library.updateProgress(id: id, part: index, parts: playback.chunks.count)
      }
    }
    .onChange(of: playback.sessionID) { _, id in
      // Sessions started from WPS or the clipboard are recorded here.
      if id != nil, playback.sessionKind == .document { model.recordSession(playback) }
    }
  }

  @ViewBuilder private var focus: some View {
    switch model.destination {
    case .listen: ListenView()
    case .kindle: KindleView()
    default: EmptyView()
    }
  }

  private var detail: some View {
    Group {
      switch model.destination {
      case .home: HomeView()
      case .documents: DocumentsView()
      case .voices: VoicesView()
      case .browser: WebPagesView()
      default: EmptyView()
      }
    }
    .background(Color.surface)
    .overlay(alignment: .bottom) {
      if let notice = model.notice {
        Text(notice).font(.system(size: 12, weight: .medium))
          .padding(.horizontal, 14).padding(.vertical, 8)
          .background(.regularMaterial, in: Capsule())
          .overlay(Capsule().stroke(Color.border))
          .padding(.bottom, 20)
          .transition(.opacity)
          .accessibilityAddTraits(.isStaticText)
      }
    }
  }
}

/// Short sidebar in the style of Music: destinations, the voice, the reader status.
struct Sidebar: View {
  @EnvironmentObject private var model: AppModel
  @EnvironmentObject private var playback: Playback
  var body: some View {
    VStack(alignment: .leading, spacing: 1) {
      Spacer().frame(height: 42)
      ForEach(Destination.sidebar) { destination in
        SidebarRow(
          title: destination.rawValue, systemImage: destination.icon,
          selected: model.destination == destination
        ) { model.destination = destination }
      }
      Text("Voice").font(.system(size: 11, weight: .semibold)).foregroundStyle(Color.inkTertiary)
        .padding(.horizontal, 10).padding(.top, 22).padding(.bottom, 6)
      Button {
        model.destination = .voices
      } label: {
        HStack(spacing: 10) {
          VoiceAvatar(voice: model.preferences.voice, size: 22)
          Text(model.voiceName).font(.system(size: 13, weight: model.destination == .voices ? .semibold : .medium))
          Spacer()
          Text(String(format: "%.1f×", model.preferences.rate)).font(.system(size: 11.5))
            .monospacedDigit().foregroundStyle(Color.inkTertiary)
        }
        .foregroundStyle(Color.ink)
        .padding(.horizontal, 10).frame(height: 34)
        .background(model.destination == .voices ? Color.fillStrong : Color.clear, in: RoundedRectangle(cornerRadius: 8))
        .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      Spacer()
      footer
    }
    .padding(.horizontal, 12).padding(.bottom, 14)
    .frame(width: 220)
    .background(Color.sidebar)
  }

  @ViewBuilder private var footer: some View {
    if let operation = model.operation {
      VStack(alignment: .leading, spacing: 8) {
        HStack(spacing: 8) {
          ProgressView().controlSize(.small)
          Text(operation).font(.system(size: 12, weight: .medium)).lineLimit(1)
        }
        if !model.lastLogLine.isEmpty {
          Text(model.lastLogLine).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(2)
        }
        Button("Details") { model.showLog = true }.controlSize(.small)
      }
      .padding(10)
      .background(Color.paper, in: RoundedRectangle(cornerRadius: 10))
    } else {
      Menu {
        if model.online && !model.ownsService {
          Button("Manage here") {
            playback.stop()
            Task { await model.manageExistingReader() }
          }
        } else if model.online {
          Button("Stop reader") {
            playback.stop()
            Task { await model.stopReader() }
          }
        } else {
          Button("Start reader") { Task { await model.startReader() } }.disabled(!model.modelsReady)
        }
        Divider()
        Button("Open log") {
          model.reveal(model.workspace.data.appendingPathComponent("desktop-service.log"))
        }
        Button("Show app data") { model.reveal(model.workspace.data) }
        Divider()
        SettingsLink { Text("Settings…") }
      } label: {
        HStack(spacing: 8) {
          Circle().fill(model.online ? Color.green : Color.inkTertiary.opacity(0.6))
            .frame(width: 7, height: 7)
          Text(statusLine).font(.system(size: 12)).foregroundStyle(Color.inkSecondary).lineLimit(1)
          Spacer(minLength: 0)
        }
        .padding(.horizontal, 10).frame(height: 30).contentShape(Rectangle())
      }
      .menuStyle(.borderlessButton).menuIndicator(.hidden)
      .disabled(model.working)
      .accessibilityLabel("Reader: \(statusLine)")
    }
  }

  private var statusLine: String {
    var line = model.online ? "Reader ready" : model.readerStatus
    if model.online && !model.ownsService { line = "Reader running elsewhere" }
    if model.chromeConnected { line += " · Chrome on" }
    return line
  }
}

struct SidebarRow: View {
  let title: String
  let systemImage: String
  let selected: Bool
  let action: () -> Void
  var body: some View {
    Button(action: action) {
      HStack(spacing: 10) {
        Image(systemName: systemImage).font(.system(size: 14, weight: .medium))
          .foregroundStyle(selected ? Color.accent : Color.inkSecondary).frame(width: 18)
        Text(title).font(.system(size: 13, weight: selected ? .semibold : .medium))
          .foregroundStyle(Color.ink)
        Spacer(minLength: 0)
      }
      .padding(.horizontal, 10).frame(height: 32)
      .background(selected ? Color.fillStrong : Color.clear, in: RoundedRectangle(cornerRadius: 8))
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .accessibilityAddTraits(selected ? [.isSelected] : [])
  }
}

/// The quiet 48pt bar above every focus view.
struct FocusBar<Trailing: View>: View {
  let palette: ReadingPalette
  let backTitle: String
  let back: () -> Void
  let title: Text
  @ViewBuilder var trailing: Trailing
  var body: some View {
    HStack(spacing: 14) {
      Spacer().frame(width: 62)
      Button(action: back) {
        HStack(spacing: 5) {
          Image(systemName: "chevron.left").font(.system(size: 12, weight: .bold))
          Text(backTitle).font(.system(size: 12.5, weight: .medium))
        }
        .foregroundStyle(palette.line).padding(.horizontal, 8).frame(height: 30)
        .contentShape(Rectangle())
      }
      .buttonStyle(.plain).keyboardShortcut("[", modifiers: .command)
      Spacer()
      title.font(.system(size: 12.5)).foregroundStyle(palette.line).lineLimit(1)
      Spacer()
      trailing
    }
    .padding(.horizontal, 16).frame(height: 48)
  }
}

struct LogSheet: View {
  @EnvironmentObject private var model: AppModel
  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      Text(model.operation ?? "Setup log").font(.system(size: 15, weight: .semibold))
      ScrollView {
        Text(model.log.isEmpty ? "Nothing logged yet." : model.log)
          .font(.system(size: 11, design: .monospaced)).textSelection(.enabled)
          .frame(maxWidth: .infinity, alignment: .leading).padding(10)
      }
      .background(Color.paper, in: RoundedRectangle(cornerRadius: 8))
      .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.border))
      HStack {
        Spacer()
        Button("Done") { model.showLog = false }.keyboardShortcut(.defaultAction)
      }
    }
    .padding(20).frame(width: 560, height: 420)
  }
}
