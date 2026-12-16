//
//  MADDatabaseSQLProtocol.h
//  MADAPI
//
//  Created by Michael on 9/3/17.
//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT
//

#ifndef MADDatabaseSQLProtocol_h
#define MADDatabaseSQLProtocol_h

#import <Foundation/NSObject.h>

@protocol MADDatabaseSQLProtocol <NSObject>

	+ (NSString *)newSafeQueryField:(NSString *)fieldName andTable:(NSString *)tableName;
	- (NSString *)queryKey:(NSString *)fieldName table:(NSString *)tableName;
	- (NSString *)newSafeIdentifier:(NSString *)fieldOrTableName;
	/// Quote one field name.  Unlike -newSafeIdentifier:, a dot inside the name
	/// is part of that name, never a schema/table separator.
	- (NSString *)newSafeFieldIdentifier:(NSString *)fieldName;
	- (NSString *)tableAliasForTable:(NSString *)tableName;

	// The two characters that quote an identifier in this dialect -- open then
	// close: "``" for MySQL, "[]" for T-SQL, "\"\"" by default.  The SQL
	// importer's lexer reads identifiers through it before any connection
	// exists (docs/developers/sql-entry.md §4).
	+ (NSString *)identifierQuoteCharacters;

	// Turns a value into a SQL literal, quoted and escaped for this dialect.  Its
	// counterpart for names is -newSafeIdentifier:; a name and a value are quoted the
	// same way but escaped differently, and only the dialect knows how.
	- (NSString *)newSafeLiteral:(NSString *)value;

	// The same, escaped by the rules of `connection`, the session the statement
	// will run on.  A caller that holds a connection for a query batch (the MADQL
	// executor's per-source session) passes it so every statement -- not only the
	// first -- is escaped by its own session.  nil uses the driver's ambient or
	// no-session rules, which is what a plan or preview without a connection gets.
	- (NSString *)newSafeLiteral:(NSString *)value onConnection:(id)connection;

	// The placeholder token for the parameter at 1-based `index` in SQL handed to
	// the optional -executeSQL:withParameters:... method.  The default is "?";
	// PostgreSQL uses "$index" and SQL Server native binding uses "@p<index>".
	- (NSString *)sqlParameterPlaceholderForIndex:(NSUInteger)index;

	- (NSString *)selectPart;
	- (NSString *)selectPartWithLimitedResults:(NSUInteger)limit;
	- (NSString *)sqlLimitClause;
	- (NSString *)sqlLimitClause:(NSUInteger)limit;
	- (NSString *)sqlRangeClauseWithLimit:(NSUInteger)limit offset:(NSUInteger)offset;
	- (NSString *)sqlDefaultRequiredOrderByClause;
	- (NSString *)fieldAliasForField:(NSString *)field withSafeTableName:(NSString *)safeTableName;
	- (NSString *)fieldAliasForField:(NSString *)fieldName andTableName:(NSString *)tableName;
	- (NSString *)tableAliasConnector;

	- (NSString *)sqlAggregateFunctionLength;
	- (NSString *)sqlAggregateFunctionMax;

	- (NSString *)sqlSampleDataForField:(NSString *)fieldName
							   andTable:(NSString *)tableName;

@end

#endif /* MADDatabaseSQLProtocol_h */
