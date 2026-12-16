import Foundation

/// An `.ipa` file discovered from a GitHub repository, release, or direct URL.
public struct GitHubIPACandidate: Identifiable, Sendable, Equatable {
    public let id: String
    public let fileName: String
    public let downloadURL: URL
    public let sourceLabel: String
    public let sizeBytes: Int64?

    public init(
        id: String,
        fileName: String,
        downloadURL: URL,
        sourceLabel: String,
        sizeBytes: Int64? = nil
    ) {
        self.id = id
        self.fileName = fileName
        self.downloadURL = downloadURL
        self.sourceLabel = sourceLabel
        self.sizeBytes = sizeBytes
    }
}

public struct GitHubIPAUpdateInfo: Sendable, Equatable {
    public let latestTagName: String
    public let latestVersion: String
    public let downloadURL: URL
    public let publishedAt: Date?

    public init(latestTagName: String, latestVersion: String, downloadURL: URL, publishedAt: Date? = nil) {
        self.latestTagName = latestTagName
        self.latestVersion = latestVersion
        self.downloadURL = downloadURL
        self.publishedAt = publishedAt
    }
}

public enum GitHubInputTarget: Sendable, Equatable {
    case directIPA(URL)
    case repository(slug: String)
}

/// Discovers and downloads `.ipa` files from GitHub repository URLs, clone URLs, releases, or direct `.ipa` links.
public struct GitHubIPAFetcher: Sendable {
    private let session: URLSession

    public init(session: URLSession = .shared) {
        self.session = session
    }

    /// Parses a GitHub repository URL, `.git` clone URL, `owner/repo` slug, or direct `.ipa` URL.
    public static func parseInput(_ raw: String) throws -> GitHubInputTarget {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw BeamIPAError.ioError("Enter a GitHub repository URL, clone URL, or .ipa link.")
        }

        // Support SSH clone URLs like git@github.com:owner/repo.git
        if trimmed.hasPrefix("git@github.com:") {
            let path = String(trimmed.dropFirst("git@github.com:".count))
                .replacingOccurrences(of: ".git", with: "")
                .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            let parts = path.split(separator: "/")
            guard parts.count >= 2 else {
                throw BeamIPAError.ioError("Could not parse GitHub repository from SSH URL.")
            }
            return .repository(slug: "\(parts[0])/\(parts[1])")
        }

        // Support shorthand owner/repo
        if !trimmed.contains("://"), trimmed.split(separator: "/").count == 2 {
            let clean = trimmed.replacingOccurrences(of: ".git", with: "")
            return .repository(slug: clean)
        }

        guard let url = URL(string: trimmed) else {
            throw BeamIPAError.ioError("Invalid URL: \(trimmed)")
        }

        // Convert GitHub /blob/<branch>/.../*.ipa URLs to raw.githubusercontent.com
        if url.host?.lowercased() == "github.com",
           url.path.lowercased().hasSuffix(".ipa") {
            let comps = url.pathComponents.filter { $0 != "/" }
            if comps.count >= 4 && comps[2] == "blob" {
                let rawPath = "/\(comps[0])/\(comps[1])/\(comps.dropFirst(3).joined(separator: "/"))"
                if let rawURL = URL(string: "https://raw.githubusercontent.com\(rawPath)") {
                    return .directIPA(rawURL)
                }
            }
            return .directIPA(url)
        }

        if url.path.lowercased().hasSuffix(".ipa") {
            return .directIPA(url)
        }

        guard let host = url.host?.lowercased(), host == "github.com" || host == "www.github.com" else {
            throw BeamIPAError.ioError("Please enter a GitHub repository URL (github.com/owner/repo) or a direct .ipa URL.")
        }

        let comps = url.pathComponents.filter { $0 != "/" }
        guard comps.count >= 2 else {
            throw BeamIPAError.ioError("GitHub URL must include both owner and repository name.")
        }
        let repo = comps[1].hasSuffix(".git") ? String(comps[1].dropLast(4)) : comps[1]
        return .repository(slug: "\(comps[0])/\(repo)")
    }

    /// Searches GitHub Releases first, then the repository file tree for `.ipa` files.
    public func discoverIPAs(from rawInput: String) async throws -> [GitHubIPACandidate] {
        switch try Self.parseInput(rawInput) {
        case let .directIPA(url):
            let name = url.lastPathComponent.isEmpty ? "App.ipa" : url.lastPathComponent
            return [
                GitHubIPACandidate(
                    id: url.absoluteString,
                    fileName: name,
                    downloadURL: url,
                    sourceLabel: "Direct URL",
                    sizeBytes: nil
                ),
            ]

        case let .repository(slug):
            var candidates = try await fetchReleaseIPAs(slug: slug)
            if candidates.isEmpty {
                candidates = try await fetchRepoTreeIPAs(slug: slug)
            }
            guard !candidates.isEmpty else {
                throw BeamIPAError.ioError(
                    "No .ipa files were found in \(slug) Releases or repository files. This repository may only contain source code."
                )
            }
            return candidates
        }
    }

    /// Downloads the selected `.ipa` candidate to a local file URL.
    public func downloadIPA(_ candidate: GitHubIPACandidate, to destinationURL: URL) async throws -> URL {
        var request = URLRequest(url: candidate.downloadURL)
        request.setValue("BeamIPA-Updater", forHTTPHeaderField: "User-Agent")
        request.timeoutInterval = 120

        let (tempURL, response) = try await session.download(for: request)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            let code = (response as? HTTPURLResponse)?.statusCode ?? -1
            throw BeamIPAError.ioError("Failed to download \(candidate.fileName) (HTTP \(code)).")
        }

        let fm = FileManager.default
        if fm.fileExists(atPath: destinationURL.path) {
            try fm.removeItem(at: destinationURL)
        }
        try fm.moveItem(at: tempURL, to: destinationURL)
        return destinationURL
    }

    /// Checks `/releases/latest` (and falls back to `/releases?per_page=5` for pre-releases)
    /// and returns the newest `.ipa` release version if available.
    public func checkLatestIPARelease(for slug: String) async throws -> GitHubIPAUpdateInfo? {
        struct Asset: Decodable {
            let name: String
            let browser_download_url: String
        }
        struct Release: Decodable {
            let tag_name: String
            let published_at: String?
            let assets: [Asset]
        }

        let isoFormatter = ISO8601DateFormatter()

        func extractInfo(from release: Release) -> GitHubIPAUpdateInfo? {
            guard let ipaAsset = release.assets.first(where: { $0.name.lowercased().hasSuffix(".ipa") }),
                  let downloadURL = URL(string: ipaAsset.browser_download_url) else {
                return nil
            }
            return GitHubIPAUpdateInfo(
                latestTagName: release.tag_name,
                latestVersion: GitHubUpdateChecker.normalizeVersion(release.tag_name),
                downloadURL: downloadURL,
                publishedAt: release.published_at.flatMap { isoFormatter.date(from: $0) }
            )
        }

        if let latestURL = URL(string: "https://api.github.com/repos/\(slug)/releases/latest") {
            var request = URLRequest(url: latestURL)
            request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
            request.setValue("BeamIPA-Fetcher", forHTTPHeaderField: "User-Agent")
            request.timeoutInterval = 15

            if let (data, response) = try? await session.data(for: request),
               let http = response as? HTTPURLResponse,
               (200..<300).contains(http.statusCode),
               let release = try? JSONDecoder().decode(Release.self, from: data),
               let info = extractInfo(from: release) {
                return info
            }
        }

        guard let listURL = URL(string: "https://api.github.com/repos/\(slug)/releases?per_page=5") else {
            return nil
        }
        var listRequest = URLRequest(url: listURL)
        listRequest.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        listRequest.setValue("BeamIPA-Fetcher", forHTTPHeaderField: "User-Agent")
        listRequest.timeoutInterval = 15

        let (data, response) = try await session.data(for: listRequest)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            return nil
        }

        let releases = (try? JSONDecoder().decode([Release].self, from: data)) ?? []
        for release in releases {
            if let info = extractInfo(from: release) {
                return info
            }
        }
        return nil
    }

    // MARK: - Private helpers

    private func fetchReleaseIPAs(slug: String) async throws -> [GitHubIPACandidate] {
        guard let url = URL(string: "https://api.github.com/repos/\(slug)/releases?per_page=10") else {
            return []
        }
        var request = URLRequest(url: url)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("BeamIPA-Fetcher", forHTTPHeaderField: "User-Agent")
        request.timeoutInterval = 15

        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw BeamIPAError.ioError("No HTTP response from GitHub.")
        }
        if http.statusCode == 404 {
            throw BeamIPAError.ioError("Repository '\(slug)' was not found or is private.")
        }
        guard (200..<300).contains(http.statusCode) else {
            return []
        }

        struct Asset: Decodable {
            let name: String
            let size: Int64?
            let browser_download_url: String
        }
        struct Release: Decodable {
            let tag_name: String
            let assets: [Asset]
        }

        let releases = (try? JSONDecoder().decode([Release].self, from: data)) ?? []
        var found: [GitHubIPACandidate] = []
        for release in releases {
            for asset in release.assets where asset.name.lowercased().hasSuffix(".ipa") {
                if let downloadURL = URL(string: asset.browser_download_url) {
                    found.append(
                        GitHubIPACandidate(
                            id: "\(release.tag_name):\(asset.name)",
                            fileName: asset.name,
                            downloadURL: downloadURL,
                            sourceLabel: "Release \(release.tag_name)",
                            sizeBytes: asset.size
                        )
                    )
                }
            }
        }
        return found
    }

    private func fetchRepoTreeIPAs(slug: String) async throws -> [GitHubIPACandidate] {
        guard let url = URL(string: "https://api.github.com/repos/\(slug)/git/trees/HEAD?recursive=1") else {
            return []
        }
        var request = URLRequest(url: url)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("BeamIPA-Fetcher", forHTTPHeaderField: "User-Agent")
        request.timeoutInterval = 15

        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            return []
        }

        struct TreeEntry: Decodable {
            let path: String
            let type: String
            let size: Int64?
        }
        struct TreeResponse: Decodable {
            let tree: [TreeEntry]
        }

        let decoded = try? JSONDecoder().decode(TreeResponse.self, from: data)
        var found: [GitHubIPACandidate] = []
        for entry in decoded?.tree ?? [] where entry.type == "blob" && entry.path.lowercased().hasSuffix(".ipa") {
            let encodedPath = entry.path.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? entry.path
            if let rawURL = URL(string: "https://raw.githubusercontent.com/\(slug)/HEAD/\(encodedPath)") {
                let fileName = URL(fileURLWithPath: entry.path).lastPathComponent
                found.append(
                    GitHubIPACandidate(
                        id: "tree:\(entry.path)",
                        fileName: fileName,
                        downloadURL: rawURL,
                        sourceLabel: "Repo file (\(entry.path))",
                        sizeBytes: entry.size
                    )
                )
            }
        }
        return found
    }
}
