import AppKit
import SwiftUI

// MARK: - Colour tokens

extension Color {
  fileprivate static func dynamic(light: UInt32, dark: UInt32) -> Color {
    Color(
      nsColor: NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? hex(dark) : hex(light)
      })
  }
  fileprivate static func hex(_ value: UInt32) -> NSColor {
    NSColor(
      srgbRed: CGFloat((value >> 16) & 0xFF) / 255, green: CGFloat((value >> 8) & 0xFF) / 255,
      blue: CGFloat(value & 0xFF) / 255, alpha: 1)
  }
  static func rgb(_ value: UInt32) -> Color { Color(nsColor: hex(value)) }

  // App chrome: warm neutrals in light mode, warm greys in dark mode.
  static let surface = dynamic(light: 0xFFFFFF, dark: 0x121214)
  static let paper = dynamic(light: 0xFFFFFF, dark: 0x1C1C20)
  static let sidebar = dynamic(light: 0xF7F6F3, dark: 0x18181B)
  static let soft = dynamic(light: 0xF7F6F3, dark: 0x1F1F23)
  static let fillStrong = dynamic(light: 0xECE8DF, dark: 0x2A2A2F)
  static let border = dynamic(light: 0xE8E6E1, dark: 0x2A2B30)
  static let hairline = dynamic(light: 0xEEECE7, dark: 0x222327)
  static let ink = dynamic(light: 0x1F1D1A, dark: 0xF2F2F4)
  static let inkSecondary = dynamic(light: 0x7A7670, dark: 0x9A9CA6)
  static let inkTertiary = dynamic(light: 0x8F8A82, dark: 0x7E8190)
  static let accent = dynamic(light: 0x4759F7, dark: 0x7C8CFF)
  static let tint = dynamic(light: 0xE9ECFF, dark: 0x23264A)
  static let player = rgb(0x2B2620)
  static let playerText = rgb(0xF7F3EA)
  static let playerControl = rgb(0x3D362E)
  static let playerMuted = rgb(0xB8B0A4)
  static let success = dynamic(light: 0x15803D, dark: 0x34D399)
  static let errorText = dynamic(light: 0x974A2E, dark: 0xF4B99D)
  static let errorBackground = dynamic(light: 0xFCEFE9, dark: 0x3B2925)
  static let readerPurple = accent
}

// MARK: - Reading themes

enum ReadingTheme: String, Codable, CaseIterable, Identifiable {
  case paper, white, dark, system
  var id: String { rawValue }
  var label: String {
    switch self {
    case .paper: "Paper"
    case .white: "White"
    case .dark: "Dark"
    case .system: "Match system"
    }
  }
}

/// Colours of one reading surface. Resolved from the theme and the system appearance.
struct ReadingPalette {
  let background: Color
  let ink: Color
  let muted: Color
  let dim: Color
  let wash: Color
  let line: Color
  let pill: Color
  let pillText: Color
  let pillControl: Color
  let isDark: Bool

  static let paper = ReadingPalette(
    background: .rgb(0xF7F3EA), ink: .rgb(0x2B2620), muted: .rgb(0x9A8B74), dim: .rgb(0x5E5245),
    wash: .rgb(0xEADFC8), line: .rgb(0xA4927A), pill: .rgb(0x2B2620), pillText: .rgb(0xF7F3EA),
    pillControl: .rgb(0x3D362E), isDark: false)
  static let white = ReadingPalette(
    background: .rgb(0xFFFFFF), ink: .rgb(0x1F1D1A), muted: .rgb(0x8F8A82), dim: .rgb(0x4A4640),
    wash: .rgb(0xECE9E3), line: .rgb(0xA19C94), pill: .rgb(0x1F1D1A), pillText: .rgb(0xF7F3EA),
    pillControl: .rgb(0x3A3733), isDark: false)
  static let dark = ReadingPalette(
    background: .rgb(0x1C1A17), ink: .rgb(0xEDE7DB), muted: .rgb(0x7F7566), dim: .rgb(0xBFB5A3),
    wash: .rgb(0x3A342B), line: .rgb(0x8F8778), pill: .rgb(0xEDE7DB), pillText: .rgb(0x1C1A17),
    pillControl: .rgb(0xD9D1C0), isDark: true)

  @MainActor static func resolve(_ theme: ReadingTheme, _ scheme: ColorScheme) -> ReadingPalette {
    switch theme {
    case .paper: paper
    case .white: white
    case .dark: dark
    case .system: systemIsDark ? dark : paper
    }
  }

  /// The user's system appearance, independent of the window's pinned light chrome.
  @MainActor static var systemIsDark: Bool {
    NSApp.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
  }
}

// MARK: - Helpers

func bytes(_ count: Int64) -> String {
  ByteCountFormatter.string(fromByteCount: count, countStyle: .file)
}

func abbreviated(_ url: URL) -> String {
  (url.path as NSString).abbreviatingWithTildeInPath
}

func clock(_ seconds: Double) -> String {
  let total = Int(max(0, seconds).rounded(.down))
  return String(format: "%d:%02d", total / 60, total % 60)
}

/// Rough listening time for a passage at the given speed.
func listeningTime(characters: Int, rate: Float) -> String {
  let words = Double(characters) / 5.6
  let minutes = words / (165 * Double(rate))
  if minutes < 1 { return "under a minute" }
  if minutes < 60 { return "\(Int(minutes.rounded())) min" }
  let hours = Int(minutes) / 60
  let rest = Int(minutes) % 60
  return rest == 0 ? "\(hours) h" : "\(hours) h \(rest) min"
}

// MARK: - Voice avatar

struct VoiceAvatar: View {
  let voice: String
  var size: CGFloat = 36
  var body: some View {
    Text(String(Voice.named(voice).prefix(1)))
      .font(.system(size: size * 0.38, weight: .bold)).foregroundStyle(.white)
      .frame(width: size, height: size)
      .background(gradient, in: Circle())
      .accessibilityHidden(true)
  }
  private var gradient: LinearGradient {
    let colors: [Color] =
      switch voice {
      case "alba": [.rgb(0xFFB7C5), .rgb(0xE8557A)]
      default: [.rgb(0x8E9BFF), .rgb(0x4759F7)]
      }
    return LinearGradient(colors: colors, startPoint: .topLeading, endPoint: .bottomTrailing)
  }
}

// MARK: - Pill player

/// The one transport used by Listen, Kindle and the mini player.
struct PillPlayer: View {
  @EnvironmentObject private var model: AppModel
  @EnvironmentObject private var playback: Playback
  let palette: ReadingPalette
  var compact = false
  var showsVoiceMenu = true
  /// Whether the session in the player belongs to this view; nil means any session does.
  var ownsSession: Bool? = nil
  /// Starts reading when there is nothing of this view's to resume (the pill is shown before any session).
  var onPlay: (() -> Void)? = nil
  /// Shows the play button busy while the view prepares its text.
  var busy = false
  /// When set, an auto page turn switch sits at the end of the pill.
  var autoTurn: Binding<Bool>? = nil
  var autoTurnChanged: (() -> Void)? = nil
  @State private var showSpeed = false
  @State private var showVoices = false
  @State private var hovering = false
  private var hasSession: Bool { ownsSession ?? playback.hasSession }

  var body: some View {
    HStack(spacing: compact ? 4 : 8) {
      if showsVoiceMenu {
        Button { showVoices.toggle() } label: {
          VoiceAvatar(voice: model.preferences.voice, size: compact ? 36 : 40)
        }
        .buttonStyle(.plain)
        .popover(isPresented: $showVoices, arrowEdge: .top) {
          VStack(alignment: .leading, spacing: 4) {
            ForEach(Voice.all) { voice in
              Button {
                model.selectVoice(voice.id, playback: playback)
                showVoices = false
              } label: {
                HStack(spacing: 10) {
                  VoiceAvatar(voice: voice.id, size: 26)
                  Text(voice.name).font(.system(size: 13, weight: .medium))
                  Spacer()
                  if voice.id == model.preferences.voice {
                    Image(systemName: "checkmark").font(.system(size: 11, weight: .bold))
                  }
                }
                .padding(.horizontal, 10).frame(height: 36).contentShape(Rectangle())
              }
              .buttonStyle(.plain)
            }
          }
          .padding(8).frame(width: 200)
        }
        .accessibilityLabel("Voice: \(model.voiceName)")
      } else {
        VoiceAvatar(voice: model.preferences.voice, size: compact ? 36 : 40)
      }
      skipButton(back: true)
      Button {
        if !hasSession, let onPlay { onPlay() } else { model.togglePlayback(playback) }
      } label: {
        ZStack {
          Circle().fill(palette.pillText)
          if busy || (hasSession && playback.phase == "preparing") {
            ProgressView().controlSize(.small).tint(palette.pill)
          } else {
            Image(systemName: playIcon)
              .font(.system(size: compact ? 14 : 16, weight: .bold))
              .foregroundStyle(palette.pill)
          }
        }
        .frame(width: compact ? 34 : 40, height: compact ? 34 : 40)
      }
      .buttonStyle(.plain).disabled(!canPlay)
      .opacity(canPlay ? 1 : 0.5)
      .accessibilityLabel(!hasSession ? "Play" : playback.playing ? "Pause" : (playback.finished ? "Replay" : "Play"))
      skipButton(back: false)
      Button(speedLabel) { showSpeed.toggle() }
        .buttonStyle(.plain)
        .font(.system(size: 12.5, weight: .semibold)).monospacedDigit()
        .foregroundStyle(palette.pillText)
        .padding(.horizontal, 11).frame(height: 32)
        .background(palette.pillControl, in: Capsule())
        .popover(isPresented: $showSpeed, arrowEdge: .top) { SpeedPopover() }
        .accessibilityLabel("Speed \(speedLabel)")
      // Extra options stay out of the way until the mouse is over the pill.
      if let autoTurn, hovering {
        Button {
          autoTurn.wrappedValue.toggle()
          autoTurnChanged?()
        } label: {
          HStack(spacing: 5) {
            Image(systemName: "book.pages").font(.system(size: 12, weight: .semibold))
            Text("Auto").font(.system(size: 12.5, weight: .semibold))
          }
          .foregroundStyle(autoTurn.wrappedValue ? palette.pill : palette.pillText)
          .padding(.horizontal, 11).frame(height: 32)
          .background(autoTurn.wrappedValue ? palette.pillText : palette.pillControl, in: Capsule())
        }
        .buttonStyle(.plain)
        .help(autoTurn.wrappedValue ? "Pages turn by themselves. Click to stop." : "Click to turn pages automatically.")
        .accessibilityLabel("Auto page turn")
        .accessibilityValue(autoTurn.wrappedValue ? "on" : "off")
        .transition(.opacity.combined(with: .scale(scale: 0.8, anchor: .leading)))
      }
    }
    .padding(.leading, 6).padding(.trailing, 10).frame(height: compact ? 46 : 52)
    .background(palette.pill, in: Capsule())
    .onHover { hovering = $0 }
    .animation(.easeOut(duration: 0.16), value: hovering)
    .shadow(color: palette.pill.opacity(0.28), radius: 14, y: 10)
  }

  private func skipButton(back: Bool) -> some View {
    Button {
      playback.skip(seconds: back ? -10 : 10)
    } label: {
      Image(systemName: back ? "gobackward.10" : "goforward.10")
        .font(.system(size: compact ? 17 : 19, weight: .medium))
        .foregroundStyle(palette.pillText)
        .frame(width: 34, height: 34)
    }
    .buttonStyle(.plain).disabled(!hasSession)
    .opacity(hasSession ? 1 : 0.45)
    .accessibilityLabel(back ? "Back 10 seconds" : "Forward 10 seconds")
  }

  private var playIcon: String {
    guard hasSession else { return "play.fill" }
    if playback.playing { return "pause.fill" }
    if playback.finished { return "arrow.counterclockwise" }
    return "play.fill"
  }
  private var canPlay: Bool {
    guard model.online, !busy else { return false }
    if hasSession { return true }
    return onPlay != nil || !playback.text.isEmpty
  }
  private var speedLabel: String { String(format: "%.1f×", model.preferences.rate) }
}

/// Speed slider and presets shared by the pill and Voices.
struct SpeedPopover: View {
  @EnvironmentObject private var model: AppModel
  @EnvironmentObject private var playback: Playback
  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      HStack {
        Text("Speed").font(.system(size: 12, weight: .semibold))
        Spacer()
        Text(String(format: "%.2f×", model.preferences.rate)).monospacedDigit()
          .font(.system(size: 12)).foregroundStyle(.secondary)
      }
      Slider(value: $model.preferences.rate, in: 0.75...2.5, step: 0.05)
        .accessibilityLabel("Playback speed")
      HStack(spacing: 6) {
        ForEach([0.8, 1.0, 1.2, 1.5, 2.0, 2.5], id: \.self) { preset in
          Button(String(format: "%g×", preset)) { model.preferences.rate = Float(preset) }
            .controlSize(.small).monospacedDigit().buttonStyle(.bordered)
            .tint(abs(model.preferences.rate - Float(preset)) < 0.01 ? Color.accent : nil)
        }
      }
    }
    .padding(16).frame(width: 300)
    .onChange(of: model.preferences.rate) { _, rate in
      playback.rate = rate
      model.save()
    }
  }
}

// MARK: - Page chrome

struct PageTitle: View {
  let title: String
  init(_ title: String) { self.title = title }
  var body: some View {
    Text(title).font(.system(size: 30, weight: .heavy)).tracking(-0.9).foregroundStyle(Color.ink)
  }
}

struct SectionTitle: View {
  let title: String
  var detail: String?
  var body: some View {
    HStack(alignment: .firstTextBaseline, spacing: 10) {
      Text(title).font(.system(size: 19, weight: .bold)).tracking(-0.4).foregroundStyle(Color.ink)
      if let detail {
        Text(detail).font(.system(size: 12.5, weight: .medium)).foregroundStyle(Color.inkSecondary)
      }
    }
  }
}

struct Chip: View {
  let title: String
  let selected: Bool
  let action: () -> Void
  var body: some View {
    Button(action: action) {
      Text(title).font(.system(size: 12.5, weight: selected ? .semibold : .medium))
        .foregroundStyle(selected ? Color.surface : Color.ink)
        .padding(.horizontal, 14).frame(height: 30)
        .background(selected ? Color.ink : Color.soft, in: Capsule())
    }
    .buttonStyle(.plain)
  }
}

/// Dark primary button, like Paste text on Home.
struct ProminentButton: View {
  let title: String
  var systemImage: String?
  let action: () -> Void
  var body: some View {
    Button(action: action) {
      HStack(spacing: 7) {
        if let systemImage { Image(systemName: systemImage).font(.system(size: 11, weight: .bold)) }
        Text(title).font(.system(size: 13, weight: .semibold))
      }
      .foregroundStyle(Color.surface).padding(.horizontal, 16).frame(height: 34)
      .background(Color.ink, in: Capsule())
    }
    .buttonStyle(.plain)
  }
}

struct QuietButton: View {
  let title: String
  var systemImage: String?
  let action: () -> Void
  var body: some View {
    Button(action: action) {
      HStack(spacing: 6) {
        if let systemImage { Image(systemName: systemImage).font(.system(size: 11, weight: .semibold)) }
        Text(title).font(.system(size: 12.5, weight: .medium))
      }
      .foregroundStyle(Color.ink).padding(.horizontal, 14).frame(height: 30)
      .background(Color.soft, in: Capsule())
    }
    .buttonStyle(.plain)
  }
}

struct StatusLabel: View {
  let text: String
  var active = false
  var body: some View {
    HStack(spacing: 7) {
      Circle().fill(active ? Color.green : Color.secondary.opacity(0.6)).frame(width: 7, height: 7)
      Text(text).font(.system(size: 12, weight: .medium)).foregroundStyle(
        active ? .primary : .secondary)
    }.accessibilityElement(children: .combine)
  }
}

struct CredentialRow: View {
  let label: String
  let value: String
  var masked = false
  var copyEnabled = true
  var copyTitle = "Copy"
  let copy: () -> Void
  var body: some View {
    HStack(spacing: 12) {
      Text(label).font(.system(size: 12)).foregroundStyle(.secondary).frame(
        width: 52, alignment: .leading)
      Text(masked ? String(repeating: "•", count: 18) : value)
        .font(.system(size: 12, design: .monospaced)).lineLimit(1).truncationMode(.middle)
        .textSelection(.enabled).foregroundStyle(masked ? .secondary : .primary)
      Spacer(minLength: 8)
      Button(copyTitle, action: copy).controlSize(.small).disabled(!copyEnabled)
    }
    .padding(.horizontal, 12).padding(.vertical, 8)
    .background(Color.soft, in: RoundedRectangle(cornerRadius: 10))
  }
}

struct ChecklistStep<Content: View>: View {
  let title: String
  let done: Bool
  @ViewBuilder var content: Content
  var body: some View {
    HStack(alignment: .top, spacing: 14) {
      ZStack {
        Circle().fill(done ? Color.ink : Color.clear).frame(width: 24, height: 24)
        Circle().stroke(done ? Color.clear : Color.inkTertiary, lineWidth: 2).frame(width: 24, height: 24)
        if done {
          Image(systemName: "checkmark").font(.system(size: 11, weight: .bold)).foregroundStyle(Color.surface)
        }
      }
      .padding(.top, 1)
      VStack(alignment: .leading, spacing: 10) {
        Text(title).font(.system(size: 14, weight: .semibold))
          .foregroundStyle(done ? Color.inkTertiary : Color.ink)
          .strikethrough(done, color: Color.inkTertiary)
        if !done { content }
      }.frame(maxWidth: .infinity, alignment: .leading)
    }.padding(.vertical, 6)
  }
}

struct Footnote: View {
  let text: String
  init(_ text: String) { self.text = text }
  var body: some View {
    Text(text).font(.system(size: 11.5)).foregroundStyle(.secondary)
      .fixedSize(horizontal: false, vertical: true)
  }
}

struct InlineBar: View {
  enum Kind { case info, error }
  let text: String
  var kind: Kind = .info
  var actionTitle: String?
  var action: (() -> Void)?
  var body: some View {
    HStack(spacing: 12) {
      Text(text).font(.system(size: 12)).foregroundStyle(
        kind == .error ? Color.errorText : Color.primary)
      Spacer()
      if let actionTitle, let action {
        Button(actionTitle, action: action).controlSize(.small)
      }
    }
    .padding(.horizontal, 14).padding(.vertical, 8)
    .background(
      kind == .error ? Color.errorBackground : Color.soft, in: RoundedRectangle(cornerRadius: 10))
  }
}
