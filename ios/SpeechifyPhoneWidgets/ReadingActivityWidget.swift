import ActivityKit
import SwiftUI
import WidgetKit

@main
struct SpeechifyWidgets: WidgetBundle {
  var body: some Widget {
    ReadingActivityWidget()
  }
}

/// The book on the Lock Screen and in the Dynamic Island: title, the sentence being read, three controls.
struct ReadingActivityWidget: Widget {
  var body: some WidgetConfiguration {
    ActivityConfiguration(for: ReadingActivityAttributes.self) { context in
      LockScreenCard(context: context)
        .activityBackgroundTint(Color(red: 0.11, green: 0.10, blue: 0.09))
        .activitySystemActionForegroundColor(.white)
    } dynamicIsland: { context in
      DynamicIsland {
        DynamicIslandExpandedRegion(.leading) {
          BookMark().padding(.leading, 4)
        }
        DynamicIslandExpandedRegion(.trailing) {
          Text(context.state.voice).font(.system(size: 12, weight: .medium)).foregroundStyle(.white.opacity(0.7)).padding(.trailing, 4)
        }
        DynamicIslandExpandedRegion(.center) {
          Text(context.attributes.title).font(.system(size: 14, weight: .semibold)).foregroundStyle(.white).lineLimit(1)
        }
        DynamicIslandExpandedRegion(.bottom) {
          VStack(alignment: .leading, spacing: 10) {
            Text(context.state.sentence).font(.system(size: 15, design: .serif)).foregroundStyle(.white.opacity(0.92)).lineLimit(2)
            HStack(spacing: 12) {
              ProgressLine(fraction: context.state.progress)
              Controls(playing: context.state.playing)
            }
          }
          .padding(.horizontal, 4)
        }
      } compactLeading: {
        BookMark().frame(width: 22, height: 22)
      } compactTrailing: {
        Image(systemName: context.state.playing ? "waveform" : "pause.fill").font(.system(size: 13, weight: .semibold)).foregroundStyle(Color(red: 0.28, green: 0.35, blue: 0.97))
      } minimal: {
        Image(systemName: context.state.playing ? "waveform" : "pause.fill").font(.system(size: 12, weight: .semibold)).foregroundStyle(Color(red: 0.28, green: 0.35, blue: 0.97))
      }
    }
  }
}

struct LockScreenCard: View {
  let context: ActivityViewContext<ReadingActivityAttributes>
  var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      HStack(spacing: 12) {
        BookMark()
        VStack(alignment: .leading, spacing: 2) {
          Text(context.attributes.title).font(.system(size: 15, weight: .semibold)).foregroundStyle(.white).lineLimit(1)
          Text("Speechify · " + context.state.voice + (context.state.location.isEmpty ? "" : " · " + context.state.location))
            .font(.system(size: 12)).foregroundStyle(.white.opacity(0.65)).lineLimit(1)
        }
        Spacer()
        Controls(playing: context.state.playing)
      }
      Text(context.state.sentence).font(.system(size: 15, design: .serif)).foregroundStyle(.white.opacity(0.92)).lineLimit(2)
      ProgressLine(fraction: context.state.progress)
    }
    .padding(16)
  }
}

struct BookMark: View {
  var body: some View {
    ZStack {
      RoundedRectangle(cornerRadius: 6).fill(Color(red: 0.97, green: 0.95, blue: 0.92))
      Image(systemName: "book.closed.fill").font(.system(size: 15, weight: .semibold)).foregroundStyle(Color(red: 0.17, green: 0.15, blue: 0.13))
    }
    .frame(width: 36, height: 36)
  }
}

struct ProgressLine: View {
  let fraction: Double
  var body: some View {
    GeometryReader { geometry in
      ZStack(alignment: .leading) {
        Capsule().fill(.white.opacity(0.18))
        Capsule().fill(.white.opacity(0.85)).frame(width: geometry.size.width * min(1, max(0, fraction)))
      }
    }
    .frame(height: 3)
  }
}

struct Controls: View {
  let playing: Bool
  var body: some View {
    HStack(spacing: 6) {
      Button(intent: PlaybackIntent(action: "back")) {
        Image(systemName: "gobackward.10").font(.system(size: 16, weight: .medium)).frame(width: 32, height: 32)
      }
      Button(intent: PlaybackIntent(action: "toggle")) {
        Image(systemName: playing ? "pause.fill" : "play.fill").font(.system(size: 17, weight: .bold))
          .frame(width: 36, height: 36).background(.white.opacity(0.14), in: Circle())
      }
      Button(intent: PlaybackIntent(action: "forward")) {
        Image(systemName: "goforward.10").font(.system(size: 16, weight: .medium)).frame(width: 32, height: 32)
      }
    }
    .buttonStyle(.plain)
    .foregroundStyle(.white)
  }
}
