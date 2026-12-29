// N57 Stage 2：JSON 契约样例保持字符串基不动，字符串 → 类型化入参的映射只在这一层。
// 认不出的值直接抛（测试红），不静默兜底：样例里出现新写法必须在这里补一条。
// 反方向的「每个变体的规范写法」在 TypedInputMappingTests 里，那边的 switch 没有 default 分支，
// 核心加一个变体而这里漏了，CS8509 被当成错误，编译就过不去。

using Errand.Core;

namespace Errand.Core.Tests;

internal static class TypedInputs
{
    private static Exception Unknown(string what, string value) =>
        new Xunit.Sdk.XunitException($"unknown {what} `{value}`");

    public static FfiCreateTarget CreateTarget(string s) => s switch
    {
        "inbox" => new FfiCreateTarget.Inbox(),
        "today" => new FfiCreateTarget.Today(),
        "evening" => new FfiCreateTarget.Evening(),
        "upcoming" => new FfiCreateTarget.Upcoming(),
        "anytime" => new FfiCreateTarget.Anytime(),
        "someday" => new FfiCreateTarget.Someday(),
        _ when s.StartsWith("day:") => new FfiCreateTarget.On(s[4..]),
        _ => Container(s) switch
        {
            FfiListTarget.Area a => new FfiCreateTarget.Area(a.Id),
            FfiListTarget.Project p => new FfiCreateTarget.Project(p.Id),
            FfiListTarget.Heading h => new FfiCreateTarget.Heading(h.Id),
            _ => throw Unknown("create target", s),
        },
    };

    public static FfiListTarget ListTarget(string s) => s switch
    {
        "inbox" => new FfiListTarget.Inbox(),
        "no_list" => new FfiListTarget.NoList(),
        _ => Container(s),
    };

    public static FfiOrderList OrderList(string s)
    {
        switch (s)
        {
            case "today": return new FfiOrderList.Today();
            case "evening": return new FfiOrderList.Evening();
            case "inbox": return new FfiOrderList.Inbox();
            case "anytime": return new FfiOrderList.Anytime();
            case "someday": return new FfiOrderList.Someday();
        }
        if (s.StartsWith("day:")) return new FfiOrderList.On(s[4..]);
        // 随时、某天里的一个分组（F1）：`anytime:none`、`someday:project:<id>`。
        foreach (var (prefix, anytime) in new[] { ("anytime:", true), ("someday:", false) })
        {
            if (!s.StartsWith(prefix)) continue;
            var rest = s[prefix.Length..];
            FfiListKey? group = rest == "none" ? null : ListKey(rest);
            return anytime ? new FfiOrderList.AnytimeGroup(group) : new FfiOrderList.SomedayGroup(group);
        }
        return Container(s) switch
        {
            FfiListTarget.Area a => new FfiOrderList.Area(a.Id),
            FfiListTarget.Project p => new FfiOrderList.Project(p.Id),
            FfiListTarget.Heading h => new FfiOrderList.Heading(h.Id),
            _ => throw Unknown("ordered list", s),
        };
    }

    /// `area:<id>` / `project:<id>` / `heading:<id>`。
    private static FfiListTarget Container(string s)
    {
        var parts = s.Split(':', 2);
        if (parts.Length != 2 || parts[1].Length == 0) throw Unknown("container key", s);
        return parts[0] switch
        {
            "area" => new FfiListTarget.Area(parts[1]),
            "project" => new FfiListTarget.Project(parts[1]),
            "heading" => new FfiListTarget.Heading(parts[1]),
            _ => throw Unknown("container key", s),
        };
    }

    // N60 Stage 4b：视图键入参。样例 JSON 仍是 `today` / `project:<id>` / `day:<日期>` 字符串。

    /// 七个系统视图（`query`）。
    public static FfiView View(string s) => s switch
    {
        "inbox" => FfiView.Inbox,
        "today" => FfiView.Today,
        "upcoming" => FfiView.Upcoming,
        "anytime" => FfiView.Anytime,
        "someday" => FfiView.Someday,
        "logbook" => FfiView.Logbook,
        "trash" => FfiView.Trash,
        _ => throw Unknown("view", s),
    };

    /// `area:<id>` / `project:<id>` / `heading:<id>`（空 ID 照旧拒）。
    public static FfiListKey ListKey(string s) => Container(s) switch
    {
        FfiListTarget.Area a => new FfiListKey.Area(a.Id),
        FfiListTarget.Project p => new FfiListKey.Project(p.Id),
        FfiListTarget.Heading h => new FfiListKey.Heading(h.Id),
        _ => throw Unknown("container key", s),
    };

    /// 系统视图或容器（`view`）。
    public static FfiViewKey ViewKey(string s) => s switch
    {
        "inbox" or "today" or "upcoming" or "anytime" or "someday" or "logbook" or "trash"
            => new FfiViewKey.System(View(s)),
        _ => new FfiViewKey.List(ListKey(s)),
    };

    /// 列表页的数据源（`list_page`）。空标签 ID 照旧拒；日期原样交给核心校验。
    public static FfiPageKey PageKey(string s)
    {
        if (s.StartsWith("tag:"))
        {
            var id = s[4..];
            if (id.Length == 0) throw Unknown("view", s);
            return new FfiPageKey.Tag(id);
        }
        switch (s)
        {
            case "deadlines": return new FfiPageKey.Deadlines();
            case "tomorrow": return new FfiPageKey.Tomorrow();
            case "notes": return new FfiPageKey.Notes();
            case "logged_projects": return new FfiPageKey.LoggedProjects();
        }
        if (s.StartsWith("day:")) return new FfiPageKey.On(s[4..]);
        // 旧解析过滤空段（`a,,b` == `a,b`）：样例这一层的等价语义保持不变。
        if (s.StartsWith("items:"))
            return new FfiPageKey.Items(s[6..].Split(',').Where(x => x.Length > 0).ToArray());
        return new FfiPageKey.View(ViewKey(s));
    }

    public static FfiWhenInput WhenInput(string when, string? date) => (when, date) switch
    {
        ("today", _) => new FfiWhenInput.Today(),
        ("evening", _) => new FfiWhenInput.Evening(),
        ("anytime", _) => new FfiWhenInput.Anytime(),
        ("someday", _) => new FfiWhenInput.Someday(),
        ("on", not null) => new FfiWhenInput.On(date),
        _ => throw Unknown("when", when),
    };

    public static FfiDayStep DayStep(string s) => s switch
    {
        "next_day" => FfiDayStep.NextDay,
        "prev_day" => FfiDayStep.PrevDay,
        "next_week" => FfiDayStep.NextWeek,
        "prev_week" => FfiDayStep.PrevWeek,
        _ => throw Unknown("day step", s),
    };

    public static FfiItemStatus ItemStatus(string s) => s switch
    {
        "open" => FfiItemStatus.Open,
        "completed" => FfiItemStatus.Completed,
        "canceled" => FfiItemStatus.Canceled,
        _ => throw Unknown("item status", s),
    };

    /// N58：Find Items 的四个筛选在绑定上是枚举，样例仍是字符串。
    public static FfiFindKind FindKind(string s) => s switch
    {
        "todo" => FfiFindKind.Todo,
        "heading" => FfiFindKind.Heading,
        "project" => FfiFindKind.Project,
        "area" => FfiFindKind.Area,
        _ => throw Unknown("find kind", s),
    };

    public static FfiFindStart FindStart(string s) => s switch
    {
        "on_date" => FfiFindStart.OnDate,
        "anytime" => FfiFindStart.Anytime,
        "someday" => FfiFindStart.Someday,
        _ => throw Unknown("find start", s),
    };

    public static FfiFindSort FindSort(string s) => s switch
    {
        "title" => FfiFindSort.Title,
        "start" => FfiFindSort.Start,
        "reminder" => FfiFindSort.Reminder,
        "deadline" => FfiFindSort.Deadline,
        "completion" => FfiFindSort.Completion,
        "creation" => FfiFindSort.Creation,
        "modification" => FfiFindSort.Modification,
        "random" => FfiFindSort.Random,
        _ => throw Unknown("find sort", s),
    };

    public static FfiRemaining? Remaining(string? s) => s switch
    {
        null => null,
        "complete_all" => FfiRemaining.CompleteAll,
        "cancel_all" => FfiRemaining.CancelAll,
        _ => throw Unknown("remaining choice", s),
    };

    public static FfiRepeatMode RepeatMode(string s) => s switch
    {
        "schedule" => FfiRepeatMode.Schedule,
        "after_completion" => FfiRepeatMode.AfterCompletion,
        _ => throw Unknown("repeat mode", s),
    };

    public static FfiSearchScope SearchScope(string s) => s switch
    {
        "quick_find" => FfiSearchScope.QuickFind,
        "full" => FfiSearchScope.Full,
        _ => throw Unknown("search scope", s),
    };

    public static FfiLogMode LogMode(string s) => s switch
    {
        "immediate" => FfiLogMode.Immediate,
        "next_day" => FfiLogMode.NextDay,
        "manual" => FfiLogMode.Manual,
        _ => throw Unknown("log mode", s),
    };

    public static FfiSystemEvent SystemEvent(string s) => s switch
    {
        "launch" => FfiSystemEvent.Launch,
        "tick" => FfiSystemEvent.Tick,
        "wake" => FfiSystemEvent.Wake,
        "time_zone_changed" => FfiSystemEvent.TimeZoneChanged,
        _ => throw Unknown("system event", s),
    };

    public static FfiCandidateMode CandidateMode(string s) => s switch
    {
        "when" => FfiCandidateMode.When,
        "deadline" => FfiCandidateMode.Deadline,
        _ => throw Unknown("candidate mode", s),
    };

    public static FfiPasteTarget PasteTarget(string s) => s switch
    {
        "checklist" => FfiPasteTarget.Checklist,
        "notes" => FfiPasteTarget.Notes,
        _ => throw Unknown("paste target", s),
    };
}
