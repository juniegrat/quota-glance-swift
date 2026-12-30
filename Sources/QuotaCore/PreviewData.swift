import Foundation

public enum PreviewData {
    public static func snapshots(now: Date = .now) -> [ProviderUsageSnapshot] {
        [
            ProviderUsageSnapshot(
                provider: .openAI,
                fetchedAt: now,
                source: .fixture,
                plan: "Plus",
                windows: [
                    UsageWindow(
                        id: "five-hour",
                        title: "5-hour window",
                        usedFraction: 0.31,
                        resetsAt: now.addingTimeInterval(2.3 * 3600),
                        durationSeconds: 5 * 3600
                    ),
                    UsageWindow(
                        id: "weekly",
                        title: "Weekly",
                        usedFraction: 0.67,
                        resetsAt: now.addingTimeInterval(3.2 * 86_400),
                        durationSeconds: 7 * 86_400
                    ),
                ],
                credits: CreditBalance(amount: 18.40, currencyCode: "USD")
            ),
            ProviderUsageSnapshot(
                provider: .anthropic,
                fetchedAt: now.addingTimeInterval(-24),
                source: .fixture,
                plan: "Max",
                windows: [
                    UsageWindow(
                        id: "five-hour",
                        title: "Current session",
                        usedFraction: 0.78,
                        resetsAt: now.addingTimeInterval(48 * 60),
                        durationSeconds: 5 * 3600
                    ),
                    UsageWindow(
                        id: "seven-day",
                        title: "All models",
                        usedFraction: 0.42,
                        resetsAt: now.addingTimeInterval(4.8 * 86_400),
                        durationSeconds: 7 * 86_400
                    ),
                ]
            ),
            ProviderUsageSnapshot(
                provider: .kimi,
                fetchedAt: now.addingTimeInterval(-61),
                source: .fixture,
                plan: "Kimi Code",
                windows: [
                    UsageWindow(
                        id: "weekly",
                        title: "Weekly quota",
                        usedFraction: 0.15,
                        resetsAt: now.addingTimeInterval(5.5 * 86_400),
                        durationSeconds: 7 * 86_400
                    ),
                ]
            ),
        ]
    }
}
