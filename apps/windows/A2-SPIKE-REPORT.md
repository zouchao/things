# A2 Spike 报告：C# 绑定验证（macOS + .NET 11）

分支 `w-a2-csharp`，提交 `75bb888`（测试）→ `94b8e25`（生成绑定 + 脚本）。日期 2026-12-19。

## 结论

**选用 UniFFI 的 C# 绑定生成器：NordSecurity `uniffi-bindgen-cs` v0.11.1+v0.31.0。**
C# 和 Swift 一样，直接调用 `core/daybook-ffi` 现有的 UniFFI 导出，没有改 `daybook-ffi` 的 UniFFI 版本（仍是 `=0.31.1`），也不需要 C ABI crate。
契约重放、错误回传、回调和释放的测试全部通过（13/13）。

## 1. 方案选择

| 方案 | 结果 |
|---|---|
| **UniFFI C# 生成器（uniffi-bindgen-cs）** | ✅ 采用 |
| C ABI + P/Invoke（`daybook-cabi`） | 不需要，没有实现 |

**版本兼容性**：uniffi-bindgen-cs 的标签写成 `v生成器版本+v对应的uniffi版本`。各标签对应的 uniffi 版本如下（查自 GitHub tags）：

```
v0.12.1+v0.32.2   v0.12.0+v0.32.0   v0.11.1+v0.31.0   v0.11.0+v0.31.0   v0.10.0+v0.29.4 ...
```

`v0.11.1+v0.31.0` 依赖 `uniffi_bindgen = "0.31.0"`。`daybook-ffi` 用的是 `0.31.1`，同属 0.31 补丁线，FFI 契约相同：
- 生成代码在加载库时会校验契约版本（`expected version 30`），也会逐个校验 6 个 API 的 checksum（`uniffi_daybook_ffi_checksum_*`），两项都通过了。校验不通过时会抛出 `UniffiContractVersionException` / `UniffiContractChecksumException`，所以测试能跑通，本身就说明两边一致。
- 安装方式：`cargo install --locked --root apps/windows/.tools --git … --tag v0.11.1+v0.31.0`，装在项目内（目录已 git-ignore），没有全局安装，也没有改全局配置。第一次从零编译大约 1.5 分钟，之后脚本检查到版本一致就直接复用。

**C ABI 备选并没有走不通，只是没必要走**：生成器能用，C ABI 就得多维护一个 crate、手写 JSON 序列化、所有权约定和释放函数，而且和 Swift 的接口会分叉，与 design.md §2 第 5 点（"核心接口是两个界面的唯一契约"）相悖。所以这里没有可贴的报错。
如果将来 uniffi-bindgen-cs 停止维护或跟不上 UniFFI 版本，C ABI 仍然是可行的退路。

**生成配置**（`apps/windows/uniffi.toml`）：`namespace = "Daybook.Core"`；`access_modifier = "public"`（生成器默认输出 `internal`，WinUI 应用在另一个程序集里，看不到 internal 类型）。

## 2. 新增内容

```
apps/windows/
  Directory.Build.props        net11.0；DaybookNativeDir 指向 core/target/debug/
  uniffi.toml                  uniffi-bindgen-cs 配置
  .gitignore                   Generated/ .tools/ bin/ obj/ TestResults/
  Daybook.Core/                类库：编译 Generated/daybook_ffi.cs，并把 libdaybook_ffi.dylib 拷到输出目录
  BindingSmoke/                控制台冒烟，对应 apps/macos/BindingSmoke/main.swift
  Daybook.Core.Tests/          xUnit 测试
scripts/csharp-binding-smoke.sh
```

`Daybook.Core` 单独做成一个类库，将来 WinUI 应用（A2w）可以直接引用它。生成的 `.cs` 文件和所有构建产物都不提交，做法和 macOS 侧一样。

## 3. 一条命令跑通（从零开始）

先删掉 `core/target`、`apps/windows/{Generated,.tools,*/bin,*/obj}`，再运行 `scripts/csharp-binding-smoke.sh`，全程用时 2 分 06 秒，退出码 0：

```
==> installing uniffi-bindgen-cs v0.11.1+v0.31.0 into …/apps/windows/.tools
==> cargo build -p daybook-ffi
==> generating C# bindings
Writing bindings file …/apps/windows/Generated/daybook_ffi.cs
==> dotnet run BindingSmoke
C# 调用 Rust 核心成功：买猫粮 -> completed，收到 2 次变更通知
==> dotnet test
…
thread '<unnamed>' panicked at …/uniffi_core-0.31.1/src/ffi_converter_traits.rs:394:9:
Callback interface failure: UnexpectedUniFFICallbackError(reason: "listener bug")      ← 由 ThrowingListener 测试故意触发
  Passed Daybook.Core.Tests.ErrorTests.NotFoundArrivesWithCodeAndNotRetryable [168 ms]
  Passed Daybook.Core.Tests.ErrorTests.FailedCommandKeepsCoreUsable [< 1 ms]
  Passed Daybook.Core.Tests.CallbackTests.EverySubscriberIsNotified [169 ms]
  Passed Daybook.Core.Tests.ErrorTests.UnknownViewIsInvalidArgument [< 1 ms]
  Passed Daybook.Core.Tests.ContractFixtureTests.ContractFixtureReplays(file: "create_query_complete.json") [170 ms]
  Passed Daybook.Core.Tests.CallbackTests.ListenerCanCallBackIntoCoreWithoutDeadlock [3 ms]
  Passed Daybook.Core.Tests.CallbackTests.ThrowingListenerSurfacesAsExceptionAfterCommit [1 ms]
  Passed Daybook.Core.Tests.CallbackTests.CallbacksFromWorkerThreadsAreDeliveredOncePerRevision [13 ms]
  Passed Daybook.Core.Tests.CallbackTests.RevisionIncreasesWithEachCommittedCommand [1 ms]
  Passed Daybook.Core.Tests.DisposalTests.DisposeWhileOtherThreadsCallNeverCrashes [10 ms]
  Passed Daybook.Core.Tests.DisposalTests.CallAfterDisposeThrowsObjectDisposed [< 1 ms]
  Passed Daybook.Core.Tests.DisposalTests.DisposingCoreReleasesItsListeners [3 ms]
  Passed Daybook.Core.Tests.DisposalTests.ThousandCreateDisposeCyclesDoNotLeak [170 ms]

Test Run Successful.
Total tests: 13
     Passed: 13
```

C# 编译：`0 Warning(s)`，`0 Error(s)`。

## 4. 每项要求对应的测试和证据

| 要求 | 测试 | 结果 |
|---|---|---|
| 契约重放 | `ContractFixtureTests.ContractFixtureReplays(file)`：Theory，`core/fixtures/contract/` 下每个 `*.json` 各算一条用例 | ✅ |
| 错误 | `ErrorTests.NotFoundArrivesWithCodeAndNotRetryable`、`UnknownViewIsInvalidArgument`、`FailedCommandKeepsCoreUsable` | ✅ |
| 回调 | `CallbackTests.RevisionIncreasesWithEachCommittedCommand`、`EverySubscriberIsNotified`、`CallbacksFromWorkerThreadsAreDeliveredOncePerRevision`、`ListenerCanCallBackIntoCoreWithoutDeadlock`、`ThrowingListenerSurfacesAsExceptionAfterCommit` | ✅ |
| 释放 | `DisposalTests.CallAfterDisposeThrowsObjectDisposed`、`DisposingCoreReleasesItsListeners`、`ThousandCreateDisposeCyclesDoNotLeak`、`DisposeWhileOtherThreadsCallNeverCrashes` | ✅ |
| 冒烟 | `BindingSmoke`（控制台，脚本里用 `dotnet run` 运行） | ✅ |

### 契约重放

重放的语义和 Rust、Swift 两个重放器一致：同样的 `$别名`，同样逐项比较 revision、ids、views 和行字段，`closed_day` 也一样把 null 和缺失区分开来比。另外多查了两点：失败的命令不会发出变更通知；每条成功的命令恰好发出一次通知。
测试从程序集元数据读出 `core/fixtures/contract/` 的路径，读的是仓库里同一批文件，没有另外拷贝。

**重放器确实能发现不一致**：把样例里的 `revision` 改成 3、`closed_day` 改成 `2026-12-19`，生成一份坏样例，用 `-p:ContractFixtureDir=` 指向它，测试失败：

```
Failed …ContractFixtureReplays(file: "create_query_complete.json")
   create_query_complete.json step 3: revision 2, expected 3
```

### 错误

Rust 的 `FfiError::Failed { code, message, retryable }` 到 C# 这边是 `FfiException.Failed`，带 `code`、`message`、`retryable` 三个字段。
测试确认了：`complete(["missing"])` 得到 `code == "not_found"`、`retryable == false`；查询未知视图得到 `invalid_argument`；`complete([存在的id, "missing"])` 整条命令回滚，存在的那条任务仍是 `open`。

### 回调与线程

- 每提交一次命令收到一次通知，revision 依次是 1, 2, 3；`ids` 和 `views` 都正确；多个订阅者都会收到通知。
- **非主线程**：8 个线程各创建 50 条任务，共 400 次命令。收到的 revision 恰好是 1..400，各一次，没有丢失也没有重复；没有一次回调发生在测试主线程上，回调分布在多个工作线程。测试用的 `Recorder` 用 `System.Threading.Lock` 保护内部状态。
- **重入**：在回调里再调用 `core.Query` 不会死锁，和 daybook-ffi 文档里"回调在释放锁之后才调用"的说法一致。
- **监听器抛异常**：`on_change` 没有声明错误类型，所以 C# 监听器抛出的异常会在 Rust 侧变成 panic，再以 `PanicException` 回到发命令的一方，但命令本身已经提交。这个行为已用测试固定下来，见下面"未解决的问题"第 2 条。

### 释放（IDisposable）

生成的 `DaybookCore` 实现了 `IDisposable`：内部有调用计数，多线程调用和 `Dispose` 同时发生也安全，并有终结器兜底。`ChangeListener` 由生成代码里的 `ConcurrentHandleMap` 持有，Rust 释放 `Arc<dyn ChangeListener>` 时会回调 `uniffiFree`，把它从表里删掉。

- `Dispose()` 之后再调用 `CreateTodo`、`Query`、`Complete`、`Subscribe`，都会抛出 `ObjectDisposedException`，不会崩溃；重复 `Dispose()` 没有副作用。
- `Dispose()` 之后，核心持有的 C# 监听器能被 GC 回收（用 `WeakReference` 检查 `IsAlive == false`），句柄表计数归 0。
- 50 轮测试：4 个线程一边调用一边 `Dispose()`，没有崩溃，调用方只会收到 `ObjectDisposedException`，结束后句柄表为 0。

**1000 次创建/释放的内存证据**：每个周期做这些事：打开核心、订阅、创建、完成、查询、`Dispose`。先预热 100 次再开始测量。对照组是 200 个**不释放**的核心，用来估算"泄漏一个核心要多少内存"。连续跑 3 次的结果：

```
[A2-MEMORY] before 1000 cycles: rss=114096 KiB managed=841 KiB handles=0
[A2-MEMORY] after  1000 cycles: rss=115168 KiB managed=874 KiB handles=0
[A2-MEMORY] delta  1000 cycles: rss=1072 KiB managed=32 KiB
[A2-MEMORY] control 200 undisposed cores: rss=18576 KiB (~92.9 KiB each), after disposing them rss=18592 KiB
[A2-MEMORY] listeners still alive after 1000 cycles: 0; live callback handles: 0
（第 2、3 次：rss 增长 2656 KiB、1040 KiB；managed 增长 31 KiB；handles 都是 0）
```

1000 次周期后 RSS 只涨了 1.0–2.6 MiB。按每个约 92 KiB 估算，泄漏 1000 个核心应该涨约 90 MiB；托管堆只涨了约 31 KiB；回调句柄是 0；1000 个监听器全部被回收。
对照组释放后 RSS 没有回落，这是分配器不把内存还给系统造成的，判断依据是句柄计数和监听器回收情况，不是 RSS 回落。

**测试确实能发现泄漏（反例）**：把周期里的 `using var core` 改成只往列表里加、不释放，再跑同一个测试，测试失败：

```
Assert.DoesNotContain() Failure: Filter matched in collection
[A2-MEMORY] delta  1000 cycles: rss=93696 KiB managed=831 KiB
[A2-MEMORY] listeners still alive after 1000 cycles: 1000; live callback handles: 1100
```

（试完已恢复原文件，没有提交。）

关于 `SafeHandle`：生成代码用的是 `ulong` 指针，加上原子调用计数和终结器，效果和 `SafeHandle` 相同（确定性释放、并发安全、有终结器兜底），所以没有再包一层。

## 5. 现有测试仍然干净

```
$ cd core && cargo test
test result: ok. 1 passed …  (contract_fixtures)
test result: ok. 5 passed …  (contract_smoke)
test result: ok. 2 passed …  (ffi_surface)
其余 0 个测试的目标也都是 ok，没有失败
$ cargo clippy --all-targets -- -D warnings
    Finished `dev` profile [unoptimized + debuginfo] target(s) in 18.55s
```

没有改动 `core/daybook-core`、`core/daybook-ffi`、`apps/macos/`、`docs/`，也没有改 `core/Cargo.toml` 和 `Cargo.lock`。

## 6. 未解决的问题

1. **UniFFI 升级要等生成器跟上**。uniffi-bindgen-cs 的每个版本只对应一个 uniffi 小版本。目前它最新的是 `v0.12.1+v0.32.2`，而 crates.io 上的 uniffi 已经到 0.33.0。以后 `daybook-ffi` 想升级 UniFFI，就得先等 uniffi-bindgen-cs 发出对应版本，同时改 `scripts/csharp-binding-smoke.sh` 里的 `BINDGEN_CS_TAG`。脚本里已写了注释提醒。
2. **监听器抛异常会变成 panic，让已经成功的命令看起来失败了**（`PanicException`，stderr 上还会打印 panic 信息）。macOS 侧也存在同样的风险。建议在 `daybook-ffi` 里让 `on_change` 返回 `Result<(), FfiError>`，或者在 Rust 侧吞掉回调错误并记日志，保证命令结果不受回调影响。这需要改 `daybook-ffi`，本任务没有改。
3. **没有取消订阅的接口**。design.md §2.1 要求"窗口销毁取消订阅"，但 `DaybookCore` 只有 `subscribe`，监听器要等核心被释放才会放掉。WinUI 多窗口（以及 macOS 多窗口，V1.1）都需要 `unsubscribe` 或者能返回订阅句柄的 `subscribe`。这同样要改 `daybook-ffi`。
4. **回调在发命令的那个线程上同步执行**。WinUI 侧要用 `DispatcherQueue.TryEnqueue` 切回 UI 线程。这是 A2w 要做的事，这里只验证了回调来自工作线程时是线程安全的。
5. **生成的 C# 命名不够地道**：错误字段是小写的 `code`/`message`/`retryable`，回调接口叫 `ChangeListener` 而不是 `IChangeListener`，错误类型叫 `FfiException.Failed`。可以用 `uniffi.toml` 的 `rename` 改名，或者在 WinUI 侧薄薄包一层。M0 先保持原样。
6. **Windows 上还没有实际跑过**。csproj 已经会在 `daybook_ffi.dll` 存在时把它拷到输出目录，生成代码也按库名 `daybook_ffi` 加载，但 Windows 目标（MSVC `cdylib`、x64/ARM64）要等 A2w 在真机上验证。
7. 第一次运行脚本需要联网，从 GitHub 拉取并编译生成器（约 1.5 分钟）。CI 里可以缓存 `apps/windows/.tools`。
8. 本机没有 CSharpier，生成器会打印一条格式化警告，脚本已把它过滤掉，不影响生成结果。

## 7. 对 docs 的修改建议（未改动，供协调者决定）

- **design.md §1 "绑定"一行**：把"UniFFI 的 C# 绑定生成器"写具体，比如"UniFFI 的 C# 绑定生成器（NordSecurity uniffi-bindgen-cs，版本随 UniFFI 小版本锁定）"。备选 C ABI 那一栏保留。
- **design.md §10 "C# 绑定（M0，A2）"一行**：可以标为已验证，例如"已在 macOS + .NET 11 跑通（uniffi-bindgen-cs v0.11.1+v0.31.0）"；备选方案那一栏改成"生成器停更或跟不上 UniFFI 版本时，改用 C ABI + P/Invoke"。
- **requirements.md §7 A2 一行**写的是".NET 8 控制台"，本机只有 .NET 11 SDK，实际用的是 `net11.0`。建议改成".NET 控制台（当前 net11.0）"，或者明确要求的最低版本（生成代码里的 `[LibraryImport]` 需要 .NET 7 以上，生成器按 `NET8_0_OR_GREATER` 切换）。WinUI 3 的目标框架到 A2w 再确定。
- **design.md §7 第 3 点（绑定测试）**目前只写了 Swift/XCTest，建议补上"C# 侧（xUnit，`scripts/csharp-binding-smoke.sh`）重放同一批契约样例"。
- **design.md §2 第 5 点**：建议补一句"UniFFI 版本升级受 Swift 与 C# 两个生成器共同约束"。
- 上面第 6 节第 2、3 条（回调错误隔离、取消订阅）建议作为 `daybook-ffi` 的后续工作包。
