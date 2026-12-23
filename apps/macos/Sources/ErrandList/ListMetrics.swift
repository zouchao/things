// 列表里共用的左边距（K2）：行、卡片、分组标题，以及列表上方的标题、项目备注、标签栏都从这里往右挪同样的距离，
// 和复选框保持对齐。挪出来的这一段是行左边悬停日历的位置（Things：日历离内容区左边、离复选框都有空）。

import CoreGraphics

public enum ListMetrics {
    /// 在原来的位置上往右挪多少。
    public static let leadingInset: CGFloat = 14
}
