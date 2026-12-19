{-# LANGUAGE PatternSynonyms #-}
-- | Decide, with an SMT solver, the @#ASSERT@s the evaluator
-- cannot.
--
-- An @#ASSERT@ that reads an @ASSUME@ is a statement about every value of it,
-- so evaluation, which needs a value, cannot be relied on to decide it: @l4
-- run@ usually stops with "assertion could not be evaluated ... it is an
-- assumed term" (an @EvalException@ of kind 'Stuck'), and sometimes answers
-- TRUE or FALSE from the value it does not have.
-- This module lowers each such assertion to SMT-LIB2 ("L4.Prove.Lower"),
-- asks a solver whether its negation has a solution, and reports one of
-- three verdicts:
--
-- [@proved@] the negation is unsatisfiable: the assertion holds for every
--   value of what it reads, within the fragment.
-- [@refuted@] the solver found values at which it does not hold, and the
--   evaluator, run at those values, agrees.
-- [@unknown@] with its reason: out of fragment, a timeout, a stop of the
--   evaluator at a limit, or the solver's own @unknown@.
--
-- and, outside the three, @ENCODING DEFECT@: the solver and the evaluator
-- disagree. That is a bug in this prover, and it is reported as one rather
-- than resolved in either oracle's favour: on @sat@, a model at which the
-- evaluator says the assertion holds, or is still stuck on an @ASSUME@ the
-- lowering did not give a value; on @unsat@, a sample point at which it does
-- not hold.
--
-- The solver is a subprocess reading SMT-LIB2 text, never a library:
-- @Z3_EXE@ if set, else the z3 shipped beside the program, else @z3@ on
-- @PATH@. A missing solver is a named failure, because the verdicts were the
-- thing asked for.
--
-- Where z3 gives no answer (a timeout, a crash, running out of memory, or its
-- own @unknown@), cvc5 is given the same script, if it is installed:
-- @CVC5_EXE@ if set, else @cvc5@ on @PATH@. A z3 that answers with output it
-- cannot read is an encoding defect, and cvc5 is not asked. cvc5's answers
-- are checked by the evaluator as z3's are; without it, the run is z3's
-- alone. The @solvers@ of 'ProveConfig' choose the solvers and their order:
-- the @l4/prove@ request's own, or none given (z3, then cvc5) for a hover and
-- for the Inspector.
--
-- Each evaluation, of a counterexample or at one of the up to 64 sample points
-- of a proof's check, is given the @timeout@ of 'ProveConfig' in seconds (the
-- @l4/prove@ request's, two for a hover, five for the Inspector): one that
-- does not finish, or stops at a limit, is not an answer about the assertion.
-- The evaluator runs in safe mode, so @FETCH@ and @POST@ make no request.
--
--
-- This module is the engine and its two reports, JSON and text, of the
-- language server's @l4/prove@ request, its hover verdict and its Inspector.
-- In this tree the @l4 prove@ command does not use it: the command has its own
-- implementation, in @jl4/app/L4/Cli/Prove.hs@, and the two can give different
-- reports on one file (D1 of the sync of @main@ into @unstable@,
-- legalese/l4-ide#1121).
module LSP.L4.Analysis.Prove
  ( ProveConfig (..)
  , defaultProveConfig
  , ProveInputs (..)
  , loadProveInputs
  , Lowered
  , lowerAssertions
  , obligationsOf
  , scriptText
  , ProveReport (..)
  , proveModule
  , proveStatus
  , proveJson
  , proveText
    -- * One assertion, for the editor
  , hoverProveConfig
  , trackedProveConfig
  , hasAssertion
  , ProofCache
  , newProofCache
  , proveOne
  , Verdict
  , Asked
  , verdictWord
  , proofNote
  , hoverText
  ) where

import Base
import qualified Base.Text as Text
import qualified Data.Aeson as Aeson
import qualified Data.Aeson.Key as Key
import Data.Char (isAlphaNum, toUpper)
import Data.Either (isRight)
import qualified Data.IntSet as IntSet
import qualified Data.Map.Strict as Map
import qualified Data.Set as Set
import System.Exit (ExitCode (..))
import System.Timeout (timeout)

import Development.IDE.Graph (Action)
import qualified LSP.Core.Shake as Shake
import qualified LSP.L4.Rules as Rules

import L4.Annotation (emptyAnno, rangeOf)
import L4.Evaluate.ValueLazy (Environment, NF (..), Term (..), Value (ValAssumed))
import L4.EvaluateLazy.Machine (pattern ValBool)
import L4.EvaluateLazy
  ( AssertionOutcome (..)
  , EvalConfig (..)
  , EvalDirectiveResult (..)
  , EvalDirectiveValue (..)
  , ReductionOutcome (..)
  , execEvalExprInContextOfModule
  , prettyAssertionOutcome
  )
import L4.EvaluateLazy.Exceptions (EvalException (..), InternalEvalException (..), UserEvalException (..), isLimitStop, prettyEvalException, prettyRefusal)
import L4.Parser.SrcSpan (SrcPos (..), SrcRange (..), prettySrcRange)
import L4.Export (AssumeRewrite (..), rewriteModuleAssumes)
import L4.Print (prettyLayout)
import L4.Prove.Lower
import L4.Prove.Sample (combineValues)
import L4.Prove.Smt
import qualified L4.Safety as Safety
import L4.Syntax
import qualified L4.TypeCheck as TC
import L4.TypeCheck.Environment (dateFromDMYUnique)

import LSP.L4.Analysis.Report
import LSP.L4.Analysis.Solver

----------------------------------------------------------------------------
-- Configuration, inputs and a run
----------------------------------------------------------------------------

data ProveConfig = ProveConfig
  { timeout :: Int
    -- ^ seconds for each solver, and each evaluator check, per obligation
  , solvers :: [SolverKind]
    -- ^ the solvers to ask, in order; empty for z3, then cvc5 if installed
  , surface :: Surface
  }

defaultProveConfig :: Surface -> ProveConfig
defaultProveConfig s = ProveConfig
  { timeout = 10
  , solvers = []
  , surface = s
  }

-- | What a run reads: the checked module, its directives' results, the
-- environment its imports evaluate to, the evaluator's configuration (safe
-- mode is the caller's to set), and the text that was checked.
data ProveInputs = ProveInputs
  { evalConfig  :: EvalConfig
  , checked     :: Rules.TypeCheckResult
  , evaluations :: [EvalDirectiveResult]
  , importEnv   :: Environment
  , source      :: Maybe Text
  }

-- | The checked module, its directives' results and its imports'
-- environment. The imports of a file that did not check cannot be asked
-- for: the rule behind them fails, and takes the run with it. A file whose
-- imports did not all check is not evaluated either, so that what the caller
-- shows is their errors, not "could not be evaluated" for every #ASSERT.
loadProveInputs :: NormalizedUri -> Action (Maybe Rules.TypeCheckResult, Maybe [EvalDirectiveResult], Environment)
loadProveInputs uri = do
  mtc <- Shake.use Rules.SuccessfulTypeCheck uri
  case mtc of
    Just tc | tc.success && tc.importsOk -> do
      meval <- Shake.use Rules.EvaluateLazy uri
      imports <- Rules.dependencyImports uri
      deps <- catMaybes <$> Shake.uses Rules.GetLazyEvaluationDependenciesFile (map (.moduleUri) imports)
      pure (mtc, meval, mconcat (map fst deps))
    _ -> pure (mtc, Nothing, mempty)

-- | Each @#ASSERT@ of the module, with the evaluator's verdict where it is the
-- evaluator's to give, and the obligation where it is a solver's.
type Lowered = [(Maybe SrcRange, Expr Resolved, Either Verdict Obligation)]

lowerAssertions :: ProveInputs -> Lowered
lowerAssertions inp =
  [ (r, e, classify entryUri env outcomes safety dateCalls r e) | (r, e) <- assertsOf tc ]
 where
  tc = inp.checked
  -- the calls of DATE_FROM_DMY in this file, by where they are: the safety
  -- analysis's L6 names one by its range (see 'classify'); as `l4 prove`
  -- has it (unstable's #1089 and #1110, layered in by the sync of 2026-12-19)
  dateCalls = Set.fromList
    [ rg | top <- _foldNodeType (: []) tc.module' :: [Expr Resolved]
         , ex@(App _ c _) <- Safety.universeExpr top
         , getUnique c == dateFromDMYUnique, Just rg <- [rangeOf ex] ]
  deps = Rules.transitiveDependencies tc
  env = mkProveEnv (tc.module' : map (.module') deps) (tc.entityInfo <> foldMap (.entityInfo) deps)
  outcomes = Map.fromList [ (r, d.result) | d <- inp.evaluations, Just r <- [d.range] ]
  safety = safetyIssues tc
  MkModule _ entryUri _ = tc.module'

assertsOf :: Rules.TypeCheckResult -> [(Maybe SrcRange, Expr Resolved)]
assertsOf tc = [ (rangeOf ann, e) | Assert ann e <- _foldNodeType (: []) tc.module' :: [Directive Resolved] ]

-- | The obligations a solver would be asked about.
obligationsOf :: Lowered -> [(Maybe SrcRange, Obligation)]
obligationsOf lowered = [ (r, ob) | (r, _, Right ob) <- lowered ]

data ProveReport = ProveReport
  { config       :: ProveConfig
  , rows         :: [Row]
  , refusedCount :: Int
    -- ^ @#ASSERT REFUSED@s, which are not proved
  , crossNames   :: [Text]
    -- ^ rules from imported files that obligations read
  , solverInfo   :: Maybe SolverReport
  }

-- | Decide every @#ASSERT@: the evaluator's where it reads no ASSUME, a
-- solver's (checked by the evaluator) where it does. 'Left' when a solver is
-- needed and cannot be used, in a sentence for the reader.
proveModule :: ProveConfig -> ProveInputs -> IO (Either Text ProveReport)
proveModule cfg inp = do
  let tc = inp.checked
      deps = Rules.transitiveDependencies tc
      mods = tc.module' : map (.module') deps
      directives = _foldNodeType (: []) tc.module' :: [Directive Resolved]
      refused = length [ () | AssertRefused {} <- directives ]
      decideNames = Map.fromList
        [ (getUnique r, nameToText (getOriginal r))
        | m <- mods, MkDecide _ _ (MkAppForm _ r _ _) _ <- foldTopLevelDecides (: []) m ]
      ownDecides = Set.fromList [ getUnique r | MkDecide _ _ (MkAppForm _ r _ _) _ <- foldTopLevelDecides (: []) tc.module' ]
      lowered = lowerAssertions inp
      needSolver = any (\(_, _, c) -> isRight c) lowered
  mchain <- if needSolver then resolveChain cfg.surface cfg.solvers else pure (Left "")
  case mchain of
    Left why | needSolver -> pure (Left why)
    _ -> do
      rs <- for lowered \(r, e, c) -> do
        (v, asked) <- case c of
          Left v -> pure (v, Nothing)
          Right ob -> case mchain of
            Right chain -> fmap Just <$> solve cfg inp.evalConfig tc inp.importEnv chain r e ob
            Left _ -> pure (Unknown "no solver", Nothing)
        pure (Row r (assertionText inp.source r e) v asked)
      let cross =
            nubOrd [ Map.findWithDefault "?" u decideNames
                   | (_, _, Right ob) <- lowered, u <- Set.toList ob.obReached, not (Set.member u ownDecides) ]
      info <- either (const (pure Nothing)) (fmap Just . solverReport rs) mchain
      pure (Right ProveReport
        { config = cfg
        , rows = rs
        , refusedCount = refused
        , crossNames = cross
        , solverInfo = info
        })

-- | 0 when nothing is refuted, unknown or in defect; 2 for a refutation, or
-- an #ASSERT the evaluator found FALSE or that raised; 3 for an unknown and
-- none of those; 4 for a defect.
proveStatus :: ProveReport -> ExitCode
proveStatus r = exitFor r.rows

proveJson :: Text -> ProveReport -> Aeson.Value
proveJson file r = reportJson file r.rows r.refusedCount r.crossNames r.solverInfo

proveText :: Style -> Text -> ProveReport -> Text
proveText style file r = render style file r.config.surface r.rows r.refusedCount r.crossNames r.solverInfo

----------------------------------------------------------------------------
-- One assertion, for the editor
----------------------------------------------------------------------------

-- | What a hover asks with: each solver, and each evaluator check, gets two
-- seconds, so that a hover answers while it is still wanted. z3 is asked
-- first, and cvc5, if installed, where z3 gives no answer, as in a run.
hoverProveConfig :: ProveConfig
hoverProveConfig = ProveConfig
  { timeout = 2
  , solvers = []
  , surface = serverSurface
  }

-- | What the Inspector asks with, for an @#ASSERT@ it tracks: five seconds,
-- as it asks after an edit, while the author reads on.
trackedProveConfig :: ProveConfig
trackedProveConfig = hoverProveConfig { timeout = 5 }

-- | Is there an @#ASSERT@ whose range passes the test? Cheap: it reads the
-- checked module only, so that a hover anywhere else starts nothing.
hasAssertion :: Rules.TypeCheckResult -> (SrcRange -> Bool) -> Bool
hasAssertion tc at = any (\(mr, _) -> maybe False at mr) (assertsOf tc)

-- | Definite verdicts the editor was given, by the script the solver was
-- sent, without the position the script names. An edit that leaves an
-- @#ASSERT@'s script as it was cannot change its meaning, so its verdict is
-- given again without asking a solver: the Inspector re-proves what it tracks
-- after each edit, and most edits are elsewhere. Only proved and refuted are
-- kept, as a timeout or a defect may not happen again. It holds 'cacheSize'
-- verdicts, and starts again empty when full.
newtype ProofCache = ProofCache (IORef (Map Text (Verdict, Asked)))

newProofCache :: IO ProofCache
newProofCache = ProofCache <$> newIORef Map.empty

cacheSize :: Int
cacheSize = 256

-- | The verdict on the first @#ASSERT@ whose range passes the test, decided as
-- 'proveModule' decides it, with its range. 'Nothing' when no @#ASSERT@
-- passes, or the one that does is decided by the evaluator: it reads no
-- ASSUME, and the evaluator's own result is shown for it. Only that assertion
-- is sent to a solver. The 'Asked' is 'Nothing' when no solver was.
proveOne :: ProofCache -> ProveConfig -> ProveInputs -> (SrcRange -> Bool) -> IO (Maybe (SrcRange, Verdict, Maybe Asked))
proveOne (ProofCache cache) cfg inp at =
  case [ (r, e, c) | (Just r, e, c) <- lowerAssertions inp, at r, not (byEvaluator c) ] of
    [] -> pure Nothing
    (r, e, c) : _ -> (\(v, asked) -> Just (r, v, asked)) <$> case c of
      Left v -> pure (v, Nothing)
      Right ob -> do
        let key = renderScript ob.obCommands
        Map.lookup key <$> readIORef cache >>= \case
          Just (v, asked) -> pure (v, Just asked)
          Nothing -> resolveChain cfg.surface cfg.solvers >>= \case
            Left why -> pure (Unknown ("no solver was asked: " <> why), Nothing)
            Right chain -> do
              (v, asked) <- solve cfg inp.evalConfig inp.checked inp.importEnv chain (Just r) e ob
              when (definite v) $ atomicModifyIORef' cache \m ->
                (Map.insert key (v, asked) (if Map.size m >= cacheSize then Map.empty else m), ())
              pure (v, Just asked)
 where
  byEvaluator = \case
    Left (Evaluated _ _) -> True
    _ -> False
  definite = \case
    Proved {} -> True
    Refuted _ _ -> True
    _ -> False

-- | A verdict as a hover shows it: 'proofNote' in a code block of plain text.
-- VS Code shows the evaluator's result on an @#ASSERT@ above it, as a
-- problem, with an icon and in the editor's font; markdown has the editor's
-- font only in a code block, so the verdict, its icon in front, is one.
hoverText :: ProveConfig -> Verdict -> Maybe Asked -> Text
hoverText cfg v masked = plainBlock (proofNote "A hover" cfg v masked)

-- | A verdict in a few paragraphs of plain text, the first written as the
-- evaluator writes its own result ("assertion satisfied"), after an icon:
-- what the assertion is, then what that rests on, and which solver gave it
-- when the first gave no answer. @asker@ names what gave each solver its
-- time, for an unknown that is a solver's.
proofNote :: Text -> ProveConfig -> Verdict -> Maybe Asked -> Text
proofNote asker cfg v masked =
  Text.intercalate "\n\n" $ filter (not . Text.null) $
    headline : lead : map sentence (rest <> maybe [] (attributionLines v) masked)
 where
  headline = case v of
    Proved {} -> "\x2705 assertion is proved"
    Refuted _ _ -> "\x274C assertion is refuted"
    Unknown _ -> "\x2754 assertion is undecided"
    Defect _ -> "\x26A0\xFE0F assertion is undecided"
    Evaluated o _ -> case o of
      OHolds -> "\x2705 assertion satisfied"
      OFails -> "\x274C assertion failed"
      OError -> "\x26A0\xFE0F assertion could not be evaluated"
      ORefused -> "\x2754 assertion refused"
  (lead, rest) = case v of
    Proved n skipped stopped ->
      ( "No value of what it reads makes it FALSE or makes it RAISE; the evaluator agreed at "
          <> countWord n "point" <> "."
      , proofCheckNotes skipped stopped )
    Refuted cex said -> ("Counterexample: " <> showBinding cex, [said])
    Unknown why ->
      ( sentence why
      , [ asker <> " gives each solver " <> tshow cfg.timeout <> " s." | isJust masked ] )
    Defect why -> ("A bug in l4 prove, please report it: " <> why, [])
    Evaluated _ what -> (sentence what, [])
  countWord n w = tshow n <> " " <> w <> (if n == 1 then "" else "s")
  sentence t = case Text.uncons t of
    Just (c, more) -> Text.cons (toUpper c) more
    Nothing -> t

-- | Text in a fenced code block of plain text, whose fence is longer than any
-- run of backticks in it: L4's quoted names hold backticks.
plainBlock :: Text -> Text
plainBlock t = fence <> "text\n" <> t <> "\n" <> fence
 where
  fence = Text.replicate (max 3 (longest + 1)) "`"
  longest = maximum (0 : [ Text.length g | g <- Text.group t, "`" `Text.isPrefixOf` g ])

----------------------------------------------------------------------------
-- Results
----------------------------------------------------------------------------

data Verdict
  = Proved Int [Text] (Maybe [Text])
    -- ^ sample points the evaluator agreed at; the constructors no sample value
    -- could use because every value built with one is too large; and, where the
    -- check stopped adding points because the values given to the evaluator
    -- came to 'sampleBudget' parts, the constructors that no point used
  | Refuted [(Text, Text)] Text -- ^ the counterexample, and what the evaluator said there
  | Unknown Text
  | Defect Text
  | Evaluated Outcome Text     -- ^ not an obligation: the evaluator's own answer, and its message

-- | What the evaluator said about an @#ASSERT@ that reads no @ASSUME@.
data Outcome = OHolds | OFails | OError | ORefused
  deriving stock (Eq)

data Row = Row
  { rowRange  :: Maybe SrcRange
  , rowText   :: Text
  , rowResult :: Verdict
  , rowAsked  :: Maybe Asked
    -- ^ 'Nothing' for an #ASSERT no solver was asked about
  }

-- | The solvers an obligation reached, in the order asked: those that gave no
-- answer, with why, and then the one that answered, if one did, with what it
-- said (@sat@ or @unsat@).
data Asked = Asked
  { askedNoAnswer :: [(Text, Text)]
  , askedBy       :: Maybe (Text, Text)
  }
-- | An @#ASSERT@ as its author wrote it, on one line, without the keyword;
-- as the pretty-printer gives it when the source cannot be read.
assertionText :: Maybe Text -> Maybe SrcRange -> Expr Resolved -> Text
assertionText source mr e =
  fromMaybe (oneLine (prettyLayout e)) do
    src <- source
    r <- mr
    t <- sourceSnippet src r
    let body = Text.strip (fromMaybe t (Text.stripPrefix "#ASSERT" (Text.stripStart t)))
    guard (not (Text.null body))
    pure body

-- | Is this @#ASSERT@ an obligation, and if so, its lowering.
classify
  :: NormalizedUri -> ProveEnv -> Map SrcRange EvalDirectiveValue -> Map Unique [Safety.SafetyIssue]
  -> Set SrcRange -> Maybe SrcRange -> Expr Resolved -> Either Verdict Obligation
classify entryUri env outcomes safety dateCalls mr e = case outcome of
  -- An #ASSERT that reads an ASSUME says something about every value the
  -- ASSUME could take, so what the evaluator made of it, with no value, is not
  -- an answer, whatever it is. Usually it stops with 'Stuck' ("it is an assumed
  -- term"). But the evaluator does not stop everywhere: an assumed term that
  -- reaches a ROUND makes it raise a type error, and one that is the scrutinee
  -- of a CONSIDER with an OTHERWISE arm makes it take that arm, so the
  -- assertion comes out TRUE or FALSE as if the ASSUME were a choice that
  -- matches no WHEN. Nor is it Stuck where the ASSUME is on the right of an
  -- EQUALS whose left side is a value (`5 EQUALS x`, `red EQUALS c`): only an
  -- assumed left side is Stuck (Machine.hs:2357), and the right one falls to
  -- the last clause, which reports an equality on types that do not support it
  -- (Machine.hs:2358), a different error (as of 2026-12-03). So the assertion
  -- is an obligation, and the evaluator is
  -- asked again, at values, once the solver has answered. (An assertion that
  -- raises whatever the ASSUMEs are comes back refuted, the evaluator agreeing
  -- that it raises at the point the solver found.)
  Just (Assertion _)
    | not (null reads') -> lowerChecked
  -- An #ASSERT that reads no ASSUME is the evaluator's, and is not proved again.
  Just (Assertion Holds) -> Left (Evaluated OHolds "the evaluator found it TRUE")
  Just (Assertion Fails) -> Left (Evaluated OFails "the evaluator found it FALSE")
  Just (Assertion a@(FailsBecause _)) -> Left (Evaluated OFails (oneLine (prettyAssertionOutcome a)))
  -- a refusal is a designed outcome, exit 0, as under `l4 run`
  Just (Assertion (Refused r)) -> Left (Evaluated ORefused (oneLine (Text.unlines (prettyRefusal r))))
  -- stuck on an ASSUME that the analysis of what the assertion reads did not
  -- find, so the lowering has no value to give it either
  -- waiting on an input that the analysis of what the assertion reads did not
  -- find (unstable's evaluator reports an undetermined result where main's
  -- raised 'Stuck'; adapted in the sync of 2026-12-19)
  Just (Assertion (Undetermined (t :| _))) ->
    Left (Unknown ("the evaluator is waiting on " <> termName t
                   <> ", which is not among the inputs this assertion reads"))
  Just (Assertion (Errored (UserEvalException (Stuck (t :| _))))) ->
    Left (Unknown ("the evaluator is stuck on " <> termName t
                   <> ", which is not among the inputs this assertion reads"))
  -- A limit is not the evaluator's answer: it stopped before it had one, as
  -- `l4 prove` says (carried by the sync of 2026-12-19). Unlike `l4 prove`,
  -- this is reached only by an #ASSERT that reads no input: one that does is
  -- lowered above, whatever its run with no value gave, and a limit at the
  -- point the solver chooses is read by the replay ('evalAt').
  Just (Assertion (Errored exc))
    | isLimitStop exc ->
        Left (Unknown ("the evaluator stopped at a limit before it could decide it: "
                       <> oneLine (Text.unlines (prettyEvalException exc))))
  Just (Assertion (Errored exc)) -> Left (Evaluated OError (oneLine (Text.unlines (prettyEvalException exc))))
  Just (Reduction _) -> Left (Unknown "the evaluator reported this #ASSERT as an #EVAL")
  Nothing -> Left (Unknown "the evaluator reported no result for this #ASSERT")
 where
  outcome = mr >>= \r -> Map.lookup r outcomes
  reads' = assumesReadBy env e
  lowerChecked = case lowerObligation env e of
    Left why -> Left (Unknown why)
    Right ob -> case (duplicateDeclarations ob.obCommands, refusalsIn ob <> importedBinders ob) of
      -- a duplicate binder is shadowed silently by the solver, so it is a
      -- defect in this prover whatever the solver would answer
      (ds@(_ : _), _) -> Left (Defect ("the emitted script declares " <> Text.intercalate ", " ds <> " twice"))
      (_, why : _) -> Left (Unknown why)
      ([], []) -> Right ob
  -- The replay rebinds the entry module's ASSUMEs only, so a binder another
  -- module declares could not be given its model value: refuse it here
  -- rather than report the replay's failure as an encoding defect.
  importedBinders ob =
    [ "out of fragment: `" <> fv.fvName <> "` is a section GIVEN of an imported module"
    | fv <- ob.obFree, fv.fvUnique.moduleUri /= entryUri ]
  -- The safety analysis's clauses are side conditions where the lowering
  -- already encodes them as definedness (division, MODULO, a CONSIDER with no
  -- matching branch, and the TOTAL a caller inherits from one), and named
  -- refusals otherwise: a rule that reaches I/O, a REFUSE or a recursion is
  -- never reported proved. L6, a date or time built from a value that may not
  -- make one, is such a side condition for a DATE_FROM_DMY of this file
  -- ('dateCalls'), whose lowering is defined only where the call makes a
  -- date, as in `l4 prove`.
  refusalsIn ob =
    [ "out of fragment: " <> plainIssue i
    | u <- Set.toList ob.obReached
    , i <- Map.findWithDefault [] u safety
    , i.safClause `notElem` ["L1", "L3", "L4", "TOTAL"]
    , not (i.safClause == "L6" && maybe False (`Set.member` dateCalls) i.safRange)
    ]

-- | What the safety analysis found, in the words of a rule author. The analysis
-- names its clauses by code and its details by the evaluator's exceptions
-- (`L12`, `BlackholeForced`), which mean nothing to a reader of a report; the
-- analysis is shared and keeps those words, so the translation is made here.
-- A clause not listed already reads plainly (an I/O operation, a REFUSE with its
-- author's own sentence, the clock).
plainIssue :: Safety.SafetyIssue -> Text
plainIssue i = case i.safClause of
  "L5" -> "a square root, logarithm or inverse sine or cosine, which has no answer for some inputs"
  "L6" -> "a date or time built from a value that may not make one"
  "L7" -> "an equality between values that hold a function, which L4 cannot compare"
  "L8" -> "a conversion to text of a value that has no text form"
  "L12" -> "the local definitions of a WHERE or LET refer to each other in a circle, so none of them can be worked out"
  "TERMINATES" -> "a rule that calls itself, or another rule that calls it back, and cannot be shown to stop"
  "PURE" | "UserError" `Text.isInfixOf` i.safDetail -> "a JSON decoding, which fails on text that is not valid JSON"
  _ -> i.safDetail

-- | 'Safety.analyzeSafety' over this module, with the checker's own
-- exhaustiveness warnings.
safetyIssues :: Rules.TypeCheckResult -> Map Unique [Safety.SafetyIssue]
safetyIssues tc =
  Safety.analyzeSafety
    Safety.MkSafetyInput
      { Safety.siMissingRanges =
          [ r | e@(TC.MkCheckErrorWithContext (TC.CheckWarning (TC.PatternMatchesMissing _ _)) _) <- tc.infos
              , Just r <- [rangeOf e] ]
      , Safety.siClauseMatrixRanges =
          [ r | e@(TC.MkCheckErrorWithContext (TC.CheckWarning (TC.PatternClausesMissing {})) _) <- tc.infos
              , Just r <- [rangeOf e] ]
      , Safety.siNonexhaustive = Safety.nonexhaustiveDecides decides
      , Safety.siEnumFields = Map.empty
      , Safety.siComponentTypes = Map.empty
      , Safety.siSubst = tc.substitution
      , Safety.siUri = uri
      }
    (Safety.buildCallGraph decides (_foldNodeType (: []) tc.module') [])
    decides
 where
  decides = foldTopLevelDecides (: []) tc.module'
  MkModule _ uri _ = tc.module'

----------------------------------------------------------------------------
-- Solving, and the two-oracle check
----------------------------------------------------------------------------

scriptText :: Maybe SrcRange -> Obligation -> Text
scriptText mr ob =
  "; l4 prove: the negation of the #ASSERT at " <> maybe "?" prettySrcRange mr <> "\n"
    <> renderScript ob.obCommands

-- | What a solver's output says about an obligation.
data Reply
  = NoAnswer Text      -- ^ a timeout, a failure to start, @unknown@, and so on
  | Unreadable Text    -- ^ output that cannot be read: an encoding defect
  | GotUnsat
  | GotSat [SExpr]     -- ^ the @get-value@ pairs

-- | Read a solver's output. Strictness goes by the order asked, not by the
-- solver. The first solver asked, z3 unless the @solvers@ of 'ProveConfig'
-- say otherwise, is
-- read as strictly as z3 was before there was a second (smucclaw/l4-ide#1098):
-- output it cannot read is an encoding defect. A solver asked second is
-- asked only because the first gave no answer, so output from it that cannot
-- be read is no answer either, and never turns an unknown into a defect; only
-- its first expressions need parse, since what follows an @unsat@ is the
-- error a solver prints for the script's @get-value@. An answer from it that
-- the evaluator disagrees with is still a defect.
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

solve
  :: ProveConfig -> EvalConfig -> Rules.TypeCheckResult -> Environment -> Chain
  -> Maybe SrcRange -> Expr Resolved -> Obligation -> IO (Verdict, Asked)
solve cfg evalConfig tc importEnv chain mr e ob = askSolver True chain.chFirst []
 where
  -- Ask one solver; on no answer, the next, with the same script and the
  -- whole @timeout@ of 'ProveConfig'. An obligation no solver answers is unknown for the
  -- first solver's reason, and the report adds the others'.
  askSolver isFirst solver gaveUp = do
    out <- solver.solverRun cfg.timeout (scriptText mr ob)
    let answered said v = (v, Asked gaveUp (Just (solver.solverName, said)))
    case readReply isFirst ob out of
      NoAnswer why -> next isFirst (gaveUp <> [(solver.solverName, why)])
      Unreadable why -> pure (answered "output that could not be read" (Defect why))
      GotUnsat -> answered "unsat" <$> sampleCheck
      GotSat pairs -> answered "sat" <$> replay pairs

  next wasFirst gaveUp = case chain.chSecond of
    Just sc | wasFirst -> sc.scGet >>= \case
      Right solver -> askSolver False solver gaveUp
      Left _ -> pure (noVerdict gaveUp)
    _ -> pure (noVerdict gaveUp)

  noVerdict gaveUp = (Unknown (maybe "no solver gave an answer" snd (listToMaybe gaveUp)), Asked gaveUp Nothing)

  replay pairs = do
    let values = Map.fromList [ (unbar s, v) | SList [Atom s, v] <- pairs ]
        unbar = Text.dropAround (== '|')
        lifted = for ob.obFree \fv -> case Map.lookup (unbar fv.fvSymbol) values of
          Nothing -> Left ("the solver gave no value for " <> fv.fvName)
          Just v -> (fv,) <$> first modelErrorText (liftModelValue ob fv.fvSort v)
    case lifted of
      Left why -> pure (Unknown why)
      Right binding -> do
        r <- evalAt binding
        let shown = showPoint binding
            -- what the solver's own model says about the assertion: the script
            -- asks for the two parts of the negated assertion, and the
            -- evaluator has to give the same answer as they do
            said k = case Map.lookup k values of
              Just (Atom "true") -> Just True
              Just (Atom "false") -> Just False
              _ -> Nothing
            says = case (said (unbar definedSymbol), said (unbar goalSymbol)) of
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
          -- FALSE, the encoding was stricter than L4 (a record is read whole,
          -- not field by field, once it is passed to a rule: a documented limit),
          -- which cannot hide a failure, so it is a counterexample with a note.
          -- The reverse, the solver counting it defined where L4 raises, is
          -- an encoding too lenient, which could prove too much: a defect.
          EvFalse | Just SaysHolds <- says -> mismatch "says it is FALSE there"
                  | Just SaysRaises <- says ->
                      Refuted shown "the evaluator agrees: the assertion is FALSE there (the solver counted it as raising: this command reads a record more strictly than L4 does, see the limits)"
                  | otherwise -> Refuted shown "the evaluator agrees: the assertion is FALSE there"
          EvRaised msg | agrees SaysRaises -> Refuted shown ("the evaluator agrees: the assertion raises there: " <> msg)
                       | otherwise -> mismatch ("says it raises there: " <> msg)
          -- Where the solver counted the assertion as undefined, say so: it is
          -- the known case when a record is read whole there, and a bug in this
          -- prover when it is not, and the row should let a reader tell which
          -- to look for.
          EvTrue | Just SaysRaises <- says ->
                     Defect ("the solver counted the assertion as undefined at " <> showBinding shown
                             <> ", but the evaluator says it holds there; where a record is read whole this is the known case in the limits, and otherwise a bug in this command")
                 | otherwise ->
                     Defect ("the solver says the assertion fails at " <> showBinding shown
                             <> ", but the evaluator says it holds there")
          EvOther what -> Defect ("the solver says the assertion fails at " <> showBinding shown
                                  <> ", but the evaluator " <> what)
          EvStopped msg -> Unknown ("the solver says the assertion fails at " <> showBinding shown
                                    <> ", but the evaluator " <> msg)

  -- unsat: the encoding says the assertion holds everywhere, so the evaluator
  -- must say TRUE at every point it is asked about. A point where it does not
  -- is an over-constrained encoding, which would otherwise prove everything.
  sampleCheck = do
    let (kept, stoppedEarly) = withinBudget (samplePoints [ (fv, proofSamples ob fv.fvSort) | fv <- ob.obFree ])
        points = [ [ (fv, v.svExpr) | (fv, v) <- p ] | p <- kept ]
        usedCtors = IntSet.unions [ v.svCtors | p <- kept, (_, v) <- p ]
        unused = nubOrd [ n | (no, n) <- usable, not (IntSet.member no usedCtors) ]
    bad <- firstBad Nothing points
    pure case bad of
      -- A proof the evaluator was never asked to check is not a proof: with no
      -- point to ask at, the check would pass with nothing to fail. A type has no
      -- sample value only when its smallest value is too large for the evaluator
      -- ('proofSampleValues'; a type with no value at all is refused earlier).
      Nothing | null points ->
        Unknown ("the smallest value of the type of "
                 <> eachOf [ "`" <> fv.fvName <> "`" | fv <- ob.obFree, null (proofSampleValues ob fv.fvSort) ]
                 <> " is too large for the evaluator to check a proof against, so the proof was not checked")
      -- A proof the budget cut short stays proved, with the row saying so and naming what no point
      -- used, as for a constructor too large to build; the solver's proof
      -- stands, and the check is the spot check it is for every proof.
      Nothing -> Proved (length points) skipped (if stoppedEarly then Just unused else Nothing)
      Just (shown, Right what) -> Defect ("the solver proved it, but at " <> showBinding shown <> " the evaluator " <> what)
      Just (shown, Left msg) -> Unknown ("the solver proved it, but at " <> showBinding shown <> " the evaluator " <> msg)

  -- the constructors left out of the check for size, named in the row
  skipped = nubOrd [ nameToText (getOriginal r) | fv <- ob.obFree, r <- tooLargeConstructors ob fv.fvSort ]

  -- every constructor the sorts of the inputs reach that a sample value can
  -- use, and those a set of points used
  usable = [ c | fv <- ob.obFree, c <- usableConstructorNumbers ob fv.fvSort ]

  -- The first point the evaluator disagrees at. A point it did not finish at
  -- is not a disagreement, so the check goes on past it, and reports the
  -- first such point only when no later one disagrees.
  firstBad stop [] = pure (fmap (fmap Left) stop)
  firstBad stop (p : ps) = do
    r <- evalAt p
    let shown = showPoint p
    case r of
      EvTrue -> firstBad stop ps
      EvStopped msg -> firstBad (maybe (Just (shown, msg)) Just stop) ps
      EvFalse -> pure (Just (shown, Right "says it is FALSE"))
      EvRaised msg -> pure (Just (shown, Right ("says it raises: " <> msg)))
      EvOther what -> pure (Just (shown, Right what))

  showPoint p = [ (quoteName fv.fvName, oneLine (prettyLayout (exactValue x))) | (fv, x) <- p ]

  -- Give each ASSUME its value (see 'bindAssumes'), then evaluate the
  -- assertion's expression once against that module, for at most the
  -- @timeout@ of 'ProveConfig'.
  evalAt binding = do
    let bound = bindAssumes (Map.fromList [ (fv.fvUnique, x) | (fv, x) <- binding ]) tc.module'
    mres <- timeout (cfg.timeout * 1000000)
      (execEvalExprInContextOfModule evalConfig tc.entityInfo e (importEnv, bound))
    pure case mres of
      Nothing -> EvStopped ("did not finish within " <> tshow cfg.timeout <> "s")
      Just Nothing -> EvOther "returned no result"
      Just (Just d) -> case d.result of
        Reduction (Reduced (MkNF (ValBool True))) -> EvTrue
        Reduction (Reduced (MkNF (ValBool False))) -> EvFalse
        -- Stuck on an ASSUME at a point where every ASSUME the lowering found
        -- has a value: the lowering missed an input. That is a defect in this
        -- prover, not an answer about the assertion, and not a raise.
        Reduction (Reduced (MkNF (ValAssumed a _))) -> EvOther (stuckOn ("`" <> nameToText (getOriginal a) <> "`"))
        Reduction (ReducedErrored (UserEvalException (Stuck (t :| _)))) -> EvOther (stuckOn (termName t))
        Reduction (ReducedUndetermined (t :| _)) -> EvOther (stuckOn (termName t))
        Reduction (Reduced _) -> EvOther "returned a value that is not BOOLEAN"
        -- A limit, or the evaluator's limit of recursion depth, is not an
        -- answer about the assertion: the replay of such a point says unknown,
        -- as `l4 prove` does (see 'isDepthStop'; carried by the sync of
        -- 2026-12-19).
        Reduction (ReducedErrored exc)
          | isLimitStop exc || isDepthStop exc ->
              EvStopped ("stopped at a limit there before it could say: " <> oneLine (Text.unlines (prettyEvalException exc)))
        -- A defect of the evaluator, which the lowering cannot model and an
        -- assertion cannot be said to raise: only errors a rule's author can
        -- cause (dividing by zero, a CONSIDER with no branch) count as raising.
        -- DATE_FROM_DMY of a day, a month or a year that is not a whole number
        -- stops evaluation as a type error of the evaluator's, but it is the
        -- rule's author who can cause it, as 30 February is, and the lowering
        -- says the call is not defined there: it counts as raising, as in
        -- `l4 prove` (carried with 'dateCalls' by the sync of 2026-12-19).
        Reduction (ReducedErrored (InternalEvalException (RuntimeTypeError msg)))
          | "DATE_FROM_DMY expects integer" `Text.isPrefixOf` msg -> EvRaised msg
        Reduction (ReducedErrored exc@(InternalEvalException _)) ->
          EvOther ("hits an internal error there: " <> oneLine (Text.unlines (prettyEvalException exc)))
        Reduction (ReducedErrored exc) -> EvRaised (oneLine (Text.unlines (prettyEvalException exc)))
        Reduction (ReducedRefused r) -> EvOther ("refuses there: " <> oneLine (Text.unlines (prettyRefusal r)))
        Assertion _ -> EvOther "returned an assertion outcome for an expression"
  stuckOn what = "is still stuck on " <> what <> " there, so this command missed an input"

-- | The module with each @ASSUME@ that has a value in the map replaced by a
-- definition of that name with that value, at the @ASSUME@'s own place.
-- An @ASSUME@ with no value in the map is left as it is, and the evaluator
-- stops there.
--
-- Through 'rewriteModuleAssumes', as @l4 prove@ binds them, so that a section
-- @GIVEN@ (which the checker elaborates to an @ASSUME@) is bound too (sync of
-- 2026-12-19).
bindAssumes :: Map Unique (Expr Resolved) -> Module Resolved -> Module Resolved
bindAssumes values = rewriteModuleAssumes bind
 where
  bind (MkAssume _ tySig appForm@(MkAppForm _ r _ _) _ _) =
    case Map.lookup (getUnique r) values of
      Nothing -> KeepAssume
      Just x -> ReplaceAssume (Decide emptyAnno (MkDecide emptyAnno tySig appForm x))

-- | An input the evaluator waits on, as a report names it.
termName :: Term -> Text
termName = \case
  TInput r _ -> "`" <> nameToText (getOriginal r) <> "`"
  TField t f _ -> termName t <> "'s `" <> nameToText (getOriginal f) <> "`"
  _ -> "an input"

-- | Whether the evaluator stopped at its limit of recursion depth, which it
-- reaches in the library's @Date@ at a month of about a million. As in
-- @l4 prove@ ('L4.Cli.Prove.isDepthStop', decided by Claude 2026-12-18,
-- pending Meng's review), that is the evaluator's limit and not an answer
-- about the assertion.
isDepthStop :: EvalException -> Bool
isDepthStop = \case
  UserEvalException (StackOverflow _) -> True
  _ -> False

-- | What the evaluator said at one point. 'EvStopped' is a timeout, a limit or
-- the limit of recursion depth, none of which is an answer about the assertion.
data EvalAt = EvTrue | EvFalse | EvRaised Text | EvOther Text | EvStopped Text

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

-- | A name as the author would write it: in backticks unless it is one word.
quoteName :: Text -> Text
quoteName n
  | not (Text.null n) && Text.all (\c -> isAlphaNum c || c == '_' || c == '\'') n = n
  | otherwise = "`" <> n <> "`"

showBinding :: [(Text, Text)] -> Text
showBinding xs = Text.intercalate ", " [ n <> " = " <> v | (n, v) <- xs ]

tshow :: Show a => a -> Text
tshow = Text.pack . show
----------------------------------------------------------------------------
-- The report
----------------------------------------------------------------------------

-- | The solvers a run asked: the first one's version, and the second one's
-- only when an obligation reached it.
data SolverReport = SolverReport
  { srFirst   :: Text
  , srFirstName :: Text
  , srSecond  :: Maybe (Either Text Text)
    -- ^ the second solver's version, or why it could not be asked
  , srReached :: Int
    -- ^ obligations the first solver gave no answer to
  }

solverReport :: [Row] -> Chain -> IO SolverReport
solverReport rows chain = do
  let reached = length [ () | r <- rows, Just a <- [r.rowAsked], not (null a.askedNoAnswer) ]
  secondSolver <- case chain.chSecond of
    Just sc | reached > 0 -> fmap (fmap (fmap (.solverVersion))) sc.scPeek
    _ -> pure Nothing
  pure (SolverReport chain.chFirst.solverVersion chain.chFirst.solverName secondSolver reached)

-- | The verdict word of a row, as both reports name it.
verdictWord :: Verdict -> Text
verdictWord = \case
  Proved {} -> "proved"
  Refuted _ _ -> "refuted"
  Unknown _ -> "unknown"
  Defect _ -> "DEFECT"
  Evaluated o _ -> case o of
    OHolds -> "holds"
    OFails -> "fails"
    OError -> "error"
    ORefused -> "refused"

-- | What a proof's check left out, if anything: constructors too large for
-- any value built with them to be tried, and, where the check stopped adding
-- points at its budget, the constructors no point used.
proofCheckNotes :: [Text] -> Maybe [Text] -> [Text]
proofCheckNotes skipped stopped =
  [ "the check tried no value built with " <> quotedList skipped <> ": each is too large"
  | not (null skipped) ]
  <> case stopped of
       Nothing -> []
       Just unused ->
         [ "the check stopped adding points at a million parts"
             <> (if null unused then "" else "; no point used " <> quotedList unused) ]
 where
  quotedList ns = Text.intercalate ", " [ "`" <> n <> "`" | n <- ns ]

-- | Which solver answered, when it was not the first asked; or, when none
-- did, the reasons of all but the first, whose reason is the verdict's.
attributionLines :: Verdict -> Asked -> [Text]
attributionLines v a = case (a.askedNoAnswer, a.askedBy) of
  ([], _) -> []
  (gaveUp, Just (by, said)) ->
    [ lead by said <> " after " <> Text.intercalate "; " [ n <> " gave no answer: " <> why | (n, why) <- gaveUp ] ]
  (_ : later, Nothing) -> [ n <> ", asked next, gave no answer either: " <> why | (n, why) <- later ]
 where
  -- An answer that leaves the verdict unknown (a model the evaluator cannot
  -- be given) settled nothing, so the row says what the solver said, and the
  -- line above it why that is no verdict.
  lead by said = case v of
    Proved {} -> "proved by " <> by
    Refuted _ _ -> "refuted by " <> by
    Unknown _ -> by <> " said " <> said
    _ -> "answered by " <> by

render :: Style -> Text -> Surface -> [Row] -> Int -> [Text] -> Maybe SolverReport -> Text
render style file surface rows refusedCount crossNames solvers =
  Text.unlines $
    [ line | surface.heading, line <- [ bold style "l4 prove" <> "  " <> file, "" ] ]
    <> (if null rows then [ "  " <> dim style "no #ASSERT in this file" ] else concatMap renderRow rows)
    <> [ "" | not (null rows) ]
    <> [ "  " <> summary | not (null rows) ]
    <> map (("  " <>) . dim style) notes
 where
  locWidth = maximum (4 : map (Text.length . showRange . (.rowRange)) rows)
  textWidth = 96
  indent = Text.replicate (2 + 8 + 2 + locWidth + 2) " "

  renderRow r =
    ( "  " <> padRight 8 (paintVerdict r.rowResult (verdictWord r.rowResult))
        <> "  " <> dim style (padRight locWidth (showRange r.rowRange))
        <> "  " <> clipText textWidth ("#ASSERT " <> r.rowText) )
    : map (indent <>) (details r.rowResult <> maybe [] (map (dim style) . attributionLines r.rowResult) r.rowAsked)

  paintVerdict = \case
    Proved {} -> bold style . green style
    Refuted _ _ -> bold style . red style
    Unknown _ -> yellow style
    Defect _ -> bold style . magenta style
    Evaluated o _ -> case o of
      OHolds -> green style
      OFails -> red style
      OError -> red style
      ORefused -> cyan style

  details = \case
    Proved _ skipped stopped -> map (dim style) (proofCheckNotes skipped stopped)
    Refuted cex said ->
      [ "counterexample: " <> bold style (showBinding cex), dim style said ]
    Unknown why -> [ dim style why ]
    Defect why -> [ "a bug in l4 prove, please report it: " <> why ]
    Evaluated OHolds _ -> []
    Evaluated _ what -> [ dim style what ]


  summary =
    bold style (countOf (length rows) "#ASSERT") <> ": " <> Text.intercalate ", " parts
  parts =
    [ paint' (tshow n <> " " <> w) | (n, w, paint') <- solverCounts, n > 0 ]
      <> [ dim style (tshow evaluated <> " decided by the evaluator")
             <> (if evalFailed > 0 then " (" <> red style (tshow evalFailed <> if evalFailed == 1 then " fails" else " fail") <> ")" else "")
         | evaluated > 0 ]
  solverCounts =
    [ (proved, "proved", green style), (refuted, "refuted", red style)
    , (unknown, "unknown", yellow style), (defects, "DEFECT", magenta style) ]

  notes =
    [ "skipped: " <> countOf refusedCount "#ASSERT REFUSED" <> " (" <> surface.evaluatorName <> " checks those)" | refusedCount > 0 ]
    <> [ "rules from imported files, read without checking them for errors they can raise: " <> Text.intercalate ", " (map quote crossNames)
       | not (null crossNames) ]
    <> maybe [] solverLines solvers

  solverLines s =
    ("solver: " <> s.srFirst)
      : case s.srSecond of
          Just (Right v) ->
            [ "second solver: " <> v <> ", asked where " <> s.srFirstName <> " gave no answer: " <> countOf s.srReached "obligation" ]
          Just (Left why) ->
            [ "second solver: " <> why <> ", so " <> countOf s.srReached "obligation" <> " " <> s.srFirstName
                <> " gave no answer to " <> (if s.srReached == 1 then "was" else "were") <> " not retried" ]
          Nothing -> []

  proved = count \case Proved {} -> True; _ -> False
  refuted = count \case Refuted _ _ -> True; _ -> False
  unknown = count \case Unknown _ -> True; _ -> False
  defects = count \case Defect _ -> True; _ -> False
  evaluated = count \case Evaluated _ _ -> True; _ -> False
  evalFailed = count \case Evaluated o _ -> o `elem` [OFails, OError]; _ -> False
  count p = length (filter (p . (.rowResult)) rows)
  quote t = "`" <> t <> "`"

reportJson :: Text -> [Row] -> Int -> [Text] -> Maybe SolverReport -> Aeson.Value
reportJson file rows refusedCount crossNames solvers =
  Aeson.object
    [ "file" Aeson..= file
    , "ok" Aeson..= (exitFor rows == ExitSuccess)
    , "assertions" Aeson..= map rowJson rows
    , "refusedAssertionsSkipped" Aeson..= refusedCount
    , "unfoldedFromImports" Aeson..= crossNames
    , "solvers" Aeson..= maybe [] solverJson solvers
    , "summary" Aeson..= Aeson.object
        [ Key.fromText w Aeson..= length [ () | r <- rows, Text.toLower (verdictWord r.rowResult) == w ]
        | w <- ["proved", "refuted", "unknown", "defect", "holds", "fails", "error", "refused"] ]
    ]
 where
  rowJson r =
    Aeson.object $
      [ "range" Aeson..= fmap prettySrcRange r.rowRange
      , "line" Aeson..= fmap (\rg -> rg.start.line) r.rowRange
      , "assertion" Aeson..= r.rowText
      , "verdict" Aeson..= Text.toLower (verdictWord r.rowResult)
      ]
      <> verdictFields r.rowResult
      <> maybe [] askedFields r.rowAsked
  verdictFields = \case
    Proved n skipped stopped ->
      [ "samplePointsChecked" Aeson..= n ]
      <> [ "detail" Aeson..= Text.intercalate "; " ns | let ns = proofCheckNotes skipped stopped, not (null ns) ]
    Refuted cex said ->
      [ "counterexample" Aeson..= Aeson.object [ Key.fromText n Aeson..= v | (n, v) <- cex ]
      , "detail" Aeson..= said ]
    Unknown why -> [ "detail" Aeson..= why ]
    Defect why -> [ "detail" Aeson..= why ]
    Evaluated _ what -> [ "detail" Aeson..= what ]
  askedFields a =
    [ "answeredBy" Aeson..= fmap fst a.askedBy
    , "noAnswerFrom" Aeson..= [ Aeson.object [ "solver" Aeson..= n, "reason" Aeson..= why ] | (n, why) <- a.askedNoAnswer ]
    ]
  solverJson s =
    [ Aeson.object [ "version" Aeson..= s.srFirst, "role" Aeson..= ("first" :: Text) ] ]
    <> case s.srSecond of
         Just (Right v) -> [ Aeson.object [ "version" Aeson..= v, "role" Aeson..= ("second" :: Text), "asked" Aeson..= s.srReached ] ]
         _ -> []

exitFor :: [Row] -> ExitCode
exitFor rows
  | has \case Defect _ -> True; _ -> False = ExitFailure 4
  | has \case Refuted _ _ -> True; _ -> False = ExitFailure 2
  -- an #ASSERT the evaluator itself found FALSE, or that raised, fails the
  -- file as a refutation does, so `l4 prove f && deploy` cannot pass it
  | has \case Evaluated o _ -> o `elem` [OFails, OError]; _ -> False = ExitFailure 2
  | has \case Unknown _ -> True; _ -> False = ExitFailure 3
  | otherwise = ExitSuccess
 where
  has p = any (p . (.rowResult)) rows
