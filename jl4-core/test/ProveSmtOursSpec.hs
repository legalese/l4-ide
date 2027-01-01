{-# LANGUAGE LambdaCase #-}
{-# LANGUAGE OverloadedRecordDot #-}
{-# LANGUAGE OverloadedStrings #-}
-- | The SMT-LIB2 text @l4 prove@ emits: names escape injectively, and a script
-- that declares a symbol twice is caught before any solver sees it (audit of
-- legalese/l4-ide#784, finding 1: @a|b@ and @a_b@ became one parameter symbol,
-- z3 accepted the duplicate binder, and a FALSE assertion was "proved").
module ProveSmtOursSpec (spec) where

import Control.Monad (forM_, unless)
import Data.Foldable (toList)
import Data.List (nub)
import qualified Data.Text as Text
import Test.Hspec

import qualified Data.Map.Strict as Map
import qualified Data.Set as Set

import L4.API.VirtualFS (checkWithImports, vfsFromList)
import L4.Import.Resolution (ResolvedImport (..), TypeCheckWithDepsResult (..))
import L4.Prove.LowerOurs
  ( AtomSpace (..), FreeVar (..), Obligation (..), ProveEnv, Sort (..), libraryDateBuiltins, AtomDates (..), lowerAtoms, libraryDateDefinitions, libraryDatesBuiltinsUsed
  , libraryDatesOf, mkProveEnv, noParts, normalisedDefinition, normalisedText, proofSampleValues, proveDecides, sampleValues )
import L4.Prove.Sample (numberOrder)
import L4.Prove.Smt
import L4.Annotation (emptyAnno)
import L4.Desugar (carameliseExprByUnique)
import L4.Syntax (AppForm (..), Decide (..), Expr (..), GivenSig (..), Lit (..), Module, Name (..), OptionallyTypedName (..), RawName (..), Resolved (..), Type' (..), TypeSig (..), Unique (..), foldTopLevelDecides, getOriginal, getUnique, rawName)
import L4.TypeCheck.Types (CheckResult (..))
import qualified L4.TypeCheck.Environment as TC

-- | How the conditions given to 'lowerAtoms' are taken: as the checker wrote them (the rungs of @l4 coverage@), or as the ladder
-- diagram reads them back, an operator as the built-in's node only where the call is of the built-in ('carameliseExprByUnique'; the
-- leaves of @l4 coverage@).
data Form = AsWritten | ReadBack
  deriving stock (Eq, Show)

readForm :: Form -> [Expr Resolved] -> [Expr Resolved]
readForm AsWritten = id
readForm ReadBack = map carameliseExprByUnique

spec :: Spec
spec = describe "L4.Prove.Smt" $ do
  it "escapes the names a lossy sanitiser merged into distinct symbol bodies" $ do
    let names = ["a|b", "a_b", "a\\b", "a__b", "a_pb", "x#2", "x", "pi", "a b"]
        escaped = map escapeName names
    length (nub escaped) `shouldBe` length names
    escapeName "pi" `shouldBe` "pi"
    userSymbol "l4_" "a|b" `shouldBe` "|l4_a_pb|"
    -- nothing a quoted symbol cannot hold survives
    escaped `shouldSatisfy` all (Text.all (`notElem` ['|', '\\']))

  -- A constructor's name is spelled for a simple symbol (so that its tester
  -- can name it bare), and two names must never meet in one spelling: that
  -- would make two constructors one symbol, a script 'duplicateDeclarations'
  -- refuses. These are examples chosen to collide, not a property test.
  it "spells a constructor's name in simple-symbol characters, injectively" $ do
    let names = ["a b", "a_u20_b", "a_b", "a__b", "red", "red_2", "red 2", "caf\233", "x#2", "a|b", "_u", "u_"]
        spelled = map simpleName names
    length (nub spelled) `shouldBe` length names
    simpleName "pale blue" `shouldBe` "pale_u20_blue"
    simpleName "a_b" `shouldBe` "a__b"
    simpleName "caf\233" `shouldBe` "caf_ue9_"
    simpleName "red-light.2" `shouldBe` "red-light.2"
    -- every spelling is simple, so every constructor symbol is written bare
    map (\n -> bareIfSimple ("|l4C_" <> simpleName n <> "|")) names
      `shouldBe` map (\n -> "l4C_" <> simpleName n) names
    -- the numbering suffix of a second constructor of one name meets no name
    (simpleName "red" <> "_2") `shouldSatisfy` (`notElem` spelled)

  -- cvc5 1.1.2 refuses a quoted symbol as the index of `_ is` (measured
  -- 2026-12-03); SMT-LIB makes `|c|` and `c` one symbol when `c` is simple.
  it "writes a constructor's tester bare where the symbol is simple, and quoted where it is not" $ do
    renderSExpr (constructorTester "|l4C_red|" (Atom "|l4_x|")) `shouldBe` "((_ is l4C_red) |l4_x|)"
    bareIfSimple "|l4C_a__b|" `shouldBe` "l4C_a__b"
    -- not simple symbols: a space, a shadowed name's suffix, a letter outside ASCII
    bareIfSimple "|l4C_light red|" `shouldBe` "|l4C_light red|"
    bareIfSimple "|l4C_red#2|" `shouldBe` "|l4C_red#2|"
    bareIfSimple "|l4C_caf\233|" `shouldBe` "|l4C_caf\233|"
    -- only a symbol with one of the lowering's `l4` prefixes: `as` is a reserved word
    bareIfSimple "|as|" `shouldBe` "|as|"

  it "names a symbol a script declares twice, at top level or in one binder list" $ do
    let fun ps = SList [Atom "define-fun", Atom "|l4_f|", SList [ SList [Atom p, Atom "Real"] | p <- ps ], Atom "Real", Atom "0.0"]
        const' n = SList [Atom "declare-const", Atom n, Atom "Real"]
    duplicateDeclarations [const' "|l4_x|", fun ["|l4p_a|", "|l4p_b|"]] `shouldBe` []
    duplicateDeclarations [fun ["|l4p_a_b|", "|l4p_a_b|"]] `shouldBe` ["|l4p_a_b|"]
    duplicateDeclarations [const' "|l4_x|", const' "|l4_x|"] `shouldBe` ["|l4_x|"]

  -- Audit of #784: the unsat-side spot check sampled 0 and +-1 only, all
  -- whole, so an encoding defect behind an ISINTEGER guard passed it.
  it "samples zero and a half, then the numbers a rule writes, then the other fractions and the whole numbers beside them, and keeps the Catala candidates whole" $ do
    let ob = Obligation [] noParts [] Map.empty Nothing [0, 10] Set.empty []
        nums xs = [ r | Lit _ (NumericLit _ r) <- xs ]
        proofNums = nums (proofSampleValues ob SReal)
    proofNums `shouldSatisfy` (\ns -> all (`elem` ns) [1 / 2, -1 / 2, 21 / 2, 19 / 2, 5, 0, 10, 9, 11, -1, 1])
    -- zero and a half first, so a capped product keeps them, then the numbers written
    take 9 proofNums `shouldBe` [0, 1 / 2, 10, -1 / 2, 1 / 3, -1 / 3, 1 / 7, -1 / 7, -1]
    drop 9 proofNums `shouldBe` [1, 9, 11, 21 / 2, 19 / 2, 5]
    -- the order is 'numberOrder' of the numbers written, whatever their count
    -- (its guarantees are tested in ProveSampleSpec)
    let many = Obligation [] noParts [] Map.empty Nothing (map fromInteger [1000, 2000 .. 70000]) Set.empty []
    nums (proofSampleValues many SReal) `shouldBe` numberOrder (map fromInteger [1000, 2000 .. 70000])
    take 5 (nums (proofSampleValues many SReal)) `shouldBe` [0, 1 / 2, 1000, 70000, 35000]
    nums (sampleValues ob SReal) `shouldBe` [0, -1, 1, 10, 9, 11]

  -- smucclaw/l4-ide#1098: cvc5's model values are read by the reader z3's are.
  -- A negative fraction may come as `(/ (- 1) 3)` or as `(- (/ 1 3))`, and a
  -- whole number with or without a decimal point; each must read as the same
  -- rational.
  it "reads a Real model value in each spelling a solver may print" $ do
    let readOne t = case parseSExprs t of
          Right [e] -> readRational e
          _ -> Nothing
    readOne "(/ 4 3)" `shouldBe` Just (4 / 3)
    readOne "(/ 4.0 3.0)" `shouldBe` Just (4 / 3)
    readOne "(/ (- 1) 3)" `shouldBe` Just (-1 / 3)
    readOne "(- (/ 1 3))" `shouldBe` Just (-1 / 3)
    readOne "(- (/ 1.0 3.0))" `shouldBe` Just (-1 / 3)
    readOne "(- 5.0)" `shouldBe` Just (-5)
    readOne "(- 5)" `shouldBe` Just (-5)
    readOne "7" `shouldBe` Just 7
    readOne "7.0" `shouldBe` Just 7
    readOne "0.25" `shouldBe` Just (1 / 4)
    -- an algebraic number is not a rational, and is not guessed at
    readOne "(root-obj (+ (^ x 2) (- 2)) 2)" `shouldBe` Nothing

  -- A solver's output after `unsat` is an error for the script's get-value,
  -- which the reader need not understand: the answer is the first expression.
  it "reads the expressions before the first one it cannot parse, and says why it stopped" $ do
    parseSExprsPrefix "unsat\n(error \"cannot get a value\")\n"
      `shouldBe` ([Atom "unsat", SList [Atom "error", Atom "\"cannot get a value\""]], Nothing)
    case parseSExprsPrefix "unsat\n(error \"cut off" of
      ([Atom "unsat"], Just _) -> pure ()
      other -> expectationFailure ("expected [unsat] and a reason, got " <> show other)
    case parseSExprsPrefix ")" of
      ([], Just _) -> pure ()
      other -> expectationFailure ("expected nothing and a reason, got " <> show other)
    -- parseSExprs reads the whole output, so it fails where the prefix stops
    parseSExprs "unsat\n(error \"cut off" `shouldSatisfy` either (const True) (const False)
    parseSExprs "sat\n((l4_x (/ (- 1) 3)) (|l4.goal| false))"
      `shouldBe` Right [ Atom "sat"
                       , SList [ SList [Atom "l4_x", SList [Atom "/", SList [Atom "-", Atom "1"], Atom "3"]]
                               , SList [Atom "|l4.goal|", Atom "false"] ] ]

  -- `l4 coverage` and the Catala witness gate lower through `lowerAtoms`, and `l4 coverage` builds a
  -- `ProveEnv` for every decision: the first look at its types folds every node of every module, and
  -- cost a file of ten decisions with an input of a type that takes parameters about 8 times as long as before
  -- such a type was read (measured 2026-12-19: 1.1 s of CPU time, and 9.1 s with the look first). The type is refused
  -- before the environment is looked at, so that a lowering for which it is not even built costs what it did.
  -- The environment here is one that fails if it is looked at.
  it "refuses a type that takes parameters in the fenced lowering without looking at the environment" $ do
    let uri = (getUnique TC.numberRef).moduleUri
        named t = MkName emptyAnno (NormalName t)
        pair = Def (MkUnique 'c' 1 uri) (named "Pair")
        input = Def (MkUnique 'c' 2 uri) (named "p")
        ty = TyApp emptyAnno pair [TyApp emptyAnno TC.numberRef [], TyApp emptyAnno TC.booleanRef []]
        maybeTy = TyApp emptyAnno TC.maybeRef [TyApp emptyAnno TC.numberRef []]
        env = error "the environment was looked at" :: ProveEnv
        refusal params = case lowerAtoms env AtomsRefuseDates params [] of
          Left why -> why
          Right _ -> "lowered"
    refusal [([input], ty)] `shouldBe` "out of fragment: the parametric type `Pair`"
    refusal [([input], maybeTy)] `shouldBe` "out of fragment: the parametric type `MAYBE`"

  -- `l4 coverage` reads a DATE and a day number, and the Catala witness gate neither (decided by Claude 2026-12-19
  -- and 2026-12-20, pending Meng's review: a flag, `AtomDates`, that `lowerAtoms` is asked). What a script says where
  -- dates are read is what `l4 prove`'s says of one, and where a day number is reached it declares what one is and
  -- states the facts recorded at each use, as `l4 prove`'s does; a script that reaches no day number has none of the
  -- symbols of one.
  describe "lowerAtoms" $ do
    -- the decision of this name in the program, its conditions (a conjunction, split) and the script for a
    -- combination of their truth values
    let decisionOf src name = do
          (env, m) <- checkedEnv src
          case [ d | d@(MkDecide _ _ (MkAppForm _ r _ _) _) <- foldTopLevelDecides (: []) m, rawName (getOriginal r) == NormalName name ] of
            [MkDecide _ (MkTypeSig _ (MkGivenSig _ givens) _) _ body] ->
              pure (env, [ ([n], ty) | MkOptionallyTypedName _ n (Just ty) _ <- givens ], conjuncts body)
            ds -> expectationFailure ("expected one decision named " <> show name <> ", found " <> show (length ds)) >> fail "no decision"
        conjuncts = \case
          And _ a b -> conjuncts a <> conjuncts b
          Where _ b _ -> conjuncts b
          LetIn _ _ b -> conjuncts b
          e -> [e]
        atoms dates src name = do
          (env, params, cs) <- decisionOf src name
          pure (lowerAtoms env dates params cs, length cs)
        script dates src name = do
          (r, n) <- atoms dates src name
          pure (fmap (\sp -> (sp, sp.asScript (replicate n True))) r)
        scriptOf dates src name = script dates src name >>= \case
          Right (_, t) -> pure t
          Left why -> expectationFailure ("refused: " <> Text.unpack why) >> fail "refused"
        dayNumberSymbols = ["l4.serialI", "l4.serial|", "l4.civil", "l4.dfcI", "l4.sdef", "l4.cdef", "l4.olemma", "l4.dmy"]
        dated = Text.unlines
          [ "IMPORT daydate"
          , ""
          , "GIVEN d IS A DATE"
          , "GIVETH A BOOLEAN"
          , "`dated` d MEANS"
          , "  DATE_YEAR d MODULO 4 EQUALS 0"
          , "  AND FLOOR (DATE_YEAR d DIVIDED BY 100) EQUALS 19"
          , "  AND d AT LEAST DATE_FROM_DMY 1 1 2013"
          , "  AND DATE_MONTH d EQUALS 2" ]

    it "asserts that every date the solver chooses is a real one, and writes a FLOOR and a MODULO by a literal in the Ints" $ do
      t <- scriptOf AtomsReadDates dated "dated"
      t `shouldSatisfy` Text.isInfixOf "(assert (|l4.wfdate| |l4_d|))"
      -- MODULO and FLOOR of a quotient by a literal, in the Ints (the second pass: the first atom is lowered before a date is reached)
      t `shouldSatisfy` Text.isInfixOf "(mod (to_int"
      t `shouldSatisfy` Text.isInfixOf "(div (to_int"
      t `shouldNotSatisfy` Text.isInfixOf "(to_real (to_int (/ "
      t `shouldNotSatisfy` Text.isInfixOf "(to_real (to_int (/ (|l4.year|"

    it "writes a FLOOR and a MODULO that come before the first date in the Ints too: the lowering is made twice" $ do
      -- no input is a date, so whether the script reaches one is known only when the first atom has been lowered
      let late = Text.unlines
            [ "GIVEN n IS A NUMBER"
            , "GIVETH A BOOLEAN"
            , "`late` n MEANS"
            , "  FLOOR (n DIVIDED BY 100) EQUALS 19"
            , "  AND n MODULO 4 EQUALS 0"
            , "  AND DATE_YEAR (DATE_FROM_DMY 1 1 n) EQUALS 2000" ]
      t <- scriptOf AtomsReadDates late "late"
      t `shouldSatisfy` Text.isInfixOf "(div (to_int |l4_n|) 100)"
      t `shouldSatisfy` Text.isInfixOf "(mod (to_int |l4_n|) 4)"
      t `shouldNotSatisfy` Text.isInfixOf "(to_real (to_int (/ "

    it "writes no symbol of a day number, and the dates a rule writes are what the sampler draws from" $ do
      Right (sp, t) <- script AtomsReadDates dated "dated"
      forM_ dayNumberSymbols \symbol -> t `shouldNotSatisfy` Text.isInfixOf symbol
      sp.asSpace.obDates `shouldBe` [(1, 1, 2013)]
      -- the order of two dates is the order of their fields, with no day number
      t `shouldSatisfy` Text.isInfixOf "|l4.datele|"

    -- The script of `l4 prove` states, at each place a day number is read or made, the fact that the real calendar satisfies there
    -- ('recordFact'), and the goal's facts are asserted once ('dayFacts'). The script of `l4 coverage` does the same where it reads a day
    -- number, and declares what one is: two decisions, one that reads a day number of a date and a date of a day number, and one that
    -- compares two dates and then reads a day number (decided by Claude 2026-12-20, pending Meng's review).
    let dayDecision = Text.unlines
          [ "IMPORT daydate"
          , ""
          , "GIVEN d IS A DATE"
          , "      e IS A DATE"
          , "      n IS A NUMBER"
          , "GIVETH A BOOLEAN"
          , "`serial first` d e n MEANS"
          , "  DATE_SERIAL d AT LEAST 5"
          , "  AND DATE_YEAR (DATE_FROM_SERIAL n) EQUALS 2000"
          , "  AND d AT LEAST e" ]
        orderFirst = Text.unlines
          [ "IMPORT daydate"
          , ""
          , "GIVEN d IS A DATE"
          , "      e IS A DATE"
          , "GIVETH A BOOLEAN"
          , "`order first` d e MEANS"
          , "  d AT LEAST e"
          , "  AND DATE_SERIAL d AT LEAST 5" ]
        assertedFacts t = [ l | l <- Text.lines t, "(assert (and " `Text.isPrefixOf` l, "(|l4.sdef| " `Text.isInfixOf` l || "(|l4.cdef| " `Text.isInfixOf` l ]

    it "declares what a day number is and states the facts recorded at each use, where a day number is reached" $ do
      t <- scriptOf AtomsReadDates dayDecision "serial first"
      -- the declarations of what a day number of a date is, and the date of a day number
      forM_ ["(declare-fun |l4.serialI| (|l4.Date|) Int)", "(declare-fun |l4.civil| (Int) |l4.Date|)", "(define-fun |l4.sdef| ", "(define-fun |l4.cdef| ", "(define-fun |l4.olemma| "] \decl ->
        t `shouldSatisfy` Text.isInfixOf decl
      -- the goal's facts, in one assertion: the day number of `d`, the date of the day number `n`, and the order of `d` and `e` (the companion of the call)
      case assertedFacts t of
        [l] -> do
          l `shouldSatisfy` Text.isInfixOf "(|l4.sdef| |l4_d|)"
          l `shouldSatisfy` Text.isInfixOf "(|l4.cdef| (to_int |l4_n|))"
        ls -> expectationFailure ("expected one assertion of the facts, found " <> show (length ls))
      -- the facts are asserted after the well-formedness of the dates and before the atoms
      let lineOf needle = length (takeWhile (not . Text.isInfixOf needle) (Text.lines t))
      lineOf "(assert (|l4.wfdate| |l4_d|))" `shouldSatisfy` (< lineOf "(|l4.sdef| |l4_d|)")
      lineOf "(|l4.sdef| |l4_d|)" `shouldSatisfy` (< lineOf "(assert (|l4def_____GEQ____|")

    it "states the order of two dates that comes before the first day number, because the lowering is made a second time knowing one is reached" $ do
      -- `d AT LEAST e` is lowered before the first atom that reads a day number, so the first pass cannot know one is reached
      t <- scriptOf AtomsReadDates orderFirst "order first"
      t `shouldSatisfy` Text.isInfixOf "(define-fun |l4fact_____GEQ____| ((|l4p_a| |l4.Date|) (|l4p_b| |l4.Date|)) Bool (|l4.olemma| |l4p_a| |l4p_b|))"
      case assertedFacts t of
        [l] -> do
          l `shouldSatisfy` Text.isInfixOf "(|l4fact_____GEQ____| |l4_d| |l4_e|)"
          l `shouldSatisfy` Text.isInfixOf "(|l4.sdef| |l4_d|)"
        ls -> expectationFailure ("expected one assertion of the facts, found " <> show (length ls))

    -- The order of two dates that the ladder's leaf gives as the built-in's node `Geq d e` (a node the checker does not give two dates, which
    -- it resolves to the library's overload, a call: the test makes the node of the call) states the order of the two dates as well, in a
    -- script that reaches a day number later (decided by Claude 2026-12-20, pending Meng's review; `compareOp`'s branch for two dates).
    it "states the order of two dates at a node of the built-in's order, where a day number is reached after it" $ do
      (env, params, cs) <- decisionOf orderFirst "order first"
      let atomsOf = \case
            And _ a b -> atomsOf a <> atomsOf b
            e -> [e]
          toNode = \case
            App _ r [a, b] | "__GEQ__" `Text.isInfixOf` Text.pack (show (rawName (getOriginal r))) -> Geq emptyAnno a b
            e -> e
          leaves = map toNode (concatMap (atomsOf . carameliseExprByUnique) cs)
      length leaves `shouldBe` 2
      case lowerAtoms env AtomsReadDates params leaves of
        Left why -> expectationFailure ("refused: " <> Text.unpack why)
        Right sp -> do
          let t = sp.asScript [True, True]
          t `shouldSatisfy` Text.isInfixOf "(|l4.olemma| |l4_d| |l4_e|)"
          -- no call of the library's order is in the script: the node is lowered as the comparison of the two dates
          t `shouldNotSatisfy` Text.isInfixOf "|l4fact_____GEQ____|"

    -- `l4 coverage` asks the solver a second time, with each number input held in a window, where its first witness for a
    -- combination takes more steps than the bound (decided by Claude 2026-12-30, pending Meng's review). The window is one
    -- assertion for an input, written just before the check, and a script with none is the script that was asked for before.
    it "writes a window on a number input as one assertion before the check, and none where none is asked for" $ do
      let numbers = Text.unlines
            [ "GIVEN x IS A NUMBER", "      y IS A NUMBER", "GIVETH A BOOLEAN", "`two numbers` x y MEANS x AT LEAST 5 AND y AT MOST 2" ]
      (r, n) <- atoms AtomsReadDates numbers "two numbers"
      case r of
        Left why -> expectationFailure ("refused: " <> Text.unpack why)
        Right sp -> do
          let bs = replicate n True
              symbolOf nm = case [ fv.fvSymbol | fv <- sp.asSpace.obFree, fv.fvName == nm ] of
                sym : _ -> sym
                [] -> nm
              window sym w = "(assert (and (<= (- " <> w <> ") " <> sym <> ") (<= " <> sym <> " " <> w <> ")))"
              withWindows = sp.asWithin True [(symbolOf "x", 16), (symbolOf "y", 5 / 2)] bs
          sp.asWithin True [] bs `shouldBe` sp.asScript bs
          sp.asWithin False [] bs `shouldBe` sp.asUnguarded bs
          -- the lines of the script that was asked for, with the two windows in front of the check and nowhere else
          let (upToCheck, fromCheck) = break (== "(check-sat)") (Text.lines (sp.asScript bs))
          Text.lines withWindows `shouldBe`
            (upToCheck <> [window (symbolOf "x") "16.0", window (symbolOf "y") "(/ 5.0 2.0)"] <> fromCheck)

    -- A number in a field of a record input is held too, each on its own; an input that holds none is not listed
    it "holds each number in the fields of a record input in a window of its own, and lists only the numbers" $ do
      let claim = Text.unlines
            [ "DECLARE Claim HAS", "  month IS A NUMBER", "  amount IS A NUMBER", ""
            , "GIVEN c IS A Claim", "      b IS A BOOLEAN", "GIVETH A BOOLEAN"
            , "`big claim` c b MEANS (c's amount) AT LEAST 5 AND b" ]
      (r, n) <- atoms AtomsReadDates claim "big claim"
      case r of
        Left why -> expectationFailure ("refused: " <> Text.unpack why)
        Right sp -> do
          let windowLines = filter ("(assert (and (<= (- 16.0) " `Text.isPrefixOf`) . Text.lines
              asked windows = windowLines (sp.asWithin True [ (k, 16) | k <- windows ] (replicate n True))
          length sp.asNumbers `shouldBe` 2
          -- both are listed, and one window is one line, whichever is asked for
          length (asked sp.asNumbers) `shouldBe` 2
          [ length (asked [k]) | k <- sp.asNumbers ] `shouldBe` [1, 1]
          asked ["|l4_b|"] `shouldBe` []

    it "states no fact and declares no day number where dates are read and no day number is reached" $ do
      let order = Text.unlines
            [ "IMPORT daydate", "", "GIVEN d IS A DATE", "      e IS A DATE", "GIVETH A BOOLEAN"
            , "`order only` d e MEANS d AT LEAST e AND DATE_MONTH e EQUALS 2" ]
      t <- scriptOf AtomsReadDates order "order only"
      assertedFacts t `shouldBe` []
      forM_ dayNumberSymbols \symbol -> t `shouldNotSatisfy` Text.isInfixOf symbol

    it "refuses a DATE and the built-ins of dates with the words it had, where dates are refused" $ do
      let refusal dates src name = atoms dates src name >>= \(r, _) -> pure (either id (const "lowered") r)
      refusal AtomsRefuseDates dated "dated" >>= (`shouldBe` "out of fragment: DATE")
      -- a date read only through DATE_FROM_DMY, with no input that is one
      let built = "GIVEN n IS A NUMBER\nGIVETH A BOOLEAN\n`built` n MEANS DATE_YEAR (DATE_FROM_DMY 1 1 n) EQUALS 2000\n"
      refusal AtomsRefuseDates built "built" >>= (`shouldBe` "out of fragment: a call to `DATE_YEAR`")
      -- and the same decision is read where dates are
      refusal AtomsReadDates built "built" >>= (`shouldBe` "lowered")

    it "reads a day number where dates are read, and refuses it by name where they are refused" $ do
      let serial = "GIVEN n IS A NUMBER\nGIVETH A BOOLEAN\n`serial` n MEANS DATE_SERIAL (DATE_FROM_DMY 1 1 2000) AT LEAST n\n"
          fromSerial = "IMPORT daydate\n\nGIVEN n IS A NUMBER\nGIVETH A BOOLEAN\n`from serial` n MEANS DATE_FROM_SERIAL n EQUALS DATE_FROM_SERIAL n\n"
          library = "IMPORT daydate\n\nGIVEN n IS A NUMBER\nGIVETH A BOOLEAN\n`library date` n MEANS DATE_MONTH (Date 1 n 2020) EQUALS 2\n"
          refusal dates src name = atoms dates src name >>= \(r, _) -> pure (either id (const "lowered") r)
      refusal AtomsReadDates serial "serial" >>= (`shouldBe` "lowered")
      refusal AtomsReadDates fromSerial "from serial" >>= (`shouldBe` "lowered")
      refusal AtomsReadDates library "library date" >>= (`shouldBe` "lowered")
      refusal AtomsRefuseDates serial "serial" >>= (`shouldBe` "out of fragment: a call to `DATE_SERIAL`")
      refusal AtomsRefuseDates fromSerial "from serial" >>= (`shouldBe` "out of fragment: a call to `DATE_FROM_SERIAL`")
      -- the library's Date is read as written where day numbers are refused, and refused where it reaches a date
      refusal AtomsRefuseDates library "library date" >>= (`shouldBe` "out of fragment: a call to `DATE_MONTH`")

    it "writes the same script whichever it is asked, with no date sort and no well-formedness assertion, for a decision that reaches no date" $ do
      let plain = Text.unlines
            [ "GIVEN n IS A NUMBER"
            , "      flag IS A BOOLEAN"
            , "GIVETH A BOOLEAN"
            , "`plain` n flag MEANS"
            , "  n MODULO 4 EQUALS 0"
            , "  AND FLOOR (n DIVIDED BY 100) EQUALS 19"
            , "  AND flag" ]
      readT <- scriptOf AtomsReadDates plain "plain"
      refuseT <- scriptOf AtomsRefuseDates plain "plain"
      readT `shouldBe` refuseT
      -- as it was: Reals throughout, no date sort, nothing about the well-formedness of a date
      readT `shouldNotSatisfy` Text.isInfixOf "l4.Date"
      readT `shouldNotSatisfy` Text.isInfixOf "wfdate"
      readT `shouldSatisfy` Text.isInfixOf "(to_real (to_int (/ "

    -- The ladder diagram reads an operator's call back as the built-in's node only where the call is of the built-in the checker resolved
    -- ('carameliseExprByUnique'), and `l4 coverage` takes its cover points from it. So the leaf `d AT LEAST e` of two dates, where the file
    -- defines an order of its own (it compares the years alone, for each of the four operators), is the call of that definition, lowered by
    -- its body as a rung is, and not the calendar's order (decided by Claude 2026-12-20, pending Meng's review).
    it "lowers the order of two dates by the file's own order and not as the calendar's, for each of four operators" $ do
      let ownOrder name keyword = Text.unlines
            [ "GIVEN a IS A DATE", "      b IS A DATE", "GIVETH A BOOLEAN"
            , "`" <> name <> "` MEANS DATE_YEAR a " <> keyword <> " DATE_YEAR b"
            , ""
            , "GIVEN d IS A DATE", "      e IS A DATE", "GIVETH A BOOLEAN"
            , "`ordered` d e MEANS d " <> keyword <> " e AND DATE_MONTH d EQUALS 1" ]
          libraryOrder keyword = "IMPORT daydate\n\nGIVEN d IS A DATE\n      e IS A DATE\nGIVETH A BOOLEAN\n`ordered` d e MEANS d " <> keyword <> " e AND DATE_MONTH d EQUALS 1\n"
          scriptOfForm form dates src = do
            (env, params, cs) <- decisionOf src "ordered"
            pure (fmap (\sp -> sp.asScript (replicate (length cs) True)) (lowerAtoms env dates params (readForm form cs)))
      forM_ [ ("__GEQ__", "AT LEAST"), ("__LEQ__", "AT MOST"), ("__LT__", "LESS THAN"), ("__GT__", "GREATER THAN") ] \(name, keyword) -> do
        let src = ownOrder name keyword
        own <- scriptOfForm ReadBack AtomsReadDates src
        library <- scriptOfForm ReadBack AtomsReadDates (libraryOrder keyword)
        (name, either id (const "lowered") own) `shouldBe` (name, "lowered")
        (name, either id (const "lowered") library) `shouldBe` (name, "lowered")
        -- the file's order is not the calendar's, in the script
        (name, own == library) `shouldBe` (name, False)
        -- a leaf read back by identity is the call, which is what a rung is
        written <- scriptOfForm AsWritten AtomsReadDates src
        (name, written) `shouldBe` (name, own)
        -- the Catala witness gate refuses dates
        refused <- scriptOfForm ReadBack AtomsRefuseDates src
        (name, either id (const "lowered") refused) `shouldNotBe` (name, "lowered")

    -- Which definitions of the five operators the call `d AT LEAST e` of two dates (and the others) reaches, for the forms a definition may take:
    -- the file's own top-level definition is called and lowered by its body, a definition that is not a top-level rule of two parameters (a local,
    -- a LET-bound function, a top-level rule of no parameters, a polymorphic rule) is refused by the form it is, and a name that another rule binds,
    -- or a library's overload, is not in scope here, so the leaf is the library's order (decided by Claude 2026-12-20, pending Meng's review).
    -- The cases are pinned for each of the five operators.
    it "lowers the call of a definition that is the file's own and refuses the other forms by what they are, for each of five operators" $ do
      let operators = [ ("__GEQ__", "AT LEAST"), ("__LEQ__", "AT MOST"), ("__LT__", "LESS THAN"), ("__GT__", "GREATER THAN"), ("__EQUALS__", "EQUALS") ]
          -- where the operator is EQUALS the second condition is not one, since a local EQUALS over dates is in scope there
          second keyword = if keyword == "EQUALS" then "DATE_MONTH d LESS THAN 7" else "DATE_MONTH d EQUALS 1"
          decision keyword = [ "GIVEN d IS A DATE", "      e IS A DATE", "GIVETH A BOOLEAN"
                             , "`ordered` d e MEANS d " <> keyword <> " e AND " <> second keyword ]
          -- the cases that the checker rejects for EQUALS, as ambiguous with the built-in one: only a local or a parameter reaches the leaf
          notForEquals =
            [ "a top-level rule of two dates", "a top-level rule whose parameters have no declared type", "a top-level rule over a type variable"
            , "a top-level rule over a synonym of a DATE", "a top-level rule of no parameters whose value is a function" ]
          imports names = Text.unlines (map ("IMPORT " <>) names)
          topLevel types name body = Text.unlines (types <> ["`" <> name <> "` MEANS " <> body, ""])
          record = [ "DECLARE Amount", "  HAS cents IS A NUMBER", "", "GIVEN a IS A Amount", "      b IS A Amount", "GIVETH A BOOLEAN" ]
          dateAndNumber = [ "GIVEN a IS A DATE", "      b IS A NUMBER", "GIVETH A BOOLEAN" ]
          numberAndDate = [ "GIVEN a IS A NUMBER", "      b IS A DATE", "GIVETH A BOOLEAN" ]
          untyped = [ "GIVEN a", "      b", "GIVETH A BOOLEAN" ]
          typeVariable = [ "GIVEN t IS A TYPE", "      a IS A t", "      b IS A t", "GIVETH A BOOLEAN" ]
          synonym = [ "DECLARE Deadline IS A DATE", "", "GIVEN a IS A Deadline", "      b IS A Deadline", "GIVETH A BOOLEAN" ]
          -- a synonym that takes no arguments counts by what it names; one that takes arguments counts as possibly a date whatever it stands for
          money = [ "DECLARE Money IS A NUMBER", "", "GIVEN a IS A Money", "      b IS A Money", "GIVETH A BOOLEAN" ]
          wallet = [ "DECLARE Amount", "  HAS cents IS A NUMBER", "", "DECLARE Wallet IS AN Amount", "", "GIVEN a IS A Wallet", "      b IS A Wallet", "GIVETH A BOOLEAN" ]
          identity = [ "DECLARE Id OF x IS A x", "", "GIVEN a IS AN Id NUMBER", "      b IS AN Id NUMBER", "GIVETH A BOOLEAN" ]
          optional = [ "DECLARE Opt OF x IS A MAYBE x", "", "GIVEN a IS AN Opt NUMBER", "      b IS AN Opt NUMBER", "GIVETH A BOOLEAN" ]
          constant = [ "DECLARE Const OF x IS A NUMBER", "", "GIVEN a IS A Const OF DATE", "      b IS A Const OF DATE", "GIVETH A BOOLEAN" ]
          years keyword = "DATE_YEAR a " <> keyword <> " DATE_YEAR b"
          -- (what it is, the program for one operator, whether the leaf is refused)
          cases :: [(String, Text.Text -> Text.Text -> Text.Text, Bool)]
          cases =
            [ ("the library's order of dates", \_ keyword -> imports ["daydate"] <> Text.unlines (decision keyword), False)
            , ("the prelude's, over MAYBE NUMBER", \_ keyword -> imports ["prelude", "daydate"] <> Text.unlines (decision keyword), False)
            , ("time's and datetime's, over TIME and DATETIME", \_ keyword -> imports ["daydate", "time", "datetime"] <> Text.unlines (decision keyword), False)
            , ("an overload over a record", \name keyword -> imports ["daydate"] <> topLevel record name ("a's cents " <> keyword <> " b's cents") <> Text.unlines (decision keyword), False)
            , ("an overload over a DATE and a NUMBER", \name keyword -> imports ["daydate"] <> topLevel dateAndNumber name ("DATE_YEAR a " <> keyword <> " b") <> Text.unlines (decision keyword), False)
            , ("an overload over a NUMBER and a DATE", \name keyword -> imports ["daydate"] <> topLevel numberAndDate name ("a " <> keyword <> " DATE_YEAR b") <> Text.unlines (decision keyword), False)
            , ("an overload over a synonym of a NUMBER that takes no arguments", \name keyword -> imports ["daydate"] <> topLevel money name "TRUE" <> Text.unlines (decision keyword), False)
            , ("an overload over a synonym of a record that takes no arguments", \name keyword -> imports ["daydate"] <> topLevel wallet name "TRUE" <> Text.unlines (decision keyword), False)
            , ("a top-level rule of two dates", \name keyword -> topLevel [ "GIVEN a IS A DATE", "      b IS A DATE", "GIVETH A BOOLEAN" ] name (years keyword) <> Text.unlines (decision keyword), True)
            , ("a top-level rule whose parameters have no declared type", \name keyword -> topLevel untyped name (years keyword) <> Text.unlines (decision keyword), True)
            , ("a top-level rule over a type variable", \name keyword -> topLevel typeVariable name "a EQUALS b" <> Text.unlines (decision keyword), True)
            , ("a top-level rule over a synonym applied to arguments that stands for its argument", \name keyword -> imports ["daydate"] <> topLevel identity name "TRUE" <> Text.unlines (decision keyword), True)
            , ("a top-level rule over a synonym applied to arguments that stands for a MAYBE", \name keyword -> imports ["daydate"] <> topLevel optional name "TRUE" <> Text.unlines (decision keyword), True)
            , ("a top-level rule over a synonym applied to a DATE whose body is a NUMBER", \name keyword -> imports ["daydate"] <> topLevel constant name "TRUE" <> Text.unlines (decision keyword), True)
            , ("a top-level rule over a synonym of a DATE", \name keyword -> topLevel synonym name (years keyword) <> Text.unlines (decision keyword), True)
            , ("a local of a WHERE", \name keyword -> Text.unlines (decision keyword <> [ "  WHERE", "    GIVEN a IS A DATE", "          b IS A DATE", "    GIVETH A BOOLEAN", "    `" <> name <> "` a b MEANS " <> years keyword ]), True)
            , ("a function that a LET binds", \name keyword -> Text.unlines [ "GIVEN d IS A DATE", "      e IS A DATE", "GIVETH A BOOLEAN", "`ordered` d e MEANS", "  LET `" <> name <> "` BE GIVEN a, b YIELD " <> years keyword, "  IN d " <> keyword <> " e AND " <> second keyword ], True)
            , ("a top-level rule of no parameters whose value is a function", \name keyword -> topLevel [ "GIVETH A FUNCTION FROM DATE AND DATE TO BOOLEAN" ] name ("GIVEN a IS A DATE, b IS A DATE YIELD " <> years keyword) <> Text.unlines (decision keyword), True)
            , ("a function that a WHERE binds", \name keyword -> Text.unlines (decision keyword <> [ "  WHERE", "    `" <> name <> "` MEANS GIVEN a, b YIELD " <> years keyword ]), True)
            , ("a parameter of another rule", \name keyword -> imports ["daydate"] <> topLevel [ "GIVEN `" <> name <> "` IS A NUMBER", "GIVETH A NUMBER" ] "plus one" ("`" <> name <> "` PLUS 1") <> Text.unlines (decision keyword), True)
            , ("a name that a lambda of another rule binds", \name keyword -> imports ["daydate"] <> Text.unlines [ "GIVEN x IS A NUMBER", "GIVETH A NUMBER", "`apply` x MEANS", "  LET f BE GIVEN `" <> name <> "` YIELD `" <> name <> "`", "  IN f x", "" ] <> Text.unlines (decision keyword), True)
            , ("a function-typed parameter of another rule", \name keyword -> imports ["daydate"] <> topLevel [ "GIVEN `" <> name <> "` IS A FUNCTION FROM NUMBER TO NUMBER", "GIVETH A NUMBER" ] "apply" ("`" <> name <> "` 1") <> Text.unlines (decision keyword), True)
            , ("a name that a pattern of another rule binds", \name keyword -> imports ["daydate"] <> Text.unlines [ "GIVEN m IS A MAYBE NUMBER", "GIVETH A NUMBER", "`unwrap` m MEANS", "  CONSIDER m", "    WHEN NOTHING THEN 0", "    WHEN JUST `" <> name <> "` THEN `" <> name <> "`", "" ] <> Text.unlines (decision keyword), True)
            ]
          -- the leaf, read back as the operator, as `l4 coverage` takes it from the ladder diagram
          leaf src = do
            (env, params, cs) <- decisionOf src "ordered"
            pure (either id (const "lowered") (lowerAtoms env AtomsReadDates params (readForm ReadBack cs)))
          refusalOf what name
            | what `elem` [ "a local of a WHERE", "a function that a LET binds", "a function that a WHERE binds" ] = "out of fragment: a call to `" <> name <> "`"
            | what == "a top-level rule of no parameters whose value is a function" = "out of fragment: `" <> name <> "` applied to 2 of its 0 parameters"
            | what == "a top-level rule over a type variable" = "out of fragment: the polymorphic definition `" <> name <> "`"
            | otherwise = "lowered"
      forM_ cases \(what, program, _) -> forM_ operators \(name, keyword) -> unless (name == "__EQUALS__" && what `elem` notForEquals) $ do
        got <- leaf (program name keyword)
        (what, name, got) `shouldBe` (what, name, refusalOf what name)

    -- The call of a local definition of an operator's name is refused by that name in each branch of a comparison and of EQUALS where a date is
    -- read, as a rung as the checker wrote it is: a local order of numbers is not read as the built-in one, and where it is applied to two day numbers
    -- the branch for day numbers does not read it as the calendar's (decided by Claude 2026-12-20, pending Meng's review).
    it "refuses by name the call of a local definition of an operator, in each branch of a comparison and of EQUALS where a date is read" $ do
      let header = [ "GIVEN d IS A DATE", "      e IS A DATE", "      x IS A NUMBER", "GIVETH A BOOLEAN" ]
          local operand name body = [ "  WHERE", "    GIVEN a IS A " <> operand, "          b IS A " <> operand, "    GIVETH A BOOLEAN", "    `" <> name <> "` a b MEANS " <> body ]
          program imports condition definition = Text.unlines (map ("IMPORT " <>) imports <> header <> [ "`ordered` d e x MEANS " <> condition ] <> definition)
          numbersGeq = local "NUMBER" "__GEQ__" "a LESS THAN b"
          cases :: [(String, Text.Text, [Text.Text], Text.Text, [Text.Text])]
          cases =
            [ ("two day numbers, DATE_SERIAL, a local order of numbers", "__GEQ__", [], "DATE_SERIAL d AT LEAST DATE_SERIAL e AND DATE_MONTH d EQUALS 1", numbersGeq)
            , ("two day numbers, Day, a local order of numbers", "__GEQ__", ["daydate"], "Day d AT LEAST Day e AND DATE_MONTH d EQUALS 1", numbersGeq)
            , ("two numbers, where a date is read elsewhere, a local order of numbers", "__GEQ__", [], "x AT LEAST 5 AND DATE_MONTH d EQUALS 1", numbersGeq)
            , ("two dates, a local order of dates", "__GEQ__", [], "d AT LEAST e AND DATE_MONTH d EQUALS 1", local "DATE" "__GEQ__" "DATE_YEAR a AT LEAST DATE_YEAR b")
            , ("EQUALS of two dates, a local equality of dates", "__EQUALS__", [], "d EQUALS e AND DATE_MONTH d LESS THAN 7", local "DATE" "__EQUALS__" "DATE_YEAR a EQUALS DATE_YEAR b")
            , ("EQUALS of two day numbers, a local equality of numbers", "__EQUALS__", [], "DATE_SERIAL d EQUALS DATE_SERIAL e AND DATE_MONTH d LESS THAN 7", local "NUMBER" "__EQUALS__" "a AT MOST b")
            , ("EQUALS of two numbers, where a date is read elsewhere, a local equality of numbers", "__EQUALS__", [], "x EQUALS 5 AND DATE_MONTH d LESS THAN 7", local "NUMBER" "__EQUALS__" "a AT MOST b")
            ]
          readBack form src = do
            (env, params, cs) <- decisionOf src "ordered"
            pure (either id (const "lowered") (lowerAtoms env AtomsReadDates params (readForm form cs)))
      forM_ cases \(what, name, imports, condition, definition) -> do
        got <- readBack ReadBack (program imports condition definition)
        (what, got) `shouldBe` (what, "out of fragment: a call to `" <> name <> "`")
        -- the leaf read back by identity is refused as the rung as the checker wrote it is
        written <- readBack AsWritten (program imports condition definition)
        (what, written) `shouldBe` (what, got)
        -- the same without the local definition is read (with the library's order of dates, which a leaf of two dates needs)
        without <- readBack ReadBack (program (nub ("daydate" : imports)) condition [])
        (what, without) `shouldBe` (what, "lowered")
      -- a script that reaches no date is refused by the same name (it was read as the built-in's order, legalese/l4-ide#1133)
      readBack ReadBack (Text.unlines ([ "GIVEN x IS A NUMBER", "GIVETH A BOOLEAN", "`ordered` x MEANS x AT LEAST 5 AND x LESS THAN 10" ] <> numbersGeq))
        >>= (`shouldBe` "out of fragment: a call to `__GEQ__`")

    -- The same for the other operators that the ladder diagram can read back ('carameliseNodeByUnique': the 14 names of `builtinBinFunctions` and
    -- `__NOT__`), where the definition is a local, since a top-level one is rejected by the checker as ambiguous with the built-in for the
    -- built-in sorts, and the libraries define `__PLUS__` and `__MINUS__` over DATE and over SET OF a, and `__MINUS__` over TIME, at the top level
    -- (decided by Claude 2026-12-20, pending Meng's review). `__CONS__` is left out: a LIST is refused whatever the file defines. The whole condition
    -- is given to `lowerAtoms` as one atom, where `l4 coverage` splits an `AND`, `OR`, `IMPLIES` or `NOT` that is the structure of the decision into
    -- leaves, so for those four this test is about `lowerAtoms`, and `own-local-structure.l4` and `own-local-date-all.l4` are the end-to-end cases.
    it "refuses by name the call of a local definition of any other operator, where a date is read" $ do
      let local operand result name body =
            [ "  WHERE", "    GIVEN a IS A " <> operand, "          b IS A " <> operand, "    GIVETH A " <> result, "    `" <> name <> "` a b MEANS " <> body ]
          localNot = [ "  WHERE", "    GIVEN a IS A BOOLEAN", "    GIVETH A BOOLEAN", "    `__NOT__` a MEANS a" ]
          program condition definition = Text.unlines ([ "GIVEN d IS A DATE", "      x IS A NUMBER", "GIVETH A BOOLEAN", "`ordered` d x MEANS " <> condition ] <> definition)
          cases :: [(Text.Text, Text.Text, [Text.Text])]
          cases =
            [ ("__PLUS__", "DATE_YEAR d PLUS 1 GREATER THAN 5 AND x LESS THAN 3", local "NUMBER" "NUMBER" "__PLUS__" "a TIMES 10")
            , ("__MINUS__", "DATE_YEAR d MINUS 1 GREATER THAN 5 AND x LESS THAN 3", local "NUMBER" "NUMBER" "__MINUS__" "a TIMES 10")
            , ("__TIMES__", "DATE_YEAR d TIMES 2 GREATER THAN 5 AND x LESS THAN 3", local "NUMBER" "NUMBER" "__TIMES__" "a PLUS b")
            , ("__DIVIDE__", "DATE_YEAR d DIVIDED BY 2 GREATER THAN 5 AND x LESS THAN 3", local "NUMBER" "NUMBER" "__DIVIDE__" "a TIMES b")
            , ("__MODULO__", "DATE_YEAR d MODULO 4 EQUALS 0 AND x LESS THAN 3", local "NUMBER" "NUMBER" "__MODULO__" "a TIMES b")
            , ("__AND__", "DATE_MONTH d EQUALS 1 AND DATE_YEAR d EQUALS 5", local "BOOLEAN" "BOOLEAN" "__AND__" "a OR b")
            , ("__OR__", "DATE_MONTH d EQUALS 1 OR DATE_YEAR d EQUALS 5", local "BOOLEAN" "BOOLEAN" "__OR__" "a AND b")
            , ("__IMPLIES__", "DATE_MONTH d EQUALS 1 IMPLIES DATE_YEAR d EQUALS 5", local "BOOLEAN" "BOOLEAN" "__IMPLIES__" "a OR b")
            , ("__NOT__", "NOT (DATE_MONTH d EQUALS 1) AND x LESS THAN 3", localNot)
            ]
          readBack form src = do
            (env, params, cs) <- decisionOf src "ordered"
            pure (either id (const "lowered") (lowerAtoms env AtomsReadDates params (readForm form cs)))
      forM_ cases \(name, condition, definition) -> do
        got <- readBack ReadBack (program condition definition)
        (name, got) `shouldBe` (name, "out of fragment: a call to `" <> name <> "`")
        -- the leaf read back by identity is refused as the rung as the checker wrote it is
        written <- readBack AsWritten (program condition definition)
        (name, written) `shouldBe` (name, got)
        -- the same without the local definition is read
        without <- readBack ReadBack (program condition [])
        (name, without) `shouldBe` (name, "lowered")
      -- a script that reaches no date is refused as well, by the same name, and the same file without the local definition is read
      readBack ReadBack (Text.unlines ([ "GIVEN x IS A NUMBER", "GIVETH A BOOLEAN", "`ordered` x MEANS x PLUS 1 GREATER THAN 5 AND x LESS THAN 3" ] <> local "NUMBER" "NUMBER" "__PLUS__" "a TIMES 10"))
        >>= (`shouldBe` "out of fragment: a call to `__PLUS__`")

    -- The one place that matches a quotient and lowers its sides itself, instead of lowering the node: the quotient inside FLOOR
    -- (`quotientByConstant`), where the divisor is a whole number or a name for one and a date is read. It matches the built-in's quotient, as the
    -- node or as the call of the built-in, and a call of a local `__DIVIDE__` is neither, so it is refused there by name (decided by Claude 2026-12-20,
    -- pending Meng's review); CEILING and a divisor that is not a constant are lowered through the node.
    it "refuses by name a local quotient inside FLOOR, the one place that lowers a quotient's sides itself, where a date is read" $ do
      let header = [ "GIVEN d IS A DATE", "      x IS A NUMBER", "GIVETH A BOOLEAN" ]
          four = [ "GIVETH A NUMBER", "`four` MEANS 4", "" ]
          local = [ "  WHERE", "    GIVEN a IS A NUMBER", "          b IS A NUMBER", "    GIVETH A NUMBER", "    `__DIVIDE__` a b MEANS a TIMES b" ]
          program imports preamble condition definition = Text.unlines (map ("IMPORT " <>) imports <> preamble <> header <> [ "`ordered` d x MEANS " <> condition ] <> definition)
          floorOf divisor = "FLOOR (DATE_YEAR d DIVIDED BY " <> divisor <> ") EQUALS 500 AND DATE_YEAR d LESS THAN 1000"
          letOf body = "LET `__DIVIDE__` BE GIVEN a, b YIELD a TIMES b IN " <> body
          cases :: [(String, Text.Text, [Text.Text], [Text.Text])]
          cases =
            [ ("a local in a WHERE, a whole-number divisor", floorOf "4", [], local)
            , ("a function that a LET binds, a whole-number divisor", letOf (floorOf "4"), [], [])
            , ("a local in a WHERE, a name for a whole number as the divisor", floorOf "`four`", four, local)
            , ("a local in a WHERE, with the library's order of dates also read", floorOf "4" <> " AND d AT LEAST d", [], local)
            , ("a local in a WHERE, CEILING (through the node)", "CEILING (DATE_YEAR d DIVIDED BY 4) EQUALS 500 AND DATE_YEAR d LESS THAN 1000", [], local)
            , ("a local in a WHERE, a divisor that is not a constant (through the node)", floorOf "x", [], local)
            ]
          readBack form src = do
            (env, params, cs) <- decisionOf src "ordered"
            pure (either id (const "lowered") (lowerAtoms env AtomsReadDates params (readForm form cs)))
      forM_ cases \(what, condition, preamble, definition) -> do
        let imports = [ "daydate" | "d AT LEAST d" `Text.isInfixOf` condition ]
        got <- readBack ReadBack (program imports preamble condition definition)
        (what, got) `shouldBe` (what, "out of fragment: a call to `__DIVIDE__`")
        -- without the local definition the same is read
        without <- readBack ReadBack (program imports preamble (Text.replace "LET `__DIVIDE__` BE GIVEN a, b YIELD a TIMES b IN " "" condition) [])
        (what, without) `shouldBe` (what, "lowered")
      -- the quotient is written in the Ints, which is what the site is for: the script says so
      (env, params, cs) <- decisionOf (program [] [] (floorOf "4") []) "ordered"
      case lowerAtoms env AtomsReadDates params (readForm ReadBack cs) of
        Right sp -> sp.asScript (replicate (length cs) True) `shouldSatisfy` Text.isInfixOf "div"
        Left why -> expectationFailure (Text.unpack why)
      -- the rungs as the checker wrote them are refused for the same call
      (envW, paramsW, csW) <- decisionOf (program [] [] (floorOf "4") local) "ordered"
      either id (const "lowered") (lowerAtoms envW AtomsReadDates paramsW (readForm AsWritten csW))
        `shouldBe` "out of fragment: a call to `__DIVIDE__`"

    -- A top-level definition of one of those names, as the libraries' are, does not stop the leaves of a date being read: a file that imports a
    -- library, or each of them alone, still reads the leaves of a date (decided by Claude 2026-12-19, pending Meng's review).
    it "reads the leaves of a date, for each operator, in a file that imports the libraries" $ do
      let condition = Text.intercalate "\n  AND "
            [ "DATE_YEAR d PLUS 1 GREATER THAN 5", "DATE_YEAR d MINUS DATE_YEAR e GREATER THAN 1", "x TIMES 2 LESS THAN 20", "x DIVIDED BY 2 LESS THAN 7"
            , "x MODULO 2 EQUALS 0", "NOT (DATE_MONTH d EQUALS 12)", "(DATE_MONTH d EQUALS 1 OR x EQUALS 3)", "(DATE_MONTH d EQUALS 1 IMPLIES x EQUALS 3)"
            , "d AT LEAST e", "d EQUALS e" ]
          program imports = Text.unlines (map (\i -> "IMPORT " <> i) imports <> [ "", "GIVEN d IS A DATE", "      e IS A DATE", "      x IS A NUMBER", "GIVETH A BOOLEAN", "`ordered` d e x MEANS", "  " <> condition ])
          libraries = [ "actus", "actus-core", "actus-daycount", "actus-events", "actus-schedule", "actus-state", "actus-terms", "calendar", "currency", "date-compat"
                      , "datetime", "daydate", "excel-date", "hierarchy", "holdings", "jurisdiction", "legal-persons", "llm", "math", "negation-as-failure", "periods"
                      , "prelude", "time", "timezone" ]
          quoted name = if Text.any (== '-') name then "`" <> name <> "`" else name
          readBack src = do
            (env, params, cs) <- decisionOf src "ordered"
            pure (either id (const "lowered") (lowerAtoms env AtomsReadDates params (readForm ReadBack cs)))
      -- the leaves that a file with the library's order of dates reads, with the prelude too
      forM_ [ [ "daydate" ], [ "prelude", "daydate" ] ] \imports -> do
        got <- readBack (program imports)
        (imports, got) `shouldBe` (imports, "lowered")
      -- no library defines, other than at the top level, any of the names: each alone leaves every operator read (the leaves that need
      -- the library's order of dates are not asked of them)
      forM_ libraries \library -> do
        (env, params, cs) <- decisionOf (program [ "daydate", quoted library ]) "ordered"
        (library, either id (const "lowered") (lowerAtoms env AtomsReadDates params (readForm ReadBack cs))) `shouldBe` (library, "lowered")

    it "offers 19 dates where a rule writes none, and 22 where it writes 1 January 2013" $ do
      -- the candidates of a date input of `l4 coverage`: 6,859 combinations of three of them, past the 4,096 points a decision is tried at
      let candidates written = length (sampleValues (Obligation [] noParts [] Map.empty Nothing [] Set.empty written) SDate)
      candidates [] `shouldBe` 19
      candidates [(1, 1, 2013)] `shouldBe` 22

    it "refuses a DATE inside a type that contains itself, as `l4 prove` does" $ do
      let chain = Text.unlines
            [ "DECLARE Chain IS ONE OF"
            , "  Last HAS `ends on` IS A DATE"
            , "  Link HAS `rest` IS A Chain"
            , ""
            , "GIVEN c IS A Chain"
            , "GIVETH A BOOLEAN"
            , "`chained` c MEANS"
            , "  CONSIDER c"
            , "  WHEN Last d THEN DATE_YEAR d AT LEAST 2000"
            , "  WHEN Link r THEN TRUE" ]
      (r, _) <- atoms AtomsReadDates chain "chained"
      either id (const "lowered") r `shouldBe` "out of fragment: a DATE inside a type that contains itself"

  -- How `l4 prove` compares the printed text of a definition with the library's `Date` (see
  -- 'normalisedText'; what the names in it are bound to is tested below): the
  -- printed text, a natural-language annotation in square brackets and the white space between
  -- words left out, a name between backticks and a string between quotes exactly as they are. The
  -- first version dropped everything from a `[` to the next `]`, across names, and a changed `Date`
  -- was hidden that way.
  describe "the text of a definition, as it is compared with the library's" $ do
    it "leaves out an annotation in square brackets, and reads white space between words as one space" $ do
      normalisedText "DECIDE Date [the date %day%/%month%] day   month\n    year IS x" `shouldBe` "DECIDE Date day month year IS x"
      normalisedText "  a [b] [c]  d  " `shouldBe` "a d"
    it "reads a name between backticks as it is: a bracket in it is not an annotation, a run of spaces in it is its own" $ do
      normalisedText "`a[b` x `c]d`" `shouldBe` "`a[b` x `c]d`"
      normalisedText "`Months  in a year`" `shouldBe` "`Months  in a year`"
      normalisedText "`Months  in a year`" `shouldNotBe` normalisedText "`Months in a year`"
    it "does not drop what lies between a `[` in one name and a `]` in a later one" $ do
      let hidden = "DECIDE `Date` AKA `Days to date[` IS IF day EQUALS 17 THEN 1999 ELSE good WHERE DECIDE good IS y DECIDE `zz]` IS z"
      normalisedText hidden `shouldBe` hidden
    it "reads a string as it is, a backslash taking the character after it, so a bracket or a quote in it is its own" $ do
      normalisedText "x \"a [b] \\\" c\"  y" `shouldBe` "x \"a [b] \\\" c\" y"
    it "leaves out a plain annotation, up to its first `]`" $ do
      normalisedText "x [a b] y" `shouldBe` "x y"
      normalisedText "x [the date %day%/%month%/%year%] y" `shouldBe` "x y"
      normalisedText "x [a b] [c] y" `shouldBe` "x y"
    -- The printer writes an annotation's `]` as `\]` and not its `[`, so an annotation can hold a `]`
    -- and then a `[`. The second version left out up to the first `]` (the escaped one) and then
    -- started again at the `[` inside the annotation, which took the annotation's own closing `]`
    -- with it, and left text of the annotation in the place of code.
    it "does not leave out an annotation that holds a `[`, a backtick, a double quote or a backslash: its `[` stays in the text" $ do
      let forged = "GIVEN x [a \\] + monthDays [ b] y"
      normalisedText forged `shouldBe` "GIVEN x [a \\] + monthDays y"
      normalisedText forged `shouldSatisfy` Text.isInfixOf "["
      normalisedText "x [a \\] b] y" `shouldBe` "x [a \\] b] y"
      normalisedText "x [a [ b] y" `shouldSatisfy` Text.isInfixOf "["
      normalisedText "x [a `b] + c [ d] y" `shouldSatisfy` Text.isInfixOf "["
      normalisedText "x [a \"b] + c [ d] y" `shouldSatisfy` Text.isInfixOf "["
      normalisedText "x [a discount of 50\\\\] y" `shouldBe` "x [a discount of 50\\\\] y"
    it "keeps a `[` that is never closed" $
      normalisedText "x [abc def" `shouldBe` "x [abc def"
    -- (the second version read this as no annotation at all, so a copy carrying it was read as the
    -- library's; harmless there, but it is the same cut that took code in the forged text above)
    it "does not read an annotation that holds a `]` and a `[` as if it were not there" $
      normalisedText "GIVEN x [the \\] [ date] y" `shouldNotBe` normalisedText "GIVEN x y"
    it "keeps the text of a definition that has no annotation, name or string as the words of it" $
      normalisedText "GIVEN year IS NUMBER\n GIVETH BOOLEAN" `shouldBe` "GIVEN year IS NUMBER GIVETH BOOLEAN"

  -- A section GIVEN, an ASSUME or a field is neither in the printed text of a definition nor among the
  -- definitions of the environment (the outermost Decides of its modules), so a reference written
  -- `monthsOn` that resolves to one reads as the library's. (A local written `monthsOn _` used to print
  -- as `monthsOn`, and so hid the difference from the text; it prints as `monthsOn _` now.) The
  -- recognition therefore also asks what every name in a definition resolves to. Each case below takes
  -- the typechecked library, makes the readings of `monthsOn` in `Date` (both, written as they were,
  -- so the text is the library's) resolve to the thing named, and asks whether the library's
  -- `Date` is still recognised.
  describe "what the names in the library's Date resolve to" $ do
    let withTarget extra = checkedEnv ("IMPORT daydate\n\n" <> extra)
        recognised env rewrite = libraryDatesOf (Map.map rewrite (proveDecides env))
        -- the readings of `monthsOn` in `Date`, resolved to the unique given
        toUnique u = \case
          MkDecide a b hd@(MkAppForm _ h _ _) body
            | headText h == "Date" -> MkDecide a b hd (fmap (retarget u) body)
          d -> d
        retarget u = \case
          Ref w _ o | rawName w == NormalName "monthsOn" -> Ref w u o
          r -> r
        headText r = case rawName (getOriginal r) of
          NormalName t -> t
          _ -> ""
        retargetBuiltin from to = \case
          MkDecide a b hd@(MkAppForm _ h _ _) body
            | headText h == "Date" -> MkDecide a b hd (fmap (\case { Ref w u o | u == from -> Ref w to o; r -> r }) body)
          d -> d
        -- the unique of the one thing the program defines as monthsOn
        definedAs :: Module Resolved -> IO Unique
        definedAs m = case [ getUnique r | r@(Def _ n) <- toList m, rawName n == NormalName "monthsOn" ] of
          [u] -> pure u
          us -> expectationFailure ("expected one definition of monthsOn, found " <> show (length us)) >> fail "no unique"
    it "recognises the library's Date, and the builtins it refers to are the ones listed" $ do
      (env, _) <- checkedEnv "IMPORT daydate\n"
      Set.size (libraryDatesOf (proveDecides env)) `shouldBe` 1
      libraryDatesBuiltinsUsed (proveDecides env) `shouldBe` libraryDateBuiltins
    it "does not recognise it when a reading of a local resolves to a section GIVEN" $ do
      (env, m) <- withTarget "§ `S`\n    GIVEN monthsOn IS A NUMBER\n"
      u <- definedAs m
      recognised env (toUnique u) `shouldBe` Set.empty
    it "does not recognise it when a reading resolves to an ASSUME" $ do
      (env, m) <- withTarget "ASSUME monthsOn IS A NUMBER\n"
      u <- definedAs m
      recognised env (toUnique u) `shouldBe` Set.empty
    it "does not recognise it when a reading resolves to a field of a record" $ do
      (env, m) <- withTarget "DECLARE Pt HAS monthsOn IS A NUMBER\n"
      u <- definedAs m
      recognised env (toUnique u) `shouldBe` Set.empty
    it "does not recognise it when a reading resolves to a definition that is not the library's" $ do
      (env, m) <- withTarget "GIVETH A NUMBER\nmonthsOn MEANS 1\n"
      u <- definedAs m
      recognised env (toUnique u) `shouldBe` Set.empty
    it "does not recognise it when a builtin that is not listed stands where FLOOR is, written as FLOOR" $ do
      (env, _) <- checkedEnv "IMPORT daydate\n"
      recognised env (retargetBuiltin TC.floorUnique TC.ceilingUnique) `shouldBe` Set.empty
      recognised env (retargetBuiltin TC.floorUnique TC.dateYearUnique) `shouldBe` Set.empty
    -- A reference must also be written as its target is declared, so that a name cannot stand for a
    -- binder of another name that happens to be in scope: here the readings written `monthsOn` in
    -- `Date` are made to resolve to its other local, `firstOfMonth`. The text is unchanged, so this is
    -- the one rule that refuses it.
    it "does not recognise it when a reading is bound to another binder of the definition, whatever the text says" $ do
      (env, _) <- checkedEnv "IMPORT daydate\n"
      let toOtherLocal = \case
            d@(MkDecide a b hd@(MkAppForm _ h _ _) body)
              | headText h == "Date"
              , [m] <- [ getUnique r | r@(Def _ n) <- toList d, rawName n == NormalName "firstOfMonth" ] ->
                  MkDecide a b hd (fmap (\case { Ref w _ o | rawName w == NormalName "monthsOn" -> Ref w m o; r -> r }) body)
            d -> d
      recognised env toOtherLocal `shouldBe` Set.empty
    -- The argument that the printed text and the resolution check together fix what every name is
    -- bound to uses that, within the definition, the names the definition defines are
    -- all different, and none can print as another (a name that begins or ends with an underscore can
    -- print as its first run of keywords). This checks it of each.
    it "defines names that are all different and print as they are written" $ do
      (env, _) <- checkedEnv "IMPORT daydate\n"
      let ds = [ d | d <- Map.elems (proveDecides env), normalisedDefinition d `elem` libraryDateDefinitions ]
      length ds `shouldBe` 1
      forM_ ds \d -> do
        let defs = nub [ (getUnique r, rawName n) | r@(Def _ n) <- toList d ]
            texts = [ t | (_, NormalName t) <- defs ]
        length texts `shouldBe` length defs
        length (nub texts) `shouldBe` length texts
        texts `shouldSatisfy` all (\t -> not (Text.isPrefixOf "_" t) && not (Text.isSuffixOf "_" t))
    it "recognises it where a reading resolves to the local, as a faithful copy does (the control of the cases above)" $ do
      (env, _) <- checkedEnv "IMPORT daydate\n"
      recognised env id `shouldSatisfy` ((== 1) . Set.size)

-- | A program, typechecked with the embedded libraries, as the environment `l4 prove` builds.
checkedEnv :: Text.Text -> IO (ProveEnv, Module Resolved)
checkedEnv src = case checkWithImports (vfsFromList []) src of
  Left errs -> expectationFailure (show errs) >> fail "did not check"
  Right r -> do
    r.tcdSuccess `shouldBe` True
    pure (mkProveEnv (r.tcdModule : [ ri.riTypeChecked.program | ri <- r.tcdResolvedImports ]) r.tcdEntityInfo, r.tcdModule)
