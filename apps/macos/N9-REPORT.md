# N9 报告：继续搜索真的能找到清单项、备注和日志，照 Things

分支 `w-n9`，从 main `340c0e9` 开出。提交范围 `340c0e9..` 本报告的提交，没有推送，也没有合进 main。

| 提交 | 内容 |
|---|---|
| `008eee6` | **用户遇到的问题**：在「继续搜索」上回车，结果页刚打开就被关掉。Mac 端到端测试；核心清单索引的回归测试；Things 参照图 |
| `4451a0f` | 结果页照 Things：可以改的查找框（改了就重查）、↑↓ / 回车 / Esc，打开正文命中的任务时展开它的卡片 |
| `833841f` | README 的 Things 对照，`ContinueSearchShotProbe` 和 `errand-continuesearch-*.png` |
| 本报告 | `apps/macos/N9-REPORT.md` |

## Things 怎么做（文章 2803584，2026-12-23 用 curl 取）

- 原文：「Initially, Quick Find only looks at the names of to-dos, projects, areas, as well as tags」；「To include your notes, checklists, and completed items from the Logbook in the search scope, hit **Continue Search** at the bottom of the Quick Find popover」。
- Mac 演示视频 `mac-quickfind-continuesearch.mp4`（我抽了帧，拷进了 `docs/things-reference/`，只自用）：
  - 输入「resume」，没有标题命中，弹窗里只有查找框和一行高亮的「Continue Search」。
  - 回车以后是 **Search** 页：大标题「🔍 Search」，下面是可以改的圆角查找框（带 ✕），再下面是标签筛选条（All、Important），然后是结果。
  - 清单命中的任务：标题下面一行是清单项，命中的词黄色高亮（`continuesearch-mac-checklist-hit.png`）。
  - 双击它，卡片就地打开，清单露出来（`continuesearch-mac-open-hit.png`）。
  - 日志里的命中在绿色「Logbook」标题下面：蓝色已勾选的框、蓝色完成日、标题高亮、下面是所属项目（`continuesearch-mac-logbook-hit.png`）。
- **范围**：文章和视频都没有说分组标题的内容、领域的备注也在范围里。Things 的领域和分组标题都没有备注；Errand 的数据模型里也没有这两列，所以没有可加的东西。项目的备注在范围里，Errand 原来就有，加了测试。
- **已勾选的清单项**：Things 没有说要排除它们，视频里也看不出来。Errand 照旧能搜到，加了测试。

## 找到的问题

### 1. 回车「继续搜索」，结果页一闪就没了（用户遇到的就是这个）

- **原因**：快速查找面板处理回车时，先调 `controller.returnPressed`，它去跳转 `jump(.continueSearch)`。这一步已经在共用的弹窗面板里换上了结果页（`showSearchResults` → `present`）。然后面板再调 `onClose?()`，而 `onClose` 就是 `closePopover()`，于是把刚换上的结果页关掉了。用鼠标点「继续搜索」也一样（`clicked()` 里同样先跳转再 `onClose`）。用户看到的就是：选了继续搜索，什么都没出来。这和清单搜不搜得到无关。
- **为什么没测出来**：已有的测试直接调 `showSearchResults(_:)` 或 `continueSearch(_:)`，没有走「快速查找面板 → 回车」这条路。
- **怎么来的**：L4 把所有弹窗换成一个共用面板以前，结果页和快速查找也是同一个 `closePopover()`，所以应该从一开始就有。
- **修复**：`MainWindowController.openQuickFind`：`onClose` 只在面板里还是这个快速查找时才关。
- **核心没有问题**：我把用户的库拷到临时目录，在副本上跑了一遍：每个未删除清单行的每个 2 字、3 字子串和整行，`Core::search(…, Full)` 都能找到它的任务，没有一个漏掉。原库没有打开过。
- **测试**（`ContinueSearchTests`，走用户的路：打字、↓ 走到「继续搜索」、回车）：
  - 只靠清单项找到的任务，摘录是那一行，高亮在「菲总」上；
  - 全角、半角逗号；
  - 备注命中（大小写不同也高亮）；
  - 日志里的任务：「日志 · …」，打开后跳到日志并选中它；
  - 没有标题命中时，表格里只有「继续搜索」一行，看得见、已选中，直接回车就打开。
  - 把修复撤回去，这 7 个测试全部失败；放回来全部通过。

### 2. 结果页上不能改查询，也不能用键盘

- **原因**：结果页只有一个写死查询的标题「搜索：xx」。要换个词，得关掉它、重新打开快速查找。表格只能双击，焦点不在页上，↑↓、回车、Esc 都不管用。
- **修复**（照 Things 的 Search 页）：标题「搜索 / Search」，下面是 `NSSearchField`，里面是原来的查询，焦点就在它上面。输入时重查（组字时不查），标签筛选回到「全部」。↑↓ 选结果，回车打开，Esc 关掉。第一条默认选中。
- **测试**：在结果页的框里改成「发票」，结果换成只靠备注命中的那条，摘录是那一行；↓ 加回车打开第二条，跳到它的列表并选中它。实现撤回时，这几个测试也失败了。

### 3. 打开命中的任务只选中了这一行，看不到清单那一行

- **原因**：`open(_ hit:)` 只做了 reveal（选中）。
- **修复**：Things 打开的是卡片，所以选中以后接着展开它的卡片（`list.expandCard`），清单和备注就在眼前。日志里的也一样：跳到日志，选中，展开。
- **测试**：清单命中的任务打开以后，`expandedID` 就是它。

## 核心：检查过的情况（没有发现缺口，加了回归测试）

`core/errand-core/tests/continue_search.rs`：

- `every_checklist_edit_path_keeps_the_index_in_sync`：
  - 依次新增一项、粘贴几行（N5 的清单粘贴，一个命令）、改名（L1 和 N4、N5 的原地编辑都走 `EditChecklist`）、重排、勾选、删除，然后撤销、重做、一路撤销到粘贴之前。
  - 每一步之后都拿实时清单的每一行去搜：要找到这个任务，摘录就是这一行；改掉、删掉的旧文字不能再找到它。
- `copies_of_a_to_do_carry_their_checklist_into_the_index`：⌘D 复制的任务带着清单进了索引。
- `checklist_of_a_logged_to_do_is_found_and_flagged_logged`：日志里的任务按清单能找到，`logged` 为真；3 个字以上走 FTS，2 个字走 `instr`，两条路都试了。
- `width_case_and_punctuation_variants_match_checklist_and_notes`：
  - 全角、半角逗号互相能找到；
  - 全角字母和全角空格（「ＡＰＩ　Ｋｅｙ」用「api key」找）；
  - 大小写和重音（RÉSUMÉ / résumé）；
  - 全角括号；
  - 中英混排；
  - 高亮落在原文的全角逗号上。
- `notes_of_projects_and_to_dos_in_projects_are_found`：项目备注、项目里的任务的清单都能找到。

这些测试写好就直接通过了：核心原来就对。索引在 `ops::run` 里对每个被 `touch` 的项调 `index_item`，所有清单命令都会 `bump_item` 它的任务；撤销、重做在 `undo_step` 里重算。所以这里没有「失败 → 修复」，只是回归保护。

## 截图

`ERRAND_CONTINUESEARCH_SHOTS=<dir> swift test --filter ContinueSearchShotProbe`。离屏画（`cacheDisplay`），窗口没有提到前面：

- `errand-continuesearch-1-quickfind-{light,dark}.png`：输入「菲总」，没有标题命中，只剩「继续搜索」一行，已选中；
- `errand-continuesearch-2-results-{light,dark}.png`：结果页上，「对接支付网关」下面是「获取秘钥，从菲总那里」，「周会」下面是备注那一行，日志里的「申请测试账号」前面是完成日「今天」和「日志 · 发邮件给菲总」，「菲总」都高亮；
- `errand-continuesearch-3-opened-{light,dark}.png`：打开第一条，回到随时，卡片展开，清单三行都在。

浅色的结果页面板本是半透明材质，`cacheDisplay` 画不出它的底，探针先铺了一层浅灰底色。

## 和 Things 不同的地方（有意保留）

- Things 的 Search 页占的是主区域。Errand 的结果页还是一个弹窗面板（L4 定下的所有弹窗一个样子），卡片在原来的列表里打开，不在结果页上打开。
- Things 把日志里的命中单独放在「Logbook」分组里。Errand 照 T20 的做法，在摘录前面写「日志 ·」，再加完成日的日期块（J3）。

## 验证

- `cd core && cargo test --no-fail-fast`：49 个测试程序全部通过；`cargo clippy --all-targets -- -D warnings`、`cargo fmt --check` 干净。
- `scripts/swift-test.sh` 跑了两次，都是 356 个测试、0 失败。跳过的 33 个全是要设环境变量才跑的截图探针（含新加的 `ContinueSearchShotProbe`），没有跳过的显示测试。
- `scripts/csharp-binding-smoke.sh`：44/44 通过。
- `scripts/app-smoke.sh`：ok（临时数据目录）。
- 没有碰 `~/Applications/Errand.app`、`~/Library/Application Support/Errand` 和 app.errand.dev 的设置。用户的库只拷到 `/tmp` 读副本。
