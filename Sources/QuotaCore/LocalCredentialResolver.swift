import Foundation

public struct ProviderCredential: Sendable {
    public let accessToken: String
    public let accountID: String?
    public let expiresAt: Date?
    public let metadata: [String: String]

    public init(
        accessToken: String,
        accountID: String? = nil,
        expiresAt: Date? = nil,
        metadata: [String: String] = [:]
    ) {
        self.accessToken = accessToken
        self.accountID = accountID
        self.expiresAt = expiresAt
        self.metadata = metadata
    }

    public func isExpired(relativeTo date: Date, tolerance: TimeInterval = 60) -> Bool {
        guard let expiresAt else { return false }
        return expiresAt <= date.addingTimeInterval(tolerance)
    }
}

public protocol LocalCredentialResolving: Sendable {
    func resolve(for provider: ProviderID) async throws -> ProviderCredential?
}

public actor LocalCredentialResolver: LocalCredentialResolving {
    private let homeDirectory: URL
    private let environment: [String: String]

    public init(
        homeDirectory: URL = .userHomeDirectory,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) {
        self.homeDirectory = homeDirectory
        self.environment = environment
    }

    public func resolve(for provider: ProviderID) throws -> ProviderCredential? {
        switch provider {
        case .openAI:
            // Codex exposes a supported local integration (its app-server), so there is no need to
            // copy an OAuth bearer out of another app's credential store.
            nil
        case .anthropic:
            try resolveClaudeCode()
        case .openRouter, .deepSeek, .vercelAIGateway, .elevenLabs, .stripe, .twilio, .brightData, .xai:
            // Balance-only providers authenticate with a key the user pastes into Settings, so
            // there is no local session to discover.
            nil
        case .kimi:
            try resolveKimi()
        case .hermes:
            try resolveHermes()
        }
    }

    /// Reads the Nous Portal bearer that the Hermes agent already holds.
    ///
    /// Same rationale as Kimi: Nous documents no API-key auth for `/api/oauth/account`, so this
    /// OAuth token is the only supported credential for the endpoint. The refresh token beside it
    /// is deliberately left alone — QuotaGlance never renews or rewrites the session it reads.
    private func resolveHermes() throws -> ProviderCredential? {
        let configuredHome = environment["HERMES_HOME"].map(URL.init(fileURLWithPath:))
        let base = configuredHome ?? homeDirectory.appendingPathComponent(".hermes", isDirectory: true)
        let url = base.appendingPathComponent("auth.json")

        guard let root = try readJSONIfPresent(at: url) else { return nil }
        guard let nous = root.value(at: ["providers", "nous"]) else { return nil }
        guard let token = nous.string(at: ["access_token"]), !token.isEmpty else {
            throw LocalCredentialError.malformed(provider: .hermes, file: url.path)
        }

        // Hermes writes `expires_at` as an ISO-8601 string; the JWT's own claim is the fallback.
        let expiresAt = FlexibleDateParser.date(from: nous.value(at: ["expires_at"]))
            ?? JWTClaims.decode(token: token)?.expiresAt

        // The portal moves between deployments, and the environment overrides win the same way
        // they do inside Hermes itself.
        let portal = environment["HERMES_PORTAL_BASE_URL"]
            ?? environment["NOUS_PORTAL_BASE_URL"]
            ?? nous.string(at: ["portal_base_url"])

        return ProviderCredential(
            accessToken: token,
            expiresAt: expiresAt,
            metadata: portal.map { ["portal_base_url": $0] } ?? [:]
        )
    }

    /// Reads the Claude.ai OAuth bearer that Claude Code already holds.
    ///
    /// The status-line bridge only fires where Claude Code renders a status line — a terminal
    /// session — so a machine driven entirely by the desktop app never produces one. This token is
    /// the only local source of subscription quota that does not depend on that. As with Hermes,
    /// the refresh token beside it is deliberately left alone: QuotaGlance reads the session
    /// Claude Code owns and never renews or rewrites it.
    private func resolveClaudeCode() throws -> ProviderCredential? {
        let configuredHome = environment["CLAUDE_CONFIG_DIR"].map(URL.init(fileURLWithPath:))
        let base = configuredHome ?? homeDirectory.appendingPathComponent(".claude", isDirectory: true)
        let url = base.appendingPathComponent(".credentials.json")

        guard let root = try readJSONIfPresent(at: url) else { return nil }
        guard let oauth = root.value(at: ["claudeAiOauth"]) else { return nil }
        guard let token = oauth.string(at: ["accessToken"]), !token.isEmpty else {
            throw LocalCredentialError.malformed(provider: .anthropic, file: url.path)
        }

        // Claude Code writes `expiresAt` in epoch milliseconds.
        let expiresAt = oauth.double(at: ["expiresAt"]).map {
            Date(timeIntervalSince1970: $0 > 10_000_000_000 ? $0 / 1_000 : $0)
        }

        return ProviderCredential(
            accessToken: token,
            expiresAt: expiresAt,
            metadata: oauth.string(at: ["subscriptionType"]).map { ["subscription_type": $0] } ?? [:]
        )
    }

    private func resolveKimi() throws -> ProviderCredential? {
        let configuredHome = environment["KIMI_CODE_HOME"].map(URL.init(fileURLWithPath:))
        let base = configuredHome ?? homeDirectory.appendingPathComponent(".kimi-code", isDirectory: true)
        let candidates = [
            base.appendingPathComponent("credentials/kimi-code.json"),
            base.appendingPathComponent("credentials.json"),
            base.appendingPathComponent("auth.json"),
        ]

        guard let pair = try candidates.lazy.compactMap({ url -> (URL, JSONValue)? in
            guard let value = try readJSONIfPresent(at: url) else { return nil }
            return (url, value)
        }).first else {
            return nil
        }

        let (url, root) = pair
        guard let token = root.firstString(at: [
            ["access_token"],
            ["accessToken"],
            ["token"],
            ["credentials", "access_token"],
            ["oauth", "access_token"],
        ]) else {
            throw LocalCredentialError.malformed(provider: .kimi, file: url.path)
        }

        let expiresAt: Date?
        if let seconds = root.firstDouble(at: [
            ["expires_at"],
            ["expiresAt"],
            ["credentials", "expires_at"],
        ]) {
            expiresAt = Date(timeIntervalSince1970: seconds > 10_000_000_000 ? seconds / 1000 : seconds)
        } else {
            expiresAt = JWTClaims.decode(token: token)?.expiresAt
        }

        return ProviderCredential(
            accessToken: token,
            accountID: root.firstString(at: [["account_id"], ["user", "id"]]),
            expiresAt: expiresAt
        )
    }

    private func readJSONIfPresent(at url: URL) throws -> JSONValue? {
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        do {
            let data = try Data(contentsOf: url, options: [.mappedIfSafe])
            return try JSONDecoder().decode(JSONValue.self, from: data)
        } catch {
            throw LocalCredentialError.unreadable(file: url.path, reason: error.localizedDescription)
        }
    }

}

public enum LocalCredentialError: LocalizedError, Sendable, Equatable {
    case malformed(provider: ProviderID, file: String)
    case unreadable(file: String, reason: String)

    public var errorDescription: String? {
        switch self {
        case let .malformed(provider, file):
            "\(provider.displayName) credentials in \(file) are incomplete. Sign in with the provider CLI again."
        case let .unreadable(file, reason):
            "Could not read credentials from \(file): \(reason)"
        }
    }
}

private struct JWTClaims: Decodable {
    let exp: Double?

    var expiresAt: Date? {
        exp.map(Date.init(timeIntervalSince1970:))
    }

    static func decode(token: String) -> Self? {
        let parts = token.split(separator: ".")
        guard parts.count >= 2 else { return nil }
        var base64 = String(parts[1])
            .replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        let remainder = base64.count % 4
        if remainder != 0 {
            base64 += String(repeating: "=", count: 4 - remainder)
        }
        guard let data = Data(base64Encoded: base64) else { return nil }
        return try? JSONDecoder().decode(Self.self, from: data)
    }
}
