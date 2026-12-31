import SwiftUI

/// iOS remembers the last text that it broke into lines, for as long as the app
/// runs. Without this, that was the title of the entry that was open when the
/// vault locked. So once it's locked, words without meaning take that place.
@MainActor
enum LastText {
    private static var follows: NSObjectProtocol?

    static func follow() {
        guard follows == nil else { return }
        follows = NotificationCenter.default.addObserver(forName: .VKVaultDidLock, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated {
                replace()
                KeyboardMemory.clear()
                // The screens with the entries are taken down after this.
                Task { for _ in 0 ..< 2 { try? await Task.sleep(for: .milliseconds(700)); replace() } }
            }
        }
    }

    /// Long first: its room is used again, and a short text would leave the end
    /// of what was there.
    private static func replace() {
        for n in [120, 40, 8] {
            let words = Text(verbatim: String(repeating: "Vault is locked. ", count: n)).font(Look.text(17))
            _ = UIHostingController(rootView: words).sizeThatFits(in: CGSize(width: 300, height: 100_000))
        }
    }
}

/// The keyboard's suggestions are cleared when Vault locks. An empty field that
/// nobody sees gets the keyboard and gives it back, more often than iOS keeps
/// suggestions. It brings no keys to the screen.
@MainActor
enum KeyboardMemory {
    /// The app's window. The filling extension has none to give, and ends soon.
    static var window: (() -> UIWindow?)?
    /// Whether the vault is open again.
    static var isOpen: (() -> Bool)?
    private static var clears = false

    static func clear() {
        guard !clears, let window else { return }
        #if DEBUG
        if ProcessInfo.processInfo.environment["VAULT_KEEPS"] == "1" { return }
        #endif
        clears = true
        Task {
            defer { clears = false }
            try? await Task.sleep(for: .milliseconds(500))
            guard isOpen?() != true, let window = window() else { return }
            let before = holder(in: window)
            let field = UITextField(frame: CGRect(x: 0, y: 0, width: 1, height: 1))
            field.alpha = 0.02
            field.autocorrectionType = .no
            field.isAccessibilityElement = false
            field.inputView = UIView()
            field.inputAssistantItem.leadingBarButtonGroups = []
            field.inputAssistantItem.trailingBarButtonGroups = []
            window.addSubview(field)
            var got = 0, gave = 0
            let from = Date()
            for _ in 0 ..< 30 where isOpen?() != true {
                if field.becomeFirstResponder() { got += 1 }
                try? await Task.sleep(for: .milliseconds(20))
                if field.resignFirstResponder() { gave += 1 }
            }
            #if DEBUG
            if let file = ProcessInfo.processInfo.environment["VAULT_ALONE"] {
                try? "got \(got), gave \(gave), in \(Date().timeIntervalSince(from)) s, had \(before.map { String(describing: type(of: $0)) } ?? "nothing")".write(toFile: file + ".clear", atomically: true, encoding: .utf8)
            }
            #endif
            field.removeFromSuperview()
            // Someone was about to type the passphrase.
            if before?.window != nil { before?.becomeFirstResponder() }
        }
    }

    private static func holder(in view: UIView) -> UIView? {
        view.isFirstResponder ? view : view.subviews.lazy.compactMap { holder(in: $0) }.first
    }
}
