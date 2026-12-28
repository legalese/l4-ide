-- | What each @#TRACE@ of a file leaves owed: the list of @l4 lts@, for the
-- language server's @l4/obligations@ request.
--
-- The list itself, and its two forms, JSON and text, are "L4.Lts.List"'s. This
-- module gives them the shape the other analyses have, over a file as the
-- server has it.
--
-- Which contracts are looked at, and after which events, is what the file's
-- @#TRACE@s say. A file with none is a file with nothing to list, and the
-- report says that; its contracts are not listed in their place.
--
-- It lists as unstable's @l4 lts@ does: a deadline is held to what the imported
-- rules read ('closedInWith'), ledger rows are not forced for display, and a
-- file that reads the norm log is refused.
module LSP.L4.Analysis.Obligations
  ( ObligationsConfig (..)
  , defaultObligationsConfig
  , ObligationsReport (..)
  , listObligations
  , obligationsJson
  , obligationsText
  ) where

import Base
import qualified Data.Aeson as Aeson
import qualified Data.Map.Strict as Map

import L4.Evaluate.ValueLazy (Environment)
import L4.EvaluateLazy (EvalConfig, skipLedgerDisplay)
import L4.Lts.Explore (readsNormLogRefusal)
import L4.Lts.List (TraceReport, renderReports, reportJson, reportOfWith)
import L4.Lts.WhatIf (Rig (..), closedInWith, tracesOf)
import L4.Syntax (Module (..), Resolved, moduleReadsNormLog)

import qualified LSP.L4.Rules as Rules

newtype ObligationsConfig = ObligationsConfig
  { showSteps :: Bool
    -- ^ @--steps@: what the contract did with each event as well
  }

defaultObligationsConfig :: ObligationsConfig
defaultObligationsConfig = ObligationsConfig {showSteps = False}

data ObligationsReport = ObligationsReport
  { config :: ObligationsConfig
  , traces :: [TraceReport]
  }

-- | List every @#TRACE@ of a checked module, given its imports' environment,
-- or say why the file cannot be listed.
listObligations :: ObligationsConfig -> EvalConfig -> Rules.TypeCheckResult -> Environment -> IO (Either Text ObligationsReport)
listObligations cfg evalConfig tc importEnv
  | any moduleReadsNormLog (tc.module' : imported) =
      pure (Left (readsNormLogRefusal "the obligations analysis"))
  | otherwise = do
      reports <- traverse (reportOfWith (closedInWith imported rig) rig) (tracesOf tc.module')
      pure (Right ObligationsReport {config = cfg, traces = catMaybes reports})
 where
  imported = importedModules tc
  rig = MkRig
    { rigConfig = skipLedgerDisplay evalConfig
    , rigEntityInfo = tc.entityInfo
    , rigEnv = importEnv
    , rigModule = tc.module'
    }

-- | The modules a file imports, transitively, each once.
importedModules :: Rules.TypeCheckResult -> [Module Resolved]
importedModules checked = Map.elems (go Map.empty checked.dependencies)
 where
  go seen [] = seen
  go seen (d : ds) =
    let MkModule _ uri _ = d.module'
     in if Map.member uri seen
          then go seen ds
          else go (Map.insert uri d.module' seen) (d.dependencies <> ds)

obligationsJson :: ObligationsReport -> Aeson.Value
obligationsJson r = Aeson.toJSON (map (reportJson r.config.showSteps) r.traces)

obligationsText :: ObligationsReport -> Text
obligationsText r = renderReports r.config.showSteps r.traces
