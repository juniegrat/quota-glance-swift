import Foundation
import Testing
@testable import QuotaCore

@Suite("Claude status-line bridge")
struct ClaudeStatusLineTests {
    @Test("Extracts quota while discarding workspace metadata")
    func redactsPayload() throws {
        let url = try #require(Bundle.module.url(forResource: "claude-status", withExtension: "json"))
        let observedAt = Date(timeIntervalSince1970: 1_784_350_000)
        let snapshot = try ClaudeStatusLineIngestor.decode(
            Data(contentsOf: url),
            observedAt: observedAt
        )

        #expect(snapshot.observedAt == observedAt)
        #expect(snapshot.fiveHour?.usedPercentage == 42.5)
        #expect(snapshot.fiveHour?.resetsAt == Date(timeIntervalSince1970: 1_784_394_000))
        #expect(snapshot.sevenDay?.usedPercentage == 17)
        #expect(snapshot.sessionCostUSD == Decimal(string: "1.2345"))

        let encoded = try JSONEncoder().encode(snapshot)
        let text = try #require(String(data: encoded, encoding: .utf8))
        #expect(!text.contains("secret"))
        #expect(!text.contains("transcript"))
    }
}

@Suite("Claude status bridge wiring")
struct ClaudeStatusBridgeWiringTests {
    @Test("Recognises the bridge in a statusLine command")
    func detectsWiredBridge() throws {
        let url = try write(#"""
        {"statusLine": {"type": "command", "command": "'/Users/example/Library/Application Support/QuotaGlance/bin/quotaglance-claude-status'"}}
        """#)

        #expect(ClaudeStatusBridgeWiring.isWired(settingsURL: url))
    }

    @Test("Someone else's status line is not our bridge")
    func rejectsForeignStatusLine() throws {
        let url = try write(#"{"statusLine": {"type": "command", "command": "starship prompt"}}"#)

        #expect(!ClaudeStatusBridgeWiring.isWired(settingsURL: url))
    }

    @Test("No statusLine entry, and a missing file, both read as unwired")
    func rejectsMissingConfiguration() throws {
        #expect(!ClaudeStatusBridgeWiring.isWired(settingsURL: try write(#"{"model": "opus"}"#)))
        #expect(!ClaudeStatusBridgeWiring.isWired(
            settingsURL: URL(fileURLWithPath: "/nonexistent/settings.json")
        ))
    }

    private func write(_ contents: String) throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("qg-wiring-\(UUID().uuidString).json")
        try Data(contents.utf8).write(to: url)
        return url
    }
}
