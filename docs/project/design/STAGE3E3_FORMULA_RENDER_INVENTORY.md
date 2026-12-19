# MAD Stage 3E.3 research — formula and expression inventory

**Date:** 2026-12-18
**Inspected MAD revision:** merged `master` at
`d2112ee7986e6837fc404340477d69e44639e242` (Merge pull request #121; its tree
is identical to the PR #121 head `7eea89482e4ea53a43159aff669b99f3e6512f62`).
**Inspected Scrimpter revision:** local checkout at
`c03ce228c34ec3810e11539a6faaf49089f9495e`.
**Method:** read-only source/document inspection; no builds, tests, benchmarks,
CLI runs or external research. “Confirmed” below means source-confirmed by file
inspection, not runtime-verified; “Inference” marks conclusions that require a
design or runtime check.

---

## 1. Executive summary

- **MADQL has a genuine parser/AST frontend, but no independent expression
  evaluator.** Lexing, recursive-descent parsing, AST types, spans and a
  deterministic canonical printer are pure Foundation code with no I/O.
  Binding/type checking is also source-independent. Evaluation, however, is
  always SQL: the executor compiles expressions either to source-provider SQL
  (when the node is pushable) or to local SQL over a private SQLite workspace
  using registered scalar/aggregate UDFs for exact decimals, checked int64,
  casts, LIKE and text functions. The exact-decimal/text/cast helpers exist as
  static C functions inside `MADQLExecutor.m`, largely taking `sqlite3_value *`
  or `sqlite3_context *`; there is no exported typed-value operation API.
- **The stored formula element is preserved-only.** It persists `source`, `name`
  and four `int16_t` metadata fields, optionally linked from an aggregate
  element. No code parses a formula into an executable representation or draws
  one. Formula text is touched only by two independent token-aware rename
  rewriters (`madql apply` and `sources apply`), which already diverge:
  `sources apply` lacks the brace/dollar-brace reference tokens handled by
  `madql apply` (`BUG-010`). The page walk emits a text-less line with kind
  `Formula` (blank HTML div, no PDF drawing, kind/frame only in JSON-report;
  designers show the source text).
- **No designer UI can author or safely handle formula aggregate inputs.** iOS
  models only a query-field input (dormant `MADViewTagFieldOrFormulaSelector`
  code) and opening a formula-linked aggregate triggers a live-update path that
  clears both relationships and saves; macOS shows "(Unbound)"/`Sum((null))`
  and Duplicate rebinds to the first query field; Windows/`mad serve` omits
  `aggregateFunction` from its layout contract and the WPF inspector has no
  aggregate function/scope/field controls (`BUG-011`, `BUG-012`, `BUG-013`,
  `DEBT-008`).
- **Report evaluation is a two-phase pipeline.** `MADReportFormatter` performs a
  layout/index pass over the pinned, sorted result, measuring stored section
  layouts and recording row IDs per page; it resolves no element values. Then
  `MADReportPageBuilder` builds each requested page, constructing every element
  placement and resolving its value synchronously from the pinned result table.
  Aggregate elements issue aggregate queries on demand per placement. Nothing
  evaluated is cached across pages or exports; every export preparation clears
  operation scratch and forces a new layout pass.
- **The `MADValueProvider` boundary exists but is narrow.** Only static and
  dynamic label references conform. Aggregate, group-key and barcode elements
  keep separate resolution paths. Provider context exposes only datasource, page
  index and detail row ID; there is no previous-row, group-level, page-count or
  system-value API. Conditional appearance has no persisted model or evaluation
  contract at all.
- **Scrimpter is not directly reusable.** Its ObjC AST/evaluator is small and
  MIT-licensed, but values are IEEE doubles with locale-sensitive conversions,
  NULL is two-valued/soft-failing, evaluation is coupled to parse completion,
  the engine is process-global and non-concurrent, and it has no cancellation,
  budget, exact decimal, date or host-field-binding mechanism. Its build is
  macOS/iOS Xcode-only. Only design ideas (parse/evaluate separation, conflict-
  free grammar, source locations) or heavily rewritten components are reusable.
- **Register changes:** added `BUG-010`, `DEBT-006`, `DEBT-007` and
  `DESIGN-007`; added a related-link line to `DESIGN-004`. Register checker
  passed.

---

## 2. Existing implementation inventory

### 2.1 MADQL expression machinery (`MAD/Source/MADQL/`)

| Area | Source and symbols | Current mechanism | Independence |
|---|---|---|---|
| Lexing | `MADQLStatement.h/.m`: `MADQLSyntaxTokenKind`, `MADQLSyntaxToken`, `MADQLTokenizeStatement` | UTF-8 byte-span lexer for identifiers, quoted names, strings, integers, decimals, keywords, punctuation, operators; diagnostics with spans, line/column | Pure Foundation; no I/O, catalog or SQLite dependency |
| Parsing / AST | `MADQLStatement.h/.m`: `MADQLParseStatement`, `MADQLStatement`, `MADQLSelectQuery`, `MADQLExpression`, `MADQLExpressionKind`, `MADQLExpressionOperator`, `MADQLScalarFunctionKind`, `MADQLAggregateKind`, `MADQLLiteralKind`, `MADQLParameterDeclaration`, `MADQLOrderKey`, `MADQLSelectItem`, relations | Recursive-descent parser for candidate-2 `PARAMETER`/`WITH`/`SELECT`/set operations; expression node kinds include reference, parameter, literal, unary, binary, comparison, logical, NOT, IS NULL, IN list, BETWEEN, LIKE, aggregate, COALESCE, CASE, scalar function, CAST; bound annotations are fields on the same nodes | No I/O or binding required to parse/print; query-oriented grammar, no expression-only entry point |
| Canonical printing | `MADQLStatement.h/.m`: `MADQLCanonicalTextForStatement`, `MADQLCanonicalIdentifier`; `MADQLBinding.h`: `MADQLCanonicalTextForBoundStatement` | Deterministic text output using bound annotations when present | Pure Foundation |
| Legacy frontend | `MADQLProgram.h/.m`: `MADQLProgram`, `MADQLQuery`, `MADQLJoin`, `MADQLPredicate`, `MADQLOutput`, `MADQLParseProgram`, `MADQLValidateBindingsDictionary` | Historical `MADQL 1;` parser/binder retained for legacy editing profile / `check --for-save` | Not the modern expression AST; do not confuse with candidate-2 |
| Static semantics / name binding | `MADQLBinding.h/.m`: `MADQLBinder +bindStatement:bindings:catalog:`, `MADQLBinderType`, `-bindExpression:context:`, `MADQLBoundStatement`, `MADQLBoundNode`, `MADQLBoundOutput`, `MADQLBoundInput`, `MADQLBoundOrderKey`; `MADQLCheck.h/.m`: `MADQLChecker`, `MADQueryValueKindForTypeName` | Resolves sources, scopes, aliases, qualified paths and output identity; infers kind/scale/nullability for literals, parameters, arithmetic, comparisons, CASE/COALESCE, functions, aggregates, CAST; validates aggregate/GROUP BY/HAVING/ORDER rules; decides node pushability and lowering | Depends on descriptors/catalog (`MADQLSource.h`) and AST, not on a live connection; expression binding is tied to query-node/input context |
| Execution / expression evaluation | `MADQLExecutor.h/.m`: `MADQLExecutor`, `-compileLocalExpression:context:`, `-compileSourceExpression:context:`, UDF registration in `-openLocalDatabaseWithError:` (around lines 4339–4419); `MADQLPlan.h/.m`; `MADQueryResult.h/.m` | Lowers expressions to SQL strings. Pushable source nodes use provider SQL; local execution materializes sources into a private SQLite workspace and evaluates SQL there with custom functions registered via `sqlite3_create_function`. No AST-walking evaluator exists | Firmly coupled to SQLite/SQL generation, provider tokens and the workspace |
| Typed result | `MADQueryResult.h/.m`: `MADQueryValueKind`, `MADQueryColumn`, `MADQueryResult`, `MADQueryStringAtScale` | Ordered columns, lazy SQLite-backed rows, exact decimals as strings at declared scale, integer/number/text/boolean/date/time/timestamp/binary/null kinds; machine-value conversion | Foundation-only result contract independent of documents/layout/exporters |
| Document authoring / formula rewrite | `MADQLDocumentAuthoring.h/.m`: `MADQLDocumentCatalog`, `+createDocumentAtURL:...`, `+applyProgram:toDocument:outURL:ifMatch:error:`, file-static `MADQLFormulaTokenize`, `MADQLApplyParseFormula`, `MADQLFormulaReplacementForNewKey`, `MADQLApplyOutputForFormulaName` | Revision-5 save/emit/apply, offline catalog binding, compatible re-apply; scans stored formula text only to locate/rename field references in scope | Uses AST/parser plus store; contains a separate formula lexer/resolver, not an expression parser |
| Errors / diagnostics | `MADQLError.h/.m`: `MADQLErrorDomain`, `MADQLErrorCode`, `MADQLDiagnostic`, `MADQLErrorWithDiagnostic(s)`, `MADQLErrorWithConnectionFailure`; `MADQLSource.h/.m`: `MADQLSourceDescriptor`, catalogs, `MADQLExecutionOptions` | One error domain per MADQL surface; structured diagnostics/spans, redaction and connection-failure policy; execution budgets/timeouts/cancel | Reusable error/classification model; not wired into report render errors (`MADReportRenderErrorDomain`) |

**Extraction inventory inside `MADQLExecutor.m` (all file-static; confirmed).**
Pure Foundation/decimal-text helpers that do not themselves require SQLite:
`MADQLNumericLiteralSyntaxIsValid`, `MADQLStrictIntegerText`,
`MADQLStrictInteger`, `MADQLInt64Add/Sub/Mul`, `MADQLDecimalParseString`,
`MADQLDecimalFormatNumber`, `MADQLDecimalCompute`, `MADQLDecimalOperate`,
`MADQLCastStrictDecimalText`, `MADQLCastSplitFixed`, `MADQLCastIsAllZero`,
`MADQLCastFormatDecimalAtScale`, `MADQLCastIntegerValue`,
`MADQLFloorCeilingFixed`, `MADQLRoundDecimalFixed`, `MADQLInt64AbsChecked`,
`MADQLRoundInt64`, `MADQLUnicodeScalars`. SQLite-value/context-bound wrappers
that would need a typed-value adapter: decimal UDFs
(`MADQLDecimalSQLValue`, `MADQLDecimalAdd/Sub/Mul/Div/Neg/CompareFunc`,
`MADQLDecimalAbs/Floor/Ceiling/RoundFunc`, decimal SUM/MIN/MAX/AVG aggregate
state), integer UDFs (`MADQLIntegerSQLValue`, `MADQLIntegerBinaryFunction`,
`MADQLIntegerNegFunc`, `MADQLIntRemFunc`, `MADQLIntAbsFunc`,
`MADQLIntRoundFunc`), dynamic numeric wrappers, `MADQLLikeFunc`,
`MADQLNullIfFunc`, `MADQLCastFunc`, ASCII text functions (`MADQLASCIIUpperFunc`,
`MADQLASCIILowerFunc`, `MADQLTrimFunc`, `MADQLLengthFunc`,
`MADQLSubstringFunc`). No compiled expression object exists: the compile methods
produce SQL text during planning/execution, and `MADQLBinderType` is declared
privately in `MADQLBinding.m`, not in the header.

### 2.2 Expression coverage and semantics (confirmed by source)

- **Scalar functions** (`MADQLScalarFunctionKind`): `ABS`, `CEILING`, `FLOOR`,
  `ROUND`, `NULLIF`, `UPPER`, `LOWER`, `TRIM`, `LENGTH`, `SUBSTRING`. No
  general/arbitrary function call syntax (spec says `E_SYNTAX`). Text functions
  are deliberately narrow: `UPPER`/`LOWER` fold ASCII A–Z only, `TRIM` removes
  U+0020 only, and `LENGTH`/`SUBSTRING` count Unicode scalar values with
  one-based positions (spec and Stage 3D tests).
- **Operators**: unary `+`/`-`; binary `+ - * / %`; comparisons `= != < <= > >=`;
  `AND`/`OR`/`NOT`; `IS [NOT] NULL`; `[NOT] IN` list; `[NOT] BETWEEN`;
  `[NOT] LIKE`; `COALESCE`; searched `CASE WHEN ... THEN ... ELSE ... END`;
  `CAST`; aggregates `COUNT(*)/COUNT([DISTINCT] expr)/SUM/AVG/MIN/MAX`.
- **Arithmetic/type lowering:** source pushdown covers references, parameters,
  literals, unary, binary, comparisons, logical, NOT, IS NULL, IN, BETWEEN, LIKE,
  aggregates, COALESCE and CASE; scalar functions and CAST deliberately return
  `E_UNSUPPORTED` (`local_evaluation_required`) in `compileSourceExpression:`.
  Local lowering dispatches on inferred result kind: `mad_int_add/sub/mul/neg`
  for integers, `mad_decimal_*` for exact decimals, SQL operators/`mad_*_dynamic`
  for unknown/general cases; text functions map to `mad_upper_ascii`,
  `mad_lower_ascii`, `mad_trim_space`, `mad_length_scalars`,
  `mad_substring_scalars`; NULLIF to `mad_nullif_value`; CAST to
  `mad_cast_value`.
- **Decimal/type handling:** integers are signed 64-bit with overflow checks;
  decimals are exact decimal strings at declared scale (`DECIMAL(38,s)` maximum),
  computed through `NSDecimalNumber` in UDFs (`MADQLDecimalParseString`,
  `MADQLDecimalFormatNumber`, `MADQLDecimalCompute`, `MADQLDecimalOperate`,
  `MADQLCastFormatDecimalAtScale`, `MADQLFloorCeilingFixed`,
  `MADQLRoundDecimalFixed`). Add/sub use max scale, multiply adds scales, divide
  and AVG use scale 6 with half-away-from-zero rounding; binder’s inferred
  result scale for divide/AVG is `MAX(6, inputScale)` and result normalization
  pads to the declared column scale (`MADQueryStringAtScale`). `%` is
  integer-only; `ROUND` preserves operand scale and rounds ties away from zero.
  Exact decimal comparison uses a custom `mad_decimal` collation; binary values
  are refused for casts/comparisons where unsupported.
- **NULL and error semantics:** NULL propagation follows SQL three-valued logic
  in generated SQL; decimal/integer/text UDFs explicitly return SQL NULL for
  NULL inputs (e.g. `MADQLDecimalBinaryFunction`, `MADQLIntegerBinaryFunction`,
  `MADQLLikeFunc`); aggregates ignore NULLs, `COUNT(*)` yields 0 on empty, other
  aggregates yield NULL on empty/all-NULL (tests). Arithmetic overflow/divide by
  zero, non-representable decimals or floats in exact paths, lossy casts and
  invalid temporals return `sqlite3_result_error` from UDFs and surface as
  `E_UNREPRESENTABLE`/`MADQLErrorDomain` with diagnostic details. Binder errors
  (wrong operand kinds, arity, invalid precision/scale) fail before execution.
- **Field binding/name resolution:** `MADQLBinder` resolves aliases, input paths,
  output keys and derived/`WITH` scopes, writes `referenceBindingKind`,
  `boundInputAlias`, `boundFieldName`, `boundOutputKey`, `boundOwnerNodeID` onto
  expression/reference nodes. Formula references use a separate textual
  resolution in `MADQLDocumentAuthoring.m` (`MADQLApplyParseFormula`,
  `MADQLApplyOutputForFormulaName`) against the owning node’s outputs plus
  upstream outputs and layout scope; they are not stored as bound field IDs.

### 2.3 Report formula infrastructure

| Concern | Source and symbol | State |
|---|---|---|
| Persisted entity | `MAD/Source/rptq/autogen/RptqDocumentElementFormula.h/.m`; `MAD/Source/rptq/RptqDocumentElementFormula+Extras.h/.m`; `MAD/Source/rptq/store/MADStoreSchema.m` (`RptqDocumentElementFormula` subentity) | **Active persistence.** Attributes `functionScope`, `functionType`, `inputType`, `name`, `resultType`, `source` (all optional, `int16_t` for the four numeric fields) and to-one `includedInAggregateObject` to `RptqDocumentElementAggregate.aggregateFunction`. No typed enum declarations or semantic readers exist for the four formula numeric fields; only debug logging and store schema reference them. |
| Type discriminator/factory | `MADDocumentObjectType.h` (`MADPrintPageElementTypeFormula = 4`); `RptqDocumentElement+Extras.m` (`documentObjectType` mapping `Formula`); `RptqDocumentElementFactory` (empty protocol); `RptqDocumentElementFormula+Extras.m +addDocumentObject:toDocument:` | **Active factory** inserts a formula into detail row 0 with `source` and `type = 4`; `designerRepresentationText` returns `source`. `RptqDocumentElementFormula+Extras` is a category declared through the empty factory protocol, so runtime dispatch/category behavior matters. |
| Reference construction | `MADDocumentObjectDataReference.m +newDocumentObjectDataReference:...` | No formula case; falls through to base `MADDocumentObjectDataReference` (default/whitespace branch), retaining item/page/row context. |
| Drawing element | `MADPrintPageElement+Constructor.m +newDocumentObject:` | **Disabled:** the `MADPrintPageElementTypeFormula` case is commented out; unknown/unsupported types return nil (`MADPrintPageElementTests testFactoryReturnsNilForUnsupportedTypes`). The page walk still creates a line representation with kind `Formula` and nil text. |
| Aggregate relation | `MADAggregateFunctionInputType.h` (`Field`, `Formula`); `RptqDocumentElementAggregate+Extras.m -updateAggregateFunctionWithFunctionType:...`; `RptqDocument+Extras.m` loads `aggregateFunction` | **Legacy link only.** An aggregate can reference a formula as its input; no renderer consumes `aggregateFunction` (aggregate element reads `aggregateField` only, so a formula-input aggregate produces `MADReportRenderErrorAggregateDefinitionInvalid`). Existing confirmed legacy bug in `BUGS.md` covers that helper’s wrong entity lookup for field inputs; the iOS designer also calls it on create/edit (noted in that entry and `BUG-011`). |
| Layout/CLI | `CLI/Source/Authoring/MADCLILayoutInterchange.m` (`formula` kind emitted with only `formula.name`/`formula.source`; `checkModel:` supported set excludes `formula`/`chart`/`label-link`, so `layout check`/`apply` report `unsupported-element` for any model containing them; `kindCapabilities` advertises formula render/preview false); `CLI/Source/Commands/MADCLISourceMigration.m` (token-aware rewrite for `sources apply`); `MADQLDocumentAuthoring.m` (token-aware rewrite for `madql apply`) | **Emit/preserve only.** Formula definitions stay in the document and emit; layout JSON cannot round-trip them through check/apply. Two independent formula tokenizers/resolvers exist; `sources apply` lacks brace/dollar-brace tokens (`DEBT-006`, `BUG-010`). |
| Export/designers | `MADReportExporterJSONReport.m` emits line kind token from `MADPrintPageElementTypeFormula`; `MADReportExporterHTML.m`/`HTMLFlow.m`/`PDFCairo.m` iterate the same line walk; iOS `MADDesignerElementView` and Mac `MADMacDesignerCanvasView -displayTitleForElement:`/`-drawRect:` use `designerRepresentationText` (source text); WPF has no formula-specific handling found; no Formula palette item on Mac/iOS/WPF was found | **Preserved display only.** No evaluated text is produced; render outputs show an empty `Formula` line. |
| Legacy Scrimpter references | MAD tree at inspected revision has no Scrimpter sources or build references (extracted to separate repo); historical analysis only in `docs/project/design/MAD_SCRIPTING.md`. Dormant iOS `MADViewTagFieldOrFormulaSelector` / "Formula Selector" branch remains in `MADDesignerElementPickerViewController.m`; WPF `LayoutModel.cs` keeps `Formula = 4`; no `MADDocumentObjectDataReferenceFormula` or `MADPrintPageElementFormula` class exists | Do not assume selectors/metadata are dead: categories/protocol reflection (`RptqDocumentElementFactory`, `designerRepresentationText`), store generics, schema/loader dispatch and dormant picker/WPF enums preserve formula rows or hooks. |

### 2.4 Designer UI for aggregate input types (iOS, macOS, Windows)

**Shared model and renderer.** `MTAggregateFunctionInputType` has `Field` and
`Formula`; `RptqDocumentElementAggregate` persists both `aggregateField`
(`RptqQueryField`) and `aggregateFunction` (`RptqDocumentElementFormula`).
`RptqDocument+Extras.m` can create either input when given a definition
dictionary with `MTDocumentObjectDefinationAggregateFunctionInputType`; this is
the only computation-side support. The renderer
(`MADPrintPageElementAggregate` / `MADDocumentObjectDataReferenceAggregate
-fieldKeyWithError:`) requires `aggregateField`; a formula-only aggregate yields
`MADReportRenderErrorAggregateDefinitionInvalid` at render time.

| Surface | Creation/editing UI | Formula-input display and behavior | Duplication/preservation and tests |
|---|---|---|---|
| **iOS (`MADDesigner`)** | Element picker offers aggregate; aggregate scene (`MTDocumentObjectNewAggregateViewController`, storyboard tag 2017) has only Function, Input (`MADSegueAggregateFunctionField` → `MADQueryChooseFieldController`) and Group By cells. Input cell shows `Field: …` once a field is chosen (otherwise the storyboard default `Not Selected`); no input-type selector or formula list exists. `MADDesignerElementPickerViewController` contains dormant `MADViewTagFieldOrFormulaSelector` ("Formula Selector") code, but it is a `UICollectionViewController`, its `tableView:` delegate methods are not declared protocols, no storyboard scene uses tag 2029, `aggregateViewController` is never assigned, and `prepareForSegue:` only forwards `document`. | `-setAggregateObjectToEdit:` reads only `aggregateField.identifier`; a formula-linked aggregate (`aggregateField == nil`) opens with `fieldObjectID == 0`. The edit path sets `aggregateDelegate = designer`; `viewWillAppear:` → `-updateDisplay` sends `didUpdateggregateFunctionWithType:inputType:MTAggregateFunctionInputTypeField inputObject:0` before user action. The designer's `didUpdate...` ignores the `inputType` argument (`__unused`) and calls `updateAggregateFunctionWithFunctionType:... inputType:Field aggregateObjectID:0`; the helper sets both relationships `nil`, calls `[storeContext save:]`, and the delegate calls `[document updateChangeCount:UIDocumentChangeDone]`. The edit popover uses Done (`actionCancel:`), and the right button is disabled because `fieldObjectID == 0`. `-saveAggregateLabel:` hardcodes Field for creation and edit. | **Data-loss path on open/edit** (`BUG-011`). `insertDocumentObjectNewAggregateFunctionWithType:inputType:...` would pass `inputType` to the shared factory, but all UI callers pass Field. No iOS designer test covers formula aggregate input. |
| **macOS (`Mac/Source`)** | Inspector shows Function, Scope and Field popups (plus generic text for labels/barcodes); no input-type control or formula picker. Field popup contains "(Unbound)" (tag 0) and every query field (`-rebuildQueryFieldAndScopePopups`). Aggregate insertion via menu, context menu and canvas drop calls `-addAggregateWithFunction:queryField:...`, defaulting to SUM and selected/first field. | No Mac UI code reads `aggregateFunction`; the only references assign `nil` (`-queryFieldChanged:`, `-addAggregateWithFunction:...`). A formula-linked aggregate selects "(Unbound)" with no formula indication; `-displayTitleForElement:` falls through to `RptqDocumentElementAggregate+Extras -designerRepresentationText`, which formats the nil `aggregateField` into a `Sum((null))`-style title. Choosing a field sets `aggregateField = chosen; aggregateFunction = nil`; selecting "(Unbound)" clears both. | `-cloneElement:intoSection:atPoint:` for an aggregate calls `addAggregateWithFunction:srcAgg.functionType queryField:srcAgg.aggregateField`; for a formula-linked source `aggregateField` is nil, so the fallback binds the duplicate to the first query field and `aggregateFunction` stays nil (`BUG-012`). No Mac UI test covers formula aggregate input. |
| **Windows (WPF) / `mad serve`** | `CLI/Source/MADCLIServe.m` exposes `layout-model`, `add-element`, `set-element-content`, `duplicate-elements`. Aggregate snapshot serializes only `function`, `scope`, `group`, `field` (aggregateField ID) and leaves `column` empty; `aggregateFunction` is never referenced by serve. `add-element aggregate` binds the first query field and never sets `aggregateFunction`. `set-element-content` sets `aggregateField` when `field` is supplied, has no input-type/formula member, and never clears an existing `aggregateFunction`. WPF `LayoutElement` has no input-type/formula member; `DesignerViewModel.ElementContent` has only Text/Field/Function/Scope/Group plus barcode/image; `DesignerView.xaml` has no aggregate function/scope/group/field controls (only generic Text box, ignored by serve for aggregates). `DesignerCanvas.AggregateDisplay` uses `element.Column`, which is empty for aggregates in the serve snapshot, so all aggregates display e.g. `SUM(...)`. | Formula-linked aggregate appears as `field: 0`, empty column, no formula data; canvas shows `SUM(...)` (indistinguishable from any field aggregate). A `set-element-content` field update on a formula aggregate leaves stale `aggregateFunction` alongside the new `aggregateField`. | `MADCLIServeDuplicateElement` copies function/scope/group/`aggregateField` but not `aggregateFunction`; WPF Duplicate calls serve duplicate, and delete-undo `RestoreElementsAsync` adds a default first-field aggregate and sends `ElementContent` with `Field` null when `el.Field == 0`, restoring a formula aggregate as first-field (`BUG-013`). WPF tests (`SmokeTests`, `LayoutModelTests`) call `SetElementContentAsync` directly with Field/Function/Scope or check IDs/counts; no test drives aggregate inspector controls or formula aggregates (`DEBT-008`). `ElementType.Formula = 4` exists in `LayoutModel.cs` but has no formula content handling in WPF. |

### 2.5 Tight loop of the core program (per-row source materialization and refresh)

- **Driver row loop calls `-[MADDatabase readRow:]` once per source row:** SQLite
  `MADSqlite3/Source/MADDatabaseSqlite3.m` (`-executeQuery...` row loop calls
  `[self readRow:rowCounter]` right before reading cells), MySQL
  `MADMySQL/Source/MADDatabaseMySQL.m:556`, PostgreSQL
  `MADPostgres/Source/MADDatabasePostgres.m:355`, SQL Server
  `MADTdsClient/Source/MADDatabaseSQLServer.m:1838`.
- **`-readRow:` posts a synchronous notification and allocates per row.**
  `MADAPI/Source/MADDatabase.m -readRow:` forwards to
  `MADNotificationDidReadRows -database:readRow:` (`MADNotificationDidReadRows.m:59-73`).
  Each call allocates a fresh `NSDate`, `NSNumber`, single-entry `NSDictionary`
  and `NSNotification`, then synchronously calls
  `[[NSNotificationCenter defaultCenter] postNotification:]`. The 60 Hz throttle
  guard (`if (fabs(self.lastUpdate.timeIntervalSinceNow) > 1.0/60.0)`) is
  commented out, and there is no observer check, so CLI/headless refreshes with
  zero observers still pay it for every row. Recorded as `DEBT-009`.
- **SQLite row materialization (`MADDatabaseSqlite3.m`, row loop around
  `-executeQuery...`):** per row it opens `@autoreleasepool`, checks
  `[self queryCancellationRequested]`, calls `[self readRow:rowCounter]`,
  allocates an `NSMutableArray` (or `NSMutableDictionary` fallback) for the row,
  converts each cell with `+databaseResultValue:columnNumber:` (new `NSNumber`
  for every integer/float cell; text/blob allocation through helpers), and calls
  `dataTable addRow:error:`. The `useRowArray` fast path avoids the per-row
  dictionary only when the destination is `MADDataTableFast` and its column
  order/keys match `fieldKeys`.
- **`MADDataTableFast -addRow:error:` still dispatches once per row.**
  `MADSqlite3/Source/MADDataTableFast.m` wraps every insert in
  `dispatch_sync(self.queueBulkAdd, insert)` (`~914-940`) even while a
  `beginBulkInsert`/`endBulkInsert` pair is open; the comment says the queue
  serializes against `-endBulkInsert`'s barrier, which finalizes the cached
  insert statement. Inside `-insertRow:`, the bulk path prepares the statement
  once, binds cells through the `MADDataTableFastBindCanonicalValue` fast path
  (non-canonical/decimal/date cases allocate a `MADDatabaseDataBinding` per cell
  and use `-bindStatement:withBindings:`), then calls `sqlite3_step`,
  `sqlite3_clear_bindings` and `sqlite3_reset` per row. The non-bulk branch
  allocates `MADQueryCacheAddRow` per row. Recorded as `DEBT-010`.
- **Row enumeration and validation:** `MADDataTableObjectEnumerator -currentObject`
  allocates an `NSMutableDictionary` per row and wraps every column in its own
  `@autoreleasepool` while calling `+databaseResultValue:columnNumber:dataType:`;
  `MADDataTableSingleColumnEnumerator` converts one value per row. On refresh,
  `MADOperationRefresh` calls `MADRefreshTableHasNonFiniteValue`, which for
  `MADDataTableFast` invokes `containsNonFiniteNumericValueWithDetail:` — one
  full sequential `SELECT` over numeric/decimal columns per staged table before
  publication (also for composed source/composed tables); the generic fallback
  walks rows/columns sequentially rather than per-cell `objectAtRow:column:`.
- **Formatter loop:** `MADReportFormatter -formatDocumentAddDetail` allocates a
  group-key array per row via `-newObjectArrayKeyValuesForResultRow:` and grows
  `pageIndexesTemporary` with `arrayByAddingObject:` (copies the accumulating
  per-page array each row); its `@autoreleasepool` remains intentional for large
  reports. No benchmark was run for this review; these are source-confirmed
  call/allocation paths.

### 2.6 Print page renderer

- **Shape:** `MAD/Source/MADPrintPageRenderer.m` is the Apple print/PDF page
  renderer; it owns a `MADReportPageBuilder` created with `self` as styler and
  `weak` datasource. `-drawPageAtIndex:inRect:withTransparentBackground:error:`
  checks the Core Graphics context, fills the white canvas unless transparent,
  then calls `-buildPageAtIndex:context:inPageRect:error:`. With a non-NULL
  context the builder's `draw:` block calls `[element drawInRect:frame]` while
  the page's read transaction is open; with NULL it returns structure only.
- **Style/representation lifetime:** `-fontAttributes:` caches
  `MADElementStylizedText` per `item.identifier` in `fontDescriptors` for the
  renderer's lifetime (no invalidation within an instance). `-buildPageAtIndex:
  context:...` resets `textRepresentation` and stores only the current page
  (the existing `BUGS.md` Quirk “The renderer's page representation keeps only
  the last page it built”).
- **Error path:** the void `-drawPageAtIndex:inRect:withTransparentBackground:`
  logs the error and returns; the `UIPrintPageRenderer` override
  `-drawPageAtIndex:(NSInteger)index inRect:` converts `labs(index)` and calls
  the void path with `transparentBackground:NO`. `MADDesigner/Source/
  MADViewerController+PrintingAndExport.m -showPrintDialog` sets the renderer on
  `UIPrintInteractionController` and its completion handler marks `error`
  `__unused`, only restoring controls. UIKit printing therefore cannot surface
  a page-build/render failure to the user. Recorded as `BUG-014`. The Apple PDF
  exporter (`MADReportExporterPDF.m`) uses the BOOL error overload and checks
  cooperative cancellation before/after the page loop and before atomic
  replacement (verified in the merged tree); `MADImageThumbnail` and iOS print
  create fresh renderers.
- **Two presentation paths:** Apple print/PDF draws elements inside the builder
  draw block through `MADPrintPageElement -drawInRect:` (platform font/text and
  image drawing); headless `MADReportExporterPDFCairo` builds with `draw: NULL`
  and draws `MADReportLineRepresentation` text/style/images with Cairo; HTML and
  HTMLFlow consume the line style/text; JSONReport emits kind/frame/text/image.
  Conditional appearance and formula display must cover both the element draw
  path and the line-representation path. Every page build/export re-resolves
  elements and aggregates (`DEBT-007`); there is no rendered-page cache.

---

## 3. Expression machinery reuse matrix

“Obstacle” is what currently prevents direct reuse in report-time expression
evaluation.

| Component | Reusable for report-time? | Obstacles / required work |
|---|---|---|
| Tokenizer/AST/canonical printer (`MADQLStatement.*`) | **Partly, after factoring an expression entry** | Parser entry is statement-oriented; expressions are parsed in query grammar. Formula text has legacy SQL-like token conventions and is not committed to MADQL syntax. No standalone parse-expression API or display of formula source compatibility policy. AST node kinds, spans and canonical printing can serve as a basis if the expression grammar is chosen/shared. |
| Binder/type checker (`MADQLBinding.*`) | **Partly, as semantic rules; not directly callable per row** | `bindExpression:` is private to the query binder and relies on `MADQLBoundNode`, input scopes, catalog columns and reference annotations. Report expressions need bindings to result column keys/stable field IDs plus group/page/previous-row/total symbols that do not exist in MADQL scopes. Type/scale/nullability rules are reusable as a design/reference; extracting them requires a context-free typed-expression module. |
| Expression evaluation / UDF semantics (`MADQLExecutor.m`) | **No direct reuse; semantics must be extracted** | Evaluation is SQL generation plus SQLite UDFs bound to `sqlite3_value`/`sqlite3_context`. Pure helpers (`MADQLDecimalOperate`, `MADQLDecimalParseString/FormatNumber`, `MADQLRoundDecimalFixed`, `MADQLFloorCeilingFixed`, cast parsing) are file-static and interleaved with SQLite calls. There is no `evaluate(expression, typed values)` API, no function registry exported, and aggregate semantics are SQL GROUP BY semantics rather than report band state. Reuse requires extracting decimal/int/text/cast operations into a non-SQLite typed module and adding a standalone evaluator or SQLite-hosted strategy. |
| Result/type model (`MADQueryResult.h`, `MADQueryValueKind`, `MADDateTime`/`MADDataType`, `MADQueryStringAtScale`, `NSDecimalNumber`) | **Yes as the value model reference** | Report cache rows use Foundation values (`NSNull`, `NSNumber`, `NSString`, `NSData`) with declared schema type/scale on `RptqQueryField`/`RptqDatabaseSchemaField`; MADQL encodes exact decimals as scale-padded strings in result rows. A bridge must define one report-time value representation and conversion rules (NULL vs empty, scale, dates, booleans). |
| Parameters and literal/type rules | **Partly** | Runtime parameter validation is MADQL-specific (`MADQLResolveParameterValues`) and query-bound; report-time expressions might need document/global parameters, page/row context or settings, not yet modeled for formulas. |
| Formula tokenizers/rewriters (`MADQLDocumentAuthoring.m`, `MADCLISourceMigration.m`) | **Token span/quote handling useful; implementations duplicated** | Two separate lexers/resolvers accept a SQL-like keyword allow/reject list without parsing operators or building an AST; rename rewrites must preserve literals/comments and can refuse unrepresentable names. They provide no evaluation. Consolidating into one formula frontend is unowned (`DEBT-006`). |
| Aggregate machinery (`MADPrintPageElementAggregate`, `MADDocumentRenderDataSource dataForRows:...`, `MADParameters+QueryCacheAggregate`) | **Yes as an optional scope-based evaluator, with bounded reuse** | Only field-key aggregates exist (not formula expressions); distinct typed results are evaluated once per pinned render snapshot and reused across placements/redraws within a 256-entry LRU, while a fresh first evaluation still runs a SQLite aggregate query or in-memory FIRST/LAST group read. Scope enums are page/section/report only; no running state or previous-row context. Aggregates are computed during page build, not during the layout pass. |
| Error/diagnostic model (`MADQLErrorDomain`, `MADQLDiagnostic`) | **Pattern reusable; separate surface** | Render failures use `MADReportRenderErrorDomain` with element/page/field/operation keys; mapping formula compile/runtime errors into render failures and error policy (whole page vs cell) must be defined. |

**What is independent of SQL generation, SQLite, planning and document
persistence today:** the candidate-2 tokenizer/parser/AST/canonical printer
(`MADQLStatement.*`), structural `MADQLChecker`/catalog-free check portions and
`MADQueryResult`/`MADQueryStringAtScale`. The binder is independent of SQLite
but depends on query catalog/scoping concepts; `MADQLExecutor` contains the
typed arithmetic semantics but not as separable code. Nothing in MADQL evaluates
an expression without SQLite.

---

## 4. Report evaluation timing and lifecycle matrix

Confirmed execution shape:

1. `MADReportPageBuilder +prepareDocumentForRender:error:` pins one result
   generation, sorts the result table by query sort descriptors, discards
   formatter scratch, sets `didRefresh = YES`, assigns a fresh
   `overrideIdentifier` (`madpreview` or `madpreview-q<ID>`) and calls
   `[document format]`.
2. `MADReportFormatter -format:contentChanged:` pins the generation if not
   already pinned, loads or builds layout/index caches keyed by layout
   identifier, layout size and result generation identifier, then runs
   `-formatDocument`:
   - `-formatDocumentAddDetail` streams sorted rows, compares raw group-key
     values to the previous row, emits group header/footer section
     representations at boundaries, adds detail section row IDs to
     `pageIndexesTemporary`, and closes all groups after the last row.
   - It stores section layouts and row-ID lists in disk-backed
     `MADArrayCaching` (`reportLayout`, `reportIndexes`). **No element values
     are read or evaluated in this pass.**
3. Exporters (`JSONReport`, `HTML`, `HTMLFlow`, `PDFCairo`, `MADPrintPageRenderer`)
   loop requested pages and call `-[MADReportPageBuilder buildPageAtIndex:...]`.
   Each page build begins one datasource read transaction, walks that page’s
   section representations, resolves the owning document section (or node-scoped
   section), computes section bounds using `reportFormatter.numberOfPages` and
   `pageIndex`, then loops section rows/elements.
4. For each element placement, `buildPageAtIndex` creates a fresh
   `MADDocumentObjectDataReference` with `page = pageIndex` and
   `itemID = pageSection.detailRowId`, passes the operation image-resource store,
   constructs `MADPrintPageElement +newDocumentObject:`, checks
   `renderError`, optionally draws, and wraps the result in a
   `MADReportLineRepresentation` with `line.style` read from the stored static
   element attributes. The result table read transaction commits after the page.

| Value / context | Availability today | When calculated / retained / invalidated | Notes and obstacles |
|---|---|---|---|
| Current row | Available in page build: element reference holds `detailRowId`; datasource exposes `dataForRow:error:` (full row dictionary) and `dataForRow:column:error:` (selected column); `MADValueProvider` resolves through the latter | Read during element initializer in page build; only formatted text/bytes/style retained on line; recomputed on every page rebuild/export | Element reference has no section/group level or result-generation token; reads occur per placement inside page read transaction |
| Previous row | **Not exposed** | Formatter tracks `detailRowIdLast` and `lastComparsonValues` only inside layout pass; not in datasource/reference API | A participant formula needs new context or a precomputed previous-row channel; no existing element can access it |
| Group keys | Available in page build through datasource `groupLevelKeys:`/`groupKeys:groupNumber:error:`; group bands have `pageSection.groupLevel` and row ID | Group boundaries determined once in formatter layout pass by comparing current vs previous row key values (`NULL` first-class); page build re-reads keys on demand for aggregate/group-key elements | `buildSection:` does **not** pass `groupLevel`/section type into the element reference; consumer must know persisted `groupNumber` (as aggregate/group-key do) or add context |
| Group totals | Aggregate elements with `groupType = Section`; uses persisted `groupNumber` and `groupKeys` for its row ID | Calculated during page-build element initializer via `dataForRows:...groupBy:Section` (SQL aggregate over result table with group-key predicate), or for FIRST/LAST via `firstLastAggregateValueForField:...` → `dataForGroups`/`objectsForGroupKeys`; cached in the datasource LRU by generation, group number and typed ancestor keys (cleared on pin change) | One evaluation per distinct function/field/group in a pinned render; group header uses current row ID, footer uses last row ID of ended group; new export/render preparation or refresh clears the cache |
| Report totals | Aggregate elements with `groupType = Report` | Calculated on demand during page build (`MADParameters` passes `rowIDs = nil` for Report, so query spans pinned result); cached per field/function/report scope | Repeating a report aggregate in headers/footers/detail reuses one typed result while the pinned snapshot is resident; report/page/section FIRST/LAST use indexed layout row lookups |
| Page totals | Aggregate elements with `groupType = Page`; uses `rowIDsForPage:pageIndex` | Available because layout pass already assigned row IDs per page; SQL aggregate built from that page's row IDs at page-build time; cached by page index and row-ID membership | Page row list is part of layout index, independent of element values; page membership in the key avoids reuse across repagination without needing a new generation |
| Running totals | **Not implemented** | No scope enum, state, evaluator or datasource API; `MTAggregateGroupByType` has Unknown/Page/Report/Section only | Page builds can be requested in any order (`buildPageAtIndex:` is random-access), so running state would need an ordered pre-pass or page-order-independent computation and bounded storage |
| Current page number | Available to builder (`pageIndex`) and passed to reference as `pageIndex`; used in layout bounds/error context | Known during page build | No built-in page-number element/formula symbol; reference exposes it but no formatting consumer currently uses it |
| Final page count | Known after formatter layout pass as `reportFormatter.numberOfPages`; page builder uses it; reachable from a provider via `datasource.reportFormatter.numberOfPages` (Inference: protocol exposes `reportFormatter`, no existing element reads it for display) | Stable for the pinned/generation + layout-size cache key | Because layout completes before page building, a read-only page-count formula would not need a second pass; a formula/condition that changes geometry or visibility *would* invalidate the one-pass layout |
| System/document values | **None implemented** | Document model (`RptqDocument.h`) stores paper size, sections, queries, databases; no system/document value provider or element exists | Would need a new value-source contract; current reference has only item/datasource/page/detailRowId |
| Repeated rendering / cached exports | Every export/render preparation discards scratch and forces layout; page walk builds fresh elements | Generated PDF/HTML/JSON lines are not cached; within one pinned render datasource, aggregate results are cached in a bounded 256-entry LRU (formatting still happens per placement). Operation-scoped layout scratch and result-generation pinning protect invalidation/concurrent refresh | A second format export in a new process/render preparation re-evaluates its first requested values; concurrent renders of separate documents own separate datasource caches (no shared global cache). `MADReportExportSource` serves data exports (CSV/JSON data) without the layout/element walk, so formulas would not appear in data-only exports |
| Memory / cancellation | Page builder processes one page representation at a time; JSONReport wraps pages in `@autoreleasepool`; exporters check a cancellation singleton per page | Page representations hold resolved lines until released; layout/index cache is disk-backed (`MADArrayCaching`); aggregate queries can materialize group/page rows (FIRST/LAST `dataForGroups`), and the render-local aggregate LRU is bounded at 256 entries and cleared when the pinned result changes; failed/cancelled evaluations are not stored | Per-row caching across an entire report would be O(rows) unless bounded; formula evaluation itself has no per-page cancellation hook beyond exporter page checks. Section FIRST/LAST still materializes the whole group (`DEBT-013`); first exact-decimal SUM evaluation remains O(rows) (`DEBT-014`). |

**Stage 3E.3B.1 implementation update (branch `fix/3e3b1-aggregates`, pending review/merge):**
`MADDocumentRenderDataSource` now owns a render-local 256-entry LRU for aggregate
results, keyed by pinned result generation identifier, table/query node, raw field
key and resolved column type, function, scope, group number, normalized typed
ancestor group values/types, page index plus page row-ID membership for page scope,
and the complete sort signature for order-sensitive First/Last functions. Text group
values normalize through the LSASC folded UTF-8 bytes and numeric values through
canonical decimal strings; SQL NULL, empty text and absence remain distinct. A cache
hit returns the typed value and each placement formats independently; errors and
cancelled/failed evaluations are never stored. `pinResult:`/`clearImplicitPin` clear
the cache, so refresh, export pinning, repagination/format preparation and document
switch start cold; `deinit`/datasource release drops the cache with the snapshot.
First/Last goes through one optional typed datasource selector
(`firstLastAggregateValueForField:...`) that preserves the legacy in-memory
`dataForGroups:`/page/report traversal and the legacy per-placement fallback for
test doubles. Validation refuses unknown/unset functions and scopes, nonnumeric
SUM/AVG (integer-backed Enum remains accepted), and text MIN/MAX now uses the
report collation (`BUG-056`–`BUG-058`, `BUG-061`). The review pass adds ordered
group-column identity and exact floating round-trip key spellings (`BUG-059`,
`BUG-060`), protects report-scope entries within the 256-entry bound, isolates
diagnostic counters per operation/worker with compile-time removal, and cuts
per-row exact-decimal allocations while keeping exact validation and the
declared scale-six AVG rounding on GNUstep as well as Apple (`DEBT-014`,
`BUG-062`, `BUG-063`).
Measured evidence lives in the private Stage 3E.3B.1 package and the open register
entries (`DEBT-007`, `DEBT-013`, `DEBT-014`).

**Lifecycle observations relevant to Stage 3E.3 (confirmed unless marked):**
element values resolve only after layout, so page numbers/final page count are
available before resolution; any value that affects element size, visibility or
page breaks cannot be evaluated at page-build time without either evaluating
during layout or adding a pre-layout/second pass. Section `displayHeight` is
computed in `MADSectionLayout.m` from stored element `rect`/margin/padding/border
geometry only, and section `visibility` is a stored boolean read before the page
walk; no element text or value participates in layout. Aggregate scope
predicates are also fixed: section aggregates build predicates from group keys
(`MADQuery+Sqlite3.m -whereClauseWithParameters:` emits `IS NULL` for an
`NSNull` group key), page aggregates use `WHERE rowid = ...` from the page index,
and report aggregates have no group predicate. Formula evaluation that reuses
the existing aggregate path inherits per-placement SQL queries (`DEBT-007`). The
formatter/table is read-only during a render; no cell mutation of the result
cache occurs.

---

## 5. Existing formula storage and compatibility risks

### Persisted shape (confirmed)

- `RptqDocumentElement` base row holds identity, type, geometry, style/numeric
  format and section placement. Subentity `RptqDocumentElementFormula`
  (`MADStoreSchema.m`) adds optional `functionScope`, `functionType`,
  `inputType`, `name`, `resultType`, `source` and to-one relationship
  `includedInAggregateObject` to `RptqDocumentElementAggregate.aggregateFunction`
  (inverse relationship on the aggregate side). The four numeric formula
  metadata fields have `int16_t` storage but no enum definitions or readers in
  current source; their historical meanings cannot be recovered from this tree
  alone.
- Loading uses generic store subentity materialization plus
  `RptqStoreContext` import entities and `RptqDocument+Extras` object setup; the
  category factory inserts new formula rows and the designer reads
  `designerRepresentationText` (source). Scrimpter is absent from this tree.
- Formula source text is never parsed into an AST or evaluated during open,
  refresh, save, emit, layout or export. `madql apply` and `sources apply` scan
  and rewrite references on renames. `layout emit` writes only
  `{name, source}` for a formula element; `layout check`/`layout apply` reject
  any layout model containing a `formula`, `chart` or `label-link` kind as
  `unsupported-element` (`MADCLILayoutInterchange +checkModel:document:query:error:`
  supported set), so layout JSON cannot round-trip a document containing
  formulas even unchanged. (The design record describes formulas as emit-only
  and `layout apply` refusal; `docs/developers/cli.md` also says "emitted and
  checked", which should be read as emit plus validator refusal, not a
  round-trip.)

### Compatibility and migration risks

- **Text spelling and rewrite compatibility:** stored formulas may contain SQL-
  like expressions with single/double/backtick/bracket/brace/dollar-brace
  quoting, comments and case/spacing preserved verbatim. Two independent
  tokenizers apply differing keyword allow/reject sets and error codes; the
  `sources apply` tokenizer does not recognize brace or dollar-brace reference
  tokens at all (`BUG-010`: `${...}` lexes as identifier `$` plus Other tokens
  and fails resolution; `{...}` renames that need quoting fail). A new evaluator
  must either accept all preserved text or explicitly version/refuse migration
  without mutating stored source (`DESIGN-004`, `DEBT-006`).
- **Legacy metadata ambiguity:** `functionScope`, `functionType`, `inputType`,
  `resultType` are stored but semantically untyped/uninterpreted; legacy
  aggregate-input formulas are linked via `aggregateFunction` but aggregate
  rendering uses `aggregateField` only. An evaluator cannot rely on these fields
  without a defined migration interpretation.
- **Document format evolution:** any new persisted rule/binding/capability must
  follow the established revision/capability policy (revision 6 feature columns
  and independent archive capabilities validate old-reader refusal; ordinary
  documents stay readable). Adding formula evaluation metadata should not
  silently rewrite existing formula rows or break older readers.
- **Rendering semantics mismatch:** existing element formatters
  (`RptqDocumentElement+Extras.m -formattedString:dataType:forValue:decimals:`)
  convert `NSNull` to `""`, use locale/currency formatting and date formatters,
  and rely on source schema decimals; MADQL uses exact scale-normalized strings,
  three-valued NULL semantics and invariant conversions. Formula output display
  policy (rounding, locale, NULL, negative zero, non-finite) is unresolved in
  `DESIGN-004`.
- **Report grouping vs relational grouping:** classic report groups retain
  detail rows and organize bands; MADQL `GROUP BY` reduces rows. Formula
  semantics for group/page/report aggregates must use report band state, not
  silently reuse relational grouping.
- **Designer authoring/preservation asymmetry:** no iOS, macOS or Windows UI can
  create or inspect a formula-input aggregate; existing formula links are
  destroyed or retargeted by iOS edit-open, macOS Duplicate/field edit, and
  Windows/serve Duplicate/delete-undo, while serve's contract cannot represent
  the relationship (`BUG-011`, `BUG-012`, `BUG-013`, `DEBT-008`). Any Stage 3E.3
  design that assumes formula aggregate input is authorable or preserved across
  designers is contradicted by this source walk.
- **JSON/HTML line behavior:** unsupported elements currently produce a
  `MADReportLineRepresentation` whose backing object is nil: `-text` and
  `-imageData` return nil, so HTML emits an empty `<div data-kind="Formula">`,
  PDF draws nothing for the line, and JSON-report serializes kind/frame but
  omits text (pinned by `testElementBaselineSaveReopenAndUnsupportedPreservation`).
  Adding evaluated text changes rendered outputs and requires compatibility
  expectations.

---

## 6. Current implementation and execution flow

```mermaid
flowchart TD
    subgraph MADQL existing
      T[MADQLTokenizeStatement] --> P[MADQLParseStatement]
      P --> AST[MADQLStatement AST<br/>MADQLExpression nodes]
      AST --> B[MADQLBinder<br/>type/name/scope rules]
      B --> BOUND[MADQLBoundStatement<br/>pushable/local plan]
      BOUND --> EX[MADQLExecutor]
      EX -->|pushable| SRC[Provider source SQL]
      EX -->|local node| WS[Private SQLite workspace<br/>mad_decimal_* / mad_int_* / mad_cast_value /<br/>mad_like / mad_* text UDFs]
      SRC --> RES[MADQueryResult<br/>typed lazy rows]
      WS --> RES
    end

    subgraph Stored formula (no evaluator)
      DOC[.mad store<br/>RptqDocumentElementFormula<br/>source,name,4 int16 fields] --> LOAD[Store load / category factory]
      LOAD --> REWRITE[madql apply token rewrite<br/>MADQLDocumentAuthoring.m]
      LOAD --> REWRITE2[sources apply token rewrite<br/>MADCLISourceMigration.m]
      LOAD --> ELEM[newDocumentObjectDataReference<br/>base reference fallback]
      ELEM --> DRAW[newDocumentObject returns nil<br/>for Formula]
      DRAW --> LINE[MADReportLineRepresentation<br/>kind Formula, text nil]
    end
```

```mermaid
flowchart LR
    RESULT[Pinned result generation] --> PREP[MADReportPageBuilder<br/>prepareDocumentForRender:<br/>clear scratch, sort, didRefresh=YES]
    PREP --> FMT[MADReportFormatter formatDocument<br/>layout/index pass over rows]
    FMT -->|no element values; stored section geometry| IDX[Disk-backed reportLayout /<br/>reportIndexes + numberOfPages]
    FMT --> LOOP{Exporter page loop<br/>pageIndex 0..numberOfPages-1}
    IDX --> LOOP
    LOOP --> BUILD[buildPageAtIndex:<br/>one read transaction per page]
    BUILD --> SEC[Walk sections/rows/elements<br/>new data reference page,detailRowId]
    SEC --> RESOLVE[Element initializer resolves value]
    RESOLVE --> ROW[datasource row/column read]
    RESOLVE --> AGG[datasource dataForRows/scope<br/>SQL aggregate or FIRST/LAST group rows]
    RESOLVE --> PROVIDER[MADValueProvider labels:<br/>resolve -> format]
    ROW --> LINE2[MADReportLineRepresentation<br/>text/image + static style]
    AGG --> LINE2
    PROVIDER --> LINE2
    LINE2 --> FMT2[HTML / HTMLFlow / JSONReport / PDF / Print renderer]
    FMT2 --> NEXT[Next page / next export repeats resolution]
```

---

## 7. Material engineering findings

1. **MADQL expression semantics are not yet a library.** All exact decimal,
   checked integer, cast, LIKE and text-comparison behavior is implemented as
   file-static SQLite UDF helpers in `MADQLExecutor.m`; there is no standalone
   evaluator or exported scalar-value API. Any report-time evaluator reusing
   MADQL semantics must first extract or duplicate these rules. (Confirmed by
   source; supports `DESIGN-004`.)
2. **Formula rename logic is duplicated.** `madql apply` and `sources apply`
   maintain separate formula tokenizers, keyword sets, scope resolvers and
   replacement spellings with different error diagnostics; neither parses
   formula expressions. Recorded as `DEBT-006`. (Confirmed by source.)
3. **Model/display of formulas is inconsistent with their preserved-only state.**
   Store/designers preserve source text/metadata, but the render walk emits
   text-less `Formula` lines; no evaluator or drawing object exists; aggregate
   formula input is not consumed by rendering. This is existing behavior pinned
   by tests, not a new defect. (Confirmed.)
4. **Per-placement evaluation cost is the current architecture.** Every page
   build re-resolves each element; every export re-prepares layout and pages;
   aggregate elements issue SQL aggregate queries per placement. Recorded as
   `DEBT-007`. (Confirmed by source; no benchmark run in this assignment.)
5. **Legacy formula metadata cannot drive evaluation.** `functionScope`,
   `functionType`, `inputType`, `resultType` are stored `int16_t` values with no
   typed definitions, readers or migration mapping in current code; only
   logging/store schema names remain. (Confirmed by source; design decision in
   `DESIGN-004`.)
6. **Conditional appearance has no representation.** No condition/rule type,
   persisted field, capability or renderer contract exists; `MADElementAppearance`
   appears only in the conceptual Stage 3E.1 design diagram. Style resolution is
   static per element via `MADReportLineStyle` (font/size/traits/alignment only)
   while layout geometry is fixed before values resolve; stored colors are read
   by the Mac designer canvas/inspector, and border widths feed height/margin
   geometry, not the line-style seam. Recorded as `DESIGN-007`. (Confirmed by
   source.)
7. **Reuse boundary is limited to two label providers.** `MADValueProvider.h`
   defines resolution status/value/format with category conformance on static
   and dynamic label references; aggregates, group keys and barcodes bypass it.
   The reference context lacks group/previous-row/total APIs and passes only
   page index and detail row ID; `buildSection` does not pass section/group level
   to elements. The protocol's `-formattedStringForValue:` has no error
   out-parameter (only `resolveValueWithError:value:` can fail), returns a
   string rather than a typed value, and the shared text path maps both `Null`
   and `Absent` to empty text while `Failure` sets `renderError`; a formula
   provider needing formatting/conversion failures, typed results or display
   rules cannot express them without extending the contract. Resolution is
   synchronous and has no cancellation hook. (Confirmed by source.)
8. **MADQL numeric nuance (unresolved edge, not filed as a defect):** divide
   and AVG UDFs round results to 6 fractional places, while the binder declares
   output scale `MAX(6, inputScale)` and normalization pads to that scale. At
   input scale > 6 the declared scale can imply more precision than the computed
   value contains; no test in the inspected tree covers division/AVG at scale > 6.
   (Source-confirmed; runtime impact untested, hypothesis only.)
9. **Existing formula-adjacent test guarantee is narrow:** metadata fields are
   not round-tripped through save/reopen in any inspected test; store
   persistence of `source`/`name` is covered, and CLI tests compare raw store
   columns for `madql apply` metadata preservation, but formula numeric metadata
   and aggregate link semantics are not exercised end to end.
10. **`sources apply` formula rewriting rejects brace and dollar-brace
    references (BUG-010).** `MADCLISourceTokenKind` has no brace/dollar-brace
    kinds; `MADCLISourceTokenize` treats `{`/`}` as `Other` and `$` as an
    identifier start, so `${Field}` resolves `$` as an unresolved field and
    fails `dangling-reference`, while `{Field}` only works accidentally for a
    bare replacement and fails when quoting is required. Every nonempty formula
    passes through `rewriteSource:` in the migration loop. `madql apply` handles
    all documented token forms with escaping. (Confirmed by source-level
    reproducer; no runtime execution.)
11. **iOS aggregate editor destroys formula-linked input when opened
    (BUG-011).** The editor has no formula/input-type UI and models only a
    `fieldObjectID`. For a formula-linked aggregate `setAggregateObjectToEdit:`
    leaves it 0; `viewWillAppear:` calls `updateDisplay`, which invokes the
    designer delegate with Field/0; the delegate ignores `inputType`, the
    helper clears both `aggregateField` and `aggregateFunction` and saves the
    store context, and the delegate marks the document changed before any user
    action. The "Formula Selector" code is unreachable leftover. (Confirmed by
    source-level reproducer.)
12. **macOS designer cannot represent formula aggregate input and Duplicate
    retargets it (BUG-012).** No Mac UI reads `aggregateFunction`; a
    formula-linked aggregate shows "(Unbound)" and a `Sum((null))`-style title.
    Choosing a field clears `aggregateFunction`; `cloneElement:` duplicates via
    `addAggregateWithFunction:queryField:` with nil `aggregateField` for a
    formula source, so the duplicate is bound to the first query field.
    (Confirmed by source-level reproducer.)
13. **Serve/WPF omit formula aggregate input; WPF aggregate inspector is
    incomplete (BUG-013, DEBT-008).** `mad serve` never serializes
    `aggregateFunction`, leaves aggregate `column` empty, duplicates without
    copying `aggregateFunction`, and `set-element-content` can leave both
    relationships set. WPF has no input-type/formula fields, no aggregate
    function/scope/group/field inspector bindings, displays every aggregate as
    `SUM(...)`, and restores delete-undo aggregates as first-field aggregates.
    Smoke tests configure aggregates through `SetElementContentAsync` rather
    than UI controls. (Confirmed by source-level reproducer.)
14. **Existing legacy helper defect also runs from iOS field aggregate
    authoring.** The BUGS.md entry for
    `RptqDocumentElementAggregate -updateAggregateFunctionWithFunctionType:…`
    records the wrong-entity lookup; the iOS designer calls that helper on
    `viewWillAppear` (edit) and save (create/edit), so the same corruption
    affects iOS field-input aggregates as well as direct callers. (Confirmed by
    source walk; existing register entry updated with the iOS path.)

15. **Per-row synchronous notification and allocations sit in every driver's hot
    loop (DEBT-009).** Every source row calls `-[MADDatabase readRow:]`, which
    posts an allocated `NSNotification` synchronously with no throttle and no
    observer check; headless/CLI refreshes pay it per row. (Confirmed by source.)
16. **Bulk row ingestion still pays a per-row `dispatch_sync` and per-row cell
    materialization allocations (DEBT-010).** `MADDataTableFast -addRow:error:`
    dispatches to its serial queue for every row even inside a bulk insert; the
    SQLite row loop allocates row arrays/dictionaries and one object per numeric
    cell; row enumerators allocate dictionaries/per-column pools. (Confirmed by
    source; no benchmark run.)
17. **Apple print path swallows render errors (BUG-014) and Apple/Cairo drawing
    consume different presentation seams.** `MADPrintPageRenderer`'s UIKit
    override and `-showPrintDialog` completion ignore errors; conditional
    appearance/formula rendering must cover both `-drawInRect:` drawing and
    `MADReportLineRepresentation` Cairo/HTML/JSON paths. (Confirmed by source.)

---

## 8. Existing tests and specific coverage gaps

### Existing coverage

- **`MAD/MADTests/MADQLTests.m`** (Apple XCTest; `Linux/Tests/MADQLTests.m` and
  `Windows/Engine/Tests/MADQLTests.m` are headless ports with 34 registered
  tests in the same named suites): parser/token/span/canonical tests; binder
  scoping/dependency/alias/output identity/parameter/catalog/plan tests;
  executor single-source filters/ordering/NULL placement/nested composition/
  shared-node-once/trace/boundaries/paging/typed parameters/large streaming/
  empty-vs-NULL/group-by exact sums/decimal formatting/redaction/UTF-8
  parameter/disk-backed rows/workspace budgets/cleanup/cancellation/timeout;
  `testStage3D*` suites cover set operations, exact scalar functions, `CAST`,
  `ROUND` half-away behavior, Unicode scalar `LENGTH`/`SUBSTRING`, `NULLIF`,
  `COALESCE`/`CASE` short-circuit, integer overflow/divide-by-zero/lossy-cast
  refusals, NULL/empty distinctness, mixed-scale set conversion, exact decimal
  AVG rounding and empty/all-NULL aggregates. No formula test here.
- **`MAD/MADTests/RptqDocumentElementFormulaTests.m`** (ported to Linux/Windows
  with MADTest harness): factory inserts source/type at front of detail row;
  in-memory attribute set/get for name/source/four numeric fields; aggregate ↔
  formula bidirectional relationship; `designerRepresentationText` source; log
  methods use name.
- **`MAD/MADTests/MADReportExporterTests.m`
  `testElementBaselineSaveReopenAndUnsupportedPreservation`**: formula
  source/name survive save/reopen; base reference is created; drawing factory
  returns nil; JSON-report emits `kind: Formula` line with nil text while
  ordinary rows are preserved. `MADPrintPageElementTests
  testFactoryReturnsNilForUnsupportedTypes` pins nil for formula.
- **`MAD/MADTests/MADQLDocumentPersistenceTests.m`** (ported copies): canonical
  structure/digest validation, compatible apply/refusals, revision markers,
  capabilities/old-reader refusal, parameter publication/refresh, extended
  language documents; no formula evaluator coverage.
- **`CLI/Tests/run-madql-apply-formula-tests.py`**: real CLI workflow with
  injected formula elements; simultaneous rename rewrite across root/child
  scopes, chains, repeated/qualified/quoted/escaped references, literal/comment
  preservation, stable field IDs/formula IDs, metadata equality on raw store
  columns, layout frame/style preservation, emit/reapply idempotence, removed
  referenced field refusals, lookalike non-references preserved, unsafe syntax/
  unresolved/qualifier/nested/bare-rename refusal with element ID and unchanged
  input; independent Python arithmetic oracle over query results (explicitly
  not formula evaluation).
- **`CLI/Tests/run-authoring-tests.sh`**: `sources apply` formula migration
  rewrites `s.amount` references from typed fields, preserves no-op/lookalike
  formulas, layout emit source/name, refresh and cached HTML export; also checks
  unsupported `formula`/`chart`/`label-link` layout creation refusal.
- **Windows designer tests (`Windows/App/Mad.Designer.Windows.Tests/`)**:
  `SmokeTests.NewDocument_FromSqlite_AppliesSqlDesignsRefreshesAndExports`
  configures an aggregate through `DesignerViewModel.SetElementContentAsync`
  with Field/Function/Scope; `LayoutModelTests` checks aggregate add/remove/ID
  uniqueness; `DesignerAcceptanceTests` exercises `AddAggregateCommand`.
  No test sets aggregate content through `DesignerView.xaml` controls (none
  exist), no test covers formula-input aggregates, and no test asserts the
  canvas aggregate label shows a field.

### Specific gaps

- No test evaluates a formula element at render time (none exists); no coverage
  for formula arithmetic, binding, error behavior or output formatting.
- No test for formula numeric metadata or aggregate-formula relationship across
  save/reopen on the portable store (Apple test claims round-trip but only
  setter/getter in an inserted object without save/reload; exporter test checks
  only source/name).
- No test for formula dependency tracking as persisted state (none exists;
  renames infer references at apply time).
- No coverage for conditional appearance, previous-row access, running totals,
  page numbers/final page count, system/document values, value-dependent
  visibility/geometry, or repeated/concurrent exports with formula-like
  evaluation.
- No `sources apply` coverage for brace or dollar-brace formula references or
  escaped braces (`run-authoring-tests.sh` uses only bare `s.amount`); the same
  token forms are covered only by the `madql apply` suite (`BUG-010`).
- No designer UI tests for aggregate input types on iOS, macOS or Windows:
  no iOS test opens/edits a formula-linked aggregate; no Mac test inspects or
  duplicates one; no WPF test drives aggregate function/scope/field controls or
  formula aggregate preservation through serve `layout-model`, duplicate or
  delete-undo. `BUG-011`, `BUG-012`, `BUG-013`, `DEBT-008` record these gaps.
- No tests exercise per-row read notifications with zero observers, throttle
  behavior, bulk-insert queue contention/overhead, or per-row materialization
  costs (`DEBT-009`, `DEBT-010`); no benchmark was run in this review.
- No test drives the UIKit print error path (`MADPrintPageRenderer` void
  overload / `showPrintDialog` completion) or checks that print failures reach
  the user (`BUG-014`). No test covers per-row enumeration allocation counts.
- No test for `MADQL` division/AVG input scale > 6 (see finding 8).
- Windows headless copies lag shared suites generally (`DEBT-001`); formula
  suite is ported but CLI process suites are POSIX-script based.

---

## 9. Unanswered questions requiring architectural decisions

1. **Formula expression language and compatibility:** Is the source language
   MADQL expressions, the historical SQL-like formula syntax, a new defined
   grammar, or Scrimpter? How are existing stored formulas parsed/migrated/
   refused, and how are the two rename tokenizers reconciled? Is a persisted AST
   or only source text canonical?
2. **Value model and semantics:** exact decimal vs binary floating point;
   integer widths/overflow; NULL propagation and display; three-valued logic vs
   formula-language truthiness; type coercions; date/time; scale/rounding/division
   precision; error vs blank-cell policy.
3. **Evaluation context and timing:** which symbols are available (current row,
   previous row, group keys, group/page/report totals, running totals, page
   number, final page count, system/document values), at which phase (layout vs
   page build), and how layout-affecting results (visibility/size/style) are
   handled without a second pass or stale pagination.
4. **Caching, performance and concurrency:** whether evaluated row/group values
   are cached per pass, what invalidates them against pinned generations, how
   memory is bounded for large reports, whether evaluation is deterministic/
   side-effect-free and safe for concurrent exports, and how cancellation/budgets
   apply.
5. **Persistence and migration:** whether formula metadata/fields are reused or
   replaced, whether dependencies/bindings are persisted or inferred, whether
   new store revision/capability is required, and how legacy metadata and
   aggregate-formula links map.
6. **Extension boundary:** whether formula evaluation is a `MADValueProvider`
   implementation (and whether the provider protocol needs context beyond
   resolve/format), whether aggregates/group keys become providers, how formula
   elements acquire drawing/render representations, and where conditional
   appearance is resolved relative to line style, drawing attributes and each
   exporter.
7. **Shared expression operations:** whether exact decimal/cast/text operations
   are extracted from `MADQLExecutor.m` into a shared typed module used by both
   MADQL and report expressions, and how report render error domains map to
   formula diagnostics.
8. **Designer authoring and preservation:** are formula-input aggregates
   authorable in iOS, macOS, WPF and `mad serve`, or legacy read-only data? What
   must each designer and serve operation do when opening, editing, duplicating,
   saving or restoring a formula-linked aggregate so the relationship is never
   silently dropped or rebound? Does WPF retain aggregate authoring parity in
   scope (`BUG-011`, `BUG-012`, `BUG-013`, `DEBT-008`)?

9. **Per-row hot path and print error delivery:** should `MADNotificationDidReadRows`
   be observer-gated/throttled and should `MADDataTableFast -addRow:` avoid a
   per-row `dispatch_sync` inside a bulk insert (`DEBT-009`, `DEBT-010`)? Should
   Apple print surface page-build failures or cancel visibly (`BUG-014`), and
   can the Apple element-draw and Cairo line-representation paths share one
   presentation seam for formulas/conditional appearance?

---

## 10. Register additions / updates

Separate clean research branch based on the inspected revision:

- **Branch/PR:** `docs/stage3e3-formula-inventory` (documents-only change against
  merged `master` whose tree equals PR #121 head `7eea89482e4ea53a43159aff669b99f3e6512f62`)
- **Scope:** register entries and this internal research record; no product code.

Changes:

- `docs/project/registers/BUGS.md`
  - **Added `BUG-010`** — `sources apply` formula rewrite lacks brace and
    dollar-brace reference tokens (`MADCLISourceTokenize` / resolver versus
    `MADQLDocumentAuthoring`, confirmed by source-level reproducer).
  - **Added `BUG-011`** — iOS aggregate editor discards a formula-linked
    aggregate input when opened for editing (live-update path clears both
    relationships and saves; no formula UI; dormant selector code).
  - **Added `BUG-012`** — macOS designer cannot represent formula aggregate
    input; Duplicate rebinds it to the first query field and shows
    `Sum((null))`-style title / "(Unbound)".
  - **Added `BUG-013`** — `mad serve`/WPF layout contract omits formula
    aggregate input; duplicate, delete-undo and field updates lose or leave
    stale relationships.
  - **Added `BUG-014`** — Apple print path swallows render errors
    (`MADPrintPageRenderer` void/UIPrint bridge and `showPrintDialog` completion
    handler).
  - **Updated existing aggregate-helper entry** — recorded that the iOS
    designer also calls `updateAggregateFunctionWithFunctionType:...` via
    `MADDesignerViewController+ElementSaving.m` and
    `MTDocumentObjectNewAggregateViewController -updateDisplay`, so the
    legacy wrong-entity lookup affects iOS field-input aggregate authoring.
- `docs/project/registers/TECHNICAL_DEBT.md`
  - **Added `DEBT-006`** — formula field-reference rewriting duplicated between
    `MADQLDocumentAuthoring.m` and `MADCLISourceMigration.m`; cross-links
    `BUG-010`.
  - **Added `DEBT-007`** — report element values re-resolved per placement and
    export; aggregate placements rerun a query each time.
  - **Added `DEBT-008`** — WPF aggregate inspector exposes no function, scope,
    group or field controls; aggregate canvas label never shows bound column;
    Windows smoke tests edit through VM/service API rather than UI.
  - **Added `DEBT-009`** — `MADNotificationDidReadRows` allocates and posts a
    synchronous notification for every source row with the throttle disabled
    and no observer check (`MADDatabase -readRow:` / all four drivers).
  - **Added `DEBT-010`** — per-row `dispatch_sync` in `MADDataTableFast
    -addRow:error:` inside bulk insert plus per-row materialization/enumerator
    allocations in the core row loop.
- `docs/project/registers/DESIGN_ISSUES.md`
  - **Added `DESIGN-007`** — conditional appearance representation and
    evaluation contract (no persisted model or render contract; layout/element
    timing constraints).
  - **Updated `DESIGN-004`** — expanded `Related:` cross-link line to
    `DEBT-006`, `DEBT-007`, `DEBT-008`, `DESIGN-007`, `BUG-011`, `BUG-012`,
    `BUG-013`; decision text unchanged.

Verification run in the research worktree:

- `python3 -I scripts/docs/check_registers.py` → `register check passed` (exit 0).

No additional BUG entry was added for MADQL division/AVG scale >6: source
confirms the six-place rounding contract and the larger declared column scale,
but this is a documented-contract nuance rather than a demonstrated wrong
result, so it stays a noted edge/gap.

---

## Additional investigation — Scrimpter

**Inspected:** local Scrimpter checkout at
`c03ce228c34ec3810e11539a6faaf49089f9495e` (README, `AGENTS.md`,
`docs/architecture.md`, `docs/language.md`, `docs/building.md`, scanner/parser
grammar, AST evaluator nodes, `MADValue`, `MADScrimpter`, symbol table, tests,
CI and build script). No build or test run; no modification.

### Architecture facts

- flex scanner (`Scrimpter/scanner.lm` → committed `Generated/scanner.m`) and
  bison parser (`Scrimpter/parser.ym` → committed `Generated/parser.m/h`;
  generator refuses grammar conflicts) build Objective-C AST nodes only.
  AST nodes inherit the vendored `MTTree`/`MTPair` binary tree; statement and
  argument lists are encoded as right-leaning trees.
- Tree-walking evaluation is `-[MTAbstractSyntaxTree evaluate]`; `MADValue`
  boxes double/string/boolean/null plus internal return marker.
- `MADScrimpter run:completion:` installs process-wide blocks/globals
  (`ScrimptSymbolReference`, `ScrimptSymbol`, `ScrimptSymbolTable`,
  `ScrimptData`, `Scrimpted`, `ScrimptNodes`), tokenizes/parses, and evaluates
  the root inside `sc_return` at the grammar’s start rule; completion receives
  the explicit `return` value. Scanner/parser globals (`yylval`, `yylloc`,
  `filename`, `yycolumn`) are shared. `reset` clears hooks after each run.
- Built-ins are method-style only: `concat`/`concatenate`, `upper`, `lower`,
  `power`, `mod`, `floor`, `ceiling`, `truncate`, `round`. No user-defined
  functions, arrays/objects, dates, decimals, or field/data-source syntax;
  `ScrimptData` and `ScripterDataSource` are declared/set but never called by
  any AST node.

### Answers

1. **Reuse of parser/AST/evaluator/symbol table/built-ins:** Not usable as-is.
   The AST/evaluator and namespace are internal to a run, depend on process-
   global hooks and an arena released per run, and have no parse-only API or
   host data binding. The expression grammar lacks decimals, dates, logical/
   CASE/aggregate constructs and report symbols; built-ins are floating-point
   only. Symbol table and source-location diagnostics are ideas that could be
   adapted, not a drop-in component. The MIT license and same-author origin do
   not remove platform/reentrancy/value-model work.
2. **Parse once/evaluate repeatedly:** Not supported today: parsing immediately
   evaluates in `sc_return`, the AST root is not exposed, and the symbol table/
   arena are released on reset; each `run:` reparses and creates fresh symbols.
   The node tree itself is evaluated without mutation and allocates fresh
   `MADValue` wrappers per operation, so exposing an AST and an explicit
   environment is conceivable after refactoring, but current global lookup
   (`MTAstNodeSymbolReference` calls `ScrimptSymbolTable()`), global hooks, and
   reset lifetime prevent repeated/independent row evaluation. No compiled
   bytecode/closure/state cache exists.
3. **Precision/NULL/errors/types vs MADQL:** Scrimpter numbers are IEEE doubles
   parsed with C `atof` and converted through locale-sensitive
   `NSNumberFormatter` decimal style in `MADValue`; no exact decimals, 64-bit
   checked integers, casts or dates. Text built-ins use full `NSString`
   `uppercaseString`/`lowercaseString`, unlike MADQL's ASCII-only folding, and
   `TRIM` is absent. NULL is a scalar value with soft semantics:
   arithmetic with NULL returns NULL, divide by zero returns NULL, undefined
   identifiers return NULL, failed numeric built-ins return NULL; comparisons
   require matching types (different types unequal/ordering false), and
   `null == null` is true (two-valued, not SQL three-valued). Strings coerce to
   numbers (unparseable → 0) for arithmetic; booleans coerce 1/0. Errors exist
   only for scanner/parser failures as `NSError` domain `"Scrimpter"` code 1
   with locations; runtime errors are largely silent NULL/zero. MADQL instead
   binds types before execution, uses exact scale-aware decimals and strict
   casts, SQL three-valued NULLs and typed errors/refusals with diagnostics.
4. **Concurrency/cancellation/bounds/memory:** Explicitly single-run:
   process-wide hooks and bison/flex globals make two instances/runs unsafe
   concurrently (documented in README/AGENTS/architecture). Sequential runs on
   one instance are safe by full reset/reparse. There is no timeout, step/loop
   budget, cooperative cancellation or resource limit; `while` loops can run
   indefinitely. Memory is proportional to script AST + symbol table plus
   transient `MADValue`/numeric-formatter allocations; there is no bounded
   per-row evaluation context, cancellation check or allocation limit.
5. **Dependencies/platform:** Foundation + Objective-C ARC + vendored MIT
   `MADDataStructures` subset (`MTTree`/`MTPair`, duplicating MAD’s current
   `MADDataStructures`); committed flex/bison-generated C/ObjC. Build/test is
   Xcode-only macOS/iOS simulator (`Makefile`, CI on `macos-latest` installing
   Homebrew flex/bison to regenerate and confirm no grammar conflicts); no
   Linux/GNUstep or Windows build files, no CMake integration. Locale-dependent
   `atof`/`NSNumberFormatter`, process globals, and generated parser globals
   further complicate headless Linux/Windows and iOS/macOS multi-document use.
6. **Value if the language is retired:** Limited but real design value:
   parse-then-evaluate separation, conflict-free LALR grammar with explicit
   precedence, per-token source locations, method-style built-in dispatch, and
   a simple node-per-construct AST. The concrete implementation is 2014-era
   (double-only, overloaded binary-tree lists, global hooks/arena, locale
   conversions, no runtime errors/bounds) and should not be carried as a
   production runtime without rewriting those parts. Any reusable piece would be
   ideas/grammar/location handling, not the current engine; retaining it solely
   for authorship is not a reason.

### Comparison A–D (no architecture selected)

| Option | Advantages | Disadvantages / risks | Existing reusable components | Missing engineering work |
|---|---|---|---|---|
| **A. Reuse MADQL expression machinery** | Already aligned with report data semantics: exact DECIMAL(38,s), checked int64, strict CAST/rounding/text/Unicode rules, SQL 3-valued NULL, typed diagnostics, cross-platform headless tests; single source of truth for query and report expressions if factored; existing AST parser/printer and type rules | No standalone evaluator; evaluation is SQLite SQL/UDF-coupled; parser/binder are statement/query-scope oriented; lacks previous-row/group-state/page/running/system context; legacy formula text is SQL-like and not guaranteed MADQL-grammar compatible; SQL relational aggregates differ from report bands; formula metadata/rewrite duplication (`DEBT-006`) | `MADQLStatement.*` lexer/parser/AST/printer subset; `MADQLBinder` type rules and diagnostics; `MADQLExecutor.m` static decimal/int/cast/text helper semantics; `MADQueryResult` kinds and `MADQueryStringAtScale`; `MADQLErrorDomain` pattern | Factor pure typed value operations out of SQLite UDFs into an exported module; add expression-only parse/bind API or shared formula grammar; define report evaluation context (row/previous/group/page/totals/running/system) and aggregate semantics; AST compiler/evaluator or chosen execution strategy; caching/bounds/cancellation; formula migration/compatibility and tests |
| **B. Reuse Scrimpter** | Small self-contained MIT codebase; parser builds AST separately from evaluator conceptual stages; no SQLite/SQL dependency; child-friendly tree walking; some node/location/grammar components exist | Current engine fails correctness/portability requirements: double + locale conversions, soft NULL/coercion, no decimals/dates/3VL, no host field binding or aggregate/page state; parse/evaluate coupled in `run:`; process-global hooks and parser globals block concurrency/reentrancy; no cancellation/budget/limit; Xcode-only macOS/iOS build; AST uses overloaded binary-tree lists; would duplicate a second language/value model in MAD | Only concepts/grammar/location handling and maybe individual node classes after rewrite; no viable drop-in component; `MADValue`/symbol table would need replacement | Replace value model and conversions; add data binding/context; expose parse-only + explicit evaluation environment; make parser/scanner reentrant/thread-safe (pure bison or rewrite); cancellation, step/time/memory limits; Linux/Windows/headless build integration and tests; define expression grammar/formula compatibility |
| **C. Combine selected components from both** | Could pair MADQL frontend/type/value semantics with a standalone evaluator inspired by Scrimpter’s AST-walk model; reuse MADQL exact decimal/int/text helper rules and possibly Scrimpter diagnostics/AST ideas | Combining adds two grammar/value worlds and maintenance surface; Scrimpter’s concrete parser/scanner/value model are majority of its code and are the parts that conflict (globals, doubles, locale); MADQL already supplies parser/AST, so Scrimpter adds little beyond implementation pattern; high risk of divergent semantics between combined pieces | MADQL tokenizer/parser subset, type rules, extracted decimal/text/cast operations, error model; Scrimpter only as pattern for a standalone evaluator/node dispatch (or location tracking ideas) | Same extraction/context/caching work as A/D, plus reconciling AST/value/grammar interfaces, porting/reworking any Scrimpter piece chosen, and cross-platform reentrancy/bounds; likely more work than A or D unless a specific Scrimpter component proves uniquely valuable |
| **D. Small dedicated expression evaluator** | Can be purpose-built for report semantics and context: exact typed values/NULL rules, compile once and evaluate per row/group with bounded memory/cancellation/thread safety; explicit interfaces for row, previous row, group totals, running state, page numbers and errors; small dependency surface and no SQLite requirement; can reuse extracted MADQL helper semantics and formula token spans | Must define/specify and test the entire language, coercion, rounding, NULL/error and compatibility behavior; risks semantic drift from MADQL if decimal/text/cast rules are duplicated; existing formula text compatibility/migration and two rewrite paths still need resolution; implementation and test cost | Extracted pure operations from `MADQLExecutor.m` (decimal parse/format/operate, rounding/cast, ASCII/Unicode text), `MADQueryValueKind`/`MADQueryStringAtScale`, existing `RptqDocumentElement` formatting/export seams, formula tokenizers (need consolidation), `MADValueProvider`/line-style integration points | Grammar/AST/compiler for the chosen formula expressions; typed value model/coercion/error rules; context binding to result columns/stable field IDs/groups; scopes for previous row/aggregates/running/page/system; compile-once reusable compiled form; cancellation/budget/bounds/concurrency; cache/invalidation; document metadata/migration and compatibility tests |

*No option is recommended here; selection and architecture belong to Michael and
the architecture reviewer. The comparison records source-confirmed constraints,
not an approval.*
