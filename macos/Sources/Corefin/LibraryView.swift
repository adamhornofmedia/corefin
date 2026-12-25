import JellyfinCore
import SwiftUI

struct LibraryView: View {
    let library: Item
    @LocalState private var tab = "Alba"
    @LocalState private var bookTab = "Knihy"

    var body: some View {
        let id = library.id
        switch library.collectionType {
        case "movies": ItemGrid(title: library.title, query: ["parentId": id, "recursive": "true", "includeItemTypes": "Movie"])
        case "tvshows": ItemGrid(title: library.title, query: ["parentId": id, "recursive": "true", "includeItemTypes": "Series"])
        case "musicvideos": ItemGrid(title: library.title, query: ["parentId": id, "recursive": "true", "includeItemTypes": "MusicVideo"])
        case "music":
            VStack(spacing: 0) {
                Picker("", selection: $tab) { Text("Alba").tag("Alba"); Text("Umělci").tag("Umělci"); Text("Skladby").tag("Skladby") }
                    .pickerStyle(.segmented).labelsHidden().frame(width: 280).padding(.vertical, 10)
                switch tab {
                case "Umělci": ItemGrid(title: library.title, query: ["parentId": id], sortable: false, artists: true).id(tab)
                case "Skladby": ItemGrid(title: library.title, query: ["parentId": id, "recursive": "true", "includeItemTypes": "Audio"], songs: true).id(tab)
                default: ItemGrid(title: library.title, query: ["parentId": id, "recursive": "true", "includeItemTypes": "MusicAlbum"]).id(tab)
                }
            }
        case "books":
            VStack(spacing: 0) {
                Picker("", selection: $bookTab) { Text("Knihy").tag("Knihy"); Text("Podle složek").tag("Podle složek") }
                    .pickerStyle(.segmented).labelsHidden().frame(width: 240).padding(.vertical, 10)
                if bookTab == "Knihy" {
                    ItemGrid(title: library.title, query: ["parentId": id, "recursive": "true", "includeItemTypes": "Book,AudioBook", "fields": "PrimaryImageAspectRatio,People,Path"],
                             subtitle: { $0.author(library: library.title) }).id(bookTab)
                } else { ItemGrid(title: library.title, query: ["parentId": id]).id(bookTab) }
            }
        // Fotky, kolekce, playlisty i smíšené knihovny se procházejí po složkách.
        default: ItemGrid(title: library.title, query: ["parentId": id])
        }
    }
}

struct ItemGrid: View {
    @Environment(AppModel.self) private var app
    let title: String
    let query: Query
    var sortable = true
    var artists = false
    var songs = false
    var subtitle: ((Item) -> String?)?
    @LocalState private var items: [Item] = []
    @LocalState private var total: Int?
    @LocalState private var error: String?
    @LocalState private var loadingMore = false
    @LocalState private var photo: Item?
    @AppStorage("sort") private var sort = "SortName"
    @AppStorage("descending") private var descending = false
    @LocalState private var unplayedOnly = false

    private var key: String { "\(sort)|\(descending)|\(unplayedOnly)" }

    var body: some View {
        Group {
            if items.isEmpty {
                if let error {
                    ContentUnavailableView { Label("Nepodařilo se načíst", systemImage: "wifi.exclamationmark") } description: { Text(error) }
                        actions: { Button("Zkusit znovu") { Task { await load(reset: true) } } }
                } else if total != nil { ContentUnavailableView("Nic tu není", systemImage: "tray") }
                else { ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity) }
            } else if songs {
                List {
                    ForEach(Array(items.enumerated()), id: \.element.id) { n, i in
                        TrackRow(item: i, number: nil) { app.player.play(items, at: n) }.onAppear { more(i) }
                    }
                }
            } else {
                ScrollView {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: shape.width, maximum: shape.width * 1.5), spacing: 18, alignment: .top)], spacing: 22) {
                        ForEach(items) { i in
                            Group {
                                if i.isPhoto { photoCard(i) } else { Card(item: i, shape: shape, fixed: false, subtitle: subtitle?(i)) }
                            }.onAppear { more(i) }
                        }
                    }.padding(24)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .navigationTitle(title)
        .navigationSubtitle(total.map { "\($0)" } ?? "")
        .toolbar { if sortable { ToolbarItem { sortMenu } } }
        .task(id: key) { await load(reset: true) }
        .sheet(item: $photo) { p in PhotoViewer(photos: items.filter(\.isPhoto), current: p) }
    }

    private var shape: CardShape {
        // Celá mřížka má jeden tvar, jinak by řady poskakovaly.
        let s = items.prefix(20).map(CardShape.of)
        return Set(s).count == 1 ? s[0] : s.contains(.wide) ? .wide : s.first ?? .poster
    }

    private func photoCard(_ i: Item) -> some View {
        Button { photo = i } label: {
            Color.clear.aspectRatio(shape.ratio, contentMode: .fit)
                .overlay { RemoteImage(url: app.client?.poster(i, width: 560), symbol: "photo") }
                .clipShape(.rect(cornerRadius: 8)).contentShape(.rect)
        }.buttonStyle(.plain).accessibilityLabel(i.title).contextMenu { ItemMenu(item: i) }
    }

    private var sortMenu: some View {
        Menu {
            Picker("Řadit podle", selection: $sort) {
                Text("Název").tag("SortName"); Text("Přidáno").tag("DateCreated"); Text("Rok vydání").tag("PremiereDate")
                Text("Hodnocení").tag("CommunityRating"); Text("Naposledy přehráno").tag("DatePlayed"); Text("Náhodně").tag("Random")
            }.pickerStyle(.inline)
            Toggle("Sestupně", isOn: $descending)
            Toggle("Jen nezhlédnuté", isOn: $unplayedOnly)
        } label: { Label("Řazení", systemImage: "arrow.up.arrow.down") }
    }

    private func more(_ i: Item) {
        guard i.id == items.last?.id, let total, items.count < total, !loadingMore else { return }
        Task { await load(reset: false) }
    }

    private func load(reset: Bool) async {
        guard let c = app.client else { return }
        loadingMore = true
        defer { loadingMore = false }
        let start = reset ? 0 : items.count
        do {
            let r: ItemsResult<Item>
            if artists { r = try await c.artists(parentId: (query["parentId"] ?? "") ?? "", start: start, limit: 100) } else {
                var q = query
                q["startIndex"] = "\(start)"; q["limit"] = "100"
                q["sortBy"] = (q["recursive"] == nil ? "IsFolder," : "") + (sortable ? sort : "PremiereDate")
                q["sortOrder"] = sortable && !descending ? "Ascending" : "Descending"
                if q["recursive"] == nil { q["sortOrder"] = "Descending," + (descending ? "Descending" : "Ascending") }
                if unplayedOnly { q["filters"] = "IsUnplayed" }
                r = try await c.items(q)
            }
            if Task.isCancelled { return }
            let known = reset ? [] : Set(items.map(\.id))
            let fresh = r.items.filter { !known.contains($0.id) }
            items = reset ? r.items : items + fresh
            // Náhodné pořadí se na serveru losuje znovu, bez nových položek by se načítalo donekonečna.
            total = fresh.isEmpty && !reset ? items.count : (r.totalRecordCount ?? items.count)
            error = nil
        } catch { if !Task.isCancelled { self.error = error.localizedDescription } }
    }
}

struct TrackRow: View {
    @Environment(AppModel.self) private var app
    @Environment(Player.self) private var player
    let item: Item
    let number: Int?
    let play: () -> Void
    var body: some View {
        let on = player.current?.id == item.id
        HStack(spacing: 12) {
            Group { if on { Image(systemName: "speaker.wave.2.fill").foregroundStyle(.tint) } else if let number { Text("\(number)").foregroundStyle(.secondary) } }
                .monospacedDigit().frame(width: number == nil && !on ? 0 : 26, alignment: .trailing)
            VStack(alignment: .leading) {
                Text(item.title).fontWeight(on ? .semibold : .regular).lineLimit(1)
                if let a = item.artists?.joined(separator: ", "), !a.isEmpty { Text(a).font(.caption).foregroundStyle(.secondary).lineLimit(1) }
            }
            Spacer()
            if app.data(item)?.isFavorite == true { Image(systemName: "heart.fill").foregroundStyle(.secondary).font(.caption) }
            if let s = item.seconds { Text(clock(s)).monospacedDigit().foregroundStyle(.secondary) }
        }
        .padding(.vertical, 4).contentShape(.rect)
        .onTapGesture(count: 2, perform: play)
        .accessibilityAction(.default, play)
        .contextMenu { Button("Přehrát odtud", action: play); Button("Přidat do fronty") { app.enqueue(item) }; Divider(); Button("Oblíbené") { app.toggleFavorite(item) } }
    }
}

struct PhotoViewer: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    let photos: [Item]
    @LocalState var current: Item
    var body: some View {
        RemoteImage(url: app.client?.image(current.id, "Primary", tag: current.imageTags?["Primary"], width: 3000), symbol: "photo", fit: true)
            .frame(minWidth: 800, idealWidth: 1200, minHeight: 520, idealHeight: 800).background(.black)
            .overlay(alignment: .bottom) {
                HStack(spacing: 18) {
                    Button { move(-1) } label: { Image(systemName: "chevron.left") }.keyboardShortcut(.leftArrow, modifiers: []).tip("Předchozí")
                    Text(current.title).lineLimit(1)
                    Button { move(1) } label: { Image(systemName: "chevron.right") }.keyboardShortcut(.rightArrow, modifiers: []).tip("Další")
                    Button("Zavřít") { dismiss() }.keyboardShortcut(.cancelAction)
                }.padding(10).background(.regularMaterial, in: .capsule).padding(16)
            }
    }
    private func move(_ d: Int) {
        guard let i = photos.firstIndex(where: { $0.id == current.id }), !photos.isEmpty else { return }
        current = photos[(i + d + photos.count) % photos.count]
    }
}
