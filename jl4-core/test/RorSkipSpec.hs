{-# LANGUAGE OverloadedRecordDot #-}
{-# LANGUAGE OverloadedStrings #-}
-- | NORM-LOG-SPEC N18: once an @ROR@ settles, a plain @RECALL@ skips what a
-- dropped side wrote.
--
-- Most cases put the @ROR@ on one side of a @RAND@ and a reader on the other,
-- and write both compounds both ways round: the order either is written in
-- must not decide what the reader sees. The rulings pinned here are those of
-- 2026-12-17 (TIMESHARE, CURTAINCALL, PARTICIPATIONTROPHY, RAINDELAY).
module RorSkipSpec (spec) where

import Data.Foldable (for_)
import qualified Data.Text as Text
import Data.Time (UTCTime (..), fromGregorian, secondsToDiffTime)
import Test.Hspec

import L4.API.VirtualFS (vfsFromList, checkWithImports)
import L4.EvaluateLazy
import L4.EvaluateLazy.Machine (emptyEnvironment)
import L4.Import.Resolution (TypeCheckWithDepsResult (..))
import L4.Print (prettyLayout)
import L4.TracePolicy (apiDefaultPolicy)

-- | What the one directive did: refused (the message), or ran (its value and
-- its ledgers, printed as @l4 run@ prints them).
data Outcome = Stopped Text.Text | Ran Text.Text Text.Text
  deriving stock (Eq, Show)

run :: Text.Text -> IO Outcome
run src = case checkWithImports (vfsFromList []) src of
  Left errs -> fail ("typecheck failed: " <> show errs)
  Right r -> do
    cfg <- resolveEvalConfig (Just (UTCTime (fromGregorian 2026 1 1) (secondsToDiffTime 0))) apiDefaultPolicy
    (_, results) <- execEvalModuleWithEnv cfg r.tcdEntityInfo emptyEnvironment r.tcdModule
    case results of
      [res] -> pure case res.result of
        Reduction (ReducedErrored e) -> Stopped (Text.unwords (Text.words (Text.unlines (prettyEvalException e))))
        Reduction (Reduced nf)       -> Ran (prettyLayout nf) (foldMap prettyLedger res.shownLedger)
        other                        -> Ran (Text.pack (show other)) (foldMap prettyLedger res.shownLedger)
      _ -> fail ("expected one directive, got " <> show (length results))

-- | The ledger lines that write a cell: the verb, the cell and the value, and
-- whether the line says a plain @RECALL@ skips it.
entries :: Text.Text -> Outcome -> [(Text.Text, Bool)]
entries cell = \ case
  Stopped m -> [("refused: " <> m, False)]
  Ran _ ledger ->
    [ (Text.strip (Text.takeWhile (/= '[') l), "RECALL skips it" `Text.isInfixOf` l)
    | l <- Text.lines ledger, ("`" <> cell <> "` IS ") `Text.isInfixOf` l ]

values :: Text.Text -> Outcome -> [Text.Text]
values cell = map fst . entries cell

refusedWith :: [Text.Text] -> Outcome -> Expectation
refusedWith ws = \ case
  Stopped msg -> for_ ws \ w -> (w, w `Text.isInfixOf` msg, msg) `shouldBe` (w, True, msg)
  Ran v _ -> expectationFailure ("expected a refusal, but it ran: " <> Text.unpack v)

-- ---------------------------------------------------------------------------

-- | Named contracts over four parties and four acts.
rules :: [(Text.Text, Text.Text)] -> [Text.Text]
rules named =
  [ "DECLARE Party IS ONE OF P, Q, R, S"
  , "DECLARE Act IS ONE OF x, y, z, go"
  , "ASSUME unknown IS A BOOLEAN"
  ]
  <> concatMap rule named
  where
    rule (name, body) = [ "GIVETH A DEONTIC Party Act", "`" <> name <> "` MEANS " <> body ]

-- | A module of named contracts, one compound over them, and one trace.
program :: [(Text.Text, Text.Text)] -> Text.Text -> [Text.Text] -> Text.Text
program named compound events = Text.unlines $
  rules (named <> [("whole", compound)])
  <> [ "#TRACE `whole` AT 0 WITH" ]
  <> map ("    " <>) events

-- | 'program' on a dated trace that starts on 1 June 2026.
datedProgram :: [(Text.Text, Text.Text)] -> Text.Text -> [(Text.Text, Int)] -> Text.Text
datedProgram named compound events = Text.unlines $
  rules (named <> [("whole", compound)])
  <> [ "#TRACE `whole` AT " <> day 1 <> " WITH" ]
  <> [ "    " <> act <> " AT " <> day d | (act, d) <- events ]
  where
    day d = "(DATE_FROM_DMY " <> Text.pack (show (d :: Int)) <> " 6 2026)"

-- | Records @m@ as it is armed, and then waits on P.
writer :: Text.Text -> (Text.Text, Text.Text)
writer within = ("writer", "COMMIT `m` IS 1 HENCE PARTY P MUST x WITHIN " <> within)

winner :: (Text.Text, Text.Text)
winner = ("winner", "PARTY Q MUST y WITHIN 10")

-- | Waits for one act, and then commits what it reads in @m@ under @cell@.
reader :: Text.Text -> Text.Text -> Text.Text -> Text.Text -> (Text.Text, Text.Text)
reader name awaits cell expr =
  (name, "PARTY " <> awaits <> " WITHIN 30 HENCE COMMIT `" <> cell <> "` IS (" <> expr <> ") HENCE FULFILLED")

plainM :: Text.Text
plainM = "RECALL OFFICIAL's `m`"

-- | The two operands of a compound, both ways round.
both :: Text.Text -> Text.Text -> Text.Text -> [Text.Text]
both op a b = [ a <> " " <> op <> " " <> b, b <> " " <> op <> " " <> a ]

-- | The @ROR@ of the writer and the winner beside a reader, all four ways.
besideReader :: [Text.Text]
besideReader =
  [ c | ror <- both "ROR" "`writer`" "`winner`", c <- both "RAND" ("(" <> ror <> ")") "`reader`" ]

spec :: Spec
spec = describe "a plain RECALL skips what a dropped ROR side wrote (N18)" $ do
  it "after the settle, however the sides are written" $
    for_ besideReader \ compound -> do
      o <- run (program [writer "10", winner, reader "reader" "R MUST z" "saw" plainM] compound
                  ["PARTY Q DOES y AT 5", "PARTY R DOES z AT 8"])
      (compound, values "saw" o) `shouldBe` (compound, ["COMMIT `saw` IS NOTHING"])
      -- the entry is still there, and the listing says a RECALL skips it
      (compound, entries "m" o) `shouldBe` (compound, [("COMMIT `m` IS 1", True)])

  it "but a read made before the settle sees it" $
    for_ besideReader \ compound -> do
      o <- run (program [writer "10", winner, reader "reader" "R MUST z" "saw" plainM] compound
                  ["PARTY R DOES z AT 3", "PARTY Q DOES y AT 5"])
      (compound, values "saw" o) `shouldBe` (compound, ["COMMIT `saw` IS JUST OF 1"])

  it "RECALL ALL still shows it" $
    for_ besideReader \ compound -> do
      o <- run (program [writer "10", winner, reader "reader" "R MUST z" "saw" "RECALL ALL OFFICIAL's `m`"] compound
                  ["PARTY Q DOES y AT 5", "PARTY R DOES z AT 8"])
      (compound, values "saw" o) `shouldBe` (compound, ["COMMIT `saw` IS LIST 1"])

  it "stops when the read and the settle are made while the two sides take one event, in either order" $
    for_ besideReader \ compound -> do
      o <- run (program [writer "10", winner, reader "reader" "Q MUST y" "saw" plainM] compound
                  ["PARTY Q DOES y AT 5"])
      refusedWith ["read each other's records", "OFFICIAL's `m`", "settles an ROR", "at 5"] o

  it "answers a read at a later event with the settle's own stamp" $
    for_ besideReader \ compound -> do
      o <- run (program [writer "10", winner, reader "reader" "R MUST z" "saw" plainM] compound
                  ["PARTY Q DOES y AT 5", "PARTY R DOES z AT 5"])
      (compound, values "saw" o) `shouldBe` (compound, ["COMMIT `saw` IS NOTHING"])

  it "but sees a read made on an earlier event with the settle's own stamp" $
    for_ besideReader \ compound -> do
      o <- run (program [writer "10", winner, reader "reader" "R MUST z" "saw" plainM] compound
                  ["PARTY R DOES z AT 5", "PARTY Q DOES y AT 5"])
      (compound, values "saw" o) `shouldBe` (compound, ["COMMIT `saw` IS JUST OF 1"])

  it "skips what a dropped side advised another party" $
    for_ besideReader \ compound -> do
      o <- run (program
                  [ ("writer", "RECORD Q's `m` IS 1 HENCE PARTY P MUST x WITHIN 10"), winner
                  , reader "reader" "R MUST z" "saw" "RECALL Q's `m`" ]
                  compound ["PARTY Q DOES y AT 5", "PARTY R DOES z AT 8"])
      (compound, values "saw" o) `shouldBe` (compound, ["COMMIT `saw` IS NOTHING"])

  describe "a name both inside and outside the ROR (CURTAINCALL)" $ do
    let note = ("note", "COMMIT `m` IS 1 HENCE PARTY S MUST go WITHIN 50")
        reacher = ("reacher", "PARTY S MUST x WITHIN 50 HENCE `note`")
        compounds =
          [ "(" <> pair <> ") RAND `reader`"
          | ror <- both "ROR" "`note`" "`winner`", pair <- both "RAND" ("(" <> ror <> ")") "`reacher`" ]
        go awaits events compound =
          run (program [note, winner, reacher, reader "reader" awaits "saw" plainM] compound events)

    it "is hidden while only the dropped side has used it, and shown once something outside does" $
      for_ compounds \ compound -> do
        hidden <- go "R MUST z" ["PARTY Q DOES y AT 5", "PARTY R DOES z AT 8"] compound
        (compound, values "saw" hidden) `shouldBe` (compound, ["COMMIT `saw` IS NOTHING"])
        shown <- go "R MUST z" ["PARTY Q DOES y AT 5", "PARTY S DOES x AT 6", "PARTY R DOES z AT 8"] compound
        (compound, values "saw" shown) `shouldBe` (compound, ["COMMIT `saw` IS JUST OF 1"])
        -- the dropped side's record, and the one the use outside made: a name that
        -- stands for a step is worked out at each use (legalese/l4-ide#1321)
        (compound, entries "m" shown) `shouldBe` (compound, [("COMMIT `m` IS 1", True), ("COMMIT `m` IS 1", False)])

    it "stops when the read and the use are made while the two sides take one event, in either order" $
      for_ compounds \ compound -> do
        o <- go "S MUST x" ["PARTY Q DOES y AT 5", "PARTY S DOES x AT 6"] compound
        refusedWith ["read each other's records", "OFFICIAL's `m`", "at 6"] o

  it "when every side fails, what they wrote stays (PARTICIPATIONTROPHY)" $
    for_ (both "ROR" "`writer`" "`winner`") \ compound -> do
      o <- run (program [writer "10", winner] compound ["PARTY R DOES z AT 20"])
      (compound, entries "m" o) `shouldBe` (compound, [("COMMIT `m` IS 1", False)])

  describe "a side that failed while the other waits (RAINDELAY)" $ do
    let readers =
          [ reader "first" "R MUST z" "saw" plainM
          , reader "then" "S MUST go" "later" plainM ]
        compounds =
          [ "((" <> ror <> ") RAND `first`) RAND `then`" | ror <- both "ROR" "`writer`" "`winner`" ]

    it "stays visible until the other side wins, and is skipped from then on" $
      for_ compounds \ compound -> do
        o <- run (program ([writer "2", winner] <> readers) compound
                    ["PARTY R DOES z AT 5", "PARTY Q DOES y AT 7", "PARTY S DOES go AT 8"])
        (compound, values "saw" o) `shouldBe` (compound, ["COMMIT `saw` IS JUST OF 1"])
        (compound, values "later" o) `shouldBe` (compound, ["COMMIT `later` IS NOTHING"])

    it "stays visible when the trace ends before either side wins" $
      for_ compounds \ compound -> do
        o <- run (program ([writer "2", winner] <> readers) compound ["PARTY R DOES z AT 5"])
        (compound, entries "m" o) `shouldBe` (compound, [("COMMIT `m` IS 1", False)])


  -- an ROR still undecided after a first call is the same ROR in the second
  -- (legalese/l4-ide#1260, case 3)
  it "skips what the losing side recorded in an earlier call, whether or not it had failed by then" $
    -- at 5 the first side has failed; at 1 both are still open
    for_ ["5", "1"] \ at -> do
      let calls = "EVALTRACE (EVALTRACE `whole` 0 (LIST EVENT R x " <> at <> ")) " <> at
          program' = rules [ writer "2", winner, ("whole", "`writer` ROR `winner`") ]
      o <- run (Text.unlines (program' <> [ "#EVAL " <> calls <> " (LIST EVENT Q y 7)" ]))
      (at, entries "m" o) `shouldBe` (at, [("COMMIT `m` IS 1", True)])
      -- through a call with no events, and while nobody has won
      three <- run (Text.unlines (program' <> [ "#EVAL EVALTRACE (" <> calls <> " EMPTY) " <> at <> " (LIST EVENT Q y 7)" ]))
      (at, entries "m" three) `shouldBe` (at, [("COMMIT `m` IS 1", True)])
      open <- run (Text.unlines (program' <> [ "#EVAL " <> calls <> " (LIST EVENT Q z 6)" ]))
      (at, entries "m" open) `shouldBe` (at, [("COMMIT `m` IS 1", False)])

  -- every round leaves a lost side behind that has recorded; what is held for it
  -- must not double from round to round
  it "goes on with a leftover of many rounds, each with a lost side that recorded" do
    let rounds = 60 :: Int
        at i = Text.pack (show i)
        acts lo hi = "(LIST " <> Text.intercalate ", " [ "(EVENT Q y " <> at (2 * i) <> ")" | i <- [lo .. hi] ] <> ")"
        program' = rules
          [ ("lost", "PARTY P MUST x WITHIN 1 LEST COMMIT `m` IS 1 HENCE BREACH")
          , ("rounds", "(`lost` ROR (PARTY Q MUST y WITHIN 9000 HENCE `rounds`)) RAND (PARTY R SHANT z WITHIN 5)") ]
          <> [ "#EVAL EVALTRACE (EVALTRACE `rounds` 0 " <> acts 1 rounds <> ") " <> at (2 * rounds) <> " " <> acts (rounds + 1) (rounds + 1) ]
    o <- run (Text.unlines program')
    length (entries "m" o) `shouldBe` rounds + 1

  -- the ROR of a second use is a new one, and a name that stands for a step is
  -- worked out at each use, so each use makes a record of its own, and each is
  -- dropped when its ROR settles (legalese/l4-ide#1321)
  it "skips the record of each use where the leftover of the earlier call is used twice" do
    let twice = Text.unlines $
          rules [ writer "10", winner, ("whole", "`writer` ROR `winner`"), ("left", "EVALTRACE `whole` 0 (LIST EVENT R x 1)") ]
          <> [ "#EVAL EVALTRACE (`left` RAND `left`) 1 (LIST EVENT Q y 7)" ]
    o <- run twice
    entries "m" o `shouldBe` [("COMMIT `m` IS 1", True), ("COMMIT `m` IS 1", True)]

  it "keeps skipping, in a second call, what a side dropped in the first one recorded" $ do
    let twoCalls = Text.unlines $
          rules [ writer "10", winner, reader "reader" "R MUST z" "saw" plainM
                , ("whole", "(`writer` ROR `winner`) RAND `reader`") ]
          <> [ "#EVAL EVALTRACE (EVALTRACE `whole` 0 (LIST EVENT Q y 5)) 5 (LIST EVENT R z 8)" ]
    o <- run twoCalls
    entries "m" o `shouldBe` [("COMMIT `m` IS 1", True)]
    values "saw" o `shouldBe` ["COMMIT `saw` IS NOTHING"]

  -- legalese/l4-ide#1337: the alternative is lost on day 5, and one of its parts
  -- takes the act of day 8, which shows that, and goes on. What another part would
  -- record for day 8 is no more made than where nobody in it takes the act.
  it "lets go of a lost side also where a part of it takes the act that shows the loss" $
    for_ (both "ROR" "`lost`" "`open`" <> both "ROR" "`begun`" "`open`") \ choice ->
      for_ (both "RAND" ("(" <> choice <> ")") "`waits`") \ compound -> do
        let program' = rules
              [ ("lost", "(PARTY P MUST z WITHIN 5) RAND ((PARTY P MUST y WITHIN 8 LEST COMMIT `m` IS 1 HENCE BREACH) RAND (PARTY P MUST x WITHIN 9 HENCE PARTY Q MAY x WITHIN 3))")
              , ("begun", "PARTY R MUST go WITHIN 9 HENCE `lost`")
              , ("open", "PARTY Q MUST y WITHIN 30")
              , ("waits", "PARTY S MUST z PROVIDED (RECALL OFFICIAL's `m`) EQUALS NOTHING WITHIN 30")
              , ("whole", compound) ]
            acts who = [ "(EVENT R go 0)", "(EVENT " <> who <> " x 8)", "(EVENT S z 11)", "(EVENT Q y 12)" ]
            list es = "(LIST " <> Text.intercalate ", " es <> ")"
            oneRun who = "#EVAL EVALTRACE `whole` 0 " <> list (acts who)
            twoCalls who = "#EVAL EVALTRACE (EVALTRACE `whole` 0 " <> list (take 2 (acts who)) <> ") 8 " <> list (drop 2 (acts who))
        for_ [ oneRun "P", twoCalls "P", oneRun "S" ] \ directive -> do
          o <- run (Text.unlines (program' <> [directive]))
          (compound, directive, o) `shouldBe` (compound, directive, Ran "FULFILLED" "")

  -- the list an EVALTRACE is handed is taken as written, so its stamps can go
  -- backwards: the read at 10 is on an earlier event than the settle at 5
  it "stops a read dated after the event that settles, though made before it" $
    for_ besideReader \ compound -> do
      let backwards = Text.unlines $
            rules [ writer "30", ("winner", "PARTY Q MUST y WITHIN 30")
                  , reader "reader" "R MUST z" "saw" plainM, ("whole", compound) ]
            <> [ "#EVAL EVALTRACE `whole` 0 (LIST EVENT R z 10, EVENT Q y 5)" ]
      o <- run backwards
      refusedWith ["read each other's records", "OFFICIAL's `m`", "settles an ROR"] o

  -- the event at 20 shows first that the read's deadline passed, at 7, and then,
  -- as an act, settles the choice at 20 (legalese/l4-ide#1200; refused before)
  it "a read dated before the act that settles, on the same event, sees it" $ do
    let late = ("reader", "PARTY R MUST z WITHIN 7 LEST COMMIT `saw` IS (RECALL OFFICIAL's `m`) HENCE FULFILLED")
    for_ besideReader \ compound -> do
      o <- run (program [writer "30", ("winner", "PARTY Q MUST y WITHIN 30"), late] compound
                  ["PARTY Q DOES y AT 20"])
      (compound, values "saw" o) `shouldBe` (compound, ["COMMIT `saw` IS JUST OF 1"])
      (compound, entries "m" o) `shouldBe` (compound, [("COMMIT `m` IS 1", True)])

  -- where there is no count of events (here a reader inside an ROR that runs
  -- one side after the other), a read and a settle are told apart by their
  -- instants alone, and at one instant cannot be
  it "orders a read with no count of events against a settle by their instants, and stops when they are at one" $ do
    let stopper = ("stopper", "PARTY S MUST go WITHIN 4 HENCE FULFILLED LEST (IF FALSE AND unknown THEN FULFILLED ELSE (PARTY S MUST go WITHIN 0))")
        held = ("held", "`stopper` ROR `reader`")
    for_ (both "RAND" "`held`" "(`writer` ROR `winner`)") \ compound -> do
      o <- run (program [writer "30", ("winner", "PARTY Q MUST y WITHIN 30"), stopper
                        , reader "reader" "R MUST z" "saw" plainM, held] compound
                  ["PARTY R DOES z AT 3", "PARTY Q DOES y AT 5"])
      (compound, values "saw" o) `shouldBe` (compound, ["COMMIT `saw` IS JUST OF 1"])
      together <- run (program [writer "30", ("winner", "PARTY Q MUST y WITHIN 30"), stopper
                            , reader "reader" "R MUST z" "saw" plainM, held] compound
                      ["PARTY R DOES z AT 5", "PARTY Q DOES y AT 5"])
      refusedWith ["read each other's records", "OFFICIAL's `m`"] together
      madeAfter <- run (program [writer "30", ("winner", "PARTY Q MUST y WITHIN 30"), stopper
                            , reader "reader" "R MUST z" "saw" plainM, held] compound
                      ["PARTY Q DOES y AT 5", "PARTY R DOES z AT 8"])
      (compound, values "saw" madeAfter) `shouldBe` (compound, ["COMMIT `saw` IS NOTHING"])

  describe "a choice settled by time running out, which L4 sees only at a later event" $ do
    let lapsers = [ "PARTY Q MAY y WITHIN 5", "PARTY Q SHANT y WITHIN 5" ]
        -- reads in its LEST, as of its own deadline at 7
        late = ("reader", "PARTY R MUST z WITHIN 7 LEST COMMIT `saw` IS (RECALL OFFICIAL's `m`) HENCE FULFILLED")
        compounds =
          [ c | ror <- both "ROR" "`writer`" "`lapser`", c <- both "RAND" ("(" <> ror <> ")") "`reader`" ]
        go lapser events compound =
          run (program [writer "10", ("lapser", lapser), late] compound events)

    it "answers when one event shows both the lapse and the later deadline of the read, in every written order (legalese/l4-ide#1200)" $
      for_ lapsers \ lapser -> for_ compounds \ compound -> do
        o <- go lapser ["PARTY S DOES go AT 20"] compound
        (compound, values "saw" o) `shouldBe` (compound, ["COMMIT `saw` IS NOTHING"])

    it "answers the same when an earlier event, on which nobody acts, has shown the lapse" $
      for_ lapsers \ lapser -> for_ compounds \ compound -> do
        o <- go lapser ["PARTY S DOES go AT 6", "PARTY S DOES go AT 20"] compound
        (compound, values "saw" o) `shouldBe` (compound, ["COMMIT `saw` IS NOTHING"])

  it "stops a read made as the compound is armed, when the ROR settles before the first event" $ do
    let armed = ("reader", "COMMIT `saw` IS (RECALL OFFICIAL's `m`) HENCE PARTY R MUST z WITHIN 30")
        done = ("done", "COMMIT `k` IS 2 HENCE FULFILLED")
    for_ [ c | ror <- both "ROR" "`writer`" "`done`", c <- both "RAND" ("(" <> ror <> ")") "`reader`" ] \ compound -> do
      o <- run (program [writer "10", done, armed] compound ["PARTY R DOES z AT 3"])
      refusedWith ["read each other's records", "OFFICIAL's `m`"] o

  describe "on a dated trace" $ do
    it "skips the dropped side's record in a read on a later day" $
      for_ besideReader \ compound -> do
        o <- run (datedProgram [writer "10", winner, reader "reader" "R MUST z" "saw" plainM] compound
                    [("PARTY Q DOES y", 5), ("PARTY R DOES z", 8)])
        (compound, values "saw" o) `shouldBe` (compound, ["COMMIT `saw` IS NOTHING"])

    it "stops a read made on the event that settles, naming its date" $
      for_ besideReader \ compound -> do
        o <- run (datedProgram [writer "10", winner, reader "reader" "Q MUST y" "saw" plainM] compound
                    [("PARTY Q DOES y", 5)])
        refusedWith ["read each other's records", "settles an ROR at 2026-06-05"] o

  it "a name the winning side reaches too keeps its record (TIMESHARE)" $ do
    let note = ("note", "COMMIT `m` IS 1 HENCE FULFILLED")
        a = ("a", "PARTY P MUST x WITHIN 10 HENCE `note`")
        b = ("b", "PARTY Q MUST y WITHIN 10 HENCE (`note` RAND (PARTY S MUST go WITHIN 20))")
    for_ [ c | ror <- both "ROR" "`a`" "`b`", c <- both "RAND" ("(" <> ror <> ")") "`reader`" ] \ compound -> do
      o <- run (program [note, a, b, reader "reader" "R MUST z" "saw" plainM] compound
                  ["PARTY Q DOES y AT 2", "PARTY P DOES x AT 3", "PARTY R DOES z AT 5"])
      (compound, values "saw" o) `shouldBe` (compound, ["COMMIT `saw` IS JUST OF 1"])

  -- over-refusal, by design (assumed, not ruled): the dropped side's record is
  -- older than the one that stands, so either order would have answered 2
  it "stops a read at the settling event even where the latest record does not change" $ do
    let late = ("c", "PARTY R MUST z WITHIN 10 HENCE COMMIT `m` IS 2 HENCE PARTY Q MUST y WITHIN 10 HENCE COMMIT `saw` IS (RECALL OFFICIAL's `m`) HENCE FULFILLED")
    for_ (both "RAND" "(`writer` ROR `winner`)" "`c`") \ compound -> do
      o <- run (program [writer "10", winner, late] compound ["PARTY R DOES z AT 2", "PARTY Q DOES y AT 5"])
      refusedWith ["read each other's records", "may depend"] o

  describe "a side never started, because one before it was fulfilled at once" $ do
    let compounds ror = both "RAND" ("(" <> ror <> ")") "`reader`"
        go compound =
          run (program [writer "10", reader "reader" "R MUST z" "saw" plainM] compound ["PARTY R DOES z AT 8"])

    it "refuses a read that the side could have answered had it been written first" $
      for_ (compounds "FULFILLED ROR `writer`") \ compound -> do
        o <- go compound
        refusedWith ["read each other's records", "never ran"] o

    it "written first, it is started and then dropped, and the read skips it" $
      for_ (compounds "`writer` ROR FULFILLED") \ compound -> do
        o <- go compound
        (compound, values "saw" o) `shouldBe` (compound, ["COMMIT `saw` IS NOTHING"])
