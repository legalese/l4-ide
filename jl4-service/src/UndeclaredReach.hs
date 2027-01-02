-- | Which functions and contracts of a deployment need a name that a file reads
-- and never declares.
--
-- A deploy, and so a restart, tolerates such a name ('Jl4.isOutOfScope'), and
-- only a call that reaches it is answered with an error
-- ('Jl4.notInScopeAnswer'). @--check-store@ makes no call, so it asks here which
-- functions have such a call ("CheckStore"). The answer is read from the checked
-- modules, and follows what a call does:
--
-- * A name that the function's own file never declares has no value, and a call
--   that reads it fails. Nothing else in that file does.
-- * An IMPORTED file that reads such a name is not evaluated, so nothing it
--   defines has a value: not its rules, and not the fields and the values of the
--   types it declares either. A call that looks at any of them fails. Which
--   values a call looks at is not worked out here, because a guess that misses
--   one calls a deployment sound that is not: a function is listed when it
--   reads a name of that file, or has an input whose type has a part from that
--   file. So it may be listed although all its calls are answered. A value that
--   a rule reads out of a text with JSONDECODE does no harm, as tried.
-- * The instance ledger runs a contract otherwise: it refuses a contract file
--   that has such a name at all, and it does evaluate an imported file that has
--   one, so there only the name itself has no value.
--
-- "Reaches" is read from the text of the rules: a function is listed when some
-- call of it may read the name, even if another call, which takes another
-- branch, is answered. A definition in a WHERE or LET that nothing reads is not
-- followed.
module UndeclaredReach (
  CheckedFile (..),
  UndeclaredName (..),
  undeclaredNamesReached,
) where

import Backend.Jl4 (UndeclaredNames, undeclaredNameReason)
import L4.Export (ExportedFunction (..), ExportedParam (..), extractAssumeParamResolveds, extractImplicitAssumeParams, isContractResult)
import L4.Export.Shape (moduleDeclares)
import L4.Syntax
import L4.TypeCheck.Types (CheckEntity (..), CheckError (..), CheckErrorWithContext (..))
import L4.TypeSynonym (expandSynonymsWith)
import qualified LSP.L4.Rules as Rules

import Control.Applicative ((<|>))
import Control.DeepSeq (NFData)
import Data.Foldable (find, toList)
import Data.List (sortOn)
import Data.Map.Strict (Map)
import qualified Data.Map.Strict as Map
import Data.Set (Set)
import qualified Data.Set as Set
import Data.Text (Text)
import GHC.Generics (Generic)
import Language.LSP.Protocol.Types (NormalizedUri)
import Optics (gplate, toListOf, transformOf)

-- | A file of the deployment, as the compile left it.
data CheckedFile = CheckedFile
  { cfPath :: !FilePath
  , cfCheck :: !Rules.TypeCheckResult
  , cfUndeclared :: UndeclaredNames
  -- ^ What it and the files it imports read and never declare
  -- ('Jl4.undeclaredNamesOf').
  , cfExports :: ![ExportedFunction]
  -- ^ The functions it publishes, without the ones that were refused.
  }

-- | A name that a file reads and never declares, and what needs it.
data UndeclaredName = UndeclaredName
  { unName :: !Text
  -- ^ As the program knows it, without backquotes.
  , unFile :: !Text
  -- ^ The file that reads it.
  , unReason :: !Text
  -- ^ What is wrong and what to do about it, in the words of a call's answer.
  , unFunctions :: ![Text]
  -- ^ The published functions of that file that reach the name.
  , unImporters :: ![Text]
  -- ^ The published functions of files that import that file, and that may need
  -- something it defines.
  , unContracts :: ![Text]
  -- ^ The contracts that the instance ledger cannot run, or cannot run as far as
  -- the name.
  , unStopsContracts :: !Bool
  -- ^ Whether the file is the contract file, which the ledger refuses whole.
  , unAsInput :: !Bool
  -- ^ Whether the compile publishes the name as one more input of every function
  -- of that file ('extractImplicitAssumeParams'), which leaves a trace of it in
  -- the metadata cache.
  , unWitnesses :: ![Text]
  -- ^ The published functions of that file that have no input of that name of
  -- their own, so that such an input is that trace.
  }
  deriving stock (Eq, Show, Generic)
  deriving anyclass (NFData)

-- | Every name that a file of the deployment reads and never declares, by file.
-- The first argument is the file whose contracts the instance ledger runs
-- ('Ledger.ledgerDeployment'), if there is one.
undeclaredNamesReached :: Maybe FilePath -> [CheckedFile] -> [UndeclaredName]
undeclaredNamesReached contractFile files
  | Map.null undeclared = []
  | otherwise = sortOn (.unFile) (concatMap entriesOf (Map.keys undeclared))
  where
    undeclared = Map.unions (map (.cfUndeclared) files)

    checks = Map.fromList
      [ (Rules.moduleUriOf tc, tc) | f <- files, tc <- closureOf f ]

    calls = [ (f, ef, callReach undeclared f ef) | f <- files, ef <- f.cfExports ]

    contractRoot = find (\ f -> Just f.cfPath == contractFile) files
    contracts = maybe [] (contractsReach undeclared files) contractRoot

    entriesOf uri =
      [ UndeclaredName
          { unName = name
          , unFile = file
          , unReason = reason
          , unFunctions = [ ef.exportName | (_, ef, r) <- calls, (uri, name) `Set.member` r.reachedNames ]
          , unImporters = importers
          , unContracts = [ c | (c, names) <- contracts, (uri, name) `Set.member` names ]
          , unStopsContracts = Just uri == (Rules.moduleUriOf . (.cfCheck) <$> contractRoot)
          , unAsInput = name `elem` asInputs
          , unWitnesses =
              [ ef.exportName
              | (f, ef, _) <- calls
              , Rules.moduleUriOf f.cfCheck == uri
              , name `notElem` map (.paramName) ef.exportParams
              ]
          }
      | Just tc <- [Map.lookup uri checks]
      , let asInputs = map fst (extractImplicitAssumeParams tc.errors)
            importers = [ ef.exportName | (_, ef, r) <- calls, uri `Set.member` r.reachedFiles ]
      , name <- undeclaredIn tc
      , (file, reason) <- toList (undeclaredNameReason undeclared uri name (not (null importers)))
      ]

-- | The names a file reads and never declares, each once, in the order of its
-- errors.
undeclaredIn :: Rules.TypeCheckResult -> [Text]
undeclaredIn tc = once [ nameToText n | MkCheckErrorWithContext{kind = OutOfScopeError n _} <- tc.errors ]
  where
    once = foldr (\ n ns -> n : filter (/= n) ns) []

closureOf :: CheckedFile -> [Rules.TypeCheckResult]
closureOf f = f.cfCheck : Rules.transitiveDependencies f.cfCheck

-- | What the calls of one function may come to.
data CallReach = CallReach
  { reachedNames :: !(Set (NormalizedUri, Text))
  -- ^ Names of its own file that are not declared.
  , reachedFiles :: !(Set NormalizedUri)
  -- ^ Imported files that are not evaluated and that define something it needs.
  }

callReach :: UndeclaredNames -> CheckedFile -> ExportedFunction -> CallReach
callReach undeclared f = reachOf
  where
    own = Rules.moduleUriOf f.cfCheck
    notEvaluated uri = uri /= own && uri `Map.member` undeclared
    types = typesOf (map (.module') (closureOf f))
    bodies = bodiesOf (closureOf f)
    reachOf ef = CallReach
      { reachedNames = names
      , reachedFiles = Set.filter notEvaluated (Set.map (.moduleUri) (seen <> parts))
      }
      where
        MkDecide _ (MkTypeSig _ (MkGivenSig _ givens) _) _ body = ef.exportDecide
        inputs =
          [ ty | MkOptionallyTypedName _ _ (Just ty) _ <- givens ]
            <> map snd (extractAssumeParamResolveds f.cfCheck.module' ef.exportDecide)
        (names, seen) = follow (not . notEvaluated . (.moduleUri)) bodies (namesIn body)
        parts = typesWithin types inputs

-- | The contracts that the instance ledger can be asked to run, those of the
-- contract file and of the files it imports, each with the undeclared names that
-- stop it.
contractsReach :: UndeclaredNames -> [CheckedFile] -> CheckedFile -> [(Text, Set (NormalizedUri, Text))]
contractsReach undeclared files f =
  [ (nameToText (getActual h), ownNames <> fst (follow (const True) bodies (namesIn body)))
  | tc <- closureOf f
  , Rules.moduleUriOf tc `elem` map (Rules.moduleUriOf . (.cfCheck)) files
  , MkDecide _ (MkTypeSig _ _ giveth) (MkAppForm _ h _ _) body <- foldTopLevelDecides (: []) tc.module'
  , let written = (\ (MkGivethSig _ ty) -> ty) <$> giveth
        inferred = case Map.lookup (getUnique h) tc.entityInfo of
          Just (_, KnownTerm ty _) -> Just (resultOf ty)
          _ -> Nothing
  , Just ty <- [written <|> inferred]
  , isContractResult (expanded types ty)
  ]
  where
    own = Rules.moduleUriOf f.cfCheck
    -- the ledger refuses a contract file with such a name, whichever contract is
    -- asked for ('L4.Ledger.Replay.blockingErrors')
    ownNames
      | own `Map.member` undeclared = Set.fromList [ (own, n) | n <- undeclaredIn f.cfCheck ]
      | otherwise = Set.empty
    types = typesOf (map (.module') (closureOf f))
    bodies = bodiesOf (closureOf f)
    resultOf = \case
      Forall _ _ inner -> resultOf inner
      Fun _ _ ret -> ret
      ty -> ty

-- | The undeclared names, with their files, and every other name that is read
-- from the given ones on, through the definitions that the predicate lets a name
-- be followed to.
follow :: (Unique -> Bool) -> Map Unique [Resolved] -> [Resolved] -> (Set (NormalizedUri, Text), Set Unique)
follow into bodies = go Set.empty Set.empty
  where
    go names seen = \case
      [] -> (names, seen)
      OutOfScope u n : rest -> go (Set.insert (u.moduleUri, nameToText n) names) seen rest
      r : rest
        | u `Set.member` seen -> go names seen rest
        | into u, Just more <- Map.lookup u bodies -> go names (Set.insert u seen) (more <> rest)
        | otherwise -> go names (Set.insert u seen) rest
        where u = getUnique r

-- | The names that each definition of the files reads, a WHERE or LET definition
-- under a name of its own.
bodiesOf :: [Rules.TypeCheckResult] -> Map Unique [Resolved]
bodiesOf checks = Map.fromList
  [ b | tc <- checks, MkDecide _ _ (MkAppForm _ h _ _) body <- foldTopLevelDecides (: []) tc.module'
      , b <- (getUnique h, namesIn body) : localBodies body ]

-- | The names that each WHERE or LET definition in an expression reads.
localBodies :: Expr Resolved -> [(Unique, [Resolved])]
localBodies e =
  [ (getUnique h, namesIn body)
  | sub <- toListOf cosmosExpr e
  , LocalDecide _ (MkDecide _ _ (MkAppForm _ h _ _) body) <- case sub of
      Where _ _ ds -> ds
      LetIn _ ds _ -> ds
      _ -> []
  ]

-- | The names that working out an expression reads, without what only its WHERE
-- and LET definitions read: one that nothing reads is never worked out.
namesIn :: Expr Resolved -> [Resolved]
namesIn = toList . transformOf (gplate @(Expr Resolved)) \case
  Where _ body _ -> body
  LetIn _ _ body -> body
  other -> other

-- | The types that the modules declare, by name.
type Types = Map Unique (Declare Resolved)

typesOf :: [Module Resolved] -> Types
typesOf modules = Map.fromList
  [ (getUnique t, d) | d@(MkDeclare _ _ (MkAppForm _ t _ _) _) <- concatMap moduleDeclares modules ]

expanded :: Types -> Type' Resolved -> Type' Resolved
expanded types = expandSynonymsWith (\ r -> Map.lookup (getUnique r) types)

-- | The types of everything that a type's values hold.
heldBy :: Declare Resolved -> [Type' Resolved]
heldBy (MkDeclare _ _ _ decl) = case decl of
  RecordDecl _ _ fields -> [ ty | MkTypedName _ _ ty _ Nothing <- fields ]
  EnumDecl _ cons -> [ ty | MkConDecl _ _ fields <- cons, MkTypedName _ _ ty _ _ <- fields ]
  SynonymDecl{} -> []
  OpaqueDecl{} -> []

-- | The declared types that values of the given types are made of.
typesWithin :: Types -> [Type' Resolved] -> Set Unique
typesWithin types = go Set.empty
  where
    go found = \case
      [] -> found
      ty : rest -> case expanded types ty of
        TyApp _ t args
          | u `Set.member` found -> go found (args <> rest)
          | Just d <- Map.lookup u types -> go (Set.insert u found) (args <> heldBy d <> rest)
          | otherwise -> go found (args <> rest)
          where u = getUnique t
        _ -> go found rest
