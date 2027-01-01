// 集成客户端要用到的几个值类型，只放用得着的部分。
// W1b 落地后合并：完整的移植在 Errand.App/Store（对应 Mac 的 ErrandStore），到时删掉这个目录，改引那边的同名类型。
using System.Globalization;

namespace Errand.App.Platform.Models;

/// 本地日历日（design.md §3：日期按本地日存储，不带时区）。对应 ErrandStore/Model.swift。
public readonly record struct LocalDay(int Year, int Month, int Day) : IComparable<LocalDay>
{
    public int CompareTo(LocalDay other) => (Year, Month, Day).CompareTo((other.Year, other.Month, other.Day));

    public override string ToString() => string.Create(CultureInfo.InvariantCulture, $"{Year:D4}-{Month:D2}-{Day:D2}");
}

/// When（计划日期），对应 `start_bucket` + `start_date` + `evening`。对应 ErrandStore/Model.swift。
public abstract record When
{
    public sealed record Inbox : When;
    public sealed record Anytime : When;
    public sealed record Someday : When;
    public sealed record On(LocalDay Day, bool Evening) : When;
}
