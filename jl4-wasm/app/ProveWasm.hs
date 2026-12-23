{-# LANGUAGE BlockArguments, CPP, LambdaCase, OverloadedRecordDot #-}
{-# LANGUAGE OverloadedStrings #-}
-- | @l4 prove@ in the browser: the engine of "L4.Prove.Engine", with a solver
-- that the page supplies.
--
-- The page passes a JavaScript function from a script and a time limit to a
-- promise of the solver's printed answer. L4 writes the script, awaits the
-- answer, and checks it with its own evaluator exactly as the command line
-- does (R-V5): a counterexample is run, and a proof is tried at sample points,
-- so a proof still rests on the solver, as it does there. Evaluation never
-- calls the solver.
--
-- The time limit is passed to the page's function, which has to keep it: L4
-- waits for the promise for as long as it takes to settle.
--
-- EXPERIMENTAL: see experiments/axeyum/README.md.
module ProveWasm (l4Prove, AskSolver) where

import qualified Data.Aeson as Aeson
import Data.Aeson ((.=))
import qualified Data.Digest.Pure.SHA as SHA
import qualified Data.ByteString.Lazy as LBS
import qualified Data.Text as Text
import Data.Text (Text)
import qualified Data.Text.Encoding as TextEnc
import qualified Data.Text.Lazy as LazyText
import qualified Data.Text.Lazy.Encoding as LazyText

import System.FilePath (takeBaseName)

import L4.API (proveInputFromSource)
import L4.EvaluateLazy (EvalConfig)
import L4.Prove.Engine
import L4.Prove.Restate (restating)

#if defined(wasm32_HOST_ARCH)
import GHC.Wasm.Prim (JSString (..), JSVal, fromJSString, toJSString)
#endif

-- | A script and a limit in seconds, to what the solver printed, or why it
-- gave no answer.
type AskSolver = Int -> Text -> IO (Either Text Text)

config :: Int -> EvalConfig -> ProveConfig
config secs ec = ProveConfig
  { pcTimeout = secs
  , pcEvalConfig = ec
  , pcDigest = Text.pack . SHA.showDigest . SHA.sha256 . LBS.fromStrict . TextEnc.encodeUtf8
  }

-- | A verdict on every @#ASSERT@ of the source: the report @l4 prove@ prints,
-- and the records @l4 prove --json@ prints, under the file name given.
l4Prove :: Text -> Text -> AskSolver -> Text -> Text -> Int -> IO Text
l4Prove name version ask file source secs = proveInputFromSource (Text.pack (takeBaseName (Text.unpack file))) source >>= \case
  Left diagnostics -> pure (encodeJson (Aeson.object ["success" .= False, "diagnostics" .= diagnostics]))
  Right (ec, inp) -> do
    let prepared = prepare inp
        chain = Chain (restating (Solver name version ask)) Nothing
        path = Text.unpack file
    rows <- proveRows (config secs ec) (Just chain) prepared
    let records = rowsJson path prepared rows
    solverLines <- if needsSolver prepared then solverFooter rows chain else pure []
    pure $ encodeJson $ Aeson.object
      [ "success" .= True
      , "rows" .= records
        -- the same records, each as the line @--json@ prints: JavaScript's
        -- numbers would round a large one in "rows"
      , "lines" .= map encodeJson records
      , "report" .= render path rows prepared.prRefusedCount (crossModuleNames prepared) solverLines
      ]

encodeJson :: Aeson.ToJSON a => a -> Text
encodeJson = LazyText.toStrict . LazyText.decodeUtf8 . Aeson.encode

-- ----------------------------------------------------------------------------
-- JavaScript FFI (WASM backend only)
-- ----------------------------------------------------------------------------

#if defined(wasm32_HOST_ARCH)

-- A safe import of a promise suspends this Haskell thread until it settles, so
-- the page stays responsive while a worker solves. The page's function resolves
-- to {ok: text} or {error: text}; the wrapper turns a rejection, and anything
-- else, into the latter, so a solver that dies is "no answer" and never an
-- exception in L4.
foreign import javascript safe
  "try { const r = await $1($2, $3); return typeof r?.ok === 'string' ? 'O' + r.ok : 'E' + (r?.error ?? 'the page gave no answer from the solver'); } catch (e) { return 'E' + String(e); }"
  js_ask :: JSVal -> JSString -> Int -> IO JSString

askJs :: JSVal -> AskSolver
askJs f secs script = do
  r <- Text.pack . fromJSString <$> js_ask f (toJSString (Text.unpack script)) secs
  pure case Text.uncons r of
    Just ('O', out) -> Right out
    Just (_, why) -> Left why
    Nothing -> Left "the page's solver returned nothing"

-- | @l4_prove(source, file, solverName, solverVersion, ask, seconds)@
foreign export javascript "l4_prove"
  js_l4_prove :: JSString -> JSString -> JSString -> JSString -> JSVal -> Int -> IO JSString

js_l4_prove :: JSString -> JSString -> JSString -> JSString -> JSVal -> Int -> IO JSString
js_l4_prove source file name version ask secs =
  toJSString . Text.unpack
    <$> l4Prove (t name) (t version) (askJs ask) (t file) (t source) secs
 where
  t = Text.pack . fromJSString

#endif
