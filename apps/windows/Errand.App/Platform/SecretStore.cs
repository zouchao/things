// 秘密存储（Jira/Teams 共用）：API token、Graph 的 access/refresh token。移植自 apps/macos/Sources/ErrandPlatform/SecretStore.swift。
// token 不能明文进偏好，更不能进会随库同步、备份、被别的平台读到的核心 settings 表。
//
// Mac 的 KeychainSecretStore 没有移植；Windows 的实现（凭据管理器）留给 A2w，做法和 2560 字节的限制见 W1C-REPORT.md。
namespace Errand.App.Platform;

/// 一条秘密由 (service, account) 定位，例如 ("jira", "token")。
public interface ISecretStore
{
    /// 写入或覆盖：换 token 时不该报「已存在」。写不进去抛 SecretStoreError。
    void Set(string secret, string service, string account);
    /// 没存过、读不出来都是 null。
    string? Get(string service, string account);
    /// 删不存在的也算成功。
    void Delete(string service, string account);
}

/// 系统的凭据存储返回了预料之外的错误码（Windows 上是 GetLastError）。
public sealed class SecretStoreError(int status) : Exception($"secret store failed with status {status}")
{
    public int Status { get; } = status;
}

/// 测试和预览用的假实现：只在内存里，进程结束就没了。
public sealed class InMemorySecretStore : ISecretStore
{
    private readonly Dictionary<(string Service, string Account), string> values = [];

    public void Set(string secret, string service, string account) => values[(service, account)] = secret;
    public string? Get(string service, string account) => values.GetValueOrDefault((service, account));
    public void Delete(string service, string account) => values.Remove((service, account));
}
