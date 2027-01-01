using System.Net.Sockets;
using System.Text;
using Errand.App.CoreStore;
using Errand.App.Store;
using static Errand.App.Tests.StoreTesting;

namespace Errand.App.Tests;

/// C2 的数据源入口：快速添加（自然语言）、Jump Start 输入框、多行粘贴（一次撤销）、日期预览、`errand://` 与 CLI socket。
/// 规则都在核心，这里验证转换和变更投递。
/// 译自 apps/macos/Tests/ErrandCoreStoreTests/CoreTaskStoreEntryTests.swift。
public class CoreTaskStoreEntryTests
{
    private static readonly LocalDay D = new(2026, 12, 18), Wednesday = new(2026, 12, 23);

    [Fact]
    public void QuickEntryParsesTheTitleAndNotifies()
    {
        using var store = InMemory(D);
        var changes = store.Changes();
        var id = store.QuickEntry("写周报 周三 20点", "第 51 周");
        var row = store.Task(id);
        Assert.Equal(("写周报", "第 51 周", "20:00"), (row.Title, row.Notes, row.ReminderTime));
        Assert.Equal(On(Wednesday), row.When);
        Assert.Contains(V.Upcoming, Assert.Single(changes).Views);
        Assert.Equal("todo.create", store.History.UndoCommandId);
    }

    /// N19：面板里选的都在同一个命令里，标题按原文。Mac 上由快速添加面板的测试覆盖。
    [Fact]
    public void QuickEntryTakesEverythingPickedInThePanelInOneStep()
    {
        using var store = InMemory(D);
        var p = store.CreateProject("搬家");
        var tag = store.CreateTag("旧标签");
        var before = store.Revision;
        var id = store.QuickEntry("明天 见", list: p, when: On(Wednesday), reminder: "20:00", deadline: Wednesday.AddingDays(1),
            tags: [tag], newTags: ["新标签"], checklist: ["一", "二"]);
        Assert.Equal(before + 1, store.Revision);
        var row = store.Task(id);
        Assert.Equal(("明天 见", "20:00", Wednesday.AddingDays(1)), (row.Title, row.ReminderTime, row.Deadline));
        Assert.Equal(On(Wednesday), row.When);
        Assert.Equal(new Container.Project(p), row.Container);
        Assert.Equal(["旧标签", "新标签"], store.Tags().Where(t => row.TagIds.Contains(t.Id)).Select(t => t.Title));
        Assert.Equal(["一", "二"], store.Checklist(id).Select(i => i.Title));
        // 撤回识别：按纯文本保存。
        var plain = store.Task(store.QuickEntry("交 tom", ignored: ["tom"]));
        Assert.Equal(("交 tom", new When.Inbox()), (plain.Title, plain.When));
        AssertFails("invalid_argument", () => store.QuickEntry("  "));
    }

    [Fact]
    public void ThePickedWhenIsWrittenTheWayTheCoreReadsIt()
    {
        Assert.Equal("2026-12-23 20:00", CoreTaskStore.WhenText(On(Wednesday), "20:00"));
        Assert.Equal("tonight", CoreTaskStore.WhenText(On(D, evening: true), null));
        Assert.Equal("someday", CoreTaskStore.WhenText(new When.Someday(), null));
        Assert.Equal("anytime", CoreTaskStore.WhenText(new When.Anytime(), null));
        Assert.Equal("anytime", CoreTaskStore.WhenText(new When.Inbox(), null));
    }

    [Fact]
    public void PreviewReportsUTF16RangesAndALocalizedSummary()
    {
        using var store = InMemory(D);
        var p = store.ParseDate("买牛奶 明天 下午3点");
        Assert.Equal(new DatePreview("买牛奶", On(new LocalDay(2026, 12, 19)), "15:00", [new TextRange(4, 2), new TextRange(7, 4)], []), p);
        // 表情占两个 UTF-16 单位，范围可以直接切字符串。
        var emoji = Assert.Single(store.ParseDate("🥛🥛 明天").Spans);
        Assert.Equal("明天", "🥛🥛 明天".Substring(emoji.Location, emoji.Length));
        Assert.Null(store.ParseDate("买猫粮").When);
        Assert.Null(store.ParseDate("tom", ignored: ["tom"]).When);
        Assert.Equal([new TextRange(0, 5)], store.ParseDate("2月30日交报告").Rejected);
    }

    /// I3：候选。Mac 上由 Jump Start 的测试覆盖。
    [Fact]
    public void DateCandidatesCarryTheirLabelTextAndTime()
    {
        using var store = InMemory(D);
        var weeks = Assert.Single(store.DateCandidates("in 10 weeks", deadline: false));
        Assert.Equal(new CandidateLabel.Offset(10, "week"), weeks.Label);
        Assert.Equal(D.AddingDays(70), weeks.Day);
        Assert.Contains(store.DateCandidates("someday", deadline: false), c => c.When is When.Someday && c.Day is null);
        Assert.DoesNotContain(store.DateCandidates("someday", deadline: true), c => c.When is When.Someday);
        var timed = store.DateCandidates("tomorrow 8pm", deadline: false)[0];
        Assert.Equal(("20:00", false, D.AddingDays(1)), (timed.Time, timed.TimeIgnored, timed.Day));
        Assert.Equal((null, true), (store.DateCandidates("tomorrow 8pm", deadline: true)[0].Time, store.DateCandidates("tomorrow 8pm", deadline: true)[0].TimeIgnored));
        // 候选的文字交给 Jump Start，结果和候选说的一样。
        var a = store.Create("A", V.Inbox);
        store.Redate([a], new RedateTarget.Text(timed.Text));
        Assert.Equal((timed.When, timed.Time), (store.Task(a).When, store.Task(a).ReminderTime));
        Assert.Empty(store.DateCandidates("买菜", deadline: false));
    }

    [Fact]
    public void JumpStartTextSchedulesTheSelectionInOneStep()
    {
        using var store = InMemory(D);
        var a = store.Create("A", V.Inbox);
        var b = store.Create("B", V.Inbox, after: a);
        var before = store.Revision;
        store.Redate([a, b], new RedateTarget.Text("wed 8pm"));
        Assert.Equal(before + 1, store.Revision);
        Assert.All([a, b], id => Assert.Equal((On(Wednesday), "20:00"), (store.Task(id).When, store.Task(id).ReminderTime)));
        AssertFails("invalid_argument", () => store.Redate([a], new RedateTarget.Text("2月30日")));
    }

    /// 粘贴是一个命令、一个撤销组，归属当前列表。
    [Fact]
    public void PasteCreatesOneTaskPerLineInTheCurrentListAndUndoesAtOnce()
    {
        using var store = InMemory(D);
        var p = store.CreateProject("搬家");
        var first = store.Create("已有", V.Project(p));
        Assert.Equal(4, store.Paste("- 打包\n* 订车\n1. 退押金\n[ ] 交钥匙", V.Project(p), first).Count);
        Assert.Equal(["已有", "打包", "订车", "退押金", "交钥匙"], store.Titles(V.Project(p)));
        Assert.Equal("edit.paste", store.History.UndoCommandId);
        store.Undo();
        Assert.Equal(["已有"], store.Titles(V.Project(p)));

        var today = store.Paste("a\nb", V.Today, null);
        Assert.Equal(today, store.Ids(V.Today));
        Assert.Empty(store.Paste("\n - \n", V.Inbox, null));
        AssertFails("invalid_argument", () => store.Paste("x", V.Logbook, null));
    }

    [Fact]
    public void URLsNeedTheSettingAndReturnWhatToShow()
    {
        using var store = InMemory(D);
        Assert.False(store.ExternalAddAllowed());
        AssertFails("external_add_disabled", () => store.OpenUrl("errand://add?title=x"));
        store.SetExternalAddAllowed(true);
        Assert.True(store.ExternalAddAllowed());
        var id = Assert.IsType<UrlOutcome.Created>(store.OpenUrl("errand://add?title=%E5%86%99&when=tom")).Id;
        Assert.Equal("写", store.Task(id).Title);
        Assert.Equal(new UrlOutcome.ShowItem(id), store.OpenUrl($"errand://show?id={id}"));
        Assert.Equal(new UrlOutcome.ShowView(V.Today), store.OpenUrl("errand://show?view=today"));
        AssertFails("invalid_argument", () => store.OpenUrl("errand://show?view=nowhere"));
    }

    /// 和 `errand` 命令行一样发一行、读一行；收发各限 5 秒，服务端不回话时失败而不是卡住（K5）。
    private static string Send(string socket, string line)
    {
        using var client = new Socket(AddressFamily.Unix, SocketType.Stream, ProtocolType.Unspecified) { ReceiveTimeout = 5000, SendTimeout = 5000 };
        client.Connect(new UnixDomainSocketEndPoint(socket));
        client.Send(Encoding.UTF8.GetBytes(line + "\n"));
        using var reader = new StreamReader(new NetworkStream(client), Encoding.UTF8);
        return reader.ReadLine() ?? "";
    }

    /// CLI 经应用持有的 socket 新建：变更切回主线程投递，界面照常刷新。
    /// Windows 的传输方式由 W0 在核心里定（windows-plan.md），定了之后这里的客户端跟着换。
    [Fact]
    public void CLIRequestsThroughTheSocketReachTheMainThreadListeners()
    {
        if (OperatingSystem.IsWindows()) return;
        using var temp = new TempLibrary();
        var main = new TestMainThread();
        using var store = CoreTaskStore.InMemory(D, main);
        store.SetExternalAddAllowed(true);
        var socket = Path.Combine(temp.Directory, "errand.sock");
        List<UrlOutcome> outcomes = [];
        var changes = store.Changes();
        using (store.StartIpc(socket, "", outcomes.Add))
        {
            Assert.Contains("\"kind\":\"created\"", Send(socket, "errand://add?title=cli"));
            Assert.Empty(changes); // 还没轮到主线程
            main.RunNext();
            main.RunNext();
            Assert.Contains(V.Inbox, Assert.Single(changes).Views);
            var id = Assert.IsType<UrlOutcome.Created>(Assert.Single(outcomes)).Id;
            Assert.Equal("cli", store.Task(id).Title);
            AssertFails("already_running", () => store.StartIpc(socket, ""));
        }
        Assert.False(File.Exists(socket));
        using var plain = store.StartIpc(socket, ""); // 不要结果的那种
        Assert.Contains("created", Send(socket, "errand://add?title=again"));
        main.RunNext();
        Assert.Equal(2, store.Query(V.Inbox).Rows.Count());
        Assert.Equal(0, main.PostedCount);
    }
}
