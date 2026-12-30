import Foundation
import Testing
@testable import QuotaCore

@Suite("Redacted diagnostics")
struct DiagnosticSnapshotTests {
    @Test("Default diagnostics omit provider-controlled and personal text")
    func redactsSensitiveText() throws {
        let secret = "sk-private-value-and-home-path-/Users/private"
        let snapshot = ProviderUsageSnapshot(
            provider: .openAI,
            fetchedAt: Date(timeIntervalSince1970: 1_800_000_000),
            source: .officialCLI,
            status: .error,
            plan: secret,
            accountLabel: "private@example.invalid",
            windows: [
                UsageWindow(
                    id: secret,
                    title: secret,
                    usedFraction: 0.42,
                    resetsAt: Date(timeIntervalSince1970: 1_800_003_600),
                    durationSeconds: 5 * 3_600,
                    detail: secret
                )
            ],
            metrics: [ProviderMetric(id: secret, title: secret, value: .text(secret), detail: secret)],
            message: secret
        )

        let diagnostic = DiagnosticSnapshot(snapshot: snapshot)
        let data = try JSONEncoder().encode(diagnostic)
        let text = try #require(String(data: data, encoding: .utf8))

        #expect(!text.contains(secret))
        #expect(!text.contains("private@example.invalid"))
        #expect(text.contains("5-hour window"))
        #expect(text.contains("refresh_failed"))
    }

    @Test("Account label requires explicit opt-in")
    func accountOptIn() {
        let snapshot = ProviderUsageSnapshot(
            provider: .openAI,
            source: .fixture,
            accountLabel: "person@example.invalid"
        )

        #expect(DiagnosticSnapshot(snapshot: snapshot).accountLabel == nil)
        #expect(
            DiagnosticSnapshot(snapshot: snapshot, includeAccountLabel: true).accountLabel
                == "person@example.invalid"
        )
    }
}
