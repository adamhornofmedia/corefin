import ImageIO
import JellyfinCore
import SwiftUI
import UniformTypeIdentifiers

/// Co se má přidat do kolekce nebo playlistu; bez položek jen založí prázdný.
struct CollectionRequest: Identifiable {
    let id = UUID()
    var items: [Item] = []
    var playlist = false
}

private struct OpenCollectionKey: EnvironmentKey { static let defaultValue: Item? = nil }
extension EnvironmentValues {
    /// Kolekce, ve které se karta zobrazuje. Nabídka karty podle ní nabídne odebrání.
    var openCollection: Item? {
        get { self[OpenCollectionKey.self] }
        set { self[OpenCollectionKey.self] = newValue }
    }
}

struct CollectionContent: View {
    @Environment(AppModel.self) private var app
    let collection: Item
    var body: some View {
        Loader([AnyHashable(collection.id), AnyHashable(app.collectionsVersion)]) {
            try await $0.items(["parentId": collection.id, "sortBy": "PremiereDate"]).items
        } content: { items in
            if items.isEmpty {
                ContentUnavailableView("Kolekce je prázdná", systemImage: "square.stack",
                                       description: Text("Klikni pravým tlačítkem na film nebo seriál a vyber „Přidat do kolekce…“."))
                    .frame(maxWidth: .infinity)
            } else { Shelf(title: "V kolekci", items: items) }
        }
        .environment(\.openCollection, collection)
    }
}

/// Přidání do existující kolekce nebo playlistu, případně založení nového.
struct CollectionSheet: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    let request: CollectionRequest
    @LocalState private var name = ""
    @LocalState private var busy = false
    @LocalState private var error: String?
    @FocusState private var focused: Bool

    private var trimmed: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var heading: LocalizedStringKey {
        let n = request.items.count
        if n == 0 { return request.playlist ? "Nový playlist" : "Nová kolekce" }
        if n == 1 { return request.playlist ? "Přidat „\(request.items[0].title)“ do playlistu" : "Přidat „\(request.items[0].title)“ do kolekce" }
        return request.playlist ? "Přidat do playlistu (\(n))" : "Přidat do kolekce (\(n))"
    }

    var body: some View {
        let playlist = request.playlist, ids = request.items.map(\.id)
        VStack(alignment: .leading, spacing: 14) {
            Text(heading).font(.headline).lineLimit(2)
            if !ids.isEmpty {
                Loader { playlist ? try await $0.playlists() : try await $0.collections() } content: { all in
                    if all.isEmpty {
                        Text(playlist ? "Zatím tu žádný playlist není. Založ první." : "Zatím tu žádná kolekce není. Založ první.").foregroundStyle(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity)
                    } else {
                        List(all) { c in
                            Button { save { playlist ? try await $0.addToPlaylist(c.id, ids: ids) : try await $0.setInCollection(c.id, ids: ids, true) } } label: {
                                HStack(spacing: 10) {
                                    RemoteImage(url: app.client?.poster(c, width: 100), symbol: playlist ? "music.note.list" : "square.stack").frame(width: 28, height: playlist ? 28 : 42).clipShape(.rect(cornerRadius: 4))
                                    Text(c.title).lineLimit(1)
                                    Spacer()
                                    if let n = c.childCount { Text("\(n)").foregroundStyle(.secondary).monospacedDigit() }
                                }.contentShape(.rect)
                            }.buttonStyle(.plain)
                        }
                    }
                }
                .frame(height: 260)
            }
            HStack {
                TextField(playlist ? "Název nového playlistu" : "Název nové kolekce", text: $name).textFieldStyle(.roundedBorder).focused($focused).onSubmit(create)
                Button("Vytvořit", action: create).disabled(trimmed.isEmpty)
            }
            if let error { Text(error).foregroundStyle(.red).font(.callout).fixedSize(horizontal: false, vertical: true) }
            HStack {
                if busy { ProgressView().controlSize(.small) }
                Spacer()
                Button("Zrušit") { dismiss() }.keyboardShortcut(.cancelAction)
            }
        }
        .padding(20).frame(width: 420).disabled(busy)
        .onAppear { focused = true }
    }

    private func create() {
        guard !trimmed.isEmpty, !busy else { return }
        let ids = request.items.map(\.id), playlist = request.playlist
        save { _ = playlist ? try await $0.createPlaylist(trimmed, ids: ids) : try await $0.createCollection(trimmed, ids: ids) }
    }

    private func save(_ f: @escaping (JellyfinClient) async throws -> Void) {
        guard let c = app.client else { return }
        busy = true; error = nil
        Task {
            defer { busy = false }
            do {
                try await f(c)
                await app.collectionsChanged()
                dismiss()
            } catch { self.error = error.localizedDescription }
        }
    }
}

/// Přejmenování, obálka a smazání kolekce nebo playlistu.
struct EditMenu: View {
    @Environment(AppModel.self) private var app
    let item: Item
    /// Vlastník playlistu ho může přejmenovat i bez práv správce.
    var canRename: Bool
    var canDelete: Bool
    @LocalState private var renaming = false
    @LocalState private var name = ""
    @LocalState private var confirmDelete = false
    @LocalState private var picking = false

    private var playlist: Bool { item.type == "Playlist" }

    var body: some View {
        if canRename || app.isAdministrator || canDelete {
            Menu {
                if canRename || app.isAdministrator { Button("Přejmenovat…") { name = item.title; renaming = true } }
                if app.isAdministrator { Button("Změnit obálku…") { picking = true } }
                if canDelete { Divider(); Button(playlist ? "Smazat playlist" : "Smazat kolekci", role: .destructive) { confirmDelete = true } }
            } label: { Image(systemName: "ellipsis") }
                .menuIndicator(.hidden).fixedSize().tip("Další možnosti")
                .alert("Přejmenovat", isPresented: $renaming) {
                    TextField("Název", text: $name)
                    Button("Uložit", action: rename)
                    Button("Zrušit", role: .cancel) {}
                }
                .confirmationDialog(playlist ? "Smazat playlist „\(item.title)“?" : "Smazat kolekci „\(item.title)“?", isPresented: $confirmDelete) {
                    Button(playlist ? "Smazat playlist" : "Smazat kolekci", role: .destructive) { app.deleteCollection(item) }
                    Button("Zrušit", role: .cancel) {}
                } message: { Text(playlist ? "Skladby a videa v něm na serveru zůstanou." : "Filmy a seriály v ní na serveru zůstanou.") }
                .fileImporter(isPresented: $picking, allowedContentTypes: [.image]) { r in
                    if case .success(let u) = r { setCover(u) }
                }
        }
    }
    private func rename() {
        let n = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !n.isEmpty, n != item.title else { return }
        app.run { c in
            if playlist, canRename { try await c.renamePlaylist(item.id, to: n) } else { try await c.rename(item.id, to: n) }
            await app.collectionsChanged()
        }
    }
    private func setCover(_ u: URL) {
        app.run { c in
            guard let jpeg = await Task.detached(operation: { coverJPEG(u) }).value else { throw JellyfinError.playback(String(localized: "Tenhle obrázek nejde otevřít.")) }
            try await c.setCover(item.id, jpeg: jpeg)
            await app.collectionsChanged()
        }
    }
}

/// Zmenší obrázek na rozumnou velikost a převede ho na JPEG.
func coverJPEG(_ u: URL, side: Int = 1600) -> Data? {
    let scoped = u.startAccessingSecurityScopedResource()
    defer { if scoped { u.stopAccessingSecurityScopedResource() } }
    guard let s = CGImageSourceCreateWithURL(u as CFURL, nil),
          let i = CGImageSourceCreateThumbnailAtIndex(s, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceThumbnailMaxPixelSize: side] as CFDictionary) else { return nil }
    let out = NSMutableData()
    guard let d = CGImageDestinationCreateWithData(out, "public.jpeg" as CFString, 1, nil) else { return nil }
    CGImageDestinationAddImage(d, i, [kCGImageDestinationLossyCompressionQuality: 0.88] as CFDictionary)
    return CGImageDestinationFinalize(d) ? out as Data : nil
}

struct PlaylistView: View {
    @Environment(AppModel.self) private var app
    @Environment(Player.self) private var player
    let playlist: Item
    @LocalState private var current: Item?
    @LocalState private var items: [Item]?
    @LocalState private var canEdit = false
    @LocalState private var error: String?

    var body: some View {
        let p = current ?? playlist, all = items ?? []
        Group {
            if let error, items == nil {
                ContentUnavailableView { Label("Nepodařilo se načíst", systemImage: "wifi.exclamationmark") } description: { Text(error) }
                    actions: { Button("Zkusit znovu") { Task { await load() } } }
            } else if items == nil { ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity) }
            else {
                List {
                    header(p, all).listRowSeparator(.hidden)
                    if all.isEmpty { Text("Playlist je prázdný. Pravým tlačítkem na skladbu, album nebo video vyber „Přidat do playlistu…“.").foregroundStyle(.secondary) }
                    ForEach(rows(all)) { r in
                        let n = r.index, t = r.item
                        TrackRow(item: t, number: n + 1, edit: canEdit ? .init(remove: { remove(n) }, up: n > 0 ? { move(n, n - 1) } : nil, down: n < all.count - 1 ? { move(n, n + 1) } : nil) : nil) { player.play(all, at: n) }
                    }
                    .onMove(perform: canEdit ? { from, to in if let f = from.first { move(f, to > f ? to - 1 : to) } } : nil)
                }
            }
        }
        .navigationTitle(p.title)
        .task(id: app.collectionsVersion) { await load() }
    }

    private struct Row: Identifiable { var id: String; var index: Int; var item: Item }
    /// Stejná skladba dvakrát má na serveru stejné id, rozliší se pořadím výskytu.
    private func rows(_ all: [Item]) -> [Row] {
        var seen: [String: Int] = [:]
        return all.enumerated().map { n, i in
            let k = i.playlistItemId ?? i.id
            seen[k, default: 0] += 1
            return Row(id: "\(k)#\(seen[k]!)", index: n, item: i)
        }
    }

    private func header(_ p: Item, _ all: [Item]) -> some View {
        HStack(alignment: .bottom, spacing: 22) {
            RemoteImage(url: app.client?.poster(p, width: 500), symbol: p.symbol).frame(width: 160, height: 160).clipShape(.rect(cornerRadius: 10))
            VStack(alignment: .leading, spacing: 8) {
                Text(p.title).font(.largeTitle.bold())
                Text([String(localized: "položek: \(all.count)"), runtime(all.compactMap(\.seconds).reduce(0, +))].joined(separator: "  ·  ")).foregroundStyle(.secondary)
                HStack {
                    Button { player.play(all) } label: { Label("Přehrát", systemImage: "play.fill") }.buttonStyle(.borderedProminent).disabled(all.isEmpty)
                    Button { player.play(all.shuffled()) } label: { Label("Zamíchat", systemImage: "shuffle") }.disabled(all.isEmpty)
                    Button { app.toggleFavorite(p) } label: { Image(systemName: app.data(p)?.isFavorite == true ? "heart.fill" : "heart") }.tip("Oblíbené")
                    if app.canDownload { Button { app.download([p]) } label: { Image(systemName: "arrow.down.circle") }.tip("Stáhnout").disabled(all.isEmpty) }
                    EditMenu(item: p, canRename: canEdit, canDelete: p.canDelete == true)
                }.controlSize(.large)
            }
        }.padding(.vertical, 14)
    }

    private func load() async {
        guard let c = app.client else { return }
        do {
            async let i = c.playlistItems(playlist.id)
            async let e = c.canEditPlaylist(playlist.id)
            async let p = c.item(playlist.id)
            (items, canEdit, current) = try await (i, e, p)
            error = nil
        } catch { if !Task.isCancelled { self.error = error.localizedDescription } }
    }
    /// Změna se ukáže hned; když ji server odmítne, načte se skutečný stav.
    private func change(_ f: @escaping (JellyfinClient) async throws -> Void) {
        guard let c = app.client else { return }
        let doubled = Set((items ?? []).map(\.playlistItemId)).count != items?.count
        Task {
            do { try await f(c); if doubled { await load() } } catch { app.alert = error.localizedDescription; await load() }
        }
    }
    private func move(_ from: Int, _ to: Int) {
        guard from != to, let all = items, all.indices.contains(from), all.indices.contains(to), let e = all[from].playlistItemId else { return }
        let i = items!.remove(at: from)
        items!.insert(i, at: to)
        change { try await $0.movePlaylistItem(playlist.id, entry: e, to: to) }
    }
    private func remove(_ n: Int) {
        guard let e = items?[n].playlistItemId else { return }
        change { try await $0.removeFromPlaylist(playlist.id, entries: [e]) }
        items?.remove(at: n)
    }
}
