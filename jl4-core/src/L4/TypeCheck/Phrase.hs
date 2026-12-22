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
-- brackets, unless both operators declare a fixity.
--
-- A binary infix rule may declare a priority and a direction
-- (@\@infixl 6@, 'declaredFixity'). A call of such a rule keeps only the
-- readings in which its first and last inputs are admissible ('admits'): an
-- input that is a call of another such rule is admissible when that rule's
-- priority is higher, or when it is equal and both rules associate towards
-- that input (@\@infixl@ on the left, @\@infixr@ on the right). Any other
-- input is admissible, so a rule that declares nothing groups as before.
-- Equal priorities whose directions do not agree (one each way, or either
-- @\@infix@) neither group nor exclude: the reading is kept, and its clash
-- is for the checker to report ('readingClashes').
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
  , readingClashes
  ) where

import Base
import qualified Base.Map as Map
import qualified Base.Set as Set
import qualified Data.Map.Lazy as LazyMap
import L4.Lexer (FixityDirection (..))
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
data PhraseRule = MkPhraseRule
  { pattern :: [MixfixPatternToken]
  , declaredFixity :: Maybe (Int, FixityDirection)
    -- ^ The priority and direction of a binary infix rule, when every
    -- signature of it declares the same. 'Nothing' for any other rule: its
    -- calls are grouped by nothing but the words they use.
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
  case best (cell Infix 0 n) of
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

    -- A cell keeps the best readings of each kind of top node that the
    -- fixity of a call around it tells apart ('topFixity'), not only the
    -- best overall, so that a reading a call cannot take as its input does
    -- not crowd out one it can. With no fixity declared, there is one kind,
    -- and a cell keeps the best readings.
    compute :: Level -> Int -> Int -> [Scored]
    compute l i j = concatMap best $ groupOn (topFixity . snd) $ sortOn (topFixity . snd) $ case l of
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

    -- The calls of the rules of the given shape that span [i, j), whose
    -- inputs the rule's fixity admits.
    calls :: (Int -> Bool) -> Int -> Int -> [Scored]
    calls shaped i j =
      [ (score, Called r ws ins)
      | (r, rule) <- Map.toList ruleAt
      , shaped r
      , (score, ws, ins) <- match r rule.pattern True i j
      , admits ruleAt r ins
      ]

    -- The declared fixity of the rule a reading calls at its top, if any.
    topFixity :: Reading -> Maybe (Int, FixityDirection)
    topFixity = fixityAtTop ruleAt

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

-- | The declared fixity of the rule a reading calls at its top, if any.
fixityAtTop :: Map Int PhraseRule -> Reading -> Maybe (Int, FixityDirection)
fixityAtTop ruleAt = \ case
  Called r _ _ -> (.declaredFixity) =<< Map.lookup r ruleAt
  _ -> Nothing

-- | Does the fixity of a rule admit the inputs of a call of it? Only a
-- binary infix rule with a declared fixity can refuse: an input that calls
-- another such rule at its top must bind tighter, or as tight and associate
-- towards that input. Equal priorities whose directions do not agree are
-- admitted, as a clash ('readingClashes').
admits :: Map Int PhraseRule -> Int -> [Reading] -> Bool
admits ruleAt r ins = case (Map.lookup r ruleAt >>= (.declaredFixity), ins) of
  (Just outer, [lhs, rhs]) -> side outer FixityLeft lhs && side outer FixityRight rhs
  _ -> True
  where
    side (prio, dir) towards input = case fixityAtTop ruleAt input of
      Nothing -> True
      Just (prio', dir')
        | prio' /= prio -> prio' > prio
        | dir == dir', dir /= FixityNone -> dir == towards
        | otherwise -> True

-- | Each clash of fixity in a reading: the rules (by their place in the
-- list) of the two calls whose equal priorities do not agree on a
-- direction, the one written first first.
readingClashes :: [PhraseRule] -> Reading -> [(Int, Int)]
readingClashes rules = go
  where
    ruleAt = Map.fromList (zip [0 ..] rules)
    go = \ case
      AsItem _ -> []
      Applied _ _ -> []
      InfixName {} -> []
      Called r _ ins -> here r ins <> concatMap go ins
    here r ins = case (Map.lookup r ruleAt >>= (.declaredFixity), ins) of
      (Just (prio, dir), [lhs, rhs]) ->
        [ (r', r) | Called r' _ _ <- [lhs], clash (prio, dir) lhs ]
          <> [ (r, r') | Called r' _ _ <- [rhs], clash (prio, dir) rhs ]
      _ -> []
    clash (prio, dir) input = case fixityAtTop ruleAt input of
      Just (prio', dir') -> prio' == prio && not (dir == dir' && dir /= FixityNone)
      Nothing -> False

data Shape = PostfixShape | PrefixShape | InfixShape
  deriving stock (Eq, Show)

-- | The items a reading uses, in no particular order.
readingItems :: Reading -> [Int]
readingItems = \ case
  AsItem i -> [i]
  Applied h as -> h : as
  Called _ ws ins -> ws <> concatMap readingItems ins
  InfixName f x as -> f : x : as
