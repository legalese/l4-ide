{-# LANGUAGE OverloadedRecordDot #-}
{-# LANGUAGE OverloadedStrings #-}
-- | legalese/l4-ide#1200, ruled 2026-12-22: a choice is settled when it
-- happens, and not when someone notices (NORM-LOG-SPEC N20; Note [One event, one
-- instant at a time] in "L4.EvaluateLazy.Machine").
--
-- An event shows which deadlines have passed. The test of the ruling is that an
-- event nobody acts on (@WAITUNTIL@), put anywhere into a trace, changes neither
-- the answer nor the record, compared as printed. The worked cases are in
-- @jl4/examples/ok/ror-settled-when-it-happens.l4@.
module SettleInstantSpec (spec) where

import Data.List (sort)
import qualified Data.Text as Text
import Data.Time (UTCTime (..), fromGregorian, secondsToDiffTime)
import Test.Hspec

import L4.API.VirtualFS (vfsFromList, checkWithImports)
import L4.EvaluateLazy
import L4.EvaluateLazy.Machine (emptyEnvironment)
import L4.Import.Resolution (TypeCheckWithDepsResult (..))
import L4.Print (prettyLayout)
import L4.TracePolicy (apiDefaultPolicy)

-- | What each directive answers, with the record it prints. A breach by a missed
-- deadline also says which event showed the miss, and that is left out: it is the
-- one thing that noting the time first changes.
answers :: Text.Text -> IO [Text.Text]
answers src = case checkWithImports (vfsFromList []) src of
  Left errs -> fail ("typecheck failed: " <> show errs)
  Right r -> do
    cfg <- resolveEvalConfig (Just (UTCTime (fromGregorian 2026 1 1) (secondsToDiffTime 0))) apiDefaultPolicy
    (_, results) <- execEvalModuleWithEnv cfg r.tcdEntityInfo emptyEnvironment r.tcdModule
    pure [ said res.result <> "\n" <> foldMap prettyLedger res.shownLedger | res <- results ]
  where
    said = \ case
      Reduction (ReducedErrored e) -> "stopped: " <> Text.unwords (Text.words (Text.unlines (prettyEvalException e)))
      Reduction (Reduced nf)       -> withoutShower (prettyLayout nf)
      other                        -> Text.pack (show other)

    -- party P who did action x at 5 surpassed the deadline of party ...
    withoutShower t = case Text.splitOn "surpassed the deadline of" t of
      []            -> ""
      firsts@(_ : _) -> Text.intercalate "surpassed the deadline of" (map cut (init firsts) <> [last firsts])
    cut = Text.dropEnd (Text.length party) . fst . Text.breakOnEnd party
    party = "party\n"

-- | An event of a trace: somebody's act, or nobody's.
data Event = Act Text.Text Text.Text Int | Tick Int
  deriving stock (Eq, Show)

event :: Event -> Text.Text
event = \ case
  Act who what t -> "(EVENT " <> who <> " " <> what <> " " <> Text.pack (show t) <> ")"
  Tick t         -> "(WAITUNTIL " <> Text.pack (show t) <> ")"

stampOf :: Event -> Int
stampOf = \ case
  Act _ _ t -> t
  Tick t    -> t

list :: [Event] -> Text.Text
list es = "(LIST " <> Text.intercalate ", " (map event es) <> ")"

-- | The trace with a tick at every whole instant between two events, and before
-- and after each event at its own instant.
ticked :: [Event] -> [Event]
ticked = go 0
  where
    go _ []         = []
    go from (e : es) = [ Tick t | t <- [from .. stampOf e] ] <> [e] <> go (stampOf e) es

-- | The trace with one tick, at each of the places and instants there are.
withOneTick :: [Event] -> [[Event]]
withOneTick es =
  [ sofar <> [Tick t] <> (e : more)
  | n <- [0 .. length es - 1]
  , (sofar, e : more) <- [splitAt n es]
  , t <- [(if null sofar then 0 else stampOf (last sofar)) .. stampOf e] ]

-- | Sides of a compound: they lapse into a record or into another duty, read what
-- the others record, start again, are compounds, or are groups with or without a
-- deadline of their own.
sides :: [(Text.Text, Text.Text)]
sides =
  [ ("act",      "PARTY P MAY x WITHIN 6 HENCE COMMIT `a` IS 1 HENCE FULFILLED")
  , ("act on",   "PARTY P MAY x WITHIN 6 HENCE COMMIT `a` IS 1 HENCE PARTY P MUST y WITHIN 3")
  , ("miss",     "PARTY Q MUST x WITHIN 1 LEST COMMIT `b` IS 1 HENCE FULFILLED")
  , ("miss on",  "PARTY Q MUST x WITHIN 1 LEST COMMIT `b` IS 1 HENCE PARTY Q MUST y WITHIN 2 LEST COMMIT `b` IS 2 HENCE FULFILLED")
  , ("lost",     "(PARTY Q MUST x WITHIN 2) RAND (PARTY P MUST y WITHIN 4 LEST COMMIT `c` IS 1 HENCE FULFILLED)")
  , ("choice",   "(PARTY P MUST y WITHIN 3 LEST COMMIT `c` IS 1 HENCE BREACH) ROR (PARTY Q SHANT y WITHIN 4 HENCE COMMIT `c` IS 2 HENCE FULFILLED)")
  , ("reads",    "PARTY P MUST y WITHIN 3 LEST COMMIT `d` IS (RECALL OFFICIAL's `b`) HENCE FULFILLED")
  , ("due read", "PARTY Q MUST y WITHIN (IF (RECALL OFFICIAL's `b`) EQUALS NOTHING THEN 2 ELSE 5) LEST COMMIT `d` IS 1 HENCE FULFILLED")
  , ("again",    "`again`")
  , ("group",    "EVERY p IN (LIST P, Q) MUST x WITHIN 5 ONCE ALL HAVE WITHIN 2 HENCE COMMIT `e` IS 1 HENCE FULFILLED LEST COMMIT `e` IS 2 HENCE FULFILLED")
  , ("each",     "EVERY p IN (LIST P, Q) MUST y WITHIN 3 UPON EACH LEST COMMIT `f` IS 1 HENCE FULFILLED") ]

compounds :: [(Text.Text, Text.Text)]
compounds =
  [ (a <> " " <> op <> " " <> b, "(" <> l <> ") " <> op <> " (" <> r <> ")")
  | op <- ["ROR", "RAND"], (i, (a, l)) <- indexed, (j, (b, r)) <- indexed, i /= j ]
  <>
  -- one inside another
  [ (a <> " ROR " <> b <> " RAND reads", "((" <> l <> ") ROR (" <> r <> ")) RAND (" <> readsB <> ")")
  | (i, (a, l)) <- indexed, (j, (b, r)) <- indexed, i /= j, a `elem` nested, b `elem` nested ]
  <>
  -- the group is lost by an act at the instant of the other side's first deadline,
  -- and is let go before that side's second one
  [ ("late ROR lost group", "(" <> late <> ") ROR (" <> lostGroup <> ")")
  , ("lost group ROR late", "(" <> lostGroup <> ") ROR (" <> late <> ")")
  , ("late ROR lost group, in a RAND", "((" <> late <> ") ROR ((" <> lostGroup <> ") RAND (" <> readsB <> "))) RAND (" <> readsB <> ")") ]
  where
    late = "PARTY Q MUST x WITHIN 1 LEST PARTY Q MUST x WITHIN 2"
    lostGroup = "EVERY p IN (LIST P, Q) SHANT y WITHIN 7 UPON EACH HENCE COMMIT `h` IS 1 HENCE FULFILLED LEST BREACH"
    indexed = zip [0 :: Int ..] sides
    nested = ["act", "miss on", "lost", "group"]
    readsB = "PARTY P MUST y WITHIN 3 LEST COMMIT `d` IS (RECALL OFFICIAL's `b`) HENCE FULFILLED"

histories :: [[Event]]
histories =
  [ [Act "P" "x" 5], [Act "Q" "x" 5], [Act "P" "x" 1], [Act "P" "x" 2, Act "Q" "y" 6]
  , [Act "Q" "x" 1, Act "P" "y" 4], [Act "R" "x" 9], [Act "P" "x" 0, Act "Q" "x" 2, Act "R" "x" 7]
  , [Act "P" "y" 3, Act "P" "x" 3, Act "Q" "x" 8], [Act "P" "y" 1, Act "R" "x" 9] ]

program :: [(Text.Text, Text.Text)] -> Text.Text
program named = Text.unlines $
  [ "DECLARE Party IS ONE OF P, Q, R", "DECLARE Action IS ONE OF x, y"
  , "GIVETH A DEONTIC Party Action"
  , "`again` MEANS PARTY Q MUST y WITHIN 2 LEST COMMIT `g` IS 1 HENCE `again`" ]
  <> concat [ ["GIVETH A DEONTIC Party Action", "`" <> name <> "` MEANS " <> body] | (name, body) <- named ]

-- | Pairs of directives that have to answer the same, and those that do not.
differ :: [(Text.Text, Text.Text)] -> [(Text.Text, Text.Text, Text.Text)] -> IO (Int, [(Text.Text, Text.Text, Text.Text)])
differ named pairs = do
  said <- answers (program named <> Text.unlines (concat [ ["#EVAL " <> a, "#EVAL " <> b] | (_, a, b) <- pairs ]))
  length said `shouldBe` 2 * length pairs
  pure (length pairs, [ (what, a, b) | ((what, _, _), (a, b)) <- zip pairs (twos said), a /= b ])
  where
    twos = \ case
      a : b : more -> (a, b) : twos more
      _            -> []

spec :: Spec
spec = describe "a choice is settled when it happens (legalese/l4-ide#1200)" $ do
  let oneRun name es = "EVALTRACE `" <> name <> "` 0 " <> list es
      clock es = if null es then 0 else stampOf (last es)

  it "a tick at every instant changes neither the answer nor the record, in any compound of two sides" $ do
    (n, wrong) <- differ compounds
      [ (name <> " " <> list es, oneRun name es, oneRun name (ticked es)) | (name, _) <- compounds, es <- histories ]
    n `shouldSatisfy` (> 1500)
    take 5 wrong `shouldBe` []

  it "and one tick, at any place and instant, changes nothing" $ do
    let some = [ c | (k, c) <- zip [0 :: Int ..] compounds, k `mod` 7 == 0 ]
    (n, wrong) <- differ some
      [ (name <> " " <> list es', oneRun name es, oneRun name es') | (name, _) <- some, es <- histories, es' <- withOneTick es ]
    n `shouldSatisfy` (> 2000)
    take 5 wrong `shouldBe` []

  it "the order the two sides are written in changes neither the answer nor what is recorded, where no two instants are one" $ do
    -- the sides' deadlines are 6, 1, 3, 2 and 5, and the events are at others
    let pairs' = [ (a, b) | (a, _) <- zip ["act", "miss", "reads", "group"] [0 :: Int ..], b <- ["act", "miss", "reads", "group"], a < b ]
        body k = maybe "" id (lookup k sides)
        named = concat
          [ [ (a <> " " <> op <> " " <> b, "(" <> body a <> ") " <> op <> " (" <> body b <> ")")
            , (b <> " " <> op <> " " <> a, "(" <> body b <> ") " <> op <> " (" <> body a <> ")") ]
          | op <- ["ROR", "RAND"], (a, b) <- pairs' ]
        swapped name = case Text.splitOn " " name of
          [a, op, b] -> b <> " " <> op <> " " <> a
          _          -> name
    said <- answers (program named <> Text.unlines [ "#EVAL " <> oneRun name es | (name, _) <- named, es <- quiet ])
    let table = zip [ (name, list es) | (name, _) <- named, es <- quiet ] said
        ledgerOf = drop 1 . Text.lines
    [ (k, a, b) | (k@(name, es), a) <- table, Just b <- [lookup (swapped name, es) table], sort (ledgerOf a) /= sort (ledgerOf b) ]
      `shouldBe` []

  it "a run cut into two calls at any instant is the one run, in the answer and in the record" $ do
    let some = [ c | (k, c) <- zip [0 :: Int ..] compounds, k `mod` 5 == 0 ]
        cuts es = [ (takeWhile ((<= t) . stampOf) es <> [Tick t], dropWhile ((<= t) . stampOf) es) | t <- [0 .. clock es] ]
        twoCalls name (a, b) = "EVALTRACE (EVALTRACE `" <> name <> "` 0 " <> list a <> ") " <> Text.pack (show (clock a)) <> " " <> (if null b then "EMPTY" else list b)
    (n, wrong) <- differ some
      [ (name <> " " <> list (fst c) <> " | " <> (if null (snd c) then "" else list (snd c)), oneRun name es, twoCalls name c)
      | (name, _) <- some, es <- histories, c <- cuts es ]
    n `shouldSatisfy` (> 1500)
    take 5 wrong `shouldBe` []
  where
    quiet = [ [Act "R" "x" 9], [Act "P" "x" 4], [Act "R" "y" 7, Act "R" "x" 8] ]
