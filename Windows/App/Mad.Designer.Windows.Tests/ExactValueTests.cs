//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT

using System.Text.Json;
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
      "safe": 9007199254740992, "unsafe": "9007199254740993",
      "amount": "12345678901234.5678", "neg": "-0.0001",
      "big38": "1234567890123456789012345678.1234567891", "nulldec": null,
      "flag": false, "text": "00123", "nultext": "a\u0000b", "emptytext": "",
      "zero": 0, "blob": "AP8Qb3BhcXVl", "emptyblob": "", "nullblob": null,
      "approx": 1.5, "nothing": null
    },
    {
      "id": 2, "i64max": null, "i64min": null,
      "safe": -9007199254740992, "unsafe": null,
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
        Assert.Equal(9007199254740992L, row["safe"]);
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
}
