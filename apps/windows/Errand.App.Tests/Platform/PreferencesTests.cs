using Errand.App.Platform;

namespace Errand.App.Tests.Platform;

/// 译自 JiraPreferencesTests。
public class JiraPreferencesTests
{
    private readonly InMemoryPreferenceStore store = new();

    private JiraPreferences Preferences(string? library = null) => new(store, library);

    [Fact]
    public void EnabledDefaultsFalse() => Assert.False(Preferences().Enabled);

    [Fact]
    public void StringsDefaultEmpty()
    {
        var p = Preferences();
        Assert.Equal(("", "", ""), (p.Site, p.Email, p.Jql));
    }

    [Fact]
    public void RoundTrip()
    {
        var p = Preferences();
        p.Enabled = true;
        p.Site = "x.atlassian.net";
        p.Email = "me@example.com";
        p.Jql = "assignee = currentUser() AND resolution = Unresolved";
        var again = Preferences();
        Assert.True(again.Enabled);
        Assert.Equal("x.atlassian.net", again.Site);
        Assert.Equal("me@example.com", again.Email);
        Assert.Equal("assignee = currentUser() AND resolution = Unresolved", again.Jql);
    }

    [Fact]
    public void LibraryPrefixIsolation()
    {
        var mine = Preferences("/tmp/errand-mine");
        var trial = Preferences("/tmp/errand-trial");
        mine.Enabled = true;
        mine.Site = "mine.atlassian.net";
        Assert.False(trial.Enabled);
        Assert.Equal("", trial.Site);
        // 同一个库路径再建一次读得回来（前缀是路径算出来的，不是随机的）。
        var same = Preferences("/tmp/errand-mine");
        Assert.True(same.Enabled);
        Assert.Equal("mine.atlassian.net", same.Site);
        // 默认库（无前缀）不受试用库影响。
        Assert.False(Preferences().Enabled);
    }

    [Fact]
    public void TokenIsNeverWrittenToPreferences()
    {
        var p = Preferences();
        p.Enabled = true;
        p.Site = "x.atlassian.net";
        p.Email = "me@example.com";
        p.Jql = "project = PROJ";
        Assert.Equal(["jira.email", "jira.enabled", "jira.jql", "jira.site"], store.Values.Keys.Order(StringComparer.Ordinal));
    }

    [Theory]
    [InlineData(" https://x.atlassian.net/ ", "x.atlassian.net")]
    [InlineData("x.atlassian.net///", "x.atlassian.net")]
    [InlineData("  ", "")]
    // C# 新增：大小写不限的 scheme；网页上拷来的零宽空格（Mac 也去掉，string.Trim 不去）。
    [InlineData("HTTPS://x.atlassian.net", "x.atlassian.net")]
    [InlineData("\u200Bx.atlassian.net\u200B\n", "x.atlassian.net")]
    public void SiteHostStripsSchemeAndTrailingSlash(string site, string host)
    {
        var p = Preferences();
        p.Site = site;
        Assert.Equal(host, p.SiteHost);
    }
}

/// 译自 TeamsPreferencesTests。
public class TeamsPreferencesTests
{
    private readonly InMemoryPreferenceStore store = new();

    private TeamsPreferences Preferences(string? library = null) => new(store, library);

    [Fact]
    public void TeamsEnabledDefaultsFalse() => Assert.False(Preferences().Enabled);

    [Fact]
    public void RoundTrip()
    {
        Preferences().Enabled = true;
        Assert.True(Preferences().Enabled);
        Preferences().Enabled = false;
        Assert.False(Preferences().Enabled);
    }

    [Fact]
    public void LibraryPrefixIsolation()
    {
        var mine = Preferences("/tmp/errand-mine");
        mine.Enabled = true;
        Assert.True(mine.Enabled);
        Assert.False(Preferences("/tmp/errand-trial").Enabled); // 试用库不能继承正式库的开关
        Assert.False(Preferences().Enabled);
    }

    /// 键名对，而且没有 token，也不碰日历和 Jira 的键。
    [Fact]
    public void TheSwitchWritesOnlyItsOwnKey()
    {
        Preferences().Enabled = true;
        Assert.Equal(new Dictionary<string, object> { ["teams.enabled"] = true }, store.Values);
    }

    [Fact]
    public void ClientIdDefaultsToEmpty() => Assert.Equal("", Preferences().ClientId);

    [Fact]
    public void ClientIdRoundTrip()
    {
        Preferences().ClientId = "11111111-2222-3333-4444-555555555555";
        Assert.Equal("11111111-2222-3333-4444-555555555555", Preferences().ClientId);
        Preferences().ClientId = "";
        Assert.Equal("", Preferences().ClientId);
    }

    [Fact]
    public void ClientIdLibraryPrefixIsolation()
    {
        var mine = Preferences("/tmp/errand-mine");
        mine.ClientId = "mine-id";
        Assert.Equal("mine-id", mine.ClientId);
        Assert.Equal("", Preferences("/tmp/errand-trial").ClientId); // 试用库不继承正式库的 client_id
        Assert.Equal("", Preferences().ClientId);
    }

    /// 键名对；填 client_id 不等于打开开关，也不碰别的集成的键。
    [Fact]
    public void ClientIdDoesNotTouchTheSwitchOrOtherIntegrations()
    {
        Preferences().ClientId = "abc";
        Assert.False(Preferences().Enabled);
        Assert.Equal(new Dictionary<string, object> { ["teams.clientID"] = "abc" }, store.Values);
    }
}

/// C# 新增：Swift 用 Foundation 的 standardizedFileURL / resolvingSymlinksInPath，这里是自己写的。
public class LibraryPrefixTests
{
    private static string PrefixOf(string library)
    {
        InMemoryPreferenceStore store = new();
        new TeamsPreferences(store, library).Enabled = true;
        return store.Values.Keys.Single();
    }

    [Fact]
    public void ThePrefixIsTwelveBytesOfHex() => Assert.Matches("^lib-[0-9a-f]{24}/teams\\.enabled$", PrefixOf("/tmp/errand-mine"));

    [Fact]
    public void OtherSpellingsOfTheSamePathShareTheirPreferences()
    {
        var root = Directory.CreateTempSubdirectory("errand-prefix-").FullName;
        try
        {
            var library = Directory.CreateDirectory(Path.Combine(root, "real", "library")).FullName;
            Directory.CreateSymbolicLink(Path.Combine(root, "link"), Path.Combine(root, "real"));
            Directory.CreateSymbolicLink(Path.Combine(root, "again"), Path.Combine(root, "link", "library"));
            var expected = PrefixOf(library);
            Assert.Equal(expected, PrefixOf(library + Path.DirectorySeparatorChar));
            Assert.Equal(expected, PrefixOf(Path.Combine(root, "real", "x", "..", "library")));
            Assert.Equal(expected, PrefixOf(Path.Combine(root, "link", "library")));
            Assert.Equal(expected, PrefixOf(Path.Combine(root, "again")));
            Assert.NotEqual(expected, PrefixOf(Path.Combine(root, "real")));

            // 循环链接：不崩，也不死循环。
            Directory.CreateSymbolicLink(Path.Combine(root, "loop"), Path.Combine(root, "loop", "inside"));
            Assert.StartsWith("lib-", PrefixOf(Path.Combine(root, "loop")));
        }
        finally
        {
            Directory.Delete(root, recursive: true);
        }
    }
}
