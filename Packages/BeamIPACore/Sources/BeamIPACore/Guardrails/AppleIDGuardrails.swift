import Foundation

/// Urgency tier computed from a provisioning profile's remaining time until expiration.
public enum RefreshUrgency: Sendable, Equatable {
    /// More than 48 hours remaining; no action required.
    case none
    /// 48 hours or less remaining (Day 5); silently re-sign and push over Wi-Fi.
    case silentRefreshDue
    /// 36 hours or less remaining; retry every 2 hours and display warning banner.
    case warningRetry
    /// 12 hours or less remaining; send high-priority actionable notification.
    case criticalActionRequired
    /// Provisioning profile has crossed the 7-day mark; tvOS/iOS blocks launch.
    case expired

    public var refreshStatus: RefreshStatus {
        switch self {
        case .none: return .healthy
        case .silentRefreshDue: return .scheduledDay5
        case .warningRetry: return .retrying36h
        case .criticalActionRequired: return .critical12h
        case .expired: return .expired
        }
    }
}

/// Result of reconciling tracked apps against `instproxy_browse` device state.
public struct AppReconciliationResult: Sendable, Equatable {
    /// Apps on the device signed by the user's Personal Team certificate.
    public let matchingInstalledApps: [DeviceAppRecord]
    /// Bundle IDs previously tracked in AirSign that are no longer on the device.
    public let untrackedRemovedBundleIDs: [String]
    /// Bundle IDs present on the device under the Personal Team cert but not yet tracked.
    public let newlyDiscoveredBundleIDs: [String]

    public init(
        matchingInstalledApps: [DeviceAppRecord],
        untrackedRemovedBundleIDs: [String],
        newlyDiscoveredBundleIDs: [String]
    ) {
        self.matchingInstalledApps = matchingInstalledApps
        self.untrackedRemovedBundleIDs = untrackedRemovedBundleIDs
        self.newlyDiscoveredBundleIDs = newlyDiscoveredBundleIDs
    }
}

/// Enforces Apple's free Personal Team sideloading constraints and pre-expiration refresh rules.
public enum AppleIDGuardrails {
    public static let certificateLifespanDays = 7
    public static let maxActiveSideloadedAppsPerDevice = 3
    public static let maxAppIDRegistrationsPerRollingWindow = 10
    public static let rollingWindowDays = 7

    /// Day 5 trigger: 48 hours before 7-day expiration.
    public static let silentRefreshLeadTime: TimeInterval = 48 * 3600
    public static let warningRetryLeadTime: TimeInterval = 36 * 3600
    public static let criticalAlertLeadTime: TimeInterval = 12 * 3600
    public static let warningRetryInterval: TimeInterval = 2 * 3600

    /// Evaluates which alert/refresh tier applies for a given expiration timestamp.
    public static func evaluateRefreshUrgency(
        expirationDate: Date,
        now: Date = Date()
    ) -> RefreshUrgency {
        let remaining = expirationDate.timeIntervalSince(now)
        if remaining <= 0 {
            return .expired
        }
        if remaining <= criticalAlertLeadTime {
            return .criticalActionRequired
        }
        if remaining <= warningRetryLeadTime {
            return .warningRetry
        }
        if remaining <= silentRefreshLeadTime {
            return .silentRefreshDue
        }
        return .none
    }

    /// Computes how many of the 10 rolling 7-day App ID slots remain available.
    public static func remainingAppIDSlots(
        registrationDates: [Date],
        now: Date = Date()
    ) -> Int {
        let windowStart = now.addingTimeInterval(-TimeInterval(rollingWindowDays * 24 * 3600))
        let activeCount = registrationDates.filter { $0 >= windowStart && $0 <= now }.count
        return max(0, maxAppIDRegistrationsPerRollingWindow - activeCount)
    }

    /// Validates whether a target bundle ID can be installed onto a device given the 3-app cap.
    /// Refreshing an already-active `targetBundleID` does not consume an additional slot.
    public static func canInstallApp(
        activeBundleIDs: Set<String>,
        targetBundleID: String
    ) -> Bool {
        if activeBundleIDs.contains(targetBundleID) {
            return true
        }
        return activeBundleIDs.count < maxActiveSideloadedAppsPerDevice
    }

    /// Reconciles local tracked bundle IDs with `com.apple.mobile.installation_proxy` or
    /// CoreDevice (`devicectl`) results, matching the user's Personal Team `SignerIdentity`
    /// or all previously sideloaded / developer-signed apps when unfiltered.
    public static func reconcileInstalledApps(
        trackedBundleIDs: Set<String>,
        installedRecords: [DeviceAppRecord],
        personalTeamSignerIdentity: String,
        includeAllSideloaded: Bool = false
    ) -> AppReconciliationResult {
        let normalizedFilter = personalTeamSignerIdentity.trimmingCharacters(in: .whitespacesAndNewlines)
        let matchAnySideloaded = includeAllSideloaded || normalizedFilter.isEmpty

        let matched = installedRecords.filter { record in
            if matchAnySideloaded {
                return record.isLikelySideloaded
                    || (!normalizedFilter.isEmpty && record.signerIdentity == normalizedFilter)
            }
            guard let signer = record.signerIdentity else {
                return false
            }
            return signer == normalizedFilter
        }
        let matchedIDs = Set(matched.map(\.bundleID))
        let removed = trackedBundleIDs.subtracting(matchedIDs).sorted()
        let discovered = matchedIDs.subtracting(trackedBundleIDs).sorted()

        return AppReconciliationResult(
            matchingInstalledApps: matched.sorted { $0.bundleID < $1.bundleID },
            untrackedRemovedBundleIDs: removed,
            newlyDiscoveredBundleIDs: discovered
        )
    }

    /// Formats a positive duration into concise components like `4d 18h`, `12h 30m`, or `15m`.
    public static func formatDuration(_ interval: TimeInterval) -> String {
        let clampedSeconds = max(0, interval)
        let totalMinutes = clampedSeconds >= 60
            ? Int((clampedSeconds / 60.0).rounded())
            : Int(clampedSeconds.rounded(.down) / 60.0)
        let days = totalMinutes / 1_440
        let hours = (totalMinutes % 1_440) / 60
        let minutes = totalMinutes % 60

        if days > 0 {
            return hours > 0 ? "\(days)d \(hours)h" : "\(days)d"
        }
        if hours > 0 {
            return minutes > 0 ? "\(hours)h \(minutes)m" : "\(hours)h"
        }
        return "\(max(1, minutes))m"
    }

    /// Produces a user-facing summary describing how much time remains before an app needs re-signing.
    public static func formatResignSummary(
        expirationDate: Date,
        hasKnownExpiration: Bool,
        isInstalledOnDevice: Bool,
        now: Date = Date()
    ) -> String {
        guard hasKnownExpiration else {
            return isInstalledOnDevice
                ? "≤7d window • Resign via AirSign to track timer"
                : "7d validity starts when signed & installed"
        }

        let remainingUntilExpiry = expirationDate.timeIntervalSince(now)
        if remainingUntilExpiry <= 0 {
            return "Expired \(formatDuration(-remainingUntilExpiry)) ago — resign needed"
        }

        let remainingUntilResign = remainingUntilExpiry - silentRefreshLeadTime
        let leftText = "\(formatDuration(remainingUntilExpiry)) left"

        if remainingUntilResign <= 0 {
            return "Resign now • \(leftText)"
        }
        return "Resign in \(formatDuration(remainingUntilResign)) • \(leftText)"
    }
}
