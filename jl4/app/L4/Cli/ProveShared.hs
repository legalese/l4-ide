-- | What unstable's own commands that ask a solver share: the Catala gate
-- ("L4.Cli.CatalaWitness"), its coverage engine ("L4.Cli.CoverageEngine") and
-- what runs beside them. @l4 prove@ itself is main's ("L4.Cli.Prove").
module L4.Cli.ProveShared
  ( Solver (..)
  , z3IfAny
  , readTimeoutSeconds
  , inSafeMode
  ) where

import Base
import qualified Base.Text as Text
import System.Exit (ExitCode (..), exitWith)

import qualified LSP.L4.Analysis.Solver as Found

import L4.EvaluateLazy (EvalConfig (..))
import L4.Prove.Engine (Solver (..))

-- | z3 for a command that goes on without it, by name: 'Nothing' where there is
-- none that can be used, which the command then says. A @Z3_MEMORY_MB@ that is
-- no number of megabytes is not that: the command would say that no solver was
-- found where one is, so it stops here, with status 1.
z3IfAny :: Text -> IO (Maybe Solver)
z3IfAny name = Found.findZ3 >>= \case
  Left why
    | "Z3_MEMORY_MB" `Text.isPrefixOf` why ->
        Text.hPutStrLn stderr (name <> ": " <> why) *> exitWith (ExitFailure 1)
    | otherwise -> pure Nothing
  Right s -> pure (Just Solver
    { solverName = s.solverName
    , solverVersion = s.solverVersion
    , solverRun = s.solverRun
    })

-- | @--timeout@: a whole number of seconds from 1 to 86400. 0 timed every
-- obligation out at once, and a negative number meant no limit (from main's
-- #938, for @l4 prove@ and @l4 coverage@).
readTimeoutSeconds :: String -> Either String Int
readTimeoutSeconds s = case reads s of
  [(n, "")] | n >= 1 && n <= 86400 -> Right n
  _ -> Left ("timeout must be a whole number of seconds between 1 and 86400, not " <> s)

-- | The evaluator of the commands that ask a solver makes no @FETCH@ or @POST@
-- request: a replayed counterexample or a sample point is not a run of the rule
-- (from main's #938).
inSafeMode :: EvalConfig -> EvalConfig
inSafeMode cfg = cfg { safeMode = True }
