import Foundation

struct ErrorTranslator {
    static func message(for raw: String) -> String {
        let text = raw.lowercased()

        // HarmonyOS / hdc 错误优先匹配（避免被通用规则吞掉）
        if text.contains("9568320")
            || text.contains("signature verification failed")
            || text.contains("verify signature failed")
        {
            return "HAP 签名校验失败，或设备 UDID 未加入签名 Profile 白名单。请复制设备 UDID 并重新签名后重试。"
        }
        if text.contains("9568289") {
            return "HAP 权限申请失败。请检查应用是否申请了受限权限，并确认证书与 Profile 已授权。"
        }
        if text.contains("9568347") || (text.contains("downgrade") && !text.contains("version_downgrade")) {
            return "鸿蒙设备中已安装更高版本的应用，不支持直接降级安装。请先卸载旧版后重试。"
        }
        if text.contains("9568322") {
            return "HAP 安装包与当前鸿蒙设备类型不匹配，请检查安装包支持的目标设备。"
        }
        if text.contains("daemon") && (text.contains("version") || text.contains("mismatch") || text.contains("different")) {
            return "hdc 客户端与后台服务版本不匹配。请重启 hdc 服务（hdc kill -r）或保持工具版本一致。"
        }
        if text.contains("connect server failed")
            || text.contains("target not found")
            || text.contains("device not connect")
        {
            return "无法连接鸿蒙设备。请检查数据线、解锁设备，并确认已在开发者选项中开启 USB 调试。"
        }
        if text.contains("hdc") && (text.contains("未找到") || text.contains("not found") || text.contains("no such file")) {
            return "未找到 hdc 工具。请安装 DevEco Studio / OpenHarmony SDK，或将 hdc 放入 PATH。"
        }

        // Android / iOS 常见错误
        if text.contains("unauthorized") {
            return "手机尚未授权此 Mac。请解锁 Android 手机，并在 USB 调试提示中点按“允许”。"
        }
        if text.contains("no devices") || text.contains("device not found") || text.contains("no device") {
            return "未找到设备。请检查数据线、解锁手机，并确认 USB 调试或信任关系已开启。"
        }
        if text.contains("version_downgrade") {
            return "手机中的 App 版本高于当前安装包。可勾选“允许降级安装”后重试。"
        }
        if text.contains("insufficient_storage") {
            return "设备存储空间不足，请清理空间后重试。"
        }
        if text.contains("applicationverificationfailed") || text.contains("verification failed") {
            return "IPA 无法通过验证。请确认签名有效、设备 UDID 在描述文件中，并已开启开发者模式。"
        }
        if (text.contains("ideviceinstaller") || text.contains("idevice_id"))
            && (text.contains("未找到") || text.contains("not found") || text.contains("no such file"))
        {
            return "未安装 iOS 设备工具。请运行：brew install libimobiledevice ideviceinstaller"
        }
        if text.contains("adb") && (text.contains("未找到") || text.contains("not found") || text.contains("no such file")) {
            return "未安装 Android Platform Tools，或 adb 不在常用路径中。"
        }

        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? "安装失败，设备没有返回详细原因。" : trimmed
    }
}
