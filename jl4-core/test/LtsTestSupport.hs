{-# LANGUAGE OverloadedRecordDot #-}
{-# LANGUAGE OverloadedStrings #-}

-- | What the specs of the what-if and the list share: a source text in, a rig
-- and its traces out.
module LtsTestSupport
  ( rigOf
  , loadTraces
  ) where

import qualified Data.Text as Text

import L4.API.VirtualFS (checkWithImports, emptyVFS)
import L4.Import.Resolution (TypeCheckWithDepsResult (..))
import L4.EvaluateLazy (resolveEvalConfig)
import L4.EvaluateLazy.Machine (emptyEnvironment)
import L4.Lts.WhatIf (Rig (..), Trace, tracesOf)
import L4.TracePolicy (apiDefaultPolicy)

import Test.Hspec (expectationFailure)

import ContractSource (fixedNow)

-- | Typecheck a one-module source (no imports) into a rig.
rigOf :: Text.Text -> IO Rig
rigOf src = do
  cfg <- resolveEvalConfig (Just fixedNow) apiDefaultPolicy
  case checkWithImports emptyVFS src of
    Left errs -> do
      expectationFailure ("typecheck failed: " <> show errs)
      fail "typecheck failed"
    Right r -> pure MkRig
      { rigConfig = cfg
      , rigEntityInfo = r.tcdEntityInfo
      , rigEnv = emptyEnvironment
      , rigModule = r.tcdModule
      }

-- | The rig, and the module's own traces in order.
loadTraces :: Text.Text -> IO (Rig, [Trace])
loadTraces src = do
  rig <- rigOf src
  pure (rig, tracesOf rig.rigModule)
