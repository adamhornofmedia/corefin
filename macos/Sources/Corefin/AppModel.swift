import AppKit
import JellyfinCore
import Observation
import Security
import SwiftUI

// @State je v SDK 27 makro z Xcode. Alias míří na původní typ, takže stačí Command Line Tools.
typealias LocalState = SwiftUI.State

struct Account: Codable, Identifiable, Hashable {
    var serverURL: URL
    var serverName: String
    var userId: String
    var userName: String
    var id: String { serverURL.absoluteString + "#" + userId }
}

enum Route: Hashable {
    case item(Item)
    case library(Item)
    case person(id: String, name: String)
    case genre(String, type: String)
}

enum SidebarItem: Hashable {
    case home, search, favorites, liveTV, downloads, library(String)
}

@MainActor @Observable
final class AppModel {
    private(set) var accounts: [Account] = []
    private(set) var account: Account?
    private(set) var client: JellyfinClient?
    private(set) var user: UserInfo?
    private(set) var views: [Item] = []
    private(set) var connectionError: String?
    var selection: SidebarItem? = .home { didSet { if oldValue != selection { path = [] } } }
    var path: [Route] = []
    var userData: [String: UserData] = [:]
    /// Zvýší se po každém přehrání, přehledy se podle toho obnoví.
    private(set) var refreshToken = 0
    var alert: String?
    /// Zpráva poslaná ze serveru nebo jiného zařízení.
    var message: String?
    /// Otevřené okno pro přidání do kolekce.
    var collecting: CollectionRequest?
    /// Zvýší se po každé změně kolekcí.
    private(set) var collectionsVersion = 0
    var canManageCollections: Bool { user?.policy?.canManageCollections == true }
    let player = Player()
    let sync = SyncPlay()
    let remote = RemoteHub()
    let downloads = Downloads()
    /// Otevřené okno pro společné sledování nebo ovládání jiného zařízení.
    var panel: Panel?
    var downloadRequest: DownloadRequest?
    var isAdministrator: Bool { user?.policy?.isAdministrator == true }
    var canDownload: Bool { user?.policy?.enableContentDownloading != false }

    static let identity = DeviceIdentity(client: "Corefin", device: Host.current().localizedName ?? "Mac", deviceId: deviceId,
                                         version: Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "dev")
    private static let deviceId: String = {
        if let s = UserDefaults.standard.string(forKey: "deviceId") { return s }
        let s = UUID().uuidString
        UserDefaults.standard.set(s, forKey: "deviceId")
        return s
    }()

    init() {
        player.app = self; sync.app = self; remote.app = self; downloads.app = self
        if let d = UserDefaults.standard.data(forKey: "accounts") { accounts = (try? JSONDecoder().decode([Account].self, from: d)) ?? [] }
        if ProcessInfo.processInfo.environment["COREFIN_SERVER"] == nil,
           let last = UserDefaults.standard.string(forKey: "lastAccount"), let a = accounts.first(where: { $0.id == last }) { open(a) }
    }

    var liveTV: Item? { views.first { $0.collectionType == "livetv" } }
    var libraries: [Item] { views.filter { $0.collectionType != "livetv" } }

    func open(_ a: Account) {
        guard let t = Keychain.read(a.id) else { alert = String(localized: "Přihlášení k serveru \(a.serverName) se nenašlo, přihlas se prosím znovu."); return }
        activate(a, token: t)
    }

    func signIn(_ base: JellyfinClient, info: PublicInfo, result r: AuthResult, remember: Bool = true) {
        let a = Account(serverURL: base.baseURL, serverName: info.serverName ?? base.baseURL.host ?? "Jellyfin", userId: r.user.id, userName: r.user.name)
        if remember {
            Keychain.write(a.id, r.accessToken)
            accounts.removeAll { $0.id == a.id }
            accounts.append(a)
            save()
        }
        activate(a, token: r.accessToken)
        if !remember { UserDefaults.standard.removeObject(forKey: "lastAccount") }
    }

    private func activate(_ a: Account, token: String) {
        player.stop()
        account = a
        client = JellyfinClient(baseURL: a.serverURL, identity: Self.identity, token: token, userId: a.userId)
        user = nil; views = []; userData = [:]; path = []; selection = .home
        UserDefaults.standard.set(a.id, forKey: "lastAccount")
        downloads.open(account: a.id)
        remote.start()
        Task { await reload() }
    }

    func reload() async {
        guard let client else { return }
        connectionError = nil
        do {
            async let u = client.me()
            async let v = client.views()
            (user, views) = try await (u, v)
            refreshToken += 1
            downloads.online()
            // Nečekat na další pokus, když je server zjevně zpátky.
            if !remote.connected { remote.start() }
        } catch JellyfinError.unauthorized {
            alert = String(localized: "Přihlášení vypršelo. Přihlas se prosím znovu.")
            if let a = account { forget(a) }
        } catch { connectionError = error.localizedDescription }
    }

    func signOut() {
        guard let a = account, let c = client else { return }
        player.stop()
        Task { await c.logout() }
        forget(a)
    }

    func switchAccount() {
        player.stop()
        sync.leave(); remote.stop(); downloads.close()
        account = nil; client = nil; user = nil; views = []
    }

    func forget(_ a: Account) {
        Keychain.delete(a.id)
        accounts.removeAll { $0.id == a.id }
        save()
        if account?.id == a.id { switchAccount() }
    }

    private func save() { UserDefaults.standard.set(try? JSONEncoder().encode(accounts), forKey: "accounts") }

    @ObservationIgnored private var preferenceTask: Task<Void, Never>?
    /// Změny jdou na server po jedné, jinak by si navzájem přepsaly výsledek.
    func setServerPreference(_ key: String, _ value: any Sendable) {
        guard let client else { return }
        switch key {
        case "EnableNextEpisodeAutoPlay": user?.configuration?.enableNextEpisodeAutoPlay = value as? Bool
        case "SubtitleMode": user?.configuration?.subtitleMode = value as? String
        case "AudioLanguagePreference": user?.configuration?.audioLanguagePreference = value as? String
        case "SubtitleLanguagePreference": user?.configuration?.subtitleLanguagePreference = value as? String
        default: break
        }
        player.applyPrefs()
        let previous = preferenceTask
        preferenceTask = Task {
            await previous?.value
            do { try await client.setPreference(key, value) } catch {
                alert = String(localized: "Nastavení se nepodařilo uložit na server. \(error.localizedDescription)")
                if let u = try? await client.me(), self.client?.userId == client.userId { user = u }
            }
        }
    }

    // MARK: Akce s položkami

    func data(_ i: Item) -> UserData? { userData[i.id] ?? i.userData }

    /// Spustí akci a případnou chybu ukáže uživateli.
    func run(_ f: @escaping (JellyfinClient) async throws -> Void) {
        guard let client else { return }
        Task { do { try await f(client) } catch { alert = error.localizedDescription } }
    }
    func toggleFavorite(_ i: Item) {
        let on = data(i)?.isFavorite != true
        run { self.userData[i.id] = try await $0.setFavorite(i.id, on) }
    }
    func togglePlayed(_ i: Item) {
        let on = data(i)?.played != true
        run { self.userData[i.id] = try await $0.setPlayed(i.id, on); self.refreshToken += 1 }
    }

    /// První kolekce na serveru založí i knihovnu Kolekce, proto se načtou znovu i knihovny.
    func collectionsChanged() async {
        collectionsVersion += 1
        guard let c = client, let v = try? await c.views(), client?.userId == c.userId else { return }
        views = v
        // S poslední kolekcí zmizí i její knihovna.
        if case .library(let id) = selection, !v.contains(where: { $0.id == id }) { selection = .home }
    }
    func removeFromCollection(_ i: Item, _ collection: Item) {
        run { try await $0.setInCollection(collection.id, ids: [i.id], false); await self.collectionsChanged() }
    }
    func deleteCollection(_ i: Item) {
        run { c in
            if i.type == "Playlist" { try await c.raw("DELETE", "/Items/\(i.id)") } else { try await c.deleteCollection(i) }
            if case .item(let top)? = self.path.last, top.id == i.id { self.path.removeLast() }
            await self.collectionsChanged()
        }
    }

    // MARK: Víc položek najednou

    /// Provede změnu u všech položek po řadě. Vrátí, kolik se jich nepovedlo.
    func markAll(_ items: [Item], _ f: @escaping (JellyfinClient, Item) async throws -> UserData) async {
        guard let client else { return }
        var failed = 0, last: Error?
        for i in items {
            do { userData[i.id] = try await f(client, i) } catch { failed += 1; last = error }
        }
        refreshToken += 1
        if let last { alert = String(localized: "Nepovedlo se u \(failed) z \(items.count) položek. \(last.localizedDescription)") }
    }

    /// Alba a seriály rozepíše na soubory. U víc souborů se nejdřív zeptá, ukáže počet a velikost.
    func download(_ items: [Item]) {
        run { c in
            var all: [Item] = []
            for i in items {
                if i.isDownloadable { all.append(i) } else if i.isContainer { all += try await self.playable(in: i, c).filter(\.isDownloadable) }
            }
            var seen = Set<String>()
            all = all.filter { seen.insert($0.id).inserted && !self.downloads.has($0.id) }
            guard !all.isEmpty else { throw JellyfinError.playback(String(localized: "Všechno už je stažené.")) }
            if all.count == 1 { self.downloads.add(all); return }
            var bytes: Int64 = 0
            for n in stride(from: 0, to: all.count, by: 50) {
                let ids = all[n..<min(n + 50, all.count)].map(\.id).joined(separator: ",")
                bytes += try await c.items(["ids": ids, "fields": "MediaSources"]).items.reduce(0) { $0 + ($1.mediaSources?.first?.size ?? 0) }
            }
            self.downloadRequest = DownloadRequest(items: all, bytes: bytes)
        }
    }

    func playbackFinished(_ i: Item) {
        guard let client, !i.isChannel else { return }
        Task {
            if let d = try? await client.item(i.id).userData { userData[i.id] = d }
            refreshToken += 1
        }
    }

    /// Přehraje cokoli: film, seriál od dalšího dílu, album, umělce, složku i kanál.
    func play(_ i: Item, resume: Bool = true) {
        run { c in
            let at = resume ? self.data(i)?.playbackPositionTicks : nil
            switch i.type {
            case "Episode":
                let rest = i.seriesId == nil ? [i] : try await c.episodes(i.seriesId!, from: i.id)
                self.player.play(rest.first?.id == i.id ? rest : [i], from: at)
            case "Series":
                var first = try await c.nextUp(seriesId: i.id).first
                if first == nil { first = try await c.episodes(i.id).first }
                guard let first else { throw JellyfinError.playback(String(localized: "Seriál zatím nemá žádné díly.")) }
                self.play(first)
            case "Season":
                let eps = try await c.episodes(i.seriesId ?? i.id, seasonId: i.id)
                self.player.play(eps, at: eps.firstIndex { $0.userData?.played != true } ?? 0)
            case "Program", "LiveTvProgram":
                let ch = try await c.channels()
                self.player.play(ch, at: ch.firstIndex { $0.id == i.channelId } ?? 0)
            case "TvChannel", "LiveTvChannel":
                let ch = try await c.channels()
                if let n = ch.firstIndex(where: { $0.id == i.id }) { self.player.play(ch, at: n) } else { self.player.play([i]) }
            default:
                if i.isContainer {
                    let list = try await self.playable(in: i, c)
                    guard !list.isEmpty else { throw JellyfinError.playback(String(localized: "Tady není nic k přehrání.")) }
                    self.player.play(list)
                } else { self.player.play([i], from: at) }
            }
        }
    }

    func shuffle(_ i: Item) {
        run { c in
            let list = try await self.playable(in: i, c).shuffled()
            guard !list.isEmpty else { throw JellyfinError.playback(String(localized: "Tady není nic k přehrání.")) }
            self.player.play(list)
        }
    }
    func enqueue(_ i: Item) { run { c in self.player.enqueue(i.isContainer ? try await self.playable(in: i, c) : [i]) } }

    private func playable(in i: Item, _ c: JellyfinClient) async throws -> [Item] {
        if i.type == "Playlist" {
            let r: ItemsResult<Item> = try await c.get("/Playlists/\(i.id)/Items", ["userId": c.userId])
            return r.items.filter { !$0.isPhoto && !$0.isBook }
        }
        var q: Query = ["recursive": "true", "mediaTypes": "Audio,Video", "sortBy": "ParentIndexNumber,IndexNumber,SortName", "limit": "1000"]
        if i.type == "MusicArtist" { q["artistIds"] = i.id; q["sortBy"] = "ProductionYear,Album,ParentIndexNumber,IndexNumber" } else { q["parentId"] = i.id }
        return try await c.items(q).items.filter { !$0.isContainer }
    }
}

enum Keychain {
    private static func query(_ k: String) -> [CFString: Any] {
        [kSecClass: kSecClassGenericPassword, kSecAttrService: "dev.hornof.promitacka", kSecAttrAccount: k]
    }
    static func write(_ k: String, _ v: String) {
        delete(k)
        var q = query(k)
        q[kSecValueData] = Data(v.utf8)
        let s = SecItemAdd(q as CFDictionary, nil)
        if s != errSecSuccess { NSLog("Keychain: uložení selhalo (%d)", s) }
    }
    static func read(_ k: String) -> String? {
        var q = query(k)
        q[kSecReturnData] = true
        var r: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &r) == errSecSuccess, let d = r as? Data else { return nil }
        return String(data: d, encoding: .utf8)
    }
    static func delete(_ k: String) { SecItemDelete(query(k) as CFDictionary) }
}

/// Obrázky v paměti; na disku je drží URLCache podle hlaviček serveru.
final class ImageStore: @unchecked Sendable {
    static let shared = ImageStore()
    private let cache = NSCache<NSURL, NSImage>()
    private let session: URLSession
    init() {
        cache.totalCostLimit = 250_000_000
        let c = URLSessionConfiguration.default
        c.urlCache = URLCache(memoryCapacity: 20_000_000, diskCapacity: 500_000_000)
        c.httpMaximumConnectionsPerHost = 8
        session = URLSession(configuration: c)
    }
    var diskUsage: Int { session.configuration.urlCache?.currentDiskUsage ?? 0 }
    func clear() { cache.removeAllObjects(); session.configuration.urlCache?.removeAllCachedResponses() }
    func cached(_ u: URL) -> NSImage? { cache.object(forKey: u as NSURL) }
    func load(_ u: URL) async -> NSImage? {
        if let i = cached(u) { return i }
        if u.isFileURL {
            guard let i = NSImage(contentsOf: u) else { return nil }
            cache.setObject(i, forKey: u as NSURL, cost: Int(i.size.width * i.size.height * 4))
            return i
        }
        guard let (d, r) = try? await session.data(from: u), (r as? HTTPURLResponse)?.statusCode == 200, let i = NSImage(data: d) else { return nil }
        cache.setObject(i, forKey: u as NSURL, cost: Int(i.size.width * i.size.height * 4))
        return i
    }
}
