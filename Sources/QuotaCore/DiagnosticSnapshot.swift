import Foundation

/// A strict allowlist used by the support CLI. It deliberately excludes provider messages,
/// plan names, window identifiers/details, metric text, and account labels unless explicitly
/// requested by the person running the command.
public struct DiagnosticSnapshot: Codable, Hashable, Sendable {
    public struct Window: Codable, Hashable, Sendable {
        public let title: String
        public let usedPercent: Int
        public let remainingPercent: Int
        public let resetsAt: Date?
        public let durationSeconds: TimeInterval?
    }

    public let provider: ProviderID
    public let fetchedAt: Date
    public let source: SnapshotSource
    public let status: SnapshotStatus
    public let accountLabel: String?
    public let windows: [Window]
    public let spend: MoneyAmount?
    public let credits: CreditBalance?
    public let issueCode: String?

    public init(snapshot: ProviderUsageSnapshot, includeAccountLabel: Bool = false) {
        provider = snapshot.provider
        fetchedAt = snapshot.fetchedAt
        source = snapshot.source
        status = snapshot.status
        accountLabel = includeAccountLabel ? snapshot.accountLabel : nil
        windows = snapshot.windows.enumerated().map { index, window in
            Window(
                title: Self.safeWindowTitle(durationSeconds: window.durationSeconds, index: index),
                usedPercent: window.usedPercent,
                remainingPercent: window.remainingPercent,
                resetsAt: window.resetsAt,
                durationSeconds: window.durationSeconds
            )
        }
        spend = snapshot.spend
        credits = snapshot.credits
        issueCode = switch snapshot.status {
        case .live: nil
        case .cached: "cached_data"
        case .authRequired: "authentication_required"
        case .unavailable: "usage_unavailable"
        case .error: "refresh_failed"
        }
    }

    private static func safeWindowTitle(durationSeconds: TimeInterval?, index: Int) -> String {
        guard let durationSeconds, durationSeconds.isFinite, durationSeconds > 0 else {
            return "Usage window \(index + 1)"
        }
        let minutes = Int((durationSeconds / 60).rounded())
        switch minutes {
        case 300: return "5-hour window"
        case 10_080: return "Weekly"
        default:
            if minutes >= 1_440, minutes.isMultiple(of: 1_440) {
                return "\(minutes / 1_440)-day window"
            }
            if minutes >= 60, minutes.isMultiple(of: 60) {
                return "\(minutes / 60)-hour window"
            }
            return "\(minutes)-minute window"
        }
    }
}
