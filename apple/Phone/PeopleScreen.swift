// The vaults, who's in one, and what to change after someone left it.
import SwiftUI

private func counted(_ n: Int, _ one: String, _ many: String) -> String { "\(n) \(n == 1 ? one : many)" }
func passwords(_ n: Int) -> String { counted(n, "password", "passwords") }

extension VKVaultInfo {
    var crowd: String { counted(people.count, "person", "people") }
    /// What's under its name.
    var about: String {
        isPrivate ? "\(passwords(count)). Only you, always"
            : hasLeft ? "\(passwords(count)). You were removed from it"
            : "\(passwords(count)), \(crowd)\(isOwner ? ". You’re an owner" : "")"
    }
}

extension VKVault {
    var openVaults: [VKVaultInfo] { vaults.filter { !$0.hasLeft } }
    var connected: [VKServer] { servers.filter { !$0.isElsewhere && $0.address != nil } }
}

struct VaultsScreen: View {
    let from: String
    let open: (String) -> Void, back: () -> Void
    @EnvironmentObject private var model: Model
    @State private var form: Typing?
    @State private var sure: Sure?
    @State private var words = ""
    @State private var mine: String?

    private var vault: VKVault { model.vault }

    var body: some View {
        let on = vault.connected

        Page(from: from, back: back) {
            PageTitle("Vaults")
            ForEach(vault.vaults, id: \.key) { v in
                FactRow(title: v.name, under: v.about) {
                    if !v.isPrivate { Button("People") { open(Room.people(v.key).path) }.buttonStyle(CroButton()) }
                }
            }
            if on.isEmpty {
                Sentence("To share some passwords with others, connect to a server first.")
            } else {
                FactRow(title: "A new shared vault", under: "For some passwords, with people you choose") {
                    Button("New vault…") { make(on) }.buttonStyle(CroButton())
                }
                ForEach(on, id: \.key) { s in
                    FactRow(title: on.count > 1 ? "Your sharing code on \(s.title)" : "Your sharing code", under: s.personCode) {
                        Button("Show…") { mine = s.personCode }.buttonStyle(CroButton())
                        Button("Copy") { _ = vault.copy(text: s.personCode, name: "Your sharing code") }.buttonStyle(CroButton())
                    }
                }
                Sentence("Someone who wants to let you into a vault asks you for it. Show it or read it to them yourself. It isn’t secret.")
            }
        }
        .asks($form, $sure, $words)
        .showsCode($mine)
    }

    private func make(_ on: [VKServer]) {
        // At most three fit side by side; with more, the rest are reached from the computer.
        let some = Array(on.prefix(3))
        form = Typing(title: "New shared vault", text: some.count > 1 ? "Everyone in it sees its name. Which server should it be on?" : "Everyone in it sees its name.",
                    fields: [.init(label: "Name", capitals: true)], either: some.count > 1 ? some.map(\.title) : [], go: "Make it") { t, i in
            if let key = vault.newVault(named: t[0], on: some[i]) { model.look(); open(Room.people(key).path) }
        }
    }
}

struct PeopleScreen: View {
    let key: String, from: String
    let open: (String) -> Void, back: () -> Void
    @EnvironmentObject private var model: Model
    @State private var form: Typing?
    @State private var sure: Sure?
    @State private var words = ""

    private var vault: VKVault { model.vault }
    private static let ask = "Ask them for their sharing code. In their Vault it’s under Vaults, and on an iPhone in Settings, under Vaults and people. Scan it from their screen or have them read it to you. Never take it from an email, because whoever sent it could be someone else. And never ask for a one-time code or a recovery code: those are secret."

    var body: some View {
        Page(from: from, back: back) {
            if let v = vault.vaults.first(where: { $0.key == key }) { rows(v) }
        }
        .asks($form, $sure, $words)
    }

    @ViewBuilder private func rows(_ v: VKVaultInfo) -> some View {
        let works = vault.servers.first { $0.key == v.serverKey }?.state == .done

        PageTitle(v.name)
        if v.recoveryWasUsed {
            VStack(alignment: .leading, spacing: 10) {
                Text("Company recovery let someone into this vault. If you don’t know why, ask your company.")
                    .font(Look.text(16)).foregroundStyle(Look.ink)
                Button("I know why") { _ = vault.knowWhy(in: v.key); model.look() }.buttonStyle(CroButton())
            }
            .padding(16).frame(maxWidth: .infinity, alignment: .leading)
            .plainRow(Color(0xFBEBCB, 0x4A3A14)).listRowSeparator(.hidden)
        }
        if v.hasLeft { Sentence("You were removed from this vault. What you had is still here, but you get no changes and can’t make any.") }
        if !v.problem.isEmpty { Sentence(v.problem) }
        SectionLabel(words: v.crowd).plainRow(Look.canvas).listRowSeparator(.hidden)
        // Whoever recovery let in comes first, until this person knows why.
        let first = v.recoveryWasUsed ? v.people.filter(\.wasRecovered) : []
        ForEach(first + v.people.filter { p in !first.contains { $0.code == p.code } }, id: \.code) { p in
            FactRow(title: p.name, under: p.about) {
                if !p.isMe, !p.hasName { Button("Name…") { name(p) }.buttonStyle(CroButton()) }
                if !p.isMe, v.isOwner { Button("Remove…") { remove(p, v) }.buttonStyle(CroButton()).disabled(!works) }
            }
        }
        if let company = v.recovery {
            FactRow(title: "Your company can recover this vault", under: "Two of its administrators together can let someone in") {
                if v.isOwner { Button("Stop…") { stop(company, v) }.buttonStyle(CroButton()).disabled(!works) }
            }
        }
        if v.isOwner, !v.isPrivate, v.recovery == nil {
            FactRow(title: "Company recovery", under: "For when everyone here has left or lost their devices") {
                Button("Allow…") { allow(v, Self.about, "") }.buttonStyle(CroButton()).disabled(!works)
            }
        }
        if v.isOwner {
            if !works { Sentence("To change who’s in it, this iPhone must reach the server.") }
            HStack(spacing: 10) {
                Button("Add someone…") { add(v, Self.ask, ["", ""]) }.buttonStyle(CroButton(family: .cinnabar))
                Button("Rename…") { rename(v) }.buttonStyle(CroButton())
            }
            .disabled(!works).padding(16).plainRow(Look.canvas).listRowSeparator(.hidden)
        }
    }

    private func add(_ v: VKVaultInfo, _ text: String, _ typed: [String]) {
        form = Typing(title: "Add someone to \(v.name)", text: text,
                    fields: [.init(label: "Their sharing code", text: typed[0], scans: true), .init(label: "Their name", text: typed[1], capitals: true)],
                    either: ["Can use and change", "Owner"], go: "Add") { t, i in
            vault.letIn(person: t[0], name: t[1], owner: i == 1, vault: v.key) { why in
                model.look()
                // What was typed stays, with what's wrong with it.
                if why.isEmpty { vault.tell("\(t[1]) can now use \(v.name).") } else if vault.isUnlocked { add(v, why + "\n\n" + Self.ask, t) }
            }
        }
    }

    private static let about = "Your company split its recovery key into pieces, and gave them to its administrators. Any two of them can then let someone in, who can read everything in the vault. Everyone in it sees that. Two who also have the server’s data could read it without anyone seeing."

    /// Its pieces are made and used in Vault for Linux or Windows.
    private func allow(_ v: VKVaultInfo, _ text: String, _ typed: String) {
        form = Typing(title: "Let your company recover \(v.name)", text: text,
                    fields: [.init(label: "The code on the pieces", text: typed, scans: true)], go: "Allow it") { t, _ in
            vault.allowCompany(code: t[0], vault: v.key) { why in
                model.look()
                if why.isEmpty { vault.tell("Your company can recover \(v.name) now.") } else if vault.isUnlocked { allow(v, why + "\n\n" + Self.about, t[0]) }
            }
        }
    }

    private func name(_ p: VKPerson) {
        form = Typing(title: "Name this person", text: "Only you see it. Their sharing code is \(p.code).",
                    fields: [.init(label: "Name", capitals: true)], go: "Keep") { t, _ in
            _ = vault.call(person: p.code, name: t[0])
            model.look()
        }
    }

    private func rename(_ v: VKVaultInfo) {
        form = Typing(title: "Rename the vault", text: "Everyone in it sees its name.",
                    fields: [.init(label: "Name", text: v.ownName, capitals: true)], go: "Rename") { t, _ in
            vault.rename(vault: v.key, to: t[0]) { why in
                if why.isEmpty { vault.tell("Renamed, for everyone in it.") } else { words = why }
                model.look()
            }
        }
    }

    private func remove(_ p: VKPerson, _ v: VKVaultInfo) {
        let start = p.hasName ? p.name : "This person"
        sure = Sure(title: "Remove \(p.who) from \(v.name)?",
                    text: v.count == 0 ? "\(start) gets nothing new from now on."
                        : "\(start) gets nothing new from now on. They may still know the \(passwords(v.count)) here today, so you’ll get a list of what to change.",
                    go: "Remove \(p.hasName ? p.name : "them")", destroys: true) {
            vault.shutOut(person: p.code, vault: v.key) { keys, why in
                model.look()
                guard let keys else { words = why; return }
                vault.tell("\(start) was removed from \(v.name).")
                if !keys.isEmpty {
                    model.toChange = keys
                    model.changed = []
                    open(Room.seen(start).path)
                }
            }
        }
    }

    private func stop(_ p: VKPerson, _ v: VKVaultInfo) {
        sure = Sure(title: "Stop company recovery?", text: "If everyone in \(v.name) loses access, nobody can get it back.", go: "Stop it", destroys: true) {
            vault.shutOut(person: p.code, vault: v.key) { keys, why in
                if keys == nil { words = why } else { vault.tell("Your company can’t recover \(v.name) any more.") }
                model.look()
            }
        }
    }
}

/// What someone who left could see.
struct SeenScreen: View {
    let who: String, from: String
    let open: (String) -> Void, back: () -> Void
    @EnvironmentObject private var model: Model

    var body: some View {
        Page(from: from, back: back) {
            PageTitle("Change these")
            Sentence("\(who) could see them. Change each one on its site, and then here. Health lists those you leave for later.")
            ForEach(model.toChange, id: \.self) { key in
                if let r = model.vault.row(key) {
                    FactRow(title: r.title, under: r.subtitle) {
                        if model.changed.contains(key) { Badge(words: "Changed", family: .olive) }
                        else { Button("Open") { open(key) }.buttonStyle(CroButton()) }
                    }
                }
            }
        }
    }
}
