{-# LANGUAGE OverloadedRecordDot #-}
{-# LANGUAGE OverloadedStrings #-}

-- | LTS-VISUALISER §1.1a / P2a′: the list baseline's own decisions, the
-- ones the corpus goldens in @jl4/tests/LtsList.hs@ do not exercise.
--
--   1. an act the @PROVIDED@ guard rejects is listed as passed over, not
--      as moving things along — the candidate set is read off the residual
--      before the guard is asked (G9), and the replay corrects it;
--   2. 'freshTrace' refuses a name the module does not define as a rule
--      with no inputs, loudly, and finds one it does;
--   3. a fresh position lists the same things as an authored empty
--      @#TRACE@ — it IS that directive, appended;
--   4. under an @RAND@\/@ROR@ the pass-over reason is the candidate's own
--      obligation's, not the other side's (which scrutinises the event
--      first and logs a wrong-party first); and the compound's own
--      "still open" step does not promote the act to an advance;
--   5. a tick the machine refused ('confirmTick') is not the next
--      deadline: the number 'deadlineOf' computed and the machine did not
--      bear out is exactly the one §2.4 forbids printing, and the
--      obligation is named as one whose deadline is not known;
--   6. under an @EVERY@ the pass-over reason is the candidate's own
--      member's, found by BEARER: the members share a site, and the step
--      log's rendered bearer name is what the candidate's 'lnBearer' is
--      compared with — and the step log prints record-shaped parties by
--      name;
--   7. the limit of 6, measured on a two-field party: the equality stops
--      at the first field that differs, so a member whose party differs
--      from the actor's in an EARLIER field is logged with no name (and
--      printed elided) on that step and on the 'Waiting' after it — and
--      'confirmAct' still finds the candidate's own step, because the
--      candidate's own comparison matched and a match forces every field;
--   8. 'freshTrace' finds a rule under a @§@ heading, at any depth, as
--      @l4 explore@'s 'startNamed' does (smucclaw/l4-ide#1106), and both
--      refuse a bare name that rules in two sections share, listing each by
--      its qualified name and line, but take the top-level rule over a
--      section's of the same name (ruled by Meng 2026-11-29, card S2 of Explore Deadline Rulings);
--      beyond that (decided by Claude 2026-11-30, pending Meng's review; 8c to
--      8f), a rule that is positively no contract is refused with its type,
--      a top-level rule is taken over a section's only when it is the one
--      at the top level and every candidate declares a contract type and the
--      same one, and two contracts at the top level are refused (pinned by
--      the CLI tests of two-top-same-type.l4 and two-top-deontic-types.l4);
--   9. an act that reads a section @GIVEN@ of the module itself that the
--      residual has not forced is untried in 'enabledSet' too, which reads
--      with 'literalOnly' as the service's position does ('actionReads'),
--      and not tried at the @GIVEN@'s default (review of
--      smucclaw/l4-ide#1107), whether or not a WITH supplies it (9b: card S1 of Explore Deadline Rulings leaves @\/position@ so, which is new in this PR); a
--      section @GIVEN@ of an import is not held open there, and where the
--      import supplies it with a WITH the awaited act is passed over (9c);
--  10. a section @GIVEN@ with a @TYPICALLY@ default that no WITH in the module
--      or in any module it imports names is read at its default by the
--      reader of @l4 lts@ and @l4 explore@ ('moduleReadsAtDefaults'), and
--      is open wherever one does, whatever the place of the WITH, and
--      whenever the imports are not all given (card S1, Explore Deadline Rulings, option B,
--      ruled by Meng 2026-11-29);
--  11. an act of a party the rule was given as an input is listed under the
--      party's value, as the breach beside it names the party, and not under
--      the name of the input; the obligation keeps the rule's own wording.
module LtsListSpec (spec) where

import Control.Monad (foldM)
import qualified Data.Aeson as Aeson
import qualified Data.ByteString.Lazy as BL
import Data.Foldable (for_)
import Data.Traversable (for)
import qualified Data.Map.Strict as Map
import qualified Data.Set as Set
import qualified Data.Text as Text
import qualified Data.Text.Encoding as Text

import L4.API.VirtualFS (vfsFromList, checkWithImports)
import L4.Import.Resolution (ResolvedImport (..), TypeCheckWithDepsResult (..), extractImportNames)
import L4.TypeCheck (CheckResult (..))
import L4.EvaluateLazy (EvalConfig, execEvalModuleWithEnv, resolveEvalConfig)
import L4.Evaluate.ValueLazy (Environment)
import L4.EvaluateLazy.Machine (emptyEnvironment)
import L4.Discharge (Binder (..), sectionBinders)
import L4.Syntax (Module, Resolved, getOriginal, unqualifiedNameToText)
import L4.Lts.List
import L4.Lts.Explore (Start (..), startNamed)
import L4.EvaluateLazy.DeonticStep (DeonticStep (..), NormKey (..), StepOutcome (..))
import L4.Lts.Marking (Bearer (..), LiveNorm (..))
import L4.Lts.WhatIf
import L4.TracePolicy (apiDefaultPolicy)

import Data.Time (UTCTime (..), fromGregorian, secondsToDiffTime)
import Test.Hspec

fixedNow :: UTCTime
fixedNow = UTCTime (fromGregorian 2026 1 1) (secondsToDiffTime 0)

rigOf :: Text.Text -> IO Rig
rigOf src = do
  cfg <- resolveEvalConfig (Just fixedNow) apiDefaultPolicy
  case checkWithImports (vfsFromList []) src of
    Left errs -> fail ("typecheck failed: " <> show errs)
    Right r -> pure MkRig {rigConfig = cfg, rigEntityInfo = r.tcdEntityInfo, rigEnv = emptyEnvironment, rigModule = r.tcdModule}

-- | A rig for a source whose imports are these modules, and the imported
-- modules' resolved syntax, as @l4 lts@ and @l4 explore@ gather them.
rigWithImports :: [(Text.Text, Text.Text)] -> Text.Text -> IO (Rig, [Module Resolved])
rigWithImports files src = do
  cfg <- resolveEvalConfig (Just fixedNow) apiDefaultPolicy
  case checkWithImports (vfsFromList files) src of
    Left errs -> fail ("typecheck failed: " <> show errs)
    Right r -> pure
      ( MkRig {rigConfig = cfg, rigEntityInfo = r.tcdEntityInfo, rigEnv = emptyEnvironment, rigModule = r.tcdModule}
      , [ ri.riTypeChecked.program | ri <- r.tcdResolvedImports ] )

-- | The section GIVENs, by spelling, that a reader holds read at their
-- default: of the modules given.
atDefault :: ModuleReads -> [Module Resolved] -> [Text.Text]
atDefault reads' ms =
  [ unqualifiedNameToText (getOriginal b.resolved)
  | m <- ms, (u, b) <- Map.toList (sectionBinders m), Set.member u reads'.mrAtDefault ]

prologue :: [Text.Text]
prologue =
  [ "DECLARE Person IS ONE OF B, S"
  , "DECLARE Action IS ONE OF"
  , "  payment HAS amount IS A NUMBER"
  , ""
  ]

-- 1. a guard that always fails: the act's own shape is listed, tried, and
-- passed over
guardedSrc :: Text.Text
guardedSrc = Text.unlines $ prologue <>
  [ "g MEANS PARTY B MUST payment EXACTLY 5 PROVIDED FALSE WITHIN 3"
  , ""
  , "#TRACE g AT 0 WITH"
  ]

-- 11. a party the rule was given as an input
partyInputSrc :: Text.Text
partyInputSrc = Text.unlines $ prologue <>
  [ "GIVEN who IS A Person"
  , "GIVETH A DEONTIC Person Action"
  , "`pays` who MEANS PARTY who MUST payment EXACTLY 5 WITHIN 3"
  , ""
  , "#TRACE `pays` S AT 0 WITH"
  ]

-- 2./3. a rule with no trace, and one with inputs
untracedSrc :: Text.Text
untracedSrc = Text.unlines $ prologue <>
  [ "GIVETH A DEONTIC Person Action"
  , "`the sale` MEANS PARTY B MUST payment EXACTLY 5 WITHIN 3"
  , ""
  , "GIVEN n IS A NUMBER"
  , "GIVETH A DEONTIC Person Action"
  , "priced MEANS PARTY B MUST payment EXACTLY n WITHIN 3"
  , ""
  , "#TRACE `the sale` AT 0 WITH"
  ]

-- 8. two sections each define `the duty`, and a third, nested one defines
--    `the nested duty`
-- | Review of smucclaw/l4-ide#1107: the act's amount is a section GIVEN
-- that a WITH supplies; its default, 30, is not what the run is owed.
sectionGivenActSrc :: Text.Text
sectionGivenActSrc = Text.unlines $ prologue <>
  [ "GIVETH A DEONTIC Person Action"
  , "`the deal` MEANS `the duty` WITH `the price` IS 10 PLUS 10"
  , ""
  , "§ `Terms`"
  , "    GIVEN `the price` IS A NUMBER TYPICALLY 30"
  , ""
  , "GIVETH A DEONTIC Person Action"
  , "`the duty` MEANS PARTY B MUST payment `the price` WITHIN 10 HENCE FULFILLED LEST BREACH BY B BECAUSE \"late\""
  ]

sectionedSrc :: Text.Text
sectionedSrc = Text.unlines $ prologue <>
  [ "§ `First`"
  , "GIVETH A DEONTIC Person Action"
  , "`the duty` MEANS PARTY B MUST payment EXACTLY 5 WITHIN 3"
  , ""
  , "§ `Second`"
  , "GIVETH A DEONTIC Person Action"
  , "`the duty` MEANS PARTY S MUST payment EXACTLY 7 WITHIN 9"
  , ""
  , "§§ `Deeper`"
  , "GIVETH A DEONTIC Person Action"
  , "`the nested duty` MEANS PARTY B MUST payment EXACTLY 1 WITHIN 2"
  ]

-- 10. a section GIVEN with a default, one without, and a rule that reads the
-- one with; @extra@ is what the module has besides
defaultedSrc :: [Text.Text] -> Text.Text
defaultedSrc extra = Text.unlines $ prologue <> extra <>
  [ "§ `Terms`"
  , "    GIVEN `the price` IS A NUMBER TYPICALLY 30"
  , ""
  , "GIVETH A DEONTIC Person Action"
  , "`the duty` MEANS PARTY B MUST payment `the price` WITHIN 10 HENCE FULFILLED LEST BREACH BY B BECAUSE \"late\""
  , ""
  , "§ `Unset terms`"
  , "    GIVEN `no default` IS A NUMBER"
  ]

-- 10. two sibling sections that each declare `foo`, with a default
siblingGivensSrc :: [Text.Text] -> Text.Text
siblingGivensSrc extra = Text.unlines $
  [ "§ `A`"
  , "    GIVEN foo IS A NUMBER TYPICALLY 1"
  , ""
  , "GIVETH A NUMBER"
  , "`ra` MEANS foo PLUS 0"
  , ""
  , "§ `B`"
  , "    GIVEN foo IS A NUMBER TYPICALLY 2"
  , ""
  , "GIVETH A NUMBER"
  , "`rb` MEANS foo PLUS 0"
  , ""
  ] <> extra

-- 10. a module with a section GIVEN, the rule that reads it, and a WITH that
-- names it in a rule nothing else reaches
supplierSrc :: Text.Text
supplierSrc = Text.unlines
  [ "§ `Terms`"
  , "    GIVEN `the price` IS A NUMBER TYPICALLY 30"
  , ""
  , "GIVETH A NUMBER"
  , "`the cost` MEANS `the price` PLUS 0"
  , ""
  , "GIVETH A NUMBER"
  , "`an unreached deal` MEANS `the cost` WITH `the price` IS 20"
  ]

-- 9c. an imported file that declares a section GIVEN, the rule that reads it,
-- and a rule that supplies it with a WITH; and a module that imports it, whose
-- contract is the supplying rule
suppliedLibSrc :: Text.Text
suppliedLibSrc = Text.unlines $ prologue <>
  [ "§ `Terms`"
  , "    GIVEN `the price` IS A NUMBER TYPICALLY 30"
  , ""
  , "GIVETH A DEONTIC Person Action"
  , "`the duty` MEANS PARTY B MUST payment `the price` WITHIN 3"
  , ""
  , "GIVETH A DEONTIC Person Action"
  , "`the supplied deal` MEANS `the duty` WITH `the price` IS 10 PLUS 10"
  ]

suppliedMainSrc :: Text.Text
suppliedMainSrc = Text.unlines
  [ "IMPORT supplier"
  , ""
  , "GIVETH A DEONTIC Person Action"
  , "`the deal` MEANS `the supplied deal`"
  ]

-- | The imports' heaps as the service builds them ('L4.Ledger.Replay'): every
-- resolved import evaluated on top of its own imports' heaps, dependencies
-- first, and the union handed to the rig.
importsEnvOf :: EvalConfig -> [ResolvedImport] -> IO Environment
importsEnvOf cfg imports = fst <$> foldM visit (Map.empty, Map.empty) (Map.keys byName)
  where
    byName = Map.fromList [ (ri.riModuleName, ri) | ri <- imports ]
    visit (acc, memo) name = case Map.lookup name memo of
      Just _  -> pure (acc, memo)
      Nothing -> case Map.lookup name byName of
        Nothing -> pure (acc, memo)
        Just ri -> do
          let deps = extractImportNames ri.riParsed
          (acc', memo') <- foldM visit (acc, memo) deps
          let depEnv = mconcat [ e | d <- deps, Just e <- [Map.lookup d memo'] ]
          (own, _) <- execEvalModuleWithEnv cfg ri.riTypeChecked.entityInfo depEnv ri.riTypeChecked.program
          let env = own <> depEnv
          pure (acc' <> env, Map.insert name env memo')

-- 10. the same, with no WITH
plainSupplierSrc :: Text.Text
plainSupplierSrc = Text.unlines (take 5 (Text.lines supplierSrc))

-- 10. a module that imports one and has a section GIVEN of its own
importerSrc :: [Text.Text] -> Text.Text
importerSrc imports = Text.unlines $ map ("IMPORT " <>) imports <>
  [ "§ `Own terms`"
  , "    GIVEN `the own price` IS A NUMBER TYPICALLY 7"
  , ""
  , "GIVETH A NUMBER"
  , "`the own cost` MEANS `the own price` PLUS 0"
  ]

-- 8b. the same name at the top level and under a heading
rootAndSectionSrc :: Text.Text
rootAndSectionSrc = Text.unlines $ prologue <>
  [ "GIVETH A DEONTIC Person Action"
  , "`the duty` MEANS PARTY B MUST payment EXACTLY 5 WITHIN 3"
  , ""
  , "§ `First`"
  , "GIVETH A DEONTIC Person Action"
  , "`the duty` MEANS PARTY S MUST payment EXACTLY 7 WITHIN 9"
  ]

-- 4. the guard-rejected act beside a live obligation of the other side
compoundSrc :: Text.Text -> Text.Text
compoundSrc op = Text.unlines $ prologue <>
  [ "DECLARE Delivery IS ONE OF delivery"
  , "GIVETH A DEONTIC Person Action"
  , "both MEANS (PARTY S MUST payment EXACTLY 1 WITHIN 3) " <> op <> " (PARTY B MUST payment EXACTLY 5 PROVIDED FALSE WITHIN 3)"
  , ""
  , "#TRACE both AT 0 WITH"
  ]

-- 6. a barrier of two record-shaped parties whose PROVIDED holds for one
--    member only, and the same barrier with one event
everySrc :: [Text.Text] -> Text.Text
everySrc = everySrcWith
  [ "    Tenant   HAS name IS A STRING"
  , "alice       MEANS Tenant OF \"Alice\""
  , "bob         MEANS Tenant OF \"Bob\""
  ]

-- 7. the same barrier, but Tenant has TWO fields and the one that differs
--    between the members comes FIRST, so the party equality stops before
--    the second field is forced
everyTwoFieldSrc :: [Text.Text] -> Text.Text
everyTwoFieldSrc = everySrcWith
  [ "    Tenant   HAS name IS A STRING, age IS A NUMBER"
  , "alice       MEANS Tenant OF \"Alice\", 30"
  , "bob         MEANS Tenant OF \"Bob\", 40"
  ]

everySrcWith :: [Text.Text] -> [Text.Text] -> Text.Text
everySrcWith (tenantDecl : members) events = Text.unlines $
  [ "IMPORT prelude"
  , "DECLARE Actor IS ONE OF"
  , "    Landlord HAS name IS A STRING"
  , tenantDecl
  , "DECLARE Action IS ONE OF"
  , "    Sign    HAS signer IS AN Actor"
  , "    Deliver HAS who    IS AN Actor"
  , "theLandlord MEANS Landlord OF \"Ms Ng\""
  ] <> members <>
  [ "tenants     MEANS LIST alice, bob"
  , "GIVETH A DEONTIC Actor Action"
  , "`the tenancy` MEANS"
  , "    EVERY Tenant t IN tenants"
  , "        MUST   Sign (EXACTLY t)"
  , "        PROVIDED t EQUALS bob"
  , "        WITHIN 14"
  , "        ONCE   ALL HAVE"
  , "        HENCE  (PARTY theLandlord MUST Deliver (EXACTLY theLandlord) WITHIN 5)"
  , "        LEST   BREACH"
  , ""
  , "#TRACE `the tenancy` AT 0 WITH"
  ] <> map ("  " <>) events
everySrcWith [] _ = error "everySrcWith: the tenant declaration comes first"

spec :: Spec
spec = describe "LTS-VISUALISER §1.1a / P2a′: the list" $ do

  it "1. an act the PROVIDED rejects is passed over, not an advance" $ do
    rig <- rigOf guardedSrc
    tr <- case tracesOf rig.rigModule of
      (t : _) -> pure t
      []      -> fail "no trace"
    rp <- reportOf 0 rig tr >>= maybe (fail "no report") pure
    let txt = renderReport False rp
    txt `shouldSatisfy` Text.isInfixOf "What the contract would pass over (nothing changes):"
    txt `shouldSatisfy` Text.isInfixOf "B does payment OF 5 now (at 0) — its condition (PROVIDED) does not hold"
    txt `shouldNotSatisfy` Text.isInfixOf "What would move things along"
    -- the tick still breaches: the guard does not save B from the deadline
    txt `shouldSatisfy` Text.isInfixOf "nothing happens by 3 (the clock reaches 4) → B is in breach"

  it "2. freshTrace refuses an unknown name and a rule with inputs, and finds a nullary one" $ do
    rig <- rigOf untracedSrc
    case freshTrace rig.rigEntityInfo rig.rigModule "nope" of
      Left why -> why `shouldBe` "no rule named `nope` that takes no inputs"
      Right _  -> expectationFailure "found a rule that does not exist"
    case freshTrace rig.rigEntityInfo rig.rigModule "priced" of
      Left why -> why `shouldBe` "no rule named `priced` that takes no inputs"
      Right _  -> expectationFailure "a rule with inputs cannot be traced without them"
    case freshTrace rig.rigEntityInfo rig.rigModule "the sale" of
      Left why -> expectationFailure (Text.unpack why)
      Right (_, tr) -> tr.trEvents `shouldBe` []

  it "3. a fresh position reads exactly as the authored empty #TRACE does" $ do
    rig <- rigOf untracedSrc
    authored <- case tracesOf rig.rigModule of
      (t : _) -> reportOf 0 rig t >>= maybe (fail "no report") pure
      []      -> fail "no trace"
    (m', tr) <- either (fail . Text.unpack) pure (freshTrace rig.rigEntityInfo rig.rigModule "the sale")
    fresh <- reportOf 0 rig {rigModule = m'} tr >>= maybe (fail "no report") pure
    -- the same list, less the line the authored directive has
    renderReport True fresh `shouldBe` Text.replace " (the #TRACE on line 12)" "" (renderReport True authored)
    fresh.rpLine `shouldBe` Nothing
    authored.rpLine `shouldBe` Just 12

  it "4. under RAND and ROR the pass-over reason is the candidate's own obligation's" $
    for_ ["RAND", "ROR"] \ op -> do
      rig <- rigOf (compoundSrc op)
      tr <- case tracesOf rig.rigModule of
        (t : _) -> pure t
        []      -> fail "no trace"
      es <- enabledSet rig tr >>= maybe (fail "no enabled set") pure
      -- S's own act is the left side's; B's act meets S's obligation first
      -- (PartyMismatch, in the machine's order) and then its own (GuardFailed)
      [ o.ocVerdict | o <- passedOver es ] `shouldBe` [PassedOver GuardFalse]
      [ o.ocVerdict | o <- advancing es ] `shouldSatisfy` all (\ case Advancing _ -> True; _ -> False)
      length (advancing es) `shouldBe` (if op == "RAND" then 1 else 0)   -- under ROR, S's act discharges
      let txt = renderReport False (reportFrom tr es)
      txt `shouldSatisfy` Text.isInfixOf "B does payment OF 5 now (at 0) — its condition (PROVIDED) does not hold"
      txt `shouldNotSatisfy` Text.isInfixOf "it is not this party's to do"

  it "5. a tick the machine refused is not the next deadline, and the obligation is named as unknown" $ do
    rig <- rigOf guardedSrc
    tr <- case tracesOf rig.rigModule of
      (t : _) -> pure t
      []      -> fail "no trace"
    es <- enabledSet rig tr >>= maybe (fail "no enabled set") pure
    -- as computed, the tick is confirmed and dates the obligation
    let asIs = reportFrom tr es
    fmap fst asIs.rpNext `shouldBe` Just 3
    asIs.rpUnknown `shouldBe` []
    renderReport False asIs `shouldSatisfy` Text.isInfixOf "Next deadline: 3 (B: payment OF 5)"
    renderReport False asIs `shouldSatisfy` Text.isInfixOf "B MUST payment OF 5 — due by 3 (3 from now)"
    -- the same tick forced to land ON the deadline (LtsWhatIfSpec case 8):
    -- the machine reveals no expiry, confirmTick refuses it
    forced <- for es.esOutcomes \ o -> case o.ocCandidate.cdKind of
      TickPast d _ -> tryCandidate rig tr es.esPosition o.ocCandidate {cdHypothetical = Right (Tick d)}
      _            -> pure o
    let refused = reportFrom tr es {esOutcomes = forced}
        txt = renderReport False refused
    [ () | o <- forced, Untried _ <- [o.ocVerdict] ] `shouldBe` [()]
    refused.rpNext `shouldBe` Nothing
    map (.lnAction) refused.rpUnknown `shouldBe` ["payment (EXACTLY 5)" :: Text.Text]
    txt `shouldSatisfy` Text.isInfixOf "Next deadline: not known here — B: payment OF 5 has a deadline this list could not work out"
    txt `shouldNotSatisfy` Text.isInfixOf "Next deadline: 3"
    -- and the owed line falls back to "due within", not the refuted number
    txt `shouldSatisfy` Text.isInfixOf "B MUST payment OF 5 — due within 3 from now"

  it "6. under an EVERY the pass-over reason is the candidate's own member's, found by bearer; the steps name record-shaped parties" $ do
    rig <- rigOf (everySrc [])
    tr <- case tracesOf rig.rigModule of
      (t : _) -> pure t
      []      -> fail "no trace"
    es <- enabledSet rig tr >>= maybe (fail "no enabled set") pure
    -- Alice's act meets her own obligation (GuardFailed: the PROVIDED names
    -- Bob) and Bob's (PartyMismatch); Bob's act meets his own (Matched)
    -- and Alice's (PartyMismatch). The members share one site; only the
    -- bearer tells the steps apart.
    [ (bearerText n, o.ocVerdict) | o <- passedOver es, ActBy n <- [o.ocCandidate.cdKind] ]
      `shouldBe` [("Tenant OF \"Alice\"", PassedOver GuardFalse)]
    [ bearerText n | o <- advancing es, ActBy n <- [o.ocCandidate.cdKind] ]
      `shouldBe` ["Tenant OF \"Bob\""]
    -- the step that carried the reason is keyed by the candidate's own
    -- bearer, in the rendering 'lnBearer' uses
    for_ (passedOver es) \ o -> case o.ocCandidate.cdKind of
      ActBy n -> do
        let own = [ s | s <- o.ocSteps, Just k <- [s.dsNorm], k.nkBearerName == Just (bearerText n) ]
        -- (the Waiting that follows the pass-over keeps the name: once
        -- the fields have been forced, every later step of the scrutiny
        -- knows them)
        map (.dsOutcome) own `shouldBe` [GuardFailed, Waiting]
        -- and the other member's look at the same event is a different bearer
        [ k.nkBearerName | s <- o.ocSteps, Just k <- [s.dsNorm], s.dsOutcome == PartyMismatch ]
          `shouldBe` [Just "Tenant OF \"Bob\""]
      _ -> expectationFailure "a pass-over that is not an act"
    -- with an event, --steps prints the parties by name on both halves of
    -- the line, and the ledger key's heap address reaches nobody
    rig' <- rigOf (everySrc ["PARTY bob DOES Sign bob AT 1"])
    tr' <- case tracesOf rig'.rigModule of
      (t : _) -> pure t
      []      -> fail "no trace"
    rp <- reportOf 0 rig' tr' >>= maybe (fail "no report") pure
    let steps = renderReport True rp
    -- (Alice's obligation never looked at the act — the party mismatched
    -- first — so the act is "something"; the party it did look at is named)
    steps `shouldSatisfy` Text.isInfixOf "at 1: Tenant OF \"Bob\" does something at 1; Tenant OF \"Alice\" MUST (member 1 of 2) — not this party's event; passed over"
    steps `shouldSatisfy` Text.isInfixOf "at 1: Tenant OF \"Bob\" does Sign OF … at 1; Tenant OF \"Bob\" MUST (member 2 of 2) — done; on to what follows (1 of 2 have acted; the shared next step waits for the rest)"
    steps `shouldNotSatisfy` Text.isInfixOf "Tenant OF …"

  it "7. a two-field party: a member that differs in an earlier field is logged without a name, and confirmAct still finds the candidate's own step" $ do
    rig <- rigOf (everyTwoFieldSrc [])
    tr <- case tracesOf rig.rigModule of
      (t : _) -> pure t
      []      -> fail "no trace"
    es <- enabledSet rig tr >>= maybe (fail "no enabled set") pure
    -- the verdicts are case 6's: the candidate's own obligation matched
    -- the candidate's own act, which forced both fields, so its step is
    -- named and found
    [ (bearerText n, o.ocVerdict) | o <- passedOver es, ActBy n <- [o.ocCandidate.cdKind] ]
      `shouldBe` [("Tenant OF \"Alice\", 30", PassedOver GuardFalse)]
    [ bearerText n | o <- advancing es, ActBy n <- [o.ocCandidate.cdKind] ]
      `shouldBe` ["Tenant OF \"Bob\", 40"]
    for_ (passedOver es) \ o -> case o.ocCandidate.cdKind of
      ActBy n -> do
        let own = [ s | s <- o.ocSteps, Just k <- [s.dsNorm], k.nkBearerName == Just (bearerText n) ]
        map (.dsOutcome) own `shouldBe` [GuardFailed, Waiting]
        -- the OTHER member's look at Alice's act stopped at the first
        -- field ("Bob" /= "Alice"), so its age was never forced and the
        -- step carries no name — the limit case 6's one-field parties
        -- cannot show
        [ k.nkBearerName | s <- o.ocSteps, Just k <- [s.dsNorm], s.dsOutcome == PartyMismatch ]
          `shouldBe` [Nothing]
      _ -> expectationFailure "a pass-over that is not an act"
    -- and --steps prints that member elided, on the pass-over and on the
    -- Waiting after it, while the member that matched is named in full
    rig' <- rigOf (everyTwoFieldSrc ["PARTY alice DOES Sign alice AT 1"])
    tr' <- case tracesOf rig'.rigModule of
      (t : _) -> pure t
      []      -> fail "no trace"
    rp <- reportOf 0 rig' tr' >>= maybe (fail "no report") pure
    let steps = renderReport True rp
    steps `shouldSatisfy` Text.isInfixOf "at 1: Tenant OF \"Alice\", 30 does Sign OF … at 1; Tenant OF \"Alice\", 30 MUST (member 1 of 2) — the act matched but its condition did not hold; passed over"
    steps `shouldSatisfy` Text.isInfixOf "at 1: Tenant OF \"Alice\", 30 does Sign OF … at 1; Tenant OF …, … MUST (member 2 of 2) — not this party's event; passed over"
    steps `shouldSatisfy` Text.isInfixOf "at 1: Tenant OF …, … MUST (member 2 of 2) — no more events; still waiting"

  it "8. freshTrace and startNamed find a rule under a § heading, at any depth, and refuse a bare name that rules in two sections share, in the same words" $ do
    rig <- rigOf sectionedSrc
    let listed name = do
          (m', tr) <- either (fail . Text.unpack) pure (freshTrace rig.rigEntityInfo rig.rigModule name)
          rp <- reportOf 0 rig {rigModule = m'} tr >>= maybe (fail "no report") pure
          pure (tr, renderReport False rp)
    (_, nestedText) <- listed "the nested duty"
    nestedText `shouldSatisfy` Text.isInfixOf "B MUST payment OF 1 — due by 2 (2 from now)"
    -- two sections each define `the duty`: refused, by the name the language
    -- prints for each and the line it is defined on, never the first of them
    let refused = "`the duty` names more than one rule that takes no inputs, so I cannot tell which you mean:\n\
                  \  First.`the duty` (line 7)\n\
                  \  Second.`the duty` (line 11)\n\
                  \To pick one, put a #TRACE with its qualified name before the first section heading (for example #TRACE First.`the duty` AT 0 WITH) and run the command without --contract, or give one of the rules another name."
    either id (const "found") (fst <$> freshTrace rig.rigEntityInfo rig.rigModule "the duty") `shouldBe` refused
    either id (const "found") (startNamed rig.rigEntityInfo rig.rigModule "the duty" 0 >>= \ s -> Right s.stContract) `shouldBe` refused
    -- and a name no section defines is refused in explore's words
    either id (const "found") (fst <$> freshTrace rig.rigEntityInfo rig.rigModule "the missing duty")
      `shouldBe` "no rule named `the missing duty` that takes no inputs"

  it "8b. a rule at the top level and one under a § heading of its name: the top-level one is taken, by both, as the language reads a mention of it" $ do
    rig <- rigOf rootAndSectionSrc
    (m', tr) <- either (fail . Text.unpack) pure (freshTrace rig.rigEntityInfo rig.rigModule "the duty")
    rp <- reportOf 0 rig {rigModule = m'} tr >>= maybe (fail "no report") pure
    let txt = renderReport False rp
    txt `shouldSatisfy` Text.isInfixOf "B MUST payment OF 5 — due by 3 (3 from now)"
    txt `shouldNotSatisfy` Text.isInfixOf "S MUST"
    start <- either (fail . Text.unpack) pure (startNamed rig.rigEntityInfo rig.rigModule "the duty" 0)
    start.stContract `shouldBe` tr.trContract

  it "8c. a contract and a number of one name at the top level are refused, by both: the language reads a mention of the name at the type it is used at, and this lookup is unsure which it is (decided by Claude 2026-11-30, pending Meng's review)" $ do
    rig <- rigOf (Text.unlines (prologue <>
      [ "GIVETH A NUMBER"
      , "`the duty` MEANS 7"
      , ""
      , "GIVETH A DEONTIC Person Action"
      , "`the duty` MEANS PARTY B MUST payment EXACTLY 5 WITHIN 3"
      ]))
    let refused = "`the duty` names more than one rule that takes no inputs, so I cannot tell which you mean:\n\
                  \  `the duty` (line 6)\n\
                  \  `the duty` (line 9)\n\
                  \To be sure of picking one, give one of the rules another name."
    either id (const "found") (fst <$> freshTrace rig.rigEntityInfo rig.rigModule "the duty") `shouldBe` refused
    either id (const "found") (startNamed rig.rigEntityInfo rig.rigModule "the duty" 0 >>= \ s -> Right s.stContract) `shouldBe` refused

  it "8d. a name that only a number has is refused with its type and line, by both, not handed to the evaluator (decided by Claude 2026-11-30, pending Meng's review)" $ do
    rig <- rigOf (Text.unlines (prologue <> ["GIVETH A NUMBER", "`the duty` MEANS 7"]))
    let refused = "`the duty` is not a contract: its type is NUMBER (line 6)."
    either id (const "found") (fst <$> freshTrace rig.rigEntityInfo rig.rigModule "the duty") `shouldBe` refused
    either id (const "found") (startNamed rig.rigEntityInfo rig.rigModule "the duty" 0 >>= \ s -> Right s.stContract) `shouldBe` refused

  it "8e. a top-level contract and a section's of another DEONTIC type are refused, by both, as the language calls the name ambiguous (decided by Claude 2026-11-30, pending Meng's review)" $ do
    rig <- rigOf (Text.unlines (prologue <>
      [ "DECLARE Person2 IS ONE OF C"
      , "DECLARE Action2 IS ONE OF"
      , "  delivery HAS amount IS A NUMBER"
      , ""
      , "GIVETH A DEONTIC Person Action"
      , "`the duty` MEANS PARTY B MUST payment EXACTLY 5 WITHIN 3"
      , ""
      , "§ `First`"
      , ""
      , "GIVETH A DEONTIC Person2 Action2"
      , "`the duty` MEANS PARTY C MUST delivery EXACTLY 6 WITHIN 4"
      ]))
    let refused = "`the duty` names more than one rule that takes no inputs, so I cannot tell which you mean:\n\
                  \  `the duty` (line 10)\n\
                  \  First.`the duty` (line 15)\n\
                  \To pick one, put a #TRACE with its qualified name before the first section heading (for example #TRACE First.`the duty` AT 0 WITH) and run the command without --contract, or give one of the rules another name.\n\
                  \The rule at line 10 has no qualified name: to be sure of picking it, give it another name."
    either id (const "found") (fst <$> freshTrace rig.rigEntityInfo rig.rigModule "the duty") `shouldBe` refused
    either id (const "found") (startNamed rig.rigEntityInfo rig.rigModule "the duty" 0 >>= \ s -> Right s.stContract) `shouldBe` refused

  it "8f. a contract whose type is a synonym of DEONTIC is a contract: a single one is taken, by both, as on unstable (decided by Claude 2026-11-30, pending Meng's review)" $ do
    rig <- rigOf (Text.unlines (prologue <>
      [ "DECLARE Agreement IS DEONTIC Person Action"
      , ""
      , "GIVETH AN Agreement"
      , "`the duty` MEANS PARTY B MUST payment EXACTLY 5 WITHIN 3"
      ]))
    (m', tr) <- either (fail . Text.unpack) pure (freshTrace rig.rigEntityInfo rig.rigModule "the duty")
    rp <- reportOf 0 rig {rigModule = m'} tr >>= maybe (fail "no report") pure
    renderReport False rp `shouldSatisfy` Text.isInfixOf "B MUST payment OF 5 — due by 3 (3 from now)"
    start <- either (fail . Text.unpack) pure (startNamed rig.rigEntityInfo rig.rigModule "the duty" 0)
    start.stContract `shouldBe` tr.trContract

  it "9. an act that reads a section GIVEN is untried in the position the service reads too (literalOnly), not tried at its default" $ do
    rig <- rigOf sectionGivenActSrc
    (m', tr) <- either (fail . Text.unpack) pure (freshTrace rig.rigEntityInfo rig.rigModule "the deal")
    -- 'enabledSet' is what /position reads, with 'literalOnly'
    es <- enabledSet rig {rigModule = m'} tr >>= maybe (fail "no enabled set") pure
    [ why | o <- es.esOutcomes, ActBy _ <- [o.ocCandidate.cdKind], Untried why <- [o.ocVerdict] ]
      `shouldBe` ["the action reads `the price`, a section GIVEN, which a WITH can supply, so the act is known only in a run and the what-if cannot try it"]
    length (passedOver es) `shouldBe` 0
  it "9b. the same, with no WITH anywhere in the module: the position still holds the act untried, not tried at the default (card S1 of Explore Deadline Rulings leaves /position so, which is new in this PR)" $ do
    rig <- rigOf (defaultedSrc ["GIVETH A DEONTIC Person Action", "`the deal` MEANS `the duty`"])
    (m', tr) <- either (fail . Text.unpack) pure (freshTrace rig.rigEntityInfo rig.rigModule "the deal")
    es <- enabledSet rig {rigModule = m'} tr >>= maybe (fail "no enabled set") pure
    [ why | o <- es.esOutcomes, ActBy _ <- [o.ocCandidate.cdKind], Untried why <- [o.ocVerdict] ]
      `shouldBe` ["the action reads `the price`, a section GIVEN, which a WITH can supply, so the act is known only in a run and the what-if cannot try it"]
    -- the reader that gives the imports (l4 lts, l4 explore) tries it, at the default
    let closed = closedInWith [] rig {rigModule = m'}
    es' <- enabledSetWith closed rig {rigModule = m'} tr >>= maybe (fail "no enabled set") pure
    -- exactly one act is listed, and its verdict is not untried: an empty list of untried
    -- verdicts would also hold if the act were not a candidate at all
    let verdicts = [ o.ocVerdict | o <- es'.esOutcomes, ActBy _ <- [o.ocCandidate.cdKind] ]
    length verdicts `shouldBe` 1
    [ why | Untried why <- verdicts ] `shouldBe` []
  it "9c. an act on an imported section GIVEN that the imported file supplies with a WITH: the position tries it at the default and passes the awaited act over, where the reader that gives the imports holds it untried (measured, card S1 of Explore Deadline Rulings leaves /position as it is)" $ do
    cfg <- resolveEvalConfig (Just fixedNow) apiDefaultPolicy
    r <- case checkWithImports (vfsFromList [("supplier", suppliedLibSrc)]) suppliedMainSrc of
      Left errs -> fail ("typecheck failed: " <> show errs)
      Right r -> pure r
    env <- importsEnvOf cfg r.tcdResolvedImports
    let rig = MkRig {rigConfig = cfg, rigEntityInfo = r.tcdEntityInfo, rigEnv = env, rigModule = r.tcdModule}
        imported = [ ri.riTypeChecked.program | ri <- r.tcdResolvedImports ]
    (m', tr) <- either (fail . Text.unpack) pure (freshTrace rig.rigEntityInfo rig.rigModule "the deal")
    -- the position, as the service reads it: the deployed module alone, with 'literalOnly'
    es <- enabledSet rig {rigModule = m'} tr >>= maybe (fail "no enabled set") pure
    [ why | o <- es.esOutcomes, ActBy _ <- [o.ocCandidate.cdKind], Untried why <- [o.ocVerdict] ] `shouldBe` []
    length (passedOver es) `shouldBe` 1
    -- l4 lts and l4 explore, which give the imports: untried, and nothing passed over
    es' <- enabledSetWith (closedInWith imported rig {rigModule = m'}) rig {rigModule = m'} tr >>= maybe (fail "no enabled set") pure
    [ why | o <- es'.esOutcomes, ActBy _ <- [o.ocCandidate.cdKind], Untried why <- [o.ocVerdict] ]
      `shouldBe` ["the action reads `the price`, a section GIVEN of supplier.l4, which a WITH can supply only inside that file, so the act is known only in a run and the what-if cannot try it"]
    length (passedOver es') `shouldBe` 0

  describe "10. a section GIVEN read at its default when no WITH names it (card S1, Explore Deadline Rulings, option B)" $ do
    let readAt src = do
          (rig, imported) <- rigWithImports [] src
          pure (atDefault (moduleReadsAtDefaults rig.rigModule imported) (rig.rigModule : imported))
    it "a GIVEN with a default is read at it where nothing names it, and one with none is not" $ do
      readAt (defaultedSrc []) >>= (`shouldBe` ["the price"])
    it "is open wherever a WITH in the module names it: in a rule, in an #EVAL, in a #TRACE, under a WHERE, under a LET" $
      for_ [ ("a rule", ["GIVETH A DEONTIC Person Action", "`the deal` MEANS `the duty` WITH `the price` IS 10 PLUS 10"])
           , ("an #EVAL", ["#EVAL `the duty` WITH `the price` IS 10"])
           , ("a #TRACE", ["#TRACE (`the duty` WITH `the price` IS 10) AT 0 WITH"])
           , ("a WHERE", ["GIVETH A DEONTIC Person Action", "`the deal` MEANS inner", "  WHERE inner MEANS `the duty` WITH `the price` IS 10"])
           , ("a LET", ["GIVETH A DEONTIC Person Action", "`the deal` MEANS LET inner = `the duty` WITH `the price` IS 10 IN inner"]) ] \ (place, extra) -> do
        at' <- readAt (defaultedSrc extra)
        (place :: Text.Text, at') `shouldBe` (place, [])
    it "is not made open by a WITH that names a parameter of the callee and not a section GIVEN" $
      readAt (defaultedSrc
        [ "GIVEN n IS A NUMBER"
        , "GIVETH A NUMBER"
        , "`plus one` n MEANS n PLUS 1"
        , ""
        , "GIVETH A NUMBER"
        , "`four` MEANS `plus one` WITH n IS 3"
        ]) >>= (`shouldBe` ["the price"])
    it "reads two sibling GIVENs of one spelling at their defaults when no WITH names them" $
      readAt (siblingGivensSrc []) >>= (`shouldBe` ["foo", "foo"])
    it "holds both GIVENs of one spelling open when one WITH names it, where suppliesBinder alone would hold one open (decided by Claude 2026-11-30, pending Meng's review)" $
      readAt (siblingGivensSrc ["#EVAL `ra` WITH foo IS 5"]) >>= (`shouldBe` [])
    it "cannot have a WITH that names a GIVEN by a qualified spelling: it does not check" $
      for_ ["#EVAL `ra` WITH A.foo IS 5", "#EVAL `ra` WITH `A.foo` IS 5"] \ extra ->
        either (const ("refused" :: Text.Text)) (\ r -> if r.tcdSuccess then "checked" else "refused") (checkWithImports (vfsFromList []) (siblingGivensSrc [extra]))
          `shouldBe` "refused"
    it "reads the modules it imports: a WITH in one keeps its GIVEN open, and a module with none leaves its GIVEN at the default" $ do
      let ask files imports = do
            (rig, imported) <- rigWithImports files (importerSrc imports)
            pure (atDefault (moduleReadsAtDefaults rig.rigModule imported) (rig.rigModule : imported))
      ask [("supplier", supplierSrc)] ["supplier"] >>= (`shouldBe` ["the own price"])
      ask [("supplier", plainSupplierSrc)] ["supplier"] >>= (`shouldBe` ["the own price", "the price"])
    it "reads every module it imports, however far: a WITH two imports away, in a rule nothing reaches, keeps the far GIVEN open" $ do
      (rig, imported) <- rigWithImports [("mid", Text.unlines ["IMPORT far"]), ("far", supplierSrc)] (importerSrc ["mid"])
      length imported `shouldBe` 2
      atDefault (moduleReadsAtDefaults rig.rigModule imported) (rig.rigModule : imported) `shouldBe` ["the own price"]
    it "reads nothing at the default unless every module the module imports, and every module they import, is given" $ do
      (rig, imported) <- rigWithImports [("mid", Text.unlines ["IMPORT far"]), ("far", plainSupplierSrc)] (importerSrc ["mid"])
      let allOf = rig.rigModule : imported
      -- all given: the GIVENs no WITH names are read at their defaults
      atDefault (moduleReadsAtDefaults rig.rigModule imported) allOf `shouldBe` ["the own price", "the price"]
      -- none given, as a caller that does not gather the imports calls it
      atDefault (moduleReadsAtDefaults rig.rigModule []) allOf `shouldBe` []
      -- the one hop given and not the one beyond it
      atDefault (moduleReadsAtDefaults rig.rigModule (take 1 imported)) allOf `shouldBe` []
      atDefault (moduleReadsAtDefaults rig.rigModule (drop 1 imported)) allOf `shouldBe` []
      -- closedIn is closedInWith [], so it reads the same, for a module that imports
      atDefault (closedIn rig).clReads allOf `shouldBe` []
    it "reads at the default for a module with no imports even where the imports are not given, since there are none" $ do
      (rig, _) <- rigWithImports [] (defaultedSrc [])
      atDefault (closedIn rig).clReads [rig.rigModule] `shouldBe` ["the price"]
  it "11. an act of a party the rule was given as an input is listed under the party's value, as the breach beside it names it" $ do
    rig <- rigOf partyInputSrc
    tr <- case tracesOf rig.rigModule of
      (t : _) -> pure t
      []      -> fail "no trace"
    rp <- reportOf 0 rig tr >>= maybe (fail "no report") pure
    let txt = renderReport False rp
        json = Text.decodeUtf8 (BL.toStrict (Aeson.encode (reportJson False rp)))
    -- the obligation keeps the rule's wording, the act is by the value the input stands for
    txt `shouldSatisfy` Text.isInfixOf "who MUST payment OF 5 — due by 3 (3 from now)"
    txt `shouldSatisfy` Text.isInfixOf "S does payment OF 5 now (at 0) → fulfilled"
    txt `shouldSatisfy` Text.isInfixOf "→ S is in breach"
    txt `shouldNotSatisfy` Text.isInfixOf "who does"
    -- and in the JSON
    json `shouldSatisfy` Text.isInfixOf "\"party\":\"S\""
    json `shouldNotSatisfy` Text.isInfixOf "\"kind\":\"act\",\"party\":\"who\""
  where
    bearerText :: LiveNorm -> Text.Text
    bearerText n = case n.lnBearer of
      KnownParty t    -> t
      UnforcedParty t -> t
