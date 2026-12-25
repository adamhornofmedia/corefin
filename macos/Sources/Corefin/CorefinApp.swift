import AppKit
import JellyfinCore
import SwiftUI

@main
struct CorefinApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @LocalState private var app = AppModel()

    var body: some Scene {
        Window("Corefin", id: "main") {
            RootView().environment(app).environment(app.player)
                .frame(minWidth: 820, minHeight: 520)
                .onAppear { delegate.app = app }
        }
        .defaultSize(width: 1240, height: 800)
        .commands { PlaybackCommands(app: app, player: app.player) }

        Window("Přehrávač", id: "player") {
            PlayerView().environment(app).environment(app.player)
                .frame(minWidth: 480, minHeight: 270)
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1120, height: 630)
        .commandsRemoved()
        // Okno otevírá jen přehrávání, po startu by bylo prázdné.
        .defaultLaunchBehavior(.suppressed)
        .restorationBehavior(.disabled)

        Settings { SettingsView().environment(app).environment(app.player) }
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    var app: AppModel?
    func applicationShouldTerminate(_ s: NSApplication) -> NSApplication.TerminateReply {
        guard let app else { return .terminateNow }
        Task {
            // Server má dostat poslední pozici, ale nedostupný server nesmí ukončení zdržet.
            await withTaskGroup(of: Void.self) { g in
                g.addTask {
                    let busy = await app.downloads.suspend()
                    await app.player.shutdown()
                    // Chvilka na uložení místa, odkud se bude stahovat dál.
                    if busy { try? await Task.sleep(for: .milliseconds(300)) }
                }
                g.addTask { try? await Task.sleep(for: .seconds(3)) }
                await g.next()
                g.cancelAll()
            }
            s.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }
    func applicationShouldHandleReopen(_ s: NSApplication, hasVisibleWindows: Bool) -> Bool { true }
}

struct PlaybackCommands: Commands {
    let app: AppModel
    let player: Player

    var body: some Commands {
        CommandGroup(after: .toolbar) {
            Button("Obnovit") { Task { await app.reload() } }.keyboardShortcut("r").disabled(app.client == nil)
            Button("Hledat") { app.selection = .search }.keyboardShortcut("f").disabled(app.client == nil)
            Divider()
        }
        CommandMenu("Přehrávání") {
            Button(player.paused ? "Přehrát" : "Pozastavit") { player.togglePause() }.keyboardShortcut("p")
            Button("Další") { player.next() }.keyboardShortcut(.rightArrow)
            Button("Předchozí") { player.previous() }.keyboardShortcut(.leftArrow)
            Divider()
            Button("Hlasitěji") { player.volume = min(130, player.volume + 5) }.keyboardShortcut(.upArrow)
            Button("Tišeji") { player.volume = max(0, player.volume - 5) }.keyboardShortcut(.downArrow)
            Button(player.muted ? "Zapnout zvuk" : "Ztlumit") { player.muted.toggle() }.keyboardShortcut("m", modifiers: [.command, .shift])
            Divider()
            Button("Zastavit") { player.stop() }.keyboardShortcut(".")
        }
    }
}
