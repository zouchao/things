// Jira 工单在列表里的样子（N51）。和日历事件一样是只读的外部数据：不入库、不能选、不能拖、不算进任何计数。
// 行照 Things 的只读事件行：左边状态色点＋工单号，再是灰色的摘要，最右边是到期（和任务行的截止日同一套说法）。
// 移植自 apps/macos/Sources/ErrandList/JiraRows.swift。
using Errand.App.Store;

namespace Errand.App.Lists;

/// 这次重查要显示的工单。默认是空的：没接 Jira 的列表照旧。
/// <param name="Issues">取回来的工单。</param>
/// <param name="IsEnabled">功能开没开（N65）：没开时这一页是引导去设置的空态，而不是「没有工单」。</param>
public sealed record JiraPresentation(IReadOnlyList<JiraIssue> Issues, bool IsEnabled = true)
{
    public static JiraPresentation Empty { get; } = new([]);
}

internal static class JiraRows
{
    /// 一段工单行。空的时候给一行空态文案：这一页永远不是「什么都没有的一片白」。
    public static IReadOnlyList<TaskListRow> Rows(IReadOnlyList<JiraIssue> issues, TaskSectionKind section, LocalDay today)
    {
        if (issues.Count == 0) return [TaskListRow.ForNotice("jira:empty", L10n.Text("jira.empty"), section)];
        return
        [
            .. issues.Select(issue =>
            {
                RowFormat.Deadline? deadline = issue.DueDate is { } due ? RowFormat.DeadlineText(due, today) : null;
                var spoken = L10n.Format("jira.issue.spoken", issue.Key, issue.Summary, issue.StatusName);
                return new TaskListRow($"jira:{issue.Key}", issue.Summary)
                {
                    Kind = TaskListRowKind.Jira, Section = section, Jira = issue, Deadline = deadline,
                    JiraSpoken = deadline is { Text: var text } ? L10n.Format("section.spoken_pair", spoken, text) : spoken,
                };
            }),
        ];
    }
}
