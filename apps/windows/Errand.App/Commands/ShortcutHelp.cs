// 帮助面板（Ctrl+?，UI14）、工具提示和底部工具栏（ui-design.md §5.12、UI16）：
// 与菜单读同一份命令目录、同一张键位表和同一个 Localizer。
// 移植自 apps/macos/Sources/ErrandCommands/ShortcutHelp.swift。
namespace Errand.App.Commands;

public sealed class ShortcutHelp(CommandCatalog catalog, WindowsKeymap keymap)
{
    /// <param name="CommandId">命令 ID。</param>
    /// <param name="Title">命令名。</param>
    /// <param name="Keys">显示用键位，第一个是主键位；没有默认键位为空。</param>
    public sealed record Row(string CommandId, string Title, IReadOnlyList<string> Keys);

    public sealed record Section(string Group, string Title, IReadOnlyList<Row> Rows);

    /// 已启用的命令，按目录顺序分组；后续阶段的命令随功能注册后自动出现（UI07）。
    public IReadOnlyList<Section> Sections(Localizer localizer) =>
    [
        .. catalog.Commands.Where(c => c.IsEnabled).GroupBy(c => c.Group).Select(group => new Section(
            group.Key,
            localizer[$"group.{group.Key}"],
            [.. group.Select(c => new Row(c.Id, localizer[c.ResourceKey], [.. keymap.Binding(c.Id)?.Chords.Select(k => k.Display) ?? []]))])),
    ];

    /// "快速查找 (Ctrl+F)"；没有键位时只有名称。
    public string Tooltip(string commandId, Localizer localizer)
    {
        if (catalog[commandId] is not { } spec) return commandId;
        var title = localizer[spec.ResourceKey];
        return keymap.Binding(commandId) is { } binding ? $"{title} ({binding.Chords[0].Display})" : title;
    }
}

/// 底部工具栏（ui-design.md §5.12）。置灰的按钮保留位置，只有分组标题按钮按视图出现。
public sealed class BottomToolbar(KeyDispatcher dispatcher)
{
    /// <param name="CommandId">命令 ID。</param>
    /// <param name="IsEnabled">可不可用。</param>
    /// <param name="Tooltip">工具提示，带键位。</param>
    /// <param name="DisabledReason">置灰时的原因文案，读屏和提示用。</param>
    public sealed record Button(string CommandId, bool IsEnabled, string Tooltip, string? DisabledReason);

    public static IReadOnlyList<string> CommandIds { get; } =
        ["todo.create", "heading.create", "when.jump_start", "todo.move", "nav.quick_find"];

    public IReadOnlyList<Button> Buttons(FocusContext context, Localizer localizer)
    {
        var help = new ShortcutHelp(dispatcher.Catalog, dispatcher.Keymap);
        return
        [
            .. from id in CommandIds
               where id != "heading.create" || context.View == ListKind.Project
               let reason = dispatcher.DisabledReason(id, context)
               select new Button(id, reason is null, help.Tooltip(id, localizer), reason is { } r ? localizer[r.ResourceKey] : null),
        ];
    }
}
