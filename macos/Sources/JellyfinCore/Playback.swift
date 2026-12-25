import Foundation

/// Co přesně pustit do přehrávače.
public struct StreamPlan: Sendable {
    public enum Method: String, Sendable { case directPlay = "DirectPlay", directStream = "DirectStream", transcode = "Transcode" }
    public struct ExternalSubtitle: Sendable { public var url: URL; public var title: String; public var language: String?; public var index: Int
        public init(url: URL, title: String, language: String?, index: Int) { self.url = url; self.title = title; self.language = language; self.index = index }
    }

    public var url: URL
    public var method: Method
    /// Hlavičky pro přehrávač. Přihlašovací token se posílá jen vlastnímu serveru, nikdy cizí adrese vysílání.
    public var headers: [String]
    public var source: MediaSource
    public var playSessionId: String?
    public var subtitles: [ExternalSubtitle]
    public init(url: URL, method: Method, headers: [String], source: MediaSource, playSessionId: String?, subtitles: [ExternalSubtitle]) {
        self.url = url; self.method = method; self.headers = headers; self.source = source; self.playSessionId = playSessionId; self.subtitles = subtitles
    }
}

extension JellyfinClient {
    public struct PlaybackOptions: Sendable {
        public var maxBitrate: Int?
        public var forceTranscode = false
        /// Vždycky HLS ze serveru. Obraz se nepřekóduje, když ho profil zařízení zná.
        public var hlsOnly = false
        public var mediaSourceId: String?
        public var audioIndex: Int?
        public var subtitleIndex: Int?
        public var startTicks: Int64 = 0
        public init() {}
    }

    public func plan(for item: Item, profile: Data, options o: PlaybackOptions) async throws -> StreamPlan {
        var p = try JSONSerialization.jsonObject(with: profile) as? [String: Any] ?? [:]
        let bitrate = o.maxBitrate ?? 1_000_000_000
        p["MaxStreamingBitrate"] = bitrate
        var body: [String: Any] = ["UserId": userId, "DeviceProfile": p, "MaxStreamingBitrate": bitrate, "AutoOpenLiveStream": true,
                                   "StartTimeTicks": o.startTicks, "EnableDirectPlay": !o.forceTranscode && !o.hlsOnly,
                                   "EnableDirectStream": !o.forceTranscode && !o.hlsOnly,
                                   "EnableTranscoding": true, "AllowVideoStreamCopy": !o.forceTranscode, "AllowAudioStreamCopy": true]
        if let v = o.mediaSourceId { body["MediaSourceId"] = v }
        if let v = o.audioIndex { body["AudioStreamIndex"] = v }
        if let v = o.subtitleIndex { body["SubtitleStreamIndex"] = v }
        let info = try Self.decoder.decode(PlaybackInfo.self, from: await raw("POST", "/Items/\(item.id)/PlaybackInfo", json: body))
        if let e = info.errorCode { throw JellyfinError.playback(Self.explain(e)) }
        guard let s = info.mediaSources.first(where: { $0.id == o.mediaSourceId }) ?? info.mediaSources.first else {
            throw JellyfinError.playback(String(localized: "Server k této položce nemá žádný soubor ani stream."))
        }
        return try makePlan(item: item, source: s, session: info.playSessionId, forceTranscode: o.forceTranscode || o.hlsOnly)
    }

    static func explain(_ code: String) -> String {
        switch code {
        case "NotAllowed": String(localized: "Tento účet nemá povolené přehrávání této položky.")
        case "NoCompatibleStream": String(localized: "Server nenašel stream, který by šel přehrát.")
        case "RateLimitExceeded": String(localized: "Je využitý maximální počet současných streamů nebo tunerů.")
        default: String(localized: "Server přehrání odmítl (\(code)).")
        }
    }

    public func makePlan(item: Item, source s: MediaSource, session: String?, forceTranscode: Bool = false) throws -> StreamPlan {
        let own = ["Authorization: \(authorization)"]
        let direct = !forceTranscode && (s.supportsDirectPlay == true || s.supportsDirectStream == true)
        let subs = (s.mediaStreams ?? []).compactMap { m -> StreamPlan.ExternalSubtitle? in
            guard m.type == "Subtitle", m.deliveryMethod == "External", let d = m.deliveryUrl, let u = resolve(d) else { return nil }
            // Při přímém přehrávání už vložené titulky v souboru jsou.
            if direct && m.isExternal != true { return nil }
            return .init(url: u, title: m.displayTitle ?? m.title ?? String(localized: "Titulky"), language: m.language, index: m.index)
        }
        if direct {
            // HLS playlist nejde protáhnout přes /stream (relativní segmenty), bere se přímo ze zdroje.
            if let path = s.path, let u = URL(string: path), u.scheme?.hasPrefix("http") == true, !Self.isLoopback(u),
               s.container == "hls" || u.pathExtension.lowercased().hasPrefix("m3u") {
                return StreamPlan(url: u, method: .directPlay, headers: (s.requiredHttpHeaders ?? [:]).map { "\($0): \($1)" },
                                  source: s, playSessionId: session, subtitles: subs)
            }
            let kind = item.isAudio ? "Audio" : "Videos"
            let u = url("/\(kind)/\(item.id)/stream", ["static": "true", "mediaSourceId": s.id, "tag": s.eTag, "liveStreamId": s.liveStreamId,
                                                      "playSessionId": session, "deviceId": identity.deviceId])
            return StreamPlan(url: u, method: s.supportsDirectPlay == true ? .directPlay : .directStream, headers: own,
                              source: s, playSessionId: session, subtitles: subs)
        }
        guard let t = s.transcodingUrl, let u = resolve(t) else {
            throw JellyfinError.playback(String(localized: "Server tuto položku neumí poslat ani převést. Účet možná nemá povolené překódování."))
        }
        return StreamPlan(url: u, method: .transcode, headers: own, source: s, playSessionId: session, subtitles: subs)
    }

    public static func isLoopback(_ u: URL) -> Bool {
        guard let h = u.host else { return true }
        return h == "localhost" || h == "::1" || h.hasPrefix("127.")
    }

    public enum Report: String, Sendable { case start = "", progress = "/Progress", stopped = "/Stopped" }

    /// Vrátí, jestli se hlášení k serveru dostalo.
    @discardableResult
    public func report(_ kind: Report, item: Item, plan: StreamPlan, position: Double, paused: Bool, volume: Int, muted: Bool) async -> Bool {
        var b: [String: Any] = ["ItemId": item.id, "PositionTicks": Int64(max(0, position) * ticksPerSecond), "PlayMethod": plan.method.rawValue]
        if let v = plan.source.id { b["MediaSourceId"] = v }
        if let v = plan.playSessionId { b["PlaySessionId"] = v }
        if let v = plan.source.liveStreamId { b["LiveStreamId"] = v }
        if kind != .stopped {
            b["CanSeek"] = true; b["IsPaused"] = paused; b["IsMuted"] = muted; b["VolumeLevel"] = min(100, volume)
        }
        let sent = (try? await raw("POST", "/Sessions/Playing" + kind.rawValue, json: b)) != nil
        if kind == .stopped, plan.method == .transcode {
            _ = try? await raw("DELETE", "/Videos/ActiveEncodings", ["deviceId": identity.deviceId, "playSessionId": plan.playSessionId])
        }
        return sent
    }

    public func closeLiveStream(_ id: String) async { _ = try? await raw("POST", "/LiveStreams/Close", ["liveStreamId": id]) }
}
