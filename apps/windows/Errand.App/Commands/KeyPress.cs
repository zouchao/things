// 键盘输入的抽象：不依赖 WinUI 类型。VirtualKey → KeyPress 的转换在 WinUI 外壳里（A2w）。
// 对应 apps/macos/Sources/ErrandCommands/MacKeymap.swift 里的 Key / Modifiers / KeyChord。
namespace Errand.App.Commands;

public sealed record Key
{
    /// 字符键：按 US 布局去掉 Shift 之后的字符，字母一律小写（Shift+] 记作 "]" + Shift）。其他键为 null。
    public string? CharacterValue { get; }

    /// 帮助面板、工具提示里的写法。
    public string Display { get; }

    private Key(string display, string? character = null)
    {
        Display = display;
        CharacterValue = character;
    }

    public static Key Character(string character) => new(character.ToUpperInvariant(), character);

    public static readonly Key Return = new("Enter");
    public static readonly Key Escape = new("Esc");
    /// Windows 的 Delete 键。Mac 的 ⌫ 在列表里对应它（§7），在文本框里对应 Backspace。
    public static readonly Key Delete = new("Delete");
    public static readonly Key Backspace = new("Backspace");
    public static readonly Key Space = new("Space");
    public static readonly Key Tab = new("Tab");
    public static readonly Key Up = new("↑");
    public static readonly Key Down = new("↓");
    public static readonly Key Left = new("←");
    public static readonly Key Right = new("→");
}

[Flags]
public enum Modifiers
{
    None = 0,
    Ctrl = 1 << 0,
    Alt = 1 << 1,
    Shift = 1 << 2,
    Win = 1 << 3,
}

public readonly record struct KeyChord(Key Key, Modifiers Modifiers = Modifiers.None)
{
    /// Windows 的写法：Ctrl+Alt+Shift+X。帮助面板、工具提示、菜单都用它。
    public string Display
    {
        get
        {
            // Ctrl+Shift+/ 写作 Ctrl+?（ui-design.md §7）
            if (this == new KeyChord(Key.Character("/"), Modifiers.Ctrl | Modifiers.Shift)) return "Ctrl+?";
            var modifiers = Modifiers;
            return string.Join('+',
                new[] { Modifiers.Win, Modifiers.Ctrl, Modifiers.Alt, Modifiers.Shift }
                    .Where(m => modifiers.HasFlag(m)).Select(m => m.ToString()).Append(Key.Display));
        }
    }

    /// 不会是普通输入、也不归弹窗的组合（Mac：带 ⌘ 或 ⌃）。Ctrl、Win 一定是；Alt 看键：§7 把 Mac 的 ⌘←/⌘→ 换成
    /// Alt+←/→，把标签的 ⌃ + 键换成 Alt + 键，这些是；Alt+↑/↓ 一类对应 Mac 的 ⌥，不是。
    internal bool IsShortcut =>
        (Modifiers & (Modifiers.Ctrl | Modifiers.Win)) != 0
        || (Modifiers.HasFlag(Modifiers.Alt) && (Key.CharacterValue is not null || Key == Key.Left || Key == Key.Right));
}

/// <param name="Key">按下的键。</param>
/// <param name="Modifiers">修饰键。</param>
/// <param name="Text">按键产生的文字，Type Travel 用它；测试里可省略。</param>
public sealed record KeyPress(Key Key, Modifiers Modifiers = Modifiers.None, string? Text = null)
{
    public KeyChord Chord => new(Key, Modifiers);
}
