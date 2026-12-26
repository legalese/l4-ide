module L4.TypeCheck.Annotation where

import Base
import qualified Base.Text as Text
import qualified Data.List as List
import qualified Data.Map.Strict as Map
import Data.Char (isAlpha, isAlphaNum, isSpace)
import L4.Names (SectionBinderDecl (..))
import L4.TypeCheck.Types
import L4.Annotation
import L4.Lexer
import L4.Syntax
import Optics

resolveNlgAnnotation ::
  (HasAnno a, AnnoToken a ~ PosToken, AnnoExtra a ~ Extension) =>
  a ->
  Check a
resolveNlgAnnotation a = do
  -- The other-language renderings resolve too. They are promoted into the
  -- default slot by 'L4.Nlg.selectLanguage' at render time, and a slot splice
  -- keys on the 'Unique' of each @%parameter%@ reference — a rendering left
  -- parsed has none, so under @--lang he@ every slot fell back to the bare name.
  alts <- traverse resolveOne (a ^. annoOf % annNlgAlts)
  let a' = a & annoOf % annNlgAlts .~ alts
  case a' ^. annoOf % annNlg of
    Nothing -> pure a'
    Just nlgM -> do
      resolvedNlg <- resolveOne nlgM
      setAnnNlg resolvedNlg a'
 where
  resolveOne nlgM = case nlgM of
    MkInvalidNlg{} -> pure nlgM
    MkResolvedNlg{} -> pure nlgM
    -- The tag travels with the annotation through resolution: a
    -- resolved Hebrew rendering is still a Hebrew rendering.
    MkParsedNlg ann mtag frags -> do
      resolvedFrags <- resolveNlgFragments frags
      pure $ MkResolvedNlg ann mtag resolvedFrags

-- | A sentence's fragments, resolved, except that a slot of the form @%_name%@
-- says that the input @name@ is left out of the sentence on purpose
-- (smucclaw\/l4-ide#1149), and is resolved as an 'omittedInput'.
--
-- Written without backticks, @%_name%@ is not a slot as far as the lexer is
-- concerned: @_name@ does not begin like an identifier, so it arrives as the three
-- fragments @%@, @_name@ and @%@, which are read together here. With backticks, an
-- input whose name has spaces is @%`_the name`%@, which is one slot of the
-- ordinary kind.
--
-- This function, 'omittedInput' and 'warnOmitsNoInput' are the whole of the
-- marker's recognition, and are all that has to go for the marker to (with the
-- warning's constructor in "L4.TypeCheck.Types"). What reads the sentence after
-- the checker sees an omitted slot as a 'MkNlgRef' to the input
-- ('L4.Nlg.isOmittedSlot'), so the sentence still mentions the input, and the
-- input is not added after it as "with [name]".
resolveNlgFragments :: [NlgFragment Name] -> Check [NlgFragment Resolved]
resolveNlgFragments = \case
  [] -> pure []
  open@(MkNlgText _ "%") : mid@(MkNlgText _ t) : close@(MkNlgText _ "%") : rest
    | "_" `Text.isPrefixOf` t, not (Text.any isSpace t) -> do
        omitted <- omittedInput (MkName emptyAnno (NormalName t))
        case omitted of
          Just r  -> (MkNlgRef emptyAnno r :) <$> resolveNlgFragments rest
          Nothing -> do
            warnOmitsNoInput mid t
            (:) <$> resolveNlgFragment open <*> resolveNlgFragments (mid : close : rest)
  f : rest -> (:) <$> resolveNlgFragment f <*> resolveNlgFragments rest

-- | Say that a marker, @%_name%@, leaves out nothing: the rule has no input
-- @name@, so it prints as written, and the input it was meant for is still added
-- after the sentence. Nothing else reports a mistake in the name: the fragments
-- are ordinary text as far as the lexer is concerned (the same kind of thing as
-- @lint\/spaced-nlg-slot@). Silent where something in scope is called @_name@:
-- an input that is literally called @_name@ is named with backticks, and the
-- marker is not about it.
warnOmitsNoInput :: NlgFragment Name -> Text -> Check ()
warnOmitsNoInput mid written
  | Just bare <- Text.stripPrefix "_" written
  , Just (c, _) <- Text.uncons bare
  , isAlpha c
  , Text.all (\ x -> isAlphaNum x || x == '_' || x == '\'') bare = do
      sameName <- lookupRawNameInEnvironment (NormalName written)
      when (null sameName) $
        addWarning (NlgOmitsNoInput bare (rangeOf mid))
  | otherwise = pure ()

-- | How a name is bound, where it is an input of a section @GIVEN@ that the rule
-- being checked sits under: a rule reads such an input as one of its own.
sectionInput :: Name -> Check (Maybe TermKind)
sectionInput input = do
  stack   <- asks (.sectionStack)
  binders <- asks (Map.findWithDefault [] (rawName input) . (.sectionBinderDecls))
  options <- lookupRawNameInEnvironment (rawName input)
  pure $ listToMaybe
    [ kind
    | binder <- binders
    , binder.sectionPath `List.isPrefixOf` stack
    , (_, original, KnownTerm _ kind) <- options
    , rangeOf original == rangeOf binder.binderName
    ]

-- | The input that a name of the form @_name@ leaves out: the input @name@, when
-- it is one of the rule's inputs, or of a section @GIVEN@ above the rule, and
-- nothing in scope is called @_name@ itself.
-- An input that is literally named @_name@ is an ordinary slot, so this
-- sees nothing there, and a slot that is not about an input of the rule is not
-- one that leaves anything out.
--
-- The reference keeps the name as it was written, @_name@, beside the input's own
-- name: 'L4.Nlg.isOmittedSlot' reads an omitted slot from the two names differing
-- by the underscore, and everything that prints a slot prints it as written.
omittedInput :: Name -> Check (Maybe Resolved)
omittedInput written = case Text.stripPrefix "_" (nameToText written) of
  Just bare | not (Text.null bare) -> do
    let MkName anno _ = written
        input = MkName anno (NormalName bare)
    sameName <- lookupRawNameInEnvironment (rawName written)
    options  <- lookupRawNameInEnvironment (rawName input)
    section  <- sectionInput input
    let kind
          | not (null [ () | (_, _, KnownTerm _ Local) <- options ]) = Just Local
          | otherwise                                                = section
    case kind of
      Just wanted | null sameName -> do
        (r, _) <- resolveTerm' (== wanted) input
        pure $ Just $ case r of
          -- A section's input is defined under the section's own name for it;
          -- the name the marker is compared with is the one written.
          Ref _ u (MkName originalAnno _) -> Ref written u (MkName originalAnno (NormalName bare))
          other                           -> other
      _ -> pure Nothing
  _ -> pure Nothing

resolveNlgFragment :: NlgFragment Name -> Check (NlgFragment Resolved)
resolveNlgFragment = \ case
  MkNlgText ann t -> pure $ MkNlgText ann t
  MkNlgRef ann n -> omittedInput n >>= \case
    Just r  -> pure $ MkNlgRef ann r
    Nothing -> resolveNlgSlot ann n

-- | An ordinary slot. It names an input of the rule, and a record's field or a
-- top-level rule of the same name is not what it means. An expression tells such
-- names apart by type; a slot has none, so the nearest binding wins.
resolveNlgSlot :: Anno -> Name -> Check (NlgFragment Resolved)
resolveNlgSlot ann n = do
    options <- lookupRawNameInEnvironment (rawName n)
    let kinds = [ kind | (_, _, KnownTerm _ kind) <- options ]
        wanted
          | Local `elem` kinds         = (== Local)
          | any (/= Selector) kinds    = (/= Selector)
          | otherwise                  = const True
    MkNlgRef ann . fst <$> resolveTerm' wanted n

resolveNlgAnnotationInResolved :: Resolved -> Check Resolved
resolveNlgAnnotationInResolved = traverseResolved resolveNlgAnnotation

nlgDecide :: Decide Resolved -> Check (Decide Resolved)
nlgDecide (MkDecide ann tySig appForm body) =
  MkDecide ann
    <$> nlgTypeSig tySig
    <*> nlgAppForm appForm
    <*> nlgExpr body

-- | The quantifier's filter, either spelling ('L4.Syntax.Filter').
nlgFilter :: Filter Resolved -> Check (Filter Resolved)
nlgFilter = \ case
  Who ann e   -> Who ann <$> nlgExpr e
  Whose ann e -> Whose ann <$> nlgExpr e

nlgAnchor :: Anchor Resolved -> Check (Anchor Resolved)
nlgAnchor = \ case
  AnchorAt ann e -> AnchorAt ann <$> nlgExpr e
  a              -> pure a

nlgDeadline :: Deadline Resolved -> Check (Deadline Resolved)
nlgDeadline = \ case
  MkDeadline ann d ma -> MkDeadline ann <$> nlgExpr d <*> traverse nlgAnchor ma
  MkBefore ann e      -> MkBefore ann <$> nlgExpr e

nlgOpening :: Opening Resolved -> Check (Opening Resolved)
nlgOpening (MkOpening ann d ma) = MkOpening ann <$> nlgExpr d <*> traverse nlgAnchor ma

-- | An ending line ('L4.Syntax.Ending').
nlgEnding :: Ending Resolved -> Check (Ending Resolved)
nlgEnding = \ case
  EndsUpon ann acts next -> EndsUpon ann <$> traverse nlgAct acts <*> traverse nlgExpr next
  EndsOnDay ann day notice back next ->
    EndsOnDay ann <$> nlgLastDay day <*> traverse nlgAct notice <*> traverse nlgAct back <*> traverse nlgExpr next
  where
    nlgLastDay = \ case
      OnDay dann e       -> OnDay dann <$> nlgExpr e
      AfterLength dann e -> AfterLength dann <$> nlgExpr e
    nlgAct (MkEndingAct ann who (MkAction ann' modal rule provided) opens due) = do
      who' <- case who of
        OneParty pann e -> OneParty pann <$> nlgExpr e
        AnyParty pann   -> pure (AnyParty pann)
      rule' <- nlgPattern rule
      provided' <- traverse nlgExpr provided
      MkEndingAct ann who' (MkAction ann' modal rule' provided') <$> traverse nlgOpening opens <*> traverse nlgDeadline due

nlgExpr :: Expr Resolved -> Check (Expr Resolved)
nlgExpr = \ case
    And ann e1 e2 -> do
      e1' <- nlgExpr e1
      e2' <- nlgExpr e2
      pure $ And ann e1' e2'
    Or ann e1 e2 -> do
      e1' <- nlgExpr e1
      e2' <- nlgExpr e2
      pure $ Or ann e1' e2'
    RAnd ann e1 e2 -> do
      e1' <- nlgExpr e1
      e2' <- nlgExpr e2
      pure $ RAnd ann e1' e2'
    ROr ann e1 e2 -> do
      e1' <- nlgExpr e1
      e2' <- nlgExpr e2
      pure $ ROr ann e1' e2'
    Implies ann e1 e2 -> do
      e1' <- nlgExpr e1
      e2' <- nlgExpr e2
      pure $ Implies ann e1' e2'
    Equals ann e1 e2 -> do
      e1' <- nlgExpr e1
      e2' <- nlgExpr e2
      pure $ Equals ann e1' e2'
    Not ann e -> do
      e' <- nlgExpr e
      pure $ Not ann e'
    Plus ann e1 e2 -> do
      e1' <- nlgExpr e1
      e2' <- nlgExpr e2
      pure $ Plus ann e1' e2'
    Minus ann e1 e2 -> do
      e1' <- nlgExpr e1
      e2' <- nlgExpr e2
      pure $ Minus ann e1' e2'
    Times ann e1 e2 -> do
      e1' <- nlgExpr e1
      e2' <- nlgExpr e2
      pure $ Times ann e1' e2'
    DividedBy ann e1 e2 -> do
      e1' <- nlgExpr e1
      e2' <- nlgExpr e2
      pure $ DividedBy ann e1' e2'
    Modulo ann e1 e2 -> do
      e1' <- nlgExpr e1
      e2' <- nlgExpr e2
      pure $ Modulo ann e1' e2'
    Cons ann e1 e2 -> do
      e1' <- nlgExpr e1
      e2' <- nlgExpr e2
      pure $ Cons ann e1' e2'
    Leq ann e1 e2 -> do
      e1' <- nlgExpr e1
      e2' <- nlgExpr e2
      pure $ Leq ann e1' e2'
    Lt ann e1 e2 -> do
      e1' <- nlgExpr e1
      e2' <- nlgExpr e2
      pure $ Lt ann e1' e2'
    Gt ann e1 e2 -> do
      e1' <- nlgExpr e1
      e2' <- nlgExpr e2
      pure $ Gt ann e1' e2'
    Geq ann e1 e2 -> do
      e1' <- nlgExpr e1
      e2' <- nlgExpr e2
      pure $ Geq ann e1' e2'
    Proj ann e1 n -> do
      e1' <- nlgExpr e1
      n' <- resolveNlgAnnotationInResolved n
      pure $ Proj ann e1' n'
    Var ann v -> do
      v' <- resolveNlgAnnotationInResolved v
      pure $ Var ann v'
    Lam ann sig body -> do
      -- Since the parameters in the lambda bring new variables into
      -- scope, we have to resolve the annotations when checking the 'Lam'
      -- case. Thus, we don't need to traverse it here again.
      pure $ Lam ann sig body
    App ann n ns -> do
      n' <- resolveNlgAnnotationInResolved n
      ns' <- traverse nlgExpr ns
      pure $ App ann n' ns'
    AppNamed ann n ns order -> do
      n' <- resolveNlgAnnotationInResolved n
      ns' <- traverse nlgNamedExpr ns
      pure $ AppNamed ann n' ns' order
    Update ann e ns target -> do
      e' <- nlgExpr e
      ns' <- traverse nlgNamedExpr ns
      pure $ Update ann e' ns' target
    Phrase ann es -> Phrase ann <$> traverse nlgExpr es
    IfThenElse ann b e1 e2 -> do
      b' <- nlgExpr b
      e1' <- nlgExpr e1
      e2' <- nlgExpr e2
      pure $ IfThenElse ann b' e1' e2'
    MultiWayIf ann es e -> do
      es' <- for es \(MkGuardedExpr ann' c f) -> do
        c' <- nlgExpr c
        f' <- nlgExpr f
        pure $ MkGuardedExpr ann' c' f'
      e' <- nlgExpr e
      pure $ MultiWayIf ann es' e'
    Regulative ann (MkDeonton ann'' subj (MkAction ann' modal rule provided) opens deadline mUntil mjoin followup lest) -> do
      subj' <- case subj of
        Party sann party -> Party sann <$> nlgExpr party
        Every sann mCast v mRoll mFilter ->
          Every sann mCast v <$> traverse nlgExpr mRoll <*> traverse nlgFilter mFilter
      rule' <- nlgPattern rule
      provided' <- traverse nlgExpr provided
      opens' <- traverse nlgOpening opens
      deadline' <- traverse nlgDeadline deadline
      let nlgJoin = \ case
            JoinOnce jann th d -> JoinOnce jann th <$> traverse nlgDeadline d
            JoinUpon jann ue d -> JoinUpon jann ue <$> traverse nlgDeadline d
      join' <- traverse nlgJoin mjoin
      until' <- traverse nlgEnding mUntil
      followup' <- traverse nlgExpr followup
      lest' <- traverse nlgExpr lest
      pure $ Regulative ann (MkDeonton ann'' subj' (MkAction ann' modal rule' provided') opens' deadline' until' join' followup' lest')
    Ended ann ends part next ->
      Ended ann <$> traverse nlgEnding ends <*> nlgExpr part <*> traverse nlgExpr next
    Consider ann e branches  -> do
      e' <- nlgExpr e
      -- Since the bindings in the branches bring new variables into
      -- scope, we have to resolve the annotations when checking the 'Consider'
      -- case. Thus, we don't need to traverse it here again.
      pure $ Consider ann e' branches
    expr@Lit{} -> do
      pure expr
    Percent ann expr -> do
      Percent ann <$> nlgExpr expr
    List ann es -> do
      es' <- traverse nlgExpr es
      pure $ List ann es'
    Where ann e lcl -> do
      -- Since the bindings in the 'LocalDecl' bring new variables into
      -- scope, we have to resolve the annotations when checking the 'Where'
      -- case. Thus, we don't need to traverse it here again.
      pure $ Where ann e lcl
    LetIn ann lcl e -> do
      -- Since the bindings in the 'LocalDecl' bring new variables into
      -- scope, we have to resolve the annotations when checking the 'LetIn'
      -- case. Thus, we don't need to traverse it here again.
      pure $ LetIn ann lcl e
    Event ann (MkEvent ann' e e1 e2 atFirst) -> do
      e' <- nlgExpr e
      e1' <- nlgExpr e1
      e2' <- nlgExpr e2
      pure $ Event ann (MkEvent ann' e' e1' e2' atFirst)
    Fetch ann e ->
      Fetch ann <$> nlgExpr e
    Env ann e ->
      Env ann <$> nlgExpr e
    Post ann e1 e2 e3 -> do
      e1' <- nlgExpr e1
      e2' <- nlgExpr e2
      e3' <- nlgExpr e3
      pure $ Post ann e1' e2' e3'
    Record ann mParty cell val isOfficial mHence -> do
      mParty' <- traverse nlgExpr mParty
      cell' <- nlgExpr cell
      val' <- nlgExpr val
      mHence' <- traverse nlgExpr mHence
      pure $ Record ann mParty' cell' val' isOfficial mHence'
    ReadCell ann mParty isOfficial mode cell -> do
      mParty' <- traverse nlgExpr mParty
      cell' <- nlgExpr cell
      pure $ ReadCell ann mParty' isOfficial mode cell'
    ReadNorm ann w mk mParty m con n b asOf -> do
      mParty' <- traverse nlgExpr mParty
      asOf' <- traverse nlgExpr asOf
      pure $ ReadNorm ann w mk mParty' m con n b asOf'
    Concat ann es -> do
      es' <- traverse nlgExpr es
      pure $ Concat ann es'
    AsString ann e ->
      AsString ann <$> nlgExpr e
    Breach ann mParty mReason -> do
      mParty' <- traverse nlgExpr mParty
      mReason' <- traverse nlgExpr mReason
      pure $ Breach ann mParty' mReason'
    Refuse ann msg -> Refuse ann <$> nlgExpr msg
    Inert ann txt ctx -> pure $ Inert ann txt ctx
    Lifecycle ann p -> pure $ Lifecycle ann p

nlgPattern :: Pattern Resolved -> Check (Pattern Resolved)
nlgPattern = \ case
  PatVar ann n ->
    PatVar ann
      <$> resolveNlgAnnotationInResolved n
  PatApp ann n pats ->
    PatApp ann
      <$> resolveNlgAnnotationInResolved n
      <*> traverse nlgPattern pats
  PatCons ann pat pats ->
    PatCons ann
      <$> nlgPattern pat
      <*> nlgPattern pats
  PatExpr ann expr -> pure $ PatExpr ann expr
  PatLit ann lit -> pure $ PatLit ann lit
nlgLocalDecl :: LocalDecl Resolved -> Check (LocalDecl Resolved)
nlgLocalDecl = \ case
  LocalDecide ann decide ->
    LocalDecide ann
      <$> nlgDecide decide
  LocalAssume ann assume ->
    LocalAssume ann
      <$> nlgAssume assume

nlgAssume :: Assume Resolved -> Check (Assume Resolved)
nlgAssume = \ case
  MkAssume ann tySig appForm mTy mTypically ->
    MkAssume ann
      <$> nlgTypeSig tySig
      <*> nlgAppForm appForm
      <*> traverse nlgType mTy
      <*> traverse nlgExpr mTypically

nlgNamedExpr :: NamedExpr Resolved -> Check (NamedExpr Resolved)
nlgNamedExpr = \ case
  MkNamedExpr ann n expr ->
    MkNamedExpr ann
      <$> resolveNlgAnnotationInResolved n
      <*> nlgExpr expr

nlgAppForm :: AppForm Resolved -> Check (AppForm Resolved)
nlgAppForm (MkAppForm ann n ns maka) =
  MkAppForm ann
    <$> resolveNlgAnnotationInResolved n
    <*> traverse resolveNlgAnnotationInResolved ns
    <*> traverse nlgAka maka

-- | The @AKA@'s own annotation, and each alias name's. A herald on its own line
-- under @\`r\` p AKA \`a\`@ lands on the alias name, and left parsed its
-- @%slots%@ had no 'Unique' to splice a call's arguments into
-- (smucclaw\/l4-ide#978).
nlgAka :: Aka Resolved -> Check (Aka Resolved)
nlgAka aka = do
  MkAka ann ns <- resolveNlgAnnotation aka
  MkAka ann <$> traverse resolveNlgAnnotationInResolved ns

nlgTypeSig :: TypeSig Resolved -> Check (TypeSig Resolved)
nlgTypeSig (MkTypeSig ann givenSig mGivethSig) =
  MkTypeSig ann
    <$> nlgGivenSig givenSig
    <*> traverse nlgGivethSig mGivethSig

nlgGivethSig :: GivethSig Resolved -> Check (GivethSig Resolved)
nlgGivethSig (MkGivethSig ann ty) =
  MkGivethSig ann
    <$> nlgType ty

nlgType :: Type' Resolved -> Check (Type' Resolved)
nlgType = \ case
  Type   ann ->
    pure $ Type ann
  TyApp  ann n tys ->
    TyApp ann
      <$> resolveNlgAnnotationInResolved n
      <*> traverse nlgType tys
  Fun    ann optNamedTypes ty ->
    Fun ann
      <$> traverse nlgOptionallyNamedType optNamedTypes
      <*> nlgType ty
  Forall ann ns ty ->
    Forall ann <$> traverse resolveNlgAnnotationInResolved ns <*> nlgType ty
  InfVar ann name uniq ->
    pure $ InfVar ann name uniq

nlgOptionallyNamedType :: OptionallyNamedType Resolved -> Check (OptionallyNamedType Resolved)
nlgOptionallyNamedType (MkOptionallyNamedType ann mName ty) =
  MkOptionallyNamedType ann
    <$> traverse resolveNlgAnnotationInResolved mName
    <*> nlgType ty

nlgGivenSig :: GivenSig Resolved -> Check (GivenSig Resolved)
nlgGivenSig (MkGivenSig ann ns) =
  MkGivenSig ann
    <$> traverse nlgOptionallyTypedName ns

nlgOptionallyTypedName :: OptionallyTypedName Resolved -> Check (OptionallyTypedName Resolved)
nlgOptionallyTypedName (MkOptionallyTypedName ann n mty mTypically) =
  MkOptionallyTypedName ann
    <$> resolveNlgAnnotationInResolved n
    <*> traverse nlgType mty
    <*> traverse nlgExpr mTypically

nlgDeclare :: Declare Resolved -> Check (Declare Resolved)
nlgDeclare (MkDeclare ann tysig appForm tydecl) =
  MkDeclare ann
    <$> nlgTypeSig tysig
    <*> nlgAppForm appForm
    <*> nlgTypeDecl tydecl

nlgTypeDecl :: TypeDecl Resolved -> Check (TypeDecl Resolved)
nlgTypeDecl = \ case
  RecordDecl ann mName typedNames ->
    RecordDecl ann
      <$> traverse resolveNlgAnnotationInResolved mName
      <*> traverse nlgTypedName typedNames
  EnumDecl ann condecls->
    EnumDecl ann
      <$> traverse nlgConDecl condecls
  SynonymDecl ann ty->
    SynonymDecl ann
      <$> nlgType ty
  OpaqueDecl ann ->
    pure (OpaqueDecl ann)

nlgConDecl :: ConDecl Resolved -> Check (ConDecl Resolved)
nlgConDecl (MkConDecl ann n typedName) =
  MkConDecl ann
    <$> resolveNlgAnnotationInResolved n
    <*> traverse nlgTypedName typedName

nlgTypedName :: TypedName Resolved -> Check (TypedName Resolved)
nlgTypedName (MkTypedName ann n ty mTypically mExpr) =
  MkTypedName ann
    <$> resolveNlgAnnotationInResolved n
    <*> nlgType ty
    <*> traverse nlgExpr mTypically
    <*> pure mExpr
