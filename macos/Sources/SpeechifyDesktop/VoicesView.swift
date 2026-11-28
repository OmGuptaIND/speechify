import DesktopCore
import SwiftUI

struct VoicesView: View {
  @EnvironmentObject private var model: AppModel
  @EnvironmentObject private var playback: Playback
  @EnvironmentObject private var preview: PreviewPlayer

  var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 26) {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
          PageTitle("Voices")
          Spacer()
          Text("Both voices share one download. Switching adds nothing.")
            .font(.system(size: 12.5)).foregroundStyle(Color.inkSecondary)
            .multilineTextAlignment(.trailing).frame(maxWidth: 300, alignment: .trailing)
        }
        ViewThatFits(in: .horizontal) {
          HStack(alignment: .top, spacing: 40) {
            leftColumn.frame(maxWidth: .infinity, alignment: .leading)
            speedPanel
          }
          VStack(alignment: .leading, spacing: 28) {
            leftColumn
            speedPanel
          }
        }
      }
      .padding(.horizontal, 36).padding(.top, 34).padding(.bottom, 36)
      .frame(maxWidth: .infinity, alignment: .leading)
    }
    .onDisappear { preview.stop() }
    .onChange(of: preview.error) { _, error in
      if let error {
        model.fail("Preview didn’t play", error)
        preview.error = nil
      }
    }
  }

  private var leftColumn: some View {
    VStack(alignment: .leading, spacing: 28) {
      HStack(spacing: 20) {
        ForEach(Voice.all) { voice in voiceCard(voice) }
      }
      previewLine
      storage
    }
  }

  private func voiceCard(_ voice: Voice) -> some View {
    let selected = model.preferences.voice == voice.id
    let previewing = preview.voice == voice.id
    return Button {
      model.selectVoice(voice.id, playback: playback)
    } label: {
      VStack(spacing: 12) {
        ZStack(alignment: .bottomTrailing) {
          VoiceAvatar(voice: voice.id, size: 96)
          if selected {
            Image(systemName: "checkmark").font(.system(size: 11, weight: .bold)).foregroundStyle(Color.surface)
              .frame(width: 26, height: 26).background(Color.ink, in: Circle())
              .overlay(Circle().stroke(Color.soft, lineWidth: 3))
          } else if previewing {
            Image(systemName: "waveform").font(.system(size: 11, weight: .bold)).foregroundStyle(Color.ink)
              .frame(width: 26, height: 26).background(Color.paper, in: Circle())
              .overlay(Circle().stroke(Color.soft, lineWidth: 3))
          }
        }
        VStack(spacing: 3) {
          Text(voice.name).font(.system(size: 15, weight: .bold)).foregroundStyle(Color.ink)
          Text(voiceDetail(voice, selected: selected, previewing: previewing))
            .font(.system(size: 12)).foregroundStyle(Color.inkSecondary)
        }
        Button {
          do {
            preview.toggle(voice, key: try model.workspace.connectionKey(), port: model.port)
          } catch { model.fail("Preview didn’t play", error.localizedDescription) }
        } label: {
          HStack(spacing: 6) {
            if previewing && preview.loading {
              ProgressView().controlSize(.mini)
            } else {
              Image(systemName: previewing ? "stop.fill" : "play.fill").font(.system(size: 9, weight: .bold))
            }
            Text(previewing ? "Stop" : "Preview").font(.system(size: 12, weight: .semibold))
          }
          .foregroundStyle(previewing ? Color.surface : Color.ink)
          .frame(maxWidth: .infinity).frame(height: 32)
          .background(previewing ? Color.ink : Color.paper, in: Capsule())
          .overlay(Capsule().stroke(Color.border, lineWidth: previewing ? 0 : 1))
        }
        .buttonStyle(.plain).disabled(!model.online)
        .accessibilityLabel(previewing ? "Stop preview of \(voice.name)" : "Preview \(voice.name)")
      }
      .padding(.top, 22).padding(.horizontal, 16).padding(.bottom, 16)
      .frame(width: 176)
      .background(Color.soft, in: RoundedRectangle(cornerRadius: 18))
      .overlay(RoundedRectangle(cornerRadius: 18).stroke(selected ? Color.ink : Color.clear, lineWidth: 2))
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .accessibilityLabel("\(voice.name)\(selected ? ", selected" : "")")
  }

  private func voiceDetail(_ voice: Voice, selected: Bool, previewing: Bool) -> String {
    var parts = [voice.id == "alba" ? "Bright" : "Warm"]
    if voice.id == Voice.defaultID { parts.append("Default") }
    if previewing { parts.append("Previewing") } else if selected { parts.append("Selected") }
    return parts.joined(separator: " · ")
  }

  @ViewBuilder private var previewLine: some View {
    let palette = ReadingPalette.paper
    HStack(spacing: 14) {
      Image(systemName: preview.voice == nil ? "play.fill" : "stop.fill")
        .font(.system(size: 11, weight: .bold)).foregroundStyle(palette.pillText)
        .frame(width: 36, height: 36).background(palette.pill, in: Circle())
      Text(previewText).font(.system(size: 16, design: .serif)).foregroundStyle(palette.ink)
        .lineLimit(2)
      Spacer(minLength: 0)
    }
    .padding(.horizontal, 16).padding(.vertical, 14)
    .background(palette.background, in: RoundedRectangle(cornerRadius: 14))
    .accessibilityElement(children: .combine)
  }

  private var previewText: String {
    if let voice = preview.voice {
      return "This is \(Voice.named(voice)), reading a short sample. Your place in what you were listening to is untouched."
    }
    return "Previews read a short sample without touching what you are listening to."
  }

  private var storage: some View {
    VStack(alignment: .leading, spacing: 12) {
      SectionTitle(title: "Storage")
      VStack(spacing: 0) {
        ForEach(model.inventories) { inventory in folderRow(inventory) }
      }
      .overlay(alignment: .top) { Rectangle().fill(Color.hairline).frame(height: 1) }
      .overlay(alignment: .bottom) { Rectangle().fill(Color.hairline).frame(height: 1) }
      HStack(spacing: 8) {
        QuietButton(title: "Add folder…") { model.trackFolder() }
        QuietButton(title: model.modelsReady ? "Verify files" : "Download") {
          playback.stop()
          Task { await model.verifyModels() }
        }
        QuietButton(title: "Show in Finder") { model.reveal(model.workspace.models) }
        Spacer()
        if model.scanning { ProgressView().controlSize(.small) }
        Button {
          Task { await model.scanModels() }
        } label: {
          Image(systemName: "arrow.clockwise").foregroundStyle(Color.inkSecondary)
        }
        .buttonStyle(.plain).disabled(model.scanning).accessibilityLabel("Measure again")
      }
      .disabled(model.working)
      Footnote("Sizes are measured from files. Added folders are read only; shared and cloned files may be counted once.")
    }
  }

  private func folderRow(_ inventory: FolderInventory) -> some View {
    let own = inventory.folder == model.workspace.models
    return DisclosureGroup {
      VStack(alignment: .leading, spacing: 6) {
        if let warning = inventory.warning { Footnote(warning) }
        if inventory.files.isEmpty {
          Text("No model files found.").font(.system(size: 12)).foregroundStyle(.secondary)
        }
        ForEach(inventory.files.prefix(100)) { file in
          HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
              Text(file.name).font(.system(size: 12)).lineLimit(1).truncationMode(.middle)
              Text(file.detail).font(.system(size: 11)).foregroundStyle(.secondary)
            }
            Spacer()
            Text(bytes(file.bytes)).font(.system(size: 12)).monospacedDigit().foregroundStyle(.secondary)
            Button {
              model.reveal(file.url)
            } label: {
              Image(systemName: "arrow.up.forward.square")
            }.buttonStyle(.plain).foregroundStyle(.secondary).accessibilityLabel("Show \(file.name)")
          }
        }
        if inventory.files.count > 100 {
          Footnote("Showing 100 of \(inventory.files.count) files. Totals include all of them.")
        }
        if !own {
          Button("Remove from list") { model.untrack(inventory.folder) }.controlSize(.small)
            .help("Files stay where they are.")
        }
      }
      .padding(.leading, 52).padding(.vertical, 8)
    } label: {
      HStack(spacing: 14) {
        Image(systemName: own ? "arrow.down.circle" : "folder").font(.system(size: 16, weight: .medium))
          .foregroundStyle(Color.ink).frame(width: 40, height: 40)
          .background(Color.soft, in: RoundedRectangle(cornerRadius: 10))
        VStack(alignment: .leading, spacing: 2) {
          Text(own ? "Speechify voices" : inventory.folder.lastPathComponent)
            .font(.system(size: 13.5, weight: .semibold)).foregroundStyle(Color.ink)
          Text("\(abbreviated(inventory.folder)) · \(inventory.files.count) files")
            .font(.system(size: 11.5)).foregroundStyle(Color.inkTertiary).lineLimit(1).truncationMode(.middle)
        }
        Spacer()
        Text(bytes(inventory.bytes)).font(.system(size: 13)).monospacedDigit().foregroundStyle(Color.ink)
        if own {
          HStack(spacing: 5) {
            if model.modelsReady { Image(systemName: "checkmark").font(.system(size: 10, weight: .bold)) }
            Text(model.modelsReady ? "Verified" : "Download needed")
          }
          .font(.system(size: 12, weight: .semibold))
          .foregroundStyle(model.modelsReady ? Color.success : Color.inkSecondary)
          .frame(width: 112, alignment: .trailing)
        } else {
          Text("Read only").font(.system(size: 12)).foregroundStyle(Color.inkSecondary)
            .frame(width: 112, alignment: .trailing)
        }
      }
      .padding(.vertical, 10)
    }
    .disclosureGroupStyle(.automatic)
  }

  private var speedPanel: some View {
    let palette = ReadingPalette.paper
    return VStack(spacing: 16) {
      VStack(spacing: 3) {
        Text("Speed").font(.system(size: 14, weight: .semibold))
        Text(speedDetail).font(.system(size: 12)).foregroundStyle(Color.playerMuted)
      }
      HStack(spacing: 18) {
        stepButton("minus") { model.preferences.rate = max(0.75, (model.preferences.rate - 0.1).rounded(toPlaces: 2)) }
        Text(String(format: "%.1f×", model.preferences.rate))
          .font(.system(size: 36, weight: .bold)).tracking(-1).monospacedDigit()
        stepButton("plus") { model.preferences.rate = min(2.5, (model.preferences.rate + 0.1).rounded(toPlaces: 2)) }
      }
      Slider(value: $model.preferences.rate, in: 0.75...2.5, step: 0.05).tint(palette.pillText)
        .accessibilityLabel("Speed")
      LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 3), spacing: 8) {
        ForEach([0.8, 1.0, 1.2, 1.5, 2.0, 2.5], id: \.self) { preset in
          let active = abs(model.preferences.rate - Float(preset)) < 0.01
          Button(String(format: "%g×", preset)) { model.preferences.rate = Float(preset) }
            .buttonStyle(.plain).font(.system(size: 12.5, weight: .semibold)).monospacedDigit()
            .foregroundStyle(active ? palette.pill : palette.pillText)
            .frame(maxWidth: .infinity).frame(height: 32)
            .background(active ? palette.pillText : palette.pillControl, in: Capsule())
        }
      }
      Text("Applies mid-sentence, everywhere the player appears.")
        .font(.system(size: 11.5)).foregroundStyle(Color.playerMuted).multilineTextAlignment(.center)
    }
    .foregroundStyle(palette.pillText)
    .padding(.horizontal, 22).padding(.top, 24).padding(.bottom, 20)
    .frame(width: 280)
    .background(palette.pill, in: RoundedRectangle(cornerRadius: 22))
    .onChange(of: model.preferences.rate) { _, rate in
      playback.rate = rate
      model.save()
    }
  }

  private var speedDetail: String {
    if playback.hasSession {
      let remaining = playback.chunks[playback.index...].reduce(0) { $0 + $1.count }
      return "What's open: \(listeningTime(characters: remaining, rate: model.preferences.rate)) left"
    }
    return "About \(Int((165 * model.preferences.rate).rounded())) words a minute"
  }

  private func stepButton(_ symbol: String, action: @escaping () -> Void) -> some View {
    Button(action: action) {
      Image(systemName: symbol).font(.system(size: 13, weight: .bold)).foregroundStyle(Color.playerText)
        .frame(width: 36, height: 36).background(Color.playerControl, in: Circle())
    }
    .buttonStyle(.plain).accessibilityLabel(symbol == "minus" ? "Slower" : "Faster")
  }
}

extension Float {
  fileprivate func rounded(toPlaces places: Int) -> Float {
    let factor = pow(10, Float(places))
    return (self * factor).rounded() / factor
  }
}
