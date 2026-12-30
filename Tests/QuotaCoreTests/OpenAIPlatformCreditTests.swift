import Foundation
import Testing
@testable import QuotaCore

@Suite("OpenAI platform credit balance")
struct OpenAIPlatformCreditTests {
    private static let grantsJSON = """
    {
      "object": "credit_summary",
      "total_granted": 20,
      "total_used": 7.25,
      "total_available": 12.75,
      "grants": {
        "object": "list",
        "data": [
          { "object": "credit_grant", "grant_amount": 5, "expires_at": 1795000000 },
          { "object": "credit_grant", "grant_amount": 15, "expires_at": 1790000000 }
        ]
      }
    }
    """

    @Test("Reads available, granted, used, and the soonest grant expiry")
    func parsesCreditGrants() async throws {
        let summary = try await OrganizationCostFetchers.openAICreditGrants(
            apiKey: "sk-test",
            http: StubHTTPClient(body: Self.grantsJSON)
        )

        #expect(summary.available == Decimal(string: "12.75"))
        #expect(summary.granted == 20)
        #expect(summary.used == Decimal(string: "7.25"))
        #expect(summary.nextExpiry == Date(timeIntervalSince1970: 1_790_000_000))
    }

    @Test("A response without a balance is rejected rather than reported as zero")
    func rejectsUnrecognizedShape() async {
        await #expect(throws: UsageProviderError.self) {
            try await OrganizationCostFetchers.openAICreditGrants(
                apiKey: "sk-test",
                http: StubHTTPClient(body: #"{"error":{"message":"gone"}}"#)
            )
        }
    }

    /// The balance is often the only number left when Codex cannot be reached, so it has to
    /// survive that path rather than being dropped with the rest of the snapshot.
    @Test("Credit metrics are attached even when the Codex quota read fails")
    func attachesMetricsToAnUnavailableCodexSnapshot() async throws {
        // A stub that exits immediately: pointing at a missing path instead would let the resolver
        // fall through to a real codex installed on the machine running the tests.
        let stub = try FailingCodexStub.make()
        defer { stub.remove() }
        let provider = OpenAIUsageProvider(
            executableResolver: CodexExecutableResolver(
                overridePath: stub.executable.path,
                homeDirectory: stub.root
            ),
            timeoutSeconds: 1
        )

        let snapshot = await provider.fetch(
            context: ProviderContext(
                configuration: ProviderConfiguration(provider: .openAI),
                credentials: StubCredentials(values: [.openAIAPIKey: "sk-test"]),
                localCredentials: StubLocalCredentials(),
                http: StubHTTPClient(body: Self.grantsJSON),
                now: Date(timeIntervalSince1970: 1_784_350_000)
            )
        )

        #expect(snapshot.status != .live)
        let balance = snapshot.metrics.first { $0.id == "openai-platform-credit" }
        #expect(balance?.value == .money(MoneyAmount(amount: Decimal(string: "12.75")!)))
        #expect(snapshot.metrics.contains { $0.id == "openai-platform-credit-used" })
    }

}

private struct StubHTTPClient: HTTPClient {
    let body: String
    var statusCode: Int = 200

    func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let response = HTTPURLResponse(
            url: request.url!,
            statusCode: statusCode,
            httpVersion: "HTTP/1.1",
            headerFields: nil
        )!
        return (Data(body.utf8), response)
    }
}

private struct StubCredentials: CredentialProviding {
    let values: [CredentialKey: String]

    func read(_ key: CredentialKey) async throws -> String? { values[key] }
    func write(_ value: String, for key: CredentialKey) async throws {}
    func delete(_ key: CredentialKey) async throws {}
}

private struct StubLocalCredentials: LocalCredentialResolving {
    func resolve(for provider: ProviderID) async throws -> ProviderCredential? { nil }
}

private struct FailingCodexStub {
    let root: URL
    let executable: URL

    static func make() throws -> Self {
        let root = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("qg-codex-stub-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let executable = root.appendingPathComponent("codex")
        try Data("#!/bin/sh\nexit 1\n".utf8).write(to: executable)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: executable.path)
        return Self(root: root, executable: executable)
    }

    func remove() {
        try? FileManager.default.removeItem(at: root)
    }
}
