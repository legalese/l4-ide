{-# LANGUAGE OverloadedStrings #-}
-- | What a file that imports @negation-as-failure@ gets back, through the copy
-- compiled into the binary. 'l4Eval' resolves imports from the embedded
-- libraries only, as the browser editor does, so this fails when the library
-- is missing from the build or one of its functions changes its answer. The
-- golden suite reads the library from disk (JL4_LIBRARY_PATH) and would pass
-- either way. The library calls the prelude's @fromMaybe@, so this also fails
-- when 'l4Eval' evaluates an imported module without the modules it imports.
module NegationAsFailureSpec (spec) where

import Test.Hspec
import qualified Data.Aeson as Aeson
import qualified Data.Aeson.KeyMap as KeyMap
import Data.Foldable (for_, toList)
import Data.Text (Text)
import qualified Data.Text as Text
import qualified Data.Text.Encoding as Text

import L4.API (l4Eval)

-- | Each function, each input, and the answer it should give.
cases :: [(Text, Text, Text)]
cases =
  [ ("holds",    "JUST TRUE",  "TRUE")
  , ("holds",    "JUST FALSE", "FALSE")
  , ("holds",    "NOTHING",    "FALSE")
  , ("naf",      "JUST TRUE",  "FALSE")
  , ("naf",      "JUST FALSE", "TRUE")
  , ("naf",      "NOTHING",    "TRUE")
  , ("presumed", "JUST TRUE",  "TRUE")
  , ("presumed", "JUST FALSE", "FALSE")
  , ("presumed", "NOTHING",    "TRUE")
  ]

-- | The library alone, no @IMPORT prelude@, then one @#EVAL@ per case.
source :: Text
source = Text.unlines $
  "IMPORT `negation-as-failure`"
    : [ "#EVAL " <> fn <> " (" <> input <> ")" | (fn, input, _) <- cases ]

-- | The pretty-printed answer of each @#EVAL@, in source order, or why there
-- is none.
answers :: Text -> Either String [Text]
answers out = do
  json <- maybe (Left ("not JSON: " <> Text.unpack out)) Right
            (Aeson.decodeStrict (Text.encodeUtf8 out))
  results <- case json of
    Aeson.Object o
      | Just (Aeson.Bool True) <- KeyMap.lookup "success" o
      , Just (Aeson.Array rs) <- KeyMap.lookup "results" o -> Right (toList rs)
    _ -> Left ("the file did not check: " <> Text.unpack out)
  traverse answer results
 where
  answer (Aeson.Object r) | Just (Aeson.String t) <- KeyMap.lookup "result" r = Right (Text.strip t)
  answer r = Left ("a result with no answer: " <> show r)

spec :: Spec
spec = describe "IMPORT `negation-as-failure`, from the copy compiled into the binary" $ do
  out <- runIO (l4Eval source)
  it "checks, and answers every #EVAL" $
    fmap length (answers out) `shouldBe` Right (length cases)
  for_ (zip [0 :: Int ..] cases) $ \ (i, (fn, input, expected)) ->
    it (Text.unpack (fn <> " (" <> input <> ") is " <> expected)) $
      fmap (take 1 . drop i) (answers out) `shouldBe` Right [expected]
