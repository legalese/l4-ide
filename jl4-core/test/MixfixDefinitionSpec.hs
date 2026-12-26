{-# LANGUAGE OverloadedStrings #-}
{-# LANGUAGE OverloadedRecordDot #-}
-- | Go to definition ('L4.FindDefinition.findDefinition', which the language
-- server and the web editor both answer with) from a word of a mixfix call
-- lands on the rule's definition, in the same file or an imported one.
module MixfixDefinitionSpec (spec) where

import Test.Hspec
import Data.Text (Text)
import qualified Data.Text as Text
import L4.API.VirtualFS
import L4.FindDefinition (findDefinition)
import L4.Parser.SrcSpan (SrcPos (..), SrcRange (..), inRange)

-- | Two mixfix rules and a call of each.
rules :: Text
rules = Text.unlines
  [ "GIVEN x IS A NUMBER, y IS A NUMBER"
  , "GIVETH A NUMBER"
  , "x `plus` y MEANS x PLUS y"
  , ""
  , "GIVEN x IS A NUMBER, low IS A NUMBER, high IS A NUMBER"
  , "GIVETH A BOOLEAN"
  , "x `lies between` low `up to` high MEANS x AT LEAST low AND x AT MOST high"
  , ""
  , "#EVAL 3 `plus` 4"
  , "#EVAL 5 `lies between` 1 `up to` 10"
  ]

-- | The position of the second character of the first @needle@ on 1-indexed
-- line @l@ of @source@: a position inside that word.
inside :: Text -> Int -> Text -> SrcPos
inside source l needle =
  let (preceding, _) = Text.breakOn needle (Text.lines source !! (l - 1))
  in MkSrcPos l (Text.length preceding + 2)

-- | Where go to definition from @pos@ in @source@ lands, with the URI of the
-- checked module.
definitionIn :: VFS -> Text -> SrcPos -> IO (Maybe SrcRange, SrcRange -> Bool)
definitionIn vfs source pos =
  case checkWithImports vfs source of
    Left errs -> fail ("Type check failed: " <> show errs)
    Right r -> pure (findDefinition pos r.tcdModule, \range -> range.moduleUri == r.tcdUri)

-- | Go to definition from @from@ lands on a range of the same file that holds
-- @to@.
landsOn :: Text -> SrcPos -> SrcPos -> Expectation
landsOn source from to = do
  (found, sameFile) <- definitionIn emptyVFS source from
  case found of
    Nothing -> expectationFailure "go to definition found nothing"
    Just range -> do
      range `shouldSatisfy` sameFile
      range `shouldSatisfy` inRange to

spec :: Spec
spec = describe "Go to definition from a mixfix call" $ do
  it "goes from the call's word to the rule" $
    landsOn rules (inside rules 9 "plus") (inside rules 3 "plus")

  it "goes from the first word of a call with two words to the rule" $
    landsOn rules (inside rules 10 "lies between") (inside rules 7 "lies between")

  it "goes from the later word of a call with two words to the rule" $
    landsOn rules (inside rules 10 "up to") (inside rules 7 "lies between")

  it "stays on the rule's word at the definition" $
    landsOn rules (inside rules 3 "plus") (inside rules 3 "plus")

  it "goes to a rule under a heading" $ do
    let source = "§ `Ranges`\n\n" <> rules
    landsOn source (inside source 12 "lies between") (inside source 9 "lies between")

  it "goes to a rule in an imported module" $ do
    let source = "IMPORT ranges\n\n#EVAL 5 `lies between` 1 `up to` 10\n"
    (found, sameFile) <- definitionIn (vfsFromList [("ranges", rules)]) source (inside source 3 "lies between")
    case found of
      Nothing -> expectationFailure "go to definition found nothing"
      Just range -> do
        range `shouldNotSatisfy` sameFile
        range `shouldSatisfy` inRange (inside rules 7 "lies between")

  it "goes from a call of a rule that is not mixfix to the rule" $ do
    let source = "GIVEN x IS A NUMBER\nGIVETH A NUMBER\ndouble x MEANS x TIMES 2\n\n#EVAL double 4\n"
    landsOn source (inside source 5 "double") (inside source 3 "double")

  -- A name holds an @nlg annotation after it as a hidden cluster too, but the
  -- annotation is not a word of the name.
  it "finds nothing in an @nlg annotation" $ do
    let source = Text.unlines
          [ "GIVEN x IS A NUMBER, y IS A NUMBER"
          , "GIVETH A NUMBER"
          , "`the greater of` x y @nlg the greater of %x% and %y%"
          , "  MEANS IF x >= y THEN x ELSE y"
          ]
    (found, _) <- definitionIn emptyVFS source (inside source 3 "and")
    found `shouldBe` Nothing

  it "goes to a library rule" $ do
    let source = "IMPORT daydate\n\n#EVAL Date 1 6 2024 `is before` Date 31 12 2024\n"
    (found, sameFile) <- definitionIn emptyVFS source (inside source 3 "is before")
    library <- maybe (fail "no daydate library") pure (lookupEmbeddedLibrary "daydate")
    case found of
      Nothing -> expectationFailure "go to definition found nothing"
      Just range -> do
        range `shouldNotSatisfy` sameFile
        Text.lines library !! (range.start.line - 1) `shouldSatisfy` Text.isInfixOf "`is before`"
