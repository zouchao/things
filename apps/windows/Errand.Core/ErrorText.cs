// 错误码 → 界面文案（design.md §2 第 5 点：核心只给稳定错误码，文案在平台层）。
// 首批中英文；WinUI 应用接入资源系统（.resw）后迁过去，键名保持 error.<code>。
namespace Daybook.Core;

public static class ErrorText
{
    private static readonly Dictionary<string, string> En = new()
    {
        ["not_found"] = "That item no longer exists.",
        ["storage"] = "Daybook couldn't save to disk. Check free space and try again.",
        ["schema_too_new"] = "This library was created by a newer version of Daybook. Update the app to open it.",
        ["nothing_to_undo"] = "Nothing to undo.",
        ["nothing_to_redo"] = "Nothing to redo.",
        ["conflict"] = "This item was changed elsewhere. The latest version is now shown.",
        ["snapshot_invalid"] = "This backup can't be used. Your current data was not changed.",
        ["invalid_argument"] = "This action isn't possible here.",
        ["restore_target_missing"] = "The original list no longer exists. Choose where to put it back.",
        ["external_add_disabled"] = "Adding from other apps is turned off. Turn on Allow external add in Settings.",
    };

    private static readonly Dictionary<string, string> ZhHans = new()
    {
        ["not_found"] = "该项目已不存在。",
        ["storage"] = "无法写入磁盘。请检查剩余空间后重试。",
        ["schema_too_new"] = "这个资料库由更新版本的 Daybook 创建，请先升级应用。",
        ["nothing_to_undo"] = "没有可撤销的操作。",
        ["nothing_to_redo"] = "没有可重做的操作。",
        ["conflict"] = "该项目已在别处修改，现在显示的是最新内容。",
        ["snapshot_invalid"] = "这份备份无法使用，当前数据没有改动。",
        ["invalid_argument"] = "这里不能执行这个操作。",
        ["restore_target_missing"] = "原来的列表已不存在，请选择放回哪里。",
        ["external_add_disabled"] = "已关闭从其他应用添加。请在设置中打开「允许外部添加」。",
    };

    /// 中文界面（zh、zh-Hans、zh-CN 等简体）用中文表，其余用英文；缺键时回退英文，再缺显示错误码本身。
    public static string For(string code, string language)
    {
        var table = language.StartsWith("zh", StringComparison.OrdinalIgnoreCase)
                    && !language.Contains("Hant", StringComparison.OrdinalIgnoreCase) ? ZhHans : En;
        return table.TryGetValue(code, out var text) ? text : En.GetValueOrDefault(code, code);
    }

    public static bool Has(string code, string language) =>
        (language.StartsWith("zh", StringComparison.OrdinalIgnoreCase) ? ZhHans : En).ContainsKey(code);
}
