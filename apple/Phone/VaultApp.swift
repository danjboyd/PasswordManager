// Vault for the iPhone. VaultKit does the work, as on every other system.
import SwiftUI
import UniformTypeIdentifiers

@main
struct VaultApp: App {
    @StateObject private var model = Model()
    @Environment(\.scenePhase) private var phase

    var body: some Scene {
        WindowGroup {
            ZStack {
                if model.isOpen {
                    Tabs().transition(.identity)
                } else {
                    FirstScreen()
                }
                // What the app switcher would keep a picture of.
                if phase != .active { Cover() }
            }
            .environmentObject(model)
            .tint(Look.focus)
        }
        .onChange(of: phase) { _, now in
            if now == .active { model.vault.tick() }
        }
    }
}

private struct Cover: View {
    var body: some View {
        Rectangle().fill(Family.aubergine.satin).ignoresSafeArea()
            .overlay { Image(systemName: "lock.fill").font(.system(size: 44)).foregroundStyle(Look.on) }
            .accessibilityHidden(true)
    }
}

/// The vault, and when the screens should look at it again.
@MainActor
final class Model: ObservableObject {
    let vault: VKVault
    @Published private(set) var isOpen = false
    @Published private(set) var changes = 0
    private var timer: Timer?

    init() {
        let env = ProcessInfo.processInfo.environment
        let path = env["VAULT_FILE"] ?? VKVault.defaultPath()
        // For the tests: begin with nothing.
        if env["VAULT_FRESH"] != nil, env["VAULT_FILE"] != nil {
            try? FileManager.default.removeItem(atPath: (path as NSString).deletingLastPathComponent)
        }
        vault = VKVault.phone(path: path, name: UIDevice.current.name) { secret in
            UIPasteboard.general.setItems([[UTType.utf8PlainText.identifier: secret]],
                options: [.localOnly: true, .expirationDate: Date(timeIntervalSinceNow: 30)])
            return true
        }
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
            MainActor.assumeIsolated { self?.vault.tick() }
        }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    func look() {
        changes += 1
        if isOpen != vault.isUnlocked { isOpen = vault.isUnlocked }
    }

    /// The other half of an unlocking: the lock timer starts from here.
    func opened() {
        vault.userIsHere()
        look()
    }

    var hasUndo: Bool { vault.messageHasUndo() }
}
