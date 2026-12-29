//! N49：读表面（read surface）的两条主张，函数搬到哪个模块都必须成立。
//!
//! 1. **只读**：本模块每个函数调用前后，整库每一行（含 FTS 影子表和 TEMP 里的撤销表）、
//!    revision、撤销栈都一模一样——没有写入、没有 `version` 加一、没有进撤销组。
//! 2. **门面只是转发**：`Core` 的同名方法就是调本模块的函数，结果逐字段相等。
//!
//! 差分等价测试（`views::equivalence`）保证的是新旧读路径结果一样；这里保证的是重组本身
//! 没有把读变成写，也没有让门面和实现走岔。

use rusqlite::types::Value;
use rusqlite::Connection;

use crate::date::Day;
use crate::{
    Command, Core, CreateTarget, FixedClock, ListKey, ListQuery, NewTodo, PageKey, SearchScope,
    View, ViewKey, WhenInput,
};

use super::{
    checklist, children_of, delete_preview, empty_trash_preview, headings, list_page, live_tag,
    search_page, tag_states, tags, trash_contents,
};

const D: &str = "2026-12-18";

/// 整库快照：main 和 temp 里每张表的全部行，逐列 `Debug`。虚拟表本身跳过，它的影子表
/// （`items_fts_data` 等）就是它真正存下的字节，比读虚拟表更严。
fn dump(conn: &Connection) -> Vec<(String, Vec<String>)> {
    let mut out = Vec::new();
    for (schema, master) in [("main", "sqlite_master"), ("temp", "sqlite_temp_master")] {
        let names: Vec<String> = conn
            .prepare(&format!(
                "SELECT name FROM {master}
                 WHERE type = 'table' AND sql IS NOT NULL AND sql NOT LIKE 'CREATE VIRTUAL%'
                 ORDER BY name"
            ))
            .unwrap()
            .query_map([], |r| r.get(0))
            .unwrap()
            .collect::<Result<_, _>>()
            .unwrap();
        for name in names {
            let mut stmt = conn
                .prepare(&format!("SELECT * FROM {schema}.\"{name}\""))
                .unwrap();
            let cols = stmt.column_count();
            let rows = stmt
                .query_map([], |r| {
                    let cells = (0..cols)
                        .map(|i| Ok(format!("{:?}", r.get::<_, Value>(i)?)))
                        .collect::<rusqlite::Result<Vec<_>>>()?;
                    Ok(cells.join("|"))
                })
                .unwrap()
                .collect::<Result<Vec<_>, _>>()
                .unwrap();
            out.push((format!("{schema}.{name}"), rows));
        }
    }
    out
}

/// 快照对不上时只说哪张表、哪一行不一样：整库贴出来没人看得完。
fn assert_unchanged(before: &[(String, Vec<String>)], after: &[(String, Vec<String>)]) {
    let names = |s: &[(String, Vec<String>)]| s.iter().map(|(n, _)| n.clone()).collect::<Vec<_>>();
    assert_eq!(
        names(before),
        names(after),
        "a query created or dropped a table"
    );
    for ((name, was), (_, now)) in before.iter().zip(after.iter()) {
        if was == now {
            continue;
        }
        let detail = was
            .iter()
            .zip(now.iter())
            .enumerate()
            .find(|(_, (a, b))| a != b)
            .map(|(i, (a, b))| format!("row {i}\n  before: {a}\n  after:  {b}"))
            .unwrap_or_else(|| format!("{} rows -> {}", was.len(), now.len()));
        panic!("a query wrote to {name}: {detail}");
    }
}

/// 一个够杂的库：领域、项目、分组标题、清单、父子标签、继承标签、以后的项、已归档任务、
/// 注、垃圾箱里的项目和它随项目一起不可见的子项。每个查询都有非空的结果可看。
struct Lib {
    core: Core,
    today: Day,
    area: String,
    project: String,
    heading: String,
    todo: String,
    child: String,
    note: String,
    trashed: String,
    tag: String,
    sub: String,
}

fn lib() -> Lib {
    let core = Core::open_in_memory(FixedClock::at(D, "09:00")).unwrap();
    let run = |c: Command| core.execute(c).unwrap();
    let new = |title: &str, target: CreateTarget| {
        run(Command::Create(NewTodo {
            title: title.into(),
            target,
            ..NewTodo::default()
        }))
        .created_id()
        .unwrap()
    };

    let area = run(Command::CreateArea {
        title: "家里".into(),
    })
    .created_id()
    .unwrap();
    let project = run(Command::CreateProject {
        title: "装修".into(),
        notes: String::new(),
        area: Some(area.clone()),
    })
    .created_id()
    .unwrap();
    let heading = run(Command::CreateHeading {
        project: project.clone(),
        title: "第一步".into(),
    })
    .created_id()
    .unwrap();

    let todo = new("买油漆", CreateTarget::Heading(heading.clone()));
    let child = new("量尺寸", CreateTarget::Project(project.clone()));
    let note = new("配色方案", CreateTarget::Project(project.clone()));
    let someday = new("挑窗帘", CreateTarget::Project(project.clone()));
    let later = new("装灯", CreateTarget::Project(project.clone()));
    new("买牛奶", CreateTarget::Inbox);
    new("寄信", CreateTarget::Today);

    run(Command::AddChecklist {
        item: todo.clone(),
        after: None,
        titles: vec!["问价格".into(), "买刷子".into()],
    });
    run(Command::SetWhen {
        ids: vec![someday],
        when: WhenInput::Someday,
    });
    run(Command::SetWhen {
        ids: vec![later],
        when: WhenInput::On("2027-01-05".into()),
    });
    run(Command::SetDeadline {
        ids: vec![todo.clone()],
        deadline: "2026-12-20".into(),
    });

    let tag = run(Command::CreateTag {
        title: "周末".into(),
        parent: None,
    })
    .created_id()
    .unwrap();
    let sub = run(Command::CreateTag {
        title: "周六".into(),
        parent: Some(tag.clone()),
    })
    .created_id()
    .unwrap();
    run(Command::SetTags {
        ids: vec![todo.clone()],
        add: vec![sub.clone()],
        remove: vec![],
    });
    // 领域自己的标签（K4）：项目里的任务都继承它，筛选条和标签页要算上。
    run(Command::SetTags {
        ids: vec![area.clone()],
        add: vec![tag.clone()],
        remove: vec![],
    });

    run(Command::Complete {
        ids: vec![child.clone()],
    });
    run(Command::LogCompleted);
    run(Command::ConvertToNote {
        ids: vec![note.clone()],
    });

    // 回收一个带子项的项目：`trash_contents`、`children_of`、`empty_trash_preview` 才有东西数。
    let old = run(Command::CreateProject {
        title: "旧项目".into(),
        notes: String::new(),
        area: None,
    })
    .created_id()
    .unwrap();
    new("搬走剩下的", CreateTarget::Project(old.clone()));
    let trashed = new("扔掉", CreateTarget::Inbox);
    run(Command::Delete {
        ids: vec![old, trashed.clone()],
    });

    Lib {
        core,
        today: crate::views::parse_day(D).unwrap(),
        area,
        project,
        heading,
        todo,
        child,
        note,
        trashed,
        tag,
        sub,
    }
}

/// 列表页的每种 `PageKey`：普通视图、项目/领域/分组、标签页、特殊列表和几个快速查找页。
fn pages(lib: &Lib) -> Vec<PageKey> {
    let mut keys: Vec<PageKey> = View::ALL
        .iter()
        .map(|v| PageKey::View(ViewKey::System(*v)))
        .collect();
    keys.extend([
        PageKey::View(ViewKey::List(ListKey::Project(lib.project.clone()))),
        PageKey::View(ViewKey::List(ListKey::Area(lib.area.clone()))),
        PageKey::View(ViewKey::List(ListKey::Heading(lib.heading.clone()))),
        PageKey::Tag(lib.tag.clone()),
        PageKey::Tag(lib.sub.clone()),
        PageKey::Deadlines,
        PageKey::Tomorrow,
        PageKey::On("2026-12-20".into()),
        PageKey::Notes,
        PageKey::LoggedProjects,
        PageKey::Items(vec![
            lib.todo.clone(),
            lib.trashed.clone(),
            lib.note.clone(),
            lib.child.clone(),
        ]),
    ]);
    keys
}

fn queries(lib: &Lib) -> ListQuery {
    ListQuery {
        key: PageKey::View(ViewKey::List(ListKey::Project(lib.project.clone()))),
        tags: vec![lib.tag.clone()],
        hide_later: false,
    }
}

#[test]
fn every_query_leaves_the_library_untouched() {
    let lib = lib();
    let conn = lib.core.store.conn();
    let hits = lib.core.search("买", SearchScope::Full).unwrap();
    let ids = vec![lib.todo.clone(), lib.area.clone()];
    let doomed = vec![lib.area.clone(), lib.project.clone(), lib.todo.clone()];

    let before = dump(conn);
    let revision = lib.core.store.revision().unwrap();
    let history = lib.core.history();

    checklist(conn, &lib.todo).unwrap();
    tags(conn).unwrap();
    tag_states(conn, &ids, lib.today).unwrap();
    headings(conn, &lib.project).unwrap();
    trash_contents(conn).unwrap();
    empty_trash_preview(conn).unwrap();
    for key in pages(&lib) {
        for hide_later in [false, true] {
            for tags in [vec![], vec![lib.tag.clone()], vec![lib.sub.clone()]] {
                let query = ListQuery {
                    key: key.clone(),
                    tags,
                    hide_later,
                };
                list_page(conn, &query, lib.today).unwrap();
            }
        }
    }
    search_page(conn, hits, std::slice::from_ref(&lib.tag), lib.today).unwrap();
    delete_preview(conn, &doomed, lib.today).unwrap();
    // 写命令也要用的两个读助手：它们留在读模块里，同样不许写。
    live_tag(conn, &lib.sub).unwrap();
    children_of(conn, std::slice::from_ref(&lib.project)).unwrap();

    assert_unchanged(&before, &dump(conn));
    assert_eq!(
        lib.core.store.revision().unwrap(),
        revision,
        "a query bumped revision"
    );
    assert_eq!(
        lib.core.history(),
        history,
        "a query touched the undo stack"
    );
}

#[test]
fn core_methods_are_thin_delegators() {
    let lib = lib();
    let conn = lib.core.store.conn();
    let today = lib.today;

    assert_eq!(
        lib.core.checklist(&lib.todo).unwrap(),
        checklist(conn, &lib.todo).unwrap()
    );
    assert_eq!(lib.core.tags().unwrap(), tags(conn).unwrap());
    let ids = vec![lib.todo.clone(), lib.area.clone()];
    assert_eq!(
        lib.core.tag_states(&ids).unwrap(),
        tag_states(conn, &ids, today).unwrap()
    );
    assert_eq!(
        lib.core.headings(&lib.project).unwrap(),
        headings(conn, &lib.project).unwrap()
    );
    assert_eq!(
        lib.core.empty_trash_preview().unwrap(),
        empty_trash_preview(conn).unwrap()
    );
    let doomed = vec![lib.area.clone(), lib.project.clone(), lib.todo.clone()];
    assert_eq!(
        lib.core.delete_preview(&doomed).unwrap(),
        delete_preview(conn, &doomed, today).unwrap()
    );
    let page = lib.core.list_page(&queries(&lib)).unwrap();
    assert!(!page.sections.is_empty());
    for key in pages(&lib) {
        for hide_later in [false, true] {
            for tags in [vec![], vec![lib.tag.clone()], vec![lib.sub.clone()]] {
                let query = ListQuery {
                    key: key.clone(),
                    tags,
                    hide_later,
                };
                assert_eq!(
                    lib.core.list_page(&query).unwrap(),
                    list_page(conn, &query, today).unwrap(),
                    "list_page {query:?}"
                );
            }
        }
    }
    for filter in [vec![], vec![lib.tag.clone()], vec![lib.sub.clone()]] {
        assert_eq!(
            lib.core
                .search_page("买", SearchScope::Full, &filter)
                .unwrap(),
            search_page(
                conn,
                lib.core.search("买", SearchScope::Full).unwrap(),
                &filter,
                today
            )
            .unwrap(),
            "search_page {filter:?}"
        );
    }
}
