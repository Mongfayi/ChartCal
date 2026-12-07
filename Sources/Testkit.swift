import Foundation

/// 测试钩子的唯一入口。
/// 只有设置了 `CHARTCAL_TESTKIT=1` 时，所有 `CHARTCAL_*` 变量才会被读取；
/// 正常使用时（用户双击启动）这些变量一律无效，避免父进程残留的环境变量静默改变行为。
enum Testkit {
    static var isEnabled: Bool {
        ProcessInfo.processInfo.environment["CHARTCAL_TESTKIT"] == "1"
    }

    static func string(_ name: String) -> String? {
        guard isEnabled else { return nil }
        return ProcessInfo.processInfo.environment[name]
    }

    static func flag(_ name: String) -> Bool {
        guard isEnabled else { return false }
        return ProcessInfo.processInfo.environment[name] != nil
    }

    static var wantsForceManual: Bool { flag("CHARTCAL_FORCE_MANUAL") }
}
