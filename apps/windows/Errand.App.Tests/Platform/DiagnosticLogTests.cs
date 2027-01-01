using Errand.App.Platform;

namespace Errand.App.Tests.Platform;

/// 译自 DiagnosticLogTests：写得进、会轮换、只有本用户能读。
public sealed class DiagnosticLogTests : IDisposable
{
    private readonly string dir = Directory.CreateTempSubdirectory("errand-log-").FullName;

    public void Dispose() => Directory.Delete(dir, recursive: true);

    private string Text(string name) => File.ReadAllText(Path.Combine(dir, name));

    [Fact]
    public void LinesAreAppendedWithATimeAcrossLaunches()
    {
        new DiagnosticLog(dir, clock: () => DateTimeOffset.UnixEpoch).Write("one");
        new DiagnosticLog(dir, clock: () => DateTimeOffset.UnixEpoch).Write("two\nlines");
        var lines = Text("errand.log").Split('\n', StringSplitOptions.RemoveEmptyEntries);
        Assert.Equal(2, lines.Length); // 一条一行
        Assert.Matches(@"^(1970-01-01|1969-12-31)T\d\d:\d\d:\d\d[+-]\d\d:\d\d \[\d+\] one$", lines[0]);
        Assert.EndsWith("] two lines", lines[1]);
        if (!OperatingSystem.IsWindows())
            Assert.Equal(UnixFileMode.UserRead | UnixFileMode.UserWrite, File.GetUnixFileMode(Path.Combine(dir, "errand.log")));
    }

    [Fact]
    public void ItRotatesAndKeepsOnlyOneOldFile()
    {
        var log = new DiagnosticLog(dir, limit: 1000);
        for (var i = 0; i < 100; i++) log.Write($"entry {i} {new string('x', 50)}");
        Assert.Contains("entry 99 ", Text("errand.log"));
        Assert.True(Text("errand.log").Length <= 1100);
        Assert.NotEmpty(Text("errand.log.1"));
        Assert.Equal(["errand.log", "errand.log.1"], Directory.GetFiles(dir).Select(Path.GetFileName).Order(StringComparer.Ordinal));
    }

    [Fact]
    public void AnUnwritableDirectoryIsIgnored() => new DiagnosticLog(Path.Combine(dir, "missing")).Write("x");
}
