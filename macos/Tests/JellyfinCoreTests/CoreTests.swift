import Foundation
import Testing
@testable import JellyfinCore

private let id = DeviceIdentity(client: "Corefin", device: "Mac \"X\"", deviceId: "d1", version: "1")
private let c = JellyfinClient(baseURL: URL(string: "https://doma.example/jf/")!, identity: id, token: "TAJNE", userId: "u")
private func decode<T: Decodable>(_ s: String, _: T.Type = T.self) throws -> T { try JellyfinClient.decoder.decode(T.self, from: Data(s.utf8)) }

@Test func dates() {
    let d = Date(timeIntervalSince1970: 1_766_430_000)
    #expect(JellyfinClient.parseDate("2025-12-22T19:00:00.0000000Z") == d)
    #expect(JellyfinClient.parseDate("2025-12-22T19:00:00") == d)
    #expect(JellyfinClient.parseDate("2025-12-22T20:00:00.0000000+01:00") == d)
    #expect(abs(JellyfinClient.parseDate("2025-12-22T19:00:00.5000000Z")!.timeIntervalSince(d) - 0.5) < 0.001)
    #expect(JellyfinClient.parseDate("nesmysl") == nil)
}

@Test func addresses() {
    #expect(JellyfinClient.candidates(for: "192.168.1.10").map(\.absoluteString) == ["https://192.168.1.10", "http://192.168.1.10:8096", "http://192.168.1.10"])
    #expect(JellyfinClient.candidates(for: "nas:8096").first?.absoluteString == "http://nas:8096")
    #expect(JellyfinClient.candidates(for: " https://a.cz/jf/web/#/home ").map(\.absoluteString) == ["https://a.cz/jf"])
    #expect(JellyfinClient.candidates(for: "  ").isEmpty)
}

@Test func urls() {
    #expect(c.url("/Items", ["searchTerm": "a+b & č", "x": nil]).absoluteString == "https://doma.example/jf/Items?searchTerm=a%2Bb%20%26%20%C4%8D")
    #expect(c.resolve("/videos/1/master.m3u8?a=b")?.absoluteString == "https://doma.example/jf/videos/1/master.m3u8?a=b")
    #expect(!c.authorization.contains("Mac \"X\"") && c.authorization.contains("Token=\"TAJNE\""))
}

@Test func itemDecoding() throws {
    let i: Item = try decode(#"{"Id":"1","Name":"Zprávy","Type":"TvChannel","ImageTags":{"Primary":"t"},"CurrentProgram":{"Id":"2","Type":"Program","StartDate":"2025-12-22T19:00:00.0000000Z","EndDate":"2025-12-22T20:00:00.0000000Z"},"Trickplay":{"Src":{"320":{"Width":320,"Height":180,"TileWidth":10,"TileHeight":10,"ThumbnailCount":5,"Interval":10000}}}}"#)
    #expect(i.isChannel && i.imageTags?["Primary"] == "t" && i.trickplay?["Src"]?["320"]?.width == 320)
    #expect(i.currentProgram?.value.progress(at: Date(timeIntervalSince1970: 1_766_431_800)) == 0.5)
}

private func source(_ s: String) throws -> MediaSource { try decode(s) }
private let film = try! decode(#"{"Id":"f","Type":"Movie","MediaType":"Video"}"#, Item.self)
private let channel = try! decode(#"{"Id":"k","Type":"TvChannel","MediaType":"Video"}"#, Item.self)

@Test func directPlayUsesOwnServer() throws {
    let s = try source(#"{"Id":"s","Container":"mkv","SupportsDirectPlay":true,"ETag":"e","MediaStreams":[{"Index":2,"Type":"Subtitle","DeliveryMethod":"External","DeliveryUrl":"/a.srt","IsExternal":true},{"Index":3,"Type":"Subtitle","DeliveryMethod":"External","DeliveryUrl":"/b.srt"}]}"#)
    let p = try c.makePlan(item: film, source: s, session: "ps")
    #expect(p.method == .directPlay && p.url.path == "/jf/Videos/f/stream" && p.url.query!.contains("static=true"))
    #expect(!p.url.absoluteString.contains("TAJNE") && p.headers.first!.contains("TAJNE"))
    #expect(p.subtitles.map(\.index) == [2])
}

@Test func liveTV() throws {
    // Cizí HLS se přehrává ze zdroje a náš token se k němu nesmí dostat.
    let hls = try source(#"{"Id":"s","Path":"https://tv.example/live.m3u8","Container":"hls","SupportsDirectPlay":true,"LiveStreamId":"l","RequiredHttpHeaders":{"User-Agent":"X"}}"#)
    let a = try c.makePlan(item: channel, source: hls, session: nil)
    #expect(a.url.host == "tv.example" && a.headers == ["User-Agent: X"])
    // Tuner sdílený serverem má lokální adresu serveru, jde se přes něj.
    let ts = try source(#"{"Id":"s","Path":"http://127.0.0.1:8096/LiveTv/LiveStreamFiles/x/stream.ts","Container":"ts","SupportsDirectStream":true,"LiveStreamId":"l"}"#)
    let b = try c.makePlan(item: channel, source: ts, session: nil)
    #expect(b.url.host == "doma.example" && b.url.query!.contains("liveStreamId=l"))
}

@Test func transcodeFallback() throws {
    let s = try source(#"{"Id":"s","SupportsDirectPlay":true,"SupportsTranscoding":true,"TranscodingUrl":"/videos/f/master.m3u8?ApiKey=1"}"#)
    #expect(try c.makePlan(item: film, source: s, session: nil, forceTranscode: true).method == .transcode)
    #expect(throws: JellyfinError.self) { try c.makePlan(item: film, source: try source(#"{"Id":"s"}"#), session: nil) }
}

@Test func bookAuthor() throws {
    func a(_ s: String) throws -> String? { try decode(s, Item.self).author(library: "Knihy") }
    #expect(try a(#"{"Id":"1","Type":"Book","Name":"R.U.R.","Path":"/d/Knihy/x/rur.epub","People":[{"Name":"Karel Čapek","Type":"Author"}]}"#) == "Karel Čapek")
    #expect(try a(#"{"Id":"1","Type":"Book","Name":"Krakatit","Path":"/d/Knihy/Karel Čapek/Krakatit.epub"}"#) == "Karel Čapek")
    #expect(try a(#"{"Id":"1","Type":"Book","Name":"Krakatit","Path":"D:\\Knihy\\Karel Čapek\\Krakatit\\Krakatit.epub"}"#) == "Karel Čapek")
    #expect(try a(#"{"Id":"1","Type":"Book","Name":"Krakatit","Path":"/d/Knihy/Krakatit.epub"}"#) == nil)
}

@Test func collections() throws {
    func ok(_ s: String) throws -> Bool { try decode(s, Item.self).isDeletableCollection }
    #expect(try ok(#"{"Id":"1","Type":"BoxSet","CanDelete":true,"Path":"/config/data/collections/Matrix [boxset]"}"#))
    #expect(try ok(#"{"Id":"1","Type":"BoxSet","CanDelete":true,"Path":"C:\\ProgramData\\Jellyfin\\Server\\data\\collections\\Matrix [boxset]"}"#))
    // Složka přímo v knihovně obsahuje filmy, ty se smazat nesmí.
    #expect(try !ok(#"{"Id":"1","Type":"BoxSet","CanDelete":true,"Path":"/media/Filmy/Matrix [boxset]"}"#))
    #expect(try !ok(#"{"Id":"1","Type":"BoxSet","CanDelete":true}"#))
    #expect(try !ok(#"{"Id":"1","Type":"Movie","CanDelete":true,"Path":"/x/collections/a.mkv"}"#))
    func may(_ s: String) throws -> Bool { try decode(s, UserInfo.Policy.self).canManageCollections }
    #expect(try may(#"{"IsAdministrator":true,"EnableCollectionManagement":false}"#))
    #expect(try !may(#"{"IsAdministrator":false,"EnableCollectionManagement":false}"#))
    #expect(try may("{}"))
}

@Test func socket() throws {
    let r = c.socketRequest
    #expect(r.url?.absoluteString == "wss://doma.example/jf/socket?deviceId=d1")
    #expect(r.value(forHTTPHeaderField: "Authorization")?.contains("TAJNE") == true)
    let (t, d) = try #require(JellyfinClient.parseMessage(Data(#"{"MessageType":"GeneralCommand","Data":{"Name":"SetVolume","Arguments":{"Volume":"7"}}}"#.utf8)))
    let g = try JellyfinClient.decoder.decode(GeneralCommand.self, from: d)
    #expect(t == "GeneralCommand" && g.name == "SetVolume" && g.argument("Volume") == "7" && g.argument("Jiny") == nil)
    #expect(JellyfinClient.parseMessage(Data(#"{"MessageType":"KeepAlive"}"#.utf8))?.0 == "KeepAlive")
    #expect(JellyfinClient.parseMessage(Data("nesmysl".utf8)) == nil)
}

@Test func serverClock() {
    var k = ServerClock()
    #expect(!k.isReady && k.offset == 0)
    k.add(100, 105.4, 105.4, 101)   // pomalá, nesouměrná odezva
    k.add(200, 205.05, 205.05, 200.1)
    #expect(abs(k.offset - 5) < 0.001 && abs(k.ping - 0.05) < 0.001)
    let s = Date(timeIntervalSince1970: 1000)
    #expect(abs(k.local(s).timeIntervalSince1970 - 995) < 0.001 && abs(k.server(k.local(s)).timeIntervalSince(s)) < 0.001)
}

@Test func syncMessages() throws {
    let when = Date(timeIntervalSince1970: 1_766_430_000)
    func cmd(_ n: String) throws -> SyncCommand { try decode(#"{"GroupId":"g","PlaylistItemId":"p","When":"2025-12-22T19:00:00.0000000Z","PositionTicks":100000000,"Command":"\#(n)"}"#) }
    #expect(try cmd("Unpause").position(at: when.addingTimeInterval(3)) == 13)
    #expect(try cmd("Unpause").position(at: when.addingTimeInterval(-3)) == 10)
    #expect(try cmd("Pause").position(at: when.addingTimeInterval(3)) == 10)
    func up(_ s: String) -> SyncUpdate? { SyncUpdate(Data(s.utf8)) }
    guard case .queue(let q)? = up(#"{"GroupId":"g","Type":"PlayQueue","Data":{"Reason":"NewPlaylist","LastUpdate":"2025-12-22T19:00:00Z","Playlist":[{"ItemId":"a","PlaylistItemId":"p"}],"PlayingItemIndex":0,"StartPositionTicks":0,"IsPlaying":true}}"#) else { Issue.record("fronta"); return }
    #expect(q.playlist == [.init(itemId: "a", playlistItemId: "p")])
    guard case .state("Waiting")? = up(#"{"Type":"StateUpdate","Data":{"State":"Waiting","Reason":"Seek"}}"#) else { Issue.record("stav"); return }
    guard case .userJoined("druhy")? = up(#"{"Type":"UserJoined","Data":"druhy"}"#) else { Issue.record("uživatel"); return }
    #expect(up(#"{"Type":"Neznamy","Data":null}"#) == nil && up("x") == nil)
}

@Test func batchesAndKinds() throws {
    let ids = (0..<120).map(String.init), parts = JellyfinClient.chunks(ids)
    #expect(parts.count == 3 && parts.joined(separator: ",").split(separator: ",").map(String.init) == ids && JellyfinClient.chunks([]).isEmpty)
    func hdr(_ r: String) throws -> Bool { try decode(#"{"Id":"1","Type":"Movie","MediaStreams":[{"Index":0,"Type":"Video","VideoRange":"\#(r)"}]}"#, Item.self).isHDR }
    #expect(try hdr("HDR") && !hdr("SDR"))
    #expect(film.isDownloadable && film.fitsPlaylist && !channel.isDownloadable && !channel.fitsPlaylist)
}
