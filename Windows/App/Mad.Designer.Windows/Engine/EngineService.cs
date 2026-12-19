//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT

using System.IO;
using System.Text.Json;
using Mad.Client;
using Mad.Designer.Windows.Infrastructure;
using Mad.Designer.Windows.Models;

namespace Mad.Designer.Windows.Engine;

/// <summary>The async facade over the Phase 4 <see cref="MadEngineClient"/>. It owns the
/// long-lived `mad serve` child process and serializes every request/response pair through a
/// semaphore, because the client's line protocol is single-threaded by design. Each blocking
/// call runs on the thread pool so the UI thread never waits on the engine.</summary>
public sealed class EngineService : IAsyncDisposable
{
    private readonly string? _madExe;
    private readonly string? _gnustepBin;
    private readonly SemaphoreSlim _gate = new(1, 1);
    private MadEngineClient? _client;
    private bool? _supportsClose;
    private HashSet<string>? _capabilities;

    public EngineService(string? madExe = null, string? gnustepBin = null)
    {
        _madExe = madExe;
        _gnustepBin = gnustepBin;
    }

    /// <summary>Adds the optional `query` scope for a transport request.  A zero id
    /// is the WPF root/default sentinel and is omitted so the engine resolves the
    /// report root; a negative id is invalid and fails locally instead of silently
    /// redirecting a leaf request to the root.</summary>
    internal static void AddQueryParameter(Dictionary<string, object?> parameters, long? query)
    {
        if (query is not long queryId) return;
        if (queryId < 0)
            throw new ArgumentOutOfRangeException(nameof(query), queryId,
                "A query identifier must be zero (the report root sentinel) or a positive id.");
        if (queryId > 0) parameters["query"] = queryId;
    }

    public bool IsRunning => _client?.IsRunning ?? false;

    public int Pid => _client?.Pid ?? -1;

    /// <summary>`engine-info` -- the identity of the engine this service launched.  A
    /// failure (an engine too old to answer, a missing executable) answers null, and
    /// the About window reports the engine as unknown rather than inventing an identity.</summary>
    public async Task<EngineInfo?> EngineInfoAsync()
    {
        await _gate.WaitAsync().ConfigureAwait(false);
        try
        {
            EnsureStarted();
            MadEngineClient client = _client!;
            return await Task.Run(() => client.EngineInfo()).ConfigureAwait(false);
        }
        catch
        {
            return null;
        }
        finally
        {
            _gate.Release();
        }
    }

    public async Task<OpenResult> OpenAsync(string path, string? host = null, int? port = null, string? database = null)
    {
        var parameters = new Dictionary<string, object?> { ["path"] = path };
        if (host != null) parameters["host"] = host;
        if (port is int portValue) parameters["port"] = portValue;
        if (database != null) parameters["database"] = database;

        var result = await CallAsync("open", parameters).ConfigureAwait(false);
        return new OpenResult(
            result.GetProperty("handle").GetInt32(),
            result.GetProperty("filename").GetString() ?? "",
            result.GetProperty("driver").GetString() ?? "");
    }

    /// <summary>The selected query's schema and output columns, scoped by <paramref name="query"/>.
    /// Omitted, it describes the document's report root.</summary>
    public async Task<DescribeResult> DescribeAsync(int handle, long? query = null)
    {
        var parameters = new Dictionary<string, object?> { ["handle"] = handle };
        AddQueryParameter(parameters, query);
        var result = await CallAsync("describe", parameters).ConfigureAwait(false);

        var columns = new List<ReportColumn>();
        foreach (var column in result.GetProperty("columns").EnumerateArray())
        {
            columns.Add(new ReportColumn(
                column.GetProperty("key").GetString() ?? "",
                column.GetProperty("name").GetString() ?? "",
                column.GetProperty("table").GetString(),
                column.GetProperty("type").GetString()));
        }

        var tables = new List<SchemaTable>();
        foreach (var table in result.GetProperty("tables").EnumerateArray())
        {
            var fields = new List<SchemaField>();
            foreach (var field in table.GetProperty("fields").EnumerateArray())
            {
                fields.Add(new SchemaField(
                    field.GetProperty("name").GetString() ?? "",
                    field.GetProperty("type").GetString() ?? "",
                    field.GetProperty("primaryKey").GetBoolean()));
            }
            tables.Add(new SchemaTable(table.GetProperty("name").GetString() ?? "", fields));
        }

        return new DescribeResult(
            result.GetProperty("driver").GetString() ?? "",
            columns,
            tables);
    }

    public async Task<string> QueryAsync(int handle)
    {
        var result = await CallAsync("query", new Dictionary<string, object?> { ["handle"] = handle }).ConfigureAwait(false);
        return result.GetProperty("sql").GetString() ?? "";
    }

    public async Task<QueryModel> QueryModelAsync(int handle, long? query = null)
    {
        var parameters = new Dictionary<string, object?> { ["handle"] = handle };
        AddQueryParameter(parameters, query);
        var result = await CallAsync("query-model", parameters).ConfigureAwait(false);
        return QueryModel.Parse(result);
    }

    public async Task<QueryModel> AddTableAsync(int handle, string table, long? query = null)
    {
        var parameters = new Dictionary<string, object?> { ["handle"] = handle, ["table"] = table };
        AddQueryParameter(parameters, query);
        var result = await CallAsync("add-table", parameters).ConfigureAwait(false);
        return QueryModel.Parse(result);
    }

    public async Task<QueryModel> RemoveTableAsync(int handle, long table, long? query = null)
    {
        var parameters = new Dictionary<string, object?> { ["handle"] = handle, ["table"] = table };
        AddQueryParameter(parameters, query);
        var result = await CallAsync("remove-table", parameters).ConfigureAwait(false);
        return QueryModel.Parse(result);
    }

    public async Task<QueryModel> AddLinkAsync(int handle, long leftField, long rightField, long? query = null)
    {
        var parameters = new Dictionary<string, object?> { ["handle"] = handle, ["leftField"] = leftField, ["rightField"] = rightField };
        AddQueryParameter(parameters, query);
        var result = await CallAsync("add-link", parameters).ConfigureAwait(false);
        return QueryModel.Parse(result);
    }

    public async Task<QueryModel> SetLinkTypeAsync(int handle, long link, int type, long? query = null)
    {
        var parameters = new Dictionary<string, object?> { ["handle"] = handle, ["link"] = link, ["type"] = type };
        AddQueryParameter(parameters, query);
        var result = await CallAsync("set-link-type", parameters).ConfigureAwait(false);
        return QueryModel.Parse(result);
    }

    public async Task<QueryModel> SwapLinkAsync(int handle, long link, long? query = null)
    {
        var parameters = new Dictionary<string, object?> { ["handle"] = handle, ["link"] = link };
        AddQueryParameter(parameters, query);
        var result = await CallAsync("swap-link", parameters).ConfigureAwait(false);
        return QueryModel.Parse(result);
    }

    public async Task<QueryModel> DeleteLinkAsync(int handle, long link, long? query = null)
    {
        var parameters = new Dictionary<string, object?> { ["handle"] = handle, ["link"] = link };
        AddQueryParameter(parameters, query);
        var result = await CallAsync("delete-link", parameters).ConfigureAwait(false);
        return QueryModel.Parse(result);
    }

    public async Task<QueryModel> AddPredicateAsync(int handle, long leftField, int op, string value, long? query = null)
    {
        var parameters = new Dictionary<string, object?> { ["handle"] = handle, ["leftField"] = leftField, ["operator"] = op, ["value"] = value };
        AddQueryParameter(parameters, query);
        var result = await CallAsync("add-predicate", parameters).ConfigureAwait(false);
        return QueryModel.Parse(result);
    }

    public async Task<QueryModel> RemovePredicateAsync(int handle, long predicate, long? query = null)
    {
        var parameters = new Dictionary<string, object?> { ["handle"] = handle, ["predicate"] = predicate };
        AddQueryParameter(parameters, query);
        var result = await CallAsync("remove-predicate", parameters).ConfigureAwait(false);
        return QueryModel.Parse(result);
    }

    public async Task<QueryModel> AddGroupAsync(int handle, long field, int sort, long? query = null)
    {
        var parameters = new Dictionary<string, object?> { ["handle"] = handle, ["field"] = field, ["sort"] = sort };
        AddQueryParameter(parameters, query);
        var result = await CallAsync("add-group", parameters).ConfigureAwait(false);
        return QueryModel.Parse(result);
    }

    public async Task<QueryModel> RemoveGroupAsync(int handle, long group, long? query = null)
    {
        var parameters = new Dictionary<string, object?> { ["handle"] = handle, ["group"] = group };
        AddQueryParameter(parameters, query);
        var result = await CallAsync("remove-group", parameters).ConfigureAwait(false);
        return QueryModel.Parse(result);
    }

    public async Task<SqlCompileResult> ValidateSqlAsync(int handle, string sql, long? query = null)
    {
        var parameters = new Dictionary<string, object?> { ["handle"] = handle, ["sql"] = sql };
        AddQueryParameter(parameters, query);
        var result = await CallAsync("validate-sql", parameters).ConfigureAwait(false);
        return SqlCompileResult.Parse(result);
    }

    public async Task<SqlCompileResult> ApplySqlAsync(int handle, string sql, long? query = null)
    {
        var parameters = new Dictionary<string, object?> { ["handle"] = handle, ["sql"] = sql };
        AddQueryParameter(parameters, query);
        var result = await CallAsync("apply-sql", parameters).ConfigureAwait(false);
        return SqlCompileResult.Parse(result);
    }

    /// <summary>The document's type and its queries (the composed root first, then each
    /// source). Distinguishes a Composition Report from a Standard Report.</summary>
    public async Task<DocumentInfo> DocumentInfoAsync(int handle)
    {
        var result = await CallAsync("document-info", new Dictionary<string, object?> { ["handle"] = handle }).ConfigureAwait(false);
        return DocumentInfo.Parse(result);
    }

    /// <summary>Creates a connection-less empty document the composition flows import
    /// children into, returning its handle.</summary>
    public async Task<OpenResult> CreateEmptyAsync(string path)
    {
        var result = await CallAsync("create-empty", new Dictionary<string, object?> { ["path"] = path }).ConfigureAwait(false);
        return new OpenResult(
            result.GetProperty("handle").GetInt32(),
            result.GetProperty("filename").GetString() ?? "",
            result.GetProperty("driver").GetString() ?? "");
    }

    public async Task<DocumentInfo> AddRootAsync(int handle, string name)
    {
        var result = await CallAsync("add-root", new Dictionary<string, object?> { ["handle"] = handle, ["name"] = name }).ConfigureAwait(false);
        return DocumentInfo.Parse(result);
    }

    /// <summary>Adds a source query: connects to a live source, imports its schema as a
    /// new database plus a named query.</summary>
    public async Task<DocumentInfo> AddSourceAsync(int handle, string name, ConnectionSpec spec)
    {
        var parameters = ConnectionParams(spec);
        parameters["handle"] = handle;
        parameters["name"] = name;
        var result = await CallAsync("add-source", parameters).ConfigureAwait(false);
        return DocumentInfo.Parse(result);
    }

    /// <summary>Adds a child query as a new input of the composed root.</summary>
    public async Task<QueryModel> AddUpstreamAsync(int handle, long childQueryId)
    {
        if (childQueryId <= 0)
            throw new ArgumentOutOfRangeException(nameof(childQueryId), childQueryId,
                "A child query identifier must be positive.");
        var result = await CallAsync("add-upstream", new Dictionary<string, object?> { ["handle"] = handle, ["query"] = childQueryId }).ConfigureAwait(false);
        return QueryModel.Parse(result);
    }

    /// <summary>Imports the query graph of another .mad as a child of the composed root.</summary>
    public async Task<DocumentInfo> ImportChildAsync(int handle, string path, string? name = null)
    {
        var parameters = new Dictionary<string, object?> { ["handle"] = handle, ["path"] = path };
        if (name != null) parameters["name"] = name;
        var result = await CallAsync("import-child", parameters).ConfigureAwait(false);
        return DocumentInfo.Parse(result);
    }

    /// <summary>Converts this standard report into a one-child composition.</summary>
    public async Task<DocumentInfo> ConvertAsync(int handle, string? childName = null)
    {
        var parameters = new Dictionary<string, object?> { ["handle"] = handle };
        if (childName != null) parameters["childName"] = childName;
        var result = await CallAsync("convert", parameters).ConfigureAwait(false);
        return DocumentInfo.Parse(result);
    }

    /// <summary>Chooses, names and orders the composed root's output fields.</summary>
    public async Task<QueryModel> SetRootOutputsAsync(int handle, IReadOnlyList<RootOutput> outputs)
    {
        var array = outputs.Select(o => (object)new Dictionary<string, object?> { ["field"] = o.Field, ["key"] = o.Key }).ToArray();
        var result = await CallAsync("set-root-outputs", new Dictionary<string, object?> { ["handle"] = handle, ["outputs"] = array }).ConfigureAwait(false);
        return QueryModel.Parse(result);
    }

    public async Task<LayoutModel> LayoutModelAsync(int handle, long? query = null)
    {
        var parameters = new Dictionary<string, object?> { ["handle"] = handle };
        AddQueryParameter(parameters, query);
        var result = await CallAsync("layout-model", parameters).ConfigureAwait(false);
        return LayoutModel.Parse(result);
    }

    public async Task<LayoutModel> AddElementAsync(int handle, string kind, long section, double x, double y, long? query = null)
    {
        var parameters = new Dictionary<string, object?> { ["handle"] = handle, ["kind"] = kind, ["section"] = section, ["x"] = x, ["y"] = y };
        AddQueryParameter(parameters, query);
        var result = await CallAsync("add-element", parameters).ConfigureAwait(false);
        return LayoutModel.Parse(result);
    }

    public async Task<LayoutModel> RemoveElementsAsync(int handle, IReadOnlyList<long> elements, long? query = null)
    {
        var parameters = new Dictionary<string, object?> { ["handle"] = handle, ["elements"] = elements.ToArray() };
        AddQueryParameter(parameters, query);
        var result = await CallAsync("remove-elements", parameters).ConfigureAwait(false);
        return LayoutModel.Parse(result);
    }

    public async Task<LayoutModel> DuplicateElementsAsync(int handle, IReadOnlyList<long> elements, long? query = null)
    {
        var parameters = new Dictionary<string, object?> { ["handle"] = handle, ["elements"] = elements.ToArray() };
        AddQueryParameter(parameters, query);
        var result = await CallAsync("duplicate-elements", parameters).ConfigureAwait(false);
        return LayoutModel.Parse(result);
    }

    public async Task<LayoutModel> MoveElementsAsync(int handle, IReadOnlyList<long> elements, long section, long? query = null)
    {
        var parameters = new Dictionary<string, object?> { ["handle"] = handle, ["elements"] = elements.ToArray(), ["section"] = section };
        AddQueryParameter(parameters, query);
        var result = await CallAsync("move-elements", parameters).ConfigureAwait(false);
        return LayoutModel.Parse(result);
    }

    public async Task<LayoutModel> SetElementGeometryAsync(int handle, IReadOnlyList<ElementGeometry> elements, long? query = null)
    {
        var array = elements.Select(e => (object)new Dictionary<string, object?>
        {
            ["id"] = e.Id, ["x"] = e.X, ["y"] = e.Y, ["w"] = e.W, ["h"] = e.H,
        }).ToArray();
        var parameters = new Dictionary<string, object?> { ["handle"] = handle, ["elements"] = array };
        AddQueryParameter(parameters, query);
        var result = await CallAsync("set-element-geometry", parameters).ConfigureAwait(false);
        return LayoutModel.Parse(result);
    }

    public async Task<LayoutModel> SetElementContentAsync(int handle, long element, ElementContent content, long? query = null)
    {
        var contentParams = new Dictionary<string, object?>();
        if (content.Text != null) contentParams["text"] = content.Text;
        if (content.Field != null) contentParams["field"] = content.Field;
        if (content.Function != null) contentParams["function"] = content.Function;
        if (content.Scope != null) contentParams["scope"] = content.Scope;
        if (content.Group != null) contentParams["group"] = content.Group;
        if (content.BarcodeType != null) contentParams["barcodeType"] = content.BarcodeType;
        if (content.HumanReadable != null) contentParams["humanReadable"] = content.HumanReadable;
        if (content.BorderStyle != null) contentParams["borderStyle"] = content.BorderStyle;
        if (content.Data != null) contentParams["data"] = content.Data;
        if (content.Presentation != null) contentParams["presentation"] = content.Presentation;
        if (content.PayloadMode != null) contentParams["payloadMode"] = content.PayloadMode;
        if (content.Field2 != null) contentParams["field2"] = content.Field2;
        if (content.UseStaticInput2 != null) contentParams["useStaticInput2"] = content.UseStaticInput2;
        if (content.StaticInput2 != null) contentParams["staticInput2"] = content.StaticInput2;
        if (content.InputType != null) contentParams["inputType"] = content.InputType;
        if (content.Formula != null)
        {
            contentParams["formula"] = new Dictionary<string, object?>
            {
                ["id"] = content.Formula.Id,
                ["name"] = content.Formula.Name,
                ["source"] = content.Formula.Source,
                ["functionScope"] = content.Formula.FunctionScope,
                ["functionType"] = content.Formula.FunctionType,
                ["inputType"] = content.Formula.InputType,
                ["resultType"] = content.Formula.ResultType,
            };
        }
        var parameters = new Dictionary<string, object?> { ["handle"] = handle, ["element"] = element, ["content"] = contentParams };
        AddQueryParameter(parameters, query);
        var result = await CallAsync("set-element-content", parameters).ConfigureAwait(false);
        return LayoutModel.Parse(result);
    }

    /// <summary>The barcode symbologies the engine can build, ordered by name — MADBarcode's
    /// own name table, served as <c>barcode-types</c>.</summary>
    public async Task<IReadOnlyList<BarcodeSymbology>> BarcodeTypesAsync()
    {
        var result = await CallAsync("barcode-types", new Dictionary<string, object?>()).ConfigureAwait(false);
        var types = new List<BarcodeSymbology>();
        if (result.TryGetProperty("types", out var array) && array.ValueKind == JsonValueKind.Array)
        {
            foreach (var entry in array.EnumerateArray()) types.Add(BarcodeSymbology.Parse(entry));
        }
        return types;
    }

    public async Task<LayoutModel> SetElementTypographyAsync(int handle, IReadOnlyList<long> elements, ElementTypography style, long? query = null)
    {
        var parameters = new Dictionary<string, object?> { ["handle"] = handle, ["elements"] = elements.ToArray() };
        if (style.FontName != null) parameters["fontname"] = style.FontName;
        if (style.FontSize != null) parameters["fontsize"] = style.FontSize;
        if (style.Bold != null) parameters["bold"] = style.Bold;
        if (style.Italic != null) parameters["italic"] = style.Italic;
        if (style.Underline != null) parameters["underline"] = style.Underline;
        if (style.Strikethrough != null) parameters["strikethrough"] = style.Strikethrough;
        if (style.HAlign != null) parameters["hAlign"] = style.HAlign;
        if (style.VAlign != null) parameters["vAlign"] = style.VAlign;
        AddQueryParameter(parameters, query);
        var result = await CallAsync("set-element-typography", parameters).ConfigureAwait(false);
        return LayoutModel.Parse(result);
    }

    public async Task<LayoutModel> SetElementBoxModelAsync(int handle, IReadOnlyList<long> elements, ElementBoxModel box, long? query = null)
    {
        var parameters = new Dictionary<string, object?> { ["handle"] = handle, ["elements"] = elements.ToArray() };
        if (box.BorderTop != null) parameters["borderTop"] = box.BorderTop;
        if (box.BorderBottom != null) parameters["borderBottom"] = box.BorderBottom;
        if (box.BorderLeft != null) parameters["borderLeft"] = box.BorderLeft;
        if (box.BorderRight != null) parameters["borderRight"] = box.BorderRight;
        if (box.Padding != null) parameters["padding"] = box.Padding;
        if (box.Margin != null) parameters["margin"] = box.Margin;
        AddQueryParameter(parameters, query);
        var result = await CallAsync("set-element-box-model", parameters).ConfigureAwait(false);
        return LayoutModel.Parse(result);
    }

    /// <summary>Sets (<paramref name="format"/> non-null) or explicitly resets (null) the
    /// stored numeric format of the listed elements.  The method exists only on engines
    /// advertising <c>set-element-numeric-format</c>; an engine without it is refused
    /// before any mutation rather than silently erasing the stored setting.</summary>
    public async Task<LayoutModel> SetElementNumericFormatAsync(int handle, IReadOnlyList<long> elements,
        NumericFormatContent? format, long? query = null)
    {
        var parameters = new Dictionary<string, object?>
        {
            ["handle"] = handle,
            ["elements"] = elements.ToArray(),
        };
        AddQueryParameter(parameters, query);
        if (format != null)
        {
            if (format.DecimalCount < 0 || format.DecimalCount > 38)
                throw new ArgumentOutOfRangeException(nameof(format), format.DecimalCount,
                    "Numeric format decimalCount must be from 0 to 38.");
            if (format.Locale != null && !IsValidLocale(format.Locale))
                throw new ArgumentException("Numeric format locale must be a non-empty locale identifier.", nameof(format));
        }
        if (!await SupportsCapabilityAsync("set-element-numeric-format").ConfigureAwait(false))
            throw new NotSupportedException("The running engine does not support setting element numeric formats.");
        if (format == null)
        {
            parameters["numericFormat"] = null;
        }
        else
        {
            var value = new Dictionary<string, object?>
            {
                ["enabled"] = format.Enabled,
                ["decimalCount"] = format.DecimalCount,
            };
            if (format.Locale != null) value["locale"] = format.Locale;
            parameters["numericFormat"] = value;
        }
        var result = await CallAsync("set-element-numeric-format", parameters).ConfigureAwait(false);
        return LayoutModel.Parse(result);
    }

    private static bool IsValidLocale(string locale)
    {
        if (locale.Length == 0 || locale.Length > 128) return false;
        foreach (char c in locale)
        {
            bool valid = char.IsAsciiLetterOrDigit(c) || c is '_' or '@' or '.' or '-' or ';' or '=';
            if (!valid) return false;
        }
        return true;
    }

    public async Task<LayoutModel> SetSectionAsync(int handle, long section, double? height, bool? visible, bool? pageBreak, long? query = null)
    {
        var parameters = new Dictionary<string, object?> { ["handle"] = handle, ["section"] = section };
        if (height != null) parameters["height"] = height;
        if (visible != null) parameters["visible"] = visible;
        if (pageBreak != null) parameters["pageBreak"] = pageBreak;
        AddQueryParameter(parameters, query);
        var result = await CallAsync("set-section", parameters).ConfigureAwait(false);
        return LayoutModel.Parse(result);
    }

    public async Task<LayoutModel> SetPaperSizeAsync(int handle, int paperSize)
    {
        var result = await CallAsync("set-paper-size", new Dictionary<string, object?> { ["handle"] = handle, ["paperSize"] = paperSize }).ConfigureAwait(false);
        return LayoutModel.Parse(result);
    }

    /// <summary>Refreshes the document.  A composed document may name one credential per
    /// source query in <paramref name="sourceCredentials"/> (query id → `user:password`);
    /// <paramref name="credentials"/> stays the single-credential fallback, and is the
    /// only form a Standard Report uses.</summary>
    public async Task<RefreshResult> RefreshAsync(int handle, int? rows = null, string? credentials = null,
        IReadOnlyDictionary<long, string>? sourceCredentials = null)
    {
        var parameters = new Dictionary<string, object?> { ["handle"] = handle };
        if (rows is int rowCount) parameters["rows"] = rowCount;
        if (credentials != null) parameters["credentials"] = credentials;
        if (sourceCredentials is { Count: > 0 })
        {
            parameters["sourceCredentials"] = sourceCredentials.ToDictionary(
                pair => pair.Key.ToString(System.Globalization.CultureInfo.InvariantCulture),
                pair => (object?)pair.Value);
        }

        var result = await CallAsync("refresh", parameters).ConfigureAwait(false);
        bool published = result.TryGetProperty("published", out var publishedElement)
            && (publishedElement.ValueKind == System.Text.Json.JsonValueKind.True
                || (publishedElement.ValueKind == System.Text.Json.JsonValueKind.Number && publishedElement.GetInt32() != 0));
        string? generation = result.TryGetProperty("generation", out var generationElement)
            && generationElement.ValueKind == System.Text.Json.JsonValueKind.String
            ? generationElement.GetString() : null;
        return new RefreshResult(
            result.GetProperty("rowCount").GetInt32(),
            result.GetProperty("elapsed").GetDouble(),
            published,
            generation);
    }

    /// <summary>Reports whether the running engine advertises a capability.  A capability
    /// lookup failure throws rather than guessing: an exact request is never silently
    /// downgraded to a lossy transport.</summary>
    public async Task<bool> SupportsCapabilityAsync(string capability)
    {
        HashSet<string> capabilities = await ReadCapabilitiesAsync().ConfigureAwait(false);
        return capabilities.Contains(capability);
    }

    private static bool ExactExporterFormat(string format) => format == "json" || format == "json-report";

    /// <summary>Verifies the prefix of an exact report written through the engine's
    /// file path.  The JSON exporter emits the schema identifier first, so reading a
    /// bounded prefix distinguishes exact <c>mad.report/2</c> from a downgraded
    /// <c>mad.report/1</c> without loading a large report into memory.</summary>
    internal static void ValidateExactReportFile(string path)
    {
        try
        {
            using FileStream stream = File.OpenRead(path);
            byte[] buffer = new byte[65536];
            int length = 0;
            while (length < buffer.Length)
            {
                int read = stream.Read(buffer, length, buffer.Length - length);
                if (read == 0) break;
                length += read;
            }
            if (length == 0)
            {
                throw new MadEngineException(-1,
                    "the engine reported an exact report file that is empty; no exported file was accepted.");
            }
            bool complete = length < buffer.Length;
            var reader = new Utf8JsonReader(buffer.AsSpan(0, length), isFinalBlock: complete, state: default);
            if (!reader.Read() || reader.TokenType != JsonTokenType.StartObject)
            {
                throw new MadEngineException(-1,
                    "the engine did not write an exact report object; no exported file was accepted.");
            }
            while (reader.Read())
            {
                if (reader.TokenType == JsonTokenType.EndObject) break;
                if (reader.TokenType != JsonTokenType.PropertyName)
                {
                    throw new MadEngineException(-1,
                        "the engine wrote a malformed exact report object; no exported file was accepted.");
                }
                bool isFormat = reader.ValueTextEquals("format");
                if (!reader.Read())
                {
                    throw new MadEngineException(-1,
                        "the engine wrote an incomplete exact report object; no exported file was accepted.");
                }
                if (isFormat)
                {
                    if (reader.TokenType == JsonTokenType.String && reader.GetString() == "mad.report/2")
                        return;
                    throw new MadEngineException(-1,
                        "the engine did not honor the exact report request for the exported file; no lossy result was accepted.");
                }
                reader.Skip();
            }
            throw new MadEngineException(-1,
                "the engine did not write the exact report schema identifier; no exported file was accepted.");
        }
        catch (MadEngineException)
        {
            throw;
        }
        catch (Exception exception) when (exception is IOException or UnauthorizedAccessException or JsonException or NotSupportedException or InvalidOperationException)
        {
            throw new MadEngineException(-1,
                "the exact report file could not be verified; no exported file was accepted.");
        }
    }

    /// <summary>Decides whether an export asks for the exact typed transport.  Omitted
    /// (<paramref name="exact"/> null) opts in when the running engine advertises
    /// <c>exact-values</c>, so older engines keep working; an explicit true refuses an
    /// engine or format without exact support instead of downgrading.</summary>
    private async Task<bool> ResolveExactAsync(string format, bool? exact)
    {
        if (exact == false) return false;
        if (exact == true && !ExactExporterFormat(format))
            throw new NotSupportedException($"Exact values are not available for the '{format}' format.");
        if (!ExactExporterFormat(format)) return false;
        bool supported = await SupportsCapabilityAsync("exact-values").ConfigureAwait(false);
        if (!supported && exact == true)
            throw new MadEngineException(1,
                "the running engine does not support exact values; the request was not downgraded.");
        return supported;
    }

    public async Task<string> ExportAsync(int handle, string format, long? query = null, string? generation = null,
        bool? exact = null)
    {
        var parameters = new Dictionary<string, object?> { ["handle"] = handle, ["format"] = format };
        AddQueryParameter(parameters, query);
        bool exactValues = await ResolveExactAsync(format, exact).ConfigureAwait(false);
        if (exactValues) parameters["exact"] = true;
        if (!string.IsNullOrEmpty(generation)) parameters["generation"] = generation;
        var result = await CallAsync("export", parameters).ConfigureAwait(false);
        string data = result.GetProperty("data").GetString() ?? "";
        if (exactValues)
        {
            try
            {
                using var document = JsonDocument.Parse(data);
                if (!document.RootElement.TryGetProperty("format", out var formatElement) ||
                    formatElement.ValueKind != JsonValueKind.String ||
                    formatElement.GetString() != "mad.report/2")
                {
                    throw new MadEngineException(-1,
                        "the engine did not honor the exact report request; no lossy result was accepted.");
                }
            }
            catch (JsonException)
            {
                throw new MadEngineException(-1,
                    "the engine returned malformed exact report JSON; no result was accepted.");
            }
        }
        return data;
    }

    /// <summary>Exports through the engine's own file writer and returns the byte count.
    /// The response's <c>data</c> member is text (the serve handler decodes the exporter's
    /// bytes as UTF-8), so it cannot carry a binary PDF; passing <c>path</c> makes the engine
    /// write the exporter's bytes to that file instead.</summary>
    public async Task<long> ExportToPathAsync(int handle, string format, string path, long? query = null, string? generation = null,
        bool? exact = null)
    {
        var parameters = new Dictionary<string, object?>
        {
            ["handle"] = handle,
            ["format"] = format,
            ["path"] = path,
        };
        AddQueryParameter(parameters, query);
        bool exactValues = await ResolveExactAsync(format, exact).ConfigureAwait(false);
        if (exactValues) parameters["exact"] = true;
        if (!string.IsNullOrEmpty(generation)) parameters["generation"] = generation;
        var result = await CallAsync("export", parameters).ConfigureAwait(false);
        long bytes = result.GetProperty("bytes").GetInt64();
        if (exactValues) ValidateExactReportFile(path);
        return bytes;
    }

    /// <summary>Reads one node's materialized rows — the query-scoped result read. Omitted,
    /// it reads the report root's published result. <paramref name="summary"/> asks only for
    /// the metadata and generation, without materializing the rows.</summary>
    public async Task<NodeResult> NodeResultAsync(int handle, long? query = null, bool summary = false, bool? exact = null)
    {
        var parameters = new Dictionary<string, object?> { ["handle"] = handle };
        AddQueryParameter(parameters, query);
        if (summary) parameters["summary"] = true;
        bool exactValues;
        if (exact == true)
        {
            if (!await SupportsCapabilityAsync("exact-values").ConfigureAwait(false))
                throw new MadEngineException(1,
                    "the running engine does not support exact values; the request was not downgraded.");
            exactValues = true;
        }
        else if (exact == false)
        {
            exactValues = false;
        }
        else
        {
            exactValues = await SupportsCapabilityAsync("exact-values").ConfigureAwait(false);
        }
        if (exactValues) parameters["exact"] = true;
        var result = await CallAsync("node-result", parameters).ConfigureAwait(false);
        if (exactValues)
        {
            if (!result.TryGetProperty("valueEncoding", out var valueEncoding) ||
                valueEncoding.ValueKind != JsonValueKind.String ||
                valueEncoding.GetString() != "exact")
            {
                throw new MadEngineException(-1,
                    "the engine did not honor the exact node-result request; no lossy result was accepted.");
            }
        }
        return NodeResult.Parse(result, summary);
    }

    /// <summary>Lists durable recovery sessions.  A null path lists them all.</summary>
    public async Task<IReadOnlyList<RecoverySessionInfo>> RecoveryListAsync(string? path = null)
    {
        var parameters = new Dictionary<string, object?>();
        if (!string.IsNullOrEmpty(path)) parameters["path"] = path;
        var result = await CallAsync("recovery-list", parameters).ConfigureAwait(false);
        var sessions = new List<RecoverySessionInfo>();
        if (!result.TryGetProperty("sessions", out var list) || list.ValueKind != System.Text.Json.JsonValueKind.Array)
        {
            return sessions;
        }
        foreach (var e in list.EnumerateArray())
        {
            string session = e.TryGetProperty("session", out var sessionElement) && sessionElement.ValueKind == System.Text.Json.JsonValueKind.String
                ? sessionElement.GetString() ?? "" : "";
            if (session.Length == 0) continue;
            string name = e.TryGetProperty("name", out var nameElement) && nameElement.ValueKind == System.Text.Json.JsonValueKind.String
                ? nameElement.GetString() ?? "" : "";
            string? sourcePath = e.TryGetProperty("sourcePath", out var sourceElement) && sourceElement.ValueKind == System.Text.Json.JsonValueKind.String
                ? sourceElement.GetString() : null;
            string? checkpoint = e.TryGetProperty("checkpoint", out var checkpointElement) && checkpointElement.ValueKind == System.Text.Json.JsonValueKind.String
                ? checkpointElement.GetString() : null;
            long revision = e.TryGetProperty("revision", out var revisionElement) && revisionElement.ValueKind == System.Text.Json.JsonValueKind.Number
                ? revisionElement.GetInt64() : 0;
            long sequence = e.TryGetProperty("sequence", out var sequenceElement) && sequenceElement.ValueKind == System.Text.Json.JsonValueKind.Number
                ? sequenceElement.GetInt64() : 0;
            long bytes = e.TryGetProperty("bytes", out var bytesElement) && bytesElement.ValueKind == System.Text.Json.JsonValueKind.Number
                ? bytesElement.GetInt64() : 0;
            bool dirty = e.TryGetProperty("dirty", out var dirtyElement)
                && (dirtyElement.ValueKind == System.Text.Json.JsonValueKind.True
                    || (dirtyElement.ValueKind == System.Text.Json.JsonValueKind.Number && dirtyElement.GetInt32() != 0));
            bool live = e.TryGetProperty("live", out var liveElement)
                && (liveElement.ValueKind == System.Text.Json.JsonValueKind.True
                    || (liveElement.ValueKind == System.Text.Json.JsonValueKind.Number && liveElement.GetInt32() != 0));
            bool untitled = e.TryGetProperty("untitled", out var untitledElement)
                && (untitledElement.ValueKind == System.Text.Json.JsonValueKind.True
                    || (untitledElement.ValueKind == System.Text.Json.JsonValueKind.Number && untitledElement.GetInt32() != 0));
            DateTimeOffset updated = DateTimeOffset.MinValue;
            if (e.TryGetProperty("updatedAt", out var updatedElement) && updatedElement.ValueKind == System.Text.Json.JsonValueKind.String)
            {
                DateTimeOffset.TryParse(updatedElement.GetString(), out updated);
            }
            sessions.Add(new RecoverySessionInfo(session, name, untitled, sourcePath, revision, dirty,
                updated, bytes, checkpoint, live, sequence));
        }
        return sessions;
    }

    /// <summary>Writes a checkpoint of the working definition for a handle.</summary>
    public async Task<RecoveryCheckpointResult> RecoveryCheckpointAsync(int handle)
    {
        var result = await CallAsync("recovery-checkpoint", new Dictionary<string, object?> { ["handle"] = handle }).ConfigureAwait(false);
        string session = result.TryGetProperty("session", out var sessionElement) && sessionElement.ValueKind == System.Text.Json.JsonValueKind.String
            ? sessionElement.GetString() ?? "" : "";
        long revision = result.TryGetProperty("revision", out var revisionElement) && revisionElement.ValueKind == System.Text.Json.JsonValueKind.Number
            ? revisionElement.GetInt64() : 0;
        long bytes = result.TryGetProperty("bytes", out var bytesElement) && bytesElement.ValueKind == System.Text.Json.JsonValueKind.Number
            ? bytesElement.GetInt64() : 0;
        long sequence = result.TryGetProperty("sequence", out var sequenceElement) && sequenceElement.ValueKind == System.Text.Json.JsonValueKind.Number
            ? sequenceElement.GetInt64() : 0;
        string? checkpoint = result.TryGetProperty("checkpoint", out var checkpointElement) && checkpointElement.ValueKind == System.Text.Json.JsonValueKind.String
            ? checkpointElement.GetString() : null;
        bool unchanged = result.TryGetProperty("unchanged", out var unchangedElement)
            && unchangedElement.ValueKind == System.Text.Json.JsonValueKind.True;
        return new RecoveryCheckpointResult(session, revision, bytes, checkpoint, unchanged, sequence);
    }

    /// <summary>Removes one recovery session's checkpoints.</summary>
    public async Task RecoveryDiscardAsync(string session)
    {
        await CallAsync("recovery-discard", new Dictionary<string, object?> { ["session"] = session }).ConfigureAwait(false);
    }

    /// <summary>Binds an opened checkpoint to the saved document it belongs to and marks
    /// the working definition dirty.  The engine creates a distinct working session and
    /// returns it; the caller must bind that identity immediately rather than keep the
    /// source session it asked to adopt.  The engine owns this state, so the five-second
    /// poll cannot erase it.</summary>
    public async Task<RecoveryAdoptResult> RecoveryAdoptAsync(int handle, string session)
    {
        var result = await CallAsync("recovery-adopt", new Dictionary<string, object?>
        {
            ["handle"] = handle,
            ["session"] = session,
        }).ConfigureAwait(false);
        string adopted = result.TryGetProperty("session", out var sessionElement) && sessionElement.ValueKind == System.Text.Json.JsonValueKind.String
            ? sessionElement.GetString() ?? "" : "";
        if (adopted.Length == 0)
        {
            throw new InvalidOperationException("recovery-adopt did not name the working session.");
        }
        string? recoveredFrom = result.TryGetProperty("recoveredFrom", out var fromElement) && fromElement.ValueKind == System.Text.Json.JsonValueKind.String
            ? fromElement.GetString() : null;
        string? sourcePath = result.TryGetProperty("sourcePath", out var sourceElement) && sourceElement.ValueKind == System.Text.Json.JsonValueKind.String
            ? sourceElement.GetString() : null;
        string? checkpoint = result.TryGetProperty("checkpoint", out var checkpointElement) && checkpointElement.ValueKind == System.Text.Json.JsonValueKind.String
            ? checkpointElement.GetString() : null;
        long revision = result.TryGetProperty("revision", out var revisionElement) && revisionElement.ValueKind == System.Text.Json.JsonValueKind.Number
            ? revisionElement.GetInt64() : 0;
        long sequence = result.TryGetProperty("sequence", out var sequenceElement) && sequenceElement.ValueKind == System.Text.Json.JsonValueKind.Number
            ? sequenceElement.GetInt64() : 0;
        bool dirty = result.TryGetProperty("dirty", out var dirtyElement)
            && (dirtyElement.ValueKind == System.Text.Json.JsonValueKind.True
                || (dirtyElement.ValueKind == System.Text.Json.JsonValueKind.Number && dirtyElement.GetInt32() != 0));
        return new RecoveryAdoptResult(adopted, recoveredFrom, sourcePath, checkpoint, revision, sequence, dirty);
    }

    /// <summary>Resolves a checkpoint path for a recovery session.</summary>
    public async Task<RecoveryRecoverResult> RecoveryRecoverAsync(string session)
    {
        var result = await CallAsync("recovery-recover", new Dictionary<string, object?> { ["session"] = session }).ConfigureAwait(false);
        string checkpoint = result.GetProperty("checkpoint").GetString() ?? "";
        string name = result.TryGetProperty("name", out var nameElement) && nameElement.ValueKind == System.Text.Json.JsonValueKind.String
            ? nameElement.GetString() ?? "" : "";
        string? sourcePath = result.TryGetProperty("sourcePath", out var sourceElement) && sourceElement.ValueKind == System.Text.Json.JsonValueKind.String
            ? sourceElement.GetString() : null;
        long revision = result.TryGetProperty("revision", out var revisionElement) && revisionElement.ValueKind == System.Text.Json.JsonValueKind.Number
            ? revisionElement.GetInt64() : 0;
        long bytes = result.TryGetProperty("bytes", out var bytesElement) && bytesElement.ValueKind == System.Text.Json.JsonValueKind.Number
            ? bytesElement.GetInt64() : 0;
        return new RecoveryRecoverResult(session, name, sourcePath, checkpoint, revision, bytes);
    }

    public async Task<int> TestConnectionAsync(ConnectionSpec spec)
    {
        var result = await CallAsync("test-connection", ConnectionParams(spec)).ConfigureAwait(false);
        return result.GetProperty("tableCount").GetInt32();
    }

    public async Task<OpenResult> CreateAsync(string path, ConnectionSpec spec)
    {
        var parameters = ConnectionParams(spec);
        parameters["path"] = path;
        var result = await CallAsync("create", parameters).ConfigureAwait(false);
        return new OpenResult(
            result.GetProperty("handle").GetInt32(),
            result.GetProperty("filename").GetString() ?? "",
            result.GetProperty("driver").GetString() ?? "");
    }

    public async Task<ConnectionSpec> ConnectionAsync(int handle)
    {
        var result = await CallAsync("connection", new Dictionary<string, object?> { ["handle"] = handle }).ConfigureAwait(false);
        var driver = ConnectionSpec.DriverFromToken(result.GetProperty("driver").GetString() ?? "");

        string? file = result.TryGetProperty("file", out var fileElement) ? fileElement.GetString() : null;
        if (!string.IsNullOrEmpty(file))
        {
            file = Path.GetFullPath(file); // GNUstep returns forward slashes on Windows
        }

        string? host = result.TryGetProperty("host", out var hostElement) ? hostElement.GetString() : null;
        int? port = result.TryGetProperty("port", out var portElement) ? portElement.GetInt32() : null;
        string? database = result.TryGetProperty("database", out var dbElement) ? dbElement.GetString() : null;
        string? server = result.TryGetProperty("server", out var serverElement) ? serverElement.GetString() : null;

        return new ConnectionSpec(driver, file, host, port, database, server, null, null);
    }

    /// <summary>Applies a connection.  With <paramref name="query"/> it edits only that
    /// source query's database, which is how a composition reconnects one source.</summary>
    public async Task ApplyConnectionAsync(int handle, ConnectionSpec spec, long? query = null)
    {
        var parameters = ConnectionParams(spec);
        parameters["handle"] = handle;
        AddQueryParameter(parameters, query);
        await CallAsync("apply-connection", parameters).ConfigureAwait(false);
    }

    public async Task<WriteResult> WriteAsync(int handle, string outPath, bool reproducible = false)
    {
        var parameters = new Dictionary<string, object?> { ["handle"] = handle, ["out"] = outPath };
        if (reproducible) parameters["reproducible"] = true;
        var result = await CallAsync("write", parameters).ConfigureAwait(false);
        return new WriteResult(
            result.GetProperty("path").GetString() ?? "",
            result.GetProperty("bytes").GetInt64());
    }

    /// <summary>Releases one document handle when the running engine advertises
    /// the `close` capability.  Older engines answer false without receiving an
    /// unknown method; a refusal (for example a dirty document) throws
    /// <see cref="MadEngineException"/> so the caller can leave the handle alive.</summary>
    public async Task<bool> CloseAsync(int handle)
    {
        await _gate.WaitAsync().ConfigureAwait(false);
        try
        {
            EnsureStarted();
            MadEngineClient client = _client!;
            if (_supportsClose == null)
            {
                try
                {
                    EngineInfo info = await Task.Run(() => client.EngineInfo()).ConfigureAwait(false);
                    bool advertised = false;
                    foreach (string capability in info.Capabilities)
                    {
                        if (capability == "close") { advertised = true; break; }
                    }
                    _supportsClose = advertised;
                }
                catch
                {
                    // A transient engine-info failure must not permanently disable
                    // close; older engines that cannot answer are retried on the
                    // next call and still receive no unknown method.
                    return false;
                }
            }
            if (_supportsClose != true) return false;
            await Task.Run(() => client.Close(handle)).ConfigureAwait(false);
            return true;
        }
        finally
        {
            _gate.Release();
        }
    }

    public async Task ShutdownAsync()
    {
        if (_client == null) return;

        await _gate.WaitAsync().ConfigureAwait(false);
        try
        {
            if (_client.IsRunning)
            {
                await Task.Run(() => _client.Shutdown()).ConfigureAwait(false);
            }
        }
        finally
        {
            _gate.Release();
        }
    }

    public async ValueTask DisposeAsync()
    {
        await ShutdownAsync().ConfigureAwait(false);
        _client?.Dispose();
        _gate.Dispose();
    }

    private static Dictionary<string, object?> ConnectionParams(ConnectionSpec spec)
    {
        var parameters = new Dictionary<string, object?> { ["driver"] = spec.Driver.Token() };
        if (spec.Driver == ConnectionDriver.Sqlite3)
        {
            parameters["file"] = spec.File;
        }
        else
        {
            parameters["host"] = spec.Host;
            parameters["port"] = spec.Port ?? spec.Driver.DefaultPort();
            parameters["database"] = spec.Database;
            if (spec.Driver == ConnectionDriver.SqlServer)
            {
                parameters["server"] = spec.ServerInstance;
            }
            if (!string.IsNullOrEmpty(spec.Username) || !string.IsNullOrEmpty(spec.Password))
            {
                parameters["credentials"] = $"{spec.Username}:{spec.Password}";
            }
        }
        return parameters;
    }

    private async Task<HashSet<string>> ReadCapabilitiesAsync()
    {
        await _gate.WaitAsync().ConfigureAwait(false);
        try
        {
            EnsureStarted();
            MadEngineClient client = _client!;
            if (_capabilities == null)
            {
                EngineInfo info;
                try
                {
                    info = await Task.Run(() => client.EngineInfo()).ConfigureAwait(false);
                }
                catch (Exception exception)
                {
                    throw new MadEngineException(-1,
                        $"could not read the engine's capabilities: {exception.Message}");
                }
                _capabilities = new HashSet<string>(info.Capabilities, StringComparer.Ordinal);
            }
            return _capabilities;
        }
        finally
        {
            _gate.Release();
        }
    }

    private async Task<JsonElement> CallAsync(string method, IReadOnlyDictionary<string, object?>? parameters = null)
    {
        await _gate.WaitAsync().ConfigureAwait(false);
        try
        {
            EnsureStarted();
            MadEngineClient client = _client!;
            return await Task.Run(() => client.CallOk(method, parameters)).ConfigureAwait(false);
        }
        finally
        {
            _gate.Release();
        }
    }

    private void EnsureStarted()
    {
        if (_client != null) return;

        string madExe = _madExe ?? MadPathResolver.MadExe();
        if (!File.Exists(madExe))
        {
            throw new MadEngineException(-1, $"the engine executable was not found at {madExe}; build it first with Windows/Engine/build.ps1");
        }

        _client = new MadEngineClient(madExe, _gnustepBin ?? MadPathResolver.GnustepBin());
        try
        {
            _client.Start();
        }
        catch (Exception exception)
        {
            _client = null;
            throw new MadEngineException(-1, $"could not start the engine: {exception.Message}");
        }
    }
}

/// <summary>A geometry patch for one element: its store id and new origin/size.</summary>
public sealed record ElementGeometry(long Id, double X, double Y, double W, double H);

/// <summary>A type-specific content patch. Only non-null members are sent.</summary>
public sealed record ElementContent(string? Text = null, long? Field = null, int? Function = null, int? Scope = null, int? Group = null)
{
    /// <summary>A barcode's symbology id (MADBarcodeType's raw zint value).</summary>
    public int? BarcodeType { get; init; }

    /// <summary>Whether the symbol prints its value below the bars.</summary>
    public bool? HumanReadable { get; init; }

    /// <summary>The barcode's border style, as the inspector's 0/1/2 index.</summary>
    public int? BorderStyle { get; init; }

    /// <summary>An image element's picture as base64 PNG (empty clears it).</summary>
    public string? Data { get; init; }

    /// <summary>An image element's presentation mode (0 embedded PNG, 1 field-backed PNG).</summary>
    public int? Presentation { get; init; }

    /// <summary>A barcode's payload mode (0 legacy, 1 canonical).</summary>
    public int? PayloadMode { get; init; }

    /// <summary>A barcode's optional second-slot binding.</summary>
    public long? Field2 { get; init; }
    public bool? UseStaticInput2 { get; init; }
    public string? StaticInput2 { get; init; }

    /// <summary>An aggregate's input kind (0 field, 1 formula) and stored formula definition.</summary>
    public int? InputType { get; init; }
    public FormulaContent? Formula { get; init; }
}

/// <summary>A bulk typography patch. Only non-null members are sent.</summary>
public sealed record ElementTypography(
    string? FontName = null,
    double? FontSize = null,
    bool? Bold = null,
    bool? Italic = null,
    bool? Underline = null,
    bool? Strikethrough = null,
    int? HAlign = null,
    int? VAlign = null);

/// <summary>A bulk box-model patch. Only non-null members are sent.</summary>
public sealed record ElementBoxModel(
    double? BorderTop = null,
    double? BorderBottom = null,
    double? BorderLeft = null,
    double? BorderRight = null,
    double? Padding = null,
    double? Margin = null);
