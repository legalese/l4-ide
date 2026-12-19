module LSP.L4.Oneshot where

import qualified LSP.Core.FileStore as Store
import qualified LSP.Core.Shake as Shake
import LSP.Core.Types.Location (normalizeFilePath)
import LSP.Logger (Pretty, Recorder, WithPriority, cmapWithPrio, makeKeyedRefRecorder, pretty)

import qualified LSP.L4.Rules as Rules

import Base.Text (Text)
import Control.Concurrent.STM (atomically)
import Development.IDE.Graph (Action)
import Development.IDE.Graph.Database (shakeRunDatabase)
import Language.LSP.Protocol.Types (NormalizedFilePath, NormalizedUri)
import qualified Data.Set as Set
import LSP.Core.Types.Diagnostics (FileDiagnostic)
import System.FilePath

import L4.EvaluateLazy (EvalConfig)

data Log
  = ShakeLog Shake.Log
  | RulesLog Rules.Log
  | StoreLog Store.Log

instance Pretty Log where
  pretty = \ case
    ShakeLog l -> pretty l
    RulesLog l -> pretty l
    StoreLog l -> pretty l

-- | The file whose diagnostics a message lists, for a message that lists them
-- ('Shake.LogDiagsDiffButNoLspEnv'); 'Nothing' for every other message.
diagnosticsOf :: Log -> Maybe NormalizedUri
diagnosticsOf = \case
  ShakeLog (Shake.LogDiagsDiffButNoLspEnv uri _) -> Just uri
  -- the rules log the store's messages through their own recorder
  RulesLog (Rules.ShakeLog (Shake.LogDiagsDiffButNoLspEnv uri _)) -> Just uri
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

oneshotL4ActionAndErrors :: EvalConfig -> FilePath -> (NormalizedFilePath -> Action b) -> IO ([Text], b)
oneshotL4ActionAndErrors = oneshotL4ActionAndErrorsIn Rules.AmbientLibraries

-- | 'oneshotL4ActionAndErrors' under a chosen 'Rules.LibraryScope'. A host that
-- serves bundles somebody else uploaded asks for 'Rules.EmbeddedStdlibOnly', so
-- that nothing on the host can stand in for the stdlib.
oneshotL4ActionAndErrorsIn :: Rules.LibraryScope -> EvalConfig -> FilePath -> (NormalizedFilePath -> Action b) -> IO ([Text], b)
oneshotL4ActionAndErrorsIn scope evalConfig fp act = do
  -- Only the last list of each file's diagnostics, where it falls in the log,
  -- as the CLI prints it ('latestDiagnostics'; smucclaw/l4-ide#1082).
  (getLog, recorder) <- makeKeyedRefRecorder diagnosticsOf pretty
  (_diags, res) <- oneshotL4ActionWithDiagsIn scope recorder evalConfig fp act
  errs <- latestDiagnostics <$> getLog
  pure (errs, res)

-- | 'oneshotL4ActionAndErrors' plus the structured diagnostics.
--
-- The rendered @[Text]@ is a log, so a caller reading it can only pattern-match
-- on wording; the @[FileDiagnostic]@ carries severity and source, which is what
-- a pass\/fail verdict needs. The golden suite uses this so that an Error
-- published by a rule OTHER than the typechecker still counts as a failure:
-- @GetImports@\'s unresolvable-IMPORT error does not block
-- @SuccessfulTypeCheck@, so a module importing a module that does not exist and
-- referencing nothing from it used to pass the suite while @l4 check@ failed it
-- (smucclaw\/l4-ide#971).
-- A host that serves bundles somebody else uploaded uses it to say why a file of
-- one did not parse: that file has no check result, and the reason is only here.
oneshotL4ActionAndDiagnostics
  :: EvalConfig
  -> FilePath
  -> (NormalizedFilePath -> Action b)
  -> IO ([Text], [FileDiagnostic], b)
oneshotL4ActionAndDiagnostics = oneshotL4ActionAndDiagnosticsIn Rules.AmbientLibraries

-- | 'oneshotL4ActionAndDiagnostics' under a chosen 'Rules.LibraryScope', for a
-- host that serves bundles somebody else uploaded and wants to say why a file
-- of one did not parse (see 'oneshotL4ActionAndErrorsIn').
oneshotL4ActionAndDiagnosticsIn
  :: Rules.LibraryScope
  -> EvalConfig
  -> FilePath
  -> (NormalizedFilePath -> Action b)
  -> IO ([Text], [FileDiagnostic], b)
oneshotL4ActionAndDiagnosticsIn = oneshotL4ActionAndDiagnosticsOn Rules.realLibraryProbe

-- | 'oneshotL4ActionAndDiagnosticsIn' resolving imports against the given
-- 'Rules.LibraryProbe', for a test that counts what the rules ask the disk.
oneshotL4ActionAndDiagnosticsOn
  :: Rules.LibraryProbe
  -> Rules.LibraryScope
  -> EvalConfig
  -> FilePath
  -> (NormalizedFilePath -> Action b)
  -> IO ([Text], [FileDiagnostic], b)
oneshotL4ActionAndDiagnosticsOn probe scope evalConfig fp act = do
  -- as in 'oneshotL4ActionAndErrorsIn'
  (getLog, recorder) <- makeKeyedRefRecorder diagnosticsOf pretty
  (diags, res) <- oneshotL4ActionWithDiagsOn probe scope recorder evalConfig fp act
  errs <- latestDiagnostics <$> getLog
  pure (errs, diags, res)

oneshotL4Action :: Recorder (WithPriority Log) -> EvalConfig -> FilePath -> (NormalizedFilePath -> Action b) -> IO b
oneshotL4Action recorder evalConfig fp act = snd <$> oneshotL4ActionWithDiags recorder evalConfig fp act

-- | Like 'oneshotL4Action', but also returns every diagnostic published to the
-- Shake store during the run — across /all/ files in the import closure, not
-- just the entry file. Needed by callers (e.g. the @l4@ CLI) that must fail on
-- structural errors, such as an import cycle, whose diagnostic the engine
-- attaches to a transitively-imported module rather than the entry file.
oneshotL4ActionWithDiags
  :: Recorder (WithPriority Log)
  -> EvalConfig
  -> FilePath
  -> (NormalizedFilePath -> Action b)
  -> IO ([FileDiagnostic], b)
oneshotL4ActionWithDiags = oneshotL4ActionWithDiagsIn Rules.AmbientLibraries

-- | 'oneshotL4ActionWithDiags' under a chosen 'Rules.LibraryScope'.
oneshotL4ActionWithDiagsIn
  :: Rules.LibraryScope
  -> Recorder (WithPriority Log)
  -> EvalConfig
  -> FilePath
  -> (NormalizedFilePath -> Action b)
  -> IO ([FileDiagnostic], b)
oneshotL4ActionWithDiagsIn = oneshotL4ActionWithDiagsOn Rules.realLibraryProbe

-- | 'oneshotL4ActionWithDiagsIn' resolving imports against the given
-- 'Rules.LibraryProbe', for a test that counts what the rules ask the disk.
oneshotL4ActionWithDiagsOn
  :: Rules.LibraryProbe
  -> Rules.LibraryScope
  -> Recorder (WithPriority Log)
  -> EvalConfig
  -> FilePath
  -> (NormalizedFilePath -> Action b)
  -> IO ([FileDiagnostic], b)
oneshotL4ActionWithDiagsOn probe scope recorder evalConfig fp act = do
  state <- newOneshotStateOn probe scope recorder evalConfig (takeDirectory fp)

  let nfp = normalizeFilePath fp

  [res] <- shakeRunDatabase state.shakeDb [act nfp]
  diags <- atomically (Shake.getDiagnostics state)
  pure (diags, res)

-- | A new engine with no editor behind it, whose @IMPORT@s are looked up from
-- the given root directory.
newOneshotState :: Rules.LibraryScope -> Recorder (WithPriority Log) -> EvalConfig -> FilePath -> IO Shake.IdeState
newOneshotState = newOneshotStateOn Rules.realLibraryProbe

-- | 'newOneshotState' resolving imports against the given 'Rules.LibraryProbe'.
newOneshotStateOn :: Rules.LibraryProbe -> Rules.LibraryScope -> Recorder (WithPriority Log) -> EvalConfig -> FilePath -> IO Shake.IdeState
newOneshotStateOn probe scope recorder evalConfig rootDirectory =
  Shake.oneshotIdeState (cmapWithPrio ShakeLog recorder) rootDirectory do
    Store.fileStoreRules (cmapWithPrio StoreLog recorder) (const $ pure False)
    Rules.jl4RulesWith probe scope evalConfig rootDirectory (cmapWithPrio RulesLog recorder)
