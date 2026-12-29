// N58 Stage 3：输出 record 的枚举 → 契约字符串。样例（JSON）和轨迹仍是字符串基，
// 投影只在这一层：每个 switch 都没有 default，绑定加一个变体就触发 CS8509，
// 本项目把它当错误（见 csproj），编译直接过不去。
// 反方向（Find 的四个筛选入参）在 TypedInputs 里；逐变体的覆盖守卫在 TypedOutputMappingTests。

using Errand.Core;

namespace Errand.Core.Tests;

internal static class TypedOutputs
{
    /// payload 枚举是记录类层次，编译器判不了穷尽：兜底分支报出变体名，
    /// 由 TypedOutputPayloadTests 的反射表保证每个变体都在表里。
    private static Exception Unmapped(object v) =>
        new Xunit.Sdk.XunitException($"unmapped variant {v.GetType().Name}");

    public static string Spelling(FfiContainerKind k) => k switch
    {
        FfiContainerKind.Area => "area",
        FfiContainerKind.Project => "project",
    };

    /// 分组的七个扁平字段（类型化前 FfiSection 的样子）：样例和轨迹仍按它比。
    public readonly record struct FlatSection(
        string Kind, string? Date, string? HeadingId, string? HeadingTitle,
        string? ContainerId, string? ContainerTitle, bool ContainerEvening);

    public static FlatSection Flat(FfiSectionKind k) => k switch
    {
        FfiSectionKind.Plain => new("plain", null, null, null, null, null, false),
        FfiSectionKind.Evening => new("evening", null, null, null, null, null, false),
        FfiSectionKind.Day v => new("day", v.Date, null, null, null, null, false),
        FfiSectionKind.Month v => new("month", v.Date, null, null, null, null, false),
        FfiSectionKind.ClosedOn v => new("closed_on", v.Date, null, null, null, null, false),
        FfiSectionKind.Heading v => new("heading", null, v.Id, v.Title, null, null, false),
        FfiSectionKind.Paused => new("paused", null, null, null, null, null, false),
        FfiSectionKind.Later v => new("later", null, null, null, v.Area, null, false),
        FfiSectionKind.Logged => new("logged", null, null, null, null, null, false),
        FfiSectionKind.ActiveProjects => new("active_projects", null, null, null, null, null, false),
        FfiSectionKind.Upcoming => new("upcoming", null, null, null, null, null, false),
        FfiSectionKind.Someday => new("someday", null, null, null, null, null, false),
        FfiSectionKind.Overdue => new("overdue", null, null, null, null, null, false),
        FfiSectionKind.Year v => new("year", v.Date, null, null, null, null, false),
        FfiSectionKind.Container v => new(Spelling(v.Kind), null, null, null, v.Id, v.Title, v.IsEvening),
        _ => throw Unmapped(k),
    };

    public static string Spelling(FfiOffsetUnit u) => u switch
    {
        FfiOffsetUnit.Day => "day",
        FfiOffsetUnit.Week => "week",
        FfiOffsetUnit.Month => "month",
        FfiOffsetUnit.Year => "year",
    };

    /// 识别出的 When 回到 (when, day)。
    public static (string When, string? Day) Flat(FfiParsedWhen w) => w switch
    {
        FfiParsedWhen.On v => ("on", v.Date),
        FfiParsedWhen.Evening => ("evening", null),
        FfiParsedWhen.Someday => ("someday", null),
        FfiParsedWhen.Anytime => ("anytime", null),
        _ => throw Unmapped(w),
    };

    /// 建议行的写法回到 (label_kind, offset_count, offset_unit)。
    public static (string Label, long? Count, string? Unit) Flat(FfiCandidateLabel l) => l switch
    {
        FfiCandidateLabel.Today => ("today", null, null),
        FfiCandidateLabel.Tomorrow => ("tomorrow", null, null),
        FfiCandidateLabel.Evening => ("evening", null, null),
        FfiCandidateLabel.Someday => ("someday", null, null),
        FfiCandidateLabel.Anytime => ("anytime", null, null),
        FfiCandidateLabel.Date => ("date", null, null),
        FfiCandidateLabel.Offset v => ("offset", v.Count, Spelling(v.Unit)),
        _ => throw Unmapped(l),
    };

    /// N58 3b：`errand://` 的结果回到类型化前的扁平写法 (kind, id, view)。
    public static (string Kind, string? Id, string? View) Flat(FfiUrlOutcome o) => o switch
    {
        FfiUrlOutcome.Created v => ("created", v.Id, null),
        FfiUrlOutcome.ShowItem v => ("show_item", v.Id, null),
        FfiUrlOutcome.ShowView v => ("show_view", null, v.View),
        FfiUrlOutcome.Changed v => ("changed", v.Id, null),
        FfiUrlOutcome.Windows => ("windows", null, null),
        FfiUrlOutcome.Text => ("text", null, null),
        _ => throw Unmapped(o),
    };

    /// N59：变更通知的系统视图回到契约字符串（`View::as_str`）。
    public static string Spelling(FfiView v) => v switch
    {
        FfiView.Inbox => "inbox",
        FfiView.Today => "today",
        FfiView.Upcoming => "upcoming",
        FfiView.Anytime => "anytime",
        FfiView.Someday => "someday",
        FfiView.Logbook => "logbook",
        FfiView.Trash => "trash",
    };

    /// N59：容器列表回到类型化前的视图键（`list_key_str`）。payload 枚举，兜底由反射表守卫。
    public static string Key(FfiListKey l) => l switch
    {
        FfiListKey.Area v => $"area:{v.Id}",
        FfiListKey.Project v => $"project:{v.Id}",
        FfiListKey.Heading v => $"heading:{v.Id}",
        _ => throw Unmapped(l),
    };

    /// N59：核心算好的派生视图（扇出结果）回到特殊列表键。
    public static string Spelling(FfiDerivedView v) => v switch
    {
        FfiDerivedView.Repeating => "repeating",
        FfiDerivedView.Tomorrow => "tomorrow",
        FfiDerivedView.AllProjects => "all_projects",
    };

    public static string Spelling(FfiItemKind k) => k switch
    {
        FfiItemKind.Todo => "todo",
        FfiItemKind.Project => "project",
        FfiItemKind.Note => "note",
    };

    public static string Spelling(FfiSearchHitKind k) => k switch
    {
        FfiSearchHitKind.Todo => "todo",
        FfiSearchHitKind.Project => "project",
        FfiSearchHitKind.Note => "note",
        FfiSearchHitKind.Area => "area",
        FfiSearchHitKind.Heading => "heading",
        FfiSearchHitKind.Tag => "tag",
    };

    /// 两值状态（取消已折叠成完成），和 FfiItemStatus 不是一回事。
    public static string Spelling(FfiStatus s) => s switch
    {
        FfiStatus.Open => "open",
        FfiStatus.Completed => "completed",
    };

    public static string Spelling(FfiItemStatus s) => s switch
    {
        FfiItemStatus.Open => "open",
        FfiItemStatus.Completed => "completed",
        FfiItemStatus.Canceled => "canceled",
    };

    public static string Spelling(FfiStartBucket b) => b switch
    {
        FfiStartBucket.Inbox => "inbox",
        FfiStartBucket.Anytime => "anytime",
        FfiStartBucket.Someday => "someday",
        FfiStartBucket.Dated => "dated",
    };

    public static string Spelling(FfiRepeatKind k) => k switch
    {
        FfiRepeatKind.Template => "template",
        FfiRepeatKind.Copy => "copy",
        FfiRepeatKind.Forecast => "forecast",
    };

    public static string Spelling(FfiRepeatState s) => s switch
    {
        FfiRepeatState.Active => "active",
        FfiRepeatState.Waiting => "waiting",
        FfiRepeatState.Paused => "paused",
        FfiRepeatState.Stopped => "stopped",
    };

    public static string Spelling(FfiRepeatMode m) => m switch
    {
        FfiRepeatMode.Schedule => "schedule",
        FfiRepeatMode.AfterCompletion => "after_completion",
    };

    public static string Spelling(FfiSnapshotKind k) => k switch
    {
        FfiSnapshotKind.Daily => "daily",
        FfiSnapshotKind.PreMigration => "pre_migration",
        FfiSnapshotKind.PreRestore => "pre_restore",
    };

    public static string Spelling(FfiLogMode m) => m switch
    {
        FfiLogMode.Immediate => "immediate",
        FfiLogMode.NextDay => "next_day",
        FfiLogMode.Manual => "manual",
    };

    public static string Spelling(FfiGroup g) => g switch
    {
        FfiGroup.Create => "create",
        FfiGroup.Edit => "edit",
        FfiGroup.Select => "select",
        FfiGroup.Move => "move",
        FfiGroup.Dates => "dates",
        FfiGroup.Tags => "tags",
        FfiGroup.Navigate => "navigate",
        FfiGroup.Window => "window",
    };

    public static string Spelling(FfiScope s) => s switch
    {
        FfiScope.TextEditing => "text_editing",
        FfiScope.Popover => "popover",
        FfiScope.List => "list",
        FfiScope.Window => "window",
    };

    public static string Spelling(FfiMilestone m) => m switch
    {
        FfiMilestone.M1 => "m1",
        FfiMilestone.M2 => "m2",
        FfiMilestone.M3 => "m3",
        FfiMilestone.V11 => "v1.1",
    };

    public static string Spelling(FfiFindKind k) => k switch
    {
        FfiFindKind.Todo => "todo",
        FfiFindKind.Heading => "heading",
        FfiFindKind.Project => "project",
        FfiFindKind.Area => "area",
    };

    public static string Spelling(FfiFindStart s) => s switch
    {
        FfiFindStart.OnDate => "on_date",
        FfiFindStart.Anytime => "anytime",
        FfiFindStart.Someday => "someday",
    };

    public static string Spelling(FfiFindSort s) => s switch
    {
        FfiFindSort.Title => "title",
        FfiFindSort.Start => "start",
        FfiFindSort.Reminder => "reminder",
        FfiFindSort.Deadline => "deadline",
        FfiFindSort.Completion => "completion",
        FfiFindSort.Creation => "creation",
        FfiFindSort.Modification => "modification",
        FfiFindSort.Random => "random",
    };
}
