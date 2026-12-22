{-# LANGUAGE OverloadedRecordDot #-}
{-# LANGUAGE OverloadedStrings #-}

-- | How a #TRACE scales when an event is many windows late.
--
-- A rule after LEST counts from the deadline that was missed, so an event many
-- windows late is handed down one layer per window it is past
-- ('L4.EvaluateLazy.Machine', the Contract5 expiry NOTE). Two things made that
-- walk expensive, and both are pinned here with a time limit.
--
-- A rule that names itself on both sides of a RAND or ROR, @x RAND x@, doubled
-- at every layer: 2^30 copies of x at the last layer of the first case below,
-- where @main@, which started the LEST at the late event, answered in 0.02 s.
-- Both operands read the same events from the same moment, so the machine now
-- evaluates such an operand once ('L4.EvaluateLazy.Machine.sameRule').
--
-- And every layer of the walk left a mark behind that lived until the
-- evaluation ended: 203 MB for one event a million windows late, against
-- 46 MB on @main@. Only a stalled hand-off is marked now, and a mark goes when
-- its event copy does. Memory is not asserted here; the time limit is.
module LateEventScaleSpec
  ( spec
    -- * The contracts, which "OperandMemoSpec" evaluates again with and without the memo
  , computedArguments
  , HelperDeclaration (..)
  , counterPair
  , declaredHelperPair
  , guardedArguments
  , guardedPair
  , keptApartLets
  , monthlyPair
  , threeRules
  , unreadArguments
  ) where

import Control.DeepSeq (force)
import Control.Exception (AllocationLimitExceeded (..), evaluate, try)
import Data.Foldable (for_)
import Data.Int (Int64)
import Data.Ratio (denominator, numerator, (%))
import Data.Text (Text)
import qualified Data.Text as Text
import Data.Time (UTCTime (..), fromGregorian, secondsToDiffTime)
import System.Mem (disableAllocationLimit, enableAllocationLimit, setAllocationCounter)
import System.Timeout (timeout)
import Test.Hspec

import L4.API (l4Eval)
import L4.API.VirtualFS (checkWithImports, vfsFromList)
import L4.Evaluate.Operators (BinOp (..))
import L4.EvaluateLazy (execEvalModuleWithEnv, prettyEvalDirectiveResult, resolveEvalConfig)
import L4.EvaluateLazy.Machine (arithmetic, emptyEnvironment)
import L4.Import.Resolution (TypeCheckWithDepsResult (..))
import L4.TracePolicy (apiDefaultPolicy)

-- | Seconds each case may take. Each runs in well under one with the fix.
budgetSeconds :: Int
budgetSeconds = 20

-- | Bytes a case may allocate. This is the bound the cases that count the
-- answer's obligations hold to besides the time limit: it does not depend on
-- how busy the machine is, and a run that doubles at every window passes it
-- long before the time limit at the window counts used here.
allocationBytes :: Int64
allocationBytes = 2 * 1024 * 1024 * 1024

-- | A module with one rule @x@ and one #TRACE of it.
traced :: Text -> [Text] -> Text
traced rule events = Text.unlines $
  [ "DECLARE Person IS ONE OF Alice, Bob"
  , "DECLARE Action IS ONE OF tick"
  , ""
  , "GIVETH A DEONTIC Person Action"
  , "`x` MEANS"
  , "  " <> rule
  , ""
  , "#TRACE `x` AT 0 WITH"
  ] <> map ("  " <>) events

tick :: Text -> Text
tick at = "PARTY Alice DOES tick AT " <> at

-- | Evaluate within the budget, failing the test if it runs past it.
evalWithin :: Text -> IO Text
evalWithin src = do
  r <- timeout (budgetSeconds * 1000000) (l4Eval src >>= evaluate . force)
  case r of
    Nothing -> expectationFailure ("did not finish in " <> show budgetSeconds <> " s") >> pure ""
    Just out -> pure out

-- | Evaluate within the time budget and the allocation bound, failing the test
-- if it runs past either.
evalBounded :: Text -> IO Text
evalBounded src = do
  setAllocationCounter allocationBytes
  enableAllocationLimit
  r <- try (timeout (budgetSeconds * 1000000) (l4Eval src >>= evaluate . force))
  disableAllocationLimit
  case r of
    Left AllocationLimitExceeded ->
      expectationFailure ("allocated more than " <> show allocationBytes <> " bytes") >> pure ""
    Right Nothing ->
      expectationFailure ("did not finish in " <> show budgetSeconds <> " s") >> pure ""
    Right (Just out) -> pure out

spec :: Spec
spec = describe "a #TRACE whose event is many windows late" $ do
  it "walks x RAND x under HENCE and LEST once per window, not twice" $ do
    out <- evalWithin $ traced "PARTY Alice MUST tick WITHIN 1 HENCE (`x` RAND `x`) LEST (`x` RAND `x`)"
      [tick "0", tick "30"]
    out `shouldSatisfy` Text.isInfixOf "\"success\":true"
    -- one obligation is left, due at 31: the copies of x are one rule
    Text.count "MUST tick" out `shouldBe` 1

  it "walks x RAND x under HENCE with LEST x across 14 events" $ do
    out <- evalWithin $ traced "PARTY Alice MUST tick WITHIN 1 HENCE (`x` RAND `x`) LEST `x`"
      [tick (Text.pack (show (10 * i :: Int))) | i <- [0 .. 13]]
    out `shouldSatisfy` Text.isInfixOf "\"success\":true"
    Text.count "MUST tick" out `shouldBe` 1

  it "walks x ROR x under a MAY's HENCE and LEST" $ do
    out <- evalWithin $ traced "PARTY Alice MAY tick WITHIN 1 HENCE (`x` ROR `x`) LEST (`x` ROR `x`)"
      [tick "0", tick "10", tick "20", tick "30"]
    out `shouldSatisfy` Text.isInfixOf "\"success\":true"
    Text.count "MAY tick" out `shouldBe` 1

  it "walks a million windows to the one the event is in" $ do
    out <- evalWithin $ traced "PARTY Alice MUST tick WITHIN 1 LEST `x`"
      [tick "1000000.5"]
    out `shouldSatisfy` Text.isInfixOf "FULFILLED"

  -- The same rule reached another way than by its own name on both sides, so
  -- that 'sameRule' does not see it: the memo of applied operands does
  -- (NOTE [Applying RAND and ROR operands once] in 'L4.EvaluateLazy.Machine').
  -- Before it, the first case took over 60 s and 8.6 GB, and the second, at
  -- WAITUNTIL 20, 46 s and 1.3 GB.
  it "walks x RAND (a second name for x) once per window" $ do
    out <- evalWithin $ Text.unlines
      [ "DECLARE Person IS ONE OF Alice, Bob"
      , "DECLARE Action IS ONE OF tick"
      , ""
      , "GIVETH A DEONTIC Person Action"
      , "`x` MEANS"
      , "  PARTY Alice MUST tick WITHIN 1 HENCE (`x` RAND `the same rule`) LEST (`x` RAND `the same rule`)"
      , ""
      , "GIVETH A DEONTIC Person Action"
      , "`the same rule` MEANS `x`"
      , ""
      , "#TRACE `x` AT 0 WITH"
      , "  " <> tick "0"
      , "  " <> tick "30"
      ]
    out `shouldSatisfy` Text.isInfixOf "\"success\":true"
    -- one obligation is left: both operands are the same rule at each window
    Text.count "MUST tick" out `shouldBe` 1

  it "walks two rules that name each other once per window" $ do
    out <- evalWithin $ Text.unlines
      [ "DECLARE Person IS ONE OF Alice, Bob"
      , "DECLARE Action IS ONE OF act"
      , ""
      , "GIVETH A DEONTIC Person Action"
      , "`x` MEANS PARTY Alice MUST act WITHIN 1 LEST (`x` RAND `y`)"
      , ""
      , "GIVETH A DEONTIC Person Action"
      , "`y` MEANS PARTY Bob MUST act WITHIN 1 LEST (`x` RAND `y`)"
      , ""
      , "#TRACE `x` AT 0 WITH"
      , "  WAITUNTIL 40"
      ]
    out `shouldSatisfy` Text.isInfixOf "\"success\":true"
    -- two obligations are left, x and y from the last deadline, as on main;
    -- without sharing the copies of them, 2^39
    Text.count "MUST act" out `shouldBe` 2

  it "walks two parameterised rules that name each other once per window" $ do
    out <- evalWithin $ Text.unlines
      [ "DECLARE Person IS ONE OF Alice, Bob"
      , "DECLARE Action IS ONE OF act"
      , ""
      , "GIVEN n IS A NUMBER"
      , "GIVETH A DEONTIC Person Action"
      , "`x` n MEANS PARTY Alice MUST act WITHIN n LEST (`x` n ROR `y` n)"
      , ""
      , "GIVEN n IS A NUMBER"
      , "GIVETH A DEONTIC Person Action"
      , "`y` n MEANS PARTY Bob MUST act WITHIN n LEST (`x` n ROR `y` n)"
      , ""
      , "#TRACE `x` 1 AT 0 WITH"
      , "  WAITUNTIL 40"
      ]
    out `shouldSatisfy` Text.isInfixOf "\"success\":true"
    Text.count "MUST act" out `shouldBe` 2

  -- A rule that passes an argument it computes, @n + 1@, to the next one. Each
  -- application of such a rule makes a new thunk for @n + 1@, so the memo of
  -- applied operands can key it only by the value it reads from the numbers
  -- it is made of (NOTE [Applying RAND and ROR operands once] in
  -- 'L4.EvaluateLazy.Machine'). Without that, the window an event is past
  -- doubled the work: 16 windows took over 60 s.
  it "walks two rules that pass a computed argument to each other, 16 windows" $ do
    out <- evalBounded $ Text.unlines
      [ "DECLARE Person IS ONE OF Alice, Bob"
      , "DECLARE Action IS ONE OF act"
      , ""
      , "GIVEN n IS A NUMBER"
      , "GIVETH A DEONTIC Person Action"
      , "`x` n MEANS PARTY Alice MUST act WITHIN 1 LEST (`x` (n + 1) RAND `y` (n + 1))"
      , ""
      , "GIVEN n IS A NUMBER"
      , "GIVETH A DEONTIC Person Action"
      , "`y` n MEANS PARTY Bob MUST act WITHIN 1 LEST (`x` (n + 1) RAND `y` (n + 1))"
      , ""
      , "#TRACE `x` 1 AT 0 WITH"
      , "  WAITUNTIL 16"
      ]
    out `shouldSatisfy` Text.isInfixOf "\"success\":true"
    -- x and y from the last deadline, one copy of each
    Text.count "MUST act" out `shouldBe` 2

  -- An argument that a rule passes on and never reads must not cost what
  -- reading it would. The key of @n * n@ is the number it comes to, and the
  -- square of the square of 3 has twice the digits of the one before it, 2^31
  -- digits at the 31st window: that took 46 s and 2.6 GB. A number the key
  -- works out is of at most 'maximumNumberBits' bits, and a larger one is
  -- read as the expression it is.
  it "walks two rules that pass the square of an argument nobody reads, 31 windows" $ do
    out <- evalBounded $ Text.unlines
      [ "DECLARE Person IS ONE OF Alice, Bob"
      , "DECLARE Action IS ONE OF act"
      , ""
      , "GIVEN n IS A NUMBER"
      , "GIVETH A DEONTIC Person Action"
      , "`x` n MEANS PARTY Alice MUST act WITHIN 1 LEST (`x` (n * n) RAND `y` (n * n))"
      , ""
      , "GIVEN n IS A NUMBER"
      , "GIVETH A DEONTIC Person Action"
      , "`y` n MEANS PARTY Bob MUST act WITHIN 1 LEST (`x` (n * n) RAND `y` (n * n))"
      , ""
      , "#TRACE `x` 3 AT 0 WITH"
      , "  WAITUNTIL 31"
      ]
    out `shouldSatisfy` Text.isInfixOf "\"success\":true"
    Text.count "MUST act" out `shouldBe` 2

  -- A rule that reads its argument before the memo keys it, as an end-of-term
  -- guard does, has evaluated it to a new value by then, at each window. The
  -- memo keys such a value by what it is made of and not by the object, so
  -- that the guard does not change how many applications there are: at 6, 8
  -- and 10 windows the pair below left 32, 128 and 512 obligations, and
  -- without the guard 2.
  describe "a rule that reads its argument before the memo keys it" $
    for_ guardedArguments \ (label, imports, declarations, parameterType, guard, next, first) ->
      it ("walks two rules that each read " <> label <> " and pass it on, 12 windows") $ do
        out <- evalBounded (guardedPair imports declarations parameterType guard next first 12)
        out `shouldSatisfy` Text.isInfixOf "\"success\":true"
        Text.count "MUST act" out `shouldBe` 2

  -- The same shape in a contract: a contractor's monthly report and a client's
  -- confirmation of it, each continuing with both of the next month's. The
  -- report arrives 14 months after it was due, which performs the contractor's
  -- duty of that month and leaves the client's confirmation of it.
  it "walks a monthly report and confirmation 14 months late" $ do
    out <- evalBounded $ Text.unlines
      [ "DECLARE Person IS ONE OF Contractor, Client"
      , "DECLARE Action IS ONE OF report, confirm"
      , ""
      , "GIVEN month IS A NUMBER"
      , "GIVETH A DEONTIC Person Action"
      , "`monthly report` month MEANS PARTY Contractor MUST report WITHIN 30 LEST (`monthly report` (month + 1) RAND `monthly confirmation` (month + 1))"
      , ""
      , "GIVEN month IS A NUMBER"
      , "GIVETH A DEONTIC Person Action"
      , "`monthly confirmation` month MEANS PARTY Client MUST confirm WITHIN 30 LEST (`monthly report` (month + 1) RAND `monthly confirmation` (month + 1))"
      , ""
      , "#TRACE `monthly report` 1 AT 0 WITH"
      , "  PARTY Contractor DOES report AT 450"
      ]
    out `shouldSatisfy` Text.isInfixOf "\"success\":true"
    Text.count "MUST confirm" out `shouldBe` 1
    Text.count "MUST report" out `shouldBe` 0

  -- The same contract, whose argument is a record that a function works out
  -- and which only the report reads, to stop at the end of the term. The
  -- report's check read the argument before the memo keyed the report, and
  -- the confirmation, which reads nothing, was keyed by the call that makes
  -- it, so the two were keyed apart at each window: a report 12 months late
  -- left the client's confirmation 2,048 times, and 16 and 20 months late ran
  -- for seconds and for minutes. The arguments of an operand's call are keyed
  -- when the call is made ('L4.EvaluateLazy.Machine.keyOperandArguments').
  describe "a monthly report that reads its argument and a confirmation that does not" $ do
    it "leaves one confirmation after a report 12 months late, the argument a record a function returns" $ do
      out <- evalBounded (periodContract ["PARTY Contractor DOES report AT 390"])
      out `shouldSatisfy` Text.isInfixOf "\"success\":true"
      Text.count "MUST confirm" out `shouldBe` 1
      Text.count "MUST report" out `shouldBe` 0

    it "is fulfilled by a late confirmation and a late report, 16 months late" $ do
      out <- evalBounded (periodContract ["PARTY Client DOES confirm AT 510", "PARTY Contractor DOES report AT 510"])
      out `shouldSatisfy` Text.isInfixOf "\"success\":true"
      out `shouldSatisfy` Text.isInfixOf "FULFILLED"
      Text.count "MUST" out `shouldBe` 0

    for_ guardedArguments \ (label, imports, declarations, parameterType, guard, next, first) ->
      it ("walks them with " <> label <> " in place of the record, 12 months late") $ do
        out <- evalBounded (readerAndNonReaderPair imports declarations parameterType guard next first 12)
        out `shouldSatisfy` Text.isInfixOf "\"success\":true"
        Text.count "MUST confirm" out `shouldBe` 1
        Text.count "MUST report" out `shouldBe` 0

    -- The operands written as names that a WHERE declares: each operand is
    -- evaluated through the name's thunk, not as the rule's own call.
    it "leaves one confirmation after a report 12 months late, the operands named in a WHERE" $ do
      out <- evalBounded (periodContractNamed False ["PARTY Contractor DOES report AT 390"])
      out `shouldSatisfy` Text.isInfixOf "\"success\":true"
      Text.count "MUST confirm" out `shouldBe` 1
      Text.count "MUST report" out `shouldBe` 0

    -- the same, with one name declared as another: two thunks stand between the
    -- compound and the rule's call
    it "leaves one confirmation after a report 12 months late, an operand named in a WHERE by a second name" $ do
      let src = Text.replace "    r MEANS `monthly report`" "    r MEANS s\n    s MEANS `monthly report`" $
            periodContractNamed False ["PARTY Contractor DOES report AT 390"]
      Text.count "r MEANS s\n" src `shouldBe` 2
      out <- evalBounded src
      out `shouldSatisfy` Text.isInfixOf "\"success\":true"
      Text.count "MUST confirm" out `shouldBe` 1

    -- the same, with the names declared by a LET in front of the compound
    it "leaves one confirmation after a report 12 months late, the operands named in a LET" $ do
      out <- evalBounded (periodContractNamed True ["PARTY Contractor DOES report AT 390"])
      out `shouldSatisfy` Text.isInfixOf "\"success\":true"
      Text.count "MUST confirm" out `shouldBe` 1
      Text.count "MUST report" out `shouldBe` 0

  -- The arguments of an operand's call are keyed twice: by what they are before
  -- the rule's body reads them, and by what they are after. Two rules that pass
  -- a value with different first keys, or an argument that is too deep to be
  -- read as a shape, are joined by the second key only when both rules have
  -- evaluated it, and, for a record, every field that they write in different
  -- shapes.
  describe "two rules that each read an argument they are passed written differently" $ do
    it "joins a record worked out by one helper and by another, 12 months late" $ do
      out <- evalBounded twoPeriodHelpers
      out `shouldSatisfy` Text.isInfixOf "\"success\":true"
      Text.count "MUST confirm" out `shouldBe` 1
      Text.count "MUST report" out `shouldBe` 0

    it "joins a number passed as a call of a function and as a sum, 12 windows" $ do
      out <- evalBounded bumpAndSum
      out `shouldSatisfy` Text.isInfixOf "\"success\":true"
      Text.count "MUST act" out `shouldBe` 2

    -- A known cost, recorded so that a change in it is seen: not behaviour that
    -- is wanted. The two helpers write the next month in different shapes, and
    -- each rule checks only the year, so neither has evaluated the month, and
    -- the confirmation is listed many times, where one would do. The count
    -- doubles with each month (32, 64, 128, 256 and 512 at 6 to 10 months
    -- late, and 1,024 at 11) and is 1,025 at 12, where it allocates 0.5 GB, so
    -- it is pinned at 7 months, which allocates 57 MB in an @l4 run@, under
    -- 100 MB. When the count falls, change it here and in
    -- specs/as-built/eval-breach.md.
    it "records a known cost, not wanted behaviour: two helpers whose month neither rule reads leave 64 confirmations 7 months late, where 1 would do" $ do
      out <- evalBounded twoPeriodHelpersYearOnly
      out `shouldSatisfy` Text.isInfixOf "\"success\":true"
      Text.count "MUST confirm" out `shouldBe` 64
      Text.count "MUST report" out `shouldBe` 0

    it "joins a nested argument that both read, 12 windows" $ do
      out <- evalBounded $ guardedPair [] [] "NUMBER" "n GREATER THAN 100000"
        (Text.intercalate " + " ("n" : replicate 30 "0" <> ["1"])) "1" 12
      out `shouldSatisfy` Text.isInfixOf "\"success\":true"
      Text.count "MUST act" out `shouldBe` 2

  -- Rules that pass the next window an argument they compute, of each kind a
  -- contract passes: a date and a number of days, a field of a record, a
  -- record built from the previous one, a call, an IF, a CONSIDER. Each
  -- application of such a rule makes a new thunk for the argument, so the memo
  -- of applied operands keys it by what the argument is made of and what
  -- those parts denote (NOTE [Keying an expression by its shape] in
  -- 'L4.EvaluateLazy.Machine'). Without that, the window an event is past
  -- doubled the work: at 12 windows the pair below left 2,048 obligations and
  -- ran for 12 s and 3.9 GB.
  describe "a rule that passes the next window an argument it computes" $
    for_ computedArguments \ (label, imports, declarations, parameterType, next, first) -> do
      it ("walks two rules that pass " <> label <> " to each other, 12 windows") $ do
        out <- evalBounded (counterPair imports declarations parameterType next first 12)
        out `shouldSatisfy` Text.isInfixOf "\"success\":true"
        Text.count "MUST act" out `shouldBe` 2

      it ("walks a monthly report and confirmation that pass " <> label <> ", 14 months late") $ do
        out <- evalBounded (monthlyPair imports declarations parameterType next first 14)
        out `shouldSatisfy` Text.isInfixOf "\"success\":true"
        Text.count "MUST confirm" out `shouldBe` 1
        Text.count "MUST report" out `shouldBe` 0

  -- A function that a rule's own WHERE or LET declares is made again at every
  -- application of the rule, and the argument @bump n@ names it. The key of an
  -- argument is that of the function, which is what it is made of and the keys
  -- of the names it captures, not the object each application makes: by
  -- the object, every window would be a new entry and the two rules would
  -- leave 32, 128 and 512 obligations at 6, 8 and 10 windows. A function that
  -- calls itself is keyed the same way, by a way back to itself.
  describe "a rule whose own body declares the function that makes the next window's argument" $
    for_ [ (ByWhere, "WHERE declares it"), (ByLet, "LET declares it"), (ByRecursiveWhere, "WHERE declares it and it calls itself")
         , (ByMutualWhere, "WHERE declares it and another that calls it") ] \ (declaration, label) ->
      for_ [6, 8, 10] \ windows ->
        it ("walks two rules whose " <> label <> ", " <> show windows <> " windows") $ do
          out <- evalBounded (declaredHelperPair declaration windows)
          out `shouldSatisfy` Text.isInfixOf "\"success\":true"
          Text.count "MUST act" out `shouldBe` 2

  -- A helper whose body is a long chain of IFs, 30 deep where an argument is
  -- read 24 deep, is read the same way: it is keyed by its object when it is
  -- not, and the two rules leave 32, 128 and 512 obligations at 6, 8 and 10
  -- windows.
  describe "a rule whose own WHERE declares a helper with a deep body" $
    for_ [6, 8, 10] \ windows ->
      it ("walks two rules whose helper is a chain of 30 IFs, " <> show windows <> " windows") $ do
        out <- evalBounded (deepHelperPair 30 windows)
        out `shouldSatisfy` Text.isInfixOf "\"success\":true"
        Text.count "MUST act" out `shouldBe` 2

  -- A top-level function that is met only inside the body of a helper is read
  -- again at each window unless its key is kept. Here 70 of them are, more
  -- than the 64 functions one request may read, and the helper's body names
  -- all of them: when the key of such a function is not kept, every window
  -- reads 64 bodies again, 5.8 GB allocated at 1,000 windows against 1.3.
  it "walks two rules whose helper calls 70 library functions, 1,000 windows" $ do
    out <- evalBounded (libraryHelperPair 70 8 1000)
    out `shouldSatisfy` Text.isInfixOf "\"success\":true"
    Text.count "MUST act" out `shouldBe` 2

  -- A constant that leads back to the function it is read in has a key that
  -- is not kept ('L4.EvaluateLazy.Machine', NOTE [Keying a function]), so it
  -- is worked out once in a request, not once for every place it is named.
  -- Here each constant is a balanced sum of copies of the next and of @f 1@,
  -- and each of the 7 levels multiplies the places by the width: when every
  -- place was worked out again, a width of 12 took 4.2 s, 16 took 22 s and 20
  -- took more than 60 s.
  describe "a function whose body names a tower of constants that each lead back to it" $
    for_ [12, 16, 20] \ width ->
      it ("answers r f RAND r g, " <> show width <> " wide, 7 levels") $ do
        out <- evalBounded (fanPair width 7)
        out `shouldSatisfy` Text.isInfixOf "\"success\":true"
        out `shouldSatisfy` Text.isInfixOf "BREACHED"

  -- The same, for a helper that a rule's own WHERE declares, which the request
  -- reads at every window: 8.6 s at 6 windows and 16 s at 10.
  describe "a rule whose own WHERE declares a helper that names a tower of constants that lead back to it" $
    for_ [6, 10] \ windows ->
      it ("walks two rules whose helper names a tower 12 wide, " <> show windows <> " windows") $ do
        out <- evalBounded (fanHelperPair 12 6 windows)
        out `shouldSatisfy` Text.isInfixOf "\"success\":true"
        Text.count "MUST act" out `shouldBe` 2

  -- Working out a key evaluates nothing: the argument below is passed on and
  -- named in the rule's text, so the memo keys it, but the rule never reads
  -- it, so evaluating it would raise an error or never end.
  describe "a key for an argument that is never read" $
    for_ unreadArguments \ (label, declarations, parameterType, argument, first) ->
      it ("is made without evaluating " <> label) $ do
        out <- evalBounded $ Text.unlines $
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
          , "  WAITUNTIL 12"
          ]
        out `shouldSatisfy` Text.isInfixOf "\"success\":true"
        Text.count "MUST act" out `shouldBe` 2

  -- A false hit is a wrong verdict. The two arguments below are made of the
  -- same operations on the same numbers in a different order, so they are
  -- different values and must not share an entry: x's window closes at 0.5, so
  -- y 1 is due at 1.5 and y 2 at 2.5, and Bob acts at 1.7, so y 1 is breached.
  -- The one that is breached is the second operand, so an entry shared with
  -- the first would give y 2 twice and no breach.
  it "keeps two arguments made of the same parts in a different order apart" $ do
    out <- evalBounded $ Text.unlines
      [ "DECLARE Person IS ONE OF Alice, Bob"
      , "DECLARE Action IS ONE OF act"
      , ""
      , "GIVEN n IS A NUMBER"
      , "GIVETH A DEONTIC Person Action"
      , "`y` n MEANS PARTY Bob MUST act WITHIN n"
      , ""
      , "GIVEN n IS A NUMBER"
      , "GIVETH A DEONTIC Person Action"
      , "`x` n MEANS"
      , "  PARTY Alice MUST act WITHIN 0.5"
      , "  LEST (`y` (IF n GREATER THAN 0 THEN 2 ELSE 1)"
      , "        RAND `y` (IF n GREATER THAN 0 THEN 1 ELSE 2))"
      , ""
      , "#TRACE `x` 1 AT 0 WITH"
      , "  PARTY Bob DOES act AT 1.7"
      ]
    out `shouldSatisfy` Text.isInfixOf "\"success\":true"
    out `shouldSatisfy` Text.isInfixOf "DEONTIC BREACHED"
    out `shouldSatisfy` Text.isInfixOf "which was at\\n    1.5"

  -- The same shape, the same operations, but the name in it denotes a
  -- different value each time: the arguments are told apart by what the name
  -- denotes, not by the name.
  it "keeps two arguments made of the same operations on different values apart" $ do
    out <- evalBounded $ Text.unlines
      [ "DECLARE Person IS ONE OF Alice, Bob"
      , "DECLARE Action IS ONE OF act"
      , ""
      , "GIVEN n IS A NUMBER"
      , "GIVETH A DEONTIC Person Action"
      , "`y` n MEANS PARTY Bob MUST act WITHIN n"
      , ""
      , "GIVEN a IS A NUMBER"
      , "      b IS A NUMBER"
      , "GIVETH A DEONTIC Person Action"
      , "`x` a b MEANS"
      , "  PARTY Alice MUST act WITHIN 0.5"
      , "  LEST (`y` (IF b GREATER THAN 0 THEN b ELSE a)"
      , "        RAND `y` (IF a GREATER THAN 0 THEN a ELSE b))"
      , ""
      , "#TRACE `x` 1 2 AT 0 WITH"
      , "  PARTY Bob DOES act AT 1.7"
      ]
    out `shouldSatisfy` Text.isInfixOf "\"success\":true"
    out `shouldSatisfy` Text.isInfixOf "DEONTIC BREACHED"
    out `shouldSatisfy` Text.isInfixOf "which was at\\n    1.5"

  -- Arguments written as a LET or a WHERE are told by what they declare and
  -- what their body names. In each pair below the first operand is the one
  -- that does not breach and the second is due at 1.5, where Bob acts at 1.7,
  -- so an entry shared by the two would give no breach.
  describe "two LETs that must not share an entry" $
    for_ keptApartLets \ (label, firstArgument, secondArgument) ->
      it ("keeps apart " <> label) $ do
        out <- evalBounded $ Text.unlines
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
          , "  LEST (`y` (" <> firstArgument <> ")"
          , "        RAND `y` (" <> secondArgument <> "))"
          , ""
          , "#TRACE `x` AT 0 WITH"
          , "  PARTY Bob DOES act AT 1.7"
          ]
        out `shouldSatisfy` Text.isInfixOf "\"success\":true"
        out `shouldSatisfy` Text.isInfixOf "DEONTIC BREACHED"
        out `shouldSatisfy` Text.isInfixOf "which was at\\n    1.5"

  -- Arguments that are made of the same operations in the same order but read
  -- a different field, name a record's fields in a different order, or match a
  -- different constructor, come to different values, and are told apart by the
  -- field, the order the constructor takes its fields in, and the constructor
  -- the pattern names. In each pair the first operand does not breach and the
  -- second is due at 1.5, where Bob acts at 1.7.
  --
  -- A title that starts "(control)" is for a pair that the key tells apart
  -- whether or not the feature it sits beside is in place, so it passes
  -- without it: it shows that something else keeps the two apart. The
  -- field of a record read by a name is pinned in "OperandMemoSpec", where the
  -- field is a function parameter.
  describe "arguments of other shapes that must not share an entry" $
    for_ keptApartOthers \ (label, declarations, firstArgument, secondArgument) ->
      it ("(control) keeps apart " <> label) $ do
        out <- evalBounded (keptApartModule declarations firstArgument secondArgument)
        out `shouldSatisfy` Text.isInfixOf "\"success\":true"
        out `shouldSatisfy` Text.isInfixOf "DEONTIC BREACHED"
        out `shouldSatisfy` Text.isInfixOf "which was at\\n    1.5"

  -- The same record named in a different order is one value, so its two
  -- applications are one: the evaluator puts the fields in the order the
  -- constructor takes them and drops the names.
  it "shares two arguments that name a record's fields in a different order" $ do
    out <- evalBounded $ Text.unlines
      [ "DECLARE Person IS ONE OF Alice, Bob"
      , "DECLARE Action IS ONE OF act"
      , "DECLARE Pair HAS first IS A NUMBER"
      , "                 second IS A NUMBER"
      , ""
      , "DECIDE p IS Pair WITH first IS 1, second IS 2"
      , "DECIDE q IS Pair WITH second IS 2, first IS 1"
      , ""
      , "GIVEN n IS A NUMBER"
      , "GIVETH A DEONTIC Person Action"
      , "`y` n MEANS PARTY Bob MUST act WITHIN n + 10"
      , ""
      , "GIVETH A DEONTIC Person Action"
      , "`x` MEANS PARTY Alice MUST act WITHIN 1 LEST (`y` (p's first) RAND `y` (q's first))"
      , ""
      , "#TRACE `x` AT 0 WITH"
      , "  WAITUNTIL 1.5"
      ]
    out `shouldSatisfy` Text.isInfixOf "\"success\":true"
    Text.count "MUST act" out `shouldBe` 1

  -- A record that something has already read is keyed by what it is made of,
  -- as the expression that builds it is, so the two are one entry: the #EVAL
  -- reads @p@, and @y p@ and @y@ of the record written out are then the same
  -- application. Keyed by the object, the first would be told apart from the
  -- second and two obligations left.
  it "shares an entry between a record already read and the expression that builds it" $ do
    out <- evalBounded $ Text.unlines
      [ "DECLARE Person IS ONE OF Alice, Bob"
      , "DECLARE Action IS ONE OF act"
      , "DECLARE St HAS idx IS A NUMBER, tag IS A STRING"
      , ""
      , "DECIDE p IS St WITH idx IS 2 + 3, tag IS \"a\""
      , ""
      , "GIVEN s IS A St"
      , "GIVETH A DEONTIC Person Action"
      , "`y` s MEANS PARTY Bob MUST act WITHIN s's idx + 10"
      , ""
      , "GIVETH A DEONTIC Person Action"
      , "`x` MEANS PARTY Alice MUST act WITHIN 1 LEST (`y` p RAND `y` (St WITH idx IS 5, tag IS \"a\"))"
      , ""
      , "#EVAL p's idx"
      , ""
      , "#TRACE `x` AT 0 WITH"
      , "  WAITUNTIL 1.5"
      ]
    out `shouldSatisfy` Text.isInfixOf "\"success\":true"
    Text.count "MUST act" out `shouldBe` 1

  -- The same, when the field is worked out: the record @p@ is read, so its
  -- field is the number 5, and @q@, written the same way and not read, is
  -- keyed as the sum it is made of. The sum has the key of the number it comes
  -- to, so the two are one entry. Keyed as a sum, the second would be told
  -- apart from the first and two obligations left.
  it "shares an entry between a record already read and one built from arithmetic that is not" $ do
    out <- evalBounded $ Text.unlines
      [ "DECLARE Person IS ONE OF Alice, Bob"
      , "DECLARE Action IS ONE OF act"
      , "DECLARE St HAS idx IS A NUMBER, tag IS A STRING"
      , ""
      , "DECIDE p IS St WITH idx IS 2 + 3, tag IS \"a\""
      , "DECIDE q IS St WITH idx IS 2 + 3, tag IS \"a\""
      , ""
      , "GIVEN s IS A St"
      , "GIVETH A DEONTIC Person Action"
      , "`y` s MEANS PARTY Bob MUST act WITHIN s's idx + 10"
      , ""
      , "GIVETH A DEONTIC Person Action"
      , "`x` MEANS PARTY Alice MUST act WITHIN 1 LEST (`y` p RAND `y` q)"
      , ""
      , "#EVAL p's idx"
      , ""
      , "#TRACE `x` AT 0 WITH"
      , "  WAITUNTIL 1.5"
      ]
    out `shouldSatisfy` Text.isInfixOf "\"success\":true"
    Text.count "MUST act" out `shouldBe` 1

  -- The arithmetic of a key is the evaluator's own ('arithmetic', which
  -- 'runBinOp' computes with), so two arguments that come to the same number
  -- share an entry however they are written, and two that do not never do.
  describe "the number an argument is keyed by" $ do
    for_ arithmeticCases \ (label, expression, result) -> do
      it ("is the number the evaluator computes for " <> label) $ do
        out <- evalBounded (sharedOrNot expression result)
        out `shouldSatisfy` Text.isInfixOf "\"success\":true"
        Text.count "MUST act" out `shouldBe` 1
      -- a control: it passes without the key that works numbers out, because
      -- nothing is shared then either. It is here to show that a number that
      -- is another is kept apart from the one the key works out.
      it ("(control) is not the number the evaluator computes for " <> label <> ", when it is another") $ do
        out <- evalBounded (sharedOrNot expression (result <> " + 0.0001"))
        out `shouldSatisfy` Text.isInfixOf "\"success\":true"
        Text.count "MUST act" out `shouldBe` 2

    -- A sum inside a record that nothing reads is the number it comes to,
    -- worked out as the evaluator works it out, so a record that holds the
    -- sum and one that holds the number are one entry. The control after each
    -- is the same pair with a number that is not the sum's: two entries, which
    -- the key gives whether or not it works a sum out.
    for_ arithmeticCases \ (label, expression, result) -> do
      it ("shares a record built with " <> label <> " with one built with the number it comes to") $ do
        out <- evalBounded (sharedInRecord expression result)
        out `shouldSatisfy` Text.isInfixOf "\"success\":true"
        Text.count "MUST act" out `shouldBe` 1
      it ("(control) keeps a record built with " <> label <> " apart from one built with another number") $ do
        out <- evalBounded (sharedInRecord expression (result <> " + 0.0001"))
        out `shouldSatisfy` Text.isInfixOf "\"success\":true"
        Text.count "MUST act" out `shouldBe` 2

    -- the evaluator against the answers written out here, not against
    -- 'arithmetic', which it computes with
    for_ arithmeticTable \ (label, op, x, y, expected) ->
      it ("is what the evaluator gives for " <> label) $ do
        arithmetic op x y `shouldBe` expected
        let sum' = operandText x <> " " <> opText op <> " " <> operandText y
        case expected of
          Just r -> do
            out <- evalWithin (Text.unlines ["#ASSERT (" <> sum' <> ") EQUALS " <> operandText r])
            out `shouldSatisfy` Text.isInfixOf "\"success\":true"
            out `shouldNotSatisfy` Text.isInfixOf "\"success\":false"
          Nothing -> do
            out <- evalWithin (Text.unlines ["#EVAL " <> sum'])
            out `shouldSatisfy` Text.isInfixOf "\"success\":false"

  -- Three rules that name each other, each starting the other two: the pair
  -- of operands of one window differs from that of the next, so the pairs are
  -- never the same two objects (NOTE [One residual for the same operand
  -- twice]). The residual a window leaves is the operands of its RAND with
  -- every duplicate dropped, so it stays at the three rules whatever the
  -- number of windows. Before, it held a copy for every path through the
  -- windows, 2^19 of them at 20.
  it "walks three rules that name each other, 20 windows, to 3 obligations" $ do
    out <- evalBounded (threeRules 20)
    out `shouldSatisfy` Text.isInfixOf "\"success\":true"
    Text.count "MUST act" out `shouldBe` 3

  it "walks three rules that name each other, 40 windows, to 3 obligations" $ do
    out <- evalBounded (threeRules 40)
    out `shouldSatisfy` Text.isInfixOf "\"success\":true"
    Text.count "MUST act" out `shouldBe` 3

  -- An event reaches both operands of a RAND, so two copies of one rule are
  -- performed or breached together, and keeping one of them changes no
  -- verdict: with the rule written once, reached through a second name, and
  -- written out twice.
  it "gives p RAND p the verdict p gives, however the second p is reached" $ do
    out <- evalBounded $ Text.unlines $
      [ "DECLARE Person IS ONE OF Alice, Bob"
      , "DECLARE Action IS ONE OF pay"
      , ""
      , "GIVETH A DEONTIC Person Action"
      , "p MEANS PARTY Alice MUST pay WITHIN 10 HENCE FULFILLED LEST BREACH BY Alice"
      , ""
      , "GIVETH A DEONTIC Person Action"
      , "`p again` MEANS p"
      , ""
      , "GIVETH A DEONTIC Person Action"
      , "twice MEANS p RAND p"
      , ""
      , "GIVETH A DEONTIC Person Action"
      , "`second name` MEANS p RAND `p again`"
      , ""
      , "GIVETH A DEONTIC Person Action"
      , "`written out` MEANS (PARTY Alice MUST pay WITHIN 10 HENCE FULFILLED LEST BREACH BY Alice) RAND (PARTY Alice MUST pay WITHIN 10 HENCE FULFILLED LEST BREACH BY Alice)"
      , ""
      ] <>
      concat
        [ [ "#TRACE " <> rule <> " AT 0 WITH", "  " <> events, "" ]
        | rule <- ["twice", "`second name`", "`written out`"]
        , events <- ["PARTY Alice DOES pay AT 1", "PARTY Alice DOES pay AT 20"]
        ]
    out `shouldSatisfy` Text.isInfixOf "\"success\":true"
    -- performed in time: FULFILLED, three times; paid late: one breach each
    Text.count "\"FULFILLED\"" out `shouldBe` 3
    Text.count "DEONTIC BREACHED" out `shouldBe` 3

  -- Every call of a function asks whether it is the operand of a RAND or ROR
  -- ('L4.EvaluateLazy.Machine.awaitsOperand'), so the question may not cost more
  -- the deeper the stack is. Each call below leaves the frame of @rest@ on the
  -- stack; looking through all of them at each call took over 45 s at half this
  -- depth. That allocated nothing, so only the time limit shows it.
  it "evaluates a recursion 200,000 calls deep that names its result in a WHERE, with no contract" $ do
    out <- evalWithin $ Text.unlines
      [ "GIVEN n IS A NUMBER"
      , "GIVETH A NUMBER"
      , "`count down` n MEANS IF n AT MOST 0 THEN 7 ELSE rest"
      , "  WHERE rest MEANS `count down` (n - 1)"
      , ""
      , "#EVAL `count down` 200000"
      ]
    out `shouldSatisfy` Text.isInfixOf "\"success\":true"
    out `shouldSatisfy` Text.isInfixOf "\"7\""

  -- Which copy of a repeated object a residual keeps is part of what a user
  -- reads: a RAND keeps the first and a ROR the last, so @(a ROR b) ROR (c ROR a)@
  -- prints Bob, Carol, Alice, and the RAND of the same Alice, Bob, Carol.
  describe "the residual of a compound that names a rule twice" $ do
    let order rule = do
          out <- evalBounded $ Text.unlines
            [ "DECLARE Person IS ONE OF Alice, Bob, Carol"
            , "DECLARE Action IS ONE OF act"
            , ""
            , "GIVETH A DEONTIC Person Action"
            , "a MEANS PARTY Alice MUST act WITHIN 10"
            , ""
            , "GIVETH A DEONTIC Person Action"
            , "b MEANS PARTY Bob MUST act WITHIN 10"
            , ""
            , "GIVETH A DEONTIC Person Action"
            , "c MEANS PARTY Carol MUST act WITHIN 10"
            , ""
            , "GIVETH A DEONTIC Person Action"
            , "r MEANS " <> rule
            , ""
            , "#TRACE r AT 0 WITH"
            , "  WAITUNTIL 1"
            ]
          out `shouldSatisfy` Text.isInfixOf "\"success\":true"
          pure [ Text.length (fst (Text.breakOn ("PARTY " <> p) out)) | p <- ["Alice", "Bob", "Carol"] ]
    it "keeps the last copy under ROR, so that Alice comes after Bob and Carol" $ do
      [alice, bob, carol] <- order "(a ROR b) ROR (c ROR a)"
      (bob, carol, alice) `shouldSatisfy` \ (x, y, z) -> x < y && y < z
    it "keeps the first copy under RAND, so that Alice comes before Bob and Carol" $ do
      [alice, bob, carol] <- order "(a RAND b) RAND (c RAND a)"
      (alice, bob, carol) `shouldSatisfy` \ (x, y, z) -> x < y && y < z

  -- A residual that has dropped a copy of a rule is the contract with that copy
  -- cut out where it stood, and stepping it on with one call of EVALTRACE gave
  -- the same verdict and the same breach as one run in the contracts below,
  -- which is not so of every contract (NOTE [One residual for the same operand
  -- twice]). Rebuilt as a chain nested to the right, the first of them gave
  -- Carol's deadline at 6 when stepped on and Alice's deadline at 4 in one run,
  -- because a tie between breaches with no instant (a declared BREACH) is
  -- decided by position.
  describe "a residual that has dropped a copy of a rule" $
    for_ steppedAgainstOneRun $ \ (contract, why) ->
      it ("is stepped on to the answer of one run: " <> Text.unpack contract <> ", " <> why) $ do
        results <- directiveResults (steppedSource contract)
        case results of
          [_, stepped, oneRun] -> stepped `shouldBe` oneRun
          _ -> expectationFailure ("expected three directive results, got " <> show (length results))

  -- Known differences: these three are stepped on to Alice's deadline at 4 and
  -- run to Carol's at 6, and a residual rebuilt as a chain gave Carol's in both.
  -- The examples pin today's two answers for these three contracts, so that a
  -- change to what any of them gives shows here.
  describe "a residual that has dropped a copy of a rule, known to differ from one run" $
    for_ steppedDiffersFromOneRun $ \ contract ->
      it ("is stepped on to Alice's deadline at 4 and run to Carol's at 6: " <> Text.unpack contract) $ do
        results <- directiveResults (steppedSource contract)
        case results of
          [_, stepped, oneRun] -> (blame stepped, blame oneRun) `shouldBe` (("Alice", "4"), ("Carol", "6"))
          _ -> expectationFailure ("expected three directive results, got " <> show (length results))

-- | Contracts on the rules of 'steppedSource' that name a rule twice, each with
-- where the repeated rule stands. Stepped on after the rest was rebuilt as a
-- chain nested to the right, every one but the last gave a different breach from
-- one run. The last is answered by that chain and not by cutting out the right
-- copy of every RAND.
steppedAgainstOneRun :: [(Text, String)]
steppedAgainstOneRun =
  [ ("((h RAND e) RAND a) RAND a", "a rule ends the left operand and is the right operand")
  , ("z RAND ((z RAND t) RAND (y ROR y))", "a rule is the left operand and starts the right")
  , ("((z RAND z) ROR x) ROR (x ROR y)", "an ROR where a rule ends the left operand and starts the right")
  , ("(z ROR (y ROR x)) ROR y", "an ROR where a rule is in the middle of the left operand and is the right operand")
  , ("((z RAND t) RAND y) RAND z", "a RAND where a rule starts the left operand and is the right operand")
  , ("(z RAND t) RAND (z RAND y)", "a RAND where a rule starts both operands")
  , ("((x ROR z) RAND x) RAND (x RAND y)", "a RAND where a rule ends the left operand and starts the right, and is also inside an ROR on the left")
  ]

-- | Contracts on the rules of 'steppedSource' that are stepped on to a different
-- breach from the one that one run gives, which a residual rebuilt as a chain
-- nested to the right answered as one run does. In each, the breach that is
-- reported is picked by position among a declared BREACH and deadlines missed
-- at 4 and at 6, and cutting out a copy of the repeated rule where it stood
-- leaves the others in positions that the contract as written does not give
-- them. For the first, no cut is exact for every assignment of outcomes to its
-- leaves; for the other two a cut that is, exists, and it is not the one the
-- machine makes (NOTE [One residual for the same operand twice]).
steppedDiffersFromOneRun :: [Text]
steppedDiffersFromOneRun =
  [ "(h ROR (e ROR a)) ROR (y ROR a)"
  , "(h RAND (e RAND a)) RAND (e RAND a)"
  , "(h ROR a) ROR ((h ROR e) ROR a)"
  ]

-- | A module of rules @a@, @e@, @h@, @t@, @x@, @y@ and @z@, of which @e@, @t@
-- and @x@ end in a declared breach, and a contract on them that is stepped
-- after one tick by one call of @EVALTRACE@ with two events, and run once with
-- the same events: the directives are the residual, the stepped answer and the
-- one run.
steppedSource :: Text -> Text
steppedSource contract = Text.unlines $
  [ "DECLARE Person IS ONE OF Alice, Bob, Carol, Dave, Erin"
  , "DECLARE Action IS ONE OF act"
  , ""
  ] <> concatMap rule
  [ ("a", "PARTY Alice MUST act WITHIN 4")
  , ("h", "PARTY Carol MUST act WITHIN 6")
  , ("e", "PARTY Bob MUST act WITHIN 2 LEST BREACH BY Bob")
  , ("x", "PARTY Bob MUST act WITHIN 2 LEST BREACH BY Bob")
  , ("t", "PARTY Alice MUST act WITHIN 6 LEST BREACH BY Alice")
  , ("y", "PARTY Alice MUST act WITHIN 4")
  , ("z", "PARTY Carol MUST act WITHIN 6")
  ] <>
  [ "GIVETH A DEONTIC Person Action"
  , "`after one tick` MEANS EVALTRACE (" <> contract <> ") 0 (LIST WAITUNTIL 1)"
  , ""
  , "#EVAL `after one tick`"
  , ""
  , "#EVAL EVALTRACE `after one tick` 1 (LIST EVENT Dave act 5, EVENT Dave act 7)"
  , ""
  , "#TRACE (" <> contract <> ") AT 0 WITH"
  , "  WAITUNTIL 1"
  , "  PARTY Dave DOES act AT 5"
  , "  PARTY Dave DOES act AT 7"
  ]
  where
    rule (name, body) =
      [ "GIVETH A DEONTIC Person Action"
      , name <> " MEANS " <> body
      , ""
      ]

-- | Whom a printed breach blames and the deadline it names: the words after
-- "surpassed the deadline of party" and after "which was at".
blame :: Text -> (Text, Text)
blame printed = (wordAfter "surpassed the deadline of party", wordAfter "which was at")
  where
    wordAfter marker =
      case drop (length (Text.words marker)) (Text.words (snd (Text.breakOn marker printed))) of
        w : _ -> w
        [] -> "(none)"

-- | The printed result of each directive of a module.
directiveResults :: Text -> IO [Text]
directiveResults src = do
  cfg <- resolveEvalConfig (Just (UTCTime (fromGregorian 2025 1 1) (secondsToDiffTime 0))) apiDefaultPolicy
  case checkWithImports (vfsFromList []) src of
    Left errs -> fail ("the module did not check: " <> show errs <> "\n" <> Text.unpack src)
    Right r -> do
      (_, results) <- execEvalModuleWithEnv cfg r.tcdEntityInfo emptyEnvironment r.tcdModule
      pure (map prettyEvalDirectiveResult results)

-- | The arguments the rules above pass: what they are called, the imports and
-- declarations they need, the type of the parameter, the argument for the next
-- window written in terms of the parameter @n@, and the first argument.
computedArguments :: [(String, [Text], [Text], Text, Text, Text)]
computedArguments =
  [ ( "a date and a number of days", ["IMPORT daydate", ""], [], "DATE", "n PLUS 30", "Date 1 1 2026")
  , ( "a field of a record", []
    , ["DECLARE Cfg HAS step IS A NUMBER", "", "DECIDE cfg IS Cfg WITH step IS 1"]
    , "NUMBER", "n + cfg's step", "1")
  , ( "a record built from the previous one", []
    , ["DECLARE St HAS idx IS A NUMBER, tag IS A STRING"]
    , "St", "St WITH idx IS n's idx + 1, tag IS n's tag", "St WITH idx IS 1, tag IS \"a\"")
  , ( "a call of a function", []
    , ["GIVEN k IS A NUMBER", "GIVETH A NUMBER", "bump k MEANS k + 1"]
    , "NUMBER", "bump n", "1")
  , ( "an IF", [], [], "NUMBER", "IF n GREATER THAN 0 THEN n + 1 ELSE n", "1")
  , ( "a LET", [], [], "NUMBER", "LET m IS n + 1 IN m", "1")
  , ( "a WHERE", [], [], "NUMBER", "m WHERE m MEANS n + 1", "1")
  , ( "a LET that declares a function", [], [], "NUMBER", "LET bump2 k IS k + 1 IN bump2 n", "1")
  , ( "a WHERE that declares a function", [], [], "NUMBER", "bump2 n WHERE bump2 k MEANS k + 1", "1")
  , ( "a CONSIDER", [], []
    , "NUMBER", "CONSIDER n\n               WHEN 0 THEN 1\n               OTHERWISE n + 1", "1")
  ]

-- | Pairs of arguments written as a LET that must not share an entry, each
-- with the one that does not breach first: two LETs that bind the same name to
-- different values, two that bind different names and name a different one in
-- the same body, and two that declare a function with different right-hand
-- sides.
keptApartLets :: [(String, Text, Text)]
keptApartLets =
  [ ("the same name bound to different values", "LET m IS 2 IN m", "LET m IS 1 IN m")
  , ("different names in the same body", "LET a IS 2 IN LET b IS 1 IN a", "LET a IS 2 IN LET b IS 1 IN b")
  , ("a function declared with different right-hand sides", "LET f k IS k + 2 IN f 0", "LET f k IS k + 1 IN f 0")
  ]

-- | A pair of rules, @x@ and @y@, each @WITHIN 1@ and continuing with both of
-- the next window's, passing the next window an argument, and a #TRACE of @x@
-- that waits until the given time.
counterPair :: [Text] -> [Text] -> Text -> Text -> Text -> Int -> Text
counterPair imports declarations parameterType next first windows = Text.unlines $
  imports <>
  [ "DECLARE Person IS ONE OF Alice, Bob"
  , "DECLARE Action IS ONE OF act"
  , ""
  ] <> declarations <>
  [ ""
  , "GIVEN n IS A " <> parameterType
  , "GIVETH A DEONTIC Person Action"
  , "`x` n MEANS"
  , "  PARTY Alice MUST act WITHIN 1"
  , "  LEST (`x` (" <> next <> ")"
  , "        RAND `y` (" <> next <> "))"
  , ""
  , "GIVEN n IS A " <> parameterType
  , "GIVETH A DEONTIC Person Action"
  , "`y` n MEANS"
  , "  PARTY Bob MUST act WITHIN 1"
  , "  LEST (`x` (" <> next <> ")"
  , "        RAND `y` (" <> next <> "))"
  , ""
  , "#TRACE `x` (" <> first <> ") AT 0 WITH"
  , "  WAITUNTIL " <> Text.pack (show windows)
  ]

-- | A contractor's monthly report and a client's confirmation of it, each
-- @WITHIN 30@ and continuing with both of the next month's, passing the next
-- month an argument, and a report that arrives the given number of months
-- late.
monthlyPair :: [Text] -> [Text] -> Text -> Text -> Text -> Int -> Text
monthlyPair imports declarations parameterType next first months = Text.unlines $
  imports <>
  [ "DECLARE Person IS ONE OF Contractor, Client"
  , "DECLARE Action IS ONE OF report, confirm"
  , ""
  ] <> declarations <>
  [ ""
  , "GIVEN n IS A " <> parameterType
  , "GIVETH A DEONTIC Person Action"
  , "`monthly report` n MEANS"
  , "  PARTY Contractor MUST report WITHIN 30"
  , "  LEST (`monthly report` (" <> next <> ")"
  , "        RAND `monthly confirmation` (" <> next <> "))"
  , ""
  , "GIVEN n IS A " <> parameterType
  , "GIVETH A DEONTIC Person Action"
  , "`monthly confirmation` n MEANS"
  , "  PARTY Client MUST confirm WITHIN 30"
  , "  LEST (`monthly report` (" <> next <> ")"
  , "        RAND `monthly confirmation` (" <> next <> "))"
  , ""
  , "#TRACE `monthly report` (" <> first <> ") AT 0 WITH"
  , "  PARTY Contractor DOES report AT " <> Text.pack (show (30 * months))
  ]

-- | A contractor's monthly report and a client's monthly confirmation, as in
-- 'monthlyPair', where the argument is a record of a month and a year, the next
-- one is worked out by a function, and only the report checks the end of the
-- term. The events are the trace's.
periodContract :: [Text] -> Text
periodContract events = Text.unlines $
  [ "DECLARE Person IS ONE OF Contractor, Client"
  , "DECLARE Action IS ONE OF report, confirm"
  , "DECLARE Period HAS month IS A NUMBER, year IS A NUMBER"
  , ""
  , "GIVEN period IS A Period"
  , "GIVETH A Period"
  , "`the period after` period MEANS"
  , "  IF period's month EQUALS 12"
  , "  THEN Period WITH month IS 1, year IS period's year + 1"
  , "  ELSE Period WITH month IS period's month + 1, year IS period's year"
  , ""
  , "GIVEN period IS A Period"
  , "GIVETH A DEONTIC Person Action"
  , "`monthly report` period MEANS"
  , "  IF period's year GREATER THAN 2035 THEN FULFILLED ELSE ("
  , "  PARTY Contractor MUST report WITHIN 30"
  , "  LEST (`monthly report` (`the period after` period)"
  , "        RAND `monthly confirmation` (`the period after` period)))"
  , ""
  , "GIVEN period IS A Period"
  , "GIVETH A DEONTIC Person Action"
  , "`monthly confirmation` period MEANS"
  , "  PARTY Client MUST confirm WITHIN 30"
  , "  LEST (`monthly report` (`the period after` period)"
  , "        RAND `monthly confirmation` (`the period after` period))"
  , ""
  , "#TRACE `monthly report` (Period WITH month IS 1, year IS 2026) AT 0 WITH"
  ] <> map ("  " <>) events

-- | 'periodContract' with the operands of each rule's @LEST@ named in a @WHERE@,
-- or, when the flag is set, in a @LET@ in front of the compound.
periodContractNamed :: Bool -> [Text] -> Text
periodContractNamed useLet events = Text.unlines $
  [ "DECLARE Person IS ONE OF Contractor, Client"
  , "DECLARE Action IS ONE OF report, confirm"
  , "DECLARE Period HAS month IS A NUMBER, year IS A NUMBER"
  , ""
  , "GIVEN period IS A Period"
  , "GIVETH A Period"
  , "`the period after` period MEANS"
  , "  IF period's month EQUALS 12"
  , "  THEN Period WITH month IS 1, year IS period's year + 1"
  , "  ELSE Period WITH month IS period's month + 1, year IS period's year"
  , ""
  , "GIVEN period IS A Period"
  , "GIVETH A DEONTIC Person Action"
  , "`monthly report` period MEANS"
  , "  IF period's year GREATER THAN 2035 THEN FULFILLED ELSE ("
  , "  PARTY Contractor MUST report WITHIN 30"
  ] <> named <>
  [ ""
  , "GIVEN period IS A Period"
  , "GIVETH A DEONTIC Person Action"
  , "`monthly confirmation` period MEANS"
  , "  (PARTY Client MUST confirm WITHIN 30"
  ] <> named <>
  [ ""
  , "#TRACE `monthly report` (Period WITH month IS 1, year IS 2026) AT 0 WITH"
  ] <> map ("  " <>) events
  where
    named
      | useLet =
          [ "  LEST (LET r MEANS `monthly report` (`the period after` period) IN LET c MEANS `monthly confirmation` (`the period after` period) IN (r RAND c)))" ]
      | otherwise =
          [ "  LEST (r RAND c))"
          , "  WHERE"
          , "    r MEANS `monthly report` (`the period after` period)"
          , "    c MEANS `monthly confirmation` (`the period after` period)"
          ]

-- | The monthly report and confirmation, each checking the end of the term, the
-- report working out the next period with one function and the confirmation
-- with another that means the same, one report 12 months late.
twoPeriodHelpers :: Text
twoPeriodHelpers = Text.unlines
  [ "DECLARE Person IS ONE OF Contractor, Client"
  , "DECLARE Action IS ONE OF report, confirm"
  , "DECLARE Period HAS month IS A NUMBER, year IS A NUMBER"
  , ""
  , "GIVEN period IS A Period"
  , "GIVETH A Period"
  , "`the period after` period MEANS"
  , "  IF period's month EQUALS 12"
  , "  THEN Period WITH month IS 1, year IS period's year + 1"
  , "  ELSE Period WITH month IS period's month + 1, year IS period's year"
  , ""
  , "GIVEN period IS A Period"
  , "GIVETH A Period"
  , "`the next period` period MEANS"
  , "  IF period's month LESS THAN 12"
  , "  THEN Period WITH month IS period's month + 1, year IS period's year"
  , "  ELSE Period WITH month IS 1, year IS period's year + 1"
  , ""
  , "GIVEN period IS A Period"
  , "GIVETH A DEONTIC Person Action"
  , "`monthly report` period MEANS"
  , "  IF period's year * 12 + period's month GREATER THAN 30000 THEN FULFILLED ELSE ("
  , "  PARTY Contractor MUST report WITHIN 30"
  , "  LEST (`monthly report` (`the period after` period)"
  , "        RAND `monthly confirmation` (`the period after` period)))"
  , ""
  , "GIVEN period IS A Period"
  , "GIVETH A DEONTIC Person Action"
  , "`monthly confirmation` period MEANS"
  , "  IF period's year * 12 + period's month GREATER THAN 30000 THEN FULFILLED ELSE ("
  , "  PARTY Client MUST confirm WITHIN 30"
  , "  LEST (`monthly report` (`the next period` period)"
  , "        RAND `monthly confirmation` (`the next period` period)))"
  , ""
  , "#TRACE `monthly report` (Period WITH month IS 1, year IS 2026) AT 0 WITH"
  , "  PARTY Contractor DOES report AT 390"
  ]

-- | The monthly report and confirmation, each checking only the year, the
-- report working out the next period with one function and the confirmation
-- with another that writes the month in a different shape, one report 7 months
-- late.
twoPeriodHelpersYearOnly :: Text
twoPeriodHelpersYearOnly = Text.unlines
  [ "DECLARE Person IS ONE OF Contractor, Client"
  , "DECLARE Action IS ONE OF report, confirm"
  , "DECLARE Period HAS month IS A NUMBER, year IS A NUMBER"
  , ""
  , "GIVEN period IS A Period"
  , "GIVETH A Period"
  , "`the period after` period MEANS"
  , "  IF period's month EQUALS 12"
  , "  THEN Period WITH month IS 1, year IS period's year + 1"
  , "  ELSE Period WITH month IS period's month + 1, year IS period's year"
  , ""
  , "GIVEN period IS A Period"
  , "GIVETH A Period"
  , "`following period` period MEANS"
  , "  Period WITH month IS (period's month MODULO 12) + 1, year IS IF period's month EQUALS 12 THEN period's year + 1 ELSE period's year"
  , ""
  , "GIVEN period IS A Period"
  , "GIVETH A DEONTIC Person Action"
  , "`monthly report` period MEANS"
  , "  IF period's year GREATER THAN 2035 THEN FULFILLED ELSE ("
  , "  PARTY Contractor MUST report WITHIN 30"
  , "  LEST (`monthly report` (`the period after` period)"
  , "        RAND `monthly confirmation` (`the period after` period)))"
  , ""
  , "GIVEN period IS A Period"
  , "GIVETH A DEONTIC Person Action"
  , "`monthly confirmation` period MEANS"
  , "  IF period's year GREATER THAN 2035 THEN FULFILLED ELSE ("
  , "  PARTY Client MUST confirm WITHIN 30"
  , "  LEST (`monthly report` (`following period` period)"
  , "        RAND `monthly confirmation` (`following period` period)))"
  , ""
  , "#TRACE `monthly report` (Period WITH month IS 1, year IS 2026) AT 0 WITH"
  , "  PARTY Contractor DOES report AT 240"
  ]

-- | A pair of rules that each check their argument, one passing the next window
-- @bump n@ and the other @n + 1@.
bumpAndSum :: Text
bumpAndSum = Text.unlines
  [ "DECLARE Person IS ONE OF Alice, Bob"
  , "DECLARE Action IS ONE OF act"
  , ""
  , "GIVEN k IS A NUMBER"
  , "GIVETH A NUMBER"
  , "bump k MEANS k + 1"
  , ""
  , "GIVEN n IS A NUMBER"
  , "GIVETH A DEONTIC Person Action"
  , "`x` n MEANS"
  , "  IF n GREATER THAN 100000 THEN FULFILLED ELSE ("
  , "  PARTY Alice MUST act WITHIN 1"
  , "  LEST (`x` (bump n)"
  , "        RAND `y` (bump n)))"
  , ""
  , "GIVEN n IS A NUMBER"
  , "GIVETH A DEONTIC Person Action"
  , "`y` n MEANS"
  , "  IF n GREATER THAN 100000 THEN FULFILLED ELSE ("
  , "  PARTY Bob MUST act WITHIN 1"
  , "  LEST (`x` (n + 1)"
  , "        RAND `y` (n + 1)))"
  , ""
  , "#TRACE `x` (1) AT 0 WITH"
  , "  WAITUNTIL 12"
  ]

-- | 'monthlyPair' with the report reading its argument first, as an end-of-term
-- guard does, and the confirmation not reading it.
readerAndNonReaderPair :: [Text] -> [Text] -> Text -> Text -> Text -> Text -> Int -> Text
readerAndNonReaderPair imports declarations parameterType guard next first months = Text.unlines $
  imports <>
  [ "DECLARE Person IS ONE OF Contractor, Client"
  , "DECLARE Action IS ONE OF report, confirm"
  , ""
  ] <> declarations <>
  [ ""
  , "GIVEN n IS A " <> parameterType
  , "GIVETH A DEONTIC Person Action"
  , "`monthly report` n MEANS"
  , "  IF " <> guard <> " THEN FULFILLED ELSE ("
  , "  PARTY Contractor MUST report WITHIN 30"
  , "  LEST (`monthly report` (" <> next <> ")"
  , "        RAND `monthly confirmation` (" <> next <> ")))"
  , ""
  , "GIVEN n IS A " <> parameterType
  , "GIVETH A DEONTIC Person Action"
  , "`monthly confirmation` n MEANS"
  , "  PARTY Client MUST confirm WITHIN 30"
  , "  LEST (`monthly report` (" <> next <> ")"
  , "        RAND `monthly confirmation` (" <> next <> "))"
  , ""
  , "#TRACE `monthly report` (" <> first <> ") AT 0 WITH"
  , "  PARTY Contractor DOES report AT " <> Text.pack (show (30 * (months + 1)))
  ]

-- | Arguments that a rule passes on and names but never reads: what they are
-- called, the declarations they need, the type of the parameter, the
-- argument, and the first argument.
unreadArguments :: [(String, [Text], Text, Text, Text)]
unreadArguments =
  [ ("a division by 0", [], "NUMBER", "1 / 0", "1")
  , ("a call that never ends"
    , ["GIVEN k IS A NUMBER", "GIVETH A NUMBER", "loop k MEANS loop k"], "NUMBER", "loop 1", "1")
  , ("a LET whose declaration divides by 0", [], "NUMBER", "LET m IS 1 / 0 IN m", "1")
  , ("a WHERE whose function never ends"
    , [], "NUMBER", "spin n WHERE spin k MEANS spin k", "1")
  , ("a call that fetches"
    , ["GIVEN k IS A NUMBER", "GIVETH A STRING", "get k MEANS FETCH \"http://127.0.0.1:1/never\""]
    , "STRING", "get 1", "\"first\"")
  ]

-- | Where the rules of 'declaredHelperPair' declare the function they use.
data HelperDeclaration
  = ByWhere -- ^ in a WHERE
  | ByLet -- ^ in a LET
  | ByRecursiveWhere -- ^ in a WHERE, a function that calls itself
  | ByMutualWhere -- ^ in a WHERE, two functions that call each other
  deriving stock (Eq, Show)

-- | A pair of rules like 'counterPair', each @WITHIN 1@, whose own body
-- declares the function that makes the argument of the next window, and a
-- #TRACE of @x@ that waits until the given time.
declaredHelperPair :: HelperDeclaration -> Int -> Text
declaredHelperPair declaration windows = Text.unlines $
  [ "DECLARE Person IS ONE OF Alice, Bob"
  , "DECLARE Action IS ONE OF act"
  , ""
  ] <> rule "x" "Alice" <> [""] <> rule "y" "Bob" <>
  [ ""
  , "#TRACE `x` 1 AT 0 WITH"
  , "  WAITUNTIL " <> Text.pack (show windows)
  ]
  where
    next = "`x` (bump n) RAND `y` (bump n)"
    rule name party =
      [ "GIVEN n IS A NUMBER"
      , "GIVETH A DEONTIC Person Action"
      ] <> case declaration of
        ByLet ->
          [ "`" <> name <> "` n MEANS"
          , "  LET bump k IS k + 1"
          , "  IN PARTY " <> party <> " MUST act WITHIN 1"
          , "     LEST (" <> next <> ")"
          ]
        ByWhere ->
          [ "`" <> name <> "` n MEANS"
          , "  PARTY " <> party <> " MUST act WITHIN 1"
          , "  LEST (" <> next <> ")"
          , "  WHERE bump k MEANS k + 1"
          ]
        ByRecursiveWhere ->
          [ "`" <> name <> "` n MEANS"
          , "  PARTY " <> party <> " MUST act WITHIN 1"
          , "  LEST (" <> next <> ")"
          , "  WHERE bump k MEANS IF k > 3 THEN k ELSE bump (k + 1)"
          ]
        ByMutualWhere ->
          [ "`" <> name <> "` n MEANS"
          , "  PARTY " <> party <> " MUST act WITHIN 1"
          , "  LEST (" <> next <> ")"
          , "  WHERE bump k MEANS IF k > 3 THEN k ELSE other (k + 1)"
          , "        other k MEANS IF k > 3 THEN k ELSE bump (k + 1)"
          ]

-- | A pair of rules like 'declaredHelperPair' whose helper is a chain of IFs
-- that many deep.
deepHelperPair :: Int -> Int -> Text
deepHelperPair depth windows = Text.unlines $
  [ "DECLARE Person IS ONE OF Alice, Bob"
  , "DECLARE Action IS ONE OF act"
  , ""
  ] <> rule "x" "Alice" <> [""] <> rule "y" "Bob" <>
  [ ""
  , "#TRACE `x` 1 AT 0 WITH"
  , "  WAITUNTIL " <> Text.pack (show windows)
  ]
  where
    body = foldl' (\ inner j -> "IF k > " <> Text.pack (show (100000 + j :: Int)) <> " THEN k + " <> Text.pack (show j) <> " ELSE (" <> inner <> ")") "k + 1" [0 .. depth - 1]
    rule name party =
      [ "GIVEN n IS A NUMBER"
      , "GIVETH A DEONTIC Person Action"
      , "`" <> name <> "` n MEANS"
      , "  PARTY " <> party <> " MUST act WITHIN 1"
      , "  LEST (`x` (bump n) RAND `y` (bump n))"
      , "  WHERE bump k MEANS " <> body
      ]

-- | @f@ and @g@, an obligation to act within @f 0@ and one within @g 0@,
-- joined by RAND, with the event at 7. The dead branch of @f@ names @t1@, and
-- each of the @levels@ constants @t1@, @t2@ ... is a balanced sum of @width@
-- copies of the next and of @f 1@, so that every one of them leads back to
-- @f@. The sum is under four additions of 0, which keep its key from being a
-- number. The answer is BREACHED: @f 0@ is 5.
fanPair :: Int -> Int -> Text
fanPair width levels = Text.unlines $
  [ "DECLARE Person IS ONE OF Alice, Bob"
  , "DECLARE Action IS ONE OF act"
  , ""
  , "GIVEN fn IS A FUNCTION FROM NUMBER TO NUMBER"
  , "GIVETH A DEONTIC Person Action"
  , "r fn MEANS PARTY Alice MUST act WITHIN fn 0"
  , ""
  , "GIVEN x IS A NUMBER"
  , "GIVETH A NUMBER"
  , "f x MEANS IF x > 0 THEN 1 ELSE IF x < 0 - 100 THEN t1 ELSE 5"
  , ""
  , "GIVEN x IS A NUMBER"
  , "GIVETH A NUMBER"
  , "g x MEANS 10"
  , ""
  ] <> concat
  [ [ "GIVETH A NUMBER"
    , "t" <> Text.pack (show k) <> " MEANS " <> underZeros (balancedSum (nextCopies <> ["f 1"]))
    , "" ]
  | k <- [1 .. levels]
  , let nextCopies = [ t | k < levels, t <- replicate width ("t" <> Text.pack (show (k + 1))) ] ] <>
  [ "GIVETH A DEONTIC Person Action"
  , "both MEANS r f RAND r g"
  , ""
  , "#TRACE both AT 0 WITH"
  , "  PARTY Alice DOES act AT 7"
  ]

-- | A pair of rules like 'declaredHelperPair' whose helper's dead branch names
-- @c1@, one of @levels@ constants that the rule's WHERE declares, each a
-- balanced sum of @width@ copies of the next and of @bump 1@ under four
-- additions of 0, so that every one of them leads back to @bump@.
fanHelperPair :: Int -> Int -> Int -> Text
fanHelperPair width levels windows = Text.unlines $
  [ "DECLARE Person IS ONE OF Alice, Bob"
  , "DECLARE Action IS ONE OF act"
  , ""
  ] <> rule "x" "Alice" <> [""] <> rule "y" "Bob" <>
  [ ""
  , "#TRACE `x` 1 AT 0 WITH"
  , "  WAITUNTIL " <> Text.pack (show windows)
  ]
  where
    constants =
      [ "    c" <> Text.pack (show k) <> " MEANS " <> underZeros (balancedSum (nextCopies <> ["bump 1"]))
      | k <- [1 .. levels]
      , let nextCopies = [ c | k < levels, c <- replicate width ("c" <> Text.pack (show (k + 1))) ] ]
    rule name party =
      [ "GIVEN n IS A NUMBER"
      , "GIVETH A DEONTIC Person Action"
      , "`" <> name <> "` n MEANS"
      , "  PARTY " <> party <> " MUST act WITHIN 1"
      , "  LEST (`x` (bump n) RAND `y` (bump n))"
      , "  WHERE"
      , "    bump k MEANS IF k > 100000 THEN c1 ELSE k + 1"
      ] <> constants

-- | The terms added, as a balanced tree of sums.
balancedSum :: [Text] -> Text
balancedSum = \ case
  [x] -> x
  xs -> let (a, b) = splitAt (length xs `div` 2) xs in "(" <> balancedSum a <> " + " <> balancedSum b <> ")"

-- | An expression under four additions of 0.
underZeros :: Text -> Text
underZeros e = "0 + (0 + (0 + (0 + " <> e <> ")))"

-- | A pair of rules like 'declaredHelperPair' whose helper calls @lib0@, a
-- top-level function that sums the calls of that many others, each a sum of
-- that many products. None of them is met anywhere but in the helper's body.
libraryHelperPair :: Int -> Int -> Int -> Text
libraryHelperPair functions leaves windows = Text.unlines $
  [ "DECLARE Person IS ONE OF Alice, Bob"
  , "DECLARE Action IS ONE OF act"
  , ""
  ] <> concat
  [ [ "GIVEN k IS A NUMBER", "GIVETH A NUMBER"
    , "lib" <> Text.pack (show i) <> " k MEANS " <> tree [ "k * " <> Text.pack (show (i * 1000 + j)) | j <- [0 .. leaves - 1] ]
    , "" ]
  | i <- [1 .. functions] ] <>
  [ "GIVEN k IS A NUMBER"
  , "GIVETH A NUMBER"
  , "lib0 k MEANS IF k > 0 - 1 THEN k + 1 ELSE " <> tree [ "lib" <> Text.pack (show i) <> " k" | i <- [1 .. functions] ]
  , ""
  ] <> rule "x" "Alice" <> [""] <> rule "y" "Bob" <>
  [ ""
  , "#TRACE `x` 1 AT 0 WITH"
  , "  WAITUNTIL " <> Text.pack (show windows)
  ]
  where
    tree = \ case
      [x] -> x
      xs -> let (a, b) = splitAt (length xs `div` 2) xs in "(" <> tree a <> " + " <> tree b <> ")"
    rule name party =
      [ "GIVEN n IS A NUMBER"
      , "GIVETH A DEONTIC Person Action"
      , "`" <> name <> "` n MEANS"
      , "  PARTY " <> party <> " MUST act WITHIN 1"
      , "  LEST (`x` (bump n) RAND `y` (bump n))"
      , "  WHERE bump k MEANS lib0 k"
      ]

-- | A contract that applies @y@, a rule that reads its argument, to two
-- arguments under a RAND, one written as the expression and one as the number
-- it should come to. When the key of the first is that number, the two
-- applications are the same one, and one obligation is left; when it is not,
-- two.
sharedOrNot :: Text -> Text -> Text
sharedOrNot expression result = Text.unlines
  [ "DECLARE Person IS ONE OF Alice, Bob"
  , "DECLARE Action IS ONE OF act"
  , ""
  , "GIVEN n IS A NUMBER"
  , "GIVETH A DEONTIC Person Action"
  , "`y` n MEANS PARTY Bob MUST act WITHIN n + 10"
  , ""
  , "GIVETH A DEONTIC Person Action"
  , "`x` MEANS PARTY Alice MUST act WITHIN 1 LEST (`y` (" <> expression <> ") RAND `y` (" <> result <> "))"
  , ""
  , "#TRACE `x` AT 0 WITH"
  , "  WAITUNTIL 1.5"
  ]

-- | A contract that applies @y@, which reads the field of its argument, to two
-- records under a RAND, neither of which anything reads: one with the sum in
-- its field and one with the number it should come to. As 'sharedOrNot'.
sharedInRecord :: Text -> Text -> Text
sharedInRecord expression result = Text.unlines
  [ "DECLARE Person IS ONE OF Alice, Bob"
  , "DECLARE Action IS ONE OF act"
  , "DECLARE St HAS idx IS A NUMBER, tag IS A STRING"
  , ""
  , "GIVEN s IS A St"
  , "GIVETH A DEONTIC Person Action"
  , "`y` s MEANS PARTY Bob MUST act WITHIN s's idx + 10"
  , ""
  , "GIVETH A DEONTIC Person Action"
  , "`x` MEANS PARTY Alice MUST act WITHIN 1 LEST (`y` (St WITH idx IS " <> expression <> ", tag IS \"a\") RAND `y` (St WITH idx IS " <> result <> ", tag IS \"a\"))"
  , ""
  , "#TRACE `x` AT 0 WITH"
  , "  WAITUNTIL 1.5"
  ]

-- | Expressions and the number each comes to, written so that it is read
-- exactly: a quotient that is not whole, a remainder of a negative number,
-- numbers too large for a double, a sum of fractions.
arithmeticCases :: [(String, Text, Text)]
arithmeticCases =
  [ ("a quotient that is not whole", "7 / 2", "3.5")
  , ("an eighth", "1 / 8", "0.125")
  , ("a remainder of a negative number", "(0 - 7) MODULO 3", "2")
  , ("a remainder by a negative number", "7 MODULO (0 - 3)", "(0 - 2)")
  , ("a remainder of two negative numbers", "(0 - 7) MODULO (0 - 3)", "(0 - 1)")
  , ("a product too large for a double", "10000000000000000000000 * 10000000000000000000000", "100000000000000000000000000000000000000000000")
  , ("a sum of decimals that a double gets wrong", "0.1 + 0.2", "0.3")
  , ("a difference below 0", "5 - 8", "(0 - 3)")
  , ("a third three times", "(1 / 3) * 3", "1")
  ]

-- | What 'arithmetic' and the evaluator are each compared with: a label, the
-- operator, its operands, and the answer written out by hand, 'Nothing' where
-- the evaluator raises an error.
arithmeticTable :: [(String, BinOp, Rational, Rational, Maybe Rational)]
arithmeticTable =
  [ ("a quotient that is not whole", BinOpDividedBy, 7, 2, Just (7 % 2))
  , ("a third", BinOpDividedBy, 1, 3, Just (1 % 3))
  , ("a quotient of fractions", BinOpDividedBy, 1 % 3, 2 % 7, Just (7 % 6))
  , ("a remainder of a negative number", BinOpModulo, -7, 3, Just 2)
  , ("a remainder by a negative number", BinOpModulo, 7, -3, Just (-2))
  , ("a remainder of two negative numbers", BinOpModulo, -7, -3, Just (-1))
  , ("a remainder of a number that is not whole", BinOpModulo, 5 % 2, 2, Nothing)
  , ("a remainder by a number that is not whole", BinOpModulo, 5, 3 % 2, Nothing)
  , ("a remainder by 0", BinOpModulo, 7, 0, Nothing)
  , ("a quotient by 0", BinOpDividedBy, 1, 0, Nothing)
  , ("a sum of decimals", BinOpPlus, 1 % 10, 1 % 5, Just (3 % 10))
  , ("a difference below 0", BinOpMinus, 5, 8, Just (-3))
  , ("a product too large for a double", BinOpTimes, 10 ^ (22 :: Int), 10 ^ (22 :: Int), Just (10 ^ (44 :: Int)))
  , ("a sum of fractions", BinOpPlus, 1 % 3, 1 % 6, Just (1 % 2))
  ]

opText :: BinOp -> Text
opText = \ case
  BinOpPlus -> "+"
  BinOpMinus -> "-"
  BinOpTimes -> "*"
  BinOpDividedBy -> "/"
  BinOpModulo -> "MODULO"
  _ -> "?"

-- | A number written as an expression that is exactly it.
operandText :: Rational -> Text
operandText r
  | denominator r == 1 = whole (numerator r)
  | otherwise = "(" <> whole (numerator r) <> " / " <> whole (denominator r) <> ")"
  where
    whole n
      | n < 0 = "(0 - " <> Text.pack (show (negate n)) <> ")"
      | otherwise = Text.pack (show n)

-- | Three rules, @x@, @y@ and @z@, each @WITHIN 1@ and continuing with the
-- other two, and a #TRACE of @x@ that waits until the given time.
threeRules :: Int -> Text
threeRules windows = Text.unlines
  [ "DECLARE Person IS ONE OF Alice, Bob, Carol"
  , "DECLARE Action IS ONE OF act"
  , ""
  , "GIVETH A DEONTIC Person Action"
  , "`x` MEANS PARTY Alice MUST act WITHIN 1 LEST (`y` RAND `z`)"
  , ""
  , "GIVETH A DEONTIC Person Action"
  , "`y` MEANS PARTY Bob MUST act WITHIN 1 LEST (`z` RAND `x`)"
  , ""
  , "GIVETH A DEONTIC Person Action"
  , "`z` MEANS PARTY Carol MUST act WITHIN 1 LEST (`x` RAND `y`)"
  , ""
  , "#TRACE `x` AT 0 WITH"
  , "  WAITUNTIL " <> Text.pack (show windows)
  ]

-- | Arguments that a rule reads before it passes the next window one built from
-- it: what they are called, the imports and declarations they need, the type of
-- the parameter, the guard that reads the argument, the argument for the next
-- window written in terms of the parameter @n@, and the first argument. A
-- record read by a field, a date, a list, a list that is its own tail (which a
-- key made by reading it must not follow for ever), and a constructor.
guardedArguments :: [(String, [Text], [Text], Text, Text, Text, Text)]
guardedArguments =
  [ ( "a field of a record", []
    , ["DECLARE St HAS idx IS A NUMBER, tag IS A STRING"], "St"
    , "n's idx GREATER THAN 100000", "St WITH idx IS n's idx + 1, tag IS n's tag"
    , "St WITH idx IS 1, tag IS \"a\"")
  , ( "a date", ["IMPORT daydate", ""], [], "DATE"
    , "n GREATER THAN (Date 1 1 2100)", "n PLUS 30", "Date 1 1 2026")
  , ( "a list", [], [], "LIST OF NUMBER"
    , "n EQUALS (LIST 7, 8)", "1 FOLLOWED BY n", "LIST 1")
  , ( "a list that is its own tail", []
    , ["GIVETH A LIST OF NUMBER", "forever MEANS 1 FOLLOWED BY forever"], "LIST OF NUMBER"
    , "n EQUALS (LIST 7, 8)", "n", "forever")
  , ( "a constructor", []
    , [ "DECLARE Phase IS ONE OF", "  Early HAS spent IS A NUMBER", "  Late HAS overdue IS A NUMBER", ""
      , "GIVEN p IS A Phase", "GIVETH A NUMBER", "`phase count` p MEANS"
      , "  CONSIDER p", "    WHEN Early k THEN k", "    WHEN Late k THEN k" ]
    , "Phase"
    , "`phase count` n GREATER THAN 100000", "Early (`phase count` n + 1)", "Early 1")
  ]

-- | A pair of rules like 'counterPair', each of which reads its argument first,
-- as an end-of-term guard does, and so has evaluated it when the memo keys it.
guardedPair :: [Text] -> [Text] -> Text -> Text -> Text -> Text -> Int -> Text
guardedPair imports declarations parameterType guard next first windows = Text.unlines $
  imports <>
  [ "DECLARE Person IS ONE OF Alice, Bob"
  , "DECLARE Action IS ONE OF act"
  , ""
  ] <> declarations <>
  [ ""
  , "GIVEN n IS A " <> parameterType
  , "GIVETH A DEONTIC Person Action"
  , "`x` n MEANS"
  , "  IF " <> guard <> " THEN FULFILLED ELSE ("
  , "  PARTY Alice MUST act WITHIN 1"
  , "  LEST (`x` (" <> next <> ")"
  , "        RAND `y` (" <> next <> ")))"
  , ""
  , "GIVEN n IS A " <> parameterType
  , "GIVETH A DEONTIC Person Action"
  , "`y` n MEANS"
  , "  IF " <> guard <> " THEN FULFILLED ELSE ("
  , "  PARTY Bob MUST act WITHIN 1"
  , "  LEST (`x` (" <> next <> ")"
  , "        RAND `y` (" <> next <> ")))"
  , ""
  , "#TRACE `x` (" <> first <> ") AT 0 WITH"
  , "  WAITUNTIL " <> Text.pack (show windows)
  ]

-- | Pairs of arguments of shapes other than a LET that must not share an
-- entry, with the declarations they need and the one that does not breach
-- first: a different field of one record, one record named in two orders, and
-- two patterns that name different constructors of one type. Each is a
-- control: the key of the parent of the change that reads a field as a name
-- tells the first two apart too (the field's own unique is in the node), and
-- the third is told apart by the constructor in the pattern.
keptApartOthers :: [(String, [Text], Text, Text)]
keptApartOthers =
  [ ( "two fields of one record"
    , ["DECLARE Pair HAS first IS A NUMBER", "                 second IS A NUMBER", "", "DECIDE p IS Pair WITH first IS 1, second IS 2"]
    , "p's second", "p's first")
  , ( "two records that name the same fields in different orders to different values"
    , [ "DECLARE Pair HAS first IS A NUMBER", "                 second IS A NUMBER", ""
      , "DECIDE p IS Pair WITH first IS 2, second IS 1"
      , "DECIDE q IS Pair WITH second IS 2, first IS 1" ]
    , "p's first", "q's first")
  , ( "two patterns that name different constructors"
    , [ "DECLARE Shape IS ONE OF", "  Circle HAS radius IS A NUMBER", "  Square HAS side IS A NUMBER", ""
      , "DECIDE sh IS Circle 2" ]
    , "CONSIDER sh\n               WHEN Circle k THEN k\n               OTHERWISE 1"
    , "CONSIDER sh\n               WHEN Square k THEN k\n               OTHERWISE 1")
  ]

-- | The module of the "must not share an entry" examples: two applications of
-- @y@ under a RAND whose second is due at 1.5, with the declarations they need.
keptApartModule :: [Text] -> Text -> Text -> Text
keptApartModule declarations firstArgument secondArgument = Text.unlines $
  [ "DECLARE Person IS ONE OF Alice, Bob"
  , "DECLARE Action IS ONE OF act"
  , ""
  ] <> declarations <>
  [ ""
  , "GIVEN n IS A NUMBER"
  , "GIVETH A DEONTIC Person Action"
  , "`y` n MEANS PARTY Bob MUST act WITHIN n"
  , ""
  , "GIVETH A DEONTIC Person Action"
  , "`x` MEANS"
  , "  PARTY Alice MUST act WITHIN 0.5"
  , "  LEST (`y` (" <> firstArgument <> ")"
  , "        RAND `y` (" <> secondArgument <> "))"
  , ""
  , "#TRACE `x` AT 0 WITH"
  , "  PARTY Bob DOES act AT 1.7"
  ]
