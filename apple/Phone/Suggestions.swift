// Sites and sign-in names in Apple's list, for suggestions above the keyboard.
// Never a password: the phone asks our extension for that.
import AuthenticationServices

@MainActor
enum Suggestions {
    private static let off = "suggestions-off"
    private static var last: [String] = []

    static var isOn: Bool {
        get { !UserDefaults.standard.bool(forKey: off) }
        set { UserDefaults.standard.set(!newValue, forKey: off); last = [] }
    }

    /// Make Apple's list like ours. It stays when the vault locks.
    static func follow(_ vault: VKVault) {
        guard vault.isUnlocked, !vault.showsDeleted, vault.search.isEmpty else { return }
        let rows = isOn && vault.isHeld ? vault.rows.filter { $0.kind == .login && !$0.isDraft && !$0.site.isEmpty } : []
        let now = rows.map { "\($0.key) \($0.site) \($0.username)" }.sorted()
        guard now != last || now.isEmpty else { return }
        last = now
        let all: [any ASCredentialIdentity] = rows.filter { !$0.username.isEmpty }.map {
            ASPasswordCredentialIdentity(serviceIdentifier: .init(identifier: $0.site, type: $0.site.contains("/") ? .URL : .domain),
                                         user: $0.username, recordIdentifier: $0.key)
        }
        Task {
            let store = ASCredentialIdentityStore.shared
            guard await store.state().isEnabled else { return }
            if all.isEmpty { try? await store.removeAllCredentialIdentities() } else {
                try? await store.replaceCredentialIdentities(all)
            }
        }
    }
}
