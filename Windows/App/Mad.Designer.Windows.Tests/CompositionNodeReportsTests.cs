//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT

using System.IO;
using System.Text.Json;
using Mad.Client;
using Mad.Designer.Windows.Engine;
using Mad.Designer.Windows.Infrastructure;
using Mad.Designer.Windows.Models;
using Mad.Designer.Windows.ViewModels;

namespace Mad.Designer.Windows.Tests;

/// <summary>Every node in a composition is a report: selecting one loads its own query schema,
/// its own Designer layout, and its own Viewer rows. A node with no elements shows a row grid
/// instead of a report page. A Standard Report keeps its document layout and its json-report;
/// a source drops json-report. These are the Windows acceptance cases for spec §0.</summary>
[Collection("Engine")]
public sealed class CompositionNodeReportsTests
{
    private static string FixturePath(string name)
        => Path.Combine(MadPathResolver.RepoRoot(), "Windows", "App", "Mad.Designer.Windows.Tests", "Fixtures", name);

    private static string CopyFixture(string name)
    {
        string temp = Path.Combine(Path.GetTempPath(), $"mad-node-{Guid.NewGuid():N}-{name}");
        File.Copy(FixturePath(name), temp);
        return temp;
    }

    private static ConnectionSpec Sqlite(string file)
        => new(ConnectionDriver.Sqlite3, file, null, null, null, null, null, null);

    /// <summary>A never-refreshed direct export refuses with the stable no-result
    /// category and reason, not an incidental missing-row-file error.</summary>
    private static void AssertNotRefreshedRefusal(MadEngineException exception, string context)
    {
        Assert.True(exception.Code == 5, $"{context}: expected export failure code 5, got {exception.Code}: {exception.Message}");
        Assert.True(exception.Reason == "not_refreshed",
            $"{context}: expected reason not_refreshed, got '{exception.Reason}': {exception.Message}");
        Assert.Contains("Refresh", exception.Message, StringComparison.OrdinalIgnoreCase);
    }

    private static void AssertNodeUnsupportedRefusal(MadEngineException exception, string context)
    {
        Assert.True(exception.Code == 5, $"{context}: expected export failure code 5, got {exception.Code}: {exception.Message}");
        Assert.True(exception.Reason == "node_unsupported",
            $"{context}: expected reason node_unsupported, got '{exception.Reason}': {exception.Message}");
        Assert.Contains("specific node", exception.Message, StringComparison.OrdinalIgnoreCase);
    }

    /// <summary>Builds a one-source composition from the invoices fixture: a standard report
    /// (its single query becomes the child), converted to a composition whose Result joins
    /// nothing yet. Returns the document and the two query ids.</summary>
    private static async Task<(OpenResult Created, long Root, long Child, string Mad)> BuildCompositionAsync(
        EngineService engine, string invoices, string mad)
    {
        OpenResult created = await engine.CreateAsync(mad, Sqlite(invoices));
        var info = await engine.DocumentInfoAsync(created.Handle);
        long single = info.Queries[0].Id;
        await engine.AddTableAsync(created.Handle, "invoices", single);

        DocumentInfo composed = await engine.ConvertAsync(created.Handle, "invoices");
        long root = composed.RootQuery;
        long child = composed.Queries.Single(q => !q.IsRoot).Id;
        return (created, root, child, mad);
    }

    private static async Task<long> BodySectionAsync(EngineService engine, int handle, long query)
    {
        LayoutModel layout = await engine.LayoutModelAsync(handle, query);
        return layout.Sections.Single(s => s.Type == SectionType.Body).Id;
    }

    [Fact]
    public async Task SelectingALeaf_ShowsItsLayoutAsHtml_AndTheResultReturnsToTheResult()
    {
        string invoices = CopyFixture("invoices.sqlite");
        string mad = Path.Combine(Path.GetTempPath(), $"mad-node-{Guid.NewGuid():N}.mad");
        try
        {
            await using var engine = new EngineService();
            var (created, root, child, _) = await BuildCompositionAsync(engine, invoices, mad);

            // Give the child leaf a layout: a static label in its detail band.
            long body = await BodySectionAsync(engine, created.Handle, child);
            await engine.AddElementAsync(created.Handle, "label", body, 16, 10, child);

            var document = new DocumentViewModel(engine);
            await document.AdoptAsync(created, mad);
            Assert.True(document.IsComposed);
            Assert.True(await document.RefreshAsync(), document.ErrorText);

            // Selecting the leaf loads its own layout and renders its HTML report.
            await document.SelectQueryAsync(child);

            Assert.Equal(child, document.Viewer.QueryId);
            Assert.Single(document.Designer.Elements);
            Assert.False(document.Designer.SelectedNodeComposing);
            Assert.NotEmpty(document.Query.SchemaTables);
            Assert.False(document.Viewer.IsRowGrid);
            Assert.NotNull(document.Viewer.PreviewHtml);
            Assert.Equal(3, document.Viewer.RowCount);

            // Selecting the Result returns every workspace to the Result.
            await document.SelectQueryAsync(root);

            Assert.Equal(root, document.Viewer.QueryId);
            Assert.True(document.Designer.SelectedNodeComposing);
            Assert.True(document.IsRootSelected);
        }
        finally
        {
            if (File.Exists(invoices)) File.Delete(invoices);
            if (File.Exists(mad)) File.Delete(mad);
        }
    }

    [Fact]
    public async Task ALayoutlessSource_ShowsARowGrid_NotAnError()
    {
        string invoices = CopyFixture("invoices.sqlite");
        string mad = Path.Combine(Path.GetTempPath(), $"mad-node-{Guid.NewGuid():N}.mad");
        try
        {
            await using var engine = new EngineService();
            var (created, root, child, _) = await BuildCompositionAsync(engine, invoices, mad);

            var document = new DocumentViewModel(engine);
            await document.AdoptAsync(created, mad);
            Assert.True(await document.RefreshAsync(), document.ErrorText);

            // The engine's own answer for the leaf, before the viewer presents it.
            var direct = await engine.NodeResultAsync(created.Handle, child);
            Assert.Equal(3, direct.RowCount);

            // Materializing the leaf's bands and setting the paper are the two calls
            // the viewer makes before it reads the node; neither may stale the result.
            await engine.LayoutModelAsync(created.Handle, child);
            var afterLayout = await engine.NodeResultAsync(created.Handle, child);
            Assert.Equal(3, afterLayout.RowCount);
            await engine.SetPaperSizeAsync(created.Handle, (int)PaperSize.Letter);
            var afterPaper = await engine.NodeResultAsync(created.Handle, child);
            Assert.Equal(3, afterPaper.RowCount);

            await document.SelectQueryAsync(child);

            Assert.True(document.Viewer.IsRowGrid, document.Viewer.StatusText);
            Assert.Null(document.Viewer.PreviewHtml);
            Assert.NotNull(document.Viewer.NodeRows);
            Assert.Equal(3, document.Viewer.NodeRows!.Count);
            Assert.Equal(3, document.Viewer.RowCount);
            Assert.NotEqual(ViewerStatusKind.Error, document.Viewer.StatusKind);

            // The Result, also layout-less after a convert from a layout-less report, grids too.
            await document.SelectQueryAsync(root);
            Assert.True(document.Viewer.IsRowGrid, document.Viewer.StatusText);
            Assert.Equal(3, document.Viewer.NodeRows!.Count);
        }
        finally
        {
            if (File.Exists(invoices)) File.Delete(invoices);
            if (File.Exists(mad)) File.Delete(mad);
        }
    }

    [Fact]
    public async Task AStandardReportWithALayout_KeepsItsDocumentLayout()
    {
        string invoices = CopyFixture("invoices.sqlite");
        string mad = Path.Combine(Path.GetTempPath(), $"mad-node-{Guid.NewGuid():N}.mad");
        try
        {
            await using var engine = new EngineService();
            OpenResult created = await engine.CreateAsync(mad, Sqlite(invoices));
            long single = (await engine.DocumentInfoAsync(created.Handle)).Queries[0].Id;
            await engine.AddTableAsync(created.Handle, "invoices", single);

            // A data field (not a static label) makes the report's active-field SELECT non-empty,
            // which the engine's export compiles.
            LayoutModel initial = await engine.LayoutModelAsync(created.Handle, single);
            long body = initial.Sections.Single(s => s.Type == SectionType.Body).Id;
            LayoutModel withElement = await engine.AddElementAsync(created.Handle, "data-field", body, 16, 10);
            long element = withElement.Elements.MaxBy(e => e.Id)!.Id;
            await engine.SetElementContentAsync(created.Handle, element,
                new ElementContent(Field: initial.Fields.First().Id));

            // Passing the single query id is equivalent to omitting it: the report root.
            LayoutModel documentLayout = await engine.LayoutModelAsync(created.Handle);
            LayoutModel queryLayout = await engine.LayoutModelAsync(created.Handle, single);
            Assert.Equal(documentLayout.Elements.Count, queryLayout.Elements.Count);
            Assert.Equal(documentLayout.Sections.Count, queryLayout.Sections.Count);
            Assert.True(documentLayout.Elements.Count > 0, "the standard report kept its element");

            // describe still works with the report's single query. Without a query it answers
            // the layout's columns (none here); with it, the query's own fields and schema.
            // Both must see the same one-database schema, and the query must expose fields.
            DescribeResult documentDescribe = await engine.DescribeAsync(created.Handle);
            DescribeResult queryDescribe = await engine.DescribeAsync(created.Handle, single);
            Assert.Equal(documentDescribe.Tables.Count, queryDescribe.Tables.Count);
            Assert.NotEmpty(queryDescribe.Columns);

            // A clean first use has no exportable result: direct rendered exports refuse
            // before a refresh (the same stable category for every format), rather than
            // rendering an empty report or reporting an incidental missing row file.
            foreach ((string format, long? target) in new (string, long?)[]
                     {
                         ("html", null), ("html", single),
                         ("json-report", null), ("json-report", single),
                     })
            {
                var refusal = await Assert.ThrowsAsync<MadEngineException>(
                    () => engine.ExportAsync(created.Handle, format, target));
                AssertNotRefreshedRefusal(refusal, $"{format} before refresh");
            }

            // The explicit refresh is the execution that makes the result exportable.
            RefreshResult refresh = await engine.RefreshAsync(created.Handle);
            Assert.Equal(3, refresh.RowCount);

            string html = await engine.ExportAsync(created.Handle, "html");
            Assert.NotEmpty(html);
            Assert.Contains("<div class=\"page\"", html);
            Assert.Contains("data-kind=\"LabelDynamic\"", html);
            string queryHTML = await engine.ExportAsync(created.Handle, "html", single);
            Assert.NotEmpty(queryHTML);
            Assert.Contains("<div class=\"page\"", queryHTML);

            // json-report still works for a Standard Report, with and without the query,
            // and carries the refreshed rows plus the rendered report structure.
            string jsonReport = await engine.ExportAsync(created.Handle, "json-report");
            using (JsonDocument parsed = JsonDocument.Parse(jsonReport))
            {
                Assert.Equal(3, parsed.RootElement.GetProperty("query").GetProperty("rowCount").GetInt32());
                Assert.Equal(3, parsed.RootElement.GetProperty("rows").GetArrayLength());
                Assert.True(parsed.RootElement.GetProperty("report").GetProperty("pages").GetArrayLength() > 0);
            }
            string queryReport = await engine.ExportAsync(created.Handle, "json-report", single);
            using (JsonDocument parsed = JsonDocument.Parse(queryReport))
            {
                Assert.Equal(3, parsed.RootElement.GetProperty("query").GetProperty("rowCount").GetInt32());
                Assert.Equal(3, parsed.RootElement.GetProperty("rows").GetArrayLength());
            }
        }
        finally
        {
            if (File.Exists(invoices)) File.Delete(invoices);
            if (File.Exists(mad)) File.Delete(mad);
        }
    }

    [Fact]
    public async Task AStandardReportWithoutElements_ShowsTheRowGrid()
    {
        string invoices = CopyFixture("invoices.sqlite");
        string mad = Path.Combine(Path.GetTempPath(), $"mad-node-{Guid.NewGuid():N}.mad");
        try
        {
            await using var engine = new EngineService();
            OpenResult created = await engine.CreateAsync(mad, Sqlite(invoices));
            long single = (await engine.DocumentInfoAsync(created.Handle)).Queries[0].Id;
            await engine.AddTableAsync(created.Handle, "invoices", single);

            // A report must reference a field to refresh (the engine compiles an active-field
            // SELECT), so author one data field first: the refresh publishes the rows.
            LayoutModel layout = await engine.LayoutModelAsync(created.Handle, single);
            long body = layout.Sections.Single(s => s.Type == SectionType.Body).Id;
            LayoutModel withElement = await engine.AddElementAsync(created.Handle, "data-field", body, 16, 10, single);
            long element = withElement.Elements.MaxBy(e => e.Id)!.Id;
            await engine.SetElementContentAsync(created.Handle, element,
                new ElementContent(Field: layout.Fields.First().Id), single);

            var document = new DocumentViewModel(engine);
            await document.AdoptAsync(created, mad);
            Assert.True(await document.RefreshAsync(), document.ErrorText);
            Assert.False(document.Viewer.IsRowGrid); // an element means an HTML report

            // Remove the only element: the layout is now empty, but the result stays published,
            // so the Viewer shows the retained rows as a grid rather than an empty report.
            await engine.RemoveElementsAsync(created.Handle, new[] { element }, single);
            await document.Designer.LoadAsync(created.Handle, single);
            Assert.Empty(document.Designer.Elements);

            await document.Viewer.RenderAsync(document.Designer.Elements.Count > 0);

            Assert.True(document.Viewer.IsRowGrid);
            Assert.Null(document.Viewer.PreviewHtml);
            Assert.Equal(3, document.Viewer.NodeRows!.Count);
            Assert.Equal(3, document.Viewer.RowCount);
        }
        finally
        {
            if (File.Exists(invoices)) File.Delete(invoices);
            if (File.Exists(mad)) File.Delete(mad);
        }
    }

    [Fact]
    public async Task JsonReport_IsUnavailableForASource_AndAvailableForAStandardReport()
    {
        string invoices = CopyFixture("invoices.sqlite");
        string mad = Path.Combine(Path.GetTempPath(), $"mad-node-{Guid.NewGuid():N}.mad");
        try
        {
            await using var engine = new EngineService();
            var (created, root, child, _) = await BuildCompositionAsync(engine, invoices, mad);

            // A source is not the report root: the engine refuses its json-report with
            // the node restriction before any result exists.
            var exception = await Assert.ThrowsAsync<MadEngineException>(
                () => engine.ExportAsync(created.Handle, "json-report", child));
            AssertNodeUnsupportedRefusal(exception, "child json-report before refresh");

            // The document-level (root) json-report has no result to export before refresh.
            var rootRefusal = await Assert.ThrowsAsync<MadEngineException>(
                () => engine.ExportAsync(created.Handle, "json-report"));
            AssertNotRefreshedRefusal(rootRefusal, "root json-report before refresh");

            // The Viewer's export list follows the selection's report-root identity.
            var document = new DocumentViewModel(engine);
            await document.AdoptAsync(created, mad);
            Assert.True(await document.RefreshAsync(), document.ErrorText);

            // The node restriction is still the reason after a real refresh: it is not
            // confused with missing data before or after the result exists.
            var childAfterRefresh = await Assert.ThrowsAsync<MadEngineException>(
                () => engine.ExportAsync(created.Handle, "json-report", child));
            AssertNodeUnsupportedRefusal(childAfterRefresh, "child json-report after refresh");

            // The document-level (root) json-report works after the explicit refresh.
            string rootReport = await engine.ExportAsync(created.Handle, "json-report");
            using (JsonDocument parsed = JsonDocument.Parse(rootReport))
            {
                Assert.Equal(3, parsed.RootElement.GetProperty("query").GetProperty("rowCount").GetInt32());
                Assert.Equal(3, parsed.RootElement.GetProperty("rows").GetArrayLength());
            }

            Assert.True(document.Viewer.IsNodeReportRoot);
            Assert.Contains(document.Viewer.AvailableExportFormats, f => f.Format == "json-report");

            await document.SelectQueryAsync(child);
            Assert.False(document.Viewer.IsNodeReportRoot);
            Assert.DoesNotContain(document.Viewer.AvailableExportFormats, f => f.Format == "json-report");

            await document.SelectQueryAsync(root);
            Assert.True(document.Viewer.IsNodeReportRoot);
            Assert.Contains(document.Viewer.AvailableExportFormats, f => f.Format == "json-report");
        }
        finally
        {
            if (File.Exists(invoices)) File.Delete(invoices);
            if (File.Exists(mad)) File.Delete(mad);
        }
    }

    [Fact]
    public async Task ZeroRowReport_ExportsNormally_UnlikeACleanFirstUse()
    {
        string invoices = CopyFixture("invoices-empty.sqlite");
        string mad = Path.Combine(Path.GetTempPath(), $"mad-node-{Guid.NewGuid():N}.mad");
        try
        {
            await using var engine = new EngineService();
            OpenResult created = await engine.CreateAsync(mad, Sqlite(invoices));
            long single = (await engine.DocumentInfoAsync(created.Handle)).Queries[0].Id;
            await engine.AddTableAsync(created.Handle, "invoices", single);

            LayoutModel layout = await engine.LayoutModelAsync(created.Handle, single);
            long body = layout.Sections.Single(s => s.Type == SectionType.Body).Id;
            LayoutModel withElement = await engine.AddElementAsync(created.Handle, "data-field", body, 16, 10);
            long element = withElement.Elements.MaxBy(e => e.Id)!.Id;
            await engine.SetElementContentAsync(created.Handle, element,
                new ElementContent(Field: layout.Fields.First().Id));

            var before = await Assert.ThrowsAsync<MadEngineException>(
                () => engine.ExportAsync(created.Handle, "json-report"));
            AssertNotRefreshedRefusal(before, "zero-row report before refresh");

            RefreshResult refresh = await engine.RefreshAsync(created.Handle);
            Assert.Equal(0, refresh.RowCount);

            string json = await engine.ExportAsync(created.Handle, "json");
            using (JsonDocument parsed = JsonDocument.Parse(json))
            {
                Assert.Equal(0, parsed.RootElement.GetProperty("query").GetProperty("rowCount").GetInt32());
                Assert.Equal(0, parsed.RootElement.GetProperty("rows").GetArrayLength());
                Assert.True(parsed.RootElement.GetProperty("columns").GetArrayLength() > 0);
            }

            string report = await engine.ExportAsync(created.Handle, "json-report");
            using (JsonDocument parsed = JsonDocument.Parse(report))
            {
                Assert.Equal(0, parsed.RootElement.GetProperty("query").GetProperty("rowCount").GetInt32());
                Assert.Equal(0, parsed.RootElement.GetProperty("rows").GetArrayLength());
                Assert.True(parsed.RootElement.GetProperty("report").GetProperty("pages").GetArrayLength() > 0);
            }

            string html = await engine.ExportAsync(created.Handle, "html");
            Assert.Contains("<div class=\"page\"", html);
            string csv = await engine.ExportAsync(created.Handle, "csv");
            string[] lines = csv.Split("\r\n");
            Assert.Equal(2, lines.Length);
            Assert.False(string.IsNullOrWhiteSpace(lines[0]));
        }
        finally
        {
            if (File.Exists(invoices)) File.Delete(invoices);
            if (File.Exists(mad)) File.Delete(mad);
        }
    }

    [Fact]
    public async Task ExportBeforeRefresh_DoesNotOpenTheSource_AndRefreshIsThePositiveControl()
    {
        string invoices = CopyFixture("invoices.sqlite");
        string mad = Path.Combine(Path.GetTempPath(), $"mad-node-{Guid.NewGuid():N}.mad");
        string tracePath = Path.Combine(Path.GetTempPath(), $"mad-node-trace-{Guid.NewGuid():N}.tsv");
        string? previousTrace = Environment.GetEnvironmentVariable("MAD_CLI_TEST_TRACE");
        File.WriteAllText(tracePath, "");
        Environment.SetEnvironmentVariable("MAD_CLI_TEST_TRACE", tracePath);
        try
        {
            await using var engine = new EngineService();
            OpenResult created = await engine.CreateAsync(mad, Sqlite(invoices));
            long single = (await engine.DocumentInfoAsync(created.Handle)).Queries[0].Id;
            await engine.AddTableAsync(created.Handle, "invoices", single);
            LayoutModel layout = await engine.LayoutModelAsync(created.Handle, single);
            long body = layout.Sections.Single(s => s.Type == SectionType.Body).Id;
            LayoutModel withElement = await engine.AddElementAsync(created.Handle, "data-field", body, 16, 10);
            long element = withElement.Elements.MaxBy(e => e.Id)!.Id;
            await engine.SetElementContentAsync(created.Handle, element,
                new ElementContent(Field: layout.Fields.First().Id));

            File.WriteAllText(tracePath, "");
            var refusal = await Assert.ThrowsAsync<MadEngineException>(
                () => engine.ExportAsync(created.Handle, "html"));
            AssertNotRefreshedRefusal(refusal, "cold export");
            string trace = File.ReadAllText(tracePath);
            Assert.DoesNotContain("source-open", trace, StringComparison.Ordinal);
            Assert.DoesNotContain("secret-acquire", trace, StringComparison.Ordinal);

            File.WriteAllText(tracePath, "");
            RefreshResult refresh = await engine.RefreshAsync(created.Handle);
            Assert.Equal(3, refresh.RowCount);
            trace = File.ReadAllText(tracePath);
            Assert.Contains("source-open", trace, StringComparison.Ordinal);

            File.WriteAllText(tracePath, "");
            string html = await engine.ExportAsync(created.Handle, "html");
            Assert.NotEmpty(html);
            Assert.DoesNotContain("source-open", File.ReadAllText(tracePath), StringComparison.Ordinal);
        }
        finally
        {
            Environment.SetEnvironmentVariable("MAD_CLI_TEST_TRACE", previousTrace);
            try { if (File.Exists(tracePath)) File.Delete(tracePath); } catch { /* test cleanup */ }
            if (File.Exists(invoices)) File.Delete(invoices);
            if (File.Exists(mad)) File.Delete(mad);
        }
    }

    [Fact]
    public async Task DesignerUndo_IsClearedOnlyWhenTheSelectedNodeChanges()
    {
        string invoices = CopyFixture("invoices.sqlite");
        string mad = Path.Combine(Path.GetTempPath(), $"mad-node-{Guid.NewGuid():N}.mad");
        try
        {
            await using var engine = new EngineService();
            var (created, root, child, _) = await BuildCompositionAsync(engine, invoices, mad);

            var designer = new DesignerViewModel(engine);
            await designer.LoadAsync(created.Handle, child);
            await designer.AddLabelCommand.ExecuteAsync();
            Assert.True(designer.CanUndo, "adding an element records an undoable edit");

            // Reloading the same node keeps its history.
            await designer.LoadAsync(created.Handle, child);
            Assert.True(designer.CanUndo);

            // Switching nodes discards it, so an edit is never replayed against another node.
            await designer.LoadAsync(created.Handle, root);
            Assert.False(designer.CanUndo);
        }
        finally
        {
            if (File.Exists(invoices)) File.Delete(invoices);
            if (File.Exists(mad)) File.Delete(mad);
        }
    }
}
