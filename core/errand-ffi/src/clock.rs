//! 读系统时间的时钟（design.md §4.2）。核心要「今天是哪个本地日」和现在的本地时刻（K2：只有时间的 When 候选）。
//! 每次都重新读时区，系统改时区后下一次调用就是新时区的今天；DayClock 由界面层的
//! TimeZoneChanged 事件触发重算。

use daybook_core::{Clock, ManualClock};

/// 生产环境的时钟：本地时区的今天。
#[derive(Debug, Clone, Copy, Default)]
pub struct SystemClock;

impl Clock for SystemClock {
    fn today(&self) -> String {
        let (year, month, day, _, _) = local_time(now_secs());
        format!("{year:04}-{month:02}-{day:02}")
    }

    fn now(&self) -> Option<String> {
        let (_, _, _, hour, minute) = local_time(now_secs());
        Some(format!("{hour:02}:{minute:02}"))
    }
}

/// `HH:MM`（00:00–23:59）→ (时, 分)。
pub(crate) fn parse_hhmm(s: &str) -> Option<(u32, u32)> {
    let (h, m) = s.split_once(':')?;
    if h.len() != 2 || m.len() != 2 {
        return None;
    }
    let (h, m): (u32, u32) = (h.parse().ok()?, m.parse().ok()?);
    (h < 24 && m < 60).then_some((h, m))
}

fn now_secs() -> i64 {
    std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .map(|d| d.as_secs() as i64)
        .unwrap_or(0)
}

/// 本地的年、月、日、时、分。
#[cfg(unix)]
fn local_time(secs: i64) -> (i32, u32, u32, u32, u32) {
    // tzset 重新读取 TZ 和 /etc/localtime；localtime_r 不保证自己去读。
    extern "C" {
        fn tzset();
    }
    let t: libc::time_t = secs as libc::time_t;
    let mut tm: libc::tm = unsafe { std::mem::zeroed() };
    unsafe {
        tzset();
        if libc::localtime_r(&t, &mut tm).is_null() {
            return utc_time(secs);
        }
    }
    local_fields(&tm)
}

fn local_fields(tm: &libc::tm) -> (i32, u32, u32, u32, u32) {
    (
        tm.tm_year + 1900,
        (tm.tm_mon + 1) as u32,
        tm.tm_mday as u32,
        tm.tm_hour as u32,
        tm.tm_min as u32,
    )
}

#[cfg(windows)]
fn local_time(secs: i64) -> (i32, u32, u32, u32, u32) {
    extern "C" {
        fn _tzset();
    }
    let t: libc::time_t = secs as libc::time_t;
    let mut tm: libc::tm = unsafe { std::mem::zeroed() };
    unsafe {
        _tzset();
        if libc::localtime_s(&mut tm, &t) != 0 {
            return utc_time(secs);
        }
    }
    local_fields(&tm)
}

/// 取不到本地时间时退回 UTC。
fn utc_time(secs: i64) -> (i32, u32, u32, u32, u32) {
    let (y, m, d) = utc_date(secs);
    let in_day = secs.rem_euclid(86_400);
    (y, m, d, (in_day / 3600) as u32, (in_day % 3600 / 60) as u32)
}

/// 取不到本地时间时退回 UTC 日历日（Howard Hinnant 的 civil_from_days）。
fn utc_date(secs: i64) -> (i32, u32, u32) {
    let z = secs.div_euclid(86_400) + 719_468;
    let era = z.div_euclid(146_097);
    let doe = z - era * 146_097;
    let yoe = (doe - doe / 1_460 + doe / 36_524 - doe / 146_096) / 365;
    let doy = doe - (365 * yoe + yoe / 4 - yoe / 100);
    let mp = (5 * doy + 2) / 153;
    let day = (doy - (153 * mp + 2) / 5 + 1) as u32;
    let month = if mp < 10 { mp + 3 } else { mp - 9 } as u32;
    let year = (yoe + era * 400 + i64::from(month <= 2)) as i32;
    (year, month, day)
}

/// FFI 句柄持有的时钟：系统时钟，或测试与契约样例用的可推进时钟。
#[derive(Debug, Clone)]
pub(crate) enum HandleClock {
    System,
    Manual(ManualClock),
}

impl Clock for HandleClock {
    fn today(&self) -> String {
        match self {
            HandleClock::System => SystemClock.today(),
            HandleClock::Manual(c) => c.today(),
        }
    }

    fn now(&self) -> Option<String> {
        match self {
            HandleClock::System => SystemClock.now(),
            HandleClock::Manual(c) => c.now(),
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn utc_fallback_matches_known_days() {
        assert_eq!(utc_date(0), (1970, 1, 1));
        assert_eq!(utc_date(1_797_552_000), (2026, 12, 18));
        assert_eq!(utc_date(951_782_400), (2000, 2, 29));
    }

    #[test]
    fn utc_fallback_has_the_clock_time() {
        assert_eq!(
            utc_time(1_797_552_000 + 15 * 3600 + 7 * 60),
            (2026, 12, 18, 15, 7)
        );
    }

    #[test]
    fn system_clock_knows_the_time_of_day() {
        let now = SystemClock.now().unwrap();
        assert!(parse_hhmm(&now).is_some(), "{now}");
        assert_eq!(parse_hhmm("24:00"), None);
        assert_eq!(parse_hhmm("9:00"), None);
    }

    #[test]
    fn system_clock_is_a_calendar_day() {
        let today = SystemClock.today();
        let parts: Vec<u32> = today.split('-').map(|p| p.parse().unwrap()).collect();
        assert_eq!(parts.len(), 3);
        assert!(parts[0] >= 2024 && (1..=12).contains(&parts[1]) && (1..=31).contains(&parts[2]));
    }
}
