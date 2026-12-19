//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT

using System.Data;
using System.Text.Json;

namespace Mad.Designer.Windows.Models;

/// <summary>The parsed `mad.report/1` or exact `mad.report/2` object the `export` json
/// format returns: columns plus rows keyed by column key. <see cref="ToDataTable"/> turns
/// it into the dynamic-column table the viewer's DataGrid binds to.</summary>
public sealed class MadReport
{
    public required string Format { get; init; }
    public required string Driver { get; init; }
    public required string Sql { get; init; }
    public required int RowCount { get; init; }
    public required IReadOnlyList<ReportColumn> Columns { get; init; }
    public required IReadOnlyList<IReadOnlyDictionary<string, object?>> Rows { get; init; }

    public static MadReport Parse(string json)
    {
        JsonDocument document;
        try
        {
            document = JsonDocument.Parse(json);
        }
        catch (JsonException exception)
        {
            throw new FormatException("The report JSON is malformed.", exception);
        }
        using (document)
        {
            try
            {
                return ParseDocument(document.RootElement);
            }
            catch (FormatException)
            {
                throw;
            }
            catch (Exception exception) when (exception is KeyNotFoundException or InvalidOperationException or OverflowException)
            {
                throw new FormatException("The report JSON is missing a required member or has an unexpected member type.", exception);
            }
        }
    }

    private static MadReport ParseDocument(JsonElement root)
    {
        if (root.ValueKind != JsonValueKind.Object)
            throw new FormatException("The report JSON root must be an object.");
        string format = root.GetProperty("format").GetString() ?? "";
        if (format != "mad.report/1" && format != "mad.report/2")
            throw new FormatException($"Unsupported report JSON format '{format}'.");
        bool exact = format == "mad.report/2";
        if (exact) RequireUniqueProperties(root, "Exact report");

        string driver;
        string sql;
        int rowCount;
        if (exact)
        {
            var document = RequireObject(root, "document", "Exact report");
            RequireUniqueProperties(document, "Exact report document");
            driver = RequireString(document, "driver", "Exact report document");
            var query = RequireObject(root, "query", "Exact report");
            RequireUniqueProperties(query, "Exact report query");
            sql = RequireString(query, "sql", "Exact report query");
            rowCount = RequireInt32(query, "rowCount", "Exact report query");
            if (rowCount < 0)
                throw new FormatException("Exact report query.rowCount must be non-negative.");
        }
        else
        {
            driver = root.GetProperty("document").GetProperty("driver").GetString() ?? "";
            sql = root.GetProperty("query").GetProperty("sql").GetString() ?? "";
            rowCount = root.GetProperty("query").GetProperty("rowCount").GetInt32();
        }

        var columns = new List<ReportColumn>();
        var byKey = new Dictionary<string, ReportColumn>(StringComparer.Ordinal);
        var columnsElement = root.GetProperty("columns");
        if (exact && columnsElement.ValueKind != JsonValueKind.Array)
            throw new FormatException("Exact report columns must be an array.");
        foreach (var column in columnsElement.EnumerateArray())
        {
            if (exact)
            {
                if (column.ValueKind != JsonValueKind.Object)
                    throw new FormatException("An exact report column must be an object.");
                RequireUniqueProperties(column, "Exact report column");
            }
            string? key = column.TryGetProperty("key", out var keyEl) && keyEl.ValueKind == JsonValueKind.String
                ? keyEl.GetString() : null;
            if (exact && key == null)
                throw new FormatException("An exact report column requires a string key.");
            string? encoding = column.TryGetProperty("encoding", out var encodingEl) &&
                encodingEl.ValueKind == JsonValueKind.String ? encodingEl.GetString() : null;
            if (exact && !ReportValueConverter.IsKnownEncoding(encoding))
                throw new FormatException(
                    $"Exact report column '{key}' has no supported encoding.");
            string columnKey = key ?? "";
            string? type = column.TryGetProperty("type", out var typeEl) && typeEl.ValueKind == JsonValueKind.String
                ? typeEl.GetString() : null;
            if (exact)
            {
                RequireOptionalStringOrNull(column, "type", "Exact report column");
                RequireOptionalStringOrNull(column, "table", "Exact report column");
                ReportValueConverter.ValidateTypeEncoding(type, encoding!, columnKey);
            }
            string name = exact
                ? RequireString(column, "name", "Exact report column")
                : column.GetProperty("name").GetString() ?? "";
            var parsed = new ReportColumn(
                columnKey,
                name,
                column.TryGetProperty("table", out var tableEl) && tableEl.ValueKind == JsonValueKind.String
                    ? tableEl.GetString() : null,
                type,
                encoding);
            if (exact && !byKey.TryAdd(parsed.Key, parsed))
                throw new FormatException($"Exact report repeats column key '{parsed.Key}'.");
            columns.Add(parsed);
            if (!exact) byKey[parsed.Key] = parsed;
        }

        var rows = new List<IReadOnlyDictionary<string, object?>>();
        var rowsElement = root.GetProperty("rows");
        if (exact && rowsElement.ValueKind != JsonValueKind.Array)
            throw new FormatException("Exact report rows must be an array.");
        foreach (var row in rowsElement.EnumerateArray())
        {
            if (row.ValueKind != JsonValueKind.Object)
                throw new FormatException(exact ? "An exact report row must be an object." : "A report row must be an object.");
            var values = new Dictionary<string, object?>(StringComparer.Ordinal);
            if (exact) RequireUniqueProperties(row, "Exact report row");
            foreach (var property in row.EnumerateObject())
            {
                if (exact)
                {
                    if (!byKey.TryGetValue(property.Name, out var column))
                        throw new FormatException($"Exact report row contains unknown column '{property.Name}'.");
                    values.Add(property.Name, ReportValueConverter.ConvertExact(
                        property.Value, column.Key, column.Encoding, column.Type));
                }
                else
                {
                    values[property.Name] = ReportValueConverter.ConvertLegacy(property.Value);
                }
            }
            if (exact && values.Count != columns.Count)
            {
                string missing = columns.First(c => !values.ContainsKey(c.Key)).Key;
                throw new FormatException($"Exact report row is missing column '{missing}'.");
            }
            rows.Add(values);
        }
        if (exact && rows.Count != rowCount)
            throw new FormatException("Exact report row count does not match query.rowCount.");

        return new MadReport
        {
            Format = format,
            Driver = driver,
            Sql = sql,
            RowCount = rowCount,
            Columns = columns,
            Rows = rows,
        };
    }

    private static JsonElement RequireObject(JsonElement parent, string name, string context)
    {
        if (!parent.TryGetProperty(name, out var value) || value.ValueKind != JsonValueKind.Object)
            throw new FormatException($"{context} requires an object member '{name}'.");
        return value;
    }

    private static string RequireString(JsonElement parent, string name, string context)
    {
        if (!parent.TryGetProperty(name, out var value) || value.ValueKind != JsonValueKind.String)
            throw new FormatException($"{context} requires a string member '{name}'.");
        return value.GetString() ?? "";
    }

    private static void RequireOptionalStringOrNull(JsonElement parent, string name, string context)
    {
        if (!parent.TryGetProperty(name, out var value) ||
            (value.ValueKind != JsonValueKind.String && value.ValueKind != JsonValueKind.Null))
            throw new FormatException($"{context} requires a string or null member '{name}'.");
    }

    private static int RequireInt32(JsonElement parent, string name, string context)
    {
        if (!parent.TryGetProperty(name, out var value) || value.ValueKind != JsonValueKind.Number ||
            !value.TryGetInt32(out int parsed))
            throw new FormatException($"{context} requires an integer member '{name}'.");
        return parsed;
    }

    private static void RequireUniqueProperties(JsonElement element, string context)
    {
        var seen = new HashSet<string>(StringComparer.Ordinal);
        foreach (var property in element.EnumerateObject())
        {
            if (!seen.Add(property.Name))
                throw new FormatException($"{context} repeats a member.");
        }
    }

    public DataTable ToDataTable()
    {
        var table = new DataTable();
        foreach (var column in Columns)
        {
            var dataColumn = table.Columns.Add(column.Key, typeof(object));
            dataColumn.Caption = column.Name;
        }

        foreach (var row in Rows)
        {
            var dataRow = table.NewRow();
            foreach (var column in Columns)
            {
                dataRow[column.Key] = row.TryGetValue(column.Key, out var value) && value != null ? value : DBNull.Value;
            }
            table.Rows.Add(dataRow);
        }

        return table;
    }

}
