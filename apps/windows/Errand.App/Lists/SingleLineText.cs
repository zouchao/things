// 只占一行的文字（N74）：放不下时末尾省略号，照 Things。省略号由控件画（TextTrimming），这里只管换行符：
// 标题里带着换行时，不能折行的文字框也会另起一行，画到下一行上。
// 移植自 apps/macos/Sources/ErrandList/SingleLineText.swift 的文字规则。
namespace Errand.App.Lists;

public static class SingleLineText
{
    /// 换行符逐个换成空格：长度不变，高亮的位置还对得上。
    public static string SingleLine(this string text) => string.Create(text.Length, text, (span, source) =>
    {
        for (var i = 0; i < span.Length; i++) span[i] = IsLineBreak(source[i]) ? ' ' : source[i];
    });

    /// LF、VT、FF、CR、NEL、行分隔符、段落分隔符。
    private static bool IsLineBreak(char c) => c is (>= '\n' and <= '\r') or '\u0085' or '\u2028' or '\u2029';
}
