// N42：小组件的 SwiftUI 视图，照 Things 的 Mac 桌面截图（things-widgets-mac-desktop.jpg）：
// 白底圆角（系统给），左上角彩色列表图标 + 粗体列表名；大尺寸右上角是粉色圆圈里的「今天到期数」
// 和灰色的总数；行是圆角方框复选框 + 标题，大尺寸标题下面一行灰色的所属；右边截止日（今天到期红字）；
// 大尺寸右下角一个蓝色圆形 ＋。图标用和应用同一套 Things 官方符号（ThingsSymbol / ListIcon）。

import AppKit
import ErrandCommands
import ErrandList
import ErrandStore
import SwiftUI
import WidgetKit

public struct ErrandWidgetView: View {
    private let content: WidgetContent
    private let plus: WidgetPlusButton

    public init(content: WidgetContent, plus: WidgetPlusButton = .inbox) {
        self.content = content
        self.plus = plus
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            header
            switch content.state {
            case .ready: rows
            case .empty: message(L10n["widget.empty"])
            case .unavailable: message(L10n["widget.unavailable"])
            }
            Spacer(minLength: 0)
        }
        .padding(content.size.padding)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .overlay(alignment: .bottomTrailing) {
            if content.size.showsPlusButton, plus != .hidden, content.state == .ready {
                Link(destination: plus.destination(content.selection)) { plusGlyph }
                    .padding(content.size.padding)
            }
        }
        .widgetBackground()
    }

    private var header: some View {
        HStack(spacing: 6) {
            headerIcon
            Text(content.title)
                .font(.system(size: content.size.titleFont, weight: .semibold))
                .foregroundStyle(Color(nsColor: Theme.fg))
                .lineLimit(1)
            Spacer(minLength: 4)
            // 读不到库时不画计数：那个 0 是「不知道」，不是「没有」。
            if content.size.showsCounts, content.state != .unavailable {
                if content.dueTodayCount > 0 { dueBadge }
                Text("\(content.totalCount)")
                    .font(.system(size: 13))
                    .foregroundStyle(Color(nsColor: Theme.fg2))
            }
        }
    }

    @ViewBuilder
    private var headerIcon: some View {
        switch content.icon {
        case .list(let icon): Image(nsImage: icon.image(size: 15, place: .content))
        case .tag:
            // Things 的标签符号不在官方符号包里（symbols/ 只有列表和行的那几个），用系统的外框标签。
            Image(systemName: "tag")
                .font(.system(size: 13))
                .foregroundStyle(Color(nsColor: Theme.fg2))
        }
    }

    /// 粉色圆圈里的红数字：今天到期或已过期的项数（Things 今天标题右边的那个）。
    private var dueBadge: some View {
        Text("\(content.dueTodayCount)")
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(Color(nsColor: Theme.deadlineText))
            .frame(width: 17, height: 17)
            .background(Circle().fill(Color(nsColor: Theme.duePill).opacity(0.22)))
    }

    private var rows: some View {
        VStack(alignment: .leading, spacing: content.size.showsSubtitles ? 7 : 9) {
            ForEach(content.rows) { row in
                Link(destination: content.selection.rowURL(row.id)) { self.row(row) }
                    .buttonStyle(.plain)
            }
        }
    }

    private func row(_ row: WidgetContent.Row) -> some View {
        HStack(alignment: .center, spacing: content.size.rowSpacing) {
            leading(row)
            if row.badge != .none { Image(nsImage: WidgetGlyph.badge(row.badge, size: 12)) }
            if let day = row.dayPrefix {
                Text(day)
                    .font(.system(size: content.size.metaFont))
                    .foregroundStyle(Color(nsColor: Theme.fg2))
                    .fixedSize()
            }
            VStack(alignment: .leading, spacing: 1) {
                Text(row.title)
                    .font(.system(size: content.size.rowFont))
                    .foregroundStyle(Color(nsColor: row.isCompleted ? Theme.textCompleted : Theme.fg))
                    .strikethrough(row.isCompleted, color: Color(nsColor: Theme.textCompleted))
                    .lineLimit(row.dayPrefix == nil ? 1 : 2)
                if let subtitle = row.subtitle {
                    Text(subtitle)
                        .font(.system(size: content.size.metaFont))
                        .foregroundStyle(Color(nsColor: Theme.fg2))
                        .lineLimit(1)
                }
            }
            Spacer(minLength: content.size == .small ? 0 : 4)
            if let checklist = row.checklist {
                Text(checklist)
                    .font(.system(size: 10))
                    .foregroundStyle(Color(nsColor: Theme.fg2))
            }
            if let deadline = row.deadline {
                HStack(spacing: 3) {
                    Image(nsImage: WidgetGlyph.flag(size: 9, urgent: deadline.urgent))
                    Text(deadline.text)
                        .font(.system(size: content.size.metaFont))
                        .foregroundStyle(Color(nsColor: deadline.urgent ? Theme.deadlineText : Theme.fg2))
                }
                .fixedSize()
            }
        }
    }

    /// 项目行是进度饼（没有复选框，Things 的中尺寸截图里就是这样），任务行是圆角方框。
    @ViewBuilder
    private func leading(_ row: WidgetContent.Row) -> some View {
        if row.isProject {
            Image(nsImage: WidgetGlyph.pie(fraction: row.progress ?? 0, size: 14))
        } else {
            RoundedRectangle(cornerRadius: 3.5, style: .continuous)
                .strokeBorder(Color(nsColor: Theme.controlBorder).opacity(0.75), lineWidth: 1.1)
                .frame(width: 13, height: 13)
        }
    }

    private func message(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 12))
            .foregroundStyle(Color(nsColor: Theme.fg2))
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.top, 2)
    }

    private var plusGlyph: some View {
        ZStack {
            Circle().fill(Color(nsColor: plus == .inbox ? Theme.listInbox : Theme.fg2))
            Image(systemName: "plus")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(Color(nsColor: Theme.onAccent))
        }
        .frame(width: 26, height: 26)
    }
}

/// ＋ 按钮（Things 文章 2803567 的 Plus Button）：藏起来、去收件箱（蓝色）、去当前列表（灰色）。
/// Errand 的 ＋ 打开应用里的那个列表，不直接建一条空白任务：`errand://add` 要求非空标题（见报告）。
public enum WidgetPlusButton: String, CaseIterable, Sendable {
    case hidden, inbox, list

    public func destination(_ selection: WidgetSelection) -> URL {
        self == .list ? selection.listURL : WidgetSelection(view: .inbox).listURL
    }
}

/// 小组件的底色。macOS 14 起 WidgetKit 要求用 containerBackground，13 上还是普通的 background。
private extension View {
    @ViewBuilder
    func widgetBackground() -> some View {
        if #available(macOS 14.0, *) {
            containerBackground(for: .widget) { Color(nsColor: Theme.bg) }
        } else {
            background(Color(nsColor: Theme.bg))
        }
    }
}

/// 位图图标：和应用用同一套符号与颜色 token，画的时候按当时的外观取色。
@MainActor
enum WidgetGlyph {
    static func badge(_ badge: WidgetBadge, size: CGFloat) -> NSImage {
        switch badge {
        case .none: NSImage()
        case .today: ThingsSymbol.today.image(size: size)
        case .evening: ThingsSymbol.evening.image(size: size)
        case .repeatTemplate, .repeatCopy: ThingsSymbol.repeat.image(size: size, tint: Theme.repeatCopyIcon)
        }
    }

    static func flag(size: CGFloat, urgent: Bool) -> NSImage {
        ThingsSymbol.deadline.image(size: size, tint: urgent ? Theme.deadlineIcon : Theme.fg2)
    }

    static func pie(fraction: Double, size: CGFloat) -> NSImage {
        NSImage(size: NSSize(width: size, height: size), flipped: false) { rect in
            ProgressPie.draw(fraction: fraction, color: Theme.projectContent, in: rect, dashed: false)
            return true
        }
    }
}
