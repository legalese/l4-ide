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

import L4.Evaluate.ValueLazy (Environment)
import L4.EvaluateLazy (EvalConfig)
import L4.Lts.List (TraceReport, renderReports, reportJson, reportOf)
import L4.Lts.WhatIf (Rig (..), tracesOf)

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

-- | List every @#TRACE@ of a checked module, given its imports' environment.
listObligations :: ObligationsConfig -> EvalConfig -> Rules.TypeCheckResult -> Environment -> IO ObligationsReport
listObligations cfg evalConfig tc importEnv = do
  reports <- traverse (reportOf rig) (tracesOf tc.module')
  pure ObligationsReport {config = cfg, traces = catMaybes reports}
 where
  rig = MkRig
    { rigConfig = evalConfig
    , rigEntityInfo = tc.entityInfo
    , rigEnv = importEnv
    , rigModule = tc.module'
    }

obligationsJson :: ObligationsReport -> Aeson.Value
obligationsJson r = Aeson.toJSON (map (reportJson r.config.showSteps) r.traces)

obligationsText :: ObligationsReport -> Text
obligationsText r = renderReports r.config.showSteps r.traces
