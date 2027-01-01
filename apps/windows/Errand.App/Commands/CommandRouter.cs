// 把按键、菜单点击接到 KeyDispatcher，再交给应用的命令处理器。
// 移植自 apps/macos/Sources/ErrandCommands/CommandMenu.swift 的 CommandRouter，去掉 AppKit 的事件监听和窗口归属。
namespace Errand.App.Commands;

/// 有自己快捷键的控件：备注，选中「显示更多」那一行的列表（N39）。焦点在它身上时，路由器先问它要不要这个键。
public interface ITextShortcutHandling
{
    /// 返回 true 表示已处理（按键被消费，不再分派给列表或窗口命令）。
    bool PerformTextShortcut(KeyChord chord);
}

/// <param name="dispatcher">分派器。</param>
/// <param name="context">当前焦点上下文。</param>
/// <param name="perform">执行一条命令（按命令 ID）。</param>
/// <param name="typeTravel">在列表里直接打字时打开快速查找，参数是打的字。</param>
/// <param name="beep">按了一条当前不可用的命令：提示音。</param>
public sealed class CommandRouter(
    KeyDispatcher dispatcher, Func<FocusContext> context, Action<string> perform, Action<string> typeTravel, Action? beep = null)
{
    /// 没有命令认领的 Alt、Ctrl+Alt 组合（列表或窗口焦点、不在组字和文本编辑里）：交给应用层，
    /// 按用户给标签定的快捷键开关（Alt）或筛选（Ctrl+Alt）标签（ui-design §7 标签分组）。返回 true 表示已消费。
    public Func<KeyPress, bool>? Unclaimed { get; set; }

    /// 当前有焦点、又有自己快捷键的控件（备注的 Markdown 格式）；没有为 null。
    public Func<ITextShortcutHandling?> Responder { get; set; } = () => null;

    /// 处理一次按键；返回 true 表示已消费。false 时按键原样留给输入法、文本框、弹窗或列表控件
    /// （文本框的撤销、拷贝等由 WinUI 控件自己处理，不用像 AppKit 那样转发标准动作）。
    public bool Route(KeyPress press)
    {
        var focus = context();
        // 备注有焦点：Markdown 格式键归备注，不是列表命令（J2）。组字时一律归输入法。
        if (!focus.IsComposing && Responder() is { } editor && editor.PerformTextShortcut(press.Chord)) return true;
        switch (dispatcher.Dispatch(press, focus))
        {
            case DispatchResult.Perform(var id, _):
                perform(id);
                return true;
            case DispatchResult.Disabled:
                beep?.Invoke();
                return true;
            case DispatchResult.TypeTravel(var text):
                typeTravel(text);
                return true;
            case DispatchResult.Unhandled when !focus.IsTextEditing && (press.Modifiers & (Modifiers.Alt | Modifiers.Win)) == Modifiers.Alt:
                return Unclaimed?.Invoke(press) ?? false;
            default:
                return false;
        }
    }

    public void PerformMenuCommand(string commandId)
    {
        if (IsMenuCommandEnabled(commandId)) perform(commandId);
    }

    public bool IsMenuCommandEnabled(string commandId) => dispatcher.DisabledReason(commandId, context()) is null;
}
