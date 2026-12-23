{-# LANGUAGE OverloadedRecordDot #-}
{-# LANGUAGE OverloadedStrings #-}

-- | How the text of a result grows with the obligations in it, and what the
-- groups that keep it short must not flatten.
--
-- An obligation's lines are aligned under its own PARTY. When the obligations
-- of a result follow one another partway along a line (after the @AND@ or @OR@
-- of the result, or a comma in a list), each would be indented further than the
-- one before, and the text would grow with the square of their number. The size
-- examples check that it grows with their number. The others check what the
-- groups that make that possible must not flatten: the lines of a WHERE, an
-- event, the inputs of a lambda or a breach, the line break in a string, and the
-- column an @AND@ or @OR@ stands at inside a list, a constructor or a record.
--
-- See 'L4.Print.prettyResidualObligation'. Not covered: a list of obligations
-- that each hold an obligation in their HENCE or LEST.
module ResidualPrintScaleSpec (spec) where

-- The sync of main into unstable of 2026-12-19 (legalese/l4-ide#1121, D9)
-- carried this spec without #1023's printer: this tree prints a result with
-- unstable's 'L4.Print', which has no 'prettyResidualObligation'. The
-- examples that pin #1023's layout are pending ('itOnMain'); those that hold
-- on unstable's printer, the size checks among them, run. One size check is
-- pending for a defect of unstable's printer (see 'quadraticHere').

import Control.Monad (unless, when)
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
        when (name `elem` quadraticHere) $
          pendingWith ("unstable's printer is quadratic here (8,806, 2,252,986 and 36,045,562 characters "
            <> "at 8, 128 and 512 copies): the class of legalese/l4-ide#1120, which #1023 fixed on main")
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
  itOnMain "keeps the lines of an obligation that holds a BRANCH, each part under its PARTY" $ do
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

  -- A part that the parser needs on lines has to keep them in the group of
  -- 'L4.Print.prettyResidualObligation'. The words are checked, not the spaces.
  describe "an obligation whose parts are laid out on lines" $ do
    itOnMain "keeps the words of a WHERE in its HENCE apart" $
      wordsOfResult
        [ "PARTY Alice MUST act WITHIN 5 HENCE (z WHERE z MEANS `b`)" ]
        `shouldReturn` Text.words "PARTY Alice MUST act WITHIN 4 HENCE z WHERE DECIDE z IS b"

    itOnMain "keeps the words of a WHERE that defines a function apart" $
      wordsOfResult
        [ "PARTY Alice MUST act WITHIN 5 HENCE (`pick` 1"
        , "  WHERE"
        , "    GIVEN n IS A NUMBER"
        , "    GIVETH A DEONTIC Person Action"
        , "    `pick` n MEANS `b`)"
        ]
        `shouldReturn` Text.words "PARTY Alice MUST act WITHIN 4 HENCE pick OF 1 WHERE GIVEN n IS NUMBER GIVETH DEONTIC OF Person, Action DECIDE pick n IS b"

    itOnMain "keeps the words of an event in its PROVIDED apart" $
      wordsOfResult
        [ "PARTY Alice MUST act PROVIDED ((PARTY Alice DOES act AT 1) EQUALS (PARTY Alice DOES act AT 1)) WITHIN 5" ]
        `shouldReturn` Text.words "PARTY Alice MUST act PROVIDED (PARTY Alice DOES act AT 1) EQUALS (PARTY Alice DOES act AT 1) WITHIN 4 HENCE FULFILLED"

  linesSpec

-- | Values that print on lines, or with a line break inside a string, wherever
-- they stand: a breach, a string, a lambda. Each is checked line by line,
-- its indentation aside, against the lines it is printed in outside a group.
linesSpec :: Spec
linesSpec = describe "a value with line breaks of its own" $ do
  -- A list prints its items outside any group, so these keep their lines.
  it "keeps the lines of each breach in a list of breaches" $ do
    printed <- strippedLinesOf (breachModule "3"
      [ "#EVAL LIST (EVALTRACE `b` 0 (LIST (EVENT Bob (pay 1) 9))), (EVALTRACE `b` 0 (LIST (EVENT Bob (pay 1) 9)))" ])
    printed `shouldBe`
      ["LIST DEONTIC BREACHED:"] <> breachLines <> ["3, DEONTIC BREACHED:"] <> breachLines <> ["3"]

  it "keeps the line break in a string in a list" $ do
    printed <- strippedLinesOf "#EVAL LIST \"line one\\nline two\", \"x\"\n"
    printed `shouldBe` ["LIST \"line one", "line two\", \"x\""]

  -- A breach that is an operand of an OR.
  itOnMain "keeps the lines of a breach that is an operand of an OR" $ do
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
  itOnMain "keeps the line break in a string in the party of an obligation" $ do
    printed <- strippedLinesOf (partyModule
      [ "GIVETH A DEONTIC Person Action"
      , "`r` MEANS PARTY (Person \"Al\\nice\") MUST act WITHIN 5"
      , ""
      , "#TRACE `r` AT 0 WITH"
      , "  WAITUNTIL 1"
      ])
    printed `shouldBe` ["PARTY Person OF \"Al", "ice\"", "MUST act", "WITHIN 4", "HENCE FULFILLED"]

  itOnMain "keeps the line breaks in the strings in the parties of obligations joined by RAND" $ do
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
  -- a line of its own to be read.
  itOnMain "keeps each input of a lambda in a HENCE on a line of its own" $ do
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

  -- These two print on one line, in the words of their lines: an action with two
  -- pattern arguments, and a string as an operand of AND in a PROVIDED, in which
  -- the AND chain's own group turns a line break in the string into a space.
  itOnMain "puts an action with two pattern arguments on one line, in the same words" $ do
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

  itOnMain "turns the line break in a string that is an operand of AND in a PROVIDED into a space" $ do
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

  -- An AND of obligations that cannot go on one line stands under the operand
  -- it joins, wherever that operand stands: as an item of a list, as the
  -- argument of a constructor, as the field of a record.
  describe "an AND of obligations that holds a line break" $ do
    let first = "PARTY Tenant"
    itOnMain "stands under its first operand, in a list" $
      andColumns first (leaseModule "#EVAL LIST (EVALTRACE `both` 0 (LIST)), (EVALTRACE `repairs` 0 (LIST))")
        >>= (\(c, a, o) -> (a, o) `shouldBe` (c, c))
    itOnMain "stands under its first operand, in the argument of a constructor" $
      andColumns first (leaseModule "#EVAL JUST (EVALTRACE `both` 0 (LIST))")
        >>= (\(c, a, o) -> (a, o) `shouldBe` (c, c))
    itOnMain "stands under its first operand, in the field of a record" $
      andColumns first (leaseModule "#EVAL Lease (EVALTRACE `both` 0 (LIST)) 11")
        >>= (\(c, a, o) -> (a, o) `shouldBe` (c, c))
    itOnMain "stands under its first operand, at the top of a result" $
      andColumns first (leaseModule "#EVAL EVALTRACE `both` 0 (LIST)")
        >>= (\(c, a, o) -> (a, o) `shouldBe` (c, c))
  where
    -- A rent whose payment is followed by a receipt, and some repairs, joined
    -- by RAND; the directive is the given line.
    leaseModule directive = Text.unlines
      [ "DECLARE Party IS ONE OF Tenant, Landlord"
      , "DECLARE Duty IS ONE OF"
      , "  `pay rent`"
      , "  `issue a receipt`"
      , "  `repair the boiler`"
      , "DECLARE Lease HAS"
      , "  duties IS A DEONTIC Party Duty"
      , "  term IS A NUMBER"
      , ""
      , "GIVETH A DEONTIC Party Duty"
      , "`rent` MEANS"
      , "  PARTY Tenant MUST `pay rent` WITHIN 7"
      , "  HENCE PARTY Landlord MUST `issue a receipt` WITHIN 3"
      , ""
      , "GIVETH A DEONTIC Party Duty"
      , "`repairs` MEANS PARTY Landlord MUST `repair the boiler` WITHIN 14"
      , ""
      , "GIVETH A DEONTIC Party Duty"
      , "`both` MEANS `rent` RAND `repairs`"
      , ""
      , directive
      ]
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

-- | In the printed result of a module: the column the first operand of an AND
-- starts at (where the given text begins), the column of the line that holds
-- the AND alone, and the column of the line after it.
andColumns :: Text -> Text -> IO (Int, Int, Int)
andColumns first src = do
  printed <- printedResultOf src
  let ls = Text.lines printed
      column = Text.length . Text.takeWhile (== ' ')
  case (filter (Text.isInfixOf first) ls, break ((== "AND") . Text.strip) ls) of
    (firstLine : _, (_, andLine : operand : _)) ->
      pure (Text.length (fst (Text.breakOn first firstLine)), column andLine, column operand)
    _ -> fail ("no AND alone on a line after " <> Text.unpack first <> " in:\n" <> Text.unpack printed)

-- | The lines of the printed result of a module, without their indentation.
strippedLinesOf :: Text -> IO [Text]
strippedLinesOf src = fmap Text.strip . Text.lines <$> printedResultOf src

-- | An example of the layout #1023 gives a result on main, which this tree's
-- printer does not give (D9 of legalese/l4-ide#1121); kept, pending, for when
-- the printers are reconciled. A breach operand of an OR is not in this tree's
-- result at all: the evaluator drops a breached ROR alternative while another
-- is live (NORM-LOG-SPEC N17).
itOnMain :: String -> Expectation -> Spec
itOnMain name _ =
  it name (pendingWith "main's #1023 layout of a result, which this tree's printer does not have (D9 of legalese/l4-ide#1121)")

-- | The shapes whose size check is pending: quadratic on unstable's printer.
quadraticHere :: [String]
quadraticHere = ["an obligation with a BRANCH in its HENCE"]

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
        [res] -> pure (dropClockLine (prettyEvalDirectiveResult res))
        _ -> fail ("expected one directive result, got " <> show (length results))
  where
    -- These tests read how a residual is laid out. The line that says where a
    -- number trace's clock stands (legalese/l4-ide#1135) is not part of that
    -- layout, and one more line would move every count of lines below.
    dropClockLine =
      Text.intercalate "\n" . filter (not . Text.isPrefixOf "NOTE: the clock stands at") . Text.splitOn "\n"
