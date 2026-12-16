import Foundation

/// Options passed to the `zsign` binary when re-signing an `.app` or `.ipa`.
public struct ZSignOptions: Sendable, Equatable {
    /// Path to signing identity (`.p12` or PEM certificate).
    public let certificatePath: URL
    /// Optional private key PEM path when `certificatePath` is a PEM certificate without embedded key.
    public let privateKeyPath: URL?
    /// Optional password for `.p12` or encrypted private key.
    public let password: String?
    /// Path to `.mobileprovision` profile to embed during signing.
    public let provisioningProfilePath: URL
    /// Optional bundle identifier override written into `Info.plist`.
    public let bundleID: String?
    /// Optional display name override written into `Info.plist`.
    public let displayName: String?
    /// Compression level (0–9) when outputting an `.ipa`.
    public let zipLevel: Int

    public init(
        certificatePath: URL,
        privateKeyPath: URL? = nil,
        password: String? = nil,
        provisioningProfilePath: URL,
        bundleID: String? = nil,
        displayName: String? = nil,
        zipLevel: Int = 6
    ) {
        self.certificatePath = certificatePath
        self.privateKeyPath = privateKeyPath
        self.password = password
        self.provisioningProfilePath = provisioningProfilePath
        self.bundleID = bundleID
        self.displayName = displayName
        self.zipLevel = zipLevel
    }
}

/// Thin Swift wrapper around the compiled universal `zsign` binary.
public struct ZSignRunner: Sendable {
    public let executableURL: URL?

    public init(executableURL: URL? = nil) {
        self.executableURL = executableURL
    }

    /// Resolves `zsign` from explicit override, `AIRSIGN_ZSIGN_PATH`, app bundle helpers, or `Vendor/bin/zsign`.
    public static func resolveExecutableURL(repoRoot: URL? = nil) -> URL? {
        let fm = FileManager.default
        if let envPath = ProcessInfo.processInfo.environment["AIRSIGN_ZSIGN_PATH"],
           fm.isExecutableFile(atPath: envPath) {
            return URL(fileURLWithPath: envPath)
        }

        if let bundled = Bundle.main.url(forAuxiliaryExecutable: "zsign"),
           fm.isExecutableFile(atPath: bundled.path) {
            return bundled
        }

        let helpersZSign = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/zsign")
        if fm.isExecutableFile(atPath: helpersZSign.path) {
            return helpersZSign
        }

        var candidates: [URL] = []
        if let repoRoot {
            candidates.append(repoRoot.appendingPathComponent("Vendor/bin/zsign"))
        }

        let cwd = URL(fileURLWithPath: fm.currentDirectoryPath)
        candidates.append(cwd.appendingPathComponent("Vendor/bin/zsign"))
        candidates.append(cwd.appendingPathComponent("../../Vendor/bin/zsign").standardizedFileURL)

        let sourceBasedRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent() // Signing
            .deletingLastPathComponent() // BeamIPACore
            .deletingLastPathComponent() // Sources
            .deletingLastPathComponent() // BeamIPACore package
            .deletingLastPathComponent() // Packages
            .deletingLastPathComponent() // Repo root
        candidates.append(sourceBasedRoot.appendingPathComponent("Vendor/bin/zsign"))

        return candidates.first { fm.isExecutableFile(atPath: $0.path) }
    }

    /// Resolves the active `zsign` binary path or throws `BeamIPAError.missingDependency`.
    public func requireExecutableURL() throws -> URL {
        if let explicit = executableURL {
            guard FileManager.default.isExecutableFile(atPath: explicit.path) else {
                throw BeamIPAError.missingDependency(
                    "zsign binary is not executable at \(explicit.path). Run Scripts/build-deps.sh --zsign-only."
                )
            }
            return explicit
        }
        guard let resolved = Self.resolveExecutableURL() else {
            throw BeamIPAError.missingDependency(
                "zsign binary not found. Run Scripts/build-deps.sh or set AIRSIGN_ZSIGN_PATH."
            )
        }
        return resolved
    }

    /// Invokes `zsign` to sign `inputPath` (`.ipa` or `.app`) and write the signed `.ipa` to `outputIPA`.
    @discardableResult
    public func sign(
        inputPath: URL,
        outputIPA: URL,
        options: ZSignOptions
    ) throws -> String {
        let binary = try requireExecutableURL()

        var args: [String] = []
        if let privateKeyPath = options.privateKeyPath {
            args.append(contentsOf: ["-c", options.certificatePath.path, "-k", privateKeyPath.path])
        } else {
            args.append(contentsOf: ["-k", options.certificatePath.path])
        }

        if let password = options.password, !password.isEmpty {
            args.append(contentsOf: ["-p", password])
        }

        args.append(contentsOf: ["-m", options.provisioningProfilePath.path])

        if let bundleID = options.bundleID, !bundleID.isEmpty {
            args.append(contentsOf: ["-b", bundleID])
        }

        if let displayName = options.displayName, !displayName.isEmpty {
            args.append(contentsOf: ["-n", displayName])
        }

        args.append(contentsOf: [
            "-z", String(max(0, min(9, options.zipLevel))),
            "-o", outputIPA.path,
            inputPath.path,
        ])

        let process = Process()
        process.executableURL = binary
        process.arguments = args
        process.currentDirectoryURL = FileManager.default.temporaryDirectory

        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe

        try process.run()
        process.waitUntilExit()

        let stdoutText = String(data: stdoutPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        let stderrText = String(data: stderrPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""

        if process.terminationStatus != 0 {
            throw BeamIPAError.commandFailed(
                command: binary.lastPathComponent,
                exitCode: process.terminationStatus,
                stderr: stderrText.isEmpty ? stdoutText : stderrText
            )
        }

        return stdoutText
    }
}
