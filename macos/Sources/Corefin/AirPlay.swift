import AVKit
import SwiftUI

/// Druhý přehrávač vedle mpv. AirPlay s obrazem umí na macOS jen AVPlayer: televize si od něj
/// vezme adresu streamu a stahuje ho ze serveru sama. Hlásí stejné události jako MPVEngine.
@MainActor
final class AirPlayOutput {
    let player = AVPlayer()
    var onEvent: ((MPVEngine.Event) -> Void)?
    /// Obraz se začal nebo přestal posílat na jiné zařízení.
    var onExternal: ((Bool) -> Void)?

    private var item: AVPlayerItem?
    private var ready = false
    private var watchers: [NSKeyValueObservation] = []
    private var itemWatchers: [NSKeyValueObservation] = []
    private var notes: [NSObjectProtocol] = []
    private var timeout: Task<Void, Never>?

    init() {
        player.allowsExternalPlayback = true
        watchers = [
            player.observe(\.isExternalPlaybackActive) { [weak self] _, _ in
                DispatchQueue.main.async { guard let self else { return }; self.onExternal?(self.player.isExternalPlaybackActive) }
            },
            player.observe(\.timeControlStatus) { [weak self] _, _ in
                DispatchQueue.main.async { self?.statusChanged() }
            },
        ]
        _ = player.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 4), queue: .main) { [weak self] t in
            MainActor.assumeIsolated { self?.tick(t.seconds) }
        }
    }

    func load(_ url: URL, start: Double, subtitles: Bool) {
        stop()
        let i = AVPlayerItem(url: url)
        item = i
        player.appliesMediaSelectionCriteriaAutomatically = false
        if start > 0 { i.seek(to: Self.time(start), completionHandler: nil) }
        itemWatchers = [i.observe(\.status) { [weak self, weak i] _, _ in
            DispatchQueue.main.async { if let self, let i, i === self.item { self.itemStatus(i, subtitles: subtitles) } }
        }]
        let nc = NotificationCenter.default
        notes = [
            nc.addObserver(forName: AVPlayerItem.didPlayToEndTimeNotification, object: i, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.onEvent?(.ended(error: nil)) }
            },
            nc.addObserver(forName: AVPlayerItem.failedToPlayToEndTimeNotification, object: i, queue: .main) { [weak self] n in
                let e = n.userInfo?[AVPlayerItemFailedToPlayToEndTimeErrorKey] as? Error
                MainActor.assumeIsolated { self?.onEvent?(.ended(error: e?.localizedDescription ?? String(localized: "přenos se přerušil"))) }
            },
        ]
        timeout = Task { [weak self] in
            try? await Task.sleep(for: .seconds(45))
            guard let self, !Task.isCancelled, !self.ready else { return }
            self.onEvent?(.ended(error: String(localized: "stream se nenačetl včas")))
        }
        player.replaceCurrentItem(with: i)
    }

    func stop() {
        timeout?.cancel()
        itemWatchers = []
        notes.forEach(NotificationCenter.default.removeObserver)
        notes = []
        item = nil
        ready = false
        player.pause()
        player.replaceCurrentItem(with: nil)
    }

    func play(rate: Double) { player.defaultRate = Float(rate); player.play() }
    func setRate(_ r: Double) {
        player.defaultRate = Float(r)
        if player.timeControlStatus != .paused { player.rate = Float(r) }
    }
    func seek(to s: Double) { player.seek(to: Self.time(max(0, s)), toleranceBefore: .zero, toleranceAfter: Self.time(0.5)) }
    func seek(by s: Double) { seek(to: player.currentTime().seconds + s) }

    private static func time(_ s: Double) -> CMTime { CMTime(seconds: s, preferredTimescale: 600) }

    private func itemStatus(_ i: AVPlayerItem, subtitles: Bool) {
        if i.status == .failed { onEvent?(.ended(error: i.error?.localizedDescription ?? String(localized: "neznámá chyba"))); return }
        guard i.status == .readyToPlay, !ready else { return }
        ready = true
        timeout?.cancel()
        Task {
            // V playlistu jsou všechny textové titulky, ty zvolené server označil jako výchozí.
            if let g = try? await i.asset.loadMediaSelectionGroup(for: .legible) {
                i.select(subtitles ? g.defaultOption : nil, in: g)
            }
            guard i === item else { return }
            onEvent?(.loaded)
            onEvent?(.restarted)
        }
    }

    private func statusChanged() {
        guard ready else { return }
        onEvent?(.flag("paused-for-cache", player.timeControlStatus == .waitingToPlayAtSpecifiedRate))
        onEvent?(.flag("pause", player.timeControlStatus == .paused))
    }

    private func tick(_ s: Double) {
        guard ready, let item, s.isFinite else { return }
        onEvent?(.number("time-pos", s))
        if let r = item.loadedTimeRanges.map(\.timeRangeValue).first(where: { $0.containsTime(item.currentTime()) }) {
            onEvent?(.number("demuxer-cache-time", r.end.seconds))
        }
    }
}

/// Systémové tlačítko s nabídkou zařízení.
struct AirPlayButton: NSViewRepresentable {
    let player: Player
    final class Delegate: NSObject, AVRoutePickerViewDelegate {
        let player: Player
        init(_ p: Player) { player = p }
        func routePickerViewWillBeginPresentingRoutes(_ v: AVRoutePickerView) { MainActor.assumeIsolated { player.airPlayPickerOpened() } }
        func routePickerViewDidEndPresentingRoutes(_ v: AVRoutePickerView) { MainActor.assumeIsolated { player.airPlayPickerClosed() } }
    }
    func makeCoordinator() -> Delegate { Delegate(player) }
    func makeNSView(context: Context) -> AVRoutePickerView {
        let v = AVRoutePickerView()
        v.player = player.cast.player
        v.delegate = context.coordinator
        v.isRoutePickerButtonBordered = false
        v.setRoutePickerButtonColor(.white, for: .normal)
        v.setRoutePickerButtonColor(.lightGray, for: .normalHighlighted)
        v.setRoutePickerButtonColor(.controlAccentColor, for: .active)
        v.setRoutePickerButtonColor(.controlAccentColor, for: .activeHighlighted)
        return v
    }
    func updateNSView(_ v: AVRoutePickerView, context: Context) {}
}

/// Obraz z AVPlayeru, než ho převezme televize.
struct AirPlaySurface: NSViewRepresentable {
    let player: AVPlayer
    final class Host: NSView {
        init(_ p: AVPlayer) {
            super.init(frame: .zero)
            let l = AVPlayerLayer(player: p)
            l.backgroundColor = .black
            layer = l
            wantsLayer = true
        }
        required init?(coder: NSCoder) { nil }
        override var mouseDownCanMoveWindow: Bool { true }
    }
    func makeNSView(context: Context) -> Host { Host(player) }
    func updateNSView(_ v: Host, context: Context) {}
}
