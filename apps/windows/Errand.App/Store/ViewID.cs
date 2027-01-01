// 移植自 apps/macos/Sources/ErrandStore/Model.swift 的 ViewID。
namespace Errand.App.Store;

/// 列表。系统视图七个，加上某个项目或领域，以及快速查找打开的那些。
/// 写法 `new ViewID.Inbox()`、`new ViewID.Project(id)`；`closed` 让 switch 漏一种就编译报错。
public closed record ViewID
{
    public sealed record Inbox : ViewID;
    public sealed record Today : ViewID;
    public sealed record Upcoming : ViewID;
    public sealed record Anytime : ViewID;
    public sealed record Someday : ViewID;
    public sealed record Logbook : ViewID;
    public sealed record Trash : ViewID;
    public sealed record Project(string Id) : ViewID;
    public sealed record Area(string Id) : ViewID;
    public sealed record Heading(string Id) : ViewID;
    /// 全应用范围的标签过滤视图（快速查找的标签结果，ui-design.md §5.13），只读。
    public sealed record Tag(string Id) : ViewID;
    /// 「重复」列表（I4）：全部重复模板，按领域、项目分组，暂停的在最后。只读。
    public sealed record Repeating : ViewID;
    /// 「有截止日期」（N17）：带截止日的任务和项目，按截止日分组；有标签筛选。只读。
    public sealed record Deadlines : ViewID;
    /// 「所有项目」（K3）：项目按领域分组，以后的、已归档的折在后面。只读。
    public sealed record AllProjects : ViewID;
    /// 「已归档项目」（K3）：只有已关闭的项目。只读。
    public sealed record LoggedProjects : ViewID;
    /// 「明天」（N34）：计划里明天那一组，单独一页；能新建、能排序。过了零点就是新的一天。
    public sealed record Tomorrow : ViewID;
    /// 某一天的页（N34）：和「明天」一样，只是固定在这一天。今天和明天用它们自己的列表。
    public sealed record Day(LocalDay Date) : ViewID;
    /// 「笔记」（N34）：全部没收起来的笔记，按领域、项目分组。只读。
    public sealed record Notes : ViewID;
    /// 特殊列表（N44）：成员就是这几项，按给定顺序。只读，重启不恢复。
    public sealed record Items(ValueList<string> Ids) : ViewID;
    /// 「Jira」（N51）：只读的外部工单列表。**核心不服务它**，行由应用层给。N65 起入口是快速查找，不在侧边栏里。
    public sealed record Jira : ViewID;
    /// 「Teams」（N65）：只读的会议列表，按天分组。和 Jira 一样核心不服务它。
    public sealed record Teams : ViewID;
    /// 「日历」（N65）：只读的日历事件列表，按天分组。形状照 Teams。
    public sealed record Calendar : ViewID;

    public static IReadOnlyList<ViewID> System { get; } =
        [new Inbox(), new Today(), new Upcoming(), new Anytime(), new Someday(), new Logbook(), new Trash()];

    /// 不带参数的其他列表，`Parse` 认它们的名字。
    private static readonly ViewID[] Lists =
    [
        new Repeating(), new Deadlines(), new AllProjects(), new LoggedProjects(), new Tomorrow(), new Notes(),
        new Jira(), new Teams(), new Calendar(),
    ];

    /// 视图键，与核心 `View::parse` 对应，例如 `today`、`project:<id>`。
    public sealed override string ToString() => this switch
    {
        Inbox => "inbox",
        Today => "today",
        Upcoming => "upcoming",
        Anytime => "anytime",
        Someday => "someday",
        Logbook => "logbook",
        Trash => "trash",
        Project(var id) => $"project:{id}",
        Area(var id) => $"area:{id}",
        Heading(var id) => $"heading:{id}",
        Tag(var id) => $"tag:{id}",
        Repeating => "repeating",
        Deadlines => "deadlines",
        AllProjects => "all_projects",
        LoggedProjects => "logged_projects",
        Tomorrow => "tomorrow",
        Day(var date) => $"day:{date}",
        Notes => "notes",
        Items(var ids) => $"items:{string.Join(",", ids)}",
        Jira => "jira",
        Teams => "teams",
        Calendar => "calendar",
    };

    /// 解析视图键；不认识的返回 null。
    public static ViewID? Parse(string key)
    {
        if (System.Concat(Lists).FirstOrDefault(v => v.ToString() == key) is { } named) return named;
        var at = key.IndexOf(':');
        if (at <= 0 || at == key.Length - 1) return null;
        var value = key[(at + 1)..];
        switch (key[..at])
        {
            case "project": return new Project(value);
            case "area": return new Area(value);
            case "heading": return new Heading(value);
            case "tag": return new Tag(value);
            case "items":
                var ids = value.Split(',', StringSplitOptions.RemoveEmptyEntries).ToValueList();
                return ids.Count == 0 ? null : new Items(ids);
            case "day": return LocalDay.Parse(value) is { } day ? new Day(day) : null;
            default: return null;
        }
    }

    /// 能手动排序。日志、垃圾箱按时间排，计划按日期排，只读列表也不能。
    public bool AllowsManualOrder => this is not Upcoming && AllowsCreate;

    /// 能在里面新建。
    public bool AllowsCreate => this switch
    {
        Logbook or Trash or Tag or Repeating or Deadlines or AllProjects or LoggedProjects or Notes or Items
            or Jira or Teams or Calendar => false,
        Inbox or Today or Upcoming or Anytime or Someday or Project or Area or Heading or Tomorrow or Day => true,
    };

    /// 只列一天的页（明天、某一天）是哪一天：新建、拖进来的项都放在这一天。
    public LocalDay? PlannedDay(LocalDay today) => this switch
    {
        Tomorrow => today.AddingDays(1),
        Day(var date) => date,
        _ => null,
    };

    /// 外部数据页（Jira、Teams、日历）：核心不服务这个键，行由应用层的 presentation 给。只读，入口在快速查找里。
    public bool IsExternalPage => this is Jira or Teams or Calendar;

    /// 项目和领域里才有「隐藏以后的项」（ui-design.md §5.18）。
    public bool HasLaterItems => this is Project or Area;
}
