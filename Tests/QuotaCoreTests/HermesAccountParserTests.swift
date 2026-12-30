import Foundation
import Testing
@testable import QuotaCore

@Suite("Hermes account parser")
struct HermesAccountParserTests {
    @Test("Maps the documented Nous Portal account payload")
    func parsesAccount() throws {
        let now = try #require(ISO8601DateFormatter().date(from: "2026-08-01T12:00:00Z"))

        let parsed = try HermesAccountParser.parse(try fixture("hermes-account"), now: now)

        // Built from the money formatter, not a literal: the plan label is locale-formatted.
        #expect(parsed.plan == "Ultra · \(MoneyAmount(amount: 200).formatted)/mo")
        #expect(parsed.accountLabel == "someone@example.com")
        #expect(parsed.message == nil)

        let window = try #require(parsed.windows.first)
        #expect(window.title == "Subscription credits")
        // 44 of 220 left is 80% consumed.
        #expect(abs(window.usedFraction - 0.8) < 0.0001)
        #expect(window.remainingPercent == 20)
        #expect(window.resetsAt == ISO8601DateFormatter().date(from: "2026-08-21T17:17:16Z"))

        // Purchased credits never expire, so they belong in the balance, not in the window.
        #expect(parsed.topUpCredits?.amount == Decimal(string: "30.19"))
        #expect(parsed.metrics.map(\.title) == ["Usable", "Rollover"])
        #expect(parsed.metrics[0].value == .money(MoneyAmount(amount: Decimal(string: "74.19")!)))
    }

    @Test("Prefers the authoritative remaining figure over the subscription's copy")
    func prefersAccessBlock() throws {
        let payload = Data("""
        {
          "subscription": {"monthly_credits": 100, "credits_remaining": 90},
          "paid_service_access": {"subscription_credits_remaining": 25}
        }
        """.utf8)

        let parsed = try HermesAccountParser.parse(payload, now: .now)

        #expect(abs((parsed.windows.first?.usedFraction ?? 0) - 0.75) < 0.0001)
    }

    @Test("Surfaces the portal's reason when the account cannot spend")
    func surfacesBlockedReason() throws {
        let payload = Data("""
        {"paid_service_access": {"allowed": false, "reason": "no_usable_credits"}}
        """.utf8)

        let parsed = try HermesAccountParser.parse(payload, now: .now)

        #expect(parsed.message == "Nous Portal: no_usable_credits")
        #expect(parsed.windows.isEmpty)
    }

    @Test("A payload with no subscription yields no window rather than a divide by zero")
    func toleratesMissingSubscription() throws {
        let parsed = try HermesAccountParser.parse(Data("{}".utf8), now: .now)

        #expect(parsed.windows.isEmpty)
        #expect(parsed.plan == nil)
        #expect(parsed.topUpCredits == nil)
    }

    @Test("Rejects a non-JSON body with a provider error")
    func rejectsGarbage() {
        #expect(throws: UsageProviderError.self) {
            try HermesAccountParser.parse(Data("<html>nope</html>".utf8), now: .now)
        }
    }

    private func fixture(_ name: String) throws -> Data {
        let url = try #require(Bundle.module.url(forResource: name, withExtension: "json"))
        return try Data(contentsOf: url)
    }
}
