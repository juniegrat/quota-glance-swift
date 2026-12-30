import Foundation
import Testing
@testable import QuotaCore

@Suite("Private local persistence")
struct LocalPersistencePrivacyTests {
    @Test("Secure writer atomically replaces broad files with owner-only permissions")
    func secureWriterEnforcesPermissions() throws {
        let sandbox = temporarySandbox()
        defer { try? FileManager.default.removeItem(at: sandbox) }
        try FileManager.default.createDirectory(
            at: sandbox,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o777]
        )
        let fileURL = sandbox.appendingPathComponent("private.json")
        try Data("old".utf8).write(to: fileURL)
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o666],
            ofItemAtPath: fileURL.path
        )

        try SecureLocalFileWriter.write(Data("new-private-value".utf8), to: fileURL)

        #expect(try permissions(at: sandbox) == 0o700)
        #expect(try permissions(at: fileURL) == 0o600)
        #expect(try Data(contentsOf: fileURL) == Data("new-private-value".utf8))
        let temporaryArtifacts = try FileManager.default.contentsOfDirectory(atPath: sandbox.path)
            .filter { $0.hasSuffix(".tmp") }
        #expect(temporaryArtifacts.isEmpty)
    }

    @Test("Snapshot cache persists a strict numeric allowlist from live data only")
    func snapshotCacheRedactsSensitiveFields() async throws {
        let secret = "sk-private-never-persist"
        let sandbox = temporarySandbox()
        defer { try? FileManager.default.removeItem(at: sandbox) }
        let fileURL = sandbox.appendingPathComponent("latest-snapshots.json")
        let cache = SnapshotCache(fileURL: fileURL)
        let live = ProviderUsageSnapshot(
            provider: .openAI,
            fetchedAt: Date(timeIntervalSince1970: 1_800_000_000),
            source: .officialCLI,
            status: .live,
            plan: "Pro-\(secret)",
            accountLabel: "person+\(secret)@example.invalid",
            windows: [
                UsageWindow(
                    id: "weekly",
                    title: "Weekly",
                    usedFraction: 0.42,
                    resetsAt: Date(timeIntervalSince1970: 1_800_086_400),
                    durationSeconds: 604_800,
                    detail: "window-\(secret)"
                ),
            ],
            spend: MoneyAmount(amount: 12.34),
            credits: CreditBalance(amount: 8.75, currencyCode: "USD"),
            metrics: [
                ProviderMetric(
                    id: "requests",
                    title: "Requests",
                    value: .number(123, unit: "requests"),
                    detail: "metric-detail-\(secret)"
                ),
                ProviderMetric(
                    id: "provider-text",
                    title: "Provider text",
                    value: .text("metric-text-\(secret)")
                ),
            ],
            message: "provider-message-\(secret)"
        )
        let cached = ProviderUsageSnapshot(
            provider: .kimi,
            source: .cache,
            status: .cached,
            windows: [UsageWindow(id: "cached-\(secret)", title: "Cached", usedFraction: 0.9)]
        )

        try await cache.save([live, cached])

        let data = try Data(contentsOf: fileURL)
        let text = try #require(String(data: data, encoding: .utf8))
        #expect(!text.contains(secret))
        #expect(!text.contains("accountLabel"))
        #expect(!text.contains("plan"))
        #expect(!text.contains("message"))
        #expect(!text.contains("detail"))
        #expect(!text.contains("provider-text"))
        #expect(try permissions(at: sandbox) == 0o700)
        #expect(try permissions(at: fileURL) == 0o600)

        let loaded = try await cache.load()
        let normalized = try #require(loaded.first)
        #expect(loaded.count == 1)
        #expect(normalized.provider == .openAI)
        #expect(normalized.status == .live)
        #expect(normalized.accountLabel == nil)
        #expect(normalized.plan == nil)
        #expect(normalized.message == nil)
        #expect(normalized.windows.first?.detail == nil)
        #expect(normalized.metrics.count == 1)
        #expect(normalized.metrics.first?.detail == nil)

        try await cache.clear()
        #expect(!FileManager.default.fileExists(atPath: fileURL.path))
    }

    @Test("Loading a legacy cache immediately removes sensitive fields and broad permissions")
    func snapshotCacheMigratesLegacyData() async throws {
        let secret = "legacy-private-value"
        let sandbox = temporarySandbox()
        defer { try? FileManager.default.removeItem(at: sandbox) }
        try FileManager.default.createDirectory(
            at: sandbox,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o777]
        )
        let fileURL = sandbox.appendingPathComponent("latest-snapshots.json")
        let legacySnapshot = ProviderUsageSnapshot(
            provider: .anthropic,
            source: .statusLine,
            status: .live,
            plan: secret,
            accountLabel: secret,
            windows: [
                UsageWindow(
                    id: "weekly",
                    title: "Weekly",
                    usedFraction: 0.5,
                    detail: secret
                ),
            ],
            metrics: [ProviderMetric(id: "text", title: "Text", value: .text(secret))],
            message: secret
        )
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        try encoder.encode([legacySnapshot]).write(to: fileURL)
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o666],
            ofItemAtPath: fileURL.path
        )

        let loaded = try await SnapshotCache(fileURL: fileURL).load()

        #expect(loaded.first?.accountLabel == nil)
        #expect(loaded.first?.plan == nil)
        #expect(loaded.first?.windows.first?.detail == nil)
        #expect(loaded.first?.metrics.isEmpty == true)
        let rewritten = try #require(String(data: Data(contentsOf: fileURL), encoding: .utf8))
        #expect(!rewritten.contains(secret))
        #expect(try permissions(at: sandbox) == 0o700)
        #expect(try permissions(at: fileURL) == 0o600)
    }

    @Test("History, Claude status, and notification ledger stay private and can be cleared")
    func storesUseSecureWriterAndClearState() async throws {
        let sandbox = temporarySandbox()
        defer { try? FileManager.default.removeItem(at: sandbox) }
        let historyURL = sandbox.appendingPathComponent("history.json")
        let claudeURL = sandbox.appendingPathComponent("claude.json")
        let ledgerURL = sandbox.appendingPathComponent("ledger.json")

        let history = UsageHistoryStore(fileURL: historyURL)
        try await history.record(
            ProviderUsageSnapshot(
                provider: .anthropic,
                fetchedAt: Date(timeIntervalSince1970: 1_800_000_000),
                source: .statusLine,
                windows: [UsageWindow(id: "five-hour", title: "5-hour", usedFraction: 0.5)]
            )
        )

        let claude = ClaudeStatusSnapshotStore(fileURL: claudeURL)
        try await claude.save(
            ClaudeStatusLineSnapshot(
                observedAt: Date(timeIntervalSince1970: 1_800_000_000),
                fiveHour: .init(usedPercentage: 50, resetsAt: nil),
                sevenDay: nil,
                sessionCostUSD: 1.25
            )
        )

        let ledger = QuotaNotificationLedger(fileURL: ledgerURL)
        let cycle = QuotaNotificationCycleKey(
            provider: .kimi,
            windowFingerprint: 123,
            cycleKind: .providerReset,
            cycleAnchor: 1_800_003_600
        )
        #expect(try await ledger.claim(cycle, now: Date(timeIntervalSince1970: 1_800_000_000)))

        #expect(try permissions(at: sandbox) == 0o700)
        for url in [historyURL, claudeURL, ledgerURL] {
            #expect(try permissions(at: url) == 0o600)
        }

        try await history.clear()
        try await claude.clear()
        let service = QuotaNotificationService(
            center: PersistenceTestNotificationCenter(),
            ledger: ledger
        )
        try await service.clear()

        #expect(try await history.all().isEmpty)
        #expect(try await claude.load() == nil)
        #expect(try await ledger.deliveredCycles().isEmpty)
        #expect(!FileManager.default.fileExists(atPath: historyURL.path))
        #expect(!FileManager.default.fileExists(atPath: claudeURL.path))
        #expect(!FileManager.default.fileExists(atPath: ledgerURL.path))
    }

    private func temporarySandbox() -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("QuotaGlancePersistence-\(UUID().uuidString)", isDirectory: true)
    }

    private func permissions(at url: URL) throws -> Int {
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        let number = try #require(attributes[.posixPermissions] as? NSNumber)
        return number.intValue & 0o777
    }
}

private actor PersistenceTestNotificationCenter: QuotaNotificationCenter {
    func authorizationStatus() -> QuotaNotificationAuthorizationStatus { .authorized }
    func requestAuthorization() -> Bool { true }
    func add(_ request: QuotaNotificationRequest) {}
}
