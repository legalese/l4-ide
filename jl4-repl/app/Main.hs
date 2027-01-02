{-# LANGUAGE OverloadedStrings #-}
{-# LANGUAGE DuplicateRecordFields #-}
{-# LANGUAGE OverloadedRecordDot #-}

module Main where

import Control.Monad (forM, unless)
import Control.Monad.IO.Class (liftIO)
import qualified Data.ByteString.Char8 as BS8
import Data.IORef
import Data.List (nubBy, sortOn, isPrefixOf)
import Data.Maybe (catMaybes)
import Data.Text (Text)
import qualified Data.Text as Text
import qualified Data.Text.Encoding as Text.Encoding
import qualified Data.Text.IO as Text.IO
import Data.Time (UTCTime, getCurrentTime)
import Data.Time.Format (defaultTimeLocale, formatTime)
import Options.Applicative
import System.Console.Haskeline
import System.Directory (createDirectoryIfMissing, getCurrentDirectory, makeAbsolute)
import GHC.IO.Encoding (setLocaleEncoding, utf8)
import System.IO (hFlush, hIsEOF, hIsTerminalDevice, hSetEncoding, stdin, stdout, stderr)
import System.Info (os)
import System.FilePath (takeDirectory, takeBaseName)
import Text.Printf (printf)

import Development.IDE.Graph.Database (shakeRunDatabase)
import Language.LSP.Protocol.Types (toNormalizedFilePath, normalizedFilePathToUri, fromNormalizedUri, NormalizedUri)
import qualified Language.LSP.Protocol.Types as LSP
-- for 'syncStoreWithDisk', 'listedAsSpelled', 'loadNamed' and 'loadedFileFromDisk'
import Control.Concurrent.STM (atomically, modifyTVar', readTVarIO)
import Control.Exception (IOException, try)
import Data.Int (Int32)
import qualified Data.Text.Utf16.Rope.Mixed as Rope
import Language.LSP.VFS (VFS (..), VirtualFile (..))
import System.Directory (doesFileExist, listDirectory)
import System.FilePath (takeFileName)
import qualified L4.Import.ModuleNameCase as ModuleNameCase

import LSP.Logger (makeDefaultStderrRecorder, cmapWithPrio, cfilter, pretty, Recorder, WithPriority(..), Priority(..))
import L4.TypeCheck.Types (CheckError(..), CheckErrorWithContext(..))
import qualified LSP.Core.Shake as Shake
import qualified LSP.Core.FileStore as Store
import qualified LSP.L4.Rules as Rules
import qualified LSP.L4.Oneshot as Oneshot
import qualified LSP.L4.Viz.Ladder as LadderViz
import qualified LSP.L4.Viz.QueryPlan as LspQueryPlan
import qualified LSP.L4.Viz.VizExpr as VizExpr

import L4.EvaluateLazy (EvalConfig (..), EvalLimits(..), applyEvalLimits, skipLedgerDisplay, resolveEvalConfig, EvalDirectiveResult(..), EvalDirectiveValue(..), DatedDisplay (..), AssertionOutcome(..), ReductionOutcome(..), Refusal(..), defaultNotes, withNumberClock, prettyEvalException, prettyAssertionOutcome, prettyReductionOutcome, prettyUndetermined, prettyRefusal, prettyNotes)
import qualified L4.EvaluateLazy.GraphViz2 as GraphViz
import L4.EvaluateLazy.GraphVizOptions (defaultGraphVizOptions)
import L4.EvaluateLazy.Exceptions (maximumClosureApplications, maximumOpenObligations, maximumTracedClosureApplications)
import L4.TracePolicy (fullTracePolicy, replDefaultPolicy)
import L4.DirectiveFilter (filterIdeDirectives)
import L4.Refusal (declineMessage, planDecline)
import qualified L4.Print as Print
import qualified L4.Evaluate.ValueLazy as Lazy
import L4.Syntax (Module (..), Resolved, RawName (..), Unique, rawName, rawNameToText, getActual, Name (..), Decide (..), TopDecl (..), Section (..), AppForm (..))
import L4.Annotation (Anno_(..))
import L4.Parser.SrcSpan (SrcRange(..), SrcPos(..))
import L4.TypeCheck.Types (CheckEntity(..), EntityInfo)
import qualified Base.Map as Map
import qualified Data.Map.Strict as MapStrict

import qualified L4.Decision.QueryPlan as QP
import L4.Viz.MissingCases (missingCasesFrom)

-- | Command line options
data Options = Options
  { files   :: [FilePath]
  , verbose :: Bool
  , limits  :: EvalLimits
  }

optionsParser :: Parser Options
optionsParser = Options
  <$> many (strArgument (metavar "FILES..." <> help "L4 files to load"))
  <*> switch (long "verbose" <> short 'v' <> help "Verbose output")
  <*> limitsParser

-- | The limits on evaluation, with the flags and defaults of the @l4@
-- commands (ruled by Meng 2026-11-21, extending L2). A copy of
-- @L4.Cli.Common.evalLimitsParser@, kept in step with it by hand: the REPL
-- cannot import the @l4@ executable's modules, and the parser is kept out
-- of the libraries so that no library takes on optparse-applicative.
-- Here a time or memory stop ends the line that went over, not the session
-- (decided by Claude 2026-11-21, pending Meng's review: L2 extension, choice 1).
-- A @:trace@ or @:traceascii@ line has the lower work number of every
-- evaluation that collects a trace ('maximumTracedClosureApplications'; an
-- amendment, decided by Claude 2026-11-21, pending Meng's review).
limitsParser :: Parser EvalLimits
limitsParser = EvalLimits
  <$> optional (option countReader
        ( long "max-open"
        <> metavar "N|none"
        <> help ("Stop any one line's evaluation that has more than N obligations open at once, or joins more than N failures into one breach (default "
                 <> show maximumOpenObligations <> "; none: no limit)")
        ))
  <*> optional (option countReader
        ( long "max-steps"
        <> metavar "N|none"
        <> help ("Stop any one line's evaluation that takes more than N steps, counting each function applied and each contract handed the events (default "
                 <> show maximumClosureApplications <> ", and " <> show maximumTracedClosureApplications <> " for a :trace or :traceascii line, which keeps a record of every step; this sets both, and none removes both)")
        ))
  <*> optional (option positiveIntReader
        ( long "eval-timeout"
        <> metavar "SECONDS"
        <> help "Stop any one line's evaluation that runs longer than SECONDS of wall-clock time"
        ))
  <*> optional (option positiveIntReader
        ( long "max-eval-memory-mb"
        <> metavar "MB"
        <> help "Stop any one line's evaluation that allocates more than MB megabytes (every byte allocated, not only what is kept)"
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

optionsInfo :: ParserInfo Options
optionsInfo = info (helper <*> optionsParser)
  ( fullDesc
  <> progDesc "Interactive REPL for the L4 language"
  <> header "jl4-repl - L4 Read-Eval-Print Loop"
  )

-- | REPL state (uses Oneshot.Log for compatibility with LSP infrastructure)
data ReplState = ReplState
  { ideState   :: Shake.IdeState
  , loadedFile :: Maybe FilePath   -- The main loaded file
  , curDir     :: FilePath
  , evalConfig :: EvalConfig
  , recorder   :: Recorder (WithPriority Oneshot.Log)
  , evalCounter :: IORef Int       -- Counter for unique evaluation filenames
  , imports    :: IORef [Text]     -- Accumulated IMPORT statements
  , traceSink  :: IORef (Maybe TraceSink)
  , storeVersion :: IORef Int32    -- The last version 'syncStoreWithDisk' gave a file
  }

data TraceSink = TraceSink
  { sinkPrefix :: FilePath
  , sinkCounter :: IORef Int
  }

main :: IO ()
main = do
  -- UTF-8 everywhere, as `l4` does (jl4/app/L4/Cli/Main.hs): on Windows the
  -- locale encoding is the user's code page, so a trace saved with
  -- :tracefile lost its header. New handles take the locale encoding; the
  -- standard handles were opened before `main` and need setting one by one.
  -- haskeline reads a query and writes a reply in an encoding of its own:
  -- see `runRepl`.
  setLocaleEncoding utf8
  hSetEncoding stdin  utf8
  hSetEncoding stdout utf8
  hSetEncoding stderr utf8
  opts <- execParser optionsInfo
  curDir <- getCurrentDirectory
  -- REPL default: enable traces for exploration (TRACE-GRAPHVIZ-ARCHITECTURE.md)
  let tracePolicy = replDefaultPolicy defaultGraphVizOptions
  -- the counts on by default, and the flags; no run stop, so a stop ends
  -- only the line that went over (each line is evaluated as its own module)
  evalConfig <- skipLedgerDisplay . applyEvalLimits opts.limits <$> resolveEvalConfig Nothing tracePolicy
  baseRecorder <- cmapWithPrio pretty <$> makeDefaultStderrRecorder Nothing
  let recorder = if opts.verbose
                 then baseRecorder
                 else cfilter (\wp -> wp.priority >= Warning) baseRecorder

  putStrLn "L4 REPL v0.1"
  putStrLn "Type :help for help, :quit to exit"
  putStrLn ""

  -- Create IdeState
  state <- Shake.oneshotIdeState (cmapWithPrio Oneshot.ShakeLog recorder) curDir do
    Store.fileStoreRules (cmapWithPrio Oneshot.StoreLog recorder) (const $ pure False)
    Rules.jl4Rules evalConfig curDir (cmapWithPrio Oneshot.RulesLog recorder)

  -- Create counter for unique evaluation filenames
  counter <- newIORef (0 :: Int)
  -- Create mutable list for accumulated imports
  importsRef <- newIORef ([] :: [Text])
  traceSinkRef <- newIORef Nothing
  storeVersionRef <- newIORef (0 :: Int32)

  let replState = ReplState
        { ideState = state
        , loadedFile = Nothing
        , curDir = curDir
        , evalConfig = evalConfig
        , recorder = recorder
        , evalCounter = counter
        , imports = importsRef
        , traceSink = traceSinkRef
        , storeVersion = storeVersionRef
        }

  -- If files provided, load them first
  case opts.files of
    [] -> do
      putStrLn "No files loaded. Use :load <file> to load an L4 file."
      runRepl replState
    (f:_) -> do
      absPath <- makeAbsolute f
      putStrLn $ "Loading: " ++ absPath
      let newState = replState { loadedFile = Just absPath }
      -- Trigger initial type check
      loadResult <- loadFile newState absPath
      case loadResult of
        Left err -> do
          putStrLn $ "Error loading file: " ++ Text.unpack err
          runRepl newState
        Right _ -> do
          putStrLn "File loaded successfully."
          runRepl newState

-- | Completion function for tab completion
completeFunc :: ReplState -> CompletionFunc IO
completeFunc st = completeWord Nothing " \t" $ \word -> do
  -- Complete commands starting with :
  if ":" `isPrefixOf` word
    then do
      let commands = [":help", ":h", ":quit", ":q", ":load", ":l", ":reload", ":r",
                      ":reset", ":type", ":t", ":info", ":env", ":e", ":trace", ":tr",
                      ":traceascii", ":tra", ":import", ":i", ":imports", ":tracefile"]
          matches = filter (word `isPrefixOf`) commands
      pure $ map simpleCompletion matches
    else do
      -- Complete names from loaded file environment
      case st.loadedFile of
        Nothing -> pure []
        Just fp -> do
          let contextUri = normalizedFilePathToUri (toNormalizedFilePath fp)
          [mTc] <- shakeRunDatabase st.ideState.shakeDb [Shake.use Rules.SuccessfulTypeCheck contextUri]
          case mTc of
            Nothing -> pure []
            Just tc -> do
              let env = tc.environment
                  allNames = Map.keys env
                  nameTexts = map rawNameToText allNames
                  matches = filter (\n -> Text.pack word `Text.isPrefixOf` n) nameTexts
              pure $ map (simpleCompletion . Text.unpack) matches

-- | Run the REPL loop
runRepl :: ReplState -> IO ()
runRepl replState = do
  let settings = (defaultSettings :: Settings IO)
        { historyFile = Just ".jl4_history"
        , complete = completeFunc replState
        }
  fromConsole <- hIsTerminalDevice stdin
  toConsole <- hIsTerminalDevice stdout
  let write = writer toConsole
  runInputT settings (loop (reader fromConsole write) (write . (<> "\n")) replState)
  where
    -- On Windows haskeline writes to the console in Unicode, but to a pipe
    -- or a file in the console's code page, whatever the encoding of
    -- stdout, so a `↯` came out as `?`. There what is not for the console
    -- goes to stdout, which is UTF-8.
    writer :: Bool -> String -> InputT IO ()
    writer toConsole
      | os == "mingw32", not toConsole = \s -> liftIO (putStr s >> hFlush stdout)
      | otherwise = outputStr
    -- It reads a pipe or a file in that code page too, so a `§` came in as
    -- `┬º`. There a line that is not from the console is read as haskeline
    -- reads it, its bytes up to the newline after a prompt, and decoded as
    -- UTF-8, a byte that is not UTF-8 as U+FFFD.
    reader :: Bool -> (String -> InputT IO ()) -> String -> InputT IO (Maybe String)
    reader fromConsole write
      | os == "mingw32", not fromConsole = \prompt -> do
          liftIO (hFlush stdout)
          write prompt
          liftIO $ do
            eof <- hIsEOF stdin
            if eof
              then pure Nothing
              else Just . Text.unpack . Text.Encoding.decodeUtf8Lenient <$> BS8.hGetLine stdin
      | otherwise = getInputLine
    loop :: (String -> InputT IO (Maybe String)) -> (String -> InputT IO ()) -> ReplState -> InputT IO ()
    loop readInput say st = do
      minput <- readInput "jl4> "
      case minput of
        Nothing -> say "Goodbye!"
        Just input -> do
          -- A module that has already been loaded is found in the engine's
          -- virtual file system before any folder is looked at, so a rename or
          -- deletion of its file is not seen at the next line, whatever the
          -- folder listings say; ':load', ':reload' and ':reset' read it again
          -- (specs/todo/LIBRARY-RESOLUTION-SHADOW-SPEC.md, 11.7).
          (output, newState, shouldQuit) <- liftIO $ processInput st (Text.pack input)
          unless (Text.null output) $ say (Text.unpack output)
          if shouldQuit
            then say "Goodbye!"
            else loop readInput say newState

-- | @:load@ and @:l@: load the file named. When there is no file of that name
-- the REPL says so, and the file loaded before stays loaded (smucclaw/l4-ide#1099;
-- decided by Claude 2026-11-25, pending Meng's review). It used to end the
-- session.
loadNamed :: ReplState -> Text -> IO (Text, ReplState, Bool)
loadNamed st name = do
  absPath <- makeAbsolute (Text.unpack (Text.strip name))
  exists <- doesFileExist absPath
  if not exists
    then pure ("Error: " <> noFile absPath, st, False)
    else do
      let newState = st { loadedFile = Just absPath }
      result <- loadFile newState absPath
      case result of
        Left err -> pure ("Error: " <> err, newState, False)
        Right _ -> pure ("Loaded: " <> Text.pack absPath, newState, False)

-- | What the REPL says of a file it was asked to load that is not there, at
-- start-up, @:load@, @:reload@ and @:reset@ alike (decided by Claude
-- 2026-11-25, pending Meng's review).
noFile :: FilePath -> Text
noFile fp = "there is no file " <> Text.pack fp

-- | The loaded file's text from disk, for a line to be read against when the
-- store holds no copy of it, or nothing when it cannot be read: the file was
-- deleted since it was loaded, or was never there. Reading it used to end the
-- session (smucclaw/l4-ide#1099).
loadedFileFromDisk :: FilePath -> IO Text
loadedFileFromDisk fp = either (\ (_ :: IOException) -> "") id <$> try (Text.IO.readFile fp)

-- | Read the file @loaded@ into the store, and read again every file the store
-- has read from disk before, so that what is checked next is what is on disk
-- now (smucclaw/l4-ide#1099). @:load@, @:reload@ and @:reset@ do this, through
-- 'loadFile', before they check the file; a line of the REPL does not.
--
-- The store keeps the text of each file it has read in its virtual file system:
-- the file loaded here, and every module it imports, directly or not, which the
-- rules put there the first time they read it (@GetLexTokens@ in
-- "LSP.L4.Rules"). Whether a file there has changed is read from the version of
-- its entry alone (@GetModificationTime@, an early cutoff, in
-- "LSP.Core.FileStore"), and 'Shake.addVirtualFile' gives every entry version
-- 0, so a new text put there under the old version is never looked at, and
-- every result built from the old text stands. So here:
--
-- * an entry whose text is not the file's is given the file's text, under a
--   version that no entry has had before in this session, so that the cutoff
--   cannot mistake it for an older entry for the same file;
-- * an entry whose text is the file's is left as it is, version and all, so
--   that the store sees no change in that file;
-- * an entry whose file cannot be read is dropped, so that the rules look for
--   the file again and report what they find. The REPL's own module for each
--   line, which is not on disk, goes the same way, as nothing reads it again.
--   So does a module whose folder no longer lists it under the capitals it was
--   found by ('listedAsSpelled'), though it can still be read under them.
syncStoreWithDisk :: ReplState -> LSP.NormalizedFilePath -> IO ()
syncStoreWithDisk st loaded = do
  let var = st.ideState.shakeExtras.vfsVar
      loadedUri = normalizedFilePathToUri loaded
  VFS entries <- readTVarIO var
  let held = [ (uri, nfp, Just vf) | (uri, vf) <- MapStrict.toList entries, Just nfp <- [LSP.uriToNormalizedFilePath uri] ]
      toRead
        | MapStrict.member loadedUri entries = held
        | otherwise = (loadedUri, loaded, Nothing) : held
  changes <- traverse readAgain toRead
  atomically $ modifyTVar' var \(VFS m) ->
    VFS (foldr (\(uri, entry) -> MapStrict.alter (const entry) uri) m [ c | Just c <- changes ])
  where
    readAgain (uri, nfp, old) = do
      let path = LSP.fromNormalizedFilePath nfp
      onDisk <- try (Text.IO.readFile path)
      listed <- if uri == normalizedFilePathToUri loaded then pure True else listedAsSpelled path
      case (onDisk, old) of
        (Left (_ :: IOException), _) -> pure (Just (uri, Nothing))
        _ | not listed -> pure (Just (uri, Nothing))
        (Right text, Just (VirtualFile _ _ rope)) | text == Rope.toText rope -> pure Nothing
        (Right text, _) -> do
          version <- atomicModifyIORef' st.storeVersion (\n -> (n + 1, n + 1))
          pure (Just (uri, Just (VirtualFile version 0 (Rope.fromText text))))

-- | Whether the folder of @path@ lists its file under the capitals @path@ has.
-- On a disk that ignores capitals, as macOS and Windows disks do by default, a
-- file renamed from @lib.l4@ to @Lib.l4@ can still be read as @lib.l4@, but an
-- @IMPORT lib@ no longer finds it: the import ladder asks the folder's listing
-- too ('ModuleNameCase.classifyIn', in "LSP.L4.Rules"), and this asks it
-- the same way. A name the folder lists in another Unicode form, as HFS+ does,
-- still counts as listed, and so does a folder that cannot be listed.
listedAsSpelled :: FilePath -> IO Bool
listedAsSpelled path = do
  listing <- try (listDirectory (takeDirectory path))
  pure $ case listing of
    Left (_ :: IOException) -> True
    Right entries -> case ModuleNameCase.classifyEntry entries (takeFileName path) of
      ModuleNameCase.CaseVariantEntries _ -> False
      _ -> True

-- | Load a file and trigger type checking
loadFile :: ReplState -> FilePath -> IO (Either Text ())
loadFile st fp = do
  let nfp = toNormalizedFilePath fp
      uri = normalizedFilePathToUri nfp
  -- Read the file into the store, and every file the store has read before
  -- again, from disk (smucclaw/l4-ide#1099)
  syncStoreWithDisk st nfp
  -- A file that is not there is said to be gone, not to have failed its check
  exists <- doesFileExist fp
  if exists then checkLoadedFile st uri else pure (Left (noFile fp))

-- | Check the file just read into the store, for 'loadFile'
checkLoadedFile :: ReplState -> NormalizedUri -> IO (Either Text ())
checkLoadedFile st uri = do
  -- Trigger type check
  [mtc] <- shakeRunDatabase st.ideState.shakeDb [Shake.use Rules.SuccessfulTypeCheck uri]
  case mtc of
    Just tc | tc.success, not tc.importsEvaluable -> Left <$> fileImportsHaveErrors st uri
    Just tc | tc.success -> pure (Right ())
    Just _tc -> pure (Left "Type checking failed (see diagnostics above)")
    Nothing -> pure (Left "Failed to type check file")

-- | What the REPL says, on loading a file and instead of evaluating a line, when
-- a module the file imports, directly or not, has errors: nothing is evaluated
-- then, as nothing is in a file with errors of its own (smucclaw/l4-ide#1025,
-- 'Rules.evaluable'). It names the module, or modules, and what is wrong with
-- each, and for one that @:import@ added, says that @:reset@ removes it.
fileImportsHaveErrors :: ReplState -> NormalizedUri -> IO Text
fileImportsHaveErrors st uri = brokenImports st uri >>= \case
  [] -> pure importsHaveErrors
  broken -> pure $
    "This file imports " <> describeBroken (map snd broken) <> ", so nothing is evaluated; `l4 check` on the file shows the errors."

-- | The same, for a line of the REPL whose own imports have errors. When the
-- loaded file is evaluable, a broken module came in through @:import@: the
-- line's file begins with what @:import@ added, one IMPORT a line, so an
-- import written on one of those lines is one that @:import@ added.
lineImportsHaveErrors :: ReplState -> FilePath -> NormalizedUri -> IO Text
lineImportsHaveErrors st contextFile lineUri = do
  let contextUri = normalizedFilePathToUri (toNormalizedFilePath contextFile)
  [mTc] <- shakeRunDatabase st.ideState.shakeDb [Shake.use Rules.SuccessfulTypeCheck contextUri]
  case mTc of
    Just tc | Rules.evaluable tc -> do
      added <- length <$> readIORef st.imports
      broken <- brokenImports st lineUri
      let fromImport imp = maybe False (\r -> r.start.line <= added) imp.importRange
      pure $ case [b | (imp, b) <- broken, fromImport imp] of
        [] -> importsHaveErrors
        fromImports ->
          "`:import` added " <> describeBroken fromImports <> ", so nothing is evaluated;"
            <> " `:imports` lists what `:import` added, and `:reset` removes it."
    _ -> fileImportsHaveErrors st contextUri

-- | The modules a file imports directly that stop it being evaluated, each with
-- its name and what is wrong with it, as the error on its IMPORT says.
brokenImports :: ReplState -> NormalizedUri -> IO [(Rules.ImportResult, (Text, Text))]
brokenImports st uri = do
  [found] <- shakeRunDatabase st.ideState.shakeDb [problems]
  pure (nubBy (\a b -> snd a == snd b) found)
  where
    problems = do
      deps <- maybe [] id <$> Shake.use Rules.GetTypeCheckDependencies uri
      fmap catMaybes $ forM deps \(imp, mTc) ->
        fmap (\why -> (imp, (rawNameToText (rawName imp.importName), why))) <$> problem imp mTc
    problem imp = \case
      Nothing -> Just . maybe "could not be checked" ringWords <$> Rules.firstImportCycleFrom imp.moduleUri
      Just tc
        | not tc.success -> pure (Just "has errors")
        | not tc.importsEvaluable -> pure (Just "imports a module with errors")
        | otherwise -> pure Nothing
    -- as the IMPORT's own error names a ring: by its files, the first repeated
    -- at the end
    ringWords ring = "is in a ring of imports: " <> Text.intercalate " -> " (map fileName ring)
    fileName u = Text.takeWhileEnd (/= '/') (fromNormalizedUri u).getUri

-- | The modules, each with what is wrong with it, as a list in words.
describeBroken :: [(Text, Text)] -> Text
describeBroken = inWords . map (\(name, why) -> "`" <> name <> "`, which " <> why)
  where
    inWords = \case
      [] -> ""
      [one] -> one
      [one, two] -> one <> ", and " <> two
      one : rest -> one <> ", " <> inWords rest

-- | The words for when no module can be named.
importsHaveErrors :: Text
importsHaveErrors = "A module this file imports has errors, so nothing is evaluated; `l4 check` on the file shows them."

-- | Say that the REPL's in-memory file @replNfp@ stands in for the loaded file
-- @contextFile@, whose text it copies, so that an IMPORT of the loaded file's own
-- name under other capitals is still told that a module cannot import itself
-- (smucclaw/l4-ide#1080).
standInFor :: ReplState -> LSP.NormalizedFilePath -> FilePath -> IO ()
standInFor st replNfp contextFile = do
  Rules.ImporterStandIns ref <- Shake.getIdeGlobalState st.ideState
  atomicModifyIORef' ref (\ m -> (MapStrict.insert replNfp (toNormalizedFilePath contextFile) m, ()))

-- | Process a single REPL input
processInput :: ReplState -> Text -> IO (Text, ReplState, Bool)
processInput st input
  | Text.null stripped = pure ("", st, False)
  | ":quit" `Text.isPrefixOf` stripped = pure ("", st, True)
  | ":q" == stripped = pure ("", st, True)
  | ":help" `Text.isPrefixOf` stripped = pure (helpText, st, False)
  | ":h" == stripped = pure (helpText, st, False)
  | ":decides" == stripped = do
      case st.loadedFile of
        Nothing -> pure ("No file loaded. Use :load <file> first.", st, False)
        Just fp -> do
          msg <- listDecides st fp
          pure (msg, st, False)
  | ":queryplan" == stripped || ":qp" == stripped = do
      case st.loadedFile of
        Nothing -> pure ("No file loaded. Use :load <file> first.", st, False)
        Just fp -> do
          msg <- queryPlanCommand st fp ""
          pure (msg, st, False)
  | ":queryplan " `Text.isPrefixOf` stripped = do
      case st.loadedFile of
        Nothing -> pure ("No file loaded. Use :load <file> first.", st, False)
        Just fp -> do
          let args = Text.strip (Text.drop 10 stripped)
          msg <- queryPlanCommand st fp args
          pure (msg, st, False)
  | ":qp " `Text.isPrefixOf` stripped = do
      case st.loadedFile of
        Nothing -> pure ("No file loaded. Use :load <file> first.", st, False)
        Just fp -> do
          let args = Text.strip (Text.drop 4 stripped)
          msg <- queryPlanCommand st fp args
          pure (msg, st, False)
  | ":tracefile" == stripped =
      pure ("Usage: :tracefile <path|off>", st, False)
  | ":tracefile " `Text.isPrefixOf` stripped = do
      let arg = Text.strip $ Text.drop (Text.length (":tracefile " :: Text)) stripped
      msg <- configureTraceSink st arg
      pure (msg, st, False)
  | ":load " `Text.isPrefixOf` stripped = loadNamed st (Text.drop 6 stripped)
  | ":l " `Text.isPrefixOf` stripped = loadNamed st (Text.drop 3 stripped)
  | ":reload" `Text.isPrefixOf` stripped || ":r" == stripped = do
      case st.loadedFile of
        Nothing -> pure ("No file loaded", st, False)
        Just fp -> do
          result <- loadFile st fp
          case result of
            Left err -> pure ("Error reloading: " <> err, st, False)
            Right _ -> pure ("Reloaded: " <> Text.pack fp, st, False)
  | ":type " `Text.isPrefixOf` stripped = do
      let expr = Text.strip $ Text.drop 6 stripped
      case st.loadedFile of
        Nothing -> pure ("No file loaded. Use :load <file> first.", st, False)
        Just fp -> do
          result <- getExpressionType st fp expr
          pure (result, st, False)
  | ":t " `Text.isPrefixOf` stripped = do
      let expr = Text.strip $ Text.drop 3 stripped
      case st.loadedFile of
        Nothing -> pure ("No file loaded. Use :load <file> first.", st, False)
        Just fp -> do
          result <- getExpressionType st fp expr
          pure (result, st, False)
  | ":trace " `Text.isPrefixOf` stripped = do
      let expr = Text.strip $ Text.drop 7 stripped
      case st.loadedFile of
        Nothing -> pure ("No file loaded. Use :load <file> first.", st, False)
        Just fp -> do
          result <- evalWithTrace st fp expr
          pure (result, st, False)
  | ":tr " `Text.isPrefixOf` stripped = do
      let expr = Text.strip $ Text.drop 4 stripped
      case st.loadedFile of
        Nothing -> pure ("No file loaded. Use :load <file> first.", st, False)
        Just fp -> do
          result <- evalWithTrace st fp expr
          pure (result, st, False)
  | ":traceascii " `Text.isPrefixOf` stripped = do
      let expr = Text.strip $ Text.drop 12 stripped
      case st.loadedFile of
        Nothing -> pure ("No file loaded. Use :load <file> first.", st, False)
        Just fp -> do
          result <- evalWithTraceAscii st fp expr
          pure (result, st, False)
  | ":tra " `Text.isPrefixOf` stripped = do
      let expr = Text.strip $ Text.drop 5 stripped
      case st.loadedFile of
        Nothing -> pure ("No file loaded. Use :load <file> first.", st, False)
        Just fp -> do
          result <- evalWithTraceAscii st fp expr
          pure (result, st, False)
  | ":import " `Text.isPrefixOf` stripped = do
      -- :import <lib> is shorthand for IMPORT <lib>
      let lib = Text.strip $ Text.drop 8 stripped
      addImport st ("IMPORT " <> lib)
  | ":i " `Text.isPrefixOf` stripped = do
      -- :i <lib> is shorthand for :import
      let lib = Text.strip $ Text.drop 3 stripped
      addImport st ("IMPORT " <> lib)
  | ":imports" `Text.isPrefixOf` stripped = do
      -- Show current imports
      currentImports <- readIORef st.imports
      if null currentImports
        then pure ("No imports.", st, False)
        else pure (Text.unlines currentImports, st, False)
  | ":info " `Text.isPrefixOf` stripped = do
      let nameText = Text.strip $ Text.drop 6 stripped
      case st.loadedFile of
        Nothing -> pure ("No file loaded. Use :load <file> first.", st, False)
        Just fp -> do
          result <- getNameInfo st fp nameText
          pure (result, st, False)
  | ":env" `Text.isPrefixOf` stripped || ":e" == stripped = do
      case st.loadedFile of
        Nothing -> pure ("No file loaded. Use :load <file> first.", st, False)
        Just fp -> do
          result <- listEnvironment st fp
          pure (result, st, False)
  | ":reset" `Text.isPrefixOf` stripped = do
      -- Reset by reloading all files and clearing imports
      writeIORef st.imports []
      case st.loadedFile of
        Nothing -> pure ("REPL reset. No files loaded.", st, False)
        Just fp -> do
          result <- loadFile st fp
          case result of
            Left err -> pure ("Error reloading: " <> err, st, False)
            Right _ -> pure ("REPL reset. Reloaded: " <> Text.pack fp, st, False)
  | ":" `Text.isPrefixOf` stripped =
      pure ("Unknown command: " <> stripped, st, False)
  | "IMPORT " `Text.isPrefixOf` stripped = do
      -- Handle literal IMPORT statement
      addImport st stripped
  | otherwise = do
      -- Evaluate expression
      case st.loadedFile of
        Nothing -> pure ("No file loaded. Use :load <file> first.", st, False)
        Just fp -> do
          result <- evalExpression st fp stripped
          pure (result, st, False)
  where
    stripped = Text.strip input

-- | Extract Decide declarations from a resolved module.
decidesInModule :: Module Resolved -> [(Text, Decide Resolved)]
decidesInModule (MkModule _ _ sect) = goSection sect
 where
  goSection (MkSection _ _ _ _ decls) =
    decls >>= goTopDecl

  goTopDecl = \case
    Decide _ dec ->
      let (MkDecide _ _ (MkAppForm _ n _ _) _) = dec
          nm = rawNameToText (rawName (getActual n))
       in [(nm, dec)]
    Section _ s -> goSection s
    _ -> []

-- | Get successful typecheck result for a file, or an error message.
getTcForFile :: ReplState -> FilePath -> IO (Either Text Rules.TypeCheckResult)
getTcForFile st fp = do
  let contextUri = normalizedFilePathToUri (toNormalizedFilePath fp)
  [mTc] <- shakeRunDatabase st.ideState.shakeDb [Shake.use Rules.SuccessfulTypeCheck contextUri]
  case mTc of
    Nothing -> pure (Left "Failed to type check file")
    Just tc | not tc.success -> pure (Left "Type checking failed (see diagnostics above)")
    Just tc -> pure (Right tc)

listDecides :: ReplState -> FilePath -> IO Text
listDecides st fp = do
  getTcForFile st fp >>= \case
    Left e -> pure e
    Right tc ->
      let decides = decidesInModule tc.module'
       in
        if null decides
          then pure "No DECIDE declarations found."
          else
            pure $
              Text.unlines
                ( ["DECIDE declarations:"]
                    <> ["  " <> nm | (nm, _) <- decides]
                )

parseBoolText :: Text -> Maybe Bool
parseBoolText t =
  case Text.toLower (Text.strip t) of
    "true" -> Just True
    "t" -> Just True
    "yes" -> Just True
    "y" -> Just True
    "1" -> Just True
    "false" -> Just False
    "f" -> Just False
    "no" -> Just False
    "n" -> Just False
    "0" -> Just False
    _ -> Nothing

parseBindings :: [Text] -> Either Text [(Text, Bool)]
parseBindings toks =
  sequence
    [ case Text.breakOn "=" tok of
        (k, v0)
          | Text.null v0 ->
              Left ("Expected binding of form key=true|false, got: " <> tok)
          | otherwise ->
              let v = Text.drop 1 v0
               in case parseBoolText v of
                    Nothing -> Left ("Expected boolean value for " <> k <> ", got: " <> v)
                    Just b -> Right (Text.strip k, b)
    | tok <- toks
    ]

queryPlanCommand :: ReplState -> FilePath -> Text -> IO Text
queryPlanCommand st fp argText = do
  getTcForFile st fp >>= \case
    Left e -> pure e
    Right tc -> do
      let tokens = filter (not . Text.null) (Text.words argText)
      let (mFun, bindingToks) =
            case tokens of
              [] -> (Nothing, [])
              (x : xs) ->
                if Text.isInfixOf "=" x then (Nothing, tokens) else (Just x, xs)

      let decides = decidesInModule tc.module'
      let selected =
            case mFun of
              Nothing ->
                case decides of
                  [(nm, dec)] -> Right (nm, dec)
                  [] -> Left "No DECIDE declarations found. Use :load on a file with DECIDE."
                  _ ->
                    Left $
                      "Multiple DECIDEs found; specify one: "
                        <> Text.intercalate ", " (map fst decides)
              Just nm ->
                case lookup nm decides of
                  Nothing ->
                    Left $
                      "No DECIDE named " <> nm <> ". Available: "
                        <> Text.intercalate ", " (map fst decides)
                  Just dec -> Right (nm, dec)

      bindings <- case parseBindings bindingToks of
        Left err -> pure (Left err)
        Right bs -> pure (Right bs)

      case (selected, bindings) of
        (Left err, _) -> pure err
        (_, Left err) -> pure err
        -- A rule that may refuse to answer gets no plan, whatever the inputs
        -- given: the decline, read from what the rule and the definitions it
        -- calls are written to do, through every module it imports, says why.
        -- QUESTIONS, option A, accepted by Meng 2026-12-26.
        (Right (_, decide), Right _)
          | Just declined <- planDecline (tc.module' : map (.module') (Rules.transitiveDependencies tc)) decide ->
              pure (declineMessage declined)
        (Right (funName, decide), Right flattenedLabelBindings) -> do
          let contextUri = normalizedFilePathToUri (toNormalizedFilePath fp)
          let verDocId =
                LSP.VersionedTextDocumentIdentifier
                  { _uri = fromNormalizedUri contextUri
                  , _version = 1
                  }
          let vizCfg =
                LadderViz.withMissingCases (missingCasesFrom tc.infos) $
                  LadderViz.mkVizConfig verDocId tc.module' tc.substitution False
          case LadderViz.doVisualize decide vizCfg of
            Left vizErr -> pure (LadderViz.prettyPrintVizError vizErr)
            Right (ladderInfo, vizState) -> do
              let VizExpr.MkRenderAsLadderInfo{funDecl = VizExpr.MkFunDecl{params}} = ladderInfo
              let paramsByUnique =
                    MapStrict.fromList
                      [ (u, l)
                      | VizExpr.MkName{unique = u, label = l} <- params
                      ]
              pure $
                maybe (QP.tooLargeMessage funName) renderQueryPlan $
                  LspQueryPlan.queryPlanWithin funName paramsByUnique ladderInfo vizState flattenedLabelBindings

renderQueryPlan :: QP.QueryPlanResponse -> Text
renderQueryPlan qp =
  let
    detTxt = case qp.determined of
      Nothing -> "Unknown"
      Just True -> "True"
      Just False -> "False"

    nextAskTxt =
      case qp.asks of
        [] -> "next: (none)"
        (a : _) -> "next: " <> a.label

    atomLine a =
      "  - "
        <> Text.pack (show a.unique)
        <> " "
        <> a.label
        <> " (atomId="
        <> a.atomId
        <> ")"

    topAsks = take 12 qp.asks
    askLine a =
      "  - "
        <> a.label
        <> " (score="
        <> Text.pack (printf "%.3f" a.score)
        <> ", atoms="
        <> Text.pack (show (length a.atoms))
        <> ")"

    topInputs = take 12 qp.inputs
    inputLine i =
      "  - "
        <> i.inputLabel
        <> " (score="
        <> Text.pack (printf "%.3f" i.score)
        <> ", atoms="
        <> Text.pack (show (length i.atoms))
        <> ")"
   in
    Text.unlines $
      [ "determined: " <> detTxt ]
      <> [ "stops: " <> Text.intercalate "; " r.reasons | Just r <- [qp.refusal] ]
      <>
      [ nextAskTxt
      , "stillNeeded atoms: " <> Text.pack (show (length qp.stillNeeded))
      ]
        <> map atomLine (take 12 qp.stillNeeded)
        <> [ ""
           , "inputs (top): " <> Text.pack (show (length topInputs)) <> " of " <> Text.pack (show (length qp.inputs))
           ]
        <> map inputLine topInputs
        <> [ ""
           , "asks (top): " <> Text.pack (show (length topAsks)) <> " of " <> Text.pack (show (length qp.asks))
           ]
        <> map askLine topAsks

-- | Add an import statement to the session
addImport :: ReplState -> Text -> IO (Text, ReplState, Bool)
addImport st importStmt = do
  currentImports <- readIORef st.imports
  if importStmt `elem` currentImports
    then pure ("Already imported: " <> importStmt, st, False)
    else do
      writeIORef st.imports (currentImports ++ [importStmt])
      pure ("Added: " <> importStmt, st, False)

-- | Get the preamble of import statements for virtual files
getImportPreamble :: ReplState -> IO Text
getImportPreamble st = do
  currentImports <- readIORef st.imports
  pure $ if null currentImports
         then ""
         else Text.unlines currentImports <> "\n"

-- | A line of the REPL is not evaluated while the loaded file is not, because a
-- module it imports has errors. The line's own check is not enough to say so:
-- the line's file is written to the directory the REPL was started in, where
-- the loaded file's IMPORTs may find no module, and an IMPORT that finds no
-- module does not stop evaluation. A loaded file with errors of its own, and
-- no import with errors, is left to the line's check, which reports them,
-- since the line's file holds the loaded file's text. One with an import
-- with errors as well is refused: a file on a ring of imports is one, and
-- its only error may be the one on its IMPORT, which the line's file, so
-- placed, does not have.
loadedFileRefusal :: ReplState -> FilePath -> IO (Maybe Text)
loadedFileRefusal st contextFile = do
  let contextUri = normalizedFilePathToUri (toNormalizedFilePath contextFile)
  [mTc] <- shakeRunDatabase st.ideState.shakeDb [Shake.use Rules.SuccessfulTypeCheck contextUri]
  case mTc of
    Just tc
      | Rules.evaluable tc -> pure Nothing
      | otherwise -> Just <$> fileImportsHaveErrors st contextUri
    Nothing -> brokenImports st contextUri >>= \case
      [] -> pure Nothing
      _ -> Just <$> fileImportsHaveErrors st contextUri

-- | Evaluate an expression in the context of a loaded file
evalExpression :: ReplState -> FilePath -> Text -> IO Text
evalExpression st contextFile exprText = do
  -- Get unique counter for this evaluation
  evalNum <- atomicModifyIORef' st.evalCounter (\n -> (n + 1, n))
  
  -- The expression might be:
  -- 1. A bare expression like "1 + 2" or "foo"
  -- 2. A directive like "#EVAL 1 + 2" or "#CHECK foo"
  let actualExpr = if any (`Text.isPrefixOf` exprText) ["#EVAL", "#CHECK", "#ASSERT", "#EVALTRACE"]
                   then exprText
                   else "#EVAL " <> exprText

  -- Get any accumulated imports
  importPreamble <- getImportPreamble st
  
  -- Get filtered source from typechecked module (AST-level filtering)
  let contextUri = normalizedFilePathToUri (toNormalizedFilePath contextFile)
  [mTc] <- shakeRunDatabase st.ideState.shakeDb [Shake.use Rules.SuccessfulTypeCheck contextUri]
  originalContent <- case mTc of
    Just tc -> pure $ Print.prettyLayout (filterIdeDirectives (Print.restoreMixfixPatterns tc.mixfixRegistry tc.module'))
    Nothing -> do
      -- Fallback to raw text if typecheck failed
      mContent <- Shake.getVirtualFileText st.ideState contextUri
      case mContent of
        Just content -> pure content
        Nothing -> loadedFileFromDisk contextFile
  let replContent = importPreamble <> originalContent <> "\n\n-- REPL expression " <> Text.pack (show evalNum) <> "\n" <> actualExpr <> "\n"
  
  -- Create a unique virtual file for REPL evaluation
  let replPath = st.curDir <> "/.repl_eval_" <> show evalNum <> ".l4"
      replNfp = toNormalizedFilePath replPath
      replUri = normalizedFilePathToUri replNfp

  -- Add the virtual file
  standInFor st replNfp contextFile
  _ <- shakeRunDatabase st.ideState.shakeDb [Shake.addVirtualFile replNfp replContent]

  -- Type check and evaluate
  [mtc] <- shakeRunDatabase st.ideState.shakeDb [Shake.use Rules.SuccessfulTypeCheck replUri]
  refusal <- loadedFileRefusal st contextFile
  case mtc of
    _ | Just why <- refusal -> pure why
    Nothing -> pure "Failed to type check expression"
    Just tc | not tc.success -> do
      -- Extract error messages
      let errors = tc.infos
      pure $ "Type error:\n" <> Text.unlines (map (Text.pack . show) $ take 3 errors)
    Just tc | not tc.importsEvaluable -> lineImportsHaveErrors st contextFile replUri
    Just _tc -> do
      -- Get evaluation results
      [meval] <- shakeRunDatabase st.ideState.shakeDb [Shake.use Rules.EvaluateLazy replUri]
      case meval of
        Nothing -> pure "Evaluation failed"
        Just [] -> 
          if "#CHECK" `Text.isPrefixOf` exprText
          then pure "#CHECK is for type-checking only (reports inferred type in IDE). Use #ASSERT for runtime checks."
          else pure "(no result)"
        Just results -> pure $ formatResults results

-- | Configure trace sink for saving DOT files
configureTraceSink :: ReplState -> Text -> IO Text
configureTraceSink st argInput = do
  let trimmed = Text.strip argInput
  if Text.null trimmed
    then pure "Usage: :tracefile <path|off>"
    else if Text.toLower trimmed == "off"
      then do
        writeIORef st.traceSink Nothing
        pure "Trace output will be printed to stdout."
      else do
        let rawPath = Text.unpack trimmed
        absPath <- makeAbsolute rawPath
        createDirectoryIfMissing True (takeDirectory absPath)
        counterRef <- newIORef 1
        writeIORef st.traceSink (Just TraceSink {sinkPrefix = absPath, sinkCounter = counterRef})
        pure $ "Trace output will be saved to " <> Text.pack absPath <> "-NN.dot"

-- | Format evaluation results for display
formatResults :: [EvalDirectiveResult] -> Text
formatResults results = Text.unlines $ map formatResult results

-- The run's notes (an early act, R-X6; an empty window) and the @TYPICALLY@
-- defaults it took (W11) follow the value, one @NOTE:@ line each, as they do in
-- every other renderer; nothing when there are none. The REPL collects a trace
-- for every directive and shows none here, so it says every default, as for a
-- directive with no trace ('defaultNotes' leaves out the ones a trace shows).
formatResult :: EvalDirectiveResult -> Text
formatResult (MkEvalDirectiveResult _range res _trace _ledger ns presumed _ dated) = (<> prettyNotes (ns <> defaultNotes Nothing presumed)) case res of
  Assertion Holds            -> "True (assertion passed)"
  Assertion Fails            -> "False (assertion failed)"
  Assertion a@(FailsBecause _) -> "False (" <> prettyAssertionOutcome a <> ")"
  -- A refusal is not an error: the model declined to answer and said why.
  Assertion (Refused r)      -> refusedReply r
  Assertion a@(Errored _)    -> "Error: " <> prettyAssertionOutcome a
  -- as the Stuck it used to be (UNKNOWN-EVALUATION-SPEC §4.7.4)
  Assertion a@(Undetermined _) -> "Error: " <> prettyAssertionOutcome a
  Reduction (Reduced nf)     -> datedLayout dated nf
  Reduction (ReducedRefused r) -> refusedReply r
  Reduction (ReducedErrored err) -> "Error: " <> Text.unlines (prettyEvalException err)
  Reduction o@(ReducedUndetermined _) -> "Error: " <> prettyReductionOutcome o

-- | "Refused: " and the reason, every further line of a reason that runs over
-- several lines standing under its first.
refusedReply :: Refusal -> Text
refusedReply r =
  prefix <> Text.intercalate ("\n" <> Text.map (const ' ') prefix) (Text.splitOn "\n" r.message)
  where
    prefix = "Refused: "

-- | Evaluate an expression and show its GraphViz trace
evalWithTrace :: ReplState -> FilePath -> Text -> IO Text
evalWithTrace st contextFile exprText = do
  -- Get unique counter
  evalNum <- atomicModifyIORef' st.evalCounter (\n -> (n + 1, n))
  
  -- Build directive (use #EVALTRACE for explicit tracing)
  let actualExpr = if any (`Text.isPrefixOf` exprText) ["#EVAL", "#EVALTRACE", "#CHECK", "#ASSERT"]
                   then exprText
                   else "#EVALTRACE " <> exprText
  
  -- Get imports
  importPreamble <- getImportPreamble st
  
  -- Get filtered source
  let contextUri = normalizedFilePathToUri (toNormalizedFilePath contextFile)
  [mTc] <- shakeRunDatabase st.ideState.shakeDb [Shake.use Rules.SuccessfulTypeCheck contextUri]
  originalContent <- case mTc of
    Just tc -> pure $ Print.prettyLayout (filterIdeDirectives (Print.restoreMixfixPatterns tc.mixfixRegistry tc.module'))
    Nothing -> do
      mContent <- Shake.getVirtualFileText st.ideState contextUri
      case mContent of
        Just content -> pure content
        Nothing -> loadedFileFromDisk contextFile
  
  let replContent = importPreamble <> originalContent <> "\n\n-- REPL trace " <> Text.pack (show evalNum) <> "\n" <> actualExpr <> "\n"
  
  -- Create virtual file
  let replPath = st.curDir <> "/.repl_trace_" <> show evalNum <> ".l4"
      replNfp = toNormalizedFilePath replPath
      replUri = normalizedFilePathToUri replNfp
  
  standInFor st replNfp contextFile
  _ <- shakeRunDatabase st.ideState.shakeDb [Shake.addVirtualFile replNfp replContent]
  
  -- Type check and evaluate
  [mtc] <- shakeRunDatabase st.ideState.shakeDb [Shake.use Rules.SuccessfulTypeCheck replUri]
  refusal <- loadedFileRefusal st contextFile
  case mtc of
    _ | Just why <- refusal -> pure why
    Nothing -> pure "Failed to type check expression"
    Just tc | not tc.success -> do
      let errors = tc.infos
      pure $ "Type error:\n" <> Text.unlines (map (Text.pack . show) $ take 3 errors)
    Just tc | not tc.importsEvaluable -> lineImportsHaveErrors st contextFile replUri
    Just tc -> do
      -- Get evaluation results WITH trace
      meval <- traceLine st replUri tc
      case meval of
        Nothing -> pure "Evaluation failed"
        Just [] -> pure "(no result)"
        Just results -> formatTraceResults st exprText actualExpr tc.module' results

-- | Evaluate an expression and show its ASCII trace
evalWithTraceAscii :: ReplState -> FilePath -> Text -> IO Text
evalWithTraceAscii st contextFile exprText = do
  -- Get unique counter
  evalNum <- atomicModifyIORef' st.evalCounter (\n -> (n + 1, n))

  -- Build directive (use #EVALTRACE for explicit tracing)
  let actualExpr = if any (`Text.isPrefixOf` exprText) ["#EVAL", "#EVALTRACE", "#CHECK", "#ASSERT"]
                   then exprText
                   else "#EVALTRACE " <> exprText

  -- Get imports
  importPreamble <- getImportPreamble st

  -- Get filtered source
  let contextUri = normalizedFilePathToUri (toNormalizedFilePath contextFile)
  [mTc] <- shakeRunDatabase st.ideState.shakeDb [Shake.use Rules.SuccessfulTypeCheck contextUri]
  originalContent <- case mTc of
    Just tc -> pure $ Print.prettyLayout (filterIdeDirectives (Print.restoreMixfixPatterns tc.mixfixRegistry tc.module'))
    Nothing -> do
      mContent <- Shake.getVirtualFileText st.ideState contextUri
      case mContent of
        Just content -> pure content
        Nothing -> loadedFileFromDisk contextFile

  let replContent = importPreamble <> originalContent <> "\n\n-- REPL trace " <> Text.pack (show evalNum) <> "\n" <> actualExpr <> "\n"

  -- Create virtual file
  let replPath = st.curDir <> "/.repl_trace_ascii_" <> show evalNum <> ".l4"
      replNfp = toNormalizedFilePath replPath
      replUri = normalizedFilePathToUri replNfp

  standInFor st replNfp contextFile
  _ <- shakeRunDatabase st.ideState.shakeDb [Shake.addVirtualFile replNfp replContent]

  -- Type check and evaluate
  [mtc] <- shakeRunDatabase st.ideState.shakeDb [Shake.use Rules.SuccessfulTypeCheck replUri]
  refusal <- loadedFileRefusal st contextFile
  case mtc of
    _ | Just why <- refusal -> pure why
    Nothing -> pure "Failed to type check expression"
    Just tc | not tc.success -> do
      let errors = tc.infos
      pure $ "Type error:\n" <> Text.unlines (map (Text.pack . show) $ take 3 errors)
    Just tc | not tc.importsEvaluable -> lineImportsHaveErrors st contextFile replUri
    Just tc -> do
      -- Get evaluation results WITH trace
      meval <- traceLine st replUri tc
      case meval of
        Nothing -> pure "Evaluation failed"
        Just [] -> pure "(no result)"
        Just results -> pure $ formatAsciiTraceResults results

-- | A @:trace@ or @:traceascii@ line's results, with every directive in it
-- traced ('fullTracePolicy'): a plain line collects no trace for its @#EVAL@
-- ('replDefaultPolicy'), so the line is evaluated again, outside the rule's
-- cache, under the REPL's configuration with that policy. A line written as
-- @#EVAL@ or @#ASSERT@ then shows its trace, and an @#ASSERT@ its outcome,
-- as they did before 2026-11-21 (decided by Claude 2026-11-21, pending Meng's review). A traced directive has the
-- traced work number ('withTracedWorkNumber'), whichever way it is written.
traceLine :: ReplState -> NormalizedUri -> Rules.TypeCheckResult -> IO (Maybe [EvalDirectiveResult])
traceLine st uri tc = do
  let traced = st.evalConfig {tracePolicy = fullTracePolicy defaultGraphVizOptions}
  [r] <- shakeRunDatabase st.ideState.shakeDb
    [ Shake.use Rules.GetImports uri >>= traverse \ imports -> snd <$> Rules.evaluateOn traced imports tc ]
  pure r

-- | A value as the REPL prints it; a dated trace's residual from the copy its
-- result carries, its deadlines as dates (Time Units U4), as @l4 run@ prints it.
datedLayout :: Maybe DatedDisplay -> Lazy.NF -> Text
datedLayout dated nf = case dated of
  Just MkDatedDisplay {displayResidual = Just shown} -> Print.prettyDatedNF shown
  _ -> withNumberClock dated
         if Print.carriesBreach nf then Print.prettyNFText nf else Print.prettyLayout nf

-- | Format evaluation results showing ASCII trace
formatAsciiTraceResults :: [EvalDirectiveResult] -> Text
formatAsciiTraceResults results = Text.unlines $ map formatAsciiTraceResult results

formatAsciiTraceResult :: EvalDirectiveResult -> Text
formatAsciiTraceResult (MkEvalDirectiveResult _range res mtrace _ledger _notes _ _ dated) =
  let resultText = case res of
        Assertion Holds              -> "Result: True (assertion passed)"
        Assertion Fails              -> "Result: False (assertion failed)"
        Assertion a@(FailsBecause _) -> "Result: False (" <> prettyAssertionOutcome a <> ")"
        Assertion (Refused r)        -> refusedReply r
        Assertion a@(Errored _)      -> "Error: " <> prettyAssertionOutcome a
        Assertion a@(Undetermined _) -> "Error: " <> prettyAssertionOutcome a
        Reduction (Reduced nf)         -> "Result: " <> datedLayout dated nf
        Reduction (ReducedRefused r)   -> refusedReply r
        Reduction (ReducedErrored err) -> "Error: " <> Text.unlines (prettyEvalException err)
        Reduction o@(ReducedUndetermined _) -> "Error: " <> prettyReductionOutcome o
  in case mtrace of
    Nothing -> resultText <> "\n(no trace available)"
    Just tr -> resultText <> "\n\nTrace:\n" <> Print.prettyLayout tr

-- | Format evaluation results showing GraphViz DOT trace or save to files
formatTraceResults :: ReplState -> Text -> Text -> Module Resolved -> [EvalDirectiveResult] -> IO Text
formatTraceResults st exprText actualExpr mModule results = do
  mSink <- readIORef st.traceSink
  case mSink of
    Nothing -> pure $ Text.unlines $ map (formatTraceResult mModule) results
    Just sink -> do
      messages <- mapM (saveTraceResult st exprText actualExpr mModule sink) results
      pure $ Text.unlines messages

formatTraceResult :: Module Resolved -> EvalDirectiveResult -> Text
formatTraceResult mModule (MkEvalDirectiveResult _range _res mtrace _ledger _notes _ _ _) = case mtrace of
  Nothing -> "(no trace available)"
  Just tr -> GraphViz.traceToGraphViz GraphViz.defaultGraphVizOptions (Just mModule) tr

saveTraceResult :: ReplState -> Text -> Text -> Module Resolved -> TraceSink -> EvalDirectiveResult -> IO Text
saveTraceResult st exprText actualExpr mModule sink result@(MkEvalDirectiveResult _ _ mtrace _ledger _notes _ _ _) =
  case mtrace of
    Nothing -> pure "(no trace available)"
    Just tr -> do
      idx <- atomicModifyIORef' sink.sinkCounter (\n -> (n + 1, n))
      timestamp <- getCurrentTime
      importsList <- readIORef st.imports
      let filePath = printf "%s-%02d.dot" (sink.sinkPrefix) idx
          dirPath = takeDirectory filePath
      createDirectoryIfMissing True dirPath
      fileHeader <- buildTraceHeader st exprText actualExpr importsList timestamp result
      let dotText = GraphViz.traceToGraphViz GraphViz.defaultGraphVizOptions (Just mModule) tr
          fileContent = fileHeader <> dotText <> "\n"
      Text.IO.writeFile filePath fileContent
      pure $ "Saved trace to " <> Text.pack filePath

buildTraceHeader :: ReplState -> Text -> Text -> [Text] -> UTCTime -> EvalDirectiveResult -> IO Text
buildTraceHeader st exprText actualExpr importsList timestamp result = do
  let exprLine = inlineSingleLine exprText
      directiveLine = inlineSingleLine actualExpr
      timestampLine = Text.pack $ formatTime defaultTimeLocale "%Y-%m-%dT%H:%M:%SZ" timestamp
      loadedLine = maybe "(none)" Text.pack st.loadedFile
      importsLine =
        if null importsList
          then "(none)"
          else Text.intercalate ", " importsList
      resultLine = inlineSingleLine (summarizeEvalResult result)
      headerLines =
        [ commentLine "Expression" exprLine
        , commentLine "Directive" directiveLine
        , commentLine "Timestamp" timestampLine
        , commentLine "Loaded file" (inlineSingleLine loadedLine)
        , commentLine "Imports" (inlineSingleLine importsLine)
        , commentLine "Result" resultLine
        , ""
        ]
  pure $ Text.unlines headerLines

commentLine :: Text -> Text -> Text
commentLine label content = "// " <> label <> ": " <> content

inlineSingleLine :: Text -> Text
inlineSingleLine txt =
  let pieces = map Text.strip (Text.lines txt)
      nonEmpty = filter (not . Text.null) pieces
  in if null nonEmpty
       then ""
       else Text.intercalate " " nonEmpty

summarizeEvalResult :: EvalDirectiveResult -> Text
summarizeEvalResult (MkEvalDirectiveResult _range res _trace _ledger _notes _ _ _) = case res of
  Assertion Holds              -> "True (assertion passed)"
  Assertion Fails              -> "False (assertion failed)"
  Assertion a@(FailsBecause _) -> "False (" <> prettyAssertionOutcome a <> ")"
  Assertion (Refused r)        -> Text.intercalate "; " ("Refused" : prettyRefusal r)
  Assertion (Errored err)      ->
    Text.intercalate "; " ("Error" : "assertion could not be evaluated" : prettyEvalException err)
  Assertion (Undetermined ns)  ->
    Text.intercalate "; " ("Error" : "assertion could not be evaluated" : prettyUndetermined ns)
  Reduction (Reduced nf)         -> Print.prettyLayout nf
  Reduction (ReducedRefused r)   -> Text.intercalate "; " ("Refused" : prettyRefusal r)
  Reduction (ReducedErrored err) ->
    Text.intercalate "; " ("Error" : prettyEvalException err)
  Reduction (ReducedUndetermined ns) ->
    Text.intercalate "; " ("Error" : prettyUndetermined ns)

-- | Get information about a name (type and definition)
getNameInfo :: ReplState -> FilePath -> Text -> IO Text
getNameInfo st contextFile nameText = do
  let contextUri = normalizedFilePathToUri (toNormalizedFilePath contextFile)
  [mTc] <- shakeRunDatabase st.ideState.shakeDb [Shake.use Rules.SuccessfulTypeCheck contextUri]
  case mTc of
    Nothing -> pure "Failed to type check file"
    Just tc -> do
      let rn = NormalName nameText  -- Convert Text to RawName
          env = tc.environment
          ei = tc.entityInfo
      case Map.lookup rn env of
        Nothing -> pure $ "Not in scope: " <> nameText
        Just uniques -> do
          let results = [ formatNameInfo n ce | u <- uniques
                        , Just (n, ce) <- [Map.lookup u ei]
                        ]
          if null results
            then pure $ "No information found for: " <> nameText
            else pure $ Text.intercalate "\n\n" results
  where
    formatNameInfo n ce =
      let nText = rawNameToText (rawName' n)
          location = formatLocation n
      in case ce of
        KnownType _kind _params _mty ->
          nText <> " :: TYPE" <> location
        -- An inferred polymorphic type carries the checker's labels (@z5@);
        -- show @a@, @b@, … as #CHECK and :type do.
        KnownTerm ty _termKind ->
          nText <> " :: " <> Print.prettyTypeForDisplay ty <> location
        KnownSection _sec ->
          nText <> " :: SECTION" <> location
        KnownTypeVariable ->
          nText <> " :: TYPE VARIABLE" <> location

    rawName' (MkName _ rn) = rn

    formatLocation (MkName (Anno _extra mrange _payload) _) = case mrange of
      Nothing -> ""
      Just (MkSrcRange start _end _len uri) ->
        let (MkSrcPos lineNum _col) = start
            -- Extract filename from file:// URI
            uriStr = Text.unpack $ getUriText uri
            filename = takeBaseName $ if "file://" `isPrefixOf` uriStr
                                      then drop 7 uriStr
                                      else uriStr
        in "\n  -- Defined in " <> Text.pack filename <> " at line " <> Text.pack (show lineNum)

    -- Helper to extract URI text (works around NoFieldSelectors)
    getUriText :: NormalizedUri -> Text
    getUriText nuri =
      let uri = fromNormalizedUri nuri
      in case uri of
           _ -> Text.pack (show uri)  -- Fallback to show if we can't access getUri

-- | List all names in scope
listEnvironment :: ReplState -> FilePath -> IO Text
listEnvironment st contextFile = do
  let contextUri = normalizedFilePathToUri (toNormalizedFilePath contextFile)
  [mTc] <- shakeRunDatabase st.ideState.shakeDb [Shake.use Rules.SuccessfulTypeCheck contextUri]
  case mTc of
    Nothing -> pure "Failed to type check file"
    Just tc -> do
      let env = tc.environment
          ei = tc.entityInfo
          allNames = Map.toList env
          formatted = [ formatEnvEntry rn uniques ei | (rn, uniques) <- sortOn (rawNameToText . fst) allNames ]
          grouped = Text.unlines
            [ "-- Names in scope:"
            , Text.unlines formatted
            ]
      pure grouped
  where
    formatEnvEntry :: RawName -> [Unique] -> EntityInfo -> Text
    formatEnvEntry rn uniques ei =
      let infos = [ formatShortInfo n ce | u <- uniques
                  , Just (n, ce) <- [Map.lookup u ei]
                  ]
      in if null infos
         then rawNameToText rn <> " (no info)"
         else rawNameToText rn <> ": " <> Text.intercalate ", " infos

    formatShortInfo _n ce = case ce of
      KnownType _ _ _ -> "TYPE"
      KnownTerm ty _ -> Print.prettyTypeForDisplay ty
      KnownSection _ -> "SECTION"
      KnownTypeVariable -> "TYPE_VAR"

-- | Get the type of an expression without evaluating it
-- Uses #CHECK directive which reports the type as an info message
getExpressionType :: ReplState -> FilePath -> Text -> IO Text
getExpressionType st contextFile exprText = do
  -- Get unique counter for this type query
  evalNum <- atomicModifyIORef' st.evalCounter (\n -> (n + 1, n))
  
  -- Get any accumulated imports
  importPreamble <- getImportPreamble st
  
  -- Get filtered source from typechecked module (AST-level filtering)
  let contextUri = normalizedFilePathToUri (toNormalizedFilePath contextFile)
  [mTc] <- shakeRunDatabase st.ideState.shakeDb [Shake.use Rules.SuccessfulTypeCheck contextUri]
  originalContent <- case mTc of
    Just tc -> pure $ Print.prettyLayout (filterIdeDirectives (Print.restoreMixfixPatterns tc.mixfixRegistry tc.module'))
    Nothing -> do
      -- Fallback to raw text if typecheck failed
      mContent <- Shake.getVirtualFileText st.ideState contextUri
      case mContent of
        Just content -> pure content
        Nothing -> loadedFileFromDisk contextFile
  -- Build the virtual file content with #CHECK directive
  let replContent = importPreamble <> originalContent <> "\n\n-- REPL type query " <> Text.pack (show evalNum) <> "\n#CHECK " <> exprText <> "\n"
  
  -- Create a unique virtual file for type checking
  let replPath = st.curDir <> "/.repl_type_" <> show evalNum <> ".l4"
      replNfp = toNormalizedFilePath replPath
      replUri = normalizedFilePathToUri replNfp

  -- Add the virtual file
  standInFor st replNfp contextFile
  _ <- shakeRunDatabase st.ideState.shakeDb [Shake.addVirtualFile replNfp replContent]

  -- Type check (no evaluation needed)
  [mtc] <- shakeRunDatabase st.ideState.shakeDb [Shake.use Rules.SuccessfulTypeCheck replUri]
  case mtc of
    Nothing -> pure "Failed to type check expression"
    Just tc -> do
      -- Look for CheckInfo in the infos list - #CHECK adds the type as a CheckInfo
      let checkInfoTypes = [ty | MkCheckErrorWithContext (CheckInfo ty _) _ <- tc.infos]
      case checkInfoTypes of
        -- Residual inference variables carry an edit-order-dependent gensym
        -- (@res184@); render them as stable type-variable names (@a@, @b@, …)
        -- exactly as #CHECK and hover do.
        (ty:_) -> pure $ Print.prettyTypeForDisplay ty
        [] | not tc.success -> do
          -- Type error - report the first few errors
          let errors = tc.infos
          pure $ "Type error:\n" <> Text.unlines (map (Text.pack . show) $ take 3 errors)
        [] -> pure "Could not determine type"

helpText :: Text
helpText = Text.unlines
  [ "Available commands:"
  , "  :help, :h          Show this help"
  , "  :quit, :q          Exit the REPL"
  , ""
  , "File management:"
  , "  :load <file>       Load an L4 file"
  , "  :l <file>          Short for :load"
  , "  :reload, :r        Load the current file again"
  , "  :reset             Remove what :import added, and load the current file again"
  , "  These three read the file again from disk, and every module it or :import"
  , "  brings in, so an edit saved since is seen. Until then, a line answers from"
  , "  the files as the REPL last read them, so :reload after an edit."
  , ""
  , "Inspection:"
  , "  :decides           List DECIDE declarations in the loaded file"
  , "  :type <expr>       Show the type of an expression"
  , "  :t <expr>          Short for :type"
  , "  :info <name>       Show definition and type of a name"
  , "  :env, :e           List all names in scope"
  , "  :queryplan [DECIDE] [k=v...]   Show query-plan ranking (alias: :qp)"
  , ""
  , "Tracing:"
  , "  :trace <expr>      Show evaluation trace as GraphViz DOT"
  , "  :tr <expr>         Short for :trace"
  , "  :traceascii <expr> Show evaluation trace as ASCII tree"
  , "  :tra <expr>        Short for :traceascii"
  , "  :tracefile <path>  Save traces to <path>-NN.dot"
  , "  :tracefile off     Restore stdout trace output"
  , ""
  , "Imports:"
  , "  :import <lib>      Import a library (e.g., :import prelude)"
  , "  :i <lib>           Short for :import"
  , "  :imports           Show current imports"
  , ""
  , "Expression syntax:"
  , "  <expr>             Evaluate expression (implicit #EVAL)"
  , "  #EVAL <expr>       Evaluate expression and show result"
  , "  #ASSERT <expr>     Evaluate boolean expression, report pass/fail"
  , "  #ASSERT REFUSED <expr> [BECAUSE \"reason\"]   Pass if the expression refuses (with that reason, if named)"
  , "  #EVALTRACE <expr>  Evaluate with trace output"
  , ""
  , "Trace visualization:"
  , "  :trace 5 cubed           Show DOT graph"
  , "  :trace 5 cubed | xdot -  View interactively"
  , "  Requires GraphViz tools (dot, xdot) installed separately"
  , ""
  , "Note: #CHECK is a type-checking directive (shows type in IDE) and"
  , "      does not evaluate. Use #ASSERT for runtime boolean checks."
  , ""
  , "Use -v/--verbose for debug output."
  ]
