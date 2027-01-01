// 移植自 apps/macos/Sources/ErrandList/TaskListOrganize.swift。
using Errand.App.Store;

namespace Errand.App.Lists;

/// 列表头部：标签筛选条、隐藏以后的项、已归档的分组。
public sealed record ListHeader
{
    public static ListHeader Empty { get; } = new();

    /// 这一页出现过的标签（加筛选前），按标签窗口的顺序。
    public ValueList<TagInfo> Tags { get; init; } = [];
    /// 筛选中的标签（N44 可以有几个，交集）；空的是「全部」。
    public ValueList<string> SelectedTags { get; init; } = [];
    /// 项目、领域里以后的项：开关是列表里的一行（L3），这里只记状态。
    public bool IsHidingLater { get; init; }
    public int LaterCount { get; init; }
    /// 项目底部「已归档的分组」一栏：标题带任务数。
    public ValueList<ArchivedHeading> ArchivedHeadings { get; init; } = [];
}

public sealed record ArchivedHeading(string Id, string Title);

/// 分组标题 ··· 菜单的一项。
public sealed record HeadingAction(string Id, string Title);

/// 展开的卡片里正在新建（还没入库）的清单项，插在 `After` 后面。
public readonly record struct PendingChecklistItem(string? After);
