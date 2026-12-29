// Sites and sign-in names in Apple's list, for suggestions above the keyboard.
// Never a password: the phone asks our extension for that.
import AuthenticationServices

@MainActor
enum Suggestions {
    private static let off = "suggestions-off"
    private static var last: [String]?
    private static var seen: (list: UInt, gives: Bool)?

    static var isOn: Bool {
        get { !UserDefaults.standard.bool(forKey: off) }
        set { UserDefaults.standard.set(!newValue, forKey: off); last = nil; seen = nil }
    }

    /// Whether the person lets Vault fill in, in the iPhone's own settings.
    static func areAllowed() async -> Bool {
        let yes = await ASCredentialIdentityStore.shared.state().isEnabled
        if yes, wasRefused { again() }
        return yes
    }

    /// Our list didn't get to Apple's, since filling was off.
    private static var wasRefused = false

    private static func again() { last = nil; seen = nil; wasRefused = false }

    /// Has the iPhone ask for that. It waits a while before it asks again.
    static func allow() async -> Bool {
        let yes = await ASSettingsHelper.requestToTurnOnCredentialProviderExtension()
        again()
        return yes
    }

    /// Make Apple's list like ours. It stays when the vault locks.
    static func follow(_ vault: VKVault) {
        guard vault.isUnlocked else { return }
        let gives = isOn && vault.isHeld
        if let seen, seen == (vault.listNumber, gives) { return }
        seen = (vault.listNumber, gives)
        let rows = gives ? vault.loginsToSuggest() : []
        let now = rows.map { "\($0.key) \($0.site) \($0.username) \($0.hasCode) \($0.hasPassword)" }
        guard now != last else { return }
        last = now
        // iOS offers a code only from an app that said which logins have one.
        let all: [any ASCredentialIdentity] = rows.flatMap { r -> [any ASCredentialIdentity] in
            let site = ASCredentialServiceIdentifier(identifier: r.site, type: r.site.contains("/") ? .URL : .domain)
            var gives: [any ASCredentialIdentity] = []
            if r.hasPassword { gives.append(ASPasswordCredentialIdentity(serviceIdentifier: site, user: r.username, recordIdentifier: r.key)) }
            if r.hasCode { gives.append(ASOneTimeCodeCredentialIdentity(serviceIdentifier: site, label: r.username, recordIdentifier: r.key)) }
            return gives
        }
        Task {
            let store = ASCredentialIdentityStore.shared
            guard await store.state().isEnabled else { wasRefused = true; return }
            if all.isEmpty { try? await store.removeAllCredentialIdentities() } else {
                try? await store.replaceCredentialIdentities(all)
            }
        }
    }
}
