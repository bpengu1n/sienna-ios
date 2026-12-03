import Foundation
import Security

enum ClientCertificateError: LocalizedError {
    case emptyFile
    case incorrectPassphrase
    case invalidPKCS12(OSStatus)
    case missingIdentity
    case keychainStoreFailed(OSStatus)

    var errorDescription: String? {
        switch self {
        case .emptyFile:
            return "The selected certificate file is empty."
        case .incorrectPassphrase:
            return "Incorrect passphrase for the PKCS#12 file."
        case .invalidPKCS12(let status):
            return "Could not read PKCS#12 file (OSStatus \(status))."
        case .missingIdentity:
            return "No client identity (certificate + private key) was found in the PKCS#12 file."
        case .keychainStoreFailed(let status):
            return "Could not save client identity to Keychain (OSStatus \(status))."
        }
    }
}

@MainActor
final class ClientCertificateStore {
    static let shared = ClientCertificateStore()

    // Keep the original identity lookup for credentials saved by earlier versions.
    private let keychainLabel = "com.bpengu1n.sienna.client-identity"
    private let credentialAccount = "com.bpengu1n.sienna.client-credential"
    private var cachedIdentity: SecIdentity?
    private var cachedCertChain: [SecCertificate] = []

    private init() {}

    func importPKCS12(data: Data, passphrase: String) throws -> String {
        guard !data.isEmpty else {
            throw ClientCertificateError.emptyFile
        }

        let options: [String: Any] = [
            kSecImportExportPassphrase as String: passphrase
        ]
        var rawItems: CFArray?
        let status = SecPKCS12Import(data as CFData, options as CFDictionary, &rawItems)
        if status == errSecAuthFailed {
            throw ClientCertificateError.incorrectPassphrase
        }
        guard status == errSecSuccess else {
            throw ClientCertificateError.invalidPKCS12(status)
        }

        guard let items = rawItems as? [[String: Any]],
              let first = items.first,
              let identityRef = first[kSecImportItemIdentity as String] else {
            throw ClientCertificateError.missingIdentity
        }

        // SecPKCS12Import guarantees kSecImportItemIdentity holds a SecIdentity.
        let identity = identityRef as! SecIdentity
        let chain = (first[kSecImportItemCertChain as String] as? [SecCertificate]) ?? []

        // Validate first and replace the Keychain record before changing the in-memory identity.
        try storeCredential(data: data, passphrase: passphrase)
        cachedIdentity = identity
        cachedCertChain = chain

        return summary(for: identity)
    }

    func loadCredential() -> URLCredential? {
        if let identity = cachedIdentity {
            let certs: [Any]? = cachedCertChain.isEmpty ? nil : cachedCertChain
            return URLCredential(identity: identity, certificates: certs, persistence: .forSession)
        }
        if let stored = loadStoredCredential(),
           let imported = try? importedIdentity(data: stored.data, passphrase: stored.passphrase) {
            cachedIdentity = imported.identity
            cachedCertChain = imported.chain
            let certs: [Any]? = imported.chain.isEmpty ? nil : imported.chain
            return URLCredential(identity: imported.identity, certificates: certs, persistence: .forSession)
        }
        // Older installations stored only an identity, without its certificate chain.
        guard let identity = loadIdentityFromKeychain() else {
            return nil
        }
        cachedIdentity = identity
        return URLCredential(identity: identity, certificates: nil, persistence: .forSession)
    }

    func currentSummary() -> String? {
        _ = loadCredential()
        if let identity = cachedIdentity {
            cachedIdentity = identity
            return summary(for: identity)
        }
        return nil
    }

    func removeIdentity() {
        cachedIdentity = nil
        cachedCertChain = []
        let deleteQuery: [String: Any] = [
            kSecClass as String: kSecClassIdentity,
            kSecAttrLabel as String: keychainLabel
        ]
        SecItemDelete(deleteQuery as CFDictionary)
        SecItemDelete(credentialQuery as CFDictionary)
    }

    // Keeping the PKCS#12 and its passphrase together lets us reconstruct the full chain.
    // Both are stored in a single device-only Keychain item, not in UserDefaults.
    private struct StoredCredential: Codable {
        let data: Data
        let passphrase: String
    }

    private var credentialQuery: [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: credentialAccount,
            kSecAttrAccount as String: credentialAccount
        ]
    }

    private func storeCredential(data: Data, passphrase: String) throws {
        let encoded = try JSONEncoder().encode(StoredCredential(data: data, passphrase: passphrase))
        let attributes: [String: Any] = [kSecValueData as String: encoded]
        // Updating in place preserves the previous credential if replacement fails.
        var status = SecItemUpdate(credentialQuery as CFDictionary, attributes as CFDictionary)
        if status == errSecItemNotFound {
            var query = credentialQuery
            query[kSecValueData as String] = encoded
            query[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            status = SecItemAdd(query as CFDictionary, nil)
        }
        guard status == errSecSuccess else {
            throw ClientCertificateError.keychainStoreFailed(status)
        }
    }

    private func loadStoredCredential() -> StoredCredential? {
        var query = credentialQuery
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data else { return nil }
        return try? JSONDecoder().decode(StoredCredential.self, from: data)
    }

    private func importedIdentity(data: Data, passphrase: String) throws -> (identity: SecIdentity, chain: [SecCertificate]) {
        var rawItems: CFArray?
        let options = [kSecImportExportPassphrase as String: passphrase]
        let status = SecPKCS12Import(data as CFData, options as CFDictionary, &rawItems)
        guard status == errSecSuccess else { throw ClientCertificateError.invalidPKCS12(status) }
        guard let first = (rawItems as? [[String: Any]])?.first,
              let identity = first[kSecImportItemIdentity as String] else {
            throw ClientCertificateError.missingIdentity
        }
        return (identity as! SecIdentity, (first[kSecImportItemCertChain as String] as? [SecCertificate]) ?? [])
    }

    private func loadIdentityFromKeychain() -> SecIdentity? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassIdentity,
            kSecAttrLabel as String: keychainLabel,
            kSecReturnRef as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        guard status == errSecSuccess, let ref = result else {
            return nil
        }
        return (ref as! SecIdentity)
    }

    private func summary(for identity: SecIdentity) -> String {
        var cert: SecCertificate?
        let status = SecIdentityCopyCertificate(identity, &cert)
        if status == errSecSuccess, let cert, let subject = SecCertificateCopySubjectSummary(cert) as String? {
            return subject
        }
        return "Imported Client Certificate"
    }
}
