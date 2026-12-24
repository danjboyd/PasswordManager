import SwiftUI
import UniformTypeIdentifiers

struct SettingsScreen: View {
    let top: Int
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
    @State private var guest: (VKServer, VKAsking)?
    @State private var leaving: (VKServer, VKDevice)?

    enum Asking: Identifiable {
        case invitation(VKServer), pairing(VKServer), passphrase, file, face
        var id: Int { switch self { case .invitation: 0; case .pairing: 1; case .passphrase: 2; case .file: 3; case .face: 4 } }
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
                tap("New recovery code", vault.hasRecoveryCode ? "You have one" : "Nobody can help without one if you forget the passphrase") {
                    vault.mainServer.newCode { c, why in if let c { code = c } else { words = why } }
                }
                tap("Save an encrypted copy", vault.hasSavedCopy ? "You saved one" : "Your recovery code opens it, without any server", save)
                section("Passwords")
                tap("Bring in a file", "KeePass, or CSV from another password manager") { picks = true }
                tap("Recently deleted", "Kept for a while, then gone") { vault.showsDeleted = true; words = "They’re in the Vault tab now."; model.look() }
                section("About")
                RowView(title: "Vault", under: "Version \(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "")").plainRow()
            }
            .listStyle(.plain).environment(\.defaultMinListRowHeight, 10)
            .scrollContentBackground(.hidden).background(Look.canvas)
            .onChange(of: top) { withAnimation { reader.scrollTo("Servers", anchor: .top) } }
            .safeAreaInset(edge: .top, spacing: 0) { Header(title: "Settings") { EmptyView() } }
        }
        .alert(words, isPresented: Binding(get: { !words.isEmpty }, set: { if !$0 { words = "" } })) {}
        .sheet(isPresented: Binding(get: { code != nil }, set: { if !$0 { code = nil } })) { CodeSheet(code: code ?? "") { code = nil } }
        .sheet(item: $asks, onDismiss: { typed = ""; second = ""; third = "" }) { sheet($0) }
        .fileImporter(isPresented: $picks, allowedContentTypes: [.data, .commaSeparatedText]) { r in
            guard case .success(let url) = r, let path = borrowed(url) else { return }
            file = path
            if VKVault.needsPassword(path) { asks = .file } else { bringIn("") }
        }
        .fileMover(isPresented: Binding(get: { copy != nil }, set: { if !$0 { copy = nil } }), file: copy) { _ in copy = nil }
        .confirmationDialog(guest.map { "Let “\($0.1.name)” in?" } ?? "", isPresented: Binding(get: { guest != nil }, set: { if !$0 { guest = nil } }),
                            titleVisibility: .visible) {
            Button("Let it in") { if let (s, who) = guest { s.letIn(who) { words = $0.isEmpty ? "It’s in." : $0 } } }
        } message: { Text("It will be able to read all your passwords.") }
        .confirmationDialog(leaving.map { "Remove “\($0.1.name)”?" } ?? "", isPresented: Binding(get: { leaving != nil }, set: { if !$0 { leaving = nil } }),
                            titleVisibility: .visible) {
            Button("Remove", role: .destructive) {
                if let (s, d) = leaving { s.remove(device: d.key) { words = $0.isEmpty ? "Removed." : $0 } }
            }
        } message: {
            Text((leaving?.1.letIn.isEmpty ?? true)
                ? "It gets nothing new from now on. What it already has stays on it, so change important passwords."
                : "It gets nothing new from now on, and neither do those it let in: \(leaving?.1.letIn.joined(separator: ", ") ?? ""). What they already have stays on them.")
        }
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
            if vault.isHeld {
                tap("Suggestions above the keyboard",
                    Suggestions.isOn ? "On. Sites and sign-in names, never passwords, are in Apple’s list on this iPhone" : "Off") {
                    Suggestions.isOn.toggle()
                    model.look()
                }
            }
        }
    }

    @ViewBuilder private var servers: some View {
        section("Servers")
        ForEach(vault.servers, id: \.key) { s in
            if s.address == nil {
                RowView(title: "Not connected", under: "Your passwords are on this iPhone only. A server brings them to your other devices, and never sees what’s in them.", lines: nil).plainRow()
                tap("Connect with an invitation", "") { asks = .invitation(s) }
            } else {
                Button { s.syncNow() } label: { RowView(title: s.title, under: s.problem.isEmpty ? s.stateText : s.problem, lines: nil) }
                    .buttonStyle(RowPress()).plainRow().accessibilityHint("Syncs now")
                ForEach(s.devices, id: \.key) { d in
                    HStack {
                        RowView(title: d.name, under: d.isThis ? "This iPhone" : "", lines: nil)
                        if !d.isThis { Button("Remove") { leaving = (s, d) }.buttonStyle(CroButton()).padding(.trailing, 14) }
                    }
                    .plainRow()
                }
                if !s.isElsewhere { tap("Let a computer in", "Type the code that it shows") { asks = .pairing(s) } }
            }
        }
    }

    @ViewBuilder private func sheet(_ a: Asking) -> some View {
        switch a {
        case .invitation(let s):
            AskSheet(title: "Connect a server", text: "Paste the invitation its administrator gave you.", fields: [("Invitation", $typed, false)], go: "Connect") {
                let i = typed
                asks = nil
                s.join(invitation: i) { words = $0.isEmpty ? "Connected." : $0 }
            }
        case .pairing(let s):
            AskSheet(title: "Let a computer in", text: "Type the code that it shows.", fields: [("Code", $typed, false)], go: "Go on") {
                let c = typed
                asks = nil
                s.find(code: c) { who, why in if let who { guest = (s, who) } else { words = why } }
            }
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
                    }
                    model.look()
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
                            SecureField(f.0, text: f.1, prompt: Text("")).accessibilityIdentifier("ask-\(i)").focused($focus, equals: i).croField(focused: focus == i)
                        } else {
                            TextField(f.0, text: f.1, prompt: Text(""), axis: .vertical).secretTyping()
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
