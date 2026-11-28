import AppKit
import DesktopCore
import SwiftUI

/// Web pages: Chrome setup as a checklist, with a preview of the rail.
struct WebPagesView: View {
  @EnvironmentObject private var model: AppModel
  var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 8) {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
          PageTitle("Web pages")
          Spacer()
          HStack(spacing: 7) {
            Circle().fill(model.chromeConnected ? Color.green : Color.inkTertiary.opacity(0.6)).frame(width: 7, height: 7)
            Text(model.chromeConnected ? "Chrome connected" : "Chrome not connected")
              .font(.system(size: 12.5, weight: .semibold))
          }
          .foregroundStyle(model.chromeConnected ? Color.success : Color.inkSecondary)
          .padding(.horizontal, 12).frame(height: 30)
          .background(model.chromeConnected ? Color.green.opacity(0.12) : Color.soft, in: Capsule())
        }
        Text("Articles, X posts, Substack notes and comments are read inside Chrome, with highlights on the original page. Setup happens once.")
          .font(.system(size: 14)).foregroundStyle(Color.inkSecondary).frame(maxWidth: 620, alignment: .leading)
        ViewThatFits(in: .horizontal) {
          HStack(alignment: .top, spacing: 40) {
            steps.frame(width: 560)
            preview.frame(minWidth: 320, maxWidth: .infinity, alignment: .leading)
          }
          VStack(alignment: .leading, spacing: 28) {
            steps.frame(maxWidth: 560)
            preview
          }
        }
        .padding(.top, 22)
      }
      .padding(.horizontal, 36).padding(.top, 34).padding(.bottom, 36)
      .frame(maxWidth: .infinity, alignment: .leading)
    }
  }
}

extension WebPagesView {
  fileprivate var steps: some View {
    VStack(alignment: .leading, spacing: 0) { BrowserChecklist(includeReaderSteps: true) }
  }
  fileprivate var preview: some View {
    VStack(alignment: .leading, spacing: 12) {
      Text("In Chrome").font(.system(size: 12.5, weight: .semibold)).foregroundStyle(Color.inkSecondary)
      RailPreview()
      Footnote("The same rail, highlights and player as Kindle and WPS. Chrome reports in only while its panel is open; the status resets 75 seconds after it closes. After an app update, reload the extension in Chrome if asked.")
    }
  }
}

/// Shared by the Web pages page and first-run setup.
struct BrowserChecklist: View {
  @EnvironmentObject private var model: AppModel
  var includeReaderSteps: Bool
  var body: some View {
    if includeReaderSteps {
      step(title: "Reader running", done: model.online) {
        HStack(spacing: 10) {
          ProminentButton(title: "Start reader") { Task { await model.startReader() } }
            .disabled(model.working || !model.modelsReady)
          if !model.modelsReady { Footnote("Download voices first.") }
        }
      }
      step(title: "Extension prepared", done: model.extensionReady) {
        ProminentButton(title: "Prepare") { Task { await model.prepare() } }.disabled(model.working)
      }
    }
    step(title: "Add to Chrome", done: model.chromeConnected) {
      Text("In Chrome, open the Extensions page, turn on Developer mode and choose Load unpacked. In the folder picker, press ⌘⇧G and paste this folder.")
        .font(.system(size: 13)).foregroundStyle(Color.inkSecondary).fixedSize(horizontal: false, vertical: true)
      CredentialRow(
        label: "Folder", value: abbreviated(model.workspace.extensionBuild),
        copyEnabled: model.extensionReady
      ) { model.copyPath() }
      if model.chromeInstalled {
        ProminentButton(title: "Open Chrome extensions") { model.openChrome() }
      } else {
        HStack(spacing: 6) {
          Footnote("Google Chrome is not installed.")
          Link("Get Chrome", destination: URL(string: "https://www.google.com/chrome/")!)
            .font(.system(size: 11.5))
        }
      }
    }
    step(title: "Connect", done: model.chromeConnected, last: true) {
      Text("Open any article, click the Speechify icon in Chrome’s toolbar, paste this key and choose Connect reader.")
        .font(.system(size: 13)).foregroundStyle(Color.inkSecondary).fixedSize(horizontal: false, vertical: true)
      CredentialRow(label: "Key", value: "", masked: true, copyEnabled: model.online, copyTitle: "Copy key") {
        model.copyKey()
      }
      if !model.online { Footnote("Start the reader to copy its key.") }
    }
  }

  private func step<Content: View>(title: String, done: Bool, last: Bool = false, @ViewBuilder content: () -> Content) -> some View {
    VStack(spacing: 0) {
      ChecklistStep(title: title, done: done, content: content).padding(.vertical, 8)
      if !last { Rectangle().fill(Color.hairline).frame(height: 1) }
    }
  }
}

/// A still of the Chrome rail, so the page shows what to expect.
struct RailPreview: View {
  var body: some View {
    let palette = ReadingPalette.paper
    ZStack(alignment: .topTrailing) {
      VStack(alignment: .leading, spacing: 10) {
        HStack(spacing: 6) {
          ForEach(0..<3, id: \.self) { _ in Circle().fill(Color.border).frame(width: 8, height: 8) }
          Capsule().fill(Color.paper).frame(height: 18).padding(.leading, 10)
        }
        .padding(.bottom, 6)
        Text("Apple's new M5 MacBook Pro is the first laptop that…")
          .font(.system(size: 15, weight: .bold)).foregroundStyle(Color.ink).frame(width: 300, alignment: .leading)
        (Text("We spent a week with the M5 and the short version is that it ")
          + Text("changes").foregroundColor(.white)
          + Text(" how often you reach for the charger."))
          .font(.system(size: 11.5)).foregroundStyle(Color.ink).lineSpacing(4)
          .frame(width: 320, alignment: .leading)
          .padding(4).background(Color.tint, in: RoundedRectangle(cornerRadius: 4))
        Text("Battery life, not raw speed, is the story this year. The chip is faster, sure, but the laptop simply stops being a thing you think about.")
          .font(.system(size: 11.5)).foregroundStyle(Color.inkTertiary).lineSpacing(4).frame(width: 320, alignment: .leading)
        Spacer(minLength: 0)
      }
      .padding(16)
      VStack(spacing: 8) {
        VoiceAvatar(voice: "azelma", size: 26)
        Image(systemName: "pause.fill").font(.system(size: 10, weight: .bold)).foregroundStyle(palette.pill)
          .frame(width: 30, height: 30).background(palette.pillText, in: Circle())
        Text("1.2×").font(.system(size: 9.5, weight: .semibold)).foregroundStyle(palette.pillText)
          .frame(width: 30, height: 22).background(palette.pillControl, in: RoundedRectangle(cornerRadius: 8))
        Rectangle().fill(palette.pillControl).frame(width: 16, height: 1).padding(.vertical, 2)
        Image(systemName: "chevron.up").font(.system(size: 10, weight: .bold)).foregroundStyle(palette.pillText)
        Image(systemName: "chevron.down").font(.system(size: 10, weight: .bold)).foregroundStyle(palette.pillText)
      }
      .padding(.vertical, 8).frame(width: 40)
      .background(palette.pill, in: Capsule())
      .shadow(color: palette.pill.opacity(0.28), radius: 10, y: 6)
      .padding(.top, 56).padding(.trailing, 14)
    }
    .frame(height: 300)
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(Color.soft, in: RoundedRectangle(cornerRadius: 12))
    .accessibilityHidden(true)
  }
}
