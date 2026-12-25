import AppKit
import JellyfinCore
import SwiftUI

struct VideoSurface: NSViewRepresentable {
    let layer: VideoLayer
    final class Host: NSView {
        let video: VideoLayer
        init(_ v: VideoLayer) { video = v; super.init(frame: .zero); wantsLayer = true; layer?.backgroundColor = .black; layer?.addSublayer(v) }
        required init?(coder: NSCoder) { nil }
        override func layout() { super.layout(); sync() }
        override func viewDidChangeBackingProperties() { super.viewDidChangeBackingProperties(); sync() }
        private func sync() {
            guard bounds.width > 1 else { return }
            CATransaction.begin(); CATransaction.setDisableActions(true)
            let s = window?.backingScaleFactor ?? 2
            video.frame = bounds; video.contentsScale = s
            video.drawableSize = CGSize(width: bounds.width * s, height: bounds.height * s)
            CATransaction.commit()
        }
        override var mouseDownCanMoveWindow: Bool { true }
    }
    func makeNSView(context: Context) -> Host { Host(layer) }
    func updateNSView(_ v: Host, context: Context) {}
}

struct PlayerView: View {
    @Environment(AppModel.self) private var app
    @Environment(Player.self) private var player
    @LocalState private var showUI = true
    @LocalState private var hideTask: Task<Void, Never>?
    @LocalState private var window: NSWindow?
    @LocalState private var monitor: Any?
    @LocalState private var onTop = false
    @LocalState private var channelList = false
    @LocalState private var showGroup = false
    @AppStorage("skipStep") private var skipStep = 10.0

    var body: some View {
        ZStack {
            Color.black
            if player.videoOpen, let e = player.engine { VideoSurface(layer: e.layer) }
            if player.airPlay {
                AirPlaySurface(player: player.cast.player)
                if player.casting, player.error == nil {
                    ContentUnavailableView("Hraje přes AirPlay", systemImage: "airplay.video", description: Text("Ovládat to můžeš dál odsud. Zpátky na Mac přepneš tlačítkem AirPlay.")).background(.black)
                }
            }
            Color.clear.contentShape(.rect)
                .onTapGesture(count: 2) { window?.toggleFullScreen(nil) }
                .gesture(WindowDragGesture())
            if let e = player.error { errorPanel(e) } else if player.loading || player.buffering { ProgressView().controlSize(.large).colorScheme(.dark) }
            if showUI || player.paused || player.error != nil || player.pickingRoute || player.casting { overlay.transition(.opacity) }
            if let s = player.activeSegment { skip(s) }
        }
        .overlay(alignment: .trailing) { if channelList { queuePanel } }
        .ignoresSafeArea()
        .environment(\.colorScheme, .dark)
        .background(WindowReader { w in
            window = w; w?.isMovableByWindowBackground = true
            if let w, Prefs.openFullscreen, !w.styleMask.contains(.fullScreen) { w.toggleFullScreen(nil) }
        })
        .onContinuousHover { if case .active = $0 { wake() } }
        .onAppear { wake(); installKeys() }
        .onDisappear {
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
            NSCursor.setHiddenUntilMouseMoves(false)
            if player.isVideo, !player.mini { player.stop() }
        }
        .onChange(of: player.current?.id) { wake() }
        .navigationTitle(player.current?.title ?? String(localized: "Přehrávač"))
    }

    private func wake() {
        withAnimation(.easeOut(duration: 0.15)) { showUI = true }
        setTitlebar(true)
        hideTask?.cancel()
        hideTask = Task {
            try? await Task.sleep(for: .seconds(3))
            guard !Task.isCancelled, !player.paused, player.error == nil, !channelList, !showGroup, !player.pickingRoute, !player.casting else { return }
            withAnimation(.easeIn(duration: 0.3)) { showUI = false }
            setTitlebar(false)
            if window?.isKeyWindow == true { NSCursor.setHiddenUntilMouseMoves(true) }
        }
    }
    private func setTitlebar(_ on: Bool) {
        for b in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] { window?.standardWindowButton(b)?.isHidden = !on }
    }

    private func installKeys() {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { e in
            MainActor.assumeIsolated {
                guard let window, e.window === window, e.modifierFlags.intersection([.command, .control, .option]).isEmpty else { return e }
                switch e.keyCode {
                case 49: player.togglePause()                                       // mezerník
                case 123: player.seek(by: -skipStep)
                case 124: player.seek(by: skipStep)
                case 126: if player.isLive { player.next() } else { player.volume = min(130, player.volume + 5) }
                case 125: if player.isLive { player.previousChannel() } else { player.volume = max(0, player.volume - 5) }
                case 53:                                                            // Esc
                    if channelList { channelList = false } else if window.styleMask.contains(.fullScreen) { window.toggleFullScreen(nil) } else { player.stop() }
                default:
                    switch e.charactersIgnoringModifiers?.lowercased() {
                    case "f": window.toggleFullScreen(nil)
                    case "m": player.muted.toggle()
                    case "o": if !player.airPlay { player.mini = true }
                    case "n": player.next()
                    case "p": player.previous()
                    case "s": if let g = player.activeSegment { player.skip(g) }
                    case ".": player.frameStep()
                    default: return e
                    }
                }
                wake()
                return nil
            }
        }
    }

    private func errorPanel(_ e: String) -> some View {
        VStack(spacing: 14) {
            Text(e).font(.title3).multilineTextAlignment(.center)
            HStack { Button("Zkusit znovu") { player.retry() }; if player.airPlay { Button("Přehrát na Macu") { player.switchOutput(airPlay: false) } }; if player.hasNext { Button(player.isLive ? "Další kanál" : "Další") { player.next() } } }
        }.padding(24).frame(maxWidth: 440).background(.regularMaterial, in: .rect(cornerRadius: 14))
    }

    private func skip(_ s: MediaSegment) -> some View {
        let t: LocalizedStringKey = ["Intro": "Přeskočit úvod", "Recap": "Přeskočit shrnutí", "Outro": "Přeskočit titulky", "Commercial": "Přeskočit reklamu"][s.type ?? ""] ?? "Přeskočit"
        return Button(t) { player.skip(s) }
            .controlSize(.extraLarge).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing).padding(.trailing, 28).padding(.bottom, 120)
    }

    private var overlay: some View {
        VStack(spacing: 0) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(heading.0).font(.title2.bold()).lineLimit(1)
                    if let s = heading.1 { Text(s).foregroundStyle(.white.opacity(0.75)).lineLimit(1) }
                }
                Spacer()
                Button { onTop.toggle(); window?.level = onTop ? .floating : .normal } label: { Image(systemName: onTop ? "pin.fill" : "pin") }
                    .tip(onTop ? "Zrušit okno vždy navrchu" : "Okno vždy navrchu")
            }
            .padding(.horizontal, 24).padding(.top, 38).padding(.bottom, 40)
            .background(LinearGradient(colors: [.black.opacity(0.7), .clear], startPoint: .top, endPoint: .bottom))
            Spacer()
            VStack(spacing: 10) {
                if player.isLive { LiveBar() } else { SeekBar() }
                controls
            }
            .padding(.horizontal, 24).padding(.bottom, 18).padding(.top, 50)
            .background(LinearGradient(colors: [.clear, .black.opacity(0.8)], startPoint: .top, endPoint: .bottom))
        }
        .foregroundStyle(.white).buttonStyle(.plain)
    }

    private var heading: (String, String?) {
        guard let i = player.current else { return ("", nil) }
        if i.isChannel { return (i.title, nil) }
        if i.type == "Episode" { return (i.seriesName ?? i.title, i.cardSubtitle) }
        return (i.title, i.productionYear.map(String.init))
    }

    private var controls: some View {
        @Bindable var player = player
        return HStack(spacing: 20) {
            icon("backward.end.fill", player.isLive ? "Předchozí kanál" : "Předchozí") { if player.isLive { player.previousChannel() } else { player.previous() } }.disabled(!player.hasPrevious && player.isLive)
            icon("gobackward.\(Int(skipStep))", "O \(Int(skipStep)) s zpět") { player.seek(by: -skipStep) }
            Button { player.togglePause() } label: { Image(systemName: player.paused ? "play.fill" : "pause.fill").font(.system(size: 30)).frame(width: 36) }.tip("Přehrát nebo pozastavit (mezerník)")
            icon("goforward.\(Int(skipStep))", "O \(Int(skipStep)) s vpřed") { player.seek(by: skipStep) }
            icon("forward.end.fill", player.isLive ? "Další kanál" : "Další") { player.next() }.disabled(!player.hasNext)
            HStack(spacing: 8) {
                icon(player.muted || player.volume == 0 ? "speaker.slash.fill" : "speaker.wave.2.fill", "Ztlumit (M)") { player.muted.toggle() }
                Slider(value: $player.volume, in: 0...130).frame(width: 90).controlSize(.small).help("Hlasitost \(Int(player.volume)) %")
            }
            Spacer()
            if player.isTranscoding, !player.airPlay { Text("Převádí server").font(.caption).foregroundStyle(.white.opacity(0.7)).tip("Server video při přehrávání převádí do jiného formátu nebo kvality.") }
            AirPlayButton(player: player).frame(width: 26, height: 26).tip("AirPlay")
            audioMenu
            if player.airPlay { airPlaySubtitleMenu } else { subtitleMenu }
            settingsMenu
            if !player.isLive {
                Button { showGroup.toggle() } label: {
                    HStack(spacing: 4) { Image(systemName: app.sync.active ? "person.2.fill" : "person.2"); if app.sync.active { Text("\(app.sync.members.count)").font(.caption).monospacedDigit() } }
                }.tip("Společné sledování").popover(isPresented: $showGroup) { SyncPlayView().padding(16).frame(width: 340).buttonStyle(.automatic).foregroundStyle(.primary) }
            }
            if !player.airPlay { icon("pip.enter", "Obraz v obraze (O)") { player.mini = true } }
            if player.queue.count > 1 { icon("list.bullet", player.isLive ? "Kanály" : "Fronta") { channelList.toggle() } }
            icon("arrow.up.left.and.arrow.down.right", "Celá obrazovka (F)") { window?.toggleFullScreen(nil) }
        }.font(.title3)
    }

    private func icon(_ s: String, _ help: LocalizedStringKey, _ f: @escaping () -> Void) -> some View {
        Button(action: f) { Image(systemName: s).frame(minWidth: 24, minHeight: 24).contentShape(.rect) }.tip(help)
    }
    private func menu<C: View>(_ s: String, _ help: LocalizedStringKey, @ViewBuilder _ c: () -> C) -> some View {
        Menu(content: c) { Image(systemName: s) }.menuStyle(.button).menuIndicator(.hidden).fixedSize().tip(help)
    }

    private func check(_ t: Text, _ on: Bool, _ f: @escaping () -> Void) -> some View {
        Toggle(isOn: Binding { on } set: { _ in f() }) { t }
    }

    @ViewBuilder private var audioMenu: some View {
        let server = (player.plan?.source.mediaStreams ?? []).filter { $0.type == "Audio" }
        menu("waveform", "Zvuk") {
            if player.isTranscoding {
                ForEach(server, id: \.index) { s in Button(s.displayTitle ?? String(localized: "Stopa \(s.index)")) { player.selectServerStream(audio: s.index) } }
            } else {
                ForEach(player.tracks.filter { $0.kind == .audio }) { t in check(Text(t.title), t.selected) { player.select(.audio, t.mpvId) } }
            }
        }
    }
    @ViewBuilder private var subtitleMenu: some View {
        let t = player.tracks.filter { $0.kind == .sub }
        menu("captions.bubble", "Titulky") {
            check(Text("Vypnuté"), !t.contains(where: \.selected)) { player.select(.sub, nil) }
            ForEach(t) { x in check(Text(x.title), x.selected) { player.select(.sub, x.mpvId) } }
            if player.isTranscoding {
                let shown = Set(player.plan?.subtitles.map(\.index) ?? [])
                ForEach((player.plan?.source.mediaStreams ?? []).filter { $0.type == "Subtitle" && !shown.contains($0.index) }, id: \.index) { s in
                    Button("\(s.displayTitle ?? String(localized: "Titulky")) (vypálit do obrazu)") { player.selectServerStream(subtitle: s.index) }
                }
            }
            Divider()
            Button("Větší písmo") { Prefs.subScale += 0.1; player.applyPrefs() }
            Button("Menší písmo") { Prefs.subScale -= 0.1; player.applyPrefs() }
            Button("Titulky o 0,1 s dřív") { player.engine?.command("add", "sub-delay", "-0.1") }
            Button("Titulky o 0,1 s později") { player.engine?.command("add", "sub-delay", "0.1") }
        }
    }
    private var airPlaySubtitleMenu: some View {
        let now = player.serverSubtitle
        return menu("captions.bubble", "Titulky") {
            check(Text("Vypnuté"), now == nil) { player.selectServerStream(subtitle: -1) }
            ForEach((player.plan?.source.mediaStreams ?? []).filter { $0.type == "Subtitle" }, id: \.index) { s in
                check(Text(s.displayTitle ?? String(localized: "Titulky")), s.index == now) { player.selectServerStream(subtitle: s.index) }
            }
        }
    }
    private var settingsMenu: some View {
        menu("gearshape", "Nastavení přehrávání") {
            Menu("Kvalita") { ForEach(SettingsView.qualities, id: \.1) { q in check(Text(q.0), player.quality == q.1) { player.setQuality(q.1) } } }
            if !player.isLive {
                if !app.sync.active { Menu("Rychlost") { ForEach([0.5, 0.75, 1, 1.25, 1.5, 1.75, 2], id: \.self) { r in check(Text(r.formatted(.number) + "×"), player.rate == r) { player.rate = r } } } }
                if let c = player.details?.chapters, !c.isEmpty {
                    Menu("Kapitoly") { ForEach(c, id: \.self) { x in let s = Double(x.startPositionTicks) / ticksPerSecond; Button("\(clock(s))  \(x.name ?? "")") { player.seek(to: s) } } }
                }
                if let v = player.details?.mediaSources, v.count > 1 {
                    Menu("Verze") { ForEach(v, id: \.self) { s in check(Text(s.name ?? String(localized: "Verze")), s.id == player.plan?.source.id) { if let id = s.id { player.play(version: id) } } } }
                }
            }
            if !player.airPlay { Menu("Poměr stran") {
                Button("Podle videa") { player.engine?.set("video-aspect-override", "no"); player.engine?.set("panscan", "0") }
                Button("16:9") { player.engine?.set("video-aspect-override", "16:9") }
                Button("4:3") { player.engine?.set("video-aspect-override", "4:3") }
                Button("Vyplnit okno") { player.engine?.set("panscan", "1") }
            } }
        }
    }

    private var queuePanel: some View {
        ScrollViewReader { sc in
            List(Array(player.queue.enumerated()), id: \.offset) { n, i in
                Button { player.jump(to: n) } label: {
                    HStack {
                        VStack(alignment: .leading) {
                            Text([i.channelNo, i.type == "Episode" ? i.episodeCode : nil, i.name].compactMap { $0 }.joined(separator: "  ")).fontWeight(n == player.index ? .bold : .regular).lineLimit(1)
                            if let p = i.currentProgram?.value.name { Text(p).font(.caption).foregroundStyle(.secondary).lineLimit(1) }
                        }
                        Spacer()
                    }.contentShape(.rect)
                }.buttonStyle(.plain).id(n)
            }
            .scrollContentBackground(.hidden).onAppear { sc.scrollTo(player.index, anchor: .center) }
        }.frame(width: 290).background(.regularMaterial).padding(.top, 30)
    }
}

struct WindowReader: NSViewRepresentable {
    let found: (NSWindow?) -> Void
    final class V: NSView {
        var found: ((NSWindow?) -> Void)?
        override func viewDidMoveToWindow() { let w = window; DispatchQueue.main.async { [found] in found?(w) } }
    }
    func makeNSView(context: Context) -> V { let v = V(); v.found = found; return v }
    func updateNSView(_ v: V, context: Context) {}
}

struct SeekBar: View {
    @Environment(AppModel.self) private var app
    @Environment(Player.self) private var player
    @LocalState private var drag: Double?
    @LocalState private var hover: CGFloat?
    var compact = false

    var body: some View {
        let d = max(player.duration, 0.1), pos = drag ?? player.position
        HStack(spacing: 12) {
            Text(clock(pos)).monospacedDigit().font(.callout)
            GeometryReader { g in
                let w = g.size.width
                ZStack(alignment: .leading) {
                    Capsule().fill(.primary.opacity(0.22)).frame(height: 5)
                    Capsule().fill(.primary.opacity(0.25)).frame(width: w * min(1, player.cachedUntil / d), height: 5)
                    Capsule().fill(.tint).frame(width: w * min(1, pos / d), height: 5)
                    if !compact { ForEach(player.details?.chapters ?? [], id: \.self) { c in
                        if c.startPositionTicks > 0 { Rectangle().fill(.black.opacity(0.6)).frame(width: 2, height: 5).offset(x: w * Double(c.startPositionTicks) / ticksPerSecond / d) }
                    } }
                    Circle().fill(.white).shadow(radius: 1).frame(width: 13, height: 13).offset(x: w * min(1, pos / d) - 6.5)
                }
                .frame(maxHeight: .infinity).contentShape(.rect)
                .gesture(DragGesture(minimumDistance: 0)
                    .onChanged { drag = min(1, max(0, $0.location.x / w)) * d; hover = $0.location.x }
                    .onEnded { _ in if let drag { player.seek(to: drag) }; drag = nil })
                .onContinuousHover { if case .active(let p) = $0 { hover = p.x } else { hover = nil } }
                .overlay(alignment: .bottomLeading) {
                    if let hover, !compact {
                        let t = min(1, max(0, hover / w)) * d
                        VStack(spacing: 4) { TrickplayThumb(time: t); Text(clock(t)).font(.caption).monospacedDigit().padding(4).background(.black.opacity(0.7), in: .rect(cornerRadius: 4)) }
                            .fixedSize().frame(width: 0).offset(x: min(max(hover, 110), max(110, w - 110)), y: -24).allowsHitTesting(false)
                    }
                }
            }.frame(height: 20)
            .accessibilityElement().accessibilityLabel("Pozice").accessibilityValue(clock(pos))
            .accessibilityAdjustableAction { player.seek(by: $0 == .increment ? 10 : -10) }
            Text(compact ? clock(d) : "−" + clock(d - pos)).monospacedDigit().font(.callout)
        }
    }
}

/// Náhled scény nad posuvníkem. Server má miniatury poskládané do dlaždic.
struct TrickplayThumb: View {
    @Environment(AppModel.self) private var app
    @Environment(Player.self) private var player
    let time: Double
    @LocalState private var tile: (url: URL, image: NSImage)?

    var body: some View {
        if let i = player.current, let sizes = player.details?.trickplay?[player.plan?.source.id ?? ""] ?? player.details?.trickplay?.values.first,
           let t = sizes.values.min(by: { abs($0.width - 320) < abs($1.width - 320) }), t.interval > 0, t.tileWidth > 0, t.tileHeight > 0 {
            let n = min(t.thumbnailCount - 1, Int(time * 1000) / t.interval), per = t.tileWidth * t.tileHeight, k = max(0, n) % per
            let u = app.client?.url("/Videos/\(i.id)/Trickplay/\(t.width)/\(max(0, n) / per).jpg", ["mediaSourceId": player.plan?.source.id, "ApiKey": app.client?.token])
            let s = 200 / CGFloat(t.width), h = CGFloat(t.height) * s
            ZStack(alignment: .topLeading) {
                Color.clear
                if let tile = tile?.url == u ? tile?.image : nil {
                    Image(nsImage: tile).resizable().frame(width: 200 * CGFloat(t.tileWidth), height: h * tile.size.height / tile.size.width * CGFloat(t.tileWidth) * CGFloat(t.width) / CGFloat(t.height))
                        .offset(x: -CGFloat(k % t.tileWidth) * 200, y: -CGFloat(k / t.tileWidth) * h)
                }
            }
            .frame(width: 200, height: h, alignment: .topLeading).clipShape(.rect(cornerRadius: 6))
            .task(id: u) { if let u, let i = await ImageStore.shared.load(u), !Task.isCancelled { tile = (u, i) } }
        }
    }
}

struct LiveBar: View {
    @Environment(AppModel.self) private var app
    @Environment(Player.self) private var player
    @LocalState private var program: Item?
    var body: some View {
        TimelineView(.periodic(from: .now, by: 15)) { t in
            HStack(spacing: 12) {
                Text("ŽIVĚ").font(.caption.bold()).padding(.horizontal, 7).padding(.vertical, 3).background(.red, in: .rect(cornerRadius: 4))
                if let p = program {
                    Text(p.title).lineLimit(1)
                    Text(p.startDate?.hm ?? "").monospacedDigit().foregroundStyle(.white.opacity(0.75))
                    ProgressView(value: p.progress(at: t.date) ?? 0).tint(.white)
                    Text(p.endDate?.hm ?? "").monospacedDigit().foregroundStyle(.white.opacity(0.75))
                } else { Spacer() }
            }
        }
        .task(id: player.current?.id) {
            program = player.current?.currentProgram?.value
            while !Task.isCancelled, let id = player.current?.id, let c = app.client {
                if let p = try? await c.programs(channelIds: [id], from: Date(), to: Date()).first { program = p }
                try? await Task.sleep(for: .seconds(60))
            }
        }
    }
}

struct MusicBar: View {
    @Environment(AppModel.self) private var app
    @Environment(Player.self) private var player
    @LocalState private var expanded = false
    var body: some View {
        @Bindable var player = player
        VStack(spacing: 0) {
            Divider()
            HStack(spacing: 14) {
                Button { expanded.toggle() } label: {
                    HStack(spacing: 10) {
                        RemoteImage(url: player.current.flatMap { app.client?.poster($0, width: 200) }, symbol: "music.note").frame(width: 46, height: 46).clipShape(.rect(cornerRadius: 6))
                        VStack(alignment: .leading) {
                            Text(player.current?.title ?? "").fontWeight(.medium).lineLimit(1)
                            Text(player.error ?? player.current?.artists?.joined(separator: ", ") ?? "").font(.caption).foregroundStyle(player.error == nil ? AnyShapeStyle(.secondary) : AnyShapeStyle(.red)).lineLimit(1)
                        }
                    }.contentShape(.rect)
                }.tip("Text a fronta").frame(width: 220, alignment: .leading)
                Button { player.previous() } label: { Image(systemName: "backward.fill") }.tip("Předchozí")
                Button { player.togglePause() } label: { Image(systemName: player.paused ? "play.fill" : "pause.fill").font(.title2).frame(width: 24) }.tip("Přehrát nebo pozastavit")
                Button { player.next() } label: { Image(systemName: "forward.fill") }.disabled(!player.hasNext).tip("Další")
                SeekBar(compact: true)
                Button { player.repeatAll.toggle() } label: { Image(systemName: "repeat").foregroundStyle(player.repeatAll ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary)) }.tip("Opakovat frontu")
                Slider(value: $player.volume, in: 0...130).frame(width: 80).controlSize(.small).help("Hlasitost")
                Button { player.stop() } label: { Image(systemName: "xmark") }.tip("Zastavit")
            }.buttonStyle(.plain).padding(.horizontal, 16).padding(.vertical, 8)
        }
        .background(.bar)
        .popover(isPresented: $expanded, arrowEdge: .top) { NowPlaying().environment(app).environment(player) }
    }
}

struct NowPlaying: View {
    @Environment(AppModel.self) private var app
    @Environment(Player.self) private var player
    @LocalState private var tab = "Fronta"
    @LocalState private var lyrics: [LyricLine] = []
    var body: some View {
        VStack {
            Picker("", selection: $tab) { Text("Fronta").tag("Fronta"); Text("Text").tag("Text") }.pickerStyle(.segmented).labelsHidden().padding([.top, .horizontal])
            if tab == "Fronta" {
                List(Array(player.queue.enumerated()), id: \.offset) { n, i in TrackRow(item: i, number: n + 1) { player.jump(to: n) } }
            } else if lyrics.isEmpty { ContentUnavailableView("Skladba nemá text", systemImage: "text.quote") }
            else {
                let now = lyrics.lastIndex { $0.start.map { Double($0) / ticksPerSecond <= player.position } ?? false }
                ScrollViewReader { sc in
                    ScrollView {
                        VStack(alignment: .leading, spacing: 10) {
                            ForEach(Array(lyrics.enumerated()), id: \.offset) { n, l in
                                Text(l.text ?? "").font(.title3.weight(n == now ? .bold : .regular)).foregroundStyle(n == now || now == nil ? .primary : .secondary).id(n)
                                    .onTapGesture { if let s = l.start { player.seek(to: Double(s) / ticksPerSecond) } }
                            }
                        }.padding().frame(maxWidth: .infinity, alignment: .leading)
                    }.onChange(of: now) { _, n in withAnimation { sc.scrollTo(n, anchor: .center) } }
                }
            }
        }
        .frame(width: 400, height: 460)
        .task(id: player.current?.id) {
            lyrics = []
            if let i = player.current, let c = app.client { lyrics = (try? await c.lyrics(i.id)) ?? [] }
        }
    }
}
