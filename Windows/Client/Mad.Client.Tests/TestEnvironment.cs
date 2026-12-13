//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT

using System.IO;
using System.Runtime.CompilerServices;

internal static class TestEnvironment
{
    // `mad serve` opens a durable recovery session per document.  Point every
    // server this suite starts at a disposable directory so the tests never
    // list, recover, discard or leave behind a real user's sessions.
    [ModuleInitializer]
    internal static void InitializeRecoveryDirectory()
    {
        string directory = Path.Combine(Path.GetTempPath(), "mad-client-tests-recovery");
        Directory.CreateDirectory(directory);
        System.Environment.SetEnvironmentVariable("MAD_RECOVERY_DIR", directory);
    }
}
