import BeamIPACore
import Foundation
import Testing

@Suite("Personal Team Guardrails & Reconciliation")
struct GuardrailsTests {
    @Test("Pre-expiration refresh tiers trigger at 48h, 36h, 12h, and 0h")
    func refreshUrgencyTiers() {
        let now = Date(timeIntervalSince1970: 1_700_000_000)

        #expect(
            AppleIDGuardrails.evaluateRefreshUrgency(
                expirationDate: now.addingTimeInterval(49 * 3600),
                now: now
            ) == .none
        )
        #expect(
            AppleIDGuardrails.evaluateRefreshUrgency(
                expirationDate: now.addingTimeInterval(48 * 3600),
                now: now
            ) == .silentRefreshDue
        )
        #expect(
            AppleIDGuardrails.evaluateRefreshUrgency(
                expirationDate: now.addingTimeInterval(36 * 3600),
                now: now
            ) == .warningRetry
        )
        #expect(
            AppleIDGuardrails.evaluateRefreshUrgency(
                expirationDate: now.addingTimeInterval(12 * 3600),
                now: now
            ) == .criticalActionRequired
        )
        #expect(
            AppleIDGuardrails.evaluateRefreshUrgency(
                expirationDate: now,
                now: now
            ) == .expired
        )
    }

    @Test("Rolling 7-day App ID window caps at 10 registrations")
    func rollingAppIDQuota() {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let eightDaysAgo = now.addingTimeInterval(-8 * 24 * 3600)
        let recent = (0..<9).map { idx in
            now.addingTimeInterval(-TimeInterval(idx * 3600))
        }

        let dates = [eightDaysAgo] + recent
        #expect(AppleIDGuardrails.remainingAppIDSlots(registrationDates: dates, now: now) == 1)
        #expect(AppleIDGuardrails.remainingAppIDSlots(registrationDates: dates + [now], now: now) == 0)
    }

    @Test("Device 3-app cap blocks new 4th app but allows refreshing an existing app")
    func deviceThreeAppLimit() {
        let active: Set<String> = ["com.example.a", "com.example.b", "com.example.c"]
        #expect(AppleIDGuardrails.canInstallApp(activeBundleIDs: active, targetBundleID: "com.example.b"))
        #expect(!AppleIDGuardrails.canInstallApp(activeBundleIDs: active, targetBundleID: "com.example.d"))
    }

    @Test("Live app reconciliation filters by SignerIdentity and detects deleted apps")
    func liveAppReconciliation() {
        let personalSigner = "Apple Development: user@example.com (TEAM123)"
        let records = [
            DeviceAppRecord(bundleID: "com.apple.TVSettings", displayName: "Settings", signerIdentity: "Apple Software Signing"),
            DeviceAppRecord(bundleID: "com.example.kodi", displayName: "Kodi", signerIdentity: personalSigner),
            DeviceAppRecord(bundleID: "com.example.provenance", displayName: "Provenance", signerIdentity: personalSigner),
        ]

        let result = AppleIDGuardrails.reconcileInstalledApps(
            trackedBundleIDs: ["com.example.kodi", "com.example.deleted"],
            installedRecords: records,
            personalTeamSignerIdentity: personalSigner
        )

        #expect(result.matchingInstalledApps.map(\.bundleID) == ["com.example.kodi", "com.example.provenance"])
        #expect(result.untrackedRemovedBundleIDs == ["com.example.deleted"])
        #expect(result.newlyDiscoveredBundleIDs == ["com.example.provenance"])
    }

    @Test("Previously sideloaded app reconciliation discovers devicectl and third-party developer signers")
    func previouslySideloadedDiscovery() throws {
        let json = """
        {
          "result": {
            "apps": [
              {
                "bundleIdentifier": "com.apple.TVSettings",
                "name": "Settings",
                "version": "1.0",
                "bundleVersion": "1",
                "builtByDeveloper": false,
                "defaultApp": true,
                "internalApp": false
              },
              {
                "bundleIdentifier": "com.disney.disneyplus",
                "name": "Disney+",
                "version": "5.22.0",
                "bundleVersion": "109079",
                "builtByDeveloper": false,
                "defaultApp": false,
                "internalApp": false
              },
              {
                "bundleIdentifier": "com.nuviotv",
                "name": "Nuvio TV",
                "version": "Nuviotvsigned",
                "bundleVersion": "84",
                "builtByDeveloper": true,
                "defaultApp": false,
                "internalApp": false
              }
            ]
          }
        }
        """
        let parsed = try IDeviceService.parseDevicectlAppsJSON(Data(json.utf8))
        let installationProxyExtra = DeviceAppRecord(
            bundleID: "com.altstore.legacy",
            displayName: "Legacy Sideload",
            signerIdentity: "Apple Development: old@example.com (OLDTEAM)"
        )
        let appStoreRecord = DeviceAppRecord(
            bundleID: "com.netflix.Netflix",
            displayName: "Netflix",
            signerIdentity: "Apple iPhone OS Application Signing",
            hasAppStoreReceipt: true
        )
        let testFlightOrAppleOther = DeviceAppRecord(
            bundleID: "com.example.testflightapp",
            displayName: "Beta App",
            signerIdentity: "Apple Distribution: Some Company (ABC)",
            hasAppStoreReceipt: true
        )
        let appleBuiltIn = DeviceAppRecord(
            bundleID: "com.apple.shortcuts",
            displayName: "Shortcuts",
            signerIdentity: "Apple Development: someone"
        )

        let combined = parsed + [installationProxyExtra, appStoreRecord, testFlightOrAppleOther, appleBuiltIn]
        let reconciled = AppleIDGuardrails.reconcileInstalledApps(
            trackedBundleIDs: ["com.example.deleted"],
            installedRecords: combined,
            personalTeamSignerIdentity: "",
            includeAllSideloaded: true
        )

        #expect(reconciled.matchingInstalledApps.map(\.bundleID) == ["com.altstore.legacy", "com.nuviotv"])
        #expect(reconciled.newlyDiscoveredBundleIDs == ["com.altstore.legacy", "com.nuviotv"])
        #expect(reconciled.untrackedRemovedBundleIDs == ["com.example.deleted"])
    }

    @Test("Parses .mobileprovision expiration dates and formats resign countdown")
    func provisioningProfileAndResignCountdown() throws {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let expiry = now.addingTimeInterval(5 * 86_400 + 6 * 3_600)
        let creation = now.addingTimeInterval(-1 * 86_400)
        let formatter = ISO8601DateFormatter()
        formatter.timeZone = TimeZone(secondsFromGMT: 0)

        let xml = """
        JUNK_CMS_HEADER
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
        <plist version="1.0">
        <dict>
            <key>CreationDate</key>
            <date>\(formatter.string(from: creation))</date>
            <key>ExpirationDate</key>
            <date>\(formatter.string(from: expiry))</date>
            <key>TeamName</key>
            <string>Test Personal Team</string>
            <key>TeamIdentifier</key>
            <array><string>TEAM123</string></array>
            <key>Entitlements</key>
            <dict>
                <key>application-identifier</key>
                <string>TEAM123.com.example.demo</string>
            </dict>
        </dict>
        </plist>
        JUNK_CMS_TRAILER
        """

        let info = try #require(ProvisioningProfileParser.parse(data: Data(xml.utf8)))
        #expect(info.teamID == "TEAM123")
        #expect(info.matchSpecificity(for: "com.example.demo") == 3)
        #expect(info.matchSpecificity(for: "com.example.other") == nil)

        #expect(
            AppleIDGuardrails.formatResignSummary(
                expirationDate: expiry,
                hasKnownExpiration: true,
                isInstalledOnDevice: true,
                now: now
            ) == "Resign in 3d 6h • 5d 6h left"
        )
        #expect(
            AppleIDGuardrails.formatResignSummary(
                expirationDate: now.addingTimeInterval(18 * 3_600),
                hasKnownExpiration: true,
                isInstalledOnDevice: true,
                now: now
            ) == "Resign now • 18h left"
        )
        #expect(
            AppleIDGuardrails.formatResignSummary(
                expirationDate: now,
                hasKnownExpiration: false,
                isInstalledOnDevice: true,
                now: now
            ) == "≤7d window • Resign via AirSign to track timer"
        )
    }

    @Test("Parses security find-identity output and extracts profile entitlements XML")
    func keychainIdentityParsingAndProfileEntitlements() throws {
        let sample = """
          1) 0123456789ABCDEF0123456789ABCDEF01234567 "Apple Development: user@example.com (TEAM123456)"
          2) AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA "Developer ID Application: Example Corp (XYZ)"
             2 valid identities found
        """
        let identities = MacKeychainSigning.parseFindIdentityOutput(sample)
        #expect(identities.count == 2)
        #expect(identities.first?.sha1 == "0123456789ABCDEF0123456789ABCDEF01234567")
        #expect(identities.first?.commonName == "Apple Development: user@example.com (TEAM123456)")
        #expect(MacKeychainSigning.bestIdentity(forTeamID: "TEAM123456", in: identities)?.sha1 == "0123456789ABCDEF0123456789ABCDEF01234567")

        let profileXML = """
        CMS_PREFIX
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
        <plist version="1.0">
        <dict>
            <key>Entitlements</key>
            <dict>
                <key>application-identifier</key>
                <string>TEAM123.com.example.demo</string>
                <key>get-task-allow</key>
                <true/>
            </dict>
        </dict>
        </plist>
        CMS_SUFFIX
        """
        let tempProfile = FileManager.default.temporaryDirectory
            .appendingPathComponent("AirSign-ProfileTest-\(UUID().uuidString).mobileprovision")
        try Data(profileXML.utf8).write(to: tempProfile)
        defer { try? FileManager.default.removeItem(at: tempProfile) }

        let extracted = try ProvisioningProfileParser.extractEntitlementsXML(fromProfileAt: tempProfile)
        let extractedStr = String(decoding: extracted, as: UTF8.self)
        #expect(extractedStr.contains("TEAM123.com.example.demo"))
        #expect(extractedStr.contains("get-task-allow"))
    }

    @Test("Parses GitHub Releases JSON and compares semantic versions")
    func githubUpdateCheckerParsingAndComparison() throws {
        #expect(GitHubUpdateChecker.isVersion("v1.0.1", newerThan: "1.0"))
        #expect(GitHubUpdateChecker.isVersion("1.2.0", newerThan: "1.1.9"))
        #expect(!GitHubUpdateChecker.isVersion("1.0.0", newerThan: "1.0"))
        #expect(!GitHubUpdateChecker.isVersion("1.0.0", newerThan: "1.2.0"))

        let json = """
        {
          "tag_name": "v1.2.0",
          "name": "AirSign 1.2.0",
          "body": "Bug fixes and improvements",
          "html_url": "https://github.com/example/AirSign/releases/tag/v1.2.0",
          "published_at": "2026-11-25T12:00:00Z",
          "assets": [
            {
              "name": "AirSign-1.2.0.dmg",
              "browser_download_url": "https://github.com/example/AirSign/releases/download/v1.2.0/AirSign-1.2.0.dmg"
            }
          ]
        }
        """
        let release = try GitHubUpdateChecker.parseReleaseJSON(Data(json.utf8))
        #expect(release.version == "1.2.0")
        #expect(release.downloadURL.absoluteString == "https://github.com/example/AirSign/releases/download/v1.2.0/AirSign-1.2.0.dmg")

        #expect(XcodeProvisioningGenerator.extractTeamID(from: "Apple Development: user@example.com (TEAM123456)") == "TEAM123456")
        #expect(XcodeProvisioningGenerator.extractTeamID(from: "Invalid Name") == nil)
        #expect(XcodeProvisioningGenerator.outputFileName(appName: "Kodi TV", bundleID: "org.xbmc.kodi") == "Kodi-TV-beamipa.mobileprovision")
        #expect(XcodeProvisioningGenerator.outputFileName(appName: "Kodi TV", bundleID: "org.xbmc.kodi", replacingProfileURL: URL(fileURLWithPath: "/tmp/existing-profile.mobileprovision")) == "existing-profile.mobileprovision")
    }
}
