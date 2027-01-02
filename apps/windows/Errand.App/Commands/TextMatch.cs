// 名字匹配的折叠（N65）：快速查找的列表名、快速跳转名、别名，以及三个外部页的页内标题筛选用的都是这一套。
// 移植自 apps/macos/Sources/ErrandCommands/TextMatch.swift。那边两行调用 Foundation 的变换，.NET 没有对应接口，
// 这里按 Foundation 的实际输出重写：BMP 每个字符的结果与 Swift 相同（TextMatchTests 逐个比对）。
using System.Globalization;
using System.Text;

namespace Errand.App.Commands;

public static class TextMatch
{
    private const char HalfwidthVoiced = '\uFF9E', HalfwidthSemiVoiced = '\uFF9F';

    /// 折叠：全角／半角、大小写、重音。
    public static string Fold(string text)
    {
        var folded = new StringBuilder(text.Length);
        Rune? baseRune = null;
        foreach (var rune in text.EnumerateRunes())
        {
            var mark = IsMark(rune);
            if (mark && baseRune is { } previous && IsDroppedAfter(previous, rune)) continue;
            if (!mark) baseRune = rune;
            // 假名的浊点在宽度折叠之后是半角的那一个。
            if (rune.Value is 0x3099 or 0x309A && folded.Length > 0)
                folded.Append(rune.Value == 0x3099 ? HalfwidthVoiced : HalfwidthSemiVoiced);
            else
                Append(folded, rune);
        }
        return folded.ToString();
    }

    /// `needle` 要是已经折叠过的（`Fold(query)`）：包含匹配。按整个字符比（「ガ」不包含「カ」），空串不匹配。
    public static bool Matches(string title, string needle)
    {
        if (needle.Length == 0) return false;
        var text = Fold(title).Normalize(NormalizationForm.FormC);
        needle = needle.Normalize(NormalizationForm.FormC);
        var boundaries = StringInfo.ParseCombiningCharacters(text).Append(text.Length).ToHashSet();
        for (var at = text.IndexOf(needle, StringComparison.Ordinal); at >= 0; at = text.IndexOf(needle, at + 1, StringComparison.Ordinal))
            if (boundaries.Contains(at) && boundaries.Contains(at + needle.Length)) return true;
        return false;
    }

    private static void Append(StringBuilder folded, Rune rune)
    {
        var text = rune.ToString();
        if (rune.Value == 0xFFE3) text = "\u00AF"; // ￣：兼容分解会拆成空格加记号
        else if (IsWidthVariant(rune)) text = text.Normalize(NormalizationForm.FormKC);
        else if (folded.Length == 0 && rune.Value is HalfwidthVoiced or HalfwidthSemiVoiced)
            text = rune.Value == HalfwidthVoiced ? "\u3099" : "\u309A";
        else
        {
            var parts = text.Normalize(NormalizationForm.FormD).EnumerateRunes().ToArray();
            if (parts.Length == 2 && parts[1].Value is 0x3099 or 0x309A && HasHalfwidthForm(parts[0]))
                text = $"{parts[0]}{(parts[1].Value == 0x3099 ? HalfwidthVoiced : HalfwidthSemiVoiced)}";
            else if (IsAlphabetic(parts[0])) text = parts[0].ToString();
        }
        foreach (var part in text.EnumerateRunes()) folded.Append(FoldCase(part));
    }

    private static string FoldCase(Rune rune) =>
        MultiCharacterFolding.GetValueOrDefault(rune.Value)
        // 先大写再小写：ς → σ、ſ → s 也归到一起。U+1C80–1C88（古西里尔字形）Foundation 不折叠。
        ?? (rune.Value is >= 0x1C80 and <= 0x1C88 ? rune : NewerLowercase(Rune.ToLowerInvariant(Rune.ToUpperInvariant(rune)))).ToString();

    /// Unicode 16 新增的大小写对。.NET 在 Windows 上用系统自带的 ICU，版本较旧，不认识这些，
    /// 照 Mac 上 .NET（和 Foundation）的结果补上。
    private static Rune NewerLowercase(Rune rune) => rune.Value switch
    {
        0x1C89 => new Rune(0x1C8A),
        0xA7CB => new Rune(0x0264),
        0xA7CC or 0xA7CE or 0xA7D2 or 0xA7D4 or 0xA7DA => new Rune(rune.Value + 1),
        0xA7DC => new Rune(0x019B),
        >= 0x10D50 and <= 0x10D65 => new Rune(rune.Value + 0x20), // 加莱语
        >= 0x16EA0 and <= 0x16EB8 => new Rune(rune.Value + 0x1B), // 基兰提语
        _ => rune,
    };

    /// 大小写折叠后变成多个字符的（Unicode CaseFolding 的 F 类），.NET 只有逐字符的大小写转换。
    private static readonly Dictionary<int, string> MultiCharacterFolding = new()
    {
        [0x00DF] = "ss", [0x1E9E] = "ss", [0x0149] = "\u02BCn", [0x1E9A] = "a\u02BE", [0x0587] = "\u0565\u0582",
        [0xFB00] = "ff", [0xFB01] = "fi", [0xFB02] = "fl", [0xFB03] = "ffi", [0xFB04] = "ffl", [0xFB05] = "st", [0xFB06] = "st",
        [0xFB13] = "\u0574\u0576", [0xFB14] = "\u0574\u0565", [0xFB15] = "\u0574\u056B", [0xFB16] = "\u057E\u0576", [0xFB17] = "\u0574\u056D",
    };

    /// 半角片假名、全角字母等。半角浊点留着不换。
    private static bool IsWidthVariant(Rune rune) =>
        rune.Value is 0x3000 or (>= 0xFF01 and <= 0xFFEE) and not (HalfwidthVoiced or HalfwidthSemiVoiced);

    /// 有半角写法的片假名；ヰ、ヱ、ヽ 没有，它们的浊音字原样留着。
    private static bool HasHalfwidthForm(Rune rune) => rune.Value is >= 0x30A1 and <= 0x30FC and not (0x30F0 or 0x30F1);

    /// 拉丁、希腊、西里尔字母（和它们之前的符号），含带记号的预组合字符。
    private static bool IsAlphabetic(Rune rune) => rune.Value is < 0x0510 or (>= 0x1E00 and < 0x2000 and not (0x1FBF or 0x1FFE));

    private static bool IsMark(Rune rune) =>
        Rune.GetUnicodeCategory(rune) is UnicodeCategory.NonSpacingMark or UnicodeCategory.SpacingCombiningMark or UnicodeCategory.EnclosingMark;

    /// 拉丁、希腊、西里尔字母后面的记号都去掉；其他文字只去掉通用的重音，元音符号、声调是字的一部分，留着。
    private static bool IsDroppedAfter(Rune letter, Rune mark) =>
        IsAlphabetic(letter) || mark.Value is (>= 0x0300 and <= 0x036F) or (>= 0x0483 and <= 0x0487);
}
