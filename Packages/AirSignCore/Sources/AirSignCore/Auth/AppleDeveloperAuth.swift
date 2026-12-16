import CGSAOpenSSL
import Foundation
import Security

/// Authenticated Apple ID GrandSlam session artifact.
public struct AppleDeveloperSession: Codable, Sendable, Equatable {
    public let appleID: String
    public let dsid: String
    public let teamID: String
    public let teamName: String
    public let appIDAuthToken: String
    public let anisette: AnisetteHeaders
    public let createdAt: Date

    public init(
        appleID: String,
        dsid: String,
        teamID: String,
        teamName: String,
        appIDAuthToken: String,
        anisette: AnisetteHeaders,
        createdAt: Date = Date()
    ) {
        self.appleID = appleID
        self.dsid = dsid
        self.teamID = teamID
        self.teamName = teamName
        self.appIDAuthToken = appIDAuthToken
        self.anisette = anisette
        self.createdAt = createdAt
    }
}

/// Downloaded Personal Team provisioning profile and certificate metadata.
public struct ProvisioningArtifact: Sendable, Equatable {
    public let bundleID: String
    public let teamID: String
    public let profileData: Data
    public let profileURL: URL
    public let expirationDate: Date
    public let signerIdentity: String

    public init(
        bundleID: String,
        teamID: String,
        profileData: Data,
        profileURL: URL,
        expirationDate: Date,
        signerIdentity: String
    ) {
        self.bundleID = bundleID
        self.teamID = teamID
        self.profileData = profileData
        self.profileURL = profileURL
        self.expirationDate = expirationDate
        self.signerIdentity = signerIdentity
    }
}

/// Contract for GrandSlam authentication and Apple Developer Portal Personal Team provisioning.
public protocol AppleDeveloperAuthServing: Sendable {
    func authenticate(
        appleID: String,
        password: String,
        twoFactorCodeProvider: @escaping @Sendable () async throws -> String
    ) async throws -> AppleDeveloperSession

    func ensureSigningIdentity(
        session: AppleDeveloperSession,
        machineName: String
    ) async throws -> StoredSigningIdentity

    func ensureProvisioningProfile(
        session: AppleDeveloperSession,
        bundleID: String,
        appName: String,
        deviceUDID: String,
        deviceName: String,
        platform: DevicePlatform
    ) async throws -> ProvisioningArtifact
}

/// Implements Apple ID GrandSlam SRP-6a + 2FA authentication and Xcode QH65B2 Developer Portal provisioning.
public struct AppleDeveloperAuthClient: AppleDeveloperAuthServing {
    private static let gsaEndpoint = URL(string: "https://gsa.apple.com/grandslam/GsService2")!
    private static let trustedDeviceVerifyEndpoint = URL(string: "https://gsa.apple.com/auth/verify/trusteddevice")!
    private static let trustedDeviceValidateEndpoint = URL(string: "https://gsa.apple.com/grandslam/GsService2/validate")!
    private static let devServicesBaseURL = URL(string: "https://developerservices2.apple.com/services/QH65B2/")!
    private static let devServicesV1URL = URL(string: "https://developerservices2.apple.com/services/v1/")!
    private static let xcodeClientID = "XABBG36SBA"
    private static let xcodeProtocolVersion = "QH65B2"
    private static let xcodeAppInfo = "com.apple.gs.xcode.auth"

    public let anisetteProvider: any AnisetteProviding
    public let keychainStore: AirSignKeychainStore
    public let storagePaths: AirSignStoragePaths

    public init(
        anisetteProvider: any AnisetteProviding = CompositeAnisetteProvider(),
        keychainStore: AirSignKeychainStore = AirSignKeychainStore(),
        storagePaths: AirSignStoragePaths = AirSignStoragePaths()
    ) {
        self.anisetteProvider = anisetteProvider
        self.keychainStore = keychainStore
        self.storagePaths = storagePaths
    }

    // MARK: - GrandSlam SRP + 2FA Authentication

    public func authenticate(
        appleID: String,
        password: String,
        twoFactorCodeProvider: @escaping @Sendable () async throws -> String
    ) async throws -> AppleDeveloperSession {
        let trimmedAppleID = appleID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedAppleID.isEmpty, !password.isEmpty else {
            throw AirSignError.authenticationFailed("Apple ID and password are required.")
        }

        let maxAttempts = (anisetteProvider is CompositeAnisetteProvider) ? 3 : 1
        var lastError: Error?
        var preferredNon503Error: Error?

        for attempt in 0..<maxAttempts {
            let anisette: AnisetteHeaders
            if let composite = anisetteProvider as? CompositeAnisetteProvider {
                anisette = try await composite.fetchAnisetteHeaders(candidateOffset: attempt)
            } else {
                anisette = try await anisetteProvider.fetchAnisetteHeaders()
            }

            // Isolated ephemeral URLSession avoids HTTP connection-reuse 503s against gsa.apple.com.
            let sessionConfig = URLSessionConfiguration.ephemeral
            sessionConfig.timeoutIntervalForRequest = 30
            sessionConfig.requestCachePolicy = .reloadIgnoringLocalCacheData
            let urlSession = URLSession(configuration: sessionConfig)
            defer { urlSession.invalidateAndCancel() }

            do {
                return try await performGSAAuth(
                    appleID: trimmedAppleID,
                    password: password,
                    anisette: anisette,
                    urlSession: urlSession,
                    allowTwoFactorRetry: true,
                    twoFactorCodeProvider: twoFactorCodeProvider
                )
            } catch {
                lastError = error
                let desc = error.localizedDescription
                let isHTTP503 = desc.contains("HTTP 503")
                if !isHTTP503 {
                    preferredNon503Error = error
                }
                let shouldRotateServer = isHTTP503
                    || desc.contains("-36607")
                    || desc.contains("-80043")
                    || desc.contains("-80045")
                    || desc.contains("-80046")
                if !shouldRotateServer || attempt + 1 >= maxAttempts {
                    throw preferredNon503Error ?? error
                }
                // Wait 5s before retrying GSA to avoid rapid back-to-back SRP 503s.
                try? await Task.sleep(nanoseconds: 5_000_000_000)
            }
        }
        throw preferredNon503Error ?? lastError ?? AirSignError.authenticationFailed("Apple GrandSlam returned HTTP 503.")
    }

    private func performGSAAuth(
        appleID: String,
        password: String,
        anisette: AnisetteHeaders,
        urlSession: URLSession,
        allowTwoFactorRetry: Bool,
        twoFactorCodeProvider: @escaping @Sendable () async throws -> String
    ) async throws -> AppleDeveloperSession {
        var clientDict = makeClientDictionary(anisette: anisette)
        clientDict["bootstrap"] = true
        clientDict["icscrec"] = true
        clientDict["loc"] = Locale.current.identifier
        clientDict["pbe"] = false
        clientDict["prkgen"] = true
        clientDict["svct"] = "iCloud"

        var aBuf = [UInt8](repeating: 0, count: 256)
        var aLen: Int = 0
        guard let srpCtx = airsign_srp_new(&aBuf, &aLen) else {
            throw AirSignError.authenticationFailed("Failed to initialize SRP-6a context.")
        }
        defer { airsign_srp_free(srpCtx) }

        let aData = Data(aBuf.prefix(aLen))
        let ps = ["s2k", "s2k_fo"]

        var transcript = Data()
        transcript.append(Data("s2k,s2k_fo|".utf8))

        let initParams: [String: Any] = [
            "A2k": aData,
            "ps": ps,
            "cpd": clientDict,
            "u": appleID,
            "o": "init",
        ]

        let initResponse = try await sendGSARequest(
            parameters: initParams,
            anisette: anisette,
            urlSession: urlSession
        )

        guard let c = initResponse["c"] as? String,
              let salt = initResponse["s"] as? Data,
              let iterations = initResponse["i"] as? NSNumber,
              let serverB = initResponse["B"] as? Data else {
            throw AirSignError.authenticationFailed("GrandSlam init response missing challenge parameters.")
        }

        let sp = initResponse["sp"] as? String
        let isS2K = (sp == "s2k")
        transcript.append(Data("|".utf8))
        if let sp {
            transcript.append(Data(sp.utf8))
        }

        var m1Buf = [UInt8](repeating: 0, count: 32)
        var sessionKeyBuf = [UInt8](repeating: 0, count: 32)
        let challengeOK = salt.withUnsafeBytes { saltRaw in
            serverB.withUnsafeBytes { bRaw in
                appleID.withCString { userPtr in
                    password.withCString { passPtr in
                        airsign_srp_process_challenge(
                            srpCtx,
                            userPtr,
                            passPtr,
                            isS2K,
                            saltRaw.baseAddress?.assumingMemoryBound(to: UInt8.self),
                            saltRaw.count,
                            iterations.uint32Value,
                            bRaw.baseAddress?.assumingMemoryBound(to: UInt8.self),
                            bRaw.count,
                            &m1Buf,
                            &sessionKeyBuf
                        )
                    }
                }
            }
        }
        guard challengeOK else {
            throw AirSignError.authenticationFailed("SRP challenge processing failed.")
        }

        let completeParams: [String: Any] = [
            "c": c,
            "M1": Data(m1Buf),
            "cpd": clientDict,
            "u": appleID,
            "o": "complete",
        ]

        let completeResponse = try await sendGSARequest(
            parameters: completeParams,
            anisette: anisette,
            urlSession: urlSession
        )

        guard let m2Data = completeResponse["M2"] as? Data else {
            throw AirSignError.authenticationFailed("GrandSlam complete response missing M2 proof.")
        }
        let m2Valid = m2Data.withUnsafeBytes { m2Raw in
            airsign_srp_verify_m2(
                srpCtx,
                m2Raw.baseAddress?.assumingMemoryBound(to: UInt8.self),
                m2Raw.count
            )
        }
        guard m2Valid else {
            throw AirSignError.authenticationFailed("Server M2 session proof verification failed.")
        }

        transcript.append(Data("|".utf8))
        if let spd = completeResponse["spd"] as? Data {
            appendLengthPrefixed(&transcript, spd)
        }
        transcript.append(Data("|".utf8))
        if let sc = completeResponse["sc"] as? Data {
            appendLengthPrefixed(&transcript, sc)
        }
        transcript.append(Data("|".utf8))

        if let npData = completeResponse["np"] as? Data {
            let npValid = transcript.withUnsafeBytes { trRaw in
                npData.withUnsafeBytes { npRaw in
                    airsign_gsa_verify_np(
                        sessionKeyBuf,
                        sessionKeyBuf.count,
                        trRaw.baseAddress?.assumingMemoryBound(to: UInt8.self),
                        trRaw.count,
                        npRaw.baseAddress?.assumingMemoryBound(to: UInt8.self),
                        npRaw.count
                    )
                }
            }
            guard npValid else {
                throw AirSignError.authenticationFailed("Negotiated protocol HMAC verification failed.")
            }
        }

        guard let spd = completeResponse["spd"] as? Data else {
            throw AirSignError.authenticationFailed("GrandSlam response missing encrypted session payload.")
        }
        let decryptedSPD = try decryptSPD(sessionKey: sessionKeyBuf, spd: spd)
        guard let decryptedDict = try PropertyListSerialization.propertyList(
            from: decryptedSPD,
            options: [],
            format: nil
        ) as? [String: Any],
              let adsid = decryptedDict["adsid"] as? String,
              let idmsToken = decryptedDict["GsIdmsToken"] as? String else {
            throw AirSignError.authenticationFailed("Failed to decode decrypted GrandSlam payload.")
        }

        let statusDict = completeResponse["Status"] as? [String: Any]
        if let authType = statusDict?["au"] as? String, authType == "trustedDeviceSecondaryAuth" {
            guard allowTwoFactorRetry else {
                throw AirSignError.authenticationFailed("Two-factor authentication did not complete.")
            }
            try await handleTwoFactor(
                dsid: adsid,
                idmsToken: idmsToken,
                anisette: anisette,
                urlSession: urlSession,
                twoFactorCodeProvider: twoFactorCodeProvider
            )
            return try await performGSAAuth(
                appleID: appleID,
                password: password,
                anisette: anisette,
                urlSession: urlSession,
                allowTwoFactorRetry: false,
                twoFactorCodeProvider: twoFactorCodeProvider
            )
        }

        guard let sk = decryptedDict["sk"] as? Data,
              let tokenCookie = decryptedDict["c"] as? Data else {
            throw AirSignError.authenticationFailed("Decrypted GrandSlam payload missing sk or c.")
        }

        let xcodeToken = try await fetchAppToken(
            dsid: adsid,
            idmsToken: idmsToken,
            sk: sk,
            c: tokenCookie,
            clientDict: clientDict,
            anisette: anisette,
            urlSession: urlSession
        )

        let preliminary = AppleDeveloperSession(
            appleID: appleID,
            dsid: adsid,
            teamID: "",
            teamName: "",
            appIDAuthToken: xcodeToken,
            anisette: anisette
        )

        let teams = try await fetchTeams(session: preliminary, urlSession: urlSession)
        guard let selectedTeam = teams.first else {
            throw AirSignError.authenticationFailed("No developer team returned for this Apple ID.")
        }

        let finalSession = AppleDeveloperSession(
            appleID: appleID,
            dsid: adsid,
            teamID: selectedTeam.teamID,
            teamName: selectedTeam.name,
            appIDAuthToken: xcodeToken,
            anisette: anisette
        )
        try keychainStore.saveSession(finalSession)
        return finalSession
    }

    // MARK: - Certificate & Provisioning Profile Automation

    public func ensureSigningIdentity(
        session: AppleDeveloperSession,
        machineName: String = Host.current().localizedName ?? "AirSign"
    ) async throws -> StoredSigningIdentity {
        if let cached = try keychainStore.loadSigningIdentity(teamID: session.teamID) {
            return cached
        }

        var csrPtr: UnsafeMutablePointer<UInt8>?
        var csrLen: Int = 0
        var keyPtr: UnsafeMutablePointer<UInt8>?
        var keyLen: Int = 0
        let csrOK = "AirSign".withCString { cnPtr in
            airsign_generate_csr(cnPtr, &csrPtr, &csrLen, &keyPtr, &keyLen)
        }
        guard csrOK, let csrPtr, let keyPtr else {
            throw AirSignError.authenticationFailed("Failed to generate 2048-bit RSA CSR.")
        }
        defer {
            airsign_crypto_free(csrPtr)
            airsign_crypto_free(keyPtr)
        }

        let csrData = Data(bytes: csrPtr, count: csrLen)
        let keyData = Data(bytes: keyPtr, count: keyLen)
        guard let csrString = String(data: csrData, encoding: .utf8) else {
            throw AirSignError.authenticationFailed("CSR encoding failed.")
        }

        let urlSession = URLSession(configuration: .ephemeral)
        defer { urlSession.invalidateAndCancel() }

        let response = try await sendDevServicesRequest(
            action: "ios/submitDevelopmentCSR.action",
            additionalParameters: [
                "csrContent": csrString,
                "machineId": UUID().uuidString,
                "machineName": machineName,
            ],
            session: session,
            teamID: session.teamID,
            urlSession: urlSession
        )

        let certDict = response["certRequest"] as? [String: Any]
        let certContent: Data?
        if let rawData = certDict?["certContent"] as? Data {
            certContent = rawData
        } else if let b64 = certDict?["certificateContent"] as? String {
            certContent = Data(base64Encoded: b64)
        } else {
            certContent = nil
        }

        guard let certContent else {
            throw AirSignError.authenticationFailed(
                describePortalError(response) ?? "Apple Developer Portal did not return a certificate."
            )
        }

        let p12Password = ""
        var p12Ptr: UnsafeMutablePointer<UInt8>?
        var p12Len: Int = 0
        var cnPtr: UnsafeMutablePointer<CChar>?

        let built = certContent.withUnsafeBytes { certRaw in
            keyData.withUnsafeBytes { keyRaw in
                p12Password.withCString { passPtr in
                    airsign_build_p12(
                        certRaw.baseAddress?.assumingMemoryBound(to: UInt8.self),
                        certRaw.count,
                        keyRaw.baseAddress?.assumingMemoryBound(to: UInt8.self),
                        keyRaw.count,
                        passPtr,
                        &p12Ptr,
                        &p12Len,
                        &cnPtr
                    )
                }
            }
        }
        guard built, let p12Ptr else {
            throw AirSignError.authenticationFailed("Failed to assemble .p12 signing identity.")
        }
        defer {
            airsign_crypto_free(p12Ptr)
            if let cnPtr { airsign_crypto_free(cnPtr) }
        }

        let commonName = cnPtr.map { String(cString: $0) } ?? "Apple Development"
        let p12Data = Data(bytes: p12Ptr, count: p12Len)
        let identity = StoredSigningIdentity(
            teamID: session.teamID,
            commonName: commonName,
            p12Data: p12Data,
            password: p12Password
        )
        try keychainStore.saveSigningIdentity(identity)
        return identity
    }

    private static func extractLeafCertificateDER(fromP12Data p12Data: Data, password: String) -> Data? {
        let options: [String: Any] = [kSecImportExportPassphrase as String: password]
        var items: CFArray?
        let status = SecPKCS12Import(p12Data as CFData, options as CFDictionary, &items)
        guard status == errSecSuccess,
              let entries = items as? [[String: Any]] else {
            return nil
        }
        for entry in entries {
            if let identityAny = entry[kSecImportItemIdentity as String] {
                let identity = identityAny as! SecIdentity
                var cert: SecCertificate?
                if SecIdentityCopyCertificate(identity, &cert) == errSecSuccess, let cert {
                    return SecCertificateCopyData(cert) as Data
                }
            }
        }
        return nil
    }

    public func ensureProvisioningProfile(
        session: AppleDeveloperSession,
        bundleID: String,
        appName: String,
        deviceUDID: String,
        deviceName: String,
        platform: DevicePlatform
    ) async throws -> ProvisioningArtifact {
        let urlSession = URLSession(configuration: .ephemeral)
        defer { urlSession.invalidateAndCancel() }

        var identity = try await ensureSigningIdentity(session: session)

        // 1. Ensure device is registered on the Personal Team
        let devicesResp = try await sendDevServicesRequest(
            action: "ios/listDevices.action",
            additionalParameters: [:],
            session: session,
            teamID: session.teamID,
            urlSession: urlSession
        )
        let existingDevices = (devicesResp["devices"] as? [[String: Any]]) ?? []
        let deviceRegistered = existingDevices.contains {
            ($0["deviceNumber"] as? String)?.caseInsensitiveCompare(deviceUDID) == .orderedSame
        }
        if !deviceRegistered {
            let addDevResp = try await sendDevServicesRequest(
                action: "ios/addDevice.action",
                additionalParameters: [
                    "deviceNumber": deviceUDID,
                    "name": deviceName,
                ],
                session: session,
                teamID: session.teamID,
                urlSession: urlSession
            )
            if addDevResp["device"] == nil, let errMsg = describePortalError(addDevResp) {
                throw AirSignError.authenticationFailed("Device registration failed: \(errMsg)")
            }
        }

        // 2. Ensure App ID is registered
        let appIDsResp = try await sendDevServicesRequest(
            action: "ios/listAppIds.action",
            additionalParameters: [:],
            session: session,
            teamID: session.teamID,
            urlSession: urlSession
        )
        let existingAppIDs = (appIDsResp["appIds"] as? [[String: Any]]) ?? []
        let appIdID: String
        if let matched = existingAppIDs.first(where: { ($0["identifier"] as? String) == bundleID }),
           let existingID = matched["appIdId"] as? String {
            appIdID = existingID
        } else {
            let sanitizedName = appName.unicodeScalars
                .filter { CharacterSet.alphanumerics.contains($0) || $0 == " " }
                .map(String.init)
                .joined()
                .trimmingCharacters(in: .whitespaces)
            let addAppResp = try await sendDevServicesRequest(
                action: "ios/addAppId.action",
                additionalParameters: [
                    "identifier": bundleID,
                    "name": sanitizedName.isEmpty ? "AirSignApp" : sanitizedName,
                ],
                session: session,
                teamID: session.teamID,
                urlSession: urlSession
            )
            if let createdDict = addAppResp["appId"] as? [String: Any],
               let createdID = createdDict["appIdId"] as? String {
                appIdID = createdID
            } else {
                throw AirSignError.authenticationFailed(
                    describePortalError(addAppResp) ?? "Failed to register App ID \(bundleID)."
                )
            }
        }

        func downloadEncodedProfile() async throws -> Data {
            let profResp = try await sendDevServicesRequest(
                action: "ios/downloadTeamProvisioningProfile.action",
                additionalParameters: ["appIdId": appIdID],
                session: session,
                teamID: session.teamID,
                urlSession: urlSession
            )
            guard let profDict = profResp["provisioningProfile"] as? [String: Any],
                  let encoded = profDict["encodedProfile"] as? Data else {
                throw AirSignError.authenticationFailed(
                    describePortalError(profResp) ?? "Failed to download provisioning profile for \(bundleID)."
                )
            }
            return encoded
        }

        // 3. Download team provisioning profile & self-heal stale cert or missing device UDID (prevents 0xe8008015)
        var encodedProfile = try await downloadEncodedProfile()
        if let parsed = ProvisioningProfileParser.parse(data: encodedProfile) {
            if let localCertDER = Self.extractLeafCertificateDER(fromP12Data: identity.p12Data, password: identity.password),
               !parsed.developerCertificates.isEmpty,
               !parsed.developerCertificates.contains(localCertDER) {
                try? keychainStore.deleteSigningIdentity(teamID: session.teamID)
                identity = try await ensureSigningIdentity(session: session)
                encodedProfile = try await downloadEncodedProfile()
            }

            if let updatedParsed = ProvisioningProfileParser.parse(data: encodedProfile),
               !updatedParsed.provisionedDeviceUDIDs.isEmpty,
               !updatedParsed.provisionedDeviceUDIDs.contains(where: { $0.caseInsensitiveCompare(deviceUDID) == .orderedSame }) {
                _ = try? await sendDevServicesRequest(
                    action: "ios/addDevice.action",
                    additionalParameters: [
                        "deviceNumber": deviceUDID,
                        "name": deviceName,
                    ],
                    session: session,
                    teamID: session.teamID,
                    urlSession: urlSession
                )
                encodedProfile = try await downloadEncodedProfile()
            }
        }

        try storagePaths.ensureDirectoriesExist()
        let profileURL = storagePaths.profileURL(for: bundleID)
        try encodedProfile.write(to: profileURL, options: .atomic)

        let expiration = Date().addingTimeInterval(TimeInterval(AppleIDGuardrails.certificateLifespanDays * 24 * 3600))
        return ProvisioningArtifact(
            bundleID: bundleID,
            teamID: session.teamID,
            profileData: encodedProfile,
            profileURL: profileURL,
            expirationDate: expiration,
            signerIdentity: identity.commonName
        )
    }

    // MARK: - Private Network & Crypto Helpers

    private func handleTwoFactor(
        dsid: String,
        idmsToken: String,
        anisette: AnisetteHeaders,
        urlSession: URLSession,
        twoFactorCodeProvider: @escaping @Sendable () async throws -> String
    ) async throws {
        let identityToken = Data("\(dsid):\(idmsToken)".utf8).base64EncodedString()
        var headers = makeDevPortalHeaders(anisette: anisette)
        headers["X-Apple-Identity-Token"] = identityToken

        var triggerReq = URLRequest(url: Self.trustedDeviceVerifyEndpoint)
        triggerReq.httpMethod = "GET"
        for (k, v) in headers { triggerReq.setValue(v, forHTTPHeaderField: k) }

        let (_, triggerResp) = try await urlSession.data(for: triggerReq)
        if let http = triggerResp as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            throw AirSignError.authenticationFailed("Failed to trigger Apple 2FA prompt (HTTP \(http.statusCode)).")
        }

        let code = try await twoFactorCodeProvider()
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard code.count == 6, code.allSatisfy(\.isNumber) else {
            throw AirSignError.authenticationFailed("2FA verification code must be 6 digits.")
        }

        var validateReq = URLRequest(url: Self.trustedDeviceValidateEndpoint)
        validateReq.httpMethod = "GET"
        for (k, v) in headers { validateReq.setValue(v, forHTTPHeaderField: k) }
        validateReq.setValue(code, forHTTPHeaderField: "security-code")

        let (validateData, _) = try await urlSession.data(for: validateReq)
        guard let parsed = try PropertyListSerialization.propertyList(
            from: validateData,
            options: [],
            format: nil
        ) as? [String: Any] else {
            throw AirSignError.authenticationFailed("Invalid 2FA validation response from Apple.")
        }

        let ec = (parsed["ec"] as? NSNumber)?.intValue ?? Int(parsed["ec"] as? String ?? "0") ?? 0
        if ec != 0 {
            let em = (parsed["em"] as? String) ?? "Invalid verification code"
            throw AirSignError.authenticationFailed("\(em) (\(ec))")
        }
    }

    private func fetchAppToken(
        dsid: String,
        idmsToken: String,
        sk: Data,
        c: Data,
        clientDict: [String: Any],
        anisette: AnisetteHeaders,
        urlSession: URLSession
    ) async throws -> String {
        let apps = [Self.xcodeAppInfo]
        var checksum = [UInt8](repeating: 0, count: 32)
        let checksumOK = sk.withUnsafeBytes { skRaw in
            dsid.withCString { dsidPtr in
                Self.xcodeAppInfo.withCString { appPtr in
                    var appPointers: [UnsafePointer<CChar>?] = [appPtr]
                    return appPointers.withUnsafeMutableBufferPointer { buf in
                        airsign_gsa_apptokens_checksum(
                            skRaw.baseAddress?.assumingMemoryBound(to: UInt8.self),
                            skRaw.count,
                            dsidPtr,
                            buf.baseAddress,
                            1,
                            &checksum
                        )
                    }
                }
            }
        }
        guard checksumOK else {
            throw AirSignError.authenticationFailed("Failed to compute apptokens checksum.")
        }

        let params: [String: Any] = [
            "u": dsid,
            "app": apps,
            "c": c,
            "t": idmsToken,
            "checksum": Data(checksum),
            "cpd": clientDict,
            "o": "apptokens",
        ]

        let response = try await sendGSARequest(
            parameters: params,
            anisette: anisette,
            urlSession: urlSession
        )
        guard let et = response["et"] as? Data else {
            throw AirSignError.authenticationFailed("GrandSlam apptokens response missing encrypted token.")
        }

        let decrypted = try decryptAppToken(sk: sk, encrypted: et)
        guard let plist = try PropertyListSerialization.propertyList(
            from: decrypted,
            options: [],
            format: nil
        ) as? [String: Any],
              let tokens = plist["t"] as? [String: Any],
              let xcodeDict = tokens[Self.xcodeAppInfo] as? [String: Any],
              let token = xcodeDict["token"] as? String else {
            throw AirSignError.authenticationFailed("Decrypted apptokens payload missing xcode.auth token.")
        }
        return token
    }

    private func fetchTeams(
        session: AppleDeveloperSession,
        urlSession: URLSession
    ) async throws -> [(teamID: String, name: String)] {
        let response = try await sendDevServicesRequest(
            action: "listTeams.action",
            additionalParameters: [:],
            session: session,
            teamID: nil,
            urlSession: urlSession
        )
        guard let teamsArray = response["teams"] as? [[String: Any]] else {
            throw AirSignError.authenticationFailed(
                describePortalError(response) ?? "Could not fetch developer teams."
            )
        }
        return teamsArray.compactMap { item in
            guard let id = item["teamId"] as? String else { return nil }
            let name = (item["name"] as? String) ?? "Personal Team"
            return (id, name)
        }
    }

    private func sendGSARequest(
        parameters: [String: Any],
        anisette: AnisetteHeaders,
        urlSession: URLSession
    ) async throws -> [String: Any] {
        let envelope: [String: Any] = [
            "Header": ["Version": "1.0.1"],
            "Request": parameters,
        ]
        let body = try PropertyListSerialization.data(fromPropertyList: envelope, format: .xml, options: 0)

        var request = URLRequest(url: Self.gsaEndpoint)
        request.httpMethod = "POST"
        request.httpBody = body
        request.setValue("text/x-xml-plist", forHTTPHeaderField: "Content-Type")
        request.setValue(Self.normalizedGSAClientInfo(anisette.clientInfo), forHTTPHeaderField: "X-MMe-Client-Info")
        request.setValue("*/*", forHTTPHeaderField: "Accept")
        request.setValue("en-us", forHTTPHeaderField: "Accept-Language")
        request.setValue("akd/1.0 CFNetwork/811.5.4 Darwin/16.7.0", forHTTPHeaderField: "User-Agent")

        // Use a dedicated ephemeral session per GSA call to prevent soured keep-alive sockets triggering 503.
        let gsaConfig = URLSessionConfiguration.ephemeral
        gsaConfig.timeoutIntervalForRequest = 30
        gsaConfig.requestCachePolicy = .reloadIgnoringLocalCacheData
        gsaConfig.httpMaximumConnectionsPerHost = 1
        let gsaSession = URLSession(configuration: gsaConfig)
        defer { gsaSession.invalidateAndCancel() }

        let (data, httpResp) = try await gsaSession.data(for: request)
        if let http = httpResp as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            throw AirSignError.authenticationFailed("Apple GrandSlam returned HTTP \(http.statusCode).")
        }

        guard let plist = try PropertyListSerialization.propertyList(
            from: data,
            options: [],
            format: nil
        ) as? [String: Any],
              let responseDict = plist["Response"] as? [String: Any] else {
            throw AirSignError.authenticationFailed("Unexpected non-plist response from GrandSlam.")
        }

        if let status = responseDict["Status"] as? [String: Any] {
            let ec = (status["ec"] as? NSNumber)?.intValue ?? Int(status["ec"] as? String ?? "0") ?? 0
            if ec != 0 {
                let em = (status["em"] as? String) ?? "GrandSlam authentication error"
                if ec == -22406 {
                    throw AirSignError.authenticationFailed("Incorrect Apple ID or password (-22406). Use your main Apple ID password (not an App-Specific Password).")
                }
                throw AirSignError.authenticationFailed("\(em) (\(ec))")
            }
        }
        return responseDict
    }

    private func sendDevServicesRequest(
        action: String,
        additionalParameters: [String: Any],
        session: AppleDeveloperSession,
        teamID: String?,
        urlSession: URLSession
    ) async throws -> [String: Any] {
        var params: [String: Any] = [
            "clientId": Self.xcodeClientID,
            "protocolVersion": Self.xcodeProtocolVersion,
            "requestId": UUID().uuidString.uppercased(),
        ]
        if let teamID {
            params["teamId"] = teamID
        }
        for (k, v) in additionalParameters {
            params[k] = v
        }

        let body = try PropertyListSerialization.data(fromPropertyList: params, format: .xml, options: 0)
        guard let baseActionURL = URL(string: action, relativeTo: Self.devServicesBaseURL),
              var comps = URLComponents(url: baseActionURL, resolvingAgainstBaseURL: true) else {
            throw AirSignError.authenticationFailed("Invalid Developer Services URL for \(action)")
        }
        comps.queryItems = [URLQueryItem(name: "clientId", value: Self.xcodeClientID)]
        var request = URLRequest(url: comps.url!)
        request.httpMethod = "POST"
        request.httpBody = body

        var headers = makeDevPortalHeaders(anisette: session.anisette)
        headers["X-Apple-I-Identity-Id"] = session.dsid
        headers["X-Apple-GS-Token"] = session.appIDAuthToken
        for (k, v) in headers {
            request.setValue(v, forHTTPHeaderField: k)
        }

        let (data, _) = try await urlSession.data(for: request)
        guard let dict = try PropertyListSerialization.propertyList(
            from: data,
            options: [],
            format: nil
        ) as? [String: Any] else {
            throw AirSignError.authenticationFailed("Invalid response from Apple Developer Services (\(action)).")
        }
        return dict
    }

    /// Replaces blocked `com.apple.dt.Xcode/...` client tokens with `com.apple.akd/1.0` so Apple's
    /// GrandSlam edge WAF does not return HTTP 503.
    public static func normalizedGSAClientInfo(_ clientInfo: String) -> String {
        let trimmed = clientInfo.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty
            || trimmed.contains("com.apple.dt.Xcode")
            || trimmed.contains("macOS;26.")
            || trimmed.contains("macOS;15.") {
            return "<MacBookPro13,3> <Mac OS X;10.12.6;16G29> <com.apple.AuthKit/1 (com.apple.akd/1.0)>"
        }
        return trimmed
    }

    private func makeDevPortalHeaders(anisette: AnisetteHeaders) -> [String: String] {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        formatter.timeZone = TimeZone(secondsFromGMT: 0)

        return [
            "Content-Type": "text/x-xml-plist",
            "User-Agent": "Xcode",
            "Accept": "text/x-xml-plist",
            "Accept-Language": "en-us",
            "X-Apple-App-Info": Self.xcodeAppInfo,
            "X-Xcode-Version": "15.0 (15A240d)",
            "X-Apple-I-MD-M": anisette.machineID,
            "X-Apple-I-MD": anisette.oneTimePassword,
            "X-Apple-I-MD-LU": anisette.localUserID,
            "X-Apple-I-MD-RINFO": anisette.routingInfo,
            "X-Mme-Device-Id": anisette.deviceUniqueIdentifier,
            "X-MMe-Client-Info": anisette.clientInfo,
            "X-Apple-I-Client-Time": formatter.string(from: anisette.clientTime),
            "X-Apple-Locale": Locale.current.identifier,
            "X-Apple-I-Locale": Locale.current.identifier,
            "X-Apple-I-TimeZone": TimeZone.current.abbreviation() ?? "UTC",
        ]
    }

    private func makeClientDictionary(anisette: AnisetteHeaders) -> [String: Any] {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        return [
            "X-Apple-I-Client-Time": formatter.string(from: anisette.clientTime),
            "X-Apple-Locale": Locale.current.identifier,
            "X-Apple-I-TimeZone": TimeZone.current.abbreviation() ?? "UTC",
            "X-Apple-I-MD": anisette.oneTimePassword,
            "X-Apple-I-MD-LU": anisette.localUserID,
            "X-Apple-I-MD-M": anisette.machineID,
            "X-Apple-I-MD-RINFO": Int64(anisette.routingInfo) ?? 17_106_176,
            "X-Mme-Device-Id": anisette.deviceUniqueIdentifier,
            "X-Apple-I-SRL-NO": anisette.serialNumber.isEmpty ? "0" : anisette.serialNumber,
        ]
    }

    private func decryptSPD(sessionKey: [UInt8], spd: Data) throws -> Data {
        var outPtr: UnsafeMutablePointer<UInt8>?
        var outLen: Int = 0
        let ok = spd.withUnsafeBytes { spdRaw in
            airsign_gsa_decrypt_spd(
                sessionKey,
                sessionKey.count,
                spdRaw.baseAddress?.assumingMemoryBound(to: UInt8.self),
                spdRaw.count,
                &outPtr,
                &outLen
            )
        }
        guard ok, let outPtr else {
            throw AirSignError.authenticationFailed("Failed to decrypt GrandSlam spd payload.")
        }
        defer { airsign_crypto_free(outPtr) }
        return Data(bytes: outPtr, count: outLen)
    }

    private func decryptAppToken(sk: Data, encrypted: Data) throws -> Data {
        var outPtr: UnsafeMutablePointer<UInt8>?
        var outLen: Int = 0
        let ok = sk.withUnsafeBytes { skRaw in
            encrypted.withUnsafeBytes { encRaw in
                airsign_gsa_decrypt_apptoken(
                    skRaw.baseAddress?.assumingMemoryBound(to: UInt8.self),
                    skRaw.count,
                    encRaw.baseAddress?.assumingMemoryBound(to: UInt8.self),
                    encRaw.count,
                    &outPtr,
                    &outLen
                )
            }
        }
        guard ok, let outPtr else {
            throw AirSignError.authenticationFailed("Failed to decrypt GrandSlam apptoken payload.")
        }
        defer { airsign_crypto_free(outPtr) }
        return Data(bytes: outPtr, count: outLen)
    }

    private func appendLengthPrefixed(_ data: inout Data, _ value: Data) {
        var len = UInt32(value.count).littleEndian
        withUnsafeBytes(of: &len) { data.append(contentsOf: $0) }
        data.append(value)
    }

    private func describePortalError(_ response: [String: Any]) -> String? {
        let code = (response["resultCode"] as? NSNumber)?.intValue
            ?? Int(response["resultCode"] as? String ?? "0")
            ?? 0
        guard code != 0 else { return nil }
        let msg = (response["userString"] as? String)
            ?? (response["resultString"] as? String)
            ?? "Developer Portal error"
        return "\(msg) (\(code))"
    }
}
