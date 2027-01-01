using Errand.App.Platform;

namespace Errand.App.Tests.Platform;

/// 译自 SecretStoreTests：内存假实现，以及任何实现都要满足的契约。A2w 的凭据管理器实现也要过 Contract。
public class SecretStoreTests
{
    private readonly ISecretStore store = new InMemorySecretStore();

    [Fact]
    public void Contract()
    {
        Assert.Null(store.Get("svc", "acct")); // 没存过就是 null
        store.Delete("svc", "acct"); // 删不存在的算成功
        store.Set("one", "svc", "acct");
        Assert.Equal("one", store.Get("svc", "acct"));
        store.Set("two", "svc", "acct"); // 覆盖，不是报错
        Assert.Equal("two", store.Get("svc", "acct"));
        store.Delete("svc", "acct");
        Assert.Null(store.Get("svc", "acct"));
    }

    [Fact]
    public void ServiceAccountIsolation()
    {
        store.Set("jira-token", "jira", "token");
        store.Set("teams-token", "teams", "token");
        store.Set("other-account", "jira", "refresh");
        Assert.Equal("jira-token", store.Get("jira", "token"));
        Assert.Equal("teams-token", store.Get("teams", "token"));
        Assert.Equal("other-account", store.Get("jira", "refresh"));
        store.Delete("jira", "token");
        Assert.Equal("teams-token", store.Get("teams", "token"));
        Assert.Equal("other-account", store.Get("jira", "refresh"));
    }

    /// 空串和 Unicode 原样存回。
    [Theory]
    [InlineData("")]
    [InlineData("密钥🔑")]
    public void StoresEmptyAndUnicodeValuesVerbatim(string secret)
    {
        store.Set(secret, "jira", "token");
        Assert.Equal(secret, store.Get("jira", "token"));
    }
}
