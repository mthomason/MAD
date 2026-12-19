//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT

using System.Diagnostics;
using System.IO;
using System.Text.Json;
using Mad.Client;
using Mad.Designer.Windows.Engine;
using Mad.Designer.Windows.Infrastructure;
using Mad.Designer.Windows.Models;
using Mad.Designer.Windows.ViewModels;

namespace Mad.Designer.Windows.Tests;

/// <summary>The production .NET client round trip against the real Windows engine:
/// exact report JSON and exact node-result values (unsafe integers, 38-digit decimals,
/// embedded NUL, empty vs NULL binary) on an engine advertising exact-values; legacy
/// compatibility and explicit failure when the running engine cannot represent them.</summary>
[Collection("Engine")]
public sealed class ExactEngineTests
{
    private const string Madql = """
SELECT x.id AS id, x.i64_max AS i64_max, x.i64_min AS i64_min,
       x.above_safe AS above_safe, x.safe_max AS safe_max, x.at_two53 AS at_two53,
       x.neg_safe_max AS neg_safe_max, x.neg_at_two53 AS neg_at_two53,
       x.dec_38_10 AS dec_38_10, x.dec_18_4 AS dec_18_4,
       x.flag AS flag, x.text_empty AS text_empty, x.text_nul AS text_nul,
       x.blob_opaque AS blob_opaque, x.blob_empty AS blob_empty, x.payload AS payload
FROM src.exact_types AS x
ORDER BY x.id ASC;
""";

    private static ExactDecimal Decimal(object? value) => Assert.IsType<ExactDecimal>(value);

    private static string RunMad(string[] args, string work)
    {
        var start = new ProcessStartInfo
        {
            FileName = MadPathResolver.MadExe(),
            WorkingDirectory = work,
            RedirectStandardOutput = true,
            RedirectStandardError = true,
            UseShellExecute = false,
            CreateNoWindow = true,
        };
        foreach (string arg in args) start.ArgumentList.Add(arg);
        string gnustep = MadPathResolver.GnustepBin();
        if (!string.IsNullOrEmpty(gnustep))
            start.Environment["PATH"] = gnustep + Path.PathSeparator + (Environment.GetEnvironmentVariable("PATH") ?? "");
        string messages = Path.Combine(MadPathResolver.RepoRoot(), "CLI", "Resources", "Messages.json");
        if (File.Exists(messages)) start.Environment["MAD_CLI_MESSAGES"] = messages;
        start.Environment["TMPDIR"] = work;
        start.Environment["TEMP"] = work;
        start.Environment["TMP"] = work;
        using var process = Process.Start(start) ?? throw new InvalidOperationException("could not start mad");
        string output = process.StandardOutput.ReadToEnd();
        string error = process.StandardError.ReadToEnd();
        if (!process.WaitForExit(120_000))
        {
            process.Kill(true);
            throw new TimeoutException($"mad {string.Join(' ', args)} timed out");
        }
        Assert.True(process.ExitCode == 0,
            $"mad {string.Join(' ', args)} failed ({process.ExitCode}): {output} {error}");
        return output;
    }

    private static string CreateDocument(string work)
    {
        string fixture = Path.Combine(MadPathResolver.RepoRoot(), "Windows", "App",
            "Mad.Designer.Windows.Tests", "Fixtures", "exact_values.sqlite3");
        Assert.True(File.Exists(fixture), $"missing fixture {fixture}");
        // The document resolves its SQLite source beside itself; the fixture lives in the
        // repository's test directory, so copy it into the working directory first.
        string localFixture = Path.Combine(work, "exact_values.sqlite3");
        File.Copy(fixture, localFixture, overwrite: true);
        var bindings = new Dictionary<string, object?>
        {
            ["src"] = new Dictionary<string, object?> { ["driver"] = "sqlite3", ["file"] = localFixture },
        };
        File.WriteAllText(Path.Combine(work, "bindings.json"),
            JsonSerializer.Serialize(bindings));
        File.WriteAllText(Path.Combine(work, "exact.madql"), Madql);
        RunMad(new[] { "sources", "capture", "--bindings", "bindings.json", "--source", "src",
            "--out", "schema.json", "--json" }, work);
        RunMad(new[] { "madql", "save", "exact.madql", "--bindings", "bindings.json",
            "--snapshot", "schema.json", "--out", "exact.mad", "--json" }, work);
        string doc = Path.Combine(work, "exact.mad");
        Assert.True(File.Exists(doc), "madql save did not write exact.mad");
        RunMad(new[] { "refresh", "exact.mad", "--json" }, work);
        return doc;
    }

    [Fact]
    public async Task ExactTransport_NegotiatesAndRoundTripsThroughProductionClient()
    {
        string work = Path.Combine(Path.GetTempPath(), $"mad-exact-win-{Guid.NewGuid():N}");
        Directory.CreateDirectory(work);
        try
        {
            string doc = CreateDocument(work);
            await using var service = new EngineService();
            EngineInfo? info = await service.EngineInfoAsync();
            Assert.NotNull(info);
            bool advertised = info!.Capabilities.Contains("exact-values");
            Assert.Equal(advertised, await service.SupportsCapabilityAsync("exact-values"));
            Assert.Equal(info.Capabilities.Contains("set-element-numeric-format"),
                await service.SupportsCapabilityAsync("set-element-numeric-format"));

            var open = await service.OpenAsync(doc);
            var refresh = await service.RefreshAsync(open.Handle);
            Assert.Equal(2, refresh.RowCount);

            string json = await service.ExportAsync(open.Handle, "json");
            MadReport report = MadReport.Parse(json);
            Assert.Equal(2, report.Rows.Count);
            if (advertised)
            {
                Assert.Equal("mad.report/2", report.Format);
                Assert.All(report.Columns, column => Assert.NotNull(column.Encoding));
                var row = report.Rows[0];
                Assert.Equal(1L, row["id"]);
                Assert.Equal(long.MaxValue, row["i64_max"]);
                Assert.Equal(long.MinValue, row["i64_min"]);
                Assert.Equal(9007199254740993L, row["above_safe"]);
                Assert.Equal(9007199254740991L, row["safe_max"]);
                Assert.Equal(9007199254740992L, row["at_two53"]);
                Assert.Equal(-9007199254740991L, row["neg_safe_max"]);
                Assert.Equal(-9007199254740992L, row["neg_at_two53"]);
                Assert.Equal("1234567890123456789012345678.1234567891", Decimal(row["dec_38_10"]).Text);
                Assert.Equal("12345678901234.5678", Decimal(row["dec_18_4"]).Text);
                Assert.Equal(0L, row["flag"]);
                Assert.Equal("", row["text_empty"]);
                Assert.Equal("a\0b", row["text_nul"]);
                Assert.Equal("AP8Qb3BhcXVl", row["blob_opaque"]);
                Assert.Equal("", row["blob_empty"]);
                Assert.Null(row["payload"]);
                Assert.Equal(1L, report.Rows[1]["flag"]);
                Assert.Equal("00123", report.Rows[1]["text_empty"]);
                Assert.Equal("AQI=", report.Rows[1]["payload"]);

                // The WPF grid binds a DataTable/DataView; exact decimals sort numerically
                // and display through their preserved invariant text.
                var table = report.ToDataTable();
                string amountKey = report.Columns.First(c => c.Key.EndsWith("dec_18_4", StringComparison.Ordinal)).Key;
                table.DefaultView.Sort = $"[{amountKey}] DESC";
                Assert.Equal("12345678901234.5678",
                    Decimal(table.DefaultView[0][amountKey]).Text);
                Assert.Equal(DBNull.Value, table.DefaultView[1][amountKey]);
                string bigKey = report.Columns.First(c => c.Key.EndsWith("dec_38_10", StringComparison.Ordinal)).Key;
                Assert.Equal("1234567890123456789012345678.1234567891",
                    Decimal(table.Rows[0][bigKey]).Text);

                var node = await service.NodeResultAsync(open.Handle);
                Assert.Equal("exact", node.ValueEncoding);
                Assert.Equal(2, node.RowCount);
                Assert.All(node.Columns, column => Assert.NotNull(column.Encoding));
                Assert.Equal("exact", (await service.NodeResultAsync(open.Handle, exact: true)).ValueEncoding);
                var positional = node.Rows[0];
                Assert.Equal(1L, positional[0]);
                Assert.Equal(long.MaxValue, positional[1]);
                Assert.Equal(long.MinValue, positional[2]);
                Assert.Equal(9007199254740993L, positional[3]);
                Assert.Equal(9007199254740991L, positional[4]);
                Assert.Equal(9007199254740992L, positional[5]);
                Assert.Equal(-9007199254740991L, positional[6]);
                Assert.Equal(-9007199254740992L, positional[7]);
                Assert.Equal("1234567890123456789012345678.1234567891", Decimal(positional[8]).Text);
                Assert.Equal("12345678901234.5678", Decimal(positional[9]).Text);
                Assert.Equal(0L, positional[10]);
                Assert.Equal("", positional[11]);
                Assert.Equal("a\0b", positional[12]);
                Assert.Equal("AP8Qb3BhcXVl", positional[13]);
                Assert.Equal("", positional[14]);
                Assert.Null(positional[15]);
                var summary = await service.NodeResultAsync(open.Handle, summary: true);
                Assert.False(string.IsNullOrEmpty(node.Generation));
                Assert.Equal(node.Generation, summary.Generation);
                Assert.Equal(node.Generation, refresh.Generation);

                // Explicit opt-out keeps the legacy v1 bytes; explicit exact on csv is refused.
                MadReport legacy = MadReport.Parse(await service.ExportAsync(open.Handle, "json", exact: false));
                Assert.Equal("mad.report/1", legacy.Format);
                await Assert.ThrowsAsync<NotSupportedException>(
                    () => service.ExportAsync(open.Handle, "csv", exact: true));
                await Assert.ThrowsAsync<NotSupportedException>(
                    () => service.ExportToPathAsync(open.Handle, "csv", Path.Combine(work, "exact-refused.csv"), exact: true));

                string outPath = Path.Combine(work, "exact-out.json");
                long bytes = await service.ExportToPathAsync(open.Handle, "json", outPath);
                Assert.True(bytes > 0);
                Assert.Equal("mad.report/2", MadReport.Parse(File.ReadAllText(outPath)).Format);
                string explicitOutPath = Path.Combine(work, "exact-explicit.json");
                Assert.True(await service.ExportToPathAsync(open.Handle, "json", explicitOutPath, exact: true) > 0);
                Assert.Equal("mad.report/2", MadReport.Parse(File.ReadAllText(explicitOutPath)).Format);
                string legacyOutPath = Path.Combine(work, "legacy-out.json");
                Assert.True(await service.ExportToPathAsync(open.Handle, "json", legacyOutPath, exact: false) > 0);
                Assert.Equal("mad.report/1", MadReport.Parse(File.ReadAllText(legacyOutPath)).Format);

                // The legacy node-result transport cannot encode the binary column; it fails explicitly.
                await Assert.ThrowsAsync<MadEngineException>(
                    () => service.NodeResultAsync(open.Handle, exact: false));
                // A refused legacy request does not corrupt or desynchronize the session.
                NodeResult afterRefusal = await service.NodeResultAsync(open.Handle);
                Assert.Equal("exact", afterRefusal.ValueEncoding);
                Assert.Equal(2, afterRefusal.RowCount);
                Assert.Equal(2, (await service.NodeResultAsync(open.Handle, exact: true)).RowCount);
            }
            else
            {
                // Older engine: operational over supported legacy values; explicit exact
                // requests are refused rather than silently downgraded.
                Assert.Equal("mad.report/1", report.Format);
                Assert.All(report.Columns, column => Assert.Null(column.Encoding));
                await Assert.ThrowsAsync<MadEngineException>(
                    () => service.ExportAsync(open.Handle, "json", exact: true));
                await Assert.ThrowsAsync<MadEngineException>(
                    () => service.ExportToPathAsync(open.Handle, "json", Path.Combine(work, "exact-refused.json"), exact: true));
                await Assert.ThrowsAsync<MadEngineException>(
                    () => service.NodeResultAsync(open.Handle, exact: true));
                string legacyOutPath = Path.Combine(work, "pinned-legacy-out.json");
                Assert.True(await service.ExportToPathAsync(open.Handle, "json", legacyOutPath, exact: false) > 0);
                Assert.Equal("mad.report/1", MadReport.Parse(File.ReadAllText(legacyOutPath)).Format);

                // The pinned Windows CI engine (f645c14d) emits malformed JSON for a legacy
                // node-result containing binary.  The production boundary must report a
                // structured, payload-free error of the exact contract type, and the
                // session must remain usable for the next request.
                MadEngineException malformed = await Assert.ThrowsAsync<MadEngineException>(
                    () => service.NodeResultAsync(open.Handle));
                Assert.Equal(-1, malformed.Code);
                Assert.Contains("malformed protocol response", malformed.Message);
                Assert.DoesNotContain("AP8Qb3BhcXVl", malformed.Message);
                Assert.DoesNotContain("12345678901234.5678", malformed.Message);
                NodeResult summaryAfter = await service.NodeResultAsync(open.Handle, summary: true, exact: false);
                Assert.Equal(2, summaryAfter.RowCount);
                Assert.Empty(summaryAfter.Rows);
                Assert.NotNull(await service.EngineInfoAsync());
                Assert.Equal("mad.report/1",
                    MadReport.Parse(await service.ExportAsync(open.Handle, "json", exact: false)).Format);
            }
        }
        finally
        {
            try { Directory.Delete(work, recursive: true); } catch { }
        }
    }

    [Fact]
    public async Task ElementNumericFormat_Setter_IsCapabilityGated()
    {
        await using var service = new EngineService();
        var open = await service.OpenAsync(MadPathResolver.DefaultDocument());
        EngineInfo? info = await service.EngineInfoAsync();
        bool advertised = info != null && info.Capabilities.Contains("set-element-numeric-format");
        if (!advertised)
        {
            await Assert.ThrowsAsync<NotSupportedException>(
                () => service.SetElementNumericFormatAsync(open.Handle, Array.Empty<long>(),
                    new NumericFormatContent(true, 2, "en_US")));
            return;
        }
        var layout = await service.LayoutModelAsync(open.Handle);
        var fieldElement = layout.Elements.FirstOrDefault(e => e.IsDataField);
        Assert.NotNull(fieldElement);
        var updated = await service.SetElementNumericFormatAsync(open.Handle, new[] { fieldElement!.Id },
            new NumericFormatContent(true, 4, "en_US"));
        var element = updated.Elements.First(e => e.Id == fieldElement.Id);
        Assert.Equal(new NumericFormatContent(true, 4, "en_US"), element.NumericFormat);
        // An unrelated edit preserves the stored format.
        var geometry = await service.SetElementGeometryAsync(open.Handle,
            new[] { new ElementGeometry(fieldElement.Id, fieldElement.X + 1, fieldElement.Y, fieldElement.W, fieldElement.H) });
        Assert.Equal(new NumericFormatContent(true, 4, "en_US"),
            geometry.Elements.First(e => e.Id == fieldElement.Id).NumericFormat);
        // Explicit null resets the stored format.
        var reset = await service.SetElementNumericFormatAsync(open.Handle, new[] { fieldElement.Id }, null);
        Assert.Equal(new NumericFormatContent(false, 0), reset.Elements.First(e => e.Id == fieldElement.Id).NumericFormat);
        // Invalid values are rejected before the engine call.
        await Assert.ThrowsAsync<ArgumentOutOfRangeException>(
            () => service.SetElementNumericFormatAsync(open.Handle, new[] { fieldElement.Id },
                new NumericFormatContent(true, 39, "en_US")));
        await Assert.ThrowsAsync<ArgumentException>(
            () => service.SetElementNumericFormatAsync(open.Handle, new[] { fieldElement.Id },
                new NumericFormatContent(true, 2, "en US")));
    }

    [Fact]
    public async Task DesignerDeleteUndo_RestoresUnrepresentedNumericFormat()
    {
        string work = Path.Combine(Path.GetTempPath(), $"mad-exact-undo-{Guid.NewGuid():N}");
        Directory.CreateDirectory(work);
        string sqlite = Path.Combine(work, "chinook.sqlite3");
        string mad = Path.Combine(work, "undo.mad");
        try
        {
            File.Copy(Path.Combine(MadPathResolver.RepoRoot(), "MADDesigner", "Resources",
                "Assets", "Samples.xcassets", "Data", "chinook.dataset", "chinook.sqlite3"), sqlite);
            await using var service = new EngineService();
            if (!await service.SupportsCapabilityAsync("set-element-numeric-format")) return;
            var open = await service.CreateAsync(mad, new ConnectionSpec(ConnectionDriver.Sqlite3,
                sqlite, null, null, null, null, null, null));
            var vm = new DesignerViewModel(service);
            await vm.LoadAsync(open.Handle, 0);
            long detail = vm.Sections.Single(s => s.Type == SectionType.Body).Id;
            await vm.AddElementAsync("label", detail, 10, 20);
            var label = vm.Elements.Single(e => e.IsLabel);
            await service.SetElementNumericFormatAsync(open.Handle, new[] { label.Id },
                new NumericFormatContent(true, 3, "fr_FR"));
            vm.SelectElement(label.Id, extend: false);
            await vm.ReloadAsync();
            Assert.Equal("3 decimal places (fr_FR)", vm.ElementNumericFormatSummary);
            vm.SelectElement(label.Id, extend: false);
            await vm.DeleteElementCommand.ExecuteAsync();
            Assert.Empty(vm.Elements);
            await vm.UndoAsync();
            var restored = vm.Elements.Single(e => e.IsLabel);
            Assert.Equal(new NumericFormatContent(true, 3, "fr_FR"), restored.NumericFormat);
            await vm.RedoAsync();
            Assert.Empty(vm.Elements);
            await vm.UndoAsync();
            var restoredAgain = vm.Elements.Single(e => e.IsLabel);
            Assert.Equal(new NumericFormatContent(true, 3, "fr_FR"), restoredAgain.NumericFormat);
        }
        finally
        {
            try { Directory.Delete(work, recursive: true); } catch { }
        }
    }
}
