// 快速查找控制器：Ctrl+F / Type Travel 打开，异步调核心搜索，结果按请求序号交回模型。
// 视图由外壳（A2w）接：把文字变化、↑↓、Enter、Esc 转给这里，组字状态从输入框的 TextComposition 事件取。
// 移植自 apps/macos/Sources/ErrandQuickFind/QuickFindController.swift。
using Errand.App.Commands;

namespace Errand.App.QuickFind;

/// 标题搜索：领域、项目、分组标题、标签、任务。在后台线程调用，不阻塞主线程。
public delegate Task<IReadOnlyList<TaskHit>> TaskSearching(string query, CancellationToken cancellation);

/// <param name="localizer">界面语言。</param>
/// <param name="search">标题搜索。</param>
/// <param name="jump">跳过去。</param>
/// <param name="typedDay">输入的字是不是一个日期。</param>
/// <param name="isJumpAvailable">这个快速跳转现在该不该出现（N73：关掉的集成不出现）。</param>
/// <param name="jumpInNewWindow">Ctrl+Enter、Ctrl+点结果（M2，Things）：在新窗口跳过去。不传同 `jump`。</param>
public sealed class QuickFindController(
    Localizer localizer, TaskSearching search, Action<QuickFindDestination>? jump = null, Func<string, TypedDay?>? typedDay = null,
    Func<QuickJump, bool>? isJumpAvailable = null, Action<QuickFindDestination>? jumpInNewWindow = null)
{
    private CancellationTokenSource session = new();
    private readonly List<Task> inFlight = [];

    public QuickFindModel Model { get; } = new(localizer);
    public bool IsOpen { get; private set; }

    /// 搜索结果到了，画面要刷新。
    public event Action? ResultsChanged;

    /// 按现在的启用态重算快速跳转（N73）：每次打开、换字都问一遍；面板开着时集成被开关了，外面也调它。
    public void RefreshJumps()
    {
        if (isJumpAvailable is not null) Model.SetHiddenJumps(Enum.GetValues<QuickJump>().Where(jump => !isJumpAvailable(jump)));
    }

    /// Ctrl+F 传 null；Type Travel 传键入的第一个字符，填进查找框（§5.13）。
    public void Open(string? typing = null)
    {
        IsOpen = true;
        TextDidChange(typing ?? "", composing: false);
    }

    public void Close()
    {
        IsOpen = false;
        session.Cancel();
        session = new CancellationTokenSource();
        inFlight.Clear();
        Model.SetQuery("", composing: false);
    }

    public void TextDidChange(string text, bool composing)
    {
        RefreshJumps();
        if (Model.SetQuery(text, composing, composing ? null : typedDay?.Invoke(text)) is not { } request) return;
        inFlight.RemoveAll(task => task.IsCompleted);
        inFlight.Add(Run(request, session.Token));
    }

    /// 在主线程上调用；`await` 之后回到主线程（界面线程的 SynchronizationContext）。
    private async Task Run(QuickFindRequest request, CancellationToken cancellation)
    {
        IReadOnlyList<TaskHit>? hits = null;
        try
        {
            hits = await Task.Run(() => search(request.Query, cancellation), cancellation);
        }
        catch (Exception)
        {
            // 搜索失败和取消：下面按没有结果处理。
        }
        if (cancellation.IsCancellationRequested) return;
        if (hits is null) Model.SearchFailed(request);
        else Model.Receive(hits, request);
        ResultsChanged?.Invoke();
    }

    public void MoveSelection(int delta) => Model.MoveSelection(delta);

    /// Enter。组字期间返回 false，交给输入法选字；否则跳转并关闭。`inNewWindow`：Ctrl+Enter，在新窗口跳过去
    /// （继续搜索、快速跳转里的设置照旧在这个窗口）。
    public bool ReturnPressed(bool composing, bool inNewWindow = false)
    {
        if (Model.Confirm(composing) is not { } destination) return false;
        Close();
        (inNewWindow && OpensInNewWindow(destination) ? jumpInNewWindow ?? jump : jump)?.Invoke(destination);
        return true;
    }

    internal static bool OpensInNewWindow(QuickFindDestination destination) =>
        destination is not (QuickFindDestination.ContinueSearch or QuickFindDestination.Jump(QuickJump.Settings));

    /// 测试用：等已发出的搜索都处理完。
    internal Task Settle() => Task.WhenAll(inFlight.ToArray());
}
