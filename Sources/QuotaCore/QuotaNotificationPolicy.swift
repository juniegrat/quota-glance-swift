import Foundation

public enum QuotaNotificationCycleKind: String, Codable, Hashable, Sendable {
    case providerReset
    case durationBucket
    case unknown
}

/// A privacy-preserving identity for one quota window reset cycle.
///
/// Window identifiers are reduced to a stable fingerprint before they are persisted or used
/// as notification request identifiers. Provider account labels, messages, and credentials are
/// never part of this value.
public struct QuotaNotificationCycleKey: Codable, Hashable, Sendable {
    public let provider: ProviderID
    public let windowFingerprint: UInt64
    public let cycleKind: QuotaNotificationCycleKind
    public let cycleAnchor: Int64

    public init(
        provider: ProviderID,
        windowFingerprint: UInt64,
        cycleKind: QuotaNotificationCycleKind,
        cycleAnchor: Int64
    ) {
        self.provider = provider
        self.windowFingerprint = windowFingerprint
        self.cycleKind = cycleKind
        self.cycleAnchor = cycleAnchor
    }

    public var requestIdentifier: String {
        [
            "quota",
            provider.rawValue,
            String(windowFingerprint, radix: 16),
            cycleKind.rawValue,
            String(cycleAnchor),
        ].joined(separator: ".")
    }
}

public struct QuotaNotificationAlert: Hashable, Sendable {
    public let cycleKey: QuotaNotificationCycleKey
    public let provider: ProviderID
    public let remainingPercent: Int
    public let resetsAt: Date?

    public init(
        cycleKey: QuotaNotificationCycleKey,
        provider: ProviderID,
        remainingPercent: Int,
        resetsAt: Date?
    ) {
        self.cycleKey = cycleKey
        self.provider = provider
        self.remainingPercent = remainingPercent
        self.resetsAt = resetsAt
    }
}

public struct QuotaNotificationContent: Hashable, Sendable {
    public let title: String
    public let body: String

    public init(title: String, body: String) {
        self.title = title
        self.body = body
    }
}

public enum QuotaNotificationPolicy {
    /// Produces at most one alert for each live provider/window/reset-cycle combination.
    public static func alerts(
        snapshots: [ProviderUsageSnapshot],
        thresholdPercent: Int,
        excluding deliveredCycles: Set<QuotaNotificationCycleKey> = [],
        now: Date = .now
    ) -> [QuotaNotificationAlert] {
        let threshold = min(max(thresholdPercent, 0), 100)
        var candidates: [QuotaNotificationCycleKey: QuotaNotificationAlert] = [:]

        for snapshot in snapshots where snapshot.status == .live {
            for window in snapshot.windows {
                guard window.usedFraction.isFinite else { continue }
                guard window.resetsAt.map({ $0 >= now.addingTimeInterval(-5 * 60) }) ?? true else {
                    continue
                }

                let remaining = window.remainingPercent
                guard remaining <= threshold else { continue }

                let key = cycleKey(for: snapshot, window: window)
                guard !wasDelivered(
                    key,
                    windowDuration: window.durationSeconds,
                    deliveredCycles: deliveredCycles
                ) else { continue }

                let alert = QuotaNotificationAlert(
                    cycleKey: key,
                    provider: snapshot.provider,
                    remainingPercent: remaining,
                    resetsAt: window.resetsAt
                )

                if let existing = candidates[key] {
                    if alert.remainingPercent < existing.remainingPercent {
                        candidates[key] = alert
                    }
                } else {
                    candidates[key] = alert
                }
            }
        }

        return candidates.values.sorted {
            if $0.remainingPercent != $1.remainingPercent {
                return $0.remainingPercent < $1.remainingPercent
            }
            if $0.provider.rawValue != $1.provider.rawValue {
                return $0.provider.rawValue < $1.provider.rawValue
            }
            return $0.cycleKey.requestIdentifier < $1.cycleKey.requestIdentifier
        }
    }

    /// Builds intentionally sparse copy. It never accepts account labels, window titles,
    /// provider messages, metric details, or any credential-derived value.
    public static func content(
        for alert: QuotaNotificationAlert,
        locale: Locale = .current,
        timeZone: TimeZone = .current
    ) -> QuotaNotificationContent {
        let title = "\(alert.provider.displayName) quota is running low"
        var body = "\(alert.remainingPercent)% remaining in a usage window."

        if let resetsAt = alert.resetsAt {
            let formatter = DateFormatter()
            formatter.locale = locale
            formatter.timeZone = timeZone
            formatter.dateStyle = .medium
            formatter.timeStyle = .short
            body += " Resets \(formatter.string(from: resetsAt))."
        }

        return QuotaNotificationContent(title: title, body: body)
    }

    private static func cycleKey(
        for snapshot: ProviderUsageSnapshot,
        window: UsageWindow
    ) -> QuotaNotificationCycleKey {
        let kind: QuotaNotificationCycleKind
        let anchor: Int64

        if let resetsAt = window.resetsAt {
            kind = .providerReset
            anchor = Int64(resetsAt.timeIntervalSince1970.rounded())
        } else if let duration = window.durationSeconds, duration.isFinite, duration > 0 {
            kind = .durationBucket
            anchor = Int64(floor(snapshot.fetchedAt.timeIntervalSince1970 / duration) * duration)
        } else {
            // Without a reset or duration there is no safe way to infer a new cycle. A stable
            // unknown cycle errs on the side of avoiding repeated notifications.
            kind = .unknown
            anchor = 0
        }

        return QuotaNotificationCycleKey(
            provider: snapshot.provider,
            windowFingerprint: stableFingerprint(window.id),
            cycleKind: kind,
            cycleAnchor: anchor
        )
    }

    private static func stableFingerprint(_ value: String) -> UInt64 {
        // FNV-1a gives us a deterministic fingerprint across app launches without retaining the
        // original provider-controlled identifier in notification metadata.
        var hash: UInt64 = 14_695_981_039_346_656_037
        for byte in value.utf8 {
            hash ^= UInt64(byte)
            hash &*= 1_099_511_628_211
        }
        return hash
    }

    private static func wasDelivered(
        _ key: QuotaNotificationCycleKey,
        windowDuration: TimeInterval?,
        deliveredCycles: Set<QuotaNotificationCycleKey>
    ) -> Bool {
        guard key.cycleKind == .providerReset else {
            return deliveredCycles.contains(key)
        }

        // Some APIs report a countdown rather than a fixed reset timestamp. Reconstructing that
        // timestamp around network latency can move it by a few seconds between refreshes, so use
        // a small duration-scaled tolerance while still keeping adjacent reset cycles distinct.
        let tolerance: Int64
        if let duration = windowDuration, duration.isFinite, duration > 0 {
            tolerance = Int64(min(300, max(5, duration * 0.01)).rounded())
        } else {
            tolerance = 60
        }

        return deliveredCycles.contains {
            $0.provider == key.provider
                && $0.windowFingerprint == key.windowFingerprint
                && $0.cycleKind == key.cycleKind
                && abs($0.cycleAnchor - key.cycleAnchor) <= tolerance
        }
    }
}
