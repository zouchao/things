# Errand

一款复刻 [Things 3](https://culturedcode.com/things/) 交互模型的桌面任务管理应用，macOS 优先，同一套代码兼容 Windows。

> **旧名字 Daybook。** 这个项目原来的工作代号是 Daybook，N1 起正式定名 Errand（中文界面也叫 Errand，不翻译）。
> 改名后：
> - 应用是 `Errand.app`，bundle ID `app.errand.dev`（原来是 `app.daybook.dev`）；
> - 数据在 `~/Library/Application Support/Errand/errand.sqlite`，可以用 `ERRAND_DATA_DIR` 改到别处（原来是 `DAYBOOK_DATA_DIR`）；
> - URL scheme 是 `errand://`，命令行工具叫 `errand`。
>
> 第一次启动新版本时，如果只有旧的 `Application Support/Daybook/`，应用会把它整个搬到 `Errand/`，库文件改成 `errand.*` 的名字，
> 再把 `app.daybook.dev` 的偏好（窗口位置、设置、快速添加快捷键……）复制一次。两个目录都在时用 `Errand/`，`Daybook/` 原样留着。
> 迁移不删除任何文件；设置了 `ERRAND_DATA_DIR` 时不迁移。已经预约的提醒属于旧应用，新应用会从资料库重新预约，系统会重新询问一次通知权限。
> 旧的 `daybook://` 链接（比如备注里存的）照样能打开，应用只生成 `errand://`。
> 默认标签「Errand / 跑腿」是 Things 自带的五个标签之一，和应用名无关。

## 与 Things 3 的关系

本项目**有意复刻** Cultured Code 出品的 Things 3 的产品设计：

- 任务模型：开始日期与截止日期分开、今天 / 今晚 / 计划 / 随时 / 某天 / 日志等视图；
- 组织方式：领域、项目、分组标题、清单；
- 交互：Jump Start、快速查找与 Type Travel、快速添加、拖拽改期；
- 键盘快捷键：尽量与 Things 3 Mac 版保持一致，方便 Things 用户迁移。

本项目与 Cultured Code **没有任何关联**，未获其授权或认可。"Things" 和 "Things 3" 是 Cultured Code GmbH & Co. KG 的商标，这里提到它们只是为了说明参考来源。

为尊重原作者的权利，本项目**不会**：

- 使用 "Things" 作为产品名、仓库名或应用图标上的文字；
- 使用 Things 的应用图标、插图、截图、音效或其他美术素材；
- 照搬 Things 的官网文案、帮助文档或应用内文字；
- 使用或反编译 Things 的任何代码。

所有图标、配色和文案都是本项目自己绘制和撰写的。如果你是 Things 的用户并且喜欢它，请继续购买和支持正版。

## 目前进度

只有设计文档和一个可交互的 HTML 原型，还没有开始写应用代码。

| 文件 | 内容 |
|---|---|
| [docs/requirements.md](docs/requirements.md) | 核心概念、范围、需求与验收标准、里程碑 |
| [docs/design.md](docs/design.md) | 技术方案：Rust 共享核心 + 原生界面（macOS：SwiftUI + AppKit；Windows：WinUI 3）+ SQLite，数据模型、重复规则、提醒、集成 |
| [docs/ui-design.md](docs/ui-design.md) | 视觉规范、组件、交互、快捷键对照表 |
| [docs/integrations.md](docs/integrations.md) | 集成接入文档：集成模型、启用规则、`errand://` 链接与 `errand` 命令行、外部集成的规划 |
| [docs/prototype.html](docs/prototype.html) | 可交互原型，用浏览器直接打开即可 |

## 原型怎么用

用浏览器打开 `docs/prototype.html`。右上角可以切换 macOS / Windows 外观和浅色 / 深色主题，按 `?` 查看全部快捷键。原型的数据只存在页面内存里，刷新后会恢复成示例数据。

## 快捷指令与 Siri（Shortcuts，N41 / N43）

Things 的 13 个动作 Errand 都有（`apps/macos/Sources/ErrandIntents`，AppIntents 直接在主程序里，不用扩展），
动作名、参数名和 Siri 短语都有中英文两套。细节见 [apps/macos/N41-REPORT.md](apps/macos/N41-REPORT.md)
（动作、两种自定义类型、Siri 短语、不显示窗口的后台启动）和
[apps/macos/N43-REPORT.md](apps/macos/N43-REPORT.md)（N41 留下的四个缺口）。

**N43 补上的**：

- **Delete Items 的「立即删除」真的删了**：核心新命令 `todo.delete_forever`，删这几项和它们的子树，领域忽略；
  **撤销一步，和「清空垃圾箱」完全一样**（Things 和 Errand 的文案都说「不能撤销」，那是给用户的安全提示，不是撤销栈的实况）。
- **Duplicate Items 认分组标题**：副本插在原标题正下方，带走它下面未关闭的项；一批混合项仍是一步撤销。
- **Find Items 补齐排序和筛选**：八种排序（一律升序，没有值的排最后）、All Matching Tags（含从项目 / 领域继承的标签）、
  今晚（＝今天晚上）、ID、创建 / 修改 / 完成 / 提醒的日期区间（成对的「起 / 止」两个日期）；上限仍是 500。
  **不指定排序时，顺序是资料库的手动顺序**（分组标题跟在所属项目后面，领域排最后）——和 N41 的「各列表取并集」顺序不同。
- **Edit Items 能改「完成时间」「创建时间」**：设完成时间同时写日志分组用的那一天，所以这一项会**挪到那一天的日志分组**；
  只接已经关闭的项，未完成的报错且数据不动。
- 三个新命令（彻底删除、设置完成时间、设置创建时间）**在快捷键帮助面板里读得出来，但没有菜单项、也没有键位**——
  Things 自己的 Mac 快捷键全表里也没有它们，入口就是快捷指令。
  截图：`docs/things-reference/errand-shortcut-help-{zh,en}-{light,dark}.png`。

**仍然和 Things 不一样**：标题为空仍然报错（资料没写 Things 会建出什么，Errand 的核心不存空白任务）；
分组标题和领域改不了这两个时间（库里没有这两个字段）；Start Date / Deadline 仍是「等于某一天」，不是区间；
Show Items 传多项只定位到第一项（Errand 没有混在一起的临时列表）。
**界面上的搜索（快速查找、继续搜索）一行没改**，Find Items 是另一条只读查询。

## 桌面小组件（Widgets，N42）

**Things 有什么**（支持文章 [2803567](https://culturedcode.com/things/support/articles/2803567/)、[5015936](https://culturedcode.com/things/support/articles/5015936/)，2026-12-28 取）：
不是「今天一个小组件、计划一个小组件」，而是**一个可配置的列表小组件**——每一块都能单独选内容：内置列表（今天、计划…）、
自己的项目或领域、Quick Find 列表（有截止日期、所有项目），或者一个标签；还能再叠一个标签筛选。
Mac 上是小、中、大三种尺寸（`docs/things-reference/things-widgets-mac-desktop.jpg`）：小 4 行、中 4 行、大 8 行；
只有大尺寸显示所属项目/领域、右上角的「今天到期数 + 总数」和右下角的蓝色 ＋。每块还能单独设 ＋ 按钮（藏起来 / 收件箱 / 当前列表）、
外观和「能不能直接勾掉」。锁屏小组件（列表、进度环、新建）只有 iOS/iPadOS 有；日历事件不在小组件里；小组件的数据要主应用跑过才更新。

**Errand 做了什么**：

- `apps/macos/Sources/ErrandWidgets`：选择（列表 + 标签筛选）、内容（行数、副标题、计数、徽章、截止日）、
  时间线（现在 + 下一个零点）、SwiftUI 视图、AppIntents 配置面板；图标和配色用的是应用同一套 Things 官方符号与颜色 token。
- `apps/macos/Sources/ErrandWidgetExtension`：`@main WidgetBundle`。`scripts/build-errand-app.sh` 把它组装成
  `Errand.app/Contents/PlugIns/ErrandWidgets.appex`（`NSExtension` = `com.apple.widgetkit-extension`，沙盒化，ad-hoc 签名，要 macOS 14）。
- 数据：应用每次提交后把库用 `VACUUM INTO` 完整复制一份到 `~/Library/Application Support/Errand/Widgets/errand.sqlite`，
  再 `WidgetCenter.reloadTimelines`；扩展用核心的只读打开（`Core::open_read_only`）读那份副本，不写一个字节。
- 点开小组件或某一行 = `errand://show?…`，在应用里定位到那个列表或那一项。
- 截图：`docs/things-reference/errand-widget-{small,medium,large,upcoming-small,empty,unavailable,large-zh}-{light,dark}.png`
  （`ERRAND_WIDGET_SHOTS=<目录> swift test --filter WidgetShotProbe`）。

**还差什么 / 被什么挡住**（细节和实测证据在 [apps/macos/N42-REPORT.md](apps/macos/N42-REPORT.md)）：

- **系统会不会真的加载它，没有验证过**。PlugInKit 收下了这个扩展，应用跑起来后 chronod 也「Added extensions / Reload requested」，
  但紧接着 `purging instead because we shouldn't cache it … isApple? false`，它在 chronod 的描述符缓存里**一条都没有**；
  本机 9 个 Developer ID 签名、装在 `/Applications` 的第三方小组件（Citrix、Office、Teams、Edge、微信读书、浮引）每个都有。
  签名（ad-hoc）和宿主位置（临时目录）这两个变量分不开——试用只能装在临时目录。要让系统真的把小组件画出来还得打开小组件画廊，
  那会接管屏幕，本任务不做。`scripts/widget-spike.sh` 七步把能测的都测了并打印证据（含这个对照）。
- **app group 这条路在本机走不通**：不沙盒化的应用往 `~/Library/Group Containers/<组>` 里写会被系统拒（EPERM）。
  所以走的是「应用数据目录下的副本 + 扩展的 home 相对只读例外」。这类例外 App Store 不接受，Developer ID 分发可以（发布计划 D1 就是 Developer ID）。
- **小组件里不能直接勾掉任务**（Things 可以）：扩展沙盒化，写不了应用的库。现在点一下是打开应用定位到那一项，
  相当于 Things 把「交互」关掉时的行为。要做成可交互，得把应用的命令通道也搬进扩展够得着的地方。
- 超大尺寸（`.systemExtraLarge`，Things 在 iPad 上的 Up Next / 双栏列表）、进度环、锁屏小组件都没做。

## 特殊列表与多标签筛选（N44）

**Things 有什么**（支持文章 [9596775](https://culturedcode.com/things/support/articles/9596775/)、[2803581](https://culturedcode.com/things/support/articles/2803581/)、[2785159](https://culturedcode.com/things/support/articles/2785159/)，2026-12-28 用 curl 取）：

- 快捷指令的 **Show Items** 传一项时「shown inside its parent list」，传多项时「shown together in a **special list**」。
  整站 282 页和 Mac 发布说明里，这一句就是全部——没有图、没有名字、没说能不能编辑。
- 列表顶部的筛选条可以**选几个标签**：「hold down ⌘ Cmd as you click more tags – you will then see any items in the list
  that contain **all** the tags you've selected」。是**交集**，不是并集；「全部」清空，⌃Esc 也退出筛选。

**Errand 做了什么**：

- 核心：`ListQuery.tags`（原来是单个 `tag`）按交集筛，每个标签照旧算上它的子标签、继承的标签也算；
  `PageKey::Items(ids)` 是「成员就是这几项」的一页，按给定顺序，不重排。继续搜索的结果页同样支持多个标签。
- 筛选条：选中的都是实心胶囊；普通点按只按这一个（和以前一样），⌘-点按加选 / 取消这一个；
  窄窗口里选中的那几个都留在条上，··· 菜单里按住 ⌘ 的那一项是加选。
- 特殊列表：`ViewID.items`，标题「显示的项 / Shown Items」，只读（不能新建、不能手动排序），
  和标签页一样有标签筛选条和 ··· › 共享。`errand://show?ids=a,b` 打开它；单个 `id` 照旧定位到那一项所在的列表。
  它是临时的：重启后窗口回到「今天」。
- 截图：`docs/things-reference/errand-speciallist-{1-mixed,2-filtered,3-empty}-{light,dark}.png`、
  `errand-multitag-{1-one,2-two,3-overflow,4-menu}-{light,dark}.png`
  （`ERRAND_N44_SHOTS=<目录> scripts/swift-test.sh --filter SpecialListShotProbe`）。

**哪些是 Errand 自己定的**（Things 没有资料，细节见 [apps/macos/N44-REPORT.md](apps/macos/N44-REPORT.md)）：
 special list 的名字、没有标题图标、只读、按给定顺序、分组标题和领域不显示（Errand 里它们不是行）、
 删掉的标签退出筛选、··· 菜单里 ⌘ 的那一项。

## 日历事件（Calendar Events，N45）

和 Things 一样，把 Apple「日历」里的事件**只读**地摆在待办旁边：

- **今天**最上面一整块浅灰底，**计划**里每一天的标题下面，**明天**和某一天的页同今天。今晚不单独显示事件（它是今天最下面的一段）。
- 行里是日历颜色的开始时间（全天和跨天的后面几天是一根小竖条）加灰色标题；点一下打开 Apple「日历」里的那一天。
- **设置 › 日历事件**：一个总开关，下面按账户列出日历、逐个勾选。默认关；第一次打开时系统问一次日历权限，之后不再问。
  被拒或受限就在这一页说明，并给一个用户自己点的「打开系统设置」——应用从不自己打开它，也不反复弹权限框。
- 事件**不入库、不同步、不算数**：不进侧边栏的数字、不进图标角标、不进小组件，也不能选中、拖动、⌘A、复制、打印。
- 过了零点自动换到新的一天；在「日历」里改了东西，列表跟着刷新（`EKEventStoreChanged`）。

实现：`apps/macos/Sources/ErrandStore/CalendarEvents.swift`（值类型与契约）、`ErrandPlatform/SystemCalendarStore.swift`
（EKEventStore，macOS 14+ 用 `requestFullAccessToEvents`）、`ErrandApp/CalendarService.swift`（权限、缓存、按天给事件）、
`ErrandList/CalendarRows.swift` 与 `CalendarEventView.swift`（摆行和画行）。**Rust 核心不碰系统日历**，表和 FFI 都没动。

细节、和 Things 的异同、实测证据在 [apps/macos/N45-REPORT.md](apps/macos/N45-REPORT.md)。
