// N43：Find Items（Things 支持文章 9596775）和三条补齐的命令。规则全在核心的 find.rs / ops.rs，
// 这里只做类型转换：绝对时刻 ↔ 毫秒、提醒的本地墙上时间；标签名 → ID 由调用方先解析。
// 移植自 apps/macos/Sources/ErrandCoreStore/CoreTaskStore+Find.swift。
using System.Globalization;
using Errand.App.Store;
using Errand.Core;

namespace Errand.App.CoreStore;

public enum FindKind { Todo, Heading, Project, Area }

public enum FindStart { OnDate, Anytime, Someday }

/// 八种排序，都是升序，没有值的排在最后。
public enum FindSort { Title, Start, Reminder, Deadline, Completion, Creation, Modification, Random }

/// 绝对时刻的区间，两端都含；两端相同就是「等于这一刻」。
public sealed record InstantRange(DateTimeOffset? From = null, DateTimeOffset? To = null);

/// Find Items 的筛选。null 的字段不筛；标签给 ID。
public sealed record FindItemsQuery
{
    public FindKind? Kind { get; init; }
    public string? Title { get; init; }
    public string? Notes { get; init; }
    public string? ParentId { get; init; }
    public bool? IsInbox { get; init; }
    public FindStart? Start { get; init; }
    public LocalDay? StartDate { get; init; }
    /// 今晚（开始日是今天且标了今晚）。
    public bool? Evening { get; init; }
    /// 提醒的区间：核心里提醒是「开始日 + 本地时刻」，所以按本地墙上时间比较。
    public InstantRange? Reminder { get; init; }
    public LocalDay? Deadline { get; init; }
    public string? TagId { get; init; }
    /// 直接打上的或从领域、项目继承的（Things 的 All Matching Tags）。
    public string? AllMatchingTagId { get; init; }
    public ItemStatus? Status { get; init; }
    public InstantRange? Completion { get; init; }
    public bool? IsLogged { get; init; }
    public InstantRange? Creation { get; init; }
    public InstantRange? Modification { get; init; }
    public string? Id { get; init; }
    /// null 是库里的手动顺序。
    public FindSort? Sort { get; init; }
    /// 上限 500（Things 一样）。
    public int Limit { get; init; } = 500;
}

public sealed partial class CoreTaskStore
{
    /// 命中的 ID，顺序就是结果顺序。只读。
    public IReadOnlyList<string> FindItems(FindItemsQuery query) => Wrap(() => core.FindItems(FindInput(query)));

    /// 彻底删除这几项（Things 的 Delete Items › Delete Immediately）：项目连同子项、分组标题连同组里的项，
    /// 领域忽略。一步撤销（和清空垃圾箱一样）。
    public void DeleteForever(IReadOnlyList<string> ids) => Execute(new FfiCommand.DeleteForever([.. ids]));

    /// 改完成（取消）的时间：只改已关闭的项。日志按关闭日分组，所以这一项会挪到 `at` 那天的组里。
    public void SetCompletionDate(IReadOnlyList<string> ids, DateTimeOffset at) =>
        Execute(new FfiCommand.SetCompletionDate([.. ids], Milliseconds(at), LocalDay.Today(now: at).ToString()));

    /// 改创建时间：不影响任何分组。
    public void SetCreationDate(IReadOnlyList<string> ids, DateTimeOffset at) =>
        Execute(new FfiCommand.SetCreationDate([.. ids], Milliseconds(at)));

    /// 四舍五入到毫秒。
    internal static long Milliseconds(DateTimeOffset date) => date.AddTicks(TimeSpan.TicksPerMillisecond / 2).ToUnixTimeMilliseconds();

    /// 本地墙上时间 `YYYY-MM-DDTHH:MM`（定长，核心直接比字符串）。
    internal static string LocalStamp(DateTimeOffset date) => date.ToLocalTime().ToString("yyyy-MM-dd'T'HH:mm", CultureInfo.InvariantCulture);

    internal static FfiFindKind FindKindInput(FindKind kind) => kind switch
    {
        FindKind.Todo => FfiFindKind.Todo,
        FindKind.Heading => FfiFindKind.Heading,
        FindKind.Project => FfiFindKind.Project,
        FindKind.Area => FfiFindKind.Area,
    };

    internal static FfiFindStart FindStartInput(FindStart start) => start switch
    {
        FindStart.OnDate => FfiFindStart.OnDate,
        FindStart.Anytime => FfiFindStart.Anytime,
        FindStart.Someday => FfiFindStart.Someday,
    };

    internal static FfiFindSort FindSortInput(FindSort sort) => sort switch
    {
        FindSort.Title => FfiFindSort.Title,
        FindSort.Start => FfiFindSort.Start,
        FindSort.Reminder => FfiFindSort.Reminder,
        FindSort.Deadline => FfiFindSort.Deadline,
        FindSort.Completion => FfiFindSort.Completion,
        FindSort.Creation => FfiFindSort.Creation,
        FindSort.Modification => FfiFindSort.Modification,
        FindSort.Random => FfiFindSort.Random,
    };

    private static FfiFindQuery FindInput(FindItemsQuery q)
    {
        static TOut? Map<TIn, TOut>(TIn? value, Func<TIn, TOut> map) where TIn : struct where TOut : struct =>
            value is { } v ? map(v) : null;
        static string? Stamp(DateTimeOffset? date) => date is { } d ? LocalStamp(d) : null;
        return new FfiFindQuery(
            Kind: Map(q.Kind, FindKindInput), Title: q.Title, Notes: q.Notes, ParentId: q.ParentId,
            IsInbox: q.IsInbox, Start: Map(q.Start, FindStartInput), StartDate: q.StartDate?.ToString(), Evening: q.Evening,
            ReminderFrom: Stamp(q.Reminder?.From), ReminderTo: Stamp(q.Reminder?.To),
            Deadline: q.Deadline?.ToString(), Tag: q.TagId, AllMatchingTags: q.AllMatchingTagId, Status: Map(q.Status, StatusInput),
            CompletionFrom: Map(q.Completion?.From, Milliseconds), CompletionTo: Map(q.Completion?.To, Milliseconds),
            IsLogged: q.IsLogged,
            CreationFrom: Map(q.Creation?.From, Milliseconds), CreationTo: Map(q.Creation?.To, Milliseconds),
            ModificationFrom: Map(q.Modification?.From, Milliseconds), ModificationTo: Map(q.Modification?.To, Milliseconds),
            Id: q.Id, Sort: Map(q.Sort, FindSortInput), Limit: (uint)Math.Clamp(q.Limit, 0, 500));
    }
}
