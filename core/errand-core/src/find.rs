//! Find Items（N43，Things 支持文章 9596775 的 Find Items）：只读查询，返回命中的 ID。
//!
//! 和界面上的搜索（`search.rs`、快速查找、继续搜索）是两回事：那两处一行没改。
//! 这里照文章那张筛选表判定，标题和备注是「含有这段文字」（大小写、全角、重音不论，
//! 用 `normalize_for_search`，和搜索同一套规范化），不是全文检索的分词。
//!
//! 范围：库里所有没有打墓碑的行——任务、笔记、项目（含垃圾箱里的、已入日志的、重复模板）、
//! 分组标题（含已归档的）、领域。和 N41 用「各列表取并集」得到的范围一致。
//!
//! 时间：创建 / 修改 / 完成在库里是绝对时间戳（毫秒），区间也按毫秒给，比较与时区无关。
//! 提醒在库里是「开始日 + 本地时刻」，没有绝对时间戳，所以它的区间按本地墙上时间
//! `YYYY-MM-DDTHH:MM` 给（定长，可以直接比字符串），由平台层把绝对时刻换算成本地。

use rusqlite::Connection;

use crate::date::Day;
use crate::domain::ItemStatus;
use crate::CoreError;

/// 结果上限（Things：「Results are limited to a maximum of 500 items」）。
pub const FIND_LIMIT: usize = 500;

/// 项的类型。笔记（N31）在快捷指令里算任务，和 N41 一样。
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum FindKind {
    Todo,
    Heading,
    Project,
    Area,
}

impl FindKind {
    pub fn as_str(&self) -> &'static str {
        match self {
            FindKind::Todo => "todo",
            FindKind::Heading => "heading",
            FindKind::Project => "project",
            FindKind::Area => "area",
        }
    }

    pub fn parse(name: &str) -> Option<Self> {
        match name {
            "todo" => Some(FindKind::Todo),
            "heading" => Some(FindKind::Heading),
            "project" => Some(FindKind::Project),
            "area" => Some(FindKind::Area),
            _ => None,
        }
    }
}

/// Things 的 Start：On Date / Anytime / Someday。收件箱另看 `is_inbox`。
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum FindStart {
    OnDate,
    Anytime,
    Someday,
}

impl FindStart {
    pub fn as_str(&self) -> &'static str {
        match self {
            FindStart::OnDate => "on_date",
            FindStart::Anytime => "anytime",
            FindStart::Someday => "someday",
        }
    }

    pub fn parse(name: &str) -> Option<Self> {
        match name {
            "on_date" => Some(FindStart::OnDate),
            "anytime" => Some(FindStart::Anytime),
            "someday" => Some(FindStart::Someday),
            _ => None,
        }
    }
}

/// Sort by（文章的八种）。都是升序；没有值的排在最后。`None` 是库里的顺序（手动排序值）。
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum FindSort {
    Title,
    Start,
    Reminder,
    Deadline,
    Completion,
    Creation,
    Modification,
    Random,
}

impl FindSort {
    pub fn as_str(&self) -> &'static str {
        match self {
            FindSort::Title => "title",
            FindSort::Start => "start",
            FindSort::Reminder => "reminder",
            FindSort::Deadline => "deadline",
            FindSort::Completion => "completion",
            FindSort::Creation => "creation",
            FindSort::Modification => "modification",
            FindSort::Random => "random",
        }
    }

    pub fn parse(name: &str) -> Option<Self> {
        match name {
            "title" => Some(FindSort::Title),
            "start" => Some(FindSort::Start),
            "reminder" => Some(FindSort::Reminder),
            "deadline" => Some(FindSort::Deadline),
            "completion" => Some(FindSort::Completion),
            "creation" => Some(FindSort::Creation),
            "modification" => Some(FindSort::Modification),
            "random" => Some(FindSort::Random),
            _ => None,
        }
    }
}

/// 绝对时间戳的区间，两端都含；`None` 的那一端不设限。两端相同就是「等于这一刻」。
#[derive(Debug, Clone, Copy, Default, PartialEq, Eq)]
pub struct StampRange {
    pub from: Option<i64>,
    pub to: Option<i64>,
}

impl StampRange {
    fn holds(&self, at: Option<i64>) -> bool {
        match at {
            None => false,
            Some(at) => {
                self.from.is_none_or(|from| at >= from) && self.to.is_none_or(|to| at <= to)
            }
        }
    }
}

/// 提醒的区间：本地墙上时间 `YYYY-MM-DDTHH:MM`，两端都含。
#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct ReminderRange {
    pub from: Option<String>,
    pub to: Option<String>,
}

impl ReminderRange {
    fn holds(&self, at: Option<&str>) -> bool {
        match at {
            None => false,
            Some(at) => {
                self.from.as_deref().is_none_or(|from| at >= from)
                    && self.to.as_deref().is_none_or(|to| at <= to)
            }
        }
    }
}

/// Find Items 的筛选。`None` / 空的字段不筛。标签给 ID（名字由平台层解析，库里没有时报错）。
#[derive(Debug, Clone, PartialEq)]
pub struct FindQuery {
    pub kind: Option<FindKind>,
    pub title: Option<String>,
    pub notes: Option<String>,
    /// 所属：任务的项目或领域、分组标题的项目、项目的领域。
    pub parent_id: Option<String>,
    pub is_inbox: Option<bool>,
    pub start: Option<FindStart>,
    /// 开始日等于这一天（`YYYY-MM-DD`）。
    pub start_date: Option<String>,
    /// 今晚（开始日是今天且标了今晚）。
    pub evening: Option<bool>,
    pub reminder_date: Option<ReminderRange>,
    /// 截止日等于这一天。
    pub deadline: Option<String>,
    /// 直接打上的标签。
    pub tag: Option<String>,
    /// 直接打上的或从领域、项目继承的标签（Things 的 All Matching Tags）。
    pub all_matching_tags: Option<String>,
    pub status: Option<ItemStatus>,
    pub completion_date: Option<StampRange>,
    pub is_logged: Option<bool>,
    pub creation_date: Option<StampRange>,
    pub modification_date: Option<StampRange>,
    pub id: Option<String>,
    pub sort: Option<FindSort>,
    pub limit: usize,
}

impl Default for FindQuery {
    fn default() -> Self {
        FindQuery {
            kind: None,
            title: None,
            notes: None,
            parent_id: None,
            is_inbox: None,
            start: None,
            start_date: None,
            evening: None,
            reminder_date: None,
            deadline: None,
            tag: None,
            all_matching_tags: None,
            status: None,
            completion_date: None,
            is_logged: None,
            creation_date: None,
            modification_date: None,
            id: None,
            sort: None,
            limit: FIND_LIMIT,
        }
    }
}

pub(crate) fn find(
    _conn: &Connection,
    _query: &FindQuery,
    _today: Day,
) -> Result<Vec<String>, CoreError> {
    Ok(Vec::new())
}