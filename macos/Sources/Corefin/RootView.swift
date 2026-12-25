import JellyfinCore
import SwiftUI

struct RootView: View {
    @Environment(AppModel.self) private var app
    @Environment(Player.self) private var player
    @Environment(\.openWindow) private var openWindow
    @Environment(\.dismissWindow) private var dismissWindow
    @LocalState private var miniWindow = MiniPlayerWindow()

    var body: some View {
        @Bindable var app = app
        Group {
            if app.client == nil { LoginView() } else { browser }
        }
        .onAppear {
            player.showWindow = { openWindow(id: "player") }
            player.hideWindow = { dismissWindow(id: "player") }
            player.showMini = { [miniWindow, weak app] on in if on, let app { miniWindow.show(app) } else { miniWindow.hide() } }
        }
        .alert("Zpráva ze serveru", isPresented: Binding { app.message != nil } set: { if !$0 { app.message = nil } }) {
            Button("OK") {}
        } message: { Text(app.message ?? "") }
        .alert("Něco se nepovedlo", isPresented: Binding { app.alert != nil } set: { if !$0 { app.alert = nil } }) {
            Button("OK") {}
        } message: { Text(app.alert ?? "") }
        .sheet(item: $app.collecting) { CollectionSheet(request: $0) }
        .sheet(item: $app.panel) { PanelSheet(panel: $0) }
        .confirmationDialog("Stáhnout víc položek?", isPresented: Binding { app.downloadRequest != nil } set: { if !$0 { app.downloadRequest = nil } }, presenting: app.downloadRequest) { r in
            Button("Stáhnout") { app.downloads.add(r.items) }
            Button("Zrušit", role: .cancel) {}
        } message: { r in Text("Položek: \(r.items.count), celkem \(ByteCountFormatter.string(fromByteCount: r.bytes, countStyle: .file)).") }
    }

    private var browser: some View {
        @Bindable var app = app
        return NavigationSplitView {
            List(selection: $app.selection) {
                Label("Domů", systemImage: "house").tag(SidebarItem.home)
                Label("Hledat", systemImage: "magnifyingglass").tag(SidebarItem.search)
                Label("Oblíbené", systemImage: "heart").tag(SidebarItem.favorites)
                Label("Stažené", systemImage: "arrow.down.circle").tag(SidebarItem.downloads)
                if app.liveTV != nil { Label("Živá TV", systemImage: "antenna.radiowaves.left.and.right").tag(SidebarItem.liveTV) }
                Section("Knihovny") {
                    ForEach(app.libraries) { Label($0.title, systemImage: $0.librarySymbol).tag(SidebarItem.library($0.id)) }
                }
            }
            .navigationSplitViewColumnWidth(min: 170, ideal: 200, max: 280)
            .safeAreaInset(edge: .bottom) { accountMenu }
        } detail: {
            VStack(spacing: 0) {
                NavigationStack(path: $app.path) {
                    SectionView().navigationDestination(for: Route.self) { RouteView(route: $0) }
                }
                .id(app.selection)
                MusicBarSlot()
            }
        }
    }

    private var accountMenu: some View {
        Menu {
            Button("Společné sledování…") { app.panel = .sync }
            Button("Ovládat jiné zařízení…") { app.panel = .devices(nil) }
            Divider()
            Button("Přepnout účet nebo server") { app.switchAccount() }
            Button("Odhlásit") { app.signOut() }
            Divider()
            SettingsLink { Text("Nastavení…") }
        } label: {
            Label(app.account.map { "\($0.userName) · \($0.serverName)" } ?? "", systemImage: "person.crop.circle").lineLimit(1)
        }
        .menuStyle(.borderlessButton).padding(12)
    }
}

// Samostatné pohledy: uvnitř bloku `detail:` by SwiftUI změny stavu nesledovalo.
struct SectionView: View {
    @Environment(AppModel.self) private var app
    var body: some View {
        if app.selection == .downloads { DownloadsView() } else if let e = app.connectionError {
            ContentUnavailableView { Label("Server neodpovídá", systemImage: "wifi.exclamationmark") } description: { Text(e) }
                actions: {
                    Button("Zkusit znovu") { Task { await app.reload() } }
                    if !app.downloads.list.isEmpty { Button("Otevřít stažené") { app.selection = .downloads } }
                }
        } else {
            switch app.selection {
            case .search: SearchView()
            case .favorites: FavoritesView()
            case .liveTV: LiveTVView()
            case .library(let id): if let v = app.views.first(where: { $0.id == id }) { LibraryView(library: v) }
            default: HomeView()
            }
        }
    }
}

struct MusicBarSlot: View {
    @Environment(Player.self) private var player
    var body: some View { if player.current != nil, !player.isVideo { MusicBar() } }
}

struct RouteView: View {
    let route: Route
    var body: some View {
        switch route {
        case .item(let i): DetailView(item: i).id(i.id)
        case .library(let i): LibraryView(library: i)
        case .person(let id, let name): ItemGrid(title: name, query: ["personIds": id, "recursive": "true", "includeItemTypes": "Movie,Series"], sortable: false)
        case .genre(let g, let t): ItemGrid(title: g, query: ["genres": g, "recursive": "true", "includeItemTypes": t])
        }
    }
}

struct HomeView: View {
    @Environment(AppModel.self) private var app
    struct Content { var resume: [Item]; var next: [Item]; var latest: [(Item, [Item])]; var channels: [Item] }

    var body: some View {
        Loader([AnyHashable(app.refreshToken), AnyHashable(app.views.count)]) { c in
            async let r = c.resume()
            async let n = c.nextUp()
            let libs = app.libraries.filter { !["playlists", "boxsets", "books"].contains($0.collectionType ?? "") }
            let latest = await withTaskGroup(of: (Int, [Item]).self) { g in
                for (i, l) in libs.enumerated() { g.addTask { (i, (try? await c.latest(parentId: l.id)) ?? []) } }
                var out = [Int: [Item]]()
                for await (i, x) in g { out[i] = x }
                return libs.enumerated().map { ($1, out[$0] ?? []) }
            }
            let ch = app.liveTV == nil ? [] : (try? await c.channels(limit: 20)) ?? []
            return Content(resume: try await r, next: try await n, latest: latest, channels: ch)
        } content: { h in
            if h.resume.isEmpty, h.next.isEmpty, h.channels.isEmpty, h.latest.allSatisfy({ $0.1.isEmpty }) {
                ContentUnavailableView("Knihovny jsou prázdné", systemImage: "film.stack", description: Text("Přidej média na serveru, objeví se tady."))
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 30) {
                        Shelf(title: "Pokračovat ve sledování", items: h.resume, shape: .wide, playsDirectly: true)
                        Shelf(title: "Další díly", items: h.next, shape: .wide, playsDirectly: true)
                        if !h.channels.isEmpty {
                            VStack(alignment: .leading, spacing: 10) {
                                Text("Právě v televizi").font(.title2.bold()).padding(.horizontal, 24)
                                ScrollView(.horizontal) {
                                    LazyHStack(spacing: 12) { ForEach(h.channels) { ChannelCard(channel: $0).frame(width: 270) } }.padding(.horizontal, 24)
                                }.scrollIndicators(.never)
                            }
                        }
                        ForEach(h.latest, id: \.0.id) { Shelf(title: "Nově přidané: \($0.0.title)", items: $0.1) }
                    }.padding(.vertical, 20)
                }
            }
        }
        .navigationTitle("Domů")
    }
}

/// Výsledky jednoho druhu, id je typ položky.
struct ItemGroup: Identifiable { var id: String; var title: LocalizedStringKey; var items: [Item] }

struct SearchView: View {
    @Environment(AppModel.self) private var app
    @LocalState private var text = ""
    @LocalState private var groups: [ItemGroup] = []
    @LocalState private var searching = false
    @LocalState private var error: String?
    @FocusState private var focused: Bool
    static let kinds: [(title: LocalizedStringKey, type: String)] = [("Filmy", "Movie"), ("Seriály", "Series"), ("Díly", "Episode"), ("Kanály", "TvChannel"), ("Pořady v TV", "Program"), ("Alba", "MusicAlbum"),
                        ("Umělci", "MusicArtist"), ("Skladby", "Audio"), ("Videa", "Video,MusicVideo"), ("Kolekce", "BoxSet"), ("Playlisty", "Playlist"),
                        ("Knihy", "Book,AudioBook"), ("Fotky", "Photo,PhotoAlbum"), ("Lidé", "Person")]

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("Filmy, seriály, hudba, kanály, lidé…", text: $text).textFieldStyle(.plain).font(.title3).focused($focused)
                if searching { ProgressView().controlSize(.small) }
            }
            .padding(12).background(.quaternary.opacity(0.5), in: .rect(cornerRadius: 10)).padding(24)
            if groups.isEmpty {
                if let error { ContentUnavailableView("Hledání selhalo", systemImage: "wifi.exclamationmark", description: Text(error)) }
                else if text.count > 1, !searching { ContentUnavailableView.search(text: text) } else { Spacer() }
            } else {
                ScrollView { VStack(alignment: .leading, spacing: 28) { ForEach(groups) { Shelf(title: $0.title, items: $0.items) } }.padding(.bottom, 20) }
            }
        }
        .navigationTitle("Hledat")
        .onAppear { focused = true }
        .task(id: text) {
            let q = text.trimmingCharacters(in: .whitespaces)
            guard q.count > 1, let c = app.client else { groups = []; searching = false; return }
            searching = true
            try? await Task.sleep(for: .milliseconds(300))
            if Task.isCancelled { return }
            var out: [Int: [Item]] = [:], failed: String?
            await withTaskGroup(of: (Int, Result<[Item], Error>).self) { g in
                for (n, k) in Self.kinds.enumerated() {
                    g.addTask {
                        do {
                            if k.1 == "Person" {
                                let r: ItemsResult<Item> = try await c.get("/Persons", ["searchTerm": q, "limit": "20", "userId": c.userId])
                                return (n, .success(r.items))
                            }
                            return (n, .success(try await c.items(["searchTerm": q, "recursive": "true", "includeItemTypes": k.1, "limit": "20"]).items))
                        } catch { return (n, .failure(error)) }
                    }
                }
                for await (n, r) in g {
                    switch r { case .success(let x): out[n] = x; case .failure(let e): failed = e.localizedDescription }
                }
            }
            if Task.isCancelled { return }
            groups = Self.kinds.enumerated().compactMap { n, k in out[n].flatMap { $0.isEmpty ? nil : ItemGroup(id: k.type, title: k.title, items: $0) } }
            error = groups.isEmpty ? failed : nil
            searching = false
        }
    }
}

struct FavoritesView: View {
    @Environment(AppModel.self) private var app
    var body: some View {
        Loader(app.refreshToken) { c in
            var out: [ItemGroup] = []
            for (title, type) in SearchView.kinds where !["Person", "Program", "TvChannel"].contains(type) {
                out.append(ItemGroup(id: type, title: title, items: try await c.items(["filters": "IsFavorite", "recursive": "true", "includeItemTypes": type, "sortBy": "SortName", "limit": "60"]).items))
            }
            return out.filter { !$0.items.isEmpty }
        } content: { g in
            if g.isEmpty { ContentUnavailableView("Zatím nic oblíbeného", systemImage: "heart", description: Text("Klikni na srdce u filmu, seriálu nebo alba.")) }
            else { ScrollView { VStack(alignment: .leading, spacing: 28) { ForEach(g) { Shelf(title: $0.title, items: $0.items) } }.padding(.vertical, 20) } }
        }.navigationTitle("Oblíbené")
    }
}
