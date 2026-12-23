//! 自然语言日期（T19、UX10、design.md §4.7 最后一段）：纯函数，注入的"今天"。
//! D = 2026-12-18 是星期五；需要周一的用例用 2026-12-14。

use daybook_core::nlp_date::{self, DateParse, ParsedWhen};

const D: &str = "2026-12-18";
const MONDAY: &str = "2026-12-14";

fn parse(text: &str) -> DateParse {
    nlp_date::parse(text, D).unwrap()
}

fn on(date: &str) -> Option<ParsedWhen> {
    Some(ParsedWhen::On(date.into()))
}

/// 识别出的原文片段（按 span 从原文里取，界面据此高亮）。
fn spans(text: &str, p: &DateParse) -> Vec<String> {
    p.spans
        .iter()
        .map(|s| text[s.start..s.end].to_owned())
        .collect()
}

fn check(text: &str, when: Option<ParsedWhen>, time: Option<&str>, title: &str) {
    let p = parse(text);
    assert_eq!(p.when, when, "{text}: when");
    assert_eq!(p.reminder_time.as_deref(), time, "{text}: time");
    assert_eq!(p.title, title, "{text}: title");
}

#[test]
fn chinese_relative_days() {
    check("今天 写周报", on(D), None, "写周报");
    check("明天买牛奶", on("2026-12-19"), None, "买牛奶");
    check("后天 交报告", on("2026-12-20"), None, "交报告");
}

#[test]
fn english_relative_days() {
    check("today write report", on(D), None, "write report");
    check("buy milk tomorrow", on("2026-12-19"), None, "buy milk");
}

#[test]
fn chinese_weekdays_this_and_next_week() {
    // 星期五：周三是下周三（今天不算），下周三是下一个自然周的周三。
    check("周三 开会", on("2026-12-23"), None, "开会");
    check("星期五 复盘", on("2026-12-25"), None, "复盘");
    check("礼拜天 休息", on("2026-12-20"), None, "休息");
    let p = nlp_date::parse("周三 开会", MONDAY).unwrap();
    assert_eq!(p.when, on("2026-12-16"));
    let p = nlp_date::parse("下周三 开会", MONDAY).unwrap();
    assert_eq!(p.when, on("2026-12-23"));
    assert_eq!(spans("下周三 开会", &p), ["下周三"]);
}

#[test]
fn english_weekdays_and_next() {
    check("mon standup", on("2026-12-21"), None, "standup");
    check("call mom wednesday", on("2026-12-23"), None, "call mom");
    let p = nlp_date::parse("next fri review", MONDAY).unwrap();
    assert_eq!(p.when, on("2026-12-25"));
    let p = nlp_date::parse("fri review", MONDAY).unwrap();
    assert_eq!(p.when, on("2026-12-18"));
}

#[test]
fn prefixes_match_a_single_word() {
    check("tom 买牛奶", on("2026-12-19"), None, "买牛奶");
    check("sat hike", on("2026-12-19"), None, "hike");
    check("thurs sync", on("2026-12-24"), None, "sync");
    check("tod report", on(D), None, "report");
    check(
        "som read book",
        Some(ParsedWhen::Someday),
        None,
        "read book",
    );
    // 两个以内的字母不算前缀；不是某个词前缀的词不识别。
    check("to do", None, None, "to do");
    check("Saturn report", None, None, "Saturn report");
    check("decide later", None, None, "decide later");
}

#[test]
fn day_of_month() {
    // 3 号已过，下个月的 3 号；20 号还没到，就是本月。
    check("3号 交房租", on("2027-01-03"), None, "交房租");
    check("20日 体检", on("2026-12-20"), None, "体检");
}

#[test]
fn month_and_day_roll_to_next_year_when_past() {
    check("12月5日 年会", on("2027-12-05"), None, "年会");
    check("12月25日 圣诞", on("2026-12-25"), None, "圣诞");
    check("8月1日 出发", on("2027-08-01"), None, "出发");
    check("dec 5 party", on("2027-12-05"), None, "party");
    check("aug 1 trip", on("2027-08-01"), None, "trip");
    check("Dec 25 gifts", on("2026-12-25"), None, "gifts");
}

#[test]
fn tonight_and_someday() {
    check("今晚 看书", Some(ParsedWhen::Evening), None, "看书");
    check("read tonight", Some(ParsedWhen::Evening), None, "read");
    check("某天 学吉他", Some(ParsedWhen::Someday), None, "学吉他");
    check(
        "learn guitar someday",
        Some(ParsedWhen::Someday),
        None,
        "learn guitar",
    );
}

#[test]
fn relative_day_counts() {
    check("4天后 复查", on("2026-12-22"), None, "复查");
    check("check in 4 days", on("2026-12-22"), None, "check");
    check("in 2 weeks renew", on("2027-01-01"), None, "renew");
    check("2周后 续费", on("2027-01-01"), None, "续费");
}

#[test]
fn times_set_a_reminder() {
    check("周三 20点 开会", on("2026-12-23"), Some("20:00"), "开会");
    check(
        "wed 8pm meeting",
        on("2026-12-23"),
        Some("20:00"),
        "meeting",
    );
    check(
        "明天 下午3点 取快递",
        on("2026-12-19"),
        Some("15:00"),
        "取快递",
    );
    check(
        "明天上午9点半 面试",
        on("2026-12-19"),
        Some("09:30"),
        "面试",
    );
    check(
        "tomorrow 8:30am gym",
        on("2026-12-19"),
        Some("08:30"),
        "gym",
    );
    check("tomorrow at 12am", on("2026-12-19"), Some("00:00"), "");
    check(
        "dinner tomorrow 19:15",
        on("2026-12-19"),
        Some("19:15"),
        "dinner",
    );
    check(
        "今晚8点 看电影",
        Some(ParsedWhen::Evening),
        Some("20:00"),
        "看电影",
    );
}

#[test]
fn time_without_a_date_means_today() {
    check("8pm call", on(D), Some("20:00"), "call");
    check("晚上9点 跑步", on(D), Some("21:00"), "跑步");
}

#[test]
fn spans_cover_the_recognized_text_in_order() {
    let text = "买牛奶 明天 下午3点";
    let p = parse(text);
    assert_eq!(spans(text, &p), ["明天", "下午3点"]);
    let text = "meet at 8pm on friday";
    let p = parse(text);
    assert_eq!(spans(text, &p), ["at 8pm", "on friday"]);
    assert_eq!(p.title, "meet");
    assert_eq!(p.when, on("2026-12-25"));
}

/// UX10：不存在的日期不进位、不吞原文，标成无效让界面提示。
#[test]
fn invalid_dates_are_rejected_and_kept_in_the_title() {
    let text = "2月30日交报告";
    let p = parse(text);
    assert_eq!(p.when, None);
    assert_eq!(p.title, text);
    assert!(p.spans.is_empty());
    let rejected: Vec<&str> = p.rejected.iter().map(|s| &text[s.start..s.end]).collect();
    assert_eq!(rejected, ["2月30日"]);

    for text in [
        "feb 30 report",
        "32号 x",
        "13月1日 x",
        "25点 x",
        "8:75 x",
        "2027-02-29 x",
    ] {
        let p = parse(text);
        assert_eq!(p.when, None, "{text}");
        assert_eq!(p.reminder_time, None, "{text}");
        assert_eq!(p.title, text, "{text}");
        assert_eq!(p.rejected.len(), 1, "{text}");
    }
}

#[test]
fn iso_dates() {
    check("2027-01-08 写周报", on("2027-01-08"), None, "写周报");
}

#[test]
fn only_the_first_date_and_time_are_used() {
    let text = "明天 或 后天";
    let p = parse(text);
    assert_eq!(p.when, on("2026-12-19"));
    assert_eq!(p.title, "或 后天");
}

#[test]
fn text_without_dates_is_untouched() {
    check("  买猫粮  ", None, None, "买猫粮");
    check("May I help", None, None, "May I help");
    check("call 3 people", None, None, "call 3 people");
    check("", None, None, "");
}

#[test]
fn someday_does_not_take_a_time() {
    let p = parse("someday 8pm");
    assert_eq!(p.when, Some(ParsedWhen::Someday));
    assert_eq!(p.reminder_time, None);
    assert_eq!(p.title, "8pm");
}

/// 外部入口的 `when=` 和 Jump Start：整段都要识别，否则报参数错误，不猜。
#[test]
fn strict_parse_needs_the_whole_text() {
    let w = |t: &str| nlp_date::parse_when(t, D);
    assert_eq!(w("fri").unwrap(), (on("2026-12-25").unwrap(), None));
    assert_eq!(
        w("wed 8pm").unwrap(),
        (on("2026-12-23").unwrap(), Some("20:00".into()))
    );
    assert_eq!(w(" 明天 ").unwrap(), (on("2026-12-19").unwrap(), None));
    assert_eq!(w("anytime").unwrap(), (ParsedWhen::Anytime, None));
    assert_eq!(w("随时").unwrap(), (ParsedWhen::Anytime, None));
    assert_eq!(w("8pm").unwrap(), (on(D).unwrap(), Some("20:00".into())));
    for bad in ["", "fri lunch", "2月30日", "someday 8pm", "banana"] {
        let err = w(bad).unwrap_err();
        assert_eq!(err.code().as_str(), "invalid_argument", "{bad}");
    }
}

#[test]
fn bad_today_is_an_error() {
    assert!(nlp_date::parse("tom", "2026-02-30").is_err());
}

/// 新增语言只注册词典，不改解析框架：两种语言都在注册表里，混写也能识别。
#[test]
fn lexicons_are_registered_per_locale() {
    let locales = nlp_date::locales();
    assert!(locales.contains(&"zh-Hans"), "{locales:?}");
    assert!(locales.contains(&"en"), "{locales:?}");
    check("明天 8pm 跑步", on("2026-12-19"), Some("20:00"), "跑步");
}

/// 常用英文词不能被当成前缀或时刻：some（someday 的前缀）、3 a day（a 不是 am）。
#[test]
fn common_words_are_not_dates() {
    check("buy some milk", None, None, "buy some milk");
    check("vitamins 3 a day", None, None, "vitamins 3 a day");
    check("next steps", None, None, "next steps");
    check("in 3 places", None, None, "in 3 places");
}

/// UX10 后半：用户撤回识别后，那段按纯文本留在标题里，不加日期。
#[test]
fn reverted_spans_stay_plain_text() {
    let p = nlp_date::parse_ignoring("tom", D, &["tom".into()]).unwrap();
    assert_eq!(p.when, None);
    assert_eq!(p.title, "tom");
    assert!(p.spans.is_empty());
    // 只撤回日期，时间仍然识别。
    let p = nlp_date::parse_ignoring("Tom 8pm call", D, &["tom".into()]).unwrap();
    assert_eq!(p.when, on(D));
    assert_eq!(p.reminder_time.as_deref(), Some("20:00"));
    assert_eq!(p.title, "Tom call");
}
