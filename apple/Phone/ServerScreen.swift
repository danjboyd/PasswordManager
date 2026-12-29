// The servers: one of them, and one more.
import SwiftUI

/// Where the settings can go. The words are also what the path holds.
enum Room {
    case server(String), add(name: String, address: String?), vaults, people(String), seen(String)

    var path: String {
        switch self {
        case .server(let k): "@server/\(k)"
        case .add(let n, let a): "@add/\(n)\n\(a ?? "")"
        case .vaults: "@vaults/"
        case .people(let k): "@people/\(k)"
        case .seen(let who): "@seen/\(who)"
        }
    }

    var title: String {
        switch self {
        case .server, .add: "Server"
        case .vaults: "Vaults"
        case .people: "People"
        case .seen: "Change these"
        }
    }

    init?(_ path: String) {
        guard path.first == "@", let cut = path.firstIndex(of: "/") else { return nil }
        let rest = String(path[path.index(after: cut)...])
        switch path[..<cut] {
        case "@server": self = .server(rest)
        case "@add":
            let two = rest.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
            self = .add(name: two[0], address: two.count > 1 && !two[1].isEmpty ? two[1] : nil)
        case "@vaults": self = .vaults
        case "@people": self = .people(rest)
        case "@seen": self = .seen(rest)
        default: return nil
        }
    }
}

struct RoomView: View {
    let room: Room, from: String
    let open: (String) -> Void, back: () -> Void, home: () -> Void

    var body: some View {
        switch room {
        case .server(let k): ServerScreen(key: k, from: from, open: open, back: back)
        case .add(let n, let a): AddServerScreen(name: n, address: a, from: from, open: open, back: back, home: home)
        case .vaults: VaultsScreen(from: from, open: open, back: back)
        case .people(let k): PeopleScreen(key: k, from: from, open: open, back: back)
        case .seen(let who): SeenScreen(who: who, from: from, open: open, back: back)
        }
    }
}

/// A page of rows under the usual header.
struct Page<Rows: View>: View {
    let from: String, back: () -> Void
    @ViewBuilder var rows: Rows

    var body: some View {
        List { rows }
            .listStyle(.plain).environment(\.defaultMinListRowHeight, 10)
            .scrollContentBackground(.hidden).background(Look.canvas)
            .safeAreaInset(edge: .top, spacing: 0) { Header(title: from, back: back) { EmptyView() } }
            .accessibilityAction(.escape, back)
    }
}

/// A row of such a page: words, and buttons under them if both don't fit.
struct FactRow<Buttons: View>: View {
    let title: String, under: String
    @ViewBuilder var buttons: Buttons

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) { words.frame(minWidth: 170); buttons }.padding(.trailing, 14)
            VStack(alignment: .leading, spacing: 0) {
                words
                HStack(spacing: 8) { buttons }.padding(.horizontal, 16).padding(.bottom, 10)
            }
        }
        .plainRow()
    }

    private var words: some View { RowView(title: title, under: under, lines: nil) }
}

struct Sentence: View {
    let words: String
    init(_ words: String) { self.words = words }

    var body: some View {
        Text(words).font(Look.text(16)).foregroundStyle(Look.ink)
            .padding(.horizontal, 16).padding(.vertical, 12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .plainRow(Look.canvas).listRowSeparator(.hidden)
    }
}

struct PageTitle: View {
    let words: String
    init(_ words: String) { self.words = words }

    var body: some View {
        Text(words).font(Look.text(24, .medium, .title2)).foregroundStyle(Look.ink)
            .accessibilityAddTraits(.isHeader).accessibilityIdentifier("page-title")
            .padding(.horizontal, 16).padding(.top, 16).padding(.bottom, 4)
            .frame(maxWidth: .infinity, alignment: .leading)
            .plainRow(Look.canvas).listRowSeparator(.hidden)
    }
}

/// The two ways to a new account on a server.
struct WaysIn: View {
    let invitation: () -> Void, work: () -> Void
    let busy: Bool

    var body: some View {
        FactRow(title: "I have an invitation", under: "A link from whoever runs the server") {
            Button("Use it…", action: invitation).buttonStyle(CroButton())
        }
        FactRow(title: "I have a work account", under: "Your company’s own sign-in") {
            Button("Sign in…", action: work).buttonStyle(CroButton()).disabled(busy)
        }
    }
}

struct ServerScreen: View {
    let key: String, from: String
    let open: (String) -> Void, back: () -> Void
    @EnvironmentObject private var model: Model
    @State private var form: Typing?
    @State private var sure: Sure?
    @State private var words = ""
    @State private var mine: String?
    @State private var code: String?

    private var vault: VKVault { model.vault }
    private var reach: Reach { Reach(vault: vault, sure: { sure = $0 }, say: { words = $0; model.look() }) }

    var body: some View {
        Page(from: from, back: back) {
            if let s = vault.servers.first(where: { $0.key == key }) { rows(s) }
        }
        .asks($form, $sure, $words)
        .showsCode($mine)
        .sheet(isPresented: Binding(get: { code != nil }, set: { if !$0 { code = nil } })) { CodeSheet(code: code ?? "") { code = nil } }
    }

    @ViewBuilder private func rows(_ s: VKServer) -> some View {
        let works = s.state == .done

        PageTitle(s.title)
        if !s.problem.isEmpty { Sentence(s.problem) }
        if s.isStrange {
            Sentence(s.strangeText)
            FactRow(title: "Certificate", under: "Not the one from before") {
                Button("Compare…") { compare(s) }.buttonStyle(CroButton())
            }
        }
        FactRow(title: s.stateText, under: s.address ?? "") {
            switch s.state {
            case .signIn: Button("Sign in…") { reach.signIn(s) }.buttonStyle(CroButton(family: .petrol)).disabled(vault.isSigningIn)
            case .restored: Button("Send them back…") { putBack(s) }.buttonStyle(CroButton(family: .petrol))
            default: Button("Sync now") { s.syncNow() }.buttonStyle(CroButton())
            }
        }
        FactRow(title: "Name", under: s.hasName ? s.title : "None yet") {
            Button("Rename…") {
                form = Typing(title: "Rename the server", text: "Only you see it, on all your devices.",
                            fields: [.init(label: "Name", text: s.hasName ? s.title : "", capitals: true)], go: "Rename") { t, _ in
                    _ = vault.call(server: s.key, name: t[0])
                    model.look()
                }
            }
            .buttonStyle(CroButton())
        }
        FactRow(title: "Your sharing code", under: s.personCode) {
            Button("Show…") { mine = s.personCode }.buttonStyle(CroButton())
            Button("Copy") { _ = vault.copy(text: s.personCode, name: "Your sharing code") }.buttonStyle(CroButton())
        }
        Sentence("Others on this server need it to let you into a vault. Read it to them yourself. It isn’t secret.")
        if vault.servers.count > 1 {
            FactRow(title: "Recovery code", under: s.hasRecoveryCode ? "You have one for this server" : "None yet for this server") {
                Button("New code…") { s.newCode { c, why in if let c { code = c } else { words = why } } }.buttonStyle(CroButton())
            }
        }
        SectionLabel(words: "Devices", count: s.devices.count).plainRow(Look.canvas).listRowSeparator(.hidden)
        ForEach(s.devices, id: \.key) { d in
            FactRow(title: d.name, under: d.isThis ? "This iPhone" : d.isRecoveryCode ? "On paper" : "") {
                if !d.isThis { Button("Remove…") { remove(d, s) }.buttonStyle(CroButton()).disabled(!works) }
            }
        }
        if s.state != .restored, s.state != .signIn {
            FactRow(title: "Another device of yours", under: "It shows a code that you type here") {
                Button("Let it in…") { letIn(s) }.buttonStyle(CroButton()).disabled(!works)
            }
        }
        if !s.isMain {
            FactRow(title: "Stop using it here", under: "Its passwords leave this iPhone") {
                Button("Remove…") { drop(s) }.buttonStyle(CroButton(family: .saffron))
            }
        }
    }

    private func compare(_ s: VKServer) {
        reach.meet(s.address ?? "", "A new invitation from whoever runs it ends with this") { p in
            let done: (String) -> Void = { words = $0.isEmpty ? "Your server is trusted again." : $0; model.look() }
            if !p.isEmpty { s.trust(p, done: done); return }
            sure = Sure(title: "Is this your server?", text: s.publicText, go: "They told me") { s.trustPublic(done: done) }
        }
    }

    private func putBack(_ s: VKServer) {
        sure = Sure(title: "Send your changes again?", text: "Do this only if whoever runs the server says that it was put back from a backup.",
                    go: "Send them again") { s.confirmRestored() }
    }

    private func letIn(_ s: VKServer) {
        form = Typing(title: "Let a device in", text: "Type the code that it shows.", fields: [.init(label: "Code")], go: "Go on") { t, _ in
            s.find(code: t[0]) { who, why in
                guard let who else { words = why; return }
                sure = Sure(title: "Let “\(who.name)” in?", text: "It will be able to read all your passwords.", go: "Let it in") {
                    s.letIn(who) { words = $0.isEmpty ? "It’s in." : $0; model.look() }
                }
            }
        }
    }

    private func remove(_ d: VKDevice, _ s: VKServer) {
        var text = d.isRecoveryCode ? "The code on paper stops working. Make a new one if you have no other."
            : "It gets nothing new from now on. It may still hold what it had, so if it’s lost, change the passwords that matter."
        if !d.letIn.isEmpty {
            text += " It let in “\(d.letIn.joined(separator: "” and “"))”. If you don’t know that one, remove it too."
        }
        sure = Sure(title: "Remove “\(d.name)”?", text: text, go: "Remove", destroys: true) {
            s.remove(device: d.key) { if !$0.isEmpty { words = $0 } else { vault.tell("Removed “\(d.name)”.") }; model.look() }
        }
    }

    private func drop(_ s: VKServer) {
        sure = Sure(title: "Remove “\(s.title)”?", text: s.whatGoes, go: "Remove", destroys: true) {
            if vault.drop(server: s.key) { model.look(); back() }
        }
    }
}

extension VKServer {
    /// What removing it from this iPhone would lose, in a sentence.
    var whatGoes: String {
        if isElsewhere { return "It goes off the list on all your devices. Those that use it go on doing so." }
        switch loss {
        case .unsent: return "Some changes haven’t been sent there yet. They would be lost."
        case .alone: return "No other device of yours uses it and there’s no recovery code for it. You could never open the passwords there again."
        case .closed: return "Its file on this iPhone doesn’t open, so nobody can tell whether something in it hasn’t been sent."
        default: return "Its passwords leave this iPhone. They stay on the server and on your other devices. To come back you need one of those, or its recovery code."
        }
    }
}

/// One more server. Nothing is left of it if it doesn't work out.
struct AddServerScreen: View {
    let name: String, address: String?, from: String
    let open: (String) -> Void, back: () -> Void, home: () -> Void
    @EnvironmentObject private var model: Model
    @State private var form: Typing?
    @State private var sure: Sure?
    @State private var words = ""
    @State private var showing: String?
    @State private var busy = false
    @State private var stopped = false

    private var vault: VKVault { model.vault }
    private var reach: Reach { Reach(vault: vault, sure: { sure = $0 }, say: { busy = false; words = $0 }) }

    var body: some View {
        Page(from: from, back: back) {
            PageTitle(name)
            if let showing {
                Sentence("Type this on your other device, under its server’s Let it in. It works once, for 10 minutes.")
                Text(showing).font(.system(.title3, design: .monospaced)).foregroundStyle(Look.ink)
                    .accessibilityIdentifier("pair-code").padding(16).plainRow()
                Button("Stop") { stopped = true; vault.stopPairing() }.buttonStyle(CroButton()).padding(16)
                    .plainRow(Look.canvas).listRowSeparator(.hidden)
            } else if busy {
                Sentence("Connecting…")
            } else {
                Sentence(address.map { "Your other devices use it, at \($0)." }
                    ?? "Your passwords stay where they are. You can move some to this server afterwards.")
                if address == nil { WaysIn(invitation: invite, work: work, busy: vault.isSigningIn) }
                FactRow(title: "Another device of mine uses it", under: "You type a code there") {
                    Button("Get a code…", action: pair).buttonStyle(CroButton())
                }
                FactRow(title: "I have its recovery code", under: "If you have no such device any more") {
                    Button("Use it…", action: recover).buttonStyle(CroButton())
                }
            }
        }
        .asks($form, $sure, $words)
    }

    private func done(_ why: String) {
        WorkPage.shared.close()
        busy = false
        showing = nil
        let gaveUp = stopped && !why.isEmpty   // it may have worked just before
        stopped = false
        if gaveUp { vault.tell("Nothing was changed."); return }
        guard why.isEmpty else { words = why; return }
        vault.tell("Connected to \(name).")
        model.look()
        home()
    }

    private func page(_ url: String) { WorkPage.shared.open(url, for: vault) }

    private func invite() {
        form = Typing(title: "Use an invitation", text: "Paste the invitation its administrator gave you.", fields: [.init(label: "Invitation")],
                    go: "Connect") { t, _ in
            busy = true
            vault.join(invitation: t[0], as: name, done: done)
        }
    }

    private func work() {
        form = Typing(title: "Sign in at work", text: "Your company’s own page opens. Ask your administrator for the server’s address.",
                    fields: [.init(label: "Server’s address")], go: "Go on") { t, _ in
            reach.meet(t[0], "Your administrator can read you this") { p in
                busy = true
                vault.signIn(address: t[0], print: p, as: name, page: page, done: done)
            }
        }
    }

    private func pair() {
        form = Typing(title: "Get a code", text: "The server’s address. It’s on your other device, in its settings.",
                    fields: [.init(label: "Server’s address", text: address ?? "")], go: "Show the code") { t, _ in
            busy = true
            vault.pair(address: t[0], as: name, show: { showing = $0 }, done: done)
        }
    }

    private func recover() {
        form = Typing(title: "Use its recovery code", text: "The one you made for this server, not another’s.",
                    fields: [.init(label: "Server’s address", text: address ?? ""), .init(label: "Recovery code")], go: "Go on") { t, _ in
            reach.meet(t[0], "An invitation from its administrator ends with this") { p in
                busy = true
                vault.recover(address: t[0], print: p, code: t[1], as: name, page: page, done: done)
            }
        }
    }
}
