import Darwin
import Foundation
import QuotaCore

@main
struct ClaudeStatusBridge {
    static func main() throws {
        if CommandLine.arguments.count == 3,
           CommandLine.arguments[1] == ChainedCommandRunner.invocationArgument
        {
            ChainedCommandRunner.run(command: CommandLine.arguments[2])
        }

        guard let inputData = try? StandardInput.read(maxBytes: 1_048_576) else {
            FileHandle.standardError.write(Data("QuotaGlance: invalid Claude status payload\n".utf8))
            return
        }
        guard !inputData.isEmpty else { return }

        let decoded: ClaudeStatusLineSnapshot
        do {
            decoded = try ClaudeStatusLineIngestor.decode(inputData)
        } catch {
            FileHandle.standardError.write(Data("QuotaGlance: invalid Claude status payload\n".utf8))
            return
        }

        let snapshot = ClaudeStatusWriter.merging(decoded)
        try ClaudeStatusWriter.save(snapshot)
        let quotaSummary = StatusSummary.make(from: snapshot)
        if let existing = ExistingStatusLine.run(inputData: inputData), !existing.isEmpty {
            print("\(existing) · \(quotaSummary)")
        } else {
            print(quotaSummary)
        }
    }
}

private enum StandardInput {
    static func read(maxBytes: Int) throws -> Data {
        var data = Data()
        while data.count <= maxBytes {
            let remaining = maxBytes + 1 - data.count
            guard let chunk = try FileHandle.standardInput.read(upToCount: min(64 * 1_024, remaining)),
                  !chunk.isEmpty
            else {
                break
            }
            data.append(chunk)
        }
        guard data.count <= maxBytes else {
            throw StatusBridgeIOError.inputTooLarge
        }
        return data
    }
}

private enum ExistingStatusLine {
    private static let chainedCommandTimeout: TimeInterval = 1.5
    private static let maximumCapturedOutput = 8_192
    private static let recursionMarker = "QUOTAGLANCE_STATUS_CHAIN_ACTIVE"

    static func run(inputData: Data) -> String? {
        guard ProcessInfo.processInfo.environment[recursionMarker] != "1" else { return nil }
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let backupURL = base
            .appendingPathComponent("QuotaGlance", isDirectory: true)
            .appendingPathComponent("claude-statusline-backup.json")
        guard
            let data = try? Data(contentsOf: backupURL),
            let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
            let statusLine = root["statusLine"] as? [String: Any],
            let command = statusLine["command"] as? String,
            !command.isEmpty,
            !command.localizedCaseInsensitiveContains("quotaglance-claude-status")
        else {
            return nil
        }

        let process = Process()
        let input = Pipe()
        let output = Pipe()
        let readiness = Pipe()
        process.executableURL = URL(fileURLWithPath: CommandLine.arguments[0]).standardizedFileURL
        process.arguments = [ChainedCommandRunner.invocationArgument, command]
        process.standardInput = input
        process.standardOutput = output
        process.standardError = readiness
        var environment = ProcessInfo.processInfo.environment
        environment[recursionMarker] = "1"
        process.environment = environment

        do {
            try process.run()
            try? readiness.fileHandleForWriting.close()
            guard waitForIsolatedProcessGroup(
                process: process,
                readiness: readiness.fileHandleForReading
            ) else {
                stopAndReap(process, isolatedGroupID: nil)
                return nil
            }
            try? readiness.fileHandleForReading.close()
            let value = runBounded(
                process: process,
                inputData: inputData,
                input: input.fileHandleForWriting,
                output: output.fileHandleForReading,
                isolatedGroupID: process.processIdentifier
            )
            guard process.terminationStatus == 0 else { return nil }
            return String(data: value, encoding: .utf8)?
                .trimmingCharacters(in: .whitespacesAndNewlines)
        } catch {
            return nil
        }
    }

    private static func runBounded(
        process: Process,
        inputData: Data,
        input: FileHandle,
        output: FileHandle,
        isolatedGroupID: pid_t
    ) -> Data {
        let inputDescriptor = input.fileDescriptor
        let outputDescriptor = output.fileDescriptor
        setNonBlocking(inputDescriptor)
        setNonBlocking(outputDescriptor)
        _ = fcntl(inputDescriptor, F_SETNOSIGPIPE, 1)

        var inputOffset = 0
        var inputIsOpen = true
        var captured = Data()
        let deadline = Date().addingTimeInterval(chainedCommandTimeout)

        defer {
            if inputIsOpen { try? input.close() }
            stopAndReap(process, isolatedGroupID: isolatedGroupID)
            try? output.close()
        }

        while deadline.timeIntervalSinceNow > 0 {
            if !process.isRunning {
                drainOutput(from: outputDescriptor, into: &captured)
                process.waitUntilExit()
                return captured
            }

            var descriptors = [
                pollfd(
                    fd: inputDescriptor,
                    events: inputIsOpen ? Int16(POLLOUT | POLLHUP | POLLERR) : 0,
                    revents: 0
                ),
                pollfd(fd: outputDescriptor, events: Int16(POLLIN | POLLHUP | POLLERR), revents: 0),
            ]
            let waitMilliseconds = Int32(
                min(max(1, deadline.timeIntervalSinceNow * 1_000), 50).rounded(.up)
            )
            let result = descriptors.withUnsafeMutableBufferPointer { buffer in
                Darwin.poll(buffer.baseAddress, nfds_t(buffer.count), waitMilliseconds)
            }
            if result < 0 {
                if errno == EINTR { continue }
                return captured
            }

            if inputIsOpen, descriptors[0].revents & Int16(POLLOUT) != 0 {
                let remaining = inputData.count - inputOffset
                if remaining > 0 {
                    let writeCount = min(remaining, 16 * 1_024)
                    let written = inputData.withUnsafeBytes { bytes in
                        Darwin.write(
                            inputDescriptor,
                            bytes.baseAddress?.advanced(by: inputOffset),
                            writeCount
                        )
                    }
                    if written > 0 {
                        inputOffset += written
                    } else if written < 0, errno != EINTR, errno != EAGAIN, errno != EWOULDBLOCK {
                        try? input.close()
                        inputIsOpen = false
                    }
                }
                if inputOffset >= inputData.count, inputIsOpen {
                    try? input.close()
                    inputIsOpen = false
                }
            }

            if inputIsOpen,
               descriptors[0].revents & Int16(POLLHUP | POLLERR | POLLNVAL) != 0
            {
                try? input.close()
                inputIsOpen = false
            }

            if descriptors[1].revents & Int16(POLLIN) != 0 {
                drainOutput(from: outputDescriptor, into: &captured)
            }
            if descriptors[1].revents & Int16(POLLHUP | POLLERR | POLLNVAL) != 0 {
                drainOutput(from: outputDescriptor, into: &captured)
            }
        }

        return captured
    }

    private static func drainOutput(from descriptor: Int32, into captured: inout Data) {
        var buffer = [UInt8](repeating: 0, count: 8 * 1_024)
        var readBudget = 64 * 1_024

        while readBudget > 0 {
            let requested = min(buffer.count, readBudget)
            let count = buffer.withUnsafeMutableBytes { bytes in
                Darwin.read(descriptor, bytes.baseAddress, requested)
            }
            if count > 0 {
                let available = max(0, maximumCapturedOutput - captured.count)
                if available > 0 {
                    captured.append(contentsOf: buffer.prefix(min(count, available)))
                }
                readBudget -= count
                continue
            }
            if count < 0, errno == EINTR { continue }
            break
        }
    }

    private static func setNonBlocking(_ descriptor: Int32) {
        let flags = fcntl(descriptor, F_GETFL)
        if flags >= 0 {
            _ = fcntl(descriptor, F_SETFL, flags | O_NONBLOCK)
        }
    }

    private static func waitForIsolatedProcessGroup(
        process: Process,
        readiness: FileHandle
    ) -> Bool {
        let descriptor = readiness.fileDescriptor
        var pollDescriptor = pollfd(
            fd: descriptor,
            events: Int16(POLLIN | POLLHUP | POLLERR),
            revents: 0
        )
        let pollResult = Darwin.poll(&pollDescriptor, 1, 1_000)
        guard pollResult > 0, pollDescriptor.revents & Int16(POLLIN) != 0 else {
            return false
        }

        var marker: UInt8 = 0
        guard Darwin.read(descriptor, &marker, 1) == 1,
              marker == ChainedCommandRunner.readinessMarker,
              getpgid(process.processIdentifier) == process.processIdentifier
        else {
            return false
        }
        return true
    }

    private static func stopAndReap(_ process: Process, isolatedGroupID: pid_t?) {
        if let isolatedGroupID {
            if processGroupExists(isolatedGroupID) {
                _ = Darwin.kill(-isolatedGroupID, SIGTERM)
                for _ in 0..<20 where processGroupExists(isolatedGroupID) {
                    usleep(10_000)
                }
                if processGroupExists(isolatedGroupID) {
                    _ = Darwin.kill(-isolatedGroupID, SIGKILL)
                }
            }
        } else if process.isRunning {
            process.terminate()
            for _ in 0..<20 where process.isRunning {
                usleep(10_000)
            }
            if process.isRunning {
                _ = Darwin.kill(process.processIdentifier, SIGKILL)
            }
        }
        process.waitUntilExit()
    }

    private static func processGroupExists(_ groupID: pid_t) -> Bool {
        if Darwin.kill(-groupID, 0) == 0 { return true }
        return errno == EPERM
    }
}

private enum ChainedCommandRunner {
    static let invocationArgument = "--run-chained-status-command"
    static let readinessMarker: UInt8 = 0x51

    static func run(command: String) -> Never {
        guard setpgid(0, 0) == 0 else {
            Darwin._exit(126)
        }

        var marker = readinessMarker
        guard Darwin.write(STDERR_FILENO, &marker, 1) == 1 else {
            Darwin._exit(126)
        }

        var fileActions: posix_spawn_file_actions_t? = nil
        var attributes: posix_spawnattr_t? = nil
        guard posix_spawn_file_actions_init(&fileActions) == 0,
              posix_spawnattr_init(&attributes) == 0
        else {
            Darwin._exit(127)
        }
        defer {
            posix_spawn_file_actions_destroy(&fileActions)
            posix_spawnattr_destroy(&attributes)
        }

        let configured = "/dev/null".withCString { nullDevice in
            posix_spawn_file_actions_addopen(
                &fileActions,
                STDERR_FILENO,
                nullDevice,
                O_WRONLY,
                0
            ) == 0
        }
            && posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_SETPGROUP)) == 0
            && posix_spawnattr_setpgroup(&attributes, getpgrp()) == 0
        guard configured else {
            Darwin._exit(127)
        }

        let shellPath = strdup("/bin/zsh")
        let argumentZero = strdup("zsh")
        let loginCommand = strdup("-lc")
        let commandArgument = strdup(command)
        guard let shellPath, let argumentZero, let loginCommand, let commandArgument else {
            Darwin._exit(127)
        }
        defer {
            free(shellPath)
            free(argumentZero)
            free(loginCommand)
            free(commandArgument)
        }

        let arguments: [UnsafeMutablePointer<CChar>?] = [
            argumentZero,
            loginCommand,
            commandArgument,
            nil,
        ]
        var shellPID: pid_t = 0
        let spawnResult = arguments.withUnsafeBufferPointer { buffer in
            posix_spawn(
                &shellPID,
                shellPath,
                &fileActions,
                &attributes,
                buffer.baseAddress,
                environ
            )
        }
        guard spawnResult == 0 else {
            Darwin._exit(127)
        }

        var status: Int32 = 0
        var waitResult: pid_t
        repeat {
            waitResult = waitpid(shellPID, &status, 0)
        } while waitResult < 0 && errno == EINTR
        guard waitResult == shellPID else {
            Darwin._exit(127)
        }

        let terminationSignal = status & 0x7F
        if terminationSignal == 0 {
            Darwin._exit((status >> 8) & 0xFF)
        }
        Darwin._exit(128 + terminationSignal)
    }
}

private enum StatusBridgeIOError: Error {
    case inputTooLarge
}

private enum ClaudeStatusWriter {
    /// Claude Code documents `rate_limits` as "only present for subscribers after first API
    /// response", so every session's opening status-line renders carry no limits at all. Saving
    /// those payloads verbatim erased the last good reading, and the card then sat on "Claude Code
    /// has not emitted quota data yet" until a later render happened to repopulate it.
    ///
    /// Carry the previous limits forward, together with the time they were actually observed, so
    /// the provider's staleness check still reports honestly on them. Only cost, which every
    /// payload carries, is taken from the new one.
    static func merging(_ snapshot: ClaudeStatusLineSnapshot) -> ClaudeStatusLineSnapshot {
        guard
            snapshot.fiveHour == nil,
            snapshot.sevenDay == nil,
            let previous = loadExisting(),
            previous.fiveHour != nil || previous.sevenDay != nil
        else {
            return snapshot
        }

        return ClaudeStatusLineSnapshot(
            observedAt: previous.observedAt,
            fiveHour: previous.fiveHour,
            sevenDay: previous.sevenDay,
            sessionCostUSD: snapshot.sessionCostUSD ?? previous.sessionCostUSD
        )
    }

    static func save(_ snapshot: ClaudeStatusLineSnapshot) throws {
        let url = ClaudeStatusSnapshotStore.defaultFileURL()
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        try SecureLocalFileWriter.write(encoder.encode(snapshot), to: url)
    }

    private static func loadExisting() -> ClaudeStatusLineSnapshot? {
        guard let data = try? Data(contentsOf: ClaudeStatusSnapshotStore.defaultFileURL()) else {
            return nil
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try? decoder.decode(ClaudeStatusLineSnapshot.self, from: data)
    }
}

private enum StatusSummary {
    static func make(from snapshot: ClaudeStatusLineSnapshot) -> String {
        var parts = ["Claude"]
        if let limit = snapshot.fiveHour {
            parts.append("5h \(remaining(limit.usedPercentage))% left")
        }
        if let limit = snapshot.sevenDay {
            parts.append("7d \(remaining(limit.usedPercentage))% left")
        }
        return parts.joined(separator: " · ")
    }

    private static func remaining(_ used: Double) -> Int {
        max(0, 100 - Int(min(max(used, 0), 100).rounded()))
    }
}
