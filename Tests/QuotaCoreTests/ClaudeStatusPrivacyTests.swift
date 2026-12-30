import Foundation
import Testing
@testable import QuotaCore

@Suite("Claude status snapshot privacy")
struct ClaudeStatusPrivacyTests {
    @Test("Persisted status contains only the normalized allowlist")
    func persistsOnlyNormalizedFields() async throws {
        let fixtureURL = try #require(Bundle.module.url(forResource: "claude-status", withExtension: "json"))
        let observedAt = Date(timeIntervalSince1970: 1_784_350_000)
        let snapshot = try ClaudeStatusLineIngestor.decode(
            Data(contentsOf: fixtureURL),
            observedAt: observedAt
        )

        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("QuotaGlanceClaudePrivacy-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let fileURL = root.appendingPathComponent("claude-status.json")
        let store = ClaudeStatusSnapshotStore(fileURL: fileURL)

        try await store.save(snapshot)
        let persistedData = try Data(contentsOf: fileURL)
        let persistedText = try #require(String(data: persistedData, encoding: .utf8))
        let persistedObject = try #require(
            JSONSerialization.jsonObject(with: persistedData) as? [String: Any]
        )

        #expect(Set(persistedObject.keys) == ["fiveHour", "observedAt", "sessionCostUSD", "sevenDay"])
        #expect(!persistedText.contains("workspace"))
        #expect(!persistedText.contains("current_dir"))
        #expect(!persistedText.contains("/private/secret"))
        #expect(!persistedText.contains("transcript"))

        let reloaded = try await store.load()
        #expect(reloaded == snapshot)
    }

    @Test("Malformed input is rejected without including the payload in the error")
    func rejectsMalformedPayloadSafely() {
        let privatePayload = Data("not-json bearer-secret-value".utf8)

        do {
            _ = try ClaudeStatusLineIngestor.decode(privatePayload)
            Issue.record("Expected malformed status input to be rejected")
        } catch {
            #expect(!error.localizedDescription.contains("bearer-secret-value"))
            #expect(error.localizedDescription == "Claude Code sent an invalid status-line payload.")
        }
    }
}
