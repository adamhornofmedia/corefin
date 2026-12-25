import JellyfinCore
import SwiftUI

struct LibraryView: View {
    @Environment(AppModel.self) private var app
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
        case "boxsets":
            ItemGrid(title: library.title, query: ["parentId": id], version: app.collectionsVersion)
                .toolbar {
                    if app.canManageCollections {
                        ToolbarItem { Button { app.collecting = CollectionRequest() } label: { Label("Nová kolekce", systemImage: "plus") } }
                    }
                }
        case "playlists":
            ItemGrid(title: library.title, query: ["parentId": id], version: app.collectionsVersion)
                .toolbar { ToolbarItem { Button { app.collecting = CollectionRequest(playlist: true) } label: { Label("Nový playlist", systemImage: "plus") } } }
        // Fotky i smíšené knihovny se procházejí po složkách.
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
    /// Změna hodnoty načte mřížku znovu.
    var version = 0
    @LocalState private var items: [Item] = []
    @LocalState private var total: Int?
    @LocalState private var error: String?
    @LocalState private var loadingMore = false
    @LocalState private var photo: Item?
    @AppStorage("sort") private var sort = "SortName"
    @AppStorage("descending") private var descending = false
    @LocalState private var filter = LibraryFilter()
    @LocalState private var showFilter = false
    @LocalState private var selecting = false
    @LocalState private var picked = Set<String>()
    /// Kde na serveru pokračovat. S filtrem HDR se část položek zahodí až tady.
    @LocalState private var offset = 0
    @LocalState private var finished = false

    private var types: String { (query["includeItemTypes"] ?? "") ?? "" }
    private var filterable: Bool { query["parentId"] != nil && query["recursive"] != nil && !artists && ["Movie", "Series", "MusicAlbum", "MusicVideo"].contains(types) }

    private var key: String { "\(sort)|\(descending)|\(filter)|\(version)" }

    var body: some View {
        Group {
            if songs, !items.isEmpty {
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
                            }
                            .allowsHitTesting(!selecting).accessibilityHidden(selecting)
                            .overlay { if selecting { pickOverlay(i) } }
                            .onAppear { more(i) }
                        }
                    }.padding(24)
                }
                .safeAreaInset(edge: .bottom) { if selecting { SelectionBar(items: items.filter { picked.contains($0.id) }, selectAll: selectAll) { selecting = false; picked = [] } } }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        // Mřížka zůstává i prázdná. Kdyby zmizela, macOS přestaví lištu a zavře otevřený filtr.
        .overlay { if items.isEmpty { emptyState } }
        .navigationTitle(title)
        .navigationSubtitle(total.map { "\($0)" } ?? "")
        .toolbar {
            if !songs, !artists {
                ToolbarItem { Button { selecting.toggle(); picked = [] } label: { Label(selecting ? "Ukončit výběr" : "Vybrat víc položek", systemImage: selecting ? "checkmark.circle.fill" : "checkmark.circle") }.disabled(items.isEmpty && !selecting) }
            }
            if filterable, let p = query["parentId"] ?? nil {
                ToolbarItem {
                    Button { showFilter.toggle() } label: { Label("Filtr", systemImage: filter.isActive ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle") }
                        .popover(isPresented: $showFilter) { FilterView(filter: $filter, parentId: p, types: types) }
                }
            }
            if sortable { ToolbarItem { sortMenu } }
        }
        .task(id: key) { await load(reset: true) }
        .sheet(item: $photo) { p in PhotoViewer(photos: items.filter(\.isPhoto), current: p) }
    }

    @ViewBuilder private var emptyState: some View {
        if let error {
            ContentUnavailableView { Label("Nepodařilo se načíst", systemImage: "wifi.exclamationmark") } description: { Text(error) }
                actions: { Button("Zkusit znovu") { Task { await load(reset: true) } } }
        } else if total != nil {
            if filter.isActive { ContentUnavailableView { Label("Nic neodpovídá filtru", systemImage: "line.3.horizontal.decrease.circle") } actions: { Button("Zrušit filtr") { filter = LibraryFilter() } } }
            else { ContentUnavailableView("Nic tu není", systemImage: "tray") }
        }
        else { ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity) }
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
            Toggle("Jen nezhlédnuté", isOn: $filter.unplayed)
        } label: { Label("Řazení", systemImage: "arrow.up.arrow.down") }
    }

    private func more(_ i: Item) {
        guard i.id == items.last?.id, !finished, !loadingMore else { return }
        Task { await load(reset: false) }
    }

    private func pickOverlay(_ i: Item) -> some View {
        let on = picked.contains(i.id)
        return Button { if on { picked.remove(i.id) } else { picked.insert(i.id) } } label: {
            RoundedRectangle(cornerRadius: 10).strokeBorder(on ? Color.accentColor : .clear, lineWidth: 3)
                .background(on ? Color.accentColor.opacity(0.15) : .clear, in: .rect(cornerRadius: 10))
                .overlay(alignment: .topLeading) {
                    Image(systemName: on ? "checkmark.circle.fill" : "circle").font(.title2).symbolRenderingMode(.palette)
                        .foregroundStyle(.white, on ? Color.accentColor : .black.opacity(0.35)).shadow(radius: 2).padding(8)
                }.padding(-5).contentShape(.rect)
        }.buttonStyle(.plain).accessibilityLabel(i.cardTitle).accessibilityAddTraits(on ? .isSelected : [])
    }
    /// Vybere celou knihovnu, i to, co se ještě nenačetlo.
    private func selectAll() {
        Task {
            while !finished, error == nil { if loadingMore { try? await Task.sleep(for: .milliseconds(100)) } else { await load(reset: false) } }
            picked = Set(items.map(\.id))
        }
    }

    private func load(reset: Bool) async {
        guard let c = app.client else { return }
        loadingMore = true
        defer { loadingMore = false }
        let start = reset ? 0 : offset
        do {
            let r: ItemsResult<Item>
            if artists { r = try await c.artists(parentId: (query["parentId"] ?? "") ?? "", start: start, limit: 100) } else {
                var q = query
                q["startIndex"] = "\(start)"; q["limit"] = "100"
                q["sortBy"] = (q["recursive"] == nil ? "IsFolder," : "") + (sortable ? sort : "PremiereDate")
                q["sortOrder"] = sortable && !descending ? "Ascending" : "Descending"
                if q["recursive"] == nil { q["sortOrder"] = "Descending," + (descending ? "Descending" : "Ascending") }
                filter.apply(to: &q)
                r = try await c.items(q)
            }
            if Task.isCancelled { return }
            let known = reset ? [] : Set(items.map(\.id))
            let news = r.items.filter { !known.contains($0.id) }, fresh = filter.hdr ? news.filter(\.isHDR) : news
            items = reset ? fresh : items + fresh
            offset = start + r.items.count
            // Náhodné pořadí se na serveru losuje znovu, bez nových položek by se načítalo donekonečna.
            finished = news.isEmpty || offset >= (r.totalRecordCount ?? offset)
            total = finished || filter.hdr ? items.count : r.totalRecordCount
            picked.formIntersection(items.map(\.id))
            // Celá dávka mohla být bez HDR a na konec seznamu by se nikdy nedojelo.
            if filter.hdr, !finished, fresh.count < 20 { await load(reset: false) }
            error = nil
        } catch { if !Task.isCancelled { self.error = error.localizedDescription } }
    }
}

struct TrackRow: View {
    @Environment(AppModel.self) private var app
    @Environment(Player.self) private var player
    let item: Item
    let number: Int?
    /// Úpravy, když je řádek v playlistu.
    struct Edit { var remove: () -> Void; var up: (() -> Void)?; var down: (() -> Void)? }
    var edit: Edit?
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
        .contextMenu {
            Button("Přehrát odtud", action: play)
            Button("Přehrát jako další") { app.player.enqueueNext([item]) }
            Button("Přidat do fronty") { app.enqueue(item) }
            Divider()
            if let edit {
                Button("Posunout nahoru") { edit.up?() }.disabled(edit.up == nil)
                Button("Posunout dolů") { edit.down?() }.disabled(edit.down == nil)
                Button("Odebrat z playlistu", action: edit.remove)
                Divider()
            }
            Button(app.data(item)?.isFavorite == true ? "Odebrat z oblíbených" : "Přidat k oblíbeným") { app.toggleFavorite(item) }
            if item.fitsPlaylist { Button("Přidat do playlistu…") { app.collecting = CollectionRequest(items: [item], playlist: true) } }
            if app.canDownload, item.isDownloadable {
                if app.downloads.has(item.id) { Button("Smazat z Macu") { app.downloads.remove([item.id]) } } else { Button("Stáhnout") { app.download([item]) } }
            }
        }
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
