import Foundation
import UserNotifications

public enum QuotaNotificationAuthorizationStatus: Hashable, Sendable {
    case notDetermined
    case denied
    case authorized

    fileprivate var permitsDelivery: Bool {
        self == .authorized
    }
}

public struct QuotaNotificationRequest: Hashable, Sendable {
    public let identifier: String
    public let title: String
    public let body: String

    public init(identifier: String, title: String, body: String) {
        self.identifier = identifier
        self.title = title
        self.body = body
    }
}

/// An abstraction over `UNUserNotificationCenter` that keeps authorization and delivery behavior
/// independently testable.
public protocol QuotaNotificationCenter: Sendable {
    func authorizationStatus() async -> QuotaNotificationAuthorizationStatus
    func requestAuthorization() async throws -> Bool
    func add(_ request: QuotaNotificationRequest) async throws
}

public actor QuotaNotificationLedger {
    private struct Entry: Codable, Hashable, Sendable {
        let key: QuotaNotificationCycleKey
        let claimedAt: Date
    }

    private struct State: Codable, Sendable {
        var entries: [Entry]
    }

    private let fileURL: URL
    private let retention: TimeInterval
    private var entries: Set<Entry>?

    public init(fileURL: URL? = nil, retentionDays: Int = 180) {
        self.fileURL = fileURL ?? Self.defaultFileURL()
        retention = TimeInterval(max(1, retentionDays)) * 86_400
    }

    public func deliveredCycles(now: Date = .now) throws -> Set<QuotaNotificationCycleKey> {
        var current = try load()
        prune(&current, now: now)
        entries = current
        return Set(current.map(\.key))
    }

    /// Atomically claims a cycle before it is handed to the system notification center.
    /// Failed deliveries release the claim so a later refresh can retry.
    public func claim(_ key: QuotaNotificationCycleKey, now: Date = .now) throws -> Bool {
        var current = try load()
        prune(&current, now: now)
        guard !current.contains(where: { $0.key == key }) else {
            entries = current
            return false
        }
        current.insert(Entry(key: key, claimedAt: now))
        try persist(current)
        entries = current
        return true
    }

    public func release(_ key: QuotaNotificationCycleKey) throws {
        var current = try load()
        current = Set(current.filter { $0.key != key })
        try persist(current)
        entries = current
    }

    public func clear() throws {
        try SecureLocalFileWriter.removeItemIfPresent(at: fileURL)
        entries = []
    }

    private func load() throws -> Set<Entry> {
        if let entries { return entries }
        guard FileManager.default.fileExists(atPath: fileURL.path) else {
            entries = []
            return []
        }

        try SecureLocalFileWriter.hardenExistingFile(at: fileURL)
        let data = try Data(contentsOf: fileURL)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let decoded = try decoder.decode(State.self, from: data)
        let loaded = Set(decoded.entries)
        entries = loaded
        return loaded
    }

    private func prune(_ entries: inout Set<Entry>, now: Date) {
        let cutoff = now.addingTimeInterval(-retention)
        entries = Set(entries.filter { $0.claimedAt >= cutoff })
    }

    private func persist(_ entries: Set<Entry>) throws {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        let state = State(entries: entries.sorted { $0.claimedAt < $1.claimedAt })
        try SecureLocalFileWriter.write(encoder.encode(state), to: fileURL)
    }

    private static func defaultFileURL() -> URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return base
            .appendingPathComponent("QuotaGlance", isDirectory: true)
            .appendingPathComponent("notification-ledger.json")
    }
}

public actor QuotaNotificationService {
    private let center: any QuotaNotificationCenter
    private let ledger: QuotaNotificationLedger

    public init() {
        center = SystemQuotaNotificationCenter()
        ledger = QuotaNotificationLedger()
    }

    public init(
        center: any QuotaNotificationCenter,
        ledger: QuotaNotificationLedger
    ) {
        self.center = center
        self.ledger = ledger
    }

    /// This is the only API that can display the system authorization prompt. The app calls it
    /// solely in response to an explicit off-to-on user setting change.
    @discardableResult
    public func requestAuthorization() async throws -> Bool {
        try await center.requestAuthorization()
    }

    public func clear() async throws {
        try await ledger.clear()
    }

    /// Evaluates and schedules alerts without ever requesting authorization itself.
    @discardableResult
    public func deliverAlerts(
        for snapshots: [ProviderUsageSnapshot],
        thresholdPercent: Int,
        now: Date = .now
    ) async throws -> Int {
        guard await center.authorizationStatus().permitsDelivery else { return 0 }

        let delivered = try await ledger.deliveredCycles(now: now)
        let alerts = QuotaNotificationPolicy.alerts(
            snapshots: snapshots,
            thresholdPercent: thresholdPercent,
            excluding: delivered,
            now: now
        )
        var deliveredCount = 0

        for alert in alerts {
            guard try await ledger.claim(alert.cycleKey, now: now) else { continue }
            let content = QuotaNotificationPolicy.content(for: alert)
            let request = QuotaNotificationRequest(
                identifier: alert.cycleKey.requestIdentifier,
                title: content.title,
                body: content.body
            )

            do {
                try await center.add(request)
                deliveredCount += 1
            } catch {
                try? await ledger.release(alert.cycleKey)
                throw error
            }
        }

        return deliveredCount
    }
}

private final class SystemQuotaNotificationCenter: NSObject, QuotaNotificationCenter, UNUserNotificationCenterDelegate, @unchecked Sendable {
    private let center: UNUserNotificationCenter

    override init() {
        center = .current()
        super.init()
        center.delegate = self
    }

    func authorizationStatus() async -> QuotaNotificationAuthorizationStatus {
        let settings = await center.notificationSettings()
        switch settings.authorizationStatus {
        case .authorized, .provisional, .ephemeral:
            return .authorized
        case .denied:
            return .denied
        case .notDetermined:
            return .notDetermined
        @unknown default:
            return .denied
        }
    }

    func requestAuthorization() async throws -> Bool {
        try await center.requestAuthorization(options: [.alert, .sound])
    }

    func add(_ request: QuotaNotificationRequest) async throws {
        let content = UNMutableNotificationContent()
        content.title = request.title
        content.body = request.body
        content.sound = .default
        // No userInfo is attached: notification payloads never contain account or secret data.
        let systemRequest = UNNotificationRequest(
            identifier: request.identifier,
            content: content,
            trigger: nil
        )
        try await center.add(systemRequest)
    }

    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        // A menu bar app is frequently foreground-active; explicitly present its opted-in alerts.
        completionHandler([.banner, .sound])
    }
}
