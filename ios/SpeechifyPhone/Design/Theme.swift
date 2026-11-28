import SwiftUI

extension Color {
  init(hex: UInt32) {
    self.init(
      red: Double((hex >> 16) & 0xFF) / 255, green: Double((hex >> 8) & 0xFF) / 255,
      blue: Double(hex & 0xFF) / 255)
  }
}

/// App surfaces: Books, settings, sheets. White pages, warm fills, one dark ink.
enum UI {
  static let ink = Color(hex: 0x1F1D1A)
  static let muted = Color(hex: 0x7A7369)
  static let fill = Color(hex: 0xF7F6F3)
  static let line = Color(hex: 0xE6E2DA)
  static let brand = Color(hex: 0x4759F7)
  static let page = Color.white
}

enum ReadingTheme: String, Codable, CaseIterable, Identifiable {
  case paper, white, dark, system
  var id: String { rawValue }
  var label: String {
    switch self {
    case .paper: "Paper"
    case .white: "White"
    case .dark: "Dark"
    case .system: "System"
    }
  }
}

/// The reading surface: page, ink, sentence wash and the inverted current word.
struct ReadingPalette {
  let background: Color
  let ink: Color
  let wash: Color
  let faded: Color
  let line: Color
  let pill: Color
  let pillText: Color
  var wordBackground: Color { ink }
  var wordText: Color { background }

  static let paper = ReadingPalette(
    background: Color(hex: 0xF7F3EA), ink: Color(hex: 0x2B2620), wash: Color(hex: 0xEADFC8),
    faded: Color(hex: 0xB9AC97), line: Color(hex: 0x8B7D68), pill: Color(hex: 0x2B2620), pillText: Color(hex: 0xF7F3EA))
  static let white = ReadingPalette(
    background: .white, ink: Color(hex: 0x1F1D1A), wash: Color(hex: 0xEDEBE6),
    faded: Color(hex: 0xB5B0A8), line: Color(hex: 0x7A7369), pill: Color(hex: 0x1F1D1A), pillText: .white)
  static let dark = ReadingPalette(
    background: Color(hex: 0x1C1A17), ink: Color(hex: 0xEDE6D8), wash: Color(hex: 0x3A3429),
    faded: Color(hex: 0x6E665A), line: Color(hex: 0x9A9184), pill: Color(hex: 0xEDE6D8), pillText: Color(hex: 0x1C1A17))

  static func resolve(_ theme: ReadingTheme, _ scheme: ColorScheme) -> ReadingPalette {
    switch theme {
    case .paper: paper
    case .white: white
    case .dark: dark
    case .system: scheme == .dark ? dark : white
    }
  }
}

extension Font {
  /// Book text. New York, the system serif, so nothing is bundled.
  static func reading(_ size: CGFloat, weight: Font.Weight = .regular) -> Font {
    .system(size: size, weight: weight, design: .serif)
  }
}

/// Small rounded label used for chips and the voice pill.
struct Chip: View {
  let text: String
  var icon: String? = nil
  var fill: Color = UI.fill
  var ink: Color = UI.ink
  var body: some View {
    HStack(spacing: 6) {
      if let icon { Image(systemName: icon).font(.system(size: 11, weight: .semibold)) }
      Text(text).font(.system(size: 13, weight: .medium))
    }
    .foregroundStyle(ink).padding(.horizontal, 12).frame(height: 30)
    .background(fill, in: Capsule())
  }
}
