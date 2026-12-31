// 使用教程（N70）：命令行 `errand` 与 `errand://` 链接的用法与参数，以及「外部添加」的安全说明。
// N73：教程按集成放——命令行／链接／外部添加三节归「外部添加」，Jira、Teams 各有自己的接入一节，日历没有。
// 入口在那个集成的标题区，打开一个文档窗口（不抢前台、可关），只显示它自己的节。
//
// **用法行不是文案，是代码**：`syntax` 原样照真实实现写，两种语言里一模一样，不翻译；
// 说明才走 Localizer。来源逐条核对（N70 的 UsageGuideTests 直接读这几份源码比对）：
// - 命令行：core/errand-cli/src/args.rs 的 `USAGE` 与每个动词真的允许的选项（`--json` 是全局的，
//   由 main.rs 处理，解析器统一忽略）；
// - 链接：core/errand-core/src/quick_entry.rs 的 `parse_url`（每个动作真的允许的参数）；
// - 内置列表名：views.rs 的 `is_special_list` ＋ lib.rs 的 `View::as_str`。
// `windows` 和 `copy` 解析器认得，但应用的链接入口答不了（只有命令行的 socket 答它们）：
// 所以它们只出现在命令行那一节，链接那一节的说明里点名。

import Foundation

public struct UsageGuide: Sendable {
    /// 一条命令行用法。`options` 是这条真的支持的选项名（不含 `--`，不含全局的 `json`）。
    public struct Command: Equatable, Sendable {
        public let syntax: String
        public let options: [String]
        public let detailKey: String

        public init(syntax: String, options: [String], detailKey: String) {
            self.syntax = syntax
            self.options = options
            self.detailKey = detailKey
        }
    }

    /// 一个 `errand://` 动作。`params` 是 `parse_url` 真的允许的参数名。
    public struct Action: Equatable, Sendable {
        public let name: String
        public let params: [String]
        public let syntax: String
        public let detailKey: String

        public init(name: String, params: [String], syntax: String, detailKey: String) {
            self.name = name
            self.params = params
            self.syntax = syntax
            self.detailKey = detailKey
        }
    }

    public struct Row: Equatable, Sendable {
        /// 用法原文（等宽显示、可选中拷贝）。
        public let syntax: String
        /// 本地化说明。
        public let detail: String
    }

    public struct Section: Equatable, Sendable {
        /// cli / url / external / jira / teams。
        public let id: String
        public let title: String
        public let note: String
        public let rows: [Row]
    }

    /// 全局选项：任何命令都能加，输出一行 JSON（main.rs 读，args.rs 忽略）。
    public static let globalOptions = ["json"]

    /// 内置列表的名字（`show <view>` 与 `show?view=`）：核心真的认的 13 个。
    /// 另外还认具体日期 `YYYY-MM-DD`（今天和以后；`-` 与 `_` 都认）。
    public static let views = ["inbox", "today", "upcoming", "anytime", "someday", "logbook", "trash",
                               "tomorrow", "deadlines", "repeating", "all_projects", "logged_projects", "notes"]

    /// 命令行：逐行照 `args.rs` 的 USAGE（help 不在 USAGE 里，解析器照样认）。
    public static let commands: [Command] = [
        Command(syntax: "errand add <title> [--when <text>] [--deadline <text>] [--list <name|id>] [--notes <text>] [--tags <a,b>] [--json]",
                options: ["when", "deadline", "list", "notes", "tags"], detailKey: "guide.cli.add"),
        Command(syntax: "errand show <inbox|today|upcoming|anytime|someday|logbook|trash|tomorrow|deadlines|repeating|all_projects|logged_projects|notes|YYYY-MM-DD> | errand show --id <uuid>",
                options: ["id"], detailKey: "guide.cli.show"),
        Command(syntax: "errand area rename <name|id> <new title> | errand area delete <name|id>",
                options: [], detailKey: "guide.cli.area"),
        Command(syntax: "errand area move <name|id> [--after <area>] [--before <area>]",
                options: ["after", "before"], detailKey: "guide.cli.area_move"),
        Command(syntax: "errand project move <name|id> [--area <area>, empty for none] [--after <project>] [--before <project>]",
                options: ["area", "after", "before"], detailKey: "guide.cli.project_move"),
        Command(syntax: "errand todo convert <id>",
                options: [], detailKey: "guide.cli.todo_convert"),
        Command(syntax: "errand windows [--json]",
                options: [], detailKey: "guide.cli.windows"),
        Command(syntax: "errand copy <text|json|link> <list, as in show> | errand copy <text|json|link> --id <uuid>",
                options: ["id"], detailKey: "guide.cli.copy"),
        Command(syntax: "errand help",
                options: [], detailKey: "guide.cli.help"),
    ]

    /// 链接：应用的 URL 入口真的答得了的七个动作（`windows`、`copy` 只有命令行答，见节说明）。
    public static let actions: [Action] = [
        Action(name: "add", params: ["title", "notes", "when", "deadline", "list", "tags"],
               syntax: "errand://add?title=<title>&when=<text>&deadline=<YYYY-MM-DD>&list=<name|id>&notes=<text>&tags=<a,b>",
               detailKey: "guide.url.add"),
        Action(name: "show", params: ["id", "view", "ids"],
               syntax: "errand://show?id=<uuid> | errand://show?view=<name> | errand://show?ids=<uuid,uuid>",
               detailKey: "guide.url.show"),
        Action(name: "rename-area", params: ["area", "title"],
               syntax: "errand://rename-area?area=<name|id>&title=<new title>",
               detailKey: "guide.url.rename_area"),
        Action(name: "delete-area", params: ["area"],
               syntax: "errand://delete-area?area=<name|id>",
               detailKey: "guide.url.delete_area"),
        Action(name: "reorder-area", params: ["area", "after", "before"],
               syntax: "errand://reorder-area?area=<name|id>&after=<area>&before=<area>",
               detailKey: "guide.url.reorder_area"),
        Action(name: "reorder-project", params: ["project", "area", "after", "before"],
               syntax: "errand://reorder-project?project=<name|id>&area=<area>&after=<project>&before=<project>",
               detailKey: "guide.url.reorder_project"),
        Action(name: "convert-todo", params: ["id"],
               syntax: "errand://convert-todo?id=<uuid>",
               detailKey: "guide.url.convert_todo"),
    ]

    /// 上手示例（原来摆在外部添加那一页的 monospace 行就是第一条）。同样是代码，不翻译。
    public static let examples = ["errand add \"Title\" --when fri", "errand show today", "errand copy text today"]

    /// Jira 接入（N73）：每一栏该填什么。值是给人照抄的，不翻译；对着 JiraPreferences.siteHost、
    /// JiraRestStore（token 不带 scope：带 scope 的只能走 api.atlassian.com，这里直接连站点）核对过。
    static let jira: [(syntax: String, detailKey: String)] = [
        ("https://id.atlassian.com/manage-profile/security/api-tokens", "guide.jira.token"),
        ("your-team.atlassian.net", "guide.jira.site"),
        ("you@example.com", "guide.jira.email"),
        ("assignee = currentUser() AND resolution = Unresolved ORDER BY due ASC", "guide.jira.jql_mine"),
        ("project = OPS AND statusCategory != Done ORDER BY updated DESC", "guide.jira.jql_project"),
    ]

    /// Teams 接入（N73）：Entra 应用注册。重定向 URI 和权限要和 OAuthConfig 一字不差（IntegrationsPageTests 核对）。
    static let teams: [(syntax: String, detailKey: String)] = [
        ("https://entra.microsoft.com", "guide.teams.register"),
        ("msauth.app.errand.dev://auth", "guide.teams.redirect"),
        ("openid profile offline_access Calendars.Read", "guide.teams.scopes"),
        ("Application (client) ID", "guide.teams.client_id"),
    ]

    public init() {}

    /// 某个集成的那几节，按给的顺序（N73）。
    public func sections(_ ids: [String], localizer: Localizer) -> [Section] {
        let all = sections(localizer: localizer)
        return ids.compactMap { id in all.first { $0.id == id } }
    }

    /// 全部的节：命令行、链接、外部添加的安全说明，加上 Jira、Teams 的接入。`show` 那两条把内置列表名附在说明后面。
    public func sections(localizer: Localizer) -> [Section] {
        let viewNames = Self.views.joined(separator: "  ")
        func detail(_ key: String) -> String {
            let text = localizer[key]
            return key.hasSuffix(".show") ? "\(text)\n\(viewNames)" : text
        }
        return [
            Section(id: "cli", title: localizer["guide.cli.title"], note: localizer["guide.cli.note"],
                    rows: Self.commands.map { Row(syntax: $0.syntax, detail: detail($0.detailKey)) }
                        + [Row(syntax: Self.examples.joined(separator: "\n"), detail: localizer["guide.cli.examples"])]),
            Section(id: "url", title: localizer["guide.url.title"], note: localizer["guide.url.note"],
                    rows: Self.actions.map { Row(syntax: $0.syntax, detail: detail($0.detailKey)) }),
            // 安全说明与设置 › 集成 › 外部添加那一页是同一份文案（同一个键）。
            Section(id: "external", title: localizer["guide.external.title"],
                    note: "\(localizer["settings.external_add.note"])\n\(localizer["guide.external.note"])",
                    rows: []),
            Section(id: "jira", title: localizer["guide.jira.title"], note: localizer["guide.jira.note"],
                    rows: Self.jira.map { Row(syntax: $0.syntax, detail: localizer[$0.detailKey]) }),
            Section(id: "teams", title: localizer["guide.teams.title"], note: localizer["guide.teams.note"],
                    rows: Self.teams.map { Row(syntax: $0.syntax, detail: localizer[$0.detailKey]) }),
        ]
    }
}