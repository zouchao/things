//! I3：When / 截止日输入框的候选（Things 的自然语言表，articles 9780167、2803579）。
//! 整段输入给出一组候选，界面按顺序列成建议行；纯函数，"今天"由调用方注入。
//! D = 2026-12-18 是星期五。

use daybook_core::nlp_date::{
    self, CandidateLabel, CandidateMode, DateCandidate, OffsetUnit, ParsedWhen,
};

const D: &str = "2026-12-18";

fn when(text: &str) -> Vec<DateCandidate> {
    nlp_date::candidates(text, D, CandidateMode::When, false).unwrap()
}

fn deadline(text: &str) -> Vec<DateCandidate> {
    nlp_date::candidates(text, D, CandidateMode::Deadline, false).unwrap()
}

/// 候选的日子（`on` 的日期；今晚、某天、随时用词）和提醒时间，按顺序。
fn days(list: &[DateCandidate]) -> Vec<String> {
    list.iter()
        .map(|c| {
            let day = match &c.when {
                ParsedWhen::On(d) => d.clone(),
                ParsedWhen::Evening => "evening".into(),
                ParsedWhen::Someday => "someday".into(),
                ParsedWhen::Anytime => "anytime".into(),
            };
            match &c.time {
                Some(t) => format!("{day} {t}"),
                None => day,
            }
        })
        .collect()
}

fn first(text: &str) -> String {
    days(&when(text))
        .first()
        .cloned()
        .unwrap_or_else(|| panic!("{text}: no candidates"))
}

#[test]
fn the_article_table_in_english() {
    let table = [
        ("tod", "2026-12-18"),
        ("today", "2026-12-18"),
        ("tom", "2026-12-19"),
        ("10-3", "2027-10-03"),
        ("10-3 9", "2027-10-03 09:00"),
        ("2p", "2026-12-18 14:00"),
        ("17d", "2027-01-04"),
        ("3w", "2027-01-08"),
        ("2mo", "2027-02-18"),
        ("1y", "2027-12-18"),
        ("17d from jul9", "2027-07-26"),
        ("jul9 + 17d", "2027-07-26"),
        ("jul9+17d", "2027-07-26"),
        ("wed jul", "2027-07-07"),
        ("3rd wed jul", "2027-07-21"),
        ("3rd wed jul 2028", "2028-07-19"),
        ("last fri jul", "2027-07-30"),
        ("in 10 weeks", "2027-02-26"),
        ("next week", "2026-12-21"),
        ("tues 8am", "2026-12-22 08:00"),
        ("1 week after mar 10", "2027-03-17"),
    ];
    for (text, want) in table {
        assert_eq!(first(text), want, "{text}");
    }
}

#[test]
fn the_article_table_in_chinese() {
    let table = [
        ("今天", "2026-12-18"),
        ("明天", "2026-12-19"),
        ("下午2点", "2026-12-18 14:00"),
        ("17天后", "2027-01-04"),
        ("3周后", "2027-01-08"),
        ("2个月后", "2027-02-18"),
        ("1年后", "2027-12-18"),
        ("下周", "2026-12-21"),
        ("周三", "2026-12-23"),
        ("下周三", "2026-12-23"),
        ("7月第三个周三", "2027-07-21"),
        ("7月最后一个周五", "2027-07-30"),
        ("2028年7月第三个周三", "2028-07-19"),
        ("明天 9点", "2026-12-19 09:00"),
        ("明天下午3点", "2026-12-19 15:00"),
        ("7月9日+17天", "2027-07-26"),
    ];
    for (text, want) in table {
        assert_eq!(first(text), want, "{text}");
    }
}

/// 「wed jul」列出七月的每个星期三；「周三」列出接下来的几个星期三（Things 的建议列表）。
#[test]
fn ambiguous_inputs_give_several_suggestions() {
    assert_eq!(
        days(&when("wed jul")),
        ["2027-07-07", "2027-07-14", "2027-07-21", "2027-07-28"]
    );
    assert_eq!(
        days(&when("7月周三")),
        ["2027-07-07", "2027-07-14", "2027-07-21", "2027-07-28"]
    );
    assert_eq!(
        days(&when("周三")),
        ["2026-12-23", "2026-12-30", "2027-01-06", "2027-01-13"]
    );
    assert_eq!(
        days(&when("wednesday")),
        ["2026-12-23", "2026-12-30", "2027-01-06", "2027-01-13"]
    );
    // 「10-3 9」：9 点没说上午下午，两个都给（文章：9AM/PM on October 3）。
    assert_eq!(
        days(&when("10-3 9")),
        ["2027-10-03 09:00", "2027-10-03 21:00"]
    );
    assert_eq!(
        days(&when("tom 10")),
        ["2026-12-19 10:00", "2026-12-19 22:00"]
    );
    // 一个数字：这个月（或下个月）的那一天，和 N 天后（Things 的「10」）；后面是三天的 10 点（K2）。
    assert_eq!(
        days(&when("10")),
        [
            "2027-01-10",
            "2026-12-28",
            "2026-12-18 10:00",
            "2026-12-19 10:00",
            "2026-12-20 10:00"
        ]
    );
}

/// 边输入边给：前缀就有建议（「to」→ 今天、明天、今晚；「t」还有星期二、星期四）。
#[test]
fn prefixes_already_suggest() {
    assert_eq!(days(&when("to")), ["2026-12-18", "2026-12-19", "evening"]);
    assert_eq!(
        days(&when("t")),
        [
            "2026-12-18",
            "2026-12-19",
            "evening",
            "2026-12-22",
            "2026-12-24"
        ]
    );
    assert_eq!(first("tomo"), "2026-12-19");
    // 单位的缩写不当月份的前缀：「17d」只有 17 天后。
    assert_eq!(days(&when("17d")), ["2027-01-04"]);
    assert_eq!(first("some"), "someday");
    assert_eq!(first("in 10 w"), "2027-02-26");
    assert_eq!(first("明"), "2026-12-19");
    assert_eq!(first("某"), "someday");
}

/// 区域设置的日月顺序：日在前的区域里「10-3」是 3 月 10 日。
#[test]
fn numeric_dates_follow_the_region_order() {
    let dm = nlp_date::candidates("10-3", D, CandidateMode::When, true).unwrap();
    assert_eq!(days(&dm), ["2027-03-10"]);
    assert_eq!(first("10/3"), "2027-10-03");
    assert_eq!(first("12-25"), "2026-12-25");
    assert_eq!(first("10-3-2028"), "2028-10-03");
    assert_eq!(first("2027-01-08"), "2027-01-08");
}

/// 文章：提醒只跟开始日期走。截止日模式丢掉时间，并在候选上标明（界面在这一行说）。
#[test]
fn deadlines_ignore_times() {
    let w = when("tues 8am");
    assert_eq!(w[0].time.as_deref(), Some("08:00"));
    assert!(!w[0].time_ignored);
    let d = deadline("tues 8am");
    assert_eq!(days(&d)[0], "2026-12-22");
    assert!(d[0].time_ignored);
    assert_eq!(d[0].time, None);
    // 两个钟点的候选在截止日里是同一天，只留一个。
    assert_eq!(days(&deadline("10-3 9")), ["2027-10-03"]);
    // 截止日没有今晚、某天、随时：今晚算今天。
    assert_eq!(days(&deadline("to")), ["2026-12-18", "2026-12-19"]);
    assert!(deadline("someday").is_empty());
    assert!(deadline("anytime").is_empty());
}

/// 标签：建议行左边写什么（相对的「10 周后」或日期本身），右边由界面按另一种写法补上。
#[test]
fn labels_say_how_the_input_was_written() {
    assert_eq!(
        when("in 10 weeks")[0].label,
        CandidateLabel::Offset {
            count: 10,
            unit: OffsetUnit::Week
        }
    );
    assert_eq!(
        when("10w")[0].label,
        CandidateLabel::Offset {
            count: 10,
            unit: OffsetUnit::Week
        }
    );
    assert_eq!(
        when("2个月后")[0].label,
        CandidateLabel::Offset {
            count: 2,
            unit: OffsetUnit::Month
        }
    );
    assert_eq!(when("tod")[0].label, CandidateLabel::Today);
    assert_eq!(when("明天")[0].label, CandidateLabel::Tomorrow);
    assert_eq!(when("tonight")[0].label, CandidateLabel::Evening);
    assert_eq!(when("someday")[0].label, CandidateLabel::Someday);
    assert_eq!(when("3rd wed jul")[0].label, CandidateLabel::Date);
    assert_eq!(when("17d from jul9")[0].label, CandidateLabel::Date);
}

/// 每个候选带一段规范文字：交给 Jump Start（`parse_when`）得到同一个日期和提醒，应用时仍是一条命令、一次撤销。
#[test]
fn every_candidate_round_trips_through_jump_start() {
    let inputs = [
        "tod",
        "t",
        "10-3 9",
        "2p",
        "17d",
        "2mo",
        "17d from jul9",
        "wed jul",
        "last fri jul",
        "next week",
        "tues 8am",
        "tonight 8",
        "tonight 8am",
        "tonight 9pm",
        "someday",
        "anytime",
        "周三",
        "明天 9点",
        "7月最后一个周五",
        "下午2点",
        "10",
        "12am",
        "12pm",
    ];
    for text in inputs {
        for c in when(text) {
            let (w, t) = nlp_date::parse_when(&c.text, D)
                .unwrap_or_else(|e| panic!("{text} → `{}`: {e:?}", c.text));
            assert_eq!(
                (w, t),
                (c.when.clone(), c.time.clone()),
                "{text} → `{}`",
                c.text
            );
        }
    }
}

/// 写了年份但已经过去（D 是 2026-12-18）：开始日期和截止日都不能排在今天以前。
#[test]
fn past_dates_give_nothing() {
    assert!(when("3rd wed jul 2026").is_empty());
    assert!(deadline("2026-07-15").is_empty());
}

#[test]
fn nonsense_and_impossible_dates_give_nothing() {
    for text in [
        "",
        "   ",
        "banana",
        "2月30日",
        "13-45",
        "feb 30",
        "5th fri feb 2027",
        "zzz jul",
    ] {
        assert!(when(text).is_empty(), "{text}: {:?}", days(&when(text)));
    }
}

/// 输入法组字期间的拼音不是输入（G1）：界面不送进来；送进来的拼音字母也不会被当成日期乱猜。
#[test]
fn pinyin_letters_are_not_dates() {
    for text in ["mingtian", "zhousan", "xiawu"] {
        assert!(when(text).is_empty(), "{text}: {:?}", days(&when(text)));
    }
}

#[test]
fn the_list_is_short() {
    assert!(when("s").len() <= 8);
    assert!(when("wed jul").len() <= 8);
}

/// 旧的接口不变：标题里的解析、整段解析照旧。
#[test]
fn the_old_parsers_are_unchanged() {
    let p = nlp_date::parse("写周报 fri 8pm", D).unwrap();
    assert_eq!(p.when, Some(ParsedWhen::On("2026-12-25".into())));
    assert_eq!(p.title, "写周报");
    assert!(nlp_date::parse_when("wed jul", D).is_err());
}

fn at(text: &str, now: &str) -> Vec<DateCandidate> {
    nlp_date::candidates_at(text, D, now, CandidateMode::When, false).unwrap()
}

/// K2：只有时间（「3pm」「15:00」「下午3点」「15点」）给三天：今天（那个时刻还没过）、明天、后天，都带提醒。
/// 右边一列和别的建议一样（今天、明天写日期，后天写「2 天后」）：标签是今天、明天、日期。
#[test]
fn a_time_alone_offers_today_tomorrow_and_the_day_after() {
    for text in ["3pm", "15:00", "下午3点", "15点", "3 pm", "at 3pm"] {
        assert_eq!(
            days(&at(text, "09:00")),
            ["2026-12-18 15:00", "2026-12-19 15:00", "2026-12-20 15:00"],
            "{text}"
        );
    }
    let list = at("3pm", "09:00");
    let labels: Vec<CandidateLabel> = list.iter().map(|c| c.label).collect();
    assert_eq!(
        labels,
        [
            CandidateLabel::Today,
            CandidateLabel::Tomorrow,
            CandidateLabel::Date
        ]
    );
}

/// 那个时刻今天已经过了（或正是现在）：不给今天，只有明天、后天。
#[test]
fn a_time_already_past_skips_today() {
    assert_eq!(
        days(&at("8am", "09:00")),
        ["2026-12-19 08:00", "2026-12-20 08:00"]
    );
    assert_eq!(
        days(&at("下午3点", "15:00")),
        ["2026-12-19 15:00", "2026-12-20 15:00"]
    );
    assert_eq!(
        days(&at("15:00", "14:59")),
        ["2026-12-18 15:00", "2026-12-19 15:00", "2026-12-20 15:00"]
    );
    assert_eq!(at("3pm", "09:00")[0].label, CandidateLabel::Today);
    assert_eq!(at("8am", "09:00")[0].label, CandidateLabel::Tomorrow);
}

/// 「15pm」不是合法的 12 小时制；Things 宽容地接受，这里也一样：13–23 点后面的 pm 不改意思，就是 15:00。
/// 「15am」仍然不是时间。
#[test]
fn fifteen_pm_is_fifteen_hundred() {
    assert_eq!(days(&at("15pm", "09:00")), days(&at("15:00", "09:00")));
    assert_eq!(first("tom 15pm"), "2026-12-19 15:00");
    assert!(at("15am", "09:00").is_empty());
    let p = nlp_date::parse("开会 15pm", D).unwrap();
    assert_eq!(p.reminder_time.as_deref(), Some("15:00"));
    assert_eq!(p.title, "开会");
}

/// 单独一个数字：先是日子（这个月的那一天、N 天后），后面是钟点。没说上下午的 1–11 点，
/// 今天上午已过就给今天晚上的那个点，明天、后天按上午。
#[test]
fn a_bare_number_also_reads_as_a_time() {
    assert_eq!(
        days(&at("9", "08:00")),
        [
            "2027-01-09",
            "2026-12-27",
            "2026-12-18 09:00",
            "2026-12-19 09:00",
            "2026-12-20 09:00"
        ]
    );
    assert_eq!(
        days(&at("9", "09:00")),
        [
            "2027-01-09",
            "2026-12-27",
            "2026-12-18 21:00",
            "2026-12-19 09:00",
            "2026-12-20 09:00"
        ]
    );
    // 「9点」也一样；「上午9点」说了上午，今天过了就是明天。
    assert_eq!(days(&at("9点", "10:00"))[0], "2026-12-18 21:00");
    assert_eq!(
        days(&at("上午9点", "10:00")),
        ["2026-12-19 09:00", "2026-12-20 09:00"]
    );
    // 晚上 10 点以后连晚上的点也过了。
    assert_eq!(
        days(&at("9", "22:00"))[2..],
        ["2026-12-19 09:00", "2026-12-20 09:00"]
    );
}

/// 截止日没有提醒：只有时间时给三天（今天是否还来得及不影响截止日），时间丢掉并标明。
#[test]
fn a_time_alone_in_a_deadline_gives_days_without_time() {
    let d = nlp_date::candidates_at("3pm", D, "16:00", CandidateMode::Deadline, false).unwrap();
    assert_eq!(days(&d), ["2026-12-19", "2026-12-20"]);
    assert!(d.iter().all(|c| c.time_ignored));
}

/// 不知道现在几点（旧的 `candidates`）：今天总在。
#[test]
fn without_a_clock_time_today_is_kept() {
    assert_eq!(
        days(&when("8am")),
        ["2026-12-18 08:00", "2026-12-19 08:00", "2026-12-20 08:00"]
    );
}

/// 时间候选的规范文字也交给 Jump Start（同一个日子和提醒，一次撤销）。
#[test]
fn time_candidates_round_trip_through_jump_start() {
    for text in ["3pm", "15pm", "15:00", "下午3点", "15点", "9", "8am"] {
        for c in at(text, "09:00") {
            let (w, t) = nlp_date::parse_when(&c.text, D).unwrap();
            assert_eq!(
                (w, t),
                (c.when.clone(), c.time.clone()),
                "{text} → `{}`",
                c.text
            );
        }
    }
}

/// Jump Start 的「添加提醒」（K2）：项已有日期时界面把日期写在时间前面（「2027-01-05 3pm」），候选是那一天的那个时刻。
#[test]
fn a_date_before_the_time_keeps_that_day() {
    assert_eq!(days(&at("2027-01-05 3pm", "16:00")), ["2027-01-05 15:00"]);
    assert_eq!(
        days(&at("2027-01-05 9", "16:00")),
        ["2027-01-05 09:00", "2027-01-05 21:00"]
    );
    assert_eq!(days(&at("tonight 8", "16:00")), ["evening 20:00"]);
}
