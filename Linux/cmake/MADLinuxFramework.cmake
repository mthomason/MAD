# Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT

#
#  MADLinuxFramework.cmake -- the one recipe for putting a MAD framework into
#  the Linux build (Linux/AGENTS.md has the step-by-step).
#
#  MADFoundation is the only framework here today; every function below is the
#  shape its build actually uses, not a speculative generalization.  Adding a
#  framework means: a source list in cmake/ with per-file exclusion reasons, a
#  shim, one mad_add_framework call, and its tests.
#
#  The variables this relies on come from Linux/CMakeLists.txt: SHIM_DIR,
#  MAD_COMPAT_INCLUDE_DIRS, MAD_OBJC_PRELUDE, GNUSTEP_BASE_LIBS and TESTING_INCLUDE.
#

# mad_make_include_shim(<Framework> <source-dir>)
# The framework imports itself as <Framework/Foo.h>; a symlinked directory of
# that name on the include path satisfies it without a source edit.
function(mad_make_include_shim framework source_dir)
	if (NOT EXISTS "${SHIM_DIR}/${framework}")
		file(CREATE_LINK "${source_dir}" "${SHIM_DIR}/${framework}" SYMBOLIC)
	endif()
endfunction()

# mad_add_framework(<library-target> <sources-variable> [<test> ...])
# Builds the framework's source list (plus the compat prelude's headers) as a
# static library, ARC on, whole-archive at the test link so categories survive,
# and registers each named test file with ctest.  A framework with C++ files
# (MADDataStructures) puts them in the source list as .mm; the language is
# enabled in Linux/CMakeLists.txt, and a file that must not be ARC (the
# framework says so itself) is given -fno-objc-arc with
# set_source_files_properties beside its mad_add_framework call.
function(mad_add_framework library sources_var)
	add_library(${library} STATIC
		${${sources_var}})
	target_include_directories(${library} PUBLIC "${SHIM_DIR}" PRIVATE ${MAD_COMPAT_INCLUDE_DIRS})
	target_compile_definitions(${library} PRIVATE $<$<CONFIG:Debug>:DEBUG=1>)
	if (MAD_TEST_HOOKS)
		target_compile_definitions(${library} PRIVATE MAD_TEST_HOOKS=1)
	endif()
	target_compile_options(${library} PRIVATE
		-Wall
		$<$<COMPILE_LANGUAGE:OBJC,OBJCXX>:-fobjc-arc>
		${MAD_OBJC_PRELUDE})
	target_link_libraries(${library} PUBLIC ${GNUSTEP_BASE_LIBS} -ldispatch)

	foreach (test IN LISTS ARGN)
		mad_add_test(${test} ${library})
	endforeach()
endfunction()

# mad_isolate_test_temp_root(<name>)
# Give each test an owner-private TMP/TEMP root created at configure time.
# GNUstep's NSTemporaryDirectory() reads a startup snapshot of the environment,
# so the test process cannot replace it from main().  An owner-private base
# (0700, owned by the test user) is used directly by GNUstep without attempting
# the racy shared /tmp/GNUstepSecure<uid> creation that failed under hosted
# parallel startup, and keeps each test's temporary files isolated.
function(mad_isolate_test_temp_root name)
	if (NOT MAD_TEST_TEMP_ROOT)
		message(FATAL_ERROR "MAD_TEST_TEMP_ROOT must be set before registering tests")
	endif()
	set(_test_temp_root "${MAD_TEST_TEMP_ROOT}/${name}")
	file(MAKE_DIRECTORY "${_test_temp_root}")
	file(CHMOD "${_test_temp_root}" PERMISSIONS OWNER_READ OWNER_WRITE OWNER_EXECUTE)
	set_tests_properties(${name} PROPERTIES
		ENVIRONMENT "TMP=${_test_temp_root};TEMP=${_test_temp_root}")
endfunction()

# mad_add_test(<name> <library-target>)
# One executable per ported test file.  GNUstep's Testing.h is
# manual-retain-release, so the tests compile without ARC while the library
# stays ARC -- a per-translation-unit matter, not an ABI one.  WHOLE_ARCHIVE is
# Apple's -ObjC: the framework's categories (NSData+Comparison,
# NSOperation+CompletionBlock, the NSOperation name shim) and any unreferenced class
# would otherwise be dropped from the static archive before the runtime sees
# them.  madcompat -- the compat shims, one archive of their own -- is whole-
# archived for the same reason: every shim is a category or a category's
# client, reached by message send.
function(mad_add_test name library)
	add_executable(${name} "Tests/${name}.m")
	if (MAD_TEST_HOOKS)
		target_compile_definitions(${name} PRIVATE MAD_TEST_HOOKS=1)
	endif()
	target_include_directories(${name} PRIVATE
		"${SHIM_DIR}" ${MAD_COMPAT_INCLUDE_DIRS} "${TESTING_INCLUDE}"
		"${CMAKE_CURRENT_SOURCE_DIR}/Tests/Support")
	target_compile_options(${name} PRIVATE
		-Wall
		$<$<COMPILE_LANGUAGE:OBJC>:-fno-objc-arc>
		${MAD_OBJC_PRELUDE})
	target_link_libraries(${name} PRIVATE
		"$<LINK_LIBRARY:WHOLE_ARCHIVE,${library}>"
		"$<LINK_LIBRARY:WHOLE_ARCHIVE,madcompat>")
	add_test(NAME ${name} COMMAND ${name})
	mad_isolate_test_temp_root(${name})
endfunction()
