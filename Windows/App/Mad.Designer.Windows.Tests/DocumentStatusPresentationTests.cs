//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT

using System.IO;
using System.Windows;
using System.Windows.Automation;
using System.Windows.Controls;
using System.Windows.Threading;
using System.Xml.Linq;
using Mad.Designer.Windows.Engine;
using Mad.Designer.Windows.Infrastructure;
using Mad.Designer.Windows.Models;
using Mad.Designer.Windows.ViewModels;

namespace Mad.Designer.Windows.Tests;

/// <summary>The document toolbar's restrained status presentation: the document-type pill
/// stays, ordinary autosave preference state lives in the File menu, result state is quiet
/// contextual text with no closed-document fallback, and paused automatic saving or recovery
/// failures get full-width alert bars with accessible properties.  The runtime checks drive
/// the actual XAML bindings and visibility on an STA thread against the source-built engine.</summary>
[Collection("Engine")]
public sealed class DocumentStatusPresentationTests : IDisposable
{
    private static readonly XNamespace P =
        "http://schemas.microsoft.com/winfx/2006/xaml/presentation";
    private static readonly XNamespace X =
        "http://schemas.microsoft.com/winfx/2006/xaml";
    private static readonly XNamespace Infra =
        "clr-namespace:Mad.Designer.Windows.Infrastructure";

    private readonly string _recoveryRoot;
    private readonly string? _previousRecoveryRoot;
    private readonly string _workRoot;

    public DocumentStatusPresentationTests()
    {
        _previousRecoveryRoot = Environment.GetEnvironmentVariable("MAD_RECOVERY_DIR");
        _recoveryRoot = Path.Combine(Path.GetTempPath(), $"mad-panel-recovery-{Guid.NewGuid():N}");
        _workRoot = Path.Combine(Path.GetTempPath(), $"mad-panel-work-{Guid.NewGuid():N}");
        Directory.CreateDirectory(_recoveryRoot);
        Directory.CreateDirectory(_workRoot);
        Environment.SetEnvironmentVariable("MAD_RECOVERY_DIR", _recoveryRoot);
    }

    public void Dispose()
    {
        Environment.SetEnvironmentVariable("MAD_RECOVERY_DIR", _previousRecoveryRoot);
        try { Directory.Delete(_recoveryRoot, recursive: true); } catch { }
        try { Directory.Delete(_workRoot, recursive: true); } catch { }
    }

    private static XDocument Load(params string[] relative) =>
        XDocument.Load(
            Path.Combine(MadPathResolver.RepoRoot(), Path.Combine(relative)),
            LoadOptions.SetLineInfo);

    private static XDocument Window => Load("Windows", "App", "Mad.Designer.Windows", "MainWindow.xaml");
    private static XDocument Theme => Load("Windows", "App", "Mad.Designer.Windows", "Themes", "Theme.xaml");

    private static XElement Named(XDocument document, string name) =>
        document.Descendants().Single(e => (string?)e.Attribute(X + "Name") == name);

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

    [Fact]
    public void MainWindow_UsesQuietStateTextMenuPreferenceAndConditionalAlerts()
    {
        string xaml = File.ReadAllText(Path.Combine(MadPathResolver.RepoRoot(),
            "Windows", "App", "Mad.Designer.Windows", "MainWindow.xaml"));
        Assert.DoesNotContain("AutoSaveBadge", xaml);
        Assert.DoesNotContain("#1F2937", xaml);
        Assert.DoesNotContain("#F9FAFB", xaml);

        // The existing document-type pill stays after the filename; result state is plain
        // quiet text gated on both the document and a real state.
        Assert.NotNull(Named(Window, "DocumentTypeBadge"));
        XElement state = Named(Window, "DocumentStateText");
        Assert.Equal(P + "TextBlock", state.Name);
        Assert.Equal("{StaticResource MAD.DocumentStateText}", (string?)state.Attribute("Style"));
        Assert.Equal("{Binding Document.ResultStateText}", (string?)state.Attribute("Text"));
        Assert.Equal("{Binding Document.ResultStateText}", (string?)state.Attribute("ToolTip"));
        Assert.Equal("Polite", (string?)state.Attribute("AutomationProperties.LiveSetting"));
        Assert.Contains("Document.HasResultState", (string?)state.Attribute("Visibility"));
        Assert.Contains("BoolToVis", (string?)state.Attribute("Visibility"));

        // Ordinary preference state stays with the checkable File menu command and is
        // exposed to assistive technology as item status/help text.
        XElement automaticSave = Named(Window, "AutomaticSaveItem");
        Assert.Equal("True", (string?)automaticSave.Attribute("IsCheckable"));
        Assert.Equal("ToggleAutomaticSave_Click", (string?)automaticSave.Attribute("Click"));
        Assert.Equal("{Binding Document.AutomaticSaveStatusDetail}",
            (string?)automaticSave.Attribute("ToolTip"));
        Assert.Equal("{Binding Document.AutomaticSaveStatusDetail}",
            (string?)automaticSave.Attribute("AutomationProperties.HelpText"));
        Assert.Equal("{Binding Document.AutomaticSaveStatusText}",
            (string?)automaticSave.Attribute("AutomationProperties.ItemStatus"));
    }

    [Fact]
    public void MainWindow_BindsPausedSaveAndRecoveryAlertBars()
    {
        XElement saveAlert = Named(Window, "AutomaticSaveAlertBar");
        Assert.Equal(P + "Border", saveAlert.Name);
        Assert.Equal("{StaticResource MAD.AlertBar}", (string?)saveAlert.Attribute("Style"));
        Assert.Contains("Document.CanResumeAutomaticSave", (string?)saveAlert.Attribute("Visibility"));
        Assert.Contains("BoolToVis", (string?)saveAlert.Attribute("Visibility"));

        XElement reason = saveAlert.Descendants(P + "TextBlock")
            .Single(t => (string?)t.Attribute("Text") == "{Binding Document.AutomaticSaveStatusDetail}");
        Assert.Equal("{StaticResource MAD.AlertText}", (string?)reason.Attribute("Style"));
        Assert.Equal("Assertive", (string?)reason.Attribute("AutomationProperties.LiveSetting"));
        Assert.Equal("{Binding Document.AutomaticSaveStatusDetail}",
            (string?)reason.Attribute("AutomationProperties.Name"));

        XElement resume = saveAlert.Descendants(P + "Button").Single();
        Assert.Equal("{Binding Document.ResumeAutomaticSaveCommand}", (string?)resume.Attribute("Command"));
        Assert.Contains("{infra:Loc Document.AutoSave.Resume}", (string?)resume.Attribute("Content"));
        Assert.Contains("{infra:Loc Document.AutoSave.Resume}", (string?)resume.Attribute("ToolTip"));
        Assert.Contains("{infra:Loc Document.AutoSave.Resume}", (string?)resume.Attribute("AutomationProperties.Name"));

        XElement recoveryAlert = Named(Window, "RecoveryAlertBar");
        Assert.Equal(P + "Border", recoveryAlert.Name);
        Assert.Equal("{StaticResource MAD.AlertBar}", (string?)recoveryAlert.Attribute("Style"));
        Assert.Contains("Document.HasRecoveryError", (string?)recoveryAlert.Attribute("Visibility"));
        Assert.Contains("BoolToVis", (string?)recoveryAlert.Attribute("Visibility"));
        XElement recoveryText = recoveryAlert.Elements(P + "TextBlock").Single();
        Assert.Equal("{Binding Document.RecoveryStatusText}", (string?)recoveryText.Attribute("Text"));
        Assert.Equal("{StaticResource MAD.AlertText}", (string?)recoveryText.Attribute("Style"));
        Assert.Equal("Assertive", (string?)recoveryText.Attribute("AutomationProperties.LiveSetting"));
        Assert.Equal("{Binding Document.RecoveryStatusText}",
            (string?)recoveryText.Attribute("AutomationProperties.Name"));
    }

    [Fact]
    public void Theme_DefinesSharedStateAndAlertStylesWithoutHardCodedColours()
    {
        XElement state = Theme.Descendants(P + "Style")
            .Single(s => (string?)s.Attribute(X + "Key") == "MAD.DocumentStateText");
        Assert.Equal("TextBlock", (string?)state.Attribute("TargetType"));
        Assert.Equal("{StaticResource MAD.SecondaryText}", (string?)state.Attribute("BasedOn"));
        Assert.DoesNotContain("#", state.ToString());

        XElement alertBar = Theme.Descendants(P + "Style")
            .Single(s => (string?)s.Attribute(X + "Key") == "MAD.AlertBar");
        Assert.Equal("Border", (string?)alertBar.Attribute("TargetType"));
        var barSetters = alertBar.Elements(P + "Setter")
            .ToDictionary(s => (string)s.Attribute("Property")!, s => (string?)s.Attribute("Value"));
        Assert.Equal("{DynamicResource CardBackgroundFillColorDefaultBrush}", barSetters["Background"]);
        Assert.Equal("{DynamicResource DividerStrokeColorDefaultBrush}", barSetters["BorderBrush"]);
        Assert.Equal("{StaticResource MAD.Padding.CommandBar}", barSetters["Padding"]);

        XElement alertText = Theme.Descendants(P + "Style")
            .Single(s => (string?)s.Attribute(X + "Key") == "MAD.AlertText");
        Assert.Equal("{StaticResource MAD.ErrorText}", (string?)alertText.Attribute("BasedOn"));
        var textSetters = alertText.Elements(P + "Setter")
            .ToDictionary(s => (string)s.Attribute("Property")!, s => (string?)s.Attribute("Value"));
        Assert.Equal("Wrap", textSetters["TextWrapping"]);
        Assert.DoesNotContain("#", alertText.ToString());
    }

    [Fact]
    public async Task DocumentState_DistinguishesDirtyLayoutStaleQueryPreviewAndPublished()
    {
        string document = CopyFixture();
        await using var engine = new EngineService();
        var viewModel = new DocumentViewModel(engine);

        Assert.Equal("", viewModel.ResultStateText);
        Assert.False(viewModel.HasResultState);

        Assert.True(await viewModel.OpenAsync(document), viewModel.ErrorText);
        Assert.Equal("", viewModel.ResultStateText);
        Assert.False(viewModel.HasResultState);

        Assert.True(await viewModel.RefreshAsync(), viewModel.ErrorText);
        Assert.True(viewModel.IsPublished);
        Assert.Equal(Localizer.Get("Document.State.Published"), viewModel.ResultStateText);
        Assert.True(viewModel.HasResultState);

        LayoutSection body = viewModel.Designer.Sections.First(s => s.Type == SectionType.Body);
        await viewModel.Designer.AddElementAsync("label", body.Id, 16, 16);
        await viewModel.RefreshStateAsync();
        Assert.True(viewModel.IsDirty);
        Assert.True(viewModel.IsResultStale);
        Assert.Contains(Localizer.Get("Document.State.Dirty"), viewModel.ResultStateText);
        Assert.Contains(Localizer.Get("Document.State.Stale"), viewModel.ResultStateText);
        Assert.DoesNotContain(Localizer.Get("Document.State.Published"), viewModel.ResultStateText);

        // Refreshing an unsaved definition yields a session preview, never a publication.
        Assert.True(await viewModel.RefreshAsync(), viewModel.ErrorText);
        Assert.True(viewModel.HasSessionResult);
        Assert.False(viewModel.IsPublished);
        Assert.False(viewModel.IsResultStale);
        Assert.Contains(Localizer.Get("Document.State.Dirty"), viewModel.ResultStateText);
        Assert.Contains(Localizer.Get("Document.State.Preview"), viewModel.ResultStateText);
        Assert.DoesNotContain(Localizer.Get("Document.State.Stale"), viewModel.ResultStateText);
        Assert.DoesNotContain(Localizer.Get("Document.State.Published"), viewModel.ResultStateText);

        await viewModel.DiscardRecoveryAsync();
    }

    [Fact]
    public void Window_ActualVisibilityTracksStartupFailedOpenLoadedRefreshedEditedAndSwitch()
    {
        string recovery = _recoveryRoot;
        bool enabled = false;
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
                    await using var engine = new EngineService();
                    var viewModel = new MainWindowViewModel(engine, automaticSave: () => enabled);
                    var window = new MainWindow(offerRecoveryOnRender: false)
                    {
                        WindowStartupLocation = WindowStartupLocation.Manual,
                        Left = 0,
                        Top = 0,
                        Width = 1200,
                        Height = 760,
                        DataContext = viewModel,
                    };
                    try
                    {
                        window.Show();
                        window.UpdateLayout();

                        var state = (TextBlock)window.FindName("DocumentStateText")!;
                        var typeBadge = (Border)window.FindName("DocumentTypeBadge")!;
                        var saveAlert = (Border)window.FindName("AutomaticSaveAlertBar")!;
                        var recoveryAlert = (Border)window.FindName("RecoveryAlertBar")!;
                        Assert.Equal(Visibility.Collapsed, state.Visibility);
                        Assert.Equal(Visibility.Collapsed, typeBadge.Visibility);
                        Assert.Equal(Visibility.Collapsed, saveAlert.Visibility);
                        Assert.Equal(Visibility.Collapsed, recoveryAlert.Visibility);

                        // A failed open from startup keeps the welcome screen free of
                        // document badges while still showing the genuine failure.
                        Assert.False(await viewModel.OpenPathAsync("no-such-report.mad"));
                        window.UpdateLayout();
                        Assert.True(viewModel.Document.HasError);
                        TextBlock toolbarFailure = FindDescendants<TextBlock>(window).Single(t =>
                            t.GetBindingExpression(TextBlock.TextProperty)?.ParentBinding.Path.Path ==
                            "Document.ErrorText");
                        Assert.True(toolbarFailure.IsVisible);
                        Assert.False(string.IsNullOrWhiteSpace(toolbarFailure.Text));
                        Assert.Equal(Visibility.Collapsed, state.Visibility);
                        Assert.Equal(Visibility.Collapsed, typeBadge.Visibility);
                        Assert.Equal(Visibility.Collapsed, saveAlert.Visibility);
                        Assert.Equal(Visibility.Collapsed, recoveryAlert.Visibility);
                        Assert.DoesNotContain(FindDescendants<TextBlock>(window),
                            block => block.IsVisible
                                && block.Text == Localizer.Get("Document.State.NeverRefreshed"));

                        string document = CopyFixture();
                        Assert.True(await viewModel.OpenPathAsync(document), viewModel.Document.ErrorText);
                        window.UpdateLayout();
                        Assert.Equal(Visibility.Visible, typeBadge.Visibility);
                        Assert.Equal(Localizer.Get("Document.TypeStandard"),
                            Assert.IsType<TextBlock>(typeBadge.Child).Text);
                        // A freshly opened document has no noisy result notice.
                        Assert.Equal(Visibility.Collapsed, state.Visibility);

                        Assert.True(await viewModel.Document.RefreshAsync(), viewModel.Document.ErrorText);
                        window.UpdateLayout();
                        Assert.Equal(Visibility.Visible, state.Visibility);
                        Assert.Equal(Localizer.Get("Document.State.Published"), state.Text);
                        Assert.Equal(state.Text, state.ToolTip);
                        Assert.Equal(state.Text, AutomationProperties.GetName(state));

                        LayoutSection body = viewModel.Document.Designer.Sections
                            .First(s => s.Type == SectionType.Body);
                        await viewModel.Document.Designer.AddElementAsync("label", body.Id, 16, 16);
                        await viewModel.Document.RefreshStateAsync();
                        window.UpdateLayout();
                        Assert.Equal(Visibility.Visible, state.Visibility);
                        Assert.Contains(Localizer.Get("Document.State.Dirty"), state.Text);
                        Assert.Contains(Localizer.Get("Document.State.Stale"), state.Text);
                        Assert.DoesNotContain(Localizer.Get("Document.State.Published"), state.Text);

                        // Replacing the document starts from its own clean result state;
                        // the previous publication and dirty flags must not leak across.
                        Assert.True(await viewModel.OpenPathAsync(CopyFixture()), viewModel.Document.ErrorText);
                        window.UpdateLayout();
                        Assert.False(viewModel.Document.IsPublished);
                        Assert.False(viewModel.Document.IsDirty);
                        Assert.Equal(Visibility.Collapsed, state.Visibility);
                        Assert.Equal(Visibility.Visible, typeBadge.Visibility);

                        // A failed open while a document is already open must keep
                        // the prior document and recent list, and surface the failure.
                        string preservedPath = viewModel.Document.FilePath!;
                        int recentBefore = viewModel.RecentFiles.Count;
                        Assert.False(await viewModel.OpenPathAsync(
                            Path.Combine(_workRoot, "missing-next-report.mad")));
                        window.UpdateLayout();
                        Assert.True(viewModel.Document.HasDocument);
                        Assert.Equal(preservedPath, viewModel.Document.FilePath);
                        Assert.Equal(recentBefore, viewModel.RecentFiles.Count);
                        Assert.True(viewModel.Document.HasError);
                        TextBlock failedOpenError = FindDescendants<TextBlock>(window).Single(t =>
                            t.GetBindingExpression(TextBlock.TextProperty)?.ParentBinding.Path.Path ==
                            "Document.ErrorText");
                        Assert.True(failedOpenError.IsVisible);
                        Assert.False(string.IsNullOrWhiteSpace(failedOpenError.Text));
                    }
                    finally
                    {
                        window.Close();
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
        Assert.Null(failure);
    }

    [Fact]
    public void Window_ShowsFullPausedReasonResumeAndRecoveryFailureAlerts()
    {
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
                    var engine = new EngineService();
                    bool enabled = true;
                    var viewModel = new MainWindowViewModel(engine, automaticSave: () => enabled);
                    var window = new MainWindow(offerRecoveryOnRender: false)
                    {
                        WindowStartupLocation = WindowStartupLocation.Manual,
                        Left = 0,
                        Top = 0,
                        Width = 1200,
                        Height = 760,
                        DataContext = viewModel,
                    };
                    try
                    {
                        window.Show();
                        window.UpdateLayout();
                        string document = CopyFixture();
                        Assert.True(await viewModel.OpenPathAsync(document), viewModel.Document.ErrorText);
                        viewModel.Document.NotifyAutomaticSavePreferenceChanged();
                        LayoutSection body = viewModel.Document.Designer.Sections
                            .First(s => s.Type == SectionType.Body);
                        await viewModel.Document.Designer.AddElementAsync("label", body.Id, 16, 16);
                        await viewModel.Document.RefreshStateAsync();
                        await viewModel.Document.CheckpointAsync();

                        await File.WriteAllTextAsync(document, "changed by another application");
                        await viewModel.Document.ConsiderAutomaticSaveAsync();
                        window.UpdateLayout();

                        var saveAlert = (Border)window.FindName("AutomaticSaveAlertBar")!;
                        Assert.Equal(Visibility.Visible, saveAlert.Visibility);
                        TextBlock reason = FindDescendants<TextBlock>(saveAlert).Single(t =>
                            t.GetBindingExpression(TextBlock.TextProperty)?.ParentBinding.Path.Path ==
                            "Document.AutomaticSaveStatusDetail");
                        Assert.StartsWith(Localizer.Get("Document.AutoSave.Paused.Tooltip").Split('{')[0].Trim(),
                            reason.Text);
                        Assert.Equal(reason.Text, AutomationProperties.GetName(reason));
                        Assert.Equal(AutomationLiveSetting.Assertive, AutomationProperties.GetLiveSetting(reason));
                        Button resume = FindDescendants<Button>(saveAlert).Single();
                        Assert.Equal(Visibility.Visible, resume.Visibility);
                        Assert.True(resume.IsEnabled);
                        Assert.Equal(Localizer.Get("Document.AutoSave.Resume"), resume.Content);
                        Assert.Same(viewModel.Document.ResumeAutomaticSaveCommand, resume.Command);
                        TextBlock? toolbarError = FindDescendants<TextBlock>(window).FirstOrDefault(t =>
                            t.GetBindingExpression(TextBlock.TextProperty)?.ParentBinding.Path.Path ==
                            "Document.ErrorText");
                        Assert.NotNull(toolbarError);
                        Assert.False(toolbarError!.IsVisible);
                        var menuSave = (MenuItem)window.FindName("AutomaticSaveItem")!;
                        Assert.Equal(Localizer.Get("Document.AutoSave.Paused"),
                            AutomationProperties.GetItemStatus(menuSave));
                        Assert.Equal(reason.Text, AutomationProperties.GetHelpText(menuSave));

                        // Turning the preference off collapses the paused alert and
                        // returns the same error to the toolbar; turning it back on
                        // restores the alert and suppresses only the duplicate line.
                        enabled = false;
                        viewModel.Document.NotifyAutomaticSavePreferenceChanged();
                        window.UpdateLayout();
                        Assert.Equal(Visibility.Collapsed, saveAlert.Visibility);
                        Assert.True(toolbarError.IsVisible);
                        Assert.False(string.IsNullOrWhiteSpace(toolbarError.Text));
                        Assert.Equal(Localizer.Get("Document.AutoSave.Off"),
                            AutomationProperties.GetItemStatus(menuSave));
                        enabled = true;
                        viewModel.Document.NotifyAutomaticSavePreferenceChanged();
                        window.UpdateLayout();
                        Assert.Equal(Visibility.Visible, saveAlert.Visibility);
                        Assert.False(toolbarError.IsVisible);

                        // Stop the test engine: an unrelated failed manual save must
                        // remain visible while the old pause alert still shows, and the
                        // next live-state poll is a recovery failure shown in full.
                        await engine.ShutdownAsync();
                        await viewModel.Document.SaveAsync();
                        window.UpdateLayout();
                        Assert.True(toolbarError.IsVisible);
                        Assert.False(string.IsNullOrWhiteSpace(toolbarError.Text));
                        Assert.NotEqual(reason.Text, toolbarError.Text);
                        Assert.Equal(Visibility.Visible, saveAlert.Visibility);
                        await viewModel.Document.RefreshStateAsync();
                        window.UpdateLayout();
                        var recoveryAlert = (Border)window.FindName("RecoveryAlertBar")!;
                        Assert.Equal(Visibility.Visible, recoveryAlert.Visibility);
                        TextBlock recovery = Assert.IsType<TextBlock>(recoveryAlert.Child);
                        Assert.StartsWith(Localizer.Get("Document.Recovery.Failed").Split('{')[0].Trim(),
                            recovery.Text);
                        Assert.Equal(recovery.Text, AutomationProperties.GetName(recovery));
                        Assert.Equal(AutomationLiveSetting.Assertive, AutomationProperties.GetLiveSetting(recovery));
                    }
                    finally
                    {
                        window.Close();
                        await engine.DisposeAsync();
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
        Assert.Null(failure);
    }

    [Fact]
    public void RecoveryAlert_ClearsAfterCheckpointSuccessAndRefreshesDocumentInfo()
    {
        Exception? failure = null;
        var thread = new Thread(() =>
        {
            Dispatcher? dispatcher = null;
            dispatcher = Dispatcher.CurrentDispatcher;
            SynchronizationContext.SetSynchronizationContext(new DispatcherSynchronizationContext(dispatcher));
            dispatcher.InvokeAsync(async () =>
            {
                MainWindow? window = null;
                try
                {
                    await using var engine = new EngineService();
                    var viewModel = new MainWindowViewModel(engine, automaticSave: () => false);
                    window = new MainWindow(offerRecoveryOnRender: false)
                    {
                        WindowStartupLocation = WindowStartupLocation.Manual,
                        Left = 0,
                        Top = 0,
                        Width = 1200,
                        Height = 760,
                        DataContext = viewModel,
                    };
                    window.Show();
                    window.UpdateLayout();
                    string document = CopyFixture();
                    Assert.True(await viewModel.OpenPathAsync(document), viewModel.Document.ErrorText);
                    var doc = viewModel.Document;
                    LayoutSection body = doc.Designer.Sections.First(s => s.Type == SectionType.Body);
                    await doc.Designer.AddElementAsync("label", body.Id, 16, 16);
                    await doc.RefreshStateAsync();
                    RecoveryCheckpointResult? first = await doc.CheckpointAsync();
                    Assert.NotNull(first);
                    Assert.False(string.IsNullOrEmpty(first!.Session));
                    Assert.False(string.IsNullOrEmpty(first.Checkpoint));
                    await doc.RefreshStateAsync();
                    Assert.False(doc.HasRecoveryError);
                    var alert = (Border)window.FindName("RecoveryAlertBar")!;
                    Assert.Equal(Visibility.Collapsed, alert.Visibility);

                    // Make the next revision's checkpoint fail deterministically by
                    // occupying its revision sidecar path with a directory.
                    await doc.Designer.AddElementAsync("label", body.Id, 40, 16);
                    await doc.RefreshStateAsync();
                    string sessionDirectory = Path.GetDirectoryName(first.Checkpoint!)!;
                    string blocker = Path.Combine(sessionDirectory,
                        $"checkpoint-{first.Sequence + 1}.revision");
                    Directory.CreateDirectory(blocker);
                    try
                    {
                        Mad.Client.MadEngineException firstFailure =
                            await Assert.ThrowsAsync<Mad.Client.MadEngineException>(
                                () => doc.CheckpointAsync());
                        Assert.Contains("checkpoint revision", firstFailure.Message,
                            StringComparison.OrdinalIgnoreCase);
                        await doc.RefreshStateAsync();
                        Assert.True(doc.HasRecoveryError);
                        Assert.False(string.IsNullOrEmpty(doc.RecoveryError));
                        Assert.StartsWith(Localizer.Get("Document.Recovery.Failed").Split('{')[0].Trim(),
                            doc.RecoveryStatusText);
                        window.UpdateLayout();
                        Assert.Equal(Visibility.Visible, alert.Visibility);

                        // Another unsuccessful checkpoint while the blocker remains
                        // must not clear the unresolved recovery error.
                        Mad.Client.MadEngineException secondFailure =
                            await Assert.ThrowsAsync<Mad.Client.MadEngineException>(
                                () => doc.CheckpointAsync());
                        Assert.Contains("checkpoint revision", secondFailure.Message,
                            StringComparison.OrdinalIgnoreCase);
                        await doc.RefreshStateAsync();
                        Assert.True(doc.HasRecoveryError);
                        window.UpdateLayout();
                        Assert.Equal(Visibility.Visible, alert.Visibility);
                    }
                    finally
                    {
                        if (Directory.Exists(blocker)) Directory.Delete(blocker);
                    }

                    RecoveryCheckpointResult? second = await doc.CheckpointAsync();
                    Assert.NotNull(second);
                    Assert.False(second!.Unchanged);
                    Assert.NotEqual(first.Checkpoint, second.Checkpoint);
                    Assert.True(File.Exists(second.Checkpoint));
                    // The obstacle is gone, but the client keeps the last known error
                    // until the engine's document-info reports the corrected state.
                    Assert.True(doc.HasRecoveryError);
                    window.UpdateLayout();
                    Assert.Equal(Visibility.Visible, alert.Visibility);
                    await doc.RefreshStateAsync();
                    Assert.False(doc.HasRecoveryError);
                    Assert.Equal("", doc.RecoveryStatusText);
                    window.UpdateLayout();
                    Assert.Equal(Visibility.Collapsed, alert.Visibility);
                    RecoverySessionInfo? listed = (await engine.RecoveryListAsync())
                        .FirstOrDefault(s => s.Session == first.Session);
                    Assert.NotNull(listed);
                    Assert.Equal(second.Checkpoint, listed!.Checkpoint);
                    RecoveryRecoverResult recovered = await engine.RecoveryRecoverAsync(first.Session);
                    Assert.Equal(second.Checkpoint, recovered.Checkpoint);
                    Assert.True(File.Exists(recovered.Checkpoint));
                    await doc.DiscardRecoveryAsync();
                }
                catch (Exception exception)
                {
                    failure = exception;
                }
                finally
                {
                    window?.Close();
                    dispatcher.InvokeShutdown();
                }
            });
            Dispatcher.Run();
        });
        thread.SetApartmentState(ApartmentState.STA);
        thread.Start();
        thread.Join();
        Assert.Null(failure);
    }

    private static IEnumerable<T> FindDescendants<T>(DependencyObject root) where T : DependencyObject
    {
        for (int i = 0; i < System.Windows.Media.VisualTreeHelper.GetChildrenCount(root); i++)
        {
            DependencyObject child = System.Windows.Media.VisualTreeHelper.GetChild(root, i);
            if (child is T match) yield return match;
            foreach (T descendant in FindDescendants<T>(child)) yield return descendant;
        }
    }
}
