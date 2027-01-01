module L4.Print where

import Base
import qualified Base.Map as Map
import qualified Base.Set as Set
import qualified Base.Text as Text
import L4.Annotation (AnnoElement_ (..), Anno_ (..), ConcreteSyntaxNode_ (..), CsnCluster_ (..), HasAnno (..))
import L4.Evaluate.ValueLazy as Lazy
import qualified L4.Lexer as Lexer
import L4.Parser.SrcSpan (SrcPos, SrcRange (..))
import L4.Syntax
import qualified L4.TypeCheck.Environment as TCEnv
import L4.TypeCheck.Environment.TH (builtinUri)
import qualified L4.TypeCheck.Types as TC

import Data.Char
import Data.Time (UTCTime, toGregorian)
import Data.Time.LocalTime (TimeOfDay(..))
import qualified Data.Time.Format as TimeFormat
import qualified Data.Time.Zones as TZ
import qualified Data.Time.Zones.All as TZAll
import qualified Data.Text.Encoding as TE
import Control.Exception (SomeException, catch)
import System.IO.Unsafe (unsafePerformIO)
import Prettyprinter
import Prettyprinter.Render.Text
import qualified Data.List.NonEmpty as NE
import L4.Utils.Ratio (prettyRatio, prettyRatioExact)
import L4.Evaluate.Operators
import L4.Names
import L4.Desugar
import Control.Category ((>>>))
import System.FilePath (takeFileName)

prettyLayout :: LayoutPrinter a => a -> Text
prettyLayout a = docText $ printWithLayout a

docText :: Doc ann -> Text
docText = renderStrict . layoutPretty (LayoutOptions Unbounded)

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

quotedName :: Name -> Text
quotedName n =
    renderStrict
  $ layoutPretty (LayoutOptions Unbounded)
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
  prefixKeywordBuiltin :: a -> Maybe (Doc ann)
  prefixKeywordBuiltin _ = Nothing

type LayoutPrinterWithName name = (LayoutPrinter name, HasName name)

instance LayoutPrinter Name where
  printWithLayout n = printWithLayout (rawName n)

instance LayoutPrinter Resolved where
  printWithLayout r = case getActual r of
    -- A built-in's name is not text a user wrote, so it is not quoted for being
    -- a keyword where it is shown and not read back: the built-in type variable
    -- is called `A`, which is a keyword, and no user wrote it, so a built-in
    -- polymorphic type shows as `FOR ALL A LIST OF A` and not as `FOR ALL `A`
    -- LIST OF `A``. Where a name is SOURCE, in an expression, 'printSourceName'
    -- prints it instead, backticks and all: `ENV` and `FETCH` are keywords with a
    -- prefix grammar, and bare they read as the start of `ENV <expression>`.
    -- A name that a user wrote and that spells a keyword refers to something of
    -- the user's own, and keeps its backticks in both.
    MkName _ (NormalName t) | uniqueIsBuiltin (getUnique r) -> pretty (quoteUnlessIdentifier t)
    n -> printWithLayout n
  prefixKeywordBuiltin r
    | getUnique r == TCEnv.fetchUnique = Just "FETCH"
    | getUnique r == TCEnv.envUnique   = Just "ENV"
    | otherwise                        = Nothing

-- | Is this the unique of a built-in? Every built-in lives in the synthetic
-- 'builtinUri' module ('L4.TypeCheck.Environment.TH').
uniqueIsBuiltin :: Unique -> Bool
uniqueIsBuiltin u = u.moduleUri == builtinUri

-- | A name in the position of an expression, where it is source that has to read
-- back as the name it is: printed as a user would have to write it, a keyword
-- quoted, whether or not it is a built-in's. (The 'Resolved' instance leaves a
-- built-in's keyword bare, which is right for a type and wrong here: an unapplied
-- @ENV@ or @FETCH@ is a name, and bare it starts a prefix keyword and swallows
-- the line after it. An applied one is printed by 'prefixKeywordBuiltin'.)
printSourceName :: HasName a => a -> Doc ann
printSourceName = printWithLayout . getName

instance LayoutPrinter RawName where
  printWithLayout = \ case
    NormalName t -> pretty $ quoteIfNeeded t
    -- Emit the section-qualified *syntax* (@`Section A`.sharedValue@), which is
    -- what 'L4.Parser.qualifiedName' reads back. The former rendering
    -- (@sharedValue (qualified at section Section A)@) was a debugging gloss
    -- that no parser accepts, so any module using a cross-section reference
    -- printed to unparseable source.
    QualifiedName qs t ->
      pretty (Text.intercalate "." (fmap quoteIfNeeded (NE.toList qs) <> [quoteIfNeeded t]))
    PreDef t -> pretty $ quoteIfNeeded t

instance LayoutPrinterWithName a => LayoutPrinter (Type' a) where
  printWithLayout = \ case
    Type _ -> "TYPE"
    -- A type application's arguments are COMMA-separated, so a nested
    -- application flattens ambiguously: `PAIR OF PAIR OF NUMBER, NUMBER, PAIR
    -- OF NUMBER, NUMBER` regroups the arguments, and arity checking fails twice:
    -- the outer PAIR is given one argument and the first inner one three. The
    -- source keeps them apart with layout; on one line only brackets will do.
    -- (Measured: `PAIR OF (PAIR OF NUMBER, NUMBER), (PAIR OF NUMBER, NUMBER)`
    -- checks.)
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
    InfVar _ raw uniq -> pretty (quoteUnlessIdentifier (rawNameToText raw)) <> pretty uniq

  parensIfNeeded :: LayoutPrinterWithName a => Type' a -> Doc ann
  parensIfNeeded t = case t of
    Type _        -> printWithLayout t
    TyApp _ _ []  -> printWithLayout t
    InfVar{}      -> printWithLayout t
    _             -> surround (printWithLayout t) "(" ")"

-- | The head of a type application. `LIST` is a keyword, and the parser reads it
-- as a name here and nowhere else ('L4.Parser.tyApp' reads a type's head with
-- @tokenAsName (TKeywords TKList) <|> name@), so it is printed bare here, as every
-- corpus type spells it, and quoted like any other keyword everywhere else.
typeHead :: LayoutPrinterWithName a => a -> Doc ann
typeHead n
  | rawNameToText (rawName (getName n)) == "LIST" = "LIST"
  | otherwise = printWithLayout n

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

-- | The text of every type name and @FOR ALL@ binder in a type, as
-- 'printWithLayout' prints it.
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
    MkOptionallyTypedName _ a ty ->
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

instance LayoutPrinterWithName a => LayoutPrinter (TypedName a) where
  printWithLayout = \ case
    MkTypedName _ a ty Nothing -> printWithLayout a <+> "IS" <+> printWithLayout ty
    MkTypedName _ a ty (Just meansExpr) ->
      printWithLayout a <+> "IS" <+> printWithLayout ty <> line <>
      indent 4 ("MEANS" <+> printWithLayout meansExpr)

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
      -- `vcatHard`, not `vsep`, so that a group ('prettyResidualObligation')
      -- keeps each input on a line of its own, as the parser needs. Outside a
      -- group the text is the same.
      names@(_:_) -> "GIVEN" <+> align (vcatHard (fmap printWithLayout names))

instance LayoutPrinterWithName a => LayoutPrinter (GivethSig a) where
  printWithLayout = \ case
    MkGivethSig _ ty -> "GIVETH" <+> printWithLayout ty

instance LayoutPrinterWithName a => LayoutPrinter (Declare a) where
  printWithLayout = \ case
    MkDeclare _ tySig appForm tyDecl  ->
      -- `vcat` (not `fillCat`): under the Unbounded layout `fillCat`'s
      -- separators render empty, jamming a non-empty GIVEN signature straight
      -- onto `DECLARE` (`... IS TYPEDECLARE ...`), which does not re-parse.
      -- Mirrors the Decide instance below.
      vcat
        [ printWithLayout tySig
        , "DECLARE" <+> printWithLayout appForm
        , indent 2 (printWithLayout tyDecl)
        ]

instance LayoutPrinterWithName a => LayoutPrinter (AppForm a) where
  printWithLayout = \ case
    MkAppForm _ n ns maka ->
      hsep (fromMaybe (printWithLayout n : fmap printWithLayout ns) (mixfixHead n ns)) <>
      case maka of
        Nothing  -> mempty
        Just aka -> space <> printWithLayout aka

instance LayoutPrinterWithName a => LayoutPrinter (Aka a) where
  printWithLayout = \ case
    MkAka _ ns -> "AKA" <+> vsep (punctuate comma $ fmap printWithLayout ns)

instance LayoutPrinterWithName a => LayoutPrinter (TypeDecl a) where
  printWithLayout = \ case
    RecordDecl _ _ fields  ->
      vcat
        [ "HAS"
        , indent 2 (vsep (fmap printWithLayout fields))
        ]
    EnumDecl _ enums ->
      vcat
        [ "IS ONE OF"
        , indent 2 (vsep (fmap printWithLayout enums))
        ]
    SynonymDecl _ t ->
      vcat
        [ "IS"
        , indent 2 (printWithLayout t)
        ]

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
    MkAssume _ tySig appForm ty ->
      -- `vcat` (not `fillCat`): see the Declare note above — `fillCat` jams a
      -- non-empty GIVEN signature onto `ASSUME` under the Unbounded layout.
      vcat
        [ printWithLayout tySig
        , "ASSUME" <+> printWithLayout appForm <> case ty of
            Nothing -> mempty
            Just ty' -> space <> "IS" <+> printWithLayout ty'
        ]

instance LayoutPrinterWithName a => LayoutPrinter (Decide a) where
  printWithLayout = \ case
    MkDecide ann tySig appForm expr -> case writtenClauses ann appForm expr of
      -- A multi-clause group prints as the clauses the drafter wrote. Its
      -- tree is what they compile to, and that names things the desugarer
      -- made up ('L4.Parser.generatedName'), which source cannot spell:
      -- printed as text, a drafter's definition of the same text would
      -- capture them, and the printed module would answer differently
      -- (@l4 batch@ and the REPL run the printed module).
      Just clauses -> vcat (printWithLayout (writtenSignature tySig) : clauses)
      -- A group that will not read back as a group, whose inputs the
      -- desugarer named: a plain definition, with each input renamed to a
      -- name its body does not use (see 'unusedInputNames').
      Nothing
        | Just _ <- view annPmMatrix ann
        , MkAppForm _ hd args maka <- appForm
        , any (isGeneratedName . rawName . getName) args ->
            vcat
              [ printWithLayout (writtenSignature tySig)
              , "DECIDE" <+> printWithLayout hd
                  <> foldMap ((space <>) . pretty . quoteIfNeeded) (unusedInputNames (length args) expr)
                  <> foldMap ((space <>) . printWithLayout) maka
                  <+> "IS"
              , indent 2 (printWithLayout expr)
              ]
      Nothing ->
        vcat
          [ printWithLayout tySig
          , "DECIDE" <+> printWithLayout appForm <+> "IS"
          , indent 2 (printWithLayout expr)
          ]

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
-- definition): those print as a plain definition.
writtenClauses :: LayoutPrinterWithName a => Anno -> AppForm a -> Expr a -> Maybe [Doc ann]
writtenClauses ann (MkAppForm _ hd _ _) expr = do
  matrix <- view annPmMatrix ann
  let patterns = map (.patterns) matrix.clauses
  guard (all ((== length matrix.scrutinees) . length) patterns)
  bodies <- clauseBodies matrix.scrutinees patterns expr
  let clauses = zip patterns bodies
  guard (length clauses >= 2 || any (any isDistinguishablePat . fst) clauses)
  pure
    [ vcat
        -- Each clause with its own @AKA@ ('PmMatrixClause'): a run of bare
        -- names that the checker separates into overloads gives each its
        -- own, so a printed module must keep them with their clauses.
        [ "DECIDE" <+> printWithLayout hd <> foldMap ((space <>) . clauseHeadPattern) pats
            <> foldMap ((space <>) . printWithLayout) cl.clauseAka
            <+> "IS"
        , indent 2 (printWithLayout body)
        ]
    | (cl, (pats, body)) <- zip matrix.clauses clauses
    ]

-- | A pattern in a clause head, as 'L4.Parser.pmClause' reads one: all on one
-- line, and in brackets unless it is a single name or a literal, with every
-- argument of a constructor read the same way.
clauseHeadPattern :: Pattern Name -> Doc ann
clauseHeadPattern p = case p of
  PatVar {}     -> inline p
  PatLit {}     -> inline p
  PatApp _ _ [] -> inline p
  _             -> "(" <> inline p <> ")"
  where
    inline = \ case
      PatVar _ n       -> printWithLayout n
      PatApp _ n ps    -> printWithLayout n <> foldMap ((space <>) . clauseHeadPattern) ps
      PatCons _ hd' tl -> clauseHeadPattern hd' <+> "FOLLOWED BY" <+> clauseHeadPattern tl
      PatExpr _ e      -> "EXACTLY" <+> printWithLayout e
      PatLit _ l       -> printWithLayout l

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
clauseBodies :: [Name] -> [[Pattern Name]] -> Expr a -> Maybe [Expr a]
clauseBodies scrutinees = go
  where
    go [] _ = Just []
    go (pats : rest) e = case e of
      LetIn _ [LocalDecide _ (MkDecide dann _ _ later)] tree
        | isLaterClauses dann -> (:) <$> bodyOf pats tree <*> go rest later
      -- the last clause, or one that matches anything, the rest dropped
      _ -> (: []) <$> bodyOf pats e
    bodyOf pats = under (length (filter not (zipWith patAlwaysMatchesAs scrutinees pats)))
    under :: Int -> Expr a -> Maybe (Expr a)
    under 0 e = Just e
    under n (Consider cann _ (MkBranch _ (When _ _) b : _))
      | Just (PmConsider{}) <- view annPmSynthetic cann = under (n - 1) b
    under _ _ = Nothing
    isLaterClauses dann = case view annPmSynthetic dann of
      Just (PmFallthrough _) -> True
      Just (PmUnreachable _) -> True
      _                      -> False

-- | The signature of a multi-clause group as the drafter wrote it: without
-- the inputs the desugarer named when the drafter's GIVEN named none
-- ('L4.Parser.generatedName'), which only the checker added to it.
writtenSignature :: HasName a => TypeSig a -> TypeSig a
writtenSignature (MkTypeSig ann (MkGivenSig gann otns) giveth) =
  MkTypeSig ann (MkGivenSig gann [ o | o@(MkOptionallyTypedName _ n _) <- otns, not (isGeneratedName (rawName (getName n))) ]) giveth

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
    -- parser (@PrintRoundtripSpec@ holds this; @l4 batch@ leaves a #TRACE out
    -- of the module it prints).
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
    -- A section with no name prints its heading when a declaration follows it:
    -- a bare `§` is written in a module, and without it the declarations under
    -- it join the section before it. It prints none, and its children stand at
    -- its own level, when nothing follows it or a subsection does: the parser
    -- reads a run of `§` as one heading, even across lines, so a bare `§` above
    -- another heading would be one heading with the two added together, and
    -- qualification ignores a section with no name, so its subsections can
    -- stand where it stood. The module's own section is one of these: see the
    -- 'Module' instance.
    (i, MkSection _ Nothing _ ds)
      | let visible = filter (not . printsNothing) ds
      , not (startsWithDeclaration visible) ->
          vcat (map (printWithLayout . (i ,)) visible)
    (i, MkSection _ name maka ds) ->
      vcat $
        [ hsep $
            pretty (replicate i '§')
              : foldMap (\ n -> [printWithLayout n]) name
              <> foldMap (\ aka -> [printWithLayout aka]) maka
        ]
        <> map (printWithLayout . (i + 1 ,)) (filter (not . printsNothing) ds)

-- | Does a declaration, and not a section, come first? The heading of a section
-- with no name is printed only then.
startsWithDeclaration :: [TopDecl a] -> Bool
startsWithDeclaration = \ case
  Section{} : _ -> False
  _ : _ -> True
  [] -> False

-- | A section with no name and nothing in it prints as nothing, and its place
-- in the lines of the section around it is left out, so that it does not leave
-- an empty line there. The directive filter can leave one.
printsNothing :: TopDecl a -> Bool
printsNothing = \ case
  Section _ (MkSection _ Nothing _ ds) -> all printsNothing ds
  _ -> False

instance LayoutPrinterWithName a => LayoutPrinter (Module  a) where
  printWithLayout = \ case
    -- The module's own section carries no heading, so it adds no LEVEL either:
    -- its children stand at level 1. Incrementing here pushed every top-level
    -- `§` in the module out to `§§`, and section-qualified resolution depends on
    -- the level: with every heading printed one § deeper than it was written,
    -- `Beta`.no, written in a section nested under Beta, did not resolve.
    MkModule _ _ (MkSection _ Nothing _ ds) ->
      vcat (map (printWithLayout . (1 ,)) (filter (not . printsNothing) ds))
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
    -- The operand is bracketed on the same rule as a conjunct: a bare
    -- connective after NOT on one line -- `NOT a AND b` -- is the spelling
    -- the checker refuses (specs/as-built/not-reach.md), so `Not (And a b)`
    -- must come back as `NOT (a AND b)` or the printed module no longer
    -- checks. Comparisons stay bare: `NOT n EQUALS 0` is accepted and
    -- means what it prints.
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
    App        _ n [e] | Just kw <- prefixKeywordBuiltin n ->
      kw <+> parensIfNeeded e
    App        _ n es | Just items <- mixfixCall (getName n) es ->
      hsep items
    App        _ n es -> printSourceName n <> case es of
      [] -> mempty
      exprs@(_:_) -> space <> "OF" <+> hsep (punctuate comma (fmap parensIfNeeded exprs))
    Phrase     _ es -> hsep (fmap parensIfNeeded es)
    -- Several arguments go one to a line, aligned under the first. `vcatHard`,
    -- not `vcat`: an AND or OR chain ('prettyConj') is a `group`, and under the
    -- Unbounded layout a plain `vcat` inside one flattens to nothing, which
    -- printed `b AND (diff WITH p IS bq IS x GREATER THAN 5)`: the second
    -- argument's name fused to the first one's value, parse/unexpected-AND at
    -- the AND. Outside a group the text is the same as before.
    AppNamed   _ n namedExpr _ ->
          printSourceName n
      <+> "WITH"
      <+> hang 2 (align (vcatHard (fmap printWithLayout namedExpr)))
    IfThenElse _ cond then' else' ->
      -- Use single-line format to avoid layout/indentation issues when re-parsing
      "IF" <+> parensIfNeeded cond
        <+> "THEN" <+> parensIfNeeded then'
        <+> "ELSE" <+> parensIfNeeded else'
    -- `hang 2`: every arm must be indented STRICTLY past the BRANCH keyword's
    -- own column ('L4.Parser.multiWayIf' reads the arms with the keyword's
    -- position, 'parseGuardedExpr'), and `hang` measures from the keyword rather
    -- than from the enclosing nesting level, so a BRANCH nested inside another
    -- construct still indents relative to itself. Arms at the keyword's own
    -- column, as this printed them, fail with `parse/indentation` even as the
    -- body of a DECIDE.
    -- `vcatHard`, not `vcat`: an AND or OR chain ('prettyConj') is a `group`,
    -- and under the Unbounded layout a plain `vcat` inside one flattens to
    -- nothing, which printed `b AND (BRANCHIF x GREATER THAN 1 THEN
    -- TRUEOTHERWISE FALSE)` for a BRANCH operand.
    MultiWayIf _ conds o ->
      hang 2 $ vcatHard $
        [ "BRANCH" ]
        <> map (\(MkGuardedExpr _ a b) -> "IF" <+> printWithLayout a <+> "THEN" <+> printWithLayout b) conds
        <> [ "OTHERWISE" <+> printWithLayout o ]
    -- A rule inside an expression has to survive two parser constraints: its
    -- clauses must be indented past PARTY, which is rarely in column 0 here
    -- (`LEST (PARTY ...`), and a #TRACE directive is line-oriented, so a contract
    -- broken across lines loses its AT and WITH. 'group' collapses the rule to
    -- one line under the Unbounded layout. That is safe only because every break
    -- an operand NEEDS is a 'hardline' ('vcatHard': WITH, WHERE, BRANCH, CONSIDER),
    -- which 'flatten' refuses, and then 'hang' indents relative to PARTY. A soft
    -- break in an operand would collapse to nothing and jam its tokens together.
    Regulative _ (MkDeonton _ p a t f l) ->
      Prettyprinter.group $ hang 2 $ vsep $
        [ "PARTY" <+> printWithLayout p
        , printWithLayout a
        ]
        <> mprint "WITHIN" t
        -- Bracketed because on one line a bare rule under HENCE would take this
        -- rule's LEST for its own, which parses, and means something else.
        <> foldMap (\ x -> ["HENCE" <+> parensIfNeeded x]) f
        <> foldMap (\ x -> ["LEST" <+> parensIfNeeded x]) l
    -- One branch per line, aligned, and WITHOUT the comma separator.
    -- 'L4.Parser.consider' reads the branch list with `lsepBy`, i.e.
    -- `manyLines` over comma-separated groups: continuation lines must start at
    -- EXACTLY the first branch's column, and a comma at the end of a line is
    -- instead eaten by whatever comma-list the branch body ended in (`… THEN
    -- LIST x,` continues the LIST). The same layout is what keeps a CONSIDER
    -- inside a branch apart from the branches after it: the arms of an inner
    -- CONSIDER sit at the inner one's column, so the outer's next WHEN, at the
    -- outer's, is not one of them. Written as a comma-separated list on one
    -- hanging indent, as this was, the outer's later arms were read as more arms
    -- of the inner CONSIDER.
    -- Each arm is nested two more columns, which moves every line of the arm
    -- after its first and not the first itself: an arm's later lines must sit
    -- PAST its WHEN, or they read as the next arm's neighbours. A layout that
    -- breaks its lines at the current nesting needs it: a WHERE under an arm did,
    -- until the `Where` printer aligned its lines to where it starts. Unnested,
    -- its `WHERE` stood at the WHEN's column, which ends the definition, and the
    -- arms after it did not parse.
    Consider   _ expr branches ->
      hang 2 $ vcatHard $
        ("CONSIDER" <+> printWithLayout expr) : fmap (nest 2 . printWithLayout) branches

    Lit        _ lit -> printWithLayout lit
    Percent    _ expr -> parensIfNeeded expr <+> "%"
    List       _ exprs ->
      "LIST" <+> hsep (punctuate comma (fmap parensIfNeeded exprs))
    -- `vcatHard`, not `vcat`: a group flattens a plain `vcat` to nothing, and
    -- a hard break keeps the lines ('prettyResidualObligation'). Outside a
    -- group `vcatHard` prints the same as `vcat`.
    -- `align`: the lines of a WHERE stand where its first line does, and not at
    -- the nesting of the enclosing statement. A WHERE on the HENCE operand of an
    -- obligation, in an IF branch, stood to the left of that operand's PARTY, and
    -- the printed text read back with the WHERE on the outer obligation: it
    -- checked, and it was another tree.
    Where      _ e1 decls ->
      align $ vcatHard
        [ indent 2 (printWithLayout e1)
        , "WHERE"
        , indent 2 (vcatHard $ fmap printWithLayout decls)
        ]
    -- `align` and `vcatHard`: 'L4.Parser.letInExpr' reads the bindings and the
    -- body from the LET keyword's own column, so an inline LET (`1 PLUS (LET
    -- ...`) has to indent from where LET actually sits and not from the
    -- enclosing statement, and a plain `vcat` or `vsep` inside a `group` (an
    -- AND or OR chain opens one) flattens to nothing under the Unbounded
    -- layout, which printed `LET  y BE xIN  y`.
    LetIn _ decls e1 ->
      align $ vcatHard
        [ "LET"
        , indent 2 (vcatHard $ fmap printLetBinding decls)
        , "IN"
        , indent 2 (printWithLayout e1)
        ]
    -- `vcatHard`, not `vcat`, and `align`, for the reasons given at `Where`.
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
    Concat _ exprs ->
      "CONCAT" <+> hsep (punctuate comma (fmap parensIfNeeded exprs))
    AsString _ e ->
      parensIfNeeded e <+> "AS STRING"
    Breach _ mParty mReason ->
      "BREACH" <>
        maybe mempty (\p -> " BY" <+> printWithLayout p) mParty <>
        maybe mempty (\r -> " BECAUSE" <+> printWithLayout r) mReason
    Refuse _ msg ->
      "REFUSE" <+> printWithLayout msg
    Inert _ txt _ctx ->
      "..." <+> dquotes (pretty txt)

  parensIfNeeded :: LayoutPrinter a => Expr a -> Doc ann
  parensIfNeeded e = case e of
    Lit{} -> printWithLayout e
    App _ _ [] -> printWithLayout e
    Var{} -> printWithLayout e
    -- REFUSE and its literal read back as one operand wherever the parser
    -- takes an expression ('L4.Parser.baseExpr'), so they need no brackets.
    -- The left of 's takes an atom instead; the 'Proj' arm brackets it there.
    Refuse{} -> printWithLayout e
    _ -> surround (printWithLayout e) "(" ")"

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
  -- `align`: the later lines of what is bracketed have to stay under its first
  -- line, which the opening bracket pushes one column to the right. It applies
  -- to every operand that is bracketed here, so to any open-tailed operand of
  -- AND, OR, RAND and ROR and to the expression of `#ASSERT REFUSED`, and it
  -- changes nothing for a layout that already indents from its own keyword
  -- (BRANCH, CONSIDER and LET do) or that has no later lines. An obligation's
  -- lines are read from its own PARTY ('L4.Parser.obligation'), so bracketed as
  -- an operand of RAND or ROR with its lines at the enclosing column,
  -- `(PARTY Buyer` then `MUST pay ...`, it did not parse.
  | openTailed (carameliseNode e) = surround (align (printWithLayout e)) "(" ")"
  | otherwise                     = printWithLayout e

-- | Does the expression print with an OPEN TAIL: a comma list, a clause list, a
-- binding group, or a grouping that a connective after it would join? See
-- 'parensIfOpenTailed'; the caller applies `carameliseNode` first, so that the
-- classification is of what is printed.
openTailed :: Expr a -> Bool
openTailed = \ case
  -- Grouping, not tails: a connective nested in a chain of a DIFFERENT
  -- connective. See the note on 'parensIfOpenTailed' — bare, these re-associate
  -- silently.
  And{}         -> True
  Or{}          -> True
  RAnd{}        -> True
  ROr{}         -> True
  Implies{}     -> True
  App _ _ (_:_) -> True  -- `f OF x, y` — comma-separated, open-ended
  AppNamed{}    -> True  -- `R WITH a IS 1` — open field list
  Concat{}      -> True  -- comma list
  List{}        -> True  -- comma list
  Consider{}    -> True  -- open branch list
  MultiWayIf{}  -> True  -- open arm list
  IfThenElse{}  -> True  -- the ELSE branch keeps consuming
  Regulative{}  -> True  -- open WITHIN/HENCE/LEST clause list
  LetIn{}       -> True  -- the IN body keeps consuming
  Where{}       -> True  -- open local-declaration block
  Lam{}         -> True  -- the YIELD body keeps consuming
  Breach _ Nothing Nothing -> False -- a bare BREACH is an atom
  Breach{}      -> True  -- open BY/BECAUSE clauses
  Refuse{}      -> False -- REFUSE plus a literal: no open tail
  -- `NOT` binds LOOSER than the connectives, not tighter: measured,
  -- `NOT TRUE AND FALSE` evaluates as `NOT (TRUE AND FALSE)`. So a negated
  -- conjunct is always bracketed — inheriting the operand's tail was not
  -- enough, and `(NOT TRUE) OR TRUE` silently became `NOT (TRUE OR TRUE)`.
  Not{}         -> True
  Post{}        -> True  -- three juxtaposed arguments
  Event{}       -> True
  _             -> False

-- | An obligation that is a value, a result: the residual of a @#TRACE@, or an
-- obligation in a constructor or a list. It prints on one line when it can.
-- When a part of it holds a hard line break (for example a BRANCH, a WHERE, a
-- LET, a CONSIDER, an event, a record built WITH several fields, the inputs of a
-- lambda, or a string with a line break in it; not a BREACH, which in a HENCE or
-- LEST prints on one line), the 'Prettyprinter.group' cannot
-- flatten, and each part (the PARTY, the action, WITHIN, HENCE and LEST) stands
-- on a line of its own, aligned under the PARTY, where 'L4.Parser.obligation'
-- reads each part from.
--
-- On one line an obligation has no column to keep. On lines it has one: in a
-- result an obligation often starts partway along a line, after the @AND@ of a
-- 'Lazy.ValROp' or a comma in a list, so a chain of obligations on lines would
-- be indented further at each link, and the text would grow with the square of
-- its length.
--
-- An operand of its HENCE or LEST is in brackets as 'parensIfClause' says, so
-- that on one line the LEST that follows it is not read as its own. A HENCE
-- that a LEST follows is bracketed by 'parensIfNeeded', as the 'Regulative' arm
-- brackets it, which leaves bare only a literal, a name (FULFILLED included), a
-- call without arguments and a REFUSE, none of which has a tail for the LEST to
-- join: the LEST after a WHERE or a BRANCH on lines of its own is read as a
-- clause of the last rule inside it.
--
-- An obligation whose last clause (its LEST, or its HENCE when it has no LEST)
-- is a call with arguments, or ends in one (the last arm of a BRANCH, the last
-- definition of a WHERE, the body of a LET), prints that clause bare, and as an
-- item of a list the comma after the obligation is taken for another argument
-- of the call, as on main. Bracketing a call under a HENCE would undo the
-- example of a lambda passed as the argument of a call in a HENCE; that reason
-- covers a call under a HENCE, and not a call under a LEST or the ones that end
-- a BRANCH, a WHERE or a LET, which 'parensIfClause' leaves bare as well. An IF
-- ... ELSE and a CONSIDER that end in a call are bracketed, and read back. The
-- same limit applies to an obligation that is not the last field of a record
-- printed with its field names ('fieldPair'): a comma follows it, and the text
-- read back fails with a parse error at the next @IS@. @l4 run@ does not print
-- that record, but @l4 coverage@ does, for the witness of a decision
-- (@LSP.L4.Analysis.Coverage@, which the command runs), and so do the editor's
-- result panel (@LSP.L4.Inspector@) and the @prettyText@ of the JSON API
-- (@L4.API@): that is where the limit shows.
--
-- The 'Prettyprinter.group' here, and the one round a 'Lazy.ValROp', flatten
-- every soft line break inside them. A part that has to stay on lines (a WHERE,
-- an event, the inputs of a lambda), or whose text holds a line break (a
-- breach, a string), has to use 'vcatHard' or 'prettyTextHard' and not @vcat@,
-- @vsep@ or 'pretty': a hard break fails the flattening and the group keeps its
-- lines.
--
-- Not covered: a list of obligations that each hold a part on lines of their
-- own (a BRANCH in the HENCE, say), which still takes the square of its length.
prettyResidualObligation
  :: (LayoutPrinter p, LayoutPrinter a, LayoutPrinter t, LayoutPrinterWithName n)
  => p -> a -> Maybe t -> Maybe (Expr n) -> Maybe (Expr n) -> Doc ann
prettyResidualObligation = prettyObligationWith (Prettyprinter.group . align . vsep)

-- | A residual @AND@ or @OR@. The operands go on one line when they can, and an
-- operand that something follows on its line is in brackets when it would
-- otherwise take what follows into its own text:
--
-- * An obligation always ends in a clause, its LEST or its HENCE, and the
--   @AND@ or @OR@ after it is read as part of that clause's expression, a name
--   like @HENCE FULFILLED@ included: @... HENCE FULFILLED AND PARTY Bob ...@
--   reads as @HENCE (FULFILLED RAND (PARTY Bob ...))@, and a rule that was
--   fulfilled by Bob's payment is then breached. As in 'parensIfOpenTailed',
--   the later lines of what is bracketed stay under its first line.
-- * An operand that is still an expression is in brackets by the rule that
--   brackets the operands of RAND and ROR in an expression ('openTailed') when
--   something follows it.
-- * An @AND@ inside an @OR@, or an @OR@ inside an @AND@, on either side, is in
--   brackets wherever it stands, the last operand included, so that the
--   grouping shows: the parser binds RAND tighter than ROR, so
--   @c AND a OR b@ reads as @(c RAND a) ROR b@. This holds for an operand that
--   is a value and for one that is still an expression, which an untraced
--   result has. An @AND@ inside an @AND@, and an @OR@ inside an @OR@, are one
--   chain.
--
-- The last operand of the outermost operation has nothing after it in the
-- operation, and is not bracketed for that; in a list, a comma follows it, which
-- an operand that is, or ends in, a call with arguments takes for another
-- argument, as 'prettyResidualObligation' says.
prettyResidualOp
  :: LayoutPrinter a
  => Bool -> RBinOp -> Either RExpr (Lazy.Value a) -> Either RExpr (Lazy.Value a) -> Doc ann
prettyResidualOp followed op l r = Prettyprinter.group $ align $ link followed l r
  where
    -- A link of the chain that this operator makes. Only the whole chain is
    -- aligned: a link inside it is a group and not an @align@, because it
    -- starts at the column the whole is aligned at (on a line of its own when
    -- its parent breaks, and on its parent's line when its parent is flat, and
    -- so is it). An @align@ in every link made laying out a chain of N take the
    -- square of N: before this layout, ResidualPrintScaleSpec measured 29 MB
    -- for 128 links and 439 MB for 512, a factor of 15.
    link isFollowed' l' r' = vsep
      [ operand True l'
      , case op of ValROr -> "OR"; ValRAnd -> "AND"
      , operand isFollowed' r'
      ]
    operand isFollowed x = case x of
      Right (Lazy.ValROp _env op' l' r')
        | sameOp op op' -> Prettyprinter.group (link isFollowed l' r')
        | otherwise -> bracketed (prettyResidualOp False op' l' r')
      Right Lazy.ValObligation{} | isFollowed -> bracketed (printWithLayout x)
      Left e
        | otherKind (carameliseNode e) -> bracketed (printWithLayout x)
        | isFollowed, openTailed (carameliseNode e) -> bracketed (printWithLayout x)
      _ -> printWithLayout x
    bracketed d = surround (align d) "(" ")"
    otherKind = \ case
      RAnd{} -> isOr
      ROr{} -> not isOr
      _ -> False
    isOr = case op of ValROr -> True; ValRAnd -> False
    sameOp ValROr ValROr = True
    sameOp ValRAnd ValRAnd = True
    sameOp _ _ = False

-- | The operand of a HENCE or LEST, in brackets as the 'Regulative' arm of the
-- 'Expr' printer brackets it ('parensIfNeeded') when what follows it on one line
-- could be read as part of it: a rule, an IF, a BREACH with BY or BECAUSE, and a
-- RAND or ROR, each of which has a tail that a LEST, or an @AND@ or @OR@, joins,
-- which parses, and means something else; and a CONSIDER, whose branches take
-- the comma after the obligation, in a list, for a separator. Any other operand
-- is printed bare: a name, a WHERE, a BRANCH, a LET and a call, say. A HENCE
-- that a LEST follows is bracketed by 'parensIfNeeded' instead, which leaves
-- bare only a literal, a name, a call without arguments and a REFUSE
-- ('prettyObligationWith').
parensIfClause :: LayoutPrinterWithName n => Expr n -> Doc ann
parensIfClause e = case carameliseNode e of
  Regulative{} -> parensIfNeeded e
  IfThenElse{} -> parensIfNeeded e
  Consider{} -> parensIfNeeded e
  Breach _ Nothing Nothing -> printWithLayout e
  Breach{} -> parensIfNeeded e
  RAnd{} -> parensIfNeeded e
  ROr{} -> parensIfNeeded e
  _ -> printWithLayout e

-- | The parts of an obligation (its PARTY, action, WITHIN, HENCE and LEST),
-- joined by the given layout.
prettyObligationWith
  :: (LayoutPrinter p, LayoutPrinter a, LayoutPrinter t, LayoutPrinterWithName n)
  => ([Doc ann] -> Doc ann) -> p -> a -> Maybe t -> Maybe (Expr n) -> Maybe (Expr n) -> Doc ann
prettyObligationWith joinParts p a t f l =
  joinParts $
    [ "PARTY" <+> printWithLayout p
    , printWithLayout a
    ]
    <> mprint "WITHIN" t
    <> foldMap (\ x -> ["HENCE" <+> (if isJust l then parensIfNeeded x else parensIfClause x)]) f
    <> foldMap (\ x -> ["LEST" <+> parensIfClause x]) l

mprint :: (Foldable t, LayoutPrinter a) => Doc ann -> t a -> [Doc ann]
mprint kw = foldMap \x -> [kw <+> printWithLayout x]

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
-- expression was the value (@paint (EXACTLY red)@ printed as @paint red@
-- would change which colour discharges the obligation). So the printer keeps
-- @EXACTLY@ for exactly those pinned patterns whose source WROTE it, read back
-- off the concrete syntax with 'exactlyKeywordRange'.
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

-- | Print a LocalDecl in LET context (without DECIDE keyword and without type signature)
-- Uses "BE" as the binding keyword in honour of The Beatles' "Let It Be"
printLetBinding :: LayoutPrinterWithName a => LocalDecl a -> Doc ann
printLetBinding = \ case
  LocalDecide _ (MkDecide _ _tySig appForm expr) ->
    Prettyprinter.group $ printWithLayout appForm <+> "BE" <+> Prettyprinter.align (printWithLayout expr)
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
    -- `parensIfNeeded` on the arguments: constructor application in a pattern
    -- is juxtaposition, so `PAIR (PAIR a b) (PAIR c d)` flattened to
    -- `PAIR PAIR a b PAIR c d` still parses — as a six-argument application of
    -- PAIR, which then fails arity checking. The corpus writes the brackets.
    PatApp _ n pats -> printWithLayout n <> hang 2 case pats of
      [] -> mempty
      pats'@(_:_) -> space <> vsep (fmap parensIfNeeded pats')
    -- The operands of a cons are bracketed on the same rule. The head needs it
    -- when it is an EXACTLY, or ends in one, since the expression takes in the
    -- rest of the cons: `(EXACTLY 1) FOLLOWED BY rest` printed bare as `EXACTLY 1
    -- FOLLOWED BY rest`, which checks and means `EXACTLY (1 FOLLOWED BY rest)`.
    -- So does a head that is a cons: bare, `(a FOLLOWED BY b) FOLLOWED BY rest`
    -- reads back as `a FOLLOWED BY (b FOLLOWED BY rest)`, which matches a list of
    -- two or more.
    PatCons _ patHead patTail -> parensIfNeeded patHead <+> "FOLLOWED BY" <+> parensIfNeeded patTail
    PatExpr _ expr -> "EXACTLY" <+> printWithLayout expr
    PatLit _ lit -> printWithLayout lit

  -- A pattern as one argument of a constructor or one operand of a cons: in
  -- brackets, unless it is a name, a literal or a constructor alone. The
  -- arguments are joined by a soft line break, which a 'Prettyprinter.group'
  -- makes a space, so without them an argument reads as one with those after it:
  -- `transfer (EXACTLY 100) recipient` as `transfer EXACTLY 100 recipient`, in
  -- which EXACTLY takes `100 recipient`. `align`: the later lines of a pattern
  -- that holds a hard break stay under its first.
  parensIfNeeded :: LayoutPrinterWithName a => Pattern a -> Doc ann
  parensIfNeeded p = case p of
    PatVar{}      -> printWithLayout p
    PatLit{}      -> printWithLayout p
    PatApp _ _ [] -> printWithLayout p
    _             -> surround (align (printWithLayout p)) "(" ")"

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

instance LayoutPrinterWithName a => LayoutPrinter (NlgFragment a) where
  printWithLayout = \ case
    MkNlgText _ t -> pretty t
    MkNlgRef  _ n -> "%" <> printWithLayout n <> "%"

instance (LayoutPrinter a, LayoutPrinter b) => LayoutPrinter (Either a b) where
  printWithLayout = either printWithLayout printWithLayout

instance LayoutPrinter a => LayoutPrinter (Lazy.Value a) where
  printWithLayout = \ case
    Lazy.ValNumber i               -> pretty (prettyRatio i)
    Lazy.ValString t               -> surround (prettyTextHard $ escapeStringLiteral t) "\"" "\""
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
    Lazy.ValNullaryBuiltinFun{}    -> "<builtin-function>"
    Lazy.ValUnaryBuiltinFun{}      -> "<builtin-function>"
    Lazy.ValBinaryBuiltinFun{}     -> "<function>"
    Lazy.ValTernaryBuiltinFun{}    -> "<builtin-function>"
    Lazy.ValPartialTernary{}       -> "<partial-function>"
    Lazy.ValPartialTernary2{}      -> "<partial-function>"
    Lazy.ValAssumed r              -> printWithLayout r
    Lazy.ValUnappliedConstructor r -> printWithLayout r
    Lazy.ValConstructor r vs       -> printWithLayout r <> case vs of
      [] -> mempty
      vals@(_:_) -> space <> "OF" <+> hsep (punctuate comma (fmap parensIfNeeded vals))
    Lazy.ValEnvironment _env       -> "<environment>"
    -- `vcatHard`, not `vcat`, here and in the 'ReasonForBreach' printer, for
    -- the reason given at `Where`: a breach can be an operand of a 'Lazy.ValROp'.
    Lazy.ValBreached reason        -> vcatHard
      [ "DEONTIC BREACHED:"
      , indent 2 $ printWithLayout reason
      ]
    Lazy.ValObligation _env p a t f l -> case t of
      Left te -> prettyResidualObligation p a te (Just f) l
      Right tv -> prettyResidualObligation p a (Just tv) (Just f) l
    -- The operands go on one line when they can, as @l AND r@. When one holds
    -- a line break, each goes on a line of its own, at the column where the
    -- @AND@ or @OR@ began: that keeps the text linear in the number of operands
    -- (an operand that began where the one before ended would indent a chain
    -- further at each link), and keeps them under the item of a list or the
    -- argument of a constructor that holds them. What is in brackets, and why,
    -- is said at 'prettyResidualOp'.
    Lazy.ValROp _env op l r -> prettyResidualOp False op l r
  parensIfNeeded :: Lazy.Value a -> Doc ann
  parensIfNeeded v = case v of
    Lazy.ValNumber{}               -> printWithLayout v
    Lazy.ValString{}               -> printWithLayout v
    Lazy.ValDate{}                 -> printWithLayout v
    Lazy.ValTime{}                 -> printWithLayout v
    Lazy.ValDateTime{}             -> printWithLayout v
    Lazy.ValNil                    -> "EMPTY"
    Lazy.ValClosure{}              -> printWithLayout v
    Lazy.ValUnappliedConstructor{} -> printWithLayout v
    Lazy.ValAssumed{}              -> printWithLayout v
    Lazy.ValConstructor r []       -> printWithLayout r
    _ -> surround (printWithLayout v) "(" ")"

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
    BinOpDatetimeFromText -> "DATETIME_FROM_TEXT"

instance LayoutPrinter a => LayoutPrinter (ReasonForBreach a) where
  printWithLayout = \ case
    DeadlineMissed ev'party ev'action ev'time party action deadline effective -> vcatHard $
      [ "party"
      , i2 $ printWithLayout ev'party
      , "who did action"
      , i2 $ printWithLayout ev'action
      , "at"
      , i2 $ pretty (prettyRatio ev'time)
      , "surpassed the deadline of party"
      , i2 $ printWithLayout party
      , "who had to do obligatory action"
      , i2 $ printWithLayout action
      , "before their deadline, which was at"
      , i2 $ pretty (prettyRatio deadline)
      ]
      -- an obligation entered after its own deadline failed when it was
      -- entered, not before it existed
      <> if effective > deadline
           then [ "but was only entered at, and so failed at"
                , i2 $ pretty (prettyRatio effective) ]
           else []
      where i2 = indent 2
    ExplicitBreach mParty mReason _ -> vcatHard $
      [ "BREACH" ]
      <> maybe [] (\p -> [ "BY" <+> printWithLayout p ]) mParty
      <> maybe [] (\r -> [ "BECAUSE" <+> printWithLayout r ]) mReason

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
  -- name: a function written `LESS` in backticks printed as `DECIDE LESS a b
  -- IS`, which the parser rejects with "unexpected LESS, expecting
  -- identifier". `LIST` is quoted like any other keyword; only a type's head
  -- prints it bare, see 'typeHead'.
  | Map.member n Lexer.keywords = quote n
  | otherwise = quoteUnlessIdentifier n

-- | 'quoteIfNeeded' for every reason but being a keyword: a name that is not
-- made of letters, digits and underscores, or does not start with a letter.
-- The name of a built-in, and the seed of an inference variable, are printed
-- with this one: neither is text a user wrote, so neither has backticks of its
-- own to keep.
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
-- Unlike for @AND@ and @OR@, the grouping can change the answer: the evaluator
-- reduces two breaches to one only when they are the two sides of the same
-- @RAND@ or @ROR@. Printed without its brackets,
-- @(rent ROR repairs) ROR inspection@ re-parses as a different contract.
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

-- | 'vcat' whose line breaks cannot be flattened away.
--
-- Prettyprinter's 'vcat'/'vsep' separators are @FlatAlt Line _@: inside a
-- 'group' (which 'prettyConj' introduces, and which
-- @layoutPretty (LayoutOptions Unbounded)@ always resolves in favour of the
-- flattened branch) they collapse to nothing or to a space, jamming the lines
-- together. A break the layout parser needs is a 'hardline', which 'flatten'
-- turns into a failure, so 'group' keeps the vertical rendering.
vcatHard :: [Doc ann] -> Doc ann
vcatHard = concatWith (\ x y -> x <> hardline <> y)

-- | 'pretty' for a text that may hold line breaks, which a group keeps: 'pretty'
-- turns each into a soft @line@, which a group flattens to a space. Outside a
-- group the text is the same as 'pretty''s.
prettyTextHard :: Text -> Doc ann
prettyTextHard = vcatHard . fmap pretty . Text.splitOn "\n"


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

tryLoadTZ :: String -> IO (Maybe TZ.TZ)
tryLoadTZ name =
  (Just <$> TZ.loadTZFromDB name) `catch` \(_ :: SomeException) ->
    -- Fall back to the embedded timezone database when the system DB is unavailable.
    pure $ TZAll.tzByLabel <$> TZAll.fromTZName (TE.encodeUtf8 (Text.pack name))
