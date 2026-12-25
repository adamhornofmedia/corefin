import AppKit
import JellyfinCore
import MediaPlayer
import Observation

/// Fronta a stav přehrávání. Jeden přehrávač pro video, hudbu i televizi.
@MainActor @Observable
final class Player {
    private(set) var queue: [Item] = []
    private(set) var index = 0
    private(set) var plan: StreamPlan?
    private(set) var tracks: [Track] = []
    private(set) var segments: [MediaSegment] = []
    private(set) var details: Item?
    private(set) var loading = false
    private(set) var buffering = false
    private(set) var paused = false
    private(set) var duration = 0.0
    private(set) var position = 0.0
    private(set) var cachedUntil = 0.0
    var error: String?
    /// Otevřené okno s obrazem.
    var videoOpen = false { didSet { if oldValue != videoOpen { placeWindow() } } }
    /// Obraz je v malém okně nad ostatními aplikacemi.
    var mini = false { didSet { if oldValue != mini { placeWindow() } } }
    // Nastaví je hlavní okno při startu, fungují i po jeho zavření.
    @ObservationIgnored var showWindow: (() -> Void)?
    @ObservationIgnored var hideWindow: (() -> Void)?
    @ObservationIgnored var showMini: ((Bool) -> Void)?
    private func placeWindow() {
        let small = videoOpen && mini
        // Obraz může být jen na jednom místě, nejdřív se proto otevře nové a pak zavře staré.
        if small { showMini?(true); hideWindow?() } else {
            if videoOpen { showWindow?() } else { hideWindow?() }
            showMini?(false)
        }
    }
    var repeatAll = false
    var rate = 1.0 { didSet { engine?.set("speed", String(rate)); if airPlay { cast.setRate(rate) } } }
    var volume = UserDefaults.standard.object(forKey: "volume") as? Double ?? 100 {
        didSet { engine?.set("volume", String(volume)); cast.player.volume = Float(min(1, volume / 100)); UserDefaults.standard.set(volume, forKey: "volume") }
    }
    var muted = false { didSet { engine?.set("mute", muted ? "yes" : "no"); cast.player.isMuted = muted } }
    /// nil = originál bez omezení
    var maxBitrate: Int? = UserDefaults.standard.object(forKey: "maxBitrate") as? Int {
        didSet { UserDefaults.standard.set(maxBitrate, forKey: "maxBitrate") }
    }

    /// Hraje AVPlayer místo mpv.
    private(set) var airPlay = false
    /// Obraz je opravdu na jiném zařízení.
    private(set) var casting = false
    private(set) var pickingRoute = false

    @ObservationIgnored private(set) var engine: MPVEngine?
    @ObservationIgnored private(set) lazy var cast = makeCast()
    @ObservationIgnored private var returnTask: Task<Void, Never>?
    @ObservationIgnored private var airPlayProfile = Data()
    @ObservationIgnored private var holdPaused = false
    @ObservationIgnored private var skipped = Set<MediaSegment>()
    @ObservationIgnored weak var app: AppModel?
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var started = false
    @ObservationIgnored private var triedTranscode = false
    @ObservationIgnored private var audioChoice: Int?
    @ObservationIgnored private var subtitleChoice: Int?
    @ObservationIgnored private var tracksApplied = false
    @ObservationIgnored private var reporter: Timer?
    @ObservationIgnored private var activity: NSObjectProtocol?
    @ObservationIgnored private var profile = Data()

    var current: Item? { queue.indices.contains(index) ? queue[index] : nil }
    var isLive: Bool { current?.isChannel == true }
    var isVideo: Bool { current.map { !$0.isAudio } ?? false }
    var isTranscoding: Bool { plan?.method == .transcode }
    var hasNext: Bool { index + 1 < queue.count || (repeatAll && queue.count > 1) }
    var hasPrevious: Bool { index > 0 }
    var activeSegment: MediaSegment? {
        segments.first { ["Intro", "Recap", "Outro", "Commercial", "Preview"].contains($0.type ?? "") && position >= $0.start && position < $0.end - 1 }
    }

    /// Společné sledování. Ovládání pak jde přes server a sem se vrátí jako příkaz pro celou skupinu.
    private var group: SyncPlay? { app?.sync.active == true ? app?.sync : nil }

    // MARK: Spuštění

    private func makeEngine() -> MPVEngine? {
        if let engine { return engine }
        func resource(_ name: String) -> Data? { Bundle.main.url(forResource: name, withExtension: "json").flatMap { try? Data(contentsOf: $0) } }
        guard let p = resource("device-profile"), let raw = resource("mpv-options"),
              let all = try? JSONSerialization.jsonObject(with: raw) as? [String: Any] else {
            error = String(localized: "V aplikaci chybí nastavení přehrávače. Sestav ji znovu skriptem build.sh.")
            return nil
        }
        profile = p
        airPlayProfile = resource("airplay-profile") ?? p
        var o = all["common"] as? [String: String] ?? [:]
        o.merge(all["macos"] as? [String: String] ?? [:]) { $1 }
        o["volume"] = String(volume)
        for (k, v) in Prefs.mpv { o[k] = v }
        if let c = app?.user?.configuration {
            if let a = c.audioLanguagePreference, !a.isEmpty { o["alang"] = a }
            if let s = c.subtitleLanguagePreference, !s.isEmpty { o["slang"] = s }
        }
        guard let e = MPVEngine(options: o.sorted { $0.key < $1.key }, logPath: ProcessInfo.processInfo.environment["COREFIN_LOG"]) else {
            error = String(localized: "Přehrávač se nepodařilo spustit.")
            return nil
        }
        e.onEvent = { [weak self] ev in MainActor.assumeIsolated { self?.handle(ev) } }
        engine = e
        setupRemoteCommands()
        return e
    }

    func applyPrefs() {
        guard let engine else { return }
        for (k, v) in Prefs.mpv { engine.set(k, v) }
        guard let c = app?.user?.configuration else { return }
        engine.set("alang", c.audioLanguagePreference ?? "")
        engine.set("slang", c.subtitleLanguagePreference ?? "")
    }

    private func makeCast() -> AirPlayOutput {
        let c = AirPlayOutput()
        c.player.volume = Float(min(1, volume / 100))
        c.player.isMuted = muted
        c.onEvent = { [weak self] e in if let self, self.airPlay { self.handle(e) } }
        c.onExternal = { [weak self] on in
            guard let self else { return }
            let ended = self.casting && !on
            self.casting = on
            if on { self.returnTask?.cancel() } else if ended, !self.pickingRoute { self.returnToMac(after: 3) }
        }
        return c
    }

    func play(_ items: [Item], at i: Int = 0, from ticks: Int64? = nil) {
        guard items.indices.contains(i) else { return }
        if let group {
            if items[i].isChannel { app?.alert = String(localized: "Živá TV nejde sledovat společně. Nejdřív skupinu opusť.") } else { group.propose(items, at: i, from: ticks ?? 0) }
            return
        }
        if loading, error == nil, current?.id == items[i].id { return } // druhý klik na totéž
        load(items, at: i, from: ticks)
    }

    /// Spustí frontu přímo tady, bez ohledu na skupinu.
    func load(_ items: [Item], at i: Int, from ticks: Int64?) {
        guard items.indices.contains(i) else { return }
        finishCurrent()
        queue = items
        index = i
        start(at: ticks ?? 0)
    }

    func enqueue(_ items: [Item]) {
        if queue.isEmpty { play(items) } else if let group { group.enqueue(items) } else { queue.append(contentsOf: items) }
    }
    func enqueueNext(_ items: [Item]) {
        if queue.isEmpty || group != nil { enqueue(items) } else { queue.insert(contentsOf: items, at: index + 1) }
    }
    /// Skupina změnila pořadí nebo obsah fronty, hraje se dál.
    func replaceQueue(_ items: [Item], index i: Int) { if items.indices.contains(i) { queue = items; index = i } }

    func jump(to i: Int) {
        guard queue.indices.contains(i) else { return }
        if let group { group.select(i); return }
        finishCurrent()
        index = i
        start(at: 0)
    }

    func next() { if let group { group.step(1) } else if index + 1 < queue.count { jump(to: index + 1) } else if repeatAll, !queue.isEmpty { jump(to: 0) } }
    func previous() { if position > 5 && !isLive || index == 0 { seek(to: 0) } else if let group { group.step(-1) } else { jump(to: index - 1) } }

    func previousChannel() { if index > 0 { jump(to: index - 1) } }

    private func start(at ticks: Int64) {
        triedTranscode = false
        holdPaused = false
        skipped = []
        audioChoice = nil
        subtitleChoice = nil
        rate = isLive ? 1 : rate
        open(at: ticks, sourceId: nil, transcode: false)
    }

    private func open(at ticks: Int64, sourceId: String?, transcode: Bool) {
        guard let item = current, let client = app?.client, let engine = makeEngine() else { return }
        // Ve skupině se čeká na ostatní, spustí to až příkaz ze serveru.
        if let group { holdPaused = true; rate = 1; group.willLoad() }
        generation += 1
        let g = generation
        error = nil; loading = true; buffering = false; started = false; tracksApplied = false
        tracks = []; segments = []; plan = nil; details = nil
        position = Double(ticks) / ticksPerSecond
        duration = item.seconds ?? 0
        cachedUntil = 0
        if isVideo { videoOpen = true } else { airPlay = false }
        let viaAirPlay = airPlay
        if viaAirPlay, JellyfinClient.isLoopback(client.baseURL) {
            fail(String(localized: "Server je připojený přes adresu tohoto Macu (\(client.baseURL.host ?? "localhost")), na tu se televize nedostane. Přihlas se k němu přes jeho adresu v síti."))
            return
        }
        keepAwake(true)
        updateNowPlaying()

        var o = JellyfinClient.PlaybackOptions()
        o.maxBitrate = quality
        o.forceTranscode = transcode
        o.hlsOnly = viaAirPlay
        o.mediaSourceId = sourceId
        o.audioIndex = audioChoice
        o.subtitleIndex = subtitleChoice
        o.startTicks = ticks
        // Stažený soubor má přednost. Když nejde přehrát, zkusí se jako jindy převod na serveru.
        let saved = viaAirPlay || transcode ? nil : app?.downloads.playable(item.id, source: sourceId)
        let profile = viaAirPlay ? airPlayProfile : profile, previous = lastReport, live = isLive
        Task {
            // Server s jediným tunerem nový kanál neotevře, dokud ten starý nepustí.
            if live { await previous?.value }
            guard g == generation else { return }
            do {
                let p = if let saved { saved.plan } else { try await client.plan(for: item, profile: profile, options: o) }
                // Mezitím mohl uživatel přepnout jinam; otevřený tuner se musí vrátit.
                guard g == generation else {
                    if let l = p.source.liveStreamId { await client.closeLiveStream(l) }
                    return
                }
                plan = p
                if viaAirPlay {
                    cast.load(p.url, start: isLive ? 0 : position, subtitles: (subtitleChoice ?? p.source.defaultSubtitleStreamIndex ?? -1) >= 0)
                } else {
                    engine.load(p.url, headers: p.headers, start: isLive ? 0 : position, video: isVideo)
                }
            } catch {
                guard g == generation else { return }
                fail(error.localizedDescription)
            }
        }
        if !isLive {
            Task {
                let s = if let saved { saved.segments } else { (try? await client.segments(item.id)) ?? [] }
                if g == generation { segments = s }
            }
        }
        details = saved?.item
        Task {
            if let d = try? await client.item(item.id), g == generation { details = d }
        }
    }

    private func fail(_ message: String) {
        loading = false
        error = message
        keepAwake(false)
        group?.failed()
    }

    // MARK: Události z mpv

    private func handle(_ e: MPVEngine.Event) {
        switch e {
        case .loaded:
            guard let plan, let engine else { return }
            if !airPlay { for s in plan.subtitles { engine.command("sub-add", s.url.absoluteString, "auto", s.title, s.language ?? "") } }
            engine.set("speed", String(rate))
            started = true
            paused = holdPaused
            holdPaused = false
            if airPlay { if !paused { cast.play(rate: rate) } } else if paused { engine.set("pause", "yes") }
            report(.start)
            reporter?.invalidate()
            reporter = Timer.scheduledTimer(withTimeInterval: 10, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.report(.progress) }
            }
        case .restarted:
            loading = false
            updateNowPlaying()
            group?.playerReady()
        case .ended(let err):
            guard plan != nil else { return }
            if let err {
                // Soubor nebo vysílání nejde otevřít přímo: jednou to zkusit přes překódování na serveru.
                // Přes AirPlay to znamená převést obraz na H.264, které umí každý přijímač.
                if !triedTranscode, plan?.source.supportsTranscoding == true, airPlay || !isTranscoding {
                    triedTranscode = true
                    let at = Int64(position * ticksPerSecond), src = plan?.source.id
                    finishCurrent()
                    open(at: isLive ? 0 : at, sourceId: isLive ? nil : src, transcode: true)
                } else {
                    finishCurrent()
                    fail(airPlay ? String(localized: "Přes AirPlay se to nepodařilo přehrát (\(err)). Televize si video stahuje sama, takže musí na server vidět (VPN ani Tailscale tohoto Macu jí nepomůže).")
                                 : String(localized: "Tohle se nepodařilo přehrát (\(err))."))
                }
            } else if isLive {
                finishCurrent()
                fail(String(localized: "Vysílání skončilo nebo vypadl signál."))
            } else {
                position = duration
                finishCurrent()
                let auto = app?.user?.configuration?.enableNextEpisodeAutoPlay ?? true
                if hasNext && (!isVideo || auto || group != nil) { next() } else { halt() }
            }
        case .number("time-pos", let v):
            if abs(v - position) >= 0.2 { position = v; autoSkip() }
        case .number("duration", let v): if v > 0, !isLive { duration = v }
        case .number("demuxer-cache-time", let v): if abs(v - cachedUntil) >= 1 { cachedUntil = v }
        case .flag("pause", let v): if started { paused = v; report(.progress); updateNowPlaying(); keepAwake(!v) }
        case .flag("paused-for-cache", let v): buffering = v; group?.buffering(v)
        case .tracks(let t):
            tracks = t
            applyServerTracks()
        default: break
        }
    }

    /// Server si pamatuje jazyk i volbu titulků; stopy se párují podle pořadí v souboru.
    private func applyServerTracks() {
        guard !tracksApplied, started, !isTranscoding, let s = plan?.source, let all = s.mediaStreams, !tracks.isEmpty else { return }
        let external = plan?.subtitles ?? []
        guard tracks.filter({ $0.kind == .sub && $0.external }).count >= external.count else { return }
        tracksApplied = true
        func match(_ type: String, _ kind: Track.Kind, _ idx: Int) -> Track? {
            if let n = external.firstIndex(where: { $0.index == idx }), kind == .sub {
                return tracks.filter { $0.kind == .sub && $0.external }.dropFirst(n).first
            }
            guard let n = all.filter({ $0.type == type && $0.isExternal != true }).firstIndex(where: { $0.index == idx }) else { return nil }
            return tracks.filter { $0.kind == kind && !$0.external }.dropFirst(n).first
        }
        if let i = audioChoice ?? s.defaultAudioStreamIndex, let t = match("Audio", .audio, i) { engine?.set("aid", String(t.mpvId)) }
        if let i = subtitleChoice ?? s.defaultSubtitleStreamIndex, i >= 0, let t = match("Subtitle", .sub, i) { engine?.set("sid", String(t.mpvId)) }
        else { engine?.set("sid", "no") }
    }

    /// Opačný směr: která stopa na serveru odpovídá té, co hraje v mpv.
    private func rememberTracks() {
        guard !airPlay, tracksApplied, !isTranscoding, let all = plan?.source.mediaStreams else { return }
        func index(_ type: String, _ kind: Track.Kind) -> Int? {
            let same = tracks.filter { $0.kind == kind }
            guard let t = same.first(where: \.selected), let n = same.filter({ $0.external == t.external }).firstIndex(of: t) else { return nil }
            if t.external { return plan?.subtitles.dropFirst(n).first?.index }
            return all.filter { $0.type == type && $0.isExternal != true }.dropFirst(n).first?.index
        }
        audioChoice = index("Audio", .audio) ?? audioChoice
        subtitleChoice = index("Subtitle", .sub) ?? -1
    }

    // MARK: AirPlay

    /// AVPlayer musí mít při výběru zařízení co hrát, proto přebírá video hned po otevření nabídky.
    func airPlayPickerOpened() {
        guard current != nil, isVideo else { return }
        pickingRoute = true
        returnTask?.cancel()
        if !airPlay { switchOutput(airPlay: true) }
    }

    func airPlayPickerClosed() {
        pickingRoute = false
        // Probuzení televize může chvíli trvat, obraz zatím běží tady.
        if !casting { returnToMac(after: 15) }
    }

    /// Když se obraz na žádné zařízení nedostane, vezme si ho zpátky mpv.
    private func returnToMac(after seconds: Double) {
        returnTask?.cancel()
        returnTask = Task {
            var left = seconds
            while left > 0 {
                try? await Task.sleep(for: .seconds(0.5))
                if Task.isCancelled { return }
                if !loading { left -= 0.5 }
            }
            if airPlay, !casting, !pickingRoute, error == nil { switchOutput(airPlay: false) }
        }
    }

    func switchOutput(airPlay on: Bool) {
        guard on != airPlay, current != nil else { return }
        if on { mini = false }
        if on { rememberTracks() }
        let hold = started ? paused : holdPaused
        let at = Int64(position * ticksPerSecond), src = plan?.source.id
        finishCurrent()
        airPlay = on
        triedTranscode = false
        holdPaused = hold
        open(at: isLive ? 0 : at, sourceId: isLive ? nil : src, transcode: false)
    }

    // MARK: Ovládání

    func togglePause() { setPaused(!paused) }
    func setPaused(_ on: Bool) { if let group { group.requestPause(on) } else { applyPaused(on) } }
    func applyPaused(_ on: Bool) {
        if !airPlay { engine?.set("pause", on ? "yes" : "no") } else if on { cast.player.pause() } else { cast.play(rate: rate) }
    }
    func seek(by s: Double) { if group != nil { seek(to: max(0, position + s)) } else if airPlay { cast.seek(by: s) } else { engine?.command("seek", String(s), "relative") } }
    func seek(to s: Double) { if let group { group.requestSeek(s) } else { applySeek(s) } }
    /// Drobná změna rychlosti, kterou se dohání skupina.
    func nudge(_ r: Double) { if !airPlay { engine?.set("speed", String(r)) } }
    func applySeek(_ s: Double) {
        position = s
        if airPlay { cast.seek(to: s) } else { engine?.command("seek", String(s), "absolute") }
    }
    /// Titulky zvolené na serveru, nil = vypnuté.
    var serverSubtitle: Int? { (subtitleChoice ?? plan?.source.defaultSubtitleStreamIndex).flatMap { $0 >= 0 ? $0 : nil } }
    func select(_ kind: Track.Kind, _ id: Int?) { engine?.set(kind == .audio ? "aid" : "sid", id.map(String.init) ?? "no") }
    func frameStep() { if !airPlay { engine?.command("frame-step") } }

    /// Při překódování posílá server jen jednu zvukovou stopu, takže se musí stream otevřít znovu.
    func selectServerStream(audio: Int? = nil, subtitle: Int? = nil) {
        if let audio { audioChoice = audio }
        if let subtitle { subtitleChoice = subtitle }
        reopen(transcode: !airPlay)
    }
    var quality: Int? { airPlay ? Prefs.airPlayBitrate : maxBitrate }

    /// Konec úseku; za závěrečnými titulky rovnou další díl.
    func skip(_ s: MediaSegment) {
        skipped.insert(s)
        if s.type == "Outro", hasNext { next() } else { seek(to: s.end) }
    }
    private func autoSkip() {
        guard group == nil, started, !loading, !paused, let s = activeSegment, !skipped.contains(s) else { return }
        switch s.type {
        case "Intro", "Recap": if Prefs.skipIntro { skip(s) }
        case "Outro":
            guard Prefs.skipOutro else { return }
            if app?.user?.configuration?.enableNextEpisodeAutoPlay ?? true { skip(s) } else { skipped.insert(s); seek(to: s.end) }
        default: break
        }
    }
    func setQuality(_ bps: Int?) {
        if airPlay { UserDefaults.standard.set(bps ?? 0, forKey: "airPlayBitrate") } else { maxBitrate = bps }
        if current != nil, isVideo { reopen(transcode: false) }
    }
    private func reopen(transcode: Bool) {
        let at = Int64(position * ticksPerSecond), src = plan?.source.id
        finishCurrent()
        open(at: isLive ? 0 : at, sourceId: isLive ? nil : src, transcode: transcode)
    }
    func retry() { reopen(transcode: false) }

    func play(version id: String) {
        let at = Int64(position * ticksPerSecond)
        finishCurrent()
        open(at: at, sourceId: id, transcode: false)
    }

    /// Zavře přehrávač. Ze společného sledování tím odejde jen tenhle Mac.
    func stop() {
        if let group, !queue.isEmpty { group.leave() }
        halt()
    }
    func halt() {
        finishCurrent()
        generation += 1
        returnTask?.cancel(); airPlay = false; pickingRoute = false
        queue = []; index = 0; plan = nil; videoOpen = false; mini = false; error = nil; loading = false; position = 0
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
        MPNowPlayingInfoCenter.default().playbackState = .stopped
    }

    /// Ohlásí serveru konec, tím se uloží pozice a uvolní tuner.
    private func finishCurrent() {
        reporter?.invalidate(); reporter = nil
        keepAwake(false)
        guard let item = current, let p = plan, let client = app?.client else { return }
        plan = nil
        if airPlay { cast.stop() } else { engine?.command("stop") }
        let pos = isLive ? 0 : position, length = duration, live = isLive, wasStarted = started, vol = Int(volume), m = muted, app = app
        started = false
        let work = Task {
            if wasStarted {
                let sent = await client.report(.stopped, item: item, plan: p, position: pos, paused: false, volume: vol, muted: m)
                if !live { app?.downloads.finished(item.id, position: pos, duration: length, sent: sent) }
            }
            if let l = p.source.liveStreamId { await client.closeLiveStream(l) }
            app?.playbackFinished(item)
        }
        lastReport = work
    }
    @ObservationIgnored private var lastReport: Task<Void, Never>?

    /// Před ukončením aplikace počkat, než server dostane poslední pozici.
    func shutdown() async {
        stop()
        await lastReport?.value
        engine?.shutdown()
    }

    private func report(_ kind: JellyfinClient.Report) {
        guard started, let item = current, let p = plan, let client = app?.client else { return }
        let pos = isLive ? 0 : position, pa = paused, v = Int(volume), m = muted
        Task { await client.report(kind, item: item, plan: p, position: pos, paused: pa, volume: v, muted: m) }
    }

    // MARK: Systém

    private func keepAwake(_ on: Bool) {
        if on, activity == nil {
            activity = ProcessInfo.processInfo.beginActivity(options: isVideo && !airPlay ? [.idleDisplaySleepDisabled, .userInitiated] : [.userInitiated], reason: String(localized: "Přehrávání"))
        } else if !on, let a = activity {
            ProcessInfo.processInfo.endActivity(a)
            activity = nil
        }
    }

    private func setupRemoteCommands() {
        let c = MPRemoteCommandCenter.shared()
        func on(_ cmd: MPRemoteCommand, _ f: @escaping @MainActor () -> Void) {
            cmd.addTarget { _ in MainActor.assumeIsolated { f() }; return .success }
        }
        on(c.togglePlayPauseCommand) { [weak self] in self?.togglePause() }
        on(c.playCommand) { [weak self] in self?.setPaused(false) }
        on(c.pauseCommand) { [weak self] in self?.setPaused(true) }
        on(c.nextTrackCommand) { [weak self] in self?.next() }
        on(c.previousTrackCommand) { [weak self] in self?.previous() }
        c.changePlaybackPositionCommand.addTarget { [weak self] e in
            guard let e = e as? MPChangePlaybackPositionCommandEvent else { return .commandFailed }
            MainActor.assumeIsolated { self?.seek(to: e.positionTime) }
            return .success
        }
    }

    private func updateNowPlaying() {
        guard let i = current else { return }
        var d: [String: Any] = [MPMediaItemPropertyTitle: i.title, MPNowPlayingInfoPropertyElapsedPlaybackTime: position,
                                MPNowPlayingInfoPropertyPlaybackRate: paused ? 0 : rate, MPNowPlayingInfoPropertyIsLiveStream: isLive]
        if let a = i.artists?.joined(separator: ", ") ?? i.seriesName ?? i.currentProgram?.value.name { d[MPMediaItemPropertyArtist] = a }
        if let a = i.album { d[MPMediaItemPropertyAlbumTitle] = a }
        if !isLive { d[MPMediaItemPropertyPlaybackDuration] = duration }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = d
        MPNowPlayingInfoCenter.default().playbackState = paused ? .paused : .playing
        guard let u = app?.client?.poster(i, width: 600) else { return }
        let id = i.id
        Task {
            guard let img = await ImageStore.shared.load(u), current?.id == id else { return }
            MPNowPlayingInfoCenter.default().nowPlayingInfo?[MPMediaItemPropertyArtwork] = Self.artwork(img)
        }
    }
    private nonisolated static func artwork(_ img: NSImage) -> MPMediaItemArtwork {
        MPMediaItemArtwork(boundsSize: img.size) { _ in img }
    }
}
