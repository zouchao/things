//! 迁移框架（T01、N10）：新库建到最新版本、完整 schema 约束、拒绝过新版本；
//! 正式版之前的旧库（迁移记录对不上）移到旁边，另建新库。

use std::path::{Path, PathBuf};

use errand_core::{backup_dir_for, Command, Core, ErrorCode, FixedClock, View, SCHEMA_VERSION};
use rusqlite::Connection;

/// 正式版之前 N9 写的库：7 个迁移、旧结构（这里只放判断兼容要用到的表）。
const PRE_N10_LIBRARY: &str = "
CREATE TABLE schema_migrations (version INTEGER PRIMARY KEY, name TEXT NOT NULL, applied_at INTEGER NOT NULL);
INSERT INTO schema_migrations VALUES
  (1, 'a3_baseline', 0), (2, 'full_data_model', 0), (3, 'settings', 0),
  (4, 'skipped_occurrence_ids', 0), (5, 'heading_versions', 0), (6, 'area_tags', 0),
  (7, 'window_state', 0);
CREATE TABLE meta (revision INTEGER NOT NULL, search_norm_version INTEGER NOT NULL);
INSERT INTO meta VALUES (42, 1);
CREATE TABLE items (id TEXT PRIMARY KEY, title TEXT NOT NULL);
INSERT INTO items VALUES ('old', '旧任务');
";

fn open(path: &Path) -> Result<Core, errand_core::CoreError> {
    Core::open(path, FixedClock::at("2026-12-19", "09:00"))
}

fn versions(path: &Path) -> Vec<(i64, String)> {
    let raw = Connection::open(path).unwrap();
    let mut stmt = raw
        .prepare("SELECT version, name FROM schema_migrations ORDER BY version")
        .unwrap();
    let rows = stmt.query_map([], |r| Ok((r.get(0)?, r.get(1)?))).unwrap();
    rows.collect::<Result<_, _>>().unwrap()
}

fn columns(raw: &Connection, table: &str) -> Vec<String> {
    raw.prepare(&format!("SELECT name FROM pragma_table_info('{table}')"))
        .unwrap()
        .query_map([], |r| r.get(0))
        .unwrap()
        .collect::<Result<_, _>>()
        .unwrap()
}

/// 目录里除了主库以外，被移开的库文件。
fn set_aside_files(dir: &Path) -> Vec<PathBuf> {
    let mut out: Vec<PathBuf> = std::fs::read_dir(dir)
        .unwrap()
        .map(|e| e.unwrap().path())
        .filter(|p| {
            p.file_name()
                .unwrap()
                .to_string_lossy()
                .contains(".incompatible-")
        })
        .collect();
    out.sort();
    out
}

fn titles(core: &Core) -> Vec<String> {
    core.query(View::Inbox)
        .unwrap()
        .into_iter()
        .map(|r| r.title)
        .collect()
}

#[test]
fn fresh_library_records_the_single_baseline() {
    let dir = tempfile::tempdir().unwrap();
    let path = dir.path().join("errand.sqlite");
    drop(open(&path).unwrap());

    assert_eq!(SCHEMA_VERSION, 1);
    assert_eq!(versions(&path), vec![(1, "baseline_notes".to_owned())]);
    assert!(
        !backup_dir_for(&path).exists(),
        "an empty new library has nothing to snapshot before migrating"
    );
    assert!(set_aside_files(dir.path()).is_empty());
    let raw = Connection::open(&path).unwrap();
    let meta: (i64, i64) = raw
        .query_row("SELECT id, revision FROM meta", [], |r| {
            Ok((r.get(0)?, r.get(1)?))
        })
        .unwrap();
    assert_eq!(meta, (1, 0), "baseline writes the single meta row");
}

#[test]
fn reopening_a_current_library_keeps_it_in_place() {
    let dir = tempfile::tempdir().unwrap();
    let path = dir.path().join("errand.sqlite");
    {
        let core = open(&path).unwrap();
        core.execute(Command::CreateTodo {
            title: "留着".into(),
        })
        .unwrap();
    }
    let core = open(&path).unwrap();
    assert_eq!(titles(&core), vec!["留着"]);
    assert!(core.set_aside_library().is_none());
    assert!(set_aside_files(dir.path()).is_empty());
    assert!(!backup_dir_for(&path).exists(), "no pre-migration snapshot");
}

#[test]
fn baseline_tables_are_strict_and_carry_sync_metadata() {
    let dir = tempfile::tempdir().unwrap();
    let path = dir.path().join("errand.sqlite");
    drop(open(&path).unwrap());
    let raw = Connection::open(&path).unwrap();
    for table in errand_core::SYNCED_TABLES {
        let cols = columns(&raw, table);
        for col in ["id", "created_at", "updated_at", "version", "deleted_at"] {
            assert!(cols.contains(&col.to_owned()), "{table}.{col} missing");
        }
        let (pk, notnull): (i64, bool) = raw
            .query_row(
                &format!(
                    "SELECT pk, \"notnull\" FROM pragma_table_info('{table}') WHERE name = 'id'"
                ),
                [],
                |r| Ok((r.get(0)?, r.get(1)?)),
            )
            .unwrap();
        assert_eq!(
            (pk, notnull),
            (1, true),
            "{table}.id is a NOT NULL primary key"
        );
    }
    let ordinary: Vec<(String, bool)> = raw
        .prepare("SELECT name, strict FROM pragma_table_list WHERE schema = 'main' AND type = 'table' AND name NOT LIKE 'sqlite_%' AND name NOT LIKE 'items_fts%'")
        .unwrap()
        .query_map([], |r| Ok((r.get(0)?, r.get(1)?)))
        .unwrap()
        .collect::<Result<_, _>>()
        .unwrap();
    assert!(ordinary.len() >= 13, "{ordinary:?}");
    for (name, strict) in ordinary {
        assert!(strict, "{name} is STRICT");
    }
    // 关系表的自然键仍然唯一。
    for (table, key) in [
        ("item_tags", "item_id, tag_id"),
        ("area_tags", "area_id, tag_id"),
        ("skipped_occurrences", "rule_id, occurrence_date"),
    ] {
        let unique: bool = raw
            .query_row(
                &format!(
                    "SELECT EXISTS(SELECT 1 FROM pragma_index_list('{table}') l
                       WHERE l.\"unique\" = 1 AND l.origin = 'u'
                         AND (SELECT group_concat(name, ', ') FROM pragma_index_info(l.name)) = '{key}')"
                ),
                [],
                |r| r.get(0),
            )
            .unwrap();
        assert!(unique, "{table} UNIQUE ({key})");
    }
}

#[test]
fn meta_has_exactly_one_row() {
    let dir = tempfile::tempdir().unwrap();
    let path = dir.path().join("errand.sqlite");
    drop(open(&path).unwrap());
    let raw = Connection::open(&path).unwrap();
    assert!(raw
        .execute(
            "INSERT INTO meta (id, revision, search_norm_version) VALUES (2, 0, 1)",
            []
        )
        .is_err());
    assert!(raw
        .execute(
            "INSERT INTO meta (id, revision, search_norm_version) VALUES (1, 0, 1)",
            []
        )
        .is_err());
}

#[test]
fn full_schema_enforces_check_and_foreign_key_constraints() {
    let dir = tempfile::tempdir().unwrap();
    let path = dir.path().join("errand.sqlite");
    drop(open(&path).unwrap());
    let raw = Connection::open(&path).unwrap();
    raw.execute_batch("PRAGMA foreign_keys = ON;").unwrap();
    let base = "INSERT INTO items (id, kind, title, sort_order, created_at, updated_at";
    raw.execute_batch(&format!(
        "INSERT INTO areas (id, title, sort_order, created_at, updated_at) VALUES ('a1', '工作', 0, 0, 0);
         {base}, start_bucket, area_id) VALUES ('p1', 'project', 'P', 0, 0, 0, 'anytime', 'a1');
         INSERT INTO headings (id, project_id, title, sort_order, created_at, updated_at) VALUES ('h1', 'p1', 'H', 0, 0, 0);
         {base}, start_bucket, project_id, heading_id) VALUES ('ok', 'todo', 'T', 0, 0, 0, 'anytime', 'p1', 'h1');
         {base}, start_bucket, project_id, heading_id) VALUES ('n1', 'note', 'N', 0, 0, 0, 'anytime', 'p1', 'h1');
         {base}) VALUES ('n2', 'note', 'N', 0, 0, 0);"
    ))
    .expect("valid rows insert");

    let rejected = [
        // 今晚必须有开始日
        format!("{base}, start_bucket, evening) VALUES ('x', 'todo', 'T', 0, 0, 0, 'anytime', 1)"),
        // dated 必须有 start_date，反之亦然
        format!("{base}, start_bucket) VALUES ('x', 'todo', 'T', 0, 0, 0, 'dated')"),
        format!("{base}, start_bucket, start_date) VALUES ('x', 'todo', 'T', 0, 0, 0, 'anytime', '2026-12-20')"),
        // 提醒必须挂在开始日上
        format!("{base}, start_bucket, reminder_time) VALUES ('x', 'todo', 'T', 0, 0, 0, 'anytime', '09:00')"),
        // 收件箱项不能有容器
        format!("{base}, area_id) VALUES ('x', 'todo', 'T', 0, 0, 0, 'a1')"),
        // 注（N31）没有完成状态、截止日、提醒，也不是重复模板
        format!("{base}, status, closed_at, closed_day, log_mode) VALUES ('x', 'note', 'N', 0, 0, 0, 'completed', 1, '2026-12-19', 'manual')"),
        format!("{base}, deadline) VALUES ('x', 'note', 'N', 0, 0, 0, '2026-12-20')"),
        format!("{base}, start_bucket, start_date, reminder_time) VALUES ('x', 'note', 'N', 0, 0, 0, 'dated', '2026-12-20', '09:00')"),
        format!("{base}, is_template) VALUES ('x', 'note', 'N', 0, 0, 0, 1)"),
        // 未知种类
        format!("{base}) VALUES ('x', 'memo', 'N', 0, 0, 0)"),
        // 已关闭必须有 closed_at / closed_day / log_mode
        format!("{base}, status, closed_day) VALUES ('x', 'todo', 'T', 0, 0, 0, 'completed', '2026-12-19')"),
        // logged_at 需要先关闭
        format!("{base}, logged_at) VALUES ('x', 'todo', 'T', 0, 0, 0, 5)"),
        // 项目与领域二选一
        format!("{base}, start_bucket, project_id, area_id) VALUES ('x', 'todo', 'T', 0, 0, 0, 'anytime', 'p1', 'a1')"),
        // 分组标题必须属于同一个项目
        format!("{base}, start_bucket, project_id, heading_id) VALUES ('x', 'todo', 'T', 0, 0, 0, 'anytime', 'ok', 'h1')"),
        // 外键：不存在的领域
        format!("{base}, start_bucket, area_id) VALUES ('x', 'todo', 'T', 0, 0, 0, 'anytime', 'nope')"),
        // 未知状态
        format!("{base}, status) VALUES ('x', 'todo', 'T', 0, 0, 0, 'done')"),
        // STRICT：类型不对的值
        format!("{base}) VALUES ('x', 'todo', 'T', 'first', 0, 0)"),
        format!("{base}, evening) VALUES ('x', 'todo', 'T', 0, 0, 0, 'yes')"),
        // 日期、时刻的格式
        format!("{base}, deadline) VALUES ('x', 'todo', 'T', 0, 0, 0, '2026/12/20')"),
        format!("{base}, start_bucket, start_date, reminder_time) VALUES ('x', 'todo', 'T', 0, 0, 0, 'dated', '2026-12-20', '9:00')"),
        // 版本号从 1 起
        format!("{base}, version) VALUES ('x', 'todo', 'T', 0, 0, 0, 0)"),
        // 同步元数据不能缺
        "INSERT INTO items (id, kind, title, sort_order, updated_at) VALUES ('x', 'todo', 'T', 0, 0)".to_owned(),
        "INSERT INTO items (kind, title, sort_order, created_at, updated_at) VALUES ('todo', 'T', 0, 0, 0)".to_owned(),
        // 标签快捷键是一个字符
        "INSERT INTO tags (id, title, shortcut, sort_order, created_at, updated_at) VALUES ('g', 'G', 'ab', 0, 0, 0)".to_owned(),
    ];
    for sql in rejected {
        assert!(raw.execute(&sql, []).is_err(), "should be rejected: {sql}");
    }
    let dup_tag = raw.execute_batch(
        "INSERT INTO tags (id, title, sort_order, created_at, updated_at) VALUES ('g1', '家', 0, 0, 0);
         INSERT INTO tags (id, title, sort_order, created_at, updated_at) VALUES ('g2', '家', 1, 0, 0);",
    );
    assert!(dup_tag.is_err(), "live tag names are unique");
}

/// 外键只保证被引用的行存在；这些触发器还保证它是对的那种（N10）。关着外键也拒。
#[test]
fn triggers_enforce_reference_kinds_even_without_foreign_keys() {
    let dir = tempfile::tempdir().unwrap();
    let path = dir.path().join("errand.sqlite");
    drop(open(&path).unwrap());
    let raw = Connection::open(&path).unwrap();
    raw.execute_batch("PRAGMA foreign_keys = OFF;").unwrap();
    let item =
        "INSERT INTO items (id, kind, title, sort_order, created_at, updated_at, start_bucket";
    raw.execute_batch(&format!(
        "{item}) VALUES ('p', 'project', 'P', 0, 0, 0, 'anytime');
         {item}) VALUES ('t', 'todo', 'T', 0, 0, 0, 'anytime');
         {item}, is_template) VALUES ('tpl', 'todo', 'Tpl', 0, 0, 0, 'anytime', 1);
         {item}) VALUES ('empty', 'project', 'E', 0, 0, 0, 'anytime');
         INSERT INTO repeat_rules (id, template_item_id, state, mode, rrule, anchor_date, created_at, updated_at)
           VALUES ('r', 'tpl', 'active', 'schedule', 'FREQ=DAILY', '2026-12-19', 0, 0);
         {item}, project_id) VALUES ('child', 'todo', 'C', 0, 0, 0, 'anytime', 'p');"
    ))
    .expect("valid rows insert");

    let rejected = [
        // items.project_id 指向任务
        format!("{item}, project_id) VALUES ('x', 'todo', 'X', 0, 0, 0, 'anytime', 't')"),
        "UPDATE items SET project_id = 't' WHERE id = 'child'".to_owned(),
        // headings.project_id 指向任务
        "INSERT INTO headings (id, project_id, title, sort_order, created_at, updated_at) VALUES ('h', 't', 'H', 0, 0, 0)".to_owned(),
        // repeat_rules.template_item_id 指向不是模板的项
        "INSERT INTO repeat_rules (id, template_item_id, state, mode, rrule, anchor_date, created_at, updated_at)
           VALUES ('r2', 't', 'active', 'schedule', 'FREQ=DAILY', '2026-12-19', 0, 0)".to_owned(),
        "UPDATE repeat_rules SET template_item_id = 't' WHERE id = 'r'".to_owned(),
        // 有生效规则的模板不能变回普通项
        "UPDATE items SET is_template = 0 WHERE id = 'tpl'".to_owned(),
        // repeat_rule_id 指向不存在的规则
        format!("{item}, repeat_rule_id, occurrence_date) VALUES ('x', 'todo', 'X', 0, 0, 0, 'anytime', 'nope', '2026-12-19')"),
        "UPDATE items SET repeat_rule_id = 'nope', occurrence_date = '2026-12-19' WHERE id = 't'".to_owned(),
        // 有子项的项目不能改成任务
        "UPDATE items SET kind = 'todo' WHERE id = 'p'".to_owned(),
    ];
    for sql in &rejected {
        let err = raw.execute(sql, []).expect_err(sql);
        assert!(
            err.to_string().contains("must") || err.to_string().contains("cannot"),
            "{sql}: {err}"
        );
    }
    // 规则允许的写法照常通过。
    raw.execute_batch(
        "UPDATE items SET kind = 'todo' WHERE id = 'empty';
         INSERT INTO headings (id, project_id, title, sort_order, created_at, updated_at) VALUES ('h', 'p', 'H', 0, 0, 0);
         UPDATE repeat_rules SET state = 'stopped' WHERE id = 'r';
         UPDATE items SET is_template = 0 WHERE id = 'tpl';",
    )
    .expect("allowed writes pass");
    assert!(
        raw.execute("UPDATE items SET kind = 'todo' WHERE id = 'p'", [])
            .is_err(),
        "a heading is a child too"
    );
}

#[test]
#[cfg_attr(
    windows,
    ignore = "keeps a leaked connection open to fake a crash; Windows cannot rename an open database"
)]
fn pre_squash_library_is_set_aside_and_a_fresh_one_opens() {
    let dir = tempfile::tempdir().unwrap();
    let path = dir.path().join("errand.sqlite");
    {
        let raw = Connection::open(&path).unwrap();
        raw.execute_batch("PRAGMA journal_mode = WAL;").unwrap();
        raw.execute_batch(PRE_N10_LIBRARY).unwrap();
        // 留一个没合并的 -wal：移开时三个文件一起走。
        raw.execute_batch(
            "PRAGMA wal_autocheckpoint = 0; INSERT INTO items VALUES ('wal', '还在 WAL 里');",
        )
        .unwrap();
        assert!(dir.path().join("errand.sqlite-wal").exists());
        std::mem::forget(raw);
    }

    let core = open(&path).expect("an old library never blocks opening");
    assert!(titles(&core).is_empty(), "a fresh library");
    assert_eq!(versions(&path), vec![(1, "baseline_notes".to_owned())]);
    core.execute(Command::CreateTodo {
        title: "新库".into(),
    })
    .unwrap();

    let aside = core.set_aside_library().expect("reported").to_owned();
    let name = aside.file_name().unwrap().to_string_lossy().into_owned();
    let stamp = name
        .strip_prefix("errand.incompatible-")
        .and_then(|s| s.strip_suffix(".sqlite"))
        .unwrap_or_else(|| panic!("unexpected name {name}"));
    assert_eq!(stamp.len(), 15, "{stamp}");
    assert!(stamp.chars().enumerate().all(|(i, c)| if i == 8 {
        c == '-'
    } else {
        c.is_ascii_digit()
    }));
    assert_eq!(aside.parent(), Some(dir.path()));
    drop(core);

    let files = set_aside_files(dir.path());
    assert!(files.contains(&aside), "{files:?}");
    assert!(
        files
            .iter()
            .any(|f| f.to_string_lossy().ends_with(".sqlite-wal")),
        "-wal moved with it: {files:?}"
    );
    // 旧库原样留着，数据（含 WAL 里的）都在。
    let old = Connection::open(&aside).unwrap();
    let n: i64 = old
        .query_row("SELECT count(*) FROM items", [], |r| r.get(0))
        .unwrap();
    assert_eq!(n, 2);
    drop(old);

    // 再打开：新库是兼容的，不再移。
    let core = open(&path).unwrap();
    assert!(core.set_aside_library().is_none());
    assert_eq!(titles(&core), vec!["新库"]);
    assert_eq!(set_aside_files(dir.path()).len(), files.len());
}

#[test]
fn library_without_migration_records_is_set_aside() {
    let dir = tempfile::tempdir().unwrap();
    let path = dir.path().join("errand.sqlite");
    Connection::open(&path)
        .unwrap()
        .execute_batch(
            "CREATE TABLE meta (revision INTEGER NOT NULL, search_norm_version INTEGER NOT NULL);
             INSERT INTO meta VALUES (3, 1);",
        )
        .unwrap();
    let core = open(&path).expect("opens");
    assert!(core.set_aside_library().is_some());
    assert_eq!(versions(&path), vec![(1, "baseline_notes".to_owned())]);
}

#[test]
fn renamed_baseline_is_incompatible() {
    // N31 之前的库：同一个版本号，但 `items.kind` 里没有 `note`。
    let dir = tempfile::tempdir().unwrap();
    let path = dir.path().join("errand.sqlite");
    drop(open(&path).unwrap());
    Connection::open(&path)
        .unwrap()
        .execute("UPDATE schema_migrations SET name = 'baseline'", [])
        .unwrap();
    let core = open(&path).expect("opens");
    assert!(core.set_aside_library().is_some());
    assert_eq!(versions(&path), vec![(1, "baseline_notes".to_owned())]);
}

#[test]
fn newer_schema_version_is_refused_without_touching_the_library() {
    let dir = tempfile::tempdir().unwrap();
    let path = dir.path().join("errand.sqlite");
    {
        let core = open(&path).unwrap();
        core.execute(Command::CreateTodo {
            title: "未来版本写的库".into(),
        })
        .unwrap();
    }
    {
        let raw = Connection::open(&path).unwrap();
        raw.execute(
            "INSERT INTO schema_migrations VALUES (?1, 'from_the_future', 0)",
            [SCHEMA_VERSION + 1],
        )
        .unwrap();
    }
    let err = open(&path).err().expect("too-new schema refused");
    assert_eq!(err.code(), ErrorCode::SchemaTooNew);
    assert_eq!(err.code().as_str(), "schema_too_new");
    assert!(!err.retryable());
    assert!(!backup_dir_for(&path).exists());
    assert!(
        set_aside_files(dir.path()).is_empty(),
        "a newer library is never moved aside"
    );

    let raw = Connection::open(&path).unwrap();
    let n: i64 = raw
        .query_row("SELECT count(*) FROM items", [], |r| r.get(0))
        .unwrap();
    assert_eq!(n, 1);
}

/// 触发器守的规则碰到的命令（设重复、停止重复、项目里建分组、改项目归属），连同撤销、重做都照常通过。
#[test]
fn commands_near_the_trigger_rules_undo_and_redo_cleanly() {
    use errand_core::{ListTarget, RepeatMode, RepeatSpec};
    let dir = tempfile::tempdir().unwrap();
    let path = dir.path().join("errand.sqlite");
    let core = open(&path).unwrap();
    let run = |c: Command| core.execute(c).unwrap().created_id();
    let p = run(Command::CreateProject {
        title: "项目".into(),
        notes: String::new(),
        area: None,
    })
    .unwrap();
    let t = run(Command::CreateTodo {
        title: "任务".into(),
    })
    .unwrap();
    let spec = RepeatSpec {
        mode: RepeatMode::Schedule,
        rrule: "FREQ=DAILY".into(),
        anchor: None,
        lead_days: None,
        reminder_time: None,
    };
    let h = run(Command::CreateHeading {
        project: p.clone(),
        title: "阶段".into(),
    })
    .unwrap();
    let steps = [
        Command::Move {
            ids: vec![t.clone()],
            to: ListTarget::Project(p.clone()),
        },
        Command::SetRepeat {
            id: t.clone(),
            spec,
        },
        Command::StopRepeat {
            ids: vec![t.clone()],
        },
        Command::ConvertHeading { id: h },
    ];
    let n = steps.len() + 1;
    for step in steps {
        let id = step.id();
        core.execute(step).unwrap_or_else(|e| panic!("{id}: {e}"));
    }
    for _ in 0..n {
        core.execute(Command::Undo).expect("undo");
    }
    for _ in 0..n {
        core.execute(Command::Redo).expect("redo");
    }
    let raw = Connection::open(&path).unwrap();
    let fk: i64 = raw
        .query_row("SELECT count(*) FROM pragma_foreign_key_check", [], |r| {
            r.get(0)
        })
        .unwrap();
    assert_eq!(fk, 0);
}
