import JellyfinCore
import SwiftUI

struct LibraryFilter: Equatable {
    var genres: Set<String> = []
    /// Začátek desetiletí, 0 = cokoli starší než 1950.
    var decade: Int?
    var only4K = false
    var hdr = false
    var audio = ""
    var subtitles = ""
    var favorites = false
    var unplayed = false

    var isActive: Bool { self != LibraryFilter() }

    func apply(to q: inout Query) {
        // Víc žánrů znamená kterýkoli z nich.
        if !genres.isEmpty { q["genres"] = genres.sorted().joined(separator: "|") }
        if let decade { q["years"] = (decade == 0 ? Array(1880..<1950) : Array(decade..<decade + 10)).map(String.init).joined(separator: ",") }
        if only4K { q["is4K"] = "true" }
        if !audio.isEmpty { q["audioLanguages"] = audio }
        if !subtitles.isEmpty { q["subtitleLanguages"] = subtitles }
        let f = [favorites ? "IsFavorite" : nil, unplayed ? "IsUnplayed" : nil].compactMap { $0 }
        if !f.isEmpty { q["filters"] = f.joined(separator: ",") }
        // Podle HDR server filtrovat neumí, pozná se to až z popisu obrazu.
        if hdr { q["fields"] = "PrimaryImageAspectRatio,Overview,ChildCount,MediaStreams" }
    }
}

struct FilterView: View {
    @Environment(AppModel.self) private var app
    @Binding var filter: LibraryFilter
    let parentId: String
    let types: String
    @LocalState private var options: LibraryFilters?
    @LocalState private var failed = false

    private var decades: [Int] { Array(stride(from: Calendar.current.component(.year, from: Date()) / 10 * 10, through: 1950, by: -10)) }

    var body: some View {
        Form {
            Section {
                Toggle("Jen nezhlédnuté", isOn: $filter.unplayed)
                Toggle("Jen oblíbené", isOn: $filter.favorites)
                if types == "Movie" { Toggle("Jen 4K", isOn: $filter.only4K); Toggle("Jen HDR", isOn: $filter.hdr) }
                Picker("Období", selection: $filter.decade) {
                    Text("Všechno").tag(Int?.none)
                    ForEach(decades, id: \.self) { d in Text(verbatim: "\(d)–\(d + 9)").tag(Int?.some(d)) }
                    Text("Starší").tag(Int?.some(0))
                }
                if types == "Movie" || types == "Series" {
                    language("Zvuk", options?.audioLanguages, $filter.audio)
                    language("Titulky", options?.subtitleLanguages, $filter.subtitles)
                }
            }
            if let g = options?.genres?.compactMap(\.name), !g.isEmpty {
                Section("Žánry") {
                    ForEach(g, id: \.self) { x in Toggle(x, isOn: Binding { filter.genres.contains(x) } set: { if $0 { filter.genres.insert(x) } else { filter.genres.remove(x) } }) }
                }
            } else if options == nil, !failed { ProgressView().controlSize(.small) }
            Button("Zrušit filtr") { filter = LibraryFilter() }.disabled(!filter.isActive)
        }
        .formStyle(.grouped).frame(width: 300, height: 460)
        .task { do { options = try await app.client?.filters(parentId: parentId, types: types) } catch { failed = true } }
    }

    @ViewBuilder private func language(_ t: LocalizedStringKey, _ all: [LibraryFilters.Language]?, _ v: Binding<String>) -> some View {
        if let all, !all.isEmpty {
            Picker(t, selection: v) {
                Text("Všechno").tag("")
                ForEach(all, id: \.value) { l in Text(Locale.current.localizedString(forLanguageCode: l.value) ?? l.name ?? l.value).tag(l.value) }
            }
        }
    }
}

/// Lišta s akcemi pro vybrané položky.
struct SelectionBar: View {
    @Environment(AppModel.self) private var app
    let items: [Item]
    let selectAll: () -> Void
    let done: () -> Void
    @LocalState private var busy = false

    var body: some View {
        let watchable = items.filter { ["Movie", "Episode", "Series", "Season", "Video"].contains($0.type) }
        let forPlaylist = items.filter(\.fitsPlaylist), forCollection = items.filter(\.fitsCollection)
        HStack(spacing: 10) {
            Text("Vybráno: \(items.count)").monospacedDigit()
            Button("Vybrat všechno", action: selectAll)
            Spacer()
            if busy { ProgressView().controlSize(.small) }
            Group {
                Menu("Označit") {
                    Button("Označit jako zhlédnuté") { mark(watchable) { try await $0.setPlayed($1.id, true) } }.disabled(watchable.isEmpty)
                    Button("Označit jako nezhlédnuté") { mark(watchable) { try await $0.setPlayed($1.id, false) } }.disabled(watchable.isEmpty)
                    Divider()
                    Button("Přidat k oblíbeným") { mark(items) { try await $0.setFavorite($1.id, true) } }
                    Button("Odebrat z oblíbených") { mark(items) { try await $0.setFavorite($1.id, false) } }
                }.fixedSize()
                if app.canManageCollections { Button("Přidat do kolekce…") { app.collecting = CollectionRequest(items: forCollection) }.disabled(forCollection.isEmpty) }
                Button("Přidat do playlistu…") { app.collecting = CollectionRequest(items: forPlaylist, playlist: true) }.disabled(forPlaylist.isEmpty)
                if app.canDownload { Button("Stáhnout") { app.download(items) } }
            }.disabled(items.isEmpty || busy)
            Button("Hotovo", action: done).keyboardShortcut(.cancelAction)
        }
        .padding(.horizontal, 16).padding(.vertical, 10).background(.bar)
    }
    private func mark(_ list: [Item], _ f: @escaping (JellyfinClient, Item) async throws -> UserData) {
        busy = true
        Task { await app.markAll(list, f); busy = false }
    }
}
