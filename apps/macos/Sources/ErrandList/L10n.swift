// 列表与侧边栏的界面文案（B3 §7 第 6 条）：按资源键查 B4 的 Localizer，回退规则同菜单。
// 默认跟随系统语言；测试固定成某种语言后再断言读屏文案。

import DaybookCommands
import Foundation

public enum L10n {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var localizer: Localizer = .system

    /// 当前语言。改它只影响之后生成的文案（已经画出来的行在下次重查时更新）。
    public static var current: Localizer {
        get { lock.withLock { localizer } }
        set { lock.withLock { localizer = newValue } }
    }

    public static subscript(key: String) -> String { current[key] }

    /// 带参数的文案（`%@`、`%d`），参数顺序与资源里的占位符一致。
    public static func format(_ key: String, _ args: CVarArg...) -> String {
        String(format: current[key], arguments: args)
    }
}
