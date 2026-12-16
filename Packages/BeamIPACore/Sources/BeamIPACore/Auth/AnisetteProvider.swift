import CAnisetteBridge
import Foundation

/// Hardware Anisette headers required for Apple GrandSlam SRP and Developer Portal requests.
public struct AnisetteHeaders: Codable, Sendable, Equatable {
    public let machineID: String
    public let oneTimePassword: String
    public let routingInfo: String
    public let deviceUniqueIdentifier: String
    public let localUserID: String
    public let serialNumber: String
    public let clientTime: Date
    public let clientInfo: String

    public init(
        machineID: String,
        oneTimePassword: String,
        routingInfo: String,
        deviceUniqueIdentifier: String,
        localUserID: String,
        serialNumber: String = "0",
        clientTime: Date = Date(),
        clientInfo: String = AnisetteHeaders.defaultClientInfo()
    ) {
        self.machineID = machineID
        self.oneTimePassword = oneTimePassword
        self.routingInfo = routingInfo
        self.deviceUniqueIdentifier = deviceUniqueIdentifier
        self.localUserID = localUserID
        self.serialNumber = serialNumber
        self.clientTime = clientTime
        self.clientInfo = clientInfo
    }

    public static func defaultClientInfo() -> String {
        "<MacBookPro13,3> <Mac OS X;10.12.6;16G29> <com.apple.AuthKit/1 (com.apple.akd/1.0)>"
    }

    /// Formats standard Apple authentication HTTP headers.
    public func httpHeaders() -> [String: String] {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        formatter.timeZone = TimeZone(secondsFromGMT: 0)

        return [
            "X-Apple-I-MD": oneTimePassword,
            "X-Apple-I-MD-M": machineID,
            "X-Apple-I-MD-RINFO": routingInfo,
            "X-Apple-I-MD-LU": localUserID,
            "X-Mme-Device-Id": deviceUniqueIdentifier,
            "X-Apple-I-SRL-NO": serialNumber.isEmpty ? "0" : serialNumber,
            "X-Apple-I-Client-Time": formatter.string(from: clientTime),
            "X-Mme-Client-Info": clientInfo,
            "X-Apple-Locale": Locale.current.identifier,
        ]
    }
}

/// Abstraction for generating fresh Anisette headers (via native macOS frameworks or optional Anisette server).
public protocol AnisetteProviding: Sendable {
    func fetchAnisetteHeaders() async throws -> AnisetteHeaders
}

/// Checks whether Apple's local `AuthKit.framework` runtime symbols are loadable on this Mac.
public struct NativeAnisetteProbe: Sendable {
    public init() {}

    public func isAuthKitRuntimeAvailable() -> Bool {
        BeamIPANativeAnisetteBridge.isAuthKitRuntimeAvailable()
    }
}

/// Invokes macOS `AuthKit` (`AKAnisetteProvisioningController`) and `AOSKit` (`AOSUtilities`) locally.
public struct NativeMacOSAnisetteProvider: AnisetteProviding {
    public init() {}

    public func fetchAnisetteHeaders() async throws -> AnisetteHeaders {
        do {
            let dict = try BeamIPANativeAnisetteBridge.fetchNativeAnisette()
            guard let machineID = dict["machineID"], !machineID.isEmpty,
                  let otp = dict["oneTimePassword"], !otp.isEmpty else {
                throw BeamIPAError.anisetteUnavailable("macOS Anisette returned empty machineID or OTP.")
            }
            let udid = dict["deviceUniqueIdentifier"] ?? ""
            let localUser = dict["localUserID"] ?? ""
            let serial = dict["serialNumber"] ?? "0"
            let routing = dict["routingInfo"] ?? "17106176"

            return AnisetteHeaders(
                machineID: machineID,
                oneTimePassword: otp,
                routingInfo: routing,
                deviceUniqueIdentifier: udid.isEmpty ? UUID().uuidString.uppercased() : udid,
                localUserID: localUser,
                serialNumber: serial.isEmpty ? "0" : serial
            )
        } catch let err as BeamIPAError {
            throw err
        } catch {
            throw BeamIPAError.anisetteUnavailable(error.localizedDescription)
        }
    }
}

/// Fetches Anisette headers from an `anisette-v3-server` compatible HTTP endpoint if local `akd` is restricted.
public struct RemoteAnisetteProvider: AnisetteProviding {
    public let serverURL: URL
    public let timeoutInterval: TimeInterval

    public init(serverURL: URL, timeoutInterval: TimeInterval = 15) {
        self.serverURL = serverURL
        self.timeoutInterval = timeoutInterval
    }

    public func fetchAnisetteHeaders() async throws -> AnisetteHeaders {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = timeoutInterval
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        let (data, response) = try await session.data(from: serverURL)
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            if let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               let serverError = json["error"] as? String, !serverError.isEmpty {
                throw BeamIPAError.anisetteUnavailable("Anisette server (\(serverURL.host ?? "local")) error: \(serverError)")
            }
            throw BeamIPAError.anisetteUnavailable("Anisette server returned HTTP \(http.statusCode).")
        }
        return try Self.parseServerJSON(data)
    }

    /// Parses an `anisette-v3-server` compatible JSON payload into `AnisetteHeaders`.
    public static func parseServerJSON(_ data: Data) throws -> AnisetteHeaders {
        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw BeamIPAError.anisetteUnavailable("Invalid JSON from Anisette server.")
        }
        guard let machineID = json["X-Apple-I-MD-M"] as? String, !machineID.isEmpty,
              let otp = json["X-Apple-I-MD"] as? String, !otp.isEmpty else {
            throw BeamIPAError.anisetteUnavailable("Anisette server response missing X-Apple-I-MD-M or X-Apple-I-MD.")
        }

        let routing = (json["X-Apple-I-MD-RINFO"] as? String)
            ?? (json["X-Apple-I-MD-RINFO"] as? NSNumber)?.stringValue
            ?? "17106176"
        let lu = (json["X-Apple-I-MD-LU"] as? String) ?? ""
        let devID = (json["X-Mme-Device-Id"] as? String)
            ?? (json["X-MMe-Device-Id"] as? String)
            ?? UUID().uuidString.uppercased()
        let serial = (json["X-Apple-I-SRL-NO"] as? String) ?? "0"
        let clientInfo = (json["X-MMe-Client-Info"] as? String)
            ?? (json["X-Mme-Client-Info"] as? String)
            ?? AnisetteHeaders.defaultClientInfo()

        var clientTime = Date()
        if let timeStr = json["X-Apple-I-Client-Time"] as? String {
            let isoFrac = ISO8601DateFormatter()
            isoFrac.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            let isoBasic = ISO8601DateFormatter()
            isoBasic.formatOptions = [.withInternetDateTime]
            if let parsed = isoFrac.date(from: timeStr) ?? isoBasic.date(from: timeStr) {
                clientTime = parsed
            }
        }

        return AnisetteHeaders(
            machineID: machineID,
            oneTimePassword: otp,
            routingInfo: routing,
            deviceUniqueIdentifier: devID,
            localUserID: lu,
            serialNumber: serial,
            clientTime: clientTime,
            clientInfo: clientInfo
        )
    }
}

/// Result of probing available Anisette sources in priority order.
public struct AnisetteProbeResult: Sendable, Equatable {
    public let sourceLabel: String
    public let serverURL: URL?
    public let headers: AnisetteHeaders
    public let workingServerCount: Int

    public init(sourceLabel: String, serverURL: URL?, headers: AnisetteHeaders, workingServerCount: Int = 1) {
        self.sourceLabel = sourceLabel
        self.serverURL = serverURL
        self.headers = headers
        self.workingServerCount = workingServerCount
    }
}

/// Tries native macOS Anisette first, then any configured fallback URL, local port 6969,
/// and finally built-in / SideStore Anisette v3 servers when permitted.
public struct CompositeAnisetteProvider: AnisetteProviding {
    public static let defaultLocalServerURL = URL(string: "http://127.0.0.1:6969")!
    public static let directoryURL = URL(string: "https://servers.sidestore.io/servers.json")!
    public static let fallbackMirrorURLs: [URL] = [
        URL(string: "https://mac-ani.jkcoxson.com")!,
        URL(string: "https://ani.jkcoxson.com")!,
        URL(string: "https://ani.sidestore.io")!,
    ]

    /// Priority tier for ranking healthy servers (lower = higher priority).
    /// Mac-backed and GSA-verified servers are preferred over generic mirrors that often hit GSA HTTP 503.
    private static func serverPriorityTier(for url: URL) -> Int {
        let host = url.host?.lowercased() ?? ""
        if host == "mac-ani.jkcoxson.com" { return 0 }
        if host == "ani.jkcoxson.com" { return 1 }
        return 2
    }

    public let fallbackURL: URL?
    public let allowPublicPoolFallback: Bool

    public init(fallbackURL: URL? = nil, allowPublicPoolFallback: Bool = false) {
        self.fallbackURL = fallbackURL
        self.allowPublicPoolFallback = allowPublicPoolFallback
    }

    public func fetchAnisetteHeaders() async throws -> AnisetteHeaders {
        try await fetchAnisetteHeaders(candidateOffset: 0)
    }

    /// Fetches Anisette headers, rotating through pool mirrors when `candidateOffset > 0` (e.g. after GSA HTTP 503).
    public func fetchAnisetteHeaders(candidateOffset: Int) async throws -> AnisetteHeaders {
        var lastError: Error?

        if candidateOffset == 0 {
            do {
                let headers = try await NativeMacOSAnisetteProvider().fetchAnisetteHeaders()
                return headers
            } catch {
                lastError = error
            }
        }

        if let fallbackURL, candidateOffset == 0 {
            do {
                return try await RemoteAnisetteProvider(
                    serverURL: fallbackURL,
                    timeoutInterval: 8
                ).fetchAnisetteHeaders()
            } catch {
                lastError = error
                if !allowPublicPoolFallback {
                    throw error
                }
            }
        }

        if candidateOffset == 0 && fallbackURL != Self.defaultLocalServerURL {
            do {
                return try await RemoteAnisetteProvider(
                    serverURL: Self.defaultLocalServerURL,
                    timeoutInterval: 2.0
                ).fetchAnisetteHeaders()
            } catch {
                let nsErr = error as NSError
                if nsErr.domain != NSURLErrorDomain {
                    lastError = error
                }
            }
        }

        if allowPublicPoolFallback {
            let candidates = await Self.resolvePoolCandidates()
            if !candidates.isEmpty {
                let start = candidateOffset % candidates.count
                let rotated = Array(candidates[start...] + candidates[..<start])
                for candidate in rotated {
                    if let headers = try? await RemoteAnisetteProvider(
                        serverURL: candidate,
                        timeoutInterval: 4.5
                    ).fetchAnisetteHeaders() {
                        return headers
                    }
                }
            }
        }

        throw lastError ?? BeamIPAError.anisetteUnavailable("No working Anisette server found.")
    }

    /// Probes all configured Anisette sources in priority order (and scans remote mirrors
    /// in parallel by lowest latency) and returns the best working connection.
    public static func probeBestAnisetteOption(
        customURL: URL? = nil,
        allowPublicFallback: Bool = true
    ) async throws -> AnisetteProbeResult {
        if let native = try? await NativeMacOSAnisetteProvider().fetchAnisetteHeaders() {
            return AnisetteProbeResult(sourceLabel: "macOS Native AuthKit", serverURL: nil, headers: native)
        }

        if let customURL, customURL != defaultLocalServerURL {
            if let headers = try? await RemoteAnisetteProvider(serverURL: customURL, timeoutInterval: 5).fetchAnisetteHeaders() {
                return AnisetteProbeResult(
                    sourceLabel: customURL.host ?? customURL.absoluteString,
                    serverURL: customURL,
                    headers: headers
                )
            }
        }

        var lastError: Error?
        do {
            let local = try await RemoteAnisetteProvider(serverURL: defaultLocalServerURL, timeoutInterval: 2.5).fetchAnisetteHeaders()
            return AnisetteProbeResult(
                sourceLabel: "Built-in Local Server (127.0.0.1:6969)",
                serverURL: defaultLocalServerURL,
                headers: local
            )
        } catch {
            let nsErr = error as NSError
            if nsErr.domain != NSURLErrorDomain {
                lastError = error
            }
        }

        if allowPublicFallback {
            let candidates = await resolvePoolCandidates()
            let healthy = await scanHealthyServers(candidates)
            if let best = healthy.first {
                return AnisetteProbeResult(
                    sourceLabel: best.url.host ?? best.url.absoluteString,
                    serverURL: best.url,
                    headers: best.headers,
                    workingServerCount: healthy.count
                )
            }
        }

        throw lastError ?? BeamIPAError.anisetteUnavailable("No working Anisette server found.")
    }

    private struct RankedAnisetteServer: Sendable {
        let url: URL
        let headers: AnisetteHeaders
        let latencyMs: Double
    }

    /// Tests all candidate Anisette URLs in parallel and returns working ones sorted by lowest latency.
    private static func scanHealthyServers(_ candidates: [URL]) async -> [RankedAnisetteServer] {
        await withTaskGroup(of: RankedAnisetteServer?.self) { group in
            for url in candidates {
                group.addTask {
                    let start = ContinuousClock.now
                    guard let headers = try? await RemoteAnisetteProvider(
                        serverURL: url,
                        timeoutInterval: 4.0
                    ).fetchAnisetteHeaders() else {
                        return nil
                    }
                    let elapsed = start.duration(to: .now)
                    let ms = Double(elapsed.components.seconds) * 1000.0
                        + Double(elapsed.components.attoseconds) / 1e15
                    return RankedAnisetteServer(url: url, headers: headers, latencyMs: ms)
                }
            }

            var results: [RankedAnisetteServer] = []
            for await item in group {
                if let item {
                    results.append(item)
                }
            }
            return results.sorted {
                let t0 = serverPriorityTier(for: $0.url)
                let t1 = serverPriorityTier(for: $1.url)
                if t0 != t1 { return t0 < t1 }
                return $0.latencyMs < $1.latencyMs
            }
        }
    }

    /// Parses SideStore's `servers.json` directory into candidate GET-compatible HTTPS Anisette URLs.
    public static func parseServerDirectoryJSON(_ data: Data) throws -> [URL] {
        struct DirectoryEnvelope: Decodable {
            struct Entry: Decodable {
                let address: String
                let kind: Int?
            }
            let servers: [Entry]
        }

        let decoded = try JSONDecoder().decode(DirectoryEnvelope.self, from: data)
        var urls: [URL] = []
        for entry in decoded.servers {
            // Kind 0 and 1 return Anisette headers directly via GET.
            if let kind = entry.kind, kind > 1 {
                continue
            }
            guard let url = URL(string: entry.address), url.scheme?.lowercased() == "https" else {
                continue
            }
            urls.append(url)
        }
        return urls
    }

    private static func resolvePoolCandidates() async -> [URL] {
        var combined: [URL] = []
        var seen = Set<String>()

        // Try live SideStore server list if reachable, then fall back to built-in HTTPS mirrors.
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 4.0
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }

        let directoryURLs: [URL]
        if let (data, response) = try? await session.data(from: directoryURL),
           let http = response as? HTTPURLResponse,
           (200..<300).contains(http.statusCode),
           let parsed = try? parseServerDirectoryJSON(data) {
            directoryURLs = parsed
        } else {
            directoryURLs = []
        }

        for url in fallbackMirrorURLs + directoryURLs {
            let key = url.absoluteString.lowercased()
            if seen.insert(key).inserted {
                combined.append(url)
            }
        }
        return combined
    }
}
