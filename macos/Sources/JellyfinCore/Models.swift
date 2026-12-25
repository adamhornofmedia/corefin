import Foundation

public let ticksPerSecond: Double = 10_000_000

public struct ItemsResult<T: Decodable & Sendable>: Decodable, Sendable {
    public var items: [T]
    public var totalRecordCount: Int?
}

public struct PublicInfo: Codable, Sendable {
    public var serverName: String?
    public var version: String?
    public var id: String?
}

public struct UserInfo: Codable, Sendable {
    public struct Configuration: Codable, Sendable {
        public var audioLanguagePreference: String?
        public var subtitleLanguagePreference: String?
        /// Default, Smart, Always, OnlyForced, None
        public var subtitleMode: String?
        public var enableNextEpisodeAutoPlay: Bool?
    }
    public struct Policy: Codable, Sendable {
        public var enableLiveTvAccess: Bool?
        public var enableLiveTvManagement: Bool?
        public var isAdministrator: Bool?
        public var enableCollectionManagement: Bool?
        public var enableContentDownloading: Bool?
        /// CreateAndJoinGroups, JoinGroups, None
        public var syncPlayAccess: String?
        /// Starší servery právo na kolekce neznají a dovolí je každému.
        public var canManageCollections: Bool { isAdministrator == true || enableCollectionManagement != false }
    }
    public var id: String
    public var name: String
    public var configuration: Configuration?
    public var policy: Policy?
}

public struct Culture: Decodable, Sendable {
    public var name: String?
    public var twoLetterISOLanguageName: String?
    public var threeLetterISOLanguageName: String?
}

public struct AuthResult: Decodable, Sendable {
    public var user: UserInfo
    public var accessToken: String
    public var serverId: String?
}

public struct QuickConnectState: Decodable, Sendable {
    public var authenticated: Bool
    public var secret: String
    public var code: String
}

public struct UserData: Codable, Hashable, Sendable {
    public var playbackPositionTicks: Int64?
    public var playedPercentage: Double?
    public var unplayedItemCount: Int?
    public var isFavorite: Bool?
    public var played: Bool?
    public var lastPlayedDate: Date?
    public init() {}
}

public struct Person: Codable, Hashable, Sendable {
    public var name: String?
    public var id: String?
    public var role: String?
    public var type: String?
    public var primaryImageTag: String?
}

public struct NameId: Codable, Hashable, Sendable {
    public var name: String?
    public var id: String?
}

public struct Chapter: Codable, Hashable, Sendable {
    public var startPositionTicks: Int64
    public var name: String?
}

public struct TrickplayInfo: Codable, Hashable, Sendable {
    public var width: Int
    public var height: Int
    public var tileWidth: Int
    public var tileHeight: Int
    public var thumbnailCount: Int
    public var interval: Int
}

public struct MediaStream: Codable, Hashable, Sendable {
    public var index: Int
    public var type: String
    public var codec: String?
    public var language: String?
    public var title: String?
    public var displayTitle: String?
    public var isExternal: Bool?
    public var isDefault: Bool?
    public var isForced: Bool?
    public var deliveryMethod: String?
    public var deliveryUrl: String?
    public var width: Int?
    public var height: Int?
    public var videoRange: String?
    public var videoRangeType: String?
    public var channels: Int?
}

public struct MediaSource: Codable, Hashable, Sendable {
    public var id: String?
    public var name: String?
    public var path: String?
    public var `protocol`: String?
    public var container: String?
    public var size: Int64?
    public var bitrate: Int?
    public var runTimeTicks: Int64?
    public var isRemote: Bool?
    public var isInfiniteStream: Bool?
    public var supportsDirectPlay: Bool?
    public var supportsDirectStream: Bool?
    public var supportsTranscoding: Bool?
    public var transcodingUrl: String?
    public var liveStreamId: String?
    public var eTag: String?
    public var requiredHttpHeaders: [String: String]?
    public var mediaStreams: [MediaStream]?
    public var defaultAudioStreamIndex: Int?
    public var defaultSubtitleStreamIndex: Int?
}

public struct PlaybackInfo: Decodable, Sendable {
    public var mediaSources: [MediaSource]
    public var playSessionId: String?
    public var errorCode: String?
}

/// `BaseItemDto` – Jellyfin tak popisuje úplně všechno: film, album, kanál i pořad v programu.
public struct Item: Codable, Hashable, Identifiable, Sendable {
    public var id: String
    public var name: String?
    public var type: String
    public var mediaType: String?
    public var collectionType: String?
    public var isFolder: Bool?
    public var overview: String?
    public var taglines: [String]?
    public var genres: [String]?
    public var officialRating: String?
    public var communityRating: Double?
    public var productionYear: Int?
    public var premiereDate: Date?
    public var endDate: Date?
    public var startDate: Date?
    public var runTimeTicks: Int64?
    public var indexNumber: Int?
    public var indexNumberEnd: Int?
    public var parentIndexNumber: Int?
    public var seriesId: String?
    public var seriesName: String?
    public var seasonId: String?
    public var seasonName: String?
    public var album: String?
    public var albumId: String?
    public var albumPrimaryImageTag: String?
    public var albumArtist: String?
    public var artists: [String]?
    public var artistItems: [NameId]?
    public var albumArtists: [NameId]?
    public var childCount: Int?
    public var imageTags: [String: String]?
    public var backdropImageTags: [String]?
    public var parentBackdropItemId: String?
    public var parentBackdropImageTags: [String]?
    public var parentThumbItemId: String?
    public var parentThumbImageTag: String?
    public var seriesPrimaryImageTag: String?
    public var primaryImageAspectRatio: Double?
    public var userData: UserData?
    public var people: [Person]?
    public var chapters: [Chapter]?
    public var mediaSources: [MediaSource]?
    public var mediaStreams: [MediaStream]?
    public var trickplay: [String: [String: TrickplayInfo]]?
    public var container: String?
    public var path: String?
    public var canDownload: Bool?
    public var canDelete: Bool?
    /// Místo v playlistu, stejná skladba v něm může být víckrát.
    public var playlistItemId: String?
    public var hasLyrics: Bool?
    public var status: String?
    // Živá TV
    public var channelId: String?
    public var channelName: String?
    public var channelNumber: String?
    public var number: String?
    public var channelType: String?
    public var channelPrimaryImageTag: String?
    public var episodeTitle: String?
    public var isLive: Bool?
    public var isMovie: Bool?
    public var isSeries: Bool?
    public var isNews: Bool?
    public var isSports: Bool?
    public var isKids: Bool?
    public var timerId: String?
    public var seriesTimerId: String?

    /// `CurrentProgram` je zase Item; pole místo hodnoty kvůli rekurzi ve structu.
    public var currentProgram: Box<Item>?
}

extension Item {
    public var title: String { name ?? String(localized: "Bez názvu") }
    public var isAudio: Bool { mediaType == "Audio" || type == "Audio" || type == "AudioBook" }
    public var isChannel: Bool { type == "TvChannel" || type == "LiveTvChannel" }
    public var isProgram: Bool { type == "Program" || type == "LiveTvProgram" }
    public var isPhoto: Bool { type == "Photo" }
    public var isBook: Bool { type == "Book" }
    public var isHDR: Bool { (mediaStreams ?? mediaSources?.first?.mediaStreams ?? []).contains { $0.type == "Video" && $0.videoRange == "HDR" } }
    public var fitsPlaylist: Bool {
        ["Movie", "Series", "Season", "Episode", "Video", "MusicVideo", "Audio", "MusicAlbum", "MusicArtist"].contains(type)
    }
    public var isDownloadable: Bool { ["Movie", "Episode", "Video", "MusicVideo", "Audio"].contains(type) }
    public var fitsCollection: Bool {
        ["Movie", "Series", "Season", "Episode", "Video", "MusicVideo", "MusicAlbum", "MusicArtist", "Book", "AudioBook"].contains(type)
    }
    /// Kolekci založenou na serveru lze smazat bez obav. Složka „[boxset]“ v knihovně ale obsahuje samotné filmy a smazaly by se s ní.
    public var isDeletableCollection: Bool {
        type == "BoxSet" && canDelete == true && (path ?? "").split(whereSeparator: { $0 == "/" || $0 == "\\" }).dropLast().last == "collections"
    }
    /// Autor z metadat, jinak ze složky (Autor/Kniha.epub nebo Autor/Kniha/Kniha.epub).
    public func author(library: String? = nil) -> String? {
        let named = (people ?? []).filter { $0.type == "Author" }.compactMap(\.name)
        if !named.isEmpty { return named.joined(separator: ", ") }
        if let a = albumArtist, !a.isEmpty { return a }
        guard let path else { return nil }
        let parts = path.split(whereSeparator: { $0 == "/" || $0 == "\\" }).map(String.init)
        guard parts.count >= 3 else { return nil }
        let file = parts[parts.count - 1], base = file.lastIndex(of: ".").map { String(file[..<$0]) } ?? file
        var folder = parts[parts.count - 2]
        if folder == title || folder == base { folder = parts[parts.count - 3] }
        return folder == library ? nil : folder
    }
    public var isContainer: Bool {
        isFolder == true || ["Series", "Season", "MusicAlbum", "MusicArtist", "BoxSet", "Playlist", "Folder", "PhotoAlbum", "CollectionFolder"].contains(type)
    }
    public var seconds: Double? { runTimeTicks.map { Double($0) / ticksPerSecond } }
    public var channelNo: String? { channelNumber ?? number }

    public func progress(at now: Date = Date()) -> Double? {
        guard let s = startDate, let e = endDate, e > s else { return nil }
        return min(1, max(0, now.timeIntervalSince(s) / e.timeIntervalSince(s)))
    }

    /// „S01E04“, u dvojdílů „S01E04–05“.
    public var episodeCode: String? {
        guard type == "Episode", let e = indexNumber else { return nil }
        let base = parentIndexNumber.map { String(format: "S%02dE%02d", $0, e) } ?? String(format: "E%02d", e)
        return indexNumberEnd.map { base + String(format: "–%02d", $0) } ?? base
    }
}

/// Odkaz na hodnotu, aby šel struct vložit sám do sebe.
public final class Box<T: Codable & Hashable & Sendable>: Codable, Hashable, Sendable {
    public let value: T
    public init(_ v: T) { value = v }
    public init(from d: Decoder) throws { value = try T(from: d) }
    public func encode(to e: Encoder) throws { try value.encode(to: e) }
    public static func == (a: Box, b: Box) -> Bool { a.value == b.value }
    public func hash(into h: inout Hasher) { h.combine(value) }
}

public struct MediaSegment: Decodable, Sendable, Hashable {
    public init(type: String?, startTicks: Int64, endTicks: Int64) { self.type = type; self.startTicks = startTicks; self.endTicks = endTicks }
    public var type: String?
    public var startTicks: Int64
    public var endTicks: Int64
    public var start: Double { Double(startTicks) / ticksPerSecond }
    public var end: Double { Double(endTicks) / ticksPerSecond }
}

public struct LyricLine: Decodable, Sendable, Hashable {
    public var text: String?
    public var start: Int64?
}
struct LyricsResult: Decodable { var lyrics: [LyricLine] }

public struct TimerInfo: Decodable, Sendable, Identifiable, Hashable {
    public var id: String
    public var name: String?
    public var channelName: String?
    public var channelId: String?
    public var programId: String?
    public var overview: String?
    public var status: String?
    public var startDate: Date?
    public var endDate: Date?
    public var seriesTimerId: String?
}

public struct LibraryFilters: Decodable, Sendable {
    public struct Language: Decodable, Sendable, Hashable { public var name: String?; public var value: String }
    public var genres: [NameId]?
    /// Starší servery je neposílají, filtr podle jazyka se pak nenabízí.
    public var audioLanguages: [Language]?
    public var subtitleLanguages: [Language]?
}
