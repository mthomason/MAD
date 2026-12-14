//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT

using System.IO;
using Mad.Designer.Windows.Engine;
using Mad.Designer.Windows.Infrastructure;
using Mad.Designer.Windows.Models;
using Mad.Designer.Windows.ViewModels;

namespace Mad.Designer.Windows.Tests;

[Collection("Engine")]
public sealed class DocumentViewModelTests
{
    [Fact]
    public async Task OpenRefreshExport_London_Completes()
    {
        await using var engine = new EngineService();
        var viewModel = new DocumentViewModel(engine);

        await viewModel.OpenAsync(MadPathResolver.DefaultDocument());
        Assert.True(viewModel.HasDocument);
        Assert.Equal(21, viewModel.Columns.Count);
        Assert.Equal(11, viewModel.Tables.Count);
        Assert.Contains("FROM", viewModel.Sql);

        await viewModel.RefreshAsync();
        Assert.Equal(76, viewModel.RowCount);
        Assert.Equal(76, viewModel.DataView!.Count);

        string csvPath = Path.Combine(Path.GetTempPath(), $"mad-vm-{Guid.NewGuid():N}.csv");
        string jsonPath = Path.Combine(Path.GetTempPath(), $"mad-vm-{Guid.NewGuid():N}.json");
        try
        {
            await viewModel.ExportAsync("csv", csvPath);
            Assert.True(File.Exists(csvPath));
            var lines = File.ReadAllText(csvPath).Split("\r\n", StringSplitOptions.None);
            Assert.Equal(78, lines.Length);

            await viewModel.ExportAsync("json", jsonPath);
            Assert.True(File.Exists(jsonPath));
            var report = MadReport.Parse(File.ReadAllText(jsonPath));
            Assert.Equal(76, report.Rows.Count);
        }
        finally
        {
            if (File.Exists(csvPath)) File.Delete(csvPath);
            if (File.Exists(jsonPath)) File.Delete(jsonPath);
        }
    }

    [Fact]
    public async Task OpenedCopy_RendersPublishedThenDirtyThenRecoveredStates()
    {
        // The fixture names a bare chinook.sqlite3, resolved beside the document
        // first.  A copy in the temp directory needs that database beside it;
        // a clean runner has no Application Support copy to fall back to.
        string directory = Path.Combine(Path.GetTempPath(), $"mad-vm-state-{Guid.NewGuid():N}");
        Directory.CreateDirectory(directory);
        string copy = Path.Combine(directory, "London.portable.mad");
        File.Copy(MadPathResolver.DefaultDocument(), copy);
        File.Copy(Path.Combine(MadPathResolver.RepoRoot(),
                               "MADDesigner", "Resources", "Assets", "Samples.xcassets",
                               "Data", "chinook.dataset", "chinook.sqlite3"),
                  Path.Combine(directory, "chinook.sqlite3"));
        try
        {
            await using var engine = new EngineService();
            var viewModel = new DocumentViewModel(engine);

            await viewModel.OpenAsync(copy);
            Assert.True(viewModel.HasDocument);

            Assert.True(await viewModel.RefreshAsync(), viewModel.ErrorText);
            Assert.True(viewModel.IsPublished);
            Assert.Contains(Localizer.Get("Document.State.Published"), viewModel.ResultStateText);

            LayoutSection body = viewModel.Designer.Sections.First(s => s.Type == SectionType.Body);
            await viewModel.Designer.AddElementAsync("label", body.Id, 16, 16);
            await viewModel.RefreshStateAsync();
            Assert.True(viewModel.IsDirty);
            Assert.True(viewModel.IsResultStale);
            Assert.Contains(Localizer.Get("Document.State.Dirty"), viewModel.ResultStateText);
            Assert.Contains(Localizer.Get("Document.State.Stale"), viewModel.ResultStateText);

            RecoveryCheckpointResult? checkpoint = await viewModel.CheckpointAsync();
            Assert.NotNull(checkpoint);
            Assert.False(string.IsNullOrEmpty(checkpoint.Session));
            Assert.Equal(checkpoint.Session, viewModel.RecoverySessionId);

            await viewModel.DiscardRecoveryAsync();
            Assert.True(viewModel.RecoverySessionId == null, viewModel.RecoveryError);
            Assert.True(File.Exists(copy)); // never touches the saved document
        }
        finally
        {
            if (Directory.Exists(directory)) Directory.Delete(directory, recursive: true);
        }
    }

    [Fact]
    public async Task Open_BadDocument_SetsErrorAndStaysUsable()
    {
        await using var engine = new EngineService();
        var viewModel = new DocumentViewModel(engine);

        await viewModel.OpenAsync("no-such.mad");

        Assert.False(viewModel.HasDocument);
        Assert.False(string.IsNullOrEmpty(viewModel.ErrorText));
        Assert.False(viewModel.IsBusy);
    }

    [Fact]
    public async Task ExportAsync_UsesProvidedPath()
    {
        await using var engine = new EngineService();
        string target = Path.Combine(Path.GetTempPath(), $"mad-provided-{Guid.NewGuid():N}.csv");
        var viewModel = new DocumentViewModel(engine, exportPath: _ => target);

        try
        {
            await viewModel.OpenAsync(MadPathResolver.DefaultDocument());
            await viewModel.RefreshAsync();
            await viewModel.ExportAsync("csv");

            Assert.True(File.Exists(target));
            var lines = File.ReadAllText(target).Split("\r\n", StringSplitOptions.None);
            Assert.Equal(78, lines.Length);
        }
        finally
        {
            if (File.Exists(target)) File.Delete(target);
        }
    }

    [Fact]
    public async Task SaveAs_WritesCopy_AndUpdatesFilePath()
    {
        await using var engine = new EngineService();
        var viewModel = new DocumentViewModel(engine);
        string target = Path.Combine(Path.GetTempPath(), $"mad-saveas-{Guid.NewGuid():N}.mad");

        try
        {
            await viewModel.OpenAsync(MadPathResolver.DefaultDocument());
            await viewModel.SaveAsAsync(target);

            Assert.True(File.Exists(target));
            Assert.Equal(target, viewModel.FilePath);
            Assert.Equal(Path.GetFileName(target), viewModel.FileName);
        }
        finally
        {
            if (File.Exists(target)) File.Delete(target);
        }
    }

    [Fact]
    public async Task Save_WithNoDocument_SetsError()
    {
        await using var engine = new EngineService();
        var viewModel = new DocumentViewModel(engine);

        await viewModel.SaveAsync();

        Assert.False(string.IsNullOrEmpty(viewModel.ErrorText));
    }

    [Fact]
    public async Task GetConnection_ReturnsSqliteSpec()
    {
        await using var engine = new EngineService();
        var viewModel = new DocumentViewModel(engine);

        await viewModel.OpenAsync(MadPathResolver.DefaultDocument());
        var spec = await viewModel.GetConnectionAsync();

        Assert.NotNull(spec);
        Assert.Equal(ConnectionDriver.Sqlite3, spec.Driver);
    }

    [Fact]
    public void ResolveCredentials_RecallsFromStore_AndSkipsSqlite()
    {
        var store = new InMemoryCredentialStore();
        store.Save("mysql:db.example.com:3306/employees", "root", "pw");

        var server = new ConnectionSpec(ConnectionDriver.MySql, null, "db.example.com", 3306, "employees", null, null, null);
        Assert.Equal("root:pw", DocumentViewModel.ResolveCredentials(server, store));

        var sqlite = new ConnectionSpec(ConnectionDriver.Sqlite3, "/db/ch.sqlite3", null, null, null, null, null, null);
        Assert.Null(DocumentViewModel.ResolveCredentials(sqlite, store));
    }

    private sealed class InMemoryCredentialStore : ICredentialStore
    {
        private readonly Dictionary<string, (string Username, string Password)> _values = new();

        public void Save(string key, string username, string password)
            => _values[key] = (username, password);

        public bool TryRead(string key, out string username, out string password)
        {
            if (_values.TryGetValue(key, out var value))
            {
                username = value.Username;
                password = value.Password;
                return true;
            }
            username = "";
            password = "";
            return false;
        }

        public void Delete(string key) => _values.Remove(key);
    }
}
