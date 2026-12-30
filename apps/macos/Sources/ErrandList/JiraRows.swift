// Jira 工单在列表里的样子（N51）。和日历事件一样是只读的外部数据：不入库、不能选、不能拖、不算进任何计数。
// 这一页整页都是工单（侧边栏「Jira」，启用后才显示），行照 Things 的只读事件行量：
// 字号 13、行距 16（quickfind-lists-311.png，1px = 1pt），左边状态色点＋工单号，再是灰色的摘要，
// 最右边是到期（今天到期／已过期是红的，和任务行的截止日同一套说法）。

import ErrandCommands
import ErrandStore
import Foundation

/// 这次重查要显示的工单。默认是空的：没接 Jira 的列表照旧。
public struct JiraPresentation: Sendable {
    public var issues: [JiraIssue]
    /// 功能开没开（N65）：没开时这一页是引导去设置的空态，而不是「没有工单」。
    public var isEnabled: Bool

    public init(issues: [JiraIssue] = [], isEnabled: Bool = true) {
        self.issues = issues
        self.isEnabled = isEnabled
    }
}

enum JiraRows {
    /// 一段工单行。空的时候给一行空态文案（`.notice`）：这一页永远不是「什么都没有的一片白」。
    static func rows(_ issues: [JiraIssue], section: TaskSection.Kind, today: LocalDay) -> [TaskListModel.Row] {
        guard !issues.isEmpty else {
            var row = TaskListModel.Row(id: "jira:empty", title: L10n["jira.empty"])
            row.kind = .notice
            row.section = section
            return [row]
        }
        return issues.map { issue in
            var row = TaskListModel.Row(id: "jira:\(issue.key)", title: issue.summary)
            row.kind = .jira
            row.section = section
            row.jira = issue
            row.deadline = issue.dueDate.map { RowFormat.deadline($0, today: today) }
            var spoken = L10n.format("jira.issue.spoken", issue.key, issue.summary, issue.statusName)
            if let deadline = row.deadline { spoken = L10n.format("section.spoken_pair", spoken, deadline.text) }
            row.jiraSpoken = spoken
            return row
        }
    }
}