{-# LANGUAGE ExplicitNamespaces #-}

-- | The outline of a document (@textDocument/documentSymbol@), as a client
-- meets it: the icon of an input is chosen from the input's type.
--
-- The icon was chosen from the text the type prints as, by its first words.
-- The printer brackets a type argument that has arguments of its own, so
-- @MAYBE (LIST OF NUMBER)@ prints as @MAYBE OF (LIST OF NUMBER)@, and the list
-- icon was lost. The handler is part of the server and not of the library this
-- suite uses, so these examples start @jl4-lsp@ and speak the protocol to it, as
-- "FileCheckedSpec" does.
module DocumentSymbolSpec (spec) where

import Data.Aeson (Value, object, (.!=), (.:), (.:?), (.=))
import qualified Data.Aeson as Aeson
import Data.Aeson.Types (Parser, parseMaybe)
import Data.Text (Text)
import qualified Data.Text as Text
import Language.LSP.Protocol.Types (SymbolKind (..))

import FileCheckedSpec (await, awaitChecked, docUri, ofVersion, open, send, withClientUsing)

import Test.Hspec

-- | A rule with an input of each kind the outline gives an icon to, and the
-- types that nest one type in another.
rules :: Text
rules =
  Text.unlines
    [ "GIVEN flag IS A BOOLEAN"
    , "      count IS A NUMBER"
    , "      note IS A STRING"
    , "      items IS A LIST OF NUMBER"
    , "      `optional count` IS A MAYBE NUMBER"
    , "      `optional items` IS A MAYBE (LIST OF NUMBER)"
    , "      `optional optional items` IS A MAYBE (MAYBE (LIST OF NUMBER))"
    , "      rows IS A LIST OF (LIST OF NUMBER)"
    , "      `optional rows` IS A MAYBE (LIST OF (LIST OF NUMBER))"
    , "      `optional note` IS A MAYBE STRING"
    , "      `an either` IS AN EITHER STRING NUMBER"
    , "GIVETH A NUMBER"
    , "`the rule` flag count note items `optional count` `optional items` `optional optional items` rows `optional rows` `optional note` `an either` MEANS 0"
    , ""
    , "ASSUME `an assumed list` IS A MAYBE (LIST OF STRING)"
    ]

-- | What the outline says of the document: the name and the icon of each
-- symbol, and of each symbol's children, as the protocol writes them.
outline :: Value -> Maybe [(Text, Value, [(Text, Value)])]
outline = parseMaybe $ Aeson.withObject "answer" \o -> do
  symbols <- o .: "result" :: Parser [Value]
  mapM symbol symbols
 where
  symbol = Aeson.withObject "symbol" \s -> do
    name <- s .: "name"
    kind <- s .: "kind"
    children <- s .:? "children" .!= []
    (name,kind,) <$> mapM child children
  child = Aeson.withObject "child" \c -> (,) <$> c .: "name" <*> c .: "kind"

spec :: Spec
spec = describe "textDocument/documentSymbol" do
  it "gives an input the icon of its type, through a MAYBE and a bracket" do
    withClientUsing (\_ -> pure ([], [])) (object []) \server -> do
      open server "outline" 1 rules
      _ <- awaitChecked server "outline" (ofVersion 1)
      send server $ object
        [ "jsonrpc" .= ("2.0" :: Text)
        , "id" .= (7001 :: Int)
        , "method" .= ("textDocument/documentSymbol" :: Text)
        , "params" .= object ["textDocument" .= object ["uri" .= docUri server "outline"]]
        ]
      said <- await server (\m -> parseMaybe (Aeson.withObject "answer" (.: "id")) m == Just (7001 :: Int))
      symbols <- maybe (fail ("not an outline: " <> show (last said))) pure (outline (last said))
      let inputs = concat [ children | ("the rule", _, children) <- symbols ]
          icon k = Aeson.toJSON k
      inputs
        `shouldBe` [ ("flag", icon SymbolKind_Boolean)
                   , ("count", icon SymbolKind_Number)
                   , ("note", icon SymbolKind_String)
                   , ("items", icon SymbolKind_Array)
                   , ("optional count", icon SymbolKind_Number)
                   , ("optional items", icon SymbolKind_Array)
                   , ("optional optional items", icon SymbolKind_Array)
                   , ("rows", icon SymbolKind_Array)
                   , ("optional rows", icon SymbolKind_Array)
                   , ("optional note", icon SymbolKind_String)
                   , ("an either", icon SymbolKind_TypeParameter)
                   ]
      [ kind | (name, kind, _) <- symbols, name == "an assumed list" ]
        `shouldBe` [icon SymbolKind_Array]
