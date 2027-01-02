{-# LANGUAGE ApplicativeDo #-}
{-# LANGUAGE DataKinds #-}
{-# LANGUAGE GADTs #-}
{-# LANGUAGE RecordWildCards #-}
{-# LANGUAGE ViewPatterns #-}
module L4.Parser (
  -- * Public API
  execParser,
  execParserForTokens,
  module',
  PError (..),
  mkPError,
  PState (..),
  langTagOfToken,
  declaredModuleLang,
  declaredModalWords,
  redundantLangEnRanges,
  overriddenLangWarnings,
  spacedSlotsIn,
  spacedSlotWarnings,

  -- * Debug combinators
  expr,
  spaceOrAnnotations,

  -- * High-level JL4 parser
  execProgramParser,
  execProgramParserForTokens,
  execProgramParserUnmemoised,
) where

import Base

import qualified Control.Applicative as Applicative
import Data.Char (isAlpha, isAlphaNum, isSpace)
import Generics.SOP.BasicFunctors
import Generics.SOP.NS
import qualified Data.IntMap.Strict as IntMap
import qualified Data.Map.Strict as Map
import qualified Data.List.Extra as List
import qualified Data.Set as Set
import qualified Data.Text as Text
import GHC.Generics hiding (Fixity)
import GHC.Records
import Optics
import Text.Megaparsec hiding (parseTest)
import qualified Text.Megaparsec.Char.Lexer as Lexer
import qualified Text.Megaparsec.Internal as Megaparsec

import L4.Annotation
import L4.Lexer as L
import L4.Parser.ArithGrouping
import qualified L4.Parser.ResolveAnnotation as Resolve
import qualified L4.ParserCombinators as P
import L4.Syntax hiding (app, forall', fun, Env)
import qualified L4.Syntax
import L4.Parser.SrcSpan
import qualified Generics.SOP as SOP
import L4.Parser.Anno

-- | The memo of bracketed groups and clause bodies ('GroupMemo') sits BELOW
-- megaparsec, where backtracking cannot roll it back: a group parsed inside an
-- alternative that then fails stays parsed. Everything above megaparsec
-- ('Env', 'PState') is rolled back with the parser state, as before.
type Parser = ReaderT Env (StateT PState (ParsecT ParseFailure TokenStream (StateT GroupMemo Identity)))

data Env = Env
  { moduleUri :: NormalizedUri
  , ofIsAnchor :: Bool
    -- ^ Are we parsing the DURATION of a @WITHIN@ (or the offset of an
    -- @AFTER@)? There @OF@ introduces the edge's anchor — @WITHIN 5 OF THE
    -- JOIN@, @WITHIN d OF closingDate@, @AFTER 3 OF THE JOIN@
    -- (EVERY-EACH-QUANTIFIER-SPEC §5.1.1, R-Q7A; §5.1.2, R-X5) — and not a
    -- function's arguments, so 'app' does not take @OF@-arguments while this
    -- is set and an application spelled @f OF x@ in that slot must be
    -- parenthesised. Set by 'deadlineBy' and 'opening'; reset by 'paren' and
    -- inside the anchor itself ('inExprSlot'). Everywhere else it is
    -- 'False' — including inside a @BEFORE@, which takes no anchor.
    --
    -- 'memoGroup' keys on this field. It is one of two fields any parser
    -- changes with 'local'; the other is 'clauseCtx', which the memo does
    -- not need to key on, for the reasons given there.
  , clauseCtx :: ClauseCtx
    -- ^ Where a rule parsed here sits, which decides whether it takes a
    -- @HENCE@ or @LEST@ written on a later line (smucclaw/l4-ide#1068; see
    -- 'obligation'). Set by 'obligation' around its @HENCE@ and @LEST@
    -- bodies, reset by 'paren' to @'topClauseCtx' 1@, and set by
    -- 'clauseBody' to @'topClauseCtx'@ of the clause's own column;
    -- everything else inherits it.
    --
    -- The memo need not key on it: 'parenExpr' and 'parenPattern' memoise
    -- 'paren', which resets it before anything inside reads it, and
    -- 'clauseBody' sets it from its own column and the enclosing
    -- 'standAside' and 'ruleOutside', all part of that memo's key. So every
    -- memoised parser's reply is independent of the rest of the context it
    -- was reached with.
  , memoiseGroups :: Bool
    -- ^ Does 'memoGroup' memoise? 'True' for every parse the tools run.
    -- 'False' parses a bracketed group afresh wherever it is reached, as the
    -- parser did before MATRYOSHKA, in time exponential in how deeply groups
    -- nest. It exists so that a test can check that the memo changes nothing
    -- ('execProgramParserUnmemoised'). Fixed for a whole run, as is every
    -- field but 'clauseCtx'.
  }
  deriving stock (Show, Eq, Generic)
  deriving anyclass (SOP.Generic)

-- | See 'clauseCtx' and 'obligation'.
data ClauseCtx = ClauseCtx
  { threshold :: Pos
    -- ^ The clause column of the rule whose @HENCE@ or @LEST@ body we are
    -- in. Outside any rule's body it is the definition's column, or 1 inside
    -- brackets, and a @HENCE@ or @LEST@ on a later line must be right of it.
  , nestedIn :: Maybe NestedIn
    -- ^ Which of that rule's bodies we are in, for the refusal messages
    -- ('obligation'); 'Nothing' outside any rule's body.
  , ruleOutside :: Bool
    -- ^ Is a rule outside this definition still open, so that it may take a
    -- @HENCE@ or @LEST@ written after the definition ends? Set by
    -- 'clauseBody' for a definition inside a rule's body (a @WHERE@
    -- definition; a @LET@ definition inherits the rule's context, whose
    -- 'nestedIn' already stops the refusal), and carried into the
    -- definitions inside that one; reset by 'paren'.
    -- Read only by the refusal of a keyword at or left of the definition's
    -- column ('obligation'; smucclaw/l4-ide#1074, F3), which must not fire
    -- then.
  , standAside :: Bool
    -- ^ Must a rule's refusal of a @HENCE@ on its first line ('obligation')
    -- stand aside here, leaving the keyword to what is outside the rule?
    -- Standing aside is what every rule did before smucclaw/l4-ide#1074,
    -- so setting this where it is not needed changes which rule a refusal
    -- names, never what is accepted. It is set in two kinds of place
    -- ('standingAside'):
    --
    -- * Where something outside can still take a @HENCE@ written after this
    --   point. 'hence' has two callers: a rule's own slot ('obligation') and
    --   the continuation of a @RECORD@, @COMMIT@ or @ATTEST@
    --   ('recordOrCommitExpr'). So that is everything a rule parses before
    --   its @HENCE@ slot (its action, its @AFTER@, @WITHIN@ or @BEFORE@, and
    --   its join line), and the value of a @RECORD@, @COMMIT@ or @ATTEST@.
    --   Everywhere else between the nearest brackets or definition and a
    --   rule, each rule outside has used the slot this one is nested in.
    -- * Where a @try@ around the parse would backtrack a refusal and another
    --   parse would then succeed, so that the run failed later at a token
    --   that is fine, naming nothing. Every @try@ in this module that can
    --   parse a rule as the last thing it parses, checked one by one
    --   (ClauseLayoutParserSpec, "every try that can end in a rule"):
    --
    --     - stands aside, because what follows a failed @try@ can succeed:
    --       an operator's right operand ('cont', 'singleLineExpressionCont'),
    --       a phrase's later items ('phrase'), and the values of
    --       @f WITH x IS ...@ ('phraseItem' around 'namedApp');
    --     - needs nothing, because every alternative after it fails as well,
    --       so the refusal is the error furthest on and is the one reported:
    --       'event' in 'block', 'bulletBlock' in 'phraseItem',
    --       'decidePatternMatch' and the later clauses it reads,
    --       'singleInlineLetDeclRelaxed', and @TIMEZONE IS@ ('topdecl').
    --
    --   The other @try@s parse no expression that can end in a rule: names,
    --   literals, patterns, section headings, postfix operators,
    --   projections, and look-aheads.
    --   (@#ASSERT REFUSED@ is read under a
    --   @tryParser@ and is not in the list above; see 'assertRefusedSubject'.)
    --
    -- Carried into a rule's bodies; into the body of a @DECIDE@ or @MEANS@
    -- definition, a @WHERE@ definition among them ('clauseBody', whose memo
    -- keys on it); and into a @LET@ definition, which inherits the whole
    -- context. Reset by 'paren'.
  , inBranch :: Bool
    -- ^ Are we in a branch that another branch follows: an @IF@'s @THEN@, a
    -- @BRANCH@'s guarded @THEN@, or a @CONSIDER@'s @WHEN@, inside the body
    -- of the rule this one is nested in? Then that rule cannot take a
    -- keyword until the whole expression ends, so the refusal of a second
    -- @LEST@ on this rule's first line does not advise writing it at that
    -- rule's clauses ('obligation'; smucclaw/l4-ide#1074). A @WHEN@ counts
    -- even when it is the last, which only loses that advice. Refusals on
    -- later lines keep their advice, as before.
    -- Set by 'inABranch'; cleared in a rule's bodies, by 'paren' and by
    -- 'clauseBody', so the memo need not key on it.
  , underEnding :: Maybe Pos
    -- ^ In the part under an @UNTIL@ or @EXPIRES@ ('ended'), with no brackets or
    -- definition between: the last column left of the part. A @WITHIN@ or another
    -- edge of a rule in it, written on a line of its own no further right than
    -- that, reads as the ending's, and is refused.
  }
  deriving stock (Show, Eq)

-- | See 'nestedIn'.
data NestedIn = InHence | InLest
  deriving stock (Show, Eq)

-- | Outside any rule's body: at the top of a definition whose clause is at
-- this column, or inside brackets (column 1).
topClauseCtx :: Pos -> ClauseCtx
topClauseCtx col = ClauseCtx
  { threshold = col
  , nestedIn = Nothing
  , ruleOutside = False
  , standAside = False
  , inBranch = False
  , underEnding = Nothing
  }

-- | Parse a branch that another branch follows; see 'inBranch'.
inABranch :: Parser a -> Parser a
inABranch = local (\ e -> e { clauseCtx = (e.clauseCtx) { inBranch = True } })

-- | Parse with 'standAside' set; see there for where.
standingAside :: Parser a -> Parser a
standingAside = local setStandAside

-- | Set 'standAside'.
setStandAside :: Env -> Env
setStandAside e = e { clauseCtx = (e.clauseCtx) { standAside = True } }

-- | Only ever prepended to, and read only once the parse is over: 'memoGroup' replays a group's additions on that basis.
data PState = PState
  { comments :: [Comment]
  , nlgs :: [Nlg]
  , refs :: [Ref]
  , descs :: [Desc]
  , fixities :: [Fixity]
  , nonassertables :: [Nonassertable]
  , endsBecauses :: [EndsBecause]
  , langs :: [LangTag]
    -- ^ @\@lang@ declarations seen, most recent first. A list rather than a
    -- 'Maybe', so that a second declaration does not silently overwrite the
    -- first. Only the tags are kept; 'overriddenLangWarnings' reports a
    -- conflict from the token stream, which has each line's range.
  , notReachChanges :: [Resolve.WithSpan Resolve.NotReachChange]
    -- ^ The transition warnings of 'noteNotReachChange', most recent first.
    -- A lookahead keeps what its parser adds, so one @NOT@ may be recorded
    -- more than once if the parser reads its text twice; 'notReachWarnings'
    -- reads each span once.
  , arithLayoutChanges :: [Resolve.WithSpan Resolve.ArithLayoutChange]
    -- ^ The warnings of 'noteArithLayoutChange', most recent first; read once
    -- for each span by 'arithLayoutWarnings', as the NOT warnings are.
  }
  deriving stock (Show, Eq, Generic)
  deriving (Semigroup, Monoid) via Generically PState

addNlg :: Nlg -> PState -> PState
addNlg n s = over #nlgs (n:) s

addLang :: LangTag -> PState -> PState
addLang l s = over #langs (l:) s

addNotReachChange :: Resolve.WithSpan Resolve.NotReachChange -> PState -> PState
addNotReachChange c s = over #notReachChanges (c:) s

addArithLayoutChange :: Resolve.WithSpan Resolve.ArithLayoutChange -> PState -> PState
addArithLayoutChange c s = over #arithLayoutChanges (c:) s

-- | The warnings for arithmetic over several lines ('noteArithLayoutChange'),
-- in source order, one for each span.
arithLayoutWarnings :: PState -> [Resolve.Warning]
arithLayoutWarnings pstate =
  fmap Resolve.ArithLayoutChanged
    . List.nubOrdOn (.range)
    . List.sortOn (.range)
    $ pstate.arithLayoutChanges

-- | The marks (@\@desc@, @\@export@) that nothing took, in source order, one
-- warning for each: a parser that reads a text twice records its marks twice.
unusedDescWarnings :: Resolve.DescS -> [Resolve.Warning]
unusedDescWarnings descS =
  fmap (uncurry Resolve.DescNotUsed)
    . List.nubOrdOn ((.range) . fst)
    . List.sortOn ((.range) . fst)
    $ [ (w, place) | Resolve.DescUnused w place <- descS.descWarnings ]

-- | Where each annotation stands among the code. Spaces, comments and other
-- annotations are not code.
marksInCode :: [PosToken] -> Map.Map SrcPos Resolve.MarkPlace
marksInCode ts =
  Map.fromList
    [ ( t.range.start
      , Resolve.MkMarkPlace
          { ownLine = maybe True (\ b -> b.range.end.line < t.range.start.line) wordBefore
          , opened = maybe False opensAList wordBefore
          , next = (.range.start) <$> after
          , wordBefore = (.range.start) <$> wordBefore
          , wordAfter = (.range.start) <$> wordAfter
          }
      )
    | (t, after, wordBefore, wordAfter) <-
        List.zip4 visible (following isCode) (previous isWord) (following isWord)
    , not (isCode t)
    ]
 where
  visible = filter (\ t -> case computedPayload t of { TSpaces _ -> False; _ -> True }) ts
  isCode t = case computedPayload t of { TAnnotations _ -> False; _ -> True }
  isWord t = isCode t && computedPayload t /= TSymbols TComma
  opensAList t = computedPayload t `elem` [TKeywords TKGiven, TKeywords TKWhere, TKeywords TKLet]
  previous p = List.scanl (\ found t -> if p t then Just t else found) Nothing visible
  following p = drop 1 (List.scanr (\ t found -> if p t then Just t else found) Nothing visible)

-- | The transition warnings for a tight @NOT@ ('notOperand'), in source
-- order, one per @NOT@.
notReachWarnings :: PState -> [Resolve.Warning]
notReachWarnings pstate =
  fmap Resolve.NotReachChanged
    . List.nubOrdOn (.range)
    . List.sortOn (.range)
    $ pstate.notReachChanges

addRef :: Ref -> PState -> PState
addRef ref s = over #refs (ref:) s

addDesc :: Desc -> PState -> PState
addDesc desc s = over #descs (desc:) s

addFixity :: Fixity -> PState -> PState
addFixity fx s = over #fixities (fx:) s

addNonassertable :: Nonassertable -> PState -> PState
addNonassertable n s = over #nonassertables (n:) s

addEndsBecause :: EndsBecause -> PState -> PState
addEndsBecause e s = over #endsBecauses (e:) s

spaces :: Parser [PosToken]
spaces =
  takeWhileP (Just "space token") isSpaceToken

spaceOrAnnotations :: Parser (Lexeme ())
spaceOrAnnotations = do
  ws <- spaces
  nlgs :: [NS Epa [Ref, Nlg, Desc, Fixity, (), LangTag, Nonassertable, EndsBecause, ModalWords]] <- many (fmap (S . S . S . S . S . S . S . S . Z) modalsP <|> fmap (S . S . S . S . S . S . S . Z) endsBecauseP <|> fmap (S . S . S . S . S . S . Z) nonassertableP <|> fmap (S . S . S . S . S . Z) langP <|> fmap (S . S . S . S . Z) refAdditionalP <|> fmap (S . S . S . Z) fixityP <|> fmap (S . S . Z) descP <|> fmap (S . Z) nlgAnnotationP <|> fmap Z refP)
  traverse_ addAnnotation nlgs
  let
    epaNlgs = fmap (collapse_NS . map_NS (K . epaToHiddenCluster)) nlgs
  pure $ Lexeme
    { trailingTokens = ws
    , payload = ()
    , hiddenClusters = epaNlgs
    }

-- | @\@lang he@. Collected like any other annotation, so its tokens ride in
-- the same hidden cluster and exactprint re-emits the line unchanged.
langP :: Parser (Epa LangTag)
langP = hidden $ spacedTokenWs langTagOfToken "Language declaration"

-- | @\@modals must=shall@. Collected like any other annotation, so its tokens
-- ride in the same hidden cluster and exactprint re-emits the line unchanged.
-- The parser does nothing else with it: the words are read off the token
-- stream by 'declaredModalWords', which is where a module's @\@lang@ is read
-- too, so that an imported module's line has no way to reach the importer.
modalsP :: Parser (Epa ModalWords)
modalsP = hidden $ spacedTokenWs modalWordsOfToken "Modal words declaration"

-- | The words a @\@modals@ token carries, if that is what this token is.
modalWordsOfToken :: TokenType -> Maybe ModalWords
modalWordsOfToken = \ case
  TAnnotations (TModals ws _) -> Just ws
  _ -> Nothing

-- | The words a module chooses for the modals it prints, read straight off its
-- token stream: every @\@modals@ line in it, layered in source order, so that
-- a slot named twice takes the later line's word. 'noModalWords' for a module
-- with no such line, which then prints every default word.
--
-- Only the tokens of the module being rendered are read, so a line in a module
-- it imports does not change what it prints (design point 2 of
-- legalese/l4-ide#1132, decided by Claude 2026-12-20, pending Meng's review).
declaredModalWords :: [PosToken] -> ModalWords
declaredModalWords ts =
  foldl' overlayModalWords noModalWords [ ws | t <- ts, Just ws <- [modalWordsOfToken t.payload] ]

-- | The language tag a @\@lang@ token carries, if that is what this token is.
--
-- Factored out so that the two things that read a @\@lang@ declaration — the
-- parser, through 'langP', and 'redundantLangEnRanges', which scans a bare
-- token stream — agree on what the token looks like by construction rather
-- than by both being edited together.
langTagOfToken :: TokenType -> Maybe LangTag
langTagOfToken = \ case
  TAnnotations (TLang tag _) -> Just tag
  _ -> Nothing

-- | A module's declared @\@lang@, read straight off its token stream, or
-- 'Nothing' when it declares none.
--
-- The LAST declaration in source order wins, which is the same rule
-- 'execParserForTokensIn' applies below: it takes @listToMaybe
-- pstate.langs@, and 'addLang' accumulates by prepending, so that head IS the
-- last one written. Stated in both places because the two have different
-- inputs (a token list here, the parser state there).
--
-- This exists because a consumer downstream of the parse — @l4 render@, which
-- labels its HTML @<html lang="…">@ — needs the declaration itself, not its
-- effect on annotations. The effect ('withDefaultLang') is unrecoverable for a
-- module that declares a language and carries no @\@nlg@ at all.
declaredModuleLang :: [PosToken] -> Maybe LangTag
declaredModuleLang ts =
  listToMaybe [ tag | t <- reverse ts, Just tag <- [langTagOfToken t.payload] ]

-- | The ranges of the @\@lang en@ lines that say nothing the module does not
-- already say, read off the token stream.
--
-- A module that declares no @\@lang@ is English ('defaultModuleLang'), so
-- a declaration of @en@ changes nothing. That holds only while EVERY
-- declaration in the module is @en@: the last declaration wins, so in a
-- module that also says @\@lang he@ an @en@ line is not redundant (written
-- last it is the one that counts; written first it is overridden, and neither
-- is "this line can go"). Such a module gets no hint at all.
--
-- The tag is compared exactly. The lexer does not fold case ('isLangTagChar'
-- admits capitals) and 'MkLangTag' is compared as written, so @\@lang EN@ and
-- @\@lang en-GB@ are NOT the default language as far as the pipeline is
-- concerned, and are left alone.
--
-- The range is the token's own, which is the whole @\@lang@ line.
redundantLangEnRanges :: [PosToken] -> [SrcRange]
redundantLangEnRanges ts
  | all ((== defaultModuleLang) . snd) decls = fst <$> decls
  | otherwise = []
  where
    decls = [ (t.range, tag) | t <- ts, Just tag <- [langTagOfToken (computedPayload t)] ]

-- | The @\@lang@ lines that name a different language from the module's last
-- one, which is the one in force ('declaredModuleLang', and the
-- @listToMaybe pstate.langs@ in 'execParserForTokensIn').
--
-- One warning per such line, carrying that line and the winning line. A line
-- that repeats the winning tag is not reported, because it contradicts nothing:
-- the module says the same thing twice.
--
-- Read off the token stream, like 'redundantLangEnRanges', so the two agree
-- on what a @\@lang@ line is ('langTagOfToken'), and so the warning has the
-- line's range, which the parser state does not keep.
overriddenLangWarnings :: [PosToken] -> [Resolve.Warning]
overriddenLangWarnings ts = case reverse decls of
  [] -> []
  winner : earlier ->
    [ Resolve.LangOverridden line winner
    | line <- reverse earlier
    , line.payload /= winner.payload
    ]
  where
    decls =
      [ Resolve.WithSpan (fromSrcRange t.range) tag
      | t <- ts
      , Just tag <- [langTagOfToken (computedPayload t)]
      ]

-- | The percent pairs in an annotation's text that have spaces inside them
-- around one name, each as @(the pair as written, the name)@.
--
-- A slot is @%name%@ with no spaces ('nameRefP'), so @% amount %@ is plain
-- text and the author's slot is lost without a message. Three things keep the
-- test from firing on prose:
--
-- * a tight slot is consumed whole, so the percent signs of @%amount%@ never
--   pair with a neighbour;
--
-- * a pair whose closing @%@ runs into a word, as in @5% with %amount%@, is
--   not reported: that is the literal percent sign the tight rule exists to
--   protect (smucclaw\/l4-ide#957), not a slot with stray spaces;
--
-- * a backslash escape ('isNlgEscapable') is skipped, so @\\%@ is a literal
--   percent sign and never opens a pair.
--
-- A name is an identifier or a backtick-quoted name, which is what a tight
-- slot takes. It is read off the text, because that is all there is by the
-- time the annotation has parsed: the spaced pair is never a node.
spacedSlotsIn :: Text -> [(Text, Text)]
spacedSlotsIn = go . Text.unpack
  where
    go :: String -> [(Text, Text)]
    go = \ case
      [] -> []
      '\\' : c : rest | isNlgEscapable c -> go rest
      '%' : rest
        | Just (_, '%' : after) <- slotName rest -> go after
        | Just (written, nm, after) <- spaced rest -> (Text.pack ('%' : written), Text.pack nm) : go after
        | otherwise -> go rest
      _ : rest -> go rest

    spaced :: String -> Maybe (String, String, String)
    spaced rest = do
      let (leading, afterLeading) = span isSpace rest
      (nm, afterName) <- slotName afterLeading
      let (trailing, afterTrailing) = span isSpace afterName
      '%' : after <- Just afterTrailing
      guard (not (null leading && null trailing))
      guard (not (runsIntoWord after))
      pure (leading <> nm <> trailing <> "%", nm, after)

    runsIntoWord = \ case
      c : _ -> isAlphaNum c || c `elem` ['_', '\'', '`']
      [] -> False

    slotName :: String -> Maybe (String, String)
    slotName = \ case
      '`' : rest
        | (inside@(_ : _), '`' : after) <- break (== '`') rest -> Just ('`' : inside <> "`", after)
      c : rest
        | isAlpha c || c == '_' ->
            let (more, after) = span (\ x -> isAlphaNum x || x == '_' || x == '\'') rest
            in Just (c : more, after)
      _ -> Nothing

-- | One 'Resolve.SpacedSlot' per spaced percent pair, read off the token
-- stream like 'overriddenLangWarnings', so the warning carries the range of
-- the annotation, which the parser state does not keep.
spacedSlotWarnings :: [PosToken] -> [Resolve.Warning]
spacedSlotWarnings ts =
  [ Resolve.SpacedSlot (Resolve.WithSpan (fromSrcRange t.range) written) nm
  | t <- ts
  , TAnnotations (TNlg _ text _) <- [computedPayload t]
  , (written, nm) <- spacedSlotsIn text
  ]

refP :: Parser (Epa Ref)
refP = do
  refExpr <- refAnnotationP
  -- The Anno keeps the tokens verbatim, so exactprint re-emits the citation
  -- byte for byte; the stored Text is the READER's copy and is decoded here.
  -- Measured: mangling this Text turns three reader tests red (Blawx twice,
  -- Catala's literate weave) while `exactprint identity` stays green, so this
  -- field is off the print path. See 'L4.Lexer.unescapeRefText'.
  pure $ fmap (MkRef (mkSimpleEpaAnno refExpr)) (fmap unescapeRefText refExpr)

descP :: Parser (Epa Desc)
descP = do
  e <- hidden $ spacedTokenWs (\ case
    TAnnotations (TDesc t) -> Just t
    TAnnotations (TExport t) -> Just (" export" <> t)
    TAnnotations (TNonexhaustive t) -> Just (" nonexhaustive" <> t)
    _ -> Nothing
    )
    "Description annotation"
  pure $ fmap (MkDesc (mkSimpleEpaAnno e)) e

nonassertableP :: Parser (Epa Nonassertable)
nonassertableP = do
  e <- hidden $ spacedTokenWs (\ case
    TAnnotations TNonassertable -> Just ()
    _ -> Nothing
    )
    "Nonassertable annotation"
  pure $ MkNonassertable (mkSimpleEpaAnno e) <$ e

-- | @\@ends-because <reason>@. The node keeps the reason with the spacing
-- around it stripped; the token keeps the line as written, for exactprint.
endsBecauseP :: Parser (Epa EndsBecause)
endsBecauseP = do
  e <- hidden $ spacedTokenWs (\ case
    TAnnotations (TEndsBecause t) -> Just t
    _ -> Nothing
    )
    "Ends-because annotation"
  pure $ fmap (MkEndsBecause (mkSimpleEpaAnno e) . Text.strip) e

fixityP :: Parser (Epa Fixity)
fixityP = do
  e <- hidden $ spacedTokenWs (\ case
    TAnnotations (TFixity dir t) -> Just (dir, t)
    _ -> Nothing
    )
    "Fixity annotation"
  pure $ fmap (\ (dir, t) -> MkFixity (mkSimpleEpaAnno e) dir t) e


nlgAnnotationP :: Parser (Epa Nlg)
nlgAnnotationP = do
  currentPosition <- getSourcePos
  moduleUri <- asks (.moduleUri)
  rawAnno <- hidden $ spacedTokenWs (\ case
    TAnnotations (TNlg mtag t ty) -> Just (mtag, ty, toNlgAnno mtag t ty)
    _ -> Nothing)
    "Natural Language Annotation"

  let
    -- The reconstructed text MUST still carry the tag: it is what gets
    -- re-lexed below, and 'mkPosTokens' seeds the inner tokens' positions by
    -- advancing over it.
    (mLangTag, nlgAnnoTy) = case rawAnno.payload of (m, ty, _) -> (m, ty)
    rawText = (\ (_, _, t) -> t) <$> rawAnno

    nlgParser :: Parser Nlg
    nlgParser =
      blockNlg <|> lineNlg

    blockNlg :: Parser Nlg
    blockNlg = do
      (open, a, close) <- P.between (plainToken $ TSymbols TNlgOpen) (plainToken $ TSymbols TNlgClose) (nlgFragment True)
      attachAnno $
        MkParsedNlg emptyAnno
          <$  annoEpa  (pure (tokenToEpa open))
          -- The tag field's hole, in FIELD order. It has no surface of its own
          -- here (the bare form cannot be tagged), but an empty-surface field
          -- still occupies a holeFit slot in the generic exactprint traversal
          -- — see the RecallMode note in 'L4.Syntax'. Without it the fragments
          -- land in the tag's slot and exactprint emits the herald with no
          -- text after it, silently, on every annotation in the corpus.
          <*> annoHole (pure mLangTag)
          <*> annoHole (pure a)
          <*  annoEpa  (pure (tokenToEpa close))

    lineNlg :: Parser Nlg
    lineNlg = do
      attachAnno $
        MkParsedNlg emptyAnno
          <$  annoLexeme (spacedTokenWsSatisfy isNlgPrefixToken "@nlg annotation herald")
          -- Field order, as in 'blockNlg' above. The tag's surface — the @:he@
          -- — is inside the herald token that the lexeme just emitted, so this
          -- hole is empty and sits exactly where the surface already went.
          <*> annoHole   (pure mLangTag)
          <*> annoHole   (nlgFragment False)

    nlgFragment :: Bool -> Parser [NlgFragment Name]
    nlgFragment isBlock = do
      many $
            try nameRefP
        <|> textFragment isBlock

    runNlgParserForInputAt initPos input = case execNlgLexer initPos moduleUri input of
      Left err -> do
        -- TODO: We should delay the parse error since parser failures in the
        -- annotation are not immediately fatal, we could report much more errors this way.
        -- Just like we when parsing fails
        fancyFailure $ Set.singleton $ ErrorFail $ errorBundlePretty err
      Right toks ->
        case execNlgParserForTokens (nlgParser <* eof) moduleUri rawText.payload toks of
          Left err -> do
            traverse_ registerParseError (bundleErrors err)
            attachAnno $
              MkInvalidNlg emptyAnno
                <$ annoEpa (pure $ (\ t -> TNlg mLangTag t nlgAnnoTy) <$> rawText)

          Right nlg ->
            pure nlg

  nlg <- runNlgParserForInputAt currentPosition rawText.payload
  case toNodesEither nlg of
    Left err -> do
      fancyFailure $ Set.singleton $
        ErrorFail $ "Internal error while parsing NLG annotation: " <> Text.unpack (prettyTraverseAnnoError err)
    Right csns -> do
      pure $ Epa
        { payload = nlg
        , original = concatMap allClusterTokens csns
        , trailingTokens = rawText.trailingTokens
        , hiddenClusters = []
        }

nameRefP :: Parser (NlgFragment Name)
nameRefP = do
  (open, n, close) <- P.between
    -- The delimiters are tight: a reference is @%name%@ with no whitespace inside.
    -- Annotation prose contains literal percent signs ("a 5% levy on %amount%"),
    -- and a spaced opening delimiter would let one of those pair with the opening
    -- delimiter of the next real reference, capturing the word between them as an
    -- identifier -- silently, when that word happens to be in scope, and taking the
    -- intended reference down to plain text with it. See smucclaw/l4-ide#957.
    (hidden $ plainToken_ $ TSymbols TPercent)
    -- We don't want to consume trailing whitespace, because we would need to "reproduce"
    -- the whitespace during natural language generation. Otherwise, the text looks scuffed.
    -- Thus, only parse the 'TPercent' here, and let the 'textFragment' parser
    -- take care of any leading whitespace.
    (plainToken_ $ TSymbols TPercent)
    tightName
  attachAnno $
    MkNlgRef emptyAnno
      <$  annoLexeme (pure open)
      <*> annoHole   (pure n)
      <*  annoLexeme (pure close)

textFragment :: Bool -> Parser (NlgFragment Name)
textFragment isBlock = do
  when isBlock $ do
    notFollowedBy (plainToken (TSymbols TNlgClose) *> eof)
  attachAnno $
    MkNlgText emptyAnno
      <$> annoEpa (wrapInEpa <$> anySingle)
  where
    -- We replace any 'PosToken' we are parsing with 'TNlgString' to make sure
    -- it is highlighted correctly
    wrapInEpa :: PosToken -> Epa Text
    wrapInEpa posToken =
      displayTokenType . (.payload) <$> tokenToEpa (posToken & #payload %~ replaceTokenType)

    replaceTokenType :: TokenType -> TokenType
    replaceTokenType tt@(TSpaces (TSpace _)) = tt
    replaceTokenType tt = TAnnotations $ TNlgString $ displayTokenType tt

refAnnotationP :: Parser (Epa Text)
refAnnotationP = hidden $ spacedTokenWs (\ case
  TAnnotations (TRef t ty) -> Just $ toRefAnno t ty
  _ -> Nothing)
  "Reference Annotation"


-- TODO:
-- (1) should ref-src /ref-map be allowed anywhere else than at the toplevel
-- (2) should we add it to the AST at all? Currently we don't need it
refAdditionalP :: Parser (Epa ())
refAdditionalP = hidden $ spacedTokenWs (\ case
  TAnnotations (TRefSrc _t) -> Just ()
  TAnnotations (TRefMap _t) -> Just ()
  _ -> Nothing
  )
  "Reference source or map annotation"

lexeme :: Parser a -> Parser (Lexeme a)
lexeme p = do
  a <- p
  wsOrAnnotation <- spaceOrAnnotations
  pure $ Lexeme
    { payload = a
    , trailingTokens = wsOrAnnotation.trailingTokens
    , hiddenClusters = wsOrAnnotation.hiddenClusters
    }

addAnnotation :: NS Epa (Ref : Nlg : Desc : Fixity : () : LangTag : Nonassertable : EndsBecause : xs) -> Parser ()
addAnnotation = \ case
  S (S (S (S (S (S (S (Z eb))))))) -> modify' (addEndsBecause eb.payload)
  S (S (S (S (S (S (Z na)))))) -> modify' (addNonassertable na.payload)
  S (S (S (Z fx))) -> modify' (addFixity fx.payload)
  S (S (Z desc)) -> modify' (addDesc desc.payload)
  S (Z nlg) -> modify' (addNlg nlg.payload)
  Z ref -> modify' (addRef ref.payload)
  S (S (S (S (S (Z lang))))) -> modify' (addLang lang.payload)
  _ -> pure ()

lexemeWs :: Parser a -> Parser (Lexeme a)
lexemeWs p = do
  a <- p
  trailingTokens <- spaces
  pure $ Lexeme
    { trailingTokens = trailingTokens
    , payload = a
    , hiddenClusters = []
    }

spacedTokenWs :: (TokenType -> Maybe a) -> String -> Parser (Epa a)
spacedTokenWs cond lbl =
  lexToEpa' <$>
    lexemeWs
      (token
        (\ t -> (t,) <$> cond t.payload)
        Set.empty
      )
    <?> lbl

-- | 'spacedTokenWs' for a token type that carries a payload, discarding the
-- payload.
--
-- Replaced the equality-matching @spacedTokenWs_@, which became dead when the
-- @\@nlg@ herald gained a language tag: its last caller was 'lineNlg'.
--
-- 'plainToken' matches by EQUALITY on the whole 'TokenType', so it cannot
-- match a constructor whose argument varies — @TNlgPrefix (Just "he")@ is not
-- @TNlgPrefix Nothing@. Anything with a payload needs this instead.
spacedTokenWsSatisfy :: (TokenType -> Bool) -> String -> Parser (Lexeme PosToken)
spacedTokenWsSatisfy f lbl =
  lexemeWs (satisfyToken f lbl)

satisfyToken :: (TokenType -> Bool) -> String -> Parser PosToken
satisfyToken f lbl =
  token (\ t -> if f (computedPayload t) then Just t else Nothing) Set.empty
    <?> lbl

isNlgPrefixToken :: TokenType -> Bool
isNlgPrefixToken = \ case
  TAnnotations (TNlgPrefix _) -> True
  _ -> False

plainToken :: TokenType -> Parser PosToken
plainToken tt = do
  uri <- asks (.moduleUri)
  token
    (\ t -> if computedPayload t == tt then Just t else Nothing)
    (Set.singleton (Tokens (L.trivialToken uri tt :| [])))

plainToken_ :: TokenType -> Parser (Lexeme PosToken)
plainToken_ tt =
  mkLexeme [] <$> plainToken tt

spacedKeyword_ :: TKeywords -> Parser (Lexeme PosToken)
spacedKeyword_ tt = spacedToken_ (TKeywords tt)

spacedSymbol_ :: TSymbols -> Parser (Lexeme PosToken)
spacedSymbol_ tt = spacedToken_ (TSymbols tt)

spacedToken_ :: TokenType -> Parser (Lexeme PosToken)
spacedToken_ tt =
  lexeme (plainToken tt)

spacedToken :: Is k An_AffineFold => Optic' k is TokenType a -> String -> Parser (Epa a)
spacedToken cond lbl =
  lexToEpa' <$>
    lexeme
      (token
        (\ t -> (t,) <$> preview cond (computedPayload t))
        Set.empty
      )
    <?> lbl

(<<$>>) :: (Functor f, Functor g) => (a -> b) -> f (g a) -> f (g b)
fab <<$>> fga = (fmap . fmap) fab fga

-- | A quoted identifier between backticks.
quotedName :: Parser (Epa Name)
quotedName =
  (MkName emptyAnno . NormalName) <<$>> spacedToken (#_TIdentifiers % #_TQuoted) "quoted identifier"

simpleName :: Parser (Epa Name)
simpleName =
  (MkName emptyAnno . NormalName) <<$>> spacedToken (#_TIdentifiers % #_TIdentifier) "identifier"

qualifiedName :: Parser (Epa Name)
qualifiedName = do
  -- Allow both regular identifiers and quoted identifiers in qualified names
  let nameAndQualifiers = List.unsnoc . mapMaybe (either (const Nothing) (Just . snd))
      identToken = tokOf $ #_TIdentifiers % #_TIdentifier
      quotedToken = tokOf $ #_TIdentifiers % #_TQuoted
      identOrQuoted = identToken <|> quotedToken
  res@(nameAndQualifiers -> Just (q : qs, n)) <- do
    x <- identOrQuoted
    dotOrIdentifier <- some do
      d <- tokOf $ #_TSymbols % #_TDot
      i <- identOrQuoted
      pure [Left $ fst d, Right i]
    pure $ (Right x :) $ mconcat dotOrIdentifier
  wsOrAnnotation <- spaceOrAnnotations
  let e = Epa
        { original = map (either id fst) res
        , trailingTokens = wsOrAnnotation.trailingTokens
        , payload = QualifiedName (q :| qs) n
        , hiddenClusters = wsOrAnnotation.hiddenClusters
        }
  pure $ MkName emptyAnno <$> e

 where
 tokOf p = token (\t -> (t,) <$> preview p (computedPayload t)) Set.empty

name :: Parser Name
name = attachEpa (try qualifiedName <|> quotedName <|> simpleName) <?> "identifier"

-- | Like 'spacedToken', but does not consume trailing whitespace.
--
-- For syntax where adjacency is meaningful rather than incidental -- see 'tightName'.
tightToken :: Is k An_AffineFold => Optic' k is TokenType a -> String -> Parser (Epa a)
tightToken cond lbl =
  lexToEpa' . mkLexeme [] <$>
    token
      (\ t -> (t,) <$> preview cond (computedPayload t))
      Set.empty
    <?> lbl

tightQuotedName :: Parser (Epa Name)
tightQuotedName =
  (MkName emptyAnno . NormalName) <<$>> tightToken (#_TIdentifiers % #_TQuoted) "quoted identifier"

tightSimpleName :: Parser (Epa Name)
tightSimpleName =
  (MkName emptyAnno . NormalName) <<$>> tightToken (#_TIdentifiers % #_TIdentifier) "identifier"

-- | 'name', but without consuming the whitespace that follows it.
--
-- Only 'nameRefP' wants this: an nlg reference is delimited on both sides by @%@,
-- and if the name swallowed the space before the closing delimiter then @% word %@
-- would parse as a reference, which is how a literal percent sign in prose captures
-- the following word. See smucclaw/l4-ide#957.
--
-- There is deliberately no qualified-name alternative here. 'nlgTokenPayload' lexes
-- no symbols, so an annotation never contains a @.@ token and @qualifiedName@ could
-- not match inside one: @p.a@ arrives as the identifier @p@ followed by the text
-- @.a@, which the closing delimiter then fails against.
tightName :: Parser Name
tightName = attachEpa (tightQuotedName <|> tightSimpleName) <?> "identifier"

tokenAsName :: TokenType -> Parser Name
tokenAsName tt =
  attachEpa (lexToEpa' . fmap convert <$> spacedToken_ tt)
  where
    convert :: PosToken -> (PosToken, Name)
    convert p@(MkPosToken range _) = (MkPosToken range (TIdentifiers $ TIdentifier t), MkName emptyAnno (NormalName t))
      where
        t = displayPosToken p

indented :: Parser b -> Pos -> Parser b
indented parser pos =
  withIndent GT pos $ \ _ -> parser

indented' :: AnnoParser b -> Pos -> AnnoParser b
indented' parser pos = wrapAnnoParser $ indented (unwrapAnnoParser parser) pos

module' :: NormalizedUri -> Parser (Module Name)
module' uri = do
  attachAnno $
    MkModule emptyAnno uri
      <$  annoLexeme_ spaceOrAnnotations
      <*> annoHole anonymousSection

manyLines :: (Pos -> Parser a) -> Parser [a]
manyLines p = do
  current <- Lexer.indentLevel
  manyLinesPos current p

manyLinesPos :: Pos -> (Pos -> Parser a) -> Parser [a]
manyLinesPos current p = do
  many (withIndent EQ current p)

someLines :: (Pos -> Parser a) -> Parser [a]
someLines p = do
  current <- Lexer.indentLevel
  someLinesPos current p

someLinesPos :: Pos -> (Pos -> Parser a) -> Parser [a]
someLinesPos current p = do
  some (withIndent EQ current p)

-- | Run the parser only when the indentation is correct and fail otherwise.
-- Note that indentLevel returns the indentation of the next token, so we only
-- check that next token. If the given parser then consumes additional tokens,
-- they can start at arbitrary positions, but of course their parsers can
-- implement their own checks.
--
withIndent :: (TraversableStream s, MonadParsec e s m) => Ordering -> Pos -> (Pos -> m b) -> m b
withIndent ordering current p = do
  actual <- Lexer.indentLevel
  if compare actual current == ordering
    then do
      p actual
    else do
      fancyFailure . Set.singleton $
        ErrorIndentation ordering current actual

anonymousSection :: Parser (Section Name)
anonymousSection =
  attachAnno $
    MkSection emptyAnno
      <$> annoHole (pure Nothing)
      <*> annoHole (pure Nothing)
      -- The anonymous root section has no '\u00a7' to indent past, so it can never
      -- carry a section binder; the hole is still emitted so that the
      -- 'ToConcreteNodes' \/ 'ToSemTokens' hole order is the same for both
      -- section parsers.
      <*> annoHole (pure Nothing)
      <*> annoHole (lsepBy (const (topdeclWithRecovery 0)) (spacedSymbol_ TSemicolon))

section :: Int -> Parser (Section Name)
section n = do
  -- 'Lexer.indentLevel' reports the column of the NEXT token -- here, of the
  -- '\u00a7' itself, because it peeks and never consumes (see 'withIndent'). That
  -- single fact is what lets ONE combinator accept both ruled spellings of a
  -- section binder: the taught form on the next line indented past the '\u00a7',
  -- and the heading-line form '\u00a7 NAME GIVEN ...', whose GIVEN also sits at a
  -- column greater than the '\u00a7'.
  headingCol <- Lexer.indentLevel
  attachAnno $
    MkSection emptyAnno
      <$> (wrapAnnoParser (try do
             wa@WithAnno {payload = syms} <- unwrapAnnoParser sectionSymbols
             guard (syms >= n)
             pure wa) *> annoHole (optional name)
          )
      <*> annoHole (optional aka)
      -- A GIVEN whose keyword column is greater than the heading's belongs to
      -- the section (R4). 'indented' peeks and fails WITHOUT consuming, so a
      -- column-1 GIVEN falls straight through to 'lsepBy' and stays the next
      -- declaration's signature, exactly as it always was.
      --
      -- The 'try' is load-bearing: 'givens' consumes the GIVEN keyword before
      -- its parameter list can fail, and without backtracking a malformed
      -- section-level parameter list would kill the whole section instead of
      -- falling back to today's reading.
      --
      -- Consuming the binder here also restores the section body's alignment
      -- column: 'lsepBy' \/ 'manyLines' fixes that column from the first token
      -- it sees, so eating a heading-line GIVEN leaves the body at column 1
      -- where it belongs.
      <*> annoHole (optional (try (indented givens headingCol)))
      <*> annoHole (lsepBy (const (topdeclWithRecovery n)) (spacedSymbol_ TSemicolon))

sectionSymbols :: AnnoParser Int
sectionSymbols =
  length <$> Applicative.some (annoLexeme (spacedSymbol_ TParagraph))

topdeclWithRecovery :: Int -> Parser (TopDecl Name)
topdeclWithRecovery n = do
  start <- lookAhead anySingle
  withRecovery
    (\e -> do
      -- Ignoring tokens here is fine, as we will fail parsing any way.
      _ <- takeWhileP Nothing (\t -> not (isSpaceToken t) && t.range.start.column > 1)
      current <- lookAhead anySingle
      registerParseError e
      -- If we didn't make any progress whatsoever,
      -- end parsing to avoid endless loops.
      if start == current
        then parseError e
        else topdeclWithRecovery n

    )
    topdecl
      <|> attachAnno (Section   emptyAnno <$> annoHole (section (n + 1)))

topdecl :: Parser (TopDecl Name)
topdecl =
  -- TIMEZONE IS must be tried before withTypeSig because the meansKW
  -- alternative inside decide would consume TIMEZONE as an identifier
  -- via appForm, preventing backtracking to timezone'.
      try timezone'
  <|> withTypeSig (\ sig -> attachAnno $
        Declare   emptyAnno <$> annoHole (declare sig)
    <|> Decide    emptyAnno <$> annoHole (try (decidePatternMatch sig) <|> decide sig)
    <|> Assume    emptyAnno <$> annoHole (assume sig)
  ) <|> attachAnno
        (Directive emptyAnno <$> annoHole directive)
    <|> attachAnno
        (Import    emptyAnno <$> annoHole import')

localdecl :: Parser (LocalDecl Name)
localdecl =
  withTypeSig (\ sig -> attachAnno $
        LocalDecide    emptyAnno <$> annoHole (decide sig)
    <|> LocalAssume    emptyAnno <$> annoHole (assume sig)
  )

-- | Keywords and operators accepted for bindings in LET...IN blocks: IS, BE, MEAN, MEANS, =
letBindingKeyword :: Parser (Lexeme PosToken)
letBindingKeyword = spacedKeyword_ TKIs
                <|> spacedKeyword_ TKBe
                <|> spacedKeyword_ TKMean
                <|> spacedKeyword_ TKMeans
                <|> spacedToken_ (TOperators TEquals)

-- | Parse an application form for LET bindings
-- Parses: name followed by optional parameters
-- Example: "even n" or "factorial n" or just "x" (no parameters)
-- Similar to appForm but without the OF keyword alternative and without AKA
letAppForm :: Pos -> Parser (AppForm Name)
letAppForm current =
  attachAnno $
    MkAppForm emptyAnno
      <$> annoHole name
      <*> annoHole (lmany (const (indented name current)))
      <*> annoHole (pure Nothing)  -- No AKA for LET bindings

-- | Parse a Decide for use in LET bindings
-- Returns a Decide with proper source range annotations (required by type checker)
letDecide :: Pos -> Parser (Decide Name)
letDecide current =
  letDecideWithExprIndent current current

-- | Like 'letDecide', but allows controlling the indentation threshold for the RHS expression.
-- This is useful for constrained layout relaxations of LET bindings.
letDecideWithExprIndent :: Pos -> Pos -> Parser (Decide Name)
letDecideWithExprIndent bindingIndent exprIndent =
  attachAnno $
    MkDecide emptyAnno
      <$> annoHole (pure emptyTypeSig)
      <*> annoHole (letAppForm bindingIndent)
      <*  annoLexeme letBindingKeyword
      <*> annoHole (indentedExpr exprIndent)
  where
    emptyTypeSig = MkTypeSig emptyAnno (MkGivenSig emptyAnno []) Nothing

-- | Parse a local declaration in a LET block
-- Supports both simple bindings and parameterized function bindings:
--   - Simple: "x IS 5"
--   - Parameterized: "double n IS n TIMES 2"
--   - Multiple params: "add x y IS x PLUS y"
-- Supports @desc annotations both inline and as line annotations.
-- Example: "LET foo BE 1 @desc foo is the loneliest number IN ..."
letLocalDecl :: Parser (LocalDecl Name)
letLocalDecl = do
  current <- Lexer.indentLevel
  attachAnno $
    LocalDecide emptyAnno <$> annoHole (letDecide current)

-- | Parse a LET...IN expression
letInExpr :: Parser (Expr Name)
letInExpr = do
  current <- Lexer.indentLevel
  letLine <- unPos . sourceLine <$> getSourcePos
  attachAnno do
    LetIn emptyAnno
      <$  annoLexeme (spacedKeyword_ TKLet)
      <*> annoHole (try (singleInlineLetDeclRelaxed current letLine) <|> many (indented letLocalDecl current))
      <*  annoLexeme (spacedKeyword_ TKIn)
      <*> annoHole (indentedExpr current)

-- | Parse a single LET binding whose name appears on the same line as the LET keyword,
-- while relaxing the indentation requirement for the RHS expression to be relative to
-- the LET keyword (instead of the binding name). This is intentionally constrained:
-- it only applies when the LET contains exactly one binding (enforced by the caller,
-- which expects IN immediately after parsing this binding).
singleInlineLetDeclRelaxed :: Pos -> Int -> Parser [LocalDecl Name]
singleInlineLetDeclRelaxed letIndent letLine = do
  nextTok <- lookAhead anySingle
  guard (nextTok.range.start.line == letLine)
  bindingIndent <- Lexer.indentLevel
  decl <- attachAnno $
    LocalDecide emptyAnno <$> annoHole (letDecideWithExprIndent bindingIndent letIndent)
  -- Constraint: only apply this relaxation when the LET has exactly one binding.
  -- If another binding starts instead of IN, this alternative must fail so that
  -- we fall back to the regular multi-binding LET parser.
  void $ lookAhead (spacedKeyword_ TKIn)
  pure [decl]

withTypeSig :: (TypeSig Name -> Parser (d Name)) -> Parser (d Name)
withTypeSig p = do
  sig <- typeSig
  p sig

directive :: Parser (Directive Name)
directive = do
  -- The column of the directive's first token. An #ASSERT REFUSED's BECAUSE
  -- on a line of its own is measured against it ('assertRefusedReason').
  current <- Lexer.indentLevel
  attachAnno $
    choice
      -- Use singleLineExpr for simple directives to make them line-oriented.
      -- Continuation to next line requires '# ' prefix (like C preprocessor).
      [ LazyEval emptyAnno
          <$ annoLexeme (spacedToken_ (TDirectives TLazyEvalDirective))
          <*> annoHole singleLineExpr
      , LazyEvalTrace emptyAnno
          <$ annoLexeme (spacedToken_ (TDirectives TLazyEvalTraceDirective))
          <*> annoHole singleLineExpr
      , Check emptyAnno
          <$ annoLexeme (spacedToken_ (TDirectives TCheckDirective))
          <*> annoHole singleLineExpr
      , Contract emptyAnno
          <$ annoLexeme (spacedToken_ (TDirectives TContractDirective))
          <*> annoHole singleLineExpr
          <* optional (annoLexeme (spacedKeyword_ TKStarting))
          <* annoLexeme (spacedKeyword_ TKAt)
          <*> annoHole singleLineExpr
          <* annoLexeme (spacedKeyword_ TKWith)
          <*> contractEvents
      -- #ASSERT REFUSED e [BECAUSE "message"].  'tryParser' is load-bearing:
      -- this alternative consumes the #ASSERT token before it can discover
      -- there is no REFUSED, and without backtracking the plain #ASSERT
      -- alternative below would never be reached.
      --
      -- The BECAUSE payload is a LITERAL ('lit'), matching 'refuse' -- REFUSE's
      -- own message is a literal for the same reason, and the two must agree.
      -- The directive's job is to pin a refusal's reason, and the comparison is
      -- decided statically in 'evalDirective' without evaluating the payload; a
      -- payload the evaluator cannot read statically would silently degrade to
      -- "no constraint", i.e. an assertion that holds for ANY refusal reason.
      -- So a non-literal payload is a parse error, not a vacuous success, and
      -- so is a BECAUSE that a BREACH in the expression would take as its own
      -- ('assertRefusedSubject'): the directive would then name no reason.
      , tryParser $
          AssertRefused emptyAnno
          <$ annoLexeme (spacedToken_ (TDirectives TAssertDirective))
          <* annoLexeme (spacedKeyword_ TKRefused)
          <*> annoHole assertRefusedSubject
          <*> optionalWithHole (assertRefusedReason current)
      , Assert emptyAnno
          <$ annoLexeme (spacedToken_ (TDirectives TAssertDirective))
          <*> annoHole singleLineExpr
      ]

-- | The events of a @#TRACE@, each starting a line ('blockElement'), so that
-- a line that starts where they do is the next event: in
-- @WAITUNTIL 17@ above a @PARTY@ line, the @PARTY@ line is no input.
contractEvents :: AnnoParser [Expr Name]
contractEvents = annoHole $ lmany \ col -> waitUntilEvent col <|> blockElement col (mkPos 1)

-- | @WAITUNTIL time@ as an event of a @#TRACE@, given the column where the
-- events start. The time is any expression, as the one after the @AT@ of an
-- event is: @WAITUNTIL Day (Sep 6 2026)@, @WAITUNTIL start PLUS 5@.
--
-- @WAITUNTIL@ is a function, not a keyword, and is applied like any other
-- everywhere else. Here the line is an event, and no operator makes an event,
-- so nothing after it can belong to anything but the time. With @OF@, or with
-- nothing after it that belongs to this event, it is left to 'blockElement'.
waitUntilEvent :: Pos -> Parser (Expr Name)
waitUntilEvent col =
  attachAnno $
    App emptyAnno
      <$> annoHole (try (hidden waitUntilWord <* lookAhead timeFollows))
      <*> annoHole ((: []) <$> blockElement col (mkPos 1))
  where
    waitUntilWord = do
      line <- currentLine
      n <- name
      guard (rawName n == NormalName "WAITUNTIL")
      tok <- lookAhead anySingle
      let here = tok.range.start
      guard (here.line == unPos line || here.column > unPos col)
      pure n
    timeFollows = notFollowedBy (plainToken (TKeywords TKOf))

-- | The expression of an @#ASSERT REFUSED@.
--
-- A BECAUSE inside it can only be a BREACH's ('breach' reads one, and reads
-- it greedily), and outside parentheses it reads as the directive's own: in
-- @#ASSERT REFUSED IF c THEN REFUSE "a" ELSE BREACH BECAUSE "b"@ the reason
-- "b" goes to the BREACH, the directive names no reason, and it holds for a
-- refusal with any reason. So a BECAUSE outside every pair of parentheses in
-- the expression is an error, at that BECAUSE.
--
-- The error is registered rather than raised, so that it is the directive's
-- one error: a failure here would be caught by the 'tryParser' around the
-- directive, and the line read again as a plain #ASSERT.
assertRefusedSubject :: Parser (Expr Name)
assertRefusedSubject = do
  start <- getOffset
  (toks, e) <- match singleLineExpr
  for_ (unbracketedBecause toks) \ i ->
    registerParseError $ FancyError (start + i) $ Set.singleton $ ErrorFail $ Text.unpack $ Text.unlines
      [ "This BECAUSE belongs to the BREACH before it, and not to the #ASSERT REFUSED."
      , "Inside an #ASSERT REFUSED, write a BREACH that has a BECAUSE in parentheses:"
      , ""
      , "  #ASSERT REFUSED (... BREACH BECAUSE \"...\")"
      , ""
      , "To name the reason the refusal must give, put the expression in parentheses, and the BECAUSE after them:"
      , ""
      , "  #ASSERT REFUSED (... BREACH) BECAUSE \"...\""
      ]
  pure e
 where
  -- the position, among the tokens, of the first BECAUSE outside every pair
  -- of parentheses
  unbracketedBecause :: [PosToken] -> Maybe Int
  unbracketedBecause = go (0 :: Int) 0
   where
    go _ _ [] = Nothing
    go depth i (t : ts) = case t.payload of
      TSymbols TPOpen                     -> go (depth + 1) (i + 1) ts
      TSymbols TPClose                    -> go (depth - 1) (i + 1) ts
      TKeywords TKBecause | depth <= 0    -> Just i
      _                                   -> go depth (i + 1) ts

-- | The BECAUSE clause of an @#ASSERT REFUSED@, given the column of the
-- directive's first token.
--
-- A BECAUSE on the directive's own line is always to the right of it. One
-- that starts a line of its own continues the directive only when it starts
-- at a column further right than the directive's. Columns are counted as
-- everywhere in L4's layout, one for each character but two for a wide one,
-- and the service's text filter counts one for each whitespace character when
-- it keeps a directive's lines together, so the two agree on whether a line
-- is indented further than the directive, but for an indentation that holds
-- a wide character. A BECAUSE further left is an error, at the BECAUSE,
-- registered so that it is the directive's one error.
assertRefusedReason :: Pos -> AnnoParser (Expr Name)
assertRefusedReason current = wrapAnnoParser $ do
  off <- getOffset
  col <- Lexer.indentLevel
  r <- unwrapAnnoParser (annoLexeme (spacedKeyword_ TKBecause) *> annoHole (lit <?> "String Literal"))
  when (col <= current) $
    registerParseError $ FancyError off $ Set.singleton $ ErrorFail $ Text.unpack $ Text.unlines
      [ "A BECAUSE that starts a line belongs to the #ASSERT REFUSED above it only when it is indented further than the #ASSERT."
      , "Indent this line, or move the BECAUSE onto the line of the #ASSERT."
      ]
  pure r

import' :: Parser (Import Name)
import' =
  attachAnno $
    MkImport emptyAnno
      <$  annoLexeme (spacedKeyword_ TKImport)
      <*> annoHole name
      <*> pure Nothing

-- | Parse @TIMEZONE IS <expr>@
-- TIMEZONE is not a keyword — it's matched as an identifier so it can
-- also be used as a builtin name in expressions.
--
-- The TIMEZONE and IS tokens are captured into the node's 'Anno' (via
-- 'annoLexeme') rather than skipped with '*>', so exactprint reproduces the
-- @TIMEZONE IS <expr>@ source instead of emitting just the bare expression.
timezone' :: Parser (TopDecl Name)
timezone' =
  attachAnno $
    Timezone emptyAnno
      <$  annoLexeme (spacedToken_ (TIdentifiers (TIdentifier "TIMEZONE")))
      <*  annoLexeme (spacedKeyword_ TKIs)
      <*> annoHole expr

assume :: TypeSig Name -> Parser (Assume Name)
assume sig = do
  current <- Lexer.indentLevel
  attachAnno $
    MkAssume emptyAnno
      <$> annoHole (pure sig)
      <*  annoLexeme (spacedKeyword_ TKAssume)
      <*> annoHole appForm
      <*> optionalHole (annoLexeme (spacedKeyword_ TKIs) *> {- optional article *> -} annoHole (indented type' current))
      <*> optionalHole (annoLexeme (spacedKeyword_ TKTypically) *> annoHole atomicExpr')

declare :: TypeSig Name -> Parser (Declare Name)
declare sig =
  attachAnno $
    MkDeclare emptyAnno
      <$> annoHole (pure sig)
      <*  annoLexeme (spacedKeyword_ TKDeclare)
      <*> annoHole appForm
      <*> annoHole typeDecl

typeDecl :: Parser (TypeDecl Name)
typeDecl =
  recordDecl <|> enumOrSynonymDecl <|> opaqueDecl

-- | A bodiless @DECLARE T@: an opaque nominal type ('OpaqueDecl'). Tried
-- LAST, so any body that is present wins, and it consumes no input: a
-- @DECLARE@ whose body is missing or malformed therefore parses as opaque
-- and the next token is judged as the start of the following declaration
-- (megaparsec keeps the @HAS@\/@IS@ hints, so the error still lists them).
-- The node's 'Anno' is empty — the same shape a 'TypeSig' with no @GIVEN@
-- already has — which both printers render as nothing.
opaqueDecl :: Parser (TypeDecl Name)
opaqueDecl =
  attachAnno $ pure (OpaqueDecl emptyAnno)

recordDecl :: Parser (TypeDecl Name)
recordDecl =
  attachAnno $
    RecordDecl emptyAnno
      <$> annoHole (pure Nothing)
      <*> recordDecl' (const (spacedSymbol_ TComma))

-- | @HAS@ and the fields of a record or of a constructor. The argument parses
-- the comma between two fields, which the two read differently (see
-- 'conFieldComma'); it is given the column of the first field.
recordDecl' :: (Pos -> Parser (Lexeme PosToken)) -> AnnoParser [TypedName Name]
recordDecl' comma =
     annoLexeme (spacedKeyword_ TKHas)
  *> annoHole (Lexer.indentLevel >>= \fieldCol -> lsepBy (const reqParam) (comma fieldCol))

-- | The comma between two of a constructor's fields,
-- @Rect HAS w IS A NUMBER, h IS A NUMBER@. The arguments are the column of the
-- constructor's name and the column of its first field.
--
-- A field name is always followed by @IS@ (or @:@), and a constructor never
-- is, so here a comma counts as a field separator when a name and @IS@
-- follow it. Any other comma is left where it is, for the list of
-- constructors: in @DECLARE Shape IS ONE OF Dot, Rect HAS w IS A NUMBER,
-- Circle@ it separates @Rect@ from @Circle@. Consuming it made @Circle@ a
-- field name and failed at the next token with "expecting IS", so a
-- constructor with fields could only come last on its line
-- (smucclaw/l4-ide#1045). 'try' puts the comma back when no field follows it.
--
-- One layout rule widens this. A comma followed by a name that starts a LATER
-- line, in the column of the constructor's first field, separates two fields
-- whether or not @IS@ follows it. A name lined up under the fields is meant as
-- a field, so a missing @IS@ there is still reported, at the next token, as it
-- was before the look-ahead:
--
-- > Rect HAS w IS A NUMBER,
-- >          h NUMBER      -- error at NUMBER
--
-- The same rule reads a constructor written under the first field of the one
-- above it as a field, so that is an error too, as it was before the
-- look-ahead.
--
-- The rule is off unless the first field starts to the right of the
-- constructor's name ('fieldCol' greater than 'conCol'). When the first field
-- starts in the constructor's own column, or to the left of it, a name in its
-- column is as likely the next constructor as a field, so the look-ahead
-- decides alone:
--
-- > Post HAS
-- > height IS A NUMBER,
-- > Rail
--
-- declares the constructor @Rail@. The same three lines without the comma are
-- an error, because 'lsepBy' reads @Rail@ as a second field of @Post@ and asks
-- it for @IS@. In the lined layout, with the first field to the right of the
-- name, the comma changes nothing.
--
-- The price is paid wherever the rule does not apply. Written without @IS@, a
-- later field is no longer asked for one, on ONE line, on a later line that is
-- not in the column of the first field, and wherever the first field is not to
-- the right of the name: @Rect HAS w IS A NUMBER, h@ declares a constructor
-- @h@, and so do a bare @h@ one column right of @w@ on a later line, then
-- @Circle@. In @Rect HAS w IS A NUMBER, h NUMBER@ the error is still at
-- @NUMBER@, but @IS@ is gone from its list of expected tokens.
--
-- A record's fields keep the plain comma. No list surrounds them, so there is
-- nothing to leave a comma for, and consuming it keeps the parse error on the
-- field that is wrong: in @DECLARE R HAS a IS A NUMBER, b A NUMBER@ the error
-- is at the @A@ after @b@, where @IS@ is missing, and not at the comma.
conFieldComma :: Pos -> Pos -> Parser (Lexeme PosToken)
conFieldComma conCol fieldCol = try do
  commaLine <- sourceLine <$> getSourcePos
  comma <- spacedSymbol_ TComma
  next <- getSourcePos
  let lined = fieldCol > conCol && sourceLine next > commaLine && sourceColumn next == fieldCol
  void $ lookAhead $ if lined then void name else name *> void separator
  pure comma

enumOrSynonymDecl :: Parser (TypeDecl Name)
enumOrSynonymDecl =
  attachAnno $
       annoLexeme (spacedKeyword_ TKIs)
    *> (enumDecl <|> synonymDecl)

separator :: Parser (Lexeme PosToken)
separator = spacedKeyword_ TKIs <|> hidden (spacedSymbol_ TColon)

enumDecl :: AnnoParser (TypeDecl Name)
enumDecl =
  EnumDecl emptyAnno
    <$  annoLexeme (spacedKeyword_ TKOne)
    <*  annoLexeme (spacedKeyword_ TKOf)
    <*> annoHole (lsepBy (const conDecl) (spacedSymbol_ TComma))

synonymDecl :: AnnoParser (TypeDecl Name)
synonymDecl =
  SynonymDecl emptyAnno
    <$> annoHole type'

conDecl :: Parser (ConDecl Name)
conDecl = do
  conCol <- Lexer.indentLevel
  attachAnno $
    MkConDecl emptyAnno
      <$> annoHole name
      <*> option [] (recordDecl' (conFieldComma conCol))

decide :: TypeSig Name -> Parser (Decide Name)
decide sig = do
  current <- Lexer.indentLevel
  decideKW current <|> meansKW current
  where
    decideKW current =
      attachAnno $
        MkDecide emptyAnno
          <$> annoHole (pure sig)
          <*  annoLexeme (spacedKeyword_ TKDecide)
          <*> annoHole appForm
          <*  annoLexeme (spacedKeyword_ TKIs <|> spacedKeyword_ TKIf)
          <*> annoHole (clauseBody current)

    meansKW current =
      attachAnno $
        MkDecide emptyAnno
          <$> annoHole (pure sig)
          <*> annoHole appForm
          <*  annoLexeme (spacedKeyword_ TKMeans)
          <*> annoHole (clauseBody current)

-- ----------------------------------------------------------------------------
-- Pattern matching in function definitions (Phase 1)
--
-- Haskell-style multi-clause function definitions with literal and constructor
-- patterns on the DECIDE/MEANS left-hand side, desugared here (in the parser) to
-- the existing CONSIDER/WHEN machinery. See
-- specs/done/PATTERN-MATCHING-SPEC.md, "Approach 1: Desugar to CONSIDER/WHEN".
--
-- Note: the anonymous wildcard @_@ from the spec is not currently accepted by
-- the lexer; per the spec's own guidance, an ignored argument reuses its GIVEN
-- name instead (which desugars to nothing).
--
-- Example:
--
-- > GIVEN n IS A NUMBER
-- > GIVETH A NUMBER
-- > DECIDE factorial 0 IS 1
-- > DECIDE factorial n IS n * factorial (n - 1)
--
-- is lowered to a single 'MkDecide' whose body is:
--
-- > CONSIDER n
-- > WHEN 0 THEN 1
-- > OTHERWISE n * factorial (n - 1)
--
-- The clauses share a single GIVEN/GIVETH signature (as in Haskell, the type
-- signature precedes the clauses), so an entire pattern-matching function is
-- one 'TopDecl'.
-- ----------------------------------------------------------------------------

-- | A single parsed clause of a (potentially) multi-clause pattern-matching
-- function. This is an internal parser artifact only; it never enters the AST.
-- (Positional rather than record fields because this module uses
-- @NoFieldSelectors@.)
data PMClause = PMClause Name [Pattern Name] (Maybe (Aka Name)) (Expr Name)

pmHead :: PMClause -> Name
pmHead (PMClause h _ _ _) = h

pmPats :: PMClause -> [Pattern Name]
pmPats (PMClause _ ps _ _) = ps

pmAka :: PMClause -> Maybe (Aka Name)
pmAka (PMClause _ _ ak _) = ak

pmBody :: PMClause -> Expr Name
pmBody (PMClause _ _ _ b) = b

-- | Parse a group of one-or-more DECIDE/MEANS clauses that share a head name
-- and arity (and the enclosing GIVEN/GIVETH signature), and lower them to a
-- single 'MkDecide'. Fails (so the caller falls back to the ordinary 'decide'
-- parser) unless at least one clause carries a /distinguishable/ pattern (a
-- literal, an applied constructor, a cons, or an EXACTLY expression), or the
-- run has two clauses or more whose bare names differ in some column. This
-- keeps ordinary single-clause definitions (including mixfix and @OF@ forms) on
-- the existing code path; a run of the second kind that turns out to be
-- overloads is separated again by the checker ('L4.TypeCheck.separateOverloads').
decidePatternMatch :: TypeSig Name -> Parser (Decide Name)
decidePatternMatch sig = do
  clauseCol <- Lexer.indentLevel
  -- A clause of a run already turned down below starts no group either, so
  -- fail at once, with the error the run failed with (see 'turnDownRun').
  start <- getOffset
  turnedDown <- runTurnedDown start
  for_ turnedDown parseError
  recordRunFailure $ do
    -- Capture the raw token span of the whole clause group. The clauses are
    -- fused into a single CONSIDER tree below (whose synthetic nodes carry no
    -- source tokens), so exactprint cannot reproduce the multi-clause source
    -- structurally. Instead we store these verbatim tokens as one visible CSN on
    -- the resulting Decide's annotation, and drop the hole for the fused body, so
    -- @l4 format@ round-trips the source (see 'desugarPatternClauses').
    (rawToks, (firstClause, rest, restStarts)) <- match $ do
      firstClause <- pmClause clauseCol
      let firstHead  = pmHead firstClause
          firstArity = length (pmPats firstClause)
      rest <- many (try (withIndent EQ clauseCol (\ _ -> (,) <$> getOffset <*> sameHeadClause clauseCol firstHead firstArity)))
      pure (firstClause, map snd rest, map fst rest)
    let clauses = firstClause : rest
    -- Treat this as pattern matching when either:
    --
    --  * at least one clause carries a clearly /distinguishable/ pattern (a
    --    literal, an applied constructor, a cons, or an EXACTLY expression); or
    --
    --  * it is a genuine multi-clause group (>= 2 clauses) discriminated only by
    --    differing nullary columns, e.g. @DECIDE f TRUE IS 1 / DECIDE f FALSE IS
    --    0@ or an enum decision table. A bare @PatApp n []@ is ambiguous at parse
    --    time between a variable and a nullary constructor (@TRUE@ / @EMPTY@), so
    --    we require >= 2 clauses AND at least one column whose bare names actually
    --    differ across the group before committing.
    --
    -- The second kind can gather overloads: @show n MEANS n + 1@ followed by
    -- @show b MEANS b AND TRUE@ is two definitions told apart by their types,
    -- and its bare names differ too. Which it is depends on whether any of the
    -- names is a constructor, which only resolving them tells, so the checker
    -- turns such a group back into the separate definitions it is made of when
    -- none is ('L4.TypeCheck.separateOverloads'). Overloads that each carry their
    -- own GIVEN/GIVETH signature (such as the two @`is leap year`@ overloads in
    -- daydate.l4) are never gathered here: an intervening GIVEN makes
    -- 'sameHeadClause' fail. A lone bare-name clause still falls through to the
    -- ordinary 'decide' path.
    let isGroup = any clauseIsPatternMatching clauses || nullaryOnlyDiscriminatingGroup clauses
    unless isGroup $ turnDownRun (start : restStarts)
    guard isGroup
    -- A group is made of clauses written with the rule's name first. A clause
    -- written in the form of a mixfix rule is none, and is told so here,
    -- where the run is read once and in full ('mixfixFormClause'). The error
    -- is registered rather than raised, so that the group still parses and
    -- the one error is the file's only error: a failure here would be caught
    -- by the 'try' in 'topdecl', and the run read again as definitions.
    for_ (mixfixFormClause (givenTermNames sig) (zip (start : restStarts) clauses)) \ (off, msg) ->
      registerParseError (FancyError off (Set.singleton (ErrorFail (Text.unpack msg))))
    pure (desugarPatternClauses sig rawToks firstClause rest)
  where
    sameHeadClause clauseCol h ar = do
      c <- pmClause clauseCol
      guard (rawName (pmHead c) == rawName h && length (pmPats c) == ar)
      pure c
    clauseIsPatternMatching c = any isDistinguishablePat (pmPats c)
    -- A >= 2-clause group in which every argument column is a bare name and at
    -- least one column's bare names differ across clauses (the hallmark of
    -- discrimination by nullary constructors / booleans / enums).
    nullaryOnlyDiscriminatingGroup cs =
         length cs >= 2
      && all (all isBareNullaryPat . pmPats) cs
      && any columnDiffers (List.transpose (map pmPats cs))
    isBareNullaryPat (PatApp _ _ []) = True
    isBareNullaryPat _               = False
    columnDiffers col =
      length (List.nub [ rawName n | PatApp _ n [] <- col ]) > 1

-- | A clause is @head patterns MEANS body@ (or @DECIDE head patterns IS body@),
-- with the rule's name as its head. A mixfix rule is written the other way
-- about, with a word between its inputs: @c `costs` n MEANS n@. It is one
-- definition, found by its words wherever it is called (@Red `costs` 0@), and
-- has no clauses. A line written in its form for one case of it,
-- @Red `costs` 0 MEANS 1@, was read as a rule named @Red@ with the patterns
-- @costs@ and @0@: the file checked, and @Red `costs` 0@ went on giving the
-- one definition's answer, 0, where the line meant 1 (found by the pre-review
-- of legalese\/l4-ide#545, 2026-10-13). What the drafter meant is plain from
-- the line, so it is refused, once, at its first token.
--
-- The parser sees one sign of the form: the head is one of the group's own
-- GIVEN inputs, followed by a word that is none. A definition whose head is
-- also one of its inputs is already refused, written any way ("the defined
-- term and all its inputs must have distinct names"), so this refuses nothing
-- that was accepted. The other sign, a line written as a mixfix rule in scope
-- is written, needs the rules in scope, and the type checker looks for it
-- ('L4.TypeCheck.definitionsInMixfixForm').
--
-- Returns the first such clause, with the offset it starts at.
mixfixFormClause :: [Name] -> [(Int, PMClause)] -> Maybe (Int, Text)
mixfixFormClause inputs = listToMaybe . mapMaybe check
  where
    inputNames = map rawName inputs
    check (off, c) = (,) off <$> afterInput c

    afterInput c = case pmPats c of
      PatApp _ kw [] : _
        | rawName (pmHead c) `elem` inputNames
        , rawName kw `notElem` inputNames ->
            let word = "`" <> rawNameToText (rawName kw) <> "`"
            in Just $ mixfixFormMessage
                 (Text.unwords
                    [ "This clause begins with", rawNameToText (rawName (pmHead c)) <> ", an input of the GIVEN, and then the word"
                    , word <> ". That is how a rule with a word between its inputs is written:" ])
                 (Text.unwords [rawNameToText (rawName (pmHead c)), word, "..."])
      _ -> Nothing

-- | What 'mixfixFormClause' tells the drafter: how the line is written, the
-- rule it is written like, and the two ways to write what the line was for.
mixfixFormMessage :: Text -> Text -> Text
mixfixFormMessage lead shape = Text.unlines
  [ lead
  , ""
  , "  " <> shape
  , ""
  , "A rule written that way is one definition, so it cannot be split into clauses."
  , "Write it once and tell the cases apart inside it with CONSIDER, or write the clauses with a name of their own first, one pattern for each input, as in DECIDE price Red 0 IS ..."
  ]


-- | Record that the clauses starting at these positions start no clause group.
--
-- 'topdecl' tries 'decidePatternMatch' at every definition. When it turns a
-- run of same-headed clauses down, it has read them all, and each of them is
-- then parsed as a definition of its own, where 'decidePatternMatch' is tried
-- again and would read the rest of the run again: a run of @n@ clauses was
-- read about @n * n / 2@ times, so a file of 4,000 lines @f x MEANS i@ took
-- minutes to check. Every suffix of a run turned down is turned down too: no
-- clause in it has a distinguishable pattern, and either it has one clause or
-- no column of it holds two different names, and both stay true of every
-- suffix. So the positions of its clauses are recorded below megaparsec,
-- where backtracking does not undo them (as 'memoGroup' does), and
-- 'decidePatternMatch' fails at once at any of them.
--
-- It fails there with the error the run itself failed with
-- ('recordRunFailure'): reading the rest of the run from any of its clauses
-- fails at the same place, the run's end, in the same way, so the error a
-- file reports is the same whether the run is read again or not. The
-- positions wait in 'turnedDownRun' until the attempt fails, which it does at
-- once, and are then recorded with its error.
--
-- Like 'memoGroup', this is off when 'memoiseGroups' is, so that jl4-test's
-- "parser memo changes nothing" check covers it too.
turnDownRun :: [Int] -> Parser ()
turnDownRun starts = do
  memo <- asks (.memoiseGroups)
  when memo $
    lift (lift (lift (modify' (over #turnedDownRun (starts <>)))))

-- | The error a run turned down at this position failed with
-- ('turnDownRun'), if there is one.
runTurnedDown :: Int -> Parser (Maybe (ParseError TokenStream ParseFailure))
runTurnedDown start = do
  memo <- asks (.memoiseGroups)
  if memo
    then lift (lift (lift (gets (IntMap.lookup start . view #notClauseGroups))))
    else pure Nothing

-- | Run an attempt at a clause group, and when it fails having turned a run
-- down ('turnDownRun'), record the error it failed with at every clause of
-- that run. The error is the one handed on to what follows, hints included,
-- so failing with it again is failing as the attempt did.
--
-- Every definition is tried as a clause group, and every definition that is
-- not one fails here, so recording costs only the run just turned down, and
-- nothing when there is none: a file of @n@ definitions with @n@ different
-- names fails here @n@ times.
recordRunFailure :: Parser a -> Parser a
recordRunFailure p =
  ReaderT \ env -> StateT \ st -> Megaparsec.ParsecT \ s cok cerr eok eerr ->
    let record e = do
          run <- gets (view #turnedDownRun)
          unless (null run) $
            modify' (over #notClauseGroups (IntMap.union (IntMap.fromList [ (o, e) | o <- run ])) . set #turnedDownRun [])
    in Megaparsec.unParser (runStateT (runReaderT p env) st) s cok
         (\ e s' -> record e >> cerr e s')
         eok
         (\ e s' -> record e >> eerr e s')

-- | Parse a single clause, in either the @DECIDE head pats IS body@ form or the
-- @head pats MEANS body@ form. Argument patterns are parsed with
-- 'atomicPattern', so applied constructors must be parenthesised (as in
-- Haskell), e.g. @(JUST n)@ or @(x FOLLOWED BY xs)@.
pmClause :: Pos -> Parser PMClause
pmClause clauseCol =
      pmDecideForm
  <|> pmMeansForm
  where
    pmArgs = many (indented atomicPattern clauseCol)
    pmDecideForm = do
      _  <- spacedKeyword_ TKDecide
      hd <- name
      ps <- pmArgs
      ak <- optional aka
      _  <- spacedKeyword_ TKIs <|> spacedKeyword_ TKIf
      b  <- clauseBody clauseCol
      pure (PMClause hd ps ak b)
    pmMeansForm = do
      hd <- name
      ps <- pmArgs
      ak <- optional aka
      _  <- spacedKeyword_ TKMeans
      b  <- clauseBody clauseCol
      pure (PMClause hd ps ak b)

-- | The body of a @DECIDE@ or @MEANS@ clause that starts in column @col@,
-- parsed at most once per position ('memoGroupAt'). Every definition is read
-- first as a clause ('pmClause', for 'decidePatternMatch') and, unless it
-- starts a clause group, again as an ordinary definition ('decide'); both
-- readings parse the same body at the same position with the same column,
-- so the second replays the first instead of parsing the body again.
--
-- The body's 'clauseCtx' is @'topClauseCtx' col@, keeping only the enclosing
-- 'standAside' (a @WHERE@ inside a @RECORD@'s value is still inside it), set
-- inside the memo so the memoised parser depends on nothing but the position,
-- @col@ and the two flags in its key: the outermost rule of a definition
-- takes any @HENCE@ or @LEST@ written right of the definition.
clauseBody :: Pos -> Parser (Expr Name)
clauseBody col = do
  outer <- asks (.clauseCtx)
  let outerAside = outer.standAside
      -- Inside a rule's body, that rule is still open and may take a HENCE
      -- or LEST written after the definition (smucclaw/l4-ide#1074, F3).
      inRule = outer.ruleOutside || isJust outer.nestedIn
  memoGroupAt (4 * unPos col + 2 * fromEnum inRule + fromEnum outerAside) #clauseBodies
    (local (\ e -> e { clauseCtx = (topClauseCtx col) { standAside = outerAside, ruleOutside = inRule } }) (indentedExpr col))

-- | Extract the term (value) parameter names from a GIVEN signature, skipping
-- type parameters (@x IS A TYPE@). These are used as the CONSIDER scrutinees.
givenTermNames :: TypeSig Name -> [Name]
givenTermNames = map fst . givenTermParams

-- | The term parameters of a GIVEN signature, each with whether it declares
-- a type.
givenTermParams :: TypeSig Name -> [(Name, Bool)]
givenTermParams (MkTypeSig _ (MkGivenSig _ otns) _) =
  [ (n, isJust mt) | MkOptionallyTypedName _ n mt _ <- otns, notTypeParam mt ]
  where
    notTypeParam (Just (Type _)) = False
    notTypeParam _               = True

-- | Lower a non-empty list of same-head clauses to a single 'MkDecide' whose
-- body is a (possibly nested) CONSIDER. Clauses are tried top-to-bottom,
-- first match wins (Haskell semantics). If no clause matches at runtime, the
-- generated CONSIDER falls through with no OTHERWISE, which the evaluator turns
-- into a 'NonExhaustivePatterns' error (Haskell's non-exhaustive-match error).
desugarPatternClauses :: TypeSig Name -> [PosToken] -> PMClause -> [PMClause] -> Decide Name
desugarPatternClauses sig rawToks firstC restCs =
  MkDecide decideAnno sig theAppForm body
  where
    clauses  = firstC : restCs
    headName = pmHead firstC
    mAka     = listToMaybe (mapMaybe pmAka clauses)
    arity    = length (pmPats firstC)
    givenNs  = givenTermNames sig
    appFormAnno = mkHoleAnnoFor headName
    usesGivenNames = length givenNs == arity && arity > 0
    -- Whether the GIVEN declares each column's type; a synthesized column
    -- has none.
    typesDeclared
      | usesGivenNames = map snd (givenTermParams sig)
      | otherwise      = replicate arity False
    -- The inputs are the GIVEN's names, written into the definition here at
    -- the GIVEN's own location ('givenInputBinding'), or, when the GIVEN does
    -- not name one input per pattern, names the desugarer makes up.
    (theAppForm, scrutinees)
      | usesGivenNames =
          (MkAppForm appFormAnno headName (map givenInputBinding givenNs) mAka, givenNs)
      | otherwise =
          let synth = [ generatedName ("input " <> Text.pack (show i)) | i <- [1 .. arity] ]
          in (MkAppForm appFormAnno headName synth mAka, synth)
    grp = MkPmGroup { groupHead = rawName headName, clauseCount = length clauses }
    body = matchClauses grp scrutinees typesDeclared clauses
    -- The signature is exact-printed structurally (via its hole); the whole
    -- clause group is reproduced verbatim from the captured raw tokens as a
    -- single visible CSN. We deliberately emit NO holes for 'theAppForm' or the
    -- fused 'body', so exactprint never descends into the synthetic CONSIDER
    -- tree (whose nodes carry no source tokens) — it would otherwise emit
    -- nothing and drop the clause bodies. The resulting annotation still spans
    -- the sig + all clauses, giving the Decide a real, distinct SrcRange for the
    -- type checker's per-function 'FunTypeSig' keying.
    --
    -- The source clause matrix is additionally recorded in the annotation's
    -- 'Extension' ('setPmMatrix'), for the type checker's clause-matrix
    -- exhaustiveness analysis: 'matchClauses' below destroys the per-clause
    -- structure (its synthetic CONSIDERs are rangeless and OTHERWISE-total),
    -- so the analysis must see the matrix as the drafter wrote it. We attach
    -- it for EVERY fused group, n = 1 included, and the checker analyses
    -- every one: the synthetic CONSIDERs are marked ('PmConsider') and never
    -- warn about missing branches themselves. Exactprint is
    -- unaffected: it reads the 'payload' CSNs, never the 'extra' field, and
    -- 'fixAnnoSrcRange' sets only the range.
    decideAnno =
      setPmMatrix matrix (fixAnnoSrcRange (mkHoleAnnoFor sig <> rawTokensAnno rawToks))
    matrix = MkPmMatrix
      { scrutinees = scrutinees
      , synthesizedScrutinees = not usesGivenNames
      , clauses =
          [ MkPmMatrixClause
              { headRange = rangeOf (pmHead c)
              , patterns  = pmPats c
              , clauseHead = pmHead c
              , clauseAka = pmAka c
              , clauseDescs = []
              , clauseNlgs = []
              , bodyRange = rangeOf (pmBody c)
              }
          | c <- clauses
          ]
      , catchAll = List.findIndex (clauseMatchesAnything scrutinees . pmPats) clauses
      }

-- | A name the desugarer makes up, spelled with 'PreDef', which no source can
-- write: a backticked @`input 1`@ is a 'NormalName', and so a different name.
-- Neither direction can capture the other, so a drafter may use any name at
-- all, and the generated code still means what the desugarer wrote. The text
-- is how the name reads wherever it is shown (@l4 render@, a trace).
--
-- The one place it can be captured is a /printed/ module (@l4 batch@, the
-- REPL), which writes it back as source.
generatedName :: Text -> Name
generatedName = MkName emptyAnno . PreDef

-- | The binding of a GIVEN input in the definition of a multi-clause group.
-- The drafter wrote the name once, in the GIVEN, so this copy has the GIVEN's
-- location, to say where the input is defined (a message about it would
-- otherwise call it "predefined"), but none of its tokens, so that nothing
-- prints or highlights it twice. A name's location is read off its anno's
-- elements, so the location is kept as a hole that holds no tokens.
givenInputBinding :: Name -> Name
givenInputBinding n = overAnno (set #payload [mkHoleWithSrcRangeHint (rangeOf n)]) n

-- | How a generated CONSIDER reads the input it tests: by the input's name
-- respelled with 'PreDef' (see 'generatedName'), so that a pattern variable an
-- earlier column binds, which may have the same name, cannot capture it. For a
-- GIVEN input the type checker makes this spelling another name of the input
-- ('L4.TypeCheck.clauseInputSpellings'); a made-up input is already spelled so.
scrutineeRef :: Name -> Expr Name
scrutineeRef s = App emptyAnno (generatedName (nameToText s)) []

-- | Build an annotation whose single visible concrete-syntax node holds the
-- given tokens verbatim (no holes). Used to make a fused pattern-matching
-- 'Decide' exact-print back to its original multi-clause source.
--
-- The last clause's final lexeme also consumed the whitespace, comments and
-- annotations after the group (up to the next definition's first token).
-- They are kept as trailing tokens (a hidden node): exactprint still
-- reproduces them, but they are outside the node's range, so the group's
-- range stops at its last clause and does not run over the next
-- definition's comments, @\@desc@, @\@export@ or @\@nlg@. (An @\@nlg@ the
-- group's range ran over was not the next definition's to take, and went
-- unused or to a node of the group's.)
rawTokensAnno :: [PosToken] -> Anno
rawTokensAnno toks =
  mkSimpleEpaAnno Epa
    { original       = reverse revBody
    , trailingTokens = reverse revTrailing
    , payload        = ()
    , hiddenClusters = []
    }
  where
    (revTrailing, revBody) = span isTrailingTrivia (reverse toks)
    isTrailingTrivia t = isSpaceToken t || isAnnotationToken t

-- | Build a decision list from the clauses. The last clause is compiled without
-- an OTHERWISE fallthrough so that a non-match becomes a runtime
-- non-exhaustive-pattern error.
--
-- To keep the emitted tree /linear/ in (clauses x columns) rather than
-- exponential, we never duplicate the desugaring of the remaining clauses.
-- 'matchOne' references the fall-through in every WHEN and OTHERWISE position,
-- so if we inlined it we would copy the whole clause tail once per
-- distinguishable column, compounding multiplicatively. Instead, at each
-- non-final clause boundary we bind the remaining-clauses expression to a single
-- fresh local (a nullary @LET ... IN@) and let 'matchOne' refer to it by name.
-- The name says which clauses the binding holds (see 'fallthroughName'), and
-- is spelled so that no source can write it ('generatedName'): a clause body
-- naming a definition @`the result of clauses 2 to 3`@ reads that definition,
-- never this binding. Nothing downstream reads the name: the binding and
-- every generated CONSIDER are marked with 'PmSynthetic'.
matchClauses :: PmGroup -> [Name] -> [Bool] -> [PMClause] -> Expr Name
matchClauses grp scrutinees typesDeclared = go 0
  where
    columns = zip3 [1 ..] typesDeclared scrutinees
    go :: Int -> [PMClause] -> Expr Name
    go _ []  = error "L4.Parser.matchClauses: empty clause list (impossible)"
    go _ [c] = matchLast grp columns (pmPats c) (pmBody c)
    go k (c : cs) =
      -- Bind the desugaring of the remaining clauses ONCE, then reference it
      -- by name from every WHEN/OTHERWISE that 'matchOne' emits.
      --
      -- When every column of @c@ matches unconditionally, @c@ always fires and
      -- 'matchOne' returns its body without referencing the fall-through, so
      -- the binding is dead and the remaining clauses never run. It is bound
      -- anyway, marked 'PmUnreachable', so that they are still type-checked
      -- (the checker gives it the group's result type, see
      -- 'L4.TypeCheck.checkClausesLet') and then dropped from the
      -- checked tree, which is therefore the one this function emitted before
      -- it bound them: evaluation and every exporter see no difference. The
      -- checker warns that they are unreachable (from 'PmMatrix' @catchAll@).
      let ftName = fallthroughName grp (k + 2)
          ftExpr = go (k + 1) cs
          tree   = matchOne grp columns (pmPats c) (pmBody c) (Var emptyAnno ftName)
          mark
            | clauseMatchesAnything scrutinees (pmPats c) = PmUnreachable grp
            | otherwise                                   = PmFallthrough grp
      in bindFallthrough mark ftName (clausesSrcAnno cs) ftExpr tree

-- | Does every column of this clause match unconditionally? Then the clause
-- always fires, and no clause after it is ever tried. This must mirror
-- 'matchOne' / 'patAlwaysMatchesAs'.
clauseMatchesAnything :: [Name] -> [Pattern Name] -> Bool
clauseMatchesAnything scrutinees pats = and (zipWith patAlwaysMatchesAs scrutinees pats)

-- | The name of the once-bound fall-through holding the clauses from clause
-- @i@ (counting from 1) to the last: @the result of clauses 2 to 3@, or
-- @the result of clause 3@. It is unique to its nesting level, so no two
-- bindings of one group share a name.
fallthroughName :: PmGroup -> Int -> Name
fallthroughName grp i =
  generatedName $ "the result of " <> case grp.clauseCount of
    n | n == i    -> "clause " <> Text.pack (show n)
      | otherwise -> "clauses " <> Text.pack (show i) <> " to " <> Text.pack (show n)

-- | The source range of the binding of the clauses from the first of @cs@ on:
-- the range of that clause's body. The synthesized fall-through 'MkDecide'
-- needs a present, distinct src range because the type checker keys each
-- function's 'FunTypeSig' by its Decide annotation's range (see
-- 'scanFunSigDecide' / 'inferDecide'). Each level's first clause is a
-- different clause, so these ranges are non-empty and mutually distinct.
--
-- Only the body, never more: anything that looks nodes up by position (hover,
-- go-to-definition) finds this binding wherever its range reaches and no
-- written node is closer. An earlier range, the hull of all the bodies, also
-- covered the heads and patterns of the clauses between them, and hover on a
-- pattern there answered with the type of the binding.
-- Note: @cs@ is always non-empty here (the singleton clause list is handled by
-- the @[c]@ case of 'matchClauses', so a fall-through is only bound when at least
-- one further clause remains).
clausesSrcAnno :: [PMClause] -> Anno
clausesSrcAnno []      = emptyAnno
clausesSrcAnno (c : _) = fixAnnoSrcRange (mkHoleAnnoFor (pmBody c))

-- | Bind @ftExpr@ to @ftName@ via a nullary @LET ... IN@, so the fall-through is
-- emitted exactly once and referenced by name from the CONSIDER tree. Evaluates
-- identically to inlining @ftExpr@ at each reference (it is a pure, argument-less
-- binding), but keeps the emitted AST linear. @ftAnno@ supplies the Decide's
-- source range (see 'clausesSrcAnno').
bindFallthrough :: PmSynthetic -> Name -> Anno -> Expr Name -> Expr Name -> Expr Name
bindFallthrough mark ftName ftAnno ftExpr body =
  -- The LET carries the binding's mark too, so that the checker, which cannot
  -- give a node with no range a type (and this one has none, see
  -- 'clausesSrcAnno'), still records the group's result type on it.
  LetIn (setPmSynthetic mark emptyAnno)
    [ LocalDecide emptyAnno
        (MkDecide (setPmSynthetic mark ftAnno) emptyTypeSig (MkAppForm emptyAnno ftName [] Nothing) ftExpr)
    ]
    body
  where
    emptyTypeSig = MkTypeSig emptyAnno (MkGivenSig emptyAnno []) Nothing

-- | A CONSIDER the desugarer generates to test the input in column @col@.
generatedConsider :: PmGroup -> (Int, Bool, Name) -> [Branch Name] -> Expr Name
generatedConsider grp (col, declared, s) =
  Consider (setPmSynthetic (PmConsider grp col declared) emptyAnno) (scrutineeRef s)

-- | Compile one non-final clause: match every column against its scrutinee; on
-- any mismatch, fall through to @ft@ (the desugaring of the remaining clauses).
matchOne :: PmGroup -> [(Int, Bool, Name)] -> [Pattern Name] -> Expr Name -> Expr Name -> Expr Name
matchOne _   _                  []       body _  = body
matchOne grp (c@(_, _, s) : ss) (p : ps) body ft
  -- A variable pattern that reuses the scrutinee's name (as the spec mandates),
  -- or the anonymous wildcard, always matches and needs no (re)binding.
  | patAlwaysMatchesAs s p = matchOne grp ss ps body ft
  -- Everything else gets a WHEN plus an OTHERWISE fall-through. We must emit the
  -- OTHERWISE even for a bare @PatApp n []@ because, at desugar time (pre
  -- scope-check), we cannot tell a fresh variable (always matches) from a
  -- nullary constructor such as @TRUE@ / @EMPTY@ / @NOTHING@ (can fail). Emitting
  -- the fall-through is correct for both: a variable simply leaves it dead.
  | otherwise =
      generatedConsider grp c
        [ MkBranch emptyAnno (When emptyAnno p) (matchOne grp ss ps body ft)
        , MkBranch emptyAnno (Otherwise emptyAnno) ft
        ]
matchOne _   []                 (_ : _)  body _  = body -- more patterns than scrutinees: ignore extras

-- | Compile the final clause without an OTHERWISE branch (so a non-match is a
-- runtime non-exhaustive error, matching Haskell semantics).
matchLast :: PmGroup -> [(Int, Bool, Name)] -> [Pattern Name] -> Expr Name -> Expr Name
matchLast _   _                  []       body = body
matchLast grp (c@(_, _, s) : ss) (p : ps) body
  | patAlwaysMatchesAs s p = matchLast grp ss ps body
  | otherwise =
      generatedConsider grp c
        [ MkBranch emptyAnno (When emptyAnno p) (matchLast grp ss ps body) ]
matchLast _   []                 (_ : _)  body = body -- more patterns than scrutinees: ignore extras


appForm :: Parser (AppForm Name)
appForm = do
  current <- Lexer.indentLevel
  attachAnno $
    MkAppForm emptyAnno
      <$> annoHole name
      <*> (   annoLexeme (spacedKeyword_ TKOf) *> annoHole (lsepBy1 (const name) (spacedSymbol_ TComma))
          <|> annoHole (lmany (const (indented name current)))
          )
      <*> annoHole (optional aka)

aka :: Parser (Aka Name)
aka =
  attachAnno $
    MkAka emptyAnno
      <$  annoLexeme (spacedKeyword_ TKAka)
      <*> annoHole (lsepBy (const name) (spacedSymbol_ TComma))

typeSig :: Parser (TypeSig Name)
typeSig =
  attachAnno $
    MkTypeSig emptyAnno
      <$> annoHole (option (MkGivenSig emptyAnno []) givens)
      <*> annoHole (optional giveth)

givens :: Parser (GivenSig Name)
givens =
  attachAnno $
    MkGivenSig emptyAnno
      <$  annoLexeme (spacedKeyword_ TKGiven)
      <*> annoHole (lsepBy (const param) (spacedSymbol_ TComma))

giveth :: Parser (GivethSig Name)
giveth = do
  current <- Lexer.indentLevel
  attachAnno $
    MkGivethSig emptyAnno
      <$  annoLexeme (spacedKeyword_ TKGiveth <|> spacedKeyword_ TKGives)
--      <*  optional article
      <*> annoHole (indented type' current)

-- This isn't ideal, because it says an expr must be indented
-- (and `mkPos` does not allow 0).
--
expr :: Parser (Expr Name)
expr =
  indentedExpr (mkPos 1)

type' :: Parser (Type' Name)
type' =
      withOptionalArticle
      (   typeKind
      <|> tyApp
      <|> fun
      )
  <|> forall'
  <|> paren type'

typeKind :: Parser (Type' Name)
typeKind =
  attachAnno $
  Type emptyAnno <$ annoLexeme (spacedKeyword_ TKType)

atomicType :: Parser (Type' Name)
atomicType =
      withOptionalArticle
      (   typeKind
      <|> nameAsApp TyApp
      )
  <|> paren type'

-- | @( p )@. Inside the brackets @OF@ is application again ('inExprSlot'),
-- and a rule inside competes for a @HENCE@ or @LEST@ only with rules inside
-- the same brackets ('clauseCtx' is reset to @'topClauseCtx' 1@).
paren :: (AnnoToken a ~ PosToken, HasAnno a, HasSrcRange a) => Parser a -> Parser a
paren p =
  inlineAnnoHole $
    id
    <$  annoLexeme (spacedSymbol_ TPOpen)
    <*> annoHole (inExprSlot (local (\ e -> e { clauseCtx = topClauseCtx pos1 }) p))
    <*  annoLexeme (spacedSymbol_ TPClose)

-- | Parse @p@ as an ordinary expression: inside parentheses (and inside a
-- deadline's anchor) @OF@ is application again, whatever the enclosing
-- @WITHIN@ slot says. See 'Env'.
inExprSlot :: Parser a -> Parser a
inExprSlot = local \ e -> e { ofIsAnchor = False }

-- | A bracketed expression, @(e)@, parsed at most once per position: see
-- 'memoGroup'.
parenExpr :: Parser (Expr Name)
parenExpr = memoGroup #exprGroups (paren bracketedExpr)

-- | The expression in brackets. The closing bracket ends it, so it has no
-- margin but the left edge: its lines may be anywhere right of it, and its
-- phrases go on as everywhere else ('phrase'):
--
-- > TRUE AND (
-- >     n
-- >     `exceeds by at least`
-- >     x
-- > )
bracketedExpr :: Parser (Expr Name)
bracketedExpr = withIndent GT margin \ _ -> exprFrom (EndsByLayout margin) margin
  where
    margin = mkPos 1

-- | A bracketed pattern, @(p)@, parsed at most once per position: see
-- 'memoGroup'.
parenPattern :: Parser (Pattern Name)
parenPattern = memoGroup #patternGroups (paren pattern')

-- | Every outcome 'memoGroup' has recorded in one run of the parser, by
-- position. It lives below megaparsec in the 'Parser' stack, so backtracking
-- does not discard it.
data GroupMemo = MkGroupMemo
  { exprGroups :: !(IntMap.IntMap (GroupReply (Expr Name)))
  , patternGroups :: !(IntMap.IntMap (GroupReply (Pattern Name)))
  , clauseBodies :: !(IntMap.IntMap (GroupReply (Expr Name)))
    -- ^ The body of a @DECIDE@ or @MEANS@ clause ('clauseBody').
  , notClauseGroups :: !(IntMap.IntMap (ParseError TokenStream ParseFailure))
    -- ^ The positions of clauses that start no clause group, every clause of
    -- a run 'decidePatternMatch' has turned down, with the error the run
    -- failed with ('turnDownRun').
  , turnedDownRun :: ![Int]
    -- ^ The positions of the run just turned down, until the attempt that
    -- turned it down fails ('recordRunFailure').
  }
  deriving stock Generic

emptyGroupMemo :: GroupMemo
emptyGroupMemo = MkGroupMemo IntMap.empty IntMap.empty IntMap.empty IntMap.empty []

-- | Everything one parse of a group came to, as megaparsec reports it: the
-- state it left (offset, input, delayed errors), whether it consumed input,
-- and either the value with its hints and the annotations it collected, or
-- the error. 'Megaparsec.runParsecT' produces it and 'memoGroup' replays it.
type GroupReply a = Megaparsec.Reply ParseFailure TokenStream (a, PState)

-- | @memoGroup table p@ behaves exactly as @p@, but parses at most once at
-- each position, for each value of 'ofIsAnchor' (MATRYOSHKA,
-- smucclaw/l4-ide#1017).
--
-- __Why.__ A bracketed group can be parsed more than once at the same
-- position, by two alternatives that both start with it. In pattern position
-- the group is tried as a pattern and then as an expression
-- ('parenPatternOrExpr'); when it holds a @CONSIDER@ or a @MUST@ whose own
-- pattern slot holds the next bracket, the failed pattern attempt has already
-- parsed the inner group, and the expression reading parses it again. Nested,
-- that doubles with every level. Here the second parse of a group at a
-- position replays the first.
--
-- __Why replaying is exact.__ The first parse runs @p@ to completion with
-- 'Megaparsec.runParsecT', which records everything megaparsec would have
-- handed on to what follows: the state @p@ left, whether it consumed input,
-- and its value and hints or its error. Replaying hands exactly that on, to
-- the same continuations. That gives the same answer as parsing again
-- because what @p@ does depends on nothing but the position and
-- 'ofIsAnchor', which together are the key:
--
--   * the input at a position is always the same, because the stream only
--     ever advances by dropping the tokens consumed (and their text), and no
--     parser sets the input;
--
--   * the source position cached in the state ('statePosState') is read
--     from the tokens themselves by a token stream's 'reachOffset', so every
--     position a parser asks for is the same after a replay. Two parts of
--     it do depend on what was reached before. Its line prefix is read only
--     when an error bundle is rendered, and the bundle is rendered from the
--     run's initial state. Its offset must never move backwards
--     ('reachOffset' splits the tokens at the distance from it), and a
--     replayed state was only advanced to offsets at or below the group's
--     end, which is where parsing resumes;
--
--   * of the 'Env', only 'ofIsAnchor' and 'clauseCtx' are ever changed with
--     'local', and no memoised parser's reply depends on the 'clauseCtx' it
--     was reached with (see there); the module's URI is fixed for a whole
--     run, and so is this memo, which a run starts empty ('runJl4Parser');
--
--   * nothing reads the collected annotations ('PState') or megaparsec's
--     delayed errors while parsing; they are only ever added to, at the
--     front. So @p@ runs with both empty, and what it added is put in front
--     of what was there, which is what running it with them would have made.
--
-- Nothing fails loudly when one of these stops being true: the memo would
-- replay a wrong syntax tree or a wrong error, with no other symptom. So
-- jl4-test parses its whole corpus with the memo on and off ('memoiseGroups')
-- and requires the same answer ("parser memo changes nothing"), and
-- jl4-core-test does the same on nests that replay often
-- (NestedParenParserSpec).
memoGroup :: Lens' GroupMemo (IntMap.IntMap (GroupReply a)) -> Parser a -> Parser a
memoGroup = memoGroupAt 0

-- | 'memoGroup' for a parser that also depends on one more number, which
-- becomes part of the key: @memoGroupAt k table p@ must behave exactly as
-- @p@ wherever it is reached at the same position, with the same
-- 'ofIsAnchor' and the same @k@. 'clauseBody' passes four times its column,
-- plus two when 'ruleOutside' is set and one when 'standAside' is. (Numbers
-- from 16383 up share one key; no column is that wide.)
memoGroupAt :: Int -> Lens' GroupMemo (IntMap.IntMap (GroupReply a)) -> Parser a -> Parser a
memoGroupAt extra table p =
  ReaderT \ env ->
    if env.memoiseGroups
      then memoised env
      else runReaderT p env
  where
    memoised env = StateT \ outer -> Megaparsec.ParsecT \ s cok cerr eok eerr -> do
      let key = (2 * s.stateOffset + fromEnum env.ofIsAnchor) * 16384 + min 16383 extra
      known <- gets (IntMap.lookup key . view table)
      Megaparsec.Reply s' consumption result <- case known of
        Just reply -> pure reply
        Nothing -> do
          reply <- Megaparsec.runParsecT (runStateT (runReaderT p env) mempty) s { stateParseErrors = [] }
          modify' (over table (IntMap.insert key reply))
          pure reply
      let s'' = s' { stateParseErrors = s'.stateParseErrors ++ s.stateParseErrors }
      case (consumption, result) of
        (Megaparsec.Consumed, Megaparsec.OK hs (a, added)) -> cok (a, added <> outer) s'' hs
        (Megaparsec.Consumed, Megaparsec.Error err) -> cerr err s''
        (Megaparsec.NotConsumed, Megaparsec.OK hs (a, added)) -> eok (a, added <> outer) s'' hs
        (Megaparsec.NotConsumed, Megaparsec.Error err) -> eerr err s''

-- We don't actually currently allow parsing an optional name
optionallyNamedType :: Parser (OptionallyNamedType Name)
optionallyNamedType = do
  attachAnno $
    MkOptionallyNamedType emptyAnno
    <$> annoHole (pure Nothing)
    <*> annoHole type'

tyApp :: Parser (Type' Name)
tyApp = do
  current <- Lexer.indentLevel
  attachAnno $
    TyApp emptyAnno
    <$> annoHole (tokenAsName (TKeywords TKList) <|> name)
    <*> (   annoLexeme (spacedKeyword_ TKOf) *> annoHole (lsepBy1 (const (indented type' current)) (spacedSymbol_ TComma))
        <|> annoHole (lmany (const (indented atomicType current)))
        )

fun :: Parser (Type' Name)
fun = do
  current <- Lexer.indentLevel
  attachAnno $
    Fun emptyAnno
    <$  annoLexeme (spacedKeyword_ TKFunction)
    <*  annoLexeme (spacedKeyword_ TKFrom)
    <*> annoHole (lsepBy1 (const (indented optionallyNamedType current)) (spacedKeyword_ TKAnd))
    <*  annoLexeme (spacedKeyword_ TKTo)
    <*> annoHole (indented type' current)

forall' :: Parser (Type' Name)
forall' = do
  -- current <- Lexer.indentLevel
  attachAnno $
    Forall emptyAnno
    <$  annoLexeme (spacedKeyword_ TKFor)
    <*  annoLexeme (spacedKeyword_ TKAll)
    <*> annoHole (lsepBy1 (const name) (spacedKeyword_ TKAnd))
--    <*  optional article
    <*> annoHole type' -- (indented type' current)

article :: AnnoParser PosToken
article =
  annoLexeme (spacedKeyword_ TKA <|> spacedKeyword_ TKAn <|> spacedKeyword_ TKThe)

withOptionalArticle :: (HasSrcRange a, HasAnno a, AnnoToken a ~ PosToken, AnnoExtra a ~ Extension) => Parser a -> Parser a
withOptionalArticle p =
  inlineAnnoHole $
    id
    <$  optional article
    <*> annoHole p

{-
enumType :: AnnoParser (Type' Name)
enumType =
  Enum emptyAnno
    <$  annoLexeme (spacedToken_ TKOne)
    <*  annoLexeme (spacedToken_ TKOf)
    <*> annoHole (lsepBy1 name (spacedToken_ TComma))
-}

lmany :: (Pos -> Parser a) -> Parser [a]
lmany pp =
  fmap concat $ manyLines $ \ p -> some (pp p)

lsepBy :: forall a. (HasAnno a, HasField "range" (AnnoToken a) SrcRange) => (Pos -> Parser a) -> Parser (Lexeme_ (AnnoToken a) (AnnoToken a)) -> Parser [a]
lsepBy pp sep =
  fmap concat $ manyLines $ \ p -> do
    ps <- P.sepBy1 (pp p) sep
    pure $ P.zipSepBy1 id zipAnno ps
  where
    zipAnno :: a -> Lexeme_ (AnnoToken a) (AnnoToken a) -> a
    zipAnno p s = setAnno (fixAnnoSrcRange $ getAnno p <> mkSimpleEpaAnno (lexToEpa s)) p

lsepBy1 :: forall a. (HasAnno a, HasField "range" (AnnoToken a) SrcRange) => (Pos -> Parser a) -> Parser (Lexeme_ (AnnoToken a) (AnnoToken a)) -> Parser [a]
lsepBy1 pp sep =
  fmap concat $ someLines $ \ p -> do
    ps <- P.sepBy1 (pp p) sep
    pure $ P.zipSepBy1 id zipAnno ps
  where
    zipAnno :: a -> Lexeme_ (AnnoToken a) (AnnoToken a) -> a
    zipAnno p s = setAnno (fixAnnoSrcRange $ getAnno p <> mkSimpleEpaAnno (lexToEpa s)) p

reqParam :: Parser (TypedName Name)
reqParam = do
  current <- Lexer.indentLevel
  attachAnno $
    MkTypedName emptyAnno
      <$> annoHole name
      <*  annoLexeme separator
--      <*  optional article
      <*> annoHole type'
      <*> optionalHole (annoLexeme (spacedKeyword_ TKTypically) *> annoHole atomicExpr')
      <*> optionalHole (annoLexeme (spacedKeyword_ TKMeans) *> annoHole (indentedExpr current))

param :: Parser (OptionallyTypedName Name)
param =
  attachAnno $
    MkOptionallyTypedName emptyAnno
      <$> annoHole name
      <*> optionalHole (annoLexeme separator *> {- optional article *> -} annoHole type')
      <*> optionalHole (annoLexeme (spacedKeyword_ TKTypically) *> annoHole atomicExpr')

-- |
-- An expression is a base expression followed by
-- a sequence of expression continuations, which are
-- themselves a binary operator followed by an expression.
--
-- For each expression continuation, we store its indentation,
-- and then in a post-processing step, we determine the correct
-- order of precedence.
--
-- An indented expression must in principle occur all to
-- the right of the given column threshold.
--
indentedExpr :: Pos -> Parser (Expr Name)
indentedExpr p =
  withIndent GT p \ _ -> exprFrom (EndsByLayout p) p

-- | An element of a block whose elements each start a line at the column
-- given, such as an item of a @LIST@ ('lsepBy'): its phrases end at the next
-- element, and its operators go right of the threshold given.
blockElement :: Pos -> Pos -> Parser (Expr Name)
blockElement col threshold =
  withIndent GT threshold \ _ -> exprFrom (EndsByLayout col) threshold

-- | An expression whose operators go right of the column given, and whose
-- phrases end as the 'PhraseEnd' says. It may start with a bare @UNLESS@
-- ('exprHead').
exprFrom :: PhraseEnd -> Pos -> Parser (Expr Name)
exprFrom ends p = do
  l <- currentLine
  (e, leading) <- exprHead True ends
  efs <- many (expressionCont ends p)
  mw <- optional (whereExpr p)
  e' <- combineNoted l e (leading ++ efs)
  pure ((maybe id id mw) e')

-- | The head of an expression: its first phrase, or a bare @UNLESS b@ with
-- no left operand (SUBJECT-TO-NOTWITHSTANDING-SPEC §12.4 R3, ruled
-- 2026-12-14).
--
-- @a UNLESS b@ is @a AND NOT b@, and a missing left operand takes the
-- identity of @AND@, which is @TRUE@: so @UNLESS b@ is @TRUE UNLESS b@, which
-- is @NOT b@. The head is built exactly so. It is the first operator of the
-- chain, with a placeholder where @TRUE@ would be, and 'combine' gives it
-- 'UNLESS''s precedence (1, 'operator') and its layout rules as it would an
-- infix @UNLESS@ at that place. So @UNLESS a AND b@ is @NOT (a AND b)@: the
-- negation of a whole group, written at the left margin, where 'NOT' is the
-- tight one ('negation'). The node keeps the @UNLESS@ token, so exactprint
-- gives back the source, and it is no written @NOT@, so 'noteNotReachChange'
-- does not warn for it. Its operand is a 'phrase', as the operand of an infix
-- @UNLESS@ is ('expressionCont').
--
-- Tried only where an expression starts ('exprFrom', 'singleLineExpr'), never
-- in operand position: a line that begins with @UNLESS@ after an operand is
-- still the infix form. The flag says whether columns count ('exprFrom') or
-- only lines do ('singleLineExpr').
exprHead :: Bool -> PhraseEnd -> Parser (Expr Name, [Cont Expr])
exprHead layoutMatters ends =
      leadingUnless
  <|> ((, []) <$> phrase ends)
  where
    leadingUnless = do
      pos <- Lexer.indentLevel
      op <- spacedKeyword_ TKUnless
      l <- currentLine
      arg <- standingAside (phrase ends)
      let -- the node's own tokens and the operand 'combine' hands it, which is
          -- all that follows the @UNLESS@ at precedence 1, not only @arg@
          notNode r = Not (fixAnnoSrcRange (mkSimpleEpaAnno (lexToEpa op) <> mkHoleAnnoFor r)) r
          -- never reached through 'combine': the operator ignores its left operand
          placeholder = Lit emptyAnno (StringLit emptyAnno "")
      pure
        ( placeholder
        , [MkCont (\ _ r -> notNode r) 1 AssocRight l (if layoutMatters then pos else mkPos 1) arg]
        )

whereExpr :: Pos -> Parser (Expr Name -> Expr Name)
whereExpr p =
  withIndent GT p $ \ _ -> do
    ann <- opToken $ TKeywords TKWhere
    ds <- many (indented localdecl p)
    pure (\ e -> Where (mkHoleAnnoFor e <> ann <> mkHoleAnnoFor ds) e ds)

-- | Parse a single-line expression for use in directives like #EVAL.
-- This parser only continues parsing expression operators if the next token
-- is on the same line OR if the next line starts with '# ' (continuation marker).
--
-- This makes directives line-oriented (like C preprocessor directives)
-- while still allowing explicit multi-line continuation.
--
-- For example:
--   #EVAL 1 + 2        -- parses "1 + 2" as one expression
--   #EVAL 1 + 2 * 3    -- parses "1 + 2 * 3" as one expression
--   #EVAL 1            -- parses just "1", next line is separate
--     + 2              -- this is NOT part of the #EVAL (no # prefix)
--   #EVAL 1            -- parses "1 + 2" as one expression
--   # + 2              -- continuation line with # prefix
--
-- The phrases themselves follow layout as everywhere else ('phrase'): an
-- item on a later line, in line with where its phrase starts or right of it,
-- goes on with it.
--
-- IMPORTANT: When stripping directives with grep (e.g., `grep -v '^#'`), be aware
-- that L4 supports multiline strings with literal newlines. If a string literal
-- contains a line starting with '#', that line would be incorrectly stripped.
-- Example of problematic content:
--   someString MEANS "This is a string
--   # this looks like a directive but isn't
--   end of string"
-- In such cases, more sophisticated parsing is needed rather than simple grep.
--
singleLineExpr :: Parser (Expr Name)
singleLineExpr = do
  startLine <- currentLine
  (e, leading) <- exprHead False (EndsByLayout (mkPos 1))
  -- Only apply line checking to expression continuations (operators)
  efs <- many (singleLineExpressionCont startLine)
  pure (combine End startLine e (leading ++ efs))

-- | Like 'expressionCont' but only parses if:
--   1. The operator is on the same line as the expression started, OR
--   2. There is a '# ' continuation marker at the start of the line
singleLineExpressionCont :: Pos -> Parser (Cont Expr)
singleLineExpressionCont startLine = try $ do
  -- Check if we have a continuation marker or are on the same line
  nextTok <- lookAhead anySingle
  let sameLine = fromIntegral nextTok.range.start.line == unPos startLine
  let isContinuation = nextTok.payload == TDirectives TDirectiveContinue
  guard (sameLine || isContinuation)
  -- If it's a continuation marker, consume it
  when isContinuation $ void $ spacedToken_ (TDirectives TDirectiveContinue)
  -- Now parse the operator and its operand, as 'expressionCont' does.
  (prio, assoc, op) <- operator
  l <- currentLine
  arg <- standingAside (phrase (EndsByLayout (mkPos 1)))
  pure (MkCont op prio assoc l (mkPos 1) arg)

data Stack a =
    Frame (Stack a) (a Name) (a Name -> a Name -> a Name) !Prio !Assoc !Pos !Pos
  | End

-- | This function decides how stack frames and continuations are combined
-- into a single expression.
--
-- For this, we take line and column information of various entities into
-- account. The general rule of thumb is: If items occur on a single line,
-- then normal precedence prevails. Similarly, if items occur on different
-- lines, but all start on the same column, then normal precedence should
-- prevail.
--
-- In other scenarios, we use the indentation for grouping.
--
-- Initially, the stack is empty, the given entity is the starting point,
-- and we have a number of continuation frames. We need the line of the
-- starting point.
--
-- The general process of moving through an expression is best demonstrated
-- by example:
--
-- a + b * c + d = e * f
--
-- We mark the focused position by [_], we write the stack to the left,
-- elements separated by commas, and the continuations to the right,
-- elements separated by commas.
--
-- Note that the stack and the continuations have exactly the same
-- structure.
--
-- [a] + b, * c,   + d,  = e, * f   -- empty stack, always push
-- a +  [b] * c,   + d,  = e, * f   -- * is stronger than + => push
-- a +, b *  [c]   + d,  = e, * f   -- + is weaker than * => pop
-- a +, [(b * c)]  + d,  = e, * f   -- + is like +, depends on associativity, left-associative => pop
-- [(a + (b * c))] + d,  = e, * f   -- empty stack, always push
-- (a + (b * c)) +  [d]  = e, * f   -- = is weaker than + => pop
-- [((a + (b * c)) + d)] = e, * f   -- empty stack, always push
-- ((a + (b * c)) + d) =  [e] * f   -- * is stronger than => push
-- ((a + (b * c)) + d) =, e *  [f]  -- empty continuation, always pop
-- ((a + (b * c)) + d) =, [(e * f)] -- empty continuation, always pop
-- [((a + (b * c)) + d) = (e * f)]  -- final result
--
-- The only difference between the process depicted above and the
-- real process is that the rules for which operator is stronger factor
-- in layout information. So in general, operators that are indented
-- more are seen to be stronger.
--
-- The exceptions are if either the whole expression is on the same line,
-- or if all operators are on the same column.
--
-- NOTE: The line which is the second argument of combine is the line
-- of the operand (not operator) currently under consideration.
--
-- The line stored on top of the stack is the line where the previous
-- expression starts, the line on top of the continuations is the line
-- where the subsequent expression continues.
--
-- Operators are considered to be "on the same line" if both operands
-- are on the same line, meaning that both the top stack frame and the
-- top continuation frame have to have the same line number to make
-- a real same-line choice.
--
combine :: Stack a -> Pos -> a Name -> [Cont a] -> a Name

-- If we have a single expression and nothing on the stack, then we
-- can just return it.
combine End _l e [] = e

-- If there is no continuation, we always pop. The line passed to
-- combine is always the starting point of the currently focused
-- expression, so we take the line stored on the stack.
combine (Frame s e1 op _ _ l1 _) _l2 e2 [] =
  combine s l1 (e1 `op` e2) []

-- If there is nothing on the stack, we always push.
combine End l1 e1 (MkCont op1 prio1 assoc1 l2 p2 e2 : efs) =
  combine (Frame End e1 op1 prio1 assoc1 l1 p2) l2 e2 efs

-- This is the standard case. We have something on the stack and a
-- continuation. We have to compare the two operators. If the operator
-- on the continuation side is stronger, we push. Otherwise, we pop.
--
combine s1@(Frame s e1 op1 prio1 assoc1 l1 p1) l e2 (MkCont op2 prio2 assoc2 l2 p2 e3 : efs)
  | (l2, p2, prio2, assoc2) `stronger` (l1, p1, prio1, assoc1) =
  combine (Frame s1 e2 op2 prio2 assoc2 l p2) l2 e3 efs -- push
  -- NOTE: the topmost frame now starts with e2, thus at line l
  | otherwise =
  combine s l1 (e1 `op1` e2) (MkCont op2 prio2 assoc2 l2 p2 e3 : efs) -- pop
  where
    stronger (ly, py, prioy, assocy) (lx, px, priox, assocx)
      | lx == ly  = priostronger
      | otherwise = py > px || py == px && priostronger
      where
        priostronger =
          case compare prioy priox of
            GT -> True
            EQ -> assocstronger
            LT -> False
        assocstronger =
          case (assocx, assocy) of
            (AssocRight, AssocRight) -> True
            (AssocLeft , AssocLeft ) -> False
            _                        -> True -- this should be a parse error, but we tolerate it and treat it as right-associative

-- | 'combine' an expression from its head and continuations, and say where the
-- layout has grouped arithmetic otherwise than precedence would, as on one line,
-- so that its value may differ (legalese/l4-ide#1234, the warning
-- @lint/arithmetic-layout-changed@).
--
-- The grouping by precedence, as on one line, is the same 'combine' with every
-- operator on the line of the head and at the margin, which is what makes the
-- lines and columns stop counting ('combine'). Both are built over the operands, not over the
-- expressions ('Grouping'), so that a bracketed operand is one operand and not
-- the arithmetic inside it, which is its own expression and is checked by its
-- own 'exprFrom'. Only arithmetic is compared ('arithChanges'): @AND@ and @OR@
-- over several lines are grouped by their columns on purpose.
--
-- Decided by Claude 2026-12-23, pending Meng's review: a call of a declared
-- infix rule is in a 'phrase' and is not an operator here, so its layout is
-- not checked.
combineNoted :: Pos -> Expr Name -> [Cont Expr] -> Parser (Expr Name)
combineNoted l e efs = do
  noteArithLayoutChange l e efs
  pure (combine End l e efs)

noteArithLayoutChange :: Pos -> Expr Name -> [Cont Expr] -> Parser ()
noteArithLayoutChange l e efs
  -- on one line, or with one operator, the layout has nothing to group
  | length efs < 2 = pure ()
  | all (\ c -> c._line == l) efs = pure ()
  | not (any (\ c -> isArithmetic (opKindOf c._op)) efs) = pure ()
  | otherwise =
      for_ (arithChanges layoutShape oneLineShape) \ change ->
        for_ (operandSpan change) \ sp ->
          modify' $ addArithLayoutChange $
            Resolve.WithSpan sp
              (Resolve.MkArithLayoutChange (arithTree change.byLayout) (arithTree change.onOneLine))
  where
    isArithmetic = \ case
      Arithmetic _ -> True
      Connective _ -> False

    operands = e : fmap (._arg) efs

    shaped :: [Cont Grouping]
    shaped = zipWith asShape [1 ..] efs
    asShape i c =
      MkCont
        (\ x y -> Apply (opKindOf c._op) x y)
        c._prio c._assoc c._line c._pos (Operand i c._arg)
    flattened = fmap (\ c -> c { _line = l, _pos = mkPos 1 }) shaped
    headShape = Operand 0 e
    layoutShape = combine End l headShape shaped
    oneLineShape = combine End l headShape flattened

    operandSpan change =
      let (lo, hi) = operandRange change.byLayout
      in case (rangeOf =<< listToMaybe (drop lo operands), rangeOf =<< listToMaybe (drop hi operands)) of
           (Just a, Just b) -> Just (MkSrcSpan a.start b.end)
           _ -> Nothing

-- Older thoughts on the operator layout parsing problem:
--
-- The real problem is:
--
--          e1
--   OR     e2
--      AND e3
--
-- Why? Because "OR e" occurs sequentially, but we have to reorder it.
-- So we cannot use a representation for "continuations" which already
-- associates the operators and base expressions.
--
-- But can we really do anything until the very end?
--
-- In the situation above, the following could happen:
--
-- Nothing further is in the input.
-- Final output: e1 OR (e2 AND e3)
--
--          e1
--   OR     e2
--      AND e3
--
-- Hmmm, I guess what we really know is that "e1 OR" belong together!
-- We also know that "e2 AND" belong together. So really *this* should
-- be our stack.
--
-- [ (e1, OR@3), (e2, AND@6), e3 ]
--
-- Now let's say what follows is `OP@i e4`. What do we do?
--
-- If i > 6, say 8, then
--
-- [ (e1, OR@3), (e2, AND@6), (e3, OP@8), e4 ]
--
-- If i < 6, but > 3, say 4, then we know e2 and e3 belong together; we get
--
-- [ (e1, OR@3), (e2 AND e3, OP@4), e4 ]
--
-- If i == 6, then
--
-- [ (e1, OR@3), (e2 AND e3, OP@6), e4 ]   (same as above; only in principle we have to resolve the associativity in the `e2 AND e3` expr)
--
-- If i < 3, say 2, then
--
-- [ (e1 OR (e2 AND e3), OP@2, e4 ]

data Cont a =
  MkCont
    { _op    :: a Name -> a Name -> a Name
    , _prio  :: !Prio
    , _assoc :: !Assoc
    , _line  :: !Pos
    , _pos   :: !Pos
    , _arg   :: a Name
    }

cont :: Parser (Prio, Assoc, a Name -> a Name -> a Name) -> Parser (a Name) -> Pos -> Parser (Cont a)
cont pop pbase p =
  -- Use try so that if the right operand fails to parse, we backtrack.
  -- This is needed for mixfix operators (backticked names) which can also
  -- be standalone expressions - if followed by a keyword instead of an
  -- expression, we backtrack and let the backticked name be parsed differently.
  try $ withIndent GT p $ \ pos -> do
    (prio, assoc, op) <- pop
    -- parg <- Lexer.indentGuard spaces GT p
    l <- currentLine
    arg <- standingAside pbase
    pure (MkCont op prio assoc l pos arg) -- the line we store is the line of the argument, not the operator

-- TODO: We should think whether we can obtain this more cheaply.
currentLine :: Parser Pos
currentLine = sourceLine <$> getSourcePos

-- | The operand after a built-in operator is a 'phrase', as the expression
-- before it is, so a call of a mixfix rule binds tighter than every built-in
-- operator on either side of it.
expressionCont :: PhraseEnd -> Pos -> Parser (Cont Expr)
expressionCont ends p = cont operator (phrase ends) p

type Prio = Int
data Assoc = AssocLeft | AssocRight

-- TODO: My ad-hoc fix for multi-token operators can probably be done more elegantly.
operator :: Parser (Prio, Assoc, Expr Name -> Expr Name -> Expr Name)
operator =
      (\ op -> (1, AssocRight, infix2  Implies   op)) <$> (spacedKeyword_ TKImplies <|> spacedTokenOp_ TImplies )
  <|> (\ op -> (1, AssocRight, infixUnless       op)) <$> spacedKeyword_ TKUnless
  <|> (\ op -> (2, AssocRight, infix2  Or        op)) <$> (spacedKeyword_ TKOr      <|> spacedTokenOp_ TOr      <|> spacedSymbol_ TEllipsisOr)
  <|> (\ op -> (3, AssocRight, infix2  And       op)) <$> (spacedKeyword_ TKAnd     <|> spacedTokenOp_ TAnd     <|> spacedSymbol_ TEllipsis)
  <|> (\ op -> (2, AssocRight, infix2  ROr       op)) <$> spacedKeyword_ TKROr
  <|> (\ op -> (3, AssocRight, infix2  RAnd      op)) <$> spacedKeyword_ TKRAnd
  <|> (\ op -> (4, AssocRight, infix2  Equals    op)) <$> (spacedKeyword_ TKEquals <|> spacedTokenOp_ TEquals)
  <|> (\ op -> (4, AssocRight, infix2' Leq       op)) <$> (try ((<>) <$> opToken (TKeywords TKAt) <*> opToken (TKeywords TKMost)) <|> opToken (TOperators TLessEquals))
  <|> (\ op -> (4, AssocRight, infix2' Geq       op)) <$> (try ((<>) <$> opToken (TKeywords TKAt) <*> opToken (TKeywords TKLeast)) <|> opToken (TOperators TGreaterEquals))
  <|> (\ op -> (4, AssocRight, infix2' Lt        op)) <$> ((<>) <$> opToken (TKeywords TKLess) <*> opToken (TKeywords TKThan) <|> opToken (TKeywords TKBelow) <|> opToken (TOperators TLessThan))
  <|> (\ op -> (4, AssocRight, infix2' Gt        op)) <$> ((<>) <$> opToken (TKeywords TKGreater) <*> opToken (TKeywords TKThan) <|> opToken (TKeywords TKAbove) <|> opToken (TOperators TGreaterThan))
  <|> (\ op -> (5, AssocRight, infix2' Cons      op)) <$> ((<>) <$> opToken (TKeywords TKFollowed) <*> opToken (TKeywords TKBy))
  <|> (\ op -> (6, AssocLeft,  infix2  Plus      op)) <$> (spacedKeyword_ TKPlus   <|> spacedTokenOp_ TPlus  )
  <|> (\ op -> (6, AssocLeft,  infix2  Minus     op)) <$> (spacedKeyword_ TKMinus  <|> spacedTokenOp_ TMinus )
  <|> (\ op -> (7, AssocLeft,  infix2  Times     op)) <$> (spacedKeyword_ TKTimes  <|> spacedTokenOp_ TTimes )
  <|> (\ op -> (7, AssocLeft,  infix2' DividedBy op)) <$> (((<>) <$> opToken (TKeywords TKDivided) <*> opToken (TKeywords TKBy)) <|> opToken (TOperators TDividedBy))
  <|> (\ op -> (7, AssocLeft,  infix2  Modulo    op)) <$> spacedKeyword_ TKModulo
  -- A call of a mixfix rule is no operator here: it is in a 'phrase'.
  where
    spacedTokenOp_ = spacedToken_ . TOperators

-- | A per cent sign after an item of a phrase: @5%@ is a number.
percentSign :: Parser (Expr Name -> Expr Name)
percentSign = postfix Percent <$> spacedSymbol_ TPercent

-- | @AS STRING@ (or @AS A STRING@) after a phrase: it converts the whole
-- phrase. The parser accepts any type name; the checker takes STRING.
asType :: Parser (Expr Name -> Expr Name)
asType = do
  asAnno <- opToken (TKeywords TKAs)
  articleLex <- optional (spacedKeyword_ TKA <|> spacedKeyword_ TKAn)
  typename <- name
  let articleAnno = maybe emptyAnno (mkSimpleEpaAnno . lexToEpa) articleLex
      typenameAnno = getAnno typename
      op = asAnno <> articleAnno <> typenameAnno
  pure $ \ l -> AsString (fixAnnoSrcRange $ mkHoleAnnoFor l <> op) l

opToken :: TokenType -> Parser Anno
opToken t =
  (mkSimpleEpaAnno . lexToEpa) <$> spacedToken_ t

infix2 :: HasSrcRange (a n) => (Anno -> a n -> a n -> a n) -> Lexeme PosToken -> a n -> a n -> a n
infix2 f op l r =
  f (fixAnnoSrcRange $ mkHoleAnnoFor l <> mkSimpleEpaAnno (lexToEpa op) <> mkHoleAnnoFor r) l r

infix2' :: HasSrcRange (a n) => (Anno -> a n -> a n -> a n) -> Anno -> a n -> a n -> a n
infix2' f op l r =
  f (fixAnnoSrcRange $ mkHoleAnnoFor l <> op <> mkHoleAnnoFor r) l r

-- | UNLESS is syntactic sugar for AND NOT.
-- `l UNLESS r` desugars to `l AND (NOT r)`
-- UNLESS has precedence 1 (lower than OR at 2), so it binds to entire expressions:
--   `A OR B OR C UNLESS D` becomes `(A OR B OR C) AND (NOT D)`
--   `A AND B AND C UNLESS D` becomes `(A AND B AND C) AND (NOT D)`
infixUnless :: Lexeme PosToken -> Expr Name -> Expr Name -> Expr Name
infixUnless op l r =
  let opAnno = mkSimpleEpaAnno (lexToEpa op)
      -- The synthesized NOT has no keyword in the source, so its anno is just
      -- the operand hole: exactprint emits @r@ alone. (Putting the UNLESS
      -- token here too would print it twice — @l UNLESS UNLESS r@.)
      notAnno = fixAnnoSrcRange $ mkHoleAnnoFor r
      notR = Not notAnno r
      -- The single UNLESS token lives on the outer AND, between l and (NOT r),
      -- so exactprint reproduces the source @l UNLESS r@.
      andAnno = fixAnnoSrcRange $ mkHoleAnnoFor l <> opAnno <> mkHoleAnnoFor r
  in And andAnno l notR

postfix :: HasSrcRange (a n) => (Anno -> a n -> a n) -> Lexeme PosToken -> a n -> a n
postfix f op l =
  f (fixAnnoSrcRange $ mkHoleAnnoFor l <> mkSimpleEpaAnno (lexToEpa op)) l

-- | Items written one after another: a 'Phrase', or the one item when there
-- is no other.
--
-- Which names in a phrase are words of mixfix rules, and so which calls it
-- makes, depends on what is in scope, so the parser does not decide it: the
-- type checker reads the phrase ('L4.TypeCheck.Phrase'). The parser decides
-- where the phrase ends: an item belongs to it when it starts on the line
-- where the item before it ends, or on a later line that starts in line with
-- the phrase's first item or right of it, and right of the margin
-- ('PhraseEnd'). So the items of a call can be in line with each other,
-- whatever their words, and a phrase never takes the next definition, nor
-- the next item of a list, which starts at the margin ('blockElement').
--
-- An item is a name, a literal, a bracket or a field, perhaps with @%@
-- after it, @THE JOIN@ and its kin, or a block of @•@ bullets
-- ('phraseItem'). The last item can also be a call with @OF@ or @WITH@, a
-- record update (which is also the first item), or a block such as @IF@,
-- @CONSIDER@ or @LIST@, which takes what follows it. A later item never
-- starts with @AT@, which goes on from the expression before it
-- (@DOES a AT t@, @#TRACE f AT t@, @AT LEAST@), and the time of an event
-- that starts with @AT@ ends before @PARTY@ ('EndsBeforeParty'):
-- @AT t PARTY p DOES a@. @AS STRING@ after a phrase converts the whole
-- phrase.
--
-- Each item is parsed once, and nothing is parsed to look ahead
-- (MATRYOSHKA, see 'memoGroup').
phrase :: PhraseEnd -> Parser (Expr Name)
phrase ends = do
  (firstItem, isLast) <- phraseItem True
  rest <- if isLast then pure [] else moreItems firstItem firstItem
  let e = case rest of
        [] -> firstItem
        _ -> let items = firstItem : rest in Phrase (mkHoleAnnoFor items) items
  maybe e ($ e) <$> optional asType
  where
    moreItems :: Expr Name -> Expr Name -> Parser [Expr Name]
    moreItems firstItem prev = do
      next <- optional . try . hidden $ do
        tok <- lookAhead (spaceOrAnnotations *> anySingle)
        guard (continues firstItem prev tok)
        standingAside (phraseItem False)
      case next of
        Nothing -> pure []
        Just (e, isLast) -> (e :) <$> if isLast then pure [] else moreItems firstItem e

    continues :: Expr Name -> Expr Name -> PosToken -> Bool
    continues firstItem prev tok = case (itemRange firstItem, itemRange prev) of
      (Just f, Just r) ->
        not (endsHere tok.payload) &&
          (computedPayload tok /= bulletMarker || takesBullets firstItem) &&
          (   here.line == r.end.line
           || (   here.line > r.end.line
               && here.column >= f.start.column
               && here.column > unPos (marginOf ends)))
      _ -> False
      where
        here = tok.range.start

    endsHere :: TokenType -> Bool
    endsHere = \ case
      TKeywords TKAt -> True
      TKeywords TKParty -> case ends of
        EndsBeforeParty _ -> True
        _ -> False
      _ -> False

    -- A block of @•@ bullets later in a phrase is an input of a call, as it
    -- was when only a function took inputs ('bulletBlock'): a phrase that
    -- starts with a literal, a bracket or a field ends before it. So in
    --
    -- >   both
    -- >     • 1
    -- >     • 2
    -- >       • 3
    --
    -- the deeper block is the second input of @both@, not an input of @2@.
    takesBullets :: Expr Name -> Bool
    takesBullets = \ case
      App {} -> True
      _ -> False

    -- Where an item is. A bare name's range is its name's.
    itemRange :: Expr Name -> Maybe SrcRange
    itemRange e = rangeOf e <|> (getAnno e).range <|> case e of
      App _ n _ -> (getAnno n).range
      _ -> Nothing

-- | Where a 'phrase' ends, when no token that cannot be an item ends it.
data PhraseEnd
  = EndsByLayout Pos
    -- ^ At the first item on a later line that is left of the phrase's first
    -- item, or not right of the margin given: the column where the next
    -- element of the block the phrase is in starts, such as the next
    -- definition, or 1 directly in brackets, which end it.
  | EndsBeforeParty Pos
    -- ^ As 'EndsByLayout', and at @PARTY@: the time of an event that starts
    -- with it, @AT t PARTY p DOES a@.

marginOf :: PhraseEnd -> Pos
marginOf = \ case
  EndsByLayout p -> p
  EndsBeforeParty p -> p

-- | One item on its own: a name, a literal, a bracket or a field, perhaps
-- with @%@ after it, or @THE JOIN@ and its kin ('lifecycleExpr').
item :: Parser (Expr Name)
item = withPercent (try projection <|> lit <|> lifecycleExpr <|> parenExprOrProjection <|> nameAsApp App)

withPercent :: Parser (Expr Name) -> Parser (Expr Name)
withPercent p = do
  e <- p
  maybe e ($ e) <$> optional percentSign

-- | One item of a 'phrase', and whether it must be the last: a call with
-- @OF@ or @WITH@, a record update, or a block, takes what follows it. The
-- flag says whether this is the phrase's first item.
--
-- @THE JOIN@ and its kin are items ('lifecycleExpr'), and so is a block of
-- @•@ bullets ('bulletBlock'): its lines end it, so an item can follow it,
-- such as a second bullet block one column further right. It is not a
-- 'block', which would end the phrase. A bullet block after a function is
-- its input, at the function's column or right of it, which lets a child
-- bullet line up under its parent's head word, as 'phrase' lets any item
-- that starts a later line; a phrase that starts with a literal, a bracket
-- or a field takes no bullet block ('phrase').
--
-- Only the first item can be the base of a record update, a name
-- ('namedUpdate') or a bracket ('parenExprOrProjection') with @BUT WITH@
-- after it (RECORD-UPDATE-SPEC R2, R5). A later one cannot, so that in
-- @f alice BUT WITH age IS 31@ the @BUT@ is left unread and the line fails to
-- parse, as it did when the inputs after a function were atoms: what the
-- update changes would not be how the line reads (R6).
phraseItem :: Bool -> Parser (Expr Name, Bool)
phraseItem isFirst =
      withPercentPair ((, False) <$> (try projection <|> lit <|> lifecycleExpr) <|> parenItem isFirst)
  <|> (, False) <$> try bulletBlock
  -- a norm-log read starts with an identifier, so it is tried before a call by that name (NORM-LOG-SPEC N4b)
  <|> (, True) <$> readNormExpr
  <|> (if isFirst then (, True) <$> namedUpdate else empty)
  <|> (, True) <$> try (standingAside namedApp)
  <|> (\ e -> (e, appliedWithOf e)) <$> withPercent app
  <|> (, True) <$> withPercent block
  where
    appliedWithOf = \ case
      App _ _ (_ : _) -> True
      _ -> False
    withPercentPair p = do
      (e, isLast) <- p
      e' <- maybe e ($ e) <$> optional percentSign
      pure (e', isLast)

-- | An expression that starts with a keyword of its own and takes what
-- follows it.
block :: Parser (Expr Name)
block =
      negation
  <|> fetchExpr
  <|> envExpr
  <|> postExpr
  <|> recordOrCommitExpr
  <|> recallExpr
  <|> readNormExpr
  <|> concatExpr
  <|> ifthenelse
  <|> multiWayIf
  <|> try event
  <|> regulative
  <|> ended
  <|> breach
  <|> refuse
  <|> lam
  <|> consider
  <|> list
  <|> letInExpr
  <|> wildcardOutsideRead

event :: Parser (Expr Name)
event = attachAnno $ Event emptyAnno <$> annoHole parseEvent

parseEvent :: Parser (Event Name)
parseEvent =
  attachAnno (MkEvent emptyAnno <$> parseParty <*> parseDoes <*> parseAt <*> pure False)
  <|> attachAnno do
    -- NOTE: allow to specify AT first, without breaking backwards
    -- compatibility
    timestamp <- parseAtFirst
    party <- parseParty
    action <- parseDoes
    pure MkEvent {anno = emptyAnno, atFirst = True, ..}
  where
    parseParty =
      annoLexeme (spacedKeyword_ TKParty)
      *> annoHole expr
    parseDoes =
      annoLexeme (spacedKeyword_ TKDoes)
      *> annoHole expr
    parseAt =
      annoLexeme (spacedKeyword_ TKAt)
      *> annoHole expr
    -- The time ends before the PARTY that follows it ('EndsBeforeParty').
    parseAtFirst =
      annoLexeme (spacedKeyword_ TKAt)
      *> annoHole (withIndent GT (mkPos 1) \ _ -> exprFrom (EndsBeforeParty (mkPos 1)) (mkPos 1))

atomicExpr' :: Parser (Expr Name)
atomicExpr' =
      lit
  <|> nameAsApp App
  <|> lifecycleExpr
  <|> parenExpr

nameAsApp :: (HasField "range" (AnnoToken b) SrcRange, HasAnno b, HasSrcRange a) => (Anno -> Name -> [a] -> b) -> Parser b
nameAsApp f =
  attachAnno $
    f emptyAnno
    <$> annoHole name
    <*> annoHole (pure [])

lit :: Parser (Expr Name)
lit = attachAnno $
  Lit emptyAnno <$> annoHole rawLit

rawLit :: Parser Lit
rawLit = try decimalLit <|> intLit <|> stringLit

list :: Parser (Expr Name)
list = do
  threshold <- listItemThreshold TKList
  attachAnno $
    List emptyAnno
      <$  annoLexeme (spacedKeyword_ TKList)
      <*> annoHole (lsepBy (`blockElement` threshold) (spacedSymbol_ TComma))

concatExpr :: Parser (Expr Name)
concatExpr = do
  threshold <- listItemThreshold TKConcat
  attachAnno $
    Concat emptyAnno
      <$  annoLexeme (spacedKeyword_ TKConcat)
      <*> annoHole (lsepBy (`blockElement` threshold) (spacedSymbol_ TComma))

-- | Pick the indent threshold for items inside a `LIST …` / `CONCAT …`
-- block based on whether the first item sits on the same line as the
-- keyword.
--
--   Same line  (`LIST 1, 2, 3`): keep the keyword's own column as the
--     threshold so items must be deeper than the keyword (matches the
--     historical behaviour, including how WHERE clauses bubble up to
--     the surrounding expression rather than being absorbed by the
--     last item).
--
--   Next line  (`LIST\n  1, 2, 3`): the first item is to the LEFT of
--     the keyword's column. Lower the threshold to one column below
--     the first item so the item itself still passes `indentedExpr`'s
--     `> p` check, but anything outdented further (including a
--     trailing WHERE) still bubbles out.
--
-- Implementation lookahead-only — the keyword and the first item are
-- not consumed here; the caller does that via the usual lexeme
-- machinery.
listItemThreshold :: TKeywords -> Parser Pos
listItemThreshold tk = do
  keywordCol <- Lexer.indentLevel
  keywordLine <- currentLine
  -- Peek past the keyword + its trailing whitespace to inspect the
  -- first non-blank token's position. We do this without consuming
  -- input by wrapping in `lookAhead`.
  lookAhead $ do
    _ <- plainToken (TKeywords tk)
    _ <- spaces
    firstItemLine <- currentLine
    firstItemCol <- Lexer.indentLevel
    pure $ if firstItemLine == keywordLine
             then keywordCol
             else mkPos (max 1 (unPos firstItemCol - 1))

-- | The bullet marker. @•@ (U+2022) has no arithmetic meaning, so it is
-- unambiguous everywhere — including as a function argument, which is what lets
-- bullet children nest under a constructor. (An earlier @-@ marker was dropped:
-- @-@ doubles as binary subtraction, so an indented @- x@ collides with a
-- wrapped subtraction continuation and could not be used in argument position.
-- Rather than ship two markers with different reach, @•@ is the only bullet.)
bulletMarker :: TokenType
bulletMarker = TSymbols TBullet

-- | Lookahead guard: are we at an offside @•@ bullet marker — a @•@ followed
-- by at least one space and a body token on the SAME line? Consumes nothing.
bulletAhead :: Parser ()
bulletAhead = void $ lookAhead $ do
  markLine <- currentLine
  _        <- plainToken bulletMarker
  sp       <- spaces
  bodyLine <- currentLine
  guard (not (null sp) && bodyLine == markLine)

-- | A block of offside @•@ bullets aligned at a common column, desugaring to
-- the same 'List' node as a @LIST@ literal:
--
-- >   • a
-- >   • b
--
-- is @LIST a, b@.
bulletBlock :: Parser (Expr Name)
bulletBlock = do
  bulletAhead
  blockCol <- Lexer.indentLevel
  attachAnno $
    List emptyAnno
      <$> annoHole (someLinesPos blockCol bulletItem)

-- | A single bullet: a line-leading @•@ marker, then a full expression as the
-- body. The body threshold is the marker's column, so 'indentedExpr' admits
-- the same-line body and any deeper continuation. The @•@ marker token is
-- prepended to the item's annotation (mirroring how 'lsepBy' folds a
-- separator into an item) so that exact-printing round-trips the bullet
-- syntax rather than dropping the marker.
bulletItem :: Pos -> Parser (Expr Name)
bulletItem markCol = do
  bulletAhead
  mark <- spacedToken_ bulletMarker
  e    <- indentedExpr markCol
  pure $ setAnno (fixAnnoSrcRange $ mkSimpleEpaAnno (lexToEpa mark) <> getAnno e) e

intLit :: Parser Lit
intLit =
  attachAnno $
    NumericLit emptyAnno
      <$> annoEpa (spacedToken (#_TLiterals % #_TIntLit % _2 % Optics.to fromIntegral) "Numeric Literal")

decimalLit :: Parser Lit
decimalLit =
  attachAnno $
    NumericLit emptyAnno
      <$> annoEpa (spacedToken (#_TLiterals % #_TRationalLit % _2) "Float Literal")

stringLit :: Parser Lit
stringLit =
  attachAnno $
    StringLit emptyAnno
      <$> annoEpa (spacedToken (#_TLiterals % #_TStringLit % _2) "String Literal")

-- Note: The `...` syntax is now handled by `implicitAndCont` as syntactic sugar for AND.
-- String literals in boolean context are converted to Inert nodes during type checking.

-- | A name, or a name applied with @OF@ to arguments separated by commas.
-- A name followed by its arguments without @OF@ is a 'phrase'.
app :: Parser (Expr Name)
app = do
  current <- Lexer.indentLevel
  -- In the duration slot of a WITHIN, @OF@ is the deadline's anchor (see
  -- 'Env' and 'deadlineBy'), so a bare name there takes juxtaposed arguments
  -- only: @WITHIN period OF THE JOIN@ is the nullary @period@ anchored at
  -- the join, not @period@ applied to @THE@.
  anchorSlot <- asks (.ofIsAnchor)
  attachAnno do
    fname <- annoHole name
    args <-
      ( (if anchorSlot then empty else annoLexeme (spacedKeyword_ TKOf))
          *> annoHole (lsepBy1 (`blockElement` current) (spacedSymbol_ TComma))
      )
        <|> annoHole (pure [])
    pure (App emptyAnno fname args)

namedApp :: Parser (Expr Name)
namedApp = do
  attachAnno $
    AppNamed emptyAnno
    <$> annoHole name
    <*> (   annoLexeme (spacedKeyword_ TKWith) *> annoHole (lsepBy1 namedExpr (spacedSymbol_ TComma))
        -- @T WITHAL@ (TYPICALLY-ONE-BEHAVIOUR-SPEC.md T1, ARCHAISM): the same
        -- node as @T WITH …@ with nothing written after the keyword. The
        -- checker fills it exactly as it fills a @WITH@ that omits fields, so
        -- no consumer needs to know the spelling; the printer reads it back
        -- off the empty written list ('L4.Print'). Standalone on purpose: a
        -- field after it is not parsed here, so it is a parse error at the
        -- enclosing level, and an override is spelled @WITH@.
        <|> annoLexeme (spacedKeyword_ TKWithal) *> annoHole (pure [])
        )
    <*> pure Nothing

-- | Record update: @\<base\> BUT WITH f IS v, …@ (RECORD-UPDATE-SPEC R2/R3).
--
-- The @BUT@ token is what decides this production against 'namedApp', with one
-- token of lookahead and without consulting name resolution or types — which is
-- the whole of R2.1. Everything after @BUT WITH@ is the field list 'namedApp'
-- already parses, so construction and update read identically from @WITH@
-- onwards.
--
-- The base is a bare name (here) or a bracketed expression (R5;
-- 'parenExprOrProjection', which has already parsed the bracket when it finds
-- the @BUT@, so that no bracket is read twice: MATRYOSHKA). An unbracketed
-- general base — @alice's spouse BUT WITH …@ — is deliberately NOT admitted in
-- v1: it needs a precedence ruling for @'s@ against @BUT WITH@ that nobody has
-- designed, and it fails loudly (the @BUT@ is left unconsumed) rather than
-- parsing as something else.
--
-- The backtracking is confined to the name, by a lookahead for @BUT@: once that
-- token is there the production is COMMITTED, so a mistake inside the field
-- list is reported where it is. The lookahead is 'hidden' so that @BUT@ does
-- not join the "expecting" list of unrelated parse errors after a name.
namedUpdate :: Parser (Expr Name)
namedUpdate =
  updateOf =<< try (nameAsApp App <* butAhead)

butAhead :: Parser ()
butAhead = void (lookAhead (hidden (spacedKeyword_ TKBut)))

-- | The @BUT WITH f IS v, …@ that follows a base already parsed.
updateOf :: Expr Name -> Parser (Expr Name)
updateOf base =
  attachAnno $
    Update emptyAnno
    <$> annoHole (pure base)
    <*  annoLexeme (spacedKeyword_ TKBut)
    <*  annoLexeme (spacedKeyword_ TKWith)
    <*> annoHole (lsepBy1 namedExpr (spacedSymbol_ TComma))
    <*> pure Nothing

namedExpr :: Pos -> Parser (NamedExpr Name)
namedExpr current =
  attachAnno $
    MkNamedExpr emptyAnno
      <$> annoHole   name
      <*  annoLexeme separator
      <*  optional (tryParser (article <* wrapAnnoParser (WithAnno [] <$> notFollowedBy lifecycleNoun)))
      <*> annoHole   (indentedExpr current)
  where
    -- @WITH x IS THE JOIN@ passes the lifecycle value (§2.6 B1, 2026-10-24),
    -- so the optional article must not eat its @THE@. The same for @THE TIME
    -- OF THE ACTION@, but only in full: @THE TIME@ alone is still an article
    -- and a name.
    lifecycleNoun =
      choice (map (void . spacedToken_ . TIdentifiers . TIdentifier) ["JOIN", "DEADLINE", "ARMING"])
        <|> try
          (   void (spacedToken_ (TIdentifiers (TIdentifier "TIME")))
           *> spacedKeyword_ TKOf *> spacedKeyword_ TKThe
           *> void (spacedToken_ (TIdentifiers (TIdentifier "ACTION")))
          )

fetchExpr :: Parser (Expr Name)
fetchExpr = do
  current <- Lexer.indentLevel
  attachAnno $
    Fetch emptyAnno
      <$  annoLexeme (spacedKeyword_ TKFetch)
      <*> annoHole (indentedExpr current)

envExpr :: Parser (Expr Name)
envExpr = do
  current <- Lexer.indentLevel
  attachAnno $
    L4.Syntax.Env emptyAnno
      <$  annoLexeme (spacedKeyword_ TKEnv)
      <*> annoHole (indentedExpr current)

-- | @POST url headers body@. Its inputs are written one after another, as
-- the inputs in a row of a mixfix rule are, so each but the last is one item
-- ('item'): a name, a literal, a bracket or a field.
postExpr :: Parser (Expr Name)
postExpr = do
  current <- Lexer.indentLevel
  attachAnno $
    Post emptyAnno
      <$  annoLexeme (spacedKeyword_ TKPost)
      <*> annoHole (indented item current)
      <*> annoHole (indented item current)
      <*> annoHole (indentedExpr current)

-- | @RECORD <cell> IS <expr>@ (own ledger) and
-- @COMMIT|ATTEST <cell> IS <expr>@ (official record) — STATE-AS-LEDGER M1,
-- with an optional trailing @HENCE <expr>@ continuation (M5).
-- Both lower to the same 'Record' node; the keyword choice sets the
-- @isOfficial@ flag ('False' for @RECORD@, 'True' for @COMMIT@/@ATTEST@).
--
-- M5: the value is parsed with 'indentedExpr current', which STOPS at the
-- reserved @HENCE@ keyword (the deontic-followup parser relies on the same
-- property) and may not dedent past the RECORD, so the value never swallows
-- @HENCE k@. When a @HENCE@ follows, it is parsed into the 'Record' node's
-- optional continuation, making the write an event-free deontic step.
--
-- The HENCE *continuation* is parsed at the lenient block threshold @mkPos 1@
-- (exactly as top-level 'expr' is), NOT at @current@: in the idiomatic flat
-- chain the chained @HENCE@ sits to the LEFT of @RECORD@ (aligned with the
-- enclosing obligation's @HENCE@s), so anchoring to the RECORD's own column
-- would wrongly reject it. @mkPos 1@ still halts cleanly at the next col-1 token
-- (e.g. a following @#TRACE@ or top-level declaration).
-- NOTE on exactprint hole-ordering: the generic ToConcreteNodes traversal
-- (L4.Annotation) renders ONE holeFit per 'Record' constructor field, in
-- field-declaration order — mParty, cell, val, isOfficial, mHence
-- (Syntax.hs ~240) — and 'flattenConcreteNodes' pops one holeFit per
-- 'AnnoHole' in this node's surface-ordered anno payload. Correct round-trip
-- therefore REQUIRES exactly one 'annoHole' per field, emitted in
-- field-declaration order. 'isOfficial :: Bool' renders to an empty surface
-- (Syntax.hs ~817) but STILL consumes a holeFit slot, so it gets a placeholder
-- 'annoHole (pure …)'. Keyword tokens (RECORD/COMMIT/ATTEST, IS) are
-- 'AnnoCsn' and do NOT consume holeFits, so they may be interleaved freely to
-- match the surface order. If anyone reorders the 'Record' fields in Syntax.hs,
-- the hole order below MUST move in lockstep (the ledger ep.goldens guard this).
recordOrCommitExpr :: Parser (Expr Name)
recordOrCommitExpr = do
  current <- Lexer.indentLevel
  attachAnno $ do
    -- mParty hole (field 1). Only RECORD takes the optional <party>'s recipient
    -- (the symmetric WRITE to RECALL <party>'s). COMMIT/ATTEST write the OFFICIAL
    -- record, which has no recipient: their mParty placeholder hole is forced to
    -- 'Nothing' WITHOUT calling recordRecipient, so the Record invariant
    -- (isOfficial ==> mParty == Nothing) stays genuinely parser-enforced,
    -- mirroring recallOfficialKw's OFFICIAL-vs-<party>'s split.
    (isOfficial, mParty) <-
          ((\mp -> (False, mp)) <$> (annoLexeme (spacedKeyword_ TKRecord) *> recordRecipient))
      <|> ((True, Nothing) <$ annoLexeme (spacedKeyword_ TKCommit) <* annoHole (pure (Nothing :: Maybe (Expr Name))))
      <|> ((True, Nothing) <$ annoLexeme (spacedKeyword_ TKAttest) <* annoHole (pure (Nothing :: Maybe (Expr Name))))
    cell  <- annoHole cellExpr                                -- cell hole (field 2)
    _     <- annoLexeme (spacedKeyword_ TKIs)
    -- A rule in the value leaves a HENCE on its first line to mHence below,
    -- as it did before smucclaw/l4-ide#1074 ('standAside').
    val   <- annoHole (standingAside (indentedExpr current))  -- val hole (field 3)
    _     <- annoHole (pure isOfficial)                       -- isOfficial placeholder hole (field 4)
    mHence <- optionalWithHole (hence (mkPos 1) <|> implicitSeq current)  -- mHence hole (field 5)
    pure (Record emptyAnno mParty cell val isOfficial mHence)

-- | The optional /recipient/ qualifier of a @RECORD@ (an @ADVISE@ write) — the
-- symmetric WRITE to 'recallPartyAtom'\'s cross-party READ. @RECORD q's <cell> IS <v>@
-- writes into party @q@'s OWN ledger. We reuse the EXACT party atom ('partyAtom',
-- a bare 'name' wrapped as a @Var@ / @App … []@ so it is name-resolved as a
-- PARTY), with @try (… <* lookAhead genitive)@ so that — absent a following @'s@
-- — it backtracks and the token falls through to 'cellExpr'. No new keyword.
-- Only @RECORD@ takes this qualifier (see 'recordOrCommitExpr'); @COMMIT@/@ATTEST@
-- write the official record, which has no recipient, so they reject a
-- @<party>'s@ qualifier at parse time. That makes the 'Record' invariant
-- @isOfficial ==> mParty == Nothing@ genuinely parser-enforced (mirroring
-- 'recallOfficialKw'\'s @OFFICIAL's@-vs-@<party>'s@ split).
-- The fallthrough (absent recipient) must STILL emit exactly one (empty)
-- mParty hole so the unqualified RECORD slots its mParty field correctly under
-- the generic exactprint traversal (same fix shape as 'optionalWithHole').
recordRecipient :: AnnoParser (Maybe (Expr Name))
recordRecipient =
      (Just <$> (annoHole (try (partyAtom <* lookAhead genitive))
                  <* annoLexeme genitive))
  <|> annoHole (pure Nothing)
  where
    genitive = spacedToken_ (TIdentifiers TGenitive)

-- | A bare party reference (a @Var@ / @App … []@) used by the @<party>'s@
-- qualifier of RECORD and RECALL. Built via 'attachAnno' so the name token is
-- captured into the 'App' node's OWN anno (a hole) — WITHOUT this the App
-- renders empty and exactprint drops the party on round-trip. The party is
-- name-resolved exactly like any other reference.
partyAtom :: Parser (Expr Name)
partyAtom =
  attachAnno $
    (\fname -> App emptyAnno fname []) <$> annoHole name

-- | @RECALL [<party>'s | OFFICIAL's] <cell>@ — STATE-AS-LEDGER M1.5 + M4.5.
-- Reads a cell back from a ledger, yielding @MAYBE a@. The cell uses the SAME
-- 'cellExpr' surface as RECORD/COMMIT/ATTEST (a backtick ident or a string
-- literal), so a read and a write name a cell the same way.
--
-- After @RECALL@ we parse an OPTIONAL qualifier (M4.5), then the cell:
--
--   * @OFFICIAL's@      => @(Nothing, True)@  — read the shared OFFICIAL record.
--   * @<party>'s@       => @(Just party, False)@ — read another party's OWN ledger.
--     The party is a minimal name atom (NOT a full expression), wrapped as a
--     @Var@ ('App' with no args), so it is name-resolved exactly like a PARTY.
--   * (no qualifier)    => @(Nothing, False)@ — read the CURRENT party's own ledger.
--
-- Disambiguation: @OFFICIAL@ is a reserved, case-sensitive keyword (@TKOfficial@),
-- tried first.
-- The party branch uses @try (name <* TGenitive)@ so that, absent a following
-- @'s@, it backtracks and the token is parsed as the cell instead (a backtick
-- 'cellExpr' name and a backtick party 'name' otherwise overlap). 'cellExpr'
-- being restrictive (backtick/string) keeps it from colliding with the cell.
-- NOTE on exactprint hole-ordering: 'ReadCell' fields are mParty, isOfficial,
-- mode, cell (Syntax.hs ~266); the generic traversal renders one holeFit per
-- field in THAT order, so we must emit exactly one 'annoHole' per field in field
-- order — even though the SURFACE order is @RECALL [ALL] [OFFICIAL's|q's] cell@.
-- 'isOfficial :: Bool' and 'mode :: RecallMode' render to empty surface
-- (Syntax.hs ~814/~817) but STILL consume a holeFit each, so they get
-- placeholder holes. The ALL / OFFICIAL's / q's keyword tokens are 'AnnoCsn'
-- (do NOT consume holeFits) and are emitted in their surface positions. We
-- therefore emit the field holes in field order while keeping the ALL /
-- OFFICIAL's / q's keyword tokens in their surface positions. The try/back-
-- tracking of the OFFICIAL's-vs-q's-vs-none split and ALL-vs-none is preserved
-- by 'recallModeKw' / 'recallPartyAtom' / 'recallOfficialKw'.
recallExpr :: Parser (Expr Name)
recallExpr =
  attachAnno $ do
    _    <- annoLexeme (spacedKeyword_ TKRecall)
    -- SURFACE order is @RECALL [ALL] [OFFICIAL's|q's] cell@; FIELD order is
    -- mParty, isOfficial, mode, cell. Keyword tokens (ALL, OFFICIAL, 's) are
    -- 'AnnoCsn' and do NOT consume holeFits, so we emit ALL first (its surface
    -- position) while keeping the four field holes in field order. The party-atom
    -- 'q' is itself the mParty hole; its 's genitive is an adjacent token. The
    -- 'OFFICIAL' keyword + 's render adjacent to the (empty) isOfficial hole.
    mode <- recallModeKw                        -- emits the ALL keyword token (no hole)
    -- mParty hole (field 1): the q's party atom, or empty when OFFICIAL's/none.
    mParty <- recallPartyAtom
    -- isOfficial hole (field 2): empty placeholder; the OFFICIAL's tokens render here.
    isOff  <- recallOfficialKw
    _    <- annoHole (pure mode)                -- mode placeholder hole (field 3)
    cell <- annoHole cellExpr                   -- cell hole (field 4)
    pure (ReadCell emptyAnno mParty isOff mode cell)

-- | A read of the norm log (NORM-LOG-SPEC N4b, option A, built by Claude
-- 2026-11-24 as the card's fallback, pending Meng's review):
--
-- > OUTSTANDING (PARTY patron MUST `return` _) [AS OF e]
-- > EVER FAILED (PARTY _ MUST pay _ UNDER LEST)
-- > UNCURED (...)  |  REPAIRED (...)  |  PERFORMED (...)  |  EXERCISED (...)
-- > LAPSED (...)  |  VIOLATED (...)  |  KEPT (...)
--
-- One word for each state the log keeps (Meng's rulings of 2026-12-26 on the
-- cards CURED and STATES); 'L4.Syntax.readWordText' is the one table of them.
--
-- The phrases are not reserved words: they are matched by SPELLING, as the
-- lifecycle nouns are ('lifecycleWords'), so a program may still name a value
-- @OUTSTANDING@. The read is entered only when the words are followed by
-- @( PARTY@, a bearer and a modal ('readHead'); once entered, a mistake in the
-- pattern is an error of its own and not a retreat to application. A text that
-- parsed before parses as it did, except one that names a function like a
-- phrase and applies it to a bracketed regulative (@PARTY x MUST ...@), which
-- is now a read.
--
-- Hole order is the field order of 'ReadNorm': phrase, its marker name, bearer, modal, the
-- action's constructor, the count of @_@, the branch, the @AS OF@ instant.
-- The phrase, the modal, the count and the branch are placeholders, and the
-- words and the @_@s are tokens of the node's own 'Anno'.
readNormExpr :: Parser (Expr Name)
readNormExpr = do
  -- hidden: the four phrases are spelled as identifiers and are a read only
  -- before @( PARTY@, so they must not join the "expecting" list of every
  -- parse error that stops where an expression could start (the corpus's
  -- parse-error goldens record that list).
  hidden (try (lookAhead readHead))
  attachAnno do
    word <- readWordTokens
    _    <- annoHole (pure word)
    phraseName <- annoHole (pure (MkName emptyAnno (NormalName (readWordText word))))
    _    <- annoLexeme (spacedSymbol_ TPOpen)
    _    <- annoLexeme (spacedKeyword_ TKParty)
    mParty <-
          (Nothing <$ annoLexeme (spacedSymbol_ TUnderscore) <* annoHole (pure (Nothing :: Maybe (Expr Name))))
      <|> (Just <$> annoHole (try partyAtom <|> parenExpr))
    modal <- readModal
    _    <- annoHole (pure modal)
    con  <- annoHole name
    ws   <- many (annoLexeme (spacedSymbol_ TUnderscore))
    _    <- annoHole (pure (length ws))
    narrowed <- readBranchTokens
    _    <- annoHole (pure narrowed)
    _    <- annoLexeme (spacedSymbol_ TPClose)
    asOf <- optionalWithHole
      (tryParser (annoLexeme (spacedKeyword_ TKAs) *> annoLexeme (spacedKeyword_ TKOf)) *> annoHole atomicExpr')
    pure (ReadNorm emptyAnno word phraseName mParty modal con (length ws) narrowed asOf)

-- | A @_@ where an expression is expected. The lexer makes it a token only for
-- the read pattern (NORM-LOG-SPEC N4b, condition 1; built by Claude 2026-11-24,
-- pending Meng's review), so anywhere else it is refused here by name, and
-- not left to a bare "unexpected". It is the last alternative of 'baseExpr'',
-- so it fires only where nothing else can take the token.
wildcardOutsideRead :: Parser (Expr Name)
wildcardOutsideRead = do
  -- hidden, for the same reason: @_@ is refused here, so it is not something
  -- the parser "expects", and naming it in the list would invite it.
  void (hidden (try (lookAhead (spacedSymbol_ TUnderscore))))
  fancyFailure $ Set.singleton $ ErrorFail $ Text.unpack $ Text.unlines
    [ "A bare _ is the wildcard of a norm-log read pattern, and it means nothing anywhere else."
    , "Write it inside a read, as in  OUTSTANDING (PARTY patron MUST `return` _);"
    , "to leave an input unused, give it a name."
    ]

-- | What makes a text a read: a phrase, @(@, @PARTY@, the bearer, a modal.
-- The modal is part of it so that a function a program has named like a phrase,
-- applied to a bracketed event (@PARTY x DOES y AT 1@), is still an
-- application: an event has no modal.
readHead :: Parser ()
readHead = do
  _ <- unwrapAnnoParser readWordTokens
  _ <- spacedSymbol_ TPOpen
  _ <- spacedKeyword_ TKParty
  _ <- void (spacedSymbol_ TUnderscore) <|> void (try partyAtom <|> parenExpr)
  void (unwrapAnnoParser readModal)

-- | The four phrases, as the tokens they are spelled with.
readWordTokens :: AnnoParser ReadWord
readWordTokens =
      tryParser (ReadEverFailed <$ (word "EVER" *> word "FAILED"))
  <|> ReadUncured <$ word "UNCURED"
  <|> ReadRepaired <$ word "REPAIRED"
  <|> ReadOutstanding <$ word "OUTSTANDING"
  <|> ReadPerformed <$ word "PERFORMED"
  <|> ReadExercised <$ word "EXERCISED"
  <|> ReadLapsed <$ word "LAPSED"
  <|> ReadViolated <$ word "VIOLATED"
  <|> ReadKept <$ word "KEPT"
  where
    word = annoLexeme . spacedToken_ . TIdentifiers . TIdentifier

-- | The modal of a read pattern. @SHANT@ and @MUST NOT@ are one modal, as
-- they are in a rule.
readModal :: AnnoParser DeonticModal
readModal = asum
  [ annoLexeme (spacedKeyword_ TKMust) *>
      (DMustNot <$ annoLexeme (spacedKeyword_ TKNot) <|> pure DMust)
  , DMay     <$ annoLexeme (spacedKeyword_ TKMay)
  , DMustNot <$ annoLexeme (spacedKeyword_ TKShant)
  ]

-- | @UNDER LEST@, @UNDER HENCE@, or neither.
readBranchTokens :: AnnoParser ReadBranch
readBranchTokens =
      tryParser (annoLexeme (spacedToken_ (TIdentifiers (TIdentifier "UNDER")))
                  *> (ReadUnderLest  <$ annoLexeme (spacedKeyword_ TKLest)
                      <|> ReadUnderHence <$ annoLexeme (spacedKeyword_ TKHence)))
  <|> pure ReadAnyBranch

-- | The optional @ALL@ collect-all marker — emits ONLY the ALL keyword token
-- (no hole). Mode field hole is emitted in field order by 'recallExpr'.
recallModeKw :: AnnoParser RecallMode
recallModeKw =
      (RecallAll <$ annoLexeme (spacedKeyword_ TKAll))
  <|> pure RecallLast

-- | The optional @q's@ party atom of a RECALL: emits the mParty field hole
-- (field 1) holding the party atom, with the 's genitive as an adjacent token.
-- Absent a following @'s@ it backtracks (the token falls through to the cell)
-- and emits an empty mParty hole. OFFICIAL's is handled separately by
-- 'recallOfficialKw', so this only matches a bare @<party>'s@.
recallPartyAtom :: AnnoParser (Maybe (Expr Name))
recallPartyAtom =
      (Just <$> (annoHole (try (partyAtom <* lookAhead genitive))
                  <* annoLexeme genitive))
  <|> annoHole (pure Nothing)
  where
    genitive = spacedToken_ (TIdentifiers TGenitive)

-- | The optional @OFFICIAL's@ qualifier of a RECALL: emits the isOfficial field
-- hole (field 2, empty surface) with the OFFICIAL keyword + 's genitive rendered
-- adjacent as tokens. Tried with backtracking; @OFFICIAL@ is a reserved keyword.
recallOfficialKw :: AnnoParser Bool
recallOfficialKw =
      tryParser (annoLexeme (spacedKeyword_ TKOfficial)
                  *> annoLexeme (spacedToken_ (TIdentifiers TGenitive))
                  *> annoHole (pure True))
  <|> annoHole (pure False)

-- | The cell (path) of a RECORD/COMMIT/ATTEST. For M1 it is a string-keyed
-- path, so we accept either a backtick-quoted identifier (e.g. @`x`@) or a
-- plain string literal, lowering BOTH to a 'StringLit'. This keeps the cell
-- out of name resolution: it is data (a key), not a variable reference.
cellExpr :: Parser (Expr Name)
cellExpr =
  attachAnno (Lit emptyAnno <$> annoHole cellLit)

cellLit :: Parser Lit
cellLit =
      attachAnno (StringLit emptyAnno <$> annoEpa (spacedToken (#_TIdentifiers % #_TQuoted) "quoted cell name"))
  <|> stringLit

-- | @NOT@ binds tighter than @AND@, @OR@, @IMPLIES@, @UNLESS@, @RAND@ and
-- @ROR@, and looser than the comparisons, arithmetic and application
-- (SET-OPERATORS-SPEC §18.4, R-NOT-2, ruled 2026-12-17; Python's placement).
-- So @NOT a AND b@ is @(NOT a) AND b@, and @NOT n EQUALS 0@ is
-- @NOT (n EQUALS 0)@. See 'notOperand' for the operand, and for the label
-- idiom that stays inside it.
--
-- Until R-NOT-2 the operand was a layout scope ('indentedExpr' on the @NOT@'s
-- column): every operator to the right of the @NOT@, of any precedence, was
-- inside it (§18.1). 'noteNotReachChange' warns where that made a difference.
negation :: Parser (Expr Name)
negation = do
  current <- Lexer.indentLevel
  notLine <- currentLine
  e <- attachAnno $
    Not emptyAnno
      <$  annoLexeme (spacedKeyword_ TKNot)
      <*  optional (annoLexeme (spacedKeyword_ TKOf))
      <*> annoHole (notOperand notLine current)
  noteNotReachChange current e
  pure e

-- | The loosest precedence ('operator') that a @NOT@'s operand contains: the
-- comparisons, @FOLLOWED BY@ and arithmetic. Everything looser (@AND@, @OR@,
-- @IMPLIES@, @UNLESS@, @RAND@, @ROR@) is left to the expression the @NOT@ is
-- in, which sees @NOT a@ as one operand.
notOperandPrio :: Prio
notOperandPrio = 4

-- | An 'operator' of at least the given precedence.
operatorAtLeast :: Prio -> Parser (Prio, Assoc, Expr Name -> Expr Name -> Expr Name)
operatorAtLeast minPrio = do
  r@(prio, _, _) <- operator
  guard (prio >= minPrio)
  pure r

-- | What a @NOT@ negates: an operand chain whose operators are all at least
-- as tight as the comparisons ('operandChain'), grouped by 'combine' under
-- the same layout rules as any expression. Its continuations must sit right
-- of the @NOT@'s column ('cont'), so a comparison on a later line at or left
-- of the @NOT@ is not negated, as before. A @WHERE@ further right than the
-- @NOT@ belongs to the operand, as it did under the layout scope: the names it
-- binds are read by the operand and by nothing else, so @z AND NOT z@ with
-- @WHERE z MEANS b@ under the @NOT@ reads the outer @z@ in the first operand.
-- (A first draft left every @WHERE@ to the enclosing expression, which moved
-- those names out of the operand: silent.)
--
-- The label idiom of encoded statutes, @NOT "(3)" ... x@, keeps its meaning
-- @NOT ("(3)" AND x)@ (R-NOT-2, Q2 (b)): see 'labelledOperand'. @notLine@ is
-- the line of the @NOT@ keyword.
notOperand :: Pos -> Pos -> Parser (Expr Name)
notOperand notLine p =
  withIndent GT p $ \ _ -> do
    e <- labelledOperand notLine p <|> tightOperand (phrase (EndsByLayout p)) p
    mw <- optional (whereExpr p)
    pure (maybe id id mw e)

-- | An operand chain, in the sense of 'notOperand', from the given head.
tightOperand :: Parser (Expr Name) -> Pos -> Parser (Expr Name)
tightOperand = operandChain notOperandPrio

-- | A head and continuations whose operators have at least the given
-- precedence, grouped by 'combine'. Each continuation must sit right of the
-- given column ('cont').
operandChain :: Prio -> Parser (Expr Name) -> Pos -> Parser (Expr Name)
operandChain minPrio headP p = do
  l <- currentLine
  e <- headP
  efs <- many (cont (operatorAtLeast minPrio) (phrase (EndsByLayout p)) p)
  combineNoted l e efs

-- | A string label directly after @NOT@, the connective that joins it to what
-- it labels, and everything that connective joins: @NOT "(3)" ... x@ is
-- @NOT ("(3)" ... x)@, as it was when the operand was a layout scope (R-NOT-2,
-- Q2 (b), the house style of @doc/concepts/reviewing/reviewing-encoded-law.md@
-- and the seven sites of @regcf-denovo.l4@).
--
-- Ruled 2026-12-17 (trigger word UMBRELLA, typed in the GM session at
-- 01:32:48Z), on Q2 (b): the node a label labels is everything the label's
-- connective joins, across lines, including a block indented under the label.
-- The label heads ONE operator chain, grouped by 'combine' under the same
-- layout rules as any expression, so that the grouping is the one the layout
-- scope gave it: @NOT "(3)" UNLESS a@ with an @AND b@ on a deeper line, left
-- of the @UNLESS@, is @NOT (("(3)" UNLESS a) AND b)@, and @NOT "(3)"@ with
-- @... a@ and @... b@ on deeper lines is @NOT ("(3)" AND a AND b)@.
--
-- What goes into the chain: every continuation right of the @NOT@ whose
-- connective is at least as tight as the label's own, and every continuation
-- on a LATER line than the @NOT@, whatever its precedence: an @OR b@ indented
-- under @... a@ is part of the block the label heads. A looser connective on
-- the @NOT@'s own line is outside: @NOT "(3)" ... x OR y@ is
-- @(NOT ("(3)" ... x)) OR y@ (the old scope refused that line). A @NOT@ with no
-- label is tight. This is the one place the ruling is read, so that it can be
-- reverted on its own.
--
-- A label is an inert string, true in an @AND@ and false in an @OR@
-- ('L4.TypeCheck.setInertContext'), so @(NOT "(3)") ... x@ is not an error:
-- it is @FALSE@, and silent. That is why the rule covers every connective
-- that joined a label under the old scope and not only the ellipsis
-- (assumed, not ruled: the ruling spells the idiom with @...@, and the old
-- 'L4.Lint.NotReach' let a label through before @AND@, @OR@, @IMPLIES@ and
-- @UNLESS@ as well), and a label in brackets, as that lint did. The
-- connective may be on a later line, deeper than the @NOT@, as in
-- @cp-g5-falsidade-documental.l4@ in commons; the node may be a bracket that
-- runs onto deeper lines. A run of labels is read the same way:
-- @NOT "(a)" ... "(1)" ... x@ is @NOT ("(a)" ... ("(1)" ... x))@.
labelledOperand :: Pos -> Pos -> Parser (Expr Name)
labelledOperand notLine p = try do
  l <- currentLine
  lbl <- labelHead
  joint@MkCont{_prio = labelPrio} <- cont labelConnective (phrase (EndsByLayout p)) p
  more <- many (cont (connectiveFrom labelPrio) (phrase (EndsByLayout p)) p)
  pure (combine End l lbl (joint : more))
  where
    labelConnective = do
      r@(prio, _, _) <- operator
      guard (prio < notOperandPrio)
      pure r
    -- as tight as the label's connective, or on a later line than the NOT
    connectiveFrom labelPrio = do
      line <- currentLine
      r@(prio, _, _) <- operator
      guard (prio >= labelPrio || unPos line > unPos notLine)
      pure r

-- | The label: a string, or a string in brackets (the old lint took
-- @NOT ("(3)") ... x@ for the same idiom).
labelHead :: Parser (Expr Name)
labelHead =
      attachAnno (Lit emptyAnno <$> annoHole stringLit)
  <|> try (paren labelHead)

-- | The transition warning of R-NOT-2 (Q3): the written @NOT@ just parsed is
-- followed by a connective that starts on a later line than the @NOT@ and
-- further right than it. Under the layout rule that connective was inside the
-- @NOT@; now it is outside, and the program means something else without a
-- diagnostic. The next token is all that is looked at, so nothing is parsed
-- twice. "A later line" is a later line than the @NOT@ keyword's, not than the
-- end of its operand: a connective on the @NOT@'s own line was refused by the
-- check this replaces ('L4.Lint.NotReach', before R-NOT-2), so it changes
-- nothing that ever checked, and one on a later line was not refused.
--
-- A @NOT@ whose operand ends in a @WHERE@ is not warned. The layout scope ended
-- at its @WHERE@, so a connective after it was never inside the @NOT@, and
-- the reading has not changed (a review found the warning false there).
noteNotReachChange :: Pos -> Expr Name -> Parser ()
noteNotReachChange current e = case e of
  Not _ (Where {}) -> pure ()
  Not _ operand
    | Just r <- rangeOf e -> do
        mnext <- optional (try (lookAhead (spaceOrAnnotations *> anySingle)))
        case mnext of
          Just tok
            -- a ditto (@^@) under a connective is that connective: 'computedPayload'
            | isConnectiveToken (computedPayload tok)
            , tok.range.start.line > r.start.line
            , tok.range.start.column > unPos current -> do
                inert <- onlyInertStrings current
                modify' $ addNotReachChange $
                  Resolve.WithSpan
                    (MkSrcSpan r.start tok.range.end)
                    (Resolve.MkNotReachChange operand (displayTokenType (computedPayload tok)) tok.range.start.line (not inert))
          _ -> pure ()
  _ -> pure ()

isConnectiveToken :: TokenType -> Bool
isConnectiveToken = \ case
  TKeywords k -> k `elem` [TKAnd, TKOr, TKImplies, TKUnless, TKRAnd, TKROr]
  TOperators o -> o `elem` [TAnd, TOr, TImplies]
  TSymbols s -> s `elem` [TEllipsis, TEllipsisOr]
  _ -> False

-- | Is all that the old scope would have taken after a @NOT@'s operand a run of
-- connectives of ONE family, each followed by a quoted string, and then the end
-- of that scope? Then only inert strings move out of the @NOT@: a string is the
-- identity of its connective (true in an @AND@, false in an @OR@), so the
-- rule's value cannot change, though the tree does. It is not so where the
-- strings meet a connective that is not an identity for them: @UNLESS@ negates
-- its right operand, so an inert string under it is not inert, and a run that
-- mixes @AND@ and @OR@ (@.. "s1" ... "s2"@) has strings that are true in one
-- and false in the other. Those, @IMPLIES@, @RAND@ and @ROR@ are 'False'.
-- Read off the tokens (a connective, a string, and the token after it),
-- looking ahead and consuming nothing, and a doubtful case is 'False', which
-- warns that the value may change. The scope ends at a token on a later line in
-- the @NOT@'s column or left of it, at a bracket or a comma that closes it, or
-- at @THEN@, @ELSE@ or @WHERE@.
onlyInertStrings :: Pos -> Parser Bool
onlyInertStrings current = fromMaybe False <$> optional (try (lookAhead (go Nothing)))
  where
    next = spaceOrAnnotations *> anySingle
    go family = do
      conn <- next
      guard (isConnectiveToken (computedPayload conn) && conn.range.start.column > unPos current)
      f <- maybe Applicative.empty pure (connectiveFamily (computedPayload conn))
      guard (maybe True (== f) family)
      str <- next
      guard (isStringToken (computedPayload str))
      after <- optional (try (lookAhead next))
      case after of
        Nothing -> pure True
        Just t
          | isConnectiveToken (computedPayload t) && t.range.start.column > unPos current -> go (Just f)
          | endsScope str t -> pure True
          | otherwise -> pure False
    isStringToken = \ case
      TLiterals TStringLit {} -> True
      _ -> False
    endsScope str t =
      (t.range.start.line > str.range.end.line && t.range.start.column <= unPos current)
        || case computedPayload t of
             TSymbols sym -> sym `elem` [TPClose, TComma]
             TKeywords k -> k `elem` [TKThen, TKElse, TKWhere]
             _ -> False

-- | The connectives for which an inert string is the identity: @AND@ and its
-- spellings are one family, @OR@ and its spellings the other.
data ConnectiveFamily = AndFamily | OrFamily
  deriving stock (Eq)

connectiveFamily :: TokenType -> Maybe ConnectiveFamily
connectiveFamily = \ case
  TKeywords TKAnd -> Just AndFamily
  TOperators TAnd -> Just AndFamily
  TSymbols TEllipsis -> Just AndFamily
  TKeywords TKOr -> Just OrFamily
  TOperators TOr -> Just OrFamily
  TSymbols TEllipsisOr -> Just OrFamily
  _ -> Nothing

lam :: Parser (Expr Name)
lam = do
  current <- Lexer.indentLevel
  attachAnno $
    Lam emptyAnno
      <$> annoHole givens
      <* annoLexeme (spacedKeyword_ TKYield)
      <*> annoHole (indentedExpr current)

ifthenelse :: Parser (Expr Name)
ifthenelse = do
  current <- Lexer.indentLevel
  attachAnno $
    IfThenElse emptyAnno
      <$  annoLexeme (spacedKeyword_ TKIf)
      <*> annoHole (indentedExpr current)
      <*  annoLexeme (spacedKeyword_ TKThen)
      <*> annoHole (inABranch (indentedExpr current))
      <*  annoLexeme (spacedKeyword_ TKElse)
      <*> annoHole (indentedExpr current)

-- NOTE: this is a bit subtle: each of the
-- indents is scoped over only one token,
-- so we need to be careful to apply it to
-- each of them
multiWayIf :: Parser (Expr Name)
multiWayIf = do
  current <- Lexer.indentLevel
  attachAnno do
    _ <- annoLexeme (spacedKeyword_ TKBranch)
    let ind = flip indented' current
    MultiWayIf emptyAnno
      <$> annoHole (many (parseGuardedExpr current))
      <*> ind do
        annoLexeme (spacedKeyword_ TKOtherwise)
          *> annoHole (indentedExpr current)

parseGuardedExpr :: Pos -> Parser (GuardedExpr Name)
parseGuardedExpr pos = attachAnno $
  MkGuardedExpr emptyAnno
    <$> ind do
       annoLexeme (spacedKeyword_ TKIf)
        *> annoHole (indentedExpr pos)
    <*> ind do
       annoLexeme (spacedKeyword_ TKThen)
        *> annoHole (inABranch (indentedExpr pos))
  where
  ind = flip indented' pos

regulative :: Parser (Expr Name)
regulative = attachAnno $
  Regulative emptyAnno <$> annoHole obligation

-- | Parse BREACH [BY party] [BECAUSE reason]
-- Terminal clause for explicit breach declaration
breach :: Parser (Expr Name)
breach = do
  current <- Lexer.indentLevel
  attachAnno $
    Breach emptyAnno
      <$  annoLexeme (spacedKeyword_ TKBreach)
      <*> optionalWithHole (annoLexeme (spacedKeyword_ TKBy) *> annoHole (indentedExpr current))
      <*> optionalWithHole (annoLexeme (spacedKeyword_ TKBecause) *> annoHole (indentedExpr current))

-- | Parse @REFUSE "message"@.
--
-- The message is a LITERAL, not an arbitrary expression. That is deliberate:
-- a refusal's reason is statically readable (so it can be reported without
-- running the program), and a literal payload means 'Refuse' needs no machine
-- 'Frame' to carry it. @REFUSE 42@ parses and is rejected by the type checker;
-- @REFUSE (something computed)@ does not parse.
--
-- The label keeps the parse error to the one thing that works: without it the
-- error lists the numeric literals too, which the type checker then refuses.
refuse :: Parser (Expr Name)
refuse = attachAnno $
  Refuse emptyAnno
    <$  annoLexeme (spacedKeyword_ TKRefuse)
    <*> annoHole (lit <?> "String Literal")

optionalWithHole :: HasSrcRange a => AnnoParser a -> AnnoParser (Maybe a)
optionalWithHole p = Just <$> p <|> annoHole (pure Nothing)

-- | A deonton: @PARTY p@ or @EVERY [Cast] v [IN roll] [WHO f]@, then the modal and
-- action, then the optional @AFTER@ \/ @WITHIN@-or-@BEFORE@ \/ @ONCE …@ \/
-- @HENCE@ \/ @LEST@ clauses.
--
-- The column of the head keyword (@PARTY@ or @EVERY@) is the layout threshold
-- for every body that follows, exactly as before the quantified form existed.
-- One hole per field, in field order ('L4.Syntax.Deonton').
--
-- The window's two edges are written in ONE order, opening then closing
-- (@AFTER 3 WITHIN 30@); the other order is a parse error that names the
-- order ('edgeOrderGuard'). Meng's "order carries meaning" idea — the two
-- orders reading as the two windows — was put and REJECTED on 2026-09-16 as
-- a footgun (EVERY-EACH-QUANTIFIER-SPEC §5.1.2): the two readings are told
-- apart by an anchor, not by word order.
--
-- __Which rule a @HENCE@ or @LEST@ belongs to__ (smucclaw/l4-ide#1068). A
-- rule has no closing token, so a rule nested in another's @HENCE@ or @LEST@
-- is still open when the next @HENCE@ or @LEST@ arrives. Columns decide:
--
--   * A rule's /clause column/ is the smallest column of its own keywords
--     (the modal, @AFTER@, @WITHIN@\/@BEFORE@, @ONCE@\/@UPON@, @HENCE@,
--     @LEST@) on lines below its head, or the head's column when there are
--     none.
--
--   * On its head line a rule takes any @HENCE@ or @LEST@. On a later line
--     ('ownsAt') it takes one written at its own clause column; otherwise
--     one written at the clause column of the rule it is nested in (the
--     'threshold' of its 'clauseCtx') ends it and goes to that rule;
--     otherwise it takes one written right of either of those two columns,
--     and one left of both ends it. So a rule whose clauses hang right of
--     the rules nested in it does not take their @HENCE@ or @LEST@, and a
--     tie (both rules' clauses at one column) goes to the nested rule, as it
--     always did.
--
--   * Only the clause column of the rule /immediately/ enclosing counts. In
--     a layout whose clause columns do not nest in order, a keyword that
--     lines up with a rule two levels out, while it is right of the clauses
--     of the rule one level out, stays with the innermost rule.
--
--   * One this rule takes by its column, on a later line, but whose slot
--     this rule has already used (a second @LEST@, a second @HENCE@, a
--     @HENCE@ after the @LEST@) is refused by name ('ownershipGuard') rather
--     than passed outward to a rule its column does not point at.
--
-- Before this, the keyword was taken with no column check and only the first
-- token of its body was checked ('indentedExpr'), so the innermost open rule
-- with that slot free took a @LEST@ written at the outer rule's clauses
-- whenever the first token of its body, on the keyword's line or a later one,
-- sat right of that rule's @PARTY@ or @EVERY@. Brackets reset the context
-- ('paren'), so a rule inside @( … )@ competes only with rules inside the same
-- brackets. Operators ('cont') still bind by the enclosing body's head column;
-- only @HENCE@ and @LEST@ use the clause column.
obligation :: Parser (Deonton Name)
obligation = do
  current <- Lexer.indentLevel
  headLine <- currentLine
  ctx <- asks (.clauseCtx)
  let
    thr = ctx.threshold

    -- The line and column of the next token; consumes and records nothing.
    peek :: AnnoParser (Pos, Pos)
    peek = noAnno ((,) <$> currentLine <*> Lexer.indentLevel)

    -- Fold a keyword's position into the clause column, if it is on a line
    -- below the head.
    foldCol :: Maybe Pos -> (Pos, Pos) -> Maybe Pos
    foldCol cc (line, col)
      | line > headLine = Just (maybe col (min col) cc)
      | otherwise = cc

    -- This rule's clause column, given its clause column so far.
    ownCol :: Maybe Pos -> Pos
    ownCol = fromMaybe current

    -- Does a HENCE or LEST at this position belong to this rule by its
    -- layout? See the haddock above; @cc@ is this rule's clause column so far.
    ownsAt :: Maybe Pos -> (Pos, Pos) -> Bool
    ownsAt cc (line, col)
      | line == headLine = True
      | col == ownCol cc = True
      | col == thr = False
      | otherwise = col > thr || col > ownCol cc

    -- An optional slot that starts with one of this rule's keywords: fold
    -- that keyword's position in only when the slot was there, since
    -- otherwise the next token belongs to something else.
    tracked :: Maybe Pos -> AnnoParser (Maybe a) -> AnnoParser (Maybe a, Maybe Pos)
    tracked cc slot = do
      pos <- peek
      r <- slot
      pure (r, if isJust r then foldCol cc pos else cc)

    -- See 'underEnding'.
    leftOfPartGuard :: [(String, TKeywords)] -> AnnoParser ()
    leftOfPartGuard edges = noAnno $ for_ ctx.underEnding \ lim -> do
      place <- getOffset
      (line, col) <- (,) <$> currentLine <*> Lexer.indentLevel
      when (line > headLine && col <= lim) do
        next <- optional (lookAhead (hidden (asum [ word <$ spacedKeyword_ kw | (word, kw) <- edges ])))
        for_ next \ word -> refuseEnding place EndingHenceUnclear $
          "This " <> word <> " stands left of the part that ends, so it is not clear if it is for the ending or for a rule in the part. "
            <> "What belongs to a rule in the part starts no further left than the part does, and what belongs to an ending line goes on that line."

    -- The HENCE or LEST slot. The keyword is looked at first, without
    -- 'hidden', so a missing one leaves the same expected-token hint the
    -- plain optional slot left. Exactly one hole on every path. The 'Bool'
    -- says whether the body starts with a bracket, for the refusal's advice
    -- ('ownershipGuard'): a rule in brackets cannot be written into after
    -- its @)@.
    clauseSlot :: NestedIn -> AnnoParser (Expr Name) -> Maybe Pos -> AnnoParser (Maybe (Expr Name), Maybe Pos, Bool)
    clauseSlot which slot cc = do
      let kw = case which of
            InHence -> TKHence
            InLest -> TKLest
      present <- noAnno (optional (lookAhead (spacedKeyword_ kw)))
      pos <- peek
      if isJust present && ownsAt cc pos
        then do
          let
            cc' = foldCol cc pos
            inner = ctx {threshold = ownCol cc', nestedIn = Just which, inBranch = False}
          bracketed <- noAnno (isJust <$> optional (try (lookAhead (hidden (spacedKeyword_ kw *> spacedSymbol_ TPOpen)))))
          body <- localAnno (\ e -> e { clauseCtx = inner }) slot
          pure (Just body, cc', bracketed)
        else do
          none <- annoHole (pure Nothing)
          pure (none, cc, False)

    -- See the haddock above: a HENCE or LEST that is this rule's by its
    -- column, but has no slot left.
    --
    -- On the head line, after both slots, a HENCE is refused here too, unless
    -- 'standAside' is set: then nothing outside can take it (each rule this
    -- one is nested in, inside the same brackets, has used the slot it is
    -- nested in, so each would refuse it as well: a second HENCE, or a HENCE
    -- after the LEST), and only this rule can say which rule the HENCE is on
    -- by the line it is written on (smucclaw/l4-ide#1074, F2). Where
    -- 'standAside' is set, the keyword is left outward as before #1074: to
    -- the continuation of a RECORD, to a rule whose action or edge this rule
    -- is in, or past a try to the rule outside, which refuses it by name.
    --
    -- A LEST there is refused too, whether or not 'standAside' is set, as the
    -- reference page says (a later LEST on one line belongs to the rule on
    -- that line), where it used to go to an enclosing rule with exit 0 when
    -- that rule's LEST was free (#1074, F1; ruled by Meng 2026-11-22:
    -- Clause Layout Rulings F1 A). Under a try the refusal is
    -- backtracked and the parse fails at the operator, naming nothing; that
    -- is still loud, where standing aside would hand the LEST to a rule
    -- outside silently.
    ownershipGuard :: String -> Maybe Pos -> Maybe (Expr Name) -> Bool -> Bool -> AnnoParser ()
    ownershipGuard hw cc henceP henceBracketed hasLest = noAnno do
      next <- optional (lookAhead (hidden (True <$ spacedKeyword_ TKHence <|> False <$ spacedKeyword_ TKLest)))
      pos@(line, col) <- (,) <$> currentLine <*> Lexer.indentLevel
      for_ next \ isHence -> do
        when ((line > headLine && ownsAt cc pos) || (line == headLine && headLineRefuses isHence)) $ do
          -- Is what follows the HENCE in brackets? For the advice on a HENCE
          -- after the LEST.
          nextBracketed <- isJust <$> optional (try (lookAhead (hidden (spacedKeyword_ TKHence *> spacedSymbol_ TPOpen))))
          fancyFailure (Set.singleton (ErrorCustom (ParseFailure (refusalKind isHence) (refusal isHence nextBracketed line col))))
        -- A HENCE or LEST on a later line, at or left of the column where
        -- the definition (or the brackets) this rule is in starts, with no
        -- rule around this one to take it: no rule can, so the parse would
        -- fail anyway, at the keyword, with a bare "unexpected". Say which
        -- rule it is near and where to write it instead (#1074, F3;
        -- ruled by Meng 2026-11-22: Clause Layout Rulings F3 A). Not
        -- where a rule outside the definition is still open ('ruleOutside'),
        -- nor where 'standAside' is set: there something outside may still
        -- take it (a RECORD's continuation, a rule whose edge this rule is
        -- in), or a try would backtrack the refusal.
        when (line > headLine && not (ownsAt cc pos) && isNothing ctx.nestedIn && not ctx.ruleOutside && not ctx.standAside) $ do
          nextBracketed <- isJust <$> optional (try (lookAhead (hidden (spacedKeyword_ TKHence *> spacedSymbol_ TPOpen))))
          fancyFailure (Set.singleton (ErrorCustom (ParseFailure HenceOrLestBelongsToNoRule (outsideRefusal isHence nextBracketed col))))
      where
        own = ownCol cc
        -- It fires at the definition's column, or left of both that column
        -- and this rule's clauses ('ownsAt'); the first sentence says so.
        outsideRefusal isHence nextBracketed col =
          "This " <> kwName <> " is at column " <> show (unPos col) <> ", so it is not part of "
            <> theRule <> ": on a later line, a " <> kwName <> " at column " <> show (unPos thr)
            <> ", where its definition starts (or column 1 inside brackets), \
               \or left of both that column and that rule's clauses, ends the rule." <> remedy
          where
            kwName = if isHence then "HENCE" else "LEST"
            remedy
              | isHence, isJust henceP = " That rule already has a HENCE, and a rule has one."
              | not isHence, hasLest = " That rule already has a LEST, and a rule has one."
              -- Moved before the LEST, a rule after the HENCE could take the
              -- LEST, as for the refusal of a HENCE after the LEST above.
              | isHence, hasLest =
                  " To make it that rule's HENCE, write it before that rule's LEST, in line with its clauses."
                    <> (if nextBracketed then "" else
                          " If what follows HENCE is a rule, or ends with one, put it in brackets, \
                          \or that rule can take the LEST.")
              -- A rule still open at the end of the HENCE would take a LEST
              -- at this rule's clauses when its own are there too, or
              -- hang left of them; brackets end it (consequences.md).
              | not isHence, openRuleAtEnd henceP henceBracketed =
                  " To make it that rule's LEST, put what follows its HENCE in brackets, and write the LEST at column "
                    <> show (unPos own) <> ", in line with that rule's clauses."
              | otherwise =
                  " To make it that rule's " <> kwName <> ", write it at column " <> show (unPos own)
                    <> ", in line with that rule's clauses."
        theRule =
          "the rule that starts with " <> hw <> " at line "
            <> show (unPos headLine) <> ", column " <> show (unPos current)
        -- Which refusal 'refusal' gives, for its code ('ParseFailure', a review
        -- addition of the port to main, #828).
        refusalKind isHence
          | isHence && isNothing henceP && hasLest = HenceAfterLest
          | isHence = SecondHence
          | otherwise = SecondLest
        -- Which keyword left over on this rule's first line it refuses here,
        -- rather than leaving it outward (see above).
        headLineRefuses isHence = not isHence || not ctx.standAside
        refusal isHence nextBracketed line col =
          whose <> " " <> problem <> advice
          where
            kwName = if isHence then "HENCE" else "LEST"
            -- Why it is this rule's.
            whose
              | line == headLine =
                  "This " <> kwName <> " is part of " <> theRule <> ", because it is on that rule's first line."
              | col == own =
                  "This " <> kwName <> " lines up with the clauses of " <> theRule <> "."
              | col > thr, isJust ctx.nestedIn =
                  "This " <> kwName <> " is part of " <> theRule
                    <> ", because it is right of the clauses of the rule that one is nested in (column "
                    <> show (unPos thr) <> ")."
              | col > thr =
                  "This " <> kwName <> " is part of " <> theRule <> "."
              | otherwise =
                  "This " <> kwName <> " is part of " <> theRule
                    <> ", because it is right of that rule's clauses."
            -- Moved before the LEST, a rule after the HENCE would take the
            -- LEST, on one line or at that rule's clauses, unless brackets
            -- end it (smucclaw/l4-ide#1074).
            problem
              | isHence && isNothing henceP && hasLest =
                  "It comes after that rule's LEST. Write HENCE before LEST."
                    <> (if nextBracketed then "" else
                          " If what follows HENCE is a rule, or ends with one, put it in brackets, \
                          \or that rule can take the LEST.")
              | isHence = "That rule already has a HENCE, and a rule has one."
              | otherwise = "That rule already has a LEST, and a rule has one."
            -- For a second HENCE after a rule in this one's HENCE: say how
            -- to chain it after that rule, only when that rule can still
            -- take one. A rule in brackets ends at its @)@, so the HENCE goes
            -- before it (smucclaw/l4-ide#1074, F4).
            advice
              | isHence, isNothing henceP = ""
              | isHence = case henceP of
                  Just (Regulative _ nestedRule)
                    | isNothing nestedRule.hence ->
                        " To make it follow the rule in that one's HENCE, write it inside "
                          <> (if henceBracketed then "the innermost brackets around that rule, before their )" else "that rule")
                          <> ", in line with its clauses"
                          <> (if isJust nestedRule.lest then ", and before its LEST." else ".")
                  _ -> ""
              -- On the first line, in a branch another branch follows, the
              -- rule this one is nested in cannot take it yet ('inBranch').
              | ctx.nestedIn == Just InHence, ctx.inBranch, line == headLine = ""
              | ctx.nestedIn == Just InHence =
                  if own == thr
                    then
                      " To give it to the rule that one is nested in, put the nested rule in brackets: \
                      \their clauses are at the same column."
                    else
                      " To give it to the rule that one is nested in, write it "
                        <> (if line == headLine then "on a line of its own " else "")
                        <> "at column " <> show (unPos thr) <> ", in line with that rule's clauses."
              | otherwise = ""
  attachAnno $ do
    subj <- annoHole (subject current)
    let hw = case subj of
          Party {} -> "PARTY"
          Every {} -> "EVERY"
    modalPos <- peek
    -- A rule inside these slots leaves a HENCE on its first line to this
    -- rule, whose HENCE slot is still free ('standAside').
    act <- annoHole (standingAside (must current))
    leftOfPartGuard [("AFTER", TKAfter)]
    (opensP, cc1) <- tracked (foldCol Nothing modalPos) (optionalWithHole (localAnno setStandAside (opening current)))
    leftOfPartGuard [("WITHIN", TKWithin), ("BEFORE", TKBefore)]
    (dueP, cc2) <- tracked cc1 (optionalWithHole (localAnno setStandAside (closingEdge current)))
    edgeOrderGuard
    untilAt <- noAnno getOffset
    untilPos <- peek
    -- as a HENCE or LEST, an UNTIL on a later line is this rule's by its column:
    -- it may be the next line that ends the part this rule is in, or stand where
    -- a rule outside has its clauses
    (untilP, ccU) <- if ownsAt cc2 untilPos then tracked cc2 (optionalWithHole (annoHole (untilOfBan current)))
      else (, cc2) <$> annoHole (pure Nothing)
    leftOfPartGuard [("ONCE", TKOnce), ("UPON", TKUpon)]
    (joinP, cc3) <- tracked ccU (optionalWithHole (localAnno setStandAside (joinLine current)))
    (henceP, cc4, henceBracketed) <- clauseSlot InHence (hence current) cc3
    (lestP, cc5, _) <- clauseSlot InLest (lest current) cc4
    ownershipGuard hw cc5 henceP henceBracketed (isJust lestP)
    noAnno (untilGuard untilAt (act.modal == DMustNot) ctx.standAside untilP (isJust henceP))
    pure (MkDeonton emptyAnno subj act opensP dueP untilP joinP henceP lestP)

-- * What ends a running part: @UNTIL@ and @EXPIRES@ (UNTIL-SPEC)

-- | The lines that end a part, one under another, with the part further right and,
-- in line with them, what follows the only one:
--
-- > UNTIL PARTY Buyer DOES terminate
-- >   `the sale`
-- > HENCE PARTY Seller MUST `return the deposit` WITHIN 30
--
-- > UNTIL PARTY Customer DOES terminate HENCE `the refund`
-- > EXPIRES ON 365 HENCE `the final account`
-- >   `the services`
ended :: Parser (Expr Name)
ended = do
  current <- Lexer.indentLevel
  attachAnno do
    ends <- annoHole ((:) <$> endingLine current <*> many (inLine current isEnding *> endingLine current))
    -- what is left of the part is not the part's: a HENCE there would be read as
    -- a duty's by the parser, and as the ending's by everybody else
    partCol <- noAnno Lexer.indentLevel
    let leftOfPart = if partCol > current then mkPos (unPos partCol - 1) else current
    part <- annoHole (local (\ e -> e { clauseCtx = (topClauseCtx leftOfPart) { nestedIn = Just InHence, underEnding = Just leftOfPart } }) (indentedExpr current))
    here <- noAnno getOffset
    hereCol <- noAnno Lexer.indentLevel
    leftOver <- noAnno (optional (try (withIndent GT current (const (hidden ("HENCE" <$ spacedKeyword_ TKHence <|> "LEST" <$ spacedKeyword_ TKLest)))) <* indentedExpr current))
    noAnno $ for_ leftOver \ kw -> refuseEnding here EndingHenceUnclear $
      if hereCol > leftOfPart
        then "No rule in the part that ends can take this " <> kw <> ": the part ends in a name or a closing bracket. "
          <> (if kw == "HENCE" then "What follows the ending goes in line with the line that ends the part, or on it." else "An ending has no LEST: what the part leaves behind is kept or dropped by the rules for endings.")
        else "This " <> kw <> " stands left of the part that ends, and right of the line that ends it, so it is not clear which it is for. "
          <> (if kw == "HENCE" then "What follows the ending goes in line with that line, or on it. " else "")
          <> "What follows a rule in the part starts no further left than the part does."
    next <- optionalWithHole do
      -- a HENCE elsewhere is for the rule around this, if there is one
      noAnno (inLine current (spacedKeyword_ TKHence))
      annoLexeme (spacedKeyword_ TKHence) *> annoHole (indentedExpr current)
    noAnno (for_ (refused ends next) (refuseEnding here EndingHenceUnclear))
    -- a HENCE after it would be read as that of what stands beside the part
    beside <- noAnno getOffset
    joined <- noAnno (optional (lookAhead (hidden ("RAND" <$ spacedKeyword_ TKRAnd <|> "ROR" <$ spacedKeyword_ TKROr))))
    noAnno $ for_ joined \ op -> refuseEnding beside EndingHenceUnclear $
      "It is not clear if what comes after this " <> op <> " is in the part that ends or stands beside it. "
        <> "To put it beside, write brackets round the ending line and all that belongs to it. To put it in the part, write the " <> op <> " further right, in line with the part."
    pure (Ended emptyAnno ends part next)
  where
    isEnding = spacedKeyword_ TKUntil <|> spacedKeyword_ TKExpires
    inLine col word = try (lookAhead (hidden word) *> Lexer.indentLevel >>= \ here -> guard (here == col))
    refused ends next
      | isNothing next = Nothing
      | _ : _ : _ <- ends = Just
          "More than one line ends this part, so it is not clear which of them this HENCE follows. \
          \Write what follows each ending at the end of its own line, under a name or in brackets if it is long."
      | any (isJust . endingHence) ends = Just
          "The line that ends this part already has a HENCE. Join the two with RAND, or take one away."
      | otherwise = Nothing

-- | One line that ends a part, with what follows it when that is on the line.
-- What stands in the line stays on it: the part below is further right, and would
-- otherwise be read as more of whatever expression comes last.
endingLine :: Pos -> Parser (Ending Name)
endingLine current = attachAnno (untilEnding <|> expires)
  where
    untilEnding =
      EndsUpon emptyAnno
        <$  annoLexeme (spacedKeyword_ TKUntil)
        <*> annoHole (endingActs onItsLine current)
        <*> itsHence
    expires = do
      _ <- annoLexeme (spacedKeyword_ TKExpires)
      day <- annoHole (attachAnno
        (   OnDay emptyAnno <$ annoLexeme (spacedToken_ (TIdentifiers (TIdentifier "ON"))) <*> annoHole singleLineExpr
        <|> AfterLength emptyAnno <$ annoLexeme (spacedKeyword_ TKAfter) <*> annoHole singleLineExpr ))
      notice <- optionalWithHole (furtherRight TKWhen *> annoLexeme (spacedKeyword_ TKWhen) *> annoHole (endingAct False onItsLine current))
      back <- if isNothing notice then annoHole (pure Nothing) else
        optionalWithHole (furtherRight TKUnless *> annoLexeme (spacedKeyword_ TKUnless) *> annoHole (endingAct False onItsLine current))
      EndsOnDay emptyAnno day notice back <$> itsHence
    itsHence = optionalWithHole do
      -- one in line with the heading is what follows the only ending
      furtherRight TKHence
      -- a line under it that starts with UNTIL is the next ending, and not a line of
      -- a ban in what follows this one
      annoLexeme (spacedKeyword_ TKHence) *> annoHole (local (\ e -> e { clauseCtx = (topClauseCtx current) { nestedIn = Just InHence } }) singleLineExpr)
    furtherRight kw = noAnno (void (try (withIndent GT current (const (lookAhead (hidden (spacedKeyword_ kw)))))))

-- | How the expressions of an ending line are read: in a heading, on their line; in
-- a ban's own line, as the ban's.
type InEnding = Pos -> Parser (Expr Name)

onItsLine :: InEnding
onItsLine _ = singleLineExpr

endingActs :: InEnding -> Pos -> Parser [EndingAct Name]
endingActs slot current = (:) <$> endingAct False slot current <*> many (try (withIndent GT current (const (lookAhead (hidden (spacedKeyword_ TKOr))))) *> endingAct True slot current)

-- | @PARTY p DOES a [PROVIDED g] [AFTER …] [WITHIN … or BEFORE …]@, after an @OR@
-- if there is another before it: the @OR@ is a token of the second.
endingAct :: Bool -> InEnding -> Pos -> Parser (EndingAct Name)
endingAct afterOr slot current = attachAnno $
  MkEndingAct emptyAnno
    <$  (if afterOr then void (annoLexeme (spacedKeyword_ TKOr)) else pure ())
    <*> annoHole (attachAnno
          (   AnyParty emptyAnno <$ annoLexeme (spacedToken_ (TIdentifiers (TIdentifier "ANY"))) <* annoLexeme (spacedKeyword_ TKParty)
          <|> OneParty emptyAnno <$ annoLexeme (spacedKeyword_ TKParty) <*> annoHole (indentedExpr current) ))
    <*> annoHole (attachAnno
          (MkAction emptyAnno DMay
            <$  annoLexeme (spacedKeyword_ TKDoes)
            <*> annoHole actOnItsLine
            <*> optionalWithHole (annoLexeme (spacedKeyword_ TKProvided) *> annoHole (slot current))))
    <*> optionalWithHole (openingBy slot current)
    <*> optionalWithHole (closingEdgeBy slot current)

-- | An act with what it takes, all on one line.
actOnItsLine :: Parser (Pattern Name)
actOnItsLine = do
  line <- currentLine
  let here p = try (currentLine >>= \ l -> guard (l == line) *> p)
  attachAnno (PatApp emptyAnno <$> annoHole name <*> annoHole (many (here atomicPattern))) <|> atomicPattern

-- | A ban's own line, @SHANT sublet UNTIL PARTY Landlord DOES terminate@.
untilOfBan :: Pos -> Parser (Ending Name)
untilOfBan current = attachAnno $
  EndsUpon emptyAnno
    <$  annoLexeme (spacedKeyword_ TKUntil)
    <*> annoHole (endingActs onItsLine current)
    <*> annoHole (pure Nothing)

-- | Say what is wrong with an ending, at the place given, and go on reading.
refuseEnding :: Int -> ParseFailureKind -> String -> Parser ()
refuseEnding place kind msg = registerParseError (FancyError place (Set.singleton (ErrorCustom (ParseFailure kind msg))))

-- | An @UNTIL@ or @EXPIRES@ where none can stand, such as after a name or under a
-- list: say where it goes, and not only what else could have come there.
endingMisplaced :: ParseError TokenStream ParseFailure -> ParseError TokenStream ParseFailure
endingMisplaced = \ case
  TrivialError place (Just (Tokens (t :| _))) _
    | Just word <- wordOf (computedPayload t) ->
        FancyError place (Set.singleton (ErrorCustom (ParseFailure EndingMisplaced
          (word <> " does not go here. It stands over what it ends, as a heading: write it on a line of its own, \
          \and what it ends on the lines under it, further right."
            <> (if word == "UNTIL" then " A ban (SHANT or MUST NOT) can also have UNTIL among its own lines, before its LEST." else "")
            <> " If " <> word <> " is a name here, write it in backticks."))))
  e -> e
  where
    wordOf = \ case
      TKeywords TKUntil   -> Just "UNTIL"
      TKeywords TKExpires -> Just "EXPIRES"
      _                   -> Nothing

-- | An @UNTIL@ in a rule is for a ban, and only its @LEST@ may come after it.
untilGuard :: Int -> Bool -> Bool -> Maybe (Ending Name) -> Bool -> Parser ()
untilGuard untilAt isBan isOperand line hasHence = for_ refusal (uncurry (refuseEnding untilAt))
  where
    heading = " Write the UNTIL as a heading on a line of its own, with the rule under it, further right."
    windowed = or [ isJust a.opens || isJust a.due | Just (EndsUpon _ acts _) <- [line], a <- acts ]
    refusal
      | isNothing line = Nothing
      | not isBan = Just (EndingMisplaced, "Only a ban (SHANT or MUST NOT) can have UNTIL among its own lines." <> heading)
      | isOperand = Just (EndingHenceUnclear, "This UNTIL could end this ban, or all that is joined with it. To end the ban, write brackets round it with its UNTIL. To end all of it, write the UNTIL as a heading on a line of its own, with all of it under it, further right.")
      | windowed = Just (EndingHenceUnclear, "A time after this UNTIL could be how long the ban lasts or how long the act may end it." <> heading)
      | hasHence = Just (EndingHenceUnclear, "This HENCE could be what follows when the ban is kept or what follows when it is ended." <> heading)
      | otherwise = Nothing

-- | A plain parser that records no annotation, for use in an 'AnnoParser'.
noAnno :: Parser a -> AnnoParser a
noAnno p = wrapAnnoParser (WithAnno [] <$> p)

-- | 'local' through an 'AnnoParser'.
localAnno :: (Env -> Env) -> AnnoParser a -> AnnoParser a
localAnno f p = wrapAnnoParser (local f (unwrapAnnoParser p))

-- | Could a rule still be open at the end of this rule body, given whether
-- the body starts with a bracket ('clauseSlot')? A body that is one rule in
-- brackets is closed; otherwise follow the body's last part. Errs towards
-- 'True', which only adds advice ('obligation').
openRuleAtEnd :: Maybe (Expr Name) -> Bool -> Bool
openRuleAtEnd body bracketed = case body of
  Just Regulative {} | bracketed -> False
  Just e -> endsInRule e
  Nothing -> False
  where
    endsInRule = \ case
      Regulative {} -> True
      RAnd _ _ r -> endsInRule r
      ROr _ _ r -> endsInRule r
      IfThenElse _ _ _ e -> endsInRule e
      MultiWayIf _ _ e -> endsInRule e
      LetIn _ _ e -> endsInRule e
      -- A WHERE's definitions come after its expression.
      Where _ e ds -> case reverse [b | LocalDecide _ (MkDecide _ _ _ b) <- ds] of
        b : _ -> endsInRule b
        [] -> endsInRule e
      Consider _ _ bs -> case reverse bs of
        MkBranch _ _ e : _ -> endsInRule e
        [] -> False
      Record _ _ _ v _ mh -> maybe (endsInRule v) endsInRule mh
      _ -> False

-- | After the closing-edge slot, an @AFTER@ can only be the opening edge
-- written in the wrong place (@WITHIN 30 AFTER 3@), or a second one; a
-- @WITHIN@ or @BEFORE@ there can only be a second closing edge (@WITHIN 30
-- BEFORE date@ — 'closingEdge' is one slot, and the join line's @WITHIN@
-- follows @ONCE@\/@UPON@, never the act's edge directly). Fail there with
-- the rule spelled out, rather than with megaparsec's list of what may
-- follow a @WITHIN@. Consumes nothing and records no hole. Both look-aheads
-- are 'hidden' so that neither word joins the list of tokens expected
-- after a @WITHIN@ in every other parse error — they are not accepted
-- there, so listing them would be a lie (and would move the two
-- @every-join-misindented@ goldens, which quote that list). The second
-- look-ahead was added by the adversarial pass of 2026-09-16 (R1-5).
edgeOrderGuard :: AnnoParser ()
edgeOrderGuard = wrapAnnoParser $ WithAnno [] <$> do
  misplaced <- optional (lookAhead (hidden (spacedKeyword_ TKAfter)))
  for_ misplaced \ _ -> fancyFailure (Set.singleton (ErrorFail orderMsg))
  secondCloser <- optional (lookAhead (hidden (spacedKeyword_ TKWithin <|> spacedKeyword_ TKBefore)))
  for_ secondCloser \ _ -> fancyFailure (Set.singleton (ErrorFail oneCloserMsg))
  where
    orderMsg = "AFTER, the window's opening edge, comes first and once: \
          \PARTY p MUST act AFTER 3 WITHIN 30 - one AFTER, then WITHIN or BEFORE. \
          \This AFTER comes too late: after the closing edge, or after another AFTER."
    oneCloserMsg = "One closing edge: WITHIN d [OF anchor] or BEFORE date, not both and not twice. \
          \The window is [AFTER d1] then one of WITHIN d2 / BEFORE date; \
          \this second closing edge has nothing to close."

-- | The subject of a deonton (EVERY-EACH-QUANTIFIER-SPEC §2.4, RULED 2026-09-07;
-- the @IN@ roll RULED and built 2026-09-08, §11.0.2):
--
-- > PARTY e
-- > EVERY v            [IN roll] [WHO filter]  -- every value of the party type
-- > EVERY Cast v       [IN roll] [WHO filter]  -- every value built by the constructor Cast
--
-- After @EVERY@ come one or two names; with two, the first is the cast and the
-- second the variable (the variable is always last). Both are plain names
-- (backticked names included), not expressions, so @EVERY Tenant t MUST …@
-- cannot be misread as the application @Tenant t@. The filter word is @WHO@
-- only: @WHERE@ stays the local-definition keyword ('L4.Parser.whereBlock') and
-- is not overloaded here (R-Q4, RULED 2026-09-07).
--
-- @IN@ comes before @WHO@, in reading order — /every tenant t in tenants who is
-- not carol/. It needs no new keyword: @TKIn@ already exists for @LET … IN@,
-- and one name cannot be mistaken for it, since 'name' never matches a keyword
-- token. The roll expression is open-tailed, but every word that can follow it
-- (@WHO@, @MUST@, @MAY@, @SHANT@, @DO@) is a keyword, so it cannot swallow
-- them; the PRINTER is where the open tail has to be handled ('L4.Print').
--
-- Holes, in order: cast (empty when absent), variable, roll (empty when
-- absent), filter (empty when absent) — matching the 'Every' constructor's
-- fields positionally. Exactprint and semantic tokens are DERIVED by zipping
-- holes against fields ('L4.Syntax'), so this order is load-bearing and a
-- mismatch would not fail to compile.
subject :: Pos -> Parser (Subject Name)
subject current =
      attachAnno
        ( Party emptyAnno
            <$  annoLexeme (spacedKeyword_ TKParty)
            <*> annoHole (indentedExpr current)
        )
  <|> attachAnno
        ( (\ n1 mn2 roll filt -> case mn2 of
              Nothing -> Every emptyAnno Nothing n1 roll filt
              Just n2 -> Every emptyAnno (Just n1) n2 roll filt)
            <$  annoLexeme (spacedKeyword_ TKEvery)
            <*> indented' (annoHole name) current
            <*> optionalWithHole (indented' (annoHole name) current)
            <*> optionalWithHole (annoLexeme (spacedKeyword_ TKIn) *> annoHole (indentedExpr current))
            <*> optionalWithHole (annoHole (quantifierFilter current))
        )

-- | The quantifier's filter clause: @WHO e@ or @WHOSE e@ ('L4.Syntax.Filter').
--
-- Both take one bracketed expression, for the reason 'L4.Print' gives: an
-- open-tailed expression would otherwise swallow the modal that follows it.
-- The keyword is a token of the 'Filter' node's own 'Anno', which is what lets
-- the printer re-emit the word the drafter wrote.
quantifierFilter :: Pos -> Parser (Filter Name)
quantifierFilter current =
      attachAnno
        ( Who emptyAnno
            <$  annoLexeme (spacedKeyword_ TKWho)
            <*> annoHole (indentedExpr current)
        )
  <|> attachAnno
        ( Whose emptyAnno
            <$  annoLexeme (spacedKeyword_ TKWhose)
            <*> annoHole (indentedExpr current)
        )

-- | The join line of a quantified obligation (EVERY-EACH-QUANTIFIER-SPEC
-- §2.2.7.4 and §2.4, R-Q1 RULED 2026-09-07):
--
-- > ONCE ALL HAVE [WITHIN d]     -- the barrier (level-triggered)
-- > UPON EACH     [WITHIN d]     -- the fork    (edge-triggered)
--
-- Two alternatives rather than two thresholds, because the fork is not a
-- threshold: see 'L4.Syntax.Join'. @UPON@ is a keyword here; @EACH@ is NOT,
-- and is matched as the identifier token spelled @EACH@ — the device
-- 'timezone'' uses for @TIMEZONE@ — so a program may still name a value
-- @EACH@.
--
-- Layout: EVERY word of the join line — the head keyword, the marker words,
-- and the @WITHIN@ body — must sit strictly right of the deonton's head
-- keyword column.
--
-- The join line's keyword is itself column-checked, and it has to be. A
-- bare @ONCE ALL HAVE@ or @UPON EACH@ has no body, so without this guard it
-- had NO positional constraint at all and was silently absorbed by whatever
-- deonton was open. (@WITHIN@ guards only the first token of its body, with
-- 'indentedExpr', which is NOT enough: a @LEST@ checked that way was taken
-- by the innermost open rule whenever the first token of its body, on any
-- line, sat right of that rule's @PARTY@ or @EVERY@, smucclaw/l4-ide#1068.
-- @HENCE@ and @LEST@ are now placed by clause columns instead; see
-- 'obligation'.)
-- Measured 2026-09-07: a fork written at the OUTER rule's
-- clause column attached to a nested @EVERY@ inside the outer's @HENCE@,
-- checked clean, and exactprinted identically, so nothing in the toolchain
-- showed the author that the fork had bound to the wrong rule.
-- Barrier-versus-fork is exactly the distinction 'ContinuationWithoutJoin'
-- refuses to guess at, so deciding it by invisible layout was the worst
-- available default.
--
-- Phase 3 adds the count and measure thresholds (@SOME 2 OF … HAVE@,
-- @sum OF amount AT LEAST rent@) as further 'Threshold' alternatives, all of
-- them under @ONCE@.
--
-- The deadline slot takes the closing edge's grammar ('closingEdge') so
-- that a @BEFORE@ written there is refused by the checker by name rather
-- than as an unexpected token; no @AFTER@ is offered on a join line.
joinLine :: Pos -> AnnoParser (Join Name)
joinLine current = annoHole $
      attachAnno
        ( JoinOnce emptyAnno
            <$  indented' (annoLexeme (spacedKeyword_ TKOnce)) current
            <*> annoHole (joinThreshold current)
            <*> optionalWithHole (closingEdge current)
        )
  <|> attachAnno
        ( JoinUpon emptyAnno
            <$> annoHole (uponEach current)
            <*> optionalWithHole (closingEdge current)
        )

-- | @ONCE@'s threshold. Phase 1 has only the barrier; the count and measure
-- forms of spec §2.2.7.4 become further alternatives here.
joinThreshold :: Pos -> Parser (Threshold Name)
joinThreshold current =
  attachAnno
    ( AllHave emptyAnno
        <$  indented' (annoLexeme (spacedKeyword_ TKAll)) current
        <*  indented' (annoLexeme (spacedKeyword_ TKHave)) current
    )

-- | The fork's words, @UPON EACH@ (R-Q1 RULED 2026-09-07). The printer's twin
-- is 'L4.Print.uponEachWords', which the diagnostics read; changing the
-- spelling is those two definitions and the goldens that quote them.
--
-- @UPON@ in THIS position is the join line. @UPON <event>@ as a /rule head/ —
-- @specs\/todo\/UPON-EXTERNAL-EVENTS-SPEC.md@, status OPEN — is a different
-- construct in a different position, and is not built; the two never compete,
-- because a rule head cannot appear after an act.
uponEach :: Pos -> Parser UponEach
uponEach current = attachAnno $
  MkUponEach emptyAnno
    <$  indented' (annoLexeme (spacedKeyword_ TKUpon)) current
    <*  indented' (annoLexeme (spacedToken_ (TIdentifiers (TIdentifier "EACH")))) current

must :: Pos -> Parser (RAction Name)
must current = attachAnno $
   MkAction emptyAnno
     <$> asum
      -- Parse MUST, then check for optional NOT to determine modal
      [ annoLexeme (spacedKeyword_ TKMust) *>
        (DMustNot <$ annoLexeme (spacedKeyword_ TKNot) <* optional (annoLexeme (spacedKeyword_ TKDo))
         <|> DMust <$ optional (annoLexeme (spacedKeyword_ TKDo)))
      , DMay <$ annoLexeme (spacedKeyword_ TKMay)
        <* optional (annoLexeme (spacedKeyword_ TKDo))
      , DMustNot <$ annoLexeme (spacedKeyword_ TKShant)
        <* optional (annoLexeme (spacedKeyword_ TKDo))
      , DDo <$ annoLexeme (spacedKeyword_ TKDo)
      ]
     <*> annoHole (indentedPattern current)
     <*> optionalWithHole do
      annoLexeme (spacedKeyword_ TKProvided)
        *> annoHole (indentedExpr current)

-- | The act's closing edge: @WITHIN d [OF anchor]@ or @BEFORE date@
-- (EVERY-EACH-QUANTIFIER-SPEC §5.1.2, R-X5). The two are alternatives in ONE
-- slot, so the parent records one hole either way and @WITHIN@ and @BEFORE@
-- cannot both be written. The checker discriminates the argument's type
-- (a DATE after @WITHIN@ names @BEFORE@, a NUMBER after @BEFORE@ names
-- @WITHIN@: 'L4.TypeCheck.checkDeadline').
closingEdge :: Pos -> AnnoParser (Deadline Name)
closingEdge = closingEdgeBy indentedExpr

closingEdgeBy :: (Pos -> Parser (Expr Name)) -> Pos -> AnnoParser (Deadline Name)
closingEdgeBy slot current = deadlineBy slot current <|> beforeBy slot current

-- | @BEFORE date@ — the absolute closing edge. One hole, the instant; the
-- @BEFORE@ keyword is a token of the 'Deadline' node's own 'Anno'. The
-- instant is parsed as an ordinary expression ('inExprSlot'): a @BEFORE@
-- takes no anchor, so @OF@ inside it is application, as everywhere else.
--
-- Parsed on a join line too, where the checker refuses it by name: a
-- @BEFORE@ there is not built (it would need 'Barrier3'\/'Barrier4' to
-- lower a DATE).
beforeBy :: (Pos -> Parser (Expr Name)) -> Pos -> AnnoParser (Deadline Name)
beforeBy slot current = annoHole $ attachAnno $
  MkBefore emptyAnno
    <$  annoLexeme (spacedKeyword_ TKBefore)
    <*> annoHole (inExprSlot (slot current))

-- | The window's opening edge, @AFTER d [OF anchor]@ or @AFTER date@
-- (EVERY-EACH-QUANTIFIER-SPEC §5.1.2, R-X5; RE-ANCHORS, §5.1.2.2). The
-- same shape as 'deadlineBy' — one hole for the offset, one for the optional
-- anchor, the keyword in the node's own 'Anno' — and the same @OF@ rule:
-- in the offset slot @OF@ is the anchor, so @AFTER period OF closingDate@
-- is @period@ anchored at @closingDate@, never @period@ applied. A date
-- offset with an anchor (@AFTER (YMD 2026 6 1) OF THE JOIN@) parses and is
-- refused by the checker: a DATE is already an instant.
--
-- Act position only ('obligation'); the join line takes no @AFTER@.
opening :: Pos -> AnnoParser (Opening Name)
opening = openingBy indentedExpr

openingBy :: (Pos -> Parser (Expr Name)) -> Pos -> AnnoParser (Opening Name)
openingBy slot current = annoHole $ attachAnno $
  MkOpening emptyAnno
    <$  annoLexeme (spacedKeyword_ TKAfter)
    <*> annoHole (local (\ e -> e { ofIsAnchor = True }) (slot current))
    <*> optionalWithHole (anchorBy slot current)

-- | @WITHIN d [OF anchor]@, in either position — the act's deadline
-- ('closingEdge') or the join line's ('joinLine'). One hole for the
-- duration, one for the optional anchor, in that order ('L4.Syntax.Deadline');
-- the @WITHIN@ keyword is a token of the 'Deadline' node's own 'Anno'.
--
-- The duration is parsed with 'ofIsAnchor' set, so that @OF@ after it is the
-- anchor and not an application's argument list (see 'Env'): otherwise
-- @WITHIN period OF closingDate@ would silently be @period@ applied to
-- @closingDate@, and @WITHIN period OF THE JOIN@ a parse error at @THE@.
-- An application in the duration is written @WITHIN (f OF x) OF …@ or with
-- juxtaposed arguments, @WITHIN f x OF …@ — which is also how
-- 'L4.Print.prettyLayout' prints it back, so the round trip holds.
--
-- @slot@ reads the duration and the anchor: on their line in an ending line, and
-- under it elsewhere.
deadlineBy :: (Pos -> Parser (Expr Name)) -> Pos -> AnnoParser (Deadline Name)
deadlineBy slot current = annoHole $ attachAnno $
  MkDeadline emptyAnno
    <$  annoLexeme (spacedKeyword_ TKWithin)
    <*> annoHole (local (\ e -> e { ofIsAnchor = True }) (slot current))
    <*> optionalWithHole (anchorBy slot current)

-- | The anchor of an edge — a deadline's, or an opening's — @OF …@
-- (EVERY-EACH-QUANTIFIER-SPEC §5.1.1, RULED 2026-09-07):
--
-- > OF THE JOIN | OF THE DEADLINE | OF THE ARMING     -- R-Q7B, the lifecycle anchors
-- > OF e                                              -- R-Q7C, a NUMBER or DATE expression
--
-- @THE@ is a keyword ('TKThe'; as an article in type position and in a
-- named argument, and as the head of a lifecycle value); the three nouns
-- are NOT keywords and are matched as the identifier tokens so spelled
-- ('lifecycleWords') — so a program may still name a value @DEADLINE@.
-- Until 2026-10-24 the alternatives were disjoint on their first token,
-- because no expression began with @THE@; now one can ('lifecycleExpr'),
-- so the noun alternative is tried first and backtracks when arithmetic
-- follows it (below).
--
-- The expression form is parsed as an ordinary expression ('inExprSlot'):
-- inside the anchor @OF@ is application again.
--
-- Since the nouns are also values ('lifecycleExpr', §2.6 card B1, built
-- 2026-10-24), an anchor that STARTS with a noun and goes on to arithmetic
-- is the expression form: a bare noun followed by @PLUS@, @MINUS@,
-- @TIMES@, @DIVIDED BY@, @MODULO@ or their symbols is not taken as the noun
-- anchor, and the whole of @THE JOIN PLUS 5@ is parsed as the expression,
-- the operator on the noun's line or, indented as any continuation is, on
-- the next. Only arithmetic: a @RAND@ or an @AND@ after the anchor, on that
-- line or the next, belongs to the enclosing expression exactly as it did
-- before the nouns were values. An arithmetic operator right after a bare
-- noun anchor used to apply to the whole obligation, which no operator
-- accepts (the only @__PLUS__@ readings are NUMBER's and the prelude's
-- SET's), so no program that checked then reads differently now. Until
-- 2026-10-24 (review of @lang/lifecycle-values@) the rule was same-line
-- only, and @OF THE JOIN@ with @PLUS 5@ on the next line failed with an
-- ambiguity about @__PLUS__@ that named nothing a drafter would recognise.
--
-- @slot@ is the parser its expression is read by.
anchorBy :: (Pos -> Parser (Expr Name)) -> Pos -> AnnoParser (Anchor Name)
anchorBy slot current = annoHole $ attachAnno $
  annoLexeme (spacedKeyword_ TKOf) *>
    (   tryParser bareNoun
    <|> AnchorAt emptyAnno <$> annoHole (inExprSlot (slot current))
    )
  where
    bareNoun = do
      (_, p) <- lifecycleWords
      wrapAnnoParser (WithAnno [] <$> notFollowedBy followingArithmetic)
      case p of
        LifecycleJoin     -> pure (AnchorJoin emptyAnno)
        LifecycleDeadline -> pure (AnchorDeadline emptyAnno)
        LifecycleArming   -> pure (AnchorArming emptyAnno)
        -- not an anchor: @OF THE TIME OF THE ACTION@ is left to the expression form
        -- below ('tryParser' backtracks), and the checker refuses it there
        LifecycleInstant  -> empty
    followingArithmetic :: Parser ()
    followingArithmetic = do
      next <- anySingle
      guard (isArithmetic next.payload)
    isArithmetic = \ case
      TKeywords k  -> k `elem` [TKPlus, TKMinus, TKTimes, TKDivided, TKModulo]
      TOperators o -> o `elem` [TPlus, TMinus, TTimes, TDividedBy]
      _            -> False

-- | @THE@ and one of the lifecycle nouns (@JOIN@, @DEADLINE@, @ARMING@, or
-- @TIME OF THE ACTION@), matched by SPELLING — the nouns are identifier tokens
-- and not reserved, the device 'uponEach' uses for @EACH@ — as tokens of the
-- caller's node; returns the noun's own (last) token for its position. Shared by the anchor ('anchorBy') and the value
-- ('lifecycleExpr').
lifecycleWords :: AnnoParser (PosToken, LifecyclePoint)
lifecycleWords =
  annoLexeme (spacedKeyword_ TKThe) *>
    (   (\ t -> (t, LifecycleJoin))     <$> annoLexeme (spelled "JOIN")
    <|> (\ t -> (t, LifecycleDeadline)) <$> annoLexeme (spelled "DEADLINE")
    <|> (\ t -> (t, LifecycleArming))   <$> annoLexeme (spelled "ARMING")
    <|> (\ t -> (t, LifecycleInstant))  <$> tryParser timeOfTheAction
        -- the spelling until 2026-12-26 (card STAMP): still read, to the same
        -- point, for one more prerelease; the checker warns of it and names
        -- the new words ('L4.TypeCheck.checkLifecycle')
    <|> (\ t -> (t, LifecycleInstant))  <$> annoLexeme (spelled "INSTANT")
    )
  where
    spelled = spacedToken_ . TIdentifiers . TIdentifier
    -- @TIME OF THE ACTION@, after the @THE@ above: all four words are tokens of
    -- the caller's node, in the order written, and the last is returned as the
    -- noun's own. @OF@ and the second @THE@ are the keywords they are
    -- everywhere; @TIME@ and @ACTION@ are not reserved, so a program may still
    -- name a value @TIME@ or @ACTION@.
    timeOfTheAction =
      annoLexeme (spelled "TIME") *>
      annoLexeme (spacedKeyword_ TKOf) *>
      annoLexeme (spacedKeyword_ TKThe) *>
      annoLexeme (spelled "ACTION")

-- | @THE JOIN@, @THE DEADLINE@, @THE ARMING@ as a VALUE (EVERY-EACH-QUANTIFIER-SPEC
-- §2.6 card B1; built 2026-10-24): an atom, admitted wherever an expression
-- or an item of a phrase is ('phraseItem', 'item', 'atomicExpr''), so
-- @fromMaybe THE ARMING (RECALL x)@ and @`checking out` THE JOIN cart@ parse.
-- No expression began with @THE@ before this, so the alternative is disjoint
-- from every other on its first token. The point is a placeholder hole
-- ('L4.Syntax.LifecyclePoint' has no tokens of its own).
lifecycleExpr :: Parser (Expr Name)
lifecycleExpr = attachAnno $ do
  (_, p) <- lifecycleWords
  Lifecycle emptyAnno <$> annoHole (pure p)

hence :: Pos -> AnnoParser (Expr Name)
hence current =
  annoLexeme (spacedKeyword_ TKHence) *> annoHole (indentedExpr current)

lest :: Pos -> AnnoParser (Expr Name)
lest current =
  annoLexeme (spacedKeyword_ TKLest) *> annoHole (indentedExpr current)

-- | The /block/ (layout) sugar for a RECORD/COMMIT/ATTEST continuation: a second
-- way into the 'Record' node's @mHence@ slot besides the explicit @HENCE@
-- keyword. When the line immediately following @RECORD <cell> IS <val>@ begins
-- EXACTLY at the RECORD's own column (@current@), that aligned same-column
-- sibling is parsed as the continuation provision — yielding the IDENTICAL
-- right-nested AST as if an explicit @HENCE@ had separated them:
--
-- @
--   HENCE RECORD "a" IS "x"        ===   HENCE RECORD "a" IS "x"
--         RECORD "b" IS "y"              HENCE RECORD "b" IS "y"
--         PARTY p MUST serve            HENCE PARTY p MUST serve
-- @
--
-- This is anchored ONLY on the 'Record' continuation slot (see
-- 'recordOrCommitExpr'), reached identically whether the first RECORD arrived
-- via @HENCE RECORD@ or @LEST RECORD@. @hence@ is tried FIRST, so the explicit
-- flat chain and flat/block mixing are unchanged. The continuation parser body
-- is the SAME as 'indentedExpr' EXCEPT the leading guard demands EQ-@current@
-- (the sibling must start EXACTLY at the RECORD column) rather than GT-@current@.
--
-- Crucially the OPERATOR/where continuations inside the body keep the standard
-- GT-@current@ discipline (via 'expressionCont'/'whereExpr'), so a RAND/ROR
-- operand sitting on an aligned next line (col == @current@) does NOT attach —
-- it dedents to @current@, not GT — which is exactly the block-boundary the spec
-- (R4) requires. The terminal non-RECORD provision (PARTY…MUST…, BREACH BY…, a
-- RAND/ROR expr) is parsed by the LAST sibling's value/continuation path through
-- the SAME @current@ and the SAME operator machinery the flat HENCE chain uses,
-- so it lowers to the identical AST.
--
-- 'withIndent EQ' fails WITHOUT consuming on a column mismatch (it is a peek at
-- the indent level), so when no aligned sibling follows, the surrounding
-- 'optionalWithHole' cleanly falls through to its @Nothing@ arm (empty
-- continuation). A column-aligned sibling whose body is then malformed is a
-- genuine hard parse error (acceptable — the input is malformed).
implicitSeq :: Pos -> AnnoParser (Expr Name)
implicitSeq current =
  annoHole $
    withIndent EQ current $ \ _ -> exprFrom (EndsByLayout current) current

consider :: Parser (Expr Name)
consider = do
  current <- Lexer.indentLevel
  attachAnno $
    Consider emptyAnno
      <$  annoLexeme (spacedKeyword_ TKConsider)
      <*> annoHole (indentedExpr current)
      <*> annoHole (lsepBy (const branch) (spacedSymbol_ TComma))

branch :: Parser (Branch Name)
branch =
  when' <|> otherwise'

when' :: Parser (Branch Name)
when' = do
  current <- Lexer.indentLevel
  attachAnno $
    MkBranch emptyAnno
      <$> annoHole do
            attachAnno $
              When emptyAnno
                <$  annoLexeme (spacedKeyword_ TKWhen)
                <*> annoHole (indentedPattern current)
      <*  annoLexeme (spacedKeyword_ TKThen)
      <*> annoHole (inABranch (indentedExpr current))

otherwise' :: Parser (Branch Name)
otherwise' = do
  current <- Lexer.indentLevel
  attachAnno $
    MkBranch emptyAnno
      <$> annoHole do
            attachAnno $
              Otherwise emptyAnno
                <$  annoLexeme (spacedKeyword_ TKOtherwise)
      <*> annoHole (indentedExpr current)

indentedPattern :: Pos -> Parser (Pattern Name)
indentedPattern p =
  withIndent GT p $ \ _ -> do
    l <- currentLine
    pat <- basePattern
    pfs <- many (patternCont p)
    pure (combine End l pat pfs)

-- This isn't ideal, because it says a pattern must be indented
-- (and 'mkPos' does not allow 0).
--
-- See also 'expr'.
--
pattern' :: Parser (Pattern Name)
pattern' =
  indentedPattern (mkPos 1)


basePattern :: Parser (Pattern Name)
basePattern =
  patLit
  <|> patExpr
  <|> patApp
  <|> parenPatternOrExpr

atomicPattern :: Parser (Pattern Name)
atomicPattern =
  patLit
  <|> patExpr
  <|> nameAsPatApp
  <|> parenPatternOrExpr

-- | A bracketed thing in pattern position: a pattern if it can be one, an
-- expression otherwise (R2 of @specs\/todo\/PATTERN-REFERENCE-RULE-SPEC.md@).
--
-- This is what admits @MUST pay (price PLUS 50)@ and
-- @MUST Deliver (t's landlord) what@ without the @EXACTLY@ keyword. The
-- pattern reading is tried first, so @MUST pay (Money 1000 "USD")@ — a
-- constructor application — keeps its existing pattern semantics exactly.
--
-- An unbracketed operator expression (@MUST pay price PLUS 50@) is still not
-- admitted, and deliberately: argument juxtaposition would make it ambiguous.
--
-- __The cost__ (MATRYOSHKA). A group that is not a pattern is read twice,
-- once as each. That compounded when the group holds a @CONSIDER@ or a
-- @MUST@ whose own pattern slot holds the next bracket, as in
-- @((CONSIDER x WHEN (…) THEN …) PLUS 1)@: the failed pattern attempt had
-- already parsed the inner bracket, and the expression reading parsed it
-- again, so the time doubled with every level (twelve levels took six
-- seconds). Both readings now go through 'memoGroup', which keeps a separate
-- table for each, so a bracket nested inside is parsed at most once as a
-- pattern and at most once as an expression, and a later parse of it in the
-- same reading replays the first. The two readings, their order, and so every
-- parse and every error, are what they were before the memo.
parenPatternOrExpr :: Parser (Pattern Name)
parenPatternOrExpr =
  try parenPattern
  <|> attachAnno (PatExpr emptyAnno <$> annoHole parenExpr)

patLit :: Parser (Pattern Name)
patLit = attachAnno $ PatLit emptyAnno <$> annoHole rawLit

patExpr :: Parser (Pattern Name)
patExpr = attachAnno $
  PatExpr emptyAnno
    <$> do
      annoLexeme (spacedKeyword_ TKExact)
        *> annoHole expr

nameAsPatApp :: Parser (Pattern Name)
nameAsPatApp =
  attachAnno $
    PatApp emptyAnno
    <$> annoHole name
    <*> annoHole (pure [])

patternCont :: Pos -> Parser (Cont Pattern)
patternCont = cont patOperator basePattern

patOperator :: Parser (Prio, Assoc, Pattern Name -> Pattern Name -> Pattern Name)
patOperator =
  (\ op -> (5, AssocRight, infix2' PatCons      op)) <$> ((\ l1 l2 -> mkSimpleEpaAnno (lexToEpa l1) <> mkSimpleEpaAnno (lexToEpa l2)) <$> spacedKeyword_ TKFollowed <*> spacedKeyword_ TKBy)

patApp :: Parser (Pattern Name)
patApp = do
  current <- Lexer.indentLevel
  attachAnno $
    PatApp emptyAnno
    <$> annoHole name
    <*> (      annoLexeme (spacedKeyword_ TKOf)
            *> annoHole (lsepBy (const (indented basePattern current)) (spacedSymbol_ TComma))
        <|> annoHole (lmany (const (indented atomicPattern current)))
        )

-- Some manual left-factoring here to prevent left-recursion
-- TODO: the interaction between projection and application has to be properly sorted out
--
-- A projection whose head is a literal or a name. A parenthesised head is
-- 'parenExprOrProjection''s (MATRYOSHKA): 'item' tries this first, and
-- when it was tried over a parenthesised group with no @'s@ after it, the
-- group was parsed here, thrown away, and parsed again by the plain
-- parenthesis alternative -- twice per level of nesting, so
-- @((1 PLUS 1) PLUS 1)@ nested 16 deep took 15 s.
projection :: Parser (Expr Name)
projection =
      -- TODO: should 'TGenitive' be part of 'Name' or 'Proj'?
      -- May affect the source span of the name.
      -- E.g. Goto definition of `name's` would be affected, as clicking on `'s` would not be part
      -- of the overall name source span. It is possible to implement this, but slightly annoying.
      foldl' projectField
  <$> projectionHead
  <*> some genitiveField

-- | The head of a 'projection': a literal or a name.
projectionHead :: Parser (Expr Name)
projectionHead = lit <|> nameAsApp App

-- | A parenthesised expression, with what follows it if anything: the
-- projections @(e)'s f@, @(e)'s f's g@, or a record update @(e) BUT WITH …@.
-- The group is parsed once. A @BUT@ straight after it makes it the base of an
-- update ('updateOf'); otherwise the projections are tried after it, exactly as
-- 'projection' would have tried them on that head: at least one @'s@.
--
-- The first @'s@ is 'hidden' because 'projection''s attempt left no trace
-- when it failed -- the plain alternative after it succeeded on the same
-- group and discarded its error -- so a missing @'s@ must not start appearing
-- in the "expecting" list of a parse error just after a closing bracket.
parenExprOrProjection :: Parser (Expr Name)
parenExprOrProjection = parenExprThen True

-- | 'parenExprOrProjection', with the flag saying whether a @BUT@ after the
-- bracket makes it the base of an update. A later item of a phrase is no
-- base ('phraseItem').
parenExprThen :: Bool -> Parser (Expr Name)
parenExprThen updates = fst <$> parenItem updates

-- | 'parenExprThen', and whether a @BUT@ after the bracket made it the base of
-- an update, which takes what follows it ('phraseItem'). A bracket that holds
-- an update does not: @f (alice BUT WITH age IS 31) bob@ is a call of @f@ with
-- two inputs.
parenItem :: Bool -> Parser (Expr Name, Bool)
parenItem updates = do
  e <- parenExpr
  isUpdate <- if updates then isJust <$> optional butAhead else pure False
  if isUpdate
    then (, True) <$> updateOf e
    else (, False) . fromMaybe e <$> optional (try (projectionsAfter e))
  where
    projectionsAfter e = do
      f <- (,) <$> hidden (spacedToken_ (TIdentifiers TGenitive)) <*> name
      fs <- many genitiveField
      pure (foldl' projectField e (f : fs))

genitiveField :: Parser (Lexeme PosToken, Name)
genitiveField = (,) <$> spacedToken_ (TIdentifiers TGenitive) <*> name

projectField :: Expr Name -> (Lexeme PosToken, Name) -> Expr Name
projectField e (gen, n') =
  Proj (fixAnnoSrcRange $ mkHoleAnnoFor e <> mkSimpleEpaAnno (lexToEpa gen) <> mkHoleAnnoFor n')
    e
    n'

_example1 :: Text
_example1 =
  Text.unlines
    [ "     foo"
    , " AND bar"
    ]

_example1b :: Text
_example1b =
  Text.unlines
    [ "     foo"
    , " AND NOT bar"
    ]

_example2 :: Text
_example2 =
  Text.unlines
    [ "        foo"
    , "     OR bar"
    , " AND baz"
    ]

_example3 :: Text
_example3 =
  Text.unlines
    [ "        foo"
    , "     OR bar"
    , " AND    foo"
    , "     OR baz"
    ]

_example3b :: Text
_example3b =
  Text.unlines
    [ "     NOT    foo"
    , "         OR bar"
    , " AND        foo"
    , "     OR NOT baz"
    ]

_example4 :: Text
_example4 =
  Text.unlines
    [ "        foo"
    , "    AND bar"
    , " OR     baz"
    ]

_example5 :: Text
_example5 =
  Text.unlines
    [ "        foo"
    , "    AND bar"
    , "    AND foobar"
    , " OR     baz"
    ]

_example6 :: Text
_example6 =
  Text.unlines
    [ "            foo"
    , "        AND bar"
    , "     OR     baz"
    , " AND        foobar"
    ]

_example7 :: Text
_example7 =
  Text.unlines
    [ "            foo IS x"
    , "        AND bar IS y"
    , "     OR     baz IS z"
    ]

_example7b :: Text
_example7b =
  Text.unlines
    [ "               foo"
    , "            IS x"
    , "        AND    bar"
    , "            IS y"
    , "     OR        baz"
    , "            IS z"
    ]

_example8 :: Text
_example8 =
  Text.unlines
    [ "          b's stage     IS Seed"
    , "    AND   b's sector    IS `Information Technology`"
    , "    AND   b's stage_com IS Pre_Revenue"
    , " AND      b's stage     IS `Series A`"
    , "    OR    b's sector    IS `Information Technology`"
    , "    AND   b's stage_com IS Pre_Profit"
    , " OR     inv's wants_ESG"
    , "    AND   b's has_ESG"
    ]

_example9 :: Text
_example9 =
  Text.unlines
    [ "     foo"
    , " AND bar"
    , " OR  foo"
    , " AND baz"
    ]

_example9b :: Text
_example9b =
  Text.unlines
    [ "     foo"
    , " OR  bar"
    , " AND foo"
    , " OR  baz"
    ]

_example10 :: Text
_example10 =
  Text.unlines
    [ "     foo"
    , " AND bar"
    , " AND baz"
    ]

-- This looks wrong, should be foo (AND bar) OR baz
_example11a :: Text
_example11a =
      " foo AND bar OR baz"

-- This is unclear
_example11b :: Text
_example11b =
  Text.unlines
    [ " foo "
    , "     AND bar"
    , "             OR baz"
    ]

_example11c :: Text
_example11c =
  Text.unlines
    [ "                foo"
    , "     AND        bar"
    , "             OR baz"
    ]

-- This is unclear, probably (foo AND bar) OR baz
_example11d :: Text
_example11d =
  Text.unlines
    [ " foo AND bar"
    , "     OR  baz"
    ]

-- Hannes says: (foo OR bar) AND baz
_example11e :: Text
_example11e =
  Text.unlines
    [ " foo OR  bar"
    , "     AND baz"
    ]

-- ----------------------------------------------------------------------------
-- Nlg Annotation parsers.
-- Parse NLG annotations such that we can process them later.
-- ----------------------------------------------------------------------------

execNlgParserForTokens :: Parser a -> NormalizedUri -> Text -> [PosToken] -> Either (ParseErrorBundle TokenStream ParseFailure) a
execNlgParserForTokens p uri input ts =
  case runJl4Parser env st p (showNormalizedUri uri) stream of
    Left err -> Left err
    Right (a, _pstate) -> Right a
  where
    env = Env
      { moduleUri = uri
      , ofIsAnchor = False
      , clauseCtx = topClauseCtx pos1
      , memoiseGroups = True
      }
    st = PState
      { nlgs = []
      , comments = []
      , refs = []
      , descs = []
      , fixities = []
      , nonassertables = []
      , endsBecauses = []
      , langs = []
      , notReachChanges = []
      , arithLayoutChanges = []
      }
    stream = MkTokenStream (Text.unpack input) ts

-- ----------------------------------------------------------------------------
-- JL4 parsers
-- ----------------------------------------------------------------------------

execParser :: (Resolve.HasNlg a, Resolve.HasDesc a, Resolve.HasRef a, Resolve.HasFixity a, Resolve.HasNonassertable a, Resolve.HasEndsBecause a) => Parser a -> NormalizedUri -> Text -> Either (NonEmpty PError) (a, [Resolve.Warning], PState)
execParser p uri input =
  case execLexer uri input of
    Left errs -> Left errs
    Right ts -> execParserForTokens p uri input ts

execParserForTokens :: (Resolve.HasNlg a, Resolve.HasDesc a, Resolve.HasRef a, Resolve.HasFixity a, Resolve.HasNonassertable a, Resolve.HasEndsBecause a) => Parser a -> NormalizedUri -> Text -> [PosToken] -> Either (NonEmpty PError) (a, [Resolve.Warning], PState)
execParserForTokens = execParserForTokensWith True

-- | 'execParserForTokens', with 'memoGroupAt' on ('True') or off; see
-- 'memoiseGroups'.
execParserForTokensWith :: (Resolve.HasNlg a, Resolve.HasDesc a, Resolve.HasRef a, Resolve.HasFixity a, Resolve.HasNonassertable a, Resolve.HasEndsBecause a) => Bool -> Parser a -> NormalizedUri -> Text -> [PosToken] -> Either (NonEmpty PError) (a, [Resolve.Warning], PState)
execParserForTokensWith memoise p file =
  execParserForTokensIn
    Env
      { moduleUri = file
      , ofIsAnchor = False
      , clauseCtx = topClauseCtx pos1
      , memoiseGroups = memoise
      }
    p
    file

-- | 'execParserForTokensWith' in the given 'Env'.
execParserForTokensIn :: (Resolve.HasNlg a, Resolve.HasDesc a, Resolve.HasRef a, Resolve.HasFixity a, Resolve.HasNonassertable a, Resolve.HasEndsBecause a) => Env -> Parser a -> NormalizedUri -> Text -> [PosToken] -> Either (NonEmpty PError) (a, [Resolve.Warning], PState)
execParserForTokensIn env p file input ts =
  case runJl4Parser env st p (showNormalizedUri file) stream  of
    Left err -> Left (bundleToPErrors "parser" (Just . tokenKindSlug . computedPayload) err {bundleErrors = fmap endingMisplaced (bundleErrors err)})
    Right (a, pstate)  ->
      let
        -- The module's declared language, or `en`. Taken as the LAST
        -- declaration in source order: `langs` accumulates by prepending, so
        -- the head is the last one written. Two declarations that name
        -- different languages are reported by 'overriddenLangWarnings', which
        -- reads the token stream because it needs each line's range.
        moduleLang = fromMaybe defaultModuleLang (listToMaybe pstate.langs)
        -- Stamp every untagged annotation with it BEFORE attachment, which is
        -- what makes `@lang he` mean exactly "tag every herald in this module
        -- `:he`" rather than a second mechanism with its own precedence — and
        -- makes it order-independent, since pstate is complete by now.
        localisedNlgs = fmap (withDefaultLang moduleLang) pstate.nlgs
        (withNlg, nlgS) = Resolve.addNlgCommentsToAst moduleLang pstate.langs localisedNlgs a
        (withDesc, descS) = Resolve.addDescCommentsToAst (marksInCode ts) pstate.descs withNlg
        (withFixity, fixityS) = Resolve.addFixityCommentsToAst pstate.fixities withDesc
        (withNonassertable, naS) = Resolve.addNonassertableCommentsToAst pstate.nonassertables withFixity
        (withEndsBecause, ebS) = Resolve.addEndsBecauseCommentsToAst pstate.endsBecauses withNonassertable
        (annotatedA, refS) = Resolve.addRefCommentsToAst (Resolve.trailingRefsOf ts) pstate.refs withEndsBecause
        refWarnings = fmap Resolve.renderRefWarning refS.refWarnings
        fixityWarnings = fmap Resolve.renderFixityWarning fixityS.fixityWarnings
        naWarnings = fmap Resolve.renderNonassertableWarning naS.nonassertableWarnings
        ebWarnings = fmap Resolve.renderEndsBecauseWarning ebS.endsBecauseWarnings
      in
        Right (annotatedA, overriddenLangWarnings ts ++ spacedSlotWarnings ts ++ nlgS.warnings ++ refWarnings ++ fixityWarnings ++ naWarnings ++ ebWarnings ++ unusedDescWarnings descS ++ notReachWarnings pstate ++ arithLayoutWarnings pstate, pstate)
  where
    st = PState
      { nlgs = []
      , comments = []
      , refs = []
      , descs = []
      , fixities = []
      , nonassertables = []
      , endsBecauses = []
      , langs = []
      , notReachChanges = []
      , arithLayoutChanges = []
      }
    stream = MkTokenStream (Text.unpack input) ts

runJl4Parser :: Env -> PState -> Parser a -> FilePath -> TokenStream -> Either (ParseErrorBundle TokenStream ParseFailure) (a, PState)
runJl4Parser env initState p input stream =
  evalState
    (runParserT (runStateT (runReaderT (p <* eof) env) initState) input stream)
    emptyGroupMemo

-- ----------------------------------------------------------------------------
-- JL4 Program parser
-- ----------------------------------------------------------------------------

execProgramParser :: NormalizedUri -> Text -> Either (NonEmpty PError) (Module Name, [Resolve.Warning])
execProgramParser uri input =
  forgetPState $ execParser (module' uri) uri input
  where
    forgetPState = fmap (\(p, warns, _) -> (p, warns))

execProgramParserForTokens :: NormalizedUri -> Text -> [PosToken] -> Either (NonEmpty PError) (Module Name, [Resolve.Warning])
execProgramParserForTokens uri input ts =
  forgetPState $  execParserForTokens (module' uri) uri input ts
  where
    forgetPState = fmap (\(p, warns, _) -> (p, warns))

-- | 'execProgramParser' with 'memoGroupAt' switched off, so that every
-- bracketed group is parsed afresh wherever it is reached. That takes time
-- exponential in how deeply groups nest, and the answer must be identical: it
-- exists for the tests that check so (see 'memoGroup').
execProgramParserUnmemoised :: NormalizedUri -> Text -> Either (NonEmpty PError) (Module Name, [Resolve.Warning])
execProgramParserUnmemoised uri input = do
  ts <- execLexer uri input
  (\ (m, warns, _) -> (m, warns)) <$> execParserForTokensWith False (module' uri) uri input ts

-- ----------------------------------------------------------------------------
-- jl4 specific annotation helpers
-- ----------------------------------------------------------------------------

type AnnoParser = AnnoParser_ Parser PosToken

type Epa = Epa_ PosToken

type Lexeme = Lexeme_ PosToken
