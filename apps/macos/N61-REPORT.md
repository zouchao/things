# N61 / Stage 4c：`to_command` 派生（消手写 match，行为零变化）

Base：main `525b9c3`（N60 已落地）。本分支 `w-n61`。

## 1. 方案选择：proc-macro derive（首选方案，未退让）

`#[derive(uniffi::Enum, ToCommand)]` 生成 `fn to_command(command: FfiCommand) -> Result<Command, FfiError>`。
函数名、签名、可见性（私有自由函数）、语义与手写版一致，**调用点零改动**。

选它而不是 fallback（function-like 宏收变体表）的理由：

- derive 直接遍历枚举本体，**不需要再抄一份变体表**。fallback 那张表与枚举仍然是两份，
  加变体要改两处；derive 只有一处。
- 穷尽性由构造保证：加一个 `FfiCommand` 变体自动多一臂；核心侧名字或字段对不上就编译报错。
  比今天的手写 match 多出来的收益是**字段映错不可能**——同名直传由宏生成，没有手抄的机会。
- 非直传的地方是**逐字段标注**，读枚举就知道每个字段怎么转，不用再在 215 行 match 里找。

`Command::id`（core/errand-core/src/lib.rs，多对一稳定 ID）是独立关注点，**一个字没动**。

## 2. uniffi 属性共存验证（先验证再铺开）

风险是 `uniffi::Enum` 与 `ToCommand` 消费同一份 token，`#[to_command(...)]` 这个 helper 属性可能被 uniffi 拒绝。
`ToCommand` 用 `#[proc_macro_derive(ToCommand, attributes(to_command))]` 注册 helper 属性后，
该属性对编译器是惰性的，两个 derive 都收到它；uniffi 只认自己的 `#[uniffi(...)]`，其余忽略。

**实测结论：共存，无冲突。** 最小验证（提交 `c840617`）用一个 5 变体探针枚举
（`wrap` / `into` / `option_into` / `call` / `try_call` 各一）同时 derive `uniffi::Enum` 和 `ToCommand`：
编译通过、生成结果与手写 match 逐字段相同、`try_call` 的 `?` 正常往外传 `invalid_argument`。
铺开之后探针文件已删除（`core/errand-ffi/src/to_command_probe.rs`，126 行）。

绑定形状见 §6：**C# 与 Swift 生成物逐字节相同**。

## 3. 宏 crate 结构

```
core/errand-ffi-macros/
  Cargo.toml      proc-macro = true；deps: syn 2.0.119 / quote 1.0.47 / proc-macro2 1.0.107
  src/lib.rs      167 行
```

- workspace members 增加 `errand-ffi-macros`；`errand-ffi` 依赖它。
- **不依赖 errand-ffi / errand-core**（proc-macro 只消费 token），无环；core 免 UniFFI 的分层没有反转。
- 依赖版本全部取自 `core/Cargo.lock`（uniffi 依赖树里已经有）。`Cargo.lock` 的改动只有新成员本身，
  **没有新增任何外部 package**；`--offline` 全程可编。

生成的代码（形状与手写版一致）：

```rust
fn to_command(command: FfiCommand) -> Result<Command, FfiError> {
    Ok(match command {
        FfiCommand::Create { title, notes, target, after } =>
            Command::Create(NewTodo { title: title, notes: notes, target: target.into(), after: after }),
        …
        FfiCommand::LogCompleted => Command::LogCompleted,
        …
    })
}
```

另外生成一个 `#[cfg(test)] const TO_COMMAND_VARIANTS: &[&str]`（变体名清单），只给守卫测试核对覆盖用，
非测试构建里不存在。

宏对不认识的写法一律编译报错，不静默直传：非枚举、带泛型、元组变体、变体级除 `wrap` 外的键、
字段级除四个转换外的键、一个字段标两个转换、重复 `wrap`。

## 4. 转换属性清单（五类，20 处）

| 类别 | 属性 | 落在哪些变体·字段 |
| --- | --- | --- |
| 包进结构体 payload | `#[to_command(wrap = NewTodo)]` | `Create`、`CreateNote` |
| 包进结构体 payload | `#[to_command(wrap = EntryInput)]` | `QuickEntry`（10 字段同名直传） |
| `.into()` | `#[to_command(into)]` | `Create.target`、`CreateNote.target`、`CreateTodos.target`、`SetWhen.when`、`ShiftWhen.step`、`ShiftDeadline.step`、`Move.to`、`Nudge.direction`、`Close.status`（9 处） |
| `.map(Into::into)` | `#[to_command(option_into)]` | `Restore.to`、`ArchiveHeading.remaining`、`Close.remaining`（3 处） |
| fallible helper | `#[to_command(try_call = order_list)]` | `Reorder.list`、`Nudge.list`（2 处） |
| infallible helper | `#[to_command(call = repeat_spec)]` | `SetRepeat.spec`、`EditRepeat.spec`（2 处） |
| infallible helper | `#[to_command(call = reschedule_to)]` | `RescheduleRule.to`（1 处） |

合计 3 处 `wrap` ＋ 17 处字段转换 = 20 个属性。其余 **56 个变体纯同名直传**（72 − 16 个带标注的变体）（含 4 个 unit：
`LogCompleted` / `Undo` / `Redo` / `EmptyTrash`）。

命名与 brief 的一处出入：brief 写 `#[to_command(fn = repeat_spec)]`，但 `fn` 是 Rust 关键字，
做不了 meta path（`syn` 解析 `Path` 时就会报错），所以叫 `call` / `try_call`。语义与 brief 的
`fn` / `try_fn` 一一对应。

`ArchiveHeading` / `Close` 原来把 `remaining` 绑成 `r` 再用，生成版直接用 `remaining`——同一个值，
revert-check 逐字段对照过。

## 5. 删掉的手写行数

`core/errand-ffi/src/lib.rs`：**删 215 行 / 加 26 行**（净 −189）。

- 删：手写 `to_command` 整个函数 214 行 ＋ 旧 derive 行 1 行。
- 加：20 个属性行 ＋ 1 行说明注释 ＋ 1 行新 derive ＋ `use errand_ffi_macros::ToCommand;` 与空行 2 行
  ＋ `#[cfg(test)] mod to_command_tests;` 与空行 2 行。

手写 match 没有丢：**原样搬进测试**做 revert-check（见 §7）。

## 6. C# / Swift 零改动

`apps/` 下**一个文件都没改**，fixture JSON 不动。绑定再生逐字节对照（同一台机器、同一套 bindgen）：

```
# before：把 core/errand-ffi/src/lib.rs checkout 回 525b9c3 后重新 cargo build + bindgen
diff -r /tmp/n61-swift-before /tmp/n61-swift-after2   # 无输出
diff -r /tmp/n61-cs-before2  /tmp/n61-cs-after2       # 无输出
```

中间踩到一次：uniffi 会把 `///` 文档注释带进生成的绑定，我给 `FfiCommand` 加的那行说明注释
让 Swift/C# 各多了一行注释（**只是注释，不是形状**）。把那行从 `///` 改成 `//` 之后，
两端生成物与 base **逐字节相同**。

- `scripts/csharp-binding-smoke.sh`：99 passed（ContractFixtureTests / 错误 / 回调 / 释放全绿）。
- `scripts/swift-binding-smoke.sh`：绿（"Swift 调用 Rust 核心成功…收到 2 次变更通知"）。

## 7. 守卫测试与 revert-check

新增 `core/errand-ffi/src/to_command_tests.rs`（`#[cfg(test)] mod`，1080 行）。放 crate 内而不是 `tests/`：
`to_command` 和几个 helper 都是私有的，crate 内的单元测试能直接叫，**不用为了测试把 API 改公开**。

1. `every_variant_maps_to_the_expected_command`
   **72 个变体逐个构代表值**（78 行用例：`option_into` 的三个字段各覆盖 `Some`/`None`，
   `reschedule_to` 三个分支，`repeat_spec` 两种 mode，`order_list` 覆盖普通列表与分组列表），
   期望的核心 `Command` 是**手写的**、不经过被测代码的任何转换，`assert_eq!` 比整个 `Command`
   （`Command: PartialEq`）——变体判别对了但字段串位/映错也会红。
   代表值刻意各不相同（`t` / `n` / `i1,i2` / `x` / `a` / `b`）。
2. `fallible_conversions_propagate_their_error`
   分组标题当分组、空 ID 两种非法排序列表 × `Reorder`/`Nudge`：`to_command` 直接返回
   `invalid_argument`，不构造 Command。
3. `generated_matches_the_handwritten_match`（revert-check）
   手写 match **原样**拷进测试（只把函数名加了 `legacy_` 前缀），与派生结果在全部 78 个代表值
   ＋ 8 个排序列表补充输入（含 3 条错误路径）上逐字段相同；`FfiError` 没有 `PartialEq`，
   比它的 `code` / `message` / `retryable` 三个字段。helper（`order_list` / `repeat_spec` /
   `reschedule_to`）和几个 `From` 都没动过，所以两条路的差别只有「match 是谁写的」。
4. `table_covers_every_variant`
   守卫表的变体名集合 == derive 生成的 `TO_COMMAND_VARIANTS`。加了 `FfiCommand` 变体而忘了补表，
   这条就红（变异 M4 实证）。

先红后绿不适用：守卫测试钉的是**现状**，在 525b9c3 的手写 match 上就是绿的（提交 `dfb263d`
时已全绿），派生落地后仍然绿。它的作用是把手写 match 今天**不保证**的那部分（字段映对没映对）钉住。

## 8. 轨迹逐字节相同

```
scripts/contract-trace.sh /tmp/n61-trace-before   # 守卫测试提交 dfb263d，生产代码与 525b9c3 相同
scripts/contract-trace.sh /tmp/n61-trace-after    # 派生落地后
diff -r /tmp/n61-trace-before /tmp/n61-trace-after   # 无输出
```

30 个 trace 文件、2168 行，与 N60 的行数一致。

## 9. 变异实验（4 处，`cargo test --no-fail-fast`）

见 `/tmp/n61-mutations.log`。每处都是「改坏 → 特定测试红 → `git checkout HEAD --` 还原 → 绿」。

| # | 改坏的地方 | 红的测试 |
| --- | --- | --- |
| M1 | `repeat_spec` 的 `mode: spec.mode.into()` 写死 `RepeatMode::Schedule` | `every_variant_maps_to_the_expected_command` |
| M2 | `order_list` 的 `AnytimeGroup` 映成 `SomedayGroup` | `every_variant_maps_to_the_expected_command` |
| M3 | **宏本身**：`option_into` 从 `map(Into::into)` 改成 `and_then(\|_\| None)`（丢值） | `every_variant_maps_to_the_expected_command` |
| M4 | 给 `FfiCommand` 加一个变体 `CreateTodo`（守卫表没补） | `table_covers_every_variant` |

M1/M2 只红守卫表、**不红 revert-check**（两条路共用同一个 helper）——这正是守卫表存在的理由：
revert-check 证明「派生 == 手写」，守卫表证明「手写今天是对的」。
M3 两条都红：宏只影响派生那一侧，revert-check 立刻看出两条路分了叉。

M4 做了两次，两次都有信息：
- 只给 `FfiCommand` 加变体：**测试里那份手写拷贝**先编译报错
  `error[E0004]: non-exhaustive patterns: FfiCommand::CreateTodo { .. } not covered`——
  拷贝自带的穷尽性还在。
- 给拷贝也补上臂之后：派生 match **自动多一臂**、全部编译通过，红的是覆盖守卫
  `table_covers_every_variant`（`right` 里多出 `"CreateTodo"`）。这就是「加变体不会漏，
  但守卫表要跟着补」的实证。

四次还原后都回到 `8 passed; 0 failed`，工作区干净。

## 10. 验证

Rust（`cd core`）：

- `cargo test --no-fail-fast`：**870 passed / 0 failed**（75 个测试二进制），退出码 0。
- `cargo clippy --all-targets -- -D warnings`：干净（含新 crate `errand-ffi-macros`）。
- `cargo fmt --all -- --check`：干净。

绑定与契约：

- `scripts/csharp-binding-smoke.sh`：**99 passed**（含 ContractFixtureTests）。
- `scripts/swift-binding-smoke.sh`：绿。
- 轨迹 `diff -r`：无输出（§8）。

Swift（`apps/macos`）：

- **串行整趟** `SWIFT_TEST_SERIAL=1 SWIFT_TEST_TIMEOUT=900 scripts/swift-test.sh`：退出码 0，
  逐用例日志里 **1847 passed / 91 skipped / 0 failed**。
  91 是锁屏预期值（`requireAwakeDisplay` 自跳过），不是从并行日志推断的。
- **并行整趟** `scripts/swift-test.sh`：退出码 0，并行那趟 1923 个用例跑完无红，
  补跑的 `ErrandAppTests.MultiTagFilterTests` 15 个用例全绿。
- 屏幕状态探针 `/tmp/lockcheck2`（直接执行）：两趟前后都是 `dict_locked=1 asleep=1`，
  即**全程锁屏**；跑测试期间每 10s 一次 `caffeinate -u -t 2` 热身。
- `scripts/app-smoke.sh`：**ok**（临时目录＋`ERRAND_DATA_DIR`；写入/复核、后台启动、
  第二个实例交接、两库并存、重启恢复窗口全部通过）。没碰 ~/Applications 与用户数据库。

## 11. 提交

Base `525b9c3`（不含）→ `HEAD`：

| commit | 内容 |
| --- | --- |
| `dfb263d` | Task 1：守卫测试钉住现状（72 变体 / 78 用例），在手写 match 上就是绿的 |
| `c840617` | 最小验证：`errand-ffi-macros` crate ＋ 5 变体探针，确认 uniffi 属性共存 |
| `85d584a` | Task 2：铺满 72 变体、删 214 行手写 match、搬进测试做 revert-check、加覆盖守卫、删探针 |
| （本报告） | `apps/macos/N61-REPORT.md` |

未 push、未 merge。

## 12. 要 coordinator 定的

无。首选方案（derive）走通，没有退到 fallback，也没有保留手写。
唯一与 brief 的出入是属性名 `call` / `try_call`（`fn` 是 Rust 关键字，做不了 meta path），见 §4。