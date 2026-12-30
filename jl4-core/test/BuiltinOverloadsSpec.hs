{-# LANGUAGE OverloadedStrings #-}

-- | The built-in names that a library of ours also gives a meaning
-- (legalese/l4-ide#1526). Where nothing says what such a name's operands are,
-- the checker reads the built-in meaning; what each of these does is shown in
-- jl4/examples/ok/builtin-beside-library.l4 and its neighbours. A library
-- that adds a name to this list needs a case there.
module BuiltinOverloadsSpec (spec) where

import Base
import qualified Base.Map as Map
import qualified Base.Text as Text
import L4.API.EmbeddedLibraries (embeddedLibraries)
import L4.Parser (execProgramParser)
import L4.Syntax
import L4.TypeCheck.Environment (initialEntityInfo, initialEnvironment)
import L4.TypeCheck.Types (CheckEntity (..))
import Test.Hspec

spec :: Spec
spec =
  it "are these, in these libraries" $ do
    let overloads =
          [ (name, [lib])
          | (lib, src) <- Map.toList embeddedLibraries
          , name <- builtinNamesDefined lib src
          ]
    Map.toList (Map.map (sort . nubOrd) (Map.fromListWith (<>) overloads))
      `shouldBe` [ ("__EQUALS__", ["prelude"])
                 , ("__GEQ__", ["datetime", "daydate", "prelude", "time"])
                 , ("__GT__", ["datetime", "daydate", "prelude", "time"])
                 , ("__LEQ__", ["datetime", "daydate", "prelude", "time"])
                 , ("__LT__", ["datetime", "daydate", "prelude", "time"])
                 , ("__MINUS__", ["daydate", "prelude", "time"])
                 , ("__PLUS__", ["daydate", "prelude"])
                 ]

builtinNamesDefined :: Text -> Text -> [Text]
builtinNamesDefined lib src =
  case execProgramParser (toNormalizedUri (Uri ("file:///" <> lib))) src of
    Left _ -> error ("cannot parse " <> Text.unpack lib)
    Right (MkModule _ _ top, _) ->
      [ rawNameToText raw
      | name <- inSection top
      , let raw = rawName name
      -- a built-in value, not a built-in type such as DATE
      , any isTerm (Map.findWithDefault [] raw initialEnvironment)
      ]
  where
    isTerm u = case Map.lookup u initialEntityInfo of
      Just (_, KnownTerm {}) -> True
      _ -> False
    inSection (MkSection _ _ _ _ decls) = decls >>= \case
      Decide _ (MkDecide _ _ (MkAppForm _ n _ _) _) -> [n]
      Assume _ (MkAssume _ _ (MkAppForm _ n _ _) _ _) -> [n]
      Section _ inner -> inSection inner
      _ -> []
