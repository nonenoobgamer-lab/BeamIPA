// swift-tools-version: 6.0
import Foundation
import PackageDescription

let packageDir = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
let repoRoot = packageDir.deletingLastPathComponent().deletingLastPathComponent()
let ideviceLibDir = repoRoot.appendingPathComponent("Vendor/idevice/lib").path
let ideviceIncludeDir = repoRoot.appendingPathComponent("Vendor/idevice/include").path
let ideviceLibPath = repoRoot.appendingPathComponent("Vendor/idevice/lib/libidevice_ffi.a").path
let ideviceHeaderPath = repoRoot.appendingPathComponent("Vendor/idevice/include/idevice.h").path
let opensslLibDir = repoRoot.appendingPathComponent("Vendor/openssl/lib").path
let opensslIncludeDir = repoRoot.appendingPathComponent("Vendor/openssl/include").path
let hasIDeviceFFI = FileManager.default.fileExists(atPath: ideviceLibPath)
    && FileManager.default.fileExists(atPath: ideviceHeaderPath)

var coreDependencies: [Target.Dependency] = ["CGSAOpenSSL", "CAnisetteBridge"]
var coreSwiftSettings: [SwiftSetting] = []
var coreLinkerSettings: [LinkerSetting] = [
    .linkedFramework("Network"),
    .linkedFramework("Security"),
    .linkedFramework("IOKit"),
    .unsafeFlags([
        "-L", opensslLibDir,
        "-lcrypto",
    ]),
]

var packageTargets: [Target] = [
    .target(
        name: "CGSAOpenSSL",
        cSettings: [
            .unsafeFlags(["-I", opensslIncludeDir]),
        ]
    ),
    .target(
        name: "CAnisetteBridge",
        linkerSettings: [
            .linkedFramework("Foundation"),
            .linkedFramework("IOKit"),
        ]
    ),
]

if hasIDeviceFFI {
    packageTargets.append(
        .systemLibrary(
            name: "CIdevice",
            path: "Sources/CIdevice"
        )
    )
    coreDependencies.append("CIdevice")
    coreSwiftSettings.append(contentsOf: [
        .define("HAS_IDEVICE_FFI"),
        .unsafeFlags(["-Xcc", "-I\(ideviceIncludeDir)"]),
    ])
    coreLinkerSettings.append(
        .unsafeFlags([
            "-L", ideviceLibDir,
            "-lidevice_ffi",
        ])
    )
}

packageTargets.append(contentsOf: [
    .target(
        name: "BeamIPACore",
        dependencies: coreDependencies,
        swiftSettings: coreSwiftSettings,
        linkerSettings: coreLinkerSettings
    ),
    .executableTarget(
        name: "beamipa-cli",
        dependencies: ["BeamIPACore"]
    ),
    .testTarget(
        name: "BeamIPACoreTests",
        dependencies: ["BeamIPACore"]
    ),
])

let package = Package(
    name: "BeamIPACore",
    platforms: [
        .macOS(.v15),
    ],
    products: [
        .library(
            name: "BeamIPACore",
            targets: ["BeamIPACore"]
        ),
        .executable(
            name: "beamipa-cli",
            targets: ["beamipa-cli"]
        ),
    ],
    targets: packageTargets
)
