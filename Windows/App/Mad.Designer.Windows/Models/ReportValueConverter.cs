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
    /// <summary>The largest integer in the contiguous safe JSON-number range.
    /// ±2^53 are individually exact doubles, but 2^53+1 is not, so exact transport
    /// quotes values outside ±(2^53-1) as canonical strings.</summary>
    public const long SafeIntegerLimit = 9007199254740991L;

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

    /// <summary>Validates that a declared exact column type is compatible with its
    /// encoding.  The type names are the engine's stable MADDataType tails.</summary>
    public static void ValidateTypeEncoding(string? type, string encoding, string columnKey)
    {
        if (type == null)
        {
            if (encoding != "string")
                throw new FormatException(
                    $"Exact column '{columnKey}' declares no type but encoding '{encoding}' requires one.");
            return;
        }
        string expected = type switch
        {
            "Decimal" => "decimal-string",
            "Integer" or "Long" or "LongLong" or "Short" or "Int24" or "Year" => "integer",
            "Float" or "Double" or "Number" => "number",
            "Bit" => "boolean",
            "Blob" or "Image" or "Geometry" => "base64",
            "String" or "VarChar" or "Date" or "Time" or "DateTime" or "TimeStamp"
                or "Set" or "Enum" or "Unknown" or "Null" => "string",
            _ => throw new FormatException($"Exact column '{columnKey}' declares unsupported type '{type}'."),
        };
        if (!string.Equals(expected, encoding, StringComparison.Ordinal))
            throw new FormatException(
                $"Exact column '{columnKey}' declares type '{type}' with incompatible encoding '{encoding}'.");
    }

    private static object? LegacyNumber(JsonElement element)
    {
        // TryGetDecimal succeeds through rounded values on some inputs (a 38-digit
        // token inside decimal magnitude but beyond its 28-29 significant digits).
        // Accept decimal only when the parsed value reproduces the token's exact
        // numeric value and applicable scale; otherwise preserve the raw token in
        // ExactDecimal.  This cannot recover digits an older engine already lost
        // before serialization.
        ExactDecimal exact = ExactDecimal.Parse(element.GetRawText());
        if (exact.TryGetDecimal(out decimal value)) return value;
        return exact;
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
            if (!Convert.TryFromBase64String(text, buffer, out int written) ||
                Convert.ToBase64String(buffer, 0, written) != text)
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
        double value;
        try
        {
            value = element.GetDouble();
        }
        catch (FormatException exception)
        {
            throw new FormatException($"Column '{columnKey}' contains a malformed numeric value.", exception);
        }
        if (!double.IsFinite(value))
            throw new FormatException($"Column '{columnKey}' contains a non-finite number.");
        if (value == 0.0 && RawNumberHasNonzeroDigit(element.GetRawText()))
            throw new FormatException($"Column '{columnKey}' contains a numeric value outside the supported double range.");
        return value;
    }

    private static bool RawNumberHasNonzeroDigit(string raw)
    {
        foreach (char c in raw)
        {
            if (c == 'e' || c == 'E') break;
            if (c >= '1' && c <= '9') return true;
        }
        return false;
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
            return ExactDecimal.ParseCanonical(text);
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
        if (text[0] == '-' && text.Length - i == 1 && text[i] == '0') return false;
        for (; i < text.Length; i++)
        {
            if (!char.IsAsciiDigit(text[i])) return false;
        }
        return true;
    }
}
