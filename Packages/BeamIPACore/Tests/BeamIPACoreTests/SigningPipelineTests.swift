import BeamIPACore
import Darwin
import Foundation
import Testing

@Suite("Signing Pipeline & Dependency Checks")
struct SigningPipelineTests {
    @Test("Reports missing zsign cleanly when binary has not been compiled")
    func missingZSignError() throws {
        let fm = FileManager.default
        let tempRoot = fm.temporaryDirectory.appendingPathComponent("AirSign-SignTest-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: tempRoot) }

        let stageDir = tempRoot.appendingPathComponent("fixture", isDirectory: true)
        let appDir = stageDir.appendingPathComponent("Payload/Demo.app", isDirectory: true)
        try fm.createDirectory(at: appDir, withIntermediateDirectories: true)

        let plistData = try PropertyListSerialization.data(
            fromPropertyList: ["CFBundleIdentifier": "com.example.demo"],
            format: .xml,
            options: 0
        )
        try plistData.write(to: appDir.appendingPathComponent("Info.plist"))

        let sourceIPA = tempRoot.appendingPathComponent("Demo.ipa")
        try IPAPatcher().archiveIPA(from: stageDir, to: sourceIPA)

        let profileURL = tempRoot.appendingPathComponent("profile.mobileprovision")
        try Data("fake-profile".utf8).write(to: profileURL)

        let missingBinary = tempRoot.appendingPathComponent("nonexistent-zsign")
        let pipeline = SigningPipeline(zsign: ZSignRunner(executableURL: missingBinary))
        let options = ZSignOptions(
            certificatePath: tempRoot.appendingPathComponent("cert.p12"),
            provisioningProfilePath: profileURL
        )

        #expect(throws: BeamIPAError.missingDependency(
            "zsign binary is not executable at \(missingBinary.path). Run Scripts/build-deps.sh --zsign-only."
        )) {
            try pipeline.signIPA(
                sourceIPA: sourceIPA,
                outputIPA: tempRoot.appendingPathComponent("Signed.ipa"),
                options: options
            )
        }
    }

    @Test("Anisette HTTP header formatting outputs expected Apple auth keys")
    func anisetteHeaderFormatting() {
        let headers = AnisetteHeaders(
            machineID: "MID-123",
            oneTimePassword: "OTP-456",
            routingInfo: "17106176",
            deviceUniqueIdentifier: "DEVID-789",
            localUserID: "LU-000",
            clientTime: Date(timeIntervalSince1970: 1_700_000_000)
        ).httpHeaders()

        #expect(headers["X-Apple-I-MD"] == "OTP-456")
        #expect(headers["X-Apple-I-MD-M"] == "MID-123")
        #expect(headers["X-Apple-I-MD-RINFO"] == "17106176")
        #expect(headers["X-Apple-I-MD-LU"] == "LU-000")
        #expect(headers["X-Mme-Device-Id"] == "DEVID-789")
        #expect(headers["X-Apple-I-Client-Time"] == "2023-11-14T22:13:20Z")
    }

    @Test("Packs IPv4 and IPv6 addresses into valid sockaddr structs")
    func sockaddrPacking() throws {
        let v4 = try AppleTVDiscovery.makeSockaddrData(ipAddress: "192.168.1.42", port: 49152)
        #expect(v4.count == MemoryLayout<sockaddr_in>.size)
        v4.withUnsafeBytes { buf in
            let sin = buf.load(as: sockaddr_in.self)
            #expect(sin.sin_family == sa_family_t(AF_INET))
            #expect(UInt16(bigEndian: sin.sin_port) == 49152)
        }

        let v6 = try AppleTVDiscovery.makeSockaddrData(ipAddress: "fe80::1", port: 51000)
        #expect(v6.count == MemoryLayout<sockaddr_in6>.size)
        v6.withUnsafeBytes { buf in
            let sin6 = buf.load(as: sockaddr_in6.self)
            #expect(sin6.sin6_family == sa_family_t(AF_INET6))
            #expect(UInt16(bigEndian: sin6.sin6_port) == 51000)
        }
    }

    @Test("Signs a Mach-O app bundle end-to-end with compiled Vendor/bin/zsign")
    func endToEndZSignSigning() throws {
        let status = BeamIPAWorkspace.dependencyStatus()
        guard let zsignPath = status.zsignPath else {
            return
        }

        let fm = FileManager.default
        let tempRoot = fm.temporaryDirectory.appendingPathComponent("AirSign-ZSignE2E-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: tempRoot) }

        let stageDir = tempRoot.appendingPathComponent("fixture", isDirectory: true)
        let appDir = stageDir.appendingPathComponent("Payload/DemoTV.app", isDirectory: true)
        let pluginsDir = appDir.appendingPathComponent("PlugIns/Extra.appex", isDirectory: true)
        try fm.createDirectory(at: pluginsDir, withIntermediateDirectories: true)

        // Compile a minimal valid Mach-O executable for DemoTV.
        let mainC = tempRoot.appendingPathComponent("main.c")
        let exeURL = appDir.appendingPathComponent("DemoTV")
        try "int main(void) { return 0; }\n".write(to: mainC, atomically: true, encoding: .utf8)
        try runProcess("/usr/bin/clang", arguments: ["-arch", "arm64", mainC.path, "-o", exeURL.path])

        let plistData = try PropertyListSerialization.data(
            fromPropertyList: [
                "CFBundleIdentifier": "org.example.demotv",
                "CFBundleExecutable": "DemoTV",
                "CFBundleDisplayName": "DemoTV",
            ],
            format: .xml,
            options: 0
        )
        try plistData.write(to: appDir.appendingPathComponent("Info.plist"))
        try Data("ext".utf8).write(to: pluginsDir.appendingPathComponent("Extra"))

        // Generate a throwaway CA + leaf certificate chain in a .p12 so zsign has a complete CMS CA chain.
        let caKey = tempRoot.appendingPathComponent("ca-key.pem")
        let caCert = tempRoot.appendingPathComponent("ca-cert.pem")
        let leafKey = tempRoot.appendingPathComponent("leaf-key.pem")
        let leafCSR = tempRoot.appendingPathComponent("leaf.csr")
        let leafCert = tempRoot.appendingPathComponent("leaf-cert.pem")
        let leafExt = tempRoot.appendingPathComponent("leaf-ext.cnf")
        let p12URL = tempRoot.appendingPathComponent("signing.p12")

        try runProcess(
            "/usr/bin/openssl",
            arguments: [
                "req", "-x509", "-newkey", "rsa:2048", "-nodes",
                "-keyout", caKey.path,
                "-out", caCert.path,
                "-days", "7",
                "-subj", "/CN=AirSign Test Intermediate CA",
            ]
        )
        try runProcess(
            "/usr/bin/openssl",
            arguments: [
                "req", "-newkey", "rsa:2048", "-nodes",
                "-keyout", leafKey.path,
                "-out", leafCSR.path,
                "-subj", "/CN=Apple Development: test@example.com/OU=TEAM123456",
            ]
        )
        try "extendedKeyUsage = codeSigning\n".write(to: leafExt, atomically: true, encoding: .utf8)
        try runProcess(
            "/usr/bin/openssl",
            arguments: [
                "x509", "-req",
                "-in", leafCSR.path,
                "-CA", caCert.path,
                "-CAkey", caKey.path,
                "-CAcreateserial",
                "-out", leafCert.path,
                "-days", "7",
                "-extfile", leafExt.path,
            ]
        )
        try runProcess(
            "/usr/bin/openssl",
            arguments: [
                "pkcs12", "-export",
                "-in", leafCert.path,
                "-inkey", leafKey.path,
                "-certfile", caCert.path,
                "-passout", "pass:testpass",
                "-out", p12URL.path,
            ]
        )

        // Wrap the provisioning plist in a DER-encoded CMS SignedData container for zsign -m.
        let profilePlist: [String: Any] = [
            "AppIDName": "AirSign Test",
            "Entitlements": [
                "application-identifier": "TEAM123456.com.personal.demotv",
                "com.apple.developer.team-identifier": "TEAM123456",
            ],
            "TeamIdentifier": ["TEAM123456"],
        ]
        let profileXMLURL = tempRoot.appendingPathComponent("profile.plist")
        let profileXML = try PropertyListSerialization.data(fromPropertyList: profilePlist, format: .xml, options: 0)
        try profileXML.write(to: profileXMLURL)

        let profileURL = tempRoot.appendingPathComponent("demo.mobileprovision")
        try runProcess(
            "/usr/bin/openssl",
            arguments: [
                "cms", "-sign", "-nodetach",
                "-in", profileXMLURL.path,
                "-signer", leafCert.path,
                "-inkey", leafKey.path,
                "-outform", "DER",
                "-out", profileURL.path,
            ]
        )

        let sourceIPA = tempRoot.appendingPathComponent("Source.ipa")
        try IPAPatcher().archiveIPA(from: stageDir, to: sourceIPA)

        let signedIPA = tempRoot.appendingPathComponent("Signed.ipa")
        let pipeline = SigningPipeline(zsign: ZSignRunner(executableURL: URL(fileURLWithPath: zsignPath)))
        let result = try pipeline.signIPA(
            sourceIPA: sourceIPA,
            outputIPA: signedIPA,
            options: ZSignOptions(
                certificatePath: p12URL,
                password: "testpass",
                provisioningProfilePath: profileURL,
                bundleID: "com.personal.demotv"
            ),
            stripExtensions: true
        )

        #expect(fm.fileExists(atPath: signedIPA.path))
        #expect(result.manifest.originalBundleID == "org.example.demotv")
        #expect(result.manifest.effectiveBundleID == "com.personal.demotv")
        #expect(result.manifest.strippedPlugIns == ["Extra.appex"])

        let reinspected = try IPAPatcher().inspectIPA(at: signedIPA)
        #expect(reinspected.originalBundleID == "com.personal.demotv")
        #expect(reinspected.discoveredPlugIns.isEmpty)
        #expect(reinspected.embeddedProvisioningProfile)
    }

    private func runProcess(_ executable: String, arguments: [String]) throws {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: executable)
        proc.arguments = arguments
        let errPipe = Pipe()
        proc.standardError = errPipe
        proc.standardOutput = Pipe()
        try proc.run()
        proc.waitUntilExit()
        if proc.terminationStatus != 0 {
            let err = String(data: errPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
            throw BeamIPAError.commandFailed(command: executable, exitCode: proc.terminationStatus, stderr: err)
        }
    }
}
