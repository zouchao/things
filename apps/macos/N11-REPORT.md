# N11（macOS 端）：视图读取改写，界面不变

这次只改核心（`core/errand-core/src/views.rs`、`organize.rs`），详细说明、前后计时、等价测试见 `core/N11-REPORT.md`。
Swift、C# 一行没改，FFI 接口没变，契约样例没变。

## 测试

```
$ scripts/swift-test.sh   第 1 次：356 tests, 40 skipped, 0 failures
$ scripts/swift-test.sh   第 2 次：356 tests, 40 skipped, 0 failures
$ scripts/csharp-binding-smoke.sh   Total tests: 44, Passed: 44
$ scripts/app-smoke.sh              app smoke: ok
```

40 个跳过 = 33 个截图探针（没设环境变量，平时就跳过）+ 7 个要亮屏、未锁屏才跑的显示测试（这台机器当时锁屏）：
`CardLayoutTests` 的 5 个（testACardWithTagsIsAsTallAsItsRowAndShowsThePills、testAnExpandedCardIsExactlyAsTallAsItsRow、
testExpandCollapseAndExpandAgainKeepCellsTheSizeOfTheirRows、testTheCardsTitleNotesAndChecklistAreInsideTheVisibleRow、
testWhileEditingTagsInTheCardTheCellStaysAsTallAsItsRow）、`NewTaskUserPathTests.testNewTasksEndedBySidebarClickOrReturnKeepTheirCellsFullHeight`、
`PopoverAnchorTests.testOnScreenTheDatePanelTouchesTheSelectedRow`。和这次的改动无关（都不读视图以外的东西），N10 时是亮屏所以 33 个。

## Things 3 的对照

不改界面，查的是口径：Using Tags（article 2803581，curl 取）说列表上的标签被里面的项继承、不画在行上、筛选和搜索时算进去。
标签页、筛选条的新 SQL 按这个口径写（自己的、所在项目的、所在领域的标签），等价测试验证和原来一样。没有给参考图（这次没有新的参考图要拷）。

## 截图

用现有的探针，在 N11 的核心上重新截（锁屏，探针离屏绘制，窗口没提到前面）：

| 内容 | 文件 | 走的新路径 |
|---|---|---|
| 所有项目 | `docs/things-reference/errand-n11-allprojects-list-light.png` / `-dark.png` | 项目候选 SQL + 项目进度 GROUP BY |
| 随时（分组、项目进度饼） | `errand-n11-allprojects-anytime-light.png` / `-dark.png` | 随时候选 SQL、整表补数据、侧边栏瘦行 |
| 随时按标签筛选 | `errand-n11-tagbar-filtered-light.png` / `-dark.png` | 批量补标签、筛选条 |

重新生成：`ERRAND_ALLPROJECTS_SHOTS=<目录> ERRAND_TAGBAR_SHOTS=<目录> swift test --filter "AllProjectsShotProbe|TagBarShotProbe"`，
再把 `errand-allprojects-*`、`errand-tagbar-filtered-*` 改名成 `errand-n11-*`。截图只说明界面在新核心上照常显示；
旧的同名图是改名前（Daybook）截的，界面后来改过，不能逐像素比。视图数据和原来一样由核心的等价测试保证。
