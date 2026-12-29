// Choosing what to fill in. The extension shows this, and so do the tests.
import SwiftUI

enum Given: Equatable { case password(String, String), code(String), nothing }

/// Under the first of what a search found: more than these, and nobody reads
/// them, but every letter would wait for them.
struct More: View {
    static let most = 100
    let count: Int

    var body: some View {
        Text("And \(count) more. Keep typing to find yours.")
            .font(Look.text(16)).foregroundStyle(Look.quiet).padding(16)
            .plainRow(Look.canvas).listRowSeparator(.hidden)
    }
}

/// A row and what the list knows it by.
struct RowPlace: Identifiable {
    let id: String
    let row: VKRow
}

/// Normally a list knows each row by its entry. While someone searches it's known
/// by its position (`fixed`): then a letter gives the rows on the screen other
/// words, where it would otherwise take them all away and make new ones.
func places(_ rows: some Sequence<VKRow>, fixed: Bool) -> [RowPlace] {
    rows.enumerated().map { RowPlace(id: fixed ? "\($0.offset)" : $0.element.key, row: $0.element) }
}

struct FillScreen: View {
    let vault: VKVault
    let pages: [String]
    let wants: VKField
    /// What the person already chose above the keyboard.
    let wanted: String?
    /// The person has left already, though a question may still be open.
    var isOver: () -> Bool = { false }
    let done: (Given) -> Void
    @State private var isOpen = false
    @State private var problem = ""
    @State private var search = ""
    /// What the search found. The list is drawn before the vault hears of a new
    /// letter, so it can't ask the vault itself: it would be one letter behind.
    @State private var found: [VKRow] = []
    /// The logins for this site. Looked up once: it goes through all of them.
    @State private var best: [VKRow] = []
    @FocusState private var typing: Bool
    private let seconds = Timer.publish(every: 1, on: .main, in: .common).autoconnect()

    var body: some View {
        VStack(spacing: 0) {
            Header(title: "Vault") { Button("Cancel") { done(.nothing) }.buttonStyle(CroButton()) }
            if isOpen { list } else { closed }
        }
        .background(Look.canvas)
        .task { await open() }
        .onReceive(seconds) { _ in
            vault.tick()
            if isOpen, !vault.isUnlocked {
                isOpen = false
                (best, found, search) = ([], [], "")
                problem = "Vault locked itself."
            }
        }
    }

    private var closed: some View {
        VStack(alignment: .leading, spacing: 14) {
            if !problem.isEmpty {
                Text(problem).font(Look.text(16)).foregroundStyle(Look.ink).accessibilityIdentifier("problem")
                Button("Try again") { Task { await open() } }.buttonStyle(CroButton(family: .petrol))
            }
            Spacer()
        }
        .frame(maxWidth: .infinity, alignment: .leading).padding(20)
    }

    private var list: some View {
        List {
            if !problem.isEmpty {
                Text(problem).font(Look.text(16)).padding(16).plainRow(Look.canvas).listRowSeparator(.hidden)
            }
            if !best.isEmpty && search.isEmpty {
                SectionLabel(words: "For this site", count: best.count).plainRow(Look.canvas).listRowSeparator(.hidden)
                ForEach(best, id: \.key, content: row)
            }
            TextField("Search all logins", text: $search, prompt: Text("Search all logins").foregroundStyle(Look.quiet))
                .focused($typing).secretTyping().croField(focused: typing).padding(14)
                .accessibilityIdentifier("fill-search").plainRow(Look.canvas).listRowSeparator(.hidden)
            if !search.isEmpty {
                ForEach(places(found.prefix(More.most), fixed: true)) { row($0.row) }
                if found.count > More.most { More(count: found.count - More.most) }
            } else if best.isEmpty {
                Text("Nothing is saved for \(pages.first.map(host) ?? "this app"). Search if you know what you want.")
                    .font(Look.text(16)).foregroundStyle(Look.quiet).padding(16).plainRow(Look.canvas).listRowSeparator(.hidden)
            }
        }
        .listStyle(.plain).environment(\.defaultMinListRowHeight, 10)
        .scrollContentBackground(.hidden).background(Look.canvas)
        .onChange(of: search) { _, now in
            vault.search = now
            vault.userIsHere()
            found = now.isEmpty ? [] : vault.rows.filter { $0.kind == .login }
        }
    }

    private func forThisSite() -> [VKRow] {
        var seen: Set<String> = []
        return pages.flatMap { vault.rows(forPage: $0) }.filter { seen.insert($0.key).inserted && has($0) }
    }

    private func host(_ page: String) -> String { URL(string: page)?.host() ?? page }

    /// A code can only come from an entry that has one.
    private func has(_ r: VKRow) -> Bool {
        wants != .oneTimeCode || vault.entry(r.key)?.has(.oneTimeCode) == true
    }

    private func row(_ r: VKRow) -> some View {
        Button { give(r.key) } label: { RowView(title: r.title, under: vault.under(r), kind: r.kind) }
            .buttonStyle(RowPress()).plainRow().accessibilityIdentifier("fill-\(r.title)")
    }

    private func give(_ key: String) {
        guard let e = vault.entry(key) else { problem = "That entry isn’t there any more."; isOpen = false; return }
        if wants == .oneTimeCode {
            guard let code = e.codeNow(nil) else { problem = "\(e.title) has no one-time code."; return }
            done(.code(code.filter { $0.isNumber }))
        } else {
            done(.password(e.text(.username), e.text(.password)))
        }
    }

    private func open() async {
        problem = ""
        guard Keeper.name != nil, vault.takesHeldKey else {
            problem = "To fill passwords in, open Vault and turn on \(Keeper.name ?? "Face ID") in its settings."
            return
        }
        guard let key = await Keeper.take("Fill in a password") else {
            problem = "That didn’t work. If you added a face or a fingerprint, open Vault and type your passphrase once."
            #if targetEnvironment(simulator)
            problem += " (\(Keeper.refused))"
            #endif
            return
        }
        guard !isOver(), !Task.isCancelled else {
            key.resetBytes(in: NSRange(location: 0, length: key.length))
            return
        }
        vault.openToFill(key: key) { p in
            if isOver() { vault.lock(); return }
            guard p.isEmpty else { problem = p + " Open Vault once, then come back."; return }
            // Apple's list may be older than the vault: a login that was deleted,
            // or belongs elsewhere now, isn't filled in from it.
            if let wanted, pages.contains(where: { vault.rows(forPage: $0).contains { $0.key == wanted } }) {
                give(wanted)
            } else {
                best = forThisSite()
                isOpen = true
            }
        }
    }
}
