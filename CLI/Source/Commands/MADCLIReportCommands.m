//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT

//
//  MADCLIReportCommands.m
//  mad
//
//  inspect, schema, describe, query, validate, refresh, result, export and write
//  for an existing .mad document.  The container is read as bytes, the definition
//  through MADDocumentDataProtocol, and every live operation goes through the same
//  refresh chain and exporter registry the application uses; nothing here compiles
//  SQL or renders a format of its own.
//

#import "MADCLIKit.h"
#import "MADCLIGenerations.h"
#import "MADCLIPublication.h"
#import "MADCLICredentialSupport.h"
#import "MADCLIRowOutput.h"
#import "MADCLITableWriter.h"
#import "MADCLIDocument.h"
#import "MADCLIContainer.h"
#import "MADCLI.h"
#import "MADCLILabelsCommands.h"
#import "MADCLIAuthoringSupport.h"
#import "MADCLIQueryCommands.h"
#import "MADCLIVerifiedDelivery.h"
#import "MADVerifiedRenderingInternal.h"

#import <MADAPI/MADDatabaseConnection.h>
#import <MAD/MADDocumentDataProtocol.h>
#import <MAD/MADStoreObject.h>
#import <MAD/MADQueryFull.h>
#import <MAD/MADReportExportSource.h>
#import <MAD/MADReportExporting.h>
#import <MAD/MADReportFormatter.h>
#import <MAD/MADReportExporterRegistry.h>
#import <MAD/MADOperationRefresh.h>
#import <MAD/MADHeadlessDocument.h>
#import <MAD/MADQLError.h>
#import <MAD/MADPublication.h>
#import <MAD/MADPublicationReceipt.h>
#import <MADFoundation/MADFileSystemPath.h>
#import <MADFoundation/MADURLFactory.h>
#import <MAD/MADQLCheck.h>
#import <MAD/MADQLSource.h>
#import <MAD/MADQLStatement.h>
#import <MAD/MADQLBinding.h>
#import <MAD/MADQLExecutor.h>
#import <MAD/MADQLDocumentPersistence.h>
#import <MAD/MADQLDocumentAuthoring.h>
#import <MAD/MADQLDocumentRefresh.h>
#import <MAD/MADDatabase+Constructor.h>
#import <MAD/RptqDocument.h>
#import <MAD/RptqDocument+Extras.h>
#import <MAD/RptqDatabase.h>
#import <MAD/RptqDatabase+Extras.h>
#import <MAD/RptqDatabaseSchemaField.h>
#import <MAD/RptqDatabaseSchemaTable.h>
#import <MAD/RptqQuery.h>
#import <MAD/RptqQuery+Extras.h>
#import <MAD/RptqQueryField.h>
#import <MAD/RptqQueryTable.h>
#import <MAD/RptqQueryTable+Extras.h>
#import <MAD/RptqQueryGroup.h>
#import <MAD/RptqDocumentSection.h>
#import <MAD/RptqDocumentSectionRows.h>

#import <MADAPI/MADDatabase.h>
#import <MADAPI/MADDatabaseProtocol.h>
#import <MADAPI/MADDatabaseConnection.h>
#import <MADAPI/MADDatabaseField.h>
#import <MADAPI/MADDatabaseTable.h>
#import <MADAPI/MADConnectionsPropertiesProtocol.h>
#import <MADAPI/MADDatabaseType.h>
#import <MADFoundation/MADCredential.h>
#import <MADFoundation/MADDataType.h>
#import <MADFoundation/MADEndpointDescriptor.h>

#import <MADSqlite3/MADDatabaseConnectionSqlite3.h>
#import <MADSqlite3/MADDataTableFast.h>
#import <MADSqlite3/MADVerifiedRowAccess.h>
#import <MADMySQL/MADDatabaseConnectionMySql.h>
#import <MADPostgres/MADDatabaseConnectionPostgres.h>
#import <MADTdsClient/MADDatabaseConnectionSQLServer.h>

#include <limits.h>
#include <stdio.h>
#include <math.h>
#include <stdlib.h>
#include <errno.h>
#include <string.h>

#if !defined(_WIN32)
#import <dispatch/dispatch.h>
#include <fcntl.h>
#include <pthread.h>
#include <signal.h>
#include <sys/stat.h>
#include <time.h>
#include <unistd.h>

static const void *MADCLIExportSignalQueueKey = &MADCLIExportSignalQueueKey;

#if defined(MAD_TEST_HOOKS)
/// Test-build-only delay helper: keep the deterministic window open across
/// EINTR so injected handler/teardown delays are measurable.  Not compiled
/// into production builds.
static void MADCLIExportSignalDelayMilliseconds(long milliseconds) {
	if (milliseconds <= 0) return;
	struct timespec request = { (time_t)(milliseconds / 1000),
		(long)(milliseconds % 1000) * 1000000L };
	struct timespec remaining = { 0, 0 };
	while (nanosleep(&request, &remaining) == -1 && errno == EINTR) {
		if (remaining.tv_sec == 0 && remaining.tv_nsec == 0) break;
		request = remaining;
	}
}

/// Test-build marker: create an empty file only inside the test-owned temp
/// space and only if nothing already exists at that path.  Containment is
/// checked on the resolved real path of the parent directory, and the final
/// component is opened with O_EXCL | O_NOFOLLOW, so neither an intermediate
/// symlink nor a final symlink/existing path can escape or be replaced.
static BOOL MADCLIExportSignalTestMarkerPathAllowed(NSString *path) {
	if (path.length == 0) return NO;
	NSString *root = [MADURLFactory newURLLocalTemporaryDirectory].path;
	if (root.length == 0) return NO;
	NSString *last = path.lastPathComponent;
	if (last.length == 0 || [last isEqualToString: @"."] || [last isEqualToString: @".."]) return NO;
	NSString *parent = path.stringByDeletingLastPathComponent;
	if (parent.length == 0) return NO;
	char *rootReal = realpath(root.fileSystemRepresentation, NULL);
	char *parentReal = realpath(parent.fileSystemRepresentation, NULL);
	BOOL allowed = NO;
	if (rootReal != NULL && parentReal != NULL) {
		size_t rootLength = strlen(rootReal);
		while (rootLength > 1 && rootReal[rootLength - 1] == '/') rootLength--;
		if (strncmp(parentReal, rootReal, rootLength) == 0 &&
			(parentReal[rootLength] == '\0' || parentReal[rootLength] == '/')) {
			allowed = YES;
		}
	}
	free(rootReal);
	free(parentReal);
	return allowed;
}

static void MADCLIExportSignalWriteTestMarker(NSString *path) {
	if (!MADCLIExportSignalTestMarkerPathAllowed(path)) return;
	int descriptor = open(path.fileSystemRepresentation,
						  O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0600);
	if (descriptor >= 0) close(descriptor);
}
#endif

/// Restores the default disposition and re-raises the signal so the process
/// terminates exactly as it did before cooperative cleanup was installed
/// (shell status 128+signal; SIGINT and SIGTERM remain signal deaths).
static void MADCLIReraiseExportInterrupt(int signalNumber) {
	signal(signalNumber, SIG_DFL);
	raise(signalNumber);
	_exit(128 + signalNumber);
}

/// Async-signal-safe capture shared by the installed SIGINT/SIGTERM handlers:
/// it only records the delivered signal and writes one byte to the monitor's
/// self-pipe.  The serial-queue reader performs the Objective-C state update
/// and cooperative cancellation, so a delivery is never lost between handler
/// installation and the libdispatch event loop processing it.
///
/// Teardown restores the previous dispositions process-wide and atomically
/// closes capture before closing the pipe.  A handler already running or
/// already delivered on another thread (pthread_sigmask only affects the
/// calling thread) completes its byte write before the closed flag waits for
/// active handlers; a late invocation that observes the closed flag restores
/// the default disposition and re-raises so original signal-death semantics
/// are preserved without touching the closed pipe.
static volatile int MADCLIExportSignalPipeWriteFD = -1;
static volatile int MADCLIExportSignalDelivered = 0;
static volatile int MADCLIExportSignalCaptureClosed = 0;
static volatile int MADCLIExportSignalActiveHandlers = 0;

static void MADCLIExportSignalLateDefaultDeath(int signalNumber) {
	signal(signalNumber, SIG_DFL);
	if (raise(signalNumber) != 0) {
		_exit(128 + signalNumber);
	}
}

static void MADCLIExportSignalCapture(int signalNumber) {
	int savedErrno = errno;
	if (__atomic_load_n(&MADCLIExportSignalCaptureClosed, __ATOMIC_ACQUIRE)) {
		MADCLIExportSignalLateDefaultDeath(signalNumber);
		errno = savedErrno;
		return;
	}
	__atomic_fetch_add(&MADCLIExportSignalActiveHandlers, 1, __ATOMIC_ACQ_REL);
	if (__atomic_load_n(&MADCLIExportSignalCaptureClosed, __ATOMIC_ACQUIRE)) {
		__atomic_fetch_sub(&MADCLIExportSignalActiveHandlers, 1, __ATOMIC_ACQ_REL);
		MADCLIExportSignalLateDefaultDeath(signalNumber);
		errno = savedErrno;
		return;
	}
	int expected = 0;
	__atomic_compare_exchange_n(&MADCLIExportSignalDelivered, &expected, signalNumber, 0,
								__ATOMIC_ACQ_REL, __ATOMIC_ACQUIRE);
	int descriptor = __atomic_load_n(&MADCLIExportSignalPipeWriteFD, __ATOMIC_ACQUIRE);
	if (descriptor >= 0) {
		unsigned char byte = (unsigned char)signalNumber;
		ssize_t written;
		do {
			written = write(descriptor, &byte, 1);
		} while (written < 0 && errno == EINTR);
	}
	__atomic_fetch_sub(&MADCLIExportSignalActiveHandlers, 1, __ATOMIC_RELEASE);
	errno = savedErrno;
}

/// Operation-owned signal state shared by the self-pipe reader.  The reader
/// retains this object (not a stack pointer), the monitor owns the state and
/// the reader source, and teardown restores the previous dispositions
/// process-wide, closes capture, waits for active capture handlers, drains
/// recorded signals plus in-flight reader work on the serial target queue,
/// cancels the reader source, and captures any signal pending on the calling
/// thread during the transition.
///
/// Objective-C delivery handling is recorded by the serial-queue reader (never
/// in raw signal context), and `dispatch_source_get_data` is never called here.
@interface MADCLIExportSignalState : NSObject
@property (nonatomic, strong, readonly) MADReportExportCancellation *cancellation;
- (instancetype)initWithCancellation:(MADReportExportCancellation *)cancellation;
- (void)recordSignal:(int)signalNumber;
- (void)handleSignal:(int)signalNumber;
- (int)receivedSignal;
@end

@implementation MADCLIExportSignalState {
	int _receivedSignal;
}
- (instancetype)initWithCancellation:(MADReportExportCancellation *)cancellation {
	if (self = [super init]) {
		_cancellation = cancellation;
		_receivedSignal = 0;
	}
	return self;
}
- (void)recordSignal:(int)signalNumber {
	@synchronized (self) {
		if (_receivedSignal == 0) _receivedSignal = signalNumber;
	}
	[self.cancellation cancel];
}
- (void)handleSignal:(int)signalNumber {
#if defined(MAD_TEST_HOOKS)
	// Test-build-only fault injection hooks.
	const char *marker = getenv("MAD_CLI_TEST_SIGNAL_HANDLER_MARKER");
	if (marker != NULL && marker[0] != '\0') {
		NSString *path = [NSString stringWithUTF8String: marker];
		if (path.length > 0) MADCLIExportSignalWriteTestMarker(path);
	}
	const char *delay = getenv("MAD_CLI_TEST_SIGNAL_HANDLER_DELAY_MS");
	if (delay != NULL && delay[0] != '\0') {
		long milliseconds = strtol(delay, NULL, 10);
		if (milliseconds > 0 && milliseconds <= 60000) {
			MADCLIExportSignalDelayMilliseconds(milliseconds);
		}
	}
#endif
	[self recordSignal: signalNumber];
}
- (int)receivedSignal {
	@synchronized (self) {
		return _receivedSignal;
	}
}
@end

@interface MADCLIExportSignalMonitor : NSObject
- (instancetype)initWithCancellation:(MADReportExportCancellation *)cancellation;
- (void)start;
- (int)finish;
@end

@implementation MADCLIExportSignalMonitor {
	MADReportExportCancellation *_cancellation;
	MADCLIExportSignalState *_state;
	dispatch_queue_t _queue;
	dispatch_group_t _completionGroup;
	dispatch_source_t _readerSource;
	struct sigaction _previousInterrupt;
	struct sigaction _previousTerminate;
	BOOL _hasPreviousInterrupt;
	BOOL _hasPreviousTerminate;
	int _pipeReadFD;
	int _pipeWriteFD;
	BOOL _finished;
	int _finalSignal;
}
- (instancetype)initWithCancellation:(MADReportExportCancellation *)cancellation {
	if (self = [super init]) {
		_cancellation = cancellation;
		_state = [[MADCLIExportSignalState alloc] initWithCancellation: cancellation];
		_pipeReadFD = -1;
		_pipeWriteFD = -1;
	}
	return self;
}
- (void)dealloc {
	[self releasePipeDescriptors];
}
#if defined(MAD_TEST_HOOKS)
static BOOL MADCLISignalSourceFailureHooked(int signalNumber) {
	const char *hook = getenv("MAD_CLI_TEST_FAIL_SIGNAL_SOURCE");
	if (hook == NULL || hook[0] == '\0') return NO;
	if (strstr(hook, "both") != NULL) return YES;
	if (signalNumber == SIGINT && strstr(hook, "interrupt") != NULL) return YES;
	if (signalNumber == SIGTERM && strstr(hook, "terminate") != NULL) return YES;
	return NO;
}
static BOOL MADCLISignalPipeFcntlFailureHooked(const char *kind) {
	const char *hook = getenv("MAD_CLI_TEST_SIGNAL_PIPE_FCNTL_FAIL");
	if (hook == NULL || hook[0] == '\0') return NO;
	if (strstr(hook, "all") != NULL) return YES;
	if (kind != NULL && strstr(hook, kind) != NULL) return YES;
	return NO;
}
#endif
- (BOOL)installSignal:(int)signalNumber {
#if defined(MAD_TEST_HOOKS)
	if (MADCLISignalSourceFailureHooked(signalNumber)) return NO;
#endif
	struct sigaction action;
	memset(&action, 0, sizeof(action));
	action.sa_handler = MADCLIExportSignalCapture;
	sigemptyset(&action.sa_mask);
	action.sa_flags = SA_RESTART;
	struct sigaction previous;
	if (sigaction(signalNumber, &action, &previous) != 0) return NO;
	if (signalNumber == SIGINT) {
		_previousInterrupt = previous;
		_hasPreviousInterrupt = YES;
	} else if (signalNumber == SIGTERM) {
		_previousTerminate = previous;
		_hasPreviousTerminate = YES;
	} else {
		sigaction(signalNumber, &previous, NULL);
		return NO;
	}
	return YES;
}
- (void)restoreInstalledDispositions {
	if (_hasPreviousInterrupt) {
		sigaction(SIGINT, &_previousInterrupt, NULL);
		_hasPreviousInterrupt = NO;
	}
	if (_hasPreviousTerminate) {
		sigaction(SIGTERM, &_previousTerminate, NULL);
		_hasPreviousTerminate = NO;
	}
}
- (void)closeCaptureAndWaitForHandlers {
	__atomic_store_n(&MADCLIExportSignalCaptureClosed, 1, __ATOMIC_RELEASE);
	while (__atomic_load_n(&MADCLIExportSignalActiveHandlers, __ATOMIC_ACQUIRE) != 0) {
		struct timespec pause = { 0, 1000000L };
		nanosleep(&pause, NULL);
	}
}
- (void)resetCaptureGlobalsForStart {
	__atomic_store_n(&MADCLIExportSignalDelivered, 0, __ATOMIC_RELAXED);
	__atomic_store_n(&MADCLIExportSignalCaptureClosed, 0, __ATOMIC_RELAXED);
	__atomic_store_n(&MADCLIExportSignalActiveHandlers, 0, __ATOMIC_RELAXED);
}
- (void)releasePipeDescriptors {
	__atomic_store_n(&MADCLIExportSignalPipeWriteFD, -1, __ATOMIC_RELEASE);
	if (_pipeReadFD >= 0) { close(_pipeReadFD); _pipeReadFD = -1; }
	if (_pipeWriteFD >= 0) { close(_pipeWriteFD); _pipeWriteFD = -1; }
}
- (void)abortFailedStart {
	[self restoreInstalledDispositions];
	[self closeCaptureAndWaitForHandlers];
	dispatch_source_t readerSource = _readerSource;
	_readerSource = NULL;
	if (readerSource != NULL) {
		void (^cancelSource)(void) = ^{
			dispatch_source_cancel(readerSource);
		};
		cancelSource();
		if (_completionGroup != NULL) {
			dispatch_group_wait(_completionGroup, DISPATCH_TIME_FOREVER);
		}
	}
	[self releasePipeDescriptors];
}
- (void)drainPendingSignalsFromPipe {
	if (_pipeReadFD < 0) return;
	unsigned char bytes[64];
	for (;;) {
		ssize_t count = read(_pipeReadFD, bytes, sizeof(bytes));
		if (count > 0) {
			for (ssize_t index = 0; index < count; index++) {
				[_state handleSignal: (int)bytes[index]];
			}
			continue;
		}
		if (count < 0 && errno == EINTR) continue;
		break;
	}
}
- (void)start {
	if (_queue != NULL) return;
#if defined(MAD_TEST_HOOKS)
	// Test-build-only start delay: makes the ordering between handler
	// installation and staging creation deterministic for the signal test.
	const char *startDelay = getenv("MAD_CLI_TEST_SIGNAL_MONITOR_START_DELAY_MS");
	if (startDelay != NULL && startDelay[0] != '\0') {
		long milliseconds = strtol(startDelay, NULL, 10);
		if (milliseconds > 0 && milliseconds <= 60000) {
			MADCLIExportSignalDelayMilliseconds(milliseconds);
		}
	}
#endif
	[self resetCaptureGlobalsForStart];
	_queue = dispatch_queue_create("com.everydayapps.mad.cli.export-signal", DISPATCH_QUEUE_SERIAL);
	if (_queue != NULL) {
		dispatch_queue_set_specific(_queue, MADCLIExportSignalQueueKey, (__bridge void *)self, NULL);
	}
	_completionGroup = dispatch_group_create();
	if (_queue == NULL || _completionGroup == NULL) return;
	int descriptors[2];
	if (pipe(descriptors) != 0) return;
	_pipeReadFD = descriptors[0];
	_pipeWriteFD = descriptors[1];
	BOOL pipeConfigured = YES;
	if (fcntl(_pipeReadFD, F_SETFD, FD_CLOEXEC) < 0 ||
		fcntl(_pipeWriteFD, F_SETFD, FD_CLOEXEC) < 0) {
		pipeConfigured = NO;
	}
#if defined(MAD_TEST_HOOKS)
	if (pipeConfigured && MADCLISignalPipeFcntlFailureHooked("cloexec")) pipeConfigured = NO;
#endif
	if (pipeConfigured) {
		int readFlags = fcntl(_pipeReadFD, F_GETFL, 0);
		int writeFlags = fcntl(_pipeWriteFD, F_GETFL, 0);
		if (readFlags < 0 || writeFlags < 0 ||
			fcntl(_pipeReadFD, F_SETFL, readFlags | O_NONBLOCK) < 0 ||
			fcntl(_pipeWriteFD, F_SETFL, writeFlags | O_NONBLOCK) < 0) {
			pipeConfigured = NO;
		}
	}
#if defined(MAD_TEST_HOOKS)
	if (pipeConfigured && MADCLISignalPipeFcntlFailureHooked("nonblock")) pipeConfigured = NO;
#endif
	if (!pipeConfigured) {
		close(_pipeReadFD); close(_pipeWriteFD);
		_pipeReadFD = -1; _pipeWriteFD = -1;
		return;
	}
	__atomic_store_n(&MADCLIExportSignalPipeWriteFD, _pipeWriteFD, __ATOMIC_RELEASE);
	int readFD = _pipeReadFD;
	dispatch_source_t source = dispatch_source_create(DISPATCH_SOURCE_TYPE_READ, (uintptr_t)readFD, 0, _queue);
	if (source == NULL) {
		[self releasePipeDescriptors];
		return;
	}
	_readerSource = source;
	MADCLIExportSignalState *state = _state;
	dispatch_group_t completion = _completionGroup;
	dispatch_source_set_event_handler(source, ^{
		// Read one or more signals captured by the async-signal-safe handler on
		// the serial queue.  The block retains the operation-owned state, so no
		// handler work can reach expired storage.
		unsigned char bytes[64];
		for (;;) {
			ssize_t count = read(readFD, bytes, sizeof(bytes));
			if (count > 0) {
				for (ssize_t index = 0; index < count; index++) {
					[state handleSignal: (int)bytes[index]];
				}
				continue;
			}
			if (count < 0 && errno == EINTR) continue;
			break;
		}
	});
	dispatch_source_set_cancel_handler(source, ^{
		dispatch_group_leave(completion);
	});
	dispatch_group_enter(completion);
	dispatch_resume(source);
	BOOL installed = [self installSignal: SIGINT];
	if (installed) installed = [self installSignal: SIGTERM];
	if (!installed) {
		[self abortFailedStart];
	}
}
- (int)finish {
	if (_finished) return _finalSignal;
	_finished = YES;
#if defined(MAD_TEST_HOOKS)
	// Test-build-only teardown hook: keeps handlers live briefly so a test can
	// deliver a signal after the export committed and before the disposition
	// transition.
	const char *teardownDelay = getenv("MAD_CLI_TEST_SIGNAL_TEARDOWN_DELAY_MS");
	if (teardownDelay != NULL && teardownDelay[0] != '\0') {
		long milliseconds = strtol(teardownDelay, NULL, 10);
		if (milliseconds > 0 && milliseconds <= 60000) {
			MADCLIExportSignalDelayMilliseconds(milliseconds);
		}
	}
#endif
	BOOL onSignalQueue = (_queue != NULL &&
		dispatch_get_specific(MADCLIExportSignalQueueKey) != NULL);
	// Finish any reader handler already running for a delivery captured before
	// teardown.  finish is normally called from the export thread; it must never
	// synchronously wait on its own dispatch queue.
	if (_queue != NULL && !onSignalQueue) {
		dispatch_sync(_queue, ^{ });
	}
	// Ownership transition.  pthread_sigmask only masks the calling thread; the
	// sigaction restoration is process-wide and the closed flag makes any
	// already-delivered late handler terminate under the default disposition.
	// Signals directed to this thread while it is masked become pending and are
	// recorded below before unblocking.
	sigset_t mask;
	sigset_t previousMask;
	sigemptyset(&mask);
	if (_hasPreviousInterrupt) sigaddset(&mask, SIGINT);
	if (_hasPreviousTerminate) sigaddset(&mask, SIGTERM);
	BOOL masked = (pthread_sigmask(SIG_BLOCK, &mask, &previousMask) == 0);
	// Restore the previous dispositions process-wide, so signals delivered from
	// this point on take their normal disposition (default death for the CLI, or
	// a caller's handler) instead of the capture handler.
	[self restoreInstalledDispositions];
	// Close capture after the process-wide disposition restoration, then wait for
	// capture handlers that were invoked on any thread before the restoration to
	// finish writing their pipe byte before the pipe is drained or closed.
	[self closeCaptureAndWaitForHandlers];
	if (_queue != NULL && !onSignalQueue) {
		// Drain bytes captured before signals were blocked and let any reader work
		// merged around the transition finish before cancelling the source.
		dispatch_sync(_queue, ^{ [self drainPendingSignalsFromPipe]; });
	} else {
		[self drainPendingSignalsFromPipe];
	}
#if defined(MAD_TEST_HOOKS)
	// Test-build-only transition window: signals delivered here are blocked on
	// the calling thread and become pending; the pending capture/allocation below
	// must still preserve signal death.  Not compiled into production builds.
	const char *transitionDelay = getenv("MAD_CLI_TEST_SIGNAL_TRANSITION_DELAY_MS");
	if (transitionDelay != NULL && transitionDelay[0] != '\0') {
		long milliseconds = strtol(transitionDelay, NULL, 10);
		if (milliseconds > 0 && milliseconds <= 60000) {
			MADCLIExportSignalDelayMilliseconds(milliseconds);
		}
	}
#endif
	dispatch_source_t readerSource = _readerSource;
	void (^cancelSource)(void) = ^{
		if (readerSource != NULL) dispatch_source_cancel(readerSource);
	};
	if (onSignalQueue) {
		// Cannot synchronously wait for our own queue's cancel handler; queue the
		// cancellation behind any pending reader work and return the signal
		// recorded so far.  The reader block retains the state and completion
		// group, so nothing is released out from under them.
		dispatch_async(_queue, cancelSource);
	} else {
		cancelSource();
		if (_completionGroup != NULL) {
			dispatch_group_wait(_completionGroup, DISPATCH_TIME_FOREVER);
		}
		// Capture is closed and all active handlers finished; no handler can touch
		// the pipe descriptors again.  Late handler invocations re-raise the
		// default disposition without writing.
		[self releasePipeDescriptors];
	}
	if (masked) {
		// Consume any signal that arrived on the calling thread during the blocked
		// transition: if one was pending, record it so it is re-raised after
		// teardown; unblocking also delivers it under the restored disposition
		// (default death for the CLI).  Either path preserves signal-death
		// semantics.
		sigset_t pending;
		sigemptyset(&pending);
		if (sigpending(&pending) == 0) {
			if (sigismember(&pending, SIGINT) == 1) {
				[_state recordSignal: SIGINT];
			} else if (sigismember(&pending, SIGTERM) == 1) {
				[_state recordSignal: SIGTERM];
			}
		}
		pthread_sigmask(SIG_SETMASK, &previousMask, NULL);
	}
	int delivered = __atomic_load_n(&MADCLIExportSignalDelivered, __ATOMIC_ACQUIRE);
	if ([_state receivedSignal] == 0 && delivered != 0) {
		// Safety net for a capture whose pipe byte could not be read; the
		// signal was still delivered while the capture handler was installed.
		[_state recordSignal: delivered];
	}
	_finalSignal = [_state receivedSignal];
	_readerSource = NULL;
	return _finalSignal;
}
@end
#endif

NS_ASSUME_NONNULL_BEGIN

/// The selector MADHeadlessDocument implements and the app's MADocument does not.
@protocol MADCLIReproducibleWriting <NSObject>
- (BOOL)writeToURL:(NSURL *)url reproducible:(BOOL)reproducible error:(NSError * _Nullable __autoreleasing *)error;
@end

#pragma mark - Errors and text

static NSString *MADCLIErrorText(NSError *error) {
	if (error == nil) return @"The command failed.";
	NSString *description = error.localizedDescription;
	NSString *reason = error.localizedFailureReason;
	if (reason.length > 0 && ![reason isEqualToString: description ?: @""]) {
		return [NSString stringWithFormat: @"%@: %@", description ?: @"Error", reason];
	}
	return description.length > 0 ? description : @"The command failed.";
}

static MADCLIOutcome *MADCLIOutcomeForFailure(NSError * _Nullable error, NSString *fallbackCode, NSString *phase) {
	MADCLICommandError *typed = MADCLIErrorFromNSError(error, fallbackCode);
	if (error != nil && ![error.domain isEqualToString: MADQLErrorDomain]) {
		typed.message = MADCLIErrorText(error);
	}
	if (phase.length > 0) typed.phase = phase;
	return [MADCLIOutcome failure: typed];
}

static MADCLIOutcome *MADCLIUsageFailure(NSString *message) {
	return [MADCLIOutcome failure: [MADCLICommandError errorWithCode: @"E_USAGE"
													   reason: nil
													  message: message
														phase: @"parse"]];
}

static MADCLIOutcome *MADCLIReferenceFailure(NSString *message) {
	return [MADCLIOutcome failure: [MADCLICommandError errorWithCode: @"E_REFERENCE"
													   reason: nil
													  message: message
														phase: @"select"]];
}

static MADCLIOutcome *MADCLINoResultFailure(void) {
	return [MADCLIOutcome failure: [MADCLICommandError errorWithCode: @"E_NO_RESULT"
													   reason: @"not_refreshed"
													  message: @"The document has no published result; run 'mad refresh' first."
														phase: @"read"]];
}

static NSError *MADCLISourceError(NSString *message) {
	return MADQLErrorMake(MADQLErrorSource, @"E_SOURCE", message, @"connect", nil, nil);
}

static NSError *MADCLIUnsupportedError(NSString *message) {
	return MADQLErrorMake(MADQLErrorUnsupported, @"E_UNSUPPORTED", message, @"connect", nil, nil);
}

static NSError *MADCLIQueryError(NSString *message) {
	return MADQLErrorMake(MADQLErrorInput, @"E_QUERY", message, @"execute", nil, nil);
}

static NSString *MADCLITextOfObject(id object) {
	return [object isKindOfClass: [NSString class]] ? object : @"";
}

static void MADCLICloseVerifiedSource(MADReportExportSource * _Nullable source) {
	if (source == nil) return;
	[source.fallbackTable closeConnections];
}

static void MADCLICleanupVerifiedExport(MADReportExportSource * _Nullable source,
										MADVerifiedRenderBinding * _Nullable binding,
										MADVerifiedResultDelivery * _Nullable delivery) {
	MADCLICloseVerifiedSource(source);
	if (binding != nil) [binding unbind];
	if (delivery != nil) [delivery closeWithError:NULL];
}

static MADCLIOutcome *MADCLIVerifiedFailureOutcome(MADVerifiedResultDelivery * _Nullable delivery,
												   MADReportExportSource * _Nullable source,
												   NSError * _Nullable underlying,
												   NSString *phase) {
	MADCLICloseVerifiedSource(source);
	if (delivery != nil) [delivery closeWithError:NULL];
	NSError *wrapped = MADCLIVerifiedDeliveryError(underlying, phase);
	return MADCLIOutcomeForFailure(wrapped, @"E_GENERATION", phase);
}

static BOOL MADCLICheckPublicationAge(MADCLIContext *context, NSDate *published, NSError **error) {
	if (published == nil) {
		if (error) *error = MADQLErrorMake(MADQLErrorInput, @"E_STALE",
										   @"The result has no verified publication time; refresh it.",
										   @"result", nil, nil);
		return NO;
	}
	NSError *ageError = nil;
	NSNumber *maximum = [context.options integerForOptionNamed: @"max-age-seconds" minimum: 0
													   maximum: NSIntegerMax error: &ageError];
	if (maximum == nil) {
		if (error) *error = ageError ?: MADCLIUsageError(@"--max-age-seconds needs a non-negative number.");
		return NO;
	}
	NSTimeInterval age = -[published timeIntervalSinceNow];
	if (age < -300) {
		if (error) *error = MADQLErrorMake(MADQLErrorInput, @"E_STALE",
										   @"The publication time is in the future; the clock cannot be trusted.",
										   @"result", nil, nil);
		return NO;
	}
	if (age > maximum.doubleValue) {
		if (error) *error = MADQLErrorMake(MADQLErrorInput, @"E_STALE",
										   [NSString stringWithFormat: @"The result is %.0f seconds old; the limit is %@.",
											age, maximum],
										   @"result", nil, nil);
		return NO;
	}
	return YES;
}

static BOOL MADCLICheckVerifiedResultAge(MADCLIContext *context, NSString *executedAt, NSError **error) {
	if (![context.options hasOptionNamed: @"max-age-seconds"]) return YES;
	NSDate *executed = executedAt.length > 0
		? MADPublicationManifestPublishedAt(@{ @"publishedAt": executedAt }) : nil;
	if (executed == nil) {
		if (error) *error = MADQLErrorMake(MADQLErrorInput, @"E_STALE",
										   @"The result has no verified execution time; refresh it.",
										   @"result", nil, nil);
		return NO;
	}
	return MADCLICheckPublicationAge(context, executed, error);
}

/// Acquires an optional trusted verified delivery for `url`.  Returns YES with
/// `provisioned` NO for the ordinary receipt path; returns NO with an error
/// when provisioning exists but was refused.  The caller owns a returned delivery.
static BOOL MADCLIAcquireVerifiedDelivery(MADCLIContext *context,
										  NSURL *url,
										  MADVerifiedResultDelivery * _Nullable * _Nullable deliveryOut,
										  BOOL *provisionedOut,
										  NSError **error) {
	if (deliveryOut != NULL) *deliveryOut = nil;
	if (provisionedOut != NULL) *provisionedOut = NO;
	id<MADCLIVerifiedDeliveryProviding> provider = context.verifiedDeliveryProvider;
	if (provider == nil) return YES;
	NSError *providerError = nil;
	MADVerifiedResultDelivery *delivery = [provider verifiedDeliveryForDocumentAtURL: url error: &providerError];
	if (delivery == nil && providerError == nil) return YES;
	if (provisionedOut != NULL) *provisionedOut = YES;
	if (delivery == nil) {
		if (error != NULL) *error = providerError;
		return NO;
	}
	if (deliveryOut != NULL) *deliveryOut = delivery;
	return YES;
}

#pragma mark - Drivers and types

static NSString *MADCLIDriverToken(MADDatabaseType type) {
	switch (type) {
		case MADDatabaseTypeSqlite3:	return @"sqlite3";
		case MADDatabaseTypeMySQL:		return @"mysql";
		case MADDatabaseTypePostgres:	return @"postgres";
		case MADDatabaseTypeTDS:		return @"sqlserver";
		default:						return @"";
	}
}

static NSString *MADCLIDriverTokenForDatabase(RptqDatabase * _Nullable database) {
	if (database == nil) return @"unknown";
	NSObject <MADConnectionsPropertiesProtocol> *stored =
		(NSObject <MADConnectionsPropertiesProtocol> *)database.ownedByUser;
	NSString *token = nil;
	if (stored != nil && [stored respondsToSelector: @selector(databaseType)]) {
		token = MADCLIDriverToken(stored.databaseType);
	}
	if (token.length == 0) {
		token = MADCLIDriverToken((MADDatabaseType)database.databaseDriverTypeEnum);
	}
	if (token.length == 0) {
		token = [MADQLSourceDescriptor canonicalDriverTokenForToken: database.databaseDriverType];
	}
	return token.length > 0 ? token : @"unknown";
}

/// The stable machine name of a stored data type: "String", "Integer", "Date".
/// Not +dataTypeDisplay:, which is localized.
static NSString *MADCLIStableTypeName(MADDataType type) {
	NSString *name = NSStringFromMADDataType(type);
	static NSString * const prefix = @"MADDataType";
	return [name hasPrefix: prefix] ? [name substringFromIndex: prefix.length] : name;
}

#pragma mark - Document model traversal

static NSArray<RptqQuery *> *MADCLISortedQueries(NSDictionary<NSNumber *, RptqQuery *> *byIdentifier) {
	NSArray<NSNumber *> *keys = [byIdentifier.allKeys sortedArrayUsingSelector: @selector(compare:)];
	NSMutableArray<RptqQuery *> *queries = [NSMutableArray arrayWithCapacity: keys.count];
	for (NSNumber *key in keys) [queries addObject: byIdentifier[key]];
	return queries;
}

static NSArray<RptqQuery *> *MADCLIClosureQueries(RptqQuery *start) {
	NSMutableDictionary<NSNumber *, RptqQuery *> *byIdentifier = [NSMutableDictionary dictionary];
	NSMutableArray<RptqQuery *> *stack = [NSMutableArray arrayWithObject: start];
	while (stack.count > 0) {
		RptqQuery *query = stack.lastObject;
		[stack removeLastObject];
		NSNumber *key = @(query.identifier);
		if (byIdentifier[key] != nil) continue;
		byIdentifier[key] = query;
		for (RptqQueryTable *table in query.hasQueryTables) {
			RptqQuery *upstream = table.upstreamQuery;
			if (upstream != nil) [stack addObject: upstream];
		}
	}
	return MADCLISortedQueries(byIdentifier);
}

static NSArray<RptqQuery *> *MADCLIQueriesInDocument(RptqDocument *model) {
	if (model.rootQuery != nil) {
		NSArray<RptqQuery *> *closure = MADCLIClosureQueries(model.rootQuery);
		// A revision-5 MADQL root has no legacy upstreamQuery edges; every bridge
		// query lives in its database's hasQueries instead.
		if (closure.count > 1 || model.rootQuery.isComposing) return closure;
		NSMutableDictionary<NSNumber *, RptqQuery *> *all = [NSMutableDictionary dictionary];
		for (RptqQuery *query in closure) all[@(query.identifier)] = query;
		BOOL hasOther = NO;
		for (RptqDatabase *database in model.hasDatabaseSchemas) {
			for (RptqQuery *query in database.hasQueries) {
				if (all[@(query.identifier)] == nil) hasOther = YES;
				all[@(query.identifier)] = query;
			}
		}
		if (hasOther) return MADCLISortedQueries(all);
		return closure;
	}
	NSMutableDictionary<NSNumber *, RptqQuery *> *byIdentifier = [NSMutableDictionary dictionary];
	for (RptqDatabase *database in model.hasDatabaseSchemas) {
		for (RptqQuery *query in database.hasQueries) {
			byIdentifier[@(query.identifier)] = query;
		}
	}
	return MADCLISortedQueries(byIdentifier);
}

static RptqQuery * _Nullable MADCLIDefaultQuery(RptqDocument *model) {
	if (model.rootQuery != nil) return model.rootQuery;
	RptqQuery *mainQuery = model.mainQuery;
	if (mainQuery != nil) return mainQuery;
	return model.defaultDatabase.defaultQuery;
}

static NSArray<RptqQuery *> *MADCLILeavesOfQueries(NSArray<RptqQuery *> *queries) {
	NSMutableArray<RptqQuery *> *leaves = [NSMutableArray array];
	for (RptqQuery *query in queries) {
		if ([query isComposing]) continue;
		if (query.inDatabase == nil) continue;
		[leaves addObject: query];
	}
	return leaves;
}

static NSDictionary *MADCLIQueryObject(RptqQuery *query, RptqDocument *model) {
	return @{
		@"id": @(query.identifier),
		@"name": query.name ?: @"",
		@"isRoot": (model.rootQuery == query ? @YES : @NO),
		@"isComposing": ([query isComposing] ? @YES : @NO),
	};
}

static NSArray<NSDictionary *> *MADCLIInputObjects(RptqQuery *query) {
	NSMutableArray<NSDictionary *> *inputs = [NSMutableArray array];
	for (RptqQueryTable *table in query.hasQueryTables) {
		RptqQuery *upstream = table.upstreamQuery;
		if (upstream == nil) continue;
		[inputs addObject: @{
			@"alias": table.alias ?: @"",
			@"queryId": @(upstream.identifier),
			@"name": upstream.name ?: @"",
		}];
	}
	[inputs sortUsingComparator: ^NSComparisonResult(NSDictionary *a, NSDictionary *b) {
		NSComparisonResult byIdentifier = [a[@"queryId"] compare: b[@"queryId"]];
		if (byIdentifier != NSOrderedSame) return byIdentifier;
		return [a[@"alias"] compare: b[@"alias"]];
	}];
	return inputs;
}

static NSArray<NSString *> *MADCLIOutputKeys(RptqQuery *query, NSError * _Nullable * _Nullable error) {
	NSArray<RptqQueryField *> *outputs = [query orderedOutputFieldsWithError: error];
	if (outputs == nil) return nil;
	NSMutableArray<NSString *> *keys = [NSMutableArray arrayWithCapacity: outputs.count];
	for (RptqQueryField *output in outputs) {
		if (output.outputKey.length > 0) [keys addObject: output.outputKey];
	}
	return keys;
}

static NSArray<NSDictionary *> *MADCLIGraphObjects(RptqQuery *node, RptqDocument *model) {
	NSMutableArray<NSDictionary *> *objects = [NSMutableArray array];
	for (RptqQuery *query in MADCLIClosureQueries(node)) {
		[objects addObject: MADCLIQueryObject(query, model)];
	}
	return objects;
}

static void MADCLICountLayout(RptqDocument *model,
							  NSArray<RptqQuery *> *queries,
							  NSUInteger *sectionCount,
							  NSUInteger *elementCount) {
	NSMutableSet<RptqDocumentSection *> *sections = [NSMutableSet set];
	void (^addSection)(RptqDocumentSection *) = ^(RptqDocumentSection *section) {
		if (section != nil) [sections addObject: section];
	};
	addSection(model.hasReportHeaderSection);
	addSection(model.hasReportFooterSection);
	addSection(model.hasPageHeaderSection);
	addSection(model.hasPageFooterSection);
	addSection(model.hasDetailSection);
	for (RptqQuery *query in queries) {
		for (RptqDocumentSection *section in query.hasLayoutSections) addSection(section);
		for (RptqQueryGroup *group in query.hasQueryGroups) {
			for (RptqDocumentSection *section in group.hasSection) addSection(section);
		}
	}
	NSUInteger elements = 0;
	for (RptqDocumentSection *section in sections) {
		for (RptqDocumentSectionRows *row in section.hasRows) {
			elements += row.hasObjects.count;
		}
	}
	if (sectionCount != NULL) *sectionCount = sections.count;
	if (elementCount != NULL) *elementCount = elements;
}

#pragma mark - Query selection

static RptqQuery * _Nullable MADCLIQueryWithIdentifierText(NSString *text,
														   RptqDocument *model,
														   MADCLIOutcome * _Nullable * _Nullable failure) {
	NSScanner *scanner = [NSScanner scannerWithString: text ?: @""];
	long long identifier = 0;
	if (![scanner scanLongLong: &identifier] || !scanner.isAtEnd || identifier <= 0) {
		if (failure != NULL) {
			*failure = MADCLIUsageFailure([NSString stringWithFormat:
				@"--query needs a positive query identifier, got '%@'.", text ?: @""]);
		}
		return nil;
	}
	for (RptqQuery *query in MADCLIQueriesInDocument(model)) {
		if (query.identifier == identifier) return query;
	}
	if (failure != NULL) {
		*failure = MADCLIReferenceFailure([NSString stringWithFormat:
			@"The document has no query with identifier %lld.", identifier]);
	}
	return nil;
}

static RptqQuery * _Nullable MADCLIQueryForOperand(NSString *operand,
												   RptqDocument *model,
												   MADCLIOutcome * _Nullable * _Nullable failure) {
	if ([operand isEqualToString: @"root"]) {
		if (model.rootQuery == nil) {
			if (failure != NULL) *failure = MADCLIReferenceFailure(@"The document has no composition root.");
			return nil;
		}
		return model.rootQuery;
	}

	NSScanner *scanner = [NSScanner scannerWithString: operand];
	long long identifier = 0;
	if ([scanner scanLongLong: &identifier] && scanner.isAtEnd && identifier > 0) {
		for (RptqQuery *query in MADCLIQueriesInDocument(model)) {
			if (query.identifier == identifier) return query;
		}
		if (failure != NULL) {
			*failure = MADCLIReferenceFailure([NSString stringWithFormat:
				@"The document has no query with identifier %lld.", identifier]);
		}
		return nil;
	}

	NSMutableArray<RptqQuery *> *matches = [NSMutableArray array];
	for (RptqQuery *query in MADCLIQueriesInDocument(model)) {
		if (query.name.length > 0 && [query.name isEqualToString: operand]) [matches addObject: query];
	}
	if (matches.count == 1) return matches.firstObject;
	if (failure != NULL) {
		if (matches.count > 1) {
			*failure = MADCLIReferenceFailure([NSString stringWithFormat:
				@"More than one query is named '%@'; select it with --query ID.", operand]);
		} else {
			*failure = MADCLIReferenceFailure([NSString stringWithFormat:
				@"The document has no query named '%@'.", operand]);
		}
	}
	return nil;
}

static RptqQuery * _Nullable MADCLIResolveQuerySelection(MADCLIContext *context,
														 RptqDocument *model,
														 MADCLIOutcome * _Nullable * _Nullable failure) {
	BOOL hasQuery = [context.options hasOptionNamed: @"query"];
	BOOL hasRoot = [context.options hasOptionNamed: @"root"];
	NSString *operand = context.operands.count > 1 ? context.operands[1] : nil;

	if (hasQuery && hasRoot) {
		if (failure != NULL) *failure = MADCLIUsageFailure(@"--query and --root are mutually exclusive.");
		return nil;
	}
	if (operand.length > 0 && (hasQuery || hasRoot)) {
		if (failure != NULL) *failure = MADCLIUsageFailure(@"A NODE operand and --query/--root are mutually exclusive.");
		return nil;
	}
	if (hasQuery) {
		return MADCLIQueryWithIdentifierText([context.options stringForOptionNamed: @"query"], model, failure);
	}
	if (hasRoot) {
		if (model.rootQuery == nil) {
			if (failure != NULL) *failure = MADCLIReferenceFailure(@"The document has no composition root.");
			return nil;
		}
		return model.rootQuery;
	}
	if (operand.length > 0) return MADCLIQueryForOperand(operand, model, failure);

	RptqQuery *defaultQuery = MADCLIDefaultQuery(model);
	if (defaultQuery == nil) {
		if (failure != NULL) *failure = MADCLIReferenceFailure(@"The document has no query.");
		return nil;
	}
	return defaultQuery;
}

#pragma mark - Document opening and caches

static BOOL MADCLIDocumentIsHeadless(id <MADDocumentDataProtocol> document) {
	Class headlessClass = NSClassFromString(@"MADHeadlessDocument");
	return headlessClass != Nil && [document isKindOfClass: headlessClass];
}

/// A headless document opens its store but not its row cache; the app's MADocument
/// loads it during -openWithCompletionHandler:.  A non-nil current result means a
/// refresh already established the generation, so the cache is not reloaded over it.
static void MADCLILoadPublishedCacheIfNeeded(id <MADDocumentDataProtocol> document) {
	if (document.currentResult != nil) return;
	if (MADCLIDocumentIsHeadless(document)) [document resetCache];
}

static NSString * _Nullable MADCLIPublicationTime(MADDataResult *result) {
	NSURL *mapURL = result.columnMapURL;
	if (mapURL != nil && result.identifier.length > 0) {
		NSURL *manifestURL = [[mapURL URLByDeletingLastPathComponent] URLByAppendingPathComponent: [MADURLFactory publicationManifestFileName]];
		NSData *data = MADFileSystemReadDataAtPath(manifestURL.path, NULL);
		if (data != nil) {
			id object = [NSJSONSerialization JSONObjectWithData: data options: 0 error: NULL];
			if ([object isKindOfClass: [NSDictionary class]]) {
				NSDictionary *manifest = object;
				id rootGeneration = manifest[@"generation"];
				NSDictionary *entry = [rootGeneration isKindOfClass: [NSString class]] &&
					[rootGeneration isEqualToString: result.identifier] ? manifest : nil;
				if (entry == nil) {
					NSDictionary *nodes = manifest[@"nodes"];
					if ([nodes isKindOfClass: [NSDictionary class]]) {
						for (NSString *key in nodes) {
							id node = nodes[key];
							if (![node isKindOfClass: [NSDictionary class]]) continue;
							id token = node[@"generation"];
							if ([token isKindOfClass: [NSString class]] &&
								[token isEqualToString: result.identifier]) {
								entry = node;
								break;
							}
						}
					}
				}
				NSDate *published = entry != nil ? MADCLIManifestPublishedAt(manifest) : nil;
				if (published != nil) return [MADReportExportSource stringForDate: published];
			}
		}
	}
	NSURL *url = result.rowDatabaseURL ?: result.columnMapURL;
	if (url == nil) return nil;
	NSDictionary *attributes = MADFileSystemAttributesAtPath(url.path);
	NSDate *date = attributes[NSFileModificationDate];
	return date != nil ? [MADReportExportSource stringForDate: date] : nil;
}

static NSDictionary *MADCLIGenerationObject(MADDataResult *result) {
	NSMutableDictionary *object = [NSMutableDictionary dictionary];
	object[@"generation"] = result.identifier ?: @"";
	object[@"rowCount"] = @(result.numberOfRows);
	NSString *published = MADCLIPublicationTime(result);
	object[@"publishedAt"] = published ?: [NSNull null];
	return object;
}

static NSDictionary *MADCLICacheObject(id <MADDocumentDataProtocol> document, NSError *diagnosticError, NSString *structure) {
	MADDataResult *result = document.currentResult;
	NSString *path = document.urlDataTableCache.path;
	if (result == nil) {
		NSMutableDictionary *object = [@{ @"available": @NO, @"path": path ?: [NSNull null] } mutableCopy];
		if (diagnosticError != nil) {
			object[@"detail"] = MADCLIErrorText(diagnosticError) ?: @"";
		}
		NSString *state = structure.length > 0 ? structure : (diagnosticError != nil ? @"invalid" : @"none");
		object[@"verification"] = MADCLIVerificationObject(state, NO);
		return object;
	}
	NSMutableDictionary *object = [MADCLIGenerationObject(result) mutableCopy];
	object[@"available"] = @YES;
	object[@"path"] = path ?: [NSNull null];
	object[@"verification"] = MADCLIVerificationObject(structure.length > 0 ? structure : @"legacy", NO);
	return object;
}

static NSString *MADCLICacheText(id <MADDocumentDataProtocol> document, NSError *diagnosticError) {
	MADDataResult *result = document.currentResult;
	if (result == nil) {
		if (diagnosticError != nil) {
			return [NSString stringWithFormat: @"  cache       unavailable (%@)\n", MADCLIErrorText(diagnosticError)];
		}
		return @"  cache       none (the document has not been refreshed here)\n";
	}
	NSString *published = MADCLIPublicationTime(result) ?: @"(unknown time)";
	return [NSString stringWithFormat: @"  cache       generation %@, %lu rows, published %@\n",
			result.identifier ?: @"?", (unsigned long)result.numberOfRows, published];
}

static MADCLIDocument * _Nullable MADCLIOpenDocument(MADCLIContext *context,
													 NSURL *url,
													 MADCLIOutcome * _Nullable * _Nullable failure) {
	NSError *error = nil;
	MADCLIDocument *document = [MADCLIDocument documentWithURL: url error: &error];
	if (document == nil) {
		if (failure != NULL) *failure = MADCLIOutcomeForFailure(error, @"E_INPUT", @"open");
		return nil;
	}
	// A readable archive can still hold a store the engine rejects.  Touch the
	// model behind the same guard the public boundary uses, so a malformed
	// document is an E_INPUT result rather than an uncaught exception.
	@try {
		if (document.document.activeDocumentModel == nil) {
			if (failure != NULL) *failure = MADCLIOutcomeForFailure(
				MADQLErrorMake(MADQLErrorInput, @"E_INPUT", @"The document has no readable store.", @"open", nil, nil),
				@"E_INPUT", @"open");
			return nil;
		}
	} @catch (NSException *exception) {
		if (failure != NULL) *failure = MADCLIOutcomeForFailure(
			MADQLErrorMake(MADQLErrorInput, @"E_INPUT",
						   [NSString stringWithFormat: @"The document store could not be read: %@", exception.reason ?: exception.name],
						   @"open", nil, nil),
			@"E_INPUT", @"open");
		return nil;
	}
	#if defined(MAD_TEST_HOOKS)
	MADCLIAttachReceiptV3WriterConfiguration(context.verifiedDeliveryProvider, document.document, url);
	#endif
	return document;
}

static NSURL *MADCLIDocumentURL(MADCLIContext *context) {
	return [NSURL fileURLWithPath: [context resolvePath: context.operands.firstObject]];
}

#pragma mark - Sources and credentials

@interface MADCLIDocumentSources : NSObject
@property (copy, nonatomic) NSArray<RptqQuery *> *leaves;
@property (copy, nonatomic) NSDictionary<NSNumber *, NSString *> *nameForQuery;
@property (strong, nonatomic) NSMutableDictionary<NSString *, MADQLSourceDescriptor *> *descriptors;
@property (nonatomic) BOOL composed;
@end

@implementation MADCLIDocumentSources
@end

static NSString *MADCLISourceNameForLeaf(RptqQuery *query, BOOL composed, NSString *basename, NSUInteger leafCount) {
	if (!composed && leafCount == 1) return basename;
	if (query.name.length > 0) return query.name;
	return basename;
}

static MADQLSourceDescriptor * _Nullable MADCLISourceDescriptorForDatabase(NSString *name,
																		   RptqDatabase * _Nullable database,
																		   NSURL *documentURL,
																		   NSError * _Nullable * _Nullable error) {
	if (database == nil) {
		if (error != NULL) *error = MADCLISourceError([NSString stringWithFormat:
			@"The query '%@' has no source database.", name]);
		return nil;
	}
	NSObject <MADConnectionsPropertiesProtocol> *stored =
		(NSObject <MADConnectionsPropertiesProtocol> *)database.ownedByUser;
	if (stored == nil) {
		if (error != NULL) *error = MADCLISourceError([NSString stringWithFormat:
			@"The source '%@' has no stored endpoint.", name]);
		return nil;
	}
	NSString *driver = MADCLIDriverTokenForDatabase(database);
	if ([driver isEqualToString: @"sqlite3"]) {
		NSURL *fileURL = [MADDatabaseConnectionSqlite3 resolvedDatabaseURLForCredentials: stored
																			 documentURL: documentURL];
		if (fileURL == nil) {
			if (error != NULL) *error = MADCLISourceError([NSString stringWithFormat:
				@"The SQLite source '%@' has no resolvable file.", name]);
			return nil;
		}
		return [[MADQLSourceDescriptor alloc] initWithLogicalName: name
													  driverToken: @"sqlite3"
															 host: nil
															 port: 0
														 database: nil
														 instance: nil
														 filePath: fileURL.path];
	}
	if ([driver isEqualToString: @"unknown"]) {
		if (error != NULL) *error = MADCLIUnsupportedError([NSString stringWithFormat:
			@"The source '%@' is not a driver this build knows.", name]);
		return nil;
	}
	if (stored.host.length == 0) {
		if (error != NULL) *error = MADCLISourceError([NSString stringWithFormat:
			@"The source '%@' has no host.", name]);
		return nil;
	}
	NSInteger port = stored.port;
	if (port <= 0) port = [MADQLSourceDescriptor defaultPortForDriverToken: driver];
	NSString *instance = [driver isEqualToString: @"sqlserver"] ? stored.server : nil;
	if (instance.length > 0 && [instance isEqualToString: stored.host]) instance = nil;
	return [[MADQLSourceDescriptor alloc] initWithLogicalName: name
												  driverToken: driver
														 host: stored.host
														 port: port
													 database: stored.database
													 instance: instance
													 filePath: nil];
}

/// `refresh`'s per-invocation endpoint overrides.  The flags describe one
/// disposable connection, so they neither replace the document's stored endpoint
/// nor a service-map binding: a credential whose binding pins the old endpoint
/// still fails closed, which is what makes the override safe to hand a script.
static BOOL MADCLIApplyRefreshOverrides(MADCLIContext *context,
										id <MADDocumentDataProtocol> document,
										RptqDocument *model,
										MADCLIDocumentSources *sources,
										MADCLIOutcome * _Nullable * _Nullable failure) {
	BOOL hasHost = [context.options hasOptionNamed: @"host"];
	BOOL hasPort = [context.options hasOptionNamed: @"port"];
	BOOL hasDatabase = [context.options hasOptionNamed: @"database"];
	BOOL hasSource = [context.options hasOptionNamed: @"source"];
	BOOL hasTransport = [context.options hasOptionNamed: @"transport"] ||
		[context.options hasOptionNamed: @"server-name"] ||
		[context.options hasOptionNamed: @"trust"] ||
		[context.options hasOptionNamed: @"ca"];
	if (!hasHost && !hasPort && !hasDatabase) {
		if (hasSource && !hasTransport) {
			if (failure != NULL) *failure = MADCLIUsageFailure(
				@"--source names the source that --host, --port or --database changes.");
			return NO;
		}
		return YES;
	}

	NSString *host = hasHost ? [context.options stringForOptionNamed: @"host"] : nil;
	if (hasHost && host.length == 0) {
		if (failure != NULL) *failure = MADCLIUsageFailure(@"--host needs a value.");
		return NO;
	}
	NSString *database = hasDatabase ? [context.options stringForOptionNamed: @"database"] : nil;
	if (hasDatabase && database.length == 0) {
		if (failure != NULL) *failure = MADCLIUsageFailure(@"--database needs a value.");
		return NO;
	}
	NSInteger port = 0;
	if (hasPort) {
		NSString *text = [context.options stringForOptionNamed: @"port"];
		NSScanner *scanner = [NSScanner scannerWithString: text ?: @""];
		NSInteger parsed = 0;
		if (![scanner scanInteger: &parsed] || !scanner.isAtEnd || parsed < 1 || parsed > 65535) {
			if (failure != NULL) *failure = MADCLIUsageFailure(@"--port needs a number from 1 to 65535.");
			return NO;
		}
		port = parsed;
	}

	RptqQuery *target = nil;
	NSString *sourceName = hasSource ? [context.options stringForOptionNamed: @"source"] : nil;
	if (sourceName.length > 0) {
		for (RptqQuery *leaf in sources.leaves) {
			NSString *identifier = [NSString stringWithFormat: @"%lld", (long long)leaf.identifier];
			if ([identifier isEqualToString: sourceName] || [leaf.name isEqualToString: sourceName]) {
				target = leaf;
				break;
			}
		}
		if (target == nil) {
			if (failure != NULL) *failure = MADCLIReferenceFailure([NSString stringWithFormat:
				@"No source named '%@'.", sourceName]);
			return NO;
		}
	} else if (sources.leaves.count == 1) {
		target = sources.leaves.firstObject;
	} else if (sources.leaves.count == 0) {
		if (failure != NULL) *failure = MADCLIReferenceFailure(@"The document has no source to reconnect.");
		return NO;
	} else {
		if (failure != NULL) *failure = MADCLIUsageFailure(
			@"A composed document has several sources; name one with --source.");
		return NO;
	}

	RptqDatabase *rptqDatabase = target.inDatabase;
	// A page can share one database row between several leaf queries.  Writing an
	// override into that row would also redirect the siblings' connections while
	// their bindings still pin the old endpoint -- the very leak endpoint pinning
	// exists to prevent.  Refuse rather than mutate a shared definition.
	for (RptqQuery *sibling in sources.leaves) {
		if (sibling == target) continue;
		RptqDatabase *siblingDatabase = sibling.inDatabase;
		if (siblingDatabase != nil &&
			(siblingDatabase == rptqDatabase || siblingDatabase.identifier == rptqDatabase.identifier)) {
			if (failure != NULL) *failure = MADCLIUsageFailure([NSString stringWithFormat:
				@"The source '%@' shares its database definition with '%@'; per-source endpoint overrides need separate database definitions.",
				target.name ?: sourceName ?: @"?", sibling.name ?: @"?"]);
			return NO;
		}
	}
	NSObject <MADConnectionsPropertiesProtocol> *stored =
		(NSObject <MADConnectionsPropertiesProtocol> *)rptqDatabase.ownedByUser;
	if (stored == nil) {
		if (failure != NULL) *failure = MADCLIOutcomeForFailure(
			MADCLISourceError([NSString stringWithFormat: @"The source '%@' has no stored endpoint.",
							   target.name ?: sourceName ?: @"?"]),
			@"E_SOURCE", @"bind");
		return NO;
	}
	NSString *driver = MADCLIDriverTokenForDatabase(rptqDatabase);
	if ([driver isEqualToString: @"sqlite3"]) {
		if (failure != NULL) *failure = MADCLIUsageFailure(
			@"--host, --port and --database apply to server sources, not SQLite files.");
		return NO;
	}
	if ([driver isEqualToString: @"unknown"]) {
		if (failure != NULL) *failure = MADCLIOutcomeForFailure(
			MADCLIUnsupportedError(@"The source is not a driver this build knows."),
			@"E_UNSUPPORTED", @"bind");
		return NO;
	}

	NSString *oldHost = stored.host;
	NSString *newHost = hasHost ? host : oldHost;
	if (newHost.length == 0) {
		if (failure != NULL) *failure = MADCLIOutcomeForFailure(
			MADCLISourceError(@"The source has no host; give one with --host."),
			@"E_SOURCE", @"bind");
		return NO;
	}
	NSInteger newPort = hasPort ? port : stored.port;
	if (newPort <= 0) newPort = [MADQLSourceDescriptor defaultPortForDriverToken: driver];
	NSString *newDatabase = hasDatabase ? database : stored.database;
	NSString *server = stored.server;
	if ([driver isEqualToString: @"sqlserver"] &&
		(server.length == 0 || [server isEqualToString: oldHost])) {
		server = newHost;
	}

	MADDatabaseConnection *connection = nil;
	if ([driver isEqualToString: @"mysql"]) {
		connection = [[MADDatabaseConnectionMySql alloc] initWithHost: newHost
															 database: newDatabase ?: @""
															  andPort: newPort];
	} else if ([driver isEqualToString: @"postgres"]) {
		connection = [[MADDatabaseConnectionPostgres alloc] initWithHost: newHost
																database: newDatabase ?: @""
																 andPort: newPort];
	} else {
		connection = [[MADDatabaseConnectionSQLServer alloc] initWithHost: newHost
																  server: server ?: newHost
																database: newDatabase ?: @""
																 andPort: newPort];
	}

	// The override is session-only: it changes the connection this run uses and
	// never the stored definition.  A document that cannot hold one is refused
	// rather than silently reconnecting its persisted source.
	if (![document conformsToProtocol: @protocol(MADDocumentSessionConnectionConfiguration)]) {
		if (failure != NULL) *failure = MADCLIOutcomeForFailure(
			MADCLIUnsupportedError(@"This document type cannot take a session-only endpoint override."),
			@"E_UNSUPPORTED", @"bind");
		return NO;
	}
	int64_t overrideIdentifier = model.rootQuery != nil ? target.identifier : 0;
	[(id <MADDocumentSessionConnectionConfiguration>)document setSessionConnection: connection
															   forQueryIdentifier: overrideIdentifier];

	NSString *logicalName = sources.nameForQuery[@(target.identifier)];
	if (logicalName.length > 0) {
		NSString *instance = ([driver isEqualToString: @"sqlserver"] &&
							 ![server isEqualToString: newHost]) ? server : nil;
		sources.descriptors[logicalName] =
			[[MADQLSourceDescriptor alloc] initWithLogicalName: logicalName
													driverToken: driver
														   host: newHost
														   port: newPort
													   database: newDatabase
													   instance: instance
													   filePath: nil];
	}
	return YES;
}

static MADCLIDocumentSources * _Nullable MADCLIDocumentSourcesForModel(RptqDocument *model,
																	   NSURL *documentURL,
																	   NSError * _Nullable * _Nullable error) {
	MADCLIDocumentSources *sources = [[MADCLIDocumentSources alloc] init];
	sources.composed = model.rootQuery != nil;
	NSString *basename = documentURL.lastPathComponent.stringByDeletingPathExtension ?: @"document";

	NSArray<RptqQuery *> *leaves = MADCLILeavesOfQueries(MADCLIQueriesInDocument(model));
	NSMutableDictionary<NSNumber *, NSString *> *nameForQuery = [NSMutableDictionary dictionary];
	NSMutableDictionary<NSString *, MADQLSourceDescriptor *> *descriptors = [NSMutableDictionary dictionary];
	NSMutableSet<NSString *> *usedNames = [NSMutableSet set];

	for (RptqQuery *query in leaves) {
		NSString *name = MADCLISourceNameForLeaf(query, sources.composed, basename, leaves.count);
		if (name.length == 0) name = [NSString stringWithFormat: @"query-%lld", (long long)query.identifier];
		if ([usedNames containsObject: name]) {
			name = [name stringByAppendingFormat: @"-%lld", (long long)query.identifier];
		}
		[usedNames addObject: name];

		NSError *descriptorError = nil;
		MADQLSourceDescriptor *descriptor = MADCLISourceDescriptorForDatabase(name, query.inDatabase,
																			  documentURL, &descriptorError);
		if (descriptor == nil) {
			if (error != NULL) *error = descriptorError;
			return nil;
		}
		nameForQuery[@(query.identifier)] = name;
		descriptors[name] = descriptor;
	}

	sources.leaves = leaves;
	sources.nameForQuery = nameForQuery;
	sources.descriptors = descriptors;
	return sources;
}


/// Source descriptors for a revision-5 MADQL document: one logical source row
/// per stored source symbol, with a representative bridge query per source so
/// the existing credential, endpoint-override and transport plumbing (which are
/// keyed by query identifier) can address every source.
static MADCLIDocumentSources * _Nullable MADCLIDocumentSourcesForMADQLDocument(id<MADDocumentDataProtocol> document,
																			  RptqDocument *model,
																			  NSURL *documentURL,
																			  NSError **error) {
	MADStore *store = document.storeContext.store;
	MADQLDocumentStoredProgram *program = [MADQLDocumentPersistence readProgramFromStore: store error: error];
	if (program == nil) return nil;
	NSDictionary<NSString *, MADQLSourceDescriptor *> *descriptors =
		[MADQLDocumentAuthoring sourceDescriptorsForModel: model
												 sources: program.sources
											 documentURL: documentURL
												   error: error];
	if (descriptors == nil) return nil;
	NSArray<RptqQuery *> *leaves = nil;
	NSDictionary<NSString *, NSNumber *> *nameForQuery =
		MADCLIQueryIdentifiersForMADQLSources(document, program, &leaves, error);
	if (nameForQuery == nil) return nil;
	MADCLIDocumentSources *sources = [[MADCLIDocumentSources alloc] init];
	sources.composed = YES;
	sources.descriptors = [descriptors mutableCopy];
	sources.nameForQuery = nameForQuery;
	sources.leaves = leaves;
	return sources;
}

static MADCLIDocumentSources * _Nullable MADCLIDocumentSourcesForDocument(id<MADDocumentDataProtocol> document,
																		   RptqDocument *model,
																		   NSURL *documentURL,
																		   NSError **error) {
	if (document.storeContext.store.isMADQLStore) {
		return MADCLIDocumentSourcesForMADQLDocument(document, model, documentURL, error);
	}
	return MADCLIDocumentSourcesForModel(model, documentURL, error);
}

static NSDictionary<NSString *, MADCredential *> * _Nullable
MADCLIResolveDocumentCredentials(MADCLIContext *context,
								 MADCLIDocumentSources *sources,
								 NSURL *documentURL,
								 NSError * _Nullable * _Nullable error) {
	MADCLICredentialRequest *request = [[MADCLICredentialRequest alloc] init];
	NSMutableDictionary<NSString *, MADQLSourceDescriptor *> *passwordSources = [NSMutableDictionary dictionary];
	for (NSString *name in sources.descriptors) {
		MADQLSourceDescriptor *source = sources.descriptors[name];
		if (source.requiresCredentials) passwordSources[name] = source;
	}
	request.sources = passwordSources;
	request.kind = MADCLICredentialContextKindDocument;
	request.canonicalPath = MADCLICanonicalExistingPath(documentURL.path);
	NSMutableDictionary<NSString *, NSNumber *> *identifiers = [NSMutableDictionary dictionary];
	for (NSNumber *identifier in sources.nameForQuery) {
		identifiers[sources.nameForQuery[identifier]] = identifier;
	}
	request.queryIdentifiers = identifiers;

	if (!MADCLIApplyAuthOptions(context, request, error)) return nil;
	return MADCLIResolveSourceCredentials(context, request, error);
}

/// The CLI owns the managed transport policy; the document's portable credential
/// row does not carry it.  Install the policy for this refresh only, before the
/// engine builds its connections.
static BOOL MADCLIApplyTransportConfigurations(id <MADDocumentDataProtocol> document,
											   MADCLIDocumentSources *sources,
											   NSError **error) {
	if (![document respondsToSelector: @selector(setTransportConfiguration:forQueryIdentifier:)]) {
		for (RptqQuery *leaf in sources.leaves) {
			MADQLSourceDescriptor *source = sources.descriptors[sources.nameForQuery[@(leaf.identifier)]];
			if (source != nil && !source.isSQLite) {
				if (error) *error = MADQLErrorMake(MADQLErrorUnsupported, @"E_UNSUPPORTED",
												   @"This document type cannot apply a transport policy; use a headless document build for a network refresh.",
												   @"bind", source.logicalName, nil);
				return NO;
			}
		}
		return YES;
	}
	for (RptqQuery *leaf in sources.leaves) {
		NSString *name = sources.nameForQuery[@(leaf.identifier)];
		MADQLSourceDescriptor *source = sources.descriptors[name];
		if (source == nil || source.isSQLite) continue;
		NSMutableDictionary<NSString *, id> *configuration = [NSMutableDictionary dictionary];
		configuration[@"mode"] = source.transportMode ?: @"verify-full";
		if (source.transportServerName.length > 0) configuration[@"serverName"] = source.transportServerName;
		if (source.transportTrustPolicy.length > 0) configuration[@"trust"] = source.transportTrustPolicy;
		if (source.transportCAPath.length > 0) {
			configuration[@"ca"] = source.transportCAPath;
			configuration[@"caSha256"] = source.transportCAAnchorSha256;
		}
		[(id<MADDocumentTransportConfiguration>)document setTransportConfiguration: configuration
															   forQueryIdentifier: leaf.identifier];
	}
	// A standard document refreshes through one long-lived database, not the
	// per-leaf plan the composed path builds.  Install the same policy on that
	// connection now; the engine's composed path applies it per leaf itself.
	if (!sources.composed && sources.leaves.count > 0) {
		RptqQuery *leaf = sources.leaves.firstObject;
		NSDictionary<NSString *, id> *configuration =
			[(id<MADDocumentTransportConfiguration>)document transportConfigurationForQueryIdentifier: leaf.identifier];
		MADDatabaseConnection *connection = document.database.databaseConnection;
		if (configuration.count > 0 &&
			[connection conformsToProtocol: @protocol(MADDatabaseTransportConfiguration)]) {
			id<MADDatabaseTransportConfiguration> transport = (id)connection;
			transport.transportMode = configuration[@"mode"];
			transport.transportServerName = configuration[@"serverName"];
			transport.transportTrustPolicy = configuration[@"trust"];
			transport.transportCAPath = configuration[@"ca"];
			transport.transportCAContentSha256 = configuration[@"caSha256"];
		}
	}
	return YES;
}

/// Applies `--transport` and its companions to the same source selection the
/// endpoint overrides use.  The credential endpoint comparison later in the
/// refresh sees the resulting policy, so a saved binding that pins another
/// policy fails closed instead of being weakened by this invocation's flags.
static BOOL MADCLIApplyDocumentTransportOverrides(MADCLIContext *context,
												  MADCLIDocumentSources *sources,
												  MADCLIOutcome * _Nullable * _Nullable failure) {
	BOOL hasOverride = [context.options hasOptionNamed: @"transport"] ||
		[context.options hasOptionNamed: @"server-name"] ||
		[context.options hasOptionNamed: @"trust"] ||
		[context.options hasOptionNamed: @"ca"];
	if (!hasOverride) return YES;

	NSArray<NSString *> *names = nil;
	NSString *sourceName = [context.options stringForOptionNamed: @"source"];
	if (sourceName.length > 0) {
		RptqQuery *target = nil;
		for (RptqQuery *leaf in sources.leaves) {
			NSString *identifier = [NSString stringWithFormat: @"%lld", (long long)leaf.identifier];
			if ([identifier isEqualToString: sourceName] || [leaf.name isEqualToString: sourceName]) {
				target = leaf;
				break;
			}
		}
		NSString *logicalName = target != nil ? sources.nameForQuery[@(target.identifier)] : nil;
		if (logicalName.length == 0) {
			if (failure != NULL) *failure = MADCLIReferenceFailure([NSString stringWithFormat:
				@"No source named '%@'.", sourceName]);
			return NO;
		}
		names = @[ logicalName ];
	}

	NSMutableDictionary<NSString *, MADQLSourceDescriptor *> *descriptors =
		[sources.descriptors mutableCopy];
	NSError *transportError = nil;
	if (!MADCLIApplyTransportOverrides(context, descriptors, names, &transportError)) {
		if (failure != NULL) *failure = MADCLIOutcomeForFailure(transportError ?: MADCLIUsageError(
			@"The transport override is invalid."), @"E_USAGE", @"bind");
		return NO;
	}
	sources.descriptors = descriptors;
	return YES;
}

/// YES when this invocation's execution differs from the document's saved
/// definition: a session endpoint or transport override is in force.  Such a
/// result stays in a session cache and never replaces the saved publication.
static BOOL MADCLIUsesSessionExecution(MADCLIContext *context) {
	// --rows is a preview limit, not the report's full result: publishing it
	// would label a truncated row set as the document's generation.  It stays
	// in the session cache like an endpoint override.
	for (NSString *option in @[ @"host", @"port", @"database", @"transport",
								@"server-name", @"trust", @"ca", @"rows" ]) {
		if ([context.options hasOptionNamed: option]) return YES;
	}
	return NO;
}

static BOOL MADCLIRefreshDocument(MADCLIContext *context,
								  MADCLIDocument *document,
								  MADCLIDocumentSources *sources,
								  NSURL *documentURL,
								  NSError * _Nullable * _Nullable error) {
	BOOL isMADQL = document.document.storeContext.store.isMADQLStore;
	NSDictionary<NSString *, id> *parameterValues = nil;
	MADQLExecutionOptions *executionOptions = nil;
	if (isMADQL) {
		MADQLDocumentStoredProgram *program = [MADQLDocumentPersistence readProgramFromStore:
			document.document.storeContext.store error: error];
		if (program == nil) return NO;
		if (!MADCLIValidateParameterOptionsForStatement(context, program.statement, YES, &parameterValues, error)) return NO;
		executionOptions = [[MADQLExecutionOptions alloc] init];
		if ([context.options hasOptionNamed: @"timeout-ms"]) {
			NSError *optionError = nil;
			NSNumber *timeout = [context.options integerForOptionNamed: @"timeout-ms" minimum: 1 maximum: NSIntegerMax error: &optionError];
			if (timeout == nil) { if (error) *error = optionError; return NO; }
			executionOptions.timeout = timeout.doubleValue / 1000.0;
		}
		if ([context.options hasOptionNamed: @"max-rows"]) {
			NSError *optionError = nil;
			NSNumber *rowsLimit = [context.options integerForOptionNamed: @"max-rows" minimum: 1 maximum: NSIntegerMax error: &optionError];
			if (rowsLimit == nil) { if (error) *error = optionError; return NO; }
			executionOptions.maximumRows = rowsLimit.unsignedIntegerValue;
		}
		if ([context.options hasOptionNamed: @"max-bytes"]) {
			NSError *optionError = nil;
			NSNumber *bytesLimit = [context.options integerForOptionNamed: @"max-bytes" minimum: 1 maximum: NSIntegerMax error: &optionError];
			if (bytesLimit == nil) { if (error) *error = optionError; return NO; }
			executionOptions.maximumBytes = (unsigned long long)bytesLimit.unsignedLongLongValue;
		}
		if ([context.options hasOptionNamed: @"max-temp-bytes"]) {
			NSError *optionError = nil;
			NSNumber *tempLimit = [context.options integerForOptionNamed: @"max-temp-bytes" minimum: 1 maximum: NSIntegerMax error: &optionError];
			if (tempLimit == nil) { if (error) *error = optionError; return NO; }
			executionOptions.maximumTemporaryBytes = (unsigned long long)tempLimit.unsignedLongLongValue;
		}
	} else if ([context.options hasOptionNamed: @"param"] || [context.options hasOptionNamed: @"params"]) {
		if (error) *error = MADQLErrorMake(MADQLErrorInput, @"E_USAGE",
			@"This document declares no parameters; omit --param and --params.", @"bind", nil, nil);
		return NO;
	}
	NSError *transportError = nil;
	if (!MADCLIApplyTransportConfigurations(document.document, sources, &transportError)) {
		if (error) *error = transportError;
		return NO;
	}
	NSDictionary<NSString *, MADCredential *> *credentials =
		MADCLIResolveDocumentCredentials(context, sources, documentURL, error);
	if (credentials == nil) return NO;

	NSMutableDictionary<NSNumber *, MADCredential *> *byIdentifier = [NSMutableDictionary dictionary];
	for (NSNumber *identifier in sources.nameForQuery) {
		MADCredential *credential = credentials[sources.nameForQuery[identifier]];
		if (credential != nil) byIdentifier[identifier] = credential;
	}
	MADCredential *single = nil;
	if (!sources.composed && sources.leaves.count == 1) {
		RptqQuery *leaf = sources.leaves.firstObject;
		single = credentials[sources.nameForQuery[@(leaf.identifier)]];
	}
	MADCLIRefreshPublication mode = MADCLIUsesSessionExecution(context)
		? MADCLIRefreshPublicationSession : MADCLIRefreshPublicationPublish;
	if (mode == MADCLIRefreshPublicationSession) {
		NSError *sessionError = nil;
		if (MADCLICreateSessionCache(document.document, &sessionError) == nil) {
			if (error) *error = sessionError;
			return NO;
		}
	}
	if (getenv("MAD_CLI_TEST_FAIL_REFRESH") != NULL) {
		if (error) *error = MADQLErrorMake(MADQLErrorInput, @"E_SOURCE",
										   @"Injected refresh failure.", @"refresh", nil, nil);
		return NO;
	}
	return MADCLIRefreshWithReceipt(document.document, mode, ^BOOL(NSError **refreshError) {
		if (isMADQL) {
			id<MADQLSourceConnectionProvider> provider =
				MADCLIQueryProviderCreate(sources.descriptors, credentials ?: @{});
			return [MADQLDocumentRefresh refreshDocument: document.document
											 documentURL: documentURL
											 descriptors: sources.descriptors
												provider: provider
										 parameterValues: parameterValues.count > 0 ? parameterValues : nil
										  executionOptions: executionOptions
												traceOut: NULL
												   error: refreshError];
		}
		return [document refreshWithCredentials: single sourceCredentials: byIdentifier error: refreshError];
	}, error);
}

/// Walks the driver error chain for the transport classification.  A driver
/// that cannot enforce the requested policy marks it explicitly; the remaining
/// failures are classified by the detail the adapter preserved.
static BOOL MADCLIErrorIsTransport(NSError *error, BOOL *unsupported) {
	NSError *current = error;
	for (NSUInteger depth = 0; current != nil && depth < 4; depth++) {
		if ([current.userInfo[MADDatabaseTransportUnsupportedErrorKey] boolValue]) {
			if (unsupported) *unsupported = YES;
			return YES;
		}
		if (([current.domain hasSuffix: @"MADTds"] ||
			 [current.domain hasSuffix: @"MTDatabaseTds"]) && current.code == 3) {
			if (unsupported) *unsupported = YES;
			return YES;
		}
		// MariaDB reports every TLS failure -- an untrusted chain, a hostname
		// mismatch, a refused cipher -- as CR_SSL_CONNECTION_ERROR (2026); its
		// text does not always say which.
		if ([current.domain isEqualToString: @"MADDatabaseMySQL"] &&
			current.code == 2026) {
			return YES;
		}
		NSString *detail = current.userInfo[NSLocalizedFailureReasonErrorKey]
			?: current.localizedFailureReason
			?: current.localizedDescription
			?: @"";
		NSString *lower = detail.lowercaseString;
		if ([lower rangeOfString: @"tls"].location != NSNotFound ||
			[lower rangeOfString: @"ssl"].location != NSNotFound ||
			[lower rangeOfString: @"certificate"].location != NSNotFound ||
			[lower rangeOfString: @"handshake"].location != NSNotFound) {
			return YES;
		}
		id nested = current.userInfo[NSUnderlyingErrorKey];
		current = [nested isKindOfClass: [NSError class]] ? nested : nil;
	}
	return NO;
}

/// The refresh operation's own error domain is private to MADOperationRefresh.m;
/// the credential code is the one its missing-credential path reports.
static MADCLICommandError *MADCLIRefreshError(NSError * _Nullable error,
											  MADCLIDocumentSources * _Nullable sources) {
	MADCLICommandError *typed = MADCLIErrorFromNSError(error, @"E_SOURCE");
	if (error != nil) {
		if (![error.domain isEqualToString: MADQLErrorDomain]) typed.message = MADCLIErrorText(error);
		id sourceName = error.userInfo[MADOperationRefreshSourceNameKey];
		if ([sourceName isKindOfClass: [NSString class]]) typed.sourceName = sourceName;
		id queryId = error.userInfo[MADOperationRefreshSourceQueryIdentifierKey];
		if ([queryId isKindOfClass: [NSNumber class]]) typed.queryId = queryId;
		if ([error.domain hasSuffix: @"operation.refresh"] && error.code == 3) {
			typed.code = @"E_CREDENTIAL";
			if (typed.reason.length == 0) typed.reason = @"missing";
		}
		BOOL unsupported = NO;
		if (MADCLIErrorIsTransport(error, &unsupported)) {
			typed.reason = @"transport";
			if (unsupported) typed.code = @"E_UNSUPPORTED";
		}
		if ([error.userInfo[@"code"] isKindOfClass: [NSString class]]) {
			typed.code = error.userInfo[@"code"];
			if ([typed.code isEqualToString: @"E_UNREPRESENTABLE"]) {
				id reason = error.userInfo[@"reason"];
				typed.reason = [reason isKindOfClass: [NSString class]] && [reason length] > 0 ? reason : @"non_finite";
			}
		}
		if (typed.sourceName.length == 0 && sources.leaves.count == 1) {
			RptqQuery *leaf = sources.leaves.firstObject;
			NSString *name = sources.nameForQuery[@(leaf.identifier)] ?: leaf.name;
			if (name.length > 0) typed.sourceName = name;
		}
	}
	typed.phase = @"execute";
	// A failed refresh is retryable only when the failure itself is transient.
	// A missing file, a rejected credential, or a malformed document is not.
	typed.retryable = [typed.code isEqualToString: @"E_TIMEOUT"];
	return typed;
}

#pragma mark - Connections and compiled queries

static MADDatabaseConnection * _Nullable MADCLIConnectionForSource(MADQLSourceDescriptor *source,
																   BOOL requireExistingFile,
																   NSError * _Nullable * _Nullable error) {
	if (source.isSQLite) {
		if (source.filePath.length == 0) {
			if (error != NULL) *error = MADCLISourceError([NSString stringWithFormat:
				@"The SQLite source '%@' has no file.", source.logicalName]);
			return nil;
		}
		if (requireExistingFile) {
			BOOL directory = NO;
			if (!MADFileSystemPathExists(source.filePath, &directory) ||
				directory) {
				if (error != NULL) *error = MADCLISourceError([NSString stringWithFormat:
					@"The SQLite file '%@' does not exist.", source.filePath]);
				return nil;
			}
		}
		return [[MADDatabaseConnectionSqlite3 alloc] initWithUrl: [NSURL fileURLWithPath: source.filePath]];
	}
	if ([source.driverToken isEqualToString: @"mysql"]) {
		return [[MADDatabaseConnectionMySql alloc] initWithHost: source.host
													  database: source.database
													   andPort: source.port];
	}
	if ([source.driverToken isEqualToString: @"postgres"]) {
		return [[MADDatabaseConnectionPostgres alloc] initWithHost: source.host
														  database: source.database
														   andPort: source.port];
	}
	if ([source.driverToken isEqualToString: @"sqlserver"]) {
		return [[MADDatabaseConnectionSQLServer alloc] initWithHost: source.host
															 server: source.instance ?: source.host
														   database: source.database
															andPort: source.port];
	}
	if (error != NULL) *error = MADCLIUnsupportedError([NSString stringWithFormat:
		@"The driver '%@' is not available in this build.", source.driverToken]);
	return nil;
}

static MADQueryFull * _Nullable MADCLIQueryFullForLeaf(RptqQuery *query,
													   NSURL *documentURL,
													   NSUInteger limit,
													   NSError * _Nullable * _Nullable error) {
	NSError *descriptorError = nil;
	NSString *name = query.name.length > 0 ? query.name : @"query";
	MADQLSourceDescriptor *source = MADCLISourceDescriptorForDatabase(name, query.inDatabase,
																	  documentURL, &descriptorError);
	if (source == nil) {
		if (error != NULL) *error = descriptorError;
		return nil;
	}
	MADDatabaseConnection *connection = MADCLIConnectionForSource(source, NO, error);
	if (connection == nil) return nil;
	MADDatabase *database = [MADDatabase newDatabaseWithConnection: connection];
	if (database == nil) {
		if (error != NULL) *error = MADCLIUnsupportedError([NSString stringWithFormat:
			@"This build has no %@ driver.", source.driverToken]);
		return nil;
	}
	MADQueryFull *full = [[MADQueryFull alloc] initWithQuery: query andQueryLimit: limit];
	full.database = database;
	return full;
}

static NSString * _Nullable MADCLILeafSQL(RptqQuery *query,
										  id <MADDocumentDataProtocol> document,
										  NSURL *documentURL,
										  NSUInteger limit,
										  NSError * _Nullable * _Nullable error) {
	MADQueryFull *full = MADCLIQueryFullForLeaf(query, documentURL, limit, error);
	if (full == nil) return nil;
	NSError *sqlError = nil;
	NSString *sql = [full copySQLWithManagedObjectContext: document.storeContext error: &sqlError];
	if (sql.length == 0) {
		if (error != NULL) {
			*error = sqlError ?: MADCLIQueryError([NSString stringWithFormat:
				@"The query '%@' produced no SQL.", query.name ?: @"?"]);
		}
		return nil;
	}
	return sql;
}

static MADEndpointDescriptor * _Nullable MADCLIEndpointForQuery(RptqQuery *query, NSURL *documentURL) {
	if (query.inDatabase == nil) return nil;
	NSString *name = query.name.length > 0 ? query.name : @"query";
	MADQLSourceDescriptor *source = MADCLISourceDescriptorForDatabase(name, query.inDatabase,
																	  documentURL, NULL);
	if (source == nil) return nil;
	return MADCLIEndpointForSource(source, NULL);
}

static NSString *MADCLIEndpointSummary(MADEndpointDescriptor * _Nullable endpoint) {
	if (endpoint == nil) return @"(unavailable)";
	if ([endpoint.driver isEqualToString: @"sqlite3"]) return endpoint.sqlitePath ?: @"(sqlite)";
	return [NSString stringWithFormat: @"%@:%ld/%@", endpoint.host ?: @"",
			(long)endpoint.port, endpoint.database ?: @""];
}

#pragma mark - Result construction

static NSDictionary<NSString *, NSNumber *> *MADCLIDecimalScalesForDocument(id <MADDocumentDataProtocol> document) {
	NSMutableDictionary<NSString *, NSNumber *> *scales = [NSMutableDictionary dictionary];
	RptqDocument *model = document.activeDocumentModel;
	if (model == nil) return scales;
	NSMutableArray<RptqQuery *> *queries = [NSMutableArray array];
	NSMutableSet<NSNumber *> *seen = [NSMutableSet set];
	for (RptqDatabase *database in model.hasDatabaseSchemas) {
		for (RptqQuery *query in database.hasQueries) {
			if ([seen containsObject: @(query.identifier)]) continue;
			[seen addObject: @(query.identifier)];
			[queries addObject: query];
		}
	}
	if (model.rootQuery != nil && ![seen containsObject: @(model.rootQuery.identifier)]) [queries addObject: model.rootQuery];
	for (RptqQuery *query in queries) {
		for (RptqQueryTable *table in query.hasQueryTables) {
			NSString *alias = [table queryAlias];
			for (RptqQueryField *field in table.hasQueryFields) {
				if (field.databaseSchemaField.decimals <= 0) continue;
				NSNumber *scale = @(field.databaseSchemaField.decimals);
				if (field.outputKey.length > 0) scales[field.outputKey] = scale;
				scales[[NSString stringWithFormat: @"\"%@\".\"%@\"", alias,
						field.databaseSchemaField.name ?: @""]] = scale;
			}
		}
	}
	return scales;
}

static NSArray<MADQueryColumn *> *MADCLIColumnsFromSource(MADReportExportSource *source) {
	NSMutableArray<MADQueryColumn *> *columns =
		[NSMutableArray arrayWithCapacity: source.columnKeys.count];
	NSDictionary<NSString *, NSNumber *> *scales = MADCLIDecimalScalesForDocument(source.document);
	for (NSString *key in source.columnKeys) {
		MADQueryValueKind kind = MADQueryValueKindForTypeName([source columnType: key]);
		int16_t scale = kind == MADQueryValueKindNumber ? scales[key].shortValue : 0;
		[columns addObject: [[MADQueryColumn alloc] initWithKey: key
														 name: [source columnName: key]
														 kind: kind
														scale: scale]];
	}
	return columns;
}

static MADQueryResult *MADCLIMetadataResult(NSArray<MADQueryColumn *> *columns,
											NSUInteger rowCount,
											BOOL truncated,
											NSString * _Nullable generation) {
	MADQueryResult *result = [[MADQueryResult alloc] initWithColumns: columns
																rows: @[]
															rowCount: rowCount
														   truncated: truncated];
	result.generation = generation;
	return result;
}

static NSDictionary *MADCLIResultJSONShellObject(NSArray<MADQueryColumn *> *columns,
												 NSUInteger rowCount,
												 NSUInteger returned,
												 BOOL truncated,
												 NSString * _Nullable generation,
												 RptqQuery *query,
												 NSString *rowsMarker) {
	NSMutableDictionary *object =
		[[MADCLIRowWriter JSONShellObjectForColumns: columns
										   rowCount: rowCount
										   returned: returned
										  truncated: truncated
										 rowsMarker: rowsMarker] mutableCopy];
	object[@"query"] = @(query.identifier);
	object[@"name"] = query.name ?: @"";
	object[@"generation"] = generation ?: [NSNull null];
	return object;
}

static NSDictionary *MADCLIResultSummaryObject(MADQueryResult *result, RptqQuery *query, NSDictionary<NSString *, NSString *> *verification) {
	NSMutableArray<NSDictionary *> *columns = [NSMutableArray arrayWithCapacity: result.columns.count];
	for (MADQueryColumn *column in result.columns) {
		[columns addObject: @{
			@"key": column.key,
			@"name": column.name,
			@"type": column.typeName,
			@"encoding": column.encoding,
		}];
	}
	return @{
		@"query": @(query.identifier),
		@"name": query.name ?: @"",
		@"generation": result.generation ?: [NSNull null],
		@"rowCount": @(result.rowCount),
		@"columns": columns,
		@"summary": @YES,
		@"verification": verification ?: MADCLIVerificationObject(@"unavailable", NO),
	};
}

@interface MADCLIResultRowCursor : NSObject
@property (nonatomic, strong) MADReportExportSource *source;
@property (nonatomic, copy) NSArray<MADQueryColumn *> *columns;
@property (nonatomic, strong, nullable) MADReportRowReader *reader;
@property (nonatomic, assign) NSUInteger start;
@property (nonatomic, assign) NSUInteger limit;
@property (nonatomic, assign) NSUInteger produced;
@property (nonatomic, assign) BOOL done;
@end

@implementation MADCLIResultRowCursor

- (instancetype)initWithSource:(MADReportExportSource *)source
					   columns:(NSArray<MADQueryColumn *> *)columns
						 start:(NSUInteger)start
						 limit:(NSUInteger)limit {
	if (self = [super init]) {
		_source = source;
		_columns = [columns copy];
		_start = start;
		_limit = limit;
	}
	return self;
}

- (BOOL)openWithError:(NSError * _Nullable __autoreleasing *)error {
	if (_limit == 0) {
		self.done = YES;
		return YES;
	}
	if (_start >= _source.enumerableRowCount) {
		if (_limit != NSNotFound) {
			if (error != NULL) {
				*error = MADQLErrorMake(MADQLErrorInput, @"E_GENERATION",
										@"The cached result ended before its published row count.",
										@"read", nil, nil);
			}
			return NO;
		}
		self.done = YES;
		return YES;
	}
	MADReportRowReader *reader = [_source rowReaderFromRow: _start limit: _limit error: error];
	if (reader == nil) {
		if (error != NULL && *error != nil) return NO;
		self.done = YES;
		return YES;
	}
	self.reader = reader;
	return YES;
}

- (nullable NSArray *)nextRowWithError:(NSError * _Nullable __autoreleasing *)error {
	if (self.done) return nil;
	if (self.limit != NSNotFound && self.produced >= self.limit) {
		self.done = YES;
		return nil;
	}
	MADReportRowReader *reader = self.reader;
	if (reader == nil) {
		self.done = YES;
		return nil;
	}
	NSError *rowError = nil;
	NSDictionary<NSString *, id> *raw = [reader nextRowWithError: &rowError];
	if (raw == nil) {
		self.done = YES;
		if (rowError != nil) {
			if (error != NULL) *error = rowError;
		} else if (self.limit != NSNotFound && self.produced < self.limit) {
			if (error != NULL) {
				*error = MADQLErrorMake(MADQLErrorInput, @"E_GENERATION",
										@"The cached result ended before its published row count.",
										@"read", nil, nil);
			}
		}
		return nil;
	}
	self.produced = self.produced + 1;
	NSDictionary *row = [raw isKindOfClass: [NSDictionary class]] ? raw : @{};
	NSMutableArray *values = [NSMutableArray arrayWithCapacity: self.columns.count];
	for (MADQueryColumn *column in self.columns) {
		id value = row[column.key];
		[values addObject: [column machineValueForValue: value] ?: [NSNull null]];
	}
	return values;
}

- (void)close {
	[self.reader close];
	self.reader = nil;
	self.done = YES;
}

- (void)dealloc {
	[self.reader close];
}

@end

typedef NSError * _Nullable (^MADCLIContentWriter)(FILE *file);

/// Delivers streamed row/table content.  A file destination is written to a
/// sibling staging file and renamed over the destination only after the content
/// writer and flush both succeed, so a failure leaves the previous destination
/// unchanged and leaves no staging file behind.
static MADCLIOutcome * _Nullable MADCLIDeliverContent(MADCLIContext *context,
													   NSString *format,
													   NSUInteger rowCount,
													   NSUInteger returned,
													   MADCLIContentWriter contentWriter,
													   NSError * _Nullable * _Nullable error) {
	NSString *outOption = [context.options stringForOptionNamed: @"out"];
	NSString *resolvedOut = outOption.length > 0 ? [context resolvePath: outOption] : nil;
	BOOL toStdout = resolvedOut.length == 0 || [resolvedOut isEqualToString: @"-"];

	if (!toStdout) {
		NSError *preflightError = nil;
		NSURL *documentURL = MADCLIDocumentURL(context);
		if (!MADCLIPreflightExportDestination([NSURL fileURLWithPath: resolvedOut], documentURL, &preflightError)) {
			if (error != NULL) *error = preflightError;
			return nil;
		}
		NSString *directory = resolvedOut.stringByDeletingLastPathComponent;
		NSError *directoryError = nil;
		if (directory.length > 0 &&
			!MADFileSystemCreateDirectoryAtPath(directory, YES, nil, &directoryError)) {
			if (error != NULL) *error = MADQLErrorMake(MADQLErrorOutput, @"E_OUTPUT",
				[NSString stringWithFormat: @"The destination directory '%@' could not be created.", directory],
				@"output", nil, nil);
			return nil;
		}
		if ([context.options hasOptionNamed: @"no-clobber"] &&
			MADFileSystemPathExists(resolvedOut, NULL)) {
			if (error != NULL) *error = MADQLErrorMake(MADQLErrorOutput, @"E_CONFLICT",
				[NSString stringWithFormat: @"The destination '%@' already exists.", resolvedOut],
				@"output", nil, nil);
			return nil;
		}
	}

	if (toStdout) {
		NSError *writeError = nil;
		if ([format isEqualToString: @"json"]) {
			writeError = MADCLIWriteContentAtomicallyToStdout(stdout, ^NSError * _Nullable(FILE *file) {
				return contentWriter(file);
			});
		} else {
			writeError = contentWriter(stdout);
		}
		if (writeError != nil) {
			if (error != NULL) *error = writeError;
			return nil;
		}
		return [MADCLIOutcome success];
	}

	NSString *parent = resolvedOut.stringByDeletingLastPathComponent;
	if (parent.length == 0) parent = @".";
	MADPublicationCleanupStaleExportStagingFiles([NSURL fileURLWithPath: parent isDirectory: YES]);
	NSString *stagedPath = nil;
	FILE *file = NULL;
	for (int attempt = 0; attempt < 32; attempt++) {
		NSString *candidate = [parent stringByAppendingPathComponent: MADPublicationNewExportStagingFileName()];
		file = MADCLIOpenExclusiveBinaryFile(candidate);
		if (file != NULL) { stagedPath = candidate; break; }
		if (errno != EEXIST) break;
	}
	if (file == NULL || stagedPath == nil) {
		if (error != NULL) *error = MADQLErrorMake(MADQLErrorOutput, @"E_OUTPUT",
			[NSString stringWithFormat: @"The destination '%@' could not be written.", resolvedOut],
			@"output", nil, nil);
		return nil;
	}
	NSError *writeError = nil;
	@try {
		writeError = contentWriter(file);
	} @catch (__unused NSException *exception) {
		fclose(file);
		MADFileSystemRemoveItemAtPath(stagedPath, NULL);
		@throw;
	}
	if (fclose(file) != 0 && writeError == nil) {
		writeError = MADQLErrorMake(MADQLErrorOutput, @"E_OUTPUT",
			@"The destination could not be flushed.", @"output", nil, nil);
	}
	if (writeError != nil) {
		MADFileSystemRemoveItemAtPath(stagedPath, NULL);
		if (error != NULL) *error = writeError;
		return nil;
	}
	NSError *replaceError = nil;
	if (!MADCLIReplaceOutputFile([NSURL fileURLWithPath: stagedPath],
								 [NSURL fileURLWithPath: resolvedOut],
								 &replaceError)) {
		MADFileSystemRemoveItemAtPath(stagedPath, NULL);
		if (error != NULL) *error = replaceError;
		return nil;
	}
	NSDictionary *attributes = MADFileSystemAttributesAtPath(resolvedOut);
	return [MADCLIOutcome successWithBody: @{
		@"path": resolvedOut,
		@"format": format,
		@"bytes": attributes[NSFileSize] ?: @0,
		@"rowCount": @(rowCount),
		@"returned": @(returned),
	}];
}

#pragma mark - inspect

static NSDictionary *MADCLIContainerObject(MADCLIContainer *container) {
	NSMutableDictionary *object = [NSMutableDictionary dictionary];
	object[@"format"] = container.formatVersion == MADCLIFormatVersion0 ? @"v0" : @"v1";
	object[@"formatVersion"] = @((NSInteger)container.formatVersion);
	object[@"formatFlags"] = @(container.formatFlags);
	object[@"members"] = container.memberPaths ?: @[];

	NSMutableDictionary *meta = [NSMutableDictionary dictionary];
	for (NSString *key in @[ @"generator", @"version", @"checkpointed" ]) {
		id value = container.meta[key];
		if ([value isKindOfClass: [NSString class]] || [value isKindOfClass: [NSNumber class]]) {
			meta[key] = value;
		}
	}
	object[@"meta"] = meta;

	if (container.storeURL == nil) {
		object[@"store"] = [NSNull null];
	} else {
		MADCLISQLiteHeader header = [container storeHeader];
		NSMutableDictionary *store = [NSMutableDictionary dictionary];
		store[@"member"] = [[MADURLFactory storeContentDirectoryName] stringByAppendingPathComponent: container.storeURL.lastPathComponent];
		store[@"kind"] = container.storeKind == MADCLIContainerStoreKindPortable ? @"portable" : @"legacy";
		store[@"present"] = (header.present ? @YES : @NO);
		if (header.present) {
			store[@"sqliteVersion"] = MADCLISQLiteVersionString(header.sqliteVersion);
			store[@"pageSize"] = @(header.pageSize);
			store[@"pageCount"] = @(header.pageCount);
		}
		object[@"store"] = store;
	}

	for (NSString *name in @[ @"wal", @"shm" ]) {
		NSURL *url = [name isEqualToString: @"wal"] ? container.walURL : container.shmURL;
		NSMutableDictionary *file = [NSMutableDictionary dictionary];
		file[@"present"] = (url != nil ? @YES : @NO);
		if (url != nil) {
			NSDictionary *attributes = MADFileSystemAttributesAtPath(url.path);
			file[@"bytes"] = attributes[NSFileSize] ?: @0;
		}
		object[name] = file;
	}

	NSURL *thumbnail = nil;
	if (container.additionalContentURL != nil) {
		thumbnail = [container.additionalContentURL URLByAppendingPathComponent: @"thumbnail@2x.png"];
	}
	object[@"thumbnail"] = ((thumbnail != nil && MADFileSystemPathExists(thumbnail.path, NULL)) ? @YES : @NO);
	return object;
}

static NSDictionary *MADCLIInspectQueryObject(RptqQuery *query, RptqDocument *model, NSURL *documentURL) {
	NSMutableDictionary *object = [MADCLIQueryObject(query, model) mutableCopy];
	if ([query isComposing]) {
		object[@"driver"] = @"composed";
		object[@"endpoint"] = [NSNull null];
		object[@"endpointSHA256"] = [NSNull null];
		object[@"inputs"] = MADCLIInputObjects(query);
		object[@"outputKeys"] = MADCLIOutputKeys(query, NULL) ?: @[];
	} else {
		object[@"driver"] = MADCLIDriverTokenForDatabase(query.inDatabase);
		MADEndpointDescriptor *endpoint = MADCLIEndpointForQuery(query, documentURL);
		object[@"endpoint"] = endpoint != nil ? [endpoint portableDictionary] : [NSNull null];
		object[@"endpointSHA256"] = endpoint != nil ? [endpoint endpointSHA256] : [NSNull null];
		object[@"inputs"] = @[];
		object[@"outputKeys"] = MADCLIOutputKeys(query, NULL) ?: @[];
	}
	return object;
}

static NSMutableString *MADCLIInspectContainerText(MADCLIContainer *container) {
	NSMutableString *out = [NSMutableString string];
	if (container.formatVersion == MADCLIFormatVersion0) {
		[out appendString: @"  format      v0 (bzip2 tar, no magic header)\n"];
	} else {
		[out appendFormat: @"  format      v1 (MADFILE header, %u flags)\n",
			(unsigned)container.formatFlags];
	}
	[out appendFormat: @"  members     %lu\n", (unsigned long)container.memberPaths.count];
	for (NSString *path in container.memberPaths) {
		[out appendFormat: @"                %@\n", path];
	}
	[out appendFormat: @"  generator   %@\n", container.meta[@"generator"] != nil
		? MADCLITextOfObject(container.meta[@"generator"]) : @"(none)"];
	[out appendFormat: @"  version     %@\n", container.meta[@"version"] != nil
		? MADCLITextOfObject(container.meta[@"version"]) : @"(none)"];
	if (container.meta[@"checkpointed"] != nil) {
		[out appendFormat: @"  checkpoint  %@\n", MADCLITextOfObject(container.meta[@"checkpointed"])];
	}

	MADCLISQLiteHeader header = [container storeHeader];
	if (container.storeURL == nil) {
		[out appendString: @"  store       none\n"];
	} else if (!header.present) {
		[out appendString: @"  store       NOT A SQLITE DATABASE\n"];
	} else {
		[out appendFormat: @"  store       StoreContent/%@ (SQLite %@, %u pages, %u-byte pages, %@)\n",
			container.storeURL.lastPathComponent, MADCLISQLiteVersionString(header.sqliteVersion),
			header.pageCount, header.pageSize,
			container.storeKind == MADCLIContainerStoreKindPortable ? @"portable" : @"legacy Core Data"];
	}

	if (container.walURL != nil) {
		NSDictionary *attributes = MADFileSystemAttributesAtPath(container.walURL.path);
		[out appendFormat: @"  wal         present, %@ (not checkpointed)\n",
			@([attributes[NSFileSize] unsignedLongLongValue])];
	} else {
		[out appendString: @"  wal         none\n"];
	}
	if (container.shmURL != nil) {
		NSDictionary *attributes = MADFileSystemAttributesAtPath(container.shmURL.path);
		[out appendFormat: @"  shm         present, %@ bytes\n",
			@([attributes[NSFileSize] unsignedLongLongValue])];
	}

	NSURL *thumbnail = nil;
	if (container.additionalContentURL != nil) {
		thumbnail = [container.additionalContentURL URLByAppendingPathComponent: @"thumbnail@2x.png"];
	}
	[out appendFormat: @"  thumbnail   %@\n",
		thumbnail != nil && MADFileSystemPathExists(thumbnail.path, NULL) ? @"present" : @"none"];
	return out;
}

static MADCLIOutcome *MADCLIInspectCommand(MADCLIContext *context, NSError **error) {
	NSURL *url = MADCLIDocumentURL(context);
	MADCLIContainer *container = [MADCLIContainer containerWithContentsOfURL: url error: error];
	if (container == nil) return MADCLIOutcomeForFailure(error ? *error : nil, @"E_INPUT", @"open");

	MADCLIDocument *cliDocument = [MADCLIDocument documentWithURL: url error: error];
	NSDictionary *documentObject = nil;
	NSDictionary *cacheObject = nil;
	NSMutableString *out = [NSMutableString string];
	[out appendFormat: @"%@\n", url.lastPathComponent];
	[out appendString: MADCLIInspectContainerText(container)];

	if (cliDocument == nil) {
		NSString *detail = MADCLIErrorText(error ? *error : nil);
		documentObject = @{ @"readable": @NO, @"detail": detail };
		cacheObject = @{ @"available": @NO, @"path": [NSNull null] };
		[out appendFormat: @"  document    unreadable (%@)\n", detail];
		[out appendString: @"  cache       unknown (the document graph could not be read)\n"];
	} else {
		id <MADDocumentDataProtocol> document = cliDocument.document;
		RptqDocument *model = document.activeDocumentModel;
		BOOL composed = model.rootQuery != nil;
		NSArray<RptqQuery *> *queries = MADCLIQueriesInDocument(model);
		NSUInteger sections = 0;
		NSUInteger elements = 0;
		MADCLICountLayout(model, queries, &sections, &elements);

		NSMutableArray<NSDictionary *> *queryObjects = [NSMutableArray arrayWithCapacity: queries.count];
		for (RptqQuery *query in queries) {
			[queryObjects addObject: MADCLIInspectQueryObject(query, model, url)];
		}

		__block NSError *cacheDiagnosticError = nil;
		__block NSString *cacheStructure = @"none";
		NSDictionary *verifiedCacheObject = nil;
		NSString *verifiedCacheText = nil;
		MADVerifiedResultDelivery *inspectDelivery = nil;
		BOOL inspectVerifiedProvisioned = NO;
		NSError *inspectProviderError = nil;
		if (!MADCLIAcquireVerifiedDelivery(context, url, &inspectDelivery, &inspectVerifiedProvisioned, &inspectProviderError)) {
			inspectVerifiedProvisioned = YES;
			inspectDelivery = nil;
		}
		MADCLIGenerationPins *inspectPins = nil;
		if (inspectVerifiedProvisioned) {
			NSString *cachePath = document.urlDataTableCache.path ?: @"";
			NSString *verifiedCacheDetail = nil;
			MADVerifiedResultView *cacheView = nil;
			NSError *cacheError = nil;
			if (inspectDelivery != nil) {
				NSArray<MADQLParameterDeclaration *> *declarations = nil;
				NSError *declarationError = nil;
				if (!MADPublicationParameterDeclarationsForDocument(document, &declarations, NULL, &declarationError)) {
					cacheError = declarationError;
				} else if (declarations.count > 0) {
					verifiedCacheDetail = @"The cache is parameterized; read it with mad result or mad export using --param and --params.";
				} else if (![inspectDelivery bindToDocumentAtURL: url document: document
									   normalizedParameterValues: nil error: &cacheError]) {
					verifiedCacheDetail = MADCLIVerifiedDetailText(cacheError);
				} else {
					cacheView = [inspectDelivery structureViewForQueryIdentifier: @"0" freshContent: NO error: &cacheError];
					if (!cacheView.structurallyAvailable || cacheView.failureError != nil || cacheView.cancelled) {
						cacheError = cacheView.failureError ?: cacheError;
					}
				}
			} else {
				cacheError = inspectProviderError;
			}
			if (verifiedCacheDetail == nil && cacheError == nil && cacheView != nil) {
				NSNumber *observed = cacheView.observedRowCount ?: cacheView.declaredRowCount;
				NSMutableDictionary *object = [NSMutableDictionary dictionary];
				object[@"available"] = @YES;
				object[@"generation"] = cacheView.generation ?: @"";
				object[@"rowCount"] = observed ?: @0;
				object[@"path"] = cachePath.length > 0 ? cachePath : [NSNull null];
				object[@"publishedAt"] = cacheView.publishedAt.length > 0 ? cacheView.publishedAt : [NSNull null];
				object[@"verification"] = MADCLIVerificationObjectForView(cacheView, NO);
				verifiedCacheObject = [object copy];
				NSString *published = cacheView.publishedAt.length > 0 ? cacheView.publishedAt : @"(unknown time)";
				verifiedCacheText = [NSString stringWithFormat: @"  cache       generation %@, %lu rows, published %@\n",
					cacheView.generation ?: @"?", (unsigned long)(observed ?: @0).unsignedLongValue, published];
			} else {
				if (verifiedCacheDetail == nil) {
					verifiedCacheDetail = cacheView != nil
						? MADCLIVerifiedSafeMessage(cacheError)
						: MADCLIVerifiedDetailText(cacheError);
				}
				NSString *structureToken = cacheView != nil
					? MADCLIVerificationObjectForView(cacheView, NO)[@"structure"]
					: MADCLIVerificationStructureTokenForError(cacheError);
				verifiedCacheObject = @{
					@"available": @NO,
					@"path": cachePath.length > 0 ? cachePath : [NSNull null],
					@"verification": MADCLIVerificationObject(structureToken, NO),
					@"detail": verifiedCacheDetail ?: @"Verification refused.",
				};
				verifiedCacheText = [NSString stringWithFormat: @"  cache       unavailable (%@)\n",
					verifiedCacheDetail ?: @"Verification refused."];
			}
			[inspectDelivery closeWithError: NULL];
		} else if (MADCLIDocumentIsHeadless(document)) {
			inspectPins = [[MADCLIGenerationPins alloc] init];
			NSURL *cacheDirectory = document.urlDataTableCache.URLByDeletingLastPathComponent;
			NSError *lockError = nil;
			BOOL read = MADPublicationWithLock(cacheDirectory, -1, &lockError, ^BOOL(NSError **blockError) {
				NSDictionary *manifest = nil;
				NSError *receiptError = nil;
				MADCLIReceiptState state = MADCLIReadReceipt(document, &manifest, &receiptError);
				if (state == MADCLIReceiptStateValid && MADCLIDocumentSupportsGenerationReceipts(document)) {
					NSArray<MADQLParameterDeclaration *> *declarations = nil;
					NSError *declarationError = nil;
					if (!MADPublicationParameterDeclarationsForDocument(document, &declarations, NULL, &declarationError)) {
						cacheStructure = @"unavailable";
						cacheDiagnosticError = declarationError;
						return YES;
					}
					if (declarations.count > 0) {
						cacheStructure = @"unavailable";
						cacheDiagnosticError = MADQLErrorMake(MADQLErrorInput, @"E_GENERATION",
							@"The cache is parameterized; read it with mad result or mad export using --param and --params.",
							@"inspect", nil, nil);
						return YES;
					}
					NSString *generation = manifest[@"generation"];
					if (![generation isKindOfClass: [NSString class]]) {
						cacheStructure = @"invalid";
						cacheDiagnosticError = receiptError ?: MADQLErrorMake(MADQLErrorOutput, @"E_GENERATION",
							@"The generation receipt has no valid generation token.", @"inspect", nil, nil);
						return YES;
					}
					NSError *installError = nil;
					if (![inspectPins pinGeneration: generation inCacheDirectory: cacheDirectory
									   alreadyLocked: YES error: &installError] ||
						!MADCLIInstallGeneration(document, manifest, generation, &installError)) {
						cacheStructure = @"invalid";
						cacheDiagnosticError = installError ?: MADQLErrorMake(MADQLErrorOutput, @"E_GENERATION",
							@"The published generation could not be installed.", @"inspect", nil, nil);
					} else {
						cacheStructure = @"verified";
					}
				} else if (state == MADCLIReceiptStateInvalid) {
					cacheStructure = @"invalid";
					cacheDiagnosticError = receiptError ?: MADQLErrorMake(MADQLErrorOutput, @"E_GENERATION",
						@"The modern cache receipt is invalid; refresh the document.", @"inspect", nil, nil);
				} else {
					MADCLILoadPublishedCacheIfNeeded(document);
					if (document.currentResult != nil) {
						cacheStructure = @"legacy";
					} else {
						NSError *legacyError = MADCLIPublicationLoadError(document);
						if (legacyError != nil) {
							cacheStructure = @"invalid";
							cacheDiagnosticError = legacyError;
						} else {
							cacheStructure = @"none";
						}
					}
				}
				return YES;
			});
			if (!read) {
				cacheStructure = @"invalid";
				cacheDiagnosticError = lockError ?: MADQLErrorMake(MADQLErrorOutput, @"E_GENERATION",
					@"The cache publication could not be read safely.", @"inspect", nil, nil);
			}
			// An invalid modern publication leaves the fresh document without a
			// result: the stable map must not present it as an available cache.
		} else {
			MADCLILoadPublishedCacheIfNeeded(document);
			if (document.currentResult != nil) {
				cacheStructure = @"legacy";
			} else {
				NSError *legacyError = MADCLIPublicationLoadError(document);
				if (legacyError != nil) {
					cacheStructure = @"invalid";
					cacheDiagnosticError = legacyError;
				}
			}
		}
		cacheObject = verifiedCacheObject != nil
			? verifiedCacheObject : MADCLICacheObject(document, cacheDiagnosticError, cacheStructure);

		NSMutableDictionary *graph = [NSMutableDictionary dictionary];
		graph[@"type"] = composed ? @"composed" : @"standard";
		graph[@"rootQuery"] = composed ? @(model.rootQuery.identifier) : [NSNull null];
		graph[@"queries"] = queryObjects;
		graph[@"sections"] = @(sections);
		graph[@"elements"] = @(elements);
		documentObject = graph;

		[out appendFormat: @"  document    %@\n", composed ? @"composed" : @"standard"];
		if (composed) {
			[out appendFormat: @"  root        query #%lld \"%@\"\n", (long long)model.rootQuery.identifier,
				model.rootQuery.name ?: @"(unnamed)"];
		} else {
			[out appendString: @"  root        none\n"];
		}
		[out appendFormat: @"  queries     %lu\n", (unsigned long)queries.count];
		for (RptqQuery *query in queries) {
			BOOL isRoot = model.rootQuery == query;
			if ([query isComposing]) {
				[out appendFormat: @"    #%lld  \"%@\"  composing%@\n", (long long)query.identifier,
					query.name ?: @"(unnamed)", isRoot ? @"  root" : @""];
				NSArray<NSDictionary *> *inputs = MADCLIInputObjects(query);
				if (inputs.count > 0) {
					NSMutableArray<NSString *> *parts = [NSMutableArray array];
					for (NSDictionary *input in inputs) {
						NSString *alias = MADCLITextOfObject(input[@"alias"]);
						[parts addObject: alias.length > 0
							? [NSString stringWithFormat: @"%@ as %@ (#%@)", input[@"name"], alias, input[@"queryId"]]
							: [NSString stringWithFormat: @"%@ (#%@)", input[@"name"], input[@"queryId"]]];
					}
					[out appendFormat: @"        inputs  %@\n", [parts componentsJoinedByString: @", "]];
				}
				NSArray<NSString *> *keys = MADCLIOutputKeys(query, NULL) ?: @[];
				if (keys.count > 0) {
					[out appendFormat: @"        outputs %@\n", [keys componentsJoinedByString: @", "]];
				}
			} else {
				MADEndpointDescriptor *endpoint = MADCLIEndpointForQuery(query, url);
				[out appendFormat: @"    #%lld  \"%@\"  %@  %@\n", (long long)query.identifier,
					query.name ?: @"(unnamed)", MADCLIDriverTokenForDatabase(query.inDatabase),
					MADCLIEndpointSummary(endpoint)];
				if (endpoint != nil) {
					[out appendFormat: @"        endpoint  %@\n", [endpoint endpointSHA256]];
				}
			}
		}
		[out appendFormat: @"  layout      %lu sections, %lu elements\n",
			(unsigned long)sections, (unsigned long)elements];
		[out appendString: verifiedCacheText != nil
			? verifiedCacheText : MADCLICacheText(document, cacheDiagnosticError)];
	}

	// The container object reads the store's header, so it is built while the
	// unarchived store still exists; -discard removes the temporary directory.
	NSDictionary *containerObject = MADCLIContainerObject(container);
	[container discard];
	NSMutableDictionary *body = [NSMutableDictionary dictionary];
	body[@"path"] = url.path ?: @"";
	body[@"container"] = containerObject;
	body[@"document"] = documentObject;
	body[@"cache"] = cacheObject;

	if (!context.jsonRequested) [context writeText: out];
	return [MADCLIOutcome successWithBody: body];
}

#pragma mark - schema

static NSArray<NSDictionary *> *MADCLITableObjectsForDatabase(RptqDatabase *database) {
	NSArray<RptqDatabaseSchemaTable *> *tables =
		[[database.hasTables allObjects] sortedArrayUsingComparator: ^NSComparisonResult(RptqDatabaseSchemaTable *a,
																						RptqDatabaseSchemaTable *b) {
			NSComparisonResult byName = [(a.name ?: @"") compare: (b.name ?: @"")];
			if (byName != NSOrderedSame) return byName;
			return [@(a.identifier) compare: @(b.identifier)];
		}];
	NSMutableArray<NSDictionary *> *objects = [NSMutableArray arrayWithCapacity: tables.count];
	for (RptqDatabaseSchemaTable *table in tables) {
		NSMutableArray<NSDictionary *> *fields = [NSMutableArray arrayWithCapacity: table.hasFields.count];
		for (RptqDatabaseSchemaField *field in table.hasFields) {
			[fields addObject: @{
				@"name": field.name ?: @"",
				@"type": MADCLIStableTypeName((MADDataType)field.dataType),
				@"primaryKey": (field.primaryKey ? @YES : @NO),
			}];
		}
		[objects addObject: @{ @"name": table.name ?: @"", @"fields": fields }];
	}
	return objects;
}

static MADCLIOutcome *MADCLISchemaCommand(MADCLIContext *context, NSError **error) {
	NSURL *url = MADCLIDocumentURL(context);
	MADCLIOutcome *failure = nil;
	MADCLIDocument *cliDocument = MADCLIOpenDocument(context, url, &failure);
	if (cliDocument == nil) return failure;
	RptqDocument *model = cliDocument.document.activeDocumentModel;

	NSArray<RptqDatabase *> *databases =
		[[model.hasDatabaseSchemas allObjects] sortedArrayUsingComparator: ^NSComparisonResult(RptqDatabase *a,
																							 RptqDatabase *b) {
			return [@(a.identifier) compare: @(b.identifier)];
		}];
	NSMutableArray<NSDictionary *> *schemas = [NSMutableArray arrayWithCapacity: databases.count];
	for (RptqDatabase *database in databases) {
		[schemas addObject: @{
			@"driver": MADCLIDriverTokenForDatabase(database),
			@"tables": MADCLITableObjectsForDatabase(database),
		}];
	}
	NSDictionary *body = @{ @"document": url.lastPathComponent ?: @"", @"schemas": schemas };

	if (!context.jsonRequested) {
		NSMutableString *out = [NSMutableString string];
		[out appendFormat: @"%@\n", url.lastPathComponent];
		if (schemas.count == 0) [out appendString: @"  schemas     none\n"];
		NSUInteger index = 0;
		for (NSDictionary *schema in schemas) {
			index++;
			NSArray<NSDictionary *> *tables = schema[@"tables"];
			[out appendFormat: @"  schema %lu   %@\n", (unsigned long)index, schema[@"driver"]];
			[out appendFormat: @"  tables     %lu\n", (unsigned long)tables.count];
			for (NSDictionary *table in tables) {
				NSArray<NSDictionary *> *fields = table[@"fields"];
				[out appendFormat: @"    %@ (%lu %@)\n", table[@"name"], (unsigned long)fields.count,
					fields.count == 1 ? @"field" : @"fields"];
				for (NSDictionary *field in fields) {
					[out appendFormat: @"      %@  %@%@\n", field[@"name"], field[@"type"],
						[field[@"primaryKey"] boolValue] ? @"  pk" : @""];
				}
			}
		}
		[context writeText: out];
	}
	return [MADCLIOutcome successWithBody: body];
}

#pragma mark - describe

static NSDictionary *MADCLIColumnObject(NSString *key, RptqDatabaseSchemaField * _Nullable field) {
	return @{
		@"key": key ?: @"",
		@"name": field.name.length > 0 ? field.name : (key ?: @""),
		@"table": field.inTable.name.length > 0 ? field.inTable.name : (id)[NSNull null],
		@"type": field != nil ? MADCLIStableTypeName((MADDataType)field.dataType) : (id)[NSNull null],
	};
}

static NSArray<NSDictionary *> *MADCLITableObjectsForQueriesFiltered(NSArray<RptqQuery *> *queries, BOOL hideOutputTables) {
	NSMutableDictionary<NSNumber *, RptqDatabaseSchemaTable *> *byIdentifier = [NSMutableDictionary dictionary];
	for (RptqQuery *query in queries) {
		RptqDatabase *database = query.inDatabase;
		if (database == nil) continue;
		for (RptqDatabaseSchemaTable *table in database.hasTables) {
			if (hideOutputTables && !table.queryable) continue;
			byIdentifier[@(table.identifier)] = table;
		}
	}
	NSArray<RptqDatabaseSchemaTable *> *tables =
		[byIdentifier.allValues sortedArrayUsingComparator: ^NSComparisonResult(RptqDatabaseSchemaTable *a,
																			   RptqDatabaseSchemaTable *b) {
			NSComparisonResult byName = [(a.name ?: @"") compare: (b.name ?: @"")];
			if (byName != NSOrderedSame) return byName;
			return [@(a.identifier) compare: @(b.identifier)];
		}];
	NSMutableArray<NSDictionary *> *objects = [NSMutableArray arrayWithCapacity: tables.count];
	for (RptqDatabaseSchemaTable *table in tables) {
		NSMutableArray<NSDictionary *> *fields = [NSMutableArray arrayWithCapacity: table.hasFields.count];
		for (RptqDatabaseSchemaField *field in table.hasFields) {
			[fields addObject: @{
				@"name": field.name ?: @"",
				@"type": MADCLIStableTypeName((MADDataType)field.dataType),
				@"primaryKey": (field.primaryKey ? @YES : @NO),
			}];
		}
		[objects addObject: @{ @"name": table.name ?: @"", @"fields": fields }];
	}
	return objects;
}

static NSArray<NSDictionary *> *MADCLITableObjectsForQueries(NSArray<RptqQuery *> *queries) {
	return MADCLITableObjectsForQueriesFiltered(queries, NO);
}

static MADCLIOutcome *MADCLIDescribeCommand(MADCLIContext *context, NSError **error) {
	NSURL *url = MADCLIDocumentURL(context);
	MADCLIOutcome *failure = nil;
	MADCLIDocument *cliDocument = MADCLIOpenDocument(context, url, &failure);
	if (cliDocument == nil) return failure;
	id <MADDocumentDataProtocol> document = cliDocument.document;
	RptqDocument *model = document.activeDocumentModel;

	RptqQuery *node = MADCLIResolveQuerySelection(context, model, &failure);
	if (node == nil) return failure;

	NSMutableArray<NSDictionary *> *columns = [NSMutableArray array];
	NSMutableArray<NSString *> *outputKeys = [NSMutableArray array];
	BOOL madqlDocument = document.storeContext.store.isMADQLStore;
	BOOL composing = [node isComposing];
	NSString *driver = madqlDocument ? @"madql" : (composing ? @"composed" : MADCLIDriverTokenForDatabase(node.inDatabase));

	if (madqlDocument) {
		NSError *outputError = nil;
		NSArray<RptqQueryField *> *outputs = [node orderedOutputFieldsWithError: &outputError];
		if (outputs == nil) return MADCLIOutcomeForFailure(outputError, @"E_INPUT", @"describe");
		for (RptqQueryField *output in outputs) {
			if (output.outputKey.length == 0) continue;
			[columns addObject: MADCLIColumnObject(output.outputKey, output.databaseSchemaField)];
			[outputKeys addObject: output.outputKey];
		}
	} else if (composing) {
		NSError *outputError = nil;
		NSArray<RptqQueryField *> *outputs = [node orderedOutputFieldsWithError: &outputError];
		if (outputs == nil) return MADCLIOutcomeForFailure(outputError, @"E_INPUT", @"describe");
		for (RptqQueryField *output in outputs) {
			if (output.outputKey.length == 0) continue;
			[columns addObject: MADCLIColumnObject(output.outputKey, output.databaseSchemaField)];
			[outputKeys addObject: output.outputKey];
		}
	} else {
		MADQueryFull *full = MADCLIQueryFullForLeaf(node, url, NSUIntegerMax, error);
		if (full == nil) return MADCLIOutcomeForFailure(error ? *error : nil, @"E_SOURCE", @"describe");
		NSError *sqlError = nil;
		NSString *sql = [full copySQLWithManagedObjectContext: document.storeContext error: &sqlError];
		if (sql.length == 0) {
			NSError *sqlFailure = sqlError ?: MADCLIQueryError([NSString stringWithFormat:
				@"The query '%@' produced no SQL.", node.name ?: @"?"]);
			return MADCLIOutcomeForFailure(sqlFailure, @"E_QUERY", @"describe");
		}
		for (NSString *key in full.fieldKeys) {
			id value = full.fields[key];
			RptqDatabaseSchemaField *field = [value isKindOfClass: [RptqDatabaseSchemaField class]] ? value : nil;
			[columns addObject: MADCLIColumnObject(key, field)];
			[outputKeys addObject: key];
		}
	}

	NSArray<RptqQuery *> *closure = composing ? MADCLIClosureQueries(node) : @[ node ];
	NSArray<NSDictionary *> *tables = MADCLITableObjectsForQueriesFiltered(closure, madqlDocument);
	NSDictionary *body = @{
		@"document": url.lastPathComponent ?: @"",
		@"query": MADCLIQueryObject(node, model),
		@"driver": driver,
		@"columns": columns,
		@"outputKeys": outputKeys,
		@"tables": tables,
	};

	if (!context.jsonRequested) {
		[context writeLine: [NSString stringWithFormat: @"%@", url.lastPathComponent ?: @""]];
		[context writeLine: [NSString stringWithFormat: @"  query       #%lld \"%@\" · %@",
							 (long long)node.identifier, node.name ?: @"(unnamed)", driver]];
		[context writeLine: [NSString stringWithFormat: @"  outputs     %lu", (unsigned long)columns.count]];
		for (NSDictionary *column in columns) {
			[context writeLine: [NSString stringWithFormat: @"    %@  %@  %@  %@",
								 column[@"key"], column[@"name"],
								 MADCLITextOfObject(column[@"table"]),
								 MADCLITextOfObject(column[@"type"])]];
		}
		[context writeLine: [NSString stringWithFormat: @"  tables      %lu", (unsigned long)tables.count]];
		for (NSDictionary *table in tables) {
			NSArray<NSDictionary *> *fields = table[@"fields"];
			[context writeLine: [NSString stringWithFormat: @"    %@ (%lu %@)", table[@"name"],
								 (unsigned long)fields.count, fields.count == 1 ? @"field" : @"fields"]];
			for (NSDictionary *field in fields) {
				[context writeLine: [NSString stringWithFormat: @"      %@  %@%@", field[@"name"],
									 field[@"type"], [field[@"primaryKey"] boolValue] ? @"  pk" : @""]];
			}
		}
	}
	return [MADCLIOutcome successWithBody: body];
}

#pragma mark - query

static void MADCLIWriteQueryGraph(MADCLIContext *context, RptqQuery *node, RptqDocument *model,
								  NSArray<NSDictionary *> *inputs, NSArray<NSString *> *outputKeys) {
	BOOL isRoot = model.rootQuery == node;
	[context writeLine: [NSString stringWithFormat: @"query #%lld \"%@\" · composed%@",
						 (long long)node.identifier, node.name ?: @"(unnamed)", isRoot ? @" · root" : @""]];
	for (NSDictionary *input in inputs) {
		NSString *alias = MADCLITextOfObject(input[@"alias"]);
		if (alias.length > 0) {
			[context writeLine: [NSString stringWithFormat: @"  input   %@ as %@ (#%@)",
								 input[@"name"], alias, input[@"queryId"]]];
		} else {
			[context writeLine: [NSString stringWithFormat: @"  input   %@ (#%@)",
								 input[@"name"], input[@"queryId"]]];
		}
	}
	[context writeLine: [NSString stringWithFormat: @"  outputs %@",
						 [outputKeys componentsJoinedByString: @", "]]];
}

static MADCLIOutcome *MADCLIQueryCommand(MADCLIContext *context, NSError **error) {
	NSURL *url = MADCLIDocumentURL(context);
	MADCLIOutcome *failure = nil;
	MADCLIDocument *cliDocument = MADCLIOpenDocument(context, url, &failure);
	if (cliDocument == nil) return failure;
	id <MADDocumentDataProtocol> document = cliDocument.document;
	RptqDocument *model = document.activeDocumentModel;

	RptqQuery *node = MADCLIResolveQuerySelection(context, model, &failure);
	if (node == nil) return failure;

	BOOL preview = [context.options hasOptionNamed: @"preview"];
	NSMutableDictionary *body = [NSMutableDictionary dictionary];
	body[@"query"] = MADCLIQueryObject(node, model);
	body[@"mode"] = preview ? @"preview" : @"refresh";

	if (document.storeContext.store.isMADQLStore) {
		NSError *outputError = nil;
		NSArray<NSString *> *outputKeys = MADCLIOutputKeys(node, &outputError);
		if (outputKeys == nil) return MADCLIOutcomeForFailure(outputError, @"E_INPUT", @"query");
		NSError *canonicalError = nil;
		NSString *canonical = [MADQLDocumentAuthoring canonicalTextForStore: document.storeContext.store
																	 error: &canonicalError];
		if (canonical == nil) return MADCLIOutcomeForFailure(canonicalError, @"E_INPUT", @"query");
		body[@"sql"] = canonical;
		body[@"driver"] = @"madql";
		body[@"inputs"] = @[];
		body[@"outputKeys"] = outputKeys;
		body[@"graph"] = MADCLIGraphObjects(node, model);
		if (!context.jsonRequested) [context writeText: canonical];
	} else if ([node isComposing]) {
		NSError *outputError = nil;
		NSArray<NSString *> *outputKeys = MADCLIOutputKeys(node, &outputError);
		if (outputKeys == nil) return MADCLIOutcomeForFailure(outputError, @"E_INPUT", @"query");
		NSArray<NSDictionary *> *inputs = MADCLIInputObjects(node);
		body[@"sql"] = @"";
		body[@"driver"] = @"composed";
		body[@"inputs"] = inputs;
		body[@"outputKeys"] = outputKeys;
		body[@"graph"] = MADCLIGraphObjects(node, model);
		if (!context.jsonRequested) MADCLIWriteQueryGraph(context, node, model, inputs, outputKeys);
	} else {
		NSUInteger limit = preview ? 50 : NSUIntegerMax;
		MADQueryFull *full = MADCLIQueryFullForLeaf(node, url, limit, error);
		if (full == nil) return MADCLIOutcomeForFailure(error ? *error : nil, @"E_SOURCE", @"query");
		NSError *sqlError = nil;
		NSString *sql = [full copySQLWithManagedObjectContext: document.storeContext error: &sqlError];
		if (sql.length == 0) {
			NSError *sqlFailure = sqlError ?: MADCLIQueryError([NSString stringWithFormat:
				@"The query '%@' produced no SQL.", node.name ?: @"?"]);
			return MADCLIOutcomeForFailure(sqlFailure, @"E_QUERY", @"query");
		}
		body[@"sql"] = sql;
		body[@"driver"] = MADCLIDriverTokenForDatabase(node.inDatabase);
		body[@"inputs"] = @[];
		body[@"outputKeys"] = full.fieldKeys ?: @[];
		body[@"graph"] = MADCLIGraphObjects(node, model);
		if (!context.jsonRequested) [context writeLine: sql];
	}
	return [MADCLIOutcome successWithBody: body];
}

#pragma mark - validate

static NSDictionary *MADCLIDiagnosticObject(NSString *code, NSString *message,
											NSNumber * _Nullable queryId, NSString * _Nullable field) {
	return @{
		@"code": code ?: @"E_INPUT",
		@"message": message ?: @"",
		@"queryId": queryId ?: (id)[NSNull null],
		@"field": field.length > 0 ? field : (id)[NSNull null],
	};
}

static void MADCLIValidateLeavesLive(NSArray<RptqQuery *> *leaves,
									 MADCLIDocumentSources *sources,
									 NSDictionary<NSString *, MADCredential *> *credentials,
									 NSMutableArray<NSDictionary *> *diagnostics) {
	for (RptqQuery *leaf in leaves) {
		NSString *sourceName = sources.nameForQuery[@(leaf.identifier)];
		MADQLSourceDescriptor *descriptor = sources.descriptors[sourceName ?: @""];
		if (descriptor == nil) {
			[diagnostics addObject: MADCLIDiagnosticObject(@"E_SOURCE",
				[NSString stringWithFormat: @"The source for query '%@' has no endpoint.", leaf.name ?: @"?"],
				@(leaf.identifier), nil)];
			continue;
		}

		NSError *connectFailure = nil;
		MADDatabaseConnection *connection = MADCLIConnectionForSource(descriptor, YES, &connectFailure);
		if (connection != nil &&
			[connection conformsToProtocol: @protocol(MADDatabaseTransportConfiguration)]) {
			id<MADDatabaseTransportConfiguration> transport = (id)connection;
			transport.transportMode = descriptor.transportMode;
			transport.transportServerName = descriptor.transportServerName;
			transport.transportTrustPolicy = descriptor.transportTrustPolicy;
			transport.transportCAPath = descriptor.transportCAPath;
			transport.transportCAContentSha256 = descriptor.transportCAAnchorSha256;
		}
		MADDatabase *database = connection != nil ? [MADDatabase newDatabaseWithConnection: connection] : nil;
		if (database == nil) {
			NSString *message = connectFailure != nil ? MADCLIErrorText(connectFailure) :
				[NSString stringWithFormat: @"This build has no %@ driver.", descriptor.driverToken];
			NSString *code = connectFailure != nil
				? MADCLIErrorFromNSError(connectFailure, @"E_SOURCE").code : @"E_UNSUPPORTED";
			[diagnostics addObject: MADCLIDiagnosticObject(code, message, @(leaf.identifier), nil)];
			continue;
		}

		NSError *openError = nil;
		id dbconn = [database connectWithConnection: connection
										 credentals: credentials[sourceName ?: @""]
									connectionError: &openError];
		if (dbconn == nil) {
			NSError *classified = MADQLErrorWithConnectionFailure(openError, sourceName);
			MADCLICommandError *typed = MADCLIErrorFromNSError(classified, @"E_SOURCE");
			[diagnostics addObject: MADCLIDiagnosticObject(typed.code,
				MADCLIErrorText(classified),
				@(leaf.identifier), nil)];
			continue;
		}

		NSError *tablesError = nil;
		NSArray<MADDatabaseTable *> *tables = [database getTablesFromConnection: dbconn error: &tablesError];
		if (tables == nil) {
			[diagnostics addObject: MADCLIDiagnosticObject(@"E_SOURCE",
				tablesError != nil ? MADCLIErrorText(tablesError) :
					[NSString stringWithFormat: @"The source '%@' catalog could not be read.", sourceName ?: @""],
				@(leaf.identifier), nil)];
			if ([database respondsToSelector: @selector(closeConnection:)]) [database closeConnection: dbconn];
			continue;
		}
		NSMutableDictionary<NSString *, MADDatabaseTable *> *liveTables = [NSMutableDictionary dictionary];
		for (MADDatabaseTable *table in tables) {
			if (table.name.length > 0) liveTables[table.name] = table;
		}

		for (RptqQueryTable *queryTable in leaf.hasQueryTables) {
			RptqDatabaseSchemaTable *schemaTable = queryTable.databaseSchemaTable;
			NSString *tableName = schemaTable.name;
			if (tableName.length == 0) continue;
			if (liveTables[tableName] == nil) {
				[diagnostics addObject: MADCLIDiagnosticObject(@"E_REFERENCE",
					[NSString stringWithFormat: @"The live source no longer has the table '%@'.", tableName],
					@(leaf.identifier), tableName)];
				continue;
			}

			NSError *fieldsError = nil;
			NSArray<MADDatabaseField *> *liveFields = [database fieldsForTable: tableName
																   connection: dbconn
																		error: &fieldsError];
			if (liveFields == nil) {
				[diagnostics addObject: MADCLIDiagnosticObject(@"E_SOURCE",
					fieldsError != nil ? MADCLIErrorText(fieldsError) :
						[NSString stringWithFormat: @"The live fields of '%@' could not be read.", tableName],
					@(leaf.identifier), tableName)];
				continue;
			}
			NSMutableDictionary<NSString *, MADDatabaseField *> *liveByName = [NSMutableDictionary dictionary];
			for (MADDatabaseField *field in liveFields) {
				if (field.name.length > 0) liveByName[field.name] = field;
			}

			for (RptqQueryField *queryField in queryTable.hasQueryFields) {
				RptqDatabaseSchemaField *schemaField = queryField.databaseSchemaField;
				NSString *fieldName = schemaField.name;
				if (fieldName.length == 0) continue;
				NSString *fieldKey = [NSString stringWithFormat: @"%@.%@", tableName, fieldName];
				MADDatabaseField *live = liveByName[fieldName];
				if (live == nil) {
					[diagnostics addObject: MADCLIDiagnosticObject(@"E_FIELD",
						[NSString stringWithFormat: @"The live table '%@' no longer has the field '%@'.",
						 tableName, fieldName], @(leaf.identifier), fieldKey)];
					continue;
				}
				NSString *storedType = MADCLIStableTypeName((MADDataType)schemaField.dataType);
				NSString *liveType = MADCLIStableTypeName(live.fieldType);
				if (storedType.length > 0 && liveType.length > 0 && ![storedType isEqualToString: liveType]) {
					[diagnostics addObject: MADCLIDiagnosticObject(@"E_TYPE",
						[NSString stringWithFormat: @"The field '%@' is stored as %@ and the live source reports %@.",
						 fieldKey, storedType, liveType], @(leaf.identifier), fieldKey)];
				}
			}
		}
		if ([database respondsToSelector: @selector(closeConnection:)]) [database closeConnection: dbconn];
	}
}

static MADCLIOutcome *MADCLIValidateMADQLCommand(MADCLIContext *context,
												 id<MADDocumentDataProtocol> document,
												 RptqDocument *model,
												 NSURL *url,
												 NSError **error) {
	NSMutableArray<NSDictionary *> *diagnostics = [NSMutableArray array];
	NSMutableArray<NSString *> *warnings = [NSMutableArray array];
	MADStore *store = document.storeContext.store;
	MADQLDocumentStoredProgram *program = [MADQLDocumentPersistence readProgramFromStore: store error: error];
	if (program == nil) {
		[diagnostics addObject: MADCLIDiagnosticObject(@"E_INPUT",
			error != nil && *error != nil ? MADCLIErrorText(*error) : @"The MADQL definition could not be read.", nil, nil)];
	}
	BOOL live = [context.options hasOptionNamed: @"live"];
	if (!live) {
		for (NSString *authOption in @[ @"store", @"credential-map", @"credential-dir",
										@"prompt", @"credentials-stdin", @"password-stdin",
										@"user", @"expect-endpoint" ]) {
			if (![context.options hasOptionNamed: authOption]) continue;
			MADCLICredentialRequest *validation = [[MADCLICredentialRequest alloc] init];
			if (!MADCLIApplyAuthOptions(context, validation, error)) return nil;
			break;
		}
	}
	if (program != nil && live) {
		NSError *sourcesError = nil;
		MADCLIDocumentSources *sources = MADCLIDocumentSourcesForMADQLDocument(document, model, url, &sourcesError);
		if (sources == nil) {
			[diagnostics addObject: MADCLIDiagnosticObject(@"E_SOURCE",
				sourcesError != nil ? MADCLIErrorText(sourcesError) : @"The document sources could not be read.", nil, nil)];
		} else {
			MADCLIOutcome *transportFailure = nil;
			if (!MADCLIApplyDocumentTransportOverrides(context, sources, &transportFailure)) return transportFailure;
			NSError *credentialError = nil;
			NSDictionary<NSString *, MADCredential *> *credentials =
				MADCLIResolveDocumentCredentials(context, sources, url, &credentialError);
			if (credentials == nil) {
				return MADCLIOutcomeForFailure(credentialError, @"E_CREDENTIAL", @"credential");
			}
			id<MADQLSourceConnectionProvider> provider = MADCLIQueryProviderCreate(sources.descriptors, credentials);
			MADQLStatementParseResult *parse = MADQLParseStatement(program.canonicalText);
			if (!parse.succeeded || parse.statement == nil) {
				for (MADQLDiagnostic *diagnostic in parse.diagnostics) {
					[diagnostics addObject: MADCLIDiagnosticObject(diagnostic.code,
						diagnostic.message, nil, diagnostic.identifier)];
				}
			} else {
				MADQLBoundStatement *bound = [MADQLBinder bindStatement: parse.statement
																bindings: sources.descriptors
																 catalog: (id<MADQLSourceCatalog>)provider];
				for (MADQLDiagnostic *diagnostic in bound.diagnostics) {
					[diagnostics addObject: MADCLIDiagnosticObject(diagnostic.code,
						diagnostic.message, nil, diagnostic.identifier)];
				}
			}
		}
	}
	if (!MADFileSystemPathExists(document.urlDataTableCache.path, NULL)) {
		[warnings addObject: @"The document has no published result; run 'mad refresh' to create one."];
	}
	BOOL valid = diagnostics.count == 0;
	NSMutableDictionary *body = [NSMutableDictionary dictionary];
	body[@"ok"] = (valid ? @YES : @NO);
	body[@"valid"] = (valid ? @YES : @NO);
	body[@"diagnostics"] = diagnostics;
	body[@"warnings"] = warnings;
	if (!context.jsonRequested) {
		[context writeLine: [NSString stringWithFormat: @"%@ · %lu diagnostic%@",
							 valid ? @"valid" : @"invalid", (unsigned long)diagnostics.count,
							 diagnostics.count == 1 ? @"" : @"s"]];
		for (NSString *warning in warnings) [context writeErrorLine: [@"warning: " stringByAppendingString: warning]];
		for (NSDictionary *diagnostic in diagnostics) {
			[context writeErrorLine: [NSString stringWithFormat: @"%@: %@", diagnostic[@"code"], diagnostic[@"message"]]];
		}
	}
	if (!valid && context.jsonRequested) {
		NSString *code = diagnostics.firstObject[@"code"] ?: @"E_INPUT";
		MADCLICommandError *typed = [MADCLICommandError errorWithCode: code
															 reason: @"invalid"
															message: [NSString stringWithFormat: @"The document has %lu diagnostic%@.",
																	  (unsigned long)diagnostics.count,
																	  diagnostics.count == 1 ? @"" : @"s"]
															  phase: @"validate"];
		MADCLIOutcome *outcome = [MADCLIOutcome failure: typed];
		outcome.body = body;
		return outcome;
	}
	MADCLIOutcome *outcome = [MADCLIOutcome successWithBody: body];
	if (!valid) outcome.status = MADCLIExitStatusValidation;
	return outcome;
}

static MADCLIOutcome *MADCLIValidateCommand(MADCLIContext *context, NSError **error) {
	NSURL *url = MADCLIDocumentURL(context);
	MADCLIOutcome *failure = nil;
	MADCLIDocument *cliDocument = MADCLIOpenDocument(context, url, &failure);
	if (cliDocument == nil) return failure;
	id <MADDocumentDataProtocol> document = cliDocument.document;
	RptqDocument *model = document.activeDocumentModel;

	if (document.storeContext.store.isMADQLStore) {
		return MADCLIValidateMADQLCommand(context, document, model, url, error);
	}

	NSMutableArray<NSDictionary *> *diagnostics = [NSMutableArray array];
	NSMutableArray<NSString *> *warnings = [NSMutableArray array];
	NSArray<RptqQuery *> *queries = MADCLIQueriesInDocument(model);
	NSArray<RptqQuery *> *leaves = MADCLILeavesOfQueries(queries);

	NSError *graphError = nil;
	if (![model validateCompositionGraphWithError: &graphError]) {
		[diagnostics addObject: MADCLIDiagnosticObject(@"E_REFERENCE",
			MADCLIErrorText(graphError), nil, nil)];
	}
	if (queries.count == 0) {
		[warnings addObject: @"The document has no query."];
	}

	for (RptqQuery *query in queries) {
		if ([query isComposing]) {
			NSError *outputError = nil;
			if ([query orderedOutputFieldsWithError: &outputError] == nil) {
				[diagnostics addObject: MADCLIDiagnosticObject(@"E_REFERENCE",
					MADCLIErrorText(outputError), @(query.identifier), nil)];
			}
			continue;
		}
		if (query.inDatabase == nil) {
			[diagnostics addObject: MADCLIDiagnosticObject(@"E_SOURCE",
				[NSString stringWithFormat: @"The leaf query '%@' has no source database.", query.name ?: @"?"],
				@(query.identifier), nil)];
			continue;
		}
		NSError *sqlError = nil;
		if (MADCLILeafSQL(query, document, url, NSUIntegerMax, &sqlError) == nil) {
			MADCLICommandError *typed = MADCLIErrorFromNSError(sqlError, @"E_QUERY");
			[diagnostics addObject: MADCLIDiagnosticObject(typed.code,
				MADCLIErrorText(sqlError), @(query.identifier), nil)];
		}
	}

	BOOL live = [context.options hasOptionNamed: @"live"];
	if (!live) {
		for (NSString *authOption in @[ @"store", @"credential-map", @"credential-dir",
										@"prompt", @"credentials-stdin", @"password-stdin",
										@"user", @"expect-endpoint" ]) {
			if (![context.options hasOptionNamed: authOption]) continue;
			MADCLICredentialRequest *validation = [[MADCLICredentialRequest alloc] init];
			if (!MADCLIApplyAuthOptions(context, validation, error)) return nil;
			break;
		}
	}
	if (live && leaves.count > 0) {
		NSError *sourcesError = nil;
		MADCLIDocumentSources *sources = MADCLIDocumentSourcesForDocument(document, model, url, &sourcesError);
		if (sources == nil) return MADCLIOutcomeForFailure(sourcesError, @"E_SOURCE", @"bind");
		MADCLIOutcome *transportFailure = nil;
		if (!MADCLIApplyDocumentTransportOverrides(context, sources, &transportFailure)) return transportFailure;

		NSError *credentialError = nil;
		NSDictionary<NSString *, MADCredential *> *credentials =
			MADCLIResolveDocumentCredentials(context, sources, url, &credentialError);
		if (credentials == nil) return MADCLIOutcomeForFailure(credentialError, @"E_CREDENTIAL", @"credential");

		MADCLIValidateLeavesLive(sources.leaves, sources, credentials, diagnostics);
	}

	if (!MADFileSystemPathExists(document.urlDataTableCache.path, NULL)) {
		[warnings addObject: @"The document has no published result; run 'mad refresh' to create one."];
	}

	BOOL valid = diagnostics.count == 0;
	NSMutableDictionary *body = [NSMutableDictionary dictionary];
	body[@"ok"] = (valid ? @YES : @NO);
	body[@"valid"] = (valid ? @YES : @NO);
	body[@"diagnostics"] = diagnostics;
	body[@"warnings"] = warnings;

	if (!context.jsonRequested) {
		[context writeLine: [NSString stringWithFormat: @"%@ · %lu diagnostic%@",
							 valid ? @"valid" : @"invalid", (unsigned long)diagnostics.count,
							 diagnostics.count == 1 ? @"" : @"s"]];
		for (NSString *warning in warnings) [context writeErrorLine: [@"warning: " stringByAppendingString: warning]];
		for (NSDictionary *diagnostic in diagnostics) {
			NSMutableString *line = [NSMutableString stringWithFormat: @"%@: %@",
									 diagnostic[@"code"], diagnostic[@"message"]];
			if ([diagnostic[@"queryId"] isKindOfClass: [NSNumber class]]) {
				[line appendFormat: @" (query %@)", diagnostic[@"queryId"]];
			}
			if ([diagnostic[@"field"] isKindOfClass: [NSString class]]) {
				[line appendFormat: @" [field %@]", diagnostic[@"field"]];
			}
			[context writeErrorLine: line];
		}
	}

	if (!valid && context.jsonRequested) {
		NSString *code = diagnostics.firstObject[@"code"] ?: @"E_INPUT";
		MADCLICommandError *typed = [MADCLICommandError errorWithCode: code
															 reason: @"invalid"
															message: [NSString stringWithFormat:
																	  @"The document has %lu diagnostic%@.",
																	  (unsigned long)diagnostics.count,
																	  diagnostics.count == 1 ? @"" : @"s"]
															  phase: @"validate"];
		MADCLIOutcome *outcome = [MADCLIOutcome failure: typed];
		outcome.body = body;
		return outcome;
	}
	MADCLIOutcome *outcome = [MADCLIOutcome successWithBody: body];
	if (!valid) outcome.status = MADCLIExitStatusValidation;
	return outcome;
}

#pragma mark - refresh

static BOOL MADCLIDocumentParameterValues(MADCLIContext *context,
										  id <MADDocumentDataProtocol> document,
										  NSDictionary<NSString *, id> * _Nullable * _Nullable valuesOut,
										  NSError **error);

/// The saved document's published result, read from its shared cache.  A
/// session-mode refresh stages its preview in a private directory, so the
/// publication an independent reader sees is opened here rather than reported
/// from the session's rows.  Selection, parameter verification, pinning and
/// installation run under the shared publication lock.
static MADDataResult * _Nullable MADCLISharedPublishedResult(NSURL *url,
															NSDictionary<NSString *, id> * _Nullable parameterValues,
															MADCLIGenerationPins * _Nullable * _Nullable pinsOut) {
	NSError *error = nil;
	MADCLIDocument *published = [MADCLIDocument documentWithURL: url error: &error];
	if (published == nil) return nil;
	id <MADDocumentDataProtocol> document = published.document;
	MADCLIGenerationPins *pins = [[MADCLIGenerationPins alloc] init];
	NSURL *cacheDirectory = document.urlDataTableCache.URLByDeletingLastPathComponent;
	BOOL ran = MADPublicationWithLock(cacheDirectory, -1, NULL, ^BOOL(NSError **lockError) {
		NSDictionary *manifest = nil;
		MADCLIReceiptState state = MADCLIReadReceiptWithParameters(document, parameterValues, &manifest, lockError);
		if (state == MADCLIReceiptStateInvalid) return NO;
		if (state == MADCLIReceiptStateValid && MADCLIDocumentSupportsGenerationReceipts(document)) {
			NSString *generation = manifest[@"generation"];
			if (![generation isKindOfClass: [NSString class]]) return NO;
			if (![pins pinGeneration: generation inCacheDirectory: cacheDirectory
						alreadyLocked: YES error: lockError]) return NO;
			if (!MADCLIInstallGeneration(document, manifest, generation, lockError)) return NO;
		} else if (MADCLIDocumentIsHeadless(document)) {
			[document resetCache];
		}
		return YES;
	});
	if (!ran) return nil;
	if (pinsOut != NULL) *pinsOut = pins;
	return document.currentResult;
}

static MADCLIOutcome *MADCLIRefreshCommand(MADCLIContext *context, NSError **error) {
	NSURL *url = MADCLIDocumentURL(context);
	MADCLIOutcome *failure = nil;
	MADCLIDocument *cliDocument = MADCLIOpenDocument(context, url, &failure);
	if (cliDocument == nil) return failure;
	id <MADDocumentDataProtocol> document = cliDocument.document;
	RptqDocument *model = document.activeDocumentModel;

	RptqQuery *node = MADCLIResolveQuerySelection(context, model, &failure);
	if (node == nil) return failure;

	if ([context.options hasOptionNamed: @"rows"]) {
		NSError *rowsError = nil;
		NSNumber *rows = [context.options integerForOptionNamed: @"rows" minimum: 0
														maximum: NSIntegerMax error: &rowsError];
		if (rows == nil) return MADCLIOutcomeForFailure(rowsError, @"E_USAGE", @"parse");
		if (rows.unsignedIntegerValue > 0) {
			if (model.rootQuery != nil) {
				return MADCLIUsageFailure(@"--rows applies to a standard report; a composed document refreshes its whole graph.");
			}
			document.mainQuery.limitResults = rows.unsignedIntegerValue;
		}
	}

	NSError *sourcesError = nil;
	MADCLIDocumentSources *sources = MADCLIDocumentSourcesForDocument(document, model, url, &sourcesError);
	if (sources == nil) return MADCLIOutcomeForFailure(sourcesError, @"E_SOURCE", @"bind");
	if (!MADCLIApplyRefreshOverrides(context, document, model, sources, &failure)) return failure;
	if (!MADCLIApplyDocumentTransportOverrides(context, sources, &failure)) return failure;

	NSDate *started = [NSDate date];
	NSError *refreshError = nil;
	BOOL succeeded = MADCLIRefreshDocument(context, cliDocument, sources, url, &refreshError);
	NSTimeInterval elapsed = -[started timeIntervalSinceNow];
	if (elapsed < 0) elapsed = 0;

	BOOL sessionExecution = MADCLIUsesSessionExecution(context);
	MADDataResult *available = document.currentResult;
	MADCLIGenerationPins *sharedPins = nil;
	if (sessionExecution) {
		// The preview is not the document's publication; report the shared one
		// under its verified parameter identity and publication pin.
		NSDictionary<NSString *, id> *sharedParameterValues = nil;
		NSError *sharedParameterError = nil;
		if (MADCLIDocumentParameterValues(context, document, &sharedParameterValues, &sharedParameterError)) {
			available = MADCLISharedPublishedResult(url, sharedParameterValues, &sharedPins);
		} else {
			available = nil;
		}
	} else if (!succeeded) {
		if (MADCLIDocumentIsHeadless(document)) [document resetCache];
		else MADCLILoadPublishedCacheIfNeeded(document);
		available = document.currentResult ?: available;
	}

	NSUInteger rowCount = 0;
	MADDataResult *selectedResult = available;
	if (succeeded) {
		rowCount = document.numberOfResults;
		if (![node isLayoutRootInDocument: model]) {
			MADDataResult *nodeResult = document.nodeResults[@(node.identifier)];
			if (nodeResult != nil) {
				rowCount = nodeResult.numberOfRows;
				selectedResult = nodeResult;
			}
		}
	}

	NSMutableDictionary *body = [NSMutableDictionary dictionary];
	body[@"attempt"] = @{
		@"status": succeeded ? @"ok" : @"failed",
		@"rowCount": @(rowCount),
		@"elapsed": [NSDecimalNumber decimalNumberWithString:
			[NSString stringWithFormat: @"%.2f", elapsed]],
	};
	MADDataResult *reported = sessionExecution ? available : selectedResult;
	body[@"available"] = reported != nil ? MADCLIGenerationObject(reported) : [NSNull null];
	// `published` describes this attempt, not the definition's eligibility: a
	// failed refresh reported a publication it did not make.
	BOOL published = succeeded && !sessionExecution && MADCLIDocumentSupportsGenerationReceipts(document);
	body[@"published"] = published ? @YES : @NO;

	if (succeeded) {
		if (!context.jsonRequested) {
			if (!context.quiet) {
				NSString *generation = published ? (selectedResult.identifier ?: @"?") : @"preview";
				[context writeLine: [NSString stringWithFormat: @"refreshed %lu row%@ in %.2f s · %@",
									 (unsigned long)rowCount, rowCount == 1 ? @"" : @"s", elapsed, generation]];
			}
		}
		return [MADCLIOutcome successWithBody: body];
	}

	MADCLIOutcome *outcome = [MADCLIOutcome failure: MADCLIRefreshError(refreshError, sources)];
	outcome.body = body;
	if (!context.jsonRequested && reported != nil) {
		[context writeErrorLine: [NSString stringWithFormat:
			@"available: generation %@, %lu row%@ (the previous result is unchanged)",
			reported.identifier ?: @"?", (unsigned long)reported.numberOfRows,
			reported.numberOfRows == 1 ? @"" : @"s"]];
	}
	return outcome;
}

#pragma mark - result

static NSString * _Nullable MADCLIResultFormat(MADCLIContext *context, NSError * _Nullable * _Nullable error) {
	NSString *token = [context.options stringForOptionNamed: @"format"];
	if (token.length == 0) return context.jsonRequested ? @"json" : @"table";
	NSString *canonical = [MADCLIRowWriter formatNameForToken: token];
	if (canonical == nil) {
		if (error != NULL) *error = MADQLErrorMake(MADQLErrorUnsupported, @"E_UNSUPPORTED",
			[NSString stringWithFormat: @"'%@' is not a row format; use table, text, csv, json or ndjson.", token],
			@"parse", nil, nil);
		return nil;
	}
	if (context.jsonRequested && ![canonical isEqualToString: @"json"]) {
		if (error != NULL) *error = MADQLErrorMake(MADQLErrorInput, @"E_USAGE",
			@"--json and a non-JSON --format cannot share stdout.", @"parse", nil, nil);
		return nil;
	}
	return canonical;
}

static NSURL *MADCLIPublicationCacheDirectory(id <MADDocumentDataProtocol> document) {
	NSURL *cacheURL = document.urlDataTableCache;
	return cacheURL != nil ? [cacheURL URLByDeletingLastPathComponent] : nil;
}

/// Reads and validates the document's declared parameters for a cached or
/// pinned read.  A MADQL document requires its declarations; a non-MADQL
/// document rejects parameter options rather than ignoring them.
static BOOL MADCLIDocumentParameterValues(MADCLIContext *context,
										  id <MADDocumentDataProtocol> document,
										  NSDictionary<NSString *, id> * _Nullable * _Nullable valuesOut,
										  NSError **error) {
	RptqStoreContext *storeContext = document.storeContext;
	if (storeContext.store.isMADQLStore) {
		MADQLDocumentStoredProgram *program = [MADQLDocumentPersistence readProgramFromStore: storeContext.store error: error];
		if (program == nil) return NO;
		return MADCLIValidateParameterOptionsForStatement(context, program.statement, YES, valuesOut, error);
	}
	if ([context.options hasOptionNamed: @"param"] || [context.options hasOptionNamed: @"params"]) {
		if (error) *error = MADQLErrorMake(MADQLErrorInput, @"E_USAGE",
			@"This document declares no parameters; omit --param and --params.", @"bind", nil, nil);
		return NO;
	}
	if (valuesOut != NULL) *valuesOut = @{};
	return YES;
}

static BOOL MADCLIApplyGenerationPin(MADCLIContext *context,
									 id <MADDocumentDataProtocol> document,
									 RptqDocument *model,
									 RptqQuery *node,
									 NSDictionary<NSString *, id> *parameterValues,
									 MADCLIGenerationPins *pins,
									 NSError **error) {
	NSString *generation = [context.options stringForOptionNamed: @"generation"];
	if (![context.options hasOptionNamed: @"generation"]) return YES;
	if (generation.length == 0) {
		if (error) *error = MADCLIUsageError(@"--generation needs a token.");
		return NO;
	}
	NSURL *cacheDirectory = MADCLIPublicationCacheDirectory(document);
	int64_t selected = [node isLayoutRootInDocument: model] ? 0 : node.identifier;
	return MADPublicationWithLock(cacheDirectory, -1, error, ^BOOL(NSError **lockError) {
		NSDictionary *manifest = nil;
		MADCLIReceiptState state = MADCLIReadReceiptWithParameters(document, parameterValues, &manifest, lockError);
		if (state == MADCLIReceiptStateInvalid) return NO;
		if (state != MADCLIReceiptStateValid) {
			if (lockError) *lockError = MADQLErrorMake(MADQLErrorInput, @"E_GENERATION",
				@"The document has no generation receipt; refresh it once under this build.",
				@"result", nil, nil);
			return NO;
		}
		if (!MADCLIVerifyGenerationWithParameters(manifest, document, generation, parameterValues, lockError)) return NO;
		int64_t owner = MADCLIQueryIdentifierForGeneration(manifest, generation);
		if (owner != selected) {
			if (lockError) *lockError = MADQLErrorMake(MADQLErrorInput, @"E_GENERATION",
				[NSString stringWithFormat: @"The generation '%@' belongs to another query.", generation],
				@"result", nil, nil);
			return NO;
		}
		if (![pins pinGeneration: generation inCacheDirectory: cacheDirectory alreadyLocked: YES error: lockError]) return NO;
		return MADCLIInstallGeneration(document, manifest, generation, lockError);
	});
}

/// Loads the receipt's root generation from its retained, immutable map while
/// holding the shared publication lock, acquiring durable pins for every
/// generation in the receipt before the lock is released.  A legacy cache is
/// loaded from the stable map and its installed generation pinned under the
/// same lock; a platform that cannot install a retained map keeps the
/// legacy-compatible stable read.
static BOOL MADCLILoadCurrentReceipt(id <MADDocumentDataProtocol> document,
									 NSDictionary<NSString *, id> *parameterValues,
									 NSDictionary * _Nullable * _Nullable manifestOut,
									 MADCLIGenerationPins *pins,
									 NSError **error) {
	NSURL *cacheDirectory = MADCLIPublicationCacheDirectory(document);
	__block NSDictionary *selectedManifest = nil;
	BOOL ok = MADPublicationWithLock(cacheDirectory, -1, error, ^BOOL(NSError **lockError) {
		NSDictionary *manifest = nil;
		MADCLIReceiptState state = MADCLIReadReceiptWithParameters(document, parameterValues, &manifest, lockError);
		if (state == MADCLIReceiptStateInvalid) return NO;
		if (state == MADCLIReceiptStateValid && MADCLIDocumentSupportsGenerationReceipts(document)) {
			for (NSString *token in MADCLIManifestGenerationTokens(manifest)) {
				if (![pins pinGeneration: token inCacheDirectory: cacheDirectory alreadyLocked: YES error: lockError]) return NO;
			}
			NSString *generation = manifest[@"generation"];
			if (!MADCLIInstallGeneration(document, manifest, generation, lockError)) return NO;
			selectedManifest = manifest;
			return YES;
		}
		MADCLILoadPublishedCacheIfNeeded(document);
		if (document.currentResult == nil) {
			NSError *legacyError = MADCLIPublicationLoadError(document);
			if (legacyError != nil) {
				if (lockError) *lockError = legacyError;
				return NO;
			}
		}
		NSString *installed = document.currentResult.identifier;
		if (installed.length > 0) {
			if (![pins pinGeneration: installed inCacheDirectory: cacheDirectory alreadyLocked: YES error: lockError]) return NO;
		}
		selectedManifest = manifest;
		return YES;
	});
	if (!ok) return NO;
	if (manifestOut != NULL) *manifestOut = selectedManifest;
	return YES;
}

static BOOL MADCLICheckResultAge(MADCLIContext *context,
								 id <MADDocumentDataProtocol> document,
								 NSDictionary<NSString *, id> *parameterValues,
								 NSError **error) {
	if (![context.options hasOptionNamed: @"max-age-seconds"]) return YES;
	// Age is a property of the verified publication, never a file timestamp.
	// If another writer replaced the receipt after this result was installed,
	// its token is absent and the result is stale rather than newly fresh.
	NSDictionary *manifest = nil;
	if (MADCLIReadReceiptWithParameters(document, parameterValues, &manifest, NULL) != MADCLIReceiptStateValid) {
		manifest = nil;
	}
	NSDate *published = nil;
	NSString *installedGeneration = document.currentResult.identifier;
	if (installedGeneration.length == 0) {
		// A node-pinned read installs nodeResults, not currentResult.
		for (MADDataResult *node in document.nodeResults.allValues) {
			if (node.identifier.length > 0) {
				installedGeneration = node.identifier;
				break;
			}
		}
	}
	if (manifest != nil && installedGeneration.length > 0) {
		id rootGeneration = manifest[@"generation"];
		BOOL known = [rootGeneration isKindOfClass: [NSString class]] &&
			[rootGeneration isEqualToString: installedGeneration];
		NSDictionary *nodes = manifest[@"nodes"];
		if (!known && [nodes isKindOfClass: [NSDictionary class]]) {
			for (NSString *key in nodes) {
				id node = nodes[key];
				if (![node isKindOfClass: [NSDictionary class]]) continue;
				id token = node[@"generation"];
				if ([token isKindOfClass: [NSString class]] &&
					[token isEqualToString: installedGeneration]) {
					known = YES;
					break;
				}
			}
		}
		if (known) published = MADCLIManifestPublishedAt(manifest);
	}
	return MADCLICheckPublicationAge(context, published, error);
}

static void MADCLIDiscardOwnedStagingFile(MADFileSystemOwnedFile *file) {
	if (file == nil) return;
	NSError *cleanupError = nil;
	if (![file removeOwnedFileWithError:&cleanupError] && cleanupError != nil) {
		fprintf(stderr, "mad: warning: %s\n", cleanupError.localizedDescription.UTF8String ?: "the staging file was preserved");
	}
	[file close];
}

static MADCLIOutcome *MADCLIResultDeliverPrepared(MADCLIContext *context,
												   RptqQuery *node,
												   MADReportExportSource *source,
												   NSString *generation,
												   NSDictionary<NSString *, NSString *> *summaryVerification,
												   BOOL (^ _Nullable revalidate)(NSError **),
												   NSError **error) {
	NSString *format = MADCLIResultFormat(context, error);
	if (format == nil) return MADCLIOutcomeForFailure(error ? *error : nil, @"E_USAGE", @"parse");
	if (([context.options hasOptionNamed: @"vertical"] || [context.options hasOptionNamed: @"width"]) &&
		![format isEqualToString: @"table"] && ![format isEqualToString: @"text"]) {
		return MADCLIUsageFailure(@"--vertical and --width apply only to the table and text formats.");
	}
	if (!context.jsonRequested && [format isEqualToString: @"json"] &&
		[[context.options stringForOptionNamed: @"out"] isEqualToString: @"-"]) {
		return MADCLIUsageFailure(@"--format json is not streamable; use ndjson for --out -.");
	}

	NSArray<MADQueryColumn *> *allColumns = MADCLIColumnsFromSource(source);
	MADQueryResult *metadata = MADCLIMetadataResult(allColumns, source.numberOfRows, NO, generation);

	BOOL limitExplicit = [context.options hasOptionNamed: @"limit"];
	long long limit = 0;
	if (limitExplicit) {
		NSError *limitError = nil;
		NSNumber *value = [context.options integerForOptionNamed: @"limit" minimum: 0
														 maximum: NSIntegerMax error: &limitError];
		if (value == nil) return MADCLIUsageFailure(limitError.localizedDescription ?: @"--limit is not a number.");
		limit = value.longLongValue;
	}
	NSError *offsetError = nil;
	NSNumber *offsetValue = [context.options integerForOptionNamed: @"offset" minimum: 0
														   maximum: NSIntegerMax error: &offsetError];
	if (offsetValue == nil && offsetError != nil) {
		return MADCLIUsageFailure(offsetError.localizedDescription ?: @"--offset is not a number.");
	}
	NSUInteger offset = offsetValue.unsignedIntegerValue;
	NSString *columnsText = [context.options stringForOptionNamed: @"columns"];
	NSArray<NSString *> *columns = columnsText.length > 0
		? [columnsText componentsSeparatedByString: @","] : nil;
	BOOL summary = [context.options hasOptionNamed: @"summary"];

	if (summary) {
		NSString *summaryFormat = [context.options stringForOptionNamed: @"format"];
		if (summaryFormat.length > 0 && ![[MADCLIRowWriter formatNameForToken: summaryFormat] isEqualToString: @"json"]) {
			return MADCLIUsageFailure(@"--summary writes JSON metadata; use --format json or omit --format.");
		}
		MADQueryResult *displayed = metadata;
		if (columns.count > 0) {
			NSError *columnError = nil;
			NSArray<MADQueryColumn *> *selected = MADCLIColumnsForResult(metadata, columns, &columnError);
			if (selected == nil) return MADCLIUsageFailure(MADCLIErrorText(columnError));
			displayed = MADCLIMetadataResult(selected, metadata.rowCount, NO, metadata.generation);
		}
		NSDictionary *summaryObject = MADCLIResultSummaryObject(displayed, node, summaryVerification);

		NSString *outOption = [context.options stringForOptionNamed: @"out"];
		NSString *resolvedOut = outOption.length > 0 ? [context resolvePath: outOption] : nil;
		if (resolvedOut.length > 0 && ![resolvedOut isEqualToString: @"-"]) {
			NSError *preflightError = nil;
			if (!MADCLIPreflightExportDestination([NSURL fileURLWithPath: resolvedOut],
												  MADCLIDocumentURL(context), &preflightError)) {
				return MADCLIOutcomeForFailure(preflightError, @"E_OUTPUT", @"output");
			}
			if ([context.options hasOptionNamed: @"no-clobber"] &&
				MADFileSystemPathExists(resolvedOut, NULL)) {
				return [MADCLIOutcome failure: [MADCLICommandError errorWithCode: @"E_CONFLICT"
																   reason: @"exists"
																  message: [NSString stringWithFormat:
																			@"The destination '%@' already exists.", resolvedOut]
																	phase: @"output"]];
			}
			NSError *revalidateError = nil;
			if (revalidate != nil && !revalidate(&revalidateError)) {
				return MADCLIOutcomeForFailure(MADCLIVerifiedDeliveryError(revalidateError, @"read"), @"E_GENERATION", @"read");
			}
			NSError *directoryError = nil;
			if (!MADFileSystemCreateDirectoryAtPath([resolvedOut stringByDeletingLastPathComponent], YES, nil, &directoryError)) {
				return MADCLIOutcomeForFailure(directoryError, @"E_OUTPUT", @"output");
			}
			NSData *data = MADCLIJSONData(summaryObject, error);
			if (data == nil) return MADCLIOutcomeForFailure(error ? *error : nil, @"E_OUTPUT", @"output");
			if (!MADFileSystemWriteDataAtomicallyToPath(resolvedOut, data, error)) {
				return MADCLIOutcomeForFailure(error ? *error : nil, @"E_OUTPUT", @"output");
			}
			if (!context.jsonRequested) {
				[context writeErrorLine: [NSString stringWithFormat: @"wrote %@ (%lu bytes)",
										  resolvedOut, (unsigned long)data.length]];
			}
			return [MADCLIOutcome successWithBody: @{
				@"path": resolvedOut,
				@"format": @"json",
				@"bytes": @(data.length),
				@"rowCount": @(displayed.rowCount),
			}];
		}
		NSError *revalidateError = nil;
		if (revalidate != nil && !revalidate(&revalidateError)) {
			return MADCLIOutcomeForFailure(MADCLIVerifiedDeliveryError(revalidateError, @"read"), @"E_GENERATION", @"read");
		}
		if (context.jsonRequested) return [MADCLIOutcome successWithBody: summaryObject];
		[context writeLine: [NSString stringWithFormat: @"query       #%lld \"%@\"",
							 (long long)node.identifier, node.name ?: @"(unnamed)"]];
		[context writeLine: [NSString stringWithFormat: @"generation  %@",
							 displayed.generation ?: @"(none)"]];
		[context writeLine: [NSString stringWithFormat: @"rows        %lu",
							 (unsigned long)displayed.rowCount]];
		[context writeLine: [NSString stringWithFormat: @"columns     %lu",
							 (unsigned long)displayed.columns.count]];
		for (MADQueryColumn *column in displayed.columns) {
			[context writeLine: [NSString stringWithFormat: @"  %@  %@  %@",
								 column.key, column.name, column.typeName]];
		}
		return [MADCLIOutcome successWithBody: summaryObject];
	}

	BOOL dataFormat = [format isEqualToString: @"csv"] || [format isEqualToString: @"json"] ||
		[format isEqualToString: @"ndjson"];
	NSUInteger sliceTotal = 0, sliceReturned = 0;
	BOOL sliceTruncated = NO;
	NSArray<MADQueryColumn *> *selectedColumns = nil;
	MADCLIResultRowCursor *cursor = nil;

	if (dataFormat) {
		NSError *columnError = nil;
		selectedColumns = MADCLIColumnsForResult(metadata, columns, &columnError);
		if (selectedColumns == nil) {
			if ([columnError.domain isEqualToString: MADCLIOutputErrorDomain]) {
				return MADCLIUsageFailure(MADCLIErrorText(columnError));
			}
			return MADCLIOutcomeForFailure(columnError, @"E_OUTPUT", @"output");
		}
		sliceTotal = source.enumerableRowCount;
		NSUInteger start = offset > sliceTotal ? sliceTotal : offset;
		NSUInteger end = sliceTotal;
		if (limitExplicit) {
			NSUInteger requested = (NSUInteger)limit;
			NSUInteger available = sliceTotal - start;
			end = requested < available ? start + requested : sliceTotal;
		}
		sliceReturned = end - start;
		sliceTruncated = (start > 0 || end < sliceTotal);
		cursor = [[MADCLIResultRowCursor alloc] initWithSource: source
													   columns: selectedColumns
														 start: start
														 limit: sliceReturned];
		NSError *cursorError = nil;
		if (![cursor openWithError: &cursorError]) {
			return MADCLIOutcomeForFailure(cursorError, @"E_OUTPUT", @"output");
		}
	}

	MADCLIRowOptions *rowOptions = [[MADCLIRowOptions alloc] init];
	rowOptions.format = [format isEqualToString: @"text"] ? MADCLIRowFormatText :
						[format isEqualToString: @"csv"] ? MADCLIRowFormatCSV :
						[format isEqualToString: @"ndjson"] ? MADCLIRowFormatNDJSON : MADCLIRowFormatTable;
	rowOptions.displayLimit = (NSInteger)limit;
	rowOptions.displayLimitIsExplicit = limitExplicit;
	rowOptions.offset = offset;
	rowOptions.selectedColumnKeys = columns;
	NSError *widthError = nil;
	NSNumber *width = [context.options integerForOptionNamed: @"width" minimum: 1
													 maximum: 4096 error: &widthError];
	if (width == nil && widthError != nil) {
		[cursor close];
		return MADCLIUsageFailure(widthError.localizedDescription ?: @"--width is not a number.");
	}
	rowOptions.width = width.unsignedIntegerValue;
	rowOptions.vertical = [context.options hasOptionNamed: @"vertical"];
	rowOptions.color = context.color && [format isEqualToString: @"table"];

	NSError *outputError = nil;
	MADCLIOutcome *outcome = nil;
	NSString *displayedGeneration = generation ?: source.result.identifier;

	if (dataFormat) {
		NSString *rowsMarker = [NSString stringWithFormat: @"__MADCLI_ROWS_%@__", NSUUID.UUID.UUIDString];
		NSDictionary *bodyShell = MADCLIResultJSONShellObject(selectedColumns,
															  sliceTotal, sliceReturned, sliceTruncated,
															  displayedGeneration, node, rowsMarker);
		MADCLINextRow nextRow = ^NSArray * _Nullable(NSError * _Nullable __autoreleasing *rowError) {
			return [cursor nextRowWithError: rowError];
		};
		NSString *outOption = [context.options stringForOptionNamed: @"out"];
		NSString *resolvedOut = outOption.length > 0 ? [context resolvePath: outOption] : nil;
		BOOL toStdout = resolvedOut.length == 0 || [resolvedOut isEqualToString: @"-"];
		if (context.jsonRequested) {
			if (toStdout) {
				MADCLIOutcome *shellOutcome = [MADCLIOutcome successWithBody: bodyShell];
				NSDictionary *envelopeShell = [shellOutcome envelopeForCommand: context.commandPath];
				outcome = [MADCLIOutcome success];
				outcome.JSONStreamWriter = ^BOOL(FILE *output, NSError * _Nullable __autoreleasing *streamError) {
					NSError *writeError = MADCLIWriteContentAtomicallyToStdoutWithValidation(output,
						^NSError * _Nullable(FILE *file) {
							return [MADCLIRowWriter writeJSONForColumns: selectedColumns
														   shellObject: envelopeShell
															rowsMarker: rowsMarker
															   nextRow: nextRow
																toFile: file];
						},
						^NSError * _Nullable(void) {
							if (revalidate == nil) return nil;
							MADVerifiedRowAccessRunTestInterlock(@"json_stdout_before_final_revalidation");
							NSError *revalidateError = nil;
							if (!revalidate(&revalidateError)) {
								return MADCLIVerifiedDeliveryError(revalidateError, @"output");
							}
							return nil;
						});
					[cursor close];
					if (writeError != nil) {
						if (streamError != NULL) *streamError = writeError;
						return NO;
					}
					return YES;
				};
			} else {
				MADCLIContentWriter content = ^NSError * _Nullable(FILE *file) {
					NSError *writeError = [MADCLIRowWriter writeJSONForColumns: selectedColumns
																shellObject: bodyShell
																 rowsMarker: rowsMarker
																	 nextRow: nextRow
																	 toFile: file];
					[cursor close];
					if (writeError != nil) return writeError;
					NSError *revalidateError = nil;
					if (revalidate != nil && !revalidate(&revalidateError)) {
						return MADCLIVerifiedDeliveryError(revalidateError, @"output");
					}
					return nil;
				};
				outcome = MADCLIDeliverContent(context, @"json", sliceTotal, sliceReturned, content, &outputError);
			}
		} else {
			MADCLIContentWriter content = ^NSError * _Nullable(FILE *file) {
				NSError *writeError = nil;
				if ([format isEqualToString: @"csv"]) {
					writeError = [MADCLIRowWriter writeCSVForColumns: selectedColumns nextRow: nextRow toFile: file];
				} else if ([format isEqualToString: @"ndjson"]) {
					writeError = [MADCLIRowWriter writeNDJSONForColumns: selectedColumns
															   rowCount: sliceTotal
															  truncated: sliceTruncated
																nextRow: nextRow
																 toFile: file];
				} else {
					writeError = [MADCLIRowWriter writeJSONForColumns: selectedColumns
														  shellObject: bodyShell
														   rowsMarker: rowsMarker
															  nextRow: nextRow
															   toFile: file];
				}
				[cursor close];
				if (writeError != nil) return writeError;
				NSError *revalidateError = nil;
				if (revalidate != nil && !revalidate(&revalidateError)) {
					return MADCLIVerifiedDeliveryError(revalidateError, @"output");
				}
				return nil;
			};
			outcome = MADCLIDeliverContent(context, format, sliceTotal, sliceReturned, content, &outputError);
		}
	} else {
		NSUInteger available = source.enumerableRowCount;
		NSUInteger reportedTotal = source.numberOfRows;
		MADCLIContentWriter content = ^NSError * _Nullable(FILE *file) {
			NSError *columnError = nil;
			NSArray<MADQueryColumn *> *selected = MADCLIColumnsForResult(metadata, columns, &columnError);
			if (selected == nil) return columnError;
			NSUInteger total = MAX(reportedTotal, available);
			NSUInteger pageStart = MIN(offset, available);
			NSUInteger limitRows = MADCLITablePageRowLimit(rowOptions.displayLimit,
														   rowOptions.displayLimitIsExplicit,
														   available, pageStart);
			NSUInteger remaining = available - pageStart;
			NSUInteger shown = MIN(limitRows, remaining);
			BOOL hasMore = (pageStart + shown < available) || (total > pageStart + shown);
			NSMutableArray<NSArray *> *pageRows = [NSMutableArray arrayWithCapacity: shown];
			NSError *readError = nil;
			MADCLIResultRowCursor *pageCursor = [[MADCLIResultRowCursor alloc] initWithSource: source
																					columns: selected
																					  start: pageStart
																					  limit: shown];
			if (![pageCursor openWithError: &readError]) {
				[pageCursor close];
				return readError;
			}
			BOOL done = NO;
			while (!done) {
				@autoreleasepool {
					NSError *rowError = nil;
					NSArray *row = [pageCursor nextRowWithError: &rowError];
					if (row != nil) {
						[pageRows addObject: row];
					} else {
						if (rowError != nil) readError = rowError;
						done = YES;
					}
				}
			}
			[pageCursor close];
			if (readError != nil) return readError;
			NSError *revalidateError = nil;
			if (revalidate != nil && !revalidate(&revalidateError)) {
				return MADCLIVerifiedDeliveryError(revalidateError, @"output");
			}
			return [MADCLITableWriter writeColumns: selected
											  rows: pageRows
											 total: total
											 shown: shown
										   hasMore: hasMore
										   options: rowOptions
											toFile: file];
		};
		outcome = MADCLIDeliverContent(context, format, reportedTotal, available, content, &outputError);
	}

	if (outcome == nil) {
		if ([outputError.domain isEqualToString: MADCLIOutputErrorDomain] &&
			outputError.code == MADCLIOutputErrorUnknownColumn) {
			return MADCLIUsageFailure(MADCLIErrorText(outputError));
		}
		return MADCLIOutcomeForFailure(outputError, @"E_OUTPUT", @"output");
	}
	return outcome;
}

static MADCLIOutcome *MADCLIResultCommand(MADCLIContext *context, NSError **error) {
	NSURL *url = MADCLIDocumentURL(context);
	MADCLIOutcome *failure = nil;
	MADCLIDocument *cliDocument = MADCLIOpenDocument(context, url, &failure);
	if (cliDocument == nil) return failure;
	id <MADDocumentDataProtocol> document = cliDocument.document;
	RptqDocument *model = document.activeDocumentModel;

	RptqQuery *node = MADCLIResolveQuerySelection(context, model, &failure);
	if (node == nil) return failure;

	NSDictionary<NSString *, id> *parameterValues = nil;
	NSError *parameterError = nil;
	if (!MADCLIDocumentParameterValues(context, document, &parameterValues, &parameterError)) {
		return MADCLIOutcomeForFailure(parameterError, @"E_BINDING", @"result");
	}

	MADVerifiedResultDelivery *verifiedDelivery = nil;
	BOOL verifiedProvisioned = NO;
	NSError *providerError = nil;
	if (!MADCLIAcquireVerifiedDelivery(context, url, &verifiedDelivery, &verifiedProvisioned, &providerError)) {
		return MADCLIVerifiedFailureOutcome(nil, nil, providerError, @"read");
	}
	if (verifiedProvisioned) {
		MADVerifiedResultDelivery *delivery = verifiedDelivery;
		NSError *deliveryError = nil;
		if (![delivery bindToDocumentAtURL: url document: document
				  normalizedParameterValues: parameterValues error: &deliveryError]) {
			return MADCLIVerifiedFailureOutcome(delivery, nil, deliveryError, @"read");
		}
		BOOL rootSelected = [node isLayoutRootInDocument: model];
		NSString *queryIdentifier = rootSelected ? @"0"
			: [NSString stringWithFormat: @"%lld", (long long)node.identifier];
		RptqQuery *exportQuery = rootSelected ? nil : node;
		if (![delivery hasEntryForQueryIdentifier: queryIdentifier]) {
			NSError *missing = MADQLErrorMake(MADQLErrorInput, @"E_GENERATION",
				@"The requested result is not part of the verified publication.", @"read", nil, nil);
			return MADCLIVerifiedFailureOutcome(delivery, nil, missing, @"read");
		}
		BOOL hasGeneration = [context.options hasOptionNamed: @"generation"];
		NSString *requestedGeneration = hasGeneration
			? [context.options stringForOptionNamed: @"generation"] : nil;
		if (hasGeneration && requestedGeneration.length == 0) {
			[delivery closeWithError: NULL];
			return MADCLIOutcomeForFailure(MADCLIUsageError(@"--generation needs a token."), @"E_GENERATION", @"read");
		}
		if (![delivery validateRequestedGeneration: requestedGeneration
								forQueryIdentifier: queryIdentifier error: &deliveryError]) {
			return MADCLIVerifiedFailureOutcome(delivery, nil, deliveryError, @"read");
		}
		if (!MADCLICheckVerifiedResultAge(context, delivery.executedAt, &deliveryError)) {
			[delivery closeWithError: NULL];
			return MADCLIOutcomeForFailure(deliveryError, @"E_STALE", @"read");
		}
		BOOL summary = [context.options hasOptionNamed: @"summary"];
		if (summary) {
			MADVerifiedResultView *view = [delivery structureViewForQueryIdentifier: queryIdentifier
																		 freshContent: NO
																				error: &deliveryError];
			if (!view.structurallyAvailable || view.failureError != nil || view.cancelled) {
				return MADCLIVerifiedFailureOutcome(delivery, nil, view.failureError ?: deliveryError, @"read");
			}
			MADReportExportSource *source = [delivery newPresentationSourceForQueryIdentifier: queryIdentifier
																					document: document
																					   query: exportQuery
																			   structureView: view
																					   error: &deliveryError];
			if (source == nil) {
				return MADCLIVerifiedFailureOutcome(delivery, nil, deliveryError, @"read");
			}
			MADCLIOutcome *outcome = MADCLIResultDeliverPrepared(context, node, source, view.generation,
				MADCLIVerificationObjectForView(view, NO),
				^BOOL(NSError **revalidateError) {
					return [delivery revalidateView: view error: revalidateError];
				}, error);
			MADCLICloseVerifiedSource(source);
			[delivery closeWithError: NULL];
			return outcome;
		}
		MADVerifiedResultView *view = [delivery consumeViewForQueryIdentifier: queryIdentifier
																  freshContent: YES
																		 error: &deliveryError];
		if (!view.mayConsumeRows || view.failureError != nil || view.cancelled) {
			return MADCLIVerifiedFailureOutcome(delivery, nil, view.failureError ?: deliveryError, @"read");
		}
		MADReportExportSource *source = [delivery newExportSourceForQueryIdentifier: queryIdentifier
																		 document: document
																			query: exportQuery
																	  consumeView: view
																			error: &deliveryError];
		if (source == nil) {
			return MADCLIVerifiedFailureOutcome(delivery, nil, deliveryError, @"read");
		}
		MADCLIOutcome *outcome = MADCLIResultDeliverPrepared(context, node, source, view.generation,
			MADCLIVerificationObjectForView(view, NO),
			^BOOL(NSError **revalidateError) {
				return [delivery revalidateView: view error: revalidateError];
			}, error);
		if (outcome != nil && outcome.JSONStreamWriter != nil) {
			MADCLIJSONStreamWriter originalWriter = outcome.JSONStreamWriter;
			outcome.JSONStreamWriter = ^BOOL(FILE *output, NSError * _Nullable __autoreleasing *streamError) {
				BOOL ok = originalWriter(output, streamError);
				MADCLICloseVerifiedSource(source);
				[delivery closeWithError: NULL];
				return ok;
			};
		} else {
			MADCLICloseVerifiedSource(source);
			[delivery closeWithError: NULL];
		}
		return outcome;
	}

	MADCLIGenerationPins *pins = [[MADCLIGenerationPins alloc] init];

	NSString *publicationStructure = @"legacy";
	BOOL hasGeneration = [context.options hasOptionNamed: @"generation"];
	if (hasGeneration) {
		NSError *pinError = nil;
		if (!MADCLIApplyGenerationPin(context, document, model, node, parameterValues, pins, &pinError)) {
			return MADCLIOutcomeForFailure(pinError, @"E_GENERATION", @"read");
		}
		publicationStructure = @"verified";
	} else {
		NSDictionary *manifest = nil;
		NSError *receiptError = nil;
		if (!MADCLILoadCurrentReceipt(document, parameterValues, &manifest, pins, &receiptError)) {
			return MADCLIOutcomeForFailure(receiptError, @"E_GENERATION", @"read");
		}
		publicationStructure = manifest != nil ? @"verified" : @"legacy";
		// A node's in-memory result does not survive a reopen; the receipt's
		// node generation is what makes `result --query N` work offline.
		if (![node isLayoutRootInDocument: model] && document.nodeResults[@(node.identifier)] == nil) {
			NSDictionary *nodes = manifest[@"nodes"];
			NSString *token = [nodes isKindOfClass: [NSDictionary class]]
				? nodes[@(node.identifier).stringValue][@"generation"] : nil;
			if (token.length > 0) {
				NSError *installError = nil;
				if (!MADCLIInstallGeneration(document, manifest, token, &installError)) {
					return MADCLIOutcomeForFailure(installError, @"E_GENERATION", @"read");
				}
			}
		}
	}
	if (!MADCLICheckResultAge(context, document, parameterValues, error)) return nil;

	MADDataResult *published = [node isLayoutRootInDocument: model]
		? document.currentResult : document.nodeResults[@(node.identifier)];
	if (published == nil) return MADCLINoResultFailure();

	RptqQuery *exportQuery = [node isLayoutRootInDocument: model] ? nil : node;
	NSError *sourceError = nil;
	MADReportExportSource *source = [MADReportExportSource sourceWithDocument: document
																		query: exportQuery
																		error: &sourceError];
	if (source == nil) {
		NSString *fallback = ([sourceError.domain isEqualToString: @"MADReportExport"] &&
							  (sourceError.code == 3 || sourceError.code == MADReportExportErrorNoEligibleResult)) ? @"E_NO_RESULT" : @"E_QUERY";
		return MADCLIOutcomeForFailure(sourceError, fallback, @"read");
	}
	return MADCLIResultDeliverPrepared(context, node, source, source.result.identifier,
		MADCLIVerificationObject(publicationStructure, NO), nil, error);
}

#pragma mark - export and write

/// Everything that can be known to fail before a live refresh is checked here:
/// the destination is not the document, not a hard link to it, and its parent
/// directory exists and accepts a file.  A failed export must not leave a new
/// generation behind.
static MADCLIOutcome *MADCLIExportCommand(MADCLIContext *context, NSError **error) {
	NSString *formatToken = [context.options stringForOptionNamed: @"format"];
	if (formatToken.length == 0) return MADCLIUsageFailure(@"export needs --format NAME.");

	NSString *format = formatToken.lowercaseString;
	Class <MADReportExporting> exporterClass = [MADReportExporterRegistry exporterClassForFormat: format];
	if (exporterClass == Nil) {
		return [MADCLIOutcome failure: [MADCLICommandError errorWithCode: @"E_UNSUPPORTED"
														   reason: @"unknown_format"
														  message: [NSString stringWithFormat:
			@"'%@' is not a format in this build; it has %@.", format,
			[[MADReportExporterRegistry registeredFormatNames] componentsJoinedByString: @", "]]
															phase: @"parse"]];
	}
	if (![exporterClass isAvailable]) {
		return [MADCLIOutcome failure: [MADCLICommandError errorWithCode: @"E_UNSUPPORTED"
														   reason: @"unavailable"
														  message: [NSString stringWithFormat:
			@"'%@' is not available in this build: %@", format,
			[exporterClass unavailableReason] ?: @"no reason given"]
															phase: @"export"]];
	}

	BOOL exactValues = [context.options hasOptionNamed: @"exact"];
	if (exactValues &&
		(![exporterClass respondsToSelector: @selector(supportsExactValues)] ||
		 ![exporterClass supportsExactValues])) {
		return [MADCLIOutcome failure: [MADCLICommandError errorWithCode: @"E_UNSUPPORTED"
														   reason: @"exact_unavailable"
														  message: [NSString stringWithFormat:
			@"--exact needs an exporter that produces exact typed values; --format %@ cannot.", format]
															phase: @"parse"]];
	}

	NSString *outOption = [context.options stringForOptionNamed: @"out"];
	BOOL toStdout = outOption.length == 0 || [outOption isEqualToString: @"-"];
	NSURL *outURL = toStdout ? nil : [NSURL fileURLWithPath: [context resolvePath: outOption]];
	if ([exporterClass requiresOutputPath] && outURL == nil) {
		return MADCLIUsageFailure([NSString stringWithFormat: @"export: --format %@ needs --out PATH.", format]);
	}
	if (context.jsonRequested && outURL == nil) {
		return MADCLIUsageFailure(@"--json needs --out PATH; the artifact cannot share stdout with the envelope.");
	}
	if (outURL != nil && [context.options hasOptionNamed: @"no-clobber"] &&
		MADFileSystemPathExists(outURL.path, NULL)) {
		return [MADCLIOutcome failure: [MADCLICommandError errorWithCode: @"E_CONFLICT"
														   reason: @"exists"
														  message: [NSString stringWithFormat:
			@"The destination '%@' already exists.", outURL.path]
															phase: @"output"]];
	}

	NSURL *url = MADCLIDocumentURL(context);
	NSError *preflightError = nil;
	if (!MADCLIPreflightExportDestination(outURL, url, &preflightError)) {
		return MADCLIOutcomeForFailure(preflightError, @"E_OUTPUT", @"output");
	}
	MADCLIOutcome *failure = nil;
	MADCLIDocument *cliDocument = MADCLIOpenDocument(context, url, &failure);
	if (cliDocument == nil) return failure;
	id <MADDocumentDataProtocol> document = cliDocument.document;
	RptqDocument *model = document.activeDocumentModel;

	RptqQuery *node = MADCLIResolveQuerySelection(context, model, &failure);
	if (node == nil) return failure;

	NSDictionary<NSString *, id> *parameterValues = nil;
	NSError *parameterError = nil;
	if (!MADCLIDocumentParameterValues(context, document, &parameterValues, &parameterError)) {
		return MADCLIOutcomeForFailure(parameterError, @"E_BINDING", @"export");
	}
	MADCLIGenerationPins *pins = [[MADCLIGenerationPins alloc] init];
	MADVerifiedResultDelivery *verifiedDelivery = nil;
	MADVerifiedResultView *verifiedConsumeView = nil;
	MADVerifiedRenderBinding *verifiedRenderBinding = nil;
	MADReportExportSource *verifiedSource = nil;
	BOOL verifiedPath = NO;
	NSString *verifiedGeneration = nil;
	RptqQuery *exportQuery = [node isLayoutRootInDocument: model] ? nil : node;

	// Presentation options are validated before a live refresh or credential
	// acquisition so a request that cannot be rendered never touches a source.
	NSString *labelsPath = [context.options stringForOptionNamed: @"labels"];
	NSString *reportLocale = [context.options stringForOptionNamed: @"report-locale"];
	NSString *timeZone = [context.options stringForOptionNamed: @"time-zone"];
	if (timeZone.length > 0 && ![timeZone isEqualToString: @"UTC"] && ![timeZone isEqualToString: @"Etc/UTC"]) {
		return MADCLIUsageFailure(@"This build applies only UTC as --time-zone for report data.");
	}
	NSDictionary *labelCatalog = nil;
	if (labelsPath.length > 0) {
		NSError *labelError = nil;
		labelCatalog = MADCLIStrictJSONObjectFromFile([context resolvePath: labelsPath], &labelError);
		if (labelCatalog == nil) return MADCLIOutcomeForFailure(labelError, @"E_INPUT", @"labels");
		if (reportLocale.length > 0 && ![labelCatalog[@"reportLocale"] isEqual: reportLocale]) {
			return MADCLIUsageFailure([NSString stringWithFormat:
				@"The label catalog targets '%@', not --report-locale '%@'.",
				labelCatalog[@"reportLocale"] ?: @"?", reportLocale]);
		}
		if (!MADCLIApplyLabelCatalog(document, labelCatalog, &labelError)) {
			return MADCLIOutcomeForFailure(labelError, @"E_LAYOUT", @"labels");
		}
	} else if (reportLocale.length > 0) {
		return MADCLIUsageFailure(@"--report-locale needs --labels FILE; the report has no translated text otherwise.");
	}

	BOOL cached = [context.options hasOptionNamed: @"cached"];
	BOOL hasGeneration = [context.options hasOptionNamed: @"generation"];
	if (cached && hasGeneration) {
		return MADCLIUsageFailure(@"--cached and --generation are mutually exclusive.");
	}
	BOOL hasAgeOption = [context.options hasOptionNamed: @"max-age-seconds"];
	if (hasAgeOption) {
		NSError *ageOptionError = nil;
		NSNumber *ageMaximum = [context.options integerForOptionNamed: @"max-age-seconds" minimum: 0
															 maximum: NSIntegerMax error: &ageOptionError];
		if (ageMaximum == nil) {
			return MADCLIUsageFailure(ageOptionError.localizedDescription ?: @"--max-age-seconds needs a non-negative number.");
		}
		if (!cached && !hasGeneration) {
			return MADCLIUsageFailure(@"--max-age-seconds applies to cached or pinned exports; a live export refreshes the result first.");
		}
	}
	if (cached || hasGeneration) {
		for (NSString *option in @[ @"store", @"credential-map", @"credential-dir", @"prompt",
									@"credentials-stdin", @"password-stdin", @"user", @"expect-endpoint",
									@"source", @"host", @"port", @"database",
									@"transport", @"server-name", @"trust", @"ca" ]) {
			if ([context.options hasOptionNamed: option]) {
				return MADCLIUsageFailure(@"Cached and pinned exports do not connect; omit credential and transport options.");
			}
		}
	}
	if (context.verifiedDeliveryProvider != nil) {
		NSError *providerError = nil;
		MADVerifiedResultDelivery *candidate = [context.verifiedDeliveryProvider
			verifiedDeliveryForDocumentAtURL: url error: &providerError];
		if (candidate != nil || providerError != nil) {
			if (candidate == nil) {
				return MADCLIVerifiedFailureOutcome(nil, nil, providerError, @"read");
			}
			verifiedDelivery = candidate;
			verifiedPath = YES;
		}
	}
	if (verifiedPath) {
		for (NSString *option in @[ @"store", @"credential-map", @"credential-dir", @"prompt",
									@"credentials-stdin", @"password-stdin", @"user", @"expect-endpoint",
									@"source", @"host", @"port", @"database",
									@"transport", @"server-name", @"trust", @"ca" ]) {
			if ([context.options hasOptionNamed: option]) {
				[verifiedDelivery closeWithError: NULL];
				return MADCLIUsageFailure(@"Verified-result exports are offline; omit credential and transport options.");
			}
		}
		if (!cached && !hasGeneration) {
			[verifiedDelivery closeWithError: NULL];
			NSError *liveUnsupported = MADQLErrorMake(MADQLErrorUnsupported, @"E_UNSUPPORTED",
				@"Verified-result export is offline; use --cached or --generation to export the verified result.",
				@"export", nil, nil);
			return MADCLIOutcomeForFailure(liveUnsupported, @"E_UNSUPPORTED", @"export");
		}
		NSError *verifiedError = nil;
		if (![verifiedDelivery bindToDocumentAtURL: url document: document
						 normalizedParameterValues: parameterValues error: &verifiedError]) {
			return MADCLIVerifiedFailureOutcome(verifiedDelivery, nil, verifiedError, @"read");
		}
		BOOL rootSelected = [node isLayoutRootInDocument: model];
		NSString *queryIdentifier = rootSelected ? @"0"
			: [NSString stringWithFormat: @"%lld", (long long)node.identifier];
		if (![verifiedDelivery hasEntryForQueryIdentifier: queryIdentifier]) {
			NSError *missing = MADQLErrorMake(MADQLErrorInput, @"E_GENERATION",
				@"The requested result is not part of the verified publication.", @"read", nil, nil);
			return MADCLIVerifiedFailureOutcome(verifiedDelivery, nil, missing, @"read");
		}
		NSString *requestedGeneration = hasGeneration
			? [context.options stringForOptionNamed: @"generation"] : nil;
		if (hasGeneration && requestedGeneration.length == 0) {
			[verifiedDelivery closeWithError: NULL];
			return MADCLIOutcomeForFailure(MADCLIUsageError(@"--generation needs a token."), @"E_GENERATION", @"read");
		}
		if (![verifiedDelivery validateRequestedGeneration: requestedGeneration
										 forQueryIdentifier: queryIdentifier error: &verifiedError]) {
			return MADCLIVerifiedFailureOutcome(verifiedDelivery, nil, verifiedError, @"read");
		}
		BOOL supportsVerifiedData = [exporterClass respondsToSelector: @selector(supportsVerifiedDataExport)] &&
			[exporterClass supportsVerifiedDataExport];
		BOOL supportsVerifiedRender = MADVerifiedRenderingSupportsExporterClass(exporterClass);
		if (!supportsVerifiedData && !supportsVerifiedRender) {
			[verifiedDelivery closeWithError: NULL];
			NSError *unsupported = MADQLErrorMake(MADQLErrorUnsupported, @"E_UNSUPPORTED",
				[NSString stringWithFormat:
					@"--format %@ is not available for verified delivery; verified export supports data and rendered report formats only.", format],
				@"export", nil, nil);
			return MADCLIOutcomeForFailure(unsupported, @"E_UNSUPPORTED", @"export");
		}
		if (!MADCLICheckVerifiedResultAge(context, verifiedDelivery.executedAt, &verifiedError)) {
			[verifiedDelivery closeWithError: NULL];
			return MADCLIOutcomeForFailure(verifiedError, @"E_STALE", @"result");
		}
		if (supportsVerifiedData) {
			verifiedConsumeView = [verifiedDelivery consumeViewForQueryIdentifier: queryIdentifier
																	freshContent: YES error: &verifiedError];
			if (!verifiedConsumeView.mayConsumeRows || verifiedConsumeView.failureError != nil ||
				verifiedConsumeView.cancelled) {
				return MADCLIVerifiedFailureOutcome(verifiedDelivery, nil,
					verifiedConsumeView.failureError ?: verifiedError, @"read");
			}
			verifiedSource = [verifiedDelivery newExportSourceForQueryIdentifier: queryIdentifier
																		document: document
																		   query: exportQuery
																	 consumeView: verifiedConsumeView
																		   error: &verifiedError];
			if (verifiedSource == nil) {
				return MADCLIVerifiedFailureOutcome(verifiedDelivery, nil, verifiedError, @"read");
			}
			verifiedGeneration = verifiedConsumeView.generation;
		} else {
			verifiedRenderBinding = [verifiedDelivery newRenderBindingForQueryIdentifier: queryIdentifier
																			   document: document
																				  query: exportQuery
																				  error: &verifiedError];
			if (verifiedRenderBinding == nil) {
				return MADCLIVerifiedFailureOutcome(verifiedDelivery, nil, verifiedError, @"read");
			}
			verifiedConsumeView = verifiedRenderBinding.consumeView;
			verifiedGeneration = verifiedConsumeView.generation;
		}
	}
	if (!verifiedPath) {
	if (hasGeneration) {
		NSError *pinError = nil;
		if (!MADCLIApplyGenerationPin(context, document, model, node, parameterValues, pins, &pinError)) {
			return MADCLIOutcomeForFailure(pinError, @"E_GENERATION", @"read");
		}
		cached = YES;
	}
	if (cached) {
		if (!hasGeneration) {
			NSDictionary *manifest = nil;
			NSError *loadError = nil;
			if (!MADCLILoadCurrentReceipt(document, parameterValues, &manifest, pins, &loadError)) {
				return MADCLIOutcomeForFailure(loadError, @"E_GENERATION", @"read");
			}
			if (![node isLayoutRootInDocument: model] && document.nodeResults[@(node.identifier)] == nil) {
				NSDictionary *nodes = manifest[@"nodes"];
				NSString *token = [nodes isKindOfClass: [NSDictionary class]]
					? nodes[@(node.identifier).stringValue][@"generation"] : nil;
				if (token.length > 0) {
					NSError *installError = nil;
					if (!MADCLIInstallGeneration(document, manifest, token, &installError)) {
						return MADCLIOutcomeForFailure(installError, @"E_GENERATION", @"read");
					}
				}
			}
		}
		if (!MADCLICheckResultAge(context, document, parameterValues, error)) return nil;
		if ([node isLayoutRootInDocument: model]) {
			if (document.currentResult == nil) return MADCLINoResultFailure();
		} else if (document.nodeResults[@(node.identifier)] == nil) {
			return MADCLINoResultFailure();
		}
	} else {
		NSError *sourcesError = nil;
		MADCLIDocumentSources *sources = MADCLIDocumentSourcesForDocument(document, model, url, &sourcesError);
		if (sources == nil) return MADCLIOutcomeForFailure(sourcesError, @"E_SOURCE", @"bind");
		MADCLIOutcome *endpointFailure = nil;
		if (!MADCLIApplyRefreshOverrides(context, document, model, sources, &endpointFailure)) {
			return endpointFailure;
		}
		MADCLIOutcome *transportFailure = nil;
		if (!MADCLIApplyDocumentTransportOverrides(context, sources, &transportFailure)) return transportFailure;
		NSError *refreshError = nil;
		if (!MADCLIRefreshDocument(context, cliDocument, sources, url, &refreshError)) {
			MADCLIOutcome *outcome = [MADCLIOutcome failure: MADCLIRefreshError(refreshError, sources)];
			MADDataResult *available = document.currentResult;
			if (available == nil) {
				MADCLILoadPublishedCacheIfNeeded(document);
				available = document.currentResult;
			}
			outcome.body = available != nil ? @{ @"available": MADCLIGenerationObject(available) } : @{};
			if (!context.jsonRequested && available != nil) {
				[context writeErrorLine: [NSString stringWithFormat:
					@"available: generation %@, %lu row%@ (the previous result is unchanged)",
					available.identifier ?: @"?", (unsigned long)available.numberOfRows,
					available.numberOfRows == 1 ? @"" : @"s"]];
			}
			return outcome;
		}
	}
	}

	// Report presentation was validated and applied to the working store before
	// any live access; reapply after the result is ready in case the refresh
	// rebuilt the model.  It is never saved.
	if (labelCatalog != nil) {
		NSError *labelError = nil;
		if (!MADCLIApplyLabelCatalog(document, labelCatalog, &labelError)) {
			if (verifiedPath) {
				MADCLICleanupVerifiedExport(verifiedSource, verifiedRenderBinding, verifiedDelivery);
			}
			return MADCLIOutcomeForFailure(labelError, @"E_LAYOUT", @"labels");
		}
	}

	if (outURL != nil) {
		NSError *directoryError = nil;
		if (!MADFileSystemCreateDirectoryAtPath([outURL URLByDeletingLastPathComponent].path, YES, nil, &directoryError)) {
			if (verifiedPath) {
				MADCLICleanupVerifiedExport(verifiedSource, verifiedRenderBinding, verifiedDelivery);
			}
			return MADCLIOutcomeForFailure(directoryError, @"E_OUTPUT", @"output");
		}
	}

	// A SIGINT/SIGTERM during the export requests cooperative cancellation: the
	// exporter unwinds through its normal failure path and removes its own
	// staging file, the CLI removes its own outer staging file, and the process
	// then re-raises the signal to preserve the base termination semantics.
	// Install the handlers before any staging object becomes visible: a signal
	// delivered after the operation's staging file appears must never reach the
	// default disposition or be lost while the source is being installed, or it
	// would leave the staging object behind or silently let the export commit.
	MADReportExportCancellation *exportCancellation = [[MADReportExportCancellation alloc] init];
#if !defined(_WIN32)
	MADCLIExportSignalMonitor *signalMonitor =
		[[MADCLIExportSignalMonitor alloc] initWithCancellation: exportCancellation];
	[signalMonitor start];
	int receivedSignalValue = 0;
#endif
	id <MADReportExporting> exporter = [[(Class)exporterClass alloc] init];
	MADReportExportOptions options = [context.options hasOptionNamed: @"deterministic"]
		? MADReportExportOptionsDeterministic : MADReportExportOptionsNone;
	if (exactValues) options |= MADReportExportOptionsExactValues;
	NSURL *stagedURL = nil;
	MADFileSystemOwnedFile *stagedFile = nil;
	NSURL *deliveryURL = outURL;
	if (outURL != nil) {
		NSURL *destinationDirectory = [outURL URLByDeletingLastPathComponent];
		stagedFile = MADPublicationReserveExportStagingFileInDirectory(destinationDirectory, NULL);
		if (stagedFile == nil) {
			if (verifiedPath) {
				MADCLICleanupVerifiedExport(verifiedSource, verifiedRenderBinding, verifiedDelivery);
			}
#if !defined(_WIN32)
			receivedSignalValue = [signalMonitor finish];
			if (receivedSignalValue != 0) {
				MADCLIReraiseExportInterrupt(receivedSignalValue);
			}
#endif
			return MADCLIOutcomeForFailure(MADQLErrorMake(MADQLErrorOutput, @"E_OUTPUT",
				@"The export staging file could not be created.", @"output", nil, nil), @"E_OUTPUT", @"output");
		}
		stagedURL = [NSURL fileURLWithPath: stagedFile.path isDirectory: NO];
		deliveryURL = stagedURL;
		// Exporters replace this reserved pathname through their own staging
		// rename; close the reservation handle now and retain its identity so
		// failure cleanup removes only this empty reservation object.
		[stagedFile releaseHandlePreservingOwnership];
	}
	NSString *publishedGeneration = verifiedPath ? (verifiedGeneration ?: @"")
		: (exportQuery != nil
			? document.nodeResults[@(node.identifier)].identifier
			: document.currentResult.identifier);
	NSError *exportError = nil;
	BOOL exported = NO;
	[MADReportExportCancellation pushCurrentCancellation: exportCancellation];
	BOOL verifiedCleanedUp = NO;
	NSString *verifiedPublishedAt = nil;
	@try {
		if (getenv("MAD_CLI_TEST_FAIL_EXPORT") != NULL) {
			exportError = MADQLErrorMake(MADQLErrorOutput, @"E_OUTPUT",
										 @"Injected export failure.", @"export", nil, nil);
		} else if (verifiedPath) {
			if (verifiedSource != nil &&
				[exporter respondsToSelector: @selector(exportDocument:query:exportSource:toURL:options:error:)]) {
				exported = [exporter exportDocument: document
											  query: exportQuery
									   exportSource: verifiedSource
											  toURL: deliveryURL
											options: options
											  error: &exportError];
			} else if (exportQuery != nil &&
				[exporter respondsToSelector: @selector(exportDocument:query:toURL:options:error:)]) {
				exported = [exporter exportDocument: document
											  query: exportQuery
											  toURL: deliveryURL
											options: options
											  error: &exportError];
			} else if ([exporter respondsToSelector: @selector(exportDocument:toURL:options:error:)]) {
				exported = [exporter exportDocument: document
											  toURL: deliveryURL
											options: options
											  error: &exportError];
			} else {
				exportError = MADQLErrorMake(MADQLErrorUnsupported, @"E_UNSUPPORTED",
					@"This exporter cannot consume a verified result.", @"export", nil, nil);
				exported = NO;
			}
		} else if (exportQuery != nil &&
			[exporter respondsToSelector: @selector(exportDocument:query:toURL:options:error:)]) {
			exported = [exporter exportDocument: document
										  query: exportQuery
										  toURL: deliveryURL
										options: options
										  error: &exportError];
		} else {
			exported = [exporter exportDocument: document toURL: deliveryURL options: options error: &exportError];
		}
		if (exported && stagedURL != nil) {
			// The exporter replaced our reserved empty staging object with the
			// completed output.  Release the reservation handle without
			// deleting, then adopt the produced regular file with its own
			// retained handle before cancellation/revalidation/publication.
			[stagedFile close];
			stagedFile = nil;
			NSError *adoptError = nil;
			MADFileSystemOwnedFile *produced = [MADFileSystemOwnedFile openExistingRegularFileAtPath:stagedURL.path
																							 error:&adoptError];
			if (produced == nil) {
				stagedURL = nil;
				exported = NO;
				exportError = adoptError ?: MADQLErrorMake(MADQLErrorOutput, @"E_OUTPUT",
					@"The exported staging file could not be verified.", @"output", nil, nil);
			} else {
				stagedFile = produced;
				if ([exportCancellation isCancelled]) {
					MADCLIDiscardOwnedStagingFile(stagedFile);
					stagedFile = nil;
					stagedURL = nil;
					exported = NO;
					exportError = [exportCancellation cancelledError];
				} else {
					NSError *verifiedRevalidateError = nil;
					BOOL viewValid = verifiedConsumeView == nil ||
						[verifiedDelivery revalidateView: verifiedConsumeView error: &verifiedRevalidateError];
					if (viewValid && verifiedRenderBinding != nil) {
						viewValid = [verifiedRenderBinding revalidateWithError: &verifiedRevalidateError];
					}
					if (!viewValid) {
						MADCLIDiscardOwnedStagingFile(stagedFile);
						stagedFile = nil;
						stagedURL = nil;
						exported = NO;
						exportError = MADCLIVerifiedDeliveryError(verifiedRevalidateError, @"output");
					} else {
						NSError *publishError = nil;
						if (![stagedFile publishReplacingPath:outURL.path error:&publishError]) {
							MADCLIDiscardOwnedStagingFile(stagedFile);
							stagedFile = nil;
							exported = NO;
							exportError = publishError;
						} else {
							[stagedFile close];
							stagedFile = nil;
						}
						stagedURL = nil;
					}
				}
			}
		} else if (!exported && stagedURL != nil) {
			MADCLIDiscardOwnedStagingFile(stagedFile);
			stagedFile = nil;
			stagedURL = nil;
		} else if (exported && stagedURL == nil && verifiedConsumeView != nil) {
			NSError *verifiedRevalidateError = nil;
			BOOL viewValid = [verifiedDelivery revalidateView: verifiedConsumeView error: &verifiedRevalidateError];
			if (viewValid && verifiedRenderBinding != nil) {
				viewValid = [verifiedRenderBinding revalidateWithError: &verifiedRevalidateError];
			}
			if (!viewValid) {
				exported = NO;
				exportError = MADCLIVerifiedDeliveryError(verifiedRevalidateError, @"output");
			}
		}
		if (verifiedPath) {
			if (!exported && exportError == nil) {
				if ([document conformsToProtocol: @protocol(MADDocumentRenderProtocol)]) {
					exportError = ((id <MADDocumentRenderProtocol>)document).reportFormatter.renderError;
				}
				if (exportError == nil && [document respondsToSelector: @selector(verifiedRenderFailure)]) {
					exportError = [(id <MADVerifiedRenderHostInspection>)document verifiedRenderFailure];
				}
				if (exportError == nil && verifiedRenderBinding != nil && verifiedRenderBinding.failureError != nil) {
					exportError = verifiedRenderBinding.failureError;
				}
			}
			if (verifiedDelivery != nil) verifiedPublishedAt = verifiedDelivery.publishedAt;
			MADCLICleanupVerifiedExport(verifiedSource, verifiedRenderBinding, verifiedDelivery);
			verifiedCleanedUp = YES;
		}
	} @finally {
		if (stagedFile != nil) {
			MADCLIDiscardOwnedStagingFile(stagedFile);
			stagedFile = nil;
		}
		if (stagedURL != nil) {
			stagedURL = nil;
		}
		if (!verifiedCleanedUp) {
			MADCLICleanupVerifiedExport(verifiedSource, verifiedRenderBinding, verifiedDelivery);
		}
		[MADReportExportCancellation popCurrentCancellation];
		if ([document conformsToProtocol: @protocol(MADDocumentRenderProtocol)]) {
			MADReportFormatter *formatter = ((id <MADDocumentRenderProtocol>)document).reportFormatter;
			[formatter discardScratchCaches];
		}
#if !defined(_WIN32)
		receivedSignalValue = [signalMonitor finish];
#endif
	}
#if !defined(_WIN32)
	if (receivedSignalValue != 0) {
		MADCLIReraiseExportInterrupt(receivedSignalValue);
	}
#endif
	if (!exported) {
		// A live refresh may already have committed.  Keep the generation in the
		// machine error so a caller can retry the render without requerying.
		NSError *failure = exportError ?: [NSError errorWithDomain: MADCLIOutputErrorDomain
															 code: MADCLIOutputErrorWrite
														 userInfo: @{ NSLocalizedDescriptionKey:
																		  @"The export did not complete." }];
		if (publishedGeneration.length > 0) {
			NSMutableDictionary *userInfo = [failure.userInfo mutableCopy] ?: [NSMutableDictionary dictionary];
			userInfo[MADCLIPublicationCommittedGenerationErrorKey] = publishedGeneration;
			failure = [NSError errorWithDomain: failure.domain code: failure.code userInfo: userInfo];
		}
		MADCLIOutcome *outcome = nil;
		if (verifiedRenderBinding != nil &&
			(MADCLIVerifiedErrorIsIntegrityFailure(failure) || MADCLIVerifiedErrorIsCancellation(failure))) {
			outcome = MADCLIOutcomeForFailure(MADCLIVerifiedDeliveryError(failure, @"export"), @"E_GENERATION", @"export");
		} else {
			outcome = MADCLIOutcomeForFailure(failure, @"E_OUTPUT", @"export");
		}
		id availableObject = [NSNull null];
		if (verifiedPath) {
			if (verifiedConsumeView != nil && verifiedConsumeView.mayConsumeRows &&
				verifiedConsumeView.failureError == nil && !verifiedConsumeView.cancelled) {
				NSNumber *count = verifiedConsumeView.observedRowCount ?: verifiedConsumeView.declaredRowCount;
				availableObject = @{
					@"generation": verifiedGeneration ?: @"",
					@"rowCount": count ?: @0,
					@"publishedAt": verifiedPublishedAt.length > 0
						? verifiedPublishedAt : [NSNull null],
				};
			}
		} else {
			MADDataResult *available = exportQuery != nil
				? document.nodeResults[@(exportQuery.identifier)] : document.currentResult;
			if (available != nil) availableObject = MADCLIGenerationObject(available);
		}
		outcome.body = @{ @"available": availableObject };
		return outcome;
	}

	if (outURL == nil) return [MADCLIOutcome success];

	NSDictionary *attributes = MADFileSystemAttributesAtPath(outURL.path);
	NSNumber *bytes = attributes[NSFileSize] ?: @0;
	if (!context.jsonRequested) {
		if (!context.quiet) {
			[context writeErrorLine: [NSString stringWithFormat: @"wrote %@ (%@ bytes)", outURL.path, bytes]];
		}
	}
	return [MADCLIOutcome successWithBody: @{
		@"path": outURL.path,
		@"format": [exporterClass formatName],
		@"bytes": bytes,
	}];
}

static MADCLIOutcome *MADCLIWriteCommand(MADCLIContext *context, NSError **error) {
	NSString *outOption = [context.options stringForOptionNamed: @"out"];
	if (outOption.length == 0) return MADCLIUsageFailure(@"write needs --out PATH.");
	NSString *resolvedOut = [context resolvePath: outOption];
	if ([resolvedOut isEqualToString: @"-"]) {
		return MADCLIUsageFailure(@"write needs a file path for --out.");
	}
	if ([context.options hasOptionNamed: @"no-clobber"] &&
		MADFileSystemPathExists(resolvedOut, NULL)) {
		return [MADCLIOutcome failure: [MADCLICommandError errorWithCode: @"E_CONFLICT"
														   reason: @"exists"
														  message: [NSString stringWithFormat:
			@"The destination '%@' already exists.", resolvedOut]
															phase: @"output"]];
	}

	NSURL *url = MADCLIDocumentURL(context);
	MADCLIOutcome *failure = nil;
	MADCLIDocument *cliDocument = MADCLIOpenDocument(context, url, &failure);
	if (cliDocument == nil) return failure;

	NSURL *outURL = [NSURL fileURLWithPath: resolvedOut];
	NSError *directoryError = nil;
	if (!MADFileSystemCreateDirectoryAtPath([outURL URLByDeletingLastPathComponent].path, YES, nil, &directoryError)) {
		return MADCLIOutcomeForFailure(directoryError, @"E_OUTPUT", @"output");
	}

	BOOL reproducible = [context.options hasOptionNamed: @"reproducible"];
	BOOL noClobber = [context.options hasOptionNamed: @"no-clobber"];
	NSURL *writeURL = outURL;
	MADFileSystemOwnedFile *stagingFile = nil;
	if (noClobber) {
		NSError *stagingError = nil;
		for (int attempt = 0; attempt < 32; attempt++) {
			NSURL *candidate = [MADURLFactory newStagingSiblingURLBesideURL:outURL
																	purpose:MADStagingSiblingPurposeDocumentCreate
																 identifier:NSUUID.UUID.UUIDString];
			if (candidate == nil || candidate.path.length == 0) break;
			NSError *createError = nil;
			MADFileSystemOwnedFile *reserved = [MADFileSystemOwnedFile createExclusiveEmptyFileAtPath:candidate.path
																							  privacy:MADFileSystemWritePrivacyOrdinary
																								error:&createError];
			if (reserved != nil) {
				stagingFile = reserved;
				writeURL = candidate;
				break;
			}
			stagingError = createError;
			if (createError.code != 516) break;
		}
		if (stagingFile == nil) {
			return [MADCLIOutcome failure: [MADCLICommandError errorWithCode: @"E_OUTPUT"
																	  reason: @"output"
																	 message: stagingError.localizedDescription ?:
																		 @"The output staging file could not be created."
																	   phase: @"output"]];
		}
		// The archive writer replaces the reserved staging pathname with its
		// completed document; retain identity, not an open handle, while it runs.
		[stagingFile releaseHandlePreservingOwnership];
	}
	id <MADDocumentDataProtocol> document = cliDocument.document;
	NSError *writeError = nil;
	BOOL written = NO;
	@try {
		if ([document respondsToSelector: @selector(writeToURL:reproducible:error:)]) {
			written = [(id <MADCLIReproducibleWriting>)document writeToURL: writeURL
															 reproducible: reproducible
																	error: &writeError];
		} else {
			MADHeadlessDocument *headless = [MADHeadlessDocument documentWithContentsOfURL: url error: error];
			if (headless == nil) {
				MADCLIDiscardOwnedStagingFile(stagingFile);
				stagingFile = nil;
				return MADCLIOutcomeForFailure(error ? *error : nil, @"E_INPUT", @"open");
			}
			written = [headless writeToURL: writeURL reproducible: reproducible error: &writeError];
		}
	} @catch (__unused NSException *exception) {
		MADCLIDiscardOwnedStagingFile(stagingFile);
		stagingFile = nil;
		@throw;
	}
	if (!written) {
		MADCLIDiscardOwnedStagingFile(stagingFile);
		stagingFile = nil;
		return MADCLIOutcomeForFailure(writeError, @"E_OUTPUT", @"write");
	}
	if (stagingFile != nil) {
		// The archive writer replaced our reserved staging object with the
		// completed document; adopt the produced regular file by its retained
		// handle and publish it without replacing a concurrent destination.
		[stagingFile close];
		stagingFile = nil;
		NSError *adoptError = nil;
		MADFileSystemOwnedFile *produced = [MADFileSystemOwnedFile openExistingRegularFileAtPath:writeURL.path
																						 error:&adoptError];
		if (produced == nil) {
			return MADCLIOutcomeForFailure(adoptError ?: MADQLErrorMake(MADQLErrorOutput, @"E_OUTPUT",
				@"The output staging file could not be verified.", @"output", nil, nil), @"E_OUTPUT", @"write");
		}
		stagingFile = produced;
		NSError *publishError = nil;
		if (![stagingFile publishExclusivelyToPath:outURL.path error:&publishError]) {
			MADCLIDiscardOwnedStagingFile(stagingFile);
			stagingFile = nil;
			if (publishError.code == 516) {
				return [MADCLIOutcome failure: [MADCLICommandError errorWithCode: @"E_CONFLICT"
																		  reason: @"exists"
																		 message: [NSString stringWithFormat:
					@"The destination '%@' already exists.", resolvedOut]
																		   phase: @"output"]];
			}
			return MADCLIOutcomeForFailure(publishError, @"E_OUTPUT", @"write");
		}
		[stagingFile close];
		stagingFile = nil;
	}

	NSDictionary *attributes = MADFileSystemAttributesAtPath(outURL.path);
	NSNumber *bytes = attributes[NSFileSize] ?: @0;
	if (!context.jsonRequested && !context.quiet) {
		[context writeErrorLine: [NSString stringWithFormat: @"wrote %@ (%@ bytes%@)", outURL.path, bytes,
								  reproducible ? @", reproducible" : @""]];
	}
	return [MADCLIOutcome successWithBody: @{
		@"path": outURL.path,
		@"bytes": bytes,
		@"reproducible": (reproducible ? @YES : @NO),
	}];
}

#pragma mark - Registration

static NSArray<MADCLIOptionSpec *> *MADCLISelectionOptions(void) {
	return @[
		[MADCLIOptionSpec value: @"query" summary: @"Select a document query by identifier"],
		[MADCLIOptionSpec flag: @"root" summary: @"Select the composition root"],
	];
}

static NSArray<MADCLIOptionSpec *> *MADCLITransportOptions(void) {
	return @[
		[MADCLIOptionSpec value: @"transport" summary: @"TLS policy: verify-full, verify-ca, require, prefer, allow or disable"],
		[MADCLIOptionSpec value: @"server-name" summary: @"The server name the certificate must match"],
		[MADCLIOptionSpec value: @"trust" summary: @"The certificate trust policy (system)"],
		[MADCLIOptionSpec value: @"ca" summary: @"A CA bundle file to trust"],
	];
}

static NSArray<MADCLIOptionSpec *> *MADCLIAuthOptions(void) {
	return @[
		[MADCLIOptionSpec value: @"store" summary: @"user -- the OS user credential store"],
		[MADCLIOptionSpec value: @"credential-map" summary: @"Service credential map file"],
		[MADCLIOptionSpec value: @"credential-dir" summary: @"Directory of service secret envelopes"],
		[MADCLIOptionSpec flag: @"prompt" summary: @"Read a username and hidden password from the terminal"],
		[MADCLIOptionSpec flag: @"credentials-stdin" summary: @"Read one JSON {user,password} from stdin"],
		[MADCLIOptionSpec flag: @"password-stdin" summary: @"Read the password from redirected stdin"],
		[MADCLIOptionSpec value: @"user" summary: @"Username for --prompt or --password-stdin"],
		[MADCLIOptionSpec value: @"expect-endpoint" summary: @"Required SHA-256 endpoint for redirected one-use input"],
	];
}

static void MADCLIRegisterReportCommand(MADCLICommandRegistry *registry,
										NSString *path,
										NSString *summary,
										NSString *usage,
										NSArray<NSString *> *operandNames,
										NSUInteger minimumOperands,
										NSUInteger maximumOperands,
										NSArray<MADCLIOptionSpec *> *options,
										NSString *effect,
										MADCLICommandFunction function,
										NSArray<NSString *> *examples) {
	MADCLICommandSpec *spec = [[MADCLICommandSpec alloc] init];
	spec.path = path;
	spec.group = @"Work with reports";
	spec.summary = summary;
	spec.summaryId = [NSString stringWithFormat: @"cli.command.%@.summary",
					  [path stringByReplacingOccurrencesOfString: @" " withString: @"."]];
	spec.usage = usage;
	spec.operandNames = operandNames;
	spec.minimumOperands = minimumOperands;
	spec.maximumOperands = maximumOperands;
	spec.options = options ?: @[];
	spec.effect = effect;
	spec.function = function;
	spec.examples = examples;
	[registry registerSpec: spec];
}

void MADCLIRegisterReportCommands(MADCLICommandRegistry *registry) {

	MADCLIRegisterReportCommand(registry, @"inspect",
		@"Container, composition graph and cache status",
		@"DOC",
		@[ @"DOC" ], 1, 1, @[], @"offline", MADCLIInspectCommand,
		@[ @"mad inspect report.mad", @"mad inspect report.mad --json" ]);

	MADCLIRegisterReportCommand(registry, @"schema",
		@"The stored database schema the document was built against",
		@"DOC",
		@[ @"DOC" ], 1, 1, @[], @"offline", MADCLISchemaCommand,
		@[ @"mad schema report.mad", @"mad schema report.mad --json" ]);

	MADCLIRegisterReportCommand(registry, @"describe",
		@"Captured tables, fields and a query's output keys",
		@"DOC [NODE] [options]",
		@[ @"DOC", @"NODE" ], 1, 2, MADCLISelectionOptions(), @"offline", MADCLIDescribeCommand,
		@[ @"mad describe report.mad", @"mad describe report.mad --query 2 --json" ]);

	NSMutableArray<MADCLIOptionSpec *> *queryOptions = [NSMutableArray arrayWithArray: MADCLISelectionOptions()];
	[queryOptions addObject: [MADCLIOptionSpec flag: @"preview" summary: @"Compile the designer's 50-row preview cap"]];
	MADCLIRegisterReportCommand(registry, @"query",
		@"The SQL a query generates, or a composing query's graph",
		@"DOC [NODE] [options]",
		@[ @"DOC", @"NODE" ], 1, 2, queryOptions, @"offline", MADCLIQueryCommand,
		@[ @"mad query report.mad", @"mad query report.mad --query 2 --json",
		   @"mad query report.mad --root --preview" ]);

	NSMutableArray<MADCLIOptionSpec *> *validateOptions = [NSMutableArray array];
	[validateOptions addObject: [MADCLIOptionSpec flag: @"live" summary: @"Connect and compare the referenced tables and fields"]];
	[validateOptions addObjectsFromArray: MADCLIAuthOptions()];
	[validateOptions addObjectsFromArray: MADCLITransportOptions()];
	MADCLIRegisterReportCommand(registry, @"validate",
		@"Document integrity, with an optional live catalog comparison",
		@"DOC [--live] [options]",
		@[ @"DOC" ], 1, 1, validateOptions,
		@"conditional", MADCLIValidateCommand,
		@[ @"mad validate report.mad", @"mad validate report.mad --live --store user --json" ]);

	NSMutableArray<MADCLIOptionSpec *> *refreshOptions = [NSMutableArray arrayWithArray: MADCLISelectionOptions()];
	[refreshOptions addObjectsFromArray: MADCLIAuthOptions()];
	[refreshOptions addObject: [MADCLIOptionSpec value: @"source" summary: @"Name the source whose endpoint this refresh overrides"]];
	[refreshOptions addObject: [MADCLIOptionSpec value: @"host" summary: @"Connect to this host for this refresh only"]];
	[refreshOptions addObject: [MADCLIOptionSpec value: @"port" summary: @"Connect to this port for this refresh only"]];
	[refreshOptions addObject: [MADCLIOptionSpec value: @"database" summary: @"Use this database for this refresh only"]];
	[refreshOptions addObject: [MADCLIOptionSpec value: @"rows" summary: @"Stop after N rows"]];
	[refreshOptions addObjectsFromArray: MADCLITransportOptions()];
	[refreshOptions addObject: [MADCLIOptionSpec value: @"timeout-ms" summary: @"Elapsed-time ceiling"]];
	[refreshOptions addObject: [MADCLIOptionSpec value: @"max-rows" summary: @"Maximum rows per node or result"]];
	[refreshOptions addObject: [MADCLIOptionSpec value: @"max-bytes" summary: @"Maximum value bytes per node or result"]];
	[refreshOptions addObject: [MADCLIOptionSpec value: @"max-temp-bytes" summary: @"Temporary workspace ceiling"]];
	[refreshOptions addObject: [MADCLIOptionSpec repeatableValue: @"param" summary: @"Declared parameter NAME=JSON"]];
	[refreshOptions addObject: [MADCLIOptionSpec value: @"params" summary: @"JSON file of declared parameters"]];
	MADCLIRegisterReportCommand(registry, @"refresh",
		@"Refresh the document's result and publish a cache generation",
		@"DOC [NODE] [options]",
		@[ @"DOC", @"NODE" ], 1, 2, refreshOptions, @"execute", MADCLIRefreshCommand,
		@[ @"mad refresh report.mad", @"mad refresh report.mad --store user --json" ]);

	NSMutableArray<MADCLIOptionSpec *> *resultOptions = [NSMutableArray array];
	[resultOptions addObject: [MADCLIOptionSpec flag: @"summary" summary: @"Metadata only; no rows"]];
	[resultOptions addObject: [MADCLIOptionSpec value: @"limit" summary: @"Return at most N rows (0: columns only)"]];
	[resultOptions addObject: [MADCLIOptionSpec value: @"offset" summary: @"Skip N rows"]];
	[resultOptions addObject: [MADCLIOptionSpec value: @"columns" summary: @"Comma-separated output keys, in order"]];
	[resultOptions addObject: [MADCLIOptionSpec value: @"format" summary: @"table, text, csv, json or ndjson"]];
	[resultOptions addObject: [MADCLIOptionSpec value: @"out" summary: @"Write the result to a file; - is stdout"]];
	[resultOptions addObject: [MADCLIOptionSpec flag: @"vertical" summary: @"One record per block (table only)"]];
	[resultOptions addObject: [MADCLIOptionSpec value: @"width" summary: @"Table width in cells (default 120)"]];
	[resultOptions addObject: [MADCLIOptionSpec flag: @"no-clobber" summary: @"Fail if --out already exists"]];
	[resultOptions addObject: [MADCLIOptionSpec value: @"generation" summary: @"Read one retained generation by token"]];
	[resultOptions addObject: [MADCLIOptionSpec value: @"max-age-seconds" summary: @"Reject a result older than N seconds"]];
	[resultOptions addObject: [MADCLIOptionSpec repeatableValue: @"param" summary: @"Declared parameter NAME=JSON"]];
	[resultOptions addObject: [MADCLIOptionSpec value: @"params" summary: @"JSON file of declared parameters"]];
	NSMutableArray<MADCLIOptionSpec *> *resultSelection = [NSMutableArray arrayWithArray: MADCLISelectionOptions()];
	[resultOptions addObjectsFromArray: resultSelection];
	MADCLIRegisterReportCommand(registry, @"result",
		@"Read the published cache offline",
		@"DOC [NODE] [options]",
		@[ @"DOC", @"NODE" ], 1, 2, resultOptions, @"cache", MADCLIResultCommand,
		@[ @"mad result report.mad", @"mad result report.mad --summary --json",
		   @"mad result report.mad --format csv --out rows.csv" ]);

	NSMutableArray<MADCLIOptionSpec *> *exportOptions = [NSMutableArray array];
	[exportOptions addObject: [MADCLIOptionSpec value: @"format" summary: @"A registered exporter format name"]];
	[exportOptions addObject: [MADCLIOptionSpec value: @"out" summary: @"The artifact destination; - is stdout for streamable formats"]];
	[exportOptions addObject: [MADCLIOptionSpec flag: @"cached" summary: @"Render the published cache; connect to nothing"]];
	[exportOptions addObject: [MADCLIOptionSpec flag: @"deterministic" summary: @"Pin clock and filesystem values"]];
	[exportOptions addObject: [MADCLIOptionSpec flag: @"exact" summary: @"Encode exact typed values for JSON exports (mad.report/2)"]];
	[exportOptions addObject: [MADCLIOptionSpec flag: @"no-clobber" summary: @"Fail if --out already exists"]];
	[exportOptions addObject: [MADCLIOptionSpec value: @"generation" summary: @"Render one retained generation by token"]];
	[exportOptions addObject: [MADCLIOptionSpec value: @"max-age-seconds" summary: @"Reject a generation older than N seconds"]];
	[exportOptions addObject: [MADCLIOptionSpec value: @"report-locale" summary: @"The report language for an approved label catalog"]];
	[exportOptions addObject: [MADCLIOptionSpec value: @"labels" summary: @"A checked label catalog applied at render time"]];
	[exportOptions addObject: [MADCLIOptionSpec value: @"time-zone" summary: @"The presentation time zone (UTC only in this build)"]];
	[exportOptions addObjectsFromArray: MADCLISelectionOptions()];
	[exportOptions addObject: [MADCLIOptionSpec value: @"source" summary: @"Name the source whose endpoint this export overrides"]];
	[exportOptions addObject: [MADCLIOptionSpec value: @"host" summary: @"Connect to this host for this export only"]];
	[exportOptions addObject: [MADCLIOptionSpec value: @"port" summary: @"Connect to this port for this export only"]];
	[exportOptions addObject: [MADCLIOptionSpec value: @"database" summary: @"Use this database for this export only"]];
	[exportOptions addObjectsFromArray: MADCLIAuthOptions()];
	[exportOptions addObjectsFromArray: MADCLITransportOptions()];
	[exportOptions addObject: [MADCLIOptionSpec repeatableValue: @"param" summary: @"Declared parameter NAME=JSON"]];
	[exportOptions addObject: [MADCLIOptionSpec value: @"params" summary: @"JSON file of declared parameters"]];
	MADCLIRegisterReportCommand(registry, @"export",
		@"Render the report through the exporter registry",
		@"DOC --format NAME [NODE] [options]",
		@[ @"DOC", @"NODE" ], 1, 2, exportOptions, @"conditional", MADCLIExportCommand,
		@[ @"mad export report.mad --format pdf --out report.pdf",
		   @"mad export report.mad --format csv --cached --out rows.csv" ]);

	MADCLIRegisterReportCommand(registry, @"write",
		@"Write a round-trip copy of the document",
		@"DOC --out NEW [options]",
		@[ @"DOC" ], 1, 1,
		@[ [MADCLIOptionSpec value: @"out" summary: @"The new .mad file"],
		   [MADCLIOptionSpec flag: @"reproducible" summary: @"Byte-stable archive inputs"],
		   [MADCLIOptionSpec flag: @"no-clobber" summary: @"Fail if --out already exists"] ],
		@"create", MADCLIWriteCommand,
		@[ @"mad write report.mad --out copy.mad --reproducible" ]);

	[registry specForPath: @"export"].requiredOptions = @[ @"format" ];
	[registry specForPath: @"write"].requiredOptions = @[ @"out" ];

	// The stdio protocol is the native app's engine boundary.  It is a command
	// like every other one, so unknown options are rejected and it cannot be
	// reached through a second dispatcher.
	MADCLICommandSpec *serve = [[MADCLICommandSpec alloc] init];
	serve.path = @"serve";
	serve.group = @"Automate";
	serve.summary = @"Speak newline-delimited JSON over stdio (the native app's engine boundary)";
	serve.usage = @"[options]";
	serve.operandNames = @[];
	serve.minimumOperands = 0;
	serve.maximumOperands = 0;
	serve.options = @[];
	serve.effect = @"session";
	serve.function = MADCLIServeCommand;
	serve.examples = @[ @"mad serve" ];
	[registry registerSpec: serve];
}

NS_ASSUME_NONNULL_END
