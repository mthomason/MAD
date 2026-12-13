//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT

using System.IO;
using System.Runtime.CompilerServices;
using Xunit;

// The localization tests temporarily change the process-wide language; run the suite
// sequentially so no English-asserting test observes another test's language.
[assembly: CollectionBehavior(DisableTestParallelization = true)]

internal static class TestEnvironment
{
    // The engine's recovery store is durable application storage.  Point every
    // `mad serve` the suite starts at a disposable directory before the first
    // engine call, so a test run can never offer to recover (or discard) a real
    // user session and never leaves checkpoints behind.
    [ModuleInitializer]
    internal static void InitializeRecoveryDirectory()
    {
        string directory = Path.Combine(Path.GetTempPath(), "mad-wpf-tests-recovery");
        Directory.CreateDirectory(directory);
        System.Environment.SetEnvironmentVariable("MAD_RECOVERY_DIR", directory);
    }
}
