-- | Shared helpers for the l4 CLI subcommands.
--
-- Everything here is neutral to a specific command so individual
-- @L4.Cli.*@ modules stay narrow and readable.
module L4.Cli.Common
  ( -- * Shared options
    FixedNowOpt(..)
  , fixedNowParser
  , parseFixedNowText
  , langTagReader
  , langOption

    -- * Evaluation config
  , makeEvalConfig
  , makeRunEvalConfig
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
  , limitsOption
  , hasBlockingError
  , transitiveDeps
  , dedupModules

    -- * Rendering
  , TraceTextMode(..)
  , traceTextModeReader
  , renderTraceTextMode
  , renderEvalOutput
  , renderEvalValue
  , indentBlockText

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
import Data.Maybe (catMaybes)
import Data.Time (UTCTime)
import Options.Applicative (ReadM, eitherReader, long, metavar, help, option, optional)
import qualified Options.Applicative as Options
import qualified Data.ByteString as BS
import qualified Data.Text.Encoding as TextEncoding
import System.IO (Handle, Newline (..), nativeNewline, stderr)
import Control.Applicative ((<|>))

import LSP.Core.Types.Diagnostics (FileDiagnostic(..))
import LSP.L4.Analysis.Load (LeftOut)
import LSP.L4.BlockingErrors (hasBlockingError)
import LSP.L4.Oneshot (oneshotL4Action)
import qualified LSP.L4.Oneshot as Oneshot
import LSP.Logger
  ( Priority(..)
  , Recorder
  , WithPriority(..)
  , cfilter
  , makeKeyedRefRecorder
  , pretty
  )
import qualified LSP.Core.Shake as Shake
import qualified Data.Set as Set
import Language.LSP.Protocol.Types (NormalizedFilePath, NormalizedUri, normalizedFilePathToUri)
import LSP.Core.Types.Location (normalizeFilePath)
import Development.IDE.Graph (Action)

import L4.Lexer (LangTag(..), isLangTagChar)
import L4.Limits (Limits, limitsFor, mostMemory, usualMemory)
import qualified LSP.L4.Rules as Rules
import L4.Prove.Lower (defaultDepth, maxDepth)
import L4.Syntax (Module (..), Resolved)
import qualified Data.List as List
import L4.EvaluateLazy
  ( EvalConfig(traceOnlyIn, traceInDiagnostic)
  , EvalDirectiveResult(..)
  , EvalDirectiveValue(..)
  , parseFixedNow
  , prettyAssertionOutcome
  , prettyReductionOutcome
  , readFixedNowEnv
  , resolveEvalConfig
  )
import qualified L4.EvaluateLazy.GraphViz2 as GraphViz2
import L4.Parser.SrcSpan (prettySrcRange)
import L4.Print (prettyLayout)
import qualified L4.TracePolicy as TracePolicy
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
-- `L4_NOW` environment variable. Use this for the verbs that never print a
-- trace (`check`, `batch`, the exporters); `l4 run` uses 'makeRunEvalConfig'.
makeEvalConfig :: FixedNowOpt -> IO EvalConfig
makeEvalConfig (FixedNowOpt mClock) = do
  envFixed <- readFixedNowEnv
  resolveEvalConfig (mClock <|> envFixed) makeTracePolicyForEval

-- | The `EvalConfig` for `l4 run FILE`. Same clock handling as 'makeEvalConfig';
-- the trace policy follows the @--trace@ mode, see 'makeTracePolicyForRun', and
-- it holds for @FILE@ alone: a module that @FILE@ imports is evaluated with no
-- trace, because @l4 run@ prints the results of @FILE@ and of no other module.
-- @l4 run@ prints each trace under @Trace:@, so the directives' diagnostics
-- leave it out ('traceInDiagnostic'), and it is printed once.
--
-- @RunConfigSpec@ in @l4-cli-test@ runs the rules under this config: neither
-- field changes what the tests of the binary can see of an imported module.
makeRunEvalConfig :: TraceTextMode -> FixedNowOpt -> FilePath -> IO EvalConfig
makeRunEvalConfig traceMode (FixedNowOpt mClock) file = do
  envFixed <- readFixedNowEnv
  cfg <- resolveEvalConfig (mClock <|> envFixed) (makeTracePolicyForRun traceMode)
  -- The entry module is named the way 'oneshotL4ActionWithDiags' names it to
  -- the rules: 'normalizeFilePath' of the path as given.
  pure cfg
    { traceOnlyIn = Just (normalizedFilePathToUri (normalizeFilePath file))
    , traceInDiagnostic = False
    }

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
-- The policy is for the entry module alone ('makeRunEvalConfig' sets
-- 'traceOnlyIn'). @l4 run@ prints only the entry module's results, so an
-- @#EVALTRACE@ inside an IMPORTed module is evaluated, as an @#EVAL@ is, and
-- collects no trace. Before that, 'LSP.L4.Rules' evaluated every module in the
-- import closure under the one policy, and the trace was collected and then
-- discarded. (Measured 2026-12-03 on nye for the review of legalese/l4-ide#850,
-- on a 100000-step @#EVALTRACE@ in an imported module: 1.7 s and 1.0 GB with
-- the trace collected, 0.25 s and 0.2 GB with it not.)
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

-- | @--max-memory@, for the commands that check rules or run them.
limitsOption :: Options.Parser Limits
limitsOption = limitsFor <$> option (eitherReader readMegabytes)
  ( long "max-memory"
 <> metavar "MB"
 <> Options.value usualMemory
 <> Options.showDefault
 <> help ("Stop at about this much memory, in megabytes, for obligations in force at once, "
       <> "a rule that calls itself, and a list of missing branches")
  )
 where
  readMegabytes s = case reads s of
    [(n, "")] | n > 0 && n <= toInteger mostMemory -> Right (fromInteger n)
    _ -> Left ("--max-memory must be a whole number of megabytes from 1 to " <> show mostMemory <> ", not " <> s)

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
-- kept, where it falls in the log ('latestDiagnostics'); it is printed as it
-- was.
makeCliRecorder :: IO (IO [Text], Recorder (WithPriority Oneshot.Log))
makeCliRecorder = do
  (getLog, refRecorder) <- makeKeyedRefRecorder diagnosticsOf pretty
  let keep wp = wp.priority /= Debug
  pure (latestDiagnostics <$> getLog, cfilter keep refRecorder)
 where
  diagnosticsOf :: Oneshot.Log -> Maybe NormalizedUri
  diagnosticsOf = \case
    Oneshot.ShakeLog (Shake.LogDiagsDiffButNoLspEnv uri _) -> Just uri
    -- the rules log the store's messages through their own recorder
    Oneshot.RulesLog (Rules.ShakeLog (Shake.LogDiagsDiffButNoLspEnv uri _)) -> Just uri
    _ -> Nothing

-- | A log with each list of a file's diagnostics dropped that a later list of
-- the same file's replaces; every other message is kept, in order.
latestDiagnostics :: [(Maybe NormalizedUri, Text)] -> [Text]
latestDiagnostics = snd . foldr step (Set.empty, [])
 where
  step (Nothing, t) (seen, kept) = (seen, t : kept)
  step (Just uri, t) (seen, kept)
    | uri `Set.member` seen = (seen, kept)
    | otherwise = (Set.insert uri seen, t : kept)

-- 'hasBlockingError' (re-exported) is the rule for whether a diagnostics set
-- should make a CLI command exit non-zero. It lives in jl4-lsp so that the
-- editor's Deploy buttons refuse exactly what @l4 check@ and @l4 deploy@ do.
-- It leaves out the evaluator's diagnostics (source @\"eval\"@): a failed
-- @#ASSERT@ is one, at Error severity. A directive that CRASHES fails the run
-- (ruled by Meng 2026-08-01), and so does an @#ASSERT@ that evaluates to false
-- (ruled 2026-09-29), but @l4 run@ decides both from the directive results
-- ('L4.Cli.Run.evalDirectiveFailsRun'), not from here.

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

renderEvalOutput :: TraceTextMode -> Int -> EvalDirectiveResult -> Text
renderEvalOutput traceMode idx MkEvalDirectiveResult{range = mRange, result, trace = mTrace} =
  Text.intercalate "\n\n" $ catMaybes
    [ Just headerLine
    , Just ("Result:\n" <> indentBlockText (renderEvalValue result))
    , traceSection
    ]
  where
    headerLine =
      let idxText = Text.pack (show idx)
          rangeText = maybe "" (\rng -> " @ " <> prettySrcRange rng) mRange
      in "Evaluation[" <> idxText <> "]" <> rangeText
    traceSection = case traceMode of
      TraceTextNone -> Nothing
      TraceTextFull ->
        let traceBody = maybe "(no trace captured; add #EVALTRACE to the directive)" prettyLayout mTrace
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
