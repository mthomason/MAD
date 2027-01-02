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

    public static string StagingSiblingPath(string destinationPath)
        => $"{destinationPath}.{Guid.NewGuid():N}.part";

    public static string PreferencesFile()
        => Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.ApplicationData), "MAD", "preferences.json");

    public static string RecentFilesFile()
        => Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.ApplicationData), "MAD", "recent.json");

    public static string WebViewDataDirectory()
        => Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "MADDesigner", "WebView2");
}
