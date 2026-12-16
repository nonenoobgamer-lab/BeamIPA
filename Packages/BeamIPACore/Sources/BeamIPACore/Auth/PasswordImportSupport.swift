import Foundation
import Security

/// A credential entry imported from a password manager CSV export or macOS Keychain.
public struct SavedCredentialEntry: Identifiable, Sendable, Equatable {
    public let id: String
    public let title: String
    public let url: String
    public let username: String
    public let password: String
    public let source: String

    public init(
        id: String = UUID().uuidString,
        title: String,
        url: String,
        username: String,
        password: String,
        source: String
    ) {
        self.id = id
        self.title = title
        self.url = url
        self.username = username
        self.password = password
        self.source = source
    }

    /// True if the URL or title looks like an Apple ID / iCloud account.
    public var isAppleAccountCandidate: Bool {
        let haystack = "\(title) \(url)".lowercased()
        return haystack.contains("apple.com")
            || haystack.contains("icloud.com")
            || haystack.contains("apple id")
            || haystack.contains("appleid")
    }
}

/// Parses password exports (Apple Passwords, Safari, Chrome, Bitwarden, 1Password CSV)
/// and optionally queries macOS Keychain internet passwords on explicit user action.
public enum PasswordImportSupport {
    /// Parses a UTF-8 CSV exported by Apple Passwords.app (`Title,URL,Username,Password,...`)
    /// or compatible password managers, returning entries sorted with Apple accounts first.
    public static func parseCSV(_ csvText: String, sourceLabel: String = "Passwords CSV") throws -> [SavedCredentialEntry] {
        let rows = parseCSVRows(csvText)
        guard let headerRow = rows.first, !headerRow.isEmpty else {
            throw BeamIPAError.invalidIPA("CSV file is empty.")
        }

        let headers = headerRow.map {
            $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        }

        let userIdx = firstIndex(in: headers, matching: ["username", "login_username", "user", "email", "account"])
        let passIdx = firstIndex(in: headers, matching: ["password", "login_password", "pass"])
        let titleIdx = firstIndex(in: headers, matching: ["title", "name", "service"])
        let urlIdx = firstIndex(in: headers, matching: ["url", "login_uri", "website", "domain", "host"])

        guard let userIdx, let passIdx else {
            throw BeamIPAError.plistError("CSV header must include 'Username' and 'Password' columns.")
        }

        var entries: [SavedCredentialEntry] = []
        for (rowOffset, row) in rows.dropFirst().enumerated() {
            guard userIdx < row.count, passIdx < row.count else { continue }
            let username = row[userIdx].trimmingCharacters(in: .whitespacesAndNewlines)
            let password = row[passIdx]
            guard !username.isEmpty, !password.isEmpty else { continue }

            let title = (titleIdx.flatMap { $0 < row.count ? row[$0] : nil } ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let url = (urlIdx.flatMap { $0 < row.count ? row[$0] : nil } ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)

            entries.append(
                SavedCredentialEntry(
                    id: "\(rowOffset)::\(username)::\(url)",
                    title: title.isEmpty ? (url.isEmpty ? username : url) : title,
                    url: url,
                    username: username,
                    password: password,
                    source: sourceLabel
                )
            )
        }

        return entries.sorted { lhs, rhs in
            if lhs.isAppleAccountCandidate != rhs.isAppleAccountCandidate {
                return lhs.isAppleAccountCandidate && !rhs.isAppleAccountCandidate
            }
            return lhs.title.localizedCaseInsensitiveCompare(rhs.title) == .orderedAscending
        }
    }

    /// Queries macOS Keychain for internet passwords matching Apple authentication domains.
    /// Intended to be invoked only on explicit user action.
    public static func loadAppleKeychainInternetPasswords() -> [SavedCredentialEntry] {
        let query: [String: Any] = [
            kSecClass as String: kSecClassInternetPassword,
            kSecMatchLimit as String: kSecMatchLimitAll,
            kSecReturnAttributes as String: true,
            kSecReturnData as String: true,
        ]
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        guard status == errSecSuccess, let items = result as? [[String: Any]] else {
            return []
        }

        let appleDomains = ["apple.com", "icloud.com", "me.com"]
        var entries: [SavedCredentialEntry] = []

        for (idx, item) in items.enumerated() {
            let server = (item[kSecAttrServer as String] as? String) ?? ""
            let label = (item[kSecAttrLabel as String] as? String) ?? server
            let account = (item[kSecAttrAccount as String] as? String) ?? ""
            guard !account.isEmpty else { continue }

            let combined = "\(server) \(label)".lowercased()
            guard appleDomains.contains(where: { combined.contains($0) }) else {
                continue
            }
            guard let data = item[kSecValueData as String] as? Data,
                  let password = String(data: data, encoding: .utf8),
                  !password.isEmpty else {
                continue
            }

            entries.append(
                SavedCredentialEntry(
                    id: "kc-\(idx)-\(account)-\(server)",
                    title: label.isEmpty ? server : label,
                    url: server,
                    username: account,
                    password: password,
                    source: "macOS Keychain"
                )
            )
        }

        return entries.sorted {
            $0.username.localizedCaseInsensitiveCompare($1.username) == .orderedAscending
        }
    }

    // MARK: - RFC 4180 CSV Parser

    private static func firstIndex(in headers: [String], matching candidates: [String]) -> Int? {
        for candidate in candidates {
            if let idx = headers.firstIndex(of: candidate) {
                return idx
            }
        }
        return nil
    }

    private static func parseCSVRows(_ input: String) -> [[String]] {
        var rows: [[String]] = []
        var currentRow: [String] = []
        var currentField = ""
        var inQuotes = false

        let scalars = Array(input.unicodeScalars)
        var i = 0
        while i < scalars.count {
            let scalar = scalars[i]
            if inQuotes {
                if scalar == "\"" {
                    if i + 1 < scalars.count, scalars[i + 1] == "\"" {
                        currentField.append("\"")
                        i += 1
                    } else {
                        inQuotes = false
                    }
                } else {
                    currentField.unicodeScalars.append(scalar)
                }
            } else {
                switch scalar {
                case "\"":
                    inQuotes = true
                case ",":
                    currentRow.append(currentField)
                    currentField = ""
                case "\r":
                    if i + 1 < scalars.count, scalars[i + 1] == "\n" {
                        i += 1
                    }
                    currentRow.append(currentField)
                    rows.append(currentRow)
                    currentRow = []
                    currentField = ""
                case "\n":
                    currentRow.append(currentField)
                    rows.append(currentRow)
                    currentRow = []
                    currentField = ""
                default:
                    currentField.unicodeScalars.append(scalar)
                }
            }
            i += 1
        }

        if !currentField.isEmpty || !currentRow.isEmpty {
            currentRow.append(currentField)
            rows.append(currentRow)
        }

        return rows.filter { row in
            row.contains { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        }
    }
}
