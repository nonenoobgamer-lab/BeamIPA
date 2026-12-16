import Foundation

public struct IPABackupEntry: Identifiable, Sendable, Equatable {
    public var id: String { url.path }
    public let url: URL
    public let versionLabel: String
    public let createdAt: Date

    public init(url: URL, versionLabel: String, createdAt: Date) {
        self.url = url
        self.versionLabel = versionLabel
        self.createdAt = createdAt
    }
}

/// Standard Application Support storage layout defined in Section 5 of the AirSign architecture plan.
public struct BeamIPAStoragePaths: Sendable, Equatable {
    public let baseDirectory: URL

    public init(baseDirectory: URL? = nil) {
        if let baseDirectory {
            self.baseDirectory = baseDirectory
        } else {
            let appSupport = FileManager.default.urls(
                for: .applicationSupportDirectory,
                in: .userDomainMask
            ).first ?? FileManager.default.homeDirectoryForCurrentUser
                .appendingPathComponent("Library/Application Support", isDirectory: true)
            self.baseDirectory = appSupport.appendingPathComponent("AirSign", isDirectory: true)
        }
    }

    public var cachedIPAsDirectory: URL {
        baseDirectory.appendingPathComponent("CachedIPAs", isDirectory: true)
    }

    public var ipaBackupsDirectory: URL {
        baseDirectory.appendingPathComponent("IPABackups", isDirectory: true)
    }

    public var profilesDirectory: URL {
        baseDirectory.appendingPathComponent("Profiles", isDirectory: true)
    }

    /// Temporary Phase 1 CLI pairing-record store before Phase 4 migrates records to macOS Keychain.
    public var pairingRecordsDirectory: URL {
        baseDirectory.appendingPathComponent("PairingRecords", isDirectory: true)
    }

    public func cachedIPAURL(for bundleID: String) -> URL {
        cachedIPAsDirectory.appendingPathComponent("\(sanitize(bundleID)).ipa")
    }

    public func ipaBackupsDirectory(for bundleID: String) -> URL {
        ipaBackupsDirectory.appendingPathComponent(sanitize(bundleID), isDirectory: true)
    }

    public func saveIPABackup(
        from existingIPA: URL,
        bundleID: String,
        versionString: String?,
        maxBackups: Int = 3
    ) throws {
        let fm = FileManager.default
        guard fm.fileExists(atPath: existingIPA.path) else { return }
        let dir = ipaBackupsDirectory(for: bundleID)
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)

        let timestamp = Int(Date().timeIntervalSince1970)
        let ver = (versionString?.isEmpty == false ? sanitize(versionString!) : "backup")
        let dest = dir.appendingPathComponent("\(timestamp)__\(ver).ipa")
        if fm.fileExists(atPath: dest.path) {
            try fm.removeItem(at: dest)
        }
        try fm.copyItem(at: existingIPA, to: dest)

        // Prune older backups beyond maxBackups
        let existing = listIPABackups(for: bundleID)
        if existing.count > maxBackups {
            for old in existing.dropFirst(maxBackups) {
                try? fm.removeItem(at: old.url)
            }
        }
    }

    public func listIPABackups(for bundleID: String) -> [IPABackupEntry] {
        let fm = FileManager.default
        let dir = ipaBackupsDirectory(for: bundleID)
        guard let items = try? fm.contentsOfDirectory(
            at: dir,
            includingPropertiesForKeys: [.creationDateKey, .contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) else {
            return []
        }

        let entries: [IPABackupEntry] = items
            .filter { $0.pathExtension.lowercased() == "ipa" }
            .map { url in
                let stem = url.deletingPathExtension().lastPathComponent
                let parts = stem.split(separator: "_", maxSplits: 2, omittingEmptySubsequences: false)
                let versionLabel: String
                if let doubleIdx = stem.range(of: "__") {
                    versionLabel = String(stem[doubleIdx.upperBound...])
                } else if parts.count > 1 {
                    versionLabel = String(parts.last!)
                } else {
                    versionLabel = stem
                }
                let attrs = try? fm.attributesOfItem(atPath: url.path)
                let date = (attrs?[.modificationDate] as? Date) ?? (attrs?[.creationDate] as? Date) ?? Date.distantPast
                return IPABackupEntry(url: url, versionLabel: versionLabel, createdAt: date)
            }
        return entries.sorted { $0.createdAt > $1.createdAt }
    }

    public func profileURL(for bundleID: String) -> URL {
        profilesDirectory.appendingPathComponent("\(sanitize(bundleID)).mobileprovision")
    }

    public func pairingRecordURL(for udid: String) -> URL {
        pairingRecordsDirectory.appendingPathComponent("\(sanitize(udid)).plist")
    }

    public func ensureDirectoriesExist() throws {
        let fm = FileManager.default
        for dir in [baseDirectory, cachedIPAsDirectory, profilesDirectory, pairingRecordsDirectory] {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        }
    }

    private func sanitize(_ value: String) -> String {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: ".-_"))
        return String(value.unicodeScalars.map { allowed.contains($0) ? Character($0) : "_" })
    }
}

/// Cryptographic pairing record captured during wireless 6-digit PIN or USB pairing.
public struct PairingRecord: Codable, Sendable, Equatable {
    public let udid: String
    public let deviceName: String
    public let platform: DevicePlatform
    public let hostAddress: String?
    public let rawRecordData: Data
    public let pairedAt: Date

    public init(
        udid: String,
        deviceName: String,
        platform: DevicePlatform,
        hostAddress: String? = nil,
        rawRecordData: Data,
        pairedAt: Date = Date()
    ) {
        self.udid = udid
        self.deviceName = deviceName
        self.platform = platform
        self.hostAddress = hostAddress
        self.rawRecordData = rawRecordData
        self.pairedAt = pairedAt
    }
}

/// Persistence abstraction for per-UDID pairing records (file-backed in Phase 1, Keychain in Phase 4).
public protocol PairingRecordStoring: Sendable {
    func save(_ record: PairingRecord) throws
    func load(udid: String) throws -> PairingRecord?
    func delete(udid: String) throws
    func listAll() throws -> [PairingRecord]
}

/// File-backed pairing record store for Phase 1 CLI verification.
public struct FilePairingRecordStore: PairingRecordStoring {
    public let paths: BeamIPAStoragePaths

    public init(paths: BeamIPAStoragePaths = BeamIPAStoragePaths()) {
        self.paths = paths
    }

    public func save(_ record: PairingRecord) throws {
        try paths.ensureDirectoriesExist()
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        let data = try encoder.encode(record)
        try data.write(to: paths.pairingRecordURL(for: record.udid), options: .atomic)
    }

    public func load(udid: String) throws -> PairingRecord? {
        let url = paths.pairingRecordURL(for: udid)
        guard FileManager.default.fileExists(atPath: url.path) else {
            return nil
        }
        let data = try Data(contentsOf: url)
        return try PropertyListDecoder().decode(PairingRecord.self, from: data)
    }

    public func delete(udid: String) throws {
        let url = paths.pairingRecordURL(for: udid)
        if FileManager.default.fileExists(atPath: url.path) {
            try FileManager.default.removeItem(at: url)
        }
    }

    public func listAll() throws -> [PairingRecord] {
        let dir = paths.pairingRecordsDirectory
        guard FileManager.default.fileExists(atPath: dir.path) else {
            return []
        }
        let files = try FileManager.default.contentsOfDirectory(
            at: dir,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        ).filter { $0.pathExtension == "plist" }

        let decoder = PropertyListDecoder()
        return try files.map { url in
            let data = try Data(contentsOf: url)
            return try decoder.decode(PairingRecord.self, from: data)
        }
        .sorted { $0.udid < $1.udid }
    }
}
