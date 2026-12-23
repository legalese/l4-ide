-- | One engine session asked about several files in turn, as
-- @l4 check a.l4 b.l4@ and @l4 run a.l4 b.l4@ do.
--
-- What the session works out for one file it keeps, so a module that several of
-- the files import is type-checked once and evaluated once.
--
-- The price is that the session holds what it found for every file it has been
-- asked about: one store of diagnostics, and one memory of file contents that an
-- @IMPORT@ looks in before it looks anywhere else. Each file must still be told
-- what a session of its own would have told it. Three things make that so:
--
--   * 'diagnosticsAsAlone' picks out of the store the diagnostics such a session
--     would have reported;
--   * 'needsOwnSession' names the files that cannot share a session at all;
--   * a session has one root directory, and an @IMPORT@ is looked up in it, so
--     the caller gives files of different directories different sessions.
module LSP.L4.SharedSession
  ( Session
  , newSession
  , askSession
  , diagnosticsAsAlone
  , needsOwnSession
  ) where

import Control.Concurrent.STM (atomically)
import Control.Exception (IOException, try)
import Control.Monad (forM)
import Control.Monad.IO.Class (liftIO)
import Data.Hashable (Hashable)
import qualified Data.List as List
import qualified Data.Map.Strict as Map
import Data.Maybe (catMaybes)
import Data.Text (Text)
import Data.Typeable (Typeable)
import Development.IDE.Graph (Action, newKey, renderKey)
import Development.IDE.Graph.Database (shakeRunDatabaseForKeys)
import Language.LSP.Protocol.Types (NormalizedUri)
import System.Directory (canonicalizePath)
import System.FilePath (takeBaseName, takeDirectory, takeExtension)

import L4.EvaluateLazy (EvalConfig)
import qualified LSP.Core.Shake as Shake
import LSP.Core.Types.Diagnostics (FileDiagnostic)
import qualified LSP.L4.Oneshot as Oneshot
import qualified LSP.L4.Rules as Rules
import LSP.Logger (Recorder, WithPriority)

newtype Session = MkSession Shake.IdeState

-- | A session with the given root directory. For a file given as @a/b.l4@ it
-- is @a@, as in a session made for that file alone.
newSession :: Recorder (WithPriority Oneshot.Log) -> EvalConfig -> FilePath -> IO Session
newSession recorder evalConfig rootDirectory =
  MkSession <$> Oneshot.newOneshotState Rules.AmbientLibraries recorder evalConfig rootDirectory

-- | Run an action in the session.
--
-- No key is marked as changed, so nothing the session has worked out is worked
-- out again. ('Development.IDE.Graph.Database.shakeRunDatabase' marks every key
-- as changed.) A file that changes on disk between two calls is therefore not
-- read again.
askSession :: Session -> Action a -> IO a
askSession (MkSession state) act = do
  [result] <- shakeRunDatabaseForKeys (Just []) state.shakeDb [act]
  pure result

-- | The diagnostics that a session asked about this file and nothing else would
-- hold for it and for the modules it imports: one list for each module that has
-- any. Ask after the rules the caller wants of the file have run.
--
-- A shared session may hold more about a module than that, because the module
-- was also asked about in its own right, or was reached from another file by
-- another path. Left out are:
--
--   * for every module but the file itself, what the rules that only the asked
--     file gets have published: its @#EVAL@ and @#ASSERT@ outcomes and its
--     export check;
--   * for a module that checking this file does not type-check (one reached
--     only through a ring of imports, or through a file that does not parse),
--     what parsing and type checking it have published.
--
-- A session of the file's own reports a module's diagnostics where the last of
-- them is published, and the lists come in that order: first the modules with
-- only what reading them found, then, along the walk of the type check
-- ('Rules.typeCheckWalk'), each where it is parsed or where it is checked,
-- and the asked file's outcomes last. (Between two modules that neither imports
-- the other, a run of the file alone can interleave differently.)
diagnosticsAsAlone :: NormalizedUri -> Action [(NormalizedUri, [FileDiagnostic])]
diagnosticsAsAlone root = do
  closure <- Rules.importClosure root
  walk <- Rules.typeCheckWalk root
  extras <- Shake.getShakeExtras
  let enteredAt = Map.fromList [ (uri, i) | (i, Rules.EnterModule uri) <- zip [0 :: Int ..] walk ]
      leftAt    = Map.fromList [ (uri, i) | (i, Rules.LeaveModule uri) <- zip [0 :: Int ..] walk ]
  placed <- forM (zip [0 :: Int ..] closure) \ (nth, uri) -> do
    byRule <- liftIO (atomically (Shake.getFileDiagnosticsByRule extras uri))
    let leftOut
          | uri == root = []
          | Map.member uri enteredAt = askedFileOnly
          | otherwise = askedFileOnly <> typeCheckOnly
        kept = [ (rule, ds) | (Just rule, ds) <- byRule, rule `notElem` leftOut, not (null ds) ]
        publishedBy rules = any ((`elem` rules) . fst) kept
        place :: (Int, Int)
        place
          | publishedBy askedFileOnly = (2, nth)
          | publishedBy [ruleName Rules.CheckModule], Just i <- Map.lookup uri leftAt = (1, i)
          | publishedBy typeCheckOnly, Just i <- Map.lookup uri enteredAt = (1, i)
          | otherwise = (0, nth)
    pure (place, (uri, concatMap snd kept))
  pure [ list | (_, list@(_, ds)) <- List.sortOn fst placed, not (null ds) ]

-- | The rules a command runs on the file it is asked about, and on no import.
askedFileOnly :: [Text]
askedFileOnly = [ruleName Rules.ExportCheck, ruleName Rules.EvaluateLazy]

-- | The rules that run on a module only when it is type-checked.
typeCheckOnly :: [Text]
typeCheckOnly = [ruleName Rules.GetParsedAst, ruleName Rules.GetImports, ruleName Rules.CheckModule]

-- | The name the diagnostics store files a rule's diagnostics under.
ruleName :: (Typeable k, Hashable k, Show k) => k -> Text
ruleName = renderKey . newKey

-- | Whether a file must have a session that no other file uses.
--
-- A session keeps the text of every file it is asked about, and an @IMPORT@
-- looks there first (the in-memory probe of 'Rules.resolveImportQuietly'),
-- before any folder of the library search, @JL4_LIBRARY_PATH@ included. So in a
-- shared session a listed file can answer another file's @IMPORT@ of its name,
-- and skip what the search would have done for that file alone. It must not be
-- in a shared session when the search, asked for its name from beside it,
--
--   * would use another file (the one in @JL4_LIBRARY_PATH@ comes first), or
--   * would warn: of other copies of the module that differ from this one, or
--     of a file passed over for the capitals in its name.
needsOwnSession :: FilePath -> IO Bool
needsOwnSession file
  | takeExtension file /= ".l4" = pure False
  | otherwise = do
      let name = takeBaseName file
      found <- Rules.resolveLibrary Rules.AmbientLibraries (takeDirectory file) Nothing name
      thisFile <- canonical file
      used <- case found.winner of
        Just (_, Rules.FileCandidate _ path) -> (== thisFile) <$> canonical path
        _ -> pure False
      copies <- Rules.distinctCopies found.existing
      -- the search warns of differing copies only when the variable is unset
      differing <-
        if found.hasExplicitPath || length copies < 2
          then pure False
          else (> 1) . length . List.nub . catMaybes <$> traverse (Rules.candidateContent name . snd) copies
      pure (not used || differing || not (null found.caseVariantsFound))
  where
    canonical f = either (\ (_ :: IOException) -> f) id <$> try (canonicalizePath f)
