import BeamIPACore
import Foundation
import Testing

@Suite("Mac-Paired Device Scanner")
struct MacPairedDeviceScannerTests {
    @Test("Parses devicectl JSON, excluding simulators and mapping tvOS/iPadOS/iOS platforms")
    func parseDevicectlPhysicalPairedDevices() throws {
        let sampleJSON = """
        {
          "result": {
            "devices": [
              {
                "identifier": "SIM-UUID",
                "connectionProperties": { "pairingState": "paired", "transportType": "sameMachine" },
                "deviceProperties": { "bootState": "shutdown", "name": "Sim Apple TV", "osVersionNumber": "27.2" },
                "hardwareProperties": { "platform": "tvOS", "productType": "AppleTV18,1", "reality": "simulated" }
              },
              {
                "identifier": "02C88BA0-6473-52FD-89FD-7135DC2C1E0C",
                "connectionProperties": {
                  "pairingState": "paired",
                  "transportType": "localNetwork",
                  "tunnelState": "disconnected",
                  "potentialHostnames": ["Bedroom.coredevice.local"]
                },
                "deviceProperties": {
                  "bootState": "booted",
                  "name": "Bedroom",
                  "osVersionNumber": "27.2.1"
                },
                "hardwareProperties": {
                  "udid": "00008110-001614AE0230401E",
                  "platform": "tvOS",
                  "productType": "AppleTV14,1",
                  "marketingName": "Apple TV 4K (3rd generation)",
                  "reality": "physical"
                }
              },
              {
                "identifier": "74F907CD-9FEC-57E0-B8BA-AAC9D410774F",
                "connectionProperties": {
                  "pairingState": "paired",
                  "transportType": "localNetwork",
                  "potentialHostnames": ["Jeffreys-iPad.coredevice.local"]
                },
                "deviceProperties": {
                  "bootState": "booted",
                  "name": "Jeffrey’s iPad",
                  "osVersionNumber": "27.2.1"
                },
                "hardwareProperties": {
                  "udid": "00008122-0005598C14E1801C",
                  "platform": "iOS",
                  "productType": "iPad15,6",
                  "marketingName": "iPad Air 13-inch (M3)",
                  "reality": "physical"
                }
              }
            ]
          }
        }
        """

        let parsed = try MacPairedDeviceScanner.parseDevicectlJSON(Data(sampleJSON.utf8))
        #expect(parsed.count == 2)
        #expect(parsed[0].udid == "00008110-001614AE0230401E")
        #expect(parsed[0].platform == .tvOS)
        #expect(parsed[0].name == "Bedroom")
        #expect(parsed[0].hasCoreDevicePairing)
        #expect(parsed[1].udid == "00008122-0005598C14E1801C")
        #expect(parsed[1].platform == .iPadOS)
    }

    @Test("Merges usbmuxd, CoreDevice, and AirSign pairing records by UDID")
    func mergePairingSources() {
        let coreDevice = MacPairedDevice(
            udid: "00008110-001614AE0230401E",
            coreDeviceIdentifier: "02C88BA0-6473-52FD-89FD-7135DC2C1E0C",
            name: "Bedroom",
            platform: .tvOS,
            productType: "AppleTV14,1",
            marketingName: "Apple TV 4K (3rd generation)",
            osVersion: "27.2.1",
            transport: .localNetwork,
            hostAddress: "Bedroom.coredevice.local",
            isAvailable: true,
            hasUsbmuxdPairRecord: false,
            hasCoreDevicePairing: true,
            hasBeamIPAPairing: false
        )
        let usbmuxd = MacPairedDevice(
            udid: "00008110-001614AE0230401E",
            name: "00008110-001614AE0230401E",
            platform: .iOS,
            transport: .wifi,
            isAvailable: true,
            hasUsbmuxdPairRecord: true,
            hasCoreDevicePairing: false,
            hasBeamIPAPairing: false
        )
        let saved = PairingRecord(
            udid: "00008110-001614AE0230401E",
            deviceName: "Bedroom",
            platform: .tvOS,
            hostAddress: "192.168.1.20:49152",
            rawRecordData: Data("rp".utf8)
        )

        let merged = MacPairedDeviceScanner.merge(
            usbmuxdDevices: [usbmuxd],
            coreDevices: [coreDevice],
            savedRecords: [saved]
        )

        #expect(merged.count == 1)
        let item = merged[0]
        #expect(item.name == "Bedroom")
        #expect(item.platform == .tvOS)
        #expect(item.hasCoreDevicePairing)
        #expect(item.hasUsbmuxdPairRecord)
        #expect(item.hasBeamIPAPairing)
        #expect(item.pairingSourceSummary == "macOS usbmuxd + CoreDevice + BeamIPA")
    }
}
