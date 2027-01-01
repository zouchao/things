// 读不可信的 JSON：类型不对、字段缺了都是 null，不抛异常（Swift 的 `as? String`、`as? [String: Any]`）。
using System.Text.Json;

namespace Errand.App.Platform;

internal static class JsonFields
{
    /// 整个响应体解析成一个对象；不是 JSON，或者顶层不是对象，返回 null。
    public static JsonElement? ParseObject(byte[] body)
    {
        try
        {
            var root = JsonSerializer.Deserialize<JsonElement>(body);
            return root.ValueKind == JsonValueKind.Object ? root : null;
        }
        catch (JsonException)
        {
            return null;
        }
    }

    public static JsonElement? Field(this JsonElement json, string name) =>
        json.ValueKind == JsonValueKind.Object && json.TryGetProperty(name, out var value) ? value : null;

    public static JsonElement? Object(this JsonElement json, string name) =>
        json.Field(name) is { ValueKind: JsonValueKind.Object } value ? value : null;

    public static string? String(this JsonElement json, string name) => json.Field(name)?.AsString();

    public static bool? Bool(this JsonElement json, string name) =>
        json.Field(name) is { ValueKind: JsonValueKind.True or JsonValueKind.False } value ? value.GetBoolean() : null;

    public static IEnumerable<JsonElement> Array(this JsonElement json, string name) =>
        json.Field(name) is { ValueKind: JsonValueKind.Array } value ? value.EnumerateArray() : [];

    public static string? AsString(this JsonElement value)
    {
        if (value.ValueKind != JsonValueKind.String) return null;
        try
        {
            return value.GetString();
        }
        catch (InvalidOperationException)
        {
            // 半个代理对（"\ud83d"）：解析时不报，取值时才抛。当成没有这个字段。
            return null;
        }
    }
}
