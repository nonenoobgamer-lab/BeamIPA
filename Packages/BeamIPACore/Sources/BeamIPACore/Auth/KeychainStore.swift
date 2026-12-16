import Foundation
import Security

/// Persisted signing certificate + private key (.p12) stored in the macOS Keychain.
public struct StoredSigningIdentity: Codable, Sendable, Equatable {
    public let teamID: String
    public let commonName: String
    public let p12Data: Data
    public let password: String
    public let createdAt: Date

    public init(
        teamID: String,
        commonName: String,
        p12Data: Data,
        password: String,
        createdAt: Date = Date()
    ) {
        self.teamID = teamID
        self.commonName = commonName
        self.p12Data = p12Data
        self.password = password
        self.createdAt = createdAt
    }
}

/// Keychain storage for Apple ID GrandSlam sessions and Personal Team `.p12` signing identities.
public struct BeamIPAKeychainStore: Sendable {
    public let service: String

    public init(service: String = "com.airsign.credentials") {
        self.service = service
    }

    private static let sessionAccount = "apple-developer-session"

    public func saveSession(_ session: AppleDeveloperSession) throws {
        let data = try JSONEncoder().encode(session)
        try saveGenericPassword(data: data, account: Self.sessionAccount)
    }

    public func loadSession() throws -> AppleDeveloperSession? {
        guard let data = try loadGenericPassword(account: Self.sessionAccount) else {
            return nil
        }
        return try JSONDecoder().decode(AppleDeveloperSession.self, from: data)
    }

    public func deleteSession() throws {
        try deleteGenericPassword(account: Self.sessionAccount)
    }

    public func saveSigningIdentity(_ identity: StoredSigningIdentity) throws {
        let data = try JSONEncoder().encode(identity)
        try saveGenericPassword(data: data, account: "signing-identity-\(identity.teamID)")
    }

    public func loadSigningIdentity(teamID: String) throws -> StoredSigningIdentity? {
        guard let data = try loadGenericPassword(account: "signing-identity-\(teamID)") else {
            return nil
        }
        return try JSONDecoder().decode(StoredSigningIdentity.self, from: data)
    }

    public func deleteSigningIdentity(teamID: String) throws {
        try deleteGenericPassword(account: "signing-identity-\(teamID)")
    }

    // MARK: - SecItem Helpers

    private func saveGenericPassword(data: Data, account: String) throws {
        try deleteGenericPassword(account: account)

        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlock,
        ]
        let status = SecItemAdd(query as CFDictionary, nil)
        guard status == errSecSuccess else {
            throw BeamIPAError.ioError("Keychain save failed for \(account) (OSStatus \(status)).")
        }
    }

    private func loadGenericPassword(account: String) throws -> Data? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        if status == errSecItemNotFound {
            return nil
        }
        guard status == errSecSuccess else {
            throw BeamIPAError.ioError("Keychain read failed for \(account) (OSStatus \(status)).")
        }
        return item as? Data
    }

    private func deleteGenericPassword(account: String) throws {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw BeamIPAError.ioError("Keychain delete failed for \(account) (OSStatus \(status)).")
        }
    }
}
