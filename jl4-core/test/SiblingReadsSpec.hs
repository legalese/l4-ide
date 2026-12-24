{-# LANGUAGE OverloadedRecordDot #-}
{-# LANGUAGE OverloadedStrings #-}
-- | smucclaw/l4-ide#1069: operands that read each other's records.
--
-- A @RAND@, and an @EVERY@ whose members are folded into one, runs its
-- operands in step (NORM-LOG-SPEC N10's option A; Note [Operands in step] in
-- "L4.EvaluateLazy.Machine"): every operand takes event n of the trace before
-- any takes event n+1, so a read on one side sees the other side's records
-- from earlier events, and none from later ones. Every case below is written
-- both ways round, and both orders must give the same, time-ordered answer.
--
-- What in step cannot order is still refused, by the run-time check
-- ("L4.EvaluateLazy.SiblingReads"): a read and a record made while the two
-- sides take the SAME event, where the left side's turn comes before the
-- right's and that is not the order of their instants, or at one instant,
-- where the trace gives them no order. NORM-LOG-SPEC rules an answer for both
-- (2026-10-26: N20 settles every deadline before the event is matched, N19
-- hides a sibling's records made while matching the same event), which this
-- build does not compute, so it refuses instead (N10's option B). Two sides
-- recording one cell are checked too: different values at one event stop the
-- run (N19), and a record landing after a sibling's from a later instant is
-- refused. An @ROR@ with a side that could refuse, reads an unknown input or
-- holds a barrier still runs its operands one after the other, so it is still
-- refused where what a read saw depended on that order; and it never runs its
-- right operand once the left is fulfilled, so a read on another side that the
-- unrun alternative's record could have answered is refused too. The checker
-- warns about the operands of an @ROR@ run that way, and about a @RAND@ or
-- @EVERY@ one side of which makes a record in such an alternative that another
-- side reads. Every other @ROR@ runs in step, like a @RAND@.
--
-- The operands that do NOT read each other's records, for which nothing may
-- change, are "BreachClocksSpec"'s C1, which also runs each tree in step and
-- one operand after the other and compares the two.
module SiblingReadsSpec (spec) where

import Data.Foldable (for_)
import Data.Maybe (isJust)
import qualified Data.Text as Text
import Data.Time (UTCTime (..), fromGregorian, secondsToDiffTime)
import Test.Hspec

import L4.API.VirtualFS (vfsFromList, checkWithImports)
import L4.EvaluateLazy
import L4.EvaluateLazy.Machine (emptyEnvironment)
import L4.Import.Resolution (TypeCheckWithDepsResult (..))
import L4.Lint.SiblingReads (CopiesOfARule (..), SiblingOperand (..), SiblingRead (..))
import L4.Print (prettyLayout)
import L4.EvaluateLazy.GraphVizOptions (defaultGraphVizOptions)
import L4.TracePolicy (TracePolicy, apiDefaultPolicy, fullTracePolicy)
import L4.TypeCheck (prettyCheckError)
import L4.TypeCheck.Types (CheckError (..), CheckErrorWithContext (..), CheckWarning (..))

-- | What one directive did: refused (the message), or ran (its value and its
-- ledgers, printed).
data Outcome = Stopped Text.Text | Ran Text.Text Text.Text
  deriving stock (Eq, Show)

-- | The phrase a refusal's message contains, of the two the write rules use.
stoppedWith :: Outcome -> Maybe Text.Text
stoppedWith = \ case
  Stopped m -> case filter (`Text.isInfixOf` m) ["record one cell with different values at one event", "record one cell out of time order"] of
    p : _ -> Just p
    []    -> Just m
  Ran _ _   -> Nothing

isRefused :: Outcome -> Bool
isRefused = \ case
  Stopped _ -> True
  Ran _ _   -> False

-- | The ledgers of a directive that ran, as @l4 run@ prints them.
ledgerOf :: Outcome -> Text.Text
ledgerOf = \ case
  Ran _ l   -> l
  Stopped m -> "refused: " <> m

-- | The lines of a directive's ledgers that mention a cell, in order.
entriesOf :: Text.Text -> Outcome -> [Text.Text]
entriesOf cell o = [ Text.strip l | l <- Text.lines (ledgerOf o), ("`" <> cell <> "`") `Text.isInfixOf` l ]

fixedNow :: UTCTime
fixedNow = UTCTime (fromGregorian 2026 1 1) (secondsToDiffTime 0)

checked :: Text.Text -> IO TypeCheckWithDepsResult
checked src = case checkWithImports (vfsFromList []) src of
  Left errs -> fail ("typecheck failed: " <> show errs)
  Right r   -> pure r

run :: Text.Text -> IO [Outcome]
run = runWith apiDefaultPolicy

-- | 'run' under a trace policy ('fullTracePolicy' traces every directive).
runWith :: TracePolicy -> Text.Text -> IO [Outcome]
runWith policy src = do
  r <- checked src
  cfg <- resolveEvalConfig (Just fixedNow) policy
  (_, results) <- execEvalModuleWithEnv cfg r.tcdEntityInfo emptyEnvironment r.tcdModule
  pure (map outcomeOf results)
  where
    outcomeOf res = case res.result of
      Reduction (ReducedErrored e) -> Stopped (Text.unwords (Text.words (Text.unlines (prettyEvalException e))))
      Reduction (Reduced nf)       -> Ran (prettyLayout nf) (foldMap prettyLedger res.shownLedger)
      other                        -> Ran (Text.pack (show other)) (foldMap prettyLedger res.shownLedger)

warnings :: Text.Text -> IO [SiblingRead]
warnings src = do
  r <- checked src
  pure [ w | MkCheckErrorWithContext {kind = CheckWarning (SiblingLedgerRead w)} <- r.tcdErrors ]

warningTexts :: Text.Text -> IO [Text.Text]
warningTexts src = do
  r <- checked src
  pure [ Text.unlines (prettyCheckError k) | MkCheckErrorWithContext {kind = k@(CheckWarning (SiblingLedgerRead _))} <- r.tcdErrors ]

-- | The warnings of a module about the same rule on more than one side of a
-- chain of @RAND@s or @ROR@s (legalese/l4-ide#1252).
copyWarnings :: Text.Text -> IO [CopiesOfARule]
copyWarnings src = do
  r <- checked src
  pure [ c | MkCheckErrorWithContext {kind = CheckWarning (SameRuleOnBothSides c)} <- r.tcdErrors ]

copyWarningTexts :: Text.Text -> IO [Text.Text]
copyWarningTexts src = do
  r <- checked src
  pure [ Text.unlines (prettyCheckError k) | MkCheckErrorWithContext {kind = k@(CheckWarning (SameRuleOnBothSides _))} <- r.tcdErrors ]

-- | Rules for the copies warning: @w1@ and @w3@ record @x@; @watch@ records
-- nothing; @hire n@ records @x@ as @n@, so two hires with different inputs are
-- two rules.
copiesSrc :: Text.Text -> Text.Text
copiesSrc compound = Text.unlines
  [ "DECLARE Party IS ONE OF P"
  , "DECLARE Act IS ONE OF go, look"
  , "GIVETH A DEONTIC Party Act"
  , "`w1` MEANS PARTY P MAY go WITHIN 100 HENCE COMMIT `x` IS 1 HENCE FULFILLED LEST FULFILLED"
  , "GIVETH A DEONTIC Party Act"
  , "`w3` MEANS PARTY P MAY go WITHIN 100 HENCE COMMIT `x` IS 1 HENCE FULFILLED LEST FULFILLED"
  , "GIVETH A DEONTIC Party Act"
  , "`watch` MEANS PARTY P MAY look WITHIN 100 HENCE FULFILLED LEST FULFILLED"
  , "GIVEN n IS A NUMBER"
  , "GIVETH A DEONTIC Party Act"
  , "`hire` n MEANS PARTY P MAY go WITHIN 100 HENCE COMMIT `x` IS n HENCE FULFILLED LEST FULFILLED"
  , "GIVETH A DEONTIC Party Act"
  , "`whole` MEANS " <> compound
  ]

shouldMention :: Outcome -> [Text.Text] -> Expectation
shouldMention o ws = case o of
  Stopped msg -> for_ ws \ w -> (w, w `Text.isInfixOf` msg, msg) `shouldBe` (w, True, msg)
  Ran v _     -> expectationFailure ("expected a refusal, but it ran: " <> Text.unpack v)

-- | The same fixture with a @REFUSE@ that is never reached in each
-- @LEST FULFILLED@, which keeps an @ROR@ with such a side off the in-step
-- path (NORM-LOG-SPEC N17, card S1's held refusal not being built), so that
-- it runs one operand after the other.
heldBack :: Text.Text -> Text.Text
heldBack = Text.replace "LEST FULFILLED" "LEST (IF FALSE THEN REFUSE \"never\" ELSE FULFILLED)"

-- ---------------------------------------------------------------------------
-- Alice and Bob, the issue's own file

dinner :: Text.Text -> Text.Text
dinner compound = Text.unlines
  [ "DECLARE Party IS ONE OF Alice, Bob"
  , "DECLARE Act IS ONE OF"
  , "    `checks whether dinner is bought`"
  , "    `buys dinner`"
  , "DECLARE Status IS ONE OF opened, taken"
  , "DECLARE Dinner IS ONE OF `dinner for two`"
  , "`closing` MEANS 100"
  , "GIVEN xs IS A LIST OF Status"
  , "GIVETH A BOOLEAN"
  , "`has taken` MEANS"
  , "    CONSIDER xs"
  , "    WHEN EMPTY THEN FALSE"
  , "    WHEN x FOLLOWED BY rest THEN x EQUALS taken OR `has taken` rest"
  , "GIVEN `dinner status record` IS A LIST OF Status"
  , "GIVETH A BOOLEAN"
  , "`the ledger is open` MEANS NOT (`has taken` `dinner status record`)"
  , "GIVEN `dinner status record` IS A LIST OF Status"
  , "GIVETH A Status"
  , "`the ledger's status` MEANS"
  , "    IF `has taken` `dinner status record` THEN taken ELSE opened"
  , "GIVETH A DEONTIC Party Act"
  , "`the arrangement` MEANS"
  , "    COMMIT `dinner status record` IS opened"
  , "    HENCE " <> compound
  , "GIVETH A DEONTIC Party Act"
  , "`Alice's evening` MEANS"
  , "    PARTY Alice"
  , "    MAY   `checks whether dinner is bought`"
  , "    WITHIN 0 OF closing"
  , "    HENCE RECORD Alice's `belief` IS `the ledger's status` (RECALL ALL OFFICIAL's `dinner status record`)"
  , "          HENCE `Alice decides`"
  , "    LEST  FULFILLED"
  , "GIVETH A DEONTIC Party Act"
  , "`Alice decides` MEANS"
  , "    PARTY Alice"
  , "    MAY   `buys dinner` PROVIDED (RECALL Alice's `belief`) EQUALS JUST opened"
  , "    WITHIN 0 OF closing"
  , "    HENCE COMMIT `dinners bought` IS `dinner for two`"
  , "          HENCE COMMIT `open at acceptance` IS `the ledger is open` (RECALL ALL OFFICIAL's `dinner status record`)"
  , "          HENCE FULFILLED"
  , "    LEST  FULFILLED"
  , "GIVETH A DEONTIC Party Act"
  , "`Bob's evening` MEANS"
  , "    PARTY Bob"
  , "    MAY   `buys dinner` PROVIDED `the ledger is open` (RECALL ALL OFFICIAL's `dinner status record`)"
  , "    WITHIN 0 OF closing"
  , "    HENCE COMMIT `dinner status record` IS taken"
  , "          HENCE FULFILLED"
  , "    LEST  FULFILLED"
  , "#TRACE `the arrangement` AT 0 WITH"
  , "    PARTY Alice DOES `checks whether dinner is bought` AT 10"
  , "    PARTY Bob   DOES `buys dinner`                     AT 11"
  , "    PARTY Alice DOES `buys dinner`                     AT 12"
  ]

-- ---------------------------------------------------------------------------
-- A notice and the possession claim that relies on it: the writer-before-reader
-- shape NORM-LOG-SPEC N10 says must keep working

notice :: Text.Text -> Text.Text -> [Text.Text] -> Text.Text
notice op order evs = Text.unlines $
  [ "DECLARE Party IS ONE OF Landlord"
  , "DECLARE Act IS ONE OF `gives notice`, `seeks possession`"
  , "GIVETH A DEONTIC Party Act"
  , "`notice` MEANS"
  , "    PARTY Landlord"
  , "    MAY `gives notice`"
  , "    WITHIN 100"
  , "    HENCE COMMIT `notice given` IS TRUE HENCE FULFILLED"
  , "    LEST FULFILLED"
  , "GIVETH A DEONTIC Party Act"
  , "`possession` MEANS"
  , "    PARTY Landlord"
  , "    MAY `seeks possession` PROVIDED (RECALL OFFICIAL's `notice given`) EQUALS JUST TRUE"
  , "    WITHIN 1000"
  , "    HENCE COMMIT `possession sought` IS TRUE HENCE FULFILLED"
  , "    LEST FULFILLED"
  , "GIVETH A DEONTIC Party Act"
  , "`the tenancy` MEANS " <> Text.replace " OP " (" " <> op <> " ") order
  , "#TRACE `the tenancy` AT 0 WITH"
  ] <> map ("    " <>) evs

noticeThenClaim :: [Text.Text]
noticeThenClaim =
  [ "PARTY Landlord DOES `gives notice` AT 10"
  , "PARTY Landlord DOES `seeks possession` AT 400" ]

-- ---------------------------------------------------------------------------
-- The fork version (EVERY … UPON EACH), GM's probe of 2026-10-26

fork :: Text.Text -> Text.Text
fork roll = Text.unlines
  [ "DECLARE Party IS ONE OF Alice, Bob"
  , "DECLARE Status IS ONE OF opened, taken"
  , "DECLARE Act IS ONE OF `reads the ledger`, `buys dinner`"
  , "diners MEANS LIST " <> roll
  , "closing MEANS 75600"
  , "GIVEN xs IS A LIST OF Status"
  , "GIVETH A NUMBER"
  , "`entries in` MEANS"
  , "    CONSIDER xs"
  , "    WHEN EMPTY THEN 0"
  , "    WHEN x FOLLOWED BY rest THEN 1 PLUS `entries in` rest"
  , "GIVEN d IS A Party"
  , "      act IS AN Act"
  , "GIVETH A DEONTIC Party Act"
  , "`after` MEANS"
  , "    CONSIDER act"
  , "    WHEN `reads the ledger` THEN"
  , "        RECORD d's `entries read` IS `entries in` (RECALL ALL OFFICIAL's `dinner status record`)"
  , "        `evening of` d"
  , "    WHEN `buys dinner` THEN"
  , "        COMMIT `dinner status record` IS taken"
  , "        `evening of` d"
  , "GIVEN d IS A Party"
  , "GIVETH A DEONTIC Party Act"
  , "`evening of` MEANS"
  , "    PARTY d"
  , "    MAY    act"
  , "    WITHIN 0 OF closing"
  , "    HENCE  `after` d act"
  , "GIVETH A DEONTIC Party Act"
  , "`the evening` MEANS"
  , "    EVERY d IN diners"
  , "        MAY    act"
  , "        WITHIN 0 OF closing"
  , "        UPON   EACH"
  , "        HENCE  `after` d act"
  , "GIVETH A DEONTIC Party Act"
  , "`the arrangement` MEANS"
  , "    COMMIT `dinner status record` IS opened"
  , "    HENCE `the evening`"
  -- X0: Alice reads twice, nobody buys
  , "#TRACE `the arrangement` AT 64800 WITH"
  , "    PARTY Alice DOES `reads the ledger` AT 65100"
  , "    PARTY Alice DOES `reads the ledger` AT 65220"
  -- X1: Alice reads; Bob buys later
  , "#TRACE `the arrangement` AT 64800 WITH"
  , "    PARTY Alice DOES `reads the ledger` AT 65100"
  , "    PARTY Bob   DOES `buys dinner`      AT 70000"
  -- X2: Alice reads, Bob buys, Alice reads
  , "#TRACE `the arrangement` AT 64800 WITH"
  , "    PARTY Alice DOES `reads the ledger` AT 65100"
  , "    PARTY Bob   DOES `buys dinner`      AT 65160"
  , "    PARTY Alice DOES `reads the ledger` AT 65220"
  -- X3: Alice alone
  , "#TRACE `the arrangement` AT 64800 WITH"
  , "    PARTY Alice DOES `reads the ledger` AT 65100"
  , "    PARTY Alice DOES `buys dinner`      AT 65160"
  , "    PARTY Alice DOES `reads the ledger` AT 65220"
  -- X4: Bob reads, Alice buys, Bob reads
  , "#TRACE `the arrangement` AT 64800 WITH"
  , "    PARTY Bob   DOES `reads the ledger` AT 65100"
  , "    PARTY Alice DOES `buys dinner`      AT 65160"
  , "    PARTY Bob   DOES `reads the ledger` AT 65220"
  ]

-- | The same, as the distributive form: no join line, and every member still
-- carries the HENCE.
distributive :: Text.Text -> Text.Text
distributive = Text.unlines . filter (/= "        UPON   EACH") . Text.lines . fork

-- ---------------------------------------------------------------------------
-- NORM-LOG-SPEC N12's last-write probe: two writes the ledger holds out of
-- time order, and a third operand that reads the latest

lastWrite :: Text.Text -> Text.Text
lastWrite compound = Text.unlines
  [ "DECLARE Party IS ONE OF P, Q, R"
  , "DECLARE Act IS ONE OF go"
  , "GIVETH A DEONTIC Party Act"
  , "`a` MEANS PARTY P MAY go WITHIN 100 HENCE COMMIT `x` IS 1 HENCE FULFILLED LEST FULFILLED"
  , "GIVETH A DEONTIC Party Act"
  , "`b` MEANS PARTY Q MAY go WITHIN 100 HENCE COMMIT `x` IS 2 HENCE FULFILLED LEST FULFILLED"
  , "GIVETH A DEONTIC Party Act"
  , "`c` MEANS PARTY R MAY go WITHIN 100 HENCE COMMIT `saw 1` IS ((RECALL OFFICIAL's `x`) EQUALS JUST 1) HENCE FULFILLED LEST FULFILLED"
  , "GIVETH A DEONTIC Party Act"
  , "`all three` MEANS " <> compound
  , "#TRACE `all three` AT 0 WITH"
  , "    PARTY Q DOES go AT 3"
  , "    PARTY P DOES go AT 20"
  , "    PARTY R DOES go AT 25"
  ]

-- ---------------------------------------------------------------------------
-- SEESAW's own example (EVERY-EACH-QUANTIFIER-SPEC §6.1.2, "What it does not
-- promise"): P waives at 4, and the other operand reads the waiver when it
-- starts, at 0

waiver :: Text.Text -> Text.Text
waiver compound = Text.unlines
  [ "DECLARE Party IS ONE OF P, Q"
  , "DECLARE Act IS ONE OF x, y"
  , "GIVETH A DEONTIC Party Act"
  , "`a` MEANS PARTY P MUST x WITHIN 5 HENCE RECORD `waived` IS TRUE HENCE FULFILLED"
  , "GIVETH A DEONTIC Party Act"
  , "`b` MEANS IF (RECALL P's `waived`) EQUALS JUST TRUE THEN FULFILLED ELSE PARTY Q MUST y WITHIN 3"
  , "GIVETH A DEONTIC Party Act"
  , "`both` MEANS " <> compound
  , "#TRACE `both` AT 0 WITH"
  , "    PARTY P DOES x AT 4"
  ]

-- ---------------------------------------------------------------------------
-- Two operands, no shared cell, and a fork whose members keep their records
-- in their own ledgers: nothing to warn about

noShared :: Text.Text
noShared = Text.unlines
  [ "DECLARE Party IS ONE OF P, Q"
  , "DECLARE Act IS ONE OF go"
  , "GIVETH A DEONTIC Party Act"
  , "`both` MEANS"
  , "    (PARTY P MAY go WITHIN 10 HENCE COMMIT `p went` IS TRUE HENCE COMMIT `p saw` IS ((RECALL OFFICIAL's `p went`) EQUALS JUST TRUE) HENCE FULFILLED LEST FULFILLED)"
  , "    RAND"
  , "    (PARTY Q MAY go WITHIN 10 HENCE COMMIT `q went` IS TRUE HENCE COMMIT `q saw` IS ((RECALL OFFICIAL's `q went`) EQUALS JUST TRUE) HENCE FULFILLED LEST FULFILLED)"
  , "#TRACE `both` AT 0 WITH"
  , "    PARTY P DOES go AT 1"
  , "    PARTY Q DOES go AT 1"
  ]

ownLedgers :: Text.Text
ownLedgers = Text.unlines
  [ "DECLARE Party IS ONE OF P, Q"
  , "DECLARE Act IS ONE OF go"
  , "GIVETH A DEONTIC Party Act"
  , "`each` MEANS"
  , "    EVERY d IN LIST P, Q"
  , "        MAY go"
  , "        WITHIN 10"
  , "        UPON EACH"
  , "        HENCE RECORD `went` IS TRUE HENCE RECORD `checked` IS ((RECALL `went`) EQUALS JUST TRUE) HENCE FULFILLED"
  , "#TRACE `each` AT 0 WITH"
  , "    PARTY P DOES go AT 1"
  , "    PARTY Q DOES go AT 1"
  ]

-- ---------------------------------------------------------------------------
-- Two sides that take ONE event: one makes a record at the event's stamp,
-- the other reads it at the same stamp. The trace gives no order between
-- them, so neither order of the operands may answer.

oneEvent :: Text.Text -> Text.Text
oneEvent compound = Text.unlines
  [ "DECLARE Party IS ONE OF P"
  , "DECLARE Act IS ONE OF go"
  , "GIVETH A DEONTIC Party Act"
  , "`writer` MEANS PARTY P MAY go WITHIN 10 HENCE COMMIT `x` IS TRUE HENCE FULFILLED LEST FULFILLED"
  , "GIVETH A DEONTIC Party Act"
  , "`reader` MEANS PARTY P MAY go PROVIDED (RECALL OFFICIAL's `x`) EQUALS NOTHING WITHIN 10 HENCE COMMIT `first` IS TRUE HENCE FULFILLED LEST FULFILLED"
  , "GIVETH A DEONTIC Party Act"
  , "`both` MEANS " <> compound
  , "#TRACE `both` AT 0 WITH"
  , "    PARTY P DOES go AT 1"
  ]

-- ---------------------------------------------------------------------------
-- One event, two instants: the event at 9 reveals that P missed a deadline
-- at 5, and P's LEST records the lapse at 5; Q's act at 9 relies on the lapse.
-- In time order Q sees it. With the lapse on the left, the left side takes
-- the event first and Q does see it; with it on the right, Q has read before
-- the lapse was recorded, and that order is refused, not answered.

lapse :: Text.Text -> Text.Text
lapse compound = Text.unlines
  [ "DECLARE Party IS ONE OF P, Q"
  , "DECLARE Act IS ONE OF a, b"
  , "GIVETH A DEONTIC Party Act"
  , "`lapse` MEANS PARTY P MUST a WITHIN 5 HENCE FULFILLED LEST COMMIT `lapsed` IS TRUE HENCE FULFILLED"
  , "GIVETH A DEONTIC Party Act"
  , "`relies` MEANS PARTY Q MAY b PROVIDED (RECALL OFFICIAL's `lapsed`) EQUALS JUST TRUE WITHIN 100 HENCE COMMIT `relied` IS TRUE HENCE FULFILLED LEST FULFILLED"
  , "GIVETH A DEONTIC Party Act"
  , "`both` MEANS " <> compound
  , "#TRACE `both` AT 0 WITH"
  , "    PARTY Q DOES b AT 9"
  ]

-- ---------------------------------------------------------------------------
-- An operand that goes over events its compound has already taken: a barrier
-- (its second member and its join) or an ROR (its right operand) inside one
-- side of a RAND. Bob signs at 1, then W records x at 1, then Alice signs at
-- 1: in time order Bob's PROVIDED holds and Alice's does not. The barrier
-- runs Alice's member first, over all three events, and then Bob's, over the
-- same events again, after W has recorded x; so Bob's read at 1 must not be
-- ordered after W's record by the count of events taken. Refused, not
-- answered; with W's record at 0 instead, the instants order it.

barrierRescan :: Text.Text -> Text.Text -> Text.Text
barrierRescan compound writerAt = Text.unlines
  [ "DECLARE Actor IS ONE OF"
  , "    Writer HAS name IS A STRING"
  , "    Tenant HAS name IS A STRING"
  , "DECLARE Action IS ONE OF"
  , "    Sign HAS signer IS AN Actor"
  , "    Go   HAS who    IS AN Actor"
  , "w MEANS Writer OF \"W\""
  , "alice MEANS Tenant OF \"Alice\""
  , "bob MEANS Tenant OF \"Bob\""
  , "tenants MEANS LIST alice, bob"
  , "GIVETH A DEONTIC Actor Action"
  , "`signing` MEANS"
  , "    EVERY Tenant t IN tenants"
  , "        MUST   Sign t PROVIDED (RECALL OFFICIAL's `x`) EQUALS NOTHING"
  , "        WITHIN 10"
  , "        ONCE   ALL HAVE"
  , "        HENCE  (COMMIT `all signed` IS TRUE HENCE FULFILLED)"
  , "        LEST   FULFILLED"
  , "GIVETH A DEONTIC Actor Action"
  , "`writer` MEANS PARTY w MAY Go w WITHIN 10 HENCE COMMIT `x` IS TRUE HENCE FULFILLED LEST FULFILLED"
  , "GIVETH A DEONTIC Actor Action"
  , "`both` MEANS " <> compound
  , "#TRACE `both` AT 0 WITH"
  , "  PARTY bob   DOES Sign bob   AT 1"
  , "  PARTY w     DOES Go w       AT " <> writerAt
  , "  PARTY alice DOES Sign alice AT 1"
  ]

-- The same with an ROR whose left operand never finishes, so its right
-- operand goes over the events again; W acts twice, so the compound has taken
-- more events than it had at W's record by the time the right operand reads.
rorRescan :: Text.Text -> Text.Text
rorRescan compound = Text.unlines
  [ "DECLARE Party IS ONE OF P, Q, W"
  , "DECLARE Act IS ONE OF a, q, go"
  , "GIVETH A DEONTIC Party Act"
  , "`left` MEANS PARTY P MUST a WITHIN 10 HENCE FULFILLED LEST FULFILLED"
  , "GIVETH A DEONTIC Party Act"
  , "`right` MEANS PARTY Q MAY q PROVIDED (RECALL OFFICIAL's `x`) EQUALS NOTHING WITHIN 10 HENCE COMMIT `q accepted` IS TRUE HENCE FULFILLED LEST FULFILLED"
  , "GIVETH A DEONTIC Party Act"
  , "`writer` MEANS PARTY W MAY go WITHIN 10 HENCE COMMIT `x` IS TRUE HENCE FULFILLED LEST FULFILLED"
  , "GIVETH A DEONTIC Party Act"
  , "`all` MEANS " <> compound
  , "#TRACE `all` AT 0 WITH"
  , "    PARTY Q DOES q AT 1"
  , "    PARTY W DOES go AT 1"
  , "    PARTY W DOES go AT 1"
  ]

-- | An ROR inside a RAND. @b@ records @x@ at 10; @a@ is fulfilled at 20; @c@
-- reads @x@ at 30. Run @a ROR b@, L4 never runs @b@, so @c@ cannot see the
-- record; run @b ROR a@, it does. (A review probe of 2026-11-13.)
rorInRand :: Text.Text -> Text.Text
rorInRand compound = Text.unlines
  [ "DECLARE Party IS ONE OF P, Q, R"
  , "DECLARE Act IS ONE OF actA, actB, actZ, actR"
  , "GIVETH A DEONTIC Party Act"
  , "`a` MEANS PARTY P MUST actA WITHIN 100"
  , "GIVETH A DEONTIC Party Act"
  , "`b` MEANS PARTY Q MAY actB WITHIN 100 HENCE COMMIT `x` IS TRUE HENCE `z` LEST FULFILLED"
  , "GIVETH A DEONTIC Party Act"
  , "`z` MEANS PARTY Q MUST actZ WITHIN 100"
  , "GIVETH A DEONTIC Party Act"
  , "`c` MEANS PARTY R MUST actR PROVIDED (RECALL OFFICIAL's `x`) EQUALS JUST TRUE WITHIN 40 HENCE COMMIT `c saw x` IS TRUE HENCE FULFILLED"
  , "GIVETH A DEONTIC Party Act"
  , "`whole` MEANS " <> compound
  , "#TRACE `whole` AT 0 WITH"
  , "    PARTY Q DOES actB AT 10"
  , "    PARTY P DOES actA AT 20"
  , "    PARTY R DOES actR AT 30"
  , "    PARTY P DOES actA AT 50"
  ]

-- | An ROR whose first alternative reads a cell its second can record: @reads@
-- reads @x@ at 10 and is fulfilled; @writes@ would record @x@ at 5.
rorSelf :: Text.Text -> Text.Text
rorSelf compound = Text.unlines
  [ "DECLARE Party IS ONE OF P, Q"
  , "DECLARE Act IS ONE OF go, w"
  , "GIVETH A DEONTIC Party Act"
  , "`reads` MEANS PARTY P MUST go PROVIDED (RECALL OFFICIAL's `x`) EQUALS NOTHING WITHIN 100"
  , "GIVETH A DEONTIC Party Act"
  , "`writes` MEANS PARTY Q MAY w WITHIN 100 HENCE COMMIT `x` IS TRUE HENCE FULFILLED LEST FULFILLED"
  , "GIVETH A DEONTIC Party Act"
  , "`whole` MEANS " <> compound
  , "#TRACE `whole` AT 0 WITH"
  , "    PARTY Q DOES w AT 5"
  , "    PARTY P DOES go AT 10"
  ]

-- | 'rorSelf' with the record made as a recipient-qualified @RECORD Q's@ and
-- read as @RECALL Q's@, so the write is an ADVISE: the same refusal and the
-- same warning, naming the write by that verb.
rorSelfRecipient :: Text.Text -> Text.Text
rorSelfRecipient =
  Text.replace "RECALL OFFICIAL's `x`" "RECALL Q's `x`"
    . Text.replace "COMMIT `x` IS TRUE" "RECORD Q's `x` IS TRUE"
    . rorSelf

-- | 'rorSelf' on a dated trace (Time Units U4): the same events on 5 and
-- 10 June 2026, so the refusal names its instants as dates.
rorSelfDated :: Text.Text
rorSelfDated = Text.unlines
  [ "DECLARE Party IS ONE OF P, Q"
  , "DECLARE Act IS ONE OF go, w"
  , "GIVETH A DEONTIC Party Act"
  , "`reads` MEANS PARTY P MUST go PROVIDED (RECALL OFFICIAL's `x`) EQUALS NOTHING WITHIN 100"
  , "GIVETH A DEONTIC Party Act"
  , "`writes` MEANS PARTY Q MAY w WITHIN 100 HENCE COMMIT `x` IS TRUE HENCE FULFILLED LEST FULFILLED"
  , "GIVETH A DEONTIC Party Act"
  , "`whole` MEANS `reads` ROR `writes`"
  , "#TRACE `whole` AT (DATE_FROM_DMY 1 6 2026) WITH"
  , "    PARTY Q DOES w AT (DATE_FROM_DMY 5 6 2026)"
  , "    PARTY P DOES go AT (DATE_FROM_DMY 10 6 2026)"
  ]

-- | An ROR armed at 20, after the other side of the RAND read the cell at 5.
rorLate :: Text.Text -> Text.Text
rorLate compound = Text.unlines
  [ "DECLARE Party IS ONE OF P, Q, R"
  , "DECLARE Act IS ONE OF go, actA, actB, actR"
  , "GIVETH A DEONTIC Party Act"
  , "`c` MEANS PARTY R MUST actR PROVIDED (RECALL OFFICIAL's `x`) EQUALS NOTHING WITHIN 100"
  , "GIVETH A DEONTIC Party Act"
  , "`a` MEANS PARTY P MUST actA WITHIN 100"
  , "GIVETH A DEONTIC Party Act"
  , "`b` MEANS PARTY Q MAY actB WITHIN 100 HENCE COMMIT `x` IS TRUE HENCE FULFILLED LEST FULFILLED"
  , "GIVETH A DEONTIC Party Act"
  , "`armer` MEANS PARTY P MUST go WITHIN 100 HENCE (`a` ROR `b`)"
  , "GIVETH A DEONTIC Party Act"
  , "`whole` MEANS " <> compound
  , "#TRACE `whole` AT 0 WITH"
  , "    PARTY R DOES actR AT 5"
  , "    PARTY P DOES go AT 20"
  , "    PARTY P DOES actA AT 30"
  ]

-- | Two sides of a RAND record one cell while taking one event, and nothing
-- inside the RAND reads it. @w1@ and @w3@ record the same value, @w2@ another.
twoWriters :: Text.Text -> Text.Text
twoWriters compound = Text.unlines
  [ "DECLARE Party IS ONE OF P"
  , "DECLARE Act IS ONE OF go"
  , "GIVETH A DEONTIC Party Act"
  , "`w1` MEANS PARTY P MAY go WITHIN 100 HENCE COMMIT `x` IS 1 HENCE FULFILLED LEST FULFILLED"
  , "GIVETH A DEONTIC Party Act"
  , "`w2` MEANS PARTY P MAY go WITHIN 100 HENCE COMMIT `x` IS 2 HENCE FULFILLED LEST FULFILLED"
  , "GIVETH A DEONTIC Party Act"
  , "`w3` MEANS PARTY P MAY go WITHIN 100 HENCE COMMIT `x` IS 1 HENCE FULFILLED LEST FULFILLED"
  , "GIVETH A DEONTIC Party Act"
  , "`whole` MEANS " <> compound
  , "#TRACE `whole` AT 0 WITH"
  , "    PARTY P DOES go AT 10"
  ]

-- | One event at 10, and nothing inside the RAND reads @x@. Taking it,
-- @settler@ finds its deadline of 2 has passed and records @x@ = 1 at 2;
-- @matcher@ takes the act and records @x@ = 2 at 10. In time, 1 then 2, so
-- the last entry is 2 (NORM-LOG-SPEC N20: every deadline is settled before
-- the event is matched).
lateRecord :: Text.Text -> Text.Text
lateRecord compound = Text.unlines
  [ "DECLARE Party IS ONE OF P"
  , "DECLARE Act IS ONE OF go, stay"
  , "GIVETH A DEONTIC Party Act"
  , "`matcher` MEANS PARTY P MAY go WITHIN 100 HENCE COMMIT `x` IS 2 HENCE FULFILLED LEST FULFILLED"
  , "GIVETH A DEONTIC Party Act"
  , "`settler` MEANS PARTY P MUST stay WITHIN 2 HENCE FULFILLED LEST (COMMIT `x` IS 1 HENCE FULFILLED)"
  , "GIVETH A DEONTIC Party Act"
  , "`whole` MEANS " <> compound
  , "#TRACE `whole` AT 0 WITH"
  , "    PARTY P DOES go AT 10"
  ]

-- | legalese/l4-ide#1252: two sides record one cell, and another clause reads
-- it. @w1@ and @w3@ record @x@ as 1 and @w2@ records it as 2, each taking the
-- event @go@ at 10. The @reader@ takes @act@, at 10 when @act@ is @go@ (the
-- read is then at the event of the records) and at 20 when it is @look@ (the
-- read is later), and records in @saw@ what @recalled@ read of @x@.
readAfterWriters :: Text.Text -> Text.Text -> Text.Text -> Text.Text
readAfterWriters act recalled compound = Text.unlines $
  [ "DECLARE Party IS ONE OF P"
  , "DECLARE Act IS ONE OF go, look"
  , "GIVETH A DEONTIC Party Act"
  , "`w1` MEANS PARTY P MAY go WITHIN 100 HENCE COMMIT `x` IS 1 HENCE FULFILLED LEST FULFILLED"
  , "GIVETH A DEONTIC Party Act"
  , "`w2` MEANS PARTY P MAY go WITHIN 100 HENCE COMMIT `x` IS 2 HENCE FULFILLED LEST FULFILLED"
  , "GIVETH A DEONTIC Party Act"
  , "`w3` MEANS PARTY P MAY go WITHIN 100 HENCE COMMIT `x` IS 1 HENCE FULFILLED LEST FULFILLED"
  , "GIVETH A DEONTIC Party Act"
  , "`reader` MEANS PARTY P MAY " <> act <> " WITHIN 100 HENCE COMMIT `saw` IS " <> recalled <> " HENCE FULFILLED LEST FULFILLED"
  , "GIVETH A DEONTIC Party Act"
  , "`whole` MEANS " <> compound
  , "#TRACE `whole` AT 0 WITH"
  , "    PARTY P DOES go AT 10"
  ]
  <> [ "    PARTY P DOES look AT 20" | act /= "go" ]

-- | 'lateRecord' with the same value from both sides, and a @reader@ that
-- takes @look@ at 20 and records what it read of @x@ in @saw@. The records
-- are in the ledger in the order @matcher@'s (at 10), @settler@'s (at 2) when
-- the compound is @matcher RAND settler@.
lateEqualRecords :: Text.Text -> Text.Text -> Text.Text
lateEqualRecords recalled compound = Text.unlines
  [ "DECLARE Party IS ONE OF P"
  , "DECLARE Act IS ONE OF go, stay, look"
  , "GIVETH A DEONTIC Party Act"
  , "`matcher` MEANS PARTY P MAY go WITHIN 100 HENCE COMMIT `x` IS 1 HENCE FULFILLED LEST FULFILLED"
  , "GIVETH A DEONTIC Party Act"
  , "`settler` MEANS PARTY P MUST stay WITHIN 2 HENCE FULFILLED LEST (COMMIT `x` IS 1 HENCE FULFILLED)"
  , "GIVETH A DEONTIC Party Act"
  , "`reader` MEANS PARTY P MAY look WITHIN 100 HENCE COMMIT `saw` IS " <> recalled <> " HENCE FULFILLED LEST FULFILLED"
  , "GIVETH A DEONTIC Party Act"
  , "`whole` MEANS " <> compound
  , "#TRACE `whole` AT 0 WITH"
  , "    PARTY P DOES go AT 10"
  , "    PARTY P DOES look AT 20"
  ]

-- | legalese/l4-ide#1264: a rule with no input that reads a record, used on
-- both sides of a compound. The writer's side records @a@ and asks @noted@;
-- the reader's side asks @noted@ in its guard, on the same act. Written in
-- place, the two reads and the record are refused (one instant, no order); a
-- name used to serve the second use from the answer the first had, and the
-- check, which sees only reads that are made, never saw it.
namedReadSrc :: Text.Text -> Text.Text
namedReadSrc = namedReadSrcAt ["    PARTY P DOES x AT 1"]

-- | The same rules and a trace of the given events.
namedReadSrcAt :: [Text.Text] -> Text.Text -> Text.Text
namedReadSrcAt events compound = Text.unlines $
  [ "DECLARE Who IS ONE OF P, Q"
  , "DECLARE Act IS ONE OF x, y"
  , "GIVETH A BOOLEAN"
  , "`noted` MEANS (RECALL OFFICIAL's `a`) EQUALS (JUST 1)"
  , "GIVETH A DEONTIC Who Act"
  , "`writer, by name` MEANS PARTY P MAY x HENCE (COMMIT `a` IS 1 HENCE (IF `noted` THEN FULFILLED ELSE (BREACH BY P BECAUSE \"own record not seen\")))"
  , "GIVETH A DEONTIC Who Act"
  , "`writer, in place` MEANS PARTY P MAY x HENCE (COMMIT `a` IS 1 HENCE (IF (RECALL OFFICIAL's `a`) EQUALS (JUST 1) THEN FULFILLED ELSE (BREACH BY P BECAUSE \"own record not seen\")))"
  , "GIVETH A DEONTIC Who Act"
  , "`reader, by name` MEANS PARTY P MUST x PROVIDED `noted` WITHIN 5 HENCE FULFILLED"
  , "GIVETH A DEONTIC Who Act"
  , "`reader, in place` MEANS PARTY P MUST x PROVIDED (RECALL OFFICIAL's `a`) EQUALS (JUST 1) WITHIN 5 HENCE FULFILLED"
  , "GIVETH A DEONTIC Who Act"
  , "`reader twice` MEANS PARTY P MAY x HENCE (IF `noted` THEN FULFILLED ELSE (IF `noted` THEN FULFILLED ELSE (BREACH BY P BECAUSE \"no record\")))"
  , "GIVETH A BOOLEAN"
  , "`noted and tally` MEANS ((RECALL OFFICIAL's `a`) EQUALS (JUST 1)) AND ((COMMIT `b` IS 7) EQUALS 7)"
  , "GIVETH A BOOLEAN"
  , "`ready` MEANS `noted and tally` AND TRUE"
  , "GIVETH A DEONTIC Who Act"
  , "`writer, via ready` MEANS PARTY P MAY x HENCE (COMMIT `a` IS 1 HENCE (IF `ready` THEN FULFILLED ELSE (BREACH BY P BECAUSE \"own record not seen\")))"
  , "GIVETH A DEONTIC Who Act"
  , "`reader, via ready` MEANS PARTY P MUST x PROVIDED `ready` WITHIN 5 HENCE FULFILLED"
  , "GIVETH A DEONTIC Who Act"
  , "`writer, tally` MEANS PARTY P MAY x HENCE (COMMIT `a` IS 1 HENCE (IF `noted and tally` THEN FULFILLED ELSE (BREACH BY P BECAUSE \"own record not seen\")))"
  , "GIVETH A DEONTIC Who Act"
  , "`reader, tally` MEANS PARTY P MUST x PROVIDED `noted and tally` WITHIN 5 HENCE FULFILLED"
  , "GIVETH A DEONTIC Who Act"
  , "`quiet` MEANS PARTY Q MAY y WITHIN 5 HENCE FULFILLED"
  , "GIVETH A DEONTIC Who Act"
  , "`twice by name` MEANS PARTY P MAY x HENCE (IF `noted` THEN BREACH BY P BECAUSE \"first\" ELSE (IF `noted` THEN BREACH BY P BECAUSE \"second\" ELSE FULFILLED))"
  , "GIVETH A DEONTIC Who Act"
  , "`writes later` MEANS PARTY P MAY y HENCE (COMMIT `a` IS 1 HENCE FULFILLED)"
  , "GIVETH A DEONTIC Who Act"
  , "`whole` MEANS " <> compound
  , "#TRACE `whole` AT 0 WITH"
  ] <> events

spec :: Spec
spec = describe "operands that read each other's records (smucclaw/l4-ide#1069)" do
  describe "a RAND's operands in step" do
    it "answers the issue's file in time order: Bob's purchase at 11 is seen by Alice at 12" do
      for_ ["`Alice's evening` RAND `Bob's evening`", "`Bob's evening` RAND `Alice's evening`"] \ compound -> do
        outs <- run (dinner compound)
        case outs of
          [o] -> do
            (compound, isRefused o) `shouldBe` (compound, False)
            (compound, entriesOf "open at acceptance" o) `shouldBe` (compound, ["COMMIT `open at acceptance` IS FALSE   [party=Alice, source=COMMIT, at=2026-01-01T00:00:00Z]"])
          _ -> expectationFailure ("expected one directive, got " <> show outs)

    it "keeps the official record in the order of the events, whichever side is written first" do
      [ab] <- run (dinner "`Alice's evening` RAND `Bob's evening`")
      [ba] <- run (dinner "`Bob's evening` RAND `Alice's evening`")
      ledgerOf ab `shouldBe` ledgerOf ba
      map (Text.takeWhile (/= '[')) (entriesOf "dinner status record" ab <> entriesOf "dinners bought" ab)
        `shouldBe` [ "COMMIT `dinner status record` IS opened   ", "COMMIT `dinner status record` IS taken   ", "COMMIT `dinners bought` IS `dinner for two`   " ]

    it "lets a record made on either side be read on the other from the next event on (N10: writer before reader)" do
      for_ ["`notice` OP `possession`", "`possession` OP `notice`"] \ order -> do
        outs <- run (notice "RAND" order noticeThenClaim)
        (order, map isRefused outs) `shouldBe` (order, [False])
        (order, concatMap (entriesOf "possession sought") outs) `shouldBe` (order, ["COMMIT `possession sought` IS TRUE   [party=Landlord, source=COMMIT, at=2026-01-01T00:00:00Z]"])

    it "orders a read and a sibling's record at one instant by the trace's order of their two events" do
      let noticeFirst = [ "PARTY Landlord DOES `gives notice` AT 10", "PARTY Landlord DOES `seeks possession` AT 10" ]
          claimFirst  = [ "PARTY Landlord DOES `seeks possession` AT 10", "PARTY Landlord DOES `gives notice` AT 10" ]
      for_ ["`notice` OP `possession`", "`possession` OP `notice`"] \ order -> do
        seen <- run (notice "RAND" order noticeFirst)
        unseen <- run (notice "RAND" order claimFirst)
        (order, map isRefused (seen <> unseen)) `shouldBe` (order, [False, False])
        (order, length (concatMap (entriesOf "possession sought") seen)) `shouldBe` (order, 1)
        (order, concatMap (entriesOf "possession sought") unseen) `shouldBe` (order, [])

    it "refuses a read and a sibling's record made at one instant while both sides take the same event, either way round (N19 rules an answer; refused until it is built)" do
      left <- run (oneEvent "`writer` RAND `reader`")
      right <- run (oneEvent "`reader` RAND `writer`")
      case (left, right) of
        ([l], [r]) -> do
          l `shouldMention` ["read each other's records", "OFFICIAL's `x`", "at 1", "own instant", "in step"]
          r `shouldMention` ["read each other's records", "OFFICIAL's `x`", "at 1", "at the same instant", "in step"]
        _ -> expectationFailure ("expected one directive each, got " <> show (left, right))

    it "within one event, answers when the left side's record is the earlier, and refuses the other order (N20 rules an answer for it; refused until it is built)" do
      seen <- run (lapse "`lapse` RAND `relies`")
      refused <- run (lapse "`relies` RAND `lapse`")
      case (seen, refused) of
        ([s'], [r]) -> do
          entriesOf "relied" s' `shouldBe` ["COMMIT `relied` IS TRUE   [party=Q, source=COMMIT, at=2026-01-01T00:00:00Z]"]
          r `shouldMention` ["read each other's records", "`relies` read", "at 9", "at 5", "should have seen", "in step"]
        _ -> expectationFailure ("expected one directive each, got " <> show (seen, refused))

    it "runs an EVERY … UPON EACH in step: each member's read sees the purchases made before it, in either roll order" do
      ab <- run (fork "Alice, Bob")
      ba <- run (fork "Bob, Alice")
      (map isRefused ab, map isRefused ba) `shouldBe` (replicate 5 False, replicate 5 False)
      -- X2: Alice reads at 65100, Bob buys at 65160, Alice reads at 65220
      for_ [("Alice, Bob" :: Text.Text, ab), ("Bob, Alice", ba)] \ (roll, outs) ->
        (roll, map (Text.takeWhile (/= '[')) (entriesOf "entries read" (outs !! 2)))
          `shouldBe` (roll, ["ADVISE `entries read` IS 1   ", "ADVISE `entries read` IS 2   "])
      map ledgerOf ab `shouldBe` map ledgerOf ba

    it "runs the distributive EVERY (no UPON EACH line) the same way, since it folds its members the same way" do
      ab <- run (distributive "Alice, Bob")
      ba <- run (distributive "Bob, Alice")
      (map isRefused ab, map isRefused ba) `shouldBe` (replicate 5 False, replicate 5 False)
      map (Text.takeWhile (/= '[')) (entriesOf "entries read" (ab !! 2))
        `shouldBe` ["ADVISE `entries read` IS 1   ", "ADVISE `entries read` IS 2   "]
      map ledgerOf ab `shouldBe` map ledgerOf ba

    it "reads the latest of two records made out of operand order (N12's probe), in either order" do
      for_ ["`a` RAND `b` RAND `c`", "`b` RAND `a` RAND `c`", "`c` RAND `b` RAND `a`"] \ compound -> do
        outs <- run (lastWrite compound)
        (compound, concatMap (entriesOf "saw 1") outs) `shouldBe` (compound, ["COMMIT `saw 1` IS TRUE   [party=R, source=COMMIT, at=2026-01-01T00:00:00Z]"])

    it "keeps SEESAW's example BREACHED either way round: the waiver at 4 comes after the read at 0" do
      for_ ["`a` RAND `b`", "`b` RAND `a`"] \ compound -> do
        outs <- run (waiver compound)
        case outs of
          [Ran v _] -> (compound, "BREACH" `Text.isInfixOf` Text.toUpper v) `shouldBe` (compound, True)
          _ -> expectationFailure ("expected one breached directive, got " <> show outs)

    it "lets operands with no shared cell, and fork members with their own ledgers, run" do
      a <- run noShared
      b <- run ownLedgers
      (a <> b) `shouldSatisfy` (not . any isRefused)

    it "does not order by the count of events an access inside a barrier that goes over events again (refused at one instant, either way round)" do
      for_ ["`signing` RAND `writer`", "`writer` RAND `signing`"] \ compound -> do
        outs <- run (barrierRescan compound "1")
        case outs of
          [o] -> o `shouldMention` ["read each other's records", "OFFICIAL's `x`", "at 1", "ONCE ALL HAVE"]
          _ -> expectationFailure ("expected one directive, got " <> show outs)
        early <- run (barrierRescan compound "0")
        (compound, map isRefused early) `shouldBe` (compound, [False])

    it "does not order by the count of events an access inside an ROR's right operand (refused at one instant, either way round)" do
      for_ ["(`left` ROR `right`) RAND `writer`", "`writer` RAND (`left` ROR `right`)"] \ compound -> do
        outs <- run (heldBack (rorRescan compound))
        case outs of
          [o] -> o `shouldMention` ["read each other's records", "OFFICIAL's `x`", "at 1"]
          _ -> expectationFailure ("expected one directive, got " <> show outs)

    it "runs in step under an evaluation trace too, so a traced run gives the untraced answer" do
      for_ ["`notice` OP `possession`", "`possession` OP `notice`"] \ order -> do
        traced <- runWith (fullTracePolicy defaultGraphVizOptions) (notice "RAND" order noticeThenClaim)
        untraced <- run (notice "RAND" order noticeThenClaim)
        (order, map isRefused traced) `shouldBe` (order, [False])
        (order, map ledgerOf traced) `shouldBe` (order, map ledgerOf untraced)
        (order, concatMap (entriesOf "possession sought") traced) `shouldBe` (order, ["COMMIT `possession sought` IS TRUE   [party=Landlord, source=COMMIT, at=2026-01-01T00:00:00Z]"])

    it "stops when two sides record different values of one cell at one event, either way round (N19)" do
      for_ ["`w1` RAND `w2`", "`w2` RAND `w1`"] \ compound -> do
        outs <- run (twoWriters compound)
        (compound, map stoppedWith outs) `shouldBe` (compound, [Just "record one cell with different values at one event"])

    it "lets two sides record the same value of one cell at one event (N19: equal values are not an error)" do
      outs <- run (twoWriters "`w1` RAND `w3`")
      map isRefused outs `shouldBe` [False]
      map (Text.takeWhile (/= '[')) (concatMap (entriesOf "x") outs) `shouldBe` ["COMMIT `x` IS 1   ", "COMMIT `x` IS 1   "]

    it "answers a plain RECALL made after two sides recorded the same value at one event, however the sides are written (#1252)" do
      for_ [ "(`w1` RAND `w3`) RAND `reader`", "`reader` RAND (`w1` RAND `w3`)", "`w1` RAND (`w3` RAND `reader`)" ] \ compound -> do
        outs <- run (readAfterWriters "look" "(RECALL OFFICIAL's `x`)" compound)
        (compound, map isRefused outs) `shouldBe` (compound, [False])
        (compound, map (Text.strip . Text.takeWhile (/= '[')) (concatMap (entriesOf "saw") outs)) `shouldBe` (compound, ["COMMIT `saw` IS JUST OF 1"])

    it "still stops, at the write, when the two sides record different values, with a later reader in the compound (#1252)" do
      for_ [ "(`w1` RAND `w2`) RAND `reader`", "`reader` RAND (`w2` RAND `w1`)" ] \ compound -> do
        outs <- run (readAfterWriters "look" "(RECALL OFFICIAL's `x`)" compound)
        (compound, map stoppedWith outs) `shouldBe` (compound, [Just "record one cell with different values at one event"])

    it "still refuses a read made at the event where two sides record the same value (N19: a match does not see what a sibling records while matching the same event)" do
      for_ [ "(`w1` RAND `w3`) RAND `reader`", "`reader` RAND (`w1` RAND `w3`)" ] \ compound -> do
        outs <- run (readAfterWriters "go" "(RECALL OFFICIAL's `x`)" compound)
        for_ outs (`shouldMention` ["read each other's records"])

    it "answers a plain RECALL made after two equal records that landed out of time order, however the sides are written (#1252)" do
      for_ [ "(`matcher` RAND `settler`) RAND `reader`", "`reader` RAND (`settler` RAND `matcher`)" ] \ compound -> do
        outs <- run (lateEqualRecords "(RECALL OFFICIAL's `x`)" compound)
        (compound, map isRefused outs) `shouldBe` (compound, [False])
        (compound, map (Text.strip . Text.takeWhile (/= '[')) (concatMap (entriesOf "saw") outs)) `shouldBe` (compound, ["COMMIT `saw` IS JUST OF 1"])

    -- ruled by Meng 2026-12-24 (NORM-LOG-SPEC N19): two records, one on each
    -- side, are two records, and a RECALL ALL lists both
    it "answers a RECALL ALL made after two equal records with both, however the sides are written (#1252)" do
      for_ [ "(`w1` RAND `w3`) RAND `reader`", "`reader` RAND (`w1` RAND `w3`)" ] \ compound -> do
        outs <- run (readAfterWriters "look" "(RECALL ALL OFFICIAL's `x`)" compound)
        (compound, map isRefused outs) `shouldBe` (compound, [False])
        (compound, map (Text.strip . Text.takeWhile (/= '[')) (concatMap (entriesOf "saw") outs)) `shouldBe` (compound, ["COMMIT `saw` IS LIST 1, 1"])

    it "answers it with both when the two equal records landed out of time order, however the sides are written (#1252)" do
      for_ [ "(`matcher` RAND `settler`) RAND `reader`", "`reader` RAND (`settler` RAND `matcher`)" ] \ compound -> do
        outs <- run (lateEqualRecords "(RECALL ALL OFFICIAL's `x`)" compound)
        (compound, map isRefused outs) `shouldBe` (compound, [False])
        (compound, map (Text.strip . Text.takeWhile (/= '[')) (concatMap (entriesOf "saw") outs)) `shouldBe` (compound, ["COMMIT `saw` IS LIST 1, 1"])

    -- ruled for an "and" only: across an ROR the refusal stays, assumed and not
    -- ruled, with the hint about equal records
    it "still refuses a RECALL ALL over two equal records made on the two alternatives of an ROR, and says what to do (#1252)" do
      for_ [ "(`w1` ROR `w3`) RAND `reader`", "`reader` RAND (`w1` ROR `w3`)" ] \ compound -> do
        outs <- run (readAfterWriters "look" "(RECALL ALL OFFICIAL's `x`)" compound)
        for_ outs (`shouldMention` ["read each other's records", "carry the same value", "plain RECALL", "still refused over the two alternatives of an ROR", "number the copies"])

    it "answers a plain RECALL over the same two alternatives of an ROR (#1258)" do
      for_ [ "(`w1` ROR `w3`) RAND `reader`" ] \ compound -> do
        outs <- run (readAfterWriters "look" "(RECALL OFFICIAL's `x`)" compound)
        (compound, map isRefused outs) `shouldBe` (compound, [False])

    it "does not say that to a RECALL ALL refused for another reason (#1252)" do
      outs <- run (readAfterWriters "go" "(RECALL ALL OFFICIAL's `x`)" "(`w1` RAND `w3`) RAND `reader`")
      for_ outs \ o -> case o of
        Stopped m -> ("number the copies" `Text.isInfixOf` m) `shouldBe` False
        Ran _ _   -> expectationFailure "expected a refusal"

    it "still refuses a RECALL ALL made at the event of the records, for what it would see from its own instant (#1252)" do
      outs <- run (readAfterWriters "go" "(RECALL ALL OFFICIAL's `x`)" "(`w1` RAND `w3`) RAND `reader`")
      for_ outs (`shouldMention` ["read each other's records"])

    it "still refuses a RECALL ALL over two different values (#1252)" do
      for_ [ "(`w1` RAND `w2`) RAND `reader`", "`reader` RAND (`w1` RAND `w2`)" ] \ compound -> do
        outs <- run (readAfterWriters "look" "(RECALL ALL OFFICIAL's `x`)" compound)
        for_ outs \ o -> o `shouldSatisfy` isRefused

    it "refuses a record that lands after a sibling's record from a later instant, and answers the order that makes them in time (N10's option B, until N20's settle-first is built)" do
      ms <- run (lateRecord "`matcher` RAND `settler`")
      sm <- run (lateRecord "`settler` RAND `matcher`")
      map stoppedWith ms `shouldBe` [Just "record one cell out of time order"]
      map isRefused sm `shouldBe` [False]
      map (Text.takeWhile (/= '[')) (concatMap (entriesOf "x") sm) `shouldBe` ["COMMIT `x` IS 1   ", "COMMIT `x` IS 2   "]

    it "refuses a read that a name serves from the answer it already has, as the read written in place is refused, whichever side is first and for a RAND and an ROR (#1264)" do
      for_ ["RAND", "ROR"] \ op ->
        for_ [ ("`writer, by name`", "`reader, by name`"), ("`writer, in place`", "`reader, in place`")
             , ("`reader, by name`", "`writer, by name`"), ("`reader, in place`", "`writer, in place`")
             , ("`writer, in place`", "`reader, by name`") ] \ (l, r) -> do
          outs <- run (namedReadSrc (l <> " " <> op <> " " <> r))
          for_ outs (`shouldMention` ["read each other's records"])

    it "refuses it too when the name also records, which is worked out once, or is used through another name, in either order (#1264)" do
      for_ ["RAND", "ROR"] \ op ->
        for_ [ ("`writer, tally`", "`reader, tally`"), ("`reader, tally`", "`writer, tally`")
             , ("`writer, via ready`", "`reader, via ready`"), ("`reader, via ready`", "`writer, via ready`") ] \ (l, r) -> do
          outs <- run (namedReadSrc (l <> " " <> op <> " " <> r))
          for_ outs (`shouldMention` ["read each other's records"])

    it "does not refuse a name used twice on one side beside a sibling that records the cell at a later event, as the read in place is not refused (#1264)" do
      for_ ["RAND", "ROR"] \ op -> do
        outs <- run (namedReadSrcAt ["    PARTY P DOES x AT 1", "    PARTY P DOES y AT 3"] ("`twice by name` " <> op <> " `writes later`"))
        map isRefused outs `shouldBe` [False]

    it "still serves a name its answer on the same side while nothing is recorded, and answers" do
      outs <- run (namedReadSrc "`reader twice` RAND `quiet`")
      map isRefused outs `shouldBe` [False]

  describe "an ROR whose sides record runs in step (N17, N18)" do
    it "answers a read on one side of a record the other makes, the same way round either way" do
      for_ ["`notice` OP `possession`", "`possession` OP `notice`"] \ order -> do
        outs <- run (notice "ROR" order noticeThenClaim)
        (order, map isRefused outs) `shouldBe` (order, [False])
        (order, concatMap (entriesOf "possession sought") outs) `shouldBe` (order, [])

    it "skips the dropped side's record in a read on the other side of a RAND, either way round" do
      for_ ["(`a` ROR `b`) RAND `c`", "(`b` ROR `a`) RAND `c`", "`c` RAND (`a` ROR `b`)", "`c` RAND (`b` ROR `a`)"] \ compound -> do
        outs <- run (rorInRand compound)
        (compound, map isRefused outs) `shouldBe` (compound, [False])
        (compound, concatMap (entriesOf "c saw x") outs) `shouldBe` (compound, [])
        (compound, concatMap (map ("RECALL skips it" `Text.isInfixOf`) . entriesOf "x") outs) `shouldBe` (compound, [True])

    it "settles for the alternative fulfilled first in the trace, however it is written" do
      for_ [rorSelf, rorSelfRecipient] \ fixture ->
        for_ ["`reads` ROR `writes`", "`writes` ROR `reads`"] \ compound -> do
          outs <- run (fixture compound)
          (compound, map isRefused outs) `shouldBe` (compound, [False])
      dated <- run rorSelfDated
      map isRefused dated `shouldBe` [False]

    it "orders an access in the ROR's right operand by the trace, as in any in-step compound" do
      for_ ["(`left` ROR `right`) RAND `writer`", "`writer` RAND (`left` ROR `right`)"] \ compound -> do
        outs <- run (rorRescan compound)
        (compound, map isRefused outs) `shouldBe` (compound, [False])

    it "is not warned about" do
      a <- warnings (notice "ROR" "`possession` OP `notice`" noticeThenClaim)
      b <- warnings (rorInRand "(`a` ROR `b`) RAND `c`")
      (a <> b) `shouldBe` []

  describe "an ROR held off the in-step path, run one operand after the other" do
    it "refuses an ROR whose left side read a record its right side makes earlier" do
      outs <- run (heldBack (notice "ROR" "`possession` OP `notice`" noticeThenClaim))
      case outs of
        [o] -> o `shouldMention` ["read each other's records", "an ROR", "over the whole trace", "what the read saw depends on which side L4 runs first", "does not do yet"]
        _ -> expectationFailure ("expected one directive, got " <> show outs)

    it "refuses a read on the other side of a RAND that the ROR's unrun alternative could have answered, and answers the order that runs it" do
      refused <- run (heldBack (rorInRand "(`a` ROR `b`) RAND `c`"))
      answered <- run (heldBack (rorInRand "(`b` ROR `a`) RAND `c`"))
      case (refused, answered) of
        ([r], [a']) -> do
          r `shouldMention` ["read each other's records", "`c` read OFFICIAL's `x` at 30", "`b`", "never ran", "`a`", "COMMIT, line 6"]
          isRefused a' `shouldBe` False
          map (Text.takeWhile (/= '[')) (entriesOf "x" a' <> entriesOf "c saw x" a') `shouldBe` ["COMMIT `x` IS TRUE   ", "COMMIT `c saw x` IS TRUE   "]
        _ -> expectationFailure ("expected one directive each, got " <> show (refused, answered))
      -- the reader on the left of the RAND, the ROR on the right
      swapped <- run (heldBack (rorInRand "`c` RAND (`a` ROR `b`)"))
      map isRefused swapped `shouldBe` [True]

    it "refuses a read in the fulfilled alternative that the unrun one could have answered" do
      refused <- run (heldBack (rorSelf "`reads` ROR `writes`"))
      answered <- run (heldBack (rorSelf "`writes` ROR `reads`"))
      case (refused, answered) of
        ([r], [a']) -> do
          r `shouldMention` ["read each other's records", "`reads` read OFFICIAL's `x` at 10", "`writes`", "never ran"]
          map (Text.takeWhile (/= '[')) (entriesOf "x" a') `shouldBe` ["COMMIT `x` IS TRUE   "]
        _ -> expectationFailure ("expected one directive each, got " <> show (refused, answered))

    it "names a recipient-qualified write by its printed verb, ADVISE, in the refusal" do
      refused <- run (heldBack (rorSelfRecipient "`reads` ROR `writes`"))
      case refused of
        [r] -> r `shouldMention` ["read each other's records", "`writes`", "never ran", "(ADVISE, line 6)"]
        _ -> expectationFailure ("expected one directive, got " <> show refused)

    it "names a dated trace's instants as dates (Time Units U4)" do
      refused <- run (heldBack rorSelfDated)
      case refused of
        [r] -> r `shouldMention` ["read each other's records", "`reads` read OFFICIAL's `x` at 2026-06-10, Wednesday", "never ran"]
        _ -> expectationFailure ("expected one directive, got " <> show refused)

    it "does not refuse a read made before the ROR started, nor an unrun alternative whose record nobody reads" do
      for_ ["`c` RAND `armer`", "`armer` RAND `c`"] \ compound -> do
        outs <- run (heldBack (rorLate compound))
        (compound, map isRefused outs) `shouldBe` (compound, [False])
      outs <- run (heldBack (notice "ROR" "`notice` OP `possession`" noticeThenClaim))
      map isRefused outs `shouldBe` [False]

  describe "the check-time warning" do
    it "warns on an ROR whose operands can reach a read and a write of one cell" do
      ws <- warnings (heldBack (notice "ROR" "`possession` OP `notice`" noticeThenClaim))
      [ (w.op, w.cell, prettyLayout <$> w.readerSide.rule, prettyLayout <$> w.writerSide.rule) | w <- ws ]
        `shouldBe` [("ROR", "notice given", Just "possession", Just "notice")]
      ts <- warningTexts (heldBack (notice "ROR" "`possession` OP `notice`" noticeThenClaim))
      ts `shouldSatisfy` all ("may read each other's records" `Text.isInfixOf`)

    it "warns on a RAND one side of which makes, in an ROR's later alternative, a record the other side reads" do
      ws <- warnings (heldBack (rorInRand "(`a` ROR `b`) RAND `c`"))
      [ (w.op, w.cell, prettyLayout <$> w.readerSide.rule, isJust w.unrunRor) | w <- ws ]
        `shouldBe` [("RAND", "x", Just "c", True)]
      ts <- warningTexts (heldBack (rorInRand "(`a` ROR `b`) RAND `c`"))
      ts `shouldSatisfy` all ("later alternative of the ROR" `Text.isInfixOf`)
      -- the alternative that makes the record comes first, so it always runs
      none <- warnings (heldBack (rorInRand "(`b` ROR `a`) RAND `c`"))
      none `shouldBe` []

    it "names the write of a recipient-qualified RECORD by its printed verb, ADVISE" do
      ws <- warnings (heldBack (rorSelfRecipient "`reads` ROR `writes`"))
      [ (w.cell, w.readVerb, w.writeVerb) | w <- ws ] `shouldBe` [("x", "RECALL", "ADVISE")]
      ts <- warningTexts (heldBack (rorSelfRecipient "`reads` ROR `writes`"))
      ts `shouldSatisfy` all ("(ADVISE, line 6)" `Text.isInfixOf`)

    -- legalese/l4-ide#1252, ruled by Meng 2026-12-24: two copies of one rule
    -- that record are two records, and the author is told that they are two
    it "warns on the same rule on both sides of a RAND when it makes a record" do
      for_ [ ("RAND", "`w1` RAND `w1`"), ("RAND", "(`w1` RAND `w1`) RAND `watch`"), ("RAND", "`watch` RAND (`w1` RAND `w1`)")
           , ("RAND", "`hire` 1 RAND `hire` 1") ] \ (o, compound) -> do
        cs <- copyWarnings (copiesSrc compound)
        (compound, [ (c.op, c.copies, c.cell, c.writeVerb) | c <- cs ]) `shouldBe` (compound, [(o, 2, "x", "COMMIT")])
      ts <- copyWarningTexts (copiesSrc "`w1` RAND `w1`")
      ts `shouldSatisfy` all (\ t -> all (`Text.isInfixOf` t) ["has the same rule on both sides", "`w1`", "OFFICIAL's `x` (COMMIT, line 4)", "lists every record", "one for each copy", "give each its own input"])

    it "counts three copies in one chain once, and says three" do
      cs <- copyWarnings (copiesSrc "(`w1` RAND `w1`) RAND `w1`")
      [ (c.op, c.copies) | c <- cs ] `shouldBe` [("RAND", 3)]
      ts <- copyWarningTexts (copiesSrc "(`w1` RAND `w1`) RAND `w1`")
      ts `shouldSatisfy` all ("on 3 sides" `Text.isInfixOf`)

    it "does not warn where the copies differ by an input, where the rules differ, where the copy records nothing, or across an ROR (a RECALL ALL is refused there)" do
      for_ [ "`hire` 1 RAND `hire` 2", "`w1` RAND `w3`", "`watch` RAND `watch`", "`w1` RAND `watch`", "`w1` ROR `w1`" ] \ compound -> do
        cs <- copyWarnings (copiesSrc compound)
        (compound, map (.copy) cs) `shouldBe` (compound, [])

    it "does not warn on a plain RAND or EVERY, whose operands run in step" do
      a <- warnings (dinner "`Alice's evening` RAND `Bob's evening`")
      b <- warnings (fork "Alice, Bob")
      c <- warnings (distributive "Alice, Bob")
      d <- warnings (notice "RAND" "`notice` OP `possession`" noticeThenClaim)
      (a <> b <> c <> d) `shouldBe` []

    it "does not warn where no operand reads what another writes" do
      a <- warnings noShared
      b <- warnings ownLedgers
      (a <> b) `shouldBe` []
