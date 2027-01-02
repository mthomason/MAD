//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT

using System.Diagnostics;
using System.IO;
using System.Runtime.InteropServices;
using System.Text;
using Microsoft.Win32.SafeHandles;

namespace Mad.Designer.Windows.Infrastructure;

/// <summary>Owns one compact sibling staging file for a WPF export or app
/// setting through a retained Windows handle.  The staging name is generated
/// independently by <see cref="MadStoragePaths.StagingSiblingPath"/> (never
/// derived from the user's destination leaf), creation is exclusive, and
/// cleanup deletes only this handle's file object: a pathname replaced by
/// another object is preserved.  Publication is a handle-based atomic rename
/// with replacement, so the destination is untouched until the staged file is
/// complete and validated.</summary>
internal sealed class MadStagingFile : IDisposable
{
    private const uint GenericRead = 0x80000000;
    private const uint GenericWrite = 0x40000000;
    private const uint DeleteAccess = 0x00010000;
    private const uint Synchronize = 0x00100000;
    private const uint FileReadAttributes = 0x00000080;
    private const uint ShareAll = 0x00000007;
    private const uint CreateNew = 1;
    private const uint OpenExisting = 3;
    private const uint FileAttributeNormal = 0x00000080;
    private const uint FileFlagOpenReparsePoint = 0x00200000;
    private const uint InvalidFileAttributes = 0xFFFFFFFF;
    private const uint FileAttributeDirectory = 0x00000010;
    private const uint FileAttributeDevice = 0x00000040;
    private const uint FileAttributeReparsePoint = 0x00000400;
    private const int FileRenameInfoClass = 3;
    private const int FileDispositionInfoClass = 4;
    private const int ErrorFileExists = 80;
    private const int ErrorPathNotFound = 3;
    private const int ErrorFileNotFound = 2;
    private const int ErrorAlreadyExists = 183;
    private const int ErrorAccessDenied = 5;

    private SafeFileHandle? _handle;
    private readonly ulong _volume;
    private readonly ulong _fileIndex;
    private bool _releasedReservation;
    private bool _finalized;

    public string Path { get; }

    private MadStagingFile(string path, SafeFileHandle handle, ulong volume, ulong fileIndex)
    {
        Path = path;
        _handle = handle;
        _volume = volume;
        _fileIndex = fileIndex;
    }

    /// <summary>Creates a new compact sibling staging file beside
    /// <paramref name="destinationPath"/> with exclusive CreateNew semantics,
    /// retrying a fresh independent name on collision.</summary>
    public static MadStagingFile CreateBeside(string destinationPath)
    {
        for (int attempt = 0; attempt < 32; attempt++)
        {
            string path = MadStoragePaths.StagingSiblingPath(destinationPath);
            IntPtr raw = CreateFileW(MadStoragePaths.NativePathForWin32(path),
                                     GenericRead | GenericWrite | DeleteAccess | Synchronize,
                                     ShareAll, IntPtr.Zero, CreateNew, FileAttributeNormal, IntPtr.Zero);
            if (raw != InvalidHandleValue)
            {
                SafeFileHandle handle = new(raw, ownsHandle: true);
                if (TryGetFileInformation(handle, out uint volume, out ulong index))
                {
                    return new MadStagingFile(path, handle, volume, index);
                }
                MarkDeleted(handle);
                handle.Dispose();
                throw new IOException($"The staging file '{path}' could not be identified.");
            }
            int error = Marshal.GetLastWin32Error();
            if (error == ErrorFileExists || error == ErrorAlreadyExists)
            {
                continue;
            }
            throw new IOException($"The staging file beside '{destinationPath}' could not be created (Windows error {error}).");
        }
        throw new IOException($"The staging file beside '{destinationPath}' could not be reserved.");
    }

    /// <summary>Opens the completed regular file produced at <paramref name="path"/>
    /// with a retained handle for ownership-safe publication or cleanup.</summary>
    public static MadStagingFile OpenProduced(string path)
    {
        IntPtr raw = CreateFileW(MadStoragePaths.NativePathForWin32(path),
                                 GenericRead | DeleteAccess | Synchronize,
                                 ShareAll, IntPtr.Zero, OpenExisting,
                                 FileAttributeNormal | FileFlagOpenReparsePoint, IntPtr.Zero);
        if (raw == InvalidHandleValue)
        {
            int error = Marshal.GetLastWin32Error();
            throw new IOException($"The staged output '{path}' could not be opened (Windows error {error}).");
        }
        SafeFileHandle handle = new(raw, ownsHandle: true);
        if (!TryGetFileInformation(handle, out uint volume, out ulong index, out uint attributes))
        {
            handle.Dispose();
            throw new IOException($"The staged output '{path}' could not be identified.");
        }
        if ((attributes & (FileAttributeDirectory | FileAttributeDevice | FileAttributeReparsePoint)) != 0)
        {
            handle.Dispose();
            throw new IOException($"The staged output '{path}' is not a regular file.");
        }
        return new MadStagingFile(path, handle, volume, index);
    }

    /// <summary>Writes UTF-8 text through the retained handle and flushes it to disk.</summary>
    public void WriteAllText(string text)
    {
        SafeFileHandle handle = _handle ?? throw new ObjectDisposedException(nameof(MadStagingFile));
        byte[] bytes = Encoding.UTF8.GetBytes(text);
        RandomAccess.SetLength(handle, 0);
        RandomAccess.Write(handle, bytes, 0);
        if (!FlushFileBuffers(handle))
        {
            int error = Marshal.GetLastWin32Error();
            throw new IOException($"The staging file '{Path}' could not be flushed (Windows error {error}).");
        }
    }

    /// <summary>Closes the reservation handle before an external writer
    /// (the engine for PDF) atomically replaces the staging pathname, while
    /// retaining the reservation's recorded file identity for safe cleanup if
    /// that writer fails before replacing it.</summary>
    public void ReleaseReservationHandleForExternalWrite()
    {
        if (_handle == null) return;
        _handle.Dispose();
        _handle = null;
        _releasedReservation = true;
    }

    /// <summary>Releases the handle without further cleanup action.</summary>
    public void ReleaseReservationHandle()
    {
        _handle?.Dispose();
        _handle = null;
        _releasedReservation = false;
        _finalized = true;
    }

    /// <summary>Atomically replaces <paramref name="destinationPath"/> with this
    /// retained file object.  On failure this object remains owned so the caller
    /// can discard it safely.</summary>
    public void PublishReplacing(string destinationPath)
    {
        SafeFileHandle handle = _handle ?? throw new ObjectDisposedException(nameof(MadStagingFile));
        if (!RenameByHandle(handle, destinationPath, replaceExisting: true, out int error))
        {
            throw new IOException($"The exported file could not replace '{destinationPath}' (Windows error {error}).");
        }
        _handle = null;
        _finalized = true;
        handle.Dispose();
    }

    /// <summary>Removes only the file object represented by the retained handle
    /// when it is still linked at <see cref="Path"/>.  An intervening replacement
    /// is preserved and reported.</summary>
    public bool TryRemoveOwned(out string? error)
    {
        error = null;
        if (_finalized) return true;
        if (_handle == null)
        {
            if (!_releasedReservation) { _finalized = true; return true; }
            _releasedReservation = false;
            _finalized = true;
            return RemoveFileIfSavedIdentityMatches(out error);
        }
        SafeFileHandle? handle = _handle;
        _handle = null;
        _finalized = true;
        try
        {
            int relation = PathRelation(handle, out int code);
            if (relation == 0)
            {
                MarkDeleted(handle);
                return true;
            }
            if (relation < 0)
            {
                error = $"The staging file '{Path}' could not be inspected and was preserved (Windows error {code}).";
                return false;
            }
            if (relation == 2)
            {
                error = $"The staging file '{Path}' was replaced and was preserved.";
                return false;
            }
            if (!MarkDeleted(handle))
            {
                error = $"The staging file '{Path}' could not be removed (Windows error {Marshal.GetLastWin32Error()}).";
                return false;
            }
            return true;
        }
        finally
        {
            handle.Dispose();
        }
    }

    private bool RemoveFileIfSavedIdentityMatches(out string? error)
    {
        error = null;
        IntPtr raw = CreateFileW(MadStoragePaths.NativePathForWin32(Path),
                                 DeleteAccess | FileReadAttributes | Synchronize,
                                 ShareAll, IntPtr.Zero, OpenExisting,
                                 FileAttributeNormal | FileFlagOpenReparsePoint, IntPtr.Zero);
        if (raw == InvalidHandleValue)
        {
            int code = Marshal.GetLastWin32Error();
            if (code == ErrorFileNotFound || code == ErrorPathNotFound) return true;
            error = $"The staging file '{Path}' could not be inspected; it was preserved (Windows error {code}).";
            return false;
        }
        using SafeFileHandle probe = new(raw, ownsHandle: true);
        if (!TryGetFileInformation(probe, out uint volume, out ulong index, out uint attributes))
        {
            error = $"The staging file '{Path}' could not be identified; it was preserved.";
            return false;
        }
        if ((attributes & (FileAttributeDirectory | FileAttributeDevice | FileAttributeReparsePoint)) != 0 ||
            volume != _volume || index != _fileIndex)
        {
            error = $"The staging file '{Path}' was replaced and was preserved.";
            return false;
        }
        if (!MarkDeleted(probe))
        {
            error = $"The staging file '{Path}' could not be removed (Windows error {Marshal.GetLastWin32Error()}).";
            return false;
        }
        return true;
    }

    public void Dispose()
    {
        if (_releasedReservation)
        {
            _releasedReservation = false;
            _finalized = true;
        }
        ReleaseReservationHandle();
    }

    private int PathRelation(SafeFileHandle handle, out int error)
    {
        error = 0;
        IntPtr raw = CreateFileW(MadStoragePaths.NativePathForWin32(Path),
                                 FileReadAttributes, ShareAll, IntPtr.Zero, OpenExisting,
                                 FileAttributeNormal | FileFlagOpenReparsePoint, IntPtr.Zero);
        if (raw == InvalidHandleValue)
        {
            error = Marshal.GetLastWin32Error();
            if (error == ErrorFileNotFound || error == ErrorPathNotFound)
            {
                return 0;
            }
            return -1;
        }
        using SafeFileHandle probe = new(raw, ownsHandle: true);
        if (!TryGetFileInformation(probe, out uint volume, out ulong index))
        {
            error = Marshal.GetLastWin32Error();
            return -1;
        }
        return volume == _volume && index == _fileIndex ? 1 : 2;
    }

    private static bool TryGetFileInformation(SafeFileHandle handle, out uint volume, out ulong index)
        => TryGetFileInformation(handle, out volume, out index, out _);

    private static bool TryGetFileInformation(SafeFileHandle handle, out uint volume, out ulong index, out uint attributes)
    {
        volume = 0;
        index = 0;
        attributes = 0;
        if (!GetFileInformationByHandle(handle, out ByHandleFileInformation info))
        {
            return false;
        }
        volume = info.VolumeSerialNumber;
        index = ((ulong)info.FileIndexHigh << 32) | info.FileIndexLow;
        attributes = info.FileAttributes;
        return true;
    }

    private static bool MarkDeleted(SafeFileHandle handle)
    {
        IntPtr buffer = Marshal.AllocHGlobal(1);
        try
        {
            Marshal.WriteByte(buffer, 0, 1);
            return SetFileInformationByHandle(handle, FileDispositionInfoClass, buffer, 1);
        }
        finally
        {
            Marshal.FreeHGlobal(buffer);
        }
    }

    private static bool RenameByHandle(SafeFileHandle handle, string destinationPath, bool replaceExisting, out int error)
    {
        error = 0;
        string native = MadStoragePaths.NativePathForWin32(destinationPath);
        int nameBytes = native.Length * 2;
        int rootOffset = IntPtr.Size;              // BOOLEAN + padding to HANDLE alignment
        int lengthOffset = rootOffset + IntPtr.Size;
        int nameOffset = lengthOffset + 4;
        int size = nameOffset + nameBytes + 10;
        IntPtr buffer = Marshal.AllocHGlobal(size);
        try
        {
            for (int i = 0; i < size; i++) Marshal.WriteByte(buffer, i, 0);
            Marshal.WriteByte(buffer, 0, replaceExisting ? (byte)1 : (byte)0);
            Marshal.WriteIntPtr(buffer, rootOffset, IntPtr.Zero);
            Marshal.WriteInt32(buffer, lengthOffset, nameBytes);
            char[] chars = native.ToCharArray();
            Marshal.Copy(chars, 0, IntPtr.Add(buffer, nameOffset), chars.Length);
            if (!SetFileInformationByHandle(handle, FileRenameInfoClass, buffer, (uint)size))
            {
                error = Marshal.GetLastWin32Error();
                return false;
            }
            return true;
        }
        finally
        {
            Marshal.FreeHGlobal(buffer);
        }
    }

    private static readonly IntPtr InvalidHandleValue = new(-1);

    [StructLayout(LayoutKind.Sequential)]
    private struct ByHandleFileInformation
    {
        public uint FileAttributes;
        public uint CreationLow;
        public uint CreationHigh;
        public uint LastAccessLow;
        public uint LastAccessHigh;
        public uint LastWriteLow;
        public uint LastWriteHigh;
        public uint VolumeSerialNumber;
        public uint FileSizeHigh;
        public uint FileSizeLow;
        public uint NumberOfLinks;
        public uint FileIndexHigh;
        public uint FileIndexLow;
    }

    [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true, ExactSpelling = true)]
    private static extern IntPtr CreateFileW(string lpFileName, uint dwDesiredAccess, uint dwShareMode,
                                             IntPtr lpSecurityAttributes, uint dwCreationDisposition,
                                             uint dwFlagsAndAttributes, IntPtr hTemplateFile);

    [DllImport("kernel32.dll", SetLastError = true, ExactSpelling = true)]
    [return: MarshalAs(UnmanagedType.Bool)]
    private static extern bool GetFileInformationByHandle(SafeFileHandle hFile,
                                                          out ByHandleFileInformation lpFileInformation);

    [DllImport("kernel32.dll", SetLastError = true, ExactSpelling = true)]
    [return: MarshalAs(UnmanagedType.Bool)]
    private static extern bool SetFileInformationByHandle(SafeFileHandle hFile, int fileInformationClass,
                                                          IntPtr lpFileInformation, uint dwBufferSize);

    [DllImport("kernel32.dll", SetLastError = true, ExactSpelling = true)]
    [return: MarshalAs(UnmanagedType.Bool)]
    private static extern bool FlushFileBuffers(SafeFileHandle hFile);
}
