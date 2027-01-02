//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT

using System.IO;
using System.Text.Json;

namespace Mad.Designer.Windows.Infrastructure;

/// <summary>The client-side preferences persisted at <c>%APPDATA%\MAD\preferences.json</c>.
/// Automatic saving to the original document is opt-in and defaults off, matching the
/// macOS preference; recovery is independent of it and stays on.</summary>
public sealed class AppPreferences
{
    private readonly string _path;

    public AppPreferences(string? filePath = null)
    {
        _path = filePath ?? MadStoragePaths.PreferencesFile();
    }

    public bool AutomaticSave => Load().AutomaticSave;

    public void SetAutomaticSave(bool enabled)
    {
        Settings settings = Load();
        settings.AutomaticSave = enabled;
        Save(settings);
    }

    private Settings Load()
    {
        try
        {
            if (!File.Exists(_path)) return new Settings();
            return JsonSerializer.Deserialize<Settings>(File.ReadAllText(_path)) ?? new Settings();
        }
        catch (Exception exception) when (exception is IOException or UnauthorizedAccessException
            or JsonException or ArgumentException or NotSupportedException)
        {
            // A preference file that cannot be read falls back to the safe default:
            // automatic saving stays off.
            return new Settings();
        }
    }

    private void Save(Settings settings)
    {
        MadStagingFile? staged = null;
        try
        {
            Directory.CreateDirectory(Path.GetDirectoryName(_path)!);
            staged = MadStagingFile.CreateBeside(_path);
            staged.WriteAllText(JsonSerializer.Serialize(settings));
            staged.PublishReplacing(_path);
            staged.Dispose();
            staged = null;
        }
        catch (Exception exception) when (exception is IOException or UnauthorizedAccessException
            or ArgumentException or NotSupportedException or System.Security.SecurityException)
        {
            // A read-only profile must not terminate the app; the preference simply
            // does not persist and the next launch restarts with auto-save off.
        }
        finally
        {
            if (staged != null)
            {
                try
                {
                    if (!staged.TryRemoveOwned(out string? cleanupError) && cleanupError != null)
                    {
                        System.Diagnostics.Trace.WriteLine(cleanupError);
                    }
                }
                finally
                {
                    staged.Dispose();
                }
            }
        }
    }

    private sealed class Settings
    {
        public bool AutomaticSave { get; set; }
    }
}
