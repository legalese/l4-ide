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

-- | A module of named contracts, one compound over them, and one trace.
program :: [(Text.Text, Text.Text)] -> Text.Text -> [Text.Text] -> Text.Text
program rules compound events = Text.unlines $
  [ "DECLARE Party IS ONE OF P, Q, R, S"
  , "DECLARE Act IS ONE OF x, y, z, go"
  ]
  <> concatMap rule (rules <> [("whole", compound)])
  <> [ "#TRACE `whole` AT 0 WITH" ]
  <> map ("    " <>) events
  where
    rule (name, body) = [ "GIVETH A DEONTIC Party Act", "`" <> name <> "` MEANS " <> body ]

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
        (compound, entries "m" shown) `shouldBe` (compound, [("COMMIT `m` IS 1", False)])

    it "stops when the read and the use are made while the two sides take one event, in either order" $
      for_ compounds \ compound -> do
        o <- go "S MUST x" ["PARTY Q DOES y AT 5", "PARTY S DOES x AT 6"] compound
        refusedWith ["read each other's records", "OFFICIAL's `m`", "brings back", "at 6"] o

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

    -- not built: a residual handed to a second evaluation holds only the
    -- waiting side, so no settle follows and nothing is skipped (§6.2)
    it "is never skipped once the waiting side has been handed to a second evaluation" $ do
      let twoCalls = Text.unlines
            [ "DECLARE Party IS ONE OF P, Q, R"
            , "DECLARE Act IS ONE OF x, y, z"
            , "GIVETH A DEONTIC Party Act"
            , "`whole` MEANS (COMMIT `m` IS 1 HENCE PARTY P MUST x WITHIN 2) ROR (PARTY Q MUST y WITHIN 10)"
            , "#EVAL EVALTRACE (EVALTRACE `whole` 0 (LIST EVENT R z 5)) 5 (LIST EVENT Q y 7)"
            ]
      o <- run twoCalls
      entries "m" o `shouldBe` [("COMMIT `m` IS 1", False)]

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
