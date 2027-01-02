# Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT

# The MADFoundation subset the Linux build compiles (docs/developers/build/linux.md §9): 40 of
# the framework's 43 implementation files, plus madlib.c.
#
# The two excluded files and why:
#   MADKeyChain.m                    Security.framework SecItem*; §4 excludes it
#                                    -- the refresh path never reads the
#                                    keychain, the credential comes from an
#                                    operation dependency, and the CLI takes
#                                    --credentials
#   MADKeychainCredentialProvider.m  the Apple Keychain credential provider;
#                                    compiled by the Apple target only
#
# MADWindowsCredentialProvider.m IS in the list: its implementation is guarded
# by _WIN32, so Linux compiles an empty translation unit and the two headless
# inventories can name the same set.
#
# The umbrella MADFoundation.h stays out with MADKeyChain.h: it imports it.
#
# BDHost, MADApplication and MADURLFactory came in with the Phase C work
# (2026-10-06): BDHost's CFHost lookups are getaddrinfo/getnameinfo behind
# __APPLE__, MADApplication's AppDelegate returns nil in the headless engine,
# and MADURLFactory's UIScreen and app-group-container sites have Linux
# branches (the group path falls back to the per-user directories).  Keep the
# groups in step with docs/developers/build/linux.md §4 and this directory's README.

set(MADFOUNDATION_SOURCES
	# Foundation-only
	"${SOURCE_DIR}/MADDataType.m"
	"${SOURCE_DIR}/MADNotificationProgress.m"
	"${SOURCE_DIR}/MADProgress.m"
	"${SOURCE_DIR}/MADStringUtilities.m"
	"${SOURCE_DIR}/NSData+Comparison.m"
	"${SOURCE_DIR}/NSString+Comparison.m"
	"${SOURCE_DIR}/NSOperation+CompletionBlock.m"
	"${SOURCE_DIR}/MADOperationConditionHasResultStringResult.m"
	"${SOURCE_DIR}/MADOperationConditionTestConnectionSuccess.m"
	"${SOURCE_DIR}/BDHost.m"
	"${SOURCE_DIR}/MADApplication.m"
	"${SOURCE_DIR}/MADURLFactory.m"
	"${SOURCE_DIR}/MADFileSystemPath.m"
	"${SOURCE_DIR}/MADPrivateStorage.m"
	"${SOURCE_DIR}/MADTemporaryWorkspace.m"
	"${SOURCE_DIR}/MADWindowsSecurity.m"
	"${SOURCE_DIR}/madlib.c"

	# credential engine (all Foundation-only; no native store lives here)
	"${SOURCE_DIR}/MADSHA256.m"
	"${SOURCE_DIR}/MADStreamingSHA256.m"
	"${SOURCE_DIR}/MADEndpointDescriptor.m"
	"${SOURCE_DIR}/MADCredentialProfile.m"
	"${SOURCE_DIR}/MADCredentialBinding.m"
	"${SOURCE_DIR}/MADCredentialSecret.m"
	"${SOURCE_DIR}/MADCredentialIndex.m"
	"${SOURCE_DIR}/MADCredentialIndexStore.m"
	"${SOURCE_DIR}/MADCredentialProvider.m"
	"${SOURCE_DIR}/MADCredentialMapProvider.m"
	"${SOURCE_DIR}/MADUnavailableCredentialProvider.m"
	# Empty translation unit off Linux; the implementation is inside the
	# __linux__ + MAD_HAVE_LIBSECRET guard.
	"${SOURCE_DIR}/MADLinuxSecretServiceCredentialProvider.m"
	# Empty translation unit on Linux: the implementation is inside
	# #if defined(_WIN32).  Named here so the two headless inventories stay equal.
	"${SOURCE_DIR}/MADWindowsCredentialProvider.m"

	# need the madlog/os_log shim
	"${SOURCE_DIR}/madlog.m"
	"${SOURCE_DIR}/MADBlockObserver.m"
	"${SOURCE_DIR}/MADBlockOperation.m"
	"${SOURCE_DIR}/MADCredential.m"
	"${SOURCE_DIR}/MADDataTable.m"
	"${SOURCE_DIR}/MADDataTableVirtual.m"
	"${SOURCE_DIR}/MADExclusivityController.m"
	"${SOURCE_DIR}/MADGroupOperation.m"
	"${SOURCE_DIR}/MADOperation.m"
	"${SOURCE_DIR}/MADProgressTracker.m"
	"${SOURCE_DIR}/MADOperationBooleanAnd.m"
	"${SOURCE_DIR}/MADOperationConditionHasResultString.m"
	"${SOURCE_DIR}/MADOperationConditionMissingResultString.m"
	"${SOURCE_DIR}/MADOperationConditionResult.m"
	"${SOURCE_DIR}/MADOperationQueue.m"

	# needs the guarded CFNumber branch
	"${SOURCE_DIR}/MADDataColumn.m"
)
