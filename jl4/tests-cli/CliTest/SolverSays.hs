-- | What @l4 prove@ says when the solver says this, as one table, and after it
-- the few checks that cannot be put in that form.
--
-- A check names a fixture, the options, what each stand-in solver replies
-- ('StubReply'), the exit status, and for each @#ASSERT@ that matters its line,
-- its verdict and words that the answer must say. The runner also checks that
-- each stand-in was asked, unless the check says it is not, and that every text
-- a reply is keyed by is in a script that the stand-in was given: a key that
-- matches nothing gets the last reply, and says nothing about it.
--
-- A line 'Owed' states what is right and is not so today: the example is
-- reported as pending while the program says otherwise, and fails once the
-- program says it, so that the line is made a 'Claim'.
module CliTest.SolverSays (spec, fixtures) where

import Control.Monad (forM, forM_, unless, when)
import Data.Aeson (Value (..))
import qualified Data.Aeson.Key as Key
import qualified Data.Aeson.KeyMap as KeyMap
import qualified Data.ByteString as BS
import Data.Foldable (toList)
import Data.List (intercalate, isInfixOf, isPrefixOf, isSuffixOf, nub)
import qualified Data.Text as T
import qualified Data.Text.Encoding as TE
import System.Directory (copyFile, doesFileExist, listDirectory, makeAbsolute)
import System.Exit (ExitCode (..))
import System.FilePath ((</>))
import System.IO.Temp (withSystemTempDirectory)
import Test.Hspec

import CliTest.Common
import CliTest.Prove (withStubSolvers)
import CliTest.Report (arrayAt, decodeOrFail, field, intAt, objectStrings, stringAt)
import CliTest.StubReply (StubReply (..))

----------------------------------------------------------------------------
-- The table
----------------------------------------------------------------------------

data Check = Check
  { title    :: String
  , file     :: FilePath                -- ^ under 'fixtureDir'
  , options  :: [String]
  , stubs    :: [(String, StubReply)]
  , notAsked :: [String]                -- ^ the stubs that must not be asked
  , status   :: ExitCode
  , claims   :: [Claim]
  }

data Claim
  = Claim Int String [String]
    -- ^ the line of the @#ASSERT@, the verdict, words the answer says
  | Owed Int String String [String]
    -- ^ the line, today's verdict, the right verdict, words of the right answer

unsat, unknown :: StubReply
unsat = Says "unsat\n(error \"cannot get value unless after a SAT or UNKNOWN response.\")" 0
unknown = Says "unknown" 0

-- | The reply to the question whether an assertion's condition can be met,
-- which @l4 prove@ asks after it has a proof; every other question is told
-- 'unsat'. The question negates the goal alone, where the question about the
-- claim negates the goal with its definedness.
onCondition :: StubReply -> StubReply
onCondition reply = ByPosition [("(assert (not |l4.goal|))", reply)] unsat

-- | A model, as a solver prints it after @sat@.
sat :: String -> StubReply
sat model = Says ("sat\n(" <> model <> " (|l4.defined| true) (|l4.goal| false))") 0

-- | A stop at a limit of the evaluator.
limits :: [String]
limits = ["--eval-timeout", "1", "--max-eval-memory-mb", "200"]

checks :: [Check]
checks =
  [ Check "checks a proof at NOTHING and at JUST of each kind of value, against a solver that says unsat to everything"
      "prove/maybe-samples.l4" ["--solver-first"] [("z3", unsat)] [] (ExitFailure 4)
      [ Claim n "defect" ["at " <> point <> " the evaluator says it is FALSE"]
      | (n, point) <-
          [ (7, "m = NOTHING"), (8, "m = JUST OF 0"), (9, "m = JUST OF 5000")
          , (10, "d = NOTHING"), (11, "d = JUST OF 29 February 2020") ] ]
  , Check "checks a proof at each constructor of an instance, and at the values inside, against a solver that says unsat to everything"
      "prove/parametric-samples.l4" ["--solver-first"] [("z3", unsat)] [] (ExitFailure 4)
      [ Claim n "defect" ["at " <> point <> " the evaluator says it is FALSE"]
      | (n, point) <-
          [ (15, "o = Absent"), (16, "o = Present OF 5000")
          , (17, "p = Pair OF 5000, FALSE"), (18, "p = Pair OF 0, TRUE") ] ]
  , Check "lists the solvers that gave no answer, and names the one that did"
      "section-given/second-holds.l4" [] [("z3", unknown), ("cvc5", unsat)] [] ExitSuccess
      [ Claim 6 "proved" ["answeredBy=cvc5", "noAnswerFrom=reason=the solver said unknown, solver=z3"] ]
  , Check "reports `add months` of an input number of months as unknown with a timeout, and never as proved, when the solver gives no answer"
      "prove/dates-add-months-input.l4" ["--solver", "z3", "--timeout", "1"] [("z3", Hangs)] [] (ExitFailure 3)
      [ Claim 13 "unknown" ["timeout after 1s", "noAnswerFrom=reason=timeout after 1s, solver=z3"] ]
  , Check "refutes the claims that an input it is not handed, or a record, may stop, and proves the ones that hold"
      "section-given/parts.l4" [] [("z3", onCondition unknown)] [] (ExitFailure 2)
      [ Claim 21 "refuted" ["the assertion raises there"], Claim 23 "proved" []
      , Claim 43 "refuted" ["the assertion raises there"], Claim 44 "proved" [] ]
  , Check "does not take for a proof an answer that opens with an error"
      "prove/parts-half.l4" [] [("z3", Says "(error \"line 3: unknown constant\")\nunsat" 1)] [] (ExitFailure 4)
      [ Claim 9 "defect" ["unexpected solver output"] ]
  , Check "exits 1 at a stop at an evaluation limit, and keeps the answers of the assertions before it"
      "prove/eval-limit-after.l4" limits [("z3", unsat)] [] (ExitFailure 1)
      [ Claim 11 "proved" [], Claim 12 "refuted" ["Division by zero"] ]
  , Check "still reports a question the solver rejected when the run stops at a limit, and exits 1"
      "prove/eval-limit-after.l4" limits [("z3", Says "(error \"boom\")" 0)] [] (ExitFailure 1)
      [ Claim 11 "defect" ["unexpected solver output"], Claim 12 "refuted" [] ]
  , Check "tries values too where a solver said sat and its values cannot be read"
      "section-given/second-fails.l4" ["--solver-first"]
      [("z3", sat "(|l4_x| (root-obj (+ (^ x 2) (- 2)) 1))")] [] (ExitFailure 3)
      [ Owed 6 "unknown" "refuted" [] ]
  , Check "reports a point where the premises hold and the evaluator finds the assertion FALSE as a DEFECT"
      "prove/premises-replay.l4" ["--solver-first"]
      [("z3", onCondition (sat "(|l4_a| (/ 1.0 15.0))"))] [] ExitSuccess
      [ Claim 9 "proved" [], Owed 13 "proved" "defect" ["a = 1 DIVIDED BY 15, b = 0"] ]
  , Check "reports a point where the solver says the premises hold and the evaluator does not as a DEFECT"
      "prove/vacuous.l4" ["--solver-first"] [("z3", onCondition (sat "(|l4_age| 20.0)"))] [] ExitSuccess
      [ Owed 14 "proved" "defect" ["age = 20"] ]
  , Check "says it is not known whether the premises can hold when no solver answers that question"
      "prove/vacuous.l4" ["--solver-first"] [("z3", onCondition unknown)] [] ExitSuccess
      [ Owed 14 "proved" "proved" ["is not known"] ]
  ]

----------------------------------------------------------------------------
-- The runner
----------------------------------------------------------------------------

keys :: StubReply -> [String]
keys = \case
  ByPosition keyed other -> map fst keyed <> concatMap (keys . snd) keyed <> keys other
  _ -> []

-- | All that an answer says, as one text: each field as @name=value@.
flat :: Value -> String
flat = \case
  String t -> T.unpack t
  Object o -> intercalate ", " [ Key.toString k <> "=" <> flat v | (k, v) <- KeyMap.toList o ]
  Array xs -> intercalate "; " (map flat (toList xs))
  Number n -> show (round n :: Int)
  Bool b -> show b
  Null -> "null"

answerAt :: [Value] -> Int -> IO Value
answerAt answers line = case [ a | a <- answers, intAt "line" a == Just line ] of
  [a] -> pure a
  found -> fail ("expected one answer for line " <> show line <> ", got " <> show (length found))

says :: Value -> [String] -> Bool
says a = all (`isInfixOf` flat a)

held :: [Value] -> Claim -> IO ()
held answers = \case
  Claim line verdict ws -> do
    a <- answerAt answers line
    (line, stringAt "verdict" a) `shouldBe` (line, Just verdict)
    forM_ ws \w -> (line, flat a) `shouldSatisfy` ((w `isInfixOf`) . snd)
  Owed line today right ws -> do
    a <- answerAt answers line
    when (stringAt "verdict" a == Just right && says a ws) $
      expectationFailure ("line " <> show line <> " now says " <> right <> ": make its Owed a Claim")
    (line, stringAt "verdict" a) `shouldBe` (line, Just today)

run :: FilePath -> Check -> IO ()
run bin c = withStubSolvers c.stubs \dir env -> do
  Output code sout serr <- runL4WithEnv (Just env) bin ("prove" : (fixtureDir </> c.file) : "--json" : c.options)
  report <- if null sout then fail ("l4 prove gave no report: " <> serr) else decodeOrFail sout
  forM_ c.stubs \(name, reply) -> do
    let kept = dir </> name <> ".all"
    asked <- doesFileExist kept
    (name, asked) `shouldBe` (name, name `notElem` c.notAsked)
    when asked do
      asked' <- readUtf8 kept
      forM_ (keys reply) \k -> (name, k) `shouldSatisfy` const (k `isInfixOf` asked')
  forM_ c.claims (held (arrayAt "assertions" report))
  code `shouldBe` c.status
  let owed = [ show l <> " should be " <> right | Owed l _ right _ <- c.claims ]
  unless (null owed) $ pendingWith ("not so today: line " <> intercalate ", line " owed)

----------------------------------------------------------------------------
-- What is not a line of the table
----------------------------------------------------------------------------

-- | A script that @l4 prove --emit-smt@ writes: the fixture, the script's name,
-- what its text is, and texts it has nowhere.
data Script = Script String FilePath FilePath Text' [String]

data Text'
  = Has [String]   -- ^ it has these lines, among others
  | Whole [String] -- ^ these are all its lines

scripts :: [Script]
scripts =
  [ Script "gives a MAYBE NUMBER and a MAYBE DATE one datatype each, with constructors and selectors of their own"
      "prove/maybe.l4" "maybe-158-1.smt2"
      (Has [ "(declare-datatypes ((|l4T_MAYBE DATE| 0) (|l4T_MAYBE NUMBER| 0)) (((|l4C_NOTHING|) (|l4C_JUST| (|l4F_MAYBE DATE#JUST#1| Int))) ((|l4C_NOTHING_2|) (|l4C_JUST_2| (|l4F_MAYBE NUMBER#JUST#1| Real)))))" ])
      []
  , Script "gives each instance one datatype, with constructors and selectors of its own"
      "prove/parametric.l4" "parametric-97-1.smt2"
      (Has [ "(declare-datatypes ((|l4T_Pair OF NUMBER, BOOLEAN| 0) (|l4T_Pair OF BOOLEAN, NUMBER| 0)) (((|l4C_Pair| (|l4F_Pair OF NUMBER, BOOLEAN#first| Real) (|l4F_Pair OF NUMBER, BOOLEAN#second| Bool))) ((|l4C_Pair_2| (|l4F_Pair OF BOOLEAN, NUMBER#first| Bool) (|l4F_Pair OF BOOLEAN, NUMBER#second| Real)))))" ])
      []
  , Script "writes a call at two types as each type has it"
      "prove/polymorphic.l4" "polymorphic-57-1.smt2"
      (Has [ "(define-fun |l4.same.1| () Bool ((_ is l4C_red) |l4_c|))"
           , "(define-fun |l4.same.2| () Bool (= |l4_n| 5.0))" ])
      []
  , Script "says of MODULO by a whole number that it is defined only for a whole number"
      "prove/dates-int-arithmetic.l4" "dates-int-arithmetic-30-1.smt2"
      (Has [ "(define-fun |l4.defined| () Bool (is_int |l4_x|))" ])
      []
  , Script "writes this, and no calendar, for a claim that takes no date apart"
      "prove/dates-order.l4" "dates-order-14-1.smt2"
      (Whole
        [ "; l4 prove: the negation of #ASSERT a AT MOST b OR b AT MOST a, at dates-order.l4:14:1-35"
        , "(set-option :produce-models true)"
        , "(set-logic ALL)"
        , "(declare-const |l4_a| Int)"
        , "(declare-const |l4_b| Int)"
        , "(define-fun |l4.____LEQ____.1| () Bool (<= |l4_a| |l4_b|))"
        , "(define-fun |l4.____LEQ____.2| () Bool (<= |l4_b| |l4_a|))"
        , "(define-fun |l4.goal| () Bool (or |l4.____LEQ____.1| |l4.____LEQ____.2|))"
        , "(define-fun |l4.defined| () Bool true)"
        , "(assert (not (and |l4.defined| |l4.goal|)))"
        , "(check-sat)"
        , "(get-value (|l4_a| |l4_b| |l4.defined| |l4.goal|))" ])
      [ "l4.calendar" ]
  , Script "writes the calendar into a script that takes a date apart"
      "prove/dates-calendar.l4" "dates-calendar-13-1.smt2"
      (Has [ "(define-fun |l4.goal| () Bool (>= |l4.year.1| 1))" ])
      []
  ]

-- | The answers of @l4 prove FILE --json@, with its exit status.
answersOf :: FilePath -> Maybe [(String, String)] -> [String] -> IO (ExitCode, [Value])
answersOf bin env args = do
  Output code sout serr <- runL4WithEnv env bin ("prove" : "--json" : args)
  report <- if null sout then fail ("l4 prove gave no report: " <> serr) else decodeOrFail sout
  pure (code, arrayAt "assertions" report)

-- | The @l4 prove@ of a claim over a record or a @MAYBE@, and @l4 run@ of the
-- rules applied to the counterexample that it prints.
replayed :: FilePath -> String -> Int -> String -> String -> IO ()
replayed bin fixture line name call =
  withStubSolvers [("z3", unsat)] \_ env -> do
    (_, answers) <- answersOf bin (Just env) [fixtureDir </> fixture]
    a <- answerAt answers line
    let value = lookup name (maybe [] objectStrings (field "counterexample" a))
    case value of
      Nothing -> expectationFailure ("no counterexample for " <> name <> ": " <> flat a)
      Just v -> do
        rules <- readUtf8 (fixtureDir </> fixture)
        withSystemTempDirectory "l4-prove-replay" \dir -> do
          let file' = dir </> "replay.l4"
              text = unlines (takeWhile (not . ("\167" `isPrefixOf`)) (lines rules))
          BS.writeFile file' (TE.encodeUtf8 (T.pack (text <> "#EVAL " <> call <> " (" <> v <> ") AT LEAST 0\n")))
          Output code rout _ <- runL4 bin ["run", file']
          code `shouldBe` ExitSuccess
          rout `shouldSatisfy` ("FALSE" `isInfixOf`)

-- | The line of daydate.l4 that the test of an edited library changes, and what
-- it is changed to: the reading of its local is a section GIVEN.
leapAsShipped, leapEdited :: T.Text
leapAsShipped = T.unlines
  [ "GIVEN year  IS A NUMBER"
  , "GIVETH A BOOLEAN"
  , "@nlg %year% is a leap year"
  , "`is leap year` MEANS"
  , "            y MODULO 4   EQUALS 0"
  , "    AND NOT y MODULO 100 EQUALS 0"
  , "    OR      y MODULO 400 EQUALS 0"
  , "    WHERE"
  , "      y MEANS FLOOR year"
  ]
leapEdited = T.unlines
  [ "§§ `Leap years`"
  , "    GIVEN y IS A NUMBER"
  , ""
  , "GIVEN year  IS A NUMBER"
  , "GIVETH A BOOLEAN"
  , "@nlg %year% is a leap year"
  , "`is leap year` MEANS"
  , "            `y _` MODULO 4   EQUALS 0"
  , "    AND NOT y MODULO 100 EQUALS 0"
  , "    OR      `y _` MODULO 400 EQUALS 0"
  , "    WHERE"
  , "      `y _` MEANS FLOOR year"
  ]

fixtures :: [FilePath]
fixtures =
  nub ([ fixtureDir </> c.file | c <- checks ] <> [ fixtureDir </> f | Script _ f _ _ _ <- scripts ])
    <> map (fixtureDir </>)
         [ "prove/refuse-local-chain.l4", "prove/maybe-coverage.l4", "prove/refuse-coverage.l4"
         , "prove/polymorphic-coverage.l4", "prove/parametric-coverage.l4", "prove/dates-own-daydate/libpath.l4" ]

spec :: FilePath -> Spec
spec bin = describe "l4 prove, by what the solver says" $ do
  forM_ checks \c -> it (c.title <> " (" <> c.file <> ")") $ run bin c

  describe "the scripts it writes" $
    forM_ scripts \(Script name fixture script wanted hasNot) ->
      it (name <> " (" <> fixture <> ")") $
        withSystemTempDirectory "l4-prove-smt" \dir -> do
          Output code _ serr <- runL4 bin ["prove", fixtureDir </> fixture, "--emit-smt", dir]
          (code, serr) `shouldSatisfy` ((== ExitSuccess) . fst)
          text <- lines . filter (/= '\r') <$> readUtf8 (dir </> script)
          case wanted of
            Has ls -> forM_ ls \l -> text `shouldContain` [l]
            Whole ls -> text `shouldBe` ls
          forM_ hasNot \t -> unlines text `shouldSatisfy` (not . (t `isInfixOf`))

  -- the chain is as long as the rules write it: neither the proof nor the
  -- script grows faster than the chain
  it "reads a chain of 14, 20 and 30 locals of a type that only the claim tells, in scripts as long as the chain, in a heap of 300 MB" $ withZ3 $ do
    let chain = fixtureDir </> "prove" </> "refuse-local-chain.l4"
        heap = ["+RTS", "-M300m", "-RTS"]
    (code, answers) <- answersOf bin Nothing ([chain, "--solver", "z3"] <> heap)
    code `shouldBe` ExitFailure 3
    forM_ ([ Claim n "proved" [] | n <- [12, 29, 52] ] <> [ Claim 85 "partial" ["w0"] ]) (held answers)
    withSystemTempDirectory "l4-prove-smt" \dir -> do
      Output code' _ _ <- runL4 bin (["prove", chain, "--emit-smt", dir] <> heap)
      code' `shouldBe` ExitSuccess
      names <- listDirectory dir
      length names `shouldSatisfy` (>= 4)
      sizes <- forM names \n -> length <$> readUtf8 (dir </> n)
      maximum sizes `shouldSatisfy` (< 20000)

  describe "a counterexample it prints gives the same answer under l4 run" $ do
    it "of a MAYBE of a record" $
      replayed bin "prove/maybe.l4" 130 "i" "`price or zero`"
    it "of a record with two inputs of type" $
      replayed bin "prove/parametric.l4" 100 "p" "`first of a pair`"

  it "leaves the Catala witness gate refusing MAYBE, REFUSE, a rule of any type and a type that takes parameters, by name" $
    forM_
      [ ("maybe-coverage", [("fee for a maybe", "the parametric type `MAYBE`"), ("fee by a built maybe", "a call to `JUST`")])
      , ("refuse-coverage", [(d, "this kind of expression") | d <- ["fee with an input", "fee refused in the condition", "fee bare"]])
      , ("polymorphic-coverage", [("fee for a number", "the polymorphic definition `same`")])
      , ("parametric-coverage", [(d, "the parametric type `Pair`") | d <- ["fee for a pair", "fee by a built pair"]])
      ] \(name, refused) -> do
        Output _ _ serr <- runL4 bin ["export", "catala", fixtureDir </> "prove" </> name <> ".l4"]
        forM_ refused \(decision, why) ->
          serr `shouldSatisfy`
            (("no witness gate for `" <> decision <> "` (out of fragment: " <> why <> "); its ladder keeps the exhaustive grid") `isInfixOf`)

  it "proves a claim over a Date of an edited library, whose reading of a local is a section GIVEN" $
    withStubSolvers [("z3", unsat)] \_ env -> withSystemTempDirectory "l4-prove-libpath" \tmp -> do
      libraries <- makeAbsolute (".." </> "jl4-core" </> "libraries")
      names <- filter (".l4" `isSuffixOf`) <$> listDirectory libraries
      forM_ names \n -> copyFile (libraries </> n) (tmp </> n)
      original <- T.replace "\r\n" "\n" . TE.decodeUtf8 <$> BS.readFile (tmp </> "daydate.l4")
      unless (leapAsShipped `T.isInfixOf` original) $
        expectationFailure "the `is leap year` of daydate.l4 is not the text this test edits: update the test"
      BS.writeFile (tmp </> "daydate.l4") (TE.encodeUtf8 (T.replace leapAsShipped leapEdited original))
      let withLibrary = ("JL4_LIBRARY_PATH", tmp) : filter ((/= "JL4_LIBRARY_PATH") . fst) env
      (code, answers) <- answersOf bin (Just withLibrary) [fixtureDir </> "prove" </> "dates-own-daydate" </> "libpath.l4"]
      code `shouldBe` ExitSuccess
      held answers (Claim 10 "proved" [])
