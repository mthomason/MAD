//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT

using System.Diagnostics;
using System.IO;
using System.Text.Json;
using System.Threading;
using Mad.Client;
using Mad.Designer.Windows.Engine;
using Mad.Designer.Windows.Infrastructure;
using Mad.Designer.Windows.Models;

// The context-detector test below blocks deliberately, to reproduce the OnClosed
// synchronous-dispose path; xUnit1031's deadlock warning is therefore expected there.
#pragma warning disable xUnit1031

namespace Mad.Designer.Windows.Tests;

[Collection("Engine")]
public sealed class EngineServiceTests
{
    [Fact]
    public void QueryParameter_ZeroIsRootSentinel_AndNegativeIdsAreRejected()
    {
        var parameters = new Dictionary<string, object?>();
        EngineService.AddQueryParameter(parameters, 0);
        Assert.False(parameters.ContainsKey("query"));

        EngineService.AddQueryParameter(parameters, 7);
        Assert.Equal(7L, parameters["query"]);

        parameters.Clear();
        Assert.Throws<ArgumentOutOfRangeException>(() => EngineService.AddQueryParameter(parameters, -1));
        Assert.False(parameters.ContainsKey("query"));
        Assert.Throws<ArgumentOutOfRangeException>(() => EngineService.AddQueryParameter(parameters, long.MinValue));
        Assert.False(parameters.ContainsKey("query"));
    }

    [Fact]
    public async Task OptionalQueryMethods_WithNegativeQueryId_RejectBeforeStartingEngine()
    {
        await using var service = new EngineService();
        var spec = new ConnectionSpec(ConnectionDriver.Sqlite3, "/tmp/probe.sqlite3", null, null, null, null, null, null);
        var operations = new Func<Task>[]
        {
            () => service.DescribeAsync(0, -1),
            () => service.QueryModelAsync(0, -1),
            () => service.AddTableAsync(0, "t", -1),
            () => service.AddLinkAsync(0, 1, 2, -1),
            () => service.LayoutModelAsync(0, -1),
            () => service.AddElementAsync(0, "text", 0, 0, 0, -1),
            () => service.SetElementGeometryAsync(0, Array.Empty<ElementGeometry>(), -1),
            () => service.ExportAsync(0, "csv", -1),
            () => service.ExportToPathAsync(0, "csv", "/tmp/probe.csv", -1),
            () => service.NodeResultAsync(0, -1),
            () => service.ApplyConnectionAsync(0, spec, -1),
            () => service.AddUpstreamAsync(0, -1),
        };
        foreach (var operation in operations)
            await Assert.ThrowsAsync<ArgumentOutOfRangeException>(operation);
        await Assert.ThrowsAsync<ArgumentOutOfRangeException>(() => service.AddUpstreamAsync(0, 0));
        Assert.False(service.IsRunning);
    }

    [Fact]
    public async Task LondonFlow_OpenDescribeQueryRefreshExport_Completes()
    {
        await using var service = new EngineService();

        var open = await service.OpenAsync(MadPathResolver.DefaultDocument());
        Assert.True(open.Handle >= 0);
        Assert.Equal("Sqlite 3", open.Driver);
        Assert.True(service.Pid > 0);

        var describe = await service.DescribeAsync(open.Handle);
        Assert.Equal(21, describe.Columns.Count);
        Assert.Equal(11, describe.Tables.Count);
        Assert.Equal("\"Album0\".\"AlbumId\"", describe.Columns[0].Key);

        string sql = await service.QueryAsync(open.Handle);
        Assert.Contains("FROM", sql);

        var refresh = await service.RefreshAsync(open.Handle);
        Assert.Equal(76, refresh.RowCount);

        string json = await service.ExportAsync(open.Handle, "json");
        using var report = JsonDocument.Parse(json);
        Assert.Equal(76, report.RootElement.GetProperty("rows").GetArrayLength());

        string csv = await service.ExportAsync(open.Handle, "csv");
        var lines = csv.Split("\r\n", StringSplitOptions.None);
        Assert.Equal(78, lines.Length);
    }

    [Fact]
    public async Task CloseAsync_IsCapabilityNegotiated_AndReleasesCleanHandles()
    {
        await using var service = new EngineService();
        var open = await service.OpenAsync(MadPathResolver.DefaultDocument());
        EngineInfo? info = await service.EngineInfoAsync();
        bool advertised = false;
        if (info != null)
        {
            foreach (string capability in info.Capabilities)
            {
                if (capability == "close") { advertised = true; break; }
            }
        }
        bool closed = await service.CloseAsync(open.Handle);
        Assert.Equal(advertised, closed);
        if (advertised)
        {
            // A source-built engine that advertises close releases the handle and
            // refuses stale requests without touching later documents.
            var stale = await Assert.ThrowsAsync<Mad.Client.MadEngineException>(
                () => service.DescribeAsync(open.Handle));
            Assert.Equal(1, stale.Code);
            var again = await service.OpenAsync(MadPathResolver.DefaultDocument());
            Assert.True(again.Handle > open.Handle);
            Assert.NotEmpty((await service.DescribeAsync(again.Handle)).Columns);
        }
        else
        {
            // An older engine without the close capability is left untouched and
            // the open handle keeps working; no unknown-method failure occurs.
            Assert.True(closed == false);
            Assert.NotEmpty((await service.DescribeAsync(open.Handle)).Columns);
        }
    }

    [Fact]
    public async Task CreateFromSqlite_ThenDescribeRefresh_Completes()
    {
        string sqlite = CopyChinookToTemp();
        string mad = Path.Combine(Path.GetTempPath(), $"mad-create-{Guid.NewGuid():N}.mad");
        try
        {
            await using var service = new EngineService();
            var spec = new ConnectionSpec(ConnectionDriver.Sqlite3, sqlite, null, null, null, null, null, null);

            var open = await service.CreateAsync(mad, spec);
            Assert.True(open.Handle >= 0);
            Assert.Equal("Sqlite 3", open.Driver);

            var describe = await service.DescribeAsync(open.Handle);
            Assert.Equal(11, describe.Tables.Count);

            var refresh = await service.RefreshAsync(open.Handle);
            Assert.True(refresh.RowCount >= 0);
        }
        finally
        {
            if (File.Exists(sqlite)) File.Delete(sqlite);
            if (File.Exists(mad)) File.Delete(mad);
        }
    }

    [Fact]
    public async Task TestConnection_Sqlite_ReportsTableCount()
    {
        string sqlite = CopyChinookToTemp();
        try
        {
            await using var service = new EngineService();
            var spec = new ConnectionSpec(ConnectionDriver.Sqlite3, sqlite, null, null, null, null, null, null);
            Assert.Equal(11, await service.TestConnectionAsync(spec));
        }
        finally
        {
            if (File.Exists(sqlite)) File.Delete(sqlite);
        }
    }

    [Fact]
    public async Task EngineService_Dispose_StopsProcess()
    {
        int pid;
        await using (var service = new EngineService())
        {
            _ = await service.OpenAsync(MadPathResolver.DefaultDocument());
            pid = service.Pid;
            Assert.True(pid > 0);
        }

        for (int i = 0; i < 50; i++)
        {
            try
            {
                Process.GetProcessById(pid);
            }
            catch (ArgumentException)
            {
                return; // the process no longer exists
            }
            await Task.Delay(100);
        }
        Assert.Fail($"engine process {pid} is still running after disposal");
    }

    [Fact]
    public void EngineService_DoesNotCaptureSynchronizationContext()
    {
        var previous = SynchronizationContext.Current;
        SynchronizationContext.SetSynchronizationContext(new PostThrowingSynchronizationContext());
        try
        {
            var service = new EngineService();
            try
            {
                var open = service.OpenAsync(MadPathResolver.DefaultDocument()).GetAwaiter().GetResult();
                Assert.True(open.Handle >= 0);
                var describe = service.DescribeAsync(open.Handle).GetAwaiter().GetResult();
                Assert.Equal(21, describe.Columns.Count);
            }
            finally
            {
                service.DisposeAsync().GetAwaiter().GetResult();
            }
        }
        finally
        {
            SynchronizationContext.SetSynchronizationContext(previous);
        }
    }

    private static string CopyChinookToTemp()
    {
        string source = Path.Combine(MadPathResolver.RepoRoot(), "MADDesigner", "Resources", "Assets", "Samples.xcassets", "Data", "chinook.dataset", "chinook.sqlite3");
        string temp = Path.Combine(Path.GetTempPath(), $"mad-chinook-{Guid.NewGuid():N}.sqlite3");
        File.Copy(source, temp);
        return temp;
    }

    private sealed class PostThrowingSynchronizationContext : SynchronizationContext
    {
        public override void Post(SendOrPostCallback d, object? state)
            => throw new InvalidOperationException("an await posted to the captured synchronization context");
    }
}
