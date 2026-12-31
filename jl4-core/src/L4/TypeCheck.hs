{-# LANGUAGE ViewPatterns #-}
{-# OPTIONS_GHC -Wno-unrecognised-pragmas #-}
{-# HLINT ignore "Redundant <$>" #-}
module L4.TypeCheck
  ( module X
  , HasName(..)
  , applyFinalSubstitution
  , combineEnvironmentEntityInfo
  , doCheckProgram
  , doCheckProgramWithDependencies
  , initialCheckState
  , initialCheckEnv
  , isClausesBinding
  , isQuantifier
  , prettyCheckError
  , prettyCheckErrorWithContext
  , prettyMissingPattern
  -- what the merge of 'checkExpr' tells values apart by; exported to be tested
  , headKey
  -- 'severity' is re-exported via @module X@ (it lives in
  -- L4.TypeCheck.Types now, next to candidate viability)
  --
  -- The combinators that put a whole 'CheckState' back, which a plural outcome
  -- ('CheckState.plural') has to survive; exported to be tested.
  , quietly
  , laterWordsOf
  , settleOneClause
  , speculatively
  )
  where

-- We perform scope checking and type checking in one go.
-- The reason is that we employ type-directed name resolution:
-- we allow the same identifier to be in scope several times,
-- with different types, and we allow references to be resolved
-- if only one of the available definitions fits. [We could
-- theoretically even allow ambiguity, and treat a definition
-- as being a multi-definition with several different valid
-- instantiations.]
--
-- As of now, scope and type-checking is essentially still a
-- one-pass process. We traverse the AST and resolve all information
-- as we go. This means that currently, forward references are not
-- possible. We are planning to change this by making two passes
-- and some dependency analysis. (TODO)
--
-- The result of scope- and type checking is a new program with
-- resolved names everywhere. So after this phase, the unique
-- numbers used in resolved names should be used for determining
-- what points where.
--
-- The resulting program also contains type annotations for
-- the inferred types of expressions (to be e.g. used in LSP hovering),
-- but note that these types can still contain inference variables.
--
-- Currently, one therefore also has to extract the final substitution
-- after type checking and apply this in order to get a properly
-- expanded type.
--
-- Notes on Type-Directed Name Resolution (TDNR):
--
-- The basic idea is that we perform name resolution based on types.
-- In principle, multiple entities of the same name can coexist in scope.
-- In a case where such a multi-entity is being referred to, we do not
-- immediately complain. Instead, we try all options, and decide later
-- which one to select.
--
-- There are a number of problems that arise due to this:
--
-- 1. There is a tension between the desire to continue after an error,
--    and the notion of multiple results. If we pursue an "abort on error"
--    strategy, we have an erroneous computation abort and automatically
--    try the next branch. If there's no successful result, we might still
--    have to decide how to combine / prefer between the several possible
--    errors, but it's otherwise fine.
--
--    However, if in principle we can (and want to be able to) continue
--    on every error, then how do we ever figure out which branch is best,
--    and also how do we make sure we do not get errors from branches not
--    selected?
--
--    The correct solution seems to be here to use some form of partiality
--    monad to tag results with errors, and then to prune based on errors.
--
-- 2. Binding groups and mutually recursive definitions. It is preferable
--    to check groups of mutually recursive bindings together, because it
--    leads to more possibilities with performing correct type inference.
--    However, how do we determine whether a group is mutually recursive
--    if name resolution depends on type checking? I still have to think
--    about this more, but it seems clear to me that we will have to
--    compromise somewhere.

import Base
import qualified Base.Map as Map
import qualified Base.Text as Text
import L4.Annotation
import L4.Names
import L4.Parser.ResolveAnnotation (pickDesc)
import L4.Parser.SrcSpan (prettySrcRange, prettySrcRangeM, SrcRange (..), zeroSrcPos)
import L4.Print (clauseBodies, prettyLayout, prettyTypeForDisplay, quotedName)
import L4.Syntax
import L4.TypeCheck.Annotation
import L4.TypeCheck.Environment as X
import L4.TypeCheck.Types as X
import L4.TypeCheck.Unify
import L4.TypeCheck.With as X
import qualified L4.Utils.IntervalMap as IV
import L4.Mixfix (MixfixInfo(..), MixfixPatternToken(..), extractMixfixInfo, canonicalMixfixName, firstKeyword, givenParamNames)
import L4.TypeCheck.Phrase (PhraseItem (..), PhraseReading (..), PhraseRule (..), Reading (..), readPhrase, readingItems)
import qualified L4.Export as Export
import qualified L4.ExactPrint as ExactPrint
import qualified L4.Lexer as Lexer
import Data.Char (isAlpha, isPrint)

import Control.Applicative
import Data.Monoid
import Control.Monad.Extra (mapMaybeM)
import qualified Control.Monad.Extra as Extra
import Data.Either (partitionEithers)
import Data.Graph (SCC (..), stronglyConnComp)
import qualified Data.List as List
import qualified Data.List.NonEmpty as NE
import Data.Tuple.Extra (firstM)
import Data.List.Split (splitWhen)
import Optics ((%), (%~), (^.), gplate)
import qualified Base.Set as Set
import Data.Function (on)
import Control.Exception (assert)
import L4.Desugar (desugarComputedFields, detectComputedFieldCycles, extractComputedFieldNames)
import L4.Lint.NotReach (NotReachSite (..), connectiveReading, detectSameLineNotReach)

mkInitialCheckState :: Substitution -> CheckState
mkInitialCheckState substitution =
  MkCheckState
    { substitution
    , supply       = 0
    , infoMap      = IV.empty
    , nlgMap       = IV.empty
    , scopeMap     = IV.empty
    , descMap      = IV.empty
    , plural       = False
    , bindLog      = []
    , bindLogLen   = 0
    }

mkInitialCheckEnv :: NormalizedUri -> Environment -> EntityInfo -> CheckEnv
mkInitialCheckEnv moduleUri environment entityInfo =
  MkCheckEnv
    { environment
    , entityInfo
    , errorContext = None
    , functionTypeSigs = Map.empty
    , declTypeSigs = Map.empty
    , declareDeclarations = Map.empty
    , assumeDeclarations = Map.empty
    , mixfixRegistry = emptyMixfixRegistry
    , sectionImports = Map.empty
    , membersOutOfScope = Map.empty
    , computedFields = Map.empty
    , moduleUri
    , sectionStack = []
    , localBindings = Set.empty
    , actionPatternPos = NotInActionPattern
    , unlessOperand = Nothing
    , scopeDepth = 0
    , bindingDepths = Map.empty
    }

-- | Main entry point for scope- and type-checking.
--
-- Takes the program as input.
--
-- Produces:
--
-- - a list of errors or informational messages (for @#CHECK@ directives)
-- - a resolved and type-annotated version of the program
-- - the final substitution (for resolving type annotations in the program)
--
doCheckProgram :: NormalizedUri -> Module  Name -> CheckResult
doCheckProgram moduleUri = doCheckProgramWithDependencies initialCheckState (initialCheckEnv moduleUri)

initialCheckState :: CheckState
initialCheckState = mkInitialCheckState Map.empty

initialCheckEnv :: NormalizedUri -> CheckEnv
initialCheckEnv moduleUri = mkInitialCheckEnv moduleUri initialEnvironment initialEntityInfo

doCheckProgramWithDependencies :: CheckState -> CheckEnv -> Module  Name -> CheckResult
doCheckProgramWithDependencies checkState checkEnv program =
  let cycleErrors =
        [ MkCheckErrorWithContext (CyclicComputedFields recName cycleFlds) (WhileCheckingDeclare recName None)
        | (recName, cycleFlds) <- detectComputedFieldCycles program
        ]
        ++
        -- R-NOT-1 (specs/as-built/not-reach.md): a NOT that reaches over a
        -- connective on its own line -- `NOT a AND b`, `NOT (a) AND b` --
        -- parses, checks and returns the wrong BOOLEAN for every reader who
        -- took it as `(NOT a) AND b`. Refused here rather than in the
        -- parser so that the rest of the module is still checked and the
        -- message can show both readings spelled out.
        [ MkCheckErrorWithContext (NotReachesConnective site) None
        | site <- detectSameLineNotReach program
        ]
      checkEnv' = checkEnv
        { computedFields = extractComputedFieldNames program
        , membersOutOfScope = membersNotInScope checkEnv
        }
  in case runCheckUnique (checkProgram (desugarComputedFields program)) checkEnv' checkState of
    (w, s) ->
      let
        (errs, (rprog, topEnv, localMixfixRegistry)) = runWith w
      in
        -- might be nicer to be able to do this within the inferProgram call / at the end of it
        case runCheckUnique (traverse applySubst (cycleErrors ++ errs)) checkEnv s of
          (w', s') ->
            let (moreErrs, substErrs) = runWith w'
                env = extendEnv topEnv checkEnv
                -- Combine mixfix registry from imports with this module's local definitions
                -- so importing modules can use mixfix functions defined here
                combinedMixfixRegistry = unionMixfixRegistry localMixfixRegistry env.mixfixRegistry
            in MkCheckResult
              { program = rprog
              , errors = substErrs ++ moreErrs
              , substitution = s'.substitution
              , environment = env.environment
              , entityInfo = env.entityInfo
              , infoMap = s'.infoMap
              , nlgMap = s'.nlgMap
              , scopeMap = s'.scopeMap
              , descMap = s'.descMap
              , mixfixRegistry = combinedMixfixRegistry
              }

-- | Returns: (resolved module, top-level CheckInfo, mixfix registry from this module)
checkProgram :: Module Name -> Check (Module Resolved, [CheckInfo], MixfixRegistry)
checkProgram written = do
  -- 'withScanTypeAndSigEnvironment', with two steps between scanning the
  -- types and scanning the definitions: once every synonym body is
  -- resolved, a cycle among them is found and its members are given no body
  -- ('quarantineResolvedSynonymCycles'); and once the module's constructors
  -- are known, a run of clauses that the parser grouped on bare names alone
  -- is told apart from a run of overloads ('separateOverloads').
  rdeclares <- scanDeclares scanTyDeclModule inferTyDeclModule written
    >>= quarantineResolvedSynonymCycles
  withDeclares rdeclares do
    module' <- separateOverloads written
    warnClauseArityChange module'
    rdecides <- scanFunSigModule module'
    withDecides rdecides do
      -- Every binding made from here on is local, inside a body: see
      -- 'scopeDepth'.
      (rprog, topEnv) <- local (set #scopeDepth 1) (inferProgram module')
      -- Build the mixfix registry from THIS module's function signatures
      -- so it can be propagated to importing modules
      let localMixfixRegistry = buildMixfixRegistry rdecides
      pure (rprog, topEnv, localMixfixRegistry)

-- | Warn about a definition that looks like one more clause of the group above
-- it and is not: it has the group's name and no GIVEN of its own, and another
-- number of inputs than the group has patterns.
--
-- @DECIDE f Red IS 1@, @DECIDE f c IS 2@ and @DECIDE f Red Blue IS 3@: the
-- parser gathers the clauses that have the same name and the same number of
-- patterns, so the third is read as a definition of its own, which takes two
-- inputs and calls them @Red@ and @Blue@. It checks, and @f Green Red@ gives
-- 3. A GIVEN of its own would have said that a rule of its own is meant, so a
-- definition with one is not asked about. Only a definition that is not itself
-- a group is: two or more clauses with a distinguishable pattern are a
-- deliberate rule. Run on the module as 'separateOverloads' leaves it, so a
-- run of overloads is not mistaken for a group.
warnClauseArityChange :: Module Name -> Check ()
warnClauseArityChange (MkModule _ _ sec) = goSection sec
  where
    goSection (MkSection _ _ _ decls) = do
      for_ (zip decls (drop 1 decls)) \ case
        (Decide _ (MkDecide gann _ (MkAppForm _ ghd _ _) _), Decide _ (MkDecide dann (MkTypeSig _ (MkGivenSig _ []) Nothing) (MkAppForm _ hd args _) _))
          | Just matrix <- view annPmMatrix gann
          , Nothing <- view annPmMatrix dann
          , rawName hd == rawName ghd
          , length args /= length matrix.scrutinees
          , Just r <- rangeOf hd ->
              addWarning (ClauseArityChanged r hd (length matrix.scrutinees) args)
        _ -> pure ()
      for_ decls \ case
        Section _ sub -> goSection sub
        _ -> pure ()

-- | Turn each run of clauses that the parser grouped only because their bare
-- names differ ('L4.Parser.decidePatternMatch') back into the separate
-- definitions it would have been without clause groups, when none of those
-- names is a constructor.
--
-- The parser groups @DECIDE f TRUE IS 1@ / @DECIDE f FALSE IS 0@, and also
-- @show n MEANS n + 1@ / @show b MEANS b AND TRUE@, because a bare name in a
-- pattern could be a constructor or a new name, and only resolving it tells
-- which. The second run is two overloads, told apart by their types; read as
-- one group, its first clause matched every input and the second was never
-- used, and a file that runs on @main@ did not check. So here, where
-- constructors are known: a run in which no pattern is a literal, an applied
-- constructor or a name that resolves to a constructor is checked as the
-- definitions it is made of, the first with the run's signature and the rest
-- with none, as the parser reads them when it does not group them, and each
-- with its own clause's head, @AKA@ and annotations ('PmMatrixClause'). A run
-- with a name that is a constructor stays a group, misspellings included:
-- @Red@ / @Gren@ / @Blue@ is a group whose @Gren@ binds a new name, and
-- whose last clause is reported as never used.
--
-- A name that is its column's own input matches anything rather than naming
-- a constructor, as the desugarer reads it ('patAlwaysMatchesAs'), so it is
-- not asked about. Only top-level definitions are ever grouped.
separateOverloads :: Module Name -> Check (Module Name)
separateOverloads (MkModule mann uri sec) = MkModule mann uri <$> goSection sec
  where
    goSection (MkSection sann mn maka decls) =
      MkSection sann mn maka . concat <$> traverse goDecl decls
    goDecl = \ case
      Decide tann d -> overloadsOf d >>= \ case
        Just (d1 : ds) -> pure (Decide tann d1 : map (Decide emptyAnno) ds)
        _ -> pure [Decide tann d]
      Section sann sub -> List.singleton . Section sann <$> withSectionImports sub (goSection sub)
      other -> pure [other]

    overloadsOf :: Decide Name -> Check (Maybe [Decide Name])
    overloadsOf (MkDecide ann sig (MkAppForm aann hd _ _) body) =
      case view annPmMatrix ann of
        Just matrix
          | let patterns = map (.patterns) matrix.clauses
          , length patterns >= 2
          , Just names <- traverse (traverse barePatternName) patterns -> do
              let asked = [ n | ns <- names, (s, n) <- zip matrix.scrutinees ns, rawName n /= rawName s ]
              anyConstructor <- or <$> traverse isConstructor asked
              pure if anyConstructor then Nothing else do
                bodies <- clauseBodies matrix.scrutinees patterns body
                guard (length bodies == length names)
                pure
                  [ if i == 0
                      then MkDecide (set annPmMatrix Nothing ann) sig (MkAppForm aann hd ns cl.clauseAka) b
                      else MkDecide (clauseAnno cl b) noSignature (MkAppForm emptyAnno cl.clauseHead ns cl.clauseAka) b
                  | (i, cl, ns, b) <- List.zip4 [0 :: Int ..] matrix.clauses names bodies
                  ]
        _ -> pure Nothing

    -- One whose name is not in scope counts too: the input's type can be in
    -- reach where its constructors are not ('membersOutOfScope').
    isConstructor n = do
      outOfScopeHere <- memberByType (== Constructor) n
      if null outOfScopeHere then isJust <$> quietly (resolveConstructor n) else pure True

    barePatternName = \ case
      PatApp _ n [] -> Just n
      _ -> Nothing

    noSignature = MkTypeSig emptyAnno (MkGivenSig emptyAnno []) Nothing


    -- From the clause's head to the end of its body: the key under which its
    -- signature is found ('scanFunSigDecide'), distinct for every clause.
    clauseSpan cl b = do
      h <- cl.headRange
      r <- rangeOf b
      pure MkSrcRange { start = h.start, end = r.end, length = h.length + r.length, moduleUri = h.moduleUri }

    -- A location without tokens, read off a hole as a name's is
    -- ('L4.Parser.givenInputBinding'); the tokens stay with the first
    -- definition, whose annotation holds the whole run's.
    rangedAnno r = mkAnno [mkHoleWithSrcRangeHint r]

    -- A later definition carries what was written for its own clause: the
    -- @\@desc@ or @\@export@ above it, one of them if there are several, as
    -- a definition keeps ('PmMatrixClause' @clauseDescs@, 'pickDesc'); its
    -- head, with any @\@nlg@ above it, and its @AKA@ come with the clause.
    clauseAnno cl b = maybe id setDesc (pickDesc cl.clauseDescs) (rangedAnno (clauseSpan cl b))

withDecides :: [FunTypeSig] -> Check a -> Check a
withDecides rdecides =
  extendKnownGlobalMany topDecides . local \s -> s
    { functionTypeSigs = Map.fromList $ mapMaybe (\d -> (,d) <$> rangeOf d.anno) rdecides
    , mixfixRegistry = unionMixfixRegistry (buildMixfixRegistry rdecides) s.mixfixRegistry
    }
  where
    topDecides = fmap (.name) rdecides

withExtraMixfix :: MixfixRegistry -> Check a -> Check a
withExtraMixfix mixfixAdds =
  local (updateMixfix mixfixAdds)
  where
    updateMixfix :: MixfixRegistry -> CheckEnv -> CheckEnv
    updateMixfix adds = over #mixfixRegistry (unionMixfixRegistry adds)

dedupCheckInfos :: [CheckInfo] -> [CheckInfo]
dedupCheckInfos = go Set.empty []
  where
    go _ acc [] = reverse acc
    go seen acc (ci:cis) =
      let ciNames = ci.names
          overlaps = any (`Set.member` seen) ciNames
          seen' = List.foldl' (flip Set.insert) seen ciNames
      in if overlaps
          then go seen acc cis
          else go seen' (ci:acc) cis

-- | Build the mixfix registry from a list of FunTypeSigs.
-- The registry maps from the first keyword of each mixfix function to the list
-- of FunTypeSigs that have that keyword, enabling efficient lookup at call sites.
buildMixfixRegistry :: [FunTypeSig] -> MixfixRegistry
buildMixfixRegistry sigs =
  let entries = mapMaybe toEntry sigs
      byCanon = Map.fromListWith (++) [(cn, [s]) | (cn, _fk, _kws, s) <- entries]
      byFirst = Map.fromListWith (++) [(fk, [cn]) | (cn, Just fk, _kws, _s) <- entries]
      kwSet   = Set.fromList [kw | (_cn, _fk, kws, _s) <- entries, kw <- kws]
  in MkMixfixRegistry byCanon byFirst kwSet
  where
    toEntry :: FunTypeSig -> Maybe (RawName, Maybe RawName, [RawName], FunTypeSig)
    toEntry sig = case sig.mixfixInfo of
      Nothing -> Nothing
      Just info ->
        Just ( canonicalMixfixName info
             , firstKeyword info
             , info.keywords
             , sig
             )

withDeclares :: [DeclChecked DeclareOrAssume] -> Check a -> Check a
withDeclares rdecls =
  let
    (rdeclares, rassumes) = partitionEithers (mapMaybe go rdecls)
    go :: DeclChecked DeclareOrAssume
          -> Maybe (Either (SrcRange, DeclChecked (Declare Resolved)) (SrcRange, DeclChecked (Assume Resolved)))
    go (MkDeclChecked (Left  a) cis) = Left  . (, MkDeclChecked a cis) <$> rangeOf a
    go (MkDeclChecked (Right a) cis) = Right . (, MkDeclChecked a cis) <$> rangeOf a
  in
    -- NOTE: union with the enclosing scope's declarations rather than replacing
    -- them: WHERE/LET locals are also brought into scope via this function, and
    -- pattern exhaustiveness analysis of their bodies needs the enclosing
    -- module's DECLAREs to enumerate constructors.
    extendKnownGlobalMany topDeclares . local \s -> s
      { declareDeclarations = Map.fromList rdeclares <> s.declareDeclarations
      , assumeDeclarations = Map.fromList rassumes <> s.assumeDeclarations
      }
    where
      topDeclares = foldMap (.publicNames) rdecls

withDeclareTypeSigs :: [DeclTypeSig] -> Check a -> Check a
withDeclareTypeSigs rdeclares =
  extendKnownGlobalMany topDeclares . local \s -> s
    { declTypeSigs = Map.fromList $ mapMaybe (\d -> (,d) <$> rangeOf d.anno) rdeclares
    }
  where
    topDeclares = fmap (.name) rdeclares

lookupFromCheckEnv :: (CheckEnv -> Map SrcRange a) -> Anno -> Check a
lookupFromCheckEnv sel ann = case rangeOf ann of
  Nothing ->
    fatalInternalError (MissingSrcRangeForDeclaration ann)
  Just r -> do
    topEnv <- asks sel
    case Map.lookup r topEnv of
      Nothing ->
        fatalInternalError (MissingDeclForSrcRange ann)
      Just x -> pure x

lookupFunTypeSigByAnno :: Anno -> Check FunTypeSig
lookupFunTypeSigByAnno = lookupFromCheckEnv (.functionTypeSigs)

lookupDeclTypeSigByAnno :: Anno -> Check DeclTypeSig
lookupDeclTypeSigByAnno = lookupFromCheckEnv (.declTypeSigs)

lookupDeclareCheckedByAnno :: Anno -> Check (DeclChecked (Declare Resolved))
lookupDeclareCheckedByAnno = lookupFromCheckEnv (.declareDeclarations)

lookupAssumeCheckedByAnno :: Anno -> Check (DeclChecked (Assume Resolved))
lookupAssumeCheckedByAnno = lookupFromCheckEnv (.assumeDeclarations)

-- | Combines environment and entityInfo into one single list
--
-- This is currently used to generate completions.
--
combineEnvironmentEntityInfo :: Environment -> EntityInfo -> Map RawName [CheckEntity]
combineEnvironmentEntityInfo env ei =
  Map.unionsWith catUnq $ foldMap (uncurry lookupUniques) $ Map.toList env
  where
  lookupUniques rn = mapMaybe \unique -> do
    (_, ce) <- ei Map.!? unique
    pure $ Map.singleton rn [ce]
  catUnq a b = nub $ a <> b -- if there are multiple of the same checkEntity, throw them out

-- | Can be used to apply the final substitution after type-checking, expanding
-- inference variables whenever possible.
--
applyFinalSubstitution :: ApplySubst a => Substitution -> NormalizedUri -> a -> a
applyFinalSubstitution subst moduleUri t =
  let
    cs = mkInitialCheckState subst
    ce = mkInitialCheckEnv moduleUri Map.empty Map.empty
  in
    case runCheckUnique (applySubst t) ce cs of
      (w, _cs') ->
        let
          (_errs, r) = runWith w
        in
          r

-- | Helper function to run the check monad and expect a unique result.
--
-- INVARIANT (callers must guarantee determinism): every alternative-producing
-- path under 'checkProgram' must be collapsed by 'prune' (or 'softprune')
-- before results merge into the module traversal. At the time of writing, the
-- forking consumers are all pruned: the scan phases prune per declaration
-- ('scanTyDeclDeclare', 'inferTyDeclDeclare', 'scanFunSigDecide'),
-- 'inferTopDecl' prunes Declare/Decide/Assume/Timezone, and 'inferDirective'
-- prunes LazyEval/LazyEvalTrace/Check/Contract/Assert/AssertRefused; Import/Section name
-- handling is deterministic ('def'/'ref'). The other two callers of this
-- function only run 'applySubst', which never forks.
--
-- If you add a directive or top-level declaration case that runs
-- 'checkExpr'/'inferExpr', wrap it in 'prune', or the 'error' below becomes
-- reachable from ordinary user input (this happened for #ASSERT and
-- TIMEZONE IS; see specs/as-built/tc-soundness.md). We deliberately keep these arms as 'error'
-- rather than auto-recovering: now that those are pruned, reaching them
-- requires a compiler bug (a missing 'prune'), and failing loudly in
-- CI/golden runs beats silently
-- committing to an arbitrary typing. The CLI/LSP drivers have catch-alls
-- that keep interactive sessions alive.
runCheckUnique :: Check a -> CheckEnv -> CheckState  -> (With CheckErrorWithContext a, CheckState)
runCheckUnique c e s =
  case runCheck c e s of
    [] -> error "internal error: expected unique result, got none"
    [(w, s')] -> (w, s')
    _ -> error "internal error: expected unique result, got several"

-- ------------------------------------
-- Check Primitives
-- ------------------------------------

instantiate :: Type' Resolved -> Check (Type' Resolved)
instantiate (Forall _ann ns t) = do
  substitution <- Map.fromList <$> traverse (\ n -> let (u, o) = getUniqueName n; r = rawName o in fresh r >>= \ v -> pure (u, v)) ns
  pure (substituteType substitution t)
instantiate t             = pure t

-- | Make a type application from a type variable. Also change defining
-- occurrences into references.
--
-- This is because this function is used to build the types of constructors
-- and selectors, where we build a type from the original type declaration
-- which has defining occurrences of the type variables.
--
tyvar :: Resolved -> Type' Resolved
tyvar (Def u n) = TyApp emptyAnno (Ref n u n) []
tyvar r         = TyApp emptyAnno r           []

checkBinOp ::
     Type' Resolved
  -> Type' Resolved
  -> Type' Resolved
  -> Text
  -> (Anno -> Expr Resolved -> Expr Resolved -> Expr Resolved)
  -> Anno
  -> Expr Name
  -> Expr Name
  -> Check (Expr Resolved, Type' Resolved)
checkBinOp t1 t2 tr opname op ann e1 e2 = do
  e1' <- checkExpr (ExpectBinOpArgContext opname 1) e1 t1
  e2' <- checkExpr (ExpectBinOpArgContext opname 2) e2 t2
  pure (op ann e1' e2', tr)

-- Phase 4.
inferDeclare :: Declare Name -> Check (Declare Resolved, [CheckInfo])
inferDeclare (MkDeclare ann _tysig appForm _t) =
  errorContext (WhileCheckingDeclare (getName appForm)) do
    lookupDeclareCheckedByAnno ann >>= \ d -> pure (d.payload, d.publicNames)

-- | We allow assumptions for types, but we could potentially be more
-- sophisticated here.
--
-- In particular, we currently treat assumed types as enumeration types with no known
-- constructors (empty types). It would be better to have a dedicated case for these.
--
-- TODO: I think the checking whether we have a type declaration or a term
-- declaration is off, because we can have a type declaration of the form
--
-- @
-- GIVETH A TYPE
-- ASSUME T
-- @
--
-- which would currently not match the first case.
--
inferAssume :: Assume Name -> Check (Assume Resolved, [CheckInfo])
inferAssume (MkAssume ann _tysig appForm (Just (Type _tann))) = do
  -- declaration of a type
  errorContext (WhileCheckingAssume (getName appForm)) do
    lookupAssumeCheckedByAnno ann >>= \ d -> pure (d.payload, d.publicNames)
inferAssume (MkAssume ann _tysig appForm mt) = do
  -- declaration of a term
  errorContext (WhileCheckingAssume (getName appForm)) do
    lookupFunTypeSigByAnno ann >>= \ dHead -> do
        -- check that the given result type matches the result type in the type signature
        extendKnownMany dHead.arguments do
          rmt <- case mt of
            Nothing -> pure Nothing
            Just t  -> do
              rt' <- inferType t
              expect (ExpectAssumeSignatureContext (rangeOf dHead.resultType)) dHead.resultType rt'
              pure (Just rt')

          -- See Note [Adding type information to all binders]
          assume <-
            MkAssume dHead.anno
              <$> traverse resolvedType dHead.rtysig
              <*> traverse resolvedType dHead.rappForm
              <*> pure rmt
              >>= nlgAssume
          pure (assume, [dHead.name])

inferDirective :: Directive Name -> Check (Directive Resolved)
inferDirective (LazyEval ann e) = errorContext (WhileCheckingExpression e) do
  (re, _) <- prune $ inferExpr e
  pure (LazyEval ann re)
inferDirective (LazyEvalTrace ann e) = errorContext (WhileCheckingExpression e) do
  (re, _) <- prune $ inferExpr e
  pure (LazyEvalTrace ann re)
inferDirective (Check ann e) = errorContext (WhileCheckingExpression e) do
  (re, te) <- prune $ inferExpr e
  addError (CheckInfo te (rangeOf ann))
  pure (Check ann re)
inferDirective (Contract ann e t evs) = errorContext (WhileCheckingExpression e) do
  partyT <- fresh (NormalName "party")
  actionT <- fresh (NormalName "action")
  let contractT = contract partyT actionT
      eventT = event partyT actionT
  re <- prune $ checkExpr ExpectRegulativeContractContext e contractT
  rt <- prune $ checkExpr ExpectRegulativeTimestampContext t number
  revs <- traverse (prune . flip (checkExpr ExpectRegulativeEventContext) eventT) evs
  pure (Contract ann re rt revs)
inferDirective (AssertRefused ann e mmsg) = errorContext (WhileCheckingExpression e) do
  -- NOT checked against BOOLEAN: the asserted expression is expected to refuse,
  -- and a refusal is at any type, so the expression may have any type at all.
  -- The 'prune' is load-bearing, as in the sibling cases: an ambiguous expression
  -- must surface as an 'AmbiguousTermError' and not reach 'runCheckUnique'.
  (e', _) <- prune $ inferExpr e
  mmsg' <- traverse (\m -> prune $ checkExpr ExpectAssertRefusedBecauseContext m string) mmsg
  pure (AssertRefused ann e' mmsg')
inferDirective (Assert ann e) = errorContext (WhileCheckingExpression e) do
  -- The 'prune' is load-bearing: like the sibling directive cases above, we must
  -- collapse candidate results here, so that an ambiguous-but-well-typed expression
  -- surfaces as an 'AmbiguousTermError' diagnostic instead of leaking multiple
  -- results into 'runCheckUnique' (which calls 'error'). See specs/as-built/tc-soundness.md.
  e' <- prune $ checkExpr ExpectAssertContext e boolean
  pure (Assert ann e')

-- We process imports prior to normal scope- and type-checking. Therefore, this is trivial.
inferImport :: Import Name -> Check (Import Resolved)
inferImport (MkImport ann n mr) = do
  let otherModule = fmap (MkSrcRange zeroSrcPos zeroSrcPos 0) mr
  m <- def (overAnno (\(Anno extra _mrange _csns) -> Anno extra otherModule [mkHoleWithSrcRangeHint otherModule]) n)
  rn <- ref n m
  pure (MkImport ann rn mr)

-- | Checks a section that has a § heading with the names its own IMPORTs bring
-- in ('sectionImports') in scope. They stay in scope for the sections under
-- it, and go out of scope where the section ends.
--
-- What the section imports has priority over what comes from outside it: a
-- definition of the file outside the section, an import at the top of the
-- file, or an import of a section around it. An outer name gives way when one
-- of these imports has the name too and fits wherever the outer one does
-- ('givesWayTo'). An outer name of another type stays, and which of the two is
-- meant is decided by type, as for any name with several meanings. The
-- section's own definitions and what it imports are on one level: a clash
-- between those is reported, as it is at the top of a file.
withSectionImports :: Section Name -> Check a -> Check a
withSectionImports sec@(MkSection _ _ _ decls) act = do
  imports <- asks (.sectionImports)
  case mapMaybe (`Map.lookup` imports) [ u | Import _ (MkImport _ _ (Just u)) <- decls ] of
    [] -> act
    imported -> do
      subst <- use #substitution
      local (bringIn subst imported) act
  where
    bringIn :: Substitution -> [SectionImport] -> CheckEnv -> CheckEnv
    bringIn subst imported env =
      env
        { environment = Map.unionWith List.union (foldr (Map.adjust stays) env.environment (Map.keys gaveWay)) names
        , mixfixRegistry = List.foldl' unionMixfixRegistry env.mixfixRegistry (map (.importedMixfixRegistry) imported)
        , membersOutOfScope = Map.unionWith List.union (Map.mapKeysWith List.union unqualified (Map.map (filter isMemberOf) gaveWay)) env.membersOutOfScope
        }
      where
        names = Map.unionsWith List.union (map (.importedEnvironment) imported)
        stays = filter (`Set.notMember` allGaveWay)
        allGaveWay = Set.fromList (concat gaveWay)
        isMemberOf u = maybe False (isMember . snd) (Map.lookup u env.entityInfo)

        -- The outer meanings that give way, by name. A type first: its
        -- constructors are compared as if it were the type it gives way to.
        gaveWay = Map.filter (not . null) (Map.intersectionWith (losing outerTypes) env.environment names)
        outerTypes = Set.fromList (concat (Map.intersectionWith (losing Set.empty) env.environment names))

        losing :: Set Unique -> [Unique] -> [Unique] -> [Unique]
        losing types outer inner =
          [ u
          | u <- outer
          , u `notElem` inner
          , not (definedHere u)
          , Just (_, entity) <- [Map.lookup u env.entityInfo]
          , or [ givesWayTo env subst types entity i | v <- inner, Just (_, i) <- [Map.lookup v env.entityInfo] ]
          ]

        -- Whether a definition is one of this section, or of one under it.
        definedHere u =
          u.moduleUri == env.moduleUri && fromMaybe False do
            (n, _) <- Map.lookup u env.entityInfo
            r <- rangeOf n
            whole <- rangeOf sec
            pure (whole.start <= r.start && r.end <= whole.end)

-- | Whether an outer meaning of a name gives way to one that a section
-- imports: whether the imported one fits wherever the outer one does. Then the
-- outer one could only ever be a second candidate, and never the only one.
--
-- - A type gives way to a type with as many parameters, and a section heading
--   to a section heading.
-- - A term gives way to a term of the same type, or of a more general one. A
--   constructor of a type that gives way itself, one of the given set, is
--   compared as if it made the type of that name that is imported.
givesWayTo :: CheckEnv -> Substitution -> Set Unique -> CheckEntity -> CheckEntity -> Bool
givesWayTo env subst types outer inner = case (outer, inner) of
  (KnownType k _ _, KnownType k' _ _)     -> k == k'
  (KnownSection _, KnownSection _)        -> True
  (KnownTerm t tk, KnownTerm t' tk')      -> atLeastAsGeneral env subst (sameType (tk == Constructor && tk' == Constructor)) t' t
  _                                       -> False
  where
    sameType constructors r r' =
      getUnique r == getUnique r'
        || constructors && getUnique r' `Set.member` types && unqualified (rawName (getOriginal r)) == unqualified (rawName (getOriginal r'))

-- | Whether the first type, of a term, can be used wherever the second can:
-- whether some choice of its own type variables makes it the second. A type
-- that is not known yet can be any. The test for one type name being the other
-- is given.
atLeastAsGeneral :: CheckEnv -> Substitution -> (Resolved -> Resolved -> Bool) -> Type' Resolved -> Type' Resolved -> Bool
atLeastAsGeneral env subst sameName general specific =
  isJust (go synonymExpansionFuel Map.empty general' specific')
  where
    (free, general') = peelForall general
    (_, specific') = peelForall specific

    go :: Int -> Map Unique (Type' Resolved) -> Type' Resolved -> Type' Resolved -> Maybe (Map Unique (Type' Resolved))
    go fuel chosen g t
      | fuel <= 0 = Nothing
      | otherwise = case (g, t) of
          (InfVar _ _ i, _) -> maybe (Just chosen) (\ g' -> go fuel chosen g' t) (Map.lookup i subst)
          (_, InfVar _ _ i) -> maybe (Just chosen) (go fuel chosen g) (Map.lookup i subst)
          (TyApp _ v [], _) | getUnique v `Set.member` free ->
            case Map.lookup (getUnique v) chosen of
              Nothing -> Just (Map.insert (getUnique v) t chosen)
              Just t' | key t' == key t -> Just chosen
                      | otherwise -> Nothing
          (TyApp _ r gs, TyApp _ r' ts)
            | sameName r r', length gs == length ts -> all' fuel chosen (zip gs ts)
          (TyApp _ r gs, _) | Just g' <- pureExpandSynonym env r gs -> go (fuel - 1) chosen g' t
          (_, TyApp _ r ts) | Just t' <- pureExpandSynonym env r ts -> go (fuel - 1) chosen g t'
          (Fun _ gs g', Fun _ ts t')
            | length gs == length ts ->
                all' fuel chosen (zip (optionallyNamedTypeType <$> gs) (optionallyNamedTypeType <$> ts) <> [(g', t')])
          _ | key g == key t -> Just chosen
            | otherwise -> Nothing

    all' fuel = foldM (\ chosen (g, t) -> go fuel chosen g t)
    key = typeKey . substituteInfVars subst

-- | The last part of a name: @age@ of @\`Part A\`.age@.
unqualified :: RawName -> RawName
unqualified = \ case
  QualifiedName _ n -> NormalName n
  n -> n

-- | Whether an entity is a field or a constructor of a type.
isMember :: CheckEntity -> Bool
isMember = \ case
  KnownTerm _ Selector         -> True
  KnownTerm _ ComputedSelector -> True
  KnownTerm _ Constructor      -> True
  _                            -> False

-- | The fields and constructors a module's imports bring with their names not
-- in scope ('membersOutOfScope'). There are none unless a file in reach has an
-- IMPORT under a § heading.
membersNotInScope :: CheckEnv -> Map RawName [Unique]
membersNotInScope env =
  Map.fromListWith (flip (<>))
    [ (unqualified (rawName n), [u])
    | (u, (n, entity)) <- Map.toList env.entityInfo
    , isMember entity
    , u `Set.notMember` inScope
    ]
  where
    inScope = Set.fromList (concat env.environment)

-- | The fields or constructors of this name that belong to a type in reach and
-- are not in scope here.
memberByType :: (TermKind -> Bool) -> Name -> Check [(Unique, Type' Resolved)]
memberByType wanted n = do
  env <- ask
  pure
    [ (u, t)
    | u <- Map.findWithDefault [] (rawName n) env.membersOutOfScope
    , u `notElem` Map.findWithDefault [] (rawName n) env.environment
    , Just (_, KnownTerm t tk) <- [Map.lookup u env.entityInfo]
    , wanted tk
    ]

-- | Runs a check with a name that means these things and nothing else.
meaningOnly :: Name -> [Unique] -> Check a -> Check a
meaningOnly n us = local (over #environment (Map.insert (rawName n) us))

inferSection :: Section Name -> Check (Section Resolved, [CheckInfo])
inferSection (MkSection ann mn maka topdecls) = do
  -- NOTE: we currently treat section names as defining occurrences, but they play no further role
  rmn <- traverse def mn
  rmaka <-
    case rmn of
      Nothing -> pure Nothing -- we do not support anonymous sections with AKAs
      Just rn -> traverse (inferAka rn) maka

  (rtopdecls, topDeclExtends) <- unzip <$> traverse inferTopDecl topdecls

  pure (MkSection ann rmn rmaka rtopdecls, concat topDeclExtends)

inferLocalDecl :: LocalDecl Name -> Check (LocalDecl Resolved, [CheckInfo])
inferLocalDecl (LocalDecide ann decide) = do
  refused <- refuseDefinitionsInMixfixForm decide
  (rdecide, extends) <- softprune $ (if refused then withoutWarnings else id) (inferDecide decide)
  pure (LocalDecide ann rdecide, extends)
inferLocalDecl (LocalAssume ann assume) = do
  (rassume, extends) <- softprune $ inferAssume assume
  pure (LocalAssume ann rassume, extends)

inferTopDecl :: TopDecl Name -> Check (TopDecl Resolved, [CheckInfo])
inferTopDecl (Declare ann declare) = do
  (rdeclare, extends) <- prune $ inferDeclare declare
  pure (Declare ann rdeclare, extends)
inferTopDecl (Decide ann decide) = do
  refuseExportedClausesWithoutGiven decide
  refused <- refuseDefinitionsInMixfixForm decide
  (rdecide, extends) <- prune $ (if refused then withoutWarnings else id) (inferDecide decide)
  pure (Decide ann rdecide, extends)
inferTopDecl (Assume ann assume) = do
  (rassume, extends) <- prune $ inferAssume assume
  pure (Assume ann rassume, extends)
inferTopDecl (Directive ann directive) = do
  rdirective <- inferDirective directive
  pure (Directive ann rdirective, [])
inferTopDecl (Import ann import_) = do
  rimport_ <- inferImport import_
  pure (Import ann rimport_, [])
inferTopDecl (Section ann sec) = do
  (sec', extends) <- withSectionImports sec (inferSection sec)
  pure (Section ann sec', extends)
inferTopDecl (Timezone ann tzExpr) = errorContext (WhileCheckingExpression tzExpr) do
  -- Both the 'errorContext' and the 'prune' are load-bearing (mirrors LazyEval):
  -- 'prune' collapses ambiguous candidates into an 'AmbiguousTermError' diagnostic
  -- (instead of crashing in 'runCheckUnique'), and the context supplies the
  -- source range for that diagnostic. See specs/as-built/tc-soundness.md.
  (rtzExpr, _ty) <- prune $ inferExpr tzExpr
  pure (Timezone ann rtzExpr, [])

-- TODO: Somewhere near the top we should do dependency analysis. Note that
-- there is a potential problem. If we use type-directed name resolution but
-- also allow forward references, then how are we going to determine mutual
-- recursion? Optimistically, pessimistically, something in between?
--
inferProgram :: Module  Name -> Check (Module  Resolved, [CheckInfo])
inferProgram (MkModule ann uri section) = do
  (rsections, extends) <- inferSection section
  pure (MkModule ann uri rsections, extends)

-- | This covers constants and functions being defined.
--
-- These have an optional type signature. We require some compatibility between
-- the formal arguments given in the definition itself, and the formal arguments
-- given in the type signature.
--
-- TODO: This is more complicated due to potential polymorphism.
--
inferDecide :: Decide Name -> Check (Decide Resolved, [CheckInfo])
inferDecide dec@(MkDecide ann _tysig _appForm expr) = do
  decideErrorContext dec do
    lookupFunTypeSigByAnno ann >>= \ dHead -> do
        -- The respelled inputs come first, so that each input's own name is
        -- the one its entity is recorded under.
        decide <- extendKnownMany (clauseInputSpellings dec dHead <> dHead.arguments) $ do
          rexpr <- settleOneClause do
            rexpr <- checkExpr (ExpectDecideSignatureContext (rangeOf dHead.resultType)) expr dHead.resultType
            -- Exhaustiveness of a multi-clause pattern-matching group: runs
            -- AFTER the body is checked, so 'applySubst' can resolve
            -- untyped-GIVEN inference variables, and INSIDE 'extendKnownMany',
            -- so the GIVEN binders' entityInfo entries (the column types) are
            -- in scope.
            answered <- checkClauseMatrix dec dHead
            pure (rexpr, answered)
          -- See Note [Adding type information to all binders]
          MkDecide dHead.anno
            <$> traverse resolvedType dHead.rtysig
            <*> traverse resolvedType dHead.rappForm
            <*> pure rexpr
            >>= nlgDecide
        pure (decide, [dHead.name])

-- | Settle the missing-branch warnings of a one-clause group's generated
-- CONSIDERs, once the clause-matrix analysis has run (@m@ returns whether it
-- reached a verdict on the missing clauses).
--
-- A one-clause group's generated CONSIDERs miss exactly what the clause
-- misses, so 'checkConsider' still reports them; but in WHEN terms, located
-- nowhere. When the matrix reached a verdict, it has said the same thing as a
-- clause, at the clause, so they are withdrawn. When it gave up (a value of
-- a type whose values it cannot list, such as a MAYBE or a list, an EXACTLY
-- it cannot read, or more missing clauses than it lists even after the
-- coarse tier of 'uncoveredRows'), they are the only warning the group
-- gets, and are kept, moved to the definition's own location. A clause with
-- a number or a piece of text in it gets a verdict like any other, so its
-- CONSIDER warnings are withdrawn too.
-- A group of two clauses or more never reaches here: its generated CONSIDERs
-- do not report at all.
--
-- Only warnings are dropped, so no candidate's viability changes.
settleOneClause :: Check (a, Bool) -> Check a
settleOneClause m = do
  ctx <- asks (.errorContext)
  MkCheck \ e s ->
    [ (settle ctx w, s') | (w, s') <- runCheck m e s ]
  where
    settle ctx w =
      let (diags, (a, answered)) = runWith w
          keep d@(MkCheckErrorWithContext k _)
            | isOneClauseMissing d = if answered then Nothing else Just (MkCheckErrorWithContext k ctx)
            | otherwise            = Just d
      in foldr With (Plain a) (mapMaybe keep diags)
    -- 'checkConsider' runs under the 'WhileCheckingExpression' context of its
    -- own CONSIDER, so the mark is on the node at the head of the context.
    isOneClauseMissing = \ case
      MkCheckErrorWithContext (CheckWarning (PatternMatchesMissing _)) (WhileCheckingExpression (Consider a _ _) _)
        | Just (PmConsider g _ _) <- view annPmSynthetic a -> g.clauseCount == 1
      _ -> False

-- | The error context for checking a definition.
--
-- The local definitions a multi-clause group is compiled to ('PmFallthrough',
-- see 'L4.Parser.matchClauses') add none: the clauses they hold belong to the
-- group's own definition, which is already the enclosing context, and their
-- names are ones the drafter never wrote and must never be shown.
decideErrorContext :: Decide Name -> Check a -> Check a
decideErrorContext (MkDecide ann _ appForm _) = case view annPmSynthetic ann of
  Just (PmFallthrough _) -> id
  Just (PmUnreachable _) -> id
  _ -> errorContext (WhileCheckingDecide (getName appForm))

-- | Is this local definition one a multi-clause group is compiled to (see
-- 'L4.Parser.matchClauses')?
isClausesBinding :: LocalDecl n -> Bool
isClausesBinding = \ case
  LocalDecide _ (MkDecide ann _ _ _) -> case view annPmSynthetic ann of
    Just (PmFallthrough _) -> True
    Just (PmUnreachable _) -> True
    _ -> False
  LocalAssume {} -> False

-- | A multi-clause group whose clauses have a different number of patterns
-- than its GIVEN names inputs, a GIVEN that declares only type parameters
-- included. The desugarer then made up a name for each input
-- ('L4.Parser.desugarPatternClauses'), so the GIVEN and the definition
-- disagree on every name, and every message about that would be about names
-- the drafter never wrote. Say what is wrong once, at the first clause, and
-- check the group as if its GIVEN named the made-up inputs, untyped, after any
-- type parameters it declares, so that nothing else is reported about them.
--
-- The inputs the GIVEN does name are no inputs of the group, but a clause
-- body may still read one; each is kept in scope at the type the GIVEN
-- declares ('givenInputsInScope'), so that such a body is checked as written
-- and draws no error about the name.
--
-- Returns the signature to check the definition against, and those inputs.
clauseInputsAgainstGiven :: Decide Name -> Check (TypeSig Name, [OptionallyTypedName Name])
clauseInputsAgainstGiven dec@(MkDecide ann tysig@(MkTypeSig tann (MkGivenSig gann otns) mgiveth) appForm _) =
  case view annPmMatrix ann of
    Just matrix | givenMisnamesInputs dec -> do
      let firstHead = listToMaybe matrix.clauses >>= (.headRange)
          givenInputs = filter isTerm otns
      addError (ClausePatternCountMismatch firstHead (getName appForm) (length matrix.scrutinees) (length givenInputs))
      pure (MkTypeSig tann (MkGivenSig gann (filter (not . isTerm) otns <> map untyped matrix.scrutinees)) mgiveth, givenInputs)
    _ -> pure (tysig, [])
  where
    untyped n = MkOptionallyTypedName emptyAnno n Nothing

-- | The inputs a GIVEN names when they are no inputs of its multi-clause group
-- ('clauseInputsAgainstGiven'), in scope at the type the GIVEN declares, or at
-- one nothing constrains when it declares none. Run where the GIVEN's type
-- parameters are in scope, so that a declared type may mention them.
givenInputsInScope :: [OptionallyTypedName Name] -> Check [CheckInfo]
givenInputsInScope = traverse \ (MkOptionallyTypedName _ n mty) -> do
  rn <- def n
  ty <- maybe (fresh (rawName n)) inferType mty
  pure (makeKnown rn (KnownTerm ty Local))

-- | Does this multi-clause group have a GIVEN, but not one that names one
-- input per pattern? (The desugarer made up the inputs' names when it does
-- not; with no GIVEN at all, that is how the inputs are meant to be named.)
givenMisnamesInputs :: Decide Name -> Bool
givenMisnamesInputs (MkDecide ann (MkTypeSig _ (MkGivenSig _ otns) _) _ _) =
  case view annPmMatrix ann of
    Just matrix -> matrix.synthesizedScrutinees && not (null otns)
    Nothing     -> False

-- | Refuse an @\@export@ of a definition written as clauses with patterns,
-- one clause or several, with no GIVEN (ruling M2, option A, 2026-10-08). The
-- desugarer made up its inputs' names ('L4.Parser.generatedName'), and
-- nothing declares their types, so an export would publish inputs that no
-- request can name and that have no declared type to check a value against:
-- jl4-service published @input 1@ and @input 2@, typed "object", and every
-- call failed. Every spelling of @\@export@ counts, as it does for
-- publication ('L4.Export.isExportedDecide'). Clauses with a GIVEN that
-- misnames their inputs are already refused ('clauseInputsAgainstGiven'), and
-- are not refused twice.
--
-- The error is at the @\@export@, which is where the GIVEN it asks for goes.
-- 'L4.Export.isExportedDecide' holds only where there is an @\@export@, and
-- that is parsed from source tokens, so it has a range; the first clause's
-- head is a defensive fallback.
-- Only top-level definitions are published, so 'inferTopDecl' calls this.
refuseExportedClausesWithoutGiven :: Decide Name -> Check ()
refuseExportedClausesWithoutGiven dec@(MkDecide ann (MkTypeSig _ (MkGivenSig _ otns) _) appForm _) =
  case view annPmMatrix ann of
    Just matrix
      | matrix.synthesizedScrutinees
      , not (null matrix.scrutinees)
      , null otns
      , Export.isExportedDecide dec ->
          let at = (view annDesc ann >>= rangeOf) <|> (listToMaybe matrix.clauses >>= (.headRange))
          in addError (ExportedClausesWithoutGiven at (getName appForm))
    _ -> pure ()

-- | Refuse a definition, or a clause, written the way a mixfix rule in scope
-- is written, but not with that rule's inputs.
--
-- A mixfix rule, such as @c `costs` n MEANS n@, is one definition, found by
-- its words wherever it is called, and has no clauses. A line written in its
-- form for one case of it, @Red `costs` 0 MEANS 1@ (a clause, for its
-- literal) or @Red `costs` n MEANS 1@ (a definition), was read as a rule
-- named @Red@ with the inputs @costs@ and the rest: the file checked, and
-- @Red `costs` 0@ went on giving the one definition's answer, 0, where the
-- line meant 1 (found by the pre-review of legalese\/l4-ide#545,
-- 2026-10-13). What the drafter meant is plain from the line, so it is
-- refused, once.
--
-- A line is written like a rule when it has the rule's words where the rule
-- has them, none of them an input its GIVEN names, and as many tokens as the
-- rule. A definition so written is that rule's own, or another of the same
-- words for other types, when every token where the rule has an input is an
-- input its GIVEN names; one that holds a name which is none is refused. A
-- definition whose GIVEN names, where the rule has a word, an input of its
-- own (@total plus y@ with a GIVEN of @plus@ and @y@) is a rule called
-- @total@ that takes those two, beside a rule @a `plus` b@, and is not
-- touched. A clause is never a rule's own, so a clause so written is refused.
--
-- Says whether it refused the definition. A refused definition is still
-- checked, for what it holds, but gives no warnings ('withoutWarnings'): read
-- as what it is not, its clauses miss cases they were never meant to have.
--
-- The rules are those in scope where the definition is: the module's own and
-- its imports', and those of the definitions around it.
--
-- A clause that begins with an input of its GIVEN and then a word that is
-- none, the other sign, needs no rules, and the parser refuses it
-- ('L4.Parser.mixfixFormClause').
refuseDefinitionsInMixfixForm :: Decide Name -> Check Bool
refuseDefinitionsInMixfixForm (MkDecide ann sig (MkAppForm _ hd args _) _) = do
  registry <- asks (.mixfixRegistry)
  let rules = nubOrdOn (.pattern) [ info | sigs <- Map.elems registry.byCanonicalName, Just info <- map (.mixfixInfo) sigs ]
      writtenAs toks =
        [ info
        | info <- rules
        , length info.pattern == length toks
        , and (zipWith slotHolds info.pattern toks)
        ]
      slotHolds = \ case
        MixfixKeyword kw -> \ tok -> tok == Just kw && kw `notElem` inputNames
        MixfixParam _    -> const True
  case view annPmMatrix ann of
    Just matrix ->
      case [ (cl.headRange, rule) | cl <- matrix.clauses, rule : _ <- [writtenAs (Just (rawName cl.clauseHead) : map barePattern cl.patterns)] ] of
        (r, rule) : _ -> True <$ addError (ClauseInMixfixForm r (showMixfixPattern rule))
        [] -> pure False
    Nothing ->
      let toks = hd : args
          strays rule = [ t | (MixfixParam _, t) <- zip rule.pattern toks, rawName t `notElem` inputNames ]
      in case [ (rule, stray) | rule <- writtenAs (map (Just . rawName) toks), stray : _ <- [strays rule] ] of
        (rule, stray) : _ -> True <$ addError (DefinitionInMixfixForm (rangeOf hd) (showMixfixPattern rule) stray)
        [] -> pure False
  where
    inputNames = givenParamNames sig
    barePattern = \ case
      PatApp _ n [] -> Just (rawName n)
      _             -> Nothing

-- | A mixfix rule's form as it is written, such as @c `costs` n@.
showMixfixPattern :: MixfixInfo -> Text
showMixfixPattern info = Text.unwords (map word info.pattern)
  where
    word = \ case
      MixfixKeyword kw -> "`" <> rawNameToText kw <> "`"
      MixfixParam n    -> rawNameToText n

-- | The names a multi-clause group's generated CONSIDERs read its GIVEN
-- inputs by ('L4.Parser.scrutineeRef'): each input's name respelled with
-- 'PreDef', which no source can write, made another name of the same input.
-- A pattern variable that a clause binds, which may have the input's name,
-- then cannot capture the reference. A group with no GIVEN for its inputs
-- needs none: the desugarer's names for them are spelled so already.
clauseInputSpellings :: Decide Name -> FunTypeSig -> [CheckInfo]
clauseInputSpellings dec dHead = case view annPmMatrix (getAnno dec) of
  Just matrix | not matrix.synthesizedScrutinees ->
    [ makeKnown (Def (getUnique r) (MkName (getAnno o) (PreDef (nameToText o)))) ci.checkEntity
    | ci <- dHead.arguments
    , r <- ci.names
    , let o = getOriginal r
    , rawName o `elem` map rawName matrix.scrutinees
    ]
  _ -> []

-- | Check the @LET@ a multi-clause group is compiled to: a binding of the
-- clauses not yet tried ('PmFallthrough', or 'PmUnreachable' after a clause
-- that matches every input), and the current clause, which refers to it.
--
-- Three things differ from an ordinary @LET@, so that what is reported is about
-- the clauses as the drafter wrote them:
--
-- * __Source order.__ The current clause is checked BEFORE the binding of the
--   clauses after it, so the first clause, not the last, settles anything the
--   signature left open: with no GIVETH, a body of the wrong type in a later
--   clause is the one reported, not the earlier clauses that agree.
--
-- * __The group's result type.__ The binding's result IS the group's result,
--   so it is given the type this @LET@ is checked against before its body is
--   checked. A wrong body is then reported at that body, against the declared
--   GIVETH when there is one ("must match its type signature at …"), as in the
--   first clause. Left to inference, the mismatch surfaced where the binding is
--   referenced, a node the drafter never wrote, at no location; and the
--   result type of unreachable clauses, never referenced, was compared with
--   nothing.
--
-- * __Unreachable clauses__ ('PmUnreachable') are checked, but can change
--   nothing. The current clause, which matches every input and never refers
--   to them, is checked outside their binding, so no name in it can resolve
--   to the binding. They are checked against the group's type as it stands,
--   'speculatively': a type error in them is reported, but what they would
--   have inferred (an untyped input taken to be a BOOLEAN, a result taken to
--   be a list of text) is discarded, so a clause that never runs cannot make a
--   caller of the group ill-typed. And they are dropped from the checked tree,
--   so evaluation and every exporter see the group as before they were
--   checked at all.
--
-- The binding has no GIVETH of its own, so its result type is a fresh
-- variable, and unifying it with the group's type cannot fail and adds only a
-- constraint every reference to it already implies.
checkClausesLet :: ExpectationContext -> Anno -> [LocalDecl Name] -> Expr Name -> Type' Resolved -> Check (Expr Resolved)
checkClausesLet ec ann ds e t
  | all isUnreachableClauses ds = do
      re <- checkExpr ec e t >>= nlgExpr
      speculatively $ withScanTypeAndSigEnvironment preScanDecl scanDecl scanFuns ds \ _ ->
        traverse_ inferLocalDecl ds
      pure re
  | otherwise =
      -- The binding is in scope from 'withScanTypeAndSigEnvironment', which
      -- also marks it a lexical local. (Unstable adds it again with
      -- 'extendKnownMany' to mark it; here the mark is already made, and a
      -- second copy of the same name makes every reference to it ambiguous.)
      withScanTypeAndSigEnvironment preScanDecl scanDecl scanFuns ds \ _ -> do
        re <- checkExpr ec e t >>= nlgExpr
        rds <- traverse (fmap fst . (firstM nlgLocalDecl <=< inferLocalDecl)) ds
        setAnnResolvedType t Nothing (LetIn ann rds re)
  where
    preScanDecl = mapMaybeM scanTyDeclLocalDecl
    scanDecl = mapMaybeM inferTyDeclLocalDecl
    scanFuns = mapMaybeM scanFunSigLocalDecl >=> traverse giveGroupResult
    giveGroupResult :: FunTypeSig -> Check FunTypeSig
    giveGroupResult sig
      | isJust (view annPmSynthetic sig.anno) = do
          void (unify sig.resultType t)
          pure sig { resultType = t }
      | otherwise = pure sig
    isUnreachableClauses = \ case
      LocalDecide _ (MkDecide dann _ _ _)
        | Just (PmUnreachable _) <- view annPmSynthetic dann -> True
      _ -> False

-- | Run a check for its diagnostics only: keep what it reports, and throw away
-- everything it learned (the substitution, and what it recorded for hovers),
-- except the supply of fresh names, so that names stay unique. The opposite of
-- 'quietly', which keeps the result and drops the diagnostics. The kept
-- diagnostics have the discarded substitution applied first, so a type they
-- mention prints as what was inferred, not as a bare inference variable.
speculatively :: Check a -> Check ()
speculatively m = MkCheck \ e s ->
  [ (foldr With (Plain ()) diags', s { supply = s''.supply, plural = s'.plural })
  | (w, s') <- runCheck m e s
  , let (diags, _) = runWith w
  , (w', s'') <- take 1 (runCheck (traverse applySubst diags) e s')
  , let (_, diags') = runWith w'
  ]

-- | Exhaustiveness for a multi-clause DECIDE\/MEANS pattern-matching group,
-- run over the SOURCE clause matrix the parser attached to the fused
-- Decide's annotation ('Extension.pmMatrix'). The desugared tree cannot be
-- analysed instead: 'L4.Parser.matchClauses' gives every non-final clause
-- an OTHERWISE (the fall-through reference), so only the final clause's
-- CONSIDERs can be missing anything, and what they miss is a WHEN branch
-- nobody wrote, not a clause.
--
-- Every group is analysed here, one clause or many; the CONSIDERs the group is
-- compiled to never warn about missing branches themselves (see
-- 'checkConsider'), so nothing is reported twice. Returns whether the analysis
-- reached a verdict on the missing clauses (see 'settleOneClause').
--
-- The clauses after one that matches anything are reported here too (see
-- 'warnUnreachableClauses').
--
-- Every bail below is FAIL-OPEN to no warning: no warning is better than a
-- wrong one or a hang.
checkClauseMatrix :: Decide Name -> FunTypeSig -> Check Bool
checkClauseMatrix dec dHead =
  case getAnno dec ^. annPmMatrix of
    -- The clauses do not match the GIVEN ('clauseInputsAgainstGiven'), so
    -- which clauses are missing, or never used, is a question to ask once
    -- they do. Saying it is settled also withdraws a one-clause group's
    -- CONSIDER warnings ('settleOneClause').
    Just matrix | givenMisnamesInputs dec -> do
      warnLaterClauseAnnotations matrix (getName dHead.rappForm)
      pure True
    Just matrix -> do
      warnLaterClauseAnnotations matrix (getName dHead.rappForm)
      recordInputPatterns matrix
      (answered, byNewName) <- analyseMatrix matrix
      warnUnreachableClauses matrix (getName dHead.rappForm) byNewName
      pure answered
    Nothing -> pure False
  where
    MkAppForm _ _ colScruts _ = dHead.rappForm

    -- | A pattern that is its input's own name compiles to nothing
    -- ('L4.Syntax.patAlwaysMatchesAs'), so no checked node sits under it.
    -- Record the input's type there, so that hover on it answers as it does
    -- on the input, not with whatever node encloses it.
    recordInputPatterns :: PmMatrix -> Check ()
    recordInputPatterns matrix = do
      ei <- asks (.entityInfo)
      for_ matrix.clauses \ cl ->
        for_ (zip colScruts cl.patterns) \ (r, p) -> case p of
          PatApp _ n []
            | rawName n == rawName (getName r)
            , Just range <- rangeOf n
            , Just (_, KnownTerm ty _) <- Map.lookup (getUnique r) ei
            -> addInfoForSrcRange range (TypeInfo ty (Just Local))
          _ -> pure ()

    -- | Warns about missing clauses. Returns whether it reached a verdict on
    -- them (not when it bails, nor when there are more than it lists even
    -- after the coarse tier of 'uncoveredRows'), and the first clause that
    -- matches every input because its patterns are new names, with those
    -- names ('newNameCatchAll'). The patterns are resolved even where the
    -- analysis of missing clauses stands down (a list, a value of a type
    -- declared in another module, an EXACTLY it cannot read), because
    -- reading a name as new or as a value does not depend on it.
    analyseMatrix :: PmMatrix -> Check (Bool, Maybe (Int, [Name]))
    analyseMatrix matrix = do
      ei <- asks (.entityInfo)
      let clauseRows = matrix.clauses
          -- Column-count mismatch with any clause bails (mirrors
          -- 'L4.Parser.matchOne', which ignores extra patterns).
          columnCountOk =
            not (null colScruts)
              && all (\ cl -> length cl.patterns == length colScruts) clauseRows
          -- Column types, read off the GIVEN binders' entityInfo entries
          -- (in scope: we are called inside @extendKnownMany
          -- dHead.arguments@).
          mColTypes =
            traverse
              (\ r -> case Map.lookup (getUnique r) ei of
                  Just (_, KnownTerm ty _) -> Just ty
                  _ -> Nothing)
              colScruts
      case mColTypes of
        Just colTypes0 | columnCountOk -> do
          colTypes <- traverse applySubst colTypes0
          -- Re-resolve each clause's patterns against the column types,
          -- 'quietly': the same patterns were already checked inside the
          -- desugared tree, so all diagnostics are discarded (re-emitting
          -- would duplicate every error), and any pattern with no error-free
          -- candidate bails the whole analysis. EXCEPT the column-wildcard
          -- idiom, which must be intercepted BEFORE resolution: see
          -- 'patIsColumnWildcard'.
          rpatssM <-
            forM clauseRows \ cl ->
              forM (zip3 cl.patterns colTypes colScruts) \ (pat, ty, scrutR) ->
                if patIsColumnWildcard scrutR pat
                  then pure (Just (PatVar (getAnno pat) scrutR))
                  else quietly do
                    (rpat, _) <- checkPattern (ExpectPatternScrutineeContext (Var emptyAnno scrutR)) pat ty
                    -- The substitution this check extends is dropped with
                    -- the rest of its state, so the types the annotations
                    -- of a nested pattern carry are resolved against it
                    -- before it goes: 'coveragePattern' reads them, and an
                    -- inference variable left there stands the group down.
                    -- Each pattern has its own, so this is once per pattern,
                    -- not once per group; a type is resolved as it is read
                    -- ('substituteInfVars').
                    subst <- use #substitution
                    pure ((gplate @(Type' Resolved) %~ substituteInfVars subst) rpat)
          resolvedDecls <- asks (Map.elems . (.declareDeclarations))
          let families = constructorFamilies resolvedDecls
              byNewName = traverse sequence rpatssM >>= newNameCatchAll matrix
              -- A clause the analysis cannot count is left out, and one it
              -- cannot read stands the group down ('coveragePattern'); the
              -- column types are the ones after substitution, which the
              -- 'quietly' re-resolution does not record on the patterns.
              missingRows = do
                rpatss <- traverse sequence rpatssM
                rowsM <- traverse (coverageRow ei families colScruts colTypes) rpatss
                uncoveredRows families (length colScruts) (any isNothing rowsM) (catMaybes rowsM)
              withWaitUntils rows =
                rows <> maybe [] (map (nameOpenColumns matrix) . (`missingWaitUntils` rows)) (traverse sequence rpatssM)
              warnMissing rows = case (rows, hullRange matrix) of
                -- The warning must anchor at a real source range; if none
                -- can be produced at all, do not emit.
                (_ : _, Just hull) ->
                  addWarning (PatternClausesMissing hull (getName dHead.rappForm) (length matrix.clauses) rows)
                _ -> pure ()
          case missingRows of
            Just rows -> do
              warnMissing (withWaitUntils (map (renderRow matrix) rows))
              pure (True, byNewName)
            Nothing -> do
              -- A one-clause group's CONSIDERs report a WAITUNTIL themselves,
              -- as they do the rest where the analysis stands down.
              when (length matrix.clauses >= 2) (warnMissing (withWaitUntils []))
              pure (False, byNewName)
        _ -> pure (False, Nothing)

    -- | The first clause whose every pattern matches anything, when at least
    -- one of them does so because it is a new name rather than its input's
    -- own name (the parser already knows of a clause whose patterns are all
    -- input names: 'PmMatrix' @catchAll@). A pattern that is a new name
    -- resolves to a 'PatVar' of that name; a column wildcard to a 'PatVar' of
    -- the input ('patIsColumnWildcard').
    newNameCatchAll :: PmMatrix -> [[Pattern Resolved]] -> Maybe (Int, [Name])
    newNameCatchAll matrix rpatss =
      listToMaybe
        [ (i, newNames)
        | (i, cl, rpats) <- List.zip3 [0 ..] matrix.clauses rpatss
        , all isVarPattern rpats
        , let newNames =
                [ n
                | (PatVar _ r, s, PatApp _ n []) <- List.zip3 rpats colScruts cl.patterns
                , rawName (getName r) /= rawName (getName s)
                ]
        , not (null newNames)
        ]
      where
        isVarPattern = \ case
          PatVar {} -> True
          _ -> False

    -- | A column wildcard at the top of a missing row renders as the
    -- column's GIVEN name — the language's wildcard idiom (the lexer
    -- rejects a bare @_@; a name reusing the GIVEN name desugars to no
    -- test) — so the suggested clause is valid, pasteable L4. A group with
    -- no GIVEN has no such name: its columns are names the desugarer made
    -- up (@input 1@), which no source can write, so the column stays @`_`@
    -- like a nested wildcard, which
    -- 'L4.Syntax.patAlwaysMatchesAs' also reads as matching anything.
    renderRow :: PmMatrix -> [CoveragePattern] -> [Pattern Resolved]
    renderRow matrix =
      zipWith
        (\ scrutR -> \ case
            CovWild | not matrix.synthesizedScrutinees -> PatVar emptyAnno scrutR
            p -> coverageToPattern p)
        colScruts

    -- | The same for a row of 'missingWaitUntils'.
    nameOpenColumns :: PmMatrix -> [Pattern Resolved] -> [Pattern Resolved]
    nameOpenColumns matrix =
      zipWith
        (\ scrutR p -> if isOpen p && not matrix.synthesizedScrutinees then PatVar emptyAnno scrutR else p)
        colScruts

    -- | The hull of the clause-head ranges: first head's start to last
    -- head's end. If any head range is missing, fall back to the Decide's
    -- own range (real: it spans sig + clause group, 'L4.Parser.decideAnno').
    hullRange :: PmMatrix -> Maybe SrcRange
    hullRange matrix = case traverse (.headRange) matrix.clauses of
      Just rs@(r0 : _) ->
        Just MkSrcRange
          { start = r0.start
          , end = (List.last rs).end
          , length = sum (map (.length) rs)
          , moduleUri = r0.moduleUri
          }
      _ -> rangeOf dec

    -- | Mirror of 'L4.Syntax.patAlwaysMatchesAs', which the matrix analysis
    -- MUST agree with: a bare pattern that reuses its own column's
    -- GIVEN\/scrutinee name (or the anonymous wildcard) is compiled by the
    -- desugarer as an unconditional match — 'L4.Parser.matchOne'\/'matchLast'
    -- skip the column entirely, emitting no test — EVEN when that name is
    -- also a nullary constructor of the column type. Re-resolving such a
    -- pattern through 'checkPattern' would try constructor resolution first
    -- ('inferPatternApp' before the variable fallback) and mis-read the row
    -- as covering only that one constructor, producing a
    -- 'PatternClausesMissing' warning that contradicts the run-time
    -- behaviour of a total group. Intercept before resolution and stand in
    -- the wildcard the desugarer actually compiled. Note the reuse test is
    -- against THIS column's scrutinee only: a bare name matching a
    -- DIFFERENT column's GIVEN, or no GIVEN at all, still resolves
    -- normally — exactly as at run time.
    patIsColumnWildcard :: Resolved -> Pattern Name -> Bool
    patIsColumnWildcard scrutR = \ case
      PatApp _ n [] -> nameToText n == "_" || rawName n == rawName (getName scrutR)
      _ -> False

-- | Warns about the clauses of a multi-clause group that can never be tried:
-- the clauses after the first one that matches every input, by its inputs'
-- own names or @_@ (the parser's 'PmMatrix' @catchAll@), or by new names,
-- such as a misspelled value ('checkClauseMatrix'). They get ONE warning,
-- at the first of them, which says how many follow, and names the new names
-- when that is the cause.
--
-- Seam: unstable also warns, once per clause, about a clause its coverage
-- analysis finds redundant because it repeats a clause above. That needs
-- the analysis's redundant rows, which 'uncoveredRows' does not compute; on
-- unstable they arrive here as a further argument, reported as
-- @CoveredByClausesAbove@.
-- | One warning for each @\@desc@, @\@export@ or @\@nlg@ written between two
-- clauses of a group, which uses none of them: the parser keeps them on the
-- later clause ('PmMatrixClause' @clauseDescs@ and @clauseNlgs@), for a run
-- that turns out to be overloads ('separateOverloads'), whose definitions do
-- use them. A group's own are those above its first clause, which the parser
-- reads as a plain definition's.
warnLaterClauseAnnotations :: PmMatrix -> Name -> Check ()
warnLaterClauseAnnotations matrix headName =
  for_ (zip [2 ..] (drop 1 matrix.clauses)) \ (k, cl) -> do
    for_ cl.clauseDescs \ d -> for_ (rangeOf d) \ r ->
      addWarning (ClauseAnnotationUnused r headName k (if (Export.parseDescText (getDesc d)).flags.isExport then "@export" else "@desc") hasGiven)
    for_ cl.clauseNlgs \ nlg -> for_ (rangeOf nlg) \ r ->
      addWarning (ClauseAnnotationUnused r headName k "@nlg" hasGiven)
  where
    hasGiven = not matrix.synthesizedScrutinees

warnUnreachableClauses :: PmMatrix -> Name -> Maybe (Int, [Name]) -> Check ()
warnUnreachableClauses matrix headName newNameCatchAll = do
  let n = length matrix.clauses
      headRangeAt i = case drop i matrix.clauses of
        cl : _ -> cl.headRange
        [] -> Nothing
      firstCatchAll = case (matrix.catchAll, newNameCatchAll) of
        (Just i, Just (j, names)) | j < i -> Just (j, AfterClauseBindingNewName names)
        (Just i, _)                       -> Just (i, AfterClauseMatchingAnything)
        (Nothing, Just (j, names))        -> Just (j, AfterClauseBindingNewName names)
        (Nothing, Nothing)                -> Nothing
      afterCatchAll = case firstCatchAll of
        Just (i, _) | i + 1 < n -> [i + 1 .. n - 1]
        _ -> []
  case (afterCatchAll, firstCatchAll) of
    (firstDead : rest, Just (_, reason)) | Just r <- headRangeAt firstDead ->
      addWarning (PatternClauseUnreachable r headName (reason (length rest)))
    _ -> pure ()

-- | Run a sub-computation for its VALUE only: select the first candidate
-- free of 'SError'-severity diagnostics, DISCARD every diagnostic it
-- emitted along the way, and return 'Nothing' when no candidate is free of
-- errors.
--
-- The caller's 'CheckState' is restored except for the unique 'supply',
-- which advances to the chosen candidate's — fresh uniques minted inside
-- (by 'def' \/ 'newUnique') may survive in the returned value and must not
-- be re-minted. Everything else (substitution, 'infoMap' \/ 'nlgMap' \/
-- 'scopeMap' \/ 'descMap' insertions) is dropped: 'checkClauseMatrix' uses
-- this to RE-check patterns that were already checked inside the desugared
-- tree, and re-emitting their diagnostics or map entries would duplicate
-- every one of them.
-- | Run, leaving out the warnings it gives; its errors and everything else
-- stay.
withoutWarnings :: Check a -> Check a
withoutWarnings m = MkCheck $ \ e s ->
  [ (foldr With (Plain a) (filter ((/= SWarn) . severity) diags), s')
  | (w, s') <- runCheck m e s
  , let (diags, a) = runWith w
  ]

quietly :: Check a -> Check (Maybe a)
quietly m = MkCheck $ \ e s ->
  case filter (errorFree . fst) (runCheck m e s) of
    ((w, s') : _) -> [(Plain (Just (snd (runWith w))), s { supply = s'.supply })]
    [] -> [(Plain Nothing, s)]
  where
    errorFree w = all ((/= SError) . severity) (fst (runWith w))

-- | A clause pattern as the coverage analysis sees it: a wildcard, a
-- constructor applied to argument patterns, or a number or a piece of text.
data CoveragePattern
  = CovWild
  | CovCon Resolved [CoveragePattern]
  | CovLit LitKey Lit
  -- ^ the key is the identity ('litKey'); the 'Lit' is the first spelling
  -- the clauses give it, with its tokens, for rendering ('literalAsWritten')

-- | The identity of a number or a piece of text in a pattern: what the
-- evaluator compares, so @1@ and @1.0@ are one key, and so are @0.10@ and
-- @0.1@. Never compare a 'Lit' itself: its 'Eq' includes the annotation.
data LitKey
  = LitNum Rational
  | LitStr Text
  deriving stock (Eq, Ord, Show)

litKey :: Lit -> LitKey
litKey = \ case
  NumericLit _ r -> LitNum r
  StringLit _ t  -> LitStr t

-- | A clause's patterns as the coverage analysis sees them, column by column
-- ('coveragePattern'): the outer 'Nothing' stands the group down, the inner
-- one leaves the clause out.
coverageRow :: EntityInfo -> Map Unique [(Resolved, Int)] -> [Resolved] -> [Type' Resolved] -> [Pattern Resolved] -> Maybe (Maybe [CoveragePattern])
coverageRow ei families colScruts colTypes pats =
  sequence <$> sequence (zipWith3 (\ s t p -> coveragePattern ei families (Just s) (`sameResolved` s) True (Just t) p) colScruts colTypes pats)

-- | What one pattern covers, read against its column's type.
--
-- * 'Nothing': a pattern the analysis cannot read, which stands the whole
--   group down (fail-open, as every bail): a list cons (LIST's constructors
--   are not in 'constructorFamilies'); an EXACTLY of a value it cannot name
--   in a column whose values it could otherwise list, where reading the
--   clause either way would mis-report; or an EXACTLY whose expression
--   mentions the column's own input (@EXACTLY (n PLUS 0)@ matches every
--   @n@, @EXACTLY (n TIMES 0)@ only @0@), which may match any number of the
--   column's values, so neither reading below is safe. An expression that
--   mentions only OTHER inputs still matches one value of this column per
--   value of theirs, so it is left out as below.
--
-- * @Just Nothing@: an EXACTLY of a value the analysis cannot name
--   (@EXACTLY someConstant@, @EXACTLY (m PLUS 1)@ with @m@ another input) in
--   a column of numbers, text or dates ('isPrimitiveType'). Of the endless
--   values of that column the clause matches one per value of the other
--   columns, and only a clause written with the input's name can cover the
--   rest, which covers that one too; so leaving the clause out turns neither
--   "complete" into "incomplete" nor the reverse, and no suggested clause
--   ever has to render it. The clause is left out of the analysis.
--
-- * @Just (Just p)@: what the pattern covers. A number or a piece of text,
--   bare or under EXACTLY, is one value of its column ('CovLit'); EXACTLY of
--   a value of the column's type is that value; EXACTLY of the column's own
--   input name compares the input with itself, so it matches every input,
--   like the bare name.
--
-- A top-level column is classified by its type after substitution, never by
-- the pattern's annotation; a nested position has only its annotation,
-- resolved as far as the substitution goes ('checkClauseMatrix'), and an
-- inference variable left there is not primitive, so an EXACTLY under it
-- stands the group down. Either way, an input or a field declared under
-- another name for a number, a piece of text or a date (@DECLARE Age IS A
-- NUMBER@) is one: the type is expanded through its synonyms
-- ('expandSynonymsIn') before it is classified.
coveragePattern
  :: EntityInfo
  -> Map Unique [(Resolved, Int)]
  -> Maybe Resolved
  -- ^ the column's input, when it has a name
  -> (Resolved -> Bool)
  -- ^ whether a name an EXACTLY mentions is, or is part of, the column's
  -- input, at every depth
  -> Bool
  -- ^ at the top level of the column, where the input's own name is the
  -- pattern's scrutinee
  -> Maybe (Type' Resolved)
  -- ^ the type at this position, where known
  -> Pattern Resolved
  -> Maybe (Maybe CoveragePattern)
coveragePattern ei families input mentionsInput top colTy = \ case
  PatVar {}     -> Just (Just CovWild)
  PatApp _ c ps -> do
    subs <- traverse (\ p -> coveragePattern ei families input mentionsInput False (annoType p) p) ps
    pure (CovCon c <$> sequence subs)
  PatCons {}    -> Nothing
  PatLit _ l    -> Just (Just (CovLit (litKey l) l))
  PatExpr _ e   -> case e of
    Lit _ l -> Just (Just (CovLit (litKey l) l))
    Var _ r
      | top, Just i <- input, r `sameResolved` i -> Just (Just CovWild)
      | Just fam <- Map.lookup (getUnique r) families
      , Just (c, 0) <- List.find ((`sameResolved` r) . fst) fam
      -> Just (Just (CovCon c []))
    _ | any mentionsInput (toList e) -> Nothing
      | Just ty <- colTy, isPrimitiveType (expandSynonymsIn ei (8 :: Int) ty) -> Just Nothing
      | otherwise -> Nothing
  where
    annoType p = case getAnno p ^. annInfo of
      Just (TypeInfo ty _) -> Just ty
      _ -> Nothing

-- | A type under its synonyms, read off the entity information with no
-- diagnostic: 'L4.TypeCheck.Unify.tryExpandTypeSynonym' would add an
-- internal error for a name with no entry, such as a type from a module that
-- failed to import, on top of the error already reported. At most @k@
-- levels deep.
expandSynonymsIn :: EntityInfo -> Int -> Type' Resolved -> Type' Resolved
expandSynonymsIn _ 0 ty = ty
expandSynonymsIn ei k ty = case ty of
  TyApp _ n ts
    | Just (_, KnownType _ params (Just t)) <- Map.lookup (getUnique n) ei
    -> expandSynonymsIn ei (k - 1) (substituteType (Map.fromList (zipWith (\ p t' -> (getUnique p, t')) params ts)) t)
  _ -> ty

coverageToPattern :: CoveragePattern -> Pattern Resolved
coverageToPattern = \ case
  CovWild      -> PatVar emptyAnno underscoreRef
  CovCon c ps  -> PatApp emptyAnno c (map coverageToPattern ps)
  CovLit _ lit -> PatLit emptyAnno lit

-- | The WAITUNTILs that no row of patterns matches, as rows of patterns, less
-- those that a row already reported as missing would match.
--
-- A WAITUNTIL is an event that nobody acted in: its party and its action are
-- none of the values of the event's party and action types. So a pattern
-- @EVENT party action time@ matches one only where it takes both as names, and
-- rows with an EVENT for every party, or for every action, leave it out. No
-- type lists it, so neither analysis of missing branches can.
--
-- Each EVENT that names a party or an action, at any depth of a row, gives one
-- candidate: the row with a WAITUNTIL there and every name in it open. It is
-- missing when no row can match it ('canMatch'). That reads only the rows, so
-- it answers where both analyses stand down: parties of a type declared in
-- another module, or written with EXACTLY.
--
-- In the rows returned, a WAITUNTIL is an application of 'waitUntilRef' to its
-- time, which is no pattern of the language: 'prettyMissingPattern' writes it
-- as one that is.
missingWaitUntils :: [[Pattern Resolved]] -> [[Pattern Resolved]] -> [[Pattern Resolved]]
missingWaitUntils rows reported =
  [ candidate
  | candidate <- nubOrdOn (map (prettyMissingPattern True)) (concatMap withWaitUntil rows)
  , not (any (and . zipWith canMatch candidate) (rows <> reported))
  ]
  where
    withWaitUntil = putWaitUntil \ party action _ ->
      if isOpen party && isOpen action then Nothing else Just (PatVar emptyAnno underscoreRef)

-- | The branches of a CONSIDER that match a WAITUNTIL no branch above them
-- matches, so that they are of use whatever else is above them: after a branch
-- for every party, @WHEN EVENT party action 5@ is what @WAITUNTIL 5@ gets.
takingWaitUntil :: [Branch Resolved] -> [Branch Resolved]
takingWaitUntil rbranches =
  [ b
  | (b, above) <- zip rbranches (List.inits [ branchRow lhs | MkBranch _ lhs _ <- rbranches ])
  , let MkBranch _ lhs _ = b
  , candidate <- taken (branchRow lhs)
  , not (any (and . zipWith canMatch candidate) above)
  ]
  where
    taken = putWaitUntil \ party action at ->
      if isOpen party && isOpen action then Just at else Nothing

-- | Every way to put a WAITUNTIL in the place of one EVENT of these patterns,
-- with every name in them open. The function has the EVENT's party, action and
-- time, and gives the time of the WAITUNTIL, or 'Nothing' to leave it alone.
putWaitUntil :: (Pattern Resolved -> Pattern Resolved -> Pattern Resolved -> Maybe (Pattern Resolved)) -> [Pattern Resolved] -> [[Pattern Resolved]]
putWaitUntil timeFor = inRow
  where
    inRow ps =
      [ map open before <> [p'] <> map open after
      | (before, p : after) <- zip (List.inits ps) (List.tails ps)
      , p' <- inPlace p
      ]

    inPlace = \ case
      PatApp _ c [party, action, at]
        | c `sameResolved` eventCRef
        , Just at' <- timeFor party action at -> [PatApp emptyAnno waitUntilRef [open at']]
      PatApp _ c ps  -> PatApp emptyAnno c <$> inRow ps
      PatCons _ p ps -> [ PatCons emptyAnno p' ps' | [p', ps'] <- inRow [p, ps] ]
      _              -> []

    open = \ case
      PatVar {}      -> wildcard
      PatApp _ c ps  -> PatApp emptyAnno c (map open ps)
      PatCons _ p ps -> PatCons emptyAnno (open p) (open ps)
      p              -> p

    wildcard = PatVar emptyAnno underscoreRef

-- | Whether a pattern may match a candidate of 'putWaitUntil', which comes
-- first. A name in the candidate stands for one value that no row spells out,
-- so a number or a piece of text does not match it. Where the pattern names a
-- constructor or has an EXACTLY and the candidate a name, it may: a WAITUNTIL
-- that is missing only for some values of another input is not reported, since
-- no warning is better than a wrong one.
canMatch :: Pattern Resolved -> Pattern Resolved -> Bool
canMatch candidate pat = case (candidate, pat) of
  (_, PatVar {}) -> True
  (PatApp _ w [at], PatApp _ c [party, action, at'])
    | w `sameResolved` waitUntilRef, c `sameResolved` eventCRef
    -> isOpen party && isOpen action && canMatch at at'
  (PatApp _ c ps, PatApp _ c' ps')
    -> c `sameResolved` c' && length ps == length ps' && and (zipWith canMatch ps ps')
  (PatCons _ p ps, PatCons _ p' ps') -> canMatch p p' && canMatch ps ps'
  (PatCons {}, PatApp a c [p', ps']) | getUnique c == consUnique -> canMatch candidate (PatCons a p' ps')
  (PatLit _ l, PatLit _ l') -> litKey l == litKey l'
  (PatVar {}, PatLit {}) -> False
  (PatVar {}, _) -> True
  (PatExpr {}, _) -> True
  (_, PatExpr {}) -> True
  _ -> False

-- | Whether a pattern is a name, which matches anything.
isOpen :: Pattern Resolved -> Bool
isOpen = \ case
  PatVar {} -> True
  _ -> False

-- | The branches of a CONSIDER as rows of 'missingWaitUntils'.
branchRow :: BranchLhs Resolved -> [Pattern Resolved]
branchRow = \ case
  When _ p     -> [p]
  Otherwise {} -> [PatVar emptyAnno underscoreRef]

-- | Missing branches of a CONSIDER, with one for a WAITUNTIL that neither the
-- branches nor these match ('missingWaitUntils').
andWaitUntil :: [Branch Resolved] -> [BranchLhs Resolved] -> [BranchLhs Resolved]
andWaitUntil rbranches missing =
  missing <> [ When emptyAnno p | [p] <- missingWaitUntils [ branchRow lhs | MkBranch _ lhs _ <- rbranches ] (map branchRow missing) ]

-- | Warns about a CONSIDER of an event's party, or of its action, that is the
-- whole body of the branch that names them, @WHEN EVENT party action time THEN
-- CONSIDER party …@, and has no branch that matches anything. That branch
-- matches a WAITUNTIL, whose party and action no other pattern matches
-- ('missingWaitUntils'). Anywhere else in the body a test may have ruled a
-- WAITUNTIL out first, so nothing is said there. A number or a piece of text
-- among the branches already asks for an OTHERWISE.
warnWaitUntilPart :: Branch Name -> Branch Resolved -> Check ()
warnWaitUntilPart (MkBranch _ _ written) = \ case
  MkBranch _ (When _ (PatApp _ c [PatVar _ party, PatVar _ action, _])) (Consider _ (Var _ r) inner)
    | c `sameResolved` eventCRef
    , Just part <- List.lookup (getUnique r) [(getUnique party, neverMatchesPartyRef), (getUnique action, neverMatchesActRef)]
    , not (any (any matchesPart . branchRow) [ lhs | MkBranch _ lhs _ <- inner ])
    -> errorContext (WhileCheckingExpression written) do
         addWarning (PatternMatchesMissing [When emptyAnno (PatApp emptyAnno part [])])
  _ -> pure ()
  where
    matchesPart = \ case
      PatVar {} -> True
      PatLit {} -> True
      _ -> False

-- | For each constructor, every constructor of its type with its arity, in
-- declaration order. Built from the same declarations as
-- 'buildConstructorLookup' (the DECLAREs in 'declareDeclarations') plus
-- BOOLEAN, as in 'builtinConstructorLookup', so a clause group is checked
-- over exactly the types a CONSIDER is. A constructor whose type is not
-- covered (LIST, or a type declared in another module) has no entry, and
-- 'uncoveredRows' bails on it.
constructorFamilies :: [DeclChecked (Declare Resolved)] -> Map Unique [(Resolved, Int)]
constructorFamilies decls =
  Map.fromList
    [ (getUnique c, family)
    | family <- booleanFamily : concatMap declFamilies decls
    , (c, _) <- family
    ]
  where
    booleanFamily = [(Def trueUnique trueName, 0), (Def falseUnique falseName, 0)]
    declFamilies decl =
      let MkDeclare _ _ (MkAppForm _ tr _ _) td = decl.payload
      in case td of
        -- if the constructor name is 'Nothing', it is the type name
        RecordDecl _ mc fields -> [[(fromMaybe tr mc, length fields)]]
        EnumDecl _ cds -> [[ (n, length fields) | MkConDecl _ n fields <- cds ]]
        SynonymDecl _ _ -> []

-- | The values that no row of a clause matrix matches, as rows of patterns
-- with wildcards, computed by specialisation and the default matrix
-- (L. Maranget, "Warnings for pattern matching", JFP 17(3), 2007, §3.1 and
-- §5). A row of wildcards matches everything, so nothing is missing below
-- it. If no row names a constructor, a number or a piece of text in the
-- first column, that column is a wildcard over the rows' remaining columns.
-- Otherwise every constructor of the column's type is tried in turn: one
-- that some row names recurses into the rows that can match it (those
-- naming it, with its argument patterns spliced in, and the wildcard rows,
-- with wildcards for its arguments); one that no row names is missing for
-- every value the wildcard rows leave uncovered. A column of numbers or
-- text has no end of values, so it is complete only through a wildcard row:
-- each number or text the rows name recurses the same way, in the order the
-- rows first name them, and then the rest of the column is missing for
-- every value the wildcard rows leave uncovered, as a wildcard, which
-- renders as the input's name ('renderRow'). The result is exact: every row
-- it returns covers only unmatched values, and every unmatched value is an
-- instance of exactly one returned row, the wildcard in a column of numbers
-- or text standing for the values the rows do not name.
--
-- Two tiers. The first analyses every row and lists every gap exactly. When
-- that list would be longer than 'maxMissingClauses' at any level, or take
-- more than 'clauseMatrixFuel' steps, or meet a constructor it cannot
-- enumerate below a number or a piece of text, the second tier re-analyses
-- the rows WITHOUT a number or a piece of text (Maranget's own witness for
-- a column whose values cannot all be named, applied at every such column
-- at once), with fresh fuel: its rows are not an exact partition, but each
-- is needed and pasting them completes the group. No rows at all leave
-- everything uncovered: one row, every column a wildcard. So a column of
-- numbers or text with no catch-all always warns. A group with no number
-- or text in it has only the first tier: the second would re-run the same
-- rows.
--
-- When a clause was left out ('coveragePattern', @Just Nothing@), only the
-- second tier is tried. The first could list a keyed gap that the clause
-- left out covers: with @f 2 "b"@, @f (EXACTLY two) s@ and @f 1 s@ it would
-- list @2 s@, and every @(2, s)@ meets the second clause. The second tier
-- leaves every number and text position open, and each of its rows holds a
-- value no clause matches: a left-out clause matches one value of its
-- position for each value of the others, so putting there a value that no
-- clause names and no left-out clause matches gives one.
--
-- 'Nothing' bails to no warning, in both tiers: a constructor whose type's
-- constructors are unknown, an arity that disagrees with the declaration,
-- more than 'maxMissingClauses' rows at any level (each intermediate row
-- yields at least one final row, so the final list would be longer still),
-- or more than 'clauseMatrixFuel' steps.
uncoveredRows :: Map Unique [(Resolved, Int)] -> Int -> Bool -> [[CoveragePattern]] -> Maybe [[CoveragePattern]]
uncoveredRows families n leftOut rows0 =
      (guard (not leftOut) *> run rows0)
  <|> (guard (leftOut || any (any hasLit) rows0) *> run (filter (not . any hasLit) rows0))
  where
    run rows = evalStateT (go n rows) clauseMatrixFuel

    hasLit = \ case
      CovLit {}   -> True
      CovCon _ ps -> any hasLit ps
      CovWild     -> False

    isWild = \ case
      CovWild -> True
      _       -> False

    go :: Int -> [[CoveragePattern]] -> StateT Int Maybe [[CoveragePattern]]
    go m rows = do
      fuel <- get
      lift (guard (fuel > 0))
      put (fuel - 1)
      result <- uncoveredStep m rows
      lift (guard (length result <= maxMissingClauses))
      pure result

    uncoveredStep :: Int -> [[CoveragePattern]] -> StateT Int Maybe [[CoveragePattern]]
    uncoveredStep 0 rows = pure [ [] | null rows ]
    uncoveredStep m rows
      -- a row that matches everything: nothing is missing, and no key
      -- below needs trying
      | any (all isWild) rows = pure []
      | otherwise =
          case (conHeads, litHeads) of
            ([], []) -> map (CovWild :) <$> go (m - 1) (mapMaybe dropWildcard rows)
            -- type checking forbids a column of both; defensive
            (_ : _, _ : _) -> lift Nothing
            (heads@((c0, _) : _), []) -> do
              family <- lift (Map.lookup (getUnique c0) families)
              lift (guard (all (\ (c, a) -> any (\ (c', a') -> c `sameResolved` c' && a == a') family) heads))
              let named c = any ((c `sameResolved`) . fst) heads
              missingBelow <-
                if all (named . fst) family
                  then pure []
                  else go (m - 1) (mapMaybe dropWildcard rows)
              concat <$> forM family \ (c, a) ->
                if named c
                  then map (\ w -> CovCon c (take a w) : drop a w) <$> go (a + m - 1) (mapMaybe (specialise c a) rows)
                  else pure [ CovCon c (replicate a CovWild) : w | w <- missingBelow ]
            ([], lits) -> do
              -- the keyed gaps first, in the order the rows first name the
              -- keys, then the rest of the column
              others <- go (m - 1) (mapMaybe dropWildcard rows)
              perKey <- forM (nubOrdOn fst lits) \ (k, lit) ->
                map (CovLit k lit :) <$> go (m - 1) (mapMaybe (specialiseLit k) rows)
              pure (concat perKey <> map (CovWild :) others)
      where
        conHeads = [ (c, length ps) | (CovCon c ps : _) <- rows ]
        litHeads = [ (k, lit) | (CovLit k lit : _) <- rows ]

    dropWildcard = \ case
      CovWild : rest -> Just rest
      _ -> Nothing

    specialise c a = \ case
      CovCon c' ps : rest | c `sameResolved` c' -> Just (ps <> rest)
      CovWild : rest -> Just (replicate a CovWild <> rest)
      _ -> Nothing

    specialiseLit k = \ case
      CovLit k' _ : rest | k' == k -> Just rest
      CovWild : rest -> Just rest
      _ -> Nothing

-- | More missing clauses than this and the warning is suppressed rather
-- than printing pages of clauses (the same limit, 64, as unstable's
-- @maxMissingSuggestions@).
maxMissingClauses :: Int
maxMissingClauses = 64

-- | Whether every value a row matches is matched by one of the rows above
-- it ('specialiseTo': the rows above, specialised to the row, leave nothing
-- uncovered). 'Nothing' when 'uncoveredRows' gives up. When it answers only
-- through its coarse tier, an empty answer still means covered, since the
-- rows that tier keeps are a subset of the rows above.
coveredBy :: Map Unique [(Resolved, Int)] -> [[CoveragePattern]] -> [CoveragePattern] -> Maybe Bool
coveredBy families above row =
  let (n, rows) = specialiseTo row above
  in null <$> uncoveredRows families n False rows

-- | The rows that can match some value a given row matches, restricted to
-- the positions that row leaves open (Maranget's specialisation, one
-- position at a time): where the row names a constructor, rows naming the
-- same one or open there are kept, with its arguments as positions; where it
-- names a number or a piece of text, rows naming the same key or open there
-- are kept; where it is open, the position is kept, moved to the end. Also
-- returns how many positions are kept.
specialiseTo :: [CoveragePattern] -> [[CoveragePattern]] -> (Int, [[CoveragePattern]])
specialiseTo = go 0
  where
    go n [] rows = (n, rows)
    go n (q : qs) rows = case q of
      CovWild       -> go (n + 1) qs [ rest <> [p] | p : rest <- rows ]
      CovCon c ps   -> go n (ps <> qs) (mapMaybe (byCon c (length ps)) rows)
      CovLit k _    -> go n qs (mapMaybe (byLit k) rows)
    byCon c a = \ case
      CovCon c' ps : rest | c `sameResolved` c' -> Just (ps <> rest)
      CovWild : rest -> Just (replicate a CovWild <> rest)
      _ -> Nothing
    byLit k = \ case
      CovLit k' _ : rest | k == k' -> Just rest
      CovWild : rest -> Just rest
      _ -> Nothing

-- | Recursion steps 'uncoveredRows' may take before it gives up, per tier.
clauseMatrixFuel :: Int
clauseMatrixFuel = 10000

-- | We allow the following cases:
--
-- 1. Arguments specified in the appform, but not in GIVEN. This is the same as providing
--    a compatible GIVEN without types for the arguments.
--
-- 2. Arguments specified in the GIVEN, but not in the appform. This is the same as
--    providing compatible arguments in the appform.
--
-- 3. Arguments specified both in the GIVEN and the appform. In this case, the names
--    and order of the arguments must be consistent.
--
-- We do so by reducing the first two cases to the third case and then proceeding.
--
-- TODO: There's something potentially strange here for now.
-- We have a "double binding" occurrence of the argument names. We currently treat
-- the occurrence in the appform as the true binding occurrence, and the other one
-- as a reference to that binding occurrence. But in the second case above, the
-- appform occurrences aren't truly there. This means we'll have the binding occurrence
-- not truly existing in the source program.
--
checkTermAppFormTypeSigConsistency :: AppForm Name -> TypeSig Name -> Check (AppForm Resolved, TypeSig Resolved, [CheckInfo])
checkTermAppFormTypeSigConsistency appForm@(MkAppForm _ _ ns _) (MkTypeSig tann (MkGivenSig gann []) mgiveth) =
  checkTermAppFormTypeSigConsistency'
    appForm
    (MkTypeSig tann (MkGivenSig gann ((\ n -> MkOptionallyTypedName emptyAnno n Nothing) <$> ns)) mgiveth)
checkTermAppFormTypeSigConsistency (MkAppForm aann n [] maka) tysig@(MkTypeSig _ (MkGivenSig _ otns) _) =
  checkTermAppFormTypeSigConsistency'
    (MkAppForm aann n (clearSourceAnno . getName <$> filter isTerm otns) maka)
    tysig
-- NEW: Handle mixfix patterns where the AppForm contains GIVEN parameters
-- mixed with keywords.
--
-- Case 1: Head is a GIVEN parameter
--   Example: GIVEN a, b; a `plus` b MEANS ...
--   AppForm is [a, plus, b] - restructure to function name: `plus`, args: [a, b]
--
-- Case 2: Head is a keyword, but args contain GIVEN params mixed with keywords
--   Example: GIVEN cond, thenVal, elseVal; `myif` cond `mythen` thenVal `myelse` elseVal MEANS ...
--   AppForm is [myif, cond, mythen, thenVal, myelse, elseVal]
--   Keep head as function name, filter args to only GIVEN params: [cond, thenVal, elseVal]
--
checkTermAppFormTypeSigConsistency appForm@(MkAppForm _ headName args maka) tysig@(MkTypeSig _ (MkGivenSig _ otns) _)
  | isMixfixPatternHeadIsParam appForm tysig =
      -- Case 1: Head is a GIVEN parameter - need to find the real function name
      let
        givenNames = Set.fromList $ map (rawName . getName) (filter isTerm otns)
        allTokens = headName : args

        -- Find the first keyword (non-GIVEN name) to be the function name
        keywords = filter (\n -> not (rawName n `Set.member` givenNames)) allTokens
        params = filter (\n -> rawName n `Set.member` givenNames) allTokens

        -- The function name is the first keyword, with all of them on it
        funcName = case keywords of
          []    -> headName -- fallback, shouldn't happen for valid mixfix
          (k:ks) -> namedByKeywordNames k ks

        -- Restructure: function name as head, params as args
        restructuredAppForm = MkAppForm (getAnno appForm) funcName params maka
      in
        checkTermAppFormTypeSigConsistency' restructuredAppForm tysig
  | isMixfixPatternHeadIsKeyword appForm tysig =
      -- Case 2: Head is a keyword - keep head, but filter args to only GIVEN params
      let
        givenNames = Set.fromList $ map (rawName . getName) (filter isTerm otns)
        params = filter (\n -> rawName n `Set.member` givenNames) args

        keywords = filter (\n -> not (rawName n `Set.member` givenNames)) args

        -- Keep head as function name, with all keywords on it; filter args
        -- to only params
        restructuredAppForm = MkAppForm (getAnno appForm) (namedByKeywordNames headName keywords) params maka
      in
        checkTermAppFormTypeSigConsistency' restructuredAppForm tysig
checkTermAppFormTypeSigConsistency appForm tysig =
  checkTermAppFormTypeSigConsistency' appForm tysig

-- | A mixfix rule's name in its definition, at its first keyword, with its
-- other keywords on it too, hidden: they are its name as much as the first,
-- as on a call of it ('phraseOutcome').
namedByKeywordNames :: Name -> [Name] -> Name
namedByKeywordNames headKeyword others = name
  where
    MkNamedByKeywords name _ =
      namedByKeywords headKeyword keep (written headKeyword <> concatMap written others)
    keep = filter (not . isVisibleElem) (getAnno headKeyword).payload
    written n = filter (\ el -> isVisibleElem el && isJust (preview #_AnnoCsn el)) (getAnno n).payload

-- | Check if an AppForm represents a mixfix pattern where the head is a GIVEN parameter.
isMixfixPatternHeadIsParam :: AppForm Name -> TypeSig Name -> Bool
isMixfixPatternHeadIsParam (MkAppForm _ headName _ _) (MkTypeSig _ (MkGivenSig _ otns) _) =
  let givenNames = Set.fromList $ map (rawName . getName) (filter isTerm otns)
  in rawName headName `Set.member` givenNames

-- | Check if an AppForm represents a mixfix pattern where the head is a keyword
-- but args contain a mix of GIVEN params and keywords.
isMixfixPatternHeadIsKeyword :: AppForm Name -> TypeSig Name -> Bool
isMixfixPatternHeadIsKeyword (MkAppForm _ headName args _) (MkTypeSig _ (MkGivenSig _ otns) _) =
  let
    givenNames = Set.fromList $ map (rawName . getName) (filter isTerm otns)
    headIsKeyword = not (rawName headName `Set.member` givenNames)
    -- Check if args contain both GIVEN params and non-GIVEN keywords
    hasParams = any (\n -> rawName n `Set.member` givenNames) args
    hasKeywords = any (\n -> not (rawName n `Set.member` givenNames)) args
  in
    headIsKeyword && hasParams && hasKeywords

isTerm :: OptionallyTypedName Name -> Bool
isTerm (MkOptionallyTypedName _ _ (Just (Type _))) = False
isTerm _                                           = True

-- | Handles the third case described in 'checkTermAppFormTypeSigConsistency'.
checkTermAppFormTypeSigConsistency' :: AppForm Name -> TypeSig Name -> Check (AppForm Resolved, TypeSig Resolved, [CheckInfo])
checkTermAppFormTypeSigConsistency' (MkAppForm aann n ns maka) (MkTypeSig tann (MkGivenSig gann otns) mgiveth) = do
  rn <- def n
  (rns, rotns, extends) <- ensureNameConsistency ns otns
  extendKnownMany extends $ do
    rmgiveth <- traverse inferGiveth mgiveth
    rmaka <- traverse (inferAka rn) maka
    pure (MkAppForm aann rn rns rmaka, MkTypeSig tann (MkGivenSig gann rotns) rmgiveth, extends)

-- | This is like 'checkTermAppFormTypeSigConsistency', but for definitions that are a part of types.
--
-- For types, we generally allow only type arguments to appear in a type signature.
--
-- We still allow the following cases:
--
-- 1. Arguments specified in the appform, but not in GIVEN.
--
-- 2. Arguments specified in the GIVEN, but not in the appform.
--
-- 3. Arguments specified both in the GIVEN and the appform. In this case, the names
--    and order of the arguments must be consistent.
--
-- We do so by reducing the first two cases to the third case and then proceeding.
--
checkTypeAppFormTypeSigConsistency :: AppForm Name -> TypeSig Name -> Check (AppForm Resolved, TypeSig Resolved)
checkTypeAppFormTypeSigConsistency appForm@(MkAppForm _ _ ns _) (MkTypeSig tann (MkGivenSig gann []) mgiveth) =
  checkTypeAppFormTypeSigConsistency'
    appForm
    (MkTypeSig tann (MkGivenSig gann ((\ n -> MkOptionallyTypedName emptyAnno n (Just (Type emptyAnno))) <$> ns)) mgiveth)
checkTypeAppFormTypeSigConsistency (MkAppForm aann n [] maka) tysig@(MkTypeSig _ (MkGivenSig _ otns) _) =
  checkTypeAppFormTypeSigConsistency'
    (MkAppForm aann n (clearSourceAnno . getName <$> otns) maka)
    tysig
checkTypeAppFormTypeSigConsistency appForm tysig =
  checkTypeAppFormTypeSigConsistency' appForm tysig

-- | Handles the third case described in 'checkTypeAppFormTypeSigConsistency'.
checkTypeAppFormTypeSigConsistency' :: AppForm Name -> TypeSig Name -> Check (AppForm Resolved, TypeSig Resolved)
checkTypeAppFormTypeSigConsistency' (MkAppForm aann n ns maka) (MkTypeSig tann (MkGivenSig gann otns) mgiveth) = do
  rn <- def n
  (rns, rotns, extends) <- ensureTypeNameConsistency ns otns
  extendKnownMany extends do
    rmgiveth <- traverse inferTypeGiveth mgiveth
    rmaka <- traverse (inferAka rn) maka
    pure (MkAppForm aann rn rns rmaka, MkTypeSig tann (MkGivenSig gann rotns) rmgiveth)

inferGiveth :: GivethSig Name -> Check (GivethSig Resolved)
inferGiveth (MkGivethSig ann t) = do
  rt <- inferType t
  pure (MkGivethSig ann rt)

inferTypeGiveth :: GivethSig Name -> Check (GivethSig Resolved)
inferTypeGiveth (MkGivethSig ann (Type tann)) = do
  pure (MkGivethSig ann (Type tann))
inferTypeGiveth (MkGivethSig ann t) =
  errorContext (WhileCheckingType t) $ do
    rt <- inferType t
    addError (IllegalTypeInKindSignature rt)
    pure (MkGivethSig ann rt)

-- | Checks that the names are consistent, and resolve the 'OptionallyTypedName's.
--
-- Note that the list of 'OptionallyTypedName's can contain both type variables and
-- term variables. The consistency here is only with respect to term variables.
-- The type variables are considered defining occurrences that can be used in the
-- types of subsequent names.
--
ensureNameConsistency :: [Name] -> [OptionallyTypedName Name] -> Check ([Resolved], [OptionallyTypedName Resolved], [CheckInfo])
ensureNameConsistency [] [] = pure ([], [], [])
ensureNameConsistency ns (MkOptionallyTypedName ann n (Just (Type tann)) : otns) = do
  rn <- def n
  extendKnown (makeKnown rn KnownTypeVariable) do
    (rns, rotns, extends) <- ensureNameConsistency ns otns
    pure (rns, MkOptionallyTypedName ann rn (Just (Type tann)) : rotns, makeKnown rn KnownTypeVariable : extends)
ensureNameConsistency (n : ns) (otn : otns)
  | rawName n == rawName (getName otn) = do
      rn <- def n
      rotn <- mkref rn otn
      (rns, rotns, extends) <- ensureNameConsistency ns otns
      pure (rn : rns, rotn : rotns, extends)
  | otherwise = do
      addError (InconsistentNameInAppForm n (Just (getName otn)))
      addError (InconsistentNameInSignature (getName otn) (Just n))
      rn <- def n
      rotn <- mkref rn otn -- questionable, will point to wrong name!
      (rns, rotns, extends) <- ensureNameConsistency ns otns
      pure (rn : rns, rotn : rotns, extends)
ensureNameConsistency (n : ns) [] = do
  addError (InconsistentNameInAppForm n Nothing)
  rn <- def n
  (rns, _, extends) <- ensureNameConsistency ns []
  pure (rn : rns, [], extends)
ensureNameConsistency [] (MkOptionallyTypedName ann n mt : otns) = do
  addError (InconsistentNameInSignature n Nothing)
  rn <- def n
  rmt <- traverse inferType mt
  (_, rotns, extends) <- ensureNameConsistency [] otns
  pure ([], MkOptionallyTypedName ann rn rmt : rotns, extends)

-- | Checks that the names are consistent, and resolve the 'OptionallyTypedName's.
--
-- Note that the list of 'OptionallyTypedName's can in principle contain both
-- type variables and term variables, but term variables are not permitted here.
--
ensureTypeNameConsistency :: [Name] -> [OptionallyTypedName Name] -> Check ([Resolved], [OptionallyTypedName Resolved], [CheckInfo])
ensureTypeNameConsistency [] [] = pure ([], [], [])
ensureTypeNameConsistency (n : ns) (MkOptionallyTypedName ann n' (Just (Type tann)) : otns)
  | rawName n == rawName n' = do
  rn <- def n
  rn' <- ref n' rn
  (rns, rotns, extends) <- ensureTypeNameConsistency ns otns
  pure (rn : rns, MkOptionallyTypedName ann rn' (Just (Type tann)) : rotns, extends)
ensureTypeNameConsistency (n : ns) (MkOptionallyTypedName ann n' Nothing : otns)
  | rawName n == rawName n' = do
  rn <- def n
  rn' <- ref n' rn
  (rns, rotns, extends) <- ensureTypeNameConsistency ns otns
  pure (rn : rns, MkOptionallyTypedName ann rn' Nothing : rotns, extends)
ensureTypeNameConsistency (n : ns) (otn : otns) = do
  addError (InconsistentNameInAppForm n (Just (getName otn)))
  addError (InconsistentNameInSignature (getName otn) (Just n))
  rn <- def n
  rotn <- mkref rn otn -- questionable, will point to wrong name!
  (rns, rotns, extends) <- ensureTypeNameConsistency ns otns
  pure (rn : rns, rotn : rotns, extends)
ensureTypeNameConsistency (n : ns) [] = do
  addError (InconsistentNameInAppForm n Nothing)
  rn <- def n
  (rns, _, extends) <- ensureNameConsistency ns []
  pure (rn : rns, [], extends)
ensureTypeNameConsistency [] (MkOptionallyTypedName ann n mt : otns) = do
  addError (InconsistentNameInSignature n Nothing)
  rn <- def n
  rmt <- traverse inferType mt
  (_, rotns, extends) <- ensureNameConsistency [] otns
  pure ([], MkOptionallyTypedName ann rn rmt : rotns, extends)

mkref :: Resolved -> OptionallyTypedName Name -> Check (OptionallyTypedName Resolved)
mkref r (MkOptionallyTypedName ann n mt) = do
  rn <- ref n r
  rmt <- traverse inferType mt
  pure (MkOptionallyTypedName ann rn rmt)

appFormType :: AppForm Resolved -> Type' Resolved
appFormType (MkAppForm _ann n args _maka) = app n (tyvar <$> args)

-- | We do not make the names known, even though they are defining occurrences,
-- because we do not have any information about what the names are supposed to be.
--
inferAka :: Resolved -> Aka Name -> Check (Aka Resolved)
inferAka r (MkAka ann ns) = do
  rns <- traverse (defAka r) ns
  pure (MkAka ann rns)

inferTypeDecl :: AppForm Resolved -> TypeDecl Name -> Check (TypeDecl Resolved, [CheckInfo])
inferTypeDecl rappForm (EnumDecl ann conDecls) = do
  let
    td rcs = EnumDecl ann rcs
  ensureDistinct NonDistinctConstructors (getName <$> conDecls)
  (rconDecls, extends) <- unzip <$> traverse (inferConDecl rappForm) conDecls
  pure (td rconDecls, concat extends)
inferTypeDecl rappForm (RecordDecl ann _mcon tns) = do
  -- we currently do not allow the user to specify their own constructor name
  -- a record declaration is just a special case of an enum declaration.
  --
  -- We KEEP the source anno on the synthesized constructor Name so the
  -- constructor's defining occurrence shares a 'SrcRange' with the type's.
  -- Without this, 'buildReferenceMapping' would drop the constructor Def
  -- (rangeOf returns Nothing for a cleared anno) and a cursor on
  -- @DECLARE Foo HAS …@ would only find the *type*-position uses
  -- (@IS A Foo@, @GIVETH A Foo@) — never the constructor-position uses
  -- (@Foo WITH …@). Sharing the range lets both uniques surface at the
  -- same interval and a rename can reach every site at once.
  (MkConDecl _ mrcon rtns, extend) <- inferConDecl rappForm (MkConDecl ann (getOriginal (view appFormHead rappForm)) tns)
  let
    td = RecordDecl ann (Just mrcon) rtns
  pure (td, extend)
inferTypeDecl _rappForm (SynonymDecl ann t) = do
  rt <- inferType t
  let
    td = SynonymDecl ann rt
  pure (td, [])

inferTypeName :: AppForm Resolved -> TypeDecl Name -> Check CheckInfo
inferTypeName rappForm (EnumDecl _ann _conDecls) = do
  let
    rs = appFormHeads rappForm
    kt = KnownType (kindOfAppForm rappForm) (view appFormArgs rappForm) Nothing
  pure $ makeKnownMany rs kt
inferTypeName rappForm (RecordDecl _ann _mcon _tns) = do
  let
    rs = appFormHeads rappForm
    kt = KnownType (kindOfAppForm rappForm) (view appFormArgs rappForm) Nothing
  pure $ makeKnownMany rs kt
inferTypeName rappForm (SynonymDecl _ann _t) = do
  let
    rs = appFormHeads rappForm
    -- The 'Nothing' is wrong here, however, we can only insert it, once
    -- we are fully typechecking the 'SynonymDecl'.
    kt = KnownType (kindOfAppForm rappForm) (view appFormArgs rappForm) Nothing
  pure $ makeKnownMany rs kt

inferTypeNameAndSynonym :: AppForm Resolved -> Maybe (Type' Name) -> Check CheckInfo
inferTypeNameAndSynonym rappForm Nothing = do
  let
    rs = appFormHeads rappForm
    kt = KnownType (kindOfAppForm rappForm) (view appFormArgs rappForm) Nothing
  pure $ makeKnownMany rs kt
inferTypeNameAndSynonym rappForm (Just t) = do
  let
    rs = appFormHeads rappForm
  rt <- inferType t
  -- A synonym in a cycle is stripped of this body afterwards, once every
  -- body is resolved: 'quarantineResolvedSynonymCycles'.
  pure $ makeKnownMany rs (KnownType (kindOfAppForm rappForm) (view appFormArgs rappForm) (Just rt))

inferConDecl :: AppForm Resolved -> ConDecl Name -> Check (ConDecl Resolved, [CheckInfo])
inferConDecl rappForm (MkConDecl ann n tns) = do
  ensureDistinct NonDistinctSelectors (getName <$> tns)
  dn <- def n
  (rtns, extends) <- unzip <$> traverse (inferSelector rappForm) tns
  let
    conType = forall' (view appFormArgs rappForm) (fun (typedNameOptionallyNamedType <$> rtns) (appFormType rappForm))
    conInfo = KnownTerm conType Constructor


  condecl <- extendKnownMany (makeKnown dn conInfo : concat extends) do
    -- See Note [Adding type information to all binders]
    MkConDecl ann
      <$> resolvedType dn
      <*> traverse (traverse resolvedType) rtns
  pure (condecl, makeKnown dn conInfo : concat extends)

typedNameOptionallyNamedType :: TypedName n -> OptionallyNamedType n
typedNameOptionallyNamedType (MkTypedName _ n t _) = MkOptionallyNamedType emptyAnno (Just n) t

inferSelector :: AppForm Resolved -> TypedName Name -> Check (TypedName Resolved, [CheckInfo])
inferSelector rappForm (MkTypedName ann n t _mExpr) = do
  rt <- inferType t
  dn <- def n
  let selectorInfo = KnownTerm (forall' (view appFormArgs rappForm) (fun_ [appFormType rappForm] rt)) Selector
  -- Record @desc annotation for LSP hover
  case ann ^. annDesc of
    Just desc -> for_ (rangeOf dn) $ \srcRange ->
      addDescForSrcRange srcRange (getDesc desc)
    Nothing -> pure ()
  -- Note: computed fields (MEANS clause) are desugared before type checking,
  -- so _mExpr is always Nothing here. We pass Nothing in the output.
  pure (MkTypedName ann dn rt Nothing, [makeKnown dn selectorInfo])

-- | Infers / checks a type to be of kind TYPE.
inferType :: Type' Name -> Check (Type' Resolved)
inferType g = softprune $ do
  errorContext (WhileCheckingType g) $ case g of
    Type ann -> pure (Type ann)
    TyApp ann n ts -> do
      (rn, kind) <- resolveType n
      -- A name that failed to resolve has no kind to count the arguments
      -- against: 'resolveType' hands back kind 0 for it so that checking can
      -- go on, and comparing the arguments with that would report "expected 0
      -- arguments" for a type that takes two. The failure has been reported.
      unless (isOutOfScope rn) $ checkKind kind ts
      rts <- traverse inferType ts
      pure (TyApp ann rn rts)
    Fun ann onts t -> do
      ronts <- traverse inferFunArg onts
      rt <- inferType t
      pure (Fun ann ronts rt)
    Forall ann ns t -> do
      ensureDistinct NonDistinctQuantifiers ns
      dns <- traverse def ns
      (rdns, rt) <- extendKnownMany (fmap (flip makeKnown KnownTypeVariable) dns) do
        rt <- inferType t
        -- See Note [Adding type information to all binders]
        rdns <- traverse resolvedType dns
        pure (rdns, rt)
      pure (Forall ann rdns rt)
    InfVar ann prefix i -> pure (InfVar ann prefix i)
--    ParenType ann t -> do
--      rt <- inferType t
--      pure (ParenType ann rt)

inferFunArg :: OptionallyNamedType Name -> Check (OptionallyNamedType Resolved)
inferFunArg (MkOptionallyNamedType ann mn t) = do
  rmn <- traverse def mn
  rt <- inferType t
  pure (MkOptionallyNamedType ann rmn rt)

checkKind :: Kind -> [Type' Name] -> Check ()
checkKind kind xs
  | length xs == kind = pure ()
  | otherwise         = addError (KindError kind xs)

resolveType :: Name -> Check (Resolved, Kind)
resolveType n = do
  options <- lookupRawNameInEnvironment (rawName n)
  case mapMaybe proc options of
    [] -> do
      let kind = 0
      n' <- setAnnResolvedKind kind n
      rn <- outOfScope n' (Type emptyAnno)
      pure (rn, kind)
    [x] -> x
    xs -> choose xs <|> do
      let kind = 0
      n' <- setAnnResolvedKind kind n
      xs' <- sequenceA xs
      rn <- ambiguousType n' xs'
      pure (rn, kind)
  where
    proc :: (Unique, Name, CheckEntity) -> Maybe (Check (Resolved, Kind))
    proc (u, o, KnownTypeVariable)       =
      let
        kind = 0
      in Just do
        n' <- setAnnResolvedKind kind n
        pure (Ref n' u o, kind)
    proc (u, o, KnownType kind _ _)      = Just do
      n' <- setAnnResolvedKind kind n
      pure (Ref n' u o, kind)
    proc _                               = Nothing

kindOfAppForm :: AppForm n -> Kind
kindOfAppForm (MkAppForm _ann _n args _maka) =
  length args

-- | We bring the args into scope, but not the entity itself, not even for the purpose
-- of recursive types. The reason is that e.g. type synonyms cannot be recursive, and
-- that we therefore do not have sufficient info yet.
--
inferTypeAppForm' :: AppForm Resolved -> TypeSig Resolved -> Check CheckInfo
inferTypeAppForm' rappForm _tysig = do
  let rs = appFormHeads rappForm
  let args = view appFormArgs rappForm
  ensureDistinct NonDistinctTypeAppForm (getName <$> (rs <> args)) -- should we do this earlier?
  pure $ makeKnownMany args KnownTypeVariable

-- | This happens after consistency checking which is in turn already doing part of
-- name resolution, so this takes a resolved appform. We do the environment handling
-- here.
inferTermAppForm :: AppForm Resolved -> TypeSig Resolved -> Check (CheckEntity, Type' Resolved, Type' Resolved, [CheckInfo])
inferTermAppForm rappForm tysig = do
  let rs = appFormHeads rappForm
  let args = view appFormArgs rappForm
  ensureDistinct NonDistinctTermAppForm (getName <$> (rs <> args)) -- should we do this earlier?
  (rt, result, extend) <- typeSigType tysig
  let termInfo = KnownTerm rt Computable
  pure (termInfo, rt, result, extend)

-- | Infer a GIVEN that occurs as part of a lambda expression.
inferLamGivens :: GivenSig Name -> Check (GivenSig Resolved, [Type' Resolved], [CheckInfo])
inferLamGivens (MkGivenSig ann otns) = do
  (rotns, rargts, extends) <- unzip3 <$> traverse inferOptionallyTypedName otns
  pure (MkGivenSig ann rotns, rargts, concat extends)
  where
    -- TODO: there is unfortunate overlap between this and optionallyTypedNameType,
    -- but perhaps it's ok ...
    inferOptionallyTypedName :: OptionallyTypedName Name -> Check (OptionallyTypedName Resolved, Type' Resolved, [CheckInfo])
    inferOptionallyTypedName (MkOptionallyTypedName ann' n Nothing) = do
      rn <- def n
      v <- fresh (rawName n)
      recordDescForParam ann' rn
      pure (MkOptionallyTypedName ann' rn (Just v), v, [makeKnown rn (KnownTerm v Local)])
    inferOptionallyTypedName (MkOptionallyTypedName ann' n (Just t)) = do
      rn <- def n
      rt <- inferType t
      recordDescForParam ann' rn
      pure (MkOptionallyTypedName ann' rn (Just rt), rt, [makeKnown rn (KnownTerm rt Local)])

    -- | Record @desc annotation for a parameter in the descMap for LSP hover
    recordDescForParam :: Anno -> Resolved -> Check ()
    recordDescForParam paramAnno resolved =
      case paramAnno ^. annDesc of
        Just desc -> for_ (rangeOf resolved) $ \srcRange ->
          addDescForSrcRange srcRange (getDesc desc)
        Nothing -> pure ()

-- | Turn a type signature into a type, introducing inference variables for
-- unknown types. Also returns the result type.
-- Also returns terms to be brought into scope locally for the arguments.
--
-- Returns a quantified type if type arguments are involved.
--
-- TODO: It's possibly weird that we add the names to the scope in here.
--
typeSigType :: TypeSig Resolved -> Check (Type' Resolved, Type' Resolved, [CheckInfo])
typeSigType (MkTypeSig _ (MkGivenSig _ otns) mgiveth) = do
  let (tyvars, others) = partitionEithers (isQuantifier <$> otns)
  -- Record @desc annotations for LSP hover (must iterate over original otns to get annotations)
  traverse_ recordDescForTypedName otns
  ronts <- traverse mkOptionallyNamedType others
  rt <- extendKnownMany (foldMap proc ronts) $
    maybeGivethType mgiveth
  pure (forall' tyvars (fun ronts rt), rt, foldMap proc ronts)
  where
    mkOptionallyNamedType :: (Resolved, Maybe (Type' Resolved)) -> Check (OptionallyNamedType Resolved)
    mkOptionallyNamedType (n, Nothing) = do
      v <- fresh (rawName (getName n))
      pure (MkOptionallyNamedType emptyAnno (Just n) v)
    mkOptionallyNamedType (n, Just t)  = do
      pure (MkOptionallyNamedType emptyAnno (Just n) t)

    proc :: OptionallyNamedType Resolved -> [CheckInfo]
    proc (MkOptionallyNamedType _ Nothing  _) = [] -- should not happen
    proc (MkOptionallyNamedType _ (Just n) t) =
      [makeKnown n (KnownTerm t Local)]

isQuantifier :: OptionallyTypedName Resolved -> Either Resolved (Resolved, Maybe (Type' Resolved))
isQuantifier (MkOptionallyTypedName _ n (Just (Type _))) = Left n
isQuantifier (MkOptionallyTypedName _ n mt             ) = Right (n, mt)

-- | Record @desc annotation for a parameter in the descMap for LSP hover
recordDescForTypedName :: OptionallyTypedName Resolved -> Check ()
recordDescForTypedName (MkOptionallyTypedName ann n _) =
  case ann ^. annDesc of
    Just desc -> for_ (rangeOf n) $ \srcRange ->
      addDescForSrcRange srcRange (getDesc desc)
    Nothing -> pure ()

maybeGivethType :: Maybe (GivethSig Resolved) -> Check (Type' Resolved)
maybeGivethType Nothing                  = fresh (NormalName "r") -- we have no obvious prefix?
maybeGivethType (Just (MkGivethSig _ t)) = pure t -- type is already resolved

ensureDistinct :: NonDistinctContext -> [Name] -> Check ()
ensureDistinct ndc ns = do
  let
    dups = filter ((>= 2) . length) (groupOn rawName (sortOn rawName ns))
  unless (null dups) $
    addError (NonDistinctError ndc dups)

-- | 'softprune' for the check of an expression against a type: the outcomes
-- that nothing after it can tell apart are merged ('softpruneAlike').
--
-- What the callers of 'checkExpr' do with the expression it returns is to
-- embed it in a larger one, and that is all the merge allows for: it compares
-- only what 'headKey' reads off it.
--
-- * The callers that, on unstable, read the head of it (the party of
--   'checkDeonton', 'inferEvent'; unstable also has 'checkTypically') call
--   'checkExprExact', whose outcomes are never merged. Main reads no head
--   there; they are kept exact so that the merge does what it does on
--   unstable (legalese/l4-ide#683) and no more.
softpruneExpr :: Check (Expr Resolved) -> Check (Expr Resolved)
softpruneExpr = softpruneAlike headKey

-- | How unstable's reader of the body of a nullary definition looks into an
-- expression (legalese/l4-ide#683), the one way it does: the arguments of an
-- application, whose heads it looks at, or a bare name, whose own body it then
-- reads in turn. Main has no such reader; 'headKey' is made of this so that two
-- values it would tell apart are never merged.
data BodyRead
  = ReadsArgs [Expr Resolved]
  | ReadsName Resolved
  | ReadsNothing

bodyRead :: Expr Resolved -> BodyRead
bodyRead = \ case
  App _ _ args@(_ : _) -> ReadsArgs args                           -- applied / positional record
  AppNamed _ _ nes _   -> ReadsArgs [ a | MkNamedExpr _ _ a <- nes ]
  App _ f []           -> ReadsName f                              -- a bare name
  _                    -> ReadsNothing

-- | What anything that reads the value a 'checkExpr' returns could tell it
-- apart by, other than by embedding it in a larger expression: the key of
-- 'softpruneAlike'. It is what 'bodyRead' reads, down to the 'Unique' of the
-- name, or of the head of each argument ('exprHeadConstructor'); and whether
-- the value is a literal.
headKey :: Expr Resolved -> ExprHead
headKey e = case bodyRead e of
  ReadsName f    -> HeadName (getUnique f)
  ReadsArgs args -> HeadApplied (map (fmap getUnique . exprHeadConstructor) args)
  ReadsNothing   -> case e of
    Lit {} -> HeadLiteral
    _      -> HeadOther

-- | What 'headKey' tells expressions apart by.
data ExprHead
  = HeadLiteral
  | HeadName Unique
  | HeadApplied [Maybe Unique]
  | HeadOther
  deriving stock (Eq, Ord, Show)

-- | The name an expression is, if it is a bare name.
exprHeadConstructor :: Expr Resolved -> Maybe Resolved
exprHeadConstructor (App _ n []) = Just n
exprHeadConstructor _            = Nothing

checkExpr :: ExpectationContext -> Expr Name -> Type' Resolved -> Check (Expr Resolved)
checkExpr = checkExprWith softpruneExpr

-- | 'checkExpr' for a caller that reads the expression it returns: where two
-- meanings of a name both check, both outcomes are kept, as 'softprune' keeps them.
checkExprExact :: ExpectationContext -> Expr Name -> Type' Resolved -> Check (Expr Resolved)
checkExprExact = checkExprWith softprune

checkExprWith
  :: (Check (Expr Resolved) -> Check (Expr Resolved))
  -> ExpectationContext -> Expr Name -> Type' Resolved -> Check (Expr Resolved)
checkExprWith pr ec (IfThenElse ann e1 e2 e3) t = pr $ do
  re <- checkIfThenElse ec ann e1 e2 e3 t
  setAnnResolvedType t Nothing re
checkExprWith pr ec c@(Consider ann e branches) t = pr $ errorContext (WhileCheckingExpression c) $ do
  re <- checkConsider ec ann e branches t
  setAnnResolvedType t Nothing re
-- checkExpr (ParenExpr ann e) t = do
--   re <- checkExpr e t
--   pure (ParenExpr ann re)
checkExprWith pr ec (Where ann e ds) t = pr $ do
  let
    preScanDecl = mapMaybeM scanTyDeclLocalDecl
    scanDecl = mapMaybeM inferTyDeclLocalDecl
    scanFuns = mapMaybeM scanFunSigLocalDecl

  (rds, extends, mixfixAdds) <- withScanTypeAndSigEnvironment preScanDecl scanDecl scanFuns ds \rdecides -> do
    (rds, extends) <- unzip <$> traverse (firstM nlgLocalDecl <=< inferLocalDecl) ds
    pure (rds, extends, buildMixfixRegistry rdecides)
  re <- withExtraMixfix mixfixAdds do
    let knownExtends = dedupCheckInfos (concat extends)
    re <- extendKnownMany knownExtends do
      re <- checkExpr ec e t
      -- We have to immediately resolve 'Nlg' annotations, as 'ds'
      -- brings new bindings into scope.
      nlgExpr re
    pure re
  setAnnResolvedType t Nothing (Where ann re rds)
checkExprWith pr ec (LetIn ann ds e) t
  | any isClausesBinding ds = pr $ checkClausesLet ec ann ds e t
checkExprWith pr ec (LetIn ann ds e) t = pr $ do
  let
    preScanDecl = mapMaybeM scanTyDeclLocalDecl
    scanDecl = mapMaybeM inferTyDeclLocalDecl
    scanFuns = mapMaybeM scanFunSigLocalDecl

  (rds, extends, mixfixAdds) <- withScanTypeAndSigEnvironment preScanDecl scanDecl scanFuns ds \rdecides -> do
    (rds, extends) <- unzip <$> traverse (firstM nlgLocalDecl <=< inferLocalDecl) ds
    pure (rds, extends, buildMixfixRegistry rdecides)
  re <- withExtraMixfix mixfixAdds $
    extendKnownMany (dedupCheckInfos (concat extends)) do
      re <- checkExpr ec e t
      nlgExpr re
  setAnnResolvedType t Nothing (LetIn ann rds re)
checkExprWith pr ec e t = pr $ errorContext (WhileCheckingExpression e) do
  (re, rt) <- inferExprGiven (Just t) e
  expect ec t rt
  -- Store the expected type in the annotation so it's available during evaluation
  setAnnResolvedType t Nothing re

checkIfThenElse :: ExpectationContext -> Anno -> Expr Name -> Expr Name -> Expr Name -> Type' Resolved -> Check (Expr Resolved)
checkIfThenElse ec ann e1 e2 e3 t = do
  e1' <- checkExpr ExpectIfConditionContext e1 boolean
  e2' <- checkExpr ec e2 t
  e3' <- checkExpr ec e3 t
  pure (IfThenElse ann e1' e2' e3')

checkMultiWayIf :: Anno -> [GuardedExpr Name] -> Expr Name -> Type' Resolved -> Check (Expr Resolved)
checkMultiWayIf ann es e t = do
  es' <- for es \(MkGuardedExpr ann' c f) -> do
    c' <- checkExpr ExpectIfConditionContext c boolean
    f' <- checkExpr ExpectIfBranchesContext f t
    pure $ MkGuardedExpr ann' c' f'
  e' <- checkExpr ExpectIfBranchesContext e t
  pure (MultiWayIf ann es' e')

-- | The type of a regulative rule, and the rule checked.
--
-- Where the rule is checked against a type, as the body of a function with a
-- @GIVETH@ is, the action type that the type says the rule has goes to the
-- head of the action ('givenActionType'), and not only to the check that
-- follows the rule. An action of a type with a type parameter is the case that
-- needs it: in @DEONTIC Actor (Act OF NUMBER)@ the field of an @Act OF a@ is a
-- @NUMBER@ when the arguments are read, and not an @a@ that nothing has
-- settled, so a name there that is refused as a function can be kept as the
-- name of its placeholder ('inferPatternAt').
--
-- The party and the action of the rule stay fresh variables, so that what the
-- rule's type does not fit is reported as it is where this is not done: by the
-- check that follows the rule.
inferRegulative :: Maybe (Type' Resolved) -> Anno -> Deonton Name -> Check (Expr Resolved, Type' Resolved)
inferRegulative expected ann (MkDeonton ann'' e1 e2 me3 me4 me5) = do
  party <- fresh (NormalName "party")
  action <- fresh (NormalName "action")
  given <- givenActionType expected
  ob <- checkDeonton ann'' e1 e2 me3 me4 me5 party action given
  pure (Regulative ann ob, contract party action)

-- | The party type and the action type of a contract type, as the type stands
-- now, through type synonyms; 'Nothing' for any type that is not the type of a
-- contract.
contractPartsNow :: Type' Resolved -> Check (Maybe (Type' Resolved, Type' Resolved))
contractPartsNow t = do
  t' <- expandHeadNow t
  pure case t' of
    TyApp _ c [party, action] | getUnique c == getUnique contractRef -> Just (party, action)
    _                                                                -> Nothing

-- | The party type and the action type that the type a rule is expected to
-- have gives it, if that type is the type of a contract and its action has in it
-- neither a function nor a type variable of the rule.
--
-- It is not given where the action holds a function. A pinned value is refused
-- where the place it fills holds a function, and for an action whose type has
-- a parameter that place is known only when the parameter is, so giving the
-- type would refuse rules that are not refused now: a @DEONTIC Actor (Act OF
-- (FUNCTION FROM NUMBER TO NUMBER))@ whose action pins a name defined further
-- down the file. What is refused is not changed here.
--
-- It is not given where the action holds a type variable of the rule
-- (@GIVEN a IS A TYPE@ and @Act OF a@) either. A field of that type is settled
-- by what the rule's type says, and a name refused as a function would be kept
-- as a placeholder of the type variable, which draws an error of its own where
-- the name is used again; the rule is read as it is where the type is not given.
givenContractParts :: Maybe (Type' Resolved) -> Check (Maybe (Type' Resolved, Type' Resolved))
givenContractParts Nothing = pure Nothing
givenContractParts (Just t) = do
  parts <- contractPartsNow t
  case parts of
    Nothing                -> pure Nothing
    Just (party, action) -> do
      holdsFunction <- holdsFunctionNow action
      holdsVariable <- mentionsTypeVariableNow action
      pure (if holdsFunction || holdsVariable then Nothing else Just (party, action))

-- | The action type that the type a rule is expected to have gives it, as the
-- head of its action is read against it ('checkActionPattern'): see
-- 'givenContractParts'.
givenActionType :: Maybe (Type' Resolved) -> Check (Maybe (Type' Resolved))
givenActionType expected = fmap snd <$> givenContractParts expected

-- | Unify a type that is to be the type of a contract, made of fresh
-- variables, with the type the expression is expected to have, before the
-- expression is read, for an @RAND@ or an @ROR@, whose operands are checked
-- against that type as the follow-up of a @HENCE@ is, and for a @BRANCH@, whose
-- branches are. It is done only where the expected type is the type of a contract
-- that 'givenContractParts' gives, and all or nothing ('unifyOrLeaveAlone'),
-- so that any other type is left to the check that follows the expression and
-- reports it, once, as it is where this is not done.
givenContractType :: Maybe (Type' Resolved) -> Type' Resolved -> Check ()
givenContractType expected t = do
  parts <- givenContractParts expected
  for_ parts \ (party, action) -> void (unifyOrLeaveAlone t (contract party action))

checkDeonton
  :: Anno -> Expr Name -> RAction Name
  -> Maybe (Expr Name) -> Maybe (Expr Name) -> Maybe (Expr Name)
  -> Type' Resolved -> Type' Resolved -> Maybe (Type' Resolved) -> Check (Deonton Resolved)
checkDeonton ann party action due hence lest partyT actionT given = do
  partyR <- checkExprExact ExpectRegulativePartyContext party partyT
  (actionR, boundByPattern) <- checkAction action actionT given
  let rTy = contract partyT actionT
  dueR <- traverse (\e -> checkExpr ExpectRegulativeDeadlineContext e number) due
  henceR <- traverse (\e -> extendKnownMany boundByPattern $ checkExpr ExpectRegulativeFollowupContext e rTy) hence
  lestR <- traverse (\e -> checkExpr ExpectRegulativeFollowupContext e rTy) lest
  pure (MkDeonton ann partyR actionR dueR henceR lestR)

checkAction :: RAction Name -> Type' Resolved -> Maybe (Type' Resolved) -> Check (RAction Resolved, [CheckInfo])
checkAction MkAction {anno, modal, action, provided = mprovided} actionT given = do
  (pat, bounds) <- checkActionPattern action actionT given
  -- NOTE: the provided clauses must evaluate to booleans
  provided <- forM mprovided \provided ->
    extendKnownMany bounds do
      checkExpr ExpectRegulativeProvidedContext provided boolean
  pure (MkAction {anno, modal, action = pat, provided}, bounds)

-- | R3: the deprecation warning for an @EXACTLY@ written in a regulative
-- action pattern. Fires only inside an action ('CheckEnv.actionPatternPos'),
-- because R6 was decided DEONTIC-ONLY and @EXACTLY@ is still the only way to
-- pin a value in a @CONSIDER … WHEN@.
--
-- The keyword is read back off the concrete syntax rather than off the AST:
-- R2 admits a bare parenthesised expression in pattern position, and that
-- produces the very same 'PatExpr'. 'L4.Parser.patExpr' is the only production
-- that puts a 'TKExact' into a pattern's own annotation.
--
-- The five forms that say the keyword cannot be dropped are given here, before
-- the check of what is pinned, which this takes as its last argument: they say
-- nothing about whether the file checks, and stand beside the error of an
-- operand that does not check, as the advice for it. The form that says to drop
-- the keyword is 'warnDropExactly', given after the pattern has been checked.
warnDeprecatedExactly :: Anno -> Expr Name -> Check a -> Check a
warnDeprecatedExactly ann expr pinned = do
  advice <- exactlyAdvice ann expr
  case advice of
    Just (kwRange, a@(KeepItUnresolved)) -> emitDeprecatedExactly kwRange a *> pinned
    Just (kwRange, a@(KeepItShadowedByConstructor _)) -> emitDeprecatedExactly kwRange a *> pinned
    Just (kwRange, a@(KeepItBracketReadAsPattern _)) -> emitDeprecatedExactly kwRange a *> pinned
    Just (kwRange, a@(KeepItField _)) -> emitDeprecatedExactly kwRange a *> pinned
    Just (kwRange, a@(KeepItFollowedByInCall _)) -> emitDeprecatedExactly kwRange a *> pinned
    _ -> pinned

-- | The form of the warning that says to drop the keyword, for every @EXACTLY@
-- in an action pattern, an element of a @FOLLOWED BY@ or an argument of a
-- constructor included. It also says that nothing is broken and that the rule
-- means what it meant, so it follows the check of the whole action pattern, the
-- action type it is checked against included, and is given only when that check
-- found no error: not beside an operand that is ambiguous, a function that
-- cannot be compared, or a value that does not fit its slot, wherever in the
-- pattern the error is. Each element is read where the checker read it, at an
-- argument position, which decides how a selector-spelled name reads.
warnDropExactly :: Pattern Name -> Check ()
warnDropExactly = \ case
  PatExpr ann expr -> do
    advice <- exactlyAdvice ann expr
    case advice of
      Just (kwRange, a@(DropTheKeyword _)) -> emitDeprecatedExactly kwRange a
      _                                    -> pure ()
  PatCons _ p1 p2 -> descendActionPattern (warnDropExactly p1 *> warnDropExactly p2)
  PatApp _ _ ps   -> descendActionPattern (traverse_ warnDropExactly ps)
  _               -> pure ()

-- | The range of an @EXACTLY@ written in an action, and what to write instead.
exactlyAdvice :: Anno -> Expr Name -> Check (Maybe (SrcRange, ExactlyAdvice))
exactlyAdvice ann expr = do
  inAction <- inActionPattern
  case guard inAction *> exactlyKeywordRange ann of
    Nothing      -> pure Nothing
    Just kwRange -> do
      advice <- exactlyReplacement expr
      pure (Just (kwRange, advice))

emitDeprecatedExactly :: SrcRange -> ExactlyAdvice -> Check ()
emitDeprecatedExactly kwRange advice =
  addWarning $ DeprecatedExactly MkDeprecatedExactlyInfo
    { range = Just kwRange
    , advice
    }

-- | What to write instead of @EXACTLY \<operand\>@. A bare name loses the
-- keyword and nothing else (R1 makes the name refer); anything else keeps its
-- parentheses (R2 admits a parenthesised expression in pattern position).
--
-- The advice is given only where the text, written in place of the keyword, is
-- read as the same expression and so gives the same verdicts. Four operand
-- classes cannot take it:
--
--   * a bare name that resolves to nothing in scope, or only to a field
--     selector, would become a fresh WILDCARD rather than a reference
--     ('KeepItUnresolved');
--   * a bare name that names a data constructor /as well as/ a value would
--     become the CONSTRUCTOR pattern, while @EXACTLY@ evaluates it as the value
--     ('KeepItShadowedByConstructor');
--   * a bracket in which a name that R1 does not read as a reference stands
--     where the bracket without the keyword is read as a pattern for that
--     name, and not as an expression: a constructor with a rule's word after
--     it, a name that is a constructor and a value, a field selector, or a name
--     that names nothing in scope, as the first name of the bracket or in the
--     arguments of the constructors that lead from it, at any depth, and
--     in either element of a @FOLLOWED BY@ ('KeepItBracketReadAsPattern', and
--     'KeepItField' for a field selector);
--   * a bracket that starts with a name that refers to something and has an
--     argument that holds a @FOLLOWED BY@, whether it is that name applied to
--     the argument or a call of a rule with words of its own that has it for an
--     argument, which 'patternAsExpr' cannot make an expression of
--     ('KeepItFollowedByInCall').
--     See 'bracketReadAsPattern'.
--
-- For the third class the warning says what to write instead: for a field, the
-- genitive, which a bracket without the keyword reads as an expression, and
-- otherwise a name for the value in a @WHERE@. It does not advise the @OF@ form:
-- the form that reads back is the rule's canonical name with @OF@, as in
-- @_ mixed with blue OF Red@, which this warning cannot write without the
-- checked rule.
--
-- Everything else gives the same verdicts. A literal is already a literal in
-- pattern position, a constructor alone is already a constructor pattern, and a
-- reference is what @EXACTLY@ meant in the first place. A compound operand keeps
-- its parentheses. When it starts with a name that refers to something, and
-- no argument of that name holds a @FOLLOWED BY@, it stays an expression. When
-- it starts with a constructor it is the constructor pattern of the same value,
-- provided its arguments are read as they are in the expression, and so is a
-- @FOLLOWED BY@ whose elements are.
--
-- R3 as drafted claimed the drop was unconditionally safe, on the reasoning
-- that an operand resolving to nothing is already an error today. It is, but
-- the error is the one R1 would REPLACE with a silent wildcard, which is the
-- defect the whole rule exists to remove. The constructor case is the same
-- kind of trap: a warning that advised dropping the keyword would flip which
-- colour discharges an obligation. On @main@ an expression that names both a
-- constructor and a value of the same type is reported as ambiguous, so this
-- advice accompanies that error rather than a clean check.
exactlyReplacement :: Expr Name -> Check ExactlyAdvice
exactlyReplacement = \ case
  Var _ n    -> nameReplacement n
  App _ n [] -> nameReplacement n
  Lit _ l    -> pure (DropTheKeyword (prettyLayout l))
  e          -> do
    kept <- bracketReadAsPattern e
    pure (fromMaybe (DropTheKeyword ("(" <> prettyLayout e <> ")")) kept)
  where
    nameReplacement n = actionNameReading n >>= \ case
      ReadsAsBinder                   -> pure KeepItUnresolved
      ReadsAsConstructorShadowingTerm -> pure (KeepItShadowedByConstructor n)
      _                               -> pure (DropTheKeyword (prettyLayout n))

-- | Is this operand, in brackets and without its @EXACTLY@, read as a pattern
-- that means something else, or nothing? If so, the advice that says why.
--
-- An operand that is a name followed by items, an application with @OF@ or a
-- phrase, is read by the pattern parser as a pattern ('L4.Parser.patApp') when
-- it can read the items, and then 'inferPatternAt' reads the application by its
-- head: as an expression when 'actionNameReading' says the head refers to
-- something and 'patternAsExpr' can make an expression of its items, and
-- otherwise as a constructor pattern ('inferPatternApp'). A bracket whose items
-- the pattern parser cannot read, such as one with a genitive in it, is read as
-- an expression whatever its head is, so the advice is withheld there more
-- often than it need be, which is safe.
--
-- A head that refers to something is read as an expression, but 'patternAsExpr'
-- has no expression for a pattern @FOLLOWED BY@ (@PatCons@), so a @FOLLOWED BY@
-- anywhere in its items, through the applications that the pattern grammar
-- reads, sends the bracket to 'inferPatternApp', which refuses the head as a
-- constructor that is not there. This holds whether the head is applied to the
-- items or a word of a rule among them makes a call of the rule that has them
-- for arguments, so the test does not ask which it is.
--
-- A constructor head makes the same value that the expression makes when the
-- items are its arguments and each is read as in the expression. A rule's word
-- among the items makes a call of the rule in the expression ('phraseOutcome'),
-- and in the pattern an argument that the constructor does not take. The
-- arguments of a constructor are read as patterns in turn, so each is judged
-- the same way, at any depth: a bare name is read by 'actionNameReading'
-- ('ReadsAsBinder' and 'ReadsAsConstructorShadowingTerm' are not an
-- expression's reading of it), and a bracket is judged by its own head. A
-- @FOLLOWED BY@ is read as a pattern too, its head and its tail as patterns in
-- an argument position, and each is judged in the same way.
--
-- The text advised is the operand as 'prettyLayout' prints it, and a name in
-- brackets at the start of a phrase is printed without them, so the name is
-- judged as the head the printed text has. That is a second reason, with the
-- genitive, why the keyword is sometimes kept where deleting only the keyword
-- would have worked.
bracketReadAsPattern :: Expr Name -> Check (Maybe ExactlyAdvice)
bracketReadAsPattern = judge
  where
    judge :: Expr Name -> Check (Maybe ExactlyAdvice)
    judge = \ case
      App _ h args@(_ : _) -> byHead h False args
      Phrase ann items@(firstItem : rest)
        | Just h <- printedHead firstItem -> do
            env <- ask
            byHead h (not (appliesHead env ann items h)) rest
      Cons _ a b -> descendActionPattern (firstAdvice [a, b])
      _ -> pure Nothing

    printedHead :: Expr Name -> Maybe Name
    printedHead = \ case
      App _ m [] -> Just m
      _          -> Nothing

    -- The advice for an application of a name to items; the items are read as
    -- the arguments of the name when it is a constructor.
    byHead :: Name -> Bool -> [Expr Name] -> Check (Maybe ExactlyAdvice)
    byHead h otherReading args = actionNameReading h >>= \ case
      ReadsAsLexicalReference         -> refers h args
      ReadsAsOuterReference           -> refers h args
      ReadsAsConstructor
        | otherReading                -> keep h
        | otherwise                   -> descendActionPattern (firstAdvice args)
      ReadsAsConstructorShadowingTerm -> keep h
      ReadsAsBinder                   -> keepBinder h

    -- A name that refers to something is read as an expression, with its items,
    -- unless a @FOLLOWED BY@ is among them; whether the name is applied to them
    -- or starts a call of a rule makes no difference.
    refers :: Name -> [Expr Name] -> Check (Maybe ExactlyAdvice)
    refers h args
      | any holdsFollowedBy args = pure (Just (KeepItFollowedByInCall h))
      | otherwise                = pure Nothing

    -- Does the item hold a @FOLLOWED BY@, through the applications that the
    -- pattern grammar reads as applications? An item of any other form is an
    -- expression, which can hold one.
    holdsFollowedBy :: Expr Name -> Bool
    holdsFollowedBy = \ case
      Cons {}        -> True
      App _ _ args   -> any holdsFollowedBy args
      Phrase _ items -> any holdsFollowedBy items
      _              -> False

    -- The first advice that any argument of a constructor draws.
    firstAdvice :: [Expr Name] -> Check (Maybe ExactlyAdvice)
    firstAdvice = \ case
      []     -> pure Nothing
      a : as -> argument a >>= maybe (firstAdvice as) (pure . Just)

    argument :: Expr Name -> Check (Maybe ExactlyAdvice)
    argument = \ case
      App _ n [] -> actionNameReading n >>= \ case
        ReadsAsBinder                   -> keepBinder n
        ReadsAsConstructorShadowingTerm -> keep n
        _                               -> pure Nothing
      a -> judge a

    keep :: Name -> Check (Maybe ExactlyAdvice)
    keep = pure . Just . KeepItBracketReadAsPattern

    -- 'ReadsAsBinder' is a field selector or a name that names nothing. A field
    -- has a form that needs no keyword, so it gets advice of its own.
    keepBinder :: Name -> Check (Maybe ExactlyAdvice)
    keepBinder n = do
      options <- lookupRawNameInEnvironment (rawName n)
      let isField = not (null [ () | (_, _, KnownTerm _ tk) <- options, tk == Selector || tk == ComputedSelector ])
      if isField then pure (Just (KeepItField n)) else keep n

    -- Does the phrase read as its head applied to the items after it? Where it
    -- cannot be read at all the check of the operand says so, and the advice
    -- is withheld there as it is for any operand that does not check.
    appliesHead :: CheckEnv -> Anno -> [Expr Name] -> Name -> Bool
    appliesHead env ann items h = case phraseOutcome env ann items of
      PhraseReads (App _ m _) -> rawName m == rawName h
      PhraseReads _           -> False
      PhraseUnreadable _      -> True

-- | Check the action of a regulative @MUST@\/@MAY@\/@SHANT@\/@DO@ clause
-- against the action type declared in the contract's
-- @DEONTIC \<Party\> \<Action\>@ signature.
--
-- This is 'checkPattern' specialised to 'ExpectRegulativeActionContext', with
-- one difference that is the whole point of
-- @specs\/todo\/PATTERN-REFERENCE-RULE-SPEC.md@: inside this call, and nowhere
-- else, __a bare name in a pattern refers to the thing it names__ (R1). The
-- switch is 'CheckEnv.actionPatternPos', which 'inferPattern' reads.
--
-- __Why a name has to refer here.__ An action is parsed as an ordinary
-- pattern, the same production @CONSIDER … WHEN@ uses, so a bare name became a
-- /fresh binder/ matching anything. At the head that was a wildcard for every
-- action of the declared type, because a fresh name unifies with any type and
-- the declared type caught nothing. In an argument slot, given
--
-- > GIVEN price IS A NUMBER
-- > PARTY Buyer MUST `pay invoice` price WITHIN 30
--
-- the @price@ in the action was a NEW name matching /any/ amount, the @GIVEN@
-- was silently shadowed, the file checked clean, and the only observable was a
-- wrong verdict — a payment of 1 fulfilled an obligation to pay @price@
-- (§2 of the spec; upstream smucclaw\/l4-ide#955).
--
-- The resolution order is 'actionNameReading'. Head and argument share it, so
-- the two positions cannot drift apart; the only thing the head does
-- differently is not draw the R5 notice (see 'AtActionHead').
--
-- What still binds a fresh name: a name that resolves to nothing at all, and —
-- __in an argument slot only__ — a name that resolves only to a record
-- /selector/, as in @Pay Alice \`Ms Ng\` amount@ where @amount@ is the action's
-- own field name. That spelling is the established "name the slot you are
-- filling" idiom (spec Appendix A.4); a selector is a function and can never
-- be the intended value in an action slot. At the HEAD a selector-spelled name
-- stays a reference and fails the head's declared type: see
-- 'actionNameReading'.
--
-- A name in an argument slot that is a field of the action as well as a
-- function (the prelude's @sum@, a function of the file) has the function as
-- its only meaning besides the field, since the field is a placeholder there.
-- It is then refused as a function that cannot be compared, once however many
-- functions there are: see 'actionArgumentOverloadedFunctions'.
--
-- __The action type the rule is given.__ The pattern is unified with @actionT@,
-- the action of the rule, and nothing else. When the type the rule is expected to
-- have says what its action type is ('givenActionType'), the head fills a slot of
-- that type: @given@. A constructor at the head is unified with it before its
-- arguments are read, all or nothing ('givenToHead'), so that the place an
-- argument fills is known by what the type says of its parameter, and a head
-- that does not fit the type is left to the check that follows, which reports it
-- as it does where @given@ is not known.
checkActionPattern :: Pattern Name -> Type' Resolved -> Maybe (Type' Resolved) -> Check (Pattern Resolved, [CheckInfo])
checkActionPattern action actionT given =
  enterActionPattern $
    checkPatternAt (Just (fromMaybe actionT given)) ExpectRegulativeActionContext action actionT
      `afterIfClean` \ _ -> warnDropExactly action

-- | How a bare name written in a regulative action pattern reads (R1).
data ActionNameReading
  = ReadsAsConstructor
    -- ^ A data constructor candidate and nothing else: constructor-pattern
    -- semantics, unchanged. This keeps plain-enum actions on their existing
    -- path.
  | ReadsAsConstructorShadowingTerm
    -- ^ A data constructor candidate /and/ a value of the same name. The
    -- pattern reading is still the constructor, exactly as before — but the
    -- two readings of the name now differ, because @EXACTLY n@ evaluates @n@
    -- as an expression and gets the value. Told apart from 'ReadsAsConstructor'
    -- for one purpose: 'exactlyReplacement' must not advise dropping a keyword
    -- whose removal would swap one reading for the other.
  | ReadsAsLexicalReference
    -- ^ A lexical local — a @GIVEN@, a lambda parameter, a @WHERE@\/@LET@
    -- local, an outer action's binder, a @CONSIDER@ variable.
    -- Unambiguously a reference; draws no notice.
  | ReadsAsOuterReference
    -- ^ Some other in-scope term that is not a selector: a same-module
    -- top-level, an @ASSUME@d term, an imported name.
    -- Also a reference — the rule is uniform, @a pattern name never silently
    -- shadows anything in scope@ — but it draws the R5 notice in argument
    -- position. The notice names what the reference resolved to, which is
    -- known only once it has: a name that has several meanings is resolved by
    -- type.
  | ReadsAsBinder
    -- ^ Nothing in scope, or only selectors: a genuine fresh wildcard.

-- | R1's resolution table, for a nullary @PatApp@ in a regulative action.
--
-- 'TermKind' alone is __not__ the lexical\/global discriminator: a @WHERE@
-- local and a top-level @MEANS@ are both 'Computable'. 'CheckEnv.localBindings'
-- is, because 'extendKnownMany' marks its bindings there and
-- 'extendKnownGlobalMany' does not. 'TermKind' is used only for the two
-- carve-outs: 'Constructor' (row 1) and 'Selector'\/'ComputedSelector'
-- (row 4).
--
-- __The selector carve-out is an ARGUMENT-position rule.__ It has to be: at
-- the HEAD, @PARTY Buyer MUST amount@ — where @amount@ is a field of the
-- action's own record — is a reference and fails the head's declared type.
-- Carving selectors out there instead would make it a fresh name at the head,
-- which matches EVERY action: an obligation discharged by an unrelated act,
-- silently. So the carve-out applies where its evidence was gathered (the
-- argument-position wildcards of spec Appendix A.4) and nowhere else.
actionNameReading :: Name -> Check ActionNameReading
actionNameReading n = do
  pos     <- asks (.actionPatternPos)
  options <- lookupRawNameInEnvironment (rawName n)
  locals  <- asks (.localBindings)
  let terms = [ (u, o, tk) | (u, o, KnownTerm _ tk) <- options ]
      isSelector tk = tk == Selector || tk == ComputedSelector
      carvedOut tk = tk == Constructor || (pos == InActionArgument && isSelector tk)
      values = [ (u, o) | (u, o, tk) <- terms, not (carvedOut tk) ]
  pure $
    if any (\ (_, _, tk) -> tk == Constructor) terms
      then if null values then ReadsAsConstructor else ReadsAsConstructorShadowingTerm
      else case values of
        []            -> ReadsAsBinder
        _ : _
          | any (\ (u, _) -> Set.member u locals) values -> ReadsAsLexicalReference
          | otherwise                                    -> ReadsAsOuterReference

-- | The meanings a name has in an action argument, other than a field selector
-- or a constructor, when there is more than one and every one of them is a
-- function; else none. See 'inferPattern', where it is read.
actionArgumentOverloadedFunctions :: Name -> Check [(Unique, Name, Type' Resolved, TermKind)]
actionArgumentOverloadedFunctions n = do
  options <- lookupRawNameInEnvironment (rawName n)
  let meanings =
        [ (u, o, t, tk)
        | (u, o, KnownTerm t tk) <- options
        , tk `notElem` [Constructor, Selector, ComputedSelector]
        ]
  allFunctions <- and <$> traverse (\ (_, _, t, _) -> isFunctionTypeNow t) meanings
  pure (if length meanings > 1 && allFunctions then meanings else [])

-- | Run a computation with the field selectors of this name out of the
-- environment, so that nothing in it resolves the name to one.
withoutSelectorsNamed :: Name -> Check a -> Check a
withoutSelectorsNamed n act = do
  options <- lookupRawNameInEnvironment (rawName n)
  let selectors = [ u | (u, _, KnownTerm _ tk) <- options, tk == Selector || tk == ComputedSelector ]
  if null selectors
    then act
    else local (hide selectors) act
  where
    hide :: [Unique] -> CheckEnv -> CheckEnv
    hide selectors env =
      env & #environment %~ Map.adjust (filter (`notElem` selectors)) (rawName n)

-- | Read a pattern as the expression it is spelled like, for R1's applied
-- form. Total except for @FOLLOWED BY@ ('PatCons'), which it does not map to the
-- expression's 'Cons': an application of a name that refers to something to a
-- pattern @FOLLOWED BY@, such as @(sumList (price FOLLOWED BY ns))@, is then
-- not read as an expression, and is refused (spec, Limits of this change).
--
-- An application written with @OF@ is the 'App' that the expression parser
-- makes of the same text, and is read as the application it says whatever its
-- head's type is called ('ofKeywordWritten'). A name followed by items without
-- @OF@ is a 'Phrase' of them, as the expression parser makes of it, so that the
-- type checker reads it as it reads that text in an expression
-- ('phraseOutcome'): in @(price plus 50)@ the rule @_ plus _@ is called,
-- and a name with no rule word after it is applied to what follows when it is
-- a function.
patternAsExpr :: Pattern Name -> Maybe (Expr Name)
patternAsExpr = \ case
  PatVar ann v      -> Just (Var ann v)
  PatLit ann l      -> Just (Lit ann l)
  PatExpr _ e       -> Just e
  PatApp ann v []   -> Just (Var (soleHoleAnno ann) v)
  PatApp ann v ps
    | ofKeywordWritten ann -> App ann v <$> traverse patternAsExpr ps
    | otherwise -> do
        args <- traverse patternAsExpr ps
        let items = Var (mkAnno [mkHoleWithSrcRange v]) v : args
        pure (Phrase (phraseAnno ann items) items)
  PatCons{}         -> Nothing

{- Note [Hole arity of a synthesised reference]
~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~
'flattenConcreteNodes' walks a node's annotation and fills each 'AnnoHole' from
that node's children, one child per hole in order. A hole with no child left to
fill it is an error ('InsufficientHoleFit'). So an annotation may only be moved
onto a constructor with the SAME number of annotated fields as the one it came
from.

R1 moves annotations across exactly that boundary: it rewrites @PatApp ann n []@
into a 'PatExpr' holding a reference, and the constructors do not agree.
'L4.Parser.nameAsPatApp' builds TWO holes — one for the name, one for the
(always empty) argument list — while 'PatExpr' and 'Var' have one field each.
Reusing @ann@ verbatim on either leaves the second hole unfilled.

__It fails silently, which is the reason for the note.__ Nothing in @l4 check@,
@l4 run@, the evaluator or exactprint walks the /checked/ AST's annotations, so
a broken annotation costs nothing on any path with an exit code. The one
consumer is the LSP's type-checked semantic tokens, and its rule turns the error
into 'Nothing' — which means no tokens for the WHOLE file, no diagnostic, and
an editor that silently falls back to parser-level highlighting
('LSP.L4.Rules.TypeCheckedSemanticTokens').

The helpers below are the fix, and they split the tokens so that each one is
emitted exactly once: the wrapper contributes nothing and delegates, the inner
node keeps every concrete token it had. 'phraseAnno' does the same for an applied
pattern read as a phrase: the phrase keeps the tokens and has one hole, for its
items. -}

-- | The annotation for a synthesised /wrapper/: one hole and no concrete
-- tokens of its own, keeping the range and extra of the node it replaces. Its
-- single child carries the tokens. See Note [Hole arity of a synthesised
-- reference].
wrapperAnno :: Anno -> Anno
wrapperAnno ann =
  fixAnnoSrcRange
    Anno
      { extra   = ann.extra
      , range   = ann.range
      , payload = [mkHoleWithSrcRangeHint ann.range]
      }

-- | Keep every concrete token and the FIRST hole, dropping later holes. Only
-- for moving a @PatApp n []@ annotation onto a one-field node: the hole that
-- goes is the empty argument list, which has no tokens to lose. See
-- Note [Hole arity of a synthesised reference].
soleHoleAnno :: Anno -> Anno
soleHoleAnno ann =
  fixAnnoSrcRange
    Anno
      { extra   = ann.extra
      , range   = ann.range
      , payload = go ann.payload
      }
  where
    go [] = []
    go (e@(AnnoHole _) : rest) = e : filter (not . isHole) rest
    go (e : rest)              = e : go rest

    isHole (AnnoHole _) = True
    isHole _            = False

-- | The annotation for the 'Phrase' that an applied pattern is read as: every
-- concrete token the pattern's own annotation has, such as the brackets, and
-- one hole, for the items, where the pattern had two, for its name and for its
-- arguments. The hole's range is that of all the items. See Note [Hole arity
-- of a synthesised reference].
phraseAnno :: Anno -> [Expr Name] -> Anno
phraseAnno ann items =
  fixAnnoSrcRange
    Anno
      { extra   = ann.extra
      , range   = ann.range
      , payload = go ann.payload
      }
  where
    go [] = []
    go (AnnoHole _ : rest) = mkHoleWithSrcRange items : filter (not . isHole) rest
    go (e : rest)          = e : go rest

    isHole (AnnoHole _) = True
    isHole _            = False

-- | Run a check as the __head__ of a regulative action pattern (R1 on, R5 off).
enterActionPattern :: Check a -> Check a
enterActionPattern = local (\ env -> env { actionPatternPos = AtActionHead })

-- | Step one level inward in a pattern: the head's arguments, and everything
-- below them, are argument positions (R1 on, R5 on). A no-op outside an
-- action pattern, which is what keeps @CONSIDER@ on its old behaviour (R6).
descendActionPattern :: Check a -> Check a
descendActionPattern = local $ \ env -> case env.actionPatternPos of
  NotInActionPattern -> env
  _                  -> env { actionPatternPos = InActionArgument }

-- | Leave the action pattern. Used wherever the checker descends from a
-- pattern into an /expression/: an expression may contain a @CONSIDER@ of its
-- own, and that @CONSIDER@'s branch patterns are ordinary patterns, not action
-- patterns.
leaveActionPattern :: Check a -> Check a
leaveActionPattern = local (\ env -> env { actionPatternPos = NotInActionPattern })

-- | Is the checker inside a regulative action pattern at all?
inActionPattern :: Check Bool
inActionPattern = (/= NotInActionPattern) <$> asks (.actionPatternPos)

buildConstructorLookup :: [DeclChecked (Declare Resolved)] -> Map Unique [Resolved]
buildConstructorLookup = foldMap \decl ->
  let MkDeclare _ _ (MkAppForm _ tr _ _) td = decl.payload
   in Map.singleton (getUnique tr) case td of
    RecordDecl _ mc _ -> [fromMaybe tr mc] -- if the constructor name is 'Nothing', that means it's identical to the type name
    EnumDecl _ cds -> map (\(MkConDecl _ n _) -> n) cds
    SynonymDecl _ _ -> [] -- TODO: how to look up synonyms?

-- | Builtin algebraic types with a finite constructor set, so that CONSIDER
-- scrutinees of these types are covered by exhaustiveness analysis just like
-- user-declared enumerations.
builtinConstructorLookup :: Map Unique [Resolved]
builtinConstructorLookup =
  Map.singleton booleanUnique [Def trueUnique trueName, Def falseUnique falseName]

-- A CONSIDER that 'L4.Parser.matchClauses' generated from the clauses of a
-- multi-clause group ('PmConsider') is reported in the drafter's terms. A
-- pattern of the wrong type is about an input of the group, not about "the
-- expression being matched", which is a name the drafter may never have
-- written. And its missing-branch warning is left to 'checkClauseMatrix',
-- which reads the clauses as written: the generated CONSIDERs are partial by
-- construction (only the last clause's has no OTHERWISE), so warning on them
-- would name WHEN branches nobody wrote, at no location. Only the generated
-- ones are silenced, by the mark on the node: a CONSIDER the drafter wrote
-- inside any clause's body is checked like any other. (A one-clause group's
-- warnings are only withdrawn once the matrix has answered; see
-- 'settleOneClause'.)
--
-- A CONSIDER with a number, a piece of text or an EXACTLY in any arm is
-- analysed by the clauses' engine instead, as a group of one column with the
-- scrutinee as its input, so that either spelling reports a missing case over
-- those (specs/as-built/multi-clause-decide.md, "Literal patterns", M-D;
-- 'considerWithLiterals'). Main's own analysis below reads such an arm as
-- matching anything, which called a reachable arm redundant after
-- @WHEN EXACTLY Red@ and passed a CONSIDER whose only arm was @WHEN EXACTLY Red@.
--
-- A CONSIDER written by hand goes to the clauses' engine too, with or
-- without a number in it, unless one of its arms names a constructor that
-- engine does not list ('armsNameUnlisted': a MAYBE's, a LIST's, an
-- EITHER's, or one of a type declared in another module). There the engine
-- would stand down, where main's own analysis still lists part of what is
-- missing (M-D too, built 2026-10-10 for MAYBE and LIST). The test is
-- on the arms and not on the scrutinee's type (M-D, refined 2026-10-12): that
-- type can hold a MAYBE and the arms still name none, as in @WHEN Row v1 v2@
-- over a record with a MAYBE or a LIST field, where main's own analysis
-- asked for cases after an arm that matches everything. EITHER and another
-- module's types are assumed, not ruled, as they stand down the same way:
-- @WHEN LEFT Basic@ over @EITHER Tier Tier@ was told @WHEN LEFT Gold@, and
-- through the clauses' engine nothing. Main's own analysis lists a
-- constructor's arguments as one set of constraints, so below a constructor
-- whose arms name several combinations of arguments it listed some missing
-- ones and not others: @WHEN faz qux qux@ alone asked for six of the eight
-- missing @faz@ arms (smucclaw/l4-ide#1030). When the
-- clauses' engine gives up on such a CONSIDER, as it does past
-- 'maxMissingClauses' rows or 'clauseMatrixFuel' steps, main's own analysis
-- reads it instead, so that it warns as it did before (assumed, not ruled,
-- 2026-10-10): a record of three fields over six values with three arms
-- has 208 missing values, of which main's own analysis lists 108 and the
-- clauses' engine, giving up, none. A CONSIDER generated from
-- clauses keeps the routing above: its missing branches are the group's,
-- which 'checkClauseMatrix' reports, and past those limits the group gets
-- no warning, as everywhere else.
checkConsider :: ExpectationContext -> Anno -> Expr Name -> [Branch Name] -> Type' Resolved -> Check (Expr Resolved)
checkConsider ec ann e branches t = do
  (re, te) <- inferExpr e
  let generated = view annPmSynthetic ann
      patternEc = case generated of
        Just (PmConsider g col declared) -> ExpectClauseInputContext g.groupHead col declared
        _ -> ExpectPatternScrutineeContext re
      -- A group of two clauses or more: the generated CONSIDERs are partial
      -- by construction, so their missing branches are not missing clauses.
      -- A one-clause group's are, and are reported here; 'settleOneClause'
      -- withdraws them when 'checkClauseMatrix' reaches its own verdict.
      leftToClauseMatrix = case generated of
        Just (PmConsider g _ _) -> g.clauseCount >= 2
        _ -> False
  rbranches <- traverse (checkBranch ec patternEc te t) branches
  resolvedDecls <- asks (Map.elems . (.declareDeclarations))
  let withLiteral = any armHasLiteral rbranches
      engineWithFallback = not withLiteral && isNothing generated && not (armsNameUnlisted (constructorFamilies resolvedDecls) rbranches)
      ownAnalysis = considerWithoutLiterals generated leftToClauseMatrix re te rbranches
  if withLiteral || engineWithFallback
    then considerWithLiterals (if engineWithFallback then Just ownAnalysis else Nothing) generated leftToClauseMatrix re te rbranches
    else ownAnalysis
  zipWithM_ warnWaitUntilPart branches rbranches
  pure (Consider ann re rbranches)
  where
    armHasLiteral (MkBranch _ lhs _) = case lhs of
      When _ p -> patternHasLiteral p
      Otherwise {} -> False
    patternHasLiteral = \ case
      PatLit {}       -> True
      PatExpr {}      -> True
      PatVar {}       -> False
      PatApp _ _ ps   -> any patternHasLiteral ps
      PatCons _ p1 p2 -> patternHasLiteral p1 || patternHasLiteral p2

-- | Whether an arm names a constructor that the clauses' engine does not
-- list ('constructorFamilies'), at any depth: a MAYBE's, an EITHER's or a
-- LIST's (@FOLLOWED BY@ and @EMPTY@), or one of a type declared in another
-- module. Where an arm names one the engine stands down, so main's own
-- analysis reads the CONSIDER; where no arm does, the engine reads every
-- arm and answers, whatever the scrutinee's type can hold: a variable in
-- the place of a MAYBE or a LIST is a wildcard.
armsNameUnlisted :: Map Unique [(Resolved, Int)] -> [Branch Resolved] -> Bool
armsNameUnlisted families = any \ case
  MkBranch _ (When _ p) _ -> go p
  MkBranch _ (Otherwise {}) _ -> False
  where
    go = \ case
      PatVar {}     -> False
      PatApp _ c ps -> not (Map.member (getUnique c) families) || any go ps
      PatCons {}    -> True
      PatLit {}     -> False
      PatExpr {}    -> False

-- | Main's own analysis of a CONSIDER with no number, piece of text or
-- EXACTLY in it, one of whose arms names a constructor of a MAYBE, a LIST,
-- an EITHER or a type declared in another module ('armsNameUnlisted'), and
-- of a CONSIDER generated from clauses with none of them ('checkConsider').
considerWithoutLiterals :: Maybe PmSynthetic -> Bool -> Expr Resolved -> Type' Resolved -> [Branch Resolved] -> Check ()
considerWithoutLiterals generated leftToClauseMatrix re te rbranches = do
  resolvedDecls <- asks (Map.elems . (.declareDeclarations))
  (scrutVar, pt) <- desugarBranches re rbranches
  let cl = buildConstructorLookup resolvedDecls <> builtinConstructorLookup
      bs = concretizeInfo cl pt
      families = constructorFamilies resolvedDecls
      arity c = fromMaybe 0 do
        family <- Map.lookup (getUnique c) families
        snd <$> List.find (sameResolved c . fst) family

  let redundant = filter (`notElem` takingWaitUntil rbranches) $ redundantBranches $ annotateRefinement bs
      missing = andWaitUntil rbranches $ nubBy ((==) `on` fmap getUnique) $ expandToPattern arity scrutVar $ normalizeRefinement $ uncoverRefinement bs

  -- Skip pattern analysis warnings for primitive types (NUMBER, STRING, DATE)
  -- because the analysis is designed for algebraic data types with known constructors.
  -- Primitive types have infinitely many values (literals) that can't be enumerated.
  -- We need to apply the current substitution to resolve any inference variables.
  resolvedTe <- applySubst te
  let isPrimitiveScrutinee = isPrimitiveType resolvedTe

  unless (null missing || isPrimitiveScrutinee || leftToClauseMatrix) do
    addWarning $ PatternMatchesMissing missing
  -- A generated CONSIDER has one WHEN and, unless it is in the last clause,
  -- an OTHERWISE that falls through to the next clause. Main's redundancy
  -- analysis flags that OTHERWISE when the WHEN's pattern is a new name
  -- (which matches anything), naming a branch and a binding the drafter
  -- never wrote. What it finds is reported in the drafter's terms instead:
  -- when every pattern of a clause is a new name or its input's own name,
  -- the clauses after it are never used ('warnUnreachableClauses'). When
  -- only some are, the OTHERWISE of the column with the new name is dead,
  -- but the clauses after it are still reached through another column's
  -- test, so there is nothing to tell the drafter.
  unless (null redundant || isPrimitiveScrutinee || isJust generated) do
    addWarning $ PatternMatchRedundant redundant

-- | A CONSIDER with a number, a piece of text or an EXACTLY in it, or one
-- written by hand none of whose arms names a constructor of a MAYBE, LIST,
-- EITHER or type of another module ('armsNameUnlisted'), analysed by the
-- clauses' engine as a group of one column whose input is the scrutinee
-- ('checkConsider'): each arm is read by 'coveragePattern', an arm it
-- cannot count is left out and one it cannot read stands the analysis
-- down, as for a clause, and the scrutinee stands in for the input, so an
-- EXACTLY whose expression mentions a name the scrutinee mentions stands it
-- down too. A missing case is a WHEN, or OTHERWISE where the scrutinee
-- itself is left open. An arm is redundant when the arms above it match
-- everything it matches ('coveredBy'). An arm that matches anything
-- (OTHERWISE, a new name) is redundant when an arm above it matches
-- anything too; after arms that only name every constructor it is a
-- defensive catch-all, which is not reported, as main's own analysis
-- ('considerWithoutLiterals') does not report it. The arms of a CONSIDER
-- that a multi-clause group compiles to are left to 'checkClauseMatrix', as
-- below.
--
-- When the missing-case analysis stands down or gives up, the first
-- argument, if there is one, analyses the CONSIDER instead, and this one
-- reports nothing.
considerWithLiterals :: Maybe (Check ()) -> Maybe PmSynthetic -> Bool -> Expr Resolved -> Type' Resolved -> [Branch Resolved] -> Check ()
considerWithLiterals ifGivenUp generated leftToClauseMatrix re te rbranches = do
  ei <- asks (.entityInfo)
  resolvedDecls <- asks (Map.elems . (.declareDeclarations))
  resolvedTe <- applySubst te
  -- The arms' nested types, resolved as far as the substitution goes, for
  -- 'coveragePattern' to read, as 'checkClauseMatrix' resolves the clauses'.
  -- Nothing here extends the substitution, so one snapshot serves every arm,
  -- and an arm is resolved as 'coveragePattern' reads it ('substituteInfVars').
  subst <- use #substitution
  let armPatterns = flip map rbranches \ case
        MkBranch _ (When _ p) _ -> Just ((gplate @(Type' Resolved) %~ substituteInfVars subst) p)
        MkBranch _ (Otherwise {}) _ -> Nothing
      families = constructorFamilies resolvedDecls
      scrutineeName = case re of
        Var _ x -> Just x
        _ -> Nothing
      mentionsScrutinee r = any (sameResolved r) (toList re)
      -- 'Nothing' stands the analysis down; @Just Nothing@ leaves the arm out
      arms = map (maybe (Just (Just CovWild)) (coveragePattern ei families scrutineeName mentionsScrutinee True (Just resolvedTe))) armPatterns
      -- 'Nothing' when the analysis stands down or gives up
      uncovered = do
        rowsM <- sequence arms
        uncoveredRows families 1 (any isNothing rowsM) [ [p] | Just p <- rowsM ]
      missing = andWaitUntil rbranches (maybe [] (map missingArm) uncovered)
      missingArm = \ case
        [p] | not (isWildcard p) -> When emptyAnno (coverageToPattern p)
        _ -> Otherwise emptyAnno
      redundant = filter (`notElem` takingWaitUntil rbranches) case sequence arms of
        Just rowsM ->
          [ b
          | (i, b, Just p) <- List.zip3 [0 ..] rbranches rowsM
          , let above = take i rowsM
          , if isWildcard p
              then any (maybe False isWildcard) above
              else coveredBy families [ [q] | Just q <- above ] [p] == Just True
          ]
        Nothing -> []
      isWildcard = \ case
        CovWild -> True
        _ -> False
  case (uncovered, ifGivenUp) of
    (Nothing, Just instead) -> instead
    _ -> do
      unless (null missing || leftToClauseMatrix) do
        addWarning $ PatternMatchesMissing missing
      unless (null redundant || isJust generated) do
        addWarning $ PatternMatchRedundant redundant

inferExpr :: Expr Name -> Check (Expr Resolved, Type' Resolved)
inferExpr = inferExprGiven Nothing

-- | 'inferExpr' for an expression that the caller checks against a type, which
-- it gives here before the expression is read, when it has it. Only a rule, an
-- @RAND@, an @ROR@ and a @BRANCH@ read it ('inferRegulative',
-- 'givenContractType'); any other expression is inferred, and the caller's check
-- of the type that comes back is what reports one that does not fit.
inferExprGiven :: Maybe (Type' Resolved) -> Expr Name -> Check (Expr Resolved, Type' Resolved)
inferExprGiven expected g = softprune $ errorContext (WhileCheckingExpression g) do
  (re, te) <- inferExpr' expected g
  re' <- setAnnResolvedType te Nothing re
  pure (re', te)

inferExpr' :: Maybe (Type' Resolved) -> Expr Name -> Check (Expr Resolved, Type' Resolved)
inferExpr' expected g =
  case g of
    And ann e1 e2 -> do
      -- Set inert context to AND for subexpressions before desugaring
      let e1' = setInertContext InertCtxAnd e1
          e2' = setInertContext InertCtxAnd e2
      dsFun <- desugarBinOpToFunction (rawName andName) (And ann e1' e2') ann e1' e2'
      -- @l UNLESS r@ is parsed as @l AND (NOT r)@ ('L4.Parser.infixUnless'),
      -- and that NOT has no keyword of its own: tell it which operand is @r@.
      let withUnlessOperand = case e2 of
            Not _ r | operatorAsWritten ann == Just "UNLESS" -> local (set #unlessOperand (rangeOf r))
            _ -> id
      withUnlessOperand $ inferOperatorApp (binaryOperands ann) dsFun
    Or ann e1 e2 -> do
      -- Set inert context to OR for subexpressions before desugaring
      let e1' = setInertContext InertCtxOr e1
          e2' = setInertContext InertCtxOr e2
      dsFun <- desugarBinOpToFunction (rawName orName) (Or ann e1' e2') ann e1' e2'
      inferOperatorApp (binaryOperands ann) dsFun
    RAnd ann e1 e2 -> do
      -- Set inert context to AND for subexpressions
      let e1' = setInertContext InertCtxAnd e1
          e2' = setInertContext InertCtxAnd e2
      partyT <- fresh (NormalName "party")
      actT <- fresh (NormalName "action")
      let contractT = contract partyT actT
      givenContractType expected contractT
      checkBinOp contractT contractT contractT "RAND" RAnd ann e1' e2'
    ROr ann e1 e2 -> do
      -- Set inert context to OR for subexpressions
      let e1' = setInertContext InertCtxOr e1
          e2' = setInertContext InertCtxOr e2
      partyT <- fresh (NormalName "party")
      actT <- fresh (NormalName "action")
      let contractT = contract partyT actT
      givenContractType expected contractT
      checkBinOp contractT contractT contractT "ROR" ROr ann e1' e2'
    Implies ann e1 e2 -> do
      dsFun <- desugarBinOpToFunction (rawName impliesName) g ann e1 e2
      inferOperatorApp (binaryOperands ann) dsFun
    Equals ann e1 e2 -> do
      dsFun <- desugarBinOpToFunction (rawName equalsName) g ann e1 e2
      inferOperatorApp (binaryOperands ann) dsFun
    Leq ann e1 e2 -> do
      dsFun <- desugarBinOpToFunction (rawName leqName) g ann e1 e2
      inferOperatorApp (binaryOperands ann) dsFun
    Geq ann e1 e2 -> do
      dsFun <- desugarBinOpToFunction (rawName geqName) g ann e1 e2
      inferOperatorApp (binaryOperands ann) dsFun
    Lt ann e1 e2 -> do
      dsFun <- desugarBinOpToFunction (rawName ltName) g ann e1 e2
      inferOperatorApp (binaryOperands ann) dsFun
    Gt ann e1 e2 -> do
      dsFun <- desugarBinOpToFunction (rawName gtName) g ann e1 e2
      inferOperatorApp (binaryOperands ann) dsFun
    Not ann e -> do
      dsFun <- desugarUnaryOpToFunction (rawName notName) g ann e
      -- The NOT of @l UNLESS r@ (see the 'And' case) names @r@ as the second
      -- operand of UNLESS.
      unlessOperand <- asks (.unlessOperand)
      let operand
            | isJust unlessOperand, rangeOf e == unlessOperand =
                Just (const (ExpectOperatorArgContext "UNLESS" (Just 2)))
            | otherwise = prefixOperand ann
      inferOperatorApp operand dsFun
    Plus ann e1 e2 -> do
      dsFun <- desugarBinOpToFunction (rawName plusName) g ann e1 e2
      inferOperatorApp (binaryOperands ann) dsFun
    Minus ann e1 e2 -> do
      dsFun <- desugarBinOpToFunction (rawName minusName) g ann e1 e2
      inferOperatorApp (binaryOperands ann) dsFun
    Times ann e1 e2 -> do
      dsFun <- desugarBinOpToFunction (rawName timesName) g ann e1 e2
      inferOperatorApp (binaryOperands ann) dsFun
    DividedBy ann e1 e2 -> do
      dsFun <- desugarBinOpToFunction (rawName divideName) g ann e1 e2
      inferOperatorApp (binaryOperands ann) dsFun
    Modulo ann e1 e2 -> do
      dsFun <- desugarBinOpToFunction (rawName moduloName) g ann e1 e2
      inferOperatorApp (binaryOperands ann) dsFun
    Cons ann e1 e2 -> do
      dsFun <- desugarBinOpToFunction (rawName consName) g ann e1 e2
      inferOperatorApp (binaryOperands ann) dsFun
    Proj ann e l -> do
      -- Try to resolve as a qualified name (for section dereferencing), but only
      -- if the base is not a local binding. This ensures `r's f` prefers record
      -- field access when `r` is a local variable, even if a global `r.f` exists.
      baseIsLocal <- isBaseLocalBinding (Proj ann e l)
      if baseIsLocal
        then inferRecordProjection ann e l  -- Base is local, prefer record projection
        else do
          let maybeQualifiedName = extractProjNameChain (Proj ann e l)
          case maybeQualifiedName of
            Just qualifiedRawName@(QualifiedName _ _) -> do
              options <- lookupRawNameInEnvironment qualifiedRawName
              -- Filter to only term entities. If the qualified name exists only as a
              -- section/type (not a term), we should fall back to record projection.
              -- See PR #759 review comment for details.
              let termOptions = filter isTermEntity options
              case termOptions of
                [] -> inferRecordProjection ann e l  -- No term match, fall back to record projection
                _  -> do
                  -- Found as qualified name with a term binding, resolve it
                  -- Mirror the Var case: resolve then instantiate to freshen polymorphic types
                  let qualifiedName = MkName (l ^. annoOf) qualifiedRawName
                  (resolved, pt) <- resolveTerm qualifiedName
                  t <- instantiate pt
                  pure (Var ann resolved, t)
            _ -> inferRecordProjection ann e l  -- Not a valid chain, use record projection
      where
        -- Check if the base (innermost) expression in a Proj chain is a local binding.
        -- This is used to prefer record projection over qualified name resolution when
        -- the base is a local variable (lambda parameter, pattern binding, etc.).
        isBaseLocalBinding :: Expr Name -> Check Bool
        isBaseLocalBinding expr = case getBaseVar expr of
          Nothing -> pure False
          Just baseName -> do
            options <- lookupRawNameInEnvironment (rawName baseName)
            pure $ any isLocalTerm options
          where
            -- Extract the innermost Var from a Proj chain
            getBaseVar :: Expr Name -> Maybe Name
            getBaseVar (Var _ n) = Just n
            getBaseVar (Proj _ inner _) = getBaseVar inner
            getBaseVar _ = Nothing

            -- Check if a CheckEntity is a Local term
            isLocalTerm :: (Unique, Name, CheckEntity) -> Bool
            isLocalTerm (_, _, KnownTerm _ Local) = True
            isLocalTerm _ = False

        -- Helper to extract a chain of names from a Proj expression and convert to QualifiedName
        -- For `a's b's c`, we want to produce QualifiedName ("a" :| ["b"]) "c"
        -- Returns Just (QualifiedName qualifiers finalName) if successful
        extractProjNameChain :: Expr Name -> Maybe RawName
        extractProjNameChain expr = do
          chain <- go expr  -- Returns names in order: [a, b, c]
          case chain of
            (hd : rest@(_ : _)) ->
              -- At least 2 elements: qualifiers are all but last, final is the last
              let (qualifiers, final) = (NE.fromList (init (hd : rest)), last (hd : rest))
              in Just $ QualifiedName qualifiers final
            _ -> Nothing  -- Need at least 2 elements for a qualified name
          where
            -- Extract names in order from innermost to outermost
            -- Preserves structure of already-qualified names (e.g., `Section Alpha`.`Subsection Beta`'s x
            -- becomes ["Section Alpha", "Subsection Beta", "x"] not ["Section Alpha.Subsection Beta", "x"])
            go :: Expr Name -> Maybe [Text]
            go (Var _ n) = Just (rawNameToComponents (rawName n))
            go (Proj _ inner fieldName) = do
              innerNames <- go inner
              pure $ innerNames ++ rawNameToComponents (rawName fieldName)
            go _ = Nothing

            -- Convert a RawName to its component parts, preserving QualifiedName structure
            rawNameToComponents :: RawName -> [Text]
            rawNameToComponents (NormalName t) = [t]
            rawNameToComponents (PreDef t) = [t]
            rawNameToComponents (QualifiedName qs final) = NE.toList qs ++ [final]

        -- Original record projection logic
        inferRecordProjection :: Anno -> Expr Name -> Name -> Check (Expr Resolved, Type' Resolved)
        inferRecordProjection projAnn projE projL =
          -- A field whose name is not in scope here is found by the type of
          -- the record: the record can come from a section that imports its
          -- type, or from a file that does ('membersOutOfScope').
          memberByType (/= Constructor) projL >>= \ case
            [] -> project id
            fields -> project id `orElseFirst` project (meaningOnly projL (map fst fields))
         where
         project :: (forall r. Check r -> Check r) -> Check (Expr Resolved, Type' Resolved)
         project asField = do
          -- Handling this similar to App.
          --
          -- 1.
          (rl, pt) <- asField (resolveTerm projL)
          t <- instantiate pt

          -- 2. - 5.
          (res, rt) <- matchFunTy (ExpectAppArgContext True rl) rl t [projE]

          re <-
            case res of
              [re'] -> pure re'
              -- Unreachable invariant: we pass the singleton [projE] above, and
              -- every 'matchFunTy' branch returns exactly one resolved expr per
              -- argument (zip3 traversals; error branches 'traverse inferExpr args';
              -- Check nondeterminism forks whole computations, never concatenates
              -- result lists), so the singleton match always succeeds (see
              -- specs/as-built/tc-soundness.md).
              -- Fail strictly at the site rather than 'pure $ error ...', which
              -- would plant a lazy bottom inside the returned 'Proj' node that
              -- detonates arbitrarily far away (eval/nlg/serialization).
              _ -> error "internal error in matchFunTy: projection expected exactly one resolved argument"

          pure (Proj projAnn re rl, rt)
    Var ann n -> do
      (r, pt) <- resolveTerm n
      t <- instantiate pt
      pure (Var ann r, t)
    Lam ann givens e -> do
      (rgivens', rargts, extends) <- inferLamGivens givens
      (re, te, rgivens) <- extendKnownMany extends $ do
        (re, te) <- inferExpr e
        -- We have to resolve NLG annotations now, as the 'Lam' brings new
        -- variables into scope.
        rgivens <-
          -- See Note [Adding type information to all binders]
          traverse resolvedType rgivens'
            >>= nlgGivenSig
        nlgRe <- nlgExpr re
        pure (nlgRe, te, rgivens)
      pure (Lam ann rgivens re, fun_ rargts te)
    App ann n es -> inferApp Nothing ann n es
    Phrase ann es -> do
      env <- ask
      case phraseOutcome env ann es of
        PhraseReads e -> inferExpr' expected e
        PhraseUnreadable err -> do
          addError err
          t <- fresh (NormalName "phrase")
          pure (Phrase ann [], t)
    AppNamed ann n nes _morder -> do
      (rn, pt) <- resolveTerm n
      t <- instantiate pt
      (ornes, rt) <- inferAppNamed rn t nes
      let (order, rnes) = unzip ornes
      pure (AppNamed ann rn rnes (Just order), rt)
    IfThenElse ann e1 e2 e3 -> do
      v <- fresh (NormalName "ifthenelse")
      re <- checkIfThenElse ExpectIfBranchesContext ann e1 e2 e3 v
      pure (re, v)
    MultiWayIf ann es e -> do
      v <- fresh (NormalName "multiwayif")
      givenContractType expected v
      re <- checkMultiWayIf ann es e v
      pure (re, v)
    Regulative ann d -> inferRegulative expected ann d
    Consider ann e branches -> do
      v <- fresh (NormalName "consider")
      re <- checkConsider ExpectConsiderBranchesContext ann e branches v
      pure (re, v)
--    ParenExpr ann e -> do
--      (e', t) <- inferExpr e
--      pure (ParenExpr ann e', t)
    Lit ann l -> do
      t <- inferLit l
      pure (Lit ann l, t)
    List ann es -> do
      v <- fresh (NormalName "list")
      res <- traverse (\ e -> checkExpr ExpectHomogeneousListContext e v) es
      pure (List ann res, list v)
    Where ann e ds -> do
      let
        preScanDecl = mapMaybeM scanTyDeclLocalDecl
        scanDecl = mapMaybeM inferTyDeclLocalDecl
        scanFuns = mapMaybeM scanFunSigLocalDecl

      (rds, extends, mixfixAdds) <- withScanTypeAndSigEnvironment preScanDecl scanDecl scanFuns ds \rdecides -> do
        (rds, extends) <- unzip <$> traverse inferLocalDecl ds
        pure (rds, extends, buildMixfixRegistry rdecides)
      (re, t) <- withExtraMixfix mixfixAdds $
        extendKnownMany (dedupCheckInfos (concat extends)) $ inferExpr e
      pure (Where ann re rds, t)
    LetIn ann ds e -> do
      let
        preScanDecl = mapMaybeM scanTyDeclLocalDecl
        scanDecl = mapMaybeM inferTyDeclLocalDecl
        scanFuns = mapMaybeM scanFunSigLocalDecl

      (rds, extends, mixfixAdds) <- withScanTypeAndSigEnvironment preScanDecl scanDecl scanFuns ds \rdecides -> do
        (rds, extends) <- unzip <$> traverse inferLocalDecl ds
        pure (rds, extends, buildMixfixRegistry rdecides)
      (re, t) <- withExtraMixfix mixfixAdds $
        extendKnownMany (dedupCheckInfos (concat extends)) $ inferExpr e
      pure (LetIn ann rds re, t)
    Event ann ev -> do
      (ev', ty) <- inferEvent ev
      pure (Event ann ev', ty)
    Percent ann e -> do
      e' <- checkExpr ExpectPercentArgumentContext e number
      pure (Percent ann e', number)
    Fetch ann e -> do
      dsFun <- desugarUnaryOpToFunction (rawName fetchName) g ann e
      inferOperatorApp (prefixOperand ann) dsFun
    Env ann e -> do
      dsFun <- desugarUnaryOpToFunction (rawName envName) g ann e
      inferOperatorApp (prefixOperand ann) dsFun
    Post ann e1 e2 e3 -> do
      e1' <- checkExpr ExpectPostUrlContext e1 string
      e2' <- checkExpr ExpectPostHeadersContext e2 string
      e3' <- checkExpr ExpectPostBodyContext e3 string
      pure (Post ann e1' e2' e3', string)
    Concat ann es -> do
      res <- traverse (\ e -> checkExpr ExpectConcatArgumentContext e string) es
      pure (Concat ann res, string)
    AsString ann e -> do
      -- AsString can accept any primitive type and convert it to string
      (re, te) <- inferExpr e
      unless (isStringCoercible te) $
        addError (TypeMismatch ExpectAsStringArgumentContext string te)
      pure (AsString ann re, string)
    Breach ann mParty mReason -> do
      -- Breach is a terminal clause that represents a contract breach
      partyT <- fresh (NormalName "party")
      actionT <- fresh (NormalName "action")
      mParty' <- traverse (\p -> checkExpr ExpectRegulativePartyContext p partyT) mParty
      mReason' <- traverse (\r -> checkExpr ExpectBreachReasonContext r string) mReason
      pure (Breach ann mParty' mReason', contract partyT actionT)
    Refuse ann msg -> do
      -- REFUSE is an expression AT ANY TYPE. That is not a special typing rule:
      -- 'checkExpr' falls through to infer-then-'expect'
      -- (see the catch-all of 'checkExpr' below), and a fresh inference
      -- variable unifies with whatever type the context expects. So a refusal
      -- can sit in an OTHERWISE arm of a NUMBER-valued decision and equally in
      -- one at a user-declared record type.
      --
      -- ('Breach' is NOT the model for this: it returns a concrete
      -- @CONTRACT party action@ built from two fresh variables.)
      rmsg <- checkExpr ExpectRefuseMessageContext msg string
      t <- fresh (NormalName "refused")
      pure (Refuse ann rmsg, t)
    Inert ann txt ctx -> do
      -- Inert elements are grammatical scaffolding with context-aware evaluation
      -- In AND context: True (identity), in OR context: False (identity)
      pure (Inert ann txt ctx, boolean)

isStringCoercible :: Type' Resolved -> Bool
isStringCoercible ty = case ty of
  InfVar{} -> True
  TyApp _ tyRef [] ->
    let t = nameToText (getName tyRef)
    in t `elem` ["NUMBER", "STRING", "BOOLEAN", "DATE"]
  _ -> False

-- | Check if a type is a primitive type with infinitely many values.
-- Used to skip pattern exhaustiveness/redundancy analysis for CONSIDER expressions
-- on primitive types, since the analysis is designed for algebraic data types
-- with a finite, known set of constructors.
isPrimitiveType :: Type' Resolved -> Bool
isPrimitiveType ty = case ty of
  InfVar{} -> False  -- Unknown type, don't skip analysis
  TyApp _ tyRef [] ->
    let t = nameToText (getName tyRef)
    -- NUMBER and STRING have infinitely many literal values
    -- DATE also has many values that can't be enumerated
    -- BOOLEAN has only TRUE/FALSE so analysis works correctly for it
    in t `elem` ["NUMBER", "STRING", "DATE"]
  _ -> False

inferEvent :: Event Name -> Check (Event Resolved, Type' Resolved)
inferEvent (MkEvent ann party action timestamp atFirst) = do
  partyT <- fresh (NormalName "party")
  actionT <- fresh (NormalName "action")
  party' <- checkExprExact ExpectRegulativePartyContext party partyT
  action' <- checkExprExact ExpectRegulativeActionContext action actionT
  timestamp' <- checkExpr ExpectRegulativeTimestampContext timestamp number
  pure (MkEvent ann party' action' timestamp' atFirst, event partyT actionT)

-- | The goal here is to not just infer the type of the named application,
-- but also to determine the order in which the arguments are actually being
-- supplied. This ordering is returned as well (and then stored in the
-- AST after type-checking, to be used by the evaluator).
--
inferAppNamed :: Resolved -> Type' Resolved -> [NamedExpr Name] -> Check ([(Int, NamedExpr Resolved)], Type' Resolved)
inferAppNamed r (Fun _ onts t) nes = do
  ornes <- supplyAppNamed r (zip [0 ..] onts) nes
  pure (ornes, t)
inferAppNamed r t _nes = do
  addError (IllegalAppNamed r t)
  v <- fresh (NormalName "v")
  pure ([], v) -- TODO: This is unnecessarily lossy. We could still check the expressions and treat all names as out of scope.

supplyAppNamed :: Resolved -> [(Int, OptionallyNamedType Resolved)] -> [NamedExpr Name] -> Check [(Int, NamedExpr Resolved)]
supplyAppNamed _r []   [] = pure []
supplyAppNamed  r onts [] = do
  addError (IncompleteAppNamed r (snd <$> onts))
  pure []
supplyAppNamed  r onts (MkNamedExpr ann n e : nes) = do
  (i, rn, t, onts') <- findOptionallyNamedType n onts
  re <- checkExpr (ExpectNamedArgContext r rn) e t
  rnes <- supplyAppNamed r onts' nes
  pure ((i, MkNamedExpr ann rn re) : rnes)

findOptionallyNamedType :: Name -> [(Int, OptionallyNamedType Resolved)] -> Check (Int, Resolved, Type' Resolved, [(Int, OptionallyNamedType Resolved)])
findOptionallyNamedType n [] = do
  -- Check if this is a computed field that was stripped during desugaring
  cfMap <- asks (.computedFields)
  let rn' = rawName n
  case [() | (_recRn, flds) <- Map.toList cfMap, Set.member rn' flds] of
    (_ : _) -> addError (SuppliedComputedField n)
    []      -> pure ()
  v <- fresh (NormalName "v")
  -- An input of the thing that is called, which no IMPORT can bring in.
  rn <- outOfScopeUnless n v Nothing
  pure (0, rn, v, [])
findOptionallyNamedType n ((i, MkOptionallyNamedType _ (Just n') t) : onts)
  | rawName n == rawName (getOriginal n') = do
    rn <- ref n n'
    pure (i, rn, t, onts)
findOptionallyNamedType n (ont : onts) = do
    (i, rn, t, onts') <- findOptionallyNamedType n onts
    pure (i, rn, t, ont : onts')

-- | The second 'ExpectationContext' is the one a WHEN pattern is checked in
-- against the scrutinee's type (see 'checkConsider').
checkBranch :: ExpectationContext -> ExpectationContext -> Type' Resolved -> Type' Resolved -> Branch Name -> Check (Branch Resolved)
checkBranch ec patternEc tscrutinee tresult (MkBranch ann' (When ann pat) e)  = do
  (rpat', extends) <- checkPattern patternEc pat tscrutinee
  (rpat, re) <- extendKnownMany extends do
    re' <- checkExpr ec e tresult
    (,)
      -- See Note [Adding type information to all binders]
      <$> (traverse resolvedType =<< nlgPattern rpat')
      <*> nlgExpr re'
  pure $ MkBranch ann' (When ann rpat) re
checkBranch ec _patternEc _tscrutinee tresult (MkBranch ann' (Otherwise ann) e) = do
  re <- checkExpr ec e tresult
  MkBranch ann' (Otherwise ann)
    -- We have to resolve NLG annotations now because
    -- bound variables are brought into scope.
    -- In the 'Otherwise' case, there are no new variables, but
    -- for consistency, we still resolve the NLG annotations now.
    <$> nlgExpr re

checkPattern :: ExpectationContext -> Pattern Name -> Type' Resolved -> Check (Pattern Resolved, [CheckInfo])
checkPattern ec p t = checkPatternAt (Just t) ec p t

-- | 'checkPattern', where the slot that a pinned value is refused against (R7)
-- may differ from the type the pattern is unified with. The tail of a
-- @FOLLOWED BY@ is unified with the list its head makes, and its own head is
-- refused against the element type of the slot the whole list fills.
checkPatternAt :: Maybe (Type' Resolved) -> ExpectationContext -> Pattern Name -> Type' Resolved -> Check (Pattern Resolved, [CheckInfo])
checkPatternAt slot ec p t = errorContext (WhileCheckingPattern p) do
  (rp, rt, extend) <- inferPatternAt slot p
  -- R7: when R1 turned a bare name into a reference, the slot's own
  -- expectation context ("the 2nd input of function Pay is expected to be
  -- ...") is the wrong sentence: the reader needs to be told that the name
  -- was READ AS A REFERENCE, and that there are two ways to fix it. A
  -- rewritten @PatApp n []@ is the only pattern that comes back as a
  -- 'PatExpr' it did not go in as, so the test is local and cheap.
  ec' <- case (p, rp) of
    (PatApp _ n [], PatExpr _ _) -> do
      inAction <- inActionPattern
      pure (if inAction then ExpectActionPatternReferenceContext n else ec)
    _ -> pure ec
  expect ec' t rt
  pure (rp, extend)

-- Note: PatVar doesn't really get produced by the parser. We replace
-- PatApps that are not in scope with PatVar applications here in the
-- scope and type checker.
inferPattern :: Pattern Name -> Check (Pattern Resolved, Type' Resolved, [CheckInfo])
inferPattern = inferPatternAt Nothing

-- | 'inferPattern', for a pattern that fills a slot of the given type, where
-- the type is known. A pinned value in an argument slot of a regulative action
-- is refused when the slot holds a function (R7), whatever the value's own type
-- turns out to be: a name defined further down the file has no type yet when
-- the action is checked, and the slot is what says it cannot be compared.
inferPatternAt :: Maybe (Type' Resolved) -> Pattern Name -> Check (Pattern Resolved, Type' Resolved, [CheckInfo])
inferPatternAt _slot g@(PatVar _ann n)      = errorContext (WhileCheckingPattern g) do
  inferPatternVar n
inferPatternAt slot g@(PatApp ann n [])   = errorContext (WhileCheckingPattern g) do
  -- R1 lives here. Outside a regulative action this is the old behaviour
  -- verbatim: try the constructor reading, else bind a fresh name. Inside
  -- one, 'actionNameReading' decides, and a name that resolves to something
  -- becomes a reference instead of silently shadowing it.
  pos <- asks (.actionPatternPos)
  ofSlot <- constructorsOfSlot slot n
  case pos of
    NotInActionPattern -> asBinder
    _ | not (null ofSlot) -> asBinder
    _ -> actionNameReading n >>= \ case
      ReadsAsConstructor              -> asBinder
      ReadsAsConstructorShadowingTerm -> asBinder
      ReadsAsBinder           -> asBinder
      ReadsAsLexicalReference -> keepAsPlaceholder pos (unlessOverloadedFunctions pos (asReference pos))
      ReadsAsOuterReference
        -- R5: a notice, never a request. Argument position only — a bare
        -- action NAME denoting a module-level action is the ordinary idiom
        -- at the head, and the head's declared type already catches a
        -- mis-capture.
        --
        -- Written after the reference is checked, and only along an outcome
        -- in which that check found no error. The notice says the name
        -- "refers to" the thing; beside an error that says the checker could
        -- not choose between two things of that spelling, or that the thing
        -- cannot be compared, it would say the opposite. It names the thing
        -- the reference resolved to, read off the checked pattern: a name
        -- that has several meanings is resolved by type, and the first of
        -- them is not necessarily the one the rule uses.
        | pos == InActionArgument ->
            keepAsPlaceholder pos $
              unlessOverloadedFunctions pos $
                asReference pos `afterIfClean` \ (rpat, _, _) -> case rpat of
                  PatExpr _ (App _ r []) -> addError (ActionPatternReference n (getOriginal r))
                  _                      -> pure ()
        | otherwise -> asReference pos
  where
    -- An argument that names a function, or another value that cannot be
    -- compared, is refused, and the rule is wrong however its later parts read.
    -- Where the place the argument fills holds a value that can be compared, a
    -- number say, the author's name is still a name for that value, as it is
    -- when nothing is refused: a use of it in the @PROVIDED@ or after @HENCE@ is
    -- that value. Without the binding the name would find what it was refused
    -- as, and whatever else has its spelling, and report a choice between them,
    -- and the operator it is compared by would be reported as a choice of its
    -- own: the refusal is the one error.
    --
    -- The name is bound whatever it is refused as and whatever has its spelling
    -- (a field of a record, a function of the file, a rule's input or a @WHERE@
    -- local, an imported function), but only where the type of the place is
    -- settled and holds no function. Where it holds a function, a list of
    -- functions, or a type that is still a variable, the name the author
    -- wrote is as likely the function itself, and a binding at the place's type
    -- would be a second candidate of the function's own type: the name would be
    -- reported as a choice between the two wherever it is used again, and a
    -- later argument that repeats it would be refused against the binding. The
    -- name is left as it was refused.
    --
    -- This changes what the rest of the rule reports, and not whether this
    -- pattern is refused: the binding is added only to an outcome that already
    -- carries the refusal.
    keepAsPlaceholder pos m
      | pos == InActionArgument =
          afterIfReported isRefusedAsNotComparable m \ (rpat, patTy, extends) -> do
            comparable <- maybe (pure False) settledAndComparableNow slot
            if not comparable
              then pure (rpat, patTy, extends)
              else do
                rn <- def n
                pure (rpat, patTy, extends <> [makeKnown rn (KnownTerm patTy Local)])
      | otherwise = m

    isRefusedAsNotComparable = \ case
      ActionPatternNotComparable {}      -> True
      ActionPatternNotComparableNames {} -> True
      ActionPatternNotComparableSlot {}  -> True
      ActionPatternNotComparableHolds {} -> True
      _                                  -> False

    -- In an argument slot, a name that has more than one meaning other than a
    -- field selector, and only functions among them (the prelude's two @max@),
    -- is refused as a function: no function can be compared, so which of them
    -- the name means does not matter, and resolving the reference would report
    -- an ambiguity between them that matters to nobody. A name with one
    -- function is resolved as any name is, and refused where the pattern is
    -- checked; a name with any meaning that is not a function reads as before.
    unlessOverloadedFunctions pos ifNot
      | pos == InActionArgument = actionArgumentOverloadedFunctions n >>= \ case
          []  -> ifNot
          fns -> refuseFunctions fns
      | otherwise = ifNot

    -- One error, whichever function the name is: the pattern stands at a
    -- fresh type, as in 'inferPattern' for a 'PatExpr' that is not
    -- comparable, and refers to the first of them.
    refuseFunctions fns@((u, o, t, tk) : _) = do
      tys <- traverse (\ (_, o', ty, _) -> (o',) <$> applySubst (withoutForall ty)) fns
      addError (ActionPatternNotComparableNames n tys)
      n' <- setAnnResolvedType t (Just tk) n
      resPat <- setAnnResolvedType t Nothing
        (PatExpr (wrapperAnno ann) (Var (soleHoleAnno ann) (Ref n' u o)))
      patTy <- fresh (NormalName "p")
      pure (resPat, patTy, [])
    refuseFunctions [] = reference

    -- A reference reads exactly as the explicit @EXACTLY@ form always did.
    -- The two annotations are deliberately different: see
    -- Note [Hole arity of a synthesised reference].
    reference = inferPatternAt slot (PatExpr (wrapperAnno ann) (Var (soleHoleAnno ann) n))

    -- In an argument slot a field of the action is a placeholder, so the
    -- reference is to the name's other meanings, as 'actionNameReading' reads
    -- it: a selector is not among the candidates it resolves among. Otherwise
    -- a field beside a name of another type is reported as an ambiguity that
    -- lists the field, between two things of which the checker has already
    -- chosen the second. At the head a selector still counts.
    asReference pos
      | pos == InActionArgument = withoutSelectorsNamed n reference
      | otherwise               = reference
    asBinder    = inferPatternApp slot ann n [] `orElse` inferPatternVar n
inferPatternAt slot g@(PatApp ann n ps)   = errorContext (WhileCheckingPattern g) do
  -- R1, applied form. @MUST `pay invoice` (`fee for` tier)@ — a head that
  -- names something in scope which is NOT a data constructor cannot be a
  -- pattern at all ('resolveConstructor' would refuse it); read the whole
  -- thing as an expression ('patternAsExpr'): an application written with @OF@
  -- as the application it says, and one written without as the type checker
  -- reads that text anywhere in an expression, where a rule's words in it make a
  -- call of the rule.
  --
  -- Without this the expression reading is unreachable for a parenthesised
  -- application: R2 has the parser try the pattern reading first, and
  -- @(`payment by` Alice 1500)@ IS a well-formed pattern syntactically, so
  -- the parser commits to it and the checker then rejects a head that is not
  -- a constructor. @jl4/examples/legal/ceo-performance-award.l4@ has such
  -- sites, which the sweep of EXACTLY would otherwise break.
  --
  -- A head that is a constructor, or a field selector in an argument, or names
  -- nothing, stays with 'inferPatternApp', and a call of a rule that starts
  -- with it is refused there (spec, Limits of this change).
  --
  -- This turns an error into a meaning, never one meaning into another: the
  -- same text was refused outright before. The meaning it gives a juxtaposed
  -- application whose head is a function typed through a type synonym is the
  -- one that #1148 reports for the same text in an expression.
  pos <- asks (.actionPatternPos)
  ofSlot <- constructorsOfSlot slot n
  reading <- if pos == NotInActionPattern || not (null ofSlot) then pure ReadsAsConstructor else actionNameReading n
  -- The 'PatExpr' wrapper gets an annotation of its own; @e@ keeps @ann@ for
  -- an @OF@ application, whose holes match 'App' field for field, and gets
  -- 'phraseAnno' for a juxtaposed one. Note [Hole arity of a synthesised
  -- reference].
  -- No R5 notice on this path, and the reason is the notice's own text. It
  -- says the name "refers to X rather than introducing a new name of its own",
  -- and offers a placeholder as the alternative — both of which are false of an
  -- APPLIED head, which could never have introduced a name or matched anything
  -- (it was refused outright before, "I could not find a definition"), and
  -- such a notice would have no hazard behind it.
  case (reading, patternAsExpr (PatApp ann n ps)) of
    (ReadsAsLexicalReference, Just e)  -> inferPatternAt slot (PatExpr (wrapperAnno ann) e)
    (ReadsAsOuterReference, Just e)    -> inferPatternAt slot (PatExpr (wrapperAnno ann) e)
    _                                  -> inferPatternApp slot ann n ps
inferPatternAt slot g@(PatCons ann p1 p2) = errorContext (WhileCheckingPattern g) do
  -- When the pattern fills a slot that holds a list, the head fills a slot of
  -- the list's element type, and R7 refuses a pinned value against that slot
  -- as it does for an argument of its own. The tail fills the list's slot.
  elementSlot <- maybe (pure Nothing) listElementNow slot
  (rp1, rt1, extend1) <- descendActionPattern (inferPatternAt elementSlot p1)
  let listType = list rt1
  (rp2, extend2) <- descendActionPattern (checkPatternAt slot ExpectConsArgument2Context p2 listType)

  -- Allows us to hover over the 'FOLLOWED BY',
  -- giving us a type signature.
  patCons <- setAnnResolvedType listType Nothing (PatCons ann rp1 rp2)
  pure (patCons, listType, extend1 <> extend2)
inferPatternAt slot g@(PatExpr ann expr) = errorContext (WhileCheckingPattern g) do
  -- R3: an @EXACTLY@ written inside a deontic action is now redundant, and
  -- says so. The keyword is read back off the concrete syntax because R2's
  -- bare parenthesised expression produces the very same 'PatExpr'.
  --
  -- The forms that say the keyword cannot be dropped are given before the
  -- check of what is pinned; the form that says nothing is broken is given by
  -- 'checkActionPattern' once the whole action has checked: see
  -- 'warnDeprecatedExactly' and 'warnDropExactly'.
  warnDeprecatedExactly ann expr pinned
  where
    pinned = do
      pos <- asks (.actionPatternPos)
      -- 'leaveActionPattern': below this point we are in an EXPRESSION, which may
      -- contain a @CONSIDER@ whose branch patterns are ordinary patterns (R6).
      (rexpr, ty) <- leaveActionPattern (inferExpr expr)
      -- R7, second error: a pinned value is matched by
      -- EQUALITY, and a function has none. Both spellings land here — the
      -- reference R1 synthesised and the @EXACTLY@ an author wrote — so refusing
      -- it once here covers both, and covers it at @l4 check@ rather than at the
      -- first @#TRACE@, where it arrived as "trying to check equality on types
      -- that do not support it" with nothing to say which name was at fault.
      -- Argument position only: at the head a function-typed action already fails
      -- the action type the rule is declared to have, and that message is the
      -- better one.
      --
      -- The pattern then stands in the slot at a type of its own, not at the
      -- function's: 'checkPattern' unifies the pattern's type with the slot's, and
      -- a function in a slot that is not a function's would report a second error
      -- for the same mistake. The annotation keeps the function's type, which is
      -- what the name has.
      --
      -- Whether the type is a function's is read as it stands now, after the
      -- substitution so far and through type synonyms: a name defined as a lambda
      -- has a type that is an inference variable until it is solved, and
      -- @DECLARE Pricer IS A FUNCTION FROM NUMBER TO NUMBER@ is a function type
      -- under another name.
      tyNow <- applySubst ty
      pinnedFunction <- if pos == InActionArgument then isFunctionTypeNow tyNow else pure False
      --
      -- The slot's own type is read the same way, for a value whose own type
      -- does not hold a function but still has an unsolved variable in it. A name
      -- defined LOWER in the file than the rule, with no signature, is such a
      -- value, and so is a list or a @MAYBE@ made of one (@LIST bump@, @JUST
      -- bump@): its type has no function in it yet when the action is checked,
      -- so its own type says nothing. But if the slot holds a function where the
      -- unsolved variable stands, so would whatever fits it, and no function can
      -- be compared.
      --
      -- The two types are walked together ('unsolvedStandsWhereSlotHolds'): the
      -- refusal is for a value whose known part fits the slot. A value whose
      -- known part does not, @NOTHING@ in a slot that holds a function, goes to
      -- unification, which reports the type mismatch it is. A value whose type is
      -- fully known is judged by that type: a function, or a type that holds one,
      -- is refused as above, and any other type goes to unification.
      --
      -- So @NOTHING@ in a slot that is a @MAYBE@ of a function, and an empty
      -- @LIST@ in a slot that is a @LIST@ of functions, whose element type is
      -- unsolved, are refused, though they would compare.
      slotType <- traverse applySubst (guard (pos == InActionArgument) *> slot)
      --
      -- A value of a type that holds a function, a @LIST OF@ functions, is not
      -- comparable either: comparing two lists compares their elements.
      pinnedHolds <- if pos == InActionArgument && not pinnedFunction then holdsFunctionNow tyNow else pure False
      -- Beside either of those the value is already refused, and once is enough.
      slotRefuses <- if pinnedFunction || pinnedHolds
        then pure False
        else maybe (pure False) (unsolvedStandsWhereSlotHolds tyNow) slotType
      let notComparable = pinnedFunction || pinnedHolds || slotRefuses
      when (pinnedFunction || pinnedHolds) $ do
        shown <- declaredTypeOf rexpr tyNow
        addError $ (if pinnedFunction then ActionPatternNotComparable else ActionPatternNotComparableHolds) rexpr shown
      forM_ (guard slotRefuses *> slotType) \ st ->
        addError (ActionPatternNotComparableSlot rexpr st)
      resPatExpr <- setAnnResolvedType ty Nothing (PatExpr ann rexpr)
      patTy <- if notComparable then fresh (NormalName "p") else pure ty
      pure (resPatExpr, patTy, [])
inferPatternAt _slot g@(PatLit ann lit) = errorContext (WhileCheckingPattern g) do
  ty <- inferLit lit
  resPatLit <- setAnnResolvedType ty Nothing (PatLit ann lit)
  pure (resPatLit, ty, [])

inferPatternVar :: Name -> Check (Pattern Resolved, Type' Resolved, [CheckInfo])
inferPatternVar n = do
  rn <- def n
  rt <- fresh (NormalName "p")
  let
    patVar =
      PatVar
        (mkAnno [mkHoleWithSrcRange rn])
        rn
  pure (patVar, rt, [makeKnown rn (KnownTerm rt Local)])

inferPatternApp :: Maybe (Type' Resolved) -> Anno -> Name -> [Pattern Name] -> Check (Pattern Resolved, Type' Resolved, [CheckInfo])
inferPatternApp slot ann n ps = do
  -- We are employing a similar strategy as in the App case for expressions.
  --
  -- 1.
  ofSlot <- constructorsOfSlot slot n
  (rn, pt) <- (if null ofSlot then id else meaningOnly n ofSlot) (resolveConstructor n)
  t <- instantiate pt
  -- A constructor in the arguments that is found by the type of its place
  -- needs that type before it is read.
  byType <- Extra.anyM (fmap (not . null) . memberByType (== Constructor)) (foldMap patternHeads ps)
  givenToHead byType slot t (length ps)

  -- 2. - 5.
  (rps, rt, extend) <- matchPatFunTy slot rn t ps

  ann' <- setAnnResolvedType rt (Just Constructor) ann

  pure (PatApp ann' rn rps, rt, extend)

-- | The constructors of this name that belong to the type of the slot a pattern
-- fills and are not in scope here ('membersOutOfScope'). A pattern is about a
-- value, and the value's type says which constructors it can have, so such a
-- name is that constructor. Read as a new name instead, as a name that nothing
-- defines is, it would match every value: @WHEN Red@ would be true of @Green@.
--
-- Where the type of the slot is not known yet, as that of the input of a
-- function given to @filter@ is not, they are the constructors of this name in
-- reach, unless one is in scope. That is how the name reads where the IMPORT is
-- at the top of the file. If the type turns out to be another, the check of the
-- pattern against it reports it.
constructorsOfSlot :: Maybe (Type' Resolved) -> Name -> Check [Unique]
constructorsOfSlot slot n =
  memberByType (== Constructor) n >>= \ case
    [] -> pure []
    members -> traverse expandHeadNow slot >>= \ case
      Just (TyApp _ r _)   -> pure [ u | (u, t) <- members, makes (getUnique r) (snd (peelForall t)) ]
      Just (InfVar _ _ _)  -> notYetKnown members
      Nothing              -> notYetKnown members
      _                    -> pure []
  where
    -- In an action, a name that means anything in scope is that thing
    -- ('actionNameReading').
    notYetKnown members = do
      env <- ask
      let meanings = [ entity | u <- Map.findWithDefault [] (rawName n) env.environment, Just (_, entity) <- [Map.lookup u env.entityInfo] ]
          settles = \ case
            KnownTerm _ Constructor -> True
            _                       -> env.actionPatternPos /= NotInActionPattern
      pure if any settles meanings then [] else map fst members

    makes r = \ case
      Fun _ _ t   -> makes r t
      TyApp _ r' _ -> getUnique r' == r
      _           -> False

-- | The names a pattern applies or consists of, at any depth.
patternHeads :: Pattern Name -> [Name]
patternHeads = \ case
  PatApp _ n ps   -> n : foldMap patternHeads ps
  PatCons _ p1 p2 -> patternHeads p1 <> patternHeads p2
  _               -> []

-- | The head of a regulative action is a constructor applied to arguments, and
-- the type its slot holds is known ('checkActionPattern'): unify the type the
-- constructor makes with it, before the arguments are read, all or nothing
-- ('unifyOrLeaveAlone'). A variable of the constructor is then what the slot
-- makes of it, as it is for the arguments of a constructor within the pattern
-- ('argumentSlots'), and a name that is refused as a function can be kept as a
-- placeholder where its field's type is that variable.
--
-- Only the head does it, and only where its slot is a type and not a variable
-- that nothing has bound, which is the rule's own action when it is not told its
-- type. A head that does not fit is not unified at all, and its error is the one
-- it was: the check that follows the pattern reports it.
--
-- Any other constructor pattern does it where the flag says that its arguments
-- need it ('inferPatternApp').
givenToHead :: Bool -> Maybe (Type' Resolved) -> Type' Resolved -> Int -> Check ()
givenToHead needed slot t nargs = do
  pos <- asks (.actionPatternPos)
  case (slot, t) of
    (Just s, Fun _ onts rt) | pos == AtActionHead || needed, length onts == nargs -> do
      s' <- walkHead s
      case s' of
        InfVar {} -> pure ()
        _         -> void (unifyOrLeaveAlone s' rt)
    _ -> pure ()

-- | pattern tree, vaguely adapted from lower your guards
data PatTree' i n
  = PatOr (PatTree' i n) (PatTree' i n)
  -- ^ choice between two pattern trees
  | PatLeaf (Branch n)
  -- ^ select RHS
  | PatAnd (Guard i n) (PatTree' i n)
  -- ^ a constructor name that must be matched
  | PatNoBranches
  deriving stock (Eq, Show, Generic, Functor)

-- | simplified guard type
data Guard i n
  = MkGuard
  { info :: i
  , binding :: n
  , constructor :: n
  , constructorArgs :: [n] }
  deriving stock (Eq, Show, Generic, Functor)

type PatTree = PatTree' Info

desugarBranches :: Expr Resolved -> [Branch Resolved] -> Check (Resolved, PatTree Resolved)
desugarBranches scrut nebs = do
  v <- case scrut of
    Var _ x -> pure x
    _ -> newPatName
  res <- case nebs of
    [] -> pure PatNoBranches
    _ -> flip evalStateT mempty $ foldr1 PatOr <$> traverse (desugarBranch v) nebs
  pure (v, res)
 where
  desugarBranch :: Resolved -> Branch Resolved -> StateT VarEnv Check (PatTree Resolved)
  desugarBranch v  = \ case
    b@(MkBranch _ (When _ p) _) -> do
      foldr PatAnd (PatLeaf b) <$> desugarPat v p
    b@(MkBranch _ (Otherwise {}) _) -> pure (PatLeaf b)

  newPatName = do
    unq <- newUnique
    let rn = NormalName "patvar"
        n = MkName emptyAnno rn
    pure $ Def unq n

  -- NOTE: if there's no scrutinee, we create a new variable that is then putas the scrutinee.
  -- So: WHEN Foo Bar THEN expr essentially becomes WHEN Foo bar THEN CONSIDER bar WHEN Bar THEN expr

  desugarPat :: Resolved -> Pattern Resolved -> StateT VarEnv Check [Guard Info Resolved]
  desugarPat scrut' = \ case
    PatApp ((.extra.resolvedInfo) -> Just info) c ps ->
      Map.lookup (getUnique c) <$> get >>= \ case
        Just existingVars -> do
          pats <- getAp $ flip foldMap (zip existingVars ps) \(var, p) -> Ap do
            desugarPat var p

          pure (MkGuard info scrut' c existingVars : pats)

        Nothing -> do
          (vs, pats) <- getAp $ flip foldMap ps \p -> Ap do
            n <- lift newPatName
            guards <- desugarPat n p
            pure ([n], guards)

          modify' (Map.insert (getUnique c) vs)
          pure (MkGuard info scrut' c vs : pats)

    -- NOTE: this second case is very similar to the one for PatApp, because Cons in general is basically a PatApp
    PatCons ((.extra.resolvedInfo) -> Just info) ph pt ->
      Map.lookup consUnique <$> get >>= \ case
        Just [nh, nt] -> do
          ph' <- desugarPat nh ph
          pt' <- desugarPat nt pt
          pure (MkGuard info scrut' consRef [nh, nt] : ph' <> pt')

        _p -> assert (isNothing _p) do
          nh <- lift newPatName
          nt <- lift newPatName
          ph' <- desugarPat nh ph
          pt' <- desugarPat nt pt
          modify' (Map.insert consUnique [nh, nt])
          pure (MkGuard info scrut' consRef [nh, nt] : ph' <> pt')

    PatVar _ _ -> pure []
    PatExpr _ _ -> pure []
    PatLit _ _ -> pure []
    -- This wildcard fires only for a PatApp/PatCons whose anno lacks
    -- 'resolvedInfo'. That requires a RANGELESS anno: 'setAnnResolvedType'
    -- routes through 'withRange', which is a silent no-op when the anno has no
    -- 'SrcRange'. The parser stamps ranges on pattern annos, so surface syntax
    -- is not expected to reach this (no test pins that). Any future stage that
    -- synthesizes CONSIDER branches with 'emptyAnno' would land here — the
    -- root cause would be the missing range, not missing type information.
    _ -> error "fatal internal error: expected type information but didn't get any"

type VarEnv = Map Unique [Resolved]

-- | replace 'Info' with the names of the constructors that the type has
concretizeInfo :: Map Unique [n] ->  PatTree n -> PatTree' [n] n
concretizeInfo cmap = \case
 PatOr t1 t2 -> PatOr (concretizeInfo cmap t1) (concretizeInfo cmap t2)
 PatLeaf e -> PatLeaf e
 PatNoBranches -> PatNoBranches
 PatAnd (MkGuard i b n ns) t -> case i of
   TypeInfo ty _
     | TyApp _ r _ <- ty
     , Just cs <- Map.lookup (getUnique r) cmap
     -> PatAnd (MkGuard cs b n ns) (concretizeInfo cmap t)
   _ -> PatAnd (MkGuard [] b n ns) (concretizeInfo cmap t)

data Refinement n
  = RefineConj (Refinement n) (Constr n)
  | RefineDisj (Refinement n) (Refinement n)
  | RefineTop
  | RefineBottom
  deriving stock (Eq, Show, Generic, Functor)

-- a constraint
data Constr n
  = IsEq n n [n]
  -- ^ in that order:
  -- - the expression that is scrutinized (most often a Var)
  -- - the constructor
  -- - the variables that are scrutinized when scrutinizing this constructor's arguments
  | IsNotEq n n [n] [n]
  -- ^ in that order:
  -- - the expression that is scrutinized (most often a Var)
  -- - the constructor
  -- - the variables that are scrutinized when scrutinizing this constructor's arguments
  -- - the other constructors of the type that this constraint is about
  deriving stock (Eq, Ord, Show, Generic, Functor, Foldable)

-- this is suposed to generate the "unconvered" set, i.e. the
-- values that are not covered by the pattern tree
uncoverRefinement :: PatTree' [n] n -> Refinement n
uncoverRefinement = uncoverRefinementWith RefineTop

uncoverRefinementWith :: Refinement n -> PatTree' [n] n -> Refinement n
uncoverRefinementWith tau = \case
  PatLeaf _e -> RefineBottom
  PatOr t1 t2 -> uncoverRefinementWith (uncoverRefinementWith tau t1) t2
  PatAnd (MkGuard cs b n ns) t -> (tau `RefineConj` IsNotEq b n ns cs) `RefineDisj`
    uncoverRefinementWith (tau `RefineConj` IsEq b n ns) t
  PatNoBranches -> tau

data AnnBranch n
  = AnnLeaf (Refinement n) (Branch n)
  | AnnEmpty
  deriving stock (Eq, Show, Generic)

redundantBranches :: [AnnBranch Resolved] -> [Branch Resolved]
redundantBranches = mapMaybe \case
  AnnLeaf r b | not (isConsistent r) -> Just b
  _ -> Nothing
 where
  isConsistent :: Refinement Resolved -> Bool
  isConsistent = go [] where
    go seen = \ case
      RefineConj r c -> go (c : seen) r && all (isConsistentWith c) seen
      RefineDisj r1 r2 -> go seen r1 || go seen r2
      RefineTop -> True
      RefineBottom -> False

-- this is supposed to generate the patterns that *are* matched
annotateRefinement :: PatTree' [n] n -> [AnnBranch n]
annotateRefinement = go RefineTop
 where
  go tau = \case
    PatLeaf e -> [AnnLeaf tau e]
    PatOr t1 t2 -> go tau t1 <> go (uncoverRefinementWith tau t1) t2
    PatAnd (MkGuard _i b n ns) t -> go (tau `RefineConj` IsEq b n ns) t
    PatNoBranches -> [AnnEmpty]

data Nabla n
 = Bottom
 | Consistent !(Set (Constr n))
 deriving stock (Foldable)

instance Ord n => Semigroup (Nabla n) where
  Bottom <> s = s
  s <> Bottom = s
  Consistent s1 <> Consistent s2 = Consistent $ s1 `Set.union` s2

instance Ord n => Monoid (Nabla n) where
  mempty = Bottom

lookupConstraints :: Eq n => n -> Nabla n -> [Constr n]
lookupConstraints n = \ case
  Bottom -> []
  Consistent s -> mapMaybe (\c -> if constraintName c == n then Just c else Nothing) $ Set.toList s

constraintName :: Constr n -> n
constraintName = \ case
  IsEq n _ _ -> n
  IsNotEq n _ _ _ -> n

normalizeRefinement :: Refinement Resolved -> Nabla Resolved
normalizeRefinement = go (Consistent mempty)
 where
  go nabla = \ case
   RefineConj r c -> go (addConsistentConstraint nabla c) r
   RefineDisj r1 r2 -> go nabla r1 <> go nabla r2
   RefineTop -> nabla
   RefineBottom -> Bottom

  addConsistentConstraint :: Nabla Resolved -> Constr Resolved -> Nabla Resolved
  addConsistentConstraint nabla c = case lookupConstraints (constraintName c) nabla of
    [] -> insertConstraint c nabla
    cs -> if all (c `isConsistentWith`) cs then insertConstraint c nabla else nabla

  insertConstraint c = \ case
    Bottom -> Consistent (Set.singleton c)
    Consistent s -> Consistent (Set.insert c s)

isConsistentWith :: Constr Resolved -> Constr Resolved -> Bool
IsEq n1 c1 _ `isConsistentWith` IsEq n2 c2 _ | n1 `sameResolved` n2 = c1 `sameResolved` c2
IsNotEq n1 c1 _ _ `isConsistentWith` IsEq n2 c2 _ | n1 `sameResolved` n2 = not $ c1 `sameResolved` c2
IsEq n1 c1 _ `isConsistentWith` IsNotEq n2 c2 _ _ | n1 `sameResolved` n2 = not $ c1 `sameResolved` c2
_ `isConsistentWith` _ = True

data ConsistentSet n
  = EqCon n [n] (ConsistentSet n)
  | NotEqCons [n] [n]
  | NoInfo

-- | The missing branches, from what the arms leave open. The first argument
-- is a constructor's number of fields.
expandToPattern :: (Resolved -> Int) -> Resolved -> Nabla Resolved -> [BranchLhs Resolved]
expandToPattern arity scrut = \ case
  Bottom -> []
  n@Consistent {} -> map patternToBranch (go scrut n)
 where
  patternToBranch pat
    | PatVar _ var <- pat, var `sameResolved` underscoreRef
    = Otherwise emptyAnno
    | otherwise = When emptyAnno pat

  toConsistentSet :: [Constr Resolved] -> ConsistentSet Resolved
  toConsistentSet [] = NoInfo
  toConsistentSet (IsEq _ c ns : rest) = EqCon c ns (toConsistentSet rest)
  toConsistentSet (IsNotEq _ c ns cs : rest) = case toConsistentSet rest of
    NotEqCons _ ncs -> NotEqCons ns (delByUnq c ncs)
    NoInfo -> NotEqCons ns (delByUnq c cs)
    e@EqCon {} -> e

  delByUnq = deleteBy sameResolved

  go :: Resolved -> Nabla Resolved -> [Pattern Resolved]
  go scrutVar nabla = go' cnstrs
   where
    cnstrs = toConsistentSet $ lookupConstraints scrutVar nabla
    go' = \ case
      EqCon c ns more -> map (PatApp emptyAnno c) (traverse (`go` nabla) ns) <> go' more
      -- A constructor no arm names gets a `_` for each of its fields, as
      -- 'coverageToPattern' writes one, so that the branch type-checks when
      -- pasted: a bare @WHEN Circle@ for a constructor with a field does not.
      NotEqCons _ns ncs -> map (\n' -> PatApp emptyAnno n' (replicate (arity n') (PatVar emptyAnno underscoreRef))) ncs
      NoInfo -> [PatVar emptyAnno underscoreRef]

sameResolved :: Resolved -> Resolved -> Bool
sameResolved = (==) `on` getUnique

inferLit :: Lit -> Check (Type' Resolved)
inferLit (NumericLit _ _) =
  pure number
inferLit (StringLit _ _) =
  pure string

-- | Infer an application. A type error in an argument names the argument by
-- the given context ('inferOperatorApp'), or else as an argument of the
-- function applied.
inferApp :: Maybe (Int -> ExpectationContext) -> Anno -> Name -> [Expr Name] -> Check (Expr Resolved, Type' Resolved)
inferApp argContext ann n es = do
  -- We want good type error messages. Therefore, we pursue the
  -- following strategy:
  --
  -- 1. We infer the type of the function and instantiate it.
  --
  -- 2. Then, we introduce fresh variables for the arguments and the result.
  --
  -- 3. Then, we unify the type of the function against a constructed
  -- function type from the generated variables.
  --
  -- 4. At this point, if unification fails, we know that the function
  -- is either not a function at all or expects a different number of
  -- arguments than have been supplied.
  --
  -- 5. If unification succeeds, we can now proceed by *checking* all
  -- arguments of the function against their expected result types.

  -- 1.
  -- Definite-incompatibility overload pre-filter (#929): drop candidates
  -- whose parameter types provably cannot match the arguments' possible
  -- result-type heads, BEFORE the per-candidate fork re-checks every argument
  -- subtree. See 'appCandidateFilter' and 'resolveTermFiltered' for the
  -- byte-identity argument. The other Error-severity diagnostic that can
  -- precede it inside 'inferExpr' is a 'DesugarAnnoRewritingError' of an
  -- operator, which leaves no arguments: every candidate then succeeds, the
  -- fork sees two or more, and appends the fallback anyway.
  viab <- appCandidateFilter es
  resolveTermFiltered (const True) viab n \ (rn, pt) -> do
    -- A call of a mixfix rule has all its words on its name ('phraseOutcome');
    -- each word after the first tells of the rule as the first does.
    for_ (laterWordsOf n) \ r -> traverse_ (addInfoForSrcRange r) (getActual rn ^. annoOf % annInfo)

    t <- instantiate pt

    -- 2. - 5.
    -- Note that if there are no arguments, then matchFunTy does not
    -- actually insist on the type t being a function.
    (res, rt) <- matchFunTy (fromMaybe (ExpectAppArgContext False rn) argContext) rn t es

    pure (App ann rn res, rt)

-- ----------------------------------------------------------------------------
-- Phrases
-- ----------------------------------------------------------------------------

-- | What a phrase reads as in the scope it is in.
data PhraseOutcome
  = PhraseReads (Expr Name)
    -- ^ The expression that makes the phrase's calls.
  | PhraseUnreadable CheckError
    -- ^ The phrase reads no way, or more than one: the error that says so.
    -- Nothing inside it is checked, as none of its readings is the one
    -- meant.

-- | Read a phrase in the scope it is in ('L4.TypeCheck.Phrase').
--
-- Scope says what each item can be. A name, not in brackets, can be a word of
-- a mixfix rule in scope that has a word spelled like it. A rule's first word
-- is its name, so a binding deeper than the rule with that spelling
-- ('scopeDepth') hides the rule, as any nearer name hides a further one: a
-- rule's own inputs, and names from @LET@, @WHERE@, @CONSIDER@ and @YIELD@,
-- are deeper than any rule outside them. The rule's later words name nothing,
-- so nothing hides them: a name spelled like one can be that word or that
-- name, and the reading with the most words is the one taken
-- ('L4.TypeCheck.Phrase'). A name can be applied to the items after it when it is
-- a function, when its type is not known yet, or when nothing in scope has it
-- (so that applying it reports that).
--
-- The reading is made into the calls it makes: an application of a name to
-- items, a call of an infix name with the item before it first, or a call of
-- a rule by its canonical name, @_ plus _@, with all the rule's words on that
-- name and its inputs in order, as 'inferApp' takes it. A phrase that reads
-- no way and starts with a name, with no word of a rule in it, is the name
-- applied to the rest, which 'inferApp' reports on as it reports any
-- application.
--
-- Pure, on the environment alone, so that the overload pre-filter can read a
-- phrase argument without checking it ('approxArgHeads').
phraseOutcome :: CheckEnv -> Anno -> [Expr Name] -> PhraseOutcome
phraseOutcome env ann items =
  case readPhrase [ rule | (_, rule, _) <- rules ] (map itemOf items) of
    OneReading r -> PhraseReads (top (build r))
    Ambiguous r1 r2 -> PhraseUnreadable (AmbiguousPhrase (render r1) (render r2))
    NoReading
      | null wordedRules, Just _ <- phraseName =<< listToMaybe items ->
          PhraseReads (top (build (Applied 0 [1 .. length items - 1])))
      | otherwise -> PhraseUnreadable (UnreadablePhrase wordedRules hiddenWords)
  where
    itemAt :: Int -> Expr Name
    itemAt k = fromMaybe (Phrase ann []) (listToMaybe (drop k items))

    spellings :: Set RawName
    spellings = Set.fromList [ rawName m | Just m <- map phraseName items ]

    -- The rules in scope with words in the phrase, one per canonical name.
    rulesWithWordsHere :: [(RawName, MixfixInfo, [FunTypeSig])]
    rulesWithWordsHere =
      [ (canon, info, sigs)
      | (canon, sigs@(sig : _)) <- Map.toList env.mixfixRegistry.byCanonicalName
      , Just info <- [sig.mixfixInfo]
      , any (`Set.member` spellings) info.keywords
      ]

    -- Those all of whose words are in it: the rules the phrase can call.
    rules :: [(RawName, PhraseRule, [FunTypeSig])]
    rules =
      [ (canon, MkPhraseRule info.pattern, sigs)
      | (canon, info, sigs) <- rulesWithWordsHere
      , all (`Set.member` spellings) info.keywords
      ]

    wordedRules :: [RawName]
    wordedRules = [ canon | (canon, _, _) <- rulesWithWordsHere ]

    itemOf :: Expr Name -> PhraseItem
    itemOf e = case phraseName e of
      Nothing -> MkPhraseItem
        { spelling = Nothing, standsAlone = True, wordOf = Set.empty, applies = False }
      Just m -> let sp = rawName m in MkPhraseItem
        { spelling = Just sp
        , standsAlone = not (onlyAWord sp)
        , wordOf = wordOf sp
        , applies = applies sp && not (onlyAWord sp)
        }

    -- A name that nothing in scope has, but rules have as a word, is that
    -- word and nothing else: in @`myif` TRUE `myelse` 1 `mythen` 2@, with
    -- the words out of order, @myelse@ is no unknown name, and the phrase is
    -- no call of anything.
    onlyAWord :: RawName -> Bool
    onlyAWord sp =
      null (Map.findWithDefault [] sp env.environment)
        && any (\ (_, info, _) -> sp `elem` info.keywords) rulesWithWordsHere

    -- The names in the phrase that are the first word of one of its rules,
    -- where a binding deeper than the rule hides the rule.
    hiddenWords :: [RawName]
    hiddenWords = nubOrd
      [ sp
      | Just m <- map phraseName items
      , let sp = rawName m
      , (_, info, sigs) <- rulesWithWordsHere
      , hides sp info.keywords sigs
      ]

    -- The rules the spelling is a word of, where no deeper binding hides the
    -- rule.
    wordOf :: RawName -> Set Int
    wordOf s = Set.fromList
      [ k
      | (k, (_, rule, sigs)) <- zip [0 ..] rules
      , MixfixKeyword s `elem` rule.pattern
      , not (hides s [ w | MixfixKeyword w <- rule.pattern ] sigs)
      ]

    -- Does a deeper binding of the spelling hide the rule? Only a binding of
    -- its first word does: that word is the rule's name, the others name
    -- nothing.
    hides :: RawName -> [RawName] -> [FunTypeSig] -> Bool
    hides s ws sigs = take 1 ws == [s] && shadowed s sigs

    -- Is the spelling bound deeper than the rule (any of its overloads)?
    shadowed :: RawName -> [FunTypeSig] -> Bool
    shadowed s sigs = any (\ u -> depthOf u > ruleDepth) shadowers
      where
        ruleUniques = Set.fromList [ getUnique r | sig <- sigs, r <- sig.name.names ]
        ruleDepth = maximum (0 : map depthOf (Set.toList ruleUniques))
        shadowers =
          [ u
          | u <- Map.findWithDefault [] s env.environment
          , u `Set.notMember` ruleUniques
          , Just (_, KnownTerm {}) <- [Map.lookup u env.entityInfo]
          ]

    depthOf :: Unique -> Int
    depthOf u = Map.findWithDefault 0 u env.bindingDepths

    applies :: RawName -> Bool
    applies s = case Map.findWithDefault [] s env.environment of
      [] -> True
      us -> any mayApply us
      where
        mayApply u = case Map.lookup u env.entityInfo of
          Just (_, KnownTerm t _) -> mayBeFunction t
          _ -> False
        mayBeFunction = \ case
          Fun {} -> True
          Forall _ _ t -> mayBeFunction t
          InfVar {} -> True
          _ -> False

    build :: Reading -> Expr Name
    build = \ case
      AsItem k -> itemAt k
      Applied h as -> applied h (map itemAt as)
      InfixName f x as -> applied f (itemAt x : map itemAt as)
      Called r ws ins -> case drop r rules of
        (canon, _, _) : _ -> call (calledName canon ws) (map build ins)
        [] -> Phrase ann []

    applied :: Int -> [Expr Name] -> Expr Name
    applied h args = case phraseName (itemAt h) of
      Just m -> call m args
      Nothing -> itemAt h

    -- A call's range is that of everything it was read from, wherever the
    -- function is written among its inputs.
    call :: Name -> [Expr Name] -> Expr Name
    call m args = App callAnno m args
      where
        holes = mkAnno [mkHoleWithSrcRange m, mkHoleWithSrcRange args]
        callAnno = Anno holes.extra (spanning (mapMaybe id (rangeOf m : map rangeOf args))) holes.payload

    spanning :: [SrcRange] -> Maybe SrcRange
    spanning rs = case rs of
      [] -> Nothing
      r : _ -> Just MkSrcRange
        { start = minimum (map (.start) rs)
        , end = maximum (map (.end) rs)
        , length = sum (map (.length) rs)
        , moduleUri = r.moduleUri
        }

    -- A rule's name in a call of it, with all the call's words on it: the
    -- first in its place, the others hidden ('laterWordsOf').
    calledName :: RawName -> [Int] -> Name
    calledName canon ws = m
      where
        MkNamedByKeywords m _ = namedByKeywords (MkName emptyAnno canon) [] (concatMap wordElems ws)

    -- A word's tokens, for the call's name.
    wordElems :: Int -> [AnnoElement]
    wordElems w = case itemAt w of
      App a m [] -> (getAnno m).payload <> [ el | el@AnnoCsn {} <- a.payload ]
      _ -> []

    -- What was written about the phrase as a whole, such as an @\@nlg@, is
    -- about the expression it reads as.
    -- So are the tokens handed to it, written before or after it: the
    -- keyword of an operator it is an operand of, or brackets around it.
    top :: Expr Name -> Expr Name
    top = overAnno \ a ->
      Anno
        (ann.extra <> a.extra)
        (spanning (mapMaybe elemRange before <> maybeToList a.range <> mapMaybe elemRange after))
        (before <> a.payload <> after)
      where
        (before, rest) = span (not . isHole) ann.payload
        after = drop 1 rest
        isHole = \ case
          AnnoHole _ -> True
          _ -> False
        elemRange = \ case
          AnnoCsn _ c | isCsnClusterVisible c -> c.payload.range
          _ -> Nothing

    -- A reading as the phrase written with brackets around each call in it.
    render :: Reading -> Text
    render = go True
      where
        go isTop r = case r of
          AsItem k -> itemText k
          _ -> (if isTop then id else \ t -> "(" <> t <> ")")
                 (Text.unwords (map snd (List.sortOn fst (parts r))))
        parts = \ case
          AsItem k -> [(k, itemText k)]
          Applied h as -> [ (k, itemText k) | k <- h : as ]
          InfixName f x as -> [ (k, itemText k) | k <- f : x : as ]
          Called _ ws ins ->
            [ (w, itemText w) | w <- ws ]
              <> [ (minimum (readingItems i), go False i) | i <- ins ]
        itemText k = prettyLayout (itemAt k)

-- | The name an item of a phrase is: a name not in brackets.
phraseName :: Expr Name -> Maybe Name
phraseName e = case e of
  App _ m [] | not inBrackets -> Just m
  _ -> Nothing
  where
    inBrackets = case (getAnno e).payload of
      AnnoCsn _ c : _ -> any (\ t -> t.payload == Lexer.TSymbols Lexer.TPOpen) (take 1 c.payload.tokens)
      _ -> False

-- | Where each word of a call's name after the first is written: the name
-- holds them as hidden clusters of names ('phraseOutcome'). Its other hidden
-- clusters, such as an @\@nlg@ annotation, are not words of the name.
laterWordsOf :: Name -> [SrcRange]
laterWordsOf n =
  [ r
  | AnnoCsn _ c <- (getAnno n).payload
  , not (isCsnClusterVisible c)
  , not (null c.payload.tokens)
  , all (isName . (.payload)) c.payload.tokens
  , Just r <- [c.payload.range]
  ]
  where
    isName = \ case
      Lexer.TIdentifiers _ -> True
      _ -> False

-- | A name at its first keyword: the given elements of its annotation that
-- are not keywords, and the keywords in source order, the first visible and
-- the others hidden, with where each of the others is.
data NamedByKeywords = MkNamedByKeywords Name [AnnoElement]

namedByKeywords :: Name -> [AnnoElement] -> [AnnoElement] -> NamedByKeywords
namedByKeywords name keep keywordElems =
  MkNamedByKeywords (MkName anno' (rawName name)) laterKeywords
  where
    ordered = List.sortOn elemStart (nubOrdOn elemStart keywordElems)
    (firstKeywords, laterKeywords) = case ordered of
      k : ks -> ([withVisibility Visible k], map (withVisibility Hidden) ks)
      [] -> ([], [])
    payload' = List.sortOn elemStart (keep <> firstKeywords <> laterKeywords)
    anno0 = set #payload payload' (getAnno name)
    anno' = set #range (rangeOf anno0) anno0
    elemStart = fmap (.start) . elemRange
    elemRange = \ case
      AnnoCsn _ c -> c.payload.range
      AnnoHole r -> r
    withVisibility v = \ case
      AnnoCsn r c -> AnnoCsn r (set (#payload % #visibility) v c)
      el -> el

isVisibleElem :: AnnoElement -> Bool
isVisibleElem = \ case
  AnnoCsn _ c -> isCsnClusterVisible c
  AnnoHole _ -> True

-- ----------------------------------------------------------------------------
-- Definite-incompatibility overload pre-filter (smucclaw/l4-ide#929)
-- ----------------------------------------------------------------------------
--
-- Ported from legalese/l4-ide#169 on unstable. Overload resolution forks the
-- checker per candidate BEFORE looking at the arguments
-- ('resolveTermFiltered'), and every branch — including the 'ambiguousTerm'
-- fallback — re-checks every argument subtree from scratch ('matchFunTy').
-- With k same-name candidates the work per application node is (k+1) times
-- the work of its operands, i.e. exponential in the nesting depth of calls
-- to a name with several meanings: measured base 3 for the prelude's @max@
-- (NUMBER and MAYBE NUMBER), so that @max@ nested 31 deep never finished.
--
-- The pre-filter removes candidates that DEFINITELY cannot apply, using a
-- conservative approximation of each argument's possible result-type heads
-- that never recurses into the argument's own subexpressions. "Definitely"
-- means: after peeling 'Forall' binders (mirroring 'instantiate') and
-- expanding type synonyms (mirroring 'tryExpandTypeSynonym'), the candidate
-- parameter's head constructor is rigid, every possible head of the argument
-- is rigid, and they differ — exactly the situation in which
-- 'checkExpr'\/'expect'\/'unify' must fail with a 'TypeMismatch'
-- ('unifyBase' compares rigid heads by 'Unique', and rigid heads cannot
-- change under a growing substitution). Arity mismatches and rigid
-- non-function candidates likewise cannot succeed ('matchFunTy' adds
-- 'IncorrectArgsNumberApp'\/'IllegalApp' unconditionally). EVERY uncertainty
-- — inference variables, 'Forall'-bound variables, mixfix-rewritable call
-- shapes, missing entity info (an out-of-scope type's sentinel among them,
-- which 'unify' lets match anything), empty candidate sets, fuel exhaustion
-- — degrades to "viable"\/"unknown", never to a prune.
--
-- All probes are pure reads of the environment and a pre-fork substitution
-- snapshot: no 'applySubst' (whose path compression writes the
-- substitution), no minting, no error emission. Soundness of the snapshot:
-- the substitution only ever GROWS during checking and rigid heads are
-- invariant under it, so a definite mismatch computed pre-fork remains a
-- mismatch inside every candidate branch; anything unbound at the snapshot
-- is treated as unknown.
--
-- Known conservative limit: the approximation sees heads only, so two
-- meanings that differ below the head — @maximum@ over a LIST OF NUMBER and
-- over a LIST OF MAYBE NUMBER — are both kept for a list argument, and
-- nested calls of such a name still fork at every level (without the
-- fallback, so base 2 rather than 3).

-- | Build the candidate-viability predicate for an application with the
-- given arguments. 'const True' for nullary applications: with no arguments
-- there is nothing to be incompatible with ('matchFunTy' never fails on an
-- empty argument list).
appCandidateFilter :: [Expr Name] -> Check (Type' Resolved -> Bool)
appCandidateFilter [] = pure (const True)
appCandidateFilter args = do
  env <- ask
  subst <- use #substitution
  pure (candidateViableForArgs env subst args)

-- | A conservative approximation of the possible result-type heads of an
-- argument expression.
data ArgHeads
  = AHUnknown
    -- ^ no usable bound; never prune based on this argument
  | AHRigid (Set Unique)
    -- ^ nonempty by construction: in every branch of the argument's own
    -- inference that can still succeed, the argument's type (after synonym
    -- expansion) is headed by one of these rigid constructors

-- | How one candidate parameter type can constrain matching.
data ParamHead
  = PRigid Unique
    -- ^ rigid head after synonym expansion; can rule out rigid argument heads
  | PFlex
    -- ^ anything else: never prunes

-- | The applicability shape of one candidate's declared (pre-'instantiate')
-- type.
data CandShape
  = CandFun [ParamHead]
    -- ^ a function; per-parameter constraints
  | CandShapeUnknown
    -- ^ could apply in ways we cannot bound: keep
  | CandNeverApplies
    -- ^ a rigid non-function: 'matchFunTy' must fail ('IllegalApp')

-- | The head contribution of ONE candidate binding of a name the argument
-- approximation looks up.
data HeadContrib
  = ContribNone
    -- ^ this binding can never produce a value in this position (its branch
    -- always fails), so it contributes no head
  | ContribUnknown
    -- ^ this binding's result head cannot be bounded
  | ContribHead Unique
    -- ^ this binding's result head is this rigid constructor

candidateViableForArgs :: CheckEnv -> Substitution -> [Expr Name] -> Type' Resolved -> Bool
candidateViableForArgs env subst args = viableCand
  where
    nargs = length args
    -- Computed lazily once per application node and shared across all
    -- candidate tests (never forced when resolution does not fork).
    argHs = map (approxArgHeads env subst) args

    viableCand :: Type' Resolved -> Bool
    viableCand candTy =
      case candShape env subst candTy of
        CandShapeUnknown -> True
        CandNeverApplies -> False
        CandFun ps
          | length ps /= nargs -> False
          | otherwise          -> and (zipWith compatible ps argHs)

    compatible :: ParamHead -> ArgHeads -> Bool
    compatible PFlex      _            = True
    compatible (PRigid _) AHUnknown    = True
    compatible (PRigid u) (AHRigid us) = u `Set.member` us

-- | Peel one leading 'Forall', mirroring what 'instantiate' does to a
-- candidate's type before 'matchFunTy' sees it. The binders become
-- wildcards: any head equal to one of them is unknowable.
peelForall :: Type' Resolved -> (Set Unique, Type' Resolved)
peelForall (Forall _ ns body) = (Set.fromList (getUnique <$> ns), body)
peelForall t                  = (Set.empty, t)

-- | Pure mirror of 'tryExpandTypeSynonym': expand a type-synonym
-- application using only the environment's entity info. Quarantined cyclic
-- synonyms are installed bodyless and therefore do not expand — same as in
-- the real checker.
pureExpandSynonym :: CheckEnv -> Resolved -> [Type' Resolved] -> Maybe (Type' Resolved)
pureExpandSynonym env r targs =
  case Map.lookup (getUnique r) env.entityInfo of
    Just (_n, KnownType _kind params (Just body)) ->
      Just (substituteType (Map.fromList (zipWith (\ pn t' -> (getUnique pn, t')) params targs)) body)
    _ -> Nothing

-- | Is this 'Unique' a rigid type-constructor head: a datatype\/builtin
-- ('KnownType' with no expansion — including quarantined cyclic synonyms,
-- which 'tryExpandTypeSynonym' also refuses to expand) or an in-scope rigid
-- type variable? Anything unknown is NOT rigid (conservative).
isRigidTyCon :: CheckEnv -> Unique -> Bool
isRigidTyCon env u =
  case Map.lookup u env.entityInfo of
    Just (_n, KnownType _ _ Nothing) -> True
    Just (_n, KnownTypeVariable)     -> True
    _                                -> False

-- | The rigid head of a type, if it provably has one, chasing the
-- substitution snapshot and expanding synonyms; 'Nothing' otherwise.
rigidHeadOf :: CheckEnv -> Substitution -> Set Unique -> Type' Resolved -> Maybe Unique
rigidHeadOf env subst wilds = goT synonymExpansionFuel
  where
    goT :: Int -> Type' Resolved -> Maybe Unique
    goT fuel t
      | fuel <= 0 = Nothing
      | otherwise =
          case t of
            InfVar _ _ i -> goT fuel =<< Map.lookup i subst
            TyApp _ r ts
              | getUnique r `Set.member` wilds -> Nothing
              | Just t' <- pureExpandSynonym env r ts -> goT (fuel - 1) t'
              | isRigidTyCon env (getUnique r) -> Just (getUnique r)
              | otherwise -> Nothing
            _ -> Nothing  -- Fun / nested Forall / Type

-- | Classify a candidate's declared type for the viability test.
candShape :: CheckEnv -> Substitution -> Type' Resolved -> CandShape
candShape env subst t0 =
  let
    (wilds, body) = peelForall t0

    goC :: Int -> Type' Resolved -> CandShape
    goC fuel t
      | fuel <= 0 = CandShapeUnknown
      | otherwise =
          case t of
            Fun _ onts _ ->
              CandFun (goP synonymExpansionFuel . optionallyNamedTypeType <$> onts)
            InfVar _ _ i ->
              maybe CandShapeUnknown (goC fuel) (Map.lookup i subst)
            TyApp _ r ts
              | getUnique r `Set.member` wilds -> CandShapeUnknown
              | Just t' <- pureExpandSynonym env r ts -> goC (fuel - 1) t'
              | isRigidTyCon env (getUnique r) -> CandNeverApplies
              | otherwise -> CandShapeUnknown
            Forall {} -> CandShapeUnknown  -- nested quantifier: be conservative
            Type {}   -> CandShapeUnknown

    goP :: Int -> Type' Resolved -> ParamHead
    goP fuel t
      | fuel <= 0 = PFlex
      | otherwise =
          case t of
            InfVar _ _ i -> maybe PFlex (goP fuel) (Map.lookup i subst)
            TyApp _ r ts
              | getUnique r `Set.member` wilds -> PFlex
              | Just t' <- pureExpandSynonym env r ts -> goP (fuel - 1) t'
              | isRigidTyCon env (getUnique r) -> PRigid (getUnique r)
              | otherwise -> PFlex
            _ -> PFlex  -- Fun / Forall / Type parameters never prune
  in
    goC synonymExpansionFuel body

-- | Approximate the possible result-type heads of an argument expression
-- WITHOUT recursing into its subexpressions (one level of environment
-- lookups at most, so the cost per application node is bounded).
approxArgHeads :: CheckEnv -> Substitution -> Expr Name -> ArgHeads
approxArgHeads env subst = goE
  where
    goE :: Expr Name -> ArgHeads
    goE = \ case
      -- Direct string operands of AND\/OR have already been converted to
      -- 'Inert' by 'setInertContext' before desugaring; 'Inert' infers
      -- BOOLEAN ('inferExpr'').
      Inert {}              -> rigid1 booleanRef
      Lit _ (NumericLit {}) -> rigid1 numberRef
      Lit _ (StringLit {})  -> rigid1 stringRef
      List {}               -> rigid1 listRef
      Percent {}            -> rigid1 numberRef
      Var _ n               -> finalize (headsOfName valueHead (rawName n))
      App _ f []            -> finalize (headsOfName valueHead (rawName f))
      App _ f fargs         -> appHeads (rawName f) fargs
      Phrase ann es         -> case phraseOutcome env ann es of
        PhraseReads e        -> goE e
        PhraseUnreadable _   -> AHUnknown
      Proj _ base l         -> projHeads base l
      -- Surface binary\/unary operators desugar to applications of builtin
      -- names ('desugarBinOpToFunction'); approximate them as exactly that
      -- application. Regulative RAnd\/ROr do not desugar this way and fall
      -- through to unknown.
      And _ e1 e2           -> binop andName [e1, e2]
      Or _ e1 e2            -> binop orName [e1, e2]
      Implies _ e1 e2       -> binop impliesName [e1, e2]
      Equals _ e1 e2        -> binop equalsName [e1, e2]
      Leq _ e1 e2           -> binop leqName [e1, e2]
      Geq _ e1 e2           -> binop geqName [e1, e2]
      Lt _ e1 e2            -> binop ltName [e1, e2]
      Gt _ e1 e2            -> binop gtName [e1, e2]
      Not _ e1              -> binop notName [e1]
      Plus _ e1 e2          -> binop plusName [e1, e2]
      Minus _ e1 e2         -> binop minusName [e1, e2]
      Times _ e1 e2         -> binop timesName [e1, e2]
      DividedBy _ e1 e2     -> binop divideName [e1, e2]
      Modulo _ e1 e2        -> binop moduloName [e1, e2]
      Cons _ e1 e2          -> binop consName [e1, e2]
      _                     -> AHUnknown

    rigid1 :: Resolved -> ArgHeads
    rigid1 r = AHRigid (Set.singleton (getUnique r))

    binop :: Name -> [Expr Name] -> ArgHeads
    binop nm = appHeads (rawName nm)

    -- An application argument: union of the result heads of the head name's
    -- candidates. A call of a mixfix rule is a 'Phrase' until it is read, and
    -- is read before this looks at it, so the name is the one resolved.
    appHeads :: RawName -> [Expr Name] -> ArgHeads
    appHeads frn fargs = finalize (headsOfName (appliedHead (length fargs)) frn)

    -- Union the head contributions of every in-scope 'KnownTerm' candidate
    -- of a name: every binding 'resolveTerm' can choose from, so the union
    -- is a sound over-approximation of whichever one each branch takes.
    -- 'Nothing' means unknown.
    headsOfName :: (Type' Resolved -> HeadContrib) -> RawName -> Maybe (Set Unique)
    headsOfName contrib rn = headsAmong contrib (Map.findWithDefault [] rn env.environment)

    headsAmong :: (Type' Resolved -> HeadContrib) -> [Unique] -> Maybe (Set Unique)
    headsAmong contrib us =
      go Set.empty
        [ contrib t
        | u <- us
        , Just (_o, KnownTerm t _tk) <- [Map.lookup u env.entityInfo]
        ]
      where
        go acc []       = Just acc
        go acc (c : cs) = case c of
          ContribUnknown -> Nothing
          ContribNone    -> go acc cs
          ContribHead u  -> go (Set.insert u acc) cs

    -- An empty head set means no binding of the name can succeed here; the
    -- argument fails identically under every candidate, so pruning would be
    -- sound but pointless — treat as unknown to keep today's error path
    -- byte-for-byte.
    finalize :: Maybe (Set Unique) -> ArgHeads
    finalize Nothing = AHUnknown
    finalize (Just s)
      | Set.null s = AHUnknown
      | otherwise  = AHRigid s

    -- The head this binding exposes as a BARE occurrence (after
    -- 'instantiate' peels its quantifier).
    valueHead :: Type' Resolved -> HeadContrib
    valueHead t =
      let (wilds, body) = peelForall t
      in case rigidHeadOf env subst wilds body of
           Just u  -> ContribHead u
           Nothing -> ContribUnknown

    -- The head this binding exposes when APPLIED to @n@ arguments. Arity is
    -- deliberately ignored, as on unstable: a wrong argument count fails in
    -- 'matchFunTy', so including that binding's result head is merely
    -- conservative. A rigid non-function can never be applied
    -- ('IllegalApp' is unconditional), so it contributes nothing.
    appliedHead :: Int -> Type' Resolved -> HeadContrib
    appliedHead _n t0 =
      let
        (wilds, body) = peelForall t0

        goA :: Int -> Type' Resolved -> HeadContrib
        goA fuel t
          | fuel <= 0 = ContribUnknown
          | otherwise =
              case t of
                Fun _ _onts rt ->
                  case rigidHeadOf env subst wilds rt of
                    Just u  -> ContribHead u
                    Nothing -> ContribUnknown
                InfVar _ _ i ->
                  maybe ContribUnknown (goA fuel) (Map.lookup i subst)
                TyApp _ r ts
                  | getUnique r `Set.member` wilds -> ContribUnknown
                  | Just t' <- pureExpandSynonym env r ts -> goA (fuel - 1) t'
                  | isRigidTyCon env (getUnique r) -> ContribNone
                  | otherwise -> ContribUnknown
                Forall {} -> ContribUnknown
                Type {}   -> ContribUnknown
      in
        goA synonymExpansionFuel body

    -- Record projection @base's l@ resolves EITHER as a qualified name
    -- (section dereference, when the base chain is a name path resolving to
    -- a term) OR as an application of the label's selector to the base
    -- ('inferExpr'' 'Proj' case). Union the possible heads of both routes;
    -- a route that cannot fire contributes nothing.
    projHeads :: Expr Name -> Name -> ArgHeads
    projHeads base l =
      let
        selM  = headsAmong (appliedHead 1)
          (Map.findWithDefault [] (rawName l) env.environment <> Map.findWithDefault [] (rawName l) env.membersOutOfScope)
        qualM = case projChainRawName base l of
          Nothing  -> Just Set.empty
          Just qrn -> headsOfName valueHead qrn
      in
        finalize (Set.union <$> selM <*> qualM)

    -- Mirrors @extractProjNameChain@ in 'inferExpr'': the qualified raw
    -- name a Proj chain would resolve as, if it is a pure name chain of at
    -- least two components.
    projChainRawName :: Expr Name -> Name -> Maybe RawName
    projChainRawName base l = do
      comps <- goChain base
      case comps ++ nameComponents (rawName l) of
        allComps@(_ : _ : _) ->
          Just (QualifiedName (NE.fromList (init allComps)) (last allComps))
        _ -> Nothing
      where
        goChain :: Expr Name -> Maybe [Text]
        goChain = \ case
          Var _ n1         -> Just (nameComponents (rawName n1))
          Proj _ inner fn  -> (\pre -> pre ++ nameComponents (rawName fn)) <$> goChain inner
          _                -> Nothing

        nameComponents :: RawName -> [Text]
        nameComponents = \ case
          NormalName t          -> [t]
          PreDef t              -> [t]
          QualifiedName qs fin  -> NE.toList qs ++ [fin]

-- | A special case of unification where we know the given type must
-- be a function and we know its arguments. We special-case it because
-- this allows us to generate substantially better error messages.
--
-- NOTE that if there are *no* arguments, we are not expecting a function,
-- and are trivially done.
--
-- The first argument gives the context each argument is checked in, by its
-- 1-based position.
--
matchFunTy :: (Int -> ExpectationContext) -> Resolved -> Type' Resolved -> [Expr Name] -> Check ([Expr Resolved], Type' Resolved)
matchFunTy _argContext _r t []   =
  pure ([], t)
matchFunTy  argContext r t0 args =
  -- The fuel bounds the synonym-expansion chain so that a cyclic type
  -- synonym (which evades declaration-time detection when it arrives via
  -- imports) cannot make us loop; when it runs out, we report the current
  -- type as non-applicable. Substitution-chase steps do NOT consume fuel:
  -- the substitution is acyclic (see 'bind' in L4.TypeCheck.Unify), so
  -- chasing terminates on its own, and long chains arise from legitimate
  -- alias definitions.
  go synonymExpansionFuel t0
  where
    go :: Int -> Type' Resolved -> Check ([Expr Resolved], Type' Resolved)
    go fuel t
      | fuel <= 0 = illegalAppError t
      | otherwise =
        case t of
          InfVar _ann _pre i -> do
            subst <- use #substitution
            case Map.lookup i subst of
              Nothing -> do
                -- We know nothing about the type of the thing we're applying.
                -- So we construct a new function type of the right shape by
                -- generating variables and bind the variable to that type.
                --
                -- Then we can proceed to checking the arguments.
                argts <- traverse (const (fresh (NormalName "arg"))) args
                rt <- fresh (NormalName "res")
                let tf = fun_ argts rt
                bindInfVar i tf

                rargs <- traverse (\ (j, e, t') -> checkExpr (argContext j) e t') (zip3 [1 ..] args argts)
                pure (rargs, rt)

              Just t' -> go fuel t'
          Fun _ann onts rt
            -- We know already that the type of the thing we're applying
            -- is a function, good. So we can check the number of arguments
            -- and then check the arguments against their expected result
            -- types.
            | nonts == nargs -> do
              rargs <- traverse (\ (j, e, t') -> checkExpr (argContext j) e t') (zip3 [1 ..] args (optionallyNamedTypeType <$> onts))
              pure (rargs, rt)

            | otherwise -> do
              addError (IncorrectArgsNumberApp r nonts nargs)
              rargs <- fst . unzip <$> traverse inferExpr args
              pure (rargs, rt)
            where
              nonts = length onts
              nargs = length args
          TyApp _ann n ts -> do
            mt' <- tryExpandTypeSynonym n ts
            maybe (illegalAppError t) (go (fuel - 1)) mt'
          _ -> illegalAppError t
    illegalAppError t = do
      -- We are trying to apply a non-function.
      addError (IllegalApp r t (length args))
      rargs <- fst . unzip <$> traverse inferExpr args
      pure (rargs, t)

-- | A variant of matchFunTy for expressions. The main difference is that patterns introduce
-- names, and we need to collect these. With a little bit of work, we could probably unify
-- this with matchFunTy.
--
-- | Check the arguments of a constructor pattern. The slot, when it is known,
-- is the one the whole application fills: it tells an argument whose type is
-- still a variable of the constructor's (the @a@ of @JUST a@) what the slot
-- makes of it, which is what R7 refuses a pinned value against.
matchPatFunTy :: Maybe (Type' Resolved) -> Resolved -> Type' Resolved -> [Pattern Name] -> Check ([Pattern Resolved], Type' Resolved, [CheckInfo])
matchPatFunTy _slot _r t []   =
  pure ([], t, [])
matchPatFunTy  slot r t args =
  case t of
    InfVar _ann _pre i -> do
      subst <- use #substitution
      case Map.lookup i subst of
        Nothing -> do
          -- We know nothing about the type of the thing we're applying.
          -- So we construct a new function type of the right shape by
          -- generating variables and bind the variable to that type.
          --
          -- Then we can proceed to checking the arguments.
          argts <- traverse (const (fresh (NormalName "arg"))) args
          rt <- fresh (NormalName "res")
          let tf = fun_ argts rt
          bindInfVar i tf

          (rargs, extends) <- unzip <$> traverse (\ (j, e, t') -> descendActionPattern (checkPattern (ExpectAppArgContext False r j) e t')) (zip3 [1 ..] args argts)
          pure (rargs, rt, concat extends)

        Just t' -> matchPatFunTy slot r t' args
    Fun _ann onts rt
      -- We know already that the type of the thing we're applying
      -- is a function, good. So we can check the number of arguments
      -- and then check the arguments against their expected result
      -- types.
      | nonts == nargs -> do
        let argts = optionallyNamedTypeType <$> onts
        argSlots <- argumentSlots slot rt argts
        (rargs, extends) <- unzip <$> traverse (\ (j, e, t', s') -> descendActionPattern (checkPatternAt (Just s') (ExpectAppArgContext False r j) e t')) (zip4 [1 ..] args argts argSlots)
        pure (rargs, rt, concat extends)

      | otherwise -> do
        addError (IncorrectArgsNumberApp r nonts nargs)
        (rargs, _, extends) <- unzip3 <$> traverse (descendActionPattern . inferPattern) args
        pure (rargs, rt, concat extends)
      where
        nonts = length onts
        nargs = length args
    _ -> do
      -- We are trying to apply a non-function.
      addError (IllegalApp r t (length args))
      (rargs, _, extends) <- unzip3 <$> traverse (descendActionPattern . inferPattern) args
      pure (rargs, t, concat extends)

-- | The slot each argument of a constructor pattern fills, for R7. An argument
-- keeps its own type as its slot, except that a variable of the constructor's
-- that appears in its result type, wherever it stands in the argument's type, is
-- replaced by the component of the slot it stands for, when the application
-- fills a slot of the same type constructor. In a slot @MAYBE OF FUNCTION FROM
-- NUMBER TO NUMBER@, the argument of @JUST@ fills a slot that holds a function;
-- in a slot @Box OF FUNCTION FROM NUMBER TO NUMBER@, where a @Box@ has a field
-- @LIST OF a@, the field fills a slot that is a @LIST@ of functions.
--
-- Only a regulative action reads a slot, so a constructor pattern anywhere else
-- keeps its argument types as they are.
argumentSlots :: Maybe (Type' Resolved) -> Type' Resolved -> [Type' Resolved] -> Check [Type' Resolved]
argumentSlots Nothing _ argts = pure argts
argumentSlots (Just slot) result argts = do
  inAction <- inActionPattern
  if not inAction then pure argts else do
    slotNow <- expandHeadNow slot
    resultNow <- applySubst result
    let components = shapeComponents resultNow slotNow
    for argts \ t -> replaceVariables components <$> applySubst t
  where
    shapeComponents :: Type' Resolved -> Type' Resolved -> [(Int, Type' Resolved)]
    shapeComponents (InfVar _ _ i) c = [(i, c)]
    shapeComponents (TyApp _ n ts) (TyApp _ m cs)
      | getUnique n == getUnique m, length ts == length cs = concat (zipWith shapeComponents ts cs)
    shapeComponents _ _ = []

    replaceVariables :: [(Int, Type' Resolved)] -> Type' Resolved -> Type' Resolved
    replaceVariables cs = go
      where
        go = \ case
          InfVar a r i  -> fromMaybe (InfVar a r i) (lookup i cs)
          TyApp a n ts  -> TyApp a n (go <$> ts)
          Fun a onts r  -> Fun a [MkOptionallyNamedType oa mname (go t) | MkOptionallyNamedType oa mname t <- onts] (go r)
          Forall a ns t -> Forall a ns (go t)
          t@Type {}     -> t

-- | A type after the substitution so far, with a type synonym at its head
-- expanded.
expandHeadNow :: Type' Resolved -> Check (Type' Resolved)
expandHeadNow = go synonymExpansionFuel
  where
    go :: Int -> Type' Resolved -> Check (Type' Resolved)
    go fuel ty = do
      ty' <- applySubst ty
      case ty' of
        TyApp _ n ts
          | fuel > 0 -> tryExpandTypeSynonym n ts >>= maybe (pure ty') (go (fuel - 1))
        _ -> pure ty'

-- ----------------------------------------------------------------------------
-- Forward References high level helpers
-- ----------------------------------------------------------------------------

-- | The guard against a type synonym that refers to itself.
--
-- A recursive synonym has no finite expansion, so it would send the
-- synonym-expanding loops of "L4.TypeCheck.Unify" into infinite regress. The
-- fuel there bounds the depth of that regress, not its work: two synonyms that
-- each name themselves twice, unified with each other, ran past 4 GiB. So a
-- synonym in a cycle is given no body at all, and reported as
-- 'CyclicTypeSynonyms'.
--
-- This reads the references themselves, once every body is resolved. A body
-- names the 'Unique' of the synonym each type application in it resolved to,
-- whatever it was spelled (an alias, a name at the wrong number of
-- arguments), and a name that did not resolve (an ambiguity, an unknown name)
-- names none. A cycle among those is a cycle of expansions. It cannot reject a
-- program the checker accepts correctly: a reference cycle among synonyms has
-- no finite expansion.
--
-- An earlier version on unstable also compared spellings, before anything
-- was resolved. That reads a name for what it looks like, so a record, an
-- import, or a synonym of the same name and another arity was taken for the
-- synonym itself and valid programs were rejected, while a use at the wrong
-- number of arguments was not seen.
quarantineResolvedSynonymCycles :: [DeclChecked DeclareOrAssume] -> Check [DeclChecked DeclareOrAssume]
quarantineResolvedSynonymCycles decls = do
  for_ cycles \ cyc -> case cyc of
    []                       -> pure ()
    (_, firstName, _) : _ ->
      errorContext (WhileCheckingDeclare firstName) $
        addError (CyclicTypeSynonyms [ n | (_, n, _) <- cyc ])
  pure (map quarantine decls)
  where
    -- Every synonym that still has a body, in declaration order: the unique
    -- all its spellings share, its declared name, and the uniques its body
    -- applies.
    synonyms :: [(Unique, Name, [Unique])]
    synonyms =
      [ (getUnique r, getOriginal r, map getUnique (bodyHeads body))
      | MkDeclChecked _ cis <- decls
      , MkCheckInfo (r : _) (KnownType _ _ (Just body)) <- cis
      ]

    -- Every 'Resolved' in head (type constructor \/ type variable) position
    -- within a type, outermost first: exactly the names the type is built
    -- from, not whatever 'Resolved's an 'Anno' payload holds.
    bodyHeads :: Type' Resolved -> [Resolved]
    bodyHeads = \ case
      Type _        -> []
      TyApp _ n ts  -> n : concatMap bodyHeads ts
      Fun _ onts t  -> concatMap (bodyHeads . optionallyNamedTypeType) onts ++ bodyHeads t
      Forall _ _ t  -> bodyHeads t
      InfVar {}     -> []

    -- Each cycle's members in declaration order, the cycles in the order of
    -- their first members.
    cycles :: [[(Unique, Name, [Unique])]]
    cycles =
      map (map snd)
        . List.sortOn (map fst)
        $ [ List.sortOn fst members
          | CyclicSCC members <- stronglyConnComp [ (ix, u, deps) | ix@(_, (u, _, deps)) <- indexed ]
          ]

    indexed :: [(Int, (Unique, Name, [Unique]))]
    indexed = zip [0 ..] synonyms

    quarantine :: DeclChecked DeclareOrAssume -> DeclChecked DeclareOrAssume
    quarantine d = d { publicNames = map unbody d.publicNames }

    unbody :: CheckInfo -> CheckInfo
    unbody ci = case ci of
      MkCheckInfo (r : _) (KnownType k ps (Just _))
        | getUnique r `Set.member` cyclic -> ci { checkEntity = KnownType k ps Nothing }
      _ -> ci

    cyclic :: Set Unique
    cyclic = Set.fromList [ u | cyc <- cycles, (u, _, _) <- cyc ]

scanDeclares ::
  (a -> Check [DeclTypeSig]) ->
  (a -> Check [DeclChecked DeclareOrAssume]) ->
  a ->
  Check [DeclChecked DeclareOrAssume]
scanDeclares preScanDecl scanDecl a = do
  rdeclareTypeSigs <- preScanDecl a
  withDeclareTypeSigs rdeclareTypeSigs do
    scanDecl a

-- | Bring a group of local declarations into scope: the @WHERE@, @LET@ and
-- clause-group bindings of one expression. The module's own top level does not
-- come this way ('checkProgram'). The names are marked as lexical locals
-- ('CheckEnv.localBindings'), which 'withDeclares' and 'withDecides' alone do
-- not do, because they also serve the top level.
withScanTypeAndSigEnvironment ::
  (a -> Check [DeclTypeSig]) ->
  (a -> Check [DeclChecked DeclareOrAssume]) ->
  (a -> Check [FunTypeSig]) ->
  a ->
  ([FunTypeSig] -> Check b) ->
  Check b
withScanTypeAndSigEnvironment preScanDecls scanDecl scanTySig a act = do
  rdeclares <- scanDeclares preScanDecls scanDecl a
  withDeclares rdeclares $ local (markLocalBindings (foldMap (.publicNames) rdeclares)) do
    rdecides <- scanTySig a
    withDecides rdecides $ local (markLocalBindings (fmap (.name) rdecides)) $ do
      act rdecides

-- | @'withQualified' rs ce@ takes a list of 'Resolved' names and creates
-- a 'CheckInfo' of @rs@ pointing to the @ce@ 'CheckInfo'.
-- Additionally, we generate qualified names for each @rs@ based on the
-- current stack of 'Section Name's in which the idenfier is defined.
--
-- For example, if we define a function like this:
--
-- @
--   § `Section A` AKA a
--   DEFINE foo ...
-- @
--
-- then @foo@ is defined within the section @`Section A`@ aka @a@.
-- This function would then generate the following names:
--
-- @
-- ["foo", "`Section A`.foo", "a.foo"]
-- @
--
-- All of these can be used to refer to @foo@.
withQualified :: [Resolved] -> CheckEntity -> Check CheckInfo
withQualified rs ce = do
  sects <- asks (.sectionStack)
  case nonEmpty sects of
    Nothing -> pure $ makeKnownMany rs ce
    Just (neSects :: NonEmpty (NonEmpty Text)) -> do
      let
        go :: Resolved -> Check [Resolved]
        go r = do
          let
            n = getName r
          case rawName n of
            NormalName t -> do
              let
                newNames =
                  [ MkName (getAnno n) (QualifiedName qual t)
                  | qual <- toList $ sequence neSects
                  ]
              -- Use defAka to share the same Unique as the original entity
              -- This ensures the evaluator can find the entity via qualified name
              traverse (defAka r) newNames
            PreDef _ -> pure []
            QualifiedName _ _ -> pure []

      qualRs <- Extra.concatMapM go rs
      pure $ makeKnownMany (rs <> qualRs) ce

-- ----------------------------------------------------------------------------
-- Phase 1: Scan & Check Type Declarations (DECLARE & ASSUME)
-- ----------------------------------------------------------------------------

inferTyDeclModule :: Module Name -> Check [DeclChecked DeclareOrAssume]
inferTyDeclModule (MkModule _ _ sects) =
  inferTyDeclSection sects

inferTyDeclSection :: Section Name -> Check [DeclChecked DeclareOrAssume]
inferTyDeclSection (MkSection _ _ _ topDecls) =
  concat <$> traverse inferTyDeclTopLevel topDecls

inferTyDeclLocalDecl :: LocalDecl Name -> Check (Maybe (DeclChecked DeclareOrAssume))
inferTyDeclLocalDecl = \ case
  LocalDecide _ _ -> pure Nothing
  LocalAssume _ p -> ((Right <$>) <$>) <$> inferTyDeclAssume p

inferTyDeclTopLevel :: TopDecl Name -> Check [DeclChecked DeclareOrAssume]
inferTyDeclTopLevel = \ case
  Declare   _ p -> maybeToList <$> ((Left <$>) <$>) <$> inferTyDeclDeclare p
  Decide    _ _ -> pure []
  Assume    _ p -> maybeToList <$> ((Right <$>) <$>) <$> inferTyDeclAssume p
  Directive _ _ -> pure []
  Import    _ _ -> pure []
  Section   _ s -> withSectionImports s (inferTyDeclSection s)
  Timezone  _ _ -> pure []

inferTyDeclDeclare :: Declare Name -> Check (Maybe (DeclChecked (Declare Resolved)))
inferTyDeclDeclare (MkDeclare ann _tysig appForm t) = prune $
  errorContext (WhileCheckingDeclare (getName appForm)) do
    lookupDeclTypeSigByAnno ann >>= \ declHead -> do
        extendKnownMany declHead.tyVars do
          extendTySynonym <- inferTypeNameAndSynonym declHead.rappForm declHead.typeSynonym
          (rt, extendsTyDecl) <- inferTypeDecl declHead.rappForm t
          -- See Note [Adding type information to all binders]
          -- TODO: if we did this later during typecheck, we would be
          -- able to forward reference functions.
          declare <- MkDeclare ann
            <$> traverse resolvedType declHead.rtysig
            <*> traverse resolvedType declHead.rappForm
            <*> pure rt
            >>= nlgDeclare

          pure $ Just MkDeclChecked
            { payload = declare
            , publicNames = extendTySynonym : extendsTyDecl
            }

inferTyDeclAssume :: Assume Name -> Check (Maybe (DeclChecked (Assume Resolved)))
inferTyDeclAssume (MkAssume ann _tysig appForm (Just (Type tann))) =
  -- declaration of a type
  errorContext (WhileCheckingAssume (getName appForm)) do
    lookupDeclTypeSigByAnno ann >>= \ declHead -> do
        assume <- extendKnownMany (declHead.name:declHead.tyVars) do
          traverse resolvedType (MkAssume ann declHead.rtysig declHead.rappForm (Just (Type tann)))
            >>= nlgAssume
        pure $ Just $ MkDeclChecked
          { payload = assume
          , publicNames = [declHead.name]
          }
inferTyDeclAssume (MkAssume _   _      _        _) = pure Nothing

scanTyDeclModule :: Module Name -> Check [DeclTypeSig]
scanTyDeclModule (MkModule _ _ sects) =
  scanTyDeclSection sects

scanTyDeclSection :: Section Name -> Check [DeclTypeSig]
scanTyDeclSection (MkSection _ _ _ topDecls) =
  concat <$> traverse scanTyDeclTopLevel topDecls

scanTyDeclTopLevel :: TopDecl Name -> Check [DeclTypeSig]
scanTyDeclTopLevel = \ case
  Declare   _ p -> List.singleton <$> scanTyDeclDeclare p
  Decide    _ _ -> pure []
  Assume    _ p -> maybeToList <$> scanTyDeclAssume p
  Directive _ _ -> pure []
  Import    _ _ -> pure []
  Section   _ s -> withSectionImports s (scanTyDeclSection s)
  Timezone  _ _ -> pure []

scanTyDeclLocalDecl :: LocalDecl Name -> Check (Maybe DeclTypeSig)
scanTyDeclLocalDecl = \ case
  LocalDecide _ _ -> pure Nothing
  LocalAssume _ p -> scanTyDeclAssume p

scanTyDeclDeclare :: Declare Name -> Check DeclTypeSig
scanTyDeclDeclare (MkDeclare ann tysig appForm decl) = prune $
  errorContext (WhileCheckingDeclare (getName appForm)) do
    (rappForm, rtysig) <- checkTypeAppFormTypeSigConsistency appForm tysig
    extendTyVars <- inferTypeAppForm' rappForm rtysig
    extendTyName <- inferTypeName rappForm decl
    name <- withQualified extendTyName.names extendTyName.checkEntity
    pure $ MkDeclTypeSig
      { anno = ann
      , rtysig
      , typeSynonym = isTypeSynonym decl
      , rappForm
      , tyVars = [extendTyVars]
      , name
      }
  where
    isTypeSynonym = \ case
      SynonymDecl _ ty -> Just ty
      _ -> Nothing

scanTyDeclAssume :: Assume Name -> Check (Maybe DeclTypeSig)
scanTyDeclAssume (MkAssume ann tysig appForm (Just (Type _tann))) = do
  -- declaration of a type
  errorContext (WhileCheckingAssume (getName appForm)) do
    (rappForm, rtysig) <- checkTypeAppFormTypeSigConsistency appForm tysig
    extendTyVars <- inferTypeAppForm' rappForm rtysig
    -- TODO: do we ever check the result kind?
    let
      extendTyName =
        makeKnownMany
          (appFormHeads rappForm)
          (KnownType (kindOfAppForm rappForm)
            (view appFormArgs rappForm)
            Nothing
          )

    name <- withQualified extendTyName.names extendTyName.checkEntity
    pure $ Just $ MkDeclTypeSig
      { anno = ann
      , rtysig
      , typeSynonym = Nothing
      , rappForm = rappForm
      , tyVars = [extendTyVars]
      , name = name
      }
scanTyDeclAssume _ = do
  pure Nothing

-- ----------------------------------------------------------------------------
-- Call-site Mixfix Pattern Matching
-- ----------------------------------------------------------------------------

-- | Check if a CheckEntity is a term (as opposed to a type, section, or type variable).
-- This is used to filter environment lookups when we specifically need term bindings.
isTermEntity :: (Unique, Name, CheckEntity) -> Bool
isTermEntity (_, _, KnownTerm _ _) = True
isTermEntity _ = False

-- | Is this a type whose values cannot be compared, as it stands now? It is a
-- function type, or a type application with one among its arguments (a @LIST
-- OF@ functions, a @MAYBE@ of one, any constructor's), read after the
-- substitution so far and through type synonyms. The field types of a record
-- are not read: a record with a function field is a limit of the rule (spec
-- \"Limits of this change\").
holdsFunctionNow :: Type' Resolved -> Check Bool
holdsFunctionNow = go synonymExpansionFuel
  where
    go :: Int -> Type' Resolved -> Check Bool
    go fuel ty = do
      ty' <- applySubst ty
      case ty' of
        Fun {}        -> pure True
        Forall _ _ t  -> go fuel t
        TyApp _ n ts  -> do
          expanded <- if fuel > 0 then tryExpandTypeSynonym n ts else pure Nothing
          case expanded of
            Just t' -> go (fuel - 1) t'
            Nothing -> or <$> traverse (go fuel) ts
        _             -> pure False

-- | Is this type settled, and without a function in it? It is read after the
-- substitution so far and through type synonyms, as 'holdsFunctionNow' reads
-- one, and is no when it is or holds a function, and no when any part of it is
-- an unsolved variable. The field types of a record are not read.
settledAndComparableNow :: Type' Resolved -> Check Bool
settledAndComparableNow = go synonymExpansionFuel
  where
    go :: Int -> Type' Resolved -> Check Bool
    go fuel ty = do
      ty' <- applySubst ty
      case ty' of
        Fun {}        -> pure False
        InfVar {}     -> pure False
        Forall _ _ t  -> go fuel t
        TyApp _ n ts  -> do
          expanded <- if fuel > 0 then tryExpandTypeSynonym n ts else pure Nothing
          case expanded of
            Just t' -> go (fuel - 1) t'
            Nothing -> and <$> traverse (go fuel) ts
        _             -> pure True

-- | Does this type have a type variable of the rule in it, as the type stands
-- now, through type synonyms? A type variable, the one a @GIVEN a IS A TYPE@
-- brings into scope, stands for any type and may be a function.
mentionsTypeVariableNow :: Type' Resolved -> Check Bool
mentionsTypeVariableNow = go synonymExpansionFuel
  where
    go :: Int -> Type' Resolved -> Check Bool
    go fuel ty = do
      ty' <- applySubst ty
      case ty' of
        Fun _ onts r -> or <$> traverse (go fuel) (r : map optionallyNamedTypeType onts)
        Forall _ _ t -> go fuel t
        TyApp _ n ts -> do
          isVariable <- asks \ env -> case Map.lookup (getUnique n) env.entityInfo of
            Just (_, KnownTypeVariable) -> True
            _                           -> False
          expanded <- if fuel > 0 then tryExpandTypeSynonym n ts else pure Nothing
          case expanded of
            Just t'            -> go (fuel - 1) t'
            Nothing | isVariable -> pure True
                    | otherwise  -> or <$> traverse (go fuel) ts
        _            -> pure False

-- | Walk the type of a pinned value and the type of the slot it fills together,
-- after the substitution so far and through type synonyms. Is there an unsolved
-- variable in the value's type at a place where the slot holds a function, with
-- the known part of the value's type agreeing with the slot's everywhere else?
--
-- The known parts agree where both are applications of the same type
-- constructor to the same number of arguments, which are then walked in turn.
-- An unsolved variable agrees with whatever the slot has at its place, and is
-- the answer when that holds a function. A place where the slot is itself an
-- unsolved variable agrees, and holds nothing. Any other pair disagrees, and the
-- answer is no: unification reports the mismatch, which is the error the author
-- needs, not advice to pin something that can be compared.
unsolvedStandsWhereSlotHolds :: Type' Resolved -> Type' Resolved -> Check Bool
unsolvedStandsWhereSlotHolds value slot = (== Just True) <$> walk value slot
  where
    -- Nothing: the known parts disagree. Just b: they agree, and b says whether
    -- an unsolved variable of the value stands where the slot holds a function.
    walk :: Type' Resolved -> Type' Resolved -> Check (Maybe Bool)
    walk v s = do
      v' <- expandHeadNow v
      s' <- expandHeadNow s
      case (v', s') of
        (InfVar {}, _) -> Just <$> holdsFunctionNow s'
        (_, InfVar {}) -> pure (Just False)
        (TyApp _ n vs, TyApp _ m ss)
          | getUnique n == getUnique m, length vs == length ss ->
              fmap (fmap or . sequenceA) (zipWithM walk vs ss)
        _ -> pure Nothing

-- | The element type of a list type, as it stands now: after the substitution
-- so far and through type synonyms.
listElementNow :: Type' Resolved -> Check (Maybe (Type' Resolved))
listElementNow = go synonymExpansionFuel
  where
    go :: Int -> Type' Resolved -> Check (Maybe (Type' Resolved))
    go fuel ty = do
      ty' <- applySubst ty
      case ty' of
        TyApp _ n [e]
          | getUnique n == listUnique -> pure (Just e)
        TyApp _ n ts
          | fuel > 0 -> tryExpandTypeSynonym n ts >>= maybe (pure Nothing) (go (fuel - 1))
        _ -> pure Nothing

-- | A type without the quantifier of a polymorphic function, whose variables
-- then read as the function's declaration names them.
withoutForall :: Type' n -> Type' n
withoutForall = \ case
  Forall _ _ t -> withoutForall t
  t            -> t

-- | The type to show for a pinned expression that is a name: its declared type,
-- so that a polymorphic function reads @FUNCTION FROM LIST OF a TO NUMBER@ and
-- not with the inference variable it was instantiated at. Any other
-- expression, and a name with no declaration known, is shown at the type it was
-- checked at.
declaredTypeOf :: Expr Resolved -> Type' Resolved -> Check (Type' Resolved)
declaredTypeOf e fallback = case e of
  App _ r [] -> do
    ei <- asks (.entityInfo)
    case Map.lookup (getUnique r) ei of
      Just (_, KnownTerm t _) -> applySubst (withoutForall t)
      _                       -> pure fallback
  _ -> pure fallback

-- | Is this a function type as it stands now? The type is read after the
-- substitution so far, and through type synonyms: an inference variable that
-- has been solved to a function, and a name that stands for one (@DECLARE
-- Pricer IS A FUNCTION FROM NUMBER TO NUMBER@), are function types too.
isFunctionTypeNow :: Type' Resolved -> Check Bool
isFunctionTypeNow = go synonymExpansionFuel
  where
    go :: Int -> Type' Resolved -> Check Bool
    go fuel ty = do
      ty' <- applySubst ty
      case ty' of
        Fun {}        -> pure True
        Forall _ _ t  -> go fuel t
        TyApp _ n ts
          | fuel > 0  -> tryExpandTypeSynonym n ts >>= maybe (pure False) (go (fuel - 1))
        _             -> pure False

scanFunSigModule :: Module Name -> Check [FunTypeSig]
scanFunSigModule (MkModule _ _ sects) =
  scanFunSigSection sects

scanFunSigSection :: Section Name -> Check [FunTypeSig]
scanFunSigSection (MkSection _ name maka topDecls) =
  concat <$> traverse (extendSectionStack . scanFunSigTopLevel) topDecls
  where
    extendSectionStack = case name of
      Nothing -> id
      Just n -> pushSection (fmap rawNameToText $ (rawName n) :| maybe [] akaToRawNames maka )

    akaToRawNames :: Aka Name -> [RawName]
    akaToRawNames (MkAka _ ns) = fmap rawName ns

scanFunSigTopLevel :: TopDecl Name -> Check [FunTypeSig]
scanFunSigTopLevel = \ case
  Declare   _ _ -> pure []
  Decide    _ p -> List.singleton <$> scanFunSigDecide p
  Assume    _ p -> maybeToList <$> scanFunSigAssume p
  Directive _ _ -> pure []
  Import    _ _ -> pure []
  Section   _ s -> withSectionImports s (scanFunSigSection s)
  Timezone  _ _ -> pure []

scanFunSigLocalDecl :: LocalDecl Name -> Check (Maybe FunTypeSig)
scanFunSigLocalDecl = \ case
  LocalDecide _ p -> Just <$> scanFunSigDecide p
  LocalAssume _ p -> scanFunSigAssume p

scanFunSigDecide :: Decide Name -> Check FunTypeSig
scanFunSigDecide d@(MkDecide _ tysig appForm _) = prune $
  decideErrorContext d do
    (inputsSig, givenInputs) <- clauseInputsAgainstGiven d
    (rappForm, rtysig, extendsTySig) <- checkTermAppFormTypeSigConsistency appForm inputsSig
    unboundInputs <- extendKnownMany extendsTySig (givenInputsInScope givenInputs)
    -- Determine if this DECIDE is a synthetic computed field function
    cfMap <- asks (.computedFields)
    let funcRawName = rawName (getName appForm)
        kind = if any (Set.member funcRawName) (Map.elems cfMap)
               then ComputedSelector else Computable
    (ce, rt, result, extendsAppForm) <- extendKnownMany extendsTySig do
      inferTermAppForm rappForm rtysig
    -- Override TermKind: use ComputedSelector for computed field functions
    let ce' = case ce of
          KnownTerm t _ -> KnownTerm t kind
          other         -> other
    dty <- setAnnResolvedType rt (Just kind) d
    name <- withQualified (appFormHeads rappForm) ce'
    -- Extract mixfix pattern info by comparing AppForm against GIVEN parameters
    let mMixfix = extractMixfixInfo tysig appForm
    -- For mixfix functions, also register under the canonical name
    -- (e.g., "tax on _ item costing _ as GST in _") as an alias.
    -- This enables unambiguous resolution when multiple mixfix functions
    -- share the same first keyword.
    name' <- case (mMixfix, name.names) of
      (Just info, origResolved:_) -> do
        canonResolved <- defAka origResolved (canonicalMixfixNameOf info origResolved)
        pure name { names = name.names ++ [canonResolved] }
      _ -> pure name
    pure $ MkFunTypeSig
      { anno = getAnno dty
      , rtysig
      , rappForm
      , resultType = result
      , name = name'
      , arguments = extendsTySig <> extendsAppForm <> unboundInputs
      , mixfixInfo = mMixfix
      }

-- | The name a mixfix rule's calls refer to, such as @_ plus _@. It carries
-- the location of the rule's own name, read off a hole as a clause's
-- generated name's is, and none of its tokens, so that go to definition from
-- a call, and an error that names the rule, point at the rule: in an
-- importing module too, where the rule's own definition is not in the syntax
-- tree.
canonicalMixfixNameOf :: MixfixInfo -> Resolved -> Name
canonicalMixfixNameOf info rule =
  MkName (mkAnno [mkHoleWithSrcRangeHint (rangeOf rule)]) (canonicalMixfixName info)

scanFunSigAssume :: Assume Name -> Check (Maybe FunTypeSig)
scanFunSigAssume (MkAssume _ _     _       (Just (Type _tann))) = pure Nothing
scanFunSigAssume a@(MkAssume _ tysig appForm mt) = do
  -- declaration of a term
  let tysig' = mergeResultTypeInto tysig mt
  errorContext (WhileCheckingAssume (getName appForm)) do
    (rappForm, rtysig, extendsTySig) <- checkTermAppFormTypeSigConsistency appForm tysig'
    (ce, rt, result, extendsAppForm) <- inferTermAppForm rappForm rtysig
    aty <- setAnnResolvedType rt (Just Assumed) a
    name <- withQualified (appFormHeads rappForm) ce
    -- Extract mixfix pattern info by comparing AppForm against GIVEN parameters
    let mMixfix = extractMixfixInfo tysig' appForm
    -- For mixfix functions, also register under the canonical name
    name' <- case (mMixfix, name.names) of
      (Just info, origResolved:_) -> do
        canonResolved <- defAka origResolved (canonicalMixfixNameOf info origResolved)
        pure name { names = name.names ++ [canonResolved] }
      _ -> pure name
    pure $ Just $ MkFunTypeSig
      { anno = getAnno aty
      , rtysig
      , rappForm = rappForm
      , resultType = result
      , name = name'
      , arguments = extendsTySig <> extendsAppForm
      , mixfixInfo = mMixfix
      }
  where
    -- In the specific case where we have no GIVETH, but a type for the ASSUME itself,
    -- we merge the GIVEN part with the ASSUME type to get a full type signature.
    --
    -- If we don't do that, something like
    --
    -- @
    -- GIVEN a
    -- ASSUME foo IS AN a
    -- @
    --
    -- would go wrong, because the pre-scan would ignore the use of the type variable
    -- and we could no longer get a polymorphic type.
    --
    mergeResultTypeInto :: TypeSig Name -> Maybe (Type' Name) -> TypeSig Name
    mergeResultTypeInto typesig@(MkTypeSig _ (MkGivenSig _ []) Nothing) (Just _) =
      typesig
    mergeResultTypeInto (MkTypeSig ann given Nothing) (Just t) =
      MkTypeSig ann given (Just (MkGivethSig emptyAnno t))
    mergeResultTypeInto typesig _ =
      typesig

-- ----------------------------------------------------------------------------
-- Desugaring Utilities
-- ----------------------------------------------------------------------------

desugarBinOpToFunction :: RawName -> Expr Name -> Anno -> Expr Name -> Expr Name -> Check (Expr Name)
desugarBinOpToFunction name g ann e1 e2 = do
  args <- rewriteBinOpAnno g e1 e2
  pure $ App (annoNoFunName ann args) (MkName emptyAnno name) args
  where
  annoNoFunName a as =
    fixAnnoSrcRange
      Anno
        { extra = a.extra
        , range = a.range
        , payload = [mkHoleWithSrcRangeHint Nothing, mkHoleWithSrcRange as]
        }

desugarUnaryOpToFunction :: RawName -> Expr Name -> Anno -> Expr Name -> Check (Expr Name)
desugarUnaryOpToFunction name g ann e  = do
  args <- rewriteUnaryOpAnno g e
  pure $ App (annoNoFunName ann args) (MkName emptyAnno name) args
  where
  annoNoFunName a as =
    fixAnnoSrcRange
      Anno
        { extra = a.extra
        , range = a.range
        , payload = [mkHoleWithSrcRangeHint Nothing, mkHoleWithSrcRange as]
        }

-- | Infer the call that 'desugarBinOpToFunction' or 'desugarUnaryOpToFunction'
-- made of an operator expression. The given contexts ('binaryOperands',
-- 'prefixOperand') name its operands in a type error after the operator the
-- author wrote, not after the function it is checked as, such as @__PLUS__@
-- for @+@ (predefined, or an overload the source defines).
inferOperatorApp :: Maybe (Int -> ExpectationContext) -> Expr Name -> Check (Expr Resolved, Type' Resolved)
inferOperatorApp argContext = \ case
  App ann n es -> inferApp argContext ann n es
  e            -> inferExpr' Nothing e

-- | The operands of a binary operator expression with this annotation, by
-- position. 'Nothing' if the operator is not written in the source.
binaryOperands :: Anno -> Maybe (Int -> ExpectationContext)
binaryOperands ann = (\ op i -> ExpectOperatorArgContext op (Just i)) <$> operatorAsWritten ann

-- | The operand of a prefix operator expression, such as NOT, with this
-- annotation. 'Nothing' if the operator is not written in the source.
prefixOperand :: Anno -> Maybe (Int -> ExpectationContext)
prefixOperand ann = (\ op _ -> ExpectOperatorArgContext op Nothing) <$> operatorAsWritten ann

-- | An operator as its author wrote it, such as @+@, @PLUS@ or @AT LEAST@: the
-- tokens in the annotation of the operator expression, without parentheses
-- written around the expression. 'Nothing' if there are none, as for the NOT
-- of @l UNLESS r@.
operatorAsWritten :: Anno -> Maybe Text
operatorAsWritten ann =
  case [ Lexer.displayPosToken t
       | AnnoCsn _ cluster <- ann.payload
       , t <- cluster.payload.tokens
       , t.payload `notElem` [Lexer.TSymbols Lexer.TPOpen, Lexer.TSymbols Lexer.TPClose]
       ] of
    []  -> Nothing
    ops -> Just (Text.unwords ops)

-- | Set the inert context for Inert nodes and convert string literals to Inert.
-- String literals are only converted when they appear as direct operands of
-- boolean operators (AND/OR/RAnd/ROr), not inside other expressions.
-- When descending into nested boolean operators, the context is updated:
-- AND/RAnd -> InertCtxAnd, OR/ROr -> InertCtxOr.
setInertContext :: InertContext -> Expr Name -> Expr Name
setInertContext = go True  -- True = we're at top level or direct boolean operand
  where
    -- go True means we should convert strings to Inert (direct boolean operand)
    -- go False means we should preserve strings (inside other expressions)
    go convertStrings ctx = \ case
      Inert ann txt _ -> Inert ann txt ctx
      -- String literals in direct boolean context become Inert nodes
      Lit ann (StringLit _ txt) | convertStrings -> Inert ann txt ctx
      -- Boolean operators: update context when descending into nested operators
      And ann e1 e2 -> And ann (go True InertCtxAnd e1) (go True InertCtxAnd e2)
      Or ann e1 e2 -> Or ann (go True InertCtxOr e1) (go True InertCtxOr e2)
      RAnd ann e1 e2 -> RAnd ann (go True InertCtxAnd e1) (go True InertCtxAnd e2)
      ROr ann e1 e2 -> ROr ann (go True InertCtxOr e1) (go True InertCtxOr e2)
      -- NOT is boolean but its operand should still convert strings, inheriting context
      Not ann e -> Not ann (go True ctx e)
      -- IMPLIES is boolean, inheriting context
      Implies ann e1 e2 -> Implies ann (go True ctx e1) (go True ctx e2)
      -- Non-boolean operators: stop converting strings in their operands
      Equals ann e1 e2 -> Equals ann (go False ctx e1) (go False ctx e2)
      Plus ann e1 e2 -> Plus ann (go False ctx e1) (go False ctx e2)
      Minus ann e1 e2 -> Minus ann (go False ctx e1) (go False ctx e2)
      Times ann e1 e2 -> Times ann (go False ctx e1) (go False ctx e2)
      DividedBy ann e1 e2 -> DividedBy ann (go False ctx e1) (go False ctx e2)
      Modulo ann e1 e2 -> Modulo ann (go False ctx e1) (go False ctx e2)
      Cons ann e1 e2 -> Cons ann (go False ctx e1) (go False ctx e2)
      Leq ann e1 e2 -> Leq ann (go False ctx e1) (go False ctx e2)
      Geq ann e1 e2 -> Geq ann (go False ctx e1) (go False ctx e2)
      Lt ann e1 e2 -> Lt ann (go False ctx e1) (go False ctx e2)
      Gt ann e1 e2 -> Gt ann (go False ctx e1) (go False ctx e2)
      Proj ann e n -> Proj ann (go False ctx e) n
      Lam ann sig e -> Lam ann sig (go False ctx e)
      App ann n es -> App ann n (map (go False ctx) es)
      AppNamed ann n nes order -> AppNamed ann n (map (goNamed ctx) nes) order
      Phrase ann es -> Phrase ann (map (go False ctx) es)
      IfThenElse ann b t e -> IfThenElse ann (go True ctx b) (go False ctx t) (go False ctx e)
      MultiWayIf ann gs o -> MultiWayIf ann (map (goGuarded ctx) gs) (go False ctx o)
      Regulative ann obl -> Regulative ann (goObl ctx obl)
      Consider ann e branches -> Consider ann (go False ctx e) (map (goBranch ctx) branches)
      Percent ann e -> Percent ann (go False ctx e)
      List ann es -> List ann (map (go False ctx) es)
      Where ann e ds -> Where ann (go convertStrings ctx e) (map (goLocalDecl ctx) ds)
      LetIn ann ds e -> LetIn ann (map (goLocalDecl ctx) ds) (go convertStrings ctx e)
      Event ann ev -> Event ann (goEvent ctx ev)
      Fetch ann e -> Fetch ann (go False ctx e)
      Env ann e -> Env ann (go False ctx e)
      Post ann e1 e2 e3 -> Post ann (go False ctx e1) (go False ctx e2) (go False ctx e3)
      Concat ann es -> Concat ann (map (go False ctx) es)
      AsString ann e -> AsString ann (go False ctx e)
      Breach ann mp mr -> Breach ann (fmap (go False ctx) mp) (fmap (go False ctx) mr)
      -- 'go False' on the message, NOT 'go True': the REFUSE message is a string
      -- literal and must STAY one. Converting it to an 'Inert' node here would
      -- make @TRUE AND REFUSE "x"@ carry a non-literal message, which the type
      -- checker rejects and the machine cannot read.
      Refuse ann m -> Refuse ann (go False ctx m)
      -- Other leaves don't need transformation
      e@Lit{} -> e

    goNamed ctx' (MkNamedExpr ann n e) = MkNamedExpr ann n (go False ctx' e)
    goGuarded ctx' (MkGuardedExpr ann c f) = MkGuardedExpr ann (go True ctx' c) (go False ctx' f)
    goObl ctx' (MkDeonton ann party action due hence lest) =
      MkDeonton ann (go False ctx' party) (goRAction ctx' action) (fmap (go False ctx') due) (fmap (go False ctx') hence) (fmap (go False ctx') lest)
    goRAction ctx' (MkAction ann modal pat provided) =
      MkAction ann modal pat (fmap (go False ctx') provided)
    goBranch ctx' (MkBranch ann lhs e) = MkBranch ann lhs (go False ctx' e)
    goLocalDecl ctx' = \ case
      LocalDecide ann d -> LocalDecide ann (goDecide ctx' d)
      LocalAssume ann a -> LocalAssume ann a
    goDecide ctx' (MkDecide ann tysig appform e) = MkDecide ann tysig appform (go False ctx' e)
    goEvent ctx' (MkEvent ann p a t atFirst) = MkEvent ann (go False ctx' p) (go False ctx' a) (go False ctx' t) atFirst

-- | Rewrite the 'Anno' of the given arguments @'NonEmpty' ('Expr' 'Name)'@ to
-- include the concrete syntax nodes of the 'Anno' in the @'Expr' 'Name'@.
--
-- Let's assume an 'Expr' for the code:
--
-- @
--   1 PLUS 2
-- @
--
-- We want to desugar this to use a prefix function:
--
-- @
--   \_\_PLUS\_\_ 1 2
-- @
--
-- To make exactprinting still faithful to the original sources, we need
-- to be very careful that it is printed the same way. First, let's look at the
-- 'Anno' for the @1 PLUS 2@ expression:
-- (a @_@ marks an 'AnnoHole'):
--
-- @
--   _ PLUS _
-- @
--
-- The 'Anno' of a function looks like '_ [OF] _', so two holes, one for the name of the function
-- and one for *all* arguments of the function. The first hole is easy to manage, just make
-- sure the 'Name' of the function has an 'emptyAnno', then it is basically skipped over.
-- For the second hole to accurately reproduce the same concrete syntax nodes, we need to be more
-- careful.
--
-- We need to massage now the concrete syntax nodes of '_ PLUS _' into the arguments
-- of the prefix function notation.
-- For each 'AnnoHole' in the original 'Anno', we get all the 'AnnoCsn' that come
-- afterwards and attach them to the 'Anno' of the argument.
-- Note, for the first element, we need to do the same thing for leading 'AnnoCsn' elements.
-- The finalised 'Anno' of each argument should then look like:
--
-- @
--   [[_, " PLUS "], [_]]
-- @
--
-- where the inner holes are then filled by the underlying @'Expr' 'Name'@.
--
-- This works also nicely for parenthesis, the expression @(1 PLUS 2)@
-- is then translated to:
--
-- @
--   [["(", _, " PLUS "], [_, ")"]]
-- @
rewriteBinOpAnno :: Expr Name -> Expr Name -> Expr Name -> Check [Expr Name]
rewriteBinOpAnno expr e1 e2 =
    case csnSlices of
    [beforeFirst, beforeSecond, after] ->
      pure
        [ e1 & annoOf %~ surroundWithCsn beforeFirst beforeSecond
        , e2 & annoOf %~ surroundWithCsn [] after
        ]
    _slices -> do
      addError $ DesugarAnnoRewritingError expr (HoleInfo 2 numberOfAnnoHoles)
      pure []
 where
  annoPieces = (getAnno expr).payload
  csnSlices = splitWhen (isJust . preview #_AnnoHole) annoPieces
  numberOfAnnoHoles = length $ filter (isJust . preview #_AnnoHole) annoPieces

-- | Just like 'rewriteBinOpAnno', but special case for unary function
rewriteUnaryOpAnno :: Expr Name -> Expr Name -> Check [Expr Name]
rewriteUnaryOpAnno expr e =
    case csnSlices of
    [before, after] ->
      pure
        [ e & annoOf %~ surroundWithCsn before after
        ]
    _slices -> do
      addError $ DesugarAnnoRewritingError expr (HoleInfo 2 numberOfAnnoHoles)
      pure []
 where
  annoPieces = (getAnno expr).payload
  csnSlices = splitWhen (isJust . preview #_AnnoHole) annoPieces
  numberOfAnnoHoles = length $ filter (isJust . preview #_AnnoHole) annoPieces

-- | Internal function that takes two lists of concrete syntax nodes and
-- embeds them into the given 'Anno'.
surroundWithCsn :: [AnnoElement] -> [AnnoElement] -> Anno -> Anno
surroundWithCsn before after a =
  fixAnnoSrcRange
    Anno
      { extra = a.extra
      , range = a.range
      , payload = before <> a.payload <> after
      }

-- ----------------------------------------------------------------------------
-- Typecheck Utils
-- ----------------------------------------------------------------------------

-- NOTE: 'severity' now lives in L4.TypeCheck.Types (single canonical
-- mapping, shared with candidate viability and the diagnostic renderers)
-- and is re-exported from here.

prettyCheckErrorWithContext :: CheckErrorWithContext -> [Text]
prettyCheckErrorWithContext (MkCheckErrorWithContext e ctx) =
  prettyCheckErrorContext ctx (prettyCheckError e)

prettyCheckErrorContext :: CheckErrorContext -> [Text] -> [Text]
prettyCheckErrorContext None                             e = e
prettyCheckErrorContext (WhileCheckingDeclare n ctx)     e =
  [ "I found a problem while checking the type declaration of " <> quotedName n <> ":" ]
  <> map ("  " <>) (prettyCheckErrorContext ctx e)
prettyCheckErrorContext (WhileCheckingDecide n ctx)      e =
  [ "I found a problem while checking the definition of " <> quotedName n <> ":" ]
  <> map ("  " <>) (prettyCheckErrorContext ctx e)
prettyCheckErrorContext (WhileCheckingAssume n ctx)      e =
  [ "I found a problem while checking the assumption of " <> quotedName n <> ":" ]
  <> map ("  " <>) (prettyCheckErrorContext ctx e)
prettyCheckErrorContext (WhileCheckingExpression _e ctx) e = prettyCheckErrorContext ctx e
prettyCheckErrorContext (WhileCheckingPattern _p ctx)    e = prettyCheckErrorContext ctx e
prettyCheckErrorContext (WhileCheckingType _t ctx)       e = prettyCheckErrorContext ctx e

-- | For a name that is not in scope here and is in scope under another §
-- heading: which import brings it in there, and how to have it here.
importedUnderHint :: Text -> ImportedUnder -> [Text]
importedUnderHint defines under =
  [ ""
  , modul <> " " <> defines <> " and this file imports " <> modul <> " only under " <> places <> ", so it is in scope only there."
  , "To use it here as well, add `IMPORT " <> prettyLayout under.importedModule <> "` under the heading you are in, or move that IMPORT to the top of the file."
  ]
  where
    modul = quotedName under.importedModule
    places = case under.headings of
      [] -> "a section heading"
      ns -> Text.intercalate " and " [ "§ " <> prettyLayout n | n <- ns ]

prettyCheckError :: CheckError -> [Text]
prettyCheckError (NotReachesConnective site)               =
  [ "On one line, NOT reaches to the end of the line, so this reads as"
  , ""
  , "  " <> prettyLayout (Not emptyAnno site.operand)
  , ""
  , "If that is the meaning, write those brackets in. If only"
  , ""
  , "  " <> prettyLayout site.unit
  , ""
  , "is negated, put the brackets around the NOT and that alone:"
  , ""
  , "  " <> prettyLayout site.narrowed
  , ""
  , "or move the " <> site.connective <> " to a line of its own, starting in the same"
  , "column as the NOT or further left."
  ] <> concat
    [ [ ""
      , "The ^ stands for " <> site.connective <> " here. On a line of its own it would"
      , "copy whatever is above it there, so write " <> site.connective <> " out."
      ]
    | site.copied
    ]
    <> case connectiveReading site.connective of
    Nothing      -> []
    Just reading ->
      [ ""
      , "The readings above write " <> site.connective <> " as " <> reading <> ", which is how L4 reads it."
      ]
prettyCheckError (OutOfScopeError n t elsewhere)           =
  [ "I could not find a definition for the identifier"
  , ""
  , "  " <> prettyLayout n
  , ""
  , "which I have inferred to be of type: "
  , ""
  , "  " <> prettyLayout t
  ] <> foldMap (importedUnderHint "defines it,") elsewhere
prettyCheckError (KindError k ts)                          =
  [ "The arities of the types do not match."
  , "I expected " <> Text.textShow k <> " arguments, but I found " <> Text.textShow (length ts) <> "."
  ]
prettyCheckError (TypeMismatch ec expected given)          =
  prettyTypeMismatch ec expected given
prettyCheckError (InconsistentNameInSignature n Nothing)   =
  [ "The names in a type signature must match those in the definition."
  , ""
  , "However, this name " <> quotedName n <> " appears in the signature"
  , "and not in the definition."
  ]
prettyCheckError (InconsistentNameInSignature n (Just n')) =
  [ "The names in a type signature must match those in the definition."
  , ""
  , "However, this name " <> quotedName n <> " appears in the signature,"
  , "and the corresponding name in the definition is"
  , ""
  , "  " <> prettyNameWithRange n'
  ]
prettyCheckError (InconsistentNameInAppForm n Nothing)     =
  [ "The names in a definition must match those in the type signature."
  , ""
  , "However, this name " <> quotedName n <> " appears in the definition"
  , "and not in the type signature."
  ]
prettyCheckError (InconsistentNameInAppForm n (Just n'))   =
  [ "The names in a definition must match those in the type signature."
  , ""
  , "However, this name " <> quotedName n <> " appears in the definition"
  , "and the corresponding name in the type signature is"
  , ""
  , "  " <> prettyNameWithRange n'
  ]
prettyCheckError (DefinitionInMixfixForm _ rule stray) =
  [ "This definition is written the way the rule"
  , ""
  , "  " <> rule
  , ""
  , "is written, but " <> rawNameToText (rawName stray) <> " is not an input its GIVEN names, so it is read as a rule of its own."
  , "A rule written that way is one definition, with no cases of its own."
  , "To treat some input differently, write the rule once and tell the cases apart inside it with CONSIDER."
  ]
prettyCheckError (ClauseInMixfixForm _ rule) =
  [ "This clause is written the way a rule with a word between its inputs is written, like this one:"
  , ""
  , "  " <> rule
  , ""
  , "A rule written that way is one definition, so it cannot be split into clauses."
  , "Write it once and tell the cases apart inside it with CONSIDER, or write the clauses with a name of their own first, one pattern for each input, as in DECIDE price Red 0 IS ..."
  ]
prettyCheckError (ExportedClausesWithoutGiven _ n) =
  [ quotedName n <> " is published with @export, but its inputs have no names: add a GIVEN that names and types each one." ]
prettyCheckError (ClausePatternCountMismatch _ n patterns inputs) =
  [ "Each clause of " <> quotedName n <> " has " <> counted patterns "pattern"
      <> ", but its GIVEN names " <> counted inputs "input" <> "."
  , "A clause needs one pattern for each input the GIVEN names, in the same order."
  ]
  where
    counted 0 noun = "no " <> noun <> "s"
    counted k noun = Text.textShow k <> " " <> noun <> (if k == 1 then "" else "s")
prettyCheckError (AmbiguousTermError n rs elsewhere)       =
  [ "There are multiple definitions for the identifier"
  , ""
  , "  " <> prettyLayout n
  , ""
  , "and I do not have sufficient information to make a choice between them."
  , "The options are:"
  , ""
  ] ++ map (\ (r, t) -> "  " <> prettyResolvedWithRange r <> " of type " <> prettyLayout t) rs
    ++ foldMap (importedUnderHint "also defines it,") elsewhere
prettyCheckError (AmbiguousTypeError n rs)                 =
  ["There are multiple definitions for the identifier"
  , ""
  , "  " <> prettyLayout n
  , ""
  , "and I do not have sufficient information to make a choice between them."
  , "The options are:"
  , ""
  ] ++ map (\ (r, k) -> "  " <> prettyResolvedWithRange r <> " of arity " <> Text.pack (show k)) rs
prettyCheckError (AmbiguousOperatorError opName)                 =
  ["There are multiple valid types for the operator"
  , ""
  , "  " <> opName
  , ""
  , "in this context and I do not have sufficient information to make a choice between them."
  ] -- TODO(mangoiv): maybe we can do better here by providing the types that are available?
    -- I don't see how to make this not ad-hoc, though.
prettyCheckError InternalAmbiguityError                    =
  [ "I've encountered an internal ambiguity error."
  , "This means I have encountered a name ambiguity at a position where"
  , "I did not expect this to be possible. This is an error in this system"
  , "and should be reported as a bug."
  ]
prettyCheckError (NonDistinctError ndc nns)                  =
  prettyNonDistinctContext ndc ++
  [ ""
  , "But the following names have multiple occurrences:"
  , ""
  ] ++ map prettyNameWithRange (concat nns)
prettyCheckError (IncorrectArgsNumberApp r expected given)   =
  [ "The function"
  , ""
  , "  " <> prettyResolvedWithRange r
  , ""
  , "expects " <> prettyCount expected "argument" <> ","
  , "but you are applying it to " <> prettyCount given "argument" <> " here."
  ]
prettyCheckError (IllegalApp r t n)                          =
  [ "You are trying to apply"
  , ""
  , "  " <> prettyResolvedWithRange r <> " of type " <> prettyLayout t
  , ""
  , "(which is not a function) to " <> prettyCount n "argument" <> " here."
  ]
prettyCheckError (IllegalAppNamed r t)                       =
  [ "You are trying to apply"
  , ""
  , "  " <> prettyResolvedWithRange r <> " of type " <> prettyLayout t
  , ""
  , "(which is not a function) to (named) arguments here."
  ]
prettyCheckError (IncompleteAppNamed r onts)               =
  [ "In the application of"
  , ""
  , "  " <> prettyResolvedWithRange r
  , ""
  , "you forgot to supply the following arguments:"
  , ""
  ] ++ map (\ ont -> "  " <> prettyOptionallyNamedType ont) onts
-- A '#CHECK' over a polymorphic term carries residual inference variables,
-- and the raw layout prints them as the checker's gensyms (@a24@) — not a name
-- in any scope, and different after every edit. Render for display instead:
-- stable @a@, @b@, … by order of first appearance, exactly as hover does.
prettyCheckError (CheckInfo t _)                           = [prettyTypeForDisplay t]
prettyCheckError (IllegalTypeInKindSignature t)            =
  [ "In a signature of a type declaration, all parameters must be of type"
  , ""
  , "  TYPE"
  , ""
  , "but this one has type"
  , ""
  , "  " <> prettyLayout t
  ]
prettyCheckError (MissingEntityInfo r)                     =
  [ "I've encountered a resolved name that has no additional information"
  , "stored for it:"
  , ""
  , "  " <> prettyLayout r
  , ""
  , "This is an error in this system and should be reported as a bug."
  ]
prettyCheckError (DesugarAnnoRewritingError context errorInfo) =
  [ "Error while desugaring:"
  , "While trying to desugar the expression"
  , ""
  , "  " <> prettyLayout context
  , ""
  , "We ran into the error:"
  , "The source annotation are not matching the expected number of arguments."
  , "Expected " <> Text.textShow (errorInfo.expected) <> " holes but got: " <> Text.textShow (errorInfo.got)
  ]
prettyCheckError (CheckWarning warning) = prettyCheckWarning warning
prettyCheckError (AmbiguousPhrase one other) =
  [ "This can be read in more than one way, such as"
  , ""
  , "  " <> one
  , "  " <> other
  , ""
  , "Add brackets to say which is meant."
  ]
prettyCheckError (UnreadablePhrase [] _) =
  [ "I cannot read this. Items written in a row are read as a call,"
  , "but neither of the first two items here is a function."
  ]
prettyCheckError (UnreadablePhrase rules hidden) =
  [ "I cannot read this as a call of"
  , ""
  ] <> map (\ r -> "  " <> rawNameToText r) rules <>
  [ ""
  , "Check that the words are in that order, and that every input is there."
  ] <> concatMap hiddenNote hidden
  where
    hiddenNote w =
      [ "Here " <> quoted w <> " is a name defined nearer than the rule, which hides the rule, as "
          <> quoted w <> " is its first word. Rename that name to call the rule here."
      ]
    quoted w = "`" <> rawNameToText w <> "`"
prettyCheckError (CyclicTypeSynonyms cycleSyns) =
  [ "Circular dependency detected between type synonyms:"
  , ""
  ] ++ map (\ n -> "  " <> quotedName n) cycleSyns ++
  [ ""
  , "A type synonym must not refer to itself, directly or via other"
  , "synonyms, because it could then never be fully expanded."
  ]
prettyCheckError (SynonymExpansionLimit limit syn) =
  [ "I stopped following type synonyms at " <> quotedName (getName syn) <> "."
  , ""
  , "To compare two types I replace a type synonym by the type it stands for,"
  , "and I give up after " <> Text.pack (show limit) <> " replacements in a row. Here a chain of synonyms,"
  , "each defined as the next, is longer than that."
  , ""
  , "The types were not found to differ. Declare the first synonym in the chain"
  , "as the type it finally stands for, to shorten the chain."
  ]
prettyCheckError (CyclicComputedFields _recName cycleFlds) =
  [ "Circular dependency detected between computed fields:"
  , ""
  ] ++ map (\ n -> "  " <> quotedName n) cycleFlds ++
  [ ""
  , "Computed fields cannot depend on each other in a cycle."
  , "Break the cycle by making one of these a stored field"
  , "or restructuring the dependencies."
  ]
prettyCheckError (SuppliedComputedField fieldName) =
  [ "The field " <> quotedName fieldName <> " is a computed field"
  , "and cannot be supplied in a record constructor."
  , ""
  , "Computed fields are automatically derived from their MEANS expression."
  , "Remove this field from the constructor."
  ]
prettyCheckError (ActionPatternReference n referent) =
  -- The notice says the fact, the referent, and the one thing to do if a
  -- placeholder was meant, and nothing else: the wording of
  -- PATTERN-REFERENCE-RULE-SPEC §10, item 2.
  [ "In this action, " <> quotedName n <> " refers to"
  , ""
  , "  " <> prettyLayout referent <> definedAt (rangeOf referent)
  , ""
  , "If you wanted a placeholder variable that matches any value, choose a name not already taken."
  ]
prettyCheckError (ActionPatternNotComparable e t) =
  [ "This pins a value that cannot be compared."
  , ""
  , "  " <> prettyLayout e <> case e of
      App _ r [] -> definedAt (rangeOf (getOriginal r))
      _          -> ""
  , ""
  , "is of type"
  , ""
  , "  " <> prettyLayout t
  , ""
  , "An action written with a value in it accepts only events carrying that"
  , "same value, which means comparing the two. Two functions cannot be"
  , "compared, so no event could ever match this one."
  , ""
  , "Pin something that can be compared, or -- if you meant a name that stands"
  , "for anything here -- give it a spelling nothing else is using."
  ]
prettyCheckError (ActionPatternNotComparableHolds e t) =
  [ "This pins a value that cannot be compared."
  , ""
  , "  " <> prettyLayout e <> case e of
      App _ r [] -> definedAt (rangeOf (getOriginal r))
      _          -> ""
  , ""
  , "is of type"
  , ""
  , "  " <> prettyLayout t
  , ""
  , "which holds a function. An action written with a value in it accepts only"
  , "events carrying that same value, which means comparing the two, and a"
  , "function cannot be compared, so no event could ever match this one."
  , ""
  , "Pin something that can be compared, or -- if you meant a name that stands"
  , "for anything here -- give it a spelling nothing else is using."
  ]
prettyCheckError (ActionPatternNotComparableSlot e t) =
  [ "This pins a value that cannot be compared."
  , ""
  , "  " <> prettyLayout e <> case e of
      App _ r [] -> definedAt (rangeOf (getOriginal r))
      _          -> ""
  , ""
  , "is written where the action holds a value of type"
  , ""
  , "  " <> prettyLayout t
  , ""
  , "and a value of that type cannot be compared: it is, or holds, a function."
  , "An action written with a value in it accepts only events carrying that"
  , "same value, which means comparing the two, so no event could ever match"
  , "this one."
  , ""
  , "Pin something that can be compared, or -- if you meant a name that stands"
  , "for anything here -- give it a spelling nothing else is using."
  ]
prettyCheckError (ActionPatternNotComparableNames n fns) =
  [ "This pins a value that cannot be compared."
  , ""
  , "  " <> prettyLayout n
  , ""
  , "names each of these functions, and no function can be compared:"
  , ""
  ] ++ map (\ (o, t) -> "  " <> prettyLayout n <> definedAt (rangeOf o) <> " of type " <> prettyLayout t) fns ++
  [ ""
  , "An action written with a value in it accepts only events carrying that"
  , "same value, which means comparing the two. Two functions cannot be"
  , "compared, so no event could ever match this one."
  , ""
  , "Pin something that can be compared, or -- if you meant a name that stands"
  , "for anything here -- give it a spelling nothing else is using."
  ]

prettyCheckWarning :: CheckWarning -> [Text]
prettyCheckWarning = \ case
  PatternMatchRedundant b ->
    [ "The following CONSIDER branch is redundant: "
    , ""
    ] <>
    map (("  " <>) . prettyBranchAsWritten) b
    <> [ ""
    ]
  PatternMatchesMissing b ->
    [ "The following branches still need to be considered:"
    , "" ]
    <>
    map (("  " <>) . prettyMissingBranchLhs) b
    <> [ "" ]
    <> waitUntilNote "branch" [ p | When _ p <- b ]
  PatternClausesMissing _ headName clauseCount rows ->
    [ (if clauseCount == 1 then "This clause does not cover all cases." else "This multi-clause definition does not cover all cases.")
        <> " The following clauses are still needed:"
    , "" ]
    <>
    map (("  " <>) . prettyMissingClauseLhs headName) rows
    <> [ "" ]
    <> waitUntilNote "clause" (concat rows)
  PatternClauseUnreachable _ headName (AfterClauseBindingNewName names k) ->
    [ "This clause of " <> quotedName headName <> " is never used"
        <> (case k of
              0 -> ""
              1 -> ", and neither is the clause after it"
              _ -> ", and neither are the " <> Text.textShow k <> " clauses after it")
        <> ", because the clause above it with " <> newNames <> " matches every input."
    , listed <> (if single then " is not a value of its input's type, so it is a new name," else " are not values of their inputs' types, so they are new names,")
        <> " and a new name matches anything."
    , "If you meant a value, correct the spelling; if you meant to match anything, move that clause below the others."
    ]
    where
      single = length names == 1
      listed = Text.intercalate " and " (map quotedName names)
      newNames = (if single then "the new name " else "the new names ") <> listed
  PatternClauseUnreachable _ headName (AfterClauseMatchingAnything 0) ->
    [ "This clause of " <> quotedName headName <> " is never used."
    , "The clause above it matches every input, so " <> quotedName headName <> " never gets this far."
    , "Move this clause above that one, or remove it."
    ]
  PatternClauseUnreachable _ headName (AfterClauseMatchingAnything k) ->
    [ "This clause of " <> quotedName headName <> " is never used, and neither "
        <> (if k == 1 then "is the clause" else "are the " <> Text.textShow k <> " clauses") <> " after it."
    , "The clause above it matches every input, so " <> quotedName headName <> " never gets this far."
    , "Move these clauses above that one, or remove them."
    ]
  ClauseArityChanged _ headName patterns inputs ->
    [ "This definition of " <> quotedName headName <> " is not another clause of the clauses above it."
    , "Each of those has " <> Text.textShow patterns <> " pattern" <> (if patterns == 1 then "" else "s")
        <> ", and this one has " <> Text.textShow (length inputs) <> " input" <> (if length inputs == 1 then "" else "s")
        <> (if null inputs then "" else ", " <> Text.intercalate " and " (map quotedName inputs))
        <> ", so it is a separate rule, and what follows its name is the names it gives its inputs, not patterns."
    , "If it is meant as another clause, give it as many patterns as the others have; if it is a rule of its own, give it a GIVEN of its own."
    ]
  DeprecatedExactly info -> case info.advice of
    DropTheKeyword line ->
      [ "EXACTLY is no longer needed here, and it is being retired."
      , "Nothing is broken: the file still checks, runs and exports as before."
      , ""
      , "A name written in an action already refers to the thing it names, and a"
      , "parenthesised expression is already read as an expression. Write"
      , ""
      , "  " <> line
      , ""
      , "in place of the EXACTLY and this rule means exactly what it means now."
      ]
    KeepItUnresolved ->
      [ "EXACTLY is being retired, but here it cannot simply be dropped."
      , ""
      , "What follows it does not name anything in scope. Written without the"
      , "keyword it would not be a reference at all: it would be a brand new"
      , "name, and a new name in an action matches anything. So removing the"
      , "keyword would change what this rule requires."
      , ""
      , "Say what the name should refer to, or -- if a placeholder really is"
      , "what you want -- give it a spelling that says so."
      ]
    KeepItShadowedByConstructor n ->
      [ "EXACTLY is being retired, but here it cannot simply be dropped."
      , ""
      , quotedName n <> " names two things here: a value, and a constructor."
      , "With the keyword this is the value. Without it, a name that is also a"
      , "constructor is read as the constructor -- so removing the keyword"
      , "would quietly change which events this rule accepts."
      , ""
      , "Rename one of the two, so the name means only one thing where you"
      , "write it, and then the keyword can go."
      ]
    KeepItBracketReadAsPattern n ->
      [ "EXACTLY is being retired, but here it cannot simply be dropped."
      , ""
      , "In what follows it, " <> quotedName n <> " is a constructor, or a name that is not"
      , "defined here. Without the keyword the brackets would be read as a"
      , "pattern for " <> quotedName n <> ", and the rule would be refused or mean something"
      , "else."
      , ""
      , "Keep the keyword, or give the whole expression a name in a WHERE and"
      , "write that name here. If " <> quotedName n <> " is meant to be defined, define it."
      ]
    KeepItField n ->
      [ "EXACTLY is being retired, but here it cannot simply be dropped."
      , ""
      , quotedName n <> " is a field. Written like this, it needs the keyword. Written"
      , "with 's it does not: in place of (" <> prettyLayout n <> " x), write (x's " <> prettyLayout n <> ")."
      , "Then the keyword can go."
      ]
    KeepItFollowedByInCall n ->
      [ "EXACTLY is being retired, but here it cannot simply be dropped."
      , ""
      , "What follows it is a call that starts with " <> quotedName n <> ", which refers"
      , "to something, and has an argument written with FOLLOWED BY. With the"
      , "keyword the whole is an expression. Without it, the same words in"
      , "brackets are usually read as a pattern, which does not read a call with"
      , "such an argument, so the rule would be refused."
      , ""
      , "Keep the keyword, or give the list a name in a WHERE and use the name in"
      , "the call."
      ]
  ClauseAnnotationUnused _ headName k annotation hasGiven ->
    [ "This " <> annotation <> " is above " <> whichClause <> " of " <> quotedName headName <> ", where it is not used."
    , "A rule written as clauses takes its " <> annotation <> " from " <> place <> " only."
    , "Move it there, or remove it."
    ]
    where
      place
        | annotation == "@nlg" = "the line above its first clause"
        | hasGiven = "above its GIVEN"
        | otherwise = "above its first clause"
      whichClause = case drop (k - 1) ["first", "second", "third", "fourth", "fifth", "sixth", "seventh", "eighth", "ninth", "tenth"] of
        w : _ | k >= 1 -> "the " <> w <> " clause"
        _ -> "clause " <> Text.textShow k

-- | Render a synthesized missing branch of a CONSIDER as valid, pasteable
-- L4, @WHEN … THEN@ or @OTHERWISE@, on one line: the pattern goes through
-- 'prettyMissingPattern', which writes a number or a piece of text as the
-- arms spell it, where the generic layout printer would write @1.50@ as
-- @1.5@ and break a long pattern over lines.
prettyMissingBranchLhs :: BranchLhs Resolved -> Text
prettyMissingBranchLhs = \ case
  When _ p | Just _ <- waitUntilPartNamed p -> prettyMissingPattern False p
  When _ p    -> "WHEN " <> prettyMissingPattern False p <> " THEN"
  o@Otherwise {} -> prettyLayout o

-- | Why a branch or a clause is still needed after one for every party, or for
-- every action, where one of these patterns stands for a WAITUNTIL
-- ('missingWaitUntils', 'warnWaitUntilPart').
waitUntilNote :: Text -> [Pattern Resolved] -> [Text]
waitUntilNote kind ps
  | part : _ <- mapMaybe waitUntilPartNamed ps =
      [ "The event may be a WAITUNTIL, which nobody acted in: its " <> part <> " is none that a " <> kind <> " can name." ]
  | any holdsWaitUntil ps =
      [ "A WAITUNTIL is an event too. Nobody acted in it, so a " <> kind <> " that names a party or an action does not match it." ]
  | otherwise = []
  where
    holdsWaitUntil = any (`sameResolved` waitUntilRef) . toList

-- | The word for a WAITUNTIL's party or action, if this pattern stands for one
-- ('warnWaitUntilPart').
waitUntilPartNamed :: Pattern Resolved -> Maybe Text
waitUntilPartNamed = \ case
  PatApp _ r []
    | r `sameResolved` neverMatchesPartyRef -> Just "party"
    | r `sameResolved` neverMatchesActRef   -> Just "action"
  _ -> Nothing

-- | A branch the drafter wrote, for a warning about it: the pattern through
-- 'prettyMissingPattern', so that a number prints as the branch spells it,
-- and the body through the generic printer. The generic printer would write
-- the redundant @WHEN 1.0 THEN …@ after @WHEN 1 THEN …@ as @WHEN 1 THEN …@,
-- naming the other branch.
prettyBranchAsWritten :: Branch Resolved -> Text
prettyBranchAsWritten (MkBranch _ lhs body) = prettyMissingBranchLhs lhs <> " " <> prettyLayout body

-- | Render a missing CLAUSE of a multi-clause pattern-matching group as
-- valid, pasteable L4: a new DECIDE clause line ending at IS with no body.
-- The DECIDE form is always valid to paste because a group accepts
-- DECIDE-form and MEANS-form clauses interchangeably ('L4.Parser.pmClause').
-- Clause argument positions parse as 'L4.Parser.atomicPattern', so applied
-- constructors must be parenthesised: every column is rendered with
-- @nested=True@.
prettyMissingClauseLhs :: Name -> [Pattern Resolved] -> Text
prettyMissingClauseLhs headName row =
  "DECIDE " <> quotedName headName
    <> Text.concat (map ((" " <>) . prettyMissingPattern True) row)
    <> " IS"

-- | Render a synthesized pattern as valid, pasteable L4. The generic
-- layout printer is not suitable here: it does not parenthesize nested
-- non-nullary constructor patterns (@wa JUST `_`@ instead of
-- @wa (JUST `_`)@). A WAITUNTIL of 'missingWaitUntils' is written as the
-- pattern that matches it, an EVENT with its party and action open.
prettyMissingPattern :: Bool -> Pattern Resolved -> Text
prettyMissingPattern nested0 = go nested0 . writable
  where
    writable = \ case
      PatApp a c [at] | c `sameResolved` waitUntilRef -> PatApp a eventCRef [wildcard, wildcard, at]
      -- a list, which the analysis lists by its constructor's internal name
      PatApp a c [p, ps] | getUnique c == consUnique -> PatCons a (writable p) (writable ps)
      PatApp a c ps  -> PatApp a c (map writable ps)
      PatCons a p ps -> PatCons a (writable p) (writable ps)
      p              -> p
    wildcard = PatVar emptyAnno underscoreRef

    go :: Bool -> Pattern Resolved -> Text
    go _ p | Just _ <- waitUntilPartNamed p = "OTHERWISE"
    go _ p@PatVar {} = prettyLayout p
    go _ p@(PatApp _ _ []) = prettyLayout p
    go nested (PatApp a c ps) =
      parensIf nested (prettyLayout (PatApp a c []) <> " " <> Text.unwords (map (go True) ps))
    -- a number or a piece of text prints as the clauses wrote it; no
    -- parentheses, a negative number included (@Box -1@ parses and matches)
    go _ (PatLit _ lit) = literalAsWritten lit
    -- on one line, where the generic printer would break a long one
    go nested (PatCons _ p ps) = parensIf nested (go True p <> " FOLLOWED BY " <> go True ps)
    go nested p@PatExpr {} = parensIf nested (prettyLayout p)

    parensIf b txt = if b then "(" <> txt <> ")" else txt

-- | A number as its clause spelled it: @1.0@, @0.10@, @100_000@, @-1@. The
-- token is read off the literal's own annotation, so a number with more
-- digits than a double holds prints with every digit
-- ('L4.Utils.Ratio.prettyRatio' rounds past sixteen); a number without a
-- token (one the parser did not make) prints through the generic printer.
--
-- A piece of text prints as L4 writes it: every printable character as it
-- is, @"@ and @\\@ escaped ('L4.Print.escapeStringLiteral'). It is not read
-- off the token: the token's text is the source slice, quotes and escapes
-- as written, which for a text spelled across lines, or with a tab or a
-- zero-width space typed in, holds that character raw and would break the
-- suggested clause over two lines or hide the character. (Before the
-- token kept the slice its display was 'L4.Lexer.showStringLit' of the
-- decoded text, which would write @"São Paulo"@ as @"S\227o Paulo"@.) A text
-- with a character that does not print is written with Haskell-style
-- escapes instead ('L4.Lexer.showStringLit'), which L4 reads back.
literalAsWritten :: Lit -> Text
literalAsWritten lit =
  case lit of
    StringLit _ t
      | Text.all isPrint t -> prettyLayout lit
      | otherwise -> Lexer.showStringLit t
    _ -> case runExcept (ExactPrint.concreteNodesToTokens lit) of
      Right toks
        | (tok : _) <- [ t | t@(Lexer.MkPosToken _ (Lexer.TLiterals _)) <- toks ]
        -> Lexer.displayPosToken tok
      _ -> prettyLayout lit


-- | Forms a plural when needed.
prettyCount :: Int -> Text -> Text
prettyCount i txt = Text.pack (show i) <> " " <> txt <> (if i == 1 then "" else "s")

prettyNonDistinctContext :: NonDistinctContext -> [Text]
prettyNonDistinctContext NonDistinctConstructors =
  [ "All constructors of an enumeration type must have distinct names." ]
prettyNonDistinctContext NonDistinctSelectors =
  [ "All selectors of a record type must have distinct names." ]
prettyNonDistinctContext NonDistinctQuantifiers =
  [ "All quantified variables in a polymorphic type must have distinct names." ]
prettyNonDistinctContext NonDistinctTypeAppForm =
  [ "In a type declaration, the type and all its parameters must have distinct names." ]
prettyNonDistinctContext NonDistinctTermAppForm =
  [ "In a definition, the defined term and all its parameters must have distinct names." ]

prettyTypeMismatch :: ExpectationContext -> Type' Resolved -> Type' Resolved -> [Text]
prettyTypeMismatch ExpectIfConditionContext expected given =
  standardTypeMismatch [ "The condition in IF-THEN-ELSE and BRANCH-IF-THEN-OTHERWISE constructs is expected to be of type" ] expected given
prettyTypeMismatch (ExpectOperatorArgContext op i) expected given =
  standardTypeMismatch
    [ maybe "The argument" (\ n -> "The " <> prettyOrdinal n <> " argument") i
        <> " of " <> operator <> " is expected to be of type"
    ] expected given
  where
    -- A keyword as it is, a symbol quoted, as in "The argument of '%'".
    operator
      | Text.any isAlpha op = op
      | otherwise           = "'" <> op <> "'"
prettyTypeMismatch ExpectPercentArgumentContext expected given =
  standardTypeMismatch [ "The argument of '%' is expected to be of type" ] expected given
prettyTypeMismatch ExpectPostUrlContext expected given =
  standardTypeMismatch [ "The URL argument of POST is expected to be of type" ] expected given
prettyTypeMismatch ExpectPostHeadersContext expected given =
  standardTypeMismatch [ "The headers argument of POST is expected to be of type" ] expected given
prettyTypeMismatch ExpectPostBodyContext expected given =
  standardTypeMismatch [ "The body argument of POST is expected to be of type" ] expected given
prettyTypeMismatch ExpectConcatArgumentContext expected given =
  standardTypeMismatch [ "The argument of CONCAT is expected to be of type" ] expected given
prettyTypeMismatch ExpectAsStringArgumentContext _expected given =
  [ "The argument of AS STRING is expected to be NUMBER, BOOLEAN, DATE, or STRING."
  , "I inferred the argument to have type " <> prettyLayout given
  ]
prettyTypeMismatch ExpectConsArgument2Context expected given =
  standardTypeMismatch [ "The second argument of FOLLOWED BY is expected to be of type" ] expected given
prettyTypeMismatch (ExpectClauseInputContext h i declared) expected given =
  let (e, g) = prettyMismatchedTypes expected given in
  [ if declared
      then "The " <> prettyOrdinal i <> " input of " <> quotedName (MkName emptyAnno h) <> " is declared to be of type"
      else "From looking at the context, I have inferred that the " <> prettyOrdinal i <> " input of " <> quotedName (MkName emptyAnno h) <> " is of type"
  , ""
  , "  " <> e
  , ""
  , "but the pattern written for it here is of type"
  , ""
  , "  " <> g
  ]
prettyTypeMismatch (ExpectPatternScrutineeContext scrutinee) expected given =
  let (e, g) = prettyMismatchedTypes expected given in
  [ "A pattern in a WHEN-clause of a CONSIDER construct is expected to have the type of the expression being matched."
  , "The expression being matched here is"
  , ""
  , "  " <> prettyLayout scrutinee <> " (at " <> prettySrcRangeM (rangeOf scrutinee) <> ")"
  , ""
  , "of type"
  , ""
  , "  " <> e
  , ""
  , "but the type of this pattern is"
  , ""
  , "  " <> g
  ]
prettyTypeMismatch ExpectIfBranchesContext expected given =
  let (e, g) = prettyMismatchedTypes expected given in
  [ "All branches of an IF-THEN-ELSE or a BRANCH must have the same type."
  , "From looking at the context, I have inferred that this type must be"
  , ""
  , "  " <> e
  , ""
  , "but this branch is of type"
  , ""
  , "  " <> g
  ]
prettyTypeMismatch ExpectConsiderBranchesContext expected given =
  let (e, g) = prettyMismatchedTypes expected given in
  [ "All branches in a CONSIDER construct must have the same type."
  , "From looking at the context, I have inferred that this type must be"
  , ""
  , "  " <> e
  , ""
  , "but this branch is of type"
  , ""
  , "  " <> g
  ]
prettyTypeMismatch ExpectHomogeneousListContext expected given =
  let (e, g) = prettyMismatchedTypes expected given in
  [ "All elements in a LIST literal must have the same type."
  , "From looking at the context, I have inferred that this type must be"
  , ""
  , "  " <> e
  , ""
  , "but this element is of type"
  , ""
  , "  " <> g
  ]
prettyTypeMismatch (ExpectDecideSignatureContext Nothing) expected given =
  standardTypeMismatch [ "From looking at the context, I have inferred that the type of this definition must be" ] expected given
prettyTypeMismatch (ExpectDecideSignatureContext (Just range)) expected given =
  standardTypeMismatch [ "The type of this definition must match its type signature at " <> prettySrcRange range <> ", namely" ] expected given
prettyTypeMismatch (ExpectAssumeSignatureContext Nothing) expected given =
  standardTypeMismatch [ "From looking at the context, I have inferred that the type of this assumption must be" ] expected given
prettyTypeMismatch (ExpectAssumeSignatureContext (Just range)) expected given =
  standardTypeMismatch [ "The type of this assumption must match its type signature at " <> prettySrcRange range <> ", namely" ] expected given
prettyTypeMismatch (ExpectAppArgContext True r _i) expected given =
  standardTypeMismatch
    [ "The argument of the projection "
    , ""
    , "  " <> prettyResolvedWithRange r
    , ""
    , "is expected to be of type"
    ] expected given
prettyTypeMismatch (ExpectAppArgContext False r i) expected given =
  standardTypeMismatch
    [ "The " <> prettyOrdinal i <> " argument of function "
    , ""
    , "  " <> prettyResolvedWithRange r
    , ""
    , "is expected to be of type"
    ] expected given
prettyTypeMismatch (ExpectNamedArgContext r nr) expected given =
  standardTypeMismatch
    [ "The argument"
    , ""
    , "  " <> prettyResolvedWithRange nr
    , ""
    , "of function"
    , ""
    , "  " <> prettyResolvedWithRange r
    , ""
    , "is expected to be of type"
    ] expected given
prettyTypeMismatch (ExpectBinOpArgContext txt i) expected given =
  standardTypeMismatch
    [ "The " <> prettyOrdinal i <> " argument of " <> txt <> " is expected to be of type" ]
    expected given
prettyTypeMismatch ExpectRegulativePartyContext expected given =
  standardTypeMismatch [ "The PARTY clause of a regulative rule is expected to be of type" ] expected given
prettyTypeMismatch ExpectRegulativeActionContext expected given =
  standardTypeMismatch [ "The DO clause of a regulative rule is expected to be of type" ] expected given
prettyTypeMismatch (ExpectActionPatternReferenceContext n) expected given =
  standardTypeMismatch
    [ "In this action, " <> quotedName n <> " names something already in scope, so it"
    , "refers to that thing rather than introducing a new name. Read that way it"
    , "does not fit the slot it is in, which is expected to be of type"
    ]
    expected given
    <> [ ""
       , "There are two ways to fix this, and which one is right depends on what"
       , "you meant. If you meant the thing " <> quotedName n <> " names, then this action's"
       , "type is wrong here. If you meant a name that stands for anything, give"
       , "it a spelling nothing else is using."
       ]
prettyTypeMismatch ExpectRegulativeDeadlineContext expected given =
  standardTypeMismatch [ "The WITHIN clause of a regulative rule is expected to be of type" ] expected given
prettyTypeMismatch ExpectRegulativeFollowupContext expected given =
  standardTypeMismatch [ "The HENCE clause of a regulative rule is expected to be of type" ] expected given
prettyTypeMismatch ExpectRegulativeContractContext expected given =
  standardTypeMismatch [ "The contract passed to a TRACE directive is expected to be of type" ] expected given
prettyTypeMismatch ExpectRegulativeTimestampContext expected given =
  standardTypeMismatch [ "The timestamp passed to an event in a TRACE directive is expected to be of type" ] expected given
prettyTypeMismatch ExpectRegulativeEventContext expected given =
  standardTypeMismatch [ "The event expr passed to a TRACE directive is expected to be of type" ] expected given
prettyTypeMismatch ExpectRegulativeProvidedContext expected given =
  standardTypeMismatch [ "The PROVIDED clause for filtering the ACTION is expected to be of type" ] expected given
prettyTypeMismatch ExpectAssertContext expected given =
  standardTypeMismatch [ "An ASSERT directive is expected to be of type" ] expected given
prettyTypeMismatch ExpectBreachReasonContext expected given =
  standardTypeMismatch [ "The BECAUSE clause of a BREACH is expected to be of type" ] expected given
prettyTypeMismatch ExpectRefuseMessageContext expected given =
  standardTypeMismatch [ "The message of a REFUSE is expected to be a string literal, of type" ] expected given
prettyTypeMismatch ExpectAssertRefusedBecauseContext expected given =
  standardTypeMismatch [ "The BECAUSE clause of an #ASSERT REFUSED is expected to be a string literal, of type" ] expected given

-- | Best effort, only small numbers will occur"
prettyOrdinal :: Int -> Text
prettyOrdinal 1 = "first"
prettyOrdinal 2 = "second"
prettyOrdinal 3 = "third"
prettyOrdinal n = Text.pack (show n) <> "th"


standardTypeMismatch :: [Text] -> Type' Resolved -> Type' Resolved -> [Text]
standardTypeMismatch prefix expected given =
  let (e, g) = prettyMismatchedTypes expected given
  in prefix ++
     [ ""
     , "  " <> e
     , ""
     , "but is here of type"
     , ""
     , "  " <> g
     ]

-- | Render the two sides of a type mismatch so that they can be told apart.
--
-- 'prettyLayout' prints a type from its surface names only — 'Unique's are
-- never part of any rendering — so two distinct types that happen to be spelled
-- the same (two @DECLARE Verdict@s whose constructors are used without ever
-- naming the type, say) produced the famously unhelpful
--
-- > must match ... namely
-- >   Verdict
-- > but is here of type
-- >   Verdict
--
-- When the two renderings collide we therefore append, to each side, where the
-- user-defined names it is built from were declared. Predefined names carry no
-- range and are skipped, so @LIST OF Verdict@ is annotated with @Verdict@ only;
-- if nothing can be said we fall back to the plain rendering rather than emit
-- an empty parenthesis. Placeholders from failed resolution are skipped too:
-- their 'getOriginal' is the *reference* site, so labelling it "defined at"
-- would lie.
prettyMismatchedTypes :: Type' Resolved -> Type' Resolved -> (Text, Text)
prettyMismatchedTypes expected given
  | e /= g    = (e, g)
  | otherwise = (annotate expected e, annotate given g)
  where
    e = prettyLayout expected
    g = prettyLayout given

    annotate :: Type' Resolved -> Text -> Text
    annotate t rendered =
      case mapMaybe describeHead (nubOrdOn getUnique (typeHeads t)) of
        []          -> rendered
        descriptions -> rendered <> " (" <> Text.intercalate ", " descriptions <> ")"

    describeHead :: Resolved -> Maybe Text
    describeHead r
      | isOutOfScope r = Nothing
      | otherwise      = do
          range <- rangeOf (getOriginal r)
          pure (prettyLayout r <> " defined at " <> prettySrcRange range)

prettyOptionallyNamedType :: OptionallyNamedType Resolved -> Text
prettyOptionallyNamedType (MkOptionallyNamedType _ Nothing  t) =
  "an unnamed argument of type " <> prettyLayout t <> " (this is most likely an internal error)"
prettyOptionallyNamedType (MkOptionallyNamedType _ (Just r) t) =
  prettyLayout r <> " of type " <> prettyLayout t

-- | Show the name with its original / definition source range.
prettyResolvedWithRange :: Resolved -> Text
prettyResolvedWithRange r =
  case rangeOf (getOriginal r) of
    Nothing    -> prettyLayout r <> " (predefined)"
    Just range -> prettyLayout r <> " (defined at " <> prettySrcRange range <>  ")"

-- | Where a definition is, as 'prettyResolvedWithRange' says it after a name,
-- or nothing for one that has no place in the source: an input of a rule.
definedAt :: Maybe SrcRange -> Text
definedAt = \ case
  Nothing    -> ""
  Just range -> " (defined at " <> prettySrcRange range <> ")"

-- | Show the name with its source range.
--
-- TODO: eventually, we will have to print a file path here for potentially external locations
prettyNameWithRange :: Name -> Text
prettyNameWithRange n =
  prettyLayout n <> " (at " <> prettySrcRangeM (rangeOf n) <> ")"

-- Note [Adding type information to all binders]
-- ~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~
--
-- After typechecking, we add type information to the AST after
-- type checking.
--
-- Similarly to the NLG annotations, we need to be careful to add the
-- additional type information when the respective type information is
-- actually available.
-- For example, when new variables are brought into scope, consider:
--
-- @
--   ...
--   CONSIDER x
--   WHEN y FOLLOWED BY ys THEN y
--   OTHERWISE 0
-- @
--
-- then the 'Resolved' @y@ is only in scope within the 'checkBranch' code,
-- i.e. @THEN y@ part. Thus, we need to make sure to add type information
-- to @y@ after we have typechecked the body of branch.
--
-- The same logic is applied to anything that brings a new binder into
-- scope.
-- As a rule of thumb, whenever we use 'scope' within the typechecker,
-- some extra logic will need to be added.
--
-- Adding the type to the 'Resolved' will allow it to be collected into
-- the 'InfoTree' during 'toInfoTree'.


-- Note [passes]
-- ~~~~~~~~~~~~~
--
-- We need to perform the following passes / traversals:
--
-- 1. Scan for type-level definitions.
--
--    The goal of this pass is to bring names into scope for mutually recursive types. We need this
--    before we can scope- and kind-check type-level definitions.
--
--    Functions in this pass are called 'typeScan*'.
--
--    Kinds are currently *always* explicit. We can observe the kind of any type-level
--    declaration by looking at the declaration: For datatypes, this is obvious (the number of
--    explicit arguments is the kind). For type synonyms, this is less obvious, but we require
--    every type to be fully applied, so for type synonyms, all arguments also have to be
--    explicit.
--
--    Perhaps most interesting are type-level assumes. But once again, we can require that
--    type arguments are explicit, either in the type signature via a GIVEN, or in the appform.
--
--    So this means that we can build a kind environment of all known type-level entities by
--    performing one scan of the entire module. For sections, we build signatures mapping the
--    known names to their kinds and potentially containing sub-signatures.
--
-- 2. Scope and kind-check type-level definitions.
--
--    The goal of this pass is to fully resolve everything that lives on the type level. This is
--    a prerequisite for doing anything on the term-level.
--
--    Functions in this pass are called `kindInfer*` and `kindCheck*`.
--
-- 3. Scan for term-level definitions.
--
--    The goal of this pass is to bring names into scope for mutually recursive bindings. We need this
--    before we can scope- and type-check term-level definitions.
--
--    Functions in this pass are called `scan*`.
--
-- 4. Scope and type-check term-level definitions.
--
--    This also involves expanding type synonyms.
--    Functions in this pass are called `infer*`, `check*` and `match*`.
--
--    The typical types are:
--
--    inferX :: X Name -> Check (X Resolved, Type' Resolved)
--    checkX :: X Name -> Type' Resolved -> Check (X Resolved)
