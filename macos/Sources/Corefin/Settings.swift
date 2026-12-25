import CoreAudio
import JellyfinCore
import SwiftUI

/// Nastavení uložená v tomhle Macu. Jazyky a automatický další díl patří k účtu na serveru.
enum Prefs {
    private static var d: UserDefaults { .standard }
    static var skipStep: Double { d.object(forKey: "skipStep") as? Double ?? 10 }
    static var skipIntro: Bool { d.bool(forKey: "skipIntro") }
    static var skipOutro: Bool { d.bool(forKey: "skipOutro") }
    /// Povoluje ovládání z jiných zařízení, dokud to uživatel nevypne.
    static var remoteControl: Bool { d.object(forKey: "remoteControl") as? Bool ?? true }
    static var openFullscreen: Bool { d.bool(forKey: "openFullscreen") }
    static var airPlayBitrate: Int? { let v = d.integer(forKey: "airPlayBitrate"); return v > 0 ? v : nil }
    static var subScale: Double {
        get { d.object(forKey: "subScale") as? Double ?? 1 }
        set { d.set(min(2.5, max(0.5, newValue)), forKey: "subScale") }
    }

    /// Volby mpv, které jdou měnit i za běhu.
    static var mpv: [(String, String)] {
        let color = d.string(forKey: "subColor") ?? "#FFFFFF"
        let device = d.string(forKey: "audioDevice") ?? ""
        let boost = ["1": "center_mix_level=1", "2": "center_mix_level=1.41"][d.string(forKey: "dialogBoost") ?? ""] ?? ""
        return [("sub-scale", String(subScale)), ("sub-color", color), ("sub-pos", String(Int(d.object(forKey: "subPos") as? Double ?? 100))),
                ("sub-border-style", d.bool(forKey: "subBox") ? "background-box" : "outline-and-shadow"),
                ("sub-back-color", d.bool(forKey: "subBox") ? "#B0000000" : "#00000000"),
                // Odpojené zařízení by znamenalo ticho, radši hrát do výchozího.
                ("audio-device", AudioDevice.all().contains { $0.uid == device } ? "coreaudio/" + device : "auto"),
                ("audio-spdif", d.bool(forKey: "passthrough") ? "ac3,dts" : ""), ("audio-swresample-o", boost)]
    }
}

struct AudioDevice: Hashable {
    var uid: String, name: String

    static func all() -> [AudioDevice] {
        var a = address(kAudioHardwarePropertyDevices), size: UInt32 = 0
        let sys = AudioObjectID(kAudioObjectSystemObject)
        guard AudioObjectGetPropertyDataSize(sys, &a, 0, nil, &size) == noErr else { return [] }
        var ids = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(sys, &a, 0, nil, &size, &ids) == noErr else { return [] }
        return ids.compactMap { id in
            var s = address(kAudioDevicePropertyStreams, kAudioObjectPropertyScopeOutput), n: UInt32 = 0
            guard AudioObjectGetPropertyDataSize(id, &s, 0, nil, &n) == noErr, n > 0,
                  let uid = string(id, kAudioDevicePropertyDeviceUID), let name = string(id, kAudioObjectPropertyName) else { return nil }
            return AudioDevice(uid: uid, name: name)
        }
    }
    private static func address(_ s: AudioObjectPropertySelector, _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> AudioObjectPropertyAddress {
        .init(mSelector: s, mScope: scope, mElement: kAudioObjectPropertyElementMain)
    }
    private static func string(_ id: AudioObjectID, _ s: AudioObjectPropertySelector) -> String? {
        var a = address(s), v: Unmanaged<CFString>?, n = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(id, &a, 0, nil, &n, &v) == noErr else { return nil }
        return v?.takeRetainedValue() as String?
    }
}

struct SettingsView: View {
    static let qualities: [(LocalizedStringKey, Int?)] = [("Originál (bez omezení)", nil), ("20 Mb/s", 20_000_000), ("10 Mb/s", 10_000_000), ("6 Mb/s", 6_000_000), ("3 Mb/s", 3_000_000), ("1,5 Mb/s", 1_500_000)]
    var body: some View {
        TabView {
            PlaybackSettings().tabItem { Label("Přehrávání", systemImage: "play.rectangle") }
            SubtitleSettings().tabItem { Label("Titulky", systemImage: "captions.bubble") }
            LanguageSettings().tabItem { Label("Jazyky", systemImage: "globe") }
            AudioSettings().tabItem { Label("Zvuk", systemImage: "speaker.wave.2") }
            AccountSettings().tabItem { Label("Účet", systemImage: "person.crop.circle") }
        }
        .formStyle(.grouped).frame(width: 520, height: 470)
    }
}

private struct Note: View {
    let text: LocalizedStringKey
    init(_ t: LocalizedStringKey) { text = t }
    var body: some View { Text(text).font(.caption).foregroundStyle(.secondary) }
}

private struct PlaybackSettings: View {
    @Environment(Player.self) private var player
    @Environment(AppModel.self) private var app
    @AppStorage("skipStep") private var skipStep = 10.0
    @AppStorage("skipIntro") private var skipIntro = false
    @AppStorage("skipOutro") private var skipOutro = false
    @AppStorage("openFullscreen") private var openFullscreen = false
    @AppStorage("airPlayBitrate") private var airPlayBitrate = 0
    @AppStorage("remoteControl") private var remoteControl = true
    var body: some View {
        @Bindable var player = player
        Form {
            Section {
                if app.user != nil {
                    Toggle("Automaticky přehrát další díl", isOn: Binding { app.user?.configuration?.enableNextEpisodeAutoPlay ?? true } set: { app.setServerPreference("EnableNextEpisodeAutoPlay", $0) })
                }
                Toggle("Přeskakovat úvod a shrnutí", isOn: $skipIntro)
                Toggle("Přeskakovat závěrečné titulky", isOn: $skipOutro)
                Note("Přeskakovat jde jen tam, kde server úseky zná. Když se do úvodu vrátíš, podruhé se nepřeskočí.")
            }
            Section {
                Picker("Délka skoku", selection: $skipStep) { ForEach([5.0, 10, 15, 30], id: \.self) { Text("\(Int($0)) s").tag($0) } }
                Toggle("Otevírat video na celou obrazovku", isOn: $openFullscreen)
            }
            Section {
                Toggle("Povolit ovládání z jiných zařízení", isOn: $remoteControl).onChange(of: remoteControl) { Task { await app.remote.announce() } }
                Note("Tenhle Mac se pak ukáže v ostatních aplikacích pro Jellyfin a půjde na něm odtamtud pouštět video a hudba.")
            }
            Section("Nejvyšší datový tok") {
                Picker("Na tomhle Macu", selection: $player.maxBitrate) { ForEach(SettingsView.qualities, id: \.1) { Text($0.0).tag($0.1) } }
                Picker("Přes AirPlay", selection: $airPlayBitrate) { ForEach(SettingsView.qualities, id: \.1) { Text($0.0).tag($0.1 ?? 0) } }
                Note("Omezení se hodí na pomalém připojení nebo slabé Wi-Fi. Server pak video převádí.")
            }
        }
    }
}

private struct SubtitleSettings: View {
    @Environment(Player.self) private var player
    @AppStorage("subScale") private var scale = 1.0
    @AppStorage("subColor") private var color = "#FFFFFF"
    @AppStorage("subBox") private var box = false
    @AppStorage("subPos") private var pos = 100.0
    static let colors: [(LocalizedStringKey, String, Color)] = [("Bílá", "#FFFFFF", .white), ("Žlutá", "#FFE14D", Color(red: 1, green: 0.88, blue: 0.3)), ("Světle šedá", "#C8C8C8", Color(white: 0.78))]
    var body: some View {
        Form {
            Section {
                ZStack(alignment: .bottom) {
                    LinearGradient(colors: [Color(red: 0.22, green: 0.33, blue: 0.42), Color(red: 0.55, green: 0.47, blue: 0.4)], startPoint: .top, endPoint: .bottom)
                    Text("Takhle budou vypadat titulky").font(.system(size: 17 * scale, weight: .medium)).lineLimit(1).minimumScaleFactor(0.4)
                        .foregroundStyle(Self.colors.first { $0.1 == color }?.2 ?? .white)
                        .shadow(color: .black, radius: box ? 0 : 1.5)
                        .padding(.horizontal, 8).padding(.vertical, 2).background(.black.opacity(box ? 0.69 : 0), in: .rect(cornerRadius: 2))
                        .padding(.bottom, 10 + (100 - pos) * 1.3)
                }.frame(height: 130).clipShape(.rect(cornerRadius: 8)).accessibilityHidden(true)
            }
            Section {
                LabeledContent("Velikost") { Slider(value: $scale, in: 0.5...2.5, step: 0.1); Text("\(Int((scale * 100).rounded())) %").monospacedDigit().frame(width: 50, alignment: .trailing) }
                Picker("Barva", selection: $color) { ForEach(Self.colors, id: \.1) { Text($0.0).tag($0.1) } }
                Toggle("Tmavé pozadí pod textem", isOn: $box)
                Picker("Umístění", selection: $pos) { Text("Dole").tag(100.0); Text("O něco výš").tag(92.0); Text("Výrazně výš").tag(82.0) }
                Note("U titulků s vlastním formátováním (ASS) se mění jen velikost. Obrázkové titulky a AirPlay mají vzhled daný.")
            }
        }
        .onChange(of: [String(scale), color, String(box), String(pos)]) { player.applyPrefs() }
    }
}

private struct LanguageSettings: View {
    @Environment(AppModel.self) private var app
    @LocalState private var languages: [(code: String, name: String)] = []
    static let common = ["cs", "sk", "en", "de", "pl", "fr", "es", "it", "pt", "nl", "hu", "uk", "ru", "sv", "no", "da", "fi", "ja", "ko", "zh"]
    var body: some View {
        Form {
            if let c = app.user?.configuration {
                Section {
                    picker("Zvuk", c.audioLanguagePreference, none: "Podle souboru", key: "AudioLanguagePreference")
                    picker("Titulky", c.subtitleLanguagePreference, none: "Libovolný", key: "SubtitleLanguagePreference")
                    Picker("Zapínat titulky", selection: Binding { c.subtitleMode ?? "Default" } set: { app.setServerPreference("SubtitleMode", $0) }) {
                        Text("Podle označení v souboru").tag("Default"); Text("Jen u cizojazyčného zvuku").tag("Smart"); Text("Vždy").tag("Always")
                        Text("Jen vynucené").tag("OnlyForced"); Text("Nikdy").tag("None")
                    }
                    Note("Ukládá se k účtu na serveru, takže to platí i v ostatních aplikacích pro Jellyfin. Projeví se u dalšího spuštěného videa.")
                }
            } else { Text("Nejdřív se přihlas k serveru.").foregroundStyle(.secondary) }
        }
        .task(id: app.user?.id) {
            guard let all = try? await app.client?.cultures() else { return }
            languages = Self.common.compactMap { two in
                all.first { $0.twoLetterISOLanguageName == two }.flatMap { c in
                    c.threeLetterISOLanguageName.map { ($0, Locale.current.localizedString(forLanguageCode: two) ?? c.name ?? two) }
                }
            }
        }
    }
    private func picker(_ t: LocalizedStringKey, _ now: String?, none: LocalizedStringKey, key: String) -> some View {
        let v = now ?? ""
        return Picker(t, selection: Binding { v } set: { app.setServerPreference(key, $0) }) {
            Text(none).tag("")
            ForEach(languages, id: \.code) { Text($0.name).tag($0.code) }
            if !v.isEmpty, !languages.contains(where: { $0.code == v }) { Text(Locale.current.localizedString(forLanguageCode: v) ?? v).tag(v) }
        }
    }
}

private struct AudioSettings: View {
    @Environment(Player.self) private var player
    @AppStorage("audioDevice") private var device = ""
    @AppStorage("passthrough") private var passthrough = false
    @AppStorage("dialogBoost") private var boost = "0"
    @LocalState private var devices: [AudioDevice] = []
    var body: some View {
        Form {
            Section {
                Picker("Výstup", selection: $device) {
                    Text("Podle systému").tag("")
                    ForEach(devices, id: \.uid) { Text($0.name).tag($0.uid) }
                    if !device.isEmpty, !devices.contains(where: { $0.uid == device }) { Text("Odpojené zařízení").tag(device) }
                }
                Note("Když vybrané zařízení odpojíš, další přehrávání půjde do výchozího výstupu.")
            }
            Section {
                Picker("Zesílit dialogy", selection: $boost) { Text("Vypnuto").tag("0"); Text("Mírně").tag("1"); Text("Výrazně").tag("2") }
                Note("Pomůže u filmů s 5.1 zvukem na stereo reproduktorech nebo sluchátkách. Projeví se u dalšího videa.")
            }
            Section {
                Toggle("Posílat Dolby Digital a DTS beze změny", isOn: $passthrough)
                Note("Jen pro receiver nebo soundbar připojený přes HDMI či optický kabel. Hlasitost pak ovládá on, na jiném zařízení může být ticho.")
            }
        }
        .onAppear { devices = AudioDevice.all() }
        .onChange(of: [device, String(passthrough), boost]) { player.applyPrefs() }
    }
}

private struct AccountSettings: View {
    @Environment(AppModel.self) private var app
    @LocalState private var cacheSize = 0
    var body: some View {
        Form {
            if let a = app.account {
                Section {
                    LabeledContent("Uživatel", value: a.userName)
                    LabeledContent("Server", value: a.serverName)
                    LabeledContent("Adresa", value: a.serverURL.absoluteString)
                    HStack { Spacer(); Button("Přepnout účet nebo server") { app.switchAccount() }; Button("Odhlásit") { app.signOut() } }
                }
            } else { Text("Nejsi přihlášený.").foregroundStyle(.secondary) }
            Section {
                LabeledContent("Uložené obrázky") {
                    Text(ByteCountFormatter.string(fromByteCount: Int64(cacheSize), countStyle: .file)).monospacedDigit()
                    Button("Vymazat") { ImageStore.shared.clear(); cacheSize = 0 }.disabled(cacheSize == 0)
                }
                Note("Plakáty a obálky se po vymazání stáhnou znovu.")
            }
        }.onAppear { cacheSize = ImageStore.shared.diskUsage }
    }
}
