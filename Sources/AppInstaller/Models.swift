import Foundation

enum DevicePlatform: String, Codable, Sendable {
    case android = "Android"
    case ios = "iOS"
    case harmonyOS = "HarmonyOS"

    var symbol: String {
        switch self {
        case .android: "phone.fill"
        case .ios: "iphone"
        case .harmonyOS: "hexagon.fill"
        }
    }

    var packageTypeName: String {
        switch self {
        case .android: "Android APK"
        case .ios: "iOS IPA"
        case .harmonyOS: "HarmonyOS HAP"
        }
    }
}

struct Device: Identifiable, Hashable, Sendable {
    let id: String
    let name: String
    let platform: DevicePlatform
    let osVersion: String?
    let state: String
    let udid: String?

    init(
        id: String,
        name: String,
        platform: DevicePlatform,
        osVersion: String?,
        state: String,
        udid: String? = nil
    ) {
        self.id = id
        self.name = name
        self.platform = platform
        self.osVersion = osVersion
        self.state = state
        self.udid = udid
    }

    var isReady: Bool { state == "device" || state == "connected" }
    var subtitle: String {
        let version = osVersion.map { "\(platform.rawValue) \($0)" } ?? platform.rawValue
        return isReady ? version : "\(version) · \(state)"
    }
}

enum AppPackage: Equatable, Sendable {
    case apk(URL)
    case ipa(URL)
    case hap(URL)

    var url: URL {
        switch self {
        case .apk(let url), .ipa(let url), .hap(let url): url
        }
    }

    var platform: DevicePlatform {
        switch self {
        case .apk: .android
        case .ipa: .ios
        case .hap: .harmonyOS
        }
    }

    var displayName: String { url.lastPathComponent }

    init?(url: URL) {
        switch url.pathExtension.lowercased() {
        case "apk": self = .apk(url)
        case "ipa": self = .ipa(url)
        case "hap": self = .hap(url)
        default: return nil
        }
    }
}

struct InstallOptions: Sendable {
    var replaceExisting = true
    var allowDowngrade = false
    var grantPermissions = false
}

struct CommandResult: Sendable {
    let output: String
    let error: String
    let status: Int32
}

enum InstallPhase: Equatable {
    case idle, refreshing, installing, succeeded, failed
}
