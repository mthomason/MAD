# Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT

# The MADFoundation subset the Windows build compiles (docs/developers/build/windows.md
# §4): the Linux list (37 of the framework's 40 implementation files plus
# madlib.c), unchanged.
#
# Excluded, and why (the same exclusions the Linux build makes):
#   MADKeyChain.m                    Security.framework SecItem*; the refresh
#                                    path never reads the keychain, the
#                                    credential comes from an operation
#                                    dependency, and the CLI takes --credentials
#                                    (excluded on Linux too)
#   MADKeychainCredentialProvider.m  the Apple Keychain credential provider;
#                                    Apple target only
#   MADWindowsCredentialProvider.m   Win32 CredReadW/CredWriteW; it needs
#                                    advapi32 and is wired into this build when
#                                    the CLI takes a native user store.  It is
#                                    excluded here so both headless lists name
#                                    the same set.
#
# BDHost.m is back in: its reverse-DNS lookups now carry a Winsock2 branch
# behind #if defined(_WIN32) (getaddrinfo/getnameinfo, WSAStartup once), so it
# compiles and links here.  It is imported by MADTdsClient
# (MADDatabaseSQLServer.m calls +addressForHostname:), even though nothing in
# MADFoundation itself calls it; BDHostTests is registered in build.ps1.
#
# The umbrella MADFoundation.h stays out with MADKeyChain: it imports
# MADKeyChain.h.
#
# Keep the groups in step with Linux/cmake/MADFoundationSources.cmake and this
# directory's README.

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
	"${SOURCE_DIR}/madlib.c"

	# credential engine (all Foundation-only; no native store lives here)
	"${SOURCE_DIR}/MADSHA256.m"
	"${SOURCE_DIR}/MADEndpointDescriptor.m"
	"${SOURCE_DIR}/MADCredentialProfile.m"
	"${SOURCE_DIR}/MADCredentialBinding.m"
	"${SOURCE_DIR}/MADCredentialSecret.m"
	"${SOURCE_DIR}/MADCredentialIndex.m"
	"${SOURCE_DIR}/MADCredentialIndexStore.m"
	"${SOURCE_DIR}/MADCredentialProvider.m"
	"${SOURCE_DIR}/MADCredentialMapProvider.m"
	"${SOURCE_DIR}/MADUnavailableCredentialProvider.m"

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
	"${SOURCE_DIR}/MADOperationBooleanAnd.m"
	"${SOURCE_DIR}/MADOperationConditionHasResultString.m"
	"${SOURCE_DIR}/MADOperationConditionMissingResultString.m"
	"${SOURCE_DIR}/MADOperationConditionResult.m"
	"${SOURCE_DIR}/MADOperationQueue.m"

	# needs the guarded CFNumber branch
	"${SOURCE_DIR}/MADDataColumn.m"
)
