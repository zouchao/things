# 集成接入文档

集成把外部的东西带进 Errand：日历事件、Jira 工单、Teams 会议，或者让外部程序往收件箱里加待办。
它们都在 **设置 › 集成** 里：左栏一行一个集成，右边是它的配置页。

> **当前状态**：四个集成都是随应用一起编译的（内置）。**应用还不能加载外部开发的集成**，
> 「＋ › 外部集成…」只会带你到这份文档。现在就能用的外部接入面是命令行和链接，见
> [现在就能用的外部接入面](#现在就能用的外部接入面)。

## 集成模型

一个集成就是一个描述符。协议是 `IntegrationPlugin`，登记时用它的实现 `IntegrationDescriptor`
（都在 `apps/macos/Sources/ErrandApp/IntegrationPlugin.swift`）。

| 字段 | 含义 |
|---|---|
| `id` | 稳定的标识。面板成员名单按它存，改了就等于换了一个集成 |
| `nameKey` | 显示名的文案键，`zh-Hans.json` 和 `en.json` 都要有 |
| `symbolName` | 左栏图标，SF Symbol 名 |
| `badge` | `.builtIn`（内置）或 `.plugin`（插件） |
| `platforms` | 支持的平台：`.macOS`、`.windows` |
| `isEnabled` | 现在开着没有。读的是服务自己存的那一份，不另存一份 |
| `setEnabled(_:)` | 开或关。左栏的 switch 只调它，从面板移除时也用它关。返回时 `isEnabled` 就要是新值：移除后发现还开着，就当没关掉，留在面板里 |
| `makePane()` | 右边的配置页 |
| `guideSections` | 使用教程的节（`UsageGuide.Section.id`）。空就是没有教程，配置页上不出现按钮 |

内置集成的描述符在 `SettingsWindow.swift` 的 `integrationDescriptors()` 里登记：

```swift
IntegrationDescriptor(id: "jira", nameKey: "settings.tab.jira", symbolName: "checklist",
                      platforms: [.macOS, .windows], guideSections: ["jira"],
                      enabled: { jira.isEnabled },
                      setEnabled: { on in jira.setEnabled(on); refreshJira() },
                      pane: { jiraPane() })
```

描述符只包一层，取数、缓存、刷新都在服务里（例如 `JiraService`）。

### 徽章：内置和插件

- **内置**：代码在这个仓库里，随应用发布。
- **插件**：外部开发的集成。徽章已经留好，现在还没有任何集成会显示它。

### 每种只有一个

同一个集成在面板里最多一份，不能加两个 Jira。＋ 菜单只列还没加的；移除之后可以再加回来，
配置和凭证留着。**移除就是关闭**：先把它关掉，再从面板里拿掉。加回来时它是关着的，要用再打开 switch。

### 启用态

启用态由左栏的 switch 控制（从面板移除也会关掉它），立即生效，不用点「保存」。**关闭**的意思是：

1. **停止同步**：不发网络请求，也不读系统日历；正在跑的那一次取消，结果作废。
2. **隐藏页面**：快速查找里不再出现它的页面；正停在那一页的窗口切到收件箱；今天和计划里也不再有它的内容。
3. **配置留着**：账号、凭证、勾选的日历都不动，重新打开就接着用。

拨 switch 不会弹登录（Apple 日历第一次打开时，系统会问一次日历权限）。要登录的集成在配置页里放一个登录按钮，只有点它才开浏览器。

「外部添加」没有同步和页面，关掉它就是拒绝命令行和链接的写操作。

### 平台

当前平台不在 `platforms` 里的集成，既不进目录，也加不进面板。例如 Apple 日历只支持 `.macOS`。

### 配置和凭证

- 普通配置（站点、邮箱、JQL、客户端 ID）存在本机偏好里，在配置页改了要点「保存」才写。
- **凭证（API token、OAuth 令牌）只进系统钥匙串**，走 `SecretStore`。不写进偏好、数据库、日志或错误信息。
- 外部数据只读，只放在内存里，不写进 Errand 的数据库，也不参与同步。

## 现在就能用的外部接入面

不用写集成，任何程序都能通过这两条路和 Errand 打交道。完整的语法在应用里：
**设置 › 集成 › 外部添加 › 使用教程**。

### 链接 `errand://`

```text
errand://add?title=Buy%20milk&when=tomorrow
errand://show?view=today
```

中文、空格和 `&` 这类字符要做百分号编码。

### 命令行 `errand`

```sh
errand add "Buy milk" --when tomorrow
errand show today
errand copy json today
```

命令行要连上正在运行的 Errand。加 `--json` 时输出一行 JSON，适合脚本读。

### 安全

添加受 **外部添加** 这个 switch 控制：关着时，链接和命令行的写操作（添加、领域改名和删除、
排序、转换成项目）都被拒绝，什么也不写。`show` 这类只读操作不受影响。

语法的来源是 `core/errand-core/src/quick_entry.rs`（链接）和 `core/errand-cli/src/args.rs`（命令行）；
应用里的教程有测试逐条和它们核对。

## 规划中：加载外部集成

> 这一节全部是**规划中**的内容，还没有实现，也不是承诺的接口，请不要按它发布东西。

打算这样做：

- 外部集成是一个独立的包，带一份清单，字段和上面的描述符对应（`id`、名字、图标、平台、教程）。
- 用户在「＋ › 外部集成…」里主动选择才加载；加进来的显示「插件」徽章。
- 上面的规矩同样适用：每种一个、关闭就停同步并隐藏页面、凭证只进钥匙串、外部数据只读。

还没定的：包的格式和签名、运行在哪个进程、能用哪些接口、版本怎么兼容。

在那之前，想加一个集成有两条路：用上面的命令行或链接；或者在这个仓库里按描述符加一个内置集成，然后提 PR。
