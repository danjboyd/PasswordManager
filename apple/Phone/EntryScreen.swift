import SwiftUI

struct EntryScreen: View {
    let key: String, from: String
    let leave: () -> Void
    @Environment(\.dynamicTypeSize) private var letters
    @EnvironmentObject private var model: Model
    @State private var editing: VKField?
    @State private var text = ""
    @State private var fresh: String?          // the new password offered for the old one
    @State private var offered = ""
    @State private var shown: Set<Int> = []
    @State private var earlier = false
    @State private var asksPurge = false
    @State private var moves = false
    @State private var moveTo: VKVaultInfo?   // a shared one, to be asked about first
    @State private var guest = false
    @FocusState private var typing: Bool
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL

    private var vault: VKVault { model.vault }

    var body: some View {
        ScrollViewReader { reader in
        ScrollView {
            if let e = vault.entry(key) {
                VStack(alignment: .leading, spacing: 14) {
                    card(e)
                    foot(e)
                }
                .padding(12)
            }
        }
        // The field that's typed in stays in sight when the keyboard comes.
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardDidShowNotification)) { _ in
            if editing != nil { Look.moving { reader.scrollTo("input", anchor: .center) } }
        }
        }
        .background(Look.canvas)
        .scrollDismissesKeyboard(.interactively)
        .safeAreaInset(edge: .top, spacing: 0) {
            Header(title: from, back: { keep(); dismiss() }) {
                if let e = vault.entry(key), sends(e) {
                    Button { keep(); model.sending = Sending(key: key) } label: {
                        ViewThatFits(in: .horizontal) {
                            Text("Send to computer").lineLimit(1).fixedSize()
                            Image(systemName: "desktopcomputer")
                        }
                    }
                    .buttonStyle(CroButton()).accessibilityLabel("Send to computer")
                }
            }
        }
        .accessibilityAction(.escape) { keep(); dismiss() }
        #if DEBUG
        .onAppear { if ProcessInfo.processInfo.environment["VAULT_ALONE"] != nil { shown.insert(VKField.password.rawValue) } }
        #endif
        .onAppear { if fresh == nil, !vault.showsDeleted { fresh = vault.waitingPassword(forKey: key) } }
        .onDisappear {
            keep()
            if fresh != nil, vault.waitingPassword(forKey: key) != nil, let e = vault.entry(key) {
                vault.say("The new password for \(e.title) is kept, but not in use yet.")
            }
        }
        .sheet(isPresented: $guest) { GuestSheet(key: key) }
        .onChange(of: typing) { _, now in if !now { keep() } }
        .onChange(of: text) { vault.userIsHere() }
        .alert("Delete it forever?", isPresented: $asksPurge) {
            Button("Delete forever", role: .destructive) { if vault.purge(key) { leave() } }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("It can’t be brought back, except from a saved copy made before.")
        }
        .confirmationDialog("Move it to", isPresented: $moves, titleVisibility: .visible) {
            ForEach(others, id: \.key) { v in
                Button(v.isPrivate ? v.name : "\(v.name) (\(v.crowd))") {
                    if v.isPrivate { move(v) } else { moveTo = v }
                }
            }
        } message: { Text(whoSees) }
        .alert("Move it to \(moveTo?.name ?? "")?", isPresented: Binding(get: { moveTo != nil }, set: { if !$0 { moveTo = nil } }), presenting: moveTo) { v in
            Button("Move") { move(v) }
            Button("Cancel", role: .cancel) {}
        } message: { v in Text("\(v.crowd.prefix(1).uppercased() + v.crowd.dropFirst()) will be able to see and change it. Undo can’t make them forget it.") }
    }

    private func move(_ v: VKVaultInfo) { if vault.move(entry: key, to: v.key) != nil { leave() } }

    private func sends(_ e: VKEntry) -> Bool {
        (e.kind == .login || e.kind == .wiFi) && e.has(.password) && fresh == nil && !vault.showsDeleted
    }

    private var home: VKVaultInfo? {
        let r = vault.row(key)
        return vault.vaults.first { $0.key == r?.vaultKey }
    }

    /// The vaults it could go to.
    private var others: [VKVaultInfo] {
        let here = home?.key
        return vault.openVaults.filter { $0.key != here }
    }

    private var whoSees: String {
        let alone = others.filter(\.isPrivate).count
        let seen = alone == 0 ? "Everyone in that vault will be able to see and change it."
            : alone == others.count ? "Only you will see it there."
            : "Everyone in that vault will be able to see and change it, if it’s a shared one."
        return home.map { $0.isPrivate ? seen : "\(seen) People in \($0.name) may still know it." } ?? seen
    }

    // MARK: The card

    private func card(_ e: VKEntry) -> some View {
        let main = VKMainFieldsOfKind(e.kind).map(\.intValue)
        let all = VKFieldsOfKind(e.kind).compactMap { VKField(rawValue: $0.intValue) }
        let missing = all.filter { !e.has($0) && !main.contains($0.rawValue) && $0 != editing }

        return VStack(alignment: .leading, spacing: 0) {
            Button { edit(.title, e) } label: {
                VStack(alignment: .leading, spacing: 0) {
                    Text(e.title).font(Look.text(22, .medium, .title3)).multilineTextAlignment(.leading)
                    Text(e.has(.category) ? "\(VKKindName(e.kind)) · \(e.text(.category))" : VKKindName(e.kind))
                        .font(Look.text(13, .regular, .footnote)).opacity(0.86)
                }
                .foregroundStyle(e.kind.family.ink)
                .padding(.leading, 16).padding(.trailing, 44).padding(.vertical, 8)
                .frame(minHeight: 56)
                .background { TitlePlane().fill(e.kind.family.satin) }
            }
            .buttonStyle(.plain)
            .accessibilityHint("Changes the name")
            .accessibilityIdentifier("title")

            VStack(alignment: .leading, spacing: 16) {
                if editing == .title { input(.title) }
                ForEach(all, id: \.rawValue) { f in
                    if f == editing {
                        input(f)
                    } else if e.choices(f).count > 1 {
                        choices(f, e)
                    } else if e.has(f) || main.contains(f.rawValue) {
                        if f != .category { line(f, e) }
                    }
                    if f == .password, fresh != nil { replacement }
                }
                if e.kind == .wiFi, editing == nil, fresh == nil, !vault.showsDeleted, vault.guestCode(key) != nil {
                    Button("Let a guest’s phone join…") { guest = true }.buttonStyle(CroButton())
                }
                if !missing.isEmpty, editing == nil, fresh == nil, !vault.showsDeleted {
                    ViewThatFits(in: .horizontal) {
                        HStack { more(missing, e) }
                        VStack(alignment: .leading) { more(missing, e) }
                    }
                }
            }
            .padding(14)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Look.row)
        .overlay { Rectangle().stroke(Look.rule, lineWidth: 1) }
    }

    private func more(_ fields: [VKField], _ e: VKEntry) -> some View {
        ForEach(fields, id: \.rawValue) { f in
            Button("+ \(VKFieldLabel(f))") { edit(f, e) }.buttonStyle(CroButton())
        }
    }

    private func label(_ words: String) -> some View {
        Text(words).font(Look.text(15, .regular, .subheadline)).foregroundStyle(Look.quiet)
    }

    /// Beside each other, or below in the largest letters: beside its buttons,
    /// a password was one letter wide there.
    private var beside: AnyLayout {
        letters.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8)) : AnyLayout(HStackLayout(spacing: 8))
    }

    private func line(_ f: VKField, _ e: VKEntry) -> some View {
        let has = e.has(f), hides = VKFieldIsHidden(f), open = shown.contains(f.rawValue)
        let old = f == .password && fresh != nil

        return VStack(alignment: .leading, spacing: 5) {
            label(old ? "Old password" : VKFieldLabel(f))
            beside {
                Button { edit(f, e) } label: {
                    if f == .oneTimeCode, has {
                        TimelineView(.periodic(from: .now, by: 1)) { _ in
                            Text(vault.entry(key)?.codeText() ?? "").monospacedDigit()
                        }
                        .croBox().contentShape(Rectangle())
                    } else {
                        Text(!has ? " " : hides && !open ? "••••••••••" : e.text(f))
                            .multilineTextAlignment(.leading)
                            .croBox().contentShape(Rectangle())
                    }
                }
                .buttonStyle(.plain)
                .accessibilityLabel(VKFieldLabel(f))
                .accessibilityValue(!has ? "Empty" : hides && !open ? "Hidden" : e.text(f))
                .accessibilityHint("Changes it")
                .accessibilityIdentifier("field-\(f.rawValue)")
                .disabled(vault.showsDeleted || old)
                if has { buttons(f, e, hides: hides, open: open, old: old) }
            }
            if f == .password, has, fresh == nil { about(e) }
        }
    }

    @ViewBuilder
    private func buttons(_ f: VKField, _ e: VKEntry, hides: Bool, open: Bool, old: Bool) -> some View {
        let name = VKFieldLabel(f).lowercased()
        let copy = Junction.Part(symbol: "doc.on.doc", says: "Copy \(name)",
                                 family: hides && !old ? .petrol : .ivory) { _ = vault.copy(field: f, of: key) }
        if f == .site {
            if let url = site(e.text(f)) {
                Junction(parts: [.init(symbol: "arrow.up.right.square", says: "Open in the browser", family: .ivory) { openURL(url) }])
            }
        } else if hides, f != .oneTimeCode {
            Junction(parts: [.init(symbol: open ? "eye.slash" : "eye", says: open ? "Hide \(name)" : "Show \(name)",
                                   family: .ivory) {
                if open { shown.remove(f.rawValue) } else { shown.insert(f.rawValue) }
            }, copy])
        } else {
            Junction(parts: [copy])
        }
    }

    private func site(_ s: String) -> URL? {
        guard let u = URL(string: s.contains("://") ? s : "https://" + s), let host = u.host(), !host.isEmpty,
              ["http", "https"].contains(u.scheme?.lowercased() ?? "") else { return nil }
        return u
    }

    /// Touching the password does the same, but nobody has to guess that.
    @ViewBuilder private func change(_ e: VKEntry) -> some View {
        if !vault.showsDeleted, editing == nil { Button("Change password") { edit(.password, e) }.buttonStyle(CroButton()) }
    }

    /// When it was changed, and behind that the earlier ones.
    @ViewBuilder private func about(_ e: VKEntry) -> some View {
        if e.earlier.isEmpty {
            HStack { label(e.changedText); Spacer(); change(e) }
        } else {
            HStack {
            Button { earlier.toggle() } label: {
                HStack(spacing: 6) {
                    label(e.changedText)
                    Image(systemName: earlier ? "chevron.up" : "chevron.down").font(.footnote).foregroundStyle(Look.quiet)
                }
                .frame(minHeight: 32).contentShape(Rectangle())
            }
            .buttonStyle(.plain).accessibilityHint("Shows earlier passwords")
                Spacer()
                change(e)
            }
            if earlier {
                ForEach(e.earlier, id: \.index) { old in
                    let id = -1 - old.index, open = shown.contains(id)
                    beside {
                        VStack(alignment: .leading) {
                            Text(open ? e.earlier(old.index) : "••••••••••").font(Look.text(17))
                            label(old.when)
                        }
                        Spacer()
                        Junction(parts: [.init(symbol: open ? "eye.slash" : "eye", says: open ? "Hide" : "Show", family: .ivory) {
                            if open { shown.remove(id) } else { shown.insert(id) }
                        }])
                        Button("Restore") {
                            _ = vault.set(text: e.earlier(old.index), field: .password, of: key)
                            earlier = false
                        }
                        .buttonStyle(CroButton())
                    }
                }
            }
        }
    }

    private func choices(_ f: VKField, _ e: VKEntry) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("\(VKFieldLabel(f)) was changed in two places. Which one works?").font(Look.text(15, .medium, .subheadline))
            ForEach(e.choices(f), id: \.self) { c in
                HStack {
                    Text(c).font(Look.text(17))
                    Spacer()
                    Button("Keep") { _ = vault.set(text: c, field: f, of: key) }.buttonStyle(CroButton())
                }
            }
        }
        .padding(12).background(Color(0xFBEBCB, 0x4A3A14))
    }

    // MARK: Changing

    private func edit(_ f: VKField, _ e: VKEntry) {
        guard !vault.showsDeleted else { return }
        keep()
        if f == .password, e.has(f) {
            offered = vault.newPassword()
            fresh = offered
        } else {
            text = e.text(f)
            editing = f
            typing = true
        }
    }

    /// Leaving a field keeps what's in it.
    private func keep() {
        guard let f = editing else { return }
        let now = text
        editing = nil
        text = ""
        if vault.isUnlocked, let e = vault.entry(key), e.text(f) != now {
            // What's refused stays there to be put right. The reason is said below.
            if !vault.set(text: now, field: f, of: key) { editing = f; text = now }
        }
    }

    private func input(_ f: VKField) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            label(f == .title ? "Name" : VKFieldLabel(f))
            HStack(spacing: 8) {
                TextField(VKFieldLabel(f), text: $text, prompt: Text(""), axis: f == .notes || f == .text ? .vertical : .horizontal)
                    .focused($typing).autocorrectionDisabled()
                    .textInputAutocapitalization(f == .title || f == .category || f == .notes || f == .text ? .sentences : .never)
                    .submitLabel(.done)
                    .onSubmit { keep() }
                    .croField(focused: true)
                    .accessibilityLabel(f == .title ? "Name" : VKFieldLabel(f)).accessibilityIdentifier("input")
                if f == .notes || f == .text { Button("Keep") { keep() }.buttonStyle(CroButton(family: .petrol)) }
            }
        }
        .id("input")
    }

    private var replacement: some View {
        let new = Binding(get: { fresh ?? "" }, set: { if $0 != fresh { vault.keepWaitingPassword($0, forKey: key) }; fresh = $0 })
        let advice = vault.advice(on: fresh ?? "", typed: fresh != offered, except: key)

        return VStack(alignment: .leading, spacing: 5) {
            label("New password")
            beside {
                TextField("New password", text: new).secretTyping().croField(focused: true)
                    .accessibilityIdentifier("new-password")
                Junction(parts: [.init(symbol: "doc.on.doc", says: "Copy new password", family: .ivory) {
                    if vault.copy(text: fresh ?? "", name: "New password") {
                        // The site may have it from now on.
                        vault.keepWaitingPassword(fresh, forKey: key)
                        vault.keepUnfinished()
                    }
                }])
            }
            if fresh != offered { Strength(password: fresh ?? "") }
            label(advice.isEmpty ? "Change it on the site first." : advice)
            ViewThatFits(in: .horizontal) {
                HStack { cancel; Spacer(); replace }
                VStack(alignment: .leading) { replace; cancel }
            }
            .padding(.top, 8)
        }
    }

    private var cancel: some View { Button("Cancel") { vault.keepWaitingPassword(nil, forKey: key); fresh = nil }.buttonStyle(CroButton()) }
    private var replace: some View {
        Button("Replace password") {
            if vault.set(text: fresh ?? "", field: .password, of: key) {
                fresh = nil
                if model.toChange.contains(key) { model.changed.insert(key) }
            }
        }
        .buttonStyle(CroButton(family: .cinnabar))
    }

    @ViewBuilder private func foot(_ e: VKEntry) -> some View {
        HStack {
            Text(place).font(Look.text(14, .regular, .footnote)).foregroundStyle(Look.quiet)
            Spacer()
            if vault.showsDeleted {
                Button("Delete forever…") { asksPurge = true }.buttonStyle(CroButton(family: .saffron))
                Button("Put back") { if vault.putBack(key) { leave() } }.buttonStyle(CroButton())
            } else if fresh == nil {
                if !others.isEmpty { Button("Move…") { keep(); moves = true }.buttonStyle(CroButton()) }
                Button("Delete") { editing = nil; if vault.remove(key) { leave() } }
                    .buttonStyle(CroButton(family: .saffron))
            }
        }
    }

    private var place: String {
        guard let v = home, let s = vault.servers.first(where: { $0.key == v.serverKey }), s.address != nil else { return "On this iPhone only" }
        let on = s.hasName ? "On your \(s.title) server" : "On \(s.title)"
        return v.isPrivate ? on : "In \(v.ownName), with \(v.people.count - 1 == 1 ? "1 other" : "\(v.people.count - 1) others"). \(on)"
    }
}

/// How hard a password is to guess, as a bar. The words say it too.
struct Strength: View {
    let password: String

    var body: some View {
        let n = PHStrength(password)
        GeometryReader { g in
            Rectangle().fill((n < 2 ? Family.cinnabar : n < 3 ? .saffron : .olive).satin)
                .frame(width: g.size.width * CGFloat(max(n, 0) + 1) / 5)
        }
        .frame(height: 7).background(Look.band).accessibilityHidden(true)
    }
}

/// What the sheet below is at. iOS can make a sheet anew when the screen behind
/// it changes, and its question would then go away by itself. So this belongs
/// to the screen. What's typed is in the vault's draft.
final class Writing: ObservableObject, Identifiable {
    @Published var asks = false
    @Published var asked: Set<Int> = []
}

/// Adding. What's typed is kept when the sheet goes, if the person says so.
struct NewSheet: View {
    @ObservedObject var now: Writing
    let done: (String?) -> Void
    @EnvironmentObject private var model: Model
    @State private var kind = VKKind.login
    @State private var texts: [Int: String] = [:]
    @FocusState private var focus: Int?
    @AccessibilityFocusState private var hears: Bool

    private var vault: VKVault { model.vault }
    private var touched: Bool { vault.draft?.isTouched ?? false }

    var body: some View {
        let all = [VKField.title] + VKFieldsOfKind(kind).compactMap { VKField(rawValue: $0.intValue) }
        let main = VKMainFieldsOfKind(kind).map(\.intValue)
        let missing = all.filter { $0 != .title && !main.contains($0.rawValue) && !now.asked.contains($0.rawValue)
            && (texts[$0.rawValue] ?? "").isEmpty }

        VStack(spacing: 0) {
            HStack {
                Button("Cancel") { leave() }.buttonStyle(CroButton())
                Spacer()
                Button("Save") { save() }.buttonStyle(CroButton(family: .cinnabar))
            }
            .padding(12).background(Family.ivory.satin)
            if now.asks { question }
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    Picker("Kind", selection: $kind) {
                        ForEach([VKKind.login, .wiFi, .card, .note], id: \.rawValue) { Text(VKKindName($0)).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    if vault.openVaults.count > 1 { whichVault }
                    ForEach(all.filter { f in !missing.contains(f) }, id: \.rawValue) { field($0) }
                    if !missing.isEmpty {
                        ViewThatFits(in: .horizontal) {
                            HStack { more(missing) }
                            VStack(alignment: .leading) { more(missing) }
                        }
                    }
                    if !vault.message.isEmpty, !model.hasUndo {
                        Text(vault.message).font(Look.text(15)).foregroundStyle(Look.ink)
                    }
                }
                .padding(16)
            }
            .scrollDismissesKeyboard(.interactively)
        }
        .background(Look.row)
        .onAppear { load() }
        #if DEBUG
        .onReceive(NotificationCenter.default.publisher(for: Alone.save)) { _ in save() }
        #endif
        .onChange(of: kind) { _, k in vault.makeDraft(k); load() }
        .background(SheetGuard(stops: touched) { focus = nil; now.asks = true })
    }

    /// Part of the sheet, because the system's own dialog and alert both went
    /// away by themselves when a swipe had asked for them.
    private var question: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Keep what you typed?").font(Look.text(20, .medium, .title3)).foregroundStyle(Look.ink)
                .accessibilityAddTraits(.isHeader).accessibilityFocused($hears)
            Text("It’s kept, encrypted, and comes back when you tap New.").font(Look.text(16)).foregroundStyle(Look.ink)
            ViewThatFits(in: .horizontal) {
                HStack { answers }
                VStack(alignment: .leading) { answers }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading).padding(16).background(Look.band)
        .onAppear { hears = true }
    }

    @ViewBuilder private var answers: some View {
        Button("Keep it for later") { done(nil) }.buttonStyle(CroButton(family: .petrol))
        Button("Discard") { vault.discardDraft(); done(nil) }.buttonStyle(CroButton(family: .saffron))
        Button("Go on typing") { now.asks = false }.buttonStyle(CroButton())
    }

    /// A new entry is private unless they say otherwise.
    private var whichVault: some View {
        let all = vault.openVaults
        let now = Binding(get: { vault.draft?.vaultKey ?? all[0].key }, set: { k in
            vault.draft?.vaultKey = k == all[0].key ? nil : k
            model.look()
        })
        return HStack {
            Text("Vault").font(Look.text(15, .regular, .subheadline)).foregroundStyle(Look.quiet)
            Spacer()
            Picker("Vault", selection: now) {
                ForEach(all, id: \.key) { Text($0.isPrivate ? $0.name : "\($0.name) (\($0.crowd))").tag($0.key) }
            }
            .accessibilityIdentifier("new-vault")
        }
    }

    private func more(_ fields: [VKField]) -> some View {
        ForEach(fields, id: \.rawValue) { f in
            Button("+ \(VKFieldLabel(f))") { now.asked.insert(f.rawValue); focus = f.rawValue }.buttonStyle(CroButton())
        }
    }

    private func field(_ f: VKField) -> some View {
        let words = f == .title ? "Name" : VKFieldLabel(f)
        let long = f == .notes || f == .text
        let text = Binding(get: { texts[f.rawValue] ?? "" }, set: { now in
            texts[f.rawValue] = now
            vault.draft?.set(text: now, field: f)
            vault.userIsHere()
        })
        return VStack(alignment: .leading, spacing: 5) {
            Text(words).font(Look.text(15, .regular, .subheadline)).foregroundStyle(Look.quiet)
            TextField(words, text: text, prompt: Text(""), axis: long ? .vertical : .horizontal)
                .focused($focus, equals: f.rawValue).autocorrectionDisabled()
                .textInputAutocapitalization(f == .title || f == .category || long ? .sentences : .never)
                .keyboardType(f == .cardNumber || f == .cardCode ? .numbersAndPunctuation : f == .site ? .URL : .default)
                .croField(focused: focus == f.rawValue)
                .accessibilityLabel(words).accessibilityIdentifier("new-\(f.rawValue)")
            if f == .password {
                let made = vault.draft?.hasMadePassword ?? true
                let advice = vault.advice(on: texts[f.rawValue] ?? "", typed: !made, except: nil)
                if !made { Strength(password: texts[f.rawValue] ?? "") }
                if !advice.isEmpty {
                    Text(advice).font(Look.text(14, .regular, .footnote)).foregroundStyle(Look.quiet)
                }
            }
        }
    }

    private func load() {
        let d = vault.startDraft()
        kind = d.kind
        texts = [:]
        for f in [VKField.title] + VKFieldsOfKind(d.kind).compactMap({ VKField(rawValue: $0.intValue) }) {
            texts[f.rawValue] = d.text(f)
        }
    }

    private func save() {
        focus = nil
        if let key = vault.keepDraft() { done(key) }
    }

    private func leave() {
        if touched { focus = nil; now.asks = true } else { vault.discardDraft(); done(nil) }
    }
}

/// Swiping the sheet away with something typed asks first. SwiftUI can stop the
/// swipe but doesn't say that it was tried, and UIKit does.
private struct SheetGuard: UIViewControllerRepresentable {
    let stops: Bool, tried: () -> Void

    func makeCoordinator() -> Watcher { Watcher() }
    func makeUIViewController(context: Context) -> Finder { Finder(context.coordinator) }
    func updateUIViewController(_ c: Finder, context: Context) {
        context.coordinator.stops = stops
        context.coordinator.tried = tried
    }

    final class Finder: UIViewController {
        private let watcher: Watcher
        init(_ w: Watcher) { watcher = w; super.init(nibName: nil, bundle: nil) }
        required init?(coder: NSCoder) { nil }
        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            var top: UIViewController = self
            while let p = top.parent { top = p }
            guard let sheet = top.presentationController, sheet.delegate !== watcher else { return }
            watcher.next = sheet.delegate
            sheet.delegate = watcher
        }
    }

    final class Watcher: NSObject, UIAdaptivePresentationControllerDelegate {
        var stops = false
        var tried: () -> Void = {}
        weak var next: UIAdaptivePresentationControllerDelegate?

        func presentationControllerShouldDismiss(_ c: UIPresentationController) -> Bool { !stops }
        func presentationControllerDidAttemptToDismiss(_ c: UIPresentationController) { tried() }
        // SwiftUI listens for the rest, to know that its sheet went.
        override func responds(to s: Selector!) -> Bool { super.responds(to: s) || next?.responds(to: s) == true }
        override func forwardingTarget(for s: Selector!) -> Any? { next?.responds(to: s) == true ? next : nil }
    }
}
