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

    private let keychainLabel = "com.bpengu1n.sienna.client-identity"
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

        try storeInKeychain(identity: identity)
        cachedIdentity = identity
        cachedCertChain = chain

        return summary(for: identity)
    }

    func loadCredential() -> URLCredential? {
        if let identity = cachedIdentity {
            let certs: [Any]? = cachedCertChain.isEmpty ? nil : cachedCertChain
            return URLCredential(identity: identity, certificates: certs, persistence: .forSession)
        }
        guard let identity = loadIdentityFromKeychain() else {
            return nil
        }
        cachedIdentity = identity
        return URLCredential(identity: identity, certificates: nil, persistence: .forSession)
    }

    func currentSummary() -> String? {
        if let identity = cachedIdentity ?? loadIdentityFromKeychain() {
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
    }

    private func storeInKeychain(identity: SecIdentity) throws {
        removeIdentity()
        let addQuery: [String: Any] = [
            kSecValueRef as String: identity,
            kSecAttrLabel as String: keychainLabel,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        ]
        let status = SecItemAdd(addQuery as CFDictionary, nil)
        if status == errSecDuplicateItem {
            // Identity already exists in Keychain; keep it usable.
            return
        }
        guard status == errSecSuccess else {
            throw ClientCertificateError.keychainStoreFailed(status)
        }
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
