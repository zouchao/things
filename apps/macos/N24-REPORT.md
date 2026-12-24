# N24 报告：侧边栏上下的白边

分支 `w-n24`，从 main `01c1678` 开出。提交范围 `01c1678..` 本报告的提交，没有推送，也没有合进 main。

两条白边都没有了，侧边栏从上到下是一个底色，浅色、深色都是。`scripts/swift-test.sh` 连跑两次全绿。

| 提交 | 内容 |
|---|---|
| `3c98f3e` | 修复和测试 |
| `6142b69` | 截图、用户截图、`docs/ui-design.md` §3、`docs/things-reference/README.md` |
| 本报告 | `apps/macos/N24-REPORT.md` |

## 原因

N22 把上下边距设在滚动视图上（`scroll.contentInsets`）。在 Errand.app 里，这会把里面的列表区域缩小：上面少 10pt，下面少 8pt。侧边栏的底色只画在缩小后的区域里，空出来的两条露出滚动视图自己的底：浅色是白，深色是 `#1E1E1E`。

**N22 的测试和截图为什么没发现**：系统按程序标的 SDK 版本决定界面的样子。Errand.app 标的是 13，`swift test` 的宿主标的是 27.2。把同一个 app 改标成 27.2，白边就消失了。只有放在系统侧边栏（`NSSplitViewItem(sidebarWithViewController:)`）里、又标成 13 时才会这样。

**同一个原因还有一处 N22 的错**：收件箱在 Errand.app 里离红绿灯是 35pt，不是 47pt。N22 的 47pt 是在 `swift test` 里量的，那里标题栏那一块高一些。用户截图里量到的也是 35.5pt。

## Things 怎么做

- `list-inbox.jpg`、`all-projects-mac.jpg`、`sidebar-project-mac.png`、`someday-dashed-mac-dark.png`：整个侧边栏连同标题栏、底栏是一个底色，最多在底栏上面有一条细线。
- 滚动：`today-grouped-mac.png` 里最下面一行直接在边上切掉，没有空带。侧边栏滚到红绿灯下面是什么样，参考图、官网视频和发布说明里都没找到。

## 做了什么

- 底色只由侧边栏最外层画一次，列表和滚动视图都透明。
- 边距改设在 clip view 上，列表区域不再缩小。行滑到标题栏下沿和底栏上沿才切掉；滚到底时最后一行离底栏 8pt。没有让行从红绿灯后面穿过。
- 上边距按红绿灯的实际位置算，收件箱在两种外观里都是 47pt。**所以用户会看到收件箱比现在低 12pt。** 全屏时没有红绿灯，上边距是 10pt。

## 测试

`SidebarBandsTests`：逐行取侧边栏左边的像素，和底栏的颜色比；另外查滚动、短列表不动、回到顶部、出全屏。

新的 `AppLookHost` 把测试宿主复制一份，标成和 Errand 一样的 SDK，再跑这些测试和 N22 的 47pt 测试。在 main 的代码上，只有这一遍会失败，报出 y 28–38 和底栏上面两条白边，以及 35pt。

「回到顶部」和「出全屏」两条是实现之后补的，靠 revert-check 确认有效。

revert-check 改坏 11 处，10 处有测试失败：滚动视图自己画底色、边距设回滚动视图、两者一起、表格画白底、上边距固定 10pt、去掉下边距、不保持在顶部、出全屏不重算、最外层底色不对、clip view 自动调整边距。剩下一处没有测试失败：去掉 `scroll.automaticallyAdjustsContentInsets = false`。这一行现在看不出作用，留着是保险。

## 跑了什么

- `cargo test --no-fail-fast`：通过 548，失败 0，忽略 4。clippy、fmt 干净。
- `scripts/swift-test.sh` 两次，屏幕都亮着、没锁：每次通过 1068，跳过 44，失败 0。跳过的都是截图用的，需要亮屏的显示测试没有跳过。
- `scripts/csharp-binding-smoke.sh`：47 个通过。`scripts/app-smoke.sh`：`app smoke: ok`。
- 打包好的 Errand.app 用临时资料库在后台开过，浅色截屏量过：没有白边，收件箱 47.5pt。深色在 app 里渲染成图检查过。

## 截图

`docs/things-reference/errand-sidebar-bands-{1-top,2-middle,3-end}-{light,dark}.png`：最上面、滚到中间、滚到底。生成方法：`ERRAND_SIDEBARBANDS_SHOTS=<目录> swift test --filter SidebarBandsShotProbe`。用户截图是 `n24-user-sidebar-bands.png`。

## 没做的、要说明的

- 截图里的窗口都不在前台。前台的样子没有拍，因为规则不让把窗口带到前面；底色是固定颜色，不随前后台变。
- 没有真的进过全屏，只测了出全屏的通知。
- 这台机器现在的屏幕是 1x，2x 没有拍。1x 截屏里看不到底栏上面的细线，改之前也看不到；用户的 2x 截图里有。我没有动它。
- **别的界面也可能有同样的差别**：以前在 `swift test` 里拍的截图、量的尺寸，不一定是 Errand.app 里的样子。建议以后量界面时用 `AppLookHost`，或直接看打包好的 app。
