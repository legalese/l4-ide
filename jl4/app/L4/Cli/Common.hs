{-# LANGUAGE NamedFieldPuns #-}

-- | Shared helpers for the l4 CLI subcommands.
--
-- Everything here is neutral to a specific command so individual
-- @L4.Cli.*@ modules stay narrow and readable.
module L4.Cli.Common
  ( -- * Shared options
    FixedNowOpt(..)
  , fixedNowParser
  , parseFixedNowText
  , EvalLimits(..)
  , evalLimitsParser
  , evalLimitsParserNoting
  , evalLimitsParserObligations
  , evalLimitsParserStepsDefault
  , memoryLimitParser
  , warnWithoutMemoryStatistics
  , withEvalLimits
  , guardRunStop
  , langTagReader
  , langOption

    -- * Evaluation config
  , makeEvalConfig
  , makeRunEvalConfig
  , traceOnlyFor
  , makeTracePolicyForEval
  , makeTracePolicyForRun
  , makeTracePolicyForTrace

    -- * Running the LSP pipeline
  , runOneshot
  , runOneshotWithDiagnostics
  , runOneshotVerbose
  , loadForAnalysis
  , noteLeftOut
  , depthOption
  , obligationsOption
  , maxMemoryOption
  , withMaxMemory
  , hasBlockingError
  , refuseUnlessClosureChecks

    -- * Several files in one run
  , filesParser
  , FileRun
  , overSeveralFiles
  , LoadedModule(..)
  , Rules.TypeCheckResult(..)
  , loadChecked
  , loadCheckedEvaluated
  , transitiveDeps
  , dedupModules

    -- * Rendering
  , TraceTextMode(..)
  , traceTextModeReader
  , renderTraceTextMode
  , renderEvalOutput
  , renderEvalValue
  , indentBlockText
  , waitsOnUnknown

    -- * GraphViz format
  , GraphVizFormat(..)
  , graphVizFormatReader
  , graphVizFormatExt
  , graphVizFormatToTraceFormat

    -- * Writing text
  , putDiagnostics
  , hPutLines
  , encodeLines
  , diagnosticsToJson
  ) where

import Base.Text (Text)
import qualified Base.Text as Text
import qualified Data.Aeson as Aeson
import Control.Monad (unless)
import qualified Data.ByteString as BS
import qualified Data.Text.Encoding as TextEncoding
import Data.Maybe (fromMaybe, catMaybes, isNothing)
import Data.Foldable (toList)
import Data.IORef (modifyIORef', newIORef, readIORef, writeIORef)
import GHC.Stats (getRTSStatsEnabled)
import Data.Bifunctor (first)
import Data.List.NonEmpty (NonEmpty)
import qualified Data.List.NonEmpty as NonEmpty
import qualified Data.Map.Strict as Map
import Data.Time (UTCTime)
import Data.Traversable (for)
import Options.Applicative (ReadM, eitherReader, long, metavar, help, option, optional)
import qualified Options.Applicative as Options
import System.FilePath (takeDirectory)
import System.IO (BufferMode (..), Handle, Newline (..), hPutStrLn, hSetBuffering, nativeNewline, stderr, stdout)
import Control.Exception (IOException, SomeAsyncException, SomeException, displayException, fromException, throwIO, try)
import System.Exit (ExitCode (..), exitFailure, exitSuccess, exitWith)
import Control.Applicative ((<|>))
import Control.Monad (when)

import LSP.Core.Types.Diagnostics (FileDiagnostic(..))
import LSP.Core.Types.Location (normalizeFilePath)
import LSP.L4.BlockingErrors (hasBlockingError, isBlockingDiagnostic)
import LSP.L4.Analysis.Load (LeftOut)
import LSP.L4.Oneshot (oneshotL4Action)
import qualified LSP.L4.Oneshot as Oneshot
import qualified LSP.L4.SharedSession as SharedSession
import LSP.Logger
  ( Priority(..)
  , Recorder
  , WithPriority(..)
  , cfilter
  , logWith
  , makeKeyedRefRecorder
  , pretty
  )
import qualified LSP.Core.Shake as Shake
import Language.LSP.Protocol.Types (NormalizedFilePath, NormalizedUri, normalizedFilePathToUri)
import Development.IDE.Graph (Action)

import L4.Lexer (LangTag(..), isLangTagChar)
import qualified LSP.L4.Rules as Rules
import L4.Prove.Lower (defaultDepth, maxDepth)
import L4.Syntax (Module (..), Resolved)
import qualified Data.List as List
import L4.EvaluateLazy
  ( EvalConfig(..)
  , EvalDirectiveResult(..)
  , EvalDirectiveValue(..)
  , datedOr
  , AssertionOutcome(..)
  , ReductionOutcome(..)
  , defaultNotes
  , parseFixedNow
  , prettyAssertionOutcome
  , prettyReductionOutcome
  , prettyLedger
  , readFixedNowEnv
  , resolveEvalConfig
  , EvalLimits(..)
  , applyEvalLimits
  , withRunStop
  , maximumObligations
  )
import L4.Evaluate.ValueLazy (NF (..), Term (..), Value (..), termNames)
import L4.EvaluateLazy.Exceptions (EvalException (..), UserEvalException (..), maximumClosureApplications, maximumFrameDepth, maximumOpenObligations, maximumTracedClosureApplications, prettyEvalException)
import qualified L4.EvaluateLazy.GraphViz2 as GraphViz2
import L4.Parser.SrcSpan (prettySrcRange, prettySrcRangeM)
import L4.Print (prettyLayout)
import qualified L4.TracePolicy as TracePolicy
import L4.TypeCheck (ListCaps (..), usualListCaps)
import L4.TracePolicy
  ( TraceDestination(..)
  , TraceLevel(..)
  , TraceOptions(..)
  , TracePolicy(..)
  )

----------------------------------------------------------------------------
-- Shared options
----------------------------------------------------------------------------

newtype FixedNowOpt = FixedNowOpt { unFixedNow :: Maybe UTCTime }

parseFixedNowText :: String -> Either String UTCTime
parseFixedNowText s =
  maybe
    (Left "Unable to parse --fixed-now; expected ISO8601 UTC like 2025-01-31T15:45:30Z")
    Right
    (parseFixedNow (Text.pack s))

fixedNowReader :: ReadM UTCTime
fixedNowReader = eitherReader parseFixedNowText

fixedNowParser :: Options.Parser FixedNowOpt
fixedNowParser = fmap FixedNowOpt $ optional $
  option fixedNowReader
    ( long "fixed-now"
    <> metavar "ISO8601"
    <> help "Pin evaluation clock (e.g. 2025-01-31T15:45:30Z) so NOW/TODAY stay deterministic"
    )

-- | The limits on evaluation that every @l4@ command that evaluates takes
-- (smucclaw/l4-ide#1075: ruling L2 of the Recursion Limits bench for @l4
-- run@ and @l4 batch@, Meng's ruling of 2026-11-21 for @l4 trace@, @l4 lts@, @l4 explore@,
-- @l4 coverage@, @l4 prove@ and @l4 verify@). The REPL takes the same
-- flags from its own copy of this parser (@jl4-repl/app/Main.hs@), which is
-- kept in step with this one.
--
-- The two counts are on by default ('L4.EvaluateLazy.withCountedBudgets'):
-- they count what the machine does, so they stop the same program at the
-- same place on every machine, and an evaluation that goes over one is an
-- error on that one alone; the others still answer. A flag changes either
-- one, and @none@ turns it off.
--
-- Time and memory are off unless asked for, named as jl4-service names its
-- own, and neither is deterministic. An evaluation that goes over one stops
-- the run: it is an error naming the limit, and nothing after it is
-- evaluated.
evalLimitsParser :: Options.Parser EvalLimits
evalLimitsParser = evalLimitsParserNoting ""

-- | 'evalLimitsParser', with a sentence added to @--max-steps@'s help, for a
-- command with another flag that a reader could take for it (@l4 lts
-- --steps@, the step log).
evalLimitsParserNoting :: String -> Options.Parser EvalLimits
evalLimitsParserNoting = evalLimitsParserWith Nothing Nothing

-- | 'evalLimitsParserNoting' for @l4 lts@, whose limit on open obligations is
-- @--max-obligations@ unless @--max-open@ says otherwise ('obligationsOption').
evalLimitsParserObligations :: String -> Options.Parser EvalLimits
evalLimitsParserObligations =
  evalLimitsParserWith (Just ("--max-obligations, " <> show maximumObligations)) Nothing

-- | 'evalLimitsParserNoting' for a command whose own default for @--max-steps@
-- is this number (@l4 coverage@): the help says that one, and not the evaluator's.
-- The flag is read the same way, and @none@ still removes the limit.
evalLimitsParserStepsDefault :: Int -> String -> Options.Parser EvalLimits
evalLimitsParserStepsDefault = evalLimitsParserWith Nothing . Just

-- | The memory one evaluation may use, in megabytes, unless @--max-memory-mb@
-- says otherwise (legalese/l4-ide#1322: a rule that calls itself for ever took
-- 5 GB in 11 seconds, well before the limit on steps stopped it; #1433 for the
-- commands that work an input out before an event). As much as a solver gets.
-- The number is assumed, not ruled.
evaluatorMemoryMB :: Int
evaluatorMemoryMB = 2048

-- | @--max-memory-mb MB|none@, which is on by default, unlike the opt-in
-- @--max-eval-memory-mb@: it counts what an evaluation keeps ('InUse'), not
-- every byte it allocates, and an evaluation that goes over it is an error on
-- that one alone, as one that goes over a count is, so the run goes on. The
-- caller gives the help its command's own sentence about what the stop does.
-- Set it in the configuration as 'L4.EvaluateLazy.directiveMegabytesInUse'.
memoryLimitParser :: String -> Options.Parser (Maybe Int)
memoryLimitParser what = option (eitherReader readMemoryMB)
  ( long "max-memory-mb"
  <> metavar "MB|none"
  <> Options.value (Just evaluatorMemoryMB)
  <> Options.showDefaultWith (maybe "none" show)
  <> help what
  )

-- | Say so when @--max-memory-mb@ is asked for (it is, by default) in a program that was not
-- started with @+RTS -T@: the memory in use is read from the collector's statistics, which such a
-- program does not keep, and the limit is then not kept either. @executable l4@ has @-T@; an
-- executable that extends it with its own cabal file has to ask for it (legalese/l4-ide#1433).
warnWithoutMemoryStatistics :: String -> Maybe Int -> IO ()
warnWithoutMemoryStatistics cmd = \ case
  Nothing -> pure ()
  Just _  -> do
    on <- getRTSStatsEnabled
    unless on $ hPutStrLn stderr (cmd <> ": the memory limit (--max-memory-mb) is not kept, because this program was not started with +RTS -T (\"-with-rtsopts=-T\" in its cabal file), which it needs to read the memory in use; --max-memory-mb none says that you know")

readMemoryMB :: String -> Either String (Maybe Int)
readMemoryMB s = case reads s of
  _ | s == "none" -> Right Nothing
  [(n, "")] | n > 0 -> Right (Just n)
  _ -> Left ("expected a whole number above 0, or none, got " <> show s)

evalLimitsParserWith :: Maybe String -> Maybe Int -> String -> Options.Parser EvalLimits
evalLimitsParserWith openDefault stepsDefault stepsNote = EvalLimits
  <$> optional (option countReader
        ( long "max-open"
        <> metavar "N|none"
        <> help ("Stop any one evaluation (an #EVAL, #ASSERT or #TRACE, or one input or trace the command tries) that has more than N obligations open at once, or joins more than N failures into one breach, as an error on that one (default "
                 <> fromMaybe (show maximumOpenObligations) openDefault <> "; none: no limit)")
        ))
  <*> optional (option countReader
        ( long "max-steps"
        <> metavar "N|none"
        <> help ("Stop any one evaluation that takes more than N steps, counting each function applied and each contract handed the events, as an error on that one" <> stepsNote <> case stepsDefault of
                   Just d -> " (default " <> show d <> "; none: no limit)"
                   Nothing -> " (default "
                     <> show maximumClosureApplications <> ", and " <> show maximumTracedClosureApplications <> " for one that collects a trace, such as an #EVALTRACE, which keeps a record of every step; this sets both, and none removes both)")
        ))
  <*> optional (option positiveIntReader
        ( long "eval-timeout"
        <> metavar "SECONDS"
        <> help "Stop the run when any one evaluation runs longer than SECONDS of wall-clock time; nothing after it is evaluated"
        ))
  <*> optional (option positiveIntReader
        ( long "max-eval-memory-mb"
        <> metavar "MB"
        <> help "Stop the run when any one evaluation allocates more than MB megabytes (every byte allocated, not only what is kept); nothing after it is evaluated"
        ))
  where
    positiveIntReader = eitherReader \ input -> case reads input of
      [(n, "")] | n > (0 :: Int) -> Right n
      _ -> Left ("expected a whole number above 0, got " <> show input)
    countReader = eitherReader \ case
      "none" -> Right Nothing
      input -> case reads input of
        [(n, "")] | n > (0 :: Int) -> Right (Just n)
        _ -> Left ("expected a whole number above 0, or none, got " <> show input)

-- | The limits one invocation of an @l4@ command evaluates under: the
-- counted budgets at their defaults, then whatever the flags say, and one
-- run stop for the whole invocation ('withRunStop').
withEvalLimits :: EvalLimits -> EvalConfig -> IO EvalConfig
withEvalLimits lims cfg = withRunStop (applyEvalLimits lims cfg)

-- | Do a command's work under its configuration's run stop, and when a time
-- or memory limit stopped the run, say so on the error output, naming the
-- limit (L2, which Meng extended on 2026-11-21 to every command that
-- evaluates) and where it stopped, and fail, whatever the work's own exit. A command that
-- evaluates many inputs or traces reports each one after the stop as not
-- evaluated; this is what says why, and makes sure the command does not
-- exit 0 on an answer that was cut short (decided by Claude 2026-11-21,
-- pending Meng's review: L2 extension, choice 2).
guardRunStop :: Text -> EvalConfig -> IO a -> IO a
guardRunStop command cfg work = do
  outcome <- try @ExitCode work
  stopped <- maybe (pure Nothing) readIORef cfg.runStop
  case stopped of
    Just (b, at) -> do
      hPutStrLn stderr $ Text.unpack $
        command <> ": " <> prettySrcRangeM at <> ": "
          <> Text.unwords (prettyEvalException (UserEvalException (OverBudget b)))
      exitFailure
    Nothing -> either throwIO pure outcome

-- | Read a @--lang@ value into a 'LangTag'.
--
-- __Validated, because the value reaches markup.__ @l4 render --format html@
-- puts it in @\<html lang="…"\>@ and the AKN writer puts it in an FRBR URI, so
-- an unreadable value is an unreadable document rather than a rendering that
-- merely falls back. The module-side spelling of the same thing has always been
-- validated — the lexer restricts @\@lang@ to 'isLangTagChar' — and this closes
-- the asymmetry the flag had against it.
--
-- Two normalisations, both silent because both are BCP 47 saying the same tag:
--
--   * __surrounding whitespace is trimmed__. @--lang 'he '@ used to label the
--     document @he @ and then lose @dir="rtl"@, because the direction lookup
--     compared @"he "@ against the table and missed — a Hebrew document laid out
--     left to right, exit 0, no diagnostic. A trailing space out of a shell
--     variable or a spreadsheet column is how that arrives.
--   * __the primary subtag is lowercased__, which is its conventional form
--     (@he-IL@, not @HE-IL@). Nothing else is re-cased: canonicalising the
--     script and region too would be inventing a tag the user did not type.
--     This also makes @--lang HE@ SELECT the @\@nlg:he@ renderings, which it did
--     not before — rendering selection compares tags exactly.
--
-- Rejected: empty or all-whitespace, anything outside @[A-Za-z0-9-]@, and any tag
-- whose @-@-separated subtags are not each one to eight characters — which covers
-- a leading, trailing or doubled hyphen (@-he@, @he-@, @he--IL@) and an
-- over-long subtag, because BCP 47 spells every subtag @1*8alphanum@.
--
-- __That is a shape check, not a grammar.__ It does not know which subtags are
-- registered, nor that a script sits before a region; @xx-Qrst@ passes. The line
-- is drawn at "could this be a language tag at all", because the point is to keep
-- an unreadable value out of an attribute, not to validate against the IANA
-- registry — which would mean vendoring it.
langTagReader :: ReadM LangTag
langTagReader = eitherReader \input ->
  let tag             = Text.strip (Text.pack input)
      subtags         = Text.splitOn "-" tag
      (primary, rest) = Text.break (== '-') tag
      bad why = Left $ "Invalid --lang value " <> show input <> ": " <> why
                     <> " (expected a BCP 47 language tag, e.g. he, he-IL, az-Arab)"
  in if Text.null tag
       then bad "empty"
     else if not (Text.all isLangTagChar tag)
       then bad "only letters, digits and '-' are allowed"
     else if any (\ st -> Text.null st || Text.length st > 8) subtags
       then bad "each '-'-separated subtag must be 1 to 8 characters"
     else Right (MkLangTag (Text.toLower primary <> rest))

-- | The @--lang@ option itself, so that every verb that takes one takes the
-- same one. @help@ differs between verbs only in what it calls the output.
langOption :: String -> Options.Parser (Maybe LangTag)
langOption what = optional $
  option langTagReader
    ( long "lang"
   <> metavar "SUBTAG"
   <> help ("Render using the @nlg:SUBTAG annotations, e.g. --lang he. A "
         <> what <> " with no rendering in that language falls back to its "
         <> "default one, so a partial translation still produces a whole document.")
    )

----------------------------------------------------------------------------
-- Evaluation config
----------------------------------------------------------------------------

-- | Build an `EvalConfig` honoring either the `--fixed-now` flag or the
-- `JL4_FIXED_NOW` environment variable. Use this for the verbs that never print a
-- trace (`check`, `batch`, the exporters); `l4 run` uses 'makeRunEvalConfig'.
makeEvalConfig :: FixedNowOpt -> IO EvalConfig
makeEvalConfig (FixedNowOpt mClock) = do
  envFixed <- readFixedNowEnv
  resolveEvalConfig (mClock <|> envFixed) makeTracePolicyForEval

-- | The `EvalConfig` for `l4 run`. Same clock handling as 'makeEvalConfig';
-- the trace policy follows the @--trace@ mode, see 'makeTracePolicyForRun'.
-- @l4 run@ prints each trace under @Trace:@, so the directives' diagnostics
-- leave it out ('traceInDiagnostic'), and it is printed once.
makeRunEvalConfig :: TraceTextMode -> FixedNowOpt -> IO EvalConfig
makeRunEvalConfig traceMode (FixedNowOpt mClock) = do
  envFixed <- readFixedNowEnv
  cfg <- resolveEvalConfig (mClock <|> envFixed) (makeTracePolicyForRun traceMode)
  pure cfg { traceInDiagnostic = False }

-- | The trace policy for @file@ alone: a module @file@ imports is evaluated
-- with no trace ('traceOnlyIn'), because @l4 run FILE@ prints the results of
-- @FILE@ and of no other module. The entry module is named the way
-- 'oneshotL4ActionWithDiags' names it to the rules: 'normalizeFilePath' of the
-- path as given. On main, @RunConfigSpec@ in @l4-cli-test@ runs the rules
-- under this config; this tree has no such spec (the sync of 2026-12-19 left
-- it out), and @l4-cli-test@'s examples of @l4 run@ on a bare file name, an
-- absolute path and an importing file pin what the binary shows. (A review
-- addition of the port of this to main, legalese/l4-ide#850.)
traceOnlyFor :: FilePath -> EvalConfig -> EvalConfig
traceOnlyFor file cfg =
  cfg { traceOnlyIn = Just (normalizedFilePathToUri (normalizeFilePath file)) }

-- | No trace for anything: the policy of every verb that prints only results.
makeTracePolicyForEval :: TracePolicy
makeTracePolicyForEval =
  TracePolicy
    { evalDirectiveTrace = NoTrace
    , evaltraceDirectiveTrace = NoTrace
    }

-- | Trace policy used by `l4 run`. Collecting a trace costs time and memory, so
-- it is collected for @#EVALTRACE@ directives only, and only when @--trace@ is
-- @full@. A plain @#EVAL@ (or @#ASSERT@) never collects one, whatever the mode,
-- and keeps its "no trace captured" line.
--
-- The policy is for the entry module alone when @l4 run@ is given one file
-- ('traceOnlyFor' sets 'traceOnlyIn'). @l4 run@ prints only the entry module's
-- results, so an @#EVALTRACE@ inside an IMPORTed module is evaluated, as an
-- @#EVAL@ is, and collects no trace. Before that, 'LSP.L4.Rules' evaluated
-- every module in the import closure under the one policy, and the trace was
-- collected and then discarded. (Measured 2026-12-03 on nye for the review of
-- legalese/l4-ide#850, on a 100000-step @#EVALTRACE@ in an imported module:
-- 1.7 s and 1.0 GB with the trace collected, 0.25 s and 0.2 GB with it not.)
-- Given several files, @l4 run@ evaluates them in shared sessions
-- ('overSeveralFiles'), and every module keeps the policy.
makeTracePolicyForRun :: TraceTextMode -> TracePolicy
makeTracePolicyForRun = \case
  TraceTextNone -> makeTracePolicyForEval
  TraceTextFull -> TracePolicy.withTextTrace GraphViz2.defaultGraphVizOptions

-- | Trace policy used by `l4 trace`. `#EVAL` stays silent so the user can
-- still author `#EVAL` directives without being drowned in trace output;
-- `#EVALTRACE` directives do emit.
makeTracePolicyForTrace :: GraphVizFormat -> Maybe FilePath -> TracePolicy
makeTracePolicyForTrace fmt outputDir =
  let gvOpts = GraphViz2.GraphVizOptions
        { GraphViz2.includeValues = True
        , GraphViz2.showUnevaluated = True
        , GraphViz2.simplifyTrivial = False
        , GraphViz2.maxDepth = Nothing
        , GraphViz2.collapseFunctionLookups = False
        , GraphViz2.collapseSimplePaths = False
        , GraphViz2.deduplicateBindings = True
        }
      dest = case outputDir of
        Nothing -> Stdout
        Just dir -> FilesOnly dir
      traceFmt = graphVizFormatToTraceFormat fmt
  in TracePolicy
       { evalDirectiveTrace = NoTrace
       , evaltraceDirectiveTrace = CollectTrace (TraceOptions traceFmt dest gvOpts)
       }

----------------------------------------------------------------------------
-- Running the LSP pipeline
----------------------------------------------------------------------------

-- | Run a one-shot Shake action against `fp` and collect both the inner
-- action's result *and* any Warning/Error priority diagnostic lines the
-- LSP rules emitted. Info/Debug chatter (e.g. import-resolution progress)
-- is filtered out so CLI output stays clean — callers that want verbose
-- progress can use 'runOneshotVerbose' with their own recorder.
runOneshot
  :: EvalConfig
  -> FilePath
  -> (NormalizedFilePath -> Action b)
  -> IO ([Text], b)
runOneshot evalConfig fp act = do
  -- Debug-priority messages (very verbose Shake internals) are dropped, and
  -- Info/Warning/Error kept: real parse/type diagnostics come through at Info
  -- priority via the LSP publishDiagnostics hook, so we can't just filter by
  -- priority alone.  We scrub progress chatter out of the rendered Text list
  -- below with `isProgressChatter`.
  (getLog, filteredRec) <- makeCliRecorder
  res <- oneshotL4Action filteredRec evalConfig fp act
  rawErrs <- getLog
  -- Post-filter: drop lines matching known progress-chatter prefixes.
  pure (filter (not . isProgressChatter) rawErrs, res)

-- | Like 'runOneshot', but additionally returns the structured diagnostics
-- published to the Shake store during the run, across every file in the import
-- closure and not just the entry file.
--
-- The rendered @[Text]@ is still returned for display; the @[FileDiagnostic]@
-- is what a caller consults for a verdict that knows severity. An import cycle
-- is the case that needs it: a module on a ring has no typecheck, so a file that
-- imports one is checked without it, and its own result can look successful.
runOneshotWithDiagnostics
  :: EvalConfig
  -> FilePath
  -> (NormalizedFilePath -> Action b)
  -> IO ([Text], [FileDiagnostic], b)
runOneshotWithDiagnostics evalConfig fp act = do
  (getLog, filteredRec) <- makeCliRecorder
  (diags, res) <- Oneshot.oneshotL4ActionWithDiags filteredRec evalConfig fp act
  rawErrs <- getLog
  pure (filter (not . isProgressChatter) rawErrs, diags, res)

-- | The file an analysis is given, or, for one that cannot be read as L4, what
-- the pipeline said of it. What does not check is left out of it
-- ("LSP.L4.Analysis.Load").
--
-- With what the pipeline said of it, which 'noteLeftOut' shows.
loadForAnalysis :: EvalConfig -> FilePath -> (NormalizedUri -> Action (Maybe a)) -> IO (Either [Text] ([Text], a))
loadForAnalysis evalConfig fp loader = do
  (errs, _, res) <- runOneshotWithDiagnostics evalConfig fp \nfp -> do
    _ <- Shake.addVirtualFileFromFS nfp
    loader (normalizedFilePathToUri nfp)
  pure (maybe (Left errs) (Right . (errs,)) res)

-- | For a file with errors, those errors, as 'l4 check' shows them, and that
-- the report is on the rest.
noteLeftOut :: Text -> FilePath -> [Text] -> [LeftOut] -> IO ()
noteLeftOut cmd fp errs leftOut = unless (null leftOut) $ putDiagnostics
  (errs <> [cmd <> ": " <> Text.pack fp <> " could not be checked in full: what has an error, and what reads that, is left out of the report"])

-- | @--depth@, for the analyses that write recursion out.
depthOption :: Options.Parser Int
depthOption = option (eitherReader readDepth)
  ( long "depth"
 <> metavar "N"
 <> Options.value defaultDepth
 <> Options.showDefault
 <> help ("Follow a rule that calls itself, or walks along a list, this many steps (1 to " <> show maxDepth <> "); more takes longer")
  )
 where
  readDepth s = case reads s of
    [(n, "")] | n > 0 && n <= maxDepth -> Right n
    _ -> Left ("--depth must be a whole number between 1 and " <> show maxDepth <> ", not " <> s)

-- | @--max-obligations@, for the commands that run contracts: 'Nothing' where it
-- is not given, so that another option can stand in for its default. The text
-- names those that do.
obligationsOption :: String -> Options.Parser (Maybe Int)
obligationsOption others = optional $ option (eitherReader readMostObligations)
  ( long "max-obligations"
 <> metavar "N"
 <> help ("Stop a contract that has more than N obligations in force at once (default: " <> show maximumObligations <> ", unless " <> others <> " says another number)")
  )

-- | @--max-memory@, in megabytes, for the commands that check rules or run them
-- ('withMaxMemory').
maxMemoryOption :: Options.Parser Int
maxMemoryOption = option (eitherReader readMegabytes)
  ( long "max-memory"
 <> metavar "MB"
 <> Options.value usualMemory
 <> Options.showDefault
 <> help ("Raise or lower together the limits on what can grow without end, in proportion to this number of megabytes: the obligations open at once, "
       <> "how deep a rule may call itself, and how many missing branches a warning lists. It does not limit the memory of the program")
  )
 where
  readMegabytes s = case reads s of
    [(n, "")] | n > 0 && n <= (1_048_576 :: Integer) -> Right (fromInteger n)
    _ -> Left ("--max-memory must be a whole number of megabytes from 1 to 1048576, not " <> s)

-- | The @--max-memory@ at which every limit is the usual one.
usualMemory :: Int
usualMemory = 500

-- | The configuration with the limits that @--max-memory@ sets. The flag says
-- whether @--max-obligations@ or @--max-open@ was given: then the obligations are
-- left as they say. It comes after 'withEvalLimits', which sets their default.
--
-- Where the check for missing branches gives up without a word, a lower number
-- would hide a warning, so those two caps only go up.
withMaxMemory :: Int -> Bool -> EvalConfig -> EvalConfig
withMaxMemory megabytes obligationsGiven cfg = bounded
  { maxFrames = scaled maximumFrameDepth
  , listCaps = MkListCaps
      { uncoveredSets = max usualListCaps.uncoveredSets (scaled usualListCaps.uncoveredSets)
      , missingListed = max usualListCaps.missingListed (scaled usualListCaps.missingListed)
      , firstListed   = scaled usualListCaps.firstListed
      }
  }
 where
  scaled usual = max 1 (usual * megabytes `div` usualMemory)
  bounded
    | obligationsGiven = cfg
    | otherwise = cfg
        { maxObligations = scaled maximumObligations
        , maxOpenObligations = Just (scaled maximumOpenObligations)
        }

readMostObligations :: String -> Either String Int
readMostObligations s = case reads s of
  [(n, "")] | n > 0 -> Right n
  _ -> Left ("--max-obligations must be a whole number that is 1 or more, not " <> s)

-- | The recorder a command collects the pipeline's log with, as text, without
-- its Debug-priority messages.
--
-- With no editor to publish to, the pipeline logs every diagnostic of a file
-- each time that file's diagnostics change ('Shake.LogDiagsDiffButNoLspEnv'),
-- so a command that printed the log printed each diagnostic once for every
-- later change to its file's diagnostics: @l4 run@ printed a type checker's
-- warning three times and an error of the export check twice, and @l4 check@
-- a type checker's warning twice (review of #779, 2026-11-21). Each list
-- holds all of the file's diagnostics, so only the last one of each file is
-- kept, where it falls in the log ('Oneshot.latestDiagnostics'); it is printed as it
-- was.
makeCliRecorder :: IO (IO [Text], Recorder (WithPriority Oneshot.Log))
makeCliRecorder = do
  (getLog, refRecorder) <- makeKeyedRefRecorder Oneshot.diagnosticsOf pretty
  let keep wp = wp.priority /= Debug
  pure (Oneshot.latestDiagnostics <$> getLog, cfilter keep refRecorder)

-- 'hasBlockingError' (re-exported) is the rule for whether a diagnostics set
-- should make a CLI command exit non-zero. It lives in jl4-lsp so that the
-- editor's Deploy buttons refuse exactly what @l4 check@ and @l4 deploy@ do.
-- It leaves out the evaluator's diagnostics (source @\"eval\"@), so that it
-- speaks only about structural diagnostics and stays usable by commands that
-- never evaluate (notably @l4 check@).
--
-- That exclusion is NOT the whole exit-code contract for @l4 run@. Ruled by
-- Meng 2026-08-01: a @#EVAL@ that CRASHES during evaluation must be loud — it
-- exits non-zero; ruled 2026-09-29: so must an @#ASSERT@ that evaluates to
-- false. @l4 run@ therefore applies its own check on the directive results
-- ('L4.Cli.Run.evalDirectiveFailsRun') in addition to calling this predicate.
--
-- If silencing is ever wanted, add a @-q@ \/ @--quiet-eval@ option to @l4 run@
-- that restores exit 0 for a crashed directive — rather than flipping the
-- default back.

-- | Returns True for rendered log lines that represent internal
-- bookkeeping (import resolution, VFS lookups, Shake db progress) rather
-- than user-facing diagnostics.
--
-- The rendered format puts priority + content inline, e.g.
-- @"Info | [Import Resolution] Found on filesystem: ..."@, so we look
-- past the @"Priority | "@ prefix.
--
-- Import-resolution lines at Warning/Error priority are NOT chatter: they
-- carry the library-shadow warning (multiple differing copies of a module
-- visible; see specs/as-built/import-resolution.md) and module-not-found notices,
-- which a CLI user must see.
isProgressChatter :: Text -> Bool
isProgressChatter txt =
  let (mPriority, body) = splitPriorityPrefix txt
      starts p = p `Text.isPrefixOf` body
      warningOrWorse = mPriority `elem` [Just "Warning", Just "Error"]
  in  (starts "[Import Resolution]" && not warningOrWorse)
   || starts "[VFS"
   || starts "Ide: Shake"
   || starts "Shake:"
   || starts "Finishing writing Shake database"
   || starts "Opening Shake database"
   || Text.null (Text.strip body)

-- | Split a rendered log line into its priority column (if present) and body.
splitPriorityPrefix :: Text -> (Maybe Text, Text)
splitPriorityPrefix txt =
  case Text.breakOn " | " txt of
    (prio, rest) | not (Text.null rest) -> (Just (Text.strip prio), Text.stripStart (Text.drop 3 rest))
    _                                   -> (Nothing, txt)

-- | Like 'runOneshot', but routes LSP diagnostics through a caller-supplied
-- recorder (e.g. one backed by stderr) and returns only the action's result.
-- Used by @l4 trace@ / @l4 state-graph@ where the caller wants interleaved
-- progress visible.
runOneshotVerbose
  :: Recorder (WithPriority Oneshot.Log)
  -> EvalConfig
  -> FilePath
  -> (NormalizedFilePath -> Action b)
  -> IO b
runOneshotVerbose recorder evalConfig fp act =
  oneshotL4Action recorder evalConfig fp act

----------------------------------------------------------------------------
-- Several files in one run
----------------------------------------------------------------------------

-- | The files of a command that takes one or several.
filesParser :: String -> Options.Parser (NonEmpty FilePath)
filesParser what =
  NonEmpty.fromList <$> Options.some (Options.strArgument (metavar "FILE..." <> help what))

-- | What the pipeline made of one file: the lines to print as its diagnostics,
-- the diagnostics themselves, and the result of the command's own action.
-- 'runOneshotWithDiagnostics' gives it for a file that is alone.
type FileRun a = ([Text], [FileDiagnostic], a)

-- | @l4 check@ and @l4 run@ over several files: do each in turn, in the order
-- given, print it as soon as it is done, and exit with success only if every
-- one passed.
--
-- Files of one directory share a session, so a module that several of them
-- import is checked once and evaluated once. What each file is told is what it
-- would be told alone; "LSP.L4.SharedSession" is how.
--
-- With @--json@, one object a line, each the object the command prints for that
-- file alone; as text, a line @== FILE@ before each file's output, and at the
-- end, on the error output, how many files failed and which. A file that cannot
-- be read fails, and the others are still done. (The layout, and what is said of
-- an unreadable file: decided by Claude 2026-12-11, pending Meng's review.)
overSeveralFiles
  :: String
     -- ^ the command, for the closing line
  -> Bool
     -- ^ @--json@
  -> EvalConfig
  -> NonEmpty FilePath
  -> (NormalizedFilePath -> Action a)
  -> (FilePath -> FileRun a -> IO Bool)
     -- ^ print a file's outcome as for a file alone, and say whether it passed
  -> (FilePath -> Text -> IO ())
     -- ^ print the outcome of a file that could not be done, given why
  -> IO b
overSeveralFiles command json evalConfig files act printRun printUndone = do
  -- so that each file's output is out when the file is done, and, as text, in
  -- step with what goes to the error output
  hSetBuffering stdout LineBuffering
  passed <- runSharingSessions evalConfig (NonEmpty.toList files) act \ file outcome -> do
    unless json $ putStrLn ("== " <> file)
    ok <- case outcome of
      Right run -> printRun file run
      Left why -> False <$ printUndone file why
    pure (file, ok)
  let failed = [ file | (file, False) <- passed ]
  unless json $ hPutStrLn stderr $
    command <> ": " <> show (length failed) <> " of " <> show (length passed) <> " files failed"
      <> (if null failed then "" else ": " <> List.intercalate ", " failed)
  if null failed then exitSuccess else exitFailure

-- | Run an action on each file in turn, handing each outcome on before the next
-- file is started. 'Left' says why a file could not be done.
--
-- A session is shared by the files whose names have the same directory part,
-- because a session looks @IMPORT@s up from one root directory, which for a
-- file alone is its own directory.
runSharingSessions
  :: EvalConfig
  -> [FilePath]
  -> (NormalizedFilePath -> Action a)
  -> (FilePath -> Either Text (FileRun a) -> IO r)
  -> IO [r]
runSharingSessions evalConfig files act next = do
  -- 'Left' a directory, whose files share; 'Right' the place in the list of a
  -- file that must have a session of its own
  homes <- for (zip [0 :: Int ..] files) \ (i, file) ->
    SharedSession.needsOwnSession file >>= \ own ->
      pure (if own then Right i else Left (takeDirectory file))
  let lastUse = Map.fromList (zip homes [0 :: Int ..])
  open <- newIORef Map.empty
  for (zip3 [0 :: Int ..] homes files) \ (i, home, file) -> do
    sessions <- readIORef open
    session <- maybe (openSession evalConfig (takeDirectory file)) pure (Map.lookup home sessions)
    writeIORef open (Map.insert home session sessions)
    outcome <- tryOneFile (runInSession session file act)
    -- A session that no later file needs is let go, to give its memory back. A
    -- file that cannot be read leaves its session as it was; anything else that
    -- stops one may have left the session half done, so that is let go too.
    let broken = either (isNothing . fromException @IOException) (const False) outcome
    when (broken || Map.lookup home lastUse == Just i) $
      modifyIORef' open (Map.delete home)
    next file (first explain outcome)
  where
    explain e = "l4: " <> Text.pack (maybe (displayException e) show (fromException @IOException e))

-- | A shared session, with a way to take what it has logged since the last
-- time, other than diagnostics: an import that resolves to nothing, for one,
-- which a session says once.
data OpenSession = OpenSession
  { session :: SharedSession.Session
  , takeNotices :: IO [Text]
  }

openSession :: EvalConfig -> FilePath -> IO OpenSession
openSession evalConfig rootDirectory = do
  (getLog, recorder) <- makeKeyedRefRecorder Oneshot.diagnosticsOf pretty
  -- the log's lists of diagnostics are not wanted: 'runInSession'
  let keep wp = wp.priority /= Debug && isNothing (Oneshot.diagnosticsOf wp.payload)
  new <- SharedSession.newSession (cfilter keep recorder) evalConfig rootDirectory
  taken <- newIORef 0
  pure OpenSession
    { session = new
    , takeNotices = do
        entries <- getLog
        n <- readIORef taken
        writeIORef taken (length entries)
        pure (filter (not . isProgressChatter) (map snd (drop n entries)))
    }

-- | One file's run in a shared session. Its diagnostics come from the session's
-- store and not from the log, because the log gives a module's diagnostics only
-- when they are first found, and a later file that imports the module needs
-- them too.
runInSession :: OpenSession -> FilePath -> (NormalizedFilePath -> Action a) -> IO (FileRun a)
runInSession open file act = do
  let nfp = normalizeFilePath file
  (byModule, result) <- SharedSession.askSession open.session do
    result <- act nfp
    byModule <- SharedSession.diagnosticsAsAlone (normalizedFilePathToUri nfp)
    pure (byModule, result)
  notices <- open.takeNotices
  listed <- traverse (uncurry renderDiagnostics) byModule
  pure (notices <> listed, concatMap snd byModule, result)

-- | Stop a command that analyses a file (@l4 prove@, @l4 verify@,
-- @l4 coverage@) with exit 1 when the file does not pass @l4 check@: its own
-- type check can succeed while an @IMPORT@ resolves to no module, or names a
-- file that does not parse ('hasBlockingError'), and the command would then
-- report on the file as if the import were not there (@l4 verify@ and
-- @l4 coverage@ exited 0). Only the blocking errors are printed, without the
-- evaluator's own lines. From main's #938 review (713546ab2), whose tests
-- pin exit 1 for both cases in each command.
refuseUnlessClosureChecks :: Text -> [FileDiagnostic] -> IO ()
refuseUnlessClosureChecks cmd diags = when (hasBlockingError diags) do
  rendered <- traverse (uncurry renderDiagnostics) (Map.toList byModule)
  putDiagnostics (rendered <> [cmd <> ": the file, or a file it imports, does not check"])
  exitWith (ExitFailure 1)
  where
    byModule = Map.fromListWith (flip (<>)) [ (fd.fdFilePath, [fd]) | fd <- diags, isBlockingDiagnostic fd ]

-- | A module's diagnostics in the words a run of one file prints them in.
renderDiagnostics :: NormalizedUri -> [FileDiagnostic] -> IO Text
renderDiagnostics uri diagnostics = do
  (getLog, recorder) <- makeKeyedRefRecorder Oneshot.diagnosticsOf pretty
  logWith recorder Info (Oneshot.ShakeLog (Shake.LogDiagsDiffButNoLspEnv uri diagnostics))
  Text.concat . map snd <$> getLog

-- | Catch what stops the work on one file, a file that does not exist for one,
-- so that the other files are still done. An interrupt, or running out of
-- memory, still stops the command.
tryOneFile :: IO a -> IO (Either SomeException a)
tryOneFile work = try work >>= \ case
  Left e | Just (_ :: SomeAsyncException) <- fromException e -> throwIO e
  outcome -> pure outcome

----------------------------------------------------------------------------
-- Trace text rendering
----------------------------------------------------------------------------

data TraceTextMode
  = TraceTextNone
  | TraceTextFull
  deriving (Eq, Show)

renderTraceTextMode :: TraceTextMode -> String
renderTraceTextMode = \case
  TraceTextNone -> "none"
  TraceTextFull -> "full"

traceTextModeReader :: ReadM TraceTextMode
traceTextModeReader = eitherReader \input ->
  case Text.toLower (Text.pack input) of
    "none" -> Right TraceTextNone
    "off" -> Right TraceTextNone
    "full" -> Right TraceTextFull
    "text" -> Right TraceTextFull
    "ascii" -> Right TraceTextFull
    other -> Left $ "Invalid trace MODE: " <> Text.unpack other <> " (expected none|full)"

-- | A result that holds a fact nobody supplied, anywhere in the answer, is an
-- answer that waits for it: the undetermined result, naming what it needs,
-- as one whose answer is such a fact itself is. For a caller that hands the
-- answer on to a program, @l4 batch@ and @l4 list-exports@: the program reads
-- the JSON that 'L4.EvaluateLazy.evalDirectiveResultToJsonWithFields' writes,
-- where an unknown is the text @<assumed:late>@ (or @<unknown:...>@) in the
-- place of a boolean, a number or a field, and it would take that text for the
-- answer (legalese/l4-ide#1605; decided by Claude 2026-12-30, pending Meng's
-- review). @l4 run@ keeps printing such an answer as the value it is
-- (@P OF late, 5@), which names the unknown to a reader, and the result of
-- @#EVAL@ is not changed. The rule that a value holding only bare inputs
-- below its root is a value (UNKNOWN-EVALUATION-SPEC §4.7.4, C4) is the
-- reader's of a printed answer, not a program's.
waitsOnUnknown :: EvalDirectiveResult -> EvalDirectiveResult
waitsOnUnknown r = case r.result of
  Reduction (Reduced val)
    | Just ns <- NonEmpty.nonEmpty (List.nub (unknownsIn val)) ->
        r { result = Reduction (ReducedUndetermined ns) }
  _ -> r
  where
    unknownsIn = \ case
      Omitted                -> []
      MkNF (ValAssumed n ty) -> [TInput n ty]
      MkNF (ValTerm t)       -> termNames t
      MkNF v                 -> concatMap unknownsIn (toList v)

renderEvalOutput :: TraceTextMode -> Int -> EvalDirectiveResult -> Text
renderEvalOutput traceMode idx MkEvalDirectiveResult{range = mRange, result, trace = mTrace, shownLedger = led, notes = ns0, presumed, dated} =
  Text.intercalate "\n\n" $ catMaybes
    [ Just headerLine
    -- a dated trace's residual and breach print their instants as dates
    -- (Time Units U4, 'datedOr'); a declared breach says when it took effect
    -- (smucclaw/l4-ide#1167); every other value as before
    , Just ("Result:\n" <> indentBlockText (datedOr renderEvalValue dated result))
    , notesSection
    , ledgerSection
    , traceSection
    ]
  where
    -- what the run reported without failing (an early act, R-X6; an empty
    -- window), and each TYPICALLY default it took (W11): dropped when there
    -- is nothing, like the ledger
    ns = ns0 <> defaultNotes mTrace presumed
    notesSection = case ns of
      [] -> Nothing
      _  -> Just ("Notes:\n" <> indentBlockText (Text.intercalate "\n" ns))
    headerLine =
      let idxText = Text.pack (show idx)
          rangeText = maybe "" (\rng -> " @ " <> prettySrcRange rng) mRange
      in "Evaluation[" <> idxText <> "]" <> rangeText
    -- STATE-AS-LEDGER M2: surface the ledger this directive produced (the
    -- RECORD/COMMIT/ATTEST writes). 'prettyLedger' returns empty for a directive
    -- that wrote nothing, so we drop the section in that case.
    ledgerSection =
      let body = foldMap prettyLedger led
      in if Text.null body then Nothing else Just (Text.dropWhile (== '\n') body)
    traceSection = case traceMode of
      TraceTextNone -> Nothing
      TraceTextFull ->
        let traceBody = case (mTrace, result) of
              (Just t, _) -> prettyLayout t
              -- refused because an earlier directive stopped the run: it
              -- was not evaluated, so there is nothing to trace
              (Nothing, Reduction (ReducedErrored (UserEvalException (NotEvaluated _ _)))) -> "(not evaluated)"
              (Nothing, Assertion (Errored (UserEvalException (NotEvaluated _ _)))) -> "(not evaluated)"
              (Nothing, _) -> "(no trace captured; add #EVALTRACE to the directive)"
        in Just ("Trace:\n" <> indentBlockText traceBody)

renderEvalValue :: EvalDirectiveValue -> Text
renderEvalValue = \case
  Assertion a -> prettyAssertionOutcome a
  Reduction r -> prettyReductionOutcome r

indentBlockText :: Text -> Text
indentBlockText txt =
  let ls = case Text.lines txt of
             [] -> [""]
             xs -> xs
  in Text.unlines (map ("  " <>) ls)

----------------------------------------------------------------------------
-- GraphViz format
----------------------------------------------------------------------------

data GraphVizFormat
  = DotFormat
  | PngFormat
  | SvgFormat
  deriving (Eq, Show)

graphVizFormatExt :: GraphVizFormat -> String
graphVizFormatExt = \case
  DotFormat -> "dot"
  PngFormat -> "png"
  SvgFormat -> "svg"

graphVizFormatReader :: ReadM GraphVizFormat
graphVizFormatReader = eitherReader \input ->
  case Text.toLower (Text.pack input) of
    "dot" -> Right DotFormat
    "png" -> Right PngFormat
    "svg" -> Right SvgFormat
    other -> Left $ "Invalid format: " <> Text.unpack other <> " (expected dot|png|svg)"

graphVizFormatToTraceFormat :: GraphVizFormat -> TracePolicy.TraceFormat
graphVizFormatToTraceFormat = \case
  DotFormat -> TracePolicy.DotFormat
  PngFormat -> TracePolicy.PngFormat
  SvgFormat -> TracePolicy.SvgFormat

----------------------------------------------------------------------------
-- Diagnostic dump helpers
----------------------------------------------------------------------------

-- | Write collected diagnostic lines to stderr, one per line ('hPutLines').
putDiagnostics :: [Text] -> IO ()
putDiagnostics = hPutLines stderr

-- | Write lines to a handle, each followed by a newline, as the handle's own
-- text output would write them (UTF-8, which @Main@ sets on all three standard
-- handles, and the platform's newline), but as bytes, in one write.
--
-- Not through the handle's text output, for two reasons. stderr is unbuffered,
-- and base writes text to an unbuffered handle one character at a time, a
-- system call for each: a diagnostic can be long (@l4 trace@ puts a directive's
-- trace in it). And on Windows, where each newline is written as CR LF, the
-- block-buffered text output of the text library we build with drops the CR of
-- a newline that falls on the last free place of its buffer: a long trace lost
-- it from a few of its lines, on stdout too.
hPutLines :: Handle -> [Text] -> IO ()
hPutLines h = BS.hPut h . encodeLines nativeNewline

-- | The bytes 'hPutLines' writes: each line in UTF-8, followed by a newline, and
-- each newline, inside a line or after it, written as @nl@ says.
encodeLines :: Newline -> [Text] -> BS.ByteString
encodeLines nl = TextEncoding.encodeUtf8 . Text.concat . map withEnd
 where
  withEnd l = case nl of
    LF   -> l <> "\n"
    CRLF -> Text.replace "\n" "\r\n" l <> "\r\n"

-- | Convert a list of rendered diagnostic lines to a JSON array of strings.
-- A richer structured-diagnostics shape is a future upgrade; for now the
-- JSON envelope quotes the already-prettified LSP log text.
diagnosticsToJson :: [Text] -> Aeson.Value
diagnosticsToJson = Aeson.toJSON

-- | A file that type-checked, with the modules it imports. ('Rules.TypeCheckResult'
-- is exported from here, so that a package that only reads it need not depend
-- on @jl4-lsp@; its fields have types of @jl4-core@.)
data LoadedModule = MkLoadedModule
  { lmCheck   :: Rules.TypeCheckResult
    -- ^ the result of checking the file; its @module'@ is the module itself
  , lmImports :: [Module Resolved]
    -- ^ every module it imports, transitively, once each ('transitiveDeps')
  }

-- | The loading that @l4 export@ does, for a command that reads a whole
-- checked module (an export format added through "L4.Cli.Extensions", for
-- one): run the pipeline on the file, and give back the module with its
-- imports if it type-checked. The diagnostics come first, warnings among
-- them; print them as an export does, since the output is handed to someone
-- else. 'Nothing' means there is no successful type check, and the caller says
-- so and fails.
loadChecked :: EvalConfig -> FilePath -> IO ([Text], Maybe LoadedModule)
loadChecked evalConfig fp = fmap (fmap fst) <$> loadWith Rules.passesCheck evalConfig fp (\ _ -> pure ())

-- | 'loadChecked', and the results of evaluating the file's directives
-- (@#EVAL@, @#ASSERT@ and the like), in the order @l4 run@ prints them, for an
-- export that needs the evaluator's verdicts. It is the same load: the
-- file is read and checked once, and the evaluation is a rule of the same run
-- that uses the check. A file with no directives gives an empty list.
-- 'Nothing' means the file was not evaluated: it, or a module it imports, did
-- not type-check, or an import was not found ('Rules.passesCheck', the test
-- @l4 explore@ and the other commands refuse a module by), or the evaluation
-- produced nothing; the diagnostics say why. Before
-- this was gated, a module whose import was broken gave an empty list, which
-- an export could not tell from a file with no directives (decided by Claude
-- 2026-12-02, pending Meng's review). What is in a result is in
-- "L4.EvaluateLazy", in @jl4-core@.
loadCheckedEvaluated :: EvalConfig -> FilePath -> IO ([Text], Maybe (LoadedModule, [EvalDirectiveResult]))
loadCheckedEvaluated evalConfig fp = do
  (errs, loaded) <- loadWith Rules.passesCheck evalConfig fp \ uri -> Shake.use Rules.EvaluateLazy uri
  pure (errs, loaded >>= \ (lm, mResults) -> (,) lm <$> mResults)

-- | One run of the pipeline on the file: the type check and, if the caller's
-- test of it holds, whatever else the caller asks of the same run.
loadWith :: (Rules.TypeCheckResult -> Bool) -> EvalConfig -> FilePath -> (NormalizedUri -> Action a) -> IO ([Text], Maybe (LoadedModule, a))
loadWith accept evalConfig fp more = do
  (errs, loaded) <- runOneshot evalConfig fp \nfp -> do
    let uri = normalizedFilePathToUri nfp
    _ <- Shake.addVirtualFileFromFS nfp
    mTc <- Shake.use Rules.SuccessfulTypeCheck uri
    case mTc of
      Just tc | accept tc -> Just . (,) tc <$> more uri
      _ -> pure Nothing
  pure (errs, fmap (\ (tc, a) -> (MkLoadedModule {lmCheck = tc, lmImports = transitiveDeps tc}, a)) loaded)

-- | Every module the checked one reaches through @IMPORT@, transitively, once
-- each, in the order a depth-first walk of the imports first meets it
-- ('Rules.transitiveDependencies'). This used to recurse into each
-- dependency's own list, which is already transitive, so it listed a module
-- once per import path and took time exponential in the depth of the imports
-- (smucclaw\/l4-ide#1008). 'dedupModules' is now a no-op on it.
transitiveDeps :: Rules.TypeCheckResult -> [Module Resolved]
transitiveDeps tc = map (.module') (Rules.transitiveDependencies tc)

dedupModules :: [Module Resolved] -> [Module Resolved]
dedupModules = List.nubBy (\a b -> muri a == muri b)
 where
  muri (MkModule _ u _) = u
