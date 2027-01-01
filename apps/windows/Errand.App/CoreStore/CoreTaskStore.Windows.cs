// N2：窗口布局存在核心的 window_state 表里（design.md §4.10），和 Mac 用同一套接口。
// 本机的界面状态：不进撤销栈、不发变更通知；存在库里，所以 ERRAND_DATA_DIR 的试用库各有各的布局。
// 移植自 apps/macos/Sources/ErrandCoreStore/CoreTaskStore+Windows.swift。
using Errand.App.Store;
using Errand.Core;

namespace Errand.App.CoreStore;

/// 窗口的位置和大小，单位由应用定（存进去什么读出来就是什么）。
public readonly record struct WindowFrame(double X, double Y, double Width, double Height);

/// 一个主窗口。
/// <param name="View">打开的列表。</param>
/// <param name="Frame">位置大小。</param>
/// <param name="Screen">屏幕的标识；屏幕不在了就是 null 或者认不出来，由应用换到别的屏幕。</param>
/// <param name="SidebarHidden">Slim Mode。</param>
/// <param name="SidebarWidth">侧边栏宽度。</param>
public sealed record SavedWindow(ViewID View, WindowFrame Frame, string? Screen, bool SidebarHidden, double SidebarWidth);

public sealed partial class CoreTaskStore
{
    /// 整体替换：`windows` 从后到前，前台窗口在最后。
    public void SaveWindowLayout(IReadOnlyList<SavedWindow> windows) => Wrap(() => core.SaveWindowLayout(
        [.. windows.Select(w => new FfiWindowState(
            w.View.ToString(), w.Frame.X, w.Frame.Y, w.Frame.Width, w.Frame.Height, w.Screen, w.SidebarHidden, w.SidebarWidth))]));

    /// 上次存下的布局。核心已经把不在了的列表换成今天；界面认不出的键也当今天。
    public IReadOnlyList<SavedWindow> WindowLayout() =>
        [.. Wrap(core.WindowLayout).Select(w => new SavedWindow(
            ViewID.Parse(w.View) ?? new ViewID.Today(), new WindowFrame(w.X, w.Y, w.Width, w.Height), w.Screen, w.SidebarHidden, w.SidebarWidth))];
}
