// 名字匹配的折叠（N65 收进这里）：快速查找的列表名、快速跳转名、别名，以及三个外部页
// （Jira／Teams／日历）的页内标题筛选，用的都是这一套——全角→半角、大小写、重音、宽度。
// 任务搜索的规范化在核心（design.md §4.7），这里只管平台层自己匹配的那些名字。

import Foundation

public enum TextMatch {
    /// 折叠：全角→半角，再按大小写／重音／宽度折叠。变换失败时退回小写。
    public static func fold(_ text: String) -> String {
        text.applyingTransform(.fullwidthToHalfwidth, reverse: false)?
            .folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
            ?? text.lowercased()
    }

    /// `needle` 要是已经折叠过的（`fold(query)`）：包含匹配。
    public static func matches(_ title: String, _ needle: String) -> Bool {
        fold(title).contains(needle)
    }
}