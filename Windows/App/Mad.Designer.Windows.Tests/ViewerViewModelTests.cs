//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT

using System.IO;
using Mad.Designer.Windows.Engine;
using Mad.Designer.Windows.Infrastructure;
using Mad.Designer.Windows.Models;
using Mad.Designer.Windows.ViewModels;

namespace Mad.Designer.Windows.Tests;

/// <summary>The Viewer view model's engine-free behaviour — the status-line grammar, the export
/// format catalogue, page counting from the engine's HTML, zoom, and page navigation.</summary>
public sealed class ViewerViewModelTests
{
    [Fact]
    public void StatusMessage_PluralizesPagesAndRows()
    {
        Assert.Equal("Rendered 0 pages from 0 report rows.", ViewerViewModel.StatusMessage(0, 0));
        Assert.Equal("Rendered 1 page from 1 report row.", ViewerViewModel.StatusMessage(1, 1));
        Assert.Equal("Rendered 3 pages from 42 report rows.", ViewerViewModel.StatusMessage(3, 42));
        Assert.Equal("Rendered 1 page from 76 report rows.", ViewerViewModel.StatusMessage(1, 76));
        Assert.Equal("Rendered 5 pages from 1 report row.", ViewerViewModel.StatusMessage(5, 1));
    }

    [Fact]
    public void StatusMessage_UsesCurrentCultureGrouping()
    {
        string pages = 1234.ToString("N0");
        string rows = 1234567.ToString("N0");
        Assert.Equal($"Rendered {pages} pages from {rows} report rows.", ViewerViewModel.StatusMessage(1234, 1234567));
        Assert.DoesNotContain("cached", ViewerViewModel.StatusMessage(1, 76));
    }

    [Fact]
    public void ExportFormats_AreTheSevenAvailableOnWindows_PdfFirst()
    {
        Assert.Equal(
            new[] { "pdf", "html", "html-flow", "csv", "json", "json-report", "text" },
            ViewerViewModel.ExportFormats.Select(f => f.Format).ToArray());

        var byFormat = ViewerViewModel.ExportFormats.ToDictionary(f => f.Format, f => f.Extension);
        Assert.Equal("pdf", byFormat["pdf"]);
        Assert.Equal("html", byFormat["html"]);
        Assert.Equal("html", byFormat["html-flow"]);
        Assert.Equal("csv", byFormat["csv"]);
        Assert.Equal("json", byFormat["json"]);
        Assert.Equal("json", byFormat["json-report"]);
        Assert.Equal("txt", byFormat["text"]);

        // The Mac's order puts PDF first.
        Assert.Equal("PDF Document (.pdf)", ViewerViewModel.ExportFormats[0].Title);
        Assert.Equal("HTML Page (.html)", ViewerViewModel.ExportFormats[1].Title);
        Assert.Equal("Plain Text (.txt)", ViewerViewModel.ExportFormats[^1].Title);
    }

    [Fact]
    public void PaperOptions_AreLetterLegalA4_AndLetterIsTheDefault()
    {
        Assert.Equal(
            new[] { (int)PaperSize.Letter, (int)PaperSize.Legal, (int)PaperSize.A4 },
            ViewerViewModel.PaperOptions.Select(p => p.Type).ToArray());

        var vm = new ViewerViewModel(new EngineService());
        Assert.Equal(0, vm.SelectedPaperIndex);
        Assert.Equal((int)PaperSize.Letter, vm.SelectedPaperType);
        Assert.Equal((int)PaperSize.Letter, vm.RenderedPaperType);
        Assert.Equal("Rendered Page Size: US Letter", vm.PaperStatusText);
    }

    [Fact]
    public void NotYetLoaded_StatusIsNeutral()
    {
        var vm = new ViewerViewModel(new EngineService());

        Assert.Equal(ViewerStatusKind.Neutral, vm.StatusKind);
        Assert.Equal(
            "Not yet refreshed. Click “Refresh” to query the database and render the report.",
            vm.StatusText);
        Assert.Equal(0, vm.PageCount);
        Assert.Equal(0, vm.CurrentPage);
        Assert.Equal("Page 0 of 0", vm.PageLabel);
        Assert.Null(vm.PreviewHtml);
    }

    [Fact]
    public void SetRenderedHtml_CountsPages_AndReportsSuccess()
    {
        var vm = new ViewerViewModel(new EngineService());

        vm.SetRenderedHtml(BuildHtml(3), rowCount: 42);

        Assert.Equal(3, vm.PageCount);
        Assert.Equal(1, vm.CurrentPage);
        Assert.Equal("Page 1 of 3", vm.PageLabel);
        Assert.Equal(42, vm.RowCount);
        Assert.Equal("Rendered 3 pages from 42 report rows.", vm.StatusText);
        Assert.Equal(ViewerStatusKind.Success, vm.StatusKind);
        Assert.NotNull(vm.PreviewHtml);
        Assert.True(vm.CanGoNext);
        Assert.False(vm.CanGoPrevious);
    }

    [Fact]
    public void CountPages_IgnoresTheStylesheetUsesOfThePageClass()
    {
        const string html = """
            <style>.page { position: relative } .page:first-of-type { break-before: auto }</style>
            <body>
            <div class="page" data-index="0" style="width: 612pt"></div>
            <div class="page" data-index="1" style="width: 612pt"></div>
            </body>
            """;

        Assert.Equal(2, ViewerViewModel.CountPages(html));
        Assert.Equal(0, ViewerViewModel.CountPages("<html><body>no pages</body></html>"));
    }

    [Fact]
    public void Zoom_StepsClampsAndResets()
    {
        var vm = new ViewerViewModel(new EngineService());
        Assert.Equal(1.0, vm.Zoom);
        Assert.Equal("100%", vm.ZoomText);

        vm.ZoomInCommand.Execute(null);
        Assert.Equal(1.25, vm.Zoom, 6);
        Assert.Equal("125%", vm.ZoomText);

        for (int i = 0; i < 20; i++) vm.ZoomInCommand.Execute(null);
        Assert.Equal(4.0, vm.Zoom, 6);

        vm.ResetZoomCommand.Execute(null);
        Assert.Equal(1.0, vm.Zoom, 6);

        for (int i = 0; i < 20; i++) vm.ZoomOutCommand.Execute(null);
        Assert.Equal(0.25, vm.Zoom, 6);
    }

    [Fact]
    public void Navigation_StepsWithinBounds()
    {
        var vm = new ViewerViewModel(new EngineService());
        vm.SetRenderedHtml(BuildHtml(3), rowCount: 10);

        Assert.False(vm.PreviousPageCommand.CanExecute(null));
        Assert.True(vm.NextPageCommand.CanExecute(null));

        vm.NextPageCommand.Execute(null);
        vm.NextPageCommand.Execute(null);
        Assert.Equal(3, vm.CurrentPage);
        Assert.Equal("Page 3 of 3", vm.PageLabel);
        Assert.True(vm.PreviousPageCommand.CanExecute(null));
        Assert.False(vm.NextPageCommand.CanExecute(null));

        vm.PreviousPageCommand.Execute(null);
        Assert.Equal(2, vm.CurrentPage);
    }

    [Fact]
    public async Task Export_AfterAFailedRefresh_LeavesTheErrorAndWritesNothing()
    {
        var vm = new ViewerViewModel(new EngineService());
        string path = Path.Combine(Path.GetTempPath(), $"mad-viewer-failed-{Guid.NewGuid():N}.html");
        await vm.LoadAsync(0, 0,() =>
        {
            vm.ReportRefreshFailed("the database is unreachable");
            return Task.FromResult(false);
        });

        try
        {
            await vm.ExportAsync(path);

            Assert.False(File.Exists(path), "a failed refresh must not export a file");
            Assert.Equal(ViewerStatusKind.Error, vm.StatusKind);
            Assert.Equal("the database is unreachable", vm.StatusText);
        }
        finally
        {
            if (File.Exists(path)) File.Delete(path);
        }
    }

    [Fact]
    public async Task Export_OnFailure_ClearsTheExportingStateAndLeavesTheTargetAlone()
    {
        // An engine path that does not exist fails the export without needing the engine:
        // the PDF branch (the catalogue's first format) fails inside ApplyRenderedPaperAsync.
        string missing = Path.Combine(Path.GetTempPath(), $"mad-missing-{Guid.NewGuid():N}.exe");
        var vm = new ViewerViewModel(new EngineService(madExe: missing));
        await vm.LoadAsync(0, 0,() => Task.FromResult(true));
        vm.SetRenderedHtml(BuildHtml(1), rowCount: 1);

        string existing = Path.Combine(Path.GetTempPath(), $"mad-viewer-existing-{Guid.NewGuid():N}.pdf");
        string fresh = Path.Combine(Path.GetTempPath(), $"mad-viewer-fresh-{Guid.NewGuid():N}.pdf");
        await File.WriteAllTextAsync(existing, "existing report");
        try
        {
            await vm.ExportAsync(existing);

            Assert.False(vm.IsExporting, "the exporting state must clear on failure");
            Assert.Equal(ViewerStatusKind.Error, vm.StatusKind);
            Assert.True(File.Exists(existing), "a failed export must not delete the user's existing file");
            Assert.Equal("existing report", await File.ReadAllTextAsync(existing));

            await vm.ExportAsync(fresh);

            Assert.False(vm.IsExporting);
            Assert.False(File.Exists(fresh), "a failed export must not leave a partial file");
        }
        finally
        {
            if (File.Exists(existing)) File.Delete(existing);
            if (File.Exists(fresh)) File.Delete(fresh);
        }
    }

    [Fact]
    public async Task Export_SelectionChangeWhileFinishing_CancelsAndPreservesTheTarget()
    {
        var vm = new ViewerViewModel(new EngineService());
        var entered = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
        var release = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
        await vm.LoadAsync(0, 1, () => Task.FromResult(true),
            async _ => { entered.TrySetResult(); await release.Task; });
        vm.SetRenderedHtml(BuildHtml(1), rowCount: 1);
        vm.SetGeneration("reviewed-generation", null);
        vm.SelectedFormatIndex = 1; // HTML, a text export path
        string target = Path.Combine(Path.GetTempPath(), $"mad-viewer-stale-{Guid.NewGuid():N}.html");
        await File.WriteAllTextAsync(target, "keep me");
        try
        {
            Task export = vm.ExportAsync(target);
            await entered.Task;
            vm.QueryId = 2; // the user selects another node while the export is in flight
            release.SetResult();
            await export;

            Assert.Equal("keep me", await File.ReadAllTextAsync(target));
            Assert.Equal(ViewerStatusKind.Error, vm.StatusKind);
            Assert.Equal(Localizer.Get("Viewer.ExportCancelled"), vm.StatusText);
            Assert.False(vm.IsExporting);
            Assert.Empty(Directory.GetFiles(Path.GetDirectoryName(target)!,
                                            Path.GetFileName(target) + ".*.part"));
        }
        finally
        {
            if (File.Exists(target)) File.Delete(target);
        }
    }

    [Fact]
    public async Task Export_ReviewedGenerationWithoutPreview_DoesNotRefresh()
    {
        string missing = Path.Combine(Path.GetTempPath(), $"mad-missing-{Guid.NewGuid():N}.exe");
        var vm = new ViewerViewModel(new EngineService(madExe: missing));
        int refreshes = 0;
        await vm.LoadAsync(0, 0, () => { refreshes++; return Task.FromResult(true); },
                           _ => Task.CompletedTask);
        vm.SetGeneration("reviewed-generation", null); // reviewed, but no preview/rows loaded
        vm.SelectedFormatIndex = 3; // CSV
        string target = Path.Combine(Path.GetTempPath(), $"mad-viewer-reviewed-{Guid.NewGuid():N}.csv");
        await File.WriteAllTextAsync(target, "existing data");
        try
        {
            await vm.ExportAsync(target);

            Assert.Equal(0, refreshes);
            Assert.Equal("existing data", await File.ReadAllTextAsync(target));
            Assert.Equal(ViewerStatusKind.Error, vm.StatusKind);
        }
        finally
        {
            if (File.Exists(target)) File.Delete(target);
        }
    }

    [Fact]
    public async Task Export_NonPdfFailure_PreservesAnExistingTarget()
    {
        string missing = Path.Combine(Path.GetTempPath(), $"mad-missing-{Guid.NewGuid():N}.exe");
        var vm = new ViewerViewModel(new EngineService(madExe: missing));
        await vm.LoadAsync(0, 0, () => Task.FromResult(true), _ => Task.CompletedTask);
        vm.SetRenderedHtml(BuildHtml(1), rowCount: 1);
        vm.SelectedFormatIndex = 3; // CSV (a directly written text format)
        string target = Path.Combine(Path.GetTempPath(), $"mad-viewer-nonpdf-{Guid.NewGuid():N}.csv");
        await File.WriteAllTextAsync(target, "existing csv");
        try
        {
            await vm.ExportAsync(target);

            Assert.Equal("existing csv", await File.ReadAllTextAsync(target));
            Assert.Equal(ViewerStatusKind.Error, vm.StatusKind);
            Assert.False(vm.IsExporting);
            Assert.Empty(Directory.GetFiles(Path.GetDirectoryName(target)!,
                                            Path.GetFileName(target) + ".*.part"));
        }
        finally
        {
            if (File.Exists(target)) File.Delete(target);
        }
    }

    [Fact]
    public async Task Print_WithARenderedPreview_RaisesAPrintRequest()
    {
        var vm = new ViewerViewModel(new EngineService());
        await vm.LoadAsync(0, 0,() => Task.FromResult(true));
        vm.SetRenderedHtml(BuildHtml(2), rowCount: 10);

        int requests = 0;
        vm.PrintRequested += (_, _) => requests++;
        vm.PrintCommand.Execute(null);

        Assert.Equal(1, requests);
    }

    [Fact]
    public async Task Print_WhenNothingIsRendered_RefreshesFirst()
    {
        var vm = new ViewerViewModel(new EngineService());
        int refreshes = 0;
        await vm.LoadAsync(0, 0,() =>
        {
            refreshes++;
            vm.SetRenderedHtml(BuildHtml(1), rowCount: 1);
            return Task.FromResult(true);
        });

        int requests = 0;
        vm.PrintRequested += (_, _) => requests++;
        vm.PrintCommand.Execute(null);
        await Task.Yield();
        await Task.Delay(50); // the command runs the refresh on the dispatcher-free thread pool path

        Assert.Equal(1, refreshes);
        Assert.Equal(1, requests);
    }

    [Fact]
    public void AvailableExportFormats_DropsJsonReportOnlyForANonRootSource()
    {
        var vm = new ViewerViewModel(new EngineService());
        Assert.Contains(vm.AvailableExportFormats, f => f.Format == "json-report");
        Assert.Equal(7, vm.AvailableExportFormats.Count);

        vm.IsNodeReportRoot = false;
        Assert.DoesNotContain(vm.AvailableExportFormats, f => f.Format == "json-report");
        Assert.Equal(6, vm.AvailableExportFormats.Count);

        vm.IsNodeReportRoot = true;
        Assert.Contains(vm.AvailableExportFormats, f => f.Format == "json-report");
        Assert.Equal(7, vm.AvailableExportFormats.Count);
    }

    [Fact]
    public void IsNodeReportRoot_ClampsTheSelectedIndexIntoTheShorterList()
    {
        var vm = new ViewerViewModel(new EngineService());
        vm.SelectedFormatIndex = ViewerViewModel.ExportFormats.Count - 1; // the last, "text"
        Assert.Equal(6, vm.SelectedFormatIndex);

        vm.IsNodeReportRoot = false; // a source offers six formats

        Assert.Equal(5, vm.SelectedFormatIndex);
        Assert.True(vm.SelectedFormatIndex < vm.AvailableExportFormats.Count);
        Assert.NotEqual("json-report", vm.SelectedFormat.Format);
    }

    [Fact]
    public void SetNodeRows_ShowsTheGridAndReportsTheRowCount()
    {
        var vm = new ViewerViewModel(new EngineService());
        var node = new NodeResult(7, "payments", 2,
            new[]
            {
                new NodeResultColumn("payment_id", "Payment", "payments", "INTEGER"),
                new NodeResultColumn("amount", "Amount", "payments", "REAL"),
            },
            new IReadOnlyList<object?>[]
            {
                new object?[] { 1m, 40m },
                new object?[] { 2m, 60m },
            });

        vm.SetNodeRows(node);

        Assert.True(vm.IsRowGrid);
        Assert.Null(vm.PreviewHtml);
        Assert.NotNull(vm.NodeRows);
        Assert.Equal(2, vm.NodeRows!.Count);
        Assert.Equal(2, vm.RowCount);
        Assert.Equal(0, vm.PageCount);
        Assert.Equal("Showing 2 rows.", vm.StatusText);

        // The grid headers are the columns' display names, and each row maps positionally.
        Assert.True(vm.NodeRows.Table.Columns.Contains("Amount"));
        Assert.Equal(40m, vm.NodeRows[0]["Amount"]);
        Assert.Equal(60m, vm.NodeRows[1]["Amount"]);
    }

    [Fact]
    public void SettingRenderedHtml_ClearsARowGridFromThePreviousNode()
    {
        var vm = new ViewerViewModel(new EngineService());
        vm.SetNodeRows(new NodeResult(7, "payments", 1,
            new[] { new NodeResultColumn("a", "A", null, null) },
            new IReadOnlyList<object?>[] { new object?[] { 1m } }));
        Assert.True(vm.IsRowGrid);

        vm.SetRenderedHtml(BuildHtml(1), rowCount: 1);

        Assert.False(vm.IsRowGrid);
        Assert.Null(vm.NodeRows);
        Assert.NotNull(vm.PreviewHtml);
    }

    [Fact]
    public async Task ChangingTheSelectedNode_ClearsThePreviousRender()
    {
        var vm = new ViewerViewModel(new EngineService());
        await vm.LoadAsync(1, 5, () => Task.FromResult(true));
        vm.SetRenderedHtml(BuildHtml(2), rowCount: 40);
        Assert.NotNull(vm.PreviewHtml);

        vm.QueryId = 6;

        Assert.Null(vm.PreviewHtml);
        Assert.Null(vm.NodeRows);
        Assert.False(vm.IsRowGrid);
        Assert.Equal(0, vm.PageCount);
    }

    private static string BuildHtml(int pages)
    {
        var html = new System.Text.StringBuilder("<html><body>\n");
        for (int i = 0; i < pages; i++)
        {
            html.Append($"<div class=\"page\" data-index=\"{i}\" style=\"width: 612pt; height: 792pt\"></div>\n");
        }
        html.Append("</body></html>");
        return html.ToString();
    }
}
