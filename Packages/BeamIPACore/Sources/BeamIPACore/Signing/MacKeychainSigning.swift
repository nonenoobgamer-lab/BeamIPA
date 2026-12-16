import Foundation

/// Code-signing certificate identity available inside the macOS Keychain (`security find-identity`).
public struct KeychainSigningIdentity: Sendable, Equatable, Identifiable, Hashable {
    public var id: String { sha1 }
    public let sha1: String
    public let commonName: String

    public init(sha1: String, commonName: String) {
        self.sha1 = sha1
        self.commonName = commonName
    }
}

/// Discovers Xcode / Apple Development identities in the macOS Keychain and signs bundles using `/usr/bin/codesign`.
public enum MacKeychainSigning {
    /// Lists valid code-signing identities currently available in the macOS Keychain.
    public static func listValidIdentities() -> [KeychainSigningIdentity] {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/security")
        process.arguments = ["find-identity", "-v", "-p", "codesigning"]
        let outPipe = Pipe()
        process.standardOutput = outPipe
        process.standardError = Pipe()
        do {
            try process.run()
            process.waitUntilExit()
        } catch {
            return []
        }
        let data = outPipe.fileHandleForReading.readDataToEndOfFile()
        let text = String(data: data, encoding: .utf8) ?? ""
        return parseFindIdentityOutput(text)
    }

    /// Parses stdout from `security find-identity -v -p codesigning`.
    public static func parseFindIdentityOutput(_ output: String) -> [KeychainSigningIdentity] {
        let pattern = #"^\s*\d+\)\s+([0-9A-Fa-f]{40})\s+\"([^\"]+)\""#
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.anchorsMatchLines]) else {
            return []
        }
        let ns = output as NSString
        let matches = regex.matches(in: output, range: NSRange(location: 0, length: ns.length))
        var seen = Set<String>()
        var identities: [KeychainSigningIdentity] = []

        for match in matches {
            guard match.numberOfRanges == 3 else { continue }
            let sha1 = ns.substring(with: match.range(at: 1)).uppercased()
            let name = ns.substring(with: match.range(at: 2))
            guard seen.insert(sha1).inserted else { continue }
            identities.append(KeychainSigningIdentity(sha1: sha1, commonName: name))
        }

        // Prioritize Apple Development certificates first.
        return identities.sorted { lhs, rhs in
            let lhsDev = lhs.commonName.hasPrefix("Apple Development:") || lhs.commonName.hasPrefix("iPhone Developer:")
            let rhsDev = rhs.commonName.hasPrefix("Apple Development:") || rhs.commonName.hasPrefix("iPhone Developer:")
            if lhsDev != rhsDev {
                return lhsDev
            }
            return lhs.commonName < rhs.commonName
        }
    }

    /// Finds the best matching Keychain signing identity for a given 10-character Team ID,
    /// falling back to the highest-priority Apple Development identity if `teamID` is nil.
    public static func bestIdentity(
        forTeamID teamID: String?,
        in identities: [KeychainSigningIdentity] = listValidIdentities()
    ) -> KeychainSigningIdentity? {
        if let team = teamID?.trimmingCharacters(in: .whitespacesAndNewlines).uppercased(),
           !team.isEmpty {
            let suffix = "(\(team))"
            if let exact = identities.first(where: { $0.commonName.uppercased().contains(suffix) }) {
                return exact
            }
        }
        return identities.first
    }

    /// Re-signs embedded frameworks/dylibs and the main `.app` bundle using macOS `codesign`.
    public static func signAppBundle(
        at appURL: URL,
        identityIdentifier: String,
        entitlementsURL: URL
    ) throws -> String {
        var logs: [String] = []

        // Sign nested frameworks and dylibs inside Frameworks/ first (deepest-first).
        let frameworksDir = appURL.appendingPathComponent("Frameworks", isDirectory: true)
        if let items = try? FileManager.default.contentsOfDirectory(
            at: frameworksDir,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        ) {
            for item in items.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
                let ext = item.pathExtension.lowercased()
                if ext == "framework" || ext == "dylib" {
                    let log = try runCodesign(
                        arguments: [
                            "--force",
                            "--sign", identityIdentifier,
                            "--timestamp=none",
                            "--generate-entitlement-der",
                            item.path,
                        ]
                    )
                    if !log.isEmpty { logs.append(log) }
                }
            }
        }

        let mainLog = try runCodesign(
            arguments: [
                "--force",
                "--sign", identityIdentifier,
                "--entitlements", entitlementsURL.path,
                "--timestamp=none",
                "--generate-entitlement-der",
                appURL.path,
            ]
        )
        if !mainLog.isEmpty { logs.append(mainLog) }

        return logs.joined(separator: "\n")
    }

    private static func runCodesign(arguments: [String]) throws -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/codesign")
        process.arguments = arguments
        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe

        try process.run()
        process.waitUntilExit()

        let outText = String(data: stdoutPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        let errText = String(data: stderrPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        let combined = [outText, errText]
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .joined(separator: "\n")

        guard process.terminationStatus == 0 else {
            throw BeamIPAError.commandFailed(
                command: "/usr/bin/codesign",
                exitCode: process.terminationStatus,
                stderr: combined
            )
        }
        return combined
    }
}
