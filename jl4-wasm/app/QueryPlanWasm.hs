{-# LANGUAGE CPP #-}
-- | Query plan computation for WASM: the JavaScript export of the web
-- editor's query planner, 'L4.Decision.EditorQueryPlan.l4QueryPlan', and of
-- its Interview, 'L4.Decision.EditorQueryPlan.l4Ask'.
module QueryPlanWasm (l4QueryPlan, l4Ask) where

import L4.Decision.EditorQueryPlan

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

-- | The Interview: the next question for a rule, given the values of its inputs (a
-- JSON object by name) and the answers to boxes (a JSON object by atomId).
foreign export javascript "l4_ask"
  js_l4_ask :: JSString -> JSString -> JSString -> JSString -> JSString -> IO JSString

js_l4_ask :: JSString -> JSString -> JSString -> JSString -> JSString -> IO JSString
js_l4_ask source uri functionName valuesJson answersJson = do
  checked <- editorSource $ Text.pack $ fromJSString source
  toJSString . Text.unpack <$>
    l4AskOf checked
      (Text.pack $ fromJSString uri)
      (Text.pack $ fromJSString functionName)
      (Text.pack $ fromJSString valuesJson)
      (Text.pack $ fromJSString answersJson)

#endif
