import Foundation

enum CommandError: LocalizedError {
    case executableMissing(String)
    case launchFailed(String)
    case timedOut(String, Duration)

    var errorDescription: String? {
        switch self {
        case .executableMissing(let name):
            return "未找到 \(name)"
        case .launchFailed(let message):
            return "命令启动失败：\(message)"
        case .timedOut(let executable, let duration):
            let seconds = Int(duration.components.seconds)
            return "命令执行超时（\(seconds) 秒）：\(URL(fileURLWithPath: executable).lastPathComponent)"
        }
    }
}

struct ToolLocator: Sendable {
    private let searchDirectories = [
        "/opt/homebrew/bin", "/usr/local/bin", "/usr/bin", "/bin",
    ]

    func locate(_ name: String) -> String? {
        let fm = FileManager.default

        if let resourceURL = Bundle.main.resourceURL {
            let bundled = resourceURL
                .appendingPathComponent("Tools/bin", isDirectory: true)
                .appendingPathComponent(name).path
            if fm.isExecutableFile(atPath: bundled) { return bundled }
        }

        var directories = searchDirectories
        if let pathEnv = ProcessInfo.processInfo.environment["PATH"] {
            for dir in pathEnv.split(separator: ":").map(String.init) where !dir.isEmpty {
                if !directories.contains(dir) {
                    directories.append(dir)
                }
            }
        }

        for dir in directories {
            let candidate = URL(fileURLWithPath: dir, isDirectory: true)
                .appendingPathComponent(name).path
            if fm.isExecutableFile(atPath: candidate) { return candidate }
        }

        if name == "hdc" {
            for candidate in hdcFallbackCandidates(fileManager: fm) {
                if fm.isExecutableFile(atPath: candidate) { return candidate }
            }
        }

        return nil
    }

    private func hdcFallbackCandidates(fileManager fm: FileManager) -> [String] {
        var candidates: [String] = []
        let env = ProcessInfo.processInfo.environment

        for key in ["HDC_HOME", "OHOS_SDK_HOME", "DEVECO_SDK_HOME"] {
            if let root = env[key], !root.isEmpty {
                let base = URL(fileURLWithPath: root, isDirectory: true)
                candidates.append(base.appendingPathComponent("hdc").path)
                candidates.append(base.appendingPathComponent("toolchains/hdc").path)
                candidates.append(base.appendingPathComponent("openharmony/toolchains/hdc").path)
            }
        }

        candidates.append("/Applications/DevEco-Studio.app/Contents/sdk/default/openharmony/toolchains/hdc")
        candidates.append("/Applications/DevEco-Studio.app/Contents/sdk/default/hms/toolchains/hdc")

        let home = fm.homeDirectoryForCurrentUser
        let sdkRoots = [
            home.appendingPathComponent("Library/OpenHarmony/Sdk", isDirectory: true),
            home.appendingPathComponent("Library/Huawei/Sdk/openharmony", isDirectory: true),
            home.appendingPathComponent("Library/Huawei/Sdk", isDirectory: true),
        ]

        for root in sdkRoots {
            candidates.append(root.appendingPathComponent("toolchains/hdc").path)
            if let entries = try? fm.contentsOfDirectory(
                at: root,
                includingPropertiesForKeys: [.isDirectoryKey],
                options: [.skipsHiddenFiles]
            ) {
                let sorted = entries.sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedDescending }
                for entry in sorted {
                    candidates.append(entry.appendingPathComponent("toolchains/hdc").path)
                    candidates.append(entry.appendingPathComponent("openharmony/toolchains/hdc").path)
                }
            }
        }

        return candidates
    }
}

private final class LockedBox<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Value

    init(_ value: Value) {
        self.value = value
    }

    func withLock<R>(_ body: (inout Value) -> R) -> R {
        lock.lock()
        defer { lock.unlock() }
        return body(&value)
    }
}

struct CommandRunner: Sendable {
    func run(
        executable: String,
        arguments: [String],
        timeout: Duration? = nil
    ) async throws -> CommandResult {
        let processBox = LockedBox<Process?>(nil)

        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                DispatchQueue.global(qos: .userInitiated).async {
                    do {
                        let result = try executeSynchronously(
                            executable: executable,
                            arguments: arguments,
                            timeout: timeout,
                            processBox: processBox
                        )
                        continuation.resume(returning: result)
                    } catch {
                        continuation.resume(throwing: error)
                    }
                }
            }
        } onCancel: {
            processBox.withLock { process in
                if let process, process.isRunning {
                    process.terminate()
                }
            }
        }
    }

    private func executeSynchronously(
        executable: String,
        arguments: [String],
        timeout: Duration?,
        processBox: LockedBox<Process?>
    ) throws -> CommandResult {
        let process = Process()
        let stdout = Pipe()
        let stderr = Pipe()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments

        if let resourceURL = Bundle.main.resourceURL {
            let tools = resourceURL.appendingPathComponent("Tools", isDirectory: true)
            var environment = ProcessInfo.processInfo.environment
            environment["PATH"] = tools.appendingPathComponent("bin").path + ":" + (environment["PATH"] ?? "/usr/bin:/bin")
            environment["DYLD_LIBRARY_PATH"] = tools.appendingPathComponent("lib").path
            process.environment = environment
        }

        process.standardOutput = stdout
        process.standardError = stderr

        processBox.withLock { $0 = process }
        defer { processBox.withLock { $0 = nil } }

        do { try process.run() }
        catch { throw CommandError.launchFailed(error.localizedDescription) }

        let timedOut = LockedBox(false)
        var timer: DispatchSourceTimer?
        if let timeout {
            let components = timeout.components
            let nanoseconds = max(
                Int64(1),
                components.seconds * 1_000_000_000 + components.attoseconds / 1_000_000_000
            )
            let source = DispatchSource.makeTimerSource(queue: DispatchQueue.global(qos: .userInitiated))
            source.schedule(deadline: .now() + .nanoseconds(Int(clamping: nanoseconds)))
            source.setEventHandler {
                timedOut.withLock { $0 = true }
                if process.isRunning {
                    process.terminate()
                    let pid = process.processIdentifier
                    DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + .seconds(1)) {
                        if process.isRunning, pid > 0 {
                            kill(pid, SIGKILL)
                        }
                    }
                }
            }
            source.resume()
            timer = source
        }
        defer { timer?.cancel() }

        let outputBox = LockedBox(Data())
        let errorBox = LockedBox(Data())
        let readQueue = DispatchQueue.global(qos: .userInitiated)
        let group = DispatchGroup()

        group.enter()
        readQueue.async {
            let data = (try? stdout.fileHandleForReading.readToEnd()) ?? Data()
            outputBox.withLock { $0 = data }
            group.leave()
        }

        group.enter()
        readQueue.async {
            let data = (try? stderr.fileHandleForReading.readToEnd()) ?? Data()
            errorBox.withLock { $0 = data }
            group.leave()
        }

        process.waitUntilExit()
        group.wait()

        if let timeout, timedOut.withLock({ $0 }) {
            throw CommandError.timedOut(executable, timeout)
        }

        let outputData = outputBox.withLock { $0 }
        let errorData = errorBox.withLock { $0 }
        return CommandResult(
            output: String(decoding: outputData, as: UTF8.self),
            error: String(decoding: errorData, as: UTF8.self),
            status: process.terminationStatus
        )
    }
}
