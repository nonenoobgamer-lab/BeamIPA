import Darwin
import Foundation
import Network
import os

/// Resolved IP socket address (`sockaddr_in` or `sockaddr_in6`) for a discovered device.
public struct ResolvedEndpoint: Sendable, Equatable {
    public let host: String
    public let port: UInt16
    public let sockaddrData: Data

    public init(host: String, port: UInt16, sockaddrData: Data) {
        self.host = host
        self.port = port
        self.sockaddrData = sockaddrData
    }
}

/// Bonjour/mDNS discovery for wireless Apple TV pairing and iOS/iPadOS network services.
public final class AppleTVDiscovery: Sendable {
    /// Advertised when Apple TV is in Settings > Remotes and Devices > Remote App and Devices.
    public static let remoteManualPairingServiceType = "_remotepairing-manual-pairing._tcp"
    /// Advertised by already-paired Apple TV / CoreDevice hosts for wireless RPPairing tunnels.
    public static let remotePairingServiceType = "_remotepairing._tcp"
    public static let mobileDeviceServiceType = "_apple-mobdev2._tcp"

    public init() {}

    /// Streams discovered Bonjour services matching `serviceType`.
    public func browse(
        serviceType: String = AppleTVDiscovery.remoteManualPairingServiceType,
        domain: String = "local."
    ) -> AsyncThrowingStream<[DiscoveredDevice], Error> {
        AsyncThrowingStream { continuation in
            let descriptor = NWBrowser.Descriptor.bonjour(type: serviceType, domain: domain)
            let parameters = NWParameters()
            parameters.includePeerToPeer = true
            let browser = NWBrowser(for: descriptor, using: parameters)
            let queue = DispatchQueue(label: "com.beamipa.discovery.\(serviceType)")
            let closed = OSAllocatedUnfairLock(initialState: false)

            browser.stateUpdateHandler = { state in
                switch state {
                case .failed(let error):
                    let shouldFinish = closed.withLock { alreadyClosed -> Bool in
                        if alreadyClosed { return false }
                        alreadyClosed = true
                        return true
                    }
                    if shouldFinish {
                        browser.cancel()
                        continuation.finish(throwing: error)
                    }
                case .cancelled:
                    let shouldFinish = closed.withLock { alreadyClosed -> Bool in
                        if alreadyClosed { return false }
                        alreadyClosed = true
                        return true
                    }
                    if shouldFinish {
                        continuation.finish()
                    }
                default:
                    break
                }
            }

            browser.browseResultsChangedHandler = { results, _ in
                let mapped = results.compactMap { result -> DiscoveredDevice? in
                    guard case let .service(name, type, resDomain, interface) = result.endpoint else {
                        return nil
                    }
                    return DiscoveredDevice(
                        id: "\(type)::\(resDomain)::\(name)",
                        name: name,
                        serviceType: type,
                        domain: resDomain,
                        interfaceName: interface?.name
                    )
                }
                .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }

                continuation.yield(mapped)
            }

            continuation.onTermination = { _ in
                closed.withLock { $0 = true }
                browser.cancel()
            }

            browser.start(queue: queue)
        }
    }

    /// Scans for `timeout` and returns the final deduplicated device snapshot.
    public func discoverOnce(
        serviceType: String = AppleTVDiscovery.remoteManualPairingServiceType,
        timeout: Duration = .seconds(5)
    ) async throws -> [DiscoveredDevice] {
        let latest = OSAllocatedUnfairLock(initialState: [DiscoveredDevice]())
        let stream = browse(serviceType: serviceType)

        let collectTask = Task {
            for try await snapshot in stream {
                latest.withLock { $0 = snapshot }
            }
        }

        try await Task.sleep(for: timeout)
        collectTask.cancel()
        return latest.withLock { $0 }
    }

    /// Resolves a Bonjour-discovered service endpoint to a concrete IPv4/IPv6 `sockaddr` + port.
    public func resolveEndpoint(
        for device: DiscoveredDevice,
        timeout: Duration = .seconds(5)
    ) async throws -> ResolvedEndpoint {
        let endpoint = NWEndpoint.service(
            name: device.name,
            type: device.serviceType,
            domain: device.domain,
            interface: nil
        )
        let connection = NWConnection(to: endpoint, using: .tcp)
        let queue = DispatchQueue(label: "com.beamipa.resolve.\(device.name)")

        return try await withCheckedThrowingContinuation { continuation in
            let settled = OSAllocatedUnfairLock(initialState: false)

            let finish: @Sendable (Result<ResolvedEndpoint, Error>) -> Void = { result in
                let shouldResume = settled.withLock { done -> Bool in
                    if done { return false }
                    done = true
                    return true
                }
                guard shouldResume else { return }
                connection.cancel()
                continuation.resume(with: result)
            }

            connection.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    guard let remote = connection.currentPath?.remoteEndpoint,
                          case let .hostPort(host, port) = remote else {
                        finish(.failure(BeamIPAError.pairingFailed(
                            "Resolved connection for '\(device.name)' has no remote host/port."
                        )))
                        return
                    }
                    do {
                        let resolved = try Self.makeResolvedEndpoint(host: host, port: port.rawValue)
                        finish(.success(resolved))
                    } catch {
                        finish(.failure(error))
                    }
                case .failed(let error):
                    finish(.failure(BeamIPAError.pairingFailed(
                        "Failed to resolve '\(device.name)': \(error.localizedDescription)"
                    )))
                case .cancelled:
                    finish(.failure(BeamIPAError.pairingFailed(
                        "Endpoint resolution cancelled for '\(device.name)'."
                    )))
                default:
                    break
                }
            }

            connection.start(queue: queue)

            Task {
                try? await Task.sleep(for: timeout)
                finish(.failure(BeamIPAError.pairingFailed(
                    "Timed out resolving '\(device.name)' (\(device.serviceType))."
                )))
            }
        }
    }

    /// Packs a numeric IPv4 or IPv6 address string and TCP port into `sockaddr_in` / `sockaddr_in6` bytes.
    public static func makeSockaddrData(ipAddress: String, port: UInt16) throws -> Data {
        var v4 = in_addr()
        if inet_pton(AF_INET, ipAddress, &v4) == 1 {
            var addr = sockaddr_in()
            addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
            addr.sin_family = sa_family_t(AF_INET)
            addr.sin_port = port.bigEndian
            addr.sin_addr = v4
            return withUnsafeBytes(of: &addr) { Data($0) }
        }

        // Strip optional `%ifname` zone index before parsing IPv6 address.
        let parts = ipAddress.split(separator: "%", maxSplits: 1)
        let bareIP = String(parts[0])
        var v6 = in6_addr()
        if inet_pton(AF_INET6, bareIP, &v6) == 1 {
            var addr = sockaddr_in6()
            addr.sin6_len = UInt8(MemoryLayout<sockaddr_in6>.size)
            addr.sin6_family = sa_family_t(AF_INET6)
            addr.sin6_port = port.bigEndian
            addr.sin6_addr = v6
            if parts.count == 2 {
                addr.sin6_scope_id = if_nametoindex(String(parts[1]))
            }
            return withUnsafeBytes(of: &addr) { Data($0) }
        }

        throw BeamIPAError.pairingFailed("Invalid IPv4/IPv6 address: \(ipAddress)")
    }

    private static func makeResolvedEndpoint(host: NWEndpoint.Host, port: UInt16) throws -> ResolvedEndpoint {
        switch host {
        case .ipv4(let ipv4):
            let hostString = ipv4.debugDescription
            var addr = sockaddr_in()
            addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
            addr.sin_family = sa_family_t(AF_INET)
            addr.sin_port = port.bigEndian
            _ = ipv4.rawValue.withUnsafeBytes { bytes in
                memcpy(&addr.sin_addr, bytes.baseAddress!, min(4, bytes.count))
            }
            let data = withUnsafeBytes(of: &addr) { Data($0) }
            return ResolvedEndpoint(host: hostString, port: port, sockaddrData: data)

        case .ipv6(let ipv6):
            let hostString = ipv6.debugDescription
            var addr = sockaddr_in6()
            addr.sin6_len = UInt8(MemoryLayout<sockaddr_in6>.size)
            addr.sin6_family = sa_family_t(AF_INET6)
            addr.sin6_port = port.bigEndian
            _ = ipv6.rawValue.withUnsafeBytes { bytes in
                memcpy(&addr.sin6_addr, bytes.baseAddress!, min(16, bytes.count))
            }
            if let iface = ipv6.interface {
                addr.sin6_scope_id = UInt32(iface.index)
            }
            let data = withUnsafeBytes(of: &addr) { Data($0) }
            return ResolvedEndpoint(host: hostString, port: port, sockaddrData: data)

        case .name(let hostname, _):
            let data = try makeSockaddrData(ipAddress: hostname, port: port)
            return ResolvedEndpoint(host: hostname, port: port, sockaddrData: data)

        @unknown default:
            throw BeamIPAError.pairingFailed("Unsupported resolved host type.")
        }
    }
}
