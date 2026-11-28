import DesktopCore
import SwiftUI

struct HomeView: View {
  @EnvironmentObject private var model: AppModel
  @EnvironmentObject private var playback: Playback
  @State private var query = ""

  private var items: [LibraryItem] {
    var list = model.library.items
    if let filter = model.homeFilter { list = list.filter { $0.kind == filter } }
    let needle = query.trimmingCharacters(in: .whitespaces).lowercased()
    if !needle.isEmpty {
      list = list.filter {
        $0.title.lowercased().contains(needle) || $0.subtitle.lowercased().contains(needle)
      }
    }
    return list
  }

  var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 28) {
        HStack(spacing: 12) {
          PageTitle("Home")
          Spacer()
          SearchField(text: $query)
          ProminentButton(title: "Paste text", systemImage: "plus") {
            playback.stop()
            playback.text = NSPasteboard.general.string(forType: .string) ?? ""
            model.destination = .listen
          }
        }
        HStack(spacing: 8) {
          Chip(title: "All", selected: model.homeFilter == nil) { model.homeFilter = nil }
          ForEach([LibraryKind.kindle, .document, .web, .pasted]) { kind in
            Chip(title: kind.label, selected: model.homeFilter == kind) { model.homeFilter = kind }
          }
        }
        .padding(.top, -12)
        if items.isEmpty {
          emptyState
        } else {
          pickUp
          if model.homeFilter == nil || model.homeFilter == .kindle { kindleShelf }
          if model.homeFilter == nil || model.homeFilter == .document { documentsShelf }
        }
      }
      .padding(.horizontal, 36).padding(.top, 34).padding(.bottom, 36)
      .frame(maxWidth: .infinity, alignment: .leading)
    }
  }

  private var emptyState: some View {
    VStack(alignment: .leading, spacing: 16) {
      Text(query.isEmpty ? "Nothing here yet." : "No matches.")
        .font(.system(size: 15, weight: .semibold)).foregroundStyle(Color.ink)
      if query.isEmpty {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 176), spacing: 12)], spacing: 12) {
          sourceTile("Paste text", detail: "⌘V in the app", systemImage: "doc.on.clipboard") {
            model.destination = .listen
          }
          sourceTile("Kindle book", detail: "Reads inside the app", systemImage: "book") {
            model.destination = .kindle
          }
          sourceTile("Word or PDF", detail: "Select text in WPS, press \(SelectionShortcut.label)", systemImage: "doc.text") {
            model.destination = .documents
          }
          sourceTile("Web page", detail: model.chromeConnected ? "Chrome connected" : "Set up Chrome", systemImage: "globe") {
            model.destination = .browser
          }
        }
      }
    }
  }

  private func sourceTile(_ title: String, detail: String, systemImage: String, action: @escaping () -> Void) -> some View {
    Button(action: action) {
      VStack(alignment: .leading, spacing: 12) {
        Image(systemName: systemImage).font(.system(size: 18, weight: .medium))
          .foregroundStyle(Color.accent).frame(width: 40, height: 40)
          .background(Color.tint, in: RoundedRectangle(cornerRadius: 11))
        VStack(alignment: .leading, spacing: 3) {
          Text(title).font(.system(size: 14, weight: .semibold)).foregroundStyle(Color.ink)
          Text(detail).font(.system(size: 12)).foregroundStyle(Color.inkSecondary)
        }
      }
      .padding(16).frame(maxWidth: .infinity, minHeight: 118, alignment: .topLeading)
      .background(Color.soft, in: RoundedRectangle(cornerRadius: 16))
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
  }

  private var pickUp: some View {
    LazyVGrid(columns: [GridItem(.adaptive(minimum: 230), spacing: 10)], spacing: 10) {
      ForEach(items.prefix(6)) { item in
        PickUpTile(item: item) { model.open(item, playback: playback) }
          .contextMenu {
            Button("Remove from Home") { model.library.remove(id: item.id) }
          }
      }
    }
  }

  @ViewBuilder private var kindleShelf: some View {
    let books = model.library.items(of: .kindle)
    VStack(alignment: .leading, spacing: 14) {
      HStack {
        SectionTitle(title: "Kindle", detail: books.isEmpty ? nil : "\(books.count) book\(books.count == 1 ? "" : "s")")
        Spacer()
        Button("Open library") { model.destination = .kindle }.buttonStyle(.plain)
          .font(.system(size: 12.5, weight: .medium)).foregroundStyle(Color.inkSecondary)
      }
      if books.isEmpty {
        Text("Books you listen to in Kindle mode show up here.")
          .font(.system(size: 13)).foregroundStyle(Color.inkSecondary)
      } else {
        ScrollView(.horizontal, showsIndicators: false) {
          HStack(alignment: .top, spacing: 20) {
            ForEach(books) { book in
              Button {
                model.open(book, playback: playback)
              } label: {
                VStack(alignment: .leading, spacing: 8) {
                  BookCover(title: book.title, seed: book.id).frame(width: 118, height: 170)
                  Text(book.title).font(.system(size: 12.5, weight: .semibold)).foregroundStyle(Color.ink)
                    .lineLimit(2).multilineTextAlignment(.leading)
                  Text(book.finished ? "Finished" : "\(Int(book.progress * 100))% · \(book.subtitle)")
                    .font(.system(size: 11.5)).foregroundStyle(Color.inkSecondary).lineLimit(1)
                }
                .frame(width: 118, alignment: .leading)
              }
              .buttonStyle(.plain)
            }
          }
        }
      }
    }
  }

  @ViewBuilder private var documentsShelf: some View {
    let docs = model.library.items(of: .document)
    VStack(alignment: .leading, spacing: 14) {
      HStack {
        SectionTitle(title: "Documents", detail: "Read in WPS")
        Spacer()
        Button("See all") { model.destination = .documents }.buttonStyle(.plain)
          .font(.system(size: 12.5, weight: .medium)).foregroundStyle(Color.inkSecondary)
      }
      if docs.isEmpty {
        Text("Select text in a WPS document and press \(SelectionShortcut.label). Documents you read appear here.")
          .font(.system(size: 13)).foregroundStyle(Color.inkSecondary)
      } else {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 210), spacing: 20)], spacing: 16) {
          ForEach(docs.prefix(8)) { doc in
            DocumentRow(item: doc) { model.open(doc, playback: playback) }
          }
        }
      }
    }
  }
}

struct SearchField: View {
  @Binding var text: String
  var body: some View {
    HStack(spacing: 8) {
      Image(systemName: "magnifyingglass").font(.system(size: 12, weight: .semibold))
        .foregroundStyle(Color.inkTertiary)
      TextField("Search", text: $text).textFieldStyle(.plain).font(.system(size: 13))
    }
    .padding(.horizontal, 12).frame(minWidth: 120, maxWidth: 240).frame(height: 34)
    .background(Color.soft, in: Capsule())
  }
}

/// Compact "pick up where you left off" tile.
struct PickUpTile: View {
  let item: LibraryItem
  let action: () -> Void
  var body: some View {
    Button(action: action) {
      HStack(spacing: 12) {
        artwork.frame(width: 60, height: 60).clipped()
        VStack(alignment: .leading, spacing: 2) {
          Text(item.title).font(.system(size: 13, weight: .semibold)).foregroundStyle(Color.ink).lineLimit(1)
          Text(detail).font(.system(size: 11.5)).foregroundStyle(Color.inkSecondary).lineLimit(1)
        }
        Spacer(minLength: 4)
        Image(systemName: item.finished ? "arrow.counterclockwise" : "play.fill")
          .font(.system(size: 11, weight: .bold)).foregroundStyle(Color.surface)
          .frame(width: 32, height: 32).background(Color.ink, in: Circle())
          .padding(.trailing, 12)
      }
      .frame(height: 60)
      .background(Color.soft, in: RoundedRectangle(cornerRadius: 10))
      .clipShape(RoundedRectangle(cornerRadius: 10))
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .accessibilityLabel("\(item.title), \(detail)")
  }

  private var detail: String {
    let place = item.parts > 1 ? "Part \(item.part + 1) of \(item.parts)" : ""
    return [item.kind == .kindle ? "Kindle" : nil, place.isEmpty ? nil : place, item.finished ? "Finished" : nil]
      .compactMap { $0 }.joined(separator: " · ")
      + (item.kind == .kindle || place.isEmpty ? "" : "")
  }

  @ViewBuilder private var artwork: some View {
    switch item.kind {
    case .kindle: BookCover(title: item.title, seed: item.id, compact: true)
    case .document: DocumentThumb()
    case .web: ZStack { Color.ink; Image(systemName: "globe").foregroundStyle(.white) }
    case .pasted:
      ZStack {
        Color.fillStrong
        Image(systemName: "doc.on.clipboard").font(.system(size: 20, weight: .medium)).foregroundStyle(Color.inkSecondary)
      }
    }
  }
}

/// A generated cover: Kindle for Web's real cover art is not available to the app.
struct BookCover: View {
  let title: String
  let seed: String
  var compact = false
  var body: some View {
    let hue = Double(abs(seed.hashValue) % 360) / 360
    ZStack(alignment: .topLeading) {
      LinearGradient(
        colors: [Color(hue: hue, saturation: 0.55, brightness: 0.45), Color(hue: hue, saturation: 0.6, brightness: 0.75)],
        startPoint: .topLeading, endPoint: .bottomTrailing)
      Rectangle().fill(.white.opacity(0.25)).frame(width: 2).padding(.leading, compact ? 3 : 5)
      Text(title.uppercased()).font(.system(size: compact ? 7.5 : 11, weight: .bold)).foregroundStyle(.white)
        .lineLimit(4).padding(.leading, compact ? 9 : 14).padding(.trailing, compact ? 6 : 10).padding(.top, compact ? 12 : 24)
    }
    .clipShape(UnevenRoundedRectangle(topLeadingRadius: 3, bottomLeadingRadius: 3, bottomTrailingRadius: compact ? 0 : 8, topTrailingRadius: compact ? 0 : 8))
    .shadow(color: .black.opacity(compact ? 0 : 0.16), radius: compact ? 0 : 8, y: compact ? 0 : 6)
  }
}

struct DocumentThumb: View {
  var body: some View {
    ZStack {
      Color.paper
      VStack(alignment: .leading, spacing: 4) {
        Capsule().fill(Color.rgb(0x1F2A5C)).frame(width: 28, height: 4)
        ForEach(0..<5, id: \.self) { row in
          Capsule().fill(row == 2 || row == 3 ? Color.tint : Color.border).frame(width: [38, 34, 36, 24, 33][row], height: 3)
        }
      }
      .padding(10).frame(maxWidth: .infinity, alignment: .leading)
    }
    .overlay(alignment: .trailing) { Rectangle().fill(Color.hairline).frame(width: 1) }
  }
}

struct DocumentRow: View {
  let item: LibraryItem
  let action: () -> Void
  var body: some View {
    Button(action: action) {
      HStack(spacing: 12) {
        Text(badge).font(.system(size: 10, weight: .heavy)).foregroundStyle(.white)
          .frame(width: 48, height: 48)
          .background(badge == "PDF" ? Color.rgb(0xC8362B) : Color.rgb(0x1D6FD6), in: RoundedRectangle(cornerRadius: 10))
        VStack(alignment: .leading, spacing: 2) {
          Text(item.title).font(.system(size: 12.5, weight: .semibold)).foregroundStyle(Color.ink).lineLimit(1)
          Text(item.finished ? "Finished" : "Part \(item.part + 1) of \(item.parts) · \(item.subtitle.replacingOccurrences(of: "WPS · ", with: ""))")
            .font(.system(size: 11.5)).foregroundStyle(Color.inkSecondary).lineLimit(1)
        }
        Spacer(minLength: 0)
      }
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
  }
  private var badge: String { item.title.lowercased().hasSuffix(".pdf") ? "PDF" : "DOCX" }
}

/// Documents: everything read from WPS, with the shortcut reminder.
struct DocumentsView: View {
  @EnvironmentObject private var model: AppModel
  @EnvironmentObject private var playback: Playback
  var body: some View {
    let docs = model.library.items(of: .document)
    ScrollView {
      VStack(alignment: .leading, spacing: 24) {
        HStack(spacing: 12) {
          PageTitle("Documents")
          Spacer()
          Text("Select text in WPS Writer or PDF, press \(SelectionShortcut.label)")
            .font(.system(size: 12.5)).foregroundStyle(Color.inkSecondary)
            .multilineTextAlignment(.trailing).frame(maxWidth: 320, alignment: .trailing)
        }
        if docs.isEmpty {
          VStack(alignment: .leading, spacing: 10) {
            Text("Read Word and PDF files where they are open.").font(.system(size: 15, weight: .semibold)).foregroundStyle(Color.ink)
            Text("Open the document in WPS Office, select the paragraph to start from, and press \(SelectionShortcut.label). Speechify reads from there and marks the words on the page. Documents you read appear here so you can pick them up again.")
              .font(.system(size: 13)).foregroundStyle(Color.inkSecondary).frame(maxWidth: 560, alignment: .leading)
            HStack(spacing: 8) {
              QuietButton(title: "Allow on-page highlights…", systemImage: "highlighter") {
                (NSApp.delegate as? AppDelegate)?.enablePageHighlights()
              }
              QuietButton(title: "Read copied text", systemImage: "doc.on.clipboard") {
                (NSApp.delegate as? AppDelegate)?.readCopiedText()
              }
            }
          }
          .padding(20).background(Color.soft, in: RoundedRectangle(cornerRadius: 16))
        } else {
          LazyVGrid(columns: [GridItem(.adaptive(minimum: 230), spacing: 20)], spacing: 16) {
            ForEach(docs) { doc in
              DocumentRow(item: doc) { model.open(doc, playback: playback) }
                .contextMenu { Button("Remove") { model.library.remove(id: doc.id) } }
            }
          }
        }
      }
      .padding(.horizontal, 36).padding(.top, 34).padding(.bottom, 36)
      .frame(maxWidth: .infinity, alignment: .leading)
    }
  }
}
