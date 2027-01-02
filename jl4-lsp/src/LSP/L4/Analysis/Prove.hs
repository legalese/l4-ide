{-# LANGUAGE PatternSynonyms #-}
-- | Decide, with an SMT solver, the @#ASSERT@s the evaluator cannot, and, when
-- asked, whether every rule answers for every input.
--
-- An @#ASSERT@ that reads an @ASSUME@ is a statement about every value of it,
-- so evaluation, which needs a value, cannot be relied on to decide it: @l4
-- run@ usually stops with "assertion could not be evaluated ... it is an
-- assumed term" (an @EvalException@ of kind 'Stuck'), and sometimes answers
-- TRUE or FALSE from the value it does not have.
-- This command writes each such assertion as SMT-LIB2 ("L4.Prove.Lower"),
-- asks a solver whether its negation has a solution, and reports a verdict. The
-- evaluator tries its sample values first, and one at which the assertion fails
-- settles it without a solver. The verdicts are:
--
-- [@proved@] it has none: the assertion holds for every value of what it reads.
-- [@partial@] it has none within limits the report names: where rules call
--   themselves no deeper than the depth, and where they give an answer.
-- [@refuted@] there are values at which it does not hold, and the evaluator,
--   run at those values, agrees.
-- [@unknown@] none of these, with every reason.
--
-- and @DEFECT@: the solver and the evaluator disagree, though nothing was left
-- open between them. That is a bug in this command, and it is reported as one
-- rather than resolved in either's favour.
--
-- The evaluator has the last word on every counterexample, and spot-checks
-- every proof at up to 64 points. It also looks for a counterexample of its
-- own at those points where the solver has no answer, or has one that what
-- was left open may have made up. So what the lowering cannot write down
-- never makes a wrong verdict, only a less certain one.
--
-- A proof that holds only as the rules count a day that a month does not have is
-- said to be one, with a date ('missingDayMatters').
--
-- The solver is a subprocess reading SMT-LIB2 text, never a library
-- ("LSP.L4.Analysis.Solver"). Where the first gives no answer, the second, if
-- there is one, is given the same script. A solver that answers with output
-- that cannot be read is a defect, and the second is not asked.
--
-- Questions are asked of a few solvers at a time ('askingAtOnce'). The
-- evaluator takes one question at a time: evaluations share the values the
-- imports evaluate to, and two that need one value at once would each see the
-- other working it out.
--
-- Each evaluation, an @#ASSERT@ that reads no @ASSUME@ among them, is given
-- @--timeout@ seconds and 'evaluationMemory': one that does not finish is not
-- an answer. The evaluator runs in safe mode, so @FETCH@ and @POST@ make no
-- request.
--
-- This module is the engine and its two reports, JSON and text, shared by
-- @l4 prove@ and the language server's @l4/prove@ request.
module LSP.L4.Analysis.Prove
  ( ProveConfig (..)
  , defaultProveConfig
  , ProveInputs (..)
  , Lowered
  , lowerQuestions
  , obligationsOf
  , scriptText
  , conditionScripts
  , ProveReport (..)
  , proveModule
  , reportOf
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
  , Verdict (..)
  , Outcome (..)
  , ProofCheck (..)
  , Row (..)
  , Asked
  , verdictWord
  , proofNote
  , hoverText
  ) where

import Base
import qualified Base.Text as Text
import Control.Applicative ((<|>))
import Control.Concurrent.Async (concurrently, mapConcurrently)
import Control.Concurrent.MVar (MVar, newMVar, withMVar)
import Control.Concurrent.QSem (newQSem, signalQSem, waitQSem)
import Control.Exception (bracket_, evaluate)
import qualified Data.Aeson as Aeson
import qualified Data.Aeson.Key as Key
import Data.Functor ((<&>))
import Data.Char (isAlphaNum, toUpper)
import Data.Int (Int64)
import qualified Data.IntSet as IntSet
import qualified Data.Map.Strict as Map
import qualified Data.Set as Set
import GHC.Clock (getMonotonicTime)
import System.Exit (ExitCode (..))

import qualified LSP.L4.Rules as Rules
import LSP.L4.Analysis.EnvReads (envReads, envSentence)

import L4.Annotation (emptyAnno, rangeOf)
import L4.Evaluate.ValueLazy (NF (..), Value (ValAssumed))
import L4.Elaborate (elaborateUpdates)
import L4.EvaluateLazy.Machine (pattern ValBool)
import L4.EvaluateLazy
  ( AssertionOutcome (..)
  , EvalConfig (..)
  , EvalDirectiveResult (..)
  , EvalDirectiveValue (..)
  , ReductionOutcome (..)
  , execEvalDirectivesThrough
  , execEvalExprInContextOfModule
  , keepDirectives
  , prettyAssertionOutcome
  )
import L4.EvaluateLazy.Exceptions (Budget (..), EvalException (..), MemoryMeasure (..), Refusal (..), UserEvalException (..), isLimitStop, prettyEvalException, prettyRefusal, stopsTheRun)
import L4.Parser.SrcSpan (SrcPos (..), SrcRange (..), prettySrcRange)
import L4.Print (prettyLayout)
import L4.Prove.Pin (olderZ3Line, pinnedZ3)
import L4.Prove.Lower
import L4.Prove.Sample (combineValues)
import L4.Prove.Smt
import L4.Prove.Values
import L4.Syntax
import qualified L4.TypeCheck.Environment as TC

import LSP.L4.Analysis.Limits
import LSP.L4.Analysis.Load
import LSP.L4.Analysis.Reason
import LSP.L4.Analysis.Report
import LSP.L4.Analysis.Solver

----------------------------------------------------------------------------
-- Configuration, inputs and a run
----------------------------------------------------------------------------

data ProveConfig = ProveConfig
  { timeout :: Int
    -- ^ seconds for each solver, and each evaluator check, per question
  , depth   :: Int
    -- ^ how often a rule that calls itself is written out
  , everyRule :: Bool
    -- ^ ask of every rule too whether it answers for every input
  , solvers :: [SolverKind]
    -- ^ the solvers to ask, in order; empty for z3, then cvc5 if installed
  , solverFirst :: Bool
    -- ^ leave the values that the evaluator tries until a solver has answered:
    -- where the two read a rule differently, that then shows
  , memoryCap :: Int64
    -- ^ how much more memory one evaluation may keep before this gives it up,
    -- on top of whatever limit the evaluator's configuration holds it to
  , surface :: Surface
  }

defaultProveConfig :: Surface -> ProveConfig
defaultProveConfig s = ProveConfig
  { timeout = 10
  , depth = defaultDepth
  , everyRule = False
  , solvers = []
  , solverFirst = False
  , memoryCap = evaluationMemory
  , surface = s
  }

-- | What a run reads: the file as loaded, the evaluator's configuration (safe
-- mode is the caller's to set), and the text that was checked.
data ProveInputs = ProveInputs
  { evalConfig :: EvalConfig
  , loaded     :: Loaded
  , source     :: Maybe Text
  }

----------------------------------------------------------------------------
-- The questions
----------------------------------------------------------------------------

-- | Something to decide for every value of what it reads.
data Question = Question
  { asks   :: Asks
  , range  :: Maybe SrcRange
  , text   :: Text
    -- ^ what is claimed, as the report shows it
  , expr   :: Expr Resolved
    -- ^ what the evaluator is given
  , solved :: Expr Resolved
    -- ^ the same as a solver is asked it ('supplying')
  , inputs :: [Input]
    -- ^ those of its inputs that are no ASSUME
  , goal   :: Goal
  }

data Asks
  = AnAssert
  | WhetherAnswers Text
    -- ^ whether this rule answers for every input
  | WhetherEver Text Bool
    -- ^ whether this rule is this for every input
  deriving stock (Eq)

-- | Each question, with what decides it.
type Lowered = [(Question, Decider)]

data Decider
  = Settled Verdict
    -- ^ nothing more is asked
  | ByEvaluator
  | BySolver Obligation

lowerQuestions :: ProveConfig -> ProveInputs -> Lowered
lowerQuestions cfg inp =
  [ (q, classify program cfg.depth q) | q <- asserts <> [ q | cfg.everyRule, q <- ruleQuestions program tc ] ]
 where
  -- an #ASSERT with a @BUT WITH@ in it is lowered as the call it means, as
  -- the rules are ('programOf')
  checked = inp.loaded.checked
  tc = checked { Rules.module' = elaborateUpdates checked.module' }
  program = programAt inp
  asserts = assertQuestions inp.source tc checked { Rules.module' = elaborateUpdates (supplying checked.module') }

-- | The second file is the first as a solver is asked it ('supplying'), its
-- @#ASSERT@s in the same order.
assertQuestions :: Maybe Text -> Rules.TypeCheckResult -> Rules.TypeCheckResult -> [Question]
assertQuestions source tc asked =
  [ Question { asks = AnAssert, range = r, text = "#ASSERT " <> assertionText source r e, expr = e, solved = e', inputs = [], goal = IsTrue }
  | ((r, e), (_, e')) <- zip (assertsOf tc) (assertsOf asked) ]

assertsOf :: Rules.TypeCheckResult -> [(Maybe SrcRange, Expr Resolved)]
assertsOf tc = [ (rangeOf ann, e) | Assert ann e <- _foldNodeType (: []) tc.module' :: [Directive Resolved] ]

-- | For each rule that has an input: does it answer for every one, and, if it
-- answers TRUE or FALSE, does it ever answer each?
ruleQuestions :: ProveEnv -> Rules.TypeCheckResult -> [Question]
ruleQuestions program tc =
  concat
    [ question (WhetherAnswers name) ("`" <> name <> "` answers for every input") Answers call
        : concat
            [ [ question (WhetherEver name True) ("`" <> name <> "` is always TRUE") IsTrue call
              , question (WhetherEver name False) ("`" <> name <> "` is always FALSE") IsTrue (Not emptyAnno call) ]
            | Just (TyApp _ t []) <- [r.returns], getUnique t == TC.booleanUnique ]
    | r <- rulesOf tc
    , not (null r.inputs && null (assumesReadBy program r.body))
    , not (returnsDeontic r)
    , let name = nameToText (getOriginal r.called)
          params = map fst r.inputs
          call = App emptyAnno r.called [ App emptyAnno x [] | Input (x : _) _ <- params ]
          question a t g e = Question { asks = a, range = r.range, text = t, expr = e, solved = e, inputs = params, goal = g } ]
 where
  returnsDeontic r = case r.returns of
    Just (TyApp _ t _) -> getUnique t == TC.contractUnique
    _ -> False

-- | What a solver would be asked.
obligationsOf :: Lowered -> [(Maybe SrcRange, Text, Obligation)]
obligationsOf lowered = [ (q.range, q.text, ob) | (q, BySolver ob) <- lowered ]

----------------------------------------------------------------------------
-- A run
----------------------------------------------------------------------------

data ProveReport = ProveReport
  { config       :: ProveConfig
  , rows         :: [Row]
  , refusedCount :: Int
    -- ^ @#ASSERT REFUSED@s, which are not proved
  , ignored      :: [(Text, Text)]
    -- ^ fields of the inputs, with their types, that the solver is told nothing
    -- of and no question reads
  , leftOut      :: [LeftOut]
  , solverInfo   :: Maybe SolverReport
  }

-- | Decide every @#ASSERT@: the evaluator's where it reads no ASSUME, a
-- solver's (checked by the evaluator) where it does; and every rule, when
-- asked. 'Left' when a solver is needed and cannot be used, in a sentence for
-- the reader.
proveModule :: ProveConfig -> ProveInputs -> IO (Either Text ProveReport)
proveModule cfg inp = do
  let lowered = lowerQuestions cfg inp
      needSolver = or [ True | (_, BySolver _) <- lowered ]
  mchain <- if needSolver then resolveChain cfg.surface cfg.solvers else pure (Left "")
  case mchain of
    Left why | needSolver -> pure (Left why)
    _ -> do
      desk <- newDesk cfg inp
      evaluated <- evaluateAssertions cfg inp (Set.fromList [ r | (q, ByEvaluator) <- lowered, Just r <- [q.range] ])
      slots <- newQSem =<< askingAtOnce
      answers <- for' lowered \(q, c) -> case (c, mchain) of
        (BySolver ob, Right chain) -> bracket_ (waitQSem slots) (signalQSem slots) (fmap Just <$> decide desk chain q ob)
        (BySolver _, Left why) -> pure (Unknown why [] 0, Nothing)
        (ByEvaluator, _) -> pure (fromMaybe (Unknown "the evaluator reported no result for this #ASSERT" [] 0) ((`Map.lookup` evaluated) =<< q.range), Nothing)
        (Settled v, _) -> pure (v, Nothing)
      let report = reportOf cfg inp lowered answers
      info <- either (const (pure Nothing)) (fmap Just . solverReport report.rows) mchain
      pure (Right report { solverInfo = info })
 where
  for' = flip mapConcurrently

-- | The report on a file whose questions came to these verdicts, in order, as
-- 'proveModule' puts one together, with no word yet of the solvers. Nothing
-- here is evaluated, so a test can say what is reported of a file that must not
-- be run.
reportOf :: ProveConfig -> ProveInputs -> Lowered -> [(Verdict, Maybe Asked)] -> ProveReport
reportOf cfg inp lowered answers =
  ProveReport
    { config = cfg
    , rows = rowsOf [ (q, (sayingEnv inp q v, asked)) | ((q, _), (v, asked)) <- zip lowered answers ]
    , refusedCount = length [ () | AssertRefused {} <- directives ]
    , ignored = nubOrd [ f | (_, BySolver ob) <- lowered, f <- ob.obIgnored ]
    , leftOut = inp.loaded.leftOut
    , solverInfo = Nothing
    }
 where
  directives = _foldNodeType (: []) inp.loaded.checked.module' :: [Directive Resolved]

-- | A verdict that the evaluator gave says so where what was asked about uses
-- @ENV@: the answer may be this machine's and not the file's. A proof is the
-- solver's, which takes what @ENV@ gives as any text at all, so it holds on
-- every machine and says nothing of this one.
sayingEnv :: ProveInputs -> Question -> Verdict -> Verdict
sayingEnv inp q verdict = case envReads modules q.expr of
  [] -> verdict
  names ->
    let note = envSentence (claimed q) names
        after said = Text.dropWhileEnd (== '.') said <> ". " <> note
    in case verdict of
      Refuted cex said -> Refuted cex (after said)
      Evaluated o said -> Evaluated o (after said)
      Proved _ -> verdict
      Partial c limits beyond -> Partial c { usesEnv = Just note } limits beyond
      Unknown {} -> verdict
      Defect _ -> verdict
 where
  modules = inp.loaded.checked.module' : map (.module') inp.loaded.checked.dependencies

-- | The evaluator's verdict on the @#ASSERT@s at these places.
evaluateAssertions :: ProveConfig -> ProveInputs -> Set SrcRange -> IO (Map SrcRange Verdict)
evaluateAssertions cfg inp places
  | null places = pure Map.empty
  | otherwise = Map.fromList . catMaybes <$>
      execEvalDirectivesThrough verdictAt inp.evalConfig tc.entityInfo inp.loaded.importEnv (keepDirectives asked tc.module')
 where
  tc = inp.loaded.checked
  seconds = fromIntegral cfg.timeout
  asked d = maybe False (`Set.member` places) (rangeOf d)
  verdictAt place run = do
    r <- keeping cfg.memoryCap seconds (crashSaid (run >>= evaluate . force))
    pure ((, verdict r) <$> place)
  verdict = \case
    Left stopped -> Unknown "the evaluator gave no answer" [Reason ("it " <> why) Nothing advice] 0
      where (why, advice) = stoppedSaid cfg seconds stopped
    Right (Left crash) -> Unknown ("the evaluator " <> crash) [] 0
    Right (Right d) -> case d.result of
      Assertion Holds -> Evaluated OHolds heldSaid
      Assertion Fails -> Evaluated OFails "the evaluator found it FALSE"
      Assertion a@(FailsBecause _) -> Evaluated OFails (oneLine (prettyAssertionOutcome a))
      -- a refusal is a designed outcome, exit 0, as under `l4 run`
      Assertion (Refused r) -> Evaluated ORefused (oneLine (Text.unlines (prettyRefusal r)))
      Assertion (Errored exc)
        | stoppedByLimit exc ->
            Unknown ("the evaluator stopped at a limit before it could decide it: " <> oneLine (Text.unlines (prettyEvalException exc))) [] 0
        | otherwise -> Evaluated OError (oneLine (Text.unlines (prettyEvalException exc)))
      Assertion a@(Undetermined _) -> Evaluated OError (oneLine (prettyAssertionOutcome a))
      Reduction _ -> Unknown "the evaluator reported this #ASSERT as an #EVAL" [] 0

-- | What is said of an @#ASSERT@ that the evaluator found TRUE, and no more.
heldSaid :: Text
heldSaid = "the evaluator found it TRUE"

-- | Whether an evaluation ended at a limit of the evaluator's (a count, time or
-- memory, or the depth of its stack), or was not done because the run had
-- stopped at one. That is no answer: the rule neither raised nor failed.
stoppedByLimit :: EvalException -> Bool
stoppedByLimit exc = isLimitStop exc || case exc of
  UserEvalException (StackOverflow _) -> True
  _ -> False

-- | How much more memory one evaluation may keep. The deepest recursion that the
-- evaluator allows keeps some 300 MiB, so what this stops has no end.
evaluationMemory :: Int64
evaluationMemory = 768 * 1024 * 1024

-- | What to say of an evaluation that was stopped, and what to do about it.
stoppedSaid :: ProveConfig -> Double -> Stopped -> (Text, Text)
stoppedSaid cfg seconds = \case
  OutOfTime -> ("did not finish within " <> showSeconds seconds, "raise " <> cfg.surface.option "timeout")
  OutOfMemory -> ("ran out of memory", "look for a rule that calls itself with no end")

-- | One row for each @#ASSERT@ and each rule. What a rule can answer is said in
-- its row.
rowsOf :: [(Question, (Verdict, Maybe Asked))] -> [Row]
rowsOf answered =
  [ Row { rowRange = q.range, rowText = q.text, rowResult = v, rowAsked = asked, rowRule = rule, rowAlways = always }
  | (q, (v, asked)) <- answered
  , (rule, always) <- case q.asks of
      AnAssert -> [(Nothing, Nothing)]
      WhetherAnswers name -> [(Just name, listToMaybe [ b | (q', (v', _)) <- answered, WhetherEver n b <- [q'.asks], n == name, q'.range == q.range, everywhere v' ])]
      WhetherEver _ _ -> [] ]
 where
  -- also where all that is left open is whether the rule REFUSEs
  everywhere = \case
    Proved {} -> True
    Partial _ limits _ -> limits == [whereItAnswers]
    _ -> False

-- | 1 when part of the file has an error, whatever the rest came to; else 0
-- when nothing is refuted, unknown, partial or in defect; 2 for a refutation, or
-- an #ASSERT the evaluator found FALSE or that raised; 3 for an unknown or
-- partial and none of those; 4 for a defect.
proveStatus :: ProveReport -> ExitCode
proveStatus r
  | not (null r.leftOut) = ExitFailure 1
  | has \case Defect _ -> True; _ -> False = ExitFailure 4
  | has \case Refuted _ _ -> True; _ -> False = ExitFailure 2
  -- an #ASSERT the evaluator itself found FALSE, or that raised, fails the
  -- file as a refutation does, so `l4 prove f && deploy` cannot pass it
  | has \case Evaluated o _ -> o `elem` [OFails, OError]; _ -> False = ExitFailure 2
  | has \case Unknown {} -> True; Partial {} -> True; _ -> False = ExitFailure 3
  | otherwise = ExitSuccess
 where
  has p = any (p . (.rowResult)) r.rows

----------------------------------------------------------------------------
-- One assertion, for the editor
----------------------------------------------------------------------------

-- | What a hover asks with: each solver, and each evaluator check, gets two
-- seconds, so that a hover answers while it is still wanted. z3 is asked
-- first, and cvc5, if installed, where z3 gives no answer, as in a run.
hoverProveConfig :: ProveConfig
hoverProveConfig = (defaultProveConfig serverSurface) { timeout = 2 }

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
-- kept, as a timeout or a defect may not happen again, and only where the
-- script says everything: what a script leaves open may change without it. It
-- holds 'cacheSize' verdicts, and starts again empty when full.
newtype ProofCache = ProofCache (IORef (Map (Text, [Text]) (Verdict, Asked)))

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
  fmap said <$> case [ (r, q, c) | (q, c) <- lowerQuestions cfg { everyRule = False } inp, Just r <- [q.range], at r ] of
    (r, _, Settled v) : _ -> pure (Just (r, v, Nothing))
    (r, q, BySolver ob) : _ -> (\(v, asked) -> Just (r, v, asked)) <$> do
        -- a text is a number in the script, and a counterexample shows the text
        let key = (renderScript (obligationScript Anywhere ob), ob.obTexts)
            exact = null ob.obGaps
        Map.lookup key <$> readIORef cache >>= \case
          Just (v, asked) | exact -> pure (v, Just asked)
          _ -> resolveChain cfg.surface cfg.solvers >>= \case
            Left why -> pure (Unknown ("no solver was asked: " <> why) [] 0, Nothing)
            Right chain -> do
              desk <- newDesk cfg inp
              (v, asked) <- decide desk chain q ob
              when (exact && definite v) $ atomicModifyIORef' cache \m ->
                (Map.insert key (v, asked) (if Map.size m >= cacheSize then Map.empty else m), ())
              pure (v, Just asked)
    _ -> pure Nothing
 where
  -- as in 'reportOf'
  said (r, v, asked) = case [ q | (q, _) <- lowerQuestions cfg { everyRule = False } inp, q.range == Just r ] of
    q : _ -> (r, sayingEnv inp q v, asked)
    [] -> (r, v, asked)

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
    -- a warning sign and not a tick: the proof is of a claim that says nothing
    Proved c | c.hollow == Just conditionNeverTrue -> "\x26A0\xFE0F assertion is proved, but its condition is never TRUE"
    Proved {} -> "\x2705 assertion is proved"
    Partial {} -> "\x2754 assertion is proved in part"
    Refuted _ _ -> "\x274C assertion is refuted"
    Unknown {} -> "\x2754 assertion is undecided"
    Defect _ -> "\x26A0\xFE0F assertion is undecided"
    Evaluated o _ -> case o of
      OHolds -> "\x2705 assertion satisfied"
      OFails -> "\x274C assertion failed"
      OError -> "\x26A0\xFE0F assertion could not be evaluated"
      ORefused -> "\x2754 assertion refused"
  (lead, rest) = case v of
    Proved c ->
      ( "No value of what it reads makes it FALSE or makes it RAISE; " <> agreed c <> "."
      , remarks c <> checkNotes c )
    Partial c limits beyond ->
      ( "It holds " <> Text.intercalate ", and " limits <> "; there, " <> agreed c <> "."
      , [ "not covered: " <> b | Just b <- [beyond] ] <> checkNotes c )
    Refuted cex said -> ("Counterexample: " <> showBinding cex, [said])
    Unknown why reasons tried ->
      ( sentence why
      , [ Text.intercalate "\n" (reasonLines plainStyle reasons) | not (null reasons) ]
        <> [ triedNote tried | tried > 0 ]
        <> [ asker <> " gives each solver " <> tshow cfg.timeout <> " s" | isJust masked ] )
    Defect why -> ("A bug in l4 prove, please report it: " <> why, [])
    Evaluated _ what -> (sentence what, [])
  agreed c = "the evaluator agreed at " <> countOf c.agreedAt "point"
  sentence t = case Text.uncons t of
    Just (c, more) | c == '-' -> t
                   | otherwise -> Text.cons (toUpper c) more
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
  = Proved ProofCheck
  | Partial ProofCheck [Text] (Maybe Text)
    -- ^ it holds within these limits (@wherever …@), and an input past them
  | Refuted [(Text, Text)] Text -- ^ the counterexample, and what the evaluator said there
  | Unknown Text [Reason] Int
    -- ^ what is known, every reason there is no more, and at how many points
    -- the evaluator looked for a counterexample and found none
  | Defect Text
  | Evaluated Outcome Text     -- ^ not an obligation: the evaluator's own answer, and its message

-- | What the evaluator made of a proof at the sample points, and what else
-- there is to say of it.
data ProofCheck = ProofCheck
  { agreedAt :: Int
  , everyLength :: Maybe Text
    -- ^ how a proof that the depth does not limit was found
  , hollow :: Maybe Text
    -- ^ why the assertion says nothing about the rules, though it holds
  , untested :: Maybe Text
    -- ^ what in it is not tested, though it holds
  , roundedDay :: Maybe Text
    -- ^ where it would not hold, were a day that a month does not have counted
    -- the other way
  , refuses :: Maybe Text
    -- ^ where a rule ends in a REFUSE
  , usesEnv :: Maybe Text
    -- ^ that what was asked about uses @ENV@ ('sayingEnv')
  , tooLarge :: [Text]
    -- ^ the constructors no sample value could use, because every value built
    -- with one is too large
  , cutShort :: Maybe [Text]
    -- ^ where the check stopped adding points because the values given to the
    -- evaluator came to 'sampleBudget' parts, the constructors no point used
  }

-- | What the evaluator said about an @#ASSERT@ that reads no @ASSUME@.
data Outcome = OHolds | OFails | OError | ORefused
  deriving stock (Eq)

data Row = Row
  { rowRange  :: Maybe SrcRange
  , rowText   :: Text
  , rowResult :: Verdict
  , rowAsked  :: Maybe Asked
    -- ^ 'Nothing' for an #ASSERT no solver was asked about
  , rowRule   :: Maybe Text
    -- ^ the rule, for a row that is about one and no #ASSERT
  , rowAlways :: Maybe Bool
    -- ^ what the rule answers for every input, if it is one answer
  }

-- | The solvers a question reached, in the order asked: those that gave no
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

-- | What decides a question, and if that is a solver, its lowering.
--
-- An #ASSERT that reads an ASSUME says something about every value the ASSUME
-- could take, so what the evaluator made of it, with no value, is not an
-- answer, whatever it is. Usually it stops with 'Stuck' ("it is an assumed
-- term"). But the evaluator does not stop everywhere: an assumed term that
-- reaches a ROUND makes it raise a type error, one that is the scrutinee of a
-- CONSIDER with an OTHERWISE arm makes it take that arm, and one on the right
-- of an EQUALS is reported as an equality on types that do not support it. So
-- the assertion is a solver's, and the evaluator is asked again, at values,
-- once the solver has answered.
classify :: ProveEnv -> Int -> Question -> Decider
classify program depth q
  | q.asks /= AnAssert || not (null (assumesReadBy program q.solved)) =
      case lowerObligation program depth q.inputs q.goal q.solved of
        Left why -> Settled (Unknown why [] 0)
        Right ob -> case duplicateDeclarations ob.obPreamble of
          [] -> BySolver ob
          -- a duplicate binder is shadowed silently by the solver, so it is a
          -- defect in this command whatever the solver would answer
          ds -> Settled (Defect ("the emitted script declares " <> Text.intercalate ", " ds <> " twice"))
  | otherwise = ByEvaluator

----------------------------------------------------------------------------
-- Solving, and the two-oracle check
----------------------------------------------------------------------------

-- | What @--emit-smt@ writes: the one question, or, where it has limits, the
-- question within them, and then the question without.
scriptText :: Obligation -> Search -> Maybe SrcRange -> Text -> Text
scriptText ob search at what =
  "; l4 prove: the negation of " <> what <> ", at " <> maybe "?" prettySrcRange at <> "\n" <> renderScript (obligationScript search ob)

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

-- | What answering a question takes: the configuration, the file, and the
-- turn to use the evaluator.
data Desk = Desk
  { cfg     :: ProveConfig
  , inp     :: ProveInputs
  , turn    :: MVar ()
  }

-- | The program, at the time that the run is given, if it is given one.
programAt :: ProveInputs -> ProveEnv
programAt inp = maybe id atTime inp.evalConfig.evalTime (suppliedProgramOf inp.loaded.checked)

newDesk :: ProveConfig -> ProveInputs -> IO Desk
newDesk cfg inp = Desk cfg inp <$> newMVar ()

-- | Decide one question, and say of an assertion that holds whether it says
-- anything.
decide :: Desk -> Chain -> Question -> Obligation -> IO (Verdict, Asked)
decide desk chain q ob = settled desk chain q ob >>= \case
  (Proved c, asked) | q.asks == AnAssert -> do
    (says, turns) <- concurrently (hollowness desk chain q ob) (missingDayMatters desk chain q)
    pure case says of
      Left defect -> (Defect defect, asked)
      Right (why, left) -> (Proved c { hollow = why, untested = left, roundedDay = turns }, asked)
  (Proved c, asked) | WhetherAnswers _ <- q.asks -> do
    at <- refusal desk chain q
    pure (Proved c { refuses = at }, asked)
  -- No solver settled it, and no value tried refutes it. The evaluator may find
  -- it TRUE with no value for its inputs, as @l4 run@ does, above all where the
  -- answer never comes to them: a rule names an ASSUME where it has no answer
  -- yet. Not where the time is an input, which it would take to be now.
  (unsettled@Unknown {}, asked) | q.asks == AnAssert, not (any isClock ob.obFree) ->
    evaluateAt desk q (fromIntegral desk.cfg.timeout) [] <&> \case
      (_, EvHolds) -> (Evaluated OHolds "the evaluator found it TRUE without a value for what it reads", asked)
      _ -> (unsettled, asked)
  other -> pure other

-- | Where an assertion that holds would be FALSE if a day that a month does not
-- have were counted the other way: what it says is then up to how the text is
-- read. No rule counts it that way, so the evaluator cannot be asked.
missingDayMatters :: Desk -> Chain -> Question -> IO (Maybe Text)
missingDayMatters desk chain q = case lowerMissingDay (programAt desk.inp) desk.cfg.depth q.inputs "the assertion" [q.solved] of
  Nothing -> pure Nothing
  Just md -> readReply False md.mdSpace <$> chain.chFirst.solverRun (min 2 desk.cfg.timeout) (renderScript md.mdScript) <&> \case
    GotSat pairs | Right p <- pointOf md.mdSpace pairs ->
      Just ("it holds because " <> countedAs md.mdCounted <> "; " <> countedElse md.mdCounted <> ", it would be FALSE at " <> showBinding (showPoint p))
    _ -> Nothing

-- | The limit of a proof about rules that may REFUSE.
whereItAnswers :: Text
whereItAnswers = "wherever the rules answer rather than REFUSE"

-- | Where a rule that never raises ends in a REFUSE: that is an answer it means
-- to give, and one worth seeing.
refusal :: Desk -> Chain -> Question -> IO (Maybe Text)
refusal desk chain q = case lowerRefusal (programAt desk.inp) desk.cfg.depth q.inputs q.solved of
  Nothing -> pure Nothing
  Just (ob, script) -> readReply False ob <$> chain.chFirst.solverRun desk.cfg.timeout (renderScript script) >>= \case
    GotUnsat -> pure Nothing
    GotSat pairs | Right p <- pointOf ob pairs -> evaluateAt desk q (fromIntegral desk.cfg.timeout) p >>= \case
      (_, EvRefused why) -> do
        (p', why') <- simplest desk q (\case EvRefused w | w == why -> Just w; _ -> Nothing) (p, why)
        pure (Just ("it REFUSEs at " <> showBinding (showPoint p') <> ": " <> why'))
      _ -> pure unsure
    _ -> pure unsure
 where
  unsure = Just "it may REFUSE"

-- | Why an assertion that holds says nothing about the rules: no value meets
-- its condition, whatever they answer, or it holds whatever they answer. The
-- other is what it leaves untested, where it is the rules that never let its
-- condition be TRUE. One that ends in FALSE says just that. Where its
-- condition can be TRUE, the proof is checked at the solver's values too, and
-- what the evaluator says against it there is a 'Left'.
hollowness :: Desk -> Chain -> Question -> Obligation -> IO (Either Text (Maybe Text, Maybe Text))
hollowness desk chain q ob = case conditionOf q.solved of
  Just (condition, end) -> askCondition desk chain q condition >>= \case
    Just (_, GotUnsat)
      | not (callsRules program condition) -> pure (Right (nothing, Nothing))
      | otherwise -> holdsWithoutRules (Not emptyAnno condition) <&> \case
          True -> Right (nothing, Nothing)
          False | isFalse end -> Right (Nothing, Nothing)
                | otherwise -> Right (Nothing, Just ("the rules never make its condition TRUE, so what comes after " <> claimFollows <> " is not tested"))
    Just (met, GotSat pairs) -> atCondition desk q ob met pairs >>= maybe (Right <$> whatever) (pure . Left)
    Just (_, NoAnswer _) -> Right . fmap (<|> Just "whether its condition can ever be TRUE is not known") <$> whatever
    _ -> Right <$> whatever
  Nothing -> Right <$> whatever
 where
  program = programAt desk.inp
  -- the word that the claim follows, in the form that the assertion is written
  claimFollows = case q.solved of
    IfThenElse{} -> "THEN"
    _ -> "IMPLIES"
  nothing = Just conditionNeverTrue
  whatever
    | callsRules program q.solved = holdsWithoutRules q.solved <&> \case
        True -> (Just "it holds whatever the rules say, so it does not test them", Nothing)
        False -> (Nothing, Nothing)
    | otherwise = pure (Nothing, Nothing)
  holdsWithoutRules = maybe (pure False) (uncurry (isUnsat desk chain)) . lowerWithoutRules program q.inputs
  isFalse = \case
    App _ r [] -> getUnique r == TC.falseUnique
    _ -> False

-- | Why a proof of an assertion whose condition is never TRUE says nothing.
conditionNeverTrue :: Text
conditionNeverTrue = "its condition is never TRUE, so it says nothing about the rules"

-- | The proof of an assertion, checked where the solver says its condition can
-- be TRUE, since no sample point may meet it. An input that the condition does
-- not read takes its first sample value. What the evaluator says against the
-- proof there is a defect, as at a sample point. Where the solver's own account
-- is that the condition is not defined there, it is no such point.
atCondition :: Desk -> Question -> Obligation -> Obligation -> [SExpr] -> IO (Maybe Text)
atCondition desk q ob met pairs = case (conditionOf q.expr, pointOf met pairs) of
  (Just (condition, _), Right found') | valueOf pairs definedSymbol /= Just (Atom "false") -> do
    -- All the solver's values, and a sample value for each other input of the
    -- claim, but no second clock: the two scripts may hold the time as TODAY in
    -- one and as NOW in the other.
    let theirs = map (first (.fvUnique)) found'
        fill fv
          | isClock fv, any (isClock . fst) found' = Nothing
          | otherwise = listToMaybe (map (.svExpr) (proofSamples ob fv.fvSort))
        point = [ (fv, x) | fv <- ob.obFree, Just x <- [lookup fv.fvUnique theirs <|> fill fv] ]
             <> [ (fv, x) | (fv, x) <- found', fv.fvUnique `notElem` map (.fvUnique) ob.obFree ]
        at = showBinding (showPoint point)
        answer question = forGoal question . snd <$> evaluateAt desk question (fromIntegral desk.cfg.timeout) point
        unmet said = Just ("the solver says its condition is TRUE at " <> at <> ", but the evaluator " <> said)
        against said = Just ("the solver proved it, but at " <> at <> " the evaluator " <> said)
        exact = null met.obGaps && not met.obCautious
    answer q { expr = condition } >>= \case
      EvHolds -> answer q <&> \case
        EvFails -> against "says it is FALSE"
        EvRaised msg -> against ("says it raises: " <> msg)
        EvRefused msg -> against ("says it refuses: " <> msg)
        EvOther said | null ob.obGaps -> against said
        _ -> Nothing
      EvFails | exact -> pure (unmet "says it is FALSE")
      EvRaised msg | exact -> pure (unmet ("says it raises: " <> msg))
      EvRefused msg | exact, not met.obRefuses -> pure (unmet ("says it refuses: " <> msg))
      _ -> pure Nothing
  _ -> pure Nothing

-- | Whether the condition of an assertion can ever be TRUE, as a solver is
-- asked it. 'Nothing' where it cannot be put to one.
conditionObligation :: ProveEnv -> Int -> Question -> Expr Resolved -> Maybe Obligation
conditionObligation program depth q condition =
  either (const Nothing) Just (lowerObligation program depth q.inputs IsTrue (Not emptyAnno condition))

-- | That question's script, as a run asks it and as @--emit-smt@ writes it.
conditionScript :: Obligation -> Maybe SrcRange -> Text -> Text
conditionScript ob at what =
  "; l4 prove: whether the condition of " <> what <> ", at " <> maybe "?" prettySrcRange at <> ", can ever be TRUE\n" <> renderScript (neverHolds ob)

-- | The first solver's answer to that question, with the obligation that reads
-- it. A 'GotSat' carries the values at which, by the solver's account, the
-- condition is TRUE.
askCondition :: Desk -> Chain -> Question -> Expr Resolved -> IO (Maybe (Obligation, Reply))
askCondition desk chain q condition =
  traverse (\ob -> (ob,) . readReply False ob <$> chain.chFirst.solverRun (min 5 desk.cfg.timeout) (conditionScript ob q.range q.text))
           (conditionObligation (programAt desk.inp) desk.cfg.depth q condition)

-- | The scripts of the questions about conditions: one for each claim that a
-- solver is asked and that has a condition.
conditionScripts :: ProveConfig -> ProveInputs -> Lowered -> [(Maybe SrcRange, Text)]
conditionScripts cfg inp lowered =
  [ (q.range, conditionScript ob q.range q.text)
  | (q, BySolver _) <- lowered
  , q.asks == AnAssert
  , Just (condition, _) <- [conditionOf q.solved]
  , Just ob <- [conditionObligation (programAt inp) cfg.depth q condition]
  ]

-- | What an assertion is about: all that has to hold before it claims
-- anything, for @a IMPLIES (b IMPLIES c)@ both @a@ and @b@, and what it then
-- claims. @IF a THEN b ELSE TRUE@ is the other way to write @a IMPLIES b@.
conditionOf :: Expr Resolved -> Maybe (Expr Resolved, Expr Resolved)
conditionOf = \case
  Implies _ a b -> Just (maybe (a, b) (first (And emptyAnno a)) (conditionOf b))
  IfThenElse _ a b (App _ t []) | getUnique t == TC.trueUnique -> conditionOf (Implies emptyAnno a b)
  App _ r [a, b] | getUnique r == TC.impliesUnique -> conditionOf (Implies emptyAnno a b)
  _ -> Nothing

-- | Whether the first solver finds no solution of a script, in at most a few
-- seconds: what this decides only adds to a verdict, or spares a longer way to
-- one.
isUnsat :: Desk -> Chain -> Obligation -> [SExpr] -> IO Bool
isUnsat desk chain ob script = do
  out <- chain.chFirst.solverRun (min 5 desk.cfg.timeout) (renderScript script)
  pure case readReply False ob out of
    GotUnsat -> True
    _ -> False

-- | The points at which the evaluator is asked, and whether some were left out
-- for their size.
pointsOf :: Obligation -> ([[(FreeVar, SampleValue)]], Bool)
pointsOf ob = withinBudget (samplePoints [ (fv, proofSamples ob fv.fvSort) | fv <- ob.obFree ])

-- | The verdict on a question. The evaluator is asked first, at the points a
-- proof would be checked at anyway: where the assertion fails at one of them,
-- that is quicker to find than for a solver, and simpler to read.
settled :: Desk -> Chain -> Question -> Obligation -> IO (Verdict, Asked)
settled desk chain q ob = go [] tried >>= \case
  Left bad -> pure (bad, Asked [] Nothing)
  Right said -> bySolver desk chain q ob said
 where
  tried = if desk.cfg.solverFirst then [] else map (map (second (.svExpr))) (fst (pointsOf ob))
  go said = \case
    p : more -> second (forGoal q) <$> evaluateAt desk q (min 1 (fromIntegral desk.cfg.timeout)) p >>= \(took, r) -> case failing q p r of
      Just bad -> pure (Left bad)
      Nothing | EvStopped {} <- r -> pure (Right (reverse said))
              | otherwise -> go ((took, r) : said) more
    [] -> pure (Right (reverse said))

-- | A rule that REFUSEs has answered.
forGoal :: Question -> EvalAt -> EvalAt
forGoal q r = case r of
  EvRefused _ | q.goal == Answers -> EvHolds
  EvUnread _ | q.goal == Answers -> EvHolds
  _ -> r

-- | A counterexample that is the evaluator's own, and no solver's.
found :: Question -> [(FreeVar, Expr Resolved)] -> Text -> Verdict
found q p how = Refuted (showPoint p) ("the evaluator found this one: " <> claimed q <> " " <> how)

failing :: Question -> [(FreeVar, Expr Resolved)] -> EvalAt -> Maybe Verdict
failing q p = \case
  EvFails -> Just (found q p "is FALSE there")
  EvRaised msg -> Just (found q p ("raises there: " <> msg))
  _ -> Nothing

claimed :: Question -> Text
claimed q = case q.asks of
  AnAssert -> "the assertion"
  _ -> "the rule"

showPoint :: [(FreeVar, Expr Resolved)] -> [(Text, Text)]
showPoint p = [ (quoteName fv.fvName <> fv.fvWhere, showValue x) | (fv, x) <- p ]

-- | The verdict where the first points show nothing, given what the evaluator
-- said at them: for every length of a list at once, where that
-- can be shown; else within its limits first, where it has any, since only a
-- counterexample within them can be believed, and then without.
bySolver :: Desk -> Chain -> Question -> Obligation -> [(Double, EvalAt)] -> IO (Verdict, Asked)
bySolver desk chain q ob said0 = do
  shown <- if ob.obDeep then firstShown (lowerInductions (programAt desk.inp) q.inputs q.goal q.solved ob) else pure Nothing
  case shown of
    Just i -> (, Asked [] (Just (chain.chFirst.solverName, "unsat"))) <$> proof \c -> Proved c { everyLength = Just (shownBy i) }
    Nothing
      | obBounded ob -> do
          (within, asked) <- asking Within
          -- what was left out as a REFUSE may be one that no rule reads
          unread <- case within of
            GotUnsat | ob.obRefuses, ob.obCautious -> failsUnread
            _ -> pure (Right True)
          let partProof = proofWithin False ob.obDeep . partial (either (const True) id unread)
          case within of
            GotUnsat | Left bad <- unread -> pure (bad, asked)
            GotUnsat -> do
              (anywhere, asked') <- asking Anywhere
              let both = asked { askedNoAnswer = nubOrd (asked.askedNoAnswer <> asked'.askedNoAnswer) }
              (, both) <$> case anywhere of
                GotUnsat -> proof Proved
                GotSat pairs -> either (const (partProof Nothing)) (beyond partProof) (point pairs)
                NoAnswer _ -> partProof Nothing
                Unreadable why -> pure (Defect why)
            _ -> (, asked) <$> onward within
      | otherwise -> do
          (reply, asked) <- asking Anywhere
          (, asked) <$> case reply of
            GotUnsat -> proof Proved
            _ -> onward reply
 where
  cfg = desk.cfg

  -- a value at which it is FALSE, among those where a part that no rule reads
  -- would REFUSE, or whether there is none
  failsUnread = case lowerLoosely (programAt desk.inp) cfg.depth q.inputs q.goal q.solved of
    Right loose -> readReply False loose <$> chain.chFirst.solverRun cfg.timeout (renderScript (obligationScript FalseWithin loose)) >>= \case
      GotUnsat -> pure (Right True)
      GotSat pairs | Right binding <- pointOf loose pairs -> evalFor allowed binding >>= \case
        EvFails -> Left . (\(p, _) -> Refuted (showPoint p) ("the evaluator agrees: " <> what <> " is FALSE there"))
          <$> simplest desk q (\case EvFails -> Just (); _ -> Nothing) (binding, ())
        _ -> pure (Right False)
      _ -> pure (Right False)
    Left _ -> pure (Right False)

  firstShown = \case
    [] -> pure Nothing
    i : more -> allM (isUnsat desk chain ob) i.inScripts >>= \ok -> if ok then pure (Just i) else firstShown more
  allM p = \case
    [] -> pure True
    x : xs -> p x >>= \ok -> if ok then allM p xs else pure False
  shownBy i
    | i.inIsList = "for every length of " <> i.inOver <> ": it holds for an empty list, and one more item never breaks it"
    | otherwise = "for every size of " <> i.inOver <> ": it holds for the smallest, and building on one never breaks it"

  limits allRead =
    [ "wherever no rule calls itself more than " <> tshow ob.obDepth <> " times (" <> deeper cfg.surface cfg.depth ob <> ")"
    | ob.obDeep ]
    <> [ if allRead then whereItAnswers else "wherever the rules answer, and no value they build has a part that REFUSEs" | ob.obRefuses ]

  onward = \case
    -- a value that cannot be written may not be the only one
    GotSat pairs -> case point pairs of
      Right p -> replay (saysOf pairs) p
      Left why -> others inOtherValues
       where
        others [] = searched (Unknown why [])
        others (values : more) = among values >>= \case
          GotSat pairs' | Right p <- point pairs' -> replay (saysOf pairs') p
          _ -> others more
    NoAnswer why -> searched (Unknown why (slow why <> open))
    Unreadable why -> pure (Defect why)
    GotUnsat -> proof Proved

  open = gapReasons cfg.surface cfg.depth ob
  -- a z3 older than the one l4 is tested with is not helped by more time
  oldZ3 = chain.chFirst.solverName == "z3" && isJust (olderZ3Line pinnedZ3 chain.chFirst.solverVersion)
  slow why =
    [ Reason "the solver ran out of time" Nothing ((if oldZ3 then "use a newer z3" else "raise " <> cfg.surface.option "timeout") <> if ob.obDeep then ", or lower " <> cfg.surface.option "depth" <> " (now " <> tshow ob.obDepth <> ")" else "")
    | "timeout" `Text.isPrefixOf` why ]

  -- Ask one solver; where it gives no answer, the next, with the same script
  -- and the whole --timeout. A question no solver answers is unknown for the
  -- first one's reason, and the report adds the others'. The first is asked in
  -- two ways where there are two.
  asking search = go True chain.chFirst []
   where
    go isFirst solver gaveUp = do
      let asked o = scriptText o search q.range q.text
      out <- if isFirst && not (null ob.obOrder)
        then runEitherWay solver cfg.timeout (asked ob) (asked (withoutOrder ob))
        else solver.solverRun cfg.timeout (asked ob)
      case readReply isFirst ob out of
        NoAnswer why -> next isFirst (gaveUp <> [(solver.solverName, why)])
        reply -> pure (reply, Asked gaveUp (Just (solver.solverName, said reply)))
    next wasFirst gaveUp = case chain.chSecond of
      Just sc | wasFirst -> sc.scGet >>= \case
        Right solver -> go False solver gaveUp
        Left _ -> pure (noVerdict gaveUp)
      _ -> pure (noVerdict gaveUp)
    noVerdict gaveUp = (NoAnswer (maybe "no solver gave an answer" snd (listToMaybe gaveUp)), Asked gaveUp Nothing)
    said = \case
      GotUnsat -> "unsat"
      GotSat _ -> "sat"
      _ -> "output that could not be read"

  point = pointOf ob

  -- what the model says of the two parts of the question the script asks for
  saysOf pairs = case (said definedSymbol, said goalSymbol) of
    (Just False, _) -> SaysRaises
    (_, Just True) -> SaysHolds
    _ -> SaysFalse
   where
    said k = valueOf pairs k >>= \case
      Atom "true" -> Just True
      Atom "false" -> Just False
      _ -> Nothing

  what = claimed q

  -- The solver says the assertion fails here. If the evaluator agrees, it is a
  -- counterexample, whatever else was left open. If not, and something was,
  -- the solver may have made up a value for that. If nothing was, one of the
  -- two is wrong. So is the solver's script where it says FALSE and L4 raises:
  -- it misses a way to raise, and could prove too much. The other way round it
  -- is only stricter than L4, which hides nothing.
  replay says binding = evalFor allowed binding >>= \case
    EvFails | exact, says == SaysHolds -> mismatch "says it is FALSE there"
            | otherwise -> (\(p, _) -> Refuted (showPoint p) ("the evaluator agrees: " <> what <> " is FALSE there"))
                <$> easiest (\case EvFails -> Just (); _ -> Nothing) (binding, ())
    EvRaised msg | exact, says /= SaysRaises -> mismatch ("says it raises there: " <> msg)
                 | otherwise -> (\(p, m) -> Refuted (showPoint p) ("the evaluator agrees: " <> what <> " raises there: " <> m))
                     <$> easiest (\case EvRaised m -> Just m; _ -> Nothing) (binding, msg)
    EvStopped msg advice _ -> searched (Unknown ("the solver says " <> what <> " fails at " <> at <> ", but the evaluator " <> msg)
                                 (Reason ("the evaluator " <> msg) Nothing advice : open))
    EvUnread ty -> searched (Unknown ("it may fail, depending on a value of the type " <> ty) [unreadable ty])
    EvHolds | exact -> mismatch "says it holds there"
            | otherwise -> mayFail
    EvRefused msg | exact, not ob.obRefuses -> mismatch ("says it refuses there: " <> msg)
                  | otherwise -> mayFail
    EvOther why | exact -> mismatch why
                | otherwise -> mayFail
   where
    shown = showPoint binding
    at = showBinding shown
    mismatch why = pure (Defect ("the solver says " <> what <> " " <> claim <> " at " <> at <> ", but the evaluator " <> why))
    claim = case says of
      SaysRaises -> "raises"
      SaysHolds -> "holds"
      SaysFalse -> "is FALSE"
    mayFail = searched (Unknown "whether it holds depends on what no solver can work out" (open <> cautious))
    cautious =
      [ Reason "a rule is given a value built with a part that may raise, and the solver reads that as raising" Nothing
          "test the part that may raise (a divisor that may be 0, say) before the value is built"
      | ob.obCautious, null open ]

  -- It holds within the limits, and this is a point past them. The evaluator
  -- has no limits, so it may still find that it fails there.
  beyond partProof binding = evalFor (max 1 (allowed / 10)) binding >>= \case
    EvFails -> (\(p, _) -> found q p "is FALSE there") <$> easiest (\case EvFails -> Just (); _ -> Nothing) (binding, ())
    EvRaised msg -> (\(p, m) -> found q p ("raises there: " <> m)) <$> easiest (\case EvRaised m -> Just m; _ -> Nothing) (binding, msg)
    EvStopped msg _ _ -> partly (", where the evaluator " <> msg <> ": it may never end")
    EvRefused msg -> partly (", where the rules REFUSE: " <> msg)
    _ -> partly ""
   where
    partly note = partProof (Just (showBinding (showPoint binding) <> note))

  -- The point as easy to read as may be: another one that the solver finds among
  -- the values that are, if the evaluator says the same there, made simpler.
  easiest :: (EvalAt -> Maybe a) -> ([(FreeVar, Expr Resolved)], a) -> IO ([(FreeVar, Expr Resolved)], a)
  easiest same start
    | all (isPlain . snd) (fst start) = simplest desk q same start
    | otherwise = do
        again <- among inPlainValues >>= \case
          GotSat pairs | Right p <- point pairs -> fmap (p,) . same <$> evalFor allowed p
          _ -> pure Nothing
        simplest desk q same (fromMaybe start again)

  -- the same question, of these values only
  among values = readReply False ob <$> chain.chFirst.solverRun (min 2 cfg.timeout)
    (scriptText ob { obPreamble = ob.obPreamble <> [ SList [Atom "assert", x] | x <- values ob ] } (if ob.obDeep then Within else Anywhere) q.range q.text)

  exact = null ob.obGaps && not ob.obCautious
  unreadable ty = Reason ("a rule here reads a value of the type " <> ty <> ", which there is no way to try") Nothing
    "make what the rule needs of it an input of its own"

  -- Before a question is given up, the evaluator looks for a counterexample at
  -- the points a proof would be checked at.
  searched unknown = either id unknown <$> atPoints 0 \n p said -> case said of
    EvHolds -> Right (n + 1)
    _ -> maybe (Right n) Left (failing q p said)

  -- Ask the evaluator at one point after another, until the answer is known
  -- ('Left') or the points are used up. A rule that calls itself may never end
  -- at some of them, so once one point has shown how long an answer takes, the
  -- others get several times that and no more, and a few that do not finish are
  -- enough.
  atPoints :: acc -> (acc -> [(FreeVar, Expr Resolved)] -> EvalAt -> Either r acc) -> IO (Either r acc)
  atPoints start step = go (0 :: Int) Nothing start (zip points (map Just said0 <> repeat Nothing))
   where
    go _ _ acc [] = pure (Right acc)
    go stopped slowest acc ((p, known) : ps)
      | stopped >= 5 = pure (Right acc)
      | otherwise = do
          (took, r) <- maybe (timedFor (maybe allowed (\s -> min allowed (max (allowed / 50) (8 * s))) slowest) p) pure known
          let (stopped', slowest') = case r of
                EvStopped {} -> (stopped + 1, slowest <|> Just 0)
                _ -> (stopped, Just (max took (fromMaybe 0 slowest)))
          either (pure . Left) (\acc' -> go stopped' slowest' acc' ps) (step acc p r)
  allowed = fromIntegral cfg.timeout

  evalFor seconds binding = snd <$> timedFor seconds binding
  timedFor seconds binding = second (forGoal q) <$> evaluateAt desk q seconds binding

  points = map (map (second (.svExpr))) (fst sampled)
  sampled = pointsOf ob

  -- unsat: the encoding says it holds everywhere, so the evaluator must not
  -- say otherwise at any point it is asked about. A point where it does is an
  -- encoding that rules too much out, which would otherwise prove everything.
  --
  -- A proof with no exception is contradicted by a point where the rules
  -- REFUSE too. Only one that holds wherever the rules answer is not, and it
  -- says so.
  --
  -- Of a proof within the depth, a point where it does is one that goes deeper,
  -- as at a number a rule counts down from without end: a counterexample.
  proof = proofWithin True False
  partial allRead past c = Partial c (limits allRead) past
  proofWithin noException deeperPoints verdict = do
    r <- atPoints (0, [], Nothing) check
    pure case r of
      Left bad -> bad
      -- A check that a limit of the run's ended at some point is not finished,
      -- and a proof that was not checked is not reported as one. The limit ends
      -- that evaluation and no other, so this does not depend on what else ran.
      Right (_, _, Just (at, msg, advice)) ->
        Unknown "the solver proved it, but the evaluator could not finish checking the proof"
                [Reason ("at " <> at <> " the evaluator " <> msg) Nothing advice] 0
      -- a proof the evaluator could check at no point is not reported as one
      Right (0, why, _) -> Unknown "the solver proved it, but the evaluator could check the proof at no point" (nubOrdOn (.what) (sizes <> why)) 0
      Right (n, _, _) -> verdict (ProofCheck n Nothing Nothing Nothing Nothing Nothing Nothing skipped (if snd sampled then Just unused else Nothing))
   where
    check :: Checked -> [(FreeVar, Expr Resolved)] -> EvalAt -> Either Verdict Checked
    check (n, why, unfinished) p =
      let bad said = Left (Defect ("the solver proved it, but at " <> showBinding (showPoint p) <> " the evaluator " <> said))
          passed reason = Right (n, if length why < 3 then why <> [reason] else why, unfinished)
       in \case
        EvHolds -> Right (n + 1, why, unfinished)
        EvFails | deeperPoints -> Left (found q p "is FALSE there")
                | otherwise -> bad "says it is FALSE"
        EvRaised msg | deeperPoints -> Left (found q p ("raises there: " <> msg))
                     | otherwise -> bad ("says it raises: " <> msg)
        EvUnread ty -> passed (unreadable ty)
        EvRefused msg | ob.obRefuses, not noException -> passed (Reason ("the rules REFUSE at every value tried: " <> msg) Nothing "")
                      | otherwise -> bad ("says it refuses: " <> msg)
        EvOther said | null ob.obGaps -> bad said
                     | otherwise -> passed (Reason ("the evaluator " <> said) Nothing "")
        EvStopped msg advice given'
          -- past the depth of a proof within it, a rule may never end
          | given' && not deeperPoints -> Right (n, why, unfinished <|> Just (showBinding (showPoint p), msg, advice))
          | otherwise -> passed (Reason ("the evaluator " <> msg) Nothing advice)
    sizes = [ Reason ("the smallest value of the type of `" <> fv.fvName <> "` is too large for the evaluator") Nothing ""
            | fv <- ob.obFree, null (proofSampleValues ob fv.fvSort) ]

  -- the constructors left out of the check for size, named in the row, and
  -- those a set of points could have used and did not
  skipped = nubOrd [ nameToText (getOriginal r) | fv <- ob.obFree, r <- tooLargeConstructors ob fv.fvSort ]
  unused = nubOrd
    [ nameToText (getOriginal r)
    | fv <- ob.obFree, r <- usableConstructors ob fv.fvSort
    , not (IntSet.member (Map.findWithDefault (-1) (getUnique r) numbers) used) ]
  numbers = constructorNumbers ob
  used = IntSet.unions [ v.svCtors | p <- fst sampled, (_, v) <- p ]

-- | Give each ASSUME its value (see 'bindAssumes') and each input of a rule
-- its own, then evaluate once, for so many seconds at most, and say how long it
-- took once it was its turn. An ASSUME of an imported file is bound in that
-- file, and the files are evaluated again.
evaluateAt :: Desk -> Question -> Double -> [(FreeVar, Expr Resolved)] -> IO (Double, EvalAt)
evaluateAt desk q seconds binding = withMVar desk.turn \_ -> do
  before <- getMonotonicTime
  let values = Map.fromList [ (fv.fvUnique, x) | (fv, x) <- binding ]
      MkModule _ here _ = tc.module'
      imported = any (\(fv, _) -> fv.fvUnique.moduleUri /= here) binding
      -- A run stop of its own: --eval-timeout and --max-eval-memory-mb end
      -- this trial and no other, and what stopped before it refuses it nothing.
      config = maybe id (\now c -> c { evalTime = Just now }) (listToMaybe [ now | (fv, x) <- binding, isClock fv, Just now <- [clockAt (programAt desk.inp) x] ]) desk.inp.evalConfig { runStop = Nothing }
      evaluate' = do
        env <- if imported then evaluateImports config (bindAssumes values) tc
               else pure desk.inp.loaded.importEnv
        -- forced here, so that no part of it is worked out after its time
        execEvalExprInContextOfModule config tc.entityInfo (given values q.expr) (env, bindAssumes values tc.module') >>= evaluate . force
  res <- keeping desk.cfg.memoryCap seconds (crashSaid evaluate')
  took <- subtract before <$> getMonotonicTime
  pure $ (took,) case res of
    Left stopped -> let (msg, advice) = stoppedSaid desk.cfg seconds stopped in EvStopped msg advice False
    Right (Left crash) -> EvOther crash
    Right (Right Nothing) -> EvOther "returned no result"
    Right (Right (Just d)) -> case d.result of
      -- Stuck on an ASSUME at a point where every ASSUME the lowering found
      -- has a value: one it could give none, or missed.
      Reduction (Reduced (MkNF (ValAssumed a _))) -> EvOther (stuckOn a)
      -- this branch's evaluator may say that the result waits on an input
      Reduction (ReducedUndetermined _) -> EvOther "is stuck on an input that has no value there"
      Reduction (ReducedErrored (UserEvalException (Stuck _))) -> EvOther "is stuck on an input that has no value there"
      Reduction (ReducedErrored (UserEvalException (RequestNotMade verb))) -> EvOther ("needs a request there (" <> verb <> "), and none is made")
      Reduction (Reduced nf) -> case (q.goal, nf) of
        (Answers, _) -> EvHolds
        (IsTrue, MkNF (ValBool True)) -> EvHolds
        (IsTrue, MkNF (ValBool False)) -> EvFails
        _ -> EvOther "returned a value that is not BOOLEAN"
      -- A defect of the evaluator, which the lowering cannot model and an
      -- assertion cannot be said to raise: only errors a rule's author can
      -- cause (dividing by zero, a CONSIDER with no branch) count as raising.
      Reduction (ReducedErrored exc@(InternalEvalException _)) ->
        EvOther ("hits an internal error there: " <> oneLine (Text.unlines (prettyEvalException exc)))
      Reduction (ReducedErrored exc)
        | Just (msg, advice) <- pastRunLimit desk.cfg.surface exc -> EvStopped msg advice True
        | stoppedByLimit exc ->
            EvStopped ("stopped at a limit before it could decide it: " <> oneLine (Text.unlines (prettyEvalException exc))) "" False
        | otherwise -> EvRaised (oneLine (Text.unlines (prettyEvalException exc)))
      Reduction (ReducedRefused r) -> case readsNoValue r.message of
        Just ty -> EvUnread ty
        Nothing -> EvRefused (oneLine r.message)
      Assertion _ -> EvOther "returned an assertion outcome for an expression"
 where
  tc = desk.inp.loaded.checked
  stuckOn a = "is stuck on `" <> nameToText (getOriginal a) <> "` there, which has no value"

-- | An expression with these names replaced by their values: the call of a
-- rule, given its inputs.
given :: Map Unique (Expr Resolved) -> Expr Resolved -> Expr Resolved
given values = \case
  App a r [] | Just x <- Map.lookup (getUnique r) values -> x
             | otherwise -> App a r []
  App a r args -> App a r (map (given values) args)
  Not a e -> Not a (given values e)
  e -> e

-- | The module with each @ASSUME@ that has a value in the map replaced by a
-- definition of that name with that value, at the @ASSUME@'s own place.
-- An @ASSUME@ with no value in the map is left as it is, and the evaluator
-- stops there.
bindAssumes :: Map Unique (Expr Resolved) -> Module Resolved -> Module Resolved
bindAssumes values (MkModule ann uri sec) = MkModule ann uri (inSection sec)
 where
  inSection (MkSection a n k g decls) = MkSection a n k g (map inDecl decls)
  inDecl = \case
    Assume _ (MkAssume _ tySig appForm@(MkAppForm _ r _ _) _ _)
      | Just x <- Map.lookup (getUnique r) values ->
          Decide emptyAnno (MkDecide emptyAnno tySig appForm x)
    Section a sub -> Section a (inSection sub)
    other -> other

-- | What a solver's model says of the question at the values it gives.
data SolverSays = SaysRaises | SaysFalse | SaysHolds
  deriving stock (Eq)

-- | What the evaluator said at one point.
data EvalAt
  = EvHolds
  | EvFails
  | EvRaised Text
  | EvRefused Text
  | EvUnread Text
    -- ^ it needed a value of this type, which has none to give
  | EvOther Text
  | EvStopped Text Text Bool
    -- ^ past its time or memory, which is no answer; what to do about it; and
    -- whether it was a limit that the run was given ('pastRunLimit')

-- | What a proof check has so far: the points at which the claim holds, why it
-- could not be asked at others, and the first one a limit of the run's ended.
type Checked = (Int, [Reason], Maybe (Text, Text, Text))

-- | Where an evaluation ended at @--eval-timeout@ or @--max-eval-memory-mb@,
-- what to say of it and what to do about it. Such a limit stops a run where
-- the evaluator decides an @#ASSERT@; of a value it only tries, it says just
-- that the evaluation did not finish.
pastRunLimit :: Surface -> EvalException -> Maybe (Text, Text)
pastRunLimit surface = \case
  UserEvalException (OverBudget b) | stopsTheRun b -> case b of
    TimeLimit n -> said ("took longer than the " <> tshow n <> " s that") "eval-timeout"
    MemoryLimit Allocated n -> said ("allocated more than the " <> tshow n <> " MB that") "max-eval-memory-mb"
    _ -> Nothing
  _ -> Nothing
 where
  said what name = Just (what <> " " <> surface.option name <> " allows", "raise " <> surface.option name <> ", or leave it out")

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

-- | A name as the author would write it: in backticks unless it is one word.
quoteName :: Text -> Text
quoteName n
  | not (Text.null n) && Text.all (\c -> isAlphaNum c || c == '_' || c == '\'') n = n
  | otherwise = "`" <> n <> "`"

-- | A solver's model, as values the evaluator can be given.
pointOf :: Obligation -> [SExpr] -> Either Text [(FreeVar, Expr Resolved)]
pointOf ob pairs = for ob.obFree \fv -> case valueOf pairs fv.fvSymbol of
  Nothing -> Left ("the solver gave no value for " <> fv.fvName)
  Just v -> (fv,) <$> liftModelValue ob fv.fvSort v

-- | What a model gives for a symbol.
valueOf :: [SExpr] -> Text -> Maybe SExpr
valueOf pairs symbol = listToMaybe [ v | SList [Atom s, v] <- pairs, unbar s == unbar symbol ]
 where
  unbar = Text.dropAround (== '|')

-- | The point as simple to read as this finds, where the evaluator still says
-- the same: a solver gives any numbers and any length of list that will do.
-- It asks the evaluator 'simplifyingSteps' times at most, and no more once an
-- answer takes long.
simplest :: Desk -> Question -> (EvalAt -> Maybe a) -> ([(FreeVar, Expr Resolved)], a) -> IO ([(FreeVar, Expr Resolved)], a)
simplest desk q same = go simplifyingSteps
 where
  go fuel (p, a) = try' fuel (simplerPoints p)
   where
    try' (n :: Int) = \case
      p' : more | n > 0 -> evaluateAt desk q 0.5 p' >>= \case
        (_, EvStopped {}) -> pure (p, a)
        (_, r) -> maybe (try' (n - 1) more) (\a' -> go (n - 1) (p', a')) (same r)
      _ -> pure (p, a)
  simplerPoints p = [ zip (map fst p) vs | vs <- nearerYears (clocksOf (programAt desk.inp)) (map snd p) ] <> oneSimpler p
  oneSimpler = \case
    [] -> []
    (fv, x) : more -> [ (fv, x') : more | x' <- simplerValues x ] <> [ (fv, x) : more' | more' <- oneSimpler more ]

simplifyingSteps :: Int
simplifyingSteps = 200

showBinding :: [(Text, Text)] -> Text
showBinding xs = Text.intercalate ", " [ n <> " = " <> v | (n, v) <- xs ]

-- | @10s@, or @0.2s@.
showSeconds :: Double -> Text
showSeconds s
  | whole >= 1, fromIntegral whole == s = tshow whole <> "s"
  | otherwise = tshow (fromIntegral (max 1 (round (s * 10) :: Int)) / 10 :: Double) <> "s"
 where
  whole = round s :: Int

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
  , srOlder :: Maybe Text
    -- ^ a line to say, once, that z3 ran out of time on a claim that stayed
    -- unknown, and is older than the one l4 is tested with ('olderZ3Line')
  }

solverReport :: [Row] -> Chain -> IO SolverReport
solverReport rows chain = do
  let reached = length [ () | r <- rows, Just a <- [r.rowAsked], not (null a.askedNoAnswer) ]
  secondSolver <- case chain.chSecond of
    Just sc | reached > 0 -> fmap (fmap (fmap (.solverVersion))) sc.scPeek
    _ -> pure Nothing
  -- by the record of who gave no answer and why; z3 is one of the chain's
  let z3TimedOut = or
        [ True
        | r <- rows, Unknown {} <- [r.rowResult], Just a <- [r.rowAsked]
        , (name, why) <- a.askedNoAnswer, name == "z3", "timeout after " `Text.isPrefixOf` why
        ]
  z3 <- if not z3TimedOut then pure Nothing else do
    other <- maybe (pure Nothing) (.scPeek) chain.chSecond
    pure (find ((== "z3") . (.solverName)) (chain.chFirst : [ s | Just (Right s) <- [other] ]))
  pure (SolverReport chain.chFirst.solverVersion chain.chFirst.solverName secondSolver reached (z3 >>= olderZ3Line pinnedZ3 . (.solverVersion)))

-- | The verdict word of a row, as both reports name it.
verdictWord :: Verdict -> Text
verdictWord = \case
  Proved {} -> "proved"
  Partial {} -> "partial"
  Refuted _ _ -> "refuted"
  Unknown {} -> "unknown"
  Defect _ -> "DEFECT"
  Evaluated o _ -> case o of
    OHolds -> "holds"
    OFails -> "fails"
    OError -> "error"
    ORefused -> "refused"

-- | What a proof's check left out, if anything.
-- | What there is to say of a proof besides that it is one.
remarks :: ProofCheck -> [Text]
remarks c = catMaybes [c.hollow, c.untested, c.roundedDay, c.refuses, c.usesEnv]

checkNotes :: ProofCheck -> [Text]
checkNotes c =
  maybeToList c.everyLength <>
  [ "the check tried no value built with " <> quotedList c.tooLarge <> ": each is too large"
  | not (null c.tooLarge) ]
  <> case c.cutShort of
       Nothing -> []
       Just unused ->
         [ "the check stopped adding points at a million parts"
             <> (if null unused then "" else "; no point used " <> quotedList unused) ]
 where
  quotedList ns = Text.intercalate ", " [ "`" <> n <> "`" | n <- ns ]

triedNote :: Int -> Text
triedNote n = "the evaluator tried " <> countOf n "point" <> ", and it holds at " <> (if n == 1 then "it" else "each")

-- | Which solver answered, when it was not the first asked; or, when none
-- did, the reasons of all but the first, whose reason is the verdict's.
attributionLines :: Verdict -> Asked -> [Text]
attributionLines v a = case (a.askedNoAnswer, a.askedBy) of
  ([], _) -> []
  (gaveUp, Just (by, said)) ->
    [ lead by said <> " after " <> Text.intercalate "; " [ n <> " gave no answer: " <> why | (n, why) <- gaveUp ] ]
  (_ : later, Nothing) -> [ n <> ", asked next, gave no answer either: " <> why | (n, why) <- later ]
 where
  -- An answer that leaves the verdict unknown settled nothing, so the row says
  -- what the solver said, and the line above it why that is no verdict.
  lead by said = case v of
    Proved {} -> "proved by " <> by
    Partial {} -> "proved in part by " <> by
    Refuted _ _ -> "refuted by " <> by
    Unknown {} -> by <> " said " <> said
    _ -> "answered by " <> by

proveText :: Style -> Text -> ProveReport -> Text
proveText style file r =
  Text.unlines $
    [ line | surface.heading, line <- [ bold style "l4 prove" <> "  " <> file, "" ] ]
    <> map ("  " <>) (leftOutLines style r.leftOut)
    <> [ "" | not (null r.leftOut) ]
    <> (if null r.rows then [ "  " <> dim style nothing ] else concatMap renderRow r.rows)
    <> [ "" | not (null r.rows) ]
    <> [ "  " <> summary | not (null r.rows) ]
    <> map (("  " <>) . dim style) notes
 where
  surface = r.config.surface
  nothing
    | r.config.everyRule = "no #ASSERT in this file, and no rule with an input"
    | otherwise = "no #ASSERT in this file (" <> surface.option "all" <> " asks about every rule instead)"
  locWidth = maximum (4 : map (Text.length . showRange . (.rowRange)) r.rows)
  textWidth = 96
  indent = Text.replicate (2 + 8 + 2 + locWidth + 2) " "

  renderRow row =
    ( "  " <> padRight 8 (paintVerdict row.rowResult (verdictWord row.rowResult))
        <> "  " <> dim style (padRight locWidth (showRange row.rowRange))
        <> "  " <> clipText textWidth row.rowText )
    : map (indent <>) (details row.rowResult <> alwaysLine row <> maybe [] (map (dim style) . attributionLines row.rowResult) row.rowAsked)

  alwaysLine row = [ yellow style (alwaysNote b) | Just b <- [row.rowAlways] ]

  paintVerdict = \case
    Proved {} -> bold style . green style
    Partial {} -> yellow style
    Refuted _ _ -> bold style . red style
    Unknown {} -> yellow style
    Defect _ -> bold style . magenta style
    Evaluated o _ -> case o of
      OHolds -> green style
      OFails -> red style
      OError -> red style
      ORefused -> cyan style

  details = \case
    Proved c -> map (yellow style) (remarks c) <> map (dim style) (checkNotes c)
    Partial c limits beyond ->
      [ "it holds " <> l | l <- limits ]
      <> [ dim style ("not covered: " <> clipText textWidth b) | Just b <- [beyond] ]
      <> map (dim style) (checkNotes c)
    Refuted cex said ->
      [ "counterexample: " <> bold style (showBinding cex), dim style said ]
    Unknown why reasons tried ->
      why : reasonLines style reasons <> [ dim style (triedNote tried) | tried > 0 ]
    Defect why -> [ "a bug in l4 prove, please report it: " <> why ]
    Evaluated OHolds what | what == heldSaid -> []
    Evaluated _ what -> [ dim style what ]

  summary =
    bold style (Text.intercalate " and " ([ countOf asserts "#ASSERT" | asserts > 0 || rules == 0 ] <> [ countOf rules "rule" | rules > 0 ]))
      <> ": " <> Text.intercalate ", " parts
  rules = length [ () | row <- r.rows, isJust row.rowRule ]
  asserts = length r.rows - rules
  parts =
    [ paint' (tshow n <> " " <> w) | (n, w, paint') <- solverCounts, n > 0 ]
      <> [ yellow style (tshow n <> (if n == 1 then " of them says" else " of them say") <> " nothing about the rules")
         | let n = count \case Proved c -> isJust c.hollow; _ -> False, n > 0 ]
      <> [ dim style (tshow evaluated <> " decided by the evaluator")
             <> (if evalFailed > 0 then " (" <> red style (tshow evalFailed <> if evalFailed == 1 then " fails" else " fail") <> ")" else "")
         | evaluated > 0 ]
  solverCounts =
    [ (count \case Proved {} -> True; _ -> False, "proved", green style)
    , (count \case Partial {} -> True; _ -> False, "proved in part", yellow style)
    , (count \case Refuted _ _ -> True; _ -> False, "refuted", red style)
    , (count \case Unknown {} -> True; _ -> False, "unknown", yellow style)
    , (count \case Defect _ -> True; _ -> False, "DEFECT", magenta style) ]
  evaluated = count \case Evaluated _ _ -> True; _ -> False
  evalFailed = count \case Evaluated o _ -> o `elem` [OFails, OError]; _ -> False
  count p = length (filter (p . (.rowResult)) r.rows)

  notes =
    [ "skipped: " <> countOf r.refusedCount "#ASSERT REFUSED" <> " (" <> surface.evaluatorName <> " checks those)" | r.refusedCount > 0 ]
    <> maybe [] (: []) (ignoredNote r.ignored)
    <> maybe [] solverLines r.solverInfo

  solverLines s =
    ("solver: " <> s.srFirst)
      : case s.srSecond of
          Just (Right v) ->
            [ "second solver: " <> v <> ", asked where " <> s.srFirstName <> " gave no answer: " <> countOf s.srReached "question" ]
          Just (Left why) ->
            [ "second solver: " <> why <> ", so " <> countOf s.srReached "question" <> " " <> s.srFirstName
                <> " gave no answer to " <> (if s.srReached == 1 then "was" else "were") <> " not retried" ]
          Nothing -> []
      <> maybeToList s.srOlder

alwaysNote :: Bool -> Text
alwaysNote b = "it is never " <> no <> ": " <> yes <> " is the only answer it gives"
 where
  (yes, no) = if b then ("TRUE", "FALSE") else ("FALSE", "TRUE")

proveJson :: Text -> ProveReport -> Aeson.Value
proveJson file r =
  Aeson.object $
    [ "file" Aeson..= file
    , "ok" Aeson..= (proveStatus r == ExitSuccess)
    , "assertions" Aeson..= [ rowJson row | row <- r.rows, isNothing row.rowRule ]
    , "refusedAssertionsSkipped" Aeson..= r.refusedCount
    , "ignoredFields" Aeson..= [ Aeson.object [ "field" Aeson..= f, "type" Aeson..= t ] | (f, t) <- r.ignored ]
    , "leftOut" Aeson..= leftOutJson r.leftOut
    , "depth" Aeson..= r.config.depth
    , "solvers" Aeson..= maybe [] solverJson r.solverInfo
    , "summary" Aeson..= Aeson.object
        [ Key.fromText w Aeson..= length [ () | row <- r.rows, Text.toLower (verdictWord row.rowResult) == w ]
        | w <- ["proved", "partial", "refuted", "unknown", "defect", "holds", "fails", "error", "refused"] ]
    ]
    <> [ "rules" Aeson..= [ rowJson row | row <- r.rows, isJust row.rowRule ] | r.config.everyRule ]
 where
  rowJson row =
    Aeson.object $
      [ "range" Aeson..= fmap prettySrcRange row.rowRange
      , "line" Aeson..= fmap (\rg -> rg.start.line) row.rowRange
      , "verdict" Aeson..= Text.toLower (verdictWord row.rowResult)
      ]
      <> (case row.rowRule of
            Nothing -> [ "assertion" Aeson..= fromMaybe row.rowText (Text.stripPrefix "#ASSERT " row.rowText) ]
            Just name -> [ "rule" Aeson..= name, "claim" Aeson..= row.rowText, "always" Aeson..= row.rowAlways ])
      <> verdictFields row.rowResult
      <> maybe [] askedFields row.rowAsked
  checked c = [ "samplePointsChecked" Aeson..= c.agreedAt ]
  verdictFields = \case
    Proved c ->
      checked c
        <> [ "saysNothing" Aeson..= why | Just why <- [c.hollow] ]
        <> [ "refuses" Aeson..= why | Just why <- [c.refuses] ]
        <> [ "missingDay" Aeson..= why | Just why <- [c.roundedDay] ]
        <> [ "detail" Aeson..= Text.intercalate "; " ns | let ns = remarks c <> checkNotes c, not (null ns) ]
    Partial c limits beyond ->
      checked c <>
      [ "holds" Aeson..= limits
      , "notCovered" Aeson..= beyond
      , "detail" Aeson..= Text.intercalate "; " ([ "it holds " <> l | l <- limits ] <> checkNotes c) ]
    Refuted cex said ->
      [ "counterexample" Aeson..= Aeson.object [ Key.fromText n Aeson..= v | (n, v) <- cex ]
      , "detail" Aeson..= said ]
    Unknown why reasons tried ->
      [ "detail" Aeson..= (why <> (if null reasons then "" else ": " <> reasonText reasons))
      , "reasons" Aeson..= map reasonJson reasons
      , "pointsTried" Aeson..= tried ]
    Defect why -> [ "detail" Aeson..= why ]
    Evaluated _ what -> [ "detail" Aeson..= what ]
  askedFields a =
    [ "answeredBy" Aeson..= fmap fst a.askedBy
    , "noAnswerFrom" Aeson..= [ Aeson.object [ "solver" Aeson..= n, "reason" Aeson..= why ] | (n, why) <- a.askedNoAnswer ]
    ]
  solverJson s =
    [ Aeson.object $ [ "version" Aeson..= s.srFirst, "role" Aeson..= ("first" :: Text) ]
        <> [ "note" Aeson..= n | Just n <- [s.srOlder] ] ]
    <> case s.srSecond of
         Just (Right v) -> [ Aeson.object [ "version" Aeson..= v, "role" Aeson..= ("second" :: Text), "asked" Aeson..= s.srReached ] ]
         _ -> []
