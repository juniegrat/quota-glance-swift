import Foundation
import Testing
@testable import QuotaGlance

@Suite("Claude bridge installer")
struct ClaudeBridgeInstallerTests {
    @Test("Install is idempotent and uninstall restores the exact previous status line")
    func roundTripsExistingStatusLine() throws {
        let sandbox = try InstallerSandbox.make()
        defer { sandbox.remove() }

        let previousStatusLine: [String: Any] = [
            "type": "command",
            "command": "old-status --format compact",
            "padding": 7,
        ]
        try sandbox.writeClaudeSettings([
            "statusLine": previousStatusLine,
            "theme": "dark",
        ])
        try sandbox.seedInstalledHelper()

        let installer = sandbox.installer
        try installer.install()

        let installed = try sandbox.readClaudeSettings()
        let installedStatusLine = try #require(installed["statusLine"] as? [String: Any])
        #expect(installedStatusLine["type"] as? String == "command")
        #expect(installedStatusLine["command"] as? String == "'\(sandbox.helperURL.path)'")
        #expect(installedStatusLine["padding"] as? Int == 7)
        #expect(installed["theme"] as? String == "dark")
        #expect(installer.state == .installed)

        // A second install must not replace the backup with QuotaGlance's own command.
        try Data("redacted-status".utf8).write(to: sandbox.statusSnapshotURL)
        try installer.install()
        try installer.uninstall()

        let restored = try sandbox.readClaudeSettings()
        let restoredStatusLine = try #require(restored["statusLine"] as? [String: Any])
        #expect(restoredStatusLine["type"] as? String == previousStatusLine["type"] as? String)
        #expect(restoredStatusLine["command"] as? String == previousStatusLine["command"] as? String)
        #expect(restoredStatusLine["padding"] as? Int == previousStatusLine["padding"] as? Int)
        #expect(restored["theme"] as? String == "dark")
        #expect(!FileManager.default.fileExists(atPath: sandbox.backupURL.path))
        #expect(!FileManager.default.fileExists(atPath: sandbox.statusSnapshotURL.path))
        #expect(!FileManager.default.fileExists(atPath: sandbox.helperURL.path))
        #expect(installer.state != .installed)
    }

    @Test("Uninstall removes a status line when none existed before")
    func removesNewStatusLine() throws {
        let sandbox = try InstallerSandbox.make()
        defer { sandbox.remove() }

        try sandbox.writeClaudeSettings(["theme": "light"])
        try sandbox.seedInstalledHelper()

        try sandbox.installer.install()
        try sandbox.installer.uninstall()

        let restored = try sandbox.readClaudeSettings()
        #expect(restored["statusLine"] == nil)
        #expect(restored["theme"] as? String == "light")
    }

    @Test("Uninstall preserves a status line changed after installation")
    func preservesNewerUserStatusLine() throws {
        let sandbox = try InstallerSandbox.make()
        defer { sandbox.remove() }

        try sandbox.writeClaudeSettings([
            "statusLine": ["type": "command", "command": "original-status"],
            "theme": "dark",
        ])
        try sandbox.seedInstalledHelper()
        try sandbox.installer.install()

        let newerStatusLine: [String: Any] = [
            "type": "command",
            "command": "new-status --owned-by-user",
            "padding": 3,
        ]
        try sandbox.writeClaudeSettings([
            "statusLine": newerStatusLine,
            "theme": "light",
        ])

        try sandbox.installer.uninstall()

        let settings = try sandbox.readClaudeSettings()
        let statusLine = try #require(settings["statusLine"] as? [String: Any])
        #expect(statusLine["command"] as? String == "new-status --owned-by-user")
        #expect(statusLine["padding"] as? Int == 3)
        #expect(settings["theme"] as? String == "light")
        #expect(!FileManager.default.fileExists(atPath: sandbox.backupURL.path))
    }

    @Test("A prior command that only mentions the helper path is still backed up")
    func doesNotMisclassifyPathMention() throws {
        let sandbox = try InstallerSandbox.make()
        defer { sandbox.remove() }
        let priorCommand = "echo '\(sandbox.helperURL.path)'"

        try sandbox.writeClaudeSettings([
            "statusLine": ["type": "command", "command": priorCommand],
        ])
        try sandbox.seedInstalledHelper()

        try sandbox.installer.install()
        #expect(sandbox.installer.state == .installed)
        try sandbox.installer.uninstall()

        let settings = try sandbox.readClaudeSettings()
        let statusLine = try #require(settings["statusLine"] as? [String: Any])
        #expect(statusLine["command"] as? String == priorCommand)
        #expect(FileManager.default.fileExists(atPath: sandbox.helperURL.path))
    }

    @Test("Invalid Claude settings are reported without overwriting the file")
    func rejectsInvalidSettings() throws {
        let sandbox = try InstallerSandbox.make()
        defer { sandbox.remove() }

        try FileManager.default.createDirectory(
            at: sandbox.settingsURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        let original = Data("[\"not\", \"an\", \"object\"]".utf8)
        try original.write(to: sandbox.settingsURL)
        try sandbox.seedInstalledHelper()

        #expect(throws: ClaudeBridgeInstallerError.self) {
            try sandbox.installer.install()
        }
        #expect(try Data(contentsOf: sandbox.settingsURL) == original)
    }
}

private struct InstallerSandbox {
    let root: URL
    let home: URL
    let applicationSupport: URL

    static func make() throws -> Self {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("QuotaGlanceInstallerTests-\(UUID().uuidString)", isDirectory: true)
        let home = root.appendingPathComponent("home", isDirectory: true)
        let applicationSupport = root.appendingPathComponent("support", isDirectory: true)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        return Self(root: root, home: home, applicationSupport: applicationSupport)
    }

    var installer: ClaudeBridgeInstaller {
        ClaudeBridgeInstaller(homeDirectory: home, applicationSupport: applicationSupport)
    }

    var settingsURL: URL {
        home.appendingPathComponent(".claude/settings.json")
    }

    var helperURL: URL {
        applicationSupport.appendingPathComponent("bin/quotaglance-claude-status")
    }

    var backupURL: URL {
        applicationSupport.appendingPathComponent("claude-statusline-backup.json")
    }

    var statusSnapshotURL: URL {
        applicationSupport.appendingPathComponent("claude-status.json")
    }

    func seedInstalledHelper() throws {
        try FileManager.default.createDirectory(
            at: helperURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try Data("#!/bin/sh\nexit 0\n".utf8).write(to: helperURL)
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o755],
            ofItemAtPath: helperURL.path
        )
    }

    func writeClaudeSettings(_ object: [String: Any]) throws {
        try FileManager.default.createDirectory(
            at: settingsURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        let data = try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
        try data.write(to: settingsURL)
    }

    func readClaudeSettings() throws -> [String: Any] {
        let data = try Data(contentsOf: settingsURL)
        return try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    func remove() {
        try? FileManager.default.removeItem(at: root)
    }
}
