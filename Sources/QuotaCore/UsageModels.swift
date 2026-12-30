import Foundation

public enum ProviderID: String, CaseIterable, Codable, Hashable, Identifiable, Sendable {
    case openAI = "openai"
    case anthropic
    case kimi
    case hermes
    case openRouter = "openrouter"
    case deepSeek = "deepseek"
    case vercelAIGateway = "vercel_ai_gateway"
    case elevenLabs = "elevenlabs"
    case stripe
    case twilio
    case brightData = "brightdata"
    case xai

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .openAI: "OpenAI"
        case .anthropic: "Anthropic"
        case .kimi: "Kimi"
        case .hermes: "Hermes"
        case .openRouter: "OpenRouter"
        case .deepSeek: "DeepSeek"
        case .vercelAIGateway: "Vercel AI Gateway"
        case .elevenLabs: "ElevenLabs"
        case .stripe: "Stripe"
        case .twilio: "Twilio"
        case .brightData: "Bright Data"
        case .xai: "xAI"
        }
    }

    /// One line describing what this provider's card reports.
    public var summary: String {
        switch self {
        case .openAI: "Codex subscription windows and OpenAI spend"
        case .anthropic: "Claude and Claude Code limits"
        case .kimi: "Kimi Code quota and Moonshot balance"
        case .hermes: "Nous Portal subscription and top-up credits"
        case .openRouter: "Remaining prepaid credits"
        case .deepSeek: "Granted and topped-up balance"
        case .vercelAIGateway: "AI Gateway credit balance and lifetime spend"
        case .elevenLabs: "Character quota for the current billing period"
        case .stripe: "Available and pending payout balance"
        case .twilio: "Account balance"
        case .brightData: "Account and pending balance"
        case .xai: "Prepaid credit balance"
        }
    }
}

public enum SnapshotSource: String, Codable, Hashable, Sendable {
    case officialCLI = "official_cli"
    case statusLine = "status_line"
    case oauth
    case adminAPI = "admin_api"
    case apiKey = "api_key"
    case localSession = "local_session"
    case cache
    case fixture

    public var label: String {
        switch self {
        case .officialCLI: "Official CLI"
        case .statusLine: "Status line"
        case .oauth: "OAuth"
        case .adminAPI: "Admin API"
        case .apiKey: "API key"
        case .localSession: "Local session"
        case .cache: "Cached"
        case .fixture: "Preview"
        }
    }
}

public enum SnapshotStatus: String, Codable, Hashable, Sendable {
    case live
    case cached
    case authRequired = "auth_required"
    case unavailable
    case error
}

public struct UsageWindow: Codable, Hashable, Identifiable, Sendable {
    public let id: String
    public let title: String
    public let usedFraction: Double
    public let resetsAt: Date?
    public let durationSeconds: TimeInterval?
    public let detail: String?

    public init(
        id: String,
        title: String,
        usedFraction: Double,
        resetsAt: Date? = nil,
        durationSeconds: TimeInterval? = nil,
        detail: String? = nil
    ) {
        self.id = id
        self.title = title
        self.usedFraction = usedFraction
        self.resetsAt = resetsAt
        self.durationSeconds = durationSeconds
        self.detail = detail
    }

    public var clampedUsedFraction: Double {
        min(max(usedFraction, 0), 1)
    }

    public var remainingFraction: Double {
        1 - clampedUsedFraction
    }

    public var usedPercent: Int {
        Int((clampedUsedFraction * 100).rounded())
    }

    public var remainingPercent: Int {
        max(0, 100 - usedPercent)
    }
}

public struct MoneyAmount: Codable, Hashable, Sendable {
    public let amount: Decimal
    public let currencyCode: String

    public init(amount: Decimal, currencyCode: String = "USD") {
        self.amount = amount
        self.currencyCode = currencyCode.uppercased()
    }
}

public struct CreditBalance: Codable, Hashable, Sendable {
    public let amount: Decimal?
    public let currencyCode: String?
    public let isUnlimited: Bool

    public init(amount: Decimal?, currencyCode: String? = nil, isUnlimited: Bool = false) {
        self.amount = amount
        self.currencyCode = currencyCode?.uppercased()
        self.isUnlimited = isUnlimited
    }
}

public enum ProviderMetricValue: Codable, Hashable, Sendable {
    case money(MoneyAmount)
    case number(Decimal, unit: String)
    case text(String)
}

public extension MoneyAmount {
    var formatted: String {
        amount.formatted(.currency(code: currencyCode))
    }
}

public extension CreditBalance {
    var formatted: String {
        if isUnlimited { return "Unlimited" }
        guard let amount else { return "—" }
        return amount.formatted(.currency(code: currencyCode ?? "USD"))
    }
}

public extension ProviderMetricValue {
    var formatted: String {
        switch self {
        case let .money(money):
            money.formatted
        case let .number(value, unit):
            "\(value.formatted()) \(unit)"
        case let .text(value):
            value
        }
    }
}

public struct ProviderMetric: Codable, Hashable, Identifiable, Sendable {
    public let id: String
    public let title: String
    public let value: ProviderMetricValue
    public let detail: String?

    public init(id: String, title: String, value: ProviderMetricValue, detail: String? = nil) {
        self.id = id
        self.title = title
        self.value = value
        self.detail = detail
    }
}

public struct ProviderUsageSnapshot: Codable, Hashable, Identifiable, Sendable {
    public let provider: ProviderID
    public let fetchedAt: Date
    public let source: SnapshotSource
    public let status: SnapshotStatus
    public let plan: String?
    public let accountLabel: String?
    public let windows: [UsageWindow]
    public let spend: MoneyAmount?
    public let credits: CreditBalance?
    public let metrics: [ProviderMetric]
    public let message: String?

    public var id: ProviderID { provider }

    public init(
        provider: ProviderID,
        fetchedAt: Date = .now,
        source: SnapshotSource,
        status: SnapshotStatus = .live,
        plan: String? = nil,
        accountLabel: String? = nil,
        windows: [UsageWindow] = [],
        spend: MoneyAmount? = nil,
        credits: CreditBalance? = nil,
        metrics: [ProviderMetric] = [],
        message: String? = nil
    ) {
        self.provider = provider
        self.fetchedAt = fetchedAt
        self.source = source
        self.status = status
        self.plan = plan
        self.accountLabel = accountLabel
        self.windows = windows
        self.spend = spend
        self.credits = credits
        self.metrics = metrics
        self.message = message
    }

    public var mostConstrainedWindow: UsageWindow? {
        windows.max { lhs, rhs in
            lhs.clampedUsedFraction < rhs.clampedUsedFraction
        }
    }

    public var remainingPercent: Int? {
        mostConstrainedWindow?.remainingPercent
    }

    public func cached(at date: Date = .now, message: String? = nil) -> Self {
        Self(
            provider: provider,
            fetchedAt: fetchedAt,
            source: .cache,
            status: .cached,
            plan: plan,
            accountLabel: accountLabel,
            windows: windows,
            spend: spend,
            credits: credits,
            metrics: metrics,
            message: message ?? self.message
        )
    }

    public static func unavailable(
        provider: ProviderID,
        status: SnapshotStatus,
        message: String,
        at date: Date = .now
    ) -> Self {
        Self(
            provider: provider,
            fetchedAt: date,
            source: .cache,
            status: status,
            message: message
        )
    }
}

public struct ProviderConfiguration: Codable, Hashable, Identifiable, Sendable {
    public enum AuthenticationMode: String, Codable, CaseIterable, Sendable {
        case automatic
        case manual
    }

    public let provider: ProviderID
    public var isEnabled: Bool
    public var authenticationMode: AuthenticationMode
    public var monthlyBudget: Decimal?

    public var id: ProviderID { provider }

    public init(
        provider: ProviderID,
        isEnabled: Bool = true,
        authenticationMode: AuthenticationMode = .automatic,
        monthlyBudget: Decimal? = nil
    ) {
        self.provider = provider
        self.isEnabled = isEnabled
        self.authenticationMode = authenticationMode
        self.monthlyBudget = monthlyBudget
    }
}
