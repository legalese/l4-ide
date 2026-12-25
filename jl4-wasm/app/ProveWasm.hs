{-# LANGUAGE BlockArguments, CPP, LambdaCase, OverloadedRecordDot #-}
{-# LANGUAGE NumericUnderscores, OverloadedStrings #-}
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
module ProveWasm (l4Prove, l4ProveAt, l4ProvePlaces, AskSolver) where

import qualified Data.Aeson as Aeson
import Data.Aeson ((.=))
import qualified Data.Digest.Pure.SHA as SHA
import qualified Data.ByteString.Lazy as LBS
import qualified Data.Text as Text
import Control.Concurrent (ThreadId, forkIOWithUnmask, killThread)
import Control.Concurrent.MVar (MVar, modifyMVar, newEmptyMVar, newMVar, putMVar, readMVar)
import Control.Exception (SomeException, try)
import Data.Char (toUpper)
import Data.Foldable (for_)
import Data.Functor ((<&>))
import Data.Text (Text)
import qualified Data.Text.Encoding as TextEnc
import qualified Data.Text.Lazy as LazyText
import qualified Data.Text.Lazy.Encoding as LazyText

import System.FilePath (takeBaseName)
import System.IO.Unsafe (unsafePerformIO)
import System.Timeout (timeout)
import Text.Megaparsec.Unicode (charLength)

import L4.API (proveInputFromSource)
import L4.EvaluateLazy (EvalConfig)
import L4.Parser.SrcSpan (SrcPos (..), SrcRange (..))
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
  , pcTotal = Nothing
  , pcEvalConfig = ec
  , pcDigest = Text.pack . SHA.showDigest . SHA.sha256 . LBS.fromStrict . TextEnc.encodeUtf8
  }

-- | A verdict on every @#ASSERT@ of the source: the report @l4 prove@ prints,
-- and the records @l4 prove --json@ prints, under the file name given.
l4Prove :: Text -> Text -> AskSolver -> Text -> Text -> Int -> IO Text
l4Prove name version ask file source secs = proveInputFromSource (moduleNameOf file) source >>= \case
  Left diagnostics -> pure (encodeJson (Aeson.object ["success" .= False, "diagnostics" .= diagnostics]))
  Right (ec, inp) -> do
    let prepared = prepare inp
        chain = Chain (restating (Solver name version ask)) Nothing
        path = Text.unpack file
    rows <- proveRows (config secs ec) (Just chain) prepared
    let records = rowsJson (config secs ec).pcDigest path prepared rows
    solverLines <- if needsSolver prepared then solverFooter rows chain else pure []
    pure $ encodeJson $ Aeson.object
      [ "success" .= True
      , "rows" .= records
        -- the same records, each as the line @--json@ prints: JavaScript's
        -- numbers would round a large one in "rows"
      , "lines" .= map encodeJson records
      , "report" .= render path rows prepared.prRefusedCount (crossModuleNames prepared) solverLines
      ]

-- | Where the @#ASSERT@s are that a solver can be asked about, or that would
-- be asked about if they could be put to one: not those that the evaluator
-- decides. None for a source that does not check, whose errors the editor shows
-- already. Positions are an editor's: lines and UTF-16 units, counted from 0.
l4ProvePlaces :: Text -> Text -> IO Text
l4ProvePlaces file source = preparedOnce file source <&> \case
  Nothing -> "[]"
  Just (_, prepared) -> encodeJson [ rangeJson source r | r <- undecidedPlaces prepared ]

-- | The verdict on the @#ASSERT@ at a position, one of 'l4ProvePlaces', or
-- @null@ where that says there is none.
--
-- The text is the report's own of that row, laid out as VS Code lays out a
-- proof when the pointer rests on an assertion. It does not name the solver's
-- version: the page may load the solver only when it is first asked, and so
-- know the version only afterwards. The page adds it.
--
-- @settled@ says whether it is a proof or a counterexample. Anything else may
-- come out otherwise another time.
--
-- A solver has the seconds given, and the questions and the evaluator's check
-- of the answer three times as many together, once the source is prepared: the
-- evaluator keeps no clock of its own.
l4ProveAt :: Text -> AskSolver -> Text -> Text -> Int -> Int -> Int -> IO Text
l4ProveAt name ask file source line character secs = preparedOnce file source >>= \case
  Nothing -> pure "null"
  Just (ec, prepared) -> case undecidedAt (fromEditor source line character) prepared of
    Nothing -> pure "null"
    Just (r, one) -> do
      done <- timeout (3 * secs * 1_000_000) $
        proveRows (config secs ec) (Just (Chain (restating (Solver name name ask)) Nothing)) one
      let result = maybe late (\rows -> [ x.rowResult | x <- rows ]) done
      pure $ encodeJson $ Aeson.object
        [ "settled" .= any (\case { Proved _ -> True; Refuted {} -> True; _ -> False }) result
        , "range" .= rangeJson source r
        , "text" .= Text.intercalate "\n\n"
            ( concatMap (\v -> headline v : meaning v) result
                <> map sentence (maybe [lateNote] (concatMap rowNotes) done <> unchecked (crossModuleNames one)) )
        ]
 where
  late = [Unknown lateNote]
  lateNote = "there was no verdict within " <> Text.pack (show (3 * secs)) <> " seconds, the solver's time and L4's own together"
  headline = \case
    v@(Proved _) | holdsVacuously v -> "\x26A0\xFE0F assertion is proved, but only because its premises never hold"
                 | otherwise -> "\x2705 assertion is proved"
    Refuted {} -> "\x274C assertion is refuted"
    Unknown _ -> "\x2754 assertion is undecided"
    Defect _ -> "\x26A0\xFE0F assertion is undecided: a bug in l4 prove, please report it"
    Decided {} -> "assertion is decided by evaluation"
  -- in VS Code's words
  meaning = \case
    v@(Proved _) | not (holdsVacuously v) -> ["No value of what it reads makes it FALSE or makes it RAISE."]
    _ -> []
  -- in the report's words, for what this assertion reads
  unchecked names =
    [ "imported rules followed without the safety check, which reads only this file: " <> Text.intercalate ", " [ "`" <> n <> "`" | n <- names ] | not (null names) ]
  sentence t = case Text.uncons t of
    Just (c, more) -> Text.cons (toUpper c) more <> (if Text.isSuffixOf "." t then "" else ".")
    Nothing -> t

-- | An editor's position as L4's. They count lines from 0 and from 1, and
-- columns differently: an editor in UTF-16 units, and L4 as megaparsec does, a
-- wide character (Chinese, or an emoji) as two.
fromEditor :: Text -> Int -> Int -> SrcPos
fromEditor source line character = MkSrcPos (line + 1) (1 + go character (Text.unpack (lineOf source line)))
 where
  go n = \case
    c : cs | n > 0 -> charLength c + go (n - utf16 c) cs
    _ -> max 0 n

rangeJson :: Text -> SrcRange -> Aeson.Value
rangeJson source r = Aeson.object [ "start" .= position r.start, "end" .= position r.end ]
 where
  position p = Aeson.object [ "line" .= (p.line - 1), "character" .= go (p.column - 1) (Text.unpack (lineOf source (p.line - 1))) ]
  go n = \case
    c : cs | n > 0 -> utf16 c + go (n - charLength c) cs
    _ -> max 0 n

lineOf :: Text -> Int -> Text
lineOf source n = Text.concat (take 1 (drop n (Text.splitOn "\n" source)))

utf16 :: Char -> Int
utf16 c = if c > '\xFFFF' then 2 else 1

-- | A source checked, evaluated and lowered, or the last one if it is of the
-- same file name and text: a reader's pointer goes from one assertion to the
-- next before the text changes. 'Nothing' for a source that does not check.
--
-- One source at a time. A second caller about the same one waits for the work
-- under way; one about another source ends it, since the text has changed, and
-- those who waited for it get 'Nothing'.
preparedOnce :: Text -> Text -> IO (Maybe (EvalConfig, Prepared))
preparedOnce file source = do
  work <- modifyMVar latest \now -> case now of
    Just w | w.workOn == (file, source) -> pure (now, w)
    _ -> do
      for_ now (killThread . (.workBy))
      found <- newEmptyMVar
      by <- forkIOWithUnmask \unmask ->
        try (unmask (either (const Nothing) (Just . fmap prepare) <$> proveInputFromSource (moduleNameOf file) source))
          >>= putMVar found . either (\(_ :: SomeException) -> Nothing) id
      let w = Work { workOn = (file, source), workBy = by, workFound = found }
      pure (Just w, w)
  readMVar work.workFound

data Work = Work
  { workOn    :: (Text, Text)
  , workBy    :: ThreadId
  , workFound :: MVar (Maybe (EvalConfig, Prepared))
  }

latest :: MVar (Maybe Work)
latest = unsafePerformIO (newMVar Nothing)
{-# NOINLINE latest #-}

moduleNameOf :: Text -> Text
moduleNameOf = Text.pack . takeBaseName . Text.unpack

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

-- | @l4_prove_places(source, file)@
foreign export javascript "l4_prove_places"
  js_l4_prove_places :: JSString -> JSString -> IO JSString

js_l4_prove_places :: JSString -> JSString -> IO JSString
js_l4_prove_places source file = toJSString . Text.unpack <$> l4ProvePlaces (t file) (t source)
 where
  t = Text.pack . fromJSString

-- | @l4_prove_at(source, file, line, character, solverName, ask, seconds)@
foreign export javascript "l4_prove_at"
  js_l4_prove_at :: JSString -> JSString -> Int -> Int -> JSString -> JSVal -> Int -> IO JSString

js_l4_prove_at :: JSString -> JSString -> Int -> Int -> JSString -> JSVal -> Int -> IO JSString
js_l4_prove_at source file line character name ask secs =
  toJSString . Text.unpack
    <$> l4ProveAt (t name) (askJs ask) (t file) (t source) line character secs
 where
  t = Text.pack . fromJSString

#endif
