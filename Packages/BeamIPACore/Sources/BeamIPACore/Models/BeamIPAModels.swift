import Foundation

/// Supported target device platforms for AirSign deployment.
public enum DevicePlatform: String, Codable, Sendable, CaseIterable {
    case tvOS
    case iOS
    case iPadOS
}

/// Live refresh lifecycle state tracked per sideloaded application.
public enum RefreshStatus: Codable, Sendable, Equatable {
    case healthy
    case scheduledDay5
    case retrying36h
    case critical12h
    case expired
    case failed(String)
}

/// Discovered wireless Apple TV or iOS/iPadOS service advertised over Bonjour/mDNS.
public struct DiscoveredDevice: Identifiable, Codable, Sendable, Equatable {
    public let id: String
    public let name: String
    public let serviceType: String
    public let domain: String
    public let interfaceName: String?
    public let discoveredAt: Date

    public init(
        id: String,
        name: String,
        serviceType: String,
        domain: String,
        interfaceName: String? = nil,
        discoveredAt: Date = Date()
    ) {
        self.id = id
        self.name = name
        self.serviceType = serviceType
        self.domain = domain
        self.interfaceName = interfaceName
        self.discoveredAt = discoveredAt
    }

    public var isAppleTVRemotePairing: Bool {
        serviceType == "_remotepairing-manual-pairing._tcp"
    }
}

/// Application record retrieved via `com.apple.mobile.installation_proxy` (`instproxy_browse`)
/// or CoreDevice (`xcrun devicectl device info apps`).
public struct DeviceAppRecord: Codable, Sendable, Equatable {
    public let bundleID: String
    public let displayName: String
    public let shortVersion: String?
    public let bundleVersion: String?
    public let signerIdentity: String?
    public let isDeveloperSigned: Bool?
    public let isProfileValidated: Bool?
    public let hasAppStoreReceipt: Bool
    public let creationDate: Date?
    public let expirationDate: Date?

    public init(
        bundleID: String,
        displayName: String,
        shortVersion: String? = nil,
        bundleVersion: String? = nil,
        signerIdentity: String? = nil,
        isDeveloperSigned: Bool? = nil,
        isProfileValidated: Bool? = nil,
        hasAppStoreReceipt: Bool = false,
        creationDate: Date? = nil,
        expirationDate: Date? = nil
    ) {
        self.bundleID = bundleID
        self.displayName = displayName
        self.shortVersion = shortVersion
        self.bundleVersion = bundleVersion
        self.signerIdentity = signerIdentity
        self.isDeveloperSigned = isDeveloperSigned
        self.isProfileValidated = isProfileValidated
        self.hasAppStoreReceipt = hasAppStoreReceipt
        self.creationDate = creationDate
        self.expirationDate = expirationDate
    }

    public func withProfileDates(creationDate: Date?, expirationDate: Date?) -> DeviceAppRecord {
        DeviceAppRecord(
            bundleID: bundleID,
            displayName: displayName,
            shortVersion: shortVersion,
            bundleVersion: bundleVersion,
            signerIdentity: signerIdentity,
            isDeveloperSigned: isDeveloperSigned,
            isProfileValidated: isProfileValidated,
            hasAppStoreReceipt: hasAppStoreReceipt,
            creationDate: creationDate ?? self.creationDate,
            expirationDate: expirationDate ?? self.expirationDate
        )
    }

    /// Returns true strictly for developer/distribution-signed sideloaded apps
    /// (excluding App Store purchases, TestFlight builds, App Clips, and Apple system apps).
    public var isLikelySideloaded: Bool {
        if hasAppStoreReceipt {
            return false
        }
        if bundleID.hasPrefix("com.apple.") && isDeveloperSigned != true {
            return false
        }
        if let isDeveloperSigned {
            return isDeveloperSigned
        }
        guard let signer = signerIdentity?.trimmingCharacters(in: .whitespacesAndNewlines),
              !signer.isEmpty else {
            return isProfileValidated == true
        }
        let sideloadPrefixes = [
            "Apple Development:",
            "iPhone Developer:",
            "Apple Distribution:",
            "iPhone Distribution:",
        ]
        return sideloadPrefixes.contains(where: { signer.hasPrefix($0) })
    }
}

/// Metadata extracted from an `.ipa` package during inspection or patching.
public struct IPAManifest: Codable, Sendable, Equatable {
    public let originalBundleID: String
    public let effectiveBundleID: String
    public let displayName: String
    public let shortVersion: String?
    public let bundleVersion: String?
    public let appBundleName: String
    public let discoveredPlugIns: [String]
    public let strippedPlugIns: [String]
    public let embeddedProvisioningProfile: Bool
    public let profileCreationDate: Date?
    public let profileExpirationDate: Date?
    public let minimumOSVersion: String?
    public let supportedPlatforms: [String]
    public let watchApps: [String]
    public let usesFileSharing: Bool
    public let sha256: String?
    public let fileSizeBytes: UInt64
    public let estimatedAppIDsStripped: Int
    public let estimatedAppIDsUnstripped: Int
    public let warnings: [String]

    public init(
        originalBundleID: String,
        effectiveBundleID: String,
        displayName: String,
        shortVersion: String?,
        bundleVersion: String?,
        appBundleName: String,
        discoveredPlugIns: [String],
        strippedPlugIns: [String],
        embeddedProvisioningProfile: Bool,
        profileCreationDate: Date? = nil,
        profileExpirationDate: Date? = nil,
        minimumOSVersion: String? = nil,
        supportedPlatforms: [String] = [],
        watchApps: [String] = [],
        usesFileSharing: Bool = false,
        sha256: String? = nil,
        fileSizeBytes: UInt64 = 0,
        estimatedAppIDsStripped: Int = 1,
        estimatedAppIDsUnstripped: Int = 1,
        warnings: [String] = []
    ) {
        self.originalBundleID = originalBundleID
        self.effectiveBundleID = effectiveBundleID
        self.displayName = displayName
        self.shortVersion = shortVersion
        self.bundleVersion = bundleVersion
        self.appBundleName = appBundleName
        self.discoveredPlugIns = discoveredPlugIns
        self.strippedPlugIns = strippedPlugIns
        self.embeddedProvisioningProfile = embeddedProvisioningProfile
        self.profileCreationDate = profileCreationDate
        self.profileExpirationDate = profileExpirationDate
        self.minimumOSVersion = minimumOSVersion
        self.supportedPlatforms = supportedPlatforms
        self.watchApps = watchApps
        self.usesFileSharing = usesFileSharing
        self.sha256 = sha256
        self.fileSizeBytes = fileSizeBytes
        self.estimatedAppIDsStripped = estimatedAppIDsStripped
        self.estimatedAppIDsUnstripped = estimatedAppIDsUnstripped
        self.warnings = warnings
    }
}

/// Availability of Phase 1 native binary dependencies built into `Vendor/`.
public struct DependencyStatus: Sendable, Equatable {
    public let zsignPath: String?
    public let ideviceLibraryPath: String?
    public let ideviceHeaderPath: String?
    public let isIDeviceFFICompiledIn: Bool

    public var isZSignReady: Bool { zsignPath != nil }
    public var isIDeviceReady: Bool {
        ideviceLibraryPath != nil && ideviceHeaderPath != nil && isIDeviceFFICompiledIn
    }

    public init(
        zsignPath: String?,
        ideviceLibraryPath: String?,
        ideviceHeaderPath: String?,
        isIDeviceFFICompiledIn: Bool
    ) {
        self.zsignPath = zsignPath
        self.ideviceLibraryPath = ideviceLibraryPath
        self.ideviceHeaderPath = ideviceHeaderPath
        self.isIDeviceFFICompiledIn = isIDeviceFFICompiledIn
    }
}

/// Structured errors across AirSign signing, discovery, auth, and device deployment.
public enum BeamIPAError: Error, LocalizedError, Equatable {
    case missingDependency(String)
    case invalidIPA(String)
    case plistError(String)
    case commandFailed(command: String, exitCode: Int32, stderr: String)
    case anisetteUnavailable(String)
    case authenticationFailed(String)
    case pairingFailed(String)
    case deviceNotPaired(String)
    case guardrailViolation(String)
    case ioError(String)

    public var errorDescription: String? {
        switch self {
        case .missingDependency(let detail):
            return "Missing native dependency: \(detail)"
        case .invalidIPA(let detail):
            return "Invalid IPA archive: \(detail)"
        case .plistError(let detail):
            return "Info.plist processing failed: \(detail)"
        case .commandFailed(let command, let exitCode, let stderr):
            let trimmed = stderr.trimmingCharacters(in: .whitespacesAndNewlines)
            return "\(command) exited with code \(exitCode)\(trimmed.isEmpty ? "" : ": \(trimmed)")"
        case .anisetteUnavailable(let detail):
            return "Native macOS Anisette unavailable: \(detail)"
        case .authenticationFailed(let detail):
            return "Apple ID authentication failed: \(detail)"
        case .pairingFailed(let detail):
            return "Device pairing failed: \(detail)"
        case .deviceNotPaired(let udid):
            return "No pairing record found for device \(udid)"
        case .guardrailViolation(let detail):
            return "Personal Team guardrail exceeded: \(detail)"
        case .ioError(let detail):
            return "File system error: \(detail)"
        }
    }
}
