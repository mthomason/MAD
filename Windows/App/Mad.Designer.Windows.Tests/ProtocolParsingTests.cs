//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT

using System.Text.Json;
using Mad.Designer.Windows.Models;

namespace Mad.Designer.Windows.Tests;

/// <summary>The engine writes `isRoot` as a JSON boolean in document-info but as 1/0 in
/// query-model (an NSNumber made from a BOOL expression). Both forms must read as the same
/// fact, or the Result's Query workspace shows schema tables instead of its sources.</summary>
public sealed class ProtocolParsingTests
{
    [Theory]
    [InlineData("true", true)]
    [InlineData("1", true)]
    [InlineData("false", false)]
    [InlineData("0", false)]
    public void QueryModel_ReadsTheRootFlagFromEitherEncoding(string flag, bool expected)
    {
        string json = $$"""
            {
              "driver": "sqlite3",
              "tables": [], "links": [], "predicates": [], "groups": [],
              "queryId": 7,
              "isRoot": {{flag}}
            }
            """;

        using JsonDocument document = JsonDocument.Parse(json);
        Assert.Equal(expected, QueryModel.Parse(document.RootElement).IsRoot);
    }

    [Theory]
    [InlineData("true", true)]
    [InlineData("1", true)]
    [InlineData("false", false)]
    [InlineData("0", false)]
    public void QueryModel_ReadsTheComposingFlagFromEitherEncoding(string flag, bool expected)
    {
        string json = $$"""
            {
              "driver": "sqlite3",
              "tables": [], "links": [], "predicates": [], "groups": [],
              "queryId": 9,
              "isRoot": false,
              "isComposing": {{flag}}
            }
            """;

        using JsonDocument document = JsonDocument.Parse(json);
        Assert.Equal(expected, QueryModel.Parse(document.RootElement).IsComposing);
    }

    [Fact]
    public void DocumentInfo_ReportsAConnectionOnlyForALeaf()
    {
        string json = """
            {
              "composed": true,
              "rootQuery": 1,
              "queries": [
                { "id": 1, "name": "Result", "isRoot": true, "isComposing": true },
                { "id": 2, "name": "MySQL", "isRoot": false, "isComposing": false,
                  "connection": { "driver": "mysql", "host": "127.0.0.1", "port": 3306,
                                  "database": "db", "requiresCredentials": true,
                                  "usernameHint": "root", "connectionString": "(MySQL)[127.0.0.1:3306]db" } },
                { "id": 3, "name": "Composer", "isRoot": false, "isComposing": true }
              ]
            }
            """;

        using JsonDocument document = JsonDocument.Parse(json);
        DocumentInfo info = DocumentInfo.Parse(document.RootElement);

        Assert.Null(info.Queries.Single(q => q.Id == 1).Connection);
        Assert.Null(info.Queries.Single(q => q.Id == 3).Connection);

        QueryConnection leaf = info.Queries.Single(q => q.Id == 2).Connection!;
        Assert.Equal(ConnectionDriver.MySql, leaf.Driver);
        Assert.Equal("127.0.0.1", leaf.Host);
        Assert.Equal(3306, leaf.Port);
        Assert.Equal("db", leaf.Database);
        Assert.True(leaf.RequiresCredentials);
        Assert.Equal("root", leaf.UsernameHint);
        Assert.Equal("mysql:127.0.0.1:3306/db", leaf.ToSpec().CredentialKey);
    }

    [Fact]
    public void DocumentInfo_ReadsDirtyPreviewAndRecoveryState()
    {
        string json = """
            {
              "composed": false,
              "rootQuery": 1,
              "queries": [ { "id": 1, "name": "Result", "isRoot": true } ],
              "dirty": true,
              "sessionResult": 1,
              "resultStale": true,
              "recovery": {
                "session": "3B0D1A52-0000-0000-0000-000000000001",
                "revision": 4,
                "sequence": 2,
                "checkpoint": "/tmp/recovery/3B0D1A52/checkpoint-4.mad",
                "bytes": 16261,
                "recoveredFrom": "0A1B2C3D-0000-0000-0000-000000000009",
                "error": null
              }
            }
            """;

        using JsonDocument document = JsonDocument.Parse(json);
        DocumentInfo info = DocumentInfo.Parse(document.RootElement);

        Assert.True(info.Dirty);
        Assert.True(info.SessionResult);
        Assert.True(info.ResultStale);
        Assert.NotNull(info.Recovery);
        Assert.Equal("3B0D1A52-0000-0000-0000-000000000001", info.Recovery!.Session);
        Assert.Equal(4, info.Recovery.Revision);
        Assert.Equal(16261, info.Recovery.Bytes);
        Assert.Equal("0A1B2C3D-0000-0000-0000-000000000009", info.Recovery.RecoveredFrom);
        Assert.Null(info.Recovery.Error);
    }

    [Fact]
    public void DocumentInfo_WithNoRecoveryObjectReportsNoSession()
    {
        string json = """
            {
              "composed": false,
              "rootQuery": 1,
              "queries": [ { "id": 1, "name": "Result", "isRoot": true } ],
              "dirty": false
            }
            """;

        using JsonDocument document = JsonDocument.Parse(json);
        DocumentInfo info = DocumentInfo.Parse(document.RootElement);

        Assert.False(info.Dirty);
        Assert.False(info.SessionResult);
        Assert.False(info.ResultStale);
        Assert.Null(info.Recovery);
    }

    [Theory]
    [InlineData("true", true)]
    [InlineData("1", true)]
    [InlineData("0", false)]
    public void DocumentInfo_ReadsAQueryRootFlagFromEitherEncoding(string flag, bool expected)
    {
        string json = $$"""
            {
              "composed": true,
              "rootQuery": 1,
              "queries": [ { "id": 1, "name": "Result", "isRoot": {{flag}} } ]
            }
            """;

        using JsonDocument document = JsonDocument.Parse(json);
        Assert.Equal(expected, DocumentInfo.Parse(document.RootElement).Queries[0].IsRoot);
    }

    [Fact]
    public void NodeResult_ReadsTheGenerationAndPublicationTime()
    {
        string json = """
            {
              "query": 1,
              "name": "Result",
              "rowCount": 4,
              "columns": [ { "key": "s.id", "name": "id", "table": "s", "type": "Integer" } ],
              "rows": [],
              "generation": "82B760F2-080E-FE0E-5AB3-A6B23B26A315",
              "publishedAt": "2026-12-13T22:58:40Z"
            }
            """;

        using JsonDocument document = JsonDocument.Parse(json);
        NodeResult result = NodeResult.Parse(document.RootElement);

        Assert.Equal("82B760F2-080E-FE0E-5AB3-A6B23B26A315", result.Generation);
        Assert.Equal("2026-12-13T22:58:40Z", result.PublishedAt);
        Assert.Null(result.VerificationStructure);
        Assert.False(result.HasVerificationMetadata);
    }

    [Fact]
    public void NodeResult_ReadsTheVerificationStructure()
    {
        string json = """
            {
              "query": 1,
              "name": "Result",
              "rowCount": 0,
              "columns": [],
              "rows": [],
              "generation": "82B760F2-080E-FE0E-5AB3-A6B23B26A315",
              "publishedAt": "2026-12-13T22:58:40Z",
              "verification": { "structure": "verified", "rows": "read", "content": "not-checked" }
            }
            """;

        using JsonDocument document = JsonDocument.Parse(json);
        NodeResult result = NodeResult.Parse(document.RootElement);

        Assert.Equal("verified", result.VerificationStructure);
        Assert.True(result.HasVerificationMetadata);
        Assert.Equal(0, result.RowCount);
    }

    [Fact]
    public void NodeResult_ParsesUnsupportedVerificationStructureForLoaderRefusal()
    {
        string json = """
            {
              "query": 1,
              "name": "Result",
              "rowCount": 0,
              "columns": [],
              "rows": [],
              "generation": "82B760F2-080E-FE0E-5AB3-A6B23B26A315",
              "verification": { "structure": "future", "rows": "read", "content": "not-checked" }
            }
            """;

        using JsonDocument document = JsonDocument.Parse(json);
        NodeResult result = NodeResult.Parse(document.RootElement);

        Assert.True(result.HasVerificationMetadata);
        Assert.Equal("future", result.VerificationStructure);
    }

    [Theory]
    [InlineData("""{ "query": 1, "name": "n", "rowCount": 0, "columns": [], "rows": [], "verification": "verified" }""")]
    [InlineData("""{ "query": 1, "name": "n", "rowCount": 0, "columns": [], "rows": [], "verification": null }""")]
    [InlineData("""{ "query": 1, "name": "n", "rowCount": 0, "columns": [], "rows": [], "verification": [] }""")]
    [InlineData("""{ "query": 1, "name": "n", "rowCount": 0, "columns": [], "rows": [], "verification": {} }""")]
    [InlineData("""{ "query": 1, "name": "n", "rowCount": 0, "columns": [], "rows": [], "verification": { "rows": "read", "content": "not-checked" } }""")]
    [InlineData("""{ "query": 1, "name": "n", "rowCount": 0, "columns": [], "rows": [], "verification": { "structure": null, "rows": "read", "content": "not-checked" } }""")]
    [InlineData("""{ "query": 1, "name": "n", "rowCount": 0, "columns": [], "rows": [], "verification": { "structure": 1, "rows": "read", "content": "not-checked" } }""")]
    [InlineData("""{ "query": 1, "name": "n", "rowCount": 0, "columns": [], "rows": [], "verification": { "structure": "", "rows": "read", "content": "not-checked" } }""")]
    [InlineData("""{ "query": 1, "name": "n", "rowCount": 0, "columns": [], "rows": [], "verification": { "structure": "   ", "rows": "read", "content": "not-checked" } }""")]
    [InlineData("""{ "query": 1, "name": "n", "rowCount": 0, "columns": [], "rows": [], "verification": { "structure": "verified", "content": "not-checked" } }""")]
    [InlineData("""{ "query": 1, "name": "n", "rowCount": 0, "columns": [], "rows": [], "verification": { "structure": "verified", "rows": "read" } }""")]
    [InlineData("""{ "query": 1, "name": "n", "rowCount": 0, "columns": [], "rows": [], "verification": { "structure": "verified", "rows": 1, "content": "not-checked" } }""")]
    [InlineData("""{ "query": 1, "name": "n", "rowCount": 0, "columns": [], "rows": [], "verification": { "structure": "verified", "rows": "read", "content": 1 } }""")]
    [InlineData("""{ "query": 1, "name": "n", "rowCount": 0, "columns": [], "rows": [], "verification": { "structure": "verified", "rows": "", "content": "not-checked" } }""")]
    [InlineData("""{ "query": 1, "name": "n", "rowCount": 0, "columns": [], "rows": [], "verification": { "structure": "verified", "rows": "read", "content": "" } }""")]
    public void NodeResult_RejectsMalformedVerification(string json)
    {
        Assert.Throws<FormatException>(() => NodeResult.Parse(JsonDocument.Parse(json).RootElement));
    }
}
