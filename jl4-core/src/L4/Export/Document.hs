-- | Deterministic L4 -> document IR for the "Render" tab.
--
-- Walks a typechecked 'Module' (plus its resolved import dependencies) into a
-- 'Document': a hierarchical, presentation-neutral IR that the TypeScript layer
-- (and the @l4 render@ CLI) renders to HTML, Akoma Ntoso XML and PDF.
--
-- The body of each rule is a recursive 'Clause' tree, so nested
-- @IF/THEN/ELSE@, @CONSIDER@ case-splits, @AND@/@OR@ chains and deontic
-- @PARTY … MUST …@ rules render as an indented outline rather than one
-- run-on sentence.
--
-- Other behaviours: directives are never rendered; unreachable imported
-- material and directive-only test fixtures are dropped (unless
-- 'dropUnused' is off); L4 @SECTION@ nesting is preserved; the document
-- title is taken from the leading section.
module L4.Export.Document
  ( -- * Public IR
    Document (..)
  , DocSection (..)
  , DocGroup (..)
  , Block (..)
  , Clause (..)
  , UnitKind (..)
  , RenderedAs (..)
    -- * Plan
  , ExportPlan (..)
  , PlanModule (..)
  , PlanUnit (..)
    -- * Configuration
  , ExportConfig (..)
  , ChosenModal (..)
  , Disposition (..)
  , defaultExportConfig
  , hiddenImports
  , mixfixHeadingsFromRegistry
  , mixfixPatternsFromRegistry
  , MixfixSlot (..)
    -- * Names
  , spaceCamel
    -- * Entry points
  , buildDocument
  , withModalWords
  , buildPlan
  ) where

import Base

import qualified Base.Text as Text
import Data.Time (fromGregorianValid)
import Data.Aeson ((.=))
import qualified Data.Aeson as Aeson
import Data.Char (isAlphaNum, isDigit, isLower, isUpper, toLower, toUpper)
import qualified Data.List as List
import Data.List.Split (chunksOf)
import qualified Data.Map.Strict as Map
import Data.Ratio (denominator, numerator)
import qualified Data.Set as Set
import Optics (cosmosOf, gplate, toListOf, (%), (^.))

import L4.Annotation (emptyAnno, rangeOf)
import L4.Lexer (ModalWords, chosenModalWord, defaultModalWord, noModalWords, nullModalWords)
import L4.Parser.SrcSpan (SrcRange)
import L4.Desugar (carameliseExpr, carameliseNode)
import L4.Export (isExportedDecide)
import L4.Mixfix (MixfixInfo (..), MixfixPatternToken (..))
import L4.Nlg (Linearize, daydateLiteral, mixfixTokens, markedLinearizer, markFrame, possessiveOf, stripFrameMarks, NlgFnInfo (..), nlgFnInfo, constantWordings, constantSlots, constantSlotsInside, textNlg, sentenceForUse, inlineActWordings, substituteNlgCallMarked, renderNlgWith, normalizeWs, oxford)
import qualified L4.Nlg as Nlg
import L4.Syntax
import L4.Names (isSectionBinderElaboration, sectionGivenNames, stripSectionBinderElaborations)
import L4.TypeCheck.Environment (booleanUnique, datetimeUnique, dateUnique, listUnique, maybeUnique, numberUnique, stringUnique, timeUnique)
import L4.TypeCheck.Types (CheckInfo (..), FunTypeSig (..), MixfixRegistry (..))
import L4.Utils.Ratio (prettyRatio)

-- ----------------------------------------------------------------------------
-- Configuration
-- ----------------------------------------------------------------------------

-- | What the document does with a unit from an imported module.
--
-- 'Hidden' is the one to reach for when a reader unticks an import. The module
-- stays in the dependency list, so a rule that calls it still reads its @\@nlg@
-- sentences and its records still have their fields; only its own text is left
-- out. Taking the module out of the list instead changes how the document's own
-- rules read.
data Disposition = Inline | Reference | Exclude | Hidden
  deriving stock (Eq, Show, Generic)

data ExportConfig = MkExportConfig
  { dropUnused         :: !Bool
  , moduleDispositions :: !(Map.Map NormalizedUri Disposition)
  , unitDispositions   :: !(Map.Map Unique Disposition)
  , mixfixHeadings     :: !(Map.Map Unique Text)
    -- ^ Precomputed prose headings for mixfix functions, keyed by the
    -- function's 'Unique'. Name resolution discards the mixfix pattern, so
    -- these are derived from the typechecker's 'MixfixRegistry' (via
    -- 'mixfixHeadingsFromRegistry') and threaded in by the caller.
  , mixfixPatterns     :: !(Map.Map Unique [MixfixSlot])
    -- ^ The pattern of every mixfix function, keyed by the function's
    -- 'Unique', so a call is laid out as its definition declares it whatever
    -- name the call reached the renderer under ('mixfixPatternsFromRegistry').
  , modalWords         :: !ModalWords
    -- ^ The words the module being rendered chose for its modals
    -- ('declaredModalWords' of ITS token stream, and of no other module's).
    -- Applied to the finished document, to every rule in it, imported ones
    -- included: one document has one set of words ('withModalWords').
  }
  deriving stock (Show, Generic)

-- | One token of a mixfix pattern: a keyword, or the argument in that position
-- of the call.
data MixfixSlot = SlotWord !Text | SlotArg !Int
  deriving stock (Show, Eq, Generic)

defaultExportConfig :: ExportConfig
defaultExportConfig = MkExportConfig
  { dropUnused         = True
  , moduleDispositions = Map.empty
  , unitDispositions   = Map.empty
  , mixfixHeadings     = Map.empty
  , mixfixPatterns     = Map.empty
  , modalWords         = noModalWords
  }

-- | Hide every imported module but those a caller asks to show, by file name
-- without its extension. A document's own rules read the same either way.
hiddenImports :: (Text -> Bool) -> [Module Resolved] -> Map.Map NormalizedUri Disposition
hiddenImports shown deps = Map.fromList
  [ (uri, Hidden) | MkModule _ uri _ <- deps, not (shown (moduleLabel uri)) ]

-- ----------------------------------------------------------------------------
-- Public IR
-- ----------------------------------------------------------------------------

data UnitKind = RuleUnit | TypeUnit | AssumptionUnit
  deriving stock (Eq, Show, Generic)

data RenderedAs
  = RenderedInline
  | RenderedReference { forced :: !Bool }
  deriving stock (Eq, Show, Generic)

-- | A modal word the module chose, in place of the default for that modal, and
-- what set it. The setting is the line that chose it (@\@modals@ today); a
-- later dialect would name itself here, so that a reader of the output can tell
-- a default from a chosen word, and one chosen word from another.
data ChosenModal = MkChosenModal
  { word    :: !Text
  , setting :: !Text
  }
  deriving stock (Eq, Show, Generic)

-- | The recursive body of a rule.
data Clause
  = CLeaf Text                                 -- ^ a terminal sentence (prose / formula)
  | CFields [(Text, Text)]                     -- ^ label/value rows (record decl or literal)
  | CAll [Clause]                              -- ^ all of the following hold (AND)
  | CAny [Clause]                              -- ^ any of the following holds (OR)
  | CIf [(Text, Clause)] (Maybe Clause)        -- ^ if c1 then …; else if c2 …; else …
  | CCases Text [(Text, Clause)]               -- ^ consider <subject>: when <pattern> -> …
  | CDeontic Text Text (Maybe ChosenModal) Text
                                               -- ^ party, modal, the word the module chose for it (if
                                               --   it chose one), action. The modal is the default word
                                               --   for it ("must", "must not", "may", "shall") and
                                               --   stays so: what the clause is does not depend on the
                                               --   word printed for it, and 'consequenceWords' reads
                                               --   the modal, not the word.
             (Maybe Text)                      -- ^ the window, with its own prepositions: "within 30",
                                               --   "within 30 of the join", "after 3, within 30 of that"
                                               --   (the re-anchored window, EVERY-EACH-QUANTIFIER-SPEC
                                               --   §5.1.2.2), "after 3", "before 30 June" (§5.1.2),
                                               --   "immediately" (WITHIN 0); 'Nothing' for no window
             (Maybe Clause)                    -- ^ provided-that
             (Maybe Clause)                    -- ^ hence (on compliance)
             (Maybe Clause)                    -- ^ lest (on breach)
  | CChain Text [Text]                         -- ^ a long arithmetic chain
                                               --   (sum/product/…): a lead-in
                                               --   ("the sum of the following")
                                               --   and one pre-rendered line per
                                               --   operand
  | CTable [Text] [[Clause]]                   -- ^ a list of same-typed records:
                                               --   column headings + rows of cells
  | CWhere Clause [(Text, Text, Clause)]       -- ^ a rule body, plus its local
                                               --   WHERE / LET definitions, each a
                                               --   (heading, connector, body) triple
  | CLed Text Clause                           -- ^ a list, led by these words
  | CLeadIn Text Clause                        -- ^ a list, led by the provision's
                                               --   own words, which replace the
                                               --   rule's connector
  | CLabel Text Clause                         -- ^ a list entry with the label the
                                               --   provision gives it
  deriving stock (Show, Generic)

data Block = MkBlock
  { blockId           :: !Text
  , blockKind         :: !UnitKind
  , blockHeading      :: !Text
  , blockSentence     :: !(Maybe Text)
    -- ^ The rule's @\@nlg@ sentence, read in place of the heading. The heading
    -- stays the rule's name, which is what a reference to it links by.
  , blockConnector    :: !Text        -- ^ "means", "holds if", "provides that", "equals"
  , blockBody         :: !Clause
  , blockRenderedAs   :: !RenderedAs
  , blockCitation     :: !(Maybe Text)
  , blockSources      :: ![Text]      -- ^ the rule's @\@ref@ citations
  , blockIsData       :: !Bool        -- ^ a constant, with no inputs and no logic
  , blockSourceModule :: !Text
  , blockImported     :: !Bool
  }
  deriving stock (Show, Generic)

data DocGroup = MkDocGroup
  { groupLabel  :: !(Maybe Text)
  , groupLead   :: !(Maybe Text)   -- ^ words that open the group
  , groupBlocks :: ![Block]
  }
  deriving stock (Show, Generic)

data DocSection = MkDocSection
  { sectionNumber  :: !Text
  , sectionHeading :: !(Maybe Text)
  , sectionGroups  :: ![DocGroup]
  , sectionSubs    :: ![DocSection]
  }
  deriving stock (Show, Generic)

data Document = MkDocument
  { docTitle    :: !Text
  , docSections :: ![DocSection]
  }
  deriving stock (Show, Generic)

-- ----------------------------------------------------------------------------
-- Plan IR
-- ----------------------------------------------------------------------------

data PlanUnit = MkPlanUnit
  { planId        :: !Text
  , planKind      :: !UnitKind
  , planHeading   :: !Text
  , planReachable :: !Bool
  , planDefault   :: !Disposition
  }
  deriving stock (Show, Generic)

data PlanModule = MkPlanModule
  { planModuleUri    :: !Text
  , planModuleLabel  :: !Text
  , planModuleIsMain :: !Bool
  , planUnits        :: ![PlanUnit]
  }
  deriving stock (Show, Generic)

data ExportPlan = MkExportPlan
  { planMainModule :: !Text
  , planModules    :: ![PlanModule]
  }
  deriving stock (Show, Generic)

-- ----------------------------------------------------------------------------
-- Internal: renderable units
-- ----------------------------------------------------------------------------

data UnitDecl
  = UDecide  (Decide Resolved)
  | UDeclare (Declare Resolved)
  | UAssume  (Assume Resolved)

data Unit = MkUnit
  { uPrimary :: !Unique
  , uModule  :: !NormalizedUri
  , uKind    :: !UnitKind
  , uHeading :: !Text
  , uDefs    :: !(Set.Set Unique)
  , uRefs    :: !(Set.Set Unique)
  , uDecl    :: !UnitDecl
  , uTopAnno :: !Anno
    -- ^ The declaration's outer annotation: a @\@ref@ written above a rule lands
    -- here, the first node it reaches, and not on the rule.
  , uCalls   :: !(Set.Set Unique)
    -- ^ The head of every rule that has a herald: a named-argument call to one of
    -- these is a call, not a record construction ('decideRendering'). Empty until
    -- 'allUnits' fills it.
  , uReading :: !Reading
    -- ^ What phrasing this unit's body needs to know of the rest of the document.
    -- Empty until 'allUnits' fills it.
  }

-- | What a rule's body is read against: the other rules and records of the
-- document.
--
-- This is what is known of them from their definitions, by type and by shape.
-- A rendering rule never looks for a verb or an adjective in a name to decide how
-- to read it: a name is the author's, and an author who wants other words for it
-- writes them as an @\@nlg@.
data Reading = MkReading
  { rdHeralds    :: !NlgFnInfo
  , rdRules      :: !(Map.Map Unique Bool)
    -- ^ Every rule, and whether it gives a BOOLEAN.
  , rdBoolFields :: !(Set.Set Unique)
  , rdMixfix     :: !(Map.Map Unique [MixfixSlot])
    -- ^ The pattern of every mixfix function ('mixfixPatterns').
  , rdBlanks     :: !(Set.Set Text)
    -- ^ How this rule's own inputs of a built-in type read, so that one in a slot
    -- of a pattern can read as a blank.
  , rdSectionBlanks :: !(Set.Set Text)
    -- ^ The names of the inputs, of a built-in type, of the section GIVENs a rule
    -- sits under: its own section's and every enclosing one's ('extractUnits').
    -- The rule reads them as inputs of its own, so in a slot they read as blanks
    -- too ('slotText'). By name: a reference to one resolves to the checker's
    -- elaboration of it, which the document has stripped.
  , rdGlosses    :: !(Map.Map Unique Text)
    -- ^ What an input of type BOOLEAN that carries an @\@nlg@ wording reads as,
    -- where the input is read as a condition ('glossConditions').
  , rdNested     :: !(Set.Set SrcRange)
    -- ^ Where the expression being read has something that reads as more than
    -- one thing ('isCompoundNode', 'nestedCalls'). The rewrite works from the
    -- leaves up, so by the time a mixfix call fills its slots such an argument
    -- may already be text; this is how 'slotArg' still knows what it was.
  , rdSectionInputs :: !(Set.Set Unique)
    -- ^ The inputs of the section GIVENs a rule sits under.
  , rdInputs     :: !(Map.Map Unique InputWords)
    -- ^ Every input the rule being read can read, its own and the sections', for
    -- 'readInputs'.
  }

noReading :: Reading
noReading = MkReading (nlgFnInfo []) Map.empty Set.empty Map.empty Set.empty Set.empty Map.empty Set.empty Set.empty Map.empty

-- | An input a rule can read, as far as telling it from the others goes.
data InputWords = MkInputWords
  { iwName    :: !Text
    -- ^ How it reads by its name.
  , iwWording :: !(Maybe Text)
    -- ^ How it reads by its wording, where it has one that is read: a rule's
    -- input of type BOOLEAN, or a section GIVEN's input.
  , iwSection :: !(Maybe Bool)
    -- ^ For a section GIVEN's input: whether its wording names a constant.
  }

extractUnits :: Module Resolved -> [Unit]
extractUnits (MkModule _ _ section) = goSection (Set.empty, Set.empty) section
 where
  -- The scope carries the section GIVEN inputs a declaration can read: its own
  -- section's and every enclosing one's.
  goSection (scope, inputs) (MkSection _ _ _ mgiven decls) =
    concatMap (goDecl (scope <> givenScalarNames mgiven, inputs <> givenUniques mgiven)) decls
  givenUniques = maybe Set.empty \ (MkGivenSig _ names) ->
    Set.fromList [ getUnique r | MkOptionallyTypedName _ r _ _ <- names ]
  goDecl :: (Set.Set Text, Set.Set Unique) -> TopDecl Resolved -> [Unit]
  goDecl scope = \case
    Decide ann d  -> [mkUnit scope ann RuleUnit (decideApp d) (UDecide d)]
    Declare ann d -> [mkUnit scope ann TypeUnit (declareApp d) (UDeclare d)]
    Assume ann a  -> [mkUnit scope ann AssumptionUnit (assumeApp a) (UAssume a)]
    Section _ s -> goSection scope s
    Directive{} -> []
    Import{}    -> []
    Timezone{}  -> []
  mkUnit (scope, inputs) ann kind appHead decl =
    MkUnit
      { uPrimary = getUnique appHead
      , uModule  = (getUnique appHead).moduleUri
      , uKind    = kind
      , uHeading = resolvedText appHead
      , uDefs    = definedIn decl
      , uRefs    = referencedIn decl
      , uDecl    = decl
      , uTopAnno = ann
      , uCalls   = Set.empty
      , uReading = noReading { rdSectionBlanks = scope, rdSectionInputs = inputs }
      }

-- | The rules under WHERE and LET anywhere in a module's rules.
localDecides :: Module Resolved -> [Decide Resolved]
localDecides m = concatMap locals (foldTopLevelDecides (: []) m)
 where
  locals (MkDecide _ _ _ body) =
    [ d
    | e <- toListOf (cosmosOf (gplate @(Expr Resolved))) body
    , LocalDecide _ d <- case e of
        Where _ _ ds -> ds
        LetIn _ ds _ -> ds
        _            -> []
    ]

-- | All renderable units across the open module and its dependencies, with
-- mixfix headings fixed up and @\@nlg@ calls expanded.
allUnits :: Map.Map Unique Text -> Map.Map Unique [MixfixSlot] -> Map.Map Unique InputWords -> Module Resolved -> [Module Resolved] -> [Unit]
allUnits headings patterns sections mainModule deps =
  let mods  = mainModule : deps
      fnInfo = nlgFnInfo mods
      -- The constructors with a wording are read by a slot that names one, and
      -- are not calls.
      info  = fnInfo <> constantWordings mods
      ctors = recordCtorFields mods
      -- Told apart from a record's constructor by what the head resolved to, not
      -- by its name: a record can be named like a rule that has a herald.
      calls = Map.keysSet fnInfo.nlgSentences <> fnInfo.nlgLeadIns
      reading = MkReading info (ruleResults mods) (booleanFields mods) patterns
                  Set.empty Set.empty Map.empty Set.empty Set.empty Map.empty
      -- A rule under WHERE or LET has no entry in the table, so a call of it reads
      -- the sentence off the name: take the markers out of that, and read its
      -- constants ('sentenceForUse').
      offName = Map.fromList
        [ (getUnique n, Just nlg)
        | m <- mods
        , d@(MkDecide _ _ (MkAppForm _ n _ _) _) <- localDecides m
        , Just nlg <- [sentenceForUse info d]
        ]
  in map (\u -> (mapUnitBody (rewordUses offName . inlineActWordings info . normalizePositionalRecords ctors) . fixMixfixHeading headings $ u)
                  { uCalls = calls, uReading = reading { rdSectionBlanks = u.uReading.rdSectionBlanks
                                                       , rdSectionInputs = u.uReading.rdSectionInputs
                                                       , rdInputs = Map.restrictKeys sections
                                                           (u.uReading.rdSectionInputs <> u.uRefs) } })
       (extractUnits mainModule <> concatMap extractUnits deps)

-- | Every rule and whether it gives a BOOLEAN, keyed by the definition a call
-- resolves to.
ruleResults :: [Module Resolved] -> Map.Map Unique Bool
ruleResults mods = Map.fromList
  [ (getUnique n, returnsBoolean tysig)
  | m <- mods
  , Decide _ (MkDecide _ tysig (MkAppForm _ n _ _) _) <- topDeclsRec m
  ]

-- | The record fields of type BOOLEAN. Such a field states something about its
-- record, so a possessive is always the wrong way to read it.
booleanFields :: [Module Resolved] -> Set.Set Unique
booleanFields mods = Set.fromList
  [ getUnique n
  | m <- mods
  , Declare _ (MkDeclare _ _ _ (RecordDecl _ _ fields)) <- topDeclsRec m
  , MkTypedName _ n ty _ _ <- fields
  , typeNameText ty == "BOOLEAN"
  ]

-- | Apply a transform to a unit's DECIDE body (a no-op for other units).
mapUnitBody :: (Expr Resolved -> Expr Resolved) -> Unit -> Unit
mapUnitBody f u = case u.uDecl of
  UDecide (MkDecide a t af body) -> u { uDecl = UDecide (MkDecide a t af (f body)) }
  _ -> u

-- | The field-name references of each record, keyed by the 'Unique' of its
-- constructor, so a positional construction (@Bullet "A" "B"@) can be matched up
-- with its fields.
-- Keyed by the constructor and not by a name: a function can be named like a
-- record (the prelude's @range@ beside a record @range@), and a call to it is not
-- a construction. The constructor is not the declaring type name, which has a
-- 'Unique' of its own; the type checker records it in the 'RecordDecl'.
recordCtorFields :: [Module Resolved] -> Map.Map Unique [Resolved]
recordCtorFields mods = Map.fromList
  [ (getUnique con, [ n | MkTypedName _ n _ _ _ <- fields ])
  | m <- mods
  , Declare _ (MkDeclare _ _ _ (RecordDecl _ (Just con) fields)) <- topDeclsRec m
  ]

-- | All top-level declarations of a module, descending through @SECTION@s.
topDeclsRec :: Module Resolved -> [TopDecl Resolved]
topDeclsRec (MkModule _ _ sec) = go sec
 where
  go (MkSection _ _ _ _ ds) = concatMap (\d -> d : nested d) ds
  nested = \case Section _ s -> go s; _ -> []

-- | Rewrite a positional record construction (@App ctor [a, b]@) into the named
-- form (@AppNamed ctor [field IS a, …]@), so the table and record renderers —
-- which key off field names — recognise it the same as a @WITH@ literal.
normalizePositionalRecords :: Map.Map Unique [Resolved] -> Expr Resolved -> Expr Resolved
normalizePositionalRecords ctorFields
  | Map.null ctorFields = id
  | otherwise = transformOf (gplate @(Expr Resolved)) $ \case
      App ann ctor args
        | Just fnames <- Map.lookup (getUnique ctor) ctorFields
        , length fnames == length args ->
            AppNamed ann ctor [ MkNamedExpr ann f a | (f, a) <- zip fnames args ] Nothing
      e -> e

-- | The @\@nlg@ annotation attached to a DECIDE, wherever it landed.
--
-- One line now, because the search itself moved to 'L4.Nlg.decideNlg' — this
-- module, 'L4.Relational.Lower' and @l4 nlg@ had three different answers for the
-- same bytes while two of them kept the same list of positions by hand
-- (smucclaw\/l4-ide#972). The enclosing 'TopDecl'\'s annotation is not
-- available here, hence the 'Nothing'.
decideNlg :: Decide Resolved -> Maybe Nlg
decideNlg = Nlg.decideNlg Nothing

-- | Replace a mixfix function's heading with its precomputed prose form
-- (e.g. "a Person buyer may trade with a Person seller"). The map is keyed by
-- the function's 'Unique'; non-mixfix and absent units are left untouched.
fixMixfixHeading :: Map.Map Unique Text -> Unit -> Unit
fixMixfixHeading headings u = case Map.lookup u.uPrimary headings of
  Just h  -> u { uHeading = h }
  Nothing -> u

-- | Build the prose headings for every mixfix function in a typechecked
-- 'MixfixRegistry', keyed by the function's 'Unique'. Name resolution discards
-- the mixfix pattern from the AST the renderer sees, but the registry retains
-- it (alongside the checked 'TypeSig'), so each parameter slot can be rendered
-- as "a \<Type\> \<name\>" interleaved with the keyword segments — in the order
-- the author wrote them. Works for functions that are never referenced.
mixfixHeadingsFromRegistry :: MixfixRegistry -> Map.Map Unique Text
mixfixHeadingsFromRegistry reg = Map.fromList
  [ (getUnique nm, heading)
  | fts <- concat (Map.elems reg.byCanonicalName)
  , Just info <- [fts.mixfixInfo]
  , let heading = mixfixHeadingText fts.rtysig info
  , nm <- fts.name.names
  ]

-- | The pattern of every mixfix function in a typechecked 'MixfixRegistry',
-- keyed by the function's 'Unique', each parameter given as its position among
-- the definition's arguments, which is the position of the call's argument.
--
-- A call does not always reach the renderer under its pattern's name: one
-- whose first operand is itself a call, @(x `plus days` 12) `is on or before`
-- y@, arrives under the bare keyword, and was read as an ordinary function
-- that had lost its subject ("is on or before the day x plus days 12 and the
-- day y"). Keyed by what the call resolved to, the pattern is found either way.
mixfixPatternsFromRegistry :: MixfixRegistry -> Map.Map Unique [MixfixSlot]
mixfixPatternsFromRegistry reg = Map.fromList
  [ (getUnique nm, slots)
  | fts <- concat (Map.elems reg.byCanonicalName)
  , Just info <- [fts.mixfixInfo]
  , let MkAppForm _ _ args _ = fts.rappForm
        position p = List.elemIndex p [ rawName (getActual a) | a <- args ]
        slot = \ case
          MixfixKeyword kw -> Just (SlotWord (rawNameToText kw))
          MixfixParam p    -> SlotArg <$> position p
  , Just slots <- [traverse slot info.pattern]
  , nm <- fts.name.names
  ]

-- | Interleave a mixfix pattern's keyword segments with its parameter slots,
-- each slot rendered as "a \<Type\> \<name\>" using the GIVEN type.
mixfixHeadingText :: TypeSig Resolved -> MixfixInfo -> Text
mixfixHeadingText tysig info =
  let slots = slotPhrases tysig
      tok (MixfixKeyword kw) = rawNameToText kw
      tok (MixfixParam p)    =
        let pn = rawNameToText p
        in Map.findWithDefault (blank pn) pn slots
  in normalizeWs (Text.unwords (map tok info.pattern))

-- | An input in a slot of a pattern, by what it is. One of a user's types reads as
-- the rule's body calls it. Any other is a blank to fill, in brackets, because
-- beside the words of the pattern its name reads as more of those words.
slotPhrases :: TypeSig Resolved -> Map.Map Text Text
slotPhrases sig = Map.fromList [ (resolvedText r, p) | (r, p) <- inputSlots sig ]

-- | The same, for the slots of a rule's own sentence, which go by the input.
sentenceSlots :: TypeSig Resolved -> Map.Map Unique (Expr Resolved)
sentenceSlots sig = Map.fromList
  [ (getUnique r, Inert emptyAnno p InertCtxNone) | (r, p) <- inputSlots sig ]

-- | The slots of a rule's own sentence: its inputs, and the constants it names,
-- each by the wording the constant carries ('constantSlots'). @self@ is the rule
-- whose sentence it is, so that a constant whose wording names it reads that slot
-- by its name, as it does everywhere else.
ownSlots :: NlgFnInfo -> Resolved -> TypeSig Resolved -> Nlg -> Map.Map Unique (Expr Resolved)
ownSlots info self sig nlg =
  sentenceSlots sig `Map.union` constantSlotsInside info (Set.singleton (getUnique self)) nlg

inputSlots :: TypeSig Resolved -> [(Resolved, Text)]
inputSlots sig@(MkTypeSig _ (MkGivenSig _ names) _) =
  [ (r, phrase)
  | MkOptionallyTypedName _ r mty _ <- names
  , let phrase = case (mty >>= userTypeName, Map.lookup (getUnique r) (paramSubst sig)) of
          (Just _, Just p) -> p
          _                -> blank (resolvedText r)
  ]

blank :: Text -> Text
blank t = "[" <> spaceCamel (cleanParam t) <> "]"

-- | "a Person", "an Award Participant".
withArticle :: Text -> Text
withArticle t = case Text.uncons t of
  Just (c, _) | toLower c `elem` ['a', 'e', 'i', 'o', 'u'] -> "an " <> t
  _                                                        -> "a " <> t

decideApp :: Decide Resolved -> Resolved
decideApp (MkDecide _ _ (MkAppForm _ n _ _) _) = n

declareApp :: Declare Resolved -> Resolved
declareApp (MkDeclare _ _ (MkAppForm _ n _ _) _) = n

assumeApp :: Assume Resolved -> Resolved
assumeApp (MkAssume _ _ (MkAppForm _ n _ _) _ _) = n

definedIn :: UnitDecl -> Set.Set Unique
definedIn = collectUniques (\case Def{} -> True; _ -> False)

referencedIn :: UnitDecl -> Set.Set Unique
referencedIn = collectUniques (\case Def{} -> False; _ -> True)

collectUniques :: (Resolved -> Bool) -> UnitDecl -> Set.Set Unique
collectUniques keep ud =
  Set.fromList [ getUnique r | r <- resolveds, keep r ]
 where
  resolveds = case ud of
    UDecide d  -> toList d
    UDeclare d -> toList d
    UAssume a  -> toList a

-- ----------------------------------------------------------------------------
-- Reachability
-- ----------------------------------------------------------------------------

data UnitGraph = MkUnitGraph
  { ugUnits :: !(Map.Map Int Unit)
  , ugEdges :: !(Map.Map Int (Set.Set Int))
  , ugMain  :: !(Set.Set Int)
  }

buildGraph :: NormalizedUri -> [Unit] -> UnitGraph
buildGraph mainUri units =
  MkUnitGraph
    { ugUnits = Map.fromList indexed
    , ugEdges = Map.fromList [ (i, depIndices u) | (i, u) <- indexed ]
    , ugMain  = Set.fromList [ i | (i, u) <- indexed, u.uModule == mainUri ]
    }
 where
  indexed = zip [0 ..] units
  owner = Map.fromList [ (u', i) | (i, u) <- indexed, u' <- Set.toList u.uDefs ]
  depIndices u = Set.fromList [ j | r <- Set.toList u.uRefs, Just j <- [Map.lookup r owner] ]

closure :: Map.Map Int (Set.Set Int) -> Set.Set Int -> Set.Set Int
closure edges = go Set.empty
 where
  go seen frontier
    | Set.null frontier = seen
    | otherwise =
        let seen'     = Set.union seen frontier
            next      = Set.unions [ Map.findWithDefault Set.empty i edges | i <- Set.toList frontier ]
            frontier' = next Set.\\ seen'
        in go seen' frontier'

reachableUnits :: UnitGraph -> Set.Set Int
reachableUnits g = closure g.ugEdges g.ugMain

-- | A define-before-use rank: a unit's transitive-dependency count. In a DAG a
-- dependency always has a strictly smaller count than its dependents, so
-- sorting by this yields a valid topological order.
rankByBlockId :: UnitGraph -> Map.Map Text Int
rankByBlockId g =
  Map.fromList
    [ (uniqueId u.uPrimary, Set.size (closure g.ugEdges (Set.singleton i)))
    | (i, u) <- Map.toList g.ugUnits ]

resolveDisposition :: ExportConfig -> Unit -> Disposition
resolveDisposition cfg u =
  case Map.lookup u.uPrimary cfg.unitDispositions of
    Just d  -> d
    Nothing -> Map.findWithDefault Inline u.uModule cfg.moduleDispositions

-- ----------------------------------------------------------------------------
-- Document construction
-- ----------------------------------------------------------------------------

buildDocument :: ExportConfig -> Module Resolved -> [Module Resolved] -> Document
buildDocument cfg mainModule deps = withModalWords cfg.modalWords (buildPlainDocument cfg mainModule deps)

-- | A document with every modal in its default word: 'buildDocument' before the
-- module's own words are put on it.
buildPlainDocument :: ExportConfig -> Module Resolved -> [Module Resolved] -> Document
buildPlainDocument cfg mainModule0 deps0 =
  MkDocument
    { docTitle    = title
    -- Number after pruning, so dropped (e.g. test-fixture) sections never
    -- consume a number — numbering always starts at § 1 and stays contiguous.
    , docSections = renumberSections "" (ownSections <> importedSections <> schedules)
    }
 where
  -- A section binder's elaboration is machinery for the checker and the
  -- evaluator, not a provision of the document; rendering it would add a
  -- phantom ASSUME line under every heading whose source says GIVEN.
  mainModule = stripSectionBinderElaborations mainModule0
  deps       = map stripSectionBinderElaborations deps0
  (title, bodySection) = documentTitleAndBody mainModule
  mainUri = moduleUri' mainModule
  sections = sectionInputWords wordings (mainModule0 : deps0)
  listed   = sectionListing wordings sections byNameSomewhere
  -- A section's input that some rule reads by its name is listed by its name,
  -- so that what the rule says is in the list.
  byNameSomewhere = Set.unions
    [ readByName sections u | (i, u) <- indexed, isJust (renderUnit i u) ]
  units   = allUnits cfg.mixfixHeadings cfg.mixfixPatterns sections mainModule deps
  -- What each rule and each constant with an @nlg reads as: the table 'allUnits'
  -- reads the rules' sentences from, for the inputs' wording read outside a rule.
  wordings = nlgFnInfo (mainModule : deps) <> constantWordings (mainModule : deps)
  graph   = buildGraph mainUri units
  reach   = reachableUnits graph
  ranks   = rankByBlockId graph
  rankOf b = Map.findWithDefault 0 b.blockId ranks
  indexed = Map.toList graph.ugUnits
  isMain i = Set.member i graph.ugMain
  kept i = isMain i || not cfg.dropUnused || Set.member i reach

  inlineSeeds =
    Set.union graph.ugMain $
      Set.fromList
        [ i | (i, u) <- indexed, not (isMain i), kept i, resolveDisposition cfg u == Inline ]
  required = closure graph.ugEdges inlineSeeds

  dirRefs = Set.unions (map directiveRefsOf (mainModule : deps))
  -- Everything reachable, through the dependency graph, from a unit that is not
  -- itself a bare instance value — i.e. the operative rules and every
  -- definition they actually use. A value object that falls outside this
  -- closure is referenced only by directives (and other such objects).
  operativeClosure = closure graph.ugEdges
    (Set.fromList [ i | (i, u) <- indexed, not (isValueUnit u) ])

  -- A unit that reads an input is a provision, whatever its shape.
  inputDependent = inputDependentDefs (inputUniques (mainModule0 : deps0)) (map snd indexed)
  isValueUnit u = isInstanceValueUnit u && not (Set.member u.uPrimary inputDependent)

  isFixture i u =
       cfg.dropUnused && isMain i
    && not (Set.disjoint u.uDefs dirRefs)
    && not (Set.member i operativeClosure)
    && isValueUnit u
    && not (isExportUnit u)

  renderUnit i u
    | isMain i =
        if isFixture i u || isComputedSelector u
          then Nothing
          else Just (inlineBlock False u)
    | not (kept i) = Nothing
    | otherwise =
        case resolveDisposition cfg u of
          Inline    -> Just (inlineBlock True u)
          Reference -> Just (referenceBlock False u)
          Exclude
            | Set.member i required -> Just (referenceBlock True u)
            | otherwise             -> Nothing
          Hidden -> Nothing

  blockByUnique :: Map.Map Unique Block
  blockByUnique = Map.fromList [ (u.uPrimary, b) | (i, u) <- indexed, Just b <- [renderUnit i u] ]

  -- The open document's own material. A flat module (no SECTION markers) still
  -- gets proper numbered sections: its definitions, assumptions and operative
  -- rules each become a top-level section ("§ 1 Definitions", "§ 2 Provisions",
  -- …) so they appear in the table of contents under a heading, rather than as
  -- unlabelled prose under the title.
  mainSections = mapMaybe pruneSection (bodyToSections listed rankOf blockByUnique bodySection)
  (ownSections, schedules) = withSchedules mainSections

  -- An imported module that carries its own section title renders directly as a
  -- top-level section (its own heading). Imports with no section title of their
  -- own — only a file name to go by — are collected under a single "Imported
  -- definitions" appendix, so that generic header appears only when it is
  -- actually needed to label otherwise-untitled material.
  modByUri = Map.fromList [ (moduleUri' md, md) | md <- mainModule : deps ]
  importedRendered =
    [ (importHasSectionTitle md, s)
    | uri <- importedModuleOrder
    , Just md <- [Map.lookup uri modByUri]
    , Just s  <- [pruneSection (buildImportSection listed rankOf blockByUnique uri md)]
    ]
  importedSections =
    [ s | (True, s) <- importedRendered ]
    <> case [ s | (False, s) <- importedRendered ] of
         []   -> []
         secs -> [ MkDocSection
                     { sectionNumber  = ""
                     , sectionHeading = Just (fw "Imported definitions")
                     , sectionGroups  = []
                     , sectionSubs    = secs
                     } ]
  importedModuleOrder = List.nub [ u.uModule | (i, u) <- indexed, not (isMain i) ]

-- | Build one section subtree, leaving 'sectionNumber' blank — numbering is a
-- separate post-pass ('renumberSections') run after empty sections are pruned.
toDocSection :: SectionListing -> Bool -> (Block -> Int) -> Map.Map Unique Block -> Section Resolved -> DocSection
toDocSection wordings imported rankOf bmap (MkSection _ mName _ mgiven decls) =
  let own  = orderedBlocks bmap decls
      subs = [ toDocSection wordings imported rankOf bmap s | Section _ s <- decls ]
      -- A section whose rules are all left out is left out, GIVEN and all.
      givens
        | null own && all (isNothing . pruneSection) subs = []
        | otherwise                                      = givenBlocks wordings imported mgiven
  in MkDocSection
    { sectionNumber  = ""
    , sectionHeading = fmap resolvedText mName
    , sectionGroups  = unlabelledIfAlone (groupByKind rankOf (givens <> own))
    , sectionSubs    = subs
    }

-- | What a section GIVEN's input is listed as, where it has a wording.
type SectionListing = Resolved -> Maybe Text

-- | The wording a section GIVEN's input is listed by: the GIVEN's own, with the
-- constants it names read by theirs ('sectionInputWords').
sectionListing :: NlgFnInfo -> Map.Map Unique InputWords -> Set.Set Unique -> SectionListing
sectionListing wordings sections byName r
  | Set.member (getUnique r) byName = Nothing
  | Just (MkInputWords _ (Just w) (Just True)) <- Map.lookup (getUnique r) sections = Just w
  | otherwise = (\nlg -> renderNlgWith (constantSlots wordings nlg) nlg) <$> (getActual r ^. annoOf % annNlg)

-- | A section GIVEN's inputs, as the document states what it takes as given.
--
-- unstable writes an input that the rules under a heading share as a section
-- GIVEN, where main writes an ASSUME, and legalese/l4-ide#803 opens a document
-- with what it takes as given (and, since smucclaw/l4-ide#1156, with "The following
-- are supplied for each case:"). The checker
-- elaborates each input into an ASSUME, which the document strips
-- ('stripSectionBinderElaborations'), so without this the inputs were stated
-- nowhere. Each reads as an ASSUME does: its name, or its @\@nlg@ wording, and
-- its built-in type in brackets. Assumed, not ruled (2026-11-01): a TYPICALLY default is
-- not stated.
givenBlocks :: SectionListing -> Bool -> Maybe (GivenSig Resolved) -> [Block]
givenBlocks wordings imported = \case
  Nothing -> []
  Just (MkGivenSig _ names) ->
    [ MkBlock
        { blockId           = uniqueId (getUnique r)
        , blockKind         = AssumptionUnit
        , blockHeading      = resolvedText r
        , blockSentence     = wordings r
        , blockConnector    = ""
        , blockBody         = inputTypeBody mty
        , blockRenderedAs   = RenderedInline
        , blockCitation     = Nothing
        , blockSources      = []
        , blockIsData       = False
        , blockSourceModule = uriText (getUnique r).moduleUri
        , blockImported     = imported
        }
    | MkOptionallyTypedName _ r mty _ <- names ]

-- | What follows an input's name: its type, in brackets, in the reader's words.
-- An input is declared by its type and answered for each case, so its line says
-- what kind of thing it is and does not say that it holds (smucclaw/l4-ide#1156).
-- Only a built-in scalar type, or a MAYBE or LIST of one such type, gets brackets:
-- "yes or no", "number", "list of text". It is the built-in itself that is tested,
-- by its unique, and not a name: a record that happens to be called MONEY is not one.
-- A record or enumeration, an alias, a function, a predicate written with arguments
-- (@ASSUME p n IS A BOOLEAN@), a type variable, the type of types and a nested
-- MAYBE or LIST (whose words would be ambiguous) keep their bare name: "a function"
-- or "t" would be programming jargon to the reader and says nothing of what the
-- input takes or tells. Assumed, not ruled (2026-12-12).
inputTypeBody :: Maybe (Type' Resolved) -> Clause
inputTypeBody = \case
  Just t | shown t -> CLeaf ("(" <> typeText t <> ")")
  _                -> CLeaf ""
 where
  shown = \case
    TyApp _ n [t] | getUnique n `elem` [listUnique, maybeUnique] -> scalar t
    t                                                          -> scalar t
  scalar = \case
    TyApp _ n [] -> getUnique n `elem` [booleanUnique, numberUnique, stringUnique, dateUnique, timeUnique, datetimeUnique]
    _            -> False

-- | The type an ASSUME's input is written with: after IS A, or else in its GIVETH.
-- An ASSUME with arguments (a head such as @p n@, or a GIVEN) is a predicate, not a
-- value, and has none.
assumeInputType :: Assume Resolved -> Maybe (Type' Resolved)
assumeInputType (MkAssume _ (MkTypeSig _ (MkGivenSig _ params) mgiveth) (MkAppForm _ _ args _) mty _)
  | not (null args) || not (null params) = Nothing
  | otherwise = maybe (givethType <$> mgiveth) Just mty
 where
  givethType (MkGivethSig _ t) = t

-- | A section's heading already frames its only group; a label would only repeat
-- it, as "Definitions:" under a heading with nothing but definitions.
unlabelledIfAlone :: [DocGroup] -> [DocGroup]
unlabelledIfAlone = \case
  [g] -> [g { groupLabel = Nothing }]
  gs  -> gs

-- | Turn the open document's body into top-level sections. Its directly-held
-- definitions / assumptions / rules each become a headed section (so they
-- carry a § number and a TOC entry); any explicit @SECTION@ markers follow as
-- further top-level sections.
bodyToSections :: SectionListing -> (Block -> Int) -> Map.Map Unique Block -> Section Resolved -> [DocSection]
bodyToSections wordings rankOf bmap (MkSection _ _ _ mgiven decls) =
  let groups = groupByKind rankOf (givenBlocks wordings False mgiven <> orderedBlocks bmap decls)
      (front, rules) = List.partition (\g -> g.groupLabel /= Just "Provisions" && isJust g.groupLabel) groups
      interpretation =
        [ MkDocSection
            { sectionNumber  = ""
            , sectionHeading = Just (fw "Interpretation")
            , sectionGroups  = map interpretationGroup front
            , sectionSubs    = []
            }
        | not (null front) ]
      groupSecs =
        [ MkDocSection
            { sectionNumber  = ""
            , sectionHeading = Just (fw (groupSectionHeading g))
            , sectionGroups  = [ g { groupLabel = Nothing } ]
            , sectionSubs    = []
            }
        | g <- rules ]
      subSecs = [ toDocSection wordings False rankOf bmap s | Section _ s <- decls ]
  in interpretation <> groupSecs <> subSecs
 where
  interpretationGroup g = g
    { groupLabel = Nothing
    , groupLead  = Just (fromMaybe "In this document, unless the context otherwise requires:" g.groupLead)
    }

-- | Section heading for a promoted body group: the group's own label, or
-- "Provisions" for the (unlabelled) operative-rules group.
groupSectionHeading :: DocGroup -> Text
groupSectionHeading g = fromMaybe "Provisions" g.groupLabel

orderedBlocks :: Map.Map Unique Block -> [TopDecl Resolved] -> [Block]
orderedBlocks bmap decls =
  [ b | td <- decls, Just u <- [primaryOfTopDecl td], Just b <- [Map.lookup u bmap] ]

primaryOfTopDecl :: TopDecl Resolved -> Maybe Unique
primaryOfTopDecl = \case
  Decide _ d  -> Just (getUnique (decideApp d))
  Declare _ d -> Just (getUnique (declareApp d))
  Assume _ a  -> Just (getUnique (assumeApp a))
  _           -> Nothing

-- | Assign contiguous section numbers top-down: "1", "2", … at the top level
-- and "1.1", "1.2", … within. Run after 'pruneSection' so dropped sections
-- leave no gaps.
renumberSections :: Text -> [DocSection] -> [DocSection]
renumberSections parent secs =
  [ s { sectionNumber = num, sectionSubs = renumberSections num s.sectionSubs }
  | (i, s) <- zip [(1 :: Int) ..] secs
  , let num = childNumber parent i
  ]

childNumber :: Text -> Int -> Text
childNumber parent i
  | Text.null parent = Text.pack (show i)
  | otherwise        = parent <> "." <> Text.pack (show i)

-- | Group into /Definitions/ (types, sorted define-before-use), /Assumptions/,
-- then operative rules. Empty groups are dropped.
--
-- The operative-rules group is normally unlabelled — when it is the section's
-- only material the section heading already frames it. But when it shares a
-- section with labelled Definitions/Assumptions groups it would otherwise
-- render as a second, header-less clause list whose numbering restarts at 1
-- (two "1." items with nothing between them). In that case we give it a
-- "Provisions" heading so each numbered list sits under its own label.
groupByKind :: (Block -> Int) -> [Block] -> [DocGroup]
groupByKind rankOf blocks =
  case groups of
    (_ : _ : _) -> map labelRules groups
    _           -> groups
 where
  groups =
    [ MkDocGroup { groupLabel = lbl, groupLead = lead, groupBlocks = bs }
    | (lbl, lead, k, sortIt) <-
        [ (Just "Definitions", Nothing, TypeUnit, True)
        , (Just "Assumptions", Just "The following are supplied for each case:", AssumptionUnit, False)
        , (Nothing, Nothing, RuleUnit, False)
        ]
    , let raw = filter (\b -> b.blockKind == k) blocks
          bs  = if sortIt then List.sortOn rankOf raw else raw
    , not (null bs)
    ]
  labelRules g = case g.groupLabel of
    Nothing -> g { groupLabel = Just "Provisions" }
    Just _  -> g

-- | Move a document's long tables of constant data to numbered Schedules at its
-- end, as an instrument prints them, and have each use of one say which Schedule
-- it is. The rules read better without the data in the way, and the data is still
-- there, whole.
withSchedules :: [DocSection] -> ([DocSection], [DocSection])
withSchedules secs =
  ( mapMaybe (pruneSection . referring . withoutData) secs
  , zipWith schedule [1 ..] tables )
 where
  tables = concatMap sectionTables secs
  sectionTables s = filter isSchedule (concatMap (.groupBlocks) s.sectionGroups) <> concatMap sectionTables s.sectionSubs
  isSchedule b = b.blockIsData && case b.blockBody of
    CTable{}                               -> True
    CChain "a list of the following" items -> length items >= arithChainMinTerms
    _                                      -> False
  withoutData s = s
    { sectionGroups = filter (not . null . (.groupBlocks))
        [ g { groupBlocks = filter (not . isSchedule) g.groupBlocks } | g <- s.sectionGroups ]
    , sectionSubs = map withoutData s.sectionSubs
    }
  references = zip (map (.blockHeading) tables) [1 :: Int ..]
  refer t = List.foldl' (\acc (h, i) -> Text.replace ("`" <> h <> "`") ("`" <> h <> "` (" <> fw "Schedule" <> " " <> showInt (fromIntegral i) <> ")") acc) t references
  referring s = s
    { sectionGroups = [ g { groupBlocks = [ b { blockBody = overClauseText refer b.blockBody } | b <- g.groupBlocks ] } | g <- s.sectionGroups ]
    , sectionSubs = map referring s.sectionSubs
    }
  schedule :: Integer -> Block -> DocSection
  schedule i b = MkDocSection
    { sectionNumber  = ""
    , sectionHeading = Just (fw "Schedule" <> " " <> showInt i <> ": " <> capitalised (spaceCamel b.blockHeading))
    , sectionGroups  = [ MkDocGroup { groupLabel = Nothing, groupLead = Nothing, groupBlocks = [b] } ]
    , sectionSubs    = []
    }
  capitalised t = maybe t (\(c, r) -> Text.cons (toUpper c) r) (Text.uncons t)

-- | Apply a change to every piece of a clause's text.
overClauseText :: (Text -> Text) -> Clause -> Clause
overClauseText f = go
 where
  go = \case
    CLeaf t -> CLeaf (f t)
    CFields fs -> CFields [ (k, f v) | (k, v) <- fs ]
    CAll cs -> CAll (map go cs)
    CAny cs -> CAny (map go cs)
    CIf chain els -> CIf [ (f c, go t) | (c, t) <- chain ] (fmap go els)
    CCases s brs -> CCases (f s) [ (p, go c) | (p, c) <- brs ]
    CDeontic p m c a due prov h l -> CDeontic (f p) m c (f a) (fmap f due) (fmap go prov) (fmap go h) (fmap go l)
    CChain lead items -> CChain lead (map f items)
    CTable cols rows -> CTable cols (map (map go) rows)
    CWhere body defs -> CWhere (go body) [ (h, c, go cl) | (h, c, cl) <- defs ]
    CLed lead body -> CLed (f lead) (go body)
    CLeadIn lead body -> CLeadIn lead (go body)
    CLabel label body -> CLabel label (go body)

-- | Print the words a module chose for its modals. A rule's modal keeps its
-- default word as the clause's @modal@, which is what the text around it reads
-- ('L4.Export.Render.consequenceWords') and what the JSON form's @modal@ still
-- says; the chosen word is carried beside it, with what chose it.
--
-- The same words go on every rule in the document, those of imported modules
-- included, because one document has one set of words. 'noModalWords' leaves
-- the document as it was, byte for byte.
withModalWords :: ModalWords -> Document -> Document
withModalWords ws doc
  | nullModalWords ws = doc
  | otherwise = doc { docSections = map onSection doc.docSections }
 where
  onSection s = s { sectionGroups = map onGroup s.sectionGroups, sectionSubs = map onSection s.sectionSubs }
  onGroup g = g { groupBlocks = map onBlock g.groupBlocks }
  onBlock b = b { blockBody = onClause b.blockBody }
  onClause = \case
    CAll cs -> CAll (map onClause cs)
    CAny cs -> CAny (map onClause cs)
    CIf chain els -> CIf [ (c, onClause t) | (c, t) <- chain ] (fmap onClause els)
    CCases s brs -> CCases s [ (p, onClause c) | (p, c) <- brs ]
    CDeontic p m _ a due prov h l ->
      CDeontic p m (choose m) a due (fmap onClause prov) (fmap onClause h) (fmap onClause l)
    CTable cols rows -> CTable cols (map (map onClause) rows)
    CWhere body defs -> CWhere (onClause body) [ (h, c, onClause cl) | (h, c, cl) <- defs ]
    CLed lead body -> CLed lead (onClause body)
    CLeadIn lead body -> CLeadIn lead (onClause body)
    CLabel label body -> CLabel label (onClause body)
    c@CLeaf{} -> c
    c@CFields{} -> c
    c@CChain{} -> c
  choose m = do
    slot <- lookup m [ (defaultModalWord sl, sl) | sl <- [minBound .. maxBound] ]
    w <- chosenModalWord slot ws
    pure MkChosenModal { word = w, setting = "@modals" }

pruneSection :: DocSection -> Maybe DocSection
pruneSection s =
  let subs' = mapMaybe pruneSection s.sectionSubs
  in if null s.sectionGroups && null subs'
       then Nothing
       else Just s { sectionSubs = subs' }

directiveRefsOf :: Module Resolved -> Set.Set Unique
directiveRefsOf (MkModule _ _ section) = goSection section
 where
  goSection (MkSection _ _ _ _ decls) = Set.unions (map goDecl decls)
  goDecl = \case
    Directive _ d -> Set.fromList (map getUnique (toList d))
    Section _ s   -> goSection s
    _             -> Set.empty

-- | A parameterless definition whose body is constant /data/ — a record or
-- list literal, a constructor application (e.g. @Date 15 5 2025@), or a bare
-- literal — as opposed to an operative rule (which has parameters or a body
-- with control flow / logic). Such units are the only ones eligible to be
-- dropped as directive-only fixtures.
--
-- The shape alone does not make a value constant: see 'inputDependentDefs'.
isInstanceValueUnit :: Unit -> Bool
isInstanceValueUnit u = case u.uDecl of
  UDecide (MkDecide _ (MkTypeSig _ (MkGivenSig _ params) _) _ body)
    | null params -> case carameliseNode body of
        AppNamed{} -> True
        List{}     -> True
        App{}      -> True   -- a constructor application: Date d m y, an enum case, …
        Lit{}      -> True   -- a bare numeric / string literal
        _          -> False
  _ -> False

-- | Everything defined by a unit whose value depends on an input of the
-- document ('inputUniques'): a unit that names an input, or names something
-- defined by such a unit, at any distance.
--
-- __Such a unit is never test data, whatever its shape.__ A parameterless rule
-- whose body is a call, @`may vote` MEANS `is adult`@, has the shape of a
-- constant ('isInstanceValueUnit'), and until 2026-11-01 left the document,
-- with no message, as soon as a directive named it. Its value is worked out
-- from the inputs, so it is a provision. A rule under a section GIVEN has no
-- GIVEN of its own once the elaborations are stripped, and reads the section's
-- inputs, so every such rule that called another was exposed
-- (@jl4/tests-cli/fixtures/render-section-given-eval.l4@). A call whose
-- arguments are all constants, @Date 15 5 2025@ or @`twice` 21@, depends on no
-- input and is still data.
inputDependentDefs :: Set.Set Unique -> [Unit] -> Set.Set Unique
inputDependentDefs inputs us = go inputs
 where
  go dep =
    let dep' = Set.unions (dep : [ u.uDefs | u <- us, not (Set.disjoint u.uRefs dep) ])
    in if Set.size dep' == Set.size dep then dep else go dep'

-- | The names of a section GIVEN's inputs that have a built-in type.
givenScalarNames :: Maybe (GivenSig Resolved) -> Set.Set Text
givenScalarNames = \case
  Nothing -> Set.empty
  Just (MkGivenSig _ names) -> Set.fromList
    [ resolvedText r | MkOptionallyTypedName _ r mty _ <- names, isNothing (mty >>= userTypeName) ]

-- | The inputs of a document: every ASSUME, including those the checker makes
-- of a section GIVEN, which is why this reads the modules before
-- 'stripSectionBinderElaborations', and every name of a section GIVEN.
inputUniques :: [Module Resolved] -> Set.Set Unique
inputUniques mods = Set.fromList $
     [ getUnique (assumeApp a) | m <- mods, Assume _ a <- topDeclsRec m ]
  <> [ getUnique r
     | m@(MkModule _ _ root) <- mods
     , MkSection _ _ _ (Just (MkGivenSig _ names)) _ <- root : [ s | Section _ s <- topDeclsRec m ]
     , MkOptionallyTypedName _ r _ _ <- names ]

isExportUnit :: Unit -> Bool
isExportUnit u = case u.uDecl of
  UDecide d -> isExportedDecide d
  _         -> False

-- | A lifted computed-field selector — its GIVEN parameter is the implicit
-- @_self@. These are shown under their record, not as standalone rules.
isComputedSelector :: Unit -> Bool
isComputedSelector u = case u.uDecl of
  UDecide (MkDecide _ (MkTypeSig _ (MkGivenSig _ params) _) _ _) ->
    any (\(MkOptionallyTypedName _ r _ _) -> nameToText (getActual r) == "_self") params
  _ -> False

-- ----------------------------------------------------------------------------
-- Block rendering
-- ----------------------------------------------------------------------------

inlineBlock :: Bool -> Unit -> Block
inlineBlock imported u =
  let (connector, body) = unitRendering imported u
  in MkBlock
    { blockId           = uniqueId u.uPrimary
    , blockKind         = u.uKind
    , blockHeading      = u.uHeading
    -- An imported rule is titled by its name, except one that is led by its own
    -- words, which are part of what it says and read as in its own module.
    , blockSentence     = if imported && not (ledByItsWords u) then Nothing else unitSentence u
    , blockConnector    = connector
    , blockBody         = body
    , blockRenderedAs   = RenderedInline
    , blockCitation     = Nothing
    , blockSources      = unitSources u
    , blockIsData       = not imported && isInstanceValueUnit u
    , blockSourceModule = uriText u.uModule
    , blockImported     = imported
    }

referenceBlock :: Bool -> Unit -> Block
referenceBlock isForced u =
  MkBlock
    { blockId           = uniqueId u.uPrimary
    , blockKind         = u.uKind
    , blockHeading      = u.uHeading
    , blockSentence     = Nothing
    , blockConnector    = ""
    , blockBody         = CLeaf ""
    , blockRenderedAs   = RenderedReference isForced
    , blockCitation     = Just ("as defined in " <> moduleLabel u.uModule)
    , blockSources      = []
    , blockIsData       = False
    , blockSourceModule = uriText u.uModule
    , blockImported     = True
    }

-- | An expression as text. The words the linearizer supplies stay marked, so a
-- writer can put them into the document's language.
simpleLinearizer :: Linearize a => a -> Text
simpleLinearizer = markedLinearizer

-- | Words of the rendering's own, as opposed to the author's.
fw :: Text -> Text
fw = markFrame

-- | The sentence a rule reads as, with its own inputs in the slots.
--
-- An @\@nlg@ on a rule adds to the rule: it says what the rule is about, and the
-- body still says how. So "the applicant qualifies for the grant" heads the
-- conditions. Only a rule whose body says nothing to the document's reader is
-- read as the sentence alone ('readsAsItsSentence').
unitSentence :: Unit -> Maybe Text
unitSentence u = case u.uDecl of
  UDecide d@(MkDecide _ tysig (MkAppForm _ n args _) _)
    | not (readsAsItsSentence False u), Just nlg <- decideNlg d ->
        Just (renderNlgWith (ownSlots u.uReading.rdHeralds n tysig nlg) nlg)
    -- A name that ends in a preposition is waiting for its inputs: "the rate for"
    -- says nothing until it has one. A mixfix heading already has them.
    | not (null args), endsInPreposition n, u.uHeading == resolvedText n ->
        Just (u.uHeading <> " " <> oxford (fw "and") (map (inputSlot tysig) args))
  _ -> Nothing
 where
  inputSlot sig a = Map.findWithDefault (blank (resolvedText a)) (resolvedText a) (slotPhrases sig)

-- | A rule whose body would not help a reader, so that its sentence stands in for
-- it: one imported from a library, and one defined by recursion, whose @CONSIDER@
-- is how a list is walked, not what the rule means. @filter@ reads "the items of
-- list for which f holds". A rule that is led by its own words is never one of
-- these ('ledByItsWords').
readsAsItsSentence :: Bool -> Unit -> Bool
readsAsItsSentence imported u = (imported || Set.member u.uPrimary u.uRefs) && not (ledByItsWords u)

-- | Whether the rule's @\@nlg@ is a lead-in over clauses of its own. Such words are
-- not a sentence that can stand in for the rule, so it is read from its clauses
-- even when it is imported or recursive.
ledByItsWords :: Unit -> Bool
ledByItsWords u = case u.uDecl of
  UDecide d@(MkDecide _ tysig _ body)
    | Just nlg <- decideNlg d ->
        Nlg.isLeadIn (renderNlgWith (sentenceSlots tysig) nlg) && Nlg.leadsItsBody tysig body
  _ -> False

-- | The rule's citations, wherever its @\@ref@ annotations landed: above the rule
-- on the declaration, or below the signature on the head. A @\@ref@ on an input
-- or a field cites that input or field, and is not the rule's.
unitSources :: Unit -> [Text]
unitSources u = map refCitation (u.uTopAnno ^. annRefs <> own)
 where
  own = case u.uDecl of
    UDecide d@(MkDecide _ _ af _)  -> (d ^. annoOf % annRefs) <> headRefs af
    UDeclare d@(MkDeclare _ _ af _) -> (d ^. annoOf % annRefs) <> headRefs af
    UAssume a@(MkAssume _ _ af _ _) -> (a ^. annoOf % annRefs) <> headRefs af
  headRefs af@(MkAppForm _ n _ _) = (af ^. annoOf % annRefs) <> (getActual n ^. annoOf % annRefs)

unitRendering :: Bool -> Unit -> (Text, Clause)
unitRendering imported u = case u.uDecl of
  UDecide d@(MkDecide _ tysig (MkAppForm _ n _ _) body)
    | Just nlg <- decideNlg d, readsAsItsSentence imported u ->
        ( if returnsBoolean tysig then "if" else "means"
        , CLeaf (renderNlgWith (ownSlots u.uReading.rdHeralds n tysig nlg) nlg) )
    -- Otherwise rewrite the body up front (mixfix/maths/dates/numbers/params ->
    -- Inert leaves) so formula mode survives arithmetic that contains a mixfix
    -- call or a function like @exp@/@ln@. A top-level @WHERE@/@LET@ is peeled off
    -- first so its local definitions (which 'rewriteExpr' would otherwise drop)
    -- render as an attached "where:" block.
    | otherwise ->
        let subst              = paramSubst tysig
            (inner, locals)    = ruleBody body
            (inputs, told)     = tellRule u.uReading tysig inner locals
            reading            = u.uReading { rdHeralds = told.toldHeralds
                                            , rdBlanks = scalarInputs tysig
                                            , rdInputs = inputs
                                            , rdGlosses = told.toldGlosses }
            read'              = collapseTruth . rewriteWith reading . substParams subst
                                   . bracketInline . glossConditions told.toldGlosses . rewordUses told.toldUses
            (conn0, mainClause) = decideRendering u.uCalls tysig (read' inner)
            -- An @nlg that ends in a comma or a colon leads the clauses of a
            -- contract; it is not a subject for "provides that" to follow
            -- (smucclaw/l4-ide#1144). The empty connector is how the writers
            -- of text tell, and the JSON form says so too.
            conn
              | ledByItsWords u, leadsClauses mainClause = ""
              | otherwise = conn0
        in case mapMaybe (localDefClause reading told.toldUses u.uCalls subst) locals of
             []   -> (conn, mainClause)
             defs -> (conn, CWhere mainClause defs)
  UAssume a -> ("", inputTypeBody (assumeInputType a))
  UDeclare (MkDeclare _ _ _ tyDecl) ->
    case tyDecl of
      RecordDecl _ _ (_ : _) -> ("consists of", declareClause tyDecl)
      EnumDecl _ cons
        | longEnum cons -> ("means one of", CFields [ (conName c, "") | c <- cons ])
      -- An opaque type says nothing about its values, so the sentence has
      -- no object: "Person is a kind of thing." (the @ASSUME@ spelling of the
      -- same declaration reads "Person is assumed to be given.").
      OpaqueDecl _           -> ("is a kind of thing", CLeaf "")
      _                      -> ("means", declareClause tyDecl)
 where
  conName (MkConDecl _ n _) = spaceCamel (resolvedText n)
  -- Bullet a long enum, or one whose cases are long phrases, rather than
  -- running them all into one "one of …" sentence.
  longEnum cons =
    length cons > 5 || any (\c -> Text.length (conName c) > 24) cons

-- | Whether a clause is one a lead-in can lead as it stands: an obligation, a
-- list of clauses, or a ladder of them.
leadsClauses :: Clause -> Bool
leadsClauses = \case
  CDeontic{} -> True
  CAll _     -> True
  CAny _     -> True
  CLeadIn{}  -> True
  CIf{}      -> True
  CCases{}   -> True
  _          -> False

decideRendering :: Set.Set Unique -> TypeSig Resolved -> Expr Resolved -> (Text, Clause)
decideRendering calls tysig body
  | Just t <- nlgOf body =
      (connectorFor tysig body, CLeaf t)   -- an authored @nlg sentence wins
  | Ended _ ends part next <- endedPart body =
      ("provides that", endedClause ends part next)
  | Regulative _ deon <- body =
      ("provides that", deonticClause deon)
  | Just (cols, rows) <- bodyAsTable body =
      ( maybe "means" (("means the following list of " <>) . spaceCamel) (listElemTypeName body)
      , tableClause cols rows )
  | Just items <- bodyAsValueList body =
      ("means", CChain "a list of the following" items)
  | Just c <- listChainClause body =
      ("means", c)
  -- A named-argument call to a rule that has a herald has the shape of a record
  -- construction and is not one: it reads as the herald with its arguments in a
  -- @where@ clause, as @l4 nlg@ prints it ('substituteNlgCalls' has put the herald
  -- on its head), not as "is a the gap with" and a list of fields. Told apart by
  -- what the head resolved to, not by its name or a herald on it: a record can be
  -- named like a rule that has a herald, and can carry a herald of its own, and
  -- its literal is still a record. A call to a rule WITHOUT a herald is not one
  -- either: a head the checker did not resolve to a data constructor is a call
  -- ('isRuleCall'), and reads "F means g where foo is foo".
  | Just (ctor, fields) <- bodyAsRecordLiteral body
  , not (isRuleCall calls body) =
      ("is " <> withArticle (spaceCamel ctor) <> " with", CFields (map fieldPair fields))
  | Just c <- arithChainClause body =
      ("equals", c)
  | Just f <- formulaText body =
      ("equals", CLeaf (normalizeWs f))
  | otherwise =
      -- A CONSIDER that owes nothing is not read out, and the text says "means" of
      -- it, so the connector says so too (smucclaw/l4-ide#1165).
      ( case carameliseNode body of
          Consider{} | Nlg.owesNothingExpr body -> "means"
          _                                     -> connectorFor tysig body
      , toClause body )

-- | One row of a field list: the field's name and its value as the list shows
-- it ('namedValueText').
fieldPair :: NamedExpr Resolved -> (Text, Text)
fieldPair ne@(MkNamedExpr _ f _) = (resolvedText f, namedValueText ne)

-- | The value of a named argument or field as a field list, or a table cell,
-- shows it.
--
-- A value the type checker added from a @TYPICALLY@ default ('isDefaultFill',
-- the test 'L4.Print' uses to leave it out of printed source) was not written
-- at this site, and a reader of the document, who never sees the source, would
-- take it for one that was. Inline text says so as @`rate` is 3 by default@
-- ('L4.Nlg'); a list or a cell has no sentence for those words to fall in, so
-- they follow the value in parentheses: @3 (by default)@.
--
-- The mark covers a default added at a named call or a construction. A default
-- taken at the root of a section @GIVEN@ is not added to the call as an
-- argument, so there is no value here to carry it.
namedValueText :: NamedExpr Resolved -> Text
namedValueText ne@(MkNamedExpr _ _ v)
  | isDefaultFill ne = leafText v <> " (" <> Nlg.byDefaultPhrase <> ")"
  | otherwise        = leafText v

-- | Lay out a rule written as a list of clauses the way its clauses read.
--
-- The desugarer compiles the clauses to CONSIDERs ('PmConsider') that hand
-- the input to a local definition holding the later clauses ('PmFallthrough',
-- see 'L4.Parser.matchClauses') when they do not match. Read off as it stands,
-- that tree renders each such definition as a "where" entry, and loses every
-- one nested inside another, which is every one after the first. So:
--
-- * a definition of the later clauses that is read once, as it is whenever the
--   clauses test a single input, is put in place of the reading, and a
--   CONSIDER that then tests the same input in its OTHERWISE is merged into
--   its parent, so that the clauses read as one list of cases;
--
-- * one read more than once, which happens when clauses test several inputs,
--   is kept, and moved to the top, where 'peelWhere' renders it as a "where"
--   entry named for the clauses it holds.
--
-- Only nodes carrying the desugarer's marks are touched; any other rule is
-- returned unchanged.
clauseLayout :: Expr Resolved -> Expr Resolved
clauseLayout = hoist . transformOf (gplate @(Expr Resolved)) merge . transformOf (gplate @(Expr Resolved)) inline
 where
  inline = \case
    LetIn _ [LocalDecide _ (MkDecide dann _ (MkAppForm _ ft [] _) later)] e
      | isLaterClauses dann
      , length (filter (readsName ft) (everyExpr e)) <= 1 ->
          transformOf (gplate @(Expr Resolved)) (\x -> if readsName ft x then later else x) e
    e -> e
  merge = \case
    Consider ann s brs
      | isGenerated ann
      , Just (front, MkBranch _ (Otherwise _) (Consider ann' s' brs')) <- List.unsnoc brs
      , isGenerated ann'
      , sameInput s s' -> Consider ann s (front <> brs')
    e -> e
  hoist e = case [ d | LetIn _ ds _ <- everyExpr e, d <- ds, laterClausesDecl d ] of
    [] -> e
    ds -> LetIn emptyAnno ds (transformOf (gplate @(Expr Resolved)) unwrap e)
  unwrap = \case
    LetIn _ ds e | all laterClausesDecl ds -> e
    e -> e
  laterClausesDecl = \case
    LocalDecide _ (MkDecide dann _ _ _) -> isLaterClauses dann
    LocalAssume{} -> False
  isLaterClauses dann = case dann ^. annPmSynthetic of
    Just (PmFallthrough _) -> True
    _ -> False
  isGenerated ann = case ann ^. annPmSynthetic of
    Just (PmConsider{}) -> True
    _ -> False
  readsName n = \case
    Var _ r      -> getUnique r == getUnique n
    App _ r []   -> getUnique r == getUnique n
    _            -> False
  sameInput a b = case (a, b) of
    (App _ r [], App _ r' []) -> getUnique r == getUnique r'
    _ -> False
  everyExpr x = x : concatMap everyExpr (toListOf (gplate @(Expr Resolved)) x)

-- | Peel a top-level @WHERE@ / @LET … IN@ wrapper off a rule body, returning the
-- inner body and its local definitions. Only the rule's own top-level locals are
-- surfaced; @WHERE@s nested deeper in the body are still flattened away by
-- 'rewriteExpr'.
peelWhere :: Expr Resolved -> (Expr Resolved, [LocalDecl Resolved])
peelWhere = \case
  Where _ e ds -> (e, ds)
  LetIn _ ds e -> (e, ds)
  e            -> (e, [])

-- | Render one local @WHERE@/@LET@ binding as a (heading, connector, body)
-- triple. The enclosing rule's GIVEN parameters are in scope inside the binding,
-- so its parameter substitution is threaded in alongside the binding's own.
localDefClause :: Reading -> Map.Map Unique (Maybe Nlg) -> Set.Set Unique -> Map.Map Unique Text -> LocalDecl Resolved -> Maybe (Text, Text, Clause)
localDefClause reading uses calls outerSubst = \case
  LocalDecide _ d@(MkDecide _ ltysig _ lbody) ->
    let subst          = Map.union (paramSubst ltysig) outerSubst
        localReading   = reading { rdBlanks = reading.rdBlanks <> scalarInputs ltysig }
        (conn, clause) = decideRendering calls ltysig
                           (collapseTruth (rewriteWith localReading
                             (substParams subst (bracketInline (glossConditions reading.rdGlosses
                               (rewordUses uses (distributeCalls (carameliseExpr lbody))))))))
    in Just (resolvedText (decideApp d), conn, clause)
  LocalAssume{} -> Nothing

-- | A rule's body as it is read, apart from its WHERE or LET definitions.
-- Normalised first: until then an AND can sit inside a call's argument, and
-- phrasing that argument would swallow the condition.
ruleBody :: Expr Resolved -> (Expr Resolved, [LocalDecl Resolved])
ruleBody = peelWhere . distributeCalls . carameliseExpr . clauseLayout

-- | How one rule reads its inputs and calls.
data Told = MkTold
  { toldGlosses :: !(Map.Map Unique Text)
    -- ^ As 'rdGlosses'.
  , toldUses    :: !(Map.Map Unique (Maybe Nlg))
    -- ^ The uses to read otherwise ('rewordUses').
  , toldHeralds :: !NlgFnInfo
    -- ^ As 'rdHeralds'.
  }

-- | How a rule reads so that no two different things in it read the same words
-- ('Nlg.readingAlike'). Its body and its WHERE and LET definitions are read as
-- one, since the document prints them as one.
--
-- Two inputs that would share words read by their names ('readInputs'), and so
-- does an input that reads as a call does. A call whose sentence leaves an input
-- out takes it back. Two rules with one sentence, called where the two would
-- still read the same, read by their names. Assumed, not ruled (decided by
-- Claude 2026-12-17, pending Meng's review).
tellRule :: Reading -> TypeSig Resolved -> Expr Resolved -> [LocalDecl Resolved] -> (Map.Map Unique InputWords, Told)
tellRule reading tysig inner locals = (inputs, settled)
 where
  -- With no wording and no sentence in the rule there is nothing to tell apart.
  settled
    | any matters things = go Set.empty Set.empty Set.empty
    | otherwise          = MkTold glosses shared reading.rdHeralds
  matters e = case inputRef e of
    Just u  -> isJust (Map.lookup u inputs >>= (.iwWording))
    Nothing -> flip (maybe False) (headName e) \n ->
      wordedName n || Map.member (getUnique n) reading.rdHeralds.nlgSentences
  defs   = [ (lsig, distributeCalls (carameliseExpr lbody)) | LocalDecide _ (MkDecide _ lsig _ lbody) <- locals ]
  sigs   = tysig : map fst defs
  inputs = reading.rdInputs <> foldMap (ruleInputs reading.rdHeralds) sigs
  subst  = Map.unions (map paramSubst sigs)
  (glosses, shared) = readInputs inputs
  things = [ e | b <- inner : map snd defs, e <- toListOf (cosmosOf (gplate @(Expr Resolved))) b, isThing e ]
  isThing = \case
    App{}      -> True
    AppNamed{} -> True
    Var{}      -> True
    Proj{}     -> True
    _          -> False

  -- The inputs read by name, the rules whose left-out inputs come back, and the
  -- other names (rules, constants, fields) read as they are written. Each only
  -- grows, so this ends.
  go byName back named
    | byName' == byName, back' == back, named' == named = told
    | otherwise = go byName' back' named'
   where
    heralds = Nlg.takingBack back reading.rdHeralds
    told = MkTold
      (Map.withoutKeys glosses byName)
      (Map.fromList [ (u, Nothing) | u <- Set.toList (named <> Set.filter fromSection byName) ] <> shared)
      (heralds { nlgSentences = Map.withoutKeys heralds.nlgSentences named })
    alike = Nlg.readingAlike (Nlg.leavesOut told.toldHeralds) (wordsOf told) things
    -- What a call that names its arguments is headed by ('Nlg.headingOf').
    headed = Set.fromList
      [ Nlg.alikeKey (leafText h) | e@AppNamed{} <- things, Just h <- [Nlg.headingOf (readAs told e)] ]
    byName' = byName <> Set.fromList
      ([ u | (key, g) <- alike, e <- g, Just u <- [inputRef e], Just w <- [inputWording told u], Nlg.alikeKey w == key ]
        <> [ u | e <- things, Just u <- [inputRef e], Just w <- [inputWording told u], Nlg.alikeKey w `Set.member` headed ])
    back' = back <> Set.fromList
      [ r
      | e <- [ x | (_, g) <- alike, x <- g ]
          <> [ x | not (Set.null headed), x@(App _ _ (_ : _)) <- things
                 , any ((`Set.member` headed) . Nlg.alikeKey) (wordsOf told x) ]
      , Just r <- [Nlg.calledRule e]
      , Nlg.leavesOut reading.rdHeralds r
      ]
    -- Only when nothing else is left to change: first a constant or a field,
    -- which may be an argument that would tell two calls apart, then a call.
    named'
      | byName' /= byName || back' /= back = named
      | not (alone `Set.isSubsetOf` named) = named <> alone
      | otherwise = named <> Set.fromList
          [ r | (_, g) <- alike, e <- g, Just r <- [Nlg.calledRule e], hasInputs r ]
    alone = Set.fromList
      [ getUnique n
      | (_, g) <- alike, e <- g, isNothing (inputRef e), takesNothing e, Just n <- [headName e], wordedName n ]

  wordsOf told e = case inputRef e of
    Just u | Just i <- Map.lookup u inputs -> i.iwName : toList (inputWording told u)
    _                                      -> [ leafText (readAs told e) ]
  readAs told e =
    rewriteWith reading { rdHeralds = told.toldHeralds, rdInputs = inputs, rdGlosses = told.toldGlosses }
      (substParams subst (rewordUses told.toldUses e))
  -- What an input reads as by its wording, where it does.
  inputWording told u = Map.lookup u inputs >>= \i -> case i.iwSection of
    Nothing -> Map.lookup u told.toldGlosses
    Just _  -> case Map.lookup u told.toldUses of
      Just Nothing -> Nothing
      _            -> i.iwWording
  inputRef = \case
    App _ n [] | Map.member (getUnique n) inputs -> Just (getUnique n)
    Var _ n    | Map.member (getUnique n) inputs -> Just (getUnique n)
    _ -> Nothing
  fromSection u = maybe False (isJust . (.iwSection)) (Map.lookup u inputs)
  hasInputs r = maybe False (not . null . snd) (Map.lookup r reading.rdHeralds.nlgSentences)
  takesNothing = \case
    App _ _ [] -> True
    Var{}      -> True
    Proj{}     -> True
    _          -> False
  headName = \case
    App _ n _        -> Just n
    AppNamed _ n _ _ -> Just n
    Var _ n          -> Just n
    Proj _ _ n       -> Just n
    _                -> Nothing

-- | The section inputs a rule reads by their names ('tellRule'), where it has a
-- wording for them that it could have read.
readByName :: Map.Map Unique InputWords -> Unit -> Set.Set Unique
readByName sections u = case u.uDecl of
  UDecide (MkDecide _ tysig _ body) | not (Map.null sections) ->
    let (inner, locals) = ruleBody body
        (_, told)       = tellRule u.uReading tysig inner locals
    in Map.keysSet (Map.filter isNothing (Map.restrictKeys told.toldUses (Map.keysSet sections)))
  _ -> Set.empty

-- | A rule's own inputs: each reads by the phrase 'paramSubst' gives its name,
-- and one of type BOOLEAN with an @\@nlg@ wording reads by that where it is a
-- condition, with the constants it names read by theirs ('constantSlots').
--
-- Told by the type's unique, as 'givenBlocks' tells a built-in type, and not by
-- the type's name, which a record of the same name would share.
ruleInputs :: NlgFnInfo -> TypeSig Resolved -> Map.Map Unique InputWords
ruleInputs wordings sig@(MkTypeSig _ (MkGivenSig _ names) _) = Map.fromList
  [ (u, MkInputWords (Map.findWithDefault (resolvedText r) u phrases) (wording r mty) Nothing)
  | MkOptionallyTypedName _ r mty _ <- names
  , let u = getUnique r
  ]
 where
  phrases = paramSubst sig
  wording r = \case
    Just (TyApp _ ty [])
      | getUnique ty == booleanUnique
      , Just nlg <- getActual r ^. annoOf % annNlg ->
          Just (normalizeWs (renderNlgWith (constantSlots wordings nlg) nlg))
    _ -> Nothing

-- | The inputs of every section GIVEN. Their wording is read from the checker's
-- elaboration of each, whose slots are resolved; the GIVEN's own copy is as
-- parsed, and a slot in it reads as the name.
sectionInputWords :: NlgFnInfo -> [Module Resolved] -> Map.Map Unique InputWords
sectionInputWords wordings mods = Map.fromList
  [ (getUnique n, inputOf n)
  | MkModule _ _ root <- mods
  , MkSection _ _ _ mgiven decls <- sectionsIn root
  , d@(Assume _ (MkAssume _ _ (MkAppForm _ n [] _) _ _)) <- decls
  , isSectionBinderElaboration (sectionGivenNames mgiven) d
  ]
 where
  sectionsIn s@(MkSection _ _ _ _ decls) = s : concat [ sectionsIn x | Section _ x <- decls ]
  inputOf n = case getActual n ^. annoOf % annNlg of
    Nothing  -> MkInputWords (spaceCamel (cleanParam (resolvedText n))) Nothing (Just False)
    Just nlg ->
      let constants = constantSlots wordings nlg
      in MkInputWords (spaceCamel (cleanParam (resolvedText n)))
           (Just (normalizeWs (renderNlgWith constants nlg))) (Just (not (Map.null constants)))

-- | How the inputs a rule can read are read, so that no two of them read the same
-- where they are conditions. An input whose wording is another input's wording,
-- or another input's name, reads by its name (assumed, not ruled, decided by
-- Claude 2026-12-17, pending Meng's review).
--
-- The first result is for a rule's own inputs, what each reads as where it is a
-- condition ('glossConditions'). The second is for the section GIVENs' inputs,
-- which already read by their wording wherever they are read: the ones to be
-- read otherwise, with the words they are to read as, or 'Nothing' for the name
-- ('rewordUses').
readInputs :: Map.Map Unique InputWords -> (Map.Map Unique Text, Map.Map Unique (Maybe Nlg))
readInputs inputs =
  ( Map.fromList
      [ (u, w) | (u, i) <- Map.toList inputs, isNothing i.iwSection, Just w <- [i.iwWording], not (shared u w) ]
  , Map.fromList
      [ (u, if shared u w then Nothing else Just (textNlg w))
      | (u, i) <- Map.toList inputs
      , Just namesConstant <- [i.iwSection]
      , Just w <- [i.iwWording]
      , namesConstant || shared u w
      ]
  )
 where
  shared u w = any (\(v, o) -> v /= u && (same w o.iwName || maybe False (same w) o.iwWording)) (Map.toList inputs)
  same a b = Nlg.alikeKey a == Nlg.alikeKey b

-- | Make each use of a name in @uses@ read by the words given there, or, with
-- 'Nothing', by the name itself.
rewordUses :: Map.Map Unique (Maybe Nlg) -> Expr Resolved -> Expr Resolved
rewordUses uses
  | Map.null uses = id
  | otherwise     = transformOf (gplate @(Expr Resolved)) $ \case
      App ann n args | Just w <- Map.lookup (getUnique n) uses -> App ann (reword w n) args
      AppNamed ann n args order | Just w <- Map.lookup (getUnique n) uses -> AppNamed ann (reword w n) args order
      Var ann n | Just w <- Map.lookup (getUnique n) uses -> Var ann (reword w n)
      Proj ann x n | Just w <- Map.lookup (getUnique n) uses -> Proj ann x (reword w n)
      e -> e
 where
  reword w = \case
    Ref a u o      -> Ref (named a) u (named o)
    Def u a        -> Def u (named a)
    OutOfScope u a -> OutOfScope u (named a)
   where
    named (MkName anno raw) = MkName (set annNlg w (set annNlgAlts [] anno)) raw

-- | An input of type BOOLEAN with a wording, read as the condition of an @IF@, a
-- @BRANCH@ or a @PROVIDED@, reads as its wording: "the Borrower has asked for a
-- statement" and not the name it is given in the rule (smucclaw/l4-ide#1143). A
-- @PROVIDED@ is read with them so that one clause does not read an input two ways
-- (assumed, not ruled, decided by Claude 2026-12-16, pending Meng's review: the
-- issue names @IF@ and @BRANCH@). So does one inside the
-- condition's @AND@, @OR@ and @NOT@, which are the condition's own structure
-- (assumed, not ruled, decided by Claude 2026-12-16, pending Meng's review: a
-- condition of two inputs would otherwise read one by its wording and one by its
-- name).
--
-- Done before 'substParams', which would make the input's name into text. An input
-- anywhere else, such as the argument of a call or the whole body of a rule, is
-- left as it was.
glossConditions :: Map.Map Unique Text -> Expr Resolved -> Expr Resolved
glossConditions glosses
  | Map.null glosses = id
  | otherwise        =
      transformOf (gplate @(Expr Resolved)) branching
        . over (gplate @(RAction Resolved)) provided
 where
  branching = \case
    IfThenElse ann c t f -> IfThenElse ann (gloss c) t f
    MultiWayIf ann gs o  -> MultiWayIf ann [ MkGuardedExpr gann (gloss c) b | MkGuardedExpr gann c b <- gs ] o
    e                    -> e
  provided (MkAction ann modal pat prov) = MkAction ann modal pat (gloss <$> prov)
  gloss = \case
    App ann n []
      | Just t <- Map.lookup (getUnique n) glosses -> Inert (set annNlg (Just (textNlg t)) ann) t InertCtxNone
    And ann a b  -> And ann (gloss a) (gloss b)
    Or ann a b   -> Or ann (gloss a) (gloss b)
    RAnd ann a b -> RAnd ann (gloss a) (gloss b)
    ROr ann a b  -> ROr ann (gloss a) (gloss b)
    Not ann e    -> Not ann (gloss e)
    e            -> e

-- | Map each GIVEN parameter to a readable noun phrase. A short or generic name
-- of a record or enum takes its type's name, so @p@ reads "the payment" and
-- @scenario@ of a @Sell Scenario@ reads "the sell scenario". A name that says
-- more than the type does is the drafter's word for a role and is kept:
-- @`the applicant`@ of a @Person@ stays "the applicant". A scalar parameter
-- keeps its own name, spaced. Two parameters that would read alike are told
-- apart by their names.
paramSubst :: TypeSig Resolved -> Map.Map Unique Text
paramSubst (MkTypeSig _ (MkGivenSig _ names) _) =
  let params = [ (getUnique r, nameToText (getActual r), mty >>= userTypeName)
               | MkOptionallyTypedName _ r mty _ <- names ]
      dupTypes = Map.fromListWith (+) [ (tn, 1 :: Int) | (_, _, Just tn) <- params ]
      phraseOf pname = \case
        Just tn
          | not (namedByType pname tn) -> rolePhrase pname
          | Map.findWithDefault 0 tn dupTypes > 1 -> "the " <> noun tn <> " " <> cleanParam pname
          | otherwise                             -> "the " <> noun tn
        Nothing -> spaceCamel (cleanParam pname)
      -- Too short to mean anything, or just a word of the type's own name, when
      -- that name is short enough to say each time.
      namedByType pname tn =
        let typeWords = Text.words (Text.toLower (spaceCamel tn))
        in Text.length pname <= 2
             || (length typeWords <= 4 && all (`elem` typeWords) (Text.words (Text.toLower pname)))
      rolePhrase pname
        | Just rest <- Text.stripPrefix "The " pname = "the " <> rest
        | any (`Text.isPrefixOf` pname) ["the ", "a ", "an ", "this ", "that "] = pname
        | otherwise = "the " <> spaceCamel (cleanParam pname)
      noun = Text.unwords . map lowerOrdinary . Text.words . spaceCamel
      lowerOrdinary w = if keepsCapitals w then w else Text.toLower w
  in Map.fromList [ (u, phraseOf pname mtn) | (u, pname, mtn) <- params ]

substParams :: Map.Map Unique Text -> Expr Resolved -> Expr Resolved
substParams pm
  | Map.null pm = id
  | otherwise = transformOf (gplate @(Expr Resolved)) param . over (gplate @(RAction Resolved)) action
 where
  param = \case
    App ann n [] | Just phrase <- Map.lookup (getUnique n) pm -> Inert ann phrase InertCtxNone
    e -> e
  -- An action that is an input is whatever action the caller passes in. It is
  -- not a verb, and read as its noun phrase "the party must the action" is not
  -- a sentence, so it takes one (assumed, not ruled, 2026-11-01).
  action = \case
    MkAction a m (PatExpr pa (App ann n [])) prov
      | Just phrase <- Map.lookup (getUnique n) pm ->
          MkAction a m (PatExpr pa (Inert ann (fw "perform" <> " " <> phrase) InertCtxNone)) prov
    act -> act

-- | The name of a user-defined (non-builtin) nullary type constructor.
userTypeName :: Type' Resolved -> Maybe Text
userTypeName = \case
  TyApp _ n [] ->
    let t = nameToText (getActual n)
    in if t `elem` builtinTypeNames then Nothing else Just t
  _ -> Nothing

builtinTypeNames :: [Text]
builtinTypeNames =
  ["NUMBER", "INTEGER", "STRING", "BOOLEAN", "DATE", "TIME", "MONEY", "PERCENT", "LIST", "MAYBE"]

cleanParam :: Text -> Text
cleanParam = Text.map (\c -> if c == '_' then ' ' else c)

-- | Space a run-together name for a reader: @LoanState@ reads @Loan State@,
-- @EPApplication@ reads @EP Application@, and @dateOfBirth@, which starts in
-- lower case, reads @date of birth@. A name that is already spaced, or all in
-- capitals, is left as it is.
spaceCamel :: Text -> Text
spaceCamel t
  | Text.any (== ' ') t = t
  | otherwise           =
      let spaced = Text.words (Text.pack (go (Text.unpack t)))
      in Text.unwords $ case Text.uncons t of
           Just (c, _) | isLower c -> map lowerWord spaced
           _                       -> spaced
 where
  go (a : b : rest) | isLower a, isUpper b = a : ' ' : go (b : rest)
  go (a : b : c : rest) | isUpper a, isUpper b, isLower c = a : ' ' : go (b : c : rest)
  go (a : rest)     = a : go rest
  go []             = []
  -- An acronym inside the name keeps its capitals.
  lowerWord w = if keepsCapitals w then w else Text.toLower w

-- | An acronym or a code: EP, C1.
keepsCapitals :: Text -> Bool
keepsCapitals w = case Text.unpack w of
  c : d : _ -> isUpper c && (isUpper d || isDigit d)
  _         -> False

connectorFor :: TypeSig Resolved -> Expr Resolved -> Text
connectorFor tysig body
  | returnsBoolean tysig = "if"
  | otherwise = case carameliseNode body of
      Consider{} -> "is determined by"
      And{}      -> "if"
      Or{}       -> "if"
      Not{}      -> "if"
      Equals{}   -> "if"
      Geq{}      -> "if"
      Leq{}      -> "if"
      Gt{}       -> "if"
      Lt{}       -> "if"
      RAnd{}     -> "provides that"
      ROr{}      -> "provides that"
      _          -> "means"

returnsBoolean :: TypeSig Resolved -> Bool
returnsBoolean (MkTypeSig _ _ mGiveth) = case mGiveth of
  Just (MkGivethSig _ ty) -> typeNameText ty == "BOOLEAN"
  Nothing                 -> False

typeNameText :: Type' Resolved -> Text
typeNameText = \case
  TyApp _ n _ -> nameToText (getActual n)
  _           -> ""

-- | Is this a named-argument call to one of these rules, or to any rule that is
-- not a record's constructor?
--
-- The second half is from 2026-11-01. A named-argument call to a rule with no
-- herald read as a record construction, "F is a g with: foo — foo" for
-- @f MEANS g WITH foo IS foo@, which says that F is a record and not that it
-- is G worked out with FOO set. Such calls are the usual way to reach a rule
-- under a section GIVEN, and one named by a directive used to be dropped as
-- test data ('inputDependentDefs'), which hid how they read.
isRuleCall :: Set.Set Unique -> Expr Resolved -> Bool
isRuleCall calls = \case
  AppNamed _ n _ _ -> getUnique n `Set.member` calls || not (isConstructorName n)
  _                -> False

-- | Did the checker resolve this name to a data constructor?
isConstructorName :: Resolved -> Bool
isConstructorName r = case getActual r of
  MkName nameAnn _ -> case nameAnn ^. annInfo of
    Just (TypeInfo _ (Just Constructor)) -> True
    _                                    -> False

-- | A record construction that writes at least one field. @T WITHAL@ checks to
-- a named application with none, which has no field list to show and reads as
-- the bare constructor.
bodyAsRecordLiteral :: Expr Resolved -> Maybe (Text, [NamedExpr Resolved])
bodyAsRecordLiteral = \case
  AppNamed _ ctor nes@(_ : _) _ -> Just (resolvedText ctor, nes)
  _                             -> Nothing

-- | The element type name of a @LIST@ of record literals — the constructor of
-- its first element (the rows share columns, so the type is uniform). Used to
-- caption a record-list table as "… the following list of <Type>".
listElemTypeName :: Expr Resolved -> Maybe Text
listElemTypeName e = case carameliseNode e of
  List _ (item : _) -> case carameliseNode item of
    AppNamed _ ctor _ _ -> Just (resolvedText ctor)
    _                   -> Nothing
  _ -> Nothing

-- | A @LIST@ of record literals that all share the same field columns: the
-- column headings and the per-row field arguments, kept as written so that
-- 'cellClause' can tell a value the author wrote from one the checker added.
-- Renders as a table.
bodyAsTable :: Expr Resolved -> Maybe ([Text], [[NamedExpr Resolved]])
bodyAsTable e = case carameliseNode e of
  List _ items
    | Just recs@(firstRec : _) <- traverse asRecord items
    , let cols = map fst firstRec
    , not (null cols)
    , all (\r -> map fst r == cols) recs ->
        Just (cols, [ map snd r | r <- recs ])
  _ -> Nothing
 where
  asRecord ex = case carameliseNode ex of
    AppNamed _ _ nes _ -> Just [ (resolvedText f, ne) | ne@(MkNamedExpr _ f _) <- nes ]
    _                  -> Nothing

tableClause :: [Text] -> [[NamedExpr Resolved]] -> Clause
tableClause cols rows = CTable cols [ map cellClause row | row <- rows ]

-- | A literal list of more than three (non-record) values — e.g. strings,
-- numbers, dates — renders as a bullet list rather than a comma-run sentence.
-- Lists of records are handled by 'bodyAsTable' (checked first), and short
-- lists stay inline.
bodyAsValueList :: Expr Resolved -> Maybe [Text]
bodyAsValueList e = case carameliseNode e of
  List _ items | length items >= arithChainMinTerms -> Just (map leafText items)
  _                                                  -> Nothing

-- | Render a table cell: a nested list-of-records becomes its own (nested)
-- table, a nested record a small field list, anything else a value — and a
-- reference to another defined list links to that list's table via the normal
-- cross-reference mechanism.
--
-- A value the checker added from a @TYPICALLY@ default carries its own mark
-- ('namedValueText'), cell by cell: one column can hold both a default and a
-- value the author wrote, so a note on the column would be wrong for one of
-- them.
cellClause :: NamedExpr Resolved -> Clause
cellClause ne@(MkNamedExpr _ _ v)
  | Just (cols, rows) <- bodyAsTable v = tableClause cols rows
  | Just (_, fields) <- bodyAsRecordLiteral v = CFields (map fieldPair fields)
  | otherwise = CLeaf (namedValueText ne)

declareClause :: TypeDecl Resolved -> Clause
declareClause = \case
  RecordDecl _ _ []     -> CLeaf "an empty record"
  RecordDecl _ _ fields -> CFields (map recordField fields)
  EnumDecl _ [c]        -> CLeaf (conName c)
  EnumDecl _ cons       -> CLeaf ("one of " <> oxford "or" (map conName cons))
  SynonymDecl _ ty      -> CLeaf (typeText ty)
  OpaqueDecl _          -> CLeaf "a kind of thing"
 where
  recordField (MkTypedName _ n ty _mTypically Nothing)     = (resolvedText n, typeText ty)
  recordField (MkTypedName _ n ty _mTypically (Just expr)) =
    (resolvedText n, typeText ty <> ", computed as " <> leafText expr)
  conName (MkConDecl _ n _) = spaceCamel (resolvedText n)

-- ----------------------------------------------------------------------------
-- Expression -> Clause tree
-- ----------------------------------------------------------------------------

toClause :: Expr Resolved -> Clause
toClause e0
  | Just t <- nlgOf e0 = CLeaf t   -- an authored @nlg sentence wins
toClause e0 = case carameliseNode e0 of
  IfThenElse _ c t f -> buildIf [(condText c, toClause t)] f
  MultiWayIf _ gs o  ->
    CIf [ (condText gc, toClause gf) | MkGuardedExpr _ gc gf <- gs ] (Just (toClause o))
  Consider _ s brs   -> CCases (inlineProse s) (map branchPair brs)
  Ended _ ends part next -> endedClause ends part next
  Regulative _ deon
    | Ended _ ends part next <- endedPart e0 -> endedClause ends part next
    | otherwise -> deonticClause deon
  And{}              -> statuteList CAll (flattenAnd e0)
  Or{}               -> statuteList CAny (flattenOr e0)
  -- A negated list of three or more stays a list, and the denial leads it.
  Not _ inner
    | n <- carameliseNode inner, isAndNode n, ps@(_ : _ : _ : _) <- flattenAnd n ->
        CLed "it is not the case that all of the following hold" (CAll (map toClause ps))
    | n <- carameliseNode inner, isOrNode n, isNothing (oneOfText n), ps@(_ : _ : _ : _) <- flattenOr n ->
        CLed "none of the following holds" (CAny (map toClause ps))
  Concat _ es        -> CLeaf (textParts es)
  Cons{}
    | Just c <- listChainClause e0 -> c
  RAnd{}             -> CAll (map toClause (flattenAnd e0))
  ROr{}              -> CAny (map toClause (flattenOr e0))
  -- A ledger write with a HENCE is a step, and what follows it is a clause of
  -- its own, often an obligation: the write, and then the rest, as two entries.
  -- Folded into one sentence, an obligation after it read "and then party
  -- landlord must deliver has within 20".
  -- A run of such steps is one list.
  Record _ mParty cell val isOfficial (Just k) ->
    CAll ( CLeaf (inlineProse cell <> " " <> fw "is recorded as" <> " " <> inlineProse val <> ledgerOf mParty isOfficial)
         : case (carameliseNode k, toClause k) of
             (Record _ _ _ _ _ (Just _), CAll rest) -> rest
             (_, next)                             -> [next] )
  e | Just c <- arithChainClause e -> c
    | Just f <- formulaText e       -> CLeaf (normalizeWs f)
    | otherwise                     -> CLeaf (condText e)
 where
  buildIf acc f = case carameliseNode f of
    IfThenElse _ c2 t2 f2 -> buildIf (acc <> [(condText c2, toClause t2)]) f2
    MultiWayIf _ gs o     ->
      CIf (acc <> [ (condText gc, toClause gf) | MkGuardedExpr _ gc gf <- gs ]) (Just (toClause o))
    _                     -> CIf acc (Just (toClause f))
  branchPair (MkBranch _ lhs body) = (branchLhsText lhs, toClause body)

-- | Whether an operand reads as an input's wording: the words 'glossConditions'
-- put in for a rule's input, or a section input, which reads by its own. A
-- constant's, a record field's and a call's sentence are spliced in later and are
-- not seen here.
glossedLeaf :: Expr Resolved -> Bool
glossedLeaf = \case
  Inert ann _ _ -> isJust (ann ^. annNlg)
  App _ n []    -> wordedName n
  Var _ n       -> wordedName n
  _             -> False

-- | Whether a name carries a wording.
wordedName :: Resolved -> Bool
wordedName n = isJust (getActual n ^. annoOf % annNlg) || isJust (getOriginal n ^. annoOf % annNlg)

-- | Put brackets round each operand of an AND, an OR or a NOT that reads from a
-- wording ('glossedLeaf'), for a condition read as part of a line, as in a formula
-- or an argument.
bracketGlosses :: Expr Resolved -> Expr Resolved
bracketGlosses = transformOf (gplate @(Expr Resolved)) $ \case
  And ann a b  -> And ann (delimited a) (delimited b)
  Or ann a b   -> Or ann (delimited a) (delimited b)
  RAnd ann a b -> RAnd ann (delimited a) (delimited b)
  ROr ann a b  -> ROr ann (delimited a) (delimited b)
  Not ann a    -> Not ann (delimited a)
  e            -> e
 where
  delimited x
    | glossedLeaf x = Inert emptyAnno (delimitGloss x (inlineProse x)) InertCtxNone
    | otherwise     = x

-- | 'bracketGlosses' under the nodes that are read as part of a line. Done before
-- 'rewriteWith', which turns such a node into text.
bracketInline :: Expr Resolved -> Expr Resolved
bracketInline = transformOf (gplate @(Expr Resolved)) $ \e -> if inLine e then bracketGlosses e else e
 where
  inLine = \case
    Plus{}      -> True
    Minus{}     -> True
    Times{}     -> True
    DividedBy{} -> True
    Modulo{}    -> True
    Equals{}    -> True
    Geq{}       -> True
    Leq{}       -> True
    Gt{}        -> True
    Lt{}        -> True
    Implies{}   -> True
    Concat{}    -> True
    AsString{}  -> True
    Update{}    -> True
    App _ _ (_ : _) -> True
    AppNamed{}  -> True
    _           -> False

-- | A function applied to a single control-flow argument distributes over that
-- argument's branches: "the day before (CONSIDER … THEN x …)" lays out as a case
-- tree whose leaves are "the day before x", a readable outline rather than one
-- run-on line that inlines the whole nested CONSIDER. Done before the calls are
-- phrased, so that each leaf is phrased as a call of its own.
distributeCalls :: Expr Resolved -> Expr Resolved
distributeCalls = transformOf (gplate @(Expr Resolved)) $ \e -> case e of
  App ann n [arg]
    | isControlFlowExpr (carameliseNode arg) ->
        distributeIntoBranches (\leaf -> App ann n [leaf]) arg
  _ -> e

-- | Say a rule that only produces truth values as the condition it states.
-- @IF c THEN TRUE ELSE x@ is @c OR x@, and a CONSIDER whose every result is TRUE
-- or FALSE names the cases that are true. This is logic, not style: each rewrite
-- is an identity, and it is what lets such a rule read as a list of conditions.
collapseTruth :: Expr Resolved -> Expr Resolved
collapseTruth = transformOf (gplate @(Expr Resolved)) $ \e -> case carameliseNode e of
  IfThenElse ann c t f -> case (truthOf t, truthOf f) of
    (Just True,  Just False) -> c
    (Just False, Just True)  -> Not ann c
    (Just True,  _)          -> Or ann c f
    (Just False, _)          -> And ann (Not ann c) f
    (_,          Just False) -> And ann c t
    (_,          Just True)  -> Or ann (Not ann c) t
    _                        -> e
  Consider ann s brs | Just t <- considerAsTest s brs -> Inert ann t InertCtxNone
  _ -> e

truthOf :: Expr Resolved -> Maybe Bool
truthOf e = case carameliseNode e of
  App _ n [] | nameIs "TRUE" n  -> Just True
             | nameIs "FALSE" n -> Just False
  Var _ n    | nameIs "TRUE" n  -> Just True
             | nameIs "FALSE" n -> Just False
  _ -> Nothing

-- | A CONSIDER that only answers yes or no, on patterns that name a value, as a
-- test of its subject. With an OTHERWISE that says yes, the test is on the cases
-- that say no.
considerAsTest :: Expr Resolved -> [Branch Resolved] -> Maybe Text
considerAsTest s brs = do
  cases <- traverse caseOf brs
  let named b = [ p | (Just p, r) <- cases, r == b ]
      fallback = listToMaybe [ r | (Nothing, r) <- cases ]
      subject = inlineProse s
  case (named True, named False, fallback) of
    (_, _, Just True)    -> test subject False (named False)
    ([], _, _)           -> Nothing
    (yes, _, _)          -> test subject True yes
 where
  caseOf (MkBranch _ lhs body) = do
    r <- truthOf body
    case lhs of
      Otherwise _  -> Just (Nothing, r)
      When _ pat   -> (\p -> (Just p, r)) <$> valueName pat
  valueName = \case
    PatApp _ con [] | nameIs "NOTHING" con -> Just (fw "absent")
                    | otherwise            -> Just (spaceCamel (resolvedText con))
    PatApp _ con [p] | nameIs "JUST" con   -> valueName p
    PatLit _ l                                   -> Just (patternText (PatLit emptyAnno l))
    _                                            -> Nothing
  test _ _ [] = Nothing
  test subj True [v]  = Just (subj <> " " <> fw "is" <> " " <> v)
  test subj False [v] = Just (subj <> " " <> fw "is not" <> " " <> v)
  test subj True vs   = Just (subj <> " " <> fw "is one of" <> " " <> orList vs)
  test subj False vs  = Just (subj <> " " <> fw "is not one of" <> " " <> orList vs)

-- | The operands of a connective, with the statute's own text kept where it
-- belongs. An author can carry a provision's words among its conditions as inert
-- strings ("(1)" ... the condition), which change nothing when the rule runs. A
-- short one is the provision's own label for the operand after it. A longer one
-- first in the list is the words that lead into the list.
statuteList :: ([Clause] -> Clause) -> [Expr Resolved] -> Clause
statuteList mk parts = case parts of
  p : rest@(_ : _)
    | Just leadIn <- inertText p, isNothing (statutoryLabel p) ->
        CLeadIn (fromMaybe leadIn (Text.stripSuffix ":" (Text.strip leadIn))) (mk (entries rest))
  _ -> mk (entries parts)
 where
  entries = \case
    l : next : more
      | Just label <- statutoryLabel l -> CLabel label (toClause next) : entries more
    e : more -> entry e : entries more
    [] -> []
  entry e = case carameliseNode e of
    n | isAndNode n, l : body@(_ : _) <- flattenAnd n, Just label <- statutoryLabel l ->
          CLabel label (case body of
            [one] -> toClause one
            many  -> CAll (map toClause many))
    n -> toClause n

-- | The text of a string an author wrote among conditions. The rendering's own
-- phrases are inert too, but only an author's has a connective around it when the
-- rule is normalised.
inertText :: Expr Resolved -> Maybe Text
inertText e = case e of
  Inert _ t ctx | ctx /= InertCtxNone -> Just t
  _ -> Nothing

-- | An inert string that is a provision's label: (1), (a), (iv), 1., a).
statutoryLabel :: Expr Resolved -> Maybe Text
statutoryLabel e = do
  t <- Text.strip <$> inertText e
  let inner = Text.dropAround (`elem` ['(', ')', '.']) t
      marked = Text.isSuffixOf ")" t || Text.isSuffixOf "." t
  guard (marked && not (Text.null inner) && Text.length inner <= 5 && Text.all isAlphaNum inner)
  Just t

-- | The parts of a text built by joining, as the text they make: the words of a
-- literal, with each part that is worked out named where it falls.
textParts :: [Expr Resolved] -> Text
textParts = Text.unwords . map leafText

-- | A list written out item by item, as a list a reader can go down. Its last
-- item is left out when it is just the empty list that ends it.
listChainClause :: Expr Resolved -> Maybe Clause
listChainClause e
  | length items >= 3 = Just (CChain "a list of the following" (map leafText items))
  | otherwise         = Nothing
 where
  items = spine e
  spine x = case carameliseNode x of
    Cons _ a b -> a : spine b
    App _ n [] | nameIs "EMPTY" n -> []
    Var _ n    | nameIs "EMPTY" n -> []
    y -> [y]

-- | Whether an expression is a branching construct (so it should lay out as a
-- structured clause rather than inline prose).
isControlFlowExpr :: Expr Resolved -> Bool
isControlFlowExpr = \case
  Consider{}   -> True
  IfThenElse{} -> True
  MultiWayIf{} -> True
  _            -> False

-- | Push a wrapper (e.g. an enclosing function application) down to the result
-- leaves of a control-flow expression, preserving its branch structure. Sound
-- because L4 is pure: @f (IF c THEN x ELSE y) = IF c THEN f x ELSE f y@.
distributeIntoBranches :: (Expr Resolved -> Expr Resolved) -> Expr Resolved -> Expr Resolved
distributeIntoBranches wrap e = case carameliseNode e of
  Consider ann s brs ->
    Consider ann s [ MkBranch a lhs (distributeIntoBranches wrap b) | MkBranch a lhs b <- brs ]
  IfThenElse ann c t f ->
    IfThenElse ann c (distributeIntoBranches wrap t) (distributeIntoBranches wrap f)
  MultiWayIf ann gs o ->
    MultiWayIf ann
      [ MkGuardedExpr a gc (distributeIntoBranches wrap g) | MkGuardedExpr a gc g <- gs ]
      (distributeIntoBranches wrap o)
  leaf -> wrap leaf

branchLhsText :: BranchLhs Resolved -> Text
branchLhsText = \case
  When _ pat  -> patternPredicate pat
  Otherwise _ -> "otherwise"

-- | What a pattern says about the value it is matched against, as a predicate
-- on that value, so that a case can name its subject: "the unit type is Studio",
-- "the guarantor is absent", "the instalments start with first, followed by
-- rest". 'patternText' is the same pattern as a noun.
patternPredicate :: Pattern Resolved -> Text
patternPredicate = \case
  PatApp _ con []
    | nameIs "NOTHING" con -> fw "is absent"
    | nameIs "EMPTY" con   -> fw "is empty"
  PatApp _ con [p]
    | nameIs "JUST" con -> case p of
        PatVar _ v -> fw "is present, with the value" <> " " <> resolvedText v
        _          -> patternPredicate p
  PatVar _ v -> fw "is any value, called" <> " " <> resolvedText v
  PatCons _ a b -> fw "starts with" <> " " <> patternText a <> ", " <> fw "followed by" <> " " <> patternText b
  pat -> "is " <> patternText pat

flattenAnd :: Expr Resolved -> [Expr Resolved]
flattenAnd e = case carameliseNode e of
  And _ a b  -> flattenAnd a <> flattenAnd b
  RAnd _ a b -> flattenAnd a <> flattenAnd b
  x          -> [x]

flattenOr :: Expr Resolved -> [Expr Resolved]
flattenOr e = case carameliseNode e of
  Or _ a b  -> flattenOr a <> flattenOr b
  ROr _ a b -> flattenOr a <> flattenOr b
  x         -> [x]

-- | Render a boolean condition in plain legal English: comparisons use words
-- ("is", "is at least"); an OR of equalities on the same value collapses to
-- "… is one of A, B or C".
condText :: Expr Resolved -> Text
condText e
  | Just t <- nlgOf e = t
condText e = case carameliseNode e of
  Equals _ a b         -> side a <> " " <> fw "is" <> " " <> side b
  Not _ inner          -> case carameliseNode inner of
    Equals _ a b -> side a <> " " <> fw "is not" <> " " <> side b
    n | isAndNode n -> notAllText (flattenAnd n)
      | isOrNode n  -> case oneOfParts n of
          Just (lhs, rhs) -> lhs <> " " <> fw "is not one of" <> " " <> orList rhs
          Nothing         -> noneOfText (flattenOr n)
    n            -> notStatement (delimitGloss n (condText n))
  Geq _ a b            -> side a <> " " <> fw "is at least" <> " " <> side b
  Leq _ a b            -> side a <> " " <> fw "is at most" <> " " <> side b
  Gt _ a b             -> side a <> " " <> fw "is more than" <> " " <> side b
  Lt _ a b             -> side a <> " " <> fw "is less than" <> " " <> side b
  orChain@Or{}         -> case oneOfText orChain of
                            Just t  -> t
                            Nothing -> joinCond "or" (flattenOr orChain)
  ROr _ _ _            -> joinCond "or" (flattenOr e)
  And{}                -> joinCond "and" (flattenAnd e)
  RAnd _ _ _           -> joinCond "and" (flattenAnd e)
  e'                   -> inlineProse e'
 where
  side = operandProse

-- | One side of a comparison as prose. It is read alone ('inlineProse'), but it
-- is not the whole of the sentence, so a BUT WITH keeps its brackets.
operandProse :: Expr Resolved -> Text
operandProse x = case x of
  Update{} | isNothing (nlgOf x) -> bracketed (inlineProse x)
  _                              -> inlineProse x

-- | Join the operands of one connective.
--
-- An operand that is a compound of the OTHER connective has to say where it
-- starts and ends: @a AND (b OR c)@ printed flat is "a and b or c", which reads
-- as @(a AND b) OR c@ and states a different rule. So it reads "a and either b
-- or c", and @(a OR b) AND c@ reads "either a or b, and c". Two operands of
-- which the first is grouped take a comma, because nothing else marks where the
-- group ends; three or more are a comma list.
joinCond :: Text -> [Expr Resolved] -> Text
joinCond conj parts0
  | any isCompound parts = case (parts, map groupText parts) of
      (p : _, [x, y])
        | isCompound p -> x <> ", " <> fw conj <> " " <> y
        | otherwise    -> x <> " " <> fw conj <> " " <> y
      (_, xs) -> oxford (fw conj) xs
  | otherwise = Text.intercalate (" " <> fw conj <> " ") (map boundedCond parts)
 where
  parts = keepLabels parts0
  -- A statutory label belongs to what follows it, and no connective joins them.
  keepLabels = \case
    l : next : more
      | Just label <- statutoryLabel l ->
          Inert emptyAnno (label <> " " <> condText next) InertCtxNone : keepLabels more
    e : more -> e : keepLabels more
    [] -> []

-- | A statement denied. The negation stays outside the statement, because a
-- statement can be the author's words, and working a "not" into them would be a
-- guess at what they mean. An author who wants a negative wording writes a rule
-- for it, with an @\@nlg@.
notStatement :: Text -> Text
notStatement t
  | [_] <- Text.words t = t <> " " <> fw "is false"
  | otherwise           = fw "it is not the case that" <> " " <> t

andList, orList :: [Text] -> Text
andList = oxford (fw "and")
orList  = oxford (fw "or")

-- | A compound of AND or OR, unless it collapses to a single "is one of".
isCompound :: Expr Resolved -> Bool
isCompound e = case carameliseNode e of
  n | isAndNode n -> True
    | isOrNode n  -> isNothing (oneOfText n)
  _ -> False

isAndNode, isOrNode :: Expr Resolved -> Bool
isAndNode = \case And{} -> True; RAnd{} -> True; _ -> False
isOrNode  = \case Or{} -> True; ROr{} -> True; _ -> False

-- | An operand, delimited in words if it is a compound. Inside a group a further
-- compound is put in brackets, the only marking that stays clear at any depth.
groupText :: Expr Resolved -> Text
groupText e = case carameliseNode e of
  n | isCompound n, isAndNode n -> case map itemText (flattenAnd n) of
        [a, b] -> fw "both" <> " " <> a <> " " <> fw "and" <> " " <> b
        xs     -> fw "all of:" <> " " <> andList xs
    | isCompound n, isOrNode n -> case map itemText (flattenOr n) of
        [a, b] -> fw "either" <> " " <> a <> " " <> fw "or" <> " " <> b
        xs     -> fw "any of:" <> " " <> orList xs
  _ -> boundedCond e

itemText :: Expr Resolved -> Text
itemText e
  | isCompound e = "(" <> condText e <> ")"
  | otherwise    = boundedCond e

-- | An operand of a connective. "it is not the case that" reaches as far as the
-- sentence does, so in "it is not the case that a or b" a reader takes the denial
-- to cover both. Brackets say that it covers one.
--
-- A denied OR is open in the same way, though it does not start with those
-- words: "neither a nor b and c" reads as denying @b AND c@, and "n is not one of
-- 1 or 2 or b" as @b@ being one of the values, because only the start of each is
-- marked. It is told by its shape, a NOT over an OR, and not by its words.
--
-- So is an IMPLIES, an IF or a CONSIDER, which no word closes: "neither p nor q
-- implies r" also reads as @(NOT (p OR q)) IMPLIES r@, and "neither if q then r
-- else s nor p" puts the "nor" in the ELSE.
--
-- The same holds where such a condition fills a slot that a sentence's words
-- come after ('slotRunsOn').
boundedCond :: Expr Resolved -> Text
boundedCond e
  | runsOn e t = "(" <> t <> ")"
  | otherwise  = delimitGloss e t
 where
  t = condText e

-- | The words of an operand that reads from a wording, in brackets: where a
-- condition has to stay on one line, as in a formula, they are all that says where
-- the wording's own "and" or "or" ends.
delimitGloss :: Expr Resolved -> Text -> Text
delimitGloss e t
  | glossedLeaf e = "(" <> t <> ")"
  | otherwise     = t

-- | Whether a condition, printed as @t@, has no word to close it: what
-- 'boundedCond' brackets.
runsOn :: Expr Resolved -> Text -> Bool
runsOn e t = "it is not the case that" `Text.isPrefixOf` stripFrameMarks t || deniedOr || unclosed
 where
  deniedOr = isNothing (nlgOf e) && case carameliseNode e of
    Not _ inner -> isOrNode (carameliseNode inner)
    _           -> False
  unclosed = isNothing (nlgOf e) && case carameliseNode e of
    Implies{}    -> True
    IfThenElse{} -> True
    MultiWayIf{} -> True
    Consider{}   -> True
    n            -> endsInClause n

-- | unstable's ledger and refusal constructs, which 'rewriteWith' says in words
-- that end in a clause: "100, recorded as balance", "the value last recorded as
-- balance, if any", "every value recorded as balance, oldest first", "the model
-- refuses to answer: not yet". No word closes them, so what follows reads as
-- part of the clause. Told by the node, not by its words. 'rewriteWith' makes
-- each one 'Inert' text, so a caller that sees the rewritten node asks this of
-- the node as written.
endsInClause :: Expr Resolved -> Bool
endsInClause = \case
  Record{}   -> True
  ReadCell{} -> True
  Refuse{}   -> True
  _          -> False

-- | Whether a condition, printed as @t@, would take in the words of a sentence
-- that go on after the slot it fills ('rewriteWith', 'slotArg'). What
-- 'runsOn' says, and an AND or an OR as well: "p or q is shown" is also how
-- @p OR (`shown` q)@ reads. Beside a connective an AND or an OR is set off in
-- words ('joinCond'); in a slot nothing sets it off. Told by the condition's
-- shape, and by where the slot is, not by what any word says.
slotRunsOn :: Expr Resolved -> Text -> Bool
slotRunsOn e t = runsOn e t || (isNothing (nlgOf e) && isCompound e)

-- | The negation of an AND, which denies only that all of it holds.
notAllText :: [Expr Resolved] -> Text
notAllText parts = case map itemText parts of
  [a, b] -> fw "it is not the case that both" <> " " <> a <> " " <> fw "and" <> " " <> b
  xs     -> fw "it is not the case that all of:" <> " " <> andList xs

-- | The negation of an OR, which denies each of its operands.
noneOfText :: [Expr Resolved] -> Text
noneOfText parts = case map itemText parts of
  [a, b] -> fw "neither" <> " " <> a <> " " <> fw "nor" <> " " <> b
  xs     -> fw "none of:" <> " " <> orList xs

-- | Detect @x = A OR x = B OR …@ (same left side) and collapse to a membership.
oneOfText :: Expr Resolved -> Maybe Text
oneOfText e = do
  (lhs, rhs) <- oneOfParts e
  Just (lhs <> " " <> fw "is one of" <> " " <> orList rhs)

-- | The shared left side of an OR of equalities, and the values it is compared to.
oneOfParts :: Expr Resolved -> Maybe (Text, [Text])
oneOfParts e = do
  pairs <- orEquals e
  case pairs of
    ((lhs0, r0) : rest)
      | not (null rest), all ((== lhs0) . fst) rest -> Just (lhs0, r0 : map snd rest)
    _ -> Nothing
 where
  orEquals x = case carameliseNode x of
    Or _ a b     -> (<>) <$> orEquals a <*> orEquals b
    ROr _ a b    -> (<>) <$> orEquals a <*> orEquals b
    Equals _ a b -> Just [(operandProse a, operandProse b)]
    _            -> Nothing

-- | A pattern as English: unwrap @JUST@, drop the @… has@ scaffolding for
-- nullary constructors.
patternText :: Pattern Resolved -> Text
patternText = \case
  PatApp _ con []  -> spaceCamel (resolvedText con)
  PatApp _ con [p] | nameToText (getActual con) == "JUST" -> patternText p
  -- One argument's own brackets say nothing more inside these ('bracketed').
  PatApp _ con ps  -> appText (spaceCamel (resolvedText con)) ps
  PatVar _ v       -> resolvedText v
  PatLit _ l       -> litText l
  PatCons _ a b    -> patternText a <> " followed by " <> patternText b
  PatExpr _ ex     -> inlineProse ex
 where
  litText (NumericLit _ r) = prettyRatio r
  litText (StringLit _ t)  = t

-- | A constructor's name, or its wording, with the arguments it was given in
-- brackets after it.
appText :: Text -> [Pattern Resolved] -> Text
appText name = \case
  []  -> name
  [p] -> name <> " (" <> unbracketed (patternText p) <> ")"
  ps  -> name <> " (" <> oxford "and" (map patternText ps) <> ")"

-- | The action of an obligation. An act's constructor can carry its own wording
-- (@\@nlg@ on the constructor), which replaces the constructor's name as a
-- party's does ('inlineProse'); the arguments it was given still follow in
-- brackets (assumed, not ruled, decided by Claude 2026-12-16, pending Meng's
-- review). A constructor with no wording reads as it did, and so does any other
-- action ('patternText'), such as a function act, which carries its own
-- wording already (smucclaw/l4-ide#1152).
actionText :: Pattern Resolved -> Text
actionText = \case
  PatApp _ con ps
    | nameToText (getActual con) /= "JUST"
    , Just wording <- constructorWording con -> appText wording ps
  pat -> patternText pat

-- | The wording a constructor carries, read as 'L4.Nlg' reads a name: the
-- definition's own, unless the use site carries one.
constructorWording :: Resolved -> Maybe Text
constructorWording con = normalizeWs . simpleLinearizer <$> wording
 where
  wording = case con of
    Ref ref _ original
      | has original, not (has ref) -> original ^. annoOf % annNlg
      | otherwise                   -> ref ^. annoOf % annNlg
    Def _ name       -> name ^. annoOf % annNlg
    OutOfScope _ n   -> n ^. annoOf % annNlg
  has n = isJust (n ^. annoOf % annNlg)

-- ----------------------------------------------------------------------------
-- Deontic rules
-- ----------------------------------------------------------------------------

deonticClause :: Deonton Resolved -> Clause
deonticClause (MkDeonton _ subj (MkAction _ modal actPat mprov) mopens mdue _until _join mhence mlest) =
  -- The @ONCE …@ join line is not rendered by this export: 'CDeontic' has no
  -- slot for it. That was written when the barrier/fork distinction had no
  -- run-time meaning at all; it now has one (phase 2, 2026-09-08), so the
  -- exported prose is missing a distinction the language draws. The limit is
  -- stated on the doc page for EVERY.
  CDeontic
    (subjectProse subj)
    (modalWord modal)
    Nothing
    (actionText actPat)
    (windowProse mopens mdue)
    (fmap toClause mprov)
    (mhence >>= henceClause)
    (fmap consequence mlest)
 where
  henceClause h
    | Nlg.isFulfilledExpr h = Nothing
    | otherwise     = Just (consequence h)
  -- Who is in breach is part of the rule, so a BREACH BY says so. Without a BY
  -- this names nobody. When the rule runs, a plain LEST BREACH on one party's
  -- MUST, SHANT or DO is read as no LEST and its breach names that party
  -- ('singlePartyLest', smucclaw/l4-ide#1141), but this prose reads the clause
  -- as written, and "the obligation is breached" is still true of it.
  consequence e = case e of
    Breach _ mParty mReason ->
      CLeaf (maybe (fw "the obligation is breached") (\p -> inlineProse p <> " " <> fw "is in breach") mParty
               <> maybe "" (\r -> " " <> fw "because" <> " “" <> inlineProse r <> "”") mReason)
    Refuse _ msg ->
      CLeaf (fw "the model refuses to answer:" <> " “" <> inlineProse msg <> "”")
    _ -> toClause e

-- | The window as one phrase (EVERY-EACH-QUANTIFIER-SPEC §5.1.2): the
-- opening edge, "after 3" / "after 3 of the join" / "after 30 June", then
-- the closing edge, "within 30 of the join" / "before 30 June" — and,
-- beside an opening edge, a bare "within 30" reads "within 30 of that",
-- because it counts from the instant the window opened (re-anchor,
-- §5.1.2.2).
windowProse :: Maybe (Opening Resolved) -> Maybe (Deadline Resolved) -> Maybe Text
windowProse mo md =
    case catMaybes [ fmap openingText mo, fmap (dueText (isJust mo)) md ] of
      []     -> Nothing
      phrases -> Just (Text.intercalate ", " phrases)
 where
  openingText (MkOpening _ d ma) =
    fw "after" <> " " <> inlineProse d <> maybe "" (\ a -> " " <> fw "of" <> " " <> anchorProse a) ma
  -- The duration as prose, then the anchor when there is one (R-Q7,
  -- §5.1.1): "5 of the join", "5 of the deadline", "5 of closingDate".
  -- A deadline of zero leaves no time to act, which is not the same thing as
  -- no deadline at all: a rule with no WITHIN waits for ever. So an unanchored
  -- WITHIN 0 reads "immediately" (legalese/l4-ide#802), and is no longer left
  -- out; beside an opening edge it reads as written, "within 0 of that".
  dueText afterOpening = \ case
    MkDeadline _ d ma
      | isZeroLit d, Nothing <- ma, not afterOpening -> fw "immediately"
      | otherwise ->
          fw "within" <> " " <> inlineProse d
            <> maybe (if afterOpening then " " <> fw "of that" else "") (\ a -> " " <> fw "of" <> " " <> anchorProse a) ma
    MkBefore _ e -> fw "before" <> " " <> inlineProse e
  anchorProse = \ case
    AnchorJoin _     -> fw "the join"
    AnchorDeadline _ -> fw "the deadline"
    AnchorArming _   -> fw "the arming"
    AnchorAt _ e     -> inlineProse e

-- | A part of a contract that can be ended: what holds until then, and what follows
-- each ending that something follows.
endedClause :: [Ending Resolved] -> Expr Resolved -> Maybe (Expr Resolved) -> Clause
endedClause ends part next = case follows of
  [] -> running
  _  -> CAll (running : follows)
 where
  running = led (fw "until" <> " " <> oxford (fw "or") (map endingProse ends)) part
  -- a lead-in is printed over a list only
  led lead e = CLed lead (case toClause e of { c@CAll{} -> c; c@CAny{} -> c; c -> CAll [c] })
  follows =
    [ led (if length ends == 1 then fw "when that has ended" else fw "when that ends because" <> " " <> endingProse e) f
    | e <- ends, Just f <- [maybe next Just (endingHence e)], not (Nlg.isFulfilledExpr f) ]

endingProse :: Ending Resolved -> Text
endingProse = \ case
  EndsUpon _ acts _ -> oxford (fw "or") (map actProse acts)
  EndsOnDay _ day notice withdrawal _ ->
    lastDay day
      <> foldMap (\ a -> ", " <> fw "given that" <> " " <> actProse a) notice
      <> foldMap (\ a -> ", " <> fw "unless" <> " " <> actProse a) withdrawal
 where
  lastDay = \ case
    OnDay _ e       -> fw "the last day" <> " (" <> inlineProse e <> ") " <> fw "is over"
    AfterLength _ e -> inlineProse e <> " " <> fw "have passed"
  actProse a =
    actor a.actor <> " " <> fw "does" <> " " <> actionText a.action.action
      <> foldMap (\ g -> " " <> fw "if" <> " " <> condText g) a.action.provided
      <> foldMap (\ w -> " " <> w) (windowProse a.opens a.due)
  actor = \ case
    OneParty _ p -> inlineProse p
    AnyParty _   -> fw "any party"

-- | The subject of a deontic clause as prose: the party, or the quantifier
-- read aloud (@every Tenant t who …@).
subjectProse :: Subject Resolved -> Text
subjectProse = \case
  Party _ party -> inlineProse party
  Every _ mCast v mRoll mFilter ->
    fw "every" <> " "
      <> maybe "" (\c -> nameToText (getActual c) <> " ") mCast
      <> nameToText (getActual v)
      <> maybe "" (\r -> " " <> fw "in" <> " " <> inlineProse r) mRoll
      <> maybe "" (\f -> case f of
                     Who _ e   -> " " <> fw "who" <> " " <> inlineProse e
                     Whose _ e -> " " <> fw "whose" <> " " <> inlineProse e) mFilter

modalWord :: DeonticModal -> Text
modalWord = \case
  DMust    -> "must"
  DMay     -> "may"
  DMustNot -> "must not"
  DDo      -> "shall"

isZeroLit :: Expr Resolved -> Bool
isZeroLit = \case
  Lit _ (NumericLit _ r) -> r == 0
  _                      -> False

-- | A non-structured leaf value: a formula if it is pure arithmetic, otherwise
-- prose.
leafText :: Expr Resolved -> Text
leafText e
  | isLogic (carameliseNode e) = condText e
  | otherwise                  = inlineProse e
 where
  isLogic = \case
    And{} -> True; Or{} -> True; Not{} -> True
    Equals{} -> True; Geq{} -> True; Leq{} -> True; Gt{} -> True; Lt{} -> True
    _ -> False

-- | A top-level arithmetic chain (a sum/product/… whose operator repeats) with
-- this many operands or more renders as a bulleted list rather than one long
-- formula line.
arithChainMinTerms :: Int
arithChainMinTerms = 4

-- | If an expression is a top-level additive (@+@/@−@) or multiplicative
-- (@×@/@÷@) chain of at least 'arithChainMinTerms' operands, lay it out as a
-- list: a lead-in plus one pre-rendered line per operand. A uniform chain (all
-- @+@, or all @×@) gets a "the sum of" / "the product of" lead and plain lines;
-- a mixed chain gets a neutral lead and an operator word ("plus", "minus",
-- "times", "divided by") in front of each line after the first.
arithChainClause :: Expr Resolved -> Maybe Clause
arithChainClause e = case carameliseNode e of
  Plus{}      -> chain (flattenChain additiveStep "+" e) "+" "the sum of the following" addWord
  Minus{}     -> chain (flattenChain additiveStep "+" e) "+" "the sum of the following" addWord
  Times{}     -> chain (flattenChain multStep "×" e) "×" "the product of the following" mulWord
  DividedBy{} -> chain (flattenChain multStep "×" e) "×" "the product of the following" mulWord
  _           -> Nothing
 where
  chain terms firstOp uniformLead word
    | length terms < arithChainMinTerms = Nothing
    | otherwise =
        let uniform = all ((== firstOp) . fst) terms
            lead    = if uniform then uniformLead else "the following"
            line i (op, t)
              | i == (0 :: Int) || uniform = term t
              | otherwise                  = word op <> " " <> term t
        in Just (CChain lead (zipWith line [0 ..] terms))
  -- A line holds one operand, and says where it ends, so the brackets an operand
  -- is given inside a formula ('rewriteWith') are not needed on it.
  term = unbracketed . leafText
  addWord o = if o == "-" then "minus" else "plus"
  mulWord o = if o == "÷" then "divided by" else "times"

-- | Text without the brackets round the whole of it, if it has them.
unbracketed :: Text -> Text
unbracketed t = case Text.uncons t of
  Just ('(', rest)
    | Just (inner, ')') <- Text.unsnoc rest, balanced (0 :: Int) (Text.unpack inner) -> inner
  _ -> t
 where
  balanced d []         = d == 0
  balanced d ('(' : cs) = balanced (d + 1) cs
  balanced d (')' : cs) = d > 0 && balanced (d - 1) cs
  balanced d (_ : cs)   = balanced d cs

-- | Walk the left spine of an operator chain into @(operator, operand)@ pairs,
-- leftmost first (its operator is the chain's identity, "+" or "×"). Right
-- operands are kept whole — only the same-precedence left spine is flattened, so
-- the result is faithful regardless of nesting.
flattenChain :: (Expr Resolved -> Maybe (Text, Expr Resolved, Expr Resolved))
             -> Text -> Expr Resolved -> [(Text, Expr Resolved)]
flattenChain step identityOp = go []
 where
  go acc e = case step (carameliseNode e) of
    Just (op, a, b) -> go ((op, b) : acc) a
    Nothing         -> (identityOp, e) : acc

additiveStep :: Expr Resolved -> Maybe (Text, Expr Resolved, Expr Resolved)
additiveStep = \case
  Plus _ a b  -> Just ("+", a, b)
  Minus _ a b -> Just ("-", a, b)
  _           -> Nothing

multStep :: Expr Resolved -> Maybe (Text, Expr Resolved, Expr Resolved)
multStep = \case
  Times _ a b     -> Just ("×", a, b)
  DividedBy _ a b -> Just ("÷", a, b)
  _               -> Nothing

-- ----------------------------------------------------------------------------
-- Formula mode (pure arithmetic -> symbols)
-- ----------------------------------------------------------------------------

-- | If the expression is /entirely/ arithmetic over numbers, variables and
-- projections — /and/ actually contains an arithmetic operator at the top (so a
-- bare variable or projection is left as prose) — render it with operator
-- symbols and minimal parentheses.
formulaText :: Expr Resolved -> Maybe Text
formulaText e
  | arithTop (carameliseNode e) = fmap snd (go e)
  | otherwise                   = Nothing
 where
  arithTop = \case
    Plus{} -> True; Minus{} -> True; Times{} -> True
    DividedBy{} -> True; Modulo{} -> True
    _ -> False
  go :: Expr Resolved -> Maybe (Int, Text)
  go expr = case carameliseNode expr of
    Plus _ a b      -> bin 1 " + " a b
    Minus _ a b     -> binRight 1 " − " a b
    Times _ a b     -> multiplicative False 2 " × " False a b
    DividedBy _ a b -> multiplicative False 2 " ÷ " True a b
    Modulo _ a b    -> multiplicative True 2 " mod " True a b
    Lit _ (NumericLit _ r) -> Just (4, numText r)
    Percent _ x     -> do (_, t) <- go x; Just (4, t <> "%")
    App _ n []      -> Just (4, resolvedText n)
    Inert _ t _     -> Just (4, t)   -- a substituted parameter phrase
    -- A refusal has no arithmetic reading; rendering it as prose inside a
    -- formula would read as a quantity. Bail out of formula mode entirely.
    Refuse{}        -> Nothing
    Proj _ a nm     -> do (_, t) <- go a; Just (4, possessiveOf t <> " " <> resolvedText nm)
    -- A non-arithmetic operand (a function call, projection chain, parameter …)
    -- becomes an inline atom rendered as prose, so a formula that mixes
    -- arithmetic with such terms still reads as "a + b × f(x)" rather than
    -- collapsing the whole expression back to nested "the sum of …" prose.
    other           -> Just (4, normalizeWs (simpleLinearizer other))
  bin p op a b = do
    (pa, ta) <- go a
    (pb, tb) <- go b
    Just (p, besideSum a (wrap p pa ta) <> op <> besideSum b (wrap p pb tb))
  -- The right operand of a subtraction or a division keeps its brackets at equal
  -- precedence too: a − (b − c) is not a − b − c, and a ÷ (b × c) is not a ÷ b × c.
  binRight p op a b = do
    (pa, ta) <- go a
    (pb, tb) <- go b
    Just (p, besideSum a (wrap p pa ta) <> op <> besideSum b (wrap (p + 1) pb tb))
  -- 'bin' and 'binRight' print only + and −. A mod binds tighter than either, so
  -- "a − b mod c" is a − (b mod c) by the formula's own rules; but "mod" is a word,
  -- and a reader can take it to cover "a − b". So a mod beside + or − is
  -- bracketed. Decided by the operator alone.
  besideSum x t = case carameliseNode x of
    Modulo{} -> "(" <> t <> ")"
    _        -> t
  wrap parentP childP t = if childP < parentP then "(" <> t <> ")" else t
  -- mod shares a level with × and ÷ but does not reassociate with either:
  -- a × (b mod c), (a × b) mod c and (a mod b) × c are three formulas, and flat
  -- "a × b mod c" can be read as more than one of them. So a mod that is an
  -- operand of × or ÷, and a × or ÷ that is an operand of mod, is bracketed on
  -- either side. Decided by the operators alone.
  multiplicative isMod p op strictRight a b = do
    (pa, ta) <- go a
    (pb, tb) <- go b
    let side x px tx q
          | mixesMod x = "(" <> tx <> ")"
          | otherwise  = wrap q px tx
    Just (p, side a pa ta p <> op <> side b pb tb (if strictRight then p + 1 else p))
   where
    mixesMod x = case carameliseNode x of
      Modulo{}    -> not isMod
      Times{}     -> isMod
      DividedBy{} -> isMod
      _           -> False

numText :: Rational -> Text
numText r = fromMaybe (prettyRatio r) (groupedInt r)

-- ----------------------------------------------------------------------------
-- AST rewrites for readability (dates, large numbers, implicit self)
-- ----------------------------------------------------------------------------

inlineProse :: Expr Resolved -> Text
inlineProse e = case nlgOf e of
  Just t  -> t
  Nothing ->
    let rewritten = rewriteExpr (bracketGlosses e)
    in normalizeWs (fromMaybe (simpleLinearizer rewritten) (formulaText rewritten))

-- | An authored @\@nlg@ sentence on an expression, if present, takes precedence
-- over the structural rendering.
nlgOf :: Expr Resolved -> Maybe Text
nlgOf e = (normalizeWs . simpleLinearizer) <$> (e ^. annoOf % annNlg)

-- | A single bottom-up rewrite of an expression for readability. One pass (not
-- a chain) so an inner transform's 'Inert' result is in place before an outer
-- transform linearizes it.
rewriteExpr :: Expr Resolved -> Expr Resolved
rewriteExpr = rewriteWith noReading

-- | One expression as 'rewriteWith' leaves it, with what a call around it needs
-- to know: 'callOpen', that it is a call or a clause that runs on, and 'open',
-- that it has no closing word at all.
data Phrased = Phrased
  { phrased  :: Expr Resolved
  , callOpen :: Bool
  , open     :: Bool
  }

-- | 'rewriteExpr' with what the document knows. Bottom-up, so a call's arguments
-- are already phrased when the call is, and a herald is spliced here and not
-- beforehand: spliced first, its arguments would miss every rewrite below and
-- print raw, in the middle of an otherwise readable sentence.
rewriteWith :: Reading -> Expr Resolved -> Expr Resolved
rewriteWith rd0 e0 = alone (go e0)
 where
  -- A ledger write that is the whole of what is read needs no brackets: nothing
  -- comes before it ('rw'). Below a WHERE or a LET it is still the whole.
  alone r = case (written e0, r) of
    (Record _ _ _ _ _ Nothing, Inert ann t ctx) -> Inert ann (unbracketed t) ctx
    (Update{}, Inert ann t ctx) -> Inert ann (unbracketed t) ctx
    _ -> r
  written = \case
    Where _ b _ -> written b
    LetIn _ _ b -> written b
    x           -> x
  rd = rd0 { rdNested = rd0.rdNested <> nestedCalls e0 }
  -- 'transformOf', except that an arithmetic node also sees its operands as
  -- they were before they were rewritten ('groupOperands').
  go = (.phrased) . step
  -- One node, rewritten once. A call's arguments keep what its brackets ask of
  -- them, so asking rewrites nothing again: a call that rewrote an argument to
  -- ask about it took twice as long with each level of nesting.
  step e = Phrased{phrased, callOpen, open = callOpen || slotRunsOn phrased (leafText phrased)}
   where
    args = case e of
      App _ _ as -> map step as
      _          -> []
    kids = case e of
      App ann n _ -> App ann n (map (.phrased) args)
      _           -> over (gplate @(Expr Resolved)) go e
    phrased = rw (herald (map (.callOpen) args) (groupOperands e kids))
    callOpen = callEndsOpen e args || endsInClause (carameliseNode e)
  inert ann t = Inert ann t InertCtxNone
  herald opens = \case
    -- A date given as literals reads as the date, whatever its rule's sentence.
    App ann n args | Just (d, m, y) <- daydateLiteral n args -> inert ann (Text.unwords [d, m, y])
    App ann n args | nameIs "Date" n, Just t <- dateFromArgs args -> inert ann t
    App ann n args | Just t <- monthDateFromArgs n args -> inert ann t
    App ann n [f, xs] | Just t <- quantified n f xs -> inert ann t
    -- Joined lists read as one list, so a long chain of them can be laid out.
    App ann n [a, b] | resolvedText n == "append", fromPrelude n -> Cons ann a b
    App ann n args
      | Just followed <- heraldSlots n args ->
          substituteNlgCallMarked rd.rdHeralds
            (App ann n (zipWith3 (\f o a -> asText (filler f o) a) followed (argsEndOpen opens args) args))
      | readsAsFunction n args -> substituteNlgCallMarked rd.rdHeralds (App ann n (map (asText leafText) args))
      | otherwise -> substituteNlgCallMarked rd.rdHeralds (App ann n (map (asText (argument leafText)) args))
    e -> substituteNlgCallMarked rd.rdHeralds e
  asText f a = Inert (a ^. annoOf) (f a) InertCtxNone
  -- An arithmetic argument is bracketed: printed as a formula it has no end, and
  -- "f2 for 2 and x − 3" also reads as @`f2` 2 x MINUS 3@. So does a sentence's
  -- slot: "twice (x − 3)". A maths function brackets its argument itself
  -- ("sqrt(x)"), and a present value reads as the value.
  argument f a
    | isArithmetic (carameliseNode a), isNothing (nlgOf a) = bracketed (f a)
    | otherwise = f a
  -- A sentence's slot. A condition with no closing word, in a slot the
  -- sentence's own words come after, is bracketed ('slotRunsOn'): "it is not
  -- the case that X is disclosed" is also how @NOT (`disclosed` X)@ reads. Told
  -- by where the slot is in the sentence, not by what its words say; in the last
  -- slot nothing follows it.
  --
  -- So is a call that ends with such a condition ('callEndsOpen'): with no
  -- brackets of its own, "fb for p and (q implies r) is shown" is also how
  -- @`fb` (p AND (`shown` (q IMPLIES r)))@ reads.
  filler followed open a
    | followed, slotRunsOn a t || open = bracketed t
    | otherwise                         = t
   where
    t = argument (slotText rd) a
  -- 'callEndsOpen' for each argument of a call, read from the call as it was
  -- before its arguments were rewritten.
  argsEndOpen opens args
    | length opens == length args = opens
    | otherwise                   = map (const False) args
  -- Whether a call, printed, ends with an argument that has no closing word, so
  -- that the call has none either and runs on into whatever follows it. A call
  -- that reads as f(x), or as a date, closes itself; a call with a sentence ends
  -- where the sentence does, unless its last slot holds such an argument; any
  -- other call ends with its last argument. Read from the shape of the call and
  -- of its sentence, not from any word. An argument has no closing word when it
  -- is such a call, one that 'endsInClause', or a condition that 'slotRunsOn' as
  -- it reads once rewritten ('step').
  callEndsOpen o args = isNothing (nlgOf o) && case carameliseNode o of
    App _ m margs@(_ : _)
      | isJust (daydateLiteral m margs) -> False
      | nameIs "Date" m, isJust (dateFromArgs margs) -> False
      | isJust (monthDateFromArgs m margs) -> False
      | [f, xs] <- margs, isJust (quantified m f xs) -> False
      | Just (nlg, inputs) <- Map.lookup (getUnique m) rd.rdHeralds.nlgSentences, length inputs == length margs ->
          let bound = zip inputs args
              refs  = Nlg.nlgRefs nlg
          in case [ a | (i, a) <- bound, i `notElem` refs ] of
               []       -> or [ a.open | (i, a) <- bound, not (i `Set.member` Nlg.refsFollowedByWords nlg), not (i `Set.member` Nlg.omittedRefs nlg) ]
               leftover -> (last leftover).open
      | readsAsFunction m margs -> False
      -- A mixfix call ends as its pattern does: with a word, or with the
      -- argument in its last hole. 'slotArg' brackets that argument when it is
      -- compound, but "[p] beats (q and r) is shown" still reads as if "is
      -- shown" were said of "q and r", so the call is bracketed whole.
      | Just toks <- mixfixTokens m margs -> last toks == "_" && (last args).open
      | Just slots <- patternSlots rd m margs -> case last slots of
          SlotArg i -> (args !! i).open
          SlotWord _ -> False
      | otherwise -> (last args).open
    _ -> False
  -- For each argument of a call whose sentence fits it, whether the sentence's
  -- words come after its slot.
  heraldSlots n args = case Map.lookup (getUnique n) rd.rdHeralds.nlgSentences of
    Just (nlg, inputs)
      | length inputs == length args ->
          Just (map (`Set.member` Nlg.refsFollowedByWords nlg) inputs)
    _ -> Nothing
  -- A call that the f(x) clause in 'rw' prints, with its argument in brackets
  -- already: exactly one argument, a name in 'mathUnaryFns', and no sentence that
  -- the clause above would splice in first. The same conditions as that clause,
  -- so a rule that only shares the name ("round" with two inputs, or a "floor"
  -- or the library's "exp" with a sentence) is bracketed like any other call.
  -- JUST is a constructor, and reads as its value.
  readsAsFunction n args
    | nameIs "JUST" n = True
    | [_] <- args     = Map.member (nameToText (getActual n)) mathUnaryFns && not (heraldFits n args)
    | otherwise       = False
  heraldFits n args = case Map.lookup (getUnique n) rd.rdHeralds.nlgSentences of
    Just (_, inputs) -> length inputs == length args
    Nothing          -> False
  -- An operand that is a call, a rule's sentence or an IF is printed as prose,
  -- and prose has no end: "f2 for 2 and x − 3" is also how @`f2` 2 (x MINUS 3)@
  -- would read, and "if c then 1 else 10 − x" how the IF with a subtraction in
  -- its ELSE would. So such an operand of an arithmetic operator is bracketed.
  -- It is told by the shape it had before it was rewritten, since rewritten it is
  -- 'Inert' text like any other leaf; a date written as literals, or a maths
  -- function, says where it ends and is not bracketed. No word of a name or a
  -- sentence is read.
  groupOperands orig new = case (carameliseNode orig, new) of
    (Plus _ a b,      Plus ann a' b')      -> Plus ann (operand a a') (operand b b')
    (Minus _ a b,     Minus ann a' b')     -> Minus ann (operand a a') (operand b b')
    (Times _ a b,     Times ann a' b')     -> Times ann (operand a a') (operand b b')
    (DividedBy _ a b, DividedBy ann a' b') -> DividedBy ann (operand a a') (operand b b')
    (Modulo _ a b,    Modulo ann a' b')    -> Modulo ann (operand a a') (operand b b')
    -- The base of a BUT WITH is bracketed on the same terms.
    (Update _ a _ _,  Update ann a' nes t) -> Update ann (operand a a') nes t
    _ -> new
  -- 'bracketed', not a bare pair: a ledger write arrives bracketed already.
  operand o o'
    | opensAtEnd (carameliseNode o) =
        Inert (o' ^. annoOf) (bracketed (normalizeWs (simpleLinearizer o'))) InertCtxNone
    | otherwise = o'
  opensAtEnd = \case
    App _ n args@(_ : _) ->
      isNothing (daydateLiteral n args)
        && not (nameIs "Date" n && isJust (dateFromArgs args))
        && isNothing (monthDateFromArgs n args)
        && not (readsAsFunction n args)
    AppNamed{}   -> True
    IfThenElse{} -> True
    MultiWayIf{} -> True
    Consider{}   -> True
    n            -> endsInClause n
  isArithmetic = \case
    Plus{} -> True; Minus{} -> True; Times{} -> True; DividedBy{} -> True; Modulo{} -> True
    _ -> False
  rw = \case
    -- A BUT WITH ends in a list, so it has no closing word: "the person but
    -- with age is 41's age" reads as the age of 41. Wherever it is part of
    -- something larger it is bracketed; 'alone' takes the brackets off when it
    -- is the whole of what is read.
    u@Update{} -> inert (u ^. annoOf) (bracketed (normalizeWs (simpleLinearizer u)))
    -- Drop WHERE / LET … IN binding wrappers; the body still reads.
    Where _ e _ -> e
    LetIn _ _ e -> e
    -- The implicit computed-field self.
    App ann n [] | nameIs "_self" n -> inert ann "it"
    Concat ann es -> inert ann (textParts es)
    -- Unary maths read as f(x), not "f with x".
    App ann n [x] | Just fn <- Map.lookup (nameToText (getActual n)) mathUnaryFns ->
      inert ann (fn <> "(" <> unbracketed (leafText x) <> ")")
    -- Unary date/time component primitives read as "the year of x", not
    -- "DATE_YEAR with x". These appear in library bodies (and inlined calls).
    App ann n [x] | Just phrase <- Map.lookup (nameToText (getActual n)) builtinUnaryOf ->
      inert ann ("the " <> phrase <> " of " <> leafText x)
    -- Mixfix: interleave the arguments into the @_@ holes.
    App ann n args@(_ : _) | Just txt <- interleaveMixfix rd n args -> inert ann txt
    App ann n args@(_ : _) | Just txt <- patternMixfix rd n args -> inert ann txt
    -- A function whose name ends in a preposition reads "minimum of x and y",
    -- not the linearizer's "minimum of with x and y".
    App ann n args@(_ : _) | endsInPreposition n ->
      inert ann (resolvedText n <> " " <> oxford "and" (map leafText args))
    -- A call to a rule reads by what the rule returns.
    App ann n args@(_ : _) | Just boolean <- Map.lookup (getUnique n) rd.rdRules ->
      inert ann (callPhrase n boolean args)
    -- A boolean field access drops the possessive: "the car has four wheels".
    Proj ann a n | predicateField n ->
      inert ann (leafText a <> " " <> resolvedText n)
    Proj ann a n | Just t <- booleanFieldPhrase rd a n -> inert ann t
    -- A present value reads as the value.
    App _ n [x] | nameIs "JUST" n -> x
    -- Comma-group large integers.
    Lit ann (NumericLit _ r) | Just t <- groupedInt r -> inert ann t
    -- The constructs below exist on unstable and not on main, so the prose pass
    -- ported from legalese/l4-ide#802 had no word for them, and they fell to the
    -- linearizer, which echoes their keywords ("record balance is 100"). Each is
    -- said here instead; @jl4/tests-cli/fixtures/render-unstable-constructs.l4@
    -- pins every one.
    --
    -- A ledger write (STATE-AS-LEDGER) is the value it records, and says where.
    -- One with a HENCE is a step of a contract, and is left for 'toClause',
    -- which every HENCE and LEST reaches, to lay out with what follows it.
    --
    -- Its value comes first and no word of its own opens it, so ", recorded as
    -- balance" can also attach to whatever comes before the value: "plain1 of
    -- 100, recorded as balance" is how both @`plain1` (RECORD `balance` IS 100)@
    -- and @RECORD `balance` IS (`plain1` 100)@ would read. So a write is
    -- bracketed here, wherever it is part of something larger: a call's
    -- argument, a sentence's slot, a mixfix hole, an operand, a branch, a list's
    -- element. A write that is the whole of what is read is not ('alone'). Told
    -- by the node, not by its words; a read and a refusal open with words of
    -- their own and are left.
    Record ann mParty cell val isOfficial Nothing ->
      inert ann (bracketed (leafText val <> ", " <> fw "recorded as" <> " " <> leafText cell <> ledgerOf mParty isOfficial))
    -- A ledger read is the value recorded there: the last one, which may be
    -- absent, or all of them.
    ReadCell ann mParty isOfficial mode cell -> inert ann $ case mode of
      RecallLast -> fw "the value last recorded as" <> " " <> leafText cell <> ledgerOf mParty isOfficial <> ", " <> fw "if any"
      RecallAll  -> fw "every value recorded as" <> " " <> leafText cell <> ledgerOf mParty isOfficial <> ", " <> fw "oldest first"
    -- A read of the norm log (NORM-LOG-SPEC N4b): named, not described; the
    -- pattern is not an expression, so it has no leaves to show.
    ReadNorm ann w _ _ _ _ _ _ _ -> inert ann (fw ("a read of the norm log: " <> Text.toLower (readWordText w)))
    -- A lifecycle noun as a value, in the words a deadline's anchor uses
    -- ('deonticClause', @anchorProse@).
    Lifecycle ann p -> inert ann $ case p of
      LifecycleJoin     -> fw "the join"
      LifecycleDeadline -> fw "the deadline"
      LifecycleArming   -> fw "the arming"
      LifecycleInstant  -> fw "the instant"
    -- A refusal is not a value, and says so in the author's words.
    Refuse ann msg -> inert ann (fw "the model refuses to answer:" <> " " <> leafText msg)
    e -> e

-- | Whose ledger a write or a read is on, after the cell's name: nothing for the
-- acting party's own.
ledgerOf :: Maybe (Expr Resolved) -> Bool -> Text
ledgerOf mParty isOfficial
  | isOfficial       = " " <> fw "in the official record"
  | Just q <- mParty = " " <> fw "in" <> " " <> possessiveOf (leafText q) <> " " <> fw "record"
  | otherwise        = ""

mathUnaryFns :: Map.Map Text Text
mathUnaryFns = Map.fromList
  [ ("exp", "exp"), ("ln", "ln"), ("log", "log"), ("sqrt", "sqrt")
  , ("abs", "abs"), ("floor", "floor"), ("ceiling", "ceil"), ("round", "round") ]

-- | Unary date/time-component builtins, rendered as "the <word> of <x>".
builtinUnaryOf :: Map.Map Text Text
builtinUnaryOf = Map.fromList
  [ ("DATE_YEAR", "year"), ("DATE_MONTH", "month"), ("DATE_DAY", "day")
  , ("DATETIME_DATE", "date"), ("DATETIME_TIME", "time")
  , ("DATETIME_TZ", "time zone")
  , ("TIME_HOUR", "hour"), ("TIME_MINUTE", "minute"), ("TIME_SECOND", "second")
  , ("DATETIME_SERIAL", "serial number"), ("TIME_SERIAL", "serial number")
  , ("DATE_SERIAL", "serial number") ]

-- | A list operation over a one-input function, said with the function's input
-- as the thing being talked about. "at least one item d of the family is such
-- that d is living" says what a herald with a slot for the function cannot,
-- because that slot would have to hold the condition and name its subject.
quantified :: Resolved -> Expr Resolved -> Expr Resolved -> Maybe Text
quantified n f xs = case carameliseNode f of
  Lam _ (MkGivenSig _ [MkOptionallyTypedName _ v _ _]) body
    | Just frame <- Map.lookup (resolvedText n) frames, fromPrelude n ->
        Just (frame (resolvedText v) (leafText xs) (leafText body))
  _ -> Nothing
 where
  frames = Map.fromList
    [ ("any",    \v l b -> fw "at least one item" <> " " <> v <> " " <> fw "of" <> " " <> l <> " " <> fw "is such that" <> " " <> b)
    , ("all",    \v l b -> fw "every item" <> " " <> v <> " " <> fw "of" <> " " <> l <> " " <> fw "is such that" <> " " <> b)
    , ("filter", \v l b -> fw "the items" <> " " <> v <> " " <> fw "of" <> " " <> l <> " " <> fw "such that" <> " " <> b)
    , ("map",    \v l b -> b <> ", " <> fw "for each item" <> " " <> v <> " " <> fw "of" <> " " <> l)
    , ("fmap",   \v l b -> b <> ", " <> fw "for each item" <> " " <> v <> " " <> fw "of" <> " " <> l)
    ]

-- | Is this name defined in the prelude, and not just named like something there?
fromPrelude :: Resolved -> Bool
fromPrelude r = "prelude.l4" `Text.isSuffixOf` uriText (getUnique r).moduleUri

-- | A call to a rule with no sentence of its own, read from what is known of it:
-- what it gives, and how many inputs it takes. The name stays whole, as the author
-- wrote it, and the arguments follow it.
callPhrase :: Resolved -> Bool -> [Expr Resolved] -> Text
callPhrase n boolean args
  | endsInPreposition n = term <> " " <> andList xs
  | boolean             = term <> " " <> fw "for" <> " " <> andList xs
  | otherwise = case (xs, Text.words name) of
      ([x], [_]) | isCapitalised -> term <> " " <> x
      ([x], ws) | length ws <= 2 -> term <> " " <> fw "of" <> " " <> x
      (_, [_]) | isCapitalised   -> term <> " " <> fw "with" <> " " <> andList xs
      _                          -> term <> " " <> fw "for" <> " " <> andList xs
 where
  name = resolvedText n
  term = "`" <> name <> "`"
  xs   = map leafText args
  isCapitalised = maybe False (isUpper . fst) (Text.uncons name)

-- | A BOOLEAN field states something of its record, so "the processing's the basis
-- is laid down by law" is never right. It reads as its own words, and says which
-- record it is about. An @\@nlg@ on the field is the author's whole wording.
booleanFieldPhrase :: Reading -> Expr Resolved -> Resolved -> Maybe Text
booleanFieldPhrase rd a n
  | not (getUnique n `Set.member` rd.rdBoolFields) = Nothing
  | hasHerald = Just field
  | otherwise = Just (field <> ", " <> fw "for" <> " " <> leafText a)
 where
  field = simpleLinearizer n
  hasHerald = isJust (getActual n ^. annoOf % annNlg) || isJust (getOriginal n ^. annoOf % annNlg)

-- | The phrases of a rule's inputs of a built-in type.
scalarInputs :: TypeSig Resolved -> Set.Set Text
scalarInputs (MkTypeSig _ (MkGivenSig _ names) _) = Set.fromList
  [ spaceCamel (cleanParam (resolvedText r))
  | MkOptionallyTypedName _ r mty _ <- names, isNothing (mty >>= userTypeName) ]

-- | The arguments in a mixfix pattern's holes ('slotArg').
interleaveMixfix :: Reading -> Resolved -> [Expr Resolved] -> Maybe Text
interleaveMixfix rd n args = do
  toks <- mixfixTokens n args
  Just (Text.unwords (fill toks args))
 where
  fill [] _ = []
  fill (t : ts) as
    | t == "_" = case as of
        (a : rest) -> slotArg rd a : fill ts rest
        []         -> t : fill ts as
    | otherwise = t : fill ts as

-- | A mixfix call laid out by its definition's pattern ('mixfixPatterns'),
-- when every slot has its argument and every argument a slot ('slotArg').
patternMixfix :: Reading -> Resolved -> [Expr Resolved] -> Maybe Text
patternMixfix rd n args = do
  slots <- patternSlots rd n args
  let tok = \ case
        SlotWord w -> w
        SlotArg i  -> slotArg rd (args !! i)
  Just (Text.unwords (map tok slots))

-- | The pattern a call is laid out by ('patternMixfix'), if it has one that
-- gives every argument a slot.
patternSlots :: Reading -> Resolved -> [Expr Resolved] -> Maybe [MixfixSlot]
patternSlots rd n args = do
  slots <- Map.lookup (getUnique n) rd.rdMixfix
  let used = List.sort [ i | SlotArg i <- slots ]
  guard (used == [0 .. length args - 1])
  Just slots

-- | An argument in a hole of a mixfix pattern, in any hole, first, middle or
-- last, bracketed unless it reads as one thing ('isCompoundNode'). Without the
-- brackets @(a `reduced by` b) `reduced by` c@ and @a `reduced by` (b `reduced
-- by` c)@ read as the same words, for two different numbers. A call with one
-- argument reads as one thing even when that argument is a condition with no
-- closing word: bracketing it as well made more pairs read alike than it set
-- apart (measured on the two-slot corpus, rf6/gs: the inner run-on at the end
-- of a sentence, "it is shown that p and q and r", is the same for
-- @`tail` (p AND (q AND r))@ and @(`tail` (p AND q)) AND r@, and the second is
-- bracketed already). This is the one rule for a hole; a sentence's slot has
-- its own ('rewriteWith''s @filler@). A mixfix call whose pattern ends with a
-- hole ends as the argument there does ('rewriteWith''s @callEndsOpen@), so
-- in a sentence's slot that the sentence goes on after it is bracketed whole.
slotArg :: Reading -> Expr Resolved -> Text
slotArg rd a
  | compound || slotRunsOn a t = bracketed t
  | otherwise                  = t
 where
  t = slotText rd a
  compound = case a of
    Inert{} -> maybe False (`Set.member` rd.rdNested) (rangeOf a)
    _       -> isCompoundNode a

-- | Text in brackets, unless brackets already enclose the whole of it: one pair
-- says where it starts and ends, and a second, "((x))", says nothing more.
bracketed :: Text -> Text
bracketed t
  | unbracketed t /= t = t
  | otherwise          = "(" <> t <> ")"

-- | What reads as more than one thing beside a pattern's words, decided by shape
-- alone. Only these read as one thing: a literal, a name, a field of one, a
-- percentage of one, a date written as literals, a lifecycle noun, and a call
-- with one argument (a known limit: @(double p) `reduced by` d@ and
-- @double (p `reduced by` d)@ still read alike, because the call's own argument
-- is not bracketed either, 'callPhrase'). Everything else counts: a call of two
-- or more arguments, a record or call with named arguments ("Money where amount
-- is 100 and cur is SGD", after which "reduced by 5" would seem part of its last
-- field), every built-in operator, a denial ("no is false"), a choice (IF,
-- BRANCH, CONSIDER), a list, and a list joined on (FOLLOWED BY, and the
-- prelude's @append@, which reads the same).
isCompoundNode :: Expr Resolved -> Bool
isCompoundNode = \case
  Lit{}       -> False
  Inert{}     -> False   -- already text: 'slotArg' asks 'rdNested' where it came from
  Lifecycle{} -> False
  App _ _ []  -> False
  App _ _ [_] -> False
  App _ n args
    | isJust (daydateLiteral n args)                  -> False
    | nameIs "Date" n, isJust (dateFromArgs args)     -> False
    | isJust (monthDateFromArgs n args)               -> False
  AppNamed _ _ [] _ -> False
  Proj _ a _  -> isCompoundNode a
  Percent _ a -> isCompoundNode a
  _           -> True

-- | The source ranges of the compound nodes of an expression ('isCompoundNode').
nestedCalls :: Expr Resolved -> Set.Set SrcRange
nestedCalls e = Set.fromList
  [ r | c <- toListOf (cosmosOf (gplate @(Expr Resolved))) e, isCompoundNode c, Just r <- [rangeOf c] ]

-- | An argument in a slot among an author's words: a pattern's, or a sentence's.
-- One that is just an input of the rule reads as a blank, as it does in the
-- rule's heading ('slotPhrases'). Any other reads as what it is.
slotText :: Reading -> Expr Resolved -> Text
slotText rd a = case a of
  Inert _ t _ | t `Set.member` rd.rdBlanks -> "[" <> t <> "]"
  App _ n [] | resolvedText n `Set.member` rd.rdSectionBlanks, not (Map.member (getUnique n) rd.rdRules) ->
    "[" <> spaceCamel (cleanParam (resolvedText n)) <> "]"
  -- The same input, made text by the rewrite below the slot: its name as the
  -- linearizer quotes it.
  Inert _ t _ | Just nm <- Text.stripPrefix "`" t >>= Text.stripSuffix "`", nm `Set.member` rd.rdSectionBlanks ->
    "[" <> spaceCamel (cleanParam nm) <> "]"
  _ -> leafText a

nameIs :: Text -> Resolved -> Bool
nameIs t r = nameToText (getActual r) == t

-- | A function whose name ends in a preposition, where "f with x" reads worse
-- than "f x" (e.g. "minimum of", "subject to CPF for").
endsInPreposition :: Resolved -> Bool
endsInPreposition r = case reverse (Text.words (nameToText (getActual r))) of
  (w : _) -> Text.toLower w `Set.member` prepositionWords
  []      -> False

prepositionWords :: Set.Set Text
prepositionWords = Set.fromList
  ["of", "for", "to", "from", "into", "onto", "on", "in", "by", "at"
  , "between", "than", "as", "after", "before", "among", "amongst"
  , "within", "per", "against", "upon", "about", "through", "during", "until"
  , "since", "with"]

-- | A field name that reads as a predicate, so its projection drops the
-- possessive: "the car has four wheels" rather than "the car's has four wheels".
predicateField :: Resolved -> Bool
predicateField r = case Text.words (nameToText (getActual r)) of
  (w : _) -> Text.toLower w `Set.member` predicateLeaders
  []      -> False

predicateLeaders :: Set.Set Text
predicateLeaders = Set.fromList
  ["is", "are", "was", "were", "has", "have", "had", "may", "must", "shall"
  , "can", "could", "should", "will", "does", "did", "do"]

-- | daydate's month helpers, @January 1 1972@, given as literals.
monthDateFromArgs :: Resolved -> [Expr Resolved] -> Maybe Text
monthDateFromArgs n [d, y] = do
  m <- List.lookup (resolvedText n) (zip (map monthName [1 .. 12]) [1 ..] <> zip (map (Text.take 3 . monthName) [1 .. 12]) [1 ..])
  dateFromArgs [d, Lit emptyAnno (NumericLit emptyAnno (fromInteger m)), y]
monthDateFromArgs _ _ = Nothing

dateFromArgs :: [Expr Resolved] -> Maybe Text
dateFromArgs [d, m, y]
  -- Only a day that exists. @Date@ rolls an out-of-range day forward, so printing
  -- 29 February 2025 for what is 1 March would state a date the rule does not.
  -- The month and the day are Ints to Data.Time, and 'fromInteger' to an Int wraps
  -- modulo 2^64 (the month 2^64 + 3 was March), so a month outside 1 to 12 and a
  -- day outside 1 to 31 are refused as the Integers they are, before they are
  -- converted; the year is an Integer to Data.Time and does not wrap.
  | Just di <- intLit d, Just mi <- intLit m, Just yi <- intLit y
  , mi >= 1, mi <= 12, di >= 1, di <= 31
  , isJust (fromGregorianValid yi (fromInteger mi) (fromInteger di)) =
      Just (showInt di <> " " <> monthName mi <> " " <> showInt yi)
dateFromArgs _ = Nothing

intLit :: Expr Resolved -> Maybe Integer
intLit (Lit _ (NumericLit _ r)) | denominator r == 1 = Just (numerator r)
intLit _ = Nothing

groupedInt :: Rational -> Maybe Text
groupedInt r
  | denominator r == 1, abs (numerator r) >= 10000 = Just (groupInt (numerator r))
  | otherwise = Nothing

groupInt :: Integer -> Text
groupInt n =
  let ds = show (abs n)
      grouped = reverse (List.intercalate "," (chunksOf 3 (reverse ds)))
  in Text.pack ((if n < 0 then "-" else "") <> grouped)

showInt :: Integer -> Text
showInt = Text.pack . show

monthName :: Integer -> Text
monthName = \case
  1 -> "January"; 2 -> "February"; 3 -> "March"; 4 -> "April"
  5 -> "May"; 6 -> "June"; 7 -> "July"; 8 -> "August"
  9 -> "September"; 10 -> "October"; 11 -> "November"; 12 -> "December"
  m -> "month " <> showInt m

-- ----------------------------------------------------------------------------
-- Plan construction
-- ----------------------------------------------------------------------------

buildPlan :: ExportConfig -> Module Resolved -> [Module Resolved] -> ExportPlan
buildPlan cfg mainModule0 deps0 =
  MkExportPlan
    { planMainModule = uriText mainUri
    , planModules    = mainPlanModule : importedPlanModules
    }
 where
  -- As in 'buildDocument': the elaborations are not provisions.
  mainModule = stripSectionBinderElaborations mainModule0
  deps       = map stripSectionBinderElaborations deps0
  mainUri = moduleUri' mainModule
  sections = sectionInputWords (nlgFnInfo (mainModule : deps) <> constantWordings (mainModule : deps))
               (mainModule0 : deps0)
  units   = allUnits cfg.mixfixHeadings cfg.mixfixPatterns sections mainModule deps
  graph   = buildGraph mainUri units
  reach   = reachableUnits graph
  indexed = Map.toList graph.ugUnits
  isMain i = Set.member i graph.ugMain

  planUnitOf i u =
    MkPlanUnit
      { planId        = uniqueId u.uPrimary
      , planKind      = u.uKind
      , planHeading   = u.uHeading
      , planReachable = isMain i || Set.member i reach
      , planDefault   = if isMain i then Inline else resolveDisposition cfg u
      }

  mainPlanModule =
    MkPlanModule
      { planModuleUri    = uriText mainUri
      , planModuleLabel  = fst (documentTitleAndBody mainModule)
      , planModuleIsMain = True
      , planUnits        = [ planUnitOf i u | (i, u) <- indexed, isMain i ]
      }

  importedPlanModules =
    [ MkPlanModule
        { planModuleUri    = uriText uri
        , planModuleLabel  = moduleLabel uri
        , planModuleIsMain = False
        , planUnits        = us
        }
    | uri <- importedModuleOrder
    , let us = [ planUnitOf i u | (i, u) <- indexed, not (isMain i), u.uModule == uri ]
    , not (null us)
    ]
  importedModuleOrder = List.nub [ u.uModule | (i, u) <- indexed, not (isMain i) ]

-- ----------------------------------------------------------------------------
-- Title / small helpers
-- ----------------------------------------------------------------------------

-- | The document title and the section to render as its body. When the module
-- has no name of its own but wraps everything in a single leading @SECTION@,
-- that section's name becomes the title and its content is spliced up a level
-- (so a @§ Part 4@ wrapper titles the document and its @§§@ children become
-- the top-level sections). Otherwise the title is the title-cased file name.
documentTitleAndBody :: Module Resolved -> (Text, Section Resolved)
documentTitleAndBody m@(MkModule _ _ root@(MkSection _ mName _ _ _)) =
  case mName of
    Just n  -> (resolvedText n, root)
    Nothing -> case leadingSection root of
      Just hs -> hs
      Nothing -> (titleCase (moduleLabel (moduleUri' m)), root)

-- | Heading + body for an imported module: its leading section marker (when
-- present before any code), otherwise the file name. Mirrors
-- 'documentTitleAndBody' but with a file-name (not title-cased) fallback.
importHeadingAndBody :: NormalizedUri -> Module Resolved -> (Text, Section Resolved)
importHeadingAndBody uri (MkModule _ _ root@(MkSection _ mName _ _ _)) =
  case mName of
    Just n  -> (resolvedText n, root)
    Nothing -> case leadingSection root of
      Just hs -> hs
      Nothing -> (moduleLabel uri, root)

-- | Whether an imported module carries its own section title — a named module
-- root or a single leading section marker — as opposed to having nothing but a
-- file name to label it by. Drives whether it is wrapped under the generic
-- "Imported definitions" appendix.
importHasSectionTitle :: Module Resolved -> Bool
importHasSectionTitle (MkModule _ _ root@(MkSection _ mName _ _ _)) =
  isJust mName || isJust (leadingSection root)

-- | If a section is just a single named subsection with no loose declarations
-- before it, return that subsection's name and the subsection itself — the
-- "first section marker" used as a title/heading.
leadingSection :: Section Resolved -> Maybe (Text, Section Resolved)
leadingSection (MkSection _ _ _ _ decls) =
  case (any isUnitDecl decls, [ s | Section _ s <- decls ]) of
    (False, [s@(MkSection _ (Just sn) _ _ _)]) -> Just (resolvedText sn, s)
    _ -> Nothing
 where
  isUnitDecl = \case
    Decide{}  -> True
    Declare{} -> True
    Assume{}  -> True
    _         -> False

-- | Render an imported module as a section, preserving its own section markers.
buildImportSection
  :: SectionListing -> (Block -> Int) -> Map.Map Unique Block -> NormalizedUri -> Module Resolved -> DocSection
buildImportSection wordings rankOf bmap uri m =
  let (heading, MkSection _ _ _ mgiven decls) = importHeadingAndBody uri m
  in MkDocSection
    { sectionNumber  = ""
    , sectionHeading = Just heading
    , sectionGroups  = groupByKind rankOf (givenBlocks wordings True mgiven <> orderedBlocks bmap decls)
    , sectionSubs    = [ toDocSection wordings True rankOf bmap s | Section _ s <- decls ]
    }

titleCase :: Text -> Text
titleCase =
    Text.unwords
  . map cap
  . Text.words
  . Text.map (\c -> if c == '-' || c == '_' then ' ' else c)
 where
  cap w = case Text.uncons w of
    Just (c, rest) -> Text.cons (toUpper c) rest
    Nothing        -> w

resolvedText :: Resolved -> Text
resolvedText = nameToText . getActual

moduleUri' :: Module Resolved -> NormalizedUri
moduleUri' (MkModule _ uri _) = uri

uriText :: NormalizedUri -> Text
uriText u = (fromNormalizedUri u).getUri

moduleLabel :: NormalizedUri -> Text
moduleLabel u =
  let full = uriText u
      lastSeg = List.last (Text.splitOn "/" full)
  in fromMaybe lastSeg (Text.stripSuffix ".l4" lastSeg)

uniqueId :: Unique -> Text
uniqueId mu =
  Text.pack [mu.sort] <> ":" <> Text.pack (show mu.unique) <> ":" <> uriText mu.moduleUri

typeText :: Type' Resolved -> Text
typeText = \case
  TyApp _ n args -> case (resolvedText n, args) of
    ("MAYBE", [t]) -> typeText t <> ", " <> fw "if any"
    ("LIST", [t])  -> fw "list of" <> " " <> typeText t
    (name, [])     -> maybe (spaceCamel name) fw (Map.lookup name builtinTypeGloss)
    (name, _)      -> spaceCamel name <> " of " <> Text.intercalate ", " (map typeText args)
  Fun{}         -> "a function"
  Forall _ _ ty -> typeText ty
  Type{}        -> "a type"
  InfVar{}      -> "an inferred type"

-- | The built-in types, as a reader of a contract would name them.
builtinTypeGloss :: Map.Map Text Text
builtinTypeGloss = Map.fromList
  [ ("NUMBER", "number"), ("INTEGER", "whole number"), ("STRING", "text")
  , ("BOOLEAN", "yes or no"), ("DATE", "date"), ("TIME", "time")
  , ("DATETIME", "date and time"), ("MONEY", "amount of money")
  , ("PERCENT", "percentage") ]

-- ----------------------------------------------------------------------------
-- JSON
-- ----------------------------------------------------------------------------

instance Aeson.ToJSON UnitKind where
  toJSON = \case
    RuleUnit       -> Aeson.String "rule"
    TypeUnit       -> Aeson.String "type"
    AssumptionUnit -> Aeson.String "assumption"

instance Aeson.ToJSON Disposition where
  toJSON = \case
    Inline    -> Aeson.String "inline"
    Reference -> Aeson.String "reference"
    Exclude   -> Aeson.String "exclude"
    Hidden    -> Aeson.String "hidden"

instance Aeson.ToJSON RenderedAs where
  toJSON RenderedInline = Aeson.object ["kind" .= ("inline" :: Text)]
  toJSON (RenderedReference f) = Aeson.object ["kind" .= ("reference" :: Text), "forced" .= f]

instance Aeson.ToJSON Clause where
  toJSON = \case
    CLeaf t -> Aeson.object ["$type" .= ("leaf" :: Text), "text" .= t]
    CFields fs -> Aeson.object
      ["$type" .= ("fields" :: Text), "fields" .= map pair fs]
    CAll cs -> Aeson.object ["$type" .= ("all" :: Text), "clauses" .= cs]
    CAny cs -> Aeson.object ["$type" .= ("any" :: Text), "clauses" .= cs]
    CIf chain els -> Aeson.object
      ["$type" .= ("if" :: Text), "branches" .= map cond chain, "otherwise" .= els]
    CCases subj brs -> Aeson.object
      ["$type" .= ("cases" :: Text), "subject" .= subj, "cases" .= map cond brs]
    CDeontic party modal chosen action due provided hence lest -> Aeson.object $
      [ "$type" .= ("deontic" :: Text), "party" .= party, "modal" .= modal ]
      -- Only when the module chose a word for this modal: "modal" is what the
      -- clause is and does not change; these two say what is printed for it, and
      -- what chose it. A document of a module that chooses nothing is unchanged.
      <> [ field
         | Just c <- [chosen]
         , field <- [ "modalWord" .= c.word, "modalSetting" .= c.setting ]
         ]
      <> [ "action" .= action, "deadline" .= due, "provided" .= provided
         , "hence" .= hence, "lest" .= lest ]
    CChain lead items -> Aeson.object
      [ "$type" .= ("chain" :: Text), "lead" .= lead, "items" .= items ]
    CTable cols rows -> Aeson.object
      [ "$type" .= ("table" :: Text), "columns" .= cols, "rows" .= rows ]
    CWhere body defs -> Aeson.object
      [ "$type" .= ("where" :: Text), "body" .= body, "definitions" .= map whereDef defs ]
    CLed lead body -> Aeson.object
      [ "$type" .= ("led" :: Text), "lead" .= lead, "body" .= body ]
    CLeadIn lead body -> Aeson.object
      [ "$type" .= ("leadIn" :: Text), "lead" .= lead, "body" .= body ]
    CLabel label body -> Aeson.object
      [ "$type" .= ("labelled" :: Text), "label" .= label, "body" .= body ]
   where
    pair (k, v) = Aeson.object ["label" .= k, "value" .= v]
    cond (c, cl) = Aeson.object ["condition" .= c, "clause" .= cl]
    whereDef (h, c, cl) = Aeson.object ["heading" .= h, "connector" .= c, "clause" .= cl]

instance Aeson.ToJSON Block where
  toJSON b = Aeson.object
    [ "id"           .= b.blockId
    , "kind"         .= b.blockKind
    , "heading"      .= b.blockHeading
    , "sentence"     .= b.blockSentence
    , "connector"    .= b.blockConnector
    , "body"         .= b.blockBody
    , "renderedAs"   .= b.blockRenderedAs
    , "citation"     .= b.blockCitation
    , "sources"      .= b.blockSources
    , "sourceModule" .= b.blockSourceModule
    , "imported"     .= b.blockImported
    ]

instance Aeson.ToJSON DocGroup where
  toJSON g = Aeson.object ["label" .= g.groupLabel, "lead" .= g.groupLead, "blocks" .= g.groupBlocks]

instance Aeson.ToJSON DocSection where
  toJSON s = Aeson.object
    [ "number"      .= s.sectionNumber
    , "heading"     .= s.sectionHeading
    , "groups"      .= s.sectionGroups
    , "subsections" .= s.sectionSubs
    ]

instance Aeson.ToJSON Document where
  toJSON d = unmarked (Aeson.object ["title" .= d.docTitle, "sections" .= d.docSections])
   where
    -- The marks are a matter between this module and the writers.
    unmarked = \case
      Aeson.String t -> Aeson.String (stripFrameMarks t)
      Aeson.Array a  -> Aeson.Array (fmap unmarked a)
      Aeson.Object o -> Aeson.Object (fmap unmarked o)
      v              -> v

instance Aeson.ToJSON PlanUnit where
  toJSON p = Aeson.object
    [ "id"                 .= p.planId
    , "kind"               .= p.planKind
    , "heading"            .= p.planHeading
    , "reachable"          .= p.planReachable
    , "defaultDisposition" .= p.planDefault
    ]

instance Aeson.ToJSON PlanModule where
  toJSON p = Aeson.object
    [ "uri"    .= p.planModuleUri
    , "label"  .= p.planModuleLabel
    , "isMain" .= p.planModuleIsMain
    , "units"  .= p.planUnits
    ]

instance Aeson.ToJSON ExportPlan where
  toJSON p = Aeson.object ["mainModule" .= p.planMainModule, "modules" .= p.planModules]
