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
    string? ValueEncoding = null,
    string? VerificationStructure = null,
    bool HasVerificationMetadata = false)
{
    public static NodeResult Parse(JsonElement root, bool summary = false)
    {
        if (root.ValueKind != JsonValueKind.Object)
            throw new FormatException("The node-result payload must be a JSON object.");
        var rootNames = new HashSet<string>(StringComparer.Ordinal);
        foreach (var property in root.EnumerateObject())
        {
            if (!rootNames.Add(property.Name))
                throw new FormatException("The node-result payload repeats a member.");
        }
        long query = root.TryGetProperty("query", out var q) && q.ValueKind == JsonValueKind.Number ? q.GetInt64() : 0;
        string name = root.TryGetProperty("name", out var n) && n.ValueKind == JsonValueKind.String ? n.GetString() ?? "" : "";
        int rowCount = root.TryGetProperty("rowCount", out var rc) && rc.ValueKind == JsonValueKind.Number ? rc.GetInt32() : 0;
        string? generation = root.TryGetProperty("generation", out var g) && g.ValueKind == JsonValueKind.String ? g.GetString() : null;
        string? publishedAt = root.TryGetProperty("publishedAt", out var p) && p.ValueKind == JsonValueKind.String ? p.GetString() : null;
        string? verificationStructure = null;
        bool hasVerificationMetadata = false;
        if (root.TryGetProperty("verification", out var verificationEl))
        {
            if (verificationEl.ValueKind != JsonValueKind.Object)
                throw new FormatException("The node-result verification must be an object.");
            hasVerificationMetadata = true;
            static string RequireVerificationString(JsonElement verification, string member)
            {
                if (!verification.TryGetProperty(member, out var value) ||
                    value.ValueKind != JsonValueKind.String ||
                    string.IsNullOrWhiteSpace(value.GetString()))
                    throw new FormatException(
                        $"The node-result verification requires a non-empty string {member}.");
                return value.GetString()!;
            }
            verificationStructure = RequireVerificationString(verificationEl, "structure");
            _ = RequireVerificationString(verificationEl, "rows");
            _ = RequireVerificationString(verificationEl, "content");
        }
        string? valueEncoding = root.TryGetProperty("valueEncoding", out var ve) && ve.ValueKind == JsonValueKind.String
            ? ve.GetString() : null;
        if (root.TryGetProperty("valueEncoding", out var veRaw) && veRaw.ValueKind != JsonValueKind.String)
            throw new FormatException("The node-result valueEncoding must be a string.");
        if (valueEncoding != null && valueEncoding != "exact")
            throw new FormatException($"Unsupported node-result valueEncoding '{valueEncoding}'.");
        bool exact = valueEncoding == "exact";
        if (exact)
        {
            if (!root.TryGetProperty("query", out var exactQuery) || exactQuery.ValueKind != JsonValueKind.Number ||
                !exactQuery.TryGetInt64(out _))
                throw new FormatException("An exact node result requires an integer query identifier.");
            if (!root.TryGetProperty("name", out var exactName) || exactName.ValueKind != JsonValueKind.String)
                throw new FormatException("An exact node result requires a string name.");
            if (!root.TryGetProperty("rowCount", out var exactRows) || exactRows.ValueKind != JsonValueKind.Number ||
                !exactRows.TryGetInt32(out int exactRowCount) || exactRowCount < 0)
                throw new FormatException("An exact node result requires a non-negative integer rowCount.");
            if (!root.TryGetProperty("columns", out var requiredColumns) || requiredColumns.ValueKind != JsonValueKind.Array)
                throw new FormatException("An exact node result requires a columns array.");
            if (!root.TryGetProperty("rows", out var requiredRows) || requiredRows.ValueKind != JsonValueKind.Array)
                throw new FormatException("An exact node result requires a rows array.");
            foreach (string optional in new[] { "generation", "publishedAt" })
            {
                if (root.TryGetProperty(optional, out var optionalValue) &&
                    optionalValue.ValueKind != JsonValueKind.String && optionalValue.ValueKind != JsonValueKind.Null)
                    throw new FormatException($"The exact node-result member '{optional}' must be a string or null.");
            }
        }

        var columns = new List<NodeResultColumn>();
        var columnKeys = new HashSet<string>(StringComparer.Ordinal);
        if (root.TryGetProperty("columns", out var columnsEl) && columnsEl.ValueKind == JsonValueKind.Array)
        {
            foreach (var column in columnsEl.EnumerateArray())
            {
                if (exact)
                {
                    if (column.ValueKind != JsonValueKind.Object)
                        throw new FormatException("An exact node-result column must be an object.");
                    var unique = new HashSet<string>(StringComparer.Ordinal);
                    foreach (var property in column.EnumerateObject())
                    {
                        if (!unique.Add(property.Name))
                            throw new FormatException("An exact node-result column repeats a member.");
                    }
                }
                string? columnKey = column.TryGetProperty("key", out var ck) && ck.ValueKind == JsonValueKind.String
                    ? ck.GetString() : null;
                if (exact && columnKey == null)
                    throw new FormatException("An exact node-result column requires a string key.");
                string? encoding = column.TryGetProperty("encoding", out var ce) && ce.ValueKind == JsonValueKind.String
                    ? ce.GetString() : null;
                if (exact && !ReportValueConverter.IsKnownEncoding(encoding))
                    throw new FormatException(
                        $"Exact node-result column '{columnKey}' has no supported encoding.");
                string? type = column.TryGetProperty("type", out var cty) && cty.ValueKind == JsonValueKind.String
                    ? cty.GetString() : null;
                if (exact)
                {
                    if (!column.TryGetProperty("name", out var cnRequired) || cnRequired.ValueKind != JsonValueKind.String)
                        throw new FormatException("An exact node-result column requires a string name.");
                    foreach (string optional in new[] { "table", "type" })
                    {
                        if (!column.TryGetProperty(optional, out var optionalValue) ||
                            (optionalValue.ValueKind != JsonValueKind.String && optionalValue.ValueKind != JsonValueKind.Null))
                            throw new FormatException($"An exact node-result column requires a string or null member '{optional}'.");
                    }
                    ReportValueConverter.ValidateTypeEncoding(type, encoding!, columnKey!);
                    if (!columnKeys.Add(columnKey!))
                        throw new FormatException($"Exact node-result repeats column key '{columnKey}'.");
                }
                columns.Add(new NodeResultColumn(
                    columnKey ?? "",
                    column.TryGetProperty("name", out var cn) && cn.ValueKind == JsonValueKind.String ? cn.GetString() ?? "" : "",
                    column.TryGetProperty("table", out var ct) && ct.ValueKind == JsonValueKind.String ? ct.GetString() : null,
                    type,
                    encoding));
            }
        }

        var rows = new List<IReadOnlyList<object?>>();
        if (root.TryGetProperty("rows", out var rowsEl) && rowsEl.ValueKind == JsonValueKind.Array)
        {
            foreach (var row in rowsEl.EnumerateArray())
            {
                if (exact && row.ValueKind != JsonValueKind.Array)
                    throw new FormatException("An exact node-result row must be an array.");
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
        if (exact)
        {
            if (summary && rows.Count != 0)
                throw new FormatException("An exact node-result summary must not include rows.");
            if (!summary && rows.Count != rowCount)
                throw new FormatException("Exact node-result row count does not match rowCount.");
        }

        return new NodeResult(query, name, rowCount, columns, rows, generation, publishedAt, valueEncoding, verificationStructure,
            hasVerificationMetadata);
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
