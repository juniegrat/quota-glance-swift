import Foundation
import Testing
@testable import QuotaCore

@Suite("Quota notifications")
struct QuotaNotificationTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    @Test("Policy alerts for every constrained live window")
    func constrainedWindows() {
        let snapshot = makeSnapshot(
            provider: .openAI,
            windows: [
                UsageWindow(
                    id: "five-hour",
                    title: "5-hour",
                    usedFraction: 0.81,
                    resetsAt: now.addingTimeInterval(3_600)
                ),
                UsageWindow(
                    id: "weekly",
                    title: "Weekly",
                    usedFraction: 0.94,
                    resetsAt: now.addingTimeInterval(86_400)
                ),
                UsageWindow(
                    id: "safe",
                    title: "Safe",
                    usedFraction: 0.40,
                    resetsAt: now.addingTimeInterval(86_400)
                ),
            ]
        )

        let alerts = QuotaNotificationPolicy.alerts(
            snapshots: [snapshot],
            thresholdPercent: 20,
            now: now
        )

        #expect(alerts.map(\.remainingPercent) == [6, 19])
    }

    @Test("Cached data and expired cycles never alert")
    func ignoresStaleData() {
        let expired = UsageWindow(
            id: "expired",
            title: "Expired",
            usedFraction: 0.99,
            resetsAt: now.addingTimeInterval(-601)
        )
        let live = makeSnapshot(provider: .kimi, windows: [expired])
        let cached = ProviderUsageSnapshot(
            provider: .anthropic,
            fetchedAt: now,
            source: .cache,
            status: .cached,
            windows: [
                UsageWindow(id: "cached", title: "Cached", usedFraction: 0.99)
            ]
        )

        let alerts = QuotaNotificationPolicy.alerts(
            snapshots: [live, cached],
            thresholdPercent: 20,
            now: now
        )

        #expect(alerts.isEmpty)
    }

    @Test("A delivered reset cycle is deduplicated and a new reset can alert")
    func deduplicatesResetCycle() throws {
        let first = makeSnapshot(
            provider: .anthropic,
            windows: [
                UsageWindow(
                    id: "weekly",
                    title: "Weekly",
                    usedFraction: 0.91,
                    resetsAt: now.addingTimeInterval(3_600)
                )
            ]
        )
        let original = try #require(
            QuotaNotificationPolicy.alerts(
                snapshots: [first],
                thresholdPercent: 20,
                now: now
            ).first
        )

        let duplicate = QuotaNotificationPolicy.alerts(
            snapshots: [first],
            thresholdPercent: 20,
            excluding: [original.cycleKey],
            now: now
        )
        #expect(duplicate.isEmpty)

        let nextCycle = makeSnapshot(
            provider: .anthropic,
            windows: [
                UsageWindow(
                    id: "weekly",
                    title: "Weekly",
                    usedFraction: 0.92,
                    resetsAt: now.addingTimeInterval(7 * 86_400)
                )
            ]
        )
        let next = QuotaNotificationPolicy.alerts(
            snapshots: [nextCycle],
            thresholdPercent: 20,
            excluding: [original.cycleKey],
            now: now
        )

        #expect(next.count == 1)
        #expect(next.first?.cycleKey != original.cycleKey)
    }

    @Test("Small countdown-reset jitter remains in the same deduplication cycle")
    func deduplicatesResetJitter() throws {
        let originalSnapshot = makeSnapshot(
            provider: .kimi,
            windows: [
                UsageWindow(
                    id: "five-hour",
                    title: "5-hour",
                    usedFraction: 0.95,
                    resetsAt: now.addingTimeInterval(3_600),
                    durationSeconds: 5 * 3_600
                )
            ]
        )
        let delivered = try #require(
            QuotaNotificationPolicy.alerts(
                snapshots: [originalSnapshot],
                thresholdPercent: 20,
                now: now
            ).first
        )
        let jitteredSnapshot = makeSnapshot(
            provider: .kimi,
            windows: [
                UsageWindow(
                    id: "five-hour",
                    title: "5-hour",
                    usedFraction: 0.96,
                    resetsAt: now.addingTimeInterval(3_630),
                    durationSeconds: 5 * 3_600
                )
            ]
        )

        let alerts = QuotaNotificationPolicy.alerts(
            snapshots: [jitteredSnapshot],
            thresholdPercent: 20,
            excluding: [delivered.cycleKey],
            now: now
        )

        #expect(alerts.isEmpty)
    }

    @Test("Notification content omits all snapshot-controlled sensitive text")
    func contentIsRedacted() throws {
        let secret = "sk-secret-should-never-appear"
        let snapshot = ProviderUsageSnapshot(
            provider: .openAI,
            fetchedAt: now,
            source: .fixture,
            status: .live,
            plan: secret,
            accountLabel: "private@example.com",
            windows: [
                UsageWindow(
                    id: secret,
                    title: secret,
                    usedFraction: 0.95,
                    resetsAt: now.addingTimeInterval(3_600),
                    detail: secret
                )
            ],
            metrics: [ProviderMetric(id: secret, title: secret, value: .text(secret))],
            message: secret
        )
        let alert = try #require(
            QuotaNotificationPolicy.alerts(
                snapshots: [snapshot],
                thresholdPercent: 20,
                now: now
            ).first
        )
        let content = QuotaNotificationPolicy.content(
            for: alert,
            locale: Locale(identifier: "en_US_POSIX"),
            timeZone: TimeZone(secondsFromGMT: 0)!
        )

        #expect(content.title == "OpenAI quota is running low")
        #expect(content.body.contains("5% remaining"))
        #expect(!content.title.contains(secret))
        #expect(!content.body.contains(secret))
        #expect(!alert.cycleKey.requestIdentifier.contains(secret))
        #expect(!content.body.contains("private@example.com"))
    }

    @Test("Delivery never requests authorization implicitly and persists deduplication")
    func serviceDoesNotPromptDuringDelivery() async throws {
        let center = RecordingNotificationCenter(status: .authorized)
        let temporary = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
            .appendingPathComponent("ledger.json")
        let service = QuotaNotificationService(
            center: center,
            ledger: QuotaNotificationLedger(fileURL: temporary)
        )
        let snapshot = makeSnapshot(
            provider: .kimi,
            windows: [
                UsageWindow(
                    id: "weekly",
                    title: "Weekly",
                    usedFraction: 0.95,
                    resetsAt: now.addingTimeInterval(3_600)
                )
            ]
        )

        let first = try await service.deliverAlerts(
            for: [snapshot],
            thresholdPercent: 20,
            now: now
        )
        let secondCenter = RecordingNotificationCenter(status: .authorized)
        let relaunchedService = QuotaNotificationService(
            center: secondCenter,
            ledger: QuotaNotificationLedger(fileURL: temporary)
        )
        let second = try await relaunchedService.deliverAlerts(
            for: [snapshot],
            thresholdPercent: 20,
            now: now
        )

        #expect(first == 1)
        #expect(second == 0)
        #expect(await center.authorizationRequestCount == 0)
        #expect(await center.requests.count == 1)
        #expect(await secondCenter.authorizationRequestCount == 0)
        #expect(await secondCenter.requests.isEmpty)
    }

    private func makeSnapshot(
        provider: ProviderID,
        windows: [UsageWindow]
    ) -> ProviderUsageSnapshot {
        ProviderUsageSnapshot(
            provider: provider,
            fetchedAt: now,
            source: .fixture,
            status: .live,
            windows: windows
        )
    }
}

private actor RecordingNotificationCenter: QuotaNotificationCenter {
    let status: QuotaNotificationAuthorizationStatus
    private(set) var authorizationRequestCount = 0
    private(set) var requests: [QuotaNotificationRequest] = []

    init(status: QuotaNotificationAuthorizationStatus) {
        self.status = status
    }

    func authorizationStatus() -> QuotaNotificationAuthorizationStatus {
        status
    }

    func requestAuthorization() -> Bool {
        authorizationRequestCount += 1
        return status == .authorized
    }

    func add(_ request: QuotaNotificationRequest) {
        requests.append(request)
    }
}
