module L4.Parser.MixfixRegistry
  ( MixfixHintRegistry (..)
  , emptyMixfixHintRegistry
  , registerMixfixInfo
  , buildMixfixHintRegistry
  , hasMixfixHints
  , isKnownMixfixKeyword
  , followsAnInput
  , shadowMixfixWords
  , mixfixRulesWrittenAs
  , mixfixRulesEndingWith
  , closesMixfixCall
  , mixfixInputsAfter
  , mixfixInputCounts
  , showMixfixPattern
  , showKeywords
  ) where

import Base
import qualified Base.Map as Map
import qualified Base.Set as Set
import qualified Base.Text as Text
import qualified Data.List as List
import L4.Mixfix
import L4.Syntax

data MixfixHintRegistry = MkMixfixHintRegistry
  { byFirstKeyword :: Map RawName [MixfixInfo]
  , keywordUniverse :: Set RawName
  , inputsAfter :: Map RawName (Map Int [MixfixInfo])
    -- ^ For each keyword, the rules that have it by how many inputs come
    -- one after another right after it ('mixfixInputsAfter'). The parser
    -- asks this at every keyword it reads, so it is kept here rather than
    -- found by going through every rule.
  , wordsAfterInputs :: Set RawName
    -- ^ The words that come right after an input in some rule: @plus@ in
    -- @a `plus` b@, and @days after@ in @the day n `days after` d@, but not
    -- @the day@ ('followsAnInput').
  , shadowedWords :: Set RawName
    -- ^ Words of 'keywordUniverse' that the text being read does not take for
    -- mixfix words, because the rule around it has an input of that name
    -- ('shadowMixfixWords'). Empty in a module's own registry and in every
    -- registry merged from imports; only a rule's body reads a registry with
    -- any. It is kept apart from 'keywordUniverse' because that set's being
    -- empty is what puts the parser in its permissive mode ('hasMixfixHints'),
    -- and shadowing the only word of a file must not do that.
  }
  deriving stock (Show, Eq, Generic)
  deriving anyclass (NFData)

-- | Entries are merged with 'List.union', which drops a later copy equal to an
-- earlier one. A module's registry includes its imports' registries, so
-- merging with '<>' kept one copy of each hint per import PATH
-- (smucclaw\/l4-ide#1008). A 'MixfixInfo' is its pattern, keywords and arity,
-- and nothing else about the definition, so a copy that is equal is a copy
-- that no reader can tell apart: 'mixfixRulesWrittenAs' lists the rules a run
-- of tokens is written like, and its callers take the first or ask whether
-- every one of them satisfies a test of the rule's value; the other readers
-- ask only 'keywordUniverse' and 'inputsAfter', which is merged the same way.
instance Semigroup MixfixHintRegistry where
  MkMixfixHintRegistry m1 s1 i1 a1 w1 <> MkMixfixHintRegistry m2 s2 i2 a2 w2 =
    MkMixfixHintRegistry
      (Map.unionWith List.union m1 m2)
      (Set.union s1 s2)
      (Map.unionWith (Map.unionWith List.union) i1 i2)
      (Set.union a1 a2)
      (Set.union w1 w2)

instance Monoid MixfixHintRegistry where
  mempty = emptyMixfixHintRegistry

emptyMixfixHintRegistry :: MixfixHintRegistry
emptyMixfixHintRegistry =
  MkMixfixHintRegistry Map.empty Set.empty Map.empty Set.empty Set.empty

registerMixfixInfo :: MixfixInfo -> MixfixHintRegistry
registerMixfixInfo info =
  case firstKeyword info of
    Nothing -> mempty
    Just kw ->
      MkMixfixHintRegistry
        (Map.singleton kw [info])
        (Set.fromList info.keywords)
        (Map.fromListWith (Map.unionWith List.union)
          [ (k, Map.singleton (length (takeWhile isInput rest)) [info])
          | MixfixKeyword k : rest <- List.tails info.pattern
          ])
        (Set.fromList
          [ k
          | (MixfixParam _, MixfixKeyword k) <- zip info.pattern (drop 1 info.pattern)
          ])
        Set.empty
  where
    isInput = \ case
      MixfixParam _   -> True
      MixfixKeyword _ -> False

hasMixfixHints :: MixfixHintRegistry -> Bool
hasMixfixHints hints = not (Set.null hints.keywordUniverse)

isKnownMixfixKeyword :: RawName -> MixfixHintRegistry -> Bool
isKnownMixfixKeyword kw hints =
  kw `Set.member` hints.keywordUniverse && kw `Set.notMember` hints.shadowedWords

-- | Is this a word of a rule in scope that comes right after an input in some
-- rule, as @plus@ does in @a `plus` b@? Only such a word can follow an operand
-- in a call. A word that only ever begins its rules, as @the day@ begins
-- @the day n `days after` d@, cannot: after an operand it is a name like any
-- other, so @DATE_SERIAL `the day`@ applies @DATE_SERIAL@ to whatever
-- @the day@ is there, an input or a name defined under a @WHERE@ or by a
-- @LET@, and is not a postfix use of the rule on @DATE_SERIAL@
-- (smucclaw\/l4-ide#1127).
followsAnInput :: RawName -> MixfixHintRegistry -> Bool
followsAnInput kw hints =
  isKnownMixfixKeyword kw hints && kw `Set.member` hints.wordsAfterInputs

-- | The registry as the body of a rule reads it, when the rule's own inputs
-- have these names: a word that is the name of an input is that input there,
-- and no longer a word of a mixfix rule. In a rule with an input called
-- @the day@, in a file with a rule @the day a is before b@, the call
-- @DATE_SERIAL the day@ is @DATE_SERIAL@ applied to the input, and not
-- @the day@ applied to @DATE_SERIAL@ (smucclaw\/l4-ide#1076). The same choice
-- is made for the line that DEFINES a rule, by the first argument of
-- 'mixfixRulesWrittenAs'.
--
-- The words stay in 'keywordUniverse', so a file whose only word is shadowed
-- still has hints and the parser is not permissive in its rules.
shadowMixfixWords :: [RawName] -> MixfixHintRegistry -> MixfixHintRegistry
shadowMixfixWords names hints =
  case filter (`Set.member` hints.keywordUniverse) names of
    []     -> hints
    words' -> hints { shadowedWords = Set.union (Set.fromList words') hints.shadowedWords }

-- | The mixfix rules in scope that a run of tokens is written in the form of.
--
-- Each token is its name when it is a bare name and 'Nothing' when it is
-- anything else (a literal, a bracket, a constructor applied to something). A
-- rule's form is its pattern: the run must be as long as the pattern, and
-- where the pattern has a keyword the run must hold that very name; where it
-- has an input the run may hold anything. So @Red `costs` 0@ is written in the
-- form of @c `costs` n@, and @Red `costs`@ and @Red `cost` 0@ are not.
--
-- The first argument holds the names that the definition being read has for its
-- own inputs. A run that holds one of them where the pattern has a keyword
-- holds an input there, not the rule's word, so it is no use of that rule:
-- @total plus y@, whose GIVEN names @plus@ and @y@, is a rule called @total@
-- with two inputs, and not a line written like @a `plus` b@.
mixfixRulesWrittenAs :: [RawName] -> [Maybe RawName] -> MixfixHintRegistry -> [MixfixInfo]
mixfixRulesWrittenAs inputs toks hints =
  [ info
  | infos <- Map.elems hints.byFirstKeyword
  , info <- infos
  , length info.pattern == length toks
  , and (zipWith slotHolds info.pattern toks)
  ]
  where
    slotHolds = \ case
      MixfixKeyword kw -> \ tok -> tok == Just kw && kw `notElem` inputs
      MixfixParam _    -> const True

-- | How many inputs come one after another right after a keyword, in the
-- rules in scope that have it: 2 after `lies within` in
-- @x `lies within` low high@. 'Nothing' when no rule has the keyword, or when
-- the rules that have it do not agree.
mixfixInputsAfter :: RawName -> MixfixHintRegistry -> Maybe Int
mixfixInputsAfter kw hints =
  case Map.keys (mixfixInputCounts kw hints) of
    [n] -> Just n
    _ -> Nothing

-- | The rules in scope that have a keyword, by how many inputs come one after
-- another right after it: more than one count when they do not agree.
mixfixInputCounts :: RawName -> MixfixHintRegistry -> Map Int [MixfixInfo]
mixfixInputCounts kw hints = Map.findWithDefault Map.empty kw hints.inputsAfter

-- | The rules in scope whose last word is this keyword, as @days@ is the last
-- word of @d `plus` n `days`@.
mixfixRulesEndingWith :: RawName -> MixfixHintRegistry -> [MixfixInfo]
mixfixRulesEndingWith kw hints =
  [ info
  | info <- Map.findWithDefault [] 0 (mixfixInputCounts kw hints)
  , endsWithKw info.pattern
  ]
  where
    endsWithKw pat = case reverse pat of
      MixfixKeyword k : _ -> k == kw
      _ -> False

-- | Does this keyword, met after the last input of a call, end that call? It
-- does when it is a word of the rules in scope (and not an input of the rule
-- being read, 'shadowMixfixWords') and some rule with more than one word ends
-- with it: @days@ ends the call @start `plus` 28 `days`@ of the rule
-- @d `plus` n `days`@. A rule whose only word is its last one, such as
-- @n `squared`@, is a postfix operator and does not count.
closesMixfixCall :: RawName -> MixfixHintRegistry -> Bool
closesMixfixCall kw hints =
  isKnownMixfixKeyword kw hints
    && any (\ info -> length info.keywords > 1) (mixfixRulesEndingWith kw hints)

-- | A rule's pattern as a drafter writes it, its inputs by the names its
-- definition gave them and its keywords in backticks: @c `costs` n@.
showMixfixPattern :: MixfixInfo -> Text
showMixfixPattern info = Text.unwords (map word info.pattern)
  where
    word = \ case
      MixfixKeyword kw -> "`" <> rawNameToText kw <> "`"
      MixfixParam n    -> rawNameToText n

showKeywords :: MixfixHintRegistry -> [Text]
showKeywords hints = map rawNameToText $ Set.toList hints.keywordUniverse

buildMixfixHintRegistry :: Module Name -> MixfixHintRegistry
buildMixfixHintRegistry =
  foldTopDecls gatherTop
  where
    gatherTop :: TopDecl Name -> MixfixHintRegistry
    gatherTop = \case
      Decide _ dec -> foldDecides gatherDecide dec
      Assume _ ass -> gatherAssume ass
      -- A heading only groups the rules under it: they are in scope in the
      -- whole module, and so are their forms. 'foldTopDecls' does not look
      -- inside a section, so the rules under one are found here.
      Section _ (MkSection _ _ _ decls) -> foldMap gatherTop decls
      _ -> mempty

    gatherDecide :: Decide Name -> MixfixHintRegistry
    gatherDecide (MkDecide _ tysig appForm _) =
      maybe mempty registerMixfixInfo (extractMixfixInfo tysig appForm)

    gatherAssume :: Assume Name -> MixfixHintRegistry
    gatherAssume (MkAssume _ tysig appForm _) =
      maybe mempty registerMixfixInfo (extractMixfixInfo tysig appForm)
