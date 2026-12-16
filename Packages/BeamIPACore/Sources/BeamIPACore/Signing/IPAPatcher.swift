import CryptoKit
import Foundation

/// Unpacks `.ipa` archives, strips non-essential app extensions (`PlugIns/*.appex`),
/// rewrites `CFBundleIdentifier`, embeds `.mobileprovision`, and re-archives clean `.ipa` packages.
public struct IPAPatcher: Sendable {
    public init() {}

    /// Inspects an `.ipa` without modifying it and reports bundle metadata and embedded extensions.
    public func inspectIPA(at ipaURL: URL) throws -> IPAManifest {
        let fileSizeBytes: UInt64 = (try? FileManager.default.attributesOfItem(atPath: ipaURL.path)[.size] as? UInt64) ?? 0
        var shaHex: String? = nil
        if fileSizeBytes > 0 && fileSizeBytes <= 512 * 1024 * 1024, let data = try? Data(contentsOf: ipaURL, options: .mappedIfSafe) {
            let digest = SHA256.hash(data: data)
            shaHex = digest.map { String(format: "%02x", $0) }.joined()
        }

        return try withTemporaryWorkspace { workDir in
            let extractedDir = workDir.appendingPathComponent("extracted", isDirectory: true)
            try extractIPA(at: ipaURL, to: extractedDir)
            let appURL = try locateAppBundle(in: extractedDir)
            return try readManifest(
                appURL: appURL,
                effectiveBundleIDOverride: nil,
                strippedPlugIns: [],
                embeddedProvisioningProfile: FileManager.default.fileExists(
                    atPath: appURL.appendingPathComponent("embedded.mobileprovision").path
                ),
                sha256: shaHex,
                fileSizeBytes: fileSizeBytes
            )
        }
    }

    /// Extracts an `.ipa` to a staged `.app` directory, applies extension stripping,
    /// bundle ID rewriting, and provisioning profile embedding.
    public func prepareAppBundle(
        from ipaURL: URL,
        into workspaceDirectory: URL,
        newBundleID: String? = nil,
        provisioningProfileURL: URL? = nil,
        stripExtensions: Bool = true
    ) throws -> (appURL: URL, manifest: IPAManifest) {
        try extractIPA(at: ipaURL, to: workspaceDirectory)
        let appURL = try locateAppBundle(in: workspaceDirectory)
        let discoveredPlugIns = try listPlugIns(in: appURL)
        var strippedPlugIns: [String] = []

        if stripExtensions {
            strippedPlugIns = try removePlugIns(in: appURL)
        }

        let infoPlistURL = appURL.appendingPathComponent("Info.plist")
        var plist = try readPlist(at: infoPlistURL)
        let originalBundleID = (plist["CFBundleIdentifier"] as? String) ?? ""
        if let newBundleID, !newBundleID.isEmpty {
            plist["CFBundleIdentifier"] = newBundleID
            try writePlist(plist, to: infoPlistURL)
        }

        var hasEmbeddedProfile = FileManager.default.fileExists(
            atPath: appURL.appendingPathComponent("embedded.mobileprovision").path
        )
        if let provisioningProfileURL {
            guard FileManager.default.fileExists(atPath: provisioningProfileURL.path) else {
                throw BeamIPAError.ioError("Provisioning profile not found at \(provisioningProfileURL.path)")
            }
            let destProfile = appURL.appendingPathComponent("embedded.mobileprovision")
            if FileManager.default.fileExists(atPath: destProfile.path) {
                try FileManager.default.removeItem(at: destProfile)
            }
            try FileManager.default.copyItem(at: provisioningProfileURL, to: destProfile)
            hasEmbeddedProfile = true
        }

        let manifest = try readManifest(
            appURL: appURL,
            originalBundleIDOverride: originalBundleID,
            effectiveBundleIDOverride: newBundleID ?? originalBundleID,
            strippedPlugIns: strippedPlugIns,
            embeddedProvisioningProfile: hasEmbeddedProfile,
            discoveredPlugInsOverride: discoveredPlugIns
        )
        return (appURL, manifest)
    }

    /// Produces a patched `.ipa` archive (without signing) ready for `zsign` or inspection.
    public func patchIPA(
        sourceIPA: URL,
        outputIPA: URL,
        newBundleID: String? = nil,
        provisioningProfileURL: URL? = nil,
        stripExtensions: Bool = true
    ) throws -> IPAManifest {
        try withTemporaryWorkspace { workDir in
            let stageDir = workDir.appendingPathComponent("stage", isDirectory: true)
            let (_, manifest) = try prepareAppBundle(
                from: sourceIPA,
                into: stageDir,
                newBundleID: newBundleID,
                provisioningProfileURL: provisioningProfileURL,
                stripExtensions: stripExtensions
            )
            try archiveIPA(from: stageDir, to: outputIPA)
            return manifest
        }
    }

    // MARK: - Archive & Plist Helpers

    public func extractIPA(at ipaURL: URL, to destination: URL) throws {
        guard FileManager.default.fileExists(atPath: ipaURL.path) else {
            throw BeamIPAError.invalidIPA("File does not exist: \(ipaURL.path)")
        }
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
        try runTool(
            executable: "/usr/bin/ditto",
            arguments: ["-xk", ipaURL.path, destination.path]
        )
    }

    public func archiveIPA(from payloadParentDirectory: URL, to outputIPA: URL) throws {
        let payloadDir = payloadParentDirectory.appendingPathComponent("Payload", isDirectory: true)
        guard FileManager.default.fileExists(atPath: payloadDir.path) else {
            throw BeamIPAError.invalidIPA("Missing Payload directory in \(payloadParentDirectory.path)")
        }

        let parent = outputIPA.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
        if FileManager.default.fileExists(atPath: outputIPA.path) {
            try FileManager.default.removeItem(at: outputIPA)
        }

        try runTool(
            executable: "/usr/bin/zip",
            arguments: ["-qry", outputIPA.path, "Payload"],
            currentDirectory: payloadParentDirectory
        )
    }

    public func locateAppBundle(in extractedDirectory: URL) throws -> URL {
        let payloadDir = extractedDirectory.appendingPathComponent("Payload", isDirectory: true)
        guard FileManager.default.fileExists(atPath: payloadDir.path) else {
            throw BeamIPAError.invalidIPA("IPA archive does not contain a Payload/ directory")
        }

        let contents = try FileManager.default.contentsOfDirectory(
            at: payloadDir,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        )
        guard let appURL = contents.first(where: { $0.pathExtension == "app" }) else {
            throw BeamIPAError.invalidIPA("No .app bundle found inside Payload/")
        }
        return appURL
    }

    private func listPlugIns(in appURL: URL) throws -> [String] {
        let pluginsDir = appURL.appendingPathComponent("PlugIns", isDirectory: true)
        guard FileManager.default.fileExists(atPath: pluginsDir.path) else {
            return []
        }
        let items = try FileManager.default.contentsOfDirectory(
            at: pluginsDir,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        )
        return items.map(\.lastPathComponent).sorted()
    }

    private func removePlugIns(in appURL: URL) throws -> [String] {
        let pluginsDir = appURL.appendingPathComponent("PlugIns", isDirectory: true)
        guard FileManager.default.fileExists(atPath: pluginsDir.path) else {
            return []
        }
        let items = try listPlugIns(in: appURL)
        try FileManager.default.removeItem(at: pluginsDir)

        // Watch companion bundles also require extra App IDs if left intact.
        var removed = items
        let watchDir = appURL.appendingPathComponent("Watch", isDirectory: true)
        if FileManager.default.fileExists(atPath: watchDir.path) {
            let watchItems = try FileManager.default.contentsOfDirectory(
                at: watchDir,
                includingPropertiesForKeys: nil,
                options: [.skipsHiddenFiles]
            ).map { "Watch/\($0.lastPathComponent)" }.sorted()
            try FileManager.default.removeItem(at: watchDir)
            removed.append(contentsOf: watchItems)
        }
        return removed
    }

    private func readManifest(
        appURL: URL,
        originalBundleIDOverride: String? = nil,
        effectiveBundleIDOverride: String?,
        strippedPlugIns: [String],
        embeddedProvisioningProfile: Bool,
        discoveredPlugInsOverride: [String]? = nil,
        sha256: String? = nil,
        fileSizeBytes: UInt64 = 0
    ) throws -> IPAManifest {
        let infoPlistURL = appURL.appendingPathComponent("Info.plist")
        let plist = try readPlist(at: infoPlistURL)

        guard let plistBundleID = plist["CFBundleIdentifier"] as? String, !plistBundleID.isEmpty else {
            throw BeamIPAError.plistError("Missing CFBundleIdentifier in \(infoPlistURL.path)")
        }
        let originalBundleID = originalBundleIDOverride ?? plistBundleID

        let displayName = (plist["CFBundleDisplayName"] as? String)
            ?? (plist["CFBundleName"] as? String)
            ?? appURL.deletingPathExtension().lastPathComponent
        let shortVersion = plist["CFBundleShortVersionString"] as? String
        let bundleVersion = plist["CFBundleVersion"] as? String
        let discoveredPlugIns = try discoveredPlugInsOverride ?? listPlugIns(in: appURL)
        let minimumOSVersion = plist["MinimumOSVersion"] as? String
        let usesFileSharing = (plist["UIFileSharingEnabled"] as? Bool) ?? false

        var watchApps: [String] = []
        let watchDir = appURL.appendingPathComponent("Watch", isDirectory: true)
        if FileManager.default.fileExists(atPath: watchDir.path),
           let wItems = try? FileManager.default.contentsOfDirectory(
            at: watchDir,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
           ) {
            watchApps = wItems.map(\.lastPathComponent).filter { $0.hasSuffix(".app") }.sorted()
        }

        var supportedPlatforms: [String] = []
        if let families = plist["UIDeviceFamily"] as? [Int] {
            for fam in families {
                if fam == 1 { supportedPlatforms.append("iPhone") }
                else if fam == 2 { supportedPlatforms.append("iPad") }
                else if fam == 3 { supportedPlatforms.append("Apple TV") }
            }
        }
        if supportedPlatforms.isEmpty, let platArr = plist["CFBundleSupportedPlatforms"] as? [String] {
            supportedPlatforms = platArr
        }

        let extCount = discoveredPlugIns.count + watchApps.count
        var warnings: [String] = []
        if extCount > 0 {
            warnings.append("Contains \(extCount) extension(s)/Watch bundle(s). Stripping saves \(extCount) weekly App ID slot(s).")
        }

        let profileInfo = embeddedProvisioningProfile
            ? ProvisioningProfileParser.parse(fileAt: appURL.appendingPathComponent("embedded.mobileprovision"))
            : nil

        return IPAManifest(
            originalBundleID: originalBundleID,
            effectiveBundleID: effectiveBundleIDOverride ?? plistBundleID,
            displayName: displayName,
            shortVersion: shortVersion,
            bundleVersion: bundleVersion,
            appBundleName: appURL.lastPathComponent,
            discoveredPlugIns: discoveredPlugIns,
            strippedPlugIns: strippedPlugIns,
            embeddedProvisioningProfile: embeddedProvisioningProfile,
            profileCreationDate: profileInfo?.creationDate,
            profileExpirationDate: profileInfo?.expirationDate,
            minimumOSVersion: minimumOSVersion,
            supportedPlatforms: supportedPlatforms,
            watchApps: watchApps,
            usesFileSharing: usesFileSharing,
            sha256: sha256,
            fileSizeBytes: fileSizeBytes,
            estimatedAppIDsStripped: 1,
            estimatedAppIDsUnstripped: 1 + extCount,
            warnings: warnings
        )
    }

    private func readPlist(at url: URL) throws -> [String: Any] {
        guard FileManager.default.fileExists(atPath: url.path) else {
            throw BeamIPAError.plistError("Missing Info.plist at \(url.path)")
        }
        let data = try Data(contentsOf: url)
        let parsed = try PropertyListSerialization.propertyList(from: data, options: [], format: nil)
        guard let dict = parsed as? [String: Any] else {
            throw BeamIPAError.plistError("Info.plist is not a dictionary at \(url.path)")
        }
        return dict
    }

    private func writePlist(_ dict: [String: Any], to url: URL) throws {
        let data = try PropertyListSerialization.data(
            fromPropertyList: dict,
            format: .binary,
            options: 0
        )
        try data.write(to: url, options: .atomic)
    }

    private func withTemporaryWorkspace<T>(_ body: (URL) throws -> T) throws -> T {
        let workDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("BeamIPA-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: workDir, withIntermediateDirectories: true)
        defer {
            try? FileManager.default.removeItem(at: workDir)
        }
        return try body(workDir)
    }

    private func runTool(
        executable: String,
        arguments: [String],
        currentDirectory: URL? = nil
    ) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        if let currentDirectory {
            process.currentDirectoryURL = currentDirectory
        }
        let stderrPipe = Pipe()
        process.standardError = stderrPipe
        process.standardOutput = Pipe()

        try process.run()
        process.waitUntilExit()

        if process.terminationStatus != 0 {
            let errData = stderrPipe.fileHandleForReading.readDataToEndOfFile()
            let errText = String(data: errData, encoding: .utf8) ?? ""
            throw BeamIPAError.commandFailed(
                command: executable,
                exitCode: process.terminationStatus,
                stderr: errText
            )
        }
    }
}
