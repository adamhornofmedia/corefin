import JellyfinCore
import SwiftUI

struct LiveTVView: View {
    @LocalState private var tab = "Kanály"
    var body: some View {
        VStack(spacing: 0) {
            Picker("", selection: $tab) { 
                Text("Kanály").tag("Kanály"); Text("Program").tag("Program"); Text("Nahrávky").tag("Nahrávky"); Text("Plán nahrávání").tag("Plán nahrávání")
            }
                .pickerStyle(.segmented).labelsHidden().frame(width: 440).padding(.vertical, 10)
            switch tab {
            case "Program": GuideView()
            case "Nahrávky": RecordingsView()
            case "Plán nahrávání": TimersView()
            default: ChannelsView()
            }
        }
        .frame(maxHeight: .infinity, alignment: .top)
        .navigationTitle("Živá TV")
    }
}

struct ChannelCard: View {
    @Environment(AppModel.self) private var app
    @Environment(Player.self) private var player
    let channel: Item
    var all: [Item]?
    @LocalState private var hover = false
    var body: some View {
        let p = channel.currentProgram?.value
        Button { if let all, let n = all.firstIndex(of: channel) { player.play(all, at: n) } else { app.play(channel) } } label: {
            HStack(spacing: 12) {
                RemoteImage(url: app.client?.poster(channel, width: 200), symbol: channel.symbol, fit: true).frame(width: 64, height: 48)
                VStack(alignment: .leading, spacing: 3) {
                    Text([channel.channelNo, channel.name].compactMap { $0 }.joined(separator: "  ")).font(.headline).lineLimit(1)
                    Text(p?.name ?? String(localized: "Bez programu")).foregroundStyle(.secondary).lineLimit(1)
                    if let p, let v = p.progress() {
                        ProgressView(value: v).help("\(p.startDate?.hm ?? "")–\(p.endDate?.hm ?? "")")
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(12).frame(height: 82)
            .background(.quaternary.opacity(hover ? 0.9 : 0.45), in: .rect(cornerRadius: 10)).contentShape(.rect)
        }
        .buttonStyle(.plain).onHover { hover = $0 }
        .contextMenu {
            Button("Program kanálu") { app.path.append(.item(channel)) }
            Button(app.data(channel)?.isFavorite == true ? "Odebrat z oblíbených" : "Přidat k oblíbeným") { app.toggleFavorite(channel) }
        }
    }
}

struct ChannelsView: View {
    @Environment(AppModel.self) private var app
    @LocalState private var filter = ""
    @LocalState private var minute = 0
    @AppStorage("favoriteChannels") private var favorites = false
    var body: some View {
        Loader(minute) { try await $0.channels() } content: { all in
            let shown = all.filter { (!favorites || app.data($0)?.isFavorite == true) && (filter.isEmpty || $0.title.localizedStandardContains(filter) || $0.channelNo == filter) }
            VStack(spacing: 0) {
                HStack {
                    TextField("Najít kanál", text: $filter).textFieldStyle(.roundedBorder).frame(width: 220)
                    Toggle("Jen oblíbené", isOn: $favorites)
                    Spacer()
                }.padding(.horizontal, 24).padding(.bottom, 10)
                if shown.isEmpty { ContentUnavailableView(all.isEmpty ? "Server nemá žádné kanály" : "Žádný kanál neodpovídá", systemImage: "antenna.radiowaves.left.and.right.slash") }
                else {
                    ScrollView {
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 260), spacing: 12)], spacing: 12) { ForEach(shown) { ChannelCard(channel: $0, all: shown) } }
                            .padding(.horizontal, 24).padding(.bottom, 24)
                    }
                }
            }
        }
        .task { while !Task.isCancelled { try? await Task.sleep(for: .seconds(60)); minute += 1 } }
    }
}

/// Programová mřížka: kanály v řádcích, čas zleva doprava.
struct GuideView: View {
    @Environment(AppModel.self) private var app
    @LocalState private var start = GuideView.halfHour(Date())
    @LocalState private var selected: Item?
    @LocalState private var reload = 0
    private let span: TimeInterval = 3 * 3600
    private let label: CGFloat = 150

    static func halfHour(_ d: Date) -> Date { Date(timeIntervalSince1970: (d.timeIntervalSince1970 / 1800).rounded(.down) * 1800) }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Button { start -= span } label: { Image(systemName: "chevron.left") }.tip("Dřív")
                Button("Teď") { start = Self.halfHour(Date()) }
                Button { start += span } label: { Image(systemName: "chevron.right") }.tip("Později")
                DatePicker("", selection: Binding { start } set: { start = Self.halfHour($0) }).labelsHidden()
                Spacer()
            }.padding(.horizontal, 24).padding(.bottom, 10)
            Loader([AnyHashable(start), AnyHashable(reload)]) { [start, span] c in
                let ch = try await c.channels(), ids = ch.map(\.id)
                var by: [String: [Item]] = [:]
                try await withThrowingTaskGroup(of: [Item].self) { g in
                    for n in stride(from: 0, to: ids.count, by: 100) {
                        g.addTask { try await c.programs(channelIds: Array(ids[n..<min(n + 100, ids.count)]), from: start, to: start + span) }
                    }
                    for try await p in g { for x in p { by[x.channelId ?? "", default: []].append(x) } }
                }
                return (ch, by, start)
            } content: { channels, programs, from in
                if channels.isEmpty { ContentUnavailableView("Server nemá žádné kanály", systemImage: "antenna.radiowaves.left.and.right.slash") }
                else { grid(channels, programs, from) }
            }
        }
        .sheet(item: $selected, onDismiss: { reload += 1 }) { p in
            VStack(alignment: .leading) {
                ProgramDetail(program: p, onPlay: { selected = nil })
                HStack { Spacer(); Button("Zavřít") { selected = nil }.keyboardShortcut(.cancelAction) }
            }.padding(24).frame(width: 520)
        }
    }

    private func grid(_ channels: [Item], _ programs: [String: [Item]], _ from: Date) -> some View {
        GeometryReader { geo in
            let w = max(100, geo.size.width - label - 24), px = w / span
            VStack(spacing: 0) {
                ZStack(alignment: .topLeading) {
                    ForEach(0..<6) { n in Text((from + Double(n) * 1800).hm).font(.caption).foregroundStyle(.secondary).monospacedDigit().offset(x: label + 12 + CGFloat(n) * 1800 * px) }
                }.frame(width: geo.size.width, height: 20, alignment: .topLeading)
                ScrollView {
                    LazyVStack(spacing: 4) {
                        ForEach(channels) { c in
                            HStack(spacing: 0) {
                                Button { app.play(c) } label: {
                                    HStack(spacing: 8) {
                                        RemoteImage(url: app.client?.poster(c, width: 120), symbol: c.symbol, fit: true).frame(width: 40, height: 30)
                                        Text(c.title).font(.callout.weight(.medium)).lineLimit(2)
                                        Spacer(minLength: 0)
                                    }.frame(width: label, height: 52).contentShape(.rect)
                                }.buttonStyle(.plain).help("Pustit \(c.title)")
                                ZStack(alignment: .topLeading) {
                                    Rectangle().fill(.quaternary.opacity(0.2))
                                    ForEach(programs[c.id] ?? []) { p in block(p, from: from, px: px, width: w) }
                                }.frame(width: w, height: 52).clipped()
                            }.padding(.horizontal, 12)
                        }
                    }.padding(.bottom, 20)
                    .overlay(alignment: .topLeading) {
                        TimelineView(.periodic(from: .now, by: 30)) { t in
                            let x = t.date.timeIntervalSince(from)
                            if x > 0, x < span { Rectangle().fill(.red).frame(width: 2).offset(x: label + 12 + x * px).allowsHitTesting(false) }
                        }
                    }
                }
            }
        }
    }

    @ViewBuilder private func block(_ p: Item, from: Date, px: CGFloat, width: CGFloat) -> some View {
        if let s = p.startDate, let e = p.endDate {
            let x0 = max(0, s.timeIntervalSince(from) * px), x1 = min(width, e.timeIntervalSince(from) * px)
            if x1 - x0 > 2 {
                Button { selected = p } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 4) {
                            if p.timerId != nil { Image(systemName: "record.circle").foregroundStyle(.red).font(.caption) }
                            Text(p.title).lineLimit(1)
                        }
                        if x1 - x0 > 70 { Text(s.hm).font(.caption).foregroundStyle(.secondary).monospacedDigit() }
                    }
                    .padding(.horizontal, 8).frame(width: x1 - x0 - 2, height: 52, alignment: .leading)
                    .background(p.progress().map { $0 > 0 && $0 < 1 } == true ? AnyShapeStyle(.tint.opacity(0.28)) : AnyShapeStyle(.quaternary.opacity(0.7)), in: .rect(cornerRadius: 6))
                    .contentShape(.rect)
                }.buttonStyle(.plain).offset(x: x0).help("\(p.title), \(s.hm)–\(e.hm)")
            }
        }
    }
}

struct ProgramDetail: View {
    @Environment(AppModel.self) private var app
    let program: Item
    var onPlay: () -> Void = {}
    @LocalState private var timer: String?
    @LocalState private var seriesTimer: String?
    @LocalState private var busy = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(program.title).font(.title.bold())
            if let e = program.episodeTitle { Text(e).font(.title3) }
            Text([program.channelName, program.startDate?.dayAndTime, program.endDate.map { String(localized: "do \($0.hm)") }].compactMap { $0 }.joined(separator: "  ·  ")).foregroundStyle(.secondary)
            if let o = program.overview { ScrollView { Text(o).frame(maxWidth: .infinity, alignment: .leading).textSelection(.enabled) }.frame(maxHeight: 220) }
            HStack {
                if let v = program.progress(), v > 0, v < 1 {
                    Button { onPlay(); app.play(program) } label: { Label("Sledovat", systemImage: "play.fill") }.buttonStyle(.borderedProminent)
                }
                if app.user?.policy?.enableLiveTvManagement == true, program.endDate.map({ $0 > Date() }) ?? false {
                    if let t = timer { Button("Zrušit nahrávání") { act { try await $0.cancelTimer(t) } } }
                    else { Button { act { try await $0.record(programId: program.id, series: false) } } label: { Label("Nahrát", systemImage: "record.circle") } }
                    if program.isSeries == true {
                        if let t = seriesTimer { Button("Přestat nahrávat pořad") { act { try await $0.cancelTimer(t, series: true) } } }
                        else { Button("Nahrávat celý pořad") { act { try await $0.record(programId: program.id, series: true) } } }
                    }
                }
            }.controlSize(.large).disabled(busy)
        }
        .onAppear { timer = program.timerId; seriesTimer = program.seriesTimerId }
    }
    private func act(_ f: @escaping (JellyfinClient) async throws -> Void) {
        guard let c = app.client else { return }
        busy = true
        Task {
            defer { busy = false }
            do {
                try await f(c)
                let p: Item = try await c.get("/LiveTv/Programs/\(program.id)", ["userId": c.userId])
                timer = p.timerId; seriesTimer = p.seriesTimerId
            } catch { app.alert = error.localizedDescription }
        }
    }
}

struct ChannelDetail: View {
    @Environment(AppModel.self) private var app
    let channel: Item
    var body: some View {
        Loader(channel.id) { try await $0.programs(channelIds: [channel.id], from: Date(), to: Date() + 24 * 3600) } content: { ps in
            List {
                Button { app.play(channel) } label: { Label("Sledovat živě", systemImage: "play.fill") }.buttonStyle(.borderedProminent).controlSize(.large)
                ForEach(ps) { p in
                    Button { app.path.append(.item(p)) } label: {
                        HStack { Text(p.startDate?.dayAndTime ?? "").monospacedDigit().foregroundStyle(.secondary).frame(width: 110, alignment: .leading); Text(p.title); Spacer() }.contentShape(.rect)
                    }.buttonStyle(.plain).padding(.vertical, 4)
                }
            }
        }.navigationTitle(channel.title)
    }
}

struct RecordingsView: View {
    @Environment(AppModel.self) private var app
    var body: some View {
        Loader(app.refreshToken) { try await $0.recordings() } content: { r in
            if r.isEmpty { ContentUnavailableView("Žádné nahrávky", systemImage: "record.circle", description: Text("Pořad nahraješ z programu.")) }
            else { ScrollView { LazyVGrid(columns: [GridItem(.adaptive(minimum: 240), spacing: 18, alignment: .top)], spacing: 22) { ForEach(r) { Card(item: $0, shape: .wide, fixed: false) } }.padding(24) } }
        }
    }
}

struct TimersView: View {
    @Environment(AppModel.self) private var app
    @LocalState private var reload = 0
    var body: some View {
        Loader(reload) { try await $0.timers().sorted { ($0.startDate ?? .distantPast) < ($1.startDate ?? .distantPast) } } content: { t in
            if t.isEmpty { ContentUnavailableView("Nic není naplánováno", systemImage: "calendar.badge.clock") }
            else {
                List(t) { x in
                    HStack {
                        VStack(alignment: .leading) {
                            Text(x.name ?? "").font(.headline)
                            Text([x.channelName, x.startDate?.dayAndTime, x.endDate.map { String(localized: "do \($0.hm)") }].compactMap { $0 }.joined(separator: " · ")).foregroundStyle(.secondary)
                        }
                        Spacer()
                        if app.user?.policy?.enableLiveTvManagement == true {
                            Button("Zrušit") { app.run { try await $0.cancelTimer(x.id); reload += 1 } }
                        }
                    }.padding(.vertical, 4)
                }
            }
        }
    }
}
