import Foundation

/// Output summary produced after stripping, patching, and signing an `.ipa`.
public struct SignedIPAResult: Sendable, Equatable {
    public let signedIPAURL: URL
    public let manifest: IPAManifest
    public let zsignLog: String

    public init(signedIPAURL: URL, manifest: IPAManifest, zsignLog: String) {
        self.signedIPAURL = signedIPAURL
        self.manifest = manifest
        self.zsignLog = zsignLog
    }
}

/// Orchestrates the Phase 1 signing pipeline: extension stripping, bundle patching, and `zsign` signing.
public struct SigningPipeline: Sendable {
    private let patcher: IPAPatcher
    private let zsign: ZSignRunner

    public init(
        patcher: IPAPatcher = IPAPatcher(),
        zsign: ZSignRunner = ZSignRunner()
    ) {
        self.patcher = patcher
        self.zsign = zsign
    }

    public func signIPA(
        sourceIPA: URL,
        outputIPA: URL,
        options: ZSignOptions,
        stripExtensions: Bool = true
    ) throws -> SignedIPAResult {
        _ = try zsign.requireExecutableURL()

        let stageDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("BeamIPA-Sign-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: stageDir, withIntermediateDirectories: true)
        defer {
            try? FileManager.default.removeItem(at: stageDir)
        }

        let (appURL, manifest) = try patcher.prepareAppBundle(
            from: sourceIPA,
            into: stageDir,
            newBundleID: options.bundleID,
            provisioningProfileURL: options.provisioningProfilePath,
            stripExtensions: stripExtensions
        )

        let outputParent = outputIPA.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: outputParent, withIntermediateDirectories: true)

        let log = try zsign.sign(
            inputPath: appURL,
            outputIPA: outputIPA,
            options: options
        )

        return SignedIPAResult(
            signedIPAURL: outputIPA,
            manifest: manifest,
            zsignLog: log
        )
    }

    /// Strips extensions, embeds a `.mobileprovision`, and signs the `.ipa` using a macOS Keychain identity + `codesign`.
    public func signIPAWithKeychainIdentity(
        sourceIPA: URL,
        outputIPA: URL,
        identityIdentifier: String,
        provisioningProfileURL: URL,
        bundleID: String? = nil,
        stripExtensions: Bool = true
    ) throws -> SignedIPAResult {
        let stageDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("BeamIPA-Codesign-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: stageDir, withIntermediateDirectories: true)
        defer {
            try? FileManager.default.removeItem(at: stageDir)
        }

        let (appURL, manifest) = try patcher.prepareAppBundle(
            from: sourceIPA,
            into: stageDir,
            newBundleID: bundleID,
            provisioningProfileURL: provisioningProfileURL,
            stripExtensions: stripExtensions
        )

        let entitlementsData = try ProvisioningProfileParser.extractEntitlementsXML(fromProfileAt: provisioningProfileURL)
        let entitlementsURL = stageDir.appendingPathComponent("entitlements.plist")
        try entitlementsData.write(to: entitlementsURL, options: .atomic)

        let log = try MacKeychainSigning.signAppBundle(
            at: appURL,
            identityIdentifier: identityIdentifier,
            entitlementsURL: entitlementsURL
        )

        try patcher.archiveIPA(from: stageDir, to: outputIPA)

        return SignedIPAResult(
            signedIPAURL: outputIPA,
            manifest: manifest,
            zsignLog: log
        )
    }
}
