// 录入与外部入口（C2）：快速添加、Jump Start 输入框、多行粘贴、日期预览、`errand://` 和 CLI 的本地 socket。
// 解析与规则都在核心（nlp_date、quick_entry），这里只做类型转换：几个入口调同一个核心函数，所以同一输入得到同样的任务。
// 移植自 apps/macos/Sources/ErrandCoreStore/CoreTaskStore+Entry.swift。
using System.Globalization;
using System.Text.RegularExpressions;
using Errand.App.Store;
using Errand.Core;

namespace Errand.App.CoreStore;

/// 核心对一段输入的日期解析（预览用）。
/// <param name="Title">去掉识别片段后的标题。</param>
/// <param name="When">识别出的 When；没识别出为 null。`Anytime` 只在 Jump Start 里出现（"随时"、"anytime"）。</param>
/// <param name="ReminderTime">识别出的提醒 `HH:MM`。</param>
/// <param name="Spans">识别出的片段。</param>
/// <param name="Rejected">写法像日期但不存在（2 月 30 日，UX10）。</param>
public sealed record DatePreview(string Title, When? When, string? ReminderTime, ValueList<TextRange> Spans, ValueList<TextRange> Rejected);

/// `errand://` 的结果（Swift 的 URLOutcome）。
public closed record UrlOutcome
{
    public sealed record Created(string Id) : UrlOutcome;
    public sealed record ShowItem(string Id) : UrlOutcome;
    public sealed record ShowView(ViewID View) : UrlOutcome;
}

/// 应用持有的 CLI socket；`Dispose` 时关闭并删除 socket 文件。
public sealed class IpcServerHandle : IDisposable
{
    private readonly IpcServer server;

    internal IpcServerHandle(IpcServer server) => this.server = server;

    public void Dispose()
    {
        server.Stop();
        server.Dispose();
    }
}

public sealed partial class CoreTaskStore
{
    /// 快速添加：标题里的自然语言日期和时间由核心识别；`ignored` 是用户撤回的识别片段（按纯文本保存）。
    /// 没识别出日期时放进收件箱。返回新任务 ID。
    /// `list` 是快速添加里在移动菜单选的项目、领域或分组标题的 ID（I2）；null 是收件箱（有日期时按日期）。
    /// N19：面板里明确选的 `when`（`reminder` 是它的提醒）、`deadline`、已有标签 `tags`（ID）、新标签名 `newTags`
    /// 和清单项 `checklist` 一起交给核心的同一个命令：一次撤销。明确选了 `when` 时标题按原文保存，不再识别。
    public string QuickEntry(
        string title, string notes = "", IReadOnlyList<string>? ignored = null, string? list = null, When? when = null,
        string? reminder = null, LocalDay? deadline = null, IReadOnlyList<string>? tags = null,
        IReadOnlyList<string>? newTags = null, IReadOnlyList<string>? checklist = null) =>
        CreateItem(new FfiCommand.QuickEntry(
            title, notes, when is null ? null : WhenText(when, reminder), deadline?.ToString(), list, when is null,
            [.. ignored ?? []], [.. tags ?? []], [.. newTags ?? []], [.. checklist ?? []]));

    /// 选好的 When 写成核心 `parse_when` 认的文字：「2026-12-25 20:00」「tonight 20:00」「someday」。
    /// 今天的日期写成那一天（核心按它的今天判断是不是今天）。
    internal static string WhenText(When when, string? reminder)
    {
        var day = when switch
        {
            When.On(_, true) => "tonight",
            When.On(var date, false) => date.ToString(),
            When.Someday => "someday",
            When.Anytime or When.Inbox => "anytime",
        };
        return reminder is null ? day : $"{day} {reminder}";
    }

    /// 列表中粘贴多行（T26 前半句）：每行一个任务，去掉列表符号，归属 `view`；有 `after` 时依次放在它下面。
    /// 一个命令、一个撤销组。没有可建的行时返回空的、不进撤销栈。
    public IReadOnlyList<string> Paste(string text, ViewID view, string? after)
    {
        if (!view.AllowsCreate) throw StoreError.Invalid($"cannot paste into {view}");
        var outcome = Execute(new FfiCommand.CreateTodos(text, CreateTarget(view), Neighbour(after)));
        return outcome.Unchanged ? [] : outcome.Change.Ids;
    }

    /// 按核心时钟的今天解析输入，只读：快速添加和 Jump Start 边输入边预览。
    public DatePreview ParseDate(string text, IReadOnlyList<string>? ignored = null)
    {
        var p = Wrap(() => core.ParseDate(text, [.. ignored ?? []]));
        return new DatePreview(p.Title, p.When is { } when ? ParsedWhen(when, Today) : null, p.ReminderTime, Ranges(p.Spans), Ranges(p.Rejected));
    }

    private static ValueList<TextRange> Ranges(FfiSpan[] spans) => spans.Select(s => new TextRange((int)s.Start, (int)(s.End - s.Start))).ToValueList();

    /// When / 截止日输入框的候选（I3）。日月的先后跟着系统的区域设置（「10-3」在日在前的区域里是 3 月 10 日）。
    public IReadOnlyList<DateCandidate> DateCandidates(string text, bool deadline)
    {
        FfiDateCandidate[] list;
        try
        {
            list = Wrap(() => core.ParseDateCandidates(text, deadline ? FfiCandidateMode.Deadline : FfiCandidateMode.When, DayFirst));
        }
        catch (StoreError)
        {
            return [];
        }
        var today = Today;
        List<DateCandidate> candidates = [];
        foreach (var c in list)
            if (ParsedWhen(c.When, today) is { } when) candidates.Add(new DateCandidate(when, c.Time, Label(c.Label), c.Text, c.TimeIgnored));
        return candidates;
    }

    /// 日子解析不出来时是 null：预览当作没识别出，候选丢掉这一条。
    internal static When? ParsedWhen(FfiParsedWhen when, LocalDay today) => when switch
    {
        FfiParsedWhen.On(var date) => LocalDay.Parse(date) is { } day ? new When.On(day) : null,
        FfiParsedWhen.Evening => new When.On(today, true),
        FfiParsedWhen.Someday => new When.Someday(),
        FfiParsedWhen.Anytime => new When.Anytime(),
        _ => throw Unmapped(when),
    };

    internal static CandidateLabel Label(FfiCandidateLabel label) => label switch
    {
        FfiCandidateLabel.Today => new CandidateLabel.Today(),
        FfiCandidateLabel.Tomorrow => new CandidateLabel.Tomorrow(),
        FfiCandidateLabel.Evening => new CandidateLabel.Evening(),
        FfiCandidateLabel.Someday => new CandidateLabel.Someday(),
        FfiCandidateLabel.Anytime => new CandidateLabel.Anytime(),
        FfiCandidateLabel.Date => new CandidateLabel.Date(),
        FfiCandidateLabel.Offset(var count, var unit) => new CandidateLabel.Offset((int)count, OffsetUnit(unit)),
        _ => throw Unmapped(label),
    };

    /// `CandidateLabel.Offset` 的单位是字符串：这里是唯一的映射点。
    internal static string OffsetUnit(FfiOffsetUnit unit) => unit switch
    {
        FfiOffsetUnit.Day => "day",
        FfiOffsetUnit.Week => "week",
        FfiOffsetUnit.Month => "month",
        FfiOffsetUnit.Year => "year",
    };

    /// 快速查找里输入的日期打开哪一页（N34）：今天、明天是它们自己的列表；过去的日子和不是日期的字为 null。
    public ViewID? DayPage(string text) => Wrap(() => core.DayPage(text, DayFirst)) is { } page ? ViewID.Parse(page.View) : null;

    /// 「10-3」先读日还是先读月：跟随 Windows 当前用户的短日期格式（设置 › 时间和语言 › 语言和区域 › 区域格式），
    /// 用户改过的以改过的为准。和界面语言无关。
    ///
    /// - 从哪读：`CultureInfo.CurrentCulture`，没有另外赋值时就是系统的用户区域设置。每次解析都现读，不存。
    /// - 怎么注入：给 `CultureInfo.CurrentCulture` 赋值，没有别的开关。应用不要把它设成界面语言；
    ///   .NET 会缓存它，用户开着应用改了区域格式，由外壳调 `CultureInfo.CurrentCulture.ClearCachedData()`。
    /// - 测试：`using var _ = new CultureScope("en-GB");`。
    private static bool DayFirst => IsDayFirst(CultureInfo.CurrentCulture.DateTimeFormat.ShortDatePattern);

    /// 短日期格式里日（`d`、`dd`）在月前。星期（`ddd`、`dddd`）、引号里的字和转义的字符不算。
    internal static bool IsDayFirst(string pattern)
    {
        var fields = NotDayOrMonth.Replace(pattern, "");
        return fields.IndexOf('d') is >= 0 and var day && day < fields.IndexOf('M');
    }

    [GeneratedRegex("""'[^']*'|"[^"]*"|\\.|d{3,}""")]
    private static partial Regex NotDayOrMonth { get; }

    /// 外部入口。新建需要先打开「允许外部添加」，否则抛 `external_add_disabled`。
    public UrlOutcome OpenUrl(string url)
    {
        var outcome = Wrap(() => core.OpenUrl(url));
        return Outcome(outcome) ?? throw StoreError.Invalid($"unexpected url outcome {outcome}");
    }

    /// 界面没有要做的（改了一项、窗口、文字）和认不出的列表是 null。
    internal static UrlOutcome? Outcome(FfiUrlOutcome outcome) => outcome switch
    {
        FfiUrlOutcome.Created(var id) => new UrlOutcome.Created(id),
        FfiUrlOutcome.ShowItem(var id) => new UrlOutcome.ShowItem(id),
        FfiUrlOutcome.ShowView(var key) => ViewID.Parse(key) is { } view ? new UrlOutcome.ShowView(view) : null,
        FfiUrlOutcome.Changed or FfiUrlOutcome.Windows or FfiUrlOutcome.Text => null,
        _ => throw Unmapped(outcome),
    };

    /// 「允许外部添加」（设置 → 集成），默认关闭。
    public void SetExternalAddAllowed(bool allowed) => Wrap(() => core.SetExternalAddAllowed(allowed));

    public bool ExternalAddAllowed() => Wrap(core.ExternalAddAllowed);

    /// 在 `socket` 上服务 `errand` 命令行。已有一个 Errand 在服务同一个 socket 时抛 `already_running`。
    /// 请求在后台线程执行，变更切回主线程投递。
    /// `deadlineLabel` 是 `errand copy text` 里截止日期前面的字（N37），和「拷贝为纯文本」用同一个。
    /// `onOutcome`：每个成功请求的结果，在主线程上调用（C5：`errand show` 和第二个实例让应用显示主窗口）。
    public IpcServerHandle StartIpc(string socket, string deadlineLabel, Action<UrlOutcome>? onOutcome = null) => new(Wrap(() =>
        onOutcome is null
            ? core.StartIpc(socket, deadlineLabel)
            : core.StartIpcObserved(socket, new OutcomeBridge(main, onOutcome), deadlineLabel)));

    /// socket 线程上的回调 → 主线程。
    private sealed class OutcomeBridge(IMainThread main, Action<UrlOutcome> handler) : IpcObserver
    {
        public void OnOutcome(FfiUrlOutcome outcome)
        {
            if (Outcome(outcome) is { } result) main.Post(() => handler(result));
        }
    }
}
