{-# LANGUAGE OverloadedRecordDot #-}
{-# LANGUAGE OverloadedStrings #-}

-- | How the text of a result grows with the obligations in it.
--
-- A @#TRACE@ whose events leave N obligations pending prints them as one
-- value, and an @#EVAL@ of a list prints them as one. The obligations that
-- follow the first are joined to it by the @AND@ or @OR@ of the result (a
-- @RAND@ or @ROR@ of the rule), or by a comma, so each starts partway along the
-- last line of the one before. 'L4.Print.prettyObligation' aligns the lines of
-- an obligation under its own PARTY (af90dee38e), so each obligation was
-- indented one line's width further than the one before, and N of them took
-- N-squared characters. Taking that @align@ out of main's printer and nothing
-- else made the text linear again (measured). Bytes on the stdout of @l4 run@,
-- at 8, 32 and 128 copies, on the printer before the change:
--
-- > a PARTY and an action:               2,238   31,663  494,962
-- > an obligation in its HENCE:          3,491   50,112  783,795
-- > a LIST of a PARTY and an action:     2,087   27,588  423,350
--
-- A list of obligations that each hold an obligation in their HENCE or LEST
-- is not covered: it took 3,256, 43,385 and 664,699 bytes, and still does.
--
-- Everything printed on one line, or in a group, has its soft line breaks
-- flattened, so the second half of this module holds the values and parts that
-- must keep their lines or their line breaks: they have to print as main
-- prints them. See 'L4.Print.prettyResidualObligation', the layout of @ValROp@
-- in the instance of 'L4.Print.LayoutPrinter' for
-- 'L4.Evaluate.ValueLazy.Value', and 'L4.Print.prettyTextHard'.
module ResidualPrintScaleSpec (spec) where

import Control.Monad (unless)
import Data.Foldable (for_)
import Data.Text (Text)
import qualified Data.Text as Text
import Data.Time (UTCTime (..), fromGregorian, secondsToDiffTime)
import Test.Hspec

import L4.API.VirtualFS (checkWithImports, vfsFromList)
import L4.EvaluateLazy (execEvalModuleWithEnv, prettyEvalDirectiveResult, resolveEvalConfig)
import L4.EvaluateLazy.Machine (emptyEnvironment)
import L4.Import.Resolution (TypeCheckWithDepsResult (..))
import L4.TracePolicy (apiDefaultPolicy)

spec :: Spec
spec = describe "the result of many obligations" $ do
  -- Linear is a factor of 16 from 8 copies to 128, and 4 from 128 to 512;
  -- N-squared is 256 and 16. The bounds are far from both on purpose, for a
  -- result that carries a constant besides: they are a test of the growth,
  -- not of the text.
  for_ shapes $ \(name, source, parties) ->
    describe ("of copies of " <> name) $ do
      it "has a size that grows with the number of copies, not with its square" $ do
        s8 <- size (source 8)
        s128 <- size (source 128)
        s512 <- size (source 512)
        unless (s128 < 40 * s8 && s512 < 8 * s128) $
          expectationFailure $
            "the printed result takes " <> show s8 <> " characters at 8 copies, "
              <> show s128 <> " at 128 and " <> show s512 <> " at 512; growing with the "
              <> "number of copies, 128 would be under " <> show (40 * s8) <> " and 512 under "
              <> show (8 * s128) <> "."

      -- A guard on the example above: it measures obligations that are there.
      it "holds every one of the copies" $ do
        printed <- printedResultOf (source 128)
        for_ parties $ \party ->
          (party, Text.count party printed) `shouldBe` (party, 128)

  -- One line has no column to keep.
  it "is on one line when no part of an obligation breaks a line" $ do
    printed <- printedResultOf (rand "PARTY Alice MUST act WITHIN 5" 8)
    length (Text.lines printed) `shouldBe` 1

  -- A BRANCH in the HENCE is laid out on lines of its own, so the obligation
  -- cannot go on one line, and keeps the lines it always had: each part of it
  -- under its PARTY, for 'L4.Parser.obligation' to read them back.
  it "keeps the lines of an obligation that holds a BRANCH, each part under its PARTY" $ do
    printed <- printedResultOf (Text.unlines
      [ "DECLARE Person IS ONE OF Alice, Bob"
      , "DECLARE Action IS ONE OF act, pay"
      , ""
      , "GIVETH A DEONTIC Person Action"
      , "`owe` MEANS"
      , "  PARTY Alice"
      , "  MUST act"
      , "  WITHIN 5"
      , "  HENCE"
      , "    BRANCH"
      , "      IF TRUE THEN FULFILLED"
      , "      OTHERWISE PARTY Bob MUST pay WITHIN 3"
      , ""
      , "#TRACE `owe` AT 0 WITH"
      , "  WAITUNTIL 1"
      ])
    case Text.lines printed of
      party : rest@(_ : _) -> do
        party `shouldSatisfy` ("PARTY Alice" `Text.isPrefixOf`)
        take 2 rest `shouldBe` ["MUST act", "WITHIN 4"]
      ls -> expectationFailure ("the obligation printed on " <> show (length ls) <> " lines, not several:\n" <> Text.unpack printed)

  -- The one line takes every part of an obligation as it is printed outside a
  -- line of its own, so a part that is laid out on lines, and cannot be read
  -- without them, has to keep them: a plain @vcat@ in such a part flattened to
  -- nothing in the group ('L4.Print.prettyResidualObligation') and printed
  -- @HENCE   zWHERE  DECIDE z IS  b@. The words are checked, not the spaces.
  describe "an obligation whose parts are laid out on lines" $ do
    it "keeps the words of a WHERE in its HENCE apart" $
      wordsOfResult
        [ "PARTY Alice MUST act WITHIN 5 HENCE (z WHERE z MEANS `b`)" ]
        `shouldReturn` Text.words "PARTY Alice MUST act WITHIN 4 HENCE z WHERE DECIDE z IS b"

    it "keeps the words of a WHERE that defines a function apart" $
      wordsOfResult
        [ "PARTY Alice MUST act WITHIN 5 HENCE (`pick` 1"
        , "  WHERE"
        , "    GIVEN n IS A NUMBER"
        , "    GIVETH A DEONTIC Person Action"
        , "    `pick` n MEANS `b`)"
        ]
        `shouldReturn` Text.words "PARTY Alice MUST act WITHIN 4 HENCE pick OF 1 WHERE GIVEN n IS NUMBER GIVETH DEONTIC OF Person, Action DECIDE pick n IS b"

    it "keeps the words of an event in its PROVIDED apart" $
      wordsOfResult
        [ "PARTY Alice MUST act PROVIDED ((PARTY Alice DOES act AT 1) EQUALS (PARTY Alice DOES act AT 1)) WITHIN 5" ]
        `shouldReturn` Text.words "PARTY Alice MUST act PROVIDED (PARTY Alice DOES act AT 1) EQUALS (PARTY Alice DOES act AT 1) WITHIN 4 HENCE FULFILLED"

  linesSpec

-- | Values that print on lines, or with a line break inside a string, wherever
-- they stand: a breach, a string. Each of these printed jammed or with the line
-- break turned into a space under a group, and each is checked against what
-- main prints, line by line, its indentation aside.
linesSpec :: Spec
linesSpec = describe "a value with line breaks of its own" $ do
  -- Not under a group of ours, but a list is where a breach is most often
  -- printed more than once.
  it "keeps the lines of each breach in a list of breaches" $ do
    printed <- strippedLinesOf (breachModule "3"
      [ "#EVAL LIST (EVALTRACE `b` 0 (LIST (EVENT Bob (pay 1) 9))), (EVALTRACE `b` 0 (LIST (EVENT Bob (pay 1) 9)))" ])
    printed `shouldBe`
      ["LIST DEONTIC BREACHED:"] <> breachLines <> ["3, DEONTIC BREACHED:"] <> breachLines <> ["3"]

  it "keeps the line break in a string in a list" $ do
    printed <- strippedLinesOf "#EVAL LIST \"line one\\nline two\", \"x\"\n"
    printed `shouldBe` ["LIST \"line one", "line two\", \"x\""]

  -- A breach that is an operand of an OR: the OR's group flattened it.
  it "keeps the lines of a breach that is an operand of an OR" $ do
    printed <- printedResultOf (breachModule "5"
      [ "GIVETH A DEONTIC Person Action"
      , "`a` MEANS PARTY Alice MUST act WITHIN 1"
      , ""
      , "#TRACE `a` ROR `b` AT 0 WITH"
      , "  WAITUNTIL 2"
      ])
    Text.words printed `shouldBe` Text.words
      "DEONTIC BREACHED: party NEVERMATCHESPARTY who did action NEVERMATCHESACT at 2 \
      \surpassed the deadline of party Alice who had to do obligatory action MUST act \
      \before their deadline, which was at 1 OR PARTY Bob MUST pay 3 WITHIN 3 HENCE FULFILLED"
    let ls = fmap Text.strip (Text.lines printed)
    for_ ["DEONTIC BREACHED:", "party", "who did action", "at", "surpassed the deadline of party"] $ \l ->
      (l, l `elem` ls) `shouldBe` (l, True)

  -- A string with a line break in it, in the party of an obligation, which is
  -- printed in a group, and in the party of each of two joined by RAND.
  it "keeps the line break in a string in the party of an obligation" $ do
    printed <- strippedLinesOf (partyModule
      [ "GIVETH A DEONTIC Person Action"
      , "`r` MEANS PARTY (Person \"Al\\nice\") MUST act WITHIN 5"
      , ""
      , "#TRACE `r` AT 0 WITH"
      , "  WAITUNTIL 1"
      ])
    printed `shouldBe` ["PARTY Person OF \"Al", "ice\"", "MUST act", "WITHIN 4", "HENCE FULFILLED"]

  it "keeps the line breaks in the strings in the parties of obligations joined by RAND" $ do
    printed <- strippedLinesOf (partyModule
      [ "GIVETH A DEONTIC Person Action"
      , "`r` MEANS PARTY (Person \"Al\\nice\") MUST act WITHIN 5"
      , ""
      , "GIVETH A DEONTIC Person Action"
      , "`r2` MEANS `r` RAND `r`"
      , ""
      , "#TRACE `r2` AT 0 WITH"
      , "  WAITUNTIL 1"
      ])
    length (filter ("\"Al" `Text.isSuffixOf`) printed) `shouldBe` 2
    length (filter (== "ice\"") printed) `shouldBe` 2

  -- A lambda passed as an argument in a HENCE: each of its inputs has to be on
  -- a line of its own to be read, and the group flattened them to
  -- `GIVEN x IS NUMBER y IS NUMBER YIELD ...`, which does not re-parse.
  it "keeps each input of a lambda in a HENCE on a line of its own" $ do
    printed <- strippedLinesOf (Text.unlines
      [ "DECLARE Person IS ONE OF Alice, Bob"
      , "DECLARE Action IS ONE OF"
      , "  act"
      , "  pay HAS amt IS A NUMBER"
      , ""
      , "GIVEN f IS A FUNCTION FROM NUMBER AND NUMBER TO NUMBER"
      , "GIVETH A DEONTIC Person Action"
      , "`apply` MEANS PARTY Bob MUST pay n PROVIDED n EQUALS (f OF 1, 2) WITHIN 3"
      , ""
      , "GIVETH A DEONTIC Person Action"
      , "`lam` MEANS"
      , "  PARTY Alice"
      , "  MUST act"
      , "  WITHIN 5"
      , "  HENCE `apply` (GIVEN x IS A NUMBER"
      , "                       y IS A NUMBER"
      , "                 YIELD x PLUS y)"
      , ""
      , "#TRACE `lam` AT 0 WITH"
      , "  WAITUNTIL 1"
      ])
    printed `shouldBe`
      [ "PARTY Alice", "MUST act", "WITHIN 4"
      , "HENCE apply OF (GIVEN x IS NUMBER", "y IS NUMBER YIELD x PLUS y)" ]

  -- These two collapse to one line where main printed lines, and say the same
  -- words: an action with two pattern arguments, and a string as an operand of
  -- AND in a PROVIDED, in which main's own AND chain turns a line break in the
  -- string into a space.
  it "puts an action with two pattern arguments on one line, in the same words" $ do
    printed <- printedResultOf (Text.unlines
      [ "DECLARE Person IS ONE OF Alice, Bob"
      , "DECLARE Action IS ONE OF"
      , "  act"
      , "  pay HAS amt IS A NUMBER"
      , "          cur IS A STRING"
      , ""
      , "GIVETH A DEONTIC Person Action"
      , "`owe` MEANS PARTY Alice MUST pay a c PROVIDED a > 0 WITHIN 5"
      , ""
      , "#TRACE `owe` AT 0 WITH"
      , "  WAITUNTIL 1"
      ])
    Text.words printed `shouldBe` Text.words "PARTY Alice MUST pay a c PROVIDED a GREATER THAN 0 WITHIN 4 HENCE FULFILLED"

  it "prints a string that is an operand of AND in a PROVIDED as main does" $ do
    printed <- printedResultOf (Text.unlines
      [ "DECLARE Person IS ONE OF Alice, Bob"
      , "DECLARE Action IS ONE OF"
      , "  act"
      , "  pay HAS amt IS A NUMBER"
      , ""
      , "GIVETH A DEONTIC Person Action"
      , "`owe` MEANS PARTY Alice MUST pay a PROVIDED a > 0 AND \"the buyer\\nis a resident\" WITHIN 5"
      , ""
      , "#TRACE `owe` AT 0 WITH"
      , "  WAITUNTIL 1"
      ])
    Text.words printed `shouldBe` Text.words "PARTY Alice MUST pay a PROVIDED a GREATER THAN 0 AND ... \"the buyer is a resident\" WITHIN 4 HENCE FULFILLED"
  where
    breachLines =
      [ "party", "Bob", "who did action", "pay OF 1", "at", "9"
      , "surpassed the deadline of party", "Bob"
      , "who had to do obligatory action", "MUST pay 3"
      , "before their deadline, which was at"
      ]
    breachModule deadline rest = Text.unlines $
      [ "DECLARE Person IS ONE OF Alice, Bob"
      , "DECLARE Action IS ONE OF"
      , "  act"
      , "  pay HAS amt IS A NUMBER"
      , ""
      , "GIVETH A DEONTIC Person Action"
      , "`b` MEANS PARTY Bob MUST pay 3 WITHIN " <> deadline
      , ""
      ] <> rest
    partyModule rest = Text.unlines $
      [ "DECLARE Person HAS name IS A STRING"
      , "DECLARE Action IS ONE OF act"
      , ""
      ] <> rest

-- | The lines of the printed result of a module, without their indentation.
strippedLinesOf :: Text -> IO [Text]
strippedLinesOf src = fmap Text.strip . Text.lines <$> printedResultOf src

-- | What is copied: a name for it, a module of N copies, and the parties
-- that each copy names once in its result.
shapes :: [(String, Int -> Text, [Text])]
shapes =
  [ ("an obligation joined by RAND", rand plain, [alice])
  , ("an obligation joined by ROR", ror plain, [alice])
  , ("an obligation with an obligation in its HENCE", rand inHence, [alice, bob])
  , ("an obligation with an obligation in its LEST", rand inLest, [alice, bob])
  , ("an obligation with a BRANCH in its HENCE", rand inBranch, [alice, bob])
  , ("an obligation in a LIST", list plain, [alice])
  ]
  where
    alice = "PARTY Alice"
    bob = "PARTY Bob"
    plain = "PARTY Alice MUST act WITHIN 5"
    inHence = "PARTY Alice MUST act WITHIN 5 HENCE PARTY Bob MUST pay WITHIN 3"
    inLest = "PARTY Alice MUST act WITHIN 5 HENCE FULFILLED LEST PARTY Bob MUST pay WITHIN 3"
    inBranch = "PARTY Alice MUST act WITHIN 5 HENCE BRANCH IF TRUE THEN FULFILLED OTHERWISE PARTY Bob MUST pay WITHIN 3"

-- | The words of the result of one rule, `owe`, after one @WAITUNTIL 1@; the
-- rule is the given lines, and `b` is an obligation of Bob's.
wordsOfResult :: [Text] -> IO [Text]
wordsOfResult rule = Text.words <$> printedResultOf (Text.unlines $
  [ "DECLARE Person IS ONE OF Alice, Bob"
  , "DECLARE Action IS ONE OF act, pay"
  , ""
  , "GIVETH A DEONTIC Person Action"
  , "`b` MEANS PARTY Bob MUST pay WITHIN 3"
  , ""
  , "GIVETH A DEONTIC Person Action"
  , "`owe` MEANS"
  ]
  <> fmap ("  " <>) rule
  <>
  [ ""
  , "#TRACE `owe` AT 0 WITH"
  , "  WAITUNTIL 1"
  ])

-- | The characters in the printed result of a module.
size :: Text -> IO Int
size src = Text.length <$> printedResultOf src

rand, ror, list :: Text -> Int -> Text
rand = joined "RAND"
ror = joined "ROR"

-- | A module whose one #TRACE leaves N copies of a rule pending: a RAND or ROR
-- of N copies, run to the instant after it started.
joined :: Text -> Text -> Int -> Text
joined op rule n = Text.unlines $
  [ "DECLARE Person IS ONE OF Alice, Bob"
  , "DECLARE Action IS ONE OF act, pay"
  , ""
  , "GIVETH A DEONTIC Person Action"
  , "`owe` MEANS " <> rule
  , ""
  , "GIVETH A DEONTIC Person Action"
  , "`all` MEANS"
  , "  `owe`"
  ]
  <> replicate (n - 1) ("  " <> op <> " `owe`")
  <>
  [ ""
  , "#TRACE `all` AT 0 WITH"
  , "  WAITUNTIL 1"
  ]

-- | A module whose one #EVAL is a LIST of N copies of a rule.
list rule n = Text.unlines $
  [ "DECLARE Person IS ONE OF Alice, Bob"
  , "DECLARE Action IS ONE OF act, pay"
  , ""
  , "GIVETH A DEONTIC Person Action"
  , "`owe` MEANS " <> rule
  , ""
  , "GIVETH A LIST OF DEONTIC Person Action"
  , "`all` MEANS LIST"
  ]
  <> replicate (n - 1) "  `owe`,"
  <> [ "  `owe`" ]
  <>
  [ ""
  , "#EVAL `all`"
  ]

-- | What @l4 run@ prints for the one directive of a module.
printedResultOf :: Text -> IO Text
printedResultOf src = do
  cfg <- resolveEvalConfig (Just (UTCTime (fromGregorian 2025 1 1) (secondsToDiffTime 0))) apiDefaultPolicy
  case checkWithImports (vfsFromList []) src of
    Left errs -> fail ("the module did not check: " <> show errs <> "\n" <> Text.unpack src)
    Right r -> do
      (_, results) <- execEvalModuleWithEnv cfg r.tcdEntityInfo emptyEnvironment r.tcdModule
      case results of
        [res] -> pure (prettyEvalDirectiveResult res)
        _ -> fail ("expected one directive result, got " <> show (length results))
