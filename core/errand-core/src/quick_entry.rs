//! 录入（C2：T18、T19、T25、T26 前半句）。四个入口共用这里：
//! - 快速添加：`Command::QuickEntry`，标题里的自然语言日期由核心解析（`nlp_date`）；
//! - Jump Start 输入框：`Command::JumpStart`，整段文字是日期；
//! - URL scheme 与 CLI：`Core::open_url`（CLI 把参数拼成同一个 URL，经本地 socket 交给正在运行的应用）；
//! - 列表中粘贴多行：`Command::CreateTodos`，一个命令、一个撤销组。
//!
//! 命令在 `ops.rs` 里只有一行分支：这里通过 `Sink` 在同一个事务和撤销组里执行普通命令。

use rusqlite::{Connection, OptionalExtension};

use crate::date::Day;
use crate::domain::{CreateTarget, NewTodo, WhenInput};
use crate::nlp_date::{self, ParsedWhen};
use crate::{views, Command, CoreError, View};

/// 新建一个任务的输入。字段名与 `errand://add` 的参数一致。
#[derive(Debug, Clone, PartialEq, Eq, Default)]
pub struct EntryInput {
    pub title: String,
    pub notes: String,
    /// 自然语言或 `YYYY-MM-DD`，整段都要识别（`nlp_date::parse_when`）。
    pub when: Option<String>,
    /// 同上，但只能是具体日期。
    pub deadline: Option<String>,
    /// 项目或领域：ID，或者不分大小写的完整名称（同名时报错，不猜）；`no_list` 是无项目（随时）。
    pub list: Option<String>,
    /// 快速添加：从标题里识别日期和时间（`when` 为空时才用）。外部入口的标题按原文保存。
    pub parse_title: bool,
    /// 用户撤回的识别片段，按纯文本保留（UX10）。
    pub ignored: Vec<String>,
    /// 标签：ID 或不分大小写的完整名称（C3）。任何一个不存在就整个请求失败；外部输入不新建标签。
    pub tags: Vec<String>,
    /// 快速添加面板里新建的标签名（N19，Things 的 Quick Entry 里「新建标签“…”」）：和新任务在同一个撤销组里建；
    /// 已有同名（不分大小写）的标签时用那一个。外部入口（URL、CLI）不填。
    pub new_tags: Vec<String>,
    /// 清单项（N19），按顺序；空白的丢掉。
    pub checklist: Vec<String>,
}

/// `errand://` 的结果。`show` 只读，由界面层负责定位。
#[derive(Debug, Clone, PartialEq)]
pub enum UrlOutcome {
    Created {
        id: String,
    },
    ShowItem {
        id: String,
    },
    ShowView {
        view: String,
    },
    /// 改了一个已有的对象（L2：领域改名、删除领域），`id` 是它的 ID。
    Changed {
        id: String,
    },
    /// `errand://windows`（N2，`errand windows`）：上次存下的窗口布局，只读。
    Windows {
        layout: Vec<crate::WindowState>,
    },
    /// `errand://copy`（N37，`errand copy`）：一段文字，和界面里的「拷贝为」一样。只读。
    Text {
        text: String,
    },
}

/// 一个 URL 解析后的请求。
#[derive(Debug, Clone, PartialEq, Eq)]
pub(crate) enum UrlRequest {
    Add(EntryInput),
    ShowItem(String),
    ShowView(String),
    /// `show?ids=a,b,c`（N44）：几项一起放进特殊列表，和快捷指令的 Show Items 传多项一样。
    ShowItems(Vec<String>),
    /// `rename-area` / `delete-area`（L2）：`area` 是领域 ID 或名称，原样交给 `resolve_area`。
    RenameArea {
        area: String,
        title: String,
    },
    DeleteArea {
        area: String,
    },
    /// `reorder-area` / `reorder-project`（N6）：侧边栏的拖动排序。名称或 ID 原样交给核心解析；
    /// `area` 为 `None` 是留在原来的领域，`Some("")` 是不属于领域。
    ReorderArea {
        area: String,
        after: Option<String>,
        before: Option<String>,
    },
    ReorderProject {
        project: String,
        area: Option<String>,
        after: Option<String>,
        before: Option<String>,
    },
    /// `convert-todo`（N12）：任务转换为项目。只认 ID。
    ConvertTodo {
        id: String,
    },
    /// `windows`（N2）：读窗口布局。
    Windows,
    /// `copy`（N37）：`id` 和 `show?id=` 一样。
    Copy {
        format: CopyFormat,
        id: String,
    },
}

/// `errand://copy?as=`（N37）：界面里「拷贝为 ›」的三种。
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub(crate) enum CopyFormat {
    Text,
    Json,
    Link,
}

/// 命令在 ops 的事务里执行时需要的写入口。
pub(crate) trait Sink {
    fn conn(&self) -> &Connection;
    fn today(&self) -> Day;
    /// 在同一个事务、同一个撤销组里执行一条普通命令。
    fn run(&mut self, command: &Command) -> Result<Option<String>, CoreError>;
    /// 提醒时刻（`HH:MM`）。提醒命令属于 C4，这里只写字段。
    fn set_reminder(&mut self, id: &str, time: Option<&str>) -> Result<(), CoreError>;
}

fn invalid(reason: impl Into<String>) -> CoreError {
    CoreError::Invalid {
        reason: reason.into(),
    }
}

fn when_input(when: ParsedWhen) -> WhenInput {
    match when {
        ParsedWhen::On(d) => WhenInput::On(d),
        ParsedWhen::Evening => WhenInput::Evening,
        ParsedWhen::Someday => WhenInput::Someday,
        ParsedWhen::Anytime => WhenInput::Anytime,
    }
}

/// 快速添加、URL、CLI：先校验全部字段（任何一项不合法都不写），再新建并排期。
pub(crate) fn create(
    sink: &mut impl Sink,
    input: &EntryInput,
) -> Result<Option<String>, CoreError> {
    let today = sink.today().to_string();
    if input.title.trim().is_empty() && input.notes.trim().is_empty() {
        return Err(invalid("title is empty"));
    }
    let mut title = input.title.trim().to_owned();
    let mut when = match &input.when {
        Some(w) => Some(nlp_date::parse_when(w, &today)?),
        None => None,
    };
    if input.parse_title && when.is_none() {
        let p = nlp_date::parse_ignoring(&input.title, &today, &input.ignored)?;
        if let Some(w) = p.when {
            when = Some((w, p.reminder_time));
            // 只有日期没有标题（"tomorrow"）时保留原文作标题，不丢输入、不建空标题任务。
            if !p.title.is_empty() {
                title = p.title;
            }
        }
    }
    let deadline = match &input.deadline {
        Some(d) => match nlp_date::parse_when(d, &today)? {
            (ParsedWhen::On(day), None) => Some(day),
            (ParsedWhen::Evening, None) => Some(today.clone()),
            _ => return Err(invalid(format!("deadline `{d}` is not a calendar day"))),
        },
        None => None,
    };
    // `no_list`：快速添加的「无项目」（J3，Things 的 Move → No Project）：随时、不属于任何项目。
    let target = match input.list.as_deref().map(str::trim) {
        Some(NO_LIST) => CreateTarget::Anytime,
        Some(list) => resolve_list(sink.conn(), list)?,
        None => CreateTarget::Inbox,
    };
    // 先解析标签：不合法时在写入任何东西之前失败。
    let tags = crate::organize::resolve_tags(sink.conn(), &input.tags)?;
    let Some(id) = sink.run(&Command::Create(NewTodo {
        title,
        notes: input.notes.clone(),
        target,
        after: None,
    }))?
    else {
        return Ok(None);
    };
    if let Some((when, time)) = when {
        schedule(sink, std::slice::from_ref(&id), when, time.as_deref())?;
    }
    if let Some(deadline) = deadline {
        sink.run(&Command::SetDeadline {
            ids: vec![id.clone()],
            deadline,
        })?;
    }
    let mut tags = tags;
    for name in input
        .new_tags
        .iter()
        .map(|n| n.trim())
        .filter(|n| !n.is_empty())
    {
        let tag = match crate::organize::resolve_tags(sink.conn(), &[name.to_owned()]) {
            Ok(found) => found.into_iter().next(),
            Err(CoreError::NotFound { .. }) => sink.run(&Command::CreateTag {
                title: name.to_owned(),
                parent: None,
            })?,
            Err(e) => return Err(e),
        };
        if let Some(tag) = tag.filter(|t| !tags.contains(t)) {
            tags.push(tag);
        }
    }
    if !tags.is_empty() {
        sink.run(&Command::SetTags {
            ids: vec![id.clone()],
            add: tags,
            remove: Vec::new(),
        })?;
    }
    let checklist: Vec<String> = input
        .checklist
        .iter()
        .map(|t| t.trim())
        .filter(|t| !t.is_empty())
        .map(str::to_owned)
        .collect();
    if !checklist.is_empty() {
        sink.run(&Command::AddChecklist {
            item: id.clone(),
            after: None,
            titles: checklist,
        })?;
    }
    Ok(Some(id))
}

/// 排期，带时间时同时设置提醒；不带时间改日期保留原提醒（UX05）。
pub(crate) fn schedule(
    sink: &mut impl Sink,
    ids: &[String],
    when: ParsedWhen,
    time: Option<&str>,
) -> Result<(), CoreError> {
    sink.run(&Command::SetWhen {
        ids: ids.to_vec(),
        when: when_input(when),
    })?;
    if let Some(time) = time {
        for id in ids {
            sink.set_reminder(id, Some(time))?;
        }
    }
    Ok(())
}

/// 列表中粘贴：每行一个任务，归属当前列表，按原顺序放在 `after` 下面（没有时放在末尾）。
pub(crate) fn paste(
    sink: &mut impl Sink,
    text: &str,
    target: &CreateTarget,
    after: Option<&str>,
) -> Result<Option<String>, CoreError> {
    let mut after = after.map(str::to_owned);
    let mut first = None;
    for title in paste_lines(text) {
        let id = sink.run(&Command::Create(NewTodo {
            title,
            notes: String::new(),
            target: target.clone(),
            after: after.clone(),
        }))?;
        if after.is_some() {
            after = id.clone();
        }
        first = first.or(id);
    }
    Ok(first)
}

/// 粘贴文本拆成任务标题：去掉 `-`、`*`、`•`、`1.`、`1)`、`[ ]`、`[x]` 前缀，丢掉空行。
pub fn paste_lines(text: &str) -> Vec<String> {
    text.lines()
        .map(strip_marker)
        .filter(|l| !l.is_empty())
        .map(str::to_owned)
        .collect()
}

fn strip_marker(line: &str) -> &str {
    let mut s = line.trim();
    for bullet in ["- ", "* ", "+ ", "• ", "· "] {
        if let Some(rest) = s.strip_prefix(bullet) {
            s = rest.trim_start();
            break;
        }
    }
    if matches!(s, "-" | "*" | "+" | "•" | "·") {
        return "";
    }
    // 编号：数字后接 `.` 或 `)`，再接空白。
    let digits = s.bytes().take_while(u8::is_ascii_digit).count();
    if digits > 0 && digits <= 3 {
        let rest = &s[digits..];
        for mark in [". ", ") ", "、"] {
            if let Some(r) = rest.strip_prefix(mark) {
                s = r.trim_start();
                break;
            }
        }
    }
    for box_ in ["[ ]", "[x]", "[X]", "[]"] {
        if let Some(rest) = s.strip_prefix(box_) {
            if rest.is_empty() || rest.starts_with(' ') {
                s = rest.trim_start();
                break;
            }
        }
    }
    s
}

/// 快速添加「无项目」的列表键，和移动命令的目标同一个稳定字符串。
pub const NO_LIST: &str = "no_list";

/// 列表参数：项目、领域或分组标题的 ID，或者项目、领域的名称（不分大小写，不含垃圾箱里的）。
fn resolve_list(conn: &Connection, list: &str) -> Result<CreateTarget, CoreError> {
    let list = list.trim();
    let by_id: Option<String> = conn
        .query_row(
            "SELECT 'project' FROM items WHERE id = ?1 AND kind = 'project'
               AND deleted_at IS NULL AND trashed_at IS NULL
             UNION ALL SELECT 'area' FROM areas WHERE id = ?1 AND deleted_at IS NULL
             UNION ALL SELECT 'heading' FROM headings WHERE id = ?1 AND deleted_at IS NULL",
            [list],
            |r| r.get(0),
        )
        .ok();
    match by_id.as_deref() {
        Some("project") => return Ok(CreateTarget::Project(list.into())),
        Some("area") => return Ok(CreateTarget::Area(list.into())),
        Some("heading") => return Ok(CreateTarget::Heading(list.into())),
        _ => {}
    }
    let mut stmt = conn.prepare_cached(
        "SELECT 'project', id FROM items WHERE kind = 'project' AND status = 'open'
           AND deleted_at IS NULL AND trashed_at IS NULL AND is_template = 0
           AND lower(trim(title)) = lower(?1)
         UNION ALL SELECT 'area', id FROM areas WHERE deleted_at IS NULL AND lower(trim(title)) = lower(?1)",
    )?;
    let found: Vec<(String, String)> = stmt
        .query_map([list], |r| Ok((r.get(0)?, r.get(1)?)))?
        .collect::<Result<_, _>>()?;
    match found.as_slice() {
        [] => Err(CoreError::NotFound { id: list.into() }),
        [(kind, id)] if kind == "project" => Ok(CreateTarget::Project(id.clone())),
        [(_, id)] => Ok(CreateTarget::Area(id.clone())),
        _ => Err(invalid(format!(
            "`{list}` names more than one project or area; pass its id"
        ))),
    }
}

/// 外部入口给的领域：ID 或不分大小写的完整名称。不存在 `not_found`，同名多个 `invalid_argument`。
pub(crate) fn resolve_area(conn: &Connection, area: &str) -> Result<String, CoreError> {
    let area = area.trim();
    let found: Vec<String> = conn
        .prepare_cached(
            "SELECT id FROM areas WHERE deleted_at IS NULL AND id = ?1
             UNION ALL
             SELECT id FROM areas WHERE deleted_at IS NULL AND id != ?1
               AND lower(trim(title)) = lower(?1)",
        )?
        .query_map([area], |r| r.get(0))?
        .collect::<Result<_, _>>()?;
    match found.as_slice() {
        [] => Err(CoreError::NotFound { id: area.into() }),
        [id] => Ok(id.clone()),
        [id, ..] if id == area => Ok(id.clone()),
        _ => Err(invalid(format!(
            "`{area}` names more than one area; pass its id"
        ))),
    }
}

/// 项目 ID 或不分大小写的完整名称（N6 的 `reorder-project`）：只认侧边栏里会出现的项目（未删除、未回收）。
pub(crate) fn resolve_project(conn: &Connection, project: &str) -> Result<String, CoreError> {
    let project = project.trim();
    let found: Vec<String> = conn
        .prepare_cached(
            "SELECT id FROM items WHERE kind = 'project' AND deleted_at IS NULL AND trashed_at IS NULL
               AND id = ?1
             UNION ALL
             SELECT id FROM items WHERE kind = 'project' AND deleted_at IS NULL AND trashed_at IS NULL
               AND id != ?1 AND lower(trim(title)) = lower(?1)",
        )?
        .query_map([project], |r| r.get(0))?
        .collect::<Result<_, _>>()?;
    match found.as_slice() {
        [] => Err(CoreError::NotFound { id: project.into() }),
        [id] => Ok(id.clone()),
        [id, ..] if id == project => Ok(id.clone()),
        _ => Err(invalid(format!(
            "`{project}` names more than one project; pass its id"
        ))),
    }
}

/// 内置列表的名字 → 视图键（N30）：Things `show?id=` 的那些（文章 2803573），加上 Errand 的 `trash`。
/// `all-projects` 和视图键 `all_projects` 两种写法都认。Errand 自己的（N34）：`notes`，和一个日期
/// （`2027-01-01`，或视图键 `day:2027-01-01`）的页；今天、明天的日期给「今天」「明天」，过去的日子报错。
pub(crate) fn built_in_list(name: &str, today: Day) -> Result<Option<String>, CoreError> {
    let day = match name.strip_prefix("day:") {
        Some(d) => Some(views::parse_day(d)?),
        None => Day::parse(name),
    };
    if let Some(day) = day {
        return match views::day_view(day, today) {
            Some(view) => Ok(Some(view)),
            None => Err(invalid(format!(
                "`{day}` is in the past; only today and later days have a page"
            ))),
        };
    }
    let key = name.replace('-', "_");
    Ok(match key.as_str() {
        k if views::is_special_list(k) => Some(key),
        _ => View::parse(&key).map(|v| v.as_str().into()),
    })
}

/// 这个 ID 是领域（`area`）还是标签（`tag`）；都不是（或已删除）返回 `None`。
pub(crate) fn area_or_tag(conn: &Connection, id: &str) -> Result<Option<&'static str>, CoreError> {
    let is_area: Option<bool> = conn
        .query_row(
            "SELECT 1 FROM areas WHERE id = ?1 AND deleted_at IS NULL
             UNION ALL SELECT 0 FROM tags WHERE id = ?1 AND deleted_at IS NULL",
            [id],
            |r| r.get(0),
        )
        .optional()?;
    Ok(is_area.map(|area| if area { "area" } else { "tag" }))
}

// ---- errand:// ----

/// 输入时认的 scheme（不分大小写）。`daybook://` 是改名前（N1）的旧名字：备注里、脚本里已有的链接照样能用，
/// 但应用和 CLI 只生成 `errand://`。
const SCHEMES: [&str; 2] = ["errand://", "daybook://"];

/// 解析 `errand://add?…` 与 `errand://show?…`。参数非法时说明是哪一个。
pub(crate) fn parse_url(url: &str) -> Result<UrlRequest, CoreError> {
    let rest = SCHEMES
        .iter()
        .find_map(|scheme| {
            url.get(..scheme.len())
                .filter(|p| p.eq_ignore_ascii_case(scheme))
                .map(|_| &url[scheme.len()..])
        })
        .ok_or_else(|| invalid(format!("`{url}`: scheme must be errand://")))?;
    let (action, query) = rest.split_once('?').unwrap_or((rest, ""));
    let action = action.trim_end_matches('/');
    let mut params: Vec<(String, String)> = Vec::new();
    for pair in query.split('&').filter(|p| !p.is_empty()) {
        let (k, v) = pair.split_once('=').unwrap_or((pair, ""));
        let (k, v) = (decode(k)?, decode(v)?);
        if params.iter().any(|(seen, _)| *seen == k) {
            return Err(invalid(format!("parameter `{k}` given twice")));
        }
        params.push((k, v));
    }
    let allowed: &[&str] = match action {
        "add" => &["title", "notes", "when", "deadline", "list", "tags"],
        "show" => &["id", "view", "ids"],
        "rename-area" => &["area", "title"],
        "delete-area" => &["area"],
        "reorder-area" => &["area", "after", "before"],
        "reorder-project" => &["project", "area", "after", "before"],
        "convert-todo" => &["id"],
        "windows" => &[],
        "copy" => &["as", "id"],
        other => {
            return Err(invalid(format!(
                "unknown action `{other}`; use add, show, rename-area, delete-area, reorder-area, reorder-project, convert-todo, windows or copy"
            )))
        }
    };
    if let Some((k, _)) = params.iter().find(|(k, _)| !allowed.contains(&k.as_str())) {
        return Err(invalid(format!("unknown parameter `{k}` for {action}")));
    }
    let get = |key: &str| {
        params
            .iter()
            .find(|(k, _)| k == key)
            .map(|(_, v)| v.clone())
    };
    if action == "show" {
        return match (get("id"), get("view"), get("ids")) {
            (Some(id), None, None) => Ok(UrlRequest::ShowItem(id)),
            (None, Some(view), None) => Ok(UrlRequest::ShowView(view)),
            (None, None, Some(ids)) => {
                let ids: Vec<String> = ids
                    .split(',')
                    .map(|s| s.trim().to_owned())
                    .filter(|s| !s.is_empty())
                    .collect();
                if ids.is_empty() {
                    return Err(invalid("show needs at least one id in ids"));
                }
                Ok(UrlRequest::ShowItems(ids))
            }
            _ => Err(invalid("show needs exactly one of id, view or ids")),
        };
    }
    if action == "windows" {
        return Ok(UrlRequest::Windows);
    }
    let required = |key: &str| {
        get(key)
            .filter(|v| !v.trim().is_empty())
            .ok_or_else(|| invalid(format!("{action} needs {key}")))
    };
    if action == "copy" {
        let format = match required("as")?.as_str() {
            "text" => CopyFormat::Text,
            "json" => CopyFormat::Json,
            "link" => CopyFormat::Link,
            other => {
                return Err(invalid(format!(
                    "cannot copy as `{other}`; use text, json or link"
                )))
            }
        };
        return Ok(UrlRequest::Copy {
            format,
            id: required("id")?,
        });
    }
    if action == "reorder-area" {
        return Ok(UrlRequest::ReorderArea {
            area: required("area")?,
            after: get("after"),
            before: get("before"),
        });
    }
    if action == "convert-todo" {
        return Ok(UrlRequest::ConvertTodo {
            id: required("id")?,
        });
    }
    if action == "reorder-project" {
        return Ok(UrlRequest::ReorderProject {
            project: required("project")?,
            area: get("area"),
            after: get("after"),
            before: get("before"),
        });
    }
    if action != "add" {
        let area = get("area")
            .filter(|a| !a.trim().is_empty())
            .ok_or_else(|| invalid(format!("{action} needs area")))?;
        return Ok(if action == "delete-area" {
            UrlRequest::DeleteArea { area }
        } else {
            let title = get("title")
                .filter(|t| !t.trim().is_empty())
                .ok_or_else(|| invalid("rename-area needs a non-empty title"))?;
            UrlRequest::RenameArea { area, title }
        });
    }
    let title = get("title").unwrap_or_default();
    if title.trim().is_empty() {
        return Err(invalid("add needs a non-empty title"));
    }
    Ok(UrlRequest::Add(EntryInput {
        title,
        notes: get("notes").unwrap_or_default(),
        when: get("when"),
        deadline: get("deadline"),
        list: get("list"),
        parse_title: false,
        ignored: Vec::new(),
        // `tags=a,b`：逗号分隔（design.md §9.1 的例子 `tags=写作`）。
        tags: get("tags")
            .map(|t| {
                t.split(',')
                    .map(|s| s.trim().to_owned())
                    .filter(|s| !s.is_empty())
                    .collect()
            })
            .unwrap_or_default(),
        new_tags: Vec::new(),
        checklist: Vec::new(),
    }))
}

/// 百分号解码（UTF-8），`+` 是空格。
fn decode(s: &str) -> Result<String, CoreError> {
    let b = s.as_bytes();
    let mut out = Vec::with_capacity(b.len());
    let mut i = 0;
    while i < b.len() {
        match b[i] {
            b'+' => out.push(b' '),
            b'%' => {
                let hex = b
                    .get(i + 1..i + 3)
                    .and_then(|h| std::str::from_utf8(h).ok())
                    .and_then(|h| u8::from_str_radix(h, 16).ok())
                    .ok_or_else(|| invalid(format!("bad percent escape in `{s}`")))?;
                out.push(hex);
                i += 2;
            }
            c => out.push(c),
        }
        i += 1;
    }
    String::from_utf8(out)
        .map_err(|_| invalid(format!("`{s}` is not UTF-8 after percent decoding")))
}

/// 百分号编码：CLI 拼 URL 用，与 `decode` 对称。
pub fn encode(s: &str) -> String {
    let mut out = String::with_capacity(s.len());
    for b in s.bytes() {
        if b.is_ascii_alphanumeric() || b"-_.~".contains(&b) {
            out.push(b as char);
        } else {
            out.push_str(&format!("%{b:02X}"));
        }
    }
    out
}

/// 「拷贝链接」给的链接（N26）。
pub(crate) fn show_link(id: &str) -> String {
    format!("errand://show?id={}", encode(id))
}

/// 一个列表的链接（N30）：领域、标签是它的 ID，日期页是那个日期，内置列表用 Things 的名字（`all-projects`）。
/// 特殊列表（N44）是 `show?ids=`：它的成员不是一个 ID。
pub(crate) fn list_link(view: &str) -> String {
    match view.split_once(':') {
        Some(("items", ids)) => format!(
            "errand://show?ids={}",
            ids.split(',').map(encode).collect::<Vec<_>>().join(",")
        ),
        Some((_, id)) => show_link(id),
        None => show_link(&view.replace('_', "-")),
    }
}

/// 拼 `errand://add?…`（CLI、测试用）。参数顺序固定，空值省略。
pub fn add_url(input: &EntryInput) -> String {
    let mut parts = vec![format!("title={}", encode(&input.title))];
    let mut push = |k: &str, v: &Option<String>| {
        if let Some(v) = v {
            parts.push(format!("{k}={}", encode(v)));
        }
    };
    push("when", &input.when);
    push("deadline", &input.deadline);
    push("list", &input.list);
    if !input.notes.is_empty() {
        parts.push(format!("notes={}", encode(&input.notes)));
    }
    if !input.tags.is_empty() {
        parts.push(format!("tags={}", encode(&input.tags.join(","))));
    }
    format!("errand://add?{}", parts.join("&"))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn encode_and_decode_round_trip() {
        for s in ["写周报 fri 8pm", "a&b=c", "100% sure+", "line\nbreak"] {
            assert_eq!(decode(&encode(s)).unwrap(), s);
        }
        assert_eq!(decode("a+b%20c").unwrap(), "a b c");
        assert!(decode("%E5%86").is_err());
    }

    #[test]
    fn add_url_parses_back_to_the_same_input() {
        let input = EntryInput {
            title: "写周报 & 发出".into(),
            notes: "n".into(),
            when: Some("fri 8pm".into()),
            deadline: Some("2027-01-08".into()),
            list: Some("工作".into()),
            tags: vec!["写作".into(), "急".into()],
            ..EntryInput::default()
        };
        assert_eq!(parse_url(&add_url(&input)).unwrap(), UrlRequest::Add(input));
    }
}
