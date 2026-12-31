// Vault for the iPhone. VaultKit does the work, as on every other system.
import SwiftUI
import UniformTypeIdentifiers

@main
struct VaultApp: App {
    @StateObject private var model = Model()
    @Environment(\.scenePhase) private var phase

    var body: some Scene {
        WindowGroup {
            first
            .environmentObject(model)
            #if DEBUG
            .overlay(alignment: .bottomLeading) { if ProcessInfo.processInfo.environment["VAULT_TIME"] != nil { Stalls() } }
            #endif
            // From the Camera: a page waits for a password. Nothing is done with
            // it until someone unlocks the vault, looks and says so.
            .onOpenURL { model.link = $0 }
            .tint(Look.focus)
            .preferredColorScheme(ProcessInfo.processInfo.environment["VAULT_DARK"] == nil ? nil : .dark)
        }
        .onChange(of: phase) { _, now in
            if now == .active { model.vault.tick() }
            if now == .background { Finishing.start(model.vault) }
        }
    }

    @ViewBuilder private var first: some View {
        #if DEBUG
        // The extension's screen, for the tests: iOS starts the real one.
        if let page = ProcessInfo.processInfo.environment["VAULT_FILL"] { FillTrial(page: page) } else { main }
        #else
        main
        #endif
    }

    @ViewBuilder private var main: some View {
        if model.isOpen { Tabs().transition(.identity) } else { FirstScreen() }
    }
}

#if DEBUG
private struct FillTrial: View {
    let page: String
    @State private var given: Given?
    // Kept: a face makes the app inactive, and this view is made again.
    @State private var vault = VKVault.phone(path: Keeper.path, name: "", copier: { _ in false })

    var body: some View {
        if let given {
            Text(verbatim: "\(given)").accessibilityIdentifier("given")
        } else {
            FillScreen(vault: vault, pages: [page], wants: .password, wanted: nil) { given = $0; vault.lock() }
        }
    }
}
#endif

#if DEBUG
/// For the tests: the longest time without a new picture in the last 6 seconds,
/// in milliseconds, and the memory that the system counts, in megabytes.
/// With VAULT_TYPES it also types that into the first empty field that gets the
/// keyboard, a letter every 150 ms, and then shows the longest time without a
/// picture in the meantime. The test has to keep quiet while that goes on: its
/// questions are answered on this thread, and each one walks the whole list.
private struct Stalls: View {
    @StateObject private var watch = Watch()

    var body: some View {
        HStack(spacing: 4) {
            Text(verbatim: watch.words).accessibilityIdentifier("stalls")
            Text(verbatim: watch.typed).accessibilityIdentifier("typed")
        }
        .font(.system(size: 6)).allowsHitTesting(false)
    }

    @MainActor
    final class Watch: NSObject, ObservableObject {
        @Published var words = "0 0 0"
        @Published var typed = "-"
        private var typing: Double?
        private var begun = false
        private var link: CADisplayLink?
        private var last = CACurrentMediaTime()
        private var worst = [Double](repeating: 0, count: 7)
        private var second = 0

        override init() {
            super.init()
            link = CADisplayLink(target: self, selector: #selector(frame))
            link?.add(to: .main, forMode: .common)
            guard let letters = ProcessInfo.processInfo.environment["VAULT_TYPES"] else { return }
            NotificationCenter.default.addObserver(forName: UITextField.textDidBeginEditingNotification, object: nil, queue: .main) { [weak self] n in
                let field = n.object as? UITextField
                MainActor.assumeIsolated {
                    // Not the field without keys that clears the suggestions.
                    guard let self, let field, field.inputView == nil, !field.isSecureTextEntry, field.text?.isEmpty != false, !self.begun else { return }
                    self.begun = true
                    Task { await self.type(letters, into: field) }
                }
            }
        }

        private func type(_ letters: String, into field: UITextField) async {
            try? await Task.sleep(for: .seconds(4))
            // Three times. Other programs on a shared computer can hold up any
            // letter, but not the same one each time.
            var rounds: [[Int]] = []
            for _ in 0 ..< 3 {
                var each: [Int] = []
                for (i, c) in letters.enumerated() {
                    typing = 0
                    field.insertText(String(c))
                    try? await Task.sleep(for: .milliseconds(i + 1 == letters.count ? 1000 : 150))
                    each.append(Int((typing ?? 0) * 1000))
                }
                rounds.append(each)
                while field.text?.isEmpty == false, rounds.count < 3 { field.deleteBackward() }
                try? await Task.sleep(for: .seconds(1))
            }
            let best = letters.indices.enumerated().map { i, _ in rounds.map { $0[i] }.min() ?? 0 }
            typed = "\(best.max() ?? 0) " + rounds.map { $0.map(String.init).joined(separator: " ") }.joined(separator: " / ")
            typing = nil
        }

        @objc private func frame() {
            let now = CACurrentMediaTime()
            worst[0] = max(worst[0], now - last)
            if let t = typing { typing = max(t, now - last) }
            last = now
            guard Int(now) != second else { return }
            second = Int(now)
            var i = task_vm_info_data_t()
            var n = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
            _ = withUnsafeMutablePointer(to: &i) {
                $0.withMemoryRebound(to: integer_t.self, capacity: Int(n)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &n) }
            }
            words = "\(Int((worst.max() ?? 0) * 1000)) \(i.phys_footprint >> 20) \(i.ledger_phys_footprint_peak >> 20)"
            worst.insert(0, at: 0)
            worst.removeLast()
        }
    }
}
#endif

#if DEBUG
/// What Tabs.walk() needs to use the app where nobody taps.
@MainActor
enum Alone {
    static let new = Notification.Name("alone-new"), save = Notification.Name("alone-save"), search = Notification.Name("alone-search")

    /// Types into one of the fields on the front screen, a letter at a time, and
    /// says how. Through the system's keyboard if it lets us, since that keeps
    /// texts of its own. That's not a public call, so it's only in this build.
    static func type(_ letters: String, into place: Int) async -> String {
        guard let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first,
              var top = scene.keyWindow?.rootViewController else { return "no window" }
        while let p = top.presentedViewController { top = p }
        func fields(_ v: UIView) -> [UITextField] {
            v.isHidden || v.window == nil ? [] : (v as? UITextField).map { [$0] } ?? v.subviews.flatMap(fields)
        }
        let all = fields(top.view).sorted { $0.convert(CGPoint.zero, to: nil).y < $1.convert(CGPoint.zero, to: nil).y }
        guard all.indices.contains(place) else { return "\(all.count) fields" }
        let field = all[place]
        field.becomeFirstResponder()
        try? await Task.sleep(for: .seconds(1))
        let press = NSSelectorFromString("addInputString:"), active = NSSelectorFromString("activeInstance")
        let kind = NSClassFromString("UIKeyboardImpl") as? NSObject.Type
        let keys = kind.flatMap { $0.responds(to: active) ? $0.perform(active)?.takeUnretainedValue() as? NSObject : nil }
        let real = keys?.responds(to: press) == true
        for c in letters {
            if real { _ = keys?.perform(press, with: String(c)) } else { field.insertText(String(c)) }
            try? await Task.sleep(for: .milliseconds(80))
        }
        try? await Task.sleep(for: .milliseconds(500))
        return (real ? "keyboard" : "field") + (field.text == letters ? "" : " WRONG")
    }
}
#endif

/// Hides everything while the app isn't in front, sheets and the keyboard too:
/// the system keeps a picture of the screen for the app switcher.
@MainActor
final class Hiding {
    static let shared = Hiding()
    private var window: UIWindow?

    func follow() {
        let center = NotificationCenter.default
        center.addObserver(forName: UIScene.willDeactivateNotification, object: nil, queue: .main) { n in
            let scene = n.object as? UIWindowScene
            MainActor.assumeIsolated { Hiding.shared.hide(scene) }
        }
        center.addObserver(forName: UIScene.didActivateNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { Hiding.shared.window = nil }
        }
    }

    private func hide(_ scene: UIWindowScene?) {
        guard let scene, window == nil else { return }
        let w = UIWindow(windowScene: scene)
        w.windowLevel = .alert + 1
        w.rootViewController = UIHostingController(rootView: Cover())
        w.isHidden = false
        window = w
    }
}

private struct Cover: View {
    var body: some View {
        Rectangle().fill(Family.aubergine.satin).ignoresSafeArea()
            .overlay { Image(systemName: "lock.fill").font(.system(size: 44)).foregroundStyle(Look.on) }
            .accessibilityHidden(true)
    }
}

/// iOS takes a copied secret off the clipboard by itself, even when Vault isn't
/// running. But Vault's own memory holds what it handed over until something else
/// is copied, so Vault takes that back too.
@MainActor
enum Copied {
    private static var until: Date?
    private static var mark = 0

    static func put(_ secret: String) {
        let end = Date(timeIntervalSinceNow: 30)
        UIPasteboard.general.setItems([[UTType.utf8PlainText.identifier: secret]], options: [.localOnly: true, .expirationDate: end])
        mark = UIPasteboard.general.changeCount
        until = end
    }

    static func tick() {
        // iOS lets only the app in front use the clipboard.
        guard let end = until, end.timeIntervalSinceNow <= 0 || end.timeIntervalSinceNow > 60,
              UIApplication.shared.applicationState == .active else { return }
        until = nil
        let p = UIPasteboard.general
        // What someone copied since then stays. Neither question makes iOS ask.
        if p.changeCount == mark || p.numberOfItems == 0 { p.items = [] }
    }
}

/// The vault, and when the screens should look at it again.
@MainActor
final class Model: ObservableObject {
    let vault: VKVault
    @Published private(set) var isOpen = false
    @Published private(set) var changes = 0
    /// Locked with the button: then it doesn't ask for a face by itself.
    private(set) var lockedByHand = false
    /// What someone who was removed from a vault could see, and which of those
    /// have a new password since.
    @Published var toChange: [String] = []
    @Published var changed: Set<String> = []
    /// A link that waits for the vault to open, and the sheet that it leads to.
    @Published var link: URL?
    @Published var sending: Sending?
    private var timer: Timer?
    private var isQuiet = false
    private var isTicking = false, isLate = false

    init() {
        Hiding.shared.follow()
        LastText.follow()
        let path = Keeper.path
        #if DEBUG
        let env = ProcessInfo.processInfo.environment
        // For the tests: begin with nothing.
        if env["VAULT_FRESH"] == "shared" || (env["VAULT_FRESH"] != nil && env["VAULT_FILE"] != nil) {
            try? FileManager.default.removeItem(atPath: (path as NSString).deletingLastPathComponent)
        }
        link = env["VAULT_LINK"].flatMap { URL(string: $0) }
        #endif
        vault = VKVault.phone(path: path, name: UIDevice.current.name) { secret in
            Copied.put(secret)
            return true
        }
        KeyboardMemory.window = { UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.keyWindow }.first }
        KeyboardMemory.isOpen = { [weak vault] in vault?.isUnlocked ?? false }
        let center = NotificationCenter.default
        for name in [NSNotification.Name.VKVaultDidChange, .VKVaultDidLock] {
            center.addObserver(forName: name, object: vault, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.look() }
            }
        }
        // The phone was locked: its files are closed, so the vault closes too.
        center.addObserver(forName: UIApplication.protectedDataWillBecomeUnavailableNotification,
                           object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.vault.lock() }
        }
        let t = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick(); Copied.tick() }
        }
        RunLoop.main.add(t, forMode: .common)
        timer = t
        followKeyboard()
        #if DEBUG
        if let said = env["VAULT_ALONE"] { Task { await alone(said) } }
        #endif
    }

    #if DEBUG
    /// For apple/Memory/alone.sh: opens with the passphrase in this file, and
    /// locks once there's another one beside it. Nobody has to tap.
    private func alone(_ file: String) async {
        try? await Task.sleep(for: .seconds(2))
        guard let said = try? String(contentsOfFile: file, encoding: .utf8) else { return }
        vault.open(passphrase: said) { [weak self] problem in
            MainActor.assumeIsolated { if problem == nil { self?.opened() } }
        }
        while !FileManager.default.fileExists(atPath: file + ".lock") { try? await Task.sleep(for: .seconds(1)) }
        VKPlantFreed("Planted Freed Kilo")
        lockNow()
    }
    #endif

    /// A message that ran out can wait for the keyboard to go, and so can what a
    /// server sent: drawing the screens under a sheet again took the keyboard
    /// from whoever was typing in it.
    private func followKeyboard() {
        let center = NotificationCenter.default
        center.addObserver(forName: UIResponder.keyboardDidHideNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                if self.isLate { self.look() }
            }
        }
    }

    /// Whether a field has the cursor. Asked of the screen and not counted from
    /// the keyboard's coming and going: with one of those missed, what a server
    /// sent would never show. It's right for a keyboard on a cable too.
    private var types: Bool {
        func has(_ v: UIView) -> Bool { v.isFirstResponder ? v is UITextInput : v.subviews.contains { has($0) } }
        return UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.flatMap { $0.windows }.contains { has($0) }
    }

    private func tick() {
        isTicking = true
        vault.tick()
        // What waited for someone to finish typing.
        if isLate { look() }
        isTicking = false
    }

    /// For what only the screen that's asking shows.
    func quietly(_ act: () -> Void) {
        isQuiet = true
        act()
        isQuiet = false
    }

    func look() {
        if isQuiet { return }
        // Locking never waits.
        if isTicking || vault.isArriving, types, isOpen == vault.isUnlocked { isLate = true; return }
        isLate = false
        changes += 1
        if isOpen != vault.isUnlocked { isOpen = vault.isUnlocked }
        if !isOpen, sending != nil { sending = nil }
        if !isOpen, !toChange.isEmpty { toChange = []; changed = [] }
        Suggestions.follow(vault)
    }

    func lockNow() {
        lockedByHand = true
        vault.lock()
    }

    /// The other half of an unlocking: the lock timer starts from here.
    func opened() {
        lockedByHand = false
        vault.userIsHere()
        look()
    }

    var hasUndo: Bool { vault.messageHasUndo() }
}

/// A change that was made just before leaving the app still goes out: the
/// system gives it half a minute. Later than that nothing is synced, because the
/// vault is locked and its keys are gone. It syncs again when it's opened.
@MainActor
private enum Finishing {
    private static var task = UIBackgroundTaskIdentifier.invalid

    static func start(_ vault: VKVault) {
        let on = vault.connected.filter { $0.state != .signIn }
        guard task == .invalid, vault.isUnlocked, !on.isEmpty else { return }
        task = UIApplication.shared.beginBackgroundTask(withName: "Syncing") { stop() }
        on.forEach { $0.syncNow() }
        Task {
            // A sync says nothing when it ends, but it's rarely longer than this.
            for i in 0..<20 where task != .invalid && vault.isUnlocked {
                try? await Task.sleep(for: .seconds(1))
                if i > 1, vault.connected.allSatisfy({ $0.state == .done }) { break }
                if UIApplication.shared.applicationState == .active { break }
            }
            stop()
        }
    }

    private static func stop() {
        guard task != .invalid else { return }
        UIApplication.shared.endBackgroundTask(task)
        task = .invalid
    }
}
