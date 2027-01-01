// Foundation 的两个空白字符集（CharacterSet.whitespaces / .whitespacesAndNewlines）。
// 和 string.Trim() 只差一个零宽空格 U+200B：从网页拷来的站点、邮箱、ID 里常带着它，不去掉就连不上。
namespace Errand.App.Platform;

internal static class Whitespace
{
    /// `.trimmingCharacters(in: .whitespacesAndNewlines)`
    public static string TrimmedWithNewlines(this string text) => Trim(text, IsWhitespaceOrNewline);

    /// `.trimmingCharacters(in: .whitespaces)`：换行留着。
    public static string Trimmed(this string text) => Trim(text, IsWhitespace);

    internal static bool IsWhitespaceOrNewline(char c) => char.IsWhiteSpace(c) || c == '\u200B';

    internal static bool IsWhitespace(char c) =>
        IsWhitespaceOrNewline(c) && c is not ((>= '\n' and <= '\r') or '\u0085' or '\u2028' or '\u2029');

    private static string Trim(string text, Func<char, bool> drop)
    {
        int start = 0, end = text.Length;
        while (start < end && drop(text[start])) start++;
        while (end > start && drop(text[end - 1])) end--;
        return text[start..end];
    }
}
