// 快速添加面板的状态机（design.md §4.5、ui-design §5.5、UX04）。移植自 apps/macos/Sources/ErrandPlatform/QuickAddState.swift。
// 不依赖窗口：面板控制器把显示请求、聚焦、输入、回车 / Ctrl+回车、Esc 和核心的返回结果交给它，按返回的动作操作窗口。
//
// 照 Things 的 Quick Entry：回车、Ctrl+回车保存并关闭；Esc 关掉并丢弃写的东西，不问；
// 开着时再按快捷键保存并关闭。草稿只活在面板开着的这一次里，不落盘。When（带提醒）、标签、清单和截止日规则同上。
using Errand.App.Platform.Models;

namespace Errand.App.Platform;

/// 草稿里的一个标签：库里已有的（Id），或在面板里新建、保存时才建的（Id 为 null）。
public sealed record QuickAddTag(string? Id, string Title);

/// 面板里正在写的一条任务。
public sealed record QuickAddDraft(string Title = "", string Notes = "")
{
    /// 用户撤回的识别片段（UX10），保存时按纯文本处理。
    public IReadOnlyList<string> Ignored { get; init; } = [];
    public When? When { get; init; }
    /// `HH:MM`，跟着 When。
    public string? Reminder { get; init; }
    public LocalDay? Deadline { get; init; }
    public IReadOnlyList<QuickAddTag> Tags { get; init; } = [];
    public IReadOnlyList<string> Checklist { get; init; } = [];

    /// 标题和备注都空：核心不建（只设了字段也不行）。
    internal bool HasNoText => Title.TrimmedWithNewlines().Length == 0 && Notes.TrimmedWithNewlines().Length == 0;

    /// 什么都没写、什么都没设。
    internal bool IsBlank =>
        HasNoText && When is null && Deadline is null && Tags.Count == 0 && Checklist.All(item => item.Trimmed().Length == 0);

    /// 交给核心的版本：标题和备注去掉首尾空白，空白的清单项丢掉。
    internal QuickAddDraft Trimmed => this with
    {
        Title = Title.TrimmedWithNewlines(),
        Notes = Notes.TrimmedWithNewlines(),
        Checklist = [.. Checklist.Select(item => item.Trimmed()).Where(item => item.Length > 0)],
    };

    /// 列表按内容比（record 默认按引用比）。
    public bool Equals(QuickAddDraft? other) =>
        other is not null
        && (Title, Notes, When, Reminder, Deadline) == (other.Title, other.Notes, other.When, other.Reminder, other.Deadline)
        && Ignored.SequenceEqual(other.Ignored) && Tags.SequenceEqual(other.Tags) && Checklist.SequenceEqual(other.Checklist);

    public override int GetHashCode() => HashCode.Combine(Title, Notes, When, Reminder, Deadline);
}

public abstract record QuickAddPhase
{
    public sealed record Hidden : QuickAddPhase;
    /// 已请求显示，输入框还没得到焦点。记下请求时刻用来测「到可输入」的耗时。
    public sealed record Opening(TimeSpan RequestedAt) : QuickAddPhase;
    public sealed record Editing : QuickAddPhase;
    /// 已把草稿交给核心，等它返回。期间再按回车不会重复创建。
    public sealed record Creating : QuickAddPhase;
}

public abstract record QuickAddEffect
{
    public sealed record None : QuickAddEffect;
    /// 显示面板、填入草稿（空的，或自动填充读到的）并聚焦输入框。
    public sealed record Show(QuickAddDraft Draft) : QuickAddEffect;
    /// 隐藏面板；写的东西已经清掉（Esc）或存好了。
    public sealed record Hide : QuickAddEffect;
    public sealed record Create(QuickAddDraft Draft) : QuickAddEffect;
    /// 创建失败：保留输入，显示错误（design.md §2.1「写入失败保留草稿和错误」）。
    public sealed record ShowError(string Message) : QuickAddEffect;
    /// 只设了 When、标签等，没有标题：不建，面板留着，焦点回标题。
    public sealed record NeedsTitle : QuickAddEffect;
}

public sealed class QuickAddState
{
    public QuickAddPhase Phase { get; private set; } = new QuickAddPhase.Hidden();
    public QuickAddDraft Draft { get; private set; } = new();

    /// 写了或设了什么（标题、备注或别的字段）。撤回过的识别片段总在标题里，不单独算。
    public bool HasDraft => !Draft.IsBlank;

    /// 全局快捷键。`prefill`：自动填充读到的内容。`time`：单调时钟的读数，只用来算耗时。
    /// 面板开着时再按：和 Things 一样保存这一条并关掉（和回车同一条路，空的直接关掉）。
    public QuickAddEffect RequestShow(TimeSpan time, QuickAddDraft? prefill = null)
    {
        switch (Phase)
        {
            case QuickAddPhase.Hidden:
                Draft = prefill ?? new QuickAddDraft();
                Phase = new QuickAddPhase.Opening(time);
                return new QuickAddEffect.Show(Draft);
            case QuickAddPhase.Creating:
                return new QuickAddEffect.None();
            default:
                return Submit();
        }
    }

    /// 输入框得到焦点。返回从请求显示到此刻的时间；不是一次新的显示时返回 null。
    public TimeSpan? DidFocusInput(TimeSpan time)
    {
        if (Phase is not QuickAddPhase.Opening(var requestedAt)) return null;
        Phase = new QuickAddPhase.Editing();
        return time - requestedAt;
    }

    /// 输入变化。撤回过、但已从标题里删掉的片段一并忘掉。
    public void Edit(string? title = null, string? notes = null)
    {
        if (title is not null)
            Draft = Draft with
            {
                Title = title,
                Ignored = [.. Draft.Ignored.Where(text => title.Contains(text, StringComparison.CurrentCultureIgnoreCase))],
            };
        if (notes is not null) Draft = Draft with { Notes = notes };
    }

    // 右下角四个图标设的值。
    public void SetWhen(When? when, string? reminder) => Draft = Draft with { When = when, Reminder = when is null ? null : reminder };
    public void SetDeadline(LocalDay? day) => Draft = Draft with { Deadline = day };
    public void SetTags(IReadOnlyList<QuickAddTag> tags) => Draft = Draft with { Tags = tags };
    public void SetChecklist(IReadOnlyList<string> items) => Draft = Draft with { Checklist = items };

    /// 用户点了一个高亮片段：按纯文本保留（UX10）。
    public void Revert(string text)
    {
        if (!Draft.Ignored.Contains(text)) Draft = Draft with { Ignored = [.. Draft.Ignored, text] };
    }

    /// 回车、Ctrl+回车、「保存」。空白草稿不建，直接隐藏。
    public QuickAddEffect Submit()
    {
        // Opening 只用来量「到可输入」的耗时；面板没成为前台窗口时它可能一直停在这里。
        // 用户已经在输入框里打字、按回车，就说明输入已经到了：按编辑中处理。
        if (Phase is QuickAddPhase.Opening) Phase = new QuickAddPhase.Editing();
        if (Phase is not QuickAddPhase.Editing) return new QuickAddEffect.None();
        if (Draft.IsBlank) return Close();
        if (Draft.HasNoText) return new QuickAddEffect.NeedsTitle();
        Phase = new QuickAddPhase.Creating();
        return new QuickAddEffect.Create(Draft.Trimmed);
    }

    public QuickAddEffect DidCreate() => Phase is QuickAddPhase.Creating ? Close() : new QuickAddEffect.None();

    public QuickAddEffect DidFailToCreate(string message)
    {
        if (Phase is not QuickAddPhase.Creating) return new QuickAddEffect.None();
        Phase = new QuickAddPhase.Editing();
        return new QuickAddEffect.ShowError(message);
    }

    /// Esc、「取消」：关掉并丢弃写的东西（Things：「dismisses the pop-over and discards what you've entered」）。
    public QuickAddEffect Cancel() => Phase is QuickAddPhase.Opening or QuickAddPhase.Editing ? Close() : new QuickAddEffect.None();

    private QuickAddEffect Close()
    {
        Draft = new QuickAddDraft();
        Phase = new QuickAddPhase.Hidden();
        return new QuickAddEffect.Hide();
    }
}
