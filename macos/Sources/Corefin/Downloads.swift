import CryptoKit
import JellyfinCore
import Observation
import SwiftUI

struct DownloadRequest { var items: [Item]; var bytes: Int64 }

/// Jeden stažený titul. Leží ve vlastní složce i s titulky a plakátem.
struct Download: Codable, Identifiable {
    enum State: String, Codable { case waiting, running, paused, failed, done }
    struct Sub: Codable { var file: String; var title: String; var language: String?; var index: Int }
    struct Part: Codable { var type: String?; var start: Int64; var end: Int64 }
    var item: Item
    var added = Date()
    var state = State.waiting
    var received: Int64 = 0
    var total: Int64 = 0
    var error: String?
    var file: String?
    var source: MediaSource?
    var subs: [Sub] = []
    var parts: [Part] = []
    /// Poslední pozice na tomhle Macu.
    var position: Double?
    var played: Bool?
    var changed: Date?
    /// Pozice, o které server ještě neví.
    var pending = false
    var id: String { item.id }
}

@MainActor @Observable
final class Downloads {
    private(set) var list: [Download] = []
    @ObservationIgnored weak var app: AppModel?
    @ObservationIgnored private var root: URL?
    @ObservationIgnored private var active: (id: String, task: URLSessionDownloadTask?)?
    @ObservationIgnored private var syncing = false
    @ObservationIgnored private lazy var worker = Worker(owner: self)

    var totalSize: Int64 { list.reduce(0) { $0 + ($1.state == .done ? $1.total : $1.received) } }
    func has(_ id: String) -> Bool { list.contains { $0.id == id } }
    func isDone(_ id: String) -> Bool { list.contains { $0.id == id && $0.state == .done } }

    // MARK: Úložiště

    /// Každý účet má vlastní složku. Zůstává i po odhlášení, po novém přihlášení se objeví znovu.
    func open(account: String) {
        close()
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent(Bundle.main.bundleIdentifier ?? "Corefin").appendingPathComponent("Downloads")
        let name = SHA256.hash(data: Data(account.utf8)).prefix(12).map { String(format: "%02x", $0) }.joined()
        let dir = base.appendingPathComponent(name, isDirectory: true)
        root = dir
        let dirs = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? []
        list = dirs.compactMap { d in
            guard let data = try? Data(contentsOf: d.appendingPathComponent("info.json")), var x = try? JSONDecoder().decode(Download.self, from: data), x.id == d.lastPathComponent else { return nil }
            if x.state == .running { x.state = .waiting }
            if x.state == .done, x.file.map({ FileManager.default.fileExists(atPath: d.appendingPathComponent($0).path) }) != true { x.state = .waiting; x.file = nil; x.received = 0 }
            return x
        }.sorted { $0.added < $1.added }
        next()
    }
    func close() { suspend(); list = []; root = nil }

    /// Přeruší běžící stahování a uloží si, odkud pokračovat.
    @discardableResult
    func suspend() -> Bool {
        guard let a = active else { return false }
        active = nil
        if let i = index(a.id) { list[i].state = .waiting; save(i) }
        guard let f = folder(a.id)?.appendingPathComponent("resume") else { return false }
        a.task?.cancel { d in try? d?.write(to: f) }
        return true
    }

    private func index(_ id: String) -> Int? { list.firstIndex { $0.id == id } }
    func folder(_ id: String) -> URL? {
        // Id přichází ze serveru a je z něj název složky.
        guard !id.isEmpty, id.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") }) else { return nil }
        return root?.appendingPathComponent(id, isDirectory: true)
    }
    private func save(_ i: Int) {
        guard let d = folder(list[i].id), FileManager.default.fileExists(atPath: d.path) else { return }
        try? JSONEncoder().encode(list[i]).write(to: d.appendingPathComponent("info.json"), options: .atomic)
    }
    func poster(_ d: Download) -> URL? {
        guard let u = folder(d.id)?.appendingPathComponent("poster.jpg"), FileManager.default.fileExists(atPath: u.path) else { return nil }
        return u
    }

    // MARK: Fronta stahování

    func add(_ items: [Item]) {
        for i in items where !has(i.id) && i.isDownloadable {
            guard let d = folder(i.id) else { continue }
            do {
                try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
                var x = d; var v = URLResourceValues(); v.isExcludedFromBackup = true
                try? x.setResourceValues(v)
            } catch { app?.alert = error.localizedDescription; return }
            list.append(Download(item: i))
            save(list.count - 1)
        }
        next()
    }
    func remove(_ ids: [String]) {
        for id in ids {
            if app?.player.current?.id == id, app?.player.plan?.url.isFileURL == true { app?.player.stop() }
            if active?.id == id { active?.task?.cancel(); active = nil }
            if let d = folder(id) { try? FileManager.default.removeItem(at: d) }
            list.removeAll { $0.id == id }
        }
        next()
    }
    func pause(_ id: String) {
        guard !isDone(id) else { return }
        if active?.id == id { suspend() }
        if let i = index(id) { list[i].state = .paused; save(i) }
        next()
    }
    func resume(_ id: String) {
        if let i = index(id) { list[i].state = .waiting; list[i].error = nil; save(i) }
        next()
    }

    /// Stahuje se po jednom, ať zbude rychlost na přehrávání.
    private func next() {
        guard active == nil, let c = app?.client, let i = list.firstIndex(where: { $0.state == .waiting }) else { return }
        let id = list[i].id
        list[i].state = .running
        active = (id, nil)
        Task {
            do { try await prepare(id, c) } catch {
                guard active?.id == id else { return }
                active = nil
                failed(id, error)
            }
        }
    }

    /// Nejdřív drobnosti kolem (titulky, plakát, úseky), pak samotný soubor.
    private func prepare(_ id: String, _ c: JellyfinClient) async throws {
        guard let d = folder(id) else { return }
        let full = try await c.item(id)
        var o = JellyfinClient.PlaybackOptions()
        o.mediaSourceId = full.mediaSources?.first?.id
        let profile = Bundle.main.url(forResource: "device-profile", withExtension: "json").flatMap { try? Data(contentsOf: $0) } ?? Data("{}".utf8)
        let plan = try await c.plan(for: full, profile: profile, options: o)
        var subs: [Download.Sub] = []
        for s in plan.subtitles where plan.method != .transcode {
            guard let (data, r) = try? await URLSession.shared.data(for: c.request(s.url)), (r as? HTTPURLResponse)?.statusCode == 200 else { continue }
            let ext = Self.safeExtension(s.url.pathExtension, "srt"), name = "sub-\(s.index).\(ext)"
            try data.write(to: d.appendingPathComponent(name))
            subs.append(.init(file: name, title: s.title, language: s.language, index: s.index))
        }
        if let u = c.poster(full, width: 600), let (data, r) = try? await URLSession.shared.data(for: c.request(u)), (r as? HTTPURLResponse)?.statusCode == 200 {
            try? data.write(to: d.appendingPathComponent("poster.jpg"))
        }
        let parts = ((try? await c.segments(id)) ?? []).map { Download.Part(type: $0.type, start: $0.startTicks, end: $0.endTicks) }
        guard active?.id == id, let i = index(id) else { return }
        let size = plan.source.size ?? 0
        if let free = try? d.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]).volumeAvailableCapacityForImportantUsage, size > 0, free < size + 1_000_000_000 {
            throw JellyfinError.playback(String(localized: "Na disku není dost místa."))
        }
        list[i].item = full; list[i].source = plan.source; list[i].subs = subs; list[i].parts = parts; list[i].total = size
        save(i)
        let r = d.appendingPathComponent("resume"), old = try? Data(contentsOf: r)
        try? FileManager.default.removeItem(at: r)
        let t = if let old { worker.session.downloadTask(withResumeData: old) } else { worker.session.downloadTask(with: c.downloadRequest(id)) }
        t.taskDescription = id
        active = (id, t)
        t.resume()
    }
    private static func safeExtension(_ s: String, _ other: String) -> String {
        let e = s.lowercased()
        return !e.isEmpty && e.count <= 5 && e.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber) } ? e : other
    }

    fileprivate func progress(_ id: String, _ done: Int64, _ total: Int64) {
        guard active?.id == id, let i = index(id) else { return }
        list[i].received = done
        if total > 0 { list[i].total = total }
    }
    fileprivate func arrived(_ id: String, _ tmp: URL, status: Int) {
        defer { try? FileManager.default.removeItem(at: tmp) }
        guard active?.id == id, let i = index(id), let d = folder(id) else { return }
        active = nil
        do {
            if status == 403 || status == 401 { throw JellyfinError.playback(String(localized: "Tenhle účet nemá na serveru povolené stahování.")) }
            guard (200..<300).contains(status) else { throw JellyfinError.http(status, "Download") }
            let path = (list[i].source?.path ?? "").replacingOccurrences(of: "\\", with: "/")
            let name = "media." + Self.safeExtension((path as NSString).pathExtension, "mkv"), to = d.appendingPathComponent(name)
            try? FileManager.default.removeItem(at: to)
            try FileManager.default.moveItem(at: tmp, to: to)
            let size = (try? to.resourceValues(forKeys: [.fileSizeKey]).fileSize).flatMap { $0 }.map(Int64.init) ?? list[i].total
            list[i].file = name; list[i].state = .done; list[i].received = size; list[i].total = size
            save(i)
            next()
        } catch { failed(id, error) }
    }
    fileprivate func broke(_ id: String, _ error: Error, resume: Data?) {
        guard active?.id == id else { return }
        active = nil
        if let resume, let f = folder(id)?.appendingPathComponent("resume") { try? resume.write(to: f) }
        failed(id, error)
    }
    private func failed(_ id: String, _ error: Error) {
        if let i = index(id) { list[i].state = .failed; list[i].error = error.localizedDescription; save(i) }
        // Bez spojení by hned selhalo i všechno ostatní.
        if !(error is URLError) { next() }
    }

    // MARK: Přehrávání a pozice

    func playable(_ id: String, source: String?) -> (plan: StreamPlan, segments: [MediaSegment], item: Item)? {
        guard let x = list.first(where: { $0.id == id && $0.state == .done }), let d = folder(id), let f = x.file, let s = x.source,
              source == nil || source == s.id, FileManager.default.fileExists(atPath: d.appendingPathComponent(f).path) else { return nil }
        let subs = x.subs.map { StreamPlan.ExternalSubtitle(url: d.appendingPathComponent($0.file), title: $0.title, language: $0.language, index: $0.index) }
        return (StreamPlan(url: d.appendingPathComponent(f), method: .directPlay, headers: [], source: s, playSessionId: nil, subtitles: subs),
                x.parts.map { MediaSegment(type: $0.type, startTicks: $0.start, endTicks: $0.end) }, x.item)
    }

    /// Pustí stažený titul, u seriálu i další stažené díly za ním. Nepotřebuje server.
    func play(_ x: Download) {
        let done = list.filter { $0.state == .done }
        var items = [x.item]
        if let s = x.item.seriesId {
            items = done.map(\.item).filter { $0.seriesId == s }.sorted { ($0.parentIndexNumber ?? 0, $0.indexNumber ?? 0) < ($1.parentIndexNumber ?? 0, $1.indexNumber ?? 0) }
        } else if let a = x.item.albumId {
            items = done.map(\.item).filter { $0.albumId == a }.sorted { ($0.parentIndexNumber ?? 0, $0.indexNumber ?? 0) < ($1.parentIndexNumber ?? 0, $1.indexNumber ?? 0) }
        }
        app?.player.play(items, at: items.firstIndex { $0.id == x.id } ?? 0, from: resumeTicks(x))
    }
    private func resumeTicks(_ x: Download) -> Int64 {
        if x.pending { return x.played == true ? 0 : Int64((x.position ?? 0) * ticksPerSecond) }
        return app?.userData[x.id]?.playbackPositionTicks ?? x.position.map { x.played == true ? 0 : Int64($0 * ticksPerSecond) } ?? x.item.userData?.playbackPositionTicks ?? 0
    }

    func finished(_ id: String, position: Double, duration: Double, sent: Bool) {
        guard let i = index(id), duration > 0 else { return }
        list[i].position = position
        list[i].played = position / duration > 0.9
        list[i].changed = Date()
        list[i].pending = !sent
        save(i)
        if !sent {
            var u = app?.userData[id] ?? list[i].item.userData ?? UserData()
            u.played = list[i].played
            u.playbackPositionTicks = list[i].played == true ? 0 : Int64(position * ticksPerSecond)
            u.playedPercentage = list[i].played == true ? 0 : position / duration * 100
            app?.userData[id] = u
        }
    }

    /// Server je zase dostupný: předá mu pozice a pokračuje ve stahování.
    func online() {
        for i in list.indices where list[i].state == .failed && list[i].error != nil && active == nil && list[i].file == nil && FileManager.default.fileExists(atPath: folder(list[i].id)?.appendingPathComponent("resume").path ?? "") {
            list[i].state = .waiting; list[i].error = nil
        }
        next()
        guard !syncing, let c = app?.client, list.contains(where: \.pending) else { return }
        syncing = true
        Task {
            defer { syncing = false }
            for x in list where x.pending {
                guard let at = x.changed else { continue }
                do {
                    // Mezitím se to mohlo pustit jinde, novější pozice vyhrává.
                    if let theirs = try await c.userData(x.id).lastPlayedDate, theirs > at {} else if x.played == true { try await c.setPlayed(x.id, at: at) }
                    else { try await c.setPosition(x.id, ticks: Int64((x.position ?? 0) * ticksPerSecond), at: at) }
                    if let fresh = try? await c.userData(x.id) { app?.userData[x.id] = fresh }
                    if let i = index(x.id), list[i].changed == at { list[i].pending = false; save(i) }
                } catch { return }
            }
        }
    }

    /// Hlášení chodí z vlákna URLSession.
    private final class Worker: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
        weak var owner: Downloads?
        private(set) var session: URLSession!
        private var lastTick = Date.distantPast
        init(owner: Downloads) {
            self.owner = owner
            super.init()
            let c = URLSessionConfiguration.default
            c.timeoutIntervalForRequest = 60
            c.timeoutIntervalForResource = 7 * 86400
            c.urlCache = nil
            session = URLSession(configuration: c, delegate: self, delegateQueue: nil)
        }
        func urlSession(_ s: URLSession, downloadTask t: URLSessionDownloadTask, didWriteData _: Int64, totalBytesWritten n: Int64, totalBytesExpectedToWrite m: Int64) {
            guard Date().timeIntervalSince(lastTick) > 0.3, let id = t.taskDescription else { return }
            lastTick = Date()
            DispatchQueue.main.async { [weak self] in self?.owner?.progress(id, n, m) }
        }
        func urlSession(_ s: URLSession, downloadTask t: URLSessionDownloadTask, didFinishDownloadingTo u: URL) {
            guard let id = t.taskDescription else { return }
            // Soubor po návratu z téhle funkce zmizí.
            let keep = FileManager.default.temporaryDirectory.appendingPathComponent("corefin-" + UUID().uuidString)
            do { try FileManager.default.moveItem(at: u, to: keep) } catch { DispatchQueue.main.async { [weak self] in self?.owner?.broke(id, error, resume: nil) }; return }
            let code = (t.response as? HTTPURLResponse)?.statusCode ?? 0
            DispatchQueue.main.async { [weak self] in if let o = self?.owner { o.arrived(id, keep, status: code) } else { try? FileManager.default.removeItem(at: keep) } }
        }
        func urlSession(_ s: URLSession, task t: URLSessionTask, didCompleteWithError e: Error?) {
            guard let e, (e as? URLError)?.code != .cancelled, let id = t.taskDescription else { return }
            let r = (e as? URLError)?.downloadTaskResumeData
            DispatchQueue.main.async { [weak self] in self?.owner?.broke(id, e, resume: r) }
        }
    }
}

struct DownloadsView: View {
    @Environment(AppModel.self) private var app
    @LocalState private var confirmAll = false
    var body: some View {
        let d = app.downloads
        Group {
            if d.list.isEmpty {
                ContentUnavailableView("Nic staženého", systemImage: "arrow.down.circle", description: Text("U filmu, dílu nebo celé řady vyber „Stáhnout“. Pak se přehrají i bez připojení."))
            } else {
                List {
                    ForEach(d.list) { x in DownloadRow(entry: x) }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .navigationTitle("Stažené")
        .navigationSubtitle(d.list.isEmpty ? "" : ByteCountFormatter.string(fromByteCount: d.totalSize, countStyle: .file))
        .toolbar {
            if !d.list.isEmpty { ToolbarItem { Button { confirmAll = true } label: { Label("Smazat všechno stažené", systemImage: "trash") } } }
        }
        .confirmationDialog("Smazat všechno stažené?", isPresented: $confirmAll) {
            Button("Smazat všechno stažené", role: .destructive) { d.remove(d.list.map(\.id)) }
            Button("Zrušit", role: .cancel) {}
        } message: { Text("Soubory zmizí jen z tohohle Macu, na serveru zůstanou.") }
    }
}

private struct DownloadRow: View {
    @Environment(AppModel.self) private var app
    let entry: Download
    var body: some View {
        let d = app.downloads, i = entry.item
        HStack(spacing: 12) {
            RemoteImage(url: d.poster(entry), symbol: i.symbol).frame(width: 64, height: 64).clipShape(.rect(cornerRadius: 6))
            VStack(alignment: .leading, spacing: 3) {
                Text(i.cardTitle).lineLimit(1)
                if let s = i.cardSubtitle, !s.isEmpty { Text(s).font(.caption).foregroundStyle(.secondary).lineLimit(1) }
                switch entry.state {
                case .done:
                    Text(ByteCountFormatter.string(fromByteCount: entry.total, countStyle: .file)).font(.caption).foregroundStyle(.secondary)
                case .failed: Text(entry.error ?? "").font(.caption).foregroundStyle(.red).lineLimit(2)
                case .waiting: Text("Čeká ve frontě").font(.caption).foregroundStyle(.secondary)
                case .running, .paused:
                    HStack {
                        if entry.total > 0 { ProgressView(value: min(1, Double(entry.received) / Double(entry.total))).frame(maxWidth: 240) } else { ProgressView().controlSize(.small) }
                        Text(entry.state == .paused ? "Pozastaveno" : "\(ByteCountFormatter.string(fromByteCount: entry.received, countStyle: .file)) z \(ByteCountFormatter.string(fromByteCount: entry.total, countStyle: .file))")
                            .font(.caption).monospacedDigit().foregroundStyle(.secondary)
                    }
                }
            }
            Spacer()
            switch entry.state {
            case .done: Button { d.play(entry) } label: { Image(systemName: "play.fill") }.tip("Přehrát")
            case .running, .waiting: Button { d.pause(entry.id) } label: { Image(systemName: "pause.fill") }.tip("Pozastavit stahování")
            case .paused, .failed: Button { d.resume(entry.id) } label: { Image(systemName: "arrow.clockwise") }.tip("Pokračovat ve stahování")
            }
            Button { d.remove([entry.id]) } label: { Image(systemName: "trash") }.tip("Smazat z Macu")
        }
        .padding(.vertical, 4)
        .contentShape(.rect)
        .onTapGesture(count: 2) { if entry.state == .done { d.play(entry) } }
        .contextMenu {
            if entry.state == .done { Button("Přehrát") { d.play(entry) } }
            if let f = d.folder(entry.id) { Button("Ukázat ve Finderu") { NSWorkspace.shared.activateFileViewerSelecting([f]) } }
            Button("Smazat z Macu") { d.remove([entry.id]) }
        }
    }
}
