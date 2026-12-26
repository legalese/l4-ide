{-# LANGUAGE CPP #-}
-- | Query plan computation for WASM.
--
-- The planner is "L4.Decision.EditorQueryPlan", in jl4-query-plan, so that a
-- native test suite runs it; this module exports it to JavaScript as it is.
-- For a rule that may refuse to answer it gives the decline
-- ('L4.Refusal.PlanDecline') in place of a plan.
module QueryPlanWasm (l4QueryPlan, l4QueryPlanOf) where

import L4.Decision.EditorQueryPlan (l4QueryPlan, l4QueryPlanOf)

#if defined(wasm32_HOST_ARCH)
import qualified Data.Text as Text
import GHC.Wasm.Prim (JSString(..), fromJSString, toJSString)
import L4.API.CheckedSource (editorSource)
#endif

-- ----------------------------------------------------------------------------
-- JavaScript FFI Exports (WASM backend only)
-- ----------------------------------------------------------------------------

#if defined(wasm32_HOST_ARCH)

foreign export javascript "l4_query_plan"
  js_l4_query_plan :: JSString -> JSString -> JSString -> JSString -> IO JSString

js_l4_query_plan :: JSString -> JSString -> JSString -> JSString -> IO JSString
js_l4_query_plan source uri functionName bindingsJson = do
  checked <- editorSource $ Text.pack $ fromJSString source
  pure $ toJSString $ Text.unpack $
    l4QueryPlanOf checked
      (Text.pack $ fromJSString uri)
      (Text.pack $ fromJSString functionName)
      (Text.pack $ fromJSString bindingsJson)

#endif
