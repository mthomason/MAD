//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT

//
//  MadEngineClient.cs
//  The .NET side of the Phase 4 process contract (docs/developers/build/windows.md §Phase 4):
//  it spawns `mad serve`, speaks the newline-delimited JSON protocol, and exposes the
//  seven methods (open, describe, query, refresh, export, write, shutdown) as typed calls.
//
//  Standard output is the protocol; the engine's diagnostics stay on its standard
//  error, which this client leaves alone.  The child process is given the GNUstep
//  bin directory on PATH so `mad.exe` can find the shipped DLLs it links.
//

using System.Diagnostics;
using System.Text;
using System.Text.Json;

namespace Mad.Client;

/// <summary>The engine's answer to `engine-info`.  Every identity field is nullable:
/// an engine built without the generated identity file reports nulls, never a guess.</summary>
public sealed record EngineInfo(
	int ProtocolVersion,
	string? EngineVersion,
	string? EngineRevision,
	string? SourceCommit,
	string? SourceCommitShort,
	bool? SourceDirty,
	IReadOnlyList<string> Capabilities);

/// <summary>The source a failed composition refresh named: its leaf query, the name
/// the engine reports, and the connection string the credential map is keyed by.
/// Null on every error that is not a named source.</summary>
public sealed class MadEngineErrorSource
{
	public string Name { get; set; } = "";
	public long QueryId { get; set; }
	public string ConnectionString { get; set; } = "";
}

/// <summary>The `error` member of a failed response.</summary>
public sealed class MadEngineError
{
	public int Code { get; set; }
	public string Message { get; set; } = "";

	/// <summary>The stable machine reason when the engine supplies one (for example
	/// `not_refreshed`, `node_not_refreshed` or `node_unsupported`).  Null when the
	/// error has no reason member.</summary>
	public string? Reason { get; set; }

	/// <summary>The failing composition source, when `refresh` reported one.</summary>
	public MadEngineErrorSource? Source { get; set; }
}

/// <summary>One parsed response line from `mad serve`.</summary>
public sealed class MadEngineResponse
{
	public JsonElement Id { get; set; }
	public bool Ok { get; set; }
	public JsonElement Result { get; set; }
	public MadEngineError? Error { get; set; }

	public static MadEngineResponse Parse(string line) => Parse(line, null);

	internal static MadEngineResponse Parse(string line, string? method)
	{
		if (string.IsNullOrWhiteSpace(line))
		{
			throw MalformedResponse(method, "the response line was empty");
		}
		JsonDocument document;
		try
		{
			document = JsonDocument.Parse(line);
		}
		catch (JsonException)
		{
			// Do not include the raw line or its parser exception text here: a
			// malformed legacy response can carry row values that must not reach
			// errors, logs or the WPF UI.
			throw MalformedResponse(method, "the response was not valid JSON");
		}
		using (document)
		{
			var root = document.RootElement;
			if (root.ValueKind != JsonValueKind.Object)
			{
				throw MalformedResponse(method, "the response was not a JSON object");
			}
			var response = new MadEngineResponse();
			var seen = new HashSet<string>(StringComparer.Ordinal);
			bool sawOk = false;
			bool sawError = false;
			foreach (var property in root.EnumerateObject())
			{
				if (!seen.Add(property.Name))
				{
					throw MalformedResponse(method, "the response repeated a member");
				}
				switch (property.Name)
				{
					case "id":
						if (property.Value.ValueKind != JsonValueKind.Number &&
							property.Value.ValueKind != JsonValueKind.String &&
							property.Value.ValueKind != JsonValueKind.Null)
						{
							throw MalformedResponse(method, "the response id had an unsupported type");
						}
						response.Id = property.Value.Clone();
						break;
					case "ok":
						if (property.Value.ValueKind != JsonValueKind.True &&
							property.Value.ValueKind != JsonValueKind.False)
						{
							throw MalformedResponse(method, "the response ok member was not a boolean");
						}
						response.Ok = property.Value.GetBoolean();
						sawOk = true;
						break;
					case "result":
						response.Result = property.Value.Clone();
						break;
					case "error":
						sawError = true;
						response.Error = ParseError(property.Value, method);
						break;
				}
			}
			if (!sawOk)
			{
				throw MalformedResponse(method, "the response had no ok member");
			}
			if (response.Ok)
			{
				if (!seen.Contains("result"))
				{
					throw MalformedResponse(method, "the successful response had no result member");
				}
			}
			else if (!sawError || response.Error == null)
			{
				throw MalformedResponse(method, "the error response had no error member");
			}
			return response;
		}
	}

	private static MadEngineError ParseError(JsonElement error, string? method)
	{
		if (error.ValueKind != JsonValueKind.Object)
		{
			throw MalformedResponse(method, "the error member was not a JSON object");
		}
		int code;
		if (!error.TryGetProperty("code", out var codeValue) ||
			codeValue.ValueKind != JsonValueKind.Number ||
			!codeValue.TryGetInt32(out code))
		{
			throw MalformedResponse(method, "the error member had no integer code");
		}
		string message;
		if (!error.TryGetProperty("message", out var messageValue) ||
			messageValue.ValueKind != JsonValueKind.String)
		{
			throw MalformedResponse(method, "the error member had no string message");
		}
		message = messageValue.GetString() ?? "";
		var parsed = new MadEngineError { Code = code, Message = message };
		if (error.TryGetProperty("reason", out var reasonValue))
		{
			if (reasonValue.ValueKind != JsonValueKind.String)
			{
				throw MalformedResponse(method, "the error member reason was not a string");
			}
			parsed.Reason = reasonValue.GetString();
		}
		if (error.TryGetProperty("source", out var source) && source.ValueKind == JsonValueKind.Object)
		{
			parsed.Source = new MadEngineErrorSource
			{
				Name = source.TryGetProperty("name", out var name) && name.ValueKind == JsonValueKind.String
					? name.GetString() ?? "" : "",
				QueryId = source.TryGetProperty("queryId", out var queryId) && queryId.ValueKind == JsonValueKind.Number
					? queryId.GetInt64() : 0,
				ConnectionString = source.TryGetProperty("connectionString", out var connectionString)
					&& connectionString.ValueKind == JsonValueKind.String
					? connectionString.GetString() ?? "" : "",
			};
		}
		return parsed;
	}

	private static MadEngineException MalformedResponse(string? method, string detail)
	{
		string target = string.IsNullOrEmpty(method)
			? "the engine request"
			: $"the engine request '{method}'";
		return new MadEngineException(-1,
			$"the engine returned a malformed protocol response for {target}: {detail}. No response value was accepted; the engine session remains available for subsequent requests.");
	}

	/// <summary>Throws a <see cref="MadEngineException"/> when the response is not `ok`.</summary>
	public void EnsureOk()
	{
		if (!Ok)
		{
			throw new MadEngineException(Error?.Code ?? -1, Error?.Message ?? "the engine reported an error",
				Error?.Source, Error?.Reason);
		}
	}
}

/// <summary>A non-`ok` response, carrying the engine's error code (the CLI exit code)
/// and, for a composition refresh that failed on one source, that source's identity.</summary>
public sealed class MadEngineException : Exception
{
	public int Code { get; }

	/// <summary>The failing composition source, or null when the error was not
	/// source-scoped.  Named `SourceInfo` because <see cref="Exception.Source"/> is the
	/// runtime's assembly name and must not be shadowed.</summary>
	public MadEngineErrorSource? SourceInfo { get; }

	/// <summary>The stable machine reason supplied by the engine, or null when the
	/// response carried none.</summary>
	public string? Reason { get; }

	public MadEngineException(int code, string message, MadEngineErrorSource? source = null, string? reason = null) : base(message)
	{
		Code = code;
		SourceInfo = source;
		Reason = reason;
	}
}

/// <summary>A `mad serve` child process and the request/response line protocol.</summary>
public sealed class MadEngineClient : IDisposable
{
	private static readonly TimeSpan DefaultShutdownTimeout = TimeSpan.FromSeconds(5);

	private readonly string _madExePath;
	private readonly string? _gnustepBinPath;
	private readonly ProcessStartInfo? _testStartInfo;
	private Process? _process;
	private StreamWriter? _stdin;
	private StreamReader? _stdout;
	private readonly StringBuilder _stderr = new();
	private int _nextId = 1;
	private bool _disposed;

	public MadEngineClient(string madExePath, string? gnustepBinPath = null)
	{
		_madExePath = madExePath;
		_gnustepBinPath = gnustepBinPath;
	}

	/// <summary>Starts a supplied command instead of `mad serve`; tests only.</summary>
	internal MadEngineClient(ProcessStartInfo startInfo)
	{
		_madExePath = startInfo.FileName;
		_testStartInfo = startInfo;
	}

	public bool IsRunning => _process is { HasExited: false };

	/// <summary>The engine's standard error, drained continuously so the child never
	/// blocks on a full pipe.  Protocol output stays on standard output.</summary>
	public string Stderr => _stderr.ToString();

	/// <summary>The child's process id once started, or -1.</summary>
	public int Pid => _process?.Id ?? -1;

	/// <summary>The child's exit code once it has exited, or -1 while it runs.</summary>
	public int ExitCode => _process is { HasExited: true } ? _process.ExitCode : -1;

	public void Start()
	{
		if (_process != null)
		{
			throw new InvalidOperationException("the engine process is already started");
		}

		var startInfo = _testStartInfo ?? new ProcessStartInfo
		{
			FileName = _madExePath,
			Arguments = "serve",
			RedirectStandardInput = true,
			RedirectStandardOutput = true,
			RedirectStandardError = true,
			UseShellExecute = false,
			CreateNoWindow = true,
		};

		if (_testStartInfo == null && !string.IsNullOrEmpty(_gnustepBinPath))
		{
			var separator = Path.PathSeparator;
			var inherited = Environment.GetEnvironmentVariable("PATH") ?? "";
			startInfo.Environment["PATH"] = _gnustepBinPath + separator + inherited;
		}

		_process = new Process { StartInfo = startInfo };
		if (!_process.Start())
		{
			throw new InvalidOperationException("could not start the engine process");
		}

		_stdin = _process.StandardInput;
		_stdin.NewLine = "\n";
		_stdout = _process.StandardOutput;

		// Drain the engine's standard error on a background thread.  Without this the
		// child can block writing diagnostics once the pipe buffer fills, while this
		// client blocks reading standard output -- a deadlock.  The bytes are kept so
		// a failing test can surface what the engine reported.
		_process.ErrorDataReceived += (_, eventArgs) =>
		{
			if (eventArgs.Data != null) _stderr.AppendLine(eventArgs.Data);
		};
		_process.BeginErrorReadLine();
	}

	/// <summary>Sends one request and reads its response.</summary>
	public MadEngineResponse Call(string method, IReadOnlyDictionary<string, object?>? parameters = null)
	{
		EnsureRunning();

		int id = _nextId++;
		var request = new Dictionary<string, object?>
		{
			["id"] = id,
			["method"] = method,
			["params"] = parameters ?? new Dictionary<string, object?>(),
		};

		_stdin!.WriteLine(JsonSerializer.Serialize(request));
		_stdin.Flush();

		string? line = _stdout!.ReadLine();
		if (line == null)
		{
			throw new MadEngineException(-1, "the engine closed its standard output before answering");
		}
		MadEngineResponse response = MadEngineResponse.Parse(line, method);
		if (response.Id.ValueKind != JsonValueKind.Number ||
			!response.Id.TryGetInt32(out int responseId) || responseId != id)
		{
			throw new MadEngineException(-1,
				$"the engine answered a different request while handling '{method}'; the response stream is out of order and no value was accepted.");
		}
		return response;
	}

	/// <summary>Sends a request and returns its `result` member, throwing on `ok: false`.</summary>
	public JsonElement CallOk(string method, IReadOnlyDictionary<string, object?>? parameters = null)
	{
		var response = Call(method, parameters);
		response.EnsureOk();
		return response.Result;
	}

	/// <summary>Sends one raw protocol line and reads its response.  This is how a test
	/// exercises malformed input, which the formatted `Call` cannot produce.</summary>
	public MadEngineResponse SendRaw(string line)
	{
		EnsureRunning();
		_stdin!.WriteLine(line);
		_stdin.Flush();
		string? reply = _stdout!.ReadLine();
		if (reply == null)
		{
			throw new MadEngineException(-1, "the engine closed its standard output before answering");
		}
		return MadEngineResponse.Parse(reply, "raw request");
	}

	/// <summary>`engine-info` -- the running engine's identity.  An engine older than
	/// this client answers "unknown method", which raises <see cref="MadEngineException"/>;
	/// callers treat that as an unknown identity, never as a failed open.</summary>
	public EngineInfo EngineInfo()
	{
		var result = CallOk("engine-info");
		int protocolVersion = result.TryGetProperty("protocolVersion", out var protocol)
			&& protocol.ValueKind == JsonValueKind.Number ? protocol.GetInt32() : 0;

		string? String(string name) =>
			result.TryGetProperty(name, out var value) && value.ValueKind == JsonValueKind.String
				? value.GetString() : null;

		bool? dirty = null;
		if (result.TryGetProperty("sourceDirty", out var dirtyValue))
		{
			if (dirtyValue.ValueKind == JsonValueKind.True) dirty = true;
			else if (dirtyValue.ValueKind == JsonValueKind.False) dirty = false;
		}

		var capabilities = new List<string>();
		if (result.TryGetProperty("capabilities", out var collection)
			&& collection.ValueKind == JsonValueKind.Array)
		{
			foreach (var capability in collection.EnumerateArray())
			{
				if (capability.ValueKind == JsonValueKind.String
					&& capability.GetString() is { } name)
				{
					capabilities.Add(name);
				}
			}
		}

		return new EngineInfo(protocolVersion, String("engineVersion"),
			String("engineRevision"), String("sourceCommit"),
			String("sourceCommitShort"), dirty, capabilities);
	}

	/// <summary>`open` -- opens a document and returns its handle.</summary>
	public int Open(string path, string? host = null, int? port = null, string? database = null)
	{
		var parameters = new Dictionary<string, object?> { ["path"] = path };
		if (host != null) parameters["host"] = host;
		if (port is int portValue) parameters["port"] = portValue;
		if (database != null) parameters["database"] = database;
		return CallOk("open", parameters).GetProperty("handle").GetInt32();
	}

	/// <summary>`close` -- asks a protocol-2 engine that advertises the `close`
	/// capability to release one document handle.  Callers must capability-check
	/// `engine-info` first so older engines never receive an unknown method.</summary>
	public JsonElement Close(int handle) =>
		CallOk("close", new Dictionary<string, object?> { ["handle"] = handle });

	/// <summary>`shutdown` -- asks the engine to stop, then waits for the process to exit.</summary>
	public void Shutdown() => Shutdown(DefaultShutdownTimeout);

	internal void Shutdown(TimeSpan timeout)
	{
		if (_process == null || _process.HasExited)
		{
			return;
		}

		try
		{
			Task response = Task.Run(() => CallOk("shutdown"));
			if (!BoundedWait.Wait(response, timeout))
			{
				try { _process.Kill(entireProcessTree: true); } catch { /* best effort */ }
			}
		}
		catch
		{
			/* best effort */
		}

		if (!_process.WaitForExit(5000))
		{
			try { _process.Kill(entireProcessTree: true); } catch { /* best effort */ }
		}
	}

	public void Dispose()
	{
		if (_disposed)
		{
			return;
		}
		_disposed = true;

		try { Shutdown(); } catch { /* best effort */ }

		if (_process is { HasExited: false })
		{
			try { _process.Kill(entireProcessTree: true); } catch { /* best effort */ }
		}
		_process?.Dispose();
	}

	private void EnsureRunning()
	{
		if (_process == null || _process.HasExited)
		{
			throw new MadEngineException(-1, "the engine process is not running");
		}
	}
}
