import Foundation
import Testing
@testable import QuotaCore

@Suite("Forecast engine")
struct ForecastEngineTests {
    @Test("Forecasts exhaustion before reset")
    func forecastsExhaustion() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let reset = now.addingTimeInterval(4 * 3600)
        let samples = [
            UsageSample(
                provider: .anthropic,
                windowID: "five-hour",
                recordedAt: now.addingTimeInterval(-3600),
                usedFraction: 0.2,
                resetsAt: reset
            ),
            UsageSample(
                provider: .anthropic,
                windowID: "five-hour",
                recordedAt: now,
                usedFraction: 0.6,
                resetsAt: reset
            ),
        ]
        let window = UsageWindow(
            id: "five-hour",
            title: "5-hour",
            usedFraction: 0.6,
            resetsAt: reset
        )

        let forecast = try #require(ForecastEngine.forecast(samples: samples, current: window, now: now))
        #expect(abs(forecast.exhaustionAt.timeIntervalSince(now) - 3600) < 1)
        #expect(forecast.confidence == .low)
    }

    @Test("Does not predict exhaustion after reset")
    func ignoresPostResetExhaustion() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let reset = now.addingTimeInterval(30 * 60)
        let samples = [
            UsageSample(
                provider: .kimi,
                windowID: "weekly",
                recordedAt: now.addingTimeInterval(-3600),
                usedFraction: 0.10,
                resetsAt: reset
            ),
            UsageSample(
                provider: .kimi,
                windowID: "weekly",
                recordedAt: now,
                usedFraction: 0.11,
                resetsAt: reset
            ),
        ]
        let window = UsageWindow(
            id: "weekly",
            title: "Weekly",
            usedFraction: 0.11,
            resetsAt: reset
        )

        #expect(ForecastEngine.forecast(samples: samples, current: window, now: now) == nil)
    }
}
