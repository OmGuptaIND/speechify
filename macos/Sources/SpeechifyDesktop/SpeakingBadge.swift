import AppKit
import Combine
import SwiftUI

/// The spine badge: a 40 × 72 pill that floats over other apps while Speechify reads.
/// Click pauses or resumes, drag moves it, hover opens a card with the sentence and controls.
/// What the badge knows beyond playback: whether a request is in flight before any audio exists.
@MainActor
final class BadgeState: ObservableObject {
  @Published var pending = false
}

@MainActor
final class SpeakingBadgeController {
  static let size = NSSize(width: 40, height: 72)
  let state = BadgeState()
  private var pendingTask: Task<Void, Never>?
  static let cardSize = NSSize(width: 320, height: 196)
  private static let originKey = "speakingBadgeOrigin"
  private let model: AppModel
  private let playback: Playback
  private var panel: NSPanel?
  private var card: NSPanel?
  private var cardContainer: HoverTrackingView?
  private var subscriptions: Set<AnyCancellable> = []
  private var hideTask: Task<Void, Never>?
  private var cardTask: Task<Void, Never>?
  private var finishedAt: Date?

  init(model: AppModel, playback: Playback) {
    self.model = model
    self.playback = playback
    playback.$phase.receive(on: RunLoop.main).sink { [weak self] phase in self?.phaseChanged(phase) }
      .store(in: &subscriptions)
    playback.$sessionID.receive(on: RunLoop.main).sink { [weak self] _ in self?.scheduleRefresh() }
      .store(in: &subscriptions)
    for name in [NSApplication.didBecomeActiveNotification, NSApplication.didResignActiveNotification,
      NSWindow.didBecomeKeyNotification, NSWindow.didMiniaturizeNotification, NSWindow.willCloseNotification]
    {
      NotificationCenter.default.publisher(for: name).receive(on: RunLoop.main)
        .sink { [weak self] _ in self?.scheduleRefresh() }.store(in: &subscriptions)
    }
  }

  // MARK: Visibility

  private var mainWindowShowing: Bool {
    NSApp.isActive && NSApp.windows.contains { $0.isVisible && !$0.isMiniaturized && !($0 is NSPanel) }
  }

  /// Called the moment the shortcut is pressed: show the loader before the text has even arrived.
  func beginRequest() {
    state.pending = true
    pendingTask?.cancel()
    pendingTask = Task { [weak self] in
      try? await Task.sleep(for: .seconds(10))
      guard !Task.isCancelled else { return }
      self?.endRequest()
    }
    scheduleRefresh()
  }

  /// Called when the request produced a session or failed.
  func endRequest() {
    pendingTask?.cancel()
    state.pending = false
    scheduleRefresh()
  }

  private var shouldShow: Bool {
    if state.pending { return true }
    guard playback.hasSession else { return false }
    if playback.finished {
      guard let finishedAt else { return false }
      return Date().timeIntervalSince(finishedAt) < 2.2
    }
    if playback.sessionKind == .document { return true }
    return !mainWindowShowing
  }

  private func phaseChanged(_ phase: String) {
    if phase == "finished" {
      finishedAt = Date()
      hideTask?.cancel()
      hideTask = Task { [weak self] in
        try? await Task.sleep(for: .seconds(2.2))
        guard !Task.isCancelled else { return }
        self?.scheduleRefresh()
      }
    } else {
      finishedAt = nil
    }
    scheduleRefresh()
  }

  private func scheduleRefresh() {
    DispatchQueue.main.async { [weak self] in
      guard let self else { return }
      if self.shouldShow { self.show() } else { self.hide() }
    }
  }

  private func show() {
    if panel == nil { build() }
    guard let panel, !panel.isVisible else { return }
    panel.alphaValue = 1
    panel.setFrameOrigin(savedOrigin())
    panel.orderFrontRegardless()
  }

  private func hide() {
    hideCard()
    guard let panel, panel.isVisible else { return }
    if playback.finished {
      NSAnimationContext.runAnimationGroup { context in
        context.duration = 0.6
        panel.animator().alphaValue = 0
      } completionHandler: {
        Task { @MainActor in
          panel.orderOut(nil)
          panel.alphaValue = 1
        }
      }
    } else {
      panel.orderOut(nil)
    }
  }

  private func savedOrigin() -> NSPoint {
    let screen = NSScreen.main ?? NSScreen.screens[0]
    let visible = screen.visibleFrame
    if let saved = UserDefaults.standard.string(forKey: Self.originKey) {
      let point = NSPointFromString(saved)
      if NSScreen.screens.contains(where: { $0.visibleFrame.insetBy(dx: -20, dy: -20).contains(point) }) { return point }
    }
    return NSPoint(x: visible.maxX - Self.size.width - 8, y: visible.minY + visible.height * 0.55)
  }

  // MARK: Windows

  private func build() {
    let panel = Self.makePanel(size: Self.size)
    panel.hasShadow = true
    let container = BadgeContainerView(frame: NSRect(origin: .zero, size: Self.size))
    container.onClick = { [weak self] in
      guard let self else { return }
      self.model.togglePlayback(self.playback)
    }
    container.onDragStart = { [weak self] in self?.hideCard() }
    container.onMove = { origin in UserDefaults.standard.set(NSStringFromPoint(origin), forKey: Self.originKey) }
    container.onHover = { [weak self] inside in self?.badgeHover(inside) }
    let hosting = NSHostingView(rootView: AnyView(SpineBadgeView().environmentObject(playback).environmentObject(state)))
    hosting.frame = container.bounds
    hosting.autoresizingMask = [.width, .height]
    container.addSubview(hosting)
    panel.contentView = container
    self.panel = panel
  }

  private static func makePanel(size: NSSize) -> NSPanel {
    let panel = NSPanel(
      contentRect: NSRect(origin: .zero, size: size),
      styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
    panel.isOpaque = false
    panel.backgroundColor = .clear
    panel.level = .floating
    panel.hidesOnDeactivate = false
    panel.becomesKeyOnlyIfNeeded = true
    panel.acceptsMouseMovedEvents = true
    panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
    panel.isReleasedWhenClosed = false
    return panel
  }

  // MARK: Hover card

  private func badgeHover(_ inside: Bool) {
    cardTask?.cancel()
    if inside {
      cardTask = Task { [weak self] in
        try? await Task.sleep(for: .milliseconds(250))
        guard !Task.isCancelled else { return }
        self?.showCard()
      }
    } else {
      cardTask = Task { [weak self] in
        try? await Task.sleep(for: .milliseconds(350))
        guard !Task.isCancelled, let self else { return }
        if !self.pointerOverCard { self.hideCard() }
      }
    }
  }

  private var pointerOverCard: Bool {
    guard let card, card.isVisible else { return false }
    return card.frame.insetBy(dx: -6, dy: -6).contains(NSEvent.mouseLocation)
  }

  private func showCard() {
    guard let panel, panel.isVisible, playback.hasSession, !playback.finished else { return }
    if card == nil {
      let card = Self.makePanel(size: Self.cardSize)
      card.hasShadow = true
      let container = HoverTrackingView(frame: NSRect(origin: .zero, size: Self.cardSize))
      container.onHover = { [weak self] inside in
        guard let self, !inside else { return }
        self.cardTask?.cancel()
        self.cardTask = Task { [weak self] in
          try? await Task.sleep(for: .milliseconds(300))
          guard !Task.isCancelled, let self, let panel = self.panel else { return }
          if !panel.frame.insetBy(dx: -6, dy: -6).contains(NSEvent.mouseLocation) { self.hideCard() }
        }
      }
      let view = BadgeCardView(
        open: { [weak self] in
          NSApp.activate(ignoringOtherApps: true)
          NSApp.windows.first { !($0 is NSPanel) }?.makeKeyAndOrderFront(nil)
          self?.hideCard()
        },
        stop: { [weak self] in
          self?.playback.stop()
          self?.hideCard()
        })
      let hosting = NSHostingView(rootView: AnyView(view.environmentObject(model).environmentObject(playback)))
      let fitted = NSSize(width: Self.cardSize.width, height: hosting.fittingSize.height)
      card.setContentSize(fitted)
      container.frame = NSRect(origin: .zero, size: fitted)
      hosting.frame = container.bounds
      hosting.autoresizingMask = [.width, .height]
      container.addSubview(hosting)
      card.contentView = container
      self.card = card
      self.cardContainer = container
    }
    guard let card else { return }
    let screen = NSScreen.screens.first { $0.frame.contains(panel.frame.origin) } ?? NSScreen.main
    let visible = screen?.visibleFrame ?? panel.frame
    let toLeft = panel.frame.midX > visible.midX
    let size = card.frame.size
    var x = toLeft ? panel.frame.minX - 8 - size.width : panel.frame.maxX + 8
    x = min(max(visible.minX + 4, x), visible.maxX - size.width - 4)
    var y = panel.frame.maxY - size.height
    y = min(max(visible.minY + 4, y), visible.maxY - size.height - 4)
    card.setFrameOrigin(NSPoint(x: x, y: y))
    if !card.isVisible { card.orderFrontRegardless() }
  }

  private func hideCard() {
    cardTask?.cancel()
    card?.orderOut(nil)
  }
}

/// Tracks the pointer so the card can open and close.
class HoverTrackingView: NSView {
  var onHover: ((Bool) -> Void)?
  private var tracking: NSTrackingArea?
  override func updateTrackingAreas() {
    super.updateTrackingAreas()
    if let tracking { removeTrackingArea(tracking) }
    let area = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self, userInfo: nil)
    addTrackingArea(area)
    tracking = area
  }
  override func mouseEntered(with event: NSEvent) { onHover?(true) }
  override func mouseExited(with event: NSEvent) { onHover?(false) }
}

/// Handles the mouse so a drag moves the badge and a plain click toggles playback.
final class BadgeContainerView: HoverTrackingView {
  var onClick: (() -> Void)?
  var onDragStart: (() -> Void)?
  var onMove: ((NSPoint) -> Void)?
  private var pressOrigin: NSPoint?
  private var dragged = false

  override func hitTest(_ point: NSPoint) -> NSView? { bounds.contains(point) ? self : nil }
  override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

  override func mouseDown(with event: NSEvent) {
    pressOrigin = NSEvent.mouseLocation
    dragged = false
  }

  override func mouseDragged(with event: NSEvent) {
    guard let window, let pressOrigin else { return }
    let now = NSEvent.mouseLocation
    let delta = NSPoint(x: now.x - pressOrigin.x, y: now.y - pressOrigin.y)
    if !dragged {
      if abs(delta.x) < 3 && abs(delta.y) < 3 { return }
      dragged = true
      onDragStart?()
    }
    window.setFrameOrigin(NSPoint(x: window.frame.origin.x + delta.x, y: window.frame.origin.y + delta.y))
    self.pressOrigin = now
  }

  override func mouseUp(with event: NSEvent) {
    defer { pressOrigin = nil }
    if dragged, let window { onMove?(window.frame.origin) } else { onClick?() }
  }
}

// MARK: - Badge

struct SpineBadgeView: View {
  @EnvironmentObject private var playback: Playback
  @EnvironmentObject private var state: BadgeState
  @State private var spin = false
  private let weights: [Float] = [0.6, 1.0, 0.8]

  var body: some View {
    VStack(spacing: 10) {
      SpeechifyMark().frame(width: 18, height: 15)
      ZStack {
        switch playback.phase {
        case "preparing": loader
        case "playing": bars
        case "idle" where state.pending: loader
        case "finished":
          Image(systemName: "checkmark").font(.system(size: 11, weight: .bold)).foregroundStyle(Color.rgb(0x4ADE80))
        default:
          Image(systemName: "play.fill").font(.system(size: 10, weight: .bold)).foregroundStyle(Color.playerMuted)
        }
      }
      .frame(width: 16, height: 14)
    }
    .frame(width: SpeakingBadgeController.size.width, height: SpeakingBadgeController.size.height)
    .background(Color.player, in: RoundedRectangle(cornerRadius: 20))
    .opacity(playback.phase == "paused" ? 0.85 : 1)
    .accessibilityElement()
    .accessibilityLabel(playback.playing ? "Speechify is reading. Click to pause." : "Speechify is paused. Click to resume.")
    .accessibilityAddTraits(.isButton)
  }

  /// Round loader while the voice is being generated.
  private var loader: some View {
    ZStack {
      Circle().stroke(Color.playerControl, lineWidth: 2)
      Circle().trim(from: 0, to: 0.3).stroke(Color.playerText, style: StrokeStyle(lineWidth: 2, lineCap: .round))
        .rotationEffect(.degrees(spin ? 360 : 0))
        .animation(.linear(duration: 0.9).repeatForever(autoreverses: false), value: spin)
    }
    .frame(width: 14, height: 14)
    .onAppear { spin = true }
    .onDisappear { spin = false }
  }

  /// Three bars that follow the loudness of the voice.
  private var bars: some View {
    HStack(alignment: .center, spacing: 2) {
      ForEach(weights.indices, id: \.self) { index in
        Capsule().fill(Color.rgb(0x4ADE80))
          .frame(width: 3, height: 4 + CGFloat(10 * playback.level * weights[index]))
      }
    }
    .animation(.linear(duration: 0.05), value: playback.level)
  }
}

/// The three-lines-and-a-wave mark, drawn on a 64-unit grid.
struct SpeechifyMark: View {
  var ink: Color = .playerText
  var wave: Color = .rgb(0x7C8CFF)
  var body: some View {
    GeometryReader { geometry in
      let unit = geometry.size.width / 64
      let width = 7 * unit
      Path { path in
        path.move(to: CGPoint(x: 12 * unit, y: 12 * unit))
        path.addLine(to: CGPoint(x: 52 * unit, y: 12 * unit))
        path.move(to: CGPoint(x: 12 * unit, y: 40 * unit))
        path.addLine(to: CGPoint(x: 38 * unit, y: 40 * unit))
      }
      .stroke(ink, style: StrokeStyle(lineWidth: width, lineCap: .round))
      Path { path in
        let points: [(CGFloat, CGFloat)] = [(12, 26), (18, 26), (21, 19), (25, 33), (29, 19), (33, 33), (36, 26), (52, 26)]
        path.move(to: CGPoint(x: points[0].0 * unit, y: points[0].1 * unit))
        for point in points.dropFirst() { path.addLine(to: CGPoint(x: point.0 * unit, y: point.1 * unit)) }
      }
      .stroke(wave, style: StrokeStyle(lineWidth: width, lineCap: .round, lineJoin: .round))
    }
    .aspectRatio(64 / 52, contentMode: .fit)
    .accessibilityHidden(true)
  }
}

// MARK: - Hover card

struct BadgeCardView: View {
  @EnvironmentObject private var model: AppModel
  @EnvironmentObject private var playback: Playback
  let open: () -> Void
  let stop: () -> Void
  private let palette = ReadingPalette.paper
  private let presets: [Float] = [0.8, 1.0, 1.2, 1.5, 2.0, 2.5]

  var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      HStack(spacing: 8) {
        Text(sourceLabel).font(.system(size: 11, weight: .semibold)).foregroundStyle(palette.pillText)
          .padding(.horizontal, 8).frame(height: 20).background(palette.pillControl, in: RoundedRectangle(cornerRadius: 6))
        Text(playback.sessionTitle).font(.system(size: 11)).foregroundStyle(Color.playerMuted).lineLimit(1)
        Spacer(minLength: 4)
        Text("¶ \(playback.index + 1) of \(playback.chunks.count)")
          .font(.system(size: 11)).monospacedDigit().foregroundStyle(Color.playerMuted)
      }
      Text(sentence).font(.system(size: 14.5, design: .serif)).foregroundStyle(palette.pillText)
        .lineLimit(2).frame(maxWidth: .infinity, alignment: .leading)
      HStack(spacing: 6) {
        Spacer(minLength: 0)
        VoiceAvatar(voice: model.preferences.voice, size: 32)
        skip(back: true)
        Button { model.togglePlayback(playback) } label: {
          ZStack {
            Circle().fill(palette.pillText)
            if playback.phase == "preparing" {
              ProgressView().controlSize(.small).tint(palette.pill)
            } else {
              Image(systemName: playback.playing ? "pause.fill" : "play.fill")
                .font(.system(size: 14, weight: .bold)).foregroundStyle(palette.pill)
            }
          }
          .frame(width: 38, height: 38)
        }
        .buttonStyle(.plain).accessibilityLabel(playback.playing ? "Pause" : "Play")
        skip(back: false)
        Button {
          let current = model.preferences.rate
          let next = presets.first { $0 > current + 0.01 } ?? presets[0]
          model.preferences.rate = next
          playback.rate = next
          model.save()
        } label: {
          Text(String(format: "%.1f×", model.preferences.rate))
            .font(.system(size: 12, weight: .semibold)).monospacedDigit().foregroundStyle(palette.pillText)
            .padding(.horizontal, 10).frame(height: 28).background(palette.pillControl, in: Capsule())
        }
        .buttonStyle(.plain).padding(.leading, 4).accessibilityLabel("Speed, click to change")
        Spacer(minLength: 0)
      }
      GeometryReader { geometry in
        ZStack(alignment: .leading) {
          Capsule().fill(palette.pillControl)
          Capsule().fill(palette.pillText).frame(width: geometry.size.width * progress)
        }
      }
      .frame(height: 2)
      HStack {
        Text("\(clock(playback.elapsed)) / \(clock(playback.duration))")
          .font(.system(size: 11)).monospacedDigit().foregroundStyle(Color.playerMuted)
        Spacer()
        Button("Open in Speechify", action: open).buttonStyle(.plain)
          .font(.system(size: 11, weight: .semibold)).foregroundStyle(palette.pillText)
        Button("Stop", action: stop).buttonStyle(.plain)
          .font(.system(size: 11, weight: .semibold)).foregroundStyle(palette.pillText).padding(.leading, 12)
      }
    }
    .padding(.horizontal, 14).padding(.top, 14).padding(.bottom, 12)
    .frame(width: SpeakingBadgeController.cardSize.width, alignment: .top)
    .background(palette.pill, in: RoundedRectangle(cornerRadius: 18))
  }

  private func skip(back: Bool) -> some View {
    Button { playback.skip(seconds: back ? -10 : 10) } label: {
      Image(systemName: back ? "gobackward.10" : "goforward.10")
        .font(.system(size: 17, weight: .medium)).foregroundStyle(palette.pillText)
        .frame(width: 32, height: 32)
    }
    .buttonStyle(.plain).accessibilityLabel(back ? "Back 10 seconds" : "Forward 10 seconds")
  }

  private var sentence: AttributedString {
    let source = playback.currentText
    var value = AttributedString(source)
    guard let range = playback.wordRange, range.length > 0, let swiftRange = Range(range, in: source),
      let start = AttributedString.Index(swiftRange.lowerBound, within: value),
      let end = AttributedString.Index(swiftRange.upperBound, within: value)
    else { return value }
    value[start..<end].backgroundColor = palette.pillText
    value[start..<end].foregroundColor = palette.pill
    return value
  }

  private var sourceLabel: String {
    switch playback.sessionKind {
    case .document: "WPS"
    case .kindle: "Kindle"
    case .web: "Chrome"
    case .pasted: "Pasted"
    }
  }

  private var progress: Double {
    guard playback.hasSession, playback.chunks.count > 0 else { return 0 }
    let share = playback.duration > 0 ? min(1, playback.elapsed / playback.duration) : 0
    return (Double(playback.index) + share) / Double(playback.chunks.count)
  }

}
