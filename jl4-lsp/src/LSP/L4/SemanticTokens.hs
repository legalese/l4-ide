{-# LANGUAGE DataKinds #-}
{-# LANGUAGE DuplicateRecordFields #-}
{-# LANGUAGE OverloadedRecordDot #-}
{-# OPTIONS_GHC -Wno-orphans #-}

module LSP.L4.SemanticTokens where

import Base

import LSP.SemanticTokens
import Language.LSP.Protocol.Types hiding (Pattern)

import L4.Lexer
import L4.Parser.SrcSpan
import L4.Syntax
import Optics

-- ----------------------------------------------------------------------------
-- JL4 specific implementation
-- ----------------------------------------------------------------------------

defaultSemanticTokenCtx :: c -> SemanticTokenCtx c PosToken
defaultSemanticTokenCtx c =
  SemanticTokenCtx
    { semanticTokenType = simpleTokenType
    , semanticTokenModifier = \_ -> pure []
    , semanticTokenContext = c
    }

standardTokenType :: TokenCategory -> Maybe SemanticTokenTypes
standardTokenType = \ case
  CIdentifier -> Just SemanticTokenTypes_Variable
  CStringLit -> Just SemanticTokenTypes_String
  CNumberLit -> Just SemanticTokenTypes_Number
  CSymbol -> Just SemanticTokenTypes_Operator
  COperator -> Just SemanticTokenTypes_Operator
  CKeyword -> Just SemanticTokenTypes_Keyword
  CComment -> Just SemanticTokenTypes_Comment
  CWhitespace -> Nothing
  CDirective -> Just SemanticTokenTypes_Macro
  CAnnotation -> Just SemanticTokenTypes_Decorator
  CEOF -> Nothing

simpleTokenType :: PosToken -> Maybe SemanticTokenTypes
simpleTokenType t = standardTokenType (posTokenCategory t.payload)


identIsDirective :: PosToken -> Maybe SemanticTokenTypes
identIsDirective t = case posTokenCategory t.payload of
  CIdentifier -> Just SemanticTokenTypes_Interface
  _ -> Nothing

enumType :: PosToken -> Maybe SemanticTokenTypes
enumType t = case posTokenCategory t.payload of
  CIdentifier -> Just SemanticTokenTypes_Enum
  _ -> Nothing

defVar :: PosToken -> Maybe [SemanticTokenModifiers]
defVar t = case posTokenCategory t.payload of
  CIdentifier -> Just [SemanticTokenModifiers_Declaration, SemanticTokenModifiers_Definition]
  _ -> Nothing

identIsType :: PosToken -> Maybe SemanticTokenTypes
identIsType t = case posTokenCategory t.payload of
  CIdentifier -> Just SemanticTokenTypes_Type
  _ -> Nothing

identIsTypeVar :: PosToken -> Maybe SemanticTokenTypes
identIsTypeVar t = case posTokenCategory t.payload of
  CIdentifier -> Just SemanticTokenTypes_TypeParameter
  _ -> Nothing

-- | @EACH@ in the fork's join line (@UPON EACH@) is lexed as an identifier
-- (it is deliberately not a keyword, so programs may still name a value
-- @EACH@), but at that position it is a marker word and highlights as one.
identIsKeyword :: PosToken -> Maybe SemanticTokenTypes
identIsKeyword t = case posTokenCategory t.payload of
  CIdentifier -> Just SemanticTokenTypes_Keyword
  _ -> Nothing

identIsCon :: PosToken -> Maybe SemanticTokenTypes
identIsCon t = case posTokenCategory t.payload of
  CIdentifier -> Just SemanticTokenTypes_Class
  _ -> Nothing

identIsFunction :: PosToken -> Maybe SemanticTokenTypes
identIsFunction t = case posTokenCategory t.payload of
  CIdentifier -> Just SemanticTokenTypes_Function
  _ -> Nothing

identIsSelector :: PosToken -> Maybe SemanticTokenTypes
identIsSelector t = case posTokenCategory t.payload of
  CIdentifier -> Just SemanticTokenTypes_Variable
  _ -> Nothing

identIsAssume :: PosToken -> Maybe SemanticTokenTypes
identIsAssume t = case posTokenCategory t.payload of
  CIdentifier -> Just SemanticTokenTypes_Event
  _ -> Nothing

identIsSynonym :: PosToken -> Maybe SemanticTokenTypes
identIsSynonym t = case posTokenCategory t.payload of
  CIdentifier -> Just SemanticTokenTypes_Type
  _ -> Nothing

srcPosToPosition :: SrcPos -> Position
srcPosToPosition s =
  Position
    { _character = fromIntegral s.column - 1
    , _line = fromIntegral s.line - 1
    }

withTypeContext :: SemanticTokensM Context t a -> SemanticTokensM Context t a
withTypeContext =
  withContext CType

withTypeSigContext :: SemanticTokensM Context t a -> SemanticTokensM Context t a
withTypeSigContext =
  withContext CTypeSig

withValueContext :: SemanticTokensM Context t a -> SemanticTokensM Context t a
withValueContext =
  withContext CValue

data Context
  = CValue
  | CType
  | CTypeSig
  deriving (Show, Eq, Ord)

-- ----------------------------------------------------------------------------
-- Simala AST to Semantic Tokens
-- ----------------------------------------------------------------------------

instance ToSemToken PosToken where
  toSemToken :: PosToken -> SemanticTokenTypes -> [SemanticTokenModifiers] -> NonEmpty SemanticToken
  toSemToken token category modifiers
    | token.range.start.line /= token.range.end.line =
        splitTokens (mkSingleSemToken token) (displayPosToken token)
    | otherwise =
        pure (mkSingleSemToken token)
   where
    mkSingleSemToken :: PosToken -> SemanticToken
    mkSingleSemToken t = SemanticToken
      { start = srcPosToPosition t.range.start
      , length = fromIntegral t.range.length
      , category = category
      , modifiers = modifiers
      }

-- ----------------------------------------------------------------------------
-- Semantic Tokens for Parsed AST
-- ----------------------------------------------------------------------------

instance ToSemTokens Context PosToken (Module  Name) where
  toSemTokens (MkModule ann _uri sects) =
    traverseCsnWithHoles ann [toSemTokens sects]
instance ToSemTokens Context PosToken (TopDecl Name) where

instance ToSemTokens Context PosToken (Section Name) where
  -- The hole list must follow the parser's 'annoHole' order exactly: name,
  -- AKA, the section's own GIVEN, then the declarations. A mismatch here is a
  -- runtime 'TraverseAnnoError', not a compile error.
  toSemTokens (MkSection ann name maka mgiven decls) =
    traverseCsnWithHoles ann
      [ withTokenType identIsDirective $ toSemTokens name
      , withTokenType identIsDirective $ toSemTokens maka
      , toSemTokens mgiven
      , toSemTokens decls
      ]

instance ToSemTokens Context PosToken (Declare Name) where
  toSemTokens (MkDeclare ann typesig appformAka decl) =
    traverseCsnWithHoles ann
      [ withTokenType identIsType $ toSemTokens typesig
      , withTypeSigContext $ toSemTokens appformAka
      , toSemTokens decl
      ]

instance ToSemTokens Context PosToken (ConDecl Name) where
  toSemTokens (MkConDecl ann n ns) =
    traverseCsnWithHoles ann
      [ withTokenType identIsCon $ toSemTokens n
      , toSemTokens ns
      ]

instance ToSemTokens Context PosToken (Type' Name) where
  toSemTokens ty = withTokenType identIsType $ genericToSemTokens ty

instance ToSemTokens Context PosToken (AppForm Name) where
  toSemTokens a@(MkAppForm ann n ns maka) = do
    c <- asks (.semanticTokenContext)
    case c of
      CTypeSig ->
        traverseCsnWithHoles ann
          [ withTokenType identIsType $ toSemTokens n
          , withTokenType identIsTypeVar $ toSemTokens ns
          , withTokenType identIsType $ toSemTokens maka
          ]
      CType -> genericToSemTokens a
      CValue -> genericToSemTokens a

-- The holes follow the source order of the clauses, which depends on
-- 'atFirst': @AT ts PARTY p DOES d@ (atFirst) puts the timestamp first,
-- @PARTY p DOES d AT ts@ puts it last. Same order as the 'Event Resolved'
-- instance below and the 'ToConcreteNodes' instances in "L4.Syntax".
instance ToSemTokens Context PosToken (Event Name) where
  toSemTokens (MkEvent ann p a t atFirst) = traverseCsnWithHoles ann $ map toSemTokens
    if atFirst then [t, p, a] else [p, a, t]



-- A lifecycle value's words (THE JOIN, §2.6 B1) live in its own Anno, and
-- the noun is an identifier token shown as the keyword it acts as, exactly
-- as in the anchor ('Anchor' below).
instance ToSemTokens Context PosToken (Expr Name) where
  toSemTokens e = case e of
    Lifecycle{} -> withTokenType identIsKeyword $ genericToSemTokens e
    _           -> genericToSemTokens e
instance ToSemTokens Context PosToken (GuardedExpr Name) where
instance ToSemTokens Context PosToken (Deonton Name) where
instance ToSemTokens Context PosToken (Subject Name) where
instance ToSemTokens Context PosToken (Join Name) where
instance ToSemTokens Context PosToken (Threshold Name) where
-- The marker's two words live in its own Anno, so this override cannot reach
-- the join deadline's identifiers: EACH is an identifier token shown as the
-- keyword it acts as.
instance ToSemTokens Context PosToken UponEach where
  toSemTokens ue = withTokenType identIsKeyword $ genericToSemTokens ue
-- WHO and WHOSE are keyword tokens of the filter node's own Anno, so the
-- derived instance places them without help (§13.6, 2026-09-21).
instance ToSemTokens Context PosToken (Filter Name)

instance ToSemTokens Context PosToken (Deadline Name) where
-- AFTER is a keyword token of the node's own Anno, so the derived instance
-- places it like WITHIN's (EVERY-EACH-QUANTIFIER-SPEC §5.1.2, 2026-09-16).
instance ToSemTokens Context PosToken (Opening Name) where
-- | The identifier tokens of a node's own that act as keywords there, and what it
-- holds as itself.
ownWordsAreKeywords :: ToSemTokens c PosToken a => Anno -> a -> SemanticTokensM c PosToken [SemanticToken]
ownWordsAreKeywords ann e = do
  as' <- asks (.semanticTokenType)
  withTokenType identIsKeyword $ traverseCsnWithHoles ann [local (\ i -> i {semanticTokenType = as'}) (toSemTokens e)]

-- An ending line's ANY and ON are identifier tokens shown as the keywords they act
-- as, and live in the node's own Anno (UNTIL-SPEC).
instance ToSemTokens Context PosToken (Ending Name) where
instance ToSemTokens Context PosToken (LastDay Name) where
  toSemTokens = \ case
    OnDay ann e       -> ownWordsAreKeywords ann e
    AfterLength ann e -> ownWordsAreKeywords ann e
instance ToSemTokens Context PosToken (EndingAct Name) where
instance ToSemTokens Context PosToken (EndingActor Name) where
  toSemTokens a = case a of
    AnyParty{} -> withTokenType identIsKeyword $ genericToSemTokens a
    OneParty{} -> genericToSemTokens a
-- The anchor's words live in its own Anno (R-Q7B: JOIN, DEADLINE and ARMING
-- are identifier tokens shown as the keywords they act as); the expression
-- form has no such words, and its identifiers are highlighted as themselves.
instance ToSemTokens Context PosToken (Anchor Name) where
  toSemTokens a = case a of
    AnchorAt{} -> genericToSemTokens a
    _          -> withTokenType identIsKeyword $ genericToSemTokens a
-- DeonticModal has no tokens to highlight
instance ToSemTokens Context PosToken DeonticModal where
  toSemTokens _ = pure []
-- InertContext has no tokens to highlight (derived during desugaring)
instance ToSemTokens Context PosToken InertContext where
  toSemTokens _ = pure []
-- LifecyclePoint has no tokens to highlight (THE and the noun are in the
-- Lifecycle node's Anno)
instance ToSemTokens Context PosToken LifecyclePoint where
  toSemTokens _ = pure []
-- RecallMode has no tokens to highlight (the ALL keyword is in the RECALL Anno)
instance ToSemTokens Context PosToken RecallMode where
  toSemTokens _ = pure []
-- A norm-log read's phrase and branch have no tokens of their own (the words
-- are in the ReadNorm node's Anno; NORM-LOG-SPEC N4b)
instance ToSemTokens Context PosToken ReadWord where
  toSemTokens _ = pure []
instance ToSemTokens Context PosToken ReadBranch where
  toSemTokens _ = pure []
instance ToSemTokens Context PosToken (RAction Name) where
instance ToSemTokens Context PosToken (LocalDecl Name) where
instance ToSemTokens Context PosToken (Assume Name) where
instance ToSemTokens Context PosToken (TypedName Name) where
instance ToSemTokens Context PosToken (OptionallyTypedName Name) where
instance ToSemTokens Context PosToken (OptionallyNamedType Name) where
instance ToSemTokens Context PosToken (Decide Name) where
instance ToSemTokens Context PosToken (Aka Name) where
instance ToSemTokens Context PosToken (TypeDecl Name) where
instance ToSemTokens Context PosToken (NamedExpr Name) where
instance ToSemTokens Context PosToken (Branch Name) where
instance ToSemTokens Context PosToken (BranchLhs Name) where
instance ToSemTokens Context PosToken (Pattern Name) where
  toSemTokens = genericToSemTokens
instance ToSemTokens Context PosToken (TypeSig Name) where
instance ToSemTokens Context PosToken (GivethSig Name) where
instance ToSemTokens Context PosToken (GivenSig Name) where
instance ToSemTokens Context PosToken (Directive Name) where
instance ToSemTokens Context PosToken (Import Name) where

instance ToSemTokens Context PosToken NormalizedUri where
  toSemTokens _ = pure []

instance ToSemTokens Context PosToken Int where
  toSemTokens _ = pure []

-- What the checker wrote on a record update has no tokens.
instance ToSemTokens Context PosToken UpdateTarget where
  toSemTokens _ = pure []

-- Text has no tokens to highlight (used in Inert expressions)
instance ToSemTokens Context PosToken Text where
  toSemTokens _ = pure []

-- Bool has no tokens to highlight (the RECORD/COMMIT isOfficial flag on Expr)
instance ToSemTokens Context PosToken Bool where
  toSemTokens _ = pure []

instance ToSemTokens Context PosToken Name where
  toSemTokens (MkName ann _) =
    traverseCsnWithHoles ann []

instance ToSemTokens Context PosToken RawName where
  toSemTokens _ = pure []

instance ToSemTokens Context PosToken Lit where
  toSemTokens (NumericLit ann _) =
    traverseCsnWithHoles ann []
  toSemTokens (StringLit ann _) =
    traverseCsnWithHoles ann []

instance ToSemTokens () PosToken PosToken where
  toSemTokens t = do
    ctx <- ask
    pure $ maybe [] toList (fromSemanticTokenContext ctx t)

--- ---------------------------------------------------------------------------
-- Semantic Tokens for typechecked AST
--- ---------------------------------------------------------------------------

instance ToSemTokens () PosToken Resolved where
  toSemTokens r = do
    let n = getActual r in modifier (infoOf n) $ toSemTokens n
    where
      infoOf n = n ^. annoOf % annInfo
      modifier = \ case
        Nothing -> id
        Just info -> case info of
          KindInfo _kind -> withTokenType identIsType
          TypeInfo ty termKind ->
              case termKind of
                Just Computable -> highlightFunction ty
                Just Assumed -> withTokenType identIsAssume
                Just Local -> highlightFunction ty
                Just Constructor -> withTokenType identIsCon
                Just Selector -> withTokenType identIsSelector
                Just ComputedSelector -> withTokenType identIsSelector
                Nothing -> id
          TypeVariable ->
            withTokenType identIsTypeVar

      highlightFunction = \case
        Fun{} -> withTokenType identIsFunction
        Forall _ _ ty -> highlightFunction ty
        _ -> id

instance ToSemTokens () PosToken (Module  Resolved) where
  toSemTokens (MkModule ann _uri sects) =
    traverseCsnWithHoles ann [toSemTokens sects]
instance ToSemTokens () PosToken (TopDecl Resolved) where

instance ToSemTokens () PosToken (Section Resolved) where
  -- Same hole order as the 'Name' instance. In a resolved (post-desugar)
  -- module the section's GIVEN keeps its source annotation and emits its
  -- tokens here, once; the elaborated ASSUME that heads @decls@ is token-free
  -- (empty annotations, one range-carrying hole) and emits nothing. See
  -- "L4.Desugar", @desugarSectionGivens@, and the semantic-tokens golden
  -- @lsp/semantic-tokens/section-given.l4@.
  toSemTokens (MkSection ann name maka mgiven decls) =
    traverseCsnWithHoles ann
      [ withTokenType identIsDirective $ toSemTokens name
      , withTokenType identIsDirective $ toSemTokens maka
      , toSemTokens mgiven
      , toSemTokens decls
      ]
instance ToSemTokens () PosToken (Declare Resolved) where
instance ToSemTokens () PosToken (ConDecl Resolved) where
instance ToSemTokens () PosToken (Type' Resolved) where

instance ToSemTokens () PosToken (AppForm Resolved) where

instance ToSemTokens () PosToken (Deonton Resolved) where
instance ToSemTokens () PosToken (Subject Resolved) where
instance ToSemTokens () PosToken (Join Resolved) where
instance ToSemTokens () PosToken (Threshold Resolved) where
-- See the Name-phase instance above: EACH is an identifier shown as a keyword.
instance ToSemTokens () PosToken UponEach where
  toSemTokens ue = withTokenType identIsKeyword $ genericToSemTokens ue
instance ToSemTokens () PosToken (Deadline Resolved) where
instance ToSemTokens () PosToken (Filter Resolved)

instance ToSemTokens () PosToken (Opening Resolved) where
instance ToSemTokens () PosToken (Ending Resolved) where
instance ToSemTokens () PosToken (LastDay Resolved) where
  toSemTokens = \ case
    OnDay ann e       -> ownWordsAreKeywords ann e
    AfterLength ann e -> ownWordsAreKeywords ann e
instance ToSemTokens () PosToken (EndingAct Resolved) where
instance ToSemTokens () PosToken (EndingActor Resolved) where
  toSemTokens a = case a of
    AnyParty{} -> withTokenType identIsKeyword $ genericToSemTokens a
    OneParty{} -> genericToSemTokens a
-- See the Name-phase instance above.
instance ToSemTokens () PosToken (Anchor Resolved) where
  toSemTokens a = case a of
    AnchorAt{} -> genericToSemTokens a
    _          -> withTokenType identIsKeyword $ genericToSemTokens a
-- DeonticModal has no tokens to highlight
instance ToSemTokens () PosToken DeonticModal where
  toSemTokens _ = pure []
-- InertContext has no tokens to highlight (derived during desugaring)
instance ToSemTokens () PosToken InertContext where
  toSemTokens _ = pure []
-- LifecyclePoint has no tokens to highlight (see the Name-phase instance)
instance ToSemTokens () PosToken LifecyclePoint where
  toSemTokens _ = pure []
-- RecallMode has no tokens to highlight (the ALL keyword is in the RECALL Anno)
instance ToSemTokens () PosToken RecallMode where
  toSemTokens _ = pure []
-- See the Name-phase instances of the norm-log read's phrase and branch
instance ToSemTokens () PosToken ReadWord where
  toSemTokens _ = pure []
instance ToSemTokens () PosToken ReadBranch where
  toSemTokens _ = pure []
instance ToSemTokens () PosToken (RAction Resolved) where
instance ToSemTokens () PosToken (Event Resolved) where
  toSemTokens (MkEvent ann p a t atFirst) = traverseCsnWithHoles ann $ map toSemTokens
    if atFirst then [t, p, a] else [p, a, t]
-- See the Name-phase instance above.
instance ToSemTokens () PosToken (Expr Resolved) where
  toSemTokens e = case e of
    Lifecycle{} -> withTokenType identIsKeyword $ genericToSemTokens e
    _           -> genericToSemTokens e
instance ToSemTokens () PosToken (GuardedExpr Resolved) where
instance ToSemTokens () PosToken (LocalDecl Resolved) where
instance ToSemTokens () PosToken (Assume Resolved) where
instance ToSemTokens () PosToken (TypedName Resolved) where
instance ToSemTokens () PosToken (OptionallyTypedName Resolved) where
instance ToSemTokens () PosToken (OptionallyNamedType Resolved) where
instance ToSemTokens () PosToken (Decide Resolved) where
instance ToSemTokens () PosToken (Aka Resolved) where
instance ToSemTokens () PosToken (TypeDecl Resolved) where
instance ToSemTokens () PosToken (NamedExpr Resolved) where
instance ToSemTokens () PosToken (Branch Resolved) where
instance ToSemTokens () PosToken (BranchLhs Resolved) where
instance ToSemTokens () PosToken (Pattern Resolved) where
instance ToSemTokens () PosToken (TypeSig Resolved) where
instance ToSemTokens () PosToken (GivethSig Resolved) where
instance ToSemTokens () PosToken (GivenSig Resolved) where
instance ToSemTokens () PosToken (Directive Resolved) where
instance ToSemTokens () PosToken (Import Resolved) where
instance ToSemTokens () PosToken NormalizedUri where
  toSemTokens _ = pure []

instance ToSemTokens () PosToken Int where
  toSemTokens _ = pure []

instance ToSemTokens () PosToken UpdateTarget where
  toSemTokens _ = pure []

-- Text has no tokens to highlight (used in Inert expressions)
instance ToSemTokens () PosToken Text where
  toSemTokens _ = pure []

-- Bool has no tokens to highlight (the RECORD/COMMIT isOfficial flag on Expr)
instance ToSemTokens () PosToken Bool where
  toSemTokens _ = pure []

instance ToSemTokens () PosToken Name where
  toSemTokens (MkName ann _) =
    traverseCsnWithHoles ann []

instance ToSemTokens () PosToken RawName where
  toSemTokens _ = pure []

instance ToSemTokens () PosToken Lit where
  toSemTokens (NumericLit ann _) =
    traverseCsnWithHoles ann []
  toSemTokens (StringLit ann _) =
    traverseCsnWithHoles ann []
