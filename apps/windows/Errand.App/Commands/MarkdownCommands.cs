// 备注里的 Markdown 格式（J2、T30，Things 的 Markdown Guide 和快捷键表「Style text with Markdown」）。
// 不是核心命令：它们只改正在编辑的备注文字，不进命令目录、撤销栈是文本框自己的。备注有焦点时，
// 它们的键先交给备注（ITextShortcutHandling）。Mac 的键位不搬过来，Windows 的由外壳（A2w）定。
// 移植自 apps/macos/Sources/ErrandCommands/MarkdownCommands.swift。
namespace Errand.App.Commands;

public enum MarkdownAction
{
    Heading1, Heading2, Heading3, Heading4, Heading5, Heading6,
    Bold, Italic, Highlight, Strike,
    Quote, BulletList, NumberedList, TaskList, CompleteTask, CancelTask,
    Code, CodeBlock, Link,
    Indent, Outdent,
}

public static class MarkdownActions
{
    /// 菜单分组（之间放分隔线）：标题、行内样式、块和列表、代码和链接、缩进。
    public static IReadOnlyList<IReadOnlyList<MarkdownAction>> MenuGroups { get; } =
    [
        [
            MarkdownAction.Heading1, MarkdownAction.Heading2, MarkdownAction.Heading3,
            MarkdownAction.Heading4, MarkdownAction.Heading5, MarkdownAction.Heading6,
        ],
        [MarkdownAction.Bold, MarkdownAction.Italic, MarkdownAction.Highlight, MarkdownAction.Strike],
        [
            MarkdownAction.Quote, MarkdownAction.BulletList, MarkdownAction.NumberedList,
            MarkdownAction.TaskList, MarkdownAction.CompleteTask, MarkdownAction.CancelTask,
        ],
        [MarkdownAction.Code, MarkdownAction.CodeBlock, MarkdownAction.Link],
        [MarkdownAction.Indent, MarkdownAction.Outdent],
    ];

    extension(MarkdownAction action)
    {
        public string Id => action switch
        {
            <= MarkdownAction.Heading6 => $"heading{action - MarkdownAction.Heading1 + 1}",
            MarkdownAction.Bold => "bold",
            MarkdownAction.Italic => "italic",
            MarkdownAction.Highlight => "highlight",
            MarkdownAction.Strike => "strike",
            MarkdownAction.Quote => "quote",
            MarkdownAction.BulletList => "bullet_list",
            MarkdownAction.NumberedList => "numbered_list",
            MarkdownAction.TaskList => "task_list",
            MarkdownAction.CompleteTask => "complete_task",
            MarkdownAction.CancelTask => "cancel_task",
            MarkdownAction.Code => "code",
            MarkdownAction.CodeBlock => "code_block",
            MarkdownAction.Link => "link",
            MarkdownAction.Indent => "indent",
            MarkdownAction.Outdent => "outdent",
        };

        /// 菜单项的标识符和文案键。
        public string ResourceKey => $"markdown.{action.Id}";

        public static MarkdownAction? Parse(string id) =>
            Enum.GetValues<MarkdownAction>().Where(a => a.Id == id).Cast<MarkdownAction?>().FirstOrDefault();
    }
}
