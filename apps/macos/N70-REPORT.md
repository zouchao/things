# N70：使用教程（CLI／errand:// 参数文档）＋外部添加 cli 行归位

分支 `w-n70`，基 `main`（已含 N67＋N68＋N69）。用户拍板：**CLI 与 errand:// 链接不放在集成配置里**，
改由「使用教程」讲用法与支持的参数；外部添加那一页只留开关＋安全说明。

改动范围（`git diff --stat main..HEAD`）：

```
apps/macos/Sources/ErrandApp/SettingsWindow.swift            |  52 ++-
apps/macos/Sources/ErrandApp/UsageGuideWindow.swift          |  76 +++++
apps/macos/Sources/ErrandCommands/Localization/en.json       |  27 +-
apps/macos/Sources/ErrandCommands/Localization/zh-Hans.json  |  27 +-
apps/macos/Sources/ErrandCommands/UsageGuide.swift           | 138 ++++++++
apps/macos/Tests/ErrandAppTests/AppLookTests.swift           |   1 +
apps/macos/Tests/ErrandAppTests/UsageGuideLookTests.swift    | 201 +++++++++++
apps/macos/Tests/ErrandAppTests/UsageGuideTests.swift        | 368 +++++++++++++++++++++
```

**核心零改动**（`git status core/` 干净，文档只读源码核对）；`IntegrationPlugin.swift`、`URLHandler.swift`、
`ErrandApplication.swift`、四个 pane 构造器里除 `externalAddPane` 外一个字节没动；
N67／N68／N69 的测试文件一条没改、一条没删、一处断言没放松。

## 1. 形状

| 位置 | 内容 |
| --- | --- |
| 集成页右上（右详情顶栏，32pt 高） | 「使用教程」按钮，右边缘留 24pt（和 N69 底部「保存」对称） |
| 点它 | `UsageGuideWindowController`：620×620 的 utility 面板，可关、可拉大（最小 420×320），内容纵向滚 |
| 打开方式 | 只 `orderFront`，不 `makeKey`、不激活应用；面板是 `nonactivatingPanel` |
| 复用 | 第一次点才建，之后复用同一个（`isReleasedWhenClosed = false`），关掉再点还是它 |
| 文档三节 | ①命令行 errand ②errand:// 链接 ③允许外部添加（安全说明） |
| 每行 | 上面**用法原文**（等宽 11pt、可选中拷贝、按字符折行不横向溢出），下面本地化说明 |

左列表整列到底、右详情宽 479pt 都没变（N68 的断言原样绿），只是详情的高度让出顶栏那 32pt
（`detailColumn.height − 32 − 45`）。

## 2. 内容来源与逐项核对

**用法原文不是文案，是代码**：`syntax` 两种语言里一模一样、不翻译；只有说明走 L10n。
核对不是人眼比对就完事——`UsageGuideTests` 直接读真实源码做断言，实现改了文档没跟上就会红：

| 文档里的东西 | 核对来源 | 用例 |
| --- | --- | --- |
| 8 条命令行用法行 | `core/errand-cli/src/args.rs` 的 `USAGE`（空白归一后**逐字相等**，集合双向包含） | `testEveryCommandLineMatchesTheRealUsage` |
| 每条命令的选项集合 | 同文件 `let allowed: &[&str] = match verb.as_str()` 里每个 `&[...]`：文档的选项组集合＝解析器的选项组集合 | `testEveryDocumentedOptionIsOneTheRealParserAccepts` |
| `errand help`（`--help`／`-h`） | 同文件 `"help" \| "--help" \| "-h"` 分支（不在 USAGE 里，单独核对） | 同上第一条 |
| 7 个链接动作的**每一个参数** | `core/errand-core/src/quick_entry.rs` 的 `parse_url`：`"<action>" => &[...]` 逐条集合相等 | `testEveryURLActionAndParameterMatchesTheRealParser` |
| 13 个内置列表名 | `views.rs` 的 `is_special_list` ＋ `lib.rs` 的 `View::as_str` | `testTheDocumentedViewNamesAreTheOnesTheCoreAccepts` |
| 「windows／copy 只有命令行答得了」 | 真实核心跑一遍：`store.openURL("errand://windows")`、`…copy?as=text&id=inbox` 都抛错 | `testTheAppURLEntryReallyRefusesWindowsAndCopy` |
| 「写操作要先打开允许外部添加」 | 关着抛错、拨开后真的新建、标题按原文存 | `testExternalAddGateIsWhatTheDocumentSays` |
| 「daybook:// 旧名还认」 | `store.openURL("daybook://show?view=today")` 真的打开今天 | `testTheLegacySchemeStillWorksAsDocumented` |

### 2.1 命令行（照 `args.rs`，`--json` 是全局的，`main.rs` 读、`args.rs` 忽略）

| 用法行 | 选项 | 说明要点（都对着源码核过） |
| --- | --- | --- |
| `errand add <title> [--when <text>] [--deadline <text>] [--list <name\|id>] [--notes <text>] [--tags <a,b>] [--json]` | when／deadline／list／notes／tags | `when` 自然语言或 `YYYY-MM-DD`（`nlp_date::parse_when`）；`deadline` 只收具体一天（`quick_entry::create` 里非 `On` 就报 `is not a calendar day`）；`list` 名字或 ID，`no_list`＝无项目，不给进收件箱；`tags` 逗号分隔、必须已存在（`resolve_tags`，外部入口不新建标签）；`parse_title: false` ⇒ 标题按原文存 |
| `errand show <inbox\|today\|…\|YYYY-MM-DD> \| errand show --id <uuid>` | id | 只读、不受开关影响（`open_url` 的 `ShowItem`/`ShowView` 分支没有 gate）；`id` 可以是任务／项目／领域／标签或内置列表名（`list_view`）；日期今天及以后（`views::day_view`，过去的日子报错）；`-`／`_` 都认（`built_in_list` 里 `replace('-', "_")`） |
| `errand area rename <name\|id> <new title> \| errand area delete <name\|id>` | — | `resolve_area` 名字或 ID，同名报错不猜；删除把领域里的项目和直接的任务移进垃圾箱、可撤销（`core/tests/areas_projects.rs` 既有断言） |
| `errand area move <name\|id> [--after <area>] [--before <area>]` | after／before | 都不给＝放到最后（`ordering::neighbours` 的 `(None, None)`）；都给时必须挨着（否则 `conflict`）；不能拿自己当邻居 |
| `errand project move <name\|id> [--area <area>, empty for none] [--after <project>] [--before <project>]` | area／after／before | `area` 空串＝不属于任何领域、不给＝留在原处（`open_url` 的 `Some(a) if a.trim().is_empty() => None`） |
| `errand todo convert <id>` | — | 只认 ID（`args.rs`：任务没有唯一的名字） |
| `errand windows [--json]` | — | 只读窗口布局，每个窗口一行（`main.rs` 的 `Reply::Windows`）；布局由应用保存 |
| `errand copy <text\|json\|link> <list, as in show> \| errand copy <text\|json\|link> --id <uuid>` | id | 只有 socket 答（`answer_url`），链接不认；输出与界面「拷贝为」一致 |
| `errand help` | — | `--help`／`-h` 同义 |

节说明里另外写了：连的是正在运行的应用（`client::send`，没运行退出码 3）、`--when=fri` 写法、
同一选项不能给两次（`split` 里的报重）、`--json` 全局、退出码 0／1／2／3（`main.rs`）。
末尾一块等宽示例：`errand add "Title" --when fri` / `errand show today` / `errand copy text today`
——第一条就是从外部添加那一页搬过来的那行。

### 2.2 errand://（照 `parse_url`，只列**应用链接入口真的答得了**的七个）

| 动作 | 参数（与解析器逐项相等） |
| --- | --- |
| `add` | title、notes、when、deadline、list、tags |
| `show` | id、view、ids（三选一；`ids` 逗号分隔开特殊列表） |
| `rename-area` | area、title |
| `delete-area` | area |
| `reorder-area` | area、after、before |
| `reorder-project` | project、area、after、before |
| `convert-todo` | id |

`parse_url` 还认 `windows` 和 `copy`，但应用的链接入口答不了：`open_url` 对 `Copy` 直接返回
`copy only answers the "errand" command line`，`Windows` 的结果在 `CoreTaskStore.openURL` 里落到
`unexpected url outcome`。**所以文档把它们放在命令行那一节，并在链接节的说明里点名**——
用例 `testEveryURLActionAndParameterMatchesTheRealParser` 钉住「解析器认得但文档没列的恰好是这两个，
且说明里点了名」，`testTheAppURLEntryReallyRefusesWindowsAndCopy` 用真实核心证明这不是猜的。

节说明还写了：scheme 不分大小写、`daybook://` 旧名仍认（`SCHEMES`）、百分号编码（`+` 是空格）、
参数不能给两次、不认识的参数报错、写操作要开关、`show` 只读不受影响。

### 2.3 外部添加安全说明

复用**同一个键** `settings.external_add.note`（那一页和文档里是同一份文案，不另写同义词），
后面接 `guide.external.note`：开关在哪、默认关闭、拨一下即时生效（不用保存）、
关着时写操作报 `external_add_disabled` 一个字都不写、只读不受影响。

## 3. externalAddPane 归位前后

| | N69（前） | N70（后） |
| --- | --- | --- |
| 控件 | `externalAddToggle` ＋ `note` ＋ **`cli`**（monospace 11pt、可选中，文案键 `settings.cli` ＝ `命令行：errand add "标题" --when fri`） | `externalAddToggle` ＋ `note` |
| 代码 | `return pane([externalAddToggle, note, cli])` | `return pane([externalAddToggle, note])` |
| 开关行为 | 即时写核心（`externalAddChanged`） | **一个字节没改**，仍即时；不进暂存（`integrationSaveButton` 保持禁用） |
| 示例行去向 | — | 使用教程 › 命令行节末尾的等宽示例块 |
| `settings.cli` 键 | 只有这一处在读 | **两种语言里都删掉**（没有别处复用；`unused-l10n-keys --check` 干净） |

守它的用例：`testTheExternalAddPaneKeepsTheSwitchAndNoteAndDropsTheCLILine`（开关在、说明在、
没有 `errand add` 字样、没有 monospace 文本框、拨一下即时写核心、保存按钮仍禁用）
＋ look 的 `testTheExternalAddPaneAfterTheMoveInBothAppearances`（浅／深各一遍）。

## 4. TDD：先红后绿

先写 `UsageGuideTests`（14 条）＋ `UsageGuideLookTests`（3 条），跑
`scripts/swift-test.sh --filter UsageGuide`：**红**，编译期就断在新 API 上
（`cannot find 'UsageGuide' in scope`、`has no member 'integrationGuideButton'`、
`has no member 'usageGuideForTesting'`），日志留在 `/tmp/n70-red.log`。
实现后同一趟 17 条全绿。中途两处真实修正（都不是放松断言）：

1. 读源码的仓库根算少了一层（`#filePath` 往上要 5 层不是 4 层）——`NSCocoaErrorDomain 260`，改对。
2. look 里「这一页只剩一个文本框」在 **Errand.app 的 SDK** 下数出 2 个：多出来的那个是
   **开关自己的标题**（`NSButton.switch` 在 app 的 SDK 下把标题做成 `NSTextField` 子视图，xctest 的 SDK 下不是）。
   改成排除开关子树后再数，并把两个字段的实际文案印进断言消息——量的是「这一页的文本框」，不是开关的内部结构。

## 5. 变异（6 处，5 杀 1 环境等价；每处跑完立刻 `git checkout` 还原，还原后复跑绿）

| # | 变异 | 结果 | 红在哪 |
| --- | --- | --- | --- |
| m1 | `openUsageGuide()` 直接 return（入口不打开文档） | **红** 7 条 | 入口/文档/复用/不抢前台/两语言/示例搬走 ＋ look 文档窗口那条 |
| m2 | externalAddPane 残留 monospace cli 行 | **红** 6 条 | 行为那条（"这一页不再摆命令行"、"没有 monospace 的代码行"）＋ look 浅/深（文本框数、monospace） |
| m3 | 给 `add` 臆造一个 `priority` 参数 | **红** 2 条 | 参数集合与 `parse_url` 不符；用法行里也没有它 |
| m4 | `orderFront` → `makeKeyAndOrderFront`（抢前台） | **等价（未杀）** | 后台 xctest 进程里应用不活跃，**任何窗口都成不了 key**，两种写法观测不到差别 |
| m5 | 文档漏掉 `errand windows` 那一行 | **红** 1 条 | 与真实 USAGE 的集合对不上 |
| m6 | 去掉面板的 `.nonactivatingPanel` | **红** 1 条 | 「显示它不把应用激活到前台」 |

m4 的处理不是放宽断言，而是**把不抢前台做成结构性的**：面板加 `.nonactivatingPanel`
（即使应用不在前台，显示它也不会把应用激活起来），并加断言钉住这个 styleMask——
于是「抢前台」这一类退化由 m6 守住。原来的 `NSApp.keyWindow` 前后不变、文档窗口不是 key
两条断言原样保留（醒屏、应用活跃时它们才是真正有效的那一半）。

## 6. look 与 AppLookHost

`UsageGuideLookTests` 3 条，浅色／深色各一遍，只量点不取像素（同 `SettingsLookTests`，
所以不用 `requireAwakeDisplay`、锁屏也不跳过）：

1. `testTheGuideButtonSitsAtTheTopRightOfTheIntegrationsPage`：入口在右半边、贴顶边（<44pt）、
   在右详情上面、右边缘对齐矩形留 24pt。
2. `testTheExternalAddPaneAfterTheMoveInBothAppearances`：只剩开关＋说明，两者左边缘都在 24pt 线上、
   说明在开关下面、内容宽等于视口宽、这一页（排除开关子树）只有说明一个文本框、没有 monospace。
3. `testTheGuideWindowShowsEveryRowInBothAppearances`：文档纵向滚不横向滚、三节自上而下、
   每行用法原文等宽可选中、说明在用法下面、每块都不越左右边界。

已登记进 `AppLookTests.testTheMainWindowAndCards`（ErrandAppTests 那一个 bundle 一次跑完，N54）。
嵌套宿主实跑：`--filter AppLookTests/testTheMainWindowAndCards` **Executed 1 test, 0 failures**，
33 个类（含 `UsageGuideLookTests`）都 `passed`，没有 "did not run"。

## 7. 验证

| 项 | 结果 |
| --- | --- |
| core `cargo test --no-fail-fast` | **870 passed / 0 failed / 4 ignored**（与 N69 一致） |
| core `cargo clippy --all-targets -- -D warnings` | 干净（exit 0） |
| core `cargo fmt --check` | 干净（exit 0） |
| `scripts/app-smoke.sh` | 绿 |
| `scripts/swift-binding-smoke.sh` | 绿 |
| `scripts/csharp-binding-smoke.sh` | 绿 |
| `scripts/unused-l10n-keys.py --check` | 干净（exit 0，两种语言键集合一致） |
| N67／N68／N69 回归（9 个类 110 条） | 全绿：SettingsIntegrationsTab 21、IntegrationDraft 14、IntegrationRegistry 19、IntegrationPanelWiring 2、SettingsLook 4、Calendar/Jira/Teams Settings、SecretInjection |

### 7.1 整趟串行（`SWIFT_TEST_SERIAL=1 SWIFT_TEST_TIMEOUT=900`）

**2116 条：2025 passed / 91 skipped / 0 failed**，226.7s，exit 0。
用例总数 2099（N69）→ 2116：新增 `UsageGuideTests` 14 ＋ `UsageGuideLookTests` 3，**一条没删**。

**91 个跳过 = 68（醒屏基线）＋ 24（锁屏自跳过）− 1（`DisplayGuardTests.testTheSkipCarriesTheReason`
这一趟反而跑了）**。根因查清：**整趟机器是锁屏状态**，不是回归、也不是计时抖动。

- 屏幕探针 `/tmp/lockcheck2`：跑前 `dict_locked=1 asleep=0`，跑后 `dict_locked=1 asleep=0`，
  中途每 20s 采一次共 15 次，**全部 `dict_locked=1 asleep=0`**（屏幕亮着但锁着）。
- 多出来的 24 个跳过全部带 `needs an awake, unlocked display`：
  ChecklistInteraction 8、CardLayout 5、ThingsLayout 3、PopoverAnchor 3、QuickEntryLayout 1、
  CardTagField 1、GetInfo 1、NewTaskUserPath 1、TagEditor 1。
- `DisplayGuardTests` 三条这一趟**都跑了并通过**（其中 `testTheSkipCarriesTheReason` 只在屏幕不可用时才检查，
  醒屏那趟它是跳过的）——这正是「锁屏 → 跳过而不是假红」的契约在起作用。
- **没有任何 look 用例被跳过**：`UsageGuideLookTests` 3、`SettingsLookTests` 4、
  `SettingsIntegrationsTabTests` 21、`IntegrationDraftTests` 14 在这一趟里都 `passed`。
- 行高 settle 的冷负载计时抖动：这一趟**没有**出现（0 failed，也没有靠放宽断言换来的绿）。
- 用 `caffeinate -d` 按住「显示器不休眠」跑（只在这趟进程存活期间有效，不改系统设置、不改外观）；
  它管不了锁屏，所以锁屏那 24 条照契约跳过。

### 7.2 并行（默认 8 worker ＋ 串行补跑）

`scripts/swift-test.sh`：并行那趟 **2101 条零红**，串行补跑 `MultiTagFilterTests` **15 条零红**，
合计 2116，与串行那趟总数对得上，exit 0。

## 8. 提交

```
2e22a08 N70: 转绿——入口＋文档窗口＋外部添加归位＋l10n（新 14 个用例）
ee79eff N70: look——三条浅/深，登记进 AppLookHost
5bad91f N70: nonactivatingPanel ＋ 断言（变异 m6 红）
8febb08 N70: look 修正——app SDK 下开关标题也是 NSTextField 子视图
d344543 N70: 删除领域的说明写准确（照 core 既有断言）
343a4ba N70: report
8be624f N70: 注释归位——底栏那句说明留在 buildIntegrationFooter 上
```

整趟串行／并行跑在 `d344543` 上；之后的 `8be624f` **只挪了一句注释**（不改行为），
改完复跑 `UsageGuide|SettingsIntegrationsTabTests|IntegrationDraftTests|SettingsLookTests|IntegrationRegistryTests|IntegrationPanelWiringTests`
**78 条全绿**、`unused-l10n-keys --check` 仍干净。

不 push、不 merge（只有 coordinator 能 merge）。试用只经临时目录＋`ERRAND_DATA_DIR`（三 smoke 脚本自带），
没碰 `~/Applications/Errand.app`、`~/Library/Application Support/Errand`、`app.errand.dev` 偏好和钥匙串；
测试一律 `secrets: InMemorySecretStore()`（N66）；没开系统设置、没改外观。