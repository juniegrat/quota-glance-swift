import Darwin
import Foundation
import Testing

@Suite("Claude status bridge process safety", .serialized)
struct ClaudeStatusBridgeProcessTests {
    @Test("A hanging prior status command cannot block the bridge")
    func boundsHangingPriorCommand() throws {
        let sandbox = try BridgeProcessSandbox.make(
            previousCommand: "while :; do :; done"
        )
        defer { sandbox.remove() }

        let startedAt = Date()
        let result = try sandbox.run(input: try fixture())

        #expect(Date().timeIntervalSince(startedAt) < 3)
        #expect(result.terminationStatus == 0)
        #expect(result.standardOutput.contains("Claude"))
        #expect(result.standardOutput.contains("5h 57% left"))
        #expect(result.standardError.isEmpty)
    }

    @Test("Prior status output is drained without exceeding the capture cap")
    func capsNoisyPriorCommand() throws {
        let sandbox = try BridgeProcessSandbox.make(
            previousCommand: "/usr/bin/yes x | /usr/bin/head -c 100000"
        )
        defer { sandbox.remove() }

        let result = try sandbox.run(input: try fixture())

        #expect(result.terminationStatus == 0)
        #expect(result.standardOutput.contains("Claude"))
        #expect(result.standardOutput.utf8.count <= 8_300)
        #expect(result.standardError.isEmpty)
    }

    @Test("Background grandchildren are killed with the isolated command group")
    func reapsBackgroundGrandchildren() throws {
        let sandbox = try BridgeProcessSandbox.make(previousCommand: nil)
        let childPIDURL = sandbox.root.appendingPathComponent("background-child.pid")
        var childPID: pid_t?
        defer {
            if let childPID, BridgeProcessSandbox.processIsAlive(childPID) {
                _ = Darwin.kill(childPID, SIGKILL)
            }
            sandbox.remove()
        }
        try sandbox.writePreviousCommand(
            "/bin/sh -c 'trap \"\" TERM HUP; while :; do /bin/sleep 1; done' "
                + "& echo $! > '\(childPIDURL.path)'; echo prior"
        )

        let result = try sandbox.run(input: try fixture())
        let pidText = try String(contentsOf: childPIDURL, encoding: .utf8)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard let parsedPID = Int32(pidText) else {
            Issue.record("The chained command did not write a valid child PID")
            return
        }
        childPID = parsedPID

        for _ in 0..<100 where BridgeProcessSandbox.processIsAlive(childPID!) {
            usleep(10_000)
        }
        #expect(result.terminationStatus == 0)
        #expect(!BridgeProcessSandbox.processIsAlive(childPID!))
    }

    @Test("Oversized bridge input is rejected with a generic error")
    func rejectsOversizedInput() throws {
        let sandbox = try BridgeProcessSandbox.make(previousCommand: nil)
        defer { sandbox.remove() }
        let privateMarker = "fixture-private-token"
        var input = Data(repeating: 0x20, count: 1_048_577)
        input.replaceSubrange(0..<privateMarker.utf8.count, with: privateMarker.utf8)

        let result = try sandbox.run(input: input)

        #expect(result.terminationStatus == 0)
        #expect(result.standardOutput.isEmpty)
        #expect(result.standardError == "QuotaGlance: invalid Claude status payload")
        #expect(!result.standardError.contains(privateMarker))
        #expect(!FileManager.default.fileExists(atPath: sandbox.snapshotURL.path))
    }

    private func fixture() throws -> Data {
        let url = try #require(Bundle.module.url(forResource: "claude-status", withExtension: "json"))
        return try Data(contentsOf: url)
    }
}

private struct BridgeProcessResult {
    let terminationStatus: Int32
    let standardOutput: String
    let standardError: String
}

private struct BridgeProcessSandbox {
    let root: URL
    let helperURL: URL

    static func make(previousCommand: String?) throws -> Self {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("QuotaGlanceBridgeProcessTests-\(UUID().uuidString)", isDirectory: true)
        let helperURL = try locateHelper()
        let sandbox = Self(root: root, helperURL: helperURL)
        if let previousCommand { try sandbox.writePreviousCommand(previousCommand) }
        return sandbox
    }

    var applicationSupportURL: URL {
        root
            .appendingPathComponent("Library/Application Support", isDirectory: true)
            .appendingPathComponent("QuotaGlance", isDirectory: true)
    }

    var snapshotURL: URL {
        applicationSupportURL.appendingPathComponent("claude-status.json")
    }

    func writePreviousCommand(_ command: String) throws {
        let backupURL = applicationSupportURL
            .appendingPathComponent("claude-statusline-backup.json")
        try FileManager.default.createDirectory(
            at: backupURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        let backup: [String: Any] = [
            "statusLine": [
                "type": "command",
                "command": command,
            ],
        ]
        let data = try JSONSerialization.data(withJSONObject: backup, options: [.sortedKeys])
        try data.write(to: backupURL)
    }

    func run(input: Data) throws -> BridgeProcessResult {
        let process = Process()
        let standardInput = Pipe()
        let standardOutput = Pipe()
        let standardError = Pipe()
        process.executableURL = helperURL
        process.standardInput = standardInput
        process.standardOutput = standardOutput
        process.standardError = standardError
        var environment = ProcessInfo.processInfo.environment
        environment["HOME"] = root.path
        environment["CFFIXED_USER_HOME"] = root.path
        environment.removeValue(forKey: "QUOTAGLANCE_STATUS_CHAIN_ACTIVE")
        process.environment = environment

        try process.run()
        try standardInput.fileHandleForWriting.write(contentsOf: input)
        try standardInput.fileHandleForWriting.close()

        let deadline = Date().addingTimeInterval(5)
        while process.isRunning, deadline.timeIntervalSinceNow > 0 {
            usleep(10_000)
        }
        if process.isRunning {
            process.terminate()
            process.waitUntilExit()
            Issue.record("The Claude status bridge exceeded the test's 5-second safety deadline")
        }

        let outputData = standardOutput.fileHandleForReading.readDataToEndOfFile()
        let errorData = standardError.fileHandleForReading.readDataToEndOfFile()
        return BridgeProcessResult(
            terminationStatus: process.terminationStatus,
            standardOutput: String(data: outputData, encoding: .utf8)?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? "",
            standardError: String(data: errorData, encoding: .utf8)?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        )
    }

    func remove() {
        try? FileManager.default.removeItem(at: root)
    }

    static func processIsAlive(_ processID: pid_t) -> Bool {
        var info = proc_bsdinfo()
        let expectedSize = MemoryLayout<proc_bsdinfo>.size
        let actualSize = withUnsafeMutablePointer(to: &info) { pointer in
            proc_pidinfo(
                processID,
                PROC_PIDTBSDINFO,
                0,
                pointer,
                Int32(expectedSize)
            )
        }
        guard actualSize == Int32(expectedSize) else { return false }
        return info.pbi_status != UInt32(SZOMB)
    }

    private static func locateHelper() throws -> URL {
        var directory = URL(fileURLWithPath: CommandLine.arguments[0])
            .standardizedFileURL
            .deletingLastPathComponent()
        for _ in 0..<8 {
            let candidate = directory.appendingPathComponent("QuotaGlanceStatusBridge")
            if FileManager.default.isExecutableFile(atPath: candidate.path) {
                return candidate
            }
            directory.deleteLastPathComponent()
        }

        let developmentCandidate = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
            .appendingPathComponent(".build/debug/QuotaGlanceStatusBridge")
        return try #require(
            FileManager.default.isExecutableFile(atPath: developmentCandidate.path)
                ? developmentCandidate
                : nil
        )
    }
}
