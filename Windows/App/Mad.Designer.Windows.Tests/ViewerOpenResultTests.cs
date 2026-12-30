//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT

using System.Diagnostics;
using System.IO;
using System.Text;
using System.Text.Json;
using Mad.Designer.Windows.Engine;
using Mad.Designer.Windows.Infrastructure;
using Mad.Designer.Windows.ViewModels;

namespace Mad.Designer.Windows.Tests;

/// <summary>Opening an ordinary report shows its last successful compatible local result
/// without refreshing or contacting the source, still opens with no result, and keeps a
/// damaged publication an explicit refusal. The fixtures are small classic SQLite reports
/// authored through the shipping CLI; expected values are the fixture's own rows.</summary>
[Collection("Engine")]
public sealed class ViewerOpenResultTests
{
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
}
