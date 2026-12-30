import Foundation
import QuotaCore

enum ClaudeBridgeState: Equatable {
    case installed
    case available
    case helperMissing
    case error(String)

    var label: String {
        switch self {
        case .installed: "Connected"
        case .available: "Not connected"
        case .helperMissing: "Helper unavailable"
        case .error: "Needs attention"
        }
    }
}

struct ClaudeBridgeInstaller {
    private let fileManager: FileManager
    private let homeDirectory: URL
    private let applicationSupport: URL

    init(
        fileManager: FileManager = .default,
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser,
        applicationSupport: URL? = nil
    ) {
        self.fileManager = fileManager
        self.homeDirectory = homeDirectory
        self.applicationSupport = applicationSupport
            ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
                .appendingPathComponent("QuotaGlance", isDirectory: true)
    }

    var state: ClaudeBridgeState {
        guard locateBuiltHelper() != nil || fileManager.isExecutableFile(atPath: installedHelperURL.path) else {
            return .helperMissing
        }
        do {
            let settings = try loadClaudeSettings()
            guard let statusLine = settings["statusLine"] as? [String: Any],
                  let command = statusLine["command"] as? String
            else {
                return .available
            }
            return isInstalledCommand(command) ? .installed : .available
        } catch {
            return .error(error.localizedDescription)
        }
    }

    /// Replaces an already-installed helper with the one in this build.
    ///
    /// `install()` only runs when the user connects Claude Code, so on a machine that connected
    /// once, the helper copied that day stayed wired into `settings.json` forever — every later
    /// fix to the bridge shipped in the app but never reached the process Claude Code actually
    /// runs. Cheap enough to check on every launch: two stat calls, and a copy only when the
    /// bundled helper is newer or a different size.
    func refreshInstalledHelper() throws {
        guard
            case .installed = state,
            let source = locateBuiltHelper(),
            source.standardizedFileURL != installedHelperURL.standardizedFileURL
        else {
            return
        }

        let keys: Set<URLResourceKey> = [.fileSizeKey, .contentModificationDateKey]
        let bundled = try? source.resourceValues(forKeys: keys)
        let installed = try? installedHelperURL.resourceValues(forKeys: keys)
        let sameSize = bundled?.fileSize != nil && bundled?.fileSize == installed?.fileSize
        let notNewer = (bundled?.contentModificationDate ?? .distantFuture)
            <= (installed?.contentModificationDate ?? .distantPast)
        if sameSize, notNewer { return }

        if fileManager.fileExists(atPath: installedHelperURL.path) {
            try fileManager.removeItem(at: installedHelperURL)
        }
        try fileManager.copyItem(at: source, to: installedHelperURL)
        try fileManager.setAttributes([.posixPermissions: 0o755], ofItemAtPath: installedHelperURL.path)
    }

    func install() throws {
        guard let source = locateBuiltHelper() ?? (fileManager.isExecutableFile(atPath: installedHelperURL.path) ? installedHelperURL : nil) else {
            throw ClaudeBridgeInstallerError.helperNotFound
        }

        try fileManager.createDirectory(at: installedHelperURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try fileManager.setAttributes(
            [.posixPermissions: SecureLocalFileWriter.directoryPermissions],
            ofItemAtPath: installedHelperURL.deletingLastPathComponent().path
        )
        if source.standardizedFileURL != installedHelperURL.standardizedFileURL {
            if fileManager.fileExists(atPath: installedHelperURL.path) {
                try fileManager.removeItem(at: installedHelperURL)
            }
            try fileManager.copyItem(at: source, to: installedHelperURL)
        }
        try fileManager.setAttributes([.posixPermissions: 0o755], ofItemAtPath: installedHelperURL.path)

        var settings = try loadClaudeSettings()
        let existing = settings["statusLine"]
        let alreadyInstalled = (existing as? [String: Any])?["command"] as? String
        if alreadyInstalled.map(isInstalledCommand) != true {
            try saveBackup(existingStatusLine: existing)
        }

        let quoted = shellQuote(installedHelperURL.path)
        let padding = (existing as? [String: Any])?["padding"] as? Int ?? 0
        settings["statusLine"] = [
            "type": "command",
            "command": quoted,
            "padding": padding,
        ]
        try saveClaudeSettings(settings)
    }

    func uninstall() throws {
        var settings = try loadClaudeSettings()
        let currentCommand = (settings["statusLine"] as? [String: Any])?["command"] as? String
        let ownsCurrentCommand = currentCommand.map(isInstalledCommand) == true
        var resultingCommand = currentCommand

        // Do not overwrite a status-line command the user (or another tool) changed
        // after QuotaGlance was connected.
        if ownsCurrentCommand {
            let backup = try loadBackup()
            if let previous = backup?["statusLine"], !(previous is NSNull) {
                settings["statusLine"] = previous
            } else {
                settings.removeValue(forKey: "statusLine")
            }
            try saveClaudeSettings(settings)
            resultingCommand = (settings["statusLine"] as? [String: Any])?["command"] as? String
        }

        if fileManager.fileExists(atPath: backupURL.path) {
            try fileManager.removeItem(at: backupURL)
        }
        if fileManager.fileExists(atPath: statusSnapshotURL.path) {
            try fileManager.removeItem(at: statusSnapshotURL)
        }
        // Remove the copied helper when no newer user command references it. The helper bundled
        // inside QuotaGlance remains available for a future reconnect.
        if resultingCommand?.contains(installedHelperURL.path) != true,
           fileManager.fileExists(atPath: installedHelperURL.path)
        {
            try fileManager.removeItem(at: installedHelperURL)
        }
    }

    private var installedHelperURL: URL {
        applicationSupport
            .appendingPathComponent("bin", isDirectory: true)
            // Shared with the provider, which matches on this name to tell a wired bridge from an
            // unconnected one.
            .appendingPathComponent(ClaudeStatusBridgeWiring.helperName)
    }

    private var claudeSettingsURL: URL {
        homeDirectory
            .appendingPathComponent(".claude", isDirectory: true)
            .appendingPathComponent("settings.json")
    }

    private var backupURL: URL {
        applicationSupport.appendingPathComponent("claude-statusline-backup.json")
    }

    private var statusSnapshotURL: URL {
        applicationSupport.appendingPathComponent("claude-status.json")
    }

    private func locateBuiltHelper() -> URL? {
        let bundleCandidates = [
            Bundle.main.url(forAuxiliaryExecutable: "QuotaGlanceStatusBridge"),
            Bundle.main.bundleURL
                .appendingPathComponent("Contents/Helpers/QuotaGlanceStatusBridge"),
        ].compactMap { $0 }

        let executableDirectory = URL(fileURLWithPath: CommandLine.arguments[0])
            .standardizedFileURL
            .deletingLastPathComponent()
        let developmentCandidates = [
            executableDirectory.appendingPathComponent("QuotaGlanceStatusBridge"),
            executableDirectory.appendingPathComponent("../QuotaGlanceStatusBridge").standardizedFileURL,
        ]
        return (bundleCandidates + developmentCandidates).first {
            fileManager.isExecutableFile(atPath: $0.path)
        }
    }

    private func loadClaudeSettings() throws -> [String: Any] {
        guard fileManager.fileExists(atPath: claudeSettingsURL.path) else { return [:] }
        let data = try Data(contentsOf: claudeSettingsURL)
        guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw ClaudeBridgeInstallerError.invalidSettings
        }
        return object
    }

    private func saveClaudeSettings(_ settings: [String: Any]) throws {
        let data = try JSONSerialization.data(withJSONObject: settings, options: [.prettyPrinted, .sortedKeys])
        try SecureLocalFileWriter.write(data, to: claudeSettingsURL)
    }

    private func saveBackup(existingStatusLine: Any?) throws {
        let object: [String: Any] = ["statusLine": existingStatusLine ?? NSNull()]
        let data = try JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys])
        try SecureLocalFileWriter.write(data, to: backupURL)
    }

    private func loadBackup() throws -> [String: Any]? {
        guard fileManager.fileExists(atPath: backupURL.path) else { return nil }
        let data = try Data(contentsOf: backupURL)
        return try JSONSerialization.jsonObject(with: data) as? [String: Any]
    }

    private func shellQuote(_ value: String) -> String {
        "'\(value.replacingOccurrences(of: "'", with: "'\\''"))'"
    }

    private func isInstalledCommand(_ command: String) -> Bool {
        command == installedHelperURL.path || command == shellQuote(installedHelperURL.path)
    }
}

enum ClaudeBridgeInstallerError: LocalizedError {
    case helperNotFound
    case invalidSettings

    var errorDescription: String? {
        switch self {
        case .helperNotFound:
            "The Claude status helper is missing from this build."
        case .invalidSettings:
            "Claude’s settings.json is not a JSON object."
        }
    }
}
