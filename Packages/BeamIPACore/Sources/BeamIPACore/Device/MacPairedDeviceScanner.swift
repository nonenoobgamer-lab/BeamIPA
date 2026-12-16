import Foundation

#if HAS_IDEVICE_FFI
import CIdevice
#endif

/// Transport channel through which a Mac-paired device is currently reachable.
public enum MacPairingTransport: String, Codable, Sendable, Equatable {
    case usb = "USB"
    case wifi = "Wi-Fi"
    case localNetwork = "Local Network"
    case unknown = "Paired"
}

/// Device already paired to this Mac via `usbmuxd`/Lockdown, Apple CoreDevice (`devicectl`), or AirSign.
public struct MacPairedDevice: Identifiable, Codable, Sendable, Equatable {
    public var id: String { udid }
    public let udid: String
    public let coreDeviceIdentifier: String?
    public let name: String
    public let platform: DevicePlatform
    public let productType: String?
    public let marketingName: String?
    public let osVersion: String?
    public let transport: MacPairingTransport
    public let hostAddress: String?
    public let isAvailable: Bool
    public let hasUsbmuxdPairRecord: Bool
    public let hasCoreDevicePairing: Bool
    public let hasBeamIPAPairing: Bool

    public init(
        udid: String,
        coreDeviceIdentifier: String? = nil,
        name: String,
        platform: DevicePlatform,
        productType: String? = nil,
        marketingName: String? = nil,
        osVersion: String? = nil,
        transport: MacPairingTransport,
        hostAddress: String? = nil,
        isAvailable: Bool,
        hasUsbmuxdPairRecord: Bool,
        hasCoreDevicePairing: Bool,
        hasBeamIPAPairing: Bool
    ) {
        self.udid = udid
        self.coreDeviceIdentifier = coreDeviceIdentifier
        self.name = name
        self.platform = platform
        self.productType = productType
        self.marketingName = marketingName
        self.osVersion = osVersion
        self.transport = transport
        self.hostAddress = hostAddress
        self.isAvailable = isAvailable
        self.hasUsbmuxdPairRecord = hasUsbmuxdPairRecord
        self.hasCoreDevicePairing = hasCoreDevicePairing
        self.hasBeamIPAPairing = hasBeamIPAPairing
    }

    /// Human-readable summary of where this Mac holds pairing trust for the device.
    public var pairingSourceSummary: String {
        var sources: [String] = []
        if hasUsbmuxdPairRecord { sources.append("macOS usbmuxd") }
        if hasCoreDevicePairing { sources.append("CoreDevice") }
        if hasBeamIPAPairing { sources.append("BeamIPA") }
        return sources.isEmpty ? "Paired" : sources.joined(separator: " + ")
    }
}

/// Discovers devices already paired to the user's Mac across `usbmuxd`/Lockdown,
/// Apple CoreDevice (`xcrun devicectl`), and AirSign's saved pairing store.
public struct MacPairedDeviceScanner: Sendable {
    public let pairingStore: any PairingRecordStoring
    public let hostLabel: String

    public init(
        pairingStore: any PairingRecordStoring = FilePairingRecordStore(),
        hostLabel: String = Host.current().localizedName ?? "BeamIPA-macOS"
    ) {
        self.pairingStore = pairingStore
        self.hostLabel = hostLabel
    }

    /// Scans all Mac pairing sources and returns merged records keyed by UDID.
    public func scan() async -> [MacPairedDevice] {
        async let usbmuxdTask = scanUsbmuxdDevices()
        async let coreDeviceTask = scanCoreDevices()
        let savedRecords = (try? pairingStore.listAll()) ?? []

        let (usbmuxdDevices, coreDevices) = await (usbmuxdTask, coreDeviceTask)
        return Self.merge(
            usbmuxdDevices: usbmuxdDevices,
            coreDevices: coreDevices,
            savedRecords: savedRecords
        )
    }

    /// Merges partial records discovered across `usbmuxd`, `CoreDevice`, and AirSign's local store.
    public static func merge(
        usbmuxdDevices: [MacPairedDevice],
        coreDevices: [MacPairedDevice],
        savedRecords: [PairingRecord]
    ) -> [MacPairedDevice] {
        var byUDID: [String: MacPairedDevice] = [:]

        func upsert(_ incoming: MacPairedDevice) {
            if let existing = byUDID[incoming.udid] {
                let preferredName: String
                if existing.name == existing.udid && incoming.name != incoming.udid {
                    preferredName = incoming.name
                } else if !existing.name.isEmpty && existing.name != existing.udid {
                    preferredName = existing.name
                } else {
                    preferredName = incoming.name
                }

                let preferredPlatform: DevicePlatform
                if existing.productType != nil || existing.hasCoreDevicePairing {
                    preferredPlatform = existing.platform
                } else {
                    preferredPlatform = incoming.platform
                }

                let preferredTransport: MacPairingTransport
                if existing.transport == .usb || incoming.transport == .usb {
                    preferredTransport = .usb
                } else if existing.transport != .unknown {
                    preferredTransport = existing.transport
                } else {
                    preferredTransport = incoming.transport
                }

                byUDID[incoming.udid] = MacPairedDevice(
                    udid: incoming.udid,
                    coreDeviceIdentifier: existing.coreDeviceIdentifier ?? incoming.coreDeviceIdentifier,
                    name: preferredName,
                    platform: preferredPlatform,
                    productType: existing.productType ?? incoming.productType,
                    marketingName: existing.marketingName ?? incoming.marketingName,
                    osVersion: existing.osVersion ?? incoming.osVersion,
                    transport: preferredTransport,
                    hostAddress: existing.hostAddress ?? incoming.hostAddress,
                    isAvailable: existing.isAvailable || incoming.isAvailable,
                    hasUsbmuxdPairRecord: existing.hasUsbmuxdPairRecord || incoming.hasUsbmuxdPairRecord,
                    hasCoreDevicePairing: existing.hasCoreDevicePairing || incoming.hasCoreDevicePairing,
                    hasBeamIPAPairing: existing.hasBeamIPAPairing || incoming.hasBeamIPAPairing
                )
            } else {
                byUDID[incoming.udid] = incoming
            }
        }

        for dev in coreDevices { upsert(dev) }
        for dev in usbmuxdDevices { upsert(dev) }
        for rec in savedRecords {
            upsert(
                MacPairedDevice(
                    udid: rec.udid,
                    name: rec.deviceName,
                    platform: rec.platform,
                    transport: .localNetwork,
                    hostAddress: rec.hostAddress,
                    isAvailable: false,
                    hasUsbmuxdPairRecord: false,
                    hasCoreDevicePairing: false,
                    hasBeamIPAPairing: true
                )
            )
        }

        return byUDID.values.sorted {
            if $0.isAvailable != $1.isAvailable {
                return $0.isAvailable && !$1.isAvailable
            }
            return $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
        }
    }

    // MARK: - usbmuxd + Lockdown Inspection

    private func scanUsbmuxdDevices() async -> [MacPairedDevice] {
        #if HAS_IDEVICE_FFI
        var conn: OpaquePointer?
        if let err = idevice_usbmuxd_new_default_connection(1, &conn) {
            idevice_error_free(err)
            return []
        }
        guard let conn else { return [] }
        defer { idevice_usbmuxd_connection_free(conn) }

        var rawDevices: UnsafeMutablePointer<OpaquePointer?>?
        var count: Int32 = 0
        if let err = idevice_usbmuxd_get_devices(conn, &rawDevices, &count) {
            idevice_error_free(err)
            return []
        }
        guard let rawDevices, count > 0 else { return [] }
        defer { idevice_usbmuxd_device_list_free(rawDevices, count) }

        var results: [MacPairedDevice] = []
        for idx in 0..<Int(count) {
            guard let dev = rawDevices[idx] else { continue }
            guard let cUdid = idevice_usbmuxd_device_get_udid(dev) else { continue }
            let udid = String(cString: cUdid)
            idevice_string_free(cUdid)

            let deviceID = idevice_usbmuxd_device_get_device_id(dev)
            let connType = idevice_usbmuxd_device_get_connection_type(dev)
            let transport: MacPairingTransport = connType == 1 ? .usb : (connType == 2 ? .wifi : .unknown)

            var pairRecord: OpaquePointer?
            let hasPairRecord: Bool
            let pairErr = udid.withCString { udidPtr in
                idevice_usbmuxd_get_pair_record(conn, udidPtr, &pairRecord)
            }
            if let pairErr {
                idevice_error_free(pairErr)
                hasPairRecord = false
            } else {
                hasPairRecord = pairRecord != nil
                if let pairRecord {
                    idevice_pairing_file_free(pairRecord)
                }
            }

            // Only include devices that actually have a Mac pairing record or are USB-trusted.
            guard hasPairRecord || transport == .usb else { continue }

            let info = queryLockdownMetadata(udid: udid, deviceID: deviceID)
            let platform = Self.inferPlatform(productType: info.productType, rawPlatform: nil)

            results.append(
                MacPairedDevice(
                    udid: udid,
                    name: info.deviceName ?? udid,
                    platform: platform,
                    productType: info.productType,
                    osVersion: info.osVersion,
                    transport: transport,
                    hostAddress: info.wifiAddress,
                    isAvailable: true,
                    hasUsbmuxdPairRecord: hasPairRecord,
                    hasCoreDevicePairing: false,
                    hasBeamIPAPairing: false
                )
            )
        }
        return results
        #else
        return []
        #endif
    }

    #if HAS_IDEVICE_FFI
    private func queryLockdownMetadata(
        udid: String,
        deviceID: UInt32
    ) -> (deviceName: String?, productType: String?, osVersion: String?, wifiAddress: String?) {
        var muxAddr: OpaquePointer?
        if let err = idevice_usbmuxd_default_addr_new(&muxAddr) {
            idevice_error_free(err)
            return (nil, nil, nil, nil)
        }
        guard let muxAddr else { return (nil, nil, nil, nil) }

        var provider: OpaquePointer?
        let provErr = udid.withCString { udidPtr in
            hostLabel.withCString { labelPtr in
                usbmuxd_provider_new(muxAddr, 1, udidPtr, deviceID, labelPtr, &provider)
            }
        }
        if let provErr {
            idevice_error_free(provErr)
            idevice_usbmuxd_addr_free(muxAddr)
            return (nil, nil, nil, nil)
        }
        guard let provider else { return (nil, nil, nil, nil) }
        defer { idevice_provider_free(provider) }

        var lockdown: OpaquePointer?
        if let err = lockdownd_connect(provider, &lockdown) {
            idevice_error_free(err)
            return (nil, nil, nil, nil)
        }
        guard let lockdown else { return (nil, nil, nil, nil) }
        defer { lockdownd_client_free(lockdown) }

        func readKey(_ key: String) -> String? {
            var node: plist_t?
            let err = key.withCString { keyPtr in
                lockdownd_get_value(lockdown, keyPtr, nil, &node)
            }
            if let err {
                idevice_error_free(err)
                return nil
            }
            guard let node else { return nil }
            defer { plist_free(node) }
            var cStr: UnsafeMutablePointer<CChar>?
            plist_get_string_val(node, &cStr)
            guard let cStr else { return nil }
            defer { free(cStr) }
            return String(cString: cStr)
        }

        return (
            readKey("DeviceName"),
            readKey("ProductType"),
            readKey("ProductVersion"),
            readKey("WiFiAddress")
        )
    }
    #endif

    // MARK: - CoreDevice (`xcrun devicectl`)

    private func scanCoreDevices() async -> [MacPairedDevice] {
        let xcrunPath = "/usr/bin/xcrun"
        guard FileManager.default.isExecutableFile(atPath: xcrunPath) else {
            return []
        }

        let tempJSON = FileManager.default.temporaryDirectory
            .appendingPathComponent("BeamIPA-devicectl-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: tempJSON) }

        do {
            try await Self.runProcess(
                xcrunPath,
                arguments: ["devicectl", "list", "devices", "--json-output", tempJSON.path]
            )
            let data = try Data(contentsOf: tempJSON)
            return try Self.parseDevicectlJSON(data)
        } catch {
            return []
        }
    }

    /// Parses `xcrun devicectl list devices --json-output` into physical paired devices.
    public static func parseDevicectlJSON(_ data: Data) throws -> [MacPairedDevice] {
        let decoded = try JSONDecoder().decode(DevicectlEnvelope.self, from: data)
        var results: [MacPairedDevice] = []

        for entry in decoded.result.devices {
            guard entry.hardwareProperties?.reality == "physical" else { continue }
            guard entry.connectionProperties?.pairingState == "paired" else { continue }
            guard let udid = entry.hardwareProperties?.udid ?? entry.identifier, !udid.isEmpty else {
                continue
            }

            let productType = entry.hardwareProperties?.productType
            let platform = inferPlatform(
                productType: productType,
                rawPlatform: entry.hardwareProperties?.platform
            )
            let transport = mapTransport(entry.connectionProperties?.transportType)
            let name = entry.deviceProperties?.name ?? entry.hardwareProperties?.marketingName ?? udid
            let isAvailable = entry.deviceProperties?.bootState == "booted"
                || entry.connectionProperties?.tunnelState == "connected"
            let hostname = entry.connectionProperties?.potentialHostnames?.first

            results.append(
                MacPairedDevice(
                    udid: udid,
                    coreDeviceIdentifier: entry.identifier,
                    name: name,
                    platform: platform,
                    productType: productType,
                    marketingName: entry.hardwareProperties?.marketingName,
                    osVersion: entry.deviceProperties?.osVersionNumber,
                    transport: transport,
                    hostAddress: hostname,
                    isAvailable: isAvailable,
                    hasUsbmuxdPairRecord: false,
                    hasCoreDevicePairing: true,
                    hasBeamIPAPairing: false
                )
            )
        }
        return results
    }

    private static func inferPlatform(productType: String?, rawPlatform: String?) -> DevicePlatform {
        if let productType {
            if productType.hasPrefix("AppleTV") { return .tvOS }
            if productType.hasPrefix("iPad") { return .iPadOS }
            if productType.hasPrefix("iPhone") || productType.hasPrefix("iPod") { return .iOS }
        }
        switch rawPlatform?.lowercased() {
        case "tvos": return .tvOS
        case "ipados": return .iPadOS
        default: return .iOS
        }
    }

    private static func mapTransport(_ raw: String?) -> MacPairingTransport {
        switch raw {
        case "wired": return .usb
        case "localNetwork": return .localNetwork
        default: return .unknown
        }
    }

    private final class ProcessState: @unchecked Sendable {
        let lock = NSLock()
        var finished = false
        var errBuffer = Data()
        var timeoutItem: DispatchWorkItem?

        func setTimeoutItem(_ item: DispatchWorkItem) {
            lock.lock()
            if !finished {
                timeoutItem = item
            } else {
                item.cancel()
            }
            lock.unlock()
        }

        func cancelTimeout() {
            lock.lock()
            let item = timeoutItem
            timeoutItem = nil
            lock.unlock()
            item?.cancel()
        }

        func markFinishedIfNeeded() -> Bool {
            lock.lock()
            defer { lock.unlock() }
            if finished { return false }
            finished = true
            timeoutItem = nil
            return true
        }

        func appendError(_ data: Data) {
            guard !data.isEmpty else { return }
            lock.lock()
            errBuffer.append(data)
            lock.unlock()
        }

        func finishAndTakeError(trailing: Data) -> Data? {
            lock.lock()
            defer { lock.unlock() }
            if finished { return nil }
            finished = true
            let item = timeoutItem
            timeoutItem = nil
            if !trailing.isEmpty { errBuffer.append(trailing) }
            let result = errBuffer
            lock.unlock()
            item?.cancel()
            lock.lock()
            return result
        }
    }

    internal static func runProcess(
        _ executable: String,
        arguments: [String],
        timeoutSeconds: TimeInterval = 180
    ) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: executable)
            proc.arguments = arguments
            proc.standardOutput = FileHandle.nullDevice
            let errPipe = Pipe()
            proc.standardError = errPipe

            let state = ProcessState()

            errPipe.fileHandleForReading.readabilityHandler = { handle in
                let chunk = handle.availableData
                guard !chunk.isEmpty else {
                    handle.readabilityHandler = nil
                    return
                }
                state.appendError(chunk)
            }

            let timeoutItem = DispatchWorkItem {
                guard state.markFinishedIfNeeded() else { return }
                errPipe.fileHandleForReading.readabilityHandler = nil
                if proc.isRunning { proc.terminate() }
                continuation.resume(throwing: BeamIPAError.commandFailed(
                    command: executable,
                    exitCode: -1,
                    stderr: "Timed out after \(Int(timeoutSeconds))s while installing onto device."
                ))
            }
            state.setTimeoutItem(timeoutItem)
            DispatchQueue.global().asyncAfter(deadline: .now() + timeoutSeconds, execute: timeoutItem)

            proc.terminationHandler = { finishedProc in
                state.cancelTimeout()
                errPipe.fileHandleForReading.readabilityHandler = nil
                let trailing = errPipe.fileHandleForReading.readDataToEndOfFile()

                guard let finalErrData = state.finishAndTakeError(trailing: trailing) else { return }
                if finishedProc.terminationStatus == 0 {
                    continuation.resume()
                } else {
                    let err = String(data: finalErrData, encoding: .utf8) ?? ""
                    continuation.resume(throwing: BeamIPAError.commandFailed(
                        command: executable,
                        exitCode: finishedProc.terminationStatus,
                        stderr: err
                    ))
                }
            }
            do {
                try proc.run()
            } catch {
                state.cancelTimeout()
                errPipe.fileHandleForReading.readabilityHandler = nil
                if state.markFinishedIfNeeded() {
                    continuation.resume(throwing: error)
                }
            }
        }
    }
}

private struct DevicectlEnvelope: Decodable {
    let result: DevicectlResult
}

private struct DevicectlResult: Decodable {
    let devices: [DevicectlDevice]
}

private struct DevicectlDevice: Decodable {
    let identifier: String?
    let connectionProperties: DevicectlConnectionProperties?
    let deviceProperties: DevicectlDeviceProperties?
    let hardwareProperties: DevicectlHardwareProperties?
}

private struct DevicectlConnectionProperties: Decodable {
    let pairingState: String?
    let transportType: String?
    let tunnelState: String?
    let potentialHostnames: [String]?
}

private struct DevicectlDeviceProperties: Decodable {
    let bootState: String?
    let name: String?
    let osVersionNumber: String?
}

private struct DevicectlHardwareProperties: Decodable {
    let udid: String?
    let platform: String?
    let productType: String?
    let marketingName: String?
    let reality: String?
}
