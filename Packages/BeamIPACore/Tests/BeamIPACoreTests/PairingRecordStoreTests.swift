import BeamIPACore
import Foundation
import Testing

@Suite("Storage Paths & Pairing Record Store")
struct PairingRecordStoreTests {
    @Test("Round-trips pairing records and computes Application Support blueprint paths")
    func roundTripPairingRecords() throws {
        let baseDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("AirSign-StoreTest-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: baseDir) }

        let paths = BeamIPAStoragePaths(baseDirectory: baseDir)
        let store = FilePairingRecordStore(paths: paths)

        let record = PairingRecord(
            udid: "00008110-0011223344556677",
            deviceName: "Living Room Apple TV",
            platform: .tvOS,
            hostAddress: "192.168.1.42",
            rawRecordData: Data("mock-rp-record".utf8),
            pairedAt: Date(timeIntervalSince1970: 1_700_000_000)
        )

        try store.save(record)
        let loaded = try store.load(udid: record.udid)
        #expect(loaded == record)
        #expect(try store.listAll() == [record])

        #expect(paths.cachedIPAURL(for: "com.example.app").path.hasSuffix("/CachedIPAs/com.example.app.ipa"))
        #expect(paths.profileURL(for: "com.example.app").path.hasSuffix("/Profiles/com.example.app.mobileprovision"))

        try store.delete(udid: record.udid)
        #expect(try store.load(udid: record.udid) == nil)
    }
}
