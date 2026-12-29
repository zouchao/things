//! 搜索规范化与结果类型（design.md §4.7）。

use caseless::Caseless;
use unicode_normalization::UnicodeNormalization;
use unicode_segmentation::UnicodeSegmentation;

use crate::Status;

/// 规范化规则的版本。规则或所依赖的 Unicode 数据版本改变时递增，库打开时据此重建索引。
/// v1：NFKC → full case folding（caseless 0.2，Unicode 16）→ NFC（unicode-normalization 0.1）。
pub const NORMALIZATION_VERSION: i64 = 1;

/// 索引与查询共用的规范化：`NFKC → Unicode full case folding → NFC`。
/// 全角转半角、兼容字符展开、分解/预组合等价、ß → ss；中文不变。
pub fn normalize_for_search(text: &str) -> String {
    text.nfkc().default_case_fold().nfc().collect()
}

/// 搜索范围。
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum SearchScope {
    /// 活动标题：领域、项目、分组标题、标签，最多 8 条任务（列表和标签不计入）。
    QuickFind,
    /// 继续搜索：标题、备注、清单、标签名，含日志；不含垃圾箱。
    Full,
}

/// 搜索投影的种类（N58）：`search_docs.kind` 的封闭集，schema 的 CHECK 约束就是这六个
/// （migrations.rs：`kind IN ('todo','project','note','area','heading','tag')`）。
/// 比 `ItemKind` 多了领域、分组标题、标签：它们不是 `items` 的行，但 Quick Find 找得到。
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)]
pub enum SearchHitKind {
    Todo,
    Project,
    Note,
    Area,
    Heading,
    Tag,
}

impl SearchHitKind {
    pub fn as_str(&self) -> &'static str {
        match self {
            SearchHitKind::Todo => "todo",
            SearchHitKind::Project => "project",
            SearchHitKind::Note => "note",
            SearchHitKind::Area => "area",
            SearchHitKind::Heading => "heading",
            SearchHitKind::Tag => "tag",
        }
    }

    /// 读库：投影的种类由 `index_item`（items.kind）和 `index_named`（area / heading / tag）写入，
    /// 列上的 CHECK 约束保证只有这六个值。
    pub(crate) fn parse(s: &str) -> SearchHitKind {
        match s {
            "project" => SearchHitKind::Project,
            "note" => SearchHitKind::Note,
            "area" => SearchHitKind::Area,
            "heading" => SearchHitKind::Heading,
            "tag" => SearchHitKind::Tag,
            _ => SearchHitKind::Todo,
        }
    }

    /// 是不是 `items` 的一行（任务、项目、注）：Quick Find 的任务配额和正文片段都只看这三种。
    pub(crate) fn is_item(self) -> bool {
        matches!(
            self,
            SearchHitKind::Todo | SearchHitKind::Project | SearchHitKind::Note
        )
    }
}

/// 一条搜索结果：原文标题，不是规范化文本。
#[derive(Debug, Clone, PartialEq)]
pub struct SearchHit {
    pub id: String,
    pub kind: SearchHitKind,
    pub title: String,
    pub status: Status,
    /// 命中在标题（否则只在备注、清单或标签名）。
    pub in_title: bool,
    /// 分组标题所在的项目；任务所在的项目。
    pub project_id: Option<String>,
    /// 已在日志里（只有继续搜索会返回）。
    pub logged: bool,
    /// 标题里的高亮，UTF-16 偏移。
    pub title_ranges: Vec<TextRange>,
    /// 继续搜索只在正文命中时：命中的那一行原文和高亮。
    pub snippet: Option<Snippet>,
}

/// 一段高亮：UTF-16 偏移和长度（Swift `NSRange`、C# `string` 直接可用），落在字素边界上。
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct TextRange {
    pub start: usize,
    pub len: usize,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Snippet {
    pub text: String,
    pub ranges: Vec<TextRange>,
}

/// 查询在原文里的高亮（design.md §4.7「高亮回映原文的字素边界」）。
/// 规范化会改变长度（ß → ss、ﬁ → fi、分解音符合并），所以按字素逐个规范化，记下每个字素
/// 在规范化文本里的范围；匹配落在规范化文本上，再扩到覆盖它的完整字素。不重叠，从左到右。
pub fn highlight_ranges(original: &str, query: &str) -> Vec<TextRange> {
    let needle = normalize_for_search(query.trim());
    if needle.is_empty() {
        return Vec::new();
    }
    // (规范化文本里的结束字节, 原文 UTF-16 起点, UTF-16 长度)
    let mut map: Vec<(usize, usize, usize)> = Vec::new();
    let mut folded = String::new();
    let mut utf16 = 0;
    for g in original.graphemes(true) {
        folded.push_str(&normalize_for_search(g));
        let units = g.encode_utf16().count();
        map.push((folded.len(), utf16, units));
        utf16 += units;
    }
    let grapheme_at = |byte: usize| map.partition_point(|(end, _, _)| *end <= byte);
    let mut out: Vec<TextRange> = Vec::new();
    let mut from = 0;
    while let Some(found) = folded[from..].find(&needle) {
        let s = from + found;
        let e = s + needle.len();
        let (first, last) = (grapheme_at(s), grapheme_at(e - 1));
        let start = map[first].1;
        let end = map[last].1 + map[last].2;
        match out.last_mut() {
            Some(prev) if start < prev.start + prev.len => {}
            _ => out.push(TextRange {
                start,
                len: end - start,
            }),
        }
        from = e;
    }
    out
}

#[cfg(test)]
mod tests {
    use super::*;

    /// N58：`SearchHitKind` 的六个变体和 `search_docs.kind` 的写法一一对应
    /// （migrations.rs 的 CHECK 约束；写入点只有 index_item 和 index_named）。
    #[test]
    fn search_hit_kind_spelling_round_trips() {
        for (kind, spelling) in [
            (SearchHitKind::Todo, "todo"),
            (SearchHitKind::Project, "project"),
            (SearchHitKind::Note, "note"),
            (SearchHitKind::Area, "area"),
            (SearchHitKind::Heading, "heading"),
            (SearchHitKind::Tag, "tag"),
        ] {
            assert_eq!(kind.as_str(), spelling);
            assert_eq!(SearchHitKind::parse(spelling), kind);
        }
        // 任务配额和正文片段只看 items 的三种。
        assert!(SearchHitKind::Todo.is_item());
        assert!(SearchHitKind::Project.is_item());
        assert!(SearchHitKind::Note.is_item());
        assert!(!SearchHitKind::Area.is_item());
        assert!(!SearchHitKind::Heading.is_item());
        assert!(!SearchHitKind::Tag.is_item());
    }
}
