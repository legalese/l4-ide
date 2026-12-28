-- | How much of an answer the evaluator reads, and what a caller that hands
-- the answer on does when it was not read whole (legalese/l4-ide#1485,
-- smucclaw/l4-ide#1005).
--
-- An answer is read to normal form ('L4.EvaluateLazy.nf') under two limits.
-- A value nests no more than 'maximumStackSize' levels (200), each field of a
-- constructor, and each element of a list, one level below it. A list is read
-- cell by cell, no further than the list length limit of the reading: a cell
-- takes no level of the cells that follow it, so a list's length is not
-- counted against the depth, and every list has the whole limit to itself,
-- whatever list it lies in. What lies past either limit is 'Omitted', and the
-- reader that follows must not take it for data.
--
-- There are two list length limits. A caller that hands the answer on to a
-- program (@l4 batch@, @l4 list-exports@, @l4 run --json@, the decision
-- service) reads to 'maximumListCells' (100000, @JL4_MAX_LIST_CELLS@), and a cut
-- answer is an error for it ('cutMessage'). Every other reader, which prints
-- the answer for a person, reads 'displayListCells' cells of a list and shows
-- all but the last of them, as the depth limit did when each cell took a level
-- of the 200 there are: the 201st element is worked out, so that a refusal in
-- it is reached, and is not shown ('hideLast').
--
-- All the lists of one answer together are read to a total of cells: for a
-- caller that hands the answer on, 'totalListCells' of its list length limit;
-- for a reader that prints it, the ceiling 'totalListCeiling', whatever the
-- setting says. Every list has the whole limit to itself, so without a total a
-- list of endless lists would be read to the limit for each of them.
--
-- What a reader that prints shows of a value that is not a list on its own is
-- not what it showed when each cell took a level: a list inside a constructor
-- or a record shows 200 elements where it showed 199, and the later lists of a
-- table of long lists are shown whole, as far as the total, where they were
-- cut shorter and shorter.
--
-- The deep pin of an @EVAL AS OF@, @EVAL UNDER …@ and @VALUE AT@
-- ('L4.EvaluateLazy.Machine.startDeepPin') is read to 'wholeReadBudget', whoever
-- asks, because a pinned value is an intermediate value that a rule may
-- compute with, not the answer that is shown. Whatever 'L4.EvaluateLazy.nf'
-- reads (a part of what the pin reads) was worked out under the pinned
-- context, and 'readChildren' is the rule for both. A list of the pinned value
-- that is longer than the limit, or all of whose lists together are more
-- than the total, is pinned as far as that: what a rule reads of the start of
-- it answers, and a read past it fails and names the limit ('pinCutMessage',
-- 'pinTallyMessage'), since the rest of it would be read under the ambient
-- context.
module L4.Evaluate.ReadBudget
  ( ReadBudget (..)
  , readBudget
  , totalListCells
  , countCell
  , cellElement
  , tallyMessage
  , totalListCeiling
  , pinCutMessage
  , pinTallyMessage
  , wholeReadBudget
  , displayReadBudget
  , maximumListCells
  , displayListCells
  , exhausted
  , consRead
  , belowLevel
  , nextCell
  , readChildren
  , Cut (..)
  , cutOf
  , cutOfShown
  , reachesOmitted
  , cutMessage
  , listCutUndecided
  , parseWholeNumber
  ) where

import Base
import qualified Base.Text as Text
import Control.Applicative ((<|>))
import L4.Evaluate.ValueLazy (NF (..), Value (..))
import L4.EvaluateLazy.Exceptions (maximumStackSize)
import System.Environment (lookupEnv)
import System.IO.Unsafe (unsafePerformIO)

-- | What is left of the two limits for a value that is about to be read.
data ReadBudget = MkReadBudget
  { levels :: !Int
    -- ^ how many levels more it may nest: below zero, it is not read
  , cells  :: !Int
    -- ^ how many cells of the list it is a cell of may still be read, counting
    -- itself: a cell with none left ('consRead') is not read, and a list that
    -- ends there ends.
  , limit  :: !Int
    -- ^ how many cells a list that starts below this value may have
  , hideLast :: !Bool
    -- ^ the element of the last cell that may be read is worked out and not
    -- shown ('cellElement'): how a reader that prints the answer reads
  , total  :: !Int
    -- ^ how many cells all the lists of the answer may have together
    -- ('totalListCells'; a reader that prints the answer has the ceiling,
    -- whatever the list length limit says)
  , tally  :: !(Maybe (IORef Int))
    -- ^ the cells of every list in the answer read so far, if they are
    -- counted ('totalListCells'). Not part of the budget of a part of a value:
    -- it is one counter for the whole answer, and 'readBudget' has none.
  }
  deriving stock (Eq)

instance Show ReadBudget where
  show b = "MkReadBudget {levels = " <> show b.levels <> ", cells = " <> show b.cells
    <> ", limit = " <> show b.limit <> ", hideLast = " <> show b.hideLast <> "}"

-- | The budget of an answer as a whole, with the given list length limit.
readBudget :: Int -> ReadBudget
readBudget n = MkReadBudget { levels = maximumStackSize, cells = n, limit = n, hideLast = False, total = totalListCells n, tally = Nothing }

-- | For a caller that hands the answer on.
wholeReadBudget :: ReadBudget
wholeReadBudget = readBudget maximumListCells

-- | For a reader that prints the answer.
displayReadBudget :: ReadBudget
displayReadBudget = (readBudget displayListCells) { hideLast = True, total = totalListCeiling }

-- | How many cells of a list a caller that hands the answer on reads:
-- @JL4_MAX_LIST_CELLS@, a whole number from 1 to the largest 'Int', replaces
-- the default of 100000; anything else leaves it. It is read once, when the
-- first answer is read, and it is the same for the evaluator and for the pin,
-- which must agree.
--
-- 100000 is a limit that exists so that a lazy list that never ends does not
-- keep the evaluator reading. It was chosen by Claude, assumed and not ruled.
maximumListCells :: Int
maximumListCells = unsafePerformIO do
  menv <- lookupEnv "JL4_MAX_LIST_CELLS"
  pure (fromMaybe defaultListCells (menv >>= parseWholeNumber))
{-# NOINLINE maximumListCells #-}

defaultListCells :: Int
defaultListCells = 100_000

-- | How many cells of a list a reader that prints the answer reads: the 201
-- that a list had when each took a level of the 200 there are. The first 200
-- elements are shown, and the 201st is worked out and not shown.
displayListCells :: Int
displayListCells = maximumStackSize + 1

-- | Only ASCII decimal digits, with no leading zero, from 1 to the largest
-- 'Int'. 'readMaybe' alone reads Haskell syntax (@0x12C@, @(300)@, @ 300@),
-- and read as an 'Int', 2^64 + 1 wraps to 1, so the digits are checked first
-- and the number is read as an 'Integer'.
parseWholeNumber :: String -> Maybe Int
parseWholeNumber s = case s of
  c : _ | c /= '0', all (\d -> d >= '0' && d <= '9') s
        , n <- read s :: Integer
        , n <= toInteger (maxBound :: Int) -> Just (fromInteger n)
  _ -> Nothing

-- | How many cells all the lists of one answer may have together, when each
-- may have the given limit: 100 times as many, and no more than a million
-- (so that raising the limit of one list past 10000 does not raise this).
-- Every list has the whole limit to itself, so without this a list of endless
-- lists would be read to the limit for each of them, and never finish. It is
-- the same for both readers, so that a table that is printed is printed whole
-- however many lists it holds, as far as the total.
totalListCells :: Int -> Int
totalListCells n
  | n >= 10_000 = totalListCeiling
  | otherwise   = n * 100

-- | The most cells that all the lists of an answer may have together.
totalListCeiling :: Int
totalListCeiling = 1_000_000

-- | Count one cell of a list against the total of the answer. 'True' when it
-- is more than the total allows.
countCell :: ReadBudget -> IO Bool
countCell b = case b.tally of
  Nothing  -> pure False
  Just ref -> do
    n <- atomicModifyIORef' ref (\ k -> (k + 1, k + 1))
    pure (n > b.total)

-- | What a reader says of an answer whose lists have more cells than
-- 'totalListCells' together: it is not read, and it is not cut, since there
-- is no part of it that is the rest.
tallyMessage :: ReadBudget -> Text
tallyMessage b =
  "The answer is too large to read: the lists in it hold more than "
    <> Text.textShow b.total
    <> " elements together, which is as many as the lists of one answer are read to"
    <> " (100 times the list length limit, JL4_MAX_LIST_CELLS, and no more than 1000000)."

-- | What a read past the end of a pinned list says. The deep pin of an
-- @EVAL AS OF@, @EVAL UNDER …@ or @VALUE AT@ pins a list as far as one list is
-- read to; what a rule reads of the start of it answers, and a read past that
-- fails, naming the limit, since the rest of it would otherwise be read under
-- the ambient date, with nothing to show it.
pinCutMessage :: Int -> Text
pinCutMessage n =
  "A list that is pinned to a date is pinned to its first " <> Text.textShow n
    <> " elements, which is as many as one list is read to (" <> listLimitName n
    <> "), and this reads past them: the rest of it cannot be pinned, and would be read under another date."

-- | What a read says when all the lists the pin pins together hold more than
-- 'totalListCells' elements, and it goes past the ones that were pinned.
pinTallyMessage :: Text
pinTallyMessage =
  "The lists that are pinned to a date are pinned to " <> Text.textShow (totalListCells maximumListCells)
    <> " elements together, which is as many as the lists of one answer are read to"
    <> " (100 times the list length limit, JL4_MAX_LIST_CELLS, and no more than 1000000),"
    <> " and this reads past them: the rest cannot be pinned, and would be read under another date."

-- | A value with no levels left is not read: it is 'Omitted'.
exhausted :: ReadBudget -> Bool
exhausted b = b.levels < 0

-- | Is a cell of a list read? A cell is, while the list has cells left.
consRead :: ReadBudget -> Bool
consRead b = b.cells > 0

-- | The budget of a part of a value: one level in, and a list that starts
-- there has the whole list length limit.
belowLevel :: ReadBudget -> ReadBudget
belowLevel b = b { levels = b.levels - 1, cells = b.limit }

-- | The budget of the rest of a list after one of its cells: the same
-- nesting, one cell fewer.
nextCell :: ReadBudget -> ReadBudget
nextCell b = b { cells = b.cells - 1 }

-- | The parts of a value with the budget each is read with, in the order of
-- 'toList'. A list's element is one level in and its rest is the next cell
-- ('nextCell'); every other part is one level in. A cell that is not read
-- ('consRead') has parts that are not read either: they have no levels left.
readChildren :: ReadBudget -> Value a -> [(ReadBudget, a)]
readChildren b = \ case
  ValCons x xs
    | consRead b -> [(cellElement b, x), (nextCell b, xs)]
    | otherwise  -> [(unread, x), (unread, xs)]
  v              -> map ((,) (belowLevel b)) (toList v)
  where
    unread = b { levels = -1 }

-- | The budget of the element of a cell that is read. It is one level in,
-- and for a reader that prints the answer ('hideLast') the element of the last
-- cell has none: it is worked out, so that a refusal in it is reached, and is
-- not shown.
cellElement :: ReadBudget -> ReadBudget
cellElement b
  | b.hideLast && b.cells == 1 = (belowLevel b) { levels = -1 }
  | otherwise                  = belowLevel b

-- | Which limit stopped the reading of an answer.
data Cut
  = CutDepth
    -- ^ a value nested more than 'maximumStackSize' levels
  | CutList !Int
    -- ^ a list of more than this many elements, which is as many as it was read to
  deriving stock (Eq, Show)

-- | The first place an answer stops short of the value, if there is one.
-- The rest of a list is 'Omitted' only where the cells ran out, and nothing
-- else is 'Omitted' by the cells, so 'Omitted' as the rest of a list is
-- 'CutList' and anywhere else it is 'CutDepth'.
cutOf :: NF -> Maybe Cut
cutOf = cutOfWith False

-- | The same for an answer read to 'displayReadBudget', where the element of
-- the last cell that is read is worked out and not shown ('hideLast'): a list
-- with a 201st cell is cut at the 200 elements that are shown, whatever
-- follows it.
cutOfShown :: NF -> Maybe Cut
cutOfShown = cutOfWith True

cutOfWith :: Bool -> NF -> Maybe Cut
cutOfWith hidden = \ case
  Omitted -> Just CutDepth
  MkNF (ValCons x xs) -> cell 1 x xs
  MkNF v -> asum (map (cutOfWith hidden) (toList v))
  where
    -- a loop, so that the length of a list is no depth to this
    cell :: Int -> NF -> NF -> Maybe Cut
    cell n x xs
      | hidden && n == displayListCells = Just (CutList (n - 1))
      | otherwise = cutOfWith hidden x <|> inRest (n + 1) xs
    inRest :: Int -> NF -> Maybe Cut
    inRest n = \ case
      Omitted -> Just (CutList (n - 1))
      MkNF (ValCons x xs) -> cell n x xs
      other -> cutOfWith hidden other

-- | Does the answer stop short of the value anywhere?
reachesOmitted :: NF -> Bool
reachesOmitted = isJust . cutOf

-- | What a caller that hands an answer on says instead of handing on a
-- part of it, naming the limit.
cutMessage :: Cut -> Text
cutMessage = \ case
  CutDepth ->
    "The answer is cut short: it nests more than " <> shown maximumStackSize
      <> " levels deep, which is as deep as an answer is read (the nesting limit)."
  CutList n ->
    "The answer is cut short: it holds a list of more than " <> shown n
      <> " elements, which is as many as one list is read to (" <> listLimitName n <> ")."
  where
    shown = Text.textShow

-- | What the list length limit is called, for the number it has.
listLimitName :: Int -> Text
listLimitName n
  | n == maximumListCells = "the list length limit, JL4_MAX_LIST_CELLS"
  | otherwise             = "the number of elements of a list that is shown"

-- | What an @#ASSERT REFUSED@ says of a list that goes on past what a
-- directive reads: it cannot tell whether the list refuses beyond that.
listCutUndecided :: Int -> Text
listCutUndecided n =
  "The list goes on past the " <> Text.textShow n
    <> " elements a directive reads, so whether it refuses beyond them is not known"
    <> " (" <> listLimitName n <> ")."
