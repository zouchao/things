// 移植自 apps/macos/Sources/ErrandSidebar/NewListMenu.swift 里不画界面的部分。
using Errand.App.Lists;

namespace Errand.App.Sidebar;

/// 侧边栏底栏「+ 新建列表」菜单的一行（N14）：执行哪个命令，用哪个侧边栏图标，标题和说明。
public sealed record NewListMenuRow(string Command, ListIcon Icon, string Title, string Detail)
{
    /// 新建项目、新建领域（标题和文件菜单里的命令同名）。
    public static IReadOnlyList<NewListMenuRow> Standard =>
    [
        new("project.create", ListIcon.Project, L10n.Text("command.project.create"), L10n.Text("sidebar.new_list.project_detail")),
        new("area.create", ListIcon.Area, L10n.Text("command.area.create"), L10n.Text("sidebar.new_list.area_detail")),
    ];
}
