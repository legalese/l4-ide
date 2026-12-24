{-# LANGUAGE OverloadedStrings #-}

-- | @NOT@ binds tighter than @AND@, @OR@, @IMPLIES@ and @UNLESS@ and looser
-- than the comparisons (SET-OPERATORS-SPEC §18.4, R-NOT-2, ruled 2026-12-17),
-- and a bare @UNLESS b@ means @NOT b@ with @UNLESS@'s own precedence
-- (SUBJECT-TO-NOTWITHSTANDING-SPEC §12.4 R3).
--
-- These pin the SHAPE the parser builds, which no evaluation golden can: with
-- the operands a golden has, two shapes often give one answer. They also pin
-- the transition warning, both what draws it and what does not.
module NotTightSpec (spec) where

import Base

import qualified Base.Text as Text
import Data.Ratio (denominator, numerator)
import L4.Parser (execProgramParser)
import L4.Parser.ResolveAnnotation (NotReachChange (..), Warning (..), WithSpan (..))
import L4.Parser.SrcSpan (SrcPos (..), SrcSpan (..))
import L4.Syntax
import Test.Hspec

-- | The body of a rule whose body is these lines, and the warnings the parser
-- gives for the module. The lines are indented two columns, under the @IF@
-- of the line above them, which is why 'changes' counts lines from the second.
parsed :: [Text] -> IO (Expr Name, [Warning])
parsed ls =
  case execProgramParser (toNormalizedUri (Uri "file:///not-tight-spec")) (Text.unlines ("DECIDE x IF" : fmap ("  " <>) ls)) of
    Left errs -> do
      expectationFailure ("fixture source failed to parse: " <> show errs)
      error "unreachable"
    Right (MkModule _ _ (MkSection _ _ _ _ [Decide _ (MkDecide _ _ _ e)]), ws) -> pure (e, ws)
    Right (m, _) -> do
      expectationFailure ("fixture is not one rule: " <> show m)
      error "unreachable"

-- | A tree as an S-expression, so that a test says which operator is above
-- which. Operands are shown by name, a string literal in quotes. Items written
-- in a row are a @phrase@: which of them is the function is for the type
-- checker to say, so the parser's tree has no application for them.
shape :: Expr Name -> Text
shape = \ case
  Not _ e        -> "(not " <> shape e <> ")"
  And _ l r      -> "(and " <> shape l <> " " <> shape r <> ")"
  Or _ l r       -> "(or " <> shape l <> " " <> shape r <> ")"
  Implies _ l r  -> "(implies " <> shape l <> " " <> shape r <> ")"
  Equals _ l r   -> "(= " <> shape l <> " " <> shape r <> ")"
  Plus _ l r     -> "(+ " <> shape l <> " " <> shape r <> ")"
  Gt _ l r       -> "(> " <> shape l <> " " <> shape r <> ")"
  Lit _ (StringLit _ t)  -> "\"" <> t <> "\""
  Lit _ (NumericLit _ n) | denominator n == 1 -> Text.pack (show (numerator n))
  Lit _ (NumericLit _ n) -> Text.pack (show (fromRational n :: Double))
  Where _ e _    -> "(where " <> shape e <> ")"
  App _ n []     -> nameToText n
  App _ n args   -> "(" <> nameToText n <> " " <> Text.unwords (fmap shape args) <> ")"
  Phrase _ es    -> "(phrase " <> Text.unwords (fmap shape es) <> ")"
  _              -> "?"

shapeOf :: [Text] -> IO Text
shapeOf ls = shape . fst <$> parsed ls

-- | For each transition warning, whether it says the rule's value may change
-- ('True'), or that only the rendering does ('False').
kinds :: [Text] -> IO [Bool]
kinds ls = do
  (_, ws) <- parsed ls
  pure [ c.payload.valueMayChange | NotReachChanged c <- ws ]

-- | Where each transition warning is: the line of its @NOT@ and the line of
-- the connective it names, counted from the first line of the expression.
changes :: [Text] -> IO [(Int, Int, Text)]
changes ls = do
  (_, ws) <- parsed ls
  pure [ (c.range.start.line - 1, c.payload.connectiveLine - 1, c.payload.connective) | NotReachChanged c <- ws ]

spec :: Spec
spec = describe "NOT binds tighter than the connectives (R-NOT-2)" $ do
  describe "what a NOT takes" $ do
    it "stops before AND, OR and IMPLIES, on one line" $ do
      shapeOf ["NOT a AND b"] `shouldReturn` "(and (not a) b)"
      shapeOf ["NOT a OR b"] `shouldReturn` "(or (not a) b)"
      shapeOf ["NOT a IMPLIES b"] `shouldReturn` "(implies (not a) b)"

    it "is not widened by a bracket round its operand" $
      shapeOf ["NOT (a) AND b"] `shouldReturn` "(and (not a) b)"

    it "stops before a connective in the middle of a line" $
      shapeOf ["a AND NOT b AND c"] `shouldReturn` "(and a (and (not b) c))"

    it "takes a bracketed group whole" $
      shapeOf ["NOT (a AND b) OR c"] `shouldReturn` "(or (not (and a b)) c)"

    it "takes a comparison, arithmetic and an application" $ do
      shapeOf ["NOT n EQUALS 0"] `shouldReturn` "(not (= n 0))"
      shapeOf ["NOT n PLUS 1 EQUALS 3"] `shouldReturn` "(not (= (+ n 1) 3))"
      shapeOf ["NOT n GREATER THAN 10 AND b"] `shouldReturn` "(and (not (> n 10)) b)"
      shapeOf ["NOT f x AND b"] `shouldReturn` "(and (not (phrase f x)) b)"

    it "takes a comparison on the next line, further right" $
      shapeOf ["NOT n", "    EQUALS 0"] `shouldReturn` "(not (= n 0))"

    it "leaves a comparison on the next line, in its own column, to the outside" $
      shapeOf ["NOT n", "EQUALS 0"] `shouldReturn` "(= (not n) 0)"

    it "nests" $
      shapeOf ["NOT NOT a AND b"] `shouldReturn` "(and (not (not a)) b)"

    it "leaves UNLESS the loose negation" $
      shapeOf ["a OR b UNLESS c"] `shouldReturn` "(and (or a b) (not c))"

    it "ends before a connective on the next line, wherever it starts" $ do
      shapeOf ["NOT a", "    AND b"] `shouldReturn` "(and (not a) b)"
      shapeOf ["NOT a", "AND b"] `shouldReturn` "(and (not a) b)"
      shapeOf ["    NOT a", "AND b"] `shouldReturn` "(and (not a) b)"

  -- SET-OPERATORS-SPEC §18.4.2 (Q2 re-ruled 2026-12-20): the label idiom is
  -- written with a bracket, and the parser gives an unbracketed label no
  -- reading of its own. The checker refuses that spelling
  -- ('L4.Lint.NotReach.detectUnbracketedNotLabels'); these pin the shapes.
  -- Each bracketed case is one the label rule of 2026-12-17 (UMBRELLA) read
  -- without the bracket, with the shape it gave then.
  describe "the label idiom, with its bracket (Q2 re-ruled)" $ do
    it "keeps the label and the node it labels inside the NOT" $
      shapeOf ["NOT (\"(3)\" ... x)"] `shouldReturn` "(not (and \"(3)\" x))"

    it "does so after AND, and with the label's node on the next line" $ do
      shapeOf ["a", "AND NOT (\"(3)\" ... x)"] `shouldReturn` "(and a (not (and \"(3)\" x)))"
      shapeOf ["a AND NOT (\"(3)\"", "          ... x)"] `shouldReturn` "(and a (not (and \"(3)\" x)))"

    it "does so for every connective" $ do
      shapeOf ["NOT (\"(3)\" AND x)"] `shouldReturn` "(not (and \"(3)\" x))"
      shapeOf ["NOT (\"(3)\" .. x)"] `shouldReturn` "(not (or \"(3)\" x))"

    it "takes a run of labels, each joined to the next" $ do
      shapeOf ["NOT (\"a\" ... \"b\" ... x)"] `shouldReturn` "(not (and \"a\" (and \"b\" x)))"
      shapeOf ["NOT (\"a\" AND \"b\" AND x)"] `shouldReturn` "(not (and \"a\" (and \"b\" x)))"

    it "takes what the bracket holds, and no more" $ do
      shapeOf ["NOT (\"(3)\" ... x AND y)"] `shouldReturn` "(not (and \"(3)\" (and x y)))"
      shapeOf ["NOT (\"(3)\" ... x) OR y"] `shouldReturn` "(or (not (and \"(3)\" x)) y)"

    it "spells out the layout groupings of the old rule" $ do
      -- (label UNLESS a) AND b, as UMBRELLA read it by layout
      shapeOf ["NOT ((\"(3)\" UNLESS a)", "        AND b)"]
        `shouldReturn` "(not (and (and \"(3)\" (not a)) b))"
      -- an OR under the label's block, which UMBRELLA kept in the block
      shapeOf ["NOT (\"(3)\"", "    ... (a", "        OR b))"]
        `shouldReturn` "(not (and \"(3)\" (or a b)))"

    it "keeps a label that is itself in brackets" $
      shapeOf ["NOT ((\"(3)\") ... a)"] `shouldReturn` "(not (and \"(3)\" a))"

  describe "an unbracketed label (refused by the checker)" $ do
    -- The parser reads it as any tight NOT; the shape is what the refusal
    -- describes, and what a program would mean if the refusal were not there.
    it "is negated alone" $ do
      shapeOf ["NOT \"(3)\" ... x"] `shouldReturn` "(and (not \"(3)\") x)"
      shapeOf ["NOT \"(3)\" .. x"] `shouldReturn` "(or (not \"(3)\") x)"
      shapeOf ["NOT (\"(3)\") ... a"] `shouldReturn` "(and (not \"(3)\") a)"

    it "leaves the rest of the line to the connectives' own precedence" $
      shapeOf ["NOT \"(3)\" ... x OR y"] `shouldReturn` "(or (and (not \"(3)\") x) y)"

    it "leaves a bracketed operand that is not a string tight" $
      shapeOf ["NOT (a) ... b"] `shouldReturn` "(and (not a) b)"

  describe "a WHERE under a NOT" $ do
    it "belongs to the NOT's operand, as under the layout scope" $ do
      shapeOf ["z AND NOT z", "          WHERE z MEANS b"] `shouldReturn` "(and z (not (where z)))"
      shapeOf ["NOT x", "  WHERE x MEANS a", "AND b"] `shouldReturn` "(and (not (where x)) b)"

    it "is read by the operand and not by the expression round it" $
      shapeOf ["NOT x AND y", "  WHERE x MEANS a"] `shouldReturn` "(where (and (not x) y))"

    it "takes a block of deeper lines under a bracketed label" $
      shapeOf ["NOT (\"(3)\"", "    ... a", "    ... b)"] `shouldReturn` "(not (and \"(3)\" (and a b)))"

    it "takes a bracket that opens on the NOT's line and runs onto deeper lines" $
      shapeOf ["a AND NOT (\"(3)\" ... (", "      b OR c ))"] `shouldReturn` "(and a (not (and \"(3)\" (or b c))))"

    it "leaves a NOT with no label tight, and takes a call spread over deeper lines whole" $ do
      shapeOf ["x AND (NOT", "        f a", "          b)"] `shouldReturn` "(and x (not (phrase f a b)))"
      shapeOf ["NOT f a", "      b AND c"] `shouldReturn` "(and (not (phrase f a b)) c)"

    it "takes a comparison as the labelled node" $
      shapeOf ["NOT (\"(3)\" ... n EQUALS 0)"] `shouldReturn` "(not (and \"(3)\" (= n 0)))"

    it "leaves a string that labels nothing alone" $
      shapeOf ["NOT \"(3)\""] `shouldReturn` "(not \"(3)\")"

  describe "a bare UNLESS" $ do
    it "is NOT" $
      shapeOf ["UNLESS b"] `shouldReturn` "(not b)"

    it "negates the whole group after it, as UNLESS has precedence 1" $ do
      shapeOf ["UNLESS a AND b"] `shouldReturn` "(not (and a b))"
      shapeOf ["UNLESS a OR b"] `shouldReturn` "(not (or a b))"
      shapeOf ["UNLESS a IMPLIES b"] `shouldReturn` "(not (implies a b))"

    it "groups right, as an infix UNLESS does" $
      shapeOf ["UNLESS a UNLESS b"] `shouldReturn` "(not (and a (not b)))"

    it "takes a connective on a deeper line, and at its own column" $ do
      shapeOf ["UNLESS a", "    AND b"] `shouldReturn` "(not (and a b))"
      shapeOf ["UNLESS a", "OR b"] `shouldReturn` "(not (or a b))"

    it "ends before a connective further left" $
      shapeOf ["    UNLESS a", "OR b"] `shouldReturn` "(or (not a) b)"

    it "is the same node an infix UNLESS builds, written with TRUE" $
      shapeOf ["TRUE UNLESS a AND b"] `shouldReturn` "(and TRUE (not (and a b)))"

    it "is read only where an expression starts" $
      shapeOf ["a UNLESS b"] `shouldReturn` "(and a (not b))"

  describe "the transition warning (Q3)" $ do
    it "names a connective on a deeper later line" $ do
      changes ["NOT a", "    AND b"] `shouldReturn` [(1, 2, "AND")]
      changes ["NOT a", "    OR b"] `shouldReturn` [(1, 2, "OR")]
      changes ["NOT a", "    IMPLIES b"] `shouldReturn` [(1, 2, "IMPLIES")]
      changes ["NOT a", "    UNLESS b"] `shouldReturn` [(1, 2, "UNLESS")]

    it "names it after a bracketed operand, which the layout rule reached over" $
      changes ["NOT (a AND b)", "      OR c"] `shouldReturn` [(1, 2, "OR")]

    it "names it when the operand runs over several lines and the connective follows its last" $
      changes ["NOT (a", "     OR b) AND c"] `shouldReturn` [(1, 2, "AND")]

    it "names it for a NOT that is not first on its line" $
      changes ["a AND NOT b", "          OR c"] `shouldReturn` [(1, 2, "OR")]

    it "gives one warning for a NOT, however many connectives follow" $
      changes ["NOT a", "    AND b", "    OR c"] `shouldReturn` [(1, 2, "AND")]

    it "gives one for each NOT" $
      changes
        [ "NOT a"
        , "    AND NOT b"
        , "          OR c"
        ] `shouldReturn` [(1, 2, "AND"), (2, 3, "OR")]

    it "says value may change when an operand that is not a string moves out" $ do
      kinds ["NOT a", "    AND b"] `shouldReturn` [True]
      kinds ["NOT a", "    ... \"of the purchaser\"", "    ... b"] `shouldReturn` [True]
      kinds ["NOT a", "    ... \"of the purchaser\" AND b"] `shouldReturn` [True]

    it "says rendering only when only quoted strings move out" $ do
      kinds ["NOT a", "    ... \"of the purchaser\""] `shouldReturn` [False]
      kinds ["NOT a", "    ... \"of\"", "    ... \"the purchaser\""] `shouldReturn` [False]
      kinds ["(NOT a", "    ... \"of the purchaser\")"] `shouldReturn` [False]
      kinds ["x AND NOT a", "          ... \"of the purchaser\"", "AND y"] `shouldReturn` [False]

    it "is silent for a connective in the NOT's column, or further left" $ do
      changes ["NOT a", "AND b"] `shouldReturn` []
      changes ["    NOT a", "AND b"] `shouldReturn` []

    it "names a connective that is a ditto, as the connective it copies" $ do
      changes ["NOT (a AND b)", "       ^   c"] `shouldReturn` [(1, 2, "AND")]
      kinds ["NOT (a AND b)", "       ^   c"] `shouldReturn` [True]

    it "says value may change for UNLESS, which negates the string after it" $ do
      kinds ["NOT a", "    UNLESS \"(x)\""] `shouldReturn` [True]
      kinds ["NOT a", "    ... \"s\"", "    UNLESS \"(x)\""] `shouldReturn` [True]

    it "says value may change for a run that mixes AND and OR" $ do
      kinds ["NOT a", "    .. \"s1\" ... \"s2\""] `shouldReturn` [True]
      kinds ["NOT a", "    ... \"s1\"", "    .. \"s2\""] `shouldReturn` [True]

    it "says rendering only for a run of one family" $ do
      kinds ["NOT a", "    .. \"s1\"", "    .. \"s2\""] `shouldReturn` [False]
      kinds ["NOT a", "    ... \"s1\"", "    AND \"s2\""] `shouldReturn` [False]

    it "says value may change for IMPLIES, RAND and ROR followed by a string" $ do
      kinds ["NOT a", "    IMPLIES \"s\""] `shouldReturn` [True]

    it "is silent after an operand that ends in a WHERE, which ended the old scope" $ do
      changes ["NOT x", "  WHERE x MEANS a", "  AND b"] `shouldReturn` []
      changes ["NOT x", "  WHERE x MEANS a", "AND b"] `shouldReturn` []

    it "is silent where the connective is inside brackets of its own" $ do
      changes ["NOT (a", "    AND b)"] `shouldReturn` []
      changes ["(NOT a)", "    AND b"] `shouldReturn` []

    it "is silent on one line, where the old reading was an error" $
      changes ["NOT a AND b"] `shouldReturn` []

    it "is silent for a comparison, which a NOT still takes" $
      changes ["NOT n", "    EQUALS 0"] `shouldReturn` []

    it "is silent for UNLESS written as a prefix" $
      changes ["UNLESS a", "    AND b"] `shouldReturn` []
