using System.Globalization;
using System.Text.Json;

namespace Limits.Core;

// Services use a mixture of JSON numbers and decimal strings. Unknown data stays missing.
public readonly struct J(JsonElement value)
{
    private static readonly CultureInfo Invariant = CultureInfo.InvariantCulture;
    public static J Parse(string data)
    {
        if (data.Length > 4_194_304) throw LimitsException.Invalid();
        try { return new(JsonSerializer.Deserialize<JsonElement>(data)); }
        catch (JsonException) { throw LimitsException.Invalid(); }
    }

    public J this[string field] => IsObject && value.TryGetProperty(field, out var item) ? new(item) : default;
    public J First(params string[] names)
    {
        foreach (var name in names) if (this[name].Exists) return this[name];
        return default;
    }
    public bool Exists => value.ValueKind is not (JsonValueKind.Null or JsonValueKind.Undefined);
    public bool IsObject => value.ValueKind == JsonValueKind.Object;
    public bool IsArray => value.ValueKind == JsonValueKind.Array;
    public bool True => value.ValueKind == JsonValueKind.True;
    public string? Text => value.ValueKind == JsonValueKind.String && value.GetString() is { Length: > 0 } s ? s : null;
    public string? Label => Text is { Length: <= 100 } label && !label.Any(char.IsControl) ? label.Trim() : null;
    public string? Plan => Label is { Length: > 0 } plan
        ? char.ToUpperInvariant(plan[0]) + (!plan.Any(char.IsLower) ? plan[1..].ToLowerInvariant() : plan[1..])
            .Replace('_', ' ').Replace('-', ' ') : null;
    private string? Numeric => value.ValueKind == JsonValueKind.Number ? value.GetRawText() : Text;
    public double? Number => double.TryParse(Numeric, NumberStyles.Float, Invariant, out var n) && double.IsFinite(n) ? n : null;
    public decimal? Money => decimal.TryParse(Numeric, NumberStyles.Float, Invariant, out var n) ? n : null;
    public double Required => Number ?? throw LimitsException.Invalid();
    public decimal Amount => Money ?? throw LimitsException.Invalid();
    public string Currency(string fallback = "USD") => Text switch
    {
        null => fallback,
        { Length: 3 } code when code.All(char.IsAsciiLetter) => code.ToUpperInvariant(),
        _ => throw LimitsException.Invalid()
    };
    public DateTimeOffset? Date
    {
        get
        {
            if (Number is { } epoch)
            {
                var seconds = epoch >= 100_000_000_000 ? epoch / 1000 : epoch;
                return seconds is > 0 and < 253402300799 ? DateTimeOffset.FromUnixTimeMilliseconds((long)(seconds * 1000)) : null;
            }
            return Text is { Length: <= 64 } s && DateTimeOffset.TryParse(s, Invariant,
                DateTimeStyles.AssumeUniversal | DateTimeStyles.AdjustToUniversal, out var date) && date > DateTimeOffset.UnixEpoch
                ? date : null;
        }
    }
    public IEnumerable<J> Items => IsArray ? value.EnumerateArray().Select(e => new J(e)) : [];
    public IEnumerable<(string Name, J Value)> Fields => IsObject
        ? value.EnumerateObject().Select(p => (p.Name, new J(p.Value))) : [];
    public IEnumerable<J> Rows => IsArray ? Items : throw LimitsException.Invalid();
}

public static partial class Readings
{
    public static string Period(double seconds, string? suffix = null)
    {
        var hours = seconds / 3600;
        var name = hours switch
        {
            <= 0 or > 8784 => "Период",
            < 1 => $"{Math.Max(1, Math.Round(seconds / 60))} мин",
            >= 4.99 and <= 5.01 => "5 часов",
            < 23.5 => $"{Math.Round(hours)} ч",
            < 25 => "День",
            >= 167 and < 169 => "Неделя",
            >= 671 and < 745 => "Месяц",
            _ => double.IsFinite(hours) ? $"{Math.Round(hours / 24)} дн." : "Период"
        };
        return string.IsNullOrWhiteSpace(suffix) ? name : name + " · " + suffix;
    }
}
