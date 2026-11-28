import DesktopCore
import ServiceManagement
import SwiftUI

/// The ⌘, window shows the same page as the Settings destination in the sidebar.
struct SettingsView: View {
  var body: some View {
    SettingsPage().frame(width: 760, height: 680)
  }
}

/// Settings as a page of the app: grouped rows on soft fills, appearance first.
struct SettingsPage: View {
  @EnvironmentObject private var model: AppModel
  @EnvironmentObject private var playback: Playback
  @State private var loginStatus = SMAppService.mainApp.status
  @State private var loginError: String?

  private let columns = [GridItem(.flexible(), spacing: 28, alignment: .top), GridItem(.flexible(), spacing: 28, alignment: .top)]

  var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 26) {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
          PageTitle("Settings")
          Text("Also ⌘,").font(.system(size: 12.5, weight: .medium)).foregroundStyle(Color.inkSecondary)
        }
        appearance
        LazyVGrid(columns: columns, alignment: .leading, spacing: 26) {
          voice
          kindle
          reader
          shortcuts
          storage
          advanced
        }
      }
      .frame(maxWidth: 980, alignment: .leading)
      .padding(.horizontal, 36).padding(.top, 34).padding(.bottom, 40)
      .frame(maxWidth: .infinity, alignment: .leading)
    }
    .background(Color.surface)
    .onAppear { loginStatus = SMAppService.mainApp.status }
    .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
      loginStatus = SMAppService.mainApp.status
    }
    .alert(
      "Couldn’t change Open at login",
      isPresented: Binding(get: { loginError != nil }, set: { if !$0 { loginError = nil } })
    ) {
      Button("OK") { loginError = nil }
    } message: {
      Text(loginError ?? "")
    }
  }

  // MARK: Groups

  private var appearance: some View {
    SettingsGroup("Appearance") {
      HStack(spacing: 18) {
        ForEach(Appearance.allCases) { appearance in
          AppearancePreview(appearance: appearance, selected: model.preferences.appearance == appearance) {
            model.preferences.appearance = appearance
            model.save()
          }
        }
      }
      .padding(.vertical, 14)
      SettingsRow("Reading surface", detail: "Pasted text and Kindle pages. Match app follows the choice above.") {
        HStack(spacing: 14) {
          ForEach(ReadingTheme.allCases) { theme in
            Button {
              model.preferences.readingTheme = theme
              model.save()
            } label: {
              VStack(spacing: 5) {
                ThemeSwatch(theme: theme).frame(width: 30, height: 30)
                  .overlay(Circle().stroke(model.preferences.readingTheme == theme ? Color.accent : Color.border, lineWidth: model.preferences.readingTheme == theme ? 2 : 1))
                Text(theme.label).font(.system(size: 10.5)).foregroundStyle(Color.inkSecondary)
              }
            }
            .buttonStyle(.plain).accessibilityLabel(theme.label)
            .accessibilityAddTraits(model.preferences.readingTheme == theme ? [.isSelected] : [])
          }
        }
      }
      SettingsRow("Text size") {
        HStack(spacing: 10) {
          Text("A").font(.system(size: 12, design: .serif))
          Slider(value: $model.preferences.readingSize, in: 15...26, step: 1) { editing in if !editing { model.save() } }
            .frame(width: 150).accessibilityLabel("Text size")
          Text("A").font(.system(size: 20, design: .serif))
        }
      }
    }
  }

  private var voice: some View {
    SettingsGroup("Voice") {
      SettingsRow("Default voice") {
        Picker("Voice", selection: $model.preferences.voice) {
          ForEach(Voice.all) { voice in Text(voice.name).tag(voice.id) }
        }
        .labelsHidden().frame(width: 130)
        .onChange(of: model.preferences.voice) { _, voice in
          playback.voice = voice
          model.save()
        }
      }
      SettingsRow("Speed") {
        HStack(spacing: 10) {
          Slider(value: $model.preferences.rate, in: 0.75...2.5, step: 0.05).frame(width: 150).accessibilityLabel("Speed")
          Text(String(format: "%.2f×", model.preferences.rate)).monospacedDigit().frame(width: 40, alignment: .trailing)
        }
        .onChange(of: model.preferences.rate) { _, rate in
          playback.rate = rate
          model.save()
        }
      }
    }
  }

  private var kindle: some View {
    SettingsGroup("Kindle") {
      SettingsRow("Turn pages automatically", detail: "When the last part of a page has been read.") {
        Switch(isOn: $model.preferences.kindleAutoTurn, label: "Turn pages automatically") { model.save() }
      }
      SettingsRow("Open to") {
        Text(model.library.items.first { $0.kind == .kindle }.map { "Last book · \($0.title)" } ?? "Your Kindle library")
          .font(.system(size: 12.5)).foregroundStyle(Color.inkSecondary).lineLimit(1).truncationMode(.middle)
      }
    }
  }

  private var reader: some View {
    SettingsGroup("Reader") {
      SettingsRow("Start the reader when Speechify opens") {
        Switch(isOn: $model.preferences.autoStart, label: "Start the reader when Speechify opens") { model.save() }
      }
      SettingsRow("Open at login", detail: loginStatus == .requiresApproval ? "Allow Speechify in Login Items to finish." : nil) {
        HStack(spacing: 8) {
          if loginStatus == .requiresApproval {
            SmallButton("Open Login Items") { SMAppService.openSystemSettingsLoginItems() }
          }
          Switch(
            isOn: Binding(get: { loginStatus == .enabled || loginStatus == .requiresApproval }, set: { setOpenAtLogin($0) }),
            label: "Open at login")
        }
      }
      SettingsRow(statusTitle, detail: statusDetail, leading: AnyView(
        Circle().fill(model.online ? Color.green : Color.inkTertiary.opacity(0.6)).frame(width: 7, height: 7))
      ) {
        if model.working {
          ProgressView().controlSize(.small)
        } else if model.online && !model.ownsService {
          SmallButton("Manage here") {
            playback.stop()
            Task { await model.manageExistingReader() }
          }
        } else if model.online {
          SmallButton("Stop") {
            playback.stop()
            Task { await model.stopReader() }
          }
        } else {
          SmallButton("Start") { Task { await model.startReader() } }.disabled(!model.modelsReady)
        }
      }
    }
  }

  private var shortcuts: some View {
    SettingsGroup("Shortcuts") {
      SettingsRow("Read the selection in any app") { KeyCaps(["⌃", "⌥", "R"]) }
      SettingsRow("Reading mode in Kindle") { KeyCaps(["⇧", "⌘", "R"]) }
      SettingsRow("Play or pause") { KeyCaps(["Space"]) }
      SettingsRow("Back to Home from a book") { KeyCaps(["⌘", "["]) }
    }
  }

  private var storage: some View {
    SettingsGroup("Storage") {
      SettingsRow("Data folder") {
        HStack(spacing: 8) {
          Text(abbreviated(model.workspace.data)).font(.system(size: 11.5, design: .monospaced))
            .foregroundStyle(Color.inkSecondary).lineLimit(1).truncationMode(.middle).frame(maxWidth: 200)
          SmallButton("Show in Finder") { model.reveal(model.workspace.data) }
        }
      }
      SettingsRow("Voice files", detail: "Kept for a later reinstall when the app is removed.") {
        HStack(spacing: 8) {
          Text(bytes(model.modelBytes)).font(.system(size: 12.5)).foregroundStyle(Color.inkSecondary)
          SmallButton("Import previous setup…") { model.importPreviousSetup() }.disabled(model.working)
        }
      }
    }
  }

  private var advanced: some View {
    SettingsGroup("Advanced") {
      SettingsRow("Installation", detail: installationDetail) {
        HStack(spacing: 8) {
          SmallButton("Repair") { Task { await model.prepare() } }.disabled(model.working)
          SmallButton("Open service log") {
            model.reveal(model.workspace.data.appendingPathComponent("desktop-service.log"))
          }
        }
      }
      SettingsRow("Resource limits", detail: "One worker, two CPU threads, engine unloads after 3 idle minutes. One part playing, one prepared ahead.") {
        EmptyView()
      }
    }
  }

  // MARK: Text

  private var statusTitle: String {
    if model.online && !model.ownsService { return "Reader running elsewhere" }
    return model.online ? "Reader ready" : model.readerStatus
  }

  private var statusDetail: String {
    var parts = ["Port \(model.port)"]
    if model.chromeConnected { parts.append("Chrome on") }
    return parts.joined(separator: " · ")
  }

  private var installationDetail: String {
    let runtime = model.runtimeReady ? "Runtime included" : "Runtime missing"
    let ext = model.extensionReady ? "extension prepared" : "extension not prepared"
    return "\(runtime) · \(ext)"
  }

  private func setOpenAtLogin(_ enabled: Bool) {
    do {
      if enabled { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
    } catch {
      loginError = error.localizedDescription
    }
    // macOS is the source of truth, including changes made in System Settings.
    loginStatus = SMAppService.mainApp.status
  }
}

// MARK: - Pieces

/// A heading and a soft rounded block of rows with hairlines between them.
struct SettingsGroup<Content: View>: View {
  let title: String
  @ViewBuilder let content: Content
  init(_ title: String, @ViewBuilder content: () -> Content) {
    self.title = title
    self.content = content()
  }
  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      Text(title.uppercased()).font(.system(size: 11, weight: .semibold)).tracking(0.3)
        .foregroundStyle(Color.inkTertiary).padding(.leading, 2)
      _VariadicView.Tree(SettingsRows()) { content }
        .padding(.horizontal, 14).padding(.vertical, 4)
        .background(Color.soft, in: RoundedRectangle(cornerRadius: 10))
    }
  }
}

/// Lays the group's children out with a hairline between each pair.
private struct SettingsRows: _VariadicView_UnaryViewRoot {
  @ViewBuilder func body(children: _VariadicView.Children) -> some View {
    let last = children.last?.id
    VStack(spacing: 0) {
      ForEach(children) { child in
        child
        if child.id != last { Rectangle().fill(Color.border).frame(height: 1) }
      }
    }
  }
}

struct SettingsRow<Control: View>: View {
  let title: String
  var detail: String?
  var leading: AnyView?
  @ViewBuilder let control: Control
  init(_ title: String, detail: String? = nil, leading: AnyView? = nil, @ViewBuilder control: () -> Control) {
    self.title = title
    self.detail = detail
    self.leading = leading
    self.control = control()
  }
  var body: some View {
    HStack(alignment: .center, spacing: 16) {
      if let leading { leading }
      VStack(alignment: .leading, spacing: 2) {
        Text(title).font(.system(size: 13)).foregroundStyle(Color.ink)
        if let detail {
          Text(detail).font(.system(size: 11.5)).foregroundStyle(Color.inkTertiary)
            .fixedSize(horizontal: false, vertical: true)
        }
      }
      Spacer(minLength: 12)
      control
    }
    .frame(minHeight: 44).padding(.vertical, 6)
  }
}

/// A small window drawn in one appearance, as a button.
struct AppearancePreview: View {
  let appearance: Appearance
  let selected: Bool
  let action: () -> Void
  var body: some View {
    Button(action: action) {
      VStack(spacing: 8) {
        ZStack {
          preview(dark: false)
          if appearance != .light {
            preview(dark: true).clipShape(SlantMask(from: appearance == .dark ? 0 : 0.5))
          }
        }
        .frame(width: 150, height: 96)
        .clipShape(RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(selected ? Color.accent : Color.border, lineWidth: selected ? 2 : 1))
        Text(appearance.label).font(.system(size: 12, weight: selected ? .semibold : .medium)).foregroundStyle(Color.ink)
      }
    }
    .buttonStyle(.plain)
    .accessibilityLabel(appearance.label)
    .accessibilityAddTraits(selected ? [.isSelected] : [])
  }

  private func preview(dark: Bool) -> some View {
    let surface = Color.rgb(dark ? 0x121214 : 0xFFFFFF)
    let side = Color.rgb(dark ? 0x18181B : 0xF7F6F3)
    let ink = Color.rgb(dark ? 0xF2F2F4 : 0x1F1D1A)
    let fill = Color.rgb(dark ? 0x2A2A2F : 0xECE8DF)
    return HStack(spacing: 0) {
      VStack(alignment: .leading, spacing: 5) {
        bar(fill, width: 26); bar(fill.opacity(0.7), width: 20); bar(fill.opacity(0.7), width: 23)
        Spacer()
      }
      .padding(.horizontal, 7).padding(.top, 12).frame(width: 42).background(side)
      VStack(alignment: .leading, spacing: 7) {
        bar(ink, width: 46, height: 9)
        HStack(spacing: 4) { bar(ink, width: 20, height: 7); bar(fill, width: 24, height: 7); bar(fill, width: 24, height: 7) }
        HStack(spacing: 6) {
          RoundedRectangle(cornerRadius: 5).fill(fill).frame(height: 26)
          RoundedRectangle(cornerRadius: 5).fill(fill).frame(height: 26)
        }
        .padding(.top, 4)
        Spacer()
      }
      .padding(.horizontal, 12).padding(.top, 14).frame(maxWidth: .infinity, alignment: .leading).background(surface)
    }
  }

  private func bar(_ colour: Color, width: CGFloat, height: CGFloat = 5) -> some View {
    RoundedRectangle(cornerRadius: height / 2).fill(colour).frame(width: width, height: height)
  }
}

/// The part of a rect to the right of a slanted line starting at `from` (0...1 of the width).
private struct SlantMask: Shape {
  let from: CGFloat
  func path(in rect: CGRect) -> Path {
    var path = Path()
    let x = rect.minX + rect.width * from
    path.move(to: CGPoint(x: x + rect.height * 0.18, y: rect.minY))
    path.addLine(to: CGPoint(x: rect.maxX, y: rect.minY))
    path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
    path.addLine(to: CGPoint(x: x - rect.height * 0.18, y: rect.maxY))
    path.closeSubpath()
    return path
  }
}

struct Switch: View {
  @Binding var isOn: Bool
  let label: String
  var changed: (() -> Void)? = nil
  var body: some View {
    Toggle(label, isOn: $isOn).toggleStyle(.switch).labelsHidden().controlSize(.small)
      .onChange(of: isOn) { _, _ in changed?() }
  }
}

struct SmallButton: View {
  let title: String
  let action: () -> Void
  init(_ title: String, action: @escaping () -> Void) {
    self.title = title
    self.action = action
  }
  var body: some View {
    Button(action: action) {
      Text(title).font(.system(size: 12.5, weight: .medium)).foregroundStyle(Color.ink)
        .padding(.horizontal, 12).frame(height: 28)
        .background(Color.surface, in: RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.border))
    }
    .buttonStyle(.plain)
  }
}

struct KeyCaps: View {
  let keys: [String]
  init(_ keys: [String]) { self.keys = keys }
  var body: some View {
    HStack(spacing: 4) {
      ForEach(keys, id: \.self) { key in
        Text(key).font(.system(size: 11, weight: .semibold)).foregroundStyle(Color.ink)
          .padding(.horizontal, 7).padding(.vertical, 3)
          .background(Color.surface, in: RoundedRectangle(cornerRadius: 5))
          .overlay(RoundedRectangle(cornerRadius: 5).stroke(Color.border))
      }
    }
    .accessibilityElement(children: .ignore).accessibilityLabel(keys.joined(separator: " "))
  }
}
