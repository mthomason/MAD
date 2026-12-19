//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT

using System.IO;
using System.Security.Cryptography;
using Mad.Client;
using Mad.Designer.Windows.Engine;
using Mad.Designer.Windows.Infrastructure;
using Mad.Designer.Windows.Models;
using Mad.Designer.Windows.ViewModels;
using Xunit.Abstractions;

namespace Mad.Designer.Windows.Tests;

/// <summary>The WPF smoke test — the counterpart of <c>Mac/Tests/MADMacSmokeTest.m</c>, driven at
/// the view-model/service level rather than the pixels. Step 1 opens the London fixture,
/// refreshes 76 rows and exports the six pinned text formats, asserting the bytes match the
/// Mac/Linux pins in <c>Linux/README.md</c>. Step 2 creates a new document from the chinook
/// SQLite fixture, applies a SQL statement, adds report elements, refreshes, and exports
/// every Viewer format, including the binary PDF (checked by signature, not text).</summary>
[Collection("Engine")]
public sealed class SmokeTests
{
    private static readonly (string Format, long Bytes, string Sha256)[] LondonLegacyPins =
    {
        ("html", 73544, "02162afe9c16ee9c298cec4ad2dc3d9e2ec8dcc414a46df34265b17d8fd34f03"),
        ("html-flow", 67983, "6fb696dc77d8f78b9d5d1fb326ba58c213ea9e8f3d8a55698b6d9beffe6db6ae"),
        ("csv", 12538, "773f6215a5447f72d499282d337a5916b11f0f3b06cb4c5aec134db6f493cb21"),
        ("json", 64595, "569c6ee25223c51ecffd15923dd897e75c8362d72f4ece72f8dbeee3e9c8cdbc"),
        ("json-report", 130026, "7f00e0f20a93ead57cc3440c855202dee2370d28e9eedf39e971a4cf1b2422c6"),
        ("text", 40441, "7dcee96c45951fac0e0057094a6a142c90a88d6d88a1c03278b273f5140c6e49"),
    };

    /// <summary>On an engine advertising exact-values the JSON transports default to the
    /// exact v2 representation; the rendered text formats keep their pinned bytes.</summary>
    private static readonly (string Format, long Bytes, string Sha256)[] LondonExactPins =
    {
        ("html", 73544, "02162afe9c16ee9c298cec4ad2dc3d9e2ec8dcc414a46df34265b17d8fd34f03"),
        ("html-flow", 67983, "6fb696dc77d8f78b9d5d1fb326ba58c213ea9e8f3d8a55698b6d9beffe6db6ae"),
        ("csv", 12538, "773f6215a5447f72d499282d337a5916b11f0f3b06cb4c5aec134db6f493cb21"),
        ("json", 65193, "62a65c0dd137ccbad6d4a7d520be5942b39c217a60ee14d0ba18d5a22ad8ebb8"),
        ("json-report", 130624, "bb4c18965adc1811f85dd20807647169bd7ddf1700ce045d8ef9e872be815882"),
        ("text", 40441, "7dcee96c45951fac0e0057094a6a142c90a88d6d88a1c03278b273f5140c6e49"),
    };

    /// <summary>A real 1x1 transparent PNG, base64 — the bytes the image element carries.</summary>
    private const string OnePixelPngBase64 =
        "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==";

    private static readonly byte[] OnePixelPng = Convert.FromBase64String(OnePixelPngBase64);

    private readonly ITestOutputHelper _output;

    public SmokeTests(ITestOutputHelper output) => _output = output;

    [Fact]
    public async Task London_RefreshesAndExportsThePinnedBytes()
    {
        await using var engine = new EngineService();
        EngineInfo? info = await engine.EngineInfoAsync();
        var pins = info != null && info.Capabilities.Contains("exact-values") ? LondonExactPins : LondonLegacyPins;
        var document = new DocumentViewModel(engine);
        await document.OpenAsync(MadPathResolver.DefaultDocument());
        Assert.True(document.HasDocument);

        Assert.True(await document.RefreshAsync(), document.ErrorText);
        Assert.Equal(76, document.RowCount);
        Assert.Equal(5, document.Viewer.PageCount);
        _output.WriteLine("PASS: Opened & refreshed London.portable.mad (76 rows, 5 pages)");

        foreach ((string format, long expectedBytes, string expectedSha) in pins)
        {
            string path = Path.Combine(Path.GetTempPath(), $"mad-smoke-{Guid.NewGuid():N}.{ExtensionFor(format)}");
            try
            {
                document.Viewer.SelectedFormatIndex = FormatIndex(format);
                await document.Viewer.ExportAsync(path);

                Assert.True(File.Exists(path), $"the {format} export wrote no file");
                Assert.Equal(ViewerStatusKind.Success, document.Viewer.StatusKind);

                byte[] bytes = File.ReadAllBytes(path);
                string sha = Convert.ToHexString(SHA256.HashData(bytes)).ToLowerInvariant();
                _output.WriteLine($"PASS: Exported London as {format} ({bytes.Length} bytes, {sha})");

                Assert.Equal(expectedBytes, bytes.Length);
                Assert.Equal(expectedSha, sha);
            }
            finally
            {
                if (File.Exists(path)) File.Delete(path);
            }
        }

        await engine.ShutdownAsync();
    }

    [Fact]
    public async Task NewDocument_FromSqlite_AppliesSqlDesignsRefreshesAndExports()
    {
        string sqlite = CopyChinookToTemp();
        string madPath = Path.Combine(Path.GetTempPath(), $"mad-smoke-created-{Guid.NewGuid():N}.mad");
        try
        {
            await using var engine = new EngineService();
            var spec = new ConnectionSpec(ConnectionDriver.Sqlite3, sqlite, null, null, null, null, null, null);
            OpenResult created = await engine.CreateAsync(madPath, spec);

            var document = new DocumentViewModel(engine);
            await document.AdoptAsync(created, madPath);
            Assert.True(document.HasDocument);

            // Apply a SELECT with a WHERE clause, as the Mac smoke test does.
            const string sql = "SELECT Customer.FirstName, Customer.LastName, Customer.City FROM Customer WHERE Customer.Country = 'United Kingdom';";
            document.Query.SqlEditorText = sql;
            await document.Query.CompileAndApplySqlAsync();
            Assert.StartsWith("Applied:", document.Query.StatusText);
            _output.WriteLine("PASS: Created a document from chinook.sqlite3 and applied the SQL query");

            await document.Designer.ReloadAsync();
            long detail = document.Designer.Sections.Single(s => s.Type == SectionType.Body).Id;

            long label = await AddElementAsync(document.Designer, "label", detail, 12, 6);
            await document.Designer.SetElementContentAsync(label, new ElementContent(Text: "UK Customer:"));

            LayoutField? lastName = document.Designer.Fields.FirstOrDefault(f => f.Name == "LastName");
            Assert.NotNull(lastName);
            long dataField = await AddElementAsync(document.Designer, "data-field", detail, 140, 6);
            await document.Designer.SetElementContentAsync(dataField, new ElementContent(Field: lastName!.Id));

            long aggregate = await AddElementAsync(document.Designer, "aggregate", detail, 300, 6);
            await document.Designer.SetElementContentAsync(aggregate, new ElementContent(
                Field: lastName.Id,
                Function: (int)AggregateFunction.Count,
                Scope: (int)AggregateScope.Report));

            // The barcode element is part of the created document too: the engine
            // renders its symbol and the formats carry it.
            long barcode = await AddElementAsync(document.Designer, "barcode", detail, 460, 6);
            var barcodeElement = document.Designer.Elements.Single(e => e.Id == barcode);
            Assert.True(barcodeElement.IsBarcode, "the barcode element is in the layout");
            Assert.False(string.IsNullOrEmpty(barcodeElement.Barcode?.PreviewBase64),
                "the engine rendered no barcode preview");

            // An image element carries the chosen PNG through the store and the formats.
            long image = await AddElementAsync(document.Designer, "image", detail, 660, 6);
            await document.Designer.SetImageDataAsync(image, OnePixelPng);
            var imageElement = document.Designer.Elements.Single(e => e.Id == image);
            Assert.True(imageElement.IsImage, "the image element is in the layout");
            Assert.Equal(OnePixelPngBase64, imageElement.Image?.DataBase64);

            Assert.Equal(5, document.Designer.Elements.Count);
            _output.WriteLine("PASS: Added a static label, a data field, an aggregate, a barcode and an image");

            Assert.True(await document.RefreshAsync(), document.ErrorText);
            Assert.True(document.RowCount > 0, "the created document refreshed 0 rows");
            _output.WriteLine($"PASS: Refreshed the created document ({document.RowCount} rows, {document.Viewer.PageCount} pages)");

            for (int i = 0; i < ViewerViewModel.ExportFormats.Count; i++)
            {
                ViewerExportFormat format = ViewerViewModel.ExportFormats[i];
                string path = Path.Combine(Path.GetTempPath(), $"mad-smoke-created-{Guid.NewGuid():N}.{format.Extension}");
                try
                {
                    document.Viewer.SelectedFormatIndex = i;
                    await document.Viewer.ExportAsync(path);

                    Assert.True(File.Exists(path), $"the {format.Format} export wrote no file");
                    Assert.Equal(ViewerStatusKind.Success, document.Viewer.StatusKind);

                    if (format.Format == "pdf")
                    {
                        // PDF is binary, so it has no text to parse: check the signature and
                        // that the engine wrote a non-empty file through the path export.
                        byte[] bytes = File.ReadAllBytes(path);
                        Assert.True(bytes.Length > 0, "the pdf export wrote nothing");
                        Assert.Equal("%PDF-", System.Text.Encoding.ASCII.GetString(bytes, 0, 5));
                        _output.WriteLine($"PASS: Exported the created document as pdf ({bytes.Length} bytes)");
                        continue;
                    }

                    string content = File.ReadAllText(path);
                    Assert.False(string.IsNullOrWhiteSpace(content), $"the {format.Format} export wrote nothing");

                    if (format.Format == "json")
                    {
                        Assert.Equal(document.RowCount, MadReport.Parse(content).Rows.Count);
                    }
                    else if (format.Format == "html")
                    {
                        Assert.True(ViewerViewModel.CountPages(content) > 0, "the HTML export has no pages");
                        Assert.Contains("data:image/png;base64,", content);
                        Assert.Contains("alt=\"MAD-2026\"", content);
                        Assert.Contains("data:image/png;base64," + OnePixelPngBase64, content);
                    }
                    else if (format.Format == "json-report")
                    {
                        Assert.Contains("\"kind\": \"Barcode\"", content);
                        Assert.Contains("\"text\": \"MAD-2026\"", content);
                        Assert.Contains("\"kind\": \"Image\"", content);
                    }

                    _output.WriteLine($"PASS: Exported the created document as {format.Format} ({content.Length} chars)");
                }
                finally
                {
                    if (File.Exists(path)) File.Delete(path);
                }
            }
        }
        finally
        {
            if (File.Exists(sqlite)) File.Delete(sqlite);
            if (File.Exists(madPath)) File.Delete(madPath);
        }
    }

    private static async Task<long> AddElementAsync(DesignerViewModel designer, string kind, long section, double x, double y)
    {
        await designer.AddElementAsync(kind, section, x, y);
        return designer.Elements.Max(e => e.Id);
    }

    private static int FormatIndex(string format)
    {
        for (int i = 0; i < ViewerViewModel.ExportFormats.Count; i++)
        {
            if (ViewerViewModel.ExportFormats[i].Format == format) return i;
        }
        throw new ArgumentOutOfRangeException(nameof(format), format, "no such viewer export format");
    }

    private static string ExtensionFor(string format)
        => ViewerViewModel.ExportFormats[FormatIndex(format)].Extension;

    private static string CopyChinookToTemp()
    {
        string source = Path.Combine(MadPathResolver.RepoRoot(), "MADDesigner", "Resources", "Assets", "Samples.xcassets", "Data", "chinook.dataset", "chinook.sqlite3");
        string temp = Path.Combine(Path.GetTempPath(), $"mad-smoke-chinook-{Guid.NewGuid():N}.sqlite3");
        File.Copy(source, temp);
        return temp;
    }
}
