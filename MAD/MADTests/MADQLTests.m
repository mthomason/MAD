//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT

//
//  MADQLTests.m
//  MADTests
//
//  The MADQL grammar, static semantics and standalone executor.  The executor
//  tests use real SQLite files, so the same driver and materialization path the
//  CLI uses is exercised; nothing here needs a server.
//

#import <XCTest/XCTest.h>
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

- (MADDatabaseConnection *)connectionForSource:(MADQLSourceDescriptor *)source error:(NSError **)error {
	NSURL *url = self.urls[source.logicalName];
	if (url == nil) {
		if (error) *error = [NSError errorWithDomain: @"MADQLTests" code: 1 userInfo: @{
			NSLocalizedDescriptionKey: @"No test URL for this source." }];
		return nil;
	}
	return [[MADDatabaseConnectionSqlite3 alloc] initWithUrl: url];
}

- (MADCredential *)credentialForSource:(MADQLSourceDescriptor *)source error:(NSError **)error {
	return nil;
}

@end

@interface MADQLTestCatalog : NSObject <MADQLSourceCatalog>
@property (nonatomic, strong) NSDictionary<NSString *, NSArray<MADQLTableInfo *> *> *tables;
@end

@implementation MADQLTestCatalog
- (NSArray<MADQLTableInfo *> *)tablesForSourceNamed:(NSString *)name error:(NSError **)error {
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
	XCTAssertEqual(sqlite3_open(path.UTF8String, &database), SQLITE_OK);
	for (NSString *statement in statements) {
		char *message = NULL;
		int result = sqlite3_exec(database, statement.UTF8String, NULL, NULL, &message);
		if (result != SQLITE_OK) {
			NSLog(@"SQLite fixture error: %s", message ?: "unknown");
		}
		XCTAssertEqual(result, SQLITE_OK);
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
	XCTAssertNotNil(result.program, @"diagnostics: %@", result.diagnostics);
	XCTAssertEqual(result.diagnostics.count, 0, @"diagnostics: %@", result.diagnostics);
	return result.program;
}

static NSString *MADQLDiagnosticCode(NSString *text) {
	MADQLParseResult *result = MADQLParseProgram(text);
	return result.diagnostics.firstObject.code;
}

#pragma mark - Tests

@interface MADQLTests : XCTestCase
@end

@implementation MADQLTests

#pragma mark Parser

- (void)testParsesCanonicalProgram {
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
	XCTAssertEqual(program.version, 1);
	XCTAssertEqual(program.sources.count, 2);
	XCTAssertEqual(program.queries.count, 3);
	XCTAssertEqualObjects(program.rootSymbol, @"balance");

	MADQLQuery *balance = program.queries[2];
	XCTAssertTrue(balance.isComposing);
	XCTAssertEqual(balance.inputs.count, 2);
	XCTAssertEqual(balance.joins.count, 1);
	XCTAssertEqual(balance.outputs.count, 3);
	XCTAssertEqualObjects(balance.outputs[0].key, @"invoice_id");
	XCTAssertEqual(balance.orderings.count, 1);
	XCTAssertTrue(balance.orderings[0].ascending);
	XCTAssertEqual(balance.joins[0].kind, MADQLJoinKindLeft);
}

- (void)testParsesPredicatesGroupingAndAggregates {
	NSString *text =
		@"MADQL 1; SOURCE s; "
		@"QUERY q ON s AS SELECT Invoice.Customer AS customer, SUM(Invoice.Total) AS total, COUNT(*) AS n "
		@"FROM Invoice WHERE Invoice.Total >= '10' AND Invoice.Customer <> 'x' "
		@"GROUP BY Invoice.Customer ORDER BY Invoice.Customer DESC; ROOT q;";
	MADQLProgram *program = MADQLParseOrFail(text);
	MADQLQuery *query = program.queries.firstObject;
	XCTAssertEqual(query.predicates.count, 2);
	XCTAssertEqual(query.predicates[0].predicateOperator, MADQLPredicateOperatorGreaterOrEqual);
	XCTAssertEqualObjects(query.predicates[0].literalValue, @"10");
	XCTAssertEqual(query.predicates[1].predicateOperator, MADQLPredicateOperatorNotEqual);
	XCTAssertEqual(query.groupBy.count, 1);
	XCTAssertEqual(query.outputs[1].aggregate, MADQLAggregateFunctionSum);
	XCTAssertEqual(query.outputs[2].aggregate, MADQLAggregateFunctionCount);
	XCTAssertTrue(query.outputs[2].aggregateStar);
	XCTAssertFalse(query.orderings[0].ascending);
}

- (void)testParsesQuotedNamesAndComments {
	NSString *text =
		@"MADQL 1;\n-- a line comment\n"
		@"SOURCE \"my source\";\n"
		@"QUERY \"q one\" ON \"my source\" AS "
		@"SELECT \"Order\".\"a.b\" AS \"the key\" FROM \"Order\";\n"
		@"ROOT \"q one\";\n";
	MADQLProgram *program = MADQLParseOrFail(text);
	XCTAssertEqualObjects(program.sources[0].symbol, @"my source");
	XCTAssertEqualObjects(program.queries[0].outputs[0].key, @"the key");
	XCTAssertEqualObjects(program.queries[0].inputs[0].name, @"Order");
}

- (void)testRejectsUnsupportedVersion {
	NSString *text = @"MADQL 2; SOURCE s; QUERY q ON s AS SELECT a.b AS c FROM t; ROOT q;";
	XCTAssertEqualObjects(MADQLDiagnosticCode(text), @"E_VERSION");
}

- (void)testRejectsSyntaxErrors {
	XCTAssertEqualObjects(MADQLDiagnosticCode(@"MADQL 1; SOURCE s;"), @"E_SYNTAX");
	XCTAssertEqualObjects(MADQLDiagnosticCode(@"MADQL 1; SOURCE s; QUERY q ON s AS SELECT * FROM t; ROOT q;"), @"E_UNSUPPORTED");
	XCTAssertEqualObjects(MADQLDiagnosticCode(@"MADQL 1; SOURCE s; QUERY q ON s AS SELECT a.b AS c FROM t JOIN u ON a.b = u.b; ROOT q;"), @"E_SYNTAX");
	XCTAssertEqualObjects(MADQLDiagnosticCode(@"MADQL 1; SOURCE s; QUERY q ON s AS SELECT a.b AS c FROM t WHERE a.b = 01; ROOT q;"), @"E_SYNTAX");
}

- (void)testSpanIsUtf8ByteRange {
	NSString *text = @"MADQL 1;\nSOURCE s;\nQUERY q ON s AS SELECT a.b AS c FROM t; ROOT q;\n";
	MADQLProgram *program = MADQLParseOrFail(text);
	MADQLOutput *output = program.queries[0].outputs[0];
	XCTAssertNotNil(output.span);
	NSData *data = [text dataUsingEncoding: NSUTF8StringEncoding];
	NSData *slice = [data subdataWithRange: NSMakeRange(output.span.startByte, output.span.endByte - output.span.startByte)];
	XCTAssertTrue(slice.length > 0);
}

#pragma mark Checker

- (void)testCheckerRejectsDuplicateOutputKeys {
	MADQLProgram *program = MADQLParseOrFail(
		@"MADQL 1; SOURCE s; QUERY q ON s AS SELECT a.b AS x, a.c AS x FROM t; ROOT q;");
	MADQLCheckedProgram *checked = [MADQLChecker checkProgram: program bindings: nil catalog: nil];
	XCTAssertFalse(checked.succeeded);
	XCTAssertEqualObjects(checked.diagnostics.firstObject.code, @"E_DUPLICATE");
}

- (void)testCheckerRejectsCycle {
	MADQLProgram *program = MADQLParseOrFail(
		@"MADQL 1; QUERY a AS SELECT b.x AS x FROM b; QUERY b AS SELECT a.x AS x FROM a; ROOT a;");
	MADQLCheckedProgram *checked = [MADQLChecker checkProgram: program bindings: nil catalog: nil];
	XCTAssertFalse(checked.succeeded);
	BOOL sawCycle = NO;
	for (MADQLDiagnostic *diagnostic in checked.diagnostics) {
		if ([diagnostic.code isEqualToString: @"E_CYCLE"]) sawCycle = YES;
	}
	XCTAssertTrue(sawCycle);
}

- (void)testCheckerRejectsUndeclaredRootAndQuery {
	MADQLProgram *program = MADQLParseOrFail(
		@"MADQL 1; SOURCE s; QUERY q ON s AS SELECT t.b AS x FROM t; ROOT missing;");
	MADQLCheckedProgram *checked = [MADQLChecker checkProgram: program bindings: nil catalog: nil];
	XCTAssertFalse(checked.succeeded);
	XCTAssertEqualObjects(checked.diagnostics.firstObject.code, @"E_ROOT");
}

- (void)testCheckerRequiresGroupingForNonAggregateOutputs {
	MADQLProgram *program = MADQLParseOrFail(
		@"MADQL 1; SOURCE s; QUERY q ON s AS SELECT a.b AS x, SUM(a.c) AS total FROM t; ROOT q;");
	MADQLCheckedProgram *checked = [MADQLChecker checkProgram: program bindings: nil catalog: nil];
	XCTAssertFalse(checked.succeeded);
	XCTAssertEqualObjects(checked.diagnostics.firstObject.code, @"E_SYNTAX");
}

- (void)testCheckerUsesCatalogForFieldsAndTypes {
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
	XCTAssertFalse(checked.succeeded);
	XCTAssertEqualObjects(checked.diagnostics.firstObject.code, @"E_FIELD");

	MADQLProgram *decimalJoin = MADQLParseOrFail(
		@"MADQL 1; SOURCE s; "
		@"QUERY a ON s AS SELECT Invoice.Id AS id, Invoice.Total AS total FROM Invoice; "
		@"QUERY b AS SELECT x.id AS left_id, y.id AS right_id FROM a AS x INNER JOIN a AS y ON x.id = y.id; ROOT b;");
	MADQLCheckedProgram *checkedJoin = [MADQLChecker checkProgram: decimalJoin bindings: @{ @"s": descriptor } catalog: catalog];
	XCTAssertTrue(checkedJoin.succeeded, @"%@", checkedJoin.diagnostics);

	MADQLProgram *decimalPredicate = MADQLParseOrFail(
		@"MADQL 1; SOURCE s; "
		@"QUERY a ON s AS SELECT Invoice.Id AS id, Invoice.Total AS total FROM Invoice; "
		@"QUERY b AS SELECT x.id FROM a AS x WHERE x.id > '3'; ROOT b;");
	MADQLCheckedProgram *checkedPredicate = [MADQLChecker checkProgram: decimalPredicate bindings: @{ @"s": descriptor } catalog: catalog];
	XCTAssertTrue(checkedPredicate.succeeded, @"%@", checkedPredicate.diagnostics);
}

#pragma mark Executor

- (void)testTwoSourceLeftJoin {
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
	XCTAssertNotNil(result, @"%@", error);
	XCTAssertEqual(result.columns.count, 3);
	XCTAssertEqual(result.rowCount, 3);
	XCTAssertEqualObjects(result.columns[0].key, @"invoice_id");
	XCTAssertEqualObjects(result.columns[1].key, @"total");
	XCTAssertEqualObjects(result.columns[2].key, @"amount");

	NSArray *first = result.rows[0];
	XCTAssertEqualObjects(first[0], @1);
	XCTAssertEqualObjects(first[1], @"40.00");
	XCTAssertEqualObjects(first[2], @"10.00");
	NSArray *third = result.rows[2];
	XCTAssertEqualObjects(third[0], @2);
	XCTAssertEqualObjects(third[2], [NSNull null]);
}

- (void)testZeroRowsIsSuccess {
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
	XCTAssertNotNil(result, @"%@", error);
	XCTAssertEqual(result.rowCount, 0);
	XCTAssertEqual(result.columns.count, 1);
	XCTAssertEqualObjects(result.columns[0].key, @"id");
}

- (void)testExactDecimalAggregation {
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
	XCTAssertNotNil(result, @"%@", error);
	XCTAssertEqual(result.rowCount, 2);
	XCTAssertEqualObjects(result.rows[0][0], @"a");
	XCTAssertEqualObjects(result.rows[0][1], @"100.00");
	XCTAssertEqualObjects(result.rows[0][2], @2);
	XCTAssertEqualObjects(result.rows[1][1], @"1.25");
}

- (void)testDeclaredDecimalScaleSurvivesSQLiteStorageClass {
	// SQLite stores 40.00 in NUMERIC(12,2) as integer 40 and 1234.50 as real
	// 1234.5.  The declared scale, not the first row's storage class, decides
	// the value: both must render with two fraction digits and neither may be
	// rejected as a non-integer.
	NSURL *billing = MADQLCreateSQLiteFile(@"declared-decimal.sqlite3", @[
		@"CREATE TABLE Sale (Id INTEGER, Amount NUMERIC(12,2));",
		@"INSERT INTO Sale VALUES (1, 40.00), (2, 1234.50), (3, 0.00), (4, NULL);",
	]);
	MADQLProgram *program = MADQLParseOrFail(
		@"MADQL 1; SOURCE s; QUERY q ON s AS SELECT Sale.Id AS id, Sale.Amount AS amount "
		@"FROM Sale ORDER BY Sale.Id; ROOT q;");
	MADQLSourceDescriptor *source = MADQLSQLiteSource(@"s", billing);
	MADQLTestProvider *provider = [[MADQLTestProvider alloc] init];
	provider.urls = @{ @"s": billing };
	MADQLExecutor *executor = [[MADQLExecutor alloc] initWithProgram: program
															  bindings: @{ @"s": source }
															  provider: provider
															   options: nil];
	NSError *error = nil;
	MADQueryResult *result = [executor executeWithError: &error];
	XCTAssertNotNil(result, @"%@", error);
	XCTAssertEqual(result.rowCount, 4);
	XCTAssertEqualObjects(result.rows[0][1], @"40.00");
	XCTAssertEqualObjects(result.rows[1][1], @"1234.50");
	XCTAssertEqualObjects(result.rows[2][1], @"0.00");
	XCTAssertEqualObjects(result.rows[3][1], [NSNull null]);
	MADQueryColumn *amount = result.columns[1];
	XCTAssertEqual(amount.kind, MADQueryValueKindNumber);
	XCTAssertEqual(amount.scale, 2);
}

- (void)testDecimalAggregateRejectsUnrepresentableInput {
	NSURL *billing = MADQLCreateSQLiteFile(@"bad-decimal.sqlite3", @[
		@"CREATE TABLE Invoice (Total TEXT);",
		@"INSERT INTO Invoice VALUES ('1.25'), ('not-a-number');",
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
	XCTAssertNil([executor executeWithError: &error]);
	XCTAssertEqualObjects(error.domain, MADQLErrorDomain);
	XCTAssertEqualObjects(error.userInfo[MADQLDiagnosticCodeErrorKey], @"E_UNREPRESENTABLE");
	XCTAssertTrue([error.localizedDescription rangeOfString: @"decimal"].location != NSNotFound);
}

- (void)testDecimalAggregateRejectsPrecisionOverloadAndOverflow {
	NSString *wide = @"99999999999999999999999999999999999999";	// 38 nines
	NSMutableString *insert = [NSMutableString stringWithString: @"INSERT INTO Invoice VALUES "];
	for (NSUInteger i = 0; i < 10; i++) {
		[insert appendFormat: @"%@('%@')", i == 0 ? @"" : @", ", wide];
	}
	[insert appendString: @";"];
	NSURL *billing = MADQLCreateSQLiteFile(@"overflow-decimal.sqlite3", @[
		@"CREATE TABLE Invoice (Total TEXT);",
		insert,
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
	XCTAssertNil([executor executeWithError: &error]);
	XCTAssertEqualObjects(error.userInfo[MADQLDiagnosticCodeErrorKey], @"E_UNREPRESENTABLE");

	NSURL *tooWide = MADQLCreateSQLiteFile(@"precision-decimal.sqlite3", @[
		@"CREATE TABLE Invoice (Total TEXT);",
		@"INSERT INTO Invoice VALUES ('123456789012345678901234567890123456789');",	// 39 digits
	]);
	MADQLProgram *wideProgram = MADQLParseOrFail(
		@"MADQL 1; SOURCE s; QUERY q ON s AS SELECT SUM(Invoice.Total) AS total FROM Invoice; ROOT q;");
	MADQLSourceDescriptor *wideSource = MADQLSQLiteSource(@"s", tooWide);
	MADQLTestProvider *wideProvider = [[MADQLTestProvider alloc] init];
	wideProvider.urls = @{ @"s": tooWide };
	MADQLExecutor *wideExecutor = [[MADQLExecutor alloc] initWithProgram: wideProgram
																 bindings: @{ @"s": wideSource }
																 provider: wideProvider
																  options: nil];
	error = nil;
	XCTAssertNil([wideExecutor executeWithError: &error]);
	XCTAssertEqualObjects(error.userInfo[MADQLDiagnosticCodeErrorKey], @"E_UNREPRESENTABLE");
}

- (void)testAggregateOrderingUsesTheAggregateOutput {
	NSURL *billing = MADQLCreateSQLiteFile(@"ordered-aggregate.sqlite3", @[
		@"CREATE TABLE Invoice (Customer TEXT, Total TEXT);",
		@"INSERT INTO Invoice VALUES ('small', '1'), ('large', '10'), ('large', '9'), ('medium', '12');",
	]);
	MADQLProgram *program = MADQLParseOrFail(
		@"MADQL 1; SOURCE s; QUERY q ON s AS SELECT Invoice.Customer AS customer, "
		@"SUM(Invoice.Total) AS total FROM Invoice GROUP BY Invoice.Customer ORDER BY Invoice.Total DESC; ROOT q;");
	MADQLSourceDescriptor *source = MADQLSQLiteSource(@"s", billing);
	MADQLTestProvider *provider = [[MADQLTestProvider alloc] init];
	provider.urls = @{ @"s": billing };
	MADQLExecutor *executor = [[MADQLExecutor alloc] initWithProgram: program
															  bindings: @{ @"s": source }
															  provider: provider
															   options: nil];
	NSError *error = nil;
	MADQueryResult *result = [executor executeWithError: &error];
	XCTAssertNotNil(result, @"%@", error);
	XCTAssertEqual(result.rowCount, 3);
	XCTAssertEqualObjects(result.rows[0][0], @"large");
	XCTAssertEqualObjects(result.rows[0][1], @"19");
	XCTAssertEqualObjects(result.rows[1][0], @"medium");
	XCTAssertEqualObjects(result.rows[1][1], @"12");
	XCTAssertEqualObjects(result.rows[2][0], @"small");
	XCTAssertEqualObjects(result.rows[2][1], @"1");
}

- (void)testDecimalSumHandlesExponentsAndRealValues {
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
	XCTAssertNotNil(result, @"%@", error);
	XCTAssertEqualObjects(result.rows[0][0], @"0.00003");
	XCTAssertEqualObjects(result.rows[0][1], @"0.0000003");
}

- (void)testDecimalSumAcceptsRepresentableTrailingZeros {
	NSURL *billing = MADQLCreateSQLiteFile(@"trailing-zero.sqlite3", @[
		@"CREATE TABLE Invoice (Total TEXT);",
		@"INSERT INTO Invoice VALUES ('100000000000000000000000000000000000000');",	// 1e38, one digit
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
	XCTAssertNotNil(result, @"a representable trailing-zero value is not an overflow: %@", error);
	XCTAssertEqualObjects(result.rows[0][0], @"100000000000000000000000000000000000000");
}

- (void)testIntegerSumOverflowIsUnrepresentable {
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
	XCTAssertNil([executor executeWithError: &error]);
	XCTAssertEqualObjects(error.userInfo[MADQLDiagnosticCodeErrorKey], @"E_UNREPRESENTABLE");
}

- (void)testDecimalAggregateRejectsMalformedLiterals {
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
	XCTAssertNil([executor executeWithError: &error]);
	XCTAssertEqualObjects(error.userInfo[MADQLDiagnosticCodeErrorKey], @"E_UNREPRESENTABLE");
}

- (void)testIntegerOutputRejectsNonIntegralValue {
	NSURL *billing = MADQLCreateSQLiteFile(@"mixed-integer.sqlite3", @[
		@"CREATE TABLE Counter (Value INTEGER);",
		// The first row types the output Integer; the second must not be
		// silently truncated to fit that kind.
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
	XCTAssertNil([executor executeWithError: &error]);
	XCTAssertEqualObjects(error.userInfo[MADQLDiagnosticCodeErrorKey], @"E_UNREPRESENTABLE");
}


- (void)testNonFiniteNumberIsUnrepresentable {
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
	XCTAssertNil([executor executeWithError: &error]);
	XCTAssertEqualObjects(error.userInfo[MADQLDiagnosticCodeErrorKey], @"E_UNREPRESENTABLE");
}

- (void)testAverageReportsSixPlacesForAnExactWholeResult {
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
	XCTAssertNotNil(result, @"%@", error);
	XCTAssertEqualObjects(result.rows.firstObject.firstObject, @"3.000000");
}

- (void)testEnumAndSetTypeNamesAreText {
	XCTAssertEqual(MADQueryValueKindForTypeName(@"enum"), MADQueryValueKindText);
	XCTAssertEqual(MADQueryValueKindForTypeName(@"set"), MADQueryValueKindText);
}

- (void)testNullDecimalAggregatesStayNullAndAverageRounds {
	NSURL *billing = MADQLCreateSQLiteFile(@"null-decimal.sqlite3", @[
		@"CREATE TABLE Invoice (GroupName TEXT, Total TEXT);",
		@"INSERT INTO Invoice VALUES ('a', '1'), ('a', '2'), ('a', '2'), ('empty', NULL);",
	]);
	MADQLProgram *program = MADQLParseOrFail(
		@"MADQL 1; SOURCE s; QUERY q ON s AS SELECT Invoice.GroupName AS name, "
		@"SUM(Invoice.Total) AS total, AVG(Invoice.Total) AS average, MIN(Invoice.Total) AS low, MAX(Invoice.Total) AS high "
		@"FROM Invoice GROUP BY Invoice.GroupName ORDER BY Invoice.GroupName; ROOT q;");
	MADQLSourceDescriptor *source = MADQLSQLiteSource(@"s", billing);
	MADQLTestProvider *provider = [[MADQLTestProvider alloc] init];
	provider.urls = @{ @"s": billing };
	MADQLExecutor *executor = [[MADQLExecutor alloc] initWithProgram: program
															  bindings: @{ @"s": source }
															  provider: provider
															   options: nil];
	NSError *error = nil;
	MADQueryResult *result = [executor executeWithError: &error];
	XCTAssertNotNil(result, @"%@", error);
	XCTAssertEqual(result.rowCount, 2);
	XCTAssertEqualObjects(result.rows[0][0], @"a");
	XCTAssertEqualObjects(result.rows[0][1], @"5");
	XCTAssertEqualObjects(result.rows[0][2], @"1.666667");
	XCTAssertEqualObjects(result.rows[0][3], @"1");
	XCTAssertEqualObjects(result.rows[0][4], @"2");
	XCTAssertEqualObjects(result.rows[1][0], @"empty");
	for (NSUInteger column = 1; column < 5; column++) {
		XCTAssertEqualObjects(result.rows[1][column], [NSNull null]);
	}
}

- (void)testQuotedDottedIdentifiersStayOneName {
	NSURL *billing = MADQLCreateSQLiteFile(@"dotted.sqlite3", @[
		@"CREATE TABLE \"sales.orders\" (\"id\" INTEGER, \"order.total\" TEXT);",
		@"INSERT INTO \"sales.orders\" VALUES (1, '10.00');",
	]);
	MADQLProgram *program = MADQLParseOrFail(
		@"MADQL 1; SOURCE s; QUERY q ON s AS SELECT \"sales.orders\".\"order.total\" AS amount "
		@"FROM \"sales.orders\" WHERE \"sales.orders\".\"id\" = 1; ROOT q;");
	MADQLSourceDescriptor *source = MADQLSQLiteSource(@"s", billing);
	MADQLTestProvider *provider = [[MADQLTestProvider alloc] init];
	provider.urls = @{ @"s": billing };
	MADQLExecutor *executor = [[MADQLExecutor alloc] initWithProgram: program
															  bindings: @{ @"s": source }
															  provider: provider
															   options: nil];
	NSError *error = nil;
	MADQueryResult *result = [executor executeWithError: &error];
	XCTAssertNotNil(result, @"dotted names must be quoted explicitly: %@", error);
	XCTAssertEqual(result.rowCount, 1);
	XCTAssertEqualObjects(result.rows[0][0], @"10.00");
}

- (void)testRowCeilingFailsWithoutPartialSuccess {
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
	XCTAssertNil(result);
	XCTAssertEqualObjects(error.domain, MADQLErrorDomain);
	XCTAssertEqualObjects(error.userInfo[MADQLDiagnosticCodeErrorKey], @"E_LIMIT");
}

- (void)testPagingAppliesToReturnedRowsOnly {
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
	XCTAssertNotNil(result, @"%@", error);
	XCTAssertEqual(result.rowCount, 4);
	XCTAssertEqual(result.returned, 2);
	XCTAssertTrue(result.truncated);
	XCTAssertEqualObjects(result.rows[0][0], @2);
	XCTAssertEqualObjects(result.rows[1][0], @3);
}

- (void)testPlanShowsTwoReadsAndOneLocalJoin {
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
	XCTAssertNotNil(plan, @"%@", error);
	XCTAssertEqual(plan.stages.count, 4);
	XCTAssertEqual(plan.stages[0].sql.length, 0, @"a plan without a driver must not emit placeholder SQL");
	XCTAssertEqualObjects(plan.stages[0].driverToken, @"mysql");
	XCTAssertEqualObjects(plan.stages[1].driverToken, @"postgres");
	XCTAssertEqual(plan.stages[2].kind, MADQLPlanStageKindLocalJoin);
	XCTAssertEqual(plan.stages[3].kind, MADQLPlanStageKindReturn);
	XCTAssertEqual(plan.checksPending.count, 2);
	XCTAssertTrue([plan.warnings count] > 0);
}

@end
