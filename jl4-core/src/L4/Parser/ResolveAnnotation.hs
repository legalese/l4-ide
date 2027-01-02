{-# LANGUAGE ApplicativeDo #-}

module L4.Parser.ResolveAnnotation (
  -- * main function
  HasNlg(..),
  addNlgCommentsToAst,
  HasDesc(..),
  addDescCommentsToAst,
  MarkPlace (..),
  pickDesc,
  HasFixity(..),
  addFixityCommentsToAst,
  renderFixityWarning,
  FixityS(..),
  FixityWarning(..),
  FixityWithSpan,
  HasNonassertable(..),
  addNonassertableCommentsToAst,
  renderNonassertableWarning,
  NonassertableS(..),
  NonassertableWarning(..),
  NonassertableWithSpan,
  HasEndsBecause(..),
  addEndsBecauseCommentsToAst,
  renderEndsBecauseWarning,
  EndsBecauseS(..),
  EndsBecauseWarning(..),
  EndsBecauseWithSpan,
  HasRef(..),
  addRefCommentsToAst,
  TrailingRefs,
  trailingRefsOf,
  refWarningMessage,
  refUnattachedMessage,
  refTrailingMessage,
  refNoLocationMessage,
  -- * Annotate Syntax Nodes with definite 'SrcSpan's.
  WithSpan (..),
  NlgWithSpan,
  DescWithSpan,
  RefWithSpan,
  -- * Warnings and state
  NlgS(..),
  Warning (..),
  NotReachChange (..),
  ArithLayoutChange (..),
  DescS(..),
  DescWarning(..),
  UnusedDescPlace(..),
  DefinitionKind(..),
  DescSpot(..),
  RefS(..),
  RefWarning(..),
  renderRefWarning,
  -- * NlgA / NlgM monad
  NlgA(..),
  NlgM(..),
  liftNlgA,
  extendNlgA,
  registerSrcSpanNlgA,
  hoistNlgA,
  registerNlgA,
  -- * Internals, helpful for testing
  LocRange(..),
  prettyLocRange,
  UpperBound(..),
  locRangeTo,
  LowerBound(..),
  locRangeFrom,
  splitNlgsInRange,
)
where

import Base

import Data.Char (isAsciiLower, isAsciiUpper, isDigit, isSpace)
import qualified Data.List as List
import qualified Data.Map.Strict as Map
import qualified Data.Set as Set
import qualified Data.Text as Text
import qualified Generics.SOP as SOP
import L4.Annotation
import L4.Lexer (AnnoType (..), LangTag (..), PosToken (..), langPrimary, TAnnotations (..), TKeywords (..), TokenType (..), computedPayload, displayTokenType)
import L4.Names (HasName (..))
import L4.Parser.ArithGrouping (ArithTree)
import L4.Syntax
import L4.Parser.SrcSpan

-- | Warnings for attaching Nlg comments to the ast.
--
-- Although named for the nlg pass, this is the shared diagnostic-warning type
-- surfaced by the parser. The @Ref*@ constructors carry ref-attachment
-- warnings ('RefWarning') so they can travel through the same @[Warning]@
-- channel and be rendered alongside nlg warnings (see 'renderRefWarning').
data Warning
  = NotAttached NlgWithSpan
  | UnknownLocation Nlg
  | EmptyNlg Name NlgWithSpan
    -- ^ An @\@nlg@ with no prose in it. Dropped rather than attached: a
    -- rendering REPLACES the thing it annotates, so an empty one erases the
    -- name from the output instead of leaving it alone.
  | Ambiguous Name (Maybe LangTag) [NlgWithSpan]
    -- ^ Two or more annotations on one name IN THE SAME LANGUAGE (the tag, or
    -- 'Nothing' for untagged). Must be at least two. Annotations in other
    -- languages on the same name are unaffected and still attach.
  | LangOverridden (WithSpan LangTag) (WithSpan LangTag)
    -- ^ A @\@lang@ line that names a different language from the LAST @\@lang@
    -- line in the module, which is the one in force. The first is the
    -- overridden line and the second is the line that wins. One per
    -- overridden line; a line that repeats the winning tag contradicts
    -- nothing and is not reported.
  | LoneLangTag Name (Maybe Name) NlgWithSpan (Maybe LangTag)
    -- ^ A wording tagged with a language that nothing in the module backs
    -- ('isBackedLangTag'): it is the name's only wording, and the tag is not
    -- one a @\@lang@ line declares, not English or Hebrew, not one of those
    -- with a region or script added, and not carried by any name that also
    -- has a wording in another language. A tag exists to tell renderings of
    -- one name apart, so this is the shape of a sentence whose first word was
    -- joined to the colon (@\@nlg:the employee pays@, @\@nlg:en-route for
    -- …@). The wording is attached all the same.
    --
    -- The second field is the rule whose sentence the wording is, when it is
    -- written after an input in the rule's head ('addNlgRuleHead'). The last
    -- is the module's language, when it differs from this tag only in case:
    -- tags are compared exactly, so @FR@ is not @fr@.
  | SpacedSlot (WithSpan Text) Text
    -- ^ A percent pair with spaces inside it around one name, such as
    -- @% amount %@, in an annotation. It prints as plain text, because a slot
    -- is @%amount%@ with no spaces. The first is the pair as written, with the
    -- range of the whole annotation; the second is the name between the signs.
  | RefUnattached RefWithSpan
    -- ^ A @ref has no AST node after it to attach to: it comes after the last
    -- one, at the end of the file.
  | RefTrailing RefWithSpan (Maybe Text)
    -- ^ A @ref follows code on its line, with nothing after it there. A @ref
    -- refers to what FOLLOWS it, so it cannot cite the code it trails, and it
    -- is attached to nothing rather than to the next construct (ruled
    -- 2026-10-12, bench "Main Wave Rulings" card R1). The text is that code,
    -- when there is some on the line to quote.
  | RefNoLocation Ref
    -- ^ A @ref had no source location. That's a bug.
  | FixityAnnotationMisplaced FixityWithSpan
    -- ^ A fixity annotation (@infixl\/@infixr\/@infix) was not on the line
    -- directly above a binary operator definition; it is ignored.
  | FixityAnnotationNoLocation Fixity
    -- ^ A fixity annotation had no source location. That's a bug.
  | NonassertableAnnotationMisplaced NonassertableWithSpan
    -- ^ An @\@nonassertable@ sits inside a definition's body (after its name
    -- line, a WHERE local included), or after the last construct, so no
    -- definition claims it.
  | NonassertableAnnotationSameLine NonassertableWithSpan
    -- ^ An @\@nonassertable@ is on the same line as the construct before it
    -- (at the end of a definition's line), so nothing carries it.
  | NonassertableAnnotationSuperseded NonassertableWithSpan
    -- ^ Two or more marks sit above one construct; this is one of the
    -- earlier ones, and the closest attaches.
  | NonassertableAnnotationNoLocation Nonassertable
    -- ^ An @\@nonassertable@ had no source location. That's a bug.
  | EndsBecauseAnnotationMisplaced EndsBecauseWithSpan
    -- ^ An @\@ends-because@ sits inside a definition's body but not above one
    -- of its WHERE\/LET locals, or after the last construct, so no definition
    -- claims it.
  | EndsBecauseAnnotationSameLine EndsBecauseWithSpan
    -- ^ An @\@ends-because@ is on the same line as the construct before it
    -- (at the end of a definition's line), so nothing carries it.
  | EndsBecauseAnnotationSuperseded EndsBecauseWithSpan
    -- ^ Two or more marks sit above one construct; this is one of the
    -- earlier ones, and the closest attaches.
  | EndsBecauseAnnotationNoLocation EndsBecause
    -- ^ An @\@ends-because@ had no source location. That's a bug.
  | NotReachChanged (WithSpan NotReachChange)
    -- ^ A written @NOT@ followed, on a later and deeper line, by a connective
    -- that the layout rule used to put inside it (SET-OPERATORS-SPEC §18.4,
    -- R-NOT-2, Q3). The span runs from the @NOT@ keyword to the connective's
    -- keyword. A transition warning, for one release.
  | ArithLayoutChanged (WithSpan ArithLayoutChange)
    -- ^ Arithmetic over more than one line that the layout groups otherwise
    -- than precedence would, as on one line, so that its value can differ
    -- (legalese/l4-ide#1234). The span runs from the first operand of the run
    -- to its last.
  | DescNotUsed DescWithSpan UnusedDescPlace
    -- ^ An @\@desc@, @\@export@ or @\@nonexhaustive@ written inside a
    -- definition, or at the end of its last line, that no part of the
    -- definition takes (legalese/l4-ide#1747).
  deriving stock (Show, Eq, Generic)
  deriving anyclass (SOP.Generic)

-- | What the warning for arithmetic over several lines says (see
-- 'ArithLayoutChanged'): the two groupings of one run of arithmetic.
data ArithLayoutChange = MkArithLayoutChange
  { byLayout :: ArithTree
    -- ^ How the layout groups it, and so how it is read.
  , onOneLine :: ArithTree
    -- ^ How precedence groups the same operators, as on one line.
  }
  deriving stock (Show, Eq, Generic)

-- | What a transition warning for a tight @NOT@ says (see 'NotReachChanged').
data NotReachChange = MkNotReachChange
  { operand :: Expr Name
    -- ^ What the @NOT@ negates now: its operand up to, and not including, the
    -- connective.
  , connective :: Text
    -- ^ The connective that follows, as written: @AND@, @OR@, @IMPLIES@,
    -- @UNLESS@, @RAND@, @ROR@, or a symbol such as the ellipsis.
  , connectiveLine :: Int
    -- ^ The line the connective is on.
  , valueMayChange :: Bool
    -- ^ 'True' when something that is not a run of quoted strings under one
    -- @AND@ or one @OR@ moves out of the @NOT@, so the rule's value may
    -- change. 'False' when only such strings do: an inert string is the
    -- identity of its connective, so the value cannot change, but the tree
    -- does, and with it traces, ladder labels and @l4 render@ text. Read off
    -- the tokens, so a doubtful case is 'True'.
  }
  deriving stock (Show, Eq, Generic)

type NlgWithSpan = WithSpan Nlg

-- ----------------------------------------------------------------------------
-- Desc attachment scaffolding
-- ----------------------------------------------------------------------------

type DescWithSpan = WithSpan Desc

data DescWarning
  = DescMissingLocation Desc
  | DescDuplicatePreferInline DescWithSpan DescWithSpan
  | DescUnused DescWithSpan UnusedDescPlace
    -- ^ The only one of the three that is reported, as 'DescNotUsed'.
  deriving stock (Show, Eq, Generic)
  deriving anyclass (SOP.Generic)

-- | Where a mark that nothing takes stands ('dropUnclaimed').
data UnusedDescPlace
  = InDefinition DefinitionKind Name DescSpot Text
    -- ^ In this definition, which takes its own from above the word given last
    -- (its @GIVEN@, say).
  | InDirective
  | InSectionGiven
  | BelowTheLast
    -- ^ With nothing of the file below it.
  | AtItem Text Name
    -- ^ At an input or a field, called so, and for a rule.
  | InsideItem Text Name
  | RightOfItem Text Name
    -- ^ On the lines directly above an input or a field, but indented more.
  | AboveSectionGiven
  | NotDirectlyAbove Name
    -- ^ Before a definition at the top level, with something else between them.
  | Above Text
    -- ^ Above something that takes none: a heading, a directive, an @IMPORT@.
  | OnLineOf Text
  deriving stock (Show, Eq, Generic)

data DefinitionKind = TopRule | LocalRule | TypeDeclaration | Assumption
  deriving stock (Show, Eq, Generic)

data DescSpot
  = Between Text Text
    -- ^ Between two words of the definition's signature (@GIVEN@ and @GIVETH@).
  | Within
  | AtTheEnd
    -- ^ After the definition, on its last line.
  | TooFarRight
    -- ^ On the lines directly above the definition, but indented more ('isAbove').
  | FarAbove
    -- ^ The same, but with something between the two, such as a heading.
  deriving stock (Show, Eq, Generic)

data DescS = DescS
  { descs :: ![DescWithSpan]
  , descWarnings :: ![DescWarning]
  , places :: !(Map.Map SrcPos MarkPlace)
    -- ^ Where each annotation stands, by its first position.
  , rightOfItem :: !(Map.Map SrcPos (Text, Name))
    -- ^ The input or field that an annotation is directly above, but indented
    -- more than ('RightOfItem'), for the warning if nothing takes it.
  }
  deriving stock (Generic, Eq, Show)
  deriving anyclass (SOP.Generic)

-- | Where an annotation stands among the code.
data MarkPlace = MkMarkPlace
  { ownLine :: !Bool
    -- ^ No code stands before it on its line, but for a comma.
  , opened :: !Bool
    -- ^ The word before it is a @GIVEN@, a @WHERE@ or a @LET@: a list begins,
    -- and the word takes no annotation itself.
  , next :: !(Maybe SrcPos)
    -- ^ Where the next token of code starts.
  , wordBefore, wordAfter :: !(Maybe SrcPos)
    -- ^ Where the last token before it starts, and the first one after it, but
    -- for commas: the one after an input is no part of what comes next, and may
    -- stand on either line.
  }
  deriving stock (Generic, Eq, Show)

addDescCommentsToAst :: HasDesc a => Map.Map SrcPos MarkPlace -> [Desc] -> a -> (a, DescS)
addDescCommentsToAst places descs ast =
  let
    (withSpan, missing) = preprocessDescs descs
    initialS =
      DescS
        { descs = List.sortOn (.range.start) withSpan
        , descWarnings = fmap DescMissingLocation missing
        , places
        , rightOfItem = Map.empty
        }
  in
    runState (addDesc ast) initialS

preprocessDescs :: [Desc] -> ([DescWithSpan], [Desc])
preprocessDescs = foldl' go ([], [])
 where
  go (located, missing) desc =
    case rangeOf desc of
      Nothing -> (located, desc : missing)
      Just r -> (WithSpan (fromSrcRange r) desc : located, missing)

-- | Attach any payload with a 'SrcSpan'.
data WithSpan a = WithSpan
  { range :: SrcSpan
  , payload :: a
  }
  deriving stock (Show, Eq, Ord, Functor, Generic)

-- | Add the given 'Nlg' comments to the 'Program Name' based on
-- the 'SrcRange'. Modifies the 'Program Name'.
--
-- Note, the 'Program Name's exactprint annotations are not modified,
-- we merely add structured data to the ast node's respective 'Anno'.
--
-- The declared languages are the module's @\@lang@ lines, newest first, so the
-- head is the module's language.
addNlgCommentsToAst :: HasNlg a => LangTag -> [LangTag] -> [Nlg] -> a -> (a, NlgS)
addNlgCommentsToAst moduleLang declared nlgs p = do
  let
    (nlgWithSpan, unfindable) = preprocessNlgs nlgs

    initialNlgS = NlgS
      { moduleLang = moduleLang
      , declaredLangs = declared
      , multilingualTags = Set.empty
      , loneCandidates = []
      , sentenceOf = Nothing
      , nlgs = nlgWithSpan
      , warnings = fmap UnknownLocation unfindable
      }

  runNlg initialNlgS $ do
    a <- addNlg p
    leftoversToWarnings
    loneTagsToWarnings
    pure a
 where
  locRange = MkLocRange StartOfFile EndOfFile

  runNlg initState act =
    runState
      (act.computation.runNlgM locRange)
      initState

leftoversToWarnings :: NlgA ()
leftoversToWarnings = do
  liftNlgA $ do
    ns <- use #nlgs
    traverse_ addWarning $ fmap NotAttached ns

-- | Report the lone wordings whose tag nothing in the module backs. Only now,
-- with every name visited, is it known which tags some name carries beside a
-- wording in another language.
loneTagsToWarnings :: NlgA ()
loneTagsToWarnings = liftNlgA $ do
  declared <- use #declaredLangs
  multi <- use #multilingualTags
  candidates <- use #loneCandidates
  for_ (reverse candidates) $ \ (name, rule, one) ->
    for_ (nlgLangTag one.payload) $ \ tag ->
      unless (isBackedLangTag declared multi tag) $
        addWarning $ LoneLangTag name rule one (caseTwinOf declared tag)

-- | Does something in the module back this tag as a language, rather than it
-- being the first word of a sentence joined to the colon?
--
-- * a @\@lang@ line declares it;
--
-- * some name carries it beside a wording in another language, which is what
--   a tag is for; or
--
-- * it is a language the module declares, or English (the default) or Hebrew
--   (which has a phrasebook, 'L4.Nlg.Phrasebook.phrasebookFor'), with nothing
--   after it but a script or a region: @en-GB@, @he-IL@, @pt-BR@ in a module
--   that declares @pt@, @zh-Hant@. English and Hebrew are matched in any case.
--   A word after the hyphen that is neither a script nor a region is not a
--   language, so @en-route@ is reported.
isBackedLangTag :: [LangTag] -> Set.Set LangTag -> LangTag -> Bool
isBackedLangTag declared multi tag@(MkLangTag t) =
  tag `elem` declared
    || tag `Set.member` multi
    || (all isScriptOrRegion subtags && knownLanguage)
 where
  (primary, afterPrimary) = Text.breakOn "-" t
  subtags = if Text.null afterPrimary then [] else Text.splitOn "-" (Text.drop 1 afterPrimary)
  knownLanguage =
    Text.toLower primary `elem` ["en", "he"]
      || primary `elem` map langPrimary declared
  isScriptOrRegion st =
       (Text.length st == 4 && Text.all isAsciiLetter st)
    || (Text.length st == 2 && Text.all isAsciiLetter st)
    || (Text.length st == 3 && Text.all isDigit st)
  isAsciiLetter c = isAsciiLower c || isAsciiUpper c

-- | The module's language, when a tag differs from it only in case. Only the
-- module's language, the newest declaration, is offered: an earlier @\@lang@
-- line that the last one overrides is not the language the author is writing
-- in.
caseTwinOf :: [LangTag] -> LangTag -> Maybe LangTag
caseTwinOf declared (MkLangTag t) =
  List.find (\ (MkLangTag d) -> Text.toLower d == Text.toLower t) (take 1 declared)

addWarning :: Warning -> NlgM ()
addWarning warn = do
  modifying' #warnings (warn:)

-- | Attach for each 'Nlg' its 'SrcSpan' for convenient access.
-- If a 'Nlg' doesn't have a 'SrcRange', then that's a bug.
-- We need to report such 'Nlg's as 'Warning's.
preprocessNlgs :: [Nlg] -> ([NlgWithSpan], [Nlg])
preprocessNlgs nlgs =
  -- TODO: this is a known space leak, a lazy accumulator with `foldl'`.
  foldl' go ([], []) nlgs
 where
  go (nlg, unprocessable) n = case rangeOf n of
    Nothing -> (nlg, n : unprocessable)
    Just r -> (WithSpan (fromSrcRange r) n : nlg, unprocessable)

-- ----------------------------------------------------------------------------
-- HasNlg Class and Instances
-- ----------------------------------------------------------------------------

-- | Add 'Nlg' annotations that are in "scope" for the abstract syntax node 'a'.
-- Any type that implements this type class declares that it can either
-- have 'Nlg' annotations, or that one of its children can be annotated with
-- an 'Nlg' comment.
class HasNlg a where
  -- | Add 'Nlg' annotations that are applicable to the current AST node 'a'
  -- based on the 'SrcSpan' of 'a' and its neighbours.
  addNlg :: a -> NlgA a

  -- | The ordinary claim, narrowed to the annotations that satisfy a
  -- predicate; the rest stay for a later node. This is how a name claims a
  -- region that is not one contiguous range — see 'addNlgTypedName' and
  -- 'addNlgInput'.
  --
  -- Defaults to the ordinary claim, so only the 'Name' instance has to care.
  addNlgWhere :: (NlgWithSpan -> Bool) -> a -> NlgA a
  addNlgWhere _ = addNlg

  -- | The name this node is, for a warning to name. Only 'Name' is one.
  nlgNameOf :: a -> Maybe Name
  nlgNameOf _ = Nothing

instance (HasSrcRange n, HasNlg n) => HasNlg (Module n) where
  addNlg a = extendNlgA a $ case a of
    MkModule uri ann sect -> MkModule uri ann <$> addNlg sect

instance (HasSrcRange n, HasNlg n) => HasNlg (Section n) where
  addNlg a = extendNlgA a $ case a of
    MkSection ann lbl maka mgiven topDecls -> do
      -- An annotation on its own line describes what follows, so with a
      -- declaration below it, the line under a heading is that declaration's.
      -- A section with nothing in it has only its heading to describe.
      lbl' <- case (topDecls, lbl) of
        (_ : _, Just l) -> Just <$> confineToEndOfLine l (addNlg l)
        _               -> traverse addNlg lbl
      maka' <- traverse addNlg maka
      -- The section's own GIVEN is traversed BEFORE the declarations: these
      -- passes consume a range-sorted annotation list in source order, and the
      -- section binder is written above the first declaration.
      --
      -- A rule under a section GIVEN has no GIVEN of its own, so an @\@nlg@ on
      -- its own line above it is its sentence, as for any rule with no GIVEN;
      -- one indented under the section GIVEN is a binder's (assumed, not
      -- ruled, 2026-11-01, porting legalese/l4-ide#802; witnessed by
      -- @jl4/tests-cli/fixtures/nlg-own-line-section-given.l4@).
      mgiven' <- traverse addNlg mgiven
      topDecls' <- traverse addNlg topDecls
      pure (MkSection ann lbl' maka' mgiven' topDecls')

instance (HasSrcRange n, HasNlg n) => HasNlg (TopDecl n) where
  addNlg a = extendNlgA a $ case a of
    Declare ann declare -> do
      declare' <- addNlg declare
      pure $ Declare ann declare'
    Decide ann decide -> do
      decide' <- addNlg decide
      pure $ Decide ann decide'
    Assume ann assume -> do
      assume' <- addNlg assume
      pure $ Assume ann assume'
    Directive ann directive -> do
      directive' <- addNlg directive
      pure $ Directive ann directive'
    Import ann import_ -> do
      import_' <- addNlg import_
      pure $ Import ann import_'
    Section ann s -> do
      section <- addNlg s
      pure $ Section ann section
    Timezone ann e -> do
      pure $ Timezone ann e

instance (HasSrcRange n, HasNlg n) => HasNlg (Declare n) where
  addNlg a = extendNlgA a $ case a of
    MkDeclare ann tySig appFormAka tyDecl -> do
      tySig' <- signatureBeforeKeyword ann (addNlg tySig)
      appFormAka' <- addNlg appFormAka
      tyDecl' <- hoistNlgA (leavingTheNextRuleItsNlg a tyDecl)
        (addNlgTypeDecl (maybe (const True) indentedPast (fromSrcRange <$> rangeOf a)) tyDecl)
      pure $ MkDeclare ann tySig' appFormAka' tyDecl'

instance (HasSrcRange n, HasNlg n) => HasNlg (Decide n) where
  addNlg a = extendNlgA a $ case a of
    MkDecide ann tySig appFormAka expr -> do
      tySig' <- signatureBeforeKeyword ann (addNlg tySig)
      appFormAka' <- case view annPmMatrix ann of
        -- A group's head form claims its head and its AKA only
        -- ('addNlgGroupHead'); a plain definition's head keeps track of whose
        -- sentence a wording on an input is ('addNlgRuleHead').
        Just _ -> addNlgGroupHead appFormAka
        Nothing -> addNlgRuleHead appFormAka
      -- Inside the body's region, which runs from the first clause's body to
      -- the last's, so that an annotation between two clauses is in reach.
      -- The ones between two clauses are claimed first, before a name of the
      -- clause below (a pattern, say) can take the one written above it.
      (expr', ann') <- hoistNlgA (\ m -> do
        ann'' <- claimLaterClauseNlgs ann
        e <- leavingTheNextRuleItsNlg a expr m
        pure (e, ann'')) (addNlg expr)
      pure $ MkDecide ann' tySig' appFormAka' expr'

-- | Keep a rule's body from taking what is written below it at the rule's own
-- column. The last name in a body has no node after it to bound its region, so
-- it reached as far as the next rule's head, and an @\@nlg@ on its own line above
-- that head, the placement the reference recommends, landed on a name in the rule
-- before it. That rule then read the sentence and the next rule had none.
--
-- An annotation indented under the body is still the body's.
leavingTheNextRuleItsNlg :: (HasSrcRange rule, HasSrcRange body) => rule -> body -> NlgM a -> NlgM a
leavingTheNextRuleItsNlg rule body m =
  case (fromSrcRange <$> rangeOf rule, fromSrcRange <$> rangeOf body) of
    (Just ruleSpan, Just bodySpan) -> do
      pending <- use #nlgs
      let nextRules =
            [ w.range.start
            | w <- pending
            , w.range.start.line > bodySpan.end.line
            , w.range.start.column <= ruleSpan.start.column
            ]
      case nextRules of
        [] -> m
        _  -> inLocRange (locRangeTo (Just (minimum nextRules))) m
    _ -> m

-- | The head form of a group of clauses: its head and its @AKA@. Its inputs
-- are the @GIVEN@'s, copied into it with the @GIVEN@'s own location
-- ('L4.Parser.givenInputBinding') and claimed there, so they are left alone
-- here. Claiming them again made the head form's region start above the head,
-- which left the head none of the annotations around it (an @\@nlg@ written
-- above the first clause, a herald written on the head), and gave them to the
-- first input instead. Without them the head claims what a plain
-- definition's head claims, and an @\@nlg@ and a herald that are both the
-- head's collide there, as they do on a plain definition's.
addNlgGroupHead :: (HasSrcRange n, HasNlg n) => AppForm n -> NlgA (AppForm n)
addNlgGroupHead a = extendNlgA a $ case a of
  MkAppForm ann n ns maka -> do
    n' <- addNlg n
    maka' <- traverse addNlg maka
    pure $ MkAppForm ann n' ns maka'

-- | A rule's head, visited as any 'AppForm' is, keeping track of whose
-- sentence a wording on an input is.
--
-- A wording written after an input in the head is read as the rule's sentence
-- when the rule's name has none and no input before it has one
-- ('L4.Nlg.promoteHeadInputNlg'). While the inputs are visited, 'sentenceOf'
-- names the rule for as long as that holds, so that a warning about such a
-- wording ('LoneLangTag') names the rule the author wrote it for, and not the
-- input it sits after.
addNlgRuleHead :: (HasSrcRange n, HasNlg n) => AppForm n -> NlgA (AppForm n)
addNlgRuleHead a = extendNlgA a $ case a of
  MkAppForm ann n ns maka -> do
    n' <- hoistNlgA (>>= \ r -> r <$ assign' #sentenceOf (mfilter (not . hasWording) (nlgNameOf r))) (addNlg n)
    ns' <- traverse (hoistNlgA (>>= \ r -> r <$ when (any hasWording (nlgNameOf r)) (assign' #sentenceOf Nothing)) . addNlg) ns
    maka' <- hoistNlgA (assign' #sentenceOf Nothing *>) (traverse addNlg maka)
    pure $ MkAppForm ann n' ns' maka'
 where
  hasWording nm = isJust (view annNlg (getAnno nm))

-- | Is this the @LET@ that a group of clauses is lowered to, binding the clauses
-- after the first ('L4.Parser.bindFallthrough')? Its declaration holds the
-- LATER clauses and its body the first, so the usual descent, declarations
-- before body, would visit the clauses last to first. The declaration has the
-- range of the second clause's body, and its claim took the @\@desc@s written
-- before it, among them the helper of the first clause's; the regions between
-- neighbouring nodes, which an @\@nlg@ is claimed by, were empty for a
-- declaration that precedes its body in the tree and follows it in the file.
-- The descent into this @LET@ takes its body first.
bindsLaterClauses :: [LocalDecl n] -> Bool
bindsLaterClauses = any \ case
  LocalDecide _ (MkDecide dann _ _ _) -> isJust (view annPmSynthetic dann)
  LocalAssume{} -> False

-- | In a group of clauses, an @\@nlg@ written above a later clause belongs to
-- that clause's head ('PmMatrixClause' @clauseHead@). A run of bare names may
-- be overloads, each with its own annotations
-- ('L4.TypeCheck.separateOverloads'); a group that stays a group warns about
-- each ('PmMatrixClause' @clauseNlgs@, 'L4.TypeCheck.checkClauseMatrix').
-- Nothing else in the group's tree is a node it could attach to.
claimLaterClauseNlgs :: Anno -> NlgM Anno
claimLaterClauseNlgs ann = case view annPmMatrix ann of
  Just m | length m.clauses >= 2 -> do
    later <- for (zip m.clauses (drop 1 m.clauses)) \ (prev, cl) ->
      case betweenClauses prev cl of
        Just between -> do
          nlgs <- takeNlgCommentsWhere between
          -- As 'HasNlg Name' attaches them: per language.
          hdAnn <- attachNlgsByLanguage cl.clauseHead (getAnno cl.clauseHead) nlgs
          pure (MkPmMatrixClause cl.headRange cl.patterns (setAnno hdAnn cl.clauseHead) cl.clauseAka cl.clauseDescs (map (.payload) nlgs) cl.bodyRange)
        Nothing -> pure cl
    pure (setPmMatrix (MkPmMatrix m.scrutinees m.synthesizedScrutinees (take 1 m.clauses <> later) m.catchAll) ann)
  _ -> pure ann

-- | Is this annotation written between two clauses: on a line after the one
-- where the clause above ends, its body and the definitions of a @WHERE@ in
-- it included, and ending before the head of this one? Nothing inside the
-- clause above is between the two, whatever its indentation, and nothing
-- written after the clause above is inside it, whatever its indentation. One
-- written on the line where the clause above ends, after its body
-- (@DECIDE f n IS n + 1 \@export ...@), stays with that clause, as it does
-- after a rule written as one definition.
--
-- Nothing if either clause has no range to measure by.
betweenClauses :: PmMatrixClause -> PmMatrixClause -> Maybe (WithSpan a -> Bool)
betweenClauses prev cl = do
  h <- cl.headRange
  prevEnd <- (.end) . fromSrcRange <$> maybe prev.headRange Just prev.bodyRange
  let hs = (fromSrcRange h).start
  pure \ w ->
    let we = w.range.end
    in w.range.start.line > prevEnd.line
         && (we.line < hs.line || (we.line == hs.line && we.column <= hs.column))

instance (HasSrcRange n, HasNlg n) => HasNlg (Assume n) where
  addNlg a = extendNlgA a $ case a of
    -- An ASSUME is one declaration, so an annotation on a line of its own
    -- BELOW it is the next declaration's, as it is below a DECIDE. The test is
    -- the one the last input of a GIVEN list and the last field of a record
    -- have: what is indented past the declaration's start describes the
    -- ASSUME. That keeps a TYPICALLY default on a line of its own, with a gloss
    -- trailing it, the assumption's, and a TYPICALLY default takes no
    -- annotation (see 'addNlgInput'), so adding one moves nothing.
    MkAssume ann tySig appFormAka order mTypically -> do
      tySig' <- signatureBeforeKeyword ann (addNlg tySig)
      appFormAka' <- addNlgAppFormWhere claims appFormAka
      pure $ MkAssume ann tySig' appFormAka' order mTypically
     where
      headEnds = [ (fromSrcRange r).end | Just r <- [rangeOf appFormAka, order >>= rangeOf] ]
      belowHead w = not (null headEnds) && all (\ e -> w.range.start.line > e.line) headEnds
      claims w
        | belowHead w = maybe True (\ s -> indentedPast s w) (fromSrcRange <$> rangeOf a)
        | otherwise   = True

-- | An application form whose names claim what @p@ accepts. The head of an
-- ASSUME is the last thing in it that can reach down the file.
addNlgAppFormWhere ::
  (HasSrcRange n, HasNlg n) =>
  (NlgWithSpan -> Bool) -> AppForm n -> NlgA (AppForm n)
addNlgAppFormWhere p a = extendNlgA a $ case a of
  MkAppForm ann n ns maka -> do
    n' <- addNlgWhere p n
    ns' <- traverse (addNlgWhere p) ns
    maka' <- traverse addAka maka
    pure $ MkAppForm ann n' ns' maka'
 where
  addAka k = extendNlgA k $ case k of
    MkAka ann ns -> do
      ns' <- traverse (addNlgWhere p) ns
      pure $ MkAka ann ns'

-- | Cut a declaration's signature off where the declaration's own keyword
-- starts: the DECIDE of @GIVEN … DECIDE `r` IF …@, and likewise ASSUME,
-- DECLARE and a lambda's YIELD. The keyword is a token of the declaration,
-- not a node with a span, so nothing else stops a GIVEN list's last input —
-- which reaches down to the next node ('addNlgInput') — from reaching past a
-- keyword written on a line of its own to an annotation under it.
--
-- The signature is the declaration's first hole, so its keyword is the first
-- token after it. In a @`r` MEANS …@ rule that token is MEANS, which comes
-- after the head, so it bounds nothing the head does not already.
signatureBeforeKeyword :: Anno -> NlgA a -> NlgA a
signatureBeforeKeyword ann =
  hoistNlgA (inLocRange (locRangeTo (listToMaybe keywords)))
 where
  keywords = [ r.start | AnnoCsn (Just r) _ <- drop 1 ann.payload ]

instance (HasSrcRange n, HasNlg n) => HasNlg (Directive n) where
  -- A directive, like a rule's body, stops short of an annotation written
  -- below it at its own column: its last name has no node after it to bound
  -- its region either, so an @\@nlg@ on its own line above the next rule
  -- landed on the directive's expression (porting legalese/l4-ide#802, where
  -- main bounds bodies and type declarations the same way; the libraries'
  -- worked examples put an #EVAL before a rule).
  addNlg a = extendNlgA a $ hoistNlgA (leavingTheNextRuleItsNlg a a) $ case a of
    LazyEval ann e -> do
      e' <- addNlg e
      pure $ LazyEval ann e'
    LazyEvalTrace ann e -> do
      e' <- addNlg e
      pure $ LazyEvalTrace ann e'
    Check ann e -> do
      e' <- addNlg e
      pure $ Check ann e'
    Contract ann e t evs -> do
      e' <- addNlg e
      t' <- addNlg t
      evs' <- traverse addNlg evs
      pure $ Contract ann e' t' evs'
    Assert ann e -> do
      e' <- addNlg e
      pure $ Assert ann e'
    AssertRefused ann e mmsg -> do
      e' <- addNlg e
      mmsg' <- traverse addNlg mmsg
      pure $ AssertRefused ann e' mmsg'

instance (HasSrcRange n, HasNlg n) => HasNlg (Event n) where
  addNlg a@(MkEvent ann party act timestamp atFirst) = extendNlgA a do
    party' <- addNlg party
    act' <- addNlg act
    timestamp' <- addNlg timestamp
    pure (MkEvent ann party' act' timestamp' atFirst)


instance (HasSrcRange n, HasNlg n) => HasNlg (Import n) where
  addNlg a = extendNlgA a $ case a of
    MkImport ann n mr -> do
      n' <- addNlg n
      pure $ MkImport ann n' mr

instance (HasSrcRange n, HasNlg n) => HasNlg (TypeDecl n) where
  addNlg = addNlgTypeDecl (const True)

-- | A type declaration, given what the LAST field of its field list may take
-- from a later line. 'Declare' passes the column test; see 'addNlgFields'.
addNlgTypeDecl ::
  (HasSrcRange n, HasNlg n) =>
  (NlgWithSpan -> Bool) -> TypeDecl n -> NlgA (TypeDecl n)
addNlgTypeDecl claimsBelow a = extendNlgA a $ case a of
    RecordDecl ann mcon typedNames -> do
      typedNames' <- addNlgFields claimsBelow typedNames
      pure $ RecordDecl ann mcon typedNames'
    EnumDecl ann conDecls
      | Just (cons, lastCon) <- List.unsnoc conDecls -> do
          cons' <- traverse addNlg cons
          lastCon' <- addNlgConDecl claimsBelow lastCon
          pure $ EnumDecl ann (cons' <> [lastCon'])
      | otherwise ->
          pure $ EnumDecl ann conDecls
    SynonymDecl ann ty -> do
      ty' <- addNlg ty
      pure $ SynonymDecl ann ty'
    OpaqueDecl ann ->
      pure $ OpaqueDecl ann

-- | A field list. Every field but the last is bounded by the field after it;
-- the last is bounded only by whatever follows the declaration, so it takes
-- from a later line only what @claimsBelow@ accepts.
--
-- __The last field takes only an annotation indented past the declaration's
-- keyword__, the column test the last input of a GIVEN list has (ruled
-- 2026-10-02). An annotation at the keyword's column or left of it is the
-- NEXT declaration's herald, as it is anywhere else in a file:
--
-- @
-- DECLARE Rec HAS
--     base IS A NUMBER TYPICALLY 5
--
-- \@nlg the answer           -- the rule's, not @base@'s
-- DECIDE `answer` IS 42
-- @
--
-- Until this was written a field with no default took that herald silently
-- (smucclaw/l4-ide#976), and a field with a default did not only by accident:
-- the default's span used to cut its name off. Making a default claim nothing
-- (#994, #997) removed the accident, so the test had to be written.
--
-- The test is the declaration's, so it applies to the last field of the last
-- constructor of an enum too. A herald indented past the keyword is the last
-- field's wherever it is, as before.
addNlgFields ::
  (HasSrcRange n, HasNlg n) =>
  (NlgWithSpan -> Bool) -> [TypedName n] -> NlgA [TypedName n]
addNlgFields claimsBelow typedNames = case List.unsnoc typedNames of
  Just (fields, lastField) -> do
    fields' <- traverse addNlg fields
    lastField' <- addNlgTypedName claimsBelow lastField
    pure (fields' <> [lastField'])
  Nothing -> pure []

-- | A type mentioned in a SIGNATURE claims no @\@nlg@ annotation and registers
-- no span, so the name it belongs to claims the whole binder instead.
--
-- __Why a type must not claim.__ @\@nlg@ attaches to the name it FOLLOWS, and
-- the range algebra in 'NlgA' cuts a name off at the start of its sibling\'s
-- span — so in @GIVEN a IS A STRING \@nlg the amount@ the annotation fell
-- outside @a@\'s range and inside the TYPE\'s, and @STRING@ took it. It then
-- rendered nowhere, with no diagnostic, because it HAD attached — to a node
-- nothing reads. The same cut put an @\@nlg@ written on its own line above a
-- @DECIDE@ onto the @GIVETH@ type rather than onto the rule.
--
-- Measured 2026-09-19 before the change: 11 of 116 annotations across ten
-- sampled corpus files sat on a builtin type name, and every annotation in
-- @ok\/nlg-percent.l4@ — the file whose whole job is to witness @\@nlg@ — was
-- dead for this reason, its @.nlg.golden@ showing bare names for all seven.
--
-- __Why claiming nothing is the right shape rather than reordering.__ A name
-- needs to claim on BOTH sides of its type: @GIVEN a [the amount] IS A NUMBER@
-- puts the annotation before the type and @GIVEN a IS A NUMBER \@nlg …@ after
-- it. Those are not one contiguous range, so no ordering of the two siblings
-- can capture both. Dropping the type\'s span removes the cut entirely and the
-- name\'s range covers the whole binder.
--
-- What is given up is annotating a type REFERENCE in a signature, which was
-- never meaningful: it is a use of a global type, so the annotation could only
-- ever describe that one occurrence. Annotating a type DECLARATION still works
-- — that is 'Declare'\'s 'AppForm' head, untouched here.
unclaimedSignatureType :: t -> NlgA t
unclaimedSignatureType = pure

instance (HasSrcRange n, HasNlg n) => HasNlg (TypedName n) where
  addNlg = addNlgTypedName (const True)

-- | One field of a record or constructor, given what its name may take from a
-- later line ('addNlgFields').
addNlgTypedName ::
  (HasSrcRange n, HasNlg n) =>
  (NlgWithSpan -> Bool) -> TypedName n -> NlgA (TypedName n)
addNlgTypedName claimsBelow a = extendNlgA a $ case a of
    -- A RECORD FIELD splits its two lines between the two claimants (ruled
    -- 2026-09-19, Meng). An annotation written UNDERNEATH a field describes
    -- that field:
    --
    -- @
    -- HAS `full name`  IS A STRING
    --     -- describes `full name`
    --     \@nlg the employee's full name
    --     `start date` IS A DATE
    -- @
    --
    -- so the field's NAME claims below-the-line annotations, and to reach
    -- past its own type it needs the type to stop advertising a span —
    -- hence 'unspanned'. The type still CLAIMS, and it runs second, so it
    -- picks up whatever is left on the field's own line. That is what keeps
    -- @ok/nlg_declare1.l4@ working: @head [Get First Element] IS AN a
    -- [Start Element]@ glosses the field and the type parameter separately
    -- and on purpose, both TRAILING, and letting the name take the whole
    -- line would make them collide and lose both.
    --
    -- This is one of the two exceptions to "own line describes what
    -- follows"; the other is a GIVEN list ('addNlgInput'). A field list is a
    -- column of things rather than a sequence of declarations, and all three
    -- independently generated Hebrew encodings measured in 2026-09 annotate
    -- fields this way — 100 heralds, every one below its field.
    MkTypedName ann n ty mTypically mExpr -> do
      n' <- addNlgFieldName claimsBelow (fromSrcRange <$> rangeOf ty) n
      -- The type claims what is left on the field's own line, and no further:
      -- it runs second, so with nothing after it, a type that reached down
      -- would take the herald the last field's name has just declined
      -- ('addNlgFields'), and nothing reads an annotation on a type.
      ty' <- unspanned (maybe id (hoistNlgA . inLocRange . upToEndOfLineOf) (rangeOf ty) (addNlg ty))
      -- The field's TYPICALLY default takes no annotation (see 'addNlgInput'):
      -- traversing it made it a sibling whose span cut the name off from the
      -- line below, so an own-line herald under a field with a default went to
      -- the NEXT field, or to nothing (smucclaw/l4-ide#997).
      pure $ MkTypedName ann n' ty' mTypically mExpr

-- | The claim a RECORD FIELD's name makes, given the span of its type.
--
-- Two disjoint regions, which is why it needs the type's span rather than
-- just a range: everything BEFORE the type (the field's own trailing
-- gloss, as always), plus everything on a LATER LINE than the field
-- (ruled 2026-09-19 — an annotation written underneath a field describes
-- that field), as far as @claimsBelow@ accepts: everything, for a field with
-- another after it, and for the last field only what 'addNlgFields' lets it
-- have. What falls between — trailing the type on the field's own line — is
-- left for the type, which runs next.
addNlgFieldName ::
  (HasSrcRange a, HasNlg a) =>
  (NlgWithSpan -> Bool) -> Maybe SrcSpan -> a -> NlgA a
addNlgFieldName claimsBelow mTySpan a =
  addNlgWhere (\ w -> startsBefore mTySpan w || (startsBelow a w && claimsBelow w)) a

-- | Does this annotation begin before the given span starts? A missing span
-- means "no type to be before", so nothing qualifies on that ground.
startsBefore :: Maybe SrcSpan -> NlgWithSpan -> Bool
startsBefore Nothing      _ = False
startsBefore (Just span') w = w.range.start < span'.start

-- | Run a computation but advertise NO span for it, so a sibling's range is
-- not cut short by it.
--
-- 'extendNlgA' inside each instance advertises the node's own span, which is
-- what delimits its neighbours. A record field's NAME has to be able to reach
-- PAST its type to the line below, so the type must stop advertising — while
-- still claiming, which is why this is not 'unclaimedSignatureType'.
unspanned :: NlgA a -> NlgA a
unspanned a = liftNlgA a.computation

-- | The lookup range that stops at the end of the line a node ends on.
upToEndOfLineOf :: SrcRange -> LocRange
upToEndOfLineOf r = locRangeTo (Just (endOfLine (fromSrcRange r).end))

instance (HasSrcRange n, HasNlg n) => HasNlg (ConDecl n) where
  addNlg = addNlgConDecl (const True)

addNlgConDecl ::
  (HasSrcRange n, HasNlg n) =>
  (NlgWithSpan -> Bool) -> ConDecl n -> NlgA (ConDecl n)
addNlgConDecl claimsBelow a = extendNlgA a $ case a of
    MkConDecl ann n typedNames -> do
      n' <- addNlg n
      typedNames' <- addNlgFields claimsBelow typedNames
      pure $ MkConDecl ann n' typedNames'

instance (HasSrcRange n, HasNlg n) => HasNlg (TypeSig n) where
  addNlg a = extendNlgA a $ case a of
    MkTypeSig ann givenSig givethSig -> do
      givenSig' <- addNlg givenSig
      givethSig' <- traverse addNlg givethSig
      pure $ MkTypeSig ann givenSig' givethSig'

-- | Run a computation with its lookup range clamped to the node's own span,
-- extended to the END OF THE LINE the node finishes on.
--
-- __The line, not the span, and that boundary is the whole rule.__ An
-- annotation TRAILING a construct on the same line describes that construct;
-- an annotation starting a line of its own describes what FOLLOWS it, except
-- inside a field list or a GIVEN list, where it describes the item above
-- ('addNlgTypedName', 'addNlgInput'). Those are the two shapes authors
-- actually write:
--
-- @
-- -- trailing: describes `a`
-- GIVEN a IS A STRING \@nlg the amount
--
-- GIVETH A BOOLEAN
-- -- own line: describes the rule below
-- \@nlg 5% with %amount%
-- DECIDE `over threshold` IF …
-- @
--
-- Clamping to the span alone gets the second right and the first wrong — the
-- trailing annotation sits just past the span's end and attaches to nothing.
-- Clamping to the end of that line gets both.
--
-- __Why any clamp is needed.__ 'extendNlgA' only ADVERTISES a span to a node's
-- siblings; it does not restrict what the node's own children may look up, so
-- the last child of the last child reaches as far as the enclosing context
-- allows. That is how a @GIVEN@ parameter came to claim an annotation written
-- on its own line BELOW the whole signature, in a rule with no @GIVETH@ whose
-- span would have stopped it. The last input of a GIVEN list now takes such an
-- annotation only when it is indented past the keyword ('addNlgInput').
confineToEndOfLine :: HasSrcRange e => e -> NlgA a -> NlgA a
confineToEndOfLine e = hoistNlgA (inLocRange r)
 where
  r = case fromSrcRange <$> rangeOf e of
    Nothing    -> mempty
    Just span' ->
      locRangeFrom (Just span'.start)
        <> locRangeTo (Just (endOfLine span'.end))

-- | The last column of a line, expressed as the first column of the next.
-- Cheaper and more robust than asking how long the line actually is, and
-- the only annotations between the two are on the trailing line by
-- construction.
endOfLine :: SrcPos -> SrcPos
endOfLine pos = MkSrcPos {line = pos.line + 1, column = 1}

instance (HasSrcRange n, HasNlg n) => HasNlg (GivenSig n) where
  addNlg a = extendNlgA a $ case a of
    -- A GIVEN list is a column, like a record's field list, so an annotation
    -- on its own line UNDER an input describes that input — the last input
    -- included (ruled 2026-10-02, Meng):
    --
    -- @
    -- GIVEN floor  IS A NUMBER
    --       amount IS A NUMBER
    --       \@nlg the sum of money
    -- \@nlg the claim of %amount% is large
    -- DECIDE `is large` IF amount GREATER THAN floor
    -- @
    --
    -- The first annotation describes `amount`, the second the rule. An input
    -- before the last gets that for free: the input after it bounds its range.
    -- The last input is bounded only by whatever follows the list — the next
    -- node, or the declaration's own keyword ('signatureBeforeKeyword') — and
    -- with no GIVETH between them the slot under it is also the slot above the
    -- rule. So it takes only an annotation indented further than the GIVEN
    -- keyword, and one at the keyword's column or left of it describes what
    -- follows, as it always did. The keyword's column, not column 1, so a
    -- GIVEN indented under a section heading or a WHERE works the same way.
    --
    -- The range still starts at the keyword: an annotation written ABOVE the
    -- GIVEN is not the first input's to take.
    MkGivenSig ann tys
      | Just (inputs, lastInput) <- List.unsnoc tys
      , Just sigSpan <- fromSrcRange <$> rangeOf a ->
          hoistNlgA (inLocRange (locRangeFrom (Just sigSpan.start))) $ do
            inputs' <- traverse addNlg inputs
            lastInput' <- addNlgInput (indentedPast sigSpan) lastInput
            pure $ MkGivenSig ann (inputs' <> [lastInput'])
      | otherwise -> confineToEndOfLine a $ do
          tys' <- traverse addNlg tys
          pure $ MkGivenSig ann tys'

-- | Does this annotation start at a column further right than where @span'@
-- starts?
indentedPast :: SrcSpan -> NlgWithSpan -> Bool
indentedPast span' w = w.range.start.column > span'.start.column

instance (HasSrcRange n, HasNlg n) => HasNlg (OptionallyTypedName n) where
  addNlg = addNlgInput (const True)

-- | One input of a GIVEN list. Its name claims what is on the input's own
-- lines, plus whatever on a LATER line @claimsBelow@ accepts: everything,
-- for an input with another after it; only what is indented past the GIVEN
-- keyword, for the last (see the 'GivenSig' instance).
--
-- __A TYPICALLY default takes no annotation.__ It is a value the author
-- supplies, not a thing the author describes, and nothing reads a gloss on
-- it. So it is not traversed, registers no span, and the input behaves as if
-- it were not there: a gloss trailing @b IS A NUMBER TYPICALLY 5@, or
-- trailing @a IS A BOOLEAN TYPICALLY TRUE@, describes the input, and so does
-- one on the line below. The test for this is metamorphic: adding or removing
-- a TYPICALLY clause must not change where any annotation lands.
--
-- It used to be traversed, clamped to its own line, and a default that was a
-- name (@TRUE@, @Red@) claimed whatever trailed it. That annotation attached
-- to a node nothing renders, so the gloss vanished with no diagnostic
-- (smucclaw/l4-ide#994). A literal claims nothing, which is why the same gloss
-- behind @TYPICALLY 5@ always reached the input.
addNlgInput ::
  (HasSrcRange n, HasNlg n) =>
  (NlgWithSpan -> Bool) -> OptionallyTypedName n -> NlgA (OptionallyTypedName n)
addNlgInput claimsBelow o = extendNlgA o $ case o of
  MkOptionallyTypedName ann n mty mTypically -> do
    n' <- addNlgWhere claims n
    tys' <- traverse unclaimedSignatureType mty
    pure $ MkOptionallyTypedName ann n' tys' mTypically
   where
    -- Below the input's name and type, not below its default: an annotation
    -- written between the type and a TYPICALLY on a later line is not below
    -- the input, whether or not the default is there.
    headEnds = [ (fromSrcRange r).end | Just r <- [rangeOf n, mty >>= rangeOf] ]
    belowHead w = not (null headEnds) && all (\ e -> w.range.start.line > e.line) headEnds
    claims w
      | belowHead w = claimsBelow w
      | otherwise   = True

instance (HasSrcRange n, HasNlg n) => HasNlg (GivethSig n) where
  addNlg a = extendNlgA a $ case a of
    MkGivethSig ann mty -> do
      -- A GIVETH type claims nothing either, which is what lets an @nlg
      -- written on its own line between GIVETH and DECIDE fall through to the
      -- rule's own name instead of landing on the return type.
      mty' <- unclaimedSignatureType mty
      pure $ MkGivethSig ann mty'

instance (HasSrcRange n, HasNlg n) => HasNlg (Type' n) where
  addNlg a = extendNlgA a $ case a of
    Type   ann -> do
      pure $ Type ann
    TyApp  ann n tys -> do
      n' <- addNlg n
      tys' <- traverse addNlg tys
      pure $ TyApp ann n' tys'
    Fun    ann names ty -> do
      names' <- traverse addNlg names
      ty' <- addNlg ty
      pure $ Fun ann names' ty'
    Forall ann ns ty -> do
      ns' <- traverse addNlg ns
      ty' <- addNlg ty
      pure $ Forall ann ns' ty'
    InfVar ann raw i -> do
      pure $ InfVar ann raw i

instance (HasSrcRange n, HasNlg n) => HasNlg (OptionallyNamedType n) where
  addNlg a = extendNlgA a $ case a of
    MkOptionallyNamedType ann mName ty -> do
      mName' <- traverse addNlg mName
      ty' <- addNlg ty
      pure $ MkOptionallyNamedType ann mName' ty'

instance (HasSrcRange n, HasNlg n) => HasNlg (AppForm n) where
  addNlg a = extendNlgA a $ case a of
    MkAppForm ann n ns maka -> do
      n' <- addNlg n
      ns' <- traverse addNlg ns
      maka' <- traverse addNlg maka
      pure $ MkAppForm ann n' ns' maka'

instance (HasSrcRange n, HasNlg n) => HasNlg (Aka n) where
  addNlg a = extendNlgA a $ case a of
    MkAka ann ns -> do
      ns' <- traverse addNlg ns
      pure $ MkAka ann ns'

instance HasNlg Name where
  addNlg = addNlgNameWhere (const True)
  addNlgWhere = addNlgNameWhere
  nlgNameOf = Just

-- | The shared body of both of 'Name'\'s claims.
addNlgNameWhere :: (NlgWithSpan -> Bool) -> Name -> NlgA Name
addNlgNameWhere p a = extendNlgA a $ case a of
  MkName ann raw
    -- A name with no location was made up by the desugarer (the CONSIDERs a
    -- group of clauses is lowered to are full of them). Having no range, its
    -- region is not bounded by its neighbours', so it would take every
    -- annotation up to the end of the file, among them the next rule's own.
    | Nothing <- rangeOf a -> pure a
    | otherwise -> do
        ann' <- liftNlgA (attachNlgsByLanguage a ann =<< takeNlgCommentsWhere p)
        pure $ MkName ann' raw

-- | Does this annotation begin on a line strictly below where @e@ ends?
startsBelow :: HasSrcRange e => e -> NlgWithSpan -> Bool
startsBelow e w = case fromSrcRange <$> rangeOf e of
  Nothing    -> False
  Just span' -> w.range.start.line > span'.end.line

-- | Attach the annotations in scope for one name, partitioned by the language
-- each one declares.
--
-- Before language tags, ANY two annotations on one name were an ambiguity and
-- neither was attached. That is right when both are renderings of the same
-- node in the same language, and it becomes wrong the moment one of them says
-- @\@nlg:he@ — because a bilingual document is exactly a document with two
-- renderings per name, so under the old rule every annotated name in one lost
-- both of them. The tag was recognised and then had nowhere to go.
--
-- So the collision is per-LANGUAGE rather than per-name:
--
--   * Two annotations with different tags both attach. One becomes the
--     default and the rest become 'annNlgAlts'.
--   * Two with the SAME tag — including two untagged ones, which is the only
--     shape that existed before — is still an ambiguity, still warns, and
--     still attaches neither. The warning now says which language.
--   * A collision in one language does not poison the others. Two @\@nlg:he@
--     and one @\@nlg:en@ leaves the English rendering attached, because
--     nothing about it is ambiguous.
--
-- __Which one is the default.__ The untagged annotation if there is one;
-- otherwise the first in source order. An untagged rendering is the one that
-- declined to name a language, so it is what a caller who did not name one
-- should get. The consequence that matters most is the backward-compatible
-- one: a name with exactly ONE annotation lands in the default slot whether
-- it is tagged or not, so every existing reader of 'annNlg' — all ~28 of
-- them, none of which knows tags exist — keeps working, and a monolingual
-- Hebrew document behaves exactly as it did before.
attachNlgsByLanguage :: Name -> Anno -> [NlgWithSpan] -> NlgM Anno
attachNlgsByLanguage a ann nlgs0 = do
  -- An annotation with no prose is dropped, and says so. 'L4.Nlg.lin' renders
  -- a node's annotation INSTEAD of the node, so attaching an empty one makes
  -- the name disappear from the output. Three of these sit in
  -- @ok/contract.l4@ — @`the buyer` IS A Person \@nlg@ with nothing after the
  -- herald — and they were invisible only because they used to land on the
  -- TYPE, where nothing reads them. Repairing the attachment moved them onto
  -- the parameters and blanked all three names, which is how the trap
  -- surfaced.
  let (empties, nlgs) = List.partition (nlgIsBlank . (.payload)) nlgs0
  for_ empties $ \ e -> addWarning $ EmptyNlg a e
  let
    grouped = groupByLanguage nlgs
    unique  = [ (tag, one) | (tag, [one]) <- grouped ]
  for_ grouped $ \ (tag, grp) ->
    case grp of
      (_ : _ : _) -> addWarning $ Ambiguous a tag grp
      _           -> pure ()
  -- A name with wordings in two or more languages is what backs a tag
  -- ('isBackedLangTag'); a name with one tagged wording is a candidate for a
  -- 'LoneLangTag', decided once every name has been seen
  -- ('loneTagsToWarnings').
  case grouped of
    _ : _ : _ -> modifying' #multilingualTags (Set.union (Set.fromList (mapMaybe fst grouped)))
    _         -> pure ()
  case nlgs0 of
    [one]
      | isJust (nlgLangTag one.payload)
      , not (nlgIsBlank one.payload) -> do
          rule <- use #sentenceOf
          modifying' #loneCandidates ((a, rule, one) :)
    _ -> pure ()
  lang <- use #moduleLang
  pure $ case pickDefault lang unique of
    Nothing         -> ann
    Just (d, alts)  -> setNlgs d.payload (fmap (.payload) alts) ann

-- | Does this annotation carry any prose at all?
--
-- Whitespace-only counts as blank: @\@nlg@ followed by spaces is the same
-- mistake as @\@nlg@ followed by nothing.
nlgIsBlank :: Nlg -> Bool
nlgIsBlank = \ case
  MkInvalidNlg _        -> True
  MkParsedNlg _ _ frags -> all blankFragment frags
  MkResolvedNlg _ _ frags -> all blankFragment frags
 where
  blankFragment :: NlgFragment n -> Bool
  blankFragment = \ case
    MkNlgText _ t -> Text.all isSpace t
    MkNlgRef{}    -> False

-- | The annotations grouped by declared language: each group in source order,
-- and the groups in order of first appearance.
--
-- Sorted by source position explicitly rather than trusting the order they
-- arrive in. They reach here through two accumulators that each prepend
-- ('addNlg' into the parser state, then 'preprocessNlgs'), so the incoming
-- order is a property of how many times the list has been reversed — which is
-- not a thing to encode "first in source order" on top of.
groupByLanguage :: [NlgWithSpan] -> [(Maybe LangTag, [NlgWithSpan])]
groupByLanguage ns0 =
  [ (tag, filter ((== tag) . lang) ns) | tag <- tagsInOrder ]
 where
  ns = List.sortOn (.range) ns0
  lang = nlgLangTag . (.payload)
  tagsInOrder = List.foldl' (\ seen n -> if lang n `elem` seen then seen else seen <> [lang n]) [] ns

-- | Split the unambiguous renderings into the default one and the rest.
--
-- The default is the rendering in the MODULE's own language, and otherwise the
-- first in source order. Before @\@lang@ existed this read "the untagged one,
-- else the first", which is the same rule: an untagged annotation is stamped
-- with the module's language ('withDefaultLang') before it ever reaches here,
-- so "untagged" and "in the module's language" are now the same set. Saying it
-- this way is what makes @\@lang he@ behave as "tag every herald @:he@"
-- rather than as a separate mechanism with its own precedence.
pickDefault :: LangTag -> [(Maybe LangTag, NlgWithSpan)] -> Maybe (NlgWithSpan, [NlgWithSpan])
pickDefault lang xs = case break ((== Just lang) . fst) xs of
  (before, (_, native) : after) -> Just (native, fmap snd before <> fmap snd after)
  (_, []) -> case xs of
    []              -> Nothing
    ((_, d) : rest) -> Just (d, fmap snd rest)

instance (HasSrcRange n, HasNlg n) => HasNlg (Expr n) where
  addNlg expr = extendNlgA expr $ case expr of
    And ann e1 e2 -> do
      e1' <- addNlg e1
      e2' <- addNlg e2
      pure $ And ann e1' e2'
    Or ann e1 e2 -> do
      e1' <- addNlg e1
      e2' <- addNlg e2
      pure $ Or ann e1' e2'
    RAnd ann e1 e2 -> do
      e1' <- addNlg e1
      e2' <- addNlg e2
      pure $ RAnd ann e1' e2'
    ROr ann e1 e2 -> do
      e1' <- addNlg e1
      e2' <- addNlg e2
      pure $ ROr ann e1' e2'
    Implies ann e1 e2 -> do
      e1' <- addNlg e1
      e2' <- addNlg e2
      pure $ Implies ann e1' e2'
    Equals ann e1 e2 -> do
      e1' <- addNlg e1
      e2' <- addNlg e2
      pure $ Equals ann e1' e2'
    Not ann e -> do
      e' <- addNlg e
      pure $ Not ann e'
    Plus ann e1 e2 -> do
      e1' <- addNlg e1
      e2' <- addNlg e2
      pure $ Plus ann e1' e2'
    Minus ann e1 e2 -> do
      e1' <- addNlg e1
      e2' <- addNlg e2
      pure $ Minus ann e1' e2'
    Times ann e1 e2 -> do
      e1' <- addNlg e1
      e2' <- addNlg e2
      pure $ Times ann e1' e2'
    DividedBy ann e1 e2 -> do
      e1' <- addNlg e1
      e2' <- addNlg e2
      pure $ DividedBy ann e1' e2'
    Modulo ann e1 e2 -> do
      e1' <- addNlg e1
      e2' <- addNlg e2
      pure $ Modulo ann e1' e2'
    Cons ann e1 e2 -> do
      e1' <- addNlg e1
      e2' <- addNlg e2
      pure $ Cons ann e1' e2'
    Leq ann e1 e2 -> do
      e1' <- addNlg e1
      e2' <- addNlg e2
      pure $ Leq ann e1' e2'
    Lt ann e1 e2 -> do
      e1' <- addNlg e1
      e2' <- addNlg e2
      pure $ Lt ann e1' e2'
    Gt ann e1 e2 -> do
      e1' <- addNlg e1
      e2' <- addNlg e2
      pure $ Gt ann e1' e2'
    Geq ann e1 e2 -> do
      e1' <- addNlg e1
      e2' <- addNlg e2
      pure $ Geq ann e1' e2'
    Proj ann e1 n -> do
      e1' <- addNlg e1
      n' <- addNlg n
      pure $ Proj ann e1' n'
    Var ann v -> do
      v' <- addNlg v
      pure $ Var ann v'
    Lam ann sig body -> do
      sig' <- signatureBeforeKeyword ann (addNlg sig)
      body' <- addNlg body
      pure $ Lam ann sig' body'
    App ann n ns -> do
      n' <- addNlg n
      ns' <- traverse addNlg ns
      pure $ App ann n' ns'
    AppNamed ann n ns order -> do
      n' <- addNlg n
      ns' <- traverse addNlg ns
      pure $ AppNamed ann n' ns' order
    Update ann e ns target -> do
      e' <- addNlg e
      ns' <- traverse addNlg ns
      pure $ Update ann e' ns' target
    Phrase ann es -> Phrase ann <$> traverse addNlg es
    IfThenElse ann b e1 e2 -> do
      b' <- addNlg b
      e1' <- addNlg e1
      e2' <- addNlg e2
      pure $ IfThenElse ann b' e1' e2'
    MultiWayIf ann es e2 -> do
      es' <- for es \(MkGuardedExpr ann' l r) -> do
        l' <- addNlg l
        r' <- addNlg r
        pure $ MkGuardedExpr ann' l' r'
      e2' <- addNlg e2
      pure $ MultiWayIf ann es' e2'
    Regulative ann r -> do
      r' <- addNlg r
      pure $ Regulative ann r'
    Ended ann ends part next -> Ended ann <$> traverse addNlg ends <*> addNlg part <*> traverse addNlg next
    Consider ann e branches  -> do
      e' <- addNlg e
      branches' <- traverse addNlg branches
      pure $ Consider ann e' branches'
    Lit{} -> do
      pure expr
    Percent{} -> do
      pure expr
    List ann es -> do
      es' <- traverse addNlg es
      pure $ List ann es'
    Where ann e lcl -> do
      e' <- addNlg e
      lcl' <- traverse addNlg lcl
      pure $ Where ann e' lcl'
    -- The LET a group of clauses is lowered to binds the clauses after the
    -- first, which are written after its body: source order is the body's.
    LetIn ann lcl e
      | bindsLaterClauses lcl -> do
          e' <- addNlg e
          lcl' <- traverse addNlg lcl
          pure $ LetIn ann lcl' e'
      | otherwise -> do
          lcl' <- traverse addNlg lcl
          e' <- addNlg e
          pure $ LetIn ann lcl' e'
    Event ann e -> Event ann <$> addNlg e
    Fetch ann e -> Fetch ann <$> addNlg e
    Env ann e -> Env ann <$> addNlg e
    Post ann e1 e2 e3 -> do
      e1' <- addNlg e1
      e2' <- addNlg e2
      e3' <- addNlg e3
      pure $ Post ann e1' e2' e3'
    Record ann mParty cell val isOfficial mHence -> do
      mParty' <- traverse addNlg mParty
      cell' <- addNlg cell
      val' <- addNlg val
      mHence' <- traverse addNlg mHence
      pure $ Record ann mParty' cell' val' isOfficial mHence'
    ReadCell ann mParty isOfficial mode cell -> do
      mParty' <- traverse addNlg mParty
      cell' <- addNlg cell
      pure $ ReadCell ann mParty' isOfficial mode cell'
    ReadNorm ann w mk mParty m con n b asOf -> do
      mParty' <- traverse addNlg mParty
      asOf' <- traverse addNlg asOf
      pure $ ReadNorm ann w mk mParty' m con n b asOf'
    Concat ann es -> do
      es' <- traverse addNlg es
      pure $ Concat ann es'
    AsString ann e -> AsString ann <$> addNlg e
    Breach ann mParty mReason -> do
      mParty' <- traverse addNlg mParty
      mReason' <- traverse addNlg mReason
      pure $ Breach ann mParty' mReason'
    Refuse ann msg -> Refuse ann <$> addNlg msg
    Inert ann txt ctx -> pure $ Inert ann txt ctx
    Lifecycle ann p -> pure $ Lifecycle ann p

instance (HasSrcRange n, HasNlg n) => HasNlg (Deonton n) where
  addNlg (MkDeonton ann' subj event opens deadline mUntil mjoin followup lest) = do
    until' <- traverse addNlg mUntil
    subj' <- addNlg subj
    event' <- addNlg event
    opens' <- traverse addNlg opens
    deadline' <- traverse addNlg deadline
    join' <- traverse addNlg mjoin
    followup' <- traverse addNlg followup
    lest' <- traverse addNlg lest
    pure $  MkDeonton ann' subj' event' opens' deadline' until' join' followup' lest'

instance (HasSrcRange n, HasNlg n) => HasNlg (Join n) where
  addNlg = \ case
    JoinOnce ann th due -> JoinOnce ann th <$> traverse addNlg due
    JoinUpon ann ue due -> JoinUpon ann ue <$> traverse addNlg due

instance (HasSrcRange n, HasNlg n) => HasNlg (Deadline n) where
  addNlg = \ case
    MkDeadline ann d ma -> MkDeadline ann <$> addNlg d <*> traverse addNlg ma
    MkBefore ann e      -> MkBefore ann <$> addNlg e

instance (HasSrcRange n, HasNlg n) => HasNlg (Opening n) where
  addNlg (MkOpening ann d ma) = MkOpening ann <$> addNlg d <*> traverse addNlg ma

instance (HasSrcRange n, HasNlg n) => HasNlg (Ending n) where
  addNlg = \ case
    EndsUpon ann acts next -> EndsUpon ann <$> traverse addNlg acts <*> traverse addNlg next
    EndsOnDay ann day notice back next -> EndsOnDay ann <$> addNlg day <*> traverse addNlg notice <*> traverse addNlg back <*> traverse addNlg next

instance (HasSrcRange n, HasNlg n) => HasNlg (EndingAct n) where
  addNlg (MkEndingAct ann who act opens due) =
    MkEndingAct ann <$> addNlg who <*> addNlg act <*> traverse addNlg opens <*> traverse addNlg due

instance (HasSrcRange n, HasNlg n) => HasNlg (LastDay n) where
  addNlg = \ case
    OnDay ann e       -> OnDay ann <$> addNlg e
    AfterLength ann e -> AfterLength ann <$> addNlg e

instance (HasSrcRange n, HasNlg n) => HasNlg (EndingActor n) where
  addNlg = \ case
    OneParty ann e -> OneParty ann <$> addNlg e
    AnyParty ann   -> pure (AnyParty ann)

instance (HasSrcRange n, HasNlg n) => HasNlg (Filter n) where
  addNlg (Who ann e)   = Who ann <$> addNlg e
  addNlg (Whose ann e) = Whose ann <$> addNlg e

instance (HasSrcRange n, HasNlg n) => HasNlg (Anchor n) where
  addNlg = \ case
    AnchorAt ann e -> AnchorAt ann <$> addNlg e
    a              -> pure a

instance (HasSrcRange n, HasNlg n) => HasNlg (Subject n) where
  addNlg = \ case
    Party ann party -> Party ann <$> addNlg party
    Every ann mCast v mRoll mFilter ->
      Every ann <$> traverse addNlg mCast <*> addNlg v <*> traverse addNlg mRoll <*> traverse addNlg mFilter

instance (HasSrcRange n, HasNlg n) => HasNlg (RAction n) where
  addNlg (MkAction ann modal rule provided) = do
    rule' <- addNlg rule
    provided' <- traverse addNlg provided
    pure $  MkAction ann modal rule' provided'

instance (HasSrcRange n, HasNlg n) => HasNlg (Branch n) where
  addNlg a = extendNlgA a $ case a of
    MkBranch ann' (When ann pat) e -> do
      pat' <- addNlg pat
      e' <- addNlg e
      pure $ MkBranch ann' (When ann pat') e'
    MkBranch ann' (Otherwise ann) e -> do
      e' <- addNlg e
      pure $ MkBranch ann' (Otherwise ann) e'

instance (HasSrcRange n, HasNlg n) => HasNlg (Pattern n) where
  addNlg a = extendNlgA a $ case a of
    PatVar ann n -> do
      n' <- addNlg n
      pure $ PatVar ann n'
    PatApp ann n pats -> do
      n' <- addNlg n
      pats' <- traverse addNlg pats
      pure $ PatApp ann n' pats'
    PatCons ann patHead patTail -> do
      patHead' <- addNlg patHead
      patTail' <-addNlg patTail
      pure $ PatCons ann patHead' patTail'
    PatExpr ann expr -> pure $ PatExpr ann expr
    PatLit ann lit -> pure $ PatLit ann lit

instance (HasSrcRange n, HasNlg n) => HasNlg (NamedExpr n) where
  addNlg a = extendNlgA a $ case a of
    MkNamedExpr ann n e -> do
      n' <- addNlg n
      e' <- addNlg e
      pure $ MkNamedExpr ann n' e'

instance (HasSrcRange n, HasNlg n) => HasNlg (LocalDecl n) where
  addNlg a = extendNlgA a $ case a of
    LocalDecide ann decide -> do
      decide' <- addNlg decide
      pure $ LocalDecide ann decide'
    LocalAssume ann assume -> do
      assume' <- addNlg assume
      pure $ LocalAssume ann assume'

-- ----------------------------------------------------------------------------
-- HasDesc Class and Instances
-- ----------------------------------------------------------------------------

class HasDesc a where
  addDesc :: a -> State DescS a

instance HasName n => HasDesc (Module n) where
  addDesc (MkModule uri ann sect) = do
    sect' <- addDesc sect
    dropWhere (const BelowTheLast) (const True)
    pure $ MkModule uri ann sect'

instance HasName n => HasDesc (Section n) where
  addDesc (MkSection ann lbl maka mgiven decls) = do
    -- A GIVEN or a declaration may stand on the heading's own line, and what
    -- is written at its end is for that.
    unless (null heading) $ do
      dropAbove "a heading" (Just (foldr1 (<>) heading))
      writtenBetween Nothing ((.start) <$> next) (dropUnclaimed (const (OnLineOf "a heading")) (foldr1 (<>) heading))
    -- Source order: the section's own GIVEN precedes the declarations, and
    -- 'addDesc' consumes a range-sorted list, so it must be traversed first —
    -- otherwise a @desc written above a section-GIVEN parameter is handed to
    -- the section's first declaration instead.
    -- What stands above that GIVEN is likely to be for the rule below, whose
    -- GIVEN the author took it for. Only exactly above an input is it that one's.
    places <- gets (.places)
    for_ mgiven \ sig -> for_ (nodeSpan sig) \ given ->
      dropWhere (const AboveSectionGiven) \ w ->
        w.range.start < given.start && not (isAboveAnInput places given.start.line (inputStarts sig) w)
    mgiven' <- traverse addDesc mgiven
    for_ (nodeSpan =<< mgiven) \ given ->
      writtenBetween Nothing ((.start) <$> listToMaybe (mapMaybe nodeSpan decls)) (dropUnclaimed (const InSectionGiven) given)
    decls' <- inTurn decls
    pure $ MkSection ann lbl maka mgiven' decls'
   where
    next = listToMaybe (catMaybes ((nodeSpan =<< mgiven) : map nodeSpan decls))
    heading = [ fromSrcRange r | Just r <- [rangeOf . getName =<< lbl, rangeOf =<< maka] ]

instance HasName n => HasDesc (TopDecl n) where
  addDesc = \ case
    Declare ann decl@(MkDeclare _ _ named _) -> do
      onlyDirectlyAbove decl named
      Declare ann <$> addDesc decl
    Decide ann dec@(MkDecide _ _ named _) -> do
      onlyDirectlyAbove dec named
      Decide ann <$> addDesc dec
    Assume ann asm@(MkAssume _ _ named _ _) -> do
      onlyDirectlyAbove asm named
      Assume ann <$> addDesc asm
    Directive ann dir -> do
      dropAbove "a directive" (nodeSpan dir)
      dir' <- addDesc dir
      for_ (nodeSpan dir) (dropUnclaimed (const InDirective))
      pure $ Directive ann dir'
    decl@(Import _ imp) -> decl <$ passBy "an IMPORT" (nodeSpan imp)
    Section ann sect -> do
      dropAbove "a heading" (nodeSpan sect)
      Section ann <$> addDesc sect
    decl@(Timezone _ e) -> decl <$ passBy "a TIMEZONE" (nodeSpan e)
   where
    passBy what sp = do
      dropAbove what sp
      for_ sp (dropUnclaimed (const (OnLineOf what)))

instance HasName n => HasDesc (Declare n) where
  addDesc decl@(MkDeclare ann tySig appForm tyDecl) = do
    ann' <- attachLeadingDesc decl ann
    insideDefinition TypeDeclaration decl appForm (signatureInputs tySig) (signatureWords tySig <> keywordAt TKDeclare "DECLARE" ann) do
      tySig' <- addDesc tySig
      app' <- addDesc appForm
      -- A field takes nothing written before the HAS, unless the HAS begins a
      -- line: then what is on the lines between it and the name is the first
      -- field's.
      tyDecl' <- writtenBetween (min <$> bodyStart <*> belowName) Nothing (addDesc tyDecl)
      pure $ MkDeclare ann' tySig' app' tyDecl'
   where
    bodyStart = (.start) <$> nodeSpan tyDecl
    belowName = (\ name -> MkSrcPos {line = name.end.line + 1, column = 1}) <$> nodeSpan appForm

instance HasName n => HasDesc (Decide n) where
  addDesc = addDescDecide TopRule

addDescDecide :: HasName n => DefinitionKind -> Decide n -> State DescS (Decide n)
addDescDecide defKind dec@(MkDecide ann tySig appForm expr)
  -- The binding that a group of clauses is lowered to ('bindsLaterClauses') is
  -- nothing the author wrote, so nothing written in the group is its own.
  | isJust (view annPmSynthetic ann) = MkDecide ann tySig appForm <$> addDesc expr
  | otherwise = do
      -- Attach leading desc to Decide FIRST, before processing children.
      -- This ensures @export annotations are claimed by Decide before
      -- parameters in the tySig can consume them.
      ann0 <- attachLeadingDesc dec ann
      -- Then the descs above the later clauses of a group, before the body,
      -- where the definitions of a WHERE would otherwise claim them.
      ann' <- claimLaterClauseDescs ann0
      insideDefinition defKind dec appForm (signatureInputs tySig) (signatureWords tySig <> headWord) do
        tySig' <- addDesc tySig
        app' <- addDesc appForm
        expr' <- addDesc expr
        pure $ MkDecide ann' tySig' app' expr'
 where
  -- What follows the signature, as a message can name it. The head form of a
  -- group of clauses has the GIVEN's range too, so its first clause is asked.
  headWord =
    [ (if severalClauses then "first clause" else w, start)
    | (w, start) <- take 1 (List.sortOn snd (keywordAt TKDecide "DECIDE" ann <> nameWord))
    ]
  (severalClauses, nameWord) = case view annPmMatrix ann of
    Just m ->
      ( length m.clauses >= 2
      , [ ("name", (fromSrcRange r).start) | c <- take 1 m.clauses, Just r <- [c.headRange] ]
      )
    Nothing -> (False, [ ("name", sp.start) | Just sp <- [nodeSpan appForm] ])

-- | Attach what is written inside a definition to its parts. Two things keep a
-- mark from a definition it was not written for (legalese/l4-ide#1747):
--
-- * what stands before the definition and is not its own by now is too far to
--   its right ('attachLeadingDesc', 'isAbove'). It is dropped, with a
--   warning, and goes neither to a part of this definition nor to one further
--   down that is indented more. Only the words of an input on the same line
--   are kept, exactly above it, for a @GIVEN@ with its inputs far to its
--   right; and
--
-- * what none of them has taken by the end is dropped, with a warning
--   ('dropUnclaimed'): an @\@export@ between the @GIVETH@ and the @DECIDE@,
--   say. It would otherwise be the next definition's, which takes every mark
--   written before it, so that a rule nobody marked was
--   published under the words for the rule above it.
--
-- The words are those the definition opens with, each with its place.
insideDefinition :: (HasSrcRange a, HasName h) => DefinitionKind -> a -> h -> [SrcPos] -> [(Text, SrcPos)] -> State DescS b -> State DescS b
insideDefinition defKind node named inputs openingWords act =
  case nodeSpan node of
    Nothing -> act
    Just whole -> do
      places <- gets (.places)
      let directlyAbove, forAnInput :: DescWithSpan -> Bool
          directlyAbove w = isAboveLine places whole.start.line w && (Map.lookup w.range.start places >>= (.next)) == Just whole.start
          forAnInput w = directlyAbove w && isAboveAnInput places whole.start.line inputs w
      dropWhere
        (\ w -> place (if directlyAbove w then TooFarRight else FarAbove))
        (\ w -> w.range.start < whole.start && not (forAnInput w))
      r <- act
      dropUnclaimed (place . spotOf whole) whole
      pure r
 where
  ws = List.sortOn snd openingWords

  place :: DescSpot -> UnusedDescPlace
  place spot = InDefinition defKind (getName named) spot home

  -- In a run of definitions without a GIVEN each may be a rule of its own
  -- ('L4.TypeCheck.separateOverloads'), and then the first line is its own.
  home = case ws of
    ("first clause", _) : _ -> "first line"
    (w, _) : _ -> w
    [] -> "name"

  spotOf :: SrcSpan -> DescWithSpan -> DescSpot
  spotOf whole w
    | w.range.start > whole.end = AtTheEnd
    | (earlier, (later, _) : _) <- List.span ((< w.range.start) . snd) ws
    , (opening, _) : _ <- reverse earlier = Between opening later
    | otherwise = Within

-- | Where the inputs of a signature are.
signatureInputs :: TypeSig n -> [SrcPos]
signatureInputs (MkTypeSig _ given _) = inputStarts given

inputStarts :: GivenSig n -> [SrcPos]
inputStarts (MkGivenSig _ inputs) = mapMaybe (fmap (.start) . nodeSpan) inputs

-- | Whether a mark can be an input's that begins on this line after other
-- words: it stands exactly above it, and is not for a rule.
isAboveAnInput :: Map.Map SrcPos MarkPlace -> Int -> [SrcPos] -> DescWithSpan -> Bool
isAboveAnInput places line inputs w =
  isAboveLine places line w
    && not (isForARule w.payload)
    && any (\ i -> i.line == line && i.column == w.range.start.column) inputs

-- | The @GIVEN@ and the @GIVETH@ (or @GIVES@) of a signature, with where each is.
signatureWords :: TypeSig n -> [(Text, SrcPos)]
signatureWords (MkTypeSig _ (MkGivenSig given _) giveth) =
  keywordAt TKGiven "GIVEN" given <> foldMap outputWord giveth
 where
  outputWord (MkGivethSig ann _) = keywordAt TKGiveth "GIVETH" ann <> keywordAt TKGives "GIVES" ann

-- | Where a keyword of a node's own is, under the word a message calls it by:
-- none when the node has no such keyword.
keywordAt :: TKeywords -> Text -> Anno -> [(Text, SrcPos)]
keywordAt keyword called ann =
  take 1 [ (called, t.range.start) | AnnoCsn _ c <- ann.payload, t <- c.payload.tokens, computedPayload t == TKeywords keyword ]

-- | Attach to the parts of a node only what is written from the first place on
-- and before the second. The rest is left for what comes after the node, or to
-- be dropped where it stands.
writtenBetween :: Maybe SrcPos -> Maybe SrcPos -> State DescS a -> State DescS a
writtenBetween from upTo = attachOnly \ w ->
  maybe True (w.range.start >=) from && maybe True (w.range.start <) upTo

-- | Attach to the parts of a node only the annotations that pass the test.
attachOnly :: (DescWithSpan -> Bool) -> State DescS a -> State DescS a
attachOnly test act = do
  elsewhere <- takeMatchingDescs (not . test)
  r <- act
  unless (null elsewhere) $
    modify' \ s -> s{descs = List.sortOn (.range.start) (elsewhere <> s.descs)}
  pure r

-- | Attach to a node and its parts with only the annotations up to its last line
-- in hand. Nothing further down can be for it, and without this each input and
-- field of a long file would go through every annotation below it.
upToLastLine :: Maybe SrcSpan -> State DescS a -> State DescS a
upToLastLine Nothing act = act
upToLastLine (Just node) act = do
  s <- get
  let (here, further) = List.span (\ w -> w.range.start.line <= node.end.line) s.descs
  put s{descs = here}
  r <- act
  modify' \ after -> after{descs = after.descs <> further}
  pure r

-- | Attach to each input or field of a list in source order. Where the next one
-- begins on the last line of this one, what stands exactly above it is its own.
itemsInTurn :: (HasSrcRange a, HasDesc a) => [a] -> State DescS [a]
itemsInTurn xs = for (zip xs (drop 1 (map nodeSpan xs) <> [Nothing])) \ (x, next) ->
  upToLastLine (nodeSpan x) case (nodeSpan x, next) of
    (Just this, Just after) | after.start.line == this.end.line -> do
      places <- gets (.places)
      attachOnly (\ w -> not (isAboveLine places after.start.line w && w.range.start.column == after.start.column)) (addDesc x)
    _ -> addDesc x

-- | Attach to each definition of a list in source order. Two can stand on one
-- line, with a @;@ between them, and then the first one leaves what is written
-- from the second one on, and, where both begin on that line, what stands
-- above the second one.
inTurn :: (HasSrcRange a, HasDesc a) => [a] -> State DescS [a]
inTurn ds = for (zip ds (drop 1 (map nodeSpan ds) <> [Nothing])) \ (d, next) ->
  upToLastLine (nodeSpan d) case (nodeSpan d, next) of
    (Just this, Just after) | after.start.line == this.end.line ->
      let aboveTheSecond :: DescWithSpan -> Bool
          aboveTheSecond w =
            this.start.line == after.start.line && w.range.start.line < this.start.line && w.range.start.column >= after.start.column
      in attachOnly (\ w -> w.range.start < after.start && not (aboveTheSecond w)) (addDesc d)
    _ -> addDesc d

-- | Drop what is left inside a node, or after it on its last line, and warn at
-- each.
dropUnclaimed :: (DescWithSpan -> UnusedDescPlace) -> SrcSpan -> State DescS ()
dropUnclaimed placeOf node =
  dropWhere placeOf \ w ->
    node.start <= w.range.start && (w.range.end <= node.end || w.range.start.line == node.end.line)

-- | Of what is written before a definition at the top level, keep only what is
-- directly above it: on a line of its own, where the next line of code is the
-- one the definition begins on. So a rule is published only if it is the next
-- thing after the mark, whatever was left over further up
-- ('AnnotationPlacementSpec'). The other places drop what nothing took there to
-- say where it is; this one is what the rule above rests on.
onlyDirectlyAbove :: (HasSrcRange a, HasName h) => a -> h -> State DescS ()
onlyDirectlyAbove node named = for_ (nodeSpan node) \ whole -> do
  places <- gets (.places)
  dropWhere (const (NotDirectlyAbove (getName named))) \ w ->
    w.range.start < whole.start && not (isAboveLine places whole.start.line w)

-- | Drop what is written above something that takes no annotation.
dropAbove :: Text -> Maybe SrcSpan -> State DescS ()
dropAbove what sp = for_ sp \ s -> dropWhere (const (Above what)) ((< s.start) . (.range.start))

-- | Drop what passes the test, and warn at each.
dropWhere :: (DescWithSpan -> UnusedDescPlace) -> (DescWithSpan -> Bool) -> State DescS ()
dropWhere placeOf test = do
  unused <- takeMatchingDescs test
  items <- gets (.rightOfItem)
  for_ unused \ w ->
    addDescWarning (DescUnused w (maybe (placeOf w) (uncurry RightOfItem) (Map.lookup w.range.start items)))

-- | In a group of clauses, the @\@desc@s and @\@export@s written between the
-- clause above and a later clause belong to that clause ('PmMatrixClause'
-- @clauseDescs@): a run of bare names may be overloads, each with its own
-- annotations ('L4.TypeCheck.separateOverloads'), and a group that stays a
-- group warns about each ('L4.TypeCheck.checkClauseMatrix'). Those above the
-- first clause's head are not taken here: they are the group's own, read as
-- a plain definition's are.
claimLaterClauseDescs :: Anno -> State DescS Anno
claimLaterClauseDescs ann = case view annPmMatrix ann of
  Just m | length m.clauses >= 2 -> do
    later <- for (zip m.clauses (drop 1 m.clauses)) \ (prev, cl) ->
      case betweenClauses prev cl of
        Just between -> do
          matches <- takeMatchingDescs between
          pure (MkPmMatrixClause cl.headRange cl.patterns cl.clauseHead cl.clauseAka (map (.payload) matches) cl.clauseNlgs cl.bodyRange)
        Nothing -> pure cl
    pure (setPmMatrix (MkPmMatrix m.scrutinees m.synthesizedScrutinees (take 1 m.clauses <> later) m.catchAll) ann)
  _ -> pure ann

instance HasName n => HasDesc (Assume n) where
  addDesc asm@(MkAssume ann tySig appForm mType mTypically) = do
    ann' <- attachLeadingDesc asm ann
    insideDefinition Assumption asm appForm (signatureInputs tySig) (signatureWords tySig <> keywordAt TKAssume "ASSUME" ann) do
      tySig' <- addDesc tySig
      app' <- addDesc appForm
      mType' <- traverse addDesc mType
      mTypically' <- traverse addDesc mTypically
      pure $ MkAssume ann' tySig' app' mType' mTypically'

instance HasName n => HasDesc (Directive n) where
  addDesc = \ case
    LazyEval ann e -> LazyEval ann <$> addDesc e
    LazyEvalTrace ann e -> LazyEvalTrace ann <$> addDesc e
    Check ann e -> Check ann <$> addDesc e
    Contract ann e t evs -> Contract ann <$> addDesc e <*> addDesc t <*> traverse addDesc evs
    Assert ann e -> Assert ann <$> addDesc e
    AssertRefused ann e mmsg -> AssertRefused ann <$> addDesc e <*> traverse addDesc mmsg

instance HasDesc (Import n) where
  addDesc a = pure a

instance HasName n => HasDesc (TypeSig n) where
  addDesc (MkTypeSig ann given giveth) =
    MkTypeSig ann <$> addDesc given <*> traverse addDesc giveth

instance HasName n => HasDesc (GivenSig n) where
  addDesc (MkGivenSig ann names) =
    MkGivenSig ann <$> itemsInTurn names

instance HasName n => HasDesc (OptionallyTypedName n) where
  addDesc name@(MkOptionallyTypedName ann n mType mTypically) = do
    mType' <- traverse addDesc mType
    mTypically' <- traverse addDesc mTypically
    ann' <- attachAtItem "input" False n name ann
    pure $ MkOptionallyTypedName ann' n mType' mTypically'

instance HasDesc (GivethSig n) where
  addDesc (MkGivethSig ann ty) = do
    ty' <- addDesc ty
    pure $ MkGivethSig ann ty'

instance HasName n => HasDesc (TypeDecl n) where
  addDesc = \ case
    RecordDecl ann mcon names ->
      RecordDecl ann mcon <$> itemsInTurn names
    EnumDecl ann cons ->
      EnumDecl ann <$> traverse addDesc cons
    SynonymDecl ann ty ->
      SynonymDecl ann <$> addDesc ty
    OpaqueDecl ann ->
      pure (OpaqueDecl ann)

instance HasName n => HasDesc (ConDecl n) where
  addDesc con@(MkConDecl ann name names) =
    -- A value of a type takes no mark, and one above it is not its first field's.
    MkConDecl ann name <$> writtenBetween ((.start) <$> nodeSpan con) Nothing (itemsInTurn names)

instance HasName n => HasDesc (TypedName n) where
  addDesc name@(MkTypedName ann n ty mTypically mExpr) = do
    ty' <- addDesc ty
    mTypically' <- traverse addDesc mTypically
    -- A computed field becomes a rule, and an @export at it publishes that.
    ann' <- attachAtItem "field" (isJust mExpr) n name ann
    pure $ MkTypedName ann' n ty' mTypically' mExpr

instance HasDesc (Type' n) where
  addDesc = pure

instance HasDesc (AppForm n) where
  addDesc (MkAppForm ann name args maka) =
    MkAppForm ann name args <$> traverse addDesc maka

instance HasDesc (Aka n) where
  addDesc (MkAka ann names) = pure (MkAka ann names)

-- | Expressions carry no description of their own, but a @WHERE@\/@LET@ layer
-- carries /declarations/, and a declaration is exactly the thing a @\@desc@
-- describes. Before this descent a @\@desc@ written above a @WHERE@ binding was
-- silently dropped — the ref pass already descended here ('addRef' below has
-- 'LocalDecl' cases), the desc pass did not — so the binding's own gloss was
-- unreachable to every consumer. The docassemble backend's @auto terms:@
-- glossary is the first of those consumers.
--
-- The descent is /structural and exhaustive/, mirroring 'HasRef' @(Expr n)@,
-- and always in source order — a @WHERE@\'s body precedes its declarations, a
-- @LET@\'s declarations precede its body (but for the @LET@ a group of clauses
-- is lowered to, 'bindsLaterClauses') — so a desc is always claimed by the
-- nearest following declaration, exactly as at top level, and only if it is
-- written after the @WHERE@ or the @LET@ ('writtenBetween'). Exhaustiveness is the
-- point, and it is enforced by @-Wincomplete-patterns@: the first version of
-- this instance handled only @Where@ and @LetIn@ at the top of a body and ended
-- @other -> pure other@, so a @LET@ nested inside (say) an @IF@ arm still
-- dropped its binding's @desc@ silently, with @l4 check@ reporting success.
--
-- No node below an 'Expr' calls 'attachLeadingDesc' except the declarations
-- reached through 'LocalDecl', so this recursion consumes nothing it did not
-- consume before; the only behaviour it changes is that a desc written above a
-- nested binding now reaches that binding.
instance HasName n => HasDesc (Expr n) where
  addDesc = \ case
    And        ann e1 e2 -> And        ann <$> addDesc e1 <*> addDesc e2
    Or         ann e1 e2 -> Or         ann <$> addDesc e1 <*> addDesc e2
    RAnd       ann e1 e2 -> RAnd       ann <$> addDesc e1 <*> addDesc e2
    ROr        ann e1 e2 -> ROr        ann <$> addDesc e1 <*> addDesc e2
    Implies    ann e1 e2 -> Implies    ann <$> addDesc e1 <*> addDesc e2
    Equals     ann e1 e2 -> Equals     ann <$> addDesc e1 <*> addDesc e2
    Plus       ann e1 e2 -> Plus       ann <$> addDesc e1 <*> addDesc e2
    Minus      ann e1 e2 -> Minus      ann <$> addDesc e1 <*> addDesc e2
    Times      ann e1 e2 -> Times      ann <$> addDesc e1 <*> addDesc e2
    DividedBy  ann e1 e2 -> DividedBy  ann <$> addDesc e1 <*> addDesc e2
    Modulo     ann e1 e2 -> Modulo     ann <$> addDesc e1 <*> addDesc e2
    Cons       ann e1 e2 -> Cons       ann <$> addDesc e1 <*> addDesc e2
    Leq        ann e1 e2 -> Leq        ann <$> addDesc e1 <*> addDesc e2
    Geq        ann e1 e2 -> Geq        ann <$> addDesc e1 <*> addDesc e2
    Lt         ann e1 e2 -> Lt         ann <$> addDesc e1 <*> addDesc e2
    Gt         ann e1 e2 -> Gt         ann <$> addDesc e1 <*> addDesc e2
    Not        ann e     -> Not        ann <$> addDesc e
    Proj       ann e n   -> (\e' -> Proj ann e' n) <$> addDesc e
    Lam        ann sig b -> Lam        ann sig <$> addDesc b
    App        ann n es  -> App        ann n <$> traverse addDesc es
    AppNamed   ann n es o -> (\es' -> AppNamed ann n es' o) <$> traverse addDesc es
    Update     ann e es target -> (\ e' es' -> Update ann e' es' target) <$> addDesc e <*> traverse addDesc es
    Phrase     ann es    -> Phrase     ann <$> traverse addDesc es
    IfThenElse ann c t e -> IfThenElse ann <$> addDesc c <*> addDesc t <*> addDesc e
    MultiWayIf ann gs e  -> MultiWayIf ann <$> traverse addDesc gs <*> addDesc e
    Regulative ann d     -> Regulative ann <$> addDesc d
    Ended      ann ends part next -> Ended ann <$> traverse addDesc ends <*> addDesc part <*> traverse addDesc next
    Consider   ann e bs  -> Consider   ann <$> addDesc e <*> traverse addDesc bs
    Lit        ann lit   -> pure (Lit ann lit)
    Percent    ann e     -> Percent    ann <$> addDesc e
    List       ann es    -> List       ann <$> traverse addDesc es
    Where      ann b ds  -> Where      ann <$> addDesc b <*> locals TKWhere ann ds
    LetIn      ann ds b
      | bindsLaterClauses ds -> (\ b' ds' -> LetIn ann ds' b') <$> addDesc b <*> traverse addDesc ds
      | otherwise -> LetIn ann <$> locals TKLet ann ds <*> addDesc b
    Event      ann e     -> Event      ann <$> addDesc e
    Fetch      ann e     -> Fetch      ann <$> addDesc e
    Env        ann e     -> Env        ann <$> addDesc e
    Post       ann u h b -> Post       ann <$> addDesc u <*> addDesc h <*> addDesc b
    Record     ann mp c v off mh ->
      Record ann <$> traverse addDesc mp <*> addDesc c <*> addDesc v
             <*> pure off <*> traverse addDesc mh
    ReadCell   ann mp off mode c ->
      (\mp' c' -> ReadCell ann mp' off mode c')
        <$> traverse addDesc mp <*> addDesc c
    ReadNorm   ann w mk mp m con n b asOf ->
      (\mp' asOf' -> ReadNorm ann w mk mp' m con n b asOf')
        <$> traverse addDesc mp <*> traverse addDesc asOf
    Concat     ann es    -> Concat     ann <$> traverse addDesc es
    AsString   ann e     -> AsString   ann <$> addDesc e
    Breach     ann mp mr -> Breach     ann <$> traverse addDesc mp <*> traverse addDesc mr
    Refuse     ann msg   -> Refuse     ann <$> addDesc msg
    Inert      ann t c   -> pure (Inert ann t c)
    Lifecycle  ann p     -> pure (Lifecycle ann p)
   where
    -- The definitions of a WHERE or a LET take nothing written before that
    -- word, nor, for a LET, after its IN. But where the first definition stands
    -- on the word's own line (@LET x BE 3@, @THEN LET x BE 3@), what is on the
    -- lines directly above that line is that definition's.
    locals opening ann ds = do
      places <- gets (.places)
      let word = place opening ann
          onWordsLine = isJust word && fmap (.line) word == fmap (.start.line) (nodeSpan =<< listToMaybe ds)
          directlyAbove, beforeIn :: DescWithSpan -> Bool
          directlyAbove w = onWordsLine && any (\ p -> isAboveLine places p.line w) word
          beforeIn w = maybe True (w.range.start <) (place TKIn ann)
      attachOnly (\ w -> beforeIn w && (maybe True (w.range.start >=) word || directlyAbove w)) (inTurn ds)
    place keyword ann = snd <$> listToMaybe (keywordAt keyword "" ann)

instance HasName n => HasDesc (GuardedExpr n) where
  addDesc (MkGuardedExpr ann g r) = MkGuardedExpr ann <$> addDesc g <*> addDesc r

instance HasName n => HasDesc (Branch n) where
  addDesc (MkBranch ann lhs e) = MkBranch ann <$> addDesc lhs <*> addDesc e

instance HasName n => HasDesc (BranchLhs n) where
  addDesc = \ case
    When      ann p -> When ann <$> addDesc p
    Otherwise ann   -> pure (Otherwise ann)

instance HasName n => HasDesc (Pattern n) where
  addDesc = \ case
    PatVar  ann n     -> pure (PatVar ann n)
    PatApp  ann n ps  -> PatApp ann n <$> traverse addDesc ps
    PatCons ann h t   -> PatCons ann <$> addDesc h <*> addDesc t
    PatExpr ann e     -> PatExpr ann <$> addDesc e
    PatLit  ann lit   -> pure (PatLit ann lit)

instance HasName n => HasDesc (NamedExpr n) where
  addDesc (MkNamedExpr ann n e) = MkNamedExpr ann n <$> addDesc e

instance HasName n => HasDesc (Deonton n) where
  addDesc (MkDeonton ann subj act opens due mUntil mjoin hence lest) =
    MkDeonton ann
      <$> addDesc subj
      <*> addDesc act
      <*> traverse addDesc opens
      <*> traverse addDesc due
      <*> traverse addDesc mUntil
      <*> traverse addDesc mjoin
      <*> traverse addDesc hence
      <*> traverse addDesc lest

instance HasName n => HasDesc (Join n) where
  addDesc = \ case
    JoinOnce ann th due -> JoinOnce ann th <$> traverse addDesc due
    JoinUpon ann ue due -> JoinUpon ann ue <$> traverse addDesc due

instance HasName n => HasDesc (Deadline n) where
  addDesc = \ case
    MkDeadline ann d ma -> MkDeadline ann <$> addDesc d <*> traverse addDesc ma
    MkBefore ann e      -> MkBefore ann <$> addDesc e

instance HasName n => HasDesc (Opening n) where
  addDesc (MkOpening ann d ma) = MkOpening ann <$> addDesc d <*> traverse addDesc ma

instance HasName n => HasDesc (Ending n) where
  addDesc = \ case
    EndsUpon ann acts next -> EndsUpon ann <$> traverse addDesc acts <*> traverse addDesc next
    EndsOnDay ann day notice back next -> EndsOnDay ann <$> addDesc day <*> traverse addDesc notice <*> traverse addDesc back <*> traverse addDesc next

instance HasName n => HasDesc (EndingAct n) where
  addDesc (MkEndingAct ann who act opens due) =
    MkEndingAct ann <$> addDesc who <*> addDesc act <*> traverse addDesc opens <*> traverse addDesc due

instance HasName n => HasDesc (LastDay n) where
  addDesc = \ case
    OnDay ann e       -> OnDay ann <$> addDesc e
    AfterLength ann e -> AfterLength ann <$> addDesc e

instance HasName n => HasDesc (EndingActor n) where
  addDesc = \ case
    OneParty ann e -> OneParty ann <$> addDesc e
    AnyParty ann   -> pure (AnyParty ann)

instance HasName n => HasDesc (Filter n) where
  addDesc (Who ann e)   = Who ann <$> addDesc e
  addDesc (Whose ann e) = Whose ann <$> addDesc e

instance HasName n => HasDesc (Anchor n) where
  addDesc = \ case
    AnchorAt ann e -> AnchorAt ann <$> addDesc e
    a              -> pure a

instance HasName n => HasDesc (Subject n) where
  addDesc = \ case
    Party ann party -> Party ann <$> addDesc party
    -- The cast and the bound variable are names, which carry no @desc.
    Every ann mCast v mRoll mFilter ->
      Every ann mCast v <$> traverse addDesc mRoll <*> traverse addDesc mFilter

instance HasName n => HasDesc (RAction n) where
  addDesc (MkAction ann modal act provided) =
    MkAction ann modal <$> addDesc act <*> traverse addDesc provided

instance HasName n => HasDesc (Event n) where
  addDesc (MkEvent ann party act timestamp atFirst) =
    (\party' act' timestamp' -> MkEvent ann party' act' timestamp' atFirst)
      <$> addDesc party <*> addDesc act <*> addDesc timestamp

instance HasName n => HasDesc (LocalDecl n) where
  addDesc = \ case
    LocalDecide ann decide -> LocalDecide ann <$> addDescDecide LocalRule decide
    LocalAssume ann assume -> LocalAssume ann <$> addDesc assume

takeMatchingDescs :: (DescWithSpan -> Bool) -> State DescS [DescWithSpan]
takeMatchingDescs predicate = do
  s <- get
  let (matches, rest) = List.partition predicate s.descs
  put s{descs = rest}
  pure matches

attachLeadingDesc :: (HasSrcRange a) => a -> Anno -> State DescS Anno
attachLeadingDesc node ann =
  case nodeSpan node of
    Nothing -> pure ann
    Just nodeRange -> do
      places <- gets (.places)
      matches <- takeMatchingDescs (isAbove places nodeRange)
      pure $ maybe ann (\d -> setDesc d.payload ann) (pickLeadingDesc matches)

-- | Give an input or a field what is directly above it, or at the end of its
-- last line. An @\@export@ or a @\@nonexhaustive@ is for a rule and does not
-- describe one: it is dropped, unless the item becomes a rule.
--
-- What stands inside the item is nobody's. It is dropped here, since it can be
-- on the line above the next item's, where that one would take it.
attachAtItem :: (HasSrcRange a, HasName n) => Text -> Bool -> n -> a -> Anno -> State DescS Anno
attachAtItem called becomesARule name node ann =
  case nodeSpan node of
    Nothing -> pure ann
    Just nodeRange -> do
      places <- gets (.places)
      let above = isAbove places nodeRange
          beside = isBeside places nodeRange
          item = (called, getName name)
          indentedMore w = isAboveLine places nodeRange.start.line w && w.range.start.column > nodeRange.start.column && (becomesARule || not (isForARule w.payload))
      unless becomesARule $
        dropWhere (const (uncurry AtItem item)) \ w -> (above w || beside w) && isForARule w.payload
      leadingMatches <- takeMatchingDescs above
      inlineMatches <- takeMatchingDescs beside
      dropWhere (const (uncurry InsideItem item)) (isInside places nodeRange)
      -- of several items on the line, the last one that begins further left is named
      modify' \ s -> s{rightOfItem = Map.union (Map.fromList [ (w.range.start, item) | w <- s.descs, indentedMore w ]) s.rightOfItem}
      let mLeading = lastMaybe leadingMatches
          mInline = lastMaybe inlineMatches
      case (mLeading, mInline) of
        (Nothing, Nothing) -> pure ann
        (Just d, Nothing) -> pure $ setDesc d.payload ann
        (Nothing, Just d) -> pure $ setDesc d.payload ann
        (Just leadingD, Just inlineD) -> do
          addDescWarning $ DescDuplicatePreferInline leadingD inlineD
          pure $ setDesc inlineD.payload ann

-- | Choose which leading desc to attach to a node when there are multiple
-- candidates. Prefers the latest match that carries an @export\/@default
-- keyword so the export marker is still detected when @desc lines sit
-- between the @export annotation and the function definition.
-- Falls back to the latest match (closest to the node) otherwise.
pickLeadingDesc :: [DescWithSpan] -> Maybe DescWithSpan
pickLeadingDesc matches =
  case lastMaybe (filter (descIsExportMarked . (.payload)) matches) of
    Just d  -> Just d
    Nothing -> lastMaybe matches

-- | 'pickLeadingDesc' for descs already taken, in source order: the one a
-- definition keeps when several are written above it.
pickDesc :: [Desc] -> Maybe Desc
pickDesc ds =
  case lastMaybe (filter descIsExportMarked ds) of
    Just d  -> Just d
    Nothing -> lastMaybe ds

-- | True if a Desc's text begins with the @export, @default or @nonexhaustive
-- keyword, mirroring how 'L4.Export.parseDescText' consumes the leading
-- tokens.
descIsExportMarked :: Desc -> Bool
descIsExportMarked d =
  let token = Text.toLower (Text.takeWhile (not . isSpace) (Text.stripStart (getDesc d)))
  in token == "export" || token == "default" || token == "nonexhaustive"

addDescWarning :: DescWarning -> State DescS ()
addDescWarning w = modify' $ \s -> s{descWarnings = w : s.descWarnings}

nodeSpan :: (HasSrcRange a) => a -> Maybe SrcSpan
nodeSpan = fmap fromSrcRange . rangeOf

-- | Whether what is written before a rule, a type, an input or a field is its
-- own: the one answer to that for all of them.
--
-- On a line of its own, a mark is for what begins on the next line of code, if
-- it begins no further right than that line. One that is indented more was
-- written for the line above it: of some 44,700 marks on lines of their own in
-- legalese\/commons (2027-01-02), 550 were indented more, and all of them were. A
-- second definition or input on the line is meant where the mark stands exactly
-- above it.
--
-- At the end of a line of code, a mark is for what ends on that line
-- ('isBeside'). Only after the word that opens a list and takes no annotation
-- itself (@WHERE \@desc …@, @GIVEN \@desc …@) is it for what follows. After
-- @DECLARE Parcel HAS@ it is most likely about the type, and so nobody's.
isAbove :: Map.Map SrcPos MarkPlace -> SrcSpan -> DescWithSpan -> Bool
isAbove places node w = case Map.lookup w.range.start places of
  Just place
    | not place.ownLine -> place.opened && place.next == Just node.start
    | Just after <- place.next ->
        after.line == node.start.line
          && (w.range.start.column <= after.column || w.range.start.column == node.start.column)
  _ -> False

-- | Whether a mark is on a line of its own, and this is the next line of code.
isAboveLine :: Map.Map SrcPos MarkPlace -> Int -> DescWithSpan -> Bool
isAboveLine places line w = case Map.lookup w.range.start places of
  Just place -> place.ownLine && fmap (.line) place.next == Just line
  Nothing -> False

-- | Whether a mark stands at the end of an input or a field: after its last
-- word, on the same line, with no other word between them.
isBeside :: Map.Map SrcPos MarkPlace -> SrcSpan -> DescWithSpan -> Bool
isBeside places node w = case Map.lookup w.range.start places of
  Just place | not place.ownLine, Just before <- place.wordBefore ->
    node.start <= before && before < node.end && maybe True (node.end <=) place.wordAfter
  _ -> False

-- | Whether a mark stands between two words of an input or a field. Its range
-- can end with the comma after it, and what stands before that comma on a line
-- of its own is not inside it.
isInside :: Map.Map SrcPos MarkPlace -> SrcSpan -> DescWithSpan -> Bool
isInside places node w = case Map.lookup w.range.start places of
  Just place | Just before <- place.wordBefore, Just after <- place.wordAfter ->
    node.start <= before && after < node.end
  _ -> False

-- | Whether a mark is an @\@export@ or a @\@nonexhaustive@, as written:
-- @\@desc export duty@ is not.
isForARule :: Desc -> Bool
isForARule (MkDesc ann _) =
  or [ True | AnnoCsn _ c <- ann.payload, t <- c.payload.tokens, TAnnotations a <- [computedPayload t], isRuleMark a ]
 where
  isRuleMark = \ case
    TExport _ -> True
    TNonexhaustive _ -> True
    _ -> False

lastMaybe :: [a] -> Maybe a
lastMaybe [] = Nothing
lastMaybe xs = Just (last xs)

-- ----------------------------------------------------------------------------
-- Fixity attachment (mirrors the Desc pass)
-- ----------------------------------------------------------------------------

type FixityWithSpan = WithSpan Fixity

data FixityWarning
  = FixityMissingLocation Fixity
    -- ^ A fixity annotation had no source range. Internal error.
  | FixityMisplaced FixityWithSpan
    -- ^ A fixity annotation was not on the line directly above a binary
    -- operator definition: it sat above a directive, import, type
    -- declaration or section, inline on a parameter, inside a WHERE body, or
    -- was superseded by a later annotation on the same definition. Ignored.
  deriving stock (Show, Eq, Generic)
  deriving anyclass (SOP.Generic)

data FixityS = FixityS
  { fixities :: ![FixityWithSpan]
  , fixityWarnings :: ![FixityWarning]
  }
  deriving stock (Generic, Eq, Show)
  deriving anyclass (SOP.Generic)

addFixityCommentsToAst :: HasFixity a => [Fixity] -> a -> (a, FixityS)
addFixityCommentsToAst fixities ast =
  let
    (withSpan, missing) = preprocessFixities fixities
    initialS =
      FixityS
        { fixities = List.sortOn (.range.start) withSpan
        , fixityWarnings = fmap FixityMissingLocation missing
        }
    (ast', s) = runState (addFixity ast) initialS
  in
    -- Any annotation still unclaimed after the whole module was walked (e.g.
    -- a trailing annotation with no following definition) is misplaced too.
    ( ast'
    , s { fixities = []
        , fixityWarnings = fmap FixityMisplaced s.fixities <> s.fixityWarnings
        }
    )

preprocessFixities :: [Fixity] -> ([FixityWithSpan], [Fixity])
preprocessFixities = foldl' go ([], [])
 where
  go (located, missing) fx =
    case rangeOf fx of
      Nothing -> (located, fx : missing)
      Just r -> (WithSpan (fromSrcRange r) fx : located, missing)

addFixityWarning :: FixityWarning -> State FixityS ()
addFixityWarning w = modify' $ \s -> s{fixityWarnings = w : s.fixityWarnings}

-- | Bridge a fixity-attachment warning into the shared parser warning
-- channel (rendered by 'L4.Rules').
renderFixityWarning :: FixityWarning -> Warning
renderFixityWarning = \ case
  FixityMissingLocation fx -> FixityAnnotationNoLocation fx
  FixityMisplaced fxs      -> FixityAnnotationMisplaced fxs

class HasFixity a where
  addFixity :: a -> State FixityS a

instance HasFixity (Module n) where
  addFixity (MkModule uri ann sect) =
    MkModule uri ann <$> addFixity sect

instance HasFixity (Section n) where
  -- A section only sequences its declarations; each leaf construct below
  -- claims the annotations that precede it. A fixity above a section header
  -- therefore becomes the leading annotation of the section's first
  -- declaration — the nearest following construct.
  -- The section's own GIVEN is deliberately NOT traversed: only DECIDE and
  -- ASSUME can define an operator, so a fixity annotation between a heading and
  -- its section GIVEN still belongs to the first declaration below it.
  addFixity (MkSection ann lbl maka mgiven decls) = do
    decls' <- traverse addFixity decls
    pure $ MkSection ann lbl maka mgiven decls'

instance HasFixity (TopDecl n) where
  -- Only DECIDE/ASSUME can define a binary operator, so only they honor a
  -- leading fixity annotation. Every other top-level construct still CLAIMS
  -- (and reports) any fixity annotation stranded on it, so that a stray
  -- annotation cannot leak past it to a later, unrelated definition.
  -- Processing runs in document order, which bounds a Decide's leading
  -- annotation to genuine adjacency: any intervening construct claims first.
  addFixity = \ case
    Declare ann decl  -> do rejectFixityAround decl; pure (Declare ann decl)
    Decide ann dec    -> Decide ann <$> honorDecideFixity dec
    Assume ann asm    -> Assume ann <$> honorAssumeFixity asm
    Directive ann dir -> do rejectFixityAround dir; pure (Directive ann dir)
    Import ann imp    -> do rejectFixityAround imp; pure (Import ann imp)
    Section ann sect  -> Section ann <$> addFixity sect
    Timezone ann e    -> do rejectFixityAround e; pure (Timezone ann e)

honorDecideFixity :: Decide n -> State FixityS (Decide n)
honorDecideFixity dec@(MkDecide ann tySig appForm expr) = do
  ann' <- honorLeadingFixity dec ann
  pure (MkDecide ann' tySig appForm expr)

honorAssumeFixity :: Assume n -> State FixityS (Assume n)
honorAssumeFixity asm@(MkAssume ann tySig appForm mType mTypically) = do
  ann' <- honorLeadingFixity asm ann
  pure (MkAssume ann' tySig appForm mType mTypically)

takeMatchingFixities :: (FixityWithSpan -> Bool) -> State FixityS [FixityWithSpan]
takeMatchingFixities predicate = do
  s <- get
  let (matches, rest) = List.partition predicate s.fixities
  put s{fixities = rest}
  pure matches

-- | Claim every not-yet-attached fixity annotation positioned before this
-- construct ends, split into those preceding its start (@leading@) and those
-- falling inside it (@interior@ — inline on a parameter, or within a WHERE
-- body). Because processing runs in document order and each construct removes
-- what it claims, a construct only ever sees annotations since the previous
-- construct.
claimFixitiesAround :: HasSrcRange a => a -> State FixityS ([FixityWithSpan], [FixityWithSpan])
claimFixitiesAround node =
  case nodeSpan node of
    Nothing -> pure ([], [])
    Just r -> do
      claimed <- takeMatchingFixities (\fx -> posLt fx.range.start r.end)
      pure (List.partition (\fx -> posLe fx.range.end r.start) claimed)

-- | Attach the closest leading fixity annotation to a binary-operator
-- candidate's 'Anno' (the typechecker validates that it really is a binary
-- operator, see 'L4.TypeCheck.applyFixityAnnotation'). A superseded stacked
-- annotation, or any annotation sitting inside the definition, is reported as
-- misplaced and dropped.
honorLeadingFixity :: HasSrcRange a => a -> Anno -> State FixityS Anno
honorLeadingFixity node ann = do
  (leading, interior) <- claimFixitiesAround node
  case reverse leading of
    closest : superseded -> do
      warnMisplaced (superseded <> interior)
      pure (setFixity closest.payload ann)
    [] -> do
      warnMisplaced interior
      pure ann

-- | Claim and report every fixity annotation preceding or inside a construct
-- that cannot carry fixity (a directive, import, DECLARE, or timezone).
rejectFixityAround :: HasSrcRange a => a -> State FixityS ()
rejectFixityAround node = do
  (leading, interior) <- claimFixitiesAround node
  warnMisplaced (leading <> interior)

warnMisplaced :: [FixityWithSpan] -> State FixityS ()
warnMisplaced = mapM_ (addFixityWarning . FixityMisplaced)

posLt :: SrcPos -> SrcPos -> Bool
posLt a b = a.line < b.line || (a.line == b.line && a.column < b.column)

posLe :: SrcPos -> SrcPos -> Bool
posLe a b = a.line < b.line || (a.line == b.line && a.column <= b.column)

-- ----------------------------------------------------------------------------
-- Ref attachment scaffolding
-- ----------------------------------------------------------------------------

type RefWithSpan = WithSpan Ref

data RefWarning
  = RefMissingLocation Ref
    -- ^ A 'Ref' had no 'SrcRange', so we could not place it. That's a bug.
  | RefNotAttached RefWithSpan
    -- ^ A 'Ref' has no AST node after it. See 'RefUnattached'.
  | RefAfterCode RefWithSpan (Maybe Text)
    -- ^ A 'Ref' follows code on its line, and is attached to nothing. See
    -- 'RefTrailing'.
  deriving stock (Show, Eq, Generic)
  deriving anyclass (SOP.Generic)

data RefS = RefS
  { refs :: ![RefWithSpan]
    -- ^ Refs that have not yet been attached to an AST node, sorted by the
    -- position where they END. See 'takeMatchingRefs'.
  , refWarnings :: ![RefWarning]
  }
  deriving stock (Generic, Eq, Show)
  deriving anyclass (SOP.Generic)

-- | Convert a ref-attachment warning into the shared 'Warning' type so it can
-- be surfaced as a diagnostic alongside nlg warnings. This is a faithful
-- 1:1 mapping onto the dedicated @Ref*@ constructors of 'Warning'.
renderRefWarning :: RefWarning -> Warning
renderRefWarning = \ case
  RefNotAttached r     -> RefUnattached r
  RefAfterCode r code  -> RefTrailing r code
  RefMissingLocation r -> RefNoLocation r

-- | The words for a warning about where a @ref sits; 'Nothing' for any other
-- warning. What @l4 check@, @l4 run@ and the IDE print, and what
-- @doc\/reference\/syntax\/README.md@ quotes: change the one, change the other.
refWarningMessage :: Warning -> Maybe Text
refWarningMessage = \ case
  RefUnattached r   -> Just (refUnattachedMessage r.payload)
  RefTrailing r code -> Just (refTrailingMessage r.payload code)
  RefNoLocation r   -> Just (refNoLocationMessage r)
  _                 -> Nothing

refUnattachedMessage :: Ref -> Text
refUnattachedMessage r =
  "This @ref" <> quotedCitation r <> " is at the end of the file, so there is nothing after it to attach to."

refTrailingMessage :: Ref -> Maybe Text -> Text
refTrailingMessage r code =
  "This @ref" <> quotedCitation r
    <> " follows code on its line, but a @ref refers to what follows it, so this one is attached to nothing. Put it on the line above "
    <> maybe "the code it cites" (\c -> "`" <> c <> "`") code
    <> "."

refNoLocationMessage :: Ref -> Text
refNoLocationMessage r =
  "This @ref" <> quotedCitation r <> " has no source location. This might be an internal compiler error."

-- | @ (`the citation`)@, ready to follow \"This @ref\"; nothing for a @ref with no text.
quotedCitation :: Ref -> Text
quotedCitation r = case refCitation r of
  "" -> ""
  c  -> " (`" <> c <> "`)"

-- | Attach @ref annotations to the AST nodes that immediately follow them.
--
-- Unlike @nlg (which targets 'Name' nodes) or @desc (which targets top-level
-- declarations), a @ref can attach to /any/ AST node. The attachment rule is
-- \"the immediately following AST node, regardless of type\", and a node keeps
-- EVERY ref that precedes it, in source order. It used to keep one, the
-- nearest, and report each of the others as unattached, which they were not:
-- they had been outranked, and a stack of refs above a definition is how the
-- corpus writes several citations for it.
--
-- We rely on the fact that a pre-order traversal of a well-formed AST visits
-- nodes in non-decreasing start position. Therefore, the first node whose
-- start position is at or after a ref's end position is the immediately
-- following node, and it claims the ref. Refs are removed from the state as
-- soon as they are claimed, so each ref is used at most once.
--
-- Two warnings come out of this pass, both about a ref that cannot do what
-- its author meant, and a ref that draws one is attached to nothing. A ref
-- with nothing after it ('RefNotAttached') has no node to attach to. A ref
-- that follows code on its line ('RefAfterCode'; the 'TrailingRefs' say
-- which, because only the tokens know) is not offered to any node, and not to
-- the next construct either, which would make it that construct's citation;
-- the warning says to put it on the line above (ruled 2026-10-12, bench
-- "Main Wave Rulings" card R1, option A).
--
-- Like 'addNlgCommentsToAst', we merely add structured data to the ast node's
-- respective 'Anno'; the exact-print annotations are left untouched.
addRefCommentsToAst :: HasRef a => TrailingRefs -> [Ref] -> a -> (a, RefS)
addRefCommentsToAst trailing refs0 ast =
  let
    (withSpan, missing) = preprocessRefs refs0
    isTrailing r = Map.member r.range.start trailing
    -- A ref that trails code is offered to no node, so it cannot be claimed.
    initialS =
      RefS
        { refs = List.sortOn (.range.end) (filter (not . isTrailing) withSpan)
        , refWarnings = []
        }
    (ast', s') = runState (addRef ast) initialS
    afterCode =
      [ (r.range.start, RefAfterCode r code)
      | r <- withSpan
      , Just code <- [Map.lookup r.range.start trailing]
      ]
    -- Any refs that were never claimed become warnings.
    leftovers = [ (r.range.start, RefNotAttached r) | r <- s'.refs ]
    -- In source order.
    placed = fmap snd (List.sortOn fst (afterCode <> leftovers))
  in
    (ast', s'{refs = [], refWarnings = fmap RefMissingLocation missing <> placed})

-- | The @ref tokens that follow code on their line and have nothing after
-- them there, each by where it starts, with the code before it (when there is
-- some to quote).
--
-- Only the token stream can say this: by the time a ref is a 'Ref' it has an
-- 'Anno' and a range and no memory of its neighbours. The line form, @\@ref
-- ...@, runs to the end of the line, so code before it is enough. The inline
-- form, @\<\<...\>\>@, can sit in the middle of an expression, where it binds to
-- the word after it and is right to; it is flagged only when no code follows
-- it on its line. (Card R1 asks about a ref \"written at the end of a code
-- line\", and its census counts the inline ones that end one; a mid-line
-- @\<\<...\>\>@ is outside the ruling and keeps attaching to what follows it.)
type TrailingRefs = Map SrcPos (Maybe Text)

-- | Where the scan for 'TrailingRefs' has got to.
data TrailScan = TrailScan
  { lastCodeLine :: !Int
    -- ^ The line the latest code token ENDED on; 0 before there is one. A
    -- multi-line token ends where code on that line begins to follow it.
  , lineStart    :: !Int
    -- ^ The line 'linePrefix' belongs to.
  , linePrefix   :: [Text]
    -- ^ What the tokens that START on 'lineStart' say, latest first.
  , awaiting     :: [(SrcPos, Maybe Text, Int)]
    -- ^ Inline refs that follow code, with the line they END on, until the
    -- next code token shows whether anything follows them there.
  , found        :: !TrailingRefs
  }

trailingRefsOf :: [PosToken] -> TrailingRefs
trailingRefsOf toks = finish (List.foldl' step start toks)
 where
  start = TrailScan 0 0 [] [] Map.empty

  finish st = List.foldl' (\m (pos, quoted, _) -> Map.insert pos quoted m) st.found st.awaiting

  -- Neither whitespace and comments nor annotations are code. A ref that
  -- follows another ref, or a comment, on a line of its own is on a line of
  -- its own.
  isCode tok = case tok.payload of
    TSpaces _      -> False
    TAnnotations _ -> False
    _              -> True

  step st tok =
    let
      begins = tok.range.start
      ends = tok.range.end
      -- A code token shows what follows each inline ref waiting on one: more
      -- code on the ref's own line, and it is mid-line; or none.
      resolved
        | isCode tok =
            st { awaiting = []
               , found = List.foldl' (\m (pos, quoted, endLine) ->
                           if begins.line == endLine then m else Map.insert pos quoted m)
                           st.found st.awaiting }
        | otherwise = st
      sameLine
        | begins.line == resolved.lineStart = resolved
        | otherwise = resolved { lineStart = begins.line, linePrefix = [] }
      beforeRef = Text.strip (Text.concat (reverse sameLine.linePrefix))
      codeBefore = if Text.null beforeRef then Nothing else Just beforeRef
      scanned = case tok.payload of
        TAnnotations (TRef _ ty) | sameLine.lastCodeLine == begins.line ->
          case ty of
            LineAnno   -> sameLine { found = Map.insert begins codeBefore sameLine.found }
            InlineAnno -> sameLine { awaiting = (begins, codeBefore, ends.line) : sameLine.awaiting }
        _ -> sameLine
    in
      scanned
        { linePrefix = displayTokenType tok.payload : scanned.linePrefix
        , lastCodeLine = if isCode tok then ends.line else scanned.lastCodeLine
        }

preprocessRefs :: [Ref] -> ([RefWithSpan], [Ref])
preprocessRefs = foldl' go ([], [])
 where
  go (located, missing) ref =
    case rangeOf ref of
      Nothing -> (located, ref : missing)
      Just r -> (WithSpan (fromSrcRange r) ref : located, missing)

-- | Remove and return every pending ref that precedes the node
-- ('refPrecedesNode'), still in the order they are kept.
--
-- A ref precedes a node exactly when it ENDS at or before the node's start,
-- and the pending refs are sorted by where they end. So for any node the refs
-- that precede it are a prefix of the list, and 'List.span' finds them by
-- looking at that prefix and one ref more. 'List.partition' looked at every
-- pending ref for every node, so a file with n refs cost n times its number
-- of nodes: 16,000 refs took 38 seconds to check, where the same 16,000
-- definitions without them took 4.
--
-- The list is sorted by end, not by start, so that this holds of any refs and
-- not only of the ones the lexer produces today. Sorted by start, a ref that
-- encloses another would end after it, fail the test, and hide the ref behind
-- it. No ref encloses another now, since each is one lexer token.
takeMatchingRefs :: SrcSpan -> State RefS [RefWithSpan]
takeMatchingRefs nodeRange = do
  s <- get
  let (matches, rest) = List.span (refPrecedesNode nodeRange) s.refs
  put s{refs = rest}
  pure matches

-- | True if a ref sits (entirely) before the given node's start position, i.e.
-- the node is a candidate for being the ref's \"immediately following node\".
refPrecedesNode :: SrcSpan -> RefWithSpan -> Bool
refPrecedesNode nodeRange ref =
  let
    nodeStart = nodeRange.start
    refEnd = ref.range.end
  in
    refEnd.line < nodeStart.line
      || (refEnd.line == nodeStart.line && refEnd.column <= nodeStart.column)

-- | Hold on the node's 'Anno' every pending ref that precedes the node, in
-- source order.
attachRef :: HasSrcRange a => a -> Anno -> State RefS Anno
attachRef node ann =
  case nodeSpan node of
    Nothing -> pure ann
    Just nodeRange -> do
      matches <- takeMatchingRefs nodeRange
      pure $ case List.sortOn (.range.start) matches of
        [] -> ann
        rs -> addRefs (fmap (.payload) rs) ann

-- ----------------------------------------------------------------------------
-- HasRef Class and Instances
-- ----------------------------------------------------------------------------

-- | Any type that implements this type class can either carry a @ref
-- annotation on its own 'Anno', or has children that can. The traversal
-- visits every node in concrete-syntax (source) order and, at each node,
-- attaches any pending refs that precede it.
class HasRef a where
  addRef :: a -> State RefS a

instance (HasSrcRange n, HasRef n) => HasRef (Module n) where
  -- Do NOT attach at the container level: a leading @ref shares its start with
  -- the first declaration, and the Module (visited first in the pre-order walk)
  -- would greedily claim it. Mirror 'HasDesc (Module n)': recurse only.
  addRef (MkModule ann uri sect) =
    MkModule ann uri <$> addRef sect

instance (HasSrcRange n, HasRef n) => HasRef (Section n) where
  -- As with 'HasRef (Module n)', do NOT attach at the container level; recurse
  -- only so a leading @ref reaches the first child declaration.
  addRef (MkSection ann lbl maka mgiven decls) = do
    lbl' <- traverse addRef lbl
    maka' <- traverse addRef maka
    -- Before the declarations, for the source-order reason given on 'addDesc'.
    mgiven' <- traverse addRef mgiven
    decls' <- traverse addRef decls
    pure $ MkSection ann lbl' maka' mgiven' decls'

instance (HasSrcRange n, HasRef n) => HasRef (TopDecl n) where
  addRef a = case a of
    Declare ann d -> attachRef a ann >>= \ann' -> Declare ann' <$> addRef d
    Decide ann d -> attachRef a ann >>= \ann' -> Decide ann' <$> addRef d
    Assume ann d -> attachRef a ann >>= \ann' -> Assume ann' <$> addRef d
    Directive ann d -> attachRef a ann >>= \ann' -> Directive ann' <$> addRef d
    Import ann d -> attachRef a ann >>= \ann' -> Import ann' <$> addRef d
    Section ann d -> attachRef a ann >>= \ann' -> Section ann' <$> addRef d
    Timezone ann e -> attachRef a ann >>= \ann' -> Timezone ann' <$> addRef e

instance (HasSrcRange n, HasRef n) => HasRef (Declare n) where
  addRef d@(MkDeclare ann tySig appForm tyDecl) = do
    ann' <- attachRef d ann
    tySig' <- addRef tySig
    appForm' <- addRef appForm
    tyDecl' <- addRef tyDecl
    pure $ MkDeclare ann' tySig' appForm' tyDecl'

instance (HasSrcRange n, HasRef n) => HasRef (Decide n) where
  addRef d@(MkDecide ann tySig appForm expr) = do
    -- The local definition a group of clauses is lowered to holds the clauses
    -- after the first ('L4.Parser.bindFallthrough'). It is generated and
    -- marked, and its range, the next clause's body, is there to key the
    -- checker. It claims no ref: a ref above that clause is the first node
    -- written in it, which the descent below reaches.
    ann' <- if isJust (view annPmSynthetic ann) then pure ann else attachRef d ann
    tySig' <- addRef tySig
    appForm' <- addRef appForm
    expr' <- addRef expr
    pure $ MkDecide ann' tySig' appForm' expr'

instance (HasSrcRange n, HasRef n) => HasRef (Assume n) where
  addRef a@(MkAssume ann tySig appForm order typically) = do
    ann' <- attachRef a ann
    tySig' <- addRef tySig
    appForm' <- addRef appForm
    order' <- traverse addRef order
    typically' <- traverse addRef typically
    pure $ MkAssume ann' tySig' appForm' order' typically'

instance (HasSrcRange n, HasRef n) => HasRef (Directive n) where
  addRef a = case a of
    LazyEval ann e -> attachRef a ann >>= \ann' -> LazyEval ann' <$> addRef e
    LazyEvalTrace ann e -> attachRef a ann >>= \ann' -> LazyEvalTrace ann' <$> addRef e
    Check ann e -> attachRef a ann >>= \ann' -> Check ann' <$> addRef e
    Contract ann e t evs -> attachRef a ann >>= \ann' ->
      Contract ann' <$> addRef e <*> addRef t <*> traverse addRef evs
    Assert ann e -> attachRef a ann >>= \ann' -> Assert ann' <$> addRef e
    AssertRefused ann e mmsg -> attachRef a ann >>= \ann' ->
      AssertRefused ann' <$> addRef e <*> traverse addRef mmsg

instance (HasSrcRange n, HasRef n) => HasRef (Event n) where
  addRef a@(MkEvent ann party act timestamp atFirst) = do
    ann' <- attachRef a ann
    party' <- addRef party
    act' <- addRef act
    timestamp' <- addRef timestamp
    pure $ MkEvent ann' party' act' timestamp' atFirst

instance (HasSrcRange n, HasRef n) => HasRef (Import n) where
  addRef a@(MkImport ann n mr) = do
    ann' <- attachRef a ann
    n' <- addRef n
    pure $ MkImport ann' n' mr

instance (HasSrcRange n, HasRef n) => HasRef (TypeDecl n) where
  addRef a = case a of
    RecordDecl ann mcon typedNames -> attachRef a ann >>= \ann' ->
      RecordDecl ann' mcon <$> traverse addRef typedNames
    EnumDecl ann conDecls -> attachRef a ann >>= \ann' ->
      EnumDecl ann' <$> traverse addRef conDecls
    SynonymDecl ann ty -> attachRef a ann >>= \ann' ->
      SynonymDecl ann' <$> addRef ty
    OpaqueDecl ann -> OpaqueDecl <$> attachRef a ann

instance (HasSrcRange n, HasRef n) => HasRef (TypedName n) where
  addRef a@(MkTypedName ann n ty mExpr typically) = do
    ann' <- attachRef a ann
    n' <- addRef n
    ty' <- addRef ty
    mExpr' <- traverse addRef mExpr
    typically' <- traverse addRef typically
    pure $ MkTypedName ann' n' ty' mExpr' typically'

instance (HasSrcRange n, HasRef n) => HasRef (ConDecl n) where
  addRef a@(MkConDecl ann n typedNames) = do
    ann' <- attachRef a ann
    n' <- addRef n
    typedNames' <- traverse addRef typedNames
    pure $ MkConDecl ann' n' typedNames'

instance (HasSrcRange n, HasRef n) => HasRef (TypeSig n) where
  addRef a@(MkTypeSig ann givenSig givethSig) = do
    ann' <- attachRef a ann
    givenSig' <- addRef givenSig
    givethSig' <- traverse addRef givethSig
    pure $ MkTypeSig ann' givenSig' givethSig'

instance (HasSrcRange n, HasRef n) => HasRef (GivenSig n) where
  addRef a@(MkGivenSig ann tys) = do
    ann' <- attachRef a ann
    tys' <- traverse addRef tys
    pure $ MkGivenSig ann' tys'

instance (HasSrcRange n, HasRef n) => HasRef (OptionallyTypedName n) where
  addRef a@(MkOptionallyTypedName ann n mty typically) = do
    ann' <- attachRef a ann
    n' <- addRef n
    mty' <- traverse addRef mty
    typically' <- traverse addRef typically
    pure $ MkOptionallyTypedName ann' n' mty' typically'

instance (HasSrcRange n, HasRef n) => HasRef (GivethSig n) where
  addRef a@(MkGivethSig ann mty) = do
    ann' <- attachRef a ann
    mty' <- addRef mty
    pure $ MkGivethSig ann' mty'

instance (HasSrcRange n, HasRef n) => HasRef (Type' n) where
  addRef a = case a of
    Type ann -> attachRef a ann >>= \ann' -> pure (Type ann')
    TyApp ann n tys -> attachRef a ann >>= \ann' -> do
      n' <- addRef n
      tys' <- traverse addRef tys
      pure $ TyApp ann' n' tys'
    Fun ann names ty -> attachRef a ann >>= \ann' -> do
      names' <- traverse addRef names
      ty' <- addRef ty
      pure $ Fun ann' names' ty'
    Forall ann ns ty -> attachRef a ann >>= \ann' -> do
      ns' <- traverse addRef ns
      ty' <- addRef ty
      pure $ Forall ann' ns' ty'
    InfVar ann raw i -> attachRef a ann >>= \ann' -> pure (InfVar ann' raw i)

instance (HasSrcRange n, HasRef n) => HasRef (OptionallyNamedType n) where
  addRef a@(MkOptionallyNamedType ann mName ty) = do
    ann' <- attachRef a ann
    mName' <- traverse addRef mName
    ty' <- addRef ty
    pure $ MkOptionallyNamedType ann' mName' ty'

instance (HasSrcRange n, HasRef n) => HasRef (AppForm n) where
  addRef a@(MkAppForm ann n ns maka) = do
    ann' <- attachRef a ann
    n' <- addRef n
    ns' <- traverse addRef ns
    maka' <- traverse addRef maka
    pure $ MkAppForm ann' n' ns' maka'

instance (HasSrcRange n, HasRef n) => HasRef (Aka n) where
  addRef a@(MkAka ann ns) = do
    ann' <- attachRef a ann
    ns' <- traverse addRef ns
    pure $ MkAka ann' ns'

instance HasRef Name where
  addRef a@(MkName ann raw) = do
    ann' <- attachRef a ann
    pure $ MkName ann' raw

instance (HasSrcRange n, HasRef n) => HasRef (Expr n) where
  addRef expr = case expr of
    And ann e1 e2 -> bin And ann e1 e2
    Or ann e1 e2 -> bin Or ann e1 e2
    RAnd ann e1 e2 -> bin RAnd ann e1 e2
    ROr ann e1 e2 -> bin ROr ann e1 e2
    Implies ann e1 e2 -> bin Implies ann e1 e2
    Equals ann e1 e2 -> bin Equals ann e1 e2
    Plus ann e1 e2 -> bin Plus ann e1 e2
    Minus ann e1 e2 -> bin Minus ann e1 e2
    Times ann e1 e2 -> bin Times ann e1 e2
    DividedBy ann e1 e2 -> bin DividedBy ann e1 e2
    Modulo ann e1 e2 -> bin Modulo ann e1 e2
    Cons ann e1 e2 -> bin Cons ann e1 e2
    Leq ann e1 e2 -> bin Leq ann e1 e2
    Lt ann e1 e2 -> bin Lt ann e1 e2
    Gt ann e1 e2 -> bin Gt ann e1 e2
    Geq ann e1 e2 -> bin Geq ann e1 e2
    Not ann e -> attachRef expr ann >>= \ann' -> Not ann' <$> addRef e
    Proj ann e1 n -> attachRef expr ann >>= \ann' -> do
      e1' <- addRef e1
      n' <- addRef n
      pure $ Proj ann' e1' n'
    Var ann v -> attachRef expr ann >>= \ann' -> Var ann' <$> addRef v
    Lam ann sig body -> attachRef expr ann >>= \ann' -> do
      sig' <- addRef sig
      body' <- addRef body
      pure $ Lam ann' sig' body'
    App ann n ns -> do
      -- The range of an infix (mixfix) call is its keyword and no more, so an
      -- operand to the LEFT of the keyword starts before the call does. The
      -- call is where its first left operand begins, so it claims the refs
      -- that precede that operand first. The operands then come before the
      -- call in the walk, so that a ref inside one is claimed by the node it
      -- precedes and not by the whole call.
      let beginsBeforeCall a = case (nodeSpan a, nodeSpan expr) of
            (Just sa, Just se) -> sa.start < se.start
            _                  -> False
          (leftOperands, rest) = span beginsBeforeCall ns
      annAbove <- case leftOperands of
        []      -> pure ann
        l : _   -> attachRef l ann
      leftOperands' <- traverse addRef leftOperands
      ann' <- attachRef expr annAbove
      n' <- addRef n
      rest' <- traverse addRef rest
      pure $ App ann' n' (leftOperands' <> rest')
    AppNamed ann n ns order -> attachRef expr ann >>= \ann' -> do
      n' <- addRef n
      ns' <- traverse addRef ns
      pure $ AppNamed ann' n' ns' order
    Update ann e ns target -> attachRef expr ann >>= \ann' -> do
      e' <- addRef e
      ns' <- traverse addRef ns
      pure $ Update ann' e' ns' target
    -- A phrase starts where its first item does, so it claims the refs before
    -- it; the checker hands them to the call the phrase makes.
    Phrase ann es -> attachRef expr ann >>= \ann' -> Phrase ann' <$> traverse addRef es
    IfThenElse ann b e1 e2 -> attachRef expr ann >>= \ann' -> do
      b' <- addRef b
      e1' <- addRef e1
      e2' <- addRef e2
      pure $ IfThenElse ann' b' e1' e2'
    MultiWayIf ann es e2 -> attachRef expr ann >>= \ann' -> do
      es' <- for es \(MkGuardedExpr gann l r) -> do
        gann' <- attachRef (MkGuardedExpr gann l r) gann
        l' <- addRef l
        r' <- addRef r
        pure $ MkGuardedExpr gann' l' r'
      e2' <- addRef e2
      pure $ MultiWayIf ann' es' e2'
    Regulative ann r -> attachRef expr ann >>= \ann' -> Regulative ann' <$> addRef r
    Ended ann ends part next -> attachRef expr ann >>= \ann' -> Ended ann' <$> traverse addRef ends <*> addRef part <*> traverse addRef next
    Consider ann e branches -> attachRef expr ann >>= \ann' -> do
      e' <- addRef e
      branches' <- traverse addRef branches
      pure $ Consider ann' e' branches'
    Record ann mParty cell val isOfficial mHence -> attachRef expr ann >>= \ann' -> do
      mParty' <- traverse addRef mParty
      cell' <- addRef cell
      val' <- addRef val
      mHence' <- traverse addRef mHence
      pure $ Record ann' mParty' cell' val' isOfficial mHence'
    ReadCell ann mParty isOfficial mode cell -> attachRef expr ann >>= \ann' -> do
      mParty' <- traverse addRef mParty
      cell' <- addRef cell
      pure $ ReadCell ann' mParty' isOfficial mode cell'
    ReadNorm ann w mk mParty m con n b asOf -> attachRef expr ann >>= \ann' -> do
      mParty' <- traverse addRef mParty
      asOf' <- traverse addRef asOf
      pure $ ReadNorm ann' w mk mParty' m con n b asOf'
    Lit ann lit -> attachRef expr ann >>= \ann' -> pure (Lit ann' lit)
    Percent ann e -> attachRef expr ann >>= \ann' -> Percent ann' <$> addRef e
    List ann es -> attachRef expr ann >>= \ann' -> List ann' <$> traverse addRef es
    Where ann e lcl -> attachRef expr ann >>= \ann' -> do
      e' <- addRef e
      lcl' <- traverse addRef lcl
      pure $ Where ann' e' lcl'
    -- The LET a group of clauses is lowered to binds the clauses after the
    -- first, which are written after its body: source order is the body's
    -- ('bindsLaterClauses'). Taken in the other order, the later clauses claim
    -- the refs written inside the first.
    LetIn ann lcl e -> attachRef expr ann >>= \ann' ->
      if bindsLaterClauses lcl
        then do
          e' <- addRef e
          lcl' <- traverse addRef lcl
          pure $ LetIn ann' lcl' e'
        else do
          lcl' <- traverse addRef lcl
          e' <- addRef e
          pure $ LetIn ann' lcl' e'
    Event ann e -> attachRef expr ann >>= \ann' -> Event ann' <$> addRef e
    Fetch ann e -> attachRef expr ann >>= \ann' -> Fetch ann' <$> addRef e
    Env ann e -> attachRef expr ann >>= \ann' -> Env ann' <$> addRef e
    Post ann e1 e2 e3 -> attachRef expr ann >>= \ann' -> do
      e1' <- addRef e1
      e2' <- addRef e2
      e3' <- addRef e3
      pure $ Post ann' e1' e2' e3'
    Concat ann es -> attachRef expr ann >>= \ann' -> Concat ann' <$> traverse addRef es
    AsString ann e -> attachRef expr ann >>= \ann' -> AsString ann' <$> addRef e
    Breach ann mParty mReason -> attachRef expr ann >>= \ann' -> do
      mParty' <- traverse addRef mParty
      mReason' <- traverse addRef mReason
      pure $ Breach ann' mParty' mReason'
    Refuse ann msg -> attachRef expr ann >>= \ann' -> Refuse ann' <$> addRef msg
    Inert ann txt ctx -> attachRef expr ann >>= \ann' -> pure (Inert ann' txt ctx)
    Lifecycle ann p -> attachRef expr ann >>= \ann' -> pure (Lifecycle ann' p)
   where
    bin f ann e1 e2 = do
      ann' <- attachRef expr ann
      e1' <- addRef e1
      e2' <- addRef e2
      pure $ f ann' e1' e2'

instance (HasSrcRange n, HasRef n) => HasRef (Deonton n) where
  addRef (MkDeonton ann subj event opens deadline mUntil mjoin followup lest) = do
    until' <- traverse addRef mUntil
    -- 'Deonton' has no 'HasSrcRange' handle of its own here; attach via children.
    subj' <- addRef subj
    event' <- addRef event
    opens' <- traverse addRef opens
    deadline' <- traverse addRef deadline
    join' <- traverse addRef mjoin
    followup' <- traverse addRef followup
    lest' <- traverse addRef lest
    pure $ MkDeonton ann subj' event' opens' deadline' until' join' followup' lest'

instance (HasSrcRange n, HasRef n) => HasRef (Join n) where
  addRef = \ case
    JoinOnce ann th due -> JoinOnce ann th <$> traverse addRef due
    JoinUpon ann ue due -> JoinUpon ann ue <$> traverse addRef due

instance (HasSrcRange n, HasRef n) => HasRef (Deadline n) where
  addRef = \ case
    MkDeadline ann d ma -> MkDeadline ann <$> addRef d <*> traverse addRef ma
    MkBefore ann e      -> MkBefore ann <$> addRef e

instance (HasSrcRange n, HasRef n) => HasRef (Opening n) where
  addRef (MkOpening ann d ma) = MkOpening ann <$> addRef d <*> traverse addRef ma

instance (HasSrcRange n, HasRef n) => HasRef (Ending n) where
  addRef = \ case
    EndsUpon ann acts next -> EndsUpon ann <$> traverse addRef acts <*> traverse addRef next
    EndsOnDay ann day notice back next -> EndsOnDay ann <$> addRef day <*> traverse addRef notice <*> traverse addRef back <*> traverse addRef next

instance (HasSrcRange n, HasRef n) => HasRef (EndingAct n) where
  addRef (MkEndingAct ann who act opens due) =
    MkEndingAct ann <$> addRef who <*> addRef act <*> traverse addRef opens <*> traverse addRef due

instance (HasSrcRange n, HasRef n) => HasRef (LastDay n) where
  addRef = \ case
    OnDay ann e       -> OnDay ann <$> addRef e
    AfterLength ann e -> AfterLength ann <$> addRef e

instance (HasSrcRange n, HasRef n) => HasRef (EndingActor n) where
  addRef = \ case
    OneParty ann e -> OneParty ann <$> addRef e
    AnyParty ann   -> pure (AnyParty ann)

instance (HasSrcRange n, HasRef n) => HasRef (Filter n) where
  addRef (Who ann e)   = Who ann <$> addRef e
  addRef (Whose ann e) = Whose ann <$> addRef e

instance (HasSrcRange n, HasRef n) => HasRef (Anchor n) where
  addRef = \ case
    AnchorAt ann e -> AnchorAt ann <$> addRef e
    a              -> pure a

instance (HasSrcRange n, HasRef n) => HasRef (Subject n) where
  addRef = \ case
    Party ann party -> Party ann <$> addRef party
    Every ann mCast v mRoll mFilter ->
      Every ann <$> traverse addRef mCast <*> addRef v <*> traverse addRef mRoll <*> traverse addRef mFilter

instance (HasSrcRange n, HasRef n) => HasRef (RAction n) where
  addRef (MkAction ann modal rule provided) = do
    rule' <- addRef rule
    provided' <- traverse addRef provided
    pure $ MkAction ann modal rule' provided'

instance (HasSrcRange n, HasRef n) => HasRef (Branch n) where
  addRef a = case a of
    MkBranch bann (When wann pat) e -> do
      bann' <- attachRef a bann
      pat' <- addRef pat
      e' <- addRef e
      pure $ MkBranch bann' (When wann pat') e'
    MkBranch bann (Otherwise wann) e -> do
      bann' <- attachRef a bann
      e' <- addRef e
      pure $ MkBranch bann' (Otherwise wann) e'

instance (HasSrcRange n, HasRef n) => HasRef (Pattern n) where
  addRef a = case a of
    PatVar ann n -> attachRef a ann >>= \ann' -> PatVar ann' <$> addRef n
    PatApp ann n pats -> attachRef a ann >>= \ann' -> do
      n' <- addRef n
      pats' <- traverse addRef pats
      pure $ PatApp ann' n' pats'
    PatCons ann patHead patTail -> attachRef a ann >>= \ann' -> do
      patHead' <- addRef patHead
      patTail' <- addRef patTail
      pure $ PatCons ann' patHead' patTail'
    PatExpr ann e -> attachRef a ann >>= \ann' -> PatExpr ann' <$> addRef e
    PatLit ann lit -> attachRef a ann >>= \ann' -> pure (PatLit ann' lit)

instance (HasSrcRange n, HasRef n) => HasRef (NamedExpr n) where
  addRef a@(MkNamedExpr ann n e) = do
    ann' <- attachRef a ann
    n' <- addRef n
    e' <- addRef e
    pure $ MkNamedExpr ann' n' e'

instance (HasSrcRange n, HasRef n) => HasRef (LocalDecl n) where
  addRef a = case a of
    LocalDecide ann d -> attachRef a ann >>= \ann' -> LocalDecide ann' <$> addRef d
    LocalAssume ann d -> attachRef a ann >>= \ann' -> LocalAssume ann' <$> addRef d

-- ----------------------------------------------------------------------------
-- NlgA Definition
-- ----------------------------------------------------------------------------

-- | 'NlgA' provides a way to propagate location information from surrounding
-- computations:
--
-- @
--   left_neighbour <*> NlgA inner_span inner_m <*> right_neighbour
-- @
--
-- Here, the following holds:
--
-- * the 'left_neighbour' will only see Nlg comments until 'bufSpanStart' of 'inner_span'
-- * the 'right_neighbour' will only see Nlg comments after 'bufSpanEnd' of 'inner_span'
-- * the 'inner_m' will only see Nlg comments between its 'left_neighbour' and its 'right_neighbour'
--
-- In other words, every computation:
--
--  * delimits the surrounding computations
--  * is delimited by the surrounding computations
--
-- Therefore, a 'NlgA' computation must be always considered in the context in
-- which it is used.
--
-- This implementation is taken from GHC, as Haddock comments have similar semantics to
-- our 'Nlg' comments.
-- Thus, we include the GHC note explaining the implementation in more detail.
-- See Note [Adding Haddock comments to the syntax tree].
-- However, our implementation is currently much simpler.
data NlgA a = MkNlgA
  { range :: !(Maybe SrcSpan)
  -- ^ 'SrcSpan' of the processed AST element.
  --
  -- @
  -- Just b  <=> BufSpan occupied by the processed AST element.
  --             The surrounding computations will not look inside.
  -- @
  --
  -- @
  -- Nothing <=> No BufSpan (e.g. when the HdkA is constructed by 'pure' or 'liftHdkA').
  --             The surrounding computations are not delimited.
  -- @
  , computation :: !(NlgM a)
  -- ^ The stateful computation that looks up 'Nlg' comments and
  -- adds them to the resulting AST node.
  }
  deriving (Functor, Generic)
  deriving anyclass (SOP.Generic)

instance Applicative NlgA where
  MkNlgA l1 m1 <*> MkNlgA l2 m2 =
    MkNlgA
      (l1 <> l2)
      (delim1 m1 <*> delim2 m2)
   where
    -- Delimit the LHS by the location information from the RHS
    delim1 = inLocRange (locRangeTo (fmap (.start) l2))
    -- Delimit the RHS by the location information from the LHS
    delim2 = inLocRange (locRangeFrom (fmap (.end) l1))

  pure a =
    liftNlgA (pure a)

liftNlgA :: NlgM a -> NlgA a
liftNlgA = MkNlgA mempty

extendNlgA :: (HasSrcRange e) => e -> NlgA a -> NlgA a
extendNlgA l' (MkNlgA l m) = MkNlgA (l2 <> l) m
 where
  l2 = fromSrcRange <$> rangeOf l'

registerSrcSpanNlgA :: Maybe SrcSpan -> NlgA ()
registerSrcSpanNlgA l = MkNlgA l (pure ())

-- | Modify the action of a NlgA computation.
hoistNlgA :: (NlgM a -> NlgM b) -> NlgA a -> NlgA b
hoistNlgA f (MkNlgA l m) = MkNlgA l (f m)

registerNlgA :: (HasSrcRange a) => a -> NlgA ()
registerNlgA a = registerSrcSpanNlgA (fromSrcRange <$> rangeOf a)

-- ----------------------------------------------------------------------------
-- NlgM Definition
-- ----------------------------------------------------------------------------

-- | The state of 'NlgM' contains a list of pending 'Nlg' comments. We go
-- over the AST, looking up these comments using 'takeNlgCommentsWhere' and removing
-- them from the state. Also, using a state means we never use the same
-- 'Nlg' twice.
--
-- See Note [Adding Haddock comments to the syntax tree].
newtype NlgM a = MkNlgM {runNlgM :: LocRange -> (State NlgS) a}
  deriving (Functor, Applicative, Monad, MonadState NlgS, MonadReader LocRange) via (ReaderT LocRange (State NlgS))

data NlgS = NlgS
  { moduleLang :: !LangTag
    -- ^ The module's declared @\@lang@, or 'defaultModuleLang'. Read by
    -- 'pickDefault' to decide which of several renderings is the one a caller
    -- who named no language should get.
  , declaredLangs :: ![LangTag]
    -- ^ The module's @\@lang@ lines, newest first. Read by 'isBackedLangTag'.
  , multilingualTags :: !(Set.Set LangTag)
    -- ^ The tags carried by a name that also has a wording in another
    -- language. Each is backed as a language ('isBackedLangTag').
  , loneCandidates :: ![(Name, Maybe Name, NlgWithSpan)]
    -- ^ The names whose only wording is tagged, newest first, each with the
    -- rule whose sentence it is ('sentenceOf'). Reported as a 'LoneLangTag'
    -- after the traversal, when the tag turns out to be backed by nothing.
  , sentenceOf :: !(Maybe Name)
    -- ^ While the inputs of a rule's head are visited, the rule whose sentence
    -- a wording on one of them would be ('addNlgRuleHead').
  , nlgs :: ![NlgWithSpan]
    -- ^ Nlg annotations that haven't been assigned to a specific 'Name' or
    -- other abstract syntax node.
  , warnings :: [Warning]
    -- ^ Warnings uncovered while trying to attach 'Nlg' annotations
    -- to the ast.
  }
  deriving stock (Generic, Eq, Show)
  deriving anyclass (SOP.Generic)

-- | Represents a predicate on SrcPos:
--
-- @
--   UpperLocBound |   SrcPos -> Bool
--   --------------+-----------------
--   EndOfFile     |   const True
--   EndPos p      |   (<= p)
-- @
--
--  The semigroup instance corresponds to (&&).
--
--  We don't use the  SrcPos -> Bool  representation
--  as it would lead to redundant checks.
--
--  That is, instead of
--
-- @
--    (pos <= 40) && (pos <= 30) && (pos <= 20)
-- @
--
--  We'd rather only do the (<=20) check. So we reify the predicate to make
--  sure we only check for the most restrictive bound.
data UpperBound = EndOfFile | EndPos !SrcPos
  deriving stock (Generic, Eq, Show)
  deriving anyclass (SOP.Generic)

data LowerBound = StartOfFile | StartPos !SrcPos
  deriving stock (Generic, Eq, Show)
  deriving anyclass (SOP.Generic)

instance Semigroup UpperBound where
  EndOfFile <> l = l
  l <> EndOfFile = l
  EndPos l <> EndPos r = EndPos (min l r) -- See the docs for 'UpperBound'

instance Semigroup LowerBound where
  StartOfFile <> l = l
  l <> StartOfFile = l
  StartPos l <> StartPos r = StartPos (max l r) -- See the docs for 'UpperBound'.

upperBoundToSrcSpan :: UpperBound -> SrcPos
upperBoundToSrcSpan = \ case
  EndOfFile -> MkSrcPos maxBound maxBound
  EndPos p -> p

lowerBoundToSrcSpan :: LowerBound -> SrcPos
lowerBoundToSrcSpan = \ case
  -- No position is lower than 1.
  -- Don't use 'minBound' because it is ugly during debugging.
  StartOfFile -> MkSrcPos 1 1
  StartPos p -> p

instance Monoid LowerBound where
  mempty = StartOfFile

data LocRange = MkLocRange
  { rangeFrom :: LowerBound
  , rangeTo :: UpperBound
  -- , column :: !Int
  -- Required indentation. Unused right now.
  }
  deriving stock (Generic, Eq, Show)
  deriving anyclass (SOP.Generic)

-- | The location range from the specified position to the end of the file.
locRangeFrom :: Maybe SrcPos -> LocRange
locRangeFrom (Just l) = mempty{rangeFrom = StartPos l}
locRangeFrom Nothing = mempty

-- | The location range from the start of the file to the specified position.
locRangeTo :: Maybe SrcPos -> LocRange
locRangeTo (Just l) = mempty{rangeTo = EndPos l}
locRangeTo Nothing = mempty

instance Semigroup LocRange where
  MkLocRange f1 t1 <> MkLocRange f2 t2 =
    MkLocRange
      (f1 <> f2)
      (t1 <> t2)

instance Monoid LocRange where
  mempty = MkLocRange StartOfFile EndOfFile

prettyLocRange :: LocRange -> Text
prettyLocRange locRange =
  prettySrcPos start <> "-" <> prettySrcPos end
 where
  end = case locRange.rangeTo of
    EndOfFile -> MkSrcPos maxBound maxBound
    EndPos p -> p
  start = case locRange.rangeFrom of
    -- No position is lower than 1, don't use 'minBound'
    StartOfFile -> MkSrcPos 1 1
    StartPos p -> p

-- ----------------------------------------------------------------------------
-- Workers
-- ----------------------------------------------------------------------------

-- | Restrict the range in which a NlgM computation will look up comments:
--
--   inLocRange r1 $
--   inLocRange r2 $
--     takeNlgCommentsWhere ...  -- Only takes comments in the (r1 <> r2) location range.
--
-- Note that it does not blindly override the range but tightens it using (<>).
-- At many use sites, you will see something along the lines of:
--
--   inLocRange (locRangeTo end_pos) $ ...
--
-- And 'locRangeTo' defines a location range from the start of the file to
-- 'end_pos'. This does not mean that we now search for every comment from the
-- start of the file, as this restriction will be combined with other
-- restrictions. Somewhere up the callstack we might have:
--
--   inLocRange (locRangeFrom start_pos) $ ...
--
-- The net result is that the location range is delimited by 'start_pos' on
-- one side and by 'end_pos' on the other side.
--
-- In 'NlgA', every (<*>) may restrict the location range of its
-- subcomputations.
inLocRange :: LocRange -> NlgM a -> NlgM a
inLocRange r (MkNlgM m) = MkNlgM $ \r' -> m (r <> r')

-- | Split the 'Nlg' comments for one node.
--
-- @
--   'splitNlgsInRange' locRange p nlgs
-- @
--
-- The first component of the result are the 'nlgs' that are within the
-- 'LocRange' and satisfy @p@, in the order they came. The second component is
-- what stays for a later node to claim: first the ones within the 'LocRange'
-- that @p@ declined, then the ones outside it, each group in the order it came.
--
-- One strict pass, and the tail of the list after the last annotation in range
-- is shared with the input rather than copied. A module with thousands of
-- annotations asks this once per name, so what a call allocates is what sets
-- how much the garbage collector has to copy.
splitNlgsInRange ::
  LocRange -> (NlgWithSpan -> Bool) -> [NlgWithSpan] -> ([NlgWithSpan], [NlgWithSpan])
splitNlgsInRange locRange p nlgs0 = go [] [] [] 0 nlgs0 nlgs0
 where
  desiredRange = MkSrcSpan start end
  end = upperBoundToSrcSpan locRange.rangeTo
  start = lowerBoundToSrcSpan locRange.rangeFrom
  within nlg = nlg.range `subRangeOf` desiredRange

  -- @taken@ and @declined@ are the ones in range so far, newest first.
  -- @before@ is the ones out of range that precede the last one in range,
  -- newest first, and @skipped@ counts the out-of-range ones after it, which
  -- are the front of @shared@: the input from just after the last one in range.
  go !taken !declined !before !skipped shared = \ case
    [] -> (reverse taken, reverse declined <> (reverse before <> shared))
    n : ns
      | within n ->
          let before' = reverse (List.take skipped shared) <> before
          in if p n
               then go (n : taken) declined before' 0 ns ns
               else go taken (n : declined) before' 0 ns ns
      | otherwise -> go taken declined before (skipped + 1) shared ns

-- | Take the 'Nlg' comments that are within the range of the current
-- 'LocRange' and satisfy @p@, and remove them from the internal state. The
-- rest stay in the state for a later node to claim.
takeNlgCommentsWhere :: (NlgWithSpan -> Bool) -> NlgM [NlgWithSpan]
takeNlgCommentsWhere p = do
  s <- get
  locRange <- ask
  let (taken, rest) = splitNlgsInRange locRange p s.nlgs
  put (s{nlgs = rest})
  pure taken

{- Note [Adding Haddock comments to the syntax tree]
~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~
'addHaddock' traverses the AST in concrete syntax order, building a computation
(represented by HdkA) that reconstructs the AST but with Haddock comments
inserted in appropriate positions:

  addHaddock :: HasHaddock a => a -> HdkA a

Consider this code example:

  f :: Int  -- ^ comment on argument
    -> Bool -- ^ comment on result

In the AST, the "Int" part of this snippet is represented like this
(pseudo-code):

  L (BufSpan 6 8) (HsTyVar "Int") :: LHsType GhcPs

And the comments are represented like this (pseudo-code):

  L (BufSpan 11 35) (HdkCommentPrev "comment on argument")
  L (BufSpan 46 69) (HdkCommentPrev "comment on result")

So when we are traversing the AST and 'addHaddock' is applied to HsTyVar "Int",
how does it know to associate it with "comment on argument" but not with
"comment on result"?

The trick is to look in the space between syntactic elements. In the example above,
the location range in which we search for HdkCommentPrev is as follows:

  f :: Int████████████████████████
   ████Bool -- ^ comment on result

We search for comments after  HsTyVar "Int"  and until the next syntactic
element, in this case  HsTyVar "Bool".

Ignoring the "->" allows us to accommodate alternative coding styles:

  f :: Int ->   -- ^ comment on argument
       Bool     -- ^ comment on result

Sometimes we also need to take indentation information into account.
Compare the following examples:

    class C a where
      f :: a -> Int
      -- ^ comment on f

    class C a where
      f :: a -> Int
    -- ^ comment on C

Notice how "comment on f" and "comment on C" differ only by indentation level.

Therefore, in order to know the location range in which the comments are applicable
to a syntactic elements, we need three nuggets of information:
  1. lower bound on the BufPos of a comment
  2. upper bound on the BufPos of a comment
  3. minimum indentation level of a comment

This information is represented by the 'LocRange' type.

In order to propagate this information, we have the 'HdkA' applicative.
'HdkA' is defined as follows:

  data HdkA a = HdkA (Maybe BufSpan) (HdkM a)

The first field contains a 'BufSpan', which represents the location
span taken by a syntactic element:

  addHaddock (L bufSpan ...) = HdkA (Just bufSpan) ...

The second field, 'HdkM', is a stateful computation that looks up Haddock
comments in the specified location range:

  HdkM a ≈
       LocRange                  -- The allowed location range
    -> [PsLocated HdkComment]    -- Unallocated comments
    -> (a,                       -- AST with comments inserted into it
        [PsLocated HdkComment])  -- Leftover comments

The 'Applicative' instance for 'HdkA' is defined in such a way that the
location range of every computation is defined by its neighbours:

  addHaddock aaa <*> addHaddock bbb <*> addHaddock ccc

Here, the 'LocRange' passed to the 'HdkM' computation of  addHaddock bbb
is determined by the BufSpan recorded in  addHaddock aaa  and  addHaddock ccc.

This is why it's important to traverse the AST in the order of the concrete
syntax. In the example above we assume that  aaa, bbb, ccc  are ordered by location:

  * getBufSpan (getLoc aaa) < getBufSpan (getLoc bbb)
  * getBufSpan (getLoc bbb) < getBufSpan (getLoc ccc)

Violation of this assumption would lead to bugs, and care must be taken to
traverse the AST correctly. For example, when dealing with class declarations,
we have to use 'flattenBindsAndSigs' to traverse it in the correct order.
-}

-- ----------------------------------------------------------------------------
-- @nonassertable attachment
-- ----------------------------------------------------------------------------

-- A mark is attached to the nearest following top-level or section-level
-- construct, whatever it is: a definition honours it, and the typechecker
-- reports it on anything else ('L4.TypeCheck', NonassertableOnNonDefinition),
-- so a misplaced one is loud rather than a warning CI never sees.
--
-- Where "above a definition" ends: at the definition's NAME line. A definition
-- with a GIVEN or GIVETH starts there, and a mark written between the GIVETH
-- and the MEANS is still above the name, so it counts (the fixity pass, which
-- this one was modelled on, treats that span as interior; for this mark that
-- would drop it with a warning). A mark after the name line is inside the body
-- and is a parser warning, as is one on the same line as the construct before
-- it (lineAnno takes the rest of the line, so such a mark would otherwise land
-- on the NEXT definition in silence), and one after the last construct.
--
-- A section claims the marks above its heading and up to the end of its own
-- GIVEN, on its own Anno, which the typechecker rejects: a section is not a
-- named step, and letting such a mark pass to the first definition below
-- would close a node its author did not name (review of 55249fc4c).
--
-- WHERE locals are not reached by this pass (PRESUMPTION-ASSERTION contract
-- §6 allows the mark on them; that half lands with the assertion slice), so a
-- mark inside a WHERE is reported as misplaced, and the warning says so.

type NonassertableWithSpan = WithSpan Nonassertable

data NonassertableWarning
  = NonassertableMissingLocation Nonassertable
  | NonassertableMisplaced NonassertableWithSpan
  | NonassertableSameLine NonassertableWithSpan
  | NonassertableSuperseded NonassertableWithSpan
  deriving stock (Generic, Eq, Show)
  deriving anyclass (SOP.Generic)

data NonassertableS = NonassertableS
  { nonassertables :: ![NonassertableWithSpan]
  , nonassertableWarnings :: ![NonassertableWarning]
  , nonassertableLastEnd :: !(Maybe SrcPos)
    -- ^ Where the previous construct ended, for the same-line check.
  }
  deriving stock (Generic, Eq, Show)
  deriving anyclass (SOP.Generic)

addNonassertableCommentsToAst :: HasNonassertable a => [Nonassertable] -> a -> (a, NonassertableS)
addNonassertableCommentsToAst nas ast =
  let
    (withSpan, missing) = foldl' go ([], []) nas
    go (located, miss) na = case rangeOf na of
      Nothing -> (located, na : miss)
      Just r  -> (WithSpan (fromSrcRange r) na : located, miss)
    initialS =
      NonassertableS
        { nonassertables = List.sortOn (.range.start) withSpan
        , nonassertableWarnings = fmap NonassertableMissingLocation missing
        , nonassertableLastEnd = Nothing
        }
    (ast', s) = runState (addNonassertable ast) initialS
  in
    ( ast'
    , s { nonassertables = []
        , nonassertableWarnings = fmap NonassertableMisplaced s.nonassertables <> s.nonassertableWarnings
        }
    )

renderNonassertableWarning :: NonassertableWarning -> Warning
renderNonassertableWarning = \ case
  NonassertableMissingLocation na -> NonassertableAnnotationNoLocation na
  NonassertableMisplaced na       -> NonassertableAnnotationMisplaced na
  NonassertableSameLine na        -> NonassertableAnnotationSameLine na
  NonassertableSuperseded na      -> NonassertableAnnotationSuperseded na

class HasNonassertable a where
  addNonassertable :: a -> State NonassertableS a

instance HasSrcRange n => HasNonassertable (Module n) where
  addNonassertable (MkModule uri ann sect) =
    MkModule uri ann <$> addNonassertable sect

instance HasSrcRange n => HasNonassertable (Section n) where
  addNonassertable (MkSection ann lbl maka mgiven decls) = do
    -- The module's root section has no heading and no GIVEN of its own; a
    -- headed section claims everything up to the end of its heading, or of
    -- its GIVEN when it has one.
    let headerEnd = maximumMay (mapMaybe (fmap (.end) . nodeSpan) [SomeSpan lbl, SomeSpan maka, SomeSpan mgiven])
    ann' <- case headerEnd of
      Nothing -> pure ann
      Just he -> claimNonassertableUpTo he ann
    decls' <- traverse addNonassertable decls
    pure $ MkSection ann' lbl maka mgiven decls'
   where
    maximumMay [] = Nothing
    maximumMay xs = Just (List.maximumBy (\ a b -> if posLt a b then LT else if a == b then EQ else GT) xs)

-- | A span-bearing thing of any type, for folding the header's parts together.
data SomeSpan = forall a. HasSrcRange a => SomeSpan a
instance HasSrcRange SomeSpan where
  rangeOf (SomeSpan a) = rangeOf a

instance HasSrcRange n => HasNonassertable (TopDecl n) where
  -- Every construct claims the marks before it, so that none leaks past to a
  -- later definition; which constructs may carry one is the typechecker's
  -- question. A definition carries the mark on its OWN Anno, where
  -- 'L4.Export.isNonassertableDecide' and the printer read it; the others
  -- carry it on the wrapper's, which the typechecker inspects, and they take
  -- every mark on them, above or among their lines, since each is an error.
  addNonassertable = \ case
    Declare ann decl  -> (\ a -> Declare a decl) <$> claimAll (nodeSpan decl) ann
    Decide ann (MkDecide dann tySig@(MkTypeSig _ givenSig _) appForm expr) ->
      (\ dann' -> Decide ann (MkDecide dann' tySig appForm expr))
        <$> claimNonassertable (nodeSpan (MkDecide dann tySig appForm expr)) (fmap (.start) (nodeSpan appForm)) (nodeSpan givenSig) dann
    Assume ann asm    -> (\ a -> Assume a asm) <$> claimAll (nodeSpan asm) ann
    Directive ann dir -> (\ a -> Directive a dir) <$> claimAll (nodeSpan dir) ann
    Import ann imp    -> (\ a -> Import a imp) <$> claimAll (nodeSpan imp) ann
    Section ann sect  -> Section ann <$> addNonassertable sect
    Timezone ann e    -> (\ a -> Timezone a e) <$> claimAll (nodeSpan e) ann
   where
    claimAll mspan ann = claimNonassertable mspan (fmap (.end) mspan) Nothing ann

-- | Claim every mark positioned before the construct ends. Those ending at or
-- before its head (the name line for a definition, the end otherwise) are
-- leading: the closest attaches, earlier stacked ones are superseded. A mark
-- at the end of the previous construct's last line is not on a line of its
-- own and is reported as such; those among a definition's GIVEN lines are
-- kept apart ('annNonassertableOnInputs'), each for the typechecker to refuse
-- on every surface; marks inside the body are misplaced.
claimNonassertable :: Maybe SrcSpan -> Maybe SrcPos -> Maybe SrcSpan -> Anno -> State NonassertableS Anno
claimNonassertable mspan mhead mgiven ann =
  case mspan of
    Nothing -> pure ann
    Just r -> do
      s <- get
      let headPos = maybe r.start id mhead
          (claimed, rest) = List.partition (\ na -> posLt na.range.start r.end) s.nonassertables
          (leading, interior) = List.partition (\ na -> posLe na.range.end headPos) claimed
          notOwnLine :: NonassertableWithSpan -> Bool
          notOwnLine na = maybe False (\ e -> na.range.start.line == e.line) s.nonassertableLastEnd
          -- On one of the GIVEN's lines: from its first token to the end of
          -- its last line. A mark on its own line after the GIVEN, or between
          -- GIVETH and the name line, is above the definition.
          inSignature :: NonassertableWithSpan -> Bool
          inSignature na = case mgiven of
            Just g -> posLe g.start na.range.start && na.range.start.line <= g.end.line
            Nothing -> False
          (sameLine, leading0) = List.partition notOwnLine leading
          (onInput, leading') = List.partition inSignature leading0
      put s { nonassertables = rest, nonassertableLastEnd = Just r.end }
      warnNa (fmap NonassertableMisplaced interior <> fmap NonassertableSameLine sameLine)
      let ann' = addNonassertableOnInputs (fmap (.payload) onInput) ann
      case reverse leading' of
        closest : superseded -> do
          warnNa (fmap NonassertableSuperseded superseded)
          pure (setNonassertable closest.payload ann')
        [] -> pure ann'

-- | A section's claim: every mark before the end of its header.
claimNonassertableUpTo :: SrcPos -> Anno -> State NonassertableS Anno
claimNonassertableUpTo he ann = do
  s <- get
  -- A mark at the end of the header's last line is on the header too.
  let (claimed, rest) = List.partition (\ na -> posLt na.range.start he || na.range.start.line == he.line) s.nonassertables
  put s { nonassertables = rest, nonassertableLastEnd = Just he }
  case reverse claimed of
    closest : superseded -> do
      warnNa (fmap NonassertableSuperseded superseded)
      pure (setNonassertable closest.payload ann)
    [] -> pure ann

warnNa :: [NonassertableWarning] -> State NonassertableS ()
warnNa ws = modify' (\ st -> st { nonassertableWarnings = ws <> st.nonassertableWarnings })

-- ----------------------------------------------------------------------------
-- @ends-because attachment
-- ----------------------------------------------------------------------------

-- Modelled on the @nonassertable pass above, and differing from it in one way:
-- it reaches the definitions in a WHERE or LET.
--
-- A mark is attached to the nearest following top-level, section-level or
-- local construct, whatever it is: a definition honours it, and the
-- typechecker reports it on anything else ('L4.TypeCheck', EndsBecauseOnNonDefinition),
-- so a misplaced one is loud rather than a warning CI never sees.
--
-- Where "above a definition" ends: at the definition's NAME line, as for
-- @nonassertable. A mark among the GIVEN lines is kept apart
-- ('annEndsBecauseOnInputs') for the typechecker to refuse, on every surface.
--
-- A top-level definition claims the marks above its name line, and then its
-- body is searched for WHERE and LET layers, in the order of the concrete
-- syntax. A local claims the marks written after whatever precedes it in its
-- layer (the body, for the first local of a WHERE; the LET keyword, for the
-- first of a LET; the previous local, for the rest) and before its own name
-- line, so a mark inside a body that is not above a local is never taken by a
-- local that happens to follow it. What no local claims is a parser warning
-- when the definition ends, as is a mark on the same line as the construct
-- before it, one after the last construct, and all but the closest of several
-- stacked above one construct.
--
-- The bindings a clause group was compiled to are not definitions the drafter
-- wrote, and claim nothing; a mark above a later clause is inside the group.

type EndsBecauseWithSpan = WithSpan EndsBecause

data EndsBecauseWarning
  = EndsBecauseMissingLocation EndsBecause
  | EndsBecauseMisplaced EndsBecauseWithSpan
  | EndsBecauseSameLine EndsBecauseWithSpan
  | EndsBecauseSuperseded EndsBecauseWithSpan
  deriving stock (Generic, Eq, Show)
  deriving anyclass (SOP.Generic)

data EndsBecauseS = EndsBecauseS
  { endsBecauses :: ![EndsBecauseWithSpan]
  , endsBecauseWarnings :: ![EndsBecauseWarning]
  , endsBecauseLastEnd :: !(Maybe SrcPos)
    -- ^ Where the previous top-level construct ended, for the same-line check.
  }
  deriving stock (Generic, Eq, Show)
  deriving anyclass (SOP.Generic)

addEndsBecauseCommentsToAst :: HasEndsBecause a => [EndsBecause] -> a -> (a, EndsBecauseS)
-- No mark, no work: nearly every file, and the descent would rebuild every body.
addEndsBecauseCommentsToAst [] ast = (ast, EndsBecauseS [] [] Nothing)
addEndsBecauseCommentsToAst ebs ast =
  let
    (withSpan, missing) = foldl' go ([], []) ebs
    go (located, miss) eb = case rangeOf eb of
      Nothing -> (located, eb : miss)
      Just r  -> (WithSpan (fromSrcRange r) eb : located, miss)
    initialS =
      EndsBecauseS
        { endsBecauses = List.sortOn (.range.start) withSpan
        , endsBecauseWarnings = fmap EndsBecauseMissingLocation missing
        , endsBecauseLastEnd = Nothing
        }
    (ast', s) = runState (addEndsBecause ast) initialS
  in
    ( ast'
    , s { endsBecauses = []
        , endsBecauseWarnings = fmap EndsBecauseMisplaced s.endsBecauses <> s.endsBecauseWarnings
        }
    )

renderEndsBecauseWarning :: EndsBecauseWarning -> Warning
renderEndsBecauseWarning = \ case
  EndsBecauseMissingLocation eb -> EndsBecauseAnnotationNoLocation eb
  EndsBecauseMisplaced eb       -> EndsBecauseAnnotationMisplaced eb
  EndsBecauseSameLine eb        -> EndsBecauseAnnotationSameLine eb
  EndsBecauseSuperseded eb      -> EndsBecauseAnnotationSuperseded eb

class HasEndsBecause a where
  addEndsBecause :: a -> State EndsBecauseS a

instance HasSrcRange n => HasEndsBecause (Module n) where
  addEndsBecause (MkModule uri ann sect) =
    MkModule uri ann <$> addEndsBecause sect

instance HasSrcRange n => HasEndsBecause (Section n) where
  addEndsBecause (MkSection ann lbl maka mgiven decls) = do
    -- As for @nonassertable: a headed section claims everything up to the end
    -- of its heading, or of its GIVEN when it has one, on its own Anno, which
    -- the typechecker rejects. The module's root section has neither.
    let headerEnd = latestPos (mapMaybe (fmap (.end) . nodeSpan) [SomeSpan lbl, SomeSpan maka, SomeSpan mgiven])
    ann' <- case headerEnd of
      Nothing -> pure ann
      Just he -> claimEndsBecauseUpTo he ann
    decls' <- traverse addEndsBecause decls
    pure $ MkSection ann' lbl maka mgiven decls'

-- | The latest of some positions.
latestPos :: [SrcPos] -> Maybe SrcPos
latestPos = \ case
  [] -> Nothing
  p : ps -> Just (foldl' (\ a b -> if posLt a b then b else a) p ps)

instance HasSrcRange n => HasEndsBecause (TopDecl n) where
  -- Every construct claims the marks before it, so that none leaks past to a
  -- later definition; which constructs may carry one is the typechecker's
  -- question. A definition carries the mark on its OWN Anno; the others carry
  -- it on the wrapper's, which the typechecker inspects.
  addEndsBecause = \ case
    Declare ann decl  -> (\ a -> Declare a decl) <$> claimAll (nodeSpan decl) ann
    Decide ann decide -> Decide ann <$> claimTopDecide decide
    Assume ann asm    -> (\ a -> Assume a asm) <$> claimAll (nodeSpan asm) ann
    Directive ann dir -> (\ a -> Directive a dir) <$> claimAll (nodeSpan dir) ann
    Import ann imp    -> (\ a -> Import a imp) <$> claimAll (nodeSpan imp) ann
    Section ann sect  -> Section ann <$> addEndsBecause sect
    Timezone ann e    -> (\ a -> Timezone a e) <$> claimAll (nodeSpan e) ann
   where
    claimAll mspan ann = case mspan of
      Nothing -> pure ann
      Just r -> do
        s <- get
        ann' <- claimEndsBecause Nothing s.endsBecauseLastEnd r.end Nothing ann
        modify' (\ st -> st { endsBecauseLastEnd = Just r.end })
        pure ann'

-- | A top-level definition: the marks above its name line, then its body, for
-- the locals in it, then a warning for each mark inside it that no local took.
claimTopDecide :: HasSrcRange n => Decide n -> State EndsBecauseS (Decide n)
claimTopDecide decide@(MkDecide dann tySig@(MkTypeSig _ givenSig _) appForm expr) =
  case nodeSpan decide of
    Nothing -> pure decide
    Just r -> do
      s <- get
      dann' <- claimEndsBecause Nothing s.endsBecauseLastEnd (nameLinePos r appForm) (nodeSpan givenSig) dann
      expr' <- addEndsBecause expr
      modify' \ st ->
        let (inside, rest) = List.partition (\ eb -> posLt eb.range.start r.end) st.endsBecauses
        in st { endsBecauses = rest
              , endsBecauseLastEnd = Just r.end
              , endsBecauseWarnings = fmap EndsBecauseMisplaced inside <> st.endsBecauseWarnings
              }
      pure (MkDecide dann' tySig appForm expr')

-- | Where a definition's name line begins: the lead of its application form.
nameLinePos :: HasSrcRange n => SrcSpan -> AppForm n -> SrcPos
nameLinePos r appForm = maybe r.start (.start) (nodeSpan appForm)

-- | Claim the marks that end at or before @headPos@ and start at or after
-- @mlower@ (when there is one). Of these, any on the line where the previous
-- construct ended (@msameLine@) is not on a line of its own and is reported
-- as such; any among a definition's GIVEN lines is kept apart
-- ('annEndsBecauseOnInputs'); the closest of the rest attaches and the
-- earlier ones are superseded.
claimEndsBecause :: Maybe SrcPos -> Maybe SrcPos -> SrcPos -> Maybe SrcSpan -> Anno -> State EndsBecauseS Anno
claimEndsBecause mlower msameLine headPos mgiven ann = do
  s <- get
  let above :: EndsBecauseWithSpan -> Bool
      above eb = posLe eb.range.end headPos && maybe True (\ l -> posLe l eb.range.start) mlower
      (leading, rest) = List.partition above s.endsBecauses
      notOwnLine :: EndsBecauseWithSpan -> Bool
      notOwnLine eb = maybe False (\ e -> eb.range.start.line == e.line) msameLine
      -- On one of the GIVEN's lines: from its first token to the end of its
      -- last line. A mark on its own line after the GIVEN, or between GIVETH
      -- and the name line, is above the definition.
      inSignature :: EndsBecauseWithSpan -> Bool
      inSignature eb = case mgiven of
        Just g -> posLe g.start eb.range.start && eb.range.start.line <= g.end.line
        Nothing -> False
      (sameLine, leading0) = List.partition notOwnLine leading
      (onInput, leading') = List.partition inSignature leading0
  put s { endsBecauses = rest }
  warnEb (fmap EndsBecauseSameLine sameLine)
  let ann' = addEndsBecauseOnInputs (fmap (.payload) onInput) ann
  case reverse leading' of
    closest : superseded -> do
      warnEb (fmap EndsBecauseSuperseded superseded)
      pure (setEndsBecause closest.payload ann')
    [] -> pure ann'

-- | A section's claim: every mark before the end of its header.
claimEndsBecauseUpTo :: SrcPos -> Anno -> State EndsBecauseS Anno
claimEndsBecauseUpTo he ann = do
  s <- get
  -- A mark at the end of the header's last line is on the header too.
  let (claimed, rest) = List.partition (\ eb -> posLt eb.range.start he || eb.range.start.line == he.line) s.endsBecauses
  put s { endsBecauses = rest, endsBecauseLastEnd = Just he }
  case reverse claimed of
    closest : superseded -> do
      warnEb (fmap EndsBecauseSuperseded superseded)
      pure (setEndsBecause closest.payload ann)
    [] -> pure ann

warnEb :: [EndsBecauseWarning] -> State EndsBecauseS ()
warnEb ws = modify' (\ st -> st { endsBecauseWarnings = ws <> st.endsBecauseWarnings })

-- | The locals of one WHERE or LET layer, each given the marks written above
-- it. @mbase@ is where the layer's first local can begin to be claimed from:
-- the end of the body for a WHERE, the start of the LET for a LET. Each local
-- also starts after every local before it, whatever order they are listed in.
claimLocals :: HasSrcRange n => Maybe SrcPos -> [LocalDecl n] -> State EndsBecauseS [LocalDecl n]
claimLocals mbase ds =
  for (zip ds spans) \ (ld, mspan) -> case mspan of
    Nothing -> pure ld
    Just r ->
      let earlierEnds = [ e.end | Just e <- spans, posLt e.start r.start ]
      in case latestPos (maybeToList mbase <> earlierEnds) of
           Nothing -> pure ld
           Just lower -> claimLocal lower ld
 where
  spans = fmap nodeSpan ds

claimLocal :: HasSrcRange n => SrcPos -> LocalDecl n -> State EndsBecauseS (LocalDecl n)
claimLocal lower = \ case
  LocalDecide ann decide@(MkDecide dann tySig@(MkTypeSig _ givenSig _) appForm expr)
    | isJust (view annPmSynthetic dann) -> pure (LocalDecide ann decide)
    | Just r <- nodeSpan decide -> do
        dann' <- claimEndsBecause (Just lower) (Just lower) (nameLinePos r appForm) (nodeSpan givenSig) dann
        pure (LocalDecide ann (MkDecide dann' tySig appForm expr))
  LocalAssume ann asm
    | Just r <- nodeSpan asm -> do
        ann' <- claimEndsBecause (Just lower) (Just lower) r.end Nothing ann
        pure (LocalAssume ann' asm)
  ld -> pure ld

-- | Below a local's own marks: its body, which may hold layers of its own.
descendLocal :: HasSrcRange n => LocalDecl n -> State EndsBecauseS (LocalDecl n)
descendLocal = \ case
  LocalDecide ann (MkDecide dann tySig appForm expr) ->
    LocalDecide ann . MkDecide dann tySig appForm <$> addEndsBecause expr
  LocalAssume ann asm -> pure (LocalAssume ann asm)

-- | The descent is /structural and exhaustive/, mirroring 'HasDesc' @(Expr n)@
-- (see the note there on why a wildcard is not allowed): a WHERE or LET can
-- sit anywhere an expression can, and one nested inside an @IF@ arm must not
-- drop its locals' marks without a word.
instance HasSrcRange n => HasEndsBecause (Expr n) where
  addEndsBecause = \ case
    And        ann e1 e2 -> And        ann <$> addEndsBecause e1 <*> addEndsBecause e2
    Or         ann e1 e2 -> Or         ann <$> addEndsBecause e1 <*> addEndsBecause e2
    RAnd       ann e1 e2 -> RAnd       ann <$> addEndsBecause e1 <*> addEndsBecause e2
    ROr        ann e1 e2 -> ROr        ann <$> addEndsBecause e1 <*> addEndsBecause e2
    Implies    ann e1 e2 -> Implies    ann <$> addEndsBecause e1 <*> addEndsBecause e2
    Equals     ann e1 e2 -> Equals     ann <$> addEndsBecause e1 <*> addEndsBecause e2
    Plus       ann e1 e2 -> Plus       ann <$> addEndsBecause e1 <*> addEndsBecause e2
    Minus      ann e1 e2 -> Minus      ann <$> addEndsBecause e1 <*> addEndsBecause e2
    Times      ann e1 e2 -> Times      ann <$> addEndsBecause e1 <*> addEndsBecause e2
    DividedBy  ann e1 e2 -> DividedBy  ann <$> addEndsBecause e1 <*> addEndsBecause e2
    Modulo     ann e1 e2 -> Modulo     ann <$> addEndsBecause e1 <*> addEndsBecause e2
    Cons       ann e1 e2 -> Cons       ann <$> addEndsBecause e1 <*> addEndsBecause e2
    Leq        ann e1 e2 -> Leq        ann <$> addEndsBecause e1 <*> addEndsBecause e2
    Geq        ann e1 e2 -> Geq        ann <$> addEndsBecause e1 <*> addEndsBecause e2
    Lt         ann e1 e2 -> Lt         ann <$> addEndsBecause e1 <*> addEndsBecause e2
    Gt         ann e1 e2 -> Gt         ann <$> addEndsBecause e1 <*> addEndsBecause e2
    Not        ann e     -> Not        ann <$> addEndsBecause e
    Proj       ann e n   -> (\ e' -> Proj ann e' n) <$> addEndsBecause e
    Lam        ann sig b -> Lam        ann sig <$> addEndsBecause b
    App        ann n es  -> App        ann n <$> traverse addEndsBecause es
    AppNamed   ann n es o -> (\ es' -> AppNamed ann n es' o) <$> traverse addEndsBecause es
    Update     ann b es target ->
      (\ b' es' -> Update ann b' es' target) <$> addEndsBecause b <*> traverse addEndsBecause es
    Phrase     ann es    -> Phrase     ann <$> traverse addEndsBecause es
    IfThenElse ann c t e -> IfThenElse ann <$> addEndsBecause c <*> addEndsBecause t <*> addEndsBecause e
    MultiWayIf ann gs e  -> MultiWayIf ann <$> traverse addEndsBecause gs <*> addEndsBecause e
    Regulative ann d     -> Regulative ann <$> addEndsBecause d
    Ended      ann ends part next -> Ended ann <$> traverse addEndsBecause ends <*> addEndsBecause part <*> traverse addEndsBecause next
    Consider   ann e bs  -> Consider   ann <$> addEndsBecause e <*> traverse addEndsBecause bs
    Lit        ann lit   -> pure (Lit ann lit)
    Percent    ann e     -> Percent    ann <$> addEndsBecause e
    List       ann es    -> List       ann <$> traverse addEndsBecause es
    Where ann b ds -> do
      b' <- addEndsBecause b
      ds' <- claimLocals (fmap (.end) (nodeSpan b)) ds
      ds'' <- traverse descendLocal ds'
      pure (Where ann b' ds'')
    expr@(LetIn ann ds b)
      -- A group of clauses lowered to a LET has no definition the drafter
      -- wrote among its bindings ('bindsLaterClauses'), so none claims a mark.
      | bindsLaterClauses ds -> do
          ds' <- traverse descendLocal ds
          b' <- addEndsBecause b
          pure (LetIn ann ds' b')
      | otherwise -> do
          ds' <- claimLocals (fmap (.start) (nodeSpan expr)) ds
          ds'' <- traverse descendLocal ds'
          b' <- addEndsBecause b
          pure (LetIn ann ds'' b')
    Event      ann e     -> Event      ann <$> addEndsBecause e
    Fetch      ann e     -> Fetch      ann <$> addEndsBecause e
    Env        ann e     -> Env        ann <$> addEndsBecause e
    Post       ann u h b -> Post       ann <$> addEndsBecause u <*> addEndsBecause h <*> addEndsBecause b
    Record     ann mp c v off mh ->
      Record ann <$> traverse addEndsBecause mp <*> addEndsBecause c <*> addEndsBecause v
             <*> pure off <*> traverse addEndsBecause mh
    ReadCell   ann mp off mode c ->
      (\ mp' c' -> ReadCell ann mp' off mode c')
        <$> traverse addEndsBecause mp <*> addEndsBecause c
    Concat     ann es    -> Concat     ann <$> traverse addEndsBecause es
    AsString   ann e     -> AsString   ann <$> addEndsBecause e
    Breach     ann mp mr -> Breach     ann <$> traverse addEndsBecause mp <*> traverse addEndsBecause mr
    Refuse     ann msg   -> Refuse     ann <$> addEndsBecause msg
    Inert      ann t c   -> pure (Inert ann t c)
    Lifecycle  ann p     -> pure (Lifecycle ann p)
    ReadNorm   ann w mk mp m con n b asOf ->
      (\ mp' asOf' -> ReadNorm ann w mk mp' m con n b asOf')
        <$> traverse addEndsBecause mp <*> traverse addEndsBecause asOf

instance HasSrcRange n => HasEndsBecause (GuardedExpr n) where
  addEndsBecause (MkGuardedExpr ann g r) = MkGuardedExpr ann <$> addEndsBecause g <*> addEndsBecause r

instance HasSrcRange n => HasEndsBecause (Branch n) where
  addEndsBecause (MkBranch ann lhs e) = MkBranch ann <$> addEndsBecause lhs <*> addEndsBecause e

instance HasSrcRange n => HasEndsBecause (BranchLhs n) where
  addEndsBecause = \ case
    When      ann p -> When ann <$> addEndsBecause p
    Otherwise ann   -> pure (Otherwise ann)

instance HasSrcRange n => HasEndsBecause (Pattern n) where
  addEndsBecause = \ case
    PatVar  ann n     -> pure (PatVar ann n)
    PatApp  ann n ps  -> PatApp ann n <$> traverse addEndsBecause ps
    PatCons ann h t   -> PatCons ann <$> addEndsBecause h <*> addEndsBecause t
    PatExpr ann e     -> PatExpr ann <$> addEndsBecause e
    PatLit  ann lit   -> pure (PatLit ann lit)

instance HasSrcRange n => HasEndsBecause (NamedExpr n) where
  addEndsBecause (MkNamedExpr ann n e) = MkNamedExpr ann n <$> addEndsBecause e

instance HasSrcRange n => HasEndsBecause (Deonton n) where
  addEndsBecause (MkDeonton ann subj act opens due mUntil mjoin hence lest) =
    MkDeonton ann
      <$> addEndsBecause subj
      <*> addEndsBecause act
      <*> traverse addEndsBecause opens
      <*> traverse addEndsBecause due
      <*> traverse addEndsBecause mUntil
      <*> traverse addEndsBecause mjoin
      <*> traverse addEndsBecause hence
      <*> traverse addEndsBecause lest

instance HasSrcRange n => HasEndsBecause (Join n) where
  addEndsBecause = \ case
    JoinOnce ann th due -> JoinOnce ann th <$> traverse addEndsBecause due
    JoinUpon ann ue due -> JoinUpon ann ue <$> traverse addEndsBecause due

instance HasSrcRange n => HasEndsBecause (Deadline n) where
  addEndsBecause = \ case
    MkDeadline ann d ma -> MkDeadline ann <$> addEndsBecause d <*> traverse addEndsBecause ma
    MkBefore ann e      -> MkBefore ann <$> addEndsBecause e

instance HasSrcRange n => HasEndsBecause (Opening n) where
  addEndsBecause (MkOpening ann d ma) = MkOpening ann <$> addEndsBecause d <*> traverse addEndsBecause ma

instance HasSrcRange n => HasEndsBecause (Ending n) where
  addEndsBecause = \ case
    EndsUpon ann acts next -> EndsUpon ann <$> traverse addEndsBecause acts <*> traverse addEndsBecause next
    EndsOnDay ann day notice back next -> EndsOnDay ann <$> addEndsBecause day <*> traverse addEndsBecause notice <*> traverse addEndsBecause back <*> traverse addEndsBecause next

instance HasSrcRange n => HasEndsBecause (EndingAct n) where
  addEndsBecause (MkEndingAct ann who act opens due) =
    MkEndingAct ann <$> addEndsBecause who <*> addEndsBecause act <*> traverse addEndsBecause opens <*> traverse addEndsBecause due

instance HasSrcRange n => HasEndsBecause (LastDay n) where
  addEndsBecause = \ case
    OnDay ann e       -> OnDay ann <$> addEndsBecause e
    AfterLength ann e -> AfterLength ann <$> addEndsBecause e

instance HasSrcRange n => HasEndsBecause (EndingActor n) where
  addEndsBecause = \ case
    OneParty ann e -> OneParty ann <$> addEndsBecause e
    AnyParty ann   -> pure (AnyParty ann)

instance HasSrcRange n => HasEndsBecause (Filter n) where
  addEndsBecause (Who ann e)   = Who ann <$> addEndsBecause e
  addEndsBecause (Whose ann e) = Whose ann <$> addEndsBecause e

instance HasSrcRange n => HasEndsBecause (Anchor n) where
  addEndsBecause = \ case
    AnchorAt ann e -> AnchorAt ann <$> addEndsBecause e
    a              -> pure a

instance HasSrcRange n => HasEndsBecause (Subject n) where
  addEndsBecause = \ case
    Party ann party -> Party ann <$> addEndsBecause party
    Every ann mCast v mRoll mFilter ->
      Every ann mCast v <$> traverse addEndsBecause mRoll <*> traverse addEndsBecause mFilter

instance HasSrcRange n => HasEndsBecause (RAction n) where
  addEndsBecause (MkAction ann modal act provided) =
    MkAction ann modal <$> addEndsBecause act <*> traverse addEndsBecause provided

instance HasSrcRange n => HasEndsBecause (Event n) where
  addEndsBecause (MkEvent ann party act timestamp atFirst) =
    (\ party' act' timestamp' -> MkEvent ann party' act' timestamp' atFirst)
      <$> addEndsBecause party <*> addEndsBecause act <*> addEndsBecause timestamp
