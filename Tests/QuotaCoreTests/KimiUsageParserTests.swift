import Foundation
import Testing
@testable import QuotaCore

@Suite("Kimi usage parser")
struct KimiUsageParserTests {
    @Test("Parses string quotas, nanosecond timestamps, and booster wallet")
    func parsesMembership() throws {
        let data = try fixture("kimi-usage")
        let now = try #require(ISO8601DateFormatter().date(from: "2026-07-18T12:00:00Z"))

        let parsed = try KimiUsageParser.parseMembership(data, now: now)

        #expect(parsed.windows.count == 2)
        #expect(parsed.windows[0].title == "Weekly limit")
        #expect(abs(parsed.windows[0].usedFraction - 0.04) < 0.0001)
        #expect(parsed.windows[1].title == "5-hour window")
        #expect(abs(parsed.windows[1].usedFraction - 0.075) < 0.0001)
        #expect(parsed.boosterCredits?.amount == Decimal(100))
        #expect(parsed.monthlySpend?.amount == Decimal(50))
        #expect(parsed.metrics.first?.value == .money(MoneyAmount(amount: 200, currencyCode: "USD")))
    }

    @Test("Parses documented Moonshot balances")
    func parsesBalance() throws {
        let parsed = try KimiUsageParser.parseBalance(try fixture("kimi-balance"))

        #expect(parsed.metrics.count == 3)
        #expect(parsed.metrics[0].title == "API balance")
        #expect(parsed.metrics[0].value == .money(MoneyAmount(amount: Decimal(string: "49.58894")!)))
    }

    private func fixture(_ name: String) throws -> Data {
        let url = try #require(Bundle.module.url(forResource: name, withExtension: "json"))
        return try Data(contentsOf: url)
    }
}
