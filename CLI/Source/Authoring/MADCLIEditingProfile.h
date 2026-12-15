//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT

//
//  MADCLIEditingProfile.h
//  mad
//
//  The representable editing profile: the subset of MADQL 1 that a portable
//  document can preserve exactly, and the one lowering/emission implementation
//  shared by check --for-save, madql save, madql apply and madql emit.
//
//  The profile is deliberately narrow and explicit:
//   - a leaf reads one table and projects every field (the document's own
//     SELECT list is all fields), with optional predicates and one ordering;
//   - a composing query joins stored queries on equality, projects named output
//     keys, and may carry predicates and one ordering;
//   - aggregate outputs and GROUP BY are layout concerns in a document and are
//     refused with a span and a supported alternative.
//  Anything outside the profile is E_UNREPRESENTABLE before a byte is written.
//

#ifndef MAD_MADCLIEditingProfile_h
#define MAD_MADCLIEditingProfile_h

#import <Foundation/Foundation.h>

#import <MAD/MADQLProgram.h>

@class MADCLIEditingDiagnostic, MADCLISourceSnapshot, MADHeadlessDocument, MADQLSourceDescriptor,
	   RptqQuery, RptqQueryField;

NS_ASSUME_NONNULL_BEGIN

@interface MADCLIEditingDiagnostic : NSObject

@property (copy, nonatomic) NSString *code;			// E_UNREPRESENTABLE, E_BINDING, E_INPUT
@property (copy, nonatomic, nullable) NSString *reason;	// e.g. document_capability
@property (copy, nonatomic) NSString *message;
@property (copy, nonatomic, nullable) NSString *queryName;
@property (copy, nonatomic, nullable) NSString *fieldName;
@property (strong, nonatomic, nullable) MADQLSpan *span;

- (NSDictionary *)JSONObject;

@end

@interface MADCLIEditingProfile : NSObject

/// The profile's diagnostics for `program`.  `sources` is keyed by logical
/// name; `schemas` is the captured snapshot for each source.  A nil or empty
/// `schemas` is accepted and reports E_SNAPSHOT for every declared source, so
/// a caller without a captured schema never certifies a program as saveable.
/// An empty array means the program is representable; parsing diagnostics are
/// the caller's.
+ (NSArray<MADCLIEditingDiagnostic *> *)diagnosticsForProgram:(MADQLProgram *)program
													 sources:(NSDictionary<NSString *, MADQLSourceDescriptor *> *)sources
													 schemas:(nullable NSDictionary<NSString *, MADCLISourceSnapshot *> *)schemas;

/// Diagnostics that require no captured schema.  The profile's structural
/// refusals (aggregates, GROUP BY, multiple orderings, leaf aliases, repeated
/// projections, join orientation, duplicate outputs, ...) are decided here so
/// save, apply and check --for-save can refuse before bindings, credentials or
/// a live connection are touched.
+ (NSArray<MADCLIEditingDiagnostic *> *)schemaIndependentDiagnosticsForProgram:(MADQLProgram *)program;

/// A refusal for standalone MADQL (candidate 2) text beginning with SELECT,
/// WITH or PARAMETER after whitespace and comments.  The shared document store
/// cannot preserve those relational definitions yet, so save, apply and
/// check --for-save return this E_UNREPRESENTABLE · document_capability
/// diagnostic before parsing, binding or writing.  Legacy MADQL 1 text returns
/// nil and continues through the existing path.
+ (nullable MADCLIEditingDiagnostic *)standaloneProgramDiagnosticForText:(NSString *)text;

/// Lowers `program` into a new document at `url`.  The document contains the
/// source rows, the ordered query graph and a generated editable table layout.
/// Returns nil, with `error`, before writing when the profile or the schema
/// rejects the program.
+ (nullable MADHeadlessDocument *)buildDocumentAtURL:(NSURL *)url
										   fromProgram:(MADQLProgram *)program
											   sources:(NSDictionary<NSString *, MADQLSourceDescriptor *> *)sources
											   schemas:(nullable NSDictionary<NSString *, MADCLISourceSnapshot *> *)schemas
												 error:(NSError * _Nullable * _Nullable)error;

/// Canonical editing-profile text for an existing document.  Fails with
/// E_UNREPRESENTABLE and a location when the document uses a shape the profile
/// cannot express (a multi-table leaf, aggregates, several orderings, ...).
+ (nullable NSString *)emitProgramTextFromDocument:(MADHeadlessDocument *)document
											 error:(NSError * _Nullable * _Nullable)error;

/// Replaces the query graph in `document` from `program`, preserving every
/// layout element bound to a field that survives.  A removed field that a
/// layout element references fails with E_BINDING and the element IDs, and no
/// destination is written.  `ifMatch` is the expected SHA-256 of the document
/// bytes; nil skips the check.
+ (BOOL)applyProgram:(MADQLProgram *)program
	  toDocumentAtURL:(NSURL *)documentURL
			   outURL:(NSURL *)outURL
			  ifMatch:(nullable NSString *)ifMatch
				noClobber:(BOOL)noClobber
				error:(NSError * _Nullable * _Nullable)error;

/// The canonical field list for a leaf query in document order.
+ (NSArray<RptqQueryField *> *)canonicalFieldsForLeafQuery:(RptqQuery *)query;

@end

NS_ASSUME_NONNULL_END

#endif
