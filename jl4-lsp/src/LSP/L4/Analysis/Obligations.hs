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
-- file that reads the norm log is refused. A @#TRACE@ that produces no result
-- is named in the text as not listed, in the words @l4 lts@ writes to stderr;
-- the JSON holds the listed ones, as @l4 lts --json@ does.
module LSP.L4.Analysis.Obligations
  ( ObligationsConfig (..)
  , defaultObligationsConfig
  , ObligationsReport (..)
  , listObligations
  , collectReports
  , obligationsJson
  , obligationsText
  ) where

import Base
import qualified Data.Aeson as Aeson
import qualified Data.Map.Strict as Map
import qualified Data.Text as Text

import L4.Evaluate.ValueLazy (Environment)
import L4.EvaluateLazy (EvalConfig, skipLedgerDisplay)
import L4.Lts.Explore (readsNormLogRefusal)
import L4.Lts.List (TraceReport, renderReports, reportJson, reportOfWith)
import L4.Lts.WhatIf (Rig (..), Trace (..), closedInWith, tracesOf)
import L4.Print (prettyLayout)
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
  , unlisted :: [Text]
    -- ^ the contract of each @#TRACE@ that produced no result
  }

-- | List every @#TRACE@ of a checked module, given its imports' environment,
-- or say why the file cannot be listed.
listObligations :: ObligationsConfig -> EvalConfig -> Rules.TypeCheckResult -> Environment -> IO (Either Text ObligationsReport)
listObligations cfg evalConfig tc importEnv
  | any moduleReadsNormLog (tc.module' : imported) =
      pure (Left (readsNormLogRefusal "the obligations analysis"))
  | otherwise = do
      let closed = closedInWith imported rig
      listed <- for (tracesOf tc.module') \ tr ->
        (prettyLayout tr.trContract,) <$> reportOfWith closed rig tr
      pure (Right (collectReports cfg listed))
 where
  imported = importedModules tc
  rig = MkRig
    { rigConfig = skipLedgerDisplay evalConfig
    , rigEntityInfo = tc.entityInfo
    , rigEnv = importEnv
    , rigModule = tc.module'
    }

-- | The report of a file's traces, each given as its contract and what listing
-- it came to.
collectReports :: ObligationsConfig -> [(Text, Maybe TraceReport)] -> ObligationsReport
collectReports cfg listed = ObligationsReport
  { config = cfg
  , traces = [ r | (_, Just r) <- listed ]
  , unlisted = [ c | (c, Nothing) <- listed ]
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
obligationsText r
  | null r.unlisted = renderReports r.config.showSteps r.traces
  | otherwise = Text.intercalate "\n" (notes <> [renderReports r.config.showSteps r.traces | not (null r.traces)])
 where
  notes = [ "A #TRACE produced no result and is not listed: " <> c | c <- r.unlisted ]
