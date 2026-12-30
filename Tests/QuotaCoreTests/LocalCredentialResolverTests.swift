import Foundation
import Testing
@testable import QuotaCore

@Suite("Local credential boundaries")
struct LocalCredentialResolverTests {
    @Test("The Codex OAuth store is never copied")
    func ignoresUnsupportedOAuthStores() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("QuotaGlanceCredentialBoundary-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(
            at: root.appendingPathComponent(".codex", isDirectory: true),
            withIntermediateDirectories: true
        )
        try FileManager.default.createDirectory(
            at: root.appendingPathComponent(".claude", isDirectory: true),
            withIntermediateDirectories: true
        )
        try Data(#"{"access_token":"must-not-be-read"}"#.utf8).write(
            to: root.appendingPathComponent(".codex/auth.json")
        )
        let resolver = LocalCredentialResolver(homeDirectory: root, environment: [:])

        #expect(try await resolver.resolve(for: .openAI) == nil)
    }

    /// Reading this file is gated on an explicit opt-in in Settings; the resolver is the
    /// mechanism, and `AnthropicUsageProvider` is what refuses to call it until the user agrees.
    @Test("Claude Code's session is read only when asked for, and its refresh token is left alone")
    func readsClaudeCodeSessionWhenRequested() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("QuotaGlanceClaudeSession-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(
            at: root.appendingPathComponent(".claude", isDirectory: true),
            withIntermediateDirectories: true
        )
        try Data(#"""
        {"claudeAiOauth":{"accessToken":"oat-123","refreshToken":"must-not-be-read","expiresAt":1790000000000,"subscriptionType":"max"}}
        """#.utf8).write(to: root.appendingPathComponent(".claude/.credentials.json"))
        let resolver = LocalCredentialResolver(homeDirectory: root, environment: [:])

        let credential = try #require(try await resolver.resolve(for: .anthropic))

        #expect(credential.accessToken == "oat-123")
        #expect(credential.expiresAt == Date(timeIntervalSince1970: 1_790_000_000))
        #expect(credential.metadata["subscription_type"] == "max")
        #expect(!credential.metadata.values.contains("must-not-be-read"))
    }

    @Test("A credentials file without an access token is reported rather than silently skipped")
    func rejectsMalformedClaudeCodeSession() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("QuotaGlanceClaudeSessionBad-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(
            at: root.appendingPathComponent(".claude", isDirectory: true),
            withIntermediateDirectories: true
        )
        try Data(#"{"claudeAiOauth":{"refreshToken":"only-a-refresh-token"}}"#.utf8).write(
            to: root.appendingPathComponent(".claude/.credentials.json")
        )
        let resolver = LocalCredentialResolver(homeDirectory: root, environment: [:])

        await #expect(throws: LocalCredentialError.self) {
            try await resolver.resolve(for: .anthropic)
        }
    }
}
