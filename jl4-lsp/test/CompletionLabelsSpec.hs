-- | How the editor spells the names it offers.
--
-- A built-in is offered as the keyword it is: the type @LIST@ and the functions
-- @FETCH@ and @ENV@ are written bare, and choosing one inserts what the parser
-- reads. A name that a user wrote and that spells a keyword, such as a function
-- called @`LESS`@, is offered with its backticks, or choosing it would insert a
-- keyword where a name is wanted. The type variable of a built-in polymorphic
-- type is shown as @A@ in the detail, as it is in the checker's messages.
--
-- Each case type-checks a module through the real oneshot pipeline, and asks
-- 'completions' after a prefix typed in a comment.
module CompletionLabelsSpec (spec) where

import qualified Data.Text as T
import qualified Data.Text.Mixed.Rope as Rope

import Language.LSP.Protocol.Types
  ( CompletionItem (..)
  , CompletionItemKind (..)
  , CompletionItemLabelDetails (..)
  , Position (..)
  , VersionedTextDocumentIdentifier (..)
  , toNormalizedUri
  )

import LSP.L4.Actions (completions, fuzzyFilter)
import LSP.L4.Rules (TypeCheckResult (..))

import CheckSource (checkSource)

import Test.Hspec

source :: T.Text
source = T.unlines
  [ "GIVEN xs IS A LIST OF NUMBER"
  , "GIVETH A NUMBER"
  , "DECIDE `len` xs IS 1"
  , ""
  , "GIVEN n IS A NUMBER"
  , "GIVETH A NUMBER"
  , "DECIDE `LESS` n IS n PLUS 1"
  , ""
  , "GIVEN n IS A NUMBER"
  , "GIVETH A NUMBER"
  , "DECIDE `ENV` n IS n PLUS 2"
  , ""
  , "GIVEN n IS A NUMBER"
  , "GIVETH A NUMBER"
  , "DECIDE `LIST` n IS n PLUS 3"
  , ""
  , "-- LI"
  , "-- FE"
  , "-- EN"
  , "-- LE"
  , "-- JU"
  , "-- EM"
  ]

-- | The cursor just after the prefix typed in the comment line @-- prefix@.
cursorAfter :: T.Text -> Position
cursorAfter prefix =
  case [ i | (i, l) <- zip [0 ..] (T.lines source), l == "-- " <> prefix ] of
    i : _ -> Position i (fromIntegral (T.length prefix + 3))
    [] -> error ("no line of the source types " <> T.unpack prefix)

spec :: Spec
spec = do
  (verDoc, tc) <- runIO (checkSource "completion-labels" source)
  let nuri = toNormalizedUri verDoc._uri
      -- What is offered after a prefix, as (label, detail) of every item that is
      -- not the keyword's own: a keyword is offered by its name, and the list
      -- offers that beside the entity.
      offered prefix =
        [ (item._label, maybe "" (maybe "" id . (._detail)) item._labelDetails)
        | item <- completions (Rope.fromText source) nuri tc (cursorAfter prefix)
        , item._kind /= Just CompletionItemKind_Keyword
        ]
      labelsOf prefix name = [l | (l, _) <- offered prefix, T.filter (/= '`') l == name]
  describe "completion labels" do
    it "type-checks the module" $ tc.success `shouldBe` True

    it "offers the built-in type LIST bare and a function that a user called LIST with its backticks" $
      labelsOf "LI" "LIST" `shouldMatchList` ["LIST", "`LIST`"]

    it "offers the built-in function FETCH bare" $
      labelsOf "FE" "FETCH" `shouldBe` ["FETCH"]

    -- A user's function called `ENV` is not the built-in ENV: the list tells
    -- them apart by what each is, not by how it is spelled.
    it "offers the built-in ENV bare and a function that a user called ENV with its backticks" $
      labelsOf "EN" "ENV" `shouldMatchList` ["ENV", "`ENV`"]

    it "offers a function that a user called LESS with its backticks" $
      labelsOf "LE" "LESS" `shouldBe` ["`LESS`"]

    it "offers an ordinary name as it is" $
      labelsOf "LE" "len" `shouldBe` ["len"]

  describe "completion details" do
    it "shows the type variable of a built-in polymorphic function as A" $
      lookup "JUST" (offered "JU") `shouldBe` Just " IS A FOR ALL A FUNCTION FROM A TO MAYBE OF A"

    it "shows the type variable of a built-in polymorphic constant as A" $
      lookup "EMPTY" (offered "EM") `shouldBe` Just " IS A FOR ALL A LIST OF A"

  describe "matching the names to what is typed" $ do
    it "offers the names that have the typed letters in order, in either case" $
      fuzzyFilter "ml" id ["Scala", "OCaml", "Standard ML", "lm"]
        `shouldBe` ["OCaml", "Standard ML"]

    it "puts the names where the letters stand together first" $
      fuzzyFilter "is" id ["in sum", "list", "DISTINCT"]
        `shouldBe` ["list", "DISTINCT", "in sum"]

    it "offers every name when nothing is typed" $
      fuzzyFilter "" id ["b", "a"] `shouldBe` ["b", "a"]
