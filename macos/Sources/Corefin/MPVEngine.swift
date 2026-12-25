import AppKit
import Libmpv
import QuartzCore

/// Vrstva, do které libmpv přes MoltenVK kreslí obraz.
final class VideoLayer: CAMetalLayer {
    // MoltenVK umí při startu nastavit velikost 1×1, pak by obraz zůstal prázdný.
    override var drawableSize: CGSize {
        get { super.drawableSize }
        set { if newValue.width > 1, newValue.height > 1 { super.drawableSize = newValue } }
    }
    // HDR přepíná vlákno přehrávače, AppKit to chce na hlavním.
    override var wantsExtendedDynamicRangeContent: Bool {
        get { super.wantsExtendedDynamicRangeContent }
        set {
            if Thread.isMainThread { super.wantsExtendedDynamicRangeContent = newValue }
            else { DispatchQueue.main.async { super.wantsExtendedDynamicRangeContent = newValue } }
        }
    }
}

struct Track: Identifiable, Hashable {
    enum Kind: String { case video, audio, sub }
    var kind: Kind
    var mpvId: Int
    var title: String
    var language: String?
    var selected: Bool
    var external: Bool
    var id: String { "\(kind.rawValue)\(mpvId)" }
}

/// Tenký obal nad libmpv. Z hlavního vlákna volá jen neblokující (async) funkce,
/// události čte vlastní vlákno.
final class MPVEngine {
    enum Event {
        case loaded, restarted
        case ended(error: String?)
        case number(String, Double)
        case flag(String, Bool)
        case tracks([Track])
    }

    let layer = VideoLayer()
    var onEvent: ((Event) -> Void)?
    private let h: OpaquePointer

    init?(options: [(String, String)], logPath: String? = nil) {
        guard let h = mpv_create() else { return nil }
        self.h = h
        layer.framebufferOnly = true
        layer.backgroundColor = NSColor.black.cgColor
        layer.contentsScale = NSScreen.main?.backingScaleFactor ?? 2
        layer.frame = CGRect(x: 0, y: 0, width: 1280, height: 720)
        layer.drawableSize = CGSize(width: 2560, height: 1440)
        var wid = Int64(Int(bitPattern: Unmanaged.passUnretained(layer).toOpaque()))
        mpv_set_option(h, "wid", MPV_FORMAT_INT64, &wid)
        for (k, v) in options {
            let r = mpv_set_option_string(h, k, v)
            if r < 0 { NSLog("mpv: volba %@=%@ odmítnuta: %@", k, v, String(cString: mpv_error_string(r))) }
        }
        if let logPath { mpv_set_option_string(h, "log-file", logPath) }
        guard mpv_initialize(h) >= 0 else { mpv_terminate_destroy(h); return nil }
        for p in ["time-pos", "duration", "demuxer-cache-time"] { mpv_observe_property(h, 0, p, MPV_FORMAT_DOUBLE) }
        for p in ["pause", "paused-for-cache", "seekable"] { mpv_observe_property(h, 0, p, MPV_FORMAT_FLAG) }
        mpv_observe_property(h, 0, "track-list", MPV_FORMAT_NODE)
        let t = Thread { [weak self] in Self.loop(h) { e in DispatchQueue.main.async { self?.onEvent?(e) } } }
        t.name = "mpv události"
        t.start()
    }

    func command(_ args: String...) {
        var c: [UnsafePointer<CChar>?] = args.map { UnsafePointer(strdup($0)) }
        c.append(nil)
        mpv_command_async(h, 0, &c)
        c.forEach { free(UnsafeMutableRawPointer(mutating: $0)) }
    }

    func set(_ name: String, _ value: String) {
        value.withCString { p in
            var s: UnsafePointer<CChar>? = p
            _ = mpv_set_property_async(h, 0, name, MPV_FORMAT_STRING, &s)
        }
    }

    func load(_ url: URL, headers: [String], start: Double, video: Bool) {
        command("change-list", "http-header-fields", "clr", "")
        for x in headers { command("change-list", "http-header-fields", "append", x) }
        set("start", start > 0 ? String(start) : "none")
        set("vid", video ? "auto" : "no")
        set("aid", "auto")
        set("sid", "auto")
        set("pause", "no")
        command("loadfile", url.absoluteString, "replace")
    }

    /// Počká, až mpv zavře spojení i zvukový výstup.
    func shutdown() { mpv_command_string(h, "quit") }

    private static func loop(_ h: OpaquePointer, emit: @escaping (Event) -> Void) {
        while true {
            guard let e = mpv_wait_event(h, -1)?.pointee else { continue }
            switch e.event_id {
            case MPV_EVENT_SHUTDOWN:
                mpv_terminate_destroy(h)
                return
            case MPV_EVENT_FILE_LOADED: emit(.loaded)
            case MPV_EVENT_PLAYBACK_RESTART: emit(.restarted)
            case MPV_EVENT_END_FILE:
                guard let d = e.data?.assumingMemoryBound(to: mpv_event_end_file.self).pointee else { break }
                if d.reason == MPV_END_FILE_REASON_EOF { emit(.ended(error: nil)) }
                if d.reason == MPV_END_FILE_REASON_ERROR { emit(.ended(error: String(cString: mpv_error_string(d.error)))) }
            case MPV_EVENT_PROPERTY_CHANGE:
                guard let p = e.data?.assumingMemoryBound(to: mpv_event_property.self).pointee, let data = p.data else { break }
                let name = String(cString: p.name)
                switch p.format {
                case MPV_FORMAT_DOUBLE: emit(.number(name, data.assumingMemoryBound(to: Double.self).pointee))
                case MPV_FORMAT_FLAG: emit(.flag(name, data.assumingMemoryBound(to: Int32.self).pointee != 0))
                case MPV_FORMAT_NODE: emit(.tracks(tracks(data.assumingMemoryBound(to: mpv_node.self).pointee)))
                default: break
                }
            default: break
            }
        }
    }

    private static func tracks(_ n: mpv_node) -> [Track] {
        guard let list = value(n) as? [[String: Any]] else { return [] }
        return list.compactMap { t in
            guard let k = (t["type"] as? String).flatMap(Track.Kind.init), let id = t["id"] as? Int64, t["albumart"] as? Bool != true else { return nil }
            let lang = t["lang"] as? String
            let name = lang.flatMap { Locale.current.localizedString(forLanguageCode: $0) }
            var parts = [name, t["title"] as? String].compactMap { $0 }
            if parts.isEmpty { parts = [String(localized: "Stopa \(id)")] }
            if k == .audio, let c = t["codec"] as? String {
                let ch = (t["demux-channel-count"] as? Int64).map { $0 == 6 ? "5.1" : $0 == 8 ? "7.1" : $0 == 2 ? "stereo" : $0 == 1 ? "mono" : String(localized: "\($0) kan.") }
                parts.append([c.uppercased(), ch].compactMap { $0 }.joined(separator: " "))
            }
            if k == .sub, t["forced"] as? Bool == true { parts.append(String(localized: "vynucené")) }
            return Track(kind: k, mpvId: Int(id), title: parts.joined(separator: " · "), language: lang,
                         selected: t["selected"] as? Bool ?? false, external: t["external"] as? Bool ?? false)
        }
    }

    private static func value(_ n: mpv_node) -> Any? {
        switch n.format {
        case MPV_FORMAT_STRING: return n.u.string.map { String(cString: $0) }
        case MPV_FORMAT_FLAG: return n.u.flag != 0
        case MPV_FORMAT_INT64: return n.u.int64
        case MPV_FORMAT_DOUBLE: return n.u.double_
        case MPV_FORMAT_NODE_ARRAY:
            guard let l = n.u.list?.pointee else { return [Any]() }
            return (0..<Int(l.num)).compactMap { value(l.values[$0]) }
        case MPV_FORMAT_NODE_MAP:
            var d: [String: Any] = [:]
            guard let l = n.u.list?.pointee else { return d }
            for i in 0..<Int(l.num) { if let k = l.keys[i], let v = value(l.values[i]) { d[String(cString: k)] = v } }
            return d
        default: return nil
        }
    }
}
