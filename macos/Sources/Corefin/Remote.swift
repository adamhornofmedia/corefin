import AppKit
import JellyfinCore
import Observation
import SwiftUI

/// Okna otevíraná z hlavního okna.
enum Panel: Identifiable {
    case sync
    case devices(Item?)
    var id: String { if case .sync = self { "sync" } else { "devices" } }
}

/// Stálé spojení se serverem: příkazy z jiných zařízení a zprávy společného sledování.
@MainActor @Observable
final class RemoteHub {
    private(set) var connected = false
    @ObservationIgnored weak var app: AppModel?
    @ObservationIgnored private var task: Task<Void, Never>?

    func start() {
        stop()
        guard let c = app?.client else { return }
        task = Task { [weak self] in
            for await e in c.events() {
                guard let self, !Task.isCancelled else { return }
                await self.handle(e, c)
            }
        }
    }
    func stop() { task?.cancel(); task = nil; connected = false }

    /// Přihlásí nebo odhlásí tenhle Mac jako zařízení, které jde ovládat.
    func announce() async { try? await app?.client?.announce(controllable: Prefs.remoteControl) }

    private func handle(_ e: SocketEvent, _ c: JellyfinClient) async {
        guard let app else { return }
        switch e {
        case .connected:
            connected = true
            await announce()
            app.sync.reconnected()
            app.downloads.online()
        case .disconnected: connected = false
        case .message("SyncPlayCommand", let d):
            if let m = try? JellyfinClient.decoder.decode(SyncCommand.self, from: d) { app.sync.handle(m) }
        case .message("SyncPlayGroupUpdate", let d): if let u = SyncUpdate(d) { app.sync.handle(u) }
        case .message(let type, let d): if Prefs.remoteControl { await command(type, d, c) }
        }
    }

    private func command(_ type: String, _ d: Data, _ c: JellyfinClient) async {
        guard let app else { return }
        let p = app.player, dec = JellyfinClient.decoder
        switch type {
        case "Play":
            guard let r = try? dec.decode(PlayRequest.self, from: d), let ids = r.itemIds, !ids.isEmpty else { return }
            do {
                let got = try await c.itemsById(ids), items = ids.compactMap { got[$0] }
                guard let first = items.first else { return }
                switch r.playCommand {
                case "PlayNext": p.enqueueNext(items)
                case "PlayLast": p.enqueue(items)
                default:
                    // Celý seriál nebo album: rozepíše se tady.
                    if items.count == 1, first.isContainer { app.play(first) } else { p.play(items, at: min(r.startIndex ?? 0, items.count - 1), from: r.startPositionTicks) }
                }
            } catch { app.alert = error.localizedDescription }
        case "Playstate":
            guard p.current != nil, let r = try? dec.decode(PlaystateRequest.self, from: d) else { return }
            switch r.command {
            case "Stop": p.stop()
            case "Pause": p.setPaused(true)
            case "Unpause": p.setPaused(false)
            case "PlayPause": p.togglePause()
            case "NextTrack": p.next()
            case "PreviousTrack": p.previous()
            case "Seek": p.seek(to: Double(r.seekPositionTicks ?? 0) / ticksPerSecond)
            case "Rewind": p.seek(by: -Prefs.skipStep)
            case "FastForward": p.seek(by: Prefs.skipStep)
            default: break
            }
        case "GeneralCommand":
            guard let r = try? dec.decode(GeneralCommand.self, from: d) else { return }
            switch r.name {
            case "SetVolume": if let v = r.argument("Volume").flatMap(Double.init) { p.volume = min(100, max(0, v)) }
            case "VolumeUp": p.volume = min(130, p.volume + 5)
            case "VolumeDown": p.volume = max(0, p.volume - 5)
            case "Mute": p.muted = true
            case "Unmute": p.muted = false
            case "ToggleMute": p.muted.toggle()
            case "ToggleFullscreen": NSApp.windows.first { $0.identifier?.rawValue.contains("player") == true }?.toggleFullScreen(nil)
            case "DisplayMessage": if let t = r.argument("Text") { app.message = [r.argument("Header"), t].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: "\n") }
            default: break
            }
        default: break
        }
    }
}

/// Seznam zařízení, na kterých běží Jellyfin, s ovládáním.
struct DevicesView: View {
    @Environment(AppModel.self) private var app
    let item: Item?
    @LocalState private var sessions: [SessionInfo]?
    @LocalState private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if let item { Text("Přehrát „\(item.title)“ na jiném zařízení").font(.headline).lineLimit(2) } else { Text("Ovládat jiné zařízení").font(.headline) }
            if let sessions {
                if sessions.isEmpty {
                    ContentUnavailableView("Žádné zařízení", systemImage: "tv", description: Text("Otevři Jellyfin na televizi, telefonu nebo v prohlížeči a objeví se tady.")).frame(height: 200)
                } else {
                    ScrollView { VStack(alignment: .leading, spacing: 16) { ForEach(sessions) { s in
                        DeviceRow(session: s, item: item) { f in Task { do { try await f(); try? await Task.sleep(for: .milliseconds(400)); await load() } catch { self.error = error.localizedDescription } } }
                        if s.id != sessions.last?.id { Divider() }
                    } } }.frame(maxHeight: 360).fixedSize(horizontal: false, vertical: true)
                }
            } else { ProgressView().frame(maxWidth: .infinity, minHeight: 120) }
            if let error { Text(error).foregroundStyle(.red).font(.callout).fixedSize(horizontal: false, vertical: true) }
        }
        .task { while !Task.isCancelled { await load(); try? await Task.sleep(for: .seconds(2)) } }
    }
    private func load() async {
        guard let c = app.client else { return }
        do { sessions = try await c.controllableSessions().sorted { ($0.deviceName ?? "") < ($1.deviceName ?? "") } }
        catch { if !Task.isCancelled { if sessions == nil { sessions = [] }; self.error = error.localizedDescription } }
    }
}

private struct DeviceRow: View {
    @Environment(AppModel.self) private var app
    let session: SessionInfo
    let item: Item?
    let perform: (@escaping () async throws -> Void) -> Void
    @LocalState private var drag: Double?

    var body: some View {
        let now = session.nowPlayingItem, st = session.playState, pos = Double(st?.positionTicks ?? 0) / ticksPerSecond
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                VStack(alignment: .leading) {
                    Text(session.deviceName ?? session.client ?? "?").fontWeight(.medium).lineLimit(1)
                    Text([session.client, session.userName].compactMap { $0 }.joined(separator: " · ")).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer()
                if let item {
                    Button("Přehrát tady") {
                        let at = app.data(item)?.playbackPositionTicks ?? 0
                        perform { try await app.client?.remotePlay(session.id, ids: [item.id], from: at) }
                    }
                }
            }
            if let now {
                Text([now.cardTitle, now.type == "Episode" ? now.cardSubtitle : nil].compactMap { $0 }.joined(separator: " · ")).lineLimit(1)
                if let d = now.seconds, d > 0, st?.canSeek == true {
                    HStack {
                        Text(clock(drag ?? pos)).monospacedDigit().font(.caption)
                        Slider(value: Binding { drag ?? min(pos, d) } set: { drag = $0 }, in: 0...d) { editing in
                            guard !editing, let t = drag else { return }
                            perform { try await app.client?.remoteState(session.id, "Seek", seek: Int64(t * ticksPerSecond)); drag = nil }
                        }.controlSize(.small).accessibilityLabel("Pozice")
                        Text(clock(d)).monospacedDigit().font(.caption)
                    }
                }
                HStack(spacing: 14) {
                    button("backward.end.fill", "Předchozí", "PreviousTrack")
                    button(st?.isPaused == true ? "play.fill" : "pause.fill", "Přehrát nebo pozastavit", "PlayPause")
                    button("forward.end.fill", "Další", "NextTrack")
                    button("stop.fill", "Zastavit", "Stop")
                    if session.supportedCommands?.contains("SetVolume") == true, let v = st?.volumeLevel {
                        Spacer()
                        Button { volume(v - 10) } label: { Image(systemName: "speaker.minus.fill") }.tip("Tišeji")
                        Text("\(v) %").monospacedDigit().font(.caption)
                        Button { volume(v + 10) } label: { Image(systemName: "speaker.plus.fill") }.tip("Hlasitěji")
                    }
                }.buttonStyle(.borderless)
            }
        }
    }
    private func button(_ symbol: String, _ help: LocalizedStringKey, _ command: String) -> some View {
        Button { perform { try await app.client?.remoteState(session.id, command) } } label: { Image(systemName: symbol).frame(width: 20) }.tip(help)
    }
    private func volume(_ v: Int) { perform { try await app.client?.remoteCommand(session.id, "SetVolume", ["Volume": String(min(100, max(0, v)))]) } }
}

/// Rám okna s tlačítkem Zavřít.
struct PanelSheet: View {
    @Environment(\.dismiss) private var dismiss
    let panel: Panel
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            switch panel { case .sync: SyncPlayView(); case .devices(let i): DevicesView(item: i) }
            HStack { Spacer(); Button("Zavřít") { dismiss() }.keyboardShortcut(.cancelAction) }
        }.padding(20).frame(width: 440)
    }
}
