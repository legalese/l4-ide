-- | @l4 verify FILE@ — drafting-consistency analysis over the boolean skeleton
-- of each @DECIDE@, using the query planner's ROBDD.
--
-- == What it looks for
--
-- Four families, all of them statements about the /propositional structure/ of
-- a @DECIDE@, none of them about arithmetic or about the world:
--
-- [@unsat@] A conjunction (the whole decision, or one nested @AND@ read in the
--   context that reaches it) that no assignment of its atoms satisfies. A
--   decision whose body is @unsat@ is TRUE for nobody. A decision whose body is
--   the literal @FALSE@ is not reported: it is listed as a constant.
--
-- [@dead-branch@] A disjunct of an @OR@ that is unsatisfiable in its context:
--   the rule reads identically with it deleted.
--
-- [@vacuous-guard@] Either the scope of a seam (@scope IMPLIES requirement@) is
--   unsatisfiable, so the rule reaches nobody; or a condition the drafter
--   wrote is already entailed by its siblings (or an alternative already
--   covered by the others), so it excludes (admits) nothing. The second kind is
--   read off the rule AS WRITTEN, not off the normal form, because the normal
--   form manufactures conjuncts nobody wrote.
--
-- [@unreachable-outcome@] One of a rule's two outcomes cannot be reached.
--
-- == How it reaches the ROBDD
--
-- @
-- Decide -> L4.Analysis.Skeleton.skeletonOf           -- AND/OR/NOT over atoms
--        -> BoolExpr Int                              -- atoms numbered by term
--        -> L4.Decision.BooleanDecisionQuery.satisfiableIn
-- @
--
-- A reduced ordered BDD is the constant @0@ node if and only if the formula is
-- unsatisfiable, so each check answers with no search. One decision's checks
-- share one BDD, in which each part of the rule is compiled once.
--
-- Carved from @unstable@, where it reads the ladder diagram. Here it reads the
-- skeleton in "L4.Analysis.Skeleton", which reads a rule as that ladder does,
-- and keys atoms by their term, so that two atoms are one proposition only when
-- they are the same term.
module L4.Cli.Verify
  ( VerifyOptions (..)
  , verifyOptionsParser
  , verifyCmd
  , propositionalBound
  ) where

import Base
import qualified Base.Text as Text
import qualified Data.Aeson as Aeson
import Data.Aeson ((.=))
import qualified Data.ByteString.Lazy.Char8 as BSL8
import qualified Data.Map.Strict as Map
import qualified Data.Set as Set
import Options.Applicative hiding (style)
import System.Exit (ExitCode (..), exitWith)

import qualified LSP.Core.Shake as Shake
import qualified LSP.L4.Rules as Rules
import Language.LSP.Protocol.Types (normalizedFilePathToUri)

import L4.Analysis.Skeleton
import qualified L4.Decision.BooleanDecisionQuery as BDQ
import L4.Parser.SrcSpan (SrcPos (..), SrcRange (..))
import L4.Print (prettyLayout)
import L4.Syntax
import qualified L4.Transform as Transform
import qualified L4.TypeCheck as TC
import qualified L4.Viz.GuardedRows as GR
import L4.Annotation (Anno_ (..), getAnno, rangeOf)

import L4.Cli.Common
import L4.Cli.Style

----------------------------------------------------------------------------
-- The honest bound
----------------------------------------------------------------------------

-- | What a clean run does and does not prove: the @--help@ footer.
propositionalBound :: String
propositionalBound =
  unlines
    [ "WHAT IT FINDS"
    , ""
    , "  unsat         conditions that can never all hold at once; on a whole"
    , "                rule, a requirement nobody can meet"
    , "  dead branch   an alternative that can never hold where it stands"
    , "  vacuous       a scope nobody is in, so the rule reaches nobody"
    , "  redundant     a condition its neighbours already imply, or an"
    , "                alternative the others already cover"
    , "  unreachable   an outcome no input can reach"
    , ""
    , "WHAT A CLEAN RUN PROVES, AND WHAT IT DOES NOT"
    , ""
    , "  The check is PROPOSITIONAL. Each condition that is not AND, OR, NOT,"
    , "  IMPLIES or IF / BRANCH / CONSIDER over booleans is an opaque atom:"
    , "  `amount > 5000' and `amount > 1000' are unrelated, so no numeric, date"
    , "  or string contradiction is visible. Two atoms are one proposition only"
    , "  when they are the same term (--no-coalesce-atoms makes every occurrence"
    , "  its own, which can only hide findings). Findings are sound; silence is"
    , "  not a proof of consistency."
    , ""
    , "  Calls to other BOOLEAN rules, in this file or one it imports, are read"
    , "  through: the called rule's meaning is used, though findings are"
    , "  reported only at this rule's own conditions. A recursive rule, or one"
    , "  too large to read through, stays an opaque atom and is named."
    , "  WHERE and LET definitions are put in place first. A definition nested"
    , "  in a WHERE is not checked as a rule of its own; the report counts them."
    , ""
    , "  A redundant condition is looked for in the rule as written: the normal"
    , "  form the other checks read makes up clauses nobody wrote. In a guarded"
    , "  chain, only what each row's THEN, the ELSE and the OTHERWISE say is"
    , "  checked for it, not the tests. A condition in a local definition used"
    , "  more than once can be reported because another use repeats it."
    , ""
    , "  A rule whose body is the literal TRUE or FALSE is a constant, and is not"
    , "  checked. A rule that does not return BOOLEAN is skipped."
    , ""
    , "EXIT STATUS"
    , ""
    , "  0  no findings"
    , "  1  the file or an option could not be used"
    , "  2  at least one finding"
    ]

----------------------------------------------------------------------------
-- Options
----------------------------------------------------------------------------

data VerifyOptions = VerifyOptions
  { verifyFile      :: FilePath
  , verifyJson      :: Bool
  , verifyDecisions :: [Text]
  , verifyCoalesce  :: Bool
  , verifyMaxNodes  :: Int
  , verifyColor     :: ColorMode
  }

verifyOptionsParser :: Parser VerifyOptions
verifyOptionsParser = VerifyOptions
  <$> strArgument (metavar "FILE" <> help "Path to the .l4 file to verify")
  <*> switch (long "json" <> help "Emit a JSON report instead of text")
  <*> many
        ( fmap Text.pack $ strOption
            ( long "decision"
           <> metavar "NAME"
           <> help "Check only this decision (repeatable; default: every BOOLEAN DECIDE)"
            )
        )
  <*> flag True False
        ( long "no-coalesce-atoms"
       <> help "Treat every occurrence of a condition as its own atom (weaker: can only hide findings)"
        )
  <*> option (eitherReader readNodes)
        ( long "max-nodes"
       <> metavar "N"
       <> value 4096
       <> showDefault
       <> help "Skip a decision whose normal form has more than N nodes"
        )
  <*> colorOption
 where
  readNodes s = case reads s of
    [(n, "")] | n > 0 -> Right n
    _ -> Left ("--max-nodes must be a positive whole number, not " <> s)

----------------------------------------------------------------------------
-- Result types
----------------------------------------------------------------------------

data Finding = Finding
  { findingKind      :: Text
  , findingSite      :: Text
  , findingAtoms     :: [Text]
  , findingMessage   :: Text
  , findingWrittenAt :: Maybe SrcPos
    -- ^ where the condition starts in the source, for a finding read off the
    -- rule as written; a finding read off the normal form has none
  , findingAt        :: Maybe SrcPos
    -- ^ where to look: 'findingWrittenAt', else where its first atom is
  , findingCondition :: Text
    -- ^ the condition, in the rule's own words
  }

instance Aeson.ToJSON Finding where
  toJSON f =
    Aeson.object $
      [ "kind" .= f.findingKind
      , "site" .= f.findingSite
      , "atoms" .= f.findingAtoms
      , "message" .= f.findingMessage
      , "condition" .= f.findingCondition
      ]
        <> [ "writtenAt" .= posJson p | Just p <- [f.findingWrittenAt] ]
        <> [ "at" .= posJson p | Just p <- [f.findingAt] ]
   where
    posJson p = Aeson.object ["line" .= p.line, "column" .= p.column]

data Analysis = Analysis
  { anAtoms       :: Int
    -- ^ atom occurrences
  , anAtomClasses :: Int
    -- ^ distinct atoms after coalescing
  , anNodes       :: Int
  , anFindings    :: [Finding]
  , anConstant    :: Maybe Bool
  }

data DecisionReport = DecisionReport
  { drName      :: Text
  , drAt        :: Maybe SrcPos
  , drResult    :: Either Skip Analysis
  , drUnfolding :: Unfolding
  }

-- | Why a decision was not analysed. Never silently dropped: a decision this
-- command cannot read is a hole in what a clean run means.
data Skip
  = NotBoolean
  | Refused Text

skipText :: Skip -> Text
skipText = \case
  NotBoolean -> "it does not return a BOOLEAN"
  Refused why -> why

data Unfolding = Unfolding
  { readThrough :: Int
  , leftOpaque  :: [Text]
  }

noUnfolding :: Unfolding
noUnfolding = Unfolding 0 []

instance Aeson.ToJSON DecisionReport where
  toJSON d = case d.drResult of
    Left why ->
      Aeson.object
        [ "name" .= d.drName
        , "analysed" .= False
        , "reason" .= skipText why
        ]
    Right a ->
      Aeson.object $
        [ "name" .= d.drName
        , "analysed" .= True
        , "atoms" .= a.anAtoms
        , "atomClasses" .= a.anAtomClasses
        , "nodes" .= a.anNodes
        , "callsReadThrough" .= d.drUnfolding.readThrough
        , "callsLeftOpaque" .= d.drUnfolding.leftOpaque
        , "findings" .= a.anFindings
        ]
          <> ["constant" .= literalText b | Just b <- [a.anConstant]]

reportFindings :: DecisionReport -> [Finding]
reportFindings d = either (const []) (.anFindings) d.drResult

----------------------------------------------------------------------------
-- Entry point
----------------------------------------------------------------------------

verifyCmd :: VerifyOptions -> IO ()
verifyCmd opts = do
  evalConfig <- makeEvalConfig (FixedNowOpt Nothing)
  style <- if opts.verifyJson then pure plainStyle else resolveStyle opts.verifyColor
  (errs, diags, mTc) <- runOneshotWithDiagnostics evalConfig opts.verifyFile \nfp -> do
    let uri = normalizedFilePathToUri nfp
    _ <- Shake.addVirtualFileFromFS nfp
    Shake.use Rules.SuccessfulTypeCheck uri
  case mTc of
    Just tc | tc.success && not (hasBlockingError diags) -> do
      let known = map decideName (topLevelDecides tc)
          unknown = [ n | n <- opts.verifyDecisions, not (any (\k -> n == k || n == stripBackticks k) known) ]
      unless (null unknown) $ do
        Text.hPutStrLn stderr ("l4 verify: no decision named " <> Text.intercalate ", " unknown <> " in " <> Text.pack opts.verifyFile)
        exitWith (ExitFailure 1)
      source <- readSource opts.verifyFile
      let reports = analyseModule opts source tc
          total = length (concatMap reportFindings reports)
          nested = nestedNotVisited tc
      if opts.verifyJson
        then BSL8.putStrLn (Aeson.encode (jsonEnvelope opts reports total nested))
        else Text.putStr (textReport style opts reports total nested)
      exitWith (if total > 0 then ExitFailure 2 else ExitSuccess)
    _ -> do
      putDiagnostics errs
      Text.hPutStrLn stderr ("l4 verify: " <> Text.pack opts.verifyFile <> " could not be checked, so nothing was verified")
      exitWith (ExitFailure 1)

----------------------------------------------------------------------------
-- Analysis, per module
----------------------------------------------------------------------------

analyseModule :: VerifyOptions -> Maybe Text -> Rules.TypeCheckResult -> [DecisionReport]
analyseModule opts source tc =
  [ analyseDecide opts source tc callees decide
  | decide <- topLevelDecides tc
  , wanted (decideName decide)
  ]
 where
  callees = unfoldableRules tc
  wanted nm
    | null opts.verifyDecisions = True
    | otherwise = any (\want -> want == nm || want == stripBackticks nm) opts.verifyDecisions

topLevelDecides :: Rules.TypeCheckResult -> [Decide Resolved]
topLevelDecides tc = foldTopLevelDecides (: []) tc.module'

-- | How many decisions this command never looked at: those nested in a
-- @WHERE@, not counting the @LET@s the clause desugarer generates.
nestedNotVisited :: Rules.TypeCheckResult -> Int
nestedNotVisited tc =
  sum [length (foldDecides drafted d) - length (drafted d) | d <- topLevelDecides tc]
 where
  drafted :: Decide Resolved -> [()]
  drafted (MkDecide ann _ _ _) = [() | isNothing (view annPmSynthetic ann)]

-- | A decision's name as the drafter wrote it.
decideName :: Decide Resolved -> Text
decideName (MkDecide _ _ (MkAppForm _ n _ _) _) = prettyLayout (getOriginal n)

decideAt :: Decide Resolved -> Maybe SrcPos
decideAt (MkDecide _ _ (MkAppForm ann _ _ _) _) = (.start) <$> rangeOf ann

literalText :: Bool -> Text
literalText b = if b then "TRUE" else "FALSE"

-- | Is this the body of a rule that returns BOOLEAN? Its type is zonked with
-- its own module's substitution, since a rule with no @GIVETH@ carries an
-- inference variable otherwise.
returnsBoolean :: Rules.TypeCheckResult -> Expr Resolved -> Bool
returnsBoolean m e = case getAnno e of
  Anno {extra = Extension {resolvedInfo = Just (TypeInfo ty _)}} ->
    case TC.applyFinalSubstitution m.substitution (moduleUriOf m) ty of
      TyApp _ (Ref _ u _) [] -> u == TC.booleanUnique
      _ -> False
  _ -> False

moduleUriOf :: Rules.TypeCheckResult -> NormalizedUri
moduleUriOf m = case m.module' of MkModule _ uri _ -> uri

-- | Analyse one decision.
--
-- Most findings are read off the normal form, whose conditions need not
-- exist in the source; a redundant condition is read off the rule as written
-- ('Written'). Local bindings are put in first. A call to another BOOLEAN
-- rule is one atom, but not an opaque one: 'callMeanings' works out what it
-- means, and every satisfiability check uses that meaning.
analyseDecide
  :: VerifyOptions -> Maybe Text -> Rules.TypeCheckResult -> Callees -> Decide Resolved -> DecisionReport
analyseDecide opts source tc callees decide@(MkDecide _ _ _ body0)
  | not (returnsBoolean tc body0) = skipped NotBoolean
  | otherwise = case Transform.inlineLocalBindingsForDrawing body0 of
      Nothing ->
        skipped (Refused "it is written as clauses too long to read through")
      Just body
        -- counted before the skeleton is drawn, which would build all of it
        | not (normalFormWithin opts.verifyMaxNodes body) -> tooBig
        | Transform.writtenAsClauses decide
        , SAtom _ a <- normalised.skel
        , Consider leafAnn _ _ <- a.expr
        , Just PmConsider {} <- view annPmSynthetic leafAnn ->
            skipped (Refused notBrokenDown)
        | nodes > opts.verifyMaxNodes -> tooBig
        | otherwise ->
            DecisionReport
              { drName = name
              , drAt = decideAt decide
              , drResult = Right Analysis
                  { anAtoms = length occurrences
                  , anAtomClasses = length order
                  , anNodes = nodes
                  , anFindings = if isJust constant then [] else findings
                  , anConstant = constant
                  }
              , drUnfolding = Unfolding (Map.size meanings.cmDefs) meanings.cmOpaque
              }
       where
        tooBig = skipped (Refused ("its normal form has more than " <> tshow opts.verifyMaxNodes
                                   <> " nodes (--max-nodes); it grows exponentially with the width of an OR of ANDs"))
        normalised = normal body
        nodes = nodeCount opts.verifyMaxNodes normalised
        occurrences = atomsOf normalised
        space0 = emptySpace opts.verifyCoalesce
        (bodyExpr, space1) = toBool space0 normalised
        order = spaceOrder space1
        meanings
          | opts.verifyCoalesce = callMeanings opts callees name space1
          | otherwise = noMeanings space1
        space2 = meanings.cmSpace
        writtenNode = skeletonOf (SkelOptions False (name <> "/written")) body
        (writtenExpr, space3) = toBool space2 writtenNode
        written = Written writtenExpr (siteStarts writtenNode)
        analysisOrder = spaceOrder space3
        labels = spaceLabels source space3
        positions = spacePositions space3
        findings =
          analyseBody labels positions analysisOrder meanings.cmDefs meanings.cmListed
            (decideAt decide) bodyExpr written
 where
  name = decideName decide
  constant = GR.literalBool body0
  normal = skeletonOf (SkelOptions True (name <> "/normal"))
  skipped why = DecisionReport name (decideAt decide) (Left why) noUnfolding
  notBrokenDown =
    "its clauses match a pattern other than an enum value or a literal (JUST x, a list, and the like), so the whole rule is one condition and there is nothing in it to check"

----------------------------------------------------------------------------
-- Atoms and their variables
----------------------------------------------------------------------------

-- | The variables of one decision's analysis: one per atom key when atoms are
-- coalesced, one per occurrence otherwise, numbered in the order met (which is
-- the BDD's variable order).
data Space = Space
  { spCoalesce :: Bool
  , spByKey    :: Map AtomKey Int
  , spAtoms    :: Map Int Atom
    -- ^ each variable's first atom
  , spPos      :: Map Int SrcPos
  , spOrder    :: [Int]
    -- ^ reversed
  , spNext     :: Int
  }

emptySpace :: Bool -> Space
emptySpace c = Space c Map.empty Map.empty Map.empty [] 0

spaceOrder :: Space -> [Int]
spaceOrder = reverse . (.spOrder)

-- | The variable of an atom, made if it is new.
varFor :: Space -> Maybe SrcPos -> Atom -> (Int, Space)
varFor sp pos a
  | sp.spCoalesce, Just v <- Map.lookup a.key sp.spByKey = (v, sp)
  | otherwise =
      let v = sp.spNext
       in ( v
          , sp { spByKey = if sp.spCoalesce then Map.insert a.key v sp.spByKey else sp.spByKey
               , spAtoms = Map.insert v a sp.spAtoms
               , spPos = maybe sp.spPos (\p -> Map.insert v p sp.spPos) pos
               , spOrder = v : sp.spOrder
               , spNext = v + 1
               }
          )

-- | A skeleton as a formula over the space's variables, keeping its
-- shape node for node, so that a site of the formula is the same site of the
-- skeleton ('siteStarts').
toBool :: Space -> Node -> (Formula Int, Space)
toBool sp0 n0 = runState (go n0) sp0
 where
  go :: Node -> State Space (Formula Int)
  go n = case n.skel of
    SAnd xs -> FAnd <$> traverse go xs
    SOr xs -> FOr <$> traverse go xs
    SNot x -> FNot <$> go x
    SImplies a b -> FImplies <$> go a <*> go b
    SConst True -> pure FTrue
    SConst False -> pure FFalse
    SAtom _ a -> FVar <$> state \sp -> varFor sp (n.start <|> writtenStart a.expr) a

-- | Each variable's label: the atom in its author's words where the source
-- can be read, else as printed.
spaceLabels :: Maybe Text -> Space -> Map Int Text
spaceLabels source sp = Map.map atomText sp.spAtoms
 where
  atomText a = oneLine (fromMaybe (prettyLayout a.expr) (source >>= \src -> writtenText src a.expr))

spacePositions :: Space -> Map Int SrcPos
spacePositions = (.spPos)

----------------------------------------------------------------------------
-- Calls to other rules
----------------------------------------------------------------------------

-- | What the call atoms of one decision mean, in that decision's space.
data CallMeanings = CallMeanings
  { cmDefs   :: Map Int (Formula Int)
    -- ^ a call atom's variable -> its meaning, unfolded all the way down
  , cmOpaque :: [Text]
    -- ^ call atoms that stayed opaque, each with the reason
  , cmListed :: Set Int
    -- ^ call atoms whose called rule is itself a constant
  , cmSpace  :: Space
    -- ^ the space, with the atoms the meanings introduce, each placed right
    -- after the call it comes from in the order (a BDD's size depends on its
    -- order, and an arm far from its own guard made a 22-arm rule take
    -- minutes instead of seconds on unstable)
  }

noMeanings :: Space -> CallMeanings
noMeanings = CallMeanings Map.empty [] Set.empty

callMeanings :: VerifyOptions -> Callees -> Text -> Space -> CallMeanings
callMeanings opts callees name sp0 =
  CallMeanings
    { cmDefs = Map.fromList [ (v, d) | (v, Right d) <- attempts ]
    , cmOpaque = [ label v <> ": " <> why | (v, Left why) <- attempts ]
    , cmListed = Set.fromList
        [ v
        | v <- callVars
        , Just a <- [Map.lookup v sp0.spAtoms]
        , Just (r, _) <- [Transform.positionalCall a.expr]
        , Just (Transform.MkUnfoldable _ rhs) <- [Map.lookup (getUnique r) callees.readable]
        , isJust (GR.literalBool rhs)
        ]
    , cmSpace = finalSpace
    }
 where
  callVars = spaceOrder sp0
  label v = maybe (tshow v) (\a -> stripBackticks (oneLine (prettyLayout a.expr))) (Map.lookup v sp0.spAtoms)

  -- Each caller atom in turn: its meaning drawn, its new atoms numbered right
  -- after it. The caller's own atoms keep their numbers.
  (attempts, finalSpace) = foldl' step ([], sp0 { spOrder = [] }) callVars
  step (acc, sp) v =
    let sp' = sp { spOrder = v : sp.spOrder }
     in case Map.lookup v sp0.spAtoms >>= unfolded of
          Nothing -> (acc, sp')
          Just (Left why) -> (acc <> [(v, Left why)], sp')
          Just (Right x) -> case meaningOf v x of
            Left why -> (acc <> [(v, Left why)], sp')
            Right node ->
              let (bx, sp'') = toBool sp' node
               in (acc <> [(v, Right bx)], sp'')

  unfolded a = case Transform.positionalCall a.expr of
    Just (r, _) | Set.member (getUnique r) callees.tooLong -> Just (Left tooLongReason)
    _ -> case Transform.unfoldCalls unfoldBudget callees.readable a.expr of
      Right (_, 0) -> Nothing
      Right (x, _) -> Just (Right x)
      Left size -> Just (Left ("unfolding it grew past " <> tshow unfoldBudget <> " expression nodes (it reached " <> tshow size <> ")"))

  meaningOf v x = case Transform.inlineLocalBindingsForDrawing x of
    Nothing -> Left tooLongReason
    Just x' ->
      let tag = name <> "/call" <> tshow v
          node = scopeAtoms tag x' (skeletonOf (SkelOptions False tag) x')
       in if nodeCount opts.verifyMaxNodes node > opts.verifyMaxNodes
            then Left ("its meaning has more than " <> tshow opts.verifyMaxNodes <> " nodes (--max-nodes)")
            else Right node

  tooLongReason = "it calls a rule written as clauses too long to read through"

-- | A memory guard on unfolding one call, in expression nodes. A call past it
-- stays opaque, and is named.
unfoldBudget :: Int
unfoldBudget = 200000

-- | The rules a call may be read through to, and the rules written as clauses
-- too long to read through, a call to which is left as an atom.
data Callees = Callees
  { readable :: Map Unique Transform.Unfoldable
  , tooLong  :: Set Unique
  }

-- | Every top-level DECIDE that returns a BOOLEAN, in this module and every
-- module it imports, minus the recursive ones. Each body is zonked with its
-- own module's substitution, lazily, only if a call reads through to it.
unfoldableRules :: Rules.TypeCheckResult -> Callees
unfoldableRules tc0 =
  Callees
    { readable = Map.mapWithKey (\u (Transform.MkUnfoldable ps rhs) -> Transform.MkUnfoldable ps (zonkFor u rhs)) readsThrough
    , tooLong = Map.keysSet tooLongToRead
    }
 where
  (readsThrough, tooLongToRead) =
    Map.partition (\(Transform.MkUnfoldable _ rhs) -> Transform.clausesReadThrough rhs) kept
  candidates = concatMap fromModule (tc0 : Rules.transitiveDependencies tc0)
  kept = Transform.pruneRecursive (Map.fromList [ (u, unf) | (u, (unf, _)) <- candidates ])
  owners = Map.fromList [ (u, m) | (u, (_, m)) <- candidates ]
  zonkFor u rhs = case Map.lookup u owners of
    Just m -> TC.applyFinalSubstitution m.substitution (moduleUriOf m) rhs
    Nothing -> rhs
  fromModule m =
    [ (u, (unf, m))
    | d <- topLevelDecides m
    , Just (u, unf@(Transform.MkUnfoldable _ rhs)) <- [Transform.unfoldableDecide d]
    , returnsBoolean m rhs
    ]

----------------------------------------------------------------------------
-- The rule as written
----------------------------------------------------------------------------

-- | The rule drawn without the normal form, in the analysis's space: its
-- conjunctions are the drafter's own. A guarded chain's rows still carry the
-- negations of the guards before them, which nobody wrote; those copies have
-- no start, so 'wStarts' has no entry for them, and the walk reports a
-- redundant condition only where it has one.
data Written = Written
  { wBody   :: Formula Int
  , wStarts :: Map Text SrcPos
  }

-- | Where each site of a skeleton starts in the source, named as
-- 'analyseBody' names sites.
siteStarts :: Node -> Map Text SrcPos
siteStarts = go "body"
 where
  go site n =
    maybe Map.empty (Map.singleton site) n.start <> children site n.skel
  children site = \case
    SAnd xs -> Map.unions [ go (site <> ".and[" <> tshow i <> "]") x | (i, x) <- zip [0 :: Int ..] xs ]
    SOr xs -> Map.unions [ go (site <> ".or[" <> tshow i <> "]") x | (i, x) <- zip [0 :: Int ..] xs ]
    SImplies s r -> go (site <> ".scope") s <> go (site <> ".requirement") r
    SNot x -> go (site <> ".not") x
    _ -> Map.empty

----------------------------------------------------------------------------
-- Analysis, per decision
----------------------------------------------------------------------------

-- | A formula for the BDD, each call atom with a meaning replaced by it; the
-- meanings are fully unfolded already, so a meaning's own variables are never
-- looked up again.
lowerFormula :: Map Int (Formula Int) -> Formula Int -> BDQ.BoolExpr Int
lowerFormula defs = lower expanded
 where
  lower var = \case
    FTrue -> BDQ.BTrue
    FFalse -> BDQ.BFalse
    FVar v -> var v
    FNot x -> BDQ.BNot (lower var x)
    FAnd xs -> BDQ.BAnd (map (lower var) xs)
    FOr xs -> BDQ.BOr (map (lower var) xs)
    FImplies x y -> BDQ.BOr [BDQ.BNot (lower var x), lower var y]
  expanded v = maybe (BDQ.BVar v) (lower BDQ.BVar) (Map.lookup v defs)

varsOf :: Formula Int -> [Int]
varsOf = \case
  FTrue -> []
  FFalse -> []
  FVar v -> [v]
  FNot e -> varsOf e
  FAnd es -> concatMap varsOf es
  FOr es -> concatMap varsOf es
  FImplies s r -> varsOf s <> varsOf r

-- | A subterm worth reporting on: one that mentions at least one atom. Inert
-- prose is a constant, and "this constant is entailed" for every line of it
-- would bury the findings that mean something.
interesting :: Formula Int -> Bool
interesting = not . null . varsOf

-- | Which findings a walk over one drawing reports.
data Pass
  = Normalised
    -- ^ unsat, dead branch, a vacuous scope, unreachable outcomes
  | AsWritten
    -- ^ a redundant condition or alternative, and only that
  deriving stock Eq

analyseBody
  :: Map Int Text -> Map Int SrcPos -> [Int] -> Map Int (Formula Int) -> Set Int
  -> Maybe SrcPos -> Formula Int -> Written -> [Finding]
analyseBody labels positions order defs listed ruleAt body written =
  evalState analysis (BDQ.newSatSession order)
 where
  analysis = do
    whole <- sat [] body
    if not whole
      then pure
        [ mkFinding "unsat" False "body" body Nothing
            "no input makes this rule TRUE: a requirement nobody can meet"
        ]
      else do
        top <- topTautology
        normal <- walk Normalised Map.empty [] [] "body" body
        -- The limbs the normal form reports dead, for the walk over the rule
        -- as written not to report the same condition again.
        let deadLimbs = [ (f.findingSite, e) | (f, e) <- normal, f.findingKind == "dead-branch" ]
        asWritten <- walk AsWritten (wStartsOf written) deadLimbs [] "body" written.wBody
        pure (top <> map fst normal <> map fst asWritten)
  wStartsOf w = w.wStarts
  -- Every check of one decision shares one BDD ('BDQ.satisfiableIn'): the
  -- context comes first, so the checks of one conjunction's parts share it.
  sat :: [Formula Int] -> Formula Int -> State (BDQ.SatSession Int) Bool
  sat ctx e = state (BDQ.satisfiableIn (map (lowerFormula defs) (ctx <> [e])))
  label u = stripBackticks (Map.findWithDefault (tshow u) u labels)

  mkFinding kind sign site e writtenAt message =
    Finding
      { findingKind = kind
      , findingSite = site
      , findingAtoms = [ label u | u <- nubOrd (varsOf e) ]
      , findingMessage = message <> readsThroughConstants sign e
      , findingWrittenAt = writtenAt
      , findingAt = writtenAt <|> listToMaybe (mapMaybe (`Map.lookup` positions) (varsOf e)) <|> ruleAt
      , findingCondition = clipText 160 (renderCondition (\u -> Map.findWithDefault (tshow u) u labels) e)
      }

  -- A sentence naming each constant read through inside the reported
  -- condition whose value, read where it stands, is the finding's sign: FALSE
  -- for a finding that something can never hold, TRUE for one that something
  -- always holds. A finding through a constant is often what the drafter
  -- meant, and this lets a reader see that the cause may be the constant.
  readsThroughConstants sign e =
    mconcat
      [ " (it reads through " <> Map.findWithDefault (tshow v) v labels
          <> (if Set.member v listed then ", which is the constant " else ", whose meaning is ")
          <> literalText b <> ")"
      | v <- nubOrd (varsOf e)
      , Just meaning <- [Map.lookup v defs]
      , Just b <- [constantMeaning meaning]
      , any (\positive -> (b == positive) == sign) (Map.findWithDefault [] v (polarities e))
      ]
  polarities :: Formula Int -> Map Int [Bool]
  polarities = go True
   where
    go p = \case
      FVar v -> Map.singleton v [p]
      FNot x -> go (not p) x
      FAnd xs -> Map.unionsWith (<>) (map (go p) xs)
      FOr xs -> Map.unionsWith (<>) (map (go p) xs)
      FImplies sc rq -> Map.unionWith (<>) (go (not p) sc) (go p rq)
      _ -> Map.empty
  constantMeaning = \case
    FTrue -> Just True
    FFalse -> Just False
    _ -> Nothing

  isSeam FImplies {} = True
  isSeam _ = False

  topTautology
    | isSeam body || not (interesting body) = pure []
    | otherwise = do
        holdsSomewhereFalse <- sat [] (FNot body)
        pure
          [ mkFinding "unreachable-outcome" True "body" body Nothing
              "TRUE for every input: its conditions do not affect the answer"
          | not holdsSomewhereFalse ]

  -- One walk over one drawing. Below an unsatisfiable conjunction, a dead limb
  -- or an unsatisfiable scope everything is entailed, so the walk stops there.
  walk
    :: Pass -> Map Text SrcPos -> [(Text, Formula Int)] -> [Formula Int] -> Text
    -> Formula Int -> State (BDQ.SatSession Int) [(Finding, Formula Int)]
  walk pass starts dead = go []
   where
    normalised = pass == Normalised
    finding kind sign site e message = (mkFinding kind sign site e (Map.lookup site starts) message, e)
    unsat ctx e = not <$> sat ctx e
    -- the findings, where every check holds; the checks are made in order, and
    -- only until one fails
    when' checks fs = (\ok -> if ok then fs else []) <$> allChecks checks

    -- Only CONTINGENT entailment is reported: a condition true on its own
    -- (@y OR NOT y@) is a different defect.
    contingent e = sat [] (FNot e)

    -- Under an odd number of NOTs a conjunct reads as an alternative, and the
    -- normal form may already report it as a dead branch: then it is not
    -- reported again, if that limb is in the same part of the rule and names
    -- no atom outside the NOT.
    underOddNot site = odd (Text.count ".not" site)
    reportedDead nv site ei =
      anyCheck
        [ allChecks
            [ pure (seamPart ds == seamPart site)
            , pure (all (`elem` nv) (varsOf d))
            , unsat [d] ei
            , unsat [FNot d] (FNot ei)
            ]
        | (ds, d) <- dead ]
    seamPart = takeWhile (`elem` ["body", "scope", "requirement"]) . Text.splitOn "."

    go :: [Int] -> [Formula Int] -> Text -> Formula Int -> State (BDQ.SatSession Int) [(Finding, Formula Int)]
    go nv ctx site = \case
      e@(FAnd es) -> sat ctx e >>= \case
        False -> pure
          [ finding "unsat" False site e "these can never all hold at once here: a double bind"
          | normalised ]
        True -> fmap concat . for (zip [0 :: Int ..] es) $ \(i, ei) -> do
          let arm = site <> ".and[" <> tshow i <> "]"
              ctx' = ctx <> [ ej | (j, ej) <- zip [0 :: Int ..] es, j /= i ]
          entailed <- when'
            [ pure (not normalised)
            , pure (Map.member arm starts)
            , not <$> allChecks [pure (underOddNot site), reportedDead nv site ei]
            , pure (interesting ei)
            , contingent ei
            , unsat ctx' (FNot ei)
            ]
            [ finding "vacuous-guard" True arm ei
                "already implied by the conditions beside it, so it excludes nothing" ]
          (entailed <>) <$> go nv ctx' arm ei
      FOr es -> fmap concat . for (zip [0 :: Int ..] es) $ \(i, ei) -> do
        let arm = site <> ".or[" <> tshow i <> "]"
            others = [ ej | (j, ej) <- zip [0 :: Int ..] es, j /= i ]
        covered <- when'
          [ pure (not normalised)
          , pure (Map.member arm starts)
          , pure (interesting ei)
          , pure (not (null others))
          , sat ctx ei
          , sat ctx (FNot (FOr es))
          , unsat (ctx <> [ei]) (FNot (FOr others))
          ]
          [ finding "vacuous-guard" False arm ei
              "already covered by the alternatives beside it, so it admits nothing new" ]
        isDead <- allChecks [pure (interesting ei), unsat ctx ei]
        (covered <>) <$>
          if isDead
            then pure
              [ finding "dead-branch" False arm ei
                  "can never hold here; the rule reads the same without it"
              | normalised ]
            else go nv ctx arm ei
      FImplies scope req -> sat ctx scope >>= \case
        False -> pure
          [ finding "vacuous-guard" False (site <> ".scope") scope
              "the scope can never hold, so the rule reaches nobody (TRUE only vacuously)"
          | normalised ]
        True -> do
          breach <- when'
            [ pure normalised
            , pure (interesting req)
            , unsat (ctx <> [scope]) req
            ]
            [ finding "unreachable-outcome" False site (FAnd [scope, req])
                "nobody in scope can meet the requirement: everyone it reaches is in breach" ]
          implied <- when'
            [ pure normalised
            , pure (interesting req)
            , contingent req
            , unsat (ctx <> [scope]) (FNot req)
            ]
            [ finding "unreachable-outcome" True site (FImplies scope req)
                "the scope already implies the requirement, so the requirement adds nothing" ]
          inScope <- go nv ctx (site <> ".scope") scope
          inRequirement <- go nv (ctx <> [scope]) (site <> ".requirement") req
          pure (concat [breach, implied, inScope, inRequirement])
      -- Under a negation the polarity flips, and "dead branch" would come to
      -- mean its own opposite, so the normal form's walk stops. A redundant
      -- condition is looked for under it, in the same context.
      FNot e
        | normalised -> pure []
        | otherwise -> go (nubOrd (varsOf e)) ctx (site <> ".not") e
      FVar _ -> pure []
      FTrue -> pure []
      FFalse -> pure []

-- | Every check holds: made in order, and only until one fails.
allChecks :: Monad m => [m Bool] -> m Bool
allChecks = foldr (\c rest -> c >>= \ok -> if ok then rest else pure False) (pure True)

-- | Some check holds: made in order, and only until one does.
anyCheck :: Monad m => [m Bool] -> m Bool
anyCheck = foldr (\c rest -> c >>= \ok -> if ok then pure True else rest) (pure False)

-- | A condition in L4's own connectives, each atom by its label.
renderCondition :: (Int -> Text) -> Formula Int -> Text
renderCondition label = go
 where
  go = \case
    FTrue -> "TRUE"
    FFalse -> "FALSE"
    FVar v -> label v
    FNot x -> "NOT " <> paren x
    FAnd xs -> Text.intercalate " AND " (map paren xs)
    FOr xs -> Text.intercalate " OR " (map paren xs)
    FImplies a b -> paren a <> " IMPLIES " <> paren b
  paren x = case x of
    FAnd (_ : _ : _) -> "(" <> go x <> ")"
    FOr (_ : _ : _) -> "(" <> go x <> ")"
    FImplies {} -> "(" <> go x <> ")"
    _ -> go x

----------------------------------------------------------------------------
-- Rendering
----------------------------------------------------------------------------

jsonEnvelope :: VerifyOptions -> [DecisionReport] -> Int -> Int -> Aeson.Value
jsonEnvelope opts reports total nested =
  Aeson.object
    [ "file" .= opts.verifyFile
    , "ok" .= (total == 0)
    , "coalesceAtoms" .= opts.verifyCoalesce
    , "decisions" .= reports
    , "summary"
        .= Aeson.object
          [ "decisions" .= length reports
          , "analysed" .= length analysed
          , "skipped" .= (length reports - length analysed)
          , "findings" .= total
          , "byKind" .= Map.fromListWith (+) [ (f.findingKind, 1 :: Int) | f <- concatMap reportFindings reports ]
          , "mergedAtomOccurrences" .= sum [ a.anAtoms - a.anAtomClasses | a <- analysed ]
          , "callsReadThrough" .= sum [ r.drUnfolding.readThrough | r <- reports ]
          , "callsLeftOpaque" .= sum [ length r.drUnfolding.leftOpaque | r <- reports ]
          , "nestedNotVisited" .= nested
          , "constants" .= length [ () | a <- analysed, isJust a.anConstant ]
          ]
    ]
 where
  analysed = [ a | r <- reports, Right a <- [r.drResult] ]

-- | The kind of a finding, as the text report names it.
kindWord :: Finding -> Text
kindWord f = case f.findingKind of
  "unsat" -> "unsat"
  "dead-branch" -> "dead branch"
  "vacuous-guard"
    | ".scope" `Text.isSuffixOf` f.findingSite -> "vacuous"
    | otherwise -> "redundant"
  "unreachable-outcome" -> "unreachable"
  other -> other

textReport :: Style -> VerifyOptions -> [DecisionReport] -> Int -> Int -> Text
textReport style opts reports total nested =
  Text.unlines $
    [ bold style "l4 verify" <> "  " <> Text.pack opts.verifyFile, "" ]
      <> intercalate [""] (map decisionLines withFindings)
      <> [ "" | not (null withFindings) ]
      <> [ "  " <> summary ]
      <> map (("  " <>) . dim style) notes
 where
  analysed = [ a | r <- reports, Right a <- [r.drResult] ]
  withFindings = [ (r, fs) | r <- reports, let fs = reportFindings r, not (null fs) ]
  kindWidth = maximum (0 : [ Text.length (kindWord f) | (_, fs) <- withFindings, f <- fs ])
  locWidth = maximum (0 : [ Text.length (showPos f.findingAt) | (_, fs) <- withFindings, f <- fs ])
  indent = Text.replicate (4 + kindWidth + 2 + locWidth + 2) " "

  decisionLines (r, fs) =
    ("  " <> bold style r.drName <> dim style ("  " <> countOf (length fs) "finding"))
      : concatMap findingLines fs
  findingLines f =
    [ "    " <> padRight kindWidth (paintKind f (kindWord f))
        <> "  " <> dim style (padRight locWidth (showPos f.findingAt))
        <> "  " <> f.findingCondition
    , indent <> dim style f.findingMessage
    ]
  paintKind f = case f.findingKind of
    "dead-branch" -> yellow style
    "vacuous-guard" | not (".scope" `Text.isSuffixOf` f.findingSite) -> yellow style
    _ -> red style
  showPos = maybe "" (\p -> tshow p.line <> ":" <> tshow p.column)

  summary =
    bold style (countOf (length analysed) "decision" <> " checked") <> ": "
      <> ( if total == 0
             then green style "no findings"
             else red style (countOf total "finding") <> " in " <> countOf (length withFindings) "decision" )
  notes =
    [ "skipped " <> countOf (length nonBoolean) "decision" <> " that do" <> (if length nonBoolean == 1 then "es" else "")
        <> " not return BOOLEAN" | not (null nonBoolean) ]
      <> [ "skipped " <> r.drName <> ": " <> why | r <- reports, Left (Refused why) <- [r.drResult] ]
      <> [ "constant, not checked: " <> Text.intercalate ", " [ r.drName <> " (" <> literalText b <> ")" | (r, b) <- constants ]
         | not (null constants) ]
      <> [ "not read through in " <> r.drName <> ": " <> why | r <- reports, why <- r.drUnfolding.leftOpaque ]
      <> [ countOf nested "decision" <> " nested in a WHERE " <> (if nested == 1 then "was" else "were")
             <> " not checked on " <> (if nested == 1 then "its" else "their") <> " own" | nested > 0 ]
      <> [ "--no-coalesce-atoms: every occurrence of a condition is its own atom, so only findings that need none repeated are shown"
         | not opts.verifyCoalesce ]
      <> [ "a propositional check: conditions are opaque atoms, so silence is not a proof (see --help)" ]
  nonBoolean = [ r | r <- reports, Left NotBoolean <- [r.drResult] ]
  constants = [ (r, b) | r <- reports, Right a <- [r.drResult], Just b <- [a.anConstant] ]

-- | Strip the backticks L4 uses to quote identifiers containing spaces.
stripBackticks :: Text -> Text
stripBackticks t = fromMaybe t (Text.stripPrefix "`" t >>= Text.stripSuffix "`")

tshow :: Show a => a -> Text
tshow = Text.pack . show
