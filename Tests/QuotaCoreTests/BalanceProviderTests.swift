import Foundation
import Testing
@testable import QuotaCore

/// Each payload below is the sample response published in the provider's own API reference, so a
/// failure here means either the parser regressed or the provider changed its documented shape.
@Suite("Single-endpoint balance providers")
struct BalanceProviderTests {
    private let now = Date(timeIntervalSince1970: 1_784_350_000)

    @Test("OpenRouter reports purchased credits minus lifetime usage")
    func parsesOpenRouterCredits() async throws {
        let snapshot = await fetch(
            BalanceProviderCatalog.openRouter,
            json: #"{"data":{"total_credits":50.0,"total_usage":12.34}}"#,
            credentials: [.openRouterAPIKey: "sk-or-test"]
        )

        #expect(snapshot.status == .live)
        #expect(snapshot.source == .apiKey)
        #expect(snapshot.credits == CreditBalance(amount: Decimal(string: "37.66"), currencyCode: "USD"))
        #expect(snapshot.spend == MoneyAmount(amount: Decimal(string: "12.34")!))
        #expect(snapshot.metrics.map(\.id) == ["openrouter-purchased", "openrouter-used"])
    }

    @Test("DeepSeek reports the first currency as the headline balance")
    func parsesDeepSeekBalance() async throws {
        let snapshot = await fetch(
            BalanceProviderCatalog.deepSeek,
            json: """
            {"is_available":true,"balance_infos":[
              {"currency":"CNY","total_balance":"110.00","granted_balance":"10.00","topped_up_balance":"100.00"}
            ]}
            """,
            credentials: [.deepSeekAPIKey: "sk-test"]
        )

        #expect(snapshot.status == .live)
        #expect(snapshot.credits == CreditBalance(amount: Decimal(string: "110.00"), currencyCode: "CNY"))
        #expect(snapshot.metrics.map(\.id) == ["deepseek-total-0", "deepseek-granted-0", "deepseek-topped-up-0"])
        #expect(snapshot.message == nil)
    }

    @Test("DeepSeek surfaces an unusable balance as a message, not an error")
    func flagsDeepSeekUnavailableBalance() async throws {
        let snapshot = await fetch(
            BalanceProviderCatalog.deepSeek,
            json: #"{"is_available":false,"balance_infos":[{"currency":"USD","total_balance":"0.00"}]}"#,
            credentials: [.deepSeekAPIKey: "sk-test"]
        )

        #expect(snapshot.status == .live)
        #expect(snapshot.message?.contains("unusable") == true)
    }

    @Test("Vercel AI Gateway reports balance and lifetime spend")
    func parsesVercelCredits() async throws {
        let snapshot = await fetch(
            BalanceProviderCatalog.vercelAIGateway,
            json: #"{"balance":"95.50","total_used":"4.50"}"#,
            credentials: [.vercelAIGatewayAPIKey: "vck-test"]
        )

        #expect(snapshot.credits == CreditBalance(amount: Decimal(string: "95.50"), currencyCode: "USD"))
        #expect(snapshot.spend == MoneyAmount(amount: Decimal(string: "4.50")!))
    }

    @Test("ElevenLabs reports the character quota as a usage window")
    func parsesElevenLabsQuota() async throws {
        let snapshot = await fetch(
            BalanceProviderCatalog.elevenLabs,
            json: """
            {"tier":"starter","character_count":1000,"character_limit":10000,"status":"active",
             "voice_slots_used":1,"voice_limit":10,"next_character_count_reset_unix":1784394000}
            """,
            credentials: [.elevenLabsAPIKey: "xi-test"]
        )

        let window = try #require(snapshot.windows.first)
        #expect(snapshot.plan == "Starter")
        #expect(window.usedFraction == 0.1)
        #expect(window.remainingPercent == 90)
        #expect(window.resetsAt == Date(timeIntervalSince1970: 1_784_394_000))
        #expect(snapshot.message == nil)
    }

    @Test("Stripe converts minor units and keeps zero-decimal currencies whole")
    func parsesStripeBalance() async throws {
        let snapshot = await fetch(
            BalanceProviderCatalog.stripe,
            json: """
            {"object":"balance","livemode":true,
             "available":[{"amount":666670,"currency":"usd"},{"amount":5000,"currency":"jpy"}],
             "pending":[{"amount":61414,"currency":"usd"}]}
            """,
            credentials: [.stripeRestrictedKey: "rk_test"]
        )

        #expect(snapshot.credits == CreditBalance(amount: Decimal(string: "6666.70"), currencyCode: "USD"))
        #expect(snapshot.metrics.map(\.id) == ["stripe-available-0", "stripe-available-1", "stripe-pending-0"])
        // JPY has no minor unit, so 5000 must stay 5000 rather than becoming 50.
        #expect(snapshot.metrics[1].value == .money(MoneyAmount(amount: 5_000, currencyCode: "JPY")))
        #expect(snapshot.metrics[2].value == .money(MoneyAmount(amount: Decimal(string: "614.14")!, currencyCode: "USD")))
    }

    @Test("Bright Data reports balance and pending charges")
    func parsesBrightDataBalance() async throws {
        let snapshot = await fetch(
            BalanceProviderCatalog.brightData,
            json: #"{"balance":456,"pending_balance":123}"#,
            credentials: [.brightDataAPIKey: "bd-test"]
        )

        #expect(snapshot.credits == CreditBalance(amount: 456, currencyCode: "USD"))
        #expect(snapshot.metrics.map(\.id) == ["brightdata-balance", "brightdata-pending"])
    }

    /// xAI's ledger reads negative when credit is added, so the spendable balance is the negation.
    /// If a real account ever shows the opposite, this expectation is the single place to flip.
    @Test("xAI flips the ledger sign to a spendable balance")
    func flipsLedgerSign() async throws {
        let client = RecordingHTTPClient(body: #"{"changes":[],"total":{"val":"-1000"}}"#)
        let snapshot = await BalanceProvider(spec: BalanceProviderCatalog.xai).fetch(
            context: context(
                provider: .xai,
                credentials: [.xaiTeamID: "00000000-0000-4000-8000-000000000001", .xaiManagementKey: "xai-mgmt"],
                http: client
            )
        )

        let request = try #require(await client.lastRequest)
        #expect(request.url?.absoluteString
            == "https://management-api.x.ai/v1/billing/teams/00000000-0000-4000-8000-000000000001/prepaid/balance")
        #expect(snapshot.credits == CreditBalance(amount: 10, currencyCode: "USD"))
        #expect(snapshot.metrics.first?.value == .number(-1_000, unit: "cents"))
    }

    @Test("An xAI Team ID that could reshape the URL is rejected")
    func rejectsUnsafeTeamID() async throws {
        let client = RecordingHTTPClient(body: "{}")
        let snapshot = await BalanceProvider(spec: BalanceProviderCatalog.xai).fetch(
            context: context(
                provider: .xai,
                credentials: [.xaiTeamID: "../../admin", .xaiManagementKey: "xai-mgmt"],
                http: client
            )
        )

        #expect(snapshot.status == .authRequired)
        #expect(await client.lastRequest == nil)
    }

    @Test("Twilio addresses the account URL and authenticates with HTTP Basic")
    func buildsTwilioRequest() async throws {
        let client = RecordingHTTPClient(body: #"{"account_sid":"AC123","balance":"10.50","currency":"USD"}"#)
        let snapshot = await BalanceProvider(spec: BalanceProviderCatalog.twilio).fetch(
            context: context(
                provider: .twilio,
                credentials: [.twilioAccountSID: "AC123", .twilioAuthToken: "token-secret"],
                http: client
            )
        )

        let request = try #require(await client.lastRequest)
        #expect(request.url?.absoluteString == "https://api.twilio.com/2010-04-01/Accounts/AC123/Balance.json")
        let expected = "Basic " + Data("AC123:token-secret".utf8).base64EncodedString()
        #expect(request.value(forHTTPHeaderField: "Authorization") == expected)
        #expect(snapshot.credits == CreditBalance(amount: Decimal(string: "10.50"), currencyCode: "USD"))
    }

    @Test("A provider needing two credentials stays authRequired until both are saved")
    func requiresBothTwilioCredentials() async throws {
        let snapshot = await fetch(
            BalanceProviderCatalog.twilio,
            json: "{}",
            credentials: [.twilioAuthToken: "token-secret"]
        )

        #expect(snapshot.status == .authRequired)
        #expect(snapshot.credits == nil)
    }

    @Test("A missing credential asks for one instead of calling the network")
    func reportsMissingCredential() async throws {
        let client = RecordingHTTPClient(body: "{}")
        let snapshot = await BalanceProvider(spec: BalanceProviderCatalog.openRouter).fetch(
            context: context(provider: .openRouter, credentials: [:], http: client)
        )

        #expect(snapshot.status == .authRequired)
        #expect(await client.lastRequest == nil)
    }

    @Test("A rejected key is reported as authRequired, not a generic error")
    func mapsRejectedKeyToAuthRequired() async throws {
        let snapshot = await fetch(
            BalanceProviderCatalog.openRouter,
            json: #"{"error":{"message":"No auth credentials found","code":401}}"#,
            statusCode: 401,
            credentials: [.openRouterAPIKey: "sk-or-bad"]
        )

        #expect(snapshot.status == .authRequired)
    }

    @Test("An unrecognized payload fails loudly rather than showing a zero balance")
    func rejectsUnrecognizedPayload() async throws {
        let snapshot = await fetch(
            BalanceProviderCatalog.openRouter,
            json: #"{"data":{"something_else":1}}"#,
            credentials: [.openRouterAPIKey: "sk-or-test"]
        )

        #expect(snapshot.status == .error)
        #expect(snapshot.credits == nil)
        #expect(snapshot.message?.contains("no recognizable balance") == true)
    }

    @Test("Snapshots never carry the credential that produced them")
    func doesNotLeakCredentials() async throws {
        let snapshot = await fetch(
            BalanceProviderCatalog.openRouter,
            json: #"{"data":{"total_credits":50.0,"total_usage":12.34}}"#,
            credentials: [.openRouterAPIKey: "sk-or-must-not-survive"]
        )

        let encoded = try JSONEncoder().encode(snapshot)
        let text = try #require(String(data: encoded, encoding: .utf8))
        #expect(!text.contains("sk-or-must-not-survive"))
    }

    @Test("Every catalog entry is registered under a distinct provider")
    func catalogIsConsistent() {
        let providers = BalanceProviderCatalog.all.map(\.provider)
        #expect(Set(providers).count == providers.count)
        #expect(BalanceProviderCatalog.providers().map(\.id) == providers)
        for spec in BalanceProviderCatalog.all {
            #expect(spec.secret.provider == spec.provider)
            #expect(spec.account?.provider ?? spec.provider == spec.provider)
        }
    }

    // MARK: - Helpers

    private func fetch(
        _ spec: BalanceProviderSpec,
        json: String,
        statusCode: Int = 200,
        credentials: [CredentialKey: String]
    ) async -> ProviderUsageSnapshot {
        await BalanceProvider(spec: spec).fetch(
            context: context(
                provider: spec.provider,
                credentials: credentials,
                http: RecordingHTTPClient(body: json, statusCode: statusCode)
            )
        )
    }

    private func context(
        provider: ProviderID,
        credentials: [CredentialKey: String],
        http: any HTTPClient
    ) -> ProviderContext {
        ProviderContext(
            configuration: ProviderConfiguration(provider: provider),
            credentials: DictionaryCredentials(values: credentials),
            localCredentials: NoLocalCredentials(),
            http: http,
            now: now
        )
    }
}

private struct DictionaryCredentials: CredentialProviding {
    let values: [CredentialKey: String]

    func read(_ key: CredentialKey) async throws -> String? { values[key] }
    func write(_ value: String, for key: CredentialKey) async throws {}
    func delete(_ key: CredentialKey) async throws {}
}

private struct NoLocalCredentials: LocalCredentialResolving {
    func resolve(for provider: ProviderID) async throws -> ProviderCredential? { nil }
}

private actor RecordingHTTPClient: HTTPClient {
    private let body: String
    private let statusCode: Int
    private(set) var lastRequest: URLRequest?

    init(body: String, statusCode: Int = 200) {
        self.body = body
        self.statusCode = statusCode
    }

    func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        lastRequest = request
        let response = HTTPURLResponse(
            url: request.url!,
            statusCode: statusCode,
            httpVersion: "HTTP/1.1",
            headerFields: nil
        )!
        return (Data(body.utf8), response)
    }
}
