{-# LANGUAGE PatternSynonyms #-}

-- | @l4 run FILE...@ — typecheck and evaluate L4 files, printing
-- diagnostics and the results of every @#EVAL@ / @#EVALTRACE@ directive.
--
-- Text output by default; @--json@ flips to a machine-readable envelope
-- suitable for editors, CI, and the writing-l4-rules skill. Given several
-- files, it checks and evaluates a module that several of them import once
-- ('overSeveralFiles').
module L4.Cli.Run
  ( RunOptions(..)
  , runOptionsParser
  , bareRunOptionsParser
  , runCmd
  , runEvalConfig
  , limitField
  ) where

import Base (for, for_, toList)
import Control.Exception (SomeAsyncException (..), SomeException, fromException, throwIO, try)
import Control.Monad.IO.Class (liftIO)
import Data.IORef (readIORef)
import Data.List.NonEmpty (NonEmpty (..))
import Data.Maybe (fromMaybe, isJust, isNothing)
import System.Timeout (timeout)
import Base.Text (Text)
import qualified Base.Text as Text
import qualified Data.Aeson as Aeson
import qualified Data.Aeson.Key as Key
import qualified Data.ByteString.Lazy.Char8 as BSL8
import Options.Applicative
import System.Exit (exitFailure, exitSuccess)
import System.IO (stderr, stdout)

import Development.IDE.Graph (Action)
import qualified LSP.Core.Shake as Shake
import qualified LSP.L4.Rules as Rules
import Language.LSP.Protocol.Types (NormalizedFilePath, NormalizedUri, normalizedFilePathToUri)

import L4.EvaluateLazy (EvalConfig (..), EvalDirectiveResult(..), EvalDirectiveValue(..), AssertionOutcome(..), ReductionOutcome(..), Refusal(..), defaultNotes, failedIfCut, prettyAssertionOutcome, prettyEvalException, prettyReductionOutcome, undeterminedJson, withRunStop)
import L4.EvaluateLazy.Exceptions (Budget (..), EvalException (..), UserEvalException (..), stopsTheRun)
import L4.Print (termNeedText)
import L4.Parser.SrcSpan (SrcPos (..), SrcRange (..), prettySrcRange, prettySrcRangeM)
import L4.Evaluate.ValueLazy (NF (..))
import L4.EvaluateLazy.Machine (pattern ValFulfilled)
import L4.Lts.Explore (PassedEvent (..), PassedKind (..), ReadSites (..), Start (..), TraceOrigin (..), defaultExploreOptions, historyPassedOver, keepCells, passedOverText, passedOverUncheckedNote, readSitesOf, startsFromTraces)
import L4.Lts.WhatIf (Rig (..))
import L4.Syntax (Expr (Event))

import L4.Cli.Common
import L4.Cli.Explore (loadRig)

----------------------------------------------------------------------------
-- Options
----------------------------------------------------------------------------

data RunOptions = RunOptions
  { runFiles     :: NonEmpty FilePath
  , runJsonOut   :: Bool
  , runTrace     :: TraceTextMode
  , runMost      :: Maybe Int
    -- ^ @--max-obligations@, 'Nothing' where not given
  , runFixedNow  :: FixedNowOpt
  , runLimits    :: EvalLimits
  , runMemory    :: Int
    -- ^ @--max-memory@
  }

runOptionsParser :: Parser RunOptions
runOptionsParser = runOptionsOver $
  filesParser "Path to the .l4 file to evaluate. Give several to evaluate them in one run, which checks and evaluates a module that several of them import once"

-- | The options of @l4 FILE@, with no subcommand, which takes one file. Were it
-- to take several, a mistyped command followed by a file would be read as two
-- files, and the file would be evaluated where there was a usage error before.
bareRunOptionsParser :: Parser RunOptions
bareRunOptionsParser = runOptionsOver $
  (:| []) <$> strArgument (metavar "FILE" <> help "Path to the .l4 file to evaluate")

runOptionsOver :: Parser (NonEmpty FilePath) -> Parser RunOptions
runOptionsOver files = RunOptions
  <$> files
  <*> switch (long "json" <> help "Emit a JSON envelope instead of human text; with several files, one envelope a line")
  <*> option traceTextModeReader
        ( long "trace"
        <> short 't'
        <> metavar "MODE"
        <> value TraceTextFull
        <> showDefaultWith renderTraceTextMode
        <> help "Show the trace of each #EVALTRACE directive in the text output: none | full (--json output carries no trace)"
        )
  <*> obligationsOption "--max-memory"
  <*> fixedNowParser
  <*> evalLimitsParser
  <*> maxMemoryOption

----------------------------------------------------------------------------
-- Entry point
----------------------------------------------------------------------------

-- | The config @l4 run@ evaluates under, before its limits ('withEvalLimits').
-- A trace is collected only to be printed, and only by the text output:
-- 'evalResultToJson' carries none, and collecting one under --json would cost
-- time and memory for a value that is dropped. So --json asks for none.
--
-- For one file, the trace policy holds for that file alone ('traceOnlyFor'): a
-- module it imports is evaluated with no trace, since @l4 run@ prints the
-- results of that file and of no other module. Several files share the
-- sessions their imports are evaluated in ('overSeveralFiles'), so there every
-- module keeps the policy, as before (decided by Claude 2026-12-19, pending
-- Meng's review).
runEvalConfig :: RunOptions -> IO EvalConfig
runEvalConfig opts = do
  cfg <- makeRunEvalConfig traceMode opts.runFixedNow
  -- the machine form hands the answer on to a program, which reads a cut list
  -- as the whole of it: it reads each list whole, and fails for a cut one
  -- (smucclaw/l4-ide#1005, 'reportRun')
  let handedOn c = c { readWholeAnswer = opts.runJsonOut, maxObligations = fromMaybe c.maxObligations opts.runMost }
  pure $ handedOn $ case opts.runFiles of
    file :| [] -> traceOnlyFor file cfg
    _ -> cfg
 where
  traceMode = if opts.runJsonOut then TraceTextNone else opts.runTrace

runCmd :: RunOptions -> IO ()
runCmd opts = do
  let limited = fmap (withMaxMemory opts.runMemory (isJust opts.runMost || isJust opts.runLimits.limitOpen)) . withEvalLimits opts.runLimits
  evalConfig <- limited =<< runEvalConfig opts
  -- what a note on history events replays them under: the run's limits and
  -- clock, but no trace, and a stop of its own, so that the note can never
  -- stop the run
  noteConfig <- limited =<< makeEvalConfig opts.runFixedNow
  let runFile = runFileWith noteConfig
  case opts.runFiles of
    file :| [] -> do
      run <- runOneshotWithDiagnostics evalConfig file runFile
      passed <- reportRun opts evalConfig file run
      if passed then exitSuccess else exitFailure
    files ->
      -- One run stop for all the files: a time or memory limit stops the
      -- command, as it stops a run of one file. The files done before it keep
      -- their verdicts; the file where it happened and every later one fail
      -- and say why. Later files are still type-checked (decided by Claude
      -- 2026-12-11, pending Meng's review).
      overSeveralFiles "l4 run" opts.runJsonOut evalConfig files runFile (reportRun opts evalConfig) \ file why ->
        if opts.runJsonOut
          then putEnvelope file False [why] []
          else Text.hPutStrLn stderr why

-- | What @l4 run@ asks of the pipeline about one file.
runFileWith :: EvalConfig -> NormalizedFilePath -> Action (Maybe Rules.TypeCheckResult, Maybe [EvalDirectiveResult])
runFileWith noteConfig nfp = do
  let uri = normalizedFilePathToUri nfp
  _ <- Shake.addVirtualFileFromFS nfp
  -- The export check's warnings, as @l4 check@ prints them, so an author who
  -- only runs a file sees them too.
  _     <- Shake.use Rules.ExportCheck uri
  mtc   <- Shake.use Rules.SuccessfulTypeCheck uri
  meval <- Shake.use Rules.EvaluateLazy uri
  noted <- traverse (withHistoryNotes noteConfig uri) meval
  pure (mtc, noted)

-- | legalese/l4-ide#1232: a @#TRACE@ whose result is @FULFILLED@ although an
-- event of its history was taken by no obligation says so, in a note under the
-- result. That is the silent failure: the author expected a breach, an event
-- was passed over, and nothing in the result tells them.
--
-- Of the events @l4 explore --from-trace@ lists as HISTORY EVENTS PASSED OVER,
-- it names those that no obligation took and that did nothing else
-- ('PassedPlain'), in the words of that line ('passedOverText'; a dated trace's
-- events are printed there as day numbers and here as dates) and from the same
-- replay ('historyPassedOver'). The others are left out. A late event, whose
-- only effect was to move the clock past a deadline, is how a breach is
-- tested (and 220 of the 280 late events of this repository's examples are in
-- traces that end in breach), unless some other obligation turned it away: it
-- was for another party, or wanted another act, or its guard was false. Then
-- it is named, with "it also moved the clock past a deadline" (found by a
-- review: a ban's wrong-party act was lost whenever an unrelated permission's
-- window closed at it). An early act has a note of its own (R-X6). An event
-- after the contract had ended is, in the 11,500 traces that
-- @l4 explore --from-trace@ read in the corpus repository on 2026-12-23 (333
-- of them have one, in a trace that ends @FULFILLED@), what an author who
-- expects @FULFILLED@ writes. Measured on the same traces, the note shows in
-- 15 of them (0.13%), and in 20 of the 1,457 of this repository's examples
-- (1.4%).
--
-- It is a note: the result, the other notes and the exit status are as they
-- were. A replay that fails or takes over a minute gives no note. A module
-- that reads the norm log is not replayed (the replay cannot answer a read):
-- under such a trace with an event the note says that the events passed over
-- were not checked. Decided by Claude 2026-12-23 (assumed, not ruled),
-- pending Meng's review.
withHistoryNotes :: EvalConfig -> NormalizedUri -> [EvalDirectiveResult] -> Action [EvalDirectiveResult]
withHistoryNotes cfg uri results
  | not (any fulfilled results) = pure results
  | otherwise = Shake.use Rules.SuccessfulTypeCheck uri >>= \ case
      Nothing -> pure results
      Just tc -> do
        (rig, imported) <- loadRig cfg uri tc
        case startsFromTraces Nothing Nothing rig.rigModule of
          Left _ -> pure results
          Right starts -> do
            let sites = keepCells [] (readSitesOf rig.rigModule imported)
            for results \ r -> case lineOf r of
              -- a history of nothing but WAITUNTILs has no event to pass over
              Just line | fulfilled r
                        , s : _ <- [ s | s <- starts, (s.stFrom >>= (.toLine)) == Just line, any isEvent s.stHistory ] -> do
                -- each trace's replay stops on its own: the stop is one shared
                -- by every evaluation under 'noteConfig', so a limit passed in
                -- one trace's replay refused every evaluation of the next, and
                -- each of its events was read as taken by nobody
                -- (legalese/l4-ide#1349; decided by Claude 2026-12-25, pending
                -- Meng's review)
                --
                -- A module that reads the norm log is not replayed: the replay
                -- cannot answer a read, takes nothing, and would name every
                -- event. The note says the check was not made, so the silence
                -- of a contract that reads is not taken for a clean history
                -- (decided by Claude 2026-12-27, pending Meng's review).
                if sites.rsReadsNormLog
                  then pure r {notes = r.notes <> [passedOverUncheckedNote]}
                  else do
                    replayed <- liftIO (bestEffort (do
                      fresh <- withRunStop rig.rigConfig
                      timeout 60000000 (historyPassedOver defaultExploreOptions sites rig {rigConfig = fresh} s)))
                    pure case replayed of
                      Just (Just (Just passed)) | Just note <- historyNote passed -> r {notes = r.notes <> [note]}
                      _ -> r
              _ -> pure r
  where
    lineOf r = (.start.line) <$> r.range
    isEvent = \ case
      Event {} -> True
      _ -> False
    fulfilled r = case r.result of
      Reduction (Reduced (MkNF ValFulfilled)) -> True
      _ -> False

-- | Do the work, or give up on it with nothing: what a note is worth is less
-- than what stopping the run for it would cost. An interrupt, or running out
-- of memory, still stops the command.
bestEffort :: IO a -> IO (Maybe a)
bestEffort work = try work >>= \ case
  Right a -> pure (Just a)
  Left (e :: SomeException)
    | Just (_ :: SomeAsyncException) <- fromException e -> throwIO e
    | otherwise -> pure Nothing

-- | The note for the 'PassedPlain' events among these, if there are any: the
-- coverage line's words, which obligations looked at each and what they made
-- of it, and what the note does not do.
historyNote :: [PassedEvent] -> Maybe Text
historyNote passed = case concatMap noted passed of
  [] -> Nothing
  plain -> Just (Text.unwords (
    [ passedOverText plain <> "." ]
    <> looked plain
    <> [ "This note changes neither the result nor the exit status; `l4 explore FILE --from-trace` lists these and any others." ]))
  where
    -- An event that only moved the clock past a deadline is how a breach is
    -- tested, unless some other obligation looked at it and turned it away (it
    -- was for another party, or wanted another action, or its guard was
    -- false): then it was passed over as well, and it is said so.
    noted p = case p.peKind of
      PassedPlain -> [p]
      PassedLate | not (null p.peLooks) ->
        [p {peWhy = "no obligation took it; it also moved the clock past a deadline"}]
      _ -> []
    -- what looked at each event: said once when it was the same for all
    looked ps = case [ p.peLooks | p <- ps ] of
      l : ls | not (null l), all (== l) ls ->
        [ (if null ls then "It" else "Each") <> " was looked at by " <> Text.intercalate " and " l <> "." ]
      _ -> [ "Event " <> Text.pack (show p.peIndex) <> " was looked at by " <> Text.intercalate " and " p.peLooks <> "."
           | p <- ps, not (null p.peLooks) ]

-- | Print what running one file gave, and say whether it passed. Call it before
-- the next file is started, so that the run stop it reads is the one as this
-- file left it.
reportRun :: RunOptions -> EvalConfig -> FilePath -> FileRun (Maybe Rules.TypeCheckResult, Maybe [EvalDirectiveResult]) -> IO Bool
reportRun opts evalConfig file (errs, diags, (mTc, mEval)) = do
  -- smucclaw/l4-ide#1075, ruling L2: a time or memory stop stops the run.
  -- When it was an imported file's own #EVAL that went over, no result of
  -- this file need say so (this file may have none), so the run fails here
  -- and says where it stopped.
  stopped <- maybe (pure Nothing) readIORef evalConfig.runStop

  let typecheckOk = case mTc of
        Just tc | tc.success -> True
        _                    -> False
      evalResults = case mEval of
        Just rs -> if opts.runJsonOut then map failedIfCut rs else rs
        Nothing -> []
      -- A directive that CRASHED during evaluation — an eval exception, e.g. a
      -- CONSIDER reached with no branch matching the scrutinee — fails the run.
      -- Ruled by Meng 2026-08-01: `l4 run` should be loud and faily on a
      -- crashed #EVAL rather than exit 0 with the crash buried in the output.
      -- If silence is ever wanted, add a `-q`/`--quiet-eval` option that
      -- restores exit 0 for this case; do NOT flip the default back.
      --
      -- A FAILED #ASSERT fails the run too (ruled by Meng 2026-09-29): an
      -- assertion is a test, and a test runner that exits 0 on a failing test
      -- cannot gate anything. See 'evalDirectiveFailsRun' for which outcomes
      -- count; a REFUSED assertion and every other #EVAL value do not.
      --
      -- "Crash" is every 'EvalException', which is broader than a CONSIDER
      -- hole. It notably includes 'Stuck': an ASSUME-style module typechecks
      -- but cannot evaluate ("I needed to know the value of x but it is an
      -- assumed term"), so `l4 run` over one now exits 1 where it used to exit
      -- 0. That is the intent — a module that cannot evaluate should not
      -- report success — but it is the widest-reaching consequence of the
      -- ruling, so it is called out here rather than left to be rediscovered.
      evalFailed = any evalDirectiveFailsRun evalResults
      -- Exit code is otherwise based on Shake rule results and structural
      -- diagnostics, NOT on the raw log stream. #EVAL directive outcomes are
      -- published as source="eval" diagnostics (Information for values, Error
      -- for a failed assertion / eval exception); 'hasBlockingError' excludes
      -- source="eval", so #EVAL outcomes reach the exit code only through
      -- 'evalFailed' above. Non-#EVAL Error diagnostics (parse/type errors,
      -- failed imports, an import cycle) do fail the run — including cycles
      -- whose diagnostic the engine attaches to a transitively-imported file
      -- rather than the entry.
      overallOk = typecheckOk && not (hasBlockingError diags) && not evalFailed && isNothing stopped
      -- the stop, said on stderr unless a result of this file already says it
      stopUnsaid = case stopped of
        Just (b, at) | not (any (resultSaysStop . (.result)) evalResults) ->
          Just ("l4 run: " <> prettySrcRangeM at <> ": "
                <> Text.unwords (prettyEvalException (UserEvalException (OverBudget b))))
        _ -> Nothing

  if opts.runJsonOut
    then do
      putEnvelope file overallOk errs evalResults
      for_ stopUnsaid (Text.hPutStrLn stderr)
    else do
      -- Plain text: diagnostics first (stderr), then eval results (stdout).
      putDiagnostics errs
      for_ (zip [1 :: Int ..] evalResults) \(idx, r) ->
        -- A result can be long (a trace), so it is written as
        -- 'putDiagnostics' writes, and keeps every CR LF on Windows.
        hPutLines stdout [renderEvalOutput opts.runTrace idx r <> "\n"]
      if overallOk
        then
          -- Only say "success" when there are no eval results, so output
          -- stays grep-friendly and CI-readable.
          if null evalResults
            then Text.putStrLn "Checking succeeded."
            else pure ()
        else
          case (stopUnsaid, errs) of
            (Just said, _) -> Text.hPutStrLn stderr said
            (Nothing, []) | null evalResults ->
                 Text.hPutStrLn stderr "Run failed (file may be empty, unparseable, or not found)"
            _ -> pure ()
  pure overallOk

-- | The @--json@ object of one file.
putEnvelope :: FilePath -> Bool -> [Text] -> [EvalDirectiveResult] -> IO ()
putEnvelope file ok errs results =
  BSL8.putStrLn $ Aeson.encode $ Aeson.object
    [ Key.fromString "file"        Aeson..= file
    , Key.fromString "ok"          Aeson..= ok
    , Key.fromString "diagnostics" Aeson..= diagnosticsToJson errs
    , Key.fromString "results"     Aeson..= map evalResultToJson results
    ]

-- | smucclaw/l4-ide#1075: a directive the machine stopped for going over
-- a budget says which one, as jl4-service's "@limit" does, so that a
-- consumer can tell "stopped" from "wrong" without reading the text.
-- One that was not evaluated, because an earlier one stopped the run,
-- names that limit too, and says it was not evaluated (decided by
-- Claude 2026-11-21, pending Meng's review). Only such directives have the keys. The names of the counted
-- budgets are decided by Claude 2026-11-21, pending Meng's review.
limitField :: EvalException -> [(Key.Key, Aeson.Value)]
limitField = \ case
  UserEvalException (OverBudget b)     -> [Key.fromString "limit" Aeson..= budgetName b]
  UserEvalException (NotEvaluated b _) ->
    [Key.fromString "limit" Aeson..= budgetName b, Key.fromString "evaluated" Aeson..= False]
  _                                    -> []

budgetName :: Budget -> Text
budgetName = \ case
  OpenObligations {}     -> "obligations"
  JoinedBreaches {}      -> "breaches"
  ClosureApplications {} -> "steps"
  TimeLimit {}           -> "time"
  MemoryLimit {}         -> "memory"

-- | Does this result say that the run stopped: it went over the time or
-- memory limit, or was not evaluated because an earlier one did?
resultSaysStop :: EvalDirectiveValue -> Bool
resultSaysStop = \ case
  Reduction (ReducedErrored e) -> saysStop e
  Assertion (Errored e)        -> saysStop e
  _                            -> False
  where
    saysStop = \ case
      UserEvalException (OverBudget b)     -> stopsTheRun b
      UserEvalException (NotEvaluated _ _) -> True
      _                                    -> False

-- | Does this directive fail @l4 run@ (see 'runCmd')? It does if it crashed
-- during evaluation, if it is undetermined, or if it is an @#ASSERT@ that
-- evaluated to false. A value, a refusal, and a satisfied assertion do not.
evalDirectiveFailsRun :: EvalDirectiveResult -> Bool
evalDirectiveFailsRun r = case r.result of
  Reduction (ReducedErrored _) -> True
  Reduction (Reduced _)        -> False
  -- A REFUSAL is not a crash. The model declined to answer and said why: that
  -- is a determinate outcome of the program, so @l4 run@ exits 0. (Errors keep
  -- exit 1; the two must not be conflated, which is the whole point of REFUSE.)
  Reduction (ReducedRefused _) -> False
  -- An assertion whose expression RAISED did not evaluate cleanly: it is the
  -- same crash as a raising #EVAL, and the ruling above covers every
  -- 'EvalException'.
  Assertion (Errored _)      -> True
  -- A refused assertion is neither true nor false: the model declined to
  -- answer, which is a designed outcome, as for a refusing #EVAL above.
  Assertion (Refused _)      -> False
  Assertion Holds            -> False
  -- A clean false is a failed test (ruled by Meng 2026-09-29).
  Assertion Fails            -> True
  Assertion (FailsBecause _) -> True
  -- An UNDETERMINED directive is no answer at all, as a Stuck one always
  -- was, so it fails the run as the ruling above has every Stuck do
  -- (UNKNOWN-EVALUATION-SPEC §4.7.4, U1b, U7b).
  Reduction (ReducedUndetermined _) -> True
  Assertion (Undetermined _)        -> True

----------------------------------------------------------------------------
-- JSON shape
----------------------------------------------------------------------------

evalResultToJson :: EvalDirectiveResult -> Aeson.Value
evalResultToJson MkEvalDirectiveResult{range = mRange, result, trace = mTrace, notes = ns0, presumed} =
  Aeson.object $
    [ Key.fromString "range" Aeson..= fmap prettySrcRange mRange
    , Key.fromString "kind"  Aeson..= kindText
    , Key.fromString "value" Aeson..= valueJson
    ] <> errorField
    -- what the run reported without failing (an early act, R-X6; an empty
    -- window), only when there is any, so the object of a directive with
    -- none is unchanged. A JSON consumer that read only "value" was handed
    -- the silent nullity R-X6 forbids (adversarial pass of 2026-09-16, G1).
    <> [ Key.fromString "notes" Aeson..= ns | not (null ns) ]
  where
    -- and each TYPICALLY default the run took (W11): a consumer that read only
    -- "value" would be handed an answer that rests on a presumption, unsaid
    ns = ns0 <> defaultNotes mTrace presumed
    (kindText, valueJson, errorField) = case result of
      Assertion Holds         -> ("assertion" :: Text, Aeson.Bool True, [])
      Assertion Fails         -> ("assertion", Aeson.Bool False, [])
      -- A failed #ASSERT REFUSED is a false assertion that says why.
      Assertion a@(FailsBecause _) ->
        ("assertion", Aeson.Bool False, [Key.fromString "error" Aeson..= prettyAssertionOutcome a])
      -- A REFUSED assertion keeps kind "assertion" with a null value, and its
      -- reason under "refused" — NOT under "error". A consumer that reads
      -- every non-boolean assertion out of "error" would report a designed
      -- outcome as a defect.
      Assertion (Refused ref) ->
        ("assertion", Aeson.Null,
         [Key.fromString "refused" Aeson..= Aeson.object [Key.fromString "reason" Aeson..= ref.message]])
      -- An assertion that raised keeps kind "assertion" (it IS one, and a
      -- consumer counting assertions must still see it) with a null value —
      -- neither true nor false — and the reason under "error".
      Assertion a@(Errored exc) -> ("assertion", Aeson.Null, [Key.fromString "error" Aeson..= prettyAssertionOutcome a] <> limitField exc)
      -- An UNDETERMINED assertion keeps kind "assertion", as a refused one
      -- does, since a consumer counting assertions must still count it, with
      -- a null value and what it waits on under "undetermined" (decided by
      -- Claude overnight 2026-10-03, pending Meng's review;
      -- UNKNOWN-EVALUATION-SPEC §8 step 3).
      Assertion (Undetermined _) ->
        ("assertion", Aeson.Null,
         [Key.fromString "undetermined" Aeson..= undeterminedJson result])
      -- An UNDETERMINED #EVAL gets its OWN kind, as a refusing one does: it
      -- is neither a value nor an error. "needs" names what it waits on, each
      -- once, in the order evaluation reached it, and "message" is the
      -- default report's text (UNKNOWN-EVALUATION-SPEC §4.7.4).
      Reduction o@(ReducedUndetermined needs) ->
        ("undetermined", Aeson.Null,
         [ Key.fromString "needs"   Aeson..= map termNeedText (toList needs)
         , Key.fromString "message" Aeson..= prettyReductionOutcome o
         ])
      -- A refusing #EVAL gets its OWN kind. It is neither a value nor an
      -- error, and a consumer must be able to tell all three apart.
      Reduction (ReducedRefused ref) ->
        ("refused", Aeson.Null,
         [Key.fromString "reason" Aeson..= ref.message])
      -- 'prettyEvalException', not 'show': 'show' leaks the raw Haskell
      -- constructor names of the exception into the JSON.
      Reduction (ReducedErrored exc) ->
        ("error", Aeson.String (Text.unlines ("evaluation exception:" : prettyEvalException exc)), limitField exc)
      Reduction (Reduced val) -> ("value", Aeson.String (renderEvalValue (Reduction (Reduced val))), [])
