-- | What a module declares, as an input's value is read against its type: the
-- records and their fields, the enumerations and their cases, the synonyms. An
-- input given as JSON becomes an L4 value with these ('ModuleInfo'), in the
-- service and in Ask.
module L4.Export.ModuleInfo
  ( ModuleInfo (..)
  , buildModuleInfo
  , moduleDeclaresOnly
  , stripMaybe
  , stripList
  , stripEither
  , expandSyn
  , lookupEnum
  , lookupTagged
  , lookupRecord
  ) where

import Base
import qualified Base.Map as Map

import L4.Export.Shape (recordLikeConstructor)
import L4.Syntax
import qualified L4.TypeCheck as TypeCheck
import L4.TypeCheck.Unify (synonymExpansionFuel)
import L4.TypeSynonym (substituteTypeParams)

-- | Cache of record / enum type information gathered once from the
-- typechecked 'Module Resolved'. Used by 'fnLiteralToExprTyped' to
-- convert 'FnObject' into @App recordCtorRef [fieldExpr,...]@ (in
-- declaration order) and 'FnLitString' into an enum constructor ref
-- when the expected type is an enum.
data ModuleInfo = ModuleInfo
  { miRecords      :: Map Unique (Resolved, [(Text, Type' Resolved)])
    -- ^ record type unique -> (type-constructor ref, [(field name, field type)])
  , miEnumVariants :: Map Unique [(Text, Resolved)]
    -- ^ enum type unique -> [(variant name, variant constructor ref)]
  , miSynonyms     :: Map Unique ([Unique], Type' Resolved)
    -- ^ synonym type unique -> (its parameters, its body)
  , miTagged       :: Map Unique (Text, [(Text, Resolved, [(Text, Type' Resolved)])])
    -- ^ for an enum type with a constructor that carries fields: the type's
    -- name, and each constructor's name, ref and fields (none for one that
    -- carries none), in declaration order
  , miParams       :: Map Unique [Unique]
    -- ^ record or enum type unique -> the parameters it declares, which its
    -- fields' types above still name: 'lookupRecord' and 'lookupTagged' put in
    -- what a type gives for them
  }

-- | Flatten a module's own top-level + nested DECLAREs. Does not
-- follow IMPORTs — use 'compiledAllDeclares' (populated at bundle
-- compile time) when cross-file types need to resolve.
moduleDeclaresOnly :: Module Resolved -> [Declare Resolved]
moduleDeclaresOnly (MkModule _ _ section) = flattenDeclares section
  where
    flattenDeclares :: Section Resolved -> [Declare Resolved]
    flattenDeclares (MkSection _ _ _ decls) = concatMap step decls
      where
        step (Declare _ d)  = [d]
        step (Section _ s') = flattenDeclares s'
        step _              = []

buildModuleInfo :: [Declare Resolved] -> ModuleInfo
buildModuleInfo decls = ModuleInfo
  { miRecords      = Map.fromList [ r | Just r <- map recordFor decls ]
  , miEnumVariants = Map.fromList [ r | Just r <- map enumFor   decls ]
  , miSynonyms     = Map.fromList
      [ (getUnique tyName, (map getUnique params, body))
      | MkDeclare _ _ (MkAppForm _ tyName params _) (SynonymDecl _ body) <- decls ]
  , miTagged       = Map.fromList
      [ (getUnique tyName, (rawNameToText (rawName (getActual tyName)), map conOf ctors))
      | MkDeclare _ _ (MkAppForm _ tyName _ _) decl@(EnumDecl _ ctors) <- decls
      , not (recordLike tyName decl)
      , any (\(MkConDecl _ _ fs) -> not (null fs)) ctors
      ]
  , miParams       = Map.fromList
      [ (getUnique tyName, map getUnique params)
      | MkDeclare _ _ (MkAppForm _ tyName params@(_ : _) _) _ <- decls ]
  }
  where
    -- One constructor, named like the type, that carries fields: a record, as
    -- JSONDECODE and the schemas read it ('recordLikeConstructor'), so it is
    -- among the records, and neither tagged nor an enum.
    recordLike tyName decl = isJust (recordLikeConstructor (rawNameToText (rawName (getActual tyName))) decl)

    conOf (MkConDecl _ c fs) =
      ( rawNameToText (rawName (getActual c))
      , c
      , [ (rawNameToText (rawName (getActual fn)), fty) | MkTypedName _ fn fty _ <- fs ]
      )

    recordFor :: Declare Resolved -> Maybe (Unique, (Resolved, [(Text, Type' Resolved)]))
    -- A 'RecordDecl' carries its value-level constructor in the 'Maybe n'
    -- slot — *not* the type name in the outer 'AppForm'. The evaluator
    -- binds the record builder under that constructor's unique in
    -- 'evalConDecl', so we key our cache off the type name but build the
    -- 'App' using the constructor Resolved.
    recordFor (MkDeclare _ _ (MkAppForm _ tyName _ _) (RecordDecl _ (Just ctor) fields)) =
      Just (getUnique tyName, (ctor, map fieldOf fields))
    recordFor (MkDeclare _ _ (MkAppForm _ tyName _ _) decl@EnumDecl {})
      | Just (ctor, fields) <- recordLikeConstructor (rawNameToText (rawName (getActual tyName))) decl =
          Just (getUnique tyName, (ctor, map fieldOf fields))
    recordFor _ = Nothing

    fieldOf (MkTypedName _ fn fty _) = (rawNameToText (rawName (getActual fn)), fty)

    enumFor :: Declare Resolved -> Maybe (Unique, [(Text, Resolved)])
    enumFor (MkDeclare _ _ (MkAppForm _ tyName _ _) decl@(EnumDecl _ ctors))
      | not (recordLike tyName decl) =
          Just (getUnique tyName, map ctorOf ctors)
      where
        ctorOf (MkConDecl _ c _) = (rawNameToText (rawName (getActual c)), c)
    enumFor _ = Nothing

-- | Is this @TyApp@ the built-in MAYBE / LIST type?
stripMaybe :: Type' Resolved -> Maybe (Type' Resolved)
stripMaybe (TyApp _ name [inner]) | getUnique name == TypeCheck.maybeUnique = Just inner
stripMaybe _ = Nothing

stripList :: Type' Resolved -> Maybe (Type' Resolved)
stripList (TyApp _ name [inner]) | getUnique name == TypeCheck.listUnique = Just inner
stripList _ = Nothing

stripEither :: Type' Resolved -> Maybe (Type' Resolved, Type' Resolved)
stripEither (TyApp _ name [l, r]) | getUnique name == TypeCheck.eitherUnique = Just (l, r)
stripEither _ = Nothing

-- | A type with its synonyms expanded at the head, so that a synonym for MAYBE
-- is a MAYBE when deciding what a missing or @null@ value means, and a synonym
-- for a record or an enum is found. A synonym that takes parameters is expanded
-- when every parameter is given.
expandSyn :: ModuleInfo -> Type' Resolved -> Type' Resolved
expandSyn mi = go synonymExpansionFuel
  where
    go 0 ty = ty
    go n ty@(TyApp _ name args)
      | Just (params, body) <- Map.lookup (getUnique name) mi.miSynonyms
      , length params == length args =
          go (n - 1) (substituteTypeParams (Map.fromList (zip params args)) body)
      | otherwise = ty
    go _ ty = ty

-- | A field's type, as it is declared in a type, with what the type is given
-- put in place of its parameters: @content IS AN a@ of a @Sealed OF DATE@ is a
-- DATE. JSONDECODE reads such a field so too
-- ('L4.EvaluateLazy.Machine.instantiate').
instantiateField :: ModuleInfo -> Resolved -> [Type' Resolved] -> Type' Resolved -> Type' Resolved
instantiateField mi name args = case Map.lookup (getUnique name) mi.miParams of
  Just params | length params == length args -> substituteTypeParams (Map.fromList (zip params args))
  _ -> id

-- | An enumeration's cases, by the type's unique.
lookupEnum :: ModuleInfo -> Type' Resolved -> Maybe [(Text, Resolved)]
lookupEnum mi (TyApp _ name _) = Map.lookup (getUnique name) mi.miEnumVariants
lookupEnum _ _                 = Nothing

-- | A type with a constructor that carries fields: its name, and each
-- constructor's name, ref and fields, each field with the type it has in this
-- type ('instantiateField').
lookupTagged :: ModuleInfo -> Type' Resolved -> Maybe (Text, [(Text, Resolved, [(Text, Type' Resolved)])])
lookupTagged mi (TyApp _ name args) =
  fmap (map \(c, ref, fields) -> (c, ref, map (fmap (instantiateField mi name args)) fields))
    <$> Map.lookup (getUnique name) mi.miTagged
lookupTagged _ _                 = Nothing

-- | A record: its constructor and its fields, each with the type it has in this
-- type ('instantiateField').
lookupRecord :: ModuleInfo -> Type' Resolved -> Maybe (Resolved, [(Text, Type' Resolved)])
lookupRecord mi (TyApp _ name args) =
  fmap (map (fmap (instantiateField mi name args))) <$> Map.lookup (getUnique name) mi.miRecords
lookupRecord _ _                 = Nothing
