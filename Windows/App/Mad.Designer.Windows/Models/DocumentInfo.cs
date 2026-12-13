//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT

using System.Text.Json;

namespace Mad.Designer.Windows.Models;

/// <summary>A query's source connection, as <c>document-info</c> reports it.  A leaf
/// carries one so the app can prompt for its password or edit its connection without
/// the document-level connection; a composing node has none.  <see cref="UsernameHint"/>
/// is the username the document records (the credential row's non-secret `domain`),
/// never a password.</summary>
public sealed record QueryConnection(
    ConnectionDriver Driver,
    string? File,
    string? Host,
    int? Port,
    string? Database,
    string? ServerInstance,
    bool RequiresCredentials,
    string? UsernameHint)
{
    internal static QueryConnection? Parse(JsonElement e)
    {
        string token = e.TryGetProperty("driver", out var driverElement) && driverElement.ValueKind == JsonValueKind.String
            ? driverElement.GetString() ?? "" : "";
        ConnectionDriver driver;
        try
        {
            driver = ConnectionSpec.DriverFromToken(token);
        }
        catch (ArgumentException)
        {
            return null;
        }

        string? Str(string name) => e.TryGetProperty(name, out var value) && value.ValueKind == JsonValueKind.String
            ? value.GetString() : null;
        int? port = e.TryGetProperty("port", out var portElement) && portElement.ValueKind == JsonValueKind.Number
            ? portElement.GetInt32() : null;

        bool requires = e.TryGetProperty("requiresCredentials", out var requiresElement)
            && (requiresElement.ValueKind == JsonValueKind.True
                || (requiresElement.ValueKind == JsonValueKind.Number && requiresElement.GetInt32() != 0));

        return new QueryConnection(driver, Str("file"), Str("host"), port, Str("database"),
            Str("server"), requires, Str("usernameHint"));
    }

    /// <summary>The connection as the connection window collects it.  The username
    /// defaults to the document's hint; the password is never in the document.</summary>
    public ConnectionSpec ToSpec(string? username = null, string? password = null)
        => new(Driver, File, Host, Port, Database, ServerInstance,
            username ?? UsernameHint, password);
}

/// <summary>One query in a document, as the engine's <c>document-info</c> lists it.</summary>
public sealed record QueryInfo(long Id, string Name, bool IsRoot, bool IsComposing = false, QueryConnection? Connection = null)
{
    internal static QueryInfo Parse(JsonElement e) => new(
        e.GetProperty("id").GetInt64(),
        e.GetProperty("name").GetString() ?? "",
        e.TryGetProperty("isRoot", out var root)
            && (root.ValueKind == JsonValueKind.True
                || (root.ValueKind == JsonValueKind.Number && root.GetInt32() != 0)),
        e.TryGetProperty("isComposing", out var composing)
            && (composing.ValueKind == JsonValueKind.True
                || (composing.ValueKind == JsonValueKind.Number && composing.GetInt32() != 0)),
        e.TryGetProperty("connection", out var connection) && connection.ValueKind == JsonValueKind.Object
            ? QueryConnection.Parse(connection) : null);
}

/// <summary>One handle's recovery state, from `document-info`. <see cref="RecoveredFrom"/>
/// is the abandoned session this working session was adopted from, when the engine
/// reports that lineage.</summary>
public sealed record DocumentRecoveryInfo(string? Session, long Revision, string? Checkpoint, long Bytes,
    string? Error, string? RecoveredFrom = null);

/// <summary>The document's type, its queries and its live publication/recovery state, from
/// the engine's <c>document-info</c>. <see cref="Composed"/> distinguishes a Composition
/// Report from a Standard Report; the selected query is tracked separately by the client.</summary>
public sealed record DocumentInfo(bool Composed, long RootQuery, IReadOnlyList<QueryInfo> Queries,
    bool Dirty = false, bool SessionResult = false, bool ResultStale = false, DocumentRecoveryInfo? Recovery = null)
{
    public static DocumentInfo Parse(JsonElement root)
    {
        bool composed = root.TryGetProperty("composed", out var composedEl)
            && (composedEl.ValueKind == JsonValueKind.True || composedEl.ValueKind == JsonValueKind.Number && composedEl.GetInt32() != 0);

        long rootQuery = root.TryGetProperty("rootQuery", out var rootEl) && rootEl.ValueKind == JsonValueKind.Number
            ? rootEl.GetInt64() : 0;

        var queries = new List<QueryInfo>();
        if (root.TryGetProperty("queries", out var queriesEl))
        {
            foreach (var e in queriesEl.EnumerateArray()) queries.Add(QueryInfo.Parse(e));
        }
        bool dirty = Bool(root, "dirty");
        bool sessionResult = Bool(root, "sessionResult");
        bool stale = Bool(root, "resultStale");
        DocumentRecoveryInfo? recovery = null;
        if (root.TryGetProperty("recovery", out var recoveryElement) && recoveryElement.ValueKind == JsonValueKind.Object)
        {
            string? session = recoveryElement.TryGetProperty("session", out var sessionElement) && sessionElement.ValueKind == JsonValueKind.String
                ? sessionElement.GetString() : null;
            long revision = recoveryElement.TryGetProperty("revision", out var revisionElement) && revisionElement.ValueKind == JsonValueKind.Number
                ? revisionElement.GetInt64() : 0;
            string? checkpoint = recoveryElement.TryGetProperty("checkpoint", out var checkpointElement) && checkpointElement.ValueKind == JsonValueKind.String
                ? checkpointElement.GetString() : null;
            long bytes = recoveryElement.TryGetProperty("bytes", out var bytesElement) && bytesElement.ValueKind == JsonValueKind.Number
                ? bytesElement.GetInt64() : 0;
            string? error = recoveryElement.TryGetProperty("error", out var errorElement) && errorElement.ValueKind == JsonValueKind.String
                ? errorElement.GetString() : null;
            string? recoveredFrom = recoveryElement.TryGetProperty("recoveredFrom", out var fromElement) && fromElement.ValueKind == JsonValueKind.String
                ? fromElement.GetString() : null;
            recovery = new DocumentRecoveryInfo(session, revision, checkpoint, bytes, error, recoveredFrom);
        }
        return new DocumentInfo(composed, rootQuery, queries, dirty, sessionResult, stale, recovery);
    }

    private static bool Bool(JsonElement e, string name)
        => e.TryGetProperty(name, out var value)
            && (value.ValueKind == JsonValueKind.True
                || (value.ValueKind == JsonValueKind.Number && value.GetInt32() != 0));
}

/// <summary>One composed root output: a field and its persisted output key, in order.</summary>
public sealed record RootOutput(long Field, string Key);
