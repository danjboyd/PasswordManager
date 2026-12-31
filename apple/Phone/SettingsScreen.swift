import SwiftUI
import UniformTypeIdentifiers

struct SettingsScreen: View {
    let top: Int
    let open: (String) -> Void
    @EnvironmentObject private var model: Model
    @State private var code: String?
    @State private var asks: Asking?
    @State private var typed = ""
    @State private var second = ""
    @State private var third = ""
    @State private var words = ""
    @State private var picks = false
    @State private var file = ""
    @State private var copy: URL?
    @State private var form: Typing?
    @State private var sure: Sure?
    @State private var busy = false
    @State private var licences = false
    /// Whether the iPhone lets Vault fill in. Nil until it has said so.
    @State private var fills: Bool?
    @Environment(\.scenePhase) private var phase

    enum Asking: Identifiable {
        case passphrase, file, face
        var id: Self { self }
    }

    private var vault: VKVault { model.vault }

    var body: some View {
        ScrollViewReader { reader in
            List {
                servers
                section("Unlocking")
                Menu {
                    ForEach([60.0, 300, 900, 3600], id: \.self) { s in
                        Button(name(s)) { vault.setLock(after: s); model.look() }
                    }
                } label: { RowView(title: "Lock when unused for", under: name(vault.lockAfter)) }.plainRow()
                tap("Change the passphrase", "For this iPhone only") { asks = .passphrase }
                tap("Lock now", "") { model.lockNow() }
                faces
                section("Recovery")
                tap("New recovery code", vault.hasRecoveryCode ? "You have one" : "If you forget the passphrase, nobody can help without one") {
                    sure = Sure(title: "Make a recovery code?", text: vault.hasRecoveryCode
                        ? "You’ll see it once, so have pen and paper ready. The code you have goes on working, until you remove it."
                        : "It opens your vault if you forget the passphrase. You’ll see it once, so have pen and paper ready.", go: "Make a code") {
                        vault.mainServer.newCode { c, why in if let c { code = c } else { words = why } }
                    }
                }
                tap("Save an encrypted copy", vault.hasSavedCopy ? "You saved one" : "Without a server, you need this and the code if this iPhone is lost", save)
                section("Passwords")
                tap("Bring in a file", "KeePass, CSV, or GNOME Authenticator’s backup") { picks = true }
                tap("Recently deleted", "Kept for a while, then gone") { vault.showsDeleted = true; words = "They’re in the Vault tab now."; model.look() }
                section("About")
                RowView(title: "Vault", under: "Version \(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "")").plainRow()
                tap("Licences", "Of Vault and what it’s made with") { licences = true }
            }
            .listStyle(.plain).environment(\.defaultMinListRowHeight, 10)
            .scrollContentBackground(.hidden).background(Look.canvas)
            .onChange(of: top) { Look.moving { reader.scrollTo("Servers", anchor: .top) } }
            .safeAreaInset(edge: .top, spacing: 0) { Header(title: "Settings") { EmptyView() } }
        }
        .asks($form, $sure, $words)
        // Again when they come back, perhaps from the iPhone's settings.
        .task(id: phase) {
            guard phase == .active else { return }
            // iOS says it a moment after someone turned it on.
            for _ in 0..<5 {
                let yes = await Suggestions.areAllowed()
                if Task.isCancelled { return }
                if yes || fills != true { fills = yes }
                if yes { model.look(); return }
                try? await Task.sleep(for: .seconds(1))
            }
            if !Task.isCancelled { fills = false }
        }
        .sheet(isPresented: Binding(get: { code != nil }, set: { if !$0 { code = nil } })) { CodeSheet(code: code ?? "") { code = nil } }
        .sheet(isPresented: $licences) { LicencesSheet() }
        .sheet(item: $asks, onDismiss: { typed = ""; second = ""; third = "" }) { sheet($0) }
        .fileImporter(isPresented: $picks, allowedContentTypes: [.data, .commaSeparatedText]) { r in
            guard case .success(let url) = r, let path = borrowed(url) else { return }
            file = path
            if VKVault.needsPassword(path) { asks = .file } else { bringIn("") }
        }
        .fileMover(isPresented: Binding(get: { copy != nil }, set: { if !$0 { copy = nil } }), file: copy) { _ in copy = nil }
    }

    private func name(_ s: TimeInterval) -> String {
        s < 3600 ? "\(Int(s / 60)) minute\(s < 120 ? "" : "s")" : "1 hour"
    }

    private func section(_ words: String) -> some View {
        SectionLabel(words: words).plainRow(Look.canvas).listRowSeparator(.hidden).id(words)
    }

    private func tap(_ title: String, _ under: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) { RowView(title: title, under: under, lines: nil) }.buttonStyle(RowPress()).plainRow()
    }

    @ViewBuilder private var faces: some View {
        if let face = Keeper.name {
            tap(face, vault.isHeld ? "On, also for filling passwords in" : "Off") {
                if vault.isHeld {
                    do { try vault.letGoOfKey(); Keeper.drop() } catch { words = error.localizedDescription }
                    model.look()
                } else { asks = .face }
            }
            if vault.isHeld, fills == false {
                FactRow(title: "Fill in passwords in apps and on websites", under: "This iPhone has to allow it once") {
                    Button("Allow…") {
                        Task {
                            fills = await Suggestions.allow()
                            if fills == false { words = "You can also turn it on in the iPhone’s Settings, under General, then AutoFill & Passwords." }
                            model.look()
                        }
                    }
                    .buttonStyle(CroButton(family: .petrol))
                }
            }
            if vault.isHeld {
                tap("Suggestions above the keyboard",
                    Suggestions.isOn ? "On. Sites and sign-in names, never passwords, are in Apple’s list on this iPhone" : "Off") {
                    Suggestions.isOn.toggle()
                    model.look()
                }
            }
        }
    }

    private var reach: Reach { Reach(vault: vault, sure: { sure = $0 }, say: { busy = false; words = $0; model.look() }) }

    @ViewBuilder private var servers: some View {
        let all = vault.servers

        section("Servers")
        if all.count == 1, all[0].address == nil {
            RowView(title: busy ? "Connecting…" : "Not connected", under: "Your passwords are on this iPhone only. A server brings them to your other devices, and lets you share some. It can’t read any.", lines: nil).plainRow()
            if !busy {
                WaysIn(invitation: { invite(all[0]) }, work: { work(all[0]) }, busy: vault.isSigningIn)
                FactRow(title: "I had this vault on a server before", under: "With your recovery code") {
                    Button("Connect again…") { again(all[0]) }.buttonStyle(CroButton())
                }
            }
        } else {
            ForEach(all, id: \.key) { s in
                if s.isElsewhere {
                    FactRow(title: s.title, under: "Only on your other devices") {
                        Button("Connect…") { open(Room.add(name: s.title, address: s.address).path) }.buttonStyle(CroButton())
                        Button("Remove…") {
                            sure = Sure(title: "Remove “\(s.title)”?", text: s.whatGoes, go: "Remove", destroys: true) { _ = vault.drop(server: s.key); model.look() }
                        }
                        .buttonStyle(CroButton())
                    }
                } else {
                    tap(s.title, s.problem.isEmpty ? s.stateText : s.problem) { open(Room.server(s.key).path) }
                }
            }
            FactRow(title: "Another server", under: "Such as one at work beside one at home") {
                Button("Add…", action: more).buttonStyle(CroButton())
            }
            if all.count > 1 {
                tap("Bring my servers with me", vault.bringsServers ? "On. Your other devices know this list" : "Off. Only this iPhone knows this list") {
                    _ = vault.bring(servers: !vault.bringsServers)
                    model.look()
                }
            }
        }
        tap("Vaults and people", vault.vaults.count < 2 ? "Share some passwords with others" : "\(vault.vaults.count) vaults") { open(Room.vaults.path) }
    }

    private func connected(_ why: String) {
        WorkPage.shared.close()
        busy = false
        if why.isEmpty { vault.tell("Connected. Your passwords are being sent, encrypted.") } else { words = why }
        model.look()
    }

    private func invite(_ s: VKServer) {
        form = Typing(title: "Connect a server", text: "Paste the invitation its administrator gave you.", fields: [.init(label: "Invitation")], go: "Connect") { t, _ in
            busy = true
            s.join(invitation: t[0], done: connected)
        }
    }

    private func work(_ s: VKServer) {
        form = Typing(title: "Sign in at work", text: "Your company’s own page opens. Ask your administrator for the server’s address.",
                    fields: [.init(label: "Server’s address")], go: "Go on") { t, _ in
            reach.meet(t[0], "Your administrator can read you this") { p in
                busy = true
                s.signIn(address: t[0], print: p, page: { WorkPage.shared.open($0, for: vault) }, done: connected)
            }
        }
    }

    private func again(_ s: VKServer) {
        form = Typing(title: "Connect again", text: "For passwords you brought back with a recovery code. The server knows them by that code.",
                    fields: [.init(label: "Server’s address"), .init(label: "Recovery code")], go: "Connect") { t, _ in
            reach.meet(t[0], "An invitation from its administrator ends with this") { p in
                busy = true
                s.reconnect(address: t[0], print: p, code: t[1], done: connected)
            }
        }
    }

    private func more() {
        form = Typing(title: "Add another server", text: "What do you call it? The name is shown under the passwords that are there.",
                    fields: [.init(label: "Name", capitals: true)], go: "Go on") { t, _ in
            if vault.servers.contains(where: { $0.title.caseInsensitiveCompare(t[0]) == .orderedSame }) {
                words = "You call another server that. Give it a different name."
            } else if t[0].count > 80 {
                words = "Give it a name of up to 80 letters, such as Work."
            } else {
                open(Room.add(name: t[0], address: nil).path)
            }
        }
    }

    @ViewBuilder private func sheet(_ a: Asking) -> some View {
        switch a {
        case .passphrase:
            AskSheet(title: "Change the passphrase", text: "It opens the vault on this iPhone.",
                     fields: [("Now", $typed, true), ("New", $second, true), ("The same again", $third, true)], go: "Change") {
                let (old, new, same) = (typed, second, third)
                asks = nil
                guard !new.isEmpty, new == same else { words = "The two new ones don’t match. Nothing was changed."; return }
                vault.changePassphrase(from: old, to: new) { words = $0.isEmpty ? "The passphrase was changed." : $0 }
            }
        case .face:
            AskSheet(title: "Use \(Keeper.name ?? "Face ID")", text: "Type your passphrase once more. You’ll still need it after adding a face or a fingerprint.",
                     fields: [("Passphrase", $typed, true)], go: "Turn on") {
                let p = typed
                asks = nil
                vault.hold(passphrase: p) { key, why in
                    guard let key else { words = why; return }
                    if !Keeper.keep(key) {
                        try? vault.letGoOfKey()
                        words = "This iPhone didn’t keep the key. Does it have a passcode?"
                        model.look()
                        return
                    }
                    Task { await tryFace() }
                }
            }
        case .file:
            AskSheet(title: "This file’s password", text: "", fields: [("Password", $typed, true)], go: "Bring in") {
                let p = typed
                asks = nil
                bringIn(p)
            }
        }
    }

    /// Once right away: iOS asks here whether Vault may use a face. In the
    /// filling extension, over another app, that question can't come up.
    private func tryFace() async {
        let name = Keeper.name ?? "Face ID"
        if let key = await Keeper.take("Try \(name) once") {
            key.resetBytes(in: NSRange(location: 0, length: key.length))
        } else {
            try? vault.letGoOfKey()
            Keeper.drop()
            words = "\(name) didn’t work, so it’s off. If the iPhone doesn’t let Vault use it, you can change that in the iPhone’s settings, under Vault."
        }
        model.look()
    }

    private func bringIn(_ password: String) {
        vault.bringIn(path: file, password: password) { report in
            words = report
            try? FileManager.default.removeItem(atPath: file)
        }
    }

    private func save() {
        let to = FileManager.default.temporaryDirectory.appendingPathComponent("Passwords.vaultcopy")
        try? FileManager.default.removeItem(at: to)
        if vault.saveCopy(to: to.path) { copy = to }
    }
}

struct AskSheet: View {
    let title: String, text: String
    let fields: [(String, Binding<String>, Bool)]
    let go: String, action: () -> Void
    @Environment(\.dismiss) private var dismiss
    @FocusState private var focus: Int?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Text(title).font(Look.text(22, .medium, .title3)).accessibilityAddTraits(.isHeader)
                if !text.isEmpty { Text(text).font(Look.text(16)).foregroundStyle(Look.quiet) }
                ForEach(Array(fields.enumerated()), id: \.offset) { i, f in
                    VStack(alignment: .leading, spacing: 5) {
                        Text(f.0).font(Look.text(15, .regular, .subheadline)).foregroundStyle(Look.quiet)
                        if f.2 {
                            SecureField(f.0, text: f.1, prompt: Text("")).accessibilityLabel(f.0).accessibilityIdentifier("ask-\(i)").focused($focus, equals: i).croField(focused: focus == i)
                        } else {
                            TextField(f.0, text: f.1, prompt: Text(""), axis: .vertical).accessibilityLabel(f.0).secretTyping()
                                .focused($focus, equals: i).croField(focused: focus == i)
                        }
                    }
                }
                HStack {
                    Button("Cancel") { dismiss() }.buttonStyle(CroButton())
                    Spacer()
                    Button(go, action: action).buttonStyle(CroButton(family: .petrol))
                }
            }
            .foregroundStyle(Look.ink).padding(20)
        }
        .background(Look.canvas)
        .presentationDetents([.medium, .large])
        .onAppear { focus = 0 }
    }
}

struct CodeSheet: View {
    let code: String, done: () -> Void

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Text("Your recovery code").font(Look.text(22, .medium, .title3)).accessibilityAddTraits(.isHeader)
                Text("Write it down, and keep it away from this iPhone. Whoever has it and your server or a saved copy can read everything. It isn’t shown again.")
                    .font(Look.text(16)).foregroundStyle(Look.quiet)
                Text(code).font(.system(.title3, design: .monospaced)).accessibilityIdentifier("recovery-code")
                Button("I wrote it down", action: done).buttonStyle(CroButton(family: .petrol))
            }
            .foregroundStyle(Look.ink).padding(20)
        }
        .background(Look.canvas)
        .interactiveDismissDisabled()
    }
}

/// The texts that come with what Vault is made with. One paragraph at a time:
/// as a single text they were too long for what reads the screen.
private struct LicencesSheet: View {
    @Environment(\.dismiss) private var dismiss
    @State private var parts: [String] = []

    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 10) {
                    ForEach(parts.indices, id: \.self) { Text(parts[$0]).font(.footnote).foregroundStyle(Look.ink) }
                }
                .padding(16)
            }
            .background(Look.canvas)
            .accessibilityIdentifier("licences")
            .navigationTitle("Licences").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
        .onAppear {
            let file = Bundle.main.url(forResource: "Licences", withExtension: "txt")
            let text = file.flatMap { try? String(contentsOf: $0, encoding: .utf8) } ?? "They’re missing from this copy of Vault."
            parts = text.components(separatedBy: "\n\n").map { $0.trimmingCharacters(in: .newlines) }.filter { !$0.isEmpty }
        }
    }
}
