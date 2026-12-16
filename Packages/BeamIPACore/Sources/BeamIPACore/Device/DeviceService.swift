import Darwin
import Foundation

#if HAS_IDEVICE_FFI
import CIdevice
#endif

/// Summary of a connected device discovered via `usbmuxd` (USB or network mux).
public struct ConnectedUSBDevice: Sendable, Equatable {
    public let udid: String
    public let deviceID: UInt32
    public let connectionType: UInt8

    public init(udid: String, deviceID: UInt32, connectionType: UInt8) {
        self.udid = udid
        self.deviceID = deviceID
        self.connectionType = connectionType
    }
}

/// Device communication contract implemented via `idevice` (Rust FFI) for tvOS, iOS, and iPadOS.
public protocol DeviceCommunicating: Sendable {
    /// Lists devices currently visible through `usbmuxd` (USB / Wi-Fi sync).
    func listUSBDevices() async throws -> [ConnectedUSBDevice]

    /// Completes the 6-digit PIN wireless pairing handshake with an Apple TV or iOS/iPadOS device.
    func pairWirelessly(
        discoveredDevice: DiscoveredDevice,
        pinCode: String
    ) async throws -> PairingRecord

    /// Completes the 6-digit PIN wireless pairing handshake against an explicit IP address and TCP port.
    func pairWirelessly(
        ipAddress: String,
        port: UInt16,
        pinCode: String,
        deviceName: String?
    ) async throws -> PairingRecord

    /// Pushes and installs a signed `.ipa` onto a paired device over Wi-Fi or USB.
    func installIPA(
        at ipaURL: URL,
        onto udid: String
    ) async throws

    /// Queries `com.apple.mobile.installation_proxy` (`instproxy_browse`) for installed user apps.
    func listInstalledApps(
        on udid: String
    ) async throws -> [DeviceAppRecord]
}

/// `idevice` FFI-backed device communication service.
public struct IDeviceService: DeviceCommunicating {
    public let pairingStore: any PairingRecordStoring
    public let discovery: AppleTVDiscovery
    public let hostLabel: String

    public init(
        pairingStore: any PairingRecordStoring = FilePairingRecordStore(),
        discovery: AppleTVDiscovery = AppleTVDiscovery(),
        hostLabel: String = Host.current().localizedName ?? "BeamIPA-macOS"
    ) {
        self.pairingStore = pairingStore
        self.discovery = discovery
        self.hostLabel = hostLabel
    }

    public static var isFFICompiledIn: Bool {
        #if HAS_IDEVICE_FFI
        return true
        #else
        return false
        #endif
    }

    public func listUSBDevices() async throws -> [ConnectedUSBDevice] {
        #if HAS_IDEVICE_FFI
        var conn: OpaquePointer?
        try checkFFI(idevice_usbmuxd_new_default_connection(1, &conn), context: "usbmuxd_connect")
        guard let conn else { return [] }
        defer { idevice_usbmuxd_connection_free(conn) }

        var rawDevices: UnsafeMutablePointer<OpaquePointer?>?
        var count: Int32 = 0
        try checkFFI(idevice_usbmuxd_get_devices(conn, &rawDevices, &count), context: "usbmuxd_get_devices")
        guard let rawDevices, count > 0 else { return [] }
        defer { idevice_usbmuxd_device_list_free(rawDevices, count) }

        var devices: [ConnectedUSBDevice] = []
        for idx in 0..<Int(count) {
            guard let dev = rawDevices[idx] else { continue }
            guard let cUdid = idevice_usbmuxd_device_get_udid(dev) else { continue }
            let udid = String(cString: cUdid)
            idevice_string_free(cUdid)
            let deviceID = idevice_usbmuxd_device_get_device_id(dev)
            let connType = idevice_usbmuxd_device_get_connection_type(dev)
            devices.append(ConnectedUSBDevice(udid: udid, deviceID: deviceID, connectionType: connType))
        }
        return devices
        #else
        throw BeamIPAError.missingDependency(
            "idevice-ffi not built yet. Run Scripts/build-deps.sh --idevice-only and rebuild."
        )
        #endif
    }

    public func pairWirelessly(
        discoveredDevice: DiscoveredDevice,
        pinCode: String
    ) async throws -> PairingRecord {
        let normalizedPIN = try validatePIN(pinCode)
        let resolved = try await discovery.resolveEndpoint(for: discoveredDevice)
        return try pairResolvedEndpoint(
            resolved,
            pinCode: normalizedPIN,
            fallbackName: discoveredDevice.name
        )
    }

    public func pairWirelessly(
        ipAddress: String,
        port: UInt16,
        pinCode: String,
        deviceName: String? = nil
    ) async throws -> PairingRecord {
        let normalizedPIN = try validatePIN(pinCode)
        let sockaddrData = try AppleTVDiscovery.makeSockaddrData(ipAddress: ipAddress, port: port)
        let resolved = ResolvedEndpoint(host: ipAddress, port: port, sockaddrData: sockaddrData)
        return try pairResolvedEndpoint(
            resolved,
            pinCode: normalizedPIN,
            fallbackName: deviceName ?? ipAddress
        )
    }

    public func installIPA(at ipaURL: URL, onto udid: String) async throws {
        guard FileManager.default.fileExists(atPath: ipaURL.path) else {
            throw BeamIPAError.invalidIPA("Signed IPA not found at \(ipaURL.path)")
        }

        // Prefer Apple's native CoreDevice installer (`xcrun devicectl`) when the device is CoreDevice-paired
        // (e.g. Apple TV 4K over Wi-Fi), since network usbmuxd/AFC can stall on large IPAs.
        let paired = await MacPairedDeviceScanner(pairingStore: pairingStore, hostLabel: hostLabel).scan()
        if let coreMatch = paired.first(where: { $0.udid == udid && $0.hasCoreDevicePairing }) {
            let targetID = coreMatch.coreDeviceIdentifier ?? udid
            try await installViaCoreDeviceWithRetry(ipaURL: ipaURL, targetID: targetID)
            return
        }

        #if HAS_IDEVICE_FFI
        let ipaData = try Data(contentsOf: ipaURL)
        let stagingPath = "/PublicStaging/\(ipaURL.lastPathComponent)"

        do {
            try await withDeviceClients(udid: udid) { afc, instproxy, _ in
                // Ignore directory-already-exists errors from AFC while ensuring /PublicStaging exists.
                if let mkErr = afc_make_directory(afc, "/PublicStaging") {
                    idevice_error_free(mkErr)
                }

                var fileHandle: OpaquePointer?
                try checkFFI(
                    afc_file_open(afc, stagingPath, AfcWrOnly, &fileHandle),
                    context: "afc_file_open"
                )
                guard let fileHandle else {
                    throw BeamIPAError.ioError("AFC returned null file handle for \(stagingPath)")
                }

                let writeErr: UnsafeMutablePointer<IdeviceFfiError>? = ipaData.withUnsafeBytes { (rawBuf) -> UnsafeMutablePointer<IdeviceFfiError>? in
                    guard let base = rawBuf.baseAddress?.assumingMemoryBound(to: UInt8.self) else {
                        return nil
                    }
                    return afc_file_write(fileHandle, base, rawBuf.count)
                }
                if let closeErr = afc_file_close(fileHandle) {
                    idevice_error_free(closeErr)
                }
                try checkFFI(writeErr, context: "afc_file_write")

                try checkFFI(
                    installation_proxy_install(instproxy, stagingPath, nil),
                    context: "installation_proxy_install"
                )
            }
        } catch {
            if (try? await installViaCoreDeviceIfPaired(ipaURL: ipaURL, udid: udid)) == nil {
                throw error
            }
        }
        #else
        guard try pairingStore.load(udid: udid) != nil else {
            throw BeamIPAError.deviceNotPaired(udid)
        }
        throw BeamIPAError.missingDependency(
            "idevice-ffi not built yet. Run Scripts/build-deps.sh --idevice-only and rebuild."
        )
        #endif
    }

    public func listInstalledApps(on udid: String) async throws -> [DeviceAppRecord] {
        #if HAS_IDEVICE_FFI
        do {
            return try await listInstalledAppsViaIDevice(on: udid)
        } catch let ideviceError {
            if let coreDeviceApps = try? await listInstalledAppsViaCoreDevice(on: udid) {
                return coreDeviceApps
            }
            // Re-try throwing CoreDevice's descriptive error if the device is CoreDevice-paired,
            // otherwise surface the original idevice error.
            let paired = await MacPairedDeviceScanner(pairingStore: pairingStore, hostLabel: hostLabel).scan()
            if paired.contains(where: { $0.udid == udid && $0.hasCoreDevicePairing }) {
                return try await listInstalledAppsViaCoreDevice(on: udid)
            }
            throw ideviceError
        }
        #else
        return try await listInstalledAppsViaCoreDevice(on: udid)
        #endif
    }

    #if HAS_IDEVICE_FFI
    private func listInstalledAppsViaIDevice(on udid: String) async throws -> [DeviceAppRecord] {
        try await withDeviceClients(udid: udid, includeProfiles: true) { _, instproxy, deviceProfiles in
            var rawApps: UnsafeMutableRawPointer?
            var count: Int = 0
            let appType = "User"
            let err = appType.withCString { appTypePtr in
                installation_proxy_get_apps(instproxy, appTypePtr, nil, 0, &rawApps, &count)
            }
            try checkFFI(err, context: "installation_proxy_get_apps")

            guard let rawApps, count > 0 else {
                return []
            }
            let plistArray = rawApps.assumingMemoryBound(to: plist_t?.self)
            defer {
                for idx in 0..<count {
                    if let node = plistArray[idx] {
                        plist_free(node)
                    }
                }
                idevice_outer_slice_free(rawApps, UInt(count))
            }

            var records: [DeviceAppRecord] = []
            records.reserveCapacity(count)
            for idx in 0..<count {
                guard let dict = plistArray[idx] else { continue }
                guard let bundleID = Self.plistString(dict, key: "CFBundleIdentifier") else {
                    continue
                }
                let displayName = Self.plistString(dict, key: "CFBundleDisplayName")
                    ?? Self.plistString(dict, key: "CFBundleName")
                    ?? bundleID
                let shortVersion = Self.plistString(dict, key: "CFBundleShortVersionString")
                let bundleVersion = Self.plistString(dict, key: "CFBundleVersion")
                let signer = Self.plistString(dict, key: "SignerIdentity")
                let profileValidated = Self.plistBool(dict, key: "ProfileValidated")
                let hasAppStoreReceipt = Self.plistHasAnyKey(
                    dict,
                    keys: ["ApplicationDSID", "DownloaderDSID", "PurchaserDSID", "StoreCohort", "IsBeta"]
                )

                let matchedProfile = ProvisioningProfileParser.bestMatch(
                    in: deviceProfiles,
                    bundleID: bundleID,
                    deviceUDID: udid,
                    exactOnly: true
                ) ?? ProvisioningProfileParser.matchingCachedProfile(for: bundleID, deviceUDID: udid, exactOnly: true)

                records.append(DeviceAppRecord(
                    bundleID: bundleID,
                    displayName: displayName,
                    shortVersion: shortVersion,
                    bundleVersion: bundleVersion,
                    signerIdentity: signer,
                    isDeveloperSigned: nil,
                    isProfileValidated: profileValidated,
                    hasAppStoreReceipt: hasAppStoreReceipt,
                    creationDate: matchedProfile?.creationDate,
                    expirationDate: matchedProfile?.expirationDate
                ))
            }
            return records.sorted { $0.bundleID < $1.bundleID }
        }
    }
    #endif

    private func listInstalledAppsViaCoreDevice(on udid: String) async throws -> [DeviceAppRecord] {
        let xcrunPath = "/usr/bin/xcrun"
        guard FileManager.default.isExecutableFile(atPath: xcrunPath) else {
            throw BeamIPAError.deviceNotPaired(udid)
        }

        let paired = await MacPairedDeviceScanner(pairingStore: pairingStore, hostLabel: hostLabel).scan()
        guard let match = paired.first(where: { $0.udid == udid && $0.hasCoreDevicePairing }) else {
            throw BeamIPAError.deviceNotPaired(udid)
        }

        let targetID = match.coreDeviceIdentifier ?? udid
        let tempJSON = FileManager.default.temporaryDirectory
            .appendingPathComponent("BeamIPA-devicectl-apps-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: tempJSON) }

        try await MacPairedDeviceScanner.runProcess(
            xcrunPath,
            arguments: [
                "devicectl", "device", "info", "apps",
                "--device", targetID,
                "--json-output", tempJSON.path,
            ]
        )
        let data = try Data(contentsOf: tempJSON)
        let records = try Self.parseDevicectlAppsJSON(data)
        return records.map { record in
            if let cachedProfile = ProvisioningProfileParser.matchingCachedProfile(
                for: record.bundleID,
                deviceUDID: udid,
                exactOnly: true
            ) {
                return record.withProfileDates(
                    creationDate: cachedProfile.creationDate,
                    expirationDate: cachedProfile.expirationDate
                )
            }
            return record
        }
    }

    /// Parses `xcrun devicectl device info apps --json-output` output into `DeviceAppRecord` entries.
    public static func parseDevicectlAppsJSON(_ data: Data) throws -> [DeviceAppRecord] {
        let envelope = try JSONDecoder().decode(DevicectlAppsEnvelope.self, from: data)
        var records: [DeviceAppRecord] = []
        records.reserveCapacity(envelope.result.apps.count)

        for entry in envelope.result.apps {
            if entry.defaultApp == true
                || entry.internalApp == true
                || entry.appClip == true
                || entry.hidden == true
                || entry.builtByDeveloper != true {
                continue
            }
            let displayName = entry.name?.trimmingCharacters(in: .whitespacesAndNewlines)
            records.append(
                DeviceAppRecord(
                    bundleID: entry.bundleIdentifier,
                    displayName: (displayName?.isEmpty == false ? displayName! : entry.bundleIdentifier),
                    shortVersion: entry.version,
                    bundleVersion: entry.bundleVersion,
                    signerIdentity: nil,
                    isDeveloperSigned: entry.builtByDeveloper
                )
            )
        }
        return records.sorted { $0.bundleID < $1.bundleID }
    }

    private func installViaCoreDeviceIfPaired(ipaURL: URL, udid: String) async throws {
        let paired = await MacPairedDeviceScanner(pairingStore: pairingStore, hostLabel: hostLabel).scan()
        guard let match = paired.first(where: { $0.udid == udid && $0.hasCoreDevicePairing }) else {
            throw BeamIPAError.deviceNotPaired(udid)
        }
        let targetID = match.coreDeviceIdentifier ?? udid
        try await installViaCoreDeviceWithRetry(ipaURL: ipaURL, targetID: targetID)
    }

    private func installViaCoreDeviceWithRetry(ipaURL: URL, targetID: String) async throws {
        let retryDelays: [UInt64] = [2_000_000_000, 3_000_000_000]
        var lastError: Error?

        for attempt in 0...retryDelays.count {
            do {
                try await MacPairedDeviceScanner.runProcess(
                    "/usr/bin/xcrun",
                    arguments: ["devicectl", "device", "install", "app", "--device", targetID, ipaURL.path],
                    timeoutSeconds: 180
                )
                return
            } catch {
                lastError = error
                let msg = error.localizedDescription
                let isTransientTunnelError =
                    msg.contains("RemotePairingError") ||
                    msg.contains("CoreDeviceError error 4000") ||
                    msg.contains("start tunnel listener") ||
                    msg.contains("connectivity was interrupted")

                guard isTransientTunnelError, attempt < retryDelays.count else {
                    if msg.contains("IXErrorDomain error 48") || msg.contains("coordinated install exists") {
                        throw BeamIPAError.commandFailed(
                            command: "/usr/bin/xcrun",
                            exitCode: 1,
                            stderr: "A previous or external install for this app is still locked on the device (IXErrorDomain 48). Quit any other sideloading daemon (e.g. Sideloadly), wait ~30 seconds, or restart the Apple TV if the lock persists.\n\n\(msg)"
                        )
                    }
                    throw error
                }
                try await Task.sleep(nanoseconds: retryDelays[attempt])
            }
        }

        if let lastError {
            throw lastError
        }
    }

    // MARK: - Helpers

    private func validatePIN(_ pinCode: String) throws -> String {
        let normalizedPIN = pinCode.trimmingCharacters(in: .whitespacesAndNewlines)
        guard normalizedPIN.count == 6, normalizedPIN.allSatisfy(\.isNumber) else {
            throw BeamIPAError.pairingFailed("Pairing PIN must be a 6-digit numeric code.")
        }
        return normalizedPIN
    }

    private func pairResolvedEndpoint(
        _ resolved: ResolvedEndpoint,
        pinCode: String,
        fallbackName: String
    ) throws -> PairingRecord {
        #if HAS_IDEVICE_FFI
        var rpf: OpaquePointer?
        try checkFFI(
            hostLabel.withCString { hostPtr in
                rp_pairing_file_generate(hostPtr, &rpf)
            },
            context: "rp_pairing_file_generate"
        )
        guard let rpf else {
            throw BeamIPAError.pairingFailed("rp_pairing_file_generate returned null handle.")
        }
        defer { rp_pairing_file_free(rpf) }

        let pinStorage = strdup(pinCode)
        defer { free(pinStorage) }

        var peerDevicePtr: UnsafeMutablePointer<RpPairingPeerDeviceC>?
        let pairErr = resolved.sockaddrData.withUnsafeBytes { rawBuf -> UnsafeMutablePointer<IdeviceFfiError>? in
            guard let addrPtr = rawBuf.baseAddress?.assumingMemoryBound(to: sockaddr.self) else {
                return nil
            }
            return hostLabel.withCString { hostPtr in
                rppairing_pair_network(
                    addrPtr,
                    socklen_t(rawBuf.count),
                    hostPtr,
                    rpf,
                    { ctx in
                        guard let ctx else { return nil }
                        return UnsafePointer(ctx.assumingMemoryBound(to: CChar.self))
                    },
                    pinStorage,
                    &peerDevicePtr
                )
            }
        }
        try checkFFI(pairErr, context: "rppairing_pair_network")

        var udid = fallbackName
        var deviceName = fallbackName
        var platform: DevicePlatform = .tvOS
        if let peerDevicePtr {
            defer { rppairing_peer_device_free(peerDevicePtr) }
            let peer = peerDevicePtr.pointee
            if let cUdid = peer.udid {
                udid = String(cString: cUdid)
            }
            if let cName = peer.name {
                deviceName = String(cString: cName)
            }
            if let cModel = peer.model {
                let model = String(cString: cModel)
                if model.hasPrefix("iPad") {
                    platform = .iPadOS
                } else if model.hasPrefix("iPhone") || model.hasPrefix("iPod") {
                    platform = .iOS
                } else {
                    platform = .tvOS
                }
            }
        }

        let serialized = try serializePairingFile(rpf)
        let record = PairingRecord(
            udid: udid,
            deviceName: deviceName,
            platform: platform,
            hostAddress: "\(resolved.host):\(resolved.port)",
            rawRecordData: serialized
        )
        try pairingStore.save(record)
        return record
        #else
        throw BeamIPAError.missingDependency(
            "idevice-ffi not built yet. Run Scripts/build-deps.sh --idevice-only and rebuild."
        )
        #endif
    }

    #if HAS_IDEVICE_FFI
    private func withDeviceClients<T>(
        udid: String,
        includeProfiles: Bool = false,
        _ body: (OpaquePointer, OpaquePointer, [ProvisioningProfileInfo]) throws -> T
    ) async throws -> T {
        // 1. Prefer USB / usbmuxd when the device is physically or mux-connected.
        let usbDevices = (try? await listUSBDevices()) ?? []
        if let usbMatch = usbDevices.first(where: { $0.udid == udid }) {
            var muxAddr: OpaquePointer?
            try checkFFI(idevice_usbmuxd_default_addr_new(&muxAddr), context: "usbmuxd_default_addr_new")
            guard let muxAddr else {
                throw BeamIPAError.pairingFailed("Null UsbmuxdAddrHandle")
            }

            var provider: OpaquePointer?
            let provErr = udid.withCString { udidPtr in
                hostLabel.withCString { labelPtr in
                    usbmuxd_provider_new(muxAddr, 1, udidPtr, usbMatch.deviceID, labelPtr, &provider)
                }
            }
            if provErr != nil {
                idevice_usbmuxd_addr_free(muxAddr)
                try checkFFI(provErr, context: "usbmuxd_provider_new")
            }
            guard let provider else {
                throw BeamIPAError.pairingFailed("usbmuxd_provider_new returned null")
            }
            defer { idevice_provider_free(provider) }

            var afc: OpaquePointer?
            try checkFFI(afc_client_connect(provider, &afc), context: "afc_client_connect")
            guard let afc else { throw BeamIPAError.pairingFailed("Null AfcClientHandle") }
            defer { afc_client_free(afc) }

            var instproxy: OpaquePointer?
            try checkFFI(
                installation_proxy_connect(provider, &instproxy),
                context: "installation_proxy_connect"
            )
            guard let instproxy else {
                throw BeamIPAError.pairingFailed("Null InstallationProxyClientHandle")
            }
            defer { installation_proxy_client_free(instproxy) }

            var profiles: [ProvisioningProfileInfo] = []
            if includeProfiles {
                var misagent: OpaquePointer?
                if misagent_connect(provider, &misagent) == nil, let misagent {
                    profiles = Self.readProfiles(from: misagent)
                    misagent_client_free(misagent)
                }
            }

            return try body(afc, instproxy, profiles)
        }

        // 2. Wireless RPPairing tunnel (Apple TV 4K / CoreDevice).
        guard let record = try pairingStore.load(udid: udid) else {
            throw BeamIPAError.deviceNotPaired(udid)
        }

        let resolved = try await resolveWirelessEndpoint(for: record)
        var rpf: OpaquePointer?
        let loadErr: UnsafeMutablePointer<IdeviceFfiError>? = record.rawRecordData.withUnsafeBytes { (rawBuf) -> UnsafeMutablePointer<IdeviceFfiError>? in
            guard let ptr = rawBuf.baseAddress?.assumingMemoryBound(to: UInt8.self) else {
                return nil
            }
            return rp_pairing_file_from_bytes(ptr, UInt(rawBuf.count), &rpf)
        }
        try checkFFI(loadErr, context: "rp_pairing_file_from_bytes")
        guard let rpf else {
            throw BeamIPAError.pairingFailed("Failed to decode saved RpPairingFile for \(udid)")
        }
        defer { rp_pairing_file_free(rpf) }

        var adapter: OpaquePointer?
        var handshake: OpaquePointer?
        let tunnelErr = resolved.sockaddrData.withUnsafeBytes { rawBuf -> UnsafeMutablePointer<IdeviceFfiError>? in
            guard let addrPtr = rawBuf.baseAddress?.assumingMemoryBound(to: sockaddr.self) else {
                return nil
            }
            return hostLabel.withCString { hostPtr in
                tunnel_create_rppairing(
                    addrPtr,
                    socklen_t(rawBuf.count),
                    hostPtr,
                    rpf,
                    nil,
                    nil,
                    &adapter,
                    &handshake
                )
            }
        }
        try checkFFI(tunnelErr, context: "tunnel_create_rppairing")
        guard let adapter, let handshake else {
            throw BeamIPAError.pairingFailed("tunnel_create_rppairing returned null handles")
        }
        defer {
            if let closeErr = adapter_close(adapter) {
                idevice_error_free(closeErr)
            }
            adapter_free(adapter)
            rsd_handshake_free(handshake)
        }

        // Persist refreshed pairing data if pair-verify updated keys in-place.
        if let updatedBytes = try? serializePairingFile(rpf), updatedBytes != record.rawRecordData {
            let updatedRecord = PairingRecord(
                udid: record.udid,
                deviceName: record.deviceName,
                platform: record.platform,
                hostAddress: "\(resolved.host):\(resolved.port)",
                rawRecordData: updatedBytes,
                pairedAt: record.pairedAt
            )
            try? pairingStore.save(updatedRecord)
        }

        var afc: OpaquePointer?
        try checkFFI(afc_client_connect_rsd(adapter, handshake, &afc), context: "afc_client_connect_rsd")
        guard let afc else { throw BeamIPAError.pairingFailed("Null AfcClientHandle (RSD)") }
        defer { afc_client_free(afc) }

        var instproxy: OpaquePointer?
        try checkFFI(
            installation_proxy_connect_rsd(adapter, handshake, &instproxy),
            context: "installation_proxy_connect_rsd"
        )
        guard let instproxy else {
            throw BeamIPAError.pairingFailed("Null InstallationProxyClientHandle (RSD)")
        }
        defer { installation_proxy_client_free(instproxy) }

        var profiles: [ProvisioningProfileInfo] = []
        if includeProfiles {
            var misagent: OpaquePointer?
            if misagent_connect_rsd(adapter, handshake, &misagent) == nil, let misagent {
                profiles = Self.readProfiles(from: misagent)
                misagent_client_free(misagent)
            }
        }

        return try body(afc, instproxy, profiles)
    }

    private static func readProfiles(from misagent: OpaquePointer) -> [ProvisioningProfileInfo] {
        var rawProfiles: UnsafeMutablePointer<UnsafeMutablePointer<UInt8>?>?
        var rawLens: UnsafeMutablePointer<Int>?
        var count: Int = 0

        if let err = misagent_copy_all(misagent, &rawProfiles, &rawLens, &count) {
            idevice_error_free(err)
            return []
        }
        guard let rawProfiles, let rawLens, count > 0 else {
            return []
        }
        defer {
            misagent_free_profiles(rawProfiles, rawLens, count)
        }

        var results: [ProvisioningProfileInfo] = []
        results.reserveCapacity(count)
        for idx in 0..<count {
            guard let ptr = rawProfiles[idx] else { continue }
            let length = rawLens[idx]
            guard length > 0 else { continue }
            let data = Data(bytes: ptr, count: length)
            if let parsed = ProvisioningProfileParser.parse(data: data) {
                results.append(parsed)
            }
        }
        return results
    }

    private func resolveWirelessEndpoint(for record: PairingRecord) async throws -> ResolvedEndpoint {
        let bonjourDevices = (try? await discovery.discoverOnce(
            serviceType: AppleTVDiscovery.remotePairingServiceType,
            timeout: .seconds(3)
        )) ?? []

        if let match = bonjourDevices.first(where: {
            $0.name.localizedCaseInsensitiveContains(record.deviceName)
                || $0.name.localizedCaseInsensitiveContains(record.udid)
        }) {
            if let resolved = try? await discovery.resolveEndpoint(for: match) {
                return resolved
            }
        }

        if let hostAddress = record.hostAddress,
           let colonIdx = hostAddress.lastIndex(of: ":"),
           let port = UInt16(hostAddress[hostAddress.index(after: colonIdx)...]) {
            let host = String(hostAddress[..<colonIdx])
            let sockaddrData = try AppleTVDiscovery.makeSockaddrData(ipAddress: host, port: port)
            return ResolvedEndpoint(host: host, port: port, sockaddrData: sockaddrData)
        }

        throw BeamIPAError.pairingFailed(
            "Unable to locate paired device '\(record.deviceName)' (\(record.udid)) on the local network."
        )
    }

    private func serializePairingFile(_ rpf: OpaquePointer) throws -> Data {
        var bytesPtr: UnsafeMutablePointer<UInt8>?
        var len: UInt = 0
        try checkFFI(rp_pairing_file_to_bytes(rpf, &bytesPtr, &len), context: "rp_pairing_file_to_bytes")
        guard let bytesPtr else {
            return Data()
        }
        defer { idevice_data_free(bytesPtr, len) }
        return Data(bytes: bytesPtr, count: Int(len))
    }

    private func checkFFI(_ err: UnsafeMutablePointer<IdeviceFfiError>?, context: String) throws {
        guard let err else { return }
        let code = err.pointee.code
        let message = err.pointee.message.map { String(cString: $0) } ?? "unknown error"
        idevice_error_free(err)
        throw BeamIPAError.pairingFailed("\(context) [\(code)]: \(message)")
    }

    private static func plistString(_ dict: plist_t, key: String) -> String? {
        let item: plist_t? = key.withCString { keyPtr in
            plist_dict_get_item(dict, keyPtr)
        }
        guard let item else { return nil }
        var cStr: UnsafeMutablePointer<CChar>?
        plist_get_string_val(item, &cStr)
        guard let cStr else { return nil }
        defer { free(cStr) }
        return String(cString: cStr)
    }

    private static func plistBool(_ dict: plist_t, key: String) -> Bool? {
        let item: plist_t? = key.withCString { keyPtr in
            plist_dict_get_item(dict, keyPtr)
        }
        guard let item else { return nil }
        return plist_bool_val_is_true(item) != 0
    }

    private static func plistHasAnyKey(_ dict: plist_t, keys: [String]) -> Bool {
        keys.contains { key in
            key.withCString { keyPtr in
                plist_dict_get_item(dict, keyPtr) != nil
            }
        }
    }
    #endif
}

private struct DevicectlAppsEnvelope: Decodable {
    struct Result: Decodable {
        let apps: [AppEntry]
    }

    struct AppEntry: Decodable {
        let bundleIdentifier: String
        let name: String?
        let version: String?
        let bundleVersion: String?
        let builtByDeveloper: Bool?
        let defaultApp: Bool?
        let internalApp: Bool?
        let appClip: Bool?
        let hidden: Bool?
    }

    let result: Result
}
