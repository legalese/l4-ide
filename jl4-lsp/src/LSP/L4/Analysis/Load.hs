-- | A file as the analyses read it: @l4 prove@, @l4 coverage@, @l4 verify@,
-- @l4 lts@ and the language server's requests for them.
--
-- A file that does not check is not a file with nothing to say. The rules
-- that have an error, and those that read one of them, are left out, here and
-- in every file it imports; what is left checks, and is analysed as if the
-- rest were not written. What was left out, and why, is part of the report
-- ('leftOutLines'), and a run on such a file is never a complete one.
module LSP.L4.Analysis.Load
  ( Loaded (..)
  , LeftOut (..)
  , load
  , loadUnevaluated
  , soundPart
  , evaluateImports
  , crashSaid
  , leftOutLines
  , leftOutJson
    -- * What it says
  , programOf
  , Rule (..)
  , rulesOf
  , reachedBodies
  ) where

import Base
import Control.Applicative ((<|>))
import Control.Exception (SomeAsyncException (..), displayException, fromException, tryJust)
import qualified Base.Text as Text
import qualified Data.Aeson as Aeson
import qualified Data.Map.Strict as Map
import qualified Data.Set as Set

import Development.IDE.Graph (Action)
import qualified LSP.Core.Shake as Shake
import qualified LSP.L4.Rules as Rules
import LSP.L4.Rules (TypeCheckResult (..))

import L4.Annotation (emptyAnno, rangeOf)
import L4.Evaluate.ValueLazy (Environment)
import L4.EvaluateLazy (EvalConfig, EvalDirectiveResult, execEvalModuleWithEnv)
import L4.Parser.SrcSpan (SrcPos (..), SrcRange (..))
import L4.Prove.Lower (Input (..), ProveEnv (..), mkProveEnv)
import L4.Syntax
import qualified L4.TypeCheck as TC

import LSP.L4.Analysis.Report (Style, clipText, countOf, dim, oneLine, showRange, yellow)

data Loaded = Loaded
  { checked     :: TypeCheckResult
    -- ^ every declaration in it, and in the files it imports, checks
  , importEnv   :: Environment
    -- ^ what its imports evaluate to
  , evaluations :: [EvalDirectiveResult]
    -- ^ its directives' results
  , leftOut     :: [LeftOut]
    -- ^ in the order they are written; empty for a file that checks
  }

-- | A declaration or directive that is not analysed.
data LeftOut = LeftOut
  { name  :: Text
  , range :: Maybe SrcRange
  , why   :: Text
  }

-- | A file, with its directives' results. 'Nothing' for one that cannot be read
-- as L4 at all.
load :: EvalConfig -> NormalizedUri -> Action (Maybe Loaded)
load = loadWith True

-- | A file, without evaluating its directives.
loadUnevaluated :: EvalConfig -> NormalizedUri -> Action (Maybe Loaded)
loadUnevaluated = loadWith False

loadWith :: Bool -> EvalConfig -> NormalizedUri -> Action (Maybe Loaded)
loadWith evaluated evalConfig uri = Shake.use Rules.TypeCheck uri >>= \case
  Nothing -> pure Nothing
  Just tc
    | tc.success && tc.importsOk -> do
        meval <- if evaluated then Shake.use Rules.EvaluateLazy uri else pure Nothing
        imports <- Rules.dependencyImports uri
        deps <- catMaybes <$> Shake.uses Rules.GetLazyEvaluationDependenciesFile (map (.moduleUri) imports)
        pure (Just Loaded { checked = tc, importEnv = mconcat (map fst deps), evaluations = fromMaybe [] meval, leftOut = [] })
    -- the build's own rules do not evaluate a file that has an error, or one
    -- that imports one, so what is left of them is evaluated here
    | otherwise -> liftIO do
        let (rest, out) = soundPart tc
        env <- evaluateImports evalConfig id rest.dependencies
        results <- if evaluated then snd <$> execEvalModuleWithEnv evalConfig rest.entityInfo env rest.module' else pure []
        pure (Just Loaded { checked = rest, importEnv = env, evaluations = results, leftOut = out })

-- | What of a file, and of those it imports, checks and reads nothing that does
-- not. The files it imports are given in the order they need one another.
soundPart :: TypeCheckResult -> (TypeCheckResult, [LeftOut])
soundPart tc
  | tc.success && tc.importsOk = (tc, [])
  | otherwise = (rest { dependencies = sound }, out)
 where
  -- what a file imports, directly or not, is all it lists, so one that imports
  -- another lists more
  deps = sortOn (length . (.dependencies)) (Rules.transitiveDependencies tc)
  (broken, sound) = mapAccumL (\b d -> let (b', d', _) = leaveOut b d in (b', d')) Map.empty deps
  (_, rest, out) = leaveOut broken tc

-- | What files evaluate to, each changed in some way first, given in the order
-- they need one another.
evaluateImports :: EvalConfig -> (Module Resolved -> Module Resolved) -> [TypeCheckResult] -> IO Environment
evaluateImports evalConfig change = foldM evaluated mempty
 where
  evaluated env d = (<> env) . fst <$> execEvalModuleWithEnv evalConfig d.entityInfo env (change d.module')

-- | Run the evaluator, and say so if it crashes: one rule that makes it do so
-- must not take the rest of the report with it. A time or memory limit that
-- runs out is not a crash.
crashSaid :: IO a -> IO (Either Text a)
crashSaid = tryJust \e -> case fromException e of
  Just (SomeAsyncException _) -> Nothing
  Nothing -> Just ("crashes there: " <> clipText 120 (Text.takeWhile (/= '\n') (Text.pack (displayException e))))

-- | A checked file without the declarations and directives that have an error
-- and those that read, directly or not, a name left out: here, or before, in a
-- file it imports. Gives the names left out so far, by what they are called.
leaveOut :: Map Unique Text -> TypeCheckResult -> (Map Unique Text, TypeCheckResult, [LeftOut])
leaveOut broken0 tc = (broken, tc { module' = kept, success = True, errors = [], importsOk = True, importsEvaluable = True, dependencies = [] }, out)
 where
  MkModule ann uri top = tc.module'
  decls = zip [0 :: Int ..] (topDecls tc.module')
  -- in the order written, a part before the whole: the error in a part is often
  -- the reason for the one in the whole
  located = sortOn (\(r, _) -> (r.start, r.end)) [ (r, said e) | e <- tc.errors, Just r <- [rangeOf e] ]

  wrong = Map.fromList
    [ (i, at r <> msg) | (i, d) <- decls, Just whole <- [rangeOf d], (r, msg) : _ <- [[ e | e@(r', _) <- located, r' `inside` whole ]] ]
  said e = clipText 200 (oneLine (Text.unlines (TC.prettyCheckError e.kind)))
  at r = "line " <> Text.pack (show r.start.line) <> ": "
  inside a b = b.start <= a.start && a.end <= b.end

  names = Map.fromList [ (i, defines d) | (i, d) <- decls ]
  reads' = Map.fromList [ (i, nubOrd (map getUnique (toList d))) | (i, d) <- decls ]

  -- leave out what reads a name left out, until nothing more does
  (dropped, broken) = settle wrong (foldr leave broken0 (Map.keys wrong))
  leave i m = foldr (\r -> Map.insert (getUnique r) (nameToText (getOriginal r))) m (Map.findWithDefault [] i names)
  settle out' names' =
    let more = Map.fromList
          [ (i, "it reads `" <> n <> "`, which is left out")
          | (i, _) <- decls, not (Map.member i out')
          , n : _ <- [[ n | u <- Map.findWithDefault [] i reads', Just n <- [Map.lookup u names'] ]] ]
     in if Map.null more then (out', names') else settle (out' <> more) (foldr leave names' (Map.keys more))

  kept = MkModule ann uri (snd (prune 0 top))
  prune n (MkSection a mn maka msig ds) = MkSection a mn maka msig . catMaybes <$> mapAccumL pruneDecl n ds
  pruneDecl n = \case
    Section a sub -> Just . Section a <$> prune n sub
    d -> (n + 1, if Map.member n dropped then Nothing else Just d)

  out =
    [ LeftOut (labelOf d) (rangeOf d) reason | (i, d) <- decls, Just reason <- [Map.lookup i dropped] ]
    -- an error outside every declaration, or with no place
    <> [ LeftOut "part of the file" (rangeOf e) (said e)
       | e <- tc.errors, not (any (\(_, d) -> fromMaybe False (inside <$> rangeOf e <*> rangeOf d)) decls) ]
    <> [ LeftOut ("part of `" <> nameToText (getOriginal n) <> "`") (rangeOf d)
           (maybe "a file it imports has an error" (\e -> "it has an error: " <> maybe "" at (rangeOf e) <> said e) (listToMaybe dep.errors))
       | (_, d@(Import _ (MkImport _ n (Just file)))) <- decls
       , dep <- tc.dependencies, let MkModule _ u _ = dep.module', u == file, not (dep.success && dep.importsOk) ]
    <> [ LeftOut ("`IMPORT " <> nameToText (getOriginal n) <> "`") (rangeOf d) "there is no such file, or it cannot be read as L4"
       | (_, d@(Import _ (MkImport _ n mfile))) <- decls, maybe True (`notElem` [ u | dep <- tc.dependencies, let MkModule _ u _ = dep.module' ]) mfile ]

-- | Its declarations and directives, those of its sections included, in the
-- order they are written.
topDecls :: Module Resolved -> [TopDecl Resolved]
topDecls (MkModule _ _ top) = flat top
 where
  flat (MkSection _ _ _ _ ds) = concatMap (\case Section _ sub -> flat sub; d -> [d]) ds

-- | The names a declaration gives meaning to.
defines :: TopDecl Resolved -> [Resolved]
defines = \case
  Decide _ (MkDecide _ _ (MkAppForm _ r _ maka) _) -> r : foldMap toList maka
  Assume _ (MkAssume _ _ (MkAppForm _ r _ maka) _ _) -> r : foldMap toList maka
  Declare _ (MkDeclare _ _ (MkAppForm _ r _ maka) td) -> r : foldMap toList maka <> case td of
    RecordDecl _ mc fs -> toList mc <> [ f | MkTypedName _ f _ _ _ <- fs ]
    EnumDecl _ cs -> concat [ c : [ f | MkTypedName _ f _ _ _ <- fs ] | MkConDecl _ c fs <- cs ]
    SynonymDecl _ _ -> []
    OpaqueDecl _ -> []
  _ -> []

labelOf :: TopDecl Resolved -> Text
labelOf d = case (d, defines d) of
  (_, r : _) -> "`" <> nameToText (getOriginal r) <> "`"
  (Directive _ x, _) -> directiveLabel x
  _ -> "a declaration"

----------------------------------------------------------------------------
-- What a file says
----------------------------------------------------------------------------

-- | A file and those it imports, as the lowering reads them.
programOf :: TypeCheckResult -> ProveEnv
programOf tc = mkProveEnv (map (.module') files) (foldMap (.entityInfo) files)
 where
  files = tc : Rules.transitiveDependencies tc

-- | A rule of the file: a top-level DECIDE.
data Rule = Rule
  { called  :: Resolved
  , range   :: Maybe SrcRange
  , inputs  :: [(Input, Maybe (Type' Resolved))]
    -- ^ each with its type, if one is written or was worked out
  , returns :: Maybe (Type' Resolved)
  , body    :: Expr Resolved
  }

rulesOf :: TypeCheckResult -> [Rule]
rulesOf tc =
  [ Rule { called = r, range = rangeOf d, inputs = zipWith typed (zipLongest (filter (not . isAType) givens) args) (map Just (argumentsOf r) <> repeat Nothing), returns = (declared <$> mGiveth) <|> (resultOf <$> typeOf r), body = b }
  | Decide _ d@(MkDecide _ (MkTypeSig _ (MkGivenSig _ givens) mGiveth) (MkAppForm _ r args _) b) <- topDecls tc.module' ]
 where
  -- a type is worked out from the other inputs, and no call gives one
  isAType = \case
    MkOptionallyTypedName _ _ (Just (Type _)) _ -> True
    _ -> False
  declared (MkGivethSig _ ty) = ty
  resultOf = \case
    Fun _ _ ty -> ty
    Forall _ _ ty -> resultOf ty
    ty -> ty
  typeOf r = case Map.lookup (getUnique r) tc.entityInfo of
    Just (_, TC.KnownTerm ty _) -> Just ty
    _ -> Nothing
  argumentsOf r = case typeOf r of
    Just (Fun _ as _) -> [ ty | MkOptionallyNamedType _ _ ty <- as ]
    Just (Forall _ _ (Fun _ as _)) -> [ ty | MkOptionallyNamedType _ _ ty <- as ]
    _ -> []
  typed (names, mty) marg =
    let ty = mty <|> asum (map typeOf names) <|> marg
     in (Input names (fromMaybe (InfVar emptyAnno (PreDef "?") 0) ty), ty)
  -- a GIVEN and the name it has in the rule's head can be two names for one
  zipLongest gs as = case (gs, as) of
    (MkOptionallyTypedName _ g mty _ : gs', _) -> (nubOrdOn getUnique (g : take 1 as), mty) : zipLongest gs' (drop 1 as)
    ([], a : as') -> ([a], Nothing) : zipLongest [] as'
    ([], []) -> []

-- | The bodies of a rule and of every rule it reads, directly or not.
reachedBodies :: ProveEnv -> Rule -> [Expr Resolved]
reachedBodies program r = go (Set.singleton (getUnique r.called)) [r.body]
 where
  go _ [] = []
  go seen (b : bs) =
    let new = nubOrd [ u | x <- toList b, let u = getUnique x, not (Set.member u seen), Map.member u program.peDecides ]
     in b : go (seen <> Set.fromList new) (bs <> [ e | u <- new, Just (MkDecide _ _ _ e) <- [Map.lookup u program.peDecides] ])

----------------------------------------------------------------------------
-- In a report
----------------------------------------------------------------------------

-- | What an analysis says of what it left out: nothing, for a file that
-- checks. The errors first, then what only reads them.
leftOutLines :: Style -> [LeftOut] -> [Text]
leftOutLines style = \case
  [] -> []
  ls ->
    [ yellow style "left out" <> ": " <> countOf (length ls) "part" <> " of the file with an error, or that reads one with an error. The rest is below." ]
      <> [ "  " <> l.name <> dim style ("  " <> showRange l.range) <> "  " <> dim style l.why | l <- take shown ls ]
      <> [ dim style ("  ... and " <> Text.pack (show (length ls - shown)) <> " more") | length ls > shown ]
 where
  shown = 12

leftOutJson :: [LeftOut] -> [Aeson.Value]
leftOutJson ls =
  [ Aeson.object
      [ "name" Aeson..= l.name
      , "line" Aeson..= fmap (\r -> r.start.line) l.range
      , "why" Aeson..= l.why ]
  | l <- ls ]
