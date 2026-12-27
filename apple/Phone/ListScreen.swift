import SwiftUI

struct ListScreen: View {
    let top: Int
    let open: (String) -> Void
    @EnvironmentObject private var model: Model
    @State private var searches = false
    @State private var search = ""
    @State private var adds = false
    @FocusState private var typing: Bool
    @State private var kept = Kept()

    private var vault: VKVault { model.vault }

    var body: some View {
        let whole = kept.whole(search.isEmpty && vault.search.isEmpty ? grouped() : nil)
        ScrollViewReader { reader in
            // What a search finds lies over the whole list, which stays as it is:
            // taking thousands of rows out of it and putting them back is slow.
            ZStack {
                Whole(version: kept.version) { list(whole) }
                    .equatable()
                    .opacity(search.isEmpty ? 1 : 0)
                    .allowsHitTesting(search.isEmpty).accessibilityHidden(!search.isEmpty)
                if !search.isEmpty {
                    let (some, left) = found()
                    list(some, left: left)
                }
            }
            .background(Look.canvas)
            .onScrollGeometryChange(for: CGFloat.self) { $0.contentOffset.y + $0.contentInsets.top } action: { _, y in
                // Pulling down past the top brings the field, scrolling on puts it away.
                if y < -36, !searches { withAnimation(.snappy(duration: 0.2)) { searches = true } }
                if y > 60, searches, search.isEmpty, !typing { searches = false }
            }
            .onChange(of: top) {
                if let first = (search.isEmpty ? whole : found().0).first?.rows.first { withAnimation { reader.scrollTo(first.key, anchor: .bottom) } }
            }
            .safeAreaInset(edge: .top, spacing: 0) {
                VStack(spacing: 0) {
                    Header(title: vault.showsDeleted ? "Deleted" : "Vault", under: count) {
                        if vault.showsDeleted {
                            Button("Done") { vault.showsDeleted = false; model.look() }.buttonStyle(CroButton())
                        } else {
                            Button("New") { _ = vault.startDraft(); adds = true }
                                .buttonStyle(CroButton(family: .cinnabar))
                                .accessibilityHint("Adds a password")
                        }
                    }
                    if vault.vaults.count > 1, !vault.showsDeleted { chooser }
                    if searches { field }
                }
            }
        }
        .sheet(isPresented: $adds) {
            NewSheet { key in
                adds = false
                if let key { open(key) }
            }
            .environmentObject(model)
        }
        .onAppear { search = vault.search }
    }

    private func list(_ sections: [Bunch], left: Int = 0) -> some View {
        List {
            ForEach(sections, id: \.name) { s in
                if !s.name.isEmpty {
                    SectionLabel(words: s.name, count: s.count, kind: s.kind)
                        .plainRow(Look.canvas).listRowSeparator(.hidden)
                }
                ForEach(s.rows, id: \.key) { row($0) }
            }
            if sections.isEmpty { nothing }
            if left > 0 { More(count: left) }
        }
        .listStyle(.plain)
        .environment(\.defaultMinListRowHeight, 10)
        .scrollContentBackground(.hidden)
        .scrollDismissesKeyboard(.interactively)
    }

    /// Which vault the list shows, for someone with several.
    private var chooser: some View {
        let all = vault.vaults
        let now = all.first { $0.key == vault.shownVault }
        return Menu {
            Button("All vaults") { vault.shownVault = nil; model.look() }
            ForEach(all, id: \.key) { v in Button(v.name) { vault.shownVault = v.key; model.look() } }
        } label: {
            HStack(spacing: 8) {
                Text(now?.name ?? "All vaults").font(Look.text(16, .medium)).lineLimit(1)
                Image(systemName: "chevron.down").font(.footnote.weight(.semibold))
                Spacer()
                if let now, !now.isPrivate { Text(now.crowd).font(Look.text(14, .regular, .footnote)).foregroundStyle(Look.quiet) }
            }
            .foregroundStyle(Look.ink).padding(.horizontal, 16).frame(minHeight: 44).contentShape(Rectangle())
        }
        .accessibilityIdentifier("chooser").accessibilityLabel("Vault shown").accessibilityValue(now?.name ?? "All vaults")
        .background(Look.band).overlay(alignment: .bottom) { Look.rule.frame(height: 0.5) }
    }

    private var count: String {
        let n = vault.count
        return n == 1 ? "1 item" : "\(n) items"
    }

    private var field: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass").foregroundStyle(Look.quiet).accessibilityHidden(true)
            TextField("Search the vault", text: $search)
                .focused($typing).secretTyping().submitLabel(.search)
                .accessibilityIdentifier("search")
            if !search.isEmpty {
                Button { search = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(Look.quiet) }
                    .buttonStyle(.plain).accessibilityLabel("Clear")
            }
        }
        .font(Look.text(17)).padding(.horizontal, 12).frame(minHeight: 40)
        .background(Look.row)
        .overlay { Rectangle().stroke(typing ? Look.focus : Look.rule, lineWidth: typing ? 2 : 1) }
        .padding(.horizontal, 12).padding(.vertical, 9)
        .background(Look.band)
        .onChange(of: search) { _, now in vault.search = now; vault.userIsHere() }
    }

    private var nothing: some View {
        Text(!search.isEmpty ? "Nothing matches “\(search)”."
             : vault.showsDeleted ? "Nothing was deleted lately." : "Nothing here yet. Tap New for your first password.")
            .font(Look.text(16)).foregroundStyle(Look.quiet).padding(24)
            .plainRow(Look.canvas).listRowSeparator(.hidden)
    }

    private struct Bunch {
        let name: String, kind: VKKind?, rows: [VKRow], count: Int
        init(name: String, kind: VKKind?, rows: [VKRow], count: Int? = nil) {
            (self.name, self.kind, self.rows, self.count) = (name, kind, rows, count ?? rows.count)
        }
    }

    /// The whole list, made anew only while nobody searches.
    private final class Kept {
        private(set) var version = 0
        private var all: [Bunch] = []
        func whole(_ now: [Bunch]?) -> [Bunch] {
            if let now { all = now; version += 1 }
            return all
        }
    }

    /// Isn't drawn again while its version is the same.
    private struct Whole<Rows: View>: View, Equatable {
        let version: Int
        @ViewBuilder let rows: () -> Rows
        var body: some View { rows() }
        nonisolated static func == (a: Self, b: Self) -> Bool { a.version == b.version }
    }

    /// The first of what was found, and how many are left.
    private func found() -> ([Bunch], Int) {
        let all = grouped()
        var room = More.most, out: [Bunch] = []
        for b in all where room > 0 {
            out.append(Bunch(name: b.name, kind: b.kind, rows: Array(b.rows.prefix(room)), count: b.count))
            room -= min(room, b.rows.count)
        }
        return (out, all.reduce(0) { $0 + $1.rows.count } - out.reduce(0) { $0 + $1.rows.count })
    }

    /// By category if there are any, and by kind if not.
    private func grouped() -> [Bunch] {
        let rows = vault.rows.filter { !$0.isDraft }
        if vault.hasCategories {
            // Ends where the category changes. Rows are never copied one by one.
            var out: [Bunch] = [], from = 0
            for i in rows.indices where i + 1 == rows.count || rows[i + 1].category != rows[i].category {
                let c = rows[i].category
                out.append(Bunch(name: c.isEmpty ? "Others" : c, kind: nil, rows: Array(rows[from...i])))
                from = i + 1
            }
            return out
        }
        return [VKKind.login, .wiFi, .card, .note].compactMap { k in
            let some = rows.filter { $0.kind == k }
            return some.isEmpty ? nil : Bunch(name: k.plural, kind: k, rows: some)
        }
    }

    private func row(_ r: VKRow) -> some View {
        Button { open(r.key) } label: { RowView(title: r.title, under: vault.under(r), kind: r.kind) }
            // No .id here: with one, the list makes all 5,000 rows at every letter
            // of a search. ForEach has given them theirs.
            .buttonStyle(RowTap()).plainRow()
            .accessibilityIdentifier("row-\(r.title)")
            .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                if vault.showsDeleted {
                    Button("Put back") { _ = vault.putBack(r.key) }
                } else {
                    Button("Delete", role: .destructive) { _ = vault.remove(r.key) }.tint(Color(0xA42314, 0xB32D1D))
                    Button("Copy") { _ = vault.copy(field: VKMainSecretOfKind(r.kind), of: r.key) }.tint(Color(0x195D6C, 0x226F80))
                }
            }
            .contextMenu {
                if !vault.showsDeleted {
                    Button("Copy password", systemImage: "doc.on.doc") {
                        _ = vault.copy(field: VKMainSecretOfKind(r.kind), of: r.key)
                    }
                    if !r.username.isEmpty {
                        Button("Copy sign-in name", systemImage: "person") { _ = vault.copy(field: .username, of: r.key) }
                    }
                    Button("Delete", systemImage: "trash", role: .destructive) { _ = vault.remove(r.key) }
                }
            }
    }
}

struct HealthScreen: View {
    let top: Int
    let open: (String) -> Void
    @EnvironmentObject private var model: Model
    @State private var risks: [VKRisk]?

    var body: some View {
        ScrollViewReader { reader in
            List {
                if let risks, risks.isEmpty {
                    Text("Nothing to fix. No password is reused, easy to guess or older than three years.")
                        .font(Look.text(16)).foregroundStyle(Look.quiet).padding(24)
                        .plainRow(Look.canvas).listRowSeparator(.hidden)
                } else if let risks {
                    SectionLabel(words: "Replace these", count: risks.count)
                        .plainRow(Look.canvas).listRowSeparator(.hidden)
                    ForEach(risks, id: \.row.key) { r in
                        Button { open(r.row.key) } label: {
                            RowView(title: r.row.title, under: r.sharedText ?? model.vault.under(r.row), kind: r.row.kind, badge: badge(r))
                        }
                        .buttonStyle(RowPress()).plainRow().id(r.row.key)
                    }
                }
            }
            .listStyle(.plain).environment(\.defaultMinListRowHeight, 10)
            .scrollContentBackground(.hidden).background(Look.canvas)
            .onChange(of: top) { if let f = risks?.first { withAnimation { reader.scrollTo(f.row.key, anchor: .bottom) } } }
            .safeAreaInset(edge: .top, spacing: 0) { Header(title: "Health") { EmptyView() } }
        }
        .onAppear { model.vault.health { risks = $0 } }
    }

    private func badge(_ r: VKRisk) -> Badge {
        r.weak ? Badge(words: "Weak", family: .cinnabar) : r.seen ? Badge(words: "Seen", family: .cinnabar)
            : r.reused ? Badge(words: "Reused", family: .saffron) : Badge(words: "Old", family: .ivory)
    }
}
