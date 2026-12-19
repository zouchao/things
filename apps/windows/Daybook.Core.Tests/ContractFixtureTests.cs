// 绑定测试：在 C# 侧重放 core/fixtures/contract/*.json，和 Rust 的 contract_fixtures.rs、
// Swift 的 ContractFixtureTests.swift 读同一批文件。样例只用稳定字符串（命令 ID、视图名、错误码）。

using System.Reflection;
using System.Text.Json;
using Daybook.Core;

namespace Daybook.Core.Tests;

public class ContractFixtureTests
{
    public static TheoryData<string> Fixtures()
    {
        var dir = typeof(ContractFixtureTests).Assembly.GetCustomAttributes<AssemblyMetadataAttribute>()
            .Single(a => a.Key == "ContractFixtureDir").Value!;
        var files = Directory.GetFiles(dir, "*.json").Select(Path.GetFileName).Order(StringComparer.Ordinal).ToArray();
        if (files.Length == 0) throw new InvalidOperationException($"no fixtures in {dir}");
        var data = new TheoryData<string>();
        foreach (var file in files) data.Add(file!);
        return data;
    }

    [Theory]
    [MemberData(nameof(Fixtures))]
    public void ContractFixtureReplays(string file)
    {
        var dir = typeof(ContractFixtureTests).Assembly.GetCustomAttributes<AssemblyMetadataAttribute>()
            .Single(a => a.Key == "ContractFixtureDir").Value!;
        using var doc = JsonDocument.Parse(File.ReadAllText(Path.Combine(dir, file)));
        new Replayer(file, doc.RootElement).Run();
    }

    private sealed class Replayer(string name, JsonElement fixture)
    {
        private readonly Dictionary<string, string> _aliases = new();

        public void Run()
        {
            var clock = fixture.GetProperty("clock");
            using var core = DaybookCore.OpenInMemory(Str(clock, "day"), Str(clock, "time"));
            var recorder = new Recorder();
            core.Subscribe(recorder);

            var n = 0;
            foreach (var step in fixture.GetProperty("steps").EnumerateArray())
            {
                var at = $"{name} step {n++}";
                if (step.TryGetProperty("do", out var action))
                    Do(core, recorder, step, action, at);
                else if (step.TryGetProperty("query", out var view))
                    CheckRows(core.Query(view.GetString()!), step.GetProperty("expect_rows"), at);
                else
                    Assert.Fail($"{at}: step needs `do` or `query`");
            }
        }

        private void Do(DaybookCore core, Recorder recorder, JsonElement step, JsonElement action, string at)
        {
            var before = recorder.Count;
            string? created;
            try
            {
                created = Perform(core, action, at);
            }
            catch (FfiException.Failed err)
            {
                Assert.True(step.TryGetProperty("expect_error", out var want), $"{at}: unexpected error {err.code}: {err.message}");
                Assert.True(Str(want, "code") == err.code, $"{at}: error code `{err.code}`, expected `{Str(want, "code")}`");
                Assert.True(want.GetProperty("retryable").GetBoolean() == err.retryable, $"{at}: retryable = {err.retryable}");
                // 失败的命令不提交，也不广播
                Assert.True(before == recorder.Count, $"{at}: failed command sent a change notification");
                return;
            }
            Assert.False(step.TryGetProperty("expect_error", out _), $"{at}: expected an error, command succeeded");
            if (step.TryGetProperty("save_created_as", out var alias))
                _aliases[alias.GetString()!] = created ?? throw new Xunit.Sdk.XunitException($"{at}: command created nothing");
            if (step.TryGetProperty("expect_change", out var expected))
            {
                var change = recorder.Last() ?? throw new Xunit.Sdk.XunitException($"{at}: no change callback");
                Assert.True(recorder.Count == before + 1, $"{at}: {recorder.Count - before} change callbacks, expected 1");
                var revision = expected.GetProperty("revision").GetUInt64();
                Assert.True(revision == change.Revision, $"{at}: revision {change.Revision}, expected {revision}");
                Same(Resolve(expected.GetProperty("ids")), change.Ids, $"{at}: change ids");
                Same(expected.GetProperty("views").EnumerateArray().Select(v => v.GetString()!).ToArray(), change.Views, $"{at}: change views");
            }
        }

        /// 按稳定命令 ID 分派到绑定方法；返回创建出的 ID。
        private string? Perform(DaybookCore core, JsonElement action, string at)
        {
            switch (Str(action, "command"))
            {
                case "todo.create":
                    return core.CreateTodo(Str(action, "title"));
                case "todo.complete":
                    core.Complete(Resolve(action.GetProperty("ids")));
                    return null;
                case var other:
                    Assert.Fail($"{at}: unknown command id `{other}`");
                    return null;
            }
        }

        private void CheckRows(FfiTodoRow[] rows, JsonElement expected, string at)
        {
            Assert.True(expected.GetArrayLength() == rows.Length, $"{at}: {rows.Length} rows, expected {expected.GetArrayLength()}");
            foreach (var (got, want) in rows.Zip(expected.EnumerateArray()))
            {
                var fields = new (string Name, string? Want, string? Got)[]
                {
                    ("id", Resolve([Str(want, "id")])[0], got.Id),
                    ("title", Str(want, "title"), got.Title),
                    ("status", Str(want, "status"), got.Status),
                    ("closed_day", want.GetProperty("closed_day").GetString(), got.ClosedDay),
                };
                foreach (var (field, w, g) in fields)
                    Assert.True(w == g, $"{at}: row {field} `{g ?? "null"}`, expected `{w ?? "null"}`");
            }
        }

        private static void Same(string[] want, string[] got, string what) =>
            Assert.True(want.SequenceEqual(got), $"{what} [{string.Join(", ", got)}], expected [{string.Join(", ", want)}]");

        private string[] Resolve(JsonElement tokens) =>
            Resolve(tokens.EnumerateArray().Select(t => t.GetString()!).ToArray());

        private string[] Resolve(string[] tokens) =>
            tokens.Select(t => t.StartsWith('$') && _aliases.TryGetValue(t[1..], out var id) ? id : t).ToArray();

        private static string Str(JsonElement obj, string key) =>
            obj.GetProperty(key).GetString() ?? throw new Xunit.Sdk.XunitException($"`{key}` is not a string");
    }
}
