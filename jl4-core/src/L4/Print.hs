module L4.Print where

import Base
import qualified Base.Map as Map
import qualified Base.Set as Set
import qualified Base.Text as Text
import L4.Evaluate.ValueLazy as Lazy
import L4.Syntax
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

type LayoutPrinterWithName name = (LayoutPrinter name, HasName name)

instance LayoutPrinter Name where
  printWithLayout n = printWithLayout (rawName n)

instance LayoutPrinter Resolved where
  printWithLayout r = printWithLayout (getActual r)

instance LayoutPrinter RawName where
  printWithLayout = \ case
    NormalName t -> pretty $ quoteIfNeeded t
    QualifiedName qs t -> pretty t <+> parens ("qualified at section" <+> pretty (Text.intercalate "." $ NE.toList qs))
    PreDef t -> pretty $ quoteIfNeeded t

instance LayoutPrinterWithName a => LayoutPrinter (Type' a) where
  printWithLayout = \ case
    Type _ -> "TYPE"
    TyApp _ n ps -> printWithLayout n <> case ps of
      [] -> mempty
      params@(_:_) -> space <> "OF" <+> hsep (punctuate comma (fmap printWithLayout params))
    Fun _ args ty ->
      "FUNCTION FROM" <+> hsep (punctuate (space <> "AND") (fmap printWithLayout args))
        <+> "TO" <+> printWithLayout ty
    Forall _ vals ty -> "FOR ALL" <+> hsep (punctuate (space <> "AND") (fmap printWithLayout vals))
        <+> printWithLayout ty
    InfVar _ raw uniq -> printWithLayout raw <> pretty uniq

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
  TyApp _ n ps    -> docText (printWithLayout n) : concatMap collectTypeNameTexts ps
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
  TyApp _ n ps -> printWithLayout n <> case ps of
    [] -> mempty
    params@(_ : _) -> space <> "OF" <+> hsep (punctuate comma (fmap (goDisplayTy m) params))
  Fun _ args ty' ->
    "FUNCTION FROM" <+> hsep (punctuate (space <> "AND") (fmap (goDisplayTy m . ontType) args))
      <+> "TO" <+> goDisplayTy m ty'
  Forall _ vals ty' ->
    "FOR ALL" <+> hsep (punctuate (space <> "AND") (fmap printWithLayout vals)) <+> goDisplayTy m ty'
  InfVar _ _ uniq -> pretty (Map.findWithDefault "_" uniq m)
  where
    ontType (MkOptionallyNamedType _ _ t) = t

-- We currently have no syntax for actual names occurring here
instance LayoutPrinterWithName a => LayoutPrinter (OptionallyNamedType a) where
  printWithLayout = \ case
    MkOptionallyNamedType _ _ ty ->
      printWithLayout ty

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
      (printWithLayout n <> case ns of
        [] -> mempty
        _ -> space <> hsep (fmap printWithLayout ns)
      ) <>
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
        _:_ -> space <> "HAS" <+> vsep (punctuate comma $ fmap printWithLayout fields)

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
    (i, MkSection _ Nothing _ ds)    ->
      vcat (map (printWithLayout . (i + 1 ,)) ds)
    (i, MkSection _ name maka ds) ->
      vcat $
        [ pretty (replicate i '§') <+>
          case maka of
            Nothing  -> maybe mempty printWithLayout name
            Just aka -> maybe mempty printWithLayout name <+> printWithLayout aka
        ]
        <> case ds of
          [] -> mempty
          _ -> map (printWithLayout . (i + 1 ,)) ds

instance LayoutPrinterWithName a => LayoutPrinter (Module  a) where
  printWithLayout = \ case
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
    Proj       _ e1@Refuse{} n ->
      surround (printWithLayout e1) "(" ")" <> "'s" <+> printWithLayout n
    Proj       _ e1 n ->
      parensIfNeeded e1 <> "'s" <+> printWithLayout n
    Var        _ n ->
      printWithLayout n
    Lam        _ given expr ->
      printWithLayout given <+> "YIELD" <+> printWithLayout expr
    App        _ n es -> printWithLayout n <> case es of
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
          printWithLayout n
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
    -- `vcatHard`, not `vcat`: a group flattens a plain `vcat` to nothing, and
    -- a hard break keeps the lines ('prettyResidualObligation'). Outside a
    -- group `vcatHard` prints the same as `vcat`.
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
    -- `vcatHard`, not `vcat`, for the reason given at `Where`.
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
    Post _ e1 e2 e3 ->
      "POST" <+> printWithLayout e1 <+> printWithLayout e2 <+> printWithLayout e3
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
      Var _ n    -> printWithLayout n
      App _ n [] -> printWithLayout n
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
    PatApp _ n pats -> printWithLayout n <> hang 2 case pats of
      [] -> mempty
      pats'@(_:_) -> space <> vsep (patternArguments pats')
    -- A head that is itself a @FOLLOWED BY@ or an @EXACTLY@, or a constructor
    -- whose last argument is an @EXACTLY@, is in brackets: bare, @(a FOLLOWED BY
    -- b) FOLLOWED BY rest@ reads back as @a FOLLOWED BY (b FOLLOWED BY rest)@,
    -- which matches a list of two or more, @(EXACTLY 1) FOLLOWED BY rest@ as an
    -- @EXACTLY@ of @1 FOLLOWED BY rest@, and @(Pair a (EXACTLY 1)) FOLLOWED BY
    -- rest@ as @Pair a (EXACTLY (1 FOLLOWED BY rest))@. Another constructor at the
    -- head needs none. Nor does the tail: @FOLLOWED BY@ groups to the right, so
    -- an @EXACTLY@ at the end of it is last, and a tail that is a @FOLLOWED BY@
    -- has its own head in brackets in the same way.
    PatCons _ patHead patTail -> bracketedHead patHead <+> "FOLLOWED BY" <+> printWithLayout patTail
      where
        bracketedHead = \ case
          h@PatCons {} -> surround (align (printWithLayout h)) "(" ")"
          h@PatExpr {} -> surround (align (printWithLayout h)) "(" ")"
          h@(PatApp _ _ args@(_:_)) | PatExpr {} <- last args -> surround (align (printWithLayout h)) "(" ")"
          h -> printWithLayout h
    PatExpr _ expr -> "EXACTLY" <+> printWithLayout expr
    PatLit _ lit -> printWithLayout lit

-- | The arguments of a constructor pattern, each in the form 'L4.Parser.patApp'
-- reads as one argument: a literal, a name, or a pattern in brackets.
--
-- The arguments are joined by a soft line break, which becomes a space where a
-- 'Prettyprinter.group' flattens it, as the one round a rule in an expression
-- does (the 'Regulative' case of 'printWithLayout' for an 'Expr'). Printed on
-- one line, an argument that has parts of its own reads as one with the
-- arguments after it: @transfer (EXACTLY 100) recipient@ comes back as
-- @transfer EXACTLY 100 recipient@, in which @EXACTLY@ takes @100 recipient@,
-- and @pay (Cash 100) recipient@ as three arguments. So an argument that is a
-- constructor with arguments, a @FOLLOWED BY@, or an @EXACTLY@ with another
-- argument after it, is in brackets. An @EXACTLY@ that is the last argument
-- needs none: the @WITHIN@, @PROVIDED@, @HENCE@ or @LEST@ that follows an
-- action, or the @THEN@ that follows the pattern of a branch, ends it.
patternArguments :: LayoutPrinterWithName a => [Pattern a] -> [Doc ann]
patternArguments pats = zipWith argument [1 :: Int ..] pats
  where
    lastPlace = length pats
    argument place = \ case
      p@(PatApp _ _ (_:_)) -> bracketed p
      p@PatCons {} -> bracketed p
      p@PatExpr {} | place < lastPlace -> bracketed p
      p -> printWithLayout p
    bracketed p = surround (align (printWithLayout p)) "(" ")"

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

instance LayoutPrinter a => LayoutPrinter (ReasonForBreach a) where
  printWithLayout = \ case
    DeadlineMissed ev'party ev'action ev'time party action deadline -> vcatHard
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
      where i2 = indent 2
    ExplicitBreach mParty mReason -> vcatHard $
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
quoteIfNeeded n = case Text.uncons n of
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

scanROr :: HasName a => Expr a -> [Expr a]
scanROr = scanOp \case
  ROr _ e1 e2 -> \t -> snd t e1 e2
  _ -> fst

scanRAnd :: HasName a => Expr a -> [Expr a]
scanRAnd = scanOp \case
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
