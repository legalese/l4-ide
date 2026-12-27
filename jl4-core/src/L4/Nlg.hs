module L4.Nlg (
  simpleLinearizer,
  markedLinearizer,
  markFrame,
  possessiveOf,
  stripFrameMarks,
  localiseMarked,
  simpleLinearizerIn,
  linearizeDirectives,
  linearizeDirectivesIn,
  linearizeDirectivesWith,
  selectLanguage,
  NlgSite (..),
  decideNlg,
  decideNlgSite,
  promoteHeadInputNlg,
  promoteHeadInputNlgWith,
  prepareModules,
  carriesLanguage,
  moduleLanguages,
  documentLanguage,
  Linearize (..),
  lin,
  unescapeNlgText,
  isLeadIn,
  leadsItsBody,
  -- * Splicing a call's arguments into its herald
  NlgFnInfo (..),
  nlgFnInfo,
  constantWordings,
  constantSlots,
  constantSlotsInside,
  textNlg,
  inlineActWordings,
  substituteNlgCalls,
  substituteNlgCall,
  substituteNlgCallMarked,
  nlgRefs,
  refsFollowedByWords,
  isOmittedSlot,
  omittedRefs,
  sentenceForUse,
  readingAlike,
  alikeKey,
  takingBack,
  leavesOut,
  calledRule,
  headingOf,
  daydateLiteral,
  mixfixTokens,
  substituteNlgCallsIn,
  substituteNlgDirective,
  substituteNlgDirectiveIn,
  renderNlgWith,
  renderNlgWithIn,
  normalizeWs,
  oxford,
  isFulfilledExpr,
  owesNothingExpr,
  trimLadder,
  -- * The mark of a default the checker added
  byDefaultPhrase,
) where

import Base
import qualified Base.Text as Text
import qualified Data.Graph as Graph
import qualified Data.Map.Strict as Map
import qualified Data.Set as Set

import L4.Annotation
import L4.Lexer (LangTag, ModalSlot (..), ModalWords, PosToken, chosenModalWord, isNlgEscapable, langMatchRank, noModalWords)
import L4.Syntax
import L4.Utils.Ratio (prettyRatio)
import L4.Desugar
import L4.Nlg.Phrasebook (Phrasebook, phrasebookFor, maqaf)
import Optics
import Data.Ratio (denominator, numerator)
import Data.Time (fromGregorianValid)
import qualified Data.Time.Format as TimeFormat
import Data.Char (isAlphaNum, isLetter, isPunctuation, isSpace)

-- | Convert a deontic modal to its text representation for NLG
deonticModalText :: DeonticModal -> Text
deonticModalText = \case
  DMust    -> "must"
  DMay     -> "may"
  DMustNot -> "must not"
  DDo      -> "do"

-- | The slot of a module's @\@modals@ setting that chooses the word for a modal.
-- @DO@ is the @shall@ slot: that is the word @l4 render@ prints for it, and a
-- module that chooses "will" for it chooses it here too.
deonticModalSlot :: DeonticModal -> ModalSlot
deonticModalSlot = \case
  DMust    -> SlotMust
  DMay     -> SlotMay
  DMustNot -> SlotMustNot
  DDo      -> SlotShall

-- TODO: I would like to be able to attach meta information and
-- to be able to tell apart variables, parameters and global definitions.
-- So, perhaps we rather want a 'Doc' type?
-- Or, like GF, a typed LinTree type that performs pre-analysis steps
data LinToken = MkLinToken
  { payload :: Text
  , type' :: LinType
  }
  deriving stock (Show, Eq, Ord, Generic)

data LinType
  = LinText
  | LinModal !ModalSlot
    -- ^ The word for a modal. It is a frame word, and is read as one everywhere
    -- ('isFrameLike') unless the module chose a word for its slot, which
    -- 'withModalWords' puts in its place as the author's own text.
  | LinFrame
    -- ^ A word the LINEARIZER supplies rather than the author: "is equal to",
    -- "with", "not". Only these are looked up in a phrasebook ('localize');
    -- an author's text, a literal and a name never are.
  | LinVar
  | LinUser
  | LinPossessive
  | LinPunctuation
  deriving stock (Show, Eq, Ord, Generic)

newtype LinTree = MkLinTree
  { tokens :: [LinToken]
  }
  deriving stock (Show, Eq, Ord, Generic)
  deriving newtype (Semigroup, Monoid)

instance IsString LinTree where
  fromString = frame . Text.pack

-- | Linearize an expression into plain text.
-- This linearizer does not attempt to do any smart operations, such as capitalization.
simpleLinearizer :: Linearize a => a -> Text
simpleLinearizer = renderLinTree . linearize

-- | 'simpleLinearizer' with the frame words in a language, plus the English
-- frame words that language's phrasebook had no entry for.
--
-- With 'Nothing', or a language that has no phrasebook, the text is exactly
-- 'simpleLinearizer''s and the set is empty.
simpleLinearizerIn :: Linearize a => Maybe LangTag -> a -> (Text, Set.Set Text)
simpleLinearizerIn = simpleLinearizerWith noModalWords

-- | 'simpleLinearizerIn' with the words the module chose for its modals
-- ('withModalWords'). With 'noModalWords' it is 'simpleLinearizerIn'.
simpleLinearizerWith :: Linearize a => ModalWords -> Maybe LangTag -> a -> (Text, Set.Set Text)
simpleLinearizerWith ws mlang a = first renderLinTree (localizeIn mlang (withModalWords ws (linearize a)))

-- | Whether a token is a word of the linearizer's own, and so one a phrasebook
-- may translate: a frame word, or the word for a modal.
isFrameLike :: LinType -> Bool
isFrameLike = \case
  LinFrame   -> True
  LinModal _ -> True
  _          -> False

-- | Put the module's chosen word in place of the word for each modal it chose
-- one for. The chosen word is the author's own text, so a phrasebook does not
-- translate it; a modal it chose nothing for stays a frame word, and prints as
-- before. 'noModalWords' leaves the tree as it was.
withModalWords :: ModalWords -> LinTree -> LinTree
withModalWords ws (MkLinTree toks) = MkLinTree (map choose toks)
 where
  choose t = case t.type' of
    LinModal slot | Just w <- chosenModalWord slot ws -> t { type' = LinText, payload = w }
    _ -> t

-- | 'simpleLinearizer' with its frame words marked, for text that is kept and put
-- into a language later. @l4 render@ builds its sentences before a writer sees
-- them, so it cannot translate them as 'simpleLinearizerIn' does while
-- linearizing; the marks carry the distinction between the author's words and the
-- renderer's as far as the writer. The backtick round a name works the same way.
markedLinearizer :: Linearize a => a -> Text
markedLinearizer =
    plainPossessives
  . Text.replace (Text.unwords (map markFrame ["is", "equal", "to"])) (markFrame "is")
  . renderTokens markFrame
  . sayNothingOwed
  . linearize

-- | The keyword @FULFILLED@ inside a sentence that @l4 render@ keeps, such as a
-- contract written as an argument to a rule, said as the text says it everywhere
-- else (smucclaw/l4-ide#1165). A sentence that is the keyword and nothing else is
-- left, because the document and its JSON form know a result that owes nothing by
-- that leaf. It runs after the linearizer has left out what it leaves out, and
-- only for @l4 render@: @l4 nlg@ does not come through here.
sayNothingOwed :: LinTree -> LinTree
sayNothingOwed tree@(MkLinTree [_]) = tree
sayNothingOwed (MkLinTree toks) = MkLinTree (concatMap say toks)
 where
  say t
    | t.type' == LinVar, t.payload == "FULFILLED" = nothingOwedPhrase.tokens
    | otherwise                                   = [t]

-- | "nothing further is owed", in one token: 'markedTree' puts an empty word
-- between two marked tokens, which would stop a phrasebook matching the phrase.
nothingOwedPhrase :: LinTree
nothingOwedPhrase = frame "nothing further is owed"

-- | The possessive the linearizer supplies, set against what it follows and spelt
-- to fit it. The linearizer writes it apart from the word before it, so this finds
-- that and never an apostrophe of the author's.
plainPossessives :: Text -> Text
plainPossessives t = case Base.unsnoc (Text.splitOn " 's" t) of
  Just (owners, rest) -> Text.concat (map possessiveOf owners <> [rest])
  Nothing             -> t

-- | "the applicant's", but "the facts'". Spelling, and nothing more: a word ending
-- in one s takes the apostrophe alone, and one ending in two is a singular such as
-- "the witness's". A trailing backtick closes a name, and comes before either.
possessiveOf :: Text -> Text
possessiveOf t
  | lastWord == "it"                      = t <> "s"
  | Text.isSuffixOf "ss" s                = t <> "'s"
  | Text.isSuffixOf "s" s                 = t <> "'"
  | otherwise                             = t <> "'s"
 where
  s = fromMaybe t (Text.stripSuffix "`" t)
  lastWord = Text.takeWhileEnd (/= ' ') s

-- | Whether an expression is the keyword @FULFILLED@, the result that says
-- nothing further is owed.
isFulfilledExpr :: Expr Resolved -> Bool
isFulfilledExpr = \case
  App _ n [] -> nameToText (getActual n) == "FULFILLED"
  _          -> False

-- | An @IF@, a @BRANCH@ or a @CONSIDER@.
isLadder :: Expr Resolved -> Bool
isLadder = \case
  IfThenElse{} -> True
  MultiWayIf{} -> True
  Consider{}   -> True
  _            -> False

-- | Whether every result of an expression is the keyword @FULFILLED@, at any
-- depth, so that whichever way it goes nothing further is owed. It looks at
-- results only, never at what a condition or a case tests. A @CONSIDER@ counts
-- only with an @OTHERWISE@: without one, a value that matches no case has no
-- answer.
owesNothingExpr :: Expr Resolved -> Bool
owesNothingExpr = onlyFulfilledExpr True

-- | Whether every result that is written is the keyword, whether or not the cases
-- of a @CONSIDER@ cover every value.
writesOnlyFulfilledExpr :: Expr Resolved -> Bool
writesOnlyFulfilledExpr = onlyFulfilledExpr False

-- | The walk behind both; the flag asks a @CONSIDER@ for an @OTHERWISE@.
onlyFulfilledExpr :: Bool -> Expr Resolved -> Bool
onlyFulfilledExpr needsOtherwise = go
 where
  go e = case carameliseNode e of
    IfThenElse _ _ t f -> all go [t, f]
    MultiWayIf _ gs o  -> all go (o : [ f | MkGuardedExpr _ _ f <- gs ])
    Consider _ _ br    ->
      not (null br)
        && (not needsOtherwise || any isOtherwise br)
        && all (\ (MkBranch _ _ f) -> go f) br
    RAnd _ a b         -> all go [a, b]
    ROr _ a b          -> all go [a, b]
    Where _ b _        -> go b
    LetIn _ _ b        -> go b
    e'                 -> isFulfilledExpr e'
  isOtherwise (MkBranch _ lbl _) = case lbl of
    Otherwise _ -> True
    _           -> False

-- | The words of a result, left out when the result owes nothing
-- ('owesNothingExpr').
ifNotFulfilled :: Expr Resolved -> [LinTree] -> [LinTree]
ifNotFulfilled e ws
  | owesNothingExpr e = []
  | otherwise         = ws

-- | The arms that are left when a ladder's last @ELSE@ or @OTHERWISE@ goes
-- unsaid, or 'Nothing' when it is to be said. It goes unsaid when it owes
-- nothing, and the arms just before it that owe nothing go with it: a ladder is
-- decided in order, so whatever reaches them owes nothing either way. It is said,
-- and they stay, where the arm that would then be last writes only the keyword all
-- the same (a @CONSIDER@ with no @OTHERWISE@ is in it): without it the ladder
-- would end on a condition over a result that owes nothing (that guard is
-- assumed, not ruled, decided by Claude 2026-12-17, pending Meng's review).
--
-- The document of @l4 render@ and the sentences of the linearizer both cut their
-- ladders with this, so they cut alike.
trimLadder
  :: (r -> Bool) -- ^ whether a result owes nothing
  -> (r -> Bool) -- ^ whether every result it writes is the keyword
  -> (a -> r)    -- ^ the result of an arm
  -> [a]         -- ^ the arms before the last
  -> r           -- ^ the last result
  -> Maybe [a]
trimLadder owes onlyKeyword result arms lastArm
  | owes lastArm
  , kept@(final : _) <- dropWhile (owes . result) (reverse arms)
  , not (onlyKeyword (result final)) = Just (reverse kept)
  | otherwise = Nothing

-- | 'trimLadder' over expressions.
trimExprLadder :: (a -> Expr Resolved) -> [a] -> Expr Resolved -> Maybe [a]
trimExprLadder = trimLadder owesNothingExpr writesOnlyFulfilledExpr

-- | The cases of a @CONSIDER@ without what a last @OTHERWISE@ takes with it when
-- it goes unsaid ('trimLadder').
withoutFulfilledOtherwise :: [Branch Resolved] -> [Branch Resolved]
withoutFulfilledOtherwise br = case reverse br of
  MkBranch _ (Otherwise _) e : rest
    | Just kept <- trimExprLadder (\ (MkBranch _ _ f) -> f) (reverse rest) e -> kept
  _ -> br

-- | The words of a @LEST@. One that owes nothing is left out after @MAY@, where
-- that is the default. After @MUST@, @SHANT@ and @DO@ the default is @BREACH@, so
-- it says something and is kept, in the words @l4 render@ uses for it.
lestWords :: DeonticModal -> Expr Resolved -> [LinTree] -> [LinTree]
lestWords modal lest ws
  | not (owesNothingExpr lest) = ws
  | DMay <- modal              = []
  | otherwise                  = [ frame "lest", nothingOwedPhrase ]

-- | Mark words as the renderer's own. Unicode noncharacters, which are set aside
-- for a program's internal use, so they cannot occur in an author's text.
markFrame :: Text -> Text
markFrame t = Text.singleton frameOpen <> t <> Text.singleton frameClose

frameOpen, frameClose :: Char
frameOpen  = '\xFDD0'
frameClose = '\xFDD1'

stripFrameMarks :: Text -> Text
stripFrameMarks = Text.filter (\c -> c /= frameOpen && c /= frameClose)

-- | Put marked text into a language, through the same phrasebook lookup as
-- 'simpleLinearizerIn', so a phrase reads the same in @l4 nlg@ and in @l4 render@.
-- A language with no phrasebook keeps the English, unmarked. A phrasebook is keyed
-- in lower case, and a capital at the start of a frame word means nothing to it.
localiseMarked :: Maybe LangTag -> Text -> Text
localiseMarked mlang t = case phrasebookFor =<< mlang of
  Nothing -> stripFrameMarks t
  Just pb -> renderLinTree (fst (localize pb (markedTree t)))

-- | Marked text as tokens: what is marked becomes frame words, one a word, as
-- 'hcat' lays them out, so that a phrase can match across them.
markedTree :: Text -> LinTree
markedTree t0 = case Text.break (== frameOpen) t0 of
  (plain0, rest)
    | Just after' <- Text.stripPrefix " " plain0 -> text " " <> markedTree (after' <> rest)
    | Text.null rest -> text plain0
    | otherwise ->
        let (marked, after) = Text.break (== frameClose) (Text.drop 1 rest)
            framed = mconcat (intersperse (text " ") (map (frame . Text.toLower) (Text.words marked)))
        in text plain0 <> framed <> markedTree (Text.drop 1 after)

renderLinTree :: LinTree -> Text
renderLinTree = renderTokens id

renderTokens :: (Text -> Text) -> LinTree -> Text
renderTokens onFrame tree =
  let
    sp :: Text
    sp = " "

    prettyLinTok :: LinToken -> Text
    prettyLinTok t = case t.type' of
      LinPossessive -> "'" <> t.payload
      LinPunctuation -> t.payload <> sp
      LinUser -> t.payload
      LinVar -> "`" <> t.payload <> "`"
      LinText -> t.payload
      LinFrame -> onFrame t.payload
      LinModal _ -> onFrame t.payload
  in
    case tree.tokens of
      [] -> ""
      (x:xs) -> Text.stripStart (prettyLinTok x) <> mconcat (fmap prettyLinTok xs)

localizeIn :: Maybe LangTag -> LinTree -> (LinTree, Set.Set Text)
localizeIn mlang tree = case phrasebookFor =<< mlang of
  Nothing -> (tree, Set.empty)
  Just pb -> localize pb tree

-- | Replace a linearization's frame phrases with a phrasebook's renderings,
-- and report the English words it has no entry for.
--
-- A RUN is a maximal stretch of frame tokens separated only by the spaces
-- 'hcat' puts between them. So "is", "equal" and "to" arrive as one run and
-- can match the single phrase "is equal to". Within a run the longest phrase
-- wins. A word with no entry stays English and is reported; a token with no
-- letter in it ("%", a space) is neither translated nor reported.
--
-- A rendering that ends in a maqaf is a prefix, and it swallows the space
-- after it, so "שווה ל־" meets its value as "שווה ל־200".
localize :: Phrasebook -> LinTree -> (LinTree, Set.Set Text)
localize pb (MkLinTree toks0) = first MkLinTree (go toks0)
 where
  go [] = ([], Set.empty)
  go ts@(t : rest0)
    | isFrameWord t =
        let (run, rest)     = spanRun ts
            (out, misses)   = translate (concatMap (Text.words . (.payload)) (filter isFrameWord run))
            glue            = case reverse out of
                                (w : _) -> Text.takeEnd 1 w == Text.singleton maqaf
                                []      -> False
            rest'           = if glue then dropSpace rest else rest
            (more, misses') = go rest'
        in (intersperse spaceTok (map frameTok out) <> more, misses <> misses')
    | otherwise = first (t :) (go rest0)

  -- A run keeps the spaces BETWEEN its words but not a trailing one. That
  -- space separates the run from whatever follows, so it is emitted after it.
  spanRun ts =
    let (run, rest) = span (\ t -> isFrameWord t || isSpaceTok t) ts
        trailing    = reverse (takeWhile isSpaceTok (reverse run))
    in (take (length run - length trailing) run, trailing <> rest)

  dropSpace (t : ts) | isSpaceTok t = ts
  dropSpace ts = ts

  translate [] = ([], Set.empty)
  translate ws@(w : ws') =
    case [ (n, r) | n <- [length ws, length ws - 1 .. 1]
                  , Just r <- [Map.lookup (take n ws) pb] ] of
      (n, r) : _ -> first (r :) (translate (drop n ws))
      []         -> bimap (w :) (if Text.any isLetter w then Set.insert w else id)
                          (translate ws')

  isFrameWord t = isFrameLike t.type' && Text.any isLetter t.payload
  isSpaceTok t  = (t.type' == LinText || isFrameLike t.type') && not (Text.null t.payload)
                  && Text.all (== ' ') t.payload
  frameTok w    = MkLinToken { payload = w, type' = LinFrame }
  spaceTok      = MkLinToken { payload = " ", type' = LinText }

-- | Render in a particular language, by promoting each node's rendering for
-- that language into the slot every reader already looks at.
--
-- __A rewrite rather than a parameter on 'Linearize', deliberately.__ Every
-- consumer of an annotation reads 'annNlg' and nothing else — this linearizer,
-- LSP hover, the docassemble and Blawx exporters, the relational lowering.
-- Threading a language through all of them means changing all of them, and
-- 'Linearize' has nowhere to put it. Moving the requested rendering into
-- 'annNlg' first makes every one of them language-aware without any of them
-- being touched, and it is exactly what makes a bilingual document SET
-- producible: run the same pipeline twice, once per language.
--
-- @'selectLanguage' 'Nothing'@ is the identity, so every existing caller — the
-- @.nlg.golden@ producer included — is byte-for-byte unaffected.
--
-- It only rewrites 'Name' nodes because those are the only nodes an @\@nlg@
-- annotation ever attaches to (measured 2026-09-19; even an annotation written
-- under an expression lands on the last 'Name' in that expression's range).
selectLanguage :: Maybe LangTag -> Module Resolved -> Module Resolved
selectLanguage Nothing  m = m
selectLanguage mlang    m = over (gplate @Name) promote m
 where
  promote :: Name -> Name
  promote n = case nlgFor mlang (getAnno n) of
    Nothing -> n
    Just r  -> n & annoOf %~ setNlg r

-- ----------------------------------------------------------------------------
-- Where a DECIDE's @nlg landed, and what to do about a head's input
-- ----------------------------------------------------------------------------

-- | Which annotation-bearing position of a @DECIDE@ its @\@nlg@ was found in.
--
-- Only 'decideNlgSite' produces these. 'promoteHeadInputNlg' reads them to
-- tell an INPUT's annotation apart from the rule's own, and 'decideNlg' reads
-- them to refuse a @GIVEN@ gloss as the rule's sentence. Inferring
-- that from the 'Nlg' after the fact is not possible — the same sentence can
-- legitimately sit in either place.
data NlgSite
  = NlgOnDeclaration
    -- ^ The enclosing 'TopDecl'\'s annotation, the @DECIDE@\'s own, the app
    -- form's, or the body's. All four mean "the rule", so they are one case.
  | NlgOnHeadName
    -- ^ The rule's name in its head, or one of its @AKA@ names.
  | NlgOnHeadInput Resolved
    -- ^ An appform argument THE AUTHOR WROTE IN THE HEAD, which is that input's
    -- BINDING occurrence. This is the case the two projections used to disagree
    -- about; see 'promoteHeadInputNlg'.
  | NlgOnHoistedInput Resolved
    -- ^ An appform argument the TYPE CHECKER put there. A head with no arguments
    -- gets the @GIVEN@\'s term names hoisted into it
    -- (@L4.TypeCheck.checkTermAppFormTypeSigConsistency@, whose own @TODO@ says
    -- "the appform occurrences aren't truly there"), so an annotation found on
    -- one of these was written in the @GIVEN@ and is an input gloss.
    --
    -- The two are told apart by whether the argument still has a source range:
    -- the hoist applies 'L4.Annotation.clearSourceAnno', which sets @range@ to
    -- 'Nothing'. That is the only place in the pipeline where an appform argument
    -- has no range, and it is exactly the distinction that matters here.
  | NlgOnGivenName Resolved
    -- ^ A @GIVEN@ name that is not in the appform at all — in practice a type
    -- variable, which @filter isTerm@ leaves out of the hoist.
  deriving stock (Show, Eq, Generic)

-- | The @\@nlg@ attached to a @DECIDE@, __wherever it landed__, with the
-- position it was found in.
--
-- __One lookup, three projections.__ Authors place a herald differently for
-- @MEANS@ (where it lands on an appform argument) and for @DECIDE … IF@ (where
-- it lands on the head name), so every annotation-bearing position of the
-- declaration is searched. This used to be two hand-kept copies of the same
-- list — one private to 'L4.Export.Document', one in 'L4.Relational.Lower' —
-- and @l4 nlg@ had no copy at all, which is exactly how the three came to
-- disagree (smucclaw\/l4-ide#972). It is one function now, and the order below
-- is the order both copies had.
--
-- The optional 'Anno' is the enclosing 'TopDecl'\'s, where an annotation
-- written above the declaration lands; pass 'Nothing' where you do not have it.
-- Measured on @jl4\/examples\/relational\/tiers.l4@: a @\@ref@ written on the
-- line above @GIVEN@ is found /only/ there.
decideNlgSite :: Maybe Anno -> Decide Resolved -> Maybe (NlgSite, Nlg)
decideNlgSite mouter (MkDecide decAnno (MkTypeSig _ (MkGivenSig _ names) _) (MkAppForm afAnno headName appArgs maka) body) =
  -- 'asum' rather than @foldr (<|>) Nothing@: same first-Just semantics, and
  -- '<|>' is not in scope in this module.
  asum $
       [ (NlgOnDeclaration,) <$> (outer ^. annNlg) | outer <- toList mouter ]
    <> [ (NlgOnDeclaration,) <$> decAnno ^. annNlg
       , (NlgOnDeclaration,) <$> afAnno ^. annNlg
       , (NlgOnDeclaration,) <$> body ^. annoOf % annNlg
       , (NlgOnHeadName,)    <$> getOriginal headName ^. annoOf % annNlg
       ]
    -- An @AKA@ name is another spelling of the head name, so a herald it claims
    -- is the rule's. A herald on its own line under @\`r\` p AKA \`a\`@ lands
    -- here, after the input; without this position @l4 render@ lost it and
    -- @l4 nlg@ could not fill its slots (smucclaw\/l4-ide#978).
    <> [ (NlgOnHeadName,)    <$> getOriginal a ^. annoOf % annNlg | MkAka _ as <- toList maka, a <- as ]
    <> [ (siteOfAppArg a,)   <$> getOriginal a ^. annoOf % annNlg | a <- appArgs ]
    <> [ (NlgOnGivenName r,) <$> getOriginal r ^. annoOf % annNlg | MkOptionallyTypedName _ r _ _ <- names ]
 where
  siteOfAppArg a
    | isJust (rangeOf (getOriginal a)) = NlgOnHeadInput a
    | otherwise                        = NlgOnHoistedInput a

-- | The rule's OWN sentence: 'decideNlgSite', kept only when the herald was
-- found at a position that means the rule.
--
-- __A herald written in the @GIVEN@ is an input gloss, never the rule's
-- sentence__ ('NlgOnHoistedInput', 'NlgOnGivenName'). A head with no arguments
-- has the @GIVEN@ names hoisted into it, so without this filter
-- @GIVEN amount IS A NUMBER \@nlg the sum of money@ over
-- @DECIDE \`p seven\` IF …@ came back as the rule's sentence, and every
-- consumer printed it that way: @l4 render@ wrote "P seven holds if the sum of
-- money.", and @l4 nlg@ (through 'nlgFnInfo') wrote "the sum of money with 200"
-- at a positional call (smucclaw\/l4-ide#977). The gloss still reaches the
-- output where it belongs, as the input's label in a @WITH@ call.
--
-- Returning 'Nothing' rather than searching on is exact: a hoisted argument
-- only exists when the head has no argument of its own, and the positions after
-- it are further hoisted arguments and @GIVEN@ names.
decideNlg :: Maybe Anno -> Decide Resolved -> Maybe Nlg
decideNlg mouter d = case decideNlgSite mouter d of
  Just (site, nlg) | isRuleSite site -> Just nlg
  _                                  -> Nothing
 where
  isRuleSite = \case
    NlgOnDeclaration    -> True
    NlgOnHeadName       -> True
    NlgOnHeadInput _    -> True
    NlgOnHoistedInput _ -> False
    NlgOnGivenName _    -> False

-- | Move a herald written on a rule head's INPUT onto the rule, so a call site
-- linearizes the author's sentence instead of the rule's bare name.
--
-- __The defect this repairs, and the narrow shape of it__ (smucclaw\/l4-ide#972,
-- measured 2026-09-21). A head may name its inputs a second time —
-- @\`is large\` amount MEANS …@ — and the appform argument is then that input's
-- BINDING occurrence, because 'L4.TypeCheck.ensureNameConsistency' does @def@ on
-- it and @mkref@ on the @GIVEN@ one. A herald written after it therefore sits
-- with the INPUT. 'decideNlgSite' searches the appform arguments on purpose, so
-- @l4 render@ reads such a herald as the rule's sentence; this linearizer's
-- 'Linearize' instance for 'Resolved' sees only the 'Name' a call site resolves
-- to, so at a POSITIONAL call site it printed the rule's bare name. Same bytes,
-- two answers. Measured over the nine modules of canon's
-- @il\/ofek-hadash-2008\/encodings\/legalese@: 65 heralds written, 65 read by
-- @l4 render@, 0 by @l4 nlg@.
--
-- __A rewrite rather than a change to 'Linearize', for the reason
-- 'selectLanguage' gives.__ Every consumer of an annotation reads 'annNlg' and
-- nothing else, and 'Linearize' is handed one node at a time with no way back up
-- to the enclosing @DECIDE@. Putting the sentence where the readers already look
-- makes them all agree without any of them being touched.
--
-- __It MOVES rather than copies, and that is the judgement in here.__ Leaving the
-- herald on the input as well prints the sentence twice in one line at a
-- named-argument call site — once as the call's heading and again as the input's
-- gloss. After the move, a head that repeats its input renders exactly as the
-- same rule with the herald written above its head, which is the placement the
-- reference page recommends; the two become indistinguishable, which is what
-- "the projections agree" has to mean.
--
-- __Three cases it deliberately leaves alone.__
--
--   * A rule whose head name carries its own herald: 'decideNlgSite' finds that
--     one first, so nothing is promoted and the rule keeps the sentence its
--     author wrote for it.
--   * A herald written in the @GIVEN@ ('NlgOnHoistedInput', or 'NlgOnGivenName'
--     for a type variable). That is a genuine input gloss, and @l4 nlg@ already
--     gets it right while @l4 render@ does not — measured,
--     @GIVEN amount IS A NUMBER \@nlg the sum of money@ on a head with no input
--     renders as "P seven holds if the sum of money." Agreement is not worth
--     propagating a wrong answer into a second projection, so the disagreement is
--     fixed from whichever side is right about each case. The @GIVEN@ side is a
--     separate defect and needs its own issue.
--
--     This exclusion is load-bearing and it is not the one you would write first.
--     A head with no arguments does not reach here with an empty @appArgs@ list:
--     the type checker hoists the @GIVEN@\'s term names into it, so the herald IS
--     found on an appform argument and a naive @NlgOnHeadInput@ test promotes it.
--     Measured — that is exactly what the first cut of this function did to the
--     probe above.
--   * A collision — two heralds in one language on one input — attaches neither,
--     so there is nothing to find and nothing to move.
promoteHeadInputNlg :: Module Resolved -> Module Resolved
promoteHeadInputNlg = promoteHeadInputNlgWith []

-- | 'promoteHeadInputNlg' for a module that imports others: the promotion is
-- decided by the rules of the given dependencies as well as by the module's own,
-- and applied to this module's tree only.
--
-- __Why a module needs its dependencies' rules.__ A call to an imported rule
-- carries a copy of the imported name, and of each of its inputs (a @WITH@
-- call's labels are the inputs), taken when the reference was resolved —
-- before any promotion. 'promoteHeadInputNlg' on the importing module sees
-- none of the imported rules, so it left the herald on the copy of the input
-- the author had written it after. A @WITH@ call then printed that sentence a
-- second time as the label of the input (@the gap between `a` and `b` where `a`
-- is 840 and the gap between `a` and `b` is 160@), which the same rule called
-- from its own module does not.
--
-- The dependencies themselves are not rewritten here: 'nlgFnInfo' reads each
-- one through its own 'promoteHeadInputNlg'.
promoteHeadInputNlgWith :: [Module Resolved] -> Module Resolved -> Module Resolved
promoteHeadInputNlgWith deps m = applyHeadInputHeralds (headInputHeralds (m : deps)) m

-- | What the rules of some modules say is to be moved: the sentence each rule
-- is to carry, by the rule, and the inputs that are to stop carrying one.
type HeadInputHeralds = (Map Unique (Nlg, [Nlg]), Set Unique)

-- | Read the rules of these modules. This walks the whole of each, so a caller
-- with several modules to rewrite reads them once ('prepareModules').
headInputHeralds :: [Module Resolved] -> HeadInputHeralds
headInputHeralds = foldMap (foldTopLevelDecides collect)
 where
  collect :: Decide Resolved -> HeadInputHeralds
  collect d@(MkDecide _ _ (MkAppForm _ headName _ _) _) =
    case decideNlgSite Nothing d of
      Just (NlgOnHeadInput input, nlg) ->
        ( Map.singleton (getUnique headName)
            (unslot nlg, fmap unslot (getOriginal input ^. annoOf % annNlgAlts))
        , Set.singleton (getUnique input)
        )
      _ -> mempty

-- | Rewrite one module's tree by what 'headInputHeralds' found.
applyHeadInputHeralds :: HeadInputHeralds -> Module Resolved -> Module Resolved
applyHeadInputHeralds (promote, suppress) m
  | Map.null promote = m
  | otherwise        = over (gplate @Resolved) fixup m
 where
  fixup :: Resolved -> Resolved
  fixup r
    | Just (nlg, alts) <- Map.lookup (getUnique r) promote =
        overBothNames (annoOf %~ setNlgs nlg alts) r
    | Set.member (getUnique r) suppress =
        overBothNames (annoOf %~ (annNlg .~ Nothing) . (annNlgAlts .~ [])) r
    | otherwise = r

-- | Apply a function to both 'Name's a 'Resolved' carries.
--
-- 'traverseResolved' deliberately reaches only the ACTUAL name, and that is not
-- enough here: 'Linearize' for 'Resolved' consults the ORIGINAL at a referring
-- occurrence, and the original is a copy taken when the reference was resolved,
-- so writing to one and not the other leaves the two disagreeing about the same
-- name.
overBothNames :: (Name -> Name) -> Resolved -> Resolved
overBothNames f = \ case
  Def u n        -> Def u (f n)
  Ref r u o      -> Ref (f r) u (f o)
  OutOfScope u n -> OutOfScope u (f n)

-- | A name with no herald and none of its other-language renderings, so it
-- linearizes as its own words.
plainName :: Resolved -> Resolved
plainName = overBothNames (annoOf %~ (annNlg .~ Nothing) . (annNlgAlts .~ []))

-- | Clear the annotations on a sentence's own @%slot%@ references.
--
-- A slot names an input, and the sentence being moved is the one that input was
-- carrying, so without this the slot would expand to the whole sentence again.
unslot :: Nlg -> Nlg
unslot = \ case
  MkResolvedNlg a t fs -> MkResolvedNlg a t (fmap (fmap (overBothNames clear)) fs)
  other                -> other
 where
  clear = annoOf %~ (annNlg .~ Nothing) . (annNlgAlts .~ [])

-- | The payload of @l4 nlg@ and of @jl4-test@\'s @\<stem\>.nlg.golden@.
--
-- __Shared rather than duplicated, deliberately.__ Both used to spell this
-- expression out, with a comment in @L4.Cli.Nlg@ saying that changing one
-- without the other breaks the command and the golden at once. Two rewrites now
-- have to be applied in the right order as well, which is more than a comment
-- should be asked to hold.
--
-- Order matters: 'promoteHeadInputNlg' moves a herald and its other-language
-- renderings together, and 'selectLanguage' then picks from where they now are.
--
-- Then the splice (a rule that is led by its own words aside, 'nlgLeadIns'): a
-- heralded call in a directive reads as its sentence with
-- the arguments in the @%slots%@ ('substituteNlgDirective'). The table is built
-- over the dependencies too — prepared the same way, since a rule a directive
-- calls can live in an imported module and its sentence is read from there.
linearizeDirectives :: Maybe LangTag -> Module Resolved -> [Module Resolved] -> [Text]
linearizeDirectives mlang mod'' deps'' = fst (linearizeDirectivesIn mlang mod'' deps'')

-- | 'linearizeDirectives', plus the English frame words the language's
-- phrasebook had no entry for ('localize'). The set is empty for 'Nothing',
-- for @en@, and for a language with no phrasebook at all.
--
-- The misses are counted on the directive BEFORE the splice. A spliced call
-- is 'Inert' text by the time the line is rendered, so its arguments' frame
-- words cannot be seen there. The unspliced directive has the same frame
-- words, plus the "with", "and" and "where" of the calls themselves, and those
-- are all in every phrasebook, so the two sets of misses are equal.
linearizeDirectivesIn :: Maybe LangTag -> Module Resolved -> [Module Resolved] -> ([Text], Set.Set Text)
linearizeDirectivesIn = linearizeDirectivesWith noModalWords

-- | 'linearizeDirectivesIn' with the words the module being read chose for its
-- modals (@\@modals@; 'L4.Parser.declaredModalWords' of ITS tokens). The caller
-- gives the words of the root module only: a line in an imported one is not
-- passed, so it cannot change what the root prints.
linearizeDirectivesWith :: ModalWords -> Maybe LangTag -> Module Resolved -> [Module Resolved] -> ([Text], Set.Set Text)
linearizeDirectivesWith ws mlang mod'' deps'' =
  ( fmap (fst . simpleLinearizerWith ws mlang . substituteNlgDirectiveIn mlang heralds . spliceLeadIns ws mlang heralds leadIns) directives
  , foldMap (snd . simpleLinearizerWith ws mlang) directives
  )
 where
  (mod', deps') = prepareModules mlang mod'' deps''
  heralds       = nlgFnInfo (mod' : deps') <> constantWordings (mod' : deps')
  leadIns       = leadInRules (mod' : deps')
  directives    = toListOf (gplate @(Directive Resolved)) mod'

-- | Whether the text of a rule's @\@nlg@ is a lead-in and not a sentence: it ends
-- in a comma or a colon, spaces after it not counting (smucclaw/l4-ide#1144).
-- "When the loan ends," leads the clauses that follow it; it does not take a
-- connector such as "provides that". A text that ends any other way is a
-- sentence, as it was.
isLeadIn :: Text -> Bool
isLeadIn t = case Text.unsnoc (Text.dropWhileEnd (== ' ') (stripFrameMarks t)) of
  Just (_, c) -> c == ',' || c == ':'
  Nothing     -> False

-- | Whether a rule's body is one a lead-in can lead: an obligation, a @RAND@ or
-- @ROR@, or, in a rule that says it gives a @DEONTIC@, an @IF@, a @BRANCH@ or a
-- @CONSIDER@. A @WHERE@ or a @LET@ around it is not part of the question. This is
-- what decides, with 'isLeadIn', that a rule is led by its own words, in
-- @l4 render@ and in @l4 nlg@ alike.
leadsItsBody :: TypeSig Resolved -> Expr Resolved -> Bool
leadsItsBody (MkTypeSig _ _ mGiveth) = go . carameliseNode
 where
  go = \case
    Where _ e _  -> go e
    LetIn _ _ e  -> go e
    Regulative{} -> True
    RAnd{}       -> True
    ROr{}        -> True
    Ended{}      -> True
    IfThenElse{} -> deontic
    MultiWayIf{} -> deontic
    Consider{}   -> deontic
    _            -> False
  deontic = case mGiveth of
    Just (MkGivethSig _ (TyApp _ n _)) -> nameToText (getActual n) == "DEONTIC"
    _                                  -> False

-- | The rules with no inputs that are led by their own words ('isLeadIn',
-- 'leadsItsBody'), with those words and the clauses they lead. Keyed by each
-- spelling of the head, as 'NlgFnInfo' is.
leadInRules :: [Module Resolved] -> Map.Map Unique (Nlg, Expr Resolved)
leadInRules mods = Map.fromList
  [ (getUnique name, (nlg, body))
  | m <- mods
  , d@(MkDecide _ tysig appForm@(MkAppForm _ _ [] _) body) <- foldTopLevelDecides (: []) m
  , Just nlg <- [ decideNlg Nothing d ]
  , isLeadIn (renderNlgWith Map.empty nlg)
  , leadsItsBody tysig body
  , name <- appFormHeads appForm
  ]

-- | A call to such a rule that is the whole of an expression a directive carries
-- reads as its lead-in followed by the clauses it leads, and not as the lead-in
-- alone (smucclaw/l4-ide#1144). The clauses read as the linearizer reads any
-- contract. A call that is a part of a larger expression is not expanded, since
-- the lead-in would then lead the clauses around the call as well, and reads as
-- the rule's name ('splicingCall'), as does a call inside the lead-in's own
-- clauses. A rule with inputs is not expanded: a call to one reads as the rule's
-- name with its inputs, wherever it is.
spliceLeadIns :: ModalWords -> Maybe LangTag -> NlgFnInfo -> Map.Map Unique (Nlg, Expr Resolved) -> Directive Resolved -> Directive Resolved
spliceLeadIns ws mlang info leadIns
  | Map.null leadIns = id
  | otherwise        = over (gplate @(Expr Resolved)) step
 where
  step = \case
    App ann n []
      | Just (nlg, body) <- Map.lookup (getUnique n) leadIns ->
          -- Its words are a sentence like any other, so a slot that names a
          -- constant reads its wording.
          let lead    = renderNlgWithIn mlang (constantSlotsInside info (Set.singleton (getUnique n)) nlg) nlg
              clauses = fst (simpleLinearizerWith ws mlang (substituteNlgCallsIn mlang (apart mlang info [body]) body))
          in Inert ann (lead <> " " <> clauses) InertCtxNone
    e -> e

-- | A module and its dependencies, ready to have their heralds read: a herald
-- written after a rule's last input moved onto the rule ('promoteHeadInputNlg'),
-- then a language chosen ('selectLanguage'), in that order (see
-- 'linearizeDirectives').
--
-- Each module also learns which of the others' inputs were carrying a herald, so
-- a call to one of those rules is labelled as a call to a rule of its own would
-- be ('promoteHeadInputNlgWith'). That holds for a dependency's own calls too: a
-- rule in the middle of a chain of imports is shown, in the document of the
-- module at the top, with the calls it makes to the module below it.
--
-- Shared by @l4 nlg@ and @l4 render@, which read a call's herald alike. A reader
-- that skips it still finds the rule's herald, because 'nlgFnInfo' looks
-- wherever it landed, but it also prints the herald a second time as the label
-- of the last input at a @WITH@ call.
prepareModules :: Maybe LangTag -> Module Resolved -> [Module Resolved] -> (Module Resolved, [Module Resolved])
prepareModules mlang m deps =
  ( prepare (headInputHeralds [m] <> imported) m
  , map (prepare imported) deps
  )
 where
  -- Read once for all of them. Each module used to read every other for itself,
  -- so the cost was the number of modules times the size of them all: 4,000
  -- assertions spread over 40 imports made @l4 render@ take four times as long
  -- as @l4 check@.
  --
  -- A dependency's rules are among the dependencies, so it needs nothing of its
  -- own added, and the module at the top has no rule a dependency can name.
  -- That holds because each rule's key, a 'Unique', carries the URI of its
  -- module, so no other module can carry the same key.
  imported = headInputHeralds deps
  prepare heralds = selectLanguage mlang . applyHeadInputHeralds heralds

-- | Does any rendering in this module name this language?
--
-- __The question 'selectLanguage' cannot be asked afterwards.__ Selection
-- promotes a rendering where there is one and leaves the node alone where there
-- is not, so a request for a language the module carries nothing for produces
-- exactly the module a request for nothing would: the two are indistinguishable
-- from the result. A caller that has to LABEL the document with the language —
-- @\<html lang="…"\>@, an Akoma Ntoso FRBR URI — needs to tell them apart, or it
-- labels an all-English document Hebrew and lays it out right to left.
--
-- Untagged renderings in a module that declares @\@lang he@ count as Hebrew
-- here: the parser stamps the module's language onto them
-- ('L4.Syntax.withDefaultLang', applied at 'L4.Parser' before anything
-- downstream sees an annotation), so no separate declaration check is needed for
-- a module that has any @\@nlg@ at all. A module that declares a language and
-- carries no annotations is the one case this returns 'False' on — the
-- declaration is the caller's to consult, and 'L4.Cli.Render' does.
--
-- Same traversal as 'selectLanguage', for the same reason: an @\@nlg@ only ever
-- lands on a 'Name'. A rendering counts when 'selectLanguage' would pick it
-- ('langMatchRank'), so a module whose Hebrew is tagged @he-IL@ carries @he@.
carriesLanguage :: LangTag -> Module Resolved -> Bool
carriesLanguage want m = any (any answers . renderingsOf) (toListOf (gplate @Name) m)
 where
  answers n = isJust (langMatchRank want =<< nlgLangTag n)

-- | The language a rendered document is labelled with, given the module's
-- declared language, the language asked for, and the modules the document is
-- built from; and the request, when it could not be honoured.
--
-- __A label the document cannot support is not taken.__ A partial
-- translation is fine and is the point of asking — a rule with no rendering
-- in the asked-for language keeps its default one, so a mostly-Hebrew
-- document is honestly @lang="he"@. But when NOTHING in the modules renders
-- in that language, every sentence in the body is the fallback, and @lang@
-- would be a claim with no support: asked for @he@, an all-English encoding
-- would get @dir="rtl"@, which lays English out right to left and moves its
-- full stops to the wrong end of the line. So the document keeps the language
-- the module declares, and the caller says so.
--
-- The declared language answers a request by itself: a module that declares
-- @\@lang he@ and carries no @\@nlg@ at all renders no Hebrew prose, and
-- asking it for Hebrew is still not a mislabelling.
documentLanguage :: LangTag -> Maybe LangTag -> [Module Resolved] -> (LangTag, Maybe LangTag)
documentLanguage declared requested modules = case requested of
  Nothing -> (declared, Nothing)
  Just want
    | isJust (langMatchRank want declared) || any (carriesLanguage want) modules -> (want, Nothing)
    | otherwise -> (declared, Just want)

-- | The languages a module's own wordings are in, each once: the module's
-- language first, if any wording is in it, then the others in order of first
-- appearance. Empty for a module with no wordings.
--
-- What a caller offers as the languages it can render this module in. Read
-- after parsing, so an untagged wording counts as the module's language.
moduleLanguages :: LangTag -> Module Resolved -> [LangTag]
moduleLanguages moduleLang m = sortOn (/= moduleLang) (nubOrd tags)
 where
  tags = mapMaybe nlgLangTag (concatMap renderingsOf (toListOf (gplate @Name) m))

-- | Every rendering a name carries, the default first.
renderingsOf :: Name -> [Nlg]
renderingsOf n = let a = getAnno n in toList (view annNlg a) <> view annNlgAlts a

-- | Translate an 'a' to something that can be linearized.
class Linearize a where
  linearize :: a -> LinTree

instance Linearize (Expr Resolved) where
  linearize expr = case carameliseNode expr of
    -- A ladder that owes nothing whichever way it goes is the keyword alone: a
    -- condition read out would suggest that something is owed when it fails.
    e | isLadder e, owesNothingExpr e -> var "FULFILLED"
    And _ e1 e2 -> hcat
      [ groupedUnder isOrNode e1
      , frame "and"
      , groupedUnder isOrNode e2
      ]
    Or _ e1 e2 -> hcat
      [ groupedUnder isAndNode e1
      , frame "or"
      , groupedUnder isAndNode e2
      ]
    RAnd _ e1 e2 -> hcat
      [ groupedUnder isOrNode e1
      , frame "and"
      , groupedUnder isOrNode e2
      ]
    ROr _ e1 e2 -> hcat
      [ groupedUnder isAndNode e1
      , frame "or"
      , groupedUnder isAndNode e2
      ]
    Implies _ e1 e2 -> hcat
      [ lin e1
      , frame "implies"
      , lin e2
      ]
    Equals _ e1 e2 -> hcat
      [ groupedUnder (\ n -> isUpdateNode n || isMixfixCall n) e1
      , frame "is"
      , frame "equal"
      , frame "to"
      , bracketMixfix e2
      ]
    Not _ e -> hcat
      [ frame "not"
      , groupedUnder (\n -> isAndNode n || isOrNode n || isMixfixCall n) e
      ]
    Plus _ e1 e2 -> hcat
      [ frame "the"
      , frame "sum"
      , frame "of"
      , leftOperand e1
      , frame "and"
      , rightOperand e2
      ]
    Minus _ e1 e2 -> hcat
      [ leftOperand e1
      , frame "minus"
      , rightOperand e2
      ]
    Times _ e1 e2 -> hcat
      [ frame "the"
      , frame "product"
      , frame "of"
      , leftOperand e1
      , frame "and"
      , rightOperand e2
      ]
    DividedBy _ e1 e2 -> hcat
      [ frame "the"
      , frame "result"
      , frame "of"
      , frame "dividing"
      , leftOperand e1
      , frame "by"
      , rightOperand e2
      ]
    Modulo _ e1 e2 -> hcat
      [ frame "the"
      , frame "result"
      , frame "of"
      , leftOperand e1
      , frame "modulo"
      , rightOperand e2
      ]
    Cons _ e1 e2 -> hcat
      [ bracketMixfix e1
      , frame "followed"
      , frame "by"
      , bracketMixfix e2
      ]
    Leq _ e1 e2 -> hcat
      [ bracketMixfix e1
      , frame "is"
      , frame "at"
      , frame "most"
      , bracketMixfix e2
      ]
    Geq _ e1 e2 -> hcat
      [ bracketMixfix e1
      , frame "is"
      , frame "at"
      , frame "least"
      , bracketMixfix e2
      ]
    Lt _ e1 e2 -> hcat
      [ bracketMixfix e1
      , frame "is"
      , frame "less"
      , frame "than"
      , bracketMixfix e2
      ]
    Gt _ e1 e2 -> hcat
      [ bracketMixfix e1
      , frame "is"
      , frame "greater"
      , frame "than"
      , bracketMixfix e2
      ]
    Proj _ e1 e2 -> hcat
      -- "alice but with age is 31's name" would be the name of 31.
      [ groupedUnder (\ n -> isUpdateNode n || isMixfixCall n) e1
      , possessive "s"
      , linearize e2
      ]
    Var _ v -> linearize v
    Lam _ sig e -> hcat
      [ lin sig
      , frame "then"
      , lin e
      ]
    App _ n es
      | Just (d, m, y) <- daydateLiteral n es -> hcat [ text d, frame m, text y ]
    App _ n es
      | Just toks <- mixfixTokens n es, not (nameHasNlg n) -> hcat (fillPattern toks es)
    App _ n es -> hcat $
      [ linearize n
      ]
      <> ifNonEmpty es
            [ frame "with"
            , enumerate (punctuate ",") (spaced $ frame "and") (fmap callArgument es)
            ]
    -- @T WITHAL@ checks to a named application with nothing written: it is
    -- the record @T@, and there is no "where" for it to say.
    AppNamed _ n [] _order -> linearize n
    AppNamed _ n es _order -> hcat
      [ linearize n
      , frame "where"
      , enumerate (punctuate ",") (spaced $ frame "and") (fmap lin es)
      ]
    -- Worded as the author wrote it, "alice but with age is 31", and not as
    -- the record it expands to: @l4 nlg@ is given the module as written
    -- (RECORD-UPDATE-SPEC R3.1, cost 3).
    Update _ base es _ -> hcat
      -- A base such as a call has no closing word, and "but with" would seem
      -- to belong to its last argument.
      [ groupedUnder opensAtEnd base
      , text "but"
      , text "with"
      , enumerate (punctuate ",") (spaced $ text "and") (fmap lin es)
      ]
    -- The checker resolves every phrase into calls; this reads one as written.
    Phrase _ es -> hcat (fmap lin es)
    -- A result of FULFILLED that ends the sentence has no word of its own, as in
    -- @l4 render@ (smucclaw/l4-ide#1165): nothing further is owed, so nothing
    -- is said, nor of the arms just before it that owe nothing ('trimLadder'). It
    -- is read as before where a result is needed: after @then@ in an arm that
    -- stays, and as an operand of a contract.
    IfThenElse _ cond then' else' -> hcat $
      [ frame "if"
      , lin cond
      , frame "then"
      , lin then'
      ]
      <> maybe [ frame "else", lin else' ] (const []) (trimExprLadder id [then'] else')
    MultiWayIf _ conds o ->
      let (said, lastWords) = case trimExprLadder (\(MkGuardedExpr _ _ f) -> f) conds o of
            Just kept -> (kept, [])
            Nothing   -> (conds, ["otherwise", lin o])
      in hcat $ foldMap (\(MkGuardedExpr _ c f) -> ["if", lin c, "then", lin f]) said <> lastWords
    Regulative _ (MkDeonton _ subj (MkAction _ modal rule mprovided) mopens mdeadline muntil mjoin mfollowup mlest) -> hcat $
      linSubject subj
      <> [ modalWord modal
         , lin rule
         ]
      <> maybe [] (\ provided -> [ frame "provided that", lin provided ]) mprovided
      <> maybe [] linOpening mopens
      <> maybe [] (linClosing (isJust mopens)) mdeadline
      <> maybe [] linEnding muntil
      <> maybe [] linJoin mjoin
      <> maybe [] (\ followup -> ifNotFulfilled followup [ frame "hence",  lin followup ]) mfollowup
      <> maybe [] (\ lest -> lestWords modal lest [ frame "lest",  lin lest ]) mlest
      where
        linJoin j = case j of
          -- follows 'L4.Print' (uponEachWords); R-Q1 RULED 2026-09-07
          JoinOnce _ th mdue ->
            [ frame "once" ]
            <> (case th of AllHave _ -> [ frame "all", frame "have" ])
            <> linJoinDue mdue
          JoinUpon _ _ mdue -> [ frame "upon", frame "each" ] <> linJoinDue mdue
        linJoinDue = maybe [] linDeadline
        linSubject = \ case
          Party _ party -> [ frame "party", lin party ]
          Every _ mCast v mRoll mFilter ->
            [ frame "every" ]
            -- Resolved can't use 'lin', as it doesn't have an 'Anno'
            <> maybe [] (\ c -> [ linearize c ]) mCast
            <> [ linearize v ]
            <> maybe [] (\ r -> [ frame "in", lin r ]) mRoll
            <> maybe [] (\ f -> case f of
                           Who _ e   -> [ frame "who", lin e ]
                           Whose _ e -> [ frame "whose", lin e ]) mFilter
    Ended _ ends part next -> hcat $
      concatMap linEnding ends
        <> [ punctuate ":", lin part ]
        <> maybe [] (\ e -> [ frame "hence", lin e ]) next
    Consider _ e br -> hcat
      [ frame "consider"
      , frame "the"
      , frame "case"
      , frame "distinctions"
      , frame "of"
      , lin e
      , punctuate ":"
      , enumerate (punctuate ".") (punctuate ".") (fmap lin (withoutFulfilledOtherwise br))
      ]
    Lit _ l -> lin l
    -- Glued, not punctuated: 'punctuate' carries a trailing space and 'hcat'
    -- adds another, which printed @50 %  and …@.
    Percent _ l -> lin l <> frame "%"
    List _ es -> hcat
      [ frame "list"
      , frame "of"
      , enumerate (punctuate ",") (spaced $ frame "and") (fmap bracketMixfix es)
      ]
    Where _ e lcl -> hcat
      [ lin e
      , frame "where"
      , enumerate (punctuate ",") (spaced $ frame "and") (fmap lin lcl)
      ]
    LetIn _ lcl e -> hcat
      [ frame "let"
      , enumerate (punctuate ",") (spaced $ frame "and") (fmap lin lcl)
      , frame "in"
      , lin e
      ]
    Event _ ev -> lin ev
    Fetch _ e -> hcat [ frame "fetch", lin e ]
    Env _ e -> hcat [ frame "environment variable", lin e ]
    Post _ e1 e2 e3 -> hcat [ frame "post", lin e1, lin e2, lin e3 ]
    Record _ mParty cell val isOfficial mHence -> hcat ([ frame (if isOfficial then "commit" else "record") ] <> maybe [] (\p -> [ lin p, frame "'s" ]) mParty <> [ lin cell, frame "is", lin val ] <> maybe [] (\k -> [ frame "hence", lin k ]) mHence)
    ReadCell _ mParty isOfficial mode cell -> hcat ([ frame "recall" ] <> (case mode of RecallAll -> [ frame "all" ]; RecallLast -> []) <> (if isOfficial then [ frame "official's" ] else []) <> maybe [] (\p -> [ lin p, frame "'s" ]) mParty <> [ lin cell ])
    ReadNorm _ w _ mParty _ _ _ _ asOf -> hcat ([ frame (Text.toLower (readWordText w)), frame "norm" ] <> maybe [] (\ p -> [ frame "of", lin p ]) mParty <> maybe [] (\ e -> [ frame "as", frame "of", lin e ]) asOf)
    Concat _ exprs -> hcat [ frame "concatenate", enumerate (punctuate ",") (spaced $ frame "and") (fmap bracketMixfix exprs) ]
    AsString _ e -> hcat [ bracketMixfix e, frame "as", frame "string" ]
    Breach _ mParty mReason -> hcat $
      [ frame "breach" ]
      <> maybe [] (\p -> [ frame "by", lin p ]) mParty
      <> maybe [] (\r -> [ frame "because", lin r ]) mReason
    -- A refusal reads as what it is: the model declining to answer, with the
    -- author's reason.
    Refuse _ msg -> hcat [ "the model refuses to answer:", lin msg ]
    Inert _ txt _ctx -> text txt
    Lifecycle _ p -> case p of
      LifecycleJoin     -> "the join"
      LifecycleDeadline -> "the deadline"
      LifecycleArming   -> "the arming"
      LifecycleInstant  -> "the time of the action"

-- | An operand, in brackets if it is the kind of compound that flat text would
-- regroup: @a AND (b OR c)@ reads "a and (b or c)", and not "a and b or c", which
-- states a different rule, and @10 MINUS (5 MINUS 2)@ reads "10 minus (5 minus 2)",
-- and not the words of @(10 MINUS 5) MINUS 2@. A sentence the author wrote for the
-- operand carries its own meaning and is left as it is.
groupedUnder :: (Expr Resolved -> Bool) -> Expr Resolved -> LinTree
groupedUnder needsBrackets e
  | isNothing (e ^. annoOf % annNlg), needsBrackets (carameliseNode e) =
      text "(" <> lin e <> text ")"
  | otherwise = lin e

isAndNode, isOrNode, isArithNode, isUpdateNode :: Expr Resolved -> Bool
isUpdateNode = \ case Update{} -> True; _ -> False
isAndNode = \ case And{} -> True; RAnd{} -> True; _ -> False
isOrNode  = \ case Or{} -> True; ROr{} -> True; _ -> False
isArithNode = \ case
  Plus{} -> True; Minus{} -> True; Times{} -> True; DividedBy{} -> True; Modulo{} -> True
  _ -> False

-- | The left operand of an arithmetic phrase. Arithmetic is bracketed on either
-- side ('groupedUnder' 'isArithNode'); on the LEFT, an operand whose words have
-- no end is bracketed too, because the rest of the phrase follows it and would
-- read as part of it: a call's arguments ("(`f2` with 2 and 5) minus 3", not
-- the words of @`f2` 2 (5 MINUS 3)@), an IF's ELSE, a CONSIDER. A rule's own
-- sentence is bracketed where it is spliced in ('substituteNlgCallsIn'), since
-- by then it is 'Inert' text. Read from the shape of the expression only.
leftOperand :: Expr Resolved -> LinTree
leftOperand = groupedUnder (\ n -> isArithNode n || opensAtEnd n)

-- | An expression whose phrase has no closing word: a call with arguments (not
-- a date written as literals, which reads as the date), an IF, a CONSIDER, and
-- two of unstable's constructs, a ledger write ("record balance is 100", which
-- ends with its value) and a refusal ("the model refuses to answer: …", which
-- ends with the author's message).
opensAtEnd :: Expr Resolved -> Bool
opensAtEnd = \ case
  App _ n es@(_ : _) -> isNothing (daydateLiteral n es)
  AppNamed{}   -> True
  Update{}     -> True
  IfThenElse{} -> True
  MultiWayIf{} -> True
  Consider{}   -> True
  e            -> endsInClause e

-- | unstable's ledger write and refusal: "record balance is 100" ends with its
-- value, and "the model refuses to answer: not yet" with the author's message,
-- so what follows either reads as part of it. Told by the node, not its words.
-- A ledger read ("recall balance") ends with the cell's name, and is closed.
endsInClause :: Expr Resolved -> Bool
endsInClause = \ case
  Record{} -> True
  Refuse{} -> True
  _        -> False

-- | A mixfix call beside words the linearizer supplies, in brackets: it can open
-- and end with an input, so "TRUE is equal to 5 exceeds 3" does not show which
-- words are the call's. Beside AND, OR and IMPLIES it has none, since those join
-- whole statements.
bracketMixfix :: Expr Resolved -> LinTree
bracketMixfix = groupedUnder isMixfixCall

-- | The right operand of an arithmetic phrase. A mixfix call can open with an
-- input, so nothing says where it starts: "10 minus (5 less 2)".
rightOperand :: Expr Resolved -> LinTree
rightOperand = groupedUnder (\ n -> isArithNode n || isMixfixCall n)

-- | An argument of a call. An infix "minus" in the last argument runs on as if
-- it applied to the call, so @`f2` 2 (5 MINUS 3)@ reads "`f2` with 2 and (5
-- minus 3)", and a mixfix call does the same. A phrase that opens with "the"
-- says where it starts. A BUT WITH ends in a list, which the next argument would
-- seem to continue.
callArgument :: Expr Resolved -> LinTree
callArgument = groupedUnder (\ n -> case n of Minus{} -> True; Update{} -> True; _ -> isMixfixCall n)

-- | A call whose name is a mixfix pattern with a hole for each argument: the
-- words of the pattern, with @_@ for a hole. The checker gives such a call the
-- pattern as its name.
mixfixTokens :: Resolved -> [Expr Resolved] -> Maybe [Text]
mixfixTokens n args
  | holes >= 1, holes == length args = Just toks
  | otherwise                        = Nothing
 where
  toks  = Text.words (nameToText (getActual n))
  holes = length (filter (== "_") toks)

-- | A mixfix call, as its author wrote it: the pattern's words, with the
-- arguments in its holes. The words are the author's, like those of a sentence,
-- so they carry no backticks. An argument of more than one part is bracketed,
-- since the words around it would read as part of it: "(3 less 4) percent" is
-- not "3 less (4 percent)".
fillPattern :: [Text] -> [Expr Resolved] -> [LinTree]
fillPattern (t : ts) (e : es) | t == "_" = groupedUnder (not . standsAlone) e : fillPattern ts es
fillPattern (t : ts) es = user t : fillPattern ts es
fillPattern []       _  = []

-- | A call that reads as its pattern ('fillPattern').
isMixfixCall :: Expr Resolved -> Bool
isMixfixCall = \ case
  App _ n es -> isJust (mixfixTokens n es) && not (nameHasNlg n)
  _ -> False

-- | An expression that reads as one thing wherever it stands: a name, a value, a
-- date, a field of such a thing. Text already spliced in is bracketed where that
-- is done ('substituteNlgCallsIn').
standsAlone :: Expr Resolved -> Bool
standsAlone = \ case
  Var{}      -> True
  Lit{}      -> True
  Percent{}  -> True
  Inert{}    -> True
  App _ n es -> null es || isJust (daydateLiteral n es)
  Proj _ e _ -> let owner = carameliseNode e in standsAlone owner || isMixfixCall owner
  _          -> False

-- | Whether a name reads as a sentence, its own or that of its definition.
nameHasNlg :: Resolved -> Bool
nameHasNlg n = any (\ name -> isJust (name ^. annoOf % annNlg)) [getActual n, getOriginal n]

instance Linearize (Event Resolved) where
  linearize (MkEvent _ p a t _) = hcat
    [ "party", lin p, "did", lin a, "at", lin t]

instance Linearize (Directive Resolved) where
  linearize = \ case
    LazyEval _ e -> linearize e
    LazyEvalTrace _ e -> linearize e
    Check _ e -> linearize e
    Contract _ e t es -> hcat $
      [ "executing contract", lin e, "at", lin t, "with the following events:" ]
      <> map lin es
    Assert _ e -> linearize e
    -- A BECAUSE is part of what is asserted: the refusal must give that reason.
    AssertRefused _ e mmsg -> hcat $
      [ "the following must refuse:", lin e ]
      <> maybe [] (\ m -> [ "because", text "“" <> lin m <> text "”" ]) mmsg


instance Linearize (NamedExpr Resolved) where
  linearize = \ case
    MkNamedExpr _ n e -> hcat $
      [ linearize n
      , frame "is"
      , lin e
      ]
      -- A value the checker added from a TYPICALLY default ('DefaultFill') was
      -- not written at this site, and the reader of the rendered text, who
      -- never sees the source, would otherwise take it for one that was. It is
      -- a rebuttable presumption declared elsewhere, so the text says so (W4,
      -- W5; review m2, 2026-10-03).
      <> [ frame byDefaultPhrase | isJust (exprDefaultFill e) ]

-- | The words that say a named argument's value was added by the checker
-- from a @TYPICALLY@ default. One string, so that the sentence above and the
-- field lists and table cells of "L4.Export.Document" say the same words. It is
-- also the key of the Hebrew entry in 'L4.Nlg.Phrasebook', which
-- 'L4.Export.Document' does not use.
byDefaultPhrase :: Text
byDefaultPhrase = "by default"

-- | daydate's date constructors, applied to three whole-number literals, read
-- as the date they name: @YMD 2025 7 16@ and @Date 16 7 2025@ both become
-- @16 July 2025@ rather than @`YMD` with 2025, 7 and 16@.
--
-- Deliberately narrow, and every miss falls through to the ordinary call:
--
--   * the name must be daydate's own, in either spelling (@`YMD` AKA `Year
--     month day`@, @`Date` AKA `Days to date`@ — the defining name at a call
--     site is the alias), and its definition must come from @daydate.l4@, so a
--     user's own @YMD@ is not touched;
--   * all three arguments must be whole-number literals, since a variable has
--     no date to print;
--   * the date must be VALID. @Date@ rolls an out-of-range component forward
--     and @YMD@ refuses it; printing either as a calendar date would state
--     something the rule does not, so neither is rendered.
--
-- The month name is a frame word ('LinFrame'), so a phrasebook translates it.
daydateLiteral :: Resolved -> [Expr Resolved] -> Maybe (Text, Text, Text)
daydateLiteral r args@[_, _, _] = do
  guard (fromDaydate r || builtinDate r)
  order <- lookup (unqualifiedRawNameToText (rawName (getActual r))) orders
  [a, b, c] <- traverse wholeLit args
  let (y, m, d) = order (a, b, c)
  -- The month and the day are Ints to Data.Time, and 'fromInteger' to an Int
  -- wraps modulo 2^64: the month 2^64 + 3 was March. A month outside 1 to 12 and a
  -- day outside 1 to 31 are no month and no day, whatever Int they would wrap to,
  -- so they are checked as the Integers they are, before they are converted (the
  -- same check as @DATE_FROM_DMY@'s in "L4.EvaluateLazy.Machine"). The year is an
  -- Integer to Data.Time, and does not wrap.
  guard (m >= 1 && m <= 12 && d >= 1 && d <= 31)
  day <- fromGregorianValid y (fromInteger m) (fromInteger d)
  -- The month is a frame word, so a phrasebook can name it; the day and
  -- the year are figures in every language we render.
  let fmt f = Text.pack (TimeFormat.formatTime TimeFormat.defaultTimeLocale f day)
  pure (fmt "%-d", fmt "%B", fmt "%Y")
 where
  ymd (y, m, d) = (y, m, d)
  dmy (d, m, y) = (y, m, d)
  orders =
    [ ("YMD", ymd), ("Year month day", ymd)
    , ("Date", dmy), ("Days to date", dmy), ("DATE_FROM_DMY", dmy) ]
  wholeLit = \ case
    Lit _ (NumericLit _ q) | denominator q == 1 -> Just (numerator q)
    _ -> Nothing
  fromDaydate x =
    "daydate.l4" `Text.isSuffixOf` (fromNormalizedUri (getUnique x).moduleUri).getUri
  builtinDate x = unqualifiedRawNameToText (rawName (getActual x)) == "DATE_FROM_DMY"
daydateLiteral _ _ = Nothing

instance Linearize (LocalDecl Resolved) where
  linearize = \ case
    LocalDecide _ _decide -> mempty
    LocalAssume _ _assume -> mempty

instance Linearize Lit where
  linearize = \ case
    NumericLit _ num -> text (prettyRatio num)
    StringLit _ t -> text t

instance Linearize (Branch Resolved) where
  linearize = \ case
    MkBranch _ (When _ pat) e -> hcat
      [ frame "when"
      , lin pat
      , frame "then"
      , lin e
      ]
    MkBranch _ (Otherwise _) e -> hcat
      [ frame "in"
      , frame "any"
      , frame "other"
      , frame "case"
      , lin e
      ]

instance Linearize (Pattern Resolved) where
  linearize = \ case
    PatVar _ v ->
      -- Resolved can't use 'lin', as it doesn't have an 'Anno'
      linearize v
    PatApp _ constructor pats -> hcat
      [ -- Resolved can't use 'lin', as it doesn't have an 'Anno'
        linearize constructor
      , frame "has"
      , enumerate (punctuate ",") (spaced $ frame "and") (fmap lin pats)
      ]
    PatCons _ start rest -> hcat
      [ lin start
      , frame "is"
      , frame "followed"
      , frame "by"
      , lin rest
      ]
    PatExpr _ expr -> hcat [ "is", "exactly", lin expr ]
    PatLit _ lit -> hcat [ lin lit ]

instance Linearize (GivenSig Resolved) where
  linearize = \ case
    MkGivenSig _ args -> hcat
      [ frame "given"
      , enumerate (punctuate ",") (spaced $ frame "and") (fmap lin args)
      ]

instance Linearize (OptionallyTypedName Resolved) where
  linearize = \ case
    MkOptionallyTypedName _ name _mty _mTypically -> hcat
      [ linearize name
      ]

instance Linearize Name where
  linearize = var . nameToText

instance Linearize Resolved where
  linearize = \ case
    Def _ name -> lin name
    Ref ref _ original
      | hasNlgAnnotation original && not (hasNlgAnnotation ref) ->
          -- If the binding has an NLG annotation, but the use-site does not
          -- have an NLG annotation, we use the NLG annotation of the binding.
        lin original
      | otherwise ->
        -- In all other cases, we just use the NLG annotation of the use-site.
        -- This behaves correctly when there is no NLG annotation at all.
        lin ref
    OutOfScope _ n -> lin n
   where
    hasNlgAnnotation name = isJust $ name ^. annoOf % annNlg

instance Linearize Nlg where
  linearize = \ case
    MkInvalidNlg _ -> frame "(internal error)"
    MkParsedNlg _ _ frags -> foldMap linParsedFragment frags
    MkResolvedNlg _ _ frags -> foldMap linResolvedFragment frags
   where
    linParsedFragment :: NlgFragment Name -> LinTree
    linParsedFragment = \ case
      MkNlgText _ t -> user (unescapeNlgText t)
      MkNlgRef  _ n -> linearize n

    linResolvedFragment :: NlgFragment Resolved -> LinTree
    linResolvedFragment = \ case
      MkNlgText _ t -> user (unescapeNlgText t)
      MkNlgRef  _ n
        | isOmittedSlot n -> mempty
        | otherwise       -> linearize n

-- | Decode the backslash escapes an NLG annotation may carry.
--
-- The lexer deliberately keeps @\\%@ and @\\]@ verbatim (see
-- 'L4.Lexer.inlineNlgAnno'), because that same text is what exactprint
-- re-emits — decoding earlier makes @l4 format@ strip the backslash and change
-- the annotation's meaning. So the decode happens on the render side instead.
--
-- __Every renderer must call this; two deliberately do not.__ An earlier
-- revision of this comment claimed the 'Linearize' instance below was "the
-- single point where annotation text becomes output". That was false, and it
-- shipped a half-wired feature: @l4 render@ (text, html, json and akn), the
-- LSP document webview and @l4 export blawx@ all rendered the backslash literally.
-- The current call sites are this instance, 'L4.Export.Document.renderNlgWith'
-- and 'L4.Blawx.Lower.nlgChunks'. The two abstainers, and why:
--
--   * 'L4.Print' keeps the text raw because it is the printer — exactprint and
--     @prettyLayout@ must re-emit the source bytes.
--   * 'L4.Relational.Lower.linearNlg' keeps it raw because its output is
--     re-scanned for @%name%@ slots by 'L4.Blawx.Lower.scanNlg'. Decoding
--     there would turn @10\\%and\\%20@ back into @10%and%20@ and manufacture
--     exactly the phantom slot the escape exists to prevent —
--     @slotNameShaped "and"@ is 'True'. The decode belongs to the literal
--     chunks that scan returns, which is where 'nlgChunks' applies it.
--
-- @\\%@, @\\]@, @\\[@ and @\\\\@ decode; that set is 'L4.Lexer.isNlgEscapable',
-- which this decoder CALLS rather than restates, and the lexer consumes exactly
-- it, so the two sides cannot disagree about whether an escape happened. Any
-- other @\\x@ is two ordinary characters throughout. @\\[@ joined the set on
-- 2026-09-19 and is the one member that protects nothing — see the ruling at
-- 'L4.Lexer.isNlgEscapable' for why a redundant escape is still worth accepting.
--
-- __Corrected 2026-09-19.__ This comment used to say the tree contained no
-- backslash in any @.l4@ file at all (measured 2026-09-17, 0 lines). That is no
-- longer true: @git grep '\\\\' -- '*.l4'@ finds 10 lines across 4 files. The
-- claim that matters survives re-measurement in a narrower form — exactly ONE
-- of those backslashes is inside an NLG annotation, the @10\\%and\\%20@ in
-- @doc\/reference\/syntax\/annotation-example.l4@, and it is a @\\%@ that
-- already decoded. The rest are @\\"@ and @\\t@ inside ordinary string
-- literals, which this decoder never sees. So no existing annotation changes
-- meaning. State the narrow claim: the broad one drifted within two days of
-- being written, because string literals kept being added.
unescapeNlgText :: Text -> Text
unescapeNlgText t
  | not (Text.any (== '\\') t) = t        -- the overwhelmingly common case
  | otherwise = Text.pack (go (Text.unpack t))
  where
    go = \ case
      '\\' : c : rest | isNlgEscapable c -> c : go rest
      c : rest -> c : go rest
      [] -> []

hcat :: [LinTree] -> LinTree
hcat = mconcat . intersperse space

space :: LinTree
space = text " "

ifNonEmpty :: Monoid m => [a] -> m -> m
ifNonEmpty [] _ = mempty
ifNonEmpty (_:_) f = f

-- | 'lin' is like 'linearize', but first checks whether the 'a' has any 'Nlg'
-- annotations associated with it. If it does, then the 'Nlg' annotations
-- replaces the linearization of 'a'.
--
-- 'Resolved' can't use 'lin', as it doesn't have an 'Anno'
lin :: (HasAnno a, AnnoExtra a ~ Extension, AnnoToken a ~ PosToken, Linearize a) => a -> LinTree
lin a
  | Just nlg <- a ^. annoOf % annNlg =
      linearize nlg
  | otherwise =
      linearize a

text :: Text -> LinTree
text t = MkLinTree
  [ MkLinToken
    { type' = LinText
    , payload = t
    }
  ]

-- | A frame word: one the linearizer supplies, as opposed to the author's
-- text. A string literal in an instance body is one of these too, through
-- 'IsString'. See 'LinFrame'.
frame :: Text -> LinTree
frame t = MkLinTree
  [ MkLinToken
    { type' = LinFrame
    , payload = t
    }
  ]

-- @within d@, then the anchor: the lifecycle words as prose, or the
-- expression (R-Q7, §5.1.1); @before date@ for the absolute edge
-- (R-X5, §5.1.2). Only the WITHIN form sits on a join line.
linDeadline :: Deadline Resolved -> [LinTree]
linDeadline = linClosing False

-- The closing edge of an act. Beside an @after@, a bare @within@
-- counts from the instant the window opened (re-anchor, §5.1.2.2),
-- and the English says so: "after 3 days, within 30 days of that".
linClosing :: Bool -> Deadline Resolved -> [LinTree]
linClosing afterOpening = \ case
  MkDeadline _ d ma ->
    [ frame "within", lin d ]
    <> maybe (if afterOpening then [ frame "of", frame "that" ] else [])
             (\ a -> [ frame "of" ] <> linAnchor a) ma
  MkBefore _ e -> [ frame "before", lin e ]

-- @after d [of anchor]@ — the window's opening edge
linOpening :: Opening Resolved -> [LinTree]
linOpening (MkOpening _ d ma) =
  [ frame "after", lin d ]
  <> maybe [] (\ a -> [ frame "of" ] <> linAnchor a) ma

linAnchor :: Anchor Resolved -> [LinTree]
linAnchor = \ case
  AnchorJoin _     -> [ frame "the", frame "join" ]
  AnchorDeadline _ -> [ frame "the", frame "deadline" ]
  AnchorArming _   -> [ frame "the", frame "arming" ]
  AnchorAt _ e     -> [ lin e ]

-- | A line that ends a part: @until party p does a@, or @expires on d when …@.
linEnding :: Ending Resolved -> [LinTree]
linEnding = \ case
  EndsUpon _ acts next -> [ frame "until" ] <> intercalate [ frame "or" ] (map linAct acts) <> follows next
  EndsOnDay _ day notice back next ->
    (frame "expires" : case day of { OnDay _ e -> [ frame "on", lin e ]; AfterLength _ e -> [ frame "after", lin e ] })
      <> maybe [] (\ a -> frame "when" : linAct a) notice
      <> maybe [] (\ a -> frame "unless" : linAct a) back
      <> follows next
  where
    follows = maybe [] (\ e -> [ frame "hence", lin e ])
    linAct (MkEndingAct _ who a opens due) =
      (case who of { OneParty _ e -> [ frame "party", lin e ]; AnyParty _ -> [ frame "any", frame "party" ] })
        <> [ frame "does", lin a.action ]
        <> maybe [] (\ g -> [ frame "provided that", lin g ]) a.provided
        <> maybe [] linOpening opens
        <> maybe [] (linClosing (isJust opens)) due

-- | The word for a modal: a frame word that the module may have chosen another
-- word for ('withModalWords').
modalWord :: DeonticModal -> LinTree
modalWord modal = MkLinTree
  [ MkLinToken
    { type' = LinModal (deonticModalSlot modal)
    , payload = deonticModalText modal
    }
  ]

var :: Text -> LinTree
var t = MkLinTree
  [ MkLinToken
    { type' = LinVar
    , payload = t
    }
  ]

user :: Text -> LinTree
user t = MkLinTree
  [ MkLinToken
    { type' = LinUser
    , payload = t
    }
  ]

possessive :: Text -> LinTree
possessive t = MkLinTree
  [ MkLinToken
    { type' = LinPossessive
    , payload = t
    }
  ]

punctuate :: Text -> LinTree
punctuate t = MkLinTree
  [ MkLinToken
    { type' = LinPunctuation
    , payload = t
    }
  ]

enumerate :: LinTree -> LinTree -> [LinTree] -> LinTree
enumerate _   lastSep [x, y] = mconcat [x, lastSep, y]
enumerate _   _       [x]    = x
enumerate _   _       []     = mempty
enumerate sep lastSep (x:xs) = x <> sep <> enumerate sep lastSep xs

spaced :: LinTree -> LinTree
spaced p = text " " <> p <> text " "

-- ----------------------------------------------------------------------------
-- Splicing a call's arguments into its herald
-- ----------------------------------------------------------------------------

-- | For every function that carries an @\@nlg@ annotation: its authored
-- sentence and its GIVEN parameter uniques (in order), so a call's positional
-- arguments can be matched to the sentence's @%parameter%@ slots.
--
-- __Keyed by the 'Unique' of the definition's head__, which is what a call
-- resolved to, and not by the head's text. A name is not a definition: a
-- record can be named like a rule, a drafter's rule can be named like an
-- imported one, and two overloads of one pattern share a name, so a text key
-- gave a call the sentence of whichever definition with that name was entered
-- last, or was in a library. A call's head carries the 'Unique' of the
-- definition it resolved to, also across an @IMPORT@ (the import fixtures of
-- the CLI tests fail if it does not).
--
-- A mixfix call resolves to its pattern's canonical name (@the lower of _ and
-- _@), which the type checker registers as an alias of the definition with the
-- head's 'Unique' (@defAka@), so the interleaved, @OF@ and @WITH@ spellings find
-- the same entry. So does a call through an @AKA@ name: every spelling of the
-- head is entered, under the one 'Unique'.
--
-- A definition inside another one (@WHERE@, @LET@) is not entered: only
-- top-level rules are, as before. The inner @%param%@ substitution is
-- 'Unique'-based as well: those refs are self-consistent within the defining
-- module.
data NlgFnInfo = NlgFnInfo
  { nlgSentences :: !(Map.Map Unique (Nlg, [Unique]))
    -- ^ The rules that have a sentence for a call, with their inputs.
  , nlgLeadIns :: !(Set.Set Unique)
    -- ^ The rules that are led by their own words ('isLeadIn', 'leadsItsBody').
    -- "When the loan ends," leads the clauses of its rule; put into another
    -- sentence it would lead the clauses around it, or none. So a call to such a
    -- rule reads as the rule's name, with its arguments, except where the call is
    -- the whole of a directive ('spliceLeadIns'). Assumed, not ruled (decided by
    -- Claude 2026-12-16, pending Meng's review).
  , nlgCtorWordings :: !(Map.Map Unique Nlg)
    -- ^ The wording of each enum constructor, with fields or without, for the
    -- action of an obligation ('inlineActWordings'). 'constantWordings' fills it.
  , nlgConstants :: Constants
    -- ^ The text of each constant with a wording ('constantsOf'), from
    -- 'nlgSentences'. Built by 'mkFnInfo', and only when it is read.
  }

-- | The sentences and lead-ins of two tables, the first winning where a name is
-- in both. The constants' texts are worked out again from the two together, since
-- a constant of one can name a constant of the other.
instance Semigroup NlgFnInfo where
  NlgFnInfo s1 l1 c1 _ <> NlgFnInfo s2 l2 c2 _ = mkFnInfo (s1 <> s2) (l1 <> l2) (c1 <> c2)

mkFnInfo :: Map.Map Unique (Nlg, [Unique]) -> Set.Set Unique -> Map.Map Unique Nlg -> NlgFnInfo
mkFnInfo sentences leadIns ctors = NlgFnInfo sentences leadIns ctors (constantsOf sentences)

-- | The text of each constant's wording, worked out once. A constant is an entry
-- with no inputs: a rule with no inputs, or an enum value with no fields. The
-- constants whose wordings name each other make a cycle, and so does one that
-- names itself.
data Constants = MkConstants
  { conTexts  :: !(Map.Map Unique Text)
  , conCycles :: !(Map.Map Unique Int)
    -- ^ Which cycle, if any, each constant is in: two with the same number name
    -- each other, directly or through others.
  }

-- | Each constant's wording is read with every slot that names a constant outside
-- its own cycle replaced by that constant's text, and every slot inside it left
-- to read by name. So a constant has one text, wherever it is read from outside
-- its own cycle, and working the texts out takes one reading of each wording
-- (assumed, not ruled, decided by Claude 2026-12-17, pending Meng's review).
constantsOf :: Map.Map Unique (Nlg, [Unique]) -> Constants
constantsOf sentences =
  foldl' component (MkConstants Map.empty Map.empty) (zip [0 ..] components)
 where
  wordings = Map.fromList [ (u, w) | (u, (w, [])) <- Map.toList sentences ]
  -- 'Graph.stronglyConnComp' gives a component after those it names.
  components = Graph.stronglyConnComp
    [ (u, u, Set.toList (slotNames w)) | (u, w) <- Map.toList wordings ]
  component done (i, scc) =
    let members = Graph.flattenSCC scc
        inside  = Set.fromList members
        texts   = Map.fromList
          [ (u, renderNlgWith (textSlots (`Set.notMember` inside) done.conTexts w) w)
          | u <- members
          , Just w <- [Map.lookup u wordings]
          ]
        cycles = case scc of
          Graph.CyclicSCC _ -> Map.fromList [ (u, i :: Int) | u <- members ]
          Graph.AcyclicSCC _ -> Map.empty
    in MkConstants (done.conTexts <> texts) (done.conCycles <> cycles)

-- | The names a wording's slots resolved to.
slotNames :: Nlg -> Set.Set Unique
slotNames = \case
  MkResolvedNlg _ _ frags -> Set.fromList [ getUnique r | MkNlgRef _ r <- frags ]
  _                       -> Set.empty

-- | The slots of a wording that @keep@ accepts, as the constant's text.
textSlots :: (Unique -> Bool) -> Map.Map Unique Text -> Nlg -> Map.Map Unique (Expr Resolved)
textSlots keep texts nlg = Map.fromList
  [ (u, Inert emptyAnno t InertCtxNone)
  | u <- Set.toList (slotNames nlg)
  , keep u
  , Just t <- [Map.lookup u texts]
  ]

-- | A wording that is these words and has no slot.
textNlg :: Text -> Nlg
textNlg t = MkResolvedNlg emptyAnno Nothing [MkNlgText emptyAnno (escapeNlgText t)]

-- | The text of a fragment is decoded again when the sentence is read.
escapeNlgText :: Text -> Text
escapeNlgText = Text.concatMap \c -> if isNlgEscapable c then Text.pack ['\\', c] else Text.singleton c

nlgFnInfo :: [Module Resolved] -> NlgFnInfo
nlgFnInfo mods = mkFnInfo
  (Map.fromList
    [ (getUnique name, (nlg, inputs))
    | (name, nlg, inputs, False) <- heralded
    ])
  (Set.fromList [ getUnique name | (name, _, _, True) <- heralded ])
  Map.empty
 where
  heralded =
    [ (name, nlg, [ getUnique a | a <- appArgs ], leadIn)
      -- Value parameters are the appform arguments, not the GIVEN names: a
      -- polymorphic function (@GIVEN a IS A TYPE@) lists its type parameter in
      -- GIVEN but never in the appform, so counting GIVEN names would not match
      -- the call's positional argument count.
    | m <- mods
    , d@(MkDecide _ tysig appForm@(MkAppForm _ _ appArgs _) body) <- foldTopLevelDecides (: []) m
    , Just nlg <- [ decideNlg Nothing d ]
    , let leadIn = isLeadIn (renderNlgWith Map.empty nlg) && leadsItsBody tysig body
      -- Every spelling of the head: a call through an @AKA@ name is the same rule.
    , name <- appFormHeads appForm
    ]

-- | The wording of each enum constructor that carries an @\@nlg@, as an entry
-- with no inputs, so that the entries of 'nlgFnInfo' and these are one table of
-- what a name reads as.
--
-- Kept apart from 'nlgFnInfo' on purpose: that table is also the set of rules a
-- call can be to ('L4.Export.Document.uCalls'), and a constructor is not a call.
-- A constructor with fields is not a constant: it has no entry among the
-- sentences, and its wording is kept only for the action of an obligation
-- ('nlgCtorWordings').
constantWordings :: [Module Resolved] -> NlgFnInfo
constantWordings mods = mkFnInfo
  (Map.fromList
    [ (getUnique n, (nlg, []))
    | (n, [], nlg) <- worded
    ])
  Set.empty
  (Map.fromList [ (getUnique n, nlg) | (n, _, nlg) <- worded ])
 where
  worded =
    [ (n, fields, nlg)
    | m <- mods
    , MkConDecl _ n fields <- foldTopDecls enumConstructors m
    , Just nlg <- [getOriginal n ^. annoOf % annNlg]
    ]
  enumConstructors = \case
    Declare _ (MkDeclare _ _ _ (EnumDecl _ ctors)) -> ctors
    _                                             -> []

-- | What the @%slots%@ of a sentence that name a constant read as: the
-- constant's own wording, which is what the constant reads as after @WITHIN@, as
-- the party of a rule and as the result of a table (smucclaw\/l4-ide#1142).
--
-- A constant is an entry of the table with no inputs: an enum constructor, or a
-- rule with no inputs, whether it gives a number, a value or a sentence. It is
-- looked up by the 'Unique' of what the slot resolved to and not by the
-- annotation on the slot's name, because 'unslot' clears that annotation for a
-- sentence moved off an input. A rule with inputs is not a constant, and a
-- constant with no wording has no entry, so both read as they did: by name.
--
-- A constant's own wording can name constants, and each of them reads by its
-- wording too, to any depth. A slot inside a cycle of wordings (or one that names
-- its own constant) reads by name, so the recursion ends; each constant still has
-- one text ('constantsOf'), which is what it reads as from outside its cycle,
-- after @WITHIN@ and in its own definition.
--
-- The result is for 'renderNlgWithIn' to take after the call's own arguments.
constantSlots :: NlgFnInfo -> Nlg -> Map.Map Unique (Expr Resolved)
constantSlots info = constantSlotsInside info Set.empty

-- | 'constantSlots' for a sentence that is itself the wording of a constant:
-- @reading@ holds the constant the sentence belongs to, and a slot that names it,
-- or one in its cycle, is left to read by its name.
constantSlotsInside :: NlgFnInfo -> Set.Set Unique -> Nlg -> Map.Map Unique (Expr Resolved)
constantSlotsInside info reading nlg =
  textSlots (outsideCycles info reading) info.nlgConstants.conTexts nlg

-- | Whether a constant is neither one of @reading@ nor in a cycle with one.
outsideCycles :: NlgFnInfo -> Set.Set Unique -> Unique -> Bool
outsideCycles info reading u =
  not (u `Set.member` reading) && maybe True (`Set.notMember` readingCycles) (cycleOf u)
 where
  cycleOf v = Map.lookup v info.nlgConstants.conCycles
  readingCycles = Set.fromList (mapMaybe cycleOf (Set.toList reading))

-- | Replace a call to an @\@nlg@-annotated function with its authored sentence,
-- splicing the call's arguments into the @%parameter%@ slots. Bottom-up, so
-- nested @\@nlg@ calls inside the arguments are expanded first.
--
-- __An argument the herald never mentions is appended, never dropped.__ A
-- herald with no slot for one of its parameters used to swallow that argument
-- silently — @l4 render@ printed the sentence and the value was gone, exit 0.
-- The unmentioned arguments now follow the sentence as @with a, b and c@, which
-- is what the bare linearizer says for every call, so a herald that covers all
-- its parameters reads as prose and one that covers none degrades to exactly
-- what it read as before.
substituteNlgCalls :: NlgFnInfo -> Expr Resolved -> Expr Resolved
substituteNlgCalls = substituteNlgCallsIn Nothing

-- | 'substituteNlgCalls' with the arguments, and the "with" and "and" of any
-- appended ones, rendered with a language's frame words. The herald's own
-- text is the author's and is never touched.
--
-- __A sentence spliced in as an operand of arithmetic is bracketed.__ It may
-- end, or open, with a slot, so "5 doubled minus 2" and "5 minus 2 doubled"
-- read alike whichever way they are grouped; as "(5 doubled) minus 2" and "5
-- minus (2 doubled)" they do not. It is told by the call it replaced, since
-- once spliced it is 'Inert' text. A call to a rule that is itself the
-- operator (a date less some days) is not an operand, and reads as before.
substituteNlgCallsIn :: Maybe LangTag -> NlgFnInfo -> Expr Resolved -> Expr Resolved
substituteNlgCallsIn mlang info = go . inlineActWordings info
 where
  -- 'transformOf', except that an arithmetic node sees its operands as they
  -- were before they were spliced.
  go e = substituteNlgCall mlang info (groupSentences e (over (gplate @(Expr Resolved)) go e))
  groupSentences orig new = case (orig, new) of
    (Plus _ a b,      Plus ann a' b')      -> Plus ann (operand a a') (operand b b')
    (Minus _ a b,     Minus ann a' b')     -> Minus ann (operand a a') (operand b b')
    (Times _ a b,     Times ann a' b')     -> Times ann (operand a a') (operand b b')
    (DividedBy _ a b, DividedBy ann a' b') -> DividedBy ann (operand a a') (operand b b')
    (Modulo _ a b,    Modulo ann a' b')    -> Modulo ann (operand a a') (operand b b')
    (App _ _ [a, b],  App ann n [a', b'])
      | isArithNode (carameliseNode new), not (heralded new) -> App ann n [operand a a', operand b b']
    -- The holes of a mixfix call are bracketed as operands are ('fillPattern').
    (App _ _ oargs, App ann n args)
      | isMixfixCall new, not (heralded new), length oargs == length args ->
          App ann n (zipWith operand oargs args)
    -- A slot that the sentence goes on after, filled by an argument with no
    -- closing word ('endsOpen'), is bracketed. Told by the argument as it was
    -- written, because a call with a sentence of its own is 'Inert' text once
    -- spliced, and the slot at the end of that sentence may hold a condition:
    -- "it is shown that p or (q and r) is shown" is also how
    -- @`tail` (p OR (`shown` (q AND r)))@ reads.
    (App _ _ oargs, App ann n args)
      | Just (nlg, params) <- Map.lookup (getUnique n) info.nlgSentences
      , length params == length args, length oargs == length args
      , isNothing (daydateLiteral n args) ->
          let followed = refsFollowedByWords nlg
          in App ann n
               [ if p `Set.member` followed && endsOpen o then closed a else a
               | (p, o, a) <- zip3 params oargs args ]
    _ -> new
  operand o o' = case o' of
    Inert ann t ctx | heralded o -> Inert ann ("(" <> t <> ")") ctx
    _                            -> o'
  closed a = Inert (a ^. annoOf) ("(" <> fst (simpleLinearizerIn mlang a) <> ")") InertCtxNone
  -- Whether an argument, as written, ends with no closing word: a condition of
  -- these shapes, a call with no sentence whose last argument is one, or a call
  -- with a sentence whose slot at the end holds one (or, if the sentence leaves
  -- arguments out, whose last such argument does, since "with …" follows it).
  -- Read from the shape of the call and of its sentence, not from any word.
  endsOpen a = isNothing (a ^. annoOf % annNlg) && case carameliseNode a of
    Not{} -> True; Implies{} -> True; IfThenElse{} -> True; MultiWayIf{} -> True; Consider{} -> True
    And{} -> True; Or{} -> True; RAnd{} -> True; ROr{} -> True
    n | endsInClause n -> True
    App _ m es@(_ : _)
      | isJust (daydateLiteral m es) -> False
      | Just (nlg, params) <- Map.lookup (getUnique m) info.nlgSentences, length params == length es ->
          let bound = zip params es
          in case [ x | (p, x) <- bound, p `notElem` nlgRefs nlg ] of
               []       -> or [ endsOpen x | (p, x) <- bound, not (p `Set.member` refsFollowedByWords nlg), not (p `Set.member` omittedRefs nlg) ]
               leftover -> endsOpen (last leftover)
      -- A pattern brackets what fills its holes, so it has nothing open.
      | isMixfixCall (carameliseNode a) -> False
      | otherwise -> endsOpen (last es)
    _ -> False
  -- A rule with no inputs has a phrase, not a sentence with slots, and is left.
  heralded = \ case
    App _ n args@(_ : _)
      | Just (_, params) <- Map.lookup (getUnique n) info.nlgSentences
      , length params == length args
      , isNothing (daydateLiteral n args) -> True
    _ -> False

-- | The action of an obligation that names a constructor whose wording names a
-- constant: the action carries the declaration's wording with each such constant
-- read by its own (smucclaw\/l4-ide#1142, #1152). A use of the constructor
-- carries a copy of its name, and that copy is read by the linearizer, which
-- does not look a constant up. A wording with no constant in it is left alone.
inlineActWordings :: NlgFnInfo -> Expr Resolved -> Expr Resolved
inlineActWordings info = over (gplate @(RAction Resolved)) act
 where
  act (MkAction a modal pat prov) = MkAction a modal (inPattern pat) prov
  inPattern = \case
    PatApp a con ps -> PatApp a (worded con) ps
    pat -> pat
  worded con = case con of
    Ref written u original
      | Just wording@(MkResolvedNlg _ _ frags) <- Map.lookup u info.nlgCtorWordings
      , isNothing (written ^. annoOf % annNlg)
      , any namesConstant frags ->
          Ref written u (original & annoOf % annNlg .~ Just (inlineConstants info (Set.singleton u) wording))
    _ -> con
  namesConstant = \case
    MkNlgRef _ r -> maybe False (null . snd) (Map.lookup (getUnique r) info.nlgSentences)
    _ -> False

-- | One step of 'substituteNlgCallsIn', for the one call at the top of an
-- expression. @l4 render@ walks the tree itself, because it phrases a call's
-- arguments for a reader before they are spliced in.
substituteNlgCall :: Maybe LangTag -> NlgFnInfo -> Expr Resolved -> Expr Resolved
substituteNlgCall mlang =
  splicingCall mlang (\w -> fromMaybe w (Map.lookup [w] =<< phrasebookFor =<< mlang))

-- | 'substituteNlgCall' for @l4 render@, whose own words stay marked until a
-- writer puts them into the document's language.
substituteNlgCallMarked :: NlgFnInfo -> Expr Resolved -> Expr Resolved
substituteNlgCallMarked = splicingCall Nothing markFrame

splicingCall :: Maybe LangTag -> (Text -> Text) -> NlgFnInfo -> Expr Resolved -> Expr Resolved
splicingCall mlang word info = \case
  -- A call to a rule that is led by its own words reads as the rule's name
  -- ('nlgLeadIns').
  App ann n args | leads n -> App ann (plainName n) args
  AppNamed ann n es order | leads n -> AppNamed ann (plainName n) es order
  Var ann n | leads n -> Var ann (plainName n)
  Proj ann e sel | leads sel -> Proj ann e (plainName sel)
  App ann n args
    | Just (nlg, params) <- Map.lookup (getUnique n) info.nlgSentences
    , length params == length args
      -- A date given as literals reads as the date, whatever its rule's sentence.
    , isNothing (daydateLiteral n args) ->
        let bound    = zip params args
            leftover = [ a | (p, a) <- bound, p `notElem` nlgRefs nlg ]
            -- The head is in the set of constants being read, so that a
            -- constant whose wording names it reads that slot by its name. A
            -- rule with inputs is no constant, and nothing looks it up.
            constants = constantSlotsInside info (Set.singleton (getUnique n)) nlg
            sentence = renderNlgWithIn mlang (Map.fromList bound `Map.union` constants) nlg
            -- Joined as the bare linearizer joins arguments ("a, b and c",
            -- no serial comma), so one line does not carry both styles.
            rest     = case map (fst . simpleLinearizerIn mlang) leftover of
              []  -> ""
              [x] -> " " <> word "with" <> " " <> x
              xs  -> " " <> word "with" <> " " <> Text.intercalate ", " (init xs)
                       <> " " <> prefix (word "and") <> last xs
        in Inert ann (sentence <> rest) InertCtxNone
  -- A named-argument call keeps its @where@ clause, which already labels every
  -- argument; only its heading becomes the herald, slots left as the inputs'
  -- names. The head name did not always carry the herald itself — one written
  -- above an @AKA@ head sits on the declaration — so without this the call
  -- printed the bare name (smucclaw\/l4-ide#978). The table holds only what
  -- 'decideNlg' accepts, so a @GIVEN@ gloss is never made the heading (#977).
  -- The slots that name a constant read as the constant's wording
  -- ('inlineConstants'): the @where@ clause labels the inputs, and has no label
  -- for a constant. A head name that already carries a herald is left alone, and the slots are
  -- 'unslot'ted, because the @where@ clause is where an input's own gloss goes:
  -- expanded in the heading too it printed twice (row 13 of
  -- @jl4\/examples\/ok\/nlg-head-placement.l4@).
  AppNamed ann n es order
    | Just (nlg, params) <- Map.lookup (getUnique n) info.nlgSentences
      -- A call can also name inputs of a section @GIVEN@ above the rule, which
      -- are not the rule's own, so there may be more names than inputs.
    , length params <= length es
    , not (carriesResolved (getActual n) || carriesResolved (getOriginal n)) ->
        AppNamed ann (overBothNames (annoOf % annNlg .~ Just (dropOmittedSlots (inlineConstants info Set.empty (unslot nlg)))) n) es order
  -- A rule with inputs that is named but not called reads as its name. A herald
  -- is the sentence for a call, and its slots are bound by the call's arguments:
  -- passed to @filter@ or @foldr@, or given a second name, the rule has none, and
  -- its name would read as the sentence with the slot names of its definition in
  -- it ("for which x is even holds"). The herald is on the name because a herald
  -- written after the last input is moved onto the rule ('promoteHeadInputNlg'),
  -- and one written above the head always was. A rule with NO inputs has no slots
  -- and keeps its herald: it is a phrase, not a sentence for a call.
  Var ann n
    | Just (_, _ : _) <- Map.lookup (getUnique n) info.nlgSentences -> Var ann (plainName n)
  -- A projection's selector is such a reference too: @startDate's day@ is a
  -- call of @day@ on @startDate@, written the other way round, and reads as
  -- written, not as "startDate's the day of date".
  Proj ann e sel
    | Just (_, _ : _) <- Map.lookup (getUnique sel) info.nlgSentences -> Proj ann e (plainName sel)
  e -> e
 where
  leads name = getUnique name `Set.member` info.nlgLeadIns
  -- A maqaf-final rendering is written against the next word.
  prefix w | Text.takeEnd 1 w == Text.singleton maqaf = w
           | otherwise                                = w <> " "
  -- A herald that is still unresolved is not one the heading can be read from:
  -- the copy of a rule's name that a call carries is taken before the annotations
  -- are resolved, and a sentence read from it cannot tell a slot that names a
  -- constant, or one that leaves an input out, from any other.
  carriesResolved name = case name ^. annoOf % annNlg of
    Just MkParsedNlg{} -> False
    Just _             -> True
    Nothing            -> False

-- | A sentence with each slot that names a constant replaced by the constant's
-- wording, as the words of the sentence ('constantSlots' does the same for the
-- slots of a sentence that is rendered at once). Used for the heading of a call
-- that names its arguments, where the slots are otherwise left as names.
inlineConstants :: NlgFnInfo -> Set.Set Unique -> Nlg -> Nlg
inlineConstants info reading = \case
  MkResolvedNlg a t frags -> MkResolvedNlg a t (map inline frags)
  other                   -> other
 where
  inline = \case
    f@(MkNlgRef _ r)
      | outsideCycles info reading (getUnique r)
      , Just t <- Map.lookup (getUnique r) info.nlgConstants.conTexts ->
          MkNlgText emptyAnno (escapeNlgText t)
      | otherwise -> f
    f -> f

-- | The same splice, applied to every expression a directive carries — the
-- subject of an @#EVAL@ or @#ASSERT@, and the contract, time and events of a
-- @#TRACE@. This is what makes @l4 nlg@ and the @.nlg.golden@ producer read a
-- heralded call as its sentence rather than as the bare name followed by
-- @with@ and the arguments.
substituteNlgDirective :: NlgFnInfo -> Directive Resolved -> Directive Resolved
substituteNlgDirective = substituteNlgDirectiveIn Nothing

substituteNlgDirectiveIn :: Maybe LangTag -> NlgFnInfo -> Directive Resolved -> Directive Resolved
substituteNlgDirectiveIn mlang info d =
  over (gplate @(Expr Resolved)) (substituteNlgCallsIn mlang told) d
 where told = apart mlang info (toListOf (gplate @(Expr Resolved)) d)

-- | Whether a slot leaves its input out of the sentence on purpose: @%_name%@
-- for the input @name@ (smucclaw\/l4-ide#1149). The checker resolves it to the
-- input, under the name it was written with, which is the input's own name with
-- an underscore before it ('L4.TypeCheck.Annotation.omittedInput'), and an input
-- that is literally called @_name@ is an ordinary slot, because its two names
-- are the same. The input counts among those the sentence mentions ('nlgRefs'),
-- so a call does not add it after the sentence, and the slot prints nothing;
-- unless two different things would then read the same ('takingBack').
isOmittedSlot :: Resolved -> Bool
isOmittedSlot = \case
  Ref written _ original -> nameToText written == "_" <> nameToText original
  _                      -> False

-- | A rule's sentence as it can be read off a use of the rule, where the slots
-- are not resolved, a marker is still its words and a constant is not looked up:
-- without the slots that leave an input out, with each slot that names a constant
-- replaced by the constant's wording, and its other slots as the names they are.
-- 'Nothing' where there is no such slot, and the use reads as it did.
sentenceForUse :: NlgFnInfo -> Decide Resolved -> Maybe Nlg
sentenceForUse info d@(MkDecide _ _ (MkAppForm _ name _ _) _) = do
  nlg <- decideNlg Nothing d
  let constants = Map.keysSet info.nlgConstants.conTexts
  guard (not (Set.null (omittedRefs nlg) && Set.disjoint (slotNames nlg) constants))
  pure (dropOmittedSlots (unslot (inlineConstants info (Set.singleton (getUnique name)) nlg)))

-- | A sentence with the slots that leave an input out taken out of it, and the
-- spaces before each, so that a heading read word by word has one space where the
-- slot was ('normalizeWs' does as much for a sentence rendered at once).
dropOmittedSlots :: Nlg -> Nlg
dropOmittedSlots = \case
  MkResolvedNlg a t frags -> MkResolvedNlg a t (reverse (go [] frags))
  other                   -> other
 where
  go acc = \case
    MkNlgRef _ r : rest | isOmittedSlot r -> go (dropWhile blank acc) rest
    f : rest                              -> go (f : acc) rest
    []                                    -> acc
  blank = \case
    MkNlgText _ t -> Text.all isSpace t
    _             -> False

-- | The parameters whose slots leave them out of the sentence ('isOmittedSlot').
omittedRefs :: Nlg -> Set.Set Unique
omittedRefs = \case
  MkResolvedNlg _ _ frags -> Set.fromList [ getUnique r | MkNlgRef _ r <- frags, isOmittedSlot r ]
  _                       -> Set.empty

-- | These expressions by the words they read as, where two DIFFERENT ones read
-- the same: each such stretch of words, in the form it is compared in
-- ('alikeKey'), with the expressions. One expression written twice is one. One
-- rule must not read two things alike: "the inventory has been signed and not
-- the inventory has been signed" is what a duty that turns on two signatures
-- would otherwise say (smucclaw\/l4-ide#1149). Assumed, not ruled (decided by
-- Claude 2026-12-17, pending Meng's review).
readingAlike :: (Unique -> Bool) -> (Expr Resolved -> [Text]) -> [Expr Resolved] -> [(Text, [Expr Resolved])]
readingAlike leaves wordsOf es =
  [ (k, alike) | (k, g) <- Map.toList groups, let alike = twins (Map.toList g), not (null alike) ]
 where
  groups = Map.fromListWith Map.union
    [ (alikeKey w, Map.singleton (sameness e) e) | e <- es, w <- wordsOf e ]
  -- An expression and a part of it that read the same are one thing said once:
  -- JUST of a value reads as the value. Two that read the same are two only
  -- where neither prints the other. A call of a rule whose sentence leaves an
  -- input out ('leaves') does not print its arguments, so it holds none of them:
  -- "renewed" of "renewed" reads as "renewed" and says something else.
  twins members =
    [ e | (i, e, inE) <- parted, any (\(j, _, inO) -> i /= j && not (j `Set.member` inE) && not (i `Set.member` inO)) parted ]
   where
    parted = [ (i, e, Set.fromList (printed e)) | (i, e) <- members ]
  printed e = sameness e : case e of
    App _ n _ | leaves (getUnique n) -> []
    _                                -> concatMap printed (toListOf (gplate @(Expr Resolved)) e)
  -- Where it is written and how it is annotated do not make it another one.
  sameness = fmap getUnique . clearAnno . transformOf (gplate @(Expr Resolved)) applied
  applied = \case
    Var a n -> App a n []
    e       -> e

-- | The form two stretches of words are compared in: without their case, their
-- trailing punctuation, in any script, or the backticks of a name.
alikeKey :: Text -> Text
alikeKey =
  Text.dropWhileEnd (\c -> isSpace c || isPunctuation c)
    . Text.toLower . normalizeWs . Text.filter (/= '`') . stripFrameMarks

-- | The table with these rules' sentences leaving nothing out: without the
-- marker, a call adds that input after the sentence, as it adds any input the
-- sentence does not mention.
takingBack :: Set.Set Unique -> NlgFnInfo -> NlgFnInfo
takingBack rules info = info { nlgSentences = foldr back info.nlgSentences rules }
 where
  back = Map.adjust \(nlg, params) -> (dropOmittedSlots nlg, params)

-- | Whether a rule's sentence leaves one of its inputs out.
leavesOut :: NlgFnInfo -> Unique -> Bool
leavesOut info u = maybe False (not . Set.null . omittedRefs . fst) (Map.lookup u info.nlgSentences)

-- | What an expression calls or names, if it does either.
calledRule :: Expr Resolved -> Maybe Unique
calledRule = \case
  App _ n _        -> Just (getUnique n)
  AppNamed _ n _ _ -> Just (getUnique n)
  Var _ n          -> Just (getUnique n)
  _                -> Nothing

-- | The heading of a call that names its arguments, as an expression to read on
-- its own: "the inventory has been signed" in "the inventory has been signed
-- where who is the Landlord". A call that gives no argument must not read as
-- that does, or it reads as the unqualified half of the same statement.
headingOf :: Expr Resolved -> Maybe (Expr Resolved)
headingOf = \case
  AppNamed ann n _ _ -> Just (App ann n [])
  _                  -> Nothing

-- | The table for the calls in expressions that are read together, as one line
-- of a directive is: where two different ones would read the same
-- ('readingAlike'), a sentence that leaves an input out takes it back.
apart :: Maybe LangTag -> NlgFnInfo -> [Expr Resolved] -> NlgFnInfo
apart mlang info es
  | not (any (maybe False (leavesOut info) . calledRule) calls) = info
  | otherwise = go Set.empty
 where
  calls = [ c | e <- es, c <- toListOf (cosmosOf (gplate @(Expr Resolved))) e, isJust (calledRule c) ]
  go back =
    let told = takingBack back info
        spliced = substituteNlgCallsIn mlang told
        said = fst . simpleLinearizerIn mlang
        headed = Set.fromList [ alikeKey (said h) | c <- calls, Just h <- [headingOf (spliced c)] ]
        alike = [ c | (_, g) <- readingAlike (leavesOut told) (\c -> [said (spliced c)]) calls, c <- g ]
             <> [ c | c@(App _ _ (_ : _)) <- calls, alikeKey (said (spliced c)) `Set.member` headed ]
        back' = back <> Set.fromList [ r | c <- alike, Just r <- [calledRule c], leavesOut info r ]
    in if back' == back then told else go back'

-- | The parameters a herald actually refers to.
nlgRefs :: Nlg -> [Unique]
nlgRefs = \case
  MkResolvedNlg _ _ frags -> [ getUnique r | MkNlgRef _ r <- frags ]
  _                       -> []

-- | The parameters with a slot that the sentence goes on after, with its own
-- words or another slot: in "%a% is told %b%", @a@ and not @b@. What fills such
-- a slot is followed by more of the sentence, so a filler with no closing word
-- of its own would take it in. Read from where the slot is, not from what the
-- words say.
refsFollowedByWords :: Nlg -> Set.Set Unique
refsFollowedByWords = \case
  MkResolvedNlg _ _ frags -> go frags
  _                       -> Set.empty
 where
  go = \case
    MkNlgRef _ r : rest
      | not (isOmittedSlot r), any following rest -> Set.insert (getUnique r) (go rest)
    _ : rest -> go rest
    [] -> Set.empty
  -- A word, or another slot: in "%a% %b%", "%a%, %b%" and "%a% (%b%)" the
  -- sentence goes on after @a@. Punctuation alone, such as a closing full stop,
  -- does not.
  following = \case
    MkNlgText _ t -> Text.any isAlphaNum t
    MkNlgRef _ r  -> not (isOmittedSlot r)

-- | Render an @\@nlg@ annotation, substituting each parameter reference with the
-- corresponding call argument.
renderNlgWith :: Map.Map Unique (Expr Resolved) -> Nlg -> Text
renderNlgWith = renderNlgWithIn Nothing

renderNlgWithIn :: Maybe LangTag -> Map.Map Unique (Expr Resolved) -> Nlg -> Text
renderNlgWithIn mlang argMap = \case
  nlg@(MkResolvedNlg _ _ frags) -> normalizeWs (Text.concat (agreeing (refsFollowedByWords nlg) frags))
  other                 -> simpleLinearizer other
 where
  -- The parser keeps one text fragment per token, so the words after a slot are
  -- gathered before 'singularUnit' looks at them.
  agreeing followed = \case
    r@(MkNlgRef{}) : rest
      | frag followed r == "1"
      , (words', others) <- span isWords rest ->
          frag followed r : singularUnit (foldMap (frag followed) words') : agreeing followed others
    f : rest -> frag followed f : agreeing followed rest
    [] -> []
  isWords = \case
    MkNlgText{} -> True
    MkNlgRef{}  -> False
  -- Escapes decode HERE, not in the lexer: the annotation token carries
  -- @\%@ / @\]@ verbatim so exactprint can re-emit it. Without this call
  -- @10\%and\%20@ reaches text, html, json, akn and the LSP webview with the
  -- backslash still in it.
  frag _ (MkNlgText _ t) = unescapeNlgText t
  -- A slot that leaves its input out on purpose says nothing, and the spaces
  -- round it are one space once the sentence is joined ('normalizeWs').
  frag _ (MkNlgRef _ r) | isOmittedSlot r = ""
  -- An unsubstituted reference (definition view, or a name with no matching
  -- argument) renders as the bare parameter name — NOT via 'simpleLinearizer',
  -- which would re-expand that parameter's own @\@nlg@ and recurse when the
  -- annotation is attached to a parameter it also references.
  -- An arithmetic filler is bracketed: the sentence goes on after the slot, and
  -- @%a% doubled@ filled with @5 MINUS 2@ would read "5 minus 2 doubled", as
  -- @5 MINUS `dbl` 2@ does. Decided by the filler's shape, not the sentence's
  -- words; a filler with a sentence of its own is left as it is. A mixfix call
  -- is bracketed for the same reason: "(3 less 4) doubled".
  -- So is a denial, an IMPLIES, an IF, an AND or an OR in a slot that the
  -- sentence's words come after: "not X is disclosed" is also how
  -- @NOT (`disclosed` X)@ reads, because "not" reaches as far as the words go,
  -- and "p or (q implies r) is shown" how @p OR (`shown` (q IMPLIES r))@ does.
  -- In the last slot nothing follows it. A call ends with its last argument,
  -- so a call whose last argument is such a condition is bracketed too.
  frag followed (MkNlgRef _ r)  = case Map.lookup (getUnique r) argMap of
    Just a
      | isNothing (a ^. annoOf % annNlg), isArithNode (carameliseNode a) || isMixfixCall (carameliseNode a) ->
          "(" <> fst (simpleLinearizerIn mlang a) <> ")"
      | getUnique r `Set.member` followed, endsOpen a ->
          "(" <> fst (simpleLinearizerIn mlang a) <> ")"
      | otherwise -> fst (simpleLinearizerIn mlang a)
    Nothing -> resolvedText r
  -- A call with a sentence has been spliced in by now ('Inert'), and is not
  -- looked into.
  endsOpen a = isNothing (a ^. annoOf % annNlg) && case carameliseNode a of
    Not{} -> True; Implies{} -> True; IfThenElse{} -> True; MultiWayIf{} -> True; Consider{} -> True
    And{} -> True; Or{} -> True; RAnd{} -> True; ROr{} -> True
    n | endsInClause n -> True
    App _ n es@(_ : _) | isNothing (daydateLiteral n es) -> endsOpen (last es)
    _ -> False

-- | The words after a slot that held the number 1: a sentence written for any
-- count says "%n% months", and "1 months" is never what its author meant. Only a
-- unit of time directly after the slot changes.
singularUnit :: Text -> Text
singularUnit t = case Text.stripPrefix " " t of
  Just rest
    | (unit, after) <- Text.break (not . isLetter) rest
    , unit `elem` ["years", "months", "weeks", "days", "hours", "minutes", "seconds"] ->
        " " <> Text.dropEnd 1 unit <> after
  _ -> t

resolvedText :: Resolved -> Text
resolvedText = nameToText . getActual

normalizeWs :: Text -> Text
normalizeWs t0 =
  let t1 = Text.replace "it 's" "its" t0
      t2 = Text.replace " 's"  "'s"  t1
      t3 = Text.replace " %"   "%"   t2
      t4 = Text.replace " ,"   ","   t3
      t5 = Text.replace " ."   "."   t4
      t6 = Text.replace " :"   ":"   t5
      t7 = Text.replace " ;"   ";"   t6
      -- Collapse empty list slots that produce ",," / ", ,".
      t8 = Text.replace ", ," "," (Text.replace ",," "," t7)
      t9 = Text.replace "is equal to" "is" t8
  in Text.unwords (Text.words t9)

oxford :: Text -> [Text] -> Text
oxford conj = \case
  []     -> ""
  [a]    -> a
  [a, b] -> a <> " " <> conj <> " " <> b
  xs     -> Text.intercalate ", " (init xs) <> ", " <> conj <> " " <> last xs
