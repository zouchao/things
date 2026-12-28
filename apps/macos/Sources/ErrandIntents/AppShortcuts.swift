// N41：Siri 短语（AppShortcutsProvider）。Things 的「Speaking to Siri」（2877019）给的例子是
// 「In Things, remind me to buy milk」「Show my Today list in Things」——都要带应用名。
// 这里每个动作给中英文两套短语，放在同一个 phrases 里：Siri 按用户说的语言匹配，不用 .lproj 短语表。
// 短语里只能插 AppEntity / AppEnum 参数（String 参数不行，元数据提取会报错）。
//
// 需要 macOS 14（Things 的快捷指令也是 macOS 14 起）；动作本身在 13 上照样能用。

import AppIntents

@available(macOS 14.0, *)
public struct ErrandAppShortcuts: AppShortcutsProvider {
    public static var shortcutTileColor: ShortcutTileColor { .blue }

    @AppShortcutsBuilder
    public static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: CreateToDoIntent(),
            phrases: [
                "Add a to-do in \(.applicationName)",
                "Add a to-do to \(\.$parent) in \(.applicationName)",
                "Remind me in \(.applicationName)",
                "在 \(.applicationName) 里新建任务",
                "在 \(.applicationName) 的 \(\.$parent) 里新建任务",
                "提醒我，记到 \(.applicationName)",
            ],
            shortTitle: LocalizedStringResource("intent.shortcut.create_todo", defaultValue: "Add To-Do"),
            systemImageName: "plus.circle")
        AppShortcut(
            intent: OpenListIntent(),
            phrases: [
                "Show \(\.$list) in \(.applicationName)",
                "Open \(\.$list) in \(.applicationName)",
                "在 \(.applicationName) 里显示 \(\.$list)",
                "打开 \(.applicationName) 的 \(\.$list)",
            ],
            shortTitle: LocalizedStringResource("intent.shortcut.open_list", defaultValue: "Open List"),
            systemImageName: "list.bullet")
        AppShortcut(
            intent: CreateToDoWithQuickEntryIntent(),
            phrases: [
                "Quick entry in \(.applicationName)",
                "在 \(.applicationName) 里快速添加",
            ],
            shortTitle: LocalizedStringResource("intent.shortcut.quick_entry", defaultValue: "Quick Entry"),
            systemImageName: "square.and.pencil")
        AppShortcut(
            intent: CreateProjectIntent(),
            phrases: [
                "Create a project in \(.applicationName)",
                "在 \(.applicationName) 里新建项目",
            ],
            shortTitle: LocalizedStringResource("intent.shortcut.create_project", defaultValue: "New Project"),
            systemImageName: "folder.badge.plus")
        AppShortcut(
            intent: FindItemsIntent(),
            phrases: [
                "Find items in \(.applicationName)",
                "在 \(.applicationName) 里查找",
            ],
            shortTitle: LocalizedStringResource("intent.shortcut.find", defaultValue: "Find Items"),
            systemImageName: "magnifyingglass")
        AppShortcut(
            intent: GetSelectedItemsIntent(),
            phrases: [
                "Get selected items from \(.applicationName)",
                "取 \(.applicationName) 里选中的项",
            ],
            shortTitle: LocalizedStringResource("intent.shortcut.get_selected", defaultValue: "Selected Items"),
            systemImageName: "checkmark.circle")
    }
}
