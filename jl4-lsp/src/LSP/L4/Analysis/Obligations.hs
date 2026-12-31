-- | What each @#TRACE@ of a file leaves owed: the list of @l4 lts@ and of the
-- language server's @l4/obligations@ request.
--
-- The list itself, and its two forms, JSON and text, are "L4.Lts.List"'s. This
-- module chooses what is listed, over a file as "LSP.L4.Analysis.Load" gives
-- it.
--
-- Which contracts are looked at, and after which events, is what the file's
-- @#TRACE@s say. A file with none is a file with nothing to list, and the
-- report says that and what to do; its contracts are not listed in their place
-- unless that is asked for ('everyContract'). Then each is listed as it stands
-- before anything has happened, and one that takes inputs is given sample
-- values, the first at which it can be worked out. No request is made then, for
-- a @#TRACE@ either; without it, a @#TRACE@ makes those its contract does.
module LSP.L4.Analysis.Obligations
  ( ObligationsConfig (..)
  , defaultObligationsConfig
  , ObligationsReport (..)
  , listObligations
  , obligationsRefusal
  , Asked (..)
  , collectReports
  , unlistedNotes
  , obligationsJson
  , obligationsText
  ) where

import Base
import qualified Base.Text as Text
import qualified Data.Aeson as Aeson
import qualified Data.Map.Strict as Map

import L4.Annotation (emptyAnno)
import L4.EvaluateLazy (EvalConfig (..), skipLedgerDisplay)
import L4.Lts.Explore (readsNormLogRefusal)
import L4.Lts.List (Standing (..), TraceReport (..), freshTrace, notTried, outsetOf, renderReports, reportJson, reportWith)
import L4.Lts.WhatIf (Rig (..), Trace (..), closedInWith, isContractType, tracesOf)
import L4.Print (prettyLayout)
import L4.Prove.Lower (FreeVar (..), Goal (..), Input (..), Obligation (..), ProveEnv (..), lowerObligation)
import L4.Prove.Sample (combineValues)
import L4.Prove.Values (SampleValue (..), proofSamples)
import L4.Syntax
import L4.Viz.GuardedRows (hasEffectfulNode)

import LSP.L4.Analysis.Load
import LSP.L4.Analysis.Report
import qualified LSP.L4.Rules as Rules

data ObligationsConfig = ObligationsConfig
  { showSteps     :: Bool
    -- ^ @--steps@: what the contract did with each event as well
  , contracts     :: [Text]
    -- ^ @--contract@: these, at their outset, in place of the file's @#TRACE@s
  , everyContract :: Bool
    -- ^ @--all@: every contract at its outset, after the file's @#TRACE@s
  , ahead         :: Int
    -- ^ @--ahead@: at how many situations further on it looks at most, for each
    -- contract in progress
  , surface       :: Surface
  }

defaultObligationsConfig :: Surface -> ObligationsConfig
defaultObligationsConfig s = ObligationsConfig {showSteps = False, contracts = [], everyContract = False, ahead = 40, surface = s}

data ObligationsReport = ObligationsReport
  { config  :: ObligationsConfig
  , traces  :: [TraceReport]
  , sampled :: Bool
    -- ^ some contract was given sample inputs
  , leftOut :: [LeftOut]
  , unlisted :: [Asked]
    -- ^ what was asked for and is not in 'traces', because its replay produced
    -- no result
  }

-- | What a listing was asked for, with the contract as it is written: a
-- @#TRACE@ of the file, or a contract at its outset.
data Asked = FromTrace Text | AtOutset Text

-- | The report of what was asked, each with what listing it came to.
collectReports :: ObligationsConfig -> Bool -> [LeftOut] -> [(Asked, Maybe TraceReport)] -> ObligationsReport
collectReports cfg sampled' leftOut' listed = ObligationsReport
  { config = cfg
  , traces = [ r | (_, Just r) <- listed ]
  , sampled = sampled'
  , leftOut = leftOut'
  , unlisted = [ a | (a, Nothing) <- listed ]
  }

-- | Why nothing of this file can be listed: it, or a module it imports, reads
-- the norm log, which is answered inside a run that the replay of a step does
-- not start, so what was listed would not be true.
obligationsRefusal :: Loaded -> Maybe Text
obligationsRefusal loaded
  | any (moduleReadsNormLog . (.module')) (tc : Rules.transitiveDependencies tc) = Just (readsNormLogRefusal "l4 lts")
  | otherwise = Nothing
 where
  tc = loaded.checked

-- | List what the configuration asks for. 'Left' for a contract it names that
-- the file does not have.
listObligations :: ObligationsConfig -> EvalConfig -> Loaded -> IO (Either Text ObligationsReport)
listObligations cfg evalConfig' loaded = case traverse (freshTrace tc.entityInfo tc.module') cfg.contracts of
  Left why -> pure (Left why)
  Right named -> do
    own <- if null named
      then traverse (list FromTrace . (tc.module',)) (tracesOf tc.module')
      else traverse (list AtOutset) named
    more <- if cfg.everyContract then traverse atOutset [ r | r <- rulesOf tc, maybe False (isContractType tc.entityInfo) r.returns ] else pure []
    pure (Right (collectReports cfg (any snd more) loaded.leftOut (own <> map fst more)))
 where
  tc = loaded.checked
  program = programOf tc
  imported = map (.module') (Rules.transitiveDependencies tc)
  -- what a run records is not printed here, so it is not worked out to be shown
  evalConfig = skipLedgerDisplay evalConfig' { safeMode = evalConfig'.safeMode || cfg.everyContract }
  -- each situation is the contract run again, and each run makes every request
  ahead | not evalConfig.safeMode, any hasEffectfulNode [ e | MkDecide _ _ _ e <- Map.elems program.peDecides ] = 0
        | otherwise = cfg.ahead
  list :: (Text -> Asked) -> (Module Resolved, Trace) -> IO (Asked, Maybe TraceReport)
  -- a deadline written as a name or an expression is held to what it reads in
  -- the imported modules too
  list asked (m, tr) = (asked (prettyLayout tr.trContract),) <$> reportWith (closedInWith imported rig) ahead rig tr
   where
    rig = MkRig
      { rigConfig = evalConfig, rigEntityInfo = tc.entityInfo, rigEnv = loaded.importEnv, rigModule = m }

  atOutset r
    | null r.inputs = (, False) <$> start r []
    | otherwise = case sampleInputs program r of
        Left why ->
          let contract = App emptyAnno r.called [ App emptyAnno x [] | (Input (x : _) _, _) <- r.inputs ]
           in pure ((AtOutset (prettyLayout contract), Just (notTried contract why)), False)
        Right samples -> (, True) <$> firstWorkedOut r (map (start r) samples)
  start r args = list AtOutset (outsetOf tc.module' (App emptyAnno r.called args))
  firstWorkedOut r = \case
    [] -> pure (AtOutset (prettyLayout (App emptyAnno r.called [])), Nothing)
    [one] -> one
    one : more -> one >>= \case
      (asked, Just rp) | workedOut rp.rpStanding -> pure (asked, Just rp)
      _ -> firstWorkedOut r more
  workedOut = \case NotEvaluated _ -> False; _ -> True

-- | A few values of a rule's inputs: those a proof about it would be checked
-- at. 'Left' says why there are none.
sampleInputs :: ProveEnv -> Rule -> Either Text [[Expr Resolved]]
sampleInputs program r = case lowerObligation program 1 params Answers call of
  Left why -> Left ("there are no sample values for its inputs: " <> why)
  Right ob ->
    let free = Map.fromList [ (fv.fvUnique, fv.fvSort) | fv <- ob.obFree ]
        values = [ (x, maybe [] (proofSamples ob) (Map.lookup (getUnique x) free)) | x <- names ]
     in case [ "`" <> nameToText (getOriginal x) <> "`" | (x, []) <- values ] of
          [] -> Right (map (map (.svExpr)) (combineValues 8 (map snd values)))
          none -> Left ("there is no sample value for its input " <> Text.intercalate ", " none <> ". Write a #TRACE that gives one.")
 where
  params = map fst r.inputs
  names = [ x | Input (x : _) _ <- params ]
  call = App emptyAnno r.called [ App emptyAnno x [] | x <- names ]

obligationsJson :: ObligationsReport -> Aeson.Value
obligationsJson r = Aeson.toJSON (map (reportJson r.config.showSteps) r.traces)

-- | A sentence for each thing that was asked for and is not listed.
unlistedNotes :: ObligationsReport -> [Text]
unlistedNotes r = map note r.unlisted
 where
  note = \case
    FromTrace c -> "A #TRACE produced no result and is not listed: " <> c
    AtOutset c -> "A contract produced no result and is not listed: " <> c

obligationsText :: ObligationsReport -> Text
obligationsText r = Text.intercalate "\n" (filter (not . Text.null)
  [ Text.unlines (leftOutLines plainStyle r.leftOut)
  , Text.intercalate "\n" (unlistedNotes r)
  , if not (null r.traces) then renderReports r.config.showSteps r.traces else if null r.unlisted then nothing else ""
  , if r.sampled then "The inputs shown for a contract that takes any are sample values.\n" else "" ])
 where
  nothing
    | r.config.everyContract = "Nothing to list: the file has no #TRACE directive and no contract (a rule that returns DEONTIC)."
    | otherwise = "Nothing to list: the file has no #TRACE directive. Add one, such as #TRACE `the contract` AT 0 WITH, or give "
        <> r.config.surface.option "all" <> " to list every contract as it stands before anything has happened."
