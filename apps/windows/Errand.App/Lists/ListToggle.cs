// 移植自 apps/macos/Sources/ErrandList/TaskListModel.swift 的 ListToggle。
namespace Errand.App.Lists;

/// 列表里的「显示 / 隐藏…」开关（L3，Things）。
public enum ListToggle
{
    /// 项目、领域里以后的项：全局偏好，所有项目、领域共用。
    Later,
    /// 项目页最后的已归档任务。
    Logged,
    /// 某天里活动项目的某天任务。
    ActiveProjects,
}

public static class ListToggles
{
    extension(ListToggle toggle)
    {
        /// 记在 `expandedGroups` 里的名字。
        internal string Key => toggle switch
        {
            ListToggle.Later => "toggle:later",
            ListToggle.Logged => "toggle:logged",
            ListToggle.ActiveProjects => "toggle:active_projects",
        };

        internal string Title(bool open, int hidden) => toggle switch
        {
            ListToggle.Later => open ? L10n.Text("later.hide") : L10n.Format("later.show", hidden),
            ListToggle.Logged => L10n.Text(open ? "list.hide_logged_items" : "list.show_logged_items"),
            ListToggle.ActiveProjects => L10n.Text(open ? "list.hide_active_projects" : "list.show_active_projects"),
        };
    }
}
