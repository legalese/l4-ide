{-# LANGUAGE MultiWayIf #-}
{-# LANGUAGE OverloadedRecordDot #-}
{-# LANGUAGE OverloadedStrings #-}
-- | "L4.Prove.Restate": what a script becomes, that a solver's reply to the new
-- script reads as one to the old, and what is sent as written. That the two
-- scripts have the same answer is checked against z3 by
-- jl4/tests-cli/CliTest/Prove.hs on some of its fixtures, and on many more by
-- experiments/axeyum/faults/faults.py; both need a solver.
module ProveRestateSpec (spec) where

import Data.Either (isLeft)
import Data.Foldable (for_)
import Data.IORef (modifyIORef, newIORef, readIORef)
import Data.Text (Text)
import qualified Data.Text as Text
import Data.Time.Calendar (fromGregorian, gregorianMonthLength)
import Test.Hspec

import L4.Instant (dayNumberFromDay)
import L4.Prove.Engine (Solver (..))
import L4.Prove.LowerOurs (dateDeclarations, dayNumberDeclarations)
import L4.Prove.Restate (Restated (..), narrowed, restate, restatements, restating, widened)
import L4.Prove.Smt (renderScript)

spec :: Spec
spec = describe "restating a prove script over whole numbers" do
  it "names a floor, and makes a number the claim says is whole an Int" do
    let s = scriptOf (whole <> goal "(=> (is_int |l4_x|) (= |l4_x| (to_real (to_int |l4_x|))))")
    s `shouldSatisfy` lacks ["to_int", "is_int", "Real"]
  it "keeps a floor between its bounds where the number need not be whole" do
    let s = scriptOf (whole <> goal "(= |l4_x| (to_real (to_int |l4_x|)))")
    s `shouldSatisfy` has "(assert (<= (to_real l4k0) l4x0))"
    s `shouldSatisfy` has "(assert (< l4x0 (+ (to_real l4k0) 1.0)))"
  it "does not make a number whole because one arm of a choice says it is" do
    let isWhole g = "(declare-const l4x0 Real)" `Text.isInfixOf` scriptOf (whole <> goal g) `shouldBe` False
        mayBePart g = scriptOf (whole <> goal g) `shouldSatisfy` has "(declare-const l4x0 Real)"
    -- the assertion is the goal denied, so each of these asserts what follows its "not"
    isWhole "(not (and (is_int |l4_x|) (< |l4_x| 0.5)))"
    mayBePart "(not (or (is_int |l4_x|) (< |l4_x| 0.5)))"
    mayBePart "(not (=> (< 0.5 |l4_x|) (is_int |l4_x|)))"
    mayBePart "(not (=> (not (is_int |l4_x|)) (< 0.5 |l4_x|)))"
    mayBePart "(and (not (is_int |l4_x|)) (< |l4_x| 0.5))"
  it "multiplies a comparison out, exactly" do
    scriptOf (record <> goal "(< (* 0.5 (|day of| |l4_r|)) 1.25)")
      `shouldSatisfy` has "(< (* 2 l4x0f0) 5)"
  it "turns a floor over whole numbers into a div by a positive number" do
    scriptOf (record <> goal "(= (to_int (/ (|day of| |l4_r|) (- 3.0))) 7)")
      `shouldSatisfy` has "(div (* (- 1) l4x0f0) 3)"
  it "gives x and x + 1 one floor" do
    scriptOf (whole <> goal "(= (to_int (+ |l4_x| 1.0)) (+ (to_int |l4_x|) 1))")
      `shouldSatisfy` lacks ["l4k1"]
  it "puts a record back together from its fields" do
    replyTo (record <> goal "(< (|day of| |l4_r|) 5.0)") "sat\n((l4x0f0 7) (l4x0f1 0.0) (|l4.defined| true) (|l4.goal| false))\n"
      `shouldBe` Right "sat\n((|l4_r| (|mk r| 7 0.0)) (|l4.defined| true) (|l4.goal| false))\n"
  it "reads which constructor a choice holds, with its field" do
    let q = choice <> goal "(not (or ((_ is green) |l4_c|) (and ((_ is amber) |l4_c|) (< 3.0 (|how long| |l4_c|)))))"
    scriptOf q `shouldSatisfy` lacks ["declare-datatypes", "amber", "how long"]
    -- the flags are first-true: not red, amber
    let asked = Text.takeWhile (/= '\n') (snd (Text.breakOn "(get-value" (scriptOf q)))
    asked `shouldSatisfy` has "l4x0b1"
  it "leaves unsat and unknown alone" do
    replyTo (whole <> goal "(< |l4_x| 1.0)") "unsat\n(error \"no model\")\n" `shouldBe` Right "unsat\n"
    replyTo (whole <> goal "(< |l4_x| 1.0)") "unknown\n" `shouldBe` Right "unknown\n"
  it "makes a sat without the values no answer, never a counterexample" do
    replyTo (whole <> goal "(< |l4_x| 1.0)") "sat\nunsupported\n" `shouldSatisfy` isLeft
    replyTo (whole <> goal "(< |l4_x| 1.0)") "sat\n((l4x0 2.0))\n" `shouldSatisfy` isLeft
  it "asks first of hundredths in an everyday range, and reads a value back as a number" do
    let n = either (error . Text.unpack) id (narrowed (whole <> goal "(= |l4_x| (to_real (to_int |l4_x|)))"))
    n.rsScript `shouldSatisfy` lacks ["Real)", "to_int"]
    n.rsScript `shouldSatisfy` has "(<= l4x0h 10000000)"
    n.rsReply "sat\n((l4x0h 50) (|l4.defined| true) (|l4.goal| false))\n"
      `shouldBe` Right "sat\n((|l4_x| (/ 50 100.0)) (|l4.defined| true) (|l4.goal| false))\n"
  it "never takes unsat from the everyday question, or sat from the wider one" do
    let q = whole <> goal "(= |l4_x| (to_real (to_int |l4_x|)))"
    -- (nor sat from the wider one, which has cases of its own)
    let notWide answer = restating Solver
          { solverName = "stub", solverVersion = ""
          , solverRun = \_ s -> pure (Right if
              | "; widened" `Text.isInfixOf` s -> "sat\n"
              | "10000000" `Text.isInfixOf` s -> "unsat\n"
              | otherwise -> answer) }
    (notWide "unknown\n").solverRun 10 q `shouldReturn` Right "unknown\n"
    (notWide "unsat\n; note: certified\n").solverRun 10 q
      `shouldReturn` Right "unsat\n; note: certified\n; note: asked in an equivalent form\n"
  describe "the wider question, where a whole number may be a fraction" do
    let wide s = either (error . Text.unpack) id (widened s)
        q = whole <> goal "(<= 0.0 (to_real (to_int (ite (< |l4_x| 0.0) 0.0 |l4_x|))))"
    it "has no whole number in it, and says of each what is true of one" do
      (wide q).rsScript `shouldSatisfy` lacks ["Int", "to_real"]
      (wide q).rsScript `shouldSatisfy` has "(declare-const l4k0 Real)"
      -- not strictly between -1 and 0, nor between 0 and 1
      (wide q).rsScript `shouldSatisfy` has "(assert (or (<= (+ l4k0 1.0) 0.0) (<= 0.0 l4k0)))"
      (wide q).rsScript `shouldSatisfy` has "(assert (or (<= (+ 0.0 1.0) l4k0) (<= l4k0 0.0)))"
    it "says the same of a number that one is compared with" do
      -- (what the claim says of it in every case is read as its range, below)
      let or' g = "(and (< |l4_x| 9.0) " <> g <> ")"
          s = (wide (whole <> goal (or' "(=> (< (to_int |l4_x|) 7) (< |l4_x| 7.0))"))).rsScript
      s `shouldSatisfy` has "(assert (or (<= (+ l4k0 1.0) 7.0) (<= 7.0 l4k0)))"
      s `shouldSatisfy` has "(assert (or (<= (+ 7.0 1.0) l4k0) (<= l4k0 7.0)))"
      -- an amount of money may be large
      (wide (whole <> goal (or' "(=> (< (to_int |l4_x|) 25000000) (< |l4_x| 25000000.0))"))).rsScript
        `shouldSatisfy` has "(assert (or (<= (+ 25000000.0 1.0) l4k0) (<= l4k0 25000000.0)))"
    it "says nothing of a whole number that is false of a negative one" do
      -- a fact about -1 that failed would make the floor of a negative number prove anything
      let s = (wide (whole <> goal "(and (< |l4_x| 9.0) (<= 0.0 (to_real (to_int (/ |l4_x| 8.0)))))")).rsScript
      [ l | l <- Text.lines s, "(assert (or " `Text.isPrefixOf` l ] `shouldBe`
        ["(assert (or (<= (+ l4k0 1.0) 0.0) (<= 0.0 l4k0)))", "(assert (or (<= (+ 0.0 1.0) l4k0) (<= l4k0 0.0)))"]
    it "says of two whole numbers that one is not less than the other by a part of 1" do
      let two = wide (whole <> "(declare-const |l4_y| Real)\n" <> goal "(= (to_int |l4_x|) (to_int |l4_y|))")
      two.rsScript `shouldSatisfy` has "(assert (or (<= (+ l4k0 1.0) l4k1) (<= l4k1 l4k0)))"
      two.rsScript `shouldSatisfy` has "(assert (or (<= (+ l4k1 1.0) l4k0) (<= l4k0 l4k1)))"
    it "keeps the quotient and the remainder of a whole number apart from fractions" do
      let d = wide ("(declare-const |l4_x| Int)\n" <> goal "(< (mod |l4_x| 4) (+ 4 (div |l4_x| 4)))")
      d.rsScript `shouldSatisfy` has "(assert (<= (* 4.0 l4q0) l4x0))"
      d.rsScript `shouldSatisfy` has "(assert (<= l4x0 (+ (* 4.0 l4q0) 3.0)))"
      d.rsScript `shouldSatisfy` lacks ["l4q1", "div", "mod"]
    -- each of these is a way to prove what is false, and only the terms show it
    it "puts the quotient for a div, and what it leaves for a mod" do
      let ofTwo g = (wide ("(declare-const |l4_x| Int)\n(declare-const |l4_y| Int)\n" <> goal g)).rsScript
      ofTwo "(< (div |l4_x| 4) |l4_y|)" `shouldSatisfy` has "(assert (not (< l4q0 l4x1)))"
      ofTwo "(< (mod |l4_x| 4) |l4_y|)" `shouldSatisfy` has "(assert (not (< (- l4x0 (* 4.0 l4q0)) l4x1)))"
    it "gives two divisions one quotient only where both numbers are the same" do
      let ofTwo g = (wide ("(declare-const |l4_x| Int)\n(declare-const |l4_y| Int)\n" <> goal g)).rsScript
      ofTwo "(= (div |l4_x| 4) (div |l4_x| 100))" `shouldSatisfy` has "(assert (not (= l4q0 l4q1)))"
      ofTwo "(= (div |l4_x| 4) (div |l4_y| 4))" `shouldSatisfy` has "(assert (not (= l4q0 l4q1)))"
      ofTwo "(< (div |l4_x| 4) (mod |l4_x| 4))" `shouldSatisfy` lacks ["l4q1"]
    it "is not asked where there is no whole number, or a division by one that is not known, or not positive" do
      notWidened ("(declare-const |l4_x| Int)\n" <> goal "(< (div |l4_x| (- 4)) 4)")
      notWidened ("(declare-const |l4_x| Int)\n" <> goal "(< (mod |l4_x| (- 4)) 4)")
      notWidened (whole <> goal "(< |l4_x| 1.0)")
      notWidened ("(declare-const |l4_x| Int)\n(declare-const |l4_y| Int)\n" <> goal "(< (mod |l4_x| |l4_y|) 4)")
    it "proves by unsat, and says nothing by sat" do
      (wide q).rsReply "unsat\n; note: certified\n" `shouldBe` Right "unsat\n; note: certified\n"
      (wide q).rsReply "sat\n" `shouldSatisfy` isLeft
      (wide q).rsReply "sat\n((l4x0 1.0))\n" `shouldSatisfy` isLeft
      let satisfied = restating Solver
            { solverName = "stub", solverVersion = ""
            , solverRun = \_ s -> pure (if "; widened" `Text.isInfixOf` s then Right "sat\n((l4x0 1.0))\n" else Left "no") }
      satisfied.solverRun 10 q `shouldReturn` Left "no"
      let solver = restating Solver
            { solverName = "stub", solverVersion = ""
            , solverRun = \_ s -> pure (if "; widened" `Text.isInfixOf` s then Right "unsat\n" else Left "no") }
      solver.solverRun 10 q >>= (`shouldSatisfy` either (const False) (has "unsat\n; note: asked in a wider form"))
    it "is no proof where unsat is not the first thing said" do
      for_ ["unknown\nunsat\n", "(error \"no\")\nunsat\n", "unsatisfiable\n", "sat\nunsat\n", ""] \said -> do
        (wide q).rsReply said `shouldSatisfy` isLeft
        (byForm (Left "no") (Right said) (Left "no")).solverRun 10 q `shouldReturn` Left "no"
  describe "an unsat that something else it said takes away" do
    let q = whole <> goal "(<= (to_real (to_int |l4_x|)) |l4_x|)"
        contradicted = either ("it contradicted itself" `Text.isInfixOf`) (const False)
    it "is one after a sat to the everyday question, without the values" do
      (byForm (Right "sat\nunsupported\n") (Right "unsat\n") (Right "unsat\n")).solverRun 10 q >>= (`shouldSatisfy` contradicted)
      -- a sat to the whole question does not contradict it, and is a counterexample if it has its values
      let refutes = "sat\n((l4x0 2.0) (|l4.defined| true) (|l4.goal| false))\n"
      (byForm (Right "sat\nunsupported\n") (Right "unsat\n") (Right refutes)).solverRun 10 q >>= (`shouldSatisfy` either (const False) (has "sat\n((|l4_x| 2.0)"))
    it "is one after its checker rejected the wider proof" do
      let rejected = Left "status 3: CERTIFICATE REJECTED (unsat-farkas) by the checker"
      (byForm (Right "unsat\n") rejected (Right "unsat\n")).solverRun 10 q
        >>= (`shouldSatisfy` either (has "its own checker had rejected") (const False))
      -- any other failure on the wider question takes nothing away
      (byForm (Right "unsat\n") (Left "timeout after 2s") (Right "unsat\n")).solverRun 10 q
        `shouldReturn` Right "unsat\n; note: asked in an equivalent form\n"
    -- so that it is not believed about the parts of a question of which it said one
    it "is told where it has no answer to the whole question" do
      let rejected = Left "status 3: CERTIFICATE REJECTED (unsat-farkas) by the checker"
      for_ [Right "unknown\n", Left "timeout after 6s"] \none -> do
        (byForm (Right "sat\nunsupported\n") (Left "no") none).solverRun 10 q
          `shouldReturn` Left "it said sat to the question asked of everyday values only, but would not give the values"
        (byForm (Right "unknown\n") rejected none).solverRun 10 q
          >>= (`shouldSatisfy` either ("it said unsat to a wider form of the question, and its own checker rejected" `Text.isPrefixOf`) (const False))
    it "is asked for no counterexample to a question that asks for no values" do
      let noValues = Text.unlines [ l | l <- Text.lines q, not ("(get-value" `Text.isPrefixOf` l) ]
      (byForm (Right "sat\n") (Left "no") (Right "unsat\n")).solverRun 10 noValues
        `shouldReturn` Right "unsat\n; note: asked in an equivalent form\n"
  -- SMT-LIB leaves the value of a division by zero open, so a solver that has
  -- settled on one could say unsat where another value would do
  it "says where a divisor may be zero, and leaves the value there open" do
    let two = "(declare-const |l4_x| Real)\n(declare-const |l4_y| Real)\n"
        x = "l4x0"; y = "l4x1"
    scriptOf (two <> goal "(< (/ |l4_x| |l4_y|) 1.0)")
      `shouldSatisfy` has ("(ite (= " <> y <> " 0.0) l4o0 (/ " <> x <> " " <> y <> "))")
    scriptOf (two <> goal "(< (/ |l4_x| |l4_y|) 1.0)") `shouldSatisfy` has "(declare-const l4o0 Real)"
    -- by a zero that is written, only the open value is left; by any other numeral, nothing is added
    scriptOf (two <> goal "(< 1.75 (to_real (to_int (/ |l4_x| 0.0))))") `shouldSatisfy` lacks ["(/ "]
    scriptOf (two <> goal "(< (/ |l4_x| 3.0) 1.0)") `shouldSatisfy` lacks ["l4o"]
    -- one numerator has one value over zero, and two may have two
    scriptOf (two <> goal "(= (/ |l4_x| |l4_y|) (/ |l4_x| (+ |l4_y| 1.0)))") `shouldSatisfy` lacks ["l4o1"]
    scriptOf (two <> goal "(= (/ |l4_x| |l4_y|) (/ 1.0 |l4_y|))") `shouldSatisfy` has "l4o1"
    let ints = "(declare-const |l4_x| Int)\n(declare-const |l4_y| Int)\n"
    scriptOf (ints <> goal "(< (mod |l4_x| |l4_y|) (div |l4_x| |l4_y|))") `shouldSatisfy` has "(declare-const l4o1 Int)"
    scriptOf (ints <> goal "(< (mod |l4_x| 4) (div |l4_x| 100))") `shouldSatisfy` lacks ["l4o"]
  it "leaves open a field read of a constructor that is not held" do
    let s = scriptOf (choice <> goal "(=> ((_ is red) |l4_c|) (= (|how long| |l4_c|) 0.0))")
    -- the field is a number of its own, which nothing ties to the constructor held
    s `shouldSatisfy` lacks ["declare-datatypes", "how long"]
    s `shouldSatisfy` has "(declare-const l4x0c1f0 Real)"
    -- and so where the constructor is written out, or one of several is
    let t = scriptOf (choice <> goal "(< 1.75 (|how long| (ite ((_ is red) |l4_c|) |red| (|amber| 2.0))))")
    t `shouldSatisfy` has "(declare-const l4f0 Real)"
    t `shouldSatisfy` has "l4f0 2.0)"
    -- one read has one value, wherever it is written
    scriptOf (choice <> goal "(< (|how long| |red|) (+ (|how long| |red|) 1.0))") `shouldSatisfy` lacks ["l4f1"]
    scriptOf (choice <> goal "(< (|how long| |red|) (|how long| |green|))") `shouldSatisfy` has "(< l4f0 l4f1)"
    -- a field of a type with a choice of its own may be any of them
    scriptOf (choice <> "(declare-datatypes ((|B| 0)) (((|shut|) (|holds| (|what| |C|)))))\n" <> goal "((_ is red) (|what| |shut|))")
      `shouldSatisfy` has "(assert (not l4f0b0))"
  it "multiplies by a number in each case, where a rate depends on one" do
    let rate = "(ite (< |l4_x| 3.0) 0.5 (ite (< |l4_x| 15.0) 0.75 1.0))"
        each = "(ite (< l4x0 3.0) (* 0.5 l4x0) (ite (< l4x0 15.0) (* 0.75 l4x0) (* 1.0 l4x0)))"
    scriptOf (whole <> goal ("(< (* |l4_x| " <> rate <> ") 1.0)")) `shouldSatisfy` has each
    scriptOf (whole <> goal ("(< (* " <> rate <> " |l4_x|) 1.0)")) `shouldSatisfy` has each
    scriptOf (whole <> goal ("(< (/ |l4_x| " <> rate <> ") 1.0)")) `shouldSatisfy` has "(ite (< l4x0 3.0) (/ l4x0 0.5) "
    -- one case that is no number, and the product stays as it is
    scriptOf (whole <> goal "(< (* |l4_x| (ite (< |l4_x| 3.0) 0.5 |l4_x|)) 1.0)") `shouldSatisfy` has "(* l4x0 (ite"
  it "makes a number whole whichever way round the claim says so" do
    scriptOf (whole <> goal "(=> (= (to_real (to_int |l4_x|)) |l4_x|) (< |l4_x| 1.0))") `shouldSatisfy` lacks ["Real"]
  describe "a number that the claim says is one value" do
    let on facts g = whole <> "(declare-const |l4_y| Real)\n" <> goal ("(=> " <> facts <> " " <> g <> ")")
        asserted q = [ l | l <- Text.lines (scriptOf q), "(assert " `Text.isPrefixOf` l ]
    it "is that value, and what follows from it is worked out" do
      asserted (on "(= |l4_x| 7.5)" "(= (+ (to_int |l4_x|) (mod (to_int (* 2.0 |l4_x|)) 4)) 10)") `shouldBe` ["(assert false)"]
      asserted (on "(= 7.5 |l4_x|)" "(= (to_int |l4_x|) 8)") `shouldBe` ["(assert true)"]
      -- the floor of a negative number is below it, and what it leaves when it is divided is not negative
      asserted (on "(= |l4_x| (- 6.5))" "(and (= (to_int |l4_x|) (- 7)) (= (mod (to_int |l4_x|) 4) 1) (= (div (to_int |l4_x|) 4) (- 2)))")
        `shouldBe` ["(assert false)"]
      scriptOf (on "(= |l4_x| 2.0)" "(< |l4_y| (* |l4_x| 3.0))") `shouldSatisfy` lacks ["l4x0"]
    it "is read back as that value" do
      replyTo (on "(= |l4_x| (- 7.5))" "(= (to_int |l4_x|) 8)") "sat\n((|l4.defined| true) (|l4.goal| false))\n"
        `shouldBe` Right "sat\n((|l4_x| (- 7.5)) (|l4.defined| true) (|l4.goal| false))\n"
    it "may be one because of another that is" do
      asserted (on "(and (= |l4_x| 2.0) (= (to_real (to_int (+ |l4_x| 1.5))) |l4_y|))" "(= |l4_y| 3.0)") `shouldBe` ["(assert false)"]
    it "is not one where only a case says so" do
      scriptOf (on "(or (= |l4_x| 7.5) (= |l4_x| 8.5))" "(= (to_int |l4_x|) 7)") `shouldSatisfy` has "(declare-const l4x0 Real)"
    -- with either value forgotten, each of these has a counterexample that is none
    it "is no number where it is said to be two" do
      asserted (on "(and (= |l4_x| 7.5) (= |l4_x| 8.5))" "(= |l4_y| 1.0)") `shouldSatisfy` elem "(assert false)"
      asserted (on "(and (= |l4_x| 7.5) (= (to_int |l4_x|) 5))" "(= |l4_y| 1.0)") `shouldSatisfy` elem "(assert false)"
      asserted (on "(and (= (to_int |l4_x|) 5) (= (to_int |l4_y|) 5) (= |l4_x| (to_real (to_int |l4_x|))) (= |l4_y| 7.0))" "(= |l4_y| 1.0)")
        `shouldSatisfy` elem "(assert false)"
      -- here the floor has its value, and is gone from the claims, before the number has its own
      asserted (on "(and (= (to_int |l4_x|) 5) (= |l4_y| 7.0) (= |l4_x| |l4_y|))" "(= |l4_y| 1.0)") `shouldSatisfy` elem "(assert false)"
    it "keeps what is said of a function at that value, since it may be applied to an equal one" do
      let s = scriptOf ("(declare-fun |f| (Real) Real)\n" <> on "(and (= |l4_x| 2.0) (= (|f| |l4_x|) 5.0))" "(= (+ (|f| |l4_x|) (|f| |l4_y|)) 10.0)")
      s `shouldSatisfy` has "(assert (= (l4u0 2.0) 5.0))"
      s `shouldSatisfy` has "(= (+ 5.0 (l4u0 l4x1)) 10.0)"
  describe "a whole number whose range the claim says" do
    let on facts g = "(declare-const m Int)\n(declare-const y Int)\n(assert (and " <> facts <> "))\n(assert (not " <> g <> "))\n(check-sat)\n(get-value (m y))\n"
        claimed q = [ l | l <- Text.lines (scriptOf q), "(assert " `Text.isPrefixOf` l ]
        month = "(<= 1 m) (<= m 12)"
    it "has a comparison settled that its range settles, and its range still said" do
      -- (a claim is asserted denied, so what it says by itself is of its range too)
      claimed (on month "(and (< m 13) (= y 3))") `shouldBe` ["(assert (<= 1 l4x0))", "(assert (<= l4x0 12))", "(assert true)", "(assert (not (= l4x1 3)))"]
      claimed (on month "(and (< m 12) (= y 3))") `shouldSatisfy` elem "(assert (not (and (< l4x0 12) (= l4x1 3))))"
      claimed (on month "(< m 12)") `shouldBe` ["(assert (<= 12 l4x0))", "(assert (<= l4x0 12))", "(assert true)", "(assert true)"]
    it "is read from an order in any form" do
      for_ ["(>= m 1) (>= 12 m)", "(< 0 m) (> 13 m)", "(not (< m 1)) (not (> m 12))", "(not (<= m 0)) (not (>= m 13))"] \facts ->
        claimed (on facts "(and (< m 13) (= y 3))") `shouldBe` ["(assert (<= 1 l4x0))", "(assert (<= l4x0 12))", "(assert true)", "(assert (not (= l4x1 3)))"]
      -- nothing is known of a number of which only a case says it
      claimed (on "(or (<= 1 m) (<= y 3)) (<= m 12)" "(< 0 m)") `shouldSatisfy` all (/= "(assert (<= 1 l4x0))")
    it "gives a quotient as the few it can be, and what it leaves with it" do
      let s = claimed (on month "(= (+ y (div (+ m 5) 12)) 7)")
      s `shouldSatisfy` elem "(assert (not (= (+ l4x1 (ite (<= 12 (+ l4x0 5)) 1 0)) 7)))"
      claimed (on month "(= (mod (- m 1) 12) (- m 1))") `shouldSatisfy` elem "(assert false)"
      -- below 0 as above it
      claimed (on "(<= (- 12) m) (<= m (- 1))" "(= (div m 12) (- 1))") `shouldSatisfy` elem "(assert false)"
      -- a year is one of too many
      claimed (on "(<= 1900 y) (<= y 2100)" "(= (mod y 4) 0)") `shouldSatisfy` elem "(assert (not (= (mod l4x1 4) 0)))"
    it "has like terms put together" do
      claimed (on month "(= (- (+ m y) (- y 3)) (+ 3 m))") `shouldSatisfy` elem "(assert false)"
    it "has the value that the condition of a case gives it, in that branch and not in the other" do
      claimed (on month "(= (ite (= (+ m 1) 3) (* 4 m) 8) 8)") `shouldSatisfy` elem "(assert false)"
      claimed (on month "(= (ite (= (- 3 m) 1) (* 5 m) 10) 10)") `shouldSatisfy` elem "(assert false)"
      claimed (on month "(= (ite (= (- 3 m) 1) (* 5 m) 10) 11)") `shouldSatisfy` elem "(assert true)"
      claimed (on month "(= (ite (= (+ m 1) 3) 8 (* 4 m)) 8)") `shouldSatisfy` elem "(assert (not (= (ite (= (+ l4x0 1) 3) 8 (* 4 l4x0)) 8)))"
  it "knows the date of a day number that is written out" do
    -- on what a script declares for dates, whose formula gives the day number:
    -- that formula, the evaluator's day number and the calendar must agree
    let long y m = gregorianMonthLength y m
        n k = if k < 0 then "(- " <> Text.pack (show (negate k)) <> ")" else Text.pack (show k)
        date = (renderScript (dateDeclarations <> dayNumberDeclarations) <>) . goal
        same (y, m, d) = "(= (|l4.civil| " <> number <> ") (|l4.mk| " <> parts <> ")) (= (|l4.dfcI| " <> parts <> ") " <> number <> ")"
          where number = n (dayNumberFromDay (fromGregorian y m d)); parts = Text.unwords [n (toInteger d), n (toInteger m), n y]
        dates = [ (y, m, d) | y <- [-401, -400, -5, -4, -1, 0, 1, 4, 100, 400, 1582, 1752, 1899, 1900, 1970, 2000, 2023, 2024, 2100, 2400, 9999], m <- [1 .. 12], d <- [1, long y m] ]
    for_ [ take 63 (drop k dates) | k <- [0, 63 .. length dates - 1] ] \some ->
      scriptOf (date ("(and " <> Text.unwords (map same some) <> ")")) `shouldSatisfy` has "(assert false)"
    -- and not another one
    scriptOf (date "(= (|l4.civil| 739309) (|l4.mk| 1 3 2024))") `shouldSatisfy` lacks ["(assert false)"]
    -- the day, the month and the year are told by the names of their fields, wherever they stand
    let yearFirst = "(declare-datatypes ((|l4.Date| 0)) (((|l4.mk| (|l4.yearI| Int) (|l4.monthI| Int) (|l4.dayI| Int)))))\n(declare-fun |l4.civil| (Int) |l4.Date|)\n"
    scriptOf (yearFirst <> goal "(= (|l4.civil| 739310) (|l4.mk| 2024 3 1))") `shouldSatisfy` has "(assert false)"
  it "names what a script says more than once, where it would be too large in full" do
    -- each step says the one before it twice: a million times in all, and 20 with names
    let step n = "(define-fun f" <> n' <> " ((x Real)) Real (ite (< (f" <> p <> " x) " <> n' <> ".0) (+ (f" <> p <> " x) 1.0) x))\n"
          where n' = Text.pack (show (n :: Int)); p = Text.pack (show (n - 1))
        big = scriptOf (whole <> "(define-fun f0 ((x Real)) Real (* x 3.0))\n" <> Text.concat (map step [1 .. 20]) <> goal "(< (f20 |l4_x|) 0.0)")
        names = [ w | l <- Text.lines big, "(define-fun" : w : _ <- [Text.words l], "l4d" `Text.isPrefixOf` w ]
    Text.length big `shouldSatisfy` (< 5000)
    length names `shouldSatisfy` (> 10)
    -- a name stands for all of its term
    [ l | l <- Text.lines big, "(define-fun l4d" `Text.isPrefixOf` l, lacks ["(ite (< "] l ] `shouldBe` []
    -- each is defined before it is used
    for_ (zip [0 :: Int ..] (Text.lines big)) \(at, l) -> for_ names \n ->
      if (n <> " ") `Text.isInfixOf` (l <> " ") || (n <> ")") `Text.isInfixOf` l
        then Text.unlines (take (at + 1) (Text.lines big)) `shouldSatisfy` has ("(define-fun " <> n <> " ")
        else pure ()
    -- and the wider question has them too, with nothing whole left in it
    let wideOf q = either (error . Text.unpack) (.rsScript) (widened q)
        bigWhole = wideOf (whole <> "(define-fun f0 ((x Real)) Real (to_real (to_int x)))\n" <> Text.concat (map step [1 .. 20]) <> goal "(< (f20 |l4_x|) 0.0)")
    bigWhole `shouldSatisfy` has "(define-fun l4d"
    bigWhole `shouldSatisfy` lacks ["Int", "to_real"]
  describe "a script that is sent as written" do
    let q = "(declare-datatypes ((|T| 0)) (((|leaf|) (|node| (|up| |T|)))))\n(declare-const |l4_t| |T|)\n" <> goal "((_ is leaf) |l4_t|)"
        saying answer = (restating Solver { solverName = "stub", solverVersion = "", solverRun = \_ _ -> pure (Right answer) }).solverRun 10 q
    it "is one with a type that holds itself" do
      restateLeft q
      restatements q `shouldBe` []
    it "is not proved by unsat" do
      saying "unsat\n" >>= (`shouldSatisfy` isLeft)
      saying "unsat\n; note: certified\n" >>= (`shouldSatisfy` isLeft)
      saying "unsat\n(error \"no model\")\n" >>= (`shouldSatisfy` isLeft)
    it "has no counterexample in a sat without its values" do
      saying "sat\nunsupported ; get-value\n" >>= (`shouldSatisfy` isLeft)
      saying "sat\n(error \"no value\" here)\n" >>= (`shouldSatisfy` isLeft)
      saying "sat\n" >>= (`shouldSatisfy` isLeft)
    it "may be refuted by a sat with its values" do
      let sat = "sat\n((|l4.defined| true) (|l4.goal| false))\n"
      saying sat `shouldReturn` Right sat
  it "gives the two questions one limit between them" do
    asked <- newIORef []
    let slow = restating Solver { solverName = "stub", solverVersion = "", solverRun = \s _ -> modifyIORef asked (s :) >> pure (Left ("timeout after " <> Text.pack (show s) <> "s")) }
        q = whole <> goal "(= |l4_x| (to_real (to_int |l4_x|)))"
    slow.solverRun 10 q `shouldReturn` Left "timeout after 10s"
    slow.solverRun 3 q `shouldReturn` Left "timeout after 3s"
    slow.solverRun 2 q `shouldReturn` Left "timeout after 2s"
    slow.solverRun 1 q `shouldReturn` Left "timeout after 1s"
    -- (the stub answers at once, so nothing has gone from the ten seconds.) A
    -- question takes a second at least, so there are never more questions than seconds
    (reverse <$> readIORef asked) `shouldReturn` [2, 2, 10] <> [1, 1, 3] <> [1, 2] <> [1]
  it "compares two choices between values of the file's own type" do
    let q = choice <> "(declare-const |l4_b| Bool)\n" <> goal "(= (ite |l4_b| |l4_c| |red|) (ite |l4_b| |red| |l4_c|))"
    scriptOf q `shouldSatisfy` lacks ["declare-datatypes", "red"]
  it "makes a constant of a function whose arguments have no fields" do
    scriptOf ("(declare-datatypes ((|U| 0)) (((|u|))))\n(declare-fun |f| (|U|) Real)\n(declare-const |l4_u| |U|)\n" <> goal "(< (|f| |l4_u|) 1.0)")
      `shouldSatisfy` lacks ["(l4u0)"]
  it "keeps the line that says which #ASSERT a script is about" do
    scriptOf ("; l4 prove: the negation of the #ASSERT at f.l4:7:1\n" <> whole <> goal "(< |l4_x| 1.0)")
      `shouldSatisfy` Text.isPrefixOf "; l4 prove: the negation of the #ASSERT at f.l4:7:1\n; restated"
  it "refuses what it cannot restate" do
    restateLeft "(declare-datatypes ((T 0)) (((leaf) (node (l T) (r T)))))\n(declare-const t T)\n(assert ((_ is leaf) t))\n(check-sat)"
    restateLeft "(define-fun-rec f ((x Int)) Int (f x))\n(check-sat)"
    restateLeft "(declare-datatypes ((C 0)) (((a) (b))))\n(declare-fun f (C) Int)\n(declare-const c C)\n(assert (= (f c) 1))\n(check-sat)"
  it "gives up on a script that is enormous once unfolded, and does so soon" do
    let step n = "(define-fun f" <> n' <> " ((x Real)) Real (+ (f" <> p <> " (+ x 1.0)) (f" <> p <> " (* x 2.0))))\n"
          where n' = Text.pack (show (n :: Int)); p = Text.pack (show (n - 1))
    restateLeft ("(declare-const x Real)\n(define-fun f0 ((x Real)) Real (* x 3.0))\n" <> Text.concat (map step [1 .. 40])
      <> "(assert (< (f40 x) 0.0))\n(check-sat)")
 where
  has t s = t `Text.isInfixOf` s
  lacks ts s = not (any (`Text.isInfixOf` s) ts)
  notWidened s = either (const True) (const False) (widened s) `shouldBe` True
  restateLeft s = either (const True) (const False) (restate s) `shouldBe` True

-- | What a solver says to the everyday question, the wider one and the whole one.
byForm :: Either Text Text -> Either Text Text -> Either Text Text -> Solver
byForm everyday wider asked = restating Solver
  { solverName = "stub", solverVersion = ""
  , solverRun = \_ s -> pure if
      | "; widened" `Text.isInfixOf` s -> wider
      | "asked only of everyday values" `Text.isInfixOf` s -> everyday
      | otherwise -> asked }

scriptOf :: Text -> Text
scriptOf s = either (error . Text.unpack) (.rsScript) (restate s)

replyTo :: Text -> Text -> Either Text Text
replyTo s r = restate s >>= \x -> x.rsReply r

whole, record, choice :: Text
whole = "(declare-const |l4_x| Real)\n"
record = "(declare-datatypes ((|R| 0)) (((|mk r| (|day I| Int) (|share| Real)))))\n\
  \(define-fun |day of| ((r |R|)) Real (to_real (|day I| r)))\n(declare-const |l4_r| |R|)\n"
choice = "(declare-datatypes ((|C| 0)) (((|red|) (|amber| (|how long| Real)) (|green|))))\n(declare-const |l4_c| |C|)\n"

goal :: Text -> Text
goal g = "(define-fun |l4.goal| () Bool " <> g <> ")\n(define-fun |l4.defined| () Bool true)\n\
  \(assert (not (and |l4.defined| |l4.goal|)))\n(check-sat)\n(get-value ("
  <> Text.intercalate " " [ n | n <- ["|l4_x|", "|l4_r|", "|l4_c|"], n `Text.isInfixOf` g ] <> " |l4.defined| |l4.goal|))\n"
