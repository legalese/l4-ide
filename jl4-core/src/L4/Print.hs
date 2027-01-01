module L4.Print where

import Base
import qualified Base.Map as Map
import qualified Base.Set as Set
import qualified Base.Text as Text
import L4.Annotation (AnnoElement_ (..), Anno_ (..), ConcreteSyntaxNode_ (..), CsnCluster_ (..), HasAnno (..))
import L4.Evaluate.ValueLazy as Lazy
import qualified L4.Lexer as Lexer
import L4.Print.Columnar (Cell, Grid, DittoOpts, defaultDittoOpts, renderDittoGrid)
import L4.Print.Layout (layoutUnboundedLocal)
import L4.Parser.SrcSpan (SrcPos, SrcRange (..))
import L4.Syntax
import qualified L4.TypeCheck.Environment as TCEnv
import qualified L4.TypeCheck.Types as TC

import Data.Char
import Data.Time (UTCTime, toGregorian)
import Data.Time.LocalTime (TimeOfDay(..))
import qualified Data.Time.Format as TimeFormat
import qualified Data.Time.Zones as TZ
import qualified Data.Time.Zones.All as TZAll
import qualified Data.Text.Encoding as TE
import Control.Exception (IOException, catch)
import qualified Optics
import System.IO.Unsafe (unsafePerformIO)
import Prettyprinter
import Prettyprinter.Render.Text
import qualified Data.List.NonEmpty as NE
import L4.Utils.Ratio (prettyRatio, prettyRatioExact)
import L4.Instant (dayNumberFromDay, renderDatedInstant, serialFromUTCTime)
import L4.Evaluate.Operators
import L4.EvaluateLazy.Endings (EndingView (..), WithdrawalView (..), viewEndings)
import L4.Names
import L4.Desugar
import Control.Category ((>>>))
import System.FilePath (takeFileName)

prettyLayout :: LayoutPrinter a => a -> Text
prettyLayout a = docText $ printWithLayout a

-- | One line per hard line break, however long: the same text as
-- @layoutPretty (LayoutOptions Unbounded)@, in time linear in the text when
-- every group fits (smucclaw/l4-ide#1075; Note [Why L4.Print does not use
-- the library's Unbounded layout] in "L4.Print.Layout").
docText :: Doc ann -> Text
docText = renderStrict . layoutUnboundedLocal

-- | A map from constructor 'Unique' to its field names (in order).
-- Used for pretty-printing constructor values with named fields.
type ConstructorFieldNames = Map Unique [Text]

-- | Build a 'ConstructorFieldNames' map from type-checker 'EntityInfo'.
-- For each constructor, extracts the parameter names from its function type.
extractConstructorFieldNames :: TC.EntityInfo -> ConstructorFieldNames
extractConstructorFieldNames ei = Map.fromList
  [ (u, names)
  | (u, (_name, TC.KnownTerm ty Constructor)) <- Map.toList ei
  , let names = fieldNamesFromType ty
  , not (null names)
  ]
  where
    fieldNamesFromType :: Type' Resolved -> [Text]
    fieldNamesFromType (Fun _ params _) = mapMaybe paramName params
    fieldNamesFromType (Forall _ _ inner) = fieldNamesFromType inner
    fieldNamesFromType _ = []

    paramName :: OptionallyNamedType Resolved -> Maybe Text
    paramName (MkOptionallyNamedType _ (Just n) _) = Just (resolvedToText n)
    paramName _ = Nothing

    resolvedToText :: Resolved -> Text
    resolvedToText r = case rawName (getActual r) of
      NormalName t -> t
      QualifiedName _ t -> t
      PreDef t -> t

-- | Hack to get the lines of a document as 'Doc'. Used for the trace printer
-- and in situations where we need to prefix all the lines with something else.
--
docLines :: Doc ann -> [Doc ann]
docLines = fmap pretty . Text.lines . docText

prettyLayout' :: LayoutPrinter a => a -> String
prettyLayout' = Text.unpack . prettyLayout

-- | Ditto-aware printer for 'MultiWayIf' (BUILD-SPEC §5.2, preferred minimal
-- wiring). Renders the @BRANCH@ header structurally and delegates the arm block
-- to 'renderDittoGrid' so that repeated guard tokens collapse to column-aligned
-- carets (@^@). For any other expression it falls back to the canonical
-- 'prettyLayout', leaving the default printer untouched.
--
-- This adds NO AST node: ditto is an emission-layer concern only. The guard of
-- each arm is decomposed into per-field @[field, operator, value]@ slots with an
-- @AND@ connector between present conjuncts; @IF@, @THEN@ and the result
-- expression are kept spelled out on every arm (only the guard cells ditto). The
-- shared field ordering across arms is what makes column @j@ a stable logical
-- slot — the precondition 'renderDittoGrid' needs to align carets correctly.
prettyLayoutDitto :: LayoutPrinterWithName a => DittoOpts -> Expr a -> Text
prettyLayoutDitto opts = \ case
  MultiWayIf _ conds o ->
    let grid      = multiWayIfGrid conds
        gridText  = renderDittoGrid opts grid
        gridLines = if null conds then [] else Text.splitOn "\n" gridText
        results   = map (\ (MkGuardedExpr _ _ r) -> prettyLayout r) conds
        armLines  = zipWith (\ g r -> "  IF " <> g <> " THEN " <> r) gridLines results
        otherLine = "  OTHERWISE " <> prettyLayout o
    in Text.intercalate "\n" (["BRANCH"] <> armLines <> [otherLine])
  e -> prettyLayout e

-- | 'prettyLayoutDitto' with 'defaultDittoOpts'.
prettyLayoutDitto' :: LayoutPrinterWithName a => Expr a -> Text
prettyLayoutDitto' = prettyLayoutDitto defaultDittoOpts

-- | Build the guard 'Grid' for a list of BRANCH arms. Each arm's guard is split
-- into conjuncts (an @AND@-chain), each conjunct into @[field, op, value]@; the
-- conjuncts are then placed into columns keyed by field text, using first-
-- appearance order across all arms so identical fields share a column.
multiWayIfGrid :: LayoutPrinterWithName a => [GuardedExpr a] -> Grid
multiWayIfGrid conds = map row armConjs
  where
    guardOf :: GuardedExpr a -> Expr a
    guardOf (MkGuardedExpr _ g _) = g

    -- per arm: the list of (field-key, [fieldCell, opCell, valCell]) conjuncts
    armConjs :: [[(Text, [Cell])]]
    armConjs = map (map conjunctCells . scanAnd . guardOf) conds

    -- global column order: every distinct field, first-appearance order
    fieldOrder :: [Text]
    fieldOrder = nub [ k | arm <- armConjs, (k, _) <- arm ]

    row :: [(Text, [Cell])] -> [Cell]
    row arm = concat (zipWith fieldBlock [0 ..] fieldOrder)
      where
        present :: Text -> Bool
        present k = isJust (lookup k arm)

        anyEarlier :: Int -> Bool
        anyEarlier idx = any present (take idx fieldOrder)

        fieldBlock :: Int -> Text -> [Cell]
        fieldBlock idx k =
          let conn = if idx > (0 :: Int)
                       then [ if present k && anyEarlier idx then Just "AND" else Nothing ]
                       else []
              body = fromMaybe [Nothing, Nothing, Nothing] (lookup k arm)
          in conn <> body

-- | Decompose one guard conjunct into a field key plus its @[field, op, value]@
-- cells. Recognised comparison operators get a three-cell decomposition;
-- anything else becomes a single spelled-out cell (keyed by its own text) with
-- empty operator/value slots.
conjunctCells :: LayoutPrinterWithName a => Expr a -> (Text, [Cell])
conjunctCells e = case e of
  Equals _ l r -> cmp l "EQUALS"        r
  Leq    _ l r -> cmp l "AT MOST"       r
  Geq    _ l r -> cmp l "AT LEAST"      r
  Lt     _ l r -> cmp l "LESS THAN"     r
  Gt     _ l r -> cmp l "GREATER THAN"  r
  _            -> let t = prettyLayout e in (t, [Just t, Nothing, Nothing])
  where
    cmp :: LayoutPrinterWithName a => Expr a -> Text -> Expr a -> (Text, [Cell])
    cmp l op r =
      let lt = prettyLayout l
      in (lt, [Just lt, Just op, Just (prettyLayout r)])

-- | 'vcat' whose line breaks cannot be flattened away.
--
-- Prettyprinter's 'vcat'/'vsep' separators are @FlatAlt Line _@: inside a
-- 'group' — which 'prettyConj' and 'printLetBinding' both introduce, and which
-- @layoutPretty (LayoutOptions Unbounded)@ always resolves in favour of the
-- flattened branch — they collapse to nothing (or to a space), jamming keywords
-- together: @PARTY AliceMUST deliverWITHIN 5HENCE FULFILLEDLEST BREACH@. Those
-- newlines are load-bearing for the layout parser, so every structural break in
-- this module uses 'hardline', which 'flatten' turns into a failure and so
-- forces 'group' to keep the vertical rendering.
vcatHard :: [Doc ann] -> Doc ann
vcatHard = concatWith (\ x y -> x <> hardline <> y)

-- | Builtins that survive type checking as an @App@ of their own name, but
-- whose surface syntax is a prefix KEYWORD rather than @f OF x@. 'carameliseNode'
-- restores the operators listed in 'L4.Desugar.builtinUnaryFunctions' (only
-- @NOT@); FETCH and ENV are desugared the same way but are not on that list, so
-- the printer has to recognise them here or emit @ENV OF "HOME"@, which the
-- lexer reads as the keyword ENV followed by a stray OF.
prefixKeywordBuiltin :: RawName -> Maybe (Doc ann)
prefixKeywordBuiltin r
  | t == nameText TCEnv.fetchName = Just "FETCH"
  | t == nameText TCEnv.envName   = Just "ENV"
  | otherwise                     = Nothing
  where
    t = rawNameToText r
    nameText = rawNameToText . rawName

quotedName :: Name -> Text
quotedName n =
    renderStrict
  $ layoutUnboundedLocal
  $ pretty . quote . rawNameToText . rawName $ n

class LayoutPrinter a where
  printWithLayout :: a -> Doc ann
  parensIfNeeded :: a -> Doc ann
  parensIfNeeded = printWithLayout
  -- | The keyword a name is written as when it is the built-in whose surface
  -- syntax is a prefix keyword (@FETCH@, @ENV@), and 'Nothing' for any other
  -- name. Only a resolved name can be told to be the built-in, by its unique: a
  -- name that spells the keyword and refers to something of the user's own is
  -- another name, and keeps its backticks.
  builtinPrefixKeyword :: a -> Maybe (Doc ann)
  builtinPrefixKeyword _ = Nothing

type LayoutPrinterWithName name = (LayoutPrinter name, HasName name)

instance LayoutPrinter Name where
  printWithLayout n = nameDoc <> inlineNlgOf n
    where
      nameDoc = case rawName n of
        -- A name that was written as one quoted word, with a @_@ at one end
        -- (@`_ added _`@), is a function of the user's with that name. It is no
        -- mixfix rule, so it is not printed by its head keyword: that would
        -- read back as the call of another function, or of none.
        NormalName t | [(_, w)] <- writtenWords n, w == t -> pretty (quoteIfNeeded t)
        raw -> printWithLayout raw

instance LayoutPrinter Resolved where
  printWithLayout r
    -- A built-in's name is not text a user wrote, so it is not quoted for being
    -- a keyword where it is shown and not read back: the built-in type variable
    -- is called `A`, which is a keyword, and no user wrote it, so a built-in
    -- polymorphic type shows as `FOR ALL A LIST OF A` and not as `FOR ALL `A`
    -- LIST OF `A``. Where a name is SOURCE, in an expression, 'printSourceName'
    -- prints it instead, backticks and all: `ENV` and `FETCH` are keywords with a
    -- prefix grammar, and bare they read as the start of `ENV <expression>`.
    -- A name that a user wrote and that spells a keyword refers to something of
    -- the user's own, and keeps its backticks in both.
    | isBuiltinName r = printRawName quoteUnlessIdentifier (rawName n) <> inlineNlgOf n
    | otherwise = printWithLayout n
    where
      n = getActual r
  builtinPrefixKeyword r
    | getUnique r == TCEnv.fetchUnique = Just "FETCH"
    | getUnique r == TCEnv.envUnique   = Just "ENV"
    | otherwise                        = Nothing

-- | A name in the position of an expression, where it is source that has to read
-- back as the name it is: printed as a user would have to write it, a keyword
-- quoted, whether or not it is a built-in's. (The 'Resolved' instance leaves a
-- built-in's keyword bare, which is right for a type and wrong here: an unapplied
-- @ENV@ or @FETCH@ is a name, and bare it starts a prefix keyword and swallows
-- the line after it. An applied one is printed by 'builtinPrefixKeyword'.)
printSourceName :: HasName a => a -> Doc ann
printSourceName = printWithLayout . getName

-- | Every 'Unique' that names a mixfix function, mapped to its CANONICAL
-- pattern (@the will _ is duly executed without _@).
--
-- Keyed by 'Unique' for the same reason
-- 'L4.Export.Document.mixfixHeadingsFromRegistry' is: name resolution discards
-- the pattern from the AST, and the registry is the only thing that still has
-- it.
mixfixCanonicalByUnique :: TC.MixfixRegistry -> Map Unique RawName
mixfixCanonicalByUnique reg = Map.fromList
  [ (getUnique nm, canonical)
  | (canonical, ftss) <- Map.toList reg.byCanonicalName
  , fts <- ftss
  , nm <- fts.name.names
  ]

-- | Stamp each mixfix application and definition with its canonical pattern,
-- so the printer can re-emit the interior keywords.
--
-- __Run this before 'prettyLayout' wherever a registry is available.__
-- Without it the printer can only emit a mixfix name's HEAD keyword, and two
-- operators sharing a head collapse onto each other: the printed module
-- parses, type-checks, and then resolves a call to the wrong operator or
-- fails to terminate (smucclaw\/l4-ide#967). With it, definition and call
-- site both round-trip their full surface form.
--
-- A pass rather than an environment threaded through 'LayoutPrinter': the
-- class has ~100 instances and none of the others wants a registry.
--
-- It also marks the names the compiler made up ('markGeneratedNames'), the
-- other thing a module printed back to source needs, so that every path that
-- prints one gets both.
restoreMixfixPatterns :: TC.MixfixRegistry -> Module Resolved -> Module Resolved
restoreMixfixPatterns reg m0 =
    ( markGeneratedNames
    . Optics.over (Optics.gplate @(AppForm Resolved)) stampAppForm
    . Optics.over (Optics.gplate @(Expr Resolved)) deepExpr
    ) m0
 where
  -- ONLY mixfixes DEFINED IN THIS MODULE get the surface form, and that
  -- restriction is what keeps the printed text self-contained.
  --
  -- The surface spelling of an imported mixfix — @x \`is after\` y@ for
  -- @daydate.l4@'s @_ is after _@ — parses only where the parser can see the
  -- definition, because the mixfix hint registry is built from definitions.
  -- The @OF@ fallback needs no hint. Printing the surface form for an
  -- imported operator therefore makes the output parseable in context and
  -- NOT parseable on its own, which is a property the round-trip check
  -- rightly refuses: measured on @ok\/closing-the-loop/fristberechnung.l4@,
  -- whose printed form checked fine in place and failed to re-parse standing
  -- alone.
  --
  -- That was measured when the parser read the words of mixfix rules from a
  -- hint registry. Since main's phrase reader was merged (#1141), a phrase
  -- parses wherever it is and the type checker reads it by the rules in scope
  -- ('L4.TypeCheck.Phrase'), so whether this restriction is still needed has
  -- not been measured again.
  --
  -- #967's collisions are all within one module, so nothing is lost. A
  -- cross-module head-keyword collision would still mis-resolve; that needs
  -- the imports to be in scope for whatever re-reads the output, and is a
  -- separate question from this one.
  localUniques =
    Set.fromList
      [ getUnique n | MkAppForm _ n _ _ <- Optics.toListOf (Optics.gplate @(AppForm Resolved)) m0 ]
  -- 'gplate' reaches a module's OUTERMOST expressions only; 'Expr' is
  -- recursive, so a call nested in a CONSIDER arm or a WHERE needs
  -- 'transformOf' to reach it. Missing that is not a quiet half-fix: the
  -- DEFINITION gets its surface form and the nested call site keeps the `OF`
  -- spelling, the two disagree, and the printed module stops resolving —
  -- measured on `canon/sg/succession/sg-wills.l4` before this line existed.
  -- Idiom borrowed from 'L4.Transform.inlineLocalBindings'.
  deepExpr = Optics.transformOf (Optics.gplate @(Expr Resolved)) stampExprAndForms
  stampExprAndForms =
    stampExpr . Optics.over (Optics.gplate @(AppForm Resolved)) stampAppForm
  canon = mixfixCanonicalByUnique reg
  look r
    | Set.member (getUnique r) localUniques = Map.lookup (getUnique r) canon
    | otherwise = Nothing
  stampExpr e = case e of
    App ann n es@(_ : _) | Just c <- look n -> App (Optics.set annMixfixCanonical (Just c) ann) n es
    _ -> e
  stampAppForm a = case a of
    MkAppForm ann n ns@(_ : _) maka | Just c <- look n ->
      MkAppForm (Optics.set annMixfixCanonical (Just c) ann) n ns maka
    _ -> a

-- | Mark every name the compiler made up ('isGeneratedName'), so that the
-- printer spells it as no source can be read.
--
-- A module printed back to source should never write one. Only what a
-- multi-clause group compiles to holds one, and a group prints as the clauses
-- the drafter wrote ('writtenClauses'). A group that fell back to printing
-- its tree would write them as text, where each is an ordinary name. The
-- printed module would read back with no error, and where a drafter's
-- definition or a pattern variable shared a generated name's text, it would
-- capture it and the module would answer differently with exit 0 (@l4 batch@
-- and the REPL run it). No corpus module falls back so today, but a pass that
-- reshaped the tree could make one. Marked, the name prints as @⟪input 1⟫@,
-- which does not lex, so the printed module fails to read back instead: at
-- the corpus round-trip check in @jl4/tests/Main.hs@; in @l4 batch@, as status
-- "error" with the parser's diagnostic; in the REPL, which loads the file and
-- then answers every expression with "Failed to type check expression".
--
-- It fails closed: a fallback whose answers would have been right fails too.
-- That is the point of a tripwire. A fallback should not happen, so any one
-- that does is reported, not judged.
--
-- The mark is a leading NUL ('generatedNameMark'), which does not lex either,
-- so a printer path that wrote the name's text without the 'RawName' instance
-- would still fail to read back, with a lexer message about the NUL. Neither
-- NUL nor @⟪@ fails inside an inline NLG annotation (@[the %⟪y⟫% thing]@),
-- but nothing prints a generated name there. The mark stays a 'PreDef', so
-- 'writtenSignature' and the plain-definition fallback still find the inputs
-- the desugarer named.
--
-- Only the paths that print a module back to source mark one. Anywhere else
-- (a trace, a hover, a message) a generated name reads as its text.
markGeneratedNames :: Module Resolved -> Module Resolved
markGeneratedNames = Optics.over (Optics.gplate @Name) mark
 where
  mark (MkName ann (PreDef t))
    | not (generatedNameMark `Text.isPrefixOf` t) = MkName ann (PreDef (generatedNameMark <> t))
  mark n = n

-- | See 'markGeneratedNames'.
generatedNameMark :: Text
generatedNameMark = "\0"

-- | A canonical pattern split into its keyword runs and its slots.
--
-- @the will _ is duly executed without _@ becomes
-- @[Left "the will", Right (), Left "is duly executed without", Right ()]@.
--
-- Only a name that 'restoreMixfixPatterns' stamped reaches this, so unlike
-- 'mixfixSlots' it does not ask for a slot at one end: a rule whose pattern
-- starts and ends with a word, @shade _ tinted@, is one the phrase reader
-- calls by its canonical name, and the stamp is what says that name is not an
-- author's.
mixfixPatternTokens :: Text -> Maybe [Either Text ()]
mixfixPatternTokens t = case Text.words t of
  ws | "_" `elem` ws -> Just (chunk ws)
  _                  -> Nothing
 where
  chunk ws = case span (/= "_") ws of
    ([], "_" : rest) -> Right () : chunk rest
    ([], [])         -> []
    (kw, rest)       -> Left (Text.unwords kw) : chunk rest

-- | Re-emit a mixfix call or definition in its SURFACE form, interleaving the
-- pattern's keywords with the already-printed arguments.
--
-- 'Nothing' when the pattern's slot count does not match the arguments
-- given — a partial application, say — in which case the caller falls back to
-- the @OF@ spelling, which is wrong only in the way it was already wrong.
mixfixSurface :: RawName -> [Doc ann] -> Maybe (Doc ann)
mixfixSurface canonical args = do
  toks <- mixfixPatternTokens (rawNameToText canonical)
  let slots = length [ () | Right () <- toks ]
  if slots /= length args then Nothing else Just (hsep (go toks args))
 where
  go [] _ = []
  go (Left kw : ts) as = pretty (quoteIfNeeded kw) : go ts as
  go (Right () : ts) (a : as) = a : go ts as
  go (Right () : ts) [] = go ts []

-- | The prefix spelling of a canonical mixfix name, if this is one.
--
-- The type checker resolves a mixfix call site (@3 \`plus\` 5@) to the
-- operator's CANONICAL name — the slot/keyword pattern @_ plus _@ — while the
-- DEFINITION keeps only the head keyword (@DECIDE plus a b IS …@, which is what
-- 'L4.Mixfix' restructures the AppForm to). Printing the canonical name at the
-- call site therefore emits an identifier that is defined nowhere: "I could not
-- find a definition for the identifier @`_ plus _`@".
--
-- The head keyword is the first maximal run of non-slot tokens: @_ plus _@ →
-- @plus@, @_ is eligible for _@ → @is eligible for@,
-- @myif _ mythen _ myelse _@ → @myif@, @_ percent@ → @percent@. Measured
-- against the parser on the four shapes in @mixfix-basic.l4@: @plus OF 3, 5@,
-- @percent OF 50@, @`is eligible for` OF "a", "b"@ and @myif OF TRUE, 42, 0@
-- all type-check against the mixfix definitions.
--
-- A name that is ONLY slots (the @_@ wildcard) is left alone.
--
-- The leading\/trailing-slot guard is what keeps this from rewriting a name the
-- AUTHOR wrote. A backtick-quoted identifier may contain anything printable
-- (@L4.Lexer.quotedIdentifier@), so @`a _ b`@ is a perfectly ordinary function
-- name with the same word shape as a canonical pattern; without the guard it
-- printed as @a@, which silently renames it and collides with any real @a@ in
-- scope. Measured: @`a _ b` OF n@ alongside @a OF n@ round-tripped correctly
-- before the mixfix repair and failed after it with "multiple definitions for
-- the identifier a".
--
-- The guard costs nothing for the names that 'L4.Mixfix.buildCanonicalNameFromKeywords'
-- makes — the only reconstruction the type checker performs at a use —: it emits
-- @_ kw _ kw _@ for a param-first pattern and @kw _ kw _@ for a keyword-first
-- one, and both end in @_@. A rule that starts and ends with a word, @`shade` n
-- `tinted`@, is another matter: it type-checks, and its call site carries the
-- name @shade _ tinted@, which has no slot at an end, so the guard leaves that
-- name as it is. It is not printed here: a call is printed from the words it was
-- written with ('mixfixCall'), a definition from its own ('mixfixHead'), and a
-- module printed whole has its mixfix names stamped ('restoreMixfixPatterns').
-- A rule of this shape reads back at the top of a module and in a @WHERE@
-- (@ok\/mixfix-word-first-and-last.l4@ and @ok\/mixfix-word-first-and-last-in-where.l4@).
--
-- WHAT THIS IS STILL FOR, now that 'restoreMixfixPatterns' exists. Two
-- operators that share a head keyword, an arity and an argument type vector
-- used to print to the same text, and the module then failed to re-check with
-- "There are multiple definitions for the identifier". That is fixed
-- (smucclaw\/l4-ide#967): a pass stamps each call site and definition with its
-- canonical pattern from the 'L4.Mixfix.MixfixRegistry' and the printer emits
-- the full surface form on both sides. This function is the FALLBACK, taken
-- for any name the pass did not stamp — an operator imported from another
-- module, chiefly, where the surface form would not re-parse standing alone
-- because the importing module has no hint for it.
--
-- Two findings from building the fix, kept because each cost a measured
-- attempt. Re-emitting the surface form at the CALL SITE alone does not work:
-- a DEFINITION prints from its restructured AppForm, @DECIDE andop a b c IS …@,
-- so the printed module registers a plain n-ary function with no later
-- keywords to match, and @ok\/fixity-nary-guard.l4@'s @1 andop 2 hadop 3@ went
-- from evaluating to 1006 to failing resolution outright. Call sites and
-- definitions have to agree. And the pattern is genuinely absent from the AST
-- rather than merely suppressed here: deleting this reduction entirely leaves
-- the printed corpus byte-identical.
--
-- The residue is two IMPORTED operators sharing a head keyword, which this
-- fallback still collapses — smucclaw\/l4-ide#968. It fails LOUDLY, with the
-- message above.
mixfixHeadKeyword :: Text -> Maybe Text
mixfixHeadKeyword t = case mixfixSlots t of
  Just ws | kws@(_ : _) <- takeWhile (/= "_") (dropWhile (== "_") ws)
          -> Just (Text.unwords kws)
  _ -> Nothing

-- | The word list of a canonical mixfix name, if @t@ is shaped like one.
mixfixSlots :: Text -> Maybe [Text]
mixfixSlots t = case Text.words t of
  ws | "_" `elem` ws
     , listToMaybe ws == Just "_" || listToMaybe (reverse ws) == Just "_"
     -> Just ws
  _ -> Nothing

instance LayoutPrinter RawName where
  printWithLayout = printRawName quoteIfNeeded

-- | A raw name, with each of its parts quoted as @quoting@ says. The name of a
-- built-in and the seed of an inference variable are quoted by
-- 'quoteUnlessIdentifier', which does not quote a keyword: neither is text a
-- user wrote, so neither has backticks of its own to keep. Everything else is
-- quoted by 'quoteIfNeeded'.
printRawName :: (Text.Text -> Text.Text) -> RawName -> Doc ann
printRawName quoting = \ case
  NormalName t -> pretty $ quoting (fromMaybe t (mixfixHeadKeyword t))
  -- Emit the section-qualified *syntax* (@`Section A`.sharedValue@), which is
  -- what 'L4.Parser.qualifiedName' reads back. The former rendering
  -- (@sharedValue (qualified at section Section A)@) was a debugging gloss
  -- that no parser accepts, so any module using a cross-section reference
  -- printed to unparseable source.
  QualifiedName qs t ->
    pretty (Text.intercalate "." (fmap quoting (NE.toList qs) <> [quoting t]))
  -- Marked on the way to being printed back as source: see
  -- 'markGeneratedNames'. @⟪@ starts no token, so this does not lex.
  PreDef t
    | Just t' <- Text.stripPrefix generatedNameMark t -> pretty ("⟪" <> t' <> "⟫")
    | otherwise -> pretty $ quoting t

instance LayoutPrinterWithName a => LayoutPrinter (Type' a) where
  printWithLayout = \ case
    Type _ -> "TYPE"
    -- A type application's arguments are COMMA-separated, so a nested
    -- application flattens ambiguously: `PAIR OF PAIR OF NUMBER, NUMBER, PAIR
    -- OF NUMBER, NUMBER` re-parses as a four-argument PAIR. The source keeps
    -- them apart with layout; on one line only brackets will do. (Measured:
    -- `PAIR OF (PAIR OF NUMBER, NUMBER), (PAIR OF NUMBER, NUMBER)` checks.)
    -- 'bareName', not 'printWithLayout': a TYPE never carries an annotation
    -- into print. See 'inlineNlgOf' for why that is a narrowing and not an
    -- inconsistency — a type is printed in evaluation results and diagnostics
    -- as well as in source, and @#CHECK@ answering
    -- @BOOLEAN [5% with %amount%]@ is the shape that made the point.
    TyApp _ n ps -> typeHead n <> case ps of
      [] -> mempty
      params@(_:_) -> space <> "OF" <+> hsep (punctuate comma (fmap parensIfNeeded params))
    -- `FUNCTION FROM … AND … TO …` needs no brackets: its separators are
    -- keywords, not commas, so a nested application cannot run past them.
    Fun _ args ty ->
      "FUNCTION FROM" <+> hsep (punctuate (space <> "AND") (fmap printWithLayout args))
        <+> "TO" <+> printWithLayout ty
    Forall _ vals ty -> "FOR ALL" <+> hsep (punctuate (space <> "AND") (fmap printWithLayout vals))
        <+> printWithLayout ty
    -- A generated name is not source, so it is not quoted for being a keyword:
    -- an inference variable seeded with `A` prints as `A74`, and not as
    -- `` `A`74 ``. A seed that needs its backticks for another reason keeps
    -- them: `` `the thing`2 ``, `` `1st`8 ``.
    InfVar _ raw uniq -> printRawName quoteUnlessIdentifier raw <> pretty uniq

  parensIfNeeded :: LayoutPrinterWithName a => Type' a -> Doc ann
  parensIfNeeded t = case t of
    Type _        -> printWithLayout t
    TyApp _ _ []  -> printWithLayout t
    InfVar{}      -> printWithLayout t
    _             -> surround (printWithLayout t) "(" ")"

-- | The head of a type application, without an annotation ('bareName'): a TYPE
-- never carries one into print.
--
-- `LIST` is a keyword, and the parser reads it as a name here and nowhere else
-- ('L4.Parser.tyApp' reads a type's head with @tokenAsName (TKeywords TKList) <|>
-- name@), so it is printed bare here, as every corpus type spells it, and quoted
-- like any other keyword everywhere else: a function, a section or a field
-- written @`LIST`@ keeps its backticks. A built-in's name is not quoted for being
-- a keyword, as in the 'Resolved' instance.
typeHead :: LayoutPrinterWithName a => a -> Doc ann
typeHead n
  | rawNameToText (rawName (getName n)) == "LIST" = "LIST"
  | isBuiltinName n = printRawName quoteUnlessIdentifier (rawName (getName n))
  | otherwise = bareName n

-- | The text of a type without the brackets round its type arguments.
--
-- 'prettyLayout' and 'prettyTypeForDisplay' bracket a type argument that has
-- arguments of its own, @LIST OF (LIST OF NUMBER)@, because the arguments of a
-- type are comma-separated and @LIST OF LIST OF NUMBER@ does not say which list
-- takes the number. Before they did, that was the text, and a text that is a
-- key, or is compared with one recorded by an earlier version, keeps the form
-- it has had: this gives it back. A bracket inside a backtick-quoted name
-- belongs to the name, and stays. The result is for comparing and for keys,
-- not for reading: two types that differ only in how their arguments group
-- give the same text, as they did before.
typeTextWithoutBrackets :: Text -> Text
typeTextWithoutBrackets = Text.pack . go False . Text.unpack
  where
    go _ [] = []
    go quoted (c : cs)
      | c == '`' = c : go (not quoted) cs
      | not quoted, c == '(' || c == ')' = go quoted cs
      | otherwise = c : go quoted cs

-- | Render a type for user-facing display. Residual inference variables carry a
-- global, edit-order-dependent id (e.g. @res184@, @A3@) — the 'InfVar' instance
-- above prints @prefix <> uniq@. Left raw, that makes hover and the deployed
-- schema's @returnType@ non-deterministic across compiles, which trips the
-- deploy breaking-change check. Here we normalise every inference variable to a
-- stable type-variable name (@a@, @b@, @c@, …) by order of first appearance.
-- A name that already prints as a type in the same type is skipped, so that a
-- function from any type to a declared type @a@ prints as
-- @FUNCTION FROM b TO a@, not as the identity function's @FUNCTION FROM a TO a@.
-- The plain 'prettyLayout' instance keeps the raw id, which is what we want for
-- internal debugging.
prettyTypeForDisplay :: Type' Resolved -> Text
prettyTypeForDisplay ty = docText (goDisplayTy naming ty)
  where
    taken = Set.fromList (collectTypeNameTexts ty)
    naming = Map.fromList (zip (collectInfVarUniques ty) (filter (`Set.notMember` taken) displayTypeVarNames))

-- | The text of every type name and @FOR ALL@ variable in a type, as the type
-- display prints it: 'typeHead' for the head of an application, the instance of
-- 'Resolved' for a variable.
collectTypeNameTexts :: Type' Resolved -> [Text]
collectTypeNameTexts = \ case
  Type _          -> []
  TyApp _ n ps    -> docText (typeHead n) : concatMap collectTypeNameTexts ps
  Fun _ args ty'  -> concatMap (collectTypeNameTexts . ontType) args <> collectTypeNameTexts ty'
  Forall _ vs ty' -> map (docText . printWithLayout) vs <> collectTypeNameTexts ty'
  InfVar {}       -> []
  where
    ontType (MkOptionallyNamedType _ _ t) = t

-- | Distinct inference-variable uniques, in order of first appearance.
collectInfVarUniques :: Type' Resolved -> [Int]
collectInfVarUniques = nubOrd . go
  where
    go = \ case
      Type _          -> []
      TyApp _ _ ps     -> concatMap go ps
      Fun _ args ty'   -> concatMap (go . ontType) args <> go ty'
      Forall _ _ ty'   -> go ty'
      InfVar _ _ uniq  -> [uniq]
    ontType (MkOptionallyNamedType _ _ t) = t

-- | a, b, …, z, a1, b1, … — an unbounded, stable supply of display names.
displayTypeVarNames :: [Text]
displayTypeVarNames =
  [ Text.singleton c | c <- ['a' .. 'z'] ]
  <> [ Text.singleton c <> Text.pack (show n) | n <- [(1 :: Int) ..], c <- ['a' .. 'z'] ]

-- | Mirror of the 'Type'' layout instance, but emit the normalised name for
-- each inference variable (falling back to a hole when, defensively, a uniq is
-- somehow missing from the map).
goDisplayTy :: Map Int Text -> Type' Resolved -> Doc ann
goDisplayTy m = \ case
  Type _ -> "TYPE"
  -- 'bareName' here for the same reason as in the 'Type'' instance, and this
  -- is the copy that actually reaches the user: a @#CHECK@ reports its
  -- inferred type through THIS function, and it answered
  -- @BOOLEAN [5% with %amount%]@ until it did. Being "a mirror of the 'Type''
  -- layout instance" is what let it be missed — the instance was fixed first
  -- and the golden did not move.
  TyApp _ n ps -> typeHead n <> case ps of
    [] -> mempty
    params@(_ : _) -> space <> "OF" <+> hsep (punctuate comma (fmap (goDisplayArg m) params))
  Fun _ args ty' ->
    "FUNCTION FROM" <+> hsep (punctuate (space <> "AND") (fmap (goDisplayTy m . ontType) args))
      <+> "TO" <+> goDisplayTy m ty'
  Forall _ vals ty' ->
    "FOR ALL" <+> hsep (punctuate (space <> "AND") (fmap printWithLayout vals)) <+> goDisplayTy m ty'
  InfVar _ _ uniq -> pretty (Map.findWithDefault "_" uniq m)
  where
    ontType (MkOptionallyNamedType _ _ t) = t

-- | A type argument of 'goDisplayTy', bracketed as 'parensIfNeeded' brackets
-- one of 'printWithLayout': an argument that has arguments of its own
-- (@LIST OF (LIST OF NUMBER)@), or is a function or a quantified type, is one
-- argument only in brackets, since the arguments of a type are comma-separated
-- and a nested application flattens ambiguously.
goDisplayArg :: Map Int Text -> Type' Resolved -> Doc ann
goDisplayArg m t = case t of
  Type _       -> goDisplayTy m t
  TyApp _ _ [] -> goDisplayTy m t
  InfVar {}    -> goDisplayTy m t
  _            -> surround (goDisplayTy m t) "(" ")"

-- We currently have no syntax for actual names occurring here
instance LayoutPrinterWithName a => LayoutPrinter (OptionallyNamedType a) where
  printWithLayout = \ case
    MkOptionallyNamedType _ _ ty ->
      printWithLayout ty
  parensIfNeeded = \ case
    MkOptionallyNamedType _ _ ty -> parensIfNeeded ty

-- | Does this type mention an inference variable?
--
-- An 'InfVar' is a hole the CHECKER opened while inferring, and the 'Type''
-- instance renders it as its seed name plus a global counter — @x809@,
-- @purpose254@. That gensym is not an identifier in any scope, so emitting one
-- turns a binder the author deliberately left unannotated into a reference to
-- something undefined. See 'OptionallyTypedName' below.
hasInferenceVariable :: Type' a -> Bool
hasInferenceVariable = \ case
  InfVar{}        -> True
  Type _          -> False
  TyApp _ _ ps    -> any hasInferenceVariable ps
  Fun _ args ty   -> any (hasInferenceVariable . ontType) args || hasInferenceVariable ty
  Forall _ _ ty   -> hasInferenceVariable ty
  where
    ontType (MkOptionallyNamedType _ _ t) = t

instance LayoutPrinterWithName a => LayoutPrinter (OptionallyTypedName a) where
  printWithLayout = \ case
    MkOptionallyTypedName _ a ty typically ->
      -- Drop an annotation the checker invented. `GIVEN x YIELD x` type-checks
      -- to `MkOptionallyTypedName x (Just (InfVar "x" 12))`, which printed as
      -- `GIVEN x IS x12 YIELD x` — source that parses and then fails with "I
      -- could not find a definition for the identifier x12". The binder's type
      -- is optional in the grammar precisely because it can be re-inferred, so
      -- the repair is to emit what the author wrote and let the checker do its
      -- job again. This is the gensym leak PR legalese#206 reported as
      -- `GIVEN purpose IS purpose254` reaching the DMN exporter's raw-L4
      -- fallback.
      printWithLayout a <> case ty of
        Just ty' | not (hasInferenceVariable ty') -> space <> "IS" <+> printWithLayout ty'
        _ -> mempty
      <> case typically of
        Nothing -> mempty
        Just e -> space <> "TYPICALLY" <+> printWithLayout e

instance LayoutPrinterWithName a => LayoutPrinter (TypedName a) where
  printWithLayout = \ case
    MkTypedName _ a ty mTypically Nothing ->
      printWithLayout a <+> "IS" <+> printWithLayout ty
        <> printTypically mTypically
    MkTypedName _ a ty mTypically (Just meansExpr) ->
      align $ vcatHard
        [ printWithLayout a <+> "IS" <+> printWithLayout ty <> printTypically mTypically
        , indent 4 ("MEANS" <+> printWithLayout meansExpr)
        ]
    where
      printTypically = \ case
        Nothing -> mempty
        Just e -> space <> "TYPICALLY" <+> printWithLayout e

instance LayoutPrinterWithName a => LayoutPrinter (TypeSig a) where
  printWithLayout = \ case
    MkTypeSig _ given mGiveth ->
      case given of
        MkGivenSig _ [] -> case mGiveth of
          Just giveth -> printWithLayout giveth
          Nothing -> mempty
        MkGivenSig _ (_:_) ->
          printWithLayout given <> case mGiveth of
            Just giveth -> line <> printWithLayout giveth
            Nothing -> mempty

instance LayoutPrinterWithName a => LayoutPrinter (GivenSig a) where
  printWithLayout = \ case
    MkGivenSig _ ns -> case ns of
      [] -> mempty
      names@(_:_) -> "GIVEN" <+> align (vcatHard (fmap printWithLayout names))

instance LayoutPrinterWithName a => LayoutPrinter (GivethSig a) where
  printWithLayout = \ case
    MkGivethSig _ ty -> "GIVETH" <+> printWithLayout ty

instance LayoutPrinterWithName a => LayoutPrinter (Declare a) where
  printWithLayout = \ case
    MkDeclare _ tySig appForm tyDecl  ->
      -- `vcatHard` (not `fillCat`, and not `vcat`): under the Unbounded layout
      -- `fillCat`'s separators render empty, and a plain `vcat` flattens to the
      -- same thing inside a `group`, jamming a non-empty GIVEN signature
      -- straight onto `DECLARE` (`... IS TYPEDECLARE ...`), which does not
      -- re-parse. Mirrors the Decide instance below.
      vcatHard $
        [ printWithLayout tySig
        , "DECLARE" <+> printWithLayout appForm
        ] <> case tyDecl of
          -- An opaque type has no body: a third line would be an empty line
          -- under a hard `vcat`, which re-parses but reads as a mistake.
          OpaqueDecl _ -> []
          _            -> [indent 2 (printWithLayout tyDecl)]

instance LayoutPrinterWithName a => LayoutPrinter (AppForm a) where
  printWithLayout = \ case
    -- The DEFINITION has to spell the pattern out too, or the printed module
    -- has no later keywords for its call sites to match — which is exactly
    -- how an earlier attempt at this failed (CLAUDE.md §3.2.2).
    -- A mixfix rule's head, as it is written ('mixfixHead').
    MkAppForm _ n ns maka
      | Just items <- mixfixHead n ns ->
          hsep items <> case maka of
            Nothing  -> mempty
            Just aka -> space <> printWithLayout aka
    MkAppForm ann _n ns@(_:_) maka
      | Just c <- Optics.view annMixfixCanonical ann
      , Just d <- mixfixSurface c (fmap printWithLayout ns) ->
          d <> case maka of
            Nothing  -> mempty
            Just aka -> space <> printWithLayout aka
    MkAppForm _ n ns maka ->
      (printWithLayout n <> case ns of
        [] -> mempty
        _ -> space <> hsep (fmap printWithLayout ns)
      ) <>
      case maka of
        Nothing  -> mempty
        Just aka -> space <> printWithLayout aka

instance LayoutPrinterWithName a => LayoutPrinter (Aka a) where
  printWithLayout = \ case
    -- `hsep`, not `vsep`: the alias list is comma-separated, so a line break
    -- between aliases would leave a dangling comma for the layout parser.
    MkAka _ ns -> "AKA" <+> hsep (punctuate comma $ fmap printWithLayout ns)

instance LayoutPrinterWithName a => LayoutPrinter (TypeDecl a) where
  printWithLayout = \ case
    RecordDecl _ _ fields  ->
      vcatHard
        [ "HAS"
        , indent 2 (vcatHard (fmap printWithLayout fields))
        ]
    EnumDecl _ enums ->
      vcatHard
        [ "IS ONE OF"
        , indent 2 (vcatHard (fmap printWithLayout enums))
        ]
    SynonymDecl _ t ->
      vcatHard
        [ "IS"
        , indent 2 (printWithLayout t)
        ]
    OpaqueDecl _ -> mempty

instance LayoutPrinterWithName a => LayoutPrinter (ConDecl a) where
  printWithLayout = \ case
    MkConDecl _ n fields  ->
      printWithLayout n <> case fields of
        [] -> mempty
        -- One field per line, column-aligned and WITHOUT commas. A trailing
        -- comma is not a separator the layout parser can see past here: it is
        -- swallowed by the preceding field's own type-argument list
        -- (`Node HAS left IS Tree OF a,` continues `OF a, …`), which is how
        -- `datatypes.l4` printed source the parser rejected.
        _:_ -> space <> "HAS" <+> align (vcatHard (fmap printWithLayout fields))

instance LayoutPrinterWithName a => LayoutPrinter (Assume a) where
  printWithLayout = \ case
    MkAssume _ tySig appForm ty typically ->
      -- `vcatHard` (not `fillCat`): see the Declare note above — `fillCat` jams
      -- a non-empty GIVEN signature onto `ASSUME` under the Unbounded layout.
      vcatHard
        [ printWithLayout tySig
        , "ASSUME" <+> printWithLayout appForm <> case ty of
            Nothing -> mempty
            Just ty' -> space <> "IS" <+> printWithLayout ty'
          <> case typically of
            Nothing -> mempty
            Just e -> space <> "TYPICALLY" <+> printWithLayout e
        ]

instance LayoutPrinterWithName a => LayoutPrinter (Decide a) where
  printWithLayout = \ case
    MkDecide ann tySig appForm expr ->
      vcatHard $
        -- Re-emit the desc annotation: its leading keywords carry the
        -- @export/@nonexhaustive flags, so a printed module must round-trip it.
        -- 'l4 batch' re-typechecks the printed source; dropping the desc
        -- here used to strip @nonexhaustive from the generated wrapper module,
        -- resurrecting the suppressed missing-branch warning and failing
        -- every batch row of a deliberately-partial exported function.
        [ "@desc" <+> pretty (Text.strip (getDesc d))
        | Just d <- [Optics.view annDesc ann]
        ]
        -- The same for @nonassertable: a printed module must keep the mark,
        -- or a re-print (l4 batch, the REPL) would let a request assert a
        -- node its author closed.
        <> [ "@nonassertable"
           | Just _ <- [Optics.view annNonassertable ann]
           ]
        -- And for @ends-because: the reason is the author's, and a re-print
        -- that dropped it would leave a definition vouched for by nobody.
        <> [ endsBecauseLine eb
           | Just eb <- [Optics.view annEndsBecause ann]
           ]
        <> case writtenClauses ann appForm expr of
          -- A multi-clause group prints as the clauses the drafter wrote. Its
          -- tree is what they compile to, and that names things the desugarer
          -- made up ('L4.Parser.generatedName'), which source cannot spell:
          -- printed as text, a drafter's definition of the same text would
          -- capture them, and the printed module would answer differently
          -- (@l4 batch@ and the REPL run the printed module).
          Just clauses ->
            printWithLayout (writtenSignature tySig) : clauses
          -- A group that will not read back as a group, whose inputs the
          -- desugarer named: a plain definition, with each input renamed to
          -- a name its body does not use (see 'unusedInputNames').
          Nothing
            | Just _ <- Optics.view annPmMatrix ann
            , MkAppForm _ hd args maka <- appForm
            , any (isGeneratedName . rawName . getName) args ->
                [ printWithLayout (writtenSignature tySig)
                , "DECIDE" <+> printWithLayout hd
                    <> foldMap ((space <>) . pretty . quoteIfNeeded) (unusedInputNames (length args) expr)
                    <> foldMap ((space <>) . printWithLayout) maka
                    <+> "IS"
                , indent 2 (printWithLayout expr)
                ]
          Nothing ->
            [ printWithLayout tySig
            , "DECIDE" <+> printWithLayout appForm <+> "IS"
            , indent 2 (printWithLayout expr)
            ]

-- | The line @\@ends-because <reason>@ a definition is printed under.
endsBecauseLine :: EndsBecause -> Doc ann
endsBecauseLine eb
  | Text.null reason = "@ends-because"
  | otherwise = "@ends-because" <+> pretty reason
  where
    reason = getEndsBecauseReason eb

-- | The clauses of a multi-clause group, printed from the AST: each clause's
-- patterns from the clause matrix the parser kept ('PmMatrix'), in which
-- every ditto is already resolved, and its body from the tree the clauses
-- compile to ('clauseBodies'). Nothing is copied from the source text, so
-- nothing depends on the layout around it there.
--
-- A clause after one whose every pattern matches anything is never tried, and
-- the checker drops it from the tree it returns, so it is not printed. That
-- cannot change an answer.
--
-- 'Nothing' for anything that is not a group, for a group whose tree does not
-- have the shape the desugarer builds, and for a single clause that would not
-- be read back as a group (no pattern in it tells it from a plain
-- definition): those print as the tree, as everything else does.
writtenClauses :: LayoutPrinterWithName a => Anno -> AppForm a -> Expr a -> Maybe [Doc ann]
writtenClauses ann (MkAppForm _ hd _ _) expr = do
  matrix <- Optics.view annPmMatrix ann
  let patterns = map (.patterns) matrix.clauses
  guard (all ((== length matrix.scrutinees) . length) patterns)
  bodies <- clauseBodies matrix.scrutinees patterns expr
  let clauses = zip patterns bodies
  guard (length clauses >= 2 || any (any isDistinguishablePat . fst) clauses)
  pure
    [ vcatHard $
        -- What was written for each clause alone ('PmMatrixClause'): its
        -- @AKA@, and for a later clause the @\@desc@s and @\@export@s above
        -- it and its head as written (with any @\@nlg@ on it). A run of bare
        -- names that the checker separates into overloads gives each its
        -- own, so a printed module must keep them with their clauses.
        [ "@desc" <+> pretty (Text.strip (getDesc d)) | i > 0, d <- cl.clauseDescs ]
        <>
        [ "DECIDE" <+> (if i == 0 then printWithLayout hd else printWithLayout cl.clauseHead)
            <> foldMap ((space <>) . parensIfNeeded) pats
            <> foldMap ((space <>) . printWithLayout) cl.clauseAka
            <+> "IS"
        , indent 2 (printWithLayout body)
        ]
    | (i, cl, (pats, body)) <- zip3 [0 :: Int ..] matrix.clauses clauses
    ]

-- | Names for the inputs of a group whose only clause left matches anything
-- and whose inputs the desugarer named ('writtenClauses' gives up on it: one
-- clause with no distinguishing pattern reads back as a plain definition).
-- That clause's body never reads its inputs, so they need only be distinct,
-- and spelled unlike every name the body does use, so that none of those can
-- be read as an input in the printed module. Printing the desugarer's own
-- names here would do exactly that: @`input 1`@ in source is the drafter's.
unusedInputNames :: HasName a => Int -> Expr a -> [Text]
unusedInputNames n body = take n (filter (`notElem` used) candidates)
  where
    used = map (nameToText . getName) (toList body)
    candidates = [ "_" <> Text.textShow i <> Text.replicate k "'" | k <- [0 :: Int ..], i <- [1 .. n] ]

-- | The body of each clause of a group that its tree still holds, in order,
-- found by the marks 'L4.Parser.matchClauses' leaves: a clause is tested by
-- one generated CONSIDER per input its pattern does not match outright
-- ('patAlwaysMatchesAs'), its body is under their first branches, and the
-- clauses after it are under the binding of the later clauses. 'Nothing'
-- when the tree is not shaped so.
--
-- Only two clauses may have no binding of the clauses after them: the last,
-- and one that matches anything, after which the checker dropped the binding
-- of clauses never tried. Any other clause without one is in a tree a pass
-- has reshaped since, by inlining that binding, say; its body is no longer
-- marked off from the clauses after it, and reading it as the last clause
-- would print the group as its first clauses alone.
clauseBodies :: [Name] -> [[Pattern Name]] -> Expr a -> Maybe [Expr a]
clauseBodies scrutinees = go
  where
    go [] _ = Just []
    go (pats : rest) e = case e of
      LetIn _ [LocalDecide _ (MkDecide dann _ _ later)] tree
        | isLaterClauses dann -> (:) <$> bodyOf pats tree <*> go rest later
      _ | null rest || matchesAnything pats -> (: []) <$> bodyOf pats e
        | otherwise -> Nothing
    matchesAnything pats = and (zipWith patAlwaysMatchesAs scrutinees pats)
    bodyOf pats = under (length (filter not (zipWith patAlwaysMatchesAs scrutinees pats)))
    under :: Int -> Expr a -> Maybe (Expr a)
    under 0 e = Just e
    under n (Consider cann _ (MkBranch _ (When _ _) b : _))
      | Just (PmConsider{}) <- Optics.view annPmSynthetic cann = under (n - 1) b
    under _ _ = Nothing
    isLaterClauses dann = case Optics.view annPmSynthetic dann of
      Just (PmFallthrough _) -> True
      Just (PmUnreachable _) -> True
      _                      -> False

-- | The signature of a multi-clause group as the drafter wrote it: without
-- the inputs the desugarer named when the drafter's GIVEN named none
-- ('L4.Parser.generatedName'), which only the checker added to it.
writtenSignature :: HasName a => TypeSig a -> TypeSig a
writtenSignature (MkTypeSig ann (MkGivenSig gann otns) giveth) =
  MkTypeSig ann (MkGivenSig gann [ o | o@(MkOptionallyTypedName _ n _ _) <- otns, not (isGeneratedName (rawName (getName n))) ]) giveth

instance LayoutPrinterWithName a => LayoutPrinter (Directive a) where
  printWithLayout = \ case
    LazyEval _ e ->
      "#EVAL" <+> printWithLayout e
    LazyEvalTrace _ e ->
      "#EVALTRACE" <+> printWithLayout e
    Check _ e ->
      "#CHECK" <+> printWithLayout e
    -- NOTE: AT and WITH are mandatory in the #TRACE grammar, and the events
    -- are parsed with layout ('lmany'), so they must each go on their own
    -- (indented) line for the printed directive to round-trip through the
    -- parser (e.g. for @l4 batch@'s print-and-reparse of the module).
    -- A start with an open tail is bracketed: bare, @AT s WHERE s MEANS …
    -- WITH@ does not re-parse ("unexpected WHERE, expecting %, OF, WITH").
    Contract _ e t stmts -> vcatHard $
      ("#TRACE" <+> printWithLayout e <+> "AT" <+> parensIfOpenTailed t <+> "WITH") :
      map (indent 2 . printWithLayout) stmts
    Assert _ e ->
      "#ASSERT" <+> printWithLayout e
    -- An expression with an open tail is bracketed, so that a BECAUSE in it,
    -- a BREACH's, is inside the brackets, where the parser reads it as the
    -- BREACH's and not as the directive's.
    AssertRefused _ e mmsg ->
      "#ASSERT REFUSED" <+> parensIfOpenTailed e <>
        maybe mempty (\m -> " BECAUSE" <+> printWithLayout m) mmsg

instance LayoutPrinterWithName a => LayoutPrinter (Import a) where
  printWithLayout = \ case
    MkImport _ n _mr -> "IMPORT" <+> printWithLayout n

instance (LayoutPrinterWithName a, n ~ Int) => LayoutPrinter (n, Section a) where
  printWithLayout = \ case
    -- A section with no name prints its heading when it has a GIVEN, or when a
    -- declaration comes first in it. A bare `§` is written in a module, and
    -- without its heading the declarations under it join the section before it,
    -- and its GIVEN is lost. It prints none, and its children stand at its own
    -- level, when nothing follows it or a subsection does and it has no GIVEN:
    -- the parser reads a run of `§` as one heading, even across lines, so a bare
    -- `§` above another heading would be one heading with the counts added
    -- together, and qualification ignores a section with no name, so its
    -- subsections can stand where it stood. A GIVEN stands between the heading
    -- and what follows, so the headings of a section with a GIVEN stay apart.
    -- It adds no LEVEL then either: its children stay at `i`. Incrementing here
    -- pushed every top-level `§` in the module out to `§§` (the module's root
    -- section is the anonymous one), and section-qualified resolution is
    -- level-sensitive — `\`Beta\`.yes` stopped resolving in the re-emitted
    -- `cross-section-qualified-additive.l4` for exactly this reason, and
    -- re-resolved as soon as the headings were shifted back by one.
    --
    -- The parser cannot put a section binder on the anonymous root section
    -- (there is no § to indent past), so the 'Module' instance prints the root's
    -- children without asking.
    (i, MkSection _ Nothing _ mgiven ds)
      | not (givenIsPrinted mgiven)
      , let kept = filter (not . printsNothing) ds
      , not (startsWithDeclaration kept) ->
          vcatHard (map (printWithLayout . (i ,)) kept)
    (i, MkSection _ name maka mgiven ds) ->
      let
        -- In a desugared module each section-GIVEN parameter also has a 0-ary
        -- ASSUME elaboration at the head of this section's declarations (see
        -- the invariant on 'desugarSectionGivens' in "L4.Desugar"). The
        -- GivenSig is the declaration of record, so print it and suppress the
        -- elaborations: printing both would emit the binder twice, and the
        -- re-parsed module would be a duplicate definition.
        binders = sectionGivenNames mgiven
        visible = filter (not . printsNothing) (filter (not . isSectionBinderElaboration binders) ds)
      in
      vcatHard $
        [ hsep $
            pretty (replicate i '§')
              : foldMap (\ n -> [printWithLayout n]) name
              <> foldMap (\ aka -> [printWithLayout aka]) maka
        ]
        -- The taught spelling: on the line below the heading, indented past the
        -- §. 'indent' wraps only the signature -- wrapping the rest would nest
        -- every following declaration, which prints flat at column 1.
        <> (case mgiven of
              Just g | givenIsPrinted mgiven -> [indent 4 (printWithLayout g)]
              _                              -> [])
        <> map (printWithLayout . (i + 1 ,)) visible

-- | Does a section print a GIVEN of its own? An empty one does not.
givenIsPrinted :: Maybe (GivenSig a) -> Bool
givenIsPrinted = \ case
  Just (MkGivenSig _ (_ : _)) -> True
  _                           -> False

-- | Does a declaration, and not a section, come first? The heading of a section
-- with no name and no GIVEN is printed only then.
startsWithDeclaration :: [TopDecl a] -> Bool
startsWithDeclaration = \ case
  Section{} : _ -> False
  _ : _         -> True
  []            -> False

-- | A section with no name, no GIVEN and nothing in it prints as nothing, and its
-- place in the lines of the section around it is left out, so that it does not
-- leave an empty line there. The directive filter can leave one.
printsNothing :: TopDecl a -> Bool
printsNothing = \ case
  Section _ (MkSection _ Nothing _ mgiven ds) -> not (givenIsPrinted mgiven) && all printsNothing ds
  _                                           -> False

instance LayoutPrinterWithName a => LayoutPrinter (Module  a) where
  printWithLayout = \ case
    -- The module's own section carries no heading, so it adds no LEVEL either:
    -- its children stand at level 1, and it is not asked whether it needs a
    -- heading.
    MkModule _ _ (MkSection _ Nothing _ _ ds) ->
      vcatHard (map (printWithLayout . (1 ,)) (filter (not . printsNothing) ds))
    MkModule _ _ sect -> printWithLayout (1, sect)

instance LayoutPrinterWithName a => LayoutPrinter (TopDecl a) where
  printWithLayout t = printWithLayout (1, t)

instance (LayoutPrinterWithName a, n ~ Int) => LayoutPrinter (n, TopDecl a) where
  printWithLayout = \ case
    (_, Declare   _ t) -> printWithLayout t
    (_, Decide    _ t) -> printWithLayout t
    (_, Assume    _ t) -> printWithLayout t
    (_, Directive _ t) -> printWithLayout t
    (_, Import    _ t) -> printWithLayout t
    (i, Section   _ t) -> printWithLayout (i, t)
    (_, Timezone  _ e) -> "TIMEZONE IS" <+> printWithLayout e

instance LayoutPrinterWithName a => LayoutPrinter (Expr a) where
  printWithLayout :: LayoutPrinter a => Expr a -> Doc ann
  printWithLayout = carameliseNode >>> \ case
    e@And{} ->
      let
        conjunction = scanAnd e
      in
        prettyConj "AND" (fmap parensIfOpenTailed conjunction)
    e@Or{} ->
      let
        disjunction = scanOr e
      in
        prettyConj "OR" (fmap parensIfOpenTailed disjunction)
    e@RAnd{} ->
      let
        conjunction = scanRAnd e
      in
        prettyConj "RAND" (fmap parensIfOpenTailed conjunction)
    e@ROr{} ->
      let
        disjunction = scanROr e
      in
        prettyConj "ROR" (fmap parensIfOpenTailed disjunction)
    Implies    _ e1 e2 ->
      parensIfNeeded e1 <+> "IMPLIES" <+> parensIfNeeded e2
    Equals     _ e1 e2 ->
      parensIfNeeded e1 <+> "EQUALS" <+> parensIfNeeded e2
    -- The operand is bracketed on the same rule as a conjunct. NOT takes
    -- only its operand and the comparison, arithmetic or call that operand
    -- is part of (SET-OPERATORS-SPEC §18.4, R-NOT-2), so `Not (And a b)`
    -- must come back as `NOT (a AND b)`: bare, `NOT a AND b` is
    -- `(NOT a) AND b`. Comparisons stay bare: `NOT n EQUALS 0` means
    -- `NOT (n EQUALS 0)`, which is what it prints.
    Not        _ e1 ->
      "NOT" <+> parensIfOpenTailed e1
    Plus       _ e1 e2 ->
      parensIfNeeded e1 <+> "PLUS" <+> parensIfNeeded e2
    Minus      _ e1 e2 ->
      parensIfNeeded e1 <+> "MINUS" <+> parensIfNeeded e2
    Times      _ e1 e2 ->
      parensIfNeeded e1 <+> "TIMES" <+> parensIfNeeded e2
    DividedBy  _ e1 e2 ->
      parensIfNeeded e1 <+> "DIVIDED BY" <+> parensIfNeeded e2
    Modulo     _ e1 e2 ->
      parensIfNeeded e1 <+> "MODULO" <+> parensIfNeeded e2
    Cons       _ e1 e2 ->
      parensIfNeeded e1 <+> "FOLLOWED BY" <+> parensIfNeeded e2
    Leq        _ e1 e2 ->
      parensIfNeeded e1 <+> "AT MOST" <+> parensIfNeeded e2
    Geq        _ e1 e2 ->
      parensIfNeeded e1 <+> "AT LEAST" <+> parensIfNeeded e2
    Lt         _ e1 e2 ->
      parensIfNeeded e1 <+> "LESS THAN" <+> parensIfNeeded e2
    Gt         _ e1 e2 ->
      parensIfNeeded e1 <+> "GREATER THAN" <+> parensIfNeeded e2
    -- The left of 's is an atom to the parser ('L4.Parser.projection' reads
    -- it with 'atomicExpr'): a literal, a name or a bracketed expression.
    -- A REFUSE is none of these, so it is bracketed here.
    --
    -- The field is source too: the checker resolves it as any term, applied to
    -- the base, so it can be a built-in, and `key's `ENV`` has to keep its
    -- backticks ('printSourceName').
    Proj       _ e1@Refuse{} n ->
      surround (printWithLayout e1) "(" ")" <> "'s" <+> printSourceName n
    Proj       _ e1 n ->
      parensIfNeeded e1 <> "'s" <+> printSourceName n
    Var        _ n ->
      printSourceName n
    Lam        _ given expr ->
      printWithLayout given <+> "YIELD" <+> printWithLayout expr
    -- FETCH/ENV survive type checking as ordinary applications of their builtin
    -- names ('L4.TypeCheck.desugarUnaryOpToFunction'), and 'carameliseNode'
    -- only un-desugars the operators in 'builtinUnaryFunctions'. Printing them
    -- as applications yields `ENV OF "HOME"`, but ENV and FETCH are *keywords*
    -- with a prefix grammar, so that never re-parses.
    App        _ n [e] | Just kw <- builtinPrefixKeyword n ->
      kw <+> parensIfNeeded e
    -- A call of a mixfix rule is printed as it is written, its words among its
    -- inputs, when its name carries them ('mixfixCall'): the checker leaves them
    -- there for a rule defined in this module and for one it imports alike.
    App        _ n es | Just items <- mixfixCall (getName n) es ->
      hsep items
    -- A mixfix CALL SITE re-emits its surface form when the pattern is on the
    -- node ('restoreMixfixPatterns'). Without that stamp only the head
    -- keyword survives, and two operators sharing one collapse together.
    App      ann _n es@(_:_)
      | Just c <- Optics.view annMixfixCanonical ann
      , Just d <- mixfixSurface c (fmap parensIfNeeded es) -> d
    App        _ n es -> printSourceName n <> case es of
      [] -> mempty
      exprs@(_:_) -> space <> "OF" <+> hsep (punctuate comma (fmap parensIfNeeded exprs))
    Phrase     _ es -> hsep (fmap parensIfNeeded es)
    -- A named argument the checker ADDED from a TYPICALLY default
    -- ('DefaultFill') is not part of what the author wrote, and printing it
    -- would turn the default into an explicit value: the module re-checked from
    -- this text (@l4 batch@ re-emits one) would no longer take the default, and
    -- so could not report that it did.
    --
    -- A @WITH@ always writes at least one argument (the parser reads a list of
    -- one or more), so a named application with NONE written is the other
    -- spelling: @T WITHAL@, which the parser leaves with an empty list and the
    -- checker fills with every field's default. It prints as it was written.
    -- Bare @T@ would be the constructor itself, a different expression, so
    -- this is a correctness path for @l4 batch@ and the REPL, which print a
    -- module and run it again.
    AppNamed   _ n namedExpr _ ->
      case filter (not . isDefaultFill) namedExpr of
        []      -> printSourceName n <+> "WITHAL"
        [one]   -> printSourceName n <+> "WITH" <+> printOnlyArgument False one
        -- Several arguments print on ONE line, comma-separated, except that a
        -- value which breaks lines itself (such as CONSIDER, LET, WHERE or
        -- BRANCH) still does.
        -- They used to print one to a line, aligned under the first, and that
        -- text fails to re-parse in one place: a directive whose bracketed
        -- multi-line WITH is followed by an operator that continues the
        -- directive's top-level expression, as in
        -- @#ASSERT (f WITH a IS 1 / b IS 2) EQUALS 3@ with the arguments on two
        -- lines (smucclaw/l4-ide#1091). The directive reader parses such an
        -- operator only on the line the directive started on, or after a
        -- continuation marker ('L4.Parser.singleLineExpressionCont').
        -- Where a value does break lines, that directive still fails to
        -- re-parse: that is the parser half of #1091, not touched here.
        -- The printer does not know whether it sits in a directive, so it
        -- prints this way everywhere. A value that has an open tail of its own,
        -- such as a comma list, is bracketed so that the comma after it is this
        -- list's.
        written ->
              printSourceName n
          <+> "WITH"
          <+> hsep (punctuate comma (fmap printNamedArgument written))
    Update     _ base namedExpr _ ->
          printUpdateHead base
      <+> "BUT WITH"
      <+> case namedExpr of
            [one] -> printOnlyArgument True one
            -- As for 'AppNamed': on one line, with open-tailed values bracketed.
            _     -> hsep (punctuate comma (fmap printNamedArgument namedExpr))
    IfThenElse _ cond then' else' ->
      -- Use single-line format to avoid layout/indentation issues when re-parsing
      "IF" <+> parensIfNeeded cond
        <+> "THEN" <+> parensIfNeeded then'
        <+> "ELSE" <+> parensIfNeeded else'
    -- `hang 2`: every arm must be indented STRICTLY past the BRANCH keyword's
    -- own column ('L4.Parser.multiWayIf' threads that column into each
    -- 'parseGuardedExpr'), and `hang` measures from the keyword rather than
    -- from the enclosing nesting level, so a BRANCH nested inside another
    -- construct still indents relative to itself.
    MultiWayIf _ conds o ->
      hang 2 $ vcatHard $
        [ "BRANCH" ]
        <> map (\(MkGuardedExpr _ a b) -> "IF" <+> printWithLayout a <+> "THEN" <+> printWithLayout b) conds
        <> [ "OTHERWISE" <+> printWithLayout o ]
    Regulative _ d -> printWithLayout d
    -- the lines that end the part stand over it, in one column, and the part is
    -- further right. What follows the only line stands in line with it
    -- on lines of their own whatever stands round it, and in line with the first
    -- word: whose a HENCE is goes by its column
    Ended _ ends part next -> align $ vcatHard $
      map printWithLayout ends
        <> [ indent 2 (printWithLayout part) ]
        <> foldMap (\ e -> [ "HENCE" <+> align (parensIfNeeded e) ]) next
    -- One branch per line, aligned, and WITHOUT the comma separator.
    -- 'L4.Parser.consider' reads the branch list with `lsepBy`, i.e.
    -- `manyLines` over comma-separated groups: continuation lines must start at
    -- EXACTLY the first branch's column, and a comma at end of line is instead
    -- eaten by whatever comma-list the branch body ended in (`… THEN LIST x,`
    -- continues the LIST). That pair of facts is smucclaw/l4-ide#932. The same
    -- layout is what keeps a CONSIDER inside a branch apart from the branches
    -- after it: the arms of an inner CONSIDER sit at the inner one's column, so
    -- the outer's next WHEN, at the outer's, is not one of them. Written as a
    -- comma-separated list on one hanging indent, as this was, the outer's later
    -- arms were read as more arms of the inner CONSIDER.
    -- Each arm is nested two more columns, which moves every line of the arm
    -- after its first and not the first itself: an arm's later lines must sit
    -- PAST its WHEN, or they read as the next arm's neighbours. The case that
    -- needs it is a WHERE under an arm: the `Where` printer breaks its lines at
    -- the current nesting, so unnested its `WHERE` stood at the WHEN's column,
    -- which ends the definition, and the arms after it did not parse.
    Consider   _ expr branches ->
      hang 2 $ vcatHard $
        ("CONSIDER" <+> printWithLayout expr) : fmap (nest 2 . printWithLayout) branches

    Lit        _ lit -> printWithLayout lit
    Percent    _ expr -> parensIfNeeded expr <+> "%"
    List       _ exprs ->
      "LIST" <+> hsep (punctuate comma (fmap parensIfNeeded exprs))
    Where      _ e1 decls ->
      align $ vcatHard
        [ indent 2 (printWithLayout e1)
        , "WHERE"
        , indent 2 (vcatHard $ fmap printWithLayout decls)
        ]
    -- `align`: 'L4.Parser.letInExpr' indexes the bindings and the body off the
    -- LET keyword's own column, so an inline LET (`10 PLUS (LET …`) must indent
    -- relative to where LET actually sits, not to the enclosing statement.
    LetIn _ decls e1 ->
      align $ vcatHard
        [ "LET"
        , indent 2 (vcatHard $ fmap printLetBinding decls)
        , "IN"
        , indent 2 (printWithLayout e1)
        ]
    Event _ MkEvent {timestamp, party, action} ->
      align $ vcatHard
        [ "PARTY" <+> printWithLayout party
        , "DOES" <+> printWithLayout action
        , "AT" <+> printWithLayout timestamp -- TODO: better timestamp rendering
        ]
    Fetch _ e ->
      "FETCH" <+> printWithLayout e
    Env _ e ->
      "ENV" <+> printWithLayout e
    -- One argument per line, indented past POST. 'L4.Parser.postExpr' reads
    -- each of the three as a full `indentedExpr`, and on a single line the
    -- first one's mixfix chain swallows the other two — leaving nothing for
    -- argument 2, which then fails against whatever follows the POST. Measured:
    -- `POST "url" "hdr" body` on one line is rejected, the same three tokens on
    -- their own indented lines are accepted. `parensIfNeeded` in addition,
    -- because an application argument (`JSONENCODE OF (…)`) needs brackets.
    Post _ e1 e2 e3 ->
      hang 2 $ vcatHard
        [ "POST", parensIfNeeded e1, parensIfNeeded e2, parensIfNeeded e3 ]
    -- The genitive clitic is lexed as the literal string @'s@
    -- ('L4.Lexer.TGenitive'), and the parser spells the ledger qualifiers
    -- @<party>'s@ and @OFFICIAL's@ the same way. These three sites emitted an
    -- upper-case @'S@, which is not that token: every recipient-qualified
    -- RECORD/COMMIT/RECALL printed to source the lexer rejects with
    -- @unexpected '''@. (The 'Proj' instance above already had it right.)
    Record _ mParty cell val isOfficial mHence ->
      (if isOfficial then "COMMIT" else "RECORD")
        <> maybe mempty (\p -> space <> printWithLayout p <> "'s") mParty
        <+> printWithLayout cell <+> "IS" <+> printWithLayout val
        <> maybe mempty (\k -> " HENCE" <+> printWithLayout k) mHence
    ReadCell _ mParty isOfficial mode cell ->
      "RECALL"
        <> (case mode of RecallAll -> " ALL"; RecallLast -> mempty)
        <> (if isOfficial then " OFFICIAL's" else mempty)
        <> maybe mempty (\p -> space <> printWithLayout p <> "'s") mParty
        <+> printWithLayout cell
    ReadNorm _ word _ mParty modal con n branch asOf ->
      pretty (readWordText word)
        <+> parens (hsep ([ "PARTY", maybe "_" parensIfNeeded mParty
                          , printDeonticModal modal, printWithLayout con ]
                          <> replicate n "_"
                          <> [ pretty (readBranchText branch) | branch /= ReadAnyBranch ]))
        <> maybe mempty (\ e -> " AS OF" <+> parensIfNeeded e) asOf
    Concat _ exprs ->
      "CONCAT" <+> hsep (punctuate comma (fmap parensIfNeeded exprs))
    AsString _ e ->
      parensIfNeeded e <+> "AS STRING"
    Breach _ mParty mReason ->
      "BREACH" <>
        maybe mempty (\p -> " BY" <+> printWithLayout p) mParty <>
        maybe mempty (\r -> " BECAUSE" <+> printWithLayout r) mReason
    -- An inert element is a bare string literal in boolean position; the
    -- type checker is what turns it into an 'Inert' node, and it will do so
    -- again on re-parse. `...` is NOT a prefix marker for one — it is the
    -- infix AND operator ('TEllipsis'), so the old rendering printed a binary
    -- operator with no left operand.
    Refuse _ msg ->
      "REFUSE" <+> printWithLayout msg
    Inert _ txt _ctx ->
      surround (pretty $ escapeSourceStringLiteral txt) "\"" "\""
    Lifecycle _ p -> pretty (lifecyclePointWords p)

  parensIfNeeded :: LayoutPrinter a => Expr a -> Doc ann
  parensIfNeeded e = case e of
    Lit{} -> printWithLayout e
    App _ _ [] -> printWithLayout e
    Var{} -> printWithLayout e
    -- A BREACH with neither BY nor BECAUSE is a single keyword, i.e. an atom.
    Breach _ Nothing Nothing -> printWithLayout e
    -- REFUSE and its literal read back as one operand wherever the parser
    -- takes an expression ('L4.Parser.block'), so they need no brackets.
    -- The left of 's takes an atom instead; the 'Proj' arm brackets it there.
    Refuse{} -> printWithLayout e
    -- THE JOIN \/ THE DEADLINE \/ THE ARMING: two words, one atom, admitted
    -- as a juxtaposed argument ('L4.Parser.atomicExpr'' — keep the two in step)
    Lifecycle{} -> printWithLayout e
    _ -> surround (printWithLayout e) "(" ")"

-- | Print a record update's head so that it re-parses (RECORD-UPDATE-SPEC R5).
--
-- The grammar admits @name | '(' expr ')'@ and nothing else, so a bare name
-- goes bare and EVERYTHING else is bracketed. This is deliberately stricter
-- than 'parensIfNeeded', which also prints a literal bare: a literal head
-- cannot type-check as an update, but if one is ever constructed the printed
-- text must still be text this parser accepts.
printUpdateHead :: LayoutPrinterWithName a => Expr a -> Doc ann
printUpdateHead e = case e of
  Var{} -> printWithLayout e
  _     -> surround (printWithLayout e) "(" ")"

-- | A call of a mixfix rule as it is written, its words among its inputs:
-- @price plus 50@. 'Nothing' for any other application.
--
-- The checker names such a call by the rule's canonical name, @_ plus _@, which
-- nothing in a source defines, so a module that printed it did not read back.
-- It leaves the words the call was written with on that name
-- ('L4.TypeCheck.phraseOutcome'), and they say which parts of it are words and
-- which are inputs: a name is no such call for having a @_@ in it, since a
-- user's own function @`a _ b`@ is one word.
--
-- An input that is a name in brackets keeps them. Without them the name can be
-- a word of a rule that is spelled like it, and the call another call.
mixfixCall :: LayoutPrinterWithName a => Name -> [Expr a] -> Maybe [Doc ann]
mixfixCall n args = case rawName n of
  NormalName canonical | not (null args) -> go canonical (map snd (writtenWords n)) args
  _ -> Nothing
  where
    go name ws es
      | Text.null name = if null ws && null es then Just [] else Nothing
      | w : ws' <- ws, Just rest <- after w name = (pretty (quoteIfNeeded w) :) <$> go rest ws' es
      | e : es' <- es, Just rest <- after "_" name = (input e :) <$> go rest ws es'
      | otherwise = Nothing

    -- What the canonical name has after its first part, if that is the given one.
    after part name = do
      rest <- Text.stripPrefix part name
      if Text.null rest then Just rest else Text.stripPrefix " " rest

    input e = case e of
      App ann _ [] | inBrackets ann -> surround (printWithLayout e) "(" ")"
      _ -> parensIfNeeded e

    inBrackets ann = case ann.payload of
      AnnoCsn _ c : _ -> any (\ t -> t.payload == Lexer.TSymbols Lexer.TPOpen) (take 1 c.payload.tokens)
      _ -> False

-- | The head of a mixfix rule's definition as it is written, its words among its
-- inputs: @a plus b@. 'Nothing' for any other head, which is a name and then
-- its inputs.
--
-- The checker puts the name first and the inputs after it, with all the words
-- on the name ('L4.TypeCheck.checkTermAppFormTypeSigConsistency'). Printed in
-- that order the definition is one of a function called @plus@, which has no
-- word for a call to be read by. The words and the inputs are where they were
-- written, so their places give the order back. An input that is not written
-- in the head, such as one that only the GIVEN names, has no place there.
mixfixHead :: LayoutPrinterWithName a => a -> [a] -> Maybe [Doc ann]
mixfixHead n ns = do
  inputs <- for ns \ i -> case writtenWords (getName i) of
    [(at, _)] -> Just (at, printWithLayout i)
    _ -> Nothing
  let ws = [ (at, pretty (quoteIfNeeded w)) | (at, w) <- writtenWords (getName n) ]
  firstInput <- listToMaybe (map fst inputs)
  guard (any ((> firstInput) . fst) ws)
  pure (map snd (sortOn fst (ws <> inputs)))

-- | The words a name is written with, each with where it is: one for a name
-- that is written as one, all the rule's words for the name of a mixfix rule
-- ('L4.TypeCheck.namedByKeywords'), and none for a name that is not written.
writtenWords :: Name -> [(SrcPos, Text)]
writtenWords n =
  [ (t.range.start, w)
  | AnnoCsn _ c <- (getAnno n).payload
  , Just ws <- [traverse word c.payload.tokens]
  , (t, w) <- ws
  ]
  where
    word t = case t.payload of
      Lexer.TIdentifiers (Lexer.TIdentifier w) -> Just (t, w)
      Lexer.TIdentifiers (Lexer.TQuoted w) -> Just (t, w)
      _ -> Nothing

-- | Bracket a conjunct of an @AND@/@OR@/@RAND@/@ROR@ chain, but only when its
-- rendering has an OPEN TAIL — a comma list, a clause list, a binding group —
-- that would otherwise swallow the connective that follows it.
--
-- @issuer is eligible OF plan AND rest@ re-parses as
-- @issuer is eligible OF (plan AND rest)@: it still parses, and then fails type
-- checking with the arguments transposed. That was the second half of
-- smucclaw/l4-ide#932 — @l4 batch@ on Reg CF's @regcf-wizard.l4@ (now in
-- legalese/canon) got past the parser
-- only to be rejected by the checker. @PARTY … MUST … WITHIN …@ is the same
-- shape for the regulative connectives: the obligation has no closing token, so
-- a following @ROR@ reads as another of its own clauses.
--
-- A conjunct that is ITSELF a logical connective is the second reason, and it
-- is not about open tails at all — it is about grouping. @scanAnd@\/@scanOr@
-- flatten only their OWN operator, so an @And@ reaching this function is
-- necessarily nested inside an @Or@ (or a regulative chain), and vice versa;
-- printing it bare hands the grouping back to the parser's precedence table,
-- which does not agree with the tree. Measured, before this clause:
--
--   * @(TRUE OR FALSE) AND FALSE@ and @TRUE OR (FALSE AND FALSE)@ printed to
--     the SAME string, @TRUE OR FALSE AND FALSE@, so the first re-parsed as the
--     second and flipped from FALSE to TRUE;
--   * @(NOT TRUE) OR TRUE@ printed as @NOT TRUE OR TRUE@, which the parser
--     reads as @NOT (TRUE OR TRUE)@ — TRUE became FALSE;
--   * @(FALSE IMPLIES FALSE) AND FALSE@ likewise.
--
-- That is a SILENT wrong answer rather than a diagnostic: @ok/logic.l4@ went
-- from @LIST TRUE, TRUE, FALSE, FALSE@ to @LIST TRUE, TRUE, TRUE, TRUE@ and an
-- assertion in Reg CF's @regcf.l4@ (now in legalese/canon) went from
-- satisfied to failed, both
-- through @l4 batch@, with no error anywhere. Comparisons (@EQUALS@,
-- @GREATER THAN@, …) were measured SAFE in the same harness and stay bare, so
-- the corpus's @`mkt cap` GREATER THAN … AND …@ does not grow noise.
--
-- Everything else is CLOSED — the remaining binary operators bracket their own
-- operands, projection\/postfix bind tighter than a connective, literals and
-- variables are atoms — and the parser's precedence table reassembles the chain
-- correctly. Bracketing those too would be safe but is pure noise in every
-- rendering this printer feeds: evaluation traces, @#EVAL@ output, ladder
-- labels.
parensIfOpenTailed :: LayoutPrinterWithName a => Expr a -> Doc ann
parensIfOpenTailed e
  -- Classify what will be PRINTED, not what is stored: `carameliseNode` turns
  -- `App __GEQ__ [a, b]` back into `Geq a b`, and the printer applies it before
  -- rendering. Without it every desugared operator looks like an application
  -- and gets brackets it does not need (`(tranche AT LEAST 1) AND …`).
  | openTailed (carameliseNode e) = surround (printWithLayout e) "(" ")"
  | otherwise                     = printWithLayout e

-- | Does the expression print with an OPEN TAIL: a comma list, a clause list, a
-- binding group, or a grouping that a connective after it would join? See
-- 'parensIfOpenTailed'; the caller applies `carameliseNode` first, so that the
-- classification is of what is printed.
openTailed :: Expr a -> Bool
openTailed = \ case
  -- Grouping, not tails: a connective nested in a chain of a DIFFERENT
  -- connective. See the note above — bare, these re-associate silently.
  And{}         -> True
  Or{}          -> True
  RAnd{}        -> True
  ROr{}         -> True
  Implies{}     -> True
  App _ _ (_:_) -> True  -- `f OF x, y` — comma-separated, open-ended
  AppNamed{}    -> True  -- `R WITH a IS 1` — open field list
  Update{}      -> True  -- `alice BUT WITH a IS 1` — open field list
  Phrase{}      -> True  -- items in a row, as parsed: unbracketed, a base would be only its last
  Concat{}      -> True  -- comma list
  List{}        -> True  -- comma list
  Consider{}    -> True  -- open branch list
  MultiWayIf{}  -> True  -- open arm list
  IfThenElse{}  -> True  -- the ELSE branch keeps consuming
  Regulative{}  -> True  -- open WITHIN/HENCE/LEST clause list
  Ended{}       -> True  -- a heading, its part and an open HENCE
  Record{}      -> True  -- open HENCE continuation
  ReadCell{}    -> True
  LetIn{}       -> True  -- the IN body keeps consuming
  Where{}       -> True  -- open local-declaration block
  Lam{}         -> True  -- the YIELD body keeps consuming
  Breach _ Nothing Nothing -> False -- a bare BREACH is an atom
  Breach{}      -> True  -- open BY/BECAUSE clauses
  Refuse{}      -> False -- REFUSE plus a literal: no open tail
  Lifecycle{}   -> False -- THE plus a noun: an atom
  -- A negated conjunct is bracketed. Until R-NOT-2 (SET-OPERATORS-SPEC
  -- §18.4) that was needed: `NOT` bound LOOSER than the connectives, so
  -- `NOT TRUE AND FALSE` evaluated as `NOT (TRUE AND FALSE)`, and
  -- `(NOT TRUE) OR TRUE` silently became `NOT (TRUE OR TRUE)`. `NOT` binds
  -- tighter now and the bracket changes no meaning; it stays so that a
  -- printed module reads the same under both rules, and so that no
  -- printed text moves.
  Not{}         -> True
  Post{}        -> True  -- three juxtaposed arguments
  Event{}       -> True
  _             -> False

prettyObligation
  :: (LayoutPrinter a, LayoutPrinter j, LayoutPrinter f, LayoutPrinter l)
  => Doc ann -> a -> [Doc ann] -> Maybe j -> Maybe f -> Maybe l -> Doc ann
-- | @group (hang 2 …)@: an obligation prints on ONE line whenever it can.
--
-- The window's edges arrive already rendered, keyword and all (the third
-- argument: 'windowClauses' for a source deonton, 'residualWindow' for a
-- run-time residual), because the closing edge has two keywords since
-- 2026-09-16 and only the node knows which.
--
-- Two constraints meet here. (1) 'L4.Parser.obligation' takes the PARTY
-- keyword's own column as the threshold for the action pattern and the
-- WITHIN/HENCE/LEST bodies, all of which must be indented strictly past it — a
-- plain 'vcat' put them at the ENCLOSING nesting level, a column to the LEFT of
-- PARTY whenever the obligation is not the leftmost thing on its line (the usual
-- case: `HENCE RECORD "a" IS TRUE HENCE PARTY P`). (2) A @#TRACE@ directive is
-- line-oriented, so a contract expression broken across lines loses its own
-- @AT … WITH@.
--
-- 'group' satisfies (2): under the Unbounded layout the flattened branch always
-- fits, so the obligation collapses to a single well-formed line. When an
-- operand contains a hard break of its own (a nested CONSIDER, say) flattening
-- fails and 'hang' satisfies (1) by indenting relative to PARTY.
prettyObligation subjectDoc a window j f l =
  Prettyprinter.group $ hang 2 $ vsep $
    [ subjectDoc
    , printWithLayout a
    ]
    <> window
    <> foldMap (\ x -> [printWithLayout x]) j   -- the join line prints its own keyword
    <> mprint "HENCE" f
    <> mprint "LEST" l

-- | The window's two edges as written: @AFTER d [OF anchor]@, then
-- @WITHIN d [OF anchor]@ or @BEFORE date@ (EVERY-EACH-QUANTIFIER-SPEC
-- §5.1.2), each keyword printed by the node that owns it.
windowClauses :: LayoutPrinterWithName n => Maybe (Opening n) -> Maybe (Deadline n) -> [Doc ann]
windowClauses o t = foldMap (\ x -> [openingClause x]) o <> foldMap (\ x -> [closingClause x]) t

-- | @AFTER d [OF anchor]@ — the offset bracketed like any other clause body.
openingClause :: LayoutPrinterWithName n => Opening n -> Doc ann
openingClause (MkOpening _ d ma) = hsep $ [ "AFTER", parensIfNeeded d ] <> anchorDoc ma

-- | @WITHIN d [OF anchor]@ or @BEFORE date@ — the body bracketed like any
-- other clause body, exactly as @mprint "WITHIN"@ printed the one form.
closingClause :: LayoutPrinterWithName n => Deadline n -> Doc ann
closingClause = \ case
  MkDeadline _ d ma -> hsep $ [ "WITHIN", parensIfNeeded d ] <> anchorDoc ma
  MkBefore _ e      -> hsep [ "BEFORE", parensIfNeeded e ]

-- | A run-time obligation carries no join line (phase 1: an EVERY never
-- reaches the machine); this pins the printer's type for that call site.
noJoin :: Maybe (Join Resolved)
noJoin = Nothing

-- | The window of a run-time residual ('L4.Evaluate.ValueLazy.ValObligation').
-- Before the first event each edge is its source form ('Left'), printed as
-- written. After it each is a number relative to the residual's clock
-- ('Right'): the closing edge is the REMAINING due, printed @WITHIN n@ as it
-- always was; the opening edge is the time still to run until the window
-- opens, printed @AFTER n@ while positive and not at all once the window is
-- open — so the residual reads as the bare re-anchored window it now is
-- (@AFTER 1 WITHIN 30@ at instant 12 is @[13, 43]@), and an @AFTER@ alone
-- prints as an open permission once its instant has passed.
residualWindow
  :: LayoutPrinter v
  => Either (Maybe (Opening Resolved)) (Maybe v) -> Either (Maybe (Deadline Resolved)) v -> [Doc ann]
residualWindow o t =
  (case o of
     Left oe        -> foldMap (\ x -> [openingClause x]) oe
     Right Nothing  -> []
     Right (Just v) -> [ "AFTER" <+> parensIfNeeded v ])
  <> (case t of
     Left te  -> foldMap (\ x -> [closingClause x]) te
     Right tv -> [ "WITHIN" <+> parensIfNeeded tv ])

-- | A breach's first line. Card S2 of the Semantics Rulings bench
-- (2026-12-15, condition 1): a breach whose decisive entries may still grow
-- at its instant says so (the wording is assumed, not ruled).
breachedHeader :: Lazy.ReasonForBreach a -> Doc ann
breachedHeader reason
  | (Lazy.breachBlame reason).provisional = "DEONTIC BREACHED, PROVISIONALLY:"
  | otherwise                             = "DEONTIC BREACHED:"

-- | The result of a dated trace (Time Units card U4, accepted by Meng
-- 2026-12-02), as the text printers show it: a residual's edges, and a
-- breach's instants, as dates with their weekdays. Everything else prints
-- as 'prettyLayout' prints it.
--
-- A residual's edges arrive here already made absolute by
-- 'L4.EvaluateLazy.datedDisplayResidual': a @DATE@ (or a UTC @DATETIME@, for
-- an instant that is not a whole day) where the machine's value has a
-- number relative to the residual's clock. An edge it could not make
-- absolute arrives as the machine left it, and prints as it always did.
-- The closing edge prints with @BEFORE@ and the opening with @AFTER@, the
-- keywords that mean those instants in the source: an act AT the closing
-- instant is in time, as one at a @BEFORE@ date is.
prettyDatedNF :: Lazy.NF -> Text
prettyDatedNF = prettyResidualNF ResidualStyle
  { breach = BreachStyle { instant = renderDatedInstant, declaredAt = True }
  , datedEdges = True
  }

-- | The result of any other trace, for the text surfaces that print a dated
-- trace's result with 'prettyDatedNF': as 'prettyLayout' prints it, except
-- that a declared breach says when it took effect (@BREACH BY Tenant BECAUSE
-- "rent unpaid" AT 30@).
--
-- The text surfaces are the ones that share 'L4.EvaluateLazy.datedOr': @l4
-- run@'s text, the editor message, the diagnostics @l4 run@ prints on standard
-- error, and the REPL. @l4 run --json@'s @value@ and the state keys of @l4
-- explore@ keep 'prettyLayout', which is 'printWithLayout' of the value and
-- says nothing of the instant. Both are machine-readable output, and the
-- state keys have never held a declared breach's instant, so adding it would
-- split states that are one today. (@l4 explore@ does tell a missed deadline,
-- or a violated prohibition, apart from another by its instant, but treats a
-- declared breach the same whatever its instant.) That the instant goes in
-- the text output is ruled by Meng 2026-12-15 (smucclaw/l4-ide#1167); which
-- surfaces that covers is decided by Claude 2026-12-15, pending Meng's review.
prettyNFText :: Lazy.NF -> Text
prettyNFText = prettyResidualNF ResidualStyle
  { breach = BreachStyle { instant = prettyRatio, declaredAt = True }
  , datedEdges = False
  }

-- | Is this a value whose text can hold a declared breach: a breach, or a
-- residual of two parts, one of which may be one? 'L4.EvaluateLazy.datedOr'
-- sends these, and only these, through 'prettyNFText'; anything else prints as
-- the caller's own printer prints it, a named-field printer included, which
-- prints these two as 'printWithLayout' does. So a breach inside a list or a
-- constructor says no instant: sending such a value here would print a record
-- without its field names, which only the caller's printer has.
carriesBreach :: Lazy.NF -> Bool
carriesBreach = \ case
  Lazy.MkNF Lazy.ValBreached{} -> True
  Lazy.MkNF Lazy.ValROp{}      -> True
  _                            -> False

-- | How a residual prints, beyond what 'printWithLayout' does for any value.
data ResidualStyle = ResidualStyle
  { breach :: BreachStyle
  , datedEdges :: Bool
    -- ^ an obligation's edges as the absolute instants they stand for,
    -- which only a dated trace's display copy has
  }

-- | A result's value as 'ResidualStyle' says. A value that is neither a
-- breach nor a residual of two parts prints as 'printWithLayout' prints it,
-- and, on a dated trace, an obligation's edges print as dates.
prettyResidualNF :: ResidualStyle -> Lazy.NF -> Text
prettyResidualNF st = docText . styledNF
 where
  styledNF = \ case
    Lazy.MkNF v | st.datedEdges || breachOrRop v -> styledValue v
    nf          -> printWithLayout nf
  breachOrRop = \ case
    Lazy.ValBreached{} -> True
    Lazy.ValROp{}      -> True
    _                  -> False
  styledValue :: Lazy.Value Lazy.NF -> Doc ann
  styledValue = \ case
    Lazy.ValBreached reason -> vcat
      [ breachedHeader reason
      , indent 2 $ printBreachWith st.breach reason
      ]
    Lazy.ValObligation _env p a o t f l | st.datedEdges ->
      prettyObligation ("PARTY" <+> printWithLayout p) a (datedWindow o t) noJoin (Just f) l
    Lazy.ValROp _env ValRUntil l r -> printEnded styledValue (if st.datedEdges then datedWindow else residualWindow) dayOf l r
    Lazy.ValROp _env op l r ->
      printRJoin (either printWithLayout styledValue) op l r
    v -> printWithLayout v
  datedWindow
    :: Either (Maybe (Opening Resolved)) (Maybe (Lazy.Value Lazy.NF))
    -> Either (Maybe (Deadline Resolved)) (Lazy.Value Lazy.NF)
    -> [Doc ann]
  datedWindow o t =
    (case o of
       Right (Just v) | Just d <- datedEdge v -> [ "AFTER" <+> d ]
       _ -> residualWindow o noClosing)
    <> (case t of
       Right v | Just d <- datedEdge v -> [ "BEFORE" <+> d ]
       _ -> residualWindow noOpening t)
  -- the last day of a running count: a date where the trace has dates
  dayOf = \ case
    Right v | st.datedEdges, Just d <- datedEdge v -> "ON" <+> d
    t -> lastDayLeft t
  noClosing :: Either (Maybe (Deadline Resolved)) (Lazy.Value Lazy.NF)
  noClosing = Left Nothing
  noOpening :: Either (Maybe (Opening Resolved)) (Maybe (Lazy.Value Lazy.NF))
  noOpening = Left Nothing
  datedEdge :: Lazy.Value Lazy.NF -> Maybe (Doc ann)
  datedEdge = \ case
    Lazy.ValDate day       -> Just (pretty (renderDatedInstant (fromInteger (dayNumberFromDay day))))
    Lazy.ValDateTime utc _ -> Just (pretty (renderDatedInstant (serialFromUTCTime utc)))
    _                      -> Nothing

-- | The connective a residual prints between its two parts, as the contract
-- was written: @RAND@ prints as @RAND@ and @ROR@ as @ROR@. Neither is @AND@ or
-- @OR@: those join two true-or-false conditions, and a residual's parts are
-- contracts (smucclaw/l4-ide#1167, ruled by Meng 2026-12-15). A residual of
-- this kind is built from a @RAND@ or @ROR@ the source wrote, or, for @RAND@,
-- from the members of an @EVERY@ that are still waiting, which run as one
-- ('L4.EvaluateLazy.Machine.randFoldWHNF'); either way its parts are
-- contracts, so no reading of it is a plain @AND@ or @OR@. One definition for
-- the value printer and for 'prettyDatedNF', so the two cannot disagree.
printRBinOp :: RBinOp -> Doc ann
printRBinOp = \ case
  ValROr  -> "ROR"
  ValRAnd -> "RAND"
  ValRUntil -> "UNTIL"  -- printed as a heading: 'printEnded'

-- | A residual of two parts, printed as its two parts with the connective
-- between them. A part that is itself a residual of two parts is put in
-- brackets, so that the line shows how the parts group: @(P ROR Q) RAND R@ is
-- not @P ROR Q RAND R@, which the parser reads as @P ROR (Q RAND R)@, and a
-- reader should not have to know the precedence of @RAND@ and @ROR@ to tell
-- them apart. The one part left bare is the right part joined by the same
-- connective, @P RAND Q RAND R@: @RAND@ and @ROR@ are right-associative, so
-- that reads as the grouping it prints, and it is the chain that an @EVERY@'s
-- waiting members make ('printRBinOp'). The same rule for the two printers
-- that print a residual, the value printer and 'prettyResidualNF', which pass
-- their own printer for a part. Bracketing is decided by Claude 2026-12-16,
-- pending Meng's review (smucclaw/l4-ide#1167).
--
-- The left part is also in brackets when it is an obligation, and when it is an
-- expression that ends in a tail (the classification of 'openTailed'). An
-- obligation always ends in a clause, its LEST or its HENCE, and the
-- connective after it is read as part of that clause's expression, a name like
-- @HENCE FULFILLED@ included: @… HENCE FULFILLED RAND PARTY Bob …@ reads as
-- @HENCE (FULFILLED RAND (PARTY Bob …))@, which is another contract, and no
-- error says so. A part that is a value is bracketed by what it is; one that
-- still has to run, which a result that was not traced holds, by what it
-- prints. The right part has nothing after it, and the part that a bracket
-- closes after is not bracketed twice.
printRJoin
  :: (Either RExpr (Lazy.Value a) -> Doc ann)
  -> RBinOp
  -> Either RExpr (Lazy.Value a)
  -> Either RExpr (Lazy.Value a)
  -> Doc ann
printRJoin printPart op l r = hsep
  [ part False l
  , printRBinOp op
  , part True r
  ]
 where
  part isRight p = case residualConnective p of
    Just inner | not (isRight && inner == op) -> surround (printPart p) "(" ")"
    _ | endsPart p || not isRight && endsInClause p -> surround (align (printPart p)) "(" ")"
      | otherwise                              -> printPart p
  -- a line that ends a part ends only what is in its brackets
  endsPart = \ case
    Left Ended{}         -> True
    Left (Regulative _ d) -> isJust d.until
    _                    -> False
  -- an obligation, which ends in a clause that a connective after it would
  -- join, or an expression that has a tail of its own
  endsInClause = \ case
    Right Lazy.ValObligation{} -> True
    Right Lazy.ValQuantified{} -> True
    Left e                     -> openTailed (carameliseNode e)
    _                          -> False
  -- the connective a part joins its own parts with, if it is a residual of
  -- two parts: one already built, or the @RAND@ or @ROR@ expression that has
  -- not run yet
  residualConnective = \ case
    Left RAnd{}                 -> Just ValRAnd
    Left ROr{}                  -> Just ValROr
    Right (Lazy.ValROp _ o _ _) -> Just o
    _                           -> Nothing

-- | A part of a contract that is running, under the lines that can end it, in the
-- layout they are written in. A last day that is set prints as the time that is
-- left, @EXPIRES AFTER 35@, as an obligation's @WITHIN@ does, and on a dated trace
-- as its date. A notice that was given and one that can still come are two lines.
printEnded
  :: LayoutPrinter a
  => (Lazy.Value a -> Doc ann)
  -> (Either (Maybe (Opening Resolved)) (Maybe (Lazy.Value a)) -> Either (Maybe (Deadline Resolved)) (Lazy.Value a) -> [Doc ann])
  -> (Either (Maybe (Deadline Resolved)) (Lazy.Value a) -> Doc ann)
  -> Either RExpr (Lazy.Value a)
  -> Either RExpr (Lazy.Value a)
  -> Doc ann
printEnded _ _ _ (Left _) (Left whole) = printWithLayout whole
printEnded styled window dayLeft part closings = align $ vcatHard $
  headings
    <> [ indent (if length headings > 1 then 4 else 2) (either printWithLayout styled part) ]
    <> [ d | alone, e <- endings, d <- endingFollows e ]
  where
    endings = viewEndings closings
    -- further right than what stands under an ending line
    headings = concatMap (printEnding (not alone) styled window dayLeft) endings
    -- what follows the only line stands in line with it
    alone = length endings == 1

-- | The lines that can end a part, each as text of its own.
endingTexts :: LayoutPrinter a => Either RExpr (Lazy.Value a) -> [Text]
endingTexts = map (docText . vsep . printEnding True printWithLayout residualWindow lastDayLeft) . viewEndings

endingFollows :: EndingView a -> [Doc ann]
endingFollows e = [ "HENCE" <+> align (parensIfNeeded f) | Just f <- [next], not (isFulfilled f) ]
  where
    next = case e of
      AsWritten _            -> Nothing
      WaitsForAct _ n        -> n
      WaitsForNotice _ _ _ n -> n
      Counts _ _ n           -> n
    isFulfilled = \ case { App _ n [] -> prettyLayout n == "FULFILLED"; _ -> False }

-- | One ending line, with what follows it if that is asked for.
printEnding
  :: LayoutPrinter a
  => Bool
  -> (Lazy.Value a -> Doc ann)
  -> (Either (Maybe (Opening Resolved)) (Maybe (Lazy.Value a)) -> Either (Maybe (Deadline Resolved)) (Lazy.Value a) -> [Doc ann])
  -> (Either (Maybe (Deadline Resolved)) (Lazy.Value a) -> Doc ann)
  -> EndingView a
  -> [Doc ann]
printEnding withNext styled window dayLeft ending = heading <> (if withNext then indent 2 <$> endingFollows ending else [])
  where
    heading = case ending of
      AsWritten e -> [printWithLayout e]
      WaitsForAct v _ -> ["UNTIL" <+> act v]
      WaitsForNotice v day back _ ->
        ("EXPIRES" <+> written day) : indent 2 ("WHEN" <+> act v) : [ indent 2 ("UNLESS" <+> actOf d) | Just d <- [back] ]
      Counts v back _ ->
        ("EXPIRES" <+> (case v of { Lazy.ValObligation _ _ _ _ due _ _ -> dayLeft due; _ -> mempty })) : [ indent 2 ("UNLESS" <+> canStill w) | Just w <- [back] ]
    canStill = \ case
      CanWithdraw v   -> act v
      NotStartedYet d -> actOf d
    act = \ case
      Lazy.ValObligation _ p a o t _ _ -> hsep (party p : "DOES" : what a <> window o t)
      v -> styled v
    actOf d = case d.subject of
      Party _ p -> hsep (named (prettyLayout p) (printWithLayout p) : "DOES" : what d.action <> windowClauses d.opens d.due)
      _         -> printWithLayout d
    party = either (\ e -> named (prettyLayout e) (printWithLayout e)) (\ v -> named (prettyLayout v) (printWithLayout v))
    named text doc
      | text `elem` ["ANY PARTY", "`ANY PARTY`"] = "ANY PARTY"
      | otherwise = "PARTY" <+> doc
    what a = printActionPattern a.action : [ "PROVIDED" <+> parensIfNeeded g | Just g <- [a.provided] ]
    written = \ case
      MkDeadline _ _ (Just (AnchorAt _ day)) -> "ON" <+> parensIfNeeded day
      MkDeadline _ len _                     -> "AFTER" <+> parensIfNeeded len
      MkBefore _ day                         -> "ON" <+> parensIfNeeded day

-- | The last day of a running count, as the time that is left.
lastDayLeft :: LayoutPrinter v => Either (Maybe (Deadline Resolved)) v -> Doc ann
lastDayLeft = \ case
  Right n -> "AFTER" <+> parensIfNeeded n
  Left (Just (MkDeadline _ _ (Just (AnchorAt _ day)))) -> "ON" <+> parensIfNeeded day
  Left (Just (MkDeadline _ len _)) -> "AFTER" <+> parensIfNeeded len
  Left _ -> mempty

-- | @PARTY p MUST … WITHIN … ONCE ALL HAVE HENCE … LEST …@ — the source form
-- of a deonton, shared by the 'Regulative' expression printer and by the
-- run-time value of an armed-but-unrun @EVERY@ ('L4.Evaluate.ValueLazy.ValQuantified'),
-- so a quantified residual prints back in the source form. Not byte-for-byte
-- what the drafter wrote — this is the layout printer, not the exact printer,
-- so @WHO elem t tenants@ comes back as @WHO (elem OF t, tenants)@.
instance LayoutPrinterWithName n => LayoutPrinter (Deonton n) where
  printWithLayout (MkDeonton _ s a o t u j f l) = prettyObligation (printWithLayout s) a (windowClauses o t <> foldMap (\ x -> [printWithLayout x]) u) j f l

-- | An ending line. What follows it is on the same line, so it is bracketed.
instance LayoutPrinterWithName n => LayoutPrinter (Ending n) where
  printWithLayout = \ case
    EndsUpon _ acts next ->
      hsep $ [ "UNTIL", hsep (punctuate " OR" (map printWithLayout acts)) ] <> hence next
    EndsOnDay _ day notice back next ->
      hsep $ [ "EXPIRES", case day of { OnDay _ e -> "ON" <+> parensIfNeeded e; AfterLength _ e -> "AFTER" <+> parensIfNeeded e } ]
        <> foldMap (\ a -> [ "WHEN", printWithLayout a ]) notice
        <> foldMap (\ a -> [ "UNLESS", printWithLayout a ]) back
        <> hence next
    where hence = foldMap (\ e -> [ "HENCE", parensIfNeeded e ])

instance LayoutPrinterWithName n => LayoutPrinter (EndingAct n) where
  printWithLayout (MkEndingAct _ who a o t) = hsep $
    [ case who of { OneParty _ e -> "PARTY" <+> parensIfNeeded e; AnyParty _ -> "ANY PARTY" }
    , "DOES", printActionPattern a.action ]
      <> foldMap (\ g -> [ "PROVIDED", parensIfNeeded g ]) a.provided
      <> windowClauses o t

-- | @ONCE ALL HAVE [WITHIN d]@ (the barrier) / @UPON EACH [WITHIN d]@ (the
-- fork). R-Q1 RULED 2026-09-07.
instance LayoutPrinterWithName n => LayoutPrinter (Join n) where
  printWithLayout = \ case
    JoinOnce _ th due  -> hsep $ [ "ONCE", printWithLayout th ] <> foldMap (\ d -> [closingClause d]) due
    JoinUpon _ ue due  -> hsep $ [ printWithLayout ue ] <> foldMap (\ d -> [closingClause d]) due

instance LayoutPrinter (Threshold n) where
  printWithLayout = \ case
    AllHave _ -> "ALL HAVE"

-- | @d [OF anchor]@ — the BODY of a @WITHIN@ in either position, or the
-- date of a @BEFORE@; the keyword is printed by 'closingClause', which is
-- what every source printer goes through.
--
-- Two renderings, so that the deadline prints byte-for-byte as the bare
-- expression did in each of its two uses. 'parensIfNeeded' brackets the
-- duration exactly as it bracketed the bare expression, which also keeps an
-- applied duration re-parseable: in the WITHIN slot @OF@ introduces the
-- anchor, so @(f OF x) OF THE JOIN@ is what 'L4.Parser.deadline' wants.
-- 'printWithLayout' — what the service's residual string calls directly —
-- leaves the duration unbracketed, as @prettyLayout@ of the bare expression
-- was. The state graph's @labelDeadline@ goes through 'parensIfNeeded'
-- ('L4.StateGraph.edgeText'): its label is the source form, and an applied
-- duration is only that when bracketed. A @BEFORE@ renders as its date alone
-- here: both callers print the keyword themselves
-- ('L4.StateGraph.extractDeonton', 'serializeDue').
instance LayoutPrinterWithName n => LayoutPrinter (Deadline n) where
  printWithLayout = \ case
    MkDeadline _ d ma -> hsep $ [ printWithLayout d ] <> anchorDoc ma
    MkBefore _ e      -> printWithLayout e
  parensIfNeeded = \ case
    MkDeadline _ d ma -> hsep $ [ parensIfNeeded d ]  <> anchorDoc ma
    MkBefore _ e      -> parensIfNeeded e

-- | @d [OF anchor]@ — the body of an @AFTER@, keyword-less like the
-- 'Deadline' instance and for the same two callers.
instance LayoutPrinterWithName n => LayoutPrinter (Opening n) where
  printWithLayout (MkOpening _ d ma) = hsep $ [ printWithLayout d ] <> anchorDoc ma
  parensIfNeeded  (MkOpening _ d ma) = hsep $ [ parensIfNeeded d ]  <> anchorDoc ma

anchorDoc :: LayoutPrinterWithName n => Maybe (Anchor n) -> [Doc ann]
anchorDoc = foldMap (\ a -> [ "OF", printWithLayout a ])

-- | The anchor's words (R-Q7B), or the expression (R-Q7C) bracketed like any
-- other clause body. 'L4.TypeCheck.anchorWords' is the diagnostics' copy.
instance LayoutPrinterWithName n => LayoutPrinter (Anchor n) where
  printWithLayout = \ case
    AnchorJoin _     -> "THE JOIN"
    AnchorDeadline _ -> "THE DEADLINE"
    AnchorArming _   -> "THE ARMING"
    -- a lifecycle VALUE as the whole anchor keeps its brackets: bare, it
    -- would re-parse as the noun anchor above — the same instant, but a
    -- different tree, and the printer's round trip should not move the AST
    AnchorAt _ e@Lifecycle{} -> surround (printWithLayout e) "(" ")"
    AnchorAt _ e     -> parensIfNeeded e

instance LayoutPrinter UponEach where
  printWithLayout (MkUponEach _) = uponEachWords

-- | The fork's words, in ONE place on the printer side (the parser's twin is
-- 'L4.Parser.uponEach'; the diagnostics read this one, via
-- 'L4.TypeCheck.forkWordsText'). R-Q1 RULED 2026-09-07 in favour of
-- @UPON EACH@, with Meng's note that changing it later is cheap: this
-- definition, its parser twin, and the goldens that quote the diagnostic.
uponEachWords :: Doc ann
uponEachWords = "UPON EACH"

-- | The subject of a deonton: @PARTY p@, or
-- @EVERY [Cast] v [IN roll] [WHO filter]@ (EVERY-EACH-QUANTIFIER-SPEC §2.4;
-- the @IN@ roll §11.0.2, 2026-09-08). The roll and the filter are both
-- bracketed like a WITHIN\/HENCE\/LEST body: an open-tailed expression
-- (@tenantsOf building@, @member_of tenants@) would otherwise swallow the
-- @WHO@ or the modal that follows it.
instance LayoutPrinterWithName n => LayoutPrinter (Subject n) where
  printWithLayout = \ case
    Party _ p -> "PARTY" <+> printWithLayout p
    Every _ mCast v mRoll mFilter -> hsep $
      [ "EVERY" ]
      <> foldMap (\ c -> [printWithLayout c]) mCast
      <> [ printWithLayout v ]
      <> foldMap (\ r -> [ "IN", parensIfNeeded r ]) mRoll
      <> foldMap (\ f -> case f of
                    Who _ e   -> [ "WHO", parensIfNeeded e ]
                    Whose _ e -> [ "WHOSE", parensIfNeeded e ]) mFilter

-- | @WITHIN@/@HENCE@/@LEST@ bodies are bracketed via 'parensIfNeeded'.
--
-- A nested obligation in a HENCE slot has no closing token. The parser places
-- a later HENCE/LEST by the column of each open rule's clauses
-- ('L4.Parser.obligation', smucclaw/l4-ide#1068), but on ONE line every later
-- HENCE/LEST belongs to the rule on that line, and 'prettyObligation' prints a
-- rule on one line whenever it fits: @HENCE PARTY Bob MUST deliver WITHIN 10
-- LEST …@ on one line gives the outer LEST to Bob. The brackets
-- (@HENCE (PARTY Bob MUST deliver WITHIN 10)@) make the printed reading
-- independent of where the printer breaks lines. Atoms — @FULFILLED@, a
-- deadline literal — are left bare by 'parensIfNeeded'.
mprint :: (Foldable t, LayoutPrinter a) => Doc ann -> t a -> [Doc ann]
mprint kw = foldMap \x -> [kw <+> parensIfNeeded x]

instance LayoutPrinterWithName n => LayoutPrinter (RAction n) where
  printWithLayout MkAction {modal, action, provided} = hsep $
    [ printDeonticModal modal, printActionPattern action
    ]
    <> mprint "PROVIDED" provided

-- | Print a regulative ACTION pattern (§6 of
-- @specs\/todo\/PATTERN-REFERENCE-RULE-SPEC.md@).
--
-- The one thing this does differently from the generic 'Pattern' printer is
-- 'PatExpr': in an action, a pinned value is written without @EXACTLY@ (a bare
-- name refers, R1; a parenthesised expression is an expression, R2), and the
-- keyword is deprecated, so printing it would re-emit a form the checker warns
-- about.
--
-- __Why this is not simply the 'Pattern' instance.__ R6 was decided
-- DEONTIC-ONLY: in a @CONSIDER … WHEN@ a bare name still BINDS, so printing a
-- @CONSIDER@'s @PatExpr (Var n)@ as a bare @n@ would silently turn an equality
-- test into a wildcard — a printer that changes meaning, which is precisely
-- the class of bug the round-trip and evaluation-differential checks exist to
-- catch. So the deontic call site gets its own printer and the generic
-- instance keeps @EXACTLY@.
--
-- __What it may NOT drop.__ Dropping the keyword is only meaning-preserving
-- where R1 would read the bare text back as the same thing, and for a bare
-- NAME that depends on scope the printer cannot see: a name that also names a
-- data constructor reads back as the constructor pattern, while the pinned
-- expression was the value (the 2026-09-16 review measured a module where
-- @paint (EXACTLY red)@ printed as @paint red@ and changed which colour
-- discharged the obligation). So the printer keeps @EXACTLY@ for exactly those
-- pinned patterns whose source WROTE it, read back off the concrete syntax
-- with 'exactlyKeywordRange'.
--
-- That test is the right one rather than a conservative guess, because the two
-- kinds of 'PatExpr' have different provenance and different guarantees:
--
--   * one the CHECKER synthesised for a bare name (R1) carries no keyword, and
--     the name it holds is one R1 already resolved to a non-constructor — so
--     printing it bare reads back as that same reference;
--   * one an AUTHOR wrote carries the keyword, and printing the keyword back
--     preserves the text they wrote and the meaning it had.
--
-- After the corpus sweep the second kind is rare (the keyword is deprecated),
-- so residuals print in the new spelling, which is what §6 asked for.
printActionPattern :: LayoutPrinterWithName a => Pattern a -> Doc ann
printActionPattern = \ case
  PatExpr ann e          -> printPinned ann e
  PatApp _ n pats@(_:_)  -> printWithLayout n <> space <> hsep (fmap actionArgParens pats)
  PatCons _ h t          -> actionArgParens h <+> "FOLLOWED BY" <+> actionArgParens t
  p                      -> printWithLayout p
  where
    actionArgParens p = case p of
      PatVar{}         -> printActionPattern p
      PatLit{}         -> printActionPattern p
      PatApp _ _ []    -> printActionPattern p
      PatExpr ann e    -> printPinned ann e
      _                -> surround (printActionPattern p) "(" ")"

    -- A pinned name or literal is an atom and needs no brackets; anything
    -- else is a parenthesised expression whether it stands alone or fills an
    -- argument slot. A pattern whose source said EXACTLY keeps saying it.
    printPinned ann e
      | isJust (exactlyKeywordRange ann) = surround ("EXACTLY" <+> pinnedNeedsParens e) "(" ")"
      | otherwise                        = pinnedNeedsParens e

    pinnedNeedsParens e = case e of
      Var _ n    -> printSourceName n
      App _ n [] -> printSourceName n
      Lit _ l    -> printWithLayout l
      _          -> surround (printWithLayout e) "(" ")"

-- | Print deontic modal keyword
printDeonticModal :: DeonticModal -> Doc ann
printDeonticModal = \case
  DMust -> "MUST"
  DMay -> "MAY"
  DMustNot -> "MUST NOT"
  DDo -> "DO"

instance LayoutPrinterWithName a => LayoutPrinter (NamedExpr a) where
  printWithLayout = \ case
    MkNamedExpr _ name e ->
      printWithLayout name <+> "IS" <+> printWithLayout e

-- | One argument of a @WITH@ list that shares a line with the others
-- ('printWithLayout' of an 'AppNamed'): the value is bracketed when its own
-- rendering is open-tailed ('parensIfOpenTailed').
printNamedArgument :: LayoutPrinterWithName a => NamedExpr a -> Doc ann
printNamedArgument = \ case
  MkNamedExpr _ name e ->
    printWithLayout name <+> "IS" <+> parensIfOpenTailed e

-- | The one argument of a list of one; the first argument says whether the
-- list is a @BUT WITH@'s. It is printed bare, except where its text would end
-- in a field list that has to be bracketed inside this one
-- ('fieldListNeedingBrackets'): the checker would refuse the bare form when the
-- printed module is read back.
printOnlyArgument :: LayoutPrinterWithName a => Bool -> NamedExpr a -> Doc ann
printOnlyArgument inUpdate = \ case
  arg@(MkNamedExpr _ name e)
    | isJust (trailingExpr (const False) (fieldListNeedingBrackets inUpdate severalWritten) e) ->
        printWithLayout name <+> "IS" <+> surround (printWithLayout e) "(" ")"
    | otherwise -> printWithLayout arg
 where
  -- Several arguments print with commas between them.
  severalWritten nes = length (filter (not . isDefaultFill) nes) > 1

-- | Print a LocalDecl in LET context (without DECIDE keyword and without type signature)
-- Uses "BE" as the binding keyword in honour of The Beatles' "Let It Be"
printLetBinding :: LayoutPrinterWithName a => LocalDecl a -> Doc ann
printLetBinding = \ case
  LocalDecide _ (MkDecide dann _tySig appForm expr) ->
    let binding = Prettyprinter.group $ printWithLayout appForm <+> "BE" <+> Prettyprinter.align (printWithLayout expr)
    in case Optics.view annEndsBecause dann of
      -- The one annotation a LET binding keeps: a printed module must not
      -- drop a reason its author wrote (see the 'Decide' instance).
      Just eb -> vcatHard [endsBecauseLine eb, binding]
      Nothing -> binding
  LocalAssume _ t -> printWithLayout t

instance LayoutPrinterWithName a => LayoutPrinter (LocalDecl a) where
  printWithLayout = \ case
    LocalDecide _ t -> printWithLayout t
    LocalAssume _ t -> printWithLayout t

instance LayoutPrinter Lit where
  printWithLayout = \ case
    -- exact, not through Double: a re-printed module must be the same program
    NumericLit _ t -> pretty (prettyRatioExact t)
    StringLit _ t -> surround (pretty $ escapeSourceStringLiteral t) "\"" "\""

instance LayoutPrinterWithName a => LayoutPrinter (BranchLhs a) where
  printWithLayout = \ case
    (When _ pat) -> "WHEN" <+> printWithLayout pat <+> "THEN"
    (Otherwise _) -> "OTHERWISE"

instance LayoutPrinterWithName a => LayoutPrinter (Branch a) where
  printWithLayout (MkBranch _ c e) = printWithLayout c <+> printWithLayout e

instance LayoutPrinterWithName a => LayoutPrinter (Pattern a) where
  printWithLayout = \ case
    PatVar _ n -> printWithLayout n
    -- `hsep`, not `vsep`: under the Unbounded layout `vsep` always breaks, and
    -- a constructor pattern's arguments then land at the enclosing nesting
    -- level — to the left of the column 'L4.Parser.indentedPattern' demands.
    -- Pattern arguments are juxtaposed atoms; one line is always well-formed.
    --
    -- `parensIfNeeded` on the arguments: constructor application in a pattern
    -- is juxtaposition, so `PAIR (PAIR a b) (PAIR c d)` flattened to
    -- `PAIR PAIR a b PAIR c d` still parses — as a six-argument application of
    -- PAIR, which then fails arity checking. The corpus writes the brackets.
    PatApp _ n pats -> printWithLayout n <> case pats of
      [] -> mempty
      pats'@(_:_) -> space <> hsep (fmap parensIfNeeded pats')
    PatCons _ patHead patTail -> parensIfNeeded patHead <+> "FOLLOWED BY" <+> parensIfNeeded patTail
    PatExpr _ expr -> "EXACTLY" <+> printWithLayout expr
    PatLit _ lit -> printWithLayout lit

  parensIfNeeded :: LayoutPrinterWithName a => Pattern a -> Doc ann
  parensIfNeeded p = case p of
    PatVar{}      -> printWithLayout p
    PatLit{}      -> printWithLayout p
    PatApp _ _ [] -> printWithLayout p
    _             -> surround (printWithLayout p) "(" ")"

instance LayoutPrinter Nlg where
  printWithLayout = \ case
    MkInvalidNlg _ -> "Invalid Nlg"
    MkParsedNlg _ _ frags -> prettyNlgs frags
    MkResolvedNlg _ _ frags -> prettyNlgs frags
    where
      prettyNlgs [] = mempty
      prettyNlgs [x@MkNlgRef{}] = printWithLayout x
      prettyNlgs (x@MkNlgRef{}:xs) = printWithLayout x <+> prettyNlgs xs
      prettyNlgs (x:xs) = printWithLayout x <> prettyNlgs xs

instance LayoutPrinter Desc where
  printWithLayout = \ case
    MkDesc _ann n -> pretty n

-- | Re-emit the @\@nlg@ annotation carried by a name, in the bare inline form.
--
-- Measured 2026-09-19: an @\@nlg@ annotation attaches to a 'Name' node and to
-- nothing else. That includes a trailing annotation which reads as though it
-- sat on an expression — in @ok\/nlg_decide2.l4@ the @\@nlg Expression@ under
-- @(a PLUS c)@ lands on the USE occurrence of @c@, not on the 'Expr'. So the
-- name printer is the one hook that recovers all of them, and until it existed
-- 'prettyLayout' dropped every annotation in the corpus (smucclaw\/l4-ide#966).
--
-- __The bracket form, not the @\@nlg@ herald, and that is forced.__ A heralded
-- line annotation runs to the end of the line, so emitting one for a name in
-- the middle of @DECIDE foo a b c IS@ would swallow the rest of the line, @IS@
-- included, and the result would not re-parse. The bracket form is
-- self-delimiting and therefore composes wherever a name is printed. Checked
-- against the parser in every position a name occurs: appform head, appform
-- parameter, GIVEN parameter, a type name, a record field, an enum constructor,
-- and a use occurrence inside a body.
--
-- __Not on a type name, and that exclusion is load-bearing.__ A 'Type'' is
-- printed in places that are not source — an evaluation result, a diagnostic,
-- an LSP hover — so an annotation re-emitted there is noise rather than
-- fidelity. @ok\/nlg-percent.l4@ made the point concretely: its @#CHECK@
-- answered @BOOLEAN [5% with %amount%]@, because the annotation the author
-- wrote above the @DECIDE@ had attached to the @GIVETH@ type. Which is the
-- second reason for the exclusion — measured 2026-09-19, an annotation that
-- reaches a type name is essentially always that misplacement (11 of 116
-- across ten sampled files; @prelude.l4@ has 0 of 67), so what is suppressed
-- here is an annotation that renders nowhere anyway.
--
-- __What it still cannot carry is a language tag.__ @\@nlg:he@ has no bracket
-- spelling, so a tagged annotation prints here without its tag. That is a
-- narrowing of this fix rather than a regression it introduces — the whole
-- annotation was dropped before — and it is what the multiplicity work has to
-- close, because that is the point at which a tag starts carrying meaning.
inlineNlgOf :: Name -> Doc ann
inlineNlgOf n = case Optics.view (annoOf Optics.% annNlg) n of
  Nothing  -> mempty
  Just nlg -> space <> brackets (printInlineNlg nlg)

-- | An annotation rendered for the bracket form.
--
-- Deliberately not 'LayoutPrinter' 'Nlg', which is the hover\/diagnostic
-- rendering: that one separates a reference fragment from its neighbour with
-- @\<+\>@, and since whitespace between words is ALREADY its own text
-- fragment, doing so here would add a space on every round trip — @%b%\'s@
-- would print as @%b% \'s@, which re-parses into different fragments. A stray
-- space is cosmetic in a hover and a defect in printed source.
printInlineNlg :: Nlg -> Doc ann
printInlineNlg = \ case
  -- An invalid annotation has no text to re-emit. 'LayoutPrinter' 'Nlg' prints
  -- the placeholder @Invalid Nlg@, which is the right thing in a hover and the
  -- wrong thing here, where it would land in the file as prose.
  MkInvalidNlg _        -> mempty
  MkParsedNlg _ _ frags   -> foldMap inlineNlgFragment frags
  MkResolvedNlg _ _ frags -> foldMap inlineNlgFragment frags

inlineNlgFragment :: (LayoutPrinter a, HasName a) => NlgFragment a -> Doc ann
inlineNlgFragment = \ case
  MkNlgText _ t -> pretty (escapeInlineNlgText t)
  -- Bare on purpose: going through 'LayoutPrinter' 'Name' would recurse into
  -- this name\'s own annotation if it ever carried one.
  MkNlgRef  _ n -> "%" <> bareName n <> "%"

-- | A name with nothing attached — no @\@nlg@, just the identifier.
--
-- Still goes through 'LayoutPrinter' 'RawName', which is where the mixfix
-- canonical-name repair lives, so this suppresses the annotation and nothing
-- else.
bareName :: (LayoutPrinter a, HasName a) => a -> Doc ann
bareName = printWithLayout . rawName . getName

-- | Escape a close bracket, so a LINE-form annotation survives being re-emitted
-- in the bracket form.
--
-- Fragment text is stored VERBATIM — @\\%@ and @\\]@ reach the AST still
-- escaped, so that exactprint can re-emit them byte for byte — so this steps
-- OVER an existing escape pair rather than re-escaping its backslash.
--
-- Only @]@ needs it, and the asymmetry is the point. A line annotation runs to
-- end of line and can therefore contain a bare @]@ (measured: @\@nlg see note
-- [3] here@ stores @]@ as a fragment of its own), which in the bracket form
-- would end the annotation early and leave the rest of the line as stray
-- source. @[@ is ordinary text in BOTH forms, and @\\[@ is not an escape
-- 'L4.Nlg.unescapeNlgText' honours, so escaping it would change what the
-- annotation says rather than protect it.
escapeInlineNlgText :: Text -> Text
escapeInlineNlgText = Text.pack . go . Text.unpack
 where
  go :: String -> String
  go = \ case
    []             -> []
    -- A LONE TRAILING BACKSLASH, which is the case that got away. A line
    -- annotation may end in one — @\@nlg a discount of 50\\@ sits in
    -- @ok\/nlg-percent.l4@ precisely to pin that a backslash which cannot
    -- begin an escape is ordinary text. Copied through unchanged it lands
    -- immediately before the @]@ this printer appends and escapes IT, so the
    -- annotation never closes: the printed module swallowed the next five
    -- lines into one annotation and stopped parsing. Doubling it decodes back
    -- to the single backslash the author wrote.
    --
    -- Found by the corpus-wide round-trip suite, not by the unit tests, which
    -- had the bare-@]@ case and not this one.
    ['\\']         -> "\\\\"
    '\\' : c : cs  -> '\\' : c : go cs
    ']'  : cs      -> '\\' : ']' : go cs
    c    : cs      -> c : go cs

instance LayoutPrinterWithName a => LayoutPrinter (NlgFragment a) where
  printWithLayout = \ case
    MkNlgText _ t -> pretty t
    MkNlgRef  _ n -> "%" <> printWithLayout n <> "%"

instance (LayoutPrinter a, LayoutPrinter b) => LayoutPrinter (Either a b) where
  printWithLayout = either printWithLayout printWithLayout

-- The name-bearing arms print BARE names. A value is a RESULT, not source:
-- @#EVAL foo@ answering @foo [the foo]@ would be handing the reader an
-- authoring annotation where it asked for an answer. Same reason as the
-- 'Type'' instance above; see 'inlineNlgOf'. (Those fields are 'Resolved'
-- whatever @a@ is — @a@ is the recursive payload — so this needs no extra
-- constraint.)
instance LayoutPrinter a => LayoutPrinter (Lazy.Value a) where
  printWithLayout = \ case
    Lazy.ValNumber i               -> pretty (prettyRatio i)
    Lazy.ValString t               -> surround (pretty $ escapeStringLiteral t) "\"" "\""
    Lazy.ValDate day               ->
      let (y, m, d) = toGregorian day
      in "DATE OF" <+> hsep [pretty d <> ",", pretty m <> ",", pretty y]
    Lazy.ValTime tod               ->
      let h = todHour tod; mi = todMin tod; s = todSec tod
      in "TIME OF" <+> hsep [pretty h <> ",", pretty mi <> ",", pretty (realToFrac s :: Double)]
    Lazy.ValDateTime utc tzName    ->
      pretty (formatDateTimeIso utc tzName)
    Lazy.ValNil                    -> "EMPTY"
    Lazy.ValCons v1 v2             -> "(" <> printWithLayout v1 <> " FOLLOWED BY " <> printWithLayout v2 <> ")" -- TODO: parens
    Lazy.ValClosure{}              -> "<function>"
    Lazy.ValConnective{}           -> "<function>"
    Lazy.ValNullaryBuiltinFun{}    -> "<builtin-function>"
    Lazy.ValUnaryBuiltinFun{}      -> "<builtin-function>"
    Lazy.ValBinaryBuiltinFun{}     -> "<function>"
    Lazy.ValTernaryBuiltinFun{}    -> "<builtin-function>"
    Lazy.ValPartialTernary{}       -> "<partial-function>"
    Lazy.ValPartialTernary2{}      -> "<partial-function>"
    Lazy.ValAssumed r _            -> bareName r
    Lazy.ValTerm t                 -> printWithLayout t
    Lazy.ValUnappliedConstructor r -> bareName r
    Lazy.ValConstructor r vs       -> bareName r <> case vs of
      [] -> mempty
      vals@(_:_) -> space <> "OF" <+> hsep (punctuate comma (fmap parensIfNeeded vals))
    Lazy.ValEnvironment _env       -> "<environment>"
    Lazy.ValBreached reason        -> vcat
      [ breachedHeader reason
      , indent 2 $ printWithLayout reason
      ]
    Lazy.ValObligation _env p a o t f l ->
      -- A run-time obligation always binds one party (phase 1: an EVERY
      -- never reaches the machine), so there is no join line to print.
      prettyObligation ("PARTY" <+> printWithLayout p) a (residualWindow o t) noJoin (Just f) l
    Lazy.ValROp _env ValRUntil l r -> printEnded printWithLayout residualWindow lastDayLeft l r
    Lazy.ValROp _env op l r ->
      printRJoin printWithLayout op l r
    Lazy.ValHeld answer _          -> printWithLayout answer
    Lazy.ValGroup shown _          -> printWithLayout shown
    -- An armed-but-unrun EVERY prints back as the source form: it has not met
    -- an event stream yet, so its cast has not been drawn (see 'ValQuantified').
    Lazy.ValQuantified _env d -> printWithLayout d
  parensIfNeeded :: Lazy.Value a -> Doc ann
  parensIfNeeded v = case v of
    Lazy.ValNumber{}               -> printWithLayout v
    Lazy.ValString{}               -> printWithLayout v
    Lazy.ValDate{}                 -> printWithLayout v
    Lazy.ValTime{}                 -> printWithLayout v
    Lazy.ValDateTime{}             -> printWithLayout v
    Lazy.ValNil                    -> "EMPTY"
    Lazy.ValClosure{}              -> printWithLayout v
    Lazy.ValConnective{}           -> printWithLayout v
    Lazy.ValUnappliedConstructor{} -> printWithLayout v
    Lazy.ValAssumed{}              -> printWithLayout v
    Lazy.ValConstructor r []       -> bareName r
    _ -> surround (printWithLayout v) "(" ")"

-- | A term (UNKNOWN-EVALUATION-SPEC §4.2) as L4 source over the inputs it
-- reads, so that it can be read, and pasted back, as a rule: @x AND (NOT y)@,
-- @(n PLUS 1) GREATER THAN 3@, @d's age@. Every compound operand is
-- bracketed, whatever the operator's precedence, so that the text reads one
-- way only. Names print bare, as in a value.
instance LayoutPrinter Lazy.Term where
  printWithLayout = \ case
    Lazy.TInput r _     -> bareName r
    Lazy.TNumber q      -> pretty (prettyRatio q)
    Lazy.TString s      -> surround (pretty $ escapeStringLiteral s) "\"" "\""
    Lazy.TDate day      -> printWithLayout (Lazy.ValDate day :: Lazy.Value Lazy.NF)
    Lazy.TTime tod      -> printWithLayout (Lazy.ValTime tod :: Lazy.Value Lazy.NF)
    Lazy.TDateTime u tz -> printWithLayout (Lazy.ValDateTime u tz :: Lazy.Value Lazy.NF)
    Lazy.TNil           -> "EMPTY"
    t@(Lazy.TCons a rest) -> case termList t of
      Just ts -> "LIST" <+> hsep (punctuate comma (map termOperand ts))
      Nothing -> termOperand a <+> "FOLLOWED BY" <+> termOperand rest
    Lazy.TCon c []      -> bareName c
    Lazy.TCon c ts      -> bareName c <+> "OF" <+> hsep (punctuate comma (map termOperand ts))
    Lazy.TField b f _   -> termOperand b <> "'s" <+> bareName f
    Lazy.TCall f ts     -> hsep (termOperand f : map termOperand ts)
    Lazy.TBin op a b    -> termOperand a <+> printWithLayout op <+> termOperand b
    Lazy.TNot a         -> "NOT" <+> termOperand a
    Lazy.TConn c a b    -> termOperand a <+> connectiveKeyword c <+> termOperand b
    where
      termList = \ case
        Lazy.TNil         -> Just []
        Lazy.TCons a rest -> (a :) <$> termList rest
        _                 -> Nothing
      connectiveKeyword = \ case
        Lazy.ConnAnd     -> "AND"
        Lazy.ConnOr      -> "OR"
        Lazy.ConnImplies -> "IMPLIES"
        Lazy.ConnNot     -> "NOT"

-- | A name an undetermined result waits on, for a JSON @needs@ list, spelled
-- as L4 source and so as the message lists it: an input's name, quoted when
-- it has to be (@`has criminal record`@), or the path to a field of one
-- (@`the applicant`'s `age in years`@); any other term likewise. Unquoted,
-- a path with spaces could not be split back into its parts.
termNeedText :: Lazy.Term -> Text
termNeedText = \ case
  Lazy.TInput r _ -> prettyLayout r
  t               -> prettyLayout t

-- | A term in an operand position: bracketed unless it is a name, a literal
-- or a nullary constructor.
termOperand :: Lazy.Term -> Doc ann
termOperand t = case t of
  Lazy.TInput{}    -> printWithLayout t
  Lazy.TNumber{}   -> printWithLayout t
  Lazy.TString{}   -> printWithLayout t
  Lazy.TNil        -> printWithLayout t
  Lazy.TCon _ []   -> printWithLayout t
  Lazy.TField{}    -> printWithLayout t
  _                -> surround (printWithLayout t) "(" ")"

-- | Pretty-print an 'NF' value, using named fields (WITH / IS syntax) for
-- constructors whose field names are provided in the map.
prettyNFWithConstructorFields :: ConstructorFieldNames -> Lazy.NF -> Doc ann
prettyNFWithConstructorFields fields = goNF
  where
    goNF :: Lazy.NF -> Doc ann
    goNF (Lazy.MkNF v)  = goVal v
    goNF Lazy.Omitted    = "…"

    goVal :: Lazy.Value Lazy.NF -> Doc ann
    goVal = \case
      Lazy.ValConstructor r vs
        | Just names <- Map.lookup (getUnique r) fields
        , length names == length vs
        , not (null vs)
        -> printWithLayout r <+> "WITH"
           <+> hsep (punctuate comma (zipWith fieldPair names vs))
      -- For everything else, delegate to the standard LayoutPrinter,
      -- but recurse into nested NF values with field-name awareness.
      Lazy.ValCons hd tl ->
        "LIST" <+> goList hd tl
      Lazy.ValConstructor r vs -> printWithLayout r <> case vs of
        [] -> mempty
        vals@(_:_) -> space <> "OF" <+> hsep (punctuate comma (fmap goNFParens vals))
      other -> printWithLayout other

    fieldPair :: Text -> Lazy.NF -> Doc ann
    fieldPair name val = pretty (quoteIfNeeded name) <+> "IS" <+> goNF val

    goList :: Lazy.NF -> Lazy.NF -> Doc ann
    goList v1 (Lazy.MkNF Lazy.ValNil)        = goNF v1
    goList v1 (Lazy.MkNF (Lazy.ValCons v2 v3)) = goNF v1 <> comma <+> goList v2 v3
    goList Lazy.Omitted Lazy.Omitted         = "..."
    goList v1 Lazy.Omitted                   = goNF v1 <> comma <+> "..."
    goList v1 v                              = goNF v1 <> comma <+> goNF v

    goNFParens :: Lazy.NF -> Doc ann
    goNFParens nf = case nf of
      Lazy.MkNF v -> goValParens v
      Lazy.Omitted -> "…"

    goValParens :: Lazy.Value Lazy.NF -> Doc ann
    goValParens v = case v of
      Lazy.ValNumber{}               -> goVal v
      Lazy.ValString{}               -> goVal v
      Lazy.ValDate{}                 -> goVal v
      Lazy.ValTime{}                 -> goVal v
      Lazy.ValDateTime{}             -> goVal v
      Lazy.ValNil                    -> "EMPTY"
      Lazy.ValClosure{}              -> goVal v
      Lazy.ValConnective{}           -> goVal v
      Lazy.ValUnappliedConstructor{} -> goVal v
      Lazy.ValAssumed{}              -> goVal v
      Lazy.ValConstructor _ []       -> goVal v
      _ -> surround (goVal v) "(" ")"

-- | Pretty-print an 'NF' to 'Text', using named fields when available.
prettyLayoutNF :: ConstructorFieldNames -> Lazy.NF -> Text
prettyLayoutNF fields nf = docText $ prettyNFWithConstructorFields fields nf

instance LayoutPrinter BinOp where
  printWithLayout = \ case
    BinOpPlus -> "PLUS"
    BinOpMinus -> "MINUS"
    BinOpTimes -> "TIMES"
    BinOpDividedBy -> "DIVIDED BY"
    BinOpModulo -> "MODULO"
    BinOpExponent -> "TO THE POWER OF"
    BinOpTrunc -> "TRUNC"
    BinOpCons -> "FOLLOWED BY"
    BinOpEquals -> "EQUALS"
    BinOpLeq -> "AT MOST"
    BinOpGeq -> "AT LEAST"
    BinOpLt -> "LESS THAN"
    BinOpGt -> "GREATER THAN"
    BinOpContains -> "CONTAINS"
    BinOpStartsWith -> "STARTSWITH"
    BinOpEndsWith -> "ENDSWITH"
    BinOpIndexOf -> "INDEXOF"
    BinOpSplit -> "SPLIT"
    BinOpCharAt -> "CHARAT"
    BinOpWhenLast -> "WHEN LAST"
    BinOpWhenNext -> "WHEN NEXT"
    BinOpValueAt -> "VALUE AT"
    BinOpDatetimeInTz -> "DATETIME_IN_TZ"
    BinOpDatetimeFromText -> "DATETIME_FROM_TEXT"

-- | A breach names every obligation that failed (R-T3, spec §6.1; per-entry
-- detail and no dedup RULED 2026-09-15), except that a lost @ROR@ names only
-- the operands that decide it (card S4, 2026-12-16). ONE failure prints
-- exactly as it always did. TWO OR MORE — both operands of a @RAND@ lost, or
-- of an @ROR@ lost at one instant, several members of a barrier, or
-- @BY LIST p, q@ — print one entry per failure, in
-- operand \/ roll order, each with its own action and deadline or its own
-- @BECAUSE@, so a reader can see the two ways.
--
-- Under a missed-deadline anchor the revealing event's three lines vouch for
-- the ANCHOR only — the event at that stamp surpassed that one deadline, or
-- broke that one prohibition — so the anchor prints first in the singleton's
-- own words, and the full list follows under @and the breach names, in
-- order@, a header that claims nothing about when each entry was revealed (a
-- barrier's later failures are revealed by later events; the pass of
-- 2026-09-15, round 2, found the earlier @revealed the breach of@ header
-- listing a deadline the event could not have passed). Under a declared
-- anchor there is no stamp to vouch for anything: @BREACH@ followed by one
-- @BY …@ line per entry.
instance LayoutPrinter a => LayoutPrinter (ReasonForBreach a) where
  printWithLayout = printBreachWith BreachStyle { instant = prettyRatio, declaredAt = False }

-- | How a breach's instants print.
data BreachStyle = BreachStyle
  { instant :: Rational -> Text
    -- ^ how an instant is written: 'prettyRatio' everywhere
    -- ('printWithLayout'), and the date renderer for a dated trace (Time
    -- Units U4, 'prettyDatedNF')
  , declaredAt :: Bool
    -- ^ whether a declared breach (@BREACH BY p BECAUSE r@) says when it took
    -- effect, @AT 30@. Only the text surfaces do ('prettyDatedNF',
    -- 'prettyNFText'); a missed deadline and a violation always say theirs
  }

-- | A breach's reason, its instants printed as the style says.
printBreachWith :: LayoutPrinter a => BreachStyle -> ReasonForBreach a -> Doc ann
printBreachWith style = \ case
    DeadlineMissed ev'party ev'action ev'time blame -> vcat $
      [ "party"
      , i2 $ printWithLayout ev'party
      , "who did action"
      , i2 $ printWithLayout ev'action
      , "at"
      , i2 $ pretty (inst ev'time)
      ]
      <> anchorLines blame.anchor
      <> together blame
      <> case blameList blame of
        _ :| [] -> []
        fs -> "and the breach names, in order" : map (i2 . printFailure style "") (NE.toList fs)
      where
        i2 = indent 2
        -- the singleton's six lines for a missed deadline; an anchor that is
        -- a declared breach under a missed-deadline stamp is not built by any
        -- constructor site (spec §6.1.1) but prints rather than crashes
        anchorLines = \ case
          -- a broken prohibition is a violation at the instant of the act
          -- that broke it, not a deadline that nobody met
          MissedDeadline p action deadline _ | isProhibition action ->
            [ "violated the prohibition binding party"
            , i2 $ printWithLayout p
            , "who must not do the action"
            , i2 $ printProhibited action
            , "the violation was at"
            , i2 $ pretty (inst deadline)
            ]
          MissedDeadline p action deadline t ->
            [ "surpassed the deadline of party"
            , i2 $ printWithLayout p
            , "who had to do obligatory action"
            , i2 $ printWithLayout action
            , "before their deadline, which was at"
            , i2 $ pretty (inst deadline)
            ]
            -- SEESAW (spec §6.1.2): an obligation entered after its own
            -- deadline failed when it was entered, not before it existed
            <> if t.effective > deadline
                 then [ "but was only entered at, and so failed at"
                      , i2 $ pretty (inst t.effective) ]
                 else []
          f@DeclaredBreach {} ->
            [ "revealed the breach of", i2 $ printFailure style "" f ]
    ExplicitBreach blame -> vcat $
      "BREACH" : case blameList blame of
        DeclaredBreach mParty mReason mTiming :| [] ->
          maybe [] (\p -> [ "BY" <+> printWithLayout p ]) mParty
          <> maybe [] (\r -> [ "BECAUSE" <+> printWithLayout r ]) mReason
          <> declaredInstant mTiming
        fs -> map (printFailure style "BY ") (NE.toList fs)
    where
      inst = style.instant
      -- when a declared breach took effect, where the style asks for it and
      -- the run gave the breach a clock to say it by. The effective instant,
      -- not the observed one: when the breach took effect, not the tick that
      -- showed it. That choice is decided by Claude 2026-12-15, pending
      -- Meng's review (smucclaw/l4-ide#1167).
      declaredInstant mTiming =
        [ "AT" <+> pretty (inst t.effective) | style.declaredAt, Just t <- [mTiming] ]
      -- SEESAW (spec §6.1.2): the other entries that failed at the
      -- compound's instant — a tie, so the anchor is one of several, and
      -- no operand's position chose it. Nothing is printed for the
      -- ordinary case of one decisive entry.
      together blame = case blame.alsoDecisive of
        [] -> []
        is -> "and at the same instant" :
          [ indent 2 (printFailure style "" f) | (i, f) <- zip [0 :: Int ..] (NE.toList (blameList blame)), i `elem` is ]

-- | Is this the action of a prohibition (@SHANT@, @MUST NOT@)? A failure on
-- one is a violation, not a missed deadline: the prohibition is lost at the
-- instant of the act that broke it ('L4.Evaluate.ValueLazy.Failure'). A
-- broken prohibition is worded as a violation at its instant (smucclaw/
-- l4-ide#1167, ruled by Meng 2026-12-15); the words themselves are decided
-- by Claude 2026-12-15, pending Meng's review. A missed @MUST@ keeps its
-- wording.
isProhibition :: RAction Resolved -> Bool
isProhibition a = a.modal == DMustNot

-- | The action a prohibition forbids, without its @MUST NOT@, which the
-- words around it already say: @gamble amt PROVIDED (amt GREATER THAN 100)@.
printProhibited :: RAction Resolved -> Doc ann
printProhibited MkAction {action, provided} =
  hsep $ printActionPattern action : mprint "PROVIDED" provided

-- | One failure of a compound breach, under a prefix (@BY @ under a declared
-- anchor, nothing under a missed-deadline one). A party that owed an action
-- gets its action and deadline on the lines below; a declared breach is one
-- line, with its @BECAUSE@ if it has one; an entry that names nobody says so.
printFailure :: LayoutPrinter a => BreachStyle -> Doc ann -> Failure a -> Doc ann
printFailure style prefix = \ case
  MissedDeadline p action deadline _ | isProhibition action -> vcat
    [ prefix <> printWithLayout p
    , indent 2 "who must not do the action"
    , indent 4 $ printProhibited action
    , indent 2 "the violation was at"
    , indent 4 $ pretty (inst deadline)
    ]
  MissedDeadline p action deadline _ -> vcat
    [ prefix <> printWithLayout p
    , indent 2 "who had to do obligatory action"
    , indent 4 $ printWithLayout action
    , indent 2 "before their deadline, which was at"
    , indent 4 $ pretty (inst deadline)
    ]
  -- the effective instant, as in 'printBreachWith' (decided by Claude
  -- 2026-12-15, pending Meng's review)
  DeclaredBreach mParty mReason mTiming ->
    prefix <> maybe "(nobody named)" printWithLayout mParty
      <> maybe mempty (\r -> " BECAUSE" <+> printWithLayout r) mReason
      <> (if style.declaredAt then foldMap (\t -> " AT" <+> pretty (inst t.effective)) mTiming else mempty)
  where
    inst = style.instant

instance LayoutPrinter Lazy.NF where
  printWithLayout = \ case
    Lazy.Omitted -> "..."
    Lazy.MkNF (ValCons v1 v2) -> "LIST" <+> printList v1 v2
    Lazy.MkNF v -> printWithLayout v
    where
      printList v1 (Lazy.MkNF (ValNil))                          = printWithLayout v1
      printList v1 (Lazy.MkNF (ValCons v2 v3))                   = printWithLayout v1 <> comma <+> printList v2 v3
      printList Lazy.Omitted Lazy.Omitted                        = "..."
      printList v1 Lazy.Omitted                                  = printWithLayout v1 <> comma <+> "..."
      printList v1 v                                             = printWithLayout v1 <> comma <+> printWithLayout v -- fallback, should not happen

  parensIfNeeded :: Lazy.NF -> Doc ann
  parensIfNeeded v = case v of
    MkNF (Lazy.ValNumber{})               -> printWithLayout v
    MkNF (Lazy.ValString{})               -> printWithLayout v
    MkNF Lazy.ValNil                      -> printWithLayout v
    MkNF (Lazy.ValClosure{})              -> printWithLayout v
    MkNF (Lazy.ValConnective{})           -> printWithLayout v
    MkNF (Lazy.ValUnappliedConstructor{}) -> printWithLayout v
    MkNF (Lazy.ValAssumed{})              -> printWithLayout v
    MkNF (Lazy.ValConstructor r [])       -> printWithLayout r
    _ -> surround (printWithLayout v) "(" ")"

instance LayoutPrinter Reference where
  printWithLayout rf = printWithLayout rf.address

instance LayoutPrinter Address where
  printWithLayout (MkAddress u a) =
    let fullUri = (fromNormalizedUri u).getUri
        -- Extract just filename for consistent output across platforms
        fileName = case Text.stripPrefix "file://" fullUri of
            Just path -> Text.pack $ takeFileName $ Text.unpack path
            Nothing -> Text.pack $ takeFileName $ Text.unpack fullUri
    in "&" <> pretty a <> "@" <> pretty fileName

quoteIfNeeded :: Text.Text -> Text.Text
quoteIfNeeded n
  -- A bare word that spells a reserved word lexes as that KEYWORD, not as a
  -- name. The prelude's set-difference operator is literally named `LESS`
  -- (the first word of `LESS THAN`) and its source spells it with backticks
  -- for exactly this reason; dropping them printed `DECIDE LESS p q IS`,
  -- which the parser rejects with "unexpected LESS, expecting identifier".
  -- `LIST` is quoted like any other keyword; only a type's head prints it bare,
  -- see 'typeHead'.
  | Map.member n Lexer.keywords = quote n
  | otherwise = quoteUnlessIdentifier n

-- | 'quoteIfNeeded' for every reason but being a keyword: a name that does not
-- start with a letter, or is not made of letters, digits and underscores. The
-- name of a built-in, and the seed of an inference variable, are printed with
-- this one: neither is text a user wrote, so neither has backticks of its own
-- to keep.
quoteUnlessIdentifier :: Text.Text -> Text.Text
quoteUnlessIdentifier n = case Text.uncons n of
  Nothing -> n
  Just (firstChar, _)
    -- If the identifier doesn't start with alpha, it must be quoted
    -- (L4 lexer requires unquoted identifiers to start with alphabetic char)
    | not (isAlpha firstChar) -> quote n
    -- Otherwise check if all chars are valid identifier chars
    | Text.all isIdentChar n -> n
    | otherwise -> quote n
  where
    -- Match lexer: identifiers can contain alphanumeric chars and underscores
    isIdentChar x = isAlphaNum x || x == '_'

quote :: Text.Text -> Text.Text
quote n = "`" <> n <> "`"

-- | Flatten a chain of one associative connective into its operands.
--
-- The match runs on @carameliseNode e@, not on @e@: a chain the type checker
-- left as @App __AND__ [a, b]@ does not match the @And@ constructor, so an
-- un-caramelised scan peeled exactly one level and handed the REST back as a
-- single operand. That was invisible while conjuncts printed bare; once
-- 'parensIfOpenTailed' started bracketing a nested connective (which it must —
-- see the note there) it turned @a AND b AND c AND d@ into
-- @a AND (b AND (c AND d))@, bracketing an associative nest that needs none.
-- Caramelising as we descend flattens the chain properly, so the only operand
-- that can still BE a connective is one of a genuinely different kind.
scanOp :: HasName a => (forall r. Expr a -> (r, Expr a -> Expr a -> r) -> r) -> Expr a -> [Expr a]
scanOp match e = match (carameliseNode e) ([e], \e1 e2 -> scanOp match e1 <> scanOp match e2)

scanOr :: HasName a => Expr a -> [Expr a]
scanOr = scanOp \case
  Or _ e1 e2 -> \t -> snd t e1 e2
  _ -> fst

scanAnd :: HasName a => Expr a -> [Expr a]
scanAnd = scanOp \case
  And _ e1 e2 -> \t -> snd t e1 e2
  _ -> fst

-- | The operands of a chain of @RAND@ or @ROR@, which the parser groups to the
-- right. Only the right operand is flattened: a left operand that is a chain of
-- the same connective stays one operand, so it keeps its brackets.
--
-- The brackets keep the tree, which is what printed text has to do: it must
-- parse back to the tree it was printed from, whatever an evaluator makes of
-- the two groupings. @(rent ROR repairs) ROR inspection@ is
-- @ROr (ROr rent repairs) inspection@. Without its brackets the same words,
-- @rent ROR repairs ROR inspection@, parse as @ROr rent (ROr repairs inspection)@,
-- a different tree.
scanRegulative :: HasName a => (forall r. Expr a -> (r, Expr a -> Expr a -> r) -> r) -> Expr a -> [Expr a]
scanRegulative match e = match (carameliseNode e) ([e], \e1 e2 -> e1 : scanRegulative match e2)

scanROr :: HasName a => Expr a -> [Expr a]
scanROr = scanRegulative \case
  ROr _ e1 e2 -> \t -> snd t e1 e2
  _ -> fst

scanRAnd :: HasName a => Expr a -> [Expr a]
scanRAnd = scanRegulative \case
  RAnd _ e1 e2 -> \t -> snd t e1 e2
  _ -> fst

prettyConj :: Text -> [Doc ann] -> Doc ann
prettyConj _ [] = mempty
prettyConj cnj (d:ds) =
  -- Use group with softline so it prefers single-line when possible
  -- This avoids layout issues when the output is re-parsed
  Prettyprinter.group $ d <> mconcat [softline <> pretty cnj <+> x | x <- ds]


escapeStringLiteral :: Text -> Text
escapeStringLiteral = Text.concatMap (\ case
  '\"' -> "\\\""
  '\\' -> "\\\\"
  c -> Text.singleton c
  )

-- | 'escapeStringLiteral' for a string literal printed as SOURCE, which also
-- writes a line break, tab or carriage return as its escape.
--
-- A raw newline handed to 'pretty' becomes a layout line break, and a layout
-- line break takes the current nesting: @"line\nnext"@ printed inside an
-- indented body came out as @"line@, then a new line @  next"@, which reads
-- back as a different string. @l4 batch@ re-prints the module and runs the
-- printed text, so it answered @"line\n  next"@ with status success
-- (smucclaw/l4-ide#1028). The lexer reads these escapes back
-- (@Lexer.charLiteral@), so the printed source means what the tree does.
--
-- A value being displayed ('Lazy.ValString') still goes through
-- 'escapeStringLiteral', so @l4 run@ shows a multi-line string as before.
escapeSourceStringLiteral :: Text -> Text
escapeSourceStringLiteral = Text.concatMap (\ case
  '\n' -> "\\n"
  '\t' -> "\\t"
  '\r' -> "\\r"
  c -> escapeStringLiteral (Text.singleton c)
  )

-- | Format a UTCTime with timezone offset as ISO-8601
formatDateTimeIso :: UTCTime -> Text -> Text
formatDateTimeIso utc tzName =
  case tryLoadTZPure tzName of
    Just tz ->
      let localTime' = TZ.utcToLocalTimeTZ tz utc
          offset = TZ.timeZoneForUTCTime tz utc
          offsetStr = TimeFormat.formatTime TimeFormat.defaultTimeLocale "%z" offset
      in Text.pack (TimeFormat.formatTime TimeFormat.defaultTimeLocale "%Y-%m-%dT%H:%M:%S" localTime') <> Text.pack offsetStr
    Nothing ->
      -- Fallback: format as UTC
      Text.pack $ TimeFormat.formatTime TimeFormat.defaultTimeLocale "%Y-%m-%dT%H:%M:%SZ" utc

-- | Pure wrapper for TZ loading (uses unsafePerformIO since TZ data is static)
tryLoadTZPure :: Text -> Maybe TZ.TZ
tryLoadTZPure name = unsafePerformIO $ tryLoadTZ (Text.unpack name)
{-# NOINLINE tryLoadTZPure #-}

-- | The zone an IANA name stands for, when the name is one the time zone
-- database lists, spelt exactly as it lists it (@Asia/Singapore@, not
-- @asia/singapore@). Unlike 'tryLoadTZ' it opens no file, and it reads the
-- copy of the database compiled into the binary, so a name that arrives in
-- input text cannot name a path: @../../etc/hosts@ is not in the list.
knownTZ :: Text -> Maybe TZ.TZ
knownTZ name = TZAll.tzByLabel <$> TZAll.fromTZName (TE.encodeUtf8 name)

-- | Load a timezone by its IANA name; 'Nothing' if the name is unknown.
--
-- 'TZ.loadTZFromDB' reads the zone file from the data directory of the @tzdata@
-- package: a path Cabal fixed when @tzdata@ was built (@tzdata_datadir@ overrides
-- it), not the operating system's zoneinfo.
-- When that directory is missing or unreadable, the open fails, and we use the
-- copy of the same database compiled into the binary instead.
--
-- The handler catches 'IOException' and nothing wider, and that is load-bearing.
-- The file is opened here and parsed later, when the zone is first used, so the
-- open is the only thing in this scope that can fail.
-- A 'SomeException' handler would also catch the asynchronous exception that
-- 'System.Timeout.timeout' throws, once, to stop an evaluation (smucclaw/l4-ide#1001).
-- That would be taken for a missing database and the evaluation would carry on
-- with its timeout spent.
tryLoadTZ :: String -> IO (Maybe TZ.TZ)
tryLoadTZ name =
  (Just <$> TZ.loadTZFromDB name) `catch` \(_ :: IOException) ->
    pure $ TZAll.tzByLabel <$> TZAll.fromTZName (TE.encodeUtf8 (Text.pack name))
