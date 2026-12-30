import Foundation

/// A provider whose entire integration is "GET one authenticated URL, read the money out of it".
///
/// Six of QuotaGlance's providers work exactly that way, so they share this one implementation and
/// differ only by their `BalanceProviderSpec`. Providers with local sessions, token refresh, or
/// several fan-out endpoints (OpenAI, Anthropic, Kimi) keep their own bespoke types.
public struct BalanceProvider: UsageProvider, Sendable {
    public let id: ProviderID
    private let spec: BalanceProviderSpec

    public init(spec: BalanceProviderSpec) {
        id = spec.provider
        self.spec = spec
    }

    public func fetch(context: ProviderContext) async -> ProviderUsageSnapshot {
        let secret: String?
        let account: String?
        do {
            secret = try await context.credentials.read(spec.secret)
            account = if let key = spec.account {
                try await context.credentials.read(key)
            } else {
                nil
            }
        } catch {
            return .unavailable(
                provider: spec.provider,
                status: .error,
                message: error.localizedDescription,
                at: context.now
            )
        }

        guard let secret, !secret.isEmpty, spec.account == nil || !(account ?? "").isEmpty else {
            return .unavailable(
                provider: spec.provider,
                status: .authRequired,
                message: spec.missingCredentialMessage,
                at: context.now
            )
        }

        do {
            let request = try spec.makeRequest(secret, account)
            let (data, response) = try await context.http.data(for: request)
            try ProviderResponseValidator.validate(response, data: data)

            let root: JSONValue
            do {
                root = try JSONDecoder().decode(JSONValue.self, from: data)
            } catch {
                throw UsageProviderError.invalidResponse(
                    "\(spec.provider.displayName) returned balance data in an unsupported format."
                )
            }

            let reading = try spec.parse(root, context.now)
            return ProviderUsageSnapshot(
                provider: spec.provider,
                fetchedAt: context.now,
                source: .apiKey,
                plan: reading.plan,
                windows: reading.windows,
                spend: reading.spend,
                credits: reading.credits,
                metrics: reading.metrics,
                message: reading.message
            )
        } catch {
            let status: SnapshotStatus = switch error {
            case UsageProviderError.invalidCredential, UsageProviderError.authenticationRequired:
                .authRequired
            default:
                .error
            }
            return .unavailable(
                provider: spec.provider,
                status: status,
                message: error.localizedDescription,
                at: context.now
            )
        }
    }
}

/// Everything that distinguishes one single-endpoint balance provider from another.
public struct BalanceProviderSpec: Sendable {
    public let provider: ProviderID
    /// The Keychain item holding the secret this provider authenticates with.
    public let secret: CredentialKey
    /// A second, non-secret identifier some providers need in the URL (Twilio's Account SID).
    public let account: CredentialKey?
    let missingCredentialMessage: String
    let makeRequest: @Sendable (_ secret: String, _ account: String?) throws -> URLRequest
    let parse: @Sendable (_ root: JSONValue, _ now: Date) throws -> BalanceReading

    init(
        provider: ProviderID,
        secret: CredentialKey,
        account: CredentialKey? = nil,
        missingCredentialMessage: String,
        makeRequest: @escaping @Sendable (_ secret: String, _ account: String?) throws -> URLRequest,
        parse: @escaping @Sendable (_ root: JSONValue, _ now: Date) throws -> BalanceReading
    ) {
        self.provider = provider
        self.secret = secret
        self.account = account
        self.missingCredentialMessage = missingCredentialMessage
        self.makeRequest = makeRequest
        self.parse = parse
    }
}

/// The normalized result of reading one balance endpoint.
struct BalanceReading: Sendable {
    var plan: String?
    var windows: [UsageWindow] = []
    var spend: MoneyAmount?
    var credits: CreditBalance?
    var metrics: [ProviderMetric] = []
    var message: String?
}

enum BalanceRequestBuilder {
    static func bearer(_ url: URL, token: String) -> URLRequest {
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        return request
    }

    static func header(_ url: URL, name: String, value: String) -> URLRequest {
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.setValue(value, forHTTPHeaderField: name)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        return request
    }

    static func basic(_ url: URL, username: String, password: String) -> URLRequest {
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        let encoded = Data("\(username):\(password)".utf8).base64EncodedString()
        request.setValue("Basic \(encoded)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        return request
    }
}

enum BalanceParsingHelpers {
    static func money(_ amount: Decimal, _ currency: String) -> ProviderMetricValue {
        .money(MoneyAmount(amount: amount, currencyCode: currency))
    }

    /// Providers that quote amounts in minor units (Stripe) need the exponent for the currency.
    /// ponytail: only the zero-decimal currencies Stripe actually documents are special-cased;
    /// extend this table if a three-decimal currency (BHD, KWD, TND) ever shows up in the UI.
    static func fromMinorUnits(_ amount: Decimal, currency: String) -> Decimal {
        let zeroDecimal: Set<String> = [
            "BIF", "CLP", "DJF", "GNF", "JPY", "KMF", "KRW", "MGA",
            "PYG", "RWF", "UGX", "VND", "VUV", "XAF", "XOF", "XPF",
        ]
        return zeroDecimal.contains(currency.uppercased()) ? amount : amount / 100
    }

    static func unrecognized(_ provider: ProviderID) -> UsageProviderError {
        .invalidResponse("\(provider.displayName) returned no recognizable balance fields.")
    }
}
