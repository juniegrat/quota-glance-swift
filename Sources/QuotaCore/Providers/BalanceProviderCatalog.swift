import Foundation

/// The single-endpoint balance providers QuotaGlance ships with.
///
/// Each entry documents the endpoint it reads and the response fields it depends on, so a future
/// breakage can be diagnosed against the provider's own reference without reading the parser.
public enum BalanceProviderCatalog {
    public static let all: [BalanceProviderSpec] = [
        openRouter, deepSeek, vercelAIGateway, elevenLabs, stripe, twilio, brightData, xai,
    ]

    public static func providers() -> [any UsageProvider] {
        all.map(BalanceProvider.init(spec:))
    }

    // MARK: - OpenRouter

    /// `GET https://openrouter.ai/api/v1/credits` → `{ "data": { "total_credits", "total_usage" } }`
    /// Both are lifetime totals in USD; the spendable balance is their difference.
    static let openRouter = BalanceProviderSpec(
        provider: .openRouter,
        secret: .openRouterAPIKey,
        missingCredentialMessage: "Save an OpenRouter API key to read your credit balance.",
        makeRequest: { secret, _ in
            BalanceRequestBuilder.bearer(URL(string: "https://openrouter.ai/api/v1/credits")!, token: secret)
        },
        parse: { root, _ in
            let data = root.value(at: ["data"]) ?? root
            guard
                let purchased = data.decimal(at: ["total_credits"]),
                let used = data.decimal(at: ["total_usage"])
            else {
                throw BalanceParsingHelpers.unrecognized(.openRouter)
            }

            return BalanceReading(
                plan: "OpenRouter credits",
                spend: MoneyAmount(amount: used),
                credits: CreditBalance(amount: purchased - used, currencyCode: "USD"),
                metrics: [
                    ProviderMetric(
                        id: "openrouter-purchased",
                        title: "Credits purchased",
                        value: BalanceParsingHelpers.money(purchased, "USD"),
                        detail: "Lifetime total."
                    ),
                    ProviderMetric(
                        id: "openrouter-used",
                        title: "Credits used",
                        value: BalanceParsingHelpers.money(used, "USD"),
                        detail: "Lifetime total."
                    ),
                ]
            )
        }
    )

    // MARK: - DeepSeek

    /// `GET https://api.deepseek.com/user/balance` →
    /// `{ "is_available", "balance_infos": [{ "currency", "total_balance", "granted_balance", "topped_up_balance" }] }`
    /// DeepSeek reports one entry per currency, so the first entry drives the headline balance.
    static let deepSeek = BalanceProviderSpec(
        provider: .deepSeek,
        secret: .deepSeekAPIKey,
        missingCredentialMessage: "Save a DeepSeek API key to read your balance.",
        makeRequest: { secret, _ in
            BalanceRequestBuilder.bearer(URL(string: "https://api.deepseek.com/user/balance")!, token: secret)
        },
        parse: { root, _ in
            guard let infos = root.value(at: ["balance_infos"])?.arrayValue, !infos.isEmpty else {
                throw BalanceParsingHelpers.unrecognized(.deepSeek)
            }

            var credits: CreditBalance?
            var metrics: [ProviderMetric] = []
            for (index, info) in infos.enumerated() {
                let currency = info.string(at: ["currency"]) ?? "USD"
                if let total = info.decimal(at: ["total_balance"]) {
                    if credits == nil {
                        credits = CreditBalance(amount: total, currencyCode: currency)
                    }
                    metrics.append(
                        ProviderMetric(
                            id: "deepseek-total-\(index)",
                            title: "Balance (\(currency.uppercased()))",
                            value: BalanceParsingHelpers.money(total, currency)
                        )
                    )
                }
                if let granted = info.decimal(at: ["granted_balance"]), granted > 0 {
                    metrics.append(
                        ProviderMetric(
                            id: "deepseek-granted-\(index)",
                            title: "Granted (\(currency.uppercased()))",
                            value: BalanceParsingHelpers.money(granted, currency),
                            detail: "Promotional credit; expires before topped-up balance is used."
                        )
                    )
                }
                if let toppedUp = info.decimal(at: ["topped_up_balance"]) {
                    metrics.append(
                        ProviderMetric(
                            id: "deepseek-topped-up-\(index)",
                            title: "Topped up (\(currency.uppercased()))",
                            value: BalanceParsingHelpers.money(toppedUp, currency)
                        )
                    )
                }
            }

            guard credits != nil else { throw BalanceParsingHelpers.unrecognized(.deepSeek) }

            let isAvailable = root.bool(at: ["is_available"]) ?? true
            return BalanceReading(
                plan: "DeepSeek platform",
                credits: credits,
                metrics: metrics,
                message: isAvailable ? nil : "DeepSeek reports this balance as unusable for API calls."
            )
        }
    )

    // MARK: - Vercel AI Gateway

    /// `GET https://ai-gateway.vercel.sh/v1/credits` → `{ "balance": "95.50", "total_used": "4.50" }`
    /// Both are USD strings. The key is an AI Gateway key, not a Vercel account token.
    static let vercelAIGateway = BalanceProviderSpec(
        provider: .vercelAIGateway,
        secret: .vercelAIGatewayAPIKey,
        missingCredentialMessage: "Save an AI Gateway API key to read your credit balance.",
        makeRequest: { secret, _ in
            BalanceRequestBuilder.bearer(URL(string: "https://ai-gateway.vercel.sh/v1/credits")!, token: secret)
        },
        parse: { root, _ in
            guard let balance = root.decimal(at: ["balance"]) else {
                throw BalanceParsingHelpers.unrecognized(.vercelAIGateway)
            }
            let used = root.decimal(at: ["total_used"])

            return BalanceReading(
                plan: "AI Gateway credits",
                spend: used.map { MoneyAmount(amount: $0) },
                credits: CreditBalance(amount: balance, currencyCode: "USD"),
                metrics: used.map {
                    [
                        ProviderMetric(
                            id: "vercel-total-used",
                            title: "Credits used",
                            value: BalanceParsingHelpers.money($0, "USD"),
                            detail: "Lifetime total."
                        ),
                    ]
                } ?? []
            )
        }
    )

    // MARK: - ElevenLabs

    /// `GET https://api.elevenlabs.io/v1/user/subscription` (header `xi-api-key`) →
    /// `{ "tier", "character_count", "character_limit", "status", "voice_slots_used", "voice_limit",
    ///    "next_character_count_reset_unix" }`
    /// This is a character quota rather than money, so it is reported as a usage window.
    static let elevenLabs = BalanceProviderSpec(
        provider: .elevenLabs,
        secret: .elevenLabsAPIKey,
        missingCredentialMessage: "Save an ElevenLabs API key to read your character quota.",
        makeRequest: { secret, _ in
            BalanceRequestBuilder.header(
                URL(string: "https://api.elevenlabs.io/v1/user/subscription")!,
                name: "xi-api-key",
                value: secret
            )
        },
        parse: { root, now in
            guard
                let limit = root.double(at: ["character_limit"]), limit > 0,
                let used = root.double(at: ["character_count"])
            else {
                throw BalanceParsingHelpers.unrecognized(.elevenLabs)
            }

            let window = UsageWindow(
                id: "characters",
                title: "Characters",
                usedFraction: used / limit,
                resetsAt: FlexibleDateParser.date(
                    from: root.value(at: ["next_character_count_reset_unix"]),
                    relativeTo: now
                ),
                detail: "\(Int(used)) of \(Int(limit)) characters used."
            )

            var metrics: [ProviderMetric] = []
            if let slots = root.decimal(at: ["voice_slots_used"]), let voiceLimit = root.decimal(at: ["voice_limit"]) {
                metrics.append(
                    ProviderMetric(
                        id: "elevenlabs-voices",
                        title: "Voice slots",
                        value: .text("\(slots) of \(voiceLimit)")
                    )
                )
            }

            let status = root.string(at: ["status"])
            return BalanceReading(
                plan: root.string(at: ["tier"])?.capitalized,
                windows: [window],
                metrics: metrics,
                message: status.flatMap { $0 == "active" ? nil : "Subscription status: \($0)." }
            )
        }
    )

    // MARK: - Stripe

    /// `GET https://api.stripe.com/v1/balance` →
    /// `{ "available": [{ "amount", "currency" }], "pending": [...] }`
    /// Amounts are in the smallest currency unit. Use a **restricted** key with read-only
    /// Balance permission — never a live secret key.
    static let stripe = BalanceProviderSpec(
        provider: .stripe,
        secret: .stripeRestrictedKey,
        missingCredentialMessage: "Save a restricted Stripe key with read access to Balance.",
        makeRequest: { secret, _ in
            BalanceRequestBuilder.bearer(URL(string: "https://api.stripe.com/v1/balance")!, token: secret)
        },
        parse: { root, _ in
            func entries(_ field: String, title: String) -> [ProviderMetric] {
                (root.value(at: [field])?.arrayValue ?? []).enumerated().compactMap { index, entry in
                    guard let minor = entry.decimal(at: ["amount"]) else { return nil }
                    let currency = entry.string(at: ["currency"]) ?? "USD"
                    let amount = BalanceParsingHelpers.fromMinorUnits(minor, currency: currency)
                    return ProviderMetric(
                        id: "stripe-\(field)-\(index)",
                        title: "\(title) (\(currency.uppercased()))",
                        value: BalanceParsingHelpers.money(amount, currency)
                    )
                }
            }

            let available = entries("available", title: "Available")
            let pending = entries("pending", title: "Pending")
            guard !available.isEmpty || !pending.isEmpty else {
                throw BalanceParsingHelpers.unrecognized(.stripe)
            }

            var credits: CreditBalance?
            if
                let first = root.value(at: ["available"])?.arrayValue?.first,
                let minor = first.decimal(at: ["amount"])
            {
                let currency = first.string(at: ["currency"]) ?? "USD"
                credits = CreditBalance(
                    amount: BalanceParsingHelpers.fromMinorUnits(minor, currency: currency),
                    currencyCode: currency
                )
            }

            let isLive = root.bool(at: ["livemode"]) ?? true
            return BalanceReading(
                plan: isLive ? "Stripe balance" : "Stripe balance (test mode)",
                credits: credits,
                metrics: available + pending
            )
        }
    )

    // MARK: - Bright Data

    /// `GET https://api.brightdata.com/customer/balance` → `{ "balance", "pending_balance" }`, USD.
    static let brightData = BalanceProviderSpec(
        provider: .brightData,
        secret: .brightDataAPIKey,
        missingCredentialMessage: "Save a Bright Data API key to read your account balance.",
        makeRequest: { secret, _ in
            BalanceRequestBuilder.bearer(URL(string: "https://api.brightdata.com/customer/balance")!, token: secret)
        },
        parse: { root, _ in
            guard let balance = root.decimal(at: ["balance"]) else {
                throw BalanceParsingHelpers.unrecognized(.brightData)
            }
            let pending = root.decimal(at: ["pending_balance"])

            var metrics = [
                ProviderMetric(
                    id: "brightdata-balance",
                    title: "Account balance",
                    value: BalanceParsingHelpers.money(balance, "USD")
                ),
            ]
            if let pending {
                metrics.append(
                    ProviderMetric(
                        id: "brightdata-pending",
                        title: "Pending charges",
                        value: BalanceParsingHelpers.money(pending, "USD"),
                        detail: "Usage accrued but not yet billed."
                    )
                )
            }

            return BalanceReading(
                plan: "Bright Data account",
                credits: CreditBalance(amount: balance, currencyCode: "USD"),
                metrics: metrics
            )
        }
    )

    // MARK: - xAI

    /// `GET https://management-api.x.ai/v1/billing/teams/{team_id}/prepaid/balance` →
    /// `{ "changes": [...], "total": { "val": "-1000" } }`, where `val` is USD cents.
    ///
    /// Note the host: this is the Management API, not `api.x.ai`, which 404s on this path. The key
    /// is a Management API key rather than an ordinary xAI inference key.
    ///
    /// ponytail: xAI documents the ledger from its own side — the sample shows a `PURCHASE`
    /// carrying `-1000`, so credit added reads negative and the spendable balance is `-total`.
    /// That sign convention is not stated in prose, so the raw signed cents are also surfaced as a
    /// metric: if the headline ever disagrees with the xAI console, drop the negation here and the
    /// `flipsLedgerSign` expectation in the tests.
    static let xai = BalanceProviderSpec(
        provider: .xai,
        secret: .xaiManagementKey,
        account: .xaiTeamID,
        missingCredentialMessage: "Save both an xAI Team ID and a Management API key to read your balance.",
        makeRequest: { secret, account in
            let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_"))
            guard
                let account,
                let encoded = account.addingPercentEncoding(withAllowedCharacters: allowed),
                encoded == account,
                let url = URL(string: "https://management-api.x.ai/v1/billing/teams/\(encoded)/prepaid/balance")
            else {
                throw UsageProviderError.invalidCredential("The xAI Team ID is not a usable identifier.")
            }
            return BalanceRequestBuilder.bearer(url, token: secret)
        },
        parse: { root, _ in
            guard let cents = root.firstDecimal(at: [["total", "val"], ["total"]]) else {
                throw BalanceParsingHelpers.unrecognized(.xai)
            }

            return BalanceReading(
                plan: "xAI prepaid credits",
                credits: CreditBalance(amount: -cents / 100, currencyCode: "USD"),
                metrics: [
                    ProviderMetric(
                        id: "xai-ledger-total",
                        title: "Ledger total",
                        value: .number(cents, unit: "cents"),
                        detail: "Raw signed value from xAI; credit added reads negative."
                    ),
                ]
            )
        }
    )

    // MARK: - Twilio

    /// `GET https://api.twilio.com/2010-04-01/Accounts/{AccountSid}/Balance.json` (HTTP Basic,
    /// Account SID as username) → `{ "account_sid", "balance", "currency" }`.
    static let twilio = BalanceProviderSpec(
        provider: .twilio,
        secret: .twilioAuthToken,
        account: .twilioAccountSID,
        missingCredentialMessage: "Save both a Twilio Account SID and Auth Token to read your balance.",
        makeRequest: { secret, account in
            guard
                let account,
                let encoded = account.addingPercentEncoding(withAllowedCharacters: .alphanumerics),
                let url = URL(string: "https://api.twilio.com/2010-04-01/Accounts/\(encoded)/Balance.json")
            else {
                throw UsageProviderError.invalidCredential("The Twilio Account SID is not a usable identifier.")
            }
            return BalanceRequestBuilder.basic(url, username: account, password: secret)
        },
        parse: { root, _ in
            guard let balance = root.decimal(at: ["balance"]) else {
                throw BalanceParsingHelpers.unrecognized(.twilio)
            }
            let currency = root.string(at: ["currency"]) ?? "USD"

            return BalanceReading(
                plan: "Twilio account balance",
                credits: CreditBalance(amount: balance, currencyCode: currency),
                metrics: [
                    ProviderMetric(
                        id: "twilio-balance",
                        title: "Account balance",
                        value: BalanceParsingHelpers.money(balance, currency)
                    ),
                ]
            )
        }
    )
}
