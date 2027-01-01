-- | What @l4 prove@ does where it was said less than unstable's prover said,
-- or said something that was not so.
module CliTest.PortsProve (spec) where

import Control.Monad (forM_, replicateM)
import Data.List (isInfixOf, isPrefixOf, isSuffixOf, nub, sort)
import qualified Data.ByteString as BS
import qualified Data.Text as T
import qualified Data.Text.Encoding as TE
import System.Exit (ExitCode (..))
import System.Directory (doesFileExist, listDirectory)
import System.FilePath ((</>))
import System.IO.Temp (withSystemTempDirectory)
import System.Process (readProcessWithExitCode)
import Test.Hspec

import CliTest.Common
import CliTest.Prove (withStubSolvers)
import CliTest.Report (arrayAt, jsonRun, runner, stringAt)
import CliTest.StubReply (StubReply (..))

proveFixture :: String -> FilePath
proveFixture name = fixtureDir </> "prove" </> name

-- | The row of the @#ASSERT@ on this line, and the indented lines under it.
rowFor :: Int -> String -> [String]
rowFor n sout =
  case break isRow (lines sout) of
    (_, r : rest) -> r : takeWhile ("          " `isPrefixOf`) rest
    _ -> []
 where
  isRow l = case words l of
    _ : loc : "#ASSERT" : _ -> (show n <> ":") `isPrefixOf` loc
    _ -> False

verdictOf :: Int -> String -> String
verdictOf n sout = case rowFor n sout of
  (r : _) -> takeWhile (/= ' ') (dropWhile (== ' ') r)
  [] -> "<no row for line " <> show n <> ">"

-- | The row's text on one line, however it was wrapped.
saidOf :: Int -> String -> String
saidOf n = unwords . words . unwords . rowFor n

unknownReply, unsatReply :: StubReply
unknownReply = Says "unknown\n((l4_x 0.0) (l4.defined true) (l4.goal true))" 0
unsatReply = Says "unsat\n(error \"cannot get value unless after a SAT or UNKNOWN response.\")" 0

-- | What is divided, the divisor, and the floor of the quotient: 'Nothing'
-- where the evaluator raises.
floorCases :: [(String, String, Maybe Integer)]
floorCases =
  [ (x, k, f)
  | (x, fs) <-
      [ ("7.5", [Just 7, Just 1, Just 1, Nothing, Just (-2), Just 3])
      , ("(0 MINUS 0.5)", [Just (-1), Just (-1), Just (-1), Nothing, Just 0, Just (-1)])
      , ("(0 MINUS 7.5)", [Just (-8), Just (-2), Just (-2), Nothing, Just 1, Just (-3)])
      , ("9", [Just 9, Just 2, Just 2, Nothing, Just (-3), Just 3])
      , ("(0 MINUS 8)", [Just (-8), Just (-2), Just (-2), Nothing, Just 2, Just (-4)])
      ]
  , (k, f) <- zip floorDivisors fs
  ]

floorDivisors :: [String]
floorDivisors = ["1", "4", "(2 PLUS 2)", "0", "(0 MINUS 4)", "2.5"]

-- | A program, written as UTF-8 whatever the locale.
writeProgram :: FilePath -> [String] -> IO ()
writeProgram path = BS.writeFile path . TE.encodeUtf8 . T.pack . unlines

-- | A program that reads the section input x, its first line of body on line 4.
overX :: [String] -> [String]
overX body = ["§ `Floor of a quotient`", "    GIVEN x IS A NUMBER", ""] <> body

spec :: FilePath -> Spec
spec bin = describe "l4 prove, ported from unstable's" $ do
  let prove env args = runL4WithEnv (Just env) bin ("prove" : "--solver-first" : args)
      proveAsIs args = runL4 bin ("prove" : "--solver-first" : args)

  -- The rules of a file may name an ASSUME where they have no answer yet, and
  -- its tests may never come to it. What no solver can work out stands in the
  -- way of the solver there, and not of the evaluator.
  it "lets the evaluator decide an #ASSERT that never comes to the ASSUME its rules name" $ withZ3 do
    Output code sout _ <- runL4 bin ["prove", proveFixture "placeholder-unread.l4"]
    map (`verdictOf` sout) [16, 17] `shouldBe` ["holds", "unknown"]
    unwords (rowFor 16 sout) `shouldSatisfy` ("found it TRUE without a value for what it reads" `isInfixOf`)
    code `shouldBe` ExitFailure 3

  -- A quotient that had been given a name of its own was floored as @to_int@
  -- of the name, which the solver did not decide in its time.
  describe "a FLOOR of a quotient by a positive whole constant" $ do
    it "is decided where what is divided is not whole by its sort" $ withZ3 do
      Output code sout _ <- proveAsIs [proveFixture "floor-quotient.l4", "--timeout", "10"]
      code `shouldBe` ExitFailure 2
      map (`verdictOf` sout) [9, 12, 15, 18] `shouldBe` ["proved", "proved", "proved", "refuted"]

    it "is the integers' own division, for that divisor and no other" $
      withSystemTempDirectory "l4-prove-floor" \dir -> do
        let program = dir </> "forms.l4"
        writeProgram program (overX ["#ASSERT FLOOR (x DIVIDED BY " <> k <> ") AT MOST x" | k <- floorDivisors])
        Output code _ _ <- proveAsIs [program, "--emit-smt", dir </> "smt"]
        code `shouldBe` ExitSuccess
        scripts <- mapM (\n -> readFile (dir </> "smt" </> ("forms-" <> show n <> "-1.smt2"))) [4 .. 9 :: Int]
        map ("(div (to_int |l4_x|) " `isInfixOf`) scripts `shouldBe` [False, True, True, False, False, False]
        map ("(div " `isInfixOf`) scripts `shouldBe` [False, True, True, False, False, False]

    it "gives the verdicts of l4 run, whatever is divided and whatever divides it" $ withZ3 $
      withSystemTempDirectory "l4-prove-floor" \dir -> do
        -- Two claims a case: the floor, which holds, and one more than it.
        let claims = [(x, k, f, n) | (x, k, f) <- floorCases, n <- [maybe 1 id f, maybe 2 (+ 1) f]]
            says x k n = "FLOOR (" <> x <> " DIVIDED BY " <> k <> ") EQUALS " <> (if n < 0 then "(0 MINUS " <> show (negate n) <> ")" else show n)
            expected (_, _, f, n) = case f of
              Nothing -> "assertion could not be evaluated:"
              Just q | q == n -> "assertion satisfied"
                     | otherwise -> "assertion failed"
            asVerdict :: String -> String
            asVerdict said = if said == "assertion satisfied" then "proved" else "refuted"
            asked = dir </> "asked.l4"
            given = dir </> "given.l4"
        writeProgram asked (overX ["#ASSERT x EQUALS " <> x <> " IMPLIES " <> says "x" k n | (x, k, _, n) <- claims])
        writeProgram given ["#ASSERT " <> says x k n | (x, k, _, n) <- claims]
        Output _ ran _ <- runL4 bin ["run", given]
        let evaluated = [unwords (words r) | ("Result:", r) <- zip (lines ran) (drop 1 (lines ran))]
        evaluated `shouldBe` map expected claims
        Output _ sout _ <- proveAsIs [asked, "--timeout", "10"]
        map (`verdictOf` sout) (take (length claims) [4 :: Int ..]) `shouldBe` map (asVerdict . expected) claims

  -- The JSON counterexample is an object by name, so of two inputs of one
  -- name it kept one value, at which the claim could be TRUE.
  describe "IF p THEN q ELSE TRUE, the other way to write p IMPLIES q" do
    let never = "its condition is never TRUE, so it says nothing about the rules"

    it "is told that it says nothing where its condition is never TRUE" $ withZ3 do
      Output code sout _ <- proveAsIs [proveFixture "if-else-true.l4"]
      code `shouldBe` ExitSuccess
      map (\n -> never `isInfixOf` saidOf n sout) [7, 9, 12, 15] `shouldBe` [True, True, False, False]
      (_, env) <- jsonRun (runner bin) ["prove", "--solver-first", "--json", proveFixture "if-else-true.l4"]
      [ stringAt "saysNothing" a | a <- arrayAt "assertions" env ]
        `shouldBe` [Just never, Just never, Nothing, Nothing]

    it "is told what is not tested where only the rules keep its condition from being TRUE" $ withZ3 do
      Output _ sout _ <- proveAsIs [proveFixture "vacuous.l4"]
      let untested word = "the rules never make its condition TRUE, so what comes after " <> word <> " is not tested"
      saidOf 14 sout `shouldSatisfy` (untested "THEN" `isInfixOf`)
      saidOf 17 sout `shouldSatisfy` (untested "IMPLIES" `isInfixOf`)

  -- The evaluator is asked too where the solver says the condition of a proved
  -- claim can be TRUE: no sample point may meet it.
  describe "a proof at the point where the solver says its condition can be TRUE" do
    let atPoint defined = ByPosition [("(assert (not |l4.goal|))", Says ("sat\n((|l4_x| (/ 1.0 15.0)) (|l4.defined| " <> defined <> ") (|l4.goal| false))") 0)] unsatReply
    it "is a DEFECT where the evaluator raises there and the solver says the condition is defined there" $
      withStubSolvers [("z3", atPoint "true")] \_ env -> do
        Output code sout _ <- prove env [proveFixture "premises-raises.l4"]
        code `shouldBe` ExitFailure 4
        verdictOf 7 sout `shouldBe` "DEFECT"
        saidOf 7 sout `shouldSatisfy` ("the solver says its condition is TRUE at x = 1 DIVIDED BY 15, but the evaluator says it raises: " `isInfixOf`)
    it "is left as it is where the solver says the condition is not defined there" $
      withStubSolvers [("z3", atPoint "false")] \_ env -> do
        Output code sout _ <- prove env [proveFixture "premises-raises.l4"]
        code `shouldBe` ExitSuccess
        verdictOf 7 sout `shouldBe` "proved"

  -- A stand-in that answers unsat to everything is a wrong solver. Where the
  -- program is about to say that a claim holds with no exception, a sample
  -- point at which the rules REFUSE contradicts it.
  describe "a proof with no exception, checked where the rules REFUSE" do
    it "is a DEFECT where the solver says unsat to everything, in each position" $
      withStubSolvers [("z3", unsatReply)] \_ env -> do
        Output code sout _ <- prove env [proveFixture "refuse-positions.l4"]
        code `shouldBe` ExitFailure 4
        forM_ [ (89, "negative in an if"), (93, "negative in a branch"), (97, "negative in a consider")
              , (101, "negative in a where"), (105, "negative in a let"), (109, "negative in an operand")
              , (113, "negative in an argument"), (117, "never answers") ] \(n, sentence) -> do
          verdictOf n sout `shouldBe` "DEFECT"
          forM_ ["the solver proved it, but at ", "the evaluator says it refuses: ", sentence] \said ->
            saidOf n sout `shouldSatisfy` (said `isInfixOf`)
        -- the evaluator never reaches a REFUSE in these, so they stay proved
        forM_ [120, 121, 122, 123, 124] \n -> verdictOf n sout `shouldBe` "proved"

    it "is a DEFECT where the REFUSE is in an imported file, and a solver's point there is not one" do
      withStubSolvers [("z3", unsatReply)] \_ env -> do
        Output code sout _ <- prove env [proveFixture "refuse-imported/main.l4"]
        code `shouldBe` ExitFailure 4
        verdictOf 10 sout `shouldBe` "DEFECT"
        forM_ ["the solver proved it, but at ", "the evaluator says it refuses: ", "no such date"] \said ->
          saidOf 10 sout `shouldSatisfy` (said `isInfixOf`)
      -- a point at which the solver says FALSE and the rules REFUSE settles nothing
      withStubSolvers [("z3", Says "sat\n((|l4_n| (- 1.0)) (|l4.defined| true) (|l4.goal| false))" 0)] \_ env -> do
        Output _ sout _ <- prove env [proveFixture "refuse-imported/main.l4"]
        verdictOf 10 sout `shouldBe` "unknown"

  describe "--emit-smt and the question whether a condition can ever be TRUE" do
    it "writes it beside the claim's script, and none for a claim that has no condition" $
      withSystemTempDirectory "l4-prove-conditions" \dir -> do
        Output code _ _ <- proveAsIs [proveFixture "vacuous.l4", "--emit-smt", dir]
        code `shouldBe` ExitSuccess
        written <- sort . filter ("-premises.smt2" `isSuffixOf`) <$> listDirectory dir
        written `shouldBe` ["vacuous-" <> show n <> "-1-premises.smt2" | n <- [14, 17, 20, 23, 29 :: Int]]
        doesFileExist (dir </> "vacuous-26-1.smt2") `shouldReturn` True
        script <- readFile (dir </> "vacuous-14-1-premises.smt2")
        script `shouldSatisfy` ("; l4 prove: whether the condition of #ASSERT IF `premises` age THEN" `isPrefixOf`)
        takeWhile (/= '\n') script `shouldSatisfy` ("at vacuous.l4:14:1-89, can ever be TRUE" `isInfixOf`)
        script `shouldSatisfy` ("(assert (not |l4.goal|))\n(check-sat)\n(get-value (|l4_age| |l4.defined| |l4.goal|))" `isInfixOf`)

    it "is the script a run asks, byte for byte" $
      withStubSolvers [("z3", ByPosition [] unsatReply)] \stubs env -> do
        _ <- prove env [proveFixture "vacuous.l4"]
        asked <- readUtf8 (stubs </> "z3.all")
        withSystemTempDirectory "l4-prove-conditions" \dir -> do
          Output code _ _ <- prove env [proveFixture "vacuous.l4", "--emit-smt", dir]
          code `shouldBe` ExitSuccess
          forM_ [14, 17, 20, 23, 29 :: Int] \n -> do
            written <- readUtf8 (dir </> ("vacuous-" <> show n <> "-1-premises.smt2"))
            unixNewlines asked `shouldSatisfy` (unixNewlines written `isInfixOf`)

    it "states the facts about day numbers in it, as in the claim's script" $
      withSystemTempDirectory "l4-prove-conditions" \dir -> do
        Output code _ _ <- proveAsIs [proveFixture "dates-day-arithmetic.l4", "--emit-smt", dir]
        code `shouldBe` ExitSuccess
        scripts <- mapM (\suffix -> readFile (dir </> ("dates-day-arithmetic-125-1" <> suffix <> ".smt2"))) ["", "-premises"]
        forM_ scripts \script ->
          script `shouldSatisfy` ("(assert (and (|l4.calendar.valid| |l4.day.1| |l4.month.1| |l4.year.1|)" `isInfixOf`)

    it "is answered unsat by z3 where nothing meets the condition, and sat where something does" $ withZ3 $
      withSystemTempDirectory "l4-prove-conditions" \dir -> do
        Output _ _ _ <- proveAsIs [proveFixture "vacuous.l4", "--emit-smt", dir]
        answers <- mapM (\n -> readProcessWithExitCode "z3" ["-smt2", dir </> ("vacuous-" <> show n <> "-1-premises.smt2")] "") [14, 20 :: Int]
        [ takeWhile (/= '\n') out | (_, out, _) <- answers ] `shouldBe` ["unsat", "sat"]

  describe "a counterexample with two inputs of one name" do
    it "keeps both, each by its line, in the text and the JSON" $ withZ3 do
      Output code sout _ <- proveAsIs [proveFixture "json-same-name.l4"]
      code `shouldBe` ExitFailure 2
      saidOf 14 sout `shouldSatisfy` ("counterexample: age (line 5) = 6, age (line 11) = -3" `isInfixOf`)
      Output _ json _ <- proveAsIs [proveFixture "json-same-name.l4", "--json"]
      forM_ ["\"age (line 5)\":\"6\"", "\"age (line 11)\":\"-3\""] \entry ->
        json `shouldSatisfy` (entry `isInfixOf`)

    it "names the file too where both are declared on a line of one number" $ withZ3 $
      withSystemTempDirectory "l4-prove-names" \dir -> do
        writeProgram (dir </> "limits.l4")
          ["§ `Library`", "", "ASSUME age IS A NUMBER", "", "GIVETH A BOOLEAN", "`old enough` MEANS age GREATER THAN 5"]
        writeProgram (dir </> "main.l4")
          ["IMPORT limits", "§ `Main`", "    GIVEN age IS A NUMBER", "", "#ASSERT `old enough` IMPLIES Main.age GREATER THAN 0"]
        Output code sout _ <- proveAsIs [dir </> "main.l4"]
        code `shouldBe` ExitFailure 2
        forM_ ["age (line 3 of limits.l4) = ", "age (line 3 of main.l4) = "] \named ->
          saidOf 5 sout `shouldSatisfy` (named `isInfixOf`)

  -- A limit that a trial of values went past used to stop the run, and what
  -- else was checking was refused from then on: "proved" or "unknown" as the
  -- race went, and the run ended with "I stopped the run" and status 1.
  describe "a trial of values past --max-eval-memory-mb or --eval-timeout" $ do
    let onlyAt54 = [("z3", ByPosition [("trial-limit.l4:54:", unknownReply)] unsatReply)]

    it "ends that trial alone, and gives the same answer every time" $
      withStubSolvers onlyAt54 \_ env -> do
        let once = prove env [proveFixture "trial-limit.l4", "--max-eval-memory-mb", "1000"]
        first@(Output code sout serr) <- once
        code `shouldBe` ExitFailure 3
        map (`verdictOf` sout) [54, 59] `shouldBe` ["unknown", "proved"]
        serr `shouldNotSatisfy` ("I stopped the run" `isInfixOf`)
        more <- replicateM 19 once
        nub (first : more) `shouldBe` [first]

    it "ends that trial alone under --eval-timeout too" $
      withStubSolvers onlyAt54 \_ env -> do
        Output code sout serr <- prove env [proveFixture "trial-limit.l4", "--eval-timeout", "1"]
        code `shouldBe` ExitFailure 3
        map (`verdictOf` sout) [54, 59] `shouldBe` ["unknown", "proved"]
        serr `shouldNotSatisfy` ("I stopped the run" `isInfixOf`)

    it "does not call a proof proved that it could not finish checking" $
      withStubSolvers [("z3", unsatReply)] \_ env -> do
        Output code sout _ <- prove env [proveFixture "trial-limit-some.l4", "--max-eval-memory-mb", "100"]
        code `shouldBe` ExitFailure 3
        verdictOf 10 sout `shouldBe` "unknown"
        forM_ [ "could not finish checking the proof"
              , "allocated more than the 100 MB that --max-eval-memory-mb allows" ] \said ->
          saidOf 10 sout `shouldSatisfy` (said `isInfixOf`)
