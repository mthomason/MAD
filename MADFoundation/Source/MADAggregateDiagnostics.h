//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT
//
//  MADAggregateDiagnostics.h
//  MADFoundation
//
//  Compile-time operation counters for Stage 3E.3B.1 aggregate evaluation.
//  Enabled only when MAD_AGGREGATE_DIAGNOSTICS=1 is defined for every
//  translation unit of the measured build.  Ordinary builds (including Debug)
//  preprocess every use to ((void)0) and contain no counter storage, summary
//  strings or runtime enable checks.
//
//  Storage is one fixed-size integer array with plain increments; a measured
//  operation runs on one thread at a time and the summary is emitted after it.

#ifndef MADFoundation_MADAggregateDiagnostics_h
#define MADFoundation_MADAggregateDiagnostics_h

#include <stdint.h>

#if defined(MAD_AGGREGATE_DIAGNOSTICS) && MAD_AGGREGATE_DIAGNOSTICS

#include <stddef.h>
#include <stdio.h>

#define MAD_AGGREGATE_DIAGNOSTIC_COUNTERS(X) \
	X(layout_passes) \
	X(layout_skips) \
	X(layout_identity_computes) \
	X(layout_record_encodes) \
	X(layout_record_decodes) \
	X(layout_record_legacy_decodes) \
	X(layout_record_validation_failures) \
	X(layout_decoded_cache_hits) \
	X(layout_decoded_cache_misses) \
	X(layout_decoded_cache_evictions) \
	X(layout_decoded_cache_oversized) \
	X(layout_decoded_cache_clears) \
	X(layout_decoded_cache_peak_bytes) \
	X(formatter_rows_scanned) \
	X(page_builds) \
	X(page_build_failures) \
	X(renderer_draws) \
	X(renderer_draw_failures) \
	X(aggregate_format_calls) \
	X(aggregate_evaluation_failures) \
	X(inmemory_group_evaluations) \
	X(inmemory_group_rows_materialized) \
	X(inmemory_report_first_evaluations) \
	X(inmemory_report_last_evaluations) \
	X(inmemory_page_first_evaluations) \
	X(inmemory_page_last_evaluations) \
	X(first_last_rows_fetched) \
	X(group_key_requests) \
	X(page_rowid_requests) \
	X(cell_value_requests) \
	X(row_dictionary_reads) \
	X(sql_prepare_attempts) \
	X(sql_prepare_failures) \
	X(sql_bind_failures) \
	X(sql_step_calls) \
	X(sql_rows_returned) \
	X(sql_execution_failures) \
	X(sql_vm_steps) \
	X(sql_fullscan_steps) \
	X(group_lookup_calls) \
	X(group_lookup_prepares) \
	X(group_lookup_prepare_failures) \
	X(group_lookup_bind_failures) \
	X(group_lookup_step_calls) \
	X(group_lookup_rows_materialized) \
	X(group_lookup_failures) \
	X(decimal_sum_steps) \
	X(decimal_sum_nulls) \
	X(decimal_sum_final_calls) \
	X(decimal_avg_final_calls) \
	X(decimal_minmax_steps) \
	X(decimal_minmax_nulls) \
	X(decimal_minmax_final_calls) \
	X(decimal_compare_calls) \
	X(cache_lookups) \
	X(cache_hits) \
	X(cache_misses) \
	X(cache_inserts) \
	X(cache_evictions) \
	X(cache_peak_entries) \
	X(cache_clears) \
	X(cache_entries_at_clear) \
	X(construction_report_sum) \
	X(construction_report_mean) \
	X(construction_report_first) \
	X(construction_report_last) \
	X(construction_report_count) \
	X(construction_report_min) \
	X(construction_report_max) \
	X(construction_report_unknown) \
	X(construction_section_sum) \
	X(construction_section_mean) \
	X(construction_section_first) \
	X(construction_section_last) \
	X(construction_section_count) \
	X(construction_section_min) \
	X(construction_section_max) \
	X(construction_section_unknown) \
	X(construction_page_sum) \
	X(construction_page_mean) \
	X(construction_page_first) \
	X(construction_page_last) \
	X(construction_page_count) \
	X(construction_page_min) \
	X(construction_page_max) \
	X(construction_page_unknown) \
	X(construction_unknown_sum) \
	X(construction_unknown_mean) \
	X(construction_unknown_first) \
	X(construction_unknown_last) \
	X(construction_unknown_count) \
	X(construction_unknown_min) \
	X(construction_unknown_max) \
	X(construction_unknown_unknown) \
	X(request_report_sum) \
	X(request_report_mean) \
	X(request_report_first) \
	X(request_report_last) \
	X(request_report_count) \
	X(request_report_min) \
	X(request_report_max) \
	X(request_report_unknown) \
	X(request_section_sum) \
	X(request_section_mean) \
	X(request_section_first) \
	X(request_section_last) \
	X(request_section_count) \
	X(request_section_min) \
	X(request_section_max) \
	X(request_section_unknown) \
	X(request_page_sum) \
	X(request_page_mean) \
	X(request_page_first) \
	X(request_page_last) \
	X(request_page_count) \
	X(request_page_min) \
	X(request_page_max) \
	X(request_page_unknown) \
	X(request_unknown_sum) \
	X(request_unknown_mean) \
	X(request_unknown_first) \
	X(request_unknown_last) \
	X(request_unknown_count) \
	X(request_unknown_min) \
	X(request_unknown_max) \
	X(request_unknown_unknown) \
	X(evaluation_report_sum) \
	X(evaluation_report_mean) \
	X(evaluation_report_first) \
	X(evaluation_report_last) \
	X(evaluation_report_count) \
	X(evaluation_report_min) \
	X(evaluation_report_max) \
	X(evaluation_report_unknown) \
	X(evaluation_section_sum) \
	X(evaluation_section_mean) \
	X(evaluation_section_first) \
	X(evaluation_section_last) \
	X(evaluation_section_count) \
	X(evaluation_section_min) \
	X(evaluation_section_max) \
	X(evaluation_section_unknown) \
	X(evaluation_page_sum) \
	X(evaluation_page_mean) \
	X(evaluation_page_first) \
	X(evaluation_page_last) \
	X(evaluation_page_count) \
	X(evaluation_page_min) \
	X(evaluation_page_max) \
	X(evaluation_page_unknown) \
	X(evaluation_unknown_sum) \
	X(evaluation_unknown_mean) \
	X(evaluation_unknown_first) \
	X(evaluation_unknown_last) \
	X(evaluation_unknown_count) \
	X(evaluation_unknown_min) \
	X(evaluation_unknown_max) \
	X(evaluation_unknown_unknown)

#define MAD_AGGREGATE_DIAG_ENUM(name) MADDiag_##name,
typedef enum {
	MAD_AGGREGATE_DIAGNOSTIC_COUNTERS(MAD_AGGREGATE_DIAG_ENUM)
	MADDiag_counter_count
} MADAggregateDiagnosticCounter;
#undef MAD_AGGREGATE_DIAG_ENUM

/* Isolated, operation/worker-owned storage.  There is no process-global
   counter array and no shared reset.

   - Each thread owns a zero-initialised default context (worker-local) and
     an active-context pointer; an operation that stays on one thread uses
     the default context and Reset/Format operate on that thread's context.
   - Nested operations enter/leave an explicit context with a stack save
     record: counters go to the innermost context and the previous one is
     restored on leave.
   - Across a queue hop the caller passes the context explicitly and enters it
     on the worker thread (Enter/Leave); work on each thread accumulates into
     one context at a time.
   - Independent concurrent workloads on separate threads use separate
     contexts (or separate operations) and never cross-reset each other.
   - After joining workers, the caller combines fixed-size contexts with
     Merge or MergeCounters and formats one compact summary.

   Hot-path increments touch only the active context's fixed integer array:
   no allocation, clock, logging, lock or shared atomic. */
typedef struct MADAggregateDiagnosticCounters {
	uint64_t values[MADDiag_counter_count];
} MADAggregateDiagnosticCounters;

typedef struct MADAggregateDiagnosticContext {
	MADAggregateDiagnosticCounters counters;
} MADAggregateDiagnosticContext;

typedef struct MADAggregateDiagnosticSave {
	MADAggregateDiagnosticContext *previous;
} MADAggregateDiagnosticSave;

#ifdef __cplusplus
extern "C" {
#endif

/* The current thread's active context, or its worker-local default context. */
MADAggregateDiagnosticContext *MADAggregateDiagnosticCurrentContext(void);
/* Queue-hop / nesting activation: saves the previous active context. */
void MADAggregateDiagnosticContextEnter(MADAggregateDiagnosticContext *context,
										MADAggregateDiagnosticSave *save);
void MADAggregateDiagnosticContextLeave(MADAggregateDiagnosticSave *save);
void MADAggregateDiagnosticContextReset(MADAggregateDiagnosticContext *context);
/* Resets the calling thread's active/default context only. */
void MADAggregateDiagnosticsReset(void);
/* Combine after workers have been joined (single-owner, plain addition). */
void MADAggregateDiagnosticContextMerge(MADAggregateDiagnosticContext *destination,
										const MADAggregateDiagnosticContext *source);
void MADAggregateDiagnosticsMergeCounters(MADAggregateDiagnosticContext *destination,
										  const MADAggregateDiagnosticCounters *source);
size_t MADAggregateDiagnosticsFormatSummaryForContext(const MADAggregateDiagnosticContext *context,
													  char *buffer, size_t capacity, const char *tag);
size_t MADAggregateDiagnosticsFormatSummary(char *buffer, size_t capacity, const char *tag);
void MADAggregateDiagnosticsWriteSummaryForContext(FILE *stream,
												   const MADAggregateDiagnosticContext *context,
												   const char *tag);
void MADAggregateDiagnosticsWriteSummary(FILE *stream, const char *tag);

#ifdef __cplusplus
}
#endif

static inline void MADAggregateDiagnosticAdd(MADAggregateDiagnosticCounter counter,
											 uint64_t amount) {
	MADAggregateDiagnosticContext *context = MADAggregateDiagnosticCurrentContext();
	context->counters.values[counter] += amount;
}

static inline void MADAggregateDiagnosticMax(MADAggregateDiagnosticCounter counter,
											 uint64_t value) {
	MADAggregateDiagnosticContext *context = MADAggregateDiagnosticCurrentContext();
	if (value > context->counters.values[counter]) {
		context->counters.values[counter] = value;
	}
}

#define MAD_AGGREGATE_DIAG_ADD(counter, amount) \
	MADAggregateDiagnosticAdd((counter), (uint64_t)(amount))
#define MAD_AGGREGATE_DIAG_INC(counter) MADAggregateDiagnosticAdd((counter), 1)
#define MAD_AGGREGATE_DIAG_MAX(counter, value) MADAggregateDiagnosticMax((counter), (uint64_t)(value))

/* Scope and function slot indexes; inputs are the MTAggregateGroupByType and
   MTAggregateFunctionType raw values, passed as integers to keep this header
   independent of the MAD and MADAPI headers. */
static inline int MADAggregateDiagnosticScopeIndex(int scope) {
	switch (scope) {
		case 3: return 0; /* report */
		case 5: return 1; /* section/group */
		case 2: return 2; /* page */
		default: return 3; /* unknown/invalid */
	}
}
static inline int MADAggregateDiagnosticFunctionIndex(int function) {
	switch (function) {
		case 2: return 0; /* sum */
		case 3: return 1; /* mean */
		case 5: return 2; /* first */
		case 7: return 3; /* last */
		case 11: return 4; /* count */
		case 13: return 5; /* min */
		case 17: return 6; /* max */
		default: return 7; /* unknown/invalid */
	}
}
static inline int MADAggregateDiagnosticSlot(MADAggregateDiagnosticCounter base,
		int scope, int function) {
	return (int)base + MADAggregateDiagnosticScopeIndex(scope) * 8 +
		MADAggregateDiagnosticFunctionIndex(function);
}

#else

#define MAD_AGGREGATE_DIAG_ADD(counter, amount) ((void)0)
#define MAD_AGGREGATE_DIAG_INC(counter) ((void)0)
#define MAD_AGGREGATE_DIAG_MAX(counter, value) ((void)0)

#endif

#endif
