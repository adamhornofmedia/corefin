import JellyfinCore
import Observation
import SwiftUI

/// Společné sledování (SyncPlay). Server rozesílá všem stejný příkaz s časem, kdy ho mají provést.
@MainActor @Observable
final class SyncPlay {
    private(set) var group: SyncGroup?
    private(set) var members: [String] = []
    /// Idle, Waiting, Paused, Playing
    private(set) var state = "Idle"
    @ObservationIgnored weak var app: AppModel?
    @ObservationIgnored private var clock = ServerClock()
    @ObservationIgnored private var clockTask: Task<Void, Never>?
    @ObservationIgnored private var commandTask: Task<Void, Never>?
    @ObservationIgnored private var stallTask: Task<Void, Never>?
    @ObservationIgnored private var queue: [SyncQueue.Entry] = []
    @ObservationIgnored private var queueStamp = Date.distantPast
    @ObservationIgnored private var entry: String?
    @ObservationIgnored private var last: SyncCommand?
    /// Po načtení nebo posunu se má skupině ohlásit, že je přehrávač připravený.
    @ObservationIgnored private var owesReady = false
    @ObservationIgnored private var stalled = false
    @ObservationIgnored private var ignored = false
    @ObservationIgnored private var nudged = false

    var active: Bool { group != nil }
    private var player: Player? { app?.player }

    // MARK: Skupina

    /// Co tu zrovna hraje, vezme si nová skupina s sebou.
    func create(_ name: String) async throws {
        let items = player?.queue ?? [], i = player?.index ?? 0, at = Int64((player?.position ?? 0) * ticksPerSecond)
        try await connect { try await $0.sync("New", ["GroupName": name]) }
        if items.indices.contains(i), items[i].isDownloadable { propose(items, at: i, from: at) }
    }
    func join(_ g: SyncGroup) async throws { try await connect { try await $0.sync("Join", ["GroupId": g.groupId]) } }

    private func connect(_ f: (JellyfinClient) async throws -> Void) async throws {
        guard let app, let c = app.client else { return }
        guard app.remote.connected else { throw JellyfinError.playback(String(localized: "Se serverem není stálé spojení, bez něj společné sledování nejde. Zkus to za chvíli.")) }
        app.player.stop()
        var k = ServerClock()
        for _ in 0..<4 { try await c.measure(&k) }
        clock = k
        try await f(c)
    }

    func leave() {
        guard active else { return }
        send("Leave")
        ended()
    }
    /// Spojení se obnovilo, server mezitím člena vyřadil.
    func reconnected() { if let group { send("Join", ["GroupId": group.groupId]) } }

    private func ended() {
        group = nil; members = []; queue = []; entry = nil; last = nil; state = "Idle"; queueStamp = .distantPast
        owesReady = false; stalled = false; ignored = false
        clockTask?.cancel(); commandTask?.cancel(); stallTask?.cancel()
        if nudged { nudged = false; player?.nudge(1) }
    }

    private func send(_ action: String, _ json: [String: any Sendable]? = nil) {
        guard let app, let c = app.client else { return }
        Task { do { try await c.sync(action, json) } catch { if self.active { app.alert = error.localizedDescription } } }
    }

    // MARK: Co chce uživatel tady

    func propose(_ items: [Item], at i: Int, from ticks: Int64) {
        // Dlouhá fronta by se posílala při každé změně celá.
        let from = max(0, i - 50), part = Array(items[from..<min(items.count, i + 150)])
        send("SetNewQueue", ["PlayingQueue": part.map(\.id), "PlayingItemPosition": i - from, "StartPositionTicks": ticks])
    }
    func enqueue(_ items: [Item]) { send("Queue", ["ItemIds": items.map(\.id), "Mode": "Queue"]) }
    func select(_ i: Int) { if queue.indices.contains(i) { send("SetPlaylistItem", ["PlaylistItemId": queue[i].playlistItemId]) } }
    func step(_ d: Int) { if let entry { send(d > 0 ? "NextItem" : "PreviousItem", ["PlaylistItemId": entry]) } }
    func requestPause(_ on: Bool) { send(on ? "Pause" : "Unpause") }
    func requestSeek(_ s: Double) { send("Seek", ["PositionTicks": Int64(max(0, s) * ticksPerSecond)]) }

    // MARK: Stav přehrávače

    func willLoad() {
        // Změna kvality uprostřed: ostatní počkají.
        if state == "Playing", !owesReady { report(ready: false) }
        owesReady = true
        commandTask?.cancel()
    }
    func playerReady() {
        guard owesReady else { return }
        owesReady = false
        if ignored { ignored = false; send("SetIgnoreWait", ["IgnoreWait": false]) }
        report(ready: true)
    }
    /// Tady to přehrát nejde, ostatní nemají čekat.
    func failed() { ignored = true; owesReady = true; send("SetIgnoreWait", ["IgnoreWait": true]) }

    func buffering(_ on: Bool) {
        stallTask?.cancel()
        if on {
            guard state == "Playing", !owesReady else { return }
            stallTask = Task {
                try? await Task.sleep(for: .seconds(1))
                if Task.isCancelled { return }
                stalled = true
                report(ready: false)
            }
        } else if stalled { stalled = false; report(ready: true) }
    }
    private func report(ready: Bool) {
        guard let c = app?.client, let entry, let player else { return }
        let at = clock.server(), pos = player.position, playing = !player.paused
        Task { try? await c.syncReady(ready, at: at, position: pos, playing: playing, entry: entry) }
    }

    // MARK: Zprávy ze serveru

    func handle(_ u: SyncUpdate) {
        switch u {
        case .joined(let g):
            group = g; members = g.participants ?? []; state = g.state ?? "Idle"
            keepClock()
        case .left: if active { ended() }
        case .missing:
            if active { ended(); app?.alert = String(localized: "Skupina už neexistuje.") }
        case .denied: app?.alert = String(localized: "Tenhle účet nemá přístup k tomu, co skupina sleduje.")
        case .userJoined(let n): if !members.contains(n) { members.append(n) }
        case .userLeft(let n): if let i = members.firstIndex(of: n) { members.remove(at: i) }
        case .state(let s): state = s
        case .queue(let q): update(q)
        }
    }

    private func update(_ q: SyncQueue) {
        guard active, q.lastUpdate >= queueStamp, let app, let c = app.client else { return }
        queueStamp = q.lastUpdate
        queue = q.playlist
        guard q.playlist.indices.contains(q.playingItemIndex) else { return }
        let now = q.playlist[q.playingItemIndex].playlistItemId
        let reload = now != entry || app.player.current == nil || ["NewPlaylist", "SetCurrentItem", "NextItem", "PreviousItem"].contains(q.reason)
        if reload { entry = now; last = nil; state = "Waiting"; commandTask?.cancel() }
        Task {
            do {
                let ids = Set(q.playlist.map(\.itemId))
                let got = try await c.itemsById(Array(ids))
                guard active, queueStamp == q.lastUpdate else { return }
                let items = q.playlist.compactMap { got[$0.itemId] }
                // Položka, na kterou účet nemá právo, by posunula pořadí.
                guard items.count == q.playlist.count else { handle(.denied); failed(); return }
                if reload { app.player.load(items, at: q.playingItemIndex, from: q.startPositionTicks) }
                else { app.player.replaceQueue(items, index: q.playingItemIndex) }
            } catch { app.alert = error.localizedDescription }
        }
    }

    func handle(_ m: SyncCommand) {
        guard active, m.groupId == group?.groupId, let player, m.playlistItemId == entry else { return }
        // Během načítání se nic neprovádí, po ohlášení „připraven“ pošle server příkaz znovu.
        guard !player.loading, player.current != nil else { return }
        if m == last, m.command != "Seek", player.paused == (m.command == "Pause") { return }
        last = m
        commandTask?.cancel()
        if nudged { nudged = false; player.nudge(1) }
        switch m.command {
        case "Unpause": commandTask = Task { await start(m, player) }
        case "Pause":
            player.applyPaused(true)
            align(player, m.position(at: clock.server()), tolerance: 0.05)
        case "Seek":
            player.applyPaused(true)
            owesReady = true
            player.applySeek(m.position(at: clock.server()))
        case "Stop": player.halt()
        default: break
        }
    }

    private func align(_ p: Player, _ to: Double, tolerance: Double) { if abs(p.position - to) > tolerance { p.applySeek(to) } }

    private func start(_ m: SyncCommand, _ p: Player) async {
        let wait = clock.local(m.when).timeIntervalSinceNow
        if wait > 0 {
            align(p, m.position(at: m.when), tolerance: 0.05)
            try? await Task.sleep(for: .seconds(wait))
        } else { align(p, m.position(at: clock.server()), tolerance: 0.2) }
        if Task.isCancelled { return }
        p.applyPaused(false)
        // Dorovnávání: malý rozdíl změnou rychlosti, velký skokem.
        while !Task.isCancelled {
            try? await Task.sleep(for: .seconds(1))
            guard !Task.isCancelled, !p.paused, !p.loading, !p.buffering, !p.airPlay else { continue }
            let diff = m.position(at: clock.server()) - p.position
            if abs(diff) > 2 { if nudged { nudged = false; p.nudge(1) }; p.applySeek(m.position(at: clock.server())) }
            else if abs(diff) > 0.25 || (nudged && abs(diff) > 0.1) { nudged = true; p.nudge(1 + max(-0.1, min(0.1, diff / 3))) }
            else if nudged { nudged = false; p.nudge(1) }
        }
    }

    private func keepClock() {
        clockTask?.cancel()
        clockTask = Task {
            while !Task.isCancelled, let c = app?.client {
                var k = clock
                if (try? await c.measure(&k)) != nil { clock = k; try? await c.sync("Ping", ["Ping": Int(clock.ping * 1000)]) }
                try? await Task.sleep(for: .seconds(10))
            }
        }
    }
}

extension JellyfinClient {
    func itemsById(_ ids: [String]) async throws -> [String: Item] {
        var out: [String: Item] = [:]
        for n in stride(from: 0, to: ids.count, by: 50) {
            let part = ids[n..<min(n + 50, ids.count)].joined(separator: ",")
            for i in try await items(["ids": part]).items { out[i.id] = i }
        }
        return out
    }
}

struct SyncPlayView: View {
    @Environment(AppModel.self) private var app
    @LocalState private var groups: [SyncGroup]?
    @LocalState private var name = ""
    @LocalState private var busy = false
    @LocalState private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Společné sledování").font(.headline)
            if let g = app.sync.group {
                LabeledContent("Skupina", value: g.groupName ?? "")
                LabeledContent("Sledují", value: app.sync.members.joined(separator: ", "))
                Text("Pusť film nebo díl a spustí se všem ve skupině. Pauza a posun platí taky pro všechny.").foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                Button("Opustit skupinu") { app.player.stop(); app.sync.leave() }
            } else {
                Text("Všichni ve skupině vidí stejný obraz ve stejnou chvíli. Potřebují účet na tomhle serveru.").foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                if let groups {
                    if groups.isEmpty { Text("Teď žádná skupina neběží.").foregroundStyle(.secondary) }
                    ForEach(groups) { g in
                        HStack {
                            VStack(alignment: .leading) {
                                Text(g.groupName ?? "").lineLimit(1)
                                Text((g.participants ?? []).joined(separator: ", ")).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                            }
                            Spacer()
                            Button("Připojit se") { perform { try await app.sync.join(g) } }
                        }
                    }
                } else { ProgressView().controlSize(.small) }
                if app.user?.policy?.syncPlayAccess != "JoinGroups" {
                    HStack {
                        TextField("Název nové skupiny", text: $name).textFieldStyle(.roundedBorder).onSubmit(create)
                        Button("Vytvořit", action: create).disabled(name.trimmingCharacters(in: .whitespaces).isEmpty)
                    }
                }
            }
            if let error { Text(error).foregroundStyle(.red).font(.callout).fixedSize(horizontal: false, vertical: true) }
        }
        .disabled(busy)
        .task(id: app.sync.active) {
            while !Task.isCancelled, !app.sync.active, let c = app.client {
                do { groups = try await c.syncGroups(); error = nil } catch { if groups == nil { groups = []; self.error = error.localizedDescription } }
                try? await Task.sleep(for: .seconds(4))
            }
        }
    }
    private func create() {
        let n = name.trimmingCharacters(in: .whitespaces)
        if !n.isEmpty { perform { try await app.sync.create(n) } }
    }
    private func perform(_ f: @escaping () async throws -> Void) {
        busy = true; error = nil
        Task { defer { busy = false }; do { try await f() } catch { self.error = error.localizedDescription } }
    }
}
