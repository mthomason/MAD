//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT

using System.Data;
using System.Globalization;
using System.IO;
using System.Windows;
using System.Windows.Threading;
using Mad.Designer.Windows.Engine;
using Mad.Designer.Windows.Infrastructure;
using Mad.Designer.Windows.Models;

namespace Mad.Designer.Windows.ViewModels;

/// <summary>The opt-in automatic-save preference's visible state.</summary>
public enum AutomaticSaveMode
{
    Off,
    On,
    Paused,
}

/// <summary>The shared state of one opened .mad document — the WPF counterpart of the Mac
/// app's <c>MADMacDocument</c>. Open populates the schema and generated SQL; Refresh runs the
/// query and loads the rows for the viewer grid; Export writes CSV or JSON; Save/Save As
/// write the document back through the engine's `write`; ApplyConnection reconnects it. Every
/// engine call is async and marshals off the UI thread, and every failure lands in
/// <see cref="ErrorText"/> rather than crashing.</summary>
public sealed class DocumentViewModel : ObservableObject
{
    private const int IdleCheckpointSeconds = 5;
    private const int ContinuousCheckpointSeconds = 60;
    private readonly EngineService _engine;
    private readonly Func<string, string?>? _exportPath;
    private readonly Func<string?>? _saveAsPath;
    private readonly ICredentialStore? _credentials;
    private readonly SourceCredentialCollector _sourceCredentials;
    private readonly Func<bool>? _automaticSave;
    private bool _automaticSavePaused;
    private bool _automaticSaveBlockedByRecovery;
    private string? _automaticSavePauseReason;
    private DateTime _lastLocalEditAt = DateTime.MinValue;
    private DateTime? _dirtySince;
    private DateTime? _lastCheckpointAt;
    private DateTime? _lastAutomaticSaveAt;
    private bool _checkpointCurrent;
    private int _stateTicks;
    private int _handle = -1;
    private string? _filePath;
    private ConnectionSpec? _connection;
    private bool _isComposed;
    private IReadOnlyList<QueryInfo> _queries = Array.Empty<QueryInfo>();
    private IReadOnlyList<QueryOption> _componentOptions = Array.Empty<QueryOption>();
    private long _selectedQueryId;
    private Task? _nodeReloadTask;
    private bool _suppressSelectionReload;
    private bool _hasRefreshed;
    private bool _showingSavedResult;
    private bool _isDirty;
    private bool _hasSessionResult;
    private bool _isResultStale;
    private bool _isPublished;
    private string? _recoverySessionId;
    private string? _recoveredFrom;
    private string? _recoveryError;
    private DispatcherTimer? _stateTimer;
    private bool _pollingState;
    /// <summary>Orders recovery-session changes.  A poll, checkpoint or adopt that
    /// was already in flight when the handle or session changed must not publish
    /// its older answer over the newer state.</summary>
    private int _recoveryEpoch;

    private bool _isBusy;
    private string _statusText = "";
    private string? _errorText;
    private string? _queryError;
    private string? _designerError;
    private string _driver = "";
    private string _fileName = "";
    private string _sql = "";
    private IReadOnlyList<ReportColumn> _columns = Array.Empty<ReportColumn>();
    private IReadOnlyList<SchemaTable> _tables = Array.Empty<SchemaTable>();
    private int _rowCount;
    private DataView? _dataView;

    public DocumentViewModel(EngineService engine, Func<string, string?>? exportPath = null, Func<string?>? saveAsPath = null,
        ICredentialStore? credentials = null,
        Func<SourceCredentialPrompt, Task<SourceCredentialResult?>>? sourceCredentialPrompt = null,
        Func<bool>? automaticSave = null)
    {
        _engine = engine ?? throw new ArgumentNullException(nameof(engine));
        _exportPath = exportPath;
        _saveAsPath = saveAsPath;
        _credentials = credentials;
        _automaticSave = automaticSave;
        _sourceCredentials = new SourceCredentialCollector(credentials, sourceCredentialPrompt);
        RefreshCommand = new AsyncRelayCommand(async () => { await RefreshAsync(); }, () => HasDocument);
        ExportCsvCommand = new AsyncRelayCommand(() => ExportAsync("csv"), () => HasDocument);
        ExportJsonCommand = new AsyncRelayCommand(() => ExportAsync("json"), () => HasDocument);
        SaveCommand = new AsyncRelayCommand(SaveAsync, () => HasDocument);
        SaveAsCommand = new AsyncRelayCommand(SaveAsAsync, () => HasDocument);
        ResumeAutomaticSaveCommand = new AsyncRelayCommand(ResumeAutomaticSaveAsync,
            () => HasDocument && AutomaticSaveState == AutomaticSaveMode.Paused);
        Query = new QueryViewModel(engine);
        Designer = new DesignerViewModel(engine);
        Viewer = new ViewerViewModel(engine, exportPath);
        Composition = new CompositionViewModel();
        Composition.NodeSelected += queryId => _ = SelectQueryAsync(queryId);
        Viewer.PropertyChanged += (_, args) =>
        {
            if (args.PropertyName == nameof(ViewerViewModel.IsExporting))
            {
                OnPropertyChanged(nameof(IsBusyOrExporting));
            }
        };

        // Unify feedback: a failed Query or Designer mutation is surfaced on the document
        // toolbar, which stays visible in every workspace, unless an autosave pause alert is
        // already showing that exact reason, so a failure is never missed behind a workspace
        // status line. A workspace clears the toolbar error only when it was the one that set
        // it, so a successful edit never hides an unrelated document failure.
        Query.PropertyChanged += (_, args) =>
        {
            if (args.PropertyName == nameof(QueryViewModel.ErrorText)) ForwardWorkspaceError(Query.ErrorText, ref _queryError);
            // The selected query reloads after every edit; keep its graph edges current so an
            // added upstream table appears in the Composition pane without reopening the file.
            if (args.PropertyName == nameof(QueryViewModel.Model) && Query.HasDocument)
            {
                Composition.UpdateModel(Query.QueryId, Query.Model);
                NoteLocalEdit();
            }
        };
        Designer.PropertyChanged += (_, args) =>
        {
            if (args.PropertyName == nameof(DesignerViewModel.ErrorText)) ForwardWorkspaceError(Designer.ErrorText, ref _designerError);
            if (args.PropertyName == nameof(DesignerViewModel.Model) && Designer.HasDocument) NoteLocalEdit();
        };
    }

    /// <summary>The Query workspace's view model — the visual query designer and SQL editor.</summary>
    public QueryViewModel Query { get; }

    /// <summary>The Designer workspace's view model — the report-layout studio.</summary>
    public DesignerViewModel Designer { get; }

    /// <summary>The Viewer workspace's view model — the rendered report, page size, navigation,
    /// and export.</summary>
    public ViewerViewModel Viewer { get; }

    /// <summary>The document-level composition graph and selection, shared by the Composition
    /// pane, the Component picker, and the Query workspace. Empty for a Standard Report.</summary>
    public CompositionViewModel Composition { get; }

    /// <summary>Records a failure that happened before a document could be opened (for
    /// example, resolving the default fixture). Kept separate from <see cref="OpenAsync"/>
    /// because that method only catches engine errors once a path is known.</summary>
    public void ReportFailure(string message)
    {
        ErrorText = message;
        StatusText = Localizer.Get("Document.OpenFailed");
    }

    /// <summary>Mirrors a workspace error to the document toolbar. A workspace that clears its
    /// own error clears the toolbar only when it set that same text, so a successful edit never
    /// erases an unrelated document failure.</summary>
    private void ForwardWorkspaceError(string? text, ref string? remembered)
    {
        if (!string.IsNullOrEmpty(text))
        {
            remembered = text;
            ErrorText = text;
        }
        else if (remembered != null && ErrorText == remembered)
        {
            remembered = null;
            ErrorText = null;
        }
    }

    public bool IsBusy
    {
        get => _isBusy;
        private set
        {
            if (Set(ref _isBusy, value))
            {
                OnPropertyChanged(nameof(IsBusyOrExporting));
                RaiseCanExecuteChanged();
            }
        }
    }

    /// <summary>The Viewer's status-bar progress: a document operation (open, refresh, save)
    /// or a Viewer export is in flight. They share one indeterminate bar; the export's own
    /// state lives on <see cref="ViewerViewModel.IsExporting"/>.</summary>
    public bool IsBusyOrExporting => _isBusy || Viewer.IsExporting;

    public string StatusText { get => _statusText; private set => Set(ref _statusText, value); }

    public string? ErrorText
    {
        get => _errorText;
        private set
        {
            if (Set(ref _errorText, value))
            {
                OnPropertyChanged(nameof(HasError));
                OnPropertyChanged(nameof(HasToolbarError));
            }
        }
    }

    public bool HasError => !string.IsNullOrEmpty(_errorText);

    /// <summary>The toolbar error line yields only when it repeats the autosave
    /// pause reason already shown in the full-width alert, so that failure is not
    /// shown twice while any different error remains visible in the toolbar.</summary>
    public bool HasToolbarError => HasError &&
        !(CanResumeAutomaticSave &&
          string.Equals(_errorText, _automaticSavePauseReason, StringComparison.Ordinal));
    public string Driver { get => _driver; private set => Set(ref _driver, value); }
    public string FileName { get => _fileName; private set => Set(ref _fileName, value); }
    public string Sql { get => _sql; private set => Set(ref _sql, value); }
    public IReadOnlyList<ReportColumn> Columns { get => _columns; private set => Set(ref _columns, value); }
    public IReadOnlyList<SchemaTable> Tables { get => _tables; private set => Set(ref _tables, value); }
    public int RowCount { get => _rowCount; private set => Set(ref _rowCount, value); }
    public DataView? DataView { get => _dataView; private set => Set(ref _dataView, value); }

    /// <summary>The document's on-disk path (the file it was opened from, created at, or
    /// last saved to). Null until a document is open.</summary>
    public string? FilePath { get => _filePath; private set => Set(ref _filePath, value); }

    public bool HasDocument => _handle >= 0;

    /// <summary>The engine handle, for tests that read the same session's result.</summary>
    internal int Handle => _handle;

    /// <summary>The working definition has unsaved changes.</summary>
    public bool IsDirty
    {
        get => _isDirty;
        private set { if (Set(ref _isDirty, value)) { OnPropertyChanged(nameof(HasUnsavedChanges)); OnPropertyChanged(nameof(ResultStateText)); OnPropertyChanged(nameof(HasResultState)); } }
    }

    /// <summary>A refresh produced session-only rows (an unsaved definition, a capped read,
    /// or a temporary endpoint): they are a preview, not the saved generation.</summary>
    public bool HasSessionResult
    {
        get => _hasSessionResult;
        private set { if (Set(ref _hasSessionResult, value)) { OnPropertyChanged(nameof(ResultStateText)); OnPropertyChanged(nameof(HasResultState)); } }
    }

    /// <summary>The published generation predates a change to the saved definition.</summary>
    public bool IsResultStale
    {
        get => _isResultStale;
        private set { if (Set(ref _isResultStale, value)) { OnPropertyChanged(nameof(ResultStateText)); OnPropertyChanged(nameof(HasResultState)); } }
    }

    /// <summary>The last refresh committed a shared publication.</summary>
    public bool IsPublished
    {
        get => _isPublished;
        private set { if (Set(ref _isPublished, value)) { OnPropertyChanged(nameof(ResultStateText)); OnPropertyChanged(nameof(HasResultState)); } }
    }

    public bool HasUnsavedChanges => IsDirty;

    public string? RecoverySessionId { get => _recoverySessionId; private set => Set(ref _recoverySessionId, value); }

    /// <summary>The abandoned session this working document was recovered from,
    /// as the engine's lineage.  Null for an ordinary session.</summary>
    public string? RecoveredFrom { get => _recoveredFrom; private set => Set(ref _recoveredFrom, value); }

    public string? RecoveryError
    {
        get => _recoveryError;
        private set
        {
            if (!Set(ref _recoveryError, value)) return;
            OnPropertyChanged(nameof(HasRecoveryError));
            OnPropertyChanged(nameof(RecoveryStatusText));
        }
    }

    public bool HasRecoveryError => !string.IsNullOrEmpty(_recoveryError);

    /// <summary>A recovery checkpoint failure, kept visually separate from automatic
    /// saving: the checkpoint protects unsaved work even when automatic saving is off.</summary>
    public string RecoveryStatusText
        => string.IsNullOrEmpty(_recoveryError) ? ""
            : Localizer.Format("Document.Recovery.Failed", _recoveryError);

    public AsyncRelayCommand ResumeAutomaticSaveCommand { get; }

    public AutomaticSaveMode AutomaticSaveState
    {
        get
        {
            if (_automaticSave?.Invoke() != true) return AutomaticSaveMode.Off;
            return _automaticSavePaused ? AutomaticSaveMode.Paused : AutomaticSaveMode.On;
        }
    }

    public string AutomaticSaveStatusText => AutomaticSaveState switch
    {
        AutomaticSaveMode.On => Localizer.Get("Document.AutoSave.On"),
        AutomaticSaveMode.Paused => Localizer.Get("Document.AutoSave.Paused"),
        _ => Localizer.Get("Document.AutoSave.Off"),
    };

    public string AutomaticSaveStatusDetail
        => AutomaticSaveState == AutomaticSaveMode.Paused && !string.IsNullOrEmpty(_automaticSavePauseReason)
            ? Localizer.Format("Document.AutoSave.Paused.Tooltip", _automaticSavePauseReason)
            : AutomaticSaveStatusText;

    public bool CanResumeAutomaticSave => AutomaticSaveState == AutomaticSaveMode.Paused;

    /// <summary>The contextual result state shown only when a document is open and has
    /// something meaningful to say. A modified definition and a session preview are
    /// independent facts; a stale publication reads as out of date rather than still
    /// claiming to be current.</summary>
    public string ResultStateText
    {
        get
        {
            if (!HasDocument) return "";
            var parts = new List<string>();
            if (IsDirty) parts.Add(Localizer.Get("Document.State.Dirty"));
            if (HasSessionResult) parts.Add(Localizer.Get("Document.State.Preview"));
            if (IsResultStale) parts.Add(Localizer.Get("Document.State.Stale"));
            else if (IsPublished) parts.Add(Localizer.Get("Document.State.Published"));
            return string.Join(" · ", parts);
        }
    }

    public bool HasResultState => HasDocument && !string.IsNullOrEmpty(ResultStateText);

    /// <summary>True when the document is a Composition Report (it has an explicit root),
    /// false for a Standard Report.</summary>
    public bool IsComposed { get => _isComposed; private set => Set(ref _isComposed, value); }

    /// <summary>Every query in the document, the composed root first, then each source.</summary>
    public IReadOnlyList<QueryInfo> Queries { get => _queries; private set => Set(ref _queries, value); }

    /// <summary>The query the Query workspace edits. Distinct from <see cref="IsComposed"/>,
    /// so a user editing a child query still sees the document's type clearly.</summary>
    public long SelectedQueryId
    {
        get => _selectedQueryId;
        set
        {
            if (Set(ref _selectedQueryId, value))
            {
                Query.QueryId = value;
                Composition.SetSelected(value);
                OnPropertyChanged(nameof(SelectedQueryName));
                OnPropertyChanged(nameof(IsRootSelected));
                OnPropertyChanged(nameof(SelectedQueryHint));
                OnPropertyChanged(nameof(SelectedSourceQuery));
                OnPropertyChanged(nameof(CanEditSourceConnection));
                UpdateSelectedNodeState();
                if (!_suppressSelectionReload && HasDocument)
                {
                    _nodeReloadTask = ReloadNodeAsync(value);
                }
            }
        }
    }

    /// <summary>True when the selected node's field list is its report columns: the Result (the
    /// composed root) or any composing node. The engine's <c>isComposing</c> is upstream-table
    /// based, so a Result with no joined sources reads as non-composing — the root identity
    /// covers that case. A Standard Report has no graph node, so its single query stays a leaf.</summary>
    private bool SelectedNodeShowsColumns()
    {
        CompositionNode? node = Composition.SelectedNode;
        return node != null && (node.IsRoot || node.IsComposing);
    }

    /// <summary>Publishes the parts of the selection that must be correct synchronously: the
    /// Designer's field caption (from the graph, not the not-yet-reloaded query model), the
    /// Viewer's report-root identity, and the Viewer's target node (which clears the previous
    /// node's render so it never flashes through).</summary>
    private void UpdateSelectedNodeState()
    {
        Designer.SelectedNodeComposing = SelectedNodeShowsColumns();
        Viewer.IsNodeReportRoot = !IsComposed || IsRootSelected;
        Viewer.QueryId = _selectedQueryId;
    }

    /// <summary>Reloads every workspace for the selected node, serialized and versioned: after
    /// each await it abandons the work if the selection has moved on, so a slow load can never
    /// overwrite a newer selection.</summary>
    private async Task ReloadNodeAsync(long queryId)
    {
        if (!HasDocument) return;
        long version = queryId;

        await Query.ReloadSchemaAsync();
        if (SelectedQueryId != version) return;

        await Designer.LoadAsync(_handle, queryId);
        if (SelectedQueryId != version) return;

        Designer.SelectedNodeComposing = SelectedNodeShowsColumns();
        Viewer.QueryId = queryId;
        Viewer.IsNodeReportRoot = !IsComposed || IsRootSelected;

        // Re-render the newly selected node from its retained result, if the document has
        // ever published one. The decision uses the selected node's own layout, the same
        // expression RefreshAsync uses. A result opened from the saved publication stays
        // cache-only and must not apply the Viewer's paper to the document.
        if (_hasRefreshed)
        {
            if (_showingSavedResult)
                await Viewer.LoadSavedResultAsync(Designer.Elements.Count > 0);
            else
                await Viewer.RenderAsync(Designer.Elements.Count > 0);
        }
    }

    /// <summary>Selects a node programmatically after a graph mutation and awaits its reload
    /// deterministically (the setter's reload is suppressed so there is exactly one).</summary>
    private async Task SelectAndReloadAsync(long queryId)
    {
        _suppressSelectionReload = true;
        try
        {
            SelectedQueryId = queryId;
        }
        finally
        {
            _suppressSelectionReload = false;
        }
        await ReloadNodeAsync(queryId);
    }

    public string? SelectedQueryName
        => _queries.FirstOrDefault(q => q.Id == _selectedQueryId)?.Name;

    /// <summary>True when the selected query is the composition's root (always true for a
    /// Standard Report's single query).</summary>
    public bool IsRootSelected
        => !IsComposed || (_queries.FirstOrDefault(q => q.Id == _selectedQueryId)?.IsRoot ?? false);

    /// <summary>The selected source query, or null when the Result (or a Standard Report)
    /// is selected.  Its connection is what the per-source "Connection…" action edits.</summary>
    public QueryInfo? SelectedSourceQuery
        => IsComposed && !IsRootSelected
            ? _queries.FirstOrDefault(q => q.Id == _selectedQueryId && !q.IsRoot && !q.IsComposing)
            : null;

    /// <summary>True when the per-source connection action can run: a source with a
    /// database connection is selected.</summary>
    public bool CanEditSourceConnection => SelectedSourceQuery?.Connection != null;

    /// <summary>The Component picker's choices: the root is marked Result so its special role
    /// stays visible when the graph is collapsed.</summary>
    public IReadOnlyList<QueryOption> ComponentOptions
    {
        get => _componentOptions;
        private set => Set(ref _componentOptions, value);
    }

    /// <summary>A one-line explanation of the selected report part, shown beside the Component
    /// picker. Empty for a Standard Report.</summary>
    public string SelectedQueryHint
        => !IsComposed
            ? ""
            : IsRootSelected
                ? Localizer.Get("Composition.Role.Result")
                : Localizer.Get("Composition.Role.Source");

    /// <summary>The localized document type, shown across the workspaces.</summary>
    public string DocumentTypeText
        => IsComposed ? Localizer.Get("Document.TypeComposition") : Localizer.Get("Document.TypeStandard");

    /// <summary>The localized tooltip for the document-type badge: a description of the type
    /// currently shown, never an instruction.</summary>
    public string DocumentTypeTooltip
        => IsComposed ? Localizer.Get("Document.TypeComposition.Tooltip") : Localizer.Get("Document.TypeStandard.Tooltip");

    public AsyncRelayCommand RefreshCommand { get; }
    public AsyncRelayCommand ExportCsvCommand { get; }
    public AsyncRelayCommand ExportJsonCommand { get; }
    public AsyncRelayCommand SaveCommand { get; }
    public AsyncRelayCommand SaveAsCommand { get; }

    public async Task<bool> OpenAsync(string path)
    {
        IsBusy = true;
        ErrorText = null;
        try
        {
            var open = await _engine.OpenAsync(path);
            await LoadAsync(open, path);
            return true;
        }
        catch (Exception exception)
        {
            ErrorText = exception.Message;
            StatusText = Localizer.Get("Document.OpenFailed");
            return false;
        }
        finally
        {
            IsBusy = false;
        }
    }

    /// <summary>Adopts an already-created document (from `create`) without re-opening it.</summary>
    public async Task AdoptAsync(OpenResult open, string path)
    {
        IsBusy = true;
        ErrorText = null;
        try
        {
            await LoadAsync(open, path);
        }
        catch (Exception exception)
        {
            ErrorText = exception.Message;
            StatusText = Localizer.Get("Document.OpenFailed");
        }
        finally
        {
            IsBusy = false;
        }
    }

    private async Task LoadAsync(OpenResult open, string path)
    {
        int previousHandle = _handle;
        _handle = open.Handle;
        _recoveryEpoch++;
        int loadHandle = open.Handle;
        int loadEpoch = _recoveryEpoch;
        bool CurrentLoad() => _handle == loadHandle && _recoveryEpoch == loadEpoch;
        _automaticSavePaused = false;
        _automaticSaveBlockedByRecovery = false;
        _automaticSavePauseReason = null;
        _lastLocalEditAt = DateTime.MinValue;
        _dirtySince = null;
        _lastCheckpointAt = null;
        _lastAutomaticSaveAt = null;
        _checkpointCurrent = false;
        _stateTicks = 0;
        NotifyAutomaticSavePreferenceChanged();
        // A new document starts from its own empty result state. In particular a
        // publication in the previous document must never carry over to the next.
        IsDirty = false;
        HasSessionResult = false;
        IsResultStale = false;
        IsPublished = false;
        FileName = open.Filename;
        FilePath = path;
        RecoverySessionId = null;
        RecoveredFrom = null;
        RecoveryError = null;
        Composition.Collapse();
        OnPropertyChanged(nameof(HasDocument));
        OnPropertyChanged(nameof(ResultStateText));
        OnPropertyChanged(nameof(HasResultState));

        var describe = await _engine.DescribeAsync(_handle);
        Driver = describe.Driver;
        Columns = describe.Columns;
        Tables = describe.Tables;

        Sql = await _engine.QueryAsync(_handle);
        // A newly created composition has a root and no source database yet; the connection
        // endpoint reports that as an error. It is the expected state for an empty
        // composition, not a failure to open the document.
        _connection = null;
        try
        {
            _connection = await _engine.ConnectionAsync(_handle);
        }
        catch (Mad.Client.MadEngineException)
        {
            // No source database; sources are imported into the graph instead.
        }
        DocumentInfo info = await _engine.DocumentInfoAsync(_handle);
        ApplyDocumentInfo(info);
        await LoadCompositionAsync(info);
        long selected = info.Composed ? info.RootQuery : (info.Queries.FirstOrDefault()?.Id ?? 0);
        await Query.LoadAsync(_handle, describe.Driver, describe.Tables, selected);
        // Set the initial selection without starting an async node reload: the workspaces are
        // bound to it explicitly just below.
        _suppressSelectionReload = true;
        try
        {
            SelectedQueryId = selected;
        }
        finally
        {
            _suppressSelectionReload = false;
        }
        await Designer.LoadAsync(_handle, selected);
        int documentPaper = Designer.Model.PaperSize;
        await Viewer.LoadAsync(_handle, selected, RefreshAsync, ApplyPaperSizeAsync, documentPaper);
        if (!CurrentLoad()) return;
        // The initial selection is the report root (the Result, or a Standard Report's single
        // query), so json-report stays available and the caption follows the node's kind.
        Viewer.IsNodeReportRoot = !IsComposed || IsRootSelected;
        Designer.SelectedNodeComposing = SelectedNodeShowsColumns();

        DataView = null;
        RowCount = 0;
        _hasRefreshed = false;
        _showingSavedResult = false;
        // Show the last successfully published compatible result when one is available
        // locally. This is a cache-only read through node-result; it never contacts the
        // source, changes the document or substitutes an older generation. A damaged
        // publication stays an explicit refusal instead of becoming a first-use prompt.
        if (!IsDirty)
        {
            ViewerSavedResultState savedState = await Viewer.LoadSavedResultAsync(Designer.Elements.Count > 0);
            if (!CurrentLoad()) return;
            if (savedState == ViewerSavedResultState.Shown)
            {
                _hasRefreshed = true;
                _showingSavedResult = true;
                IsPublished = !IsResultStale;
            }
        }
        StartStatePolling();
        StatusText = Localizer.Format("Document.Opened", FileName);
        if (previousHandle >= 0 && previousHandle != open.Handle)
        {
            // Retire the replaced document only after the replacement loaded and
            // any old-handle work settled.  Older engines do not advertise close
            // (CloseAsync returns false); a dirty replaced document is refused by
            // the engine and stays intact until process shutdown rather than losing
            // unsaved edits.  Window close terminates the engine process instead.
            try
            {
                await _engine.CloseAsync(previousHandle);
            }
            catch (Exception)
            {
                // A refusal or an engine without close must never turn a successful
                // document switch into a failure.
            }
        }
    }

    /// <summary>Runs the query, refreshes the rows and renders the Viewer's preview. Answers
    /// whether the refresh succeeded, so Export/Print can stop instead of exporting stale data
    /// over a red status line. A Composition Report resolves one credential per source and
    /// prompts for any missing one; a Standard Report keeps the single document credential.</summary>
    public async Task<bool> RefreshAsync()
    {
        if (!HasDocument) return false;
        int handle = _handle;
        int epoch = _recoveryEpoch;
        bool Current() => handle == _handle && epoch == _recoveryEpoch;

        IsBusy = true;
        ErrorText = null;
        Viewer.BeginRefresh();
        try
        {
            bool refreshed = IsComposed
                ? await RefreshComposedAsync(handle, epoch)
                : await RefreshStandardAsync(handle, epoch);
            if (!refreshed || !Current()) return false;
            await RefreshStateAsync();
            if (!Current()) return false;

            // The refresh proved each prompted credential works, so it may be saved now.
            _sourceCredentials.CommitPendingSaves();

            string json = await _engine.ExportAsync(handle, "json");
            if (!Current()) return false;
            DataView = MadReport.Parse(json).ToDataTable().DefaultView;

            // A pending selection must finish loading before the Viewer decides whether the
            // selected node renders its HTML or a row grid.
            if (_nodeReloadTask != null)
            {
                try { await _nodeReloadTask; } catch { /* surfaced on the workspace's own line */ }
            }
            if (!Current()) return false;

            // Render the selected node for the Viewer's paper: its HTML report, or a row grid
            // when it has no elements. Failures land on the Viewer's status line, not here.
            await Viewer.RenderAsync(Designer.Elements.Count > 0);
            if (!Current()) return false;
            _hasRefreshed = true;
            _showingSavedResult = false;

            StatusText = Localizer.Format("Document.RenderedRows", RowCount.ToString("N0", CultureInfo.CurrentCulture));
            return true;
        }
        catch (Exception exception)
        {
            _sourceCredentials.DiscardPendingSaves();
            if (!Current()) return false;
            ErrorText = exception.Message;
            StatusText = Localizer.Get("Document.RefreshFailed");
            Viewer.ReportRefreshFailed(exception.Message);
            return false;
        }
        finally
        {
            IsBusy = false;
        }
    }

    /// <summary>The ordinary report: the one credential the document connection resolves.</summary>
    private async Task<bool> RefreshStandardAsync(int handle, int epoch)
    {
        if (handle != _handle || epoch != _recoveryEpoch) return false;
        var refresh = await _engine.RefreshAsync(handle, credentials: ResolveCredentials(_connection, _credentials));
        if (handle != _handle || epoch != _recoveryEpoch) return false;
        RowCount = refresh.RowCount;
        IsPublished = refresh.Published;
        HasSessionResult = !refresh.Published;
        if (refresh.Published) IsResultStale = false;
        return true;
    }

    /// <summary>The composition: one credential per credential-taking source, from the
    /// session or Credential Manager, prompting for each missing one before the engine
    /// runs. A refresh the engine fails on a named source (a rejected password) asks for
    /// that source and retries once. Answers false when the user cancels a sheet.</summary>
    private async Task<bool> RefreshComposedAsync(int handle, int epoch)
    {
        if (handle != _handle || epoch != _recoveryEpoch) return false;
        Dictionary<long, string>? credentials = await _sourceCredentials.CollectAsync(Queries);
        if (credentials == null)
        {
            StatusText = Localizer.Get("Document.RefreshCancelled");
            return false;
        }

        try
        {
            var refresh = await _engine.RefreshAsync(handle, sourceCredentials: credentials);
            if (handle != _handle || epoch != _recoveryEpoch) return false;
            RowCount = refresh.RowCount;
            IsPublished = refresh.Published;
            HasSessionResult = !refresh.Published;
            if (refresh.Published) IsResultStale = false;
            return true;
        }
        catch (Mad.Client.MadEngineException exception)
            when (exception.SourceInfo is { QueryId: > 0 } source && _sourceCredentials.CanPrompt)
        {
            QueryInfo? query = Queries.FirstOrDefault(q => q.Id == source.QueryId);
            if (query == null) throw;
            string? credential = await _sourceCredentials.PromptForSourceAsync(query);
            if (credential == null) throw;
            credentials[query.Id] = credential;

            var refresh = await _engine.RefreshAsync(handle, sourceCredentials: credentials);
            if (handle != _handle || epoch != _recoveryEpoch) return false;
            RowCount = refresh.RowCount;
            IsPublished = refresh.Published;
            HasSessionResult = !refresh.Published;
            if (refresh.Published) IsResultStale = false;
            return true;
        }
    }

    /// <summary>Applies a paper size through the document so the Designer's snapshot follows.</summary>
    private async Task ApplyPaperSizeAsync(int paperSize)
    {
        await _engine.SetPaperSizeAsync(_handle, paperSize);
        NoteLocalEdit();
        await Designer.ReloadAsync();
    }

    /// <summary>Re-reads the document's type and query list after a composition mutation.</summary>
    private async Task<DocumentInfo> ReloadDocumentInfoAsync()
    {
        DocumentInfo info = await _engine.DocumentInfoAsync(_handle);
        ApplyDocumentInfo(info);
        await LoadCompositionAsync(info);
        return info;
    }

    /// <summary>Publishes one document-info snapshot to the views that depend on it.</summary>
    private void ApplyDocumentInfo(DocumentInfo info)
    {
        IsDirty = info.Dirty;
        HasSessionResult = info.SessionResult;
        IsResultStale = info.ResultStale;
        RecoverySessionId = info.Recovery?.Session;
        RecoveredFrom = info.Recovery?.RecoveredFrom;
        RecoveryError = info.Recovery?.Error;
        IsComposed = info.Composed;
        Queries = info.Queries;
        Query.SetQueries(info.Queries);
        ComponentOptions = BuildComponentOptions(info.Queries);
        OnPropertyChanged(nameof(DocumentTypeText));
        OnPropertyChanged(nameof(DocumentTypeTooltip));
        OnPropertyChanged(nameof(IsRootSelected));
        OnPropertyChanged(nameof(SelectedQueryHint));
        OnPropertyChanged(nameof(SelectedSourceQuery));
        OnPropertyChanged(nameof(CanEditSourceConnection));
    }

    private static IReadOnlyList<QueryOption> BuildComponentOptions(IReadOnlyList<QueryInfo> queries)
        => queries
            .Select(q => new QueryOption(q.Id, q.IsRoot
                ? Localizer.Format("Composition.Component.Root", q.Name)
                : q.Name))
            .ToList();

    /// <summary>Snapshots every query's own model so the Composition pane can draw the true
    /// dependency graph (a child is known from its parent's upstream tables). A query whose
    /// model cannot be read still appears as a node; it simply has no visible edge.</summary>
    private async Task LoadCompositionAsync(DocumentInfo info)
    {
        var models = new Dictionary<long, QueryModel>();
        if (info.Composed)
        {
            foreach (QueryInfo query in info.Queries)
            {
                try
                {
                    models[query.Id] = await _engine.QueryModelAsync(_handle, query.Id);
                }
                catch
                {
                    // The pane still lists the node; a failed model only loses its edges.
                }
            }
        }
        Composition.Load(info, models);
    }

    /// <summary>Selects a node and awaits its workspace reload. The pane and picker both use
    /// this, and tests can await it to observe the loaded per-node state deterministically.</summary>
    public async Task SelectQueryAsync(long queryId)
    {
        if (!HasDocument) return;
        SelectedQueryId = queryId;
        if (_nodeReloadTask != null)
        {
            try { await _nodeReloadTask; } catch { /* surfaced on the workspace's own line */ }
        }
    }

    /// <summary>Converts this standard report into a one-child composition.</summary>
    public async Task ConvertToCompositionAsync(string? childName = null)
    {
        if (!HasDocument) return;
        IsBusy = true;
        ErrorText = null;
        try
        {
            await _engine.ConvertAsync(_handle, childName);
            DocumentInfo reloaded = await ReloadDocumentInfoAsync();
            await SelectAndReloadAsync(reloaded.RootQuery);
            StatusText = Localizer.Get("Document.Converted");
        }
        catch (Exception exception)
        {
            ErrorText = exception.Message;
            StatusText = Localizer.Get("Document.ConvertFailed");
        }
        finally { IsBusy = false; }
    }

    /// <summary>Imports the query graph of another .mad as a child of the composed root.</summary>
    public async Task ImportChildAsync(string path, string? name = null)
    {
        if (!HasDocument) return;
        IsBusy = true;
        ErrorText = null;
        try
        {
            DocumentInfo info = await _engine.ImportChildAsync(_handle, path, name);
            await ReloadDocumentInfoAsync();
            await SelectAndReloadAsync(info.RootQuery);
            StatusText = Localizer.Get("Document.Imported");
        }
        catch (Exception exception)
        {
            ErrorText = exception.Message;
            StatusText = Localizer.Get("Document.ImportFailed");
        }
        finally { IsBusy = false; }
    }

    /// <summary>Adds a source query from a live connection (the connection sheet's
    /// source-picker mode).</summary>
    public async Task AddSourceAsync(string name, ConnectionSpec spec)
    {
        if (!HasDocument) return;
        IsBusy = true;
        ErrorText = null;
        try
        {
            await _engine.AddSourceAsync(_handle, name, spec);
            await ReloadDocumentInfoAsync();
            await Designer.ReloadAsync();
            StatusText = Localizer.Get("Document.SourceAdded");
        }
        catch (Exception exception)
        {
            ErrorText = exception.Message;
            StatusText = Localizer.Get("Document.SourceAddFailed");
        }
        finally { IsBusy = false; }
    }

    /// <summary>The client's edit signal.  Every mutation the Query or Designer model
    /// publishes notes a local edit, which drives the 5-second idle / 60-second
    /// continuous checkpoint cadence independently of the slower engine state poll.</summary>
    private void NoteLocalEdit()
    {
        DateTime now = DateTime.UtcNow;
        _lastLocalEditAt = now;
        _dirtySince ??= now;
        _checkpointCurrent = false;
    }

    /// <summary>The recovery cadence as a pure decision: checkpoint after five seconds
    /// without an edit, or at most every sixty seconds while dirty edits continue.
    /// A revision already covered by a checkpoint is never written again.</summary>
    internal static bool RecoveryCheckpointDue(DateTime lastLocalEditAt, DateTime dirtySince,
        DateTime now, bool checkpointCurrent)
    {
        if (checkpointCurrent) return false;
        bool idle = lastLocalEditAt == DateTime.MinValue ||
            (now - lastLocalEditAt).TotalSeconds >= IdleCheckpointSeconds;
        bool continuous = (now - dirtySince).TotalSeconds >= ContinuousCheckpointSeconds;
        return idle || continuous;
    }

    /// <summary>One second of local timing; the engine state itself is polled every
    /// five ticks so the cadence does not add engine traffic.</summary>
    private void StartStatePolling()
    {
        if (_stateTimer != null) return;
        _stateTimer = new DispatcherTimer { Interval = TimeSpan.FromSeconds(1) };
        _stateTimer.Tick += async (_, _) =>
        {
            if (!HasDocument || _pollingState) return;
            int handle = _handle;
            int epoch = _recoveryEpoch;
            _pollingState = true;
            try
            {
                _stateTicks++;
                if (_stateTicks % 5 == 0) await RefreshStateAsync();
                if (handle != _handle || epoch != _recoveryEpoch) return;
                // The AppKit document considers an automatic save when its
                // recovery timer writes (or finds covered) a checkpoint: five
                // seconds idle, or sixty seconds of continuous editing.  Tying the
                // client to the same signal avoids a write every five seconds while
                // someone is still typing.
                bool checkpointReady = await CheckpointIfDueAsync();
                if (checkpointReady && _automaticSave?.Invoke() == true)
                {
                    await AutomaticSaveIfDueAsync();
                }
            }
            catch (Exception exception)
            {
                // A tick that belonged to the previous document must not report its
                // failure over the document now on screen.
                if (handle == _handle && epoch == _recoveryEpoch) RecoveryError = exception.Message;
            }
            finally
            {
                _pollingState = false;
            }
        };
        _stateTimer.Start();
    }

    public void StopStatePolling()
    {
        _stateTimer?.Stop();
        _stateTimer = null;
    }

    /// <summary>The recovery cadence: after five seconds without an edit, or at most
    /// every sixty seconds while edits continue.  A revision already covered by a
    /// checkpoint is not written again.  Recovery is independent of automatic saving
    /// and keeps running with the preference off.</summary>
    private async Task<bool> CheckpointIfDueAsync()
    {
        if (!HasDocument || IsBusy) return false;
        if (!IsDirty)
        {
            _dirtySince = null;
            _checkpointCurrent = false;
            return false;
        }
        // A checkpoint that already covers this revision is the AppKit "covered"
        // branch: the recovery timer stops, and the automatic-save consideration
        // runs once.
        if (_checkpointCurrent) return true;
        DateTime now = DateTime.UtcNow;
        _dirtySince ??= now;
        if (!RecoveryCheckpointDue(_lastLocalEditAt, _dirtySince.Value, now, _checkpointCurrent)) return false;
        if (_lastCheckpointAt is { } last && (now - last).TotalSeconds < 2) return false;
        try
        {
            RecoveryCheckpointResult? result = await CheckpointAsync();
            _lastCheckpointAt = DateTime.UtcNow;
            if (result != null && !string.IsNullOrEmpty(result.Session))
            {
                _checkpointCurrent = true;
                if (!result.Unchanged) _dirtySince = DateTime.UtcNow;
                return true;
            }
        }
        catch (Exception exception)
        {
            _lastCheckpointAt = now;
            RecoveryError = exception.Message;
        }
        return false;
    }

    /// <summary>Automatic saving runs when the recovery timer has a checkpoint
    /// ready, exactly the AppKit signal, and only for the opt-in preference.  It
    /// never substitutes for a checkpoint and pauses on any failure, including an
    /// external modification.</summary>
    private async Task AutomaticSaveIfDueAsync()
    {
        if (_automaticSavePaused || IsBusy || !IsDirty) return;
        if (_lastAutomaticSaveAt is { } last && (DateTime.UtcNow - last).TotalSeconds < 5) return;
        await ConsiderAutomaticSaveAsync();
    }

    private void PauseAutomaticSave(string reason)
    {
        _automaticSavePaused = true;
        _automaticSavePauseReason = reason;
        OnPropertyChanged(nameof(AutomaticSaveState));
        OnPropertyChanged(nameof(AutomaticSaveStatusText));
        OnPropertyChanged(nameof(AutomaticSaveStatusDetail));
        OnPropertyChanged(nameof(CanResumeAutomaticSave));
        OnPropertyChanged(nameof(HasToolbarError));
        ResumeAutomaticSaveCommand.RaiseCanExecuteChanged();
    }

    /// <summary>Clears a paused preference so the next attempt can retry.  The retry
    /// still goes through the engine's conflict check, so an unresolved external
    /// modification pauses again instead of being overwritten.</summary>
    public async Task ResumeAutomaticSaveAsync()
    {
        if (_automaticSave?.Invoke() != true) return;
        _automaticSavePaused = false;
        _automaticSavePauseReason = null;
        OnPropertyChanged(nameof(AutomaticSaveState));
        OnPropertyChanged(nameof(AutomaticSaveStatusText));
        OnPropertyChanged(nameof(AutomaticSaveStatusDetail));
        OnPropertyChanged(nameof(CanResumeAutomaticSave));
        OnPropertyChanged(nameof(HasToolbarError));
        ResumeAutomaticSaveCommand.RaiseCanExecuteChanged();
        await ConsiderAutomaticSaveAsync();
    }

    /// <summary>The menu toggled the preference; the menu state, alert bar and resume action follow it.</summary>
    public void NotifyAutomaticSavePreferenceChanged()
    {
        OnPropertyChanged(nameof(AutomaticSaveState));
        OnPropertyChanged(nameof(AutomaticSaveStatusText));
        OnPropertyChanged(nameof(AutomaticSaveStatusDetail));
        OnPropertyChanged(nameof(CanResumeAutomaticSave));
        OnPropertyChanged(nameof(HasToolbarError));
        ResumeAutomaticSaveCommand.RaiseCanExecuteChanged();
    }

    /// <summary>Writes one durable checkpoint of the working definition and records its
    /// session.  The engine owns the timing policy; this is the client's single call.</summary>
    public async Task<RecoveryCheckpointResult?> CheckpointAsync()
    {
        if (!HasDocument) return null;
        int handle = _handle;
        int epoch = _recoveryEpoch;
        RecoveryCheckpointResult result = await _engine.RecoveryCheckpointAsync(handle);
        // A checkpoint that started before an adoption or an Open must not restore
        // the superseded session identity when it returns.
        if (handle != _handle || epoch != _recoveryEpoch || !HasDocument) return result;
        if (!string.IsNullOrEmpty(result.Session)) RecoverySessionId = result.Session;
        return result;
    }

    /// <summary>The opt-in automatic save.  It applies only to a named, writable,
    /// conflict-free document that was not recovered and is not untitled; a failure
    /// or external change pauses it and leaves the choice to the user.  The recovery
    /// checkpoint remains either way, so a failed automatic save never loses work.</summary>
    internal async Task ConsiderAutomaticSaveAsync()
    {
        if (_automaticSavePaused || IsBusy || !IsDirty) return;
        // An untitled document has nowhere to save, and a recovered session must not
        // write over the source it was recovered from.  Both pause visibly with the
        // reason, so "Autosave on" never claims to be protecting work it cannot save.
        if (string.IsNullOrEmpty(FilePath))
        {
            PauseAutomaticSave(Localizer.Get("Document.NoFile"));
            return;
        }
        if (_automaticSaveBlockedByRecovery)
        {
            PauseAutomaticSave(Localizer.Get("Document.AutoSave.Recovered"));
            return;
        }
        string path = FilePath!;
        _lastAutomaticSaveAt = DateTime.UtcNow;
        try
        {
            if (!File.Exists(path) || new FileInfo(path).IsReadOnly)
            {
                PauseAutomaticSave(Localizer.Get("Document.SaveFailed"));
                return;
            }
            await _engine.WriteAsync(_handle, path);
            await RefreshStateAsync();
            if (IsDirty)
            {
                PauseAutomaticSave(Localizer.Get("Document.SaveFailed"));
            }
            else
            {
                _automaticSavePaused = false;
                _automaticSavePauseReason = null;
                _checkpointCurrent = true;
                _dirtySince = null;
                OnPropertyChanged(nameof(AutomaticSaveState));
                OnPropertyChanged(nameof(AutomaticSaveStatusText));
                OnPropertyChanged(nameof(AutomaticSaveStatusDetail));
                OnPropertyChanged(nameof(CanResumeAutomaticSave));
                OnPropertyChanged(nameof(HasToolbarError));
                ResumeAutomaticSaveCommand.RaiseCanExecuteChanged();
                ErrorText = null;
                StatusText = Localizer.Format("Document.Saved", path);
            }
        }
        catch (Exception exception)
        {
            // An external edit, a locked destination or a failed write pauses the
            // preference instead of retrying over the user's copy.
            PauseAutomaticSave(exception.Message);
            ErrorText = exception.Message;
        }
    }

    /// <summary>Re-reads the live state from the engine.  Safe to call from a UI event.</summary>
    public async Task RefreshStateAsync()
    {
        if (!HasDocument) return;
        int handle = _handle;
        int epoch = _recoveryEpoch;
        try
        {
            DocumentInfo info = await _engine.DocumentInfoAsync(handle);
            if (handle != _handle || epoch != _recoveryEpoch || !HasDocument) return;
            ApplyDocumentInfo(info);
        }
        catch (Exception exception)
        {
            if (handle == _handle && epoch == _recoveryEpoch) RecoveryError = exception.Message;
        }
    }

    /// <summary>Adopts a recovered checkpoint through the engine.  The checkpoint must
    /// already be the open document; the engine then binds it to the original path and
    /// marks the working definition dirty, so a later explicit Save writes the original
    /// and the state poll keeps reporting the unsaved copy.  Adoption creates a distinct
    /// working session: that new identity is bound here, immediately, and the adopted
    /// session is kept only as lineage.</summary>
    public async Task AdoptRecoveredAsync(RecoverySessionInfo session)
    {
        if (!HasDocument) return;
        int handle = _handle;
        int epoch = ++_recoveryEpoch;
        RecoveryAdoptResult adopted = await _engine.RecoveryAdoptAsync(handle, session.Session);
        if (handle != _handle || epoch != _recoveryEpoch || !HasDocument) return;

        // The engine names the working session; the source is lineage, not the
        // identity a later discard, checkpoint or close may act on.
        RecoverySessionId = adopted.Session;
        RecoveredFrom = adopted.RecoveredFrom ?? session.Session;
        RecoveryError = null;
        _automaticSavePaused = false;
        _automaticSaveBlockedByRecovery = true;
        _automaticSavePauseReason = null;
        _lastLocalEditAt = DateTime.MinValue;
        _dirtySince = DateTime.UtcNow;
        _lastCheckpointAt = null;
        _lastAutomaticSaveAt = null;
        _checkpointCurrent = true;
        NotifyAutomaticSavePreferenceChanged();
        if (_automaticSave?.Invoke() == true)
        {
            // The adopted session is a distinct working document; automatic saving
            // waits for an explicit Save As rather than writing over the source.
            PauseAutomaticSave(Localizer.Get("Document.AutoSave.Recovered"));
        }

        // Retain the document's own state: a saved report keeps its original path,
        // an untitled recovered report stays untitled (a Save offers Save As).
        FilePath = adopted.SourcePath;
        if (string.IsNullOrEmpty(adopted.SourcePath))
        {
            FileName = string.IsNullOrWhiteSpace(session.Name) ? "Untitled" : session.Name;
        }
        else
        {
            FileName = Path.GetFileName(adopted.SourcePath);
        }

        IsDirty = true;
        if (IsPublished || HasSessionResult) IsResultStale = true;
        StatusText = Localizer.Format("Document.Recovered", session.Name);
        await RefreshStateAsync();
        StartStatePolling();
    }

    /// <summary>Discards this document's recovery session, used when the user closes without
    /// saving.</summary>
    public async Task DiscardRecoveryAsync()
    {
        string? session = RecoverySessionId;
        if (session == null) return;
        int handle = _handle;
        int epoch = ++_recoveryEpoch;
        try
        {
            await _engine.RecoveryDiscardAsync(session);
            if (handle == _handle && epoch == _recoveryEpoch && RecoverySessionId == session)
            {
                RecoverySessionId = null;
                RecoveredFrom = null;
                RecoveryError = null;
            }
        }
        catch (Exception exception)
        {
            if (handle == _handle && epoch == _recoveryEpoch) RecoveryError = exception.Message;
        }
    }

    public async Task SaveAsync()
    {
        if (!HasDocument)
        {
            ErrorText = Localizer.Get("Document.NoDocument");
            StatusText = Localizer.Get("Document.SaveFailed");
            return;
        }
        if (string.IsNullOrEmpty(FilePath))
        {
            await SaveAsAsync();
            return;
        }

        IsBusy = true;
        ErrorText = null;
        try
        {
            await _engine.WriteAsync(_handle, FilePath!);
            _automaticSavePaused = false;
            _automaticSaveBlockedByRecovery = false;
            _automaticSavePauseReason = null;
            _checkpointCurrent = true;
            _dirtySince = null;
            NotifyAutomaticSavePreferenceChanged();
            await RefreshStateAsync();
            StatusText = Localizer.Format("Document.Saved", FilePath);
        }
        catch (Exception exception)
        {
            ErrorText = exception.Message;
            StatusText = Localizer.Get("Document.SaveFailed");
            if (exception.Message.Contains("changed on disk", StringComparison.OrdinalIgnoreCase) ||
                exception.Message.Contains("disappeared", StringComparison.OrdinalIgnoreCase))
            {
                MessageBoxResult answer = System.Windows.MessageBox.Show(
                    exception.Message + "\n\nSave the working definition to a new file?",
                    Localizer.Get("Document.Close.Title"),
                    MessageBoxButton.YesNo, MessageBoxImage.Warning);
                if (answer == MessageBoxResult.Yes) await SaveAsAsync();
            }
        }
        finally
        {
            IsBusy = false;
        }
    }

    public async Task SaveAsAsync()
    {
        string? path = _saveAsPath?.Invoke();
        if (string.IsNullOrEmpty(path))
        {
            return; // the user cancelled the dialog
        }
        await SaveAsAsync(path);
    }

    public async Task SaveAsAsync(string path)
    {
        if (!HasDocument) return;

        IsBusy = true;
        ErrorText = null;
        try
        {
            await _engine.WriteAsync(_handle, path);
            FilePath = path;
            FileName = Path.GetFileName(path);
            _automaticSavePaused = false;
            _automaticSaveBlockedByRecovery = false;
            _automaticSavePauseReason = null;
            _checkpointCurrent = true;
            _dirtySince = null;
            NotifyAutomaticSavePreferenceChanged();
            await RefreshStateAsync();
            StatusText = Localizer.Format("Document.Saved", path);
        }
        catch (Exception exception)
        {
            ErrorText = exception.Message;
            StatusText = Localizer.Get("Document.SaveFailed");
        }
        finally
        {
            IsBusy = false;
        }
    }

    public async Task ApplyConnectionAsync(ConnectionSpec spec)
    {
        if (!HasDocument) return;

        IsBusy = true;
        ErrorText = null;
        try
        {
            await _engine.ApplyConnectionAsync(_handle, spec);
            _connection = spec;

            // Phase 6b: re-read the schema and query model so the Query workspace is not stale.
            var describe = await _engine.DescribeAsync(_handle);
            Driver = describe.Driver;
            Columns = describe.Columns;
            Tables = describe.Tables;
            await Query.LoadAsync(_handle, describe.Driver, describe.Tables, SelectedQueryId);
            // SelectedQueryId does not change on reconnect, so its setter will not reload the
            // node: reload it explicitly before the refresh runs.
            await SelectAndReloadAsync(SelectedQueryId);

            await RefreshAsync();
        }
        catch (Exception exception)
        {
            ErrorText = exception.Message;
            StatusText = Localizer.Get("Document.ReconnectFailed");
        }
        finally
        {
            IsBusy = false;
        }
    }

    public async Task<ConnectionSpec?> GetConnectionAsync()
    {
        if (!HasDocument) return null;
        return await _engine.ConnectionAsync(_handle);
    }

    /// <summary>The selected source's connection, with its saved username and password
    /// when Credential Manager has them — the starting state of a per-source edit.</summary>
    public Task<ConnectionSpec?> GetSourceConnectionAsync(long queryId)
    {
        QueryInfo? query = Queries.FirstOrDefault(q => q.Id == queryId);
        if (query?.Connection == null) return Task.FromResult<ConnectionSpec?>(null);

        ConnectionSpec spec = query.Connection.ToSpec();
        if (spec.CredentialKey is string key
            && _credentials != null
            && _credentials.TryRead(key, out string user, out string password))
        {
            if (!string.IsNullOrEmpty(user)) spec = spec with { Username = user };
            if (!string.IsNullOrEmpty(password)) spec = spec with { Password = password };
        }
        return Task.FromResult<ConnectionSpec?>(spec);
    }

    /// <summary>Applies a connection to one source and refreshes.  Other sources keep
    /// their connections; the credential entered is remembered (and saved when asked)
    /// so this source is not prompted again this session.</summary>
    public async Task ApplySourceConnectionAsync(long queryId, ConnectionSpec spec, bool saveCredentials = false)
    {
        if (!HasDocument) return;

        IsBusy = true;
        ErrorText = null;
        try
        {
            await _engine.ApplyConnectionAsync(_handle, spec, queryId);
            _sourceCredentials.Remember(queryId, spec.Username, spec.Password);
            if (saveCredentials && spec.CredentialKey is string key)
            {
                _credentials?.Save(key, spec.Username ?? "", spec.Password ?? "");
            }

            DocumentInfo info = await _engine.DocumentInfoAsync(_handle);
            ApplyDocumentInfo(info);
            await LoadCompositionAsync(info);
            // The source's schema and model changed, so reload the selected node and then
            // refresh through the per-source credential path.
            await SelectAndReloadAsync(SelectedQueryId);

            string name = Queries.FirstOrDefault(q => q.Id == queryId)?.Name ?? "";
            if (await RefreshAsync())
            {
                StatusText = Localizer.Format("Document.SourceConnectionUpdated", name);
            }
        }
        catch (Exception exception)
        {
            ErrorText = exception.Message;
            StatusText = Localizer.Get("Document.SourceConnectionFailed");
        }
        finally
        {
            IsBusy = false;
        }
    }

    /// <summary>Exports the current report to the destination chosen by the injected path
    /// provider (a save dialog in the app), or a temp file when no provider is set.</summary>
    public async Task ExportAsync(string format)
    {
        string? outPath = _exportPath?.Invoke(format);
        if (string.IsNullOrEmpty(outPath))
        {
            outPath = MadStoragePaths.NewTemporaryExportPath(format);
        }
        await ExportAsync(format, outPath);
    }

    public async Task ExportAsync(string format, string outPath)
    {
        if (!HasDocument) return;

        IsBusy = true;
        ErrorText = null;
        MadStagingFile? staged = null;
        try
        {
            string data = await _engine.ExportAsync(_handle, format);
            staged = MadStagingFile.CreateBeside(outPath);
            staged.WriteAllText(data);
            staged.PublishReplacing(outPath);
            staged.Dispose();
            staged = null;
            StatusText = Localizer.Format("Document.Exported", format.ToUpperInvariant(), outPath);
        }
        catch (Exception exception)
        {
            if (staged != null)
            {
                try
                {
                    if (!staged.TryRemoveOwned(out string? cleanupError) && cleanupError != null)
                    {
                        System.Diagnostics.Trace.WriteLine(cleanupError);
                    }
                }
                finally
                {
                    staged.Dispose();
                }
            }
            ErrorText = exception.Message;
            StatusText = Localizer.Get("Document.ExportFailed");
        }
        finally
        {
            IsBusy = false;
        }
    }

    /// <summary>Resolves the <c>user:password</c> string to pass to <c>refresh</c>, from the
    /// active connection's own username/password or from the Credential Manager store.
    /// Answers null for SQLite (no credentials) or when nothing is known.</summary>
    public static string? ResolveCredentials(ConnectionSpec? connection, ICredentialStore? store)
    {
        if (connection == null || connection.CredentialKey == null) return null;

        string user = connection.Username ?? "";
        string pass = connection.Password ?? "";
        if ((string.IsNullOrEmpty(user) || string.IsNullOrEmpty(pass)) &&
            store != null && store.TryRead(connection.CredentialKey, out string savedUser, out string savedPass))
        {
            user = savedUser;
            pass = savedPass;
        }

        if (string.IsNullOrEmpty(user) && string.IsNullOrEmpty(pass)) return null;
        return $"{user}:{pass}";
    }

    private void RaiseCanExecuteChanged()
    {
        RefreshCommand.RaiseCanExecuteChanged();
        ExportCsvCommand.RaiseCanExecuteChanged();
        ExportJsonCommand.RaiseCanExecuteChanged();
        SaveCommand.RaiseCanExecuteChanged();
        SaveAsCommand.RaiseCanExecuteChanged();
    }
}

/// <summary>One choice in the Component picker. The root's display carries its "Result" role;
/// a source uses its name alone.</summary>
public sealed record QueryOption(long Id, string Display);
