{-# LANGUAGE PatternSynonyms #-}
-- | The engine of @l4 prove@, with the solver left as a parameter.
--
-- Everything between "here is a checked module" and "here is a verdict on each
-- of its @#ASSERT@s" is here: which assertions are obligations, the scripts they
-- become ("L4.Prove.Lower"), how a solver's answer is read, the evaluator's
-- check of that answer (R-V5), and the two reports. What is not here is how a
-- solver is reached. A 'Solver' is a function from a script to the text a solver
-- printed, so the command line gives one that starts a process, and the
-- WebAssembly build gives one that calls a solver in the same page.
--
-- It was lifted out of @jl4/app/L4/Cli/Prove.hs@, whose module comment says what
-- the verdicts mean.
module L4.Prove.Engine
  ( -- * What a run reads
    ProveInput (..)
  , ProveConfig (..)
    -- * Solvers
  , Solver (..)
  , Chain (..)
  , Second (..)
    -- * A run
  , Prepared (..)
  , Lowered
  , prepare
  , needsSolver
  , undecidedPlaces
  , undecidedAt
  , undecidedWhere
  , proveRows
  , crossModuleNames
  , obligationScripts
  , premisesScripts
  , partScripts
    -- * Results and reports
  , Row (..)
  , Asked (..)
  , Part (..)
  , Verdict (..)
  , Outcome (..)
  , Proof (..)
  , Premises (..)
  , Reach (..)
  , render
  , rowNotes
  , proofNotes
  , attributionNotes
  , solverFooter
  , rowsJson
  , exitFor
  , samplePointsUpTo
  , holdsVacuously
  , oneLine
  ) where

import Base
import qualified Base.Text as Text
import Data.Aeson ((.=))
import qualified Data.Aeson as Aeson
import qualified Data.Aeson.Key as Key
import qualified Data.IntSet as IntSet
import qualified Data.Map.Strict as Map
import Data.Ratio (denominator, numerator)
import qualified Data.Set as Set
import GHC.Clock (getMonotonicTime)
import System.Exit (ExitCode (..))
import System.Timeout (timeout)

import L4.Annotation (emptyAnno, rangeOf)
import L4.Evaluate.ValueLazy (Environment, NF (..))
import L4.EvaluateLazy.Machine (pattern ValBool)
import L4.EvaluateLazy
  ( AssertionOutcome (..)
  , EvalConfig (..)
  , EvalDirectiveResult (..)
  , EvalDirectiveValue (..)
  , ReductionOutcome (..)
  , execEvalExprInContextOfModule
  , prettyAssertionOutcome
  , withRunStop
  )
import L4.EvaluateLazy.Exceptions (EvalException (..), InternalEvalException (..), UserEvalException (..), isLimitStop, prettyEvalException, prettyRefusal)
import L4.Export (AssumeRewrite (..), rewriteModuleAssumes)
import qualified L4.Safety as Safety
import L4.Parser.SrcSpan (SrcPos (..), SrcRange (..), inRange, prettySrcRange)
import L4.Print (prettyLayout)
import L4.Prove.Apart
import L4.Prove.LowerOurs
import L4.Prove.Pin (olderZ3Line, pinnedZ3)
import L4.Prove.Sample (combineValues)
import L4.Prove.Smt
import L4.Syntax
import qualified L4.TypeCheck as TC
import L4.TypeCheck.Environment (dateFromDMYUnique, falseUnique, impliesUnique, trueUnique)

----------------------------------------------------------------------------
-- What a run reads
----------------------------------------------------------------------------

-- | A checked module and what the evaluator made of it. Each front end builds
-- this from its own type-check result: the command line from the language
-- server's rules, the WebAssembly build from "L4.API.VirtualFS".
data ProveInput = ProveInput
  { piModule        :: Module Resolved
  , piImports       :: [Module Resolved]
    -- ^ every module reached through IMPORT, once each
  , piEntityInfo    :: TC.EntityInfo
    -- ^ the module's own, as the evaluator is given it
  , piAllEntityInfo :: TC.EntityInfo
    -- ^ the module's and its imports'
  , piInfos         :: [TC.CheckErrorWithContext]
    -- ^ the checker's warnings; its exhaustiveness warnings are read
  , piSubstitution  :: TC.Substitution
  , piEvaluations   :: [EvalDirectiveResult]
  , piImportEnv     :: Environment
  }

data ProveConfig = ProveConfig
  { pcTimeout    :: Int
    -- ^ seconds for each solver, per obligation
  , pcTotal      :: Maybe Int
    -- ^ seconds for all that is done about one obligation, for a reader who waits
    -- for the answer. Each step then gets at most half of what is left
    -- ('Clock'), and what there was no time for is named ('askedCut').
    -- 'Nothing', as for @l4 prove@: each step has 'pcTimeout'.
  , pcEvalConfig :: EvalConfig
    -- ^ safe mode is the caller's to set
  , pcDigest     :: Text -> Text
    -- ^ the SHA-256 of a script, in lower-case hexadecimal
  }

----------------------------------------------------------------------------
-- Solvers
----------------------------------------------------------------------------

data Solver = Solver
  { solverName    :: Text
    -- ^ @z3@, @cvc5@ or @axeyum@, as the report names it
  , solverVersion :: Text
  , solverRun     :: Int -> Text -> IO (Either Text Text)
    -- ^ seconds, script; 'Left' names a timeout or a crash
  }
-- | The solvers a run asks, in order: the first about every obligation, the
-- second only about those the first gave no answer to.
data Chain = Chain
  { chFirst  :: Solver
  , chSecond :: Maybe Second
  }

data Second = Second
  { scGet  :: IO (Either Text Solver)
    -- ^ the solver, found the first time it is needed; 'Left' says why it
    -- cannot be asked, in the words of the report's last line
  , scPeek :: IO (Maybe (Either Text Solver))
    -- ^ what 'scGet' found, without looking
  }

----------------------------------------------------------------------------
-- Results
----------------------------------------------------------------------------

data Verdict
  = Proved Proof
  | Refuted [(Text, Text)] [(FreeVar, Expr Resolved)] Text
    -- ^ the counterexample as printed, its values, and what the evaluator said there
  | Unknown Text
  | Defect Text
  | Decided Outcome Bool Text
    -- ^ not an obligation: the evaluator's own answer; whether it holds only
    -- because its premises ('premisesOf') evaluate to FALSE; and what is said of it

-- | The evaluator's own answer about an @#ASSERT@.
data Outcome = OHolds | OFails | OError | ORefused
  deriving stock (Eq, Show)

-- | Does this answer fail the file? A refusal is a rule's designed answer.
outcomeFails :: Outcome -> Bool
outcomeFails = (`elem` [OFails, OError])

-- | A proof, and what the evaluator's spot check of it found.
data Proof = Proof
  { pfPoints   :: Int
    -- ^ sample points the evaluator agreed at
  , pfSkipped  :: [Text]
    -- ^ the constructors no sample value could use because every value built
    -- with one is too large
  , pfStopped  :: Maybe [Text]
    -- ^ where the check stopped adding points because the values given to the
    -- evaluator came to 'sampleBudget' parts, the constructors that no point used
  , pfPremises :: Premises
  }

-- | What the spot check says about the premises of an assertion that has them
-- ('premisesOf'). A sample point at which the premises do not hold checks
-- nothing, since the assertion is TRUE there whatever its conclusion says, so
-- a proof whose check met no point where they hold must not read as checked.
data Premises
  = NoPremises
    -- ^ the assertion is not of a form 'premisesOf' reads
  | PremisesMet Int
    -- ^ the sample points at which they hold: at least one
  | PremisesUnmet (Maybe Text) Reach
    -- ^ none: the SHA-256 of the question then asked of a solver, whether
    -- they hold anywhere ('Nothing' if it could not be written), and its answer

-- | Whether the premises of an assertion hold anywhere, as a solver answered.
data Reach
  = Unreachable Text [Text]
    -- ^ nowhere, said this solver: the proof is vacuous; and what the solver
    -- says that answer rests on ('answerNotes'), which is not what it said of
    -- its answer about the assertion
  | Reachable Text [(FreeVar, Expr Resolved)] PointCheck
    -- ^ somewhere, said this solver, but at no sample point; the solver's
    -- point, where the evaluator agrees that the premises hold (with the first
    -- sample value of each input the premises do not read), and what the
    -- evaluator said of the assertion there
  | ReachUnsettled Text
    -- ^ no solver said, and why

-- | What the evaluator said of the assertion at the point where a solver
-- found the premises hold.
data PointCheck
  = PointAgreed
    -- ^ TRUE: the claim was checked at one point where the premises hold
  | PointUnchecked Text
    -- ^ it was not asked, or stopped at a limit, and why

data Row = Row
  { rowRange  :: Maybe SrcRange
  , rowText   :: Text
  , rowResult :: Verdict
  , rowAsked  :: Maybe Asked
    -- ^ 'Nothing' for an #ASSERT no solver was asked about
  , rowScript :: Maybe Text
    -- ^ the SHA-256 of the script of an obligation, as @--emit-smt@ writes it
  }

-- | The solvers an obligation reached, in the order asked: those that gave no
-- answer, with why, and then the one that answered, if one did, with what it
-- said (@sat@ or @unsat@). A refutation with no solver that answered came from a
-- trial of values.
data Asked = Asked
  { askedNoAnswer :: [(Text, Text)]
  , askedBy       :: Maybe (Text, Text)
  , askedUnused   :: Maybe (Text, Text)
    -- ^ where a trial of values settled it: the solver that did answer, in a way
    -- that could not be used, and what was wrong with it
  , askedNotes    :: [Text]
    -- ^ what the solver that answered says its answer rests on ('answerNotes')
  , askedParts    :: [Part]
    -- ^ where the question was asked in parts ("L4.Prove.Apart"), those that the
    -- verdict rests on
  , askedCut      :: [Text]
    -- ^ what there was no time for, or not enough, within 'pcTotal'
  }

-- | The time that is left of 'pcTotal', and what has been cut short by it.
data Clock = Clock
  { clEnds :: Maybe Double
  , clCut  :: IORef [Text]
  }

startClock :: ProveConfig -> IO Clock
startClock cfg = do
  now <- getMonotonicTime
  Clock (fmap ((now +) . fromIntegral) cfg.pcTotal) <$> newIORef []

-- | Do this in at most this part of the time that is left; 'Nothing' if it was
-- not done in it.
within :: Clock -> Double -> IO a -> IO (Maybe a)
within clock share act = case clock.clEnds of
  Nothing -> Just <$> act
  Just ends -> do
    now <- getMonotonicTime
    let left = share * (ends - now)
    if left <= 0 then pure Nothing else timeout (ceiling (left * 1000000)) act

-- | The same, and what is named here is said to have been cut if it was not done.
orCut :: Clock -> Double -> Text -> IO a -> IO (Maybe a)
orCut clock share what act = within clock share act >>= \case
  Nothing -> Nothing <$ cutShort clock what
  done -> pure done

cutShort :: Clock -> Text -> IO ()
cutShort clock what = modifyIORef' clock.clCut (<> [what])

-- | One of the questions that an assertion was asked in.
data Part = Part
  { partAbout  :: Text
    -- ^ what its @unsat@ says, in the words of the report
  , partScript :: Text
  , partProved :: Bool
  }

-- | What a solver says its answer rests on: the lines of its output that begin
-- @; note: @. SMT-LIB reads them as comments. z3 and cvc5 print none.
answerNotes :: Text -> [Text]
answerNotes = mapMaybe (Text.stripPrefix "; note: ") . Text.lines

----------------------------------------------------------------------------
-- A run
----------------------------------------------------------------------------

-- | Each @#ASSERT@, with the evaluator's verdict where it is the evaluator's to
-- give, and the obligation where it is a solver's.
type Lowered = [(Maybe SrcRange, Expr Resolved, Either Verdict Obligation)]

data Prepared = Prepared
  { prInput        :: ProveInput
  , prMods         :: [Module Resolved]
  , prEnv          :: ProveEnv
  , prLowered      :: Lowered
  , prRefusedCount :: Int
    -- ^ @#ASSERT REFUSED@s, which are not proved
  }

-- | Lower every assertion, asking no solver anything.
prepare :: ProveInput -> Prepared
prepare tc = Prepared
  { prInput = tc
  , prMods = mods
  , prEnv = env
  , prLowered = [ (r, e, classify entryUri env outcomes safety dateCalls r e) | (r, e) <- asserts ]
  , prRefusedCount = length [ () | AssertRefused {} <- directives ]
  }
 where
  mods = tc.piModule : tc.piImports
  env = mkProveEnv mods tc.piAllEntityInfo
  directives = _foldNodeType (: []) tc.piModule :: [Directive Resolved]
  asserts = [ (rangeOf ann, e) | Assert ann e <- directives ]
  outcomes = Map.fromList [ (r, d.result) | d <- tc.piEvaluations, Just r <- [d.range] ]
  safety = safetyIssues tc
  MkModule _ entryUri _ = tc.piModule
  -- the calls of DATE_FROM_DMY in this file, by where they are: the safety
  -- analysis's L6 names one by its range (see 'classify')
  -- (a walk down every expression: the fold finds those a declaration holds
  -- and not those inside them, and a call is as often inside a condition as a body)
  dateCalls = Set.fromList
    [ rg | top <- _foldNodeType (: []) tc.piModule :: [Expr Resolved]
         , e@(App _ c _) <- Safety.universeExpr top
         , getUnique c == dateFromDMYUnique, Just rg <- [rangeOf e] ]

-- | Is there an obligation, and so a use for a solver?
needsSolver :: Prepared -> Bool
needsSolver p = or [ True | (_, _, Right _) <- p.prLowered ]

-- | Where the @#ASSERT@s are that the evaluator does not decide. One that no
-- solver can be asked about is among them: 'proveRows' says why it is unknown.
undecidedPlaces :: Prepared -> [SrcRange]
undecidedPlaces p = [ r | (Just r, _, what) <- p.prLowered, undecided what ]

-- | The one of those at this position, and the run cut down to it.
undecidedAt :: SrcPos -> Prepared -> Maybe (SrcRange, Prepared)
undecidedAt at = undecidedWhere (inRange at)

-- | The first of those whose range passes the test, and the run cut down to it.
undecidedWhere :: (SrcRange -> Bool) -> Prepared -> Maybe (SrcRange, Prepared)
undecidedWhere test p = listToMaybe
  [ (r, p { prLowered = [one] }) | one@(Just r, _, what) <- p.prLowered, test r, undecided what ]

undecided :: Either Verdict Obligation -> Bool
undecided = \case
  Left (Decided {}) -> False
  _ -> True

-- | The script of each obligation, by the position of its assertion.
obligationScripts :: Prepared -> [(Maybe SrcRange, Text)]
obligationScripts p = [ (r, scriptText r ob) | (r, _, Right ob) <- p.prLowered ]

-- | The question whether an obligation's premises can hold, for each that has
-- some ('premisesOf').
premisesScripts :: Prepared -> [(Maybe SrcRange, Text)]
premisesScripts p =
  [ (r, premisesScript r gob)
  | (r, e, Right _) <- p.prLowered, Just g <- [premisesOf e], Right gob <- [lowerSatisfiable p.prEnv g] ]

-- | The questions an obligation is asked in where no solver settles it whole
-- ("L4.Prove.Apart"), as they are where each before the last is proved.
partScripts :: Prepared -> [(Maybe SrcRange, [Text])]
partScripts p =
  [ (r, map (.partScript) (claimPart parts : asked nothingKnown parts.apRules))
  | (r, _, Right ob) <- p.prLowered, Right parts <- [apart ob.obParts]
  , let asked known = \case
          [] -> maybeToList (existsPart parts known)
          q : qs -> case q.rqAsk known of
            (script, proved, _) -> [ rulePart q s | Just s <- [script] ] <> asked proved qs ]

claimPart :: Apart -> Part
claimPart parts = part "the claim holds wherever every value that it reads exists" parts.apClaim

rulePart :: RuleQuestion -> [SExpr] -> Part
rulePart q = part ("`" <> q.rqRule <> "` gives a value for every input of its types")

existsPart :: Apart -> Known -> Maybe Part
existsPart parts known = part "nothing else in the assertion fails to give one" <$> parts.apExists known

-- | A question by itself, with what it asks said at its head. It does not say
-- which assertion it is for, since a rule's question is the same for each.
part :: Text -> [SExpr] -> Part
part about script = Part
  { partAbout = about
  , partScript = "; l4 prove: whether " <> about <> "\n" <> renderScript script
  , partProved = False }

-- | A verdict on every assertion. The chain may be 'Nothing' only where
-- 'needsSolver' says no.
proveRows :: ProveConfig -> Maybe Chain -> Prepared -> IO [Row]
proveRows cfg mchain p = newIORef Map.empty >>= \proofs -> for p.prLowered \(r, e, c) -> do
  -- the question about the premises is written only if it is asked
  let premises = (\g -> (g, lowerSatisfiable p.prEnv g)) <$> premisesOf e
  (v, asked) <- case c of
    -- An assertion the evaluator found TRUE whose premises it finds
    -- FALSE holds vacuously, and says so.
    Left v@(Decided OHolds False what)
      | Just (Assertion Holds) <- r >>= (`Map.lookup` outcomes)
      , Just g <- premisesOf e -> do
          pg <- evalExprIn cfg.pcEvalConfig p.prInput g []
          pure case pg of
            EvFalse -> (Decided OHolds True (what <> ", vacuously: its premises are FALSE"), Nothing)
            _ -> (v, Nothing)
    Left v -> pure (v, Nothing)
    Right ob -> case mchain of
      Just chain -> fmap Just <$> solve cfg proofs p.prInput chain r e ob premises
      Nothing -> pure (Unknown "no solver", Nothing)
  pure (Row r (oneLine (prettyLayout e)) v asked (either (const Nothing) (Just . cfg.pcDigest . scriptText r) c))
 where
  outcomes = Map.fromList [ (r, d.result) | d <- p.prInput.piEvaluations, Just r <- [d.range] ]

-- | The rules of imported files that the obligations read, which the safety
-- check, reading only this file, did not cover.
crossModuleNames :: Prepared -> [Text]
crossModuleNames p =
  [ Map.findWithDefault "?" u decideNames
  | u <- nubOrd [ u | (_, _, Right ob) <- p.prLowered, u <- Set.toList ob.obReached, not (Set.member u ownDecides) ] ]
 where
  decideNames = Map.fromList
    [ (getUnique r, nameToText (getOriginal r))
    | m <- p.prMods, MkDecide _ _ (MkAppForm _ r _ _) _ <- foldTopLevelDecides (: []) m ]
  ownDecides = Set.fromList
    [ getUnique r | MkDecide _ _ (MkAppForm _ r _ _) _ <- foldTopLevelDecides (: []) p.prInput.piModule ]

-- | One JSON object for each row, in order (@--json@).
rowsJson :: (Text -> Text) -> FilePath -> Prepared -> [Row] -> [Aeson.Value]
rowsJson digest file p = map (rowJson digest file (fieldNamesOf p.prMods) (givenAtOf p.prMods))

-- | Is this @#ASSERT@ an obligation, and if so, its lowering.
classify
  :: NormalizedUri -> ProveEnv -> Map SrcRange EvalDirectiveValue -> Map Unique [Safety.SafetyIssue]
  -> Set SrcRange -> Maybe SrcRange -> Expr Resolved -> Either Verdict Obligation
classify entryUri env outcomes safety dateCalls mr e = case outcome of
  Just (Assertion Holds) -> Left (Decided OHolds False "by evaluation: assertion satisfied")
  Just (Assertion Fails) -> Left (Decided OFails False "by evaluation: assertion failed")
  Just (Assertion a@(FailsBecause _)) -> Left (Decided OFails False ("by evaluation: " <> oneLine (prettyAssertionOutcome a)))
  -- a refusal is a designed outcome, exit 0, as under `l4 run`
  Just (Assertion (Refused r)) -> Left (Decided ORefused False ("by evaluation: refused: " <> oneLine (Text.unlines (prettyRefusal r))))
  -- An error that is not "waiting for an input" is the evaluator's answer
  -- whatever the assertion reads (R-V3: every other way of being stuck stays
  -- Errored), so it is not re-proved.
  -- A limit is not the evaluator's answer: it stopped before it had one
  -- (decided by Claude 2026-11-21, pending Meng's review: L2 extension, choice 2).
  Just (Assertion (Errored exc))
    | isLimitStop exc ->
        Left (Unknown ("the evaluator stopped at a limit before it could decide it: "
                       <> oneLine (Text.unlines (prettyEvalException exc))))
  Just (Assertion (Errored exc)) ->
    Left (Decided OError False ("not an obligation: the evaluator reports an error: "
                   <> oneLine (Text.unlines (prettyEvalException exc))))
  Just (Assertion _)
    | null reads' -> Left (Unknown "the evaluator could not decide it, and it reads no section GIVEN")
    | otherwise -> lowerChecked
  Just (Reduction _) -> Left (Unknown "the evaluator reported this #ASSERT as an #EVAL")
  Nothing -> Left (Unknown "the evaluator reported no result for this #ASSERT")
 where
  outcome = mr >>= \r -> Map.lookup r outcomes
  reads' = assumesReadBy env e
  lowerChecked = case lowerObligation env e of
    Left why -> Left (Unknown why)
    Right ob -> case (duplicateDeclarations ob.obCommands, refusalsIn ob <> importedBinders ob) of
      -- a duplicate binder is shadowed silently by the solver, so it is a
      -- defect in this command whatever the solver would answer
      (ds@(_ : _), _) -> Left (Defect ("the emitted script declares " <> Text.intercalate ", " ds <> " twice"))
      (_, why : _) -> Left (Unknown why)
      ([], []) -> Right ob
  -- The replay rebinds the entry module's ASSUMEs only, so a binder another
  -- module declares could not be given its model value: refuse it here
  -- rather than report the replay's failure as an encoding defect.
  importedBinders ob =
    [ "out of fragment: `" <> fv.fvName <> "` is a section GIVEN of an imported module"
    | fv <- ob.obFree, fv.fvUnique.moduleUri /= entryUri ]
  -- R-V4: analyzeSafety's clauses are side conditions where the lowering
  -- already encodes them as definedness (division, MODULO, a CONSIDER with no
  -- matching branch, and the TOTAL a caller inherits from one, and a REFUSE,
  -- which is a point where the question is not decided, and so is reported, from
  -- the replay, as unknown: 'EvRefused'), and named refusals otherwise. L6, a
  -- date or time built from a value that may not make
  -- one, is such a side condition for DATE_FROM_DMY, whose lowering is defined
  -- only where the call makes a date (the same clause for the TIME and DATETIME
  -- constructors, which the lowering refuses, stays a refusal): the issue is
  -- told by the range of the call, which is the range of a DATE_FROM_DMY of
  -- this file ('dateCalls'). Without this, no rule of this file that builds a
  -- date from a number could be proved at all.
  refusalsIn ob =
    [ "out of fragment: " <> plainIssue i
    | u <- Set.toList ob.obReached
    , i <- Map.findWithDefault [] u safety
    , i.safClause `notElem` ["L1", "L3", "L4", "TOTAL", "REFUSE"]
    , not (i.safClause == "L6" && maybe False (`Set.member` dateCalls) i.safRange)
    ]

-- | What the safety analysis found, in the words of a rule author. The analysis
-- names its clauses by code and its details by the evaluator's exceptions
-- (`L12`, `BlackholeForced`), which mean nothing to a reader of a report; the
-- analysis is shared and keeps those words, so the translation is made here.
-- A clause not listed already reads plainly (an I/O operation, a ledger read or
-- write, a REFUSE with its author's own sentence). The analysis is also used to
-- export a decision table, and some of its details name that export (L9, the
-- clock's) or an evaluator exception (L9, L11): those are put in words here too.
-- The test of every clause that this command can print is in
-- tests-cli/CliTest/Prove.hs ("says each clause it can refuse a rule by").
plainIssue :: Safety.SafetyIssue -> Text
plainIssue i = case i.safClause of
  "L5" -> "a square root, logarithm or inverse sine or cosine, which has no answer for some inputs"
  "L6" -> "a date or time built from a value that may not make one"
  "L7" -> "an equality between values that hold a function, which L4 cannot compare"
  "L8" -> "a conversion to text of a value that has no text form"
  "L12" -> "the local definitions of a WHERE or LET refer to each other in a circle, so none of them can be worked out"
  "TERMINATES" -> "a rule that calls itself, or another rule that calls it back, and cannot be shown to stop"
  "L9" -> "a question about the ledger over a period of time (EVER BETWEEN, ALWAYS BETWEEN, WHEN LAST, WHEN NEXT, VALUE AT), which can fail at run time"
  "L11" -> "a field read from a choice whose options do not all have that field, which fails for the options that lack it"
  "DETERMINISTIC" -> "reads the clock or the time zone, so its answer can differ from one day to the next"
  "PURE" | "UserError" `Text.isInfixOf` i.safDetail -> "a JSON decoding, which fails on text that is not valid JSON"
  _ -> i.safDetail

-- | 'Safety.analyzeSafety' over this module, with the checker's own
-- exhaustiveness warnings, extracted as @l4 export dmn@ extracts them.
safetyIssues :: ProveInput -> Map Unique [Safety.SafetyIssue]
safetyIssues tc =
  Safety.analyzeSafety
    Safety.MkSafetyInput
      { Safety.siMissingRanges =
          [ r | e@(TC.MkCheckErrorWithContext (TC.CheckWarning (TC.PatternMatchesMissing _ _)) _) <- tc.piInfos
              , Just r <- [rangeOf e] ]
      , Safety.siClauseMatrixRanges =
          [ r | e@(TC.MkCheckErrorWithContext (TC.CheckWarning (TC.PatternClausesMissing {})) _) <- tc.piInfos
              , Just r <- [rangeOf e] ]
      , Safety.siNonexhaustive = Safety.nonexhaustiveDecides decides
      , Safety.siEnumFields = Map.empty
      , Safety.siComponentTypes = Map.empty
      , Safety.siSubst = tc.piSubstitution
      , Safety.siUri = uri
      }
    (Safety.buildCallGraph decides (_foldNodeType (: []) tc.piModule) [])
    decides
 where
  decides = foldTopLevelDecides (: []) tc.piModule
  MkModule _ uri _ = tc.piModule

----------------------------------------------------------------------------
-- Solving, and the two-oracle check (R-V5)
----------------------------------------------------------------------------

scriptText :: Maybe SrcRange -> Obligation -> Text
scriptText mr ob =
  "; l4 prove: the negation of the #ASSERT at " <> maybe "?" prettySrcRange mr <> "\n"
    <> renderScript ob.obCommands

-- | The question whether the premises of the @#ASSERT@ here hold anywhere.
premisesScript :: Maybe SrcRange -> Obligation -> Text
premisesScript mr ob =
  "; l4 prove: whether the premises of the #ASSERT at " <> maybe "?" prettySrcRange mr <> " can hold\n"
    <> renderScript ob.obCommands

-- | The premises of an assertion that is an implication at its outermost
-- form: @p IMPLIES q@, or @IF p THEN q ELSE TRUE@. Nothing deeper is read: an
-- implication under an AND, or in the body of a rule the assertion calls, has
-- premises this does not see, and its proof's spot check reads as any other.
-- (Decided by Claude 2026-12-14, pending Meng's review: the outermost form
-- only, as the narrowest rule that covers the case reported.)
premisesOf :: Expr Resolved -> Maybe (Expr Resolved)
premisesOf = \case
  Implies _ p _ -> Just p
  App _ r [p, _] | getUnique r == impliesUnique -> Just p
  IfThenElse _ p _ els | isTrue els -> Just p
  _ -> Nothing
 where
  isTrue = \case
    App _ r [] -> getUnique r == trueUnique
    _ -> False

-- | What a solver's output says about an obligation.
data Reply
  = NoAnswer Text      -- ^ a timeout, a failure to start, @unknown@, and so on
  | Unreadable Text    -- ^ output that cannot be read: an encoding defect
  | GotUnsat
  | GotSat [SExpr]     -- ^ the @get-value@ pairs

-- | Read a solver's output. Strictness goes by the order asked, not by the
-- solver. The first solver asked, z3 unless @--solver@ says otherwise, is
-- read as strictly as z3 was before there was a second (smucclaw/l4-ide#1098):
-- output it cannot read is an encoding defect. A solver asked second is
-- asked only because the first gave no answer, so output from it that cannot
-- be read is no answer either, and never turns an unknown into a defect; only
-- its first expressions need parse, since what follows an @unsat@ is the
-- error a solver prints for the script's @get-value@. An answer from it that
-- the evaluator disagrees with is still a defect (decided by Claude
-- 2026-11-25, pending Meng's review).
readReply :: Bool -> Obligation -> Either Text Text -> Reply
readReply strict ob = \case
  Left why -> NoAnswer why
  Right txt ->
    let (exprs, stopped) = parseSExprsPrefix txt
        unreadable why later
          | strict = Unreadable why
          | otherwise = NoAnswer ("could not read its output: " <> later)
        shown = clip (oneLine txt)
    in case (stopped, exprs) of
      -- (what a solver prints about running out of memory never gets here:
      -- 'solverRun' reads standard output and standard error for it first)
      (Just perr, _) | strict -> Unreadable ("could not read the solver's output (" <> perr <> "): " <> oneLine txt)
      (_, answer : rest) -> case readCheckSat answer of
        Just CsUnsat -> GotUnsat
        Just CsUnknown -> NoAnswer (maybe "the solver said unknown" ("the solver said unknown; likely cause: " <>) ob.obNonLinear)
        Just CsSat -> case rest of
          (SList pairs : _) -> GotSat pairs
          _ -> unreadable ("the solver said sat but gave no values: " <> oneLine txt) ("it said sat but gave no values: " <> shown)
        Nothing -> unreadable ("unexpected solver output: " <> oneLine txt) shown
      (Nothing, []) -> unreadable "the solver printed nothing" "it printed nothing"
      (Just perr, []) -> unreadable perr ("(" <> perr <> ") " <> shown)
 where
  clip t = if Text.length t > 300 then Text.take 300 t <> " ..." else t

-- | What was proved in this run of the questions that are asked in parts, by the
-- solver and the script, with what the solver said it rests on: a rule that many
-- assertions reach is asked about once.
type Proofs = IORef (Map (Text, Text) [Text])

data InParts
  = ClaimOpen
  | Unreliable Text
    -- ^ it said something of a part that cannot be relied on, and what
  | ClaimOnly [Text] [Part]
    -- ^ the claim is proved, and it is open whether these always give a value (none
    -- of them, where it is what the assertion says itself)
  | AllProved [Text] [Part]
    -- ^ with what the solver said its answers rest on

-- | Ask one solver the two halves of a question apart. It has as long for all of
-- it as for the question whole. The claim is asked first: without it, the rest
-- says nothing of use.
askInParts :: ProveConfig -> Proofs -> Solver -> Obligation -> Apart -> IO InParts
askInParts cfg proofs solver ob parts = do
  start <- getMonotonicTime
  -- said something that cannot be relied on, and so is believed about none of them
  unreliable <- newIORef Nothing
  let settles q = Map.lookup (solver.solverName, q.partScript) <$> readIORef proofs >>= \case
        Just notes -> pure (Just notes)
        Nothing -> do
          now <- getMonotonicTime
          let left = fromIntegral cfg.pcTimeout - (now - start)
          if left <= 0 then pure Nothing else do
            out <- solver.solverRun (max 1 (ceiling left)) q.partScript
            case readReply False ob out of
              -- (no value is asked for: a sat is a plain no)
              _ | Right txt <- out, Just CsSat <- readCheckSat =<< listToMaybe (fst (parseSExprsPrefix txt)) -> pure Nothing
              GotUnsat -> do
                let notes = either (const []) answerNotes out
                modifyIORef' proofs (Map.insert (solver.solverName, q.partScript) notes)
                pure (Just notes)
              NoAnswer why | not (onlyGaveUp why) -> Nothing <$ writeIORef unreliable (Just why)
              _ -> pure Nothing
      proved q = q { partProved = True }
      -- the rules in order, each asked with what is known of those before it
      rules known done open said = \case
        [] -> pure (known, done, open, said)
        q : qs -> case q.rqAsk known of
          (Nothing, known', _) -> rules known' done open said qs
          (Just script, known', unproved) -> do
            let one = rulePart q script
            settles one >>= \case
              Just notes -> rules known' (proved one : done) open (notes : said) qs
              Nothing -> rules unproved (one : done) (q.rqRule : open) said qs
      claim = claimPart parts
      believed answer = maybe answer Unreliable <$> readIORef unreliable
  settles claim >>= \case
    Nothing -> believed ClaimOpen
    Just notes -> do
      (known, done, open, said) <- rules nothingKnown [proved claim] [] [notes] parts.apRules
      case existsPart parts known of
        Nothing -> believed (AllProved (counted (reverse said)) (reverse (filter (.partProved) done)))
        Just one -> settles one >>= \case
          -- (a rule that does not give a value for every input may give one
          -- wherever this assertion reads it, and then the last question says so)
          Just notes' -> believed (AllProved (counted (reverse (notes' : said))) (reverse (proved one : filter (.partProved) done)))
          Nothing -> believed (ClaimOnly (reverse open) (reverse (one : done)))
 where
  -- what was said of some of the questions is not said of the proof
  counted said =
    [ note <> (if n == total then "" else " (of " <> tshow n <> " of the " <> tshow total <> " questions)")
    | note <- nubOrd (concat said), let n = length (filter (note `elem`) said) ]
   where total = length said

-- | Is this the reason of a solver that had no answer, and not of one that said
-- something that cannot be relied on (it contradicted itself, or its own checker
-- rejected its proof)? The latter is not asked again in parts.
onlyGaveUp :: Text -> Bool
onlyGaveUp why = not (any (`Text.isPrefixOf` why) ["it said ", "it contradicted ", "could not read "] || "CERTIFICATE REJECTED" `Text.isInfixOf` why)

solve
  :: ProveConfig -> Proofs -> ProveInput -> Chain
  -> Maybe SrcRange -> Expr Resolved -> Obligation
  -> Maybe (Expr Resolved, Either Text Obligation)
  -> IO (Verdict, Asked)
solve cfg proofs tc chain mr e ob premises = do
  clock <- startClock cfg
  (v, a) <- solveIn clock cfg proofs tc chain mr e ob premises
  cut <- readIORef clock.clCut
  pure (v, a { askedCut = cut })

solveIn
  :: Clock -> ProveConfig -> Proofs -> ProveInput -> Chain
  -> Maybe SrcRange -> Expr Resolved -> Obligation
  -> Maybe (Expr Resolved, Either Text Obligation)
  -> IO (Verdict, Asked)
solveIn clock cfg proofs tc chain mr e ob premises = askSolver True chain.chFirst [] >>= \case
  -- No solver settled it, so L4 tries values of its own, the ones a proof is
  -- checked at. A point where the evaluator finds the assertion FALSE, or finds
  -- that it raises, is a counterexample whoever proposed it (R-V5). Trying them
  -- first would give another counterexample where a solver has one, and take time
  -- where it has a proof. Not after an `unsat`, whose check has tried them.
  (Unknown why, a) | fmap snd a.askedBy /= Just "unsat" -> join <$> orCut clock 0.5 "trying values" (trial sampled) >>= \case
    Just refuted -> pure (refuted, a
      { askedUnused = (\(by, said) -> (by, "it said " <> said <> ", but " <> why)) <$> a.askedBy
      , askedBy = Nothing
      , askedNotes = []
      })
    -- (a sat that cannot be used is an answer, and what it says is in the report)
    Nothing | isNothing a.askedBy, Right parts <- apart ob.obParts ->
                fromMaybe (Unknown why, a) <$> orCut clock 1 "asking it in parts" (inParts parts why a)
            | otherwise -> pure (Unknown why, a)
  settled -> pure settled
 where
  (kept, stoppedEarly) = withinBudget (samplePoints [ (fv, proofSamples ob fv.fvSort) | fv <- ob.obFree ])
  sampled = [ [ (fv, v.svExpr) | (fv, v) <- p ] | p <- kept ]

  -- The first point where the assertion fails. A refusal is no failure, and at
  -- the first point where the evaluator stops at a limit it is not asked again:
  -- that can take a long time, and as long at each of the others. The whole of it
  -- has as long as a solver has. A limit that it goes past ends it and not the run,
  -- which would take the other assertions' verdicts away; and in a run that has
  -- been stopped there is none.
  trial points = do
    stopped <- maybe (pure Nothing) readIORef cfg.pcEvalConfig.runStop
    started <- getMonotonicTime
    let go [] = pure Nothing
        go (p : ps) = do
          now <- getMonotonicTime
          let left = cfg.pcTimeout - floor (now - started)
              limited = cfg.pcEvalConfig { directiveSeconds = Just (maybe left (min left) cfg.pcEvalConfig.directiveSeconds) }
          if left < 1 then pure Nothing else do
            alone <- withRunStop limited
            evalExprIn alone tc e p >>= \case
              EvFalse -> fails p "the assertion is FALSE there"
              EvRaised msg -> fails p ("the assertion raises there: " <> msg)
              EvStopped _ -> pure Nothing
              _ -> go ps
    if isJust stopped then pure Nothing else go points
   where
    fails p what = pure (Just (Refuted (printedValues p) p ("found by trying values, not by a solver; the evaluator says that " <> what)))

  -- Then the claim, and that what it reads exists, are asked apart
  -- ("L4.Prove.Apart"), of each solver that gave no answer to the two together,
  -- which has as long again for all of it. Only where both are proved is the
  -- assertion, and the evaluator checks that proof as it does any. Where the claim
  -- is and the other is not, the verdict stays unknown, and says which is open.
  inParts parts why a = do
    found <- maybe (pure Nothing) (.scPeek) chain.chSecond
    let solvers = chain.chFirst : [ s | Just (Right s) <- [found] ]
    go (Unknown why, a) [ (s, w) | (n, w) <- a.askedNoAnswer, s <- solvers, s.solverName == n, onlyGaveUp w ]
   where
    go unsettled [] = pure unsettled
    go unsettled ((s, gaveUp) : ss) = askInParts cfg proofs s ob parts >>= \case
      ClaimOpen -> go unsettled ss
      Unreliable what -> go (Unknown (why <> "; asked in parts, " <> s.solverName <> " gave an answer that cannot be relied on: " <> what), a) ss
      ClaimOnly open asked -> go
        ( Unknown (why <> "; asked in parts, " <> s.solverName <> " settled one half: the claim holds wherever every value that it reads exists, but it is open whether they all do"
            <> (if null open then "" else " (" <> Text.intercalate ", " [ "`" <> r <> "`" | r <- open ] <> ")"))
        , a { askedParts = asked } ) ss
      AllProved notes asked -> do
        v <- sampleCheck
        pure (v, a { askedNoAnswer = filter ((/= s.solverName) . fst) a.askedNoAnswer
                   , askedBy = Just (s.solverName, "unsat")
                   , askedNotes = ("asked in parts (" <> tshow (length asked) <> " questions), since it was not settled whole: " <> gaveUp) : notes
                   , askedParts = asked })

  -- Ask one solver; on no answer, the next, with the same script and the
  -- whole --timeout. An obligation no solver answers is unknown for the
  -- first solver's reason, and the report adds the others'.
  askSolver isFirst solver gaveUp = do
    out <- putTo solver (scriptText mr ob)
    let answered said v = (v, Asked gaveUp (Just (solver.solverName, said)) Nothing (either (const []) answerNotes out) [] [])
    case readReply isFirst ob out of
      NoAnswer why -> next isFirst (gaveUp <> [(solver.solverName, why)])
      Unreadable why -> pure (answered "output that could not be read" (Defect why))
      GotUnsat -> answered "unsat" <$> sampleCheck
      GotSat pairs -> answered "sat" <$> replay pairs

  -- The whole --timeout, or half of what is left of the time for everything. (A
  -- solver that runs out of its half says so in its reason, "timeout after ...".)
  putTo solver script = case clock.clEnds of
    Nothing -> solver.solverRun cfg.pcTimeout script
    Just ends -> do
      now <- getMonotonicTime
      let has = min (fromIntegral cfg.pcTimeout) ((ends - now) / 2)
          late = if has < 0.1 then "timeout: there was no time left to ask it" else "timeout after " <> seconds has
      fromMaybe (Left late) <$> within clock 0.5 (solver.solverRun (max 1 (ceiling has)) script)

  -- to a tenth
  seconds :: Double -> Text
  seconds s = case (max 0 (round (s * 10)) :: Int) `divMod` 10 of
    (whole, 0) -> tshow whole <> "s"
    (whole, tenth) -> tshow whole <> "." <> tshow tenth <> "s"

  next wasFirst gaveUp = case chain.chSecond of
    Just sc | wasFirst -> sc.scGet >>= \case
      Right solver -> askSolver False solver gaveUp
      Left _ -> pure (noVerdict gaveUp)
    _ -> pure (noVerdict gaveUp)

  noVerdict gaveUp = (Unknown (maybe "no solver gave an answer" snd (listToMaybe gaveUp)), Asked gaveUp Nothing Nothing [] [] [])

  replay pairs = do
    let values = modelValues pairs
        lifted = liftModel ob values
    case lifted of
      -- a model that is not a real date is not a counterexample, and is not to
      -- be moved to the nearest date: the encoding promised there was none
      Left (ModelNotADate v) -> pure (Defect ("the solver's model holds a date that is not a date of the calendar: " <> v))
      Left (ModelUnreadable why) -> pure (Unknown why)
      Right binding -> do
        r <- evalAt binding
        let shown = printedValues binding
            typed = binding
            -- what the solver's own model says about the assertion: the script
            -- asks for the two parts of the negated assertion, and the
            -- evaluator has to give the same answer as they do
            said k = case Map.lookup k values of
              Just (Atom "true") -> Just True
              Just (Atom "false") -> Just False
              _ -> Nothing
            says = case (said "l4.defined", said "l4.goal") of
              (Just False, _) -> Just SaysRaises
              (Just True, Just False) -> Just SaysFalse
              (Just True, Just True) -> Just SaysHolds
              _ -> Nothing
            agrees want = maybe True (== want) says
            claim = case says of
              Just SaysRaises -> "raises"
              Just SaysHolds -> "holds"
              _ -> "is FALSE"
            mismatch what = Defect ("the solver says the assertion " <> claim <> " at " <> showBinding shown
                                    <> ", but the evaluator " <> what)
        pure case r of
          -- The assertion fails there, which is what a counterexample is. Where
          -- the solver reached the failure as a raise and L4 reaches it as
          -- FALSE, the encoding was stricter than L4, which cannot hide a
          -- failure, so it is a counterexample with a note. The one reason known
          -- is that a record is read whole, not field by field, once it is
          -- passed to a rule (a documented limit); where the script holds no
          -- record, the note does not say it is that, as a wrong reason would
          -- send a reader to look for a record that is not there.
          -- The reverse, the solver counting it defined where L4 raises, is
          -- an encoding too lenient, which could prove too much: a defect.
          -- (Decided by Claude 2026-12-04, pending Meng's review: this split of
          -- a disagreement into a refutation with a note and a defect.)
          EvFalse | Just SaysHolds <- says -> mismatch "says it is FALSE there"
                  | Just SaysRaises <- says ->
                      Refuted shown typed ("the evaluator agrees: the assertion is FALSE there (the solver counted it as raising: "
                        <> (if Map.null ob.obDatatypes
                              then "this command reads it more strictly than L4 does, which cannot hide a failure"
                              else "this command reads a record more strictly than L4 does, see the limits")
                        <> ")")
                  | otherwise -> Refuted shown typed "the evaluator agrees: the assertion is FALSE there"
          EvRaised msg | agrees SaysRaises -> Refuted shown typed ("the evaluator agrees: the assertion raises there: " <> msg)
                       | otherwise -> mismatch ("says it raises there: " <> msg)
          -- Where the solver counted the assertion as undefined, say so: it is
          -- the known case when a record is read whole there, and a bug in this
          -- command when it is not, and the row should let a reader tell which
          -- to look for.
          EvTrue | Just SaysRaises <- says ->
                     Defect ("the solver counted the assertion as undefined at " <> showBinding shown
                             <> ", but the evaluator says it holds there; where a record is read whole this is the known case in the limits, and otherwise a bug in this command")
                 | otherwise ->
                     Defect ("the solver says the assertion fails at " <> showBinding shown
                             <> ", but the evaluator says it holds there")
          -- A rule's own REFUSE, as the library's `YMD` has when its day, month and
          -- year make no date: the solver counted the assertion as undefined there,
          -- and the evaluator refuses. A refusal is a rule's designed answer, neither
          -- TRUE nor FALSE (R-V4), so it is not a counterexample; it is not a
          -- failure of the encoding either. The verdict is unknown, saying where, and
          -- is never proved: a proof is of what holds at every point. Where the
          -- solver said anything else about the point, the two disagree.
          -- (Decided by Claude 2026-12-18, pending Meng's review.)
          EvRefused msg
            | agrees SaysRaises ->
                Unknown ("the assertion is refused, not decided, at " <> showBinding shown
                         <> " (a refusal is a rule's own answer, neither TRUE nor FALSE, so it is not a counterexample): " <> msg)
            | otherwise -> mismatch ("refuses there: " <> msg)
          EvOther what -> Defect ("the solver says the assertion fails at " <> showBinding shown
                                  <> ", but the evaluator " <> what)
          EvStopped msg -> Unknown ("the solver says the assertion fails at " <> showBinding shown
                                    <> ", but the evaluator stopped at a limit there before it could say: " <> msg)

  -- unsat: the encoding says the assertion holds everywhere, so the evaluator
  -- must say TRUE at every point it is asked about. A point where it does not
  -- is an over-constrained encoding, which would otherwise prove everything.
  sampleCheck = do
    let usedCtors = IntSet.unions [ v.svCtors | p <- kept, (_, v) <- p ]
        unused = nubOrd [ n | (no, n) <- usable, not (IntSet.member no usedCtors) ]
    (checked, bad) <- firstBad 0 Nothing sampled
    case bad of
      -- Decided by Claude 2026-12-04, pending Meng's review: a proof the budget
      -- cut short stays proved, with the row saying so and naming what no point
      -- used, as for a constructor too large to build; the solver's proof
      -- stands, and the check is the spot check it is for every proof.
      Nothing | checked > 0 ->
        either id (Proved . Proof checked skipped (if stoppedEarly then Just unused else Nothing))
          <$> premisesCheck (take checked sampled)
      Nothing | not (null sampled) ->
        pure (Unknown "the solver proved it, but there was no time left for the evaluator to check the proof at any point")
      _ -> pure case bad of
        -- A proof the evaluator was never asked to check is not a proof: with no
        -- point to ask at, the check would pass with nothing to fail. A type has no
        -- sample value only when its smallest value is too large for the evaluator
        -- ('proofSampleValues'; a type with no value at all is refused earlier).
        Nothing ->
          Unknown ("the smallest value of the type of "
                   <> eachOf [ "`" <> fv.fvName <> "`" | fv <- ob.obFree, null (proofSampleValues ob fv.fvSort) ]
                   <> " is too large for the evaluator to check a proof against, so the proof was not checked")
        Just (shown, Right what) -> Defect ("the solver proved it, but at " <> showBinding shown <> " the evaluator " <> what)
        Just (shown, Left msg) -> Unknown ("the solver proved it, but at " <> showBinding shown
                                           <> " the evaluator stopped at a limit before it could check it: " <> msg)

  -- At how many of the points the premises hold, and, where at none, whether
  -- they hold anywhere: one more question, asked of the solvers in the order
  -- the obligation was. The answer qualifies the proof and never changes it:
  -- premises that hold nowhere make the assertion true everywhere, which is
  -- what the solver proved. Output from a solver that cannot be read is no
  -- answer here, whichever solver gave it, since no verdict rests on it.
  -- (Decided by Claude 2026-12-14, pending Meng's review: one question, only
  -- when no point meets the premises, and a top-level implication only.)
  --
  -- A solver's point where the premises hold is replayed, as a counterexample
  -- is (R-V5): the evaluator must agree that they hold there, and then the
  -- assertion is evaluated there too, so the claim is checked at one point
  -- where the premises hold. A disagreement either way is an encoding defect
  -- ('Left'), as for the obligation's own answer (decided by Claude 2026-12-14,
  -- pending Meng's review, on review of the first version).
  premisesCheck points = case premises of
    Nothing -> pure (Right NoPremises)
    Just (g, question) -> do
      -- (a count that the time for everything cut short would be untrue, so
      -- then nothing is said of the premises but that)
      counted <- fmap sequence (for points (\p -> within clock 1 (evalExprIn cfg.pcEvalConfig tc g p)))
      case (length . filter isTrue <$> counted, question) of
        (Nothing, _) -> Right NoPremises <$ cutShort clock premisesCut
        (Just held, _) | held > 0 -> pure (Right (PremisesMet held))
        (_, Left why) -> pure (Right (PremisesUnmet Nothing (ReachUnsettled ("the question could not be written: " <> why))))
        (_, Right gob) -> do
          let script = premisesScript mr gob
          fmap (PremisesUnmet (Just (cfg.pcDigest script))) <$> askPremises script g gob True chain.chFirst []
   where
    isTrue = \case EvTrue -> True; _ -> False

  askPremises script g gob isFirst solver gaveUp = do
    out <- putTo solver script
    case readReply False gob out of
      GotUnsat -> pure (Right (Unreachable solver.solverName (either (const []) answerNotes out)))
      GotSat pairs -> replayPremises solver.solverName g gob pairs
      NoAnswer why -> nextPremises script g gob isFirst (gaveUp <> [(solver.solverName, why)])
      Unreadable why -> nextPremises script g gob isFirst (gaveUp <> [(solver.solverName, why)])

  nextPremises script g gob wasFirst gaveUp = case chain.chSecond of
    Just sc | wasFirst -> sc.scGet >>= \case
      Right solver -> askPremises script g gob False solver gaveUp
      Left _ -> unsettled gaveUp
    _ -> unsettled gaveUp
   where
    unsettled gu = Right (openWhy gu) <$
      when (isJust clock.clEnds && any (("timeout" `Text.isPrefixOf`) . snd) gu) (cutShort clock premisesCut)
    openWhy gu = ReachUnsettled (Text.intercalate "; " [ n <> " gave no answer: " <> why | (n, why) <- gu ])

  replayPremises by g gob pairs = case liftModel gob (modelValues pairs) of
    Left (ModelNotADate v) -> pure (Left (Defect (by <> "'s model holds a date that is not a date of the calendar: " <> v)))
    Left (ModelUnreadable why) -> pure (Right (Reachable by [] (PointUnchecked why)))
    Right binding -> do
      let shown = showBinding (printedValues binding)
          stopped msg = PointUnchecked ("the evaluator stopped at a limit there: " <> msg)
      rg <- evalExprAt g binding
      case rg of
        EvTrue -> do
          -- the inputs the assertion reads and the premises do not take their
          -- first sample value
          let theirs = Set.fromList [ fv.fvUnique | fv <- gob.obFree ]
              rest = [ fv | fv <- ob.obFree, not (Set.member fv.fvUnique theirs) ]
              others = [ (fv, v.svExpr) | fv <- rest, v : _ <- [proofSamples ob fv.fvSort] ]
              point = binding <> others
              shownPoint = showBinding (printedValues point)
          if length others < length rest
            then pure (Right (Reachable by binding (PointUnchecked "an input the premises do not read has no value small enough to check")))
            else do
              ra <- evalExprAt e point
              pure case ra of
                EvTrue -> Right (Reachable by point PointAgreed)
                EvStopped msg -> Right (Reachable by point (stopped msg))
                EvFalse -> Left (Defect ("the solver proved it, but at " <> shownPoint <> ", where the premises hold, the evaluator says it is FALSE"))
                EvRaised msg -> Left (Defect ("the solver proved it, but at " <> shownPoint <> ", where the premises hold, the evaluator says it raises: " <> msg))
                EvRefused msg -> Left (Defect ("the solver proved it, but at " <> shownPoint <> ", where the premises hold, the evaluator refuses: " <> msg))
                EvOther what -> Left (Defect ("the solver proved it, but at " <> shownPoint <> ", where the premises hold, the evaluator " <> what))
        EvStopped msg -> pure (Right (Reachable by binding (stopped msg)))
        EvFalse -> pure (Left (Defect (by <> " says the premises hold at " <> shown <> ", but the evaluator says they are FALSE there")))
        EvRaised msg -> pure (Left (Defect (by <> " says the premises hold at " <> shown <> ", but the evaluator says they raise there: " <> msg)))
        EvRefused msg -> pure (Left (Defect (by <> " says the premises hold at " <> shown <> ", but the evaluator refuses there: " <> msg)))
        EvOther what -> pure (Left (Defect (by <> " says the premises hold at " <> shown <> ", but the evaluator " <> what)))

  -- the constructors left out of the check for size, named in the row
  skipped = nubOrd [ nameToText (getOriginal r) | fv <- ob.obFree, r <- tooLargeConstructors ob fv.fvSort ]

  -- every constructor the sorts of the inputs reach that a sample value can
  -- use, and those a set of points used
  usable = [ c | fv <- ob.obFree, c <- usableConstructorNumbers ob fv.fvSort ]

  -- The first point the evaluator disagrees at, after how many that it was
  -- asked at. A point it stopped at is not a disagreement, so the check goes on
  -- past it, and reports the first such point only when no later one disagrees.
  -- Where the time for everything runs out, the check is of the points before.
  firstBad :: Int -> Maybe ([(Text, Text)], Text) -> [[(FreeVar, Expr Resolved)]] -> IO (Int, Maybe ([(Text, Text)], Either Text Text))
  firstBad n stop [] = pure (n, fmap (fmap Left) stop)
  firstBad n stop (p : ps) = orCut clock 0.5 "checking the proof at every sample point" (evalExprIn cfg.pcEvalConfig tc e p) >>= \case
    Nothing -> pure (n, fmap (fmap Left) stop)
    Just r -> do
      let shown = printedValues p
          bad what = pure (n + 1, Just (shown, Right what))
      case r of
        EvTrue -> firstBad (n + 1) stop ps
        EvStopped msg -> firstBad (n + 1) (maybe (Just (shown, msg)) Just stop) ps
        EvFalse -> bad "says it is FALSE"
        EvRaised msg -> bad ("says it raises: " <> msg)
        EvRefused msg -> bad ("refuses: " <> msg)
        EvOther what -> bad what

  evalAt = evalExprAt e

  evalExprAt ex p = fromMaybe (EvStopped "there was no time left")
    <$> orCut clock 1 "checking the solver's answer" (evalExprIn cfg.pcEvalConfig tc ex p)

  premisesCut = "finding whether any input meets its premises"

-- | Bind each ASSUME to its value by replacing it with a definition at its
-- own address (as @l4 batch@ and the service do), then evaluate an expression
-- once against that module.
evalExprIn
  :: EvalConfig -> ProveInput -> Expr Resolved -> [(FreeVar, Expr Resolved)] -> IO EvalAt
evalExprIn evalConfig tc ex binding = do
    let byUnique = Map.fromList [ (fv.fvUnique, x) | (fv, x) <- binding ]
        bind (MkAssume _ tySig appForm@(MkAppForm _ r _ _) _ _) =
          case Map.lookup (getUnique r) byUnique of
            Nothing -> KeepAssume
            Just x -> ReplaceAssume (Decide emptyAnno (MkDecide emptyAnno tySig appForm x))
        bound = rewriteModuleAssumes bind tc.piModule
    res <- execEvalExprInContextOfModule evalConfig tc.piEntityInfo ex (tc.piImportEnv, bound)
    pure case res of
      Nothing -> EvOther "returned no result"
      Just d -> case d.result of
        Reduction (Reduced (MkNF (ValBool True))) -> EvTrue
        Reduction (Reduced (MkNF (ValBool False))) -> EvFalse
        Reduction (Reduced _) -> EvOther "returned a value that is not BOOLEAN"
        Reduction (ReducedErrored exc)
          | isLimitStop exc || isDepthStop exc -> EvStopped (oneLine (Text.unlines (prettyEvalException exc)))
          -- A defect of the evaluator, which the lowering cannot model and an
          -- assertion cannot be said to raise: only errors a rule's author can
          -- cause (dividing by zero, a CONSIDER with no branch) count as raising.
          -- DATE_FROM_DMY of a day, a month or a year that is not a whole number
          -- stops evaluation as a type error of the evaluator's, but it is the
          -- rule's author who can cause it, as 30 February is, and the lowering
          -- says the call is not defined there: it counts as raising
          | InternalEvalException (RuntimeTypeError msg) <- exc, "DATE_FROM_DMY expects integer" `Text.isPrefixOf` msg ->
              EvRaised msg
          | InternalEvalException _ <- exc ->
              EvOther ("hits an internal error there: " <> oneLine (Text.unlines (prettyEvalException exc)))
          | otherwise -> EvRaised (oneLine (Text.unlines (prettyEvalException exc)))
        Reduction (ReducedRefused r) -> EvRefused (oneLine (Text.unlines (prettyRefusal r)))
        Reduction (ReducedUndetermined _) -> EvOther "still cannot decide it there, so this command missed an input"
        Assertion _ -> EvOther "returned an assertion outcome for an expression"

-- | Whether the evaluator stopped at its limit of recursion depth, which it
-- reaches in the library's @Date@ at a month of about 500,000 (it evaluates
-- the rule that counts the days before a month by calling it once for each
-- month; 'L4.Prove.Lower' reads that rule in closed form, for every month). That is
-- the evaluator's limit and not an answer about the assertion, so the replay of
-- a point it stops at says so ('EvStopped': the verdict is unknown, never a
-- counterexample and never a defect), as it does for the budgets of 'isLimitStop'.
-- It is not a 'isLimitStop' stop of the evaluator's own, which @l4 coverage@ and
-- @l4 trace@ read, and this is the one place that reads it so.
-- (Decided by Claude 2026-12-18, pending Meng's review.)
isDepthStop :: EvalException -> Bool
isDepthStop = \case
  UserEvalException (StackOverflow _) -> True
  _ -> False

-- | A solver's @get-value@ pairs, by symbol without its bars.
modelValues :: [SExpr] -> Map Text SExpr
modelValues pairs = Map.fromList [ (unbar s, v) | SList [Atom s, v] <- pairs ]

unbar :: Text -> Text
unbar = Text.dropAround (== '|')

-- | A value of each input of an obligation, out of a solver's model.
liftModel :: Obligation -> Map Text SExpr -> Either ModelError [(FreeVar, Expr Resolved)]
liftModel ob values = for ob.obFree \fv -> case Map.lookup (unbar fv.fvSymbol) values of
  Nothing -> Left (ModelUnreadable ("the solver gave no value for " <> fv.fvName))
  Just v -> (fv,) <$> liftModelValue ob fv.fvSort v

-- | Values as the report prints them: exactly, so that they reproduce.
printedValues :: [(FreeVar, Expr Resolved)] -> [(Text, Text)]
printedValues binding = [ (fv.fvName, oneLine (prettyLayout (exactValue x))) | (fv, x) <- binding ]

-- | What the evaluator said at one point. 'EvStopped' is a limit (a count,
-- time or memory), which is not an answer about the assertion.
data EvalAt = EvTrue | EvFalse | EvRaised Text | EvRefused Text | EvOther Text | EvStopped Text

-- | What the solver's own values for the two parts of the assertion say about
-- its model: the assertion raises (it is not defined there), is FALSE
-- (defined, and its goal does not hold), or holds (which no model of the
-- negation can say).
data SolverSays = SaysRaises | SaysFalse | SaysHolds
  deriving stock (Eq)

-- | The proof check's points, 'pointLimit' at most: one for each row of
-- 'combineRows', a value of each input at its position in the row.
-- What the points hold, and what is and is not guaranteed of them, is written
-- at "L4.Prove.Sample", which also combines the fields of a record and so is
-- the one combiner of the check.
samplePoints :: [(FreeVar, [SampleValue])] -> [[(FreeVar, SampleValue)]]
samplePoints vars = [ zip (map fst vars) row | row <- combineValues pointLimit (map snd vars) ]

-- | The most points the check asks the evaluator at.
pointLimit :: Int
pointLimit = 64

-- | At most @limit@ points of the product of the sample sets: all of it when it
-- is that small, otherwise a deterministic spread across it. `l4 coverage` and
-- the Catala witness gate take their points from here, and their goldens must
-- not move, so it keeps the rule and the order it always had; the proof check
-- does not use it ('samplePoints' combines by "L4.Prove.Sample").
samplePointsUpTo :: Integer -> [(FreeVar, [Expr Resolved])] -> [[(FreeVar, Expr Resolved)]]
samplePointsUpTo limit vars
  | any (null . snd) vars = []
  | total <= limit = [ pick (mixedRadix k) | k <- [0 .. total - 1] ]
  | otherwise = nubOrdOn (map (prettyLayout . snd)) [ pick (spread k) | k <- [0 .. limit - 1] ]
 where
  sizes = [ toInteger (length xs) | (_, xs) <- vars ]
  total = product sizes
  pick ixs = [ (fv, xs !! fromInteger i) | ((fv, xs), i) <- zip vars ixs ]
  mixedRadix k = snd (mapAccumL (\q n -> (q `div` n, q `mod` n)) k sizes)
  spread k = [ (k * 7919 + toInteger j * 104729 + (k * k * 31)) `mod` n | (j, n) <- zip [0 :: Int ..] sizes ]

-- | The points up to the one that takes the parts handed to the evaluator past
-- 'sampleBudget', and whether some were left out. The evaluator takes time in
-- proportion to what it is given: for two records eighteen levels deep, two
-- fields at each level, 64 points took 16.8 s and one point 1.3 s. A check at a
-- few points of a huge record is what the budget leaves.
--
-- Past the budget a point is kept only if it is the first to use some
-- constructor, and small: its parts, with those of every other point kept past
-- the budget, come to at most 'extraBudget'. So the budget never costs a choice
-- an option that is cheap to try (a choice whose first option holds a record of
-- two hundred thousand parts and whose second is a number: the second is still
-- tried), and still bounds what the check costs: a choice of sixteen options,
-- each a record of four hundred thousand parts, is checked at three points, not
-- sixteen. The points are never printed or walked: their sizes and constructors
-- come with the values.
-- (Decided by Claude 2026-12-04, pending Meng's review: the budget, the small
-- extra for a point that first uses a constructor, and its size.)
withinBudget :: [[(FreeVar, SampleValue)]] -> ([[(FreeVar, SampleValue)]], Bool)
withinBudget pts = (kept, length kept < length pts)
 where
  kept = go 0 0 IntSet.empty pts
  go :: Int -> Int -> IntSet.IntSet -> [[(FreeVar, SampleValue)]] -> [[(FreeVar, SampleValue)]]
  go _ _ _ [] = []
  go used extra seen (p : ps)
    | used < sampleBudget = keep used extra
    | not (IntSet.null (IntSet.difference ctors seen)), extra + size <= extraBudget = keep used (extra + size)
    | otherwise = go used extra seen ps
   where
    size = sum [ v.svSize | (_, v) <- p ]
    ctors = IntSet.unions [ v.svCtors | (_, v) <- p ]
    keep u e = p : go (u + size) e (IntSet.union seen ctors) ps

-- | The most parts, in all the points of one proof's check, that the evaluator
-- is given before the check stops adding points.
sampleBudget :: Int
sampleBudget = 1000000

-- | The parts that points kept past 'sampleBudget', for using a constructor no
-- earlier point used, may come to in all.
extraBudget :: Int
extraBudget = 100000

-- | "@x@", "each of @x@ and @y@", "each of @x@, @y@ and @z@".
eachOf :: [Text] -> Text
eachOf names = case reverse names of
  [] -> ""
  [one] -> one
  final : revInit -> "each of " <> Text.intercalate ", " (reverse revInit) <> " and " <> final

showBinding :: [(Text, Text)] -> Text
showBinding xs = Text.intercalate ", " [ n <> " = " <> v | (n, v) <- xs ]

oneLine :: Text -> Text
oneLine = Text.unwords . Text.words

----------------------------------------------------------------------------
-- The report
----------------------------------------------------------------------------

-- | The report's last lines about the solvers: the first one's version, as
-- before there was a second, and a line about the second only when an
-- obligation reached it, so that a run the first solver answers throughout
-- reads exactly as it did (decided by Claude 2026-11-25, pending Meng's
-- review). Last, once, a line where a claim stayed unknown because z3 ran
-- out of time on it, and that z3 is older than the pinned one ('olderZ3Line').
solverFooter :: [Row] -> Chain -> IO [Text]
solverFooter rows chain = do
  let reached = length [ () | r <- rows, Just a <- [r.rowAsked], not (null a.askedNoAnswer) ]
      firstName = chain.chFirst.solverName
      obligations n = tshow n <> " obligation" <> (if n == 1 then "" else "s")
  secondLines <- case chain.chSecond of
    Just sc | reached > 0 -> flip fmap sc.scPeek \case
      Just (Right s) ->
        [ "second solver: " <> s.solverVersion <> ", asked where " <> firstName <> " gave no answer: " <> obligations reached ]
      Just (Left why) ->
        [ "second solver: " <> why <> ", so " <> obligations reached <> " " <> firstName <> " gave no answer to "
            <> (if reached == 1 then "was" else "were") <> " not retried" ]
      Nothing -> []
    _ -> pure []
  -- the z3 of the chain, if one was started; only asked for where it was
  z3 <- if not z3TimedOut then pure Nothing else do
    other <- maybe (pure Nothing) (.scPeek) chain.chSecond
    pure (find ((== "z3") . (.solverName)) (chain.chFirst : [ s | Just (Right s) <- [other] ]))
  pure (("solver: " <> chain.chFirst.solverVersion) : secondLines
        <> maybeToList (z3 >>= olderZ3Line pinnedZ3 . (.solverVersion)))
 where
  -- by the record of who gave no answer and why, as 'askPremises' reads it
  z3TimedOut = or
    [ True
    | r <- rows, Unknown _ <- [r.rowResult], Just a <- [r.rowAsked]
    , (name, why) <- a.askedNoAnswer, name == "z3", "timeout after " `Text.isPrefixOf` why
    ]

render :: FilePath -> [Row] -> Int -> [Text] -> [Text] -> Text
render file rows refusedCount crossNames solverLines =
  Text.unlines $
    [ "l4 prove: " <> Text.pack file ]
    <> concatMap renderRow rows
    <> [ coverage
       , "not attempted: well-definedness obligations that no #ASSERT asks for"
           <> "; #ASSERTs in imported files"
           <> (if refusedCount > 0 then "; " <> tshow refusedCount <> " #ASSERT REFUSED" else "")
           <> (if null crossNames then ""
               else "; imported rules followed without the safety check, which reads only this file (" <> Text.intercalate ", " (map quote crossNames) <> ")")
       ]
    <> solverLines
 where
  renderRow r = verdictLines r <> map ("      " <>) (attributionNotes r)
  verdictLines r = case r.rowResult of
    Proved p -> [ line "proved " <> "  (" <> proofNotes p <> ")" ]
    Refuted cex _ said ->
      [ line "refuted"
      , "      counterexample: " <> showBinding cex
      , "      " <> said ]
    Unknown why -> [ line "unknown", "      " <> why ]
    Defect why -> [ line "ENCODING DEFECT", "      " <> why ]
    Decided _ _ what -> [ line "decided", "      " <> what ]
   where
    line verdict = "  " <> verdict <> "  " <> maybe "?" prettySrcRange r.rowRange <> "  #ASSERT " <> r.rowText
  coverage =
    "coverage: " <> tshow (length rows) <> " #ASSERT: "
      <> tshow decided <> " decided by evaluation" <> (if decidedVacuous > 0 then " (" <> tshow decidedVacuous <> " vacuous)" else "")
      <> ", not re-proved; "
      <> tshow sent <> " obligation" <> plural sent <> ": "
      <> tshow proved <> " proved" <> (if vacuousCount > 0 then " (" <> tshow vacuousCount <> " vacuous)" else "")
      <> ", " <> tshow refuted <> " refuted, " <> tshow unknown <> " unknown"
      <> (if defects > 0 then ", " <> tshow defects <> " ENCODING DEFECT" else "")
  decided = count \case Decided {} -> True; _ -> False
  decidedVacuous = count \case Decided _ True _ -> True; _ -> False
  proved  = count \case Proved _ -> True; _ -> False
  vacuousCount = count isVacuous
  refuted = count \case Refuted _ _ _ -> True; _ -> False
  unknown = count \case Unknown _ -> True; _ -> False
  defects = count \case Defect _ -> True; _ -> False
  sent = proved + refuted + unknown + defects
  count p = length (filter (p . (.rowResult)) rows)
  plural n = if n == 1 then "" else "s"
  quote t = "`" <> t <> "`"

-- | What the report says of a row beside its verdict, position and text, for a
-- front end that lays it out in its own way: the same words, in the same order.
rowNotes :: Row -> [Text]
rowNotes r = notes <> attributionNotes r
 where
  notes = case r.rowResult of
    Proved p -> [ proofNotes p ]
    Refuted cex _ said -> [ "counterexample: " <> showBinding cex, said ]
    Unknown why -> [ why ]
    Defect why -> [ why ]
    Decided _ _ what -> [ what ]

-- | What the evaluator's spot check of a proof found, and what it could not try.
proofNotes :: Proof -> Text
proofNotes p = spotCheck
  <> (if null p.pfSkipped then ""
      else "; no value built with " <> Text.intercalate ", " (map quote p.pfSkipped) <> " was small enough to check")
  <> (case p.pfStopped of
        Nothing -> ""
        Just unused ->
          "; it stopped adding points when the values given to the evaluator came to a million parts"
            <> (if null unused then "" else ", and no point used " <> Text.intercalate ", " (map quote unused)))
 where
  -- What the spot check of a proof establishes. Where the assertion has
  -- premises and no point met them, the evaluator was never asked about the
  -- conclusion, so the row does not say that it agreed.
  spotCheck = case p.pfPremises of
    NoPremises -> agreed
    PremisesMet k -> agreed <> ", " <> tshow k <> " of them where the premises hold"
    PremisesUnmet _ (Unreachable by _) ->
      "vacuous: no input satisfies the premises, " <> by <> " found; none of the "
        <> tshow p.pfPoints <> " sample point" <> plural p.pfPoints <> " met them"
    PremisesUnmet _ (Reachable by point PointAgreed) ->
      "the spot check reached no point where the premises hold: none of the " <> tshow p.pfPoints
        <> " sample point" <> plural p.pfPoints <> " met them; " <> by <> " found one that does, at "
        <> showBinding (printedValues point) <> ", and the evaluator agreed there, so the claim was checked at one point where the premises hold"
    PremisesUnmet _ (Reachable by _ (PointUnchecked why)) ->
      "the spot check reached no point where the premises hold: none of the " <> tshow p.pfPoints
        <> " sample point" <> plural p.pfPoints <> " met them; " <> by <> " found that some input does, but the claim was not checked there: " <> why
    PremisesUnmet _ (ReachUnsettled why) ->
      "the spot check reached no point where the premises hold: none of the " <> tshow p.pfPoints
        <> " sample point" <> plural p.pfPoints <> " met them, and whether any input does is not known: " <> why
  agreed = "the evaluator agreed at " <> tshow p.pfPoints <> " sample point" <> plural p.pfPoints
  plural n = if n == 1 then "" else "s"
  quote t = "`" <> t <> "`"

-- | Which solver answered, when it was not the first asked; or, when none
-- did, the reasons of all but the first, whose reason is the verdict's, or of
-- all where a trial of values settled it. And what the solver said its answer
-- rests on.
attributionNotes :: Row -> [Text]
attributionNotes r = maybe [] attribution r.rowAsked
  <> [ "on the premises: " <> note | note <- premisesNotes r.rowResult ]
 where
  attribution a = case (a.askedNoAnswer, a.askedBy) of
    ([], Just _) -> a.askedNotes
    (gaveUp, Just (by, said)) ->
      ( lead by said <> " after "
          <> Text.intercalate "; " [ n <> " gave no answer: " <> why | (n, why) <- gaveUp ] )
        : a.askedNotes
    (gaveUp, Nothing) | Refuted {} <- r.rowResult ->
      [ n <> " gave no answer: " <> why | (n, why) <- gaveUp ] <> [ n <> " did not settle it: " <> why | Just (n, why) <- [a.askedUnused] ]
    ([], Nothing) -> a.askedNotes
    (_ : later, Nothing) -> [ n <> ", asked next, gave no answer either: " <> why | (n, why) <- later ]
  -- An answer that leaves the verdict unknown (a model the evaluator cannot
  -- be given, or a limit it stopped at) settled nothing, so the row says
  -- what the solver said, and the line above it why that is no verdict.
  lead by said = case r.rowResult of
    Proved _ -> "proved by " <> by
    Refuted _ _ _ -> "refuted by " <> by
    Unknown _ -> by <> " said " <> said
    _ -> "answered by " <> by

exitFor :: [Row] -> ExitCode
exitFor rows
  | has \case Defect _ -> True; _ -> False = ExitFailure 4
  | has \case Refuted _ _ _ -> True; _ -> False = ExitFailure 2
  -- an #ASSERT the evaluator itself found FALSE, or that raised, fails the
  -- file as a refutation does, so `l4 prove f && deploy` cannot pass it
  | has \case Decided o _ _ -> outcomeFails o; _ -> False = ExitFailure 2
  | has \case Unknown _ -> True; _ -> False = ExitFailure 3
  | otherwise = ExitSuccess
 where
  has p = any (p . (.rowResult)) rows

-- | A proof whose premises no input satisfies.
isVacuous :: Verdict -> Bool
isVacuous = \case
  Proved p | PremisesUnmet _ (Unreachable _ _) <- p.pfPremises -> True
  _ -> False

-- | What a solver said its answer about the premises of a vacuous proof rests on.
premisesNotes :: Verdict -> [Text]
premisesNotes = \case
  Proved p | PremisesUnmet _ (Unreachable _ notes) <- p.pfPremises -> notes
  _ -> []

-- | An assertion that holds only because its premises never do: a vacuous
-- proof, or an assertion the evaluator found TRUE whose premises it found FALSE.
holdsVacuously :: Verdict -> Bool
holdsVacuously = \case
  Decided _ v _ -> v
  v -> isVacuous v

tshow :: Show a => a -> Text
tshow = Text.pack . show

----------------------------------------------------------------------------
-- The JSON records (--json)
----------------------------------------------------------------------------

-- | The names of each constructor's fields, so that a counterexample's record
-- reads by field.
fieldNamesOf :: [Module Resolved] -> Map Unique [Text]
fieldNamesOf mods = Map.fromList
  [ (getUnique c, [ nameToText (getOriginal f) | MkTypedName _ f _ _ _ <- fs ])
  | m <- mods
  , MkDeclare _ _ (MkAppForm _ t _ _) td <- _foldNodeType (: []) m
  , (c, fs) <- case td of
      RecordDecl _ mc fs -> [(fromMaybe t mc, fs)]
      EnumDecl _ cds -> [ (c, fs) | MkConDecl _ c fs <- cds ]
      _ -> []
  ]

-- | One @#ASSERT@ as a JSON object. The schema is documented in
-- doc/concepts/reviewing/proving-assertions.md ("Machine-readable output");
-- a change here is a change there.
rowJson :: (Text -> Text) -> FilePath -> Map Unique [Text] -> Map Unique SrcRange -> Row -> Aeson.Value
rowJson digest file fields givenAt r = Aeson.object $
  -- only where there are any, so that a record of z3's or cvc5's is as it was
  [ "solver_notes" .= a.askedNotes | Just a <- [r.rowAsked], not (null a.askedNotes) ] <>
  [ "file" .= file
  , "line" .= fmap (\rg -> rg.start.line) r.rowRange
  , "column" .= fmap (\rg -> rg.start.column) r.rowRange
  , "end_line" .= fmap (\rg -> rg.end.line) r.rowRange
  , "end_column" .= fmap (\rg -> rg.end.column) r.rowRange
  , "assert" .= r.rowText
  , "verdict" .= verdict
  , "solver" .= (r.rowAsked >>= \a -> fst <$> a.askedBy)
  , "no_answer" .= [ Aeson.object ["solver" .= n, "reason" .= why] | Just a <- [r.rowAsked], (n, why) <- a.askedNoAnswer <> maybeToList a.askedUnused ]
  , "witness" .= case r.rowResult of
      Refuted _ typed _ -> Just (pointJson typed)
      _ -> Nothing
  , "reason" .= reason
  , "fails" .= case r.rowResult of
      Decided o _ _ -> Just (outcomeFails o)
      _ -> Nothing
  , "vacuous" .= holdsVacuously r.rowResult
  , "spot_check" .= case r.rowResult of
      Proved p -> Just (Aeson.object
        [ "sampled" .= p.pfPoints
        , "guard_satisfied" .= case p.pfPremises of
            NoPremises -> Nothing
            PremisesMet k -> Just k
            PremisesUnmet _ _ -> Just 0
        , "agreed" .= p.pfPoints
        ])
      _ -> Nothing
  , "premises" .= case r.rowResult of
      Proved p -> case p.pfPremises of
        NoPremises -> Nothing
        PremisesMet _ -> Just (premisesJson (Just True) Nothing Nothing Nothing Nothing Nothing)
        PremisesUnmet sha (Unreachable by _) -> Just (premisesJson (Just False) (Just by) sha Nothing Nothing Nothing)
        PremisesUnmet sha (Reachable by point PointAgreed) ->
          Just (premisesJson (Just True) (Just by) sha Nothing (Just point) (Just True))
        PremisesUnmet sha (Reachable by point (PointUnchecked why)) ->
          Just (premisesJson (Just True) (Just by) sha (Just why) (if null point then Nothing else Just point) (Just False))
        PremisesUnmet sha (ReachUnsettled why) -> Just (premisesJson Nothing Nothing sha (Just why) Nothing Nothing)
      _ -> Nothing
  , "smt_sha256" .= r.rowScript
  , "parts" .= case maybe [] (.askedParts) r.rowAsked of
      [] -> Nothing
      ps -> Just [ Aeson.object ["about" .= q.partAbout, "smt_sha256" .= digest q.partScript, "proved" .= q.partProved] | q <- ps ]
  ]
 where
  verdict :: Text
  verdict = case r.rowResult of
    v@(Proved _) | isVacuous v -> "vacuous"
    Proved _ -> "proved"
    Refuted {} -> "refuted"
    Unknown _ -> "unknown"
    Defect _ -> "encoding defect"
    Decided {} -> "decided"
  reason :: Maybe Text
  reason = case r.rowResult of
    v@(Proved _) | isVacuous v -> Just "no input satisfies the premises"
    Proved _ -> Nothing
    Refuted _ _ said -> Just said
    Unknown why -> Just why
    Defect why -> Just why
    Decided _ _ what -> Just what
  premisesJson
    :: Maybe Bool -> Maybe Text -> Maybe Text -> Maybe Text -> Maybe [(FreeVar, Expr Resolved)] -> Maybe Bool -> Aeson.Value
  premisesJson satisfiable by sha why point checked = Aeson.object $
    [ "solver_notes" .= notes | let notes = premisesNotes r.rowResult, not (null notes) ] <>
    [ "satisfiable" .= satisfiable, "solver" .= by, "smt_sha256" .= sha, "reason" .= why
    , "witness" .= fmap pointJson point, "checked" .= checked ]
  -- Inputs in the report's order, each with what tells apart two of one
  -- name (a section GIVEN of each of two sections, say): the name the
  -- solver knew it by, and where it is declared.
  pointJson :: [(FreeVar, Expr Resolved)] -> Aeson.Value
  pointJson point = Aeson.toJSON
    [ Aeson.object
        [ "name" .= fv.fvName
        , "symbol" .= fv.fvSymbol
        , "line" .= fmap (\rg -> rg.start.line) at
        , "column" .= fmap (\rg -> rg.start.column) at
        , "value" .= valueJson fields x
        ]
    | (fv, x) <- point, let at = Map.lookup fv.fvUnique givenAt ]

-- | Where each module-level ASSUME (a section GIVEN among them) is declared.
givenAtOf :: [Module Resolved] -> Map Unique SrcRange
givenAtOf mods = Map.fromList
  [ (getUnique r, rg)
  | m <- mods, MkAssume _ _ (MkAppForm _ r _ _) _ _ <- _foldNodeType (: []) m, Just rg <- [rangeOf r] ]

-- | A value of a counterexample: a BOOLEAN as itself, a NUMBER as an exact
-- fraction in lowest terms, and a record or a choice by its constructor, with
-- its fields by name. Its input is what 'liftModelValue' or a sample value
-- builds: a numeric literal, TRUE, FALSE, or a constructor applied to one
-- such value per field. The two fallbacks below are not reached by those; they
-- keep the function total (fields by position where the names are not known,
-- and the printed source of anything else) rather than fail on a value that a
-- later change to the model reader might build.
valueJson :: Map Unique [Text] -> Expr Resolved -> Aeson.Value
valueJson fields = go
 where
  go = \case
    Lit _ (NumericLit _ q) -> Aeson.object ["num" .= numerator q, "den" .= denominator q]
    App _ c []
      | getUnique c == trueUnique -> Aeson.Bool True
      | getUnique c == falseUnique -> Aeson.Bool False
    -- a date: its day, month and year, each a whole number (the solver's and
    -- the check's dates are always built so)
    App _ c [d, m, y] | getUnique c == dateFromDMYUnique ->
      Aeson.object [ "date" .= Aeson.object [ "day" .= whole d, "month" .= whole m, "year" .= whole y ] ]
    App _ c args -> Aeson.object
      ( ("constructor" .= nameToText (getOriginal c))
      : [ "fields" .= case Map.lookup (getUnique c) fields of
            Just ns | length ns == length args -> Aeson.object [ Key.fromText n .= go a | (n, a) <- zip ns args ]
            _ -> Aeson.toJSON (map go args)
        | not (null args) ]
      )
    other -> Aeson.String (oneLine (prettyLayout other))
  whole = \case
    Lit _ (NumericLit _ q) | denominator q == 1 -> Aeson.toJSON (numerator q)
    other -> go other
