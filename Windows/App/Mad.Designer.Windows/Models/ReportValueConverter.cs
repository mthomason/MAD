//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT

using System.Buffers;
using System.Globalization;
using System.Text.Json;

namespace Mad.Designer.Windows.Models;

/// <summary>Turns report and node-result JSON cells into their typed values.  An exact
/// response (<c>mad.report/2</c> or <c>valueEncoding: "exact"</c>) declares each column's
/// <see cref="ReportColumn.Encoding"/> and decodes strictly from it: exact decimals and
/// unsafe integers never pass through <see cref="double"/> or <see cref="decimal"/>, and
/// text is never reinterpreted as a number.  A legacy response keeps its historical
/// conversion so older engines and clients remain interoperable.</summary>
public static class ReportValueConverter
{
    /// <summary>The largest integer the legacy JSON-number contract treats as safe.</summary>
    public const long SafeIntegerLimit = 9007199254740992L;

    private static readonly HashSet<string> KnownEncodings = new(StringComparer.Ordinal)
    {
        "string", "base64", "boolean", "number", "integer", "decimal-string",
    };

    public static bool IsKnownEncoding(string? encoding) =>
        encoding != null && KnownEncodings.Contains(encoding);

    /// <summary>Decodes one cell of an exact report row from its column metadata.</summary>
    public static object? ConvertExact(JsonElement element, string columnKey, string? encoding, string? type)
    {
        if (element.ValueKind == JsonValueKind.Null) return null;
        return encoding switch
        {
            "string" => ExactString(element, columnKey),
            "base64" => ExactBase64(element, columnKey),
            "boolean" => ExactBoolean(element, columnKey),
            "number" => ExactNumber(element, columnKey),
            "integer" => ExactInteger(element, columnKey),
            "decimal-string" => ExactDecimalValue(element, columnKey),
            _ => throw new FormatException(
                $"Column '{columnKey}' has no supported exact encoding (got '{encoding ?? "(missing)"}')."),
        };
    }

    /// <summary>Decodes one legacy (<c>mad.report/1</c> or legacy node-result) cell.</summary>
    public static object? ConvertLegacy(JsonElement element)
    {
        return element.ValueKind switch
        {
            JsonValueKind.String => element.GetString(),
            JsonValueKind.Number => LegacyNumber(element),
            JsonValueKind.True => true,
            JsonValueKind.False => false,
            JsonValueKind.Null => null,
            _ => element.GetRawText(),
        };
    }

    private static object? LegacyNumber(JsonElement element)
    {
        // The historical client used GetDecimal(); keep that for values it represents,
        // and keep the raw token exactly when decimal would round or overflow.
        if (element.TryGetDecimal(out decimal value)) return value;
        return ExactDecimal.Parse(element.GetRawText());
    }

    private static string ExactString(JsonElement element, string columnKey)
    {
        if (element.ValueKind != JsonValueKind.String)
            throw new FormatException($"Column '{columnKey}' declares string encoding but the cell is not a JSON string.");
        return element.GetString() ?? "";
    }

    private static string ExactBase64(JsonElement element, string columnKey)
    {
        if (element.ValueKind != JsonValueKind.String)
            throw new FormatException($"Column '{columnKey}' declares base64 encoding but the cell is not a JSON string.");
        string text = element.GetString() ?? "";
        if (text.Length == 0) return text;
        if (text.Length % 4 != 0)
            throw new FormatException($"Column '{columnKey}' contains malformed base64 data.");
        byte[] buffer = ArrayPool<byte>.Shared.Rent((text.Length / 4) * 3);
        try
        {
            if (!Convert.TryFromBase64String(text, buffer, out _))
                throw new FormatException($"Column '{columnKey}' contains malformed base64 data.");
        }
        finally
        {
            ArrayPool<byte>.Shared.Return(buffer);
        }
        return text;
    }

    private static bool ExactBoolean(JsonElement element, string columnKey)
    {
        return element.ValueKind switch
        {
            JsonValueKind.True => true,
            JsonValueKind.False => false,
            _ => throw new FormatException($"Column '{columnKey}' declares boolean encoding but the cell is not a JSON boolean."),
        };
    }

    private static double ExactNumber(JsonElement element, string columnKey)
    {
        if (element.ValueKind != JsonValueKind.Number)
            throw new FormatException($"Column '{columnKey}' declares numeric encoding but the cell is not a JSON number.");
        double value = element.GetDouble();
        if (!double.IsFinite(value))
            throw new FormatException($"Column '{columnKey}' contains a non-finite number.");
        return value;
    }

    private static object ExactInteger(JsonElement element, string columnKey)
    {
        if (element.ValueKind == JsonValueKind.String)
        {
            string text = element.GetString() ?? "";
            if (!long.TryParse(text, NumberStyles.AllowLeadingSign, CultureInfo.InvariantCulture, out long exact) ||
                !IsCanonicalIntegerText(text))
                throw new FormatException($"Column '{columnKey}' contains a malformed exact integer string.");
            return exact;
        }
        if (element.ValueKind == JsonValueKind.Number)
        {
            string raw = element.GetRawText();
            if (!IsCanonicalIntegerText(raw))
                throw new FormatException($"Column '{columnKey}' declares integer encoding but the cell is not a canonical integer.");
            if (!long.TryParse(raw, NumberStyles.AllowLeadingSign, CultureInfo.InvariantCulture, out long value) ||
                value > SafeIntegerLimit || value < -SafeIntegerLimit)
                throw new FormatException($"Column '{columnKey}' carries an unsafe integer as a JSON number; it must be a string.");
            return value;
        }
        throw new FormatException($"Column '{columnKey}' declares integer encoding but the cell is not an integer.");
    }

    private static ExactDecimal ExactDecimalValue(JsonElement element, string columnKey)
    {
        if (element.ValueKind != JsonValueKind.String)
            throw new FormatException($"Column '{columnKey}' declares decimal-string encoding but the cell is not a JSON string.");
        string text = element.GetString() ?? "";
        try
        {
            return ExactDecimal.Parse(text);
        }
        catch (FormatException exception)
        {
            throw new FormatException($"Column '{columnKey}' contains a malformed exact decimal: {exception.Message}", exception);
        }
    }

    private static bool IsCanonicalIntegerText(string text)
    {
        if (text.Length == 0) return false;
        int i = text[0] == '-' ? 1 : 0;
        if (i == text.Length) return false;
        if (text.Length - i > 1 && text[i] == '0') return false;
        for (; i < text.Length; i++)
        {
            if (!char.IsAsciiDigit(text[i])) return false;
        }
        return true;
    }
}
