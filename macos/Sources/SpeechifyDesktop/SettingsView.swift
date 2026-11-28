import DesktopCore
import ServiceManagement
import SwiftUI

struct SettingsView: View {
  var body: some View {
    TabView {
      GeneralSettings().tabItem { Label("General", systemImage: "gear") }
      StorageSettings().tabItem { Label("Storage", systemImage: "internaldrive") }
      AdvancedSettings().tabItem { Label("Advanced", systemImage: "wrench.and.screwdriver") }
    }
    .frame(width: 520)
  }
}

struct GeneralSettings: View {
  @EnvironmentObject private var model: AppModel
  @EnvironmentObject private var playback: Playback
  @State private var loginStatus = SMAppService.mainApp.status
  @State private var loginError: String?

  var body: some View {
    Form {
      Section {
        Toggle("Start the reader when Speechify opens", isOn: $model.preferences.autoStart)
          .onChange(of: model.preferences.autoStart) { _, _ in model.save() }
        Toggle(
          "Open at login",
          isOn: Binding(
            get: { loginStatus == .enabled || loginStatus == .requiresApproval },
            set: { setOpenAtLogin($0) }))
        if loginStatus == .requiresApproval {
          Button("Allow in System Settings…") { SMAppService.openSystemSettingsLoginItems() }
          Footnote("Allow Speechify in Login Items to finish enabling Open at login.")
        }
      } footer: {
        Footnote(
          "Closing the window keeps speech running. Use the menu bar to reopen Speechify or quit. Enable both options above to have the reader ready after you log in."
        )
      }
      Section {
        Picker("Voice", selection: $model.preferences.voice) {
          ForEach(Voice.all) { voice in Text(voice.name).tag(voice.id) }
        }
        .onChange(of: model.preferences.voice) { _, voice in
          playback.voice = voice
          model.save()
        }
        LabeledContent("Speed") {
          HStack {
            Slider(value: $model.preferences.rate, in: 0.75...2.5, step: 0.05)
            Text(String(format: "%.2f×", model.preferences.rate)).monospacedDigit()
              .foregroundStyle(.secondary).frame(width: 48, alignment: .trailing)
          }
        }
        .onChange(of: model.preferences.rate) { _, rate in
          playback.rate = rate
          model.save()
        }
        Picker("Reading theme", selection: $model.preferences.readingTheme) {
          ForEach(ReadingTheme.allCases) { theme in Text(theme.label).tag(theme) }
        }
        .onChange(of: model.preferences.readingTheme) { _, _ in model.save() }
      }
      Section {
        Toggle("Turn Kindle pages automatically", isOn: $model.preferences.kindleAutoTurn)
          .onChange(of: model.preferences.kindleAutoTurn) { _, _ in model.save() }
        LabeledContent("Read selection anywhere", value: SelectionShortcut.label)
      } footer: {
        Footnote("Kindle turns the page when the last part of the current page has been read.")
      }
    }
    .formStyle(.grouped)
    .onAppear { loginStatus = SMAppService.mainApp.status }
    .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) {
      _ in loginStatus = SMAppService.mainApp.status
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

  private func setOpenAtLogin(_ enabled: Bool) {
    do {
      if enabled {
        try SMAppService.mainApp.register()
      } else {
        try SMAppService.mainApp.unregister()
      }
    } catch {
      loginError = error.localizedDescription
    }
    // macOS is the source of truth, including changes made in System Settings.
    loginStatus = SMAppService.mainApp.status
  }
}

struct StorageSettings: View {
  @EnvironmentObject private var model: AppModel
  var body: some View {
    Form {
      Section {
        LabeledContent("Data folder") {
          HStack {
            Text(abbreviated(model.workspace.data)).font(.system(size: 12, design: .monospaced))
              .lineLimit(1).truncationMode(.middle).textSelection(.enabled)
            Button("Show in Finder") { model.reveal(model.workspace.data) }.controlSize(.small)
          }
        }
        LabeledContent("Voice files", value: bytes(model.modelBytes))
      } footer: {
        Footnote("Removing the app keeps this folder for a later reinstall.")
      }
      Section {
        Button("Import previous setup…") { model.importPreviousSetup() }.disabled(model.working)
      } footer: {
        Footnote(
          "Copies verified voices and preferences from an older Speechify project folder. Original files are kept."
        )
      }
    }
    .formStyle(.grouped)
  }
}

struct AdvancedSettings: View {
  @EnvironmentObject private var model: AppModel
  var body: some View {
    Form {
      Section {
        LabeledContent(
          "Reader runtime", value: model.runtimeReady ? "Included in the app" : "Missing")
        LabeledContent("Browser extension", value: model.extensionReady ? "Prepared" : "Not prepared")
        LabeledContent("Port", value: String(model.port))
      }
      Section {
        HStack {
          Button("Repair installation") { Task { await model.prepare() } }.disabled(model.working)
          Button("Open service log") {
            model.reveal(model.workspace.data.appendingPathComponent("desktop-service.log"))
          }
        }
      } footer: {
        Footnote("Repair re-publishes the extension and re-verifies the voice download.")
      }
      Section {
        DisclosureGroup("Resource limits") {
          LabeledContent("Inference workers", value: "1")
          LabeledContent("Inference threads", value: "2, CPU only")
          LabeledContent("Engine unloads", value: "After 3 idle minutes")
          LabeledContent("Speech request", value: "Up to 240 characters")
          LabeledContent("Desktop audio", value: "One part playing, one prepared ahead")
          LabeledContent("Browser audio", value: "Six cached parts, one ahead")
        }
      }
    }
    .formStyle(.grouped)
  }
}
