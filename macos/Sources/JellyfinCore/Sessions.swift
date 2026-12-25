import Foundation

// MARK: Ovládání na dálku

public struct SessionInfo: Decodable, Sendable, Identifiable {
    public struct State: Decodable, Sendable {
        public var positionTicks: Int64?
        public var canSeek: Bool?
        public var isPaused: Bool?
        public var isMuted: Bool?
        public var volumeLevel: Int?
    }
    public var id: String
    public var userName: String?
    public var client: String?
    public var deviceName: String?
    public var deviceId: String?
    public var supportsRemoteControl: Bool?
    public var supportedCommands: [String]?
    public var playState: State?
    public var nowPlayingItem: Item?
}

public struct PlayRequest: Decodable, Sendable {
    public var itemIds: [String]?
    public var startPositionTicks: Int64?
    public var startIndex: Int?
    public var playCommand: String?
}
public struct PlaystateRequest: Decodable, Sendable {
    public var command: String
    public var seekPositionTicks: Int64?
}
public struct GeneralCommand: Decodable, Sendable {
    public var name: String
    private var values: [String: String?]?
    enum CodingKeys: String, CodingKey { case name, values = "arguments" }
    /// Server posílá názvy parametrů s velkým písmenem, dekodér je zmenšuje.
    public func argument(_ k: String) -> String? { values?.first { $0.key.lowercased() == k.lowercased() }?.value ?? nil }
}

extension JellyfinClient {
    public static let remoteCommands = ["VolumeUp", "VolumeDown", "Mute", "Unmute", "ToggleMute", "SetVolume", "DisplayMessage", "ToggleFullscreen"]

    public func announce(controllable: Bool) async throws {
        try await raw("POST", "/Sessions/Capabilities/Full", json: ["PlayableMediaTypes": ["Audio", "Video"], "SupportsMediaControl": controllable,
                                                                   "SupportedCommands": controllable ? Self.remoteCommands : []])
    }
    /// Zařízení, která tenhle účet smí ovládat, kromě tohohle Macu.
    public func controllableSessions() async throws -> [SessionInfo] {
        try await get("/Sessions", ["controllableByUserId": userId, "activeWithinSeconds": "960"], as: [SessionInfo].self)
            .filter { $0.deviceId != identity.deviceId && $0.supportsRemoteControl == true }
    }
    public func remotePlay(_ session: String, ids: [String], from ticks: Int64) async throws {
        try await raw("POST", "/Sessions/\(session)/Playing", ["playCommand": "PlayNow", "itemIds": ids.joined(separator: ","), "startPositionTicks": "\(ticks)"])
    }
    public func remoteState(_ session: String, _ command: String, seek: Int64? = nil) async throws {
        try await raw("POST", "/Sessions/\(session)/Playing/\(command)", ["seekPositionTicks": seek.map(String.init)])
    }
    public func remoteCommand(_ session: String, _ name: String, _ arguments: [String: String] = [:]) async throws {
        try await raw("POST", "/Sessions/\(session)/Command", json: ["Name": name, "Arguments": arguments])
    }
}

// MARK: Společné sledování

public struct SyncGroup: Decodable, Sendable, Identifiable {
    public var groupId: String
    public var groupName: String?
    public var state: String?
    public var participants: [String]?
    public var id: String { groupId }
}
public struct SyncCommand: Decodable, Sendable, Equatable {
    public var groupId: String
    public var playlistItemId: String?
    public var when: Date
    public var positionTicks: Int64?
    /// Unpause, Pause, Stop, Seek
    public var command: String
    /// Kde má přehrávání být v daném okamžiku (čas serveru).
    public func position(at server: Date) -> Double {
        let p = Double(positionTicks ?? 0) / ticksPerSecond
        return command == "Unpause" ? p + max(0, server.timeIntervalSince(when)) : p
    }
}
public struct SyncQueue: Decodable, Sendable {
    public struct Entry: Decodable, Sendable, Equatable { public var itemId: String; public var playlistItemId: String }
    public var reason: String
    public var lastUpdate: Date
    public var playlist: [Entry]
    public var playingItemIndex: Int
    public var startPositionTicks: Int64?
    public var isPlaying: Bool?
}
public enum SyncUpdate: Sendable {
    case joined(SyncGroup), left, missing, denied
    case userJoined(String), userLeft(String)
    case state(String)
    case queue(SyncQueue)

    public init?(_ d: Data) {
        struct Head: Decodable { var type: String }
        struct Body<T: Decodable>: Decodable { var data: T }
        struct State: Decodable { var state: String }
        let dec = JellyfinClient.decoder
        func body<T: Decodable>(_: T.Type) -> T? { try? dec.decode(Body<T>.self, from: d).data }
        guard let h = try? dec.decode(Head.self, from: d) else { return nil }
        switch h.type {
        case "GroupJoined": guard let g = body(SyncGroup.self) else { return nil }; self = .joined(g)
        case "GroupLeft": self = .left
        case "NotInGroup", "GroupDoesNotExist": self = .missing
        case "LibraryAccessDenied": self = .denied
        case "UserJoined": self = .userJoined(body(String.self) ?? "")
        case "UserLeft": self = .userLeft(body(String.self) ?? "")
        case "StateUpdate": guard let s = body(State.self) else { return nil }; self = .state(s.state)
        case "PlayQueue": guard let q = body(SyncQueue.self) else { return nil }; self = .queue(q)
        default: return nil
        }
    }
}

extension JellyfinClient {
    static func preciseString(_ d: Date) -> String { d.formatted(Date.ISO8601FormatStyle(includingFractionalSeconds: true)) }

    public func syncGroups() async throws -> [SyncGroup] { try await get("/SyncPlay/List") }
    public func sync(_ action: String, _ json: [String: any Sendable]? = nil) async throws { try await raw("POST", "/SyncPlay/" + action, json: json) }
    /// Hlásí skupině, že je tenhle přehrávač připravený (nebo že čeká na data).
    public func syncReady(_ ready: Bool, at server: Date, position: Double, playing: Bool, entry: String) async throws {
        try await sync(ready ? "Ready" : "Buffering", ["When": Self.preciseString(server), "PositionTicks": Int64(max(0, position) * ticksPerSecond), "IsPlaying": playing, "PlaylistItemId": entry])
    }
    public func measure(_ clock: inout ServerClock) async throws {
        struct R: Decodable { var requestReceptionTime: Date; var responseTransmissionTime: Date }
        let a = Date()
        let r: R = try await get("/GetUtcTime")
        clock.add(a.timeIntervalSince1970, r.requestReceptionTime.timeIntervalSince1970, r.responseTransmissionTime.timeIntervalSince1970, Date().timeIntervalSince1970)
    }
}
