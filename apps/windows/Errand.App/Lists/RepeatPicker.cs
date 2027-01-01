// RepeatPicker（Things 的 Repeat 对话框，I4）不含界面的部分：编辑状态 ↔ 规则文本、顶部的实时描述、
// 截止日说明行、预览文案。
// - 第一项选择：「完成后」或每天 / 每周 / 每月 / 每年（Things 一样）。
// - 每周、每月、每年下面是一列日期规则，＋ 加一条、– 去掉一条：周一…周五、每月第三个周二、
//   每月最后一个工作日、每年 3月15日。规则文本每条一行，核心取并集（数字日合在一行）。
// - 结束：永不 / 于某天 / 重复 N 次后（次数是 C1 已有的，放在结束日之后）；只用于固定日程。
// - 「添加截止日期」+「提前 N 天」：重复日是截止日，提前这么多天出现；只用于固定日程。
// 预览的日期由核心算（CoreTaskStore.RepeatPreview，与实际生成同一个纯函数），这里只排版。
// 移植自 apps/macos/Sources/ErrandList/RepeatPicker.swift。
using System.Globalization;
using Errand.App.Store;

namespace Errand.App.Lists;

/// 任务行的重复身份（§5.1）。三种都是普通复选框、没有外框（N13，Things 3.23）。
public enum RepeatStyle
{
    /// 计划里尚未生成的期次：标题前蓝色圆底箭头，勾选即提前完成这一期。
    Forecast,
    /// 已生成的副本：标题前小灰箭头。
    Copy,
    /// 模板：标题前蓝色圆底箭头。
    Template,
}

public enum RepeatWeekday { Monday, Tuesday, Wednesday, Thursday, Friday, Saturday, Sunday }

/// 第一项选择（Things 的 Repeat 弹出菜单）。
public enum RepeatKind { AfterCompletion, Daily, Weekly, Monthly, Yearly }

/// 完成后模式的单位（「完成后 [1] [周]」）。
public enum RepeatUnit { Day, Week, Month, Year }

/// 结束的三种选择，顺序就是弹出菜单的顺序：结束日在次数前面（Things 只有结束日）。
public enum RepeatEndChoice { Never, OnDate, AfterCount }

public closed record RepeatEnd
{
    public sealed record Never : RepeatEnd;
    public sealed record Until(LocalDay Day) : RepeatEnd;
    public sealed record Count(int Times) : RepeatEnd;
}

/// 「第三个 [周二]」的后半：天、工作日、周末日、某个星期几。
public closed record RepeatDayKind
{
    public sealed record Day : RepeatDayKind;
    public sealed record Workday : RepeatDayKind;
    public sealed record WeekendDay : RepeatDayKind;
    public sealed record Weekday(RepeatWeekday Value) : RepeatDayKind;

    public static IReadOnlyList<RepeatDayKind> AllCases { get; } =
        [new Day(), new Workday(), new WeekendDay(), .. Enum.GetValues<RepeatWeekday>().Select(d => new Weekday(d))];

    public string Title => this switch
    {
        Day => L10n.Text("repeat.daykind.day"),
        Workday => L10n.Text("repeat.daykind.workday"),
        WeekendDay => L10n.Text("repeat.daykind.weekend_day"),
        Weekday(var weekday) => weekday.Name,
    };
}

/// 日期规则列表的一行。
public closed record RepeatDayRule
{
    /// 每周的某一天。
    public sealed record Weekday(RepeatWeekday Value) : RepeatDayRule;
    /// 每月第 N 天；-1 = 最后一天。
    public sealed record MonthDay(int Day) : RepeatDayRule;
    /// 每月第 N 个（-1 = 最后一个）天 / 工作日 / 周末日 / 星期几。
    public sealed record Nth(int Ordinal, RepeatDayKind Kind) : RepeatDayRule;
    /// 每年某月的某天（里面是 MonthDay 或 Nth）。
    public sealed record YearDay(int Month, RepeatDayRule Rule) : RepeatDayRule;
}

public static class RepeatNames
{
    private static readonly string[] Codes = ["MO", "TU", "WE", "TH", "FR", "SA", "SU"];

    extension(RepeatStyle)
    {
        public static RepeatStyle From(RepeatBadge badge) => badge switch
        {
            RepeatBadge.Forecast => RepeatStyle.Forecast,
            RepeatBadge.Copy => RepeatStyle.Copy,
            RepeatBadge.Template => RepeatStyle.Template,
        };
    }

    extension(RepeatWeekday weekday)
    {
        /// `LocalDay.Weekday`（1 = 周日）对应的星期几。
        public static RepeatWeekday From(LocalDay day) => (RepeatWeekday)((day.Weekday + 5) % 7);

        internal static RepeatWeekday? FromCode(string code) =>
            Array.IndexOf(Codes, code) is >= 0 and var index ? (RepeatWeekday)index : null;

        /// 规则文本里的写法（MO … SU）。
        public string Code => Codes[(int)weekday];
        /// 全称（「周一」「Monday」），描述和日期规则行用。
        public string Name => L10n.Text($"repeat.weekday.{weekday.Code}");
    }

    extension(RepeatKind kind)
    {
        public string Title => L10n.Text($"repeat.kind.{kind switch
        {
            RepeatKind.AfterCompletion => "after_completion",
            RepeatKind.Daily => "daily",
            RepeatKind.Weekly => "weekly",
            RepeatKind.Monthly => "monthly",
            RepeatKind.Yearly => "yearly",
        }}");
    }

    extension(RepeatUnit unit)
    {
        /// 资源键里的名字。
        public string Key => unit switch
        {
            RepeatUnit.Day => "day",
            RepeatUnit.Week => "week",
            RepeatUnit.Month => "month",
            RepeatUnit.Year => "year",
        };
    }
}

public sealed class RepeatPickerModel
{
    public RepeatKind Kind
    {
        get;
        set
        {
            if (value == field) return;
            field = value;
            DayRules = DefaultRules(value, Today);
        }
    } = RepeatKind.Weekly;

    public int Interval { get; set; } = 1;
    /// 只用于完成后模式。
    public RepeatUnit AfterUnit { get; set; } = RepeatUnit.Week;
    /// 只用于每周、每月、每年；至少一条。
    public ValueList<RepeatDayRule> DayRules { get; set; }
    public RepeatEnd End { get; set; } = new RepeatEnd.Never();
    /// 「添加截止日期」：重复日是截止日。
    public bool AddsDeadline { get; set; }
    /// 「提前 N 天」出现（0…365）。
    public int LeadDays { get; set; }
    /// 副本的提醒时刻 `HH:MM`。
    public string? ReminderTime { get; set; }
    public LocalDay? Anchor { get; set; }
    public LocalDay Today { get; }

    public RepeatPickerModel(LocalDay today)
    {
        Today = today;
        DayRules = DefaultRules(RepeatKind.Weekly, today);
    }

    internal static ValueList<RepeatDayRule> DefaultRules(RepeatKind kind, LocalDay today) => kind switch
    {
        RepeatKind.Weekly => [new RepeatDayRule.Weekday(RepeatWeekday.From(today))],
        RepeatKind.Monthly => [new RepeatDayRule.MonthDay(today.Day)],
        RepeatKind.Yearly => [new RepeatDayRule.YearDay(today.Month, new RepeatDayRule.MonthDay(today.Day))],
        RepeatKind.AfterCompletion or RepeatKind.Daily => [],
    };

    public bool ShowsDayRules => Kind is RepeatKind.Weekly or RepeatKind.Monthly or RepeatKind.Yearly;
    /// 结束日、截止日只用于固定日程（Things：「after completion」没有这些选项）。
    public bool ShowsEnd => Kind != RepeatKind.AfterCompletion;
    public bool ShowsDeadline => Kind != RepeatKind.AfterCompletion;
    public bool CanRemoveDayRule => DayRules.Count > 1;

    /// ＋：在第 `index` 条后面加一条同类的「下一个」（周一 → 周二，第三个周二 → 第四个周二，15 日 → 16 日）。
    public void AddDayRule(int after)
    {
        if (!ShowsDayRules) return;
        if (DayRules.Count == 0)
        {
            DayRules = [NextRule(DefaultRules(Kind, Today)[0])];
            return;
        }
        var i = Math.Clamp(after, 0, DayRules.Count - 1);
        DayRules = [.. DayRules.Take(i + 1), NextRule(DayRules[i]), .. DayRules.Skip(i + 1)];
    }

    /// –：去掉一条；只剩一条时不能去掉。
    public void RemoveDayRule(int index)
    {
        if (CanRemoveDayRule && index >= 0 && index < DayRules.Count) DayRules = DayRules.Where((_, i) => i != index).ToValueList();
    }

    internal static RepeatDayRule NextRule(RepeatDayRule rule) => rule switch
    {
        RepeatDayRule.Weekday(var weekday) => new RepeatDayRule.Weekday((RepeatWeekday)(((int)weekday + 1) % 7)),
        RepeatDayRule.MonthDay(var day) => new RepeatDayRule.MonthDay(day == -1 || day >= 31 ? 1 : day + 1),
        RepeatDayRule.Nth(var n, var kind) => new RepeatDayRule.Nth(n == -1 || n >= 5 ? 1 : n + 1, kind),
        RepeatDayRule.YearDay(var month, var inner) => new RepeatDayRule.YearDay(month % 12 + 1, inner),
    };

    // 规则文本

    /// 编辑已有规则：`setting.Rule` 不含 UNTIL / COUNT，结束条件另传（核心把它们存在单独的列里）。
    public RepeatPickerModel(LocalDay today, RepeatSetting setting, LocalDay? until, int? count) : this(today)
    {
        Anchor = setting.Anchor;
        ReminderTime = setting.ReminderTime;
        AddsDeadline = setting.LeadDays is not null;
        LeadDays = setting.LeadDays ?? 0;
        var frequency = "WEEKLY";
        List<RepeatDayRule> rules = [];
        foreach (var line in setting.Rule.Split('\n', StringSplitOptions.RemoveEmptyEntries))
        {
            Dictionary<string, string> parts = [];
            foreach (var part in line.Split(';', StringSplitOptions.RemoveEmptyEntries))
                if (part.Split('=', 2, StringSplitOptions.RemoveEmptyEntries) is [var key, var value]) parts[key] = value;
            frequency = parts.GetValueOrDefault("FREQ", frequency);
            Interval = Integer(parts.GetValueOrDefault("INTERVAL")) ?? Interval;
            if (ParseUntil(parts.GetValueOrDefault("UNTIL")) is { } day) End = new RepeatEnd.Until(day);
            if (Integer(parts.GetValueOrDefault("COUNT")) is { } times) End = new RepeatEnd.Count(times);
            rules.AddRange(ParseDayRules(frequency, parts));
        }
        if (setting.Mode == RepeatMode.AfterCompletion)
        {
            Kind = RepeatKind.AfterCompletion;
            AfterUnit = frequency switch
            {
                "DAILY" => RepeatUnit.Day,
                "MONTHLY" => RepeatUnit.Month,
                "YEARLY" => RepeatUnit.Year,
                _ => RepeatUnit.Week,
            };
        }
        else
        {
            Kind = frequency switch
            {
                "DAILY" => RepeatKind.Daily,
                "MONTHLY" => RepeatKind.Monthly,
                "YEARLY" => RepeatKind.Yearly,
                _ => RepeatKind.Weekly,
            };
            // 没写 BY* 的规则按锚点算：编辑时显示成锚点那一天。
            DayRules = rules.Count == 0 ? DefaultRules(Kind, setting.Anchor ?? today) : rules.ToValueList();
        }
        if (until is { } last) End = new RepeatEnd.Until(last);
        if (count is { } total) End = new RepeatEnd.Count(total);
    }

    private static int? Integer(string? text) =>
        int.TryParse(text, NumberStyles.AllowLeadingSign, CultureInfo.InvariantCulture, out var value) ? value : null;

    private static IEnumerable<RepeatDayRule> ParseDayRules(string frequency, Dictionary<string, string> parts)
    {
        string[] Values(string key) => parts.GetValueOrDefault(key)?.Split(',', StringSplitOptions.RemoveEmptyEntries) ?? [];
        var byDay = Values("BYDAY");
        RepeatWeekday[] plain = [.. byDay.Select(RepeatWeekday.FromCode).OfType<RepeatWeekday>()];

        IEnumerable<RepeatDayRule> InMonth()
        {
            if (Integer(parts.GetValueOrDefault("BYSETPOS")) is { } position)
            {
                RepeatDayKind kind = Workdays.SetEquals(plain) ? new RepeatDayKind.Workday()
                    : Weekend.SetEquals(plain) ? new RepeatDayKind.WeekendDay() : new RepeatDayKind.Weekday(plain.FirstOrDefault());
                return [new RepeatDayRule.Nth(position, kind)];
            }
            var nth = byDay.Where(item => item.Length > 2)
                .Select(item => (Weekday: RepeatWeekday.FromCode(item[^2..]), Ordinal: Integer(item[..^2])))
                .Where(item => item is { Weekday: not null, Ordinal: not null })
                .Select(RepeatDayRule (item) => new RepeatDayRule.Nth(item.Ordinal!.Value, new RepeatDayKind.Weekday(item.Weekday!.Value)));
            return nth.Concat(Values("BYMONTHDAY").Select(Integer).OfType<int>().Select(day => new RepeatDayRule.MonthDay(day)));
        }

        return frequency switch
        {
            "WEEKLY" => plain.Select(day => new RepeatDayRule.Weekday(day)),
            "MONTHLY" => InMonth(),
            "YEARLY" when Integer(parts.GetValueOrDefault("BYMONTH")) is { } month => InMonth().Select(rule => new RepeatDayRule.YearDay(month, rule)),
            _ => [],
        };
    }

    /// `20270105`（后面可以有时刻）或 `2027-01-05`。
    private static LocalDay? ParseUntil(string? text) =>
        text is { Length: >= 8 } && Integer(text[..4]) is { } year && Integer(text[4..6]) is { } month && Integer(text[6..8]) is { } day
            ? new LocalDay(year, month, day) : LocalDay.Parse(text);

    private static readonly HashSet<RepeatWeekday> Workdays =
        [RepeatWeekday.Monday, RepeatWeekday.Tuesday, RepeatWeekday.Wednesday, RepeatWeekday.Thursday, RepeatWeekday.Friday];
    private static readonly HashSet<RepeatWeekday> Weekend = [RepeatWeekday.Saturday, RepeatWeekday.Sunday];

    /// 交给核心的设置。
    public RepeatSetting Setting
    {
        get
        {
            var schedule = Kind != RepeatKind.AfterCompletion;
            var head = $"FREQ={(Kind, AfterUnit) switch
            {
                (RepeatKind.Daily, _) or (RepeatKind.AfterCompletion, RepeatUnit.Day) => "DAILY",
                (RepeatKind.Weekly, _) or (RepeatKind.AfterCompletion, RepeatUnit.Week) => "WEEKLY",
                (RepeatKind.Monthly, _) or (RepeatKind.AfterCompletion, RepeatUnit.Month) => "MONTHLY",
                (RepeatKind.Yearly, _) or (RepeatKind.AfterCompletion, RepeatUnit.Year) => "YEARLY",
            }}";
            if (Interval > 1) head += $";INTERVAL={Interval}";
            var tail = schedule ? End switch
            {
                RepeatEnd.Never => "",
                RepeatEnd.Until(var day) => $";UNTIL={day.Year:D4}{day.Month:D2}{day.Day:D2}",
                RepeatEnd.Count(var times) => $";COUNT={times}",
            } : "";
            var lines = ShowsDayRules ? Bodies() : [];
            if (lines.Count == 0) lines = [""];
            return new RepeatSetting(schedule ? RepeatMode.Schedule : RepeatMode.AfterCompletion, string.Join("\n", lines.Select(body => head + body + tail)),
                Anchor, schedule && AddsDeadline ? LeadDays : null, ReminderTime);
        }
    }

    /// 选了哪几个星期几。
    private SortedSet<RepeatWeekday> Weekdays => [.. DayRules.OfType<RepeatDayRule.Weekday>().Select(r => r.Value)];

    /// 日期规则各自的 BY* 部分（以 `;` 开头）。每周的几天合成一行；每月（每年同一个月）的数字日合成一行。
    private List<string> Bodies()
    {
        if (Kind == RepeatKind.Weekly) return Weekdays.Count == 0 ? [] : [";BYDAY=" + string.Join(",", Weekdays.Select(d => d.Code))];
        List<string> lines = [];
        Dictionary<string, (int Line, List<int> Days)> monthDays = [];

        void AddDay(string prefix, int day)
        {
            if (!monthDays.TryGetValue(prefix, out var entry))
            {
                monthDays[prefix] = entry = (lines.Count, []);
                lines.Add("");
            }
            if (!entry.Days.Contains(day)) entry.Days.Add(day);
        }

        void Add(string prefix, RepeatDayRule rule)
        {
            switch (rule)
            {
                case RepeatDayRule.MonthDay(var day): AddDay(prefix, day); break;
                case RepeatDayRule.Nth(var n, RepeatDayKind.Day): AddDay(prefix, n); break;
                case RepeatDayRule.Nth(var n, RepeatDayKind.Weekday(var weekday)): lines.Add($"{prefix};BYDAY={n}{weekday.Code}"); break;
                case RepeatDayRule.Nth(var n, RepeatDayKind.Workday): lines.Add($"{prefix};BYDAY=MO,TU,WE,TH,FR;BYSETPOS={n}"); break;
                case RepeatDayRule.Nth(var n, RepeatDayKind.WeekendDay): lines.Add($"{prefix};BYDAY=SA,SU;BYSETPOS={n}"); break;
            }
        }

        foreach (var rule in DayRules)
        {
            if (Kind == RepeatKind.Monthly) Add("", rule);
            else if (Kind == RepeatKind.Yearly && rule is RepeatDayRule.YearDay(var month, var inner)) Add($";BYMONTH={month}", inner);
        }
        foreach (var (prefix, (line, days)) in monthDays) lines[line] = $"{prefix};BYMONTHDAY={string.Join(",", days)}";
        return lines;
    }

    // 文案

    public static IReadOnlyList<int> OrdinalChoices { get; } = [1, 2, 3, 4, 5, -1];

    /// 「15 日」「15th」。
    internal static string OrdinalDay(int day)
    {
        var suffix = day % 100 is >= 11 and <= 13 ? "th" : (day % 10) switch { 1 => "st", 2 => "nd", 3 => "rd", _ => "th" };
        return L10n.Format("repeat.ordinal_day", day, suffix);
    }

    public static string OrdinalTitle(int n) => L10n.Text($"repeat.ordinal_word.{n}");
    public static string MonthDayTitle(int day) => day == -1 ? L10n.Text("repeat.last_day_option") : L10n.Format("repeat.month_day", day);
    public static string MonthTitle(int month) => L10n.Format("date.month", month);
    /// 描述里的月份（「3月」「March」）。
    private static string MonthName(int month) => L10n.Text($"repeat.month_name.{month}");

    private static string RuleText(RepeatDayRule rule) => rule switch
    {
        RepeatDayRule.Weekday(var weekday) => weekday.Name,
        RepeatDayRule.MonthDay(-1) or RepeatDayRule.Nth(-1, RepeatDayKind.Day) => L10n.Text("repeat.last_day"),
        RepeatDayRule.MonthDay(var day) => L10n.Format("repeat.month_day", day),
        RepeatDayRule.Nth(var day, RepeatDayKind.Day) => L10n.Format("repeat.month_day", day),
        RepeatDayRule.Nth(var n, var kind) => L10n.Format("repeat.nth", OrdinalTitle(n), kind.Title),
        RepeatDayRule.YearDay(var month, RepeatDayRule.MonthDay(> 0 and var day)) => L10n.Format("repeat.year_day", MonthName(month), day),
        RepeatDayRule.YearDay(var month, var inner) => L10n.Format("repeat.year_rule", MonthTitle(month), RuleText(inner)),
    };

    /// 顶部的实时描述（Things：「每月第三个周二」「Every month on the third Tuesday」）。
    public string Summary
    {
        get
        {
            if (Kind == RepeatKind.AfterCompletion)
                return L10n.Format("repeat.summary.after", Interval, L10n.Text(Interval == 1 ? $"repeat.unit_one.{AfterUnit.Key}" : $"repeat.unit.{AfterUnit.Key}"));
            string text;
            if (Kind == RepeatKind.Daily)
            {
                text = Interval == 1 ? L10n.Text("repeat.every_day") : L10n.Format("repeat.every_n_day", Interval);
            }
            else
            {
                var unit = (Kind switch { RepeatKind.Weekly => RepeatUnit.Week, RepeatKind.Monthly => RepeatUnit.Month, _ => RepeatUnit.Year }).Key;
                var list = Kind == RepeatKind.Weekly && DayRules.Count == 5 && Workdays.SetEquals(Weekdays) ? L10n.Text("repeat.workdays")
                    : string.Join(L10n.Text("repeat.list_separator"), DayRules.Select(RuleText));
                // 中文：「每月第三个周二」紧挨着，「每月 15 日」数字前空一格。
                if (list.Length > 0 && char.IsNumber(list[0])) list = L10n.Format("repeat.before_number", list);
                text = Interval == 1 ? L10n.Format($"repeat.summary.every_{unit}", list) : L10n.Format($"repeat.summary.every_n_{unit}", Interval, list);
            }
            return End switch
            {
                RepeatEnd.Never => text,
                RepeatEnd.Until(var day) => L10n.Format("repeat.summary.until", text, L10n.Format("date.full", day.Year, day.Month, day.Day)),
                RepeatEnd.Count(var times) => L10n.Format("repeat.summary.count", text, times),
            };
        }
    }

    /// 截止日的说明行（Things 的例子：每月 15 日、提前 5 天 → 10 日出现、15 日截止）。没勾时为 null。
    public string? DeadlineExplanation
    {
        get
        {
            if (!ShowsDeadline || !AddsDeadline) return null;
            if (LeadDays == 0) return L10n.Text("repeat.deadline_same_day");
            return Kind == RepeatKind.Monthly && DayRules is [RepeatDayRule.MonthDay(var day)] && day > LeadDays
                ? L10n.Format("repeat.deadline_month_day", OrdinalDay(day), OrdinalDay(day - LeadDays))
                : L10n.Format("repeat.deadline_lead", LeadDays);
        }
    }

    /// 预览：固定日程「接下来：…」（出现日，有截止日时写明）；完成后「今天完成 → 下次出现在 X」。
    public string PreviewText(IReadOnlyList<RepeatPreviewItem> items)
    {
        if (items.Count == 0) return L10n.Text("repeat.preview_none");
        if (Kind == RepeatKind.AfterCompletion) return L10n.Format("repeat.preview_after", RowFormat.MonthDay(items[0].Appear));
        var dates = items.Select(item =>
        {
            var appear = RowFormat.MonthDay(item.Appear);
            return item.Deadline is { } deadline && (deadline != item.Appear || AddsDeadline)
                ? L10n.Format("repeat.preview_with_deadline", appear, RowFormat.MonthDay(deadline)) : appear;
        });
        return L10n.Format("repeat.preview_next", string.Join(L10n.Text("repeat.list_separator"), dates));
    }
}
