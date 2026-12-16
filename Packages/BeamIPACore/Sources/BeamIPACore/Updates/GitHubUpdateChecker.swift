import Foundation

/// Represents a published release on GitHub Releases.
public struct GitHubRelease: Sendable, Equatable {
    public let tagName: String
    public let version: String
    public let name: String
    public let releaseNotes: String
    public let htmlURL: URL
    public let downloadURL: URL
    public let publishedAt: Date?

    public init(
        tagName: String,
        version: String,
        name: String,
        releaseNotes: String,
        htmlURL: URL,
        downloadURL: URL,
        publishedAt: Date?
    ) {
        self.tagName = tagName
        self.version = version
        self.name = name
        self.releaseNotes = releaseNotes
        self.htmlURL = htmlURL
        self.downloadURL = downloadURL
        self.publishedAt = publishedAt
    }
}

/// Outcome of checking GitHub Releases for a newer version of AirSign.
public enum UpdateCheckResult: Sendable, Equatable {
    case upToDate(currentVersion: String)
    case updateAvailable(currentVersion: String, release: GitHubRelease)
}

/// Checks GitHub Releases API (`releases/latest`) for newer app versions.
public struct GitHubUpdateChecker: Sendable {
    public static let defaultRepository = "nonenoobgamer-lab/BeamIPA"

    public let repository: String

    public init(repository: String = GitHubUpdateChecker.defaultRepository) {
        self.repository = repository
    }

    public func checkForUpdates(
        currentVersion: String = GitHubUpdateChecker.currentAppVersion()
    ) async throws -> UpdateCheckResult {
        let trimmedRepo = repository.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedRepo.isEmpty,
              let url = URL(string: "https://api.github.com/repos/\(trimmedRepo)/releases/latest") else {
            throw BeamIPAError.ioError("Invalid GitHub repository slug: \(repository)")
        }

        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 10
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }

        var request = URLRequest(url: url)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("BeamIPA/\(currentVersion)", forHTTPHeaderField: "User-Agent")

        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw BeamIPAError.ioError("No HTTP response from GitHub Releases.")
        }
        if http.statusCode == 404 {
            throw BeamIPAError.ioError("No public releases found (the repository may still be private or have no published releases).")
        }
        guard (200..<300).contains(http.statusCode) else {
            throw BeamIPAError.ioError("GitHub Releases returned HTTP \(http.statusCode).")
        }

        let release = try Self.parseReleaseJSON(data)
        if Self.isVersion(release.version, newerThan: currentVersion) {
            return .updateAvailable(currentVersion: currentVersion, release: release)
        }
        return .upToDate(currentVersion: currentVersion)
    }

    public static func currentAppVersion() -> String {
        (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String) ?? "1.0"
    }

    /// Parses GitHub's `/releases/latest` JSON payload.
    public static func parseReleaseJSON(_ data: Data) throws -> GitHubRelease {
        struct AssetPayload: Decodable {
            let name: String
            let browser_download_url: String
        }
        struct ReleasePayload: Decodable {
            let tag_name: String
            let name: String?
            let body: String?
            let html_url: String
            let published_at: String?
            let assets: [AssetPayload]?
        }

        let decoded = try JSONDecoder().decode(ReleasePayload.self, from: data)
        guard let htmlURL = URL(string: decoded.html_url) else {
            throw BeamIPAError.ioError("Release JSON missing valid html_url.")
        }

        let normalizedVersion = normalizeVersion(decoded.tag_name)
        let preferredAsset = decoded.assets?.first(where: {
            let lower = $0.name.lowercased()
            return lower.hasSuffix(".dmg") || lower.hasSuffix(".zip") || lower.hasSuffix(".pkg")
        })
        let downloadURL = preferredAsset.flatMap { URL(string: $0.browser_download_url) } ?? htmlURL

        let formatter = ISO8601DateFormatter()
        let publishedDate = decoded.published_at.flatMap { formatter.date(from: $0) }

        return GitHubRelease(
            tagName: decoded.tag_name,
            version: normalizedVersion,
            name: (decoded.name?.isEmpty == false) ? decoded.name! : decoded.tag_name,
            releaseNotes: decoded.body ?? "",
            htmlURL: htmlURL,
            downloadURL: downloadURL,
            publishedAt: publishedDate
        )
    }

    /// Strips leading `v`/`V` and build suffixes (e.g., `v1.2.3-beta` -> `1.2.3`).
    public static func normalizeVersion(_ raw: String) -> String {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.lowercased().hasPrefix("v") {
            s.removeFirst()
        }
        if let dashIndex = s.firstIndex(of: "-") {
            s = String(s[..<dashIndex])
        }
        return s
    }

    /// Semantic version comparison (`1.2.0` > `1.1.9`, `1.0.1` > `1.0`).
    public static func isVersion(_ candidate: String, newerThan current: String) -> Bool {
        let a = normalizeVersion(candidate).split(separator: ".").map { Int($0) ?? 0 }
        let b = normalizeVersion(current).split(separator: ".").map { Int($0) ?? 0 }
        let count = max(a.count, b.count)
        for idx in 0..<count {
            let av = idx < a.count ? a[idx] : 0
            let bv = idx < b.count ? b[idx] : 0
            if av != bv {
                return av > bv
            }
        }
        return false
    }
}
