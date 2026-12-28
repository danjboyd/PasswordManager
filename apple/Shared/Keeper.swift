// The key that opens the vault for a face or a finger, and the folder that the
// app shares with its filling extension.
import Foundation
import LocalAuthentication
import Security

enum Keeper {
    /// Shared by the app and the extension: files and keychain.
    static let group = "group.io.github.danjboyd.Vault"

    static var path: String {
        #if DEBUG
        if let p = ProcessInfo.processInfo.environment["VAULT_FILE"] { return p }
        #endif
        guard let folder = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group) else {
            return VKVault.defaultPath()   // unsigned, as in the first tests
        }
        return folder.appendingPathComponent("Vault/Vault.db").path
    }

    /// "Face ID", "Touch ID", or nothing where there is none or it's not set up.
    static var name: String? {
        let c = LAContext()
        guard c.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: nil) else { return nil }
        return c.biometryType == .touchID ? "Touch ID" : "Face ID"
    }

    private static let item: [CFString: Any] = [
        kSecClass: kSecClassGenericPassword,
        kSecAttrService: "io.github.danjboyd.Vault.held",
        kSecAttrAccessGroup: group,
        kSecUseDataProtectionKeychain: true,
    ]

    /// Only this phone has it, only while it has a passcode, and only for the
    /// faces and fingers it knows now: a new one makes the system drop the key.
    static func keep(_ key: NSMutableData) -> Bool {
        defer { key.resetBytes(in: NSRange(location: 0, length: key.length)) }
        drop()
        var new = item
        new[kSecValueData] = key
        #if targetEnvironment(simulator)
        // The simulator has no Secure Enclave and no passcode. `take` asks there.
        new[kSecAttrAccessible] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        #else
        guard let only = SecAccessControlCreateWithFlags(nil, kSecAttrAccessibleWhenPasscodeSetThisDeviceOnly,
                                                         .biometryCurrentSet, nil) else { return false }
        new[kSecAttrAccessControl] = only
        #endif
        return SecItemAdd(new as CFDictionary, nil) == errSecSuccess
    }

    /// Whether the system still has it. It asks nobody.
    static var has: Bool {
        let context = LAContext()
        context.interactionNotAllowed = true
        var ask = item
        ask[kSecUseAuthenticationContext] = context
        return SecItemCopyMatching(ask as CFDictionary, nil) != errSecItemNotFound
    }

    static func drop() { SecItemDelete(item as CFDictionary) }

    /// Why the last question gave nothing, for the simulator's tests.
    nonisolated(unsafe) private(set) static var refused = ""

    /// Shows the system's own question, and gives the key or nothing. The
    /// caller asks for the passphrase then.
    static func take(_ why: String) async -> NSMutableData? {
        let context = LAContext()
        context.localizedFallbackTitle = ""   // the passphrase is on our own screen
        context.localizedReason = why
        #if targetEnvironment(simulator)
        do {
            guard try await context.evaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, localizedReason: why) else { return nil }
        } catch {
            refused = "\(error)"
            return nil
        }
        #endif
        var ask = item
        ask[kSecReturnData] = true
        ask[kSecUseAuthenticationContext] = context
        let query = ask as CFDictionary
        return await Task.detached {
            var found: CFTypeRef?
            let status = SecItemCopyMatching(query, &found)
            guard status == errSecSuccess, let d = found as? Data else { refused = "keychain \(status)"; return nil }
            return NSMutableData(data: d)
        }.value
    }
}
