//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT

namespace Mad.Designer.Windows.Models;

/// <summary>One report column, as `mad.report/1` and `describe` both spell it.  An exact
/// <c>mad.report/2</c> column also declares its <see cref="Encoding"/>.</summary>
public sealed record ReportColumn(string Key, string Name, string? Table, string? Type, string? Encoding = null);

/// <summary>One stored-schema field (the `describe` tables list).</summary>
public sealed record SchemaField(string Name, string Type, bool PrimaryKey);

/// <summary>One stored-schema table and its fields.</summary>
public sealed record SchemaTable(string Name, IReadOnlyList<SchemaField> Fields);

/// <summary>The `open` result: a document handle plus its file and driver.</summary>
public sealed record OpenResult(int Handle, string Filename, string Driver);

/// <summary>The `describe` result: the driver, the report columns, and the stored schema.</summary>
public sealed record DescribeResult(string Driver, IReadOnlyList<ReportColumn> Columns, IReadOnlyList<SchemaTable> Tables);

/// <summary>The `refresh` result: how many rows the query produced, how long it took,
/// whether the rows were published or are a session preview, and the generation token
/// that identifies the result the refresh produced.</summary>
public sealed record RefreshResult(int RowCount, double Elapsed, bool Published, string? Generation = null);

/// <summary>The `write` result: the destination path and the number of bytes written.</summary>
public sealed record WriteResult(string Path, long Bytes);

/// <summary>One durable recovery session, from the engine's `recovery-list`.
/// <see cref="Sequence"/> is the store-allocated durable checkpoint order; it is
/// not the process-local edit revision and may differ after a recovery.</summary>
public sealed record RecoverySessionInfo(
    string Session, string Name, bool Untitled, string? SourcePath, long Revision, bool Dirty,
    DateTimeOffset UpdatedAt, long Bytes, string? Checkpoint, bool Live, long Sequence = 0);

/// <summary>The `recovery-checkpoint` result.</summary>
public sealed record RecoveryCheckpointResult(
    string Session, long Revision, long Bytes, string? Checkpoint, bool Unchanged, long Sequence = 0);

/// <summary>The `recovery-adopt` result: the distinct working session the engine
/// created from the source session. <see cref="RecoveredFrom"/> is the lineage of
/// the adopted session; <see cref="SourcePath"/> is nil for untitled work.</summary>
public sealed record RecoveryAdoptResult(
    string Session, string? RecoveredFrom, string? SourcePath, string? Checkpoint,
    long Revision, long Sequence, bool Dirty);

/// <summary>The `recovery-recover` result: where the checkpoint is and what it belongs to.</summary>
public sealed record RecoveryRecoverResult(
    string Session, string Name, string? SourcePath, string Checkpoint, long Revision, long Bytes);
