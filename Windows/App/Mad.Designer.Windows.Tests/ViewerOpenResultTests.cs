//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT

using System.Diagnostics;
using System.IO;
using System.Text;
using System.Text.Json;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Media;
using System.Windows.Threading;
using Mad.Designer.Windows.Engine;
using Mad.Designer.Windows.Infrastructure;
using Mad.Designer.Windows.Models;
using Mad.Designer.Windows.ViewModels;
using Mad.Designer.Windows.Views;
using Xunit.Abstractions;

namespace Mad.Designer.Windows.Tests;

/// <summary>Opening an ordinary report shows its last successful compatible local result
/// without refreshing or contacting the source, still opens with no result, and keeps a
/// damaged publication an explicit refusal. The fixtures are small classic SQLite reports
/// authored through the shipping CLI; expected values are the fixture's own rows.</summary>
[Collection("Engine")]
public sealed class ViewerOpenResultTests
{
    private readonly ITestOutputHelper _output;

    public ViewerOpenResultTests(ITestOutputHelper output)
    {
        _output = output;
    }

    private static string FixturePath(string name)
        => Path.Combine(MadPathResolver.RepoRoot(), "Windows", "App", "Mad.Designer.Windows.Tests", "Fixtures", name);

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
        Task<string> outputTask = process.StandardOutput.ReadToEndAsync();
        Task<string> errorTask = process.StandardError.ReadToEndAsync();
        if (!process.WaitForExit(120_000))
        {
            process.Kill(true);
            throw new TimeoutException($"mad {string.Join(' ', args)} timed out");
        }
        string output = outputTask.GetAwaiter().GetResult();
        string error = errorTask.GetAwaiter().GetResult();
        Assert.True(process.ExitCode == 0,
            $"mad {string.Join(' ', args)} failed ({process.ExitCode}): {output} {error}");
        return output;
    }

    /// <summary>A small classic standard report over the three-row invoices fixture. With
    /// <paramref name="firstRowOnly"/> the query returns only the row whose note is
    /// <c>first</c>, so replacing that same-length text with <c>Birst</c> makes an empty run.</summary>
    private static string CreateReport(string work, bool firstRowOnly = false, bool withB = false)
    {
        Directory.CreateDirectory(work);
        string source = Path.Combine(work, "invoices.sqlite");
        File.Copy(FixturePath("invoices.sqlite"), source, overwrite: true);
        if (withB) ReplaceSameLengthText(source, "first", "Birst");
        var bindings = new Dictionary<string, object?>
        {
            ["invoices"] = new Dictionary<string, object?> { ["driver"] = "sqlite3", ["file"] = source },
        };
        File.WriteAllText(Path.Combine(work, "bindings.json"), JsonSerializer.Serialize(bindings));
        string where = firstRowOnly ? " WHERE i.note = 'first'" : "";
        File.WriteAllText(Path.Combine(work, "report.madql"),
            "MADQL 1;\n" +
            "SOURCE invoices;\n" +
            "QUERY invoices ON invoices AS\n" +
            $"  SELECT i.invoice_id, i.amount, i.note FROM invoices AS i{where} ORDER BY i.invoice_id ASC;\n" +
            "ROOT invoices;\n");
        RunMad(new[] { "sources", "capture", "--bindings", "bindings.json", "--source", "invoices",
            "--out", "schema.json", "--json" }, work);
        RunMad(new[] { "madql", "save", "report.madql", "--bindings", "bindings.json",
            "--snapshot", "schema.json", "--out", "report.mad", "--json" }, work);
        string doc = Path.Combine(work, "report.mad");
        Assert.True(File.Exists(doc), "madql save did not write report.mad");
        return doc;
    }

    internal static void ReplaceSameLengthText(string path, string from, string to)
    {
        byte[] fromBytes = Encoding.UTF8.GetBytes(from);
        byte[] toBytes = Encoding.UTF8.GetBytes(to);
        Assert.Equal(fromBytes.Length, toBytes.Length);
        byte[] bytes = File.ReadAllBytes(path);
        int index = bytes.AsSpan().IndexOf(fromBytes);
        Assert.True(index >= 0, $"fixture text '{from}' was not found in {Path.GetFileName(path)}");
        Assert.True(bytes.AsSpan(index + fromBytes.Length).IndexOf(fromBytes) == -1,
            $"fixture text '{from}' occurs more than once in {Path.GetFileName(path)}");
        toBytes.CopyTo(bytes, index);
        File.WriteAllBytes(path, bytes);
    }

    private static string? CachePath(string work, string doc)
    {
        string json = RunMad(new[] { "inspect", doc, "--json" }, work);
        using JsonDocument parsed = JsonDocument.Parse(json);
        if (!parsed.RootElement.TryGetProperty("cache", out JsonElement cache) || cache.ValueKind != JsonValueKind.Object)
            return null;
        if (!cache.TryGetProperty("path", out JsonElement path) || path.ValueKind != JsonValueKind.String)
            return null;
        return path.GetString();
    }

    private sealed class TraceScope : IDisposable
    {
        private readonly string? _previous;
        public string Path { get; }

        public TraceScope()
        {
            Path = System.IO.Path.Combine(System.IO.Path.GetTempPath(), $"mad-open-trace-{Guid.NewGuid():N}.tsv");
            File.WriteAllText(Path, "");
            _previous = Environment.GetEnvironmentVariable("MAD_CLI_TEST_TRACE");
            Environment.SetEnvironmentVariable("MAD_CLI_TEST_TRACE", Path);
        }

        public void Clear() => File.WriteAllText(Path, "");
        public string Text => File.Exists(Path) ? File.ReadAllText(Path) : "";

        public void Dispose()
        {
            Environment.SetEnvironmentVariable("MAD_CLI_TEST_TRACE", _previous);
            try { if (File.Exists(Path)) File.Delete(Path); } catch { /* test cleanup */ }
        }
    }

    private static void AssertNoSourceTrace(TraceScope trace, string context)
        => Assert.False(trace.Text.Contains("source-open", StringComparison.Ordinal),
            $"{context} opened the source: {trace.Text}");

    private static void AssertSourceTraceObserved(TraceScope trace, string context)
        => Assert.True(trace.Text.Contains("source-open", StringComparison.Ordinal),
            $"{context} did not record source-open; the probe observed nothing: {trace.Text}");

    private static void AssertPreviewContains(DocumentViewModel document, string value)
    {
        Assert.NotNull(document.Viewer.PreviewHtml);
        Assert.Contains(value, document.Viewer.PreviewHtml!);
    }

    [Fact]
    public async Task OpenWithoutSavedResult_ShowsRefreshGuidance_AndRefreshIsObserved()
    {
        string work = Path.Combine(Path.GetTempPath(), $"mad-open-first-{Guid.NewGuid():N}");
        try
        {
            string doc = CreateReport(work);
            using var trace = new TraceScope();
            await using var engine = new EngineService();
            var document = new DocumentViewModel(engine);

            Assert.True(await document.OpenAsync(doc), document.ErrorText);

            AssertNoSourceTrace(trace, "first open");
            Assert.Equal(ViewerViewModel.NotYetRefreshedText, document.Viewer.StatusText);
            Assert.Equal(ViewerStatusKind.Neutral, document.Viewer.StatusKind);
            Assert.Null(document.Viewer.PreviewHtml);
            Assert.Equal(0, document.Viewer.PageCount);
            Assert.False(document.Viewer.HasGeneration);
            Assert.False(document.IsPublished);
            Assert.Equal("", document.ResultStateText);
            Assert.Contains("Refresh", document.Viewer.StatusText);
            Assert.True(document.Viewer.RefreshCommand.CanExecute(null),
                "the Refresh action must be reachable in the first-use state");
            Assert.True(document.Viewer.ExportCommand.CanExecute(null),
                "ordinary first-use Export remains available with its refresh-first path");
            Assert.True(document.Viewer.PrintCommand.CanExecute(null),
                "ordinary first-use Print remains available with its refresh-first path");

            Assert.True(await document.RefreshAsync(), document.ErrorText);
            AssertSourceTraceObserved(trace, "explicit refresh");
            Assert.Equal(3, document.RowCount);
            Assert.Equal(3, document.Viewer.RowCount);
            Assert.True(document.Viewer.PageCount > 0);
            Assert.Equal(ViewerStatusKind.Success, document.Viewer.StatusKind);
            Assert.True(document.Viewer.HasGeneration);
            Assert.True(document.IsPublished);
            Assert.Contains(Localizer.Get("Document.State.Published"), document.ResultStateText);
            AssertPreviewContains(document, ">first<");
            AssertPreviewContains(document, ">second<");
            AssertPreviewContains(document, ">third<");
        }
        finally
        {
            try { if (Directory.Exists(work)) Directory.Delete(work, recursive: true); } catch { /* test cleanup */ }
        }
    }

    [Fact]
    public async Task ColdReopen_ShowsSavedResultOffline_AndRefreshPublishesB()
    {
        string work = Path.Combine(Path.GetTempPath(), $"mad-open-reopen-{Guid.NewGuid():N}");
        try
        {
            string doc = CreateReport(work);
            string source = Path.Combine(work, "invoices.sqlite");
            string generationA = "";
            using (var trace = new TraceScope())
            {
                await using (var engine = new EngineService())
                {
                    var document = new DocumentViewModel(engine);
                    Assert.True(await document.OpenAsync(doc), document.ErrorText);
                    AssertNoSourceTrace(trace, "pre-refresh open");
                    Assert.True(await document.RefreshAsync(), document.ErrorText);
                    AssertSourceTraceObserved(trace, "explicit refresh");
                    Assert.Equal(3, document.Viewer.RowCount);
                    Assert.True(document.Viewer.PageCount > 0);
                    AssertPreviewContains(document, ">first<");
                    generationA = document.Viewer.GenerationText;
                    Assert.False(string.IsNullOrWhiteSpace(generationA));
                    Assert.True(document.IsPublished);
                }
            }

            // Close and terminate the app (the engine child process is gone), then
            // take the source offline and reopen in a new engine/process.
            string sourceAway = source + ".away";
            File.Move(source, sourceAway);
            byte[] archiveBeforeOpen = File.ReadAllBytes(doc);
            using var offlineTrace = new TraceScope();
            string generationB = "";
            await using (var engine = new EngineService())
            {
                var reopened = new DocumentViewModel(engine);
                Assert.True(await reopened.OpenAsync(doc), reopened.ErrorText);

                AssertNoSourceTrace(offlineTrace, "offline reopen");
                Assert.False(reopened.IsDirty);
                Assert.True(reopened.IsPublished);
                Assert.Contains(Localizer.Get("Document.State.Published"), reopened.ResultStateText);
                Assert.Equal(ViewerStatusKind.Neutral, reopened.Viewer.StatusKind);
                Assert.NotEqual(ViewerViewModel.NotYetRefreshedText, reopened.Viewer.StatusText);
                Assert.Equal(3, reopened.Viewer.RowCount);
                Assert.True(reopened.Viewer.PageCount > 0);
                Assert.Equal(generationA, reopened.Viewer.GenerationText);
                AssertPreviewContains(reopened, ">first<");
                AssertPreviewContains(reopened, ">second<");
                AssertPreviewContains(reopened, ">third<");
                Assert.True(archiveBeforeOpen.AsSpan().SequenceEqual(File.ReadAllBytes(doc)),
                    "opening the saved result changed the document bytes");
                AssertNoSourceTrace(offlineTrace, "offline reopen render");

                // Ordinary export of the displayed result stays offline.
                string csv = Path.Combine(work, "offline.csv");
                reopened.Viewer.SelectedFormatIndex = ViewerViewModel.ExportFormats
                    .Select((f, i) => (f, i)).Single(x => x.f.Format == "csv").i;
                await reopened.Viewer.ExportAsync(csv);
                Assert.Equal(ViewerStatusKind.Success, reopened.Viewer.StatusKind);
                string csvText = File.ReadAllText(csv);
                Assert.Contains("first", csvText);
                Assert.Contains("second", csvText);
                Assert.Contains("third", csvText);
                AssertNoSourceTrace(offlineTrace, "offline export");
            }

            // Change the source to B without touching the report or connection, then
            // reopen in another process: it must still show cached A without querying.
            File.WriteAllBytes(source, File.ReadAllBytes(sourceAway));
            ReplaceSameLengthText(source, "first", "Birst");
            using var changedTrace = new TraceScope();
            await using (var engine = new EngineService())
            {
                var reopenedA = new DocumentViewModel(engine);
                Assert.True(await reopenedA.OpenAsync(doc), reopenedA.ErrorText);
                AssertNoSourceTrace(changedTrace, "reopen with changed source");
                Assert.Equal(ViewerStatusKind.Neutral, reopenedA.Viewer.StatusKind);
                Assert.Equal(3, reopenedA.Viewer.RowCount);
                Assert.Equal(generationA, reopenedA.Viewer.GenerationText);
                AssertPreviewContains(reopenedA, ">first<");
                AssertPreviewContains(reopenedA, ">second<");
                AssertPreviewContains(reopenedA, ">third<");
                Assert.True(reopenedA.IsPublished);

                // Explicit refresh observes the source and publishes B.
                changedTrace.Clear();
                Assert.True(await reopenedA.RefreshAsync(), reopenedA.ErrorText);
                AssertSourceTraceObserved(changedTrace, "explicit refresh to B");
                Assert.Equal(3, reopenedA.Viewer.RowCount);
                Assert.Equal(ViewerStatusKind.Success, reopenedA.Viewer.StatusKind);
                Assert.NotEqual(generationA, reopenedA.Viewer.GenerationText);
                AssertPreviewContains(reopenedA, ">Birst<");
                Assert.DoesNotContain(">first<", reopenedA.Viewer.PreviewHtml!);
                generationB = reopenedA.Viewer.GenerationText;
            }

            File.Move(source, sourceAway, overwrite: true);
            using var afterTrace = new TraceScope();
            await using (var engine = new EngineService())
            {
                var reopenedB = new DocumentViewModel(engine);
                Assert.True(await reopenedB.OpenAsync(doc), reopenedB.ErrorText);
                AssertNoSourceTrace(afterTrace, "cold reopen after B");
                Assert.Equal(ViewerStatusKind.Neutral, reopenedB.Viewer.StatusKind);
                Assert.Equal(3, reopenedB.Viewer.RowCount);
                Assert.Equal(generationB, reopenedB.Viewer.GenerationText);
                AssertPreviewContains(reopenedB, ">Birst<");
                Assert.DoesNotContain(">first<", reopenedB.Viewer.PreviewHtml!);
                Assert.True(reopenedB.IsPublished);
            }
        }
        finally
        {
            try { if (Directory.Exists(work)) Directory.Delete(work, recursive: true); } catch { /* test cleanup */ }
        }
    }

    [Fact]
    public async Task ZeroRowRunAfterARefresh_ReopensAsSuccessfulEmpty()
    {
        string work = Path.Combine(Path.GetTempPath(), $"mad-open-zero-{Guid.NewGuid():N}");
        try
        {
            string doc = CreateReport(work, firstRowOnly: true);
            string source = Path.Combine(work, "invoices.sqlite");
            string generationA = "";
            string generationB = "";
            using (var trace = new TraceScope())
            {
                await using (var engine = new EngineService())
                {
                    var document = new DocumentViewModel(engine);
                    Assert.True(await document.OpenAsync(doc), document.ErrorText);
                    Assert.True(await document.RefreshAsync(), document.ErrorText);
                    AssertSourceTraceObserved(trace, "initial refresh A");
                    Assert.Equal(1, document.Viewer.RowCount);
                    AssertPreviewContains(document, ">first<");
                    generationA = document.Viewer.GenerationText;
                    Assert.False(string.IsNullOrWhiteSpace(generationA));
                }
            }

            ReplaceSameLengthText(source, "first", "Birst");
            using var changedTrace = new TraceScope();
            await using (var engine = new EngineService())
            {
                var reopenedA = new DocumentViewModel(engine);
                Assert.True(await reopenedA.OpenAsync(doc), reopenedA.ErrorText);
                AssertNoSourceTrace(changedTrace, "zero-row changed-source reopen");
                Assert.Equal(1, reopenedA.Viewer.RowCount);
                AssertPreviewContains(reopenedA, ">first<");
                changedTrace.Clear();
                Assert.True(await reopenedA.RefreshAsync(), reopenedA.ErrorText);
                AssertSourceTraceObserved(changedTrace, "zero-row refresh B");
                Assert.Equal(0, reopenedA.RowCount);
                Assert.Equal(0, reopenedA.Viewer.RowCount);
                Assert.Equal(ViewerStatusKind.Success, reopenedA.Viewer.StatusKind);
                Assert.NotEqual(generationA, reopenedA.Viewer.GenerationText);
                Assert.DoesNotContain(">first<", reopenedA.Viewer.PreviewHtml ?? "");
                generationB = reopenedA.Viewer.GenerationText;
            }

            File.Move(source, source + ".away");
            using var reopenTrace = new TraceScope();
            await using (var engine = new EngineService())
            {
                var reopened = new DocumentViewModel(engine);
                Assert.True(await reopened.OpenAsync(doc), reopened.ErrorText);
                AssertNoSourceTrace(reopenTrace, "zero-row reopen");
                Assert.Equal(ViewerStatusKind.Neutral, reopened.Viewer.StatusKind);
                Assert.NotEqual(ViewerViewModel.NotYetRefreshedText, reopened.Viewer.StatusText);
                Assert.Equal(0, reopened.Viewer.RowCount);
                Assert.NotNull(reopened.Viewer.PreviewHtml);
                Assert.Equal(generationB, reopened.Viewer.GenerationText);
                Assert.DoesNotContain(">first<", reopened.Viewer.PreviewHtml!);
                Assert.True(reopened.IsPublished);
                Assert.Contains(Localizer.Get("Document.State.Published"), reopened.ResultStateText);
            }
        }
        finally
        {
            try { if (Directory.Exists(work)) Directory.Delete(work, recursive: true); } catch { /* test cleanup */ }
        }
    }

    [Fact]
    public async Task DamagedSavedPublication_IsRefusedWithoutFallback_AndRefreshRecovers()
    {
        string work = Path.Combine(Path.GetTempPath(), $"mad-open-damaged-{Guid.NewGuid():N}");
        try
        {
            string doc = CreateReport(work);
            string source = Path.Combine(work, "invoices.sqlite");
            using (var trace = new TraceScope())
            {
                await using var engine = new EngineService();
                var document = new DocumentViewModel(engine);
                Assert.True(await document.OpenAsync(doc), document.ErrorText);
                Assert.True(await document.RefreshAsync(), document.ErrorText);
            }
            string? stableMap = CachePath(work, doc);
            Assert.False(string.IsNullOrWhiteSpace(stableMap), "inspect did not report the cache path");
            string? cacheDirectory = Path.GetDirectoryName(stableMap);
            Assert.False(string.IsNullOrWhiteSpace(cacheDirectory), "cache directory unavailable");
            Assert.True(File.Exists(Path.Combine(cacheDirectory!, "generation.json")), "receipt file missing");
            File.WriteAllText(Path.Combine(cacheDirectory!, "generation.json"), "{");

            File.Move(source, source + ".away");
            using var reopenTrace = new TraceScope();
            await using var engine2 = new EngineService();
            var damaged = new DocumentViewModel(engine2);
            Assert.True(await damaged.OpenAsync(doc), damaged.ErrorText);
            AssertNoSourceTrace(reopenTrace, "damaged reopen");
            Assert.NotEmpty(damaged.Columns);
            Assert.NotEmpty(damaged.Tables);
            Assert.Equal(ViewerStatusKind.Error, damaged.Viewer.StatusKind);
            Assert.Equal(Localizer.Get("Viewer.SavedResultInvalid"), damaged.Viewer.StatusText);
            Assert.NotEqual(ViewerViewModel.NotYetRefreshedText, damaged.Viewer.StatusText);
            Assert.Null(damaged.Viewer.PreviewHtml);
            Assert.Equal(0, damaged.Viewer.RowCount);
            Assert.False(damaged.Viewer.HasGeneration);
            Assert.False(damaged.IsPublished);
            Assert.Equal("", damaged.ResultStateText);
            Assert.True(damaged.Viewer.RefreshCommand.CanExecute(null),
                "the Refresh action must stay reachable after a damaged saved result");

            // The document stays usable: restoring the source and explicitly refreshing
            // rebuilds the publication instead of resurrecting the stable map.
            File.Move(source + ".away", source);
            reopenTrace.Clear();
            Assert.True(await damaged.RefreshAsync(), damaged.ErrorText);
            AssertSourceTraceObserved(reopenTrace, "recovery refresh");
            Assert.Equal(ViewerStatusKind.Success, damaged.Viewer.StatusKind);
            Assert.Equal(3, damaged.Viewer.RowCount);
            AssertPreviewContains(damaged, ">first<");
            Assert.True(damaged.IsPublished);
        }
        finally
        {
            try { if (Directory.Exists(work)) Directory.Delete(work, recursive: true); } catch { /* test cleanup */ }
        }
    }

    [Fact]
    public async Task LateSavedLoadCompletion_CannotPopulateAnotherDocument()
    {
        string workA = Path.Combine(Path.GetTempPath(), $"mad-open-race-a-{Guid.NewGuid():N}");
        string workB = Path.Combine(Path.GetTempPath(), $"mad-open-race-b-{Guid.NewGuid():N}");
        try
        {
            string docA = CreateReport(workA);
            string docB = CreateReport(workB, withB: true);
            // Publish both documents before opening either.
            RunMad(new[] { "refresh", docA, "--json" }, workA);
            RunMad(new[] { "refresh", docB, "--json" }, workB);

            using var trace = new TraceScope();
            await using var engine = new EngineService();
            var document = new DocumentViewModel(engine);
            var entered = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
            var release = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
            document.Viewer.AfterNodeResultForTesting = async () =>
            {
                document.Viewer.AfterNodeResultForTesting = null;
                entered.TrySetResult();
                await release.Task;
            };

            Task<bool> openA = document.OpenAsync(docA);
            await entered.Task;
            Assert.True(await document.OpenAsync(docB), document.ErrorText);
            AssertPreviewContains(document, ">Birst<");
            release.SetResult();
            await openA;

            Assert.Equal(docB, document.FilePath);
            AssertPreviewContains(document, ">Birst<");
            Assert.DoesNotContain(">first<", document.Viewer.PreviewHtml!);
            Assert.Equal(3, document.Viewer.RowCount);
            Assert.True(document.IsPublished);
        }
        finally
        {
            try { if (Directory.Exists(workA)) Directory.Delete(workA, recursive: true); } catch { /* test cleanup */ }
            try { if (Directory.Exists(workB)) Directory.Delete(workB, recursive: true); } catch { /* test cleanup */ }
        }
    }
    private static async Task<(string Doc, string Source, string Receipt, string GenerationA)>
        CreateDamagedAvailableReportAsync(string work)
    {
        string doc = CreateReport(work);
        string source = Path.Combine(work, "invoices.sqlite");
        string generationA;
        using (var trace = new TraceScope())
        {
            await using (var engine = new EngineService())
            {
                var document = new DocumentViewModel(engine);
                Assert.True(await document.OpenAsync(doc), document.ErrorText);
                Assert.True(await document.RefreshAsync(), document.ErrorText);
                AssertSourceTraceObserved(trace, "seed refresh");
                generationA = document.Viewer.GenerationText;
                Assert.False(string.IsNullOrWhiteSpace(generationA));
            }
        }
        string? stable = CachePath(work, doc);
        Assert.False(string.IsNullOrWhiteSpace(stable), "inspect cache path missing");
        string directory = Path.GetDirectoryName(stable!)!;
        string receipt = Path.Combine(directory, "generation.json");
        Assert.True(File.Exists(receipt), "seed receipt missing");
        File.WriteAllText(receipt, "{");
        // Keep the provider available and distinguishable so any accidental refresh-first
        // Export/Print path would succeed and publish B.
        ReplaceSameLengthText(source, "first", "Birst");
        return (doc, source, receipt, generationA);
    }

    [Fact]
    public async Task DamagedSavedPublication_RefusesExportAndPrintUntilExplicitRefresh()
    {
        string work = Path.Combine(Path.GetTempPath(), $"mad-open-damaged-actions-{Guid.NewGuid():N}");
        try
        {
            var (doc, source, receipt, generationA) = await CreateDamagedAvailableReportAsync(work);
            byte[] archiveBefore = File.ReadAllBytes(doc);
            string sentinel = Path.Combine(work, "sentinel.csv");
            await File.WriteAllTextAsync(sentinel, "existing destination");
            bool exportPathRequested = false;

            using var trace = new TraceScope();
            await using var engine = new EngineService();
            var damaged = new DocumentViewModel(engine, exportPath: _ =>
            {
                exportPathRequested = true;
                return sentinel;
            });
            Assert.True(await damaged.OpenAsync(doc), damaged.ErrorText);
            AssertNoSourceTrace(trace, "damaged open");
            Assert.Equal(ViewerStatusKind.Error, damaged.Viewer.StatusKind);
            Assert.Equal(Localizer.Get("Viewer.SavedResultInvalid"), damaged.Viewer.StatusText);
            Assert.False(damaged.Viewer.HasGeneration);
            Assert.Null(damaged.Viewer.PreviewHtml);
            Assert.Null(damaged.Viewer.NodeRows);
            Assert.Equal(0, damaged.Viewer.RowCount);
            Assert.False(damaged.IsPublished);
            Assert.True(damaged.Viewer.RefreshCommand.CanExecute(null),
                "explicit Refresh must remain reachable");
            Assert.False(damaged.Viewer.ExportCommand.CanExecute(null),
                "Export must be unavailable while the saved publication is invalid");
            Assert.False(damaged.Viewer.PrintCommand.CanExecute(null),
                "Print must be unavailable while the saved publication is invalid");
            damaged.Viewer.SelectedFormatIndex = ViewerViewModel.ExportFormats
                .Select((f, i) => (f, i)).Single(x => x.f.Format == "csv").i;

            // Direct ExportAsync path: refused before staging, source access, or refresh.
            await damaged.Viewer.ExportAsync(sentinel);
            Assert.Equal("existing destination", await File.ReadAllTextAsync(sentinel));
            Assert.Equal(ViewerStatusKind.Error, damaged.Viewer.StatusKind);
            Assert.Equal(Localizer.Get("Viewer.SavedResultInvalid"), damaged.Viewer.StatusText);
            AssertNoSourceTrace(trace, "damaged direct export");
            Assert.Equal("{", await File.ReadAllTextAsync(receipt));
            Assert.True(archiveBefore.AsSpan().SequenceEqual(File.ReadAllBytes(doc)),
                "damaged export changed the document bytes");
            Assert.False(exportPathRequested);

            // Command execution path bypasses CanExecute in the command class; the
            // operation must still refuse before invoking the destination chooser.
            await damaged.Viewer.ExportCommand.ExecuteAsync();
            Assert.Equal("existing destination", await File.ReadAllTextAsync(sentinel));
            Assert.Equal(ViewerStatusKind.Error, damaged.Viewer.StatusKind);
            Assert.Equal(Localizer.Get("Viewer.SavedResultInvalid"), damaged.Viewer.StatusText);
            AssertNoSourceTrace(trace, "damaged export command");
            Assert.Equal("{", await File.ReadAllTextAsync(receipt));
            Assert.False(exportPathRequested);

            // Print command path: no print request and no refresh-first escape.
            int printRequests = 0;
            damaged.Viewer.PrintRequested += (_, _) => printRequests++;
            damaged.Viewer.PrintCommand.Execute(null);
            await Task.Delay(300);
            Assert.Equal(0, printRequests);
            Assert.Equal(ViewerStatusKind.Error, damaged.Viewer.StatusKind);
            Assert.Equal(Localizer.Get("Viewer.SavedResultInvalid"), damaged.Viewer.StatusText);
            AssertNoSourceTrace(trace, "damaged print command");
            Assert.Equal("{", await File.ReadAllTextAsync(receipt));
            Assert.False(damaged.IsPublished);
            Assert.False(damaged.Viewer.HasGeneration);
            Assert.Null(damaged.Viewer.PreviewHtml);
            Assert.Null(damaged.Viewer.NodeRows);

            // Explicit Refresh is the only recovery path: it observes the provider and
            // publishes B, then export is enabled again.
            trace.Clear();
            Assert.True(await damaged.RefreshAsync(), damaged.ErrorText);
            AssertSourceTraceObserved(trace, "recovery refresh");
            Assert.Equal(ViewerStatusKind.Success, damaged.Viewer.StatusKind);
            Assert.Equal(3, damaged.Viewer.RowCount);
            AssertPreviewContains(damaged, ">Birst<");
            Assert.True(damaged.IsPublished);
            Assert.False(damaged.Viewer.HasInvalidSavedResult);
            Assert.True(damaged.Viewer.RefreshCommand.CanExecute(null));
            Assert.True(damaged.Viewer.ExportCommand.CanExecute(null));
            Assert.True(damaged.Viewer.PrintCommand.CanExecute(null));
            string generationB = damaged.Viewer.GenerationText;
            Assert.False(string.IsNullOrWhiteSpace(generationB));
            Assert.NotEqual(generationA, generationB);
            Assert.NotEqual("{", await File.ReadAllTextAsync(receipt));

            // Ordinary valid cached Export stays offline and keeps the reviewed generation,
            // even while the source remains available to the engine.
            trace.Clear();
            string cachedExport = Path.Combine(work, "recovered.csv");
            await damaged.Viewer.ExportAsync(cachedExport);
            AssertNoSourceTrace(trace, "recovered cached export");
            Assert.Equal(ViewerStatusKind.Success, damaged.Viewer.StatusKind);
            Assert.Equal(generationB, damaged.Viewer.GenerationText);
            Assert.Contains("Birst", await File.ReadAllTextAsync(cachedExport));
        }
        finally
        {
            try { if (Directory.Exists(work)) Directory.Delete(work, recursive: true); } catch { }
        }
    }

    private static NodeResult SyntheticNode(
        string? generation = null,
        string? structure = null,
        bool hasVerificationMetadata = false,
        int rowCount = 0)
    {
        var columns = new[] { new NodeResultColumn("id", "id", "t", "Integer") };
        var rows = Enumerable.Range(1, rowCount)
            .Select(i => (IReadOnlyList<object?>)new object?[] { i })
            .ToArray();
        return new NodeResult(1, "Result", rowCount, columns, rows,
            generation, "2026-12-30T00:00:00Z", "exact", structure, hasVerificationMetadata);
    }

    private static async Task<ViewerViewModel> LoadedViewerForSyntheticNodeAsync()
    {
        string missing = Path.Combine(Path.GetTempPath(), $"mad-missing-{Guid.NewGuid():N}.exe");
        var viewer = new ViewerViewModel(new EngineService(madExe: missing));
        await viewer.LoadAsync(1, 1, () => Task.FromResult(false));
        return viewer;
    }

    private static async Task AssertSavedResultInvalidAsync(NodeResult node, bool hasLayout = false)
    {
        ViewerViewModel viewer = await LoadedViewerForSyntheticNodeAsync();
        viewer.SavedNodeResultForTesting = () => Task.FromResult(node);
        ViewerSavedResultState state = await viewer.LoadSavedResultAsync(hasLayout);
        Assert.Equal(ViewerSavedResultState.Invalid, state);
        Assert.True(viewer.HasInvalidSavedResult);
        Assert.Equal(ViewerStatusKind.Error, viewer.StatusKind);
        Assert.Equal(Localizer.Get("Viewer.SavedResultInvalid"), viewer.StatusText);
        Assert.False(viewer.HasGeneration);
        Assert.Null(viewer.NodeRows);
        Assert.Null(viewer.PreviewHtml);
        Assert.Equal(0, viewer.RowCount);
        Assert.False(viewer.ExportCommand.CanExecute(null));
        Assert.False(viewer.PrintCommand.CanExecute(null));
        Assert.True(viewer.RefreshCommand.CanExecute(null));
    }

    [Fact]
    public async Task SavedResultLoader_RejectsIncompleteUnsupportedAndUnboundVerification()
    {
        const string uuid = "82B760F2-080E-FE0E-5AB3-A6B23B26A315";
        // Supplied verification metadata that is incomplete/malformed must never reach the
        // older-engine UUID fallback.
        await AssertSavedResultInvalidAsync(SyntheticNode(uuid, structure: null, hasVerificationMetadata: true));
        await AssertSavedResultInvalidAsync(SyntheticNode(uuid, structure: "", hasVerificationMetadata: true));
        await AssertSavedResultInvalidAsync(SyntheticNode(uuid, structure: "   ", hasVerificationMetadata: true));
        await AssertSavedResultInvalidAsync(SyntheticNode(uuid, structure: "future", hasVerificationMetadata: true));
        await AssertSavedResultInvalidAsync(SyntheticNode(uuid, structure: "invalid", hasVerificationMetadata: true));
        await AssertSavedResultInvalidAsync(SyntheticNode(uuid, structure: "unavailable", hasVerificationMetadata: true));
        // A verified structure without a usable generation cannot keep a reviewed-generation
        // binding and must refuse before rendering/export.
        await AssertSavedResultInvalidAsync(SyntheticNode(null, structure: "verified", hasVerificationMetadata: true), true);
        await AssertSavedResultInvalidAsync(SyntheticNode("", structure: "verified", hasVerificationMetadata: true));
        await AssertSavedResultInvalidAsync(SyntheticNode("not-a-uuid", structure: "verified", hasVerificationMetadata: true));
        // Inconsistent synthetic metadata: a structure supplied without the presence marker.
        await AssertSavedResultInvalidAsync(SyntheticNode(uuid, structure: "verified", hasVerificationMetadata: false));

        // A parser-level FormatException from node-result is a malformed publication, not
        // permission to fall back to legacy compatibility.
        ViewerViewModel malformed = await LoadedViewerForSyntheticNodeAsync();
        malformed.SavedNodeResultForTesting = () => Task.FromException<NodeResult>(
            new FormatException("The node-result verification requires a non-empty string structure."));
        Assert.Equal(ViewerSavedResultState.Invalid, await malformed.LoadSavedResultAsync(false));
        Assert.Equal(Localizer.Get("Viewer.SavedResultInvalid"), malformed.StatusText);
        Assert.True(malformed.HasInvalidSavedResult);
    }

    [Fact]
    public async Task SavedResultLoader_PreservesNoPublicationZeroRowAndPinnedCompatibility()
    {
        const string uuid = "82B760F2-080E-FE0E-5AB3-A6B23B26A315";
        foreach (string structure in new[] { "none", "session", "legacy" })
        {
            ViewerViewModel viewer = await LoadedViewerForSyntheticNodeAsync();
            viewer.SavedNodeResultForTesting = () =>
                Task.FromResult(SyntheticNode(uuid, structure, hasVerificationMetadata: true));
            Assert.Equal(ViewerSavedResultState.None, await viewer.LoadSavedResultAsync(false));
            Assert.False(viewer.HasInvalidSavedResult);
            Assert.Equal(ViewerViewModel.NotYetRefreshedText, viewer.StatusText);
            Assert.False(viewer.HasGeneration);
            Assert.Null(viewer.NodeRows);
        }

        // Pinned older engine: entirely absent verification member with a UUID generation.
        ViewerViewModel pinned = await LoadedViewerForSyntheticNodeAsync();
        pinned.SavedNodeResultForTesting = () => Task.FromResult(SyntheticNode(uuid));
        Assert.Equal(ViewerSavedResultState.Shown, await pinned.LoadSavedResultAsync(false));
        Assert.Equal(ViewerStatusKind.Neutral, pinned.StatusKind);
        Assert.Contains(uuid, pinned.GenerationText);
        Assert.Equal(0, pinned.RowCount);
        Assert.NotNull(pinned.NodeRows);
        Assert.False(pinned.HasInvalidSavedResult);
        Assert.True(pinned.ExportCommand.CanExecute(null));
        Assert.True(pinned.PrintCommand.CanExecute(null));

        ViewerViewModel pinnedRow = await LoadedViewerForSyntheticNodeAsync();
        pinnedRow.SavedNodeResultForTesting = () => Task.FromResult(SyntheticNode(uuid, rowCount: 1));
        Assert.Equal(ViewerSavedResultState.Shown, await pinnedRow.LoadSavedResultAsync(false));
        Assert.Equal(1, pinnedRow.RowCount);
        Assert.Contains(uuid, pinnedRow.GenerationText);

        // Absent member with no usable generation is legitimate no-publication state.
        foreach (string? generation in new[] { null, "", "not-a-uuid" })
        {
            ViewerViewModel none = await LoadedViewerForSyntheticNodeAsync();
            none.SavedNodeResultForTesting = () => Task.FromResult(SyntheticNode(generation));
            Assert.Equal(ViewerSavedResultState.None, await none.LoadSavedResultAsync(false));
            Assert.False(none.HasInvalidSavedResult);
            Assert.Equal(ViewerViewModel.NotYetRefreshedText, none.StatusText);
            Assert.False(none.HasGeneration);
        }

        // Current engine verified publication, including a successful zero-row result.
        foreach (int rows in new[] { 0, 1 })
        {
            ViewerViewModel verified = await LoadedViewerForSyntheticNodeAsync();
            verified.SavedNodeResultForTesting = () => Task.FromResult(
                SyntheticNode(uuid, "verified", hasVerificationMetadata: true, rowCount: rows));
            Assert.Equal(ViewerSavedResultState.Shown, await verified.LoadSavedResultAsync(false));
            Assert.Equal(ViewerStatusKind.Neutral, verified.StatusKind);
            Assert.Contains(uuid, verified.GenerationText);
            Assert.Equal(rows, verified.RowCount);
            Assert.False(verified.HasInvalidSavedResult);
        }
    }

    private static IEnumerable<T> FindVisualChildren<T>(DependencyObject root) where T : DependencyObject
    {
        int count = VisualTreeHelper.GetChildrenCount(root);
        for (int i = 0; i < count; i++)
        {
            DependencyObject child = VisualTreeHelper.GetChild(root, i);
            if (child is T match) yield return match;
            foreach (T descendant in FindVisualChildren<T>(child)) yield return descendant;
        }
    }

    [Fact]
    public async Task WpfSurface_ShowsFirstUseCachedDamagedAndRecoveredStates()
    {
        string root = Path.Combine(Path.GetTempPath(), $"mad-wpf-open-surface-{Guid.NewGuid():N}");
        Directory.CreateDirectory(root);
        try
        {
            string firstWork = Path.Combine(root, "first");
            string cachedWork = Path.Combine(root, "cached");
            string damagedWork = Path.Combine(root, "damaged");
            string firstDoc = CreateReport(firstWork);
            string cachedDoc = CreateReport(cachedWork);
            string cachedRefreshJson = RunMad(new[] { "refresh", cachedDoc, "--json" }, cachedWork);
            using JsonDocument cachedRefresh = JsonDocument.Parse(cachedRefreshJson);
            string cachedGeneration = cachedRefresh.RootElement.GetProperty("available")
                .GetProperty("generation").GetString()!;
            string damagedDoc = CreateReport(damagedWork);
            _ = RunMad(new[] { "refresh", damagedDoc, "--json" }, damagedWork);
            string? stable = CachePath(damagedWork, damagedDoc);
            Assert.False(string.IsNullOrWhiteSpace(stable), "inspect cache path missing");
            string damagedReceipt = Path.Combine(Path.GetDirectoryName(stable!)!, "generation.json");
            Assert.True(File.Exists(damagedReceipt), "seed receipt missing");
            File.WriteAllText(damagedReceipt, "{");
            ReplaceSameLengthText(Path.Combine(damagedWork, "invoices.sqlite"), "first", "Birst");

            var observations = new List<string>();
            Exception? failure = null;
            var thread = new Thread(() =>
            {
                Dispatcher? dispatcher = null;
                dispatcher = Dispatcher.CurrentDispatcher;
                SynchronizationContext.SetSynchronizationContext(new DispatcherSynchronizationContext(dispatcher));
                dispatcher.InvokeAsync(async () =>
                {
                    try
                    {
                        static ViewerView CreateView(MainWindowViewModel main)
                        {
                            var view = new ViewerView { DataContext = main, Width = 1000, Height = 720 };
                            view.Measure(new Size(1000, 720));
                            view.Arrange(new Rect(0, 0, 1000, 720));
                            view.UpdateLayout();
                            return view;
                        }

                        // First use: visible localized Refresh guidance and enabled commands.
                        await using (var engine = new EngineService())
                        {
                            var main = new MainWindowViewModel(engine);
                            ViewerView view = CreateView(main);
                            Assert.True(await main.Document.OpenAsync(firstDoc), main.Document.ErrorText);
                            view.UpdateLayout();
                            var status = (TextBlock)view.FindName("StatusText")!;
                            var placeholder = (TextBlock)view.FindName("Placeholder")!;
                            var print = (Button)view.FindName("PrintButton")!;
                            var export = (Button)view.FindName("ExportButton")!;
                            var refresh = FindVisualChildren<Button>(view).Single(b =>
                                ReferenceEquals(b.Command, main.Document.Viewer.RefreshCommand));
                            Assert.Equal(ViewerViewModel.NotYetRefreshedText, status.Text);
                            Assert.Contains("Refresh", status.Text);
                            Assert.Equal(Visibility.Visible, placeholder.Visibility);
                            Assert.True(print.IsEnabled);
                            Assert.True(export.IsEnabled);
                            Assert.True(refresh.IsEnabled);
                            string line = $"first-use: status='{status.Text}' placeholder={placeholder.Visibility} print={print.IsEnabled} export={export.IsEnabled} refresh={refresh.IsEnabled}";
                            observations.Add(line);
                            _output.WriteLine(line);
                        }

                        // Cached: reopen shows prior data with generation and no placeholder.
                        await using (var engine = new EngineService())
                        {
                            var main = new MainWindowViewModel(engine);
                            ViewerView view = CreateView(main);
                            Assert.True(await main.Document.OpenAsync(cachedDoc), main.Document.ErrorText);
                            view.UpdateLayout();
                            var status = (TextBlock)view.FindName("StatusText")!;
                            var generation = (TextBlock)view.FindName("GenerationText")!;
                            var placeholder = (TextBlock)view.FindName("Placeholder")!;
                            var print = (Button)view.FindName("PrintButton")!;
                            var export = (Button)view.FindName("ExportButton")!;
                            var refresh = FindVisualChildren<Button>(view).Single(b =>
                                ReferenceEquals(b.Command, main.Document.Viewer.RefreshCommand));
                            Assert.NotEqual(ViewerViewModel.NotYetRefreshedText, status.Text);
                            Assert.Equal(ViewerStatusKind.Neutral, main.Document.Viewer.StatusKind);
                            Assert.Equal(Visibility.Collapsed, placeholder.Visibility);
                            Assert.Contains(cachedGeneration, generation.Text);
                            Assert.True(main.Document.Viewer.HasGeneration);
                            Assert.True(print.IsEnabled);
                            Assert.True(export.IsEnabled);
                            Assert.True(refresh.IsEnabled);
                            observations.Add($"cached: status='{status.Text}' generation='{generation.Text}' placeholder={placeholder.Visibility} print={print.IsEnabled} export={export.IsEnabled} refresh={refresh.IsEnabled}");
                            _output.WriteLine(observations[^1]);
                        }

                        // Damaged: localized refusal, error color, Export/Print unavailable, Refresh reachable.
                        await using (var engine = new EngineService())
                        {
                            var main = new MainWindowViewModel(engine);
                            ViewerView view = CreateView(main);
                            Assert.True(await main.Document.OpenAsync(damagedDoc), main.Document.ErrorText);
                            view.UpdateLayout();
                            var status = (TextBlock)view.FindName("StatusText")!;
                            var generation = (TextBlock)view.FindName("GenerationText")!;
                            var placeholder = (TextBlock)view.FindName("Placeholder")!;
                            var print = (Button)view.FindName("PrintButton")!;
                            var export = (Button)view.FindName("ExportButton")!;
                            var refresh = FindVisualChildren<Button>(view).Single(b =>
                                ReferenceEquals(b.Command, main.Document.Viewer.RefreshCommand));
                            var errorColor = ((SolidColorBrush)status.Foreground).Color;
                            Assert.Equal(Localizer.Get("Viewer.SavedResultInvalid"), status.Text);
                            Assert.Equal(Color.FromRgb(0xC4, 0x2B, 0x1C), errorColor);
                            Assert.Equal(Visibility.Visible, placeholder.Visibility);
                            Assert.True(string.IsNullOrEmpty(generation.Text));
                            Assert.False(print.IsEnabled);
                            Assert.False(export.IsEnabled);
                            Assert.True(refresh.IsEnabled);
                            observations.Add($"damaged: status='{status.Text}' color=#{errorColor.R:X2}{errorColor.G:X2}{errorColor.B:X2} placeholder={placeholder.Visibility} print={print.IsEnabled} export={export.IsEnabled} refresh={refresh.IsEnabled}");
                            _output.WriteLine(observations[^1]);

                            // Recovered: explicit Refresh action observes source and restores visible result.
                            await main.Document.Viewer.RefreshCommand.ExecuteAsync();
                            view.UpdateLayout();
                            var successColor = ((SolidColorBrush)status.Foreground).Color;
                            Assert.Equal(ViewerStatusKind.Success, main.Document.Viewer.StatusKind);
                            Assert.Equal(Color.FromRgb(0x10, 0x7C, 0x10), successColor);
                            Assert.Equal(Visibility.Collapsed, placeholder.Visibility);
                            Assert.False(string.IsNullOrWhiteSpace(generation.Text));
                            Assert.Contains(">Birst<", main.Document.Viewer.PreviewHtml ?? "");
                            Assert.True(print.IsEnabled);
                            Assert.True(export.IsEnabled);
                            Assert.True(refresh.IsEnabled);
                            observations.Add($"recovered: status='{status.Text}' color=#{successColor.R:X2}{successColor.G:X2}{successColor.B:X2} generation='{generation.Text}' placeholder={placeholder.Visibility} print={print.IsEnabled} export={export.IsEnabled} refresh={refresh.IsEnabled}");
                            _output.WriteLine(observations[^1]);
                        }
                    }
                    catch (Exception exception)
                    {
                        failure = exception;
                    }
                    finally
                    {
                        dispatcher.InvokeShutdown();
                    }
                });
                Dispatcher.Run();
            });
            thread.SetApartmentState(ApartmentState.STA);
            thread.Start();
            thread.Join();
            string? observationFile = Environment.GetEnvironmentVariable("MAD_WPF_OBSERVATION_FILE");
            if (!string.IsNullOrEmpty(observationFile))
            {
                File.AppendAllLines(observationFile, observations);
            }
            Assert.Null(failure);
        }
        finally
        {
            try { Directory.Delete(root, recursive: true); } catch { }
        }
    }

}
