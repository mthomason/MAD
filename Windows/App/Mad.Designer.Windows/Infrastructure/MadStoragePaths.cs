//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT

using System.IO;

namespace Mad.Designer.Windows.Infrastructure;

/// <summary>Single policy for the WPF app's own local artifacts.  The engine's
/// authoritative storage policy lives in MADFoundation's MADURLFactory; this
/// desktop wrapper cannot call Objective-C directly, so it keeps the app-owned
/// preferences, WebView data, preview and temporary-export conventions here and
/// uses only the standard Windows roots (.NET resolves the same per-user
/// AppData and temporary directories as the engine's Windows policy).  Keep
/// every file name this app generates in this class.</summary>
internal static class MadStoragePaths
{
    public static string TemporaryDirectory => Path.GetTempPath();

    public static string PreviewDirectory => Path.Combine(TemporaryDirectory, "mad-viewer");

    public static string NewPreviewHtmlFile()
        => Path.Combine(PreviewDirectory, $"preview-{Guid.NewGuid():N}.html");

    public static string NewTemporaryExportPath(string extension)
        => Path.Combine(TemporaryDirectory, $"mad-export-{Guid.NewGuid():N}.{extension}");

    /// <summary>A compact staging sibling whose own component length is fixed
    /// and independent of the destination filename, so a valid 220/230/240-
    /// character destination component never produces an over-limit staging
    /// component.  The file is created exclusively by <see cref="MadStagingFile"/>.</summary>
    public static string StagingSiblingPath(string destinationPath)
    {
        string directory = Path.GetDirectoryName(destinationPath) ?? "";
        if (directory.Length == 0) directory = ".";
        string name = $".mad-wpf-{Environment.ProcessId}-{Guid.NewGuid():N}.part";
        return Path.Combine(directory, name);
    }

    /// <summary>Win32 extended-length spelling for P/Invoke calls made by this
    /// app's staging helper; ordinary short paths keep their normal spelling.
    /// The engine's MADFileSystemPath owns the same policy for the headless
    /// engine; this desktop app cannot call Objective-C.</summary>
    internal static string NativePathForWin32(string path)
    {
        string full = Path.GetFullPath(path);
        if (full.StartsWith(@"\\?\", StringComparison.Ordinal)) return full;
        if (full.StartsWith(@"\\.\", StringComparison.Ordinal)) return full;
        if (full.StartsWith(@"\\", StringComparison.Ordinal))
            return full.Length >= 248 ? @"\\?\UNC\" + full.Substring(2) : full;
        return full.Length >= 248 ? @"\\?\" + full : full;
    }

    public static string PreferencesFile()
        => Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.ApplicationData), "MAD", "preferences.json");

    public static string RecentFilesFile()
        => Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.ApplicationData), "MAD", "recent.json");

    public static string WebViewDataDirectory()
        => Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "MADDesigner", "WebView2");
}
