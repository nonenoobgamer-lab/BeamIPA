import Foundation

/// High-level diagnostic and status helpers for the AirSign workspace and native dependencies.
public enum BeamIPAWorkspace {
    /// Resolves the repository root directory containing `Vendor/` when running from CLI or tests.
    public static func resolveRepoRoot() -> URL {
        let fm = FileManager.default
        if let envRoot = ProcessInfo.processInfo.environment["AIRSIGN_REPO_ROOT"],
           fm.fileExists(atPath: envRoot) {
            return URL(fileURLWithPath: envRoot)
        }

        let cwd = URL(fileURLWithPath: fm.currentDirectoryPath)
        if fm.fileExists(atPath: cwd.appendingPathComponent("Scripts/build-deps.sh").path) {
            return cwd
        }

        return URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent() // BeamIPACore
            .deletingLastPathComponent() // Sources
            .deletingLastPathComponent() // BeamIPACore package
            .deletingLastPathComponent() // Packages
            .deletingLastPathComponent() // Repo root
    }

    /// Inspects whether Phase 1 native binaries (`zsign`, `idevice-ffi`) have been built.
    public static func dependencyStatus(repoRoot: URL? = nil) -> DependencyStatus {
        let root = repoRoot ?? resolveRepoRoot()
        let fm = FileManager.default

        let zsignURL = ZSignRunner.resolveExecutableURL(repoRoot: root)
        let ideviceLib = root.appendingPathComponent("Vendor/idevice/lib/libidevice_ffi.a")
        let ideviceHeader = root.appendingPathComponent("Vendor/idevice/include/idevice.h")

        return DependencyStatus(
            zsignPath: zsignURL?.path,
            ideviceLibraryPath: fm.fileExists(atPath: ideviceLib.path) ? ideviceLib.path : nil,
            ideviceHeaderPath: fm.fileExists(atPath: ideviceHeader.path) ? ideviceHeader.path : nil,
            isIDeviceFFICompiledIn: IDeviceService.isFFICompiledIn
        )
    }
}
