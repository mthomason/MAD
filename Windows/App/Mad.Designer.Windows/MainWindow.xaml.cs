//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT

using System.ComponentModel;
using System.IO;
using System.Windows;
using Mad.Designer.Windows.Engine;
using Mad.Designer.Windows.Infrastructure;
using Mad.Designer.Windows.Models;
using Mad.Designer.Windows.ViewModels;
using Mad.Designer.Windows.Views;

namespace Mad.Designer.Windows;

public partial class MainWindow : Window
{
    private readonly EngineService _engine = new();
    private readonly ICredentialStore _credentials = new WindowsCredentialStore();
    private readonly RecentFilesService _recentFiles = new();
    private readonly AppPreferences _preferences = new();
    private readonly MainWindowViewModel _viewModel;
    private readonly bool _offerRecoveryOnRender;
    private bool _allowClose;
    private bool _offeringRecovery;

    public MainWindow() : this(offerRecoveryOnRender: true)
    {
    }

    /// <summary>The launcher's window offers recovery once.  A window opened to show
    /// an already-recovered report must not offer the same sessions again.</summary>
    public MainWindow(bool offerRecoveryOnRender)
    {
        InitializeComponent();
        _offerRecoveryOnRender = offerRecoveryOnRender;
        _viewModel = new MainWindowViewModel(
            _engine,
            openAbout: OpenAboutWindow,
            exportPath: ShowExportSaveDialog,
            newDocument: () => OpenConnectionWindow(false),
            newComposition: NewComposition,
            editConnection: () => OpenConnectionWindow(true),
            importChild: ImportChild,
            recentFiles: _recentFiles.Get(),
            saveAsPath: ShowSaveDocumentDialog,
            credentials: _credentials,
            persistRecent: _recentFiles.Add,
            sourceCredentialPrompt: PromptForSourceCredential,
            editSourceConnection: () => _ = OpenSourceConnectionWindowAsync(),
            automaticSave: () => _preferences.AutomaticSave,
            confirmReplace: ConfirmReplaceAsync);
        AutomaticSaveItem.IsChecked = _preferences.AutomaticSave;
        DataContext = _viewModel;
        _viewModel.Document.PropertyChanged += OnDocumentPropertyChanged;
        _viewModel.Document.Composition.PropertyChanged += OnCompositionPropertyChanged;
        ApplyCompositionLayout();
        WindowSizing.FitToWorkArea(this);
    }

    private const double CompositionDockedWidth = 300.0;
    private double _dockedCompositionWidth = CompositionDockedWidth;

    /// <summary>The Composition pane is absent for a Standard Report, docked at a sensible
    /// width for a composition, and takes the content area when expanded.</summary>
    private void ApplyCompositionLayout()
    {
        bool composed = _viewModel.Document.HasDocument && _viewModel.Document.IsComposed;
        if (!composed)
        {
            CompositionColumn.Width = new GridLength(0);
            CompositionSplitterColumn.Width = new GridLength(0);
            WorkspaceColumn.Width = new GridLength(1, GridUnitType.Star);
            return;
        }

        if (_viewModel.Document.Composition.IsExpanded)
        {
            if (CompositionColumn.ActualWidth > 0) _dockedCompositionWidth = CompositionColumn.ActualWidth;
            CompositionColumn.Width = new GridLength(1, GridUnitType.Star);
            CompositionSplitterColumn.Width = new GridLength(0);
            WorkspaceColumn.Width = new GridLength(0);
        }
        else
        {
            CompositionColumn.Width = new GridLength(Math.Max(240, _dockedCompositionWidth));
            CompositionSplitterColumn.Width = new GridLength(5);
            WorkspaceColumn.Width = new GridLength(1, GridUnitType.Star);
        }
    }

    private void OnDocumentPropertyChanged(object? sender, PropertyChangedEventArgs e)
    {
        if (e.PropertyName is not (nameof(DocumentViewModel.IsComposed) or nameof(DocumentViewModel.HasDocument)))
        {
            return;
        }
        if (!_viewModel.Document.IsComposed)
        {
            _viewModel.Document.Composition.Collapse();
        }
        ApplyCompositionLayout();
    }

    private void OnCompositionPropertyChanged(object? sender, PropertyChangedEventArgs e)
    {
        if (e.PropertyName == nameof(CompositionViewModel.IsExpanded)) ApplyCompositionLayout();
    }

    private void CompositionExpand_Click(object sender, RoutedEventArgs e)
        => _viewModel.Document.Composition.ToggleExpanded();

    /// <summary>The opt-in preference for saving named documents automatically.  It
    /// defaults off and is independent of recovery, which stays on.</summary>
    private void ToggleAutomaticSave_Click(object sender, RoutedEventArgs e)
    {
        _preferences.SetAutomaticSave(AutomaticSaveItem.IsChecked);
        _viewModel.Document.NotifyAutomaticSavePreferenceChanged();
    }

    private async void OpenAboutWindow()
    {
        // Ask the engine this app launched for its identity.  A null answer -- an older
        // engine, an engine that failed to start -- makes the About line read "unknown".
        var engine = await _engine.EngineInfoAsync();
        var window = new AboutWindow
        {
            DataContext = new AboutViewModel(BuildInfo.Load(), engine),
            Owner = this,
        };
        window.Show();
    }

    /// <summary>The save dialog for the Viewer's export format selector. The extension comes
    /// from the same catalogue the view model exports with, so the dialog and the engine
    /// cannot disagree about a format's file type.</summary>
    private string? ShowExportSaveDialog(string format)
    {
        var metadata = ViewerViewModel.ExportFormats.FirstOrDefault(f => f.Format == format);
        string extension = metadata?.Extension ?? "txt";

        string stem = Path.GetFileNameWithoutExtension(_viewModel.Document.FileName);
        if (string.IsNullOrEmpty(stem)) stem = Localizer.Get("Dialog.DefaultReport");

        var dialog = new Microsoft.Win32.SaveFileDialog
        {
            Filter = Localizer.Format("Dialog.ReportFilter", extension),
            DefaultExt = extension,
            AddExtension = true,
            FileName = $"{stem}.{extension}",
        };
        return dialog.ShowDialog() == true ? dialog.FileName : null;
    }

    private string? ShowSaveDocumentDialog()
    {
        var dialog = new Microsoft.Win32.SaveFileDialog
        {
            Filter = Localizer.Get("Dialog.SaveMadFilter"),
            FileName = Localizer.Get("Dialog.DefaultReportFile"),
        };
        return dialog.ShowDialog() == true ? dialog.FileName : null;
    }

    private async Task OpenPathAsync(string path)
    {
        await _viewModel.OpenPathAsync(path);
    }

    /// <summary>File ▸ New Composition…: creates an empty composition (a root, no children),
    /// then opens it in the Query workspace so the author can add sources and join them.</summary>
    private async void NewComposition()
    {
        if (_viewModel.Document.IsBusy || _viewModel.Document.Viewer.IsExporting) return;
        if (!await ConfirmReplaceAsync()) return;
        var dialog = new Microsoft.Win32.SaveFileDialog
        {
            Filter = Localizer.Get("Dialog.SaveMadFilter"),
            FileName = Localizer.Get("Dialog.DefaultReportFile"),
        };
        if (dialog.ShowDialog() != true) return;

        try
        {
            OpenResult created = await _engine.CreateEmptyAsync(dialog.FileName);
            await _engine.AddRootAsync(created.Handle, "root");
            await _viewModel.AdoptCreatedAsync(created, dialog.FileName);
        }
        catch (Exception exception)
        {
            _viewModel.Document.ReportFailure(exception.Message);
        }
    }

    /// <summary>File ▸ Import…: imports an existing .mad as a child of the composed root.</summary>
    private async void ImportChild()
    {
        var dialog = new Microsoft.Win32.OpenFileDialog
        {
            Filter = Localizer.Get("Dialog.OpenMadFilter"),
        };
        if (dialog.ShowDialog() != true) return;

        await _viewModel.Document.ImportChildAsync(dialog.FileName);
    }

    /// <summary>Opens the connection assistant in create mode (New Document) or edit mode
    /// (Database Connection…), and adopts the result back into the open document.</summary>
    private async void OpenConnectionWindow(bool isEdit)
    {
        if (!isEdit && (_viewModel.Document.IsBusy || _viewModel.Document.Viewer.IsExporting)) return;
        if (!isEdit && !await ConfirmReplaceAsync()) return;
        try
        {
            ConnectionSpec? initial = null;
            if (isEdit)
            {
                initial = await _viewModel.Document.GetConnectionAsync();
                if (initial == null)
                {
                    return; // no document is open
                }
            }

            var window = new ConnectionWindow(_engine, _credentials, isEdit, initial) { Owner = this };
            window.ShowDialog();

            if (isEdit)
            {
                if (window.ViewModel.Submitted && window.ViewModel.ResultSpec is ConnectionSpec spec)
                {
                    await _viewModel.Document.ApplyConnectionAsync(spec);
                    // The edit sheet's checkbox was previously ignored; honor it only
                    // after the reconnect and refresh proved the credential works.
                    if (!_viewModel.Document.HasError && window.ViewModel.SaveCredentials
                        && spec.CredentialKey is string key)
                    {
                        _credentials.Save(key, spec.Username ?? "", spec.Password ?? "");
                    }
                }
            }
            else if (window.ViewModel.Created is OpenResult created && window.ViewModel.CreatePath is string path)
            {
                await _viewModel.AdoptCreatedAsync(created, path);
            }
        }
        catch (Exception exception)
        {
            _viewModel.Document.ReportFailure(exception.Message);
        }
    }

    /// <summary>Prompts for one composition source's password.  Host, port, database and
    /// the username hint are prefilled and the password is empty; the status line names
    /// the source.  Answers null when the user cancels.</summary>
    private Task<SourceCredentialResult?> PromptForSourceCredential(SourceCredentialPrompt prompt)
    {
        var window = new ConnectionWindow(_engine, _credentials, isEdit: true, prompt.Initial,
            statusPrompt: prompt.Message, prefillStoredCredentials: false) { Owner = this };
        window.ShowDialog();
        if (!window.ViewModel.Submitted || window.ViewModel.ResultSpec is not ConnectionSpec spec)
        {
            return Task.FromResult<SourceCredentialResult?>(null);
        }
        return Task.FromResult<SourceCredentialResult?>(
            new SourceCredentialResult(spec, window.ViewModel.SaveCredentials));
    }

    /// <summary>Per-source "Connection…": edits the selected source's connection only,
    /// then reloads and refreshes through the per-source credential path.</summary>
    private async Task OpenSourceConnectionWindowAsync()
    {
        QueryInfo? source = _viewModel.Document.SelectedSourceQuery;
        if (source == null) return;

        try
        {
            ConnectionSpec? initial = await _viewModel.Document.GetSourceConnectionAsync(source.Id);
            if (initial == null) return;

            string prompt = Localizer.Format("Document.SourceConnection.Prompt", source.Name);
            var window = new ConnectionWindow(_engine, _credentials, isEdit: true, initial,
                statusPrompt: prompt) { Owner = this };
            window.ShowDialog();

            if (window.ViewModel.Submitted && window.ViewModel.ResultSpec is ConnectionSpec spec)
            {
                await _viewModel.Document.ApplySourceConnectionAsync(
                    source.Id, spec, window.ViewModel.SaveCredentials);
            }
        }
        catch (Exception exception)
        {
            _viewModel.Document.ReportFailure(exception.Message);
        }
    }

    protected override async void OnContentRendered(EventArgs e)
    {
        base.OnContentRendered(e);

        if (!_offerRecoveryOnRender) return;

        // Offer durable recovery before opening anything.  A recovered checkpoint is a
        // dirty working document bound to its original path; the original bytes are
        // unchanged until the user explicitly saves.
        bool recovered = await OfferRecoveryAsync();
        if (recovered) return;

        // Launch into the empty main window; open a document only when one was
        // passed on the command line (double-click association). No auto-open, no
        // file dialog.
        string? document = FindCommandLineDocument();
        if (document != null)
        {
            await OpenPathAsync(document);
        }
    }

    /// <summary>Offers every abandoned session for an independent recovery, discard or
    /// later choice.  A live session belongs to another window and is never touched.
    /// Each recovered report opens in its own window, so a second recovery can never
    /// replace the first one's dirty document.</summary>
    private async Task<bool> OfferRecoveryAsync()
    {
        if (_offeringRecovery) return false;
        _offeringRecovery = true;
        try
        {
            IReadOnlyList<RecoverySessionInfo> all = await _engine.RecoveryListAsync();
            var sessions = all.Where(s => !s.Live && !string.IsNullOrEmpty(s.Checkpoint)).ToList();
            if (sessions.Count == 0) return false;

            var offer = new RecoveryOfferViewModel(_engine, sessions);
            var dialog = new RecoveryWindow { DataContext = offer, Owner = this };
            dialog.ShowDialog();

            bool openedAny = false;
            bool first = true;
            foreach (RecoveryOfferItem item in offer.Recovered)
            {
                // The first recovered report may use this empty window; every later
                // one gets its own, so no recovered document overwrites another.
                if (first && !_viewModel.Document.HasDocument)
                {
                    openedAny |= await OpenRecoveredAsync(item.Session);
                }
                else
                {
                    openedAny |= await OpenRecoveredWindowAsync(item.Session);
                }
                first = false;
            }
            return openedAny;
        }
        catch (Exception exception)
        {
            // Recovery is a safety net, not a startup gate: an engine that cannot
            // list sessions must not prevent the app from opening.
            _viewModel.Document.ReportFailure(exception.Message);
            return false;
        }
        finally
        {
            _offeringRecovery = false;
        }
    }

    /// <summary>Opens an abandoned checkpoint as a dirty working document bound to its
    /// original source (or untitled), using the session identity the engine created.
    /// A failure is reported and the checkpoint-path session is discarded, so a failed
    /// adopt never leaves a phantom offer behind.</summary>
    internal async Task<bool> OpenRecoveredAsync(RecoverySessionInfo session)
    {
        try
        {
            RecoveryRecoverResult recovered = await _engine.RecoveryRecoverAsync(session.Session);
            // Open the checkpoint as a working document without recording the
            // checkpoint itself as a recent file.
            await _viewModel.Document.OpenAsync(recovered.Checkpoint);
            if (!_viewModel.Document.HasDocument)
            {
                _viewModel.Document.ReportFailure(string.IsNullOrEmpty(_viewModel.Document.ErrorText)
                    ? Localizer.Get("Document.OpenFailed") : _viewModel.Document.ErrorText);
                return false;
            }
            var adopted = session with { SourcePath = recovered.SourcePath, Checkpoint = recovered.Checkpoint };
            await _viewModel.Document.AdoptRecoveredAsync(adopted);
            if (!string.IsNullOrEmpty(recovered.SourcePath)) _viewModel.AddRecent(recovered.SourcePath);
            _viewModel.SelectedWorkspace = _viewModel.Document.IsComposed
                ? Workspace.Query : Workspace.Designer;
            return true;
        }
        catch (Exception exception)
        {
            _viewModel.Document.ReportFailure(exception.Message);
            // The opened checkpoint's own session is not the user's source session;
            // remove it rather than leave a second offer behind.
            await _viewModel.Document.DiscardRecoveryAsync();
            return false;
        }
    }

    private async Task<bool> OpenRecoveredWindowAsync(RecoverySessionInfo session)
    {
        var window = new MainWindow(offerRecoveryOnRender: false);
        window.Show();
        bool opened = await window.OpenRecoveredAsync(session);
        if (!opened) window.Close();
        return opened;
    }

    protected override void OnClosing(CancelEventArgs e)
    {
        if (_allowClose || _viewModel.Document is not { HasDocument: true } document)
        {
            base.OnClosing(e);
            return;
        }
        e.Cancel = true;
        _ = PromptCloseAsync(document);
    }

    private async Task PromptCloseAsync(DocumentViewModel document)
    {
        if (!await PromptReplaceAsync(document)) return;
        document.StopStatePolling();
        _allowClose = true;
        Close();
    }

    /// <summary>Opens another report over the current one only after the user has
    /// saved or explicitly discarded unsaved work.  The window stays on the current
    /// document when the choice is Cancel, a save fails, or a discard fails.</summary>
    private async Task<bool> PromptReplaceAsync(DocumentViewModel document)
    {
        if (!document.HasDocument) return true;
        try
        {
            await document.RefreshStateAsync();
            bool uncertain = !string.IsNullOrEmpty(document.RecoveryError);
            if (!document.HasUnsavedChanges && !uncertain)
            {
                await document.DiscardRecoveryAsync();
                return DiscardCompleted(document);
            }
            MessageBoxResult answer = MessageBox.Show(this,
                Localizer.Format("Document.Close.Message", document.FileName),
                Localizer.Get("Document.Close.Title"),
                MessageBoxButton.YesNoCancel, MessageBoxImage.Warning);
            if (answer == MessageBoxResult.Cancel) return false;
            if (answer == MessageBoxResult.Yes)
            {
                await document.SaveAsync();
                if (document.HasError || document.HasUnsavedChanges) return false;
            }
            else
            {
                await document.DiscardRecoveryAsync();
                if (!DiscardCompleted(document)) return false;
            }
            return true;
        }
        catch (Exception exception)
        {
            document.ReportFailure(exception.Message);
            return false;
        }
    }

    private Task<bool> ConfirmReplaceAsync() => PromptReplaceAsync(_viewModel.Document);

    /// <summary>A discard that failed leaves the recovery session in place.  The window
    /// stays open and shows the reason, so work is never lost behind a failed discard.</summary>
    private static bool DiscardCompleted(DocumentViewModel document)
    {
        if (document.RecoverySessionId == null) return true;
        document.ReportFailure(document.RecoveryError
            ?? Localizer.Get("Document.Discard.Failed"));
        return false;
    }

    private static string? FindCommandLineDocument()
    {
        string[] args = Environment.GetCommandLineArgs();
        for (int i = 1; i < args.Length; i++)
        {
            if (args[i].EndsWith(".mad", StringComparison.OrdinalIgnoreCase))
            {
                return args[i];
            }
        }
        return null;
    }

    private void Exit_Click(object sender, RoutedEventArgs e) => Close();

    protected override void OnClosed(EventArgs e)
    {
        _viewModel.Document.StopStatePolling();
        base.OnClosed(e);
        _engine.DisposeAsync().GetAwaiter().GetResult();
    }
}
