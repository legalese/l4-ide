{-# LANGUAGE BangPatterns #-}

-- | @l4 batch FILE --inputs data.{json,yaml,csv} [--entrypoint fn]@
--
-- Evaluates a single @\@export@ function against many input rows.
--
-- By default the results stream out one NDJSON object per line as each row
-- completes ('FmtNdjson'), so large CSV batches can be piped through @jq@
-- without running the evaluator dry on memory. @--format@ additionally
-- offers a single pretty JSON array ('FmtJson'), a flattened CSV table
-- ('FmtCsv'), or a YAML document ('FmtYaml'). @--output FILE@ redirects the
-- results to a file.
--
-- Each result row is an envelope
-- @{ input, output, status, presumed, diagnostics }@ (validate-only mode emits
-- @{ input, status, errors }@ instead). @presumed@ lists the defaults the row's
-- answer rests on: the inputs whose @TYPICALLY@ default the row left out, that
-- took their default (or, for a MAYBE input with none, NOTHING), and that the
-- evaluation actually read (T6 of @specs\/todo\/TYPICALLY-ONE-BEHAVIOUR-SPEC.md@),
-- and also a default the rules themselves took, written @WITH rule: input@
-- (and @JSONDECODE T: path@, for a decode the rules made), so a reader that
-- takes entries to be input names filters on the prefix.
--
-- An input the row leaves out takes its default while presumption is on
-- (@--presumption soft@, the default); with @--presumption hard@ it is a
-- missing input, and the row is an error naming it (T4). @null@ never takes a
-- default (T3). In CSV input an empty cell is a left-out input, not @null@
-- (T3c).
--
-- Error handling follows the spec: batch processing stops at the first
-- failing row by default; pass @--continue-on-error@ to process every row
-- and aggregate failures. A row that goes over the opt-in time or memory
-- limit stops the batch even then (smucclaw/l4-ide#1075, ruling L2: such a
-- hit stops the run). Either way the process exits non-zero if any row
-- failed.
module L4.Cli.Batch
  ( BatchOptions(..)
  , OutputFormat(..)
  , Presumption(..)
  , batchOptionsParser
  , batchCmd
  , quoteIdent
  ) where

import Base.Text (Text)
import qualified Base.Text as Text
import qualified Data.Text.IO as TIO
import qualified Data.Text.Lazy as Text.Lazy
import qualified Data.Text.Lazy.Encoding as Text.Lazy.Encoding
import qualified Data.Aeson as Aeson
import qualified Data.Aeson.Key as Key
import qualified Data.Aeson.KeyMap as KeyMap
import qualified Data.ByteString as BS
import qualified Data.ByteString.Lazy as BSL
import qualified Data.ByteString.Lazy.Char8 as BSL8
import qualified Data.Attoparsec.ByteString as A
import qualified Data.Attoparsec.ByteString.Lazy as AL
import qualified Data.Csv as Csv
import qualified Data.Csv.Parser as CsvParser
import qualified Data.HashMap.Strict as HashMap
import qualified Data.List as List
import qualified Data.Map.Strict as Map
import qualified Data.Set as Set
import qualified Data.Vector as Vector
import qualified Data.Yaml as Yaml
import Control.Exception (IOException, try)
import Control.Monad (void, when)
import Data.IORef (IORef, atomicModifyIORef', modifyIORef', newIORef, readIORef)
import Data.Maybe (fromMaybe, isJust)
import Data.Word (Word8)
import Data.Char (isAlpha, isAlphaNum)
import Data.Text.Encoding (decodeUtf8, decodeUtf8With, encodeUtf8)
import Data.Text.Encoding.Error (lenientDecode)
import Options.Applicative
import System.Exit (exitFailure, exitSuccess)
import System.IO
  ( Handle
  , IOMode(WriteMode)
  , hFlush
  , stderr
  , stdin
  , stdout
  , withFile
  )

import qualified LSP.Core.Shake as Shake
import qualified LSP.L4.Rules as Rules
import Language.LSP.Protocol.Types (normalizedFilePathToUri, toNormalizedFilePath)
import LSP.Core.Types.Location (normalizeFilePath)

import L4.Export
  ( AssumeRewrite(..)
  , ExportedFunction(..)
  , ExportedParam(..)
  , extractAssumeParamResolveds
  , getDefaultFunction
  , getExportedFunctions
  , honouredDefault
  , isRequiredInput
  , prettyExportError
  , refusalsOf
  , rewriteModuleAssumes
  )
import L4.Discharge (Binder (..), readSets, sectionBinders)
import L4.DirectiveFilter (filterEveryDirective, filterIdeDirectives)
import L4.Parser.SrcSpan (prettySrcRangeM)
import L4.EvaluateLazy.Exceptions (EvalException (..), UserEvalException (..), stopsTheRun)
import L4.EvaluateLazy
  ( EvalConfig(..)
  , EvalDirectiveResult(..)
  , requestPresumed
  , renderPresumedPath
  , moduleDeclares
  , EvalDirectiveValue(..)
  , AssertionOutcome(..)
  , ReductionOutcome(..)
  , evalDirectiveResultToJsonWithFields
  , failedIfCut
  , prettyEvalException
  , prettyRefusal
  , prettyUndetermined
  )
import L4.EvaluateLazy.Machine (jsonForMessage)
import L4.IgnoredAnnotation (ignoredAnnotations, renderIgnoredAnnotation)
import L4.Lexer (execLexer, showStringLit)
import L4.Presumption (NullDefault (..), UnknownName (..), nearbyName, nearestName, nullRefusalText, requestRecordName, unknownNamesText, unrecognisedMessage)
import L4.Print (extractConstructorFieldNames, prettyLayout, restoreMixfixPatterns)
import L4.Syntax
  ( AppForm(..), Assume(..), ConDecl(..), Declare(..), Decide(..), Expr, GivenSig(..), Module(..), Resolved
  , Type'(..), TypeDecl(..), TypedName(..), TypeSig(..), Unique, getActual, getUnique, rawName
  , rawNameToText, unqualifiedRawNameToText
  )
import L4.TypeCheck.Environment (eitherUnique, listUnique, maybeUnique)

import L4.Cli.Common

----------------------------------------------------------------------------
-- Ignored annotations
----------------------------------------------------------------------------

-- | Say, on stderr, which annotation lines of a file this version of L4
-- ignores (an unknown name, or a known one without the form it needs), one
-- line each: @file:line:column: message@.
--
-- The lexer lets such a line through as trivia, and the checker's warnings
-- reach the user only through the commands that print them (@l4 check@,
-- @l4 run@). This command prints none, so without this a misspelt @\@export@
-- is a function it never finds, with nothing to say why. A file the lexer
-- refuses says so itself, in the checker's own report: nothing to add for it.
warnIgnoredAnnotations :: FilePath -> IO ()
warnIgnoredAnnotations path = do
  src <- decodeUtf8With lenientDecode <$> BS.readFile path
  case execLexer (normalizedFilePathToUri (toNormalizedFilePath path)) src of
    Left _ -> pure ()
    Right toks ->
      putDiagnostics
        [ Text.pack path <> ":" <> renderIgnoredAnnotation a
        | a <- ignoredAnnotations toks
        ]

----------------------------------------------------------------------------
-- Options
----------------------------------------------------------------------------

-- | How to serialise the batch result rows.
data OutputFormat
  = FmtNdjson  -- ^ One JSON object per line (default; streams).
  | FmtJson    -- ^ A single JSON array of the row envelopes.
  | FmtCsv     -- ^ A flattened CSV table (input_* columns + output/status).
  | FmtYaml    -- ^ A YAML sequence of the row envelopes.
  deriving (Eq, Show)

-- | T4's presumption switch, under the names Meng's original Default design
-- gave its two modes (T3c): soft uses @TYPICALLY@ defaults, hard does not.
data Presumption
  = PresumeSoft  -- ^ an input the row leaves out takes its default (the default)
  | PresumeHard  -- ^ an input the row leaves out is missing, default or no
  deriving (Eq, Show)

presumptionReader :: ReadM Presumption
presumptionReader = eitherReader \input ->
  case Text.toLower (Text.pack input) of
    "soft" -> Right PresumeSoft
    "hard" -> Right PresumeHard
    other  -> Left $ "Invalid presumption: " <> Text.unpack other <> " (expected soft|hard)"

data BatchOptions = BatchOptions
  { batchFile           :: FilePath
  , batchInputs         :: FilePath      -- path or "-" for stdin
  , batchInputFormat    :: Maybe Text    -- inferred from extension if omitted
  , batchEntrypoint     :: Maybe Text
  , batchOutputFormat   :: OutputFormat
  , batchOutput         :: Maybe FilePath -- Nothing = stdout
  , batchContinueOnErr  :: Bool
  , batchValidateOnly   :: Bool
  , batchFixedNow       :: FixedNowOpt
  , batchPresumption    :: Presumption
  , batchLimits         :: EvalLimits
  , batchMemory         :: Int -- ^ @--max-memory@
  }

outputFormatReader :: ReadM OutputFormat
outputFormatReader = eitherReader \input ->
  case Text.toLower (Text.pack input) of
    "ndjson"   -> Right FmtNdjson
    "jsonl"    -> Right FmtNdjson
    "json"     -> Right FmtJson
    "csv"      -> Right FmtCsv
    "yaml"     -> Right FmtYaml
    "yml"      -> Right FmtYaml
    other      -> Left $ "Invalid output format: " <> Text.unpack other
                       <> " (expected ndjson|json|csv|yaml)"

batchOptionsParser :: Parser BatchOptions
batchOptionsParser = BatchOptions
  <$> strArgument (metavar "FILE" <> help "Path to the .l4 file containing the @export function")
  <*> strOption
        ( long "inputs"
        <> short 'i'
        <> metavar "PATH"
        <> help "Input rows file (.json/.yaml/.csv); '-' reads from stdin (requires --input-format)"
        )
  <*> optional (strOption
        ( long "input-format"
        <> metavar "FORMAT"
        <> help "Override input format (json|yaml|csv); inferred from extension by default"
        ))
  <*> optional (strOption
        ( long "entrypoint"
        <> short 'e'
        <> metavar "FUNCTION"
        <> help "Name of the @export function to call (defaults to @export default or the first one)"
        ))
  <*> option outputFormatReader
        ( long "format"
        <> long "output-format"
        <> short 'f'
        <> metavar "FORMAT"
        <> value FmtNdjson
        <> showDefaultWith (const "ndjson")
        <> help "Output format: ndjson (default, streams) | json | csv | yaml"
        )
  <*> optional (strOption
        ( long "output"
        <> short 'o'
        <> metavar "FILE"
        <> help "Write results to FILE instead of stdout"
        ))
  <*> switch
        ( long "continue-on-error"
        <> short 'c'
        <> help "Process every row and aggregate failures (default: stop at the first failing row); a row over --eval-timeout or --max-eval-memory-mb stops the batch even so"
        )
  <*> switch
        ( long "validate-only"
        <> help "Validate each row against the @export parameter schema and decode it as a real run would, without evaluating the rule"
        )
  <*> fixedNowParser
  <*> option presumptionReader
        ( long "presumption"
        <> metavar "MODE"
        <> value PresumeSoft
        <> showDefaultWith (const "soft")
        <> help "soft (default): a MAYBE input a row leaves out is NOTHING, and a name that matches no input is warned of; hard: an input a row leaves out is missing, a name that matches no input is refused, and the row is an error naming each"
        )
  <*> evalLimitsParser
  <*> maxMemoryOption

----------------------------------------------------------------------------
-- Entry point
----------------------------------------------------------------------------

batchCmd :: BatchOptions -> IO ()
batchCmd opts = do
  evalConfig0 <- withMaxMemory opts.batchMemory (isJust opts.batchLimits.limitOpen)
    <$> (withEvalLimits opts.batchLimits . (\ c -> c { readWholeAnswer = True }) =<< makeEvalConfig opts.batchFixedNow)
  -- T4: one switch for the whole evaluation. The JSON decoder reads it for
  -- every input and record field it fills; discharge reads it for a section
  -- binder (which batch supplies through the decoder anyway, see below).
  -- The wrapper decodes each row into 'requestRecordName'; that decode is the
  -- request's, the one the switch reaches (T4b).
  let evalConfig = evalConfig0
        { presumeDefaults = opts.batchPresumption == PresumeSoft
        , requestRecord   = Just requestRecordName
        }

  -- Step 1: read & parse the input rows.
  let inferredFormat = case opts.batchInputs of
        "-"  -> Nothing
        path | ".json" `List.isSuffixOf` path -> Just "json"
             | ".yaml" `List.isSuffixOf` path -> Just "yaml"
             | ".yml"  `List.isSuffixOf` path -> Just "yaml"
             | ".csv"  `List.isSuffixOf` path -> Just "csv"
             | otherwise -> Nothing
      format = opts.batchInputFormat <|> inferredFormat
  fmt <- case format of
    Just f  -> pure f
    Nothing -> do
      TIO.putStrLn "Error: --input-format is required when the extension can't be inferred (e.g. reading from stdin)"
      exitFailure
  rowsBytes <- if opts.batchInputs == "-"
    then BSL.hGetContents stdin
    else BSL.readFile opts.batchInputs
  inputs <- case parseBatchInput fmt rowsBytes of
    Right rs -> pure rs
    Left err -> do
      TIO.putStrLn $ "Error: failed to parse inputs: " <> Text.pack err
      exitFailure

  -- An annotation line this version ignores is trivia to the lexer, and this
  -- command prints no checker warnings: say so, or a misspelt @export is a
  -- function it never finds.
  warnIgnoredAnnotations opts.batchFile

  -- Step 2: typecheck the source file, find the target @export function.
  -- The author's file is checked with no request set: the errors that say
  -- TYPICALLY and WITHAL have been removed are dropped only for a program that
  -- carries a request, which is the wrapper's text (LSP.L4.Rules, the
  -- type-check rule), and the author's own file must report them.
  (initErrs, mTc) <- runOneshot (evalConfig { requestRecord = Nothing }) opts.batchFile \nfp -> do
    let uri = normalizedFilePathToUri nfp
    _ <- Shake.addVirtualFileFromFS nfp
    -- A file whose imports did not all check is refused as one that does not
    -- type-check is: nothing in it is evaluated (smucclaw/l4-ide#1025).
    tc <- Rules.useCheckedTypeCheck uri
    exportErrs <- Shake.use Rules.ExportCheck uri
    pure ((,) <$> tc <*> exportErrs)
  (tcRes, exportErrs) <- case mTc of
    Just (tc, errs) | tc.success -> pure (tc, errs)
    _ -> do
      putDiagnostics initErrs
      TIO.putStrLn "Error: type checking failed"
      exitFailure
  exportFn <- case findExportFunction opts.batchEntrypoint tcRes.module' of
    Right ef -> pure ef
    Left err -> do
      TIO.putStrLn $ "Error: " <> err
      exitFailure
  -- A rule the export check refuses is not deployed, so batch does not run it
  -- either: it runs what the service would.
  case concatMap prettyExportError (refusalsOf exportErrs exportFn) of
    [] -> pure ()
    says -> do
      mapM_ (TIO.putStrLn . ("Error: " <>)) says
      exitFailure
  -- 'getExportedFunctions' lists the GIVEN parameters first and then the
  -- ASSUMEs the export reads (directly or through any helper it reaches).
  -- Only the GIVENs are call arguments. What the wrapper does with the rest
  -- depends on how each was declared:
  --
  -- * a written @ASSUME@ is bound by redefining it over the decoded row in the
  --   wrapper (see 'generateBatchWrapper'), and dropped from the printed module
  --   so that the wrapper's definition takes its place. Redefining at the
  --   ASSUME's own name is what lets a helper see the value: a LET around the
  --   call would only be visible to the call expression, not to the closures
  --   the module's definitions captured.
  -- * a section @GIVEN@ stays in the module and the call supplies it by name,
  --   with @WITH@, as @#EVAL@ and the service's wrapper do. Redefining it as a
  --   value would turn every rule that reads it into a plain value, and an
  --   inner @WITH@ that overrides it for one call would have nothing to
  --   override (smucclaw/l4-ide#1000). The call names only the section GIVENs
  --   the export still reads once an inner @WITH@ has taken its share
  --   ('L4.Discharge.readSets'): a @WITH@ for one it does not read is refused.
  let MkDecide _ (MkTypeSig _ (MkGivenSig _ givenNames) _) (MkAppForm _ exportRef _ _) _ = exportFn.exportDecide
      (givenParams, assumeParams) =
        List.splitAt (length givenNames) (extractParamsFromExport exportFn)
      binders        = sectionBinders tcRes.module'
      readAssumeRefs = extractAssumeParamResolveds tcRes.module' exportFn.exportDecide
      nameOf r       = rawNameToText (rawName (getActual r))
      readWritten    = Set.fromList
        [ getUnique r | (r, _) <- readAssumeRefs, not (getUnique r `Map.member` binders) ]
      -- the section GIVENs the call supplies, in the schema's order
      callSupplies   = Set.fromList
        [ nameOf b.resolved | b <- Map.findWithDefault [] (getUnique exportRef) (readSets tcRes.module' binders) ]
      reads' = ReadInputs
        { allReads         = assumeParams
        , writtenAssumes   = Set.fromList [ nameOf r | (r, _) <- readAssumeRefs, getUnique r `Set.member` readWritten ]
        , suppliedBinders  = [ n | (n, _) <- assumeParams, n `Set.member` callSupplies ]
        }
      unbindRead (MkAssume _ _ (MkAppForm _ r _ _) _ _)
        | getUnique r `Set.member` readWritten = DropAssume
        | otherwise                            = KeepAssume
      -- restoreMixfixPatterns BEFORE filtering and printing: the printer can
      -- otherwise emit only a mixfix name's head keyword, and a module with two
      -- operators sharing one comes back resolving to the wrong operator
      -- (smucclaw/l4-ide#967). `l4 batch` re-runs what it prints, so this is a
      -- correctness path and not a cosmetic one.
      filteredModule = rewriteModuleAssumes unbindRead (filterIdeDirectives (restoreMixfixPatterns tcRes.mixfixRegistry tcRes.module'))
      filteredSource = prettyLayout filteredModule
      -- The source the decoding check of --validate-only evaluates: the same
      -- file with no directive left in it, @#TRACE@ and @#CONTRACT@ included,
      -- which the run keeps and evaluates once for each row. Validating a row
      -- evaluates nothing of the file's own (it may fetch, post or fail).
      decodeSource   = prettyLayout (rewriteModuleAssumes unbindRead (filterEveryDirective (restoreMixfixPatterns tcRes.mixfixRegistry tcRes.module')))
      schema         = exportFn.exportParams
      -- Every input the export reads is a field of the wrapper's InputArgs
      -- record, so a default the row may take is that field's TYPICALLY, and
      -- the JSON decoder fills it (W3; T1b). That is one fill site for rule
      -- GIVENs, section GIVENs and record fields alike, it survives the
      -- re-print (the wrapper is source text), and the decoder reports each
      -- default it filled when the evaluation forces it.
      defaults       = Map.fromList
        [ (p.paramName, d) | p <- schema, Just d <- [honouredDefault p] ]

  -- Step 3: process each row into an envelope, honoring stop-on-error, and
  -- write the results in the requested format.
      declares       = concatMap (moduleDeclares . (.module')) (tcRes : allDependencies tcRes)
      -- every record and choice type an input may hold, this module's and its
      -- imports', for --validate-only's check of an unknown key (review M1)
      -- and of a name that is no constructor of a choice type (#1086)
      shapes         = typeShapes declares
      -- what each input declares, for reading a case against it (the synonyms
      -- are this module's and its imports', as the records are)
      synonyms       = typeSynonyms declares
      declared       = declaredInputs synonyms schema

  -- The names a row sent that match no input and that the run ignored, for
  -- the one warning each at the end of the run (legalese/l4-ide#1390).
  ignored <- newIORef Map.empty
  decodeCache <- newIORef Map.empty
  let decodeCheck = MkDecodeCheck { dcSource = decodeSource, dcCache = decodeCache }
      -- --validate-only decodes the rows that pass the schema check a chunk at a
      -- time, in one program for the chunk, so that the file is typechecked once
      -- for many rows and not once for each
      prefetch rows
        | opts.batchValidateOnly = prefetchDecodes opts evalConfig decodeCheck exportFn.exportName givenParams reads' defaults schema shapes synonyms declared rows
        | otherwise = pure ()
      processed = processRow opts evalConfig filteredSource decodeCheck exportFn givenParams reads' defaults schema shapes synonyms declared
      process idx row = noteIgnoredNames ignored opts.batchPresumption schema declared idx row >> processed idx row
      report = reportIgnoredNames (rootNoun (formatSource fmt)) (map (.paramName) schema) ignored
  withOutputHandle opts.batchOutput \h ->
    case opts.batchOutputFormat of
      -- NDJSON streams line-by-line so huge batches stay memory-flat: we emit
      -- each envelope, let it become garbage, and never build the row list.
      FmtNdjson -> do
        outcome <- streamRows (stoppedAt evalConfig) opts.batchContinueOnErr prefetch inputs process
          (\env -> BSL8.hPutStrLn h (Aeson.encode env) >> hFlush h)
        finish h report outcome
      -- The buffered formats must see every row before they can render, so
      -- here (and only here) we retain the whole list of envelopes.
      _ -> do
        (envs, outcome) <- bufferRows (stoppedAt evalConfig) opts.batchContinueOnErr prefetch inputs process
        writeBuffered h opts.batchOutputFormat envs
        finish h report outcome
  where
    -- A batch exits 1 if any row failed, and also if any row was
    -- undetermined, once every row has run: an undetermined row never stops
    -- the batch, but the batch has not answered every case
    -- (UNKNOWN-EVALUATION-SPEC §4.7.4, U7b, build step 3). What it ignored is
    -- said on stderr after the rows are written, on every way it ends: the
    -- output is flushed first, so that where both go to one place the warning
    -- follows the rows. A reader of stdout that has already gone away makes
    -- that flush fail, and that must neither lose the warning nor turn the exit
    -- code of a failed batch into a success, so the failure is ignored here (the
    -- shutdown flush fails the same way, and GHC ignores that one).
    finish h report outcome = void (try (hFlush h) :: IO (Either IOException ())) >> report >> case outcome of
      RowFine         -> exitSuccess
      RowUndetermined -> exitFailure
      RowFailed       -> exitFailure
      RowStopped      -> exitFailure

-- | Open the requested output sink (a file, or stdout) and run an action
-- against its handle.
withOutputHandle :: Maybe FilePath -> (Handle -> IO a) -> IO a
withOutputHandle Nothing     act = act stdout
withOutputHandle (Just path) act = withFile path WriteMode \h -> do
  r <- act h
  hFlush h
  pure r

----------------------------------------------------------------------------
-- Row processing
----------------------------------------------------------------------------

-- | Fold over the input rows for the streaming (NDJSON) path. Each envelope
-- is handed to @emit@ as soon as it is produced and then dropped, so the fold
-- carries only a strict 'Bool' (any-row-failed) accumulator — never the list
-- of envelopes. This is what keeps NDJSON output memory-flat for huge batches.
-- Stops at the first failing row unless @continueOnErr@ is set, and at a row
-- that stopped the run whether or not it is ('RowStopped').
streamRows
  :: (Int -> IO ())
  -> Bool
  -> ([(Int, row)] -> IO ())                 -- ^ called with each chunk of rows before the first of it is processed
  -> [row]
  -> (Int -> row -> IO (Aeson.Value, RowOutcome))
  -> (Aeson.Value -> IO ())
  -> IO RowOutcome
streamRows stoppedAfter continueOnErr prefetch inputs process emit = go (zip [1 :: Int ..] inputs) RowFine
  where
    go [] !worst = pure worst
    go ((idx, input) : rest) !worst = do
      when ((idx - 1) `mod` chunkRows == 0) (prefetch (take chunkRows ((idx, input) : rest)))
      (env, outcome) <- process idx input
      emit env
      let !worst' = max worst outcome
      if outcome == RowStopped
        then stoppedAfter idx >> pure RowStopped   -- a time or memory limit
      else if outcome == RowFailed && not continueOnErr
        then pure RowFailed              -- stop-on-error (the default)
        else go rest worst'

-- | How many rows 'streamRows' and 'bufferRows' hand to their prefetch at once.
chunkRows :: Int
chunkRows = 64

-- | What a row came to, for the batch's exit code, worst last. Only a failed
-- row trips stop-on-error; an undetermined one does not (U7b). A row that
-- went over the opt-in time or memory limit stops the batch even under
-- @--continue-on-error@ (smucclaw/l4-ide#1075, ruling L2: such a hit stops
-- the run).
data RowOutcome = RowFine | RowUndetermined | RowFailed | RowStopped
  deriving stock (Eq, Ord, Show)

-- | Fold over the input rows for the buffered formats (json/yaml/csv), which
-- genuinely need every row in hand before they can render. Returns the
-- collected envelopes (in input order) and whether any row failed. Stops at
-- the first failing row unless @continueOnErr@ is set, and at a row that
-- stopped the run whether or not it is ('RowStopped').
bufferRows
  :: (Int -> IO ())
  -> Bool
  -> ([(Int, row)] -> IO ())                 -- ^ called with each chunk of rows before the first of it is processed
  -> [row]
  -> (Int -> row -> IO (Aeson.Value, RowOutcome))
  -> IO ([Aeson.Value], RowOutcome)
bufferRows stoppedAfter continueOnErr prefetch inputs process = go (zip [1 :: Int ..] inputs) [] RowFine
  where
    go [] acc worst = pure (reverse acc, worst)
    go ((idx, input) : rest) acc worst = do
      when ((idx - 1) `mod` chunkRows == 0) (prefetch (take chunkRows ((idx, input) : rest)))
      (env, outcome) <- process idx input
      let acc'   = env : acc
          worst' = max worst outcome
      if outcome == RowStopped
        then stoppedAfter idx >> pure (reverse acc', RowStopped)
      else if outcome == RowFailed && not continueOnErr
        then pure (reverse acc', RowFailed)  -- stop-on-error (the default)
        else go rest acc' worst'

-- | Say on stderr that a time or memory limit stopped the batch, at which
-- row, and where the run stopped: the envelopes carry the row's own message,
-- but not that the rows after it were never read. The place matters because
-- the directive that went over need not be the row's: an imported file's own
-- #EVAL is evaluated with every row, and stops the batch at the first.
stoppedAt :: EvalConfig -> Int -> IO ()
stoppedAt cfg idx = do
  stopped <- maybe (pure Nothing) readIORef cfg.runStop
  TIO.hPutStrLn stderr
    ("l4 batch: stopped at row " <> Text.pack (show idx) <> case stopped of
       Just (_, at) -> ": the run stopped at " <> prettySrcRangeM at
                         <> ", which went over the time or memory limit; no row after it was evaluated"
       Nothing      -> ", which went over the time or memory limit; no row after it was evaluated")

-- | Process a single input row into a result envelope, returning the
-- envelope and whether the row failed.
processRow
  :: BatchOptions
  -> EvalConfig
  -> Text                                    -- ^ filtered source
  -> DecodeCheck                             -- ^ what --validate-only decodes a row with
  -> ExportedFunction
  -> [(Text, Maybe (Type' Resolved))]        -- ^ GIVEN params (call arguments)
  -> ReadInputs                              -- ^ the ASSUMEs and section GIVENs the export reads
  -> Map.Map Text (Expr Resolved)            -- ^ the defaults a row may take, by input
  -> [ExportedParam]                         -- ^ full schema for validation
  -> TypeShapes                              -- ^ the records and choice types an input may hold, for validation
  -> Map.Map Unique (Type' Resolved)         -- ^ the type synonyms, for validation
  -> DeclaredInputs                          -- ^ what each input declares, for reading a case
  -> Int
  -> BatchRow
  -> IO (Aeson.Value, RowOutcome)
processRow opts _ _ _ _ _ _ _ _ _ _ _ _ (RefusedRow input reason)
  -- refused while reading the file: an error in either mode
  | opts.batchValidateOnly = pure
      ( Aeson.object
          [ Key.fromString "input"  Aeson..= input
          , Key.fromString "status" Aeson..= ("invalid" :: Text)
          , Key.fromString "errors" Aeson..= [reason]
          ]
      , RowFailed )
  | otherwise = pure
      ( Aeson.object
          [ Key.fromString "input"       Aeson..= input
          , Key.fromString "output"      Aeson..= Aeson.Null
          , Key.fromString "status"      Aeson..= ("error" :: Text)
          , Key.fromString "presumed"    Aeson..= ([] :: [Text])
          , Key.fromString "diagnostics" Aeson..= [reason]
          ]
      , RowFailed )
processRow opts evalConfig filteredSource decodeCheck exportFn givenParams reads' defaults schema shapes synonyms declared idx (BatchRow source cells)
  | opts.batchValidateOnly = do
      -- The schema check says what it can tell from the export's parameters and
      -- is lenient on what it cannot judge (a record's fields, a choice type's
      -- constructors, a list's cells). A row it passes is then decoded by the
      -- decoder the real run uses, which is the only judge of those, so a row is
      -- "valid" only when the real run would get past its inputs
      -- (legalese/l4-ide#1485, old smucclaw/l4-ide#1009).
      let schemaErrs = validateRow (rootNoun source) opts.batchPresumption synonyms schema shapes input
      errs <- if null schemaErrs
        then do
          -- decoded ahead with the rest of its chunk ('prefetchDecodes'), or
          -- on its own when it was not
          ahead <- atomicModifyIORef' decodeCheck.dcCache (\m -> (Map.delete idx m, Map.lookup idx m))
          case ahead of
            Just refusals -> pure refusals
            Nothing -> concat <$> decodeRefusals evalConfig decodeCheck.dcSource exportFn.exportName givenParams reads' defaults opts.batchFile idx [input]
        else pure schemaErrs
      let ok  = null errs
          env = Aeson.object
            [ Key.fromString "input"  Aeson..= input
            , Key.fromString "status" Aeson..= (if ok then "valid" else "invalid" :: Text)
            , Key.fromString "errors" Aeson..= errs
            ]
      pure (env, if ok then RowFine else RowFailed)
  -- With presumption hard, a name that matches no input refuses the case
  -- before it is evaluated. It says the name and then the inputs the case
  -- leaves out, so that a misspelt input is named with the input left out in
  -- its place, and nothing else of what --validate-only says: its type checks
  -- disagree with the run in places (a @{}@ for a @MAYBE@), and a refusal
  -- must not tell the caller to mend what is not wrong (legalese/l4-ide#1390;
  -- assumed, not ruled, 2026-12-26: decided by Claude, pending Meng's review).
  -- With presumption soft, the case is answered as it always was and the run
  -- says what it ignored at its end ('noteIgnoredNames').
  | opts.batchPresumption == PresumeHard
  , unknown@(_ : _) <- unknownInputNames schema input = pure
      ( Aeson.object
          [ Key.fromString "input"       Aeson..= input
          , Key.fromString "output"      Aeson..= Aeson.Null
          , Key.fromString "status"      Aeson..= ("error" :: Text)
          , Key.fromString "presumed"    Aeson..= ([] :: [Text])
          , Key.fromString "diagnostics" Aeson..=
              ( unknownRootText (rootNoun source) UnknownRefusedHard schema unknown
                  : concat [ missingField opts.batchPresumption synonyms p
                           | p <- schema, absentFrom input p ] )
          ]
      , RowFailed )
  -- An input typed EITHER, sent in another form than {"LEFT": [v]} or
  -- {"RIGHT": [v]}, is refused here, naming the input; the wrapper's
  -- JSONDECODE would refuse it too, but without the input's name.
  | errs@(_ : _) <- eitherFieldErrors opts.batchPresumption synonyms schema input = pure
      ( Aeson.object
          [ Key.fromString "input"       Aeson..= input
          , Key.fromString "output"      Aeson..= Aeson.Null
          , Key.fromString "status"      Aeson..= ("error" :: Text)
          , Key.fromString "presumed"    Aeson..= ([] :: [Text])
          , Key.fromString "diagnostics" Aeson..= errs
          ]
      , RowFailed )
  | otherwise = do
      let wrapperCode     = generateBatchWrapper exportFn.exportName givenParams reads' defaults input
          combinedProgram = filteredSource <> wrapperCode
          virtualPath     = opts.batchFile ++ ".batch" ++ show idx ++ ".l4"
          -- A function with inputs is asked for as JUST (f args). That JUST
          -- is the wrapper's, so the answer inside it is read as deep as
          -- `l4 run` reads an #EVAL of the call.
          -- (The wrapper asks for JUST (f args) exactly when it has inputs,
          -- given or assumed: see 'generateBatchWrapper'.)
          rowConfig = rowEvalConfig evalConfig givenParams reads'
      (evalErrs, mEval) <- runOneshot rowConfig virtualPath \nfp -> do
        let uri = normalizedFilePathToUri nfp
        _ <- Shake.addVirtualFile (toNormalizedFilePath virtualPath) combinedProgram
        results <- Shake.use Rules.EvaluateLazy uri
        tc <- Shake.use Rules.SuccessfulTypeCheck uri
        -- an answer cut short at a limit is a failed row, not a row with a
        -- null where the rest of the list should be (smucclaw/l4-ide#1005)
        -- and an answer that holds a fact nobody supplied is a row that waits
        -- for it, not a success (legalese/l4-ide#1605)
        pure ((,) <$> fmap (map (waitsOnUnknown . failedIfCut)) results <*> tc)
      let presumed = case mEval of
            Nothing               -> []
            Just (evalResults, _) -> rowPresumed schema evalResults
          -- A constructor that carries data is written with its fields' names,
          -- {"Injury": {"days off work": 3}}, as the service answers it and as
          -- an input of its type is read, so a result can be sent back
          -- (review of #779, 2026-11-20); it was written positionally,
          -- {"Injury": [3]}.
          encode (evalResults, tc) =
            Aeson.toJSON (map (evalDirectiveResultToJsonWithFields (extractConstructorFieldNames tc.entityInfo)) evalResults)
          (status, outputJson, diags) = case mEval of
            Nothing ->
              -- The wrapper failed to typecheck/parse (e.g. a schema mismatch).
              ("error" :: Text, Aeson.Null, Aeson.toJSON evalErrs)
            Just evaluated@(evalResults, _) ->
              -- The wrapper evaluated; a row still "fails" if evaluation raised
              -- an exception (e.g. JSONDECODE could not coerce a cell to the
              -- declared type). Those surface as `Reduction (ReducedErrored …)`.
              -- A row that reached a REFUSE is neither an answer nor a failure:
              -- it is "refused", its reason sits under the result and in the
              -- diagnostics, and the batch carries on (it is not counted as an
              -- error).
              let excMsgs = concatMap resultExceptionMsgs evalResults
                  undMsgs = concatMap resultUndeterminedMsgs evalResults
                  refMsgs = concatMap resultRefusalMsgs evalResults
              in if not (null excMsgs)
                   then ("error",   encode evaluated, Aeson.toJSON excMsgs)
                   -- An UNDETERMINED row is not a failure either: the row did
                   -- not supply something the rule needs, and the messages
                   -- name it. It never stops the batch, but the batch exits 1
                   -- once every row has run (UNKNOWN-EVALUATION-SPEC §4.7.4,
                   -- U7b, build step 3).
                   else if not (null undMsgs)
                   then ("undetermined", encode evaluated, Aeson.toJSON undMsgs)
                   -- A REFUSED row is a determinate answer, not a failure: the
                   -- model declined to answer this input and said why. It gets
                   -- its own terminal status and, crucially, does NOT stop the
                   -- batch (see the 'status == "error"' test below).
                   else if not (null refMsgs)
                   then ("refused", encode evaluated, Aeson.toJSON refMsgs)
                   else ("success", encode evaluated, Aeson.Array mempty)
          env = Aeson.object
            [ Key.fromString "input"       Aeson..= input
            , Key.fromString "output"      Aeson..= outputJson
            , Key.fromString "status"      Aeson..= status
            , Key.fromString "presumed"    Aeson..= presumed
            , Key.fromString "diagnostics" Aeson..= diags
            ]
      pure (env, case status of
        "error" | any stoppedTheRun (maybe [] fst mEval) -> RowStopped
                | otherwise -> RowFailed
        "undetermined" -> RowUndetermined
        _              -> RowFine)
  where
    -- the case as the export's inputs declare it: what validation, the
    -- wrapper and the echoed @input@ all see
    input = declareInputs declared source cells

-- | The inputs whose default this row's answer rests on (T6): every default
-- the evaluation forced that belongs to the request, as the input's name or,
-- for a field inside an input, the path to it (@config.timeout@). The wrapper
-- decodes the row as the request record ('requestRecordName'), so the
-- request's own events are the ones that decode raised. The filter is the
-- service's too ('requestPresumed').
--
-- Only the row's own directive counts. The module a row runs against is the
-- file's source with the directives 'filterIdeDirectives' drops removed, which
-- keeps @#TRACE@ and @#CONTRACT@, and the wrapper's @#EVAL@ is appended after
-- them: so a file that keeps a directive evaluates it once per row, ahead of the
-- row's own, and a default that directive took (an event's party built without a
-- defaulted field, say) is not one the row's answer rests on. The row's directive
-- is the last result.
rowPresumed :: [ExportedParam] -> [EvalDirectiveResult] -> [Text]
rowPresumed schema results =
  requestPresumed id inputs (concatMap (.presumed) (take 1 (reverse results)))
  where
    inputs = Set.fromList [ x.paramName | x <- schema ]

-- | Did this result go over a limit that stops the run (time or memory)?
stoppedTheRun :: EvalDirectiveResult -> Bool
stoppedTheRun (MkEvalDirectiveResult _ res _ _ _ _ _ _) = case res of
  Reduction (ReducedErrored exc) -> stops exc
  Assertion (Errored exc)        -> stops exc
  _                              -> False
  where
    stops = \ case
      UserEvalException (OverBudget b)     -> stopsTheRun b
      UserEvalException (NotEvaluated _ _) -> True
      _                                    -> False

-- | Pretty-printed exception messages for any @#EVAL@ result that reduced
-- to an evaluation exception. An empty list means the row evaluated cleanly.
resultExceptionMsgs :: EvalDirectiveResult -> [Text]
resultExceptionMsgs (MkEvalDirectiveResult _ res _ _ _ _ _ _) = case res of
  Reduction (ReducedErrored exc) -> prettyEvalException exc
  Assertion (Errored exc)        -> prettyEvalException exc
  -- A refusal is deliberately NOT counted here: it is not an exception, and
  -- counting it would both mark the row an error and stop the batch. Nor is
  -- an undetermined result, for the same reason ('resultUndeterminedMsgs').
  Reduction (ReducedRefused _)      -> []
  Assertion (Refused _)             -> []
  Reduction (ReducedUndetermined _) -> []
  Assertion (Undetermined _)        -> []
  Reduction (Reduced _)             -> []
  Assertion Holds                   -> []
  Assertion Fails                   -> []
  Assertion (FailsBecause _)        -> []

-- | What an undetermined result waits on, as the default report says it, for
-- any directive in the row that could not be decided. An empty list means
-- every directive in the row was decided.
resultUndeterminedMsgs :: EvalDirectiveResult -> [Text]
resultUndeterminedMsgs (MkEvalDirectiveResult _ res _ _ _ _ _ _) = case res of
  Reduction (ReducedUndetermined ns) -> prettyUndetermined ns
  Assertion (Undetermined ns)        -> prettyUndetermined ns
  Reduction (ReducedErrored _)       -> []
  Assertion (Errored _)              -> []
  Reduction (ReducedRefused _)       -> []
  Assertion (Refused _)              -> []
  Reduction (Reduced _)              -> []
  Assertion Holds                    -> []
  Assertion Fails                    -> []
  Assertion (FailsBecause _)         -> []

-- | Refusal reasons for any directive in the row that REFUSED. An empty list
-- means nothing in the row declined to answer.
resultRefusalMsgs :: EvalDirectiveResult -> [Text]
resultRefusalMsgs (MkEvalDirectiveResult _ res _ _ _ _ _ _) = case res of
  Reduction (ReducedRefused r) -> prettyRefusal r
  Assertion (Refused r)        -> prettyRefusal r
  Reduction (ReducedErrored _)       -> []
  Assertion (Errored _)              -> []
  Reduction (ReducedUndetermined _)  -> []
  Assertion (Undetermined _)         -> []
  Reduction (Reduced _)              -> []
  Assertion Holds                    -> []
  Assertion Fails                    -> []
  Assertion (FailsBecause _)         -> []

----------------------------------------------------------------------------
-- Row validation (for --validate-only)
----------------------------------------------------------------------------

-- | The configuration a row is evaluated under. A function with inputs is asked
-- for as @JUST (f args)@, and that @JUST@ is the wrapper's, so the answer inside
-- it is read as deep as @l4 run@ reads an @#EVAL@ of the call. (The wrapper asks
-- for @JUST (f args)@ exactly when it has inputs, given or assumed: see
-- 'generateBatchWrapper'.) The real run and the decoding check of
-- @--validate-only@ ('decodeRefusals') both use it.
rowEvalConfig :: EvalConfig -> [(Text, Maybe (Type' Resolved))] -> ReadInputs -> EvalConfig
rowEvalConfig evalConfig givenParams reads'
  | null givenParams && null reads'.allReads = evalConfig
  | otherwise = evalConfig { answerInJust = True }

-- | What --validate-only decodes a row with: the file with no directive left in
-- it, and a cache of what chunks of rows have been decoded to ahead of their
-- turn, by row number.
data DecodeCheck = MkDecodeCheck
  { dcSource :: Text
  , dcCache  :: IORef (Map.Map Int [Text])
  }

-- | Decode a chunk of rows ahead of their turn: those the schema check passes
-- are decoded together, in one program, and what each was refused with is put
-- in the cache. The file is typechecked once for the chunk and not once for
-- each row, as the run does; the decoder is the run's.
prefetchDecodes
  :: BatchOptions
  -> EvalConfig
  -> DecodeCheck
  -> Text                                    -- ^ the export's name
  -> [(Text, Maybe (Type' Resolved))]        -- ^ GIVEN params (call arguments)
  -> ReadInputs                              -- ^ the ASSUMEs and section GIVENs the export reads
  -> Map.Map Text (Expr Resolved)            -- ^ the defaults a row may take, by input
  -> [ExportedParam]                         -- ^ full schema for validation
  -> TypeShapes
  -> Map.Map Unique (Type' Resolved)
  -> DeclaredInputs
  -> [(Int, BatchRow)]
  -> IO ()
prefetchDecodes opts evalConfig decodeCheck funName givenParams reads' defaults schema shapes synonyms declared rows =
  case wanted of
    [] -> pure ()
    ((first, _) : _) -> do
      refusals <- decodeRefusals evalConfig decodeCheck.dcSource funName givenParams reads' defaults opts.batchFile first (map snd wanted)
      modifyIORef' decodeCheck.dcCache (Map.union (Map.fromList (zip (map fst wanted) refusals)))
  where
    wanted =
      [ (idx, input)
      | (idx, BatchRow source cells) <- rows
      , let input = declareInputs declared source cells
      , null (validateRow (rootNoun source) opts.batchPresumption synonyms schema shapes input) ]

-- | What the real run's decoder refuses in each of these rows: the file with the
-- same generated record, decoder and payload as the real run's wrapper
-- ('decodingPreamble'), the real call as a definition that is checked and never
-- evaluated, and a directive for each row that decodes it and does nothing
-- else, evaluated under the same configuration. The rule is not evaluated, and
-- the file's own directives were left out of the source. One list of refusals
-- for each row, empty when it decodes, or when the export takes no inputs.
--
-- A wrapper that does not typecheck gives the checker's errors for each row, as
-- the real run gives them for the row.
decodeRefusals
  :: EvalConfig
  -> Text                                    -- ^ the source, with no directive in it
  -> Text                                    -- ^ the export's name
  -> [(Text, Maybe (Type' Resolved))]        -- ^ GIVEN params (call arguments)
  -> ReadInputs                              -- ^ the ASSUMEs and section GIVENs the export reads
  -> Map.Map Text (Expr Resolved)            -- ^ the defaults a row may take, by input
  -> FilePath
  -> Int                                     -- ^ the number of the first row
  -> [Aeson.Value]
  -> IO [[Text]]
decodeRefusals _ _ _ _ _ _ _ _ [] = pure []
decodeRefusals evalConfig source funName givenParams reads' defaults file idx inputs
  | null givenParams && null reads'.allReads = pure (map (const []) inputs)
  | otherwise = do
      let program     = source <> generateDecodeCheck funName givenParams reads' defaults inputs
          virtualPath = file ++ ".validate" ++ show idx ++ ".l4"
          unchecked   = ["The row could not be checked: the file with its decoder did not typecheck"]
      -- The file's imports are evaluated for their declarations alone: a
      -- library's own directives, a @FETCH@ among them, are not run to
      -- validate a row ('directivesOnlyIn').
      let config = (rowEvalConfig evalConfig givenParams reads') { directivesOnlyIn = Just (normalizedFilePathToUri (normalizeFilePath virtualPath)) }
      (evalErrs, mEval) <- runOneshot config virtualPath \nfp -> do
        _ <- Shake.addVirtualFile (toNormalizedFilePath virtualPath) program
        Shake.use Rules.EvaluateLazy (normalizedFilePathToUri nfp)
      pure case mEval of
        Nothing -> map (const (if null evalErrs then unchecked else evalErrs)) inputs
        -- the module's directives are the decoding ones, one for each row: the file's own were left out of its source, and an import's are not evaluated
        Just results
          | length results == length inputs -> map resultExceptionMsgs results
          | otherwise -> map (const unchecked) inputs

-- | Best-effort validation of one input row against the export schema.
-- Checks that required params are present, that non-@MAYBE@ params are
-- non-null, and that primitive-typed values have the right JSON kind. Lenient
-- on compound/unknown types (never rejects what it cannot judge).
--
-- \"Required\" is what evaluation will demand, so that a row validates exactly
-- when its inputs would decode (R3): with presumption soft, an input with a
-- default or a @MAYBE@ type may be left out; with it hard, nothing may (T4,
-- T1b). @null@ is a value, not an omission, and never takes a default (T3), so
-- a non-@MAYBE@ input sent as @null@ is invalid in either mode.
--
-- Where an input left out takes its default, a key that matches no input is
-- refused, naming it and the nearest input, as evaluation refuses it (review
-- M1), and likewise inside a record an input holds, where a field left out
-- takes its default. With presumption hard, a key that matches no input at
-- the top level is refused wherever it is (legalese/l4-ide#1390), and with it
-- soft and nothing taking a default it is ignored, the row is valid and the run
-- warns of it ('noteIgnoredNames'). A key inside a record, where no field left
-- out takes a default, is ignored and not warned of.
validateRow :: Text -> Presumption -> Map.Map Unique (Type' Resolved) -> [ExportedParam] -> TypeShapes -> Aeson.Value -> [Text]
validateRow noun presumption synonyms schema shapes input@(Aeson.Object o) =
  unknownAtRoot <> concatMap checkParam schema <> eitherFieldErrors presumption synonyms schema input
    <> concat [ unknownIn presumption shapes.records [p.paramName] ty v
              | p <- schema, Just ty <- [p.paramType], Just v <- [KeyMap.lookup (Key.fromText p.paramName) o] ]
    <> concat [ choiceIssues synonyms shapes [p.paramName] ty v
              | p <- schema, Just ty <- [p.paramType], Just v <- [KeyMap.lookup (Key.fromText p.paramName) o] ]
  where
    unknownAtRoot = case (unknownTreatment presumption schema input, unknownInputNames schema input) of
      (UnknownIgnored, _) -> []
      (_, [])             -> []
      (reason, unknown)   -> [ unknownRootText noun reason schema unknown ]
    -- a synonym for @MAYBE@ is a @MAYBE@ (@DECLARE MaybeYear IS A MAYBE NUMBER@),
    -- as evaluation reads it, though the export's own flag does not see that
    isOptional p = maybe False (isMaybeType . expandSynonyms synonyms) p.paramType
    required p = p.paramRequired && not (isOptional p)
    checkParam p =
      case KeyMap.lookup (Key.fromText p.paramName) o of
        Nothing -> missingField presumption synonyms p
        Just Aeson.Null ->
          [ "Field '" <> p.paramName <> "' is null but required" <> descSuffix p
          | required p ]
        Just v -> case primKind (throughMaybe synonyms <$> p.paramType) of
          Just k | not (jsonMatchesKind k v) ->
            [ "Type mismatch for field '" <> p.paramName <> "': expected "
              <> kindName k <> ", got " <> jsonKindName v <> descSuffix p ]
          _ -> []
    descSuffix = paramDescSuffix
validateRow _ _ _ _ _ other =
  [ "Input record is not a JSON object: " <> jsonKindName other ]

-- | An input's description, in brackets, for the end of a message about it.
paramDescSuffix :: ExportedParam -> Text
paramDescSuffix p = case p.paramDescription of
  Just d | not (Text.null d) -> " (" <> d <> ")"
  _ -> ""

-- | What it says that a row leaves an input out, if nothing fills it (T4,
-- T1b): with presumption soft, an input with a default or a @MAYBE@ type may be
-- left out, and with it hard, nothing may.
missingField :: Presumption -> Map.Map Unique (Type' Resolved) -> ExportedParam -> [Text]
missingField presumption synonyms p =
  [ "Missing required field: '" <> p.paramName <> "'" <> paramDescSuffix p | mustSupply ]
  where
    -- a synonym for @MAYBE@ is a @MAYBE@, as evaluation reads it
    isOptional = maybe False (isMaybeType . expandSynonyms synonyms) p.paramType
    mustSupply = case presumption of
      PresumeSoft -> isRequiredInput p && not isOptional
      PresumeHard -> True

-- | Whether a row leaves an input out: its name is not a key of the row.
absentFrom :: Aeson.Value -> ExportedParam -> Bool
absentFrom (Aeson.Object o) p = not (KeyMap.member (Key.fromText p.paramName) o)
absentFrom _ _ = False

-- | What a row's top-level names that match no input are called, in a file of
-- this format: a column of a CSV file, and otherwise a field. Review M1's
-- refusal keeps its word, @field@, which the run's decoder says for either.
rootNoun :: RowSource -> Text
rootNoun FromCsv = "column"
rootNoun FromStructured = "field"

-- | The source a file of this format gives its rows ('parseBatchInput').
formatSource :: Text -> RowSource
formatSource fmt
  | Text.toLower fmt == "csv" = FromCsv
  | otherwise = FromStructured

-- | The words for the names @unknown@ of a row, which match no input of the
-- export, under this reason: review M1's refusal names the nearest input
-- whatever its distance and the other two only a close one.
unknownRootText :: Text -> UnknownName -> [ExportedParam] -> [Text] -> Text
unknownRootText noun reason schema unknown =
  unknownNamesText reason (case reason of UnknownRefusedForDefault -> "field"; _ -> noun)
    [ (k, near k) | k <- unknown ]
  where
    names = map (.paramName) schema
    near k = case reason of
      UnknownRefusedForDefault -> nearestName k names
      _ -> nearbyName k names

-- | The top-level names of a case that match no input of the export, in
-- alphabetical order: its inputs are the schema's, the rule's own @GIVEN@s and
-- the section @GIVEN@s and @ASSUME@s it reads. A name inside a record or a list
-- is not one of these ('unknownIn' looks there).
unknownInputNames :: [ExportedParam] -> Aeson.Value -> [Text]
unknownInputNames schema (Aeson.Object o) =
  List.sort [ k | key <- KeyMap.keys o, let k = Key.toText key, k `notElem` map (.paramName) schema ]
unknownInputNames _ _ = []

-- | What a name that matches no input comes to in this case: refused wherever
-- it is with presumption hard, refused where an input the case leaves out takes
-- its default (review M1), and otherwise ignored.
unknownTreatment :: Presumption -> [ExportedParam] -> Aeson.Value -> UnknownName
unknownTreatment PresumeHard _ _ = UnknownRefusedHard
unknownTreatment PresumeSoft schema (Aeson.Object o)
  | or [ True | p <- schema, isJust (honouredDefault p), not (KeyMap.member (Key.fromText p.paramName) o) ] = UnknownRefusedForDefault
unknownTreatment PresumeSoft _ _ = UnknownIgnored

-- | What a run knows of a name it ignored: the number of rows that sent it and
-- the first of them. Strict, so that a long run keeps two numbers for a name
-- and not a thunk for every row.
data IgnoredName = MkIgnoredName !Int !Int
  -- ^ the number of rows that sent the name, and the first of them

-- | The names a run ignored, by name, so that they are reported in
-- alphabetical order.
type IgnoredNames = Map.Map Text IgnoredName

-- | Remember the names this row sent that match no input and that the run
-- ignores ('UnknownIgnored'), once for each row. A row that is refused, as one
-- the file could not be read into or as the run refuses a name, is not
-- ignored.
noteIgnoredNames :: IORef IgnoredNames -> Presumption -> [ExportedParam] -> DeclaredInputs -> Int -> BatchRow -> IO ()
noteIgnoredNames _ _ _ _ _ (RefusedRow _ _) = pure ()
noteIgnoredNames ref presumption schema declared idx (BatchRow source cells) =
  when (unknownTreatment presumption schema input == UnknownIgnored) $
    atomicModifyIORef' ref \seen ->
      (foldl' (\m k -> Map.insertWith again k (MkIgnoredName 1 idx) m) seen (unknownInputNames schema input), ())
  where
    input = declareInputs declared source cells
    again _ (MkIgnoredName n first) = MkIgnoredName (n + 1) first

-- | Say on stderr, after the rows are written, which names the run ignored:
-- one line for each, with how many rows sent it and the first. It is one line
-- for a name however many rows send it, so a CSV column that labels the rows
-- gives one, and it never enters the output: what a file or a pipe receives is
-- what it was.
reportIgnoredNames :: Text -> [Text] -> IORef IgnoredNames -> IO ()
reportIgnoredNames noun names ref = do
  seen <- readIORef ref
  mapM_ (TIO.hPutStrLn stderr . line) (Map.toList seen)
  where
    line (k, MkIgnoredName rows first) =
      "l4 batch: warning: " <> unknownNamesText UnknownIgnored noun [(k, nearbyName k names)]
        <> " (in " <> (if rows == 1 then "row " <> Text.pack (show first) else Text.pack (show rows)
                         <> " rows, the first is row " <> Text.pack (show first)) <> ")"

-- | Each record type's fields, with whether each has a @TYPICALLY@, keyed by
-- the type's 'Unique'.
type RecordShapes = Map.Map Unique [(Text, Type' Resolved, Bool)]

recordShapes :: [Declare Resolved] -> RecordShapes
recordShapes decls = Map.fromList
  [ (getUnique tyName, [ (rawNameToText (rawName (getActual fn)), fty, isJust d) | MkTypedName _ fn fty d _ <- fields ])
  | MkDeclare _ _ (MkAppForm _ tyName _ _) (RecordDecl _ _ fields) <- decls ]

-- | A module's imports, transitively, each once.
allDependencies :: Rules.TypeCheckResult -> [Rules.TypeCheckResult]
allDependencies = go Set.empty . (.dependencies)
  where
    go _ [] = []
    go seen (d : ds)
      | key `Set.member` seen = go seen ds
      | otherwise = d : go (Set.insert key seen) (d.dependencies <> ds)
      where key = moduleKey d.module'
    moduleKey (MkModule _ uri _) = uri

-- | The choice types (@DECLARE ... IS ONE OF@) an input may hold, keyed by the
-- type's 'Unique': the type's name, the names of its constructors that carry no
-- fields, and those that do, each with its fields' names and types. A type
-- whose one constructor is named like it is read as a record, so it is not
-- here.
type ChoiceShapes = Map.Map Unique (Text, [Text], [(Text, [(Text, Type' Resolved)])])

-- | The types an input may hold that @--validate-only@ looks into.
data TypeShapes = MkTypeShapes
  { records :: RecordShapes
  , choices :: ChoiceShapes
  }

typeShapes :: [Declare Resolved] -> TypeShapes
typeShapes decls = MkTypeShapes (recordShapes decls) choiceShapes
  where
    choiceShapes = Map.fromList
      [ (getUnique tyName, (typeText, [ n | (n, []) <- cons ], [ c | c@(_, _ : _) <- cons ]))
      | MkDeclare _ _ (MkAppForm _ tyName _ _) (EnumDecl _ conDecls) <- decls
      , let typeText = rawNameToText (rawName (getActual tyName))
            cons = [ ( unqualifiedRawNameToText (rawName (getActual cn))
                     , [ (rawNameToText (rawName (getActual fn)), fty) | MkTypedName _ fn fty _ _ <- fields ] )
                   | MkConDecl _ cn fields <- conDecls ]
      , not (recordLike typeText cons)
      ]
    recordLike typeText = \case
      [(n, _)] -> n == typeText
      _ -> False

-- | The refusals of a value for a choice type, wherever one sits in one value
-- of an input: through a @MAYBE@, in the elements of a list, in the fields of a
-- record, and in the fields of a constructor written tagged. A value is read
-- as the run reads it ('L4.EvaluateLazy.Machine.jsonValueToEnumeration' and
-- 'L4.EvaluateLazy.Machine.jsonValueToTagged'): a constructor that carries no
-- fields is its name, and one that carries fields is @{"Card": {its fields}}@
-- (the wire-form bench, card J1, option A; HATBOX, Meng, 2026-11-18). Anything
-- else is refused in the run's words, so a row is called valid only if it
-- would decode (smucclaw/l4-ide#1086). @null@ is judged where nullability is,
-- and a type it cannot see into is left alone.
choiceIssues :: Map.Map Unique (Type' Resolved) -> TypeShapes -> [Text] -> Type' Resolved -> Aeson.Value -> [Text]
choiceIssues synonyms shapes = go
  where
    go path ty0 v = case (expandSynonyms synonyms ty0, v) of
      (_, Aeson.Null) -> []
      (TyApp _ name [inner], _) | getUnique name == maybeUnique -> go path inner v
      (TyApp _ name [inner], Aeson.Array xs) | getUnique name == listUnique ->
        concat [ go (path <> ["[" <> Text.pack (show i) <> "]"]) inner x
               | (i, x) <- zip [0 :: Int ..] (Vector.toList xs) ]
      (TyApp _ name [], _)
        | Just (typeName, withoutFields, withFields) <- Map.lookup (getUnique name) shapes.choices ->
            choice path typeName withoutFields withFields v
        | Just fields <- Map.lookup (getUnique name) shapes.records, Aeson.Object o <- v ->
            concat [ go (path <> [f]) fty x | (f, fty, _) <- fields, Just x <- [KeyMap.lookup (Key.fromText f) o] ]
      _ -> []
    choice path typeName withoutFields withFields v
      | null withFields = case v of
          Aeson.String s | s `elem` withoutFields -> []
          _ -> [ "Expected a `" <> typeName <> "`" <> at path <> " written as " <> theNames withoutFields
                   <> ", but got: " <> jsonForMessage v ]
      | otherwise = case v of
          Aeson.String s
            | s `elem` withoutFields -> []
            | s `elem` map fst withFields ->
                [ "The constructor `" <> s <> "` carries fields, so it is written {\"" <> s <> "\": {its fields}}"
                    <> at path <> ", but got: " <> jsonForMessage v ]
          Aeson.Object o
            | [(key, given)] <- KeyMap.toList o
            , Just fields <- lookup (Key.toText key) withFields
            , Just inner <- case given of
                Aeson.Object fs -> Just fs
                Aeson.Null -> Just KeyMap.empty
                _ -> Nothing ->
                concat [ go (path <> [Key.toText key, f]) fty x
                       | (f, fty) <- fields, Just x <- [KeyMap.lookup (Key.fromText f) inner] ]
          _ -> [ "Expected a `" <> typeName <> "`" <> at path
                   <> " written as the name of a constructor that carries no fields ("
                   <> Text.intercalate ", " withoutFields
                   <> ") or as {\"<constructor>\": {its fields}} for one that does ("
                   <> Text.intercalate ", " (map fst withFields)
                   <> "), but got: " <> jsonForMessage v ]
    at path = " for field '" <> renderPresumedPath path <> "'"
    theNames = \case
      [one] -> "the string \"" <> one <> "\", the name of its constructor"
      names -> "one of the strings " <> Text.intercalate ", " [ "\"" <> n <> "\"" | n <- names ] <> ", the names of its constructors"

-- | The unknown-key refusals inside one value of an input, at @path@: in a
-- record object where a field left out takes its default (with presumption
-- soft), a key that matches no field; then the same inside its fields, and
-- inside the elements of a list. A type it cannot see into is left alone.
unknownIn :: Presumption -> RecordShapes -> [Text] -> Type' Resolved -> Aeson.Value -> [Text]
unknownIn presumption shapes path ty v = case (ty, v) of
  (TyApp _ name [inner], _) | getUnique name == maybeUnique -> unknownIn presumption shapes path inner v
  (TyApp _ name [inner], Aeson.Array xs) | getUnique name == listUnique ->
    concat [ unknownIn presumption shapes (path <> ["[" <> Text.pack (show i) <> "]"]) inner x
           | (i, x) <- zip [0 :: Int ..] (Vector.toList xs) ]
  (TyApp _ name [], Aeson.Object o)
    | Just fields <- Map.lookup (getUnique name) shapes, not (KeyMap.null o) ->
        let fieldNames = [ f | (f, _, _) <- fields ]
            pathTo k   = renderPresumedPath (path <> [k])
            took       = presumption == PresumeSoft &&
              or [ True | (f, _, True) <- fields, not (KeyMap.member (Key.fromText f) o) ]
            unknown    = [ Key.toText k | k <- KeyMap.keys o, Key.toText k `notElem` fieldNames ]
        in [ unrecognisedMessage "field" [ (pathTo k, pathTo <$> nearestName k fieldNames) | k <- unknown ]
           | took, not (null unknown) ]
           <> concat [ unknownIn presumption shapes (path <> [f]) fty x
                     | (f, fty, _) <- fields, Just x <- [KeyMap.lookup (Key.fromText f) o] ]
  _ -> []

-- | An input whose type is an EITHER (behind MAYBEs and synonyms) sent in
-- another form than @{"LEFT": [v]}@ or @{"RIGHT": [v]}@ (the wire-form bench,
-- card J3, option B), by name. A missing or null input is left to the checks
-- for those; an EITHER further down, in a record or a list, is refused by
-- JSONDECODE when the row is evaluated.
--
-- A @{}@ is not a form of an EITHER but a value that is not known, as it is
-- for any input in a batch (review M2): for a MAYBE it is NOTHING, and is
-- passed over here, and for anything else it is refused with the words
-- JSONDECODE uses for it ('nullRefusalText'), so that a run and
-- @--validate-only@ say the same (decided by Claude 2026-12-05, pending Meng's
-- review). The service passes over a @{}@ too ('wireFormError').
eitherFieldErrors :: Presumption -> Map.Map Unique (Type' Resolved) -> [ExportedParam] -> Aeson.Value -> [Text]
eitherFieldErrors presumption synonyms schema (Aeson.Object o) =
  [ msg
  | p <- schema
  , Just ty <- [p.paramType]
  , TyApp _ name [_, _] <- [throughMaybe synonyms ty]
  , getUnique name == eitherUnique
  , Just v <- [KeyMap.lookup (Key.fromText p.paramName) o]
  , v /= Aeson.Null
  , Just msg <- [refusal p ty v]
  ]
  where
    refusal p ty v
      | v == Aeson.Object KeyMap.empty =
          if isMaybeType (expandSynonyms synonyms ty)
            then Nothing
            else Just ("Field '" <> p.paramName <> "' " <> nullRefusalText "{}" (nullDefault p))
      | eitherForm v = Nothing
      | otherwise = Just ("Field '" <> p.paramName <> "': an EITHER is written {\"LEFT\": [value]} or {\"RIGHT\": [value]}")
    -- as 'L4.Presumption.fillDecision' decides it for the wrapper's JSONDECODE
    nullDefault p = case honouredDefault p of
      Nothing -> NoDefaultToTake
      Just _
        | presumption == PresumeSoft -> LeavingOutTakesIt
        | otherwise -> LeavingOutRefusedToo
    eitherForm = \case
      Aeson.Object kv
        | [(k, Aeson.Array vec)] <- KeyMap.toList kv
        , Vector.length vec == 1 -> Key.toText k `elem` ["LEFT", "RIGHT"]
      _ -> False
eitherFieldErrors _ _ _ _ = []

data PrimKind = KNum | KBool | KStr

kindName :: PrimKind -> Text
kindName = \case KNum -> "NUMBER"; KBool -> "BOOLEAN"; KStr -> "STRING"

-- | Classify a param's declared type as a primitive kind we can check,
-- unwrapping @MAYBE@ wrappers on the AST (a @MAYBE NUMBER@ is checked as a
-- @NUMBER@; presence/nullability is handled separately by 'validateRow').
-- Returns Nothing for compound or unknown types (which we then treat
-- leniently). Unwrapping on the AST (rather than string-matching the
-- pretty-printed form, which renders as @MAYBE OF NUMBER@) is what makes
-- @--validate-only@ actually type-check optional primitives.
primKind :: Maybe (Type' Resolved) -> Maybe PrimKind
primKind mty = do
  ty <- mty
  case Text.toUpper (Text.strip (prettyLayout (unwrapMaybe ty))) of
    "NUMBER"  -> Just KNum
    "BOOLEAN" -> Just KBool
    "STRING"  -> Just KStr
    _         -> Nothing

-- | Strip any leading @MAYBE OF _@ wrappers, returning the inner type. Matches
-- the wrapper structurally by unique, mirroring @Export.hs@'s @isMaybeType@.
unwrapMaybe :: Type' Resolved -> Type' Resolved
unwrapMaybe (TyApp _ name [inner]) | getUnique name == maybeUnique = unwrapMaybe inner
unwrapMaybe ty = ty

jsonMatchesKind :: PrimKind -> Aeson.Value -> Bool
jsonMatchesKind KNum  (Aeson.Number _) = True
jsonMatchesKind KBool (Aeson.Bool _)   = True
jsonMatchesKind KStr  (Aeson.String _) = True
jsonMatchesKind _     _                = False

jsonKindName :: Aeson.Value -> Text
jsonKindName = \case
  Aeson.Number _ -> "NUMBER"
  Aeson.Bool _   -> "BOOLEAN"
  Aeson.String _ -> "STRING"
  Aeson.Null     -> "null"
  Aeson.Array _  -> "array"
  Aeson.Object _ -> "object"

----------------------------------------------------------------------------
-- Input parsing
----------------------------------------------------------------------------

-- | One case read from the input, or a CSV record refused while reading it,
-- with the cells it had (named against the header as far as they go) and why.
data BatchRow
  = BatchRow RowSource Aeson.Value
  | RefusedRow Aeson.Value Text

-- | Where a case came from, which decides how much its values already say.
data RowSource
  = FromStructured
    -- ^ JSON or YAML, which carry their own types: a number is a number and a
    -- string is a string
  | FromCsv
    -- ^ CSV, which has none: every value is the text of its cell, and it is
    -- the input's declared type that says what the text means ('declareInputs')

parseBatchInput :: Text -> BSL.ByteString -> Either String [BatchRow]
parseBatchInput fmt bytes = case Text.toLower fmt of
  "json" -> case Aeson.eitherDecode' bytes of
    Left err -> Left err
    Right (Aeson.Array arr) -> Right (map (BatchRow FromStructured) (Vector.toList arr))
    Right single            -> Right [BatchRow FromStructured single]
  "yaml" -> case Yaml.decodeEither' (BSL.toStrict bytes) of
    Left err -> Left (Yaml.prettyPrintParseException err)
    Right val -> case val of
      Aeson.Array arr -> Right (map (BatchRow FromStructured) (Vector.toList arr))
      single          -> Right [BatchRow FromStructured single]
  "csv" -> case csvRows bytes of
    Left err -> Left err
    Right rows -> Right
      [ case r of
          CsvRecord record         -> BatchRow FromCsv (rowToJson Aeson.String record)
          CsvRagged record reason  -> RefusedRow (rowToJson inferCsvCell record) reason
      | r <- rows ]
      where
        -- A BLANK cell (empty, spaces only, or a quoted @""@) is left out of the
        -- row, exactly as if its column were not there (T3c): the input is
        -- absent, so with presumption soft it takes its TYPICALLY default (or,
        -- for a MAYBE input with none, NOTHING), and with presumption hard it is
        -- missing. CSV has no spelling of null, and a blank cell is not text;
        -- T3c adds a spelling of null only when a user needs it.
        --
        -- A case that will be evaluated keeps each non-blank cell as the text
        -- written: only the export's declared input types can say whether
        -- @123456@ is a number or a code ('declareInputs'). A refused record
        -- is not evaluated, and is shown with the cells typed by what they
        -- look like.
        rowToJson :: (Text -> Aeson.Value) -> Csv.NamedRecord -> Aeson.Value
        rowToJson cell record = Aeson.Object $ KeyMap.fromList
          [ (Key.fromText (decodeUtf8 k), cell (decodeUtf8 v))
          | (k, v) <- HashMap.toList record
          , not (Text.null (Text.strip (decodeUtf8 v)))
          ]
  other -> Left ("Unsupported format: " ++ Text.unpack other)

-- | A case with each value typed by what the export declares for that input.
--
-- A NUMBER or BOOLEAN input (a @MAYBE@ one too, or one declared through a
-- synonym) given as text is read as the number or boolean the text spells,
-- from any format: a spreadsheet cell is text, and so is @"25"@ in a
-- hand-written JSON or YAML file. Text that does not read as one is left
-- alone, so that the decode error names the value it could not read.
--
-- Every other declared input keeps a CSV cell as the text written (a blank
-- cell is not text: 'parseBatchInput' leaves it out). A cell is never a number
-- or a boolean just because it looks like one: @123456@, @1.50@ and @018956@
-- are codes to a STRING input, @True@ is a choice of @Answer@ and @20261013@
-- is a DATE, and a decoder that wants a string or a name must be given one.
-- JSON and YAML already say what a string is, so a number sent for a STRING
-- input stays the error it was.
--
-- Only a column that no input declares, and an input whose type the export
-- does not give, is typed by what the cell looks like ('inferCsvCell').
declareInputs :: DeclaredInputs -> RowSource -> Aeson.Value -> Aeson.Value
declareInputs declared source (Aeson.Object o) = Aeson.Object (KeyMap.mapWithKey declare o)
  where
    declare key v = case (Map.lookup (Key.toText key) declared, v) of
      (Just DeclaredNumber,  Aeson.String s) -> fromMaybe v (jsonNumber s)
      (Just DeclaredBoolean, Aeson.String s) -> fromMaybe v (jsonBool s)
      (Just DeclaredText,    _)              -> v
      (_,                    Aeson.String s) | FromCsv <- source -> inferCsvCell s
      _                                      -> v
declareInputs _ _ v = v

-- | What the export declares an input to be, so far as reading a case goes:
-- the inputs by name.
type DeclaredInputs = Map.Map Text DeclaredInput

data DeclaredInput
  = DeclaredNumber   -- ^ a NUMBER
  | DeclaredBoolean  -- ^ a BOOLEAN
  | DeclaredText     -- ^ any other type, whose JSON is a string, a name or a structure
  | DeclaredUnknown  -- ^ the export gives no type for it

declaredInputs :: Map.Map Unique (Type' Resolved) -> [ExportedParam] -> DeclaredInputs
declaredInputs synonyms schema = Map.fromList
  [ (p.paramName, maybe DeclaredUnknown declared p.paramType) | p <- schema ]
  where
    declared ty = case primKind (Just (throughMaybe synonyms ty)) of
      Just KNum  -> DeclaredNumber
      Just KBool -> DeclaredBoolean
      _          -> DeclaredText

-- | A type with its synonyms expanded at the head (@DECLARE Year IS A NUMBER@
-- makes @Year@ a @NUMBER@). A synonym cannot name itself, but the walk does
-- not rely on that.
expandSynonyms :: Map.Map Unique (Type' Resolved) -> Type' Resolved -> Type' Resolved
expandSynonyms synonyms = go Set.empty
  where
    go seen ty = case ty of
      TyApp _ name []
        | Just expansion <- Map.lookup (getUnique name) synonyms
        , getUnique name `Set.notMember` seen -> go (Set.insert (getUnique name) seen) expansion
      _ -> ty

-- | A type as the primitive it comes to: through @MAYBE@, and through the
-- synonyms, at any depth (@MAYBE Year@, or a synonym for @MAYBE NUMBER@).
throughMaybe :: Map.Map Unique (Type' Resolved) -> Type' Resolved -> Type' Resolved
throughMaybe synonyms ty = case expandSynonyms synonyms ty of
  TyApp _ name [inner] | getUnique name == maybeUnique -> throughMaybe synonyms inner
  other -> other

-- | Whether a type is @MAYBE α@ itself.
isMaybeType :: Type' Resolved -> Bool
isMaybeType (TyApp _ name [_]) = getUnique name == maybeUnique
isMaybeType _ = False

-- | The type each synonym stands for (@DECLARE Year IS A NUMBER@), by the
-- synonym's 'Unique'.
typeSynonyms :: [Declare Resolved] -> Map.Map Unique (Type' Resolved)
typeSynonyms decls = Map.fromList
  [ (getUnique name, ty)
  | MkDeclare _ _ (MkAppForm _ name _ _) (SynonymDecl _ ty) <- decls ]

-- | The number a text spells, in JSON's grammar (so @1.50@ and @1e3@ are
-- numbers, and @007@, @1,000@ and @+5@ are not).
jsonNumber :: Text -> Maybe Aeson.Value
jsonNumber s = case Aeson.decodeStrict (encodeUtf8 (Text.strip s)) of
  Just n@(Aeson.Number _) -> Just n
  _                       -> Nothing

jsonBool :: Text -> Maybe Aeson.Value
jsonBool s = case Text.toLower (Text.strip s) of
  "true"  -> Just (Aeson.Bool True)
  "false" -> Just (Aeson.Bool False)
  _       -> Nothing

-- | One record of a CSV file, named against the header the way cassava names
-- it, or refused because its cell count is not the header's.
data CsvRow
  = CsvRecord Csv.NamedRecord
  | CsvRagged Csv.NamedRecord Text

-- | The records of a CSV file with a header, in file order.
--
-- Not 'Csv.decodeByName': cassava drops every record that parses to a single
-- empty field (@removeBlankLines@), and a blank line and a line holding only
-- @""@ both parse to that. Under T3c the second is a row whose one cell is
-- empty, so absent, and it must be evaluated like any other row: dropping it
-- turned two rows in into one row out, with exit 0.
--
-- A blank line is not a row, and neither is an unquoted line holding only
-- spaces or tabs; a quoted @"   "@ is a row whose cell is absent. A record
-- with fewer or more cells than the header is refused, naming its line: a
-- short one used to take the defaults of its missing cells, and a long one
-- lost its extra cells, both with status success (review M4). Both ruled by
-- Meng on 2026-10-13 (legalese/l4-ide#653): the refusal stands, and in a
-- one-column file a line of only spaces or tabs is a blank line and not a
-- case; to give an empty value, write @""@, which is a row whose cell is
-- absent.
csvRows :: BSL.ByteString -> Either String [CsvRow]
csvRows bytes
  | Just opened <- unclosedQuote (dropByteOrderMark bytes) =
      Left $ "line " <> show (1 + lineEnds (BSL.toStrict (BSL.take (fromIntegral opened) (dropByteOrderMark bytes))))
        <> " of the CSV file is not valid CSV: a quote that opens a cell there is never closed"
  | otherwise = case AL.parse file bytes of
  AL.Done _ parsed -> Right parsed
  -- Attoparsec's own message is the name of the parser that gave up
  -- (@endOfInput@, @13: not enough input@), which says neither where nor why.
  -- What it does know is the input left at the point it stopped, and with the
  -- input before that we can name the line.
  AL.Fail unconsumed _ _
    | BSL.null (dropByteOrderMark bytes) ->
        Left "the CSV file is empty: its first line has to name the inputs"
    | otherwise ->
        let consumed = BSL.take (BSL.length bytes - BSL.length unconsumed) bytes
            line     = 1 + lineEnds (BSL.toStrict consumed)
            near     = BSL.takeWhile (\w -> w /= 10 && w /= 13) (BSL.take 30 unconsumed)
            excerpt  = Text.unpack (decodeUtf8With lenientDecode (BSL.toStrict near))
        in Left $ "line " <> show line <> " of the CSV file is not valid CSV"
             <> (if null excerpt then ", where it ends" else ", near `" <> excerpt <> "`")
  where
    dropByteOrderMark b
      | BSL.take 3 b == BSL.pack [0xEF, 0xBB, 0xBF] = BSL.drop 3 b
      | otherwise = b
    comma = 44
    file = do
      -- A UTF-8 byte-order mark is not part of the first column's name. Excel's
      -- "CSV UTF-8" export writes one, and left in place it renamed the first
      -- input, so every row took that input's default instead of its value
      -- (review B1).
      _ <- optional (A.string "\xEF\xBB\xBF")
      (hdrRaw, hdr) <- A.match (CsvParser.header comma)
      rows hdr (1 + lineEnds hdrRaw)
    rows hdr line = do
      done <- A.atEnd
      if done
        then pure []
        else do
          blank <- (True <$ (A.skipWhile isBlankByte *> endOfLine)) <|> pure False
          trailing <- if blank then pure False
                      else (True <$ (A.takeWhile1 isBlankByte *> A.endOfInput)) <|> pure False
          if blank || trailing
            then rows hdr (line + 1)
            else do
              (raw, r) <- A.match (CsvParser.record comma <* (endOfLine <|> A.endOfInput))
              let named = HashMap.fromList (zip (Vector.toList hdr) (Vector.toList r))
                  width = Vector.length hdr
                  cells = Vector.length r
                  this
                    | cells == width = CsvRecord named
                    | otherwise = CsvRagged named $
                        "Line " <> Text.pack (show line) <> " has " <> Text.pack (show cells)
                        <> " cell" <> (if cells == 1 then "" else "s") <> ", but the header has "
                        <> Text.pack (show width) <> ", so the row is refused: a cell missing from a"
                        <> " short row would otherwise take its default, and a long row's extra cells"
                        <> " would be dropped"
              (this :) <$> rows hdr (line + max 1 (lineEnds raw))
    endOfLine = void (A.string "\r\n") <|> void (A.word8 10) <|> void (A.word8 13)
    isBlankByte w = w == 32 || w == 9
    -- the line ends in some consumed input, since a quoted cell may hold one:
    -- CRLF, LF and a lone CR count one each
    lineEnds :: BS.ByteString -> Int
    lineEnds = go 0 . BS.unpack
      where
        go :: Int -> [Word8] -> Int
        go n (13 : 10 : rest) = go (n + 1) rest
        go n (13 : rest)      = go (n + 1) rest
        go n (10 : rest)      = go (n + 1) rest
        go n (_ : rest)       = go n rest
        go n []               = n

-- | The offset of a quote that opens a cell and is never closed, in a CSV file.
--
-- cassava reads a quoted cell as everything to the end of the input when no
-- closing quote follows, and then drops its last byte, taking it for the
-- closing quote. So @"abc@ at the end of a file is the text @ab@, and a quote
-- in the middle of a file takes every row after it into one cell, both read
-- without complaint. This reads the file's quotes itself, ahead of the parser: a
-- quote opens a cell where a cell begins, @""@ inside one is a quote, and any
-- other quote closes it. A quote anywhere else is the parser's to refuse.
unclosedQuote :: BSL.ByteString -> Maybe Int
unclosedQuote = finish . BSL.foldl' step (0, Fresh)
  where
    finish (_, In opened) = Just opened
    finish _              = Nothing
    step :: (Int, QuoteState) -> Word8 -> (Int, QuoteState)
    step (!i, st) w = let !st' = next st in (i + 1, st')
      where
        isQuote = w == 34
        isBreak = w == 44 || w == 10 || w == 13
        -- outside a quoted cell, after a byte that did not open one
        outside | isBreak   = Fresh
                | otherwise = Plain
        next = \case
          Fresh | isQuote   -> In i
                | otherwise -> outside
          Plain             -> outside
          In opened | isQuote   -> Closing opened
                    | otherwise -> In opened
          -- a quote seen inside a cell: the second of @""@, or the closing one
          Closing opened | isQuote   -> In opened
                         | otherwise -> outside

-- | Where 'unclosedQuote' is in a file.
data QuoteState
  = Fresh            -- ^ where a cell begins
  | Plain            -- ^ inside a cell that is not quoted, or after a quoted one
  | In !Int          -- ^ inside the quoted cell that opened at this offset
  | Closing !Int     -- ^ just after a quote inside that cell

-- | Infer a JSON value for the text of a non-empty CSV cell (an empty one never
-- gets here: it is left out of the row, see 'parseBatchInput'), when no
-- declared input type says what it is ('declareInputs'):
--
--   * @true@/@false@ (ci)   -> boolean
--   * a plain integer or simple decimal literal -> number
--   * everything else       -> string  (dates included: JSON has no date
--                              type, and JSONDECODE parses date strings)
--
-- Numbers are recognised by aeson's own JSON grammar, which rejects
-- ambiguous forms (leading zeros, thousands separators, leading @+@), so
-- identifiers like @007@ that merely look numeric survive as strings.
--
-- We additionally refuse any cell containing @e@ or @E@: JSON's number
-- grammar accepts exponent notation, which would otherwise silently turn
-- product/lot codes like @1E5@ or @3e2@ into @100000@ / @300@. Exponent-form
-- identifiers therefore always stay STRING.
inferCsvCell :: Text -> Aeson.Value
inferCsvCell rawText =
  let s = Text.strip rawText
  in case Text.toLower s of
       "true"  -> Aeson.Bool True
       "false" -> Aeson.Bool False
       _ | Text.any (\c -> c == 'e' || c == 'E') s -> Aeson.String rawText
         | otherwise -> fromMaybe (Aeson.String rawText) (jsonNumber s)

----------------------------------------------------------------------------
-- Output writers (buffered formats)
----------------------------------------------------------------------------

writeBuffered :: Handle -> OutputFormat -> [Aeson.Value] -> IO ()
writeBuffered h fmt envs = case fmt of
  FmtNdjson -> mapM_ (BSL8.hPutStrLn h . Aeson.encode) envs
  FmtJson   -> BSL8.hPutStrLn h (encodeJsonArray envs)
  FmtYaml   -> BS.hPutStr h (Yaml.encode (Aeson.Array (Vector.fromList envs)))
  FmtCsv    -> BSL.hPutStr h (encodeCsv envs)

-- | A readable (one-envelope-per-line) JSON array. We avoid a dependency on
-- aeson-pretty by laying the array out ourselves; each element is compact.
encodeJsonArray :: [Aeson.Value] -> BSL.ByteString
encodeJsonArray [] = BSL8.pack "[]"
encodeJsonArray envs =
  BSL8.pack "[\n"
    <> BSL8.intercalate (BSL8.pack ",\n")
         (map (\e -> BSL8.pack "  " <> Aeson.encode e) envs)
    <> BSL8.pack "\n]"

----------------------------------------------------------------------------
-- CSV output
----------------------------------------------------------------------------

-- | Flatten the row envelopes to a CSV table. Input object fields become
-- @input_<field>@ columns (union across all rows, sorted for determinism);
-- the envelope's other scalar fields (@output@, @status@, @errors@, …)
-- follow. Compound cell values are rendered as compact JSON.
encodeCsv :: [Aeson.Value] -> BSL.ByteString
encodeCsv envs =
  let rows       = map flattenEnvelope envs
      inputCols  = List.sort (List.nub (concatMap (map fst . fst) rows))
      envCols    = orderedEnvCols (concatMap (map fst . snd) rows)
      colNames   = map ("input_" <>) inputCols ++ envCols
      headerBs   = Vector.fromList (map encodeUtf8 colNames)
      toRecord (inputFields, envFields) =
        let m = HashMap.fromList
                  (  [ (encodeUtf8 ("input_" <> k), encodeUtf8 v) | (k, v) <- inputFields ]
                  ++ [ (encodeUtf8 k, encodeUtf8 v)               | (k, v) <- envFields ] )
        in HashMap.union m (HashMap.fromList [ (encodeUtf8 c, BS.empty) | c <- colNames ])
  in Csv.encodeByName headerBs (map toRecord rows)

-- | Preserve the canonical envelope-column order (output/status/errors/…)
-- while only emitting columns that actually appear.
orderedEnvCols :: [Text] -> [Text]
orderedEnvCols present =
  let canonical = ["output", "status", "presumed", "errors", "diagnostics"]
      seen c    = c `elem` present
  in filter seen canonical ++ List.sort (List.nub (filter (`notElem` canonical) present))

-- | Split an envelope into (input-object fields, other scalar fields), each
-- as an association list of Text cells.
flattenEnvelope :: Aeson.Value -> ([(Text, Text)], [(Text, Text)])
flattenEnvelope (Aeson.Object o) =
  let inputFields = case KeyMap.lookup (Key.fromText "input") o of
        Just (Aeson.Object inp) -> [ (Key.toText k, cellText v) | (k, v) <- KeyMap.toList inp ]
        Just other              -> [ ("value", cellText other) ]
        Nothing                 -> []
      -- @presumed@ is a list, so its cell is the same list as compact JSON,
      -- @[]@ when nothing was presumed: an input's name may contain a comma or
      -- a semicolon, so no separator could be read back.
      envFields =
        [ (Key.toText k, cellText v)
        | (k, v) <- KeyMap.toList o
        , Key.toText k /= "input"
        ]
  in (inputFields, envFields)
flattenEnvelope other = ([], [("value", cellText other)])

-- | Render a JSON value as a single CSV cell. Scalars go in verbatim;
-- arrays/objects are re-encoded as compact JSON.
cellText :: Aeson.Value -> Text
cellText = \case
  Aeson.String s -> s
  Aeson.Bool b   -> if b then "true" else "false"
  Aeson.Null     -> ""
  Aeson.Number n -> Text.Lazy.toStrict (Text.Lazy.Encoding.decodeUtf8 (Aeson.encode (Aeson.Number n)))
  other          -> Text.Lazy.toStrict (Text.Lazy.Encoding.decodeUtf8 (Aeson.encode other))

----------------------------------------------------------------------------
-- Wrapper code generation
----------------------------------------------------------------------------

-- | What the wrapper does with each input the export reads beyond its own
-- GIVENs.
data ReadInputs = ReadInputs
  { allReads        :: [(Text, Maybe (Type' Resolved))]
    -- ^ every one, in the schema's order: each is a field of the row's record,
    -- so that the decoder fills its default and reports it
  , writtenAssumes  :: Set.Set Text
    -- ^ the written ASSUMEs, which the wrapper redefines over the decoded row
  , suppliedBinders :: [Text]
    -- ^ the section GIVENs the call supplies by name, with @WITH@
  }

-- | The wrapper decodes the row into an @InputArgs@ record holding every
-- schema field (GIVENs, section GIVENs and read ASSUMEs alike), and applies
-- the export to it. A written ASSUME is redefined as a definition over the
-- decoded row ('generateAssumeBinding') — the ASSUME itself having been
-- dropped from the printed module by 'batchCmd', so the module's other
-- definitions now resolve the name to this binding. A section GIVEN is
-- supplied by name at the call, with @WITH@ ('generateEvalDirective'); that
-- needs every input by name, because a @WITH@ cannot follow positional
-- arguments.
generateBatchWrapper
  :: Text
  -> [(Text, Maybe (Type' Resolved))]        -- ^ GIVEN params (call arguments)
  -> ReadInputs
  -> Map.Map Text (Expr Resolved)            -- ^ the defaults a row may take, by input
  -> Aeson.Value
  -> Text
generateBatchWrapper funName givenParams reads' defaults inputJson
  | null givenParams && null reads'.allReads =
      Text.unlines
        [ ""
        , "-- ========== GENERATED WRAPPER =========="
        , ""
        , "#EVAL " <> quoteIdent funName
        ]
  | otherwise =
      Text.unlines $
        decodingPreamble givenParams reads' defaults inputJson
        ++ [ generateEvalDirective funName givenParams reads'.suppliedBinders ]

-- | The wrapper's first part: the record each row decodes into, the decoder,
-- the row's payload, and the binding of each @ASSUME@ the export reads (the file
-- does not check without them). The real run and the decoding check of
-- @--validate-only@ ('generateDecodeCheck') are both written on it, so that the
-- check is the real run's own decoder and not a second copy of it.
decodingPreamble
  :: [(Text, Maybe (Type' Resolved))]
  -> ReadInputs
  -> Map.Map Text (Expr Resolved)
  -> Aeson.Value
  -> [Text]
decodingPreamble givenParams reads' defaults inputJson =
  [ ""
  , "-- ========== GENERATED WRAPPER =========="
  , ""
  , generateInputRecord defaults (givenParams <> reads'.allReads)
  , ""
  , generateDecoder
  , ""
  , generateJsonPayload inputJson
  , ""
  ]
  ++ [ generateAssumeBinding a | a@(name, _) <- reads'.allReads, name `Set.member` reads'.writtenAssumes ]

-- | The wrapper of the decoding check: the real run's preamble (on the first
-- row's payload), the real run's call written as a definition that is checked
-- and never evaluated ('rowCall'), and a directive for each row that decodes it
-- and does not call the rule. The other rows' payloads are definitions of
-- their own.
generateDecodeCheck
  :: Text
  -> [(Text, Maybe (Type' Resolved))]
  -> ReadInputs
  -> Map.Map Text (Expr Resolved)
  -> [Aeson.Value]
  -> Text
generateDecodeCheck _ _ _ _ [] = ""
generateDecodeCheck funName givenParams reads' defaults (firstPayload : morePayloads) =
  Text.unlines
    ( decodingPreamble givenParams reads' defaults firstPayload
      ++ [ "DECIDE `l4 batch --validate-only: the call a row makes` IS" ]
      ++ rowCall funName givenParams reads'.suppliedBinders
      ++ [ "" ] ++ decodedDirective "inputJson"
      ++ concat
           [ [ "", "DECIDE " <> name <> " IS " <> escapeAsL4String payload ] ++ decodedDirective name
           | (k, payload) <- zip [2 :: Int ..] morePayloads
           , let name = "`l4 batch --validate-only: the payload of row " <> Text.pack (show k) <> " of the chunk`" ] )

-- | The directive that decodes a payload and asks nothing more of it than
-- whether it decoded. The decoder builds the whole value, and refuses it, as it
-- is built, so this finds every refusal the run's decoder gives; the answer is
-- one word, so a time or memory limit is counted against the decoding and not
-- also against reading every cell of the record out, which a run does not do
-- unless its rule reads them (legalese/l4-ide#1559).
decodedDirective :: Text -> [Text]
decodedDirective payload =
  [ "#EVAL"
  , "  CONSIDER decodeArgs " <> payload
  , "    WHEN RIGHT args THEN TRUE"
  , "    OTHERWISE FALSE"
  ]

-- | Bind one read ASSUME to its field of the decoded row. Only the
-- @RIGHT@ branch is needed: the @#EVAL@ directive decodes the row first
-- and returns @NOTHING@ on a decode failure without ever forcing this
-- binding, so the missing @LEFT@ branch is unreachable — @\@nonexhaustive@
-- records that and keeps the checker quiet about it.
generateAssumeBinding :: (Text, Maybe (Type' Resolved)) -> Text
generateAssumeBinding (name, _) = Text.unlines
  [ "@nonexhaustive ASSUME " <> name <> ", bound from the input row"
  , quoteIdent name <> " MEANS"
  , "  CONSIDER decodeArgs inputJson"
  , "    WHEN RIGHT args THEN args's " <> quoteIdent name
  ]

-- | The record each row decodes into, one field per input. An input with a
-- default carries it as the field's TYPICALLY, which is what the decoder fills
-- an absent field from (and, with presumption hard, does not).
--
-- One field per line, each indented, with no separating commas. A leading
-- @, @ at column 1 after a field whose type is an application (@MAYBE
-- NUMBER@) does not parse ("incorrect indentation"), so a row for an export
-- with a @MAYBE@ input before another input used to fail every time.
generateInputRecord :: Map.Map Text (Expr Resolved) -> [(Text, Maybe (Type' Resolved))] -> Text
generateInputRecord defaults params = Text.unlines $
  ["DECLARE " <> requestRecordName <> " HAS"] ++
  map formatField params
  where
    formatField (name, mty) =
      let tyText      = maybe "A NUMBER" (bracketed . prettyLayout) mty
          typically   = maybe "" ((" TYPICALLY " <>) . prettyLayout) (Map.lookup name defaults)
      in "  " <> quoteIdent name <> " IS " <> tyText <> typically
    -- A type of more than one word is bracketed, as the service's wrapper
    -- brackets one ('Backend.MaybeLift.liftTypeToMaybe'): written with commas
    -- between fields, the comma that started the next field was read as one
    -- more of its arguments (@h IS Holding OF NUMBER@ then @, pad IS ...@ was a
    -- parse error).
    bracketed t
      | Text.any (== ' ') t = "(" <> t <> ")"
      | otherwise = t

generateDecoder :: Text
generateDecoder = Text.unlines
  [ "GIVEN jsn IS A STRING"
  , "GIVETH AN EITHER STRING " <> requestRecordName
  , "decodeArgs jsn MEANS JSONDECODE jsn"
  ]

generateJsonPayload :: Aeson.Value -> Text
generateJsonPayload json =
  "DECIDE inputJson IS " <> escapeAsL4String json

-- | Render a JSON value as an L4 string literal.
--
-- Delegates to the lexer's own 'showStringLit', which emits the Haskell
-- escapes that @Lexer.charLiteral@ reads back when the parser reads a string
-- literal. 'showStringLit' says of itself that it "isn't truly precise", so
-- the round trip is pinned by a test and not assumed: see "hands every payload
-- to the rule and back unchanged" in @jl4/tests-cli/Main.hs@.
--
-- A hand-rolled @"@-only replacement does not survive a payload that holds a
-- backslash, a tab or a line break. The lexer reads the backslash of each JSON
-- escape as the start of an escape of its own, so the rule decodes JSON that
-- is not the JSON that was sent, and the row still says success: @\\u0041@ (a
-- backslash and the text u0041) comes back as @A@, and a Windows path, a tab
-- or a line break comes back as null. Only a payload that holds @"@, or a
-- control character that JSON writes as @\\u0001@, which is no Haskell
-- escape, is loud: the wrapper fails to lex.
escapeAsL4String :: Aeson.Value -> Text
escapeAsL4String val =
  let jsonText = Text.Lazy.toStrict $ Text.Lazy.Encoding.decodeUtf8 $ Aeson.encode val
  in showStringLit jsonText

generateEvalDirective :: Text -> [(Text, Maybe (Type' Resolved))] -> [Text] -> Text
generateEvalDirective funName params binders = Text.unlines ("#EVAL" : rowCall funName params binders)

-- | The expression the real run evaluates for a row: decode it, and call the
-- export on what came out. The decoding check of @--validate-only@ writes it as
-- a definition that nothing evaluates, so that the file with this call is
-- checked as the real run checks it and a call that does not typecheck (an
-- ambiguous mixfix name, say) refuses every row, as it does there.
rowCall :: Text -> [(Text, Maybe (Type' Resolved))] -> [Text] -> [Text]
rowCall funName params binders =
  [ "  CONSIDER decodeArgs inputJson"
  , "    WHEN RIGHT args THEN JUST (" <> functionCall <> ")"
  , "    WHEN LEFT error THEN NOTHING"
  ]
  where
    functionCall
      | null binders = quoteIdent funName <> " " <> Text.unwords (map (mkArgAccess . fst) params)
      | otherwise =
          quoteIdent funName <> " WITH "
            <> Text.intercalate ", " [ quoteIdent name <> " IS " <> mkArgAccess name | name <- map fst params <> binders ]
    mkArgAccess name = "(args's " <> quoteIdent name <> ")"

-- | Quote an identifier in backticks when it isn't a plain identifier
-- (e.g. exported names and parameters written in natural language with
-- spaces), so the generated wrapper parses.
quoteIdent :: Text -> Text
quoteIdent name
  | isPlain   = name
  | otherwise = "`" <> name <> "`"
  where
    isPlain = case Text.uncons name of
      Just (c, _) -> isAlpha c && Text.all (\x -> isAlphaNum x || x == '_') name
      Nothing     -> False

extractParamsFromExport :: ExportedFunction -> [(Text, Maybe (Type' Resolved))]
extractParamsFromExport ef =
  [(p.paramName, p.paramType) | p <- ef.exportParams]

findExportFunction :: Maybe Text -> Module Resolved -> Either Text ExportedFunction
findExportFunction mName m =
  let exports = getExportedFunctions m
  in case mName of
       Just name ->
         case List.find (\e -> e.exportName == name) exports of
           Just ef -> Right ef
           Nothing -> Left $ "no @export function named '" <> name <> "' found"
       Nothing ->
         case getDefaultFunction m of
           Just ef -> Right ef
           Nothing -> case exports of
             (ef:_) -> Right ef
             []     -> Left "no @export functions found in module"
