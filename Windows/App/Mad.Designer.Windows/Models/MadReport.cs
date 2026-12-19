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
        using var document = JsonDocument.Parse(json);
        var root = document.RootElement;

        string format = root.GetProperty("format").GetString() ?? "";
        if (format != "mad.report/1" && format != "mad.report/2")
            throw new FormatException($"Unsupported report JSON format '{format}'.");
        bool exact = format == "mad.report/2";
        string driver = root.GetProperty("document").GetProperty("driver").GetString() ?? "";
        string sql = root.GetProperty("query").GetProperty("sql").GetString() ?? "";
        int rowCount = root.GetProperty("query").GetProperty("rowCount").GetInt32();

        var columns = new List<ReportColumn>();
        var byKey = new Dictionary<string, ReportColumn>(StringComparer.Ordinal);
        foreach (var column in root.GetProperty("columns").EnumerateArray())
        {
            string? encoding = column.TryGetProperty("encoding", out var encodingEl) &&
                encodingEl.ValueKind == JsonValueKind.String ? encodingEl.GetString() : null;
            if (exact && !ReportValueConverter.IsKnownEncoding(encoding))
                throw new FormatException(
                    $"Exact report column '{column.GetProperty("key").GetString()}' has no supported encoding.");
            var parsed = new ReportColumn(
                column.GetProperty("key").GetString() ?? "",
                column.GetProperty("name").GetString() ?? "",
                column.TryGetProperty("table", out var tableEl) && tableEl.ValueKind == JsonValueKind.String
                    ? tableEl.GetString() : null,
                column.TryGetProperty("type", out var typeEl) && typeEl.ValueKind == JsonValueKind.String
                    ? typeEl.GetString() : null,
                encoding);
            columns.Add(parsed);
            byKey[parsed.Key] = parsed;
        }

        var rows = new List<IReadOnlyDictionary<string, object?>>();
        foreach (var row in root.GetProperty("rows").EnumerateArray())
        {
            var values = new Dictionary<string, object?>();
            foreach (var property in row.EnumerateObject())
            {
                if (exact)
                {
                    if (!byKey.TryGetValue(property.Name, out var column))
                        throw new FormatException($"Exact report row contains unknown column '{property.Name}'.");
                    values[property.Name] = ReportValueConverter.ConvertExact(
                        property.Value, column.Key, column.Encoding, column.Type);
                }
                else
                {
                    values[property.Name] = ReportValueConverter.ConvertLegacy(property.Value);
                }
            }
            rows.Add(values);
        }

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
