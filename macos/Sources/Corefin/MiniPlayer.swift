import AppKit
import JellyfinCore
import SwiftUI

/// Obraz v obraze. Systémový PiP umí jen AVPlayer, mpv proto kreslí do vlastního malého okna,
/// které je vidět na všech plochách i nad aplikacemi na celou obrazovku.
@MainActor
final class MiniPlayerWindow: NSObject, NSWindowDelegate {
    private var panel: NSPanel?
    private weak var player: Player?

    func show(_ app: AppModel) {
        guard panel == nil else { return }
        player = app.player
        let ratio = Self.ratio(app.player), w = 420.0
        let p = NSPanel(contentRect: NSRect(x: 0, y: 0, width: w, height: w / ratio),
                        styleMask: [.titled, .closable, .resizable, .fullSizeContentView, .nonactivatingPanel], backing: .buffered, defer: false)
        p.titleVisibility = .hidden
        p.titlebarAppearsTransparent = true
        p.title = app.player.current?.title ?? ""
        for b in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] { p.standardWindowButton(b)?.isHidden = true }
        p.isFloatingPanel = true
        p.level = .floating
        p.hidesOnDeactivate = false
        p.isMovableByWindowBackground = true
        p.isReleasedWhenClosed = false
        p.backgroundColor = .black
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        p.contentAspectRatio = NSSize(width: ratio, height: 1)
        p.minSize = NSSize(width: 240, height: 240 / ratio)
        p.delegate = self
        p.contentView = NSHostingView(rootView: MiniPlayerView().environment(app).environment(app.player))
        if let s = NSScreen.main?.visibleFrame { p.setFrameOrigin(NSPoint(x: s.maxX - w - 20, y: s.minY + 20)) }
        p.orderFrontRegardless()
        panel = p
    }
    func hide() {
        panel?.delegate = nil
        panel?.contentView = nil
        panel?.close()
        panel = nil
    }
    func windowWillClose(_ n: Notification) { player?.stop() }

    private static func ratio(_ p: Player) -> Double {
        let v = p.plan?.source.mediaStreams?.first { $0.type == "Video" }
        guard let w = v?.width, let h = v?.height, w > 0, h > 0 else { return 16 / 9 }
        return min(3, max(0.5, Double(w) / Double(h)))
    }
}

struct MiniPlayerView: View {
    @Environment(Player.self) private var player
    @LocalState private var hover = false
    @AppStorage("skipStep") private var skipStep = 10.0

    var body: some View {
        ZStack {
            Color.black
            if let e = player.engine { VideoSurface(layer: e.layer) }
            if let e = player.error { Text(e).font(.caption).multilineTextAlignment(.center).padding() }
            else if player.loading || player.buffering { ProgressView() }
            if hover || player.paused || player.error != nil {
                ZStack {
                    Color.black.opacity(0.4).allowsHitTesting(false)
                    HStack(spacing: 22) {
                        if !player.isLive { button("gobackward.\(Int(skipStep))", "O \(Int(skipStep)) s zpět", 18) { player.seek(by: -skipStep) } }
                        button(player.paused ? "play.fill" : "pause.fill", "Přehrát nebo pozastavit", 28) { player.togglePause() }
                        if !player.isLive { button("goforward.\(Int(skipStep))", "O \(Int(skipStep)) s vpřed", 18) { player.seek(by: skipStep) } }
                    }
                    HStack {
                        button("xmark", "Zavřít", 13) { player.stop() }
                        Spacer()
                        button("pip.exit", "Zpátky do velkého okna", 15) { player.mini = false }
                    }.padding(10).frame(maxHeight: .infinity, alignment: .top)
                    if !player.isLive, player.duration > 0 {
                        ProgressView(value: min(1, player.position / player.duration)).tint(.white).padding(10).frame(maxHeight: .infinity, alignment: .bottom).allowsHitTesting(false)
                    }
                }.transition(.opacity)
            }
        }
        .foregroundStyle(.white).environment(\.colorScheme, .dark).ignoresSafeArea()
        .onHover { h in withAnimation(.easeOut(duration: 0.15)) { hover = h } }
        .onTapGesture(count: 2) { player.mini = false }
    }
    private func button(_ s: String, _ help: LocalizedStringKey, _ size: CGFloat, _ f: @escaping () -> Void) -> some View {
        Button(action: f) { Image(systemName: s).font(.system(size: size, weight: .semibold)).frame(minWidth: 30, minHeight: 30).contentShape(.rect) }.buttonStyle(.plain).tip(help)
    }
}
