//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT

//
//  MADVerifiedResultTests.m
//  Windows/Engine/Tests (ported identically from Linux/Tests)
//
//  Permanent coverage for R1.0D2B verified-result ownership.  The shared body
//  is MAD/MADTests/MADVerifiedResultTestBody.h.
//

#import "MADTestSupport.h"

#include "../../../MAD/MADTests/MADVerifiedResultTestBody.h"
#include "../../../MAD/MADTests/MADExecutionDefinitionTestBody.h"

MAD_TEST_MAIN("MADVerifiedResultTests",
			  MAD_TEST(testVerifiedBasicVerifiedReadZeroRowAndAdapters),
			  MAD_TEST(testVerifiedReplacementAfterDigestBeforeFirstOpen),
			  MAD_TEST(testVerifiedReplacementBetweenOpenAndEnumeratorAndMapParse),
			  MAD_TEST(testVerifiedInPlaceMutationAndFreshBoundary),
			  MAD_TEST(testVerifiedDamageRefusalsAndUnsupported),
			  MAD_TEST(testVerifiedEvidenceClassificationAndWarnings),
			  MAD_TEST(testVerifiedComposedPerEntryOwnership),
			  MAD_TEST(testVerifiedConcurrencyPinsPruneAndUnverified),
			  MAD_TEST(testVerifiedCancellationAndExportStagingAndLeaks),
			  MAD_TEST(testVerifiedActiveDatabaseCoordinationAndLockPreservation),
			  MAD_TEST(testVerifiedAdmissionBindingOwnershipAndRollback),
			  MAD_TEST(testVerifiedLockOrderingBarriersAndConcurrentClose),
			  MAD_TEST(testVerifiedErrorClassificationIndependence),
			  MAD_TEST(testVerifiedSnapshotFinalizationAndBinding),
			  MAD_TEST(testVerifiedMapBudgetBoundsAndRelease),
			  MAD_TEST(testVerifiedSQLiteOpenBindingAndSnapshotAdmission),
			  MAD_TEST(testVerifiedAvailabilityObservationAndCountProvenance),
			  MAD_TEST(testVerifiedAvailabilitySelectionEvidenceAndBoundaries),
			  MAD_TEST(testVerifiedAvailabilityCancellationContentionAndResourceBoundaries),
			  MAD_TEST(testVerifiedObservationOperationScopedCancellation),
			  MAD_TEST(testVerifiedObservationWarmRehashOperationScopedCancellation),
			  MAD_TEST(testExecutionDefinitionProjectionFixedVectorsAndExclusions),
			  MAD_TEST(testExecutionCompatibilityAndPreviewEligibility),
			  MAD_TEST(testOptInVerifiedResultBenchmark));
