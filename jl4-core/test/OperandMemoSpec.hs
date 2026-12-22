{-# LANGUAGE OverloadedStrings #-}

-- | What the memo of applied RAND and ROR operands must never change: the
-- answer.
--
-- The memo ('L4.EvaluateLazy.Machine.applyOperand') answers an operand from an
-- earlier one when the key says they are the same rule applied to the same
-- arguments, clock and events. A key that says so of two operands that are not
-- gives a wrong verdict, and nothing else shows it: the contract still runs, and
-- fast. So every contract below is evaluated twice, with the memo and without
-- it ('memoOperands' in 'L4.EvaluateLazy.EvalConfig', which no surface sets),
-- and the two answers are compared. What is compared is the printed text of
-- each directive's answer, after one reduction. Without the memo an operand
-- that is reached twice is evaluated twice and leaves two copies of what it
-- leaves, so an answer is read as a tree of RAND and ROR with, in each
-- operator, its operands in order and without repeats (repeats of the
-- printed text), and a compound left with one operand taken for that
-- operand: that is all that a repeated operand can change. An obligation is
-- printed with its rule and its deadline as written, and the arguments the
-- rule was applied to are not in the text. So two obligations of one rule
-- print alike whatever their arguments, and an answer that still holds them
-- (nothing breached, nothing performed) cannot tell a false share from none.
--
-- So each contract passes the rule a value that reaches its deadline, and the
-- #TRACE of each pair has its event between the two deadlines the values give,
-- so that one of them is breached and the other is not, which shows in the
-- verdict. A pair whose deadlines are equal has no such event, and an
-- argument that nothing reads decides no verdict: those directives are
-- controls. They cannot fail for a key that confuses arguments, and the
-- title of each example says how many of its directives they are. So are the
-- #EVAL directives of the higher-order contracts, which print no verdict. A value
-- that a directive has read is keyed differently from one it has not, so each
-- pair has copies of its arguments of its own: with shared ones, only the
-- first directive that read them would test the key of an unread value.
--
-- Which examples can fail was measured, not assumed: with a key that gives
-- every application of a rule one key, whatever its arguments, the
-- directives that fail are the ones with different deadlines in the one of a
-- pair's two orders in which the answer of the first operand is not the
-- pair's: the first is the later one under RAND, whose breach is lost, and the
-- earlier one under ROR, whose breach is kept where the later one was
-- fulfilled. The other order would fail a key that kept the other operand,
-- which was not measured. @JL4_MEMO_DIFFERENTIAL_REPORT@ prints, for every
-- module, how many of its directives differ, so that the same measurement can
-- be made of another key.
--
-- A directory of contracts that a run generated elsewhere can be compared the
-- same way: @JL4_MEMO_DIFFERENTIAL_DIR@ names it, and the comparison is not
-- in the gate.
module OperandMemoSpec (spec) where

import Control.DeepSeq (force)
import Control.Exception (evaluate)
import Data.Foldable (for_)
import Data.Ratio (denominator, numerator)
import Data.Traversable (for)
import Data.List (isSuffixOf, nub, permutations, sort)
import Data.Text (Text)
import qualified Data.Text as Text
import qualified Data.Text.IO as TextIO
import System.Directory (listDirectory)
import System.Environment (lookupEnv)
import System.FilePath ((</>))
import System.Timeout (timeout)
import Test.Hspec

import L4.API (l4EvalResultsWith)
import L4.Evaluate.ValueLazy (NF (..), RBinOp (..), Value (..))
import L4.EvaluateLazy
  ( EvalConfig (..)
  , EvalDirectiveResult (..)
  , EvalDirectiveValue (..)
  , ReductionOutcome (..)
  , prettyAssertionOutcome
  , prettyEvalException
  , prettyRefusal
  )
import L4.Print (ConstructorFieldNames, prettyLayout, prettyLayoutNF)

import LateEventScaleSpec
  ( HelperDeclaration (..)
  , computedArguments
  , counterPair
  , declaredHelperPair
  , guardedArguments
  , guardedPair
  , keptApartLets
  , monthlyPair
  , threeRules
  , unreadArguments
  )

-- | Seconds one evaluation may take.
secondsPerEvaluation :: Int
secondsPerEvaluation = 60

-- | What a directive answered, as 'canonical' says. A directive that raises
-- an error answers with its message.
answers :: Bool -> Text -> IO (Either [Text] [Text])
answers memo source = do
  r <- timeout (secondsPerEvaluation * 1000000) do
    evaluated <- l4EvalResultsWith (\ c -> c { memoOperands = memo }) source
    case evaluated of
      Left errors -> pure (Left errors)
      Right (fields, results) -> do
        out <- evaluate (force (map (describeResult fields) results))
        pure (Right out)
  case r of
    Nothing -> pure (Left ["did not finish in " <> Text.pack (show secondsPerEvaluation) <> " s"])
    Just a -> pure a

describeResult :: ConstructorFieldNames -> EvalDirectiveResult -> Text
describeResult fields r = case r.result of
  Reduction (Reduced nf) -> canonical fields nf
  Reduction (ReducedErrored exception) -> "error: " <> Text.unlines (prettyEvalException exception)
  Reduction (ReducedRefused refusal) -> "refused: " <> Text.unlines (prettyRefusal refusal)
  Assertion outcome -> "assertion: " <> prettyAssertionOutcome outcome

-- | A result reduced as far as the memo can change it: every RAND's operands,
-- and every ROR's, flattened, put in order and without repeats, and a compound
-- left with one operand taken for that operand (so that it flattens into the
-- compound around it).
data Canonical = Leaf Text | Compound Bool [Canonical]
  deriving (Eq, Ord)

canonical :: ConstructorFieldNames -> NF -> Text
canonical fields = render . reduce
  where
    reduce nf = case nf of
      MkNF (ValROp _ op l r) -> compound (isAnd op) (operands op l <> operands op r)
      _ -> Leaf (prettyLayoutNF fields nf)
    operands op = \ case
      Right (ValROp _ op' l r) | isAnd op == isAnd op' -> operands op l <> operands op r
      Right v -> [reduce (MkNF v)]
      Left e -> [Leaf ("expression " <> prettyLayout e)]
    compound and' kids = case nub (sort (concatMap (flatten and') kids)) of
      [k] -> k
      ks -> Compound and' ks
    flatten and' = \ case
      Compound and'' ks | and' == and'' -> ks
      k -> [k]
    isAnd = \ case
      ValRAnd -> True
      ValROr -> False
    render = \ case
      Leaf t -> t
      Compound and' ks -> (if and' then "RAND(" else "ROR(") <> Text.intercalate " ; " (map render ks) <> ")"

-- | What a module answered with the memo and without it, directive by
-- directive; 'Left' holds why a module did not evaluate.
type Answers = Either Text ([Text], [Text])

bothWays :: Text -> IO Answers
bothWays source = do
  with <- answers True source
  without <- answers False source
  pure case (with, without) of
    (Right a, Right b)
      | length a == length b -> Right (a, b)
      | otherwise -> Left "the two runs gave different numbers of directives"
    (Left e, _) -> Left ("with the memo: " <> Text.unlines e)
    (_, Left e) -> Left ("without the memo: " <> Text.unlines e)

-- | Fail, showing the first differences, unless the memo changed no answer in
-- any of the modules and each answer without the memo is the one the module
-- expects of it; and give the number of directives compared.
unchanged :: [(String, Text, [Text -> Bool])] -> IO Int
unchanged modules = do
  results <- for modules \ (label, source, expectations) -> do
    answered <- bothWays source
    pure case answered of
      Left why -> (label, [(0 :: Int, "does not evaluate", why)], 0)
      Right (a, b) ->
        ( label
        , [ (i, x, y) | (i, x, y) <- zip3 [1 ..] a b, x /= y ]
          <> [ (i, "an answer that is not the one expected", y)
             | (i, y, expected) <- zip3 [1 ..] b (expectations <> repeat (const True)), not (expected y) ]
        , length a )
  report <- lookupEnv "JL4_MEMO_DIFFERENTIAL_REPORT"
  for_ report \ _ -> for_ results \ (label, ds, n) ->
    putStrLn ("REPORT " <> label <> ": " <> show (length ds) <> " differ of " <> show n)
  let differences = [ (label, d) | (label, ds, _) <- results, d <- take 3 ds ]
      compared = sum [ n | (_, _, n) <- results ]
  case differences of
    [] -> pure ()
    _ -> expectationFailure $ unlines $
      [ show (length differences) <> " differences, the first of them:" ] <>
      concat [ [ label <> ", directive " <> show i, "  with the memo:    " <> Text.unpack (Text.take 400 x), "  without the memo: " <> Text.unpack (Text.take 400 y) ]
             | (label, (i, x, y)) <- take 5 differences ]
  pure compared

spec :: Spec
spec = describe "the memo of applied RAND and ROR operands" $ do
  describe "gives the answer the evaluation gives without it" $ do
    for_ pairFamilies \ (family, declarations, arguments) -> do
      let modules = pairModules family declarations arguments
          expected = length arguments * (length arguments - 1) * 2
          controls = 2 * length [ () | a <- arguments, b <- arguments, a.name /= b.name, a.days == b.days ]
      it ("for each pair of " <> family <> " under RAND and ROR, " <> show expected <> " directives, " <> show controls <> " of them controls (equal deadlines)") $ do
        compared <- unchanged modules
        compared `shouldBe` expected

    it "for the rules that pass the next window an argument, at 6 windows and 4 months (controls for arguments: no argument decides a verdict)" $ do
      compared <- unchanged $
        [ ("windows: " <> label, counterPair imports declarations parameterType next first 6, [])
        | (label, imports, declarations, parameterType, next, first) <- computedArguments ] <>
        [ ("months: " <> label, monthlyPair imports declarations parameterType next first 4, [])
        | (label, imports, declarations, parameterType, next, first) <- computedArguments ] <>
        [ ("guarded: " <> label, guardedPair imports declarations parameterType guard next first 6, [])
        | (label, imports, declarations, parameterType, guard, next, first) <- guardedArguments ] <>
        [ ("three rules", threeRules 5, []) ] <>
        [ ("helpers: " <> label, declaredHelperPair declaration 6, [])
        | (declaration, label) <- [(ByWhere, "WHERE"), (ByLet, "LET"), (ByRecursiveWhere, "recursive WHERE"), (ByMutualWhere, "mutually recursive WHERE")] ]
      compared `shouldSatisfy` (>= 30)

    -- Functions given to rules and read in the body of other functions: through
    -- a name that is another for one, through a constant a call defines, and
    -- through a record of functions read by a LET, a WHERE and a CONSIDER. Each
    -- contract has a copy of its program of its own, and the leaves of each are
    -- taken in every order under RAND and ROR; the event is at 7, after the
    -- deadline of one of two and before the other.
    let higherOrderDirectives = sum [ length (higherOrderContracts sc operator) * (1 + length sc.scenarioReads) | sc <- higherOrderScenarios, operator <- ["RAND", "ROR"] ]
        higherOrderReads = sum [ length (higherOrderContracts sc operator) * length sc.scenarioReads | sc <- higherOrderScenarios, operator <- ["RAND", "ROR"] ]
    it ("for functions that rules take, read through aliases, constants and records of functions, " <> show higherOrderDirectives <> " directives, " <> show higherOrderReads <> " of them #EVALs, which print no verdict (controls)") $ do
      compared <- unchanged higherOrderModules
      compared `shouldBe` higherOrderDirectives

    it "for the arguments a rule passes on and never reads (controls for arguments: nothing reads them)" $ do
      compared <- unchanged
        [ ("unread: " <> label, unreadModule declarations parameterType argument first, [])
        | (label, declarations, parameterType, argument, first) <- unreadArguments ]
      compared `shouldSatisfy` (>= length unreadArguments)

    it "for two LETs of the same shape that bind different things (not controls)" $ do
      compared <- unchanged
        [ ("lets: " <> label, letModule a b, [])
        | (label, a, b) <- keptApartLets ]
      compared `shouldSatisfy` (>= length keptApartLets)

  -- Contracts generated elsewhere, in a directory the environment names, for a
  -- run that has a few thousand of them to spare: each file is evaluated with
  -- the memo and without it.
  generated <- runIO (lookupEnv "JL4_MEMO_DIFFERENTIAL_DIR")
  for_ generated \ dir ->
    describe ("the contracts in " <> dir) $
      it "give the answer without the memo that they give with it" $ do
        files <- sort . filter (".l4" `isSuffixOf`) <$> listDirectory dir
        modules <- for files \ f -> (\ source -> (f, source, [])) <$> TextIO.readFile (dir </> f)
        compared <- unchanged modules
        putStrLn (show (length modules) <> " files, " <> show compared <> " directives compared")
        compared `shouldSatisfy` (> 0)

  describe "answers two operands that decode the same text to different types" $
    -- two values written alike, JSONDECODE "{\"x\":1}", each decoded by the
    -- type it is declared to have, so that the key of an operand must hold the
    -- type: the first is due at 100, the second at 1, and the event at 50 is
    -- late for the second, which breaches under RAND and is forgiven under ROR
    for_ [("RAND", "BREACHED"), ("ROR", "FULFILLED")] \ (operator, verdict) ->
      for_ [("first", "second"), ("second", "first")] \ (a, b) ->
        it ("with the " <> a <> " and then the " <> b <> " under " <> operator) $ do
          let source = decodedPair (Text.pack operator) a b
          answered <- bothWays source
          case answered of
            Left why -> expectationFailure (Text.unpack why)
            Right (with, without) -> do
              without `shouldSatisfy` all (Text.isInfixOf (Text.pack verdict))
              with `shouldBe` without

-- | An argument given to a pair: what it is called, the declarations a copy of
-- it needs (it is evaluated by the first directive that reads it, so each
-- directive has copies of its own), the expression that passes it, and the
-- number of days it gives the rule. The copy is told its suffix.
data Argument = MkArgument
  { name :: String
  , declare :: Text -> [Text]
  , expression :: Text -> Text
  , days :: Rational
  }

-- | A family of arguments: what they are, the declarations they share (the
-- types and the rule @r@ that takes an argument and is due in its days).
pairFamilies :: [(String, [Text], [Argument])]
pairFamilies =
  [ ("decoded values", decodedDeclarations, decodedArguments)
  , ("numbers read from records", fieldDeclarations, fieldArguments)
  , ("dates read from text", dateDeclarations, dateArguments)
  , ("numbers that a function a WHERE declares captures", capturedDeclarations True, capturedArguments)
  , ("numbers that a function a LET declares captures", capturedDeclarations False, capturedArguments)
  , ("functions that a rule reads a field of", namedFunctionDeclarations, namedFunctionArguments)
  ]

-- | Modules that hold every ordered pair of different arguments under each
-- operator, as a rule of its own with copies of its two arguments and one
-- #TRACE with the event between the two deadlines, and what each directive is
-- expected to answer without the memo.
pairModules :: String -> [Text] -> [Argument] -> [(String, Text, [Text -> Bool])]
pairModules family declarations arguments =
  [ ( family <> " " <> Text.unpack operator <> " " <> show (n :: Int)
    , Text.unlines $
        [ "DECLARE Person IS ONE OF Alice, Bob"
        , "DECLARE Action IS ONE OF act"
        , ""
        ] <> declarations <> concat [ text | (text, _) <- chunk ]
    , [ expected | (_, expected) <- chunk ] )
  | operator <- ["RAND", "ROR"]
  , (n, chunk) <- zip [0 ..] (chunksOf 10 (directives operator))
  ]
  where
    directives operator =
      [ (text, expectation operator a b)
      | (k, (a, b)) <- zip [0 :: Int ..] [ (a, b) | a <- arguments, b <- arguments, a.name /= b.name ]
      , let tag = Text.pack (show k)
            first = "X" <> tag <> "a"
            second = "X" <> tag <> "b"
            -- between the two deadlines, or before both when they are the same
            at | a.days == b.days = a.days - 0.5
               | otherwise = (a.days + b.days) / 2
            text =
              [ "" ] <> a.declare first <> [ "" ] <> b.declare second <>
              [ ""
              , "GIVETH A DEONTIC Person Action"
              , "`pair " <> tag <> "` MEANS `r` (" <> a.expression first <> ") " <> operator <> " `r` (" <> b.expression second <> ")"
              , ""
              , "#TRACE `pair " <> tag <> "` AT 0 WITH"
              , "  PARTY Alice DOES act AT " <> showRational at
              ]
      ]
    -- A pair whose deadlines differ breaches the earlier one: under RAND the
    -- pair is breached, and under ROR the later one answers for it.
    expectation operator a b
      | a.days == b.days = const True
      | operator == "RAND" = Text.isInfixOf "BREACHED"
      | otherwise = (== "FULFILLED")
    chunksOf n xs = case splitAt n xs of
      (c, []) -> [c | not (null c)]
      (c, rest) -> c : chunksOf n rest

showRational :: Rational -> Text
showRational r
  | denominator r == 1 = Text.pack (show (numerator r))
  | otherwise = Text.pack (show (fromRational r :: Double))

-- | The declarations the rule of 'decodedArguments' reads: two record types
-- that share a field, and what to read the deadline from.
decodedDeclarations :: [Text]
decodedDeclarations =
  [ "DECLARE Rec HAS x IS A NUMBER"
  , "DECLARE Rec2 HAS x IS A NUMBER"
  , "                 y IS A MAYBE NUMBER"
  , ""
  , "GIVEN a IS A TYPE"
  , "      v IS AN a"
  , "GIVETH A NUMBER"
  , "days v MEANS STRINGLENGTH (JSONENCODE v)"
  , ""
  , "GIVEN a IS A TYPE"
  , "      v IS AN a"
  , "GIVETH A DEONTIC Person Action"
  , "r v MEANS PARTY Alice MUST act WITHIN days v"
  ]

-- | Values decoded from text, and the rule is due in the length of what
-- 'JSONENCODE' makes of them: 17 for a @Rec@ with an @x@ of 1, 26 for a
-- @Rec2@, which has a @y@ as well. The call that decodes is written in the
-- ways the key tells the type it is read for from: the built-in itself; a
-- name that a CONSIDER binds to it, and one that a LET binds to it, which
-- are not a function the program declares; and a name that is another for
-- it, which is not yet evaluated when the key is made.
decodedArguments :: [Argument]
decodedArguments =
  [ decoded "d1" "Rec" "{\\\"x\\\":1}" 17 id
  , decoded "d2" "Rec2" "{\\\"x\\\":1}" 26 id
  , decoded "d3" "Rec" "{\\\"x\\\":1}" 17 id
  , decoded "d4" "NUMBER" "1" 11 id
  , decoded "d5" "STRING" "\\\"1\\\"" 13 id
  , decoded "LET d1" "Rec" "{\\\"x\\\":1}" 17 \ e -> "LET t BE " <> e <> " IN t"
  , decoded "LET d2" "Rec2" "{\\\"x\\\":1}" 26 \ e -> "LET t BE " <> e <> " IN t"
  , decoded "WHERE d2" "Rec2" "{\\\"x\\\":1}" 26 \ e -> "t WHERE t MEANS " <> e
  , decodedBy "CONSIDER d1" "Rec" 17 \ text ->
      [ "  CONSIDER JUST JSONDECODE", "    WHEN JUST f THEN f \"" <> text <> "\"", "    WHEN NOTHING THEN LEFT \"no\"" ]
  , decodedBy "CONSIDER d2" "Rec2" 26 \ text ->
      [ "  CONSIDER JUST JSONDECODE", "    WHEN JUST f THEN f \"" <> text <> "\"", "    WHEN NOTHING THEN LEFT \"no\"" ]
  , decodedBy "LET g d1" "Rec" 17 \ text -> [ "  LET g IS JSONDECODE IN g \"" <> text <> "\"" ]
  , decodedBy "LET g d2" "Rec2" 26 \ text -> [ "  LET g IS JSONDECODE IN g \"" <> text <> "\"" ]
  , decodedAlias "alias d1" "Rec" 17
  , decodedAlias "alias d2" "Rec2" 26
  ]
  where
    decoded label ty text d wrap = MkArgument
      { name = label
      , declare = \ s ->
          [ "GIVETH AN EITHER STRING " <> ty
          , identifier label <> s <> " MEANS JSONDECODE \"" <> text <> "\""
          ]
      , expression = \ s -> wrap (identifier label <> s)
      , days = d
      }
    -- the body written out on the lines after MEANS
    decodedBy label ty d body = MkArgument
      { name = label
      , declare = \ s ->
          [ "GIVETH AN EITHER STRING " <> ty
          , identifier label <> s <> " MEANS" ]
          <> body "{\\\"x\\\":1}"
      , expression = \ s -> identifier label <> s
      , days = d
      }
    -- A name that is another for the built-in, one for each copy: the first
    -- call of a name evaluates it, so a name shared by the pairs of a module
    -- would be evaluated when all but the first of them are keyed, and the
    -- key of a name not yet evaluated would be tested once.
    decodedAlias label ty d = MkArgument
      { name = label
      , declare = \ s ->
          [ "GIVEN a IS A TYPE"
          , "GIVETH A FUNCTION FROM STRING TO EITHER STRING a"
          , "decoder" <> s <> " MEANS JSONDECODE"
          , ""
          , "GIVETH AN EITHER STRING " <> ty
          , identifier label <> s <> " MEANS decoder" <> s <> " \"{\\\"x\\\":1}\""
          ]
      , expression = \ s -> identifier label <> s
      , days = d
      }
    identifier label = "decoded" <> Text.pack (filter (/= ' ') label)

-- | Two records that share a field name, and a rule that is due in the number
-- it is given.
fieldDeclarations :: [Text]
fieldDeclarations =
  [ "DECLARE Three HAS a IS A NUMBER"
  , "                  b IS A NUMBER"
  , "DECLARE Other HAS a IS A NUMBER"
  , "                  c IS A NUMBER"
  , ""
  , "GIVEN n IS A NUMBER"
  , "GIVETH A DEONTIC Person Action"
  , "r n MEANS PARTY Alice MUST act WITHIN n"
  ]

-- | A number read from two records, in a different way each time: a field, a
-- CONSIDER that names the fields in order, a LET, an IF.
fieldArguments :: [Argument]
fieldArguments =
  [ field "three's a" 3 \ s -> "three" <> s <> "'s a"
  , field "three's b" 7 \ s -> "three" <> s <> "'s b"
  , field "other's a" 11 \ s -> "other" <> s <> "'s a"
  , field "other's c" 5 \ s -> "other" <> s <> "'s c"
  , field "first of three" 3 \ s -> "CONSIDER three" <> s <> " WHEN Three p q THEN p"
  , field "second of three" 7 \ s -> "CONSIDER three" <> s <> " WHEN Three p q THEN q"
  , field "first of other in three" 11 \ s ->
      "CONSIDER three" <> s <> " WHEN Three p q THEN (CONSIDER other" <> s <> " WHEN Other r t THEN r)"
  , field "second of other in three" 5 \ s ->
      "CONSIDER three" <> s <> " WHEN Three p q THEN (CONSIDER other" <> s <> " WHEN Other r t THEN t)"
  , field "outer in three and other" 3 \ s ->
      "CONSIDER three" <> s <> " WHEN Three p q THEN (CONSIDER other" <> s <> " WHEN Other r t THEN p)"
  , field "LET m IS 4" 5 \ _ -> "LET m IS 4 IN m + 1"
  , field "LET m IS 5" 6 \ _ -> "LET m IS 5 IN m + 1"
  , field "LET m IS 2" 8 \ _ -> "LET m IS 2 IN m * 4"
  , field "IF on a" 9 \ s -> "IF three" <> s <> "'s a GREATER THAN 2 THEN 9 ELSE 1"
  , field "IF on b" 1 \ s -> "IF three" <> s <> "'s b GREATER THAN 9 THEN 9 ELSE 1"
  ]
  where
    field n d e = MkArgument
      { name = n
      , declare = \ s ->
          [ "GIVETH A Three"
          , "three" <> s <> " MEANS Three WITH a IS 3, b IS 7"
          , ""
          , "GIVETH A Other"
          , "other" <> s <> " MEANS Other WITH a IS 11, c IS 5"
          ]
      , expression = e
      , days = d
      }

dateDeclarations :: [Text]
dateDeclarations =
  [ "GIVEN v IS A MAYBE DATE"
  , "GIVETH A NUMBER"
  , "dayCount v MEANS"
  , "  CONSIDER v"
  , "    WHEN JUST d THEN DATE_SERIAL d - DATE_SERIAL (DATE_FROM_DMY 1 1 2026) + 2"
  , "    WHEN NOTHING THEN 1"
  , ""
  , "GIVEN v IS A MAYBE DATE"
  , "GIVETH A DEONTIC Person Action"
  , "r v MEANS PARTY Alice MUST act WITHIN dayCount v"
  ]

-- | Dates read from text, a rule due in the number of days after 1 January
-- 2026 plus 2: three valid dates (two of them the same), and one that is not
-- a date. @TODATE@ is passed the type the checker gave the call and reads it
-- ('L4.Evaluate.ValueLazy.unaryReadsExpectedType' says so), but it builds the
-- same date whatever the type is, so no pair here can tell a key that holds
-- that type from one that does not, and none is claimed to: that @TODATE@ is
-- read for its type cannot be observed. The pairs tell dates apart by their
-- values.
dateArguments :: [Argument]
dateArguments =
  [ date "valid" 5 "2026-01-04"
  , date "twin" 5 "2026-01-04"
  , date "later" 9 "2026-01-08"
  , date "much later" 33 "2026-02-01"
  , date "not a date" 1 "nonsense"
  ]
  where
    date n d text = MkArgument
      { name = n
      , declare = \ s -> [ "GIVETH A MAYBE DATE", "day" <> s <> " MEANS TODATE \"" <> text <> "\"" ]
      , expression = \ s -> "day" <> s
      , days = d
      }

-- | A rule @r@ that makes a function of its own, in a WHERE or a LET, from the
-- number it is given, and passes the next rule the number the function
-- makes. Each application of @r@ makes a new function, and what it captures,
-- the number @r@ was given, is all that tells one from another.
capturedDeclarations :: Bool -> [Text]
capturedDeclarations declaredByWhere =
  [ "GIVEN n IS A NUMBER"
  , "GIVETH A DEONTIC Person Action"
  , "inner n MEANS PARTY Alice MUST act WITHIN n"
  , ""
  , "GIVEN k IS A NUMBER"
  , "GIVETH A DEONTIC Person Action"
  ] <>
  if declaredByWhere
    then [ "r k MEANS inner (scale 1) WHERE scale j MEANS j * k" ]
    else [ "r k MEANS LET scale j IS j * k IN inner (scale 1)" ]

-- | Numbers given to 'capturedDeclarations', each due at its own value.
capturedArguments :: [Argument]
capturedArguments = [ number n | n <- [2, 3, 5, 7] ]
  where
    number n = MkArgument
      { name = Text.unpack (showRational n)
      , declare = const []
      , expression = const (showRational n)
      , days = n
      }

-- | Functions, and a rule that takes one and reads the field of the number 1
-- that is named by it: the field is a function parameter, a name the program
-- binds to a different function in each application.
namedFunctionDeclarations :: [Text]
namedFunctionDeclarations =
  [ "GIVEN k IS A NUMBER"
  , "GIVETH A NUMBER"
  , "double k MEANS k * 2"
  , ""
  , "GIVEN k IS A NUMBER"
  , "GIVETH A NUMBER"
  , "triple k MEANS k * 3"
  , ""
  , "GIVEN k IS A NUMBER"
  , "GIVETH A NUMBER"
  , "quadruple k MEANS k * 4"
  , ""
  , "GIVEN k IS A NUMBER"
  , "GIVETH A NUMBER"
  , "ping k MEANS IF k > 4 THEN k ELSE pong (k + 1)"
  , ""
  , "GIVEN k IS A NUMBER"
  , "GIVETH A NUMBER"
  , "pong k MEANS IF k > 4 THEN k + 100 ELSE ping (k + 1)"
  , ""
  , "GIVEN k IS A NUMBER"
  , "GIVETH A NUMBER"
  , "ping2 k MEANS IF k > 4 THEN k ELSE pong2 (k + 1)"
  , ""
  , "GIVEN k IS A NUMBER"
  , "GIVETH A NUMBER"
  , "pong2 k MEANS IF k > 4 THEN k + 100 ELSE pong2 (k + 1)"
  , ""
  , "GIVEN n IS A NUMBER"
  , "GIVETH A DEONTIC Person Action"
  , "inner n MEANS PARTY Alice MUST act WITHIN n"
  , ""
  , "GIVEN f IS A FUNCTION FROM NUMBER TO NUMBER"
  , "GIVETH A DEONTIC Person Action"
  , "r f MEANS inner (1's f)"
  ]

-- | The functions of 'namedFunctionDeclarations', each due at what it makes
-- of 1. @ping@ and @ping2@ have the same body, and the body of what each calls
-- is the same too, but the first calls it back (@ping@, @pong@, @ping@, ...) and
-- the second's calls itself (@ping2@, @pong2@, @pong2@, ...): they come to 5
-- and to 105, and are told apart only by which function the last call goes to.
namedFunctionArguments :: [Argument]
namedFunctionArguments =
  [ function "double" 2, function "triple" 3, function "quadruple" 4
  , function "ping" 5, function "ping2" 105 ]
  where
    function n d = MkArgument
      { name = n
      , declare = const []
      , expression = const (Text.pack n)
      , days = d
      }

-- | What the contracts of 'higherOrderScenarios' share: rules that take a
-- function and are due in what it gives for 0 (@qlate@ and @qearly@ do not
-- read it: they are due at 100 and at 1), a record that holds a function, and
-- the functions the last two scenarios pass.
higherOrderDeclarations :: [Text]
higherOrderDeclarations =
  [ "DECLARE Person IS ONE OF Alice, Bob"
  , "DECLARE Action IS ONE OF act"
  , "DECLARE Box HAS h IS A FUNCTION FROM NUMBER TO NUMBER"
  , ""
  , "GIVEN fn IS A FUNCTION FROM NUMBER TO NUMBER"
  , "GIVETH A DEONTIC Person Action"
  , "r fn MEANS PARTY Alice MUST act WITHIN fn 0"
  , ""
  , "GIVEN fn IS A FUNCTION FROM NUMBER TO NUMBER"
  , "GIVETH A DEONTIC Person Action"
  , "qlate fn MEANS PARTY Alice MUST act WITHIN IF TRUE THEN 100 ELSE fn 0"
  , ""
  , "GIVEN fn IS A FUNCTION FROM NUMBER TO NUMBER"
  , "GIVETH A DEONTIC Person Action"
  , "qearly fn MEANS PARTY Alice MUST act WITHIN IF TRUE THEN 1 ELSE fn 0"
  , ""
  , "GIVEN k IS A NUMBER"
  , "GIVETH A NUMBER"
  , "double k MEANS k * 2"
  , ""
  , "GIVEN k IS A NUMBER"
  , "GIVETH A NUMBER"
  , "triple k MEANS k * 3"
  , ""
  , "GIVEN g IS A FUNCTION FROM NUMBER TO NUMBER"
  , "      k IS A NUMBER"
  , "GIVETH A DEONTIC Person Action"
  , "w g k MEANS r scale WHERE scale j MEANS g k + j"
  , ""
  , "GIVEN k IS A NUMBER"
  , "GIVETH A Box"
  , "bx k MEANS Box (GIVEN j IS A NUMBER YIELD j + k)"
  , ""
  , "GIVEN b IS A Box"
  , "GIVETH A DEONTIC Person Action"
  , "rb b MEANS r (b's h)"
  , ""
  ]

-- | A program of its own for each contract (@\@@ stands for the copy's name),
-- what to read before the contract, and the contracts for one operator, given
-- the rule that an operator needs for a warm-up (one that is due at 100 under
-- RAND, which the event meets, and at 1 under ROR, which it does not).
data Scenario = MkScenario
  { scenarioName :: String
  , scenarioProgram :: [Text]
  , scenarioReads :: [Text]
  , scenarioLeaves :: Text -> Text -> [Text]
  }

-- | All the ways to take three leaves under an operator, grouped to the left.
threeLeaves :: [Text] -> Text -> [Text]
threeLeaves leaves operator =
  [ "(" <> a <> " " <> operator <> " " <> b <> ") " <> operator <> " " <> c | [a, b, c] <- permutations leaves ]

higherOrderScenarios :: [Scenario]
higherOrderScenarios =
  [ MkScenario "constants" constantProgram [] \ op _ -> threeLeaves ["r f@", "r g@", "r k@"] op
  , MkScenario "constants read first" constantProgram ["#EVAL f@ 0", "#EVAL g@ 0", "#EVAL k@ 0"] \ op _ -> threeLeaves ["r f@", "r g@", "r k@"] op
  , MkScenario "an alias in two bodies"
      [ "GIVEN x IS A NUMBER", "GIVETH A NUMBER", "f@ x MEANS IF x > 0 THEN x ELSE alias@ 5"
      , "GIVETH A FUNCTION FROM NUMBER TO NUMBER", "alias@ MEANS f@"
      , "GIVEN x IS A NUMBER", "GIVETH A NUMBER", "g@ x MEANS IF x > 0 THEN x * 2 ELSE alias@ 5"
      , "GIVEN x IS A NUMBER", "GIVETH A NUMBER", "k@ x MEANS IF x > 0 THEN x * 2 ELSE k@ 5" ]
      [] \ op _ -> threeLeaves ["r f@", "r g@", "r k@"] op
  , MkScenario "two aliases of two functions that call them" aliasProgram [] \ op warm -> aliasContracts op warm
  , MkScenario "two aliases, read first" aliasProgram ["#EVAL f1@ 0", "#EVAL f2@ 0"] \ op warm -> aliasContracts op warm
  ] <>
  [ MkScenario ("a record of functions read by " <> how <> (if null reads_ then "" else ", read first")) (tableProgram body) reads_ \ op warm -> tableContracts op warm
  | (how, body) <-
      [ ("a LET", \ t n -> "LET hh IS " <> t <> "'s h IN hh " <> n)
      , ("a WHERE", \ t n -> "hh " <> n <> " WHERE hh MEANS " <> t <> "'s h")
      , ("a CONSIDER", \ t n -> "(CONSIDER " <> t <> " WHEN Box hh THEN hh " <> n <> ")") ]
  , reads_ <- [["#EVAL f1@ 0", "#EVAL f2@ 0"], []] ] <>
  [ MkScenario "a function made by a rule's own WHERE" [] [] \ op _ -> ["w double 3 " <> op <> " w triple 3", "w triple 3 " <> op <> " w double 3"]
  , MkScenario "a function held by a record" [] [] \ op _ -> ["rb (bx 5) " <> op <> " rb (bx 12)", "rb (bx 12) " <> op <> " rb (bx 5)"]
  , MkScenario "a constant that two others name, read by the function it leads back to" twoParentsProgram [] \ op warm ->
      [ "(" <> warm <> " f@ " <> op <> " r " <> a <> ") " <> op <> " r " <> b | (a, b) <- [("h@", "k@"), ("k@", "h@")] ]
  , MkScenario "a constant read by a function and by one it calls" nestedProgram [] \ op _ ->
      ["r f@ " <> op <> " r f2@", "r f2@ " <> op <> " r f@"]
  ]
  where
    -- f comes to 1, h to 6 and k to 16, through the constant c, which f 5
    -- defines, and the two constants p1 and p2 that name it. The key of p2
    -- holds a way back to f. It is closed only when it is not: when the
    -- request for the key of f reads p2 after p1, c has been read already
    -- and a second read of it must still say that it leads out of p2.
    twoParentsProgram =
      [ "GIVEN x IS A NUMBER", "GIVETH A NUMBER", "f@ x MEANS IF x > 0 THEN x ELSE p1@ - p2@"
      , "GIVETH A NUMBER", "c@ MEANS f@ 5"
      , "GIVETH A NUMBER", "p1@ MEANS c@ + 2"
      , "GIVETH A NUMBER", "p2@ MEANS c@ + 1"
      , "GIVEN x IS A NUMBER", "GIVETH A NUMBER", "h@ x MEANS IF x > 0 THEN x * 3 ELSE p2@"
      , "GIVEN x IS A NUMBER", "GIVETH A NUMBER", "k@ x MEANS IF x > 0 THEN x * 3 ELSE k@ 5 + 1" ]
    -- f comes to 2 and f2 to 11. The constant t, which f 5 defines, is read in
    -- the body of f and again in the body of g, which f calls: it leads back to
    -- f, which is one function out when g is read and none when f is. Read in
    -- g as it was read in f, it would say that g calls itself, and f would have
    -- the key of f2, whose g2 does.
    nestedProgram =
      [ "GIVEN x IS A NUMBER", "GIVETH A NUMBER", "f@ x MEANS IF x > 0 THEN x - 4 ELSE t@ + g@ 0"
      , "GIVETH A NUMBER", "t@ MEANS f@ 5"
      , "GIVEN y IS A NUMBER", "GIVETH A NUMBER", "g@ y MEANS IF y > 0 THEN y * 2 ELSE t@"
      , "GIVEN x IS A NUMBER", "GIVETH A NUMBER", "f2@ x MEANS IF x > 0 THEN x - 4 ELSE t2@ + g2@ 0"
      , "GIVETH A NUMBER", "t2@ MEANS f2@ 5"
      , "GIVEN y IS A NUMBER", "GIVETH A NUMBER", "g2@ y MEANS IF y > 0 THEN y * 2 ELSE g2@ 5" ]
    -- f and g come to 5 and k to 10, through the constant c, which f 5 defines
    constantProgram =
      [ "GIVEN x IS A NUMBER", "GIVETH A NUMBER", "f@ x MEANS IF x > 0 THEN x ELSE c@"
      , "GIVETH A NUMBER", "c@ MEANS f@ 5"
      , "GIVEN x IS A NUMBER", "GIVETH A NUMBER", "g@ x MEANS IF x > 0 THEN x * 2 ELSE c@"
      , "GIVEN x IS A NUMBER", "GIVETH A NUMBER", "k@ x MEANS IF x > 0 THEN x * 2 ELSE k@ 5" ]
    -- f1 comes to 10 and f2 to 5, each through a name that is another for it
    aliasProgram =
      [ "GIVEN x IS A NUMBER", "GIVETH A NUMBER", "f1@ x MEANS IF x > 0 THEN x ELSE alias1@ 10"
      , "GIVETH A FUNCTION FROM NUMBER TO NUMBER", "alias1@ MEANS f1@"
      , "GIVEN x IS A NUMBER", "GIVETH A NUMBER", "f2@ x MEANS IF x > 0 THEN x ELSE alias2@ 5"
      , "GIVETH A FUNCTION FROM NUMBER TO NUMBER", "alias2@ MEANS f2@" ]
    aliasContracts operator warm =
      [ "(" <> warm <> " " <> wa <> " " <> operator <> " " <> warm <> " " <> wb <> ") " <> operator <> " (r " <> la <> " " <> operator <> " r " <> lb <> ")"
      | (wa, wb) <- [("f1@", "f2@"), ("f2@", "f1@")]
      , (la, lb) <- [("alias1@", "alias2@"), ("alias2@", "alias1@")] ]
    -- the same through a record each function is held by
    tableProgram body =
      [ "GIVETH A Box", "tab1@ MEANS Box f1@"
      , "GIVEN x IS A NUMBER", "GIVETH A NUMBER", "f1@ x MEANS IF x > 0 THEN x ELSE " <> body "tab1@" "10"
      , "GIVETH A Box", "tab2@ MEANS Box f2@"
      , "GIVEN x IS A NUMBER", "GIVETH A NUMBER", "f2@ x MEANS IF x > 0 THEN x ELSE " <> body "tab2@" "5" ]
    tableContracts operator warm =
      [ "(" <> warm <> " " <> wa <> " " <> operator <> " " <> warm <> " " <> wb <> ") " <> operator <> " (r (" <> la <> "'s h) " <> operator <> " r (" <> lb <> "'s h))"
      | (wa, wb) <- [("f1@", "f2@"), ("f2@", "f1@")]
      , (la, lb) <- [("tab1@", "tab2@"), ("tab2@", "tab1@")] ]

-- | The contracts of a scenario under an operator, with the warm-up rule it uses.
higherOrderContracts :: Scenario -> Text -> [Text]
higherOrderContracts sc operator = sc.scenarioLeaves operator (if operator == "RAND" then "qlate" else "qearly")

-- | Modules that hold each scenario's contracts under RAND and ROR, a program
-- of its own for each, and what each is to answer without the memo: the
-- pair is breached under RAND and fulfilled under ROR.
higherOrderModules :: [(String, Text, [Text -> Bool])]
higherOrderModules =
  [ ( "higher-order " <> sc.scenarioName <> " " <> Text.unpack operator <> " " <> show (n :: Int)
    , Text.unlines (higherOrderDeclarations <> concatMap fst chunk)
    , concatMap snd chunk )
  | sc <- higherOrderScenarios
  , operator <- ["RAND", "ROR"]
  , let copies =
          [ ( concatMap (\ l -> if " MEANS " `Text.isInfixOf` l then [fill l, ""] else [fill l]) sc.scenarioProgram <>
              [ "", "GIVETH A DEONTIC Person Action", "contract" <> suffix <> " MEANS " <> fill contract, "" ] <>
              map fill sc.scenarioReads <>
              [ "", "#TRACE contract" <> suffix <> " AT 0 WITH", "  PARTY Alice DOES act AT 7", "" ]
            , map (const (const True)) sc.scenarioReads <>
              [ if operator == "RAND" then Text.isInfixOf "BREACHED" else (== "FULFILLED") ] )
          | (k, contract) <- zip [0 :: Int ..] (higherOrderContracts sc operator)
          , let suffix = "X" <> Text.pack (show k)
                fill = Text.replace "@" suffix ]
  , (n, chunk) <- zip [0 ..] (chunksOf 6 copies) ]
  where
    chunksOf size xs = case splitAt size xs of
      (c, []) -> [c | not (null c)]
      (c, rest) -> c : chunksOf size rest

-- | A pair of the decoded values 'decodedArguments' starts with, as the module
-- of the probe that found the first wrong verdict: the first is due at 100 and
-- the second at 1, and the event is at 50.
decodedPair :: Text -> String -> String -> Text
decodedPair operator a b = Text.unlines
  [ "DECLARE Person IS ONE OF Alice, Bob"
  , "DECLARE Action IS ONE OF act"
  , "DECLARE Rec HAS x IS A NUMBER"
  , "DECLARE Rec2 HAS x IS A NUMBER"
  , "                 y IS A MAYBE NUMBER"
  , ""
  , "GIVETH AN EITHER STRING Rec"
  , "v1 MEANS JSONDECODE \"{\\\"x\\\":1}\""
  , ""
  , "GIVETH AN EITHER STRING Rec2"
  , "v2 MEANS JSONDECODE \"{\\\"x\\\":1}\""
  , ""
  , "GIVEN a IS A TYPE"
  , "      v IS AN a"
  , "GIVETH A NUMBER"
  , "days v MEANS IF JSONENCODE v EQUALS \"{\\\"RIGHT\\\":{\\\"x\\\":1}}\" THEN 100 ELSE 1"
  , ""
  , "GIVEN a IS A TYPE"
  , "      v IS AN a"
  , "GIVETH A DEONTIC Person Action"
  , "r v MEANS PARTY Alice MUST act WITHIN days v"
  , ""
  , "GIVETH A DEONTIC Person Action"
  , "m MEANS r " <> name a <> " " <> operator <> " r " <> name b
  , ""
  , "#TRACE m AT 0 WITH"
  , "  PARTY Alice DOES act AT 50"
  ]
  where
    name "first" = "v1"
    name _ = "v2"

-- | A module with a rule @x@ that passes an argument it never reads, as the
-- #TRACE in 'LateEventScaleSpec' does, at a few windows.
unreadModule :: [Text] -> Text -> Text -> Text -> Text
unreadModule declarations parameterType argument first = Text.unlines $
  [ "DECLARE Person IS ONE OF Alice, Bob"
  , "DECLARE Action IS ONE OF act"
  , ""
  ] <> declarations <>
  [ ""
  , "GIVEN n IS A " <> parameterType
  , "GIVETH A DEONTIC Person Action"
  , "`x` n MEANS"
  , "  PARTY Alice MUST act WITHIN 1"
  , "  HENCE (IF 1 EQUALS 2 THEN `y` n ELSE FULFILLED)"
  , "  LEST (`x` (" <> argument <> ") RAND `y` (" <> argument <> "))"
  , ""
  , "GIVEN n IS A " <> parameterType
  , "GIVETH A DEONTIC Person Action"
  , "`y` n MEANS"
  , "  PARTY Bob MUST act WITHIN 1"
  , "  HENCE (IF 1 EQUALS 2 THEN `x` n ELSE FULFILLED)"
  , "  LEST (`x` (" <> argument <> ") RAND `y` (" <> argument <> "))"
  , ""
  , "#TRACE `x` (" <> first <> ") AT 0 WITH"
  , "  WAITUNTIL 5"
  ]

-- | The two LETs of 'keptApartLets' under a RAND, with the second's event late
-- for it.
letModule :: Text -> Text -> Text
letModule a b = Text.unlines
  [ "DECLARE Person IS ONE OF Alice, Bob"
  , "DECLARE Action IS ONE OF act"
  , ""
  , "GIVEN n IS A NUMBER"
  , "GIVETH A DEONTIC Person Action"
  , "`y` n MEANS PARTY Bob MUST act WITHIN n"
  , ""
  , "GIVETH A DEONTIC Person Action"
  , "`x` MEANS"
  , "  PARTY Alice MUST act WITHIN 0.5"
  , "  LEST (`y` (" <> a <> ")"
  , "        RAND `y` (" <> b <> "))"
  , ""
  , "#TRACE `x` AT 0 WITH"
  , "  PARTY Bob DOES act AT 1.7"
  ]
