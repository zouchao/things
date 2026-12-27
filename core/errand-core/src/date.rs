//! 本地日历日（design.md §3、requirements.md §6 第 3 条）：`YYYY-MM-DD`，不带时区。
//! 日期运算只数日历日，所以时区变化、夏令时都不会让存下的日期漂移。

/// 1970-01-01 起的天数。
#[derive(Debug, Clone, Copy, PartialEq, Eq, PartialOrd, Ord, Hash)]
pub(crate) struct Day(i64);

impl Day {
    /// 只接受真实存在的日历日（2 月 30 日、13 月都拒绝），格式严格为 `YYYY-MM-DD`。
    pub(crate) fn parse(text: &str) -> Option<Day> {
        let b = text.as_bytes();
        if b.len() != 10 || b[4] != b'-' || b[7] != b'-' {
            return None;
        }
        let num = |r: std::ops::Range<usize>| -> Option<i64> {
            let s = &text[r];
            s.bytes()
                .all(|c| c.is_ascii_digit())
                .then(|| s.parse().ok())?
        };
        let (y, m, d) = (num(0..4)?, num(5..7)?, num(8..10)?);
        if !(1..=12).contains(&m) || d < 1 || d > days_in_month(y, m) {
            return None;
        }
        Some(Day(days_from_civil(y, m, d)))
    }

    pub(crate) fn add_days(self, n: i64) -> Day {
        Day(self.0 + n)
    }

    pub(crate) fn first_of_month(self) -> Day {
        let (y, m, _) = civil_from_days(self.0);
        Day(days_from_civil(y, m, 1))
    }

    /// 下个月 1 日。
    pub(crate) fn next_month(self) -> Day {
        let (y, m, _) = civil_from_days(self.0);
        let (y, m) = if m == 12 { (y + 1, 1) } else { (y, m + 1) };
        Day(days_from_civil(y, m, 1))
    }

    /// 真实存在的年月日；2 月 30 日等返回 `None`。
    pub(crate) fn from_ymd(y: i64, m: i64, d: i64) -> Option<Day> {
        ((1..=12).contains(&m) && d >= 1 && d <= days_in_month(y, m))
            .then(|| Day(days_from_civil(y, m, d)))
    }

    pub(crate) fn ymd(self) -> (i64, i64, i64) {
        civil_from_days(self.0)
    }

    /// 1970-01-01 起的天数：提醒把本地墙钟换成分钟数时用。
    pub(crate) fn epoch_days(self) -> i64 {
        self.0
    }

    pub(crate) fn from_epoch_days(n: i64) -> Day {
        Day(n)
    }

    /// 星期几：0 = 周一 … 6 = 周日（1970-01-01 是周四）。
    pub(crate) fn weekday(self) -> i64 {
        (self.0 + 3).rem_euclid(7)
    }
}

impl std::fmt::Display for Day {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        let (y, m, d) = civil_from_days(self.0);
        write!(f, "{y:04}-{m:02}-{d:02}")
    }
}

fn is_leap(y: i64) -> bool {
    (y % 4 == 0 && y % 100 != 0) || y % 400 == 0
}

pub(crate) fn days_in_month(y: i64, m: i64) -> i64 {
    match m {
        2 if is_leap(y) => 29,
        2 => 28,
        4 | 6 | 9 | 11 => 30,
        _ => 31,
    }
}

/// UTC 毫秒 → `yyyyMMdd-HHmmss`（UTC）：给移开的旧库文件起名。
pub(crate) fn utc_stamp(ms: i64) -> String {
    let secs = ms.div_euclid(1000);
    let (y, m, d) = civil_from_days(secs.div_euclid(86_400));
    let t = secs.rem_euclid(86_400);
    format!(
        "{y:04}{m:02}{d:02}-{:02}{:02}{:02}",
        t / 3600,
        t % 3600 / 60,
        t % 60
    )
}

/// UTC 毫秒 → `yyyy-MM-ddTHH:mm:ssZ`（ISO 8601，到秒）：拷贝为 JSON 的创建、完成时间（N30）。
pub(crate) fn utc_iso(ms: i64) -> String {
    let secs = ms.div_euclid(1000);
    let t = secs.rem_euclid(86_400);
    format!(
        "{}T{:02}:{:02}:{:02}Z",
        Day::from_epoch_days(secs.div_euclid(86_400)),
        t / 3600,
        t % 3600 / 60,
        t % 60
    )
}

/// Howard Hinnant 的公历换算：年月日 → 1970-01-01 起的天数。
fn days_from_civil(y: i64, m: i64, d: i64) -> i64 {
    let y = if m <= 2 { y - 1 } else { y };
    let era = y.div_euclid(400);
    let yoe = y - era * 400;
    let mp = (m + 9) % 12;
    let doy = (153 * mp + 2) / 5 + d - 1;
    let doe = yoe * 365 + yoe / 4 - yoe / 100 + doy;
    era * 146_097 + doe - 719_468
}

fn civil_from_days(z: i64) -> (i64, i64, i64) {
    let z = z + 719_468;
    let era = z.div_euclid(146_097);
    let doe = z - era * 146_097;
    let yoe = (doe - doe / 1460 + doe / 36_524 - doe / 146_096) / 365;
    let doy = doe - (365 * yoe + yoe / 4 - yoe / 100);
    let mp = (5 * doy + 2) / 153;
    let d = doy - (153 * mp + 2) / 5 + 1;
    let m = if mp < 10 { mp + 3 } else { mp - 9 };
    let y = yoe + era * 400 + i64::from(m <= 2);
    (y, m, d)
}

#[cfg(test)]
mod tests {
    use super::Day;

    #[test]
    fn utc_stamp_formats_utc_seconds() {
        assert_eq!(super::utc_stamp(0), "19700101-000000");
        // 2026-12-23T08:09:10.999Z
        assert_eq!(super::utc_stamp(1_798_013_350_999), "20261223-080910");
    }

    #[test]
    fn parses_only_real_calendar_days() {
        assert_eq!(Day::parse("2026-12-18").unwrap().to_string(), "2026-12-18");
        assert!(Day::parse("2028-02-29").is_some());
        for bad in [
            "2027-02-29",
            "2026-02-30",
            "2026-13-01",
            "2026-00-10",
            "2026-1-01",
            "20261218",
            "2026-12-1x",
            "+026-12-18",
        ] {
            assert!(Day::parse(bad).is_none(), "{bad}");
        }
    }

    #[test]
    fn arithmetic_crosses_months_years_and_leap_days() {
        let d = Day::parse("2026-12-31").unwrap();
        assert_eq!(d.add_days(1).to_string(), "2027-01-01");
        assert_eq!(
            Day::parse("2028-02-28").unwrap().add_days(1).to_string(),
            "2028-02-29"
        );
        assert_eq!(
            Day::parse("2026-03-01").unwrap().add_days(-1).to_string(),
            "2026-02-28"
        );
        assert_eq!(d.first_of_month().to_string(), "2026-12-01");
        assert_eq!(d.next_month().to_string(), "2027-01-01");
        assert!(Day::parse("2026-12-19").unwrap() > Day::parse("2026-12-18").unwrap());
    }
}
