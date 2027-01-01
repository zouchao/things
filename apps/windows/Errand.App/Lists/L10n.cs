// 列表与侧边栏的界面文案：按资源键查 Localizer，回退规则同菜单。
// 默认跟随系统语言；测试固定成某种语言后再断言文案。
// 移植自 apps/macos/Sources/ErrandList/L10n.swift。
using System.Globalization;
using System.Text.RegularExpressions;
using Errand.App.Commands;

namespace Errand.App.Lists;

public static partial class L10n
{
    private static volatile Localizer current = Localizer.System;

    /// 当前语言。改它只影响之后生成的文案（已经画出来的行在下次重查时更新）。
    public static Localizer Current
    {
        get => current;
        set => current = value;
    }

    public static string Text(string key) => current[key];

    /// 带参数的文案，参数顺序与资源里的占位符一致。
    public static string Format(string key, params ReadOnlySpan<object> args) => Fill(current[key], args);

    /// 文案两端共用一份，占位符是 Mac 的写法：`%@`、`%d`、`%02d`、`%1$@`、`%%`。
    public static string Fill(string template, params ReadOnlySpan<object> args)
    {
        var values = args.ToArray();
        var next = 0;
        return Placeholder.Replace(template, match =>
        {
            if (match.Value == "%%") return "%";
            var index = match.Groups["position"] is { Success: true } position ? int.Parse(position.Value, CultureInfo.InvariantCulture) - 1 : next++;
            var text = Convert.ToString(values[index], CultureInfo.InvariantCulture) ?? "";
            return match.Groups["width"] is { Success: true } width ? text.PadLeft(int.Parse(width.Value, CultureInfo.InvariantCulture), '0') : text;
        });
    }

    [GeneratedRegex(@"%%|%(?:(?<position>\d+)\$)?(?:0(?<width>\d+))?[@d]")]
    private static partial Regex Placeholder { get; }
}
