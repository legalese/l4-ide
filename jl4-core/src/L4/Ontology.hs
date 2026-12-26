-- | The ontology of an L4 file and the files it imports: the types it declares
-- (records, @ONE OF@ types with the fields of each case, synonyms), and its
-- actors: the parties of its @PARTY@ clauses, grouped by the type they belong
-- to, each with the events it must, may or must not do, and by when.
--
-- 'extractOntology' is pure. The language server (@l4/ontology@), the web
-- editor (@l4_ontology@) and @l4 ontology@ hand it the checked modules, the
-- file first, each with the part it plays, and send its JSON on to the
-- Ontology view.
module L4.Ontology
  ( OntologyModule (..)
  , ModuleRole (..)
  , Ontology
  , extractOntology
  , isLibraryModule
  ) where

import Base
import qualified Base.Text as Text
import Data.Aeson ((.=))
import qualified Data.Aeson as Aeson
import qualified Data.Map.Strict as Map
import qualified System.FilePath as FilePath
import Language.LSP.Protocol.Types (uriToFilePath)
import Optics (gplate, toListOf, (%), (^.))

import L4.API.EmbeddedLibraries (embeddedLibraryNames)
import L4.Annotation (getAnno, rangeOf)
import L4.Parser.SrcSpan (SrcPos (..), SrcRange (..))
import L4.Print (prettyLayout)
import L4.Syntax
import L4.TypeCheck.Environment (contractUnique)

-- ----------------------------------------------------------------------------
-- Input
-- ----------------------------------------------------------------------------

-- | The part a module plays: the file the view is of, a file of the user's it
-- imports, or a library (prelude, daydate, …), which the view hides until
-- asked.
data ModuleRole = RootModule | ImportModule | LibraryModule
  deriving stock (Eq, Show)

data OntologyModule = MkOntologyModule
  { role    :: ModuleRole
  , checked :: Module Resolved
  }

-- | Whether an imported module is a library rather than a file of the user's:
-- one the server carries (@jl4-embedded:@), or a file named as a library that
-- lies outside the folder of the file being viewed (the libraries' copy on
-- disk). A file of the user's that happens to share a library's name, beside
-- the file, stays the user's.
isLibraryModule :: NormalizedUri -> NormalizedUri -> Bool
isLibraryModule root m
  | "jl4-embedded:" `Text.isPrefixOf` uriText m = True
  | otherwise = case uriToFilePath (fromNormalizedUri m) of
      Nothing -> False
      Just mp ->
        Text.pack (FilePath.takeBaseName mp) `elem` embeddedLibraryNames
          && case uriToFilePath (fromNormalizedUri root) of
               Nothing -> True
               Just rp ->
                 not (FilePath.splitDirectories (FilePath.takeDirectory rp)
                        `isPrefixOf` FilePath.splitDirectories mp)

-- ----------------------------------------------------------------------------
-- Output
-- ----------------------------------------------------------------------------

data Ontology = MkOntology
  { modules :: [OntModule]
  , types   :: [OntType]
  , actors  :: [OntActorType]
  }

data OntModule = MkOntModule
  { uri   :: Text
  , label :: Text
  , role  :: ModuleRole
  }

data OntType = MkOntType
  { typeId    :: Text
  , name      :: Text
  , params    :: [Text]
  , moduleUri :: Text
  , line      :: Maybe Int
  , kind      :: Text           -- ^ record, enum, synonym or opaque
  , fields    :: [OntField]
  , cases     :: [OntCase]
  , synonym   :: Maybe OntTypeExpr
  , isEvents  :: Bool           -- ^ its cases are the events of PARTY clauses
  , isActors  :: Bool           -- ^ the parties of PARTY clauses are of it
  }

data OntField = MkOntField
  { name     :: Text
  , fieldType :: OntTypeExpr
  , computed :: Bool            -- ^ a MEANS field: worked out, not given
  , line     :: Maybe Int
  }

data OntCase = MkOntCase
  { caseId :: Text
  , name   :: Text
  , fields :: [OntField]
  , line   :: Maybe Int
  }

-- | A type as written, in pieces the view colours as the code does: a keyword
-- (LIST, OF, …), a type name (a reference when the type has a card), or
-- punctuation.
data OntTypeExpr = MkOntTypeExpr
  { pieces   :: [OntPiece]
  , many     :: Bool            -- ^ LIST OF …
  , optional :: Bool            -- ^ MAYBE …
  }

data OntPiece = MkOntPiece
  { text      :: Text
  , pieceKind :: Text           -- ^ keyword, type or punct
  , ref       :: Maybe Text     -- ^ the id of the type's card
  }

data OntActorType = MkOntActorType
  { typeRef :: Text
  , members :: [OntActor]
  }

-- | One actor: a case of the actor type (every case shows, a case with no
-- clause too), or, for a party written otherwise (a GIVEN of the type), the
-- party as written.
data OntActor = MkOntActor
  { caseRef :: Maybe Text
  , name    :: Text
  , fields  :: [OntField]
  , clauses :: [OntClause]
  }

data OntClause = MkOntClause
  { modal     :: Text           -- ^ MUST, MAY, SHANT or DO
  , eventRef  :: Maybe Text     -- ^ the case of the event type
  , eventName :: Text
  , eventType :: Maybe Text     -- ^ the event type's id
  , due       :: Maybe Text     -- ^ the deadline, as written after WITHIN
  , moduleUri :: Text
  , line      :: Maybe Int
  , rule      :: Maybe Text     -- ^ the rule the clause is in
  }

-- ----------------------------------------------------------------------------
-- Extraction
-- ----------------------------------------------------------------------------

-- | A declared type, with where it is.
data Decl = MkDecl
  { owner   :: OntologyModule
  , unique  :: Unique
  , name    :: Text
  , params  :: [Resolved]
  , line    :: Maybe Int
  , body    :: TypeDecl Resolved
  }

-- | Who a clause is of: a case of the actor type, or a party as written.
data Party = CaseParty Unique | WrittenParty Text
  deriving stock (Eq, Ord)

-- | The modules, the file first. Types come in the order they are declared,
-- module by module; ids are given in that order, so they stay the same from one
-- run to the next.
extractOntology :: [OntologyModule] -> Ontology
extractOntology ms =
  MkOntology
    { modules = map ontModule ms
    , types   = map ontType decls
    , actors  = map actorType actorTypeDecls
    }
 where
  decls :: [Decl]
  decls =
    [ MkDecl m (getUnique n) (nameOf n) (typeParams sig args) (lineOf (getAnno d)) td
    | m <- ms
    , d@(MkDeclare _ sig (MkAppForm _ n args _) td) <- declaresOf m.checked
    ]

  typeIds :: Map Unique Text
  typeIds = Map.fromList (zip (map (.unique) decls) [ "t" <> showT i | i <- [1 :: Int ..] ])

  -- A declared type under the name it is declared with. A reference to it
  -- carries the name the environment found it under, which for a type declared
  -- under a heading can be the name behind its headings, @Prelude.Pairs.PAIR@.
  typeNames :: Map Unique Text
  typeNames = Map.fromList [ (d.unique, d.name) | d <- decls ]

  -- Every case of every ONE OF type: its id, and the type it belongs to.
  caseOwners :: Map Unique (Unique, ConDecl Resolved)
  caseOwners = Map.fromList
    [ (getUnique c, (d.unique, con))
    | d <- decls, EnumDecl _ cons <- [d.body], con@(MkConDecl _ c _) <- cons ]

  caseIds :: Map Unique Text
  caseIds = Map.fromList (zip [ getUnique c | d <- decls, EnumDecl _ cons <- [d.body], MkConDecl _ c _ <- cons ]
                              [ "c" <> showT i | i <- [1 :: Int ..] ])

  typeIdOf u = Map.findWithDefault "" u typeIds
  caseIdOf u = Map.findWithDefault "" u caseIds

  -- The clauses of the user's own files: a library's are not the user's.
  sites :: [(Unique, Party, OntClause)]
  sites =
    [ (ty, party, clause m dec d)
    | m <- ms, m.role /= LibraryModule
    , dec <- decidesOf m.checked
    , e <- toListOf (gplate @(Expr Resolved) % cosmosExpr) dec
    -- a line that ends a part is listed as the permission it is; one open to
    -- any party is nobody's
    , d <- waitedFor e
    , case d.subject of { Party _ Lit{} -> False; _ -> True }
    , Just (ty, party) <- [partyOf dec (subjectExpr d.subject)]
    ]

  -- The party of a clause: @PARTY e@ is @e@, and @EVERY [Cast] v …@ is the
  -- member @v@, whose type is then the party type of the rule's @DEONTIC@.
  subjectExpr :: Subject Resolved -> Expr Resolved
  subjectExpr = \ case
    Party _ e -> e
    Every a _ v _ _ -> App a v []

  actorTypeUniques = nubOrd [ ty | (ty, _, _) <- sites ]
  actorTypeDecls = [ d | d <- decls, d.unique `elem` actorTypeUniques ]
  eventTypeIds = nubOrd (mapMaybe (\ (_, _, c) -> c.eventType) sites)

  -- A party is a case of its type (@PARTY `the buyer`@, @PARTY `the borrower
  -- party` debtor@), or written otherwise: then its type is the one checking
  -- gave it, else the GIVEN it names, else the party type of the rule's
  -- @DEONTIC party action@.
  partyOf :: Decide Resolved -> Expr Resolved -> Maybe (Unique, Party)
  partyOf dec e = case headName e of
    Just n | Just (ty, _) <- Map.lookup (getUnique n) caseOwners -> Just (ty, CaseParty (getUnique n))
    _ -> (\ t -> (t, WrittenParty (prettyLayout e)))
           <$> find (`Map.member` typeIds) (catMaybes [annotated, given, deontic])
   where
    annotated = case getAnno e ^. annInfo of
      Just (TypeInfo ty _) -> typeHead ty
      _ -> Nothing
    given = do
      n <- headName e
      typeHead =<< lookup (getUnique n) (givenTypes dec)
    deontic = deonticPartyType dec

  clause :: OntologyModule -> Decide Resolved -> Deonton Resolved -> OntClause
  clause m (MkDecide _ _ (MkAppForm _ ruleName _ _) _) d =
    let (evCase, evName) = eventOf d.action.action
    in MkOntClause
         { modal     = modalText d.action.modal
         , eventRef  = caseIdOf <$> evCase
         , eventName = evName
         , eventType = typeIdOf . fst <$> (evCase >>= (`Map.lookup` caseOwners))
         , due       = prettyLayout <$> d.due
         , moduleUri = uriText (moduleUriOf m.checked)
         , line      = lineOf d.anno
         , rule      = Just (nameOf ruleName)
         }

  eventOf :: Pattern Resolved -> (Maybe Unique, Text)
  eventOf p = case p of
    PatApp _ n _ -> byName n
    PatVar _ n -> byName n
    PatExpr _ e | Just n <- headName e -> byName n
    _ -> (Nothing, prettyLayout p)
   where
    byName n
      | Map.member (getUnique n) caseOwners = (Just (getUnique n), nameOf n)
      | otherwise = (Nothing, nameOf n)

  actorType :: Decl -> OntActorType
  actorType d =
    MkOntActorType
      { typeRef = typeIdOf d.unique
      , members = caseMembers <> writtenMembers
      }
   where
    mine = [ (p, c) | (ty, p, c) <- sites, ty == d.unique ]
    caseMembers =
      [ MkOntActor
          { caseRef = Just (caseIdOf (getUnique n))
          , name    = nameOf n
          , fields  = map (ontField (paramNames d)) fs
          , clauses = [ c | (CaseParty u, c) <- mine, u == getUnique n ]
          }
      | EnumDecl _ cons <- [d.body], MkConDecl _ n fs <- cons ]
    writtenMembers =
      [ MkOntActor
          { caseRef = Nothing
          , name    = t
          , fields  = []
          , clauses = [ c | (WrittenParty t', c) <- mine, t' == t ]
          }
      | t <- nubOrd [ t | (WrittenParty t, _) <- mine ] ]

  ontType :: Decl -> OntType
  ontType d =
    MkOntType
      { typeId    = typeIdOf d.unique
      , name      = d.name
      , params    = paramNames d
      , moduleUri = uriText (moduleUriOf d.owner.checked)
      , line      = d.line
      , kind      = case d.body of
          RecordDecl {}  -> "record"
          EnumDecl {}    -> "enum"
          SynonymDecl {} -> "synonym"
          OpaqueDecl {}  -> "opaque"
      , fields    = case d.body of
          RecordDecl _ _ fs -> map (ontField (paramNames d)) fs
          _ -> []
      , cases     = case d.body of
          EnumDecl _ cons ->
            [ MkOntCase (caseIdOf (getUnique n)) (nameOf n) (map (ontField (paramNames d)) fs) (lineOf ann)
            | MkConDecl ann n fs <- cons ]
          _ -> []
      , synonym   = case d.body of
          SynonymDecl _ ty -> Just (typeExpr (paramNames d) ty)
          _ -> Nothing
      , isEvents  = typeIdOf d.unique `elem` eventTypeIds
      , isActors  = d.unique `elem` actorTypeUniques
      }

  paramNames :: Decl -> [Text]
  paramNames d = map nameOf d.params

  ontField :: [Text] -> TypedName Resolved -> OntField
  ontField ps (MkTypedName ann n ty _ mexpr) =
    MkOntField
      { name      = nameOf n
      , fieldType = typeExpr ps ty
      , computed  = isJust mexpr
      , line      = lineOf ann
      }

  -- A type as L4 writes it: @LIST OF Money@, @PAIR OF a, b@,
  -- @FUNCTION FROM NUMBER TO BOOLEAN@.
  typeExpr :: [Text] -> Type' Resolved -> OntTypeExpr
  typeExpr _ps ty =
    MkOntTypeExpr
      { pieces   = go ty
      , many     = headText ty == Just "LIST"
      , optional = headText ty == Just "MAYBE"
      }
   where
    go = \ case
      Type _ -> [keyword "TYPE"]
      TyApp _ n [] -> [named n]
      TyApp _ n args ->
        [named n, space, keyword "OF", space] <> intercalate [punct ", "] (map argument args)
      Fun _ args res ->
        [keyword "FUNCTION", space, keyword "FROM", space]
          <> intercalate [space, keyword "AND", space] [ go a | MkOptionallyNamedType _ _ a <- args ]
          <> [space, keyword "TO", space] <> go res
      Forall _ _ t -> go t
      InfVar _ r _ -> [MkOntPiece (rawNameToText r) "type" Nothing]
    -- A type argument that has arguments of its own is bracketed, as the
    -- printers bracket it: the arguments of a type are comma-separated, so
    -- @LIST OF LIST OF NUMBER@ does not say which list takes the number.
    argument a = case a of
      Type _ -> go a
      TyApp _ _ [] -> go a
      InfVar {} -> go a
      _ -> [punct "("] <> go a <> [punct ")"]
    named n
      | nameOf n == "LIST" = keyword "LIST"
      | otherwise = MkOntPiece (Map.findWithDefault (nameOf n) (getUnique n) typeNames) "type" (Map.lookup (getUnique n) typeIds)
    headText = \ case
      TyApp _ n _ -> Just (nameOf n)
      _ -> Nothing
    keyword t = MkOntPiece t "keyword" Nothing
    punct t = MkOntPiece t "punct" Nothing
    space = MkOntPiece " " "punct" Nothing

  ontModule :: OntologyModule -> OntModule
  ontModule m =
    let u = moduleUriOf m.checked
    in MkOntModule (uriText u) (moduleLabel m.role u) m.role

typeHead :: Type' Resolved -> Maybe Unique
typeHead = \ case
  TyApp _ t _ -> Just (getUnique t)
  _ -> Nothing

givenTypes :: Decide Resolved -> [(Unique, Type' Resolved)]
givenTypes (MkDecide _ (MkTypeSig _ (MkGivenSig _ gs) _) _ _) =
  [ (getUnique n, ty) | MkOptionallyTypedName _ n (Just ty) _ <- gs ]

-- | The party type of a rule that gives @DEONTIC party action@.
deonticPartyType :: Decide Resolved -> Maybe Unique
deonticPartyType (MkDecide _ (MkTypeSig _ _ giveth) _ _) = case giveth of
  Just (MkGivethSig _ (TyApp _ c [p, _])) | getUnique c == contractUnique -> typeHead p
  _ -> Nothing

-- | The parameters of a declared type: @DECLARE PAIR OF a, b@, or a @GIVEN a IS
-- A TYPE@ before it.
typeParams :: TypeSig Resolved -> [Resolved] -> [Resolved]
typeParams (MkTypeSig _ (MkGivenSig _ givens) _) args =
  nubOrdOn (getUnique) (args <> [ n | MkOptionallyTypedName _ n (Just (Type _)) _ <- givens ])

topDecls :: Section n -> [TopDecl n]
topDecls (MkSection _ _ _ _ ds) = concatMap go ds
 where
  go (Section _ s) = topDecls s
  go d = [d]

declaresOf :: Module Resolved -> [Declare Resolved]
declaresOf (MkModule _ _ s) = [ d | Declare _ d <- topDecls s ]

decidesOf :: Module Resolved -> [Decide Resolved]
decidesOf (MkModule _ _ s) = [ d | Decide _ d <- topDecls s ]

moduleUriOf :: Module n -> NormalizedUri
moduleUriOf (MkModule _ u _) = u

headName :: Expr Resolved -> Maybe Resolved
headName = \ case
  App _ n _ -> Just n
  AppNamed _ n _ _ -> Just n
  _ -> Nothing

modalText :: DeonticModal -> Text
modalText = \ case
  DMust    -> "MUST"
  DMay     -> "MAY"
  DMustNot -> "SHANT"
  DDo      -> "DO"

nameOf :: Resolved -> Text
nameOf = nameToText . getOriginal

lineOf :: Anno -> Maybe Int
lineOf a = (\ r -> r.start.line) <$> rangeOf a

uriText :: NormalizedUri -> Text
uriText u = (fromNormalizedUri u).getUri

showT :: Int -> Text
showT = Text.pack . show

-- | What the view calls a module: its file name, and a library by its name
-- alone (prelude, not prelude.l4).
moduleLabel :: ModuleRole -> NormalizedUri -> Text
moduleLabel r u =
  let file = maybe (lastSegment (uriText u)) (Text.pack . FilePath.takeFileName)
                   (uriToFilePath (fromNormalizedUri u))
  in if r == LibraryModule then fromMaybe file (Text.stripSuffix ".l4" file) else file
 where
  lastSegment t = fromMaybe t (lastMaybe (Text.splitOn "/" t))
  lastMaybe xs = if null xs then Nothing else Just (last xs)

-- ----------------------------------------------------------------------------
-- JSON
-- ----------------------------------------------------------------------------

instance Aeson.ToJSON ModuleRole where
  toJSON = \ case
    RootModule    -> "root"
    ImportModule  -> "import"
    LibraryModule -> "library"

instance Aeson.ToJSON Ontology where
  toJSON o = Aeson.object ["modules" .= o.modules, "types" .= o.types, "actors" .= o.actors]

instance Aeson.ToJSON OntModule where
  toJSON m = Aeson.object ["uri" .= m.uri, "label" .= m.label, "role" .= m.role]

instance Aeson.ToJSON OntType where
  toJSON t = Aeson.object
    [ "id" .= t.typeId, "name" .= t.name, "params" .= t.params, "module" .= t.moduleUri
    , "line" .= t.line, "kind" .= t.kind, "fields" .= t.fields, "cases" .= t.cases
    , "synonym" .= t.synonym, "events" .= t.isEvents, "actors" .= t.isActors ]

instance Aeson.ToJSON OntField where
  toJSON f = Aeson.object
    ["name" .= f.name, "type" .= f.fieldType, "computed" .= f.computed, "line" .= f.line]

instance Aeson.ToJSON OntCase where
  toJSON c = Aeson.object ["id" .= c.caseId, "name" .= c.name, "fields" .= c.fields, "line" .= c.line]

instance Aeson.ToJSON OntTypeExpr where
  toJSON t = Aeson.object ["pieces" .= t.pieces, "many" .= t.many, "optional" .= t.optional]

instance Aeson.ToJSON OntPiece where
  toJSON p = Aeson.object (["text" .= p.text, "kind" .= p.pieceKind] <> maybe [] (\ r -> ["ref" .= r]) p.ref)

instance Aeson.ToJSON OntActorType where
  toJSON a = Aeson.object ["type" .= a.typeRef, "actors" .= a.members]

instance Aeson.ToJSON OntActor where
  toJSON a = Aeson.object
    ["case" .= a.caseRef, "name" .= a.name, "fields" .= a.fields, "clauses" .= a.clauses]

instance Aeson.ToJSON OntClause where
  toJSON c = Aeson.object
    [ "modal" .= c.modal, "event" .= c.eventRef, "eventName" .= c.eventName
    , "eventType" .= c.eventType, "due" .= c.due, "module" .= c.moduleUri
    , "line" .= c.line, "rule" .= c.rule ]
