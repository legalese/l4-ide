{-# LANGUAGE OverloadedStrings #-}

-- | @l4/exportDocument@, the document the VS Code extension's and the browser
-- editor's Render tab shows, as a client meets it.
--
-- The words a module chooses for its modals (@\@modals@, legalese/l4-ide#1132)
-- are read off the module's own token stream. @l4 render@ does that in the
-- command; this handler is a second place that builds a document, and a build
-- that leaves the words out prints the default ones in the tab while the
-- command prints the author's, with nothing to say so. These examples start the
-- real server and ask it, as the tab does.
module ExportDocumentSpec (spec) where

import Control.Concurrent.Chan (readChan)
import Control.Monad (when)
import Data.Aeson (Value (..), object, (.:), (.:?), (.=))
import qualified Data.Aeson as Aeson
import Data.Aeson.Types (Parser, parseMaybe)
import qualified Data.ByteString.Lazy as LBS
import Data.Maybe (isJust)
import Data.Text (Text)
import qualified Data.Text as Text
import qualified Data.Text.Encoding as Text
import System.Timeout (timeout)

import FileCheckedSpec (Server (..), awaitChecked, docUri, ofVersion, open, send, withClientUsing)

import Test.Hspec

-- | Two rules: a @MUST@ that continues with a @MAY@, and a @SHANT@.
rules :: Text
rules = Text.unlines
  [ "IMPORT prelude"
  , ""
  , "DECLARE Party IS ONE OF Tenant, Landlord"
  , "DECLARE Act IS ONE OF `pay the rent`, `enter the flat`"
  , ""
  , "GIVETH A DEONTIC Party Act"
  , "`the rent duty` MEANS"
  , "  PARTY Tenant MUST `pay the rent` WITHIN 7"
  , "  HENCE PARTY Landlord MAY `enter the flat` WITHIN 3"
  , "  LEST BREACH BY Tenant"
  , ""
  , "GIVETH A DEONTIC Party Act"
  , "`the entry ban` MEANS"
  , "  PARTY Tenant SHANT `enter the flat`"
  ]

-- | The same, choosing the words of the clauses.
chosen :: Text
chosen = "@modals must=shall may=can must-not=\"shall not\"\n" <> rules

-- | The document the server builds for a file, as the tab asks for it: its text
-- and its JSON form.
exported :: Server -> String -> Int -> Text -> IO (Text, Text)
exported server name n source = do
  open server name 1 source
  _ <- awaitChecked server name (ofVersion 1)
  send server $ object
    [ "jsonrpc" .= ("2.0" :: Text)
    , "id" .= n
    , "method" .= ("l4/exportDocument" :: Text)
    , "params" .= object
        [ "verDocId" .= object ["uri" .= docUri server name, "version" .= (1 :: Int)]
        , "format" .= ("text" :: Text)
        ]
    ]
  answer <- timeout 120_000_000 (answerTo server n)
  case answer of
    Nothing -> fail "l4/exportDocument was not answered"
    Just value -> case parseMaybe result value of
      Just r -> pure r
      Nothing -> fail ("l4/exportDocument answered " <> show value)
 where
  result = Aeson.withObject "answer" \o -> do
    r <- o .: "result"
    content <- r .: "content"
    ir <- r .: "ir"
    pure (content, Text.decodeUtf8 (LBS.toStrict (Aeson.encode (ir :: Value))))

-- | The answer to request @n@; what else the server says meanwhile is passed over.
answerTo :: Server -> Int -> IO Value
answerTo server n = do
  message <- readChan server.inbox
  if isAnswerTo n message then pure message else answerTo server n

isAnswerTo :: Int -> Value -> Bool
isAnswerTo n = maybe False (== n) . parseMaybe \message -> do
  method <- Aeson.withObject "message" (.:? "method") message :: Parser (Maybe Text)
  when (isJust method) (fail "a message from the server, not an answer")
  Aeson.withObject "message" (.: "id") message

spec :: Spec
spec = describe "l4/exportDocument, the Render tab's document" do
  it "prints the words the file chooses for its modals, in its text and in its JSON form" do
    withClientUsing (\_ -> pure ([], [])) (object []) \server -> do
      (text, ir) <- exported server "chosen" 2 chosen
      text `shouldSatisfy` ("Tenant shall pay the rent within 7" `Text.isInfixOf`)
      text `shouldSatisfy` ("Landlord can enter the flat within 3" `Text.isInfixOf`)
      text `shouldSatisfy` ("Tenant shall not enter the flat" `Text.isInfixOf`)
      ir `shouldSatisfy` ("\"modalWord\":\"shall\"" `Text.isInfixOf`)
      ir `shouldSatisfy` ("\"modalSetting\":\"@modals\"" `Text.isInfixOf`)
      -- the modal itself is what it was
      ir `shouldSatisfy` ("\"modal\":\"must\"" `Text.isInfixOf`)

  it "prints the default words, and carries no word in its JSON form, for a file that chooses none" do
    withClientUsing (\_ -> pure ([], [])) (object []) \server -> do
      (text, ir) <- exported server "plain" 2 rules
      text `shouldSatisfy` ("Tenant must pay the rent within 7" `Text.isInfixOf`)
      text `shouldSatisfy` ("Landlord may enter the flat within 3" `Text.isInfixOf`)
      text `shouldSatisfy` ("Tenant must not enter the flat" `Text.isInfixOf`)
      ir `shouldNotSatisfy` ("modalWord" `Text.isInfixOf`)
