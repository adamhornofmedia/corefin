import AppKit
import JellyfinCore
import SwiftUI

struct DetailView: View {
    @Environment(AppModel.self) private var app
    let item: Item

    var body: some View {
        switch item.type {
        case "Folder", "PhotoAlbum", "CollectionFolder": LibraryView(library: item)
        case "Person": ItemGrid(title: item.title, query: ["personIds": item.id, "recursive": "true", "includeItemTypes": "Movie,Series"], sortable: false)
        case "TvChannel", "LiveTvChannel": ChannelDetail(channel: item)
        case "Program", "LiveTvProgram":
            ScrollView { ProgramDetail(program: item).padding(24).frame(maxWidth: .infinity, alignment: .leading) }.navigationTitle(item.title)
        case "MusicAlbum": AlbumView(item: item)
        case "Playlist": PlaylistView(playlist: item)
        case "MusicArtist": ArtistView(artist: item)
        case "Season" where item.seriesId != nil:
            Loader { try await $0.item(item.seriesId!) } content: { TitleView(item: $0, season: item.id) }
        default:
            Loader([AnyHashable(app.refreshToken), AnyHashable(app.collectionsVersion)]) { try await $0.item(item.id) } content: { TitleView(item: $0, season: nil) }
        }
    }
}

/// Film, seriál, díl, kniha, kolekce…
struct TitleView: View {
    @Environment(AppModel.self) private var app
    let item: Item
    let season: String?
    @LocalState private var bookBusy = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 28) {
                header
                if item.type == "Series" { SeasonsView(series: item, initial: season) }
                if item.type == "BoxSet" { CollectionContent(collection: item) }
                people
                if ["Movie", "Series"].contains(item.type) { related("Podobné") { try await $0.similar(item.id) } }
                technical
            }.padding(.bottom, 30)
        }
        .navigationTitle(item.type == "Episode" ? item.seriesName ?? item.title : item.title)
    }

    private func related(_ title: LocalizedStringKey, _ load: @escaping (JellyfinClient) async throws -> [Item]) -> some View {
        Loader(item.id, load: load) { Shelf(title: title, items: $0) }
    }

    private var header: some View {
        HStack(alignment: .bottom, spacing: 24) {
            let shape = CardShape.of(item)
            Color.clear.aspectRatio(shape.ratio, contentMode: .fit).frame(width: shape == .wide ? 300 : 190)
                .overlay { RemoteImage(url: app.client?.poster(item, width: 600, wide: shape == .wide), symbol: item.symbol) }
                .clipShape(.rect(cornerRadius: 10)).shadow(radius: 12, y: 4)
            VStack(alignment: .leading, spacing: 10) {
                if item.type == "Episode", let s = item.seriesName {
                    Button(s) { app.run { c in app.path.append(.item(try await c.item(item.seriesId ?? ""))) } }.buttonStyle(.link).font(.title3)
                }
                Text(item.title).font(.largeTitle.bold()).textSelection(.enabled)
                Text(facts).foregroundStyle(.secondary)
                actions
                if let o = item.overview { Text(o).lineSpacing(2).frame(maxWidth: 680, alignment: .leading).textSelection(.enabled) }
                if let g = item.genres, !g.isEmpty {
                    HStack { ForEach(g.prefix(5), id: \.self) { x in Button(x) { app.path.append(.genre(x, type: item.type == "Movie" ? "Movie" : "Series")) }.controlSize(.small) } }
                }
            }
            Spacer(minLength: 0)
        }
        .padding(24).padding(.top, app.client?.backdrop(item, width: 1) == nil ? 0 : 150)
        .background(alignment: .top) {
            if let u = app.client?.backdrop(item, width: 1920) {
                Color.clear.overlay { RemoteImage(url: u, symbol: "") }.clipped()
                    .mask { LinearGradient(stops: [.init(color: .black, location: 0), .init(color: .black.opacity(0.75), location: 0.25), .init(color: .black.opacity(0.12), location: 0.7), .init(color: .clear, location: 1)], startPoint: .top, endPoint: .bottom) }
            }
        }
    }

    private var facts: String {
        var p: [String] = []
        if let e = item.episodeCode { p.append(e) }
        if let y = item.productionYear { p.append(String(y)) }
        if let s = item.seconds, item.type != "Series" { p.append(runtime(s)) }
        if let r = item.officialRating { p.append(r) }
        if let r = item.communityRating { p.append("★ " + r.formatted(.number.precision(.fractionLength(1)).locale(.current))) }
        return p.joined(separator: "  ·  ")
    }

    private var actions: some View {
        let d = app.data(item), at = d?.playbackPositionTicks ?? 0
        return HStack(spacing: 10) {
            if item.isBook {
                Button { openBook() } label: { Label(bookBusy ? "Stahuji…" : "Otevřít knihu", systemImage: "book") }.buttonStyle(.borderedProminent).disabled(bookBusy)
            } else if at > 0 {
                Button { app.play(item) } label: { Label("Pokračovat od \(clock(Double(at) / ticksPerSecond))", systemImage: "play.fill") }.buttonStyle(.borderedProminent)
                Button("Od začátku") { app.play(item, resume: false) }
            } else {
                Button { app.play(item) } label: { Label("Přehrát", systemImage: "play.fill") }.buttonStyle(.borderedProminent)
            }
            if item.type != "BoxSet", !item.isBook {
                Button { app.togglePlayed(item) } label: { Image(systemName: d?.played == true ? "checkmark.circle.fill" : "checkmark.circle") }
                    .tip(d?.played == true ? "Označit jako nezhlédnuté" : "Označit jako zhlédnuté")
            }
            Button { app.toggleFavorite(item) } label: { Image(systemName: d?.isFavorite == true ? "heart.fill" : "heart") }
                .tip(d?.isFavorite == true ? "Odebrat z oblíbených" : "Přidat k oblíbeným")
            if app.canManageCollections, item.fitsCollection {
                Button { app.collecting = CollectionRequest(items: [item]) } label: { Image(systemName: "rectangle.stack.badge.plus") }.tip("Přidat do kolekce…")
            }
            if app.canDownload, item.isDownloadable || ["Series", "BoxSet"].contains(item.type) {
                if app.downloads.has(item.id) {
                    Button { app.selection = .downloads } label: { Image(systemName: app.downloads.isDone(item.id) ? "arrow.down.circle.fill" : "arrow.down.circle.dotted") }.tip("Zobrazit stažené")
                } else { Button { app.download([item]) } label: { Image(systemName: "arrow.down.circle") }.tip("Stáhnout") }
            }
            if item.type == "BoxSet" { EditMenu(item: item, canRename: false, canDelete: app.canManageCollections && item.isDeletableCollection) }
        }.controlSize(.large)
    }

    @ViewBuilder private var people: some View {
        if let p = item.people, !p.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                Text("Obsazení a tvůrci").font(.title2.bold()).padding(.horizontal, 24)
                ScrollView(.horizontal) {
                    LazyHStack(alignment: .top, spacing: 14) {
                        ForEach(Array(p.prefix(30).enumerated()), id: \.offset) { _, x in
                            Button { if let id = x.id { app.path.append(.person(id: id, name: x.name ?? "")) } } label: {
                                VStack(spacing: 5) {
                                    RemoteImage(url: x.primaryImageTag.flatMap { t in x.id.flatMap { app.client?.image($0, "Primary", tag: t, width: 200) } }, symbol: "person.fill")
                                        .frame(width: 84, height: 84).clipShape(.circle)
                                    Text(x.name ?? "").font(.callout).lineLimit(1)
                                    Text(x.role ?? "").font(.caption).foregroundStyle(.secondary).lineLimit(1)
                                }.frame(width: 104).contentShape(.rect)
                            }.buttonStyle(.plain)
                        }
                    }.padding(.horizontal, 24)
                }.scrollIndicators(.never)
            }
        }
    }

    @ViewBuilder private var technical: some View {
        if let s = item.mediaSources?.first, let m = s.mediaStreams, !m.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                Text("Soubor").font(.title2.bold())
                row("Obraz", m.filter { $0.type == "Video" })
                row("Zvuk", m.filter { $0.type == "Audio" })
                row("Titulky", m.filter { $0.type == "Subtitle" })
                Text([s.container?.uppercased(), s.size.map { ByteCountFormatter.string(fromByteCount: $0, countStyle: .file) }].compactMap { $0 }.joined(separator: " · ")).foregroundStyle(.secondary)
            }.padding(.horizontal, 24)
        }
    }
    @ViewBuilder private func row(_ t: LocalizedStringKey, _ s: [MediaStream]) -> some View {
        if !s.isEmpty {
            HStack(alignment: .top) {
                Text(t).foregroundStyle(.secondary).frame(width: 64, alignment: .leading)
                Text(s.map { $0.displayTitle ?? $0.codec ?? "?" }.joined(separator: ", ")).textSelection(.enabled)
            }
        }
    }

    /// Knihu stáhne do dočasné složky a otevře ve výchozí čtečce (Knihy, Náhled…).
    private func openBook() {
        guard let c = app.client else { return }
        bookBusy = true
        Task {
            defer { bookBusy = false }
            do {
                let data = try await c.raw("GET", "/Items/\(item.id)/Download")
                let ext = item.path.map { ($0.replacingOccurrences(of: "\\", with: "/") as NSString).pathExtension } ?? item.container ?? "epub"
                let safe = item.title.components(separatedBy: CharacterSet(charactersIn: "/:\\")).joined(separator: "-")
                let dir = FileManager.default.temporaryDirectory.appendingPathComponent("Corefin-knihy", isDirectory: true)
                try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                // Přípona přichází ze serveru; otevřít se smí jen dokument, ne spustitelný soubor.
                guard ["epub", "pdf", "cbz", "cbr", "cb7", "cbt", "mobi", "azw", "azw3", "fb2", "txt"].contains(ext.lowercased()) else {
                    app.alert = String(localized: "Formát knihy „\(ext)“ aplikace neotevírá.")
                    return
                }
                let f = dir.appendingPathComponent(safe).appendingPathExtension(ext.lowercased())
                try data.write(to: f)
                if !NSWorkspace.shared.open(f) { NSWorkspace.shared.activateFileViewerSelecting([f]) }
            } catch { app.alert = error.localizedDescription }
        }
    }
}

struct SeasonsView: View {
    @Environment(AppModel.self) private var app
    let series: Item
    let initial: String?
    @LocalState private var selected: String?

    var body: some View {
        Loader(series.id) { try await $0.seasons(series.id) } content: { seasons in
            let current = selected ?? initial ?? (seasons.first { ($0.indexNumber ?? 0) > 0 && app.data($0)?.played != true } ?? seasons.first)?.id
            VStack(alignment: .leading, spacing: 12) {
                Picker("Řada", selection: Binding { current } set: { selected = $0 }) { ForEach(seasons) { Text($0.title).tag(Optional($0.id)) } }
                    .frame(maxWidth: 260).padding(.horizontal, 24)
                if let current {
                    Loader([AnyHashable(current), AnyHashable(app.refreshToken)]) { try await $0.episodes(series.id, seasonId: current) } content: { eps in
                        LazyVStack(spacing: 4) { ForEach(eps) { EpisodeRow(item: $0) } }.padding(.horizontal, 16)
                    }
                }
            }
        }
    }
}

struct EpisodeRow: View {
    @Environment(AppModel.self) private var app
    let item: Item
    @LocalState private var hover = false
    var body: some View {
        let d = app.data(item)
        HStack(alignment: .top, spacing: 14) {
            Button { app.play(item) } label: {
                RemoteImage(url: app.client?.poster(item, width: 400, wide: true), symbol: "tv").frame(width: 176, height: 99)
                    .overlay { if hover { Image(systemName: "play.circle.fill").font(.system(size: 36)).symbolRenderingMode(.palette).foregroundStyle(.white, .black.opacity(0.6)) } }
                    .overlay(alignment: .bottom) { if let p = d?.playedPercentage, p > 0 { ProgressView(value: p, total: 100).padding(.horizontal, 6).padding(.bottom, 3) } }
                    .clipShape(.rect(cornerRadius: 7))
            }.buttonStyle(.plain).accessibilityLabel("Přehrát \(item.title)")
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text([item.indexNumber.map { "\($0)." }, item.name].compactMap { $0 }.joined(separator: " ")).font(.headline)
                    if d?.played == true { Image(systemName: "checkmark").foregroundStyle(.secondary).font(.caption.bold()) }
                    Spacer()
                    if let s = item.seconds { Text(runtime(s)).foregroundStyle(.secondary) }
                }
                Text(item.overview ?? "").foregroundStyle(.secondary).lineLimit(3)
            }.padding(.top, 4)
        }
        .padding(8).background(hover ? AnyShapeStyle(.quaternary.opacity(0.5)) : AnyShapeStyle(.clear), in: .rect(cornerRadius: 10))
        .contentShape(.rect).onHover { hover = $0 }
        .onTapGesture { app.path.append(.item(item)) }
        .contextMenu { ItemMenu(item: item) }
    }
}

struct AlbumView: View {
    @Environment(AppModel.self) private var app
    @Environment(Player.self) private var player
    let item: Item
    var body: some View {
        Loader(item.id) { c in
            return try await c.items(["parentId": item.id, "sortBy": "ParentIndexNumber,IndexNumber,SortName"]).items
        } content: { tracks in
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    HStack(alignment: .bottom, spacing: 22) {
                        RemoteImage(url: app.client?.poster(item, width: 500), symbol: item.symbol).frame(width: 200, height: 200).clipShape(.rect(cornerRadius: 10)).shadow(radius: 10, y: 4)
                        VStack(alignment: .leading, spacing: 8) {
                            Text(item.title).font(.largeTitle.bold())
                            if let a = item.albumArtists?.first, let id = a.id {
                                Button(a.name ?? "") { app.run { c in app.path.append(.item(try await c.item(id))) } }.buttonStyle(.link).font(.title3)
                            }
                            Text([item.productionYear.map(String.init), String(localized: "skladeb: \(tracks.count)"), runtime(tracks.compactMap(\.seconds).reduce(0, +))].compactMap { $0 }.joined(separator: "  ·  ")).foregroundStyle(.secondary)
                            HStack {
                                Button { player.play(tracks) } label: { Label("Přehrát", systemImage: "play.fill") }.buttonStyle(.borderedProminent)
                                Button { player.play(tracks.shuffled()) } label: { Label("Zamíchat", systemImage: "shuffle") }
                                Button { app.toggleFavorite(item) } label: { Image(systemName: app.data(item)?.isFavorite == true ? "heart.fill" : "heart") }.tip("Oblíbené")
                                Button { app.collecting = CollectionRequest(items: [item], playlist: true) } label: { Image(systemName: "text.badge.plus") }.tip("Přidat do playlistu…")
                                if app.canDownload { Button { app.download([item]) } label: { Image(systemName: "arrow.down.circle") }.tip("Stáhnout") }
                            }.controlSize(.large).disabled(tracks.isEmpty)
                        }
                    }
                    LazyVStack(spacing: 0) {
                        ForEach(Array(tracks.enumerated()), id: \.offset) { n, t in
                            TrackRow(item: t, number: t.indexNumber ?? n + 1) { player.play(tracks, at: n) }
                            Divider()
                        }
                    }
                }.padding(24)
            }
        }.navigationTitle(item.title)
    }
}

struct ArtistView: View {
    @Environment(AppModel.self) private var app
    let artist: Item
    var body: some View {
        Loader(artist.id) { c in
            async let a = c.items(["albumArtistIds": artist.id, "recursive": "true", "includeItemTypes": "MusicAlbum", "sortBy": "ProductionYear", "sortOrder": "Descending"])
            async let t = c.items(["artistIds": artist.id, "recursive": "true", "includeItemTypes": "Audio", "sortBy": "PlayCount,SortName", "sortOrder": "Descending,Ascending", "limit": "15"])
            return (try await a.items, try await t.items)
        } content: { albums, songs in
            ScrollView {
                VStack(alignment: .leading, spacing: 26) {
                    HStack(spacing: 20) {
                        RemoteImage(url: app.client?.poster(artist, width: 400), symbol: "person.fill").frame(width: 150, height: 150).clipShape(.circle)
                        VStack(alignment: .leading, spacing: 10) {
                            Text(artist.title).font(.largeTitle.bold())
                            HStack {
                                Button { app.play(artist) } label: { Label("Přehrát", systemImage: "play.fill") }.buttonStyle(.borderedProminent)
                                Button { app.shuffle(artist) } label: { Label("Zamíchat", systemImage: "shuffle") }
                            }.controlSize(.large)
                        }
                    }.padding(.horizontal, 24)
                    Shelf(title: "Alba", items: albums)
                    if !songs.isEmpty {
                        VStack(alignment: .leading) {
                            Text("Skladby").font(.title2.bold())
                            ForEach(Array(songs.enumerated()), id: \.element.id) { n, s in TrackRow(item: s, number: n + 1) { app.player.play(songs, at: n) } }
                        }.padding(.horizontal, 24)
                    }
                }.padding(.vertical, 24)
            }
        }.navigationTitle(artist.title)
    }
}
