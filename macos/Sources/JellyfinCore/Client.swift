import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

public enum JellyfinError: LocalizedError {
    case badAddress
    case notJellyfin
    case unauthorized
    case http(Int, String)
    case playback(String)

    public var errorDescription: String? {
        switch self {
        case .badAddress: String(localized: "Adresa serveru není platná.")
        case .notJellyfin: String(localized: "Na této adrese Jellyfin neodpovídá. Zkontroluj adresu a jestli server běží.")
        case .unauthorized: String(localized: "Server přihlášení odmítl. Zkontroluj jméno a heslo, nebo se přihlas znovu.")
        case .http(let c, let p): String(localized: "Server vrátil chybu \(c) (\(p)).")
        case .playback(let s): s
        }
    }
}

public struct DeviceIdentity: Sendable {
    public var client, device, deviceId, version: String
    public init(client: String, device: String, deviceId: String, version: String) {
        self.client = client; self.device = device; self.deviceId = deviceId; self.version = version
    }
}

public typealias Query = [String: String?]

public struct JellyfinClient: Sendable {
    public let baseURL: URL
    public let identity: DeviceIdentity
    public var token: String?
    public var userId: String

    public init(baseURL: URL, identity: DeviceIdentity, token: String? = nil, userId: String = "") {
        self.baseURL = baseURL; self.identity = identity; self.token = token; self.userId = userId
    }

    static let session: URLSession = {
        let c = URLSessionConfiguration.default
        c.timeoutIntervalForRequest = 30
        c.httpMaximumConnectionsPerHost = 8
        return URLSession(configuration: c)
    }()

    // MARK: Základ

    public var authorization: String {
        func q(_ s: String) -> String {
            s.addingPercentEncoding(withAllowedCharacters: .alphanumerics.union(CharacterSet(charactersIn: "-._ "))) ?? ""
        }
        var s = "MediaBrowser Client=\"\(q(identity.client))\", Device=\"\(q(identity.device))\", DeviceId=\"\(q(identity.deviceId))\", Version=\"\(q(identity.version))\""
        if let token { s += ", Token=\"\(token)\"" }
        return s
    }

    public func url(_ path: String, _ query: Query = [:]) -> URL {
        var c = URLComponents(url: baseURL, resolvingAgainstBaseURL: false)!
        var p = c.path
        while p.hasSuffix("/") { p.removeLast() }
        c.path = p + path
        let items = query.compactMap { k, v in v.map { URLQueryItem(name: k, value: $0) } }.sorted { $0.name < $1.name }
        if !items.isEmpty {
            c.queryItems = items
            c.percentEncodedQuery = c.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        }
        return c.url!
    }

    /// Relativní adresa od serveru (TranscodingUrl, DeliveryUrl). Už obsahuje svoje parametry.
    public func resolve(_ relative: String) -> URL? {
        if relative.hasPrefix("http://") || relative.hasPrefix("https://") { return URL(string: relative) }
        var b = baseURL.absoluteString
        while b.hasSuffix("/") { b.removeLast() }
        return URL(string: b + (relative.hasPrefix("/") ? "" : "/") + relative)
    }

    @discardableResult
    public func raw(_ method: String, _ path: String, _ query: Query = [:], json: Any? = nil, body: Data? = nil, type: String = "application/json") async throws -> Data {
        var r = URLRequest(url: url(path, query))
        r.httpMethod = method
        r.setValue(authorization, forHTTPHeaderField: "Authorization")
        r.setValue("application/json", forHTTPHeaderField: "Accept")
        if let json {
            r.httpBody = try JSONSerialization.data(withJSONObject: json)
        } else if let body { r.httpBody = body }
        if r.httpBody != nil { r.setValue(type, forHTTPHeaderField: "Content-Type") }
        let (data, resp) = try await Self.session.data(for: r)
        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
        if code == 401 { throw JellyfinError.unauthorized }
        guard (200..<300).contains(code) else { throw JellyfinError.http(code, path) }
        return data
    }

    public func get<T: Decodable>(_ path: String, _ query: Query = [:], as: T.Type = T.self) async throws -> T {
        try Self.decoder.decode(T.self, from: try await raw("GET", path, query))
    }

    private struct AnyKey: CodingKey {
        var stringValue: String
        var intValue: Int? { nil }
        init(stringValue: String) { self.stringValue = stringValue }
        init?(intValue: Int) { nil }
    }

    public static let decoder: JSONDecoder = {
        let d = JSONDecoder()
        d.keyDecodingStrategy = .custom { path in
            let k = path.last!
            guard k.intValue == nil, let f = k.stringValue.first else { return k }
            return AnyKey(stringValue: f.lowercased() + k.stringValue.dropFirst())
        }
        d.dateDecodingStrategy = .custom { dec in
            let s = try dec.singleValueContainer().decode(String.self)
            guard let date = parseDate(s) else {
                throw DecodingError.dataCorrupted(.init(codingPath: dec.codingPath, debugDescription: "Datum: \(s)"))
            }
            return date
        }
        return d
    }()

    /// .NET posílá sedm desetinných míst a zónu někdy vynechá.
    public static func parseDate(_ s: String) -> Date? {
        var base = s, fraction = 0.0
        if let dot = s.firstIndex(of: ".") {
            let tail = s[s.index(after: dot)...]
            let digits = tail.prefix { $0.isNumber }
            fraction = Double("0." + digits) ?? 0
            base = String(s[..<dot]) + String(tail.dropFirst(digits.count))
        }
        let time = base.dropFirst(10)
        if !time.contains("Z"), !time.contains("+"), !time.contains("-") { base += "Z" }
        return (try? Date(base, strategy: .iso8601)).map { $0.addingTimeInterval(fraction) }
    }

    public static func isoString(_ d: Date) -> String { d.formatted(.iso8601) }

    // MARK: Připojení a přihlášení

    /// Zkusí rozumné varianty adresy, kterou člověk napsal.
    public static func candidates(for input: String) -> [URL] {
        var s = input.trimmingCharacters(in: .whitespacesAndNewlines)
        while s.hasSuffix("/") { s.removeLast() }
        if s.hasSuffix("/web") { s.removeLast(4) }
        if let i = s.range(of: "/web/") { s = String(s[..<i.lowerBound]) }
        guard !s.isEmpty else { return [] }
        if s.lowercased().hasPrefix("http://") || s.lowercased().hasPrefix("https://") {
            return [URL(string: s)].compactMap { $0 }.filter { $0.host != nil }
        }
        let host = s.split(separator: "/", maxSplits: 1).first.map(String.init) ?? s
        let rest = s.dropFirst(host.count)
        let hasPort = host.range(of: #":\d+$"#, options: .regularExpression) != nil
        let all = hasPort ? ["http://\(s)", "https://\(s)"]
                          : ["https://\(s)", "http://\(host):8096\(rest)", "http://\(s)"]
        return all.compactMap { URL(string: $0) }.filter { $0.host != nil }
    }

    public static func connect(_ input: String, identity: DeviceIdentity) async throws -> (JellyfinClient, PublicInfo) {
        let urls = candidates(for: input)
        if urls.isEmpty { throw JellyfinError.badAddress }
        for u in urls {
            var r = URLRequest(url: JellyfinClient(baseURL: u, identity: identity).url("/System/Info/Public"))
            r.timeoutInterval = 8
            guard let (data, _) = try? await session.data(for: r),
                  let info = try? decoder.decode(PublicInfo.self, from: data), info.id != nil else { continue }
            return (JellyfinClient(baseURL: u, identity: identity), info)
        }
        throw JellyfinError.notJellyfin
    }

    public func login(user: String, password: String) async throws -> AuthResult {
        try Self.decoder.decode(AuthResult.self, from: await raw("POST", "/Users/AuthenticateByName", json: ["Username": user, "Pw": password]))
    }
    public func quickConnectEnabled() async -> Bool { (try? await get("/QuickConnect/Enabled", as: Bool.self)) ?? false }
    public func quickConnectStart() async throws -> QuickConnectState {
        try Self.decoder.decode(QuickConnectState.self, from: await raw("POST", "/QuickConnect/Initiate"))
    }
    public func quickConnectPoll(_ secret: String) async throws -> QuickConnectState { try await get("/QuickConnect/Connect", ["secret": secret]) }
    public func quickConnectLogin(_ secret: String) async throws -> AuthResult {
        try Self.decoder.decode(AuthResult.self, from: await raw("POST", "/Users/AuthenticateWithQuickConnect", json: ["Secret": secret]))
    }
    public func me() async throws -> UserInfo { try await get("/Users/Me") }
    public func cultures() async throws -> [Culture] { try await get("/Localization/Cultures") }
    /// Změní jednu volbu účtu. Server ukládá nastavení vcelku, ostatní hodnoty se mu proto vrací tak, jak přišly.
    public func setPreference(_ key: String, _ value: any Sendable) async throws {
        let me = try JSONSerialization.jsonObject(with: await raw("GET", "/Users/Me")) as? [String: Any]
        guard var c = me?["Configuration"] as? [String: Any] else { throw JellyfinError.playback(String(localized: "Server neposlal nastavení účtu.")) }
        c[key] = value
        try await raw("POST", "/Users/Configuration", ["userId": userId], json: c)
    }
    public func logout() async { _ = try? await raw("POST", "/Sessions/Logout") }

    // MARK: Knihovna

    static let listFields = "PrimaryImageAspectRatio,Overview,ChildCount"

    public func views() async throws -> [Item] { try await get("/UserViews", ["userId": userId], as: ItemsResult<Item>.self).items }

    public func items(_ q: Query) async throws -> ItemsResult<Item> {
        var q = q
        q["userId"] = userId
        if q["fields"] == nil { q["fields"] = Self.listFields }
        return try await get("/Items", q)
    }
    public func item(_ id: String) async throws -> Item { try await get("/Items/\(id)", ["userId": userId]) }
    public func resume() async throws -> [Item] {
        try await get("/UserItems/Resume", ["userId": userId, "limit": "20", "mediaTypes": "Video", "fields": Self.listFields], as: ItemsResult<Item>.self).items
    }
    public func nextUp(seriesId: String? = nil) async throws -> [Item] {
        try await get("/Shows/NextUp", ["userId": userId, "limit": "20", "seriesId": seriesId, "fields": Self.listFields,
                                        "enableResumable": seriesId == nil ? "false" : "true"], as: ItemsResult<Item>.self).items
    }
    public func latest(parentId: String) async throws -> [Item] {
        try await get("/Items/Latest", ["userId": userId, "parentId": parentId, "limit": "20", "fields": Self.listFields])
    }
    public func seasons(_ seriesId: String) async throws -> [Item] {
        try await get("/Shows/\(seriesId)/Seasons", ["userId": userId], as: ItemsResult<Item>.self).items
    }
    public func episodes(_ seriesId: String, seasonId: String? = nil, from: String? = nil) async throws -> [Item] {
        try await get("/Shows/\(seriesId)/Episodes", ["userId": userId, "seasonId": seasonId, "startItemId": from, "fields": Self.listFields],
                      as: ItemsResult<Item>.self).items
    }
    public func similar(_ id: String) async throws -> [Item] {
        try await get("/Items/\(id)/Similar", ["userId": userId, "limit": "16"], as: ItemsResult<Item>.self).items
    }
    public func artists(parentId: String, start: Int, limit: Int) async throws -> ItemsResult<Item> {
        try await get("/Artists/AlbumArtists", ["userId": userId, "parentId": parentId, "startIndex": "\(start)", "limit": "\(limit)", "sortBy": "SortName"])
    }
    public func lyrics(_ id: String) async throws -> [LyricLine] { try await get("/Audio/\(id)/Lyrics", as: LyricsResult.self).lyrics }
    public func segments(_ id: String) async throws -> [MediaSegment] { try await get("/MediaSegments/\(id)", as: ItemsResult<MediaSegment>.self).items }

    public func setFavorite(_ id: String, _ on: Bool) async throws -> UserData {
        try Self.decoder.decode(UserData.self, from: await raw(on ? "POST" : "DELETE", "/UserFavoriteItems/\(id)", ["userId": userId]))
    }
    public func setPlayed(_ id: String, _ on: Bool) async throws -> UserData {
        try Self.decoder.decode(UserData.self, from: await raw(on ? "POST" : "DELETE", "/UserPlayedItems/\(id)", ["userId": userId]))
    }

    // MARK: Kolekce

    public func collections() async throws -> [Item] {
        try await items(["recursive": "true", "includeItemTypes": "BoxSet", "sortBy": "SortName"]).items
    }
    struct Created: Decodable { var id: String }
    /// Id jdou v adrese, dlouhý výběr se proto posílá po částech.
    static func chunks(_ ids: [String]) -> [String] {
        stride(from: 0, to: ids.count, by: 50).map { ids[$0..<min($0 + 50, ids.count)].joined(separator: ",") }
    }
    /// Vrátí id nové kolekce.
    @discardableResult
    public func createCollection(_ name: String, ids: [String] = []) async throws -> String {
        let parts = Self.chunks(ids)
        let id = try Self.decoder.decode(Created.self, from: await raw("POST", "/Collections", ["name": name, "ids": parts.first])).id
        for p in parts.dropFirst() { try await raw("POST", "/Collections/\(id)/Items", ["ids": p]) }
        return id
    }
    public func setInCollection(_ collectionId: String, ids: [String], _ on: Bool) async throws {
        for p in Self.chunks(ids) { try await raw(on ? "POST" : "DELETE", "/Collections/\(collectionId)/Items", ["ids": p]) }
    }
    public func deleteCollection(_ i: Item) async throws {
        guard i.isDeletableCollection else { throw JellyfinError.playback(String(localized: "Tuhle kolekci nejde bezpečně smazat.")) }
        try await raw("DELETE", "/Items/\(i.id)")
    }
    /// Přejmenuje položku na serveru (jen správce). Název se zamkne, aby ho nepřepsala metadata.
    public func rename(_ id: String, to name: String) async throws {
        guard var o = try JSONSerialization.jsonObject(with: await raw("GET", "/Items/\(id)", ["userId": userId])) as? [String: Any] else { return }
        o["Name"] = name
        o["LockedFields"] = Array(Set((o["LockedFields"] as? [String] ?? []) + ["Name"]))
        try await raw("POST", "/Items/\(id)", json: o)
    }
    /// Server chce obrázek jako base64 v těle požadavku.
    public func setCover(_ id: String, jpeg: Data) async throws {
        try await raw("POST", "/Items/\(id)/Images/Primary", body: jpeg.base64EncodedData(), type: "image/jpeg")
    }

    // MARK: Playlisty

    public func playlists() async throws -> [Item] {
        try await items(["recursive": "true", "includeItemTypes": "Playlist", "sortBy": "SortName"]).items
    }
    public func playlistItems(_ id: String) async throws -> [Item] {
        try await get("/Playlists/\(id)/Items", ["userId": userId, "fields": Self.listFields], as: ItemsResult<Item>.self).items
    }
    /// Seriály a alba server sám rozepíše na díly a skladby.
    @discardableResult
    public func createPlaylist(_ name: String, ids: [String] = []) async throws -> String {
        try Self.decoder.decode(Created.self, from: await raw("POST", "/Playlists", json: ["Name": name, "Ids": ids, "UserId": userId, "IsPublic": false])).id
    }
    public func addToPlaylist(_ id: String, ids: [String]) async throws {
        for p in Self.chunks(ids) { try await raw("POST", "/Playlists/\(id)/Items", ["ids": p, "userId": userId]) }
    }
    public func removeFromPlaylist(_ id: String, entries: [String]) async throws {
        for p in Self.chunks(entries) { try await raw("DELETE", "/Playlists/\(id)/Items", ["entryIds": p]) }
    }
    public func movePlaylistItem(_ id: String, entry: String, to index: Int) async throws {
        try await raw("POST", "/Playlists/\(id)/Items/\(entry)/Move/\(index)")
    }
    public func renamePlaylist(_ id: String, to name: String) async throws { try await raw("POST", "/Playlists/\(id)", json: ["Name": name]) }
    public func canEditPlaylist(_ id: String) async -> Bool {
        struct R: Decodable { var canEdit: Bool }
        return (try? await get("/Playlists/\(id)/Users/\(userId)", as: R.self).canEdit) ?? false
    }

    // MARK: Filtry

    public func filters(parentId: String, types: String) async throws -> LibraryFilters {
        try await get("/Items/Filters2", ["userId": userId, "parentId": parentId, "includeItemTypes": types, "recursive": "true"])
    }

    // MARK: Pozice

    public func userData(_ id: String) async throws -> UserData { try await get("/UserItems/\(id)/UserData", ["userId": userId]) }
    /// Uloží pozici z přehrávání bez připojení.
    public func setPosition(_ id: String, ticks: Int64, at date: Date) async throws {
        try await raw("POST", "/UserItems/\(id)/UserData", ["userId": userId], json: ["PlaybackPositionTicks": ticks, "Played": false, "LastPlayedDate": Self.isoString(date)])
    }
    public func setPlayed(_ id: String, at date: Date) async throws {
        try await raw("POST", "/UserPlayedItems/\(id)", ["userId": userId, "datePlayed": Self.isoString(date)])
    }

    // MARK: Stahování

    public func downloadRequest(_ id: String) -> URLRequest { request(url("/Items/\(id)/Download")) }
    public func request(_ u: URL) -> URLRequest {
        var r = URLRequest(url: u)
        // Token jen vlastnímu serveru.
        if u.host == baseURL.host, u.port == baseURL.port { r.setValue(authorization, forHTTPHeaderField: "Authorization") }
        return r
    }

    // MARK: Živá TV

    public func channels(limit: Int? = nil, favorite: Bool? = nil) async throws -> [Item] {
        try await get("/LiveTv/Channels", ["userId": userId, "addCurrentProgram": "true", "limit": limit.map(String.init),
                                           "isFavorite": favorite.map { "\($0)" }, "enableUserData": "true"], as: ItemsResult<Item>.self).items
    }
    public func programs(channelIds: [String], from: Date, to: Date) async throws -> [Item] {
        let body: [String: Any] = ["UserId": userId, "ChannelIds": channelIds, "MinEndDate": Self.isoString(from), "MaxStartDate": Self.isoString(to),
                                   "SortBy": ["StartDate"], "EnableTotalRecordCount": false, "EnableImages": false, "Fields": ["Overview"]]
        return try Self.decoder.decode(ItemsResult<Item>.self, from: await raw("POST", "/LiveTv/Programs", json: body)).items
    }
    public func recordings() async throws -> [Item] {
        try await get("/LiveTv/Recordings", ["userId": userId, "fields": Self.listFields], as: ItemsResult<Item>.self).items
    }
    public func timers() async throws -> [TimerInfo] { try await get("/LiveTv/Timers", as: ItemsResult<TimerInfo>.self).items }
    /// Server vrátí předvyplněné nastavení nahrávky, to se mu pošle zpátky beze změny.
    public func record(programId: String, series: Bool) async throws {
        let defaults = try await raw("GET", "/LiveTv/Timers/Defaults", ["programId": programId])
        try await raw("POST", series ? "/LiveTv/SeriesTimers" : "/LiveTv/Timers", body: defaults)
    }
    public func cancelTimer(_ id: String, series: Bool = false) async throws {
        try await raw("DELETE", (series ? "/LiveTv/SeriesTimers/" : "/LiveTv/Timers/") + id)
    }

    // MARK: Obrázky

    public func image(_ id: String, _ kind: String, tag: String?, width: Int) -> URL {
        url("/Items/\(id)/Images/\(kind)", ["tag": tag, "maxWidth": "\(width)", "quality": "90"])
    }
    /// Obrázek, který položku nejlíp vystihuje; hledá i u rodiče.
    public func poster(_ i: Item, width: Int, wide: Bool = false) -> URL? {
        if wide {
            if i.type != "Episode", let t = i.imageTags?["Thumb"] { return image(i.id, "Thumb", tag: t, width: width) }
            if i.type != "Episode", let t = i.backdropImageTags?.first { return image(i.id, "Backdrop/0", tag: t, width: width) }
        }
        if let t = i.imageTags?["Primary"] { return image(i.id, "Primary", tag: t, width: width) }
        if let a = i.albumId, let t = i.albumPrimaryImageTag { return image(a, "Primary", tag: t, width: width) }
        if wide, let p = i.parentThumbItemId, let t = i.parentThumbImageTag { return image(p, "Thumb", tag: t, width: width) }
        if wide, let b = backdrop(i, width: width) { return b }
        if let s = i.seriesId, let t = i.seriesPrimaryImageTag { return image(s, "Primary", tag: t, width: width) }
        if let c = i.channelId, let t = i.channelPrimaryImageTag { return image(c, "Primary", tag: t, width: width) }
        return nil
    }
    public func backdrop(_ i: Item, width: Int) -> URL? {
        if let t = i.backdropImageTags?.first { return image(i.id, "Backdrop/0", tag: t, width: width) }
        if let p = i.parentBackdropItemId, let t = i.parentBackdropImageTags?.first { return image(p, "Backdrop/0", tag: t, width: width) }
        return nil
    }
}
