import BeamIPACore
import Foundation

struct CLI {
    static func printUsage() {
        let usage = """
        BeamIPA CLI

        Usage:
          beamipa-cli check-deps
          beamipa-cli sign-in --apple-id <email> [--anisette-url <url>]
          beamipa-cli discover [--timeout <seconds>] [--service <bonjour-type>]
          beamipa-cli list-devices
          beamipa-cli inspect-ipa <path-to-ipa>
          beamipa-cli strip-ipa <source-ipa> <output-ipa> [--bundle-id <id>] [--profile <mobileprovision>]
          beamipa-cli sign-ipa <source-ipa> <output-ipa> --cert <p12-or-pem> --profile <mobileprovision> [--key <pem-key>] [--password <pw>] [--bundle-id <id>] [--keep-plugins]
          beamipa-cli pair [<device-name> | --ip <host> --port <port>] --pin <6-digits>
          beamipa-cli install <signed-ipa> --udid <device-udid>
          beamipa-cli list-apps --udid <device-udid>
        """
        print(usage)
    }

    static func run(arguments: [String]) async -> Int32 {
        guard arguments.count >= 2 else {
            printUsage()
            return 1
        }

        let command = arguments[1]
        let rest = Array(arguments.dropFirst(2))

        do {
            switch command {
            case "check-deps":
                try runCheckDeps()
            case "sign-in":
                try await runSignIn(args: rest)
            case "discover":
                try await runDiscover(args: rest)
            case "list-devices":
                try await runListDevices()
            case "inspect-ipa":
                try runInspectIPA(args: rest)
            case "strip-ipa":
                try runStripIPA(args: rest)
            case "sign-ipa":
                try runSignIPA(args: rest)
            case "pair":
                try await runPair(args: rest)
            case "install":
                try await runInstall(args: rest)
            case "list-apps":
                try await runListApps(args: rest)
            case "-h", "--help", "help":
                printUsage()
            default:
                fputs("Unknown command: \(command)\n\n", stderr)
                printUsage()
                return 1
            }
            return 0
        } catch {
            fputs("Error: \(error.localizedDescription)\n", stderr)
            return 1
        }
    }

    private static func runCheckDeps() throws {
        let status = BeamIPAWorkspace.dependencyStatus()
        let probe = NativeAnisetteProbe()
        print("BeamIPA Dependency Status")
        print("---------------------------------")
        print("zsign binary     : \(status.zsignPath ?? "NOT FOUND (run Scripts/build-deps.sh --zsign-only)")")
        print("idevice static   : \(status.ideviceLibraryPath ?? "NOT FOUND (run Scripts/build-deps.sh --idevice-only)")")
        print("idevice header   : \(status.ideviceHeaderPath ?? "NOT FOUND")")
        print("idevice FFI link : \(status.isIDeviceFFICompiledIn ? "YES" : "NO")")
        print("AuthKit runtime  : \(probe.isAuthKitRuntimeAvailable() ? "AVAILABLE" : "UNAVAILABLE")")
    }

    private static func runSignIn(args: [String]) async throws {
        guard let appleID = value(forFlag: "--apple-id", in: args), !appleID.isEmpty else {
            throw BeamIPAError.authenticationFailed("Expected --apple-id <email>")
        }
        let anisetteURL = value(forFlag: "--anisette-url", in: args).flatMap { URL(string: $0) }
        let anisetteProvider = CompositeAnisetteProvider(fallbackURL: anisetteURL)

        fputs("Apple ID password: ", stderr)
        let password = String(cString: getpass(""))
        let client = AppleDeveloperAuthClient(anisetteProvider: anisetteProvider)
        let session = try await client.authenticate(appleID: appleID, password: password) {
            fputs("Enter 6-digit 2FA verification code: ", stderr)
            return readLine() ?? ""
        }
        print("Signed in as \(session.appleID)")
        print("Team : \(session.teamName) (\(session.teamID))")
        print("DSID : \(session.dsid)")
    }

    private static func runDiscover(args: [String]) async throws {
        let timeoutSeconds = Double(value(forFlag: "--timeout", in: args) ?? "5") ?? 5
        let service = value(forFlag: "--service", in: args) ?? AppleTVDiscovery.remoteManualPairingServiceType
        print("Scanning Bonjour for \(service) for \(Int(timeoutSeconds))s...")
        let discovery = AppleTVDiscovery()
        let devices = try await discovery.discoverOnce(
            serviceType: service,
            timeout: .seconds(timeoutSeconds)
        )
        if devices.isEmpty {
            print("No devices discovered.")
            return
        }
        for device in devices {
            print("- \(device.name) [\(device.serviceType)] iface=\(device.interfaceName ?? "any")")
        }
    }

    private static func runListDevices() async throws {
        let macDevices = await MacPairedDeviceScanner().scan()
        print("Mac-paired & connected devices (\(macDevices.count)):")
        if macDevices.isEmpty {
            print("  (none detected)")
            return
        }
        for dev in macDevices {
            let modelInfo = dev.marketingName ?? dev.productType ?? dev.platform.rawValue
            let osInfo = dev.osVersion.map { "OS \($0)" } ?? ""
            let state = dev.isAvailable ? "online" : "offline"
            print("- \(dev.name) [\(dev.platform.rawValue)] udid=\(dev.udid) (\(modelInfo)\(osInfo.isEmpty ? "" : ", \(osInfo)")) via \(dev.transport.rawValue) [\(dev.pairingSourceSummary)] (\(state))")
        }
    }

    private static func runInspectIPA(args: [String]) throws {
        guard let path = args.first else {
            throw BeamIPAError.invalidIPA("Missing <path-to-ipa>")
        }
        let manifest = try IPAPatcher().inspectIPA(at: URL(fileURLWithPath: path))
        print("App Bundle    : \(manifest.appBundleName)")
        print("Display Name  : \(manifest.displayName)")
        print("Bundle ID     : \(manifest.originalBundleID)")
        print("Version       : \(manifest.shortVersion ?? "-") (\(manifest.bundleVersion ?? "-"))")
        print("Provisioned   : \(manifest.embeddedProvisioningProfile ? "YES" : "NO")")
        print("PlugIns       : \(manifest.discoveredPlugIns.isEmpty ? "none" : manifest.discoveredPlugIns.joined(separator: ", "))")
    }

    private static func runStripIPA(args: [String]) throws {
        let positional = positionalArgs(in: args, flagsWithValues: ["--bundle-id", "--profile"])
        guard positional.count >= 2 else {
            throw BeamIPAError.invalidIPA("Expected <source-ipa> <output-ipa>")
        }
        let bundleID = value(forFlag: "--bundle-id", in: args)
        let profileURL = value(forFlag: "--profile", in: args).map { URL(fileURLWithPath: $0) }
        let manifest = try IPAPatcher().patchIPA(
            sourceIPA: URL(fileURLWithPath: positional[0]),
            outputIPA: URL(fileURLWithPath: positional[1]),
            newBundleID: bundleID,
            provisioningProfileURL: profileURL,
            stripExtensions: true
        )
        print("Patched IPA written to \(positional[1])")
        print("Effective Bundle ID : \(manifest.effectiveBundleID)")
        print("Stripped PlugIns    : \(manifest.strippedPlugIns.isEmpty ? "none" : manifest.strippedPlugIns.joined(separator: ", "))")
    }

    private static func runSignIPA(args: [String]) throws {
        let flagsWithValues: Set<String> = ["--cert", "--key", "--password", "--profile", "--bundle-id"]
        let positional = positionalArgs(in: args, flagsWithValues: flagsWithValues)
        guard positional.count >= 2 else {
            throw BeamIPAError.invalidIPA("Expected <source-ipa> <output-ipa>")
        }
        guard let certPath = value(forFlag: "--cert", in: args),
              let profilePath = value(forFlag: "--profile", in: args) else {
            throw BeamIPAError.missingDependency("--cert and --profile are required")
        }

        let options = ZSignOptions(
            certificatePath: URL(fileURLWithPath: certPath),
            privateKeyPath: value(forFlag: "--key", in: args).map { URL(fileURLWithPath: $0) },
            password: value(forFlag: "--password", in: args),
            provisioningProfilePath: URL(fileURLWithPath: profilePath),
            bundleID: value(forFlag: "--bundle-id", in: args)
        )
        let stripExtensions = !args.contains("--keep-plugins")
        let result = try SigningPipeline().signIPA(
            sourceIPA: URL(fileURLWithPath: positional[0]),
            outputIPA: URL(fileURLWithPath: positional[1]),
            options: options,
            stripExtensions: stripExtensions
        )
        print("Signed IPA written to \(result.signedIPAURL.path)")
        print("Bundle ID       : \(result.manifest.effectiveBundleID)")
        print("Stripped PlugIns: \(result.manifest.strippedPlugIns.isEmpty ? "none" : result.manifest.strippedPlugIns.joined(separator: ", "))")
    }

    private static func runPair(args: [String]) async throws {
        let flagsWithValues: Set<String> = ["--pin", "--ip", "--port", "--name"]
        let positional = positionalArgs(in: args, flagsWithValues: flagsWithValues)
        guard let pin = value(forFlag: "--pin", in: args) else {
            throw BeamIPAError.pairingFailed("Expected [<device-name> | --ip <host> --port <port>] --pin <6-digits>")
        }

        let service = IDeviceService()
        let record: PairingRecord
        if let ip = value(forFlag: "--ip", in: args),
           let portStr = value(forFlag: "--port", in: args),
           let port = UInt16(portStr) {
            record = try await service.pairWirelessly(
                ipAddress: ip,
                port: port,
                pinCode: pin,
                deviceName: value(forFlag: "--name", in: args) ?? positional.first
            )
        } else if let name = positional.first {
            let target = DiscoveredDevice(
                id: name,
                name: name,
                serviceType: AppleTVDiscovery.remoteManualPairingServiceType,
                domain: "local."
            )
            record = try await service.pairWirelessly(discoveredDevice: target, pinCode: pin)
        } else {
            throw BeamIPAError.pairingFailed("Provide either <device-name> or --ip <host> --port <port>.")
        }
        print("Paired \(record.deviceName) (\(record.udid))")
    }

    private static func runInstall(args: [String]) async throws {
        let positional = positionalArgs(in: args, flagsWithValues: ["--udid"])
        guard let ipaPath = positional.first,
              let udid = value(forFlag: "--udid", in: args) else {
            throw BeamIPAError.invalidIPA("Expected <signed-ipa> --udid <device-udid>")
        }
        try await IDeviceService().installIPA(at: URL(fileURLWithPath: ipaPath), onto: udid)
        print("Installed \(ipaPath) onto \(udid)")
    }

    private static func runListApps(args: [String]) async throws {
        guard let udid = value(forFlag: "--udid", in: args) else {
            throw BeamIPAError.deviceNotPaired("Missing --udid <device-udid>")
        }
        let apps = try await IDeviceService().listInstalledApps(on: udid)
        for app in apps {
            print("- \(app.bundleID) (\(app.displayName)) signer=\(app.signerIdentity ?? "-")")
        }
    }

    private static func value(forFlag flag: String, in args: [String]) -> String? {
        guard let idx = args.firstIndex(of: flag), idx + 1 < args.count else {
            return nil
        }
        return args[idx + 1]
    }

    private static func positionalArgs(in args: [String], flagsWithValues: Set<String>) -> [String] {
        var result: [String] = []
        var skipNext = false
        for arg in args {
            if skipNext {
                skipNext = false
                continue
            }
            if flagsWithValues.contains(arg) {
                skipNext = true
                continue
            }
            if arg.hasPrefix("--") {
                continue
            }
            result.append(arg)
        }
        return result
    }
}

let exitCode = await CLI.run(arguments: CommandLine.arguments)
exit(exitCode)
