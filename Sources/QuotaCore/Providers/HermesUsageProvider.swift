import Foundation

/// Nous Portal subscription and top-up credits, as the Hermes agent reads them.
///
/// Hermes ships its own client for this endpoint (`hermes_cli/nous_account.py`), which documents
/// the contract this provider mirrors: `GET {portal}/api/oauth/account` with the OAuth bearer the
/// agent already holds, and **no API-key auth** — which is why there is no key to paste in
/// Settings and why the card is macOS-only.
///
/// Only the read-only account endpoint is used. Hermes' `/api/billing/*` routes are the write side
/// (buy credits, configure auto-reload) and QuotaGlance has no business touching them.
public struct HermesUsageProvider: UsageProvider, Sendable {
    public let id = ProviderID.hermes

    private let defaultPortalBaseURL: URL

    public init(
        defaultPortalBaseURL: URL = URL(string: "https://portal.nousresearch.com")!
    ) {
        self.defaultPortalBaseURL = defaultPortalBaseURL
    }

    public func fetch(context: ProviderContext) async -> ProviderUsageSnapshot {
        guard context.configuration.authenticationMode == .automatic else {
            return .unavailable(
                provider: .hermes,
                status: .authRequired,
                message: "Hermes reads the local agent session, so it needs automatic mode.",
                at: context.now
            )
        }

        let credential: ProviderCredential?
        do {
            credential = try await context.localCredentials.resolve(for: .hermes)
        } catch {
            return .unavailable(
                provider: .hermes,
                status: .error,
                message: error.localizedDescription,
                at: context.now
            )
        }

        guard let credential else {
            return .unavailable(
                provider: .hermes,
                status: .authRequired,
                message: "Sign in with the Hermes agent to read Nous Portal credits.",
                at: context.now
            )
        }

        if credential.isExpired(relativeTo: context.now) {
            return .unavailable(
                provider: .hermes,
                status: .authRequired,
                message: "The Hermes session has expired. Sign in again in Hermes.",
                at: context.now
            )
        }

        do {
            let account = try await fetchAccount(credential: credential, http: context.http, now: context.now)
            return ProviderUsageSnapshot(
                provider: .hermes,
                fetchedAt: context.now,
                source: .localSession,
                plan: account.plan,
                accountLabel: account.accountLabel,
                windows: account.windows,
                credits: account.topUpCredits,
                metrics: account.metrics,
                message: account.message
            )
        } catch {
            return .unavailable(
                provider: .hermes,
                status: .error,
                message: error.localizedDescription,
                at: context.now
            )
        }
    }

    private func fetchAccount(
        credential: ProviderCredential,
        http: any HTTPClient,
        now: Date
    ) async throws -> HermesAccountData {
        let base = credential.metadata["portal_base_url"]
            .flatMap(URL.init(string:)) ?? defaultPortalBaseURL
        let endpoint = base.appendingPathComponent("api/oauth/account")

        var request = URLRequest(url: endpoint)
        request.httpMethod = "GET"
        request.setValue("Bearer \(credential.accessToken)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let (data, response) = try await http.data(for: request)
        try ProviderResponseValidator.validate(response, data: data)
        return try HermesAccountParser.parse(data, now: now)
    }
}

struct HermesAccountData: Sendable, Equatable {
    let plan: String?
    let accountLabel: String?
    let windows: [UsageWindow]
    let topUpCredits: CreditBalance?
    let metrics: [ProviderMetric]
    let message: String?
}

enum HermesAccountParser {
    static func parse(_ data: Data, now: Date) throws -> HermesAccountData {
        let root: JSONValue
        do {
            root = try JSONDecoder().decode(JSONValue.self, from: data)
        } catch {
            throw UsageProviderError.invalidResponse("Nous Portal returned account data in an unsupported format.")
        }

        let subscription = root.value(at: ["subscription"])
        let access = root.value(at: ["paid_service_access"])

        var windows: [UsageWindow] = []
        if let window = creditsWindow(subscription: subscription, access: access, now: now) {
            windows.append(window)
        }

        var metrics: [ProviderMetric] = []
        if let total = access?.double(at: ["total_usable_credits"]) {
            metrics.append(ProviderMetric(
                id: "hermes.total_usable_credits",
                title: "Usable",
                value: .money(money(total)),
                detail: "Subscription plus top-up credits available to spend."
            ))
        }
        if let rollover = subscription?.double(at: ["rollover_credits"]), rollover > 0 {
            metrics.append(ProviderMetric(
                id: "hermes.rollover_credits",
                title: "Rollover",
                value: .money(money(rollover))
            ))
        }

        let topUp = access?.double(at: ["purchased_credits_remaining"])

        return HermesAccountData(
            plan: planLabel(subscription),
            accountLabel: root.string(at: ["user", "email"]),
            windows: windows,
            // Top-up credits are bought outright and never expire, so they read as a balance
            // rather than as a window with a reset.
            topUpCredits: topUp.map { CreditBalance(amount: decimal($0), currencyCode: "USD") },
            metrics: metrics,
            message: accessMessage(access)
        )
    }

    /// The subscription allowance as a window: what is left of the monthly grant, and when the
    /// billing period rolls it back over.
    private static func creditsWindow(
        subscription: JSONValue?,
        access: JSONValue?,
        now: Date
    ) -> UsageWindow? {
        guard let monthly = subscription?.double(at: ["monthly_credits"]), monthly > 0 else { return nil }
        // `paid_service_access` carries the authoritative remaining figure; the subscription block
        // repeats it, so it is the fallback rather than the source.
        guard let remaining = access?.double(at: ["subscription_credits_remaining"])
            ?? subscription?.double(at: ["credits_remaining"])
        else {
            return nil
        }

        let used = 1 - (remaining / monthly)
        return UsageWindow(
            id: "hermes.subscription_credits",
            title: "Subscription credits",
            usedFraction: used,
            resetsAt: FlexibleDateParser.date(from: subscription?.value(at: ["current_period_end"]), relativeTo: now),
            detail: "\(formatted(remaining)) of \(formatted(monthly)) left"
        )
    }

    private static func planLabel(_ subscription: JSONValue?) -> String? {
        guard let plan = subscription?.string(at: ["plan"]), !plan.isEmpty else { return nil }
        guard let charge = subscription?.double(at: ["monthly_charge"]), charge > 0 else { return plan }
        return "\(plan) · \(formatted(charge))/mo"
    }

    /// Nous explains a blocked account in `reason`; anything else is the account working normally.
    private static func accessMessage(_ access: JSONValue?) -> String? {
        guard access?.boolValue(at: ["allowed"]) == false else { return nil }
        guard let reason = access?.string(at: ["reason"]), !reason.isEmpty else {
            return "Nous Portal reports this account cannot spend right now."
        }
        return "Nous Portal: \(reason)"
    }

    /// Nous emits these as JSON numbers, so a `Decimal` built from the double is as exact as the
    /// wire format itself — no precision is lost that the payload had.
    private static func money(_ value: Double) -> MoneyAmount {
        MoneyAmount(amount: decimal(value), currencyCode: "USD")
    }

    private static func decimal(_ value: Double) -> Decimal {
        Decimal(string: String(format: "%.4f", value), locale: Locale(identifier: "en_US_POSIX")) ?? Decimal(value)
    }

    private static func formatted(_ value: Double) -> String {
        let amount = MoneyAmount(amount: decimal(value), currencyCode: "USD")
        return amount.formatted
    }
}

private extension JSONValue {
    func boolValue(at path: [String]) -> Bool? {
        value(at: path)?.boolValue
    }
}
