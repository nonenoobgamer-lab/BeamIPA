import BeamIPACore
import Foundation
import Testing

@Suite("IPA Inspector & Extension Stripper")
struct IPAPatcherTests {
    @Test("Inspects and patches IPA, stripping PlugIns and Watch companions while rewriting Bundle ID")
    func stripExtensionsAndRewriteBundleID() throws {
        let fm = FileManager.default
        let tempRoot = fm.temporaryDirectory.appendingPathComponent("BeamIPA-IPATest-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: tempRoot) }

        let stageDir = tempRoot.appendingPathComponent("fixture", isDirectory: true)
        let appDir = stageDir.appendingPathComponent("Payload/SampleTV.app", isDirectory: true)
        let pluginsDir = appDir.appendingPathComponent("PlugIns/WidgetExtension.appex", isDirectory: true)
        let watchDir = appDir.appendingPathComponent("Watch/Companion.app", isDirectory: true)
        try fm.createDirectory(at: pluginsDir, withIntermediateDirectories: true)
        try fm.createDirectory(at: watchDir, withIntermediateDirectories: true)

        let plist: [String: Any] = [
            "CFBundleIdentifier": "org.original.sampletv",
            "CFBundleDisplayName": "SampleTV",
            "CFBundleShortVersionString": "1.2.0",
            "CFBundleVersion": "42",
        ]
        let plistData = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
        try plistData.write(to: appDir.appendingPathComponent("Info.plist"))
        try Data("widget".utf8).write(to: pluginsDir.appendingPathComponent("WidgetExtension"))
        try Data("watch".utf8).write(to: watchDir.appendingPathComponent("Companion"))

        let profileURL = tempRoot.appendingPathComponent("test.mobileprovision")
        try Data("fake-mobileprovision".utf8).write(to: profileURL)

        let patcher = IPAPatcher()
        let sourceIPA = tempRoot.appendingPathComponent("Source.ipa")
        try patcher.archiveIPA(from: stageDir, to: sourceIPA)

        let inspected = try patcher.inspectIPA(at: sourceIPA)
        #expect(inspected.originalBundleID == "org.original.sampletv")
        #expect(inspected.displayName == "SampleTV")
        #expect(inspected.discoveredPlugIns == ["WidgetExtension.appex"])
        #expect(!inspected.embeddedProvisioningProfile)

        let patchedIPA = tempRoot.appendingPathComponent("Patched.ipa")
        let patchedManifest = try patcher.patchIPA(
            sourceIPA: sourceIPA,
            outputIPA: patchedIPA,
            newBundleID: "com.personal.sampletv",
            provisioningProfileURL: profileURL,
            stripExtensions: true
        )

        #expect(patchedManifest.originalBundleID == "org.original.sampletv")
        #expect(patchedManifest.effectiveBundleID == "com.personal.sampletv")
        #expect(patchedManifest.strippedPlugIns == ["WidgetExtension.appex", "Watch/Companion.app"])
        #expect(patchedManifest.embeddedProvisioningProfile)

        let reinspected = try patcher.inspectIPA(at: patchedIPA)
        #expect(reinspected.originalBundleID == "com.personal.sampletv")
        #expect(reinspected.discoveredPlugIns.isEmpty)
        #expect(reinspected.embeddedProvisioningProfile)
    }
}
