import Foundation

/// Metadata parsed from an Apple `.mobileprovision` CMS/plist file.
public struct ProvisioningProfileInfo: Sendable, Equatable {
    public let creationDate: Date?
    public let expirationDate: Date?
    public let teamName: String?
    public let teamID: String?
    public let applicationIdentifier: String?
    public let provisionedDeviceUDIDs: [String]
    public let developerCertificates: [Data]

    public init(
        creationDate: Date?,
        expirationDate: Date?,
        teamName: String?,
        teamID: String?,
        applicationIdentifier: String?,
        provisionedDeviceUDIDs: [String],
        developerCertificates: [Data] = []
    ) {
        self.creationDate = creationDate
        self.expirationDate = expirationDate
        self.teamName = teamName
        self.teamID = teamID
        self.applicationIdentifier = applicationIdentifier
        self.provisionedDeviceUDIDs = provisionedDeviceUDIDs
        self.developerCertificates = developerCertificates
    }

    /// Returns whether this profile's `application-identifier` covers `bundleID`, and whether it is an exact match.
    public func matchSpecificity(for bundleID: String) -> Int? {
        guard let appID = applicationIdentifier, !appID.isEmpty else {
            return nil
        }
        // Format is typically "<TEAMID>.<bundleID>" or "<TEAMID>.*"
        let stripped: String
        if let dotIndex = appID.firstIndex(of: ".") {
            stripped = String(appID[appID.index(after: dotIndex)...])
        } else {
            stripped = appID
        }

        if stripped == bundleID {
            return 3
        }
        if stripped.hasSuffix(".*") {
            let prefix = String(stripped.dropLast(1))
            if bundleID.hasPrefix(prefix) {
                return 2
            }
        }
        if stripped == "*" {
            return 1
        }
        return nil
    }
}

/// Local `.mobileprovision` file paired with its parsed metadata.
public struct LocalProvisioningProfile: Sendable, Equatable, Identifiable {
    public var id: String { url.path }
    public let url: URL
    public let info: ProvisioningProfileInfo

    public init(url: URL, info: ProvisioningProfileInfo) {
        self.url = url
        self.info = info
    }
}

/// Parses `.mobileprovision` files and looks up cached profiles on disk for expiry inspection.
public enum ProvisioningProfileParser {
    public static func parse(fileAt url: URL) -> ProvisioningProfileInfo? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return parse(data: data)
    }

    public static func parse(data: Data) -> ProvisioningProfileInfo? {
        guard let startTag = "<plist".data(using: .utf8),
              let endTag = "</plist>".data(using: .utf8),
              let startRange = data.range(of: startTag),
              let endRange = data.range(of: endTag, options: [], in: startRange.lowerBound..<data.endIndex) else {
            return nil
        }

        let plistData = data[startRange.lowerBound..<endRange.upperBound]
        guard let dict = (try? PropertyListSerialization.propertyList(
            from: Data(plistData),
            options: [],
            format: nil
        )) as? [String: Any] else {
            return nil
        }

        let entitlements = dict["Entitlements"] as? [String: Any]
        let teamID = (dict["TeamIdentifier"] as? [String])?.first
            ?? (entitlements?["com.apple.developer.team-identifier"] as? String)

        return ProvisioningProfileInfo(
            creationDate: dict["CreationDate"] as? Date,
            expirationDate: dict["ExpirationDate"] as? Date,
            teamName: dict["TeamName"] as? String,
            teamID: teamID,
            applicationIdentifier: entitlements?["application-identifier"] as? String,
            provisionedDeviceUDIDs: (dict["ProvisionedDevices"] as? [String]) ?? [],
            developerCertificates: (dict["DeveloperCertificates"] as? [Data]) ?? []
        )
    }

    /// Extracts the `Entitlements` dictionary from a `.mobileprovision` file as XML plist bytes for `codesign --entitlements`.
    public static func extractEntitlementsXML(fromProfileAt url: URL) throws -> Data {
        let data = try Data(contentsOf: url)
        guard let startTag = "<plist".data(using: .utf8),
              let endTag = "</plist>".data(using: .utf8),
              let startRange = data.range(of: startTag),
              let endRange = data.range(of: endTag, options: [], in: startRange.lowerBound..<data.endIndex) else {
            throw BeamIPAError.plistError("Could not find plist payload inside provisioning profile.")
        }
        let plistData = Data(data[startRange.lowerBound..<endRange.upperBound])
        guard let dict = try PropertyListSerialization.propertyList(from: plistData, options: [], format: nil) as? [String: Any],
              let entitlements = dict["Entitlements"] as? [String: Any] else {
            throw BeamIPAError.plistError("Provisioning profile is missing Entitlements dictionary.")
        }
        return try PropertyListSerialization.data(fromPropertyList: entitlements, format: .xml, options: 0)
    }

    /// Picks the most specific profile for `bundleID` (and optional `deviceUDID`), preferring exact bundle matches and newest expiry.
    /// Set `exactOnly` to `true` when resolving per-app expiration dates so shared wildcard (`*`) profiles never leak across unrelated apps.
    public static func bestMatch(
        in profiles: [ProvisioningProfileInfo],
        bundleID: String,
        deviceUDID: String? = nil,
        exactOnly: Bool = false
    ) -> ProvisioningProfileInfo? {
        let candidates = profiles.compactMap { profile -> (specificity: Int, profile: ProvisioningProfileInfo)? in
            guard let specificity = profile.matchSpecificity(for: bundleID) else { return nil }
            if exactOnly && specificity < 3 {
                return nil
            }
            if let deviceUDID, !profile.provisionedDeviceUDIDs.isEmpty,
               !profile.provisionedDeviceUDIDs.contains(deviceUDID) {
                return nil
            }
            return (specificity, profile)
        }
        return candidates.max { lhs, rhs in
            if lhs.specificity != rhs.specificity {
                return lhs.specificity < rhs.specificity
            }
            let lhsExp = lhs.profile.expirationDate ?? .distantPast
            let rhsExp = rhs.profile.expirationDate ?? .distantPast
            return lhsExp < rhsExp
        }?.profile
    }

    /// Lists all readable `.mobileprovision` files across AirSign and Xcode local profile directories.
    public static func listLocalProfiles(
        storagePaths: BeamIPAStoragePaths = BeamIPAStoragePaths()
    ) -> [LocalProvisioningProfile] {
        let fm = FileManager.default
        let home = fm.homeDirectoryForCurrentUser

        let searchDirs: [URL] = [
            storagePaths.profilesDirectory,
            home.appendingPathComponent("Library/Developer/Xcode/UserData/Provisioning Profiles", isDirectory: true),
            home.appendingPathComponent("Library/MobileDevice/Provisioning Profiles", isDirectory: true),
        ]

        var seenPaths = Set<String>()
        var results: [LocalProvisioningProfile] = []

        for dir in searchDirs {
            guard let items = try? fm.contentsOfDirectory(
                at: dir,
                includingPropertiesForKeys: nil,
                options: [.skipsHiddenFiles]
            ) else { continue }

            for item in items where item.pathExtension.lowercased() == "mobileprovision" {
                let path = item.path
                guard seenPaths.insert(path).inserted,
                      let info = parse(fileAt: item) else { continue }
                results.append(LocalProvisioningProfile(url: item, info: info))
            }
        }

        return results.sorted {
            ($0.info.expirationDate ?? .distantPast) > ($1.info.expirationDate ?? .distantPast)
        }
    }

    /// Searches AirSign and Xcode local provisioning profile directories on macOS.
    public static func matchingCachedProfile(
        for bundleID: String,
        deviceUDID: String? = nil,
        storagePaths: BeamIPAStoragePaths = BeamIPAStoragePaths(),
        exactOnly: Bool = false
    ) -> ProvisioningProfileInfo? {
        var parsed: [ProvisioningProfileInfo] = []
        let directURL = storagePaths.profileURL(for: bundleID)
        if let direct = parse(fileAt: directURL) {
            parsed.append(direct)
        }
        for local in listLocalProfiles(storagePaths: storagePaths) where local.url != directURL {
            parsed.append(local.info)
        }
        return bestMatch(in: parsed, bundleID: bundleID, deviceUDID: deviceUDID, exactOnly: exactOnly)
    }
}
