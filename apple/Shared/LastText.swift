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
