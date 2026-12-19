# A3 报告：WAL、Unicode 检索、1 万条基准种子

分支 w-a3-data，提交：6e5b4d2（WAL 文件库 + 搜索）、5ee6193（种子）、129aaeb（基准）、6851969（daybook-ffi 纯 rustfmt）。未 push。

## 1. cargo test（debug，rustup 1.97.1）
- contract_fixtures: ok. 1 passed
- contract_smoke: ok. 5 passed
- file_store: ok. 7 passed; 1 ignored（crash_helper，由父测试用子进程调起）
- search: ok. 12 passed
- search_bench: ok. 0 passed; 1 ignored（基准，手动跑）
- seed: ok. 3 passed
- ffi_surface: ok. 2 passed
- 其余 unittests/doctest 均为 ok. 0 passed
`cargo clippy --all-targets -- -D warnings` 干净；`cargo fmt --check` 干净。

## 2. WAL / 并发 / 中断（tests/file_store.rs）
- WAL 生效：file_store_uses_wal_journal（另开连接读 PRAGMA journal_mode == wal，-wal 文件存在）
- 重开保留数据与 revision：reopening_a_file_store_keeps_data_and_revision
- 写连接提交后另一读连接可见：second_connection_reads_what_the_writer_committed
- 读快照不阻塞写、快照内看不到新行：open_read_snapshot_does_not_block_writer
- busy_timeout 有效（另一连接持写锁 200ms，写者等待成功；把超时改为 0 后该测试失败）：writer_waits_for_a_short_lock_instead_of_failing
- 中断不损坏：crash_mid_transaction_keeps_committed_data —— 子进程提交一条后开大写事务（cache_size=2 迫使脏页溢写进 -wal），提交前 std::process::abort()；父进程重开：已提交数据在、revision 未被未提交的 999 污染、integrity_check=ok、未提交建表不存在。
- 规范化版本变化时重建索引：stale_normalization_version_rebuilds_search_index_on_open（含 FTS integrity-check）
设计：Store::open 设 busy_timeout=5s、journal_mode=WAL（不为 wal 则报错）、foreign_keys=ON；建表用 IMMEDIATE 事务，两连接同时首开不重复初始化。

## 3. UX20（tests/search.rs，全部 ok）
- 短词「茶」命中备注（继续搜索）：ux20_single_cjk_char_hits_notes_in_full_search
- `QA`/`qa` 命中清单：ux20_two_letter_term_hits_checklist_in_full_search
- 分解形式 `Café` 与 `café`/`CAFÉ` 命中 `Café 聚会`，返回原文：ux20_decomposed_cafe_finds_precomposed_title_and_vice_versa
- `abc`/`ab` 命中 `ＡＢＣ 报表`：ux20_fullwidth_abc_found_by_ascii_abc
- `%`、`0%`、`100%` 只命中 `完成度 100%`，`_` 无结果：ux20_percent_is_literal_not_wildcard
- 其他：normalization_is_nfkc_then_casefold_then_nfc（含 ß→ss、ﬁ、全角数字）、fts_syntax_characters_are_literal（引号、OR、NOT、*、:、括号）、quick_find_searches_titles_only_and_full_includes_body、quick_find_caps_tasks_at_eight_and_lists_projects、title_hits_rank_before_body_hits_and_open_before_completed、created_todos_are_searchable_immediately、blank_query_returns_nothing
- 变异验证：去掉引号转义、短语不加引号、instr 换成 LIKE、索引存原文、tokenizer 换 unicode61 —— 每个变异都至少让一个测试失败。
- 「切换语言后原文不变」属于 UI 层，不在 A3 范围；核心只保证 SearchHit.title 是原文。

实现：search_docs 投影（title/body 存规范化文本，body = 备注 + 清单）+ items_fts（content='search_docs'，tokenize='trigram case_sensitive 1'，因为折叠已在 Rust 做完）+ AI/AD/AU 触发器（AU 先 'delete' 旧词）。查询规范化后 ≥3 标量用 FTS5 短语 `"…"`（`"` 写成 `""`），Quick Find 用列过滤 `title : "…"`；1–2 标量用 instr。排序：项目优先、标题命中优先、开放优先、ID。Quick Find 最多 8 条任务（项目不计）；单次上限 200 行。
依赖：unicode-normalization 0.1（NFKC/NFC，Unicode 18）、caseless 0.2（full case folding，Unicode 16；std 只有 to_lowercase，做不到 ß→ss 这类 full folding）、dev 依赖 tempfile 3。meta.search_norm_version（NORMALIZATION_VERSION=1）不匹配时打开库就重建投影和 FTS。

## 4. 基准（tests/search_bench.rs，#[ignore] 计时测试）
选 #[ignore] 计时测试而不是 cargo bench：不引入 criterion，稳定版可跑，直接打印 p50/p95。
运行：`cargo test --release -p daybook-core --test search_bench -- --ignored --nocapture`
种子：SeedSpec::benchmark()（seed=20261218，10,000 任务，50 项目，约 75% 在项目中；中文/英文/混排/≤6 字短标题/≥40 字长标题；约一半有备注，约 10% 是几百字的长备注，约 20% 有清单）。随机数用内置 SplitMix64，结果不随 rand 版本变化。
机器：Apple M5 Pro，48 GiB，macOS 27.2.1 (26B131)；Release；磁盘文件库（WAL）。
两次运行结果一致，第二次：
- 生成 2.5 ms；导入 + 建索引（单事务）372 ms；db+wal 12.3 MiB
- 冷（每个词新开连接）：短词/继续搜索 p50 2.55 / p95 3.03 ms；长词/继续搜索 p50 0.87 / p95 2.87 ms
- 热 Quick Find：短词 p50 1.19 / p95 1.51 ms；长词 p50 0.50 / p95 1.16 ms（目标 <50 ms，PASS）
- 热继续搜索：短词 p50 2.34 / p95 2.88 ms；长词 p50 0.65 / p95 2.36 ms（目标 <150 ms，PASS）
结论：p95 比目标低一个数量级以上；1–2 字的 instr 全表扫描约 2–3 ms，trigram 只要几百微秒到 2 ms。M0 不需要 design.md §10 的 jieba 备选。注意：只测了核心查询，没算 FFI 和绘制；冷启动时 OS 文件缓存仍是热的，真正的冷盘数字要到 D1 在目标硬件上测。

## 5. 公开 API 改动（daybook-core，只新增，A0 契约不变）
- Core::open(path, clock)、Core::import(ImportBatch) -> Vec<String>（成功后通知订阅者）、Core::search(query, SearchScope) -> Vec<SearchHit>
- 新类型：ImportBatch / ImportProject / ImportTodo、SearchScope { QuickFind, Full }、SearchHit { id, kind, title, status, in_title }
- normalize_for_search、NORMALIZATION_VERSION、pub mod seed（SeedSpec, generate, ZH_WORDS, EN_WORDS）
- 内部 schema：items 新增 kind、notes、project_id 列，新增 checklist_items、search_docs、items_fts、meta.search_norm_version。inbox 查询多了 kind='todo' 条件。
- 绑定层：daybook-ffi 的代码没改（6851969 只是 rustfmt，那两个文件在基础提交上就不符合 rustfmt，导致 workspace 的 fmt --check 失败）。FFI 还没导出 open/search/import，Swift 侧不受影响；需要的话后面再暴露。

## 6. 未解决问题 / 后续
- Quick Find 目前只查任务和项目标题。导航别名、领域、分组标题、标签还没有建模（T20b/B4/C3）。
- 继续搜索还没覆盖日志，垃圾箱/墓碑也没过滤，因为这些字段还不存在。等 B1 加上 trashed_at/deleted_at 后要补可见性条件，instr 和 FTS 两条路径都要加。
- 高亮回映原文字素边界（§4.7）没做：规范化会改变长度（ß→ss、ﬁ→fi），需要一张偏移映射表。
- 设计里的“完成前回退到等价扫描”没实现：重建在 open 时同步完成（1 万条约 0.4 s）。这个是否可以接受，要放到冷启动 1.5 s 预算里一起看。
- 投影没有 schema_migrations；items 表结构仍是 A0 子集，B1 要正式迁移。
- caseless 用的是 Unicode 16 数据，unicode-normalization 是 18。版本不一致不影响正确性，但升级任一 crate 都要递增 NORMALIZATION_VERSION。

## 7. docs 修改建议（未改 docs）
- design.md §3：items_fts 应写成 `tokenize='trigram case_sensitive 1'`，并注明折叠在 Rust 侧完成；不然 trigram 会按 ASCII/简单规则再折叠一次，和 §4.7 的规则不一致。
- design.md §3：meta 表加 search_norm_version，或者写进 schema_migrations。
- design.md §4.7：写明 Quick Find 用 FTS 列过滤 `title : "…"`，继续搜索的 body 字段 = 备注 + 清单（以后再加日志）；规定单次搜索的行数上限。
- design.md §10 中文搜索这一行：可以标为已验证（1 万条 p95 < 3 ms，M5 Pro），jieba 备选暂时不需要。
- design.md §7 第 5 条：记录基准命令和种子号 20261218。
