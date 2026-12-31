-- | What the editor offers where an IMPORT stands under a § heading: its names
-- are in scope in that section and the ones under it, so they are offered
-- there, and not in the rest of the file.
module SectionImportCompletionSpec (spec) where

import qualified Data.Text as T
import qualified Data.Text.Mixed.Rope as Rope

import Language.LSP.Protocol.Types
  ( CompletionItem (..)
  , Position (..)
  , VersionedTextDocumentIdentifier (..)
  , toNormalizedUri
  )

import LSP.L4.Actions (completions)
import LSP.L4.Rules (TypeCheckResult (..))

import CheckSource (checkSourceBeside)

import Test.Hspec

shapes, source :: T.Text
shapes = T.unlines
  [ "DECLARE Shape HAS"
  , "  sidecount IS A NUMBER"
  ]
source = T.unlines
  [ "§ `Shapes`"
  , "IMPORT `section-import-shapes`"
  , "`square` MEANS Shape WITH sidecount IS 4"
  , "-- sidec"
  , "§§ `More shapes`"
  , "-- sidec"
  , "§ `Colours`"
  , "-- sidec"
  , "-- squa"
  ]

spec :: Spec
spec = do
  (verDoc, tc) <- runIO (checkSourceBeside [("section-import-shapes", shapes)] "section-import-completion" source)
  let offered ln =
        [ item._label
        | item <- completions (Rope.fromText source) (toNormalizedUri verDoc._uri) tc
            (Position (fromIntegral (ln - 1)) (fromIntegral (T.length (T.lines source !! (ln - 1)))))
        ]
  describe "completions and an IMPORT under a heading" do
    it "type-checks the module" $ tc.success `shouldBe` True

    it "offers its names in the section and in the sections under it" do
      offered 4 `shouldContain` ["sidecount"]
      offered 6 `shouldContain` ["sidecount"]

    it "does not offer them in another section" $
      offered 8 `shouldNotContain` ["sidecount"]

    it "offers the file's own names in every section" $
      offered 9 `shouldContain` ["square"]
