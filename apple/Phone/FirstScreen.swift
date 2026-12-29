// Unlocking, and the first time.
import SwiftUI
import UniformTypeIdentifiers

struct FirstScreen: View {
    enum Way { case welcome, start, join, copy, recover, forgot }

    @EnvironmentObject private var model: Model
    @State private var way = Way.welcome
    @State private var pass = ""
    @State private var again = ""
    /// They know that their passphrase is easy to guess.
    @State private var easy = false
    @State private var server = ""
    @State private var code = ""
    @State private var problem = ""
    @State private var busy = false
    /// The text field keeps what was typed, even once it's empty. So a refusal
    /// brings a new field.
    @State private var tries = 0
    @State private var pairing: String?
    @State private var picks = false
    @State private var copyPath = ""
    @State private var print: String?
    @FocusState private var focus: Int?

    private var vault: VKVault { model.vault }

    var body: some View {
        VStack(spacing: 0) {
            Header(title: "Vault") { EmptyView() }
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if let pairing { waiting(pairing) } else if vault.exists && way != .forgot { unlock } else if way == .welcome { welcome } else { choose }
                    if !problem.isEmpty {
                        Text(problem).font(Look.text(16)).foregroundStyle(Look.ink).accessibilityIdentifier("problem")
                    }
                }
                .frame(maxWidth: 480, alignment: .leading)
                .padding(20)
            }
            .scrollDismissesKeyboard(.interactively)
        }
        .background(Look.canvas)
        .disabled(busy && pairing == nil)
        .fileImporter(isPresented: $picks, allowedContentTypes: [.data]) { r in
            guard case .success(let url) = r, let path = borrowed(url) else { return }
            copyPath = path
            way = .copy
        }
        .alert("Is this your server?", isPresented: Binding(get: { print != nil }, set: { if !$0 { print = nil } }), presenting: print) { p in
            Button("They match") { recover(p) }
            Button("Cancel", role: .cancel) {}
        } message: { p in
            Text("Its certificate is its own, so compare it. An invitation from its administrator ends with this:\n\n\(p)")
        }
        .onDisappear { pass = ""; again = ""; code = "" }
    }

    private func heading(_ title: String, _ words: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(Look.text(24, .medium, .title2)).foregroundStyle(Look.ink).accessibilityAddTraits(.isHeader)
            if !words.isEmpty { Text(words).font(Look.text(16)).foregroundStyle(Look.quiet) }
        }
    }

    private func secret(_ label: String, _ text: Binding<String>, _ id: Int) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(label).font(Look.text(15, .regular, .subheadline)).foregroundStyle(Look.quiet)
            // A plain content type, or the system offers to keep it for us.
            SecureField(label, text: text, prompt: Text("")).accessibilityLabel(label).textContentType(.init(rawValue: ""))
                .focused($focus, equals: id).submitLabel(id == 0 ? .go : .next)
                .croField(focused: focus == id).accessibilityIdentifier("secret-\(id)").id("\(id) \(tries)")
        }
    }

    private func plain(_ label: String, _ text: Binding<String>, _ id: Int) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(label).font(Look.text(15, .regular, .subheadline)).foregroundStyle(Look.quiet)
            TextField(label, text: text, prompt: Text("")).accessibilityLabel(label).secretTyping()
                .focused($focus, equals: id).croField(focused: focus == id)
        }
    }

    private var unlock: some View {
        VStack(alignment: .leading, spacing: 14) {
            heading("Vault is locked", "")
            secret("Passphrase", $pass, 0).onSubmit(open)
            HStack {
                Button(busy ? "Unlocking…" : "Unlock", action: open).buttonStyle(CroButton(family: .petrol))
                if let face {
                    Spacer()
                    Button("Use \(face)") { Task { await openByFace() } }.buttonStyle(CroButton())
                }
            }
            Button("Forgot your passphrase?") { go(.forgot) }.buttonStyle(CroButton())
        }
        .task { if face != nil, !model.lockedByHand { await openByFace() } else { focus = 0 } }
    }

    private var face: String? { vault.takesHeldKey && Keeper.has ? Keeper.name : nil }

    private func openByFace() async {
        guard !busy else { return }
        busy = true
        guard let key = await Keeper.take("Unlock your passwords") else { busy = false; focus = 0; return }
        vault.open(key: key, done: finish)
    }

    private var welcome: some View {
        VStack(alignment: .leading, spacing: 14) {
            heading("Welcome to Vault", "Your passwords stay on this iPhone, encrypted. No account and no server are needed.")
            Button("Start") { go(.start) }.buttonStyle(CroButton(family: .cinnabar))
            Button("Join another device of yours") { go(.join) }.buttonStyle(CroButton())
            Button("Restore a saved copy") { picks = true }.buttonStyle(CroButton())
            Button("I lost my other devices") { go(.recover) }.buttonStyle(CroButton())
        }
    }

    @ViewBuilder private var choose: some View {
        switch way {
        case .join: heading("Join your other device", "It shows the server’s address in its settings. The passphrase is for this iPhone only.")
        case .copy: heading("Restore a saved copy", "Type the recovery code you wrote down, then choose a passphrase for this iPhone.")
        case .recover: heading("Get everything back", "Type your server’s address and the recovery code you wrote down. Then choose a passphrase for this iPhone.")
        case .forgot: heading("Use your recovery code", "It’s the long code you were shown once, to write on paper. With it you can choose a new passphrase, and everything is still there. Without either, nobody can open this vault.")
        default: heading("Choose a passphrase", "It opens the vault on this iPhone. Four or more unrelated words are easy to remember and hard to guess.")
        }
        if way == .copy || way == .recover || way == .forgot { plain("Recovery code", $code, 3) }
        if way == .join || way == .recover { plain("Server’s address", $server, 4) }
        secret("Passphrase", $pass, 1)
        if !pass.isEmpty {
            Strength(password: pass)
            Text(VKVault.strengthText(pass)).font(Look.text(14, .regular, .footnote)).foregroundStyle(Look.quiet)
        }
        secret("The same again", $again, 2)
        HStack {
            Button("Back") { go(.welcome) }.buttonStyle(CroButton())
            Spacer()
            Button(way == .start ? "Make the vault" : way == .join ? "Show the code" : way == .forgot ? "Open" : "Restore", action: make)
                .buttonStyle(CroButton(family: .cinnabar))
        }
    }

    private func waiting(_ code: String) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            heading("Type this on your other device", "In its settings, choose Let a computer in. The code works once, for 10 minutes.")
            Text(code).font(.system(.title3, design: .monospaced)).foregroundStyle(Look.ink).textSelection(.disabled)
            Button("Stop") { vault.stopPairing() }.buttonStyle(CroButton())
        }
    }

    private func go(_ w: Way) { way = w; pass = ""; again = ""; code = ""; problem = ""; easy = false }

    private func finish(_ p: String) {
        busy = false
        pairing = nil
        problem = p
        if p.isEmpty { pass = ""; again = ""; code = ""; model.opened() }
    }

    private func open() {
        guard !pass.isEmpty, !busy else { return }
        busy = true
        let typed = pass
        vault.open(passphrase: typed) { p in
            pass = ""
            if !p.isEmpty { tries += 1 }
            finish(p)
            // A new face or finger made the system drop the key. With the
            // passphrase typed, it may have another.
            if p.isEmpty, vault.isHeld, Keeper.name != nil, !Keeper.has {
                vault.hold(passphrase: typed) { key, _ in if let key { _ = Keeper.keep(key) } }
            }
        }
    }

    private func make() {
        guard !busy else { return }
        guard !pass.isEmpty else { problem = "Type a passphrase first."; return }
        guard pass == again else { again = ""; problem = "The two don’t match. Type it again."; return }
        guard easy || PHStrength(pass) > 1 else {
            easy = true
            problem = "That’s easy to guess, and whoever guesses it has everything. Choose a longer one, or go on with this."
            return
        }
        focus = nil
        problem = ""
        switch way {
        case .join:
            busy = true
            vault.pair(address: server, passphrase: pass, show: { pairing = $0 }, done: finish)
        case .copy:
            busy = true
            vault.restore(copy: copyPath, code: code, passphrase: pass, done: finish)
        case .forgot:
            busy = true
            vault.recoverHere(code: code, passphrase: pass) { p in
                finish(p)
                if p.isEmpty { way = .welcome }
            }
        case .recover:
            busy = true
            vault.meet(address: server) { p, why in
                busy = false
                if let p { if p.isEmpty { recover(p) } else { print = p } } else { problem = why }
            }
        default:
            busy = true
            vault.make(passphrase: pass, done: finish)
        }
    }

    private func recover(_ p: String) {
        busy = true
        vault.recover(address: server, print: p, code: code, passphrase: pass, page: { page in
            WorkPage.shared.open(page, for: vault)
        }, done: { WorkPage.shared.close(); finish($0) })
    }
}

/// The core reads files by path, so a chosen one is copied into our own folder.
@MainActor func borrowed(_ url: URL) -> String? {
    let has = url.startAccessingSecurityScopedResource()
    defer { if has { url.stopAccessingSecurityScopedResource() } }
    let to = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + "-" + url.lastPathComponent)
    do { try FileManager.default.copyItem(at: url, to: to); return to.path } catch { return nil }
}
