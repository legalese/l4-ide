{-# LANGUAGE ApplicativeDo #-}
{-# LANGUAGE DataKinds #-}
{-# LANGUAGE GADTs #-}
{-# LANGUAGE RecordWildCards #-}
{-# LANGUAGE ViewPatterns #-}
module L4.Parser (
  -- * Public API
  parseFile,
  execParser,
  execParserWithHints,
  execParserForTokens,
  execParserForTokensWithHints,
  module',
  PError (..),
  mkPError,
  PState (..),
  langTagOfToken,
  declaredModuleLang,
  redundantLangEnRanges,
  overriddenLangWarnings,
  spacedSlotsIn,
  spacedSlotWarnings,
  MixfixHintRegistry,
  buildMixfixHintRegistry,
  emptyMixfixHintRegistry,
  hasMixfixHints,
  showKeywords,

  -- * Debug combinators
  expr,
  spaceOrAnnotations,

  -- * High-level JL4 parser
  execProgramParser,
  execProgramParserForTokens,
  execProgramParserWithHints,
  execProgramParserForTokensWithHints,
  execProgramParserWithHintPass,
  execProgramParserWithHintPassUnmemoised,
  execProgramParserForMixfixHints,
) where

import Base

import qualified Control.Applicative as Applicative
import Data.Char (isAlpha, isAlphaNum, isSpace, toUpper)
import Generics.SOP.BasicFunctors
import Generics.SOP.NS
import qualified Data.List.Extra as List
import qualified Data.IntMap.Strict as IntMap
import qualified Data.Map.Strict as Map
import qualified Data.Set as Set
import qualified Data.Text as Text
import qualified Data.Text.IO as Text
import GHC.Generics
import GHC.Records
import Optics
import Text.Megaparsec hiding (parseTest)
import qualified Text.Megaparsec.Char.Lexer as Lexer
import qualified Text.Megaparsec.Internal as Megaparsec
import Text.Pretty.Simple

import L4.Annotation
import L4.Lexer as L
import qualified L4.Parser.ResolveAnnotation as Resolve
import qualified L4.ParserCombinators as P
import L4.Syntax hiding (app, forall', fun, Env)
import qualified L4.Syntax
import L4.Parser.SrcSpan
import qualified Generics.SOP as SOP
import L4.Parser.Anno
import L4.Mixfix (MixfixInfo (..), MixfixPatternToken (..), givenParamNames)
import L4.Parser.MixfixRegistry

-- | The memo of bracketed groups and clause bodies ('GroupMemo') sits BELOW
-- megaparsec, where backtracking cannot roll it back: a group parsed inside an
-- alternative that then fails stays parsed. Everything above megaparsec
-- ('Env', 'PState') is rolled back with the parser state, as before.
type Parser = ReaderT Env (StateT PState (ParsecT ParseFailure TokenStream (StateT GroupMemo Identity)))

data Env = Env
  { moduleUri :: NormalizedUri
  , mixfixHints :: MixfixHintRegistry
    -- ^ The mixfix words in scope, fixed for a whole run except that the body
    -- of a rule reads them with the rule's own inputs shadowed
    -- ('shadowMixfixWords', set by 'clauseBody'). Which inputs those are is
    -- decided by the position: every body is read under the one signature
    -- that precedes it.
  , clauseCtx :: ClauseCtx
    -- ^ Where a rule parsed here sits, which decides whether it takes a
    -- @HENCE@ or @LEST@ written on a later line (smucclaw/l4-ide#1068; see
    -- 'obligation'). Set by 'obligation' around its @HENCE@ and @LEST@
    -- bodies, reset by 'paren' to @'topClauseCtx' 1@, and set by
    -- 'clauseBody' to @'topClauseCtx'@ of the clause's own column;
    -- everything else inherits it. It and 'mixfixHints' are the only fields
    -- any parser changes with 'local'.
    --
    -- The memo need not key on it: 'parenExpr' memoises 'paren', which
    -- resets it before anything inside reads it, and 'clauseBody' sets it
    -- from its own column and the enclosing 'standAside' and 'ruleOutside',
    -- all part of that memo's key. So every memoised parser's reply is
    -- independent of the rest of the context it was reached with.
  , memoiseGroups :: Bool
    -- ^ Does 'memoGroupAt' memoise? 'True' for every parse the tools run.
    -- 'False' parses a bracketed group afresh wherever it is reached, as the
    -- parser did before MATRYOSHKA, in time exponential in how deeply groups
    -- nest. It exists so that a test can check that the memo changes nothing
    -- ('execProgramParserWithHintPassUnmemoised'). Fixed for a whole run.
  , readsEveryInput :: Bool
    -- ^ Does a mixfix keyword take every input that follows it
    -- ('keywordInputs')? Only the parse that the rules' forms are found in
    -- does, and only when it has failed without
    -- ('execProgramParserForMixfixHints'). Fixed for a whole run.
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
    --   point. 'hence' has one caller on this branch, a rule's own slot
    --   ('obligation'; @RECORD@, @COMMIT@ and @ATTEST@ continuations are on
    --   @unstable@, not here). So that is everything a rule parses before its
    --   @HENCE@ slot: its action and its @WITHIN@. Everywhere else between
    --   the nearest brackets or definition and a rule, each rule outside has
    --   used the slot this one is nested in.
    -- * Where a @try@ around the parse would backtrack a refusal and another
    --   parse would then succeed, so that the run failed later at a token
    --   that is fine, naming nothing. Every @try@ in this module that can
    --   parse a rule as the last thing it parses, checked one by one
    --   (ClauseLayoutParserSpec, "every try that can end in a rule"):
    --
    --     - stands aside, because what follows a failed @try@ can succeed:
    --       an operator's right operand ('cont', 'singleLineExpressionCont'),
    --       a user-defined infix or mixfix operand ('infixAhead',
    --       'mixfixChainExprNextLine', which covers 'gatherChain'), and the
    --       values of @f WITH x IS ...@ ('baseExpr'' around 'namedApp');
    --     - needs nothing, because every alternative after it fails as well,
    --       so the refusal is the error furthest on and is the one reported:
    --       'event' in 'baseExpr'', 'decidePatternMatch' and the later
    --       clauses it reads, 'singleInlineLetDeclRelaxed', and
    --       @TIMEZONE IS@ ('topdecl').
    --
    --   The other @try@s parse no expression that can end in a rule: names,
    --   literals, patterns, section headings, postfix operators,
    --   projections, and look-aheads; a function's arguments ('parseAppArgs')
    --   are atoms, names and brackets here, so none ends in a rule.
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

-- | Only ever prepended to, and read only once the parse is over: 'memoGroupAt' replays a group's additions on that basis.
data PState = PState
  { comments :: [Comment]
  , nlgs :: [Nlg]
  , refs :: [Ref]
  , descs :: [Desc]
  , langs :: [LangTag]
    -- ^ @\@lang@ declarations seen, most recent first. A list rather than a
    -- 'Maybe', so that a second declaration does not silently overwrite the
    -- first. Only the tags are kept; 'overriddenLangWarnings' reports a
    -- conflict from the token stream, which has each line's range.
  }
  deriving stock (Show, Eq, Generic)
  deriving (Semigroup, Monoid) via Generically PState

addNlg :: Nlg -> PState -> PState
addNlg n s = over #nlgs (n:) s

addLang :: LangTag -> PState -> PState
addLang l s = over #langs (l:) s

addRef :: Ref -> PState -> PState
addRef ref s = over #refs (ref:) s

addDesc :: Desc -> PState -> PState
addDesc desc s = over #descs (desc:) s

spaces :: Parser [PosToken]
spaces =
  takeWhileP (Just "space token") isSpaceToken

spaceOrAnnotations :: Parser (Lexeme ())
spaceOrAnnotations = do
  ws <- spaces
  nlgs :: [NS Epa [Ref, Nlg, Desc, (), LangTag]] <- many (fmap (S . S . S . S . Z) langP <|> fmap (S . S . S . Z) refAdditionalP <|> fmap (S . S . Z) descP <|> fmap (S . Z) nlgAnnotationP <|> fmap Z refP)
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
-- 'execParserForTokensWithHints' applies below: it takes @listToMaybe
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
-- @listToMaybe pstate.langs@ in 'execParserForTokensWithHints').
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
      let (before, afterBefore) = span isSpace rest
      (nm, afterName) <- slotName afterBefore
      let (trailing, afterTrailing) = span isSpace afterName
      '%' : after <- Just afterTrailing
      guard (not (null before && null trailing))
      guard (not (runsIntoWord after))
      pure (before <> nm <> trailing <> "%", nm, after)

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
  -- byte for byte; the stored Text is the READER's copy and is decoded here,
  -- so this field is off the print path. See 'L4.Lexer.unescapeRefText'.
  pure $ fmap (MkRef (mkSimpleEpaAnno refExpr)) (fmap unescapeRefText refExpr)

descP :: Parser (Epa Desc)
descP = do
  e <- hidden $ spacedTokenWs (\ case
    TAnnotations (TDesc t) -> Just t
    TAnnotations (TExport t) -> Just (" export" <> t)
    _ -> Nothing
    )
    "Description annotation"
  pure $ fmap (MkDesc (mkSimpleEpaAnno e)) e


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

addAnnotation :: NS Epa (Ref : Nlg : Desc : () : LangTag : xs) -> Parser ()
addAnnotation = \ case
  S (S (Z desc)) -> modify' (addDesc desc.payload)
  S (Z nlg) -> modify' (addNlg nlg.payload)
  Z ref -> modify' (addRef ref.payload)
  S (S (S (S (Z lang)))) -> modify' (addLang lang.payload)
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
      <*> annoHole (lsepBy (const (topdeclWithRecovery 0)) (spacedSymbol_ TSemicolon))

section :: Int -> Parser (Section Name)
section n = attachAnno $
  MkSection emptyAnno
    <$> (wrapAnnoParser (try do
           wa@WithAnno {payload = syms} <- unwrapAnnoParser sectionSymbols
           guard (syms >= n)
           pure wa) *> annoHole (optional name)
        )
    <*> annoHole (optional aka)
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
    <|> Decide    emptyAnno <$> annoHole (try (decidePatternMatch sig) <|> decideNotInMixfixForm sig)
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

contractEvents :: AnnoParser [Expr Name]
contractEvents = annoHole $ lmany (const expr)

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
-- everywhere in L4's layout, a tab bringing the indentation to the next
-- multiple of eight and any other whitespace character adding one, and the
-- service's text filter counts them the same way when it keeps a directive's
-- lines together, so the two agree on whether a line is indented further
-- than the directive. A BECAUSE further left is an error, at the BECAUSE,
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
      <*> optional (annoLexeme (spacedKeyword_ TKIs) *> {- optional article *> -} annoHole (indented type' current))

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
  recordDecl <|> enumOrSynonymDecl

recordDecl :: Parser (TypeDecl Name)
recordDecl =
  attachAnno $
    RecordDecl emptyAnno
      <$> annoHole (pure Nothing)
      <*> recordDecl'

recordDecl' :: AnnoParser [TypedName Name]
recordDecl' =
     annoLexeme (spacedKeyword_ TKHas)
  *> annoHole (lsepBy (const reqParam) (spacedSymbol_ TComma))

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
conDecl =
  attachAnno $
    MkConDecl emptyAnno
      <$> annoHole name
      <*> option [] recordDecl'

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
          <*> annoHole (clauseBody sig current)

    meansKW current =
      attachAnno $
        MkDecide emptyAnno
          <$> annoHole (pure sig)
          <*> annoHole appForm
          <*  annoLexeme (spacedKeyword_ TKMeans)
          <*> annoHole (clauseBody sig current)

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
      firstClause <- pmClause sig clauseCol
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
    hints <- asks (.mixfixHints)
    for_ (mixfixFormClause hints (givenTermNames sig) (zip (start : restStarts) clauses)) \ (off, msg) ->
      registerParseError (FancyError off (Set.singleton (ErrorFail (Text.unpack msg))))
    pure (desugarPatternClauses sig rawToks firstClause rest)
  where
    sameHeadClause clauseCol h ar = do
      c <- pmClause sig clauseCol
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
-- one definition's answer, 0, where the line meant 1. Two lines
-- @c `costs` 0@ and @c `costs` n@ were read as a group defining a rule named
-- like its own input, and refused in twelve messages, three of them with no
-- location (both found by the pre-review of legalese\/l4-ide#545,
-- 2026-10-13). What the drafter meant is plain from the line, so it is
-- refused here, once, at its first token.
--
-- Two things show the form, and the parser can see both:
--
--  * the line is written as a mixfix rule in scope, imports included
--    ('mixfixRulesWrittenAs'): as long as the rule's pattern, with the rule's
--    words where the pattern has them. That is the exact test. It needs the
--    rule to be a definition that the first parse (which has no hints) could
--    read as one, so it does not see a rule that is itself written as
--    clauses. A token that sits where the rule has a word but is one of the
--    group's own GIVEN inputs is an input, not the word: @DECIDE fee costs 0@
--    under a GIVEN that names @costs@ is an ordinary rule called @fee@, and
--    is left alone.
--
--  * the head is one of the group's own GIVEN inputs, followed by a word that
--    is none. A definition whose head is also one of its inputs is already
--    refused, written any way ("the defined term and all its inputs must have
--    distinct names"), so this refuses nothing that was accepted. It shows
--    the form of a rule that has no definition, only the clauses.
--
-- Returns the first such clause, with the offset it starts at.
mixfixFormClause :: MixfixHintRegistry -> [Name] -> [(Int, PMClause)] -> Maybe (Int, Text)
mixfixFormClause hints inputs = listToMaybe . mapMaybe check
  where
    inputNames = map rawName inputs
    check (off, c) = (,) off <$> (writtenAsRule c <|> afterInput c)

    writtenAsRule c = do
      rule <- listToMaybe (mixfixRulesWrittenAs inputNames (Just (rawName (pmHead c)) : map barePattern (pmPats c)) hints)
      pure $ mixfixFormMessage
        "This clause is written the way a rule with a word between its inputs is written, like this one:"
        (showMixfixPattern rule)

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

    barePattern = \ case
      PatApp _ n [] -> Just (rawName n)
      _             -> Nothing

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

-- | A definition that is parsed as a definition ('decide'), unless it is
-- written in the form of a mixfix rule but not with that rule's inputs: then
-- the parse is as it was and the one error is registered.
--
-- A line like @Red `costs` n MEANS 1@, with no literal in it, is no clause
-- ('decidePatternMatch' turned it down), so it is read as a definition of a
-- rule named @Red@ with the inputs @costs@ and @n@. It checked, and
-- @Red `costs` 0@ went on giving the one definition's answer, 0, where the
-- line meant 1. Every token of a real definition of a mixfix rule that is not
-- one of its words is an input its GIVEN names, so a line in a rule's form
-- that holds a name which is none is no definition of that rule, whatever the
-- drafter meant it as.
-- A second definition of the same words with a GIVEN of its own, for other
-- types, names its own inputs and is not touched. (The example line has no
-- GIVEN of its own, so every input of the form it holds counts as a stray.)
-- Neither is a definition whose GIVEN names, where the rule has a word, an
-- input of its own: @total plus y@ with a GIVEN of @plus@ and @y@ is a rule
-- called @total@ that takes those two, beside a rule @a `plus` b@.
decideNotInMixfixForm :: TypeSig Name -> Parser (Decide Name)
decideNotInMixfixForm sig = do
  off <- getOffset
  d@(MkDecide _ _ (MkAppForm _ hd args _) _) <- decide sig
  hints <- asks (.mixfixHints)
  let toks = hd : args
      inputNames = givenParamNames sig
      strays rule = [ t | (MixfixParam _, t) <- zip rule.pattern toks, rawName t `notElem` inputNames ]
      rules = mixfixRulesWrittenAs inputNames (map (Just . rawName) toks) hints
  for_ (traverse (\ rule -> (,) rule <$> listToMaybe (strays rule)) rules >>= listToMaybe) \ (rule, stray) ->
    registerParseError $ FancyError off $ Set.singleton $ ErrorFail $ Text.unpack $ Text.unlines
      [ "This definition is written the way the rule"
      , ""
      , "  " <> showMixfixPattern rule
      , ""
      , "is written, but " <> rawNameToText (rawName stray) <> " is not an input its GIVEN names, so it is read as a rule of its own."
      , "A rule written that way is one definition, with no cases of its own."
      , "To treat some input differently, write the rule once and tell the cases apart inside it with CONSIDER."
      ]
  pure d

-- | Parse a single clause, in either the @DECIDE head pats IS body@ form or the
-- @head pats MEANS body@ form. Argument patterns are parsed with
-- 'atomicPattern', so applied constructors must be parenthesised (as in
-- Haskell), e.g. @(JUST n)@ or @(x FOLLOWED BY xs)@.
pmClause :: TypeSig Name -> Pos -> Parser PMClause
pmClause sig clauseCol =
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
      b  <- clauseBody sig clauseCol
      pure (PMClause hd ps ak b)
    pmMeansForm = do
      hd <- name
      ps <- pmArgs
      ak <- optional aka
      _  <- spacedKeyword_ TKMeans
      b  <- clauseBody sig clauseCol
      pure (PMClause hd ps ak b)

-- | The body of a @DECIDE@ or @MEANS@ clause that starts in column @col@, in a
-- rule with this signature, parsed at most once per position ('memoGroupAt').
-- Every definition is read first as a clause ('pmClause', for
-- 'decidePatternMatch') and, unless it starts a clause group, again as an
-- ordinary definition ('decide'); both readings parse the same body at the
-- same position with the same column and the same signature, so the second
-- replays the first instead of parsing the body again.
--
-- The body's 'clauseCtx' is @'topClauseCtx' col@, keeping only the enclosing
-- 'standAside' (a @WHERE@ inside a rule's @WITHIN@ is still inside it) and
-- whether a rule is open outside ('ruleOutside'), set inside the memo so the
-- memoised parser depends on nothing but the position, @col@ and those two
-- flags, which make its key: the outermost rule of a definition takes any
-- @HENCE@ or @LEST@ written right of the definition.
--
-- The body reads the mixfix words with the rule's own inputs shadowed
-- ('shadowMixfixWords'), also inside the memo. That makes the memoised parser
-- depend on the signature as well, which the position already fixes: a body
-- follows one signature, in every reading of it (smucclaw\/l4-ide#1076).
clauseBody :: TypeSig Name -> Pos -> Parser (Expr Name)
clauseBody sig col = do
  outer <- asks (.clauseCtx)
  let outerAside = outer.standAside
      -- Inside a rule's body, that rule is still open and may take a HENCE
      -- or LEST written after the definition (smucclaw/l4-ide#1074, F3).
      inRule = outer.ruleOutside || isJust outer.nestedIn
  memoGroupAt (4 * unPos col + 2 * fromEnum inRule + fromEnum outerAside) #clauseBodies
    (local (\ e -> e { clauseCtx = (topClauseCtx col) { standAside = outerAside, ruleOutside = inRule }
                     , mixfixHints = shadowMixfixWords inputWords e.mixfixHints
                     })
           (indentedExpr col))
  where
    inputWords = map rawName (givenTermNames sig)

-- | Every outcome 'memoGroupAt' has recorded in one run of the parser, and
-- what the clause parsers have learnt, by position. It lives below megaparsec
-- in the 'Parser' stack, so backtracking does not discard it.
data GroupMemo = MkGroupMemo
  { exprGroups :: !(IntMap.IntMap (GroupReply (Expr Name)))
    -- ^ A bracketed expression ('parenExpr').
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
emptyGroupMemo = MkGroupMemo IntMap.empty IntMap.empty IntMap.empty []

-- | Everything one parse of a group came to, as megaparsec reports it: the
-- state it left (offset, input, delayed errors), whether it consumed input,
-- and either the value with its hints and the annotations it collected, or
-- the error. 'Megaparsec.runParsecT' produces it and 'memoGroupAt' replays it.
type GroupReply a = Megaparsec.Reply ParseFailure TokenStream (a, PState)

-- | A bracketed expression, @(e)@, parsed at most once per position: see
-- 'memoGroup'.
parenExpr :: Parser (Expr Name)
parenExpr = memoGroup #exprGroups (paren expr)

-- | @memoGroup table p@ behaves exactly as @p@, but parses at most once at
-- each position (MATRYOSHKA, smucclaw/l4-ide#1017).
--
-- __Why.__ A bracketed group can be parsed more than once at the same
-- position, by two alternatives that both start with it, and when the group
-- holds the next group, that doubles with every level of nesting. Here the
-- second parse of a group at a position replays the first. Since
-- 'parenExprOrProjection' and 'postfixOrInfix' read a group once, few groups
-- are reached twice; the memo bounds whatever alternatives still do.
--
-- __Why replaying is exact.__ The first parse runs @p@ to completion with
-- 'Megaparsec.runParsecT', which records everything megaparsec would have
-- handed on to what follows: the state @p@ left, whether it consumed input,
-- and its value and hints or its error. Replaying hands exactly that on, to
-- the same continuations. That gives the same answer as parsing again
-- because what @p@ does depends on nothing but the position, which is the
-- key:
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
--   * of the 'Env', only 'clauseCtx' and 'mixfixHints' are ever changed
--     with 'local', and no memoised parser's reply depends on the
--     'clauseCtx' it was reached with (see there); 'clauseBody' sets
--     'mixfixHints' from the signature of the rule whose body it parses,
--     which is the same for every reading of a position, so the hints a
--     position is read with are fixed too; the module's URI is fixed for a
--     whole run, and so is this memo, which a run starts empty
--     ('runJl4Parser');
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
-- @p@ wherever it is reached at the same position with the same @k@.
-- 'clauseBody' passes four times its column, plus two when 'ruleOutside' is
-- set and one when 'standAside' is. (Numbers from 16383 up share one key; no
-- column is that wide.)
memoGroupAt :: Int -> Lens' GroupMemo (IntMap.IntMap (GroupReply a)) -> Parser a -> Parser a
memoGroupAt extra table p =
  ReaderT \ env ->
    if env.memoiseGroups
      then memoised env
      else runReaderT p env
  where
    memoised env = StateT \ outer -> Megaparsec.ParsecT \ s cok cerr eok eerr -> do
      let key = s.stateOffset * 16384 + min 16383 extra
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
-- where backtracking does not undo them, and 'decidePatternMatch' fails at
-- once at any of them.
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


-- | Extract the term (value) parameter names from a GIVEN signature, skipping
-- type parameters (@x IS A TYPE@). These are used as the CONSIDER scrutinees.
givenTermNames :: TypeSig Name -> [Name]
givenTermNames = map fst . givenTermParams

-- | The term parameters of a GIVEN signature, each with whether it declares
-- a type.
givenTermParams :: TypeSig Name -> [(Name, Bool)]
givenTermParams (MkTypeSig _ (MkGivenSig _ otns) _) =
  [ (n, isJust mt) | MkOptionallyTypedName _ n mt <- otns, notTypeParam mt ]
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
-- definition's comments, @\@desc@ or @\@export@.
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

-- | @( p )@. A rule inside competes for a @HENCE@ or @LEST@ only with rules
-- inside the same brackets ('clauseCtx' is reset to @'topClauseCtx' 1@).
paren :: (AnnoToken a ~ PosToken, HasAnno a, HasSrcRange a) => Parser a -> Parser a
paren p =
  inlineAnnoHole $
    id
    <$  annoLexeme (spacedSymbol_ TPOpen)
    <*> annoHole (local (\ e -> e { clauseCtx = topClauseCtx pos1 }) p)
    <*  annoLexeme (spacedSymbol_ TPClose)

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
      <*> optional (annoLexeme (spacedKeyword_ TKMeans) *> annoHole (indentedExpr current))

param :: Parser (OptionallyTypedName Name)
param =
  attachAnno $
    MkOptionallyTypedName emptyAnno
      <$> annoHole name
      <*> optional (annoLexeme separator *> {- optional article *> -} annoHole type')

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
  withIndent GT p $ \ _ -> do
    l <- currentLine
    -- Use mixfixChainExpr to collect linear mixfix chains before operator parsing
    e <- mixfixChainExpr
    efs <- many (expressionCont p)
    mw <- optional (whereExpr p)
    pure ((maybe id id mw) (combine End l e efs))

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
-- CAVEAT (pre-existing): the HEAD of a directive expression parses via
-- 'mixfixChainExpr', which accepts an aligned mixfix chain keyword on the
-- next line even without a '#' marker — so a directive head can absorb an
-- unmarked continuation line that starts with a chain keyword at the right
-- column. Operand positions ('singleLineExpressionCont') use
-- 'mixfixChainOperand' (same-line only) and do not have this hole.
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
  -- Use mixfixChainExpr for the initial expression to collect linear mixfix chains
  e <- mixfixChainExpr
  -- Only apply line checking to expression continuations (operators)
  efs <- many (singleLineExpressionCont startLine)
  pure (combine End startLine e efs)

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
  -- Now parse the operator and argument (mixfixChainOperand, in lockstep with
  -- expressionCont, so #EVAL operands admit user-defined infix operators too;
  -- same-line keywords only, preserving the directive's line discipline)
  (prio, assoc, op) <- operator
  l <- currentLine
  arg <- standingAside mixfixChainOperand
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

-- | The operand after a built-in operator parses via 'mixfixChainOperand' —
-- the chain-head production ('indentedExpr', 'singleLineExpr') restricted to
-- same-line chain keywords — so a user-defined infix operator is admitted on
-- both sides of every built-in operator and binds tighter than all of them,
-- exactly as prefix application already does. The assembled chain reaches
-- 'combine' as a single pre-built operand. Before this, a user-defined
-- infix call was admitted only at the outermost level of an expression or
-- inside parentheses. Same-line only, because
-- operand position lacks the @withIndent GT@ column guard that protects
-- chain heads from capturing an aligned next-line declaration.
expressionCont :: Pos -> Parser (Cont Expr)
expressionCont p = cont operator mixfixChainOperand p

data ExprLineInfo =
  MkExprLineInfo
    { exprEndLine :: !Int
    , exprIndentColumn :: !(Maybe Int)
    }
  deriving stock (Eq, Show)

defaultExprLineInfo :: ExprLineInfo
defaultExprLineInfo = MkExprLineInfo 0 Nothing

mkExprLineInfo :: SrcRange -> ExprLineInfo
mkExprLineInfo MkSrcRange{start = MkSrcPos{column}, end = MkSrcPos{line}} =
  MkExprLineInfo
    { exprEndLine = line
    , exprIndentColumn = Just column
    }

exprLineInfoWithFallback :: ExprLineInfo -> Maybe SrcRange -> Maybe Int -> ExprLineInfo
exprLineInfoWithFallback fallback Nothing fallbackIndent =
  fallback {exprIndentColumn = fallback.exprIndentColumn <|> fallbackIndent}
exprLineInfoWithFallback _ (Just rng) _ = mkExprLineInfo rng

isQuotedIdentifierToken :: PosToken -> Bool
isQuotedIdentifierToken MkPosToken{payload = L.TIdentifiers (L.TQuoted _)} = True
isQuotedIdentifierToken _ = False

keywordAlignedWith :: Bool -> ExprLineInfo -> SrcPos -> Bool
keywordAlignedWith allowNextLine MkExprLineInfo{..} MkSrcPos{line = tokLine, column = tokColumn} =
  tokLine == exprEndLine
    || (allowNextLine
        && maybe False
            (\ indent ->
               tokColumn == indent
                 && (exprEndLine == 0 || tokLine == exprEndLine + 1))
            exprIndentColumn)

-- | Like 'postfixP' but passes the ending line of the parsed expression to
-- a line-aware postfix parser. This is used for mixfix postfix operators
-- which must be on the same line as the base expression.
postfixPWithLine :: (HasAnno a, HasSrcRange a) => (ExprLineInfo -> Parser (a -> a)) -> Parser (a -> a) -> Parser a -> Parser a
postfixPWithLine lineAwareOps regularOps p =
  p >>= postfixAfter lineAwareOps regularOps

-- | The postfix half of 'postfixPWithLine', on an operand that has already
-- been parsed: at most one postfix operator.
postfixAfter :: (HasAnno a, HasSrcRange a) => (ExprLineInfo -> Parser (a -> a)) -> Parser (a -> a) -> a -> Parser a
postfixAfter lineAwareOps regularOps a = do
  let exprInfo = postfixLineInfo a
  mf <- optional (try (lineAwareOps exprInfo) <|> try regularOps)
  case mf of
    Nothing -> pure a
    Just f -> pure $ f a

-- | Where an operand ends, as the postfix operators see it.
postfixLineInfo :: (HasAnno a, HasSrcRange a) => a -> ExprLineInfo
postfixLineInfo a =
  let exprRange = rangeOf a <|> (getAnno a).range
  in  exprLineInfoWithFallback defaultExprLineInfo exprRange Nothing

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
  -- NOTE: Mixfix infix operators are now handled by mixfixChainExpr, not here.
  -- This allows collecting all mixfix tokens linearly rather than nesting binary ops.
  where
    spacedTokenOp_ = spacedToken_ . TOperators

-- | Regular postfix operators (percent, AS type)
regularPostfixOperator :: Parser (Expr Name -> Expr Name)
regularPostfixOperator =
      (\ op -> (postfix Percent   op)) <$> (spacedSymbol_ TPercent)
  <|> hidden postfixAsType
  where
    postfixAsType = do
      asAnno <- opToken (TKeywords TKAs)
      -- Optional article: AS A STRING / AS AN STRING / AS STRING
      articleLex <- optional (spacedKeyword_ TKA <|> spacedKeyword_ TKAn)
      typename <- name
      let articleAnno = maybe emptyAnno (mkSimpleEpaAnno . lexToEpa) articleLex
          typenameAnno = getAnno typename
          op = asAnno <> articleAnno <> typenameAnno
      -- For now, we only support AS STRING, but parser accepts any type name
      pure $ \ l -> AsString (fixAnnoSrcRange $ mkHoleAnnoFor l <> op) l

-- | Line-aware mixfix postfix operator parser.
-- Takes the ending line number of the base expression and only matches
-- if the postfix operator is on the same line.
-- e.g., `50 `percent`` becomes `App anno percent [50]`
-- We use `try` because if this is actually a binary operator (followed by
--
-- @notFollowedByOperand@ answers the one question 'mixfixPostfixHead' leaves
-- open: is the keyword followed, on the line its argument ends (which it is
-- given), by an operand of its own, which would make it infix rather than
-- postfix? It must succeed exactly when there is no such operand. Neither
-- caller parses that operand to find out, because parsing it here and again
-- as the infix operand is exponential when operands nest (MATRYOSHKA): see
-- 'postfixOrInfix' and 'genitiveAhead'.
mixfixPostfixOpWith :: (Int -> Parser ()) -> ExprLineInfo -> Parser (Expr Name -> Expr Name)
mixfixPostfixOpWith notFollowedByOperand exprLineInfo = hidden $ try $ do
  (eN, sameLine, isWord) <- mixfixPostfixHead exprLineInfo
  guard isWord
  unless sameLine $ do
    nextAfterKeyword <- optional (lookAhead (spaceOrAnnotations *> anySingle))
    let allowsPostfixNewline =
          case (exprLineInfo.exprIndentColumn, nextAfterKeyword) of
            (_, Nothing) -> True
            (Just indent, Just peekTok) -> peekTok.range.start.column < indent
            _ -> False
    guard allowsPostfixNewline
  -- Check that this is NOT followed by an expression ON THE SAME LINE
  -- (which would make it infix). Expressions on subsequent lines don't count.
  notFollowedByOperand exprLineInfo.exprEndLine
  let funcName = eN.payload
      op = mkSimpleEpaAnno eN
  pure $ \l -> App (fixAnnoSrcRange $ mkAnno [AnnoHole Nothing] <> mkHoleAnnoFor l <> op) funcName [l]

-- | The guards of a mixfix postfix operator, and its keyword, with whether
-- the keyword is on the line where its argument ends, and whether it is a
-- word that can follow an input in a rule in scope ('followsAnInput'; always,
-- when no rule is in scope: then the parser cannot tell). 'mixfixPostfixOpWith', 'infixAhead' and
-- 'closingKeyword' all start here, and must agree on it.
--
-- A name that is no word of a rule in scope is still read as infix when its
-- operand follows it on its line ('infixAhead'): @2 EXPONENT 3@ calls
-- @EXPONENT@ with 2 and 3. That reading must not depend on whether some
-- unrelated rule in scope, or in a file imported, is a mixfix rule; it used to
-- (smucclaw\/l4-ide#1127).
mixfixPostfixHead :: ExprLineInfo -> Parser (Epa Name, Bool, Bool)
mixfixPostfixHead exprLineInfo = do
  hints <- asks (.mixfixHints)
  let allowNextLine = hasMixfixHints hints
  -- Peek at the next token to check its line number
  nextTok <- lookAhead (spaceOrAnnotations *> anySingle)
  let allowWithToken = allowNextLine || isQuotedIdentifierToken nextTok
      tokStart = nextTok.range.start
      sameLine = tokStart.line == exprLineInfo.exprEndLine
  -- Only proceed if the keyword is on the same line or aligned with the
  -- previous operand's indentation on the next line.
  guard (keywordAlignedWith allowWithToken exprLineInfo tokStart)
  -- Accept both backticked names (`cubed`) and bare identifiers (cubed)
  -- The typechecker will validate if the identifier is a registered mixfix operator
  eN <- (MkName emptyAnno . NormalName) <<$>>
    (spacedToken (#_TIdentifiers % #_TQuoted) "mixfix postfix operator"
     <|> spacedToken (#_TIdentifiers % #_TIdentifier) "postfix identifier")
  let candidateRaw = rawName eN.payload
      isWord = not (hasMixfixHints hints) || followsAnInput candidateRaw hints
  pure (eN, sameLine, isWord)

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

-- | A same-line mixfix keyword and the operand after it, found by
-- 'postfixOrInfix' and already parsed: the keyword, the layout of the
-- operand's first token (what 'peekNextTokenLayout' reports there), and the
-- operand as 'keywordInputs' read it: the inputs before the last, and the
-- last as 'baseExpr'' parsed it, before any postfix operator.
data InfixAhead = MkInfixAhead (Epa Name) ExprLineInfo [Expr Name] (Expr Name)

-- | A base expression and at most one postfix operator; or, when a same-line
-- mixfix keyword with an operand after it follows the base expression, the
-- base expression and that keyword and operand ('InfixAhead').
-- 'mixfixChainExprNextLine', the only caller, continues the chain from an
-- 'InfixAhead' exactly as it would have from the keyword.
baseExprStep :: Parser (Expr Name, Maybe InfixAhead)
baseExprStep = do
  a <- baseExpr'
  postfixOrInfix (postfixLineInfo a).exprIndentColumn a

-- | The postfix half of 'baseExprStep', on a base expression already parsed.
--
-- __Why the operand is parsed here (MATRYOSHKA).__ In @a kw b@, a keyword
-- @kw@ that passes the postfix guards is still not a postfix operator when an
-- operand @b@ follows it on the same line: then it is infix, and the chain
-- needs @b@. This used to be decided by parsing @b@ inside a 'notFollowedBy'
-- and then, when that succeeded, parsing @b@ again as the chain's operand.
-- Nested, that doubles per level: @1 `plus` (1 `plus` (1 `plus` 1))@ nested
-- twelve deep did not finish in 30 s. 'infixAhead' parses @b@ once and keeps
-- it.
--
-- When 'infixAhead' fails, the operand look-ahead of the postfix reading is
-- certain to fail too, so the postfix reading skips it. Both start with
-- 'mixfixPostfixHead', and after it 'infixAhead' fails only where that
-- look-ahead fails: the keyword is not on the argument's last line, no token
-- follows the keyword on that line, or 'baseExpr'' fails there.
--
-- And when 'infixAhead' succeeds, the chain is certain to take the keyword:
-- for a keyword on the argument's last line, 'mixfixKeywordAligned' checks
-- what 'mixfixPostfixHead' checked, against the same line (both compute it
-- from the argument's range, and the head fails when it has none).
--
-- The column is that of the call the keyword is in ('keywordInputs').
postfixOrInfix :: Maybe Int -> Expr Name -> Parser (Expr Name, Maybe InfixAhead)
postfixOrInfix callColumn a = do
  mAhead <- optional (infixAhead callColumn (postfixLineInfo a))
  case mAhead of
    Just ahead -> pure (a, Just ahead)
    Nothing -> (, Nothing) <$> postfixStep a

-- | At most one postfix operator after an operand, when no infix keyword
-- follows it ('postfixOrInfix').
postfixStep :: Expr Name -> Parser (Expr Name)
postfixStep = postfixAfter (mixfixPostfixOpWith (\ _ -> pure ())) regularPostfixOperator

-- | 'postfixOrInfix' on the last input after a keyword of a mixfix call, with
-- one more reading before the postfix one: a word that ends a rule
-- ('closingKeyword') ends the call. Then the input comes back followed by
-- the word's marker, as a later keyword's marker follows its inputs in the
-- call ('pairToArgs'): @start `plus` 28 `days`@ is
-- @App plus [start, 28, days]@, which the rule @d `plus` n `days`@ matches.
-- Read as postfix, it was @App plus [start, App days [28]]@, which no rule
-- matches, and the checker looked for a rule called @days@
-- (smucclaw\/l4-ide#1127).
postfixInfixOrClosing :: Maybe Int -> Expr Name -> Parser ([Expr Name], Maybe InfixAhead)
postfixInfixOrClosing callColumn a = do
  mAhead <- optional (infixAhead callColumn (postfixLineInfo a))
  case mAhead of
    Just ahead -> pure ([a], Just ahead)
    Nothing -> do
      mClosing <- optional (closingKeyword (postfixLineInfo a))
      case mClosing of
        Just kw -> pure ([a, App (mkSimpleEpaAnno kw) kw.payload []], Nothing)
        Nothing -> (\ a' -> ([a'], Nothing)) <$> postfixStep a

-- | A word that ends the mixfix call whose last input it follows
-- ('closesMixfixCall'), on the line where that input ends. 'infixAhead' is
-- tried first, so no operand follows the word on its line.
closingKeyword :: ExprLineInfo -> Parser (Epa Name)
closingKeyword exprLineInfo = hidden $ try $ do
  (kw, sameLine, isWord) <- mixfixPostfixHead exprLineInfo
  guard (sameLine && isWord)
  hints <- asks (.mixfixHints)
  guard (closesMixfixCall (rawName kw.payload) hints)
  pure kw

-- | A mixfix keyword on the line where the argument ends, and the base
-- expression after it on that line.
--
-- The expression may start on a later line instead, right of the column the
-- call starts at, as the inputs of a keyword may ('keywordInputs'), where the
-- keyword is a word of a rule in scope and no rule in scope ends with it: then
-- it cannot be a postfix operator, which is what it was read as before, and
-- the expression on the next line was left over (smucclaw\/l4-ide#1127):
--
-- > three `years after`
-- >     (q PLUS 1)
--
-- A name that is no word of a rule in scope needs its operand on its own line
-- ('mixfixPostfixHead').
--
-- Like the look-ahead it replaces, it fails without consuming input or
-- leaving hints: the keyword's guards are 'hidden', and every later failure
-- happens past the keyword, so 'optional' discards it.
infixAhead :: Maybe Int -> ExprLineInfo -> Parser InfixAhead
infixAhead callColumn exprLineInfo = try $ do
  (kw, sameLine, isWord) <- hidden (mixfixPostfixHead exprLineInfo)
  guard sameLine
  hints <- asks (.mixfixHints)
  tok <- lookAhead anySingle
  let onLaterLine =
        isWord
          && hasMixfixHints hints
          && any (tok.range.start.column >) callColumn
          && null (mixfixRulesEndingWith (rawName kw.payload) hints)
          && startsKeywordInput hints tok.payload
  guard (tok.range.start.line == exprLineInfo.exprEndLine || onLaterLine)
  operandLayout <- peekNextTokenLayout
  (inputs, operand) <- standingAside (keywordInputs callColumn kw)
  pure (MkInfixAhead kw operandLayout inputs operand)

-- | The inputs after a mixfix keyword: those before the last, and the last as
-- 'baseExpr'' reads it, before any postfix operator.
--
-- After most keywords a rule takes one input, read as any operand is. Some
-- take more, one after another: @x `lies within` low high@. Read as one
-- operand, @low high@ would be @low@ applied to @high@. So where every rule in
-- scope with the keyword takes two or more inputs right after it
-- ('mixfixInputsAfter'), each input but the last is read on its own, as an
-- argument of a prefix call is: a name, a literal or a bracket, or a
-- projection of one (@person's age@). The parse that the rules are found in,
-- before the parser knows them, may read every input that follows a keyword
-- this way ('readsEveryInput').
--
-- An input follows the one before it where it starts on the line that one
-- ends, or on a later line right of the column the call starts at (the
-- 'Int', when known): as the arguments of @f x y@ may go on to a later line
-- right of @f@. Where none follows, the input before it is the last.
--
-- Whether another input follows is told from its first token, so that no
-- input is parsed twice (MATRYOSHKA, see 'postfixOrInfix').
keywordInputs :: Maybe Int -> Epa Name -> Parser ([Expr Name], Expr Name)
keywordInputs callColumn kw = do
  hints <- asks (.mixfixHints)
  everyInput <- asks (.readsEveryInput)
  let inputCount
        | everyInput = Just maxBound
        | otherwise = mixfixInputsAfter (rawName kw.payload) hints
  case inputCount of
    Just n | n >= 2 -> do
      startsInput <- inputAhead hints Nothing
      if startsInput then inputs hints n else ([],) <$> baseExpr'
    _ -> ([],) <$> baseExpr'
  where
    -- @n@ inputs still to read, the next of which starts here.
    inputs :: MixfixHintRegistry -> Int -> Parser ([Expr Name], Expr Name)
    inputs hints n = do
      input <- keywordInput
      more <- inputAhead hints ((.end.line) <$> rangeOf input)
      if not more then pure ([], input) else do
        (rest, lastInput) <- if n == 2 then ([],) <$> baseExpr' else inputs hints (n - 1)
        pure (input : rest, lastInput)

    -- Does an input start at the next token? After an input that ends on
    -- the given line, only on that line or right of the call's column.
    inputAhead :: MixfixHintRegistry -> Maybe Int -> Parser Bool
    inputAhead hints line = do
      next <- hidden (optional (lookAhead (spaceOrAnnotations *> anySingle)))
      pure $ case next of
        Nothing -> False
        Just tok -> follows tok.range.start && startsKeywordInput hints tok.payload
      where
        follows pos = case line of
          Nothing -> True
          Just l -> pos.line == l || any (pos.column >) callColumn

-- | Can an input of a mixfix keyword ('keywordInput') start with this token?
-- A name that is a keyword of a rule in scope, and can follow an input there
-- ('followsAnInput'), cannot: it is the next keyword.
startsKeywordInput :: MixfixHintRegistry -> TokenType -> Bool
startsKeywordInput hints = \ case
  TIdentifiers (TIdentifier t) -> not (followsAnInput (NormalName t) hints)
  TIdentifiers (TQuoted t) -> not (followsAnInput (NormalName t) hints)
  TLiterals _ -> True
  TSymbols TPOpen -> True
  _ -> False

-- | Can reading every input after a keyword ('readsEveryInput') parse a
-- module whose parse failed with this error? Only where the error is at an
-- input that follows another: at a token that can start an input, right after
-- one that can end an input, and not at the left margin, where a new
-- definition starts. Any other error is reported without parsing again, so
-- that a module being edited is not parsed twice for each mistake in it.
mayBeInputsInARow :: [PosToken] -> PError -> Bool
mayBeInputsInARow ts e = case splitAtError e ts of
  (before, errorToken : _) ->
    errorToken.range.start.column > 1
      && startsKeywordInput emptyMixfixHintRegistry errorToken.payload
      && case reverse before of
           previous : _ -> endsInput previous.payload
           [] -> False
  (_, []) -> False
  where
    endsInput = \ case
      TIdentifiers (TIdentifier _) -> True
      TIdentifiers (TQuoted _) -> True
      TLiterals _ -> True
      TSymbols TPClose -> True
      _ -> False

-- | A parse error at an input after a keyword whose rules take different
-- numbers of inputs after it, with a note that says so and names the rules.
-- The parser then reads one input after the keyword ('mixfixInputsAfter'), so
-- a call that gives it more fails at the next one, and the error alone does
-- not say why.
explainInputCounts :: MixfixHintRegistry -> [PosToken] -> PError -> PError
explainInputCounts hints ts e = case splitAtError e ts of
  (before, errorToken : _)
    | startsKeywordInput hints errorToken.payload
    , Just kw <- keywordBefore (0 :: Int) (reverse before)
    , counts@(_ : _ : _) <- Map.toList (mixfixInputCounts kw hints) ->
        PError
          { message = Text.stripEnd e.message <> "\n" <> note kw (concatMap snd counts)
          , range = e.range
          , origin = e.origin
          , code = e.code
          }
  _ -> e
  where
    -- The nearest keyword before the error, with only inputs between them.
    keywordBefore depth = \ case
      [] -> Nothing
      t : rest -> case t.payload of
        TSymbols TPClose -> keywordBefore (depth + 1) rest
        TSymbols TPOpen
          | depth > 0 -> keywordBefore (depth - 1) rest
          | otherwise -> Nothing
        _ | depth > 0 -> keywordBefore depth rest
        TIdentifiers (TIdentifier n) | isKnownMixfixKeyword (NormalName n) hints -> Just (NormalName n)
        TIdentifiers (TQuoted n) | isKnownMixfixKeyword (NormalName n) hints -> Just (NormalName n)
        TIdentifiers _ -> keywordBefore depth rest
        TLiterals _ -> keywordBefore depth rest
        _ -> Nothing
    note kw rules =
      let word = "`" <> rawNameToText kw <> "`"
      in Text.unlines
           ( ("The rules with " <> word <> " take different numbers of inputs after it:")
           : map (("  " <>) . showMixfixPattern) rules
           )
         <> "so a call reads only one input after " <> word <> ". Give these rules different words."

-- | The tokens a parser reads (not spaces, comments or annotations), split at
-- a parse error's position.
splitAtError :: PError -> [PosToken] -> ([PosToken], [PosToken])
splitAtError e = span before . filter significant
  where
    before t = (t.range.start.line, t.range.start.column) < (e.range.start.line, e.range.start.column)
    significant t = case t.payload of
      TSpaces _ -> False
      TAnnotations _ -> False
      _ -> True

-- | One input of a mixfix keyword that takes several: what 'atomicExpr''
-- reads, or a projection.
keywordInput :: Parser (Expr Name)
keywordInput =
      try projection
  <|> lit
  <|> nameAsApp App
  <|> parenExprOrProjection

-- | Parse a mixfix chain expression.
-- After parsing a base expression, if it's followed by a backticked keyword,
-- collect all (keyword, expression) pairs linearly.
--
-- Example: `a `op1` b `op2` c` becomes:
--   App op1 [a, Var op2, b, c]
--
-- This representation allows the type checker to:
-- 1. Look up `op1` in the mixfix registry
-- 2. Validate that `op2` matches the expected keyword pattern
-- 3. Extract the actual arguments [a, b, c]
--
-- The curried representation means partial application works naturally.
peekNextTokenLayout :: Parser ExprLineInfo
peekNextTokenLayout = do
  tok <- lookAhead (spaceOrAnnotations *> anySingle)
  pure $
    MkExprLineInfo
      { exprEndLine = tok.range.start.line
      , exprIndentColumn = Just tok.range.start.column
      }

-- | Chain-head positions ('indentedExpr', 'singleLineExpr')
-- admit an aligned chain keyword on the following line: their operand column
-- is guarded by @withIndent GT@, so a following sibling declaration can never
-- align with the operand and be captured. Operand position after a built-in
-- operator has no such column guard — an aligned next-line token there is
-- routinely the NEXT declaration's head, or an unmarked next line of a
-- directive — so 'mixfixChainOperand' forms chains from same-line keywords
-- only. (Found by adversarial review: cross-line capture turned
-- previously-valid programs into parse errors.)
mixfixChainExpr :: Parser (Expr Name)
mixfixChainExpr = mixfixChainExprNextLine True

mixfixChainOperand :: Parser (Expr Name)
mixfixChainOperand = mixfixChainExprNextLine False

mixfixChainExprNextLine :: Bool -> Parser (Expr Name)
mixfixChainExprNextLine nextLineOk = do
  hints <- asks (.mixfixHints)
  let allowNextLine = nextLineOk && hasMixfixHints hints
  firstLayoutHint <- peekNextTokenLayout
  (firstExpr, firstAhead) <- baseExprStep
  -- Compute end-line + indentation info for alignment-aware keywords.
  -- Try multiple fallbacks because rangeOf can return Nothing for some expression types:
  -- 1. rangeOf firstExpr - standard approach (fails for App with empty args)
  -- 2. (getAnno firstExpr).range - direct access to cached range
  -- 3. exprNameRange - extract range from name inside App/Var
  let exprRange = exprRangeWithName firstExpr
      firstExprInfo =
        exprLineInfoWithFallback firstLayoutHint exprRange Nothing
  -- Try to parse a mixfix chain starting with a backticked keyword
  -- The keyword must be on the same line or aligned with the first expression
  -- When 'baseExprStep' has already parsed a same-line keyword and its
  -- operand, the chain starts from them; see 'postfixOrInfix' for why the
  -- keyword is certain to be one 'mixfixChainCont' would have taken.
  -- A keyword's inputs may go on to a later line right of where the call
  -- starts ('keywordInputs').
  let callColumn = firstExprInfo.exprIndentColumn
  mChain <- standingAside $ case firstAhead of
    Just ahead -> Just <$> mixfixChainFrom callColumn allowNextLine hints ahead
    Nothing -> optional $ try (mixfixChainCont callColumn allowNextLine hints firstExprInfo)
  case mChain of
    Nothing -> pure firstExpr
    Just (firstKeyword, firstArgs, moreKwArgs) ->
      -- Build: App firstKeyword [firstExpr, firstArg, kw2, arg2, kw3, arg3, ...]
      -- For binary: a `plus` b -> App plus [a, b]
      -- For ternary+: a `f1` b `f2` c -> App f1 [a, b, Var f2, c]
      -- A keyword followed by several inputs has them all in its place:
      -- a `f1` b c `f2` d -> App f1 [a, b, c, Var f2, d]
      --
      -- IMPORTANT: genericToNodes for App expects exactly 2 holes:
      -- 1. One for the function name (whose Name carries no tokens here)
      -- 2. One for the args list (all args together)
      -- The exactprinter emits them in exactly that order, so keyword
      -- tokens stored in this outer anno would print *before* the args,
      -- rewriting the infix call `1 UNION 2` to prefix `UNION 1 2`
      -- (issue #918). Instead, every keyword's tokens live inside the args
      -- list, in source position: the first keyword as a leading hidden
      -- cluster on the argument that follows it (hidden clusters are
      -- exact-printed in place but ignored by 'rangeOf', keeping that
      -- argument's own range precise), and each later keyword in its
      -- marker node ('pairToArgs').
      let allArgs = firstExpr : withKeyword firstKeyword firstArgs ++ concatMap pairToArgs moreKwArgs
          combinedAnno = mkAnno [AnnoHole Nothing, mkHoleWithSrcRange allArgs]
      in pure $ App combinedAnno firstKeyword.payload allArgs
  where
    -- Parse: `keyword` expr (`keyword` expr)*
    -- Returns: (firstKeyword, firstArgs, [(kw2, args2), (kw3, args3), ...])
    -- The keyword MUST be on the given line (same line as previous expression)
    mixfixChainCont :: Maybe Int -> Bool -> MixfixHintRegistry -> ExprLineInfo -> Parser (Epa Name, [Expr Name], [(Epa Name, [Expr Name])])
    mixfixChainCont callColumn allowNextLine hints prevInfo = do
      firstKw <- mixfixKeywordAligned allowNextLine hints prevInfo
      (firstArgs, firstArgInfo, ahead) <- keywordStep callColumn firstKw
      rest <- gatherChain callColumn allowNextLine hints firstArgInfo ahead
      pure (firstKw, firstArgs, rest)

    -- 'mixfixChainCont' from a keyword and operand 'baseExprStep' has
    -- already parsed: the operand still takes its postfix step.
    mixfixChainFrom :: Maybe Int -> Bool -> MixfixHintRegistry -> InfixAhead -> Parser (Epa Name, [Expr Name], [(Epa Name, [Expr Name])])
    mixfixChainFrom callColumn allowNextLine hints (MkInfixAhead firstKw firstArgLayout inputs operand) = do
      (firstArgs, firstArgInfo, ahead) <- afterInputs callColumn firstArgLayout inputs operand
      rest <- gatherChain callColumn allowNextLine hints firstArgInfo ahead
      pure (firstKw, firstArgs, rest)

    -- The next (keyword, operands) pair: the one an operand's 'baseExprStep'
    -- already parsed, if any, else one found here.
    gatherChain :: Maybe Int -> Bool -> MixfixHintRegistry -> ExprLineInfo -> Maybe InfixAhead -> Parser [(Epa Name, [Expr Name])]
    gatherChain callColumn allowNextLine hints _ (Just (MkInfixAhead kw argLayout inputs operand)) = do
      (args, nextInfo, ahead) <- afterInputs callColumn argLayout inputs operand
      ((kw, args) :) <$> gatherChain callColumn allowNextLine hints nextInfo ahead
    gatherChain callColumn allowNextLine hints info Nothing = do
      mNext <- optional . try $ do
        kw <- mixfixKeywordAligned allowNextLine hints info
        (args, nextInfo, ahead) <- keywordStep callColumn kw
        pure ((kw, args), nextInfo, ahead)
      case mNext of
        Nothing -> pure []
        Just ((kw, args), nextInfo, ahead) ->
          ((kw, args) :) <$> gatherChain callColumn allowNextLine hints nextInfo ahead

    -- The inputs after a keyword ('keywordInputs'), the last taking its
    -- postfix step ('baseExprStep'), with where the last ends.
    keywordStep :: Maybe Int -> Epa Name -> Parser ([Expr Name], ExprLineInfo, Maybe InfixAhead)
    keywordStep callColumn kw = do
      argLayout <- peekNextTokenLayout
      (inputs, operand) <- keywordInputs callColumn kw
      afterInputs callColumn argLayout inputs operand

    afterInputs :: Maybe Int -> ExprLineInfo -> [Expr Name] -> Expr Name -> Parser ([Expr Name], ExprLineInfo, Maybe InfixAhead)
    afterInputs callColumn argLayout inputs operand = do
      (args, ahead) <- postfixInfixOrClosing callColumn operand
      pure (inputs <> args, advanceInfo argLayout (fromMaybe operand (listToMaybe (reverse args))), ahead)

    -- Parse a mixfix keyword only if it's aligned with the specified anchor.
    -- Accepts both backticked names (`plus`) and bare identifiers (plus)
    -- The typechecker will validate if the identifier is a registered mixfix
    mixfixKeywordAligned :: Bool -> MixfixHintRegistry -> ExprLineInfo -> Parser (Epa Name)
    mixfixKeywordAligned allowNextLine hints anchorInfo = do
      tok <- lookAhead (spaceOrAnnotations *> anySingle)
      -- The quoted-token allowance also rides the position's next-line policy:
      -- in operand position even a backticked keyword must be same-line.
      let allowWithToken = allowNextLine || (nextLineOk && isQuotedIdentifierToken tok)
      guard (keywordAlignedWith allowWithToken anchorInfo tok.range.start)
      kw <- (MkName emptyAnno . NormalName) <<$>>
        (spacedToken (#_TIdentifiers % #_TQuoted) "mixfix keyword"
         <|> spacedToken (#_TIdentifiers % #_TIdentifier) "infix identifier")
      when (hasMixfixHints hints) $
        guard (followsAnInput (rawName kw.payload) hints)
      pure kw

    -- Convert (keyword, exprs) pair to [Var keyword, expr, ...]
    -- These are the "additional" keywords beyond the first one.
    -- The marker node carries the keyword's own tokens, so it exact-prints
    -- in source position within the args list.
    pairToArgs :: (Epa Name, [Expr Name]) -> [Expr Name]
    pairToArgs (kw, es) =
      let kwVar = App (mkSimpleEpaAnno kw) kw.payload []  -- Var keyword
      in kwVar : es

    -- The first keyword's tokens go on the first of its inputs.
    withKeyword :: Epa Name -> [Expr Name] -> [Expr Name]
    withKeyword kw = \ case
      e : es -> prependHiddenEpa kw e : es
      [] -> []

    -- Attach a keyword's tokens to the front of an expression's anno as a
    -- hidden cluster (plus any structured hidden clusters it carries, e.g.
    -- comments): exact-printed in source position, but invisible to
    -- 'rangeOf', so the expression's own source range is unchanged.
    prependHiddenEpa :: Epa Name -> Expr Name -> Expr Name
    prependHiddenEpa kw =
      overAnno (over #payload (fmap mkCluster (epaToHiddenCluster kw : kw.hiddenClusters) <>))

    -- Extract range from name inside App/Var expressions
    -- Used as fallback when rangeOf on the App itself returns Nothing
    -- Uses .range directly to bypass visibility filtering in rangeOf
    advanceInfo :: ExprLineInfo -> Expr Name -> ExprLineInfo
    advanceInfo layout exprNode =
      exprLineInfoWithFallback layout (exprRangeWithName exprNode) Nothing

    exprRangeWithName :: Expr Name -> Maybe SrcRange
    exprRangeWithName e =
      rangeOf e <|> (getAnno e).range <|> exprNameRange e

    exprNameRange :: Expr Name -> Maybe SrcRange
    exprNameRange (App _ n _) = (getAnno n).range
    exprNameRange (AppNamed _ n _ _) = (getAnno n).range
    exprNameRange _ = Nothing

baseExpr' :: Parser (Expr Name)
baseExpr' =
      try projection
  <|> negation
  <|> fetchExpr
  <|> envExpr
  <|> postExpr
  <|> concatExpr
  <|> ifthenelse
  <|> multiWayIf
  <|> try event
  <|> regulative
  <|> breach
  <|> refuse
  <|> lam
  <|> consider
  <|> try (standingAside namedApp) -- This is not nice; and see 'standAside'.
  <|> app
  <|> lit
  <|> list
  <|> letInExpr
  <|> parenExprOrProjection  -- (e), and (e)'s f: see 'projection'

event :: Parser (Expr Name)
event = attachAnno $ Event emptyAnno <$> annoHole parseEvent

parseEvent :: Parser (Event Name)
parseEvent =
  attachAnno (MkEvent emptyAnno <$> parseParty <*> parseDoes <*> parseAt <*> pure False)
  <|> attachAnno do
    -- NOTE: allow to specify AT first, without breaking backwards
    -- compatibility
    timestamp <- parseAt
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

atomicExpr' :: Parser (Expr Name)
atomicExpr' =
      lit
  <|> nameAsApp App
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
      <*> annoHole (lsepBy (const (indentedExpr threshold)) (spacedSymbol_ TComma))

concatExpr :: Parser (Expr Name)
concatExpr = do
  threshold <- listItemThreshold TKConcat
  attachAnno $
    Concat emptyAnno
      <$  annoLexeme (spacedKeyword_ TKConcat)
      <*> annoHole (lsepBy (const (indentedExpr threshold)) (spacedSymbol_ TComma))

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

-- | Parser for function application.
--
-- Tries two alternatives for the argument list:
--
--   1. __OF syntax__ – @f OF x, y@ – arguments are explicitly
--      comma-separated via 'lsepBy1'.
--
--   2. __Juxtaposition__ – @f x y@ – arguments are parsed by
--      'parseAppArgs' using indentation only.
app :: Parser (Expr Name)
app = do
  current <- Lexer.indentLevel
  attachAnno do
    fname <- annoHole name
    args <-
      ( annoLexeme (spacedKeyword_ TKOf)
          *> annoHole (lsepBy1 (const (indentedExpr current)) (spacedSymbol_ TComma))
      )
        <|> annoHole (parseAppArgs current fname)
    pure (App emptyAnno fname args)

-- | Parse function arguments supplied by juxtaposition (without @OF@).
--
-- Each argument must be an atomic expression ('atomicExpr'') that is
-- indented to the right of @current@ (the column of the enclosing
-- expression).  Arguments are collected greedily: the parser keeps going
-- as long as it can find indented atomic expressions.
--
-- Commas are never consumed here.  If you need comma-separated arguments,
-- use the @OF@ syntax (@f OF x, y@) instead.
--
-- __Mixfix guard.__  On the first argument only, 'guardMixfixKeyword'
-- checks that we are not about to consume a token that should be
-- interpreted as a mixfix keyword on a continuation line.
parseAppArgs :: Pos -> Name -> Parser [Expr Name]
parseAppArgs current fname = go True
  where
    funcLine = nameEndLine fname

    go allowBreak = do
      mArg <- optional $ try $ parseOne allowBreak
      case mArg of
        Nothing -> pure []
        Just arg -> (arg :) <$> go False

    parseOne allowBreak = do
      when allowBreak $ guardMixfixKeyword funcLine
      indented atomicExpr' current

guardMixfixKeyword :: Maybe Int -> Parser ()
guardMixfixKeyword Nothing = pure ()
guardMixfixKeyword (Just line) = do
  hints <- asks (.mixfixHints)
  if hasMixfixHints hints
    then do
      shouldBlock <- mixfixKeywordAhead hints line
      when shouldBlock Applicative.empty
    else pure ()

mixfixKeywordAhead :: MixfixHintRegistry -> Int -> Parser Bool
mixfixKeywordAhead hints line = do
  nextTok <- lookAhead anySingle
  if nextTok.range.start.line /= line
    then pure False
    else do
      mName <- optional $ lookAhead (try name)
      case mName of
        -- A word that only begins rules is an argument like any name
        -- ('followsAnInput').
        Just kwName -> pure (followsAnInput (rawName kwName) hints)
        Nothing -> pure False

nameEndLine :: Name -> Maybe Int
nameEndLine n =
  fmap (.end.line) $
    rangeOf n <|> (getAnno n).range

namedApp :: Parser (Expr Name)
namedApp = do
  attachAnno $
    AppNamed emptyAnno
    <$> annoHole name
    <*> (   annoLexeme (spacedKeyword_ TKWith) *> annoHole (lsepBy1 namedExpr (spacedSymbol_ TComma))
        )
    <*> pure Nothing

namedExpr :: Pos -> Parser (NamedExpr Name)
namedExpr current =
  attachAnno $
    MkNamedExpr emptyAnno
      <$> annoHole   name
      <*  annoLexeme separator
      <*  optional article
      <*> annoHole   (indentedExpr current)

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

postExpr :: Parser (Expr Name)
postExpr = do
  current <- Lexer.indentLevel
  attachAnno $
    Post emptyAnno
      <$  annoLexeme (spacedKeyword_ TKPost)
      <*> annoHole (indentedExpr current)
      <*> annoHole (indentedExpr current)
      <*> annoHole (indentedExpr current)

negation :: Parser (Expr Name)
negation = do
  current <- Lexer.indentLevel
  attachAnno $
    Not emptyAnno
      <$  annoLexeme (spacedKeyword_ TKNot)
      <*  optional (annoLexeme (spacedKeyword_ TKOf))
      <*> annoHole (indentedExpr current)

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

-- | A regulative rule: @PARTY@, its modal, and its optional @WITHIN@, @HENCE@
-- and @LEST@.
--
-- __Which rule a @HENCE@ or @LEST@ belongs to__ (smucclaw/l4-ide#1068). A
-- rule has no closing token, so a rule nested in another's @HENCE@ or @LEST@
-- is still open when the next @HENCE@ or @LEST@ arrives. Columns decide:
--
--   * A rule's /clause column/ is the smallest column of its own keywords
--     (the modal, @WITHIN@, @HENCE@, @LEST@) on lines below its head, or the
--     head's column when there are none.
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
-- sat right of that rule's @PARTY@. Brackets reset the context ('paren'), so
-- a rule inside @( … )@ competes only with rules inside the same brackets.
-- Operators ('cont') still bind by the enclosing body's head column; only
-- @HENCE@ and @LEST@ use the clause column.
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
    -- a rule whose action or @WITHIN@ this rule is in, or past a try to the
    -- rule outside, which refuses it by name.
    --
    -- A LEST there is refused too, whether or not 'standAside' is set, as the
    -- reference page says (a later LEST on one line belongs to the rule on
    -- that line), where it used to go to an enclosing rule with exit 0 when
    -- that rule's LEST was free (#1074, F1). Under a try the refusal is
    -- backtracked and the parse fails at the operator, naming nothing; that
    -- is still loud, where standing aside would hand the LEST to a rule
    -- outside silently.
    ownershipGuard :: Maybe Pos -> Maybe (Expr Name) -> Bool -> Bool -> AnnoParser ()
    ownershipGuard cc henceP henceBracketed hasLest = noAnno do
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
        -- rule it is near and where to write it instead (#1074, F3). Not
        -- where a rule outside the definition is still open ('ruleOutside'),
        -- nor where 'standAside' is set: there something outside may still
        -- take it (a rule whose action or @WITHIN@ this rule is in), or a try
        -- would backtrack the refusal.
        when (line > headLine && not (ownsAt cc pos) && isNothing ctx.nestedIn && not ctx.ruleOutside && not ctx.standAside) $ do
          nextBracketed <- isJust <$> optional (try (lookAhead (hidden (spacedKeyword_ TKHence *> spacedSymbol_ TPOpen))))
          fancyFailure (Set.singleton (ErrorCustom (ParseFailure HenceOrLestBelongsToNoRule (outsideRefusal isHence nextBracketed col))))
      where
        own = ownCol cc
        -- It fires on a later line, at or left of the column where the
        -- definition (or the brackets) starts ('ownsAt'), where no rule can
        -- take the keyword. That column is 1 for a definition at the top
        -- and inside brackets, so there the column alone says why.
        outsideRefusal isHence nextBracketed col =
          "This " <> kwName <> " is at column " <> show (unPos col) <> placed
            <> ", so it does not belong to any rule. " <> remedy
          where
            kwName = if isHence then "HENCE" else "LEST"
            placed
              | thr == pos1 = ""
              | col == thr = ", where its definition starts"
              | otherwise = ", left of column " <> show (unPos thr) <> ", where its definition starts"
            ownColumn = show (unPos own)
            remedy
              | isHence, isJust henceP = capitalised theRule <> " already has a HENCE, and a rule has one."
              | not isHence, hasLest = capitalised theRule <> " already has a LEST, and a rule has one."
              -- Moved before the LEST, a rule after the HENCE could take the
              -- LEST, as for the refusal of a HENCE after the LEST above.
              | isHence, hasLest =
                  "To make it the HENCE of " <> theRule <> ", write it before that rule's LEST, at column "
                    <> ownColumn <> ", in line with its clauses."
                    <> (if nextBracketed then "" else
                          " If what follows HENCE is a rule, or ends with one, put it in brackets, \
                          \or that rule can take the LEST.")
              -- A rule still open at the end of the HENCE takes a LEST
              -- written at this rule's clauses when its own clauses are
              -- there too, or in a few layouts that hang ('openRuleTakes');
              -- brackets end it (consequences.md). Otherwise the column is
              -- enough.
              | not isHence, Just h <- henceP, openRuleTakes own own h =
                  "To make it the LEST of " <> theRule <> ", write it at column " <> ownColumn
                    <> ", in line with that rule's clauses, and put what follows that rule's HENCE in brackets, \
                       \so that the rule written there does not take it."
              | otherwise =
                  "To make it the " <> kwName <> " of " <> theRule <> ", write it at column " <> ownColumn
                    <> ", in line with that rule's clauses."
            capitalised = \ case
              c : cs -> toUpper c : cs
              [] -> []
        -- Which refusal 'refusal' gives, for its code.
        refusalKind isHence
          | isHence && isNothing henceP && hasLest = HenceAfterLest
          | isHence = SecondHence
          | otherwise = SecondLest
        theRule =
          "the rule that starts with PARTY at line "
            <> show (unPos headLine) <> ", column " <> show (unPos current)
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
    _ <- annoLexeme (spacedKeyword_ TKParty)
    subj <- annoHole (indentedExpr current)
    modalPos <- peek
    -- A rule inside these slots leaves a HENCE on its first line to this
    -- rule, whose HENCE slot is still free ('standAside').
    act <- annoHole (standingAside (must current))
    (dueP, cc1) <- tracked (foldCol Nothing modalPos) (optionalWithHole (localAnno setStandAside (deadline current)))
    (henceP, cc2, henceBracketed) <- clauseSlot InHence (hence current) cc1
    (lestP, cc3, _) <- clauseSlot InLest (lest current) cc2
    ownershipGuard cc3 henceP henceBracketed (isJust lestP)
    pure (MkDeonton emptyAnno subj act dueP henceP lestP)

-- | A plain parser that records no annotation, for use in an 'AnnoParser'.
noAnno :: Parser a -> AnnoParser a
noAnno p = wrapAnnoParser (WithAnno [] <$> p)

-- | 'local' through an 'AnnoParser'.
localAnno :: (Env -> Env) -> AnnoParser a -> AnnoParser a
localAnno f p = wrapAnnoParser (local f (unwrapAnnoParser p))

-- | Would a rule still open at the end of this rule body take a @HENCE@ or
-- @LEST@ written on a line of its own at column @col@, before the rule the
-- body belongs to, whose clause column is @thr@, could? Each rule open at the
-- end decides in turn, innermost first, as 'obligation' places the keyword:
-- by its own clause column ('clauseColumnOf') and that of the rule it is
-- nested in. A rule in brackets is closed ('closedByBracket'). Where it
-- cannot tell, it errs towards 'True', which only adds the advice to use
-- brackets ('obligation').
openRuleTakes :: Pos -> Pos -> Expr Name -> Bool
openRuleTakes thr col body
  | closedByBracket body = False
  | otherwise = case body of
      Regulative _ rule -> case clauseColumnOf rule of
        Nothing -> True
        Just own ->
          maybe False (openRuleTakes own col) (rule.lest <|> rule.hence)
            || col == own
            || (col /= thr && (col > thr || col > own))
      RAnd _ _ r -> openRuleTakes thr col r
      ROr _ _ r -> openRuleTakes thr col r
      IfThenElse _ _ _ e -> openRuleTakes thr col e
      MultiWayIf _ _ e -> openRuleTakes thr col e
      LetIn _ _ e -> openRuleTakes thr col e
      Consider _ _ bs -> case reverse bs of
        MkBranch _ _ e : _ -> openRuleTakes thr col e
        [] -> False
      -- A WHERE's definitions come after its expression, and a rule in one
      -- is placed by that definition's own column ('clauseBody'), so this
      -- says only whether a rule can be open there.
      Where _ e ds -> case reverse [b | LocalDecide _ (MkDecide _ _ _ b) <- ds] of
        b : _ -> mayEndInRule b
        [] -> openRuleTakes thr col e
      _ -> False
  where
    mayEndInRule e
      | closedByBracket e = False
      | otherwise = case e of
          Regulative {} -> True
          RAnd _ _ r -> mayEndInRule r
          ROr _ _ r -> mayEndInRule r
          IfThenElse _ _ _ r -> mayEndInRule r
          MultiWayIf _ _ r -> mayEndInRule r
          LetIn _ _ r -> mayEndInRule r
          Where {} -> True
          Consider _ _ bs -> case reverse bs of
            MkBranch _ _ r : _ -> mayEndInRule r
            [] -> False
          _ -> False

-- | A rule's clause column, read back from where its keywords are, as
-- 'obligation' works it out while it parses the rule: the smallest column of
-- its modal, @WITHIN@, @HENCE@ and @LEST@ on lines below its @PARTY@, or else
-- its @PARTY@'s column. 'Nothing' if its annotations do not say.
clauseColumnOf :: Deonton Name -> Maybe Pos
clauseColumnOf rule = do
  party <- listToMaybe (startsOf [TKParty] rule.anno)
  modal <- listToMaybe (startsOf [TKMust, TKMay, TKShant, TKDo] rule.action.anno)
  let
    clauses = modal : startsOf [TKWithin, TKHence, TKLest] rule.anno
    lower = [p.column | p <- clauses, p.line > party.line]
  pure (mkPos (if null lower then party.column else minimum lower))
  where
    startsOf kws anno =
      [ t.range.start
      | t <- visibleTokens anno
      , TKeywords kw <- [t.payload]
      , kw `elem` kws
      ]

-- | Does this expression end with a @)@? 'paren' puts its brackets into the
-- annotation of what it holds, so brackets around the whole expression, or
-- around its last part, end its own annotation.
closedByBracket :: Expr Name -> Bool
closedByBracket e = case lastVisible (getAnno e).payload of
  Just toks | t : _ <- reverse toks -> t.payload == TSymbols TPClose
  _ -> False
  where
    -- The tokens of the last element, if it is a cluster the user wrote;
    -- 'Nothing' if it is a hole. Comments are hidden clusters, after the
    -- token they follow.
    lastVisible elems = case reverse [el | el <- elems, not (isHidden el)] of
      AnnoCsn _ cluster : _ -> Just cluster.payload.tokens
      _ -> Nothing
    isHidden = \ case
      AnnoCsn _ cluster -> cluster.payload.visibility == Hidden
      AnnoHole _ -> False

-- | The tokens the user wrote in this annotation itself, not in its holes.
visibleTokens :: Anno -> [PosToken]
visibleTokens anno =
  concat [cluster.payload.tokens | AnnoCsn _ cluster <- anno.payload, cluster.payload.visibility == Visible]

must :: Pos -> Parser (RAction Name)
must current = attachAnno $
   MkAction emptyAnno
     <$> asum
      -- Parse MUST, then check for optional NOT to determine modal
      [ annoLexeme (spacedKeyword_ TKMust) *>
        (DMustNot <$ annoLexeme (spacedKeyword_ TKNot)
         <|> pure DMust)
      , DMay <$ annoLexeme (spacedKeyword_ TKMay)
      , DMustNot <$ annoLexeme (spacedKeyword_ TKShant)
      , DDo <$ annoLexeme (spacedKeyword_ TKDo)
      ]
     <*> annoHole (indentedPattern current)
     <*> optionalWithHole do
      annoLexeme (spacedKeyword_ TKProvided)
        *> annoHole (indentedExpr current)

deadline :: Pos -> AnnoParser (Expr Name)
deadline current =
  annoLexeme (spacedKeyword_ TKWithin) *> annoHole (indentedExpr current)

hence :: Pos -> AnnoParser (Expr Name)
hence current =
  annoLexeme (spacedKeyword_ TKHence) *> annoHole (indentedExpr current)

lest :: Pos -> AnnoParser (Expr Name)
lest current =
  annoLexeme (spacedKeyword_ TKLest) *> annoHole (indentedExpr current)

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
  <|> paren pattern'

atomicPattern :: Parser (Pattern Name)
atomicPattern =
  patLit
  <|> patExpr
  <|> nameAsPatApp
  <|> paren pattern'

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
-- 'parenExprOrProjection''s (MATRYOSHKA): 'baseExpr'' tries this first, and
-- when it was tried over a parenthesised group with no @'s@ after it, the
-- group was parsed here, thrown away, and parsed again by the plain
-- parenthesis alternative -- twice per level of nesting, so
-- @((1 PLUS 1) PLUS 1)@ nested 16 deep took 12 s.
projection :: Parser (Expr Name)
projection =
      -- TODO: should 'TGenitive' be part of 'Name' or 'Proj'?
      -- May affect the source span of the name.
      -- E.g. Goto definition of `name's` would be affected, as clicking on `'s` would not be part
      -- of the overall name source span. It is possible to implement this, but slightly annoying.
      foldl' projectField
  <$> projectionHead
  <*> some genitiveField

-- | The head of a 'projection': a literal or a name, then at most one postfix
-- operator. A projection must go on with @'s@, so a postfix keyword here
-- needs 'genitiveAhead' rather than an operand look-ahead.
projectionHead :: Parser (Expr Name)
projectionHead =
  postfixPWithLine (mixfixPostfixOpWith genitiveAhead) regularPostfixOperator (lit <|> nameAsApp App)

-- | A parenthesised expression, with the projections that follow it if any:
-- @(e)@, @(e)'s f@, @(e)'s f's g@. The group is parsed once, and then the
-- projections are tried after it, exactly as 'projection' would have tried
-- them on that head: one postfix operator, then at least one @'s@.
--
-- The first @'s@ is 'hidden' because 'projection''s attempt left no trace
-- when it failed -- the plain alternative after it succeeded on the same
-- group and discarded its error -- so a missing @'s@ must not start appearing
-- in the "expecting" list of a parse error just after a closing bracket.
parenExprOrProjection :: Parser (Expr Name)
parenExprOrProjection = do
  e <- parenExpr
  fromMaybe e <$> optional (try (projectionsAfter e))
  where
    projectionsAfter e = do
      a <- postfixAfter (mixfixPostfixOpWith genitiveAhead) regularPostfixOperator e
      f <- (,) <$> hidden (spacedToken_ (TIdentifiers TGenitive)) <*> name
      fs <- many genitiveField
      pure (foldl' projectField a (f : fs))

genitiveField :: Parser (Lexeme PosToken, Name)
genitiveField = (,) <$> spacedToken_ (TIdentifiers TGenitive) <*> name

projectField :: Expr Name -> (Lexeme PosToken, Name) -> Expr Name
projectField e (gen, n') =
  Proj (fixAnnoSrcRange $ mkHoleAnnoFor e <> mkSimpleEpaAnno (lexToEpa gen) <> mkHoleAnnoFor n')
    e
    n'

-- | The operand test of a postfix keyword in a projection's head: is it
-- followed by @'s@? This stands in for the look-ahead that parses a whole
-- operand ('mixfixPostfixOpWith'), and decides the projection identically:
-- when @'s@ follows, no operand can (no expression begins with @'s@), so
-- both accept the keyword; when it does not, the projection fails whichever
-- way the keyword is read, because @'s@ must come next either way.
genitiveAhead :: Int -> Parser ()
genitiveAhead _ = void (lookAhead (plainToken (TIdentifiers TGenitive)))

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
      , mixfixHints = emptyMixfixHintRegistry
      , clauseCtx = topClauseCtx pos1
      , memoiseGroups = True
      , readsEveryInput = False
      }
    st = PState
      { nlgs = []
      , comments = []
      , refs = []
      , descs = []
      , langs = []
      }
    stream = MkTokenStream (Text.unpack input) ts

-- ----------------------------------------------------------------------------
-- JL4 parsers
-- ----------------------------------------------------------------------------

execParser :: (Resolve.HasNlg a, Resolve.HasDesc a, Resolve.HasRef a) => Parser a -> NormalizedUri -> Text -> Either (NonEmpty PError) (a, [Resolve.Warning], PState)
execParser = execParserWithHints mempty

execParserWithHints :: (Resolve.HasNlg a, Resolve.HasDesc a, Resolve.HasRef a) => MixfixHintRegistry -> Parser a -> NormalizedUri -> Text -> Either (NonEmpty PError) (a, [Resolve.Warning], PState)
execParserWithHints hints p uri input =
  case execLexer uri input of
    Left errs -> Left errs
    Right ts -> execParserForTokensWithHints hints p uri input ts

execParserForTokens :: (Resolve.HasNlg a, Resolve.HasDesc a, Resolve.HasRef a) => Parser a -> NormalizedUri -> Text -> [PosToken] -> Either (NonEmpty PError) (a, [Resolve.Warning], PState)
execParserForTokens = execParserForTokensWithHints mempty

execParserForTokensWithHints :: (Resolve.HasNlg a, Resolve.HasDesc a, Resolve.HasRef a) => MixfixHintRegistry -> Parser a -> NormalizedUri -> Text -> [PosToken] -> Either (NonEmpty PError) (a, [Resolve.Warning], PState)
execParserForTokensWithHints = execParserForTokensWith True

-- | 'execParserForTokensWithHints', with 'memoGroupAt' on ('True') or off; see
-- 'memoiseGroups'.
execParserForTokensWith :: (Resolve.HasNlg a, Resolve.HasDesc a, Resolve.HasRef a) => Bool -> MixfixHintRegistry -> Parser a -> NormalizedUri -> Text -> [PosToken] -> Either (NonEmpty PError) (a, [Resolve.Warning], PState)
execParserForTokensWith memoise hints p file =
  execParserForTokensIn
    Env
      { moduleUri = file
      , mixfixHints = hints
      , clauseCtx = topClauseCtx pos1
      , memoiseGroups = memoise
      , readsEveryInput = False
      }
    p
    file

-- | 'execParserForTokensWith' in the given 'Env'.
execParserForTokensIn :: (Resolve.HasNlg a, Resolve.HasDesc a, Resolve.HasRef a) => Env -> Parser a -> NormalizedUri -> Text -> [PosToken] -> Either (NonEmpty PError) (a, [Resolve.Warning], PState)
execParserForTokensIn env p file input ts =
  case runJl4Parser env st p (showNormalizedUri file) stream  of
    Left err -> Left (explainInputCounts env.mixfixHints ts <$> bundleToPErrors "parser" (Just . tokenKindSlug . computedPayload) err)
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
        (withDesc, _descS) = Resolve.addDescCommentsToAst pstate.descs withNlg
        (annotatedA, refS) = Resolve.addRefCommentsToAst (Resolve.trailingRefsOf ts) pstate.refs withDesc
        refWarnings = fmap Resolve.renderRefWarning refS.refWarnings
      in
        Right (annotatedA, overriddenLangWarnings ts ++ spacedSlotWarnings ts ++ nlgS.warnings ++ refWarnings, pstate)
  where
    st = PState
      { nlgs = []
      , comments = []
      , refs = []
      , descs = []
      , langs = []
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

execProgramParserWithHints :: MixfixHintRegistry -> NormalizedUri -> Text -> Either (NonEmpty PError) (Module Name, [Resolve.Warning])
execProgramParserWithHints hints uri input =
  forgetPState $ execParserWithHints hints (module' uri) uri input
  where
    forgetPState = fmap (\(p, warns, _) -> (p, warns))

execProgramParserForTokensWithHints :: MixfixHintRegistry -> NormalizedUri -> Text -> [PosToken] -> Either (NonEmpty PError) (Module Name, [Resolve.Warning])
execProgramParserForTokensWithHints hints uri input ts =
  forgetPState $ execParserForTokensWithHints hints (module' uri) uri input ts
  where
    forgetPState = fmap (\(p, warns, _) -> (p, warns))

-- | Two-pass parser helper: first parse without hints to collect mixfix keywords,
-- then re-run the parser with the discovered hints so later phases can rely on them.
execProgramParserWithHintPass ::
  NormalizedUri ->
  Text ->
  Either (NonEmpty PError) (Module Name, MixfixHintRegistry, [Resolve.Warning])
execProgramParserWithHintPass = programParserWithHintPass True

-- | 'execProgramParserWithHintPass' with 'memoGroupAt' switched off, so that
-- every bracketed group is parsed afresh wherever it is reached. That takes
-- time exponential in how deeply groups nest, and the answer must be
-- identical: it exists for the tests that check so (see 'memoGroup').
execProgramParserWithHintPassUnmemoised ::
  NormalizedUri ->
  Text ->
  Either (NonEmpty PError) (Module Name, MixfixHintRegistry, [Resolve.Warning])
execProgramParserWithHintPassUnmemoised = programParserWithHintPass False

programParserWithHintPass ::
  Bool ->
  NormalizedUri ->
  Text ->
  Either (NonEmpty PError) (Module Name, MixfixHintRegistry, [Resolve.Warning])
programParserWithHintPass memoise uri input = do
  ts <- execLexer uri input
  firstModule <- mixfixHintParse memoise uri input ts
  let hints = buildMixfixHintRegistry firstModule
  (finalModule, finalWarnings) <- programParser hints ts
  pure (finalModule, hints, finalWarnings)
  where
    programParser hints ts =
      (\ (m, warns, _) -> (m, warns)) <$> execParserForTokensWith memoise hints (module' uri) uri input ts

-- | The parse that a module's mixfix rules are found in
-- ('buildMixfixHintRegistry'), before the parser knows them.
--
-- Not knowing the rules, the parser cannot tell how many inputs a keyword
-- takes, and reads one; a call that gives a keyword more fails to parse,
-- unless it starts with a name, which then takes all that follows as its
-- arguments: @x `lies within` 1 3@ parses here, @5 `lies within` 1 3@ does
-- not. A module whose parse fails would then have no rules for the parser to
-- know, and would fail again for want of them. So when the parse fails at an
-- input that follows another ('mayBeInputsInARow'), the module is parsed once
-- more, with every keyword taking all the inputs that follow it
-- ('readsEveryInput'). That reads some calls as no rule would, but only the
-- rules are taken from it, and it reads the rules as the first parse does.
-- When both fail, the errors are the first parse's.
execProgramParserForMixfixHints :: NormalizedUri -> Text -> [PosToken] -> Either (NonEmpty PError) (Module Name)
execProgramParserForMixfixHints = mixfixHintParse True

mixfixHintParse :: Bool -> NormalizedUri -> Text -> [PosToken] -> Either (NonEmpty PError) (Module Name)
mixfixHintParse memoise uri input ts =
  case parseReading False of
    Left errs@(e :| _) | mayBeInputsInARow ts e ->
      either (const (Left errs)) Right (parseReading True)
    parsed -> parsed
  where
    parseReading everyInput =
      (\ (m, _, _) -> m) <$> execParserForTokensIn
        Env
          { moduleUri = uri
          , mixfixHints = emptyMixfixHintRegistry
          , clauseCtx = topClauseCtx pos1
          , memoiseGroups = memoise
          , readsEveryInput = everyInput
          }
        (module' uri) uri input ts

-- ----------------------------------------------------------------------------
-- Debug helpers
-- ----------------------------------------------------------------------------

-- | Parse a source file and pretty-print the resulting syntax tree.
parseFile :: (Show a, Resolve.HasNlg a, Resolve.HasDesc a, Resolve.HasRef a) => Parser a -> NormalizedUri -> Text -> IO ()
parseFile p uri input =
  case execParser p uri input of
    Left errs -> Text.putStr $ Text.unlines $ fmap (.message) (toList errs)
    Right (x, _, _pState) -> pPrint x

-- ----------------------------------------------------------------------------
-- jl4 specific annotation helpers
-- ----------------------------------------------------------------------------

type AnnoParser = AnnoParser_ Parser PosToken

type Epa = Epa_ PosToken

type Lexeme = Lexeme_ PosToken
