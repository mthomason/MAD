//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT

using System.IO;
using System.Windows;
using Mad.Designer.Windows.Engine;
using Mad.Designer.Windows.Infrastructure;
using Mad.Designer.Windows.Models;
using Mad.Designer.Windows.ViewModels;
using Mad.Designer.Windows.Views;

namespace Mad.Designer.Windows.Tests;

/// <summary>The WPF half of the recovery contract: adoption binds the engine's new
/// working session immediately, discarding acts on that session rather than the source
/// it came from, and a second crash is still offered as exactly one recovery.</summary>
[Collection("Engine")]
public sealed class RecoverySessionTests : IDisposable
{
    private readonly string _recoveryRoot;
    private readonly string? _previousRecoveryRoot;
    private readonly string _workRoot;

    public RecoverySessionTests()
    {
        // A private root per test keeps its abandoned sessions out of every other
        // test's listing, and a private work directory keeps its document copies
        // independent of the shared fixture.
        _previousRecoveryRoot = Environment.GetEnvironmentVariable("MAD_RECOVERY_DIR");
        _recoveryRoot = Path.Combine(Path.GetTempPath(), $"mad-recovery-session-{Guid.NewGuid():N}");
        _workRoot = Path.Combine(Path.GetTempPath(), $"mad-recovery-work-{Guid.NewGuid():N}");
        Directory.CreateDirectory(_recoveryRoot);
        Directory.CreateDirectory(_workRoot);
        Environment.SetEnvironmentVariable("MAD_RECOVERY_DIR", _recoveryRoot);
    }

    public void Dispose()
    {
        Environment.SetEnvironmentVariable("MAD_RECOVERY_DIR", _previousRecoveryRoot);
        try { Directory.Delete(_recoveryRoot, recursive: true); } catch { /* best effort */ }
        try { Directory.Delete(_workRoot, recursive: true); } catch { /* best effort */ }
    }

    private string CopyFixture()
    {
        string directory = Path.Combine(_workRoot, Guid.NewGuid().ToString("N"));
        Directory.CreateDirectory(directory);
        string copy = Path.Combine(directory, "London.portable.mad");
        File.Copy(MadPathResolver.DefaultDocument(), copy);
        File.Copy(Path.Combine(MadPathResolver.RepoRoot(),
                               "MADDesigner", "Resources", "Assets", "Samples.xcassets",
                               "Data", "chinook.dataset", "chinook.sqlite3"),
                  Path.Combine(directory, "chinook.sqlite3"));
        return copy;
    }

    private static async Task<RecoverySessionInfo> WaitForAbandonedAsync(EngineService engine, string session)
    {
        // A disposed serve process is gone when its Shutdown reply returns; the
        // store still has to observe the process table, so allow a brief settle.
        for (int attempt = 0; attempt < 50; attempt++)
        {
            IReadOnlyList<RecoverySessionInfo> sessions = await engine.RecoveryListAsync();
            RecoverySessionInfo? listed = sessions.FirstOrDefault(s => s.Session == session);
            if (listed != null && !listed.Live) return listed;
            await Task.Delay(100);
        }
        throw new InvalidOperationException($"the session {session} never became abandoned");
    }

    [Fact]
    public async Task Adopt_BindsTheWorkingSessionAndDiscardActsOnIt()
    {
        string document = CopyFixture();
        byte[] original = await File.ReadAllBytesAsync(document);
        string sourceSession;

        var firstEngine = new EngineService();
        try
        {
            var first = new DocumentViewModel(firstEngine);
            await first.OpenAsync(document);
            Assert.True(first.HasDocument, first.ErrorText);
            LayoutSection body = first.Designer.Sections.First(s => s.Type == SectionType.Body);
            await first.Designer.AddElementAsync("label", body.Id, 16, 16);
            RecoveryCheckpointResult? checkpoint = await first.CheckpointAsync();
            Assert.NotNull(checkpoint);
            sourceSession = checkpoint!.Session;
            Assert.False(string.IsNullOrEmpty(sourceSession));
            Assert.Equal(sourceSession, first.RecoverySessionId);
        }
        finally
        {
            await firstEngine.DisposeAsync();
        }

        await using var secondEngine = new EngineService();
        RecoverySessionInfo offer = await WaitForAbandonedAsync(secondEngine, sourceSession);
        RecoveryRecoverResult recovered = await secondEngine.RecoveryRecoverAsync(offer.Session);

        var second = new DocumentViewModel(secondEngine);
        await second.OpenAsync(recovered.Checkpoint);
        Assert.True(second.HasDocument, second.ErrorText);

        await second.AdoptRecoveredAsync(offer with
        {
            SourcePath = recovered.SourcePath,
            Checkpoint = recovered.Checkpoint,
        });

        // The working identity is the engine's new session, bound before any poll.
        Assert.False(string.IsNullOrEmpty(second.RecoverySessionId));
        Assert.NotEqual(sourceSession, second.RecoverySessionId);
        Assert.Equal(sourceSession, second.RecoveredFrom);
        Assert.Equal(Path.GetFullPath(document), Path.GetFullPath(second.FilePath!));
        Assert.True(second.IsDirty);

        IReadOnlyList<RecoverySessionInfo> afterAdopt = await secondEngine.RecoveryListAsync();
        Assert.DoesNotContain(afterAdopt, session => session.Session == sourceSession);
        Assert.Contains(afterAdopt, session => session.Session == second.RecoverySessionId);
        Assert.Equal(original, await File.ReadAllBytesAsync(document));

        string workingSession = second.RecoverySessionId!;
        await second.DiscardRecoveryAsync();
        Assert.Null(second.RecoverySessionId);
        Assert.DoesNotContain(await secondEngine.RecoveryListAsync(),
                              session => session.Session == workingSession);
        Assert.Equal(original, await File.ReadAllBytesAsync(document));
    }

    [Fact]
    public async Task UnicodePaths_SaveReopenCheckpointAndExport()
    {
        string source = CopyFixture();
        string directory = Path.Combine(_workRoot, "Unicode ü 日本 saved");
        Directory.CreateDirectory(directory);
        string document = Path.Combine(directory, "Report ü 日本.mad");
        File.Copy(source, document);
        File.Copy(Path.Combine(Path.GetDirectoryName(source)!, "chinook.sqlite3"),
                  Path.Combine(directory, "chinook.sqlite3"));

        await using (var engine = new EngineService())
        {
            var viewModel = new DocumentViewModel(engine);
            await viewModel.OpenAsync(document);
            Assert.True(viewModel.HasDocument, viewModel.ErrorText);
            LayoutSection body = viewModel.Designer.Sections.First(s => s.Type == SectionType.Body);
            await viewModel.Designer.AddElementAsync("label", body.Id, 16, 16);
            await viewModel.RefreshStateAsync();
            RecoveryCheckpointResult? checkpoint = await viewModel.CheckpointAsync();
            Assert.NotNull(checkpoint);
            Assert.False(string.IsNullOrEmpty(checkpoint!.Session));

            int expectedElements = viewModel.Designer.Elements.Count;
            await viewModel.SaveAsync();
            Assert.False(viewModel.HasError, viewModel.ErrorText);
            Assert.False(viewModel.HasUnsavedChanges);
            Assert.True(File.Exists(document));
            Assert.True(await viewModel.RefreshAsync(), viewModel.ErrorText);

            string exported = Path.Combine(directory, "Export ü 日本.csv");
            await viewModel.ExportAsync("csv", exported);
            Assert.True(File.Exists(exported));
            Assert.Equal(78, File.ReadAllText(exported).Split("\r\n", StringSplitOptions.None).Length);

            var reopened = new DocumentViewModel(engine);
            await reopened.OpenAsync(document);
            Assert.True(reopened.HasDocument, reopened.ErrorText);
            Assert.Equal(expectedElements, reopened.Designer.Elements.Count);
            await reopened.DiscardRecoveryAsync();
        }
        Directory.Delete(directory, recursive: true);
    }

    [Fact]
    public async Task OpeningAnotherReport_AsksBeforeReplacingDirtyWork()
    {
        string first = CopyFixture();
        string second = CopyFixture();
        await using var engine = new EngineService();
        int confirmations = 0;
        var viewModel = new MainWindowViewModel(engine,
            confirmReplace: () => { confirmations++; return Task.FromResult(false); });

        Assert.True(await viewModel.OpenPathAsync(first), viewModel.Document.ErrorText);
        LayoutSection body = viewModel.Document.Designer.Sections.First(s => s.Type == SectionType.Body);
        await viewModel.Document.Designer.AddElementAsync("label", body.Id, 16, 16);
        await viewModel.Document.RefreshStateAsync();
        Assert.True(viewModel.Document.HasUnsavedChanges);

        Assert.False(await viewModel.OpenPathAsync(second));
        Assert.Equal(1, confirmations);
        Assert.Equal(Path.GetFullPath(first), Path.GetFullPath(viewModel.Document.FilePath!));
        Assert.True(viewModel.Document.HasUnsavedChanges);
        await viewModel.Document.DiscardRecoveryAsync();
    }

    [Fact]
    public async Task FailedPoll_DoesNotLoseTheAdoptedIdentity()
    {
        string document = CopyFixture();
        string sourceSession;
        var firstEngine = new EngineService();
        try
        {
            var first = new DocumentViewModel(firstEngine);
            await first.OpenAsync(document);
            LayoutSection body = first.Designer.Sections.First(s => s.Type == SectionType.Body);
            await first.Designer.AddElementAsync("label", body.Id, 16, 16);
            sourceSession = (await first.CheckpointAsync())!.Session;
        }
        finally
        {
            await firstEngine.DisposeAsync();
        }

        await using var secondEngine = new EngineService();
        RecoverySessionInfo offer = await WaitForAbandonedAsync(secondEngine, sourceSession);
        RecoveryRecoverResult recovered = await secondEngine.RecoveryRecoverAsync(offer.Session);
        var second = new DocumentViewModel(secondEngine);
        await second.OpenAsync(recovered.Checkpoint);
        await second.AdoptRecoveredAsync(offer with { SourcePath = recovered.SourcePath, Checkpoint = recovered.Checkpoint });
        string adopted = second.RecoverySessionId!;
        Assert.NotEqual(sourceSession, adopted);

        // A poll against a stopped engine is a failure the app must show; the
        // adopted identity and the dirty state remain the user's work.
        await secondEngine.ShutdownAsync();
        await second.RefreshStateAsync();
        Assert.False(string.IsNullOrEmpty(second.RecoveryError));
        Assert.True(second.HasRecoveryError);
        Assert.Contains(Localizer.Get("Document.Recovery.Failed").Split('{')[0].Trim(),
            second.RecoveryStatusText);
        Assert.Equal(adopted, second.RecoverySessionId);
        Assert.True(second.IsDirty);
    }

    [Fact]
    public async Task AutomaticSave_WritesANamedDocumentAndRetiresItsRecoverySession()
    {
        string document = CopyFixture();
        byte[] original = await File.ReadAllBytesAsync(document);
        await using var engine = new EngineService();
        var viewModel = new DocumentViewModel(engine, automaticSave: () => true);
        await viewModel.OpenAsync(document);
        LayoutSection body = viewModel.Designer.Sections.First(s => s.Type == SectionType.Body);
        await viewModel.Designer.AddElementAsync("label", body.Id, 16, 16);
        await viewModel.RefreshStateAsync();
        Assert.True(viewModel.IsDirty);

        await viewModel.ConsiderAutomaticSaveAsync();

        Assert.False(viewModel.HasError, viewModel.ErrorText);
        Assert.False(viewModel.IsDirty);
        byte[] saved = await File.ReadAllBytesAsync(document);
        Assert.NotEqual(original, saved);
        // The explicit write retires the unsaved-work session; a clean session is
        // begun lazily at the next checkpoint, so no recovery offer remains.
        Assert.True(string.IsNullOrEmpty(viewModel.RecoverySessionId));
        Assert.Null(viewModel.RecoveredFrom);
        Assert.DoesNotContain(await engine.RecoveryListAsync(),
                              session => !string.IsNullOrEmpty(session.Checkpoint));
    }

    [Fact]
    public async Task AutomaticSave_LeavesARecoveredDocumentToTheUser()
    {
        string document = CopyFixture();
        byte[] original = await File.ReadAllBytesAsync(document);
        string sourceSession;
        var firstEngine = new EngineService();
        try
        {
            var first = new DocumentViewModel(firstEngine, automaticSave: () => true);
            await first.OpenAsync(document);
            LayoutSection body = first.Designer.Sections.First(s => s.Type == SectionType.Body);
            await first.Designer.AddElementAsync("label", body.Id, 16, 16);
            sourceSession = (await first.CheckpointAsync())!.Session;
        }
        finally
        {
            await firstEngine.DisposeAsync();
        }

        await using var secondEngine = new EngineService();
        RecoverySessionInfo offer = await WaitForAbandonedAsync(secondEngine, sourceSession);
        RecoveryRecoverResult recovered = await secondEngine.RecoveryRecoverAsync(offer.Session);
        var second = new DocumentViewModel(secondEngine, automaticSave: () => true);
        await second.OpenAsync(recovered.Checkpoint);
        await second.AdoptRecoveredAsync(offer with
        {
            SourcePath = recovered.SourcePath,
            Checkpoint = recovered.Checkpoint,
        });
        // The status explains why the preference cannot act on this session, instead of
        // claiming protection the recovered document does not have.
        Assert.Equal(AutomaticSaveMode.Paused, second.AutomaticSaveState);
        Assert.True(second.CanResumeAutomaticSave);
        Assert.Contains(Localizer.Get("Document.AutoSave.Recovered"),
                        second.AutomaticSaveStatusDetail);
        LayoutSection secondBody = second.Designer.Sections.First(s => s.Type == SectionType.Body);
        await second.Designer.AddElementAsync("label", secondBody.Id, 200, 200);
        await second.RefreshStateAsync();
        Assert.True(second.IsDirty);

        await second.ConsiderAutomaticSaveAsync();

        // A recovered document is saved only explicitly, even with the preference on.
        Assert.True(second.IsDirty);
        Assert.Equal(original, await File.ReadAllBytesAsync(document));
        Assert.Equal(sourceSession, second.RecoveredFrom);
        Assert.Equal(AutomaticSaveMode.Paused, second.AutomaticSaveState);
        await second.DiscardRecoveryAsync();
    }

    [Fact]
    public async Task AutomaticSave_PausesOnAnExternalChange()
    {
        string document = CopyFixture();
        await using var engine = new EngineService();
        var viewModel = new DocumentViewModel(engine, automaticSave: () => true);
        await viewModel.OpenAsync(document);
        LayoutSection body = viewModel.Designer.Sections.First(s => s.Type == SectionType.Body);
        await viewModel.Designer.AddElementAsync("label", body.Id, 16, 16);
        await viewModel.RefreshStateAsync();
        Assert.True(viewModel.IsDirty);
        await viewModel.CheckpointAsync();
        Assert.False(string.IsNullOrEmpty(viewModel.RecoverySessionId));

        byte[] external = "changed by another application"u8.ToArray();
        await File.WriteAllBytesAsync(document, external);
        await viewModel.ConsiderAutomaticSaveAsync();

        // The automatic save pauses rather than overwriting the external edit; the
        // dirty work is still protected by its recovery checkpoint.
        Assert.True(viewModel.IsDirty);
        Assert.False(string.IsNullOrEmpty(viewModel.ErrorText));
        Assert.Equal(external, await File.ReadAllBytesAsync(document));
        Assert.False(string.IsNullOrEmpty(viewModel.RecoverySessionId));
    }

    [Fact]
    public async Task SecondCrash_OffersOneRecoveryAndKeepsTheNewerEdit()
    {
        string document = CopyFixture();
        byte[] original = await File.ReadAllBytesAsync(document);
        string workingSession;
        int expectedElements = 0;

        // First editor: one edit, checkpoint, then die without saving.
        var firstEngine = new EngineService();
        try
        {
            var first = new DocumentViewModel(firstEngine);
            await first.OpenAsync(document);
            LayoutSection body = first.Designer.Sections.First(s => s.Type == SectionType.Body);
            await first.Designer.AddElementAsync("label", body.Id, 16, 16);
            Assert.False(string.IsNullOrEmpty((await first.CheckpointAsync())!.Session));
        }
        finally
        {
            await firstEngine.DisposeAsync();
        }

        // Recover once, make a second distinct edit and checkpoint it.
        var secondEngine = new EngineService();
        try
        {
            RecoverySessionInfo firstOffer = Assert.Single(await secondEngine.RecoveryListAsync());
            RecoveryRecoverResult recovered = await secondEngine.RecoveryRecoverAsync(firstOffer.Session);
            var second = new DocumentViewModel(secondEngine);
            await second.OpenAsync(recovered.Checkpoint);
            await second.AdoptRecoveredAsync(firstOffer with
            {
                SourcePath = recovered.SourcePath,
                Checkpoint = recovered.Checkpoint,
            });
            LayoutSection body = second.Designer.Sections.First(s => s.Type == SectionType.Body);
            await second.Designer.AddElementAsync("label", body.Id, 200, 200);
            RecoveryCheckpointResult? checkpoint = await second.CheckpointAsync();
            Assert.NotNull(checkpoint);
            Assert.Equal(2, checkpoint!.Sequence);
            workingSession = second.RecoverySessionId!;
            expectedElements = second.Designer.Elements.Count;
            Assert.True(expectedElements >= 2);
        }
        finally
        {
            await secondEngine.DisposeAsync();
        }

        // The second crash offers exactly one session, and it carries edit B.
        await using var thirdEngine = new EngineService();
        RecoverySessionInfo offer = Assert.Single(await thirdEngine.RecoveryListAsync());
        Assert.Equal(workingSession, offer.Session);
        Assert.False(offer.Live);
        RecoveryRecoverResult secondRecovery = await thirdEngine.RecoveryRecoverAsync(offer.Session);
        var third = new DocumentViewModel(thirdEngine);
        await third.OpenAsync(secondRecovery.Checkpoint);
        Assert.True(third.HasDocument, third.ErrorText);
        Assert.Equal(expectedElements, third.Designer.Elements.Count);
        await third.AdoptRecoveredAsync(offer with
        {
            SourcePath = secondRecovery.SourcePath,
            Checkpoint = secondRecovery.Checkpoint,
        });
        Assert.Equal(workingSession, third.RecoveredFrom);
        Assert.Single(await thirdEngine.RecoveryListAsync());
        Assert.Equal(original, await File.ReadAllBytesAsync(document));
    }

    [Fact]
    public async Task Offer_GivesEachSessionItsOwnDecision()
    {
        await using var engine = new EngineService();
        var later = new RecoverySessionInfo("A", "First report", false, @"C:\reports\first.mad",
            7, true, DateTimeOffset.Now, 2048, @"C:\recovery\A\checkpoint-2.mad", false, 2);
        var second = new RecoverySessionInfo("B", "Untitled work", true, null,
            3, true, DateTimeOffset.Now, 512, @"C:\recovery\B\checkpoint-1.mad", false, 1);
        var offer = new RecoveryOfferViewModel(engine, new[] { later, second });

        Assert.Equal(2, offer.Items.Count);
        Assert.Equal("First report", offer.Items[0].Name);
        Assert.Equal("Untitled work", offer.Items[1].Name);
        Assert.Empty(offer.Recovered);
        Assert.Equal(Localizer.Get("Recovery.Later"), offer.CloseText);

        offer.ChooseRecover(offer.Items[1]);
        Assert.Single(offer.Recovered);
        Assert.Equal("B", offer.Recovered[0].Session.Session);
        Assert.Equal(Localizer.Get("Recovery.OpenSelected"), offer.CloseText);

        offer.ChooseLater(offer.Items[1]);
        Assert.Empty(offer.Recovered);
        Assert.Equal(Localizer.Get("Recovery.Later"), offer.CloseText);

        offer.ChooseRecover(offer.Items[0]);
        Assert.Single(offer.Recovered);
        Assert.Equal("A", offer.Recovered[0].Session.Session);
    }

    [Fact]
    public void AppPreferences_DefaultsOffAndPersistsTheOptIn()
    {
        string path = Path.Combine(_workRoot, "preferences.json");
        var preferences = new AppPreferences(path);
        Assert.False(preferences.AutomaticSave);

        preferences.SetAutomaticSave(true);
        Assert.True(new AppPreferences(path).AutomaticSave);

        preferences.SetAutomaticSave(false);
        Assert.False(new AppPreferences(path).AutomaticSave);
    }

    [Fact]
    public void RecoveryCheckpointCadence_IsFiveSecondsIdleOrSixtySecondsContinuous()
    {
        DateTime start = new(2026, 12, 13, 12, 0, 0, DateTimeKind.Utc);
        Assert.False(DocumentViewModel.RecoveryCheckpointDue(start, start, start.AddSeconds(4), false));
        Assert.True(DocumentViewModel.RecoveryCheckpointDue(start, start, start.AddSeconds(5), false));
        Assert.False(DocumentViewModel.RecoveryCheckpointDue(start.AddSeconds(59), start, start.AddSeconds(59), false));
        Assert.True(DocumentViewModel.RecoveryCheckpointDue(start.AddSeconds(60), start, start.AddSeconds(60), false));
        Assert.False(DocumentViewModel.RecoveryCheckpointDue(start, start, start.AddSeconds(120), true));
    }

    [Fact]
    public async Task AutomaticSave_StatusDistinguishesOffOnPausedAndResumes()
    {
        string document = CopyFixture();
        byte[] original = await File.ReadAllBytesAsync(document);
        bool enabled = false;
        await using var engine = new EngineService();
        var viewModel = new DocumentViewModel(engine, automaticSave: () => enabled);
        await viewModel.OpenAsync(document);

        Assert.Equal(AutomaticSaveMode.Off, viewModel.AutomaticSaveState);
        enabled = true;
        viewModel.NotifyAutomaticSavePreferenceChanged();
        Assert.Equal(AutomaticSaveMode.On, viewModel.AutomaticSaveState);

        LayoutSection body = viewModel.Designer.Sections.First(s => s.Type == SectionType.Body);
        await viewModel.Designer.AddElementAsync("label", body.Id, 16, 16);
        await viewModel.RefreshStateAsync();
        await viewModel.CheckpointAsync();
        await File.WriteAllBytesAsync(document, "external change"u8.ToArray());
        await viewModel.ConsiderAutomaticSaveAsync();

        Assert.Equal(AutomaticSaveMode.Paused, viewModel.AutomaticSaveState);
        Assert.True(viewModel.CanResumeAutomaticSave);
        Assert.Contains(Localizer.Get("Document.AutoSave.Paused"), viewModel.AutomaticSaveStatusText);
        Assert.False(string.IsNullOrEmpty(viewModel.AutomaticSaveStatusDetail));
        // Automatic saving and recovery are distinct: the pause is not a checkpoint failure.
        Assert.False(viewModel.HasRecoveryError);
        Assert.False(string.IsNullOrEmpty(viewModel.RecoverySessionId));

        // The underlying problem is resolved (the reviewed bytes are back); resume may
        // save then, and the external content was never overwritten by the pause path.
        await File.WriteAllBytesAsync(document, original);
        await viewModel.ResumeAutomaticSaveAsync();
        Assert.Equal(AutomaticSaveMode.On, viewModel.AutomaticSaveState);
        Assert.False(viewModel.HasError, viewModel.ErrorText);
        Assert.False(viewModel.IsDirty);
    }

    [Fact]
    public async Task CompetingSessions_ExportTheGenerationTheyReviewed()
    {
        string document = CopyFixture();
        await using var firstEngine = new EngineService();
        await using var secondEngine = new EngineService();
        var first = new DocumentViewModel(firstEngine);
        var second = new DocumentViewModel(secondEngine);
        await first.OpenAsync(document);
        await second.OpenAsync(document);

        Assert.True(await first.RefreshAsync(), first.ErrorText);
        string? reviewed = first.Viewer.GenerationText;
        Assert.False(string.IsNullOrEmpty(first.Viewer.GenerationText));
        Assert.True(await second.RefreshAsync(), second.ErrorText);
        Assert.NotEqual(first.Viewer.GenerationText, second.Viewer.GenerationText);

        // The first editor's result was reviewed before the second publication.
        // Exporting it must return that result, not the competing generation.
        NodeResult node = await firstEngine.NodeResultAsync(first.Handle);
        Assert.Equal(76, node.RowCount);
        Assert.False(string.IsNullOrEmpty(node.Generation));
        string csv = await firstEngine.ExportAsync(first.Handle, "csv", null, node.Generation);
        Assert.Equal(78, csv.Split("\r\n", StringSplitOptions.None).Length);
        NodeResult after = await firstEngine.NodeResultAsync(first.Handle);
        Assert.Equal(node.Generation, after.Generation);
        Assert.NotNull(reviewed);
    }

    [Fact]
    public async Task Viewer_DisplaysTheSelectedNodesGeneration()
    {
        await using var engine = new EngineService();
        var viewer = new ViewerViewModel(engine);
        Assert.False(viewer.HasGeneration);
        viewer.SetGeneration("gen-A", "2026-12-13T12:00:00Z");
        Assert.True(viewer.HasGeneration);
        Assert.Contains("gen-A", viewer.GenerationText);
        Assert.Contains("2026-12-13T12:00:00Z", viewer.GenerationText);
        viewer.SetGeneration("gen-B", null);
        Assert.Contains("gen-B", viewer.GenerationText);
        Assert.DoesNotContain("published", viewer.GenerationText);
    }

    [Fact]
    public async Task RecoveryWindow_BindsTwoIndependentRows()
    {
        await using var engine = new EngineService();
        var first = new RecoverySessionInfo("A", "First report", false, @"C:\reports\first.mad",
            7, true, DateTimeOffset.Now.AddMinutes(-2), 2048, @"C:\recovery\A\checkpoint-2.mad", false, 2);
        var second = new RecoverySessionInfo("B", "Untitled work", true, null,
            3, true, DateTimeOffset.Now.AddMinutes(-1), 512, @"C:\recovery\B\checkpoint-1.mad", false, 1);
        var offer = new RecoveryOfferViewModel(engine, new[] { first, second });
        Exception? failure = null;

        var thread = new Thread(() =>
        {
            try
            {
                var window = new RecoveryWindow
                {
                    DataContext = offer,
                    WindowStartupLocation = WindowStartupLocation.Manual,
                    Left = 0,
                    Top = 0,
                };
                window.Show();
                window.UpdateLayout();
                window.Close();
            }
            catch (Exception exception)
            {
                failure = exception;
            }
        });
        thread.SetApartmentState(ApartmentState.STA);
        thread.Start();
        thread.Join();

        Assert.Null(failure);
        Assert.Equal("First report", offer.Items[0].Name);
        Assert.Equal("Untitled work", offer.Items[1].Name);
        Assert.Contains("2 KB", offer.Items[0].DetailText);
    }
}
