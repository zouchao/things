// ui-design.md §4.1 的语义颜色 token。组件只用这里的名字，不写颜色值；
// 浅色 / 深色随系统外观自动切换（NSColor 动态提供者）。

import AppKit
import ErrandStore

public enum Theme {
    public static let bg = token("bg", light: 0xFFFFFF, dark: 0x1E1F22)
    public static let sidebar = token("sidebar", light: 0xF4F5F7, dark: 0x26272B)
    public static let fg = token("fg", light: 0x1F2329, dark: 0xE6E7EA)
    public static let fg2 = token("fg-2", light: 0x585F6C, dark: 0xB5BAC5)
    /// 日历事件那一段的浅灰底（N45，list-today.jpg 量到 #F6F7F8）；深色比正文底稍亮一点。
    public static let eventBlock = token("event-block", light: 0xF6F7F8, dark: 0x26272B)
    /// 占位文字（空备注的「备注」、空标题）：比次要文字（fg-2，备注正文用）再淡一级，三档分得开。
    public static let textPlaceholder = token("text-placeholder", light: 0x9AA0AA, dark: 0x7A808C)
    public static let textCompleted = token("text-completed", light: 0x585F6C, dark: 0xB5BAC5)
    public static let line = token("line", light: 0xE7E8EC, dark: 0x34363B)
    public static let controlBorder = token("control-border", light: 0x737B88, dark: 0x9098A6)
    public static let accent = token("accent", light: 0x2159C2, dark: 0x92B6FF)
    public static let select = token("select", light: 0xE6EEFD, dark: 0x2C3A55)
    public static let today = token("today", light: 0xF5B700, dark: 0xF5C431)
    /// 今晚的月亮（J1：浅色是 Things 官方符号的颜色）。
    public static let evening = token("evening", light: 0x80A4D6, dark: 0x92B2E0)
    public static let deadlineIcon = token("deadline-icon", light: 0xE5484D, dark: 0xF26D71)
    public static let deadlineText = token("deadline-text", light: 0xB52935, dark: 0xFF999C)
    public static let someday = token("someday", light: 0xB89A6A, dark: 0xC9AE82)
    public static let logbook = token("logbook", light: 0x3BA55C, dark: 0x5CC37A)
    /// Jump Start 里键盘 / 鼠标选中的那一行或那一天（Things 是实心蓝底白字）。
    public static let pickerSelection = token("picker-selection", light: 0x2F6FDE, dark: 0x3A73D9)
    /// 弹窗顶上的输入框、快速查找里选中的一行（N38，quickfind-mac-poster.jpg）。
    public static let panelField = token("panel-field", light: 0xD3DAE4, dark: 0x4A4E55)
    public static let findSelection = token("find-selection", light: 0xBAD1FB, dark: 0x34507F)
    /// 标签筛选条：选中的一项是实心灰胶囊（Things 的「All」），悬停的一项是灰色描边胶囊。
    public static let filterPill = token("filter-pill", light: 0xA3A8B1, dark: 0x5C6069)
    public static let onFilterPill = token("on-filter-pill", light: 0xFFFFFF, dark: 0xF2F3F5)
    public static let filterPillOutline = token("filter-pill-outline", light: 0xC9CDD3, dark: 0x4C4F56)
    /// 侧边栏（H2，Things）：选中行是圆角灰底，不是蓝色；项目饼图和计数是灰色；今天到期数是红色小块。
    public static let sidebarSelection = token("sidebar-selection", light: 0xDDDFE3, dark: 0x3A3C42)
    public static let pie = token("pie", light: 0x9EA3AC, dark: 0x8C919B)
    public static let duePill = token("due-pill", light: 0xE8475B, dark: 0xE5566A)
    /// 卡片里的标签胶囊（H3，Things）：实心浅绿底、深绿字。列表行上的标签仍是灰色描边。
    public static let cardTagPill = token("card-tag-pill", light: 0xCDE8D3, dark: 0x2D4A36)
    public static let onCardTagPill = token("on-card-tag-pill", light: 0x2E6B3E, dark: 0xA6DDB3)
    /// 列表图标（I1，Things 的彩色图标，sidebar-icons-colored.jpg）：每个列表一个主色，深色下略亮。
    /// J1：浅色是 Things 官方符号的颜色（docs/things-reference/README.md §「Official Things symbols」）。
    public static let listInbox = token("list-inbox", light: 0x1BADF8, dark: 0x3DB8F9)
    public static let listToday = token("list-today", light: 0xFFD400, dark: 0xFFD91F)
    public static let listUpcoming = token("list-upcoming", light: 0xFF3370, dark: 0xFF5687)
    public static let listAnytime = token("list-anytime", light: 0x39A89D, dark: 0x4DBCB0)
    public static let listSomeday = token("list-someday", light: 0xCCBF7E, dark: 0xD6CA8E)
    public static let listLogbook = token("list-logbook", light: 0x4CBF60, dark: 0x5FCA72)
    public static let listTrash = token("list-trash", light: 0x8E939C, dark: 0x9EA3AC)
    /// 「笔记」（N34，Errand 自己的列表）：Things 没有这个颜色，取一个别的列表没用过的橙色。
    public static let listNotes = token("list-notes", light: 0xF0923B, dark: 0xF5A75C)
    /// 「Jira」（N51，Errand 自己的列表）：Things 没有外部工单列表，取 Jira 自己的蓝（#2684FF），
    /// 和别的列表图标两两分得开；深色下提亮。
    public static let listJira = token("list-jira", light: 0x2684FF, dark: 0x4C9AFF)
    /// 「Teams」（N65，Errand 自己的列表）：Teams 紫，和会议行上那个日历颜色同一个
    /// （GraphCalendar.color = 0.38/0.40/0.78 ≈ #6166C7）；深色下提亮。
    public static let listTeams = token("list-teams", light: 0x6166C7, dark: 0x8A8FE0)
    /// 「日历」（N65，Errand 自己的列表）：Apple「日历」自己的红，和计划的粉、截止日的红都分得开；深色下提亮。
    public static let listCalendar = token("list-calendar", light: 0xE03B30, dark: 0xFF6F66)
    /// 工单行左边的状态色点，按 Jira 的 statusCategory 取色（new / indeterminate / done）：
    /// 待办是中性灰蓝、进行中是蓝、完成是绿（Jira 自己的三档）。
    public static let jiraStatusNew = token("jira-status-new", light: 0x6B778C, dark: 0x8C9BAB)
    public static let jiraStatusDoing = token("jira-status-doing", light: 0x0052CC, dark: 0x579DFF)
    public static let jiraStatusDone = token("jira-status-done", light: 0x00875A, dark: 0x4BCE97)
    /// 领域的立方体：Things 的单色符号（#414750），侧边栏和分组标题上看起来是中灰，深色下提亮。
    public static let listArea = token("list-area", light: 0x868B94, dark: 0xA7ACB5)
    /// 内容区（列表标题、分组标题、所有项目、移动菜单）里的领域和项目（K3，all-projects-mac.jpg）：
    /// 领域是绿色立方体、项目是蓝色进度饼（项目里的分组标题同一个蓝色，N29）；侧边栏里仍是上面的灰色（listArea、pie）。颜色取自 Things 截图。
    public static let areaContent = token("area-content", light: 0x6FA88F, dark: 0x7FC0A2)
    public static let projectContent = token("project-content", light: 0x2457A6, dark: 0x6F9BE8)
    /// 「所有项目」行标题后面未完成数的描边小框（Things 的浅灰框、灰字）。
    public static let countBox = token("count-box", light: 0xC6C6C8, dark: 0x5A5D63)
    /// 实心强调色上的文字。
    public static let onAccent = token("on-accent", light: 0xFFFFFF, dark: 0xFFFFFF)
    /// 重复模板标题前的循环箭头（I4，Things 的蓝色 circle-arrow，repeating-list-mac.jpg）。
    public static let repeatArrow = token("repeat-arrow", light: 0x3A6FD8, dark: 0x7FA6F2)
    /// N13：模板、计划里的期次标题前的徽章（Things 3.23：浅蓝圆底上的深蓝箭头，repeating-list-323.png 取色
    /// #CCDFFF / #1C60C2）。深色下圆底变暗、箭头变亮。
    public static let repeatBadge = token("repeat-badge", light: 0xCCDFFF, dark: 0x2C3F63)
    public static let onRepeatBadge = token("on-repeat-badge", light: 0x1C60C2, dark: 0x9DBEFF)
    /// N13：生成的副本标题前的小灰箭头（Things 3.23「a little grey repeat icon」）。
    public static let repeatCopyIcon = token("repeat-copy-icon", light: 0x8A909A, dark: 0x9298A3)
    /// 「重复」列表行首的日期块（Things 的灰底「Sep 2」「Thu」）。
    public static let dateChip = token("date-chip", light: 0xE9EBEE, dark: 0x383A40)
    public static let onDateChip = token("on-date-chip", light: 0x6B717C, dark: 0xB5BAC5)
    /// 备注 Markdown（J2）：语法字符（`#`、`**`、列表符号）比正文淡、仍看得见；高亮是淡黄底（Things 的 ::高亮::），
    /// 行内代码、代码块是浅灰底，引用是次要文字色。
    public static let markdownSyntax = token("markdown-syntax", light: 0x9AA0AA, dark: 0x7F8590)
    public static let markdownHighlight = token("markdown-highlight", light: 0xFCEFA1, dark: 0x5C4F14)
    public static let markdownCode = token("markdown-code", light: 0xF0F1F3, dark: 0x2E3035)
    public static let markdownQuote = token("markdown-quote", light: 0x6B717C, dark: 0xA3A8B2)

    /// §4.2 字体层级。用系统字体，中文自动回退到苹方。
    public enum Font {
        public static var title: NSFont { NSFont.systemFont(ofSize: 23, weight: .semibold) }
        public static var heading: NSFont { NSFont.systemFont(ofSize: 14, weight: .bold) }
        public static var body: NSFont { NSFont.systemFont(ofSize: 14) }
        public static var meta: NSFont { NSFont.systemFont(ofSize: 12) }
        /// 侧边栏（Things：13pt，领域名加粗）。
        public static var sidebar: NSFont { NSFont.systemFont(ofSize: 13) }
        public static var sidebarArea: NSFont { NSFont.systemFont(ofSize: 13, weight: .semibold) }
    }

    private static func token(_ name: String, light: UInt32, dark: UInt32) -> NSColor {
        NSColor(name: NSColor.Name("errand.\(name)")) { appearance in
            let isDark = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            return rgb(isDark ? dark : light)
        }
    }

    /// 日历自己的颜色（N45）：事件行左边的时间和全天的小竖条。深色里往白里调三成，
    /// 否则日历的深色（深红、深蓝）在深底上看不清。Things 深色下也提亮，具体算法未知，这一步是 Errand 自己的。
    public static func calendarInk(_ color: CalendarColor) -> NSColor {
        NSColor(name: nil) { appearance in
            let raw = NSColor(srgbRed: color.red, green: color.green, blue: color.blue, alpha: 1)
            guard appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua else { return raw }
            return raw.blended(withFraction: 0.3, of: .white) ?? raw
        }
    }

    /// 工单状态类别（Jira 的 statusCategory.key）对应的色点颜色；不认识的类别按待办算。
    public static func jiraStatus(_ category: String) -> NSColor {
        switch category {
        case "indeterminate": jiraStatusDoing
        case "done": jiraStatusDone
        default: jiraStatusNew
        }
    }

    static func rgb(_ hex: UInt32) -> NSColor {
        NSColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
                blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
    }
}

/// 背景跟着外观走的视图。`layer.backgroundColor = color.cgColor` 只在那一刻按当时的外观解析一次，
/// 切深色 / 浅色后不会更新；这里在 `updateLayer`（外观变化时 AppKit 会调用）里重新解析。
public final class ThemedBackgroundView: NSView {
    public var color: NSColor { didSet { needsDisplay = true } }

    public init(color: NSColor) {
        self.color = color
        super.init(frame: .zero)
        wantsLayer = true
        layerContentsRedrawPolicy = .onSetNeedsDisplay
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    public override var wantsUpdateLayer: Bool { true }

    public override func updateLayer() {
        var resolved = color.cgColor
        effectiveAppearance.performAsCurrentDrawingAppearance { resolved = color.cgColor }
        layer?.backgroundColor = resolved
    }

    public override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }
}
