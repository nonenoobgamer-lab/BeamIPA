import BeamIPACore
import CGSAOpenSSL
import Foundation
import Testing

@Suite("GrandSlam Crypto & CSR/P12 Generation")
struct GSACryptoTests {
    @Test("Generates valid 256-byte SRP-6a public ephemeral A and 2048-bit RSA CSR")
    func srpAndCSRGeneration() {
        var aBuf = [UInt8](repeating: 0, count: 256)
        var aLen = 0
        let ctx = beamipa_srp_new(&aBuf, &aLen)
        #expect(ctx != nil)
        #expect(aLen == 256)
        #expect(aBuf.contains(where: { $0 != 0 }))
        beamipa_srp_free(ctx)

        var csrPtr: UnsafeMutablePointer<UInt8>?
        var csrLen = 0
        var keyPtr: UnsafeMutablePointer<UInt8>?
        var keyLen = 0
        let csrOK = "AirSignTest".withCString { cnPtr in
            beamipa_generate_csr(cnPtr, &csrPtr, &csrLen, &keyPtr, &keyLen)
        }
        #expect(csrOK)
        #expect(csrLen > 100)
        #expect(keyLen > 100)

        if let csrPtr, let keyPtr {
            let csrText = String(decoding: Data(bytes: csrPtr, count: csrLen), as: UTF8.self)
            let keyText = String(decoding: Data(bytes: keyPtr, count: keyLen), as: UTF8.self)
            #expect(csrText.contains("BEGIN CERTIFICATE REQUEST"))
            #expect(keyText.contains("BEGIN PRIVATE KEY"))
            beamipa_crypto_free(csrPtr)
            beamipa_crypto_free(keyPtr)
        }
    }

    @Test("Builds .p12 from X.509 certificate + private key and extracts Common Name")
    func buildP12AndExtractCN() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("AirSign-P12Test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let keyURL = tempDir.appendingPathComponent("key.pem")
        let certURL = tempDir.appendingPathComponent("cert.pem")

        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/openssl")
        proc.arguments = [
            "req", "-x509", "-newkey", "rsa:2048", "-nodes",
            "-keyout", keyURL.path,
            "-out", certURL.path,
            "-days", "7",
            "-subj", "/CN=Apple Development: test@example.com (TEAM999)/OU=TEAM999",
        ]
        proc.standardOutput = Pipe()
        proc.standardError = Pipe()
        try proc.run()
        proc.waitUntilExit()
        #expect(proc.terminationStatus == 0)

        let certData = try Data(contentsOf: certURL)
        let keyData = try Data(contentsOf: keyURL)
        var p12Ptr: UnsafeMutablePointer<UInt8>?
        var p12Len = 0
        var cnPtr: UnsafeMutablePointer<CChar>?

        let built = certData.withUnsafeBytes { certRaw in
            keyData.withUnsafeBytes { keyRaw in
                "secret".withCString { passPtr in
                    beamipa_build_p12(
                        certRaw.baseAddress?.assumingMemoryBound(to: UInt8.self),
                        certRaw.count,
                        keyRaw.baseAddress?.assumingMemoryBound(to: UInt8.self),
                        keyRaw.count,
                        passPtr,
                        &p12Ptr,
                        &p12Len,
                        &cnPtr
                    )
                }
            }
        }

        #expect(built)
        #expect(p12Len > 100)
        if let cnPtr {
            #expect(String(cString: cnPtr) == "Apple Development: test@example.com (TEAM999)")
            beamipa_crypto_free(cnPtr)
        }
        if let p12Ptr {
            beamipa_crypto_free(p12Ptr)
        }
    }

    @Test("Parses anisette-v3-server JSON including client time and routing info")
    func remoteAnisetteJSONParsing() throws {
        let json = """
        {
          "X-Apple-I-MD": "OTP_TOKEN==",
          "X-Apple-I-MD-M": "MACHINE_ID==",
          "X-Apple-I-MD-RINFO": 17106176,
          "X-Apple-I-MD-LU": "LOCAL_USER",
          "X-Mme-Device-Id": "DEV-1234",
          "X-Apple-I-SRL-NO": "C02TEST",
          "X-Apple-I-Client-Time": "2026-11-25T21:00:00Z",
          "X-MMe-Client-Info": "<MacBookPro18,1> <macOS;15.0;24A335>"
        }
        """
        let headers = try RemoteAnisetteProvider.parseServerJSON(Data(json.utf8))
        #expect(headers.oneTimePassword == "OTP_TOKEN==")
        #expect(headers.machineID == "MACHINE_ID==")
        #expect(headers.routingInfo == "17106176")
        #expect(headers.localUserID == "LOCAL_USER")
        #expect(headers.deviceUniqueIdentifier == "DEV-1234")
        #expect(headers.serialNumber == "C02TEST")
        #expect(headers.clientInfo == "<MacBookPro18,1> <macOS;15.0;24A335>")
        #expect(Int(headers.clientTime.timeIntervalSince1970) == 1_795_640_400)
    }

    @Test("Parses SideStore server directory JSON filtering to GET-compatible HTTPS hosts")
    func serverDirectoryParsing() throws {
        let json = """
        {
          "servers": [
            { "name": "Ok1", "address": "https://ani.846969.xyz", "kind": 0 },
            { "name": "Ok2", "address": "https://ani.jkcoxson.com", "kind": 1 },
            { "name": "V3PostOnly", "address": "https://new.ani.sidestore.io", "kind": 2 },
            { "name": "PlainHTTP", "address": "http://example.com:6969", "kind": 0 }
          ]
        }
        """
        let urls = try CompositeAnisetteProvider.parseServerDirectoryJSON(Data(json.utf8))
        #expect(urls.map(\.absoluteString) == ["https://ani.846969.xyz", "https://ani.jkcoxson.com"])
    }

    @Test("Normalizes Xcode X-MMe-Client-Info tokens to akd/1.0 for GrandSlam")
    func normalizesGSAClientInfo() {
        let xcodeClient = "<MacBookPro13,2> <macOS;13.1;22C65> <com.apple.AuthKit/1 (com.apple.dt.Xcode/3594.4.19)>"
        let akdClient = AppleDeveloperAuthClient.normalizedGSAClientInfo(xcodeClient)
        #expect(akdClient == "<MacBookPro13,3> <Mac OS X;10.12.6;16G29> <com.apple.AuthKit/1 (com.apple.akd/1.0)>")
    }
}
