//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT

using System.IO;
using System.Text;
using Mad.Designer.Windows.Engine;
using Mad.Designer.Windows.Infrastructure;
using Mad.Designer.Windows.ViewModels;

namespace Mad.Designer.Windows.Tests;

/// <summary>Owned compact sibling staging for WPF exports, preferences and
/// recent files: name/component independence, exclusive creation, safe cleanup
/// and long-path/Unicode destination behavior.</summary>
public sealed class StagingOwnershipTests
{
    private static string NewRoot()
    {
        string root = Path.Combine(Path.GetTempPath(), $"mad-wpf-staging-{Guid.NewGuid():N}");
        Directory.CreateDirectory(root);
        return root;
    }

    private static string DeepUnicodeParent(string root)
    {
        string dir = root;
        for (int i = 0; i < 5; i++)
        {
            dir = Path.Combine(dir, "segment ü 日本 😀 0123456789");
        }
        Directory.CreateDirectory(dir);
        return dir;
    }

    private static string LongComponent(char stem, int componentLength, string extension)
    {
        int stemLength = componentLength - extension.Length;
        return new string(stem, stemLength) + extension;
    }

    private static string[] StagingFiles(string directory)
        => Directory.Exists(directory) ? Directory.GetFiles(directory, ".mad-wpf-*.part") : Array.Empty<string>();

    private static void BestEffortDelete(string directory)
    {
        try { Directory.Delete(directory, recursive: true); }
        catch (IOException) { }
        catch (UnauthorizedAccessException) { }
    }

    [Fact]
    public void StagingSiblingPath_IsCompactAndIndependentOfDestinationLeaf()
    {
        string destination = Path.Combine(Path.GetTempPath(),
            LongComponent('x', 240, ".csv"));
        string staging = MadStoragePaths.StagingSiblingPath(destination);
        string second = MadStoragePaths.StagingSiblingPath(destination);

        Assert.Equal(Path.GetDirectoryName(destination), Path.GetDirectoryName(staging));
        string leaf = Path.GetFileName(staging);
        Assert.StartsWith(".mad-wpf-", leaf);
        Assert.EndsWith(".part", leaf);
        Assert.True(leaf.Length <= 64, $"staging component should stay compact, was {leaf.Length}");
        Assert.DoesNotContain("xxxx", leaf);
        Assert.NotEqual(staging, second);
    }

    [Fact]
    public void StagingFile_CreatesExclusivelyAndPreservesReplacedPath()
    {
        string root = NewRoot();
        try
        {
            string destination = Path.Combine(root, "destination.csv");
            MadStagingFile staging = MadStagingFile.CreateBeside(destination);
            try
            {
                staging.WriteAllText("staged data");
                staging.ReleaseReservationHandleForExternalWrite();
                string replacement = Path.Combine(root, "replacement.bin");
                File.WriteAllText(replacement, "intervening replacement");
                File.Move(replacement, staging.Path, overwrite: true);
                Assert.False(staging.TryRemoveOwned(out string? error));
                Assert.False(string.IsNullOrEmpty(error));
                Assert.Equal("intervening replacement", File.ReadAllText(staging.Path));
            }
            finally
            {
                staging.Dispose();
            }
            // The intervening replacement was deliberately preserved by the
            // failed cleanup; remove the fixture before testing publication.
            File.Delete(staging.Path);

            string publishDestination = Path.Combine(root, "published.csv");
            MadStagingFile publish = MadStagingFile.CreateBeside(publishDestination);
            publish.WriteAllText("fresh content");
            publish.PublishReplacing(publishDestination);
            publish.Dispose();
            Assert.Equal("fresh content", File.ReadAllText(publishDestination));
            Assert.Empty(StagingFiles(root));
        }
        finally
        {
            BestEffortDelete(root);
        }
    }

    [Fact]
    public async Task ViewerTextExport_DeepUnicodeParentWithValidLongComponents()
    {
        string root = NewRoot();
        try
        {
            string parent = DeepUnicodeParent(root);
            await using var engine = new EngineService();
            var document = new DocumentViewModel(engine);
            await document.OpenAsync(MadPathResolver.DefaultDocument());
            await document.RefreshAsync();
            document.Viewer.SelectedFormatIndex = 3; // CSV text export

            foreach (int componentLength in new[] { 220, 230, 240 })
            {
                string name = LongComponent('d', componentLength, ".csv");
                string destination = Path.Combine(parent, name);
                Assert.Equal(componentLength, name.Length);
                Assert.True(destination.Length > 260, "the deep Unicode case must exceed MAX_PATH in total");

                await document.Viewer.ExportAsync(destination);

                Assert.Equal(ViewerStatusKind.Success, document.Viewer.StatusKind);
                Assert.True(File.Exists(destination), $"destination missing: {destination}");
                Assert.NotEmpty(File.ReadAllText(destination));
                Assert.Empty(StagingFiles(parent));
            }

            // A short-total-path control (under MAX_PATH) exports too; the
            // 220/230/240-character component cases above exercised valid long
            // components at a total path beyond MAX_PATH, and the separate
            // over-limit case below refuses an invalid component.
            string shortDestination = Path.Combine(root, "control.csv");
            Assert.True(shortDestination.Length < 260);
            await document.Viewer.ExportAsync(shortDestination);
            Assert.Equal(ViewerStatusKind.Success, document.Viewer.StatusKind);
            Assert.True(File.Exists(shortDestination));
            Assert.Empty(StagingFiles(root));
        }
        finally
        {
            BestEffortDelete(root);
        }
    }

    [Fact]
    public async Task ViewerPdfExport_DeepUnicodeParentWithValidLongComponents()
    {
        string root = NewRoot();
        try
        {
            string parent = DeepUnicodeParent(root);
            await using var engine = new EngineService();
            var document = new DocumentViewModel(engine);
            await document.OpenAsync(MadPathResolver.DefaultDocument());
            await document.RefreshAsync();
            document.Viewer.SelectedFormatIndex = 0; // PDF

            foreach (int componentLength in new[] { 220, 230, 240 })
            {
                string name = LongComponent('p', componentLength, ".pdf");
                string destination = Path.Combine(parent, name);
                Assert.Equal(componentLength, name.Length);
                Assert.True(destination.Length > 260);

                await document.Viewer.ExportAsync(destination);

                Assert.Equal(ViewerStatusKind.Success, document.Viewer.StatusKind);
                byte[] bytes = File.ReadAllBytes(destination);
                Assert.Equal("%PDF-", Encoding.ASCII.GetString(bytes, 0, 5));
                Assert.Empty(StagingFiles(parent));
            }
        }
        finally
        {
            BestEffortDelete(root);
        }
    }

    [Fact]
    public async Task ViewerExport_OverLimitComponentFailsSafelyAndRetrySucceeds()
    {
        string root = NewRoot();
        try
        {
            await using var engine = new EngineService();
            var document = new DocumentViewModel(engine);
            await document.OpenAsync(MadPathResolver.DefaultDocument());
            await document.RefreshAsync();
            document.Viewer.SelectedFormatIndex = 3; // CSV

            string badName = LongComponent('z', 260, ".csv");
            string badDestination = Path.Combine(root, badName);
            Assert.Equal(260, badName.Length);
            await document.Viewer.ExportAsync(badDestination);
            Assert.Equal(ViewerStatusKind.Error, document.Viewer.StatusKind);
            Assert.False(File.Exists(badDestination), "an over-limit component must not create a destination");
            Assert.Empty(StagingFiles(root));

            string goodDestination = Path.Combine(root, "retry.csv");
            await document.Viewer.ExportAsync(goodDestination);
            Assert.Equal(ViewerStatusKind.Success, document.Viewer.StatusKind);
            Assert.True(File.Exists(goodDestination));
            Assert.Empty(StagingFiles(root));
        }
        finally
        {
            BestEffortDelete(root);
        }
    }

    [Fact]
    public async Task ViewerExport_FailedExistingDestinationPreservedAndRetrySucceeds()
    {
        string root = NewRoot();
        try
        {
            string destination = Path.Combine(root, "existing.csv");
            File.WriteAllText(destination, "sentinel contents");
            string missing = Path.Combine(root, "missing-engine.exe");
            var vm = new ViewerViewModel(new EngineService(madExe: missing));
            await vm.LoadAsync(0, 0, () => Task.FromResult(true), _ => Task.CompletedTask);
            vm.SetRenderedHtml("<html><body><div class=\"page\" data-index=\"0\"></div></body></html>", rowCount: 1);
            vm.SelectedFormatIndex = 3; // CSV

            await vm.ExportAsync(destination);
            Assert.Equal(ViewerStatusKind.Error, vm.StatusKind);
            Assert.Equal("sentinel contents", File.ReadAllText(destination));
            Assert.Empty(StagingFiles(root));

            await using var engine = new EngineService();
            var document = new DocumentViewModel(engine);
            await document.OpenAsync(MadPathResolver.DefaultDocument());
            await document.RefreshAsync();
            document.Viewer.SelectedFormatIndex = 3;
            await document.Viewer.ExportAsync(destination);
            Assert.Equal(ViewerStatusKind.Success, document.Viewer.StatusKind);
            Assert.NotEqual("sentinel contents", File.ReadAllText(destination));
            Assert.Empty(StagingFiles(root));
        }
        finally
        {
            BestEffortDelete(root);
        }
    }

    [Fact]
    public async Task ViewerExport_StaleOperationAfterStagingIsCleanedAndPreservesTarget()
    {
        string root = NewRoot();
        try
        {
            await using var engine = new EngineService();
            var document = new DocumentViewModel(engine);
            await document.OpenAsync(MadPathResolver.DefaultDocument());
            await document.RefreshAsync();
            var viewer = document.Viewer;
            viewer.SelectedFormatIndex = 3; // CSV
            string destination = Path.Combine(root, "stale-target.csv");
            File.WriteAllText(destination, "keep target");
            viewer.AfterExportStagingForTesting = () =>
            {
                viewer.QueryId = 999;
                return Task.CompletedTask;
            };

            await viewer.ExportAsync(destination);

            Assert.Equal(ViewerStatusKind.Error, viewer.StatusKind);
            Assert.Equal(Localizer.Get("Viewer.ExportCancelled"), viewer.StatusText);
            Assert.Equal("keep target", File.ReadAllText(destination));
            Assert.Empty(StagingFiles(root));
        }
        finally
        {
            BestEffortDelete(root);
        }
    }

    [Fact]
    public async Task ViewerPdfExport_StaleOperationAfterExternalWriteIsCleanedAndPreservesTarget()
    {
        string root = NewRoot();
        try
        {
            await using var engine = new EngineService();
            var document = new DocumentViewModel(engine);
            await document.OpenAsync(MadPathResolver.DefaultDocument());
            await document.RefreshAsync();
            var viewer = document.Viewer;
            viewer.SelectedFormatIndex = 0; // PDF written by the engine
            string destination = Path.Combine(root, "stale-target.pdf");
            File.WriteAllText(destination, "keep target");
            viewer.AfterExportStagingForTesting = () =>
            {
                viewer.QueryId = 999;
                return Task.CompletedTask;
            };

            await viewer.ExportAsync(destination);

            Assert.Equal(ViewerStatusKind.Error, viewer.StatusKind);
            Assert.Equal(Localizer.Get("Viewer.ExportCancelled"), viewer.StatusText);
            Assert.Equal("keep target", File.ReadAllText(destination));
            Assert.Empty(StagingFiles(root));
        }
        finally
        {
            BestEffortDelete(root);
        }
    }
}
