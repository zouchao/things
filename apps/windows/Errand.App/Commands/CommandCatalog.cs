// 命令目录的 C# 视图：读核心导出的 core/fixtures/commands/catalog.json（与 Mac 同一份）。
// 移植自 apps/macos/Sources/ErrandCommands/CommandCatalog.swift。
using System.Text.Json;
using System.Text.Json.Serialization;

namespace Errand.App.Commands;

/// 焦点上下文层，顺序即 ui-design.md §7 规则 1 的分派顺序。
public enum CommandScope
{
    TextEditing,
    Popover,
    List,
    Window,
}

/// <param name="Group">帮助面板与菜单的分组，资源键为 `group.{Group}`。</param>
/// <param name="IsEnabled">当期交付：放进菜单、帮助面板并绑定默认键。</param>
public sealed record CommandSpec(
    string Id,
    string ResourceKey,
    string Group,
    CommandScope Scope,
    bool Batch,
    bool RequiresSelection,
    string Requirement,
    string Milestone,
    [property: JsonPropertyName("enabled")] bool IsEnabled);

/// <param name="currentMilestone">当前阶段。</param>
/// <param name="commands">核心目录的顺序，即帮助面板和菜单的顺序。</param>
public sealed class CommandCatalog(string currentMilestone, IReadOnlyList<CommandSpec> commands)
{
    private readonly Dictionary<string, CommandSpec> byId = commands.ToDictionary(c => c.Id);

    public string CurrentMilestone { get; } = currentMilestone;
    public IReadOnlyList<CommandSpec> Commands { get; } = commands;

    public CommandSpec? this[string id] => byId.GetValueOrDefault(id);

    public static CommandCatalog Shared { get; } = Load();

    private static CommandCatalog Load()
    {
        var file = BundledJson.Load<File>("Catalog/catalog.json", new JsonSerializerOptions
        {
            PropertyNamingPolicy = JsonNamingPolicy.SnakeCaseLower,
            Converters = { new JsonStringEnumConverter(JsonNamingPolicy.SnakeCaseLower, allowIntegerValues: false) },
            // 目录少了字段就在启动时报错，不悄悄用默认值（同 Swift 的 Decodable）。
            RespectRequiredConstructorParameters = true,
            RespectNullableAnnotations = true,
        });
        return new CommandCatalog(file.CurrentMilestone, file.Commands);
    }

    private sealed record File(string CurrentMilestone, IReadOnlyList<CommandSpec> Commands);
}
