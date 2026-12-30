import Foundation
import Testing
@testable import QuotaCore

@Suite("OpenAI Codex app-server provider")
struct OpenAIProviderIntegrationTests {
    @Test("Parses account, mixed-shape limits, credits, and limit state")
    func parsesAppServerPayload() async throws {
        let sandbox = try CodexFixtureSandbox.responding()
        defer { sandbox.remove() }
        let now = Date(timeIntervalSince1970: 1_784_350_000)
        let provider = OpenAIUsageProvider(
            executableResolver: CodexExecutableResolver(
                overridePath: sandbox.executable.path,
                homeDirectory: sandbox.root
            ),
            timeoutSeconds: 2
        )

        let snapshot = await provider.fetch(context: providerContext(now: now))

        #expect(snapshot.provider == .openAI)
        #expect(snapshot.status == .live)
        #expect(snapshot.source == .officialCLI)
        #expect(snapshot.fetchedAt == now)
        #expect(snapshot.plan == "Pro")
        #expect(snapshot.accountLabel == "person@example.invalid")
        #expect(snapshot.message == "Limit reached: weekly limit.")
        #expect(snapshot.credits == CreditBalance(amount: Decimal(string: "12.50"), currencyCode: "USD"))
        #expect(snapshot.windows.map(\.id) == ["codex-300", "codex-10080", "codex-mini-60"])
        #expect(snapshot.windows.map(\.title) == ["5-hour window", "Weekly", "1-hour window · Additional"])
        #expect(snapshot.windows.map(\.usedFraction) == [0.425, 0.75, 0.25])
        #expect(snapshot.windows[0].resetsAt == Date(timeIntervalSince1970: 1_784_394_000))
        #expect(snapshot.windows[1].resetsAt == ISO8601DateFormatter().date(from: "2026-07-22T13:00:00Z"))
        #expect(snapshot.windows[2].durationSeconds == 3_600)

        let normalizedJSON = try JSONEncoder().encode(snapshot)
        let normalizedText = try #require(String(data: normalizedJSON, encoding: .utf8))
        #expect(!normalizedText.contains("fixture-bearer-secret"))
        #expect(!normalizedText.contains("must-not-survive-normalization"))
    }

    @Test("A non-responsive app server times out promptly")
    func timesOutAndReturnsErrorSnapshot() async throws {
        let sandbox = try CodexFixtureSandbox.hanging()
        defer { sandbox.remove() }
        let provider = OpenAIUsageProvider(
            executableResolver: CodexExecutableResolver(
                overridePath: sandbox.executable.path,
                homeDirectory: sandbox.root
            ),
            timeoutSeconds: 0.2
        )
        let startedAt = Date()

        let snapshot = await provider.fetch(context: providerContext(now: .now))

        #expect(Date().timeIntervalSince(startedAt) < 2)
        #expect(snapshot.status == .error)
        #expect(snapshot.message?.contains("did not respond") == true)
    }

    private func providerContext(now: Date) -> ProviderContext {
        ProviderContext(
            configuration: ProviderConfiguration(provider: .openAI),
            credentials: EmptyCredentials(),
            localCredentials: EmptyLocalCredentials(),
            http: OfflineHTTPClient(),
            now: now
        )
    }
}

private struct CodexFixtureSandbox {
    let root: URL
    let executable: URL

    static func responding() throws -> Self {
        let sandbox = try make()
        let fixtureURL = try #require(
            Bundle.module.url(forResource: "openai-app-server", withExtension: "ndjson")
        )
        let responsesURL = sandbox.root.appendingPathComponent("responses.ndjson")
        try FileManager.default.copyItem(at: fixtureURL, to: responsesURL)
        let script = """
        #!/bin/sh
        IFS= read -r _
        /usr/bin/sed -n '1p' '\(responsesURL.path)'
        IFS= read -r _
        IFS= read -r _
        IFS= read -r _
        /usr/bin/sed -n '2,$p' '\(responsesURL.path)'
        """
        try sandbox.writeExecutable(script)
        return sandbox
    }

    static func hanging() throws -> Self {
        let sandbox = try make()
        try sandbox.writeExecutable("#!/bin/sh\nwhile :; do :; done\n")
        return sandbox
    }

    private static func make() throws -> Self {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("QuotaGlanceCodexTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return Self(root: root, executable: root.appendingPathComponent("fake-codex"))
    }

    private func writeExecutable(_ contents: String) throws {
        try Data(contents.utf8).write(to: executable)
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o755],
            ofItemAtPath: executable.path
        )
    }

    func remove() {
        try? FileManager.default.removeItem(at: root)
    }
}

private struct EmptyCredentials: CredentialProviding {
    func read(_ key: CredentialKey) async throws -> String? { nil }
    func write(_ value: String, for key: CredentialKey) async throws {}
    func delete(_ key: CredentialKey) async throws {}
}

private struct EmptyLocalCredentials: LocalCredentialResolving {
    func resolve(for provider: ProviderID) async throws -> ProviderCredential? { nil }
}

private struct OfflineHTTPClient: HTTPClient {
    func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        throw URLError(.notConnectedToInternet)
    }
}
