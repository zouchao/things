# 在 Windows 上编译和测试 Errand

这一步只验证 Rust 核心、C# 绑定和 C# 应用代码能在 Windows 上编译、测试通过，还没有界面。全程不需要管理员跑脚本，脚本不改系统设置。

系统要求：Windows 10 21H2 或更新（x64 或 ARM64），磁盘留 20 GB 左右（大部分是 Visual Studio）。

## 一、装四样东西

安装程序本身会请求管理员权限，按提示允许即可。

1. **Git for Windows**：<https://git-scm.com/download/win>，一路默认。
2. **Visual Studio 2022 Community**（或 Build Tools）：<https://visualstudio.microsoft.com/zh-hans/downloads/>。
   安装器里勾两个**工作负载**：
   - 「使用 C++ 的桌面开发」——Rust 的链接器和 SQLite 的编译要用它，必须有；
   - 「.NET 桌面开发」——以后做界面用，这次脚本缺它也能跑，一起装省得再来一次。

   ARM64 的电脑另外在「单个组件」里勾「MSVC … ARM64/ARM64EC 生成工具（最新）」。
   以后做界面还要「单个组件」里的「Windows App SDK C# 模板」，可以一起勾上。
3. **Rust**：<https://rustup.rs> 下载 `rustup-init.exe`，运行后直接回车选默认（MSVC 工具链）。
   要在 Visual Studio 之后装，它会检查 C++ 工具在不在。具体版本不用管，脚本会按 `core/rust-toolchain.toml` 装对的那个。
4. **.NET 11 SDK**：<https://dotnet.microsoft.com/download/dotnet/11.0>，选 SDK（不是 Runtime）。

装完后**新开一个** PowerShell 窗口，旧窗口看不到新装的命令。

## 二、取代码

```powershell
cd $HOME
git clone https://github.com/zouchao/things.git errand
cd errand
```

放在短一点的路径下（比如 `C:\Users\你\errand`），不要放进 OneDrive 同步的目录。

已经克隆过的，在仓库目录里 `git pull`。

## 三、跑脚本

```powershell
powershell -ExecutionPolicy Bypass -File scripts\windows\bootstrap.ps1
```

`-ExecutionPolicy Bypass` 只对这一次运行有效，不改系统的执行策略。

脚本依次做：

1. 检查各工具并打印版本；缺东西时列出缺什么，不往下跑。装好后新开窗口再跑一次。
2. `cargo test --workspace --no-fail-fast`：核心的全部测试，包括 Windows 命名管道的。
3. 构建 `core\target\debug\errand_ffi.dll`。
4. 生成 C# 绑定（第一次要从 GitHub 下载并编译生成器 `uniffi-bindgen-cs`）。
5. 跑 `apps\windows` 里的两组 C# 测试：`Errand.Core.Tests`（绑定）和 `Errand.App.Tests`（数据层、命令、侧边栏、Jira 和 Teams 客户端）。摘要里各占一行，各有通过数和失败数。

第一次要下载和编译全部依赖，需要联网，会比较久；以后再跑会快很多。某一步失败也会继续把能跑的跑完。

## 四、把结果贴回来

最后会打印一段摘要。从 `===== ERRAND BOOTSTRAP SUMMARY: copy from here =====` 到 `===== to here =====` 整段复制，
贴回给协调员（你在 Mac 上和它对话的那个 Orca 窗口）。摘要里有各工具版本、每步 OK/FAIL 和测试数。

有 FAIL 时，把摘要里 `Logs:` 那个目录（`core\target\bootstrap-logs`）里对应的日志也发来：

| 步骤 | 日志 |
|---|---|
| cargo test | `cargo-test.log` |
| errand_ffi.dll | `cargo-build.log` |
| C# bindings | `bindgen-install.log`、`bindgen.log` |
| dotnet Errand.Core.Tests | `dotnet-Errand.Core.Tests.log` |
| dotnet Errand.App.Tests | `dotnet-Errand.App.Tests.log` |

摘要和日志里会出现你的 Windows 用户名（在路径里），介意的话贴之前替换掉。

## 常见问题

- **`link.exe` not found / `cl.exe` 找不到**：「使用 C++ 的桌面开发」没装上。打开 Visual Studio Installer →「修改」补勾。
- **脚本说工具链不是 MSVC**：装 Rust 时选了 GNU。运行 `rustup set default-host x86_64-pc-windows-msvc`（ARM64 换成 `aarch64-pc-windows-msvc`）后重跑。
- **`OtherSpellingsOfTheSamePathShareTheirPreferences` 失败，日志里有 privilege（特权）字样**：这条测试要建符号链接，普通用户默认没有权限。
  打开「开发者模式」（设置里搜「开发者」）后重跑，以后做界面也要用它。
- **下载很慢或失败**：重跑即可，已经下好的不会重下。
- **想从头来**：删掉 `core\target` 和 `apps\windows\.tools`，再跑一次。

## 附：在 Mac 上只做类型检查

`scripts/windows/check-from-mac.sh` 在 Mac 上对 x64、ARM64 两个 Windows 目标跑 `cargo check`。它只能发现编译不过的问题，
代替不了在 Windows 上实跑。
