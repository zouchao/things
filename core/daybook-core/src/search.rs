//! 搜索规范化与结果类型（design.md §4.7）。

use caseless::Caseless;
use unicode_normalization::UnicodeNormalization;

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
    /// 标题，最多 8 条任务，项目不计入。
    QuickFind,
    /// 标题、备注和清单。
    Full,
}

/// 一条搜索结果：原文标题，不是规范化文本。
#[derive(Debug, Clone, PartialEq)]
pub struct SearchHit {
    pub id: String,
    /// `todo` 或 `project`。
    pub kind: String,
    pub title: String,
    pub status: Status,
    /// 命中在标题（否则只在备注或清单）。
    pub in_title: bool,
}
