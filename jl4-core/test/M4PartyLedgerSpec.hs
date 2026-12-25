{-# LANGUAGE OverloadedRecordDot #-}
{-# LANGUAGE OverloadedStrings #-}

-- | M4 (FINAL) tests for the event-sourced ledger: per-party own ledgers + a
-- shared official record, with the acting party threaded into a RECORD/COMMIT
-- fired inside a deontic HENCE/LEST continuation.
--
-- M1/M1.5/M2 proved the write/read paths and surfacing for TOP-LEVEL
-- (party-less) writes. M4 adds the routing that only a REGULATIVE context can
-- exercise: when a @RECORD@ fires inside the HENCE of @PARTY Alice MUST …@, the
-- matched party (Alice) is in scope and the write must land in /Alice's own/
-- ledger with @party=Alice@; a @COMMIT@ fired inside @PARTY Bob MUST …@ must
-- land in the /shared official record/ with @party=Bob@.
--
-- We drive a real obligation against an event trace through
-- 'execEvalModuleWithEnv' (a @#TRACE@ directive), then inspect the per-directive
-- 'LedgerStore' that 'EvalDirectiveResult' now carries:
--
--   (a) PER-PARTY ROUTING. A two-party rule — Alice MUST deliver HENCE RECORD …
--       (whose recorded value is itself Bob's nested obligation, the only way to
--       chain a write before a further obligation without the M5 sequencing
--       syntax) — routes Alice's RECORD to @ownLedgers["Alice"]@ with
--       @party=Alice@, and routes Bob's nested COMMIT to the @officialLedger@
--       with @party=Bob@. The rendered output shows a @Ledger (Alice):@ block
--       and an @Official record:@ block.
--
--   (b) D5 (keep-on-breach, the REAL breach test M2 lacked). A MUST whose HENCE
--       RECORDs a value and then imposes a second MUST that is never discharged
--       BREACHES ('ValBreached'). The pre-breach RECORD's 'Assign' must STILL be
--       present in Alice's own ledger — the audit trail of a failed execution,
--       exactly the burden monad's MaybeT-outside-Writer guarantee.
module M4PartyLedgerSpec (spec) where

import qualified Data.Map.Strict as Map
import qualified Data.Text as Text

import Base (for_)
import L4.API.VirtualFS (vfsFromList, checkWithImports)
import L4.Import.Resolution (TypeCheckWithDepsResult (..))
import L4.Evaluate.Ledger
  ( Ledger
  , LedgerEvent' (..)
  , LedgerStore' (..)
  , Provenance (..)
  , anonymousParty
  )
import L4.Evaluate.ValueLazy (NF (..), Value (..))
import L4.EvaluateLazy.Exceptions (prettyEvalException)
import L4.EvaluateLazy.PartyKey (partyKey)
import L4.Print (prettyLayout)
import L4.EvaluateLazy
  ( EvalDirectiveResult (..)
  , EvalDirectiveValue (..)
  , ReductionOutcome (..)
  , currentStore
  , evalExprForLedgerWithEnv
  , execEvalModuleWithEnv
  , prettyEvalDirectiveResult
  , resolveEvalConfig
  , runEvalAction
  )
import L4.EvaluateLazy.Machine
  ( EvalDirective (..)
  , EvalState (..)
  , emptyEnvironment
  , evalModule
  , initialEnvironment
  , readEvalRef
  , tryEval
  )
import L4.TracePolicy (apiDefaultPolicy)

import Data.Time (UTCTime (..), fromGregorian, secondsToDiffTime)
import Test.Hspec

-- A fixed time keeps evaluation deterministic.
fixedNow :: UTCTime
fixedNow = UTCTime (fromGregorian 2026 1 1) (secondsToDiffTime 0)

-- | Typecheck a one-module source and run all its directives, returning the
-- per-directive results (each carrying its captured 'LedgerStore').
runDirectives :: Text.Text -> IO [EvalDirectiveResult]
runDirectives src = do
  cfg <- resolveEvalConfig (Just fixedNow) apiDefaultPolicy
  case checkWithImports (vfsFromList []) src of
    Left errs -> do
      expectationFailure ("typecheck failed: " <> show errs)
      pure []
    Right r -> do
      (_, results) <- execEvalModuleWithEnv cfg r.tcdEntityInfo emptyEnvironment r.tcdModule
      pure results

-- | The cell 'Path's recorded in a single ledger, oldest-first.
cellsOf :: Ledger -> [[Text.Text]]
cellsOf led = [ p | Assign p _ _ <- foldr (:) [] led ]

-- | The (cell, party) provenance pairs in a single ledger.
cellParties :: Ledger -> [([Text.Text], Text.Text)]
cellParties led = [ (p, prov.party) | Assign p _ prov <- foldr (:) [] led ]

-- | A two-party regulative rule. Alice MUST deliver; on delivery she RECORDs a
-- cell whose value is Bob's nested obligation (the chain-a-write-before-an-
-- obligation idiom). On Bob's payment his HENCE COMMITs to the official record.
twoPartySrc :: Text.Text
twoPartySrc = Text.unlines
  [ "DECLARE Person IS ONE OF Alice, Bob"
  , "DECLARE Action IS ONE OF"
  , "  deliver"
  , "  pay HAS amount IS A NUMBER"
  , ""
  , "GIVETH DEONTIC Person Action"
  , "twoParties MEANS"
  , "  PARTY Alice"
  , "  MUST deliver"
  , "  WITHIN 10"
  , "  HENCE"
  , "    RECORD `delivery done` IS"
  , "      (PARTY Bob"
  , "       MUST pay 50"
  , "       WITHIN 10"
  , "       HENCE COMMIT `total paid` IS FULFILLED)"
  , ""
  , "#TRACE twoParties AT 0 WITH"
  , "  PARTY Alice DOES deliver AT 2"
  , "  PARTY Bob DOES pay 50 AT 4"
  ]

-- | A real-breach rule (D5). Alice MUST deliver; on delivery she RECORDs a cell
-- whose value is a SECOND obligation (Alice MUST report within 5) that is never
-- discharged, so the whole rule BREACHES once the clock passes the deadline.
breachSrc :: Text.Text
breachSrc = Text.unlines
  [ "DECLARE Person IS ONE OF Alice, Bob"
  , "DECLARE Action IS ONE OF"
  , "  deliver"
  , "  report"
  , ""
  , "GIVETH DEONTIC Person Action"
  , "recordThenBreach MEANS"
  , "  PARTY Alice"
  , "  MUST deliver"
  , "  WITHIN 10"
  , "  HENCE"
  , "    RECORD `delivery recorded` IS"
  , "      (PARTY Alice"
  , "       MUST report"
  , "       WITHIN 5)"
  , ""
  , "#TRACE recordThenBreach AT 0 WITH"
  , "  PARTY Alice DOES deliver AT 2"
  , "  (WAITUNTIL 100)"
  ]

-- | A LEST reparation that RECORDs. Alice MUST report within 5; she never does,
-- so the deadline-miss fires the LEST, which RECORDs a cell. The RECORD must be
-- attributed to Alice (her OWN ledger), NOT the anonymous "" ledger. This is the
-- regression guard for the deadline-passed party bug: on that path the obligation
-- party was still an unevaluated expression, so it keyed as anonymous; it is now
-- forced (via the ResolveParty frame) and keyed precisely, like the HENCE path.
lestRecordSrc :: Text.Text
lestRecordSrc = Text.unlines
  [ "DECLARE Person IS ONE OF Alice, Bob"
  , "DECLARE Action IS ONE OF"
  , "  report"
  , ""
  , "GIVETH DEONTIC Person Action"
  , "lestRecordsParty MEANS"
  , "  PARTY Alice"
  , "  MUST report"
  , "  WITHIN 5"
  , "  LEST"
  , "    RECORD `penalty recorded` IS FULFILLED"
  , ""
  , "#TRACE lestRecordsParty AT 0 WITH"
  , "  (WAITUNTIL 100)"
  ]

-- | Is this fully-forced normal form a 'ValBreached'?
isBreachedNF :: NF -> Bool
isBreachedNF (MkNF (ValBreached _)) = True
isBreachedNF _                      = False

-- | A LEST reparation whose body RAISES (division by zero while forcing the
-- RECORD's value): the deadline-miss sets @currentParty = Alice@ around the
-- followup, then the exception unwinds the stack. 'unwindFrame' must restore
-- the acting party exactly as the 'backward' success path would ('backward''s
-- @RestoreCurrentParty@ arm) — otherwise a later RECORD against the SAME
-- 'EvalState' is misattributed to Alice. The second directive is that later
-- RECORD, driven through the shared-state test seam (no 'withFreshLedger'
-- between them, unlike real directives — which is also why this leak is
-- latent end-to-end today).
lestUnwindSrc :: Text.Text
lestUnwindSrc = Text.unlines
  [ "DECLARE Person IS ONE OF Alice, Bob"
  , "DECLARE Action IS ONE OF"
  , "  report"
  , ""
  , "GIVETH DEONTIC Person Action"
  , "`boom deontic` MEANS IF 1 DIVIDED BY 0 GREATER THAN 0 THEN FULFILLED ELSE FULFILLED"
  , ""
  , "GIVETH DEONTIC Person Action"
  , "lestExplodes MEANS"
  , "  PARTY Alice"
  , "  MUST report"
  , "  WITHIN 5"
  , "  LEST"
  , "    RECORD `penalty` IS `boom deontic`"
  , ""
  , "#TRACE lestExplodes AT 0 WITH"
  , "  (WAITUNTIL 100)"
  , ""
  , "#EVAL RECORD `after` IS 1"
  ]

-- | Parties that are records, one of them written in several ways.
recordPartyHead :: Text.Text
recordPartyHead = Text.unlines
  [ "IMPORT prelude"
  , "DECLARE Act IS ONE OF sign, pay"
  , "DECLARE Person HAS name IS A STRING"
  , "                   age IS A NUMBER"
  , "                   tags IS A LIST OF STRING"
  , "GIVEN age IS A NUMBER"
  , "GIVETH A Person"
  , "`Ann aged` age MEANS Person \"Ann\" age (LIST \"a\", \"b\")"
  , "Ann MEANS `Ann aged` 30"
  , "`Ann again` MEANS Person \"Ann\" 30 (LIST \"a\", \"b\")"
  , "`Ann worked out` MEANS Person \"Ann\" (15 TIMES 2) (\"a\" FOLLOWED BY (LIST \"b\"))"
  , "`Ann older` MEANS `Ann aged` 31"
  , "ASSUME `an age` IS A NUMBER"
  , "`Ann of some age` MEANS `Ann aged` `an age`"
  , "`Cho of some age` MEANS Person \"Cho\" `an age` (LIST \"a\", \"b\")"
  , "`Ann with an error` MEANS `Ann aged` (1 DIVIDED BY 0)"
  , "Bob MEANS Person \"Bob\" 40 EMPTY"
  ]

-- | Ann records, whether she signs or lets the day pass, and Bob may pay only if the
-- record of the party asked about has it.
recordPartySrc :: Text.Text -> Text.Text -> Text.Text
recordPartySrc asked event = recordPartyHead <> Text.unlines
  [ "`the one asked` MEANS " <> asked
  , "GIVETH A DEONTIC Person Act"
  , "c MEANS PARTY Ann MUST sign WITHIN 5"
  , "    HENCE (RECORD `seen` IS TRUE HENCE then)"
  , "    LEST  (RECORD `seen` IS TRUE HENCE then)"
  , "    WHERE then MEANS PARTY Bob MUST pay PROVIDED (RECALL `the one asked`'s `seen`) EQUALS (JUST TRUE) WITHIN 9"
  , "#EVAL EVALTRACE c 0 (LIST (" <> event <> "), (EVENT Bob pay 7))"
  ]

functionPartySrc :: Text.Text
functionPartySrc = Text.unlines
  [ "DECLARE Act IS ONE OF sign"
  , "DECLARE Person HAS name IS A STRING"
  , "                   greets IS A FUNCTION FROM STRING TO STRING"
  , "GIVEN s IS A STRING"
  , "GIVETH A STRING"
  , "hello s MEANS s"
  , "Ann MEANS Person \"Ann\" hello"
  , "GIVETH A DEONTIC Person Act"
  , "c MEANS PARTY Ann MUST sign WITHIN 5 LEST (RECORD `late` IS TRUE HENCE FULFILLED)"
  , "#EVAL EVALTRACE c 0 (LIST (WAITUNTIL 6))"
  ]

spec :: Spec
spec = describe "STATE-AS-LEDGER M4: per-party ledgers + official record (R1)" $ do

  describe "(a) per-party / official routing in a regulative event trace" $ do
    it "Alice's RECORD lands in her OWN ledger (party=Alice); Bob's COMMIT lands in the OFFICIAL record (party=Bob)" $ do
      [res] <- runDirectives twoPartySrc
      let store = res.ledger

      -- Alice has an own ledger; Bob (who only COMMITs) does not.
      Map.keys store.ownLedgers `shouldBe` ["Alice"]

      -- Alice's own ledger holds exactly the `delivery done` RECORD, stamped Alice.
      cellParties (store.ownLedgers Map.! "Alice")
        `shouldBe` [(["delivery done"], "Alice")]

      -- The official record holds exactly Bob's `total paid` COMMIT, stamped Bob.
      cellParties store.officialLedger
        `shouldBe` [(["total paid"], "Bob")]

    it "renders a Ledger (Alice): block and an Official record: block" $ do
      [res] <- runDirectives twoPartySrc
      let rendered = prettyEvalDirectiveResult res
      rendered `shouldSatisfy` Text.isInfixOf "Ledger (Alice):"
      rendered `shouldSatisfy` Text.isInfixOf "RECORD `delivery done`"
      rendered `shouldSatisfy` Text.isInfixOf "party=Alice"
      rendered `shouldSatisfy` Text.isInfixOf "Official record:"
      rendered `shouldSatisfy` Text.isInfixOf "COMMIT `total paid`"
      rendered `shouldSatisfy` Text.isInfixOf "party=Bob"

  describe "(b) D5: a RECORD before a real ValBreached survives in the party's own ledger" $ do
    it "the rule BREACHES, and the pre-breach Assign is still in Alice's own ledger" $ do
      [res] <- runDirectives breachSrc

      -- The directive's value is a real breach (deadline missed on the second MUST).
      case res.result of
        Reduction (Reduced nf) -> isBreachedNF nf `shouldBe` True
        other                -> expectationFailure ("expected a ValBreached reduction, got " <> show other)

      -- ... and the pre-breach RECORD survives in Alice's own ledger (keep-on-breach).
      let store = res.ledger
      Map.keys store.ownLedgers `shouldBe` ["Alice"]
      cellsOf (store.ownLedgers Map.! "Alice") `shouldBe` [["delivery recorded"]]
      -- nothing was committed to the official record on this failed run.
      cellsOf store.officialLedger `shouldBe` []

  describe "(c) a RECORD in a LEST reparation (deadline-miss path) attributes to the real party" $ do
    it "the deadline-miss LEST RECORD lands in Alice's OWN ledger (party=Alice), not the anonymous \"\" ledger" $ do
      [res] <- runDirectives lestRecordSrc
      let store = res.ledger
      -- Before the deadline-path party fix this keyed under "" (anonymous); the
      -- ResolveParty frame now forces the obligation party first, so it is Alice.
      Map.keys store.ownLedgers `shouldBe` ["Alice"]
      cellParties (store.ownLedgers Map.! "Alice")
        `shouldBe` [(["penalty recorded"], "Alice")]

  describe "(e) a party that is a record has one ledger, wherever it is written (legalese/l4-ide#1162)" $ do
    let answered asked who = do
          [res] <- runDirectives (recordPartySrc asked who)
          pure (verdict res, Map.keys res.ledger.ownLedgers)
        verdict res = case res.result of
          Reduction (Reduced nf)       -> prettyLayout nf
          Reduction (ReducedErrored e) -> Text.unwords (Text.words (Text.unlines (prettyEvalException e)))
          _                            -> Text.unwords (Text.words (prettyEvalDirectiveResult res))
        ann = "Person OF \"Ann\", 30, (LIST \"a\", \"b\")"

    it "RECALL finds what the same party recorded under another spelling, on the HENCE and on the LEST path" $
      for_ ["`Ann again`", "`Ann worked out`"] \ asked -> do
        answered asked "EVENT (`Ann aged` 30) sign 1" `shouldReturn` ("FULFILLED", [ann])
        answered asked "WAITUNTIL 6" `shouldReturn` ("FULFILLED", [ann])

    it "a party that differs in one field is another party" $ do
      (v, ledgers) <- answered "`Ann older`" "EVENT Ann sign 1"
      v `shouldSatisfy` Text.isPrefixOf "PARTY Person OF \"Bob\""
      ledgers `shouldBe` [ann]

    it "a value nobody supplied that decides whose record is read is waited on, and not read as another party" $ do
      (v, _) <- answered "`Ann of some age`" "EVENT Ann sign 1"
      v `shouldSatisfy` Text.isInfixOf "I needed to know the value of `an age`"
      -- what is known of the two differs, so the age decides nothing
      (w, _) <- answered "`Cho of some age`" "EVENT Ann sign 1"
      w `shouldSatisfy` Text.isPrefixOf "PARTY Person OF \"Bob\""

    it "two parties that are only names nobody gave a value are two parties" $ do
      [res] <- runDirectives (recordPartyHead <> Text.unlines
        [ "§ `The lease`"
        , "  GIVEN tenant IS A Person"
        , "        landlord IS A Person"
        , "GIVETH A DEONTIC Person Act"
        , "lease MEANS PARTY landlord MUST sign WITHIN 9 HENCE (RECORD `noted` IS 1 HENCE (PARTY tenant MUST pay WITHIN 9 HENCE (RECORD `noted` IS 2"
        , "  HENCE (PARTY landlord MUST sign PROVIDED (RECALL landlord's `noted`) EQUALS (JUST 1) WITHIN 9))))"
        , "#EVAL EVALTRACE lease 0 (LIST (EVENT landlord sign 1), (EVENT tenant pay 2), (EVENT landlord sign 3))" ])
      verdict res `shouldBe` "FULFILLED"

    it "a party that cannot be worked out, or compared, stops the read" $ do
      (v, _) <- answered "`Ann with an error`" "EVENT Ann sign 1"
      v `shouldSatisfy` Text.isInfixOf "Division by zero"
      [res] <- runDirectives functionPartySrc
      verdict res `shouldSatisfy` Text.isInfixOf "I cannot tell whose record this is"

    it "a party of a contract that records nothing is not worked out" $ do
      [res] <- runDirectives (recordPartyHead <> Text.unlines
        [ "GIVETH A DEONTIC Person Act"
        , "c MEANS PARTY `Ann with an error` MUST sign WITHIN 5 LEST (COMMIT `late` IS TRUE HENCE FULFILLED)"
        , "#EVAL EVALTRACE c 0 (LIST (WAITUNTIL 6))" ])
      verdict res `shouldBe` "FULFILLED"

    it "a kept answer of one party is not another's whose number prints alike" $ do
      [res] <- runDirectives (recordPartyHead <> Text.unlines
        [ "GIVETH A MAYBE NUMBER"
        , "mine MEANS RECALL `c`"
        , "GIVETH A DEONTIC NUMBER Act"
        , "shares MEANS PARTY 0.3333333333333333 MUST sign WITHIN 9 HENCE (RECORD `c` IS 7 HENCE (IF mine EQUALS (JUST 7) THEN next ELSE BREACH))"
        , "GIVETH A DEONTIC NUMBER Act"
        , "next MEANS PARTY (1 DIVIDED BY 3) MUST pay WITHIN 9 HENCE (COMMIT `other` IS mine HENCE FULFILLED)"
        , "#EVAL LIST (EVALTRACE shares 0 (LIST (EVENT 0.3333333333333333 sign 1), (EVENT (1 DIVIDED BY 3) pay 2)))" ])
      verdict res `shouldBe` "LIST FULFILLED"
      Text.unwords (Text.words (prettyEvalDirectiveResult res)) `shouldSatisfy` Text.isInfixOf "COMMIT `other` IS NOTHING"

    it "unsupplied parts of one name from two sections are two values, and the read waits" $ do
      [res] <- runDirectives (recordPartyHead <> Text.unlines
        [ "§ `Lease`"
        , "  GIVEN `the age` IS A NUMBER"
        , "GIVETH A Person"
        , "lessee MEANS Person \"Ann\" `the age` EMPTY"
        , "§ `Sublease`"
        , "  GIVEN `the age` IS A NUMBER"
        , "GIVETH A Person"
        , "sublessee MEANS Person \"Ann\" `the age` EMPTY"
        , "§ `Use`"
        , "#EVAL LIST (JUST (RECORD lessee's `c` IS 1)), (RECALL sublessee's `c`)" ])
      verdict res `shouldSatisfy` Text.isInfixOf "I needed to know the value of `the age`"

    it "a party that holds a function has no ledger, also when all of it has been used" $ do
      [res] <- runDirectives (recordPartyHead <> Text.unlines
        [ "DECLARE Fn HAS nm IS A STRING"
        , "               f IS A FUNCTION FROM NUMBER TO NUMBER"
        , "GIVEN k IS A NUMBER"
        , "GIVETH A NUMBER"
        , "inc k MEANS k PLUS 1"
        , "GIVETH A Fn"
        , "pa MEANS Fn \"Ann\" inc"
        , "GIVEN g IS A FUNCTION FROM NUMBER TO NUMBER"
        , "GIVETH A NUMBER"
        , "`at one` g MEANS g 1"
        , "GIVETH A BOOLEAN"
        , "used MEANS (pa's nm) EQUALS \"Ann\" AND (`at one` (pa's f)) EQUALS 2 AND (RECALL `n`) EQUALS NOTHING"
        , "GIVETH A DEONTIC Fn Act"
        , "duty MEANS PARTY pa MUST sign WITHIN 2 LEST (IF used AND used THEN (RECORD `n` IS 1 HENCE FULFILLED) ELSE BREACH)"
        , "#EVAL EVALTRACE duty 0 (LIST (WAITUNTIL 5))" ])
      verdict res `shouldSatisfy` Text.isPrefixOf "I cannot tell whose record this is"

    it "two parties whose numbers or times print alike are told apart" $ do
      [same, res] <- runDirectives (recordPartyHead <> Text.unlines
        [ "DECLARE Share HAS held IS A NUMBER"
        , "                  offered IS A NUMBER"
        , "one MEANS Share (1 DIVIDED BY 3) 0.3333333333333333"
        , "other MEANS Share 0.3333333333333333 (1 DIVIDED BY 3)"
        , "#EVAL one EQUALS other"
        , "#EVAL LIST (RECALL other's `c`), (JUST (RECORD one's `c` IS 1)), (RECALL other's `c`), (RECALL one's `c`)" ])
      (verdict same, verdict res) `shouldBe` ("FALSE", "LIST NOTHING, JUST OF 1, NOTHING, JUST OF 1")
      let at t zone = ValDateTime (UTCTime (fromGregorian 2026 1 1) t) zone
          keys = map partyKey [at 43200 "UTC", at 43200.0864 "UTC", ValCons (MkNF (at 43200 "UTC")) (MkNF ValNil), ValCons (MkNF (at 43200.0864 "UTC")) (MkNF ValNil)]
      length (Map.fromList [ (k, ()) | k <- keys ]) `shouldBe` 4
      -- EQUALS compares the instant, not the zone
      partyKey (at 43200 "UTC") `shouldBe` partyKey (at 43200 "Asia/Singapore")

  describe "(d) exceptional unwind restores the acting party ('unwindFrame' / RestoreCurrentParty)" $ do
    it "after an exception inside a LEST body, currentParty is restored and a later RECORD stays anonymous" $ do
      cfg <- resolveEvalConfig (Just fixedNow) apiDefaultPolicy
      case checkWithImports (vfsFromList []) lestUnwindSrc of
        Left errs -> expectationFailure ("typecheck failed: " <> show errs)
        Right r -> do
          -- Drive BOTH directives inside ONE 'runEvalAction' (one shared
          -- 'EvalState', no 'withFreshLedger' between them), catching the
          -- LEST exception mid-action — the shape any future mid-directive
          -- exception recovery would have.
          out <- runEvalAction cfg $ do
            ienv <- initialEnvironment
            (_menv, dirs) <- evalModule ienv r.tcdModule
            case dirs of
              [d1, d2] -> do
                r1 <- tryEval (evalExprForLedgerWithEnv d1.env d1.expr)
                partyAfterUnwind <- readEvalRef (.currentParty)
                _ <- evalExprForLedgerWithEnv d2.env d2.expr
                store <- currentStore
                pure (Just (either (const True) (const False) r1, partyAfterUnwind, store))
              _ -> pure Nothing
          case out of
            Left e -> expectationFailure ("unexpected top-level Eval exception: " <> show e)
            Right Nothing -> expectationFailure "expected exactly two directives in lestUnwindSrc"
            Right (Just (raised, partyAfterUnwind, store)) -> do
              -- sanity: the LEST body really raised (division by zero)
              raised `shouldBe` True
              -- THE guard: the unwind restored the enclosing party (Nothing).
              -- Pre-fix, 'unwindFrame' skipped the RestoreCurrentParty frame
              -- and this was Just "Alice".
              fmap prettyLayout partyAfterUnwind `shouldBe` Nothing
              -- ... so the later RECORD must land in the ANONYMOUS own
              -- ledger, not Alice's. (Pre-fix it was misattributed to Alice.)
              Map.keys store.ownLedgers `shouldBe` [anonymousParty]
              cellParties (store.ownLedgers Map.! anonymousParty)
                `shouldBe` [(["after"], "")]
