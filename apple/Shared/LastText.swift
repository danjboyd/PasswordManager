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
                LastTyped.replace()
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

/// Trial: ways to make the keyboard forget its last twenty suggestions.
@MainActor
enum LastTyped {
    static var window: (() -> UIWindow?)?

    static func replace() {
        let way = ProcessInfo.processInfo.environment["VAULT_KB"] ?? "0"
        guard way != "0" else { return }
        if way == "C" {
            NotificationCenter.default.post(name: UIApplication.didReceiveMemoryWarningNotification, object: nil)
            return
        }
        Task {
            try? await Task.sleep(for: .milliseconds(500))
            guard let window = window?() else { return }
            let field = UITextField(frame: CGRect(x: 0, y: 0, width: 1, height: 1))
            field.alpha = 0.02
            field.autocorrectionType = .no
            if way != "B" { field.inputView = UIView(); field.inputAssistantItem.leadingBarButtonGroups = []; field.inputAssistantItem.trailingBarButtonGroups = [] }
            window.addSubview(field)
            switch way {
            case "A", "B":                       // letters, with and without the keys on the screen
                field.becomeFirstResponder()
                for _ in 0 ..< 30 { field.insertText("a"); try? await Task.sleep(for: .milliseconds(20)) }
            case "D":                            // only coming and going
                for _ in 0 ..< 30 { field.becomeFirstResponder(); try? await Task.sleep(for: .milliseconds(20)); field.resignFirstResponder() }
            default:                             // E: the text and the cursor change, without typing
                field.becomeFirstResponder()
                for n in 0 ..< 30 {
                    field.text = String(repeating: "a", count: n + 1)
                    field.selectedTextRange = field.textRange(from: field.beginningOfDocument, to: field.beginningOfDocument)
                    try? await Task.sleep(for: .milliseconds(20))
                }
            }
            field.resignFirstResponder()
            field.removeFromSuperview()
        }
    }
}
