//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT

using System.Globalization;
using System.IO;
using System.Text.Json;
using Mad.Client;
using Mad.Designer.Windows.Engine;
using Mad.Designer.Windows.Models;

namespace Mad.Designer.Windows.Tests;

/// <summary>The exact value transport contract: <c>mad.report/2</c> and exact
/// <c>node-result</c> decode from declared column metadata, preserve exact decimals and
/// unsafe integers without binary-decimal rounding, keep binary as base64 and text as
/// text, and reject malformed or unsupported exact payloads instead of approximating.
/// Legacy <c>mad.report/1</c> and legacy node-result payloads remain readable.</summary>
public sealed class ExactValueTests
{
    private const string ExactReport = """
{
  "format": "mad.report/2",
  "document": { "driver": "Sqlite 3" },
  "query": { "sql": "SELECT * FROM Ledger", "rowCount": 2 },
  "columns": [
    { "key": "id", "name": "id", "table": "Ledger", "type": "Integer", "encoding": "integer" },
    { "key": "i64max", "name": "i64max", "table": "Ledger", "type": "LongLong", "encoding": "integer" },
    { "key": "i64min", "name": "i64min", "table": "Ledger", "type": "LongLong", "encoding": "integer" },
    { "key": "safe", "name": "safe", "table": "Ledger", "type": "Integer", "encoding": "integer" },
    { "key": "unsafe", "name": "unsafe", "table": "Ledger", "type": "LongLong", "encoding": "integer" },
    { "key": "amount", "name": "amount", "table": "Ledger", "type": "Decimal", "encoding": "decimal-string" },
    { "key": "neg", "name": "neg", "table": "Ledger", "type": "Decimal", "encoding": "decimal-string" },
    { "key": "big38", "name": "big38", "table": "Ledger", "type": "Decimal", "encoding": "decimal-string" },
    { "key": "nulldec", "name": "nulldec", "table": "Ledger", "type": "Decimal", "encoding": "decimal-string" },
    { "key": "flag", "name": "flag", "table": "Ledger", "type": "Bit", "encoding": "boolean" },
    { "key": "text", "name": "text", "table": "Ledger", "type": "String", "encoding": "string" },
    { "key": "nultext", "name": "nultext", "table": "Ledger", "type": "String", "encoding": "string" },
    { "key": "emptytext", "name": "emptytext", "table": "Ledger", "type": "String", "encoding": "string" },
    { "key": "zero", "name": "zero", "table": "Ledger", "type": "Integer", "encoding": "integer" },
    { "key": "blob", "name": "blob", "table": "Ledger", "type": "Blob", "encoding": "base64" },
    { "key": "emptyblob", "name": "emptyblob", "table": "Ledger", "type": "Blob", "encoding": "base64" },
    { "key": "nullblob", "name": "nullblob", "table": "Ledger", "type": "Blob", "encoding": "base64" },
    { "key": "approx", "name": "approx", "table": "Ledger", "type": "Number", "encoding": "number" },
    { "key": "nothing", "name": "nothing", "table": "Ledger", "type": "String", "encoding": "string" }
  ],
  "rows": [
    {
      "id": 1, "i64max": "9223372036854775807", "i64min": "-9223372036854775808",
      "safe": 9007199254740991, "unsafe": "9007199254740993",
      "amount": "12345678901234.5678", "neg": "-0.0001",
      "big38": "1234567890123456789012345678.1234567891", "nulldec": null,
      "flag": false, "text": "00123", "nultext": "a\u0000b", "emptytext": "",
      "zero": 0, "blob": "AP8Qb3BhcXVl", "emptyblob": "", "nullblob": null,
      "approx": 1.5, "nothing": null
    },
    {
      "id": 2, "i64max": null, "i64min": null,
      "safe": -9007199254740991, "unsafe": null,
      "amount": "0.0000", "neg": "-12345678901234.5678",
      "big38": null, "nulldec": "3.1415",
      "flag": true, "text": "12.50", "nultext": "", "emptytext": "x",
      "zero": 0, "blob": null, "emptyblob": "AA==", "nullblob": null,
      "approx": -2.25, "nothing": "null"
    }
  ]
}
""";

    private static ExactDecimal Decimal(object? value) => Assert.IsType<ExactDecimal>(value);

    [Fact]
    public void ExactReport_PreservesTypedValuesWithoutBinaryRounding()
    {
        var report = MadReport.Parse(ExactReport);

        Assert.Equal("mad.report/2", report.Format);
        Assert.Equal("integer", report.Columns[0].Encoding);
        var row = report.Rows[0];

        Assert.Equal(1L, row["id"]);
        Assert.Equal(long.MaxValue, row["i64max"]);
        Assert.Equal(long.MinValue, row["i64min"]);
        Assert.Equal(9007199254740991L, row["safe"]);
        Assert.Equal(9007199254740993L, row["unsafe"]);
        Assert.Equal("12345678901234.5678", Decimal(row["amount"]).Text);
        Assert.Equal("-0.0001", Decimal(row["neg"]).Text);
        Assert.Equal("1234567890123456789012345678.1234567891", Decimal(row["big38"]).Text);
        Assert.Equal("0.0000", Decimal(report.Rows[1]["amount"]).Text);
        Assert.Equal("-12345678901234.5678", Decimal(report.Rows[1]["neg"]).Text);
        Assert.Equal("3.1415", Decimal(report.Rows[1]["nulldec"]).Text);
        Assert.Null(row["nulldec"]);
        Assert.Equal(false, row["flag"]);
        Assert.Equal(true, report.Rows[1]["flag"]);
        Assert.Equal("00123", row["text"]);
        Assert.Equal("12.50", report.Rows[1]["text"]);
        Assert.Equal("a\0b", row["nultext"]);
        Assert.Equal("", row["emptytext"]);
        Assert.Equal(0L, row["zero"]);
        Assert.Equal("AP8Qb3BhcXVl", row["blob"]);
        Assert.Equal("", row["emptyblob"]);
        Assert.Null(row["nullblob"]);
        Assert.Equal("AA==", report.Rows[1]["emptyblob"]);
        Assert.Equal(1.5, Assert.IsType<double>(row["approx"]));
        Assert.Equal(-2.25, Assert.IsType<double>(report.Rows[1]["approx"]));
        Assert.Null(row["nothing"]);
        Assert.Equal("null", report.Rows[1]["nothing"]);
        Assert.IsType<long>(row["id"]);
        Assert.IsType<string>(row["text"]);
    }

    [Fact]
    public void ExactReport_TableCellsBecomeDBNullOnlyForNull()
    {
        var table = MadReport.Parse(ExactReport).ToDataTable();
        Assert.Equal(DBNull.Value, table.Rows[0]["nullblob"]);
        Assert.Equal("", table.Rows[0]["emptyblob"]);
        Assert.Equal(DBNull.Value, table.Rows[0]["nulldec"]);
        Assert.Equal("12345678901234.5678", Decimal(table.Rows[0]["amount"]).Text);
        Assert.Equal("a\0b", table.Rows[0]["nultext"]);
    }

    [Theory]
    [InlineData("""{ "format": "mad.report/9", "document": { "driver": "x" }, "query": { "sql": "", "rowCount": 0 }, "columns": [], "rows": [] }""")]
    [InlineData("""{ "format": "mad.report/2", "document": { "driver": "x" }, "query": { "sql": "", "rowCount": 0 }, "columns": [ { "key": "a", "name": "a", "table": null, "type": "Decimal" } ], "rows": [] }""")]
    [InlineData("""{ "format": "mad.report/2", "document": { "driver": "x" }, "query": { "sql": "", "rowCount": 0 }, "columns": [ { "key": "a", "name": "a", "table": null, "type": "Decimal", "encoding": "float" } ], "rows": [] }""")]
    [InlineData("""{ "format": "mad.report/2", "document": { "driver": "x" }, "query": { "sql": "", "rowCount": 1 }, "columns": [ { "key": "a", "name": "a", "table": null, "type": "Decimal", "encoding": "decimal-string" } ], "rows": [ { "a": 1.25 } ] }""")]
    [InlineData("""{ "format": "mad.report/2", "document": { "driver": "x" }, "query": { "sql": "", "rowCount": 1 }, "columns": [ { "key": "a", "name": "a", "table": null, "type": "Decimal", "encoding": "decimal-string" } ], "rows": [ { "a": "NaN" } ] }""")]
    [InlineData("""{ "format": "mad.report/2", "document": { "driver": "x" }, "query": { "sql": "", "rowCount": 1 }, "columns": [ { "key": "a", "name": "a", "table": null, "type": "Decimal", "encoding": "decimal-string" } ], "rows": [ { "a": "1,25" } ] }""")]
    [InlineData("""{ "format": "mad.report/2", "document": { "driver": "x" }, "query": { "sql": "", "rowCount": 1 }, "columns": [ { "key": "a", "name": "a", "table": null, "type": "Integer", "encoding": "integer" } ], "rows": [ { "a": 9007199254740993 } ] }""")]
    [InlineData("""{ "format": "mad.report/2", "document": { "driver": "x" }, "query": { "sql": "", "rowCount": 1 }, "columns": [ { "key": "a", "name": "a", "table": null, "type": "Integer", "encoding": "integer" } ], "rows": [ { "a": "1.0" } ] }""")]
    [InlineData("""{ "format": "mad.report/2", "document": { "driver": "x" }, "query": { "sql": "", "rowCount": 1 }, "columns": [ { "key": "a", "name": "a", "table": null, "type": "Integer", "encoding": "integer" } ], "rows": [ { "a": "9223372036854775808" } ] }""")]
    [InlineData("""{ "format": "mad.report/2", "document": { "driver": "x" }, "query": { "sql": "", "rowCount": 1 }, "columns": [ { "key": "a", "name": "a", "table": null, "type": "Bit", "encoding": "boolean" } ], "rows": [ { "a": "false" } ] }""")]
    [InlineData("""{ "format": "mad.report/2", "document": { "driver": "x" }, "query": { "sql": "", "rowCount": 1 }, "columns": [ { "key": "a", "name": "a", "table": null, "type": "String", "encoding": "string" } ], "rows": [ { "a": 12.5 } ] }""")]
    [InlineData("""{ "format": "mad.report/2", "document": { "driver": "x" }, "query": { "sql": "", "rowCount": 1 }, "columns": [ { "key": "a", "name": "a", "table": null, "type": "Blob", "encoding": "base64" } ], "rows": [ { "a": "abc" } ] }""")]
    [InlineData("""{ "format": "mad.report/2", "document": { "driver": "x" }, "query": { "sql": "", "rowCount": 1 }, "columns": [ { "key": "a", "name": "a", "table": null, "type": "Blob", "encoding": "base64" } ], "rows": [ { "a": "!!!!" } ] }""")]
    [InlineData("""{ "format": "mad.report/2", "document": { "driver": "x" }, "query": { "sql": "", "rowCount": 1 }, "columns": [ { "key": "a", "name": "a", "table": null, "type": "Integer", "encoding": "integer" } ], "rows": [ { "b": 1 } ] }""")]
    public void ExactReport_RejectsMalformedOrUnsupportedPayloads(string json)
    {
        Assert.Throws<FormatException>(() => MadReport.Parse(json));
    }

    [Fact]
    public void LegacyReport_KeepsNumericBehaviorAndNeverConvertsText()
    {
        const string legacy = """
        {
          "format": "mad.report/1",
          "document": { "driver": "Sqlite 3" },
          "query": { "sql": "SELECT 1", "rowCount": 1 },
          "columns": [
            { "key": "id", "name": "id", "table": null, "type": "Integer" },
            { "key": "big", "name": "big", "table": null, "type": "Number" },
            { "key": "text", "name": "text", "table": null, "type": "String" }
          ],
          "rows": [
            { "id": 1, "big": 12345678901234567890123456789012345678, "text": "00123" }
          ]
        }
        """;

        var report = MadReport.Parse(legacy);
        var row = Assert.Single(report.Rows);
        Assert.Equal(1m, Assert.IsType<decimal>(row["id"]));
        Assert.Equal("12345678901234567890123456789012345678", Decimal(row["big"]).Text);
        Assert.Equal("00123", Assert.IsType<string>(row["text"]));
    }

    [Fact]
    public void ExactNodeResult_UsesColumnMetadataAndPreservesEncoding()
    {
        const string exact = """
        {
          "query": 7, "name": "ledger", "rowCount": 1,
          "valueEncoding": "exact",
          "columns": [
            { "key": "id", "name": "Ledger.id", "table": "Ledger", "type": "Integer", "encoding": "integer" },
            { "key": "i64max", "name": "Ledger.i64max", "table": "Ledger", "type": "LongLong", "encoding": "integer" },
            { "key": "i64min", "name": "Ledger.i64min", "table": "Ledger", "type": "LongLong", "encoding": "integer" },
            { "key": "unsafe", "name": "Ledger.unsafe", "table": "Ledger", "type": "LongLong", "encoding": "integer" },
            { "key": "amount", "name": "Ledger.amount", "table": "Ledger", "type": "Decimal", "encoding": "decimal-string" },
            { "key": "big38", "name": "Ledger.big38", "table": "Ledger", "type": "Decimal", "encoding": "decimal-string" },
            { "key": "flag", "name": "Ledger.flag", "table": "Ledger", "type": "Bit", "encoding": "boolean" },
            { "key": "text", "name": "Ledger.text", "table": "Ledger", "type": "String", "encoding": "string" },
            { "key": "nultext", "name": "Ledger.nultext", "table": "Ledger", "type": "String", "encoding": "string" },
            { "key": "blob", "name": "Ledger.blob", "table": "Ledger", "type": "Blob", "encoding": "base64" },
            { "key": "emptyblob", "name": "Ledger.emptyblob", "table": "Ledger", "type": "Blob", "encoding": "base64" },
            { "key": "nullblob", "name": "Ledger.nullblob", "table": "Ledger", "type": "Blob", "encoding": "base64" },
            { "key": "approx", "name": "Ledger.approx", "table": "Ledger", "type": "Number", "encoding": "number" },
            { "key": "zero", "name": "Ledger.zero", "table": "Ledger", "type": "Integer", "encoding": "integer" }
          ],
          "rows": [[
            1, "9223372036854775807", "-9223372036854775808", "9007199254740993",
            "12345678901234.5678", "1234567890123456789012345678.1234567891",
            false, "00123", "a\u0000b", "AP8Qb3BhcXVl", "", null, 1.5, 0
          ]],
          "generation": "gen-1", "publishedAt": "2026-12-19T00:00:00Z"
        }
        """;

        var node = NodeResult.Parse(JsonDocument.Parse(exact).RootElement);
        Assert.Equal("exact", node.ValueEncoding);
        Assert.Equal("integer", node.Columns[0].Encoding);
        Assert.Equal("gen-1", node.Generation);
        var row = Assert.Single(node.Rows);
        Assert.Equal(1L, row[0]);
        Assert.Equal(long.MaxValue, row[1]);
        Assert.Equal(long.MinValue, row[2]);
        Assert.Equal(9007199254740993L, row[3]);
        Assert.Equal("12345678901234.5678", Decimal(row[4]).Text);
        Assert.Equal("1234567890123456789012345678.1234567891", Decimal(row[5]).Text);
        Assert.Equal(false, row[6]);
        Assert.Equal("00123", row[7]);
        Assert.Equal("a\0b", row[8]);
        Assert.Equal("AP8Qb3BhcXVl", row[9]);
        Assert.Equal("", row[10]);
        Assert.Null(row[11]);
        Assert.Equal(1.5, Assert.IsType<double>(row[12]));
        Assert.Equal(0L, row[13]);

        var table = node.ToDataTable();
        Assert.Equal(DBNull.Value, table.Rows[0]["nullblob"]);
        Assert.Equal("", table.Rows[0]["emptyblob"]);
    }

    [Theory]
    [InlineData("""{ "query": 1, "name": "n", "rowCount": 1, "valueEncoding": "lossy", "columns": [], "rows": [] }""")]
    [InlineData("""{ "query": 1, "name": "n", "rowCount": 1, "valueEncoding": 2, "columns": [], "rows": [] }""")]
    [InlineData("""{ "query": 1, "name": "n", "rowCount": 1, "valueEncoding": "exact", "columns": [ { "key": "a", "name": "a", "table": null, "type": "Decimal" } ], "rows": [] }""")]
    [InlineData("""{ "query": 1, "name": "n", "rowCount": 1, "valueEncoding": "exact", "columns": [ { "key": "a", "name": "a", "table": null, "type": "Decimal", "encoding": "decimal-string" } ], "rows": [[1]] }""")]
    [InlineData("""{ "query": 1, "name": "n", "rowCount": 1, "valueEncoding": "exact", "columns": [ { "key": "a", "name": "a", "table": null, "type": "Decimal", "encoding": "decimal-string" } ], "rows": [[]] }""")]
    [InlineData("""{ "query": 1, "name": "n", "rowCount": 1, "valueEncoding": "exact", "columns": [ { "key": "a", "name": "a", "table": null, "type": "Decimal", "encoding": "decimal-string" } ], "rows": [["bogus"],[]] }""")]
    [InlineData("""{ "query": 1, "name": "n", "rowCount": 1, "valueEncoding": "exact", "columns": [ { "key": "a", "name": "a", "table": null, "type": "Integer", "encoding": "integer" } ], "rows": [["1.5"]] }""")]
    public void ExactNodeResult_RejectsMalformedOrUnsupportedPayloads(string json)
    {
        Assert.Throws<FormatException>(() => NodeResult.Parse(JsonDocument.Parse(json).RootElement));
    }

    [Fact]
    public void LegacyNodeResult_KeepsLegacyConversion()
    {
        const string legacy = """
        {
          "query": 1, "name": "n", "rowCount": 1,
          "columns": [
            { "key": "n", "name": "n", "table": null, "type": "Number" },
            { "key": "big", "name": "big", "table": null, "type": "Number" },
            { "key": "text", "name": "text", "table": null, "type": "String" }
          ],
          "rows": [[1.5, 12345678901234567890123456789012345678, "00123"]]
        }
        """;
        var node = NodeResult.Parse(JsonDocument.Parse(legacy).RootElement);
        Assert.Null(node.ValueEncoding);
        var row = Assert.Single(node.Rows);
        Assert.Equal(1.5m, Assert.IsType<decimal>(row[0]));
        Assert.Equal("12345678901234567890123456789012345678", Decimal(row[1]).Text);
        Assert.Equal("00123", row[2]);
    }

    [Fact]
    public void ExactDecimal_ComparesAndPreservesScaleText()
    {
        var scaled = ExactDecimal.Parse("12345678901234.5678");
        Assert.Equal("12345678901234.5678", scaled.Text);
        Assert.Equal("12345678901234.5678", scaled.ToString());
        Assert.Equal(0, scaled.CompareTo(ExactDecimal.Parse("12345678901234.56780")));
        Assert.True(ExactDecimal.Parse("-12345678901234.5678").CompareTo(scaled) < 0);
        Assert.True(ExactDecimal.Parse("12345678901234.5679").CompareTo(scaled) > 0);
        Assert.Equal(ExactDecimal.Parse("0").GetHashCode(), ExactDecimal.Parse("-0.0000").GetHashCode());
        Assert.Equal(0, ExactDecimal.Parse("-0.0000").CompareTo(ExactDecimal.Parse("0")));
        Assert.Throws<FormatException>(() => ExactDecimal.Parse(""));
        Assert.Throws<FormatException>(() => ExactDecimal.Parse("1."));
        Assert.Throws<FormatException>(() => ExactDecimal.Parse("1e401"));
        Assert.Throws<FormatException>(() => ExactDecimal.Parse(" 1"));
        Assert.Throws<FormatException>(() => ExactDecimal.Parse("NaN"));
    }

    private static string ExactReportCell(string? type, string encoding, string cell)
    {
        string typeToken = type == null ? "null" : $"\"{type}\"";
        return $$"""
        {
          "format": "mad.report/2",
          "document": { "driver": "x" },
          "query": { "sql": "", "rowCount": 1 },
          "columns": [ { "key": "a", "name": "a", "table": null, "type": {{typeToken}}, "encoding": "{{encoding}}" } ],
          "rows": [ { "a": {{cell}} } ]
        }
        """;
    }

    private static string ExactNodeCell(string? type, string encoding, string cell)
    {
        string typeToken = type == null ? "null" : $"\"{type}\"";
        return $$"""
        {
          "query": 1, "name": "n", "rowCount": 1,
          "valueEncoding": "exact",
          "columns": [ { "key": "a", "name": "a", "table": null, "type": {{typeToken}}, "encoding": "{{encoding}}" } ],
          "rows": [ [ {{cell}} ] ]
        }
        """;
    }

    private static string LegacyReportCell(string token) => $$"""
        {
          "format": "mad.report/1",
          "document": { "driver": "Sqlite 3" },
          "query": { "sql": "SELECT 1", "rowCount": 1 },
          "columns": [ { "key": "v", "name": "v", "table": null, "type": "Number" } ],
          "rows": [ { "v": {{token}} } ]
        }
        """;

    private static string LegacyNodeCell(string token) => $$"""
        {
          "query": 1, "name": "n", "rowCount": 1,
          "columns": [ { "key": "v", "name": "v", "table": null, "type": "Number" } ],
          "rows": [ [ {{token}} ] ]
        }
        """;

    [Theory]
    [InlineData("9007199254740991", 9007199254740991L)]
    [InlineData("-9007199254740991", -9007199254740991L)]
    [InlineData("\"9007199254740992\"", 9007199254740992L)]
    [InlineData("\"-9007199254740992\"", -9007199254740992L)]
    [InlineData("\"9223372036854775807\"", long.MaxValue)]
    [InlineData("\"-9223372036854775808\"", long.MinValue)]
    public void ExactReport_IntegerSafeBoundary_IsContiguousRange(string cell, long expected)
    {
        var report = MadReport.Parse(ExactReportCell("LongLong", "integer", cell));
        Assert.Equal(expected, Assert.IsType<long>(report.Rows[0]["a"]));
    }

    [Theory]
    [InlineData("LongLong", "integer", "9007199254740992")]
    [InlineData("LongLong", "integer", "-9007199254740992")]
    [InlineData("LongLong", "integer", "9007199254740993")]
    [InlineData("Integer", "integer", "9007199254740992")]
    [InlineData("Integer", "integer", "\"+1\"")]
    [InlineData("Integer", "integer", "\"-0\"")]
    [InlineData("Integer", "integer", "\"01\"")]
    [InlineData("Integer", "integer", "\"1.0\"")]
    [InlineData("Integer", "integer", "1.0")]
    [InlineData("Integer", "integer", "1e2")]
    public void ExactReport_IntegerEncoding_RejectsUnsafeOrNonCanonicalNumbers(string type, string encoding, string cell)
    {
        Assert.Throws<FormatException>(() => MadReport.Parse(ExactReportCell(type, encoding, cell)));
    }

    [Theory]
    [InlineData("Decimal", "decimal-string", "\"1234567890123456789012345678.1234567891\"")]
    [InlineData("Decimal", "decimal-string", "\"-0.0001\"")]
    [InlineData("Decimal", "decimal-string", "\"0\"")]
    [InlineData("Decimal", "decimal-string", "\"100.00\"")]
    public void ExactReport_DecimalEncoding_AcceptsCanonicalPlainDecimals(string type, string encoding, string cell)
    {
        var report = MadReport.Parse(ExactReportCell(type, encoding, cell));
        string expected = cell.Substring(1, cell.Length - 2);
        Assert.Equal(expected, Decimal(report.Rows[0]["a"]).Text);
    }

    [Theory]
    [InlineData("01.0")]
    [InlineData("+1.0")]
    [InlineData("1e2")]
    [InlineData("1E2")]
    [InlineData("-0")]
    [InlineData("-0.0000")]
    [InlineData("1.")]
    [InlineData(".5")]
    [InlineData("1 000")]
    [InlineData("1,25")]
    [InlineData("NaN")]
    [InlineData("Infinity")]
    public void ExactReport_DecimalEncoding_RejectsNonCanonicalOrUnsupportedDecimals(string value)
    {
        string cell = JsonSerializer.Serialize(value);
        Assert.Throws<FormatException>(() => MadReport.Parse(ExactReportCell("Decimal", "decimal-string", cell)));
    }

    [Theory]
    [InlineData("Integer", "integer", "1")]
    [InlineData("Int24", "integer", "1")]
    [InlineData("Long", "integer", "1")]
    [InlineData("LongLong", "integer", "1")]
    [InlineData("Short", "integer", "1")]
    [InlineData("Year", "integer", "1")]
    [InlineData("Float", "number", "1.5")]
    [InlineData("Double", "number", "1.5")]
    [InlineData("Number", "number", "1.5")]
    [InlineData("Decimal", "decimal-string", "\"1.50\"")]
    [InlineData("Bit", "boolean", "true")]
    [InlineData("Blob", "base64", "\"AA==\"")]
    [InlineData("Image", "base64", "\"AA==\"")]
    [InlineData("Geometry", "base64", "\"AA==\"")]
    [InlineData("String", "string", "\"x\"")]
    [InlineData("VarChar", "string", "\"x\"")]
    [InlineData("Date", "string", "\"2026-12-19\"")]
    [InlineData("Time", "string", "\"12:00:00\"")]
    [InlineData("DateTime", "string", "\"2026-12-19T12:00:00Z\"")]
    [InlineData("TimeStamp", "string", "\"2026-12-19T12:00:00Z\"")]
    [InlineData("Set", "string", "\"x\"")]
    [InlineData("Enum", "string", "\"x\"")]
    [InlineData("Unknown", "string", "\"x\"")]
    [InlineData("Null", "string", "\"x\"")]
    public void ExactTransport_AcceptsEveryDeclaredTypeCompatibleWithItsEncoding(string type, string encoding, string cell)
    {
        Assert.NotNull(MadReport.Parse(ExactReportCell(type, encoding, cell)));
        Assert.NotNull(NodeResult.Parse(JsonDocument.Parse(ExactNodeCell(type, encoding, cell)).RootElement));
    }

    [Fact]
    public void ExactTransport_NullTypeAllowsOnlyStringEncoding()
    {
        Assert.NotNull(MadReport.Parse(ExactReportCell(null, "string", "\"x\"")));
        Assert.NotNull(NodeResult.Parse(JsonDocument.Parse(ExactNodeCell(null, "string", "\"x\"")).RootElement));
        Assert.Throws<FormatException>(() => MadReport.Parse(ExactReportCell(null, "integer", "1")));
        Assert.Throws<FormatException>(() => NodeResult.Parse(JsonDocument.Parse(ExactNodeCell(null, "decimal-string", "\"1.0\"")).RootElement));
    }

    [Theory]
    [InlineData("String", "integer")]
    [InlineData("Decimal", "number")]
    [InlineData("Decimal", "string")]
    [InlineData("Integer", "decimal-string")]
    [InlineData("Integer", "string")]
    [InlineData("Blob", "string")]
    [InlineData("Bit", "string")]
    [InlineData("Number", "decimal-string")]
    [InlineData("Bogus", "string")]
    public void ExactTransport_RejectsIncompatibleOrUnknownTypeEncoding(string type, string encoding)
    {
        string cell = encoding == "string" ? "\"x\"" : encoding == "number" || encoding == "integer" ? "1" : "\"1.0\"";
        Assert.Throws<FormatException>(() => MadReport.Parse(ExactReportCell(type, encoding, cell)));
        Assert.Throws<FormatException>(() => NodeResult.Parse(JsonDocument.Parse(ExactNodeCell(type, encoding, cell)).RootElement));
    }

    [Theory]
    [InlineData("\"AB==\"")]
    [InlineData("\"AA=\"")]
    [InlineData("\"AA====\"")]
    [InlineData("\"A A==\"")]
    [InlineData("\"!!!!\"")]
    public void ExactTransport_RejectsNonCanonicalOrMalformedBase64(string cell)
    {
        Assert.Throws<FormatException>(() => MadReport.Parse(ExactReportCell("Blob", "base64", cell)));
        Assert.Throws<FormatException>(() => NodeResult.Parse(JsonDocument.Parse(ExactNodeCell("Blob", "base64", cell)).RootElement));
    }

    [Theory]
    [InlineData("1e400")]
    [InlineData("-1e400")]
    [InlineData("1e-400")]
    [InlineData("-1e-400")]
    public void ExactTransport_RejectsNonFiniteOrUnderflowingNumbers(string cell)
    {
        Assert.Throws<FormatException>(() => MadReport.Parse(ExactReportCell("Number", "number", cell)));
        Assert.Throws<FormatException>(() => NodeResult.Parse(JsonDocument.Parse(ExactNodeCell("Number", "number", cell)).RootElement));
    }

    [Fact]
    public void ExactTransport_ZeroNumberAndNonzeroExtremesRemainRepresentable()
    {
        Assert.Equal(0.0, Assert.IsType<double>(MadReport.Parse(ExactReportCell("Number", "number", "0e-400")).Rows[0]["a"]));
        Assert.Equal(double.Epsilon, Assert.IsType<double>(MadReport.Parse(ExactReportCell("Number", "number", "5e-324")).Rows[0]["a"]));
    }

    [Theory]
    [InlineData("""{ "format": "mad.report/2", "document": { "driver": "x" }, "query": { "sql": "", "rowCount": 1 }, "columns": [ { "key": "a", "name": "a", "table": null, "type": "Integer", "encoding": "integer" }, { "key": "a", "name": "a2", "table": null, "type": "Integer", "encoding": "integer" } ], "rows": [ { "a": 1 } ] }""")]
    [InlineData("""{ "format": "mad.report/2", "document": { "driver": "x" }, "query": { "sql": "", "rowCount": 1 }, "columns": [ { "key": "a", "name": "a", "table": null, "type": "Integer", "encoding": "integer" }, { "key": "b", "name": "b", "table": null, "type": "Integer", "encoding": "integer" } ], "rows": [ { "a": 1 } ] }""")]
    [InlineData("""{ "format": "mad.report/2", "document": { "driver": "x" }, "query": { "sql": "", "rowCount": 1 }, "columns": [ { "key": "a", "name": "a", "table": null, "type": "Integer", "encoding": "integer" } ], "rows": [ { "a": 1, "a": 2 } ] }""")]
    [InlineData("""{ "format": "mad.report/2", "format": "mad.report/2", "document": { "driver": "x" }, "query": { "sql": "", "rowCount": 1 }, "columns": [ { "key": "a", "name": "a", "table": null, "type": "Integer", "encoding": "integer" } ], "rows": [ { "a": 1 } ] }""")]
    [InlineData("""{ "format": "mad.report/2", "document": { "driver": "x" }, "query": { "sql": "", "rowCount": 2 }, "columns": [ { "key": "a", "name": "a", "table": null, "type": "Integer", "encoding": "integer" } ], "rows": [ { "a": 1 } ] }""")]
    [InlineData("""{ "format": "mad.report/2", "document": { "driver": "x" }, "query": { "sql": "", "rowCount": -1 }, "columns": [], "rows": [] }""")]
    [InlineData("""{ "format": "mad.report/2", "document": { "driver": 1 }, "query": { "sql": "", "rowCount": 0 }, "columns": [], "rows": [] }""")]
    [InlineData("""{ "format": "mad.report/2", "document": { "driver": "x" }, "query": { "sql": 1, "rowCount": 0 }, "columns": [], "rows": [] }""")]
    [InlineData("""{ "format": "mad.report/2", "document": { "driver": "x" }, "query": { "sql": "", "rowCount": 0 }, "columns": [ { "key": "a", "table": null, "type": "Integer", "encoding": "integer" } ], "rows": [] }""")]
    [InlineData("""{ "format": "mad.report/2", "document": { "driver": "x" }, "query": { "sql": "", "rowCount": 0 }, "columns": [ { "key": "a", "name": "a", "type": "Integer", "encoding": "integer" } ], "rows": [] }""")]
    [InlineData("""{ "format": "mad.report/2", "document": { "driver": "x" }, "query": { "sql": "", "rowCount": 0 }, "columns": [ { "key": "a", "name": "a", "table": null, "encoding": "integer" } ], "rows": [] }""")]
    [InlineData("""{ "format": "mad.report/2", "document": { "driver": "x" }, "query": { "sql": "", "rowCount": 1 }, "columns": [ { "key": "a", "name": "a", "table": null, "type": "Integer", "encoding": "integer" } ], "rows": [ 1 ] }""")]
    public void ExactReport_RejectsStructuralViolations(string json)
    {
        Assert.Throws<FormatException>(() => MadReport.Parse(json));
    }

    [Theory]
    [InlineData("""{ "query": 1, "name": "n", "rowCount": 1, "valueEncoding": "exact", "columns": [ { "key": "a", "name": "a", "table": null, "type": "Integer", "encoding": "integer" }, { "key": "a", "name": "a2", "table": null, "type": "Integer", "encoding": "integer" } ], "rows": [[1]] }""")]
    [InlineData("""{ "query": 1, "name": "n", "rowCount": 2, "valueEncoding": "exact", "columns": [ { "key": "a", "name": "a", "table": null, "type": "Integer", "encoding": "integer" } ], "rows": [[1]] }""")]
    [InlineData("""{ "query": 1, "name": "n", "rowCount": 1, "valueEncoding": "exact", "columns": [ { "key": "a", "name": "a", "name": "b", "table": null, "type": "Integer", "encoding": "integer" } ], "rows": [[1]] }""")]
    [InlineData("""{ "query": 1, "name": "n", "rowCount": 1, "valueEncoding": "exact", "columns": [ { "key": "a", "name": "a", "table": null, "type": "Integer", "encoding": "integer" } ], "rows": [[1, 2]] }""")]
    [InlineData("""{ "query": 1, "name": "n", "rowCount": 1, "valueEncoding": "exact", "columns": [ { "key": "a", "name": "a", "table": null, "type": "String", "encoding": "integer" } ], "rows": [[1]] }""")]
    [InlineData("""{ "query": 1, "name": "n", "rowCount": 1, "valueEncoding": "exact", "columns": [ { "key": "a", "name": "a", "table": null, "type": "Integer", "encoding": "integer" } ], "rows": [{ "a": 1 }] }""")]
    [InlineData("""{ "query": 1, "name": "n", "rowCount": 1, "valueEncoding": "exact", "columns": [ { "key": "a", "name": "a", "table": null, "type": "Integer", "encoding": "integer" } ], "rows": [[9007199254740992]] }""")]
    [InlineData("""{ "query": 1, "name": "n", "rowCount": 1, "valueEncoding": "exact", "columns": [ { "key": "a", "name": "a", "table": null, "type": "Decimal", "encoding": "decimal-string" } ], "rows": [["1e2"]] }""")]
    [InlineData("""{ "query": 1, "name": "n", "rowCount": 1, "valueEncoding": "exact", "columns": [ { "key": "a", "name": "a", "table": null, "type": "Blob", "encoding": "base64" } ], "rows": [["AB=="]] }""")]
    [InlineData("""{ "query": 1, "name": "n", "rowCount": 1, "valueEncoding": "exact", "columns": [ { "key": "a", "name": "a", "table": null, "type": "Integer", "encoding": "integer" } ], "rows": [[1]], "query": 2 }""")]
    public void ExactNodeResult_RejectsStructuralAndValueViolations(string json)
    {
        Assert.Throws<FormatException>(() => NodeResult.Parse(JsonDocument.Parse(json).RootElement));
    }

    [Theory]
    [InlineData("42", "42")]
    [InlineData("1.5", "1.5")]
    [InlineData("0.1", "0.1")]
    [InlineData("1.2300", "1.2300")]
    [InlineData("1e2", "100")]
    [InlineData("1.2300e2", "123.00")]
    [InlineData("1e-28", "0.0000000000000000000000000001")]
    [InlineData("0.0000000000000000000000000001", "0.0000000000000000000000000001")]
    [InlineData("79228162514264337593543950335", "79228162514264337593543950335")]
    [InlineData("-79228162514264337593543950335", "-79228162514264337593543950335")]
    [InlineData("-0.0000", "0.0000")]
    public void LegacyDecimal_UsesDecimalWhenValueAndScaleAreFaithfullyRepresentable(string token, string expected)
    {
        var report = MadReport.Parse(LegacyReportCell(token));
        var reportValue = Assert.IsType<decimal>(report.Rows[0]["v"]);
        Assert.Equal(expected, reportValue.ToString(CultureInfo.InvariantCulture));

        var node = NodeResult.Parse(JsonDocument.Parse(LegacyNodeCell(token)).RootElement);
        var nodeValue = Assert.IsType<decimal>(node.Rows[0][0]);
        Assert.Equal(expected, nodeValue.ToString(CultureInfo.InvariantCulture));
    }

    [Theory]
    [InlineData("1234567890123456789012345678.1234567891")]
    [InlineData("-1234567890123456789012345678.1234567891")]
    [InlineData("79228162514264337593543950336")]
    [InlineData("79228162514264337593543950335.00")]
    [InlineData("1e-29")]
    [InlineData("0.00000000000000000000000000001")]
    [InlineData("1e29")]
    [InlineData("1e400")]
    public void LegacyDecimal_PreservesOriginalTokenWhenDecimalCannotRepresentItExactly(string token)
    {
        var report = MadReport.Parse(LegacyReportCell(token));
        var reportValue = Decimal(report.Rows[0]["v"]);
        Assert.Equal(token, reportValue.Text);
        Assert.False(reportValue.TryGetDecimal(out _));

        var node = NodeResult.Parse(JsonDocument.Parse(LegacyNodeCell(token)).RootElement);
        var nodeValue = Decimal(node.Rows[0][0]);
        Assert.Equal(token, nodeValue.Text);
        Assert.False(nodeValue.TryGetDecimal(out _));
    }

    [Fact]
    public void ExactDecimal_EqualityComparisonAndHash_AgreeAcrossAcceptedSpellings()
    {
        string[] positive = { "100", "100.0", "100.00", "1e2", "10e1", "0.1e3", "100e0", "1000e-1" };
        var values = positive.Select(ExactDecimal.Parse).ToArray();
        foreach (var left in values)
        {
            foreach (var right in values)
            {
                Assert.True(left.Equals(right));
                Assert.Equal(0, left.CompareTo(right));
                Assert.Equal(left.GetHashCode(), right.GetHashCode());
            }
        }
        Assert.Equal(positive.Length, values.Select(v => v.Text).Distinct().Count());
        Assert.Single(values.ToHashSet());
        Assert.Single(values.Distinct());
        var lookup = new Dictionary<ExactDecimal, string> { [ExactDecimal.Parse("100.00")] = "hundred" };
        foreach (var value in values) Assert.Equal("hundred", lookup[value]);
        var sorted = values.OrderBy(v => v).ToArray();
        Assert.All(sorted, value => Assert.Equal(0, value.CompareTo(ExactDecimal.Parse("100"))));

        string[] negative = { "-100", "-100.0", "-100.00", "-1e2", "-10e1", "-0.1e3" };
        var negValues = negative.Select(ExactDecimal.Parse).ToArray();
        Assert.Single(negValues.ToHashSet());
        foreach (var left in negValues)
        {
            foreach (var right in negValues)
            {
                Assert.Equal(0, left.CompareTo(right));
                Assert.Equal(left.GetHashCode(), right.GetHashCode());
            }
            Assert.True(left.CompareTo(ExactDecimal.Parse("100")) < 0);
        }

        string[] zeroes = { "0", "0.0", "0.00", "-0", "-0.0", "-0.0000", "0e2", "0e-2" };
        var zeroValues = zeroes.Select(ExactDecimal.Parse).ToArray();
        Assert.Single(zeroValues.ToHashSet());
        Assert.All(zeroValues, value =>
        {
            Assert.Equal(0, value.CompareTo(ExactDecimal.Parse("0")));
            Assert.Equal(0, value.GetHashCode());
            Assert.True(value.CompareTo(ExactDecimal.Parse("0.0000001")) < 0);
            Assert.True(value.CompareTo(ExactDecimal.Parse("-0.0000001")) > 0);
        });

        var ordering = new[] { "2", "10", "1.5", "-2", "0.1e3", "10.0", "1.50" }
            .Select(ExactDecimal.Parse).OrderBy(v => v).ToArray();
        Assert.Equal("-2", ordering[0].Text);
        Assert.Equal("1.5", ordering[1].Text);
        Assert.Equal("1.50", ordering[2].Text);
        Assert.Equal("2", ordering[3].Text);
        Assert.Equal("10", ordering[4].Text);
        Assert.Equal("10.0", ordering[5].Text);
        Assert.Equal("0.1e3", ordering[6].Text);
        Assert.Equal("100.00", ExactDecimal.Parse("100.00").Text);
    }

    [Fact]
    public void ExactDecimal_TryGetDecimal_HonorsPrecisionAndScale()
    {
        Assert.True(ExactDecimal.Parse("100.00").TryGetDecimal(out decimal scaled));
        Assert.Equal("100.00", scaled.ToString(CultureInfo.InvariantCulture));
        Assert.True(ExactDecimal.Parse("-0.0001").TryGetDecimal(out decimal negative));
        Assert.Equal("-0.0001", negative.ToString(CultureInfo.InvariantCulture));
        Assert.True(ExactDecimal.Parse("1e2").TryGetDecimal(out decimal exponent));
        Assert.Equal("100", exponent.ToString(CultureInfo.InvariantCulture));
        Assert.True(ExactDecimal.Parse("1e-28").TryGetDecimal(out decimal tiny));
        Assert.Equal("0.0000000000000000000000000001", tiny.ToString(CultureInfo.InvariantCulture));
        Assert.True(ExactDecimal.Parse("79228162514264337593543950335").TryGetDecimal(out _));
        Assert.False(ExactDecimal.Parse("79228162514264337593543950336").TryGetDecimal(out _));
        Assert.False(ExactDecimal.Parse("1234567890123456789012345678.1234567891").TryGetDecimal(out _));
        Assert.False(ExactDecimal.Parse("1e-29").TryGetDecimal(out _));
        Assert.False(ExactDecimal.Parse("1e29").TryGetDecimal(out _));
        Assert.True(ExactDecimal.Parse("-0").TryGetDecimal(out decimal negativeZero));
        Assert.Equal("0", negativeZero.ToString(CultureInfo.InvariantCulture));
    }


    [Fact]
    public void ExactExportFileValidation_RejectsDowngradedMalformedAndEmptyFiles()
    {
        string directory = Path.Combine(Path.GetTempPath(), $"mad-exact-file-{Guid.NewGuid():N}");
        Directory.CreateDirectory(directory);
        try
        {
            string valid = Path.Combine(directory, "exact.json");
            File.WriteAllText(valid, "{\n  \"format\": \"mad.report/2\",\n  \"rows\": []\n}\n");
            EngineService.ValidateExactReportFile(valid);

            string reordered = Path.Combine(directory, "reordered.json");
            File.WriteAllText(reordered, "{ \"document\": { \"driver\": \"x\" }, \"format\": \"mad.report/2\" }");
            EngineService.ValidateExactReportFile(reordered);

            string legacy = Path.Combine(directory, "legacy.json");
            File.WriteAllText(legacy, "{\n  \"format\": \"mad.report/1\",\n  \"rows\": []\n}\n");
            MadEngineException downgraded = Assert.Throws<MadEngineException>(
                () => EngineService.ValidateExactReportFile(legacy));
            Assert.Contains("did not honor the exact report request", downgraded.Message);

            string malformed = Path.Combine(directory, "malformed.json");
            File.WriteAllText(malformed, "{ not json");
            MadEngineException malformedError = Assert.Throws<MadEngineException>(
                () => EngineService.ValidateExactReportFile(malformed));
            Assert.Contains("could not be verified", malformedError.Message);

            string empty = Path.Combine(directory, "empty.json");
            File.WriteAllText(empty, "");
            Assert.Throws<MadEngineException>(() => EngineService.ValidateExactReportFile(empty));

            Assert.Throws<MadEngineException>(
                () => EngineService.ValidateExactReportFile(Path.Combine(directory, "missing.json")));
        }
        finally
        {
            try { Directory.Delete(directory, recursive: true); } catch { }
        }
    }

}
