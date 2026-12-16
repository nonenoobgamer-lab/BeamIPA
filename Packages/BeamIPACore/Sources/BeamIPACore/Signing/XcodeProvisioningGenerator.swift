import Foundation

/// Target platform for Xcode automatic provisioning profile generation.
public enum XcodeProvisioningPlatform: String, CaseIterable, Sendable, Identifiable {
    case iOS = "iOS"
    case tvOS = "tvOS"

    public var id: String { rawValue }

    var sdkName: String {
        switch self {
        case .iOS: return "iphoneos"
        case .tvOS: return "appletvos"
        }
    }

    var genericDestination: String {
        switch self {
        case .iOS: return "generic/platform=iOS"
        case .tvOS: return "generic/platform=tvOS"
        }
    }
}

/// Generates a `.mobileprovision` file using Xcode's own signed-in account via `xcodebuild -allowProvisioningUpdates`.
public enum XcodeProvisioningGenerator {

    /// Extracts the 10-character Apple Team ID from a Keychain identity common name such as
    /// `"Apple Development: Name (TEAMID1234)"`.
    public static func extractTeamID(from commonName: String) -> String? {
        let pattern = #"\(([A-Z0-9]{10})\)\s*$"#
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: commonName, range: NSRange(location: 0, length: (commonName as NSString).length)),
              match.numberOfRanges == 2 else {
            return nil
        }
        return (commonName as NSString).substring(with: match.range(at: 1))
    }

    /// Reads active Xcode Team IDs from `com.apple.dt.Xcode` defaults and local Xcode profiles.
    public static func activeXcodeTeamIDs() -> [String] {
        var teams: [String] = []
        var seen = Set<String>()

        if let xcodeDefaults = UserDefaults(suiteName: "com.apple.dt.Xcode") {
            if let lastTeam = xcodeDefaults.string(forKey: "IDEProvisioningTeamManagerLastSelectedTeamID")?
                .trimmingCharacters(in: .whitespacesAndNewlines).uppercased(),
               lastTeam.count == 10,
               seen.insert(lastTeam).inserted {
                teams.append(lastTeam)
            }
        }

        for profile in ProvisioningProfileParser.listLocalProfiles() {
            if let team = profile.info.teamID?.trimmingCharacters(in: .whitespacesAndNewlines).uppercased(),
               team.count == 10,
               seen.insert(team).inserted {
                teams.append(team)
            }
        }
        return teams
    }

    /// Computes the `.mobileprovision` filename:
    /// - Uses `replacingProfileURL.lastPathComponent` if replacing an existing profile.
    /// - Otherwise uses `<SanitizedAppName>-beamipa.mobileprovision` (or `<bundleID>-beamipa.mobileprovision`).
    public static func outputFileName(
        appName: String?,
        bundleID: String,
        replacingProfileURL: URL? = nil
    ) -> String {
        if let replacing = replacingProfileURL {
            let name = replacing.lastPathComponent
            if !name.isEmpty {
                return name
            }
        }
        let rawBase = (appName?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false)
            ? appName!.trimmingCharacters(in: .whitespacesAndNewlines)
            : bundleID.trimmingCharacters(in: .whitespacesAndNewlines)
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_."))
        let sanitized = rawBase
            .components(separatedBy: allowed.inverted)
            .filter { !$0.isEmpty }
            .joined(separator: "-")
        let base = sanitized.isEmpty ? "app" : sanitized
        if base.lowercased().hasSuffix("-beamipa") {
            return "\(base).mobileprovision"
        }
        return "\(base)-beamipa.mobileprovision"
    }

    /// Generates and caches a `.mobileprovision` file for `bundleID` and `teamID`.
    /// - Parameters:
    ///   - bundleID: Target bundle identifier (e.g. `com.example.myapp`).
    ///   - teamID: 10-character Apple Developer Team ID.
    ///   - appName: Optional app display name used to name `<AppName>-beamipa.mobileprovision` when creating a new file.
    ///   - replacingProfileURL: Optional existing profile URL whose filename should be preserved when replacing.
    ///   - platform: `.iOS` (also covers iPadOS) or `.tvOS`.
    ///   - deviceUDID: Optional connected/paired device UDID so Xcode registers it if needed.
    ///   - storagePaths: AirSign storage paths where the resulting `.mobileprovision` is saved.
    public static func generateProfile(
        bundleID: String,
        teamID: String,
        appName: String? = nil,
        replacingProfileURL: URL? = nil,
        platform: XcodeProvisioningPlatform = .iOS,
        deviceUDID: String? = nil,
        clearCachedXcodeProfiles: Bool = false,
        storagePaths: BeamIPAStoragePaths = BeamIPAStoragePaths()
    ) async throws -> LocalProvisioningProfile {
        let trimmedBundle = bundleID.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedTeam = teamID.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        guard !trimmedBundle.isEmpty else {
            throw BeamIPAError.plistError("Bundle ID is required to generate an Xcode provisioning profile.")
        }
        guard trimmedTeam.count == 10 else {
            throw BeamIPAError.plistError("A 10-character Team ID is required (found '\(trimmedTeam)').")
        }

        let xcodebuildURL = URL(fileURLWithPath: "/usr/bin/xcodebuild")
        guard FileManager.default.isExecutableFile(atPath: xcodebuildURL.path) else {
            throw BeamIPAError.missingDependency("Xcode command-line tools (/usr/bin/xcodebuild) not found.")
        }

        try storagePaths.ensureDirectoriesExist()

        let workDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("BeamIPAXcodeProfile-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: workDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: workDir) }

        let projDir = workDir.appendingPathComponent("BeamIPAProfileStub.xcodeproj", isDirectory: true)
        let srcDir = workDir.appendingPathComponent("Sources", isDirectory: true)
        let derivedDir = workDir.appendingPathComponent("DerivedData", isDirectory: true)
        try FileManager.default.createDirectory(at: projDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: srcDir, withIntermediateDirectories: true)

        try "import Foundation\n".write(
            to: srcDir.appendingPathComponent("main.swift"),
            atomically: true,
            encoding: .utf8
        )

        let pbxproj = buildStubPBXProj(
            bundleID: trimmedBundle,
            teamID: trimmedTeam,
            sdkRoot: platform.sdkName
        )
        try pbxproj.write(
            to: projDir.appendingPathComponent("project.pbxproj"),
            atomically: true,
            encoding: .utf8
        )

        let destination: String
        if let udid = deviceUDID?.trimmingCharacters(in: .whitespacesAndNewlines), !udid.isEmpty {
            destination = "id=\(udid)"
        } else {
            destination = platform.genericDestination
        }

        let args = [
            "-project", projDir.path,
            "-target", "BeamIPAProfileStub",
            "-configuration", "Debug",
            "-sdk", platform.sdkName,
            "-destination", destination,
            "-allowProvisioningUpdates",
            "SYMROOT=\(derivedDir.path)",
            "OBJROOT=\(derivedDir.path)/Intermediates",
            "build",
        ]

        let backedUpProfiles: [(original: URL, backup: URL)]
        if clearCachedXcodeProfiles {
            backedUpProfiles = temporarilyRemoveXcodeCachedProfiles(
                for: trimmedBundle,
                teamID: trimmedTeam,
                backupDirectory: workDir.appendingPathComponent("ProfileBackup", isDirectory: true)
            )
        } else {
            backedUpProfiles = []
        }

        let output: String
        do {
            output = try await runXcodebuild(executable: xcodebuildURL, arguments: args)
        } catch {
            // Restore backed-up profiles if xcodebuild fails (e.g., offline) so existing state isn't lost.
            for item in backedUpProfiles {
                try? FileManager.default.moveItem(at: item.backup, to: item.original)
            }
            throw error
        }

        // Locate embedded.mobileprovision inside the built .app.
        let builtApp = derivedDir
            .appendingPathComponent("Debug-\(platform.sdkName)/BeamIPAProfileStub.app")
        let embeddedProfile = builtApp.appendingPathComponent("embedded.mobileprovision")

        let sourceProfileURL: URL
        if FileManager.default.fileExists(atPath: embeddedProfile.path) {
            sourceProfileURL = embeddedProfile
        } else if let cached = ProvisioningProfileParser.listLocalProfiles(storagePaths: storagePaths).first(where: {
            $0.info.applicationIdentifier?.hasSuffix(trimmedBundle) == true
        }) {
            sourceProfileURL = cached.url
        } else {
            let tail = output.split(separator: "\n").suffix(6).joined(separator: "\n")
            throw BeamIPAError.commandFailed(
                command: "xcodebuild -allowProvisioningUpdates",
                exitCode: 1,
                stderr: tail.isEmpty ? "Xcode did not produce a provisioning profile. Make sure you are signed into Xcode → Settings → Accounts." : tail
            )
        }

        // Find any existing AirSign-stored profile for this bundle ID if replacingProfileURL wasn't explicitly passed.
        let existingStoredProfiles = (try? FileManager.default.contentsOfDirectory(
            at: storagePaths.profilesDirectory,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        ))?.filter { $0.pathExtension.lowercased() == "mobileprovision" } ?? []

        let matchingStored = existingStoredProfiles.filter { url in
            guard let parsed = ProvisioningProfileParser.parse(fileAt: url),
                  let appID = parsed.applicationIdentifier else {
                return false
            }
            return appID == trimmedBundle || appID.hasSuffix(".\(trimmedBundle)")
        }

        let effectiveReplacing = replacingProfileURL ?? matchingStored.first
        let fileName = outputFileName(
            appName: appName,
            bundleID: trimmedBundle,
            replacingProfileURL: effectiveReplacing
        )
        let destURL = storagePaths.profilesDirectory.appendingPathComponent(fileName)

        // Delete any old AirSign-stored profiles for this app (including replacingProfileURL) before writing the new one.
        for oldURL in matchingStored where oldURL.standardizedFileURL != destURL.standardizedFileURL {
            try? FileManager.default.removeItem(at: oldURL)
        }
        if let replacing = replacingProfileURL,
           replacing.standardizedFileURL != destURL.standardizedFileURL,
           replacing.deletingLastPathComponent().standardizedFileURL == storagePaths.profilesDirectory.standardizedFileURL {
            try? FileManager.default.removeItem(at: replacing)
        }
        if FileManager.default.fileExists(atPath: destURL.path) {
            try FileManager.default.removeItem(at: destURL)
        }
        try FileManager.default.copyItem(at: sourceProfileURL, to: destURL)

        guard let info = ProvisioningProfileParser.parse(fileAt: destURL) else {
            throw BeamIPAError.plistError("Generated provisioning profile at \(destURL.path) could not be parsed.")
        }
        return LocalProvisioningProfile(url: destURL, info: info)
    }

    /// Moves any locally cached Xcode `.mobileprovision` files matching `bundleID` (and `teamID`)
    /// into `backupDirectory` so `xcodebuild -allowProvisioningUpdates` fetches a fresh profile.
    private static func temporarilyRemoveXcodeCachedProfiles(
        for bundleID: String,
        teamID: String,
        backupDirectory: URL
    ) -> [(original: URL, backup: URL)] {
        let fm = FileManager.default
        let home = fm.homeDirectoryForCurrentUser
        let xcodeProfileDirs: [URL] = [
            home.appendingPathComponent("Library/MobileDevice/Provisioning Profiles", isDirectory: true),
            home.appendingPathComponent("Library/Developer/Xcode/UserData/Provisioning Profiles", isDirectory: true),
        ]

        var moved: [(original: URL, backup: URL)] = []
        for dir in xcodeProfileDirs {
            guard let items = try? fm.contentsOfDirectory(
                at: dir,
                includingPropertiesForKeys: nil,
                options: [.skipsHiddenFiles]
            ) else { continue }

            for item in items where item.pathExtension.lowercased() == "mobileprovision" {
                guard let info = ProvisioningProfileParser.parse(fileAt: item),
                      info.matchSpecificity(for: bundleID) == 3,
                      info.teamID?.uppercased() == teamID else {
                    continue
                }
                try? fm.createDirectory(at: backupDirectory, withIntermediateDirectories: true)
                let backupURL = backupDirectory.appendingPathComponent("\(UUID().uuidString)-\(item.lastPathComponent)")
                if (try? fm.moveItem(at: item, to: backupURL)) != nil {
                    moved.append((original: item, backup: backupURL))
                }
            }
        }
        return moved
    }

    private static func runXcodebuild(executable: URL, arguments: [String]) async throws -> String {
        try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let proc = Process()
                proc.executableURL = executable
                proc.arguments = arguments
                let outPipe = Pipe()
                let errPipe = Pipe()
                proc.standardOutput = outPipe
                proc.standardError = errPipe

                do {
                    try proc.run()
                } catch {
                    continuation.resume(throwing: error)
                    return
                }

                let outData = outPipe.fileHandleForReading.readDataToEndOfFile()
                let errData = errPipe.fileHandleForReading.readDataToEndOfFile()
                proc.waitUntilExit()

                let combined = (String(data: outData, encoding: .utf8) ?? "") + "\n"
                    + (String(data: errData, encoding: .utf8) ?? "")

                if proc.terminationStatus == 0 {
                    continuation.resume(returning: combined)
                } else {
                    let errorLines = combined
                        .split(separator: "\n")
                        .filter { $0.contains("error:") || $0.contains("Provisioning") || $0.contains("Signing") }
                        .suffix(6)
                        .joined(separator: "\n")
                    continuation.resume(throwing: BeamIPAError.commandFailed(
                        command: "xcodebuild",
                        exitCode: proc.terminationStatus,
                        stderr: errorLines.isEmpty ? String(combined.suffix(600)) : errorLines
                    ))
                }
            }
        }
    }

    private static func buildStubPBXProj(bundleID: String, teamID: String, sdkRoot: String) -> String {
        """
        // !$*UTF8*$!
        {
            archiveVersion = 1;
            classes = {};
            objectVersion = 56;
            objects = {
                111111111111111111111101 /* main.swift */ = {isa = PBXFileReference; lastKnownFileType = sourcecode.swift; name = main.swift; path = Sources/main.swift; sourceTree = "<group>"; };
                111111111111111111111102 /* BeamIPAProfileStub.app */ = {isa = PBXFileReference; explicitFileType = wrapper.application; includeInIndex = 0; path = BeamIPAProfileStub.app; sourceTree = BUILT_PRODUCTS_DIR; };
                111111111111111111111103 /* main.swift in Sources */ = {isa = PBXBuildFile; fileRef = 111111111111111111111101 /* main.swift */; };
                111111111111111111111104 /* Sources */ = {
                    isa = PBXSourcesBuildPhase;
                    buildActionMask = 2147483647;
                    files = (111111111111111111111103 /* main.swift in Sources */,);
                    runOnlyForDeploymentPostprocessing = 0;
                };
                111111111111111111111105 /* Products */ = {
                    isa = PBXGroup;
                    children = (111111111111111111111102 /* BeamIPAProfileStub.app */,);
                    name = Products;
                    sourceTree = "<group>";
                };
                111111111111111111111106 = {
                    isa = PBXGroup;
                    children = (
                        111111111111111111111101 /* main.swift */,
                        111111111111111111111105 /* Products */,
                    );
                    sourceTree = "<group>";
                };
                111111111111111111111107 /* BeamIPAProfileStub */ = {
                    isa = PBXNativeTarget;
                    buildConfigurationList = 111111111111111111111108 /* Build configuration list for PBXNativeTarget */;
                    buildPhases = (111111111111111111111104 /* Sources */,);
                    buildRules = ();
                    dependencies = ();
                    name = BeamIPAProfileStub;
                    productName = BeamIPAProfileStub;
                    productReference = 111111111111111111111102 /* BeamIPAProfileStub.app */;
                    productType = "com.apple.product-type.application";
                };
                111111111111111111111109 /* Project object */ = {
                    isa = PBXProject;
                    buildConfigurationList = 111111111111111111111110 /* Build configuration list for PBXProject */;
                    compatibilityVersion = "Xcode 14.0";
                    developmentRegion = en;
                    hasScannedForEncodings = 0;
                    knownRegions = (en, Base);
                    mainGroup = 111111111111111111111106;
                    productRefGroup = 111111111111111111111105 /* Products */;
                    projectDirPath = "";
                    projectRoot = "";
                    targets = (111111111111111111111107 /* BeamIPAProfileStub */,);
                };
                111111111111111111111111 /* Debug */ = {
                    isa = XCBuildConfiguration;
                    buildSettings = {
                        CODE_SIGN_STYLE = Automatic;
                        DEVELOPMENT_TEAM = "\(teamID)";
                        GENERATE_INFOPLIST_FILE = YES;
                        PRODUCT_BUNDLE_IDENTIFIER = "\(bundleID)";
                        PRODUCT_NAME = "$(TARGET_NAME)";
                        SDKROOT = \(sdkRoot);
                        SWIFT_VERSION = 5.0;
                    };
                    name = Debug;
                };
                111111111111111111111112 /* Debug */ = {
                    isa = XCBuildConfiguration;
                    buildSettings = {
                        SDKROOT = \(sdkRoot);
                    };
                    name = Debug;
                };
                111111111111111111111108 /* Build configuration list for PBXNativeTarget */ = {
                    isa = XCConfigurationList;
                    buildConfigurations = (111111111111111111111111 /* Debug */,);
                    defaultConfigurationIsVisible = 0;
                    defaultConfigurationName = Debug;
                };
                111111111111111111111110 /* Build configuration list for PBXProject */ = {
                    isa = XCConfigurationList;
                    buildConfigurations = (111111111111111111111112 /* Debug */,);
                    defaultConfigurationIsVisible = 0;
                    defaultConfigurationName = Debug;
                };
            };
            rootObject = 111111111111111111111109 /* Project object */;
        }
        """
    }
}
