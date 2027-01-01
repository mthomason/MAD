# Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT

#
#  Linux/CMakeLists.txt -- the Phase B Linux build (docs/developers/build/linux.md §9).
#
#  Compiles the MADFoundation subset against GNUstep and builds the Linux
#  tests.  The flags come from gnustep-config inside the toolchain image; a
#  symlinked include shim makes the framework's <MADFoundation/...>
#  self-imports resolve without touching the sources.
#
#  The per-framework pattern -- library, groups, tests -- lives in
#  cmake/MADLinuxFramework.cmake; Linux/AGENTS.md writes down how to add the
#  next framework.
#
#  Driven by Linux/build.sh; not meant to be configured on macOS, where the
#  frameworks build with Xcode.
#

cmake_minimum_required(VERSION 3.24)	# for $<LINK_LIBRARY:WHOLE_ARCHIVE,...>

# OBJC is enabled below, once CMAKE_OBJC_FLAGS carries the GNUstep runtime
# flags, so CMake's compiler probe does not test the GCC-runtime default path.
project(MADFoundationLinux LANGUAGES C)

# Opt-in build for deterministic fault-injection tests only.  Production,
# Debug and Release builds keep this OFF: the CLI signal hooks and formatter
# cache fault seams are not compiled or exposed.
option(MAD_TEST_HOOKS "Compile test-only fault injection hooks (never for production images)" OFF)

set(CMAKE_C_STANDARD 17)	# mirrors the Xcode GCC_C_LANGUAGE_STANDARD = gnu17

set(REPO_ROOT "${CMAKE_CURRENT_SOURCE_DIR}/..")

find_program(GNUSTEP_CONFIG gnustep-config REQUIRED)

execute_process(COMMAND "${GNUSTEP_CONFIG}" --objc-flags
	OUTPUT_VARIABLE _gnustep_flags RESULT_VARIABLE _rc OUTPUT_STRIP_TRAILING_WHITESPACE)
if (NOT _rc EQUAL 0)
	message(FATAL_ERROR "gnustep-config --objc-flags failed; is GNUstep installed?")
endif()
execute_process(COMMAND "${GNUSTEP_CONFIG}" --base-libs
	OUTPUT_VARIABLE _gnustep_libs RESULT_VARIABLE _rc OUTPUT_STRIP_TRAILING_WHITESPACE)
if (NOT _rc EQUAL 0)
	message(FATAL_ERROR "gnustep-config --base-libs failed; is GNUstep installed?")
endif()
execute_process(COMMAND "${GNUSTEP_CONFIG}" --variable=GNUSTEP_MAKEFILES
	OUTPUT_VARIABLE GNUSTEP_MAKEFILES OUTPUT_STRIP_TRAILING_WHITESPACE)

separate_arguments(GNUSTEP_OBJC_FLAGS UNIX_COMMAND "${_gnustep_flags}")
separate_arguments(GNUSTEP_BASE_LIBS UNIX_COMMAND "${_gnustep_libs}")
list(REMOVE_ITEM GNUSTEP_OBJC_FLAGS -fobjc-arc)	# per-target: library ARC, tests MRC
if (NOT "${GNUSTEP_OBJC_FLAGS}" MATCHES "fobjc-runtime")
	message(FATAL_ERROR "gnustep-config gave no -fobjc-runtime -- wrong library combo? ${_gnustep_flags}")
endif()

# CMAKE_<LANG>_FLAGS is split on whitespace, not on CMake's list separator:
# a semicolon-joined list would reach the compiler probe as one argument.
string(REPLACE ";" " " _gnustep_objc_flags "${GNUSTEP_OBJC_FLAGS}")
set(CMAKE_OBJC_FLAGS "${_gnustep_objc_flags}")
# MADDataStructures is Objective-C++ wherever the Xcode target's files are
# .mm; the same GNUstep flags apply, with the C++ dialect Xcode sets.
set(CMAKE_OBJCXX_FLAGS "${_gnustep_objc_flags} -std=gnu++20")
# The compiler probe links a trivial Objective-C program, so libobjc2 has to
# be on that link line; the executable linker flags are the hook that reaches
# it.  The -L is required because ld.lld does not search /usr/local/lib by
# default the way gnustep-config's -L does for real targets.
#
# -lgnustep-base goes first on purpose: libobjc2 exports a weak
# objc_enumerationMutation() that prints and abort()s, and GNUstep Base
# exports the real one (it raises NSGenericException, as Apple does).  The
# dynamic linker binds the first library on the line that defines the symbol,
# so putting Base before libobjc2 here is what keeps a mutation during fast
# enumeration catchable, the way the MADDataStructures tests expect.
set(CMAKE_EXE_LINKER_FLAGS "${CMAKE_EXE_LINKER_FLAGS} -L/usr/local/lib -lgnustep-base -lobjc")
enable_language(OBJC)
enable_language(OBJCXX)

# The framework's headers import what they use, so the prelude now carries a
# single thing: NSOperation's missing `name` property (Compat/MADCompat.h),
# force-included ahead of every Objective-C translation unit (one -include:
# CMake drops duplicate flags).  Two more flags:
#   __unused is Darwin's <sys/cdefs.h> spelling the framework uses by
#   convention; glibc does not define it.
#   -Wno-format-security: the MADLog shim boxes the call site's C string
#   literal with @(fmt), which the check cannot see through; every call site
#   passes a literal.
set(MAD_OBJC_PRELUDE
	"$<$<COMPILE_LANGUAGE:OBJC,OBJCXX>:-include>"
	"$<$<COMPILE_LANGUAGE:OBJC,OBJCXX>:MADCompat.h>"
	"-D__unused=__attribute__((unused))"
	"-Wno-format-security"
	"-Wno-unused-command-line-argument")

# GNUstep compatibility shims live in the shared GNUstepCompat tree: Common/
# compiled by both headless builds, Linux/ and Windows/ small overlays.  One
# inventory (GNUstepCompat/sources.txt) feeds this build and Windows
# build.ps1; scripts/dev/check_gnustep_compat.py checks omissions, duplicate
# registrations and platform drift.  Apple targets never compile it.
set(GNUSTEPCOMPAT_DIR "${REPO_ROOT}/GNUstepCompat")
set(MAD_COMPAT_DIR "${GNUSTEPCOMPAT_DIR}/Linux")
set(MAD_COMPAT_COMMON_DIR "${GNUSTEPCOMPAT_DIR}/Common")
set(MAD_COMPAT_INCLUDE_DIRS "${MAD_COMPAT_DIR}" "${MAD_COMPAT_COMMON_DIR}")
set(MAD_COMPAT_SOURCES "")
set(_compat_section "")
set(_compat_seen "")
file(STRINGS "${GNUSTEPCOMPAT_DIR}/sources.txt" _compat_inventory)
foreach(_line IN LISTS _compat_inventory)
	string(STRIP "${_line}" _line)
	if("${_line}" STREQUAL "" OR "${_line}" MATCHES "^#")
		continue()
	elseif("${_line}" STREQUAL "[common]" OR "${_line}" STREQUAL "[linux]" OR "${_line}" STREQUAL "[windows]")
		set(_compat_section "${_line}")
	else()
		if(NOT "${_compat_section}" STREQUAL "[common]" AND NOT "${_compat_section}" STREQUAL "[linux]")
			continue()
		endif()
		if(NOT "${_line}" MATCHES "\\.m$")
			message(FATAL_ERROR "GNUstepCompat/sources.txt: unexpected entry '${_line}'")
		endif()
		set(_compat_file "${GNUSTEPCOMPAT_DIR}/${_line}")
		if(NOT EXISTS "${_compat_file}")
			message(FATAL_ERROR "GNUstepCompat/sources.txt names a missing source: ${_line}")
		endif()
		list(FIND _compat_seen "${_line}" _compat_duplicate)
		if(NOT _compat_duplicate EQUAL -1)
			message(FATAL_ERROR "GNUstepCompat/sources.txt lists '${_line}' more than once")
		endif()
		list(APPEND _compat_seen "${_line}")
		list(APPEND MAD_COMPAT_SOURCES "${_compat_file}")
	endif()
endforeach()
if(NOT MAD_COMPAT_SOURCES)
	message(FATAL_ERROR "GNUstepCompat/sources.txt produced no Linux sources")
endif()

# The framework imports itself as <MADFoundation/Foo.h> in 100+ places; a
# symlinked directory named MADFoundation on the include path satisfies that
# without a source edit.  mad_make_include_shim adds one per framework.
set(SHIM_DIR "${CMAKE_BINARY_DIR}/shim")
file(MAKE_DIRECTORY "${SHIM_DIR}")
set(MAD_TEST_TEMP_ROOT "${CMAKE_BINARY_DIR}/Testing/mad-temp")
file(MAKE_DIRECTORY "${MAD_TEST_TEMP_ROOT}")
file(CHMOD "${MAD_TEST_TEMP_ROOT}" PERMISSIONS OWNER_READ OWNER_WRITE OWNER_EXECUTE)

# The C libraries the frameworks link are built by Linux/lib/libraries.sh
# into /usr/local, the image's prefix (docs/developers/build/linux.md §7).
set(SQLITE3_INCLUDE_DIR "/usr/local/include")
find_library(SQLITE3_LIBRARY sqlite3 REQUIRED)
set(FREETDS_INCLUDE_DIR "/usr/local/include")
find_library(FREETDS_LIBRARY sybdb REQUIRED)
find_library(OPENSSL_SSL_LIBRARY ssl REQUIRED)
find_library(OPENSSL_CRYPTO_LIBRARY crypto REQUIRED)
find_library(MYSQL_LIBRARY mariadbclient REQUIRED)
set(POSTGRES_INCLUDE_DIR "/usr/local/include")
find_library(PQ_LIBRARY pq REQUIRED)
find_library(PGCOMMON_LIBRARY pgcommon REQUIRED)
find_library(PGPORT_LIBRARY pgport REQUIRED)
find_library(ARCHIVE_LIBRARY archive REQUIRED)
find_library(ZLIB_LIBRARY z REQUIRED)
find_library(BZIP2_LIBRARY bz2 REQUIRED)
# The barcode stack (Linux/lib/libraries.sh): zint's backend and the libpng it
# encodes through, both static into /usr/local.
find_library(ZINT_LIBRARY zint REQUIRED)
find_library(PNG_LIBRARY png REQUIRED)
# The PDF stack (Linux/lib/libraries.sh): cairo's PDF surface, the pixman raster
# core it is built on, and FreeType, which cairo shapes the bundled Liberation
# glyphs through (MADReportExporterPDFCairo).
find_library(CAIRO_LIBRARY cairo REQUIRED)
find_library(FREETYPE_LIBRARY freetype REQUIRED)
find_library(PIXMAN_LIBRARY pixman-1 REQUIRED)
# cairo installs its public headers under include/cairo and FreeType under
# include/freetype2; neither is on the compiler's default search path.
find_path(CAIRO_INCLUDE_DIR cairo-pdf.h HINTS /usr/local/include/cairo /usr/include/cairo REQUIRED)
find_path(FREETYPE_INCLUDE_DIR ft2build.h HINTS /usr/local/include/freetype2 /usr/include/freetype2 REQUIRED)

enable_testing()

set(TESTING_INCLUDE "${GNUSTEP_MAKEFILES}/TestFramework")
if (NOT EXISTS "${TESTING_INCLUDE}/Testing.h")
	message(FATAL_ERROR "Testing.h not found under ${TESTING_INCLUDE}")
endif()

include(cmake/MADLinuxFramework.cmake)

# The compat shims are one archive of their own.  Every framework archive used to
# embed them, which made whole-archiving two archives a duplicate-symbol error --
# and whole-archiving is the only way a category reached by message send survives
# the static link (Apple's -ObjC).  Now the shims are linked once, whole-archive,
# by each executable, and the framework archives are pure: a category in a driver
# can be whole-archived like any other code.  (Found by the CLI: mad refresh over
# MySQL aborted because .objc_category_MADMySQLFetchDataTable was never linked in.)
add_library(madcompat STATIC ${MAD_COMPAT_SOURCES})
target_include_directories(madcompat PUBLIC "${SHIM_DIR}" ${MAD_COMPAT_INCLUDE_DIRS})
target_compile_options(madcompat PRIVATE
	-Wall
	$<$<COMPILE_LANGUAGE:OBJC,OBJCXX>:-fobjc-arc>
	${MAD_OBJC_PRELUDE})
target_link_libraries(madcompat PUBLIC ${GNUSTEP_BASE_LIBS} -ldispatch)

set(SOURCE_DIR "${REPO_ROOT}/MADFoundation/Source")
include(cmake/MADFoundationSources.cmake)
mad_make_include_shim(MADFoundation "${SOURCE_DIR}")
mad_add_framework(madfoundation MADFOUNDATION_SOURCES
	madlogTests
	MADGNUstepCompatTests
	MADTemporaryWorkspaceTests
	MADProgressTests
	MADStringUtilitiesTests
	NSDataComparisonTests
	NSStringComparisonTests
	MADDataTypeTests
	MADBlockOperationTests
	MADGroupOperationTests
	MADOperationQueueTests
	MADNotificationProgressTests
	MADExclusivityControllerTests
	MADOperationTests
	MADOperationConditionTests
	MADOperationConditionResultTests
	MADDataColumnTests
	MADCredentialTests
	MADStreamingSHA256Tests
	BDHostTests
	MADApplicationTests
	MADBlockObserverTests
	MADDataTableBaseTests
	MADDataTableVirtualTests
	MADOperationBooleanAndTests
	MADURLFactoryTests
	NSOperationAdvancedTests
	madlibTests
)

set(SOURCE_DIR "${REPO_ROOT}/MADDataStructures/Source")
include(cmake/MADDataStructuresSources.cmake)
mad_make_include_shim(MADDataStructures "${SOURCE_DIR}")
# MADVectorBool.mm says so itself: it is manual-retain-release, as the Xcode
# target's per-file -fno-objc-arc flag has it.
set_source_files_properties("${SOURCE_DIR}/MADVectorBool.mm"
	PROPERTIES COMPILE_OPTIONS "-fno-objc-arc")
mad_add_framework(maddatastructures MADDATASTRUCTURES_SOURCES
	MADDataStructuresTests
	MADMapStringsTests
	MADVectorBoolTests
	MTGraphTests
	MTLinkedListTests
	MTQueueTests
	MTStackTests
)

set(SOURCE_DIR "${REPO_ROOT}/MADFileManager/Source")
include(cmake/MADFileManagerSources.cmake)
mad_make_include_shim(MADFileManager "${SOURCE_DIR}")
mad_add_framework(madfilemanager MADFILEMANAGER_SOURCES
	MADAppStorageOptionTests
	MADDirectoryMonitorTests
	MADFileInfoTests
	MADFileUtilitiesTests
	MADLocalFileCoordinatorTests
	MADMetaDataTests
	MADStorageStateTests
)
# The Linux desktop credential adapter is optional at build time: when
# libsecret is installed, the provider is compiled and advertised; a base CLI
# without it keeps service maps, one-use input and SQLite fully functional.
# -DMAD_WITH_LIBSECRET=OFF builds that headless shape explicitly even when
# libsecret-1 is installed.
option(MAD_WITH_LIBSECRET "Build the Linux Secret Service credential provider with libsecret-1 when available" ON)
if (MAD_WITH_LIBSECRET)
	find_package(PkgConfig QUIET)
	if (PkgConfig_FOUND)
		pkg_check_modules(LIBSECRET IMPORTED_TARGET libsecret-1)
	endif()
	if (LIBSECRET_FOUND)
		add_compile_definitions(MAD_HAVE_LIBSECRET)
		target_link_libraries(madfoundation PUBLIC PkgConfig::LIBSECRET)
	else()
		message(STATUS "libsecret-1 not found: building without the Linux Secret Service credential provider")
	endif()
else()
	message(STATUS "MAD_WITH_LIBSECRET=OFF: building without the Linux Secret Service credential provider")
endif()

# MADStreamingSHA256 uses the OpenSSL EVP SHA-256 implementation the image
# already builds (Linux/lib/libraries.sh; static into /usr/local) and the
# drivers already link; no new third-party dependency is introduced.  The
# compile definition is private to the framework; other builds without it use
# the portable MADSHA256 backend.
target_compile_definitions(madfoundation PRIVATE MAD_HAVE_OPENSSL_EVP=1)
target_link_libraries(madfoundation PUBLIC ${OPENSSL_CRYPTO_LIBRARY})

# MADFileManager sits on MADFoundation (MADURLFactory, madlog), as it does on
# Apple; the framework's tests reach MADFoundation's objects through this link.
target_link_libraries(madfilemanager PUBLIC madfoundation)

set(SOURCE_DIR "${REPO_ROOT}/MADCocoaExtensions/Source")
include(cmake/MADCocoaExtensionsSources.cmake)
mad_make_include_shim(MADCocoaExtensions "${SOURCE_DIR}")
mad_add_framework(madcocoaextensions MADCOCOAEXTENSIONS_SOURCES
	MADBorderStyleTests
	MADDirectionTests
	MADGeometryExtrasTests
	MADMarginTests
	MADMathAlgebraTests
	MADPaddingTests
	MADTextStyleTests
	MTMathTests
	NSNumberFormatterExtensionsTests
)
target_link_libraries(madcocoaextensions PUBLIC madfoundation)

set(SOURCE_DIR "${REPO_ROOT}/MADAPI/Source")
include(cmake/MADAPISources.cmake)
mad_make_include_shim(MADAPI "${SOURCE_DIR}")
mad_add_framework(madapi MADAPI_SOURCES
	MADAPIEnumsAndConstantsTests
	MADDatabaseDriverRegistryTests
	MADDatabaseConnectionTests
	MADDatabaseDataBindingTests
	MADDatabaseFieldTests
	MADDatabaseTableTests
	MADDatabaseTests
	MADErrorContainerTests
	MADNotificationDidReadRowsTests
	MADQueryTests
)
target_link_libraries(madapi PUBLIC madfoundation madcocoaextensions)

set(SOURCE_DIR "${REPO_ROOT}/MADSqlite3/Source")
include(cmake/MADSqlite3Sources.cmake)
mad_make_include_shim(MADSqlite3 "${SOURCE_DIR}")
# The framework imports the SQLite header as <MADSqlite3/sqlite3.h> -- the
# Xcode target keeps the Compressor-built header Public under that name.  The
# libraries layer installs the amalgamation header in the image, so a second
# shim directory exposes it under the same path.
file(MAKE_DIRECTORY "${CMAKE_BINARY_DIR}/sqlite3-shim/MADSqlite3")
file(CREATE_LINK "${SQLITE3_INCLUDE_DIR}/sqlite3.h"
	"${CMAKE_BINARY_DIR}/sqlite3-shim/MADSqlite3/sqlite3.h" SYMBOLIC)
mad_add_framework(madsqlite3 MADSQLITE3_SOURCES
	MADDatabaseSqlite3BindingTests
	MADDatabaseSqlite3DatabaseTests
	MADDatabaseSqlite3ResultValueTests
	MADDatabaseSqlite3Tests
	MADDataTableFastBenchmarkTests
	MADDataTableFastSelectTests
)
target_include_directories(madsqlite3 PUBLIC "${CMAKE_BINARY_DIR}/sqlite3-shim")
target_link_libraries(madsqlite3 PUBLIC madfoundation madapi maddatastructures ${SQLITE3_LIBRARY})

set(SOURCE_DIR "${REPO_ROOT}/MADTds/MADTds")
include(cmake/MADTdsSources.cmake)
mad_make_include_shim(MADTds "${SOURCE_DIR}")
# The framework exposes freetds' sybdb.h as <MADTds/sybdb.h>; the libraries
# layer installs it, and a second shim directory puts it under that name.
file(MAKE_DIRECTORY "${CMAKE_BINARY_DIR}/sybdb-shim/MADTds")
file(CREATE_LINK "${FREETDS_INCLUDE_DIR}/sybdb.h"
	"${CMAKE_BINARY_DIR}/sybdb-shim/MADTds/sybdb.h" SYMBOLIC)
file(CREATE_LINK "${FREETDS_INCLUDE_DIR}/tds_sysdep_public.h"
	"${CMAKE_BINARY_DIR}/sybdb-shim/MADTds/tds_sysdep_public.h" SYMBOLIC)
mad_add_framework(madtds MADTDS_SOURCES
)
target_include_directories(madtds PUBLIC "${CMAKE_BINARY_DIR}/sybdb-shim")
target_link_libraries(madtds PUBLIC madfoundation
	${FREETDS_LIBRARY} ${OPENSSL_SSL_LIBRARY} ${OPENSSL_CRYPTO_LIBRARY})

set(SOURCE_DIR "${REPO_ROOT}/MADTdsClient/Source")
include(cmake/MADTdsClientSources.cmake)
mad_make_include_shim(MADTdsClient "${SOURCE_DIR}")
# The umbrella header sits one level above Source/ in this framework, so a
# second shim directory carries it under the <MADTdsClient/...> name.
file(MAKE_DIRECTORY "${CMAKE_BINARY_DIR}/umbrella-shim/MADTdsClient")
file(CREATE_LINK "${REPO_ROOT}/MADTdsClient/MADTdsClient.h"
	"${CMAKE_BINARY_DIR}/umbrella-shim/MADTdsClient/MADTdsClient.h" SYMBOLIC)
mad_add_framework(madtdsclient MADTDSCLIENT_SOURCES
	MADTdsClientTests
	MADTdsClientLiveTests
)

set(SOURCE_DIR "${REPO_ROOT}/MADMySQL/Source")
include(cmake/MADMySQLSources.cmake)
mad_make_include_shim(MADMySQL "${SOURCE_DIR}")
mad_add_framework(madmysql MADMYSQL_SOURCES
	MADMySQLLiveTests
	MADMySQLTests
	MADMySQLDeleteTests
	MADMySQLExceptionTests
	MADMySQLFetchFieldTests
	MADMySQLInsertTests
	MADMySQLSupportTypesTests
	MADMySQLTruncateTests
	MADMySQLUpdateTests
)
target_link_libraries(madmysql PUBLIC madfoundation madapi ${MYSQL_LIBRARY} ${ZLIB_LIBRARY} ${OPENSSL_SSL_LIBRARY} ${OPENSSL_CRYPTO_LIBRARY})

set(SOURCE_DIR "${REPO_ROOT}/MADPostgres/Source")
include(cmake/MADPostgresSources.cmake)
mad_make_include_shim(MADPostgres "${SOURCE_DIR}")
# The framework imports libpq's headers as <MADPostgres/libpq-fe.h>; the
# libraries layer installs them under /usr/local/include, so a second shim
# directory exposes them under that name.
file(MAKE_DIRECTORY "${CMAKE_BINARY_DIR}/libpq-shim/MADPostgres")
file(CREATE_LINK "${POSTGRES_INCLUDE_DIR}/libpq-fe.h"
	"${CMAKE_BINARY_DIR}/libpq-shim/MADPostgres/libpq-fe.h" SYMBOLIC)
file(CREATE_LINK "${POSTGRES_INCLUDE_DIR}/postgres_ext.h"
	"${CMAKE_BINARY_DIR}/libpq-shim/MADPostgres/postgres_ext.h" SYMBOLIC)
file(CREATE_LINK "${POSTGRES_INCLUDE_DIR}/pg_config_ext.h"
	"${CMAKE_BINARY_DIR}/libpq-shim/MADPostgres/pg_config_ext.h" SYMBOLIC)
file(CREATE_LINK "${POSTGRES_INCLUDE_DIR}/pg_type_d.h"
	"${CMAKE_BINARY_DIR}/libpq-shim/MADPostgres/pg_type_d.h" SYMBOLIC)
mad_add_framework(madpostgres MADPOSTGRES_SOURCES
	MADPostgresLiveTests
	MADPostgresTests
)
target_include_directories(madpostgres PUBLIC "${CMAKE_BINARY_DIR}/libpq-shim")
target_link_libraries(madpostgres PUBLIC madfoundation madapi
	${PQ_LIBRARY} ${PGCOMMON_LIBRARY} ${PGPORT_LIBRARY} ${OPENSSL_SSL_LIBRARY} ${OPENSSL_CRYPTO_LIBRARY})

set(SOURCE_DIR "${REPO_ROOT}/MADBarcodes/MADBarcodes/MADBarcodes")
include(cmake/MADBarcodesSources.cmake)
# The framework's headers import it as <MADBarcodes/Foo.h>, and it exposes the
# two C libraries' headers it builds on as <MADBarcodes/zint.h> and
# <MADBarcodes/png.h> (the Xcode target keeps all four Public).  The shim is a
# directory of symlinks, like MAD's, rather than one symlink to the source.
file(MAKE_DIRECTORY "${SHIM_DIR}/MADBarcodes")
file(GLOB _barcode_headers "${SOURCE_DIR}/*.h")
foreach (_barcode_header IN LISTS _barcode_headers)
	get_filename_component(_barcode_header_name "${_barcode_header}" NAME)
	if (NOT EXISTS "${SHIM_DIR}/MADBarcodes/${_barcode_header_name}")
		file(CREATE_LINK "${_barcode_header}" "${SHIM_DIR}/MADBarcodes/${_barcode_header_name}" SYMBOLIC)
	endif()
endforeach()
foreach (_barcode_library_header IN ITEMS "zint.h" "png.h" "pngconf.h" "pnglibconf.h")
	if (NOT EXISTS "${SHIM_DIR}/MADBarcodes/${_barcode_library_header}")
		file(CREATE_LINK "/usr/local/include/${_barcode_library_header}"
			"${SHIM_DIR}/MADBarcodes/${_barcode_library_header}" SYMBOLIC)
	endif()
endforeach()
# The umbrella lives one level above the source directory (the Xcode target
# keeps it Public at the framework's root).
if (NOT EXISTS "${SHIM_DIR}/MADBarcodes/MADBarcodes.h")
	file(CREATE_LINK "${REPO_ROOT}/MADBarcodes/MADBarcodes/MADBarcodes.h"
		"${SHIM_DIR}/MADBarcodes/MADBarcodes.h" SYMBOLIC)
endif()
mad_add_framework(madbarcodes MADBARCODES_SOURCES
	MADBarcodesTests
)
# zint_* and png_* are reached from the framework's own code, and transitively
# from MAD, so PUBLIC.
target_link_libraries(madbarcodes PUBLIC ${ZINT_LIBRARY} ${PNG_LIBRARY} ${ZLIB_LIBRARY})

set(SOURCE_DIR "${REPO_ROOT}/MAD/Source")
include(cmake/MADSources.cmake)
# MAD exposes its headers flattened as <MAD/Foo.h> -- the Xcode target copies
# them into one framework header dir -- so the shim is a directory of symlinks,
# not the single symlink the other frameworks use.
file(MAKE_DIRECTORY "${SHIM_DIR}/MAD")
file(GLOB _mad_headers "${SOURCE_DIR}/*.h" "${SOURCE_DIR}/model/*.h"
	"${SOURCE_DIR}/rptq/*.h" "${SOURCE_DIR}/rptq/autogen/*.h" "${SOURCE_DIR}/rptq/store/*.h"
	"${SOURCE_DIR}/sql/*.h" "${SOURCE_DIR}/paper/*.h" "${SOURCE_DIR}/MADQL/*.h")
if (NOT MAD_TEST_HOOKS)
	# Internal receipt-v3 writer headers are compiled and exposed only by the
	# explicit test-hooks build.
	list(FILTER _mad_headers EXCLUDE REGEX "/MADReceiptV3Writer(Internal)?[.]h$")
	# Reconfiguring the same build directory from MAD_TEST_HOOKS=ON to OFF must
	# not leave the test-only header symlinks, compiled writer objects or
	# harness executable behind.
	foreach (_writer_header IN ITEMS "MADReceiptV3Writer.h" "MADReceiptV3WriterInternal.h")
		file(REMOVE "${SHIM_DIR}/MAD/${_writer_header}")
	endforeach()
	file(REMOVE "${CMAKE_BINARY_DIR}/mad-verified-delivery-harness")
	file(REMOVE_RECURSE "${CMAKE_BINARY_DIR}/CMakeFiles/mad-verified-delivery-harness.dir")
	file(GLOB_RECURSE _stale_writer_objects
		"${CMAKE_BINARY_DIR}/CMakeFiles/mad.dir/*MADReceiptV3Writer.m.o*")
	if (_stale_writer_objects)
		file(REMOVE ${_stale_writer_objects})
	endif()
endif()
foreach (_mad_header IN LISTS _mad_headers)
	get_filename_component(_mad_header_name "${_mad_header}" NAME)
	file(CREATE_LINK "${_mad_header}" "${SHIM_DIR}/MAD/${_mad_header_name}" SYMBOLIC)
endforeach()
mad_add_framework(mad MAD_SOURCES
	MADArchiveManagerTests
	MADWorkingCopyTests
	MADCoreLogicTests
	MADDatabaseDriverDispatchTests
	MADHeadlessDocumentTests
	MADDataTableRegressionTests
	MADDocumentRecoveryStoreTests
	MADDesignerQueryTests
	MADDesignerViewerTests
	MADDocumentObjectDataReferenceTests
	MADDocumentObjectDataReferenceAggregateTests
	MADDocumentObjectDataReferenceImageTests
	MADDocumentObjectDataReferenceLabelDynamicTests
	MADDocumentObjectDataReferenceLabelStaticTests
	MADFontTests
	MADLegacyStoreConversionTests
	MADModelQueryFieldTests
	MADModelQueryTableTests
	MADNotificationAndOperationTests
	MADOperationHoldsProtocolsTests
	MADPageOptionsTests
	MADQueryCacheAggregateFunctionTests
	MADQueryDefinitionTests
	MADQueryFullTests
	MADQLTests
	MADQLDocumentPersistenceTests
	MADPublicationIntegrityTests
	MADReceiptV3Tests
	MADVerifiedResultTests
	MADSQLParserTests
	MADSQLQueryCompilerTests
	MADQueryPredicateTests
	MADQuerySampleDataTests
	MADQuerySelectExpressionTests
	MADQueryTestTests
	MADQueryFullTableEnumeratorTests
	MADQueryMaxFieldLengthTests
	MADQuerySimpleTypesTests
	MADReportExporterTests
	MADBarcodeExportTests
	MADImageElementTests
	MADImageExportTests
	MADPDFExportTests
	MADReportSectionEnumeratorTests
	MADReportSectionRepresentationTests
	MADReportSectionTests
	MADRptqDatabaseTests
	MADRptqDocumentSectionTests
	MADRptqQueryTests
	MADRptqValueTypeTests
	MADSchemaFieldSelectorModelTests
	MADStoreTests
	MADStoreMigrationTests
	RptqDataHelperTests
	RptqDocumentElementFormulaTests
	RptqDocumentElementGroupKeyTests
	RptqDocumentElementLabelLinkTests
	RptqDocumentSectionEnumeratorTests
	RptqStoreContextTests
)
# The framework's own quoted imports reach across its subdirectories, the way
# the Xcode target's header search paths do.
target_include_directories(mad PRIVATE
	"${SOURCE_DIR}" "${SOURCE_DIR}/model" "${SOURCE_DIR}/rptq"
	"${SOURCE_DIR}/rptq/autogen" "${SOURCE_DIR}/rptq/store" "${SOURCE_DIR}/sql" "${SOURCE_DIR}/paper"
	"${CAIRO_INCLUDE_DIR}" "${FREETYPE_INCLUDE_DIR}")
target_include_directories(mad PUBLIC
	"${CMAKE_BINARY_DIR}/sqlite3-shim" "${CMAKE_BINARY_DIR}/sybdb-shim"
	"${CMAKE_BINARY_DIR}/umbrella-shim" "${CMAKE_BINARY_DIR}/libpq-shim")
target_compile_options(mad PRIVATE -I/usr/include/libxml2)
# The driver archives are whole-archived, not merely linked: a driver's work is
# reached through its categories (MADMySQLFetch+DataTable, MADQuery+Sqlite3), and a
# category is a message send -- no symbol -- so the linker drops its member
# unless the archive is whole.  The expression propagates to every consumer of
# mad, the way a category in a framework survives on Apple only with -ObjC.
# MADTds is not in the list: it is freetds' wrapper with no categories, madtdsclient
# already names it, and whole-archiving it collides with freetds' own err_handler.
target_link_libraries(mad PUBLIC
	madfoundation madapi madcocoaextensions maddatastructures madfilemanager madbarcodes
	"$<LINK_LIBRARY:WHOLE_ARCHIVE,madsqlite3>"
	"$<LINK_LIBRARY:WHOLE_ARCHIVE,madmysql>"
	"$<LINK_LIBRARY:WHOLE_ARCHIVE,madtdsclient>"
	"$<LINK_LIBRARY:WHOLE_ARCHIVE,madpostgres>"
	${SQLITE3_LIBRARY} ${FREETDS_LIBRARY} ${MYSQL_LIBRARY} ${PQ_LIBRARY} ${PGCOMMON_LIBRARY} ${PGPORT_LIBRARY}
	${OPENSSL_SSL_LIBRARY} ${OPENSSL_CRYPTO_LIBRARY}
	${ARCHIVE_LIBRARY} ${ZLIB_LIBRARY} ${BZIP2_LIBRARY}
	# cairo's own references are to pixman, FreeType, zlib and libpng; the archives
	# are static, so the two it also pulls in (zlib and libpng) are named again
	# after it -- GNU ld resolves a static archive's symbols only from the entries
	# to its right.
	${CAIRO_LIBRARY} ${FREETYPE_LIBRARY} ${PIXMAN_LIBRARY} ${PNG_LIBRARY} ${ZLIB_LIBRARY} ${CMAKE_DL_LIBS} m)

# Private benchmark-only instrumentation (scripts/bench/README.md): when ON,
# the operation-scoped image resource store writes counters to the path named
# by MAD_IMAGE_RESOURCE_STATS.  OFF by default and never enabled by normal or
# production builds, so those binaries contain no environment-triggered file
# writer.  This is an explicit separate build, not a runtime switch.
option(MAD_BENCHMARK_IMAGE_RESOURCE_DIAGNOSTICS
	"Explicit private benchmark build: enable image resource stats file diagnostics (never for normal/production builds)" OFF)
if (MAD_BENCHMARK_IMAGE_RESOURCE_DIAGNOSTICS)
	target_compile_definitions(mad PRIVATE MAD_IMAGE_RESOURCE_BENCHMARK_DIAGNOSTICS=1)
endif()
# These suites install chinook.sqlite3 into the same per-user Application
# Support directory and refresh the same London fixture into the same cache
# directory, MADArchiveManagerTests opens the same fixture headlessly into the
# same guts directory (its -testTheHeadlessDocumentWritesACopy), and
# MADBarcodeExportTests / MADImageExportTests do the first two.  ctest runs test binaries in
# parallel, and the suites raced there (intermittent MADHeadlessDocumentTests /
# MADArchiveManagerTests failures), so they take turns.  The rest of the suite
# stays parallel.
set_tests_properties(MADHeadlessDocumentTests MADReportExporterTests MADArchiveManagerTests MADBarcodeExportTests
	MADImageExportTests MADPDFExportTests
	PROPERTIES RESOURCE_LOCK mad-london-fixture)
target_include_directories(madtdsclient PUBLIC "${CMAKE_BINARY_DIR}/umbrella-shim")
target_link_libraries(madtdsclient PUBLIC madtds madapi madcocoaextensions madfoundation)

# The probe is ARC (proving the ARC environment is the point) and links the
# library for its link-check block.  It is a report, not a unit test.
add_executable(ToolchainProbe Tests/ToolchainProbe.m)
target_include_directories(ToolchainProbe PRIVATE "${SHIM_DIR}" ${MAD_COMPAT_INCLUDE_DIRS})
target_compile_options(ToolchainProbe PRIVATE
	-Wall
	$<$<COMPILE_LANGUAGE:OBJC>:-fobjc-arc>
	${MAD_OBJC_PRELUDE})
target_link_libraries(ToolchainProbe PRIVATE
	"$<LINK_LIBRARY:WHOLE_ARCHIVE,madfoundation>"
	"$<LINK_LIBRARY:WHOLE_ARCHIVE,madcompat>")
add_test(NAME ToolchainProbe COMMAND ToolchainProbe)
mad_isolate_test_temp_root(ToolchainProbe)

# ---------------------------------------------------------------------------
# `mad` -- the CLI (docs/developers/cli.md).  The same sources build for the iOS Simulator
# through CLI/build.sh; this is the Linux half, and the Phase D checkpoint's
# subject.  inspect/schema/query/refresh are the verbs here; export is PDF and
# stays on Apple (docs/developers/build/linux.md §5.2).
#
# The target is named mad-cli because `mad` is the framework library; the
# binary is mad, the same name CLI/build.sh writes on the Mac.
# ---------------------------------------------------------------------------
set(CLI_SOURCE_DIR "${REPO_ROOT}/CLI/Source")
file(GLOB_RECURSE CLI_SOURCES CONFIGURE_DEPENDS
	"${CLI_SOURCE_DIR}/*.m")
add_executable(mad-cli ${CLI_SOURCES})
set_target_properties(mad-cli PROPERTIES OUTPUT_NAME mad)
# The binary's stable path: the runtime stage copies /usr/local/bin/mad, so the
# CLI is not a build-tree resident.  `cmake --install` writes it (Linux/Dockerfile).
install(TARGETS mad-cli RUNTIME DESTINATION bin)
# The human message catalog; the CLI searches ../share/mad/messages and
# <exe>/Resources, so this path works from /usr/local/bin/mad.
install(FILES "${REPO_ROOT}/CLI/Resources/Messages.json"
	DESTINATION share/mad/messages)
# The framework library is whole-archived for the same reason the tests do it:
# categories (MADQuery+Sqlite3, the Rptq +Extras families) are reached by message
# send, so the linker would otherwise drop their archive members.  It also carries
# MADDriverLinkage, which is what registers the drivers.
target_include_directories(mad-cli PRIVATE
	"${SHIM_DIR}" ${MAD_COMPAT_INCLUDE_DIRS}
	"${CLI_SOURCE_DIR}" "${CLI_SOURCE_DIR}/Core" "${CLI_SOURCE_DIR}/Commands"
	"${CLI_SOURCE_DIR}/Output" "${CLI_SOURCE_DIR}/Credentials" "${CLI_SOURCE_DIR}/Authoring"
	"${REPO_ROOT}/MAD/Source" "${REPO_ROOT}/MAD/Source/MADQL")
target_compile_options(mad-cli PRIVATE
	-Wall
	$<$<COMPILE_LANGUAGE:OBJC>:-fobjc-arc>
	${MAD_OBJC_PRELUDE})
target_link_libraries(mad-cli PRIVATE
	"$<LINK_LIBRARY:WHOLE_ARCHIVE,mad>"
	"$<LINK_LIBRARY:WHOLE_ARCHIVE,madcompat>"
	${SQLITE3_LIBRARY})
if (MAD_TEST_HOOKS)
	target_compile_definitions(mad-cli PRIVATE MAD_TEST_HOOKS=1)
	target_compile_definitions(mad PRIVATE MAD_TEST_HOOKS=1)
	target_compile_definitions(madsqlite3 PRIVATE MAD_TEST_HOOKS=1)
	# Internal receipt-v3 writer (R1.0D4): compiled only into an explicit
	# MAD_TEST_HOOKS build, never into the normal/production engine archive.
	target_sources(mad PRIVATE "${REPO_ROOT}/MAD/Source/MADReceiptV3Writer.m")

	# Test-only verified-delivery entry (R1.0D3B): compiles the real CLI sources
	# with a test main that provisions synthetic v3 publications and attaches a
	# trusted verified-result provider.  Never built or installed by production
	# configurations (MAD_TEST_HOOKS defaults OFF) and never part of mad-cli.
	set(HARNESS_CLI_SOURCES ${CLI_SOURCES})
	list(FILTER HARNESS_CLI_SOURCES EXCLUDE REGEX "/main\\.m$")
	add_executable(mad-verified-delivery-harness ${HARNESS_CLI_SOURCES}
		"${REPO_ROOT}/CLI/Tests/MADVerifiedDeliveryHarness.m")
	target_compile_definitions(mad-verified-delivery-harness PRIVATE MAD_TEST_HOOKS=1)
	target_include_directories(mad-verified-delivery-harness PRIVATE
		"${SHIM_DIR}" ${MAD_COMPAT_INCLUDE_DIRS}
		"${CLI_SOURCE_DIR}" "${CLI_SOURCE_DIR}/Core" "${CLI_SOURCE_DIR}/Commands"
		"${CLI_SOURCE_DIR}/Output" "${CLI_SOURCE_DIR}/Credentials" "${CLI_SOURCE_DIR}/Authoring"
		"${REPO_ROOT}/MAD/Source" "${REPO_ROOT}/MAD/Source/MADQL")
	target_compile_options(mad-verified-delivery-harness PRIVATE
		-Wall
		$<$<COMPILE_LANGUAGE:OBJC>:-fobjc-arc>
		${MAD_OBJC_PRELUDE})
	target_link_libraries(mad-verified-delivery-harness PRIVATE
		"$<LINK_LIBRARY:WHOLE_ARCHIVE,mad>"
		"$<LINK_LIBRARY:WHOLE_ARCHIVE,madcompat>"
		${SQLITE3_LIBRARY})
endif()
