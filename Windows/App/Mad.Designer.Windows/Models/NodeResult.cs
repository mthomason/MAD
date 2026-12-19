//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT

using System.Data;
using System.Text.Json;

namespace Mad.Designer.Windows.Models;

/// <summary>One column of a node's materialized result, as the engine's <c>node-result</c>
/// spells it.  An exact result also declares <see cref="Encoding"/>.</summary>
public sealed record NodeResultColumn(string Key, string Name, string? Table, string? Type, string? Encoding = null);

/// <summary>A node's materialized rows — the query-scoped read of the selected node's
/// retained result (the root's published result, or a source's from the per-node map).
/// Rows are positional, in <see cref="Columns"/> order. <see cref="ToDataTable"/> turns it
/// into the dynamic-column table the Viewer's row grid binds to, the same way
/// <see cref="MadReport"/> does for the root.</summary>
public sealed record NodeResult(
    long Query,
    string Name,
    int RowCount,
    IReadOnlyList<NodeResultColumn> Columns,
    IReadOnlyList<IReadOnlyList<object?>> Rows,
    string? Generation = null,
    string? PublishedAt = null,
    string? ValueEncoding = null)
{
    public static NodeResult Parse(JsonElement root)
    {
        long query = root.TryGetProperty("query", out var q) && q.ValueKind == JsonValueKind.Number ? q.GetInt64() : 0;
        string name = root.TryGetProperty("name", out var n) && n.ValueKind == JsonValueKind.String ? n.GetString() ?? "" : "";
        int rowCount = root.TryGetProperty("rowCount", out var rc) && rc.ValueKind == JsonValueKind.Number ? rc.GetInt32() : 0;
        string? generation = root.TryGetProperty("generation", out var g) && g.ValueKind == JsonValueKind.String ? g.GetString() : null;
        string? publishedAt = root.TryGetProperty("publishedAt", out var p) && p.ValueKind == JsonValueKind.String ? p.GetString() : null;
        string? valueEncoding = root.TryGetProperty("valueEncoding", out var ve) && ve.ValueKind == JsonValueKind.String
            ? ve.GetString() : null;
        if (root.TryGetProperty("valueEncoding", out var veRaw) && veRaw.ValueKind != JsonValueKind.String)
            throw new FormatException("The node-result valueEncoding must be a string.");
        if (valueEncoding != null && valueEncoding != "exact")
            throw new FormatException($"Unsupported node-result valueEncoding '{valueEncoding}'.");
        bool exact = valueEncoding == "exact";

        var columns = new List<NodeResultColumn>();
        if (root.TryGetProperty("columns", out var columnsEl) && columnsEl.ValueKind == JsonValueKind.Array)
        {
            foreach (var column in columnsEl.EnumerateArray())
            {
                string? encoding = column.TryGetProperty("encoding", out var ce) && ce.ValueKind == JsonValueKind.String
                    ? ce.GetString() : null;
                if (exact && !ReportValueConverter.IsKnownEncoding(encoding))
                    throw new FormatException(
                        $"Exact node-result column '{column.GetProperty("key").GetString()}' has no supported encoding.");
                columns.Add(new NodeResultColumn(
                    column.GetProperty("key").GetString() ?? "",
                    column.TryGetProperty("name", out var cn) && cn.ValueKind == JsonValueKind.String ? cn.GetString() ?? "" : "",
                    column.TryGetProperty("table", out var ct) && ct.ValueKind == JsonValueKind.String ? ct.GetString() : null,
                    column.TryGetProperty("type", out var cty) && cty.ValueKind == JsonValueKind.String ? cty.GetString() : null,
                    encoding));
            }
        }

        var rows = new List<IReadOnlyList<object?>>();
        if (root.TryGetProperty("rows", out var rowsEl) && rowsEl.ValueKind == JsonValueKind.Array)
        {
            foreach (var row in rowsEl.EnumerateArray())
            {
                var values = new List<object?>();
                int index = 0;
                foreach (var cell in row.EnumerateArray())
                {
                    if (exact)
                    {
                        if (index >= columns.Count)
                            throw new FormatException("An exact node-result row has more cells than columns.");
                        var column = columns[index];
                        values.Add(ReportValueConverter.ConvertExact(cell, column.Key, column.Encoding, column.Type));
                    }
                    else
                    {
                        values.Add(ReportValueConverter.ConvertLegacy(cell));
                    }
                    index++;
                }
                if (exact && index != columns.Count)
                    throw new FormatException("An exact node-result row does not match the declared columns.");
                rows.Add(values);
            }
        }

        return new NodeResult(query, name, rowCount, columns, rows, generation, publishedAt, valueEncoding);
    }

    public DataTable ToDataTable()
    {
        // The grid's headers are the columns' display names, not their qualified keys
        // ("amount", not "\"payments0\".\"amount\""). Duplicate names fall back to the key.
        var table = new DataTable();
        var names = new List<string>(Columns.Count);
        var used = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
        foreach (var column in Columns)
        {
            string name = Friendly(column.Name);
            if (string.IsNullOrWhiteSpace(name)) name = Friendly(column.Key);
            if (string.IsNullOrWhiteSpace(name)) name = $"Column {names.Count + 1}";
            if (!used.Add(name))
            {
                // A duplicate display name (e.g. two tables' `amount`) falls back to the key.
                name = string.IsNullOrWhiteSpace(column.Key) ? $"{name} ({names.Count + 1})" : column.Key;
                used.Add(name);
            }
            table.Columns.Add(name, typeof(object));
            names.Add(name);
        }

        foreach (var row in Rows)
        {
            var dataRow = table.NewRow();
            for (int i = 0; i < names.Count; i++)
            {
                dataRow[names[i]] = i < row.Count && row[i] != null ? row[i]! : DBNull.Value;
            }
            table.Rows.Add(dataRow);
        }

        return table;
    }

    /// <summary>The engine may spell a node column's name as its qualified key
    /// (<c>"payments0"."amount"</c>); the grid header shows the bare field name.</summary>
    private static string Friendly(string name)
    {
        if (string.IsNullOrEmpty(name)) return "";
        int dot = name.LastIndexOf('.');
        string tail = dot >= 0 ? name[(dot + 1)..] : name;
        return tail.Trim().Trim('"');
    }

}
