import Foundation

/// Manages the lifecycle of the bundled `airsign-anisette` helper binary that runs
/// an `anisette-v3-server`-compatible HTTP service on `127.0.0.1:6969`.
///
/// The helper binary lives at `Contents/Helpers/airsign-anisette` inside the app bundle.
/// On first launch it downloads Apple's authentication libraries (~15 MB) from Apple's
/// servers (Apple Music APK), extracts the two needed `.so` files, and starts serving
/// Anisette headers at `http://127.0.0.1:6969`.
///
/// - Note: Requires the `com.apple.security.cs.allow-jit` and
///   `com.apple.security.cs.disable-library-validation` entitlements on the helper.
public actor EmbeddedAnisetteServer {

    // MARK: - Public interface

    public static let defaultPort: UInt16 = 6969
    public static let serverURL = URL(string: "http://127.0.0.1:\(EmbeddedAnisetteServer.defaultPort)")!
    public static let appleMusicAPKURL = URL(string: "https://apps.mzstatic.com/content/android-apple-music-apk/applemusic.apk")!

    /// True once the server subprocess has started and responded to a health probe.
    public private(set) var isRunning: Bool = false

    /// Set during the initial library download phase.
    public private(set) var downloadProgress: Double = 0.0   // 0.0 – 1.0

    /// Human-readable status suitable for display in UI.
    public private(set) var statusMessage: String = "Not started"

    public init() {}

    // MARK: - Start / Stop

    /// Locates the helper binary, ensures the anisette data directory and `.so` libraries exist,
    /// then spawns `airsign-anisette serve` as a child process.
    ///
    /// - Parameter dataDirectory: Where the helper stores `.so` libraries and state.
    ///   Defaults to `~/Library/Application Support/AirSign/anisette/`.
    /// - Returns: The local server URL (`http://127.0.0.1:6969`) once the server is ready.
    @discardableResult
    public func start(
        dataDirectory: URL? = nil,
        port: UInt16 = EmbeddedAnisetteServer.defaultPort
    ) async throws -> URL {
        if isRunning, process?.isRunning == true {
            return URL(string: "http://127.0.0.1:\(port)")!
        }

        // If an Anisette server (e.g. from a previous AirSign launch) is already listening on this port, reuse it.
        if await isServerResponding(port: port) {
            isRunning = true
            statusMessage = "Built-in Anisette server running on 127.0.0.1:\(port)."
            return URL(string: "http://127.0.0.1:\(port)")!
        }

        let helperURL = try locateHelperBinary()
        let dataDir = dataDirectory ?? defaultDataDirectory()

        try FileManager.default.createDirectory(at: dataDir, withIntermediateDirectories: true)
        try await ensureLibrariesPresent(in: dataDir)

        statusMessage = "Starting built-in Anisette server…"

        let stderrPipe = Pipe()
        let proc = Process()
        proc.executableURL = helperURL
        proc.arguments = [
            "serve",
            "--bind", "127.0.0.1:\(port)",
            "--data-dir", dataDir.path,
        ]
        proc.standardOutput = FileHandle.nullDevice
        proc.standardError = stderrPipe

        try proc.run()
        process = proc

        statusMessage = "Waiting for built-in Anisette server…"
        try await waitUntilReady(timeoutSeconds: 15, port: port, stderrPipe: stderrPipe)

        isRunning = true
        statusMessage = "Built-in Anisette server running on 127.0.0.1:\(port)."
        return URL(string: "http://127.0.0.1:\(port)")!
    }

    /// Terminates the helper subprocess if it is running.
    public func stop() {
        process?.terminate()
        process = nil
        isRunning = false
        statusMessage = "Stopped."
    }

    /// Stops the server (if running) and deletes cached `adi.pb` / `identifier` provisioning files
    /// so the next start generates a fresh device identity.
    public func resetProvisioningData(dataDirectory: URL? = nil) throws {
        stop()
        let dataDir = dataDirectory ?? defaultDataDirectory()
        let provDir = dataDir.appendingPathComponent("provisioning", isDirectory: true)
        if FileManager.default.fileExists(atPath: provDir.path) {
            try FileManager.default.removeItem(at: provDir)
        }
        statusMessage = "Cleared cached Anisette provisioning data (adi.pb)."
    }

    // MARK: - Private state

    private var process: Process?

    // MARK: - Helpers

    private func ensureLibrariesPresent(in dataDir: URL) async throws {
        let libDir = dataDir.appendingPathComponent("lib/arm64-v8a", isDirectory: true)
        let coreADI = libDir.appendingPathComponent("libCoreADI.so")
        let storeServices = libDir.appendingPathComponent("libstoreservicescore.so")

        if FileManager.default.fileExists(atPath: coreADI.path),
           FileManager.default.fileExists(atPath: storeServices.path) {
            return
        }

        statusMessage = "Downloading Apple authentication libraries (~15 MB)…"
        downloadProgress = 0.1

        let tempAPK = FileManager.default.temporaryDirectory
            .appendingPathComponent("airsign-applemusic-\(UUID().uuidString).apk")
        defer { try? FileManager.default.removeItem(at: tempAPK) }

        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 60
        config.timeoutIntervalForResource = 180
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }

        let (downloadedURL, response) = try await session.download(from: Self.appleMusicAPKURL)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw BeamIPAError.anisetteUnavailable("Failed to download Apple authentication libraries.")
        }
        try FileManager.default.moveItem(at: downloadedURL, to: tempAPK)
        downloadProgress = 0.7

        statusMessage = "Extracting authentication libraries…"
        try FileManager.default.createDirectory(at: libDir, withIntermediateDirectories: true)

        let unzip = Process()
        unzip.executableURL = URL(fileURLWithPath: "/usr/bin/unzip")
        unzip.arguments = [
            "-o", "-j",
            tempAPK.path,
            "lib/arm64-v8a/libCoreADI.so",
            "lib/arm64-v8a/libstoreservicescore.so",
            "-d", libDir.path,
        ]
        unzip.standardOutput = FileHandle.nullDevice
        unzip.standardError = FileHandle.nullDevice
        try unzip.run()
        unzip.waitUntilExit()

        guard unzip.terminationStatus == 0,
              FileManager.default.fileExists(atPath: coreADI.path),
              FileManager.default.fileExists(atPath: storeServices.path) else {
            throw BeamIPAError.anisetteUnavailable("Failed to extract authentication libraries from Apple Music APK.")
        }

        downloadProgress = 1.0
    }

    private func locateHelperBinary() throws -> URL {
        let fm = FileManager.default
        let candidates: [URL?] = [
            // 1. App bundle's Contents/Helpers/ (production path).
            Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/airsign-anisette"),
            Bundle.main.executableURL?
                .deletingLastPathComponent()
                .deletingLastPathComponent()
                .appendingPathComponent("Helpers/airsign-anisette"),
            // 2. Standard auxiliary executable lookup (Contents/MacOS).
            Bundle.main.url(forAuxiliaryExecutable: "airsign-anisette"),
            // 3. Adjacent to the executable (dev/test environments).
            URL(fileURLWithPath: ProcessInfo.processInfo.arguments[0])
                .deletingLastPathComponent()
                .appendingPathComponent("airsign-anisette"),
            // 4. Vendor/bin in repo root (source checkout / Xcode dev runs).
            BeamIPAWorkspace.resolveRepoRoot().appendingPathComponent("Vendor/bin/airsign-anisette"),
        ]

        for candidate in candidates.compactMap({ $0 }) {
            if fm.isExecutableFile(atPath: candidate.path) {
                return candidate
            }
        }

        throw BeamIPAError.anisetteUnavailable(
            "Built-in Anisette helper (airsign-anisette) not found in app bundle. " +
            "Please re-install BeamIPA."
        )
    }

    private func defaultDataDirectory() -> URL {
        let appSupport = FileManager.default
            .urls(for: .applicationSupportDirectory, in: .userDomainMask)
            .first ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
        return appSupport
            .appendingPathComponent("AirSign")
            .appendingPathComponent("anisette")
    }

    private func isServerResponding(port: UInt16) async -> Bool {
        guard let probeURL = URL(string: "http://127.0.0.1:\(port)/health") else { return false }
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 0.6
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        if let (_, response) = try? await session.data(from: probeURL),
           let http = response as? HTTPURLResponse,
           (200..<600).contains(http.statusCode) {
            return true
        }
        return false
    }

    /// Polls `http://127.0.0.1:<port>/health` up to `timeoutSeconds` with 500 ms intervals.
    private func waitUntilReady(
        timeoutSeconds: Int = 15,
        port: UInt16 = EmbeddedAnisetteServer.defaultPort,
        stderrPipe: Pipe
    ) async throws {
        let probeURL = URL(string: "http://127.0.0.1:\(port)/health")!
        let deadline = Date().addingTimeInterval(TimeInterval(timeoutSeconds))
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 1.5
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }

        while Date() < deadline {
            if let (_, response) = try? await session.data(from: probeURL),
               let http = response as? HTTPURLResponse,
               (200..<600).contains(http.statusCode) {
                return
            }
            guard process?.isRunning == true else {
                let errData = stderrPipe.fileHandleForReading.availableData
                let errText = String(data: errData, encoding: .utf8)?
                    .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                let detail = errText.isEmpty ? "exit code \(process?.terminationStatus ?? -1)" : errText
                throw BeamIPAError.anisetteUnavailable(
                    "Built-in Anisette server exited unexpectedly (\(detail))."
                )
            }
            try await Task.sleep(nanoseconds: 500_000_000)
        }
        throw BeamIPAError.anisetteUnavailable(
            "Built-in Anisette server did not become ready within \(timeoutSeconds) seconds."
        )
    }
}
