import Foundation

struct AndroidDeviceService: Sendable {
    let locator: ToolLocator
    let runner: CommandRunner

    func devices() async throws -> [Device] {
        guard let adb = locator.locate("adb") else { throw CommandError.executableMissing("adb") }
        let result = try await runner.run(executable: adb, arguments: ["devices", "-l"], timeout: .seconds(5))
        guard result.status == 0 else { throw CommandError.launchFailed(result.error) }

        return result.output.split(separator: "\n").dropFirst().compactMap { line in
            let fields = line.split(whereSeparator: \.isWhitespace).map(String.init)
            guard fields.count >= 2 else { return nil }
            let serial = fields[0]
            let state = fields[1]
            let model = fields.first(where: { $0.hasPrefix("model:") })?
                .dropFirst("model:".count).replacingOccurrences(of: "_", with: " ")
            return Device(id: serial, name: model ?? serial, platform: .android, osVersion: nil, state: state)
        }
    }

    func install(_ package: AppPackage, on device: Device, options: InstallOptions) async throws -> CommandResult {
        guard case .apk(let url) = package else { throw CommandError.launchFailed("Android 设备只能安装 APK") }
        guard let adb = locator.locate("adb") else { throw CommandError.executableMissing("adb") }
        var arguments = ["-s", device.id, "install"]
        if options.replaceExisting { arguments.append("-r") }
        if options.allowDowngrade { arguments.append("-d") }
        if options.grantPermissions { arguments.append("-g") }
        arguments.append(url.path)
        return try await runner.run(executable: adb, arguments: arguments, timeout: .seconds(180))
    }
}

struct IOSDeviceService: Sendable {
    let locator: ToolLocator
    let runner: CommandRunner

    func devices() async throws -> [Device] {
        guard let tool = locator.locate("idevice_id") else { throw CommandError.executableMissing("idevice_id") }
        let result = try await runner.run(executable: tool, arguments: ["-l"], timeout: .seconds(5))
        guard result.status == 0 else { throw CommandError.launchFailed(result.error) }
        return result.output.split(whereSeparator: \.isNewline).compactMap { rawLine in
            let id = String(rawLine).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !id.isEmpty else { return nil }
            return Device(id: id, name: "iPhone", platform: .ios, osVersion: nil, state: "connected")
        }
    }

    func install(_ package: AppPackage, on device: Device) async throws -> CommandResult {
        guard case .ipa(let url) = package else { throw CommandError.launchFailed("iOS 设备只能安装 IPA") }
        guard let tool = locator.locate("ideviceinstaller") else { throw CommandError.executableMissing("ideviceinstaller") }
        return try await runner.run(executable: tool, arguments: ["-u", device.id, "install", url.path], timeout: .seconds(180))
    }
}

private struct HarmonyDeviceMetadata: Sendable {
    let model: String?
    let osVersion: String?
    let udid: String?

    var hasAnyValue: Bool {
        model != nil || osVersion != nil || udid != nil
    }
}

private actor HarmonyDeviceMetadataCache {
    private var storage: [String: HarmonyDeviceMetadata] = [:]

    func metadata(for target: String) -> HarmonyDeviceMetadata? {
        storage[target]
    }

    func set(_ metadata: HarmonyDeviceMetadata, for target: String) {
        storage[target] = metadata
    }

    func retainOnly(_ activeTargets: Set<String>) {
        storage = storage.filter { activeTargets.contains($0.key) }
    }
}

struct HarmonyDeviceService: Sendable {
    let locator: ToolLocator
    let runner: CommandRunner
    private let cache = HarmonyDeviceMetadataCache()

    func devices() async throws -> [Device] {
        guard let hdc = locator.locate("hdc") else { throw CommandError.executableMissing("hdc") }
        let result = try await runner.run(executable: hdc, arguments: ["list", "targets"], timeout: .seconds(5))
        let combinedError = [result.error, result.output]
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .joined(separator: "\n")

        guard result.status == 0 else {
            throw CommandError.launchFailed(combinedError)
        }
        if combinedError.lowercased().contains("[fail]") {
            throw CommandError.launchFailed(combinedError)
        }

        let targets = result.output
            .split(whereSeparator: \.isNewline)
            .map { String($0).trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { line in
                guard !line.isEmpty else { return false }
                let lower = line.lowercased()
                return lower != "[empty]" && !lower.hasPrefix("[fail]")
            }

        await cache.retainOnly(Set(targets))

        var discovered: [Device] = []
        discovered.reserveCapacity(targets.count)
        for target in targets {
            let metadata = await loadMetadata(hdc: hdc, target: target)
            discovered.append(
                Device(
                    id: target,
                    name: metadata.model ?? target,
                    platform: .harmonyOS,
                    osVersion: metadata.osVersion,
                    state: "connected",
                    udid: metadata.udid
                )
            )
        }
        return discovered
    }

    func install(hapPath: String, to target: String, options: InstallOptions) async throws -> CommandResult {
        guard let hdc = locator.locate("hdc") else { throw CommandError.executableMissing("hdc") }
        var arguments = ["-t", target, "install"]
        if options.replaceExisting { arguments.append("-r") }
        arguments.append(hapPath)

        let result = try await runner.run(executable: hdc, arguments: arguments, timeout: .seconds(180))
        let combined = (result.output + "\n" + result.error).lowercased()
        let hasFailureMarker = combined.contains("[fail]") || combined.contains("error:")
        let hasSuccessMarker = combined.contains("install bundle successfully")
        let succeeded = result.status == 0 && !hasFailureMarker && hasSuccessMarker

        if !succeeded && result.status == 0 {
            return CommandResult(output: result.output, error: result.error, status: 1)
        }
        return result
    }

    func install(_ package: AppPackage, on device: Device, options: InstallOptions) async throws -> CommandResult {
        guard case .hap(let url) = package else { throw CommandError.launchFailed("HarmonyOS 设备只能安装 HAP") }
        return try await install(hapPath: url.path, to: device.id, options: options)
    }

    private func loadMetadata(hdc: String, target: String) async -> HarmonyDeviceMetadata {
        if let cached = await cache.metadata(for: target) {
            return cached
        }

        async let model = fetchSystemParam(hdc: hdc, target: target, key: "const.product.model")
        async let osVersion = fetchSystemParam(hdc: hdc, target: target, key: "const.product.software.version")
        async let udid = fetchUDID(hdc: hdc, target: target)

        let metadata = await HarmonyDeviceMetadata(model: model, osVersion: osVersion, udid: udid)
        if metadata.hasAnyValue {
            await cache.set(metadata, for: target)
        }
        return metadata
    }

    private func fetchSystemParam(hdc: String, target: String, key: String) async -> String? {
        guard let result = try? await runner.run(
            executable: hdc,
            arguments: ["-t", target, "shell", "param", "get", key],
            timeout: .seconds(4)
        ), result.status == 0 else {
            return nil
        }

        let value = result.output
            .split(whereSeparator: \.isNewline)
            .map { String($0).trimmingCharacters(in: .whitespacesAndNewlines) }
            .first(where: { !$0.isEmpty })

        guard let value else { return nil }
        let lower = value.lowercased()
        if lower.contains("[fail]") || lower.contains("get parameter") || lower.hasPrefix("error") {
            return nil
        }
        return value
    }

    private func fetchUDID(hdc: String, target: String) async -> String? {
        guard let result = try? await runner.run(
            executable: hdc,
            arguments: ["-t", target, "shell", "bm", "get", "--udid"],
            timeout: .seconds(4)
        ), result.status == 0 else {
            return nil
        }

        let lines = result.output
            .split(whereSeparator: \.isNewline)
            .map { String($0).trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }

        for line in lines.reversed() {
            let lower = line.lowercased()
            if lower.contains("[fail]") || lower.hasPrefix("error") { continue }
            if let colonIndex = line.lastIndex(of: ":") {
                let tail = line[line.index(after: colonIndex)...].trimmingCharacters(in: .whitespacesAndNewlines)
                if !tail.isEmpty { return tail }
            } else {
                return line
            }
        }
        return nil
    }
}
