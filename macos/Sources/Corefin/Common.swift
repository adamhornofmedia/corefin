import JellyfinCore
import SwiftUI

struct RemoteImage: View {
    let url: URL?
    var symbol = "film"
    var fit = false
    @LocalState private var image: NSImage?

    var body: some View {
        ZStack {
            if let image {
                Image(nsImage: image).resizable().aspectRatio(contentMode: fit ? .fit : .fill)
            } else {
                Rectangle().fill(.quaternary.opacity(fit ? 0 : 0.6))
                Image(systemName: symbol).font(.title).foregroundStyle(.tertiary)
            }
        }
        .task(id: url) {
            guard let url else { image = nil; return }
            image = ImageStore.shared.cached(url)
            if image == nil { image = await ImageStore.shared.load(url) }
        }
    }
}

enum CardShape {
    case poster, square, wide
    var ratio: CGFloat { switch self { case .poster: 2 / 3; case .square: 1; case .wide: 16 / 9 } }
    var width: CGFloat { switch self { case .poster: 150; case .square: 160; case .wide: 250 } }

    static func of(_ i: Item) -> CardShape {
        switch i.type {
        case "MusicAlbum", "MusicArtist", "Audio", "Playlist", "Artist", "AudioBook": .square
        case "Episode", "Video", "MusicVideo", "Photo", "PhotoAlbum", "Recording", "Trailer", "CollectionFolder", "Folder": .wide
        default: .poster
        }
    }
}

extension Item {
    var symbol: String {
        switch type {
        case "Series", "Season", "Episode": "tv"
        case "MusicAlbum", "Audio": "music.note"
        case "MusicArtist", "Artist", "Person": "person.fill"
        case "Playlist": "music.note.list"
        case "Book": "book.closed"
        case "AudioBook": "headphones"
        case "Photo", "PhotoAlbum": "photo"
        case "Folder", "CollectionFolder", "BoxSet": "folder"
        case "TvChannel", "Program", "LiveTvChannel", "LiveTvProgram": "antenna.radiowaves.left.and.right"
        default: "film"
        }
    }
    var librarySymbol: String {
        switch collectionType {
        case "movies": "film"
        case "tvshows": "tv"
        case "music": "music.note"
        case "musicvideos": "music.note.tv"
        case "homevideos", "photos": "photo.on.rectangle"
        case "books": "books.vertical"
        case "boxsets": "square.stack"
        case "playlists": "music.note.list"
        default: "folder"
        }
    }
    var cardTitle: String { type == "Episode" ? (seriesName ?? title) : title }
    var cardSubtitle: String? {
        switch type {
        case "Episode": [episodeCode, name].compactMap { $0 }.joined(separator: " · ")
        case "MusicAlbum", "Audio": albumArtist ?? artists?.first
        case "MusicArtist", "Person", "Folder", "CollectionFolder": nil
        default: productionYear.map(String.init)
        }
    }
}

func clock(_ s: Double) -> String {
    let t = max(0, Int(s.isFinite ? s : 0))
    return t >= 3600 ? String(format: "%d:%02d:%02d", t / 3600, t / 60 % 60, t % 60) : String(format: "%d:%02d", t / 60, t % 60)
}
func runtime(_ s: Double) -> String {
    let m = Int((s / 60).rounded())
    return m >= 60 ? "\(m / 60) h \(m % 60) min" : "\(max(1, m)) min"
}
extension Date {
    var hm: String { formatted(Date.FormatStyle(locale: .current).hour().minute()) }
    var dayAndTime: String {
        let c = Calendar.current
        let day = c.isDateInToday(self) ? String(localized: "dnes") : c.isDateInTomorrow(self) ? String(localized: "zítra") : c.isDateInYesterday(self) ? String(localized: "včera")
            : formatted(Date.FormatStyle(locale: .current).weekday(.abbreviated).day().month())
        return "\(day) \(hm)"
    }
}

extension View {
    /// Popisek tlačítka s ikonou, stejný pro myš i VoiceOver.
    func tip(_ t: LocalizedStringKey) -> some View { help(t).accessibilityLabel(t) }
}

struct ItemMenu: View {
    @Environment(AppModel.self) private var app
    @Environment(\.openCollection) private var collection
    let item: Item
    var body: some View {
        if !item.isPhoto && !item.isBook && item.type != "Person" { Button("Přehrát") { app.play(item) } }
        if ["MusicAlbum", "MusicArtist", "Playlist"].contains(item.type) { Button("Zamíchat") { app.shuffle(item) } }
        if ["MusicAlbum", "MusicArtist", "Playlist", "Audio"].contains(item.type) { Button("Přidat do fronty") { app.enqueue(item) } }
        Divider()
        Button(app.data(item)?.isFavorite == true ? "Odebrat z oblíbených" : "Přidat k oblíbeným") { app.toggleFavorite(item) }
        if ["Movie", "Episode", "Series", "Season", "Video"].contains(item.type) {
            Button(app.data(item)?.played == true ? "Označit jako nezhlédnuté" : "Označit jako zhlédnuté") { app.togglePlayed(item) }
        }
        if app.canManageCollections, item.fitsCollection {
            Button("Přidat do kolekce…") { app.collecting = CollectionRequest(items: [item]) }
        }
        if item.fitsPlaylist { Button("Přidat do playlistu…") { app.collecting = CollectionRequest(items: [item], playlist: true) } }
        if app.canManageCollections, let collection {
            Button("Odebrat z kolekce") { app.removeFromCollection(item, collection) }
        }
        if app.canDownload, item.isDownloadable || ["Series", "Season", "MusicAlbum", "Playlist", "BoxSet"].contains(item.type) {
            if app.downloads.has(item.id) { Button("Smazat z Macu") { app.downloads.remove([item.id]) } } else { Button("Stáhnout") { app.download([item]) } }
        }
        if item.isDownloadable || item.isChannel { Button("Přehrát na jiném zařízení…") { app.panel = .devices(item) } }
        if let s = item.seriesId, item.type == "Episode" {
            Button("Přejít na seriál") { app.run { c in app.path.append(.item(try await c.item(s))) } }
        }
    }
}

struct Card: View {
    @Environment(AppModel.self) private var app
    let item: Item
    var shape: CardShape?
    /// V řadách mají karty pevnou šířku, v mřížce vyplní sloupec.
    var fixed = true
    var playsDirectly = false
    /// Nahradí běžný druhý řádek (rok, interpret).
    var subtitle: String?
    @LocalState private var hover = false

    var body: some View {
        let s = shape ?? .of(item), d = app.data(item)
        VStack(alignment: .leading, spacing: 6) {
            Button { if playsDirectly { app.play(item) } else { app.path.append(.item(item)) } } label: {
                Color.clear.aspectRatio(s.ratio, contentMode: .fit)
                    .overlay { RemoteImage(url: app.client?.poster(item, width: s == .wide ? 560 : 400, wide: s == .wide), symbol: item.symbol) }
                    .overlay(alignment: .bottom) {
                        if let p = d?.playedPercentage, p > 0, p < 100 {
                            ProgressView(value: p, total: 100).tint(.accentColor).padding(.horizontal, 8).padding(.bottom, 4)
                        }
                    }
                    .overlay(alignment: .topTrailing) { badge(d) }
                    .overlay(alignment: .topLeading) {
                        if app.downloads.isDone(item.id) { Image(systemName: "arrow.down").font(.caption.bold()).padding(5).background(.regularMaterial, in: .circle).padding(6).help("Stažené") }
                    }
                    .clipShape(.rect(cornerRadius: 8))
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityLabel([item.cardTitle, subtitle ?? item.cardSubtitle].compactMap { $0 }.joined(separator: ", "))
            .overlay(alignment: .bottomLeading) {
                if hover, !playsDirectly, !item.isPhoto, !item.isBook, item.type != "Person" {
                    Button { app.play(item) } label: { Image(systemName: "play.circle.fill").font(.system(size: 34)).symbolRenderingMode(.palette).foregroundStyle(.white, .black.opacity(0.65)) }
                        .buttonStyle(.plain).padding(8).tip("Přehrát")
                }
            }
            VStack(alignment: .leading, spacing: 1) {
                Text(item.cardTitle).lineLimit(1)
                if let t = subtitle ?? item.cardSubtitle, !t.isEmpty { Text(t).font(.caption).foregroundStyle(.secondary).lineLimit(1) }
            }
        }
        .frame(width: fixed ? s.width : nil)
        .onHover { hover = $0 }
        .contextMenu { ItemMenu(item: item) }
    }

    @ViewBuilder private func badge(_ d: UserData?) -> some View {
        if d?.played == true {
            Image(systemName: "checkmark").font(.caption.bold()).padding(5).background(.regularMaterial, in: .circle).padding(6).help("Zhlédnuto")
        } else if let n = d?.unplayedItemCount, n > 0 {
            Text("\(n)").font(.caption.bold()).padding(.horizontal, 7).padding(.vertical, 3).background(.regularMaterial, in: .capsule).padding(6).help("Zbývá zhlédnout")
        }
    }
}

struct Shelf: View {
    let title: LocalizedStringKey
    let items: [Item]
    var shape: CardShape?
    var playsDirectly = false
    var body: some View {
        if !items.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                Text(title).font(.title2.bold()).padding(.horizontal, 24)
                ScrollView(.horizontal) {
                    LazyHStack(alignment: .top, spacing: 16) {
                        ForEach(items) { Card(item: $0, shape: shape, playsDirectly: playsDirectly) }
                    }.padding(.horizontal, 24)
                }.scrollIndicators(.never)
            }
        }
    }
}

/// Načítá obsah a sjednocuje čekání, chybu a prázdný stav.
struct Loader<T, Content: View>: View {
    @Environment(AppModel.self) private var app
    var key: AnyHashable
    let load: (JellyfinClient) async throws -> T
    @ViewBuilder let content: (T) -> Content
    @LocalState private var value: T?
    @LocalState private var error: String?
    @LocalState private var attempt = 0

    init(_ key: AnyHashable = 0, load: @escaping (JellyfinClient) async throws -> T, @ViewBuilder content: @escaping (T) -> Content) {
        self.key = key; self.load = load; self.content = content
    }

    var body: some View {
        Group {
            if let value { content(value) }
            else if let error {
                ContentUnavailableView { Label("Nepodařilo se načíst", systemImage: "wifi.exclamationmark") } description: { Text(error) }
                    actions: { Button("Zkusit znovu") { self.error = nil; attempt += 1 } }
            } else { ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity) }
        }
        .task(id: [key, AnyHashable(attempt)]) {
            guard let c = app.client else { return }
            do { value = try await load(c); error = nil }
            catch { if !Task.isCancelled, value == nil { self.error = error.localizedDescription } }
        }
    }
}
