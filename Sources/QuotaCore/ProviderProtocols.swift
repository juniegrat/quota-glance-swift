import Foundation

public protocol HTTPClient: Sendable {
    func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse)
}

public struct URLSessionHTTPClient: HTTPClient, Sendable {
    private let session: URLSession

    public init() {
        session = Self.makeSession()
    }

    public init(session: URLSession) {
        self.session = session
    }

    public func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let (data, response) = try await session.data(for: request)
        guard let httpResponse = response as? HTTPURLResponse else {
            throw UsageProviderError.invalidResponse("The server did not return an HTTP response.")
        }
        return (data, httpResponse)
    }

    private static func makeSession() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 20
        configuration.timeoutIntervalForResource = 30
        configuration.waitsForConnectivity = false
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.httpAdditionalHeaders = [
            "Accept": "application/json",
            "User-Agent": "QuotaGlance/0.1",
        ]
        return URLSession(configuration: configuration)
    }
}

public protocol CredentialProviding: Sendable {
    func read(_ key: CredentialKey) async throws -> String?
    func write(_ value: String, for key: CredentialKey) async throws
    func delete(_ key: CredentialKey) async throws
}

public enum CredentialKey: String, CaseIterable, Sendable {
    case openAIAdminKey = "openai.admin-key"
    case openAIAPIKey = "openai.api-key"
    case anthropicAdminKey = "anthropic.admin-key"
    case kimiAPIKey = "kimi.api-key"
    case kimiAccessToken = "kimi.access-token"
    case openRouterAPIKey = "openrouter.api-key"
    case deepSeekAPIKey = "deepseek.api-key"
    case vercelAIGatewayAPIKey = "vercel-ai-gateway.api-key"
    case elevenLabsAPIKey = "elevenlabs.api-key"
    case stripeRestrictedKey = "stripe.restricted-key"
    case twilioAuthToken = "twilio.auth-token"
    case twilioAccountSID = "twilio.account-sid"
    case brightDataAPIKey = "brightdata.api-key"
    case xaiManagementKey = "xai.management-key"
    case xaiTeamID = "xai.team-id"

    public var provider: ProviderID {
        switch self {
        case .openAIAdminKey, .openAIAPIKey: .openAI
        case .anthropicAdminKey: .anthropic
        case .kimiAPIKey, .kimiAccessToken: .kimi
        case .openRouterAPIKey: .openRouter
        case .deepSeekAPIKey: .deepSeek
        case .vercelAIGatewayAPIKey: .vercelAIGateway
        case .elevenLabsAPIKey: .elevenLabs
        case .stripeRestrictedKey: .stripe
        case .twilioAuthToken, .twilioAccountSID: .twilio
        case .brightDataAPIKey: .brightData
        case .xaiManagementKey, .xaiTeamID: .xai
        }
    }
}

/// One editable Keychain item, described once so the Mac and iOS settings screens agree.
public struct CredentialField: Identifiable, Hashable, Sendable {
    public let key: CredentialKey
    public let title: String
    public let explanation: String

    public var id: String { key.rawValue }

    public init(key: CredentialKey, title: String, explanation: String) {
        self.key = key
        self.title = title
        self.explanation = explanation
    }
}

public extension ProviderID {
    /// Whether an API key alone is enough to read this provider.
    ///
    /// The others additionally read a CLI session that exists only on the Mac, so an iOS build
    /// can show them only once an API key has been saved.
    var worksWithAPIKeyAlone: Bool {
        switch self {
        case .openAI, .anthropic: false
        // Kimi membership quota needs the CLI session, but the Moonshot balance is plain HTTPS.
        case .kimi: false
        // Nous Portal's account endpoint takes the OAuth bearer Hermes already holds and has no
        // API-key auth at all, so there is nothing a phone could be given instead.
        case .hermes: false
        case .openRouter, .deepSeek, .vercelAIGateway, .elevenLabs, .stripe, .twilio, .brightData, .xai: true
        }
    }

    var credentialFields: [CredentialField] {
        switch self {
        case .openAI:
            [
                .init(
                    key: .openAIAdminKey,
                    title: "Organization Admin key",
                    explanation: "Optional · adds authoritative monthly API cost"
                ),
                .init(
                    key: .openAIAPIKey,
                    title: "Platform API key",
                    explanation: "Optional · adds prepaid API credit balance, separate from the ChatGPT plan"
                ),
            ]
        case .anthropic:
            [.init(
                key: .anthropicAdminKey,
                title: "Organization Admin key",
                explanation: "Optional · adds organization API cost"
            )]
        case .kimi:
            [.init(
                key: .kimiAPIKey,
                title: "Moonshot API key",
                explanation: "Optional · adds documented API cash and voucher balances"
            )]
        case .hermes:
            // Nothing to paste: `/api/oauth/account` accepts only the OAuth bearer from the
            // Hermes session, and that token rotates, so a copy saved here would go stale.
            []
        case .openRouter:
            [.init(
                key: .openRouterAPIKey,
                title: "OpenRouter API key",
                explanation: "Required · reads purchased credits minus lifetime usage"
            )]
        case .deepSeek:
            [.init(
                key: .deepSeekAPIKey,
                title: "DeepSeek API key",
                explanation: "Required · reads granted and topped-up balance"
            )]
        case .vercelAIGateway:
            [.init(
                key: .vercelAIGatewayAPIKey,
                title: "AI Gateway API key",
                explanation: "Required · an AI Gateway key, not a Vercel account token"
            )]
        case .elevenLabs:
            [.init(
                key: .elevenLabsAPIKey,
                title: "ElevenLabs API key",
                explanation: "Required · reads the character quota for the current period"
            )]
        case .stripe:
            [.init(
                key: .stripeRestrictedKey,
                title: "Stripe restricted key",
                explanation: "Required · use a restricted key with read-only Balance access"
            )]
        case .twilio:
            [
                .init(
                    key: .twilioAccountSID,
                    title: "Twilio Account SID",
                    explanation: "Required · identifies the account whose balance is read"
                ),
                .init(
                    key: .twilioAuthToken,
                    title: "Twilio Auth Token",
                    explanation: "Required · paired with the Account SID for HTTP Basic auth"
                ),
            ]
        case .brightData:
            [.init(
                key: .brightDataAPIKey,
                title: "Bright Data API key",
                explanation: "Required · reads account balance and pending charges"
            )]
        case .xai:
            [
                .init(
                    key: .xaiTeamID,
                    title: "xAI Team ID",
                    explanation: "Required · the team whose prepaid balance is read"
                ),
                .init(
                    key: .xaiManagementKey,
                    title: "xAI Management API key",
                    explanation: "Required · a Management API key, not a normal xAI API key"
                ),
            ]
        }
    }
}

public struct ProviderContext: Sendable {
    public let configuration: ProviderConfiguration
    public let credentials: any CredentialProviding
    public let localCredentials: any LocalCredentialResolving
    public let http: any HTTPClient
    public let now: Date

    public init(
        configuration: ProviderConfiguration,
        credentials: any CredentialProviding,
        localCredentials: any LocalCredentialResolving,
        http: any HTTPClient,
        now: Date = .now
    ) {
        self.configuration = configuration
        self.credentials = credentials
        self.localCredentials = localCredentials
        self.http = http
        self.now = now
    }
}

public protocol UsageProvider: Sendable {
    var id: ProviderID { get }
    func fetch(context: ProviderContext) async -> ProviderUsageSnapshot
}

public enum UsageProviderError: LocalizedError, Sendable, Equatable {
    case authenticationRequired(String)
    case invalidCredential(String)
    case invalidResponse(String)
    case rateLimited(retryAfter: TimeInterval?)
    case server(statusCode: Int, message: String?)
    case unavailable(String)

    public var errorDescription: String? {
        switch self {
        case let .authenticationRequired(message): message
        case let .invalidCredential(message): message
        case let .invalidResponse(message): message
        case let .rateLimited(retryAfter):
            if let retryAfter {
                "Rate limited. Try again in \(Int(retryAfter.rounded())) seconds."
            } else {
                "Rate limited. Try again shortly."
            }
        case let .server(statusCode, message):
            message ?? "The provider returned HTTP \(statusCode)."
        case let .unavailable(message): message
        }
    }
}

public enum ProviderResponseValidator {
    public static func validate(_ response: HTTPURLResponse, data: Data) throws {
        switch response.statusCode {
        case 200 ..< 300:
            return
        case 401, 403:
            throw UsageProviderError.invalidCredential(
                "Authentication was rejected. Sign in again or update this provider’s credential."
            )
        case 429:
            let retryAfter = response.value(forHTTPHeaderField: "Retry-After").flatMap(TimeInterval.init)
            throw UsageProviderError.rateLimited(retryAfter: retryAfter)
        default:
            let message = ServerErrorMessage.decode(from: data)
            throw UsageProviderError.server(statusCode: response.statusCode, message: message)
        }
    }
}

private enum ServerErrorMessage {
    static func decode(from data: Data) -> String? {
        guard
            let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else {
            return nil
        }

        if let message = object["message"] as? String {
            return message
        }
        if let error = object["error"] as? [String: Any], let message = error["message"] as? String {
            return message
        }
        if let error = object["error"] as? String {
            return error
        }
        return nil
    }
}
