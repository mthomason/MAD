//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT

//
//  MADQLTests.m
//  Linux/Tests
//
//  Ported from MAD/MADTests/MADQLTests.m: the MADQL 1 grammar, static
//  semantics and standalone executor.  The executor tests use real SQLite
//  files under a per-test temp directory, so the same driver and
//  materialization path the CLI uses is exercised; nothing here needs a
//  server.
//
//  Pinned here: the canonical program, predicates/grouping/aggregates, quoted
//  names and comments, the version/syntax/unsupported diagnostics, the UTF-8
//  span, duplicate output keys, cycles, the undeclared root, the grouping rule
//  for non-aggregate outputs, catalog field/type checks, the two-source left
//  join, zero rows, exact decimal aggregation, the row ceiling, paging, and
//  the plan's stages.
//

#import "MADTestSupport.h"

#import <sqlite3.h>

#import <MAD/MADQLProgram.h>
#import <MAD/MADQLError.h>
#import <MAD/MADQLSource.h>
#import <MAD/MADQLCheck.h>
#import <MAD/MADQLPlan.h>
#import <MAD/MADQLExecutor.h>
#import <MAD/MADQueryResult.h>
#import <MADSqlite3/MADDatabaseConnectionSqlite3.h>

#pragma mark - Test doubles

@interface MADQLTestProvider : NSObject <MADQLSourceConnectionProvider>
@property (nonatomic, strong) NSDictionary<NSString *, NSURL *> *urls;
@end

@implementation MADQLTestProvider

- (MADDatabaseConnection *)connectionForSource:(MADQLSourceDescriptor *)source
										 error:(NSError * __autoreleasing *)error {
	NSURL *url = self.urls[source.logicalName];
	if (url == nil) {
		if (error) *error = [NSError errorWithDomain: @"MADQLTests" code: 1 userInfo: @{
			NSLocalizedDescriptionKey: @"No test URL for this source." }];
		return nil;
	}
	// The engine is ARC and treats this +0, as the Xcode test's ARC return is.
	return [[[MADDatabaseConnectionSqlite3 alloc] initWithUrl: url] autorelease];
}

- (MADCredential *)credentialForSource:(__unused MADQLSourceDescriptor *)source
								 error:(__unused NSError * __autoreleasing *)error {
	return nil;
}

@end

@interface MADQLTestCatalog : NSObject <MADQLSourceCatalog>
@property (nonatomic, strong) NSDictionary<NSString *, NSArray<MADQLTableInfo *> *> *tables;
@end

@implementation MADQLTestCatalog
- (NSArray<MADQLTableInfo *> *)tablesForSourceNamed:(NSString *)name
											  error:(__unused NSError * __autoreleasing *)error {
	return self.tables[name];
}
@end

#pragma mark - Helpers

static NSURL *MADQLCreateSQLiteFile(NSString *name, NSArray<NSString *> *statements) {
	NSString *directory = [NSTemporaryDirectory() stringByAppendingPathComponent:
						   [NSString stringWithFormat: @"madql-tests-%@", NSUUID.UUID.UUIDString]];
	[[NSFileManager defaultManager] createDirectoryAtPath: directory
							  withIntermediateDirectories: YES
											   attributes: nil
													error: NULL];
	NSString *path = [directory stringByAppendingPathComponent: name];
	sqlite3 *database = NULL;
	MAD_PASS(sqlite3_open(path.UTF8String, &database) == SQLITE_OK, "the fixture database opens");
	for (NSString *statement in statements) {
		char *message = NULL;
		int result = sqlite3_exec(database, statement.UTF8String, NULL, NULL, &message);
		if (result != SQLITE_OK) {
			fprintf(stderr, "SQLite fixture error: %s\n", message ?: "unknown");
		}
		MAD_PASS(result == SQLITE_OK, "the fixture statement runs");
		sqlite3_free(message);
	}
	sqlite3_close(database);
	return [NSURL fileURLWithPath: path];
}

static MADQLSourceDescriptor *MADQLSQLiteSource(NSString *name, NSURL *url) {
	return [[MADQLSourceDescriptor alloc] initWithLogicalName: name
												  driverToken: @"sqlite3"
														 host: nil
														 port: 0
													 database: nil
													 instance: nil
													 filePath: url.path];
}

static MADQLProgram *MADQLParseOrFail(NSString *text) {
	MADQLParseResult *result = MADQLParseProgram(text);
	MAD_PASS(result.program != nil, "the program parses: %s",
			 [[result.diagnostics description] UTF8String] ?: "(no diagnostics)");
	MAD_PASS(result.diagnostics.count == 0, "the program has no diagnostics: %s",
			 [[result.diagnostics description] UTF8String] ?: "(no diagnostics)");
	return result.program;
}

static NSString *MADQLDiagnosticCode(NSString *text) {
	MADQLParseResult *result = MADQLParseProgram(text);
	return result.diagnostics.firstObject.code;
}

#pragma mark - Parser

static void testParsesCanonicalProgram(void) {
	NSString *text =
		@"MADQL 1;\n"
		@"SOURCE billing;\n"
		@"SOURCE ledger;\n"
		@"QUERY invoices ON billing AS\n"
		@"  SELECT Invoice.InvoiceId AS invoice_id, Invoice.Total AS total FROM Invoice;\n"
		@"QUERY payments ON ledger AS\n"
		@"  SELECT Payment.InvoiceId AS invoice_id, Payment.Amount AS amount FROM Payment;\n"
		@"QUERY balance AS\n"
		@"  SELECT i.invoice_id, i.total, p.amount\n"
		@"  FROM invoices AS i LEFT JOIN payments AS p ON i.invoice_id = p.invoice_id\n"
		@"  ORDER BY i.invoice_id;\n"
		@"ROOT balance;\n";
	MADQLProgram *program = MADQLParseOrFail(text);
	MAD_PASS(program.version == 1, "the program version is 1");
	MAD_PASS(program.sources.count == 2, "two sources are declared");
	MAD_PASS(program.queries.count == 3, "three queries are declared");
	MAD_PASS_EQUAL(program.rootSymbol, @"balance", "the root is balance");

	MADQLQuery *balance = program.queries[2];
	MAD_PASS(balance.isComposing, "the root query composes");
	MAD_PASS(balance.inputs.count == 2, "the root query has two inputs");
	MAD_PASS(balance.joins.count == 1, "the root query has one join");
	MAD_PASS(balance.outputs.count == 3, "the root query has three outputs");
	MAD_PASS_EQUAL(balance.outputs[0].key, @"invoice_id", "the first output keeps its key");
	MAD_PASS(balance.orderings.count == 1, "the root query has one ordering");
	MAD_PASS(balance.orderings[0].ascending, "the ordering is ascending");
	MAD_PASS(balance.joins[0].kind == MADQLJoinKindLeft, "the join is a left join");
}

static void testParsesPredicatesGroupingAndAggregates(void) {
	NSString *text =
		@"MADQL 1; SOURCE s; "
		@"QUERY q ON s AS SELECT Invoice.Customer AS customer, SUM(Invoice.Total) AS total, COUNT(*) AS n "
		@"FROM Invoice WHERE Invoice.Total >= '10' AND Invoice.Customer <> 'x' "
		@"GROUP BY Invoice.Customer ORDER BY Invoice.Customer DESC; ROOT q;";
	MADQLProgram *program = MADQLParseOrFail(text);
	MADQLQuery *query = program.queries.firstObject;
	MAD_PASS(query.predicates.count == 2, "two predicates are parsed");
	MAD_PASS(query.predicates[0].predicateOperator == MADQLPredicateOperatorGreaterOrEqual,
			 "the first predicate is greater-or-equal");
	MAD_PASS_EQUAL(query.predicates[0].literalValue, @"10", "the first literal is 10");
	MAD_PASS(query.predicates[1].predicateOperator == MADQLPredicateOperatorNotEqual,
			 "the second predicate is not-equal");
	MAD_PASS(query.groupBy.count == 1, "one grouping key is parsed");
	MAD_PASS(query.outputs[1].aggregate == MADQLAggregateFunctionSum, "the second output is a SUM");
	MAD_PASS(query.outputs[2].aggregate == MADQLAggregateFunctionCount, "the third output is a COUNT");
	MAD_PASS(query.outputs[2].aggregateStar, "the COUNT is a star");
	MAD_PASS(!query.orderings[0].ascending, "the ordering is descending");
}

static void testParsesQuotedNamesAndComments(void) {
	NSString *text =
		@"MADQL 1;\n-- a line comment\n"
		@"SOURCE \"my source\";\n"
		@"QUERY \"q one\" ON \"my source\" AS "
		@"SELECT \"Order\".\"a.b\" AS \"the key\" FROM \"Order\";\n"
		@"ROOT \"q one\";\n";
	MADQLProgram *program = MADQLParseOrFail(text);
	MAD_PASS_EQUAL(program.sources[0].symbol, @"my source", "the quoted source name survives");
	MAD_PASS_EQUAL(program.queries[0].outputs[0].key, @"the key", "the quoted output key survives");
	MAD_PASS_EQUAL(program.queries[0].inputs[0].name, @"Order", "the quoted table name survives");
}

static void testRejectsUnsupportedVersion(void) {
	NSString *text = @"MADQL 2; SOURCE s; QUERY q ON s AS SELECT a.b AS c FROM t; ROOT q;";
	MAD_PASS_EQUAL(MADQLDiagnosticCode(text), @"E_VERSION", "the unsupported version is E_VERSION");
}

static void testRejectsSyntaxErrors(void) {
	MAD_PASS_EQUAL(MADQLDiagnosticCode(@"MADQL 1; SOURCE s;"), @"E_SYNTAX",
				   "a missing query is E_SYNTAX");
	MAD_PASS_EQUAL(MADQLDiagnosticCode(@"MADQL 1; SOURCE s; QUERY q ON s AS SELECT * FROM t; ROOT q;"),
				   @"E_UNSUPPORTED", "a star projection is E_UNSUPPORTED");
	MAD_PASS_EQUAL(MADQLDiagnosticCode(@"MADQL 1; SOURCE s; QUERY q ON s AS SELECT a.b AS c FROM t JOIN u ON a.b = u.b; ROOT q;"),
				   @"E_SYNTAX", "a join in a leaf query is E_SYNTAX");
	MAD_PASS_EQUAL(MADQLDiagnosticCode(@"MADQL 1; SOURCE s; QUERY q ON s AS SELECT a.b AS c FROM t WHERE a.b = 01; ROOT q;"),
				   @"E_SYNTAX", "a leading-zero literal is E_SYNTAX");
}

static void testSpanIsUtf8ByteRange(void) {
	NSString *text = @"MADQL 1;\nSOURCE s;\nQUERY q ON s AS SELECT a.b AS c FROM t; ROOT q;\n";
	MADQLProgram *program = MADQLParseOrFail(text);
	MADQLOutput *output = program.queries[0].outputs[0];
	MAD_PASS(output.span != nil, "the output carries a span");
	NSData *data = [text dataUsingEncoding: NSUTF8StringEncoding];
	NSData *slice = [data subdataWithRange: NSMakeRange(output.span.startByte, output.span.endByte - output.span.startByte)];
	MAD_PASS(slice.length > 0, "the span is a non-empty UTF-8 byte range");
}

#pragma mark - Checker

static void testCheckerRejectsDuplicateOutputKeys(void) {
	MADQLProgram *program = MADQLParseOrFail(
		@"MADQL 1; SOURCE s; QUERY q ON s AS SELECT a.b AS x, a.c AS x FROM t; ROOT q;");
	MADQLCheckedProgram *checked = [MADQLChecker checkProgram: program bindings: nil catalog: nil];
	MAD_PASS(!checked.succeeded, "the duplicate-key program fails the check");
	MAD_PASS_EQUAL(checked.diagnostics.firstObject.code, @"E_DUPLICATE", "the diagnostic is E_DUPLICATE");
}

static void testCheckerRejectsCycle(void) {
	MADQLProgram *program = MADQLParseOrFail(
		@"MADQL 1; QUERY a AS SELECT b.x AS x FROM b; QUERY b AS SELECT a.x AS x FROM a; ROOT a;");
	MADQLCheckedProgram *checked = [MADQLChecker checkProgram: program bindings: nil catalog: nil];
	MAD_PASS(!checked.succeeded, "the cyclic program fails the check");
	BOOL sawCycle = NO;
	for (MADQLDiagnostic *diagnostic in checked.diagnostics) {
		if ([diagnostic.code isEqualToString: @"E_CYCLE"]) sawCycle = YES;
	}
	MAD_PASS(sawCycle, "a diagnostic is E_CYCLE");
}

static void testCheckerRejectsUndeclaredRootAndQuery(void) {
	MADQLProgram *program = MADQLParseOrFail(
		@"MADQL 1; SOURCE s; QUERY q ON s AS SELECT t.b AS x FROM t; ROOT missing;");
	MADQLCheckedProgram *checked = [MADQLChecker checkProgram: program bindings: nil catalog: nil];
	MAD_PASS(!checked.succeeded, "the undeclared-root program fails the check");
	MAD_PASS_EQUAL(checked.diagnostics.firstObject.code, @"E_ROOT", "the diagnostic is E_ROOT");
}

static void testCheckerRequiresGroupingForNonAggregateOutputs(void) {
	MADQLProgram *program = MADQLParseOrFail(
		@"MADQL 1; SOURCE s; QUERY q ON s AS SELECT a.b AS x, SUM(a.c) AS total FROM t; ROOT q;");
	MADQLCheckedProgram *checked = [MADQLChecker checkProgram: program bindings: nil catalog: nil];
	MAD_PASS(!checked.succeeded, "the ungrouped aggregate program fails the check");
	MAD_PASS_EQUAL(checked.diagnostics.firstObject.code, @"E_SYNTAX", "the diagnostic is E_SYNTAX");
}

static void testCheckerUsesCatalogForFieldsAndTypes(void) {
	MADQLTableInfo *table = [[MADQLTableInfo alloc] initWithName: @"Invoice"
														  fields: @[
		[[MADQLFieldInfo alloc] initWithName: @"Id" typeName: @"Integer" kind: MADQueryValueKindInteger],
		[[MADQLFieldInfo alloc] initWithName: @"Total" typeName: @"Decimal" kind: MADQueryValueKindNumber],
	]];
	MADQLTestCatalog *catalog = [[MADQLTestCatalog alloc] init];
	catalog.tables = @{ @"s": @[ table ] };
	MADQLSourceDescriptor *descriptor = [[MADQLSourceDescriptor alloc] initWithLogicalName: @"s"
																			driverToken: @"sqlite3"
																				   host: nil
																				   port: 0
																			   database: nil
																			   instance: nil
																			   filePath: @"/tmp/x.sqlite3"];

	MADQLProgram *missing = MADQLParseOrFail(
		@"MADQL 1; SOURCE s; QUERY q ON s AS SELECT Invoice.Nope AS x FROM Invoice; ROOT q;");
	MADQLCheckedProgram *checked = [MADQLChecker checkProgram: missing bindings: @{ @"s": descriptor } catalog: catalog];
	MAD_PASS(!checked.succeeded, "the unknown field fails the catalog check");
	MAD_PASS_EQUAL(checked.diagnostics.firstObject.code, @"E_FIELD", "the diagnostic is E_FIELD");

	MADQLProgram *decimalJoin = MADQLParseOrFail(
		@"MADQL 1; SOURCE s; "
		@"QUERY a ON s AS SELECT Invoice.Id AS id, Invoice.Total AS total FROM Invoice; "
		@"QUERY b AS SELECT x.id AS left_id, y.id AS right_id FROM a AS x INNER JOIN a AS y ON x.id = y.id; ROOT b;");
	MADQLCheckedProgram *checkedJoin = [MADQLChecker checkProgram: decimalJoin bindings: @{ @"s": descriptor } catalog: catalog];
	MAD_PASS(checkedJoin.succeeded, "the decimal join checks: %s",
			 [[checkedJoin.diagnostics description] UTF8String] ?: "(no diagnostics)");

	MADQLProgram *decimalPredicate = MADQLParseOrFail(
		@"MADQL 1; SOURCE s; "
		@"QUERY a ON s AS SELECT Invoice.Id AS id, Invoice.Total AS total FROM Invoice; "
		@"QUERY b AS SELECT x.id FROM a AS x WHERE x.id > '3'; ROOT b;");
	MADQLCheckedProgram *checkedPredicate = [MADQLChecker checkProgram: decimalPredicate bindings: @{ @"s": descriptor } catalog: catalog];
	MAD_PASS(checkedPredicate.succeeded, "the decimal predicate checks: %s",
			 [[checkedPredicate.diagnostics description] UTF8String] ?: "(no diagnostics)");
}

#pragma mark - Executor

static void testTwoSourceLeftJoin(void) {
	NSURL *billing = MADQLCreateSQLiteFile(@"billing.sqlite3", @[
		@"CREATE TABLE Invoice (InvoiceId INTEGER, Total TEXT);",
		@"INSERT INTO Invoice VALUES (1, '40.00'), (2, '60.00');",
	]);
	NSURL *ledger = MADQLCreateSQLiteFile(@"ledger.sqlite3", @[
		@"CREATE TABLE Payment (InvoiceId INTEGER, Amount TEXT);",
		@"INSERT INTO Payment VALUES (1, '10.00'), (1, '15.00'), (3, '0.00');",
	]);
	NSString *text =
		@"MADQL 1;\n"
		@"SOURCE billing;\nSOURCE ledger;\n"
		@"QUERY invoices ON billing AS SELECT Invoice.InvoiceId AS invoice_id, Invoice.Total AS total FROM Invoice;\n"
		@"QUERY payments ON ledger AS SELECT Payment.InvoiceId AS invoice_id, Payment.Amount AS amount FROM Payment;\n"
		@"QUERY balance AS SELECT i.invoice_id, i.total, p.amount FROM invoices AS i "
		@"LEFT JOIN payments AS p ON i.invoice_id = p.invoice_id ORDER BY i.invoice_id;\n"
		@"ROOT balance;\n";
	MADQLProgram *program = MADQLParseOrFail(text);
	MADQLTestProvider *provider = [[MADQLTestProvider alloc] init];
	provider.urls = @{ @"billing": billing, @"ledger": ledger };
	MADQLSourceDescriptor *billingSource = MADQLSQLiteSource(@"billing", billing);
	MADQLSourceDescriptor *ledgerSource = MADQLSQLiteSource(@"ledger", ledger);
	MADQLExecutor *executor = [[MADQLExecutor alloc] initWithProgram: program
															  bindings: @{ @"billing": billingSource, @"ledger": ledgerSource }
															  provider: provider
															   options: nil];
	NSError *error = nil;
	MADQueryResult *result = [executor executeWithError: &error];
	MAD_PASS(result != nil, "the executor returns a two-source result: %s",
			 [[error description] UTF8String] ?: "(no error)");
	MAD_PASS(result.columns.count == 3, "the result has three columns");
	MAD_PASS(result.rowCount == 3, "the result has three rows");
	MAD_PASS_EQUAL(result.columns[0].key, @"invoice_id", "the first column key is invoice_id");
	MAD_PASS_EQUAL(result.columns[1].key, @"total", "the second column key is total");
	MAD_PASS_EQUAL(result.columns[2].key, @"amount", "the third column key is amount");

	NSArray *first = result.rows[0];
	MAD_PASS_EQUAL(first[0], @1, "the first invoice id is 1");
	MAD_PASS_EQUAL(first[1], @"40.00", "the first total keeps its exact decimal");
	MAD_PASS_EQUAL(first[2], @"10.00", "the first payment is 10.00");
	NSArray *third = result.rows[2];
	MAD_PASS_EQUAL(third[0], @2, "the third row is invoice 2");
	MAD_PASS_EQUAL(third[2], [NSNull null], "the unmatched payment is NULL");
}

static void testZeroRowsIsSuccess(void) {
	NSURL *billing = MADQLCreateSQLiteFile(@"empty.sqlite3", @[
		@"CREATE TABLE Invoice (InvoiceId INTEGER, Total TEXT);",
	]);
	MADQLProgram *program = MADQLParseOrFail(
		@"MADQL 1; SOURCE s; QUERY q ON s AS SELECT Invoice.InvoiceId AS id FROM Invoice WHERE Invoice.InvoiceId = 99; ROOT q;");
	MADQLSourceDescriptor *source = MADQLSQLiteSource(@"s", billing);
	MADQLTestProvider *provider = [[MADQLTestProvider alloc] init];
	provider.urls = @{ @"s": billing };
	MADQLExecutor *executor = [[MADQLExecutor alloc] initWithProgram: program
															  bindings: @{ @"s": source }
															  provider: provider
															   options: nil];
	NSError *error = nil;
	MADQueryResult *result = [executor executeWithError: &error];
	MAD_PASS(result != nil, "zero rows is success: %s", [[error description] UTF8String] ?: "(no error)");
	MAD_PASS(result.rowCount == 0, "the result has no rows");
	MAD_PASS(result.columns.count == 1, "the result keeps its column");
	MAD_PASS_EQUAL(result.columns[0].key, @"id", "the column key is id");
}

static void testExactDecimalAggregation(void) {
	NSURL *billing = MADQLCreateSQLiteFile(@"agg.sqlite3", @[
		@"CREATE TABLE Invoice (Customer TEXT, Total TEXT);",
		@"INSERT INTO Invoice VALUES ('a', '40.00'), ('a', '60.00'), ('b', '1.25');",
	]);
	MADQLProgram *program = MADQLParseOrFail(
		@"MADQL 1; SOURCE s; QUERY q ON s AS SELECT Invoice.Customer AS customer, SUM(Invoice.Total) AS total, COUNT(*) AS n "
		@"FROM Invoice GROUP BY Invoice.Customer ORDER BY Invoice.Customer; ROOT q;");
	MADQLSourceDescriptor *source = MADQLSQLiteSource(@"s", billing);
	MADQLTestProvider *provider = [[MADQLTestProvider alloc] init];
	provider.urls = @{ @"s": billing };
	MADQLExecutor *executor = [[MADQLExecutor alloc] initWithProgram: program
															  bindings: @{ @"s": source }
															  provider: provider
															   options: nil];
	NSError *error = nil;
	MADQueryResult *result = [executor executeWithError: &error];
	MAD_PASS(result != nil, "the aggregate query runs: %s", [[error description] UTF8String] ?: "(no error)");
	MAD_PASS(result.rowCount == 2, "the result has two groups");
	MAD_PASS_EQUAL(result.rows[0][0], @"a", "the first group key is a");
	MAD_PASS_EQUAL(result.rows[0][1], @"100.00", "the decimal sum is exact");
	MAD_PASS_EQUAL(result.rows[0][2], @2, "the first group counts two rows");
	MAD_PASS_EQUAL(result.rows[1][1], @"1.25", "the second sum is exact");
}


static void testDecimalSumHandlesExponentsAndRealValues(void) {
	NSURL *billing = MADQLCreateSQLiteFile(@"exponent-decimal.sqlite3", @[
		@"CREATE TABLE Small (Amount REAL, Label TEXT);",
		@"INSERT INTO Small VALUES (0.00001, '1e-7'), (0.00002, '2e-7');",
	]);
	MADQLProgram *program = MADQLParseOrFail(
		@"MADQL 1; SOURCE s; QUERY q ON s AS SELECT SUM(Small.Amount) AS real_total, "
		@"SUM(Small.Label) AS text_total FROM Small; ROOT q;");
	MADQLSourceDescriptor *source = MADQLSQLiteSource(@"s", billing);
	MADQLTestProvider *provider = [[MADQLTestProvider alloc] init];
	provider.urls = @{ @"s": billing };
	MADQLExecutor *executor = [[MADQLExecutor alloc] initWithProgram: program
															  bindings: @{ @"s": source }
															  provider: provider
															   options: nil];
	NSError *error = nil;
	MADQueryResult *result = [executor executeWithError: &error];
	MAD_PASS(result != nil, "the exponent sum runs: %s", [[error description] UTF8String] ?: "(no error)");
	MAD_PASS_EQUAL(result.rows[0][0], @"0.00003", "REAL exponent sum keeps its scale");
	MAD_PASS_EQUAL(result.rows[0][1], @"0.0000003", "text exponent sum keeps its scale");
}

static void testDecimalSumAcceptsRepresentableTrailingZeros(void) {
	NSURL *billing = MADQLCreateSQLiteFile(@"trailing-zero.sqlite3", @[
		@"CREATE TABLE Invoice (Total TEXT);",
		@"INSERT INTO Invoice VALUES ('100000000000000000000000000000000000000');",
	]);
	MADQLProgram *program = MADQLParseOrFail(
		@"MADQL 1; SOURCE s; QUERY q ON s AS SELECT SUM(Invoice.Total) AS total FROM Invoice; ROOT q;");
	MADQLSourceDescriptor *source = MADQLSQLiteSource(@"s", billing);
	MADQLTestProvider *provider = [[MADQLTestProvider alloc] init];
	provider.urls = @{ @"s": billing };
	MADQLExecutor *executor = [[MADQLExecutor alloc] initWithProgram: program
															  bindings: @{ @"s": source }
															  provider: provider
															   options: nil];
	NSError *error = nil;
	MADQueryResult *result = [executor executeWithError: &error];
	MAD_PASS(result != nil, "a representable trailing-zero value is accepted: %s", [[error description] UTF8String] ?: "(no error)");
	MAD_PASS_EQUAL(result.rows[0][0], @"100000000000000000000000000000000000000", "the trailing-zero value is exact");
}

static void testIntegerSumOverflowIsUnrepresentable(void) {
	NSURL *billing = MADQLCreateSQLiteFile(@"integer-overflow.sqlite3", @[
		@"CREATE TABLE Counter (Value INTEGER);",
		@"INSERT INTO Counter VALUES (9223372036854775807), (9223372036854775807);",
	]);
	MADQLProgram *program = MADQLParseOrFail(
		@"MADQL 1; SOURCE s; QUERY q ON s AS SELECT SUM(Counter.Value) AS total FROM Counter; ROOT q;");
	MADQLSourceDescriptor *source = MADQLSQLiteSource(@"s", billing);
	MADQLTestProvider *provider = [[MADQLTestProvider alloc] init];
	provider.urls = @{ @"s": billing };
	MADQLExecutor *executor = [[MADQLExecutor alloc] initWithProgram: program
															  bindings: @{ @"s": source }
															  provider: provider
															   options: nil];
	NSError *error = nil;
	MAD_PASS([executor executeWithError: &error] == nil, "integer SUM overflow fails");
	MAD_PASS_EQUAL(error.userInfo[MADQLDiagnosticCodeErrorKey], @"E_UNREPRESENTABLE", "integer SUM overflow is E_UNREPRESENTABLE");
}

static void testDecimalAggregateRejectsMalformedLiterals(void) {
	NSURL *billing = MADQLCreateSQLiteFile(@"malformed-decimal.sqlite3", @[
		@"CREATE TABLE Invoice (Total TEXT);",
		@"INSERT INTO Invoice VALUES ('1..2'), ('1.2.3');",
	]);
	MADQLProgram *program = MADQLParseOrFail(
		@"MADQL 1; SOURCE s; QUERY q ON s AS SELECT SUM(Invoice.Total) AS total FROM Invoice; ROOT q;");
	MADQLSourceDescriptor *source = MADQLSQLiteSource(@"s", billing);
	MADQLTestProvider *provider = [[MADQLTestProvider alloc] init];
	provider.urls = @{ @"s": billing };
	MADQLExecutor *executor = [[MADQLExecutor alloc] initWithProgram: program
															  bindings: @{ @"s": source }
															  provider: provider
															   options: nil];
	NSError *error = nil;
	MAD_PASS([executor executeWithError: &error] == nil, "a malformed decimal literal fails");
	MAD_PASS_EQUAL(error.userInfo[MADQLDiagnosticCodeErrorKey], @"E_UNREPRESENTABLE",
				   "a malformed decimal literal is E_UNREPRESENTABLE");
}

static void testIntegerOutputRejectsNonIntegralValue(void) {
	NSURL *billing = MADQLCreateSQLiteFile(@"mixed-integer.sqlite3", @[
		@"CREATE TABLE Counter (Value INTEGER);",
		@"INSERT INTO Counter VALUES (1), (1.5);",
	]);
	MADQLProgram *program = MADQLParseOrFail(
		@"MADQL 1; SOURCE s; QUERY q ON s AS SELECT Counter.Value AS value FROM Counter; ROOT q;");
	MADQLSourceDescriptor *source = MADQLSQLiteSource(@"s", billing);
	MADQLTestProvider *provider = [[MADQLTestProvider alloc] init];
	provider.urls = @{ @"s": billing };
	MADQLExecutor *executor = [[MADQLExecutor alloc] initWithProgram: program
															  bindings: @{ @"s": source }
															  provider: provider
															   options: nil];
	NSError *error = nil;
	MAD_PASS([executor executeWithError: &error] == nil, "a non-integral value in an integer output fails");
	MAD_PASS_EQUAL(error.userInfo[MADQLDiagnosticCodeErrorKey], @"E_UNREPRESENTABLE",
				   "the non-integral value is E_UNREPRESENTABLE");
}


static void testNonFiniteNumberIsUnrepresentable(void) {
	NSURL *billing = MADQLCreateSQLiteFile(@"non-finite.sqlite3", @[
		@"CREATE TABLE Measurement (Value REAL);",
		@"INSERT INTO Measurement VALUES (1e999);",
	]);
	MADQLProgram *program = MADQLParseOrFail(
		@"MADQL 1; SOURCE s; QUERY q ON s AS SELECT Measurement.Value AS value FROM Measurement; ROOT q;");
	MADQLSourceDescriptor *source = MADQLSQLiteSource(@"s", billing);
	MADQLTestProvider *provider = [[MADQLTestProvider alloc] init];
	provider.urls = @{ @"s": billing };
	MADQLExecutor *executor = [[MADQLExecutor alloc] initWithProgram: program
															  bindings: @{ @"s": source }
															  provider: provider
															   options: nil];
	NSError *error = nil;
	MAD_PASS([executor executeWithError: &error] == nil, "a non-finite number fails");
	MAD_PASS_EQUAL(error.userInfo[MADQLDiagnosticCodeErrorKey], @"E_UNREPRESENTABLE",
				   "a non-finite number is E_UNREPRESENTABLE");
}

static void testAverageReportsSixPlacesForAnExactWholeResult(void) {
	NSURL *billing = MADQLCreateSQLiteFile(@"average-scale.sqlite3", @[
		@"CREATE TABLE Invoice (Total TEXT);",
		@"INSERT INTO Invoice VALUES ('2'), ('4');",
	]);
	MADQLProgram *program = MADQLParseOrFail(
		@"MADQL 1; SOURCE s; QUERY q ON s AS SELECT AVG(Invoice.Total) AS average FROM Invoice; ROOT q;");
	MADQLSourceDescriptor *source = MADQLSQLiteSource(@"s", billing);
	MADQLTestProvider *provider = [[MADQLTestProvider alloc] init];
	provider.urls = @{ @"s": billing };
	MADQLExecutor *executor = [[MADQLExecutor alloc] initWithProgram: program
															  bindings: @{ @"s": source }
															  provider: provider
															   options: nil];
	NSError *error = nil;
	MADQueryResult *result = [executor executeWithError: &error];
	MAD_PASS(result != nil, "the average query runs: %s", [[error description] UTF8String] ?: "(no error)");
	MAD_PASS_EQUAL(result.rows[0][0], @"3.000000", "AVG supplies the documented six decimal places");
}

static void testEnumAndSetTypeNamesAreText(void) {
	MAD_PASS(MADQueryValueKindForTypeName(@"enum") == MADQueryValueKindText, "ENUM is a text label");
	MAD_PASS(MADQueryValueKindForTypeName(@"set") == MADQueryValueKindText, "SET is a text label");
}

static void testRowCeilingFailsWithoutPartialSuccess(void) {
	NSURL *billing = MADQLCreateSQLiteFile(@"limit.sqlite3", @[
		@"CREATE TABLE Invoice (InvoiceId INTEGER);",
		@"INSERT INTO Invoice VALUES (1), (2), (3);",
	]);
	MADQLProgram *program = MADQLParseOrFail(
		@"MADQL 1; SOURCE s; QUERY q ON s AS SELECT Invoice.InvoiceId AS id FROM Invoice; ROOT q;");
	MADQLSourceDescriptor *source = MADQLSQLiteSource(@"s", billing);
	MADQLTestProvider *provider = [[MADQLTestProvider alloc] init];
	provider.urls = @{ @"s": billing };
	MADQLExecutionOptions *options = [[MADQLExecutionOptions alloc] init];
	options.maximumRows = 2;
	MADQLExecutor *executor = [[MADQLExecutor alloc] initWithProgram: program
															  bindings: @{ @"s": source }
															  provider: provider
															   options: options];
	NSError *error = nil;
	MADQueryResult *result = [executor executeWithError: &error];
	MAD_PASS(result == nil, "the row ceiling withholds the result");
	MAD_PASS_EQUAL(error.domain, MADQLErrorDomain, "the error is in the MADQL domain");
	MAD_PASS_EQUAL(error.userInfo[MADQLDiagnosticCodeErrorKey], @"E_LIMIT", "the diagnostic is E_LIMIT");
}

static void testPagingAppliesToReturnedRowsOnly(void) {
	NSURL *billing = MADQLCreateSQLiteFile(@"page.sqlite3", @[
		@"CREATE TABLE Invoice (InvoiceId INTEGER);",
		@"INSERT INTO Invoice VALUES (1), (2), (3), (4);",
	]);
	MADQLProgram *program = MADQLParseOrFail(
		@"MADQL 1; SOURCE s; QUERY q ON s AS SELECT Invoice.InvoiceId AS id FROM Invoice ORDER BY Invoice.InvoiceId; ROOT q;");
	MADQLSourceDescriptor *source = MADQLSQLiteSource(@"s", billing);
	MADQLTestProvider *provider = [[MADQLTestProvider alloc] init];
	provider.urls = @{ @"s": billing };
	MADQLExecutionOptions *options = [[MADQLExecutionOptions alloc] init];
	options.pageLimit = 2;
	options.pageOffset = 1;
	MADQLExecutor *executor = [[MADQLExecutor alloc] initWithProgram: program
															  bindings: @{ @"s": source }
															  provider: provider
															   options: options];
	NSError *error = nil;
	MADQueryResult *result = [executor executeWithError: &error];
	MAD_PASS(result != nil, "the paged query runs: %s", [[error description] UTF8String] ?: "(no error)");
	MAD_PASS(result.rowCount == 4, "the row count is the unpaged total");
	MAD_PASS(result.returned == 2, "the page returns two rows");
	MAD_PASS(result.truncated, "the result reports truncation");
	MAD_PASS_EQUAL(result.rows[0][0], @2, "the page starts at the offset");
	MAD_PASS_EQUAL(result.rows[1][0], @3, "the page continues in order");
}

static void testPlanShowsTwoReadsAndOneLocalJoin(void) {
	MADQLProgram *program = MADQLParseOrFail(
		@"MADQL 1; SOURCE a; SOURCE b; "
		@"QUERY x ON a AS SELECT T.Id AS id FROM T; "
		@"QUERY y ON b AS SELECT U.Id AS id FROM U; "
		@"QUERY z AS SELECT x.id AS left_id, y.id AS right_id FROM x INNER JOIN y ON x.id = y.id; ROOT z;");
	MADQLSourceDescriptor *sa = [[MADQLSourceDescriptor alloc] initWithLogicalName: @"a" driverToken: @"mysql"
																			 host: @"a.example" port: 3306 database: @"d" instance: nil filePath: nil];
	MADQLSourceDescriptor *sb = [[MADQLSourceDescriptor alloc] initWithLogicalName: @"b" driverToken: @"postgres"
																			 host: @"b.example" port: 5432 database: @"d" instance: nil filePath: nil];
	MADQLTestProvider *provider = [[MADQLTestProvider alloc] init];
	provider.urls = @{};
	MADQLExecutor *executor = [[MADQLExecutor alloc] initWithProgram: program
															  bindings: @{ @"a": sa, @"b": sb }
															  provider: provider
															   options: nil];
	NSError *error = nil;
	MADQLPlan *plan = [executor planWithCatalog: nil error: &error];
	MAD_PASS(plan != nil, "the plan is derived: %s", [[error description] UTF8String] ?: "(no error)");
	MAD_PASS(plan.stages.count == 4, "the plan has four stages");
	MAD_PASS(plan.stages[0].sql.length == 0, "a plan without a driver does not emit placeholder SQL");
	MAD_PASS_EQUAL(plan.stages[0].driverToken, @"mysql", "the first read is MySQL");
	MAD_PASS_EQUAL(plan.stages[1].driverToken, @"postgres", "the second read is PostgreSQL");
	MAD_PASS(plan.stages[2].kind == MADQLPlanStageKindLocalJoin, "the third stage is the local join");
	MAD_PASS(plan.stages[3].kind == MADQLPlanStageKindReturn, "the fourth stage returns the rows");
	MAD_PASS(plan.checksPending.count == 2, "two checks are pending the live catalog");
	MAD_PASS(plan.warnings.count > 0, "the plan carries a warning");
}

MAD_TEST_MAIN("MADQLTests",
	MAD_TEST(testParsesCanonicalProgram),
	MAD_TEST(testParsesPredicatesGroupingAndAggregates),
	MAD_TEST(testParsesQuotedNamesAndComments),
	MAD_TEST(testRejectsUnsupportedVersion),
	MAD_TEST(testRejectsSyntaxErrors),
	MAD_TEST(testSpanIsUtf8ByteRange),
	MAD_TEST(testCheckerRejectsDuplicateOutputKeys),
	MAD_TEST(testCheckerRejectsCycle),
	MAD_TEST(testCheckerRejectsUndeclaredRootAndQuery),
	MAD_TEST(testCheckerRequiresGroupingForNonAggregateOutputs),
	MAD_TEST(testCheckerUsesCatalogForFieldsAndTypes),
	MAD_TEST(testTwoSourceLeftJoin),
	MAD_TEST(testZeroRowsIsSuccess),
	MAD_TEST(testExactDecimalAggregation),
	MAD_TEST(testDecimalSumHandlesExponentsAndRealValues),
	MAD_TEST(testDecimalSumAcceptsRepresentableTrailingZeros),
	MAD_TEST(testIntegerSumOverflowIsUnrepresentable),
	MAD_TEST(testDecimalAggregateRejectsMalformedLiterals),
	MAD_TEST(testIntegerOutputRejectsNonIntegralValue),
	MAD_TEST(testNonFiniteNumberIsUnrepresentable),
	MAD_TEST(testAverageReportsSixPlacesForAnExactWholeResult),
	MAD_TEST(testEnumAndSetTypeNamesAreText),
	MAD_TEST(testRowCeilingFailsWithoutPartialSuccess),
	MAD_TEST(testPagingAppliesToReturnedRowsOnly),
	MAD_TEST(testPlanShowsTwoReadsAndOneLocalJoin));
