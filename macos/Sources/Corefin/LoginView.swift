import JellyfinCore
import SwiftUI

struct LoginView: View {
    @Environment(AppModel.self) private var app
    @LocalState private var address = ""
    @LocalState private var user = ""
    @LocalState private var password = ""
    @LocalState private var server: (client: JellyfinClient, info: PublicInfo)?
    @LocalState private var found: [Discovery.Found] = []
    @LocalState private var code: String?
    @LocalState private var quickEnabled = false
    @LocalState private var busy = false
    @LocalState private var error: String?
    @LocalState private var quickTask: Task<Void, Never>?

    var body: some View {
        VStack(spacing: 20) {
            Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 96, height: 96)
            if let server { signIn(server.client, server.info) } else { pickServer }
            if let error { Text(error).foregroundStyle(.red).multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true) }
        }
        .frame(width: 360)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .disabled(busy)
        .overlay(alignment: .bottom) { if busy { ProgressView().padding(30) } }
        .task { found = await Discovery.search() }
        .task {
            // Přihlášení pro vývoj, nikam se neukládá.
            let e = ProcessInfo.processInfo.environment
            guard let s = e["COREFIN_SERVER"], let u = e["COREFIN_USER"] else { return }
            await connect(s)
            if let server { await login(server.client, server.info, u, e["COREFIN_PASSWORD"] ?? "", remember: false) }
        }
        .onDisappear { quickTask?.cancel() }
    }

    @ViewBuilder private var pickServer: some View {
        Text("Připojit k Jellyfinu").font(.title.bold())
        HStack {
            TextField("Adresa serveru, třeba 192.168.1.10", text: $address).textFieldStyle(.roundedBorder).onSubmit { go(address) }
            Button("Připojit") { go(address) }.keyboardShortcut(.defaultAction).disabled(address.isEmpty)
        }.controlSize(.large)
        if !app.accounts.isEmpty || !found.isEmpty {
            VStack(spacing: 6) {
                ForEach(app.accounts) { a in
                    row(String(localized: "\(a.userName) na \(a.serverName)"), a.serverURL.host ?? "", "person.crop.circle") { app.open(a) }
                        .contextMenu { Button("Zapomenout", role: .destructive) { app.forget(a) } }
                }
                ForEach(found, id: \.id) { f in row(f.name, String(localized: "v této síti"), "server.rack") { go(f.address) } }
            }
        }
        Button("Vyzkoušet na veřejném demu Jellyfinu") {
            work { await connect("https://demo.jellyfin.org/stable"); if let s = server { await login(s.client, s.info, "demo", "", remember: false) } }
        }.buttonStyle(.link)
    }

    @ViewBuilder private func signIn(_ c: JellyfinClient, _ info: PublicInfo) -> some View {
        Text(info.serverName ?? "Jellyfin").font(.title.bold())
        if let code {
            Text(code).font(.system(size: 44, weight: .semibold, design: .rounded)).monospacedDigit().textSelection(.enabled)
            Text("Zadej kód v jiném přihlášeném Jellyfinu: profil → Quick Connect.").foregroundStyle(.secondary).multilineTextAlignment(.center)
            Button("Zrušit") { quickTask?.cancel(); self.code = nil }
        } else {
            VStack(spacing: 10) {
                TextField("Uživatel", text: $user).textContentType(.username)
                SecureField("Heslo", text: $password).textContentType(.password).onSubmit { work { await login(c, info, user, password) } }
            }.textFieldStyle(.roundedBorder).controlSize(.large)
            HStack {
                Button("Jiný server") { server = nil; error = nil }
                Spacer()
                if quickEnabled { Button("Quick Connect") { quickConnect(c, info) } }
                Button("Přihlásit") { work { await login(c, info, user, password) } }.keyboardShortcut(.defaultAction).disabled(user.isEmpty)
            }.controlSize(.large)
        }
    }

    private func row(_ t: String, _ s: String, _ icon: String, _ f: @escaping () -> Void) -> some View {
        Button(action: f) {
            HStack { Image(systemName: icon); Text(t); Spacer(); Text(s).foregroundStyle(.secondary) }.padding(8).contentShape(.rect)
        }.buttonStyle(.plain).background(.quaternary.opacity(0.5), in: .rect(cornerRadius: 8))
    }

    private func work(_ f: @escaping () async -> Void) {
        error = nil; busy = true
        Task { await f(); busy = false }
    }
    private func go(_ a: String) { work { await connect(a) } }

    private func connect(_ a: String) async {
        do {
            let s = try await JellyfinClient.connect(a, identity: AppModel.identity)
            quickEnabled = await s.0.quickConnectEnabled()
            server = (s.0, s.1)
        } catch { self.error = error.localizedDescription }
    }
    private func login(_ c: JellyfinClient, _ info: PublicInfo, _ u: String, _ p: String, remember: Bool = true) async {
        do { app.signIn(c, info: info, result: try await c.login(user: u, password: p), remember: remember) }
        catch { self.error = error.localizedDescription }
    }
    private func quickConnect(_ c: JellyfinClient, _ info: PublicInfo) {
        error = nil
        quickTask = Task {
            do {
                let s = try await c.quickConnectStart()
                code = s.code
                while !Task.isCancelled {
                    try await Task.sleep(for: .seconds(2))
                    if try await c.quickConnectPoll(s.secret).authenticated {
                        app.signIn(c, info: info, result: try await c.quickConnectLogin(s.secret))
                        return
                    }
                }
            } catch { if !Task.isCancelled { self.error = String(localized: "Quick Connect se nepovedl: \(error.localizedDescription)") } }
            code = nil
        }
    }
}
