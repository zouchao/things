// Things 的彩色列表图标（I1）。侧边栏、列表标题、移动弹窗、快速查找都从这里取，同一个视图同一个图标。
// 移植自 apps/macos/Sources/ErrandList/ListIcons.swift 的对应关系；图形和颜色由外壳（A2w）画。
using Errand.App.Commands;
using Errand.App.Store;

namespace Errand.App.Lists;

public enum ListIcon
{
    Inbox, Today, Upcoming, Anytime, Someday, Logbook, Trash, Area, Project,
    /// 「所有项目」（K3）：两个叠着的蓝色圆圈。
    AllProjects,
    /// 「有截止日期」（N17）：红色的截止旗标。
    Deadlines,
    /// 「明天」（N34）：计划的粉色日历。
    Tomorrow,
    /// 某一天的页（N34）：同一个日历，里面只有一格。
    Day,
    /// 「重复」（N34）：浅蓝圆底上的深蓝循环箭头。
    Repeating,
    /// 「已归档项目」（N34）：和「所有项目」同一叠，最前面的圆是实心的勾。
    LoggedProjects,
    /// 「笔记」（N34）：一张折了角、有几行字的纸。
    Notes,
    /// 「Jira」（N51）：打了孔的标签（票据）。
    Jira,
    /// 「Teams」（N65）：摄像机。
    Teams,
    /// 「日历」（N65）：日历。
    Calendar,
}

public static class ListIcons
{
    /// 分组标题、标签结果、特殊列表没有图标。
    public static ListIcon? For(ViewID view) => view switch
    {
        ViewID.Inbox => ListIcon.Inbox,
        ViewID.Today => ListIcon.Today,
        ViewID.Upcoming => ListIcon.Upcoming,
        ViewID.Anytime => ListIcon.Anytime,
        ViewID.Someday => ListIcon.Someday,
        ViewID.Logbook => ListIcon.Logbook,
        ViewID.Trash => ListIcon.Trash,
        ViewID.Area => ListIcon.Area,
        ViewID.Project => ListIcon.Project,
        ViewID.AllProjects => ListIcon.AllProjects,
        ViewID.Deadlines => ListIcon.Deadlines,
        ViewID.Tomorrow => ListIcon.Tomorrow,
        ViewID.Day => ListIcon.Day,
        ViewID.Repeating => ListIcon.Repeating,
        ViewID.LoggedProjects => ListIcon.LoggedProjects,
        ViewID.Notes => ListIcon.Notes,
        ViewID.Jira => ListIcon.Jira,
        ViewID.Teams => ListIcon.Teams,
        ViewID.Calendar => ListIcon.Calendar,
        ViewID.Heading or ViewID.Tag or ViewID.Items => null,
    };

    public static ListIcon For(MoveDestination destination) => destination switch
    {
        MoveDestination.Inbox => ListIcon.Inbox,
        MoveDestination.Today => ListIcon.Today,
        MoveDestination.Anytime => ListIcon.Anytime,
        MoveDestination.Someday => ListIcon.Someday,
        MoveDestination.Trash => ListIcon.Trash,
        MoveDestination.Project => ListIcon.Project,
        MoveDestination.Area => ListIcon.Area,
    };

    public static ListIcon? For(ListKind kind) => kind switch
    {
        ListKind.Inbox => ListIcon.Inbox,
        ListKind.Today => ListIcon.Today,
        ListKind.Upcoming => ListIcon.Upcoming,
        ListKind.Anytime => ListIcon.Anytime,
        ListKind.Someday => ListIcon.Someday,
        ListKind.Logbook => ListIcon.Logbook,
        ListKind.Trash => ListIcon.Trash,
        ListKind.Project => ListIcon.Project,
        ListKind.Area => ListIcon.Area,
        ListKind.Day => ListIcon.Day,
        ListKind.Filtered => null,
    };
}
