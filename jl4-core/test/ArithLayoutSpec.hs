{-# LANGUAGE OverloadedStrings #-}

-- | The warning for arithmetic over several lines (legalese/l4-ide#1234,
-- @lint/arithmetic-layout-changed@).
--
-- An expression over more than one line is grouped by the columns of its
-- operators, so @200 TIMES 1 PLUS@ with @7@ on the next line is
-- @200 TIMES (1 PLUS 7)@, which is 1600 and not 207. These pin what draws the
-- warning and what does not, and the two groupings it names. The parse itself
-- is not changed: the golden of @jl4/examples/ok/operators-issue336-1.l4@ pins
-- the amounts its layouts give.
module ArithLayoutSpec (spec) where

import Base

import qualified Base.Text as Text
import L4.Parser (execProgramParser)
import L4.Parser.AnnotationWarning (annotationWarningCode, annotationWarningMessage, annotationWarningSpan)
import L4.Parser.ResolveAnnotation (Warning (..))
import L4.Parser.SrcSpan (SrcPos (..), SrcSpan (..))
import Test.Hspec

-- | The warnings the parser gives for a module.
warnings :: [Text] -> IO [Warning]
warnings ls =
  case execProgramParser (toNormalizedUri (Uri "file:///arith-layout-spec")) (Text.unlines ls) of
    Left errs -> do
      expectationFailure ("fixture source failed to parse: " <> show errs)
      error "unreachable"
    Right (_, ws) -> pure ws

-- | The arithmetic warnings of a module, each as the grouping on one line and
-- the grouping by layout that it names.
groupings :: [Text] -> IO [(Text, Text)]
groupings ls = do
  ws <- warnings ls
  pure [ pick (annotationWarningMessage w) | w@ArithLayoutChanged {} <- ws ]
 where
  pick m = case filter ("  " `Text.isPrefixOf`) (Text.lines m) of
    [oneLine, layout] -> (Text.strip oneLine, Text.strip layout)
    other -> ("?", Text.unwords other)

-- | A rule whose body is these lines.
meaning :: [Text] -> [Text]
meaning body = "`r` MEANS" : fmap ("    " <>) body

silent :: [Text] -> Expectation
silent body = groupings (meaning body) `shouldReturn` []

spec :: Spec
spec = describe "arithmetic over several lines that the layout groups otherwise" $ do
  describe "the four layouts of the issue, and the reading each gives" $ do
    it "an operator at the end of a line takes what follows first" $
      groupings (meaning ["200 TIMES 1 PLUS", "7"])
        `shouldReturn` [("(200 TIMES 1) PLUS 7", "200 TIMES (1 PLUS 7)")]

    it "a second line indented further right takes its neighbours first" $
      groupings (meaning ["200 TIMES 1", "      PLUS 7"])
        `shouldReturn` [("(200 TIMES 1) PLUS 7", "200 TIMES (1 PLUS 7)")]

    it "a line that begins with an operator and holds a second one" $
      groupings (meaning ["100", "MINUS 10 MINUS 5"])
        `shouldReturn` [("(100 MINUS 10) MINUS 5", "100 MINUS (10 MINUS 5)")]

    it "two deductions with the second operand on the next line" $
      groupings (meaning ["100 MINUS 10 MINUS", "5"])
        `shouldReturn` [("(100 MINUS 10) MINUS 5", "100 MINUS (10 MINUS 5)")]

    it "the first operand on a line of its own after MEANS" $
      groupings ["`r` MEANS", "  200", "    TIMES 1 PLUS 7"]
        `shouldReturn` [("(200 TIMES 1) PLUS 7", "200 TIMES (1 PLUS 7)")]

    it "the same with the symbols" $
      groupings (meaning ["200 * 1 +", "7"])
        `shouldReturn` [("(200 TIMES 1) PLUS 7", "200 TIMES (1 PLUS 7)")]

  describe "what the layout does not change" $ do
    it "all on one line" $
      silent ["200 TIMES 1 PLUS 7"]

    it "each operator at the start of its line, all in one column" $
      silent ["200", "TIMES 1", "PLUS 7"]

    it "a later line that begins with a weaker operator, further left, which applies to all above it" $
      silent ["200 TIMES 1", "PLUS 7"]

    it "a sum with an operand moved to the next line behind brackets" $
      silent ["200 TIMES (1 PLUS", "7)"]

    it "a regrouping that is the same value: a sum and a deduction" $
      silent ["100 PLUS 10 MINUS", "5"]

    it "a regrouping that is the same value: a product" $
      silent ["2 TIMES 3 TIMES", "4"]

    it "a regrouping that is the same value: a product and a quotient" $
      silent ["8 TIMES 4 DIVIDED BY", "2"]

    it "AND and OR grouped by their columns, which is what the layout is for" $
      groupings
        [ "`r` MEANS"
        , "      a"
        , "  AND b"
        , "  AND     c"
        , "       OR d"
        ]
        `shouldReturn` []

    it "a comparison and a connective grouped by layout" $
      groupings
        [ "`r` MEANS"
        , "      x GREATER THAN 1"
        , "  AND y"
        , "   OR z EQUALS 2"
        ]
        `shouldReturn` []

  describe "what it does warn of" $ do
    it "a later line that begins with a stronger operator, further left, which takes all above it" $
      groupings (meaning ["200 PLUS 1", "TIMES 7"])
        `shouldReturn` [("200 PLUS (1 TIMES 7)", "(200 PLUS 1) TIMES 7")]

    it "a quotient that the layout makes a divisor" $
      groupings (meaning ["8 DIVIDED BY 4 TIMES", "2"])
        `shouldReturn` [("(8 DIVIDED BY 4) TIMES 2", "8 DIVIDED BY (4 TIMES 2)")]

    it "a modulo, which is never taken to be the same" $
      groupings (meaning ["10 MODULO 4 TIMES", "2"])
        `shouldReturn` [("(10 MODULO 4) TIMES 2", "10 MODULO (4 TIMES 2)")]

    it "a long sum over two lines, with deductions on the second (the shape of the HELP debt function)" $
      groupings
        (meaning
          [ "(a PLUS b MINUS c"
          , "    MINUS d MINUS e PLUS f)"
          ])
        `shouldReturn`
          [ ( "((((a PLUS b) MINUS c) MINUS d) MINUS e) PLUS f"
            , "((a PLUS b) MINUS c) MINUS ((d MINUS e) PLUS f)" )
          ]

    it "inside brackets that are an operand of a call" $
      groupings
        [ "`r` MEANS"
        , "  f OF"
        , "    (a TIMES b PLUS"
        , "     c)"
        ]
        `shouldReturn` [("(a TIMES b) PLUS c", "a TIMES (b PLUS c)")]

    it "a run of arithmetic that the layout breaks up by moving a comparison" $
      groupings (meaning ["x PLUS y EQUALS", "z TIMES w"])
        `shouldReturn` [("(x PLUS y) EQUALS (z TIMES w)", "x PLUS ((y EQUALS z) TIMES w)")]

    it "shows an operand of more than one word in brackets, an IF as well as an operator expression" $
      groupings (meaning ["(IF b THEN 1 ELSE 2) TIMES 3 PLUS", "4"])
        `shouldReturn` [("((IF b THEN 1 ELSE 2) TIMES 3) PLUS 4", "(IF b THEN 1 ELSE 2) TIMES (3 PLUS 4)")]

    it "warns of the one rule whose sum changes, and not of the two whose sums do not" $ do
      fmap length
        ( groupings
            [ "`r` MEANS"
            , "    1 PLUS 2 TIMES"
            , "    3"
            , "`s` MEANS"
            , "    100 MINUS 10 MINUS"
            , "    5"
            , "`t` MEANS"
            , "    2 TIMES 3 TIMES"
            , "    4"
            ] )
        `shouldReturn` 1

  describe "where and how it is reported" $ do
    it "is a warning with its own code, over the operands from the first to the last" $ do
      ws <- warnings (meaning ["200 TIMES 1 PLUS", "7"])
      [ (annotationWarningCode w, fmap (\ s -> (s.start.line, s.start.column, s.end.line, s.end.column)) (annotationWarningSpan w))
        | w@ArithLayoutChanged {} <- ws ]
        `shouldBe` [("lint/arithmetic-layout-changed", Just (2, 5, 3, 6))]

    it "names the grouping by precedence first and the layout's second, and what to do" $ do
      ws <- warnings (meaning ["200 TIMES 1 PLUS", "7"])
      case [ annotationWarningMessage w | w@ArithLayoutChanged {} <- ws ] of
        [m] -> do
          m `shouldSatisfy` Text.isInfixOf "Grouped by precedence, they read"
          m `shouldSatisfy` Text.isInfixOf "and the layout groups them as"
          m `shouldSatisfy` Text.isInfixOf "put its brackets in"
          m `shouldSatisfy` Text.isInfixOf "all in one column"
        other -> expectationFailure ("expected one warning, got " <> show (length other))
