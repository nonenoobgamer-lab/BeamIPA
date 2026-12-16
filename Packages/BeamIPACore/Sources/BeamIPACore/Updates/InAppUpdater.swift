import Foundation

/// Downloads a `.dmg` release asset from GitHub, mounts it, replaces the running `.app` bundle,
/// and relaunches the updated application—providing a native in-app update experience.
public struct InAppUpdater: Sendable {
    private let session: URLSession

    public init(session: URLSession = .shared) {
        self.session = session
    }

    public func downloadAndInstallUpdate(
        from release: GitHubRelease,
        currentAppURL: URL = Bundle.main.bundleURL,
        onProgress: @Sendable (String, Double) -> Void
    ) async throws -> URL {
        let fm = FileManager.default
        let tempRoot = fm.temporaryDirectory.appendingPathComponent("BeamIPA-Update-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: tempRoot, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tempRoot) }

        onProgress("Downloading \(release.tagName)...", 0.15)
        var request = URLRequest(url: release.downloadURL)
        request.setValue("BeamIPA-Updater", forHTTPHeaderField: "User-Agent")
        request.timeoutInterval = 180

        let (downloadedTempURL, response) = try await session.download(for: request)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            let code = (response as? HTTPURLResponse)?.statusCode ?? -1
            throw BeamIPAError.ioError("Download failed with HTTP \(code).")
        }

        let dmgURL = tempRoot.appendingPathComponent("BeamIPA-Update.dmg")
        try fm.moveItem(at: downloadedTempURL, to: dmgURL)

        onProgress("Mounting update image...", 0.55)
        let mountDir = tempRoot.appendingPathComponent("mount", isDirectory: true)
        try fm.createDirectory(at: mountDir, withIntermediateDirectories: true)

        try runProcess("/usr/bin/hdiutil", arguments: [
            "attach", dmgURL.path,
            "-mountpoint", mountDir.path,
            "-nobrowse", "-quiet", "-readonly",
        ])
        defer {
            _ = try? runProcess("/usr/bin/hdiutil", arguments: ["detach", mountDir.path, "-quiet"])
        }

        guard let newAppURL = try findAppBundle(in: mountDir) else {
            throw BeamIPAError.ioError("No .app bundle found inside the downloaded .dmg.")
        }

        onProgress("Installing BeamIPA \(release.tagName)...", 0.80)
        let targetAppURL = resolveInstallDestination(currentAppURL: currentAppURL, newAppName: newAppURL.lastPathComponent)
        let parentDir = targetAppURL.deletingLastPathComponent()

        guard fm.isWritableFile(atPath: parentDir.path) else {
            throw BeamIPAError.ioError("Permission denied writing to \(parentDir.path). Use Manual Download instead.")
        }

        let stagedURL = parentDir.appendingPathComponent(".\(targetAppURL.lastPathComponent).staging-\(UUID().uuidString)")
        let backupURL = parentDir.appendingPathComponent(".\(targetAppURL.lastPathComponent).backup-\(UUID().uuidString)")
        defer {
            try? fm.removeItem(at: stagedURL)
            try? fm.removeItem(at: backupURL)
        }

        try runProcess("/usr/bin/ditto", arguments: [newAppURL.path, stagedURL.path])
        _ = try? runProcess("/usr/bin/xattr", arguments: ["-dr", "com.apple.quarantine", stagedURL.path])

        if fm.fileExists(atPath: targetAppURL.path) {
            try fm.moveItem(at: targetAppURL, to: backupURL)
        }
        do {
            try fm.moveItem(at: stagedURL, to: targetAppURL)
        } catch {
            if fm.fileExists(atPath: backupURL.path), !fm.fileExists(atPath: targetAppURL.path) {
                try? fm.moveItem(at: backupURL, to: targetAppURL)
            }
            throw error
        }

        onProgress("Relaunching BeamIPA \(release.tagName)...", 1.0)
        return targetAppURL
    }

    /// Schedules a detached relaunch of the updated `.app` bundle right after the current process exits.
    public static func scheduleRelaunch(appURL: URL) throws {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/bin/sh")
        let escaped = appURL.path.replacingOccurrences(of: "'", with: "'\\''")
        proc.arguments = ["-c", "sleep 0.5 && /usr/bin/open -n '\(escaped)'"]
        proc.standardOutput = FileHandle.nullDevice
        proc.standardError = FileHandle.nullDevice
        try proc.run()
    }

    private func findAppBundle(in directory: URL) throws -> URL? {
        let contents = try FileManager.default.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        )
        return contents.first(where: { $0.pathExtension.lowercased() == "app" })
    }

    private func resolveInstallDestination(currentAppURL: URL, newAppName: String) -> URL {
        // If running from a read-only DMG volume or DerivedData, install into /Applications when appropriate,
        // or replace in place when running from /Applications or a writable folder.
        let path = currentAppURL.path
        if currentAppURL.pathExtension.lowercased() == "app",
           !path.hasPrefix("/Volumes/"),
           FileManager.default.isWritableFile(atPath: currentAppURL.deletingLastPathComponent().path) {
            return currentAppURL
        }
        return URL(fileURLWithPath: "/Applications").appendingPathComponent(newAppName)
    }

    @discardableResult
    private func runProcess(_ executable: String, arguments: [String]) throws -> String {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: executable)
        proc.arguments = arguments
        let errPipe = Pipe()
        proc.standardOutput = FileHandle.nullDevice
        proc.standardError = errPipe
        try proc.run()
        proc.waitUntilExit()
        if proc.terminationStatus != 0 {
            let errData = errPipe.fileHandleForReading.readDataToEndOfFile()
            let errText = String(data: errData, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            throw BeamIPAError.ioError(errText.isEmpty ? "\(executable) exited with code \(proc.terminationStatus)." : errText)
        }
        return ""
    }
}
