module TemporalContextSpec (spec) where

import Data.Time (UTCTime (..), fromGregorian, secondsToDiffTime)
import qualified Data.IntSet as IntSet
import qualified Data.Map.Strict as Map
import L4.TemporalContext
  ( CtxReads (..)
  , EvalClause (..)
  , LedgerNow (..)
  , ReadObs (..)
  , TemporalContext (..)
  , applyEvalClauses
  , hasReads
  , initialTemporalContext
  , noReads
  , validFor
  )
import Test.Hspec

spec :: Spec
spec = do
  applyEvalClausesSpec
  readObsSpec
  ctxReadsSpec
  validForSpec

applyEvalClausesSpec :: Spec
applyEvalClausesSpec = describe "applyEvalClauses with UnderRulesEffectiveAt" $ do
  let targetDay = fromGregorian 2024 5 5
      systemNow = UTCTime (fromGregorian 2024 1 1) (secondsToDiffTime 0)

  it "preserves an existing encoding timestamp" $ do
    let pinnedEncoding = UTCTime (fromGregorian 2023 12 31) (secondsToDiffTime 3600)
        ctxWithEncoding =
          (initialTemporalContext systemNow)
            { tcRuleEncodingTime = Just pinnedEncoding
            }
        updated = applyEvalClauses [UnderRulesEffectiveAt targetDay] ctxWithEncoding
    updated.tcRuleEncodingTime `shouldBe` Just pinnedEncoding
    updated.tcRuleValidTime `shouldBe` Just targetDay
    updated.tcRuleVersionTime `shouldBe` Just targetDay

  it "defaults encoding time to the target day when missing" $ do
    let updated = applyEvalClauses [UnderRulesEffectiveAt targetDay] (initialTemporalContext systemNow)
        expectedEncoding = UTCTime targetDay (secondsToDiffTime 0)
    updated.tcRuleEncodingTime `shouldBe` Just expectedEncoding

-- ----------------------------------------------------------------------------
-- T6: context-read fingerprints
-- ----------------------------------------------------------------------------

t1, t2 :: UTCTime
t1 = UTCTime (fromGregorian 2025 1 31) (secondsToDiffTime 56730)
t2 = UTCTime (fromGregorian 2020 1 1) (secondsToDiffTime 0)

readObsSpec :: Spec
readObsSpec = describe "ReadObs Semigroup/Monoid" $ do
  it "NotRead is the identity" $ do
    (NotRead <> ReadEq t1) `shouldBe` ReadEq t1
    (ReadEq t1 <> NotRead) `shouldBe` ReadEq t1
    (NotRead <> NotRead) `shouldBe` (NotRead :: ReadObs UTCTime)
    (mempty :: ReadObs UTCTime) `shouldBe` NotRead

  it "agreeing observations merge" $
    (ReadEq t1 <> ReadEq t1) `shouldBe` ReadEq t1

  it "conflicting observations become ReadMixed" $
    (ReadEq t1 <> ReadEq t2) `shouldBe` ReadMixed

  it "ReadMixed absorbs everything" $ do
    (ReadMixed <> ReadEq t1) `shouldBe` ReadMixed
    (ReadEq t1 <> ReadMixed) `shouldBe` ReadMixed
    (ReadMixed <> NotRead) `shouldBe` (ReadMixed :: ReadObs UTCTime)
    (NotRead <> ReadMixed) `shouldBe` (ReadMixed :: ReadObs UTCTime)

  it "is associative on a mixed sample" $ do
    let xs = [NotRead, ReadEq t1, ReadEq t2, ReadMixed]
    sequence_
      [ ((a <> b) <> c) `shouldBe` (a <> (b <> c))
      | a <- xs, b <- xs, c <- xs
      ]

ctxReadsSpec :: Spec
ctxReadsSpec = describe "CtxReads pointwise Monoid" $ do
  let sysOnly = noReads { crSystemTime = ReadEq t1 }
      tzOnly = noReads { crDocumentTimezone = ReadEq (Just "Etc/UTC") }

  it "noReads is the identity" $ do
    (noReads <> sysOnly) `shouldBe` sysOnly
    (sysOnly <> noReads) `shouldBe` sysOnly

  it "merges axes pointwise" $
    (sysOnly <> tzOnly)
      `shouldBe` MkCtxReads
        { crSystemTime = ReadEq t1
        , crDocumentTimezone = ReadEq (Just "Etc/UTC")
        , crValidTime = NotRead
        , crRuleValidTime = NotRead
        , crLedgerWrite = False
        , crLedgerRead = False
        , crLedgerVersion = NotRead
        , crLedgerParty = NotRead
        , crWrites = mempty
        , crLedgerReads = mempty
        , crNormRead = False
        }

  it "hasReads distinguishes empty from non-empty" $ do
    hasReads noReads `shouldBe` False
    -- NORM-LOG-SPEC N18: the writes a force was served decide nothing about
    -- caching, so a force with nothing else must not look like a read
    hasReads noReads {crWrites = IntSet.singleton 0} `shouldBe` False
    -- legalese/l4-ide#1264: nor do the ledger reads a force made, which the
    -- check on two sides replays when the value is served
    hasReads noReads {crLedgerReads = Map.singleton (Nothing, "a", False) Nothing} `shouldBe` False
    hasReads sysOnly `shouldBe` True
    hasReads tzOnly `shouldBe` True

  it "the ledger reads of two forces merge as a union, and decide nothing about validity (legalese/l4-ide#1264)" $ do
    let one = noReads {crLedgerRead = True, crLedgerVersion = ReadEq 3, crLedgerReads = Map.singleton (Nothing, "a", False) Nothing}
        two = noReads {crLedgerRead = True, crLedgerVersion = ReadEq 3, crLedgerReads = Map.singleton (Just "P", "b", True) Nothing}
    Map.keys (one <> two).crLedgerReads `shouldBe` [(Nothing, "a", False), (Just "P", "b", True)]
    validFor (initialTemporalContext t1) (MkLedgerNow 3 "") (one <> two) `shouldBe` True

  it "crLedgerWrite merges as OR (a write anywhere in the span poisons the whole span)" $ do
    let writeOnly = noReads { crLedgerWrite = True }
    (writeOnly <> noReads).crLedgerWrite `shouldBe` True
    (noReads <> writeOnly).crLedgerWrite `shouldBe` True
    (writeOnly <> sysOnly).crLedgerWrite `shouldBe` True
    (sysOnly <> writeOnly) `shouldBe` sysOnly { crLedgerWrite = True }
    (noReads <> noReads).crLedgerWrite `shouldBe` False

  it "crLedgerRead merges as OR (a read anywhere in the span marks the whole span)" $ do
    let readOnly = noReads { crLedgerRead = True }
    (readOnly <> noReads).crLedgerRead `shouldBe` True
    (noReads <> readOnly).crLedgerRead `shouldBe` True
    (sysOnly <> readOnly) `shouldBe` sysOnly { crLedgerRead = True }
    (noReads <> noReads).crLedgerRead `shouldBe` False

validForSpec :: Spec
validForSpec = describe "validFor" $ do
  let ambient = initialTemporalContext t1

  it "an empty fingerprint is valid under any context" $ do
    validFor ambient (MkLedgerNow 0 "") noReads `shouldBe` True
    validFor (applyEvalClauses [AsOfSystemTime t2] ambient) (MkLedgerNow 0 "") noReads `shouldBe` True

  it "ReadEq matches / mismatches the current axis value" $ do
    let fp = noReads { crSystemTime = ReadEq t1 }
    validFor ambient (MkLedgerNow 0 "") fp `shouldBe` True
    validFor (applyEvalClauses [AsOfSystemTime t2] ambient) (MkLedgerNow 0 "") fp `shouldBe` False

  it "ReadMixed never validates" $ do
    let fp = noReads { crSystemTime = ReadMixed }
    validFor ambient (MkLedgerNow 0 "") fp `shouldBe` False
    validFor (applyEvalClauses [AsOfSystemTime t2] ambient) (MkLedgerNow 0 "") fp `shouldBe` False

  it "a fingerprint carrying crLedgerWrite never validates (defensive; never installed)" $ do
    let fp = noReads { crLedgerWrite = True }
    validFor ambient (MkLedgerNow 0 "") fp `shouldBe` False
    validFor (applyEvalClauses [AsOfSystemTime t2] ambient) (MkLedgerNow 0 "") fp `shouldBe` False

  it "crNormRead vetoes: a force that read the norm log is never served again, on any axes" $ do
    let fp = noReads { crNormRead = True, crSystemTime = ReadEq t1 }
    validFor (applyEvalClauses [AsOfSystemTime t1] ambient) (MkLedgerNow 0 "") fp `shouldBe` False
    validFor ambient (MkLedgerNow 0 "") (noReads { crNormRead = True }) `shouldBe` False
    -- and it merges as OR, so a thunk that consumed such a read inherits it
    (noReads { crSystemTime = ReadEq t1 } <> noReads { crNormRead = True }).crNormRead `shouldBe` True
    (noReads <> noReads).crNormRead `shouldBe` False

  it "crLedgerRead does NOT veto: a read-only ledger fingerprint validates on its axes (#914 snapshot-per-scope)" $ do
    let fp = noReads { crLedgerRead = True, crSystemTime = ReadEq t1 }
    -- same scope: re-served
    validFor ambient (MkLedgerNow 0 "") fp `shouldBe` True
    -- different scope: re-forced
    validFor (applyEvalClauses [AsOfSystemTime t2] ambient) (MkLedgerNow 0 "") fp `shouldBe` False

  it "a ledger read is valid only at the ledger version it read (NORM-LOG-SPEC N12, option D)" $ do
    let fp = noReads { crLedgerRead = True, crLedgerVersion = ReadEq 3 }
    validFor ambient (MkLedgerNow 3 "") fp `shouldBe` True
    -- a write, a settle or a reach since: the version is higher, the entry is stale
    validFor ambient (MkLedgerNow 4 "") fp `shouldBe` False
    -- the temporal axes still decide too
    validFor (applyEvalClauses [AsOfSystemTime t2] ambient) (MkLedgerNow 3 "") (fp { crSystemTime = ReadEq t1 }) `shouldBe` False

  it "a bare RECALL is valid only for the party that was acting (a name for it gives each party its own answer)" $ do
    let fp = noReads { crLedgerRead = True, crLedgerVersion = ReadEq 3, crLedgerParty = ReadEq "P" }
    validFor ambient (MkLedgerNow 3 "P") fp `shouldBe` True
    validFor ambient (MkLedgerNow 3 "Q") fp `shouldBe` False

  it "a read that names whose record it reads is valid whoever is acting" $ do
    let fp = noReads { crLedgerRead = True, crLedgerVersion = ReadEq 3 }
    validFor ambient (MkLedgerNow 3 "P") fp `shouldBe` True
    validFor ambient (MkLedgerNow 3 "Q") fp `shouldBe` True

  it "a fingerprint that did not read the ledger ignores its version" $ do
    let fp = noReads { crSystemTime = ReadEq t1 }
    validFor ambient (MkLedgerNow 0 "") fp `shouldBe` True
    validFor ambient (MkLedgerNow 99 "") fp `shouldBe` True

  it "two reads at different ledger versions never validate" $ do
    let fp = noReads { crLedgerVersion = ReadEq 1 } <> noReads { crLedgerVersion = ReadEq 2 }
    fp.crLedgerVersion `shouldBe` ReadMixed
    validFor ambient (MkLedgerNow 1 "") fp `shouldBe` False
    validFor ambient (MkLedgerNow 2 "") fp `shouldBe` False

  it "all read axes must match (mixed-axis combinations)" $ do
    let fp =
          MkCtxReads
            { crSystemTime = ReadEq t1
            , crDocumentTimezone = ReadEq (Just "Etc/UTC")
            , crValidTime = NotRead
            , crRuleValidTime = NotRead
            , crLedgerWrite = False
            , crLedgerRead = False
            , crLedgerVersion = NotRead
            , crLedgerParty = NotRead
            , crWrites = mempty
            , crLedgerReads = mempty
            , crNormRead = False
            }
        withTz = ambient { tcDocumentTimezone = Just "Etc/UTC" }
    validFor withTz (MkLedgerNow 0 "") fp `shouldBe` True
    -- one axis off: invalid
    validFor withTz { tcDocumentTimezone = Just "Asia/Singapore" } (MkLedgerNow 0 "") fp `shouldBe` False
    validFor (applyEvalClauses [AsOfSystemTime t2] withTz) (MkLedgerNow 0 "") fp `shouldBe` False

  it "a fingerprint recorded under AS OF SYSTEM TIME is invalid at ambient, and vice versa" $ do
    let overridden = applyEvalClauses [AsOfSystemTime t2] ambient
        fpInside = noReads { crSystemTime = ReadEq overridden.tcSystemTime }
        fpAmbient = noReads { crSystemTime = ReadEq ambient.tcSystemTime }
    -- direction 1: forced inside, served outside
    validFor overridden (MkLedgerNow 0 "") fpInside `shouldBe` True
    validFor ambient (MkLedgerNow 0 "") fpInside `shouldBe` False
    -- direction 2: forced outside, served inside
    validFor ambient (MkLedgerNow 0 "") fpAmbient `shouldBe` True
    validFor overridden (MkLedgerNow 0 "") fpAmbient `shouldBe` False

  it "nested overrides invalidate at each level" $ do
    let outer = applyEvalClauses [AsOfSystemTime t2] ambient
        innerTime = UTCTime (fromGregorian 2010 1 1) (secondsToDiffTime 0)
        inner = applyEvalClauses [AsOfSystemTime innerTime] outer
        fpInner = noReads { crSystemTime = ReadEq inner.tcSystemTime }
    validFor inner (MkLedgerNow 0 "") fpInner `shouldBe` True
    validFor outer (MkLedgerNow 0 "") fpInner `shouldBe` False
    validFor ambient (MkLedgerNow 0 "") fpInner `shouldBe` False

  it "iterator-style per-day contexts VALIDATE a systemTime-only fingerprint (sharing preserved)" $ do
    -- WHEN LAST / WHEN NEXT / EVER / ALWAYS override only the (unread)
    -- tcValidTime/tcRule* axes per day; a fingerprint keyed on READ axes
    -- must stay valid so iteration days share caches.
    let day = fromGregorian 2020 6 15
        perDay = applyEvalClauses [UnderValidTime day, UnderRulesEffectiveAt day] ambient
        fp = noReads { crSystemTime = ReadEq ambient.tcSystemTime }
    validFor perDay (MkLedgerNow 0 "") fp `shouldBe` True

  it "a tcDocumentTimezone change invalidates a tz-reading fingerprint" $ do
    -- covers the pre/post `TIMEZONE IS` case (a NOW forced before the decl
    -- records ReadEq Nothing; after the decl the axis is Just tz)
    let fpNoTz = noReads { crDocumentTimezone = ReadEq Nothing }
    validFor ambient (MkLedgerNow 0 "") fpNoTz `shouldBe` True
    validFor ambient { tcDocumentTimezone = Just "Asia/Singapore" } (MkLedgerNow 0 "") fpNoTz `shouldBe` False
