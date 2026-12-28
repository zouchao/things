// 列表里共用的左右边距（K2、N38）：行、分组标题，以及列表上方的标题、项目备注、标签栏的左边是同一条线（复选框的方框），
// 右边也是。照 Things 的官方截图量（docs/things-reference/README.md「Sizes (N38)」）。复选框左边那一段是悬停日历的位置。

import CoreGraphics

public enum ListMetrics {
    /// 内容区左边到复选框的方框。
    public static let leading: CGFloat = 56
    /// 分组标题的线的右边到内容区右边。
    public static let trailing: CGFloat = 45
    /// 任务标题的文字从哪里开始。
    public static let text: CGFloat = leading + 21
    /// 打开的卡片、选中的灰底比内容两边各宽出这么多。
    public static let outset: CGFloat = 16
    /// 列表最宽多少：内容本身 720（ui-design §3），再加两边的边距。
    public static let maxWidth: CGFloat = 720 + leading + trailing
}
