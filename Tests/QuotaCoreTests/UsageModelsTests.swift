import Foundation
import Testing
@testable import QuotaCore

@Suite("Usage models")
struct UsageModelsTests {
    @Test("Usage percentages are clamped")
    func clampsPercentages() {
        let over = UsageWindow(id: "over", title: "Over", usedFraction: 1.4)
        let under = UsageWindow(id: "under", title: "Under", usedFraction: -0.2)

        #expect(over.usedPercent == 100)
        #expect(over.remainingPercent == 0)
        #expect(under.usedPercent == 0)
        #expect(under.remainingPercent == 100)
    }

    @Test("Snapshot chooses the most constrained window")
    func mostConstrainedWindow() {
        let snapshot = ProviderUsageSnapshot(
            provider: .openAI,
            source: .fixture,
            windows: [
                UsageWindow(id: "daily", title: "Daily", usedFraction: 0.2),
                UsageWindow(id: "weekly", title: "Weekly", usedFraction: 0.85),
            ]
        )

        #expect(snapshot.mostConstrainedWindow?.id == "weekly")
        #expect(snapshot.remainingPercent == 15)
    }
}
