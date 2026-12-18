//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT

//
//  MADQLDocumentAuthoring.h
//  MAD
//
//  Shared engine operations for candidate-2 MADQL documents: building a
//  revision-5 portable document with an identifier bridge and generated table
//  layout, canonical emission, offline binding against a document's stored
//  schema, and compatible re-application that preserves layout identity.
//

#ifndef MAD_MADQLDocumentAuthoring_h
#define MAD_MADQLDocumentAuthoring_h

#import <Foundation/Foundation.h>
#import "MADQLStatement.h"
#import "MADQLBinding.h"
#import "MADQLSource.h"
#import "MADQLCheck.h"
#import "MADQLDocumentPersistence.h"

@class MADHeadlessDocument, MADStore, RptqDocument, RptqQuery, RptqQueryField;

NS_ASSUME_NONNULL_BEGIN

/// Lexical form of one formula field-reference token.  Shared by MADQL apply
/// and `sources apply` so both paths accept and escape the same quoted forms.
typedef NS_ENUM(NSInteger, MADQLFormulaReferenceForm) {
	MADQLFormulaReferenceFormIdentifier = 0,
	MADQLFormulaReferenceFormSingleQuoted,
	MADQLFormulaReferenceFormDoubleQuoted,
	MADQLFormulaReferenceFormBacktickQuoted,
	MADQLFormulaReferenceFormBracketQuoted,
	MADQLFormulaReferenceFormBraceQuoted,
	MADQLFormulaReferenceFormDollarBraceQuoted,
};

/// Scans one quoted or braced reference token starting at `start` (the opening
/// delimiter).  On success fills the form, the end index (exclusive), and the
/// unescaped token content (doubled closers collapse to one character).  On a
/// NUL byte or unterminated token returns NO and fills `errorDetail`.
FOUNDATION_EXPORT BOOL MADQLFormulaScanQuotedReference(NSString *source,
													   NSUInteger start,
													   MADQLFormulaReferenceForm * _Nullable outForm,
													   NSUInteger * _Nullable outEnd,
													   NSString * _Nullable * _Nullable outContent,
													   NSString * _Nullable * _Nullable outErrorDetail);

/// Writes `newKey` in `form`, applying the form's escaping rules; returns nil
/// when the form cannot represent the name (bare identifier requires a plain
/// non-keyword spelling; a single-quoted literal is never an identifier form).
FOUNDATION_EXPORT NSString * _Nullable MADQLFormulaReplacementForReferenceForm(NSString *newKey,
																			  MADQLFormulaReferenceForm form);

/// A catalog over the schema rows stored in a document model, keyed by logical
/// source name.  The offline counterpart of the live provider catalog used when
/// a stored definition is re-bound without connecting to any source.
@interface MADQLDocumentCatalog : NSObject <MADQLSourceCatalog>

- (instancetype)initWithModel:(RptqDocument *)model
		sourceDatabaseIdentifiers:(NSDictionary<NSString *, NSNumber *> *)databaseIdentifierByLogicalName
		NS_DESIGNATED_INITIALIZER;
- (instancetype)init NS_UNAVAILABLE;
+ (instancetype)new NS_UNAVAILABLE;

@end

@interface MADQLDocumentAuthoring : NSObject

/// Non-secret descriptors built from a document's stored RptqDatabase rows for
/// the program's logical sources, resolving SQLite paths against documentURL.
+ (nullable NSDictionary<NSString *, MADQLSourceDescriptor *> *)
		sourceDescriptorsForModel:(RptqDocument *)model
						  sources:(NSArray<MADQLDocumentSource *> *)sources
					  documentURL:(NSURL *)documentURL
							error:(NSError * _Nullable * _Nullable)error;

/// Builds a new revision-5 MADQL document at `url` (which must not exist): the
/// source rows and captured schema, one bridge query/field graph for every
/// query node, the generated table layout for the root's public outputs, and
/// the validated normalized MADQL definition.  The document is archived as
/// container 1.1 declaring `madql-definition` (and `query-composition`), never
/// written over an existing file.  Returns the built working document.
+ (nullable MADHeadlessDocument *)createDocumentAtURL:(NSURL *)url
											  program:(MADQLStatement *)program
									   boundStatement:(MADQLBoundStatement *)boundStatement
										  descriptors:(NSDictionary<NSString *, MADQLSourceDescriptor *> *)descriptors
											  schemas:(NSDictionary<NSString *, MADQLSourceSchema *> *)schemas
												error:(NSError * _Nullable * _Nullable)error;

/// Regenerates canonical MADQL text from a revision-5 document's structured
/// definition.  The stored secondary text is validated during the read; the
/// returned text is always regenerated from the structure.
+ (nullable NSString *)canonicalTextForStore:(MADStore *)store
									   error:(NSError * _Nullable * _Nullable)error;

/// Re-applies a compatible candidate-2 program to an existing revision-5
/// document, writing a new archive at `outURL`.  Output fields are matched by
/// their semantic identity (node structure + expression), never by ordinal
/// alone: output alias changes and projection reordering keep the existing
/// RptqQueryField identity (and therefore layout bindings); predicate, join
/// condition and ordering edits are applied.  Removing an output referenced by
/// layout or changing its type incompatibly is refused with the dependent
/// element/group identifiers, leaving the input and any existing destination
/// untouched.  `ifMatch` is an optional lowercase SHA-256 of the input file;
/// the destination is never overwritten.
+ (BOOL)applyProgram:(MADQLStatement *)program
			toDocument:(MADHeadlessDocument *)document
				 outURL:(NSURL *)outURL
			   ifMatch:(nullable NSString *)ifMatch
				 error:(NSError * _Nullable * _Nullable)error;

@end

NS_ASSUME_NONNULL_END

#endif
