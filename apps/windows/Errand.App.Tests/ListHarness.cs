using Errand.App.Lists;
using Errand.App.Store;

namespace Errand.App.Tests;

/// 控制器接在真实数据源上、画在假控件上，计时器由测试拨。列表测试都用它。
/// 对应 Mac 那边「真实 NSTableView、不上屏」的写法；键盘由命令 ID 代替（按键到命令的分派在 CommandRouter 里测）。
internal sealed class ListHarness : ITaskListView
{
    public ListHarness(ITaskStore store, ViewID view)
    {
        C = new TaskListController(store, view) { Schedule = Clock.Schedule };
        C.OnError = e => Errors.Add(e.Code);
        RowCount = C.Model.Rows.Count;
        C.View = this;
    }

    public TaskListController C { get; }
    public FakeClock Clock { get; } = new();
    public List<string> Errors { get; } = [];

    public TaskListModel Model => C.Model;
    public IEnumerable<string> RowIds => Model.Rows.Select(r => r.Id);
    /// 行的标题，分组标题前面带「#」。
    public IEnumerable<string> Titles => Model.Rows.Select(r => r.IsHeader ? $"#{r.Title}" : r.Title);
    /// 行的简写：# 分组标题，… 显示另外 N 项，~ 开关，[] 立即移入日志，@ 事件，J 工单，! 已移出；任务前有日期块时写成「[日期块] 标题」。
    public IEnumerable<string> Outline => Model.Rows.Select(r => r.Kind switch
    {
        TaskListRowKind.Header => $"#{r.Title}",
        TaskListRowKind.More => $"…{r.Title}",
        TaskListRowKind.Toggle => $"~{r.Title}",
        TaskListRowKind.LogNow => $"[{r.Title}]",
        TaskListRowKind.Event => $"@{r.Title}",
        TaskListRowKind.Jira => $"J{r.Title}",
        TaskListRowKind.Notice => $"!{r.Title}",
        _ => r.DateChip is { } chip ? $"[{chip}] {r.Title}" : r.Title,
    });
    public IEnumerable<string> TaskTitles => Model.TaskRows.Select(r => r.Title);
    public int Row(string id) => Model.Rows.Index().First(r => r.Item.Id == id).Index;
    public int HeadingRow(string heading) => Row($"header:heading:{heading}");
    public int RowTitled(string title) => Model.Rows.Index().First(r => r.Item.Title == title).Index;

    /// 点一下标题是 `title` 的开关。
    public void Press(string title) => C.Toggle(Model.Rows.First(r => r.Kind == TaskListRowKind.Toggle && r.Title == title));
    /// 一组标题读出来的话。
    public string Spoken(int row) => Model.Rows[row] is var r ? RowFormat.SpokenHeader(r.Section, r.Title, C.Today, r.SectionCount) : "";

    /// 在打开的卡片里打字。
    public void Type(string? title = null, string? notes = null) => C.EditDraft(Model.ExpandedId!, title, notes);

    /// 拖着第 `rows` 行放到 `row` 处：和控件一样，先问能不能放，再放下。
    public bool Drag(int[] rows, int row, bool on = false)
    {
        string[] ids = [.. rows.Select(i => Model.Rows[i].Id)];
        C.BeginDrag();
        var accepted = C.ValidateDrop(ids, row, on) is { } target && C.AcceptDrop(ids, target);
        C.EndDrag();
        return accepted;
    }

    // ITaskListView

    public int RowCount { get; private set; }
    public int Reloads { get; private set; }
    public List<(int[] Rows, bool Animated)> Removals { get; } = [];
    public List<int> Redrawn { get; } = [];
    public List<int> Resized { get; } = [];
    public int TitleFocused { get; private set; }
    public int ListFocused { get; private set; }
    public bool IsComposing { get; set; }

    public void Reload()
    {
        Reloads++;
        RowCount = Model.Rows.Count;
    }

    public void ReloadRows(IReadOnlyList<int> rows)
    {
        AssertRows(rows);
        Redrawn.AddRange(rows);
    }

    public void HeightChanged(int row)
    {
        AssertRows([row]);
        Resized.Add(row);
    }

    public void RemoveRows(IReadOnlyList<int> rows, bool animated)
    {
        Assert.Equal(rows.OrderDescending(), rows);
        Assert.All(rows, row => Assert.InRange(row, 0, RowCount - 1));
        RowCount -= rows.Count;
        Removals.Add(([.. rows], animated));
        Assert.Equal(Model.Rows.Count, RowCount);
    }

    public void ApplySelection() => AssertRows(C.SelectedRowIndexes);
    public void ScrollToRow(int row) => Scrolled = row;
    public int Scrolled { get; private set; }
    public void FocusList() => ListFocused++;
    public void FocusCardTitle(bool selectAll = false) => TitleFocused++;
    public void Announce(string text) => Assert.Equal(C.LastAnnouncement, text);
    public double NotesHeight(string notes) => Math.Min(notes.Split('\n').Length, TaskListModel.MaxNotesLines) * TaskListModel.NotesLineHeight;
    public int TagLines(IReadOnlyList<string> titles) => titles.Count == 0 ? 0 : 1;

    /// 控件的行数和模型一致时才能按下标画行：12-21、12-22 两次崩溃都是差了一行。
    private void AssertRows(IEnumerable<int> rows)
    {
        Assert.Equal(Model.Rows.Count, RowCount);
        Assert.All(rows, row => Assert.InRange(row, 0, RowCount - 1));
    }
}

/// 假的日历或 Teams：关着时没有事件，和真的服务一样。不出网、不碰系统日历。
internal sealed class FakeEvents : ICalendarEventsProviding
{
    private readonly Dictionary<ulong, Action> handlers = [];
    private ulong next = 1;

    public bool IsEnabled { get; set; } = true;
    public Dictionary<LocalDay, CalendarEvent[]> ByDay { get; } = [];
    public List<CalendarEvent> Opened { get; } = [];
    public int Opens { get; private set; }
    public int Subscribers => handlers.Count;

    public IReadOnlyList<CalendarEvent> Events(LocalDay day) => IsEnabled ? ByDay.GetValueOrDefault(day, []) : [];

    public ulong Subscribe(Action handler)
    {
        handlers[next] = handler;
        return next++;
    }

    public void Unsubscribe(ulong token) => handlers.Remove(token);
    public void Open(CalendarEvent calendarEvent) => Opened.Add(calendarEvent);
    public void DayListOpened() => Opens++;

    public void Changed()
    {
        foreach (var handler in handlers.Values.ToArray()) handler();
    }
}

internal sealed class FakeJira : IJiraIssuesProviding
{
    private readonly Dictionary<ulong, Action> handlers = [];
    private ulong next = 1;

    public bool IsEnabled { get; set; } = true;
    public JiraIssue[] Stored { get; set; } = [];
    public List<JiraIssue> Opened { get; } = [];
    public int Opens { get; private set; }
    public int Subscribers => handlers.Count;

    public IReadOnlyList<JiraIssue> Issues() => IsEnabled ? Stored : [];

    public ulong Subscribe(Action handler)
    {
        handlers[next] = handler;
        return next++;
    }

    public void Unsubscribe(ulong token) => handlers.Remove(token);
    public void Open(JiraIssue issue) => Opened.Add(issue);
    public void ListOpened() => Opens++;

    public void Changed()
    {
        foreach (var handler in handlers.Values.ToArray()) handler();
    }
}

/// 由测试拨的钟。
internal sealed class FakeClock
{
    private readonly List<Entry> entries = [];
    private TimeSpan now;

    public IDisposable Schedule(TimeSpan delay, Action action)
    {
        var entry = new Entry(this, now + delay, action);
        entries.Add(entry);
        return entry;
    }

    public void Advance(TimeSpan by)
    {
        now += by;
        while (entries.Where(e => e.Due <= now).MinBy(e => e.Due) is { } due)
        {
            entries.Remove(due);
            due.Action();
        }
    }

    public void Advance(double seconds) => Advance(TimeSpan.FromSeconds(seconds));

    private sealed class Entry(FakeClock clock, TimeSpan due, Action action) : IDisposable
    {
        public TimeSpan Due => due;
        public Action Action => action;
        public void Dispose() => clock.entries.Remove(this);
    }
}
