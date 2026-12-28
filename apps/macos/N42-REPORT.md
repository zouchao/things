# N42 报告：桌面小组件（WidgetKit）

分支 `w-n42`，从 main `47ffbe8` 开出，N42b 又把 main `535a6d1`（N41 快捷指令/Siri）合了进来。没有推送，也没有合进 main。提交范围 `47ffbe8..` 本报告所在的提交。

| 提交 | 内容 |
|---|---|
| `1122872` | Things 小组件的官方资料与四张配图；核心 `Core::open_read_only` + FFI `openReadOnly`（Rust 6 个测试、Swift 绑定 3 个测试） |
| `2bb46df` | `ErrandWidgets`（选择、内容、只读读副本、时间线、SwiftUI 视图、AppIntents 配置）、`ErrandWidgetExtension`、核心 `write_copy`、应用侧发布、构建脚本组装 `.appex`、`scripts/widget-spike.sh` |
| `a2c0bae` | 共享方式改成「应用数据目录下的副本 + 扩展的 home 相对只读例外」（app group 那条路实测走不通）；小组件字号/行数/截止日短语再对了一遍 Things 截图；14 张截图 |
| `01f1afd` | 副本跟着应用真正在用的数据目录走（`forApp`）；读不到库时不画计数；小组件类型常量只留一处；重拍两张 unavailable 截图 |
| `4f6d1fd` | spike 加第 7 步（chronod 描述符缓存的对照）、第 4 步补一个带组权限的探针、第 6 步显式指默认共享路径 |
| `48fb0f0` | `WidgetShareController` 的 `library` 改成必传（去掉 `= .shared()` 这个坑） |
| `059c3a8` | spike 与 app-smoke 跑完连扩展容器、组容器一起清掉（本来没有的才删） |
| `41a8e19` | 合并 main `535a6d1`（N41）：四处冲突双方都留 |
| `ed7c59c` | 扩展自己的 AppIntents 元数据；配置参数改成可选（非可选一读就 trap），6 个配置测试 |
| `f243415` | 报告补 N42b 一节与合并后的检查结果 |
| `b15570a` | 再合 main `f9e5a4e`（重拍的 16 张截图，纯图片） |
| 本报告 | `apps/macos/N42-REPORT.md`、README 的小组件一节、`docs/things-reference/README.md` |

## Things 怎么做（2026-12-28 用 curl 取）

- 文章 **2803567「Using Things' Widgets」**：小组件不是「今天一个、计划一个」，而是**一个可配置的列表小组件**——
  「every Things widget can be configured individually」。列表选择器里有：内置列表（Today、Upcoming…）、
  **自己的项目和领域**、**Quick Find 列表**（Deadline、All Projects）、**任意标签**；列表选择还能**再叠一个标签筛选**
  （「Deadlines filtered by a work tag」；两个标签 = 选择器里一个、筛选里一个）。
- 每块小组件另外三个设置：**Plus Button**（藏起来 / 收件箱＝蓝色 / 当前列表＝灰色；「小尺寸永远没有 ＋」）、
  **Appearance**（和主应用、系统深浅色独立；Mac 在 设置 → 外观 → 「Icon & widget style」）、
  **Interactivity**（默认可以直接在小组件里勾掉；关掉后点复选框改成打开应用）。
- **Mac 的尺寸与排版**（Mac 页签的配图 `things-widgets-mac-desktop.jpg`，已下载）：
  - 大（Today）：左上角黄色星标 + 粗体「Today」；右上角**浅粉圆圈里的红色「1」**（今天到期的项数）和旁边**灰色的「8」**（总数，图里正好 8 行）；
    8 行，每行标题下面一行灰色的所属项目/领域；右边截止日「⚑ today」红、「⚑ 1d left」灰；今晚的行标题前有月亮；右下角**蓝色圆形 ＋**。
  - 中（Family 领域）：图标 + 粗体名字，4 行，**没有所属副标题**、没有计数、图里也没有 ＋；项目行是**蓝色进度饼**（不是复选框），右边「⚑ 4d left」。
  - 小（Errands 标签 / Upcoming）：图标 + 名字，4 行、单行标题、无副标题无计数无 ＋；Upcoming 每行前面有灰色星期「Wed」，标题折两行，所以只放 3 行。
  - 「中尺寸不显示列表名」是 2023-12-19 起**有意为之**（文章 5015936：「Users overwhelmingly asked for more to-dos per widget」）。
- **超大尺寸**：iPad 配图 `things-widgets-ipad-upnext.jpg` 里是 **Up Next**（Today / Tomorrow / Thursday / Friday 分栏）和**双栏的 List**（项目，分组标题蓝字，清单计数 1/9）。
  `.systemExtraLarge` 在 macOS 14 起也有，但 Things 的 Mac 资料里没有它。
- **锁屏小组件**（只有 iOS/iPadOS）：List、Progress（完成度圆环）、New To-Do（⊕ 进收件箱）。Mac 没有对应物。
- **日历事件不在小组件里**（「due to technical limitations we can't ensure that the calendar events … are up to date」）。
- **更新时机**：文章 5015936「In order to see current data in the widget, make sure that Things is running」——主应用跑过才有新数据。
- 更复杂的动作，Things 让用户去做一个 **Shortcuts 小组件**，而不是再加小组件种类。

配图（只自用，不打包进产品）：`docs/things-reference/things-widgets-{mac-desktop,iphone-sizes,ipad-upnext,customize}.jpg`。

### 没找到答案的，我的取舍

| 问题 | Things 资料 | Errand |
|---|---|---|
| 中尺寸有没有 ＋ | 文章说小尺寸永远没有；Mac 的中尺寸配图里没有 | 只有大尺寸有 ＋（照 Mac 截图） |
| 中/小尺寸有没有计数 | Mac 截图里只有大尺寸有；iPhone 小尺寸有灰色总数 | 只有大尺寸有（照 Mac 截图） |
| 小尺寸标题折行 | Upcoming 折两行、只放 3 行；标签小组件是单行 | 按天分组的列表（计划、有截止日期）小尺寸放 3 行、标题两行；别的列表 4 行单行，超长省略号 |
| 空列表画什么 | 没写 | 标题和图标照常，正文一句「这里没有待办 / Nothing here」 |
| 读不到数据画什么 | 有「Open Things on iPhone to continue」（那是加错了 iPhone 小组件） | 「打开 Errand 更新小组件 / Open Errand to update this widget」 |
| 分组标题 | 大 Today 截图里没有分组标题，是平铺 | 平铺；按时间分组的列表把日期放到行首（Things 的 Upcoming 就是这样） |
| ＋ 点了做什么 | 直接新建一条（收件箱或当前列表） | **打开应用里的那个列表**：`errand://add` 要求非空标题，没法建空白任务。差别写进 README |
| 勾选框点了做什么 | 默认当场完成 | **打开应用定位到那一项**（等于 Things 关掉「交互」时的行为）。原因见下面「硬骨头」 |
| 超大尺寸、进度环、锁屏 | iPad/iOS 有 | 没做 |
| 日志、垃圾箱能不能当小组件 | 选择器里「任何内置列表」 | 没放进选择器：小组件是「接下来做什么」，不是归档 |

## 硬骨头：SwiftPM 构建 + ad-hoc 签名的扩展，到底能走到哪一步

全部实测，脚本 `scripts/widget-spike.sh`（`SKIP_BUILD=1` 可以用已经构建好的包重跑）。本机 macOS 27.2.1、Xcode SDK 27.3。
先用一个最小的 swiftc 小组件（静态内容）摸清规则，再换成真的 Errand 扩展复测，结论一致。

### ① 扩展的外壳：SwiftPM 的可执行文件就够用

对照 `/Applications/Microsoft Edge.app/Contents/PlugIns/MicrosoftEdgeWidgets.appex`（Developer ID 签名的真实小组件）：
`CFBundlePackageType = XPC!`，`NSExtension.NSExtensionPointIdentifier = com.apple.widgetkit-extension`，
二进制是 **MH_EXECUTE**（`otool -h` filetype 2）——和 SwiftPM 产出的可执行文件一样。所以不需要 Xcode 工程：
`swift build --product ErrandWidgetExtension` 出来的二进制放进 `Contents/MacOS/`，补一个 Info.plist 和资源目录就是一个 `.appex`。
资源（`ErrandCommands.bundle` 的命令目录与本地化表、`ErrandList.bundle` 的 Things 符号、配置面板的 `Localizable.strings`）
放 `Contents/Resources/`，`Bundle.module` 在那儿找得到。

### ② 不沙盒化 → 系统直接拒收

第一版没给权限，`pluginkit -a` 返回 0，但 `pluginkit -m` 里没有它。pkd 的日志说得很直白：

```
pkd: [com.apple.PlugInKit:discovery] rejecting; Ignoring mis-configured plugin at
[…/SpikeWidgets.appex]: plug-ins must be sandboxed
```

加上 `com.apple.security.app-sandbox` 之后，**ad-hoc 签名照样被收下**：

```
$ pluginkit -mAvvv -p com.apple.widgetkit-extension | grep -A6 errand
     app.errand.dev.widgets(0.1.0)
            Path = …/Errand.app/Contents/PlugIns/ErrandWidgets.appex
             SDK = com.apple.widgetkit-extension
    Parent Bundle = …/Errand.app
     Display Name = Errand
```

chronod 也发现了它：

```
chronod: [com.apple.chrono:extensions-verbose] Added extensions:
  [<WidgetExtension - identifier: app.errand.dev::app.errand.dev.widgets, version: 634, … isApple: false>]
chronod: [com.apple.chrono:timeline] Reload requested for app.errand.dev::app.errand.dev.widgets … reason: extensionChanged
```

登记那一刻 chronod 先说 `Ignoring restricted or unknown extension app.errand.dev.widgets`（试用宿主还没启动过）；
应用真的跑起来之后才有上面的「Added extensions / Reload requested」。但紧接着是这几条：

```
chronod: [com.apple.chrono:descriptor] Requested to add extension, but purging instead because we shouldn't cache it:
  <WidgetExtension - identifier: app.errand.dev::app.errand.dev.widgets … isApple: false> - isApple? false
chronod: [com.apple.chrono:descriptor] Purging descriptors for extensions: [app.errand.dev::app.errand.dev.widgets]
chronod: [com.apple.chrono:reloadService] Error setting last requested reload date … FOREIGN KEY constraint failed
```

**前两条不是「第三方都这样」的无害日志**——一开始容易这么读，做个对照就露馅了。
把 chronod 自己的库（`~/Library/Group Containers/group.com.apple.chronod/chronod/chrono.sql`）拷一份到临时目录只读查（原库没动）：

| | `Descriptors` 里的条数 |
|---|---|
| 本机的第三方小组件：Citrix、Word / Excel / PowerPoint / Outlook、Teams、Edge、微信读书、浮引（N42 时 8 个，N42b 复跑时 Edge 也进来了，9 个） | 每个都有 |
| 这次的 `app.errand.dev.widgets` | **0**（`ExtensionMetadata` 也是 0） |

浮引那个是 `Developer ID Application: JUN LIU (3MFNWTLLFG)` 签的，我们这个是 `Signature=adhoc`。
脚本第 7 步把这个对照打印出来（带 UUID 前缀的那些是配对手机同步来的 iOS 小组件，不算本机）。

**所以「purging」很可能就是拦路的那一步。** 但有两个变量分不开：签名（ad-hoc vs Developer ID）
和宿主位置（临时目录 vs `/Applications`——本机那 8 个都在 `/Applications`）。
任务规定试用只能装在临时目录，没法只改一个变量再测，所以不能断言是哪一个。

### ③ 系统会不会真的把它画出来：**没有验证**

要走到「系统取时间线 → 渲染」，得让小组件画廊去问它。试过、走不通的路：

- 主应用调 `WidgetCenter.reloadTimelines(ofKind:)` / `reloadAllTimelines()`：没有已放置的小组件时 chronod 不动（日志里没有任何扩展启动）。
  `getCurrentConfigurations` 返回 `success([])`。
- 直接跑 `.appex` 的二进制：**SIGTRAP（133）**。崩溃栈是
  `ExtensionFoundation _EXRunningExtension._shared → MainActor.assumeIsolated`——没有宿主给的扩展上下文时它自己 trap。
  这是 appex 的正常行为，说明不了系统会不会加载。
- 想让 chronod 主动去取描述符：`ChronoServices` 的 `CHSChronoServicesConnection.fetchDescriptorsForContainerBundleIdentifier:completion:`。
  chronod 明确拒绝：

  ```
  chronod: [com.apple.chrono:xpc] Chrono widget service connection from <… fetch3-bin …>
    failed to authenticate <entitled: false>
  ```

  这条 XPC 要私有权限，ad-hoc 签名拿不到。
- 剩下的办法就是打开桌面/通知中心的小组件画廊——那会接管用户的屏幕，任务里明确不做。

**所以诚实的结论是：注册这一步通了，渲染这一步没验证，而且 chronod 明确没有留下我们的描述符（见 ②）。**
**签名 / 安装方式很可能就是门槛**——本机 Developer ID 签名、装在 `/Applications` 的第三方小组件都有缓存的描述符，
我们的 ad-hoc 扩展被明确 purge 掉。要分清到底卡在哪个变量，需要一次 Developer ID 签名 + 装进 `/Applications` 的试装，
再由人把小组件拖到桌面看一眼；这两件事本任务都不做。

### ④ 数据怎么共享：app group 这条路在本机**走不通**

按教科书做法先试了 app group：

- **沙盒化的进程**带 `com.apple.security.application-groups` 时，组容器能建能写——**而且 ad-hoc 签名下组名不需要真的团队 ID 前缀**
  （`N42FAKE.app.errand.dev.widgets`、`app.errand.widgets` 都实测可写）。不在权限清单里的组名则被拒。
- **沙盒化的进程读不到应用的数据目录**：`~/Library/Application Support/<别的目录>/errand.sqlite` → 「you don't have permission to view it」。
  （注意：沙盒里自己新建的文件自己读得到，那不算数；探针改成读脚本在沙盒外先建好的文件才问对了问题。）
- **但不沙盒化的应用写不进组容器**：`~/Library/Group Containers/app.errand.widgets/Widgets` →
  `NSCocoaErrorDomain 513 / NSPOSIXErrorDomain 1 "Operation not permitted"`。
  带 `application-groups` 权限、不带、先调 `containerURL` 再建、直接拼路径建——四种都试过，都是 EPERM。
  一个没有 bundle 的普通命令行工具反而建得了（TCC 把它算在终端头上）；一旦目录被 `containermanagerd` 认领
  （多了 `com.apple.containermanager.identity`），应用就更写不进去。**沙盒化的扩展写得了，不沙盒化的应用写不了**——正好反了。

所以改成这条走得通的路（每一步都实测过）：

1. 应用把库用 **`VACUUM INTO`** 完整复制一份到**自己数据目录下的 `Widgets/`**
   （默认 `~/Library/Application Support/Errand/Widgets/errand.sqlite`）。应用自己的目录，随便写。
2. 扩展的权限里加 **`com.apple.security.temporary-exception.files.home-relative-path.read-only`**，只开这一个子目录。
   ad-hoc 签名下实测生效（这类例外不需要 provisioning profile 校验）。
3. 副本是 **`delete` 日志模式**（`VACUUM INTO` 的产物，加了测试钉住），只读打开**不需要建 `-shm`**，所以只读权限就够。
4. 扩展用核心的 `open_read_only` 打开副本：查询照常，写命令返回 `storage`，不迁移、不新建、不移开文件。

`scripts/widget-spike.sh` 第 6 步把这条端到端跑了一遍：应用后台启动（临时库）写出 212992 字节的副本，
签着同样权限的沙盒探针 `sqlite3_open_v2(… READONLY)` 打开它并 `SELECT count(*) FROM items` 成功。

**代价**：`temporary-exception` 这类权限 **App Store 不接受**，Developer ID 分发可以（Errand 的发布计划 D1 就是 Developer ID + 公证）。
要上 App Store，就得把应用也沙盒化，那时 app group 才是正路——那是另一个任务。

### ⑤ 交互（在小组件里直接勾掉）没做

Things 默认可以。Errand 的扩展沙盒化、只拿得到副本的只读权限，写不了应用的库；
应用的命令通道（`errand.sock` / CLI）也在扩展够不着的地方。现在点复选框 = `errand://show?id=…` 打开应用定位到那一项，
等于 Things 把「交互」关掉时的行为。要做成可交互，得把命令通道搬进扩展够得着的地方（或者让扩展把命令写进一个应用会读的队列）。

### 换成 Developer ID 的构建，具体要做什么

现在 `scripts/build-errand-app.sh` 三处 `codesign` 都写死 `--sign -`（ad-hoc）。要换：

1. **证书**：Developer ID Application 证书 + 私钥（团队 ID）。三处 `--sign -` 换成 `--sign "Developer ID Application: … (TEAMID)"`，
   并加 `--options runtime --timestamp`（hardened runtime + 时间戳，公证要）。签名顺序不用改：
   `--deep` 应用 → 单独签扩展（带权限）→ 再签一次应用（带 designated requirement，N25 的提醒槽靠它）。
2. **权限**：扩展的 `com.apple.security.app-sandbox` 保留；
   `com.apple.security.temporary-exception.files.home-relative-path.read-only` 在 Developer ID + 公证下能用，App Store 会拒。
   要改走 app group 的话：组名得带真团队 ID 前缀（`TEAMID.app.errand.widgets`），两边权限都要写，
   **而且应用也得沙盒化**——本机实测不沙盒化的应用写不进组容器（见 ④）。
3. **公证**：`xcrun notarytool submit Errand.zip --keychain-profile … --wait` → `xcrun stapler staple Errand.app`。
   扩展是嵌套代码，跟着应用一起公证。
4. **装到 `/Applications`**（本机那 9 个有缓存描述符的第三方小组件都在那儿），不要从临时目录跑。
5. **怎么算通了**（三条都要看）：
   - `pluginkit -mAvvv -p com.apple.widgetkit-extension` 里有 `app.errand.dev.widgets`；
   - 启动应用后 chronod 日志里**不再有** `purging instead because we shouldn't cache it`；
   - `chrono.sql` 的 `Descriptors` 里出现 `app.errand.dev.widgets`（脚本第 7 步就是这么数的）。
   最后由人把小组件拖到桌面，确认时间线、跨零点、点行打开应用。
6. 脚本上要动的就是签名身份那几行（参数化成 `SIGN_ID`）加一步可选的公证/装订；扩展的组装、Info.plist、权限文件都不用改。

## 做了什么

### 核心（Rust）

- `Core::open_read_only(path, clock)` / `Store::open_read_only`：`SQLITE_OPEN_READONLY` 打开已存在的库，
  比对 `schema_migrations`：正好对上才开；更新版本写的返回 `schema_too_new`，结构对不上返回 `snapshot_invalid`，
  **不像 `open` 那样把库移到旁边**，也不新建、不迁移、不收尾恢复、不做快照。撤销栈是连接自己的 TEMP 表，只读连接照样建得了。
- `Core::write_copy(to)` / `backup::write_copy`：`VACUUM INTO` 到一个临时名，清掉旧副本的 `-wal`/`-shm`，再改名换上。
  原库照常读写，副本是写下这一刻的一致快照。
- FFI：`ErrandCore.openReadOnly(path:day:)`、`writeCopy(to:)`。

### Mac：`ErrandWidgets`（新模块）

| 文件 | 干什么 |
|---|---|
| `WidgetSelection.swift` | 选哪个列表 + 标签筛选；字符串键（`today`、`project:p1`、`today#t1`）；深链接；`WidgetSize` 的行数/字号/副标题/计数/＋ 规则 |
| `WidgetContent.swift` | 视图要画的值：状态（ready / empty / unavailable）、标题、图标、行、总数、今天到期数 |
| `WidgetContentBuilder.swift` | 把核心算好的一页裁成小组件内容：顺序和成员完全跟核心，尺寸决定画几行 |
| `WidgetLibrary.swift` | 共享目录怎么定、只读打开副本、配置面板的选项；读不到就是 `unavailable` |
| `WidgetTimeline.swift` | 时间线：现在 + 下一个零点两条，之后 `.atEnd` |
| `WidgetShare.swift` | 应用侧：每次提交后发布副本并 `reloadTimelines`，0.5 秒内的连续变更合并成一次 |
| `ErrandWidgetView.swift` | SwiftUI 视图，图标用 `ThingsSymbol` / `ListIcon` / `ProgressPie`，颜色用 `Theme` 的 token |
| `WidgetConfiguration.swift` | AppIntents 配置：列表选择器（动态选项）、标签筛选、＋ 按钮三选一 |
| `ErrandListWidget.swift` | `AppIntentConfiguration` + 时间线提供者，支持小/中/大 |

- **内容规则**：整页行数才是右上角的总数（不是画出来的那几行）；粉色圆圈里是「截止日 ≤ 今天且未完成」的项数，和侧边栏红色数字同一个口径。
  今晚的月亮在哪儿都画（Things 的今天小组件里也有），黄星只在非今天的列表里。项目行画进度饼、没有复选框。
  截止日写得比列表短：「今天 / today」「剩 1 天 / 1d left」「剩 4 天 / 4d left」「已过 N 天 / Nd ago」。
  读不到副本时右上角**不画计数**——先前会显示一个灰色的「0」，让人以为库是空的。
- **小组件类型只有一处**：`WidgetKind.list`，扩展声明和应用 `reloadTimelines(ofKind:)` 用同一个常量。
- **过了零点**：`WidgetTimelinePlan` 第二条按明天算内容，扩展按那一天只读打开副本（`openReadOnly(day:)`）。
  昨天没做完的照样在今天里（Things 也是）。
- **配置面板的文案**：AppIntents 的 `@Parameter` 标题必须是编译期字面量，所以那几句走扩展自己的
  `apps/macos/Widgets/Strings/{en,zh-Hans}.lproj/Localizable.strings`（键就是代码里的英文字面量）；
  小组件正文的文案仍走应用的 `Sources/ErrandCommands/Localization/*.json`（`widget.empty`、`widget.unavailable`、`widget.name`、
  `widget.description`、`widget.day_left`、`widget.days_left`、`widget.days_overdue`，中英文都有）。
- **可用性**：配置式小组件（`AppIntentConfiguration`）和 `containerBackground` 都要 macOS 14，扩展的 `LSMinimumSystemVersion` 是 14.0；
  应用本身仍是 13.0。视图在 13 上退回普通 `background`。

### Mac：应用侧

- `ErrandApplication` 启动时建 `WidgetShareController`（和 `AppBadgeController` 同一个位置、同一种订阅方式），退出时 `stop()`。
  发布失败只记日志（`widget copy failed: …`），不弹窗、不影响应用。
- `CoreTaskStore.openReadOnly(at:today:)`、`writeCopy(to:)`。
- 副本放在**应用真正在用的那个数据目录**下：`WidgetLibrary.forApp(dataDirectory:)`。
  先前用的是扩展那套 `shared()`，于是 `ERRAND_DATA_DIR` 换了库、副本却还往默认的 `~/Library/Application Support/Errand/Widgets` 写
  （试用时真的建出来过一次，里面是空的试用库，用户的库没被复制也没被改；已删掉，并加了测试钉住）。
  `ERRAND_WIDGET_DIR` 仍能单独覆盖。`WidgetShareController` 的 `library` 参数改成必传——
  留着 `= .shared()` 这个默认值，就是留着同一个坑。

### 构建与脚本

- `scripts/build-errand-app.sh`：多编一个产品，组装 `.appex`（Info.plist、资源、`Localizable.strings`、
  扩展自己的 `Metadata.appintents`，见 N42b 一节），
  用 `apps/macos/Widgets/ErrandWidgets.entitlements` 单独签扩展。
  **签名顺序有讲究**：原来的 `codesign --deep` 会把扩展一起重签、抹掉它的权限，所以扩展在 `--deep` 之后单独签，最后再签一次应用把嵌套封印上。
  `WIDGETS=0` 可以整个跳过；`WIDGET_PATH=…` 可以换共享子目录（同时写进两边的 Info.plist `ErrandWidgetPath` 和扩展权限）。
  应用这一侧不加任何权限（它不沙盒化，写自己的目录本来就够）。
- `scripts/widget-spike.sh`：上面那些实测，七步（第 7 步是 chronod 缓存的对照），跑完注销试用插件、删掉临时副本和这次建出来的共享目录。
  第 4 步会签两个探针：一个用扩展的权限，一个额外加 `application-groups`——不加那个权限，组容器当然写不进去，问的就不是同一个问题。
  第 6 步显式把共享目录指到默认路径（沙盒的 home 相对例外只覆盖那一个路径，换临时路径探针就读不到了）。
- `scripts/app-smoke.sh`：加了 `ERRAND_WIDGET_DIR`（试用不往用户真的共享目录里写）和一条断言——启动后共享目录里要有副本。

### 注册过什么、清掉了什么

试用期间用 `pluginkit -a` 登记过 `app.errand.dev.widgets`（真的 Errand 扩展）和 `app.errand.n42spike.widgets`（最小探针），
都用 `pluginkit -r` 注销、`lsregister -u` 注销了临时宿主，临时目录删掉。
探针建出来的容器（`~/Library/Containers/app.errand.n42probe`、`app.errand.n42spike*`、`app.errand.dev.spikeprobe`、`…spikeprogroup`）、
组容器 `~/Library/Group Containers/app.errand.widgets`、试用目录 `~/Library/Application Support/N42SpikeTrial`
和默认的 `~/Library/Application Support/Errand/Widgets` 都已删除。

还有一个容易漏的：**只要启动带扩展的应用包，LaunchServices 就会给扩展建一个空容器**
`~/Library/Containers/app.errand.dev.widgets`——不跑扩展也会建。spike 和 app-smoke 现在都记下「跑之前有没有」，
本来没有的跑完删掉（组容器同理）。收尾核对过：这些目录一个不剩，`pluginkit -m -i app.errand.dev.widgets` 也没有输出。
**试用没有碰过用户的库**：每一次试跑都带 `ERRAND_DATA_DIR` 和 `ERRAND_WIDGET_DIR` 指到临时目录。
N42 期间用户库的 mtime 一直是 10:58；N42b 复看时它变成 13:18，同一时刻 `errand.lock`、`errand.sock`、`errand.log` 一起重建、
条目从 53 变成 54——那是**用户自己开了 Errand**（13:18 我在合并前的空档，没有任何试跑）。
`~/Applications/Errand.app` 没碰，提醒也没往试用库里加。

## 测试

先写测试、看它失败，再实现。

- **Rust `tests/read_only.rs` 8 个**：只读打开看得到写者已提交的数据、打开之后写的也看得到；侧边栏和列表照常查；
  写命令返回 `storage` 且主库与 `-wal` 一个字节都没变；库不存在时不新建；结构对不上时报错而**不是把库移开**；
  更新版本写的库返回 `schema_too_new`；`write_copy` 的副本能被只读打开、且是 `delete` 日志模式；重复发布会换掉旧副本。
  写的时候看着它们失败（`open_read_only` / `write_copy` 不存在）。
- **Swift `ReadOnlyOpenTests` 3 个**：绑定层的只读打开、写命令 `storage`、不新建缺失的库。
- **Swift `ErrandWidgetsTests` 38 个**（N42 的 32 + N42b 的 6 个配置测试，见上面）：
  - `WidgetContentTests` 17：大 Today 八行带所属；小/中四行无所属无计数；今天到期数（今天 + 已过期）；完成未入日志的还在；
    计划行首的星期；今晚徽章、黄星只在非今天列表；项目/领域/标签/Quick Find 列表各自的标题与图标；标签筛选；
    项目行的进度与未完成数；截止日红/灰；清单 0/3；空库是 empty 不是错误；英文标题与截止日；选择的键往返；行数规则（含小尺寸按天分组 3 行）。
  - `WidgetLibraryTests` 11：发布的副本就是小组件读到的、没重新发布前不变；小组件不改副本；没有副本 / 副本读不了都是 unavailable；
    配置选项（内置列表 + 项目 + 领域 + 标签）；没有副本时也有内置列表；共享目录在应用数据目录下（不是容器）；`ERRAND_WIDGET_DIR` 覆盖；
    时间线两条、第二条正好是下一个零点且内容换成新的一天；读不到库时时间线照样跨零点；
    应用把副本放进它真正在用的数据目录（`ERRAND_DATA_DIR` 一换，副本跟着换，不落进用户真的目录）。
  - `WidgetShareTests` 4：启动就发布并要求重画；连续提交合并成一次；`stop()` 之后不再发布；发布失败只报告不抛。
- **回改检验**（改坏 → 对应测试失败 → 改回）：
  - 核心：只读 flag 换成普通 `Connection::open` → 「不新建缺失的库」「不写一个字节」失败；去掉结构比对 → 「结构对不上」「更新的库」失败。
  - Swift：行数限制写死 8、副标题永远显示 → 小/中尺寸两个测试失败；时间线只留一条 → 跨零点测试失败；
    读不到时返回 empty 而不是 unavailable → 两个 unavailable 测试失败。

合并后（N42b）全部重跑一遍，结果如下：

| 检查 | 结果 |
|---|---|
| `cd core && cargo test --no-fail-fast` | 692 通过，0 失败 |
| `cargo clippy --all-targets -- -D warnings`、`cargo fmt --check` | 干净 |
| `scripts/swift-test.sh` 第一轮（合并后） | 1507 个测试，61 跳过，0 失败（ErrandAppTests 661 跑了 177.1 秒） |
| `scripts/swift-test.sh` 第二轮（合并后） | 1507 个测试，61 跳过，0 失败（ErrandAppTests 661 跑了 175.0 秒） |
| `scripts/csharp-binding-smoke.sh` | 55 通过 |
| `scripts/app-smoke.sh` | ok（临时库、临时共享目录，`open -n -g`；新增的「共享目录里要有副本」也过） |
| `scripts/widget-spike.sh` | 七步跑完，见上面「硬骨头」；第 1 步现在也打印两个 bundle 各自的 AppIntents（应用 13 个动作、扩展 1 个配置），第 7 步的对照仍然成立 |

合并后一轮是 10 个测试 bundle 共 **1507 个测试**（`ErrandAppTests` 661、`ErrandListTests` 425、`ErrandPlatformTests` 124、
`ErrandCoreStoreTests` 82、`ErrandSidebarTests` 65、`ErrandCommandsTests` 45、`ErrandIntentsTests` 41（N41）、
`ErrandWidgetsTests` 38、`ErrandQuickFindTests` 21、`ErrandCoreTests` 5）。

**跳过的 61 个**全是要环境变量才出图的截图探针（`*ShotProbe` / `JumpStartScreenshot`，含 N42 的 `WidgetShotProbe`
和 N41 的 `AppIntentsShotProbe`）。小组件自己的 38 个测试两轮都真的跑了
（`WidgetContentTests` 17 + `WidgetLibraryTests` 11 + `WidgetShareTests` 4 + `WidgetConfigurationTests` 6），没有跳过。

**那 12 个「要醒着的屏幕」的显示测试**（`CardLayoutTests` 5、`ChecklistInteractionTests` 3、`GetInfoTests` 1、
`NewTaskUserPathTests` 1、`PopoverAnchorTests` 1、`QuickEntryLayoutTests` 1）：早先几轮屏幕锁着，它们被跳过（那时是 68 跳过）；
合并后这两轮屏幕醒着，它们真的跑了，**两轮都过**（N41 新加的显示测试也一样）。

中间有一轮 `CardLayoutTests.testExpandCollapseAndExpandAgainKeepCellsTheSizeOfTheirRows` 失败过一次
（收起后单元格 315 而不是 28，那次这个测试跑了 4.2 秒），当时我在同一台机器上并发跑构建和 spike。
单独重跑 `CardLayoutTests` 5 个全过（同一个测试 0.87 秒），随后不并发跑任何东西的两轮全量也全过。
这些测试直接建 `MainWindowController`，不经过 `ErrandApplication`，小组件的改动碰不到它们；
判断是负载下收起动画没跑完的既有抖动，不是这次改出来的。**记在这里，不当作没发生过。**

## N42b：把 main（N41 快捷指令 / Siri）合进来

main 到了 `535a6d1`。合并提交 `41a8e19`，冲突四处，都是两边各自新增，**双方都留**。
干完这些之后 main 又往前走了一个 `f9e5a4e`（N41/N37 重拍的截图，16 个 png，没有源码），
也一并合了进来（`b15570a`）——纯图片，下面所有检查跑的是同一份代码。

| 文件 | 怎么合的 |
|---|---|
| `apps/macos/Package.swift` | `ErrandApp` 和 `ErrandAppTests` 的依赖里 `ErrandIntents`（N41）和 `ErrandWidgets`（N42）都在；两边新增的目标各自保留 |
| `Localization/en.json`、`zh-Hans.json` | 两边都是往末尾追加：先 N41 的 `intent.*` 与 `menu.row.ask_siri`，再 N42 的 `widget.*`。合完两份各 **828 个键，键集合与顺序完全一致** |
| `docs/things-reference/README.md` | Shortcuts actions and Siri（N41）与 Widgets（N42）两节都留，N41 在前 |

`ErrandApplication.swift` 两边都改了但自动合上了，逐行核对过顺序：
启动时先建 `WidgetShareController`（发布副本）再 `installIntentRuntime`；退出时先 `widgetShare.stop()`，
再清 `ErrandIntentRuntime.shared`，最后关库——小组件发布和动作运行时都不会用到已关的库。

### 构建脚本：两段都在，顺序也对

`scripts/build-errand-app.sh` 自动合并没冲突，确认过：

1. 拷资源 bundle → **N41 的 `build-appintents-metadata.sh "$APP" "$CONFIG"`**（写主应用的 `Metadata.appintents` 与 `intent.*` 文案表）
   → 写应用 Info.plist（含 N42 的 `ErrandWidgetPath`）；
2. N42 的扩展组装（二进制、资源、`Widgets/Strings`、Info.plist、权限）→ **N42b 新加的扩展元数据**；
3. 签名顺序不变：`--deep` 应用 → 单独签扩展（带权限）→ 再签应用（带 designated requirement）。
   两份元数据都在签名之前写好，所以嵌套封印是完整的（`codesign --verify --strict --deep` 过）。

### metadata 各归各（实测）

| | 主应用 `Errand.app` | 扩展 `ErrandWidgets.appex` |
|---|---|---|
| `Metadata.appintents` | 13 个动作、2 个实体、6 个快捷指令（N41） | 1 个 `ErrandWidgetConfiguration`、2 个实体（列表/标签）、1 个枚举（＋ 按钮） |
| `Localizable.strings` | `intent.*` 109 条，脚本生成 | N42 配置面板那 9 条，来自 `Widgets/Strings`，**没被覆盖** |
| 二进制 | — | 跑元数据前后 sha256 一模一样，`otool -h` 仍是 MH_EXECUTE，签名仍是 ad-hoc + 沙盒权限 |

**扩展本来缺自己那份元数据**：对照 `/Applications/浮引.app` 和系统的 Reminders 小组件，
可配置的小组件在 appex 里都带一份 `Contents/Resources/Metadata.appintents`。
所以给 `build-appintents-metadata.sh` 加了两个可选参数（模块、部署目标），
换了模块就只写那个 bundle 的元数据、不写 `intent.*` 文案表（否则会把扩展的文案盖掉）；
`build-errand-app.sh` 在扩展组装里调它：`… "$APPEX" "$CONFIG" ErrandWidgets 14.0`。
N41 原来的两参数调用行为一个字没变。

### 元数据处理器顺手挖出一个真 bug

`appintentsmetadataprocessor` 对 `ErrandWidgets` 报警告：
`WidgetConfigurationIntent` 的 `@Parameter` **必须是可选类型**。不改成可选不只是警告——
系统没设过的参数读出来直接 trap：

```
AppIntents/IntentParameter.swift:125: Fatal error: Non-optional value can not be nil
```

这正是「刚拖到桌面上、还没进过配置面板」的小组件。`list`、`tag` 改成 `WidgetListEntity?` / `WidgetTagEntity?`，
没选过就画今天、不筛标签（`plus` 是带编译期默认值的枚举，读出来永远是 `.inbox`，不受影响）。
新增 `WidgetConfigurationTests` 6 个测试：参数类型是可选、空白配置落到今天、选中的列表与标签变成选择键、
`noFilter` 就是不筛、认不出的列表键退回今天、＋ 的三选一映射。
**先红后绿**：改之前那个「空白配置」测试让 xctest 直接 signal 5 挂掉，反射那个测试也失败；改完全过。

### main 上顺带发现的一件事（没动）

main 里跟踪了两个 SwiftPM 的缓存文件：`.build/.buildSystem_debug`、`.build/CACHEDIR.TAG`（N41 那次提交带进去的）。
它们该被忽略而不是入库。这不是 N42 的文件，我没删，留给协调者定。

## 截图

`docs/things-reference/errand-widget-*-<light,dark>.png`，14 张，2x，在和 Errand.app 一样的外观宿主里画（`AppLookHost`，N24）：

| 文件 | 内容 |
|---|---|
| `errand-widget-large-*` | 今天，8 行带所属，右上角 1/8，今晚的月亮，右下角蓝色 ＋（对照 Things 的 Mac 大尺寸） |
| `errand-widget-large-zh-*` | 同上，中文数据和中文文案 |
| `errand-widget-medium-*` | 领域 Family，4 行，两个项目行是进度饼，右边「4d left」「1d left」 |
| `errand-widget-small-*` | 标签 Errands，4 行单行标题 |
| `errand-widget-upcoming-small-*` | 计划，3 行，行首星期，标题两行 |
| `errand-widget-empty-*` | 空库 |
| `errand-widget-unavailable-*` | 还没有副本 |

重拍：`ERRAND_WIDGET_SHOTS=<目录> swift test --filter WidgetShotProbe`。
小组件是 SwiftUI，探针用 `NSHostingView` 离屏画，圆角底是系统给的、探针自己补上；不上屏、不抢前台。

## 留给以后

- **Developer ID 签一次、装进 `/Applications`、由人把小组件拖到桌面上看一眼**：这是唯一还没验证的一环（见「硬骨头 ③」和上面那张清单）。
- 可交互（在小组件里直接勾掉）：要把应用的命令通道搬进扩展够得着的地方。
- ＋ 直接新建：需要一个「建空白任务」的入口（`errand://add` 现在要求非空标题），或者一个 AppIntent。
- 超大尺寸（Things 在 iPad 上的 Up Next 分栏、双栏项目列表）、进度环、锁屏小组件。
- 上 App Store 的话要把应用也沙盒化，那时数据共享应该换回 app group（`temporary-exception` 会被拒）。
- 和 N41 的合并**已经做完**（N42b，见上面那一节）：冲突四处都是双方新增，全部保留；
  `build-errand-app.sh` 里 N41 的元数据步骤和 N42 的扩展组装并存，两份 `Metadata.appintents` 各在各的 bundle 里。