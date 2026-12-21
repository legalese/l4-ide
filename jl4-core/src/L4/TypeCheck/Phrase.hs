-- | How a phrase reads: which of its names are words of mixfix rules, and so
-- which calls it makes ('L4.Syntax.Phrase').
--
-- The parser keeps the items of a phrase in order and decides nothing about
-- them, because what a name is depends on scope. The type checker, which
-- knows scope, says what each item can be ('PhraseItem') and which rules
-- are in scope ('PhraseRule'); 'readPhrase' finds the readings.
--
-- A phrase reads at five levels, from tightest to loosest ('Level'):
--
--   * an item: a name, a literal, a bracket, a field;
--   * an application: a function and the items after it, @f x y@;
--   * a postfix call: a rule that starts with an input and ends with a word,
--     @n squared@, whose first input is a postfix call or tighter, so that
--     @n squared squared@ squares twice;
--   * a prefix call: a rule that starts with a word,
--     @`the later of` a `and` b@;
--   * an infix call: a rule that starts and ends with an input,
--     @a `plus` b@, and an item that is not a function followed by a
--     function, @2 pow 3@ (an /infix name/).
--
-- An input between two words of a call can be any phrase. Inputs in a row,
-- with no word between them, are items, but for the last. The first and last
-- inputs of an infix call can be any phrase too, and the last input of a
-- prefix call is a prefix call or tighter. So two infix calls in a row,
-- @1 `plus` 2 `times` 3@, read two ways, and the drafter is asked for
-- brackets: no rule comes before another.
--
-- Of the readings, those that use the most names as words are kept: a name
-- spelled like a word of a rule in scope is that word wherever the rule can
-- use it, unless a binding nearer than the rule has that name ('wordOf').
-- When more than one is left, the phrase is ambiguous.
module L4.TypeCheck.Phrase
  ( PhraseItem (..)
  , PhraseRule (..)
  , Reading (..)
  , PhraseReading (..)
  , readPhrase
  , readingItems
  ) where

import Base
import qualified Base.Map as Map
import qualified Base.Set as Set
import qualified Data.Map.Lazy as LazyMap
import L4.Mixfix (MixfixPatternToken (..))
import L4.Syntax (RawName)

-- | What scope says an item of a phrase can be.
data PhraseItem = MkPhraseItem
  { spelling :: Maybe RawName
    -- ^ The name the item is, when it is one and not in brackets.
  , standsAlone :: Bool
    -- ^ Can the item be something other than a word of a rule: a literal, a
    -- bracket, a field, or a name that something in scope has, or that
    -- nothing has, so that it is reported as unknown? A name that only rules
    -- have as a word cannot.
  , wordOf :: Set Int
    -- ^ The rules (by their place in the list) a word of which the item can
    -- be: those with a word spelled like it that no binding nearer than the
    -- rule has.
  , applies :: Bool
    -- ^ Can the item be applied to the items after it: is it the name of a
    -- function, or of something whose type is not yet known, or of nothing
    -- in scope (so that it is reported as such), and not only a word?
  }
  deriving stock (Eq, Show)

-- | A mixfix rule in scope.
newtype PhraseRule = MkPhraseRule
  { pattern :: [MixfixPatternToken]
  }
  deriving stock (Eq, Show)

-- | A reading of a phrase, or of part of it. 'Int's are places of items.
data Reading
  = AsItem Int
    -- ^ The item itself.
  | Applied Int [Int]
    -- ^ A function and the items it is applied to.
  | Called Int [Int] [Reading]
    -- ^ A call of a rule (by its place in the list): the items that are its
    -- words, and its inputs, in order.
  | InfixName Int Int [Int]
    -- ^ An infix name: the function, its first input, and the items after
    -- the function.
  deriving stock (Eq, Ord, Show)

-- | What 'readPhrase' found.
data PhraseReading
  = OneReading Reading
  | NoReading
  | Ambiguous Reading Reading
    -- ^ Two of the readings that use the most words.
  deriving stock (Eq, Show)

data Level = Item | Application | Postfix | Prefix | Infix
  deriving stock (Eq, Ord, Show, Enum, Bounded)

-- | A reading with the number of items it uses as words.
type Scored = (Int, Reading)

readPhrase :: [PhraseRule] -> [PhraseItem] -> PhraseReading
readPhrase rules items =
  case cell Infix 0 n of
    [] -> NoReading
    [(_, r)] -> OneReading r
    (_, r1) : (_, r2) : _ -> Ambiguous r1 r2
  where
    n = length items
    itemAt :: Map Int PhraseItem
    itemAt = Map.fromList (zip [0 ..] items)
    ruleAt :: Map Int PhraseRule
    ruleAt = Map.fromList (zip [0 ..] rules)

    -- Every cell, each computed once, on demand.
    table :: LazyMap.Map (Level, Int, Int) [Scored]
    table = LazyMap.fromList
      [ ((l, i, j), compute l i j)
      | l <- [minBound .. maxBound], i <- [0 .. n - 1], j <- [i + 1 .. n]
      ]

    cell :: Level -> Int -> Int -> [Scored]
    cell l i j = fromMaybe [] (LazyMap.lookup (l, i, j) table)

    compute :: Level -> Int -> Int -> [Scored]
    compute l i j = best $ case l of
      Item -> [ (0, AsItem i) | j == i + 1, standsAlone i ]
      Application ->
        cell Item i j
          <> [ (0, Applied i [i + 1 .. j - 1]) | j - i >= 2, applies i, all standsAlone [i + 1 .. j - 1] ]
      Postfix -> cell Application i j <> calls (isShaped PostfixShape) i j
      Prefix -> cell Postfix i j <> calls (isShaped PrefixShape) i j
      Infix ->
        cell Prefix i j
          <> calls (isShaped InfixShape) i j
          <> [ (0, InfixName (i + 1) i [i + 2 .. j - 1])
             | j - i >= 2, standsAlone i, not (applies i), applies (i + 1)
             , all standsAlone [i + 2 .. j - 1]
             ]

    applies k = maybe False (.applies) (Map.lookup k itemAt)
    standsAlone k = maybe False (.standsAlone) (Map.lookup k itemAt)

    isWordOf r w k = case Map.lookup k itemAt of
      Just it -> it.spelling == Just w && Set.member r it.wordOf
      Nothing -> False

    isShaped shape r = shapeOf r == Just shape

    shapeOf r = do
      rule <- Map.lookup r ruleAt
      firstTok <- listToMaybe rule.pattern
      lastTok <- listToMaybe (reverse rule.pattern)
      pure $ case (firstTok, lastTok) of
        (MixfixKeyword _, _) -> PrefixShape
        (MixfixParam _, MixfixKeyword _) -> PostfixShape
        (MixfixParam _, MixfixParam _) -> InfixShape

    -- The calls of the rules of the given shape that span [i, j).
    calls :: (Int -> Bool) -> Int -> Int -> [Scored]
    calls shaped i j =
      [ (score, Called r ws ins)
      | (r, rule) <- Map.toList ruleAt
      , shaped r
      , (score, ws, ins) <- match r rule.pattern True i j
      ]

    -- The level of a rule's first input, when a word follows it: a postfix
    -- call's is a postfix call or tighter, so that @n squared squared@
    -- squares twice; an infix call's is any phrase.
    firstLevel r = if shapeOf r == Just PostfixShape then Postfix else Infix

    -- The level of a rule's last input: an infix call's is any phrase, a
    -- prefix call's a prefix call or tighter.
    lastLevel r = if shapeOf r == Just InfixShape then Infix else Prefix

    -- Match the rest of a pattern against the items [pos, j).
    match :: Int -> [MixfixPatternToken] -> Bool -> Int -> Int -> [(Int, [Int], [Reading])]
    match _ [] _ pos j = [ (0, [], []) | pos == j ]
    match r (MixfixKeyword w : rest) _ pos j =
      [ (s + 1, pos : ws, ins)
      | pos < j, isWordOf r w pos
      , (s, ws, ins) <- match r rest False (pos + 1) j
      ]
    match r (MixfixParam _ : rest) isFirst pos j = case rest of
      -- An input a word follows: it ends where that word is.
      MixfixKeyword _ : _ ->
        [ (s1 + s2, ws, rd : ins)
        | q <- [pos + 1 .. j - 1]
        , (s1, rd) <- cell (if isFirst then firstLevel r else Infix) pos q
        , (s2, ws, ins) <- match r rest False q j
        ]
      -- An input another input follows: one item.
      MixfixParam _ : _ ->
        [ (s, ws, AsItem pos : ins)
        | pos < j, standsAlone pos
        , (s, ws, ins) <- match r rest False (pos + 1) j
        ]
      -- The last input.
      [] -> [ (s, [], [rd]) | pos < j, (s, rd) <- cell (lastLevel r) pos j ]

-- | Keep the readings that use the most words, two at most: one is the
-- reading, two say that there is more than one.
best :: [Scored] -> [Scored]
best [] = []
best xs = take 2 (nubOrdOn snd [ x | x@(s, _) <- xs, s == top ])
  where
    top = maximum (map fst xs)

data Shape = PostfixShape | PrefixShape | InfixShape
  deriving stock (Eq, Show)

-- | The items a reading uses, in no particular order.
readingItems :: Reading -> [Int]
readingItems = \ case
  AsItem i -> [i]
  Applied h as -> h : as
  Called _ ws ins -> ws <> concatMap readingItems ins
  InfixName f x as -> f : x : as
