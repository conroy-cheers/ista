-- Lookup indexes missing from the vendor's DiagDocDb.
--
-- Every index is deliberately a single column with the default collation:
-- SQLite returns equal keys in rowid order, which is the order the vendor's
-- full scans produce. ISTA takes the first row of several of these queries, so
-- a multi-column index could silently select a different row.
CREATE INDEX IdxFastVinrangesType ON VINRANGES (VIN17_4_7);
-- The few VIN ranges whose ends differ within the first three characters; see
-- tools/patch-vin-range-query.cs, whose predicate this WHERE clause must match.
CREATE INDEX IdxFastVinrangesWide ON VINRANGES (VINBANDFROM)
  WHERE substr(VINBANDFROM, 1, 3) <> substr(VINBANDTO, 1, 3);
CREATE INDEX IdxFastFaultcodesVariant ON XEP_FAULTCODES (ECUVARIANTID);
CREATE INDEX IdxFastTypekeySaVehicle ON STD_TYPEKEY_SA_LINK (VEHICLETYPE_ID);
CREATE INDEX IdxFastDiagTreeControl ON XEP_REFDIAGNOSISTREE (DIAGNOSISOBJECTCONTROLID);
CREATE INDEX IdxFastEcuResultsRef ON XEP_REFECURESULTS (ID);
CREATE INDEX IdxFastFixedFunctionsParent ON XEP_ECUFIXEDFUNCTIONS (PARENTID);
CREATE INDEX IdxFastStateValuesParent ON XEP_STATEVALUES (PARENTID);
CREATE INDEX IdxFastCharacteristicsParent ON XEP_CHARACTERISTICS (PARENTID);
CREATE INDEX IdxFastSpTextCollInfo ON XEP_REFSPTEXTCOLL (INFOOBJECT_ID);
CREATE INDEX IdxFastSpTextItemsControl ON XEP_SPTEXTITEMS (CONTROLID);

-- Statistics for the new indexes only; existing ones keep the vendor's plans.
ANALYZE IdxFastVinrangesType;
ANALYZE IdxFastVinrangesWide;
ANALYZE IdxFastFaultcodesVariant;
ANALYZE IdxFastTypekeySaVehicle;
ANALYZE IdxFastDiagTreeControl;
ANALYZE IdxFastEcuResultsRef;
ANALYZE IdxFastFixedFunctionsParent;
ANALYZE IdxFastStateValuesParent;
ANALYZE IdxFastCharacteristicsParent;
ANALYZE IdxFastSpTextCollInfo;
ANALYZE IdxFastSpTextItemsControl;

-- With measured statistics the planner drives the bulk ECU-variant/fault-code
-- joins from the small table through this index, which is slower and reorders
-- their rows. A pessimistic estimate keeps the vendor's scan for those joins
-- while still using the index to look up one variant.
UPDATE sqlite_stat1 SET stat = '210447 20000' WHERE idx = 'IdxFastFaultcodesVariant';
DELETE FROM sqlite_stat4 WHERE idx = 'IdxFastFaultcodesVariant';
