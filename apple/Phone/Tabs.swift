// The four places of the app. TabView and NavigationStack do the work under
// our own bars, so each tab keeps its place and going back is the system's.
import SwiftUI

enum Place: String, CaseIterable {
    case vault = "Vault", codes = "Codes", health = "Health", settings = "Settings"
    var symbol: String {
        switch self {
        case .vault: "lock.rectangle"
        case .codes: "clock"
        case .health: "heart"
        case .settings: "gearshape"
        }
    }
}

struct Tabs: View {
    @EnvironmentObject private var model: Model
    @State private var place = Place.vault
    @State private var paths: [Place: [String]] = [:]
    /// Goes up when a tab that's already showing its first screen is tapped.
    @State private var tops: [Place: Int] = [:]

    var body: some View {
        // Below the pages, not over them: a tab view doesn't tell the lists inside
        // it about a bar of ours, and their last rows stayed behind it.
        VStack(spacing: 0) {
            TabView(selection: $place) {
                ForEach(Place.allCases, id: \.self) { p in
                    NavigationStack(path: Binding(get: { paths[p] ?? [] }, set: { paths[p] = $0 })) {
                        screen(p)
                            .toolbar(.hidden, for: .navigationBar)
                            .navigationDestination(for: String.self) { key in
                                Group {
                                    if let room = Room(key) {
                                        RoomView(room: room, from: before(key, in: p), open: { paths[p, default: []].append($0) },
                                                 back: { if paths[p]?.isEmpty == false { paths[p]?.removeLast() } }, home: { go(p, nil) })
                                    } else {
                                        EntryScreen(key: key, from: before(key, in: p)) { gone(p) }
                                    }
                                }
                                .toolbar(.hidden, for: .navigationBar)
                            }
                            .background(SwipeBack())
                    }
                    .toolbar(.hidden, for: .tabBar)
                    .tag(p)
                }
            }
            VStack(spacing: 0) {
                MessageBar { path in place = .settings; paths[.settings] = path.map { [$0] } ?? [] }
                TabBar(place: place, tap: tap)
            }
            .background { Look.band.ignoresSafeArea(edges: .bottom) }
            .overlay(alignment: .top) { Look.rule.frame(height: 0.5) }
        }
        .background(Touches { model.vault.userIsHere() })
        #if DEBUG
        .task { await walk() }
        #endif
        .sheet(item: $model.sending) { SendSheet(sending: $0) }
        .onChange(of: model.link, initial: true) { _, link in
            guard let link else { return }
            model.link = nil
            // The entry that's open is offered first.
            let last = paths[place]?.last
            model.sending = Sending(link: link, open: last.flatMap { Room($0) == nil ? $0 : nil })
        }
    }

    @ViewBuilder private func screen(_ p: Place) -> some View {
        switch p {
        case .vault: ListScreen(top: tops[p] ?? 0) { go(p, $0) }
        case .codes: CodesScreen(top: tops[p] ?? 0) { go(p, $0) }
        case .health: HealthScreen(top: tops[p] ?? 0) { go(p, $0) }
        case .settings: SettingsScreen(top: tops[p] ?? 0) { go(p, $0) }
        }
    }

    #if DEBUG
    /// For apple/Memory/alone.sh, where nobody taps: every tab, a new entry
    /// whose name is typed, a search for it, then an entry. It shows its password
    /// by itself there.
    private func walk() async {
        guard let file = ProcessInfo.processInfo.environment["VAULT_ALONE"] else { return }
        for p in [Place.codes, .health, .settings, .vault] {
            try? await Task.sleep(for: .seconds(2))
            place = p
        }
        try? await Task.sleep(for: .seconds(1))
        let planted = model.vault.rows.first?.key
        NotificationCenter.default.post(name: Alone.new, object: nil)
        try? await Task.sleep(for: .seconds(2))
        let how = await Alone.type("Planted Typed India", into: 0)
        _ = await Alone.type("planted-typed-juliet", into: 1)
        NotificationCenter.default.post(name: Alone.save, object: nil)
        // The new entry shows. Then back to the list.
        try? await Task.sleep(for: .seconds(2))
        go(.vault, nil)
        try? await Task.sleep(for: .seconds(1))
        NotificationCenter.default.post(name: Alone.search, object: nil)
        try? await Task.sleep(for: .seconds(1))
        let found = await Alone.type("Planted Typed India", into: 0)
        go(.vault, planted)
        try? await Task.sleep(for: .seconds(2))
        try? "typed: \(how); searched: \(found), \(model.vault.rows.count) found".write(toFile: file + ".done", atomically: true, encoding: .utf8)
    }
    #endif

    /// What the way back is called.
    private func before(_ key: String, in p: Place) -> String {
        let path = paths[p] ?? []
        guard let at = path.firstIndex(of: key), at > 0 else { return p.rawValue }
        return Room(path[at - 1])?.title ?? p.rawValue
    }

    /// An entry that was deleted isn't there to go back to.
    private func gone(_ p: Place) { if paths[p]?.isEmpty == false { paths[p]?.removeLast() } }

    private func go(_ p: Place, _ key: String?) { paths[p] = key.map { [$0] } ?? [] }

    private func tap(_ p: Place) {
        if p != place {
            place = p
        } else if paths[p]?.isEmpty == false {
            paths[p] = []
        } else {
            tops[p, default: 0] += 1
        }
    }
}

private struct TabBar: View {
    let place: Place, tap: (Place) -> Void
    @Environment(\.accessibilityReduceMotion) private var still
    @Environment(\.colorSchemeContrast) private var contrast
    @ScaledMetric(relativeTo: .footnote) private var height: CGFloat = 50

    var body: some View {
        HStack(spacing: 0) {
            ForEach(Array(Place.allCases.enumerated()), id: \.element) { i, p in
                let family: Family = p == place ? .aubergine : .ivory
                let shape = Region(first: i == 0, last: i == Place.allCases.count - 1)
                Button { tap(p) } label: {
                    VStack(spacing: 2) {
                        Image(systemName: p.symbol).font(.system(size: 16, weight: .medium))
                        Text(p.rawValue).font(Look.text(14, .medium, .footnote)).lineLimit(1).minimumScaleFactor(0.7)
                    }
                    .foregroundStyle(family.ink)
                    .frame(maxWidth: .infinity, minHeight: height)
                    .background { shape.fill(family.satin) }
                    .overlay { shape.stroke(.black.opacity(0.08), lineWidth: 0.5) }
                    .contentShape(shape)
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(p == place ? [.isSelected] : [])
                .accessibilityIdentifier("tab-\(p.rawValue)")
                .zIndex(p == place ? 1 : 0)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .clipShape(Silhouette())
        .overlay { if contrast == .increased { Silhouette().stroke(Look.ink, lineWidth: 1.5).allowsHitTesting(false) } }
        .shadow(color: .black.opacity(0.22), radius: 2, y: 1.5)
        .padding(.horizontal, 10).padding(.top, 8).padding(.bottom, 2)
        .dynamicTypeSize(...DynamicTypeSize.accessibility1)
        .animation(still ? nil : .snappy(duration: 0.2), value: place)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Places")
    }
}

/// What just happened, with Undo while it can be taken back. Before that,
/// whatever needs this person, with a button that starts it.
struct MessageBar: View {
    /// Something in Settings, or Settings itself.
    let open: (String?) -> Void
    @EnvironmentObject private var model: Model

    var body: some View {
        if let v = model.vault.vaults.first(where: \.recoveryWasUsed) {
            notice("Recovery was used on \(v.name).", "See who") { open(Room.people(v.key).path) }
        } else if !model.vault.isSigningIn, let s = model.vault.servers.first(where: { $0.state == .signIn }) {
            notice(model.vault.servers.count < 2 ? "Sign in at work again to keep syncing. Everything here still opens."
                   : "Sign in to \(s.title) again to keep syncing. Everything here still opens.", "Sign in…") {
                Reach(vault: model.vault, sure: { _ in }, say: { model.vault.tell($0); model.look() }).signIn(s)
            }
        }
        let words = model.vault.message.isEmpty ? model.vault.reminder : model.vault.message
        if !words.isEmpty {
            HStack(spacing: 12) {
                Text(words).font(Look.text(15, .regular, .subheadline)).foregroundStyle(Look.ink)
                    .accessibilityIdentifier("message")
                if model.hasUndo {
                    Button("Undo") { _ = model.vault.takeBack() }.buttonStyle(CroButton())
                }
                Spacer(minLength: 0)
                if words == "No recovery code yet" { Button("Make one…") { open(nil) }.buttonStyle(CroButton()) }
            }
            .padding(.horizontal, 16).padding(.top, 8)
            .dynamicTypeSize(...DynamicTypeSize.accessibility1)  // it may not cover the page
        }
    }

    private func notice(_ words: String, _ go: String, _ act: @escaping () -> Void) -> some View {
        HStack(spacing: 12) {
            Text(words).font(Look.text(15, .regular, .subheadline)).foregroundStyle(Look.ink)
                .accessibilityIdentifier("notice")
            Spacer(minLength: 0)
            Button(go, action: act).buttonStyle(CroButton())
        }
        .padding(.horizontal, 16).padding(.top, 8)
        .dynamicTypeSize(...DynamicTypeSize.accessibility1)
    }
}

/// Hears of every touch and takes part in none: a gesture of SwiftUI's own here
/// stopped the buttons behind a row.
private struct Touches: UIViewRepresentable {
    let heard: () -> Void

    func makeUIView(context: Context) -> Ear { Ear() }
    func updateUIView(_ v: Ear, context: Context) { v.heard = heard }

    final class Ear: UIView, UIGestureRecognizerDelegate {
        var heard: () -> Void = {}
        private lazy var listener: UIGestureRecognizer = {
            let g = UITapGestureRecognizer()
            g.delegate = self
            return g
        }()

        override func willMove(toWindow new: UIWindow?) {
            super.willMove(toWindow: new)
            window?.removeGestureRecognizer(listener)
            new?.addGestureRecognizer(listener)
        }

        func gestureRecognizer(_ g: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
            heard()
            return false
        }
    }
}

/// With our own header in place of the system's bar, the system stops the swipe
/// from the edge. This gives it back, and only that: the gesture, how it's
/// cancelled and what it shows stay the system's.
private struct SwipeBack: UIViewControllerRepresentable {
    func makeUIViewController(context: Context) -> Finder { Finder() }
    func updateUIViewController(_ c: Finder, context: Context) {}

    final class Finder: UIViewController, UIGestureRecognizerDelegate {
        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            navigationController?.interactivePopGestureRecognizer?.delegate = self
            navigationController?.interactivePopGestureRecognizer?.isEnabled = true
        }
        func gestureRecognizerShouldBegin(_ g: UIGestureRecognizer) -> Bool {
            (navigationController?.viewControllers.count ?? 0) > 1
        }
    }
}
