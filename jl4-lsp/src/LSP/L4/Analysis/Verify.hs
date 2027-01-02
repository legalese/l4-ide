-- | Drafting-consistency analysis over the boolean skeleton
-- of each @DECIDE@, using the query planner's ROBDD.
--
-- == What it looks for
--
-- What no input can do, or every input must, by how the conditions of a
-- @DECIDE@ are joined and by which of them can hold together
-- ("LSP.L4.Analysis.Together"):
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
-- [@never-reached@] A case of a rule that returns something other than BOOLEAN
--   that no input gets to ('neverReached').
--
-- == How it reaches the ROBDD
--
-- @
-- Decide -> L4.Analysis.Skeleton.skeletonOf           -- AND/OR/NOT over atoms
--        -> BoolExpr Int                              -- atoms numbered by term
--        -> L4.Decision.BooleanDecisionQuery.conjunctionIn
-- @
--
-- A reduced ordered BDD is the constant @0@ node if and only if the formula is
-- unsatisfiable, so each check answers with no search. One decision's checks
-- share one BDD, in which each part of the rule is compiled once. What is
-- satisfiable there is put to a solver, node by node, which knows what the
-- atoms say ('settled').
--
-- Carved from @unstable@, where it reads the ladder diagram. Here it reads the
-- skeleton in "L4.Analysis.Skeleton", which reads a rule as that ladder does,
-- and keys atoms by their term, so that two atoms are one proposition only when
-- they are the same term.
--
-- This module is the engine and its two reports, JSON and text, shared by
-- @l4 verify@ and the language server's @l4/verify@ request.
module LSP.L4.Analysis.Verify
  ( VerifyConfig (..)
  , defaultVerifyConfig
  , VerifyReport (..)
  , verifyModule
  , unknownDecisions
  , findingCount
  , mayRefuseFails
  , verifyJson
  , verifyText
  ) where

import Base
import qualified Base.Text as Text
import Control.Applicative ((<|>))
import Data.Functor (($>), (<&>))
import qualified Data.Aeson as Aeson
import Data.Aeson ((.=))
import qualified Data.Map.Strict as Map
import qualified Data.Set as Set
import Optics (gplate, toListOf, traverseOf)

import qualified LSP.L4.Rules as Rules

import L4.Discharge (sectionBinders)
import L4.Analysis.Identity (Reading, countingFrom, holdsFunction, newReading, steadyNames, tellNamesApart, wasToldApart)
import L4.Analysis.Skeleton
import qualified L4.Decision.BooleanDecisionQuery as BDQ
import L4.Parser.SrcSpan (SrcPos (..), SrcRange (..))
import L4.Print (prettyLayout)
import L4.Prove.Lower (Input (..), typesOfInputs)
import L4.Prove.Total (Answers (..), Functions (..), answersOf)
import L4.Prove.Types (ProveEnv (..))
import L4.Cycles (libraryFile)
import L4.Desugar (carameliseExprByUnique)
import L4.Refusal (Refusals (..), placeholderDefinitions, refusalReachApart)
import L4.Syntax
import qualified L4.Transform as Transform
import qualified L4.TypeCheck as TC
import L4.Viz.AtomKey (rulesThat)
import qualified L4.Viz.GuardedRows as GR
import L4.Annotation (Anno_ (..), emptyAnno, getAnno, rangeOf)

import LSP.L4.Analysis.Load (LeftOut, Rule (..), leftOutJson, leftOutLines, programOf, rulesOf, soundPart, writtenName)
import LSP.L4.Analysis.Report
import LSP.L4.Analysis.Solver (Solver)
import LSP.L4.Analysis.Together (Reply (..), askTogether, givesOf, neverAnswers)

----------------------------------------------------------------------------
-- Configuration
----------------------------------------------------------------------------

data VerifyConfig = VerifyConfig
  { decisions     :: [Text]
    -- ^ the decisions to check, by name; every BOOLEAN DECIDE when empty
  , coalesceAtoms :: Bool
    -- ^ whether two occurrences of one term are one atom
  , maxNodes      :: Int
    -- ^ a decision whose normal form has more nodes is skipped
  , effort        :: Int
    -- ^ how many times the usual the solver may take to say whether some
    -- conditions can hold together
  , failOnMayRefuse :: Bool
    -- ^ a rule that may REFUSE, analysed or not, fails the run
  , surface       :: Surface
  }

defaultVerifyConfig :: Surface -> VerifyConfig
defaultVerifyConfig s = VerifyConfig
  { decisions = []
  , coalesceAtoms = True
  , maxNodes = 4096
  , effort = 1
  , failOnMayRefuse = False
  , surface = s
  }

-- | One run: a report per decision, and the decisions nested in a @WHERE@
-- that were not visited.
data VerifyReport = VerifyReport
  { config           :: VerifyConfig
  , decisionReports  :: [DecisionReport]
  , nestedNotVisited :: Int
  , leftOut          :: [LeftOut]
  , compared         :: Bool
    -- ^ whether a solver was there to say which conditions can hold together
  }

-- | Check the module's decisions, those of them that check. The solver says
-- which of their conditions can hold together; without one each stands alone.
-- The source is the text that was checked, for conditions to be quoted
-- in their author's words.
verifyModule :: VerifyConfig -> Maybe Solver -> Maybe Text -> Rules.TypeCheckResult -> IO VerifyReport
verifyModule cfg solver source whole = do
  reports <- analyseModule cfg solver source tc
  pure VerifyReport
    { config = cfg
    , decisionReports = reports
    , nestedNotVisited = nestedNotVisited tc
    , leftOut = out
    , compared = isJust solver && cfg.coalesceAtoms
    }
 where
  (tc, out) = soundPart whole

-- | The names the configuration asks for that name no decision of the module.
unknownDecisions :: VerifyConfig -> Rules.TypeCheckResult -> [Text]
unknownDecisions cfg tc =
  [ n | n <- cfg.decisions, not (any (\k -> n == k || n == stripBackticks k) known) ]
 where
  known = map decideName (topLevelDecides tc)

findingCount :: VerifyReport -> Int
findingCount vr = length (concatMap reportFindings vr.decisionReports)

-- | Whether the run fails because a rule may REFUSE, which it does only where
-- the configuration says that it should.
mayRefuseFails :: VerifyReport -> Bool
mayRefuseFails vr = vr.config.failOnMayRefuse && any failing vr.decisionReports
 where
  failing d = not (null d.drRefusals)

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
    -- ^ where to look: 'findingWrittenAt', else where the first condition of
    -- the part that it is about is written there, which is not where that
    -- condition is written first in the rule ('lookFor')
  , findingCondition :: Text
    -- ^ the condition, in the rule's own words
  , findingPlace     :: Maybe Place
    -- ^ where the part of the rule that it is about is written
  , findingPart      :: Maybe (Piece, Bool)
    -- ^ the same, as a piece of the source ('nodePart')
  , findingConstants :: Text
    -- ^ the end of the message that names the constants it reads through
  , findingOnce      :: Bool
    -- ^ each of the places that use it can do without it, and it is not known
    -- that all of them can at once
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
  , anSilent      :: Bool
    -- ^ it comes to a REFUSE at every input
  }

data DecisionReport = DecisionReport
  { drName      :: Text
  , drResult    :: Either Skip Analysis
  , drUnfolding :: Unfolding
  , drUnsettled :: Int
    -- ^ how many times the solver could not say whether some conditions can hold
    -- together
  , drAlone     :: Int
    -- ^ how many conditions may not have one value all through a run, so that
    -- each is taken by itself wherever it stands
  , drRefusals  :: [Text]
    -- ^ the reason of each REFUSE that is written in it or in what it calls
  , drPlaceholders :: [Text]
    -- ^ the reason of each placeholder it reaches: the prelude's @TBD@, a rule
    -- not yet written, which is told apart from a refusal (ruling R7)
  }

-- | Why a decision was not analysed. Never silently dropped: a decision this
-- command cannot read is a hole in what a clean run means.
data Skip
  = NoConditions Bool
    -- ^ it neither returns BOOLEAN nor chooses between cases; and whether it is
    -- a contract: a rule that returns DEONTIC
  | Refused Text

skipText :: Skip -> Text
skipText = \case
  NoConditions _ -> "it does not return a BOOLEAN and has no cases"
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
      Aeson.object $
        [ "name" .= d.drName
        , "analysed" .= False
        , "reason" .= skipText why
        , "mayRefuse" .= d.drRefusals
        ]
          <> placeholdersField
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
        , "unsettled" .= d.drUnsettled
        , "takenAlone" .= d.drAlone
        , "mayRefuse" .= d.drRefusals
        ]
          <> ["constant" .= literalText b | Just b <- [a.anConstant]]
          <> ["neverAnswers" .= True | a.anSilent]
          <> placeholdersField
   where
    -- present only on a decision that reaches a placeholder
    placeholdersField = ["placeholders" .= d.drPlaceholders | not (null d.drPlaceholders)]

reportFindings :: DecisionReport -> [Finding]
reportFindings d = either (const []) (.anFindings) d.drResult

----------------------------------------------------------------------------
-- Analysis, per module
----------------------------------------------------------------------------

analyseModule :: VerifyConfig -> Maybe Solver -> Maybe Text -> Rules.TypeCheckResult -> IO [DecisionReport]
analyseModule cfg solver source tc =
  for (filter (wanted . decideName) (topLevelDecides tc)) \decide -> do
    -- a placeholder is a rule not yet written, and no refusal (ruling R7)
    let MkRefusals why later = reachOf decide
    report <- analyseDecide (if Set.null why then \_ -> pure Set.empty else silentIn decide) (together decide) (not (Set.null why)) (mayNotAnswer decide) cfg source tc (inputsOf decide) callees decide
    pure report { drRefusals = Set.toList why, drPlaceholders = Set.toList later }
 where
  modules = map (.module') (tc : Rules.transitiveDependencies tc)
  (reachOf, reachOfAtom) = refusalReachApart (placeholderDefinitions libraryFile modules) modules
  -- a condition that reaches nothing but a placeholder is one more opaque
  -- condition, which can be TRUE or FALSE
  placeholder a = let MkRefusals why later = reachOfAtom a.expr in Set.null why && not (Set.null later)
  together decide silent sp = case solver of
    Just z3 | cfg.coalesceAtoms ->
      askTogether z3 cfg.effort program (decideName decide) (inputsOf decide) [ c | c@(v, _) <- conditionsIn sp, v `Set.notMember` silent ]
    _ -> \_ _ -> pure mempty
  silentIn decide sp = case solver of
    Just z3 | cfg.coalesceAtoms ->
      Set.fromList <$> neverAnswers z3 cfg.effort program (decideName decide) (inputsOf decide) (conditionsIn sp)
    _ -> pure Set.empty
  -- A condition that may not have one value all through a run is not one to a
  -- solver. A REFUSE is neither TRUE nor FALSE.
  conditionsIn sp = [ (v, a.expr) | v <- spaceOrder sp, Just a@Atom {key = KTerm _} <- [Map.lookup v sp.spAtoms], not (isRefusal a), not (placeholder a) ]
  program = programOf tc
  -- What is ASSUMEd is given, as an input is.
  mayNotAnswer decide e = answersOf program { peAssumes = Map.empty } (AnyFunction (typesOfInputs (inputsOf decide))) (Map.keys program.peAssumes <> map getUnique (concatMap (.inNames) (inputsOf decide))) e < Always
  inputs = Map.fromList [ (getUnique r.called, map fst r.inputs) | r <- rulesOf tc ]
  inputsOf (MkDecide _ _ (MkAppForm _ n _ _) _) = Map.findWithDefault [] (getUnique n) inputs
  callees = unfoldableRules tc
  wanted nm
    | null cfg.decisions = True
    | otherwise = any (\want -> want == nm || want == stripBackticks nm) cfg.decisions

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
decideName (MkDecide _ _ (MkAppForm _ n _ _) _) = writtenName n

decideAt :: Decide Resolved -> Maybe SrcPos
decideAt (MkDecide _ _ (MkAppForm ann _ _ _) _) = (.start) <$> rangeOf ann

isRefusal :: Atom -> Bool
isRefusal a = case a.expr of
  Refuse {} -> True
  _ -> False

literalText :: Bool -> Text
literalText b = if b then "TRUE" else "FALSE"

-- | Is this the body of a rule that returns BOOLEAN? Its type is zonked with
-- its own module's substitution, since a rule with no @GIVETH@ carries an
-- inference variable otherwise.
returnsBoolean :: Rules.TypeCheckResult -> Expr Resolved -> Bool
returnsBoolean m e = returnType m e == Just TC.booleanUnique

-- | The type constructor of what the body of a rule returns.
returnType :: Rules.TypeCheckResult -> Expr Resolved -> Maybe Unique
returnType m e = case getAnno e of
  Anno {extra = Extension {resolvedInfo = Just (TypeInfo ty _)}} ->
    case TC.applyFinalSubstitution m.substitution (moduleUriOf m) ty of
      TyApp _ (Ref _ u _) _ -> Just u
      _ -> Nothing
  _ -> Nothing

moduleUriOf :: Rules.TypeCheckResult -> NormalizedUri
moduleUriOf m = case m.module' of MkModule _ uri _ -> uri

-- | Analyse one decision, given how to learn which of its atoms never answer,
-- and which of the others can hold together, and whether it may REFUSE.
--
-- Most findings are read off the normal form, whose conditions need not
-- exist in the source; a redundant condition is read off the rule as written
-- ('Written'). Local bindings are put in first. A call to another BOOLEAN
-- rule is one atom, but not an opaque one: 'callMeanings' works out what it
-- means, and every satisfiability check uses that meaning.
--
-- Of a rule that returns something else, the tests that choose between its
-- cases are read ('casesOf').
analyseDecide
  :: Monad m
  => (Space -> m (Set Int)) -> (Set Int -> Space -> Ask m) -> Bool -> (Expr Resolved -> Bool)
  -> VerifyConfig -> Maybe Text -> Rules.TypeCheckResult -> [Input] -> Callees -> Decide Resolved -> m DecisionReport
analyseDecide silentIn askAbout mayRefuse mayNotAnswer cfg source tc inputs callees decide@(MkDecide _ _ _ body0)
  | returned == Just TC.contractUnique = skipped (NoConditions True)
  | otherwise = case Transform.inlineLocalBindingsForDrawing body0 of
      Nothing
        | isBoolean -> skipped (Refused "it is written as clauses too long to read through")
        | otherwise -> skipped (NoConditions False)
      Just body
        | not isBoolean, not (any chooses (cosmos body0)) -> skipped (NoConditions False)
        -- counted as far as the budget: a local definition used twice is here
        -- twice, and so is each that it uses
        | not (null (drop unfoldBudget (cosmos body))) ->
            skipped (Refused ("with its definitions put in place it has more than " <> tshow unfoldBudget <> " parts"))
        | not isBoolean -> uncurry choosing (runState (casesOf body0 body) start)
        -- counted before the skeleton is drawn, which would build all of it
        | not (normalFormWithin cfg.maxNodes body) -> tooBig
        | Transform.writtenAsClauses decide
        , SAtom _ a <- (fst (normal body)).skel
        , Consider leafAnn _ _ <- a.expr
        , Just PmConsider {} <- view annPmSynthetic leafAnn ->
            skipped (Refused notBrokenDown)
        | nodeCount cfg.maxNodes (fst (normal body)) > cfg.maxNodes -> tooBig
        | otherwise -> deciding body
 where
  name = decideName decide
  returned = returnType tc body0
  isBoolean = returned == Just TC.booleanUnique
  constant = GR.literalBool body0
  normal body = runState (drawnFrom True body) start
  -- one reading goes through all that is drawn of the rule
  start = newReading \u -> u `Set.member` given || callees.steady keeps u
  keeps = not (callees.disturbs body0)
  given = Set.fromList [ getUnique n | keeps, i <- inputs, not (callees.functionIn i.inType), n <- i.inNames ]
  skipped why = pure (DecisionReport name (Left why) noUnfolding 0 0 [] [])
  tooBig = skipped (Refused ("its normal form has more than " <> tshow cfg.maxNodes
                             <> " nodes (" <> cfg.surface.option "max-nodes" <> "); it grows exponentially with the width of an OR of ANDs"))
  notBrokenDown =
    "its clauses match a pattern other than an enum value or a literal (JUST x, a list, and the like), so the whole rule is one condition and there is nothing in it to check"
  meaningsIn space
    | cfg.coalesceAtoms = runState (callMeanings cfg callees space)
    | otherwise = (noMeanings space,)
  -- a call is asked about as what it means
  asked meanings space = space { spOrder = filter (\v -> v `Map.notMember` meanings.cmDefs && v `Set.notMember` meanings.cmUnasked) space.spOrder }
  checking meanings space silent = settled (askAbout silent (asked meanings space)) (concat [ [v, givesOf v] | v <- spaceOrder space ])
  -- apart, no condition of the rule is one of another drawing of it
  rewritten draw answers body told space
    | cfg.coalesceAtoms = rewriting draw answers body0 body told space
    | otherwise = \_ _ -> Nothing
  known meanings space silent = Known
    { knWords = wordsOf source
    , knDefs = meanings.cmDefs
    , knListed = meanings.cmListed
    , knRefusals = silent <> Map.keysSet (Map.filter isRefusal space.spAtoms)
    -- with each condition taken apart, where the rule answers is not worked out
    , knMayNotAnswer = mayRefuse || (not cfg.coalesceAtoms && mayNotAnswer body0)
    , knRuleAt = decideAt decide
    }
  report meanings space analysis unclear =
    DecisionReport name (Right analysis) (Unfolding (Map.size meanings.cmDefs) meanings.cmOpaque) unclear (Set.size (alone meanings space)) [] []
  -- a call that is read through is its conditions
  alone meanings space = Set.fromList
    [ a.label | (v, a@Atom {key = KOccurrence {}}) <- Map.toList space.spAtoms, v `Map.notMember` meanings.cmDefs, not (isRefusal a) ]

  deciding body = do
    let (normalised, reading1) = normal body
        (bodyExpr, space1) = toBool (emptySpace cfg.coalesceAtoms) normalised
        (meanings, reading2) = meaningsIn space1 reading1
        (told, reading3) = runState (tellNamesApart body) reading2
        (writtenNode, reading4) = runState (skeletonOf False told) reading3
        -- a condition of the rule as written is the same one in a copy of it
        again e = evalState (skeletonOf False e) (countingFrom reading3 reading4)
        (writtenExpr, space2) = toBool meanings.cmSpace writtenNode
        -- where it answers, if there may be inputs at which it does not
        (answers, (reading5, space))
          | cfg.coalesceAtoms && mayNotAnswer body0 = first Just (runState (whereItAnswers mayNotAnswer told) (reading4, space2))
          | otherwise = (Nothing, (reading4, space2))
        againAnswers e = answers $> case runState (whereItAnswers mayNotAnswer e) (countingFrom reading4 reading5, space) of
          (still, (_, space')) | space'.spNext == space.spNext -> Just still
          _ -> Nothing
    ((neverSaid, findings), unclear) <-
      if isJust constant
        then pure ((False, []), 0)
        else do
          silent <- silentIn (asked meanings space)
          checking meanings space silent (analyseBody (known meanings space silent) answers (rewritten again againAnswers body told space) (Drawn bodyExpr normalised) (Drawn writtenExpr writtenNode))
    pure $ report meanings space Analysis
      { anAtoms = length (atomsOf normalised)
      , anAtomClasses = length (spaceOrder space1)
      , anNodes = nodeCount cfg.maxNodes normalised
      , anFindings = findings
      , anConstant = constant
      , anSilent = neverSaid
      } unclear

  choosing cases reading0
      | null cases = skipped (NoConditions False)
      | sum (map (nodeCount cfg.maxNodes) tests) > cfg.maxNodes = tooBig
      | otherwise = do
          silent <- silentIn (asked meanings space)
          (findings, unclear) <- checking meanings space silent (neverReached (known meanings space silent) tests')
          pure $ report meanings meanings.cmSpace Analysis
            { anAtoms = length (concatMap atomsOf tests)
            , anAtomClasses = length (spaceOrder space1)
            , anNodes = sum (map (nodeCount cfg.maxNodes) tests)
            , anFindings = findings
            , anConstant = Nothing
            , anSilent = False
            } unclear
     where
      (drawnCases, reading1) = runState (traverse (traverse (\e -> (e,) <$> skeletonOf False e)) cases) reading0
      tests = concatMap (map snd . toList) drawnCases
      (read', space1) = runState (traverse (traverse (\(e, n) -> (e,) . (`Drawn` n) <$> state (`toBool` n))) drawnCases) (emptySpace cfg.coalesceAtoms)
      (meanings, reading2) = meaningsIn space1 reading1
      (tests', (_, space)) = runState (traverse (traverse (\(e, drawn) -> Test (testStart e) drawn <$> whereItAnswers mayNotAnswer e)) read') (reading2, meanings.cmSpace)

-- | A rule drawn: its names told apart, and then its skeleton.
drawnFrom :: Bool -> Expr Resolved -> State Reading Node
drawnFrom normalForm e = tellNamesApart e >>= skeletonOf normalForm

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
  , spOrder    :: [Int]
    -- ^ reversed
  , spNext     :: Int
  }

emptySpace :: Bool -> Space
emptySpace c = Space c Map.empty Map.empty [] 0

spaceOrder :: Space -> [Int]
spaceOrder = reverse . (.spOrder)

-- | The variable of an atom, made if it is new.
varFor :: Space -> Atom -> (Int, Space)
varFor sp a
  | sp.spCoalesce, Just v <- Map.lookup a.key sp.spByKey = (v, sp)
  | otherwise =
      let v = sp.spNext
       in ( v
          , sp { spByKey = if sp.spCoalesce then Map.insert a.key v sp.spByKey else sp.spByKey
               , spAtoms = Map.insert v a sp.spAtoms
               , spOrder = v : sp.spOrder
               , spNext = v + 1
               }
          )

-- | A skeleton as a formula over the space's variables, keeping its
-- shape node for node, so that a site of the formula is the same site of the
-- skeleton ('siteMap').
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
    SAtom _ a -> FVar <$> state \sp -> varFor sp a

-- | An atom in its author's words, as they stand at its own place, where the
-- source can be read, else as printed. One condition can be written in other words
-- elsewhere: each clause of a rule gives the inputs names of its own.
wordsOf :: Maybe Text -> Atom -> Text
wordsOf source a = oneLine (fromMaybe (prettyLayout a.expr) (source >>= \src -> writtenWords src a.expr))

-- | A formula that was read off this part of a drawing, each variable with the
-- words of its atom there.
inWords :: (Atom -> Text) -> Node -> Formula Int -> Formula (Int, Text)
inWords wording = go
 where
  go n e = case (n.skel, e) of
    (SAnd xs, FAnd es) -> FAnd (zipWith go xs es)
    (SOr xs, FOr es) -> FOr (zipWith go xs es)
    (SNot x, FNot e') -> FNot (go x e')
    (SImplies a b, FImplies p q) -> FImplies (go a p) (go b q)
    -- a scope and a requirement that nobody in it meets
    (SImplies a b, FAnd [p, q]) -> FAnd [go a p, go b q]
    (SAtom _ a, FVar v) -> FVar (v, wording a)
    _ -> (\v -> (v, tshow v)) <$> e

----------------------------------------------------------------------------
-- Calls to other rules
----------------------------------------------------------------------------

-- | What the call atoms of one decision mean, in that decision's space.
data CallMeanings = CallMeanings
  { cmDefs   :: Map Int (Formula Int)
    -- ^ a call atom's variable -> its meaning, unfolded all the way down
  , cmOpaque :: [Text]
    -- ^ call atoms that stayed opaque, each with the reason
  , cmUnasked :: Set Int
    -- ^ conditions of a called rule that read a name which is bound in it, such
    -- as one from a @WHEN@. The solver is not asked about them: with them it took
    -- ten seconds over one rule, and without them less than one.
  , cmListed :: Set Int
    -- ^ call atoms whose called rule is itself a constant
  , cmSpace  :: Space
    -- ^ the space, with the atoms the meanings introduce, each placed right
    -- after the call it comes from in the order (a BDD's size depends on its
    -- order, and an arm far from its own guard made a 22-arm rule take
    -- minutes instead of seconds on unstable)
  }

noMeanings :: Space -> CallMeanings
noMeanings = CallMeanings Map.empty [] Set.empty Set.empty

callMeanings :: VerifyConfig -> Callees -> Space -> State Reading CallMeanings
callMeanings cfg callees sp0 = do
  (attempts, finalSpace) <- foldM step ([], sp0 { spOrder = [] }) callVars
  pure CallMeanings
    { cmDefs = Map.fromList [ (v, d) | (v, Right d) <- attempts ]
    , cmOpaque = [ label v <> ": " <> why | (v, Left why) <- attempts ]
    , cmUnasked = Set.fromList
        [ v
        | (v, a) <- Map.toList finalSpace.spAtoms, v `Map.notMember` sp0.spAtoms
        , any wasToldApart a.expr ]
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
  step (acc, sp) v =
    let sp' = sp { spOrder = v : sp.spOrder }
     in case Map.lookup v sp0.spAtoms >>= unfolded of
          Nothing -> pure (acc, sp')
          Just (Left why) -> pure (acc <> [(v, Left why)], sp')
          Just (Right x) -> meaningOf x <&> \case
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

  meaningOf x = case Transform.inlineLocalBindingsForDrawing x of
    Nothing -> pure (Left tooLongReason)
    Just x' -> drawnFrom False x' <&> \node ->
      if nodeCount cfg.maxNodes node > cfg.maxNodes
        then Left ("its meaning has more than " <> tshow cfg.maxNodes <> " nodes (" <> cfg.surface.option "max-nodes" <> ")")
        else Right node

  tooLongReason = "it calls a rule written as clauses too long to read through"

-- | A memory guard, in expression nodes, on a rule with its local definitions
-- put in place, which is skipped past it, and on unfolding one call, which
-- then stays opaque. Either is named.
unfoldBudget :: Int
unfoldBudget = 200000

-- | The rules a call may be read through to, and the rules written as clauses
-- too long to read through, a call to which is left as an atom.
data Callees = Callees
  { readable :: Map Unique Transform.Unfoldable
  , tooLong  :: Set Unique
  , steady   :: Bool -> Unique -> Bool
    -- ^ whether a name stands for one value, or one function, all through a run
    -- ('steadyNames'), given whether the inputs of a section do
  , disturbs :: Expr Resolved -> Bool
    -- ^ whether an input need not keep its value in a rule with this body,
    -- because an input is not worked out before it is needed: it writes to the
    -- record, has a part worked out as if at another time, as @EVAL AS OF SYSTEM
    -- TIME@ has, or supplies a section's input, here or in a rule that it names
  , functionIn :: Type' Resolved -> Bool
    -- ^ whether a value of this type can be a function, or hold one
  }

-- | Every top-level DECIDE that returns a BOOLEAN, in this module and every
-- module it imports, minus the recursive ones. Each body is zonked with its
-- own module's substitution, lazily, only if a call reads through to it.
unfoldableRules :: Rules.TypeCheckResult -> Callees
unfoldableRules tc0 =
  Callees
    { readable = Map.mapWithKey (\u (Transform.MkUnfoldable ps rhs) -> Transform.MkUnfoldable ps (zonkFor u rhs)) readsThrough
    , tooLong = Map.keysSet tooLongToRead
    , steady = \givens -> if givens then kept else unkept
    , disturbs = \e -> any disturbing (cosmos e) || not (Set.disjoint disturbers (Transform.callees e))
    , functionIn = holdsFunction (Map.unions (map fst roots))
    }
 where
  modules = tc0 : Rules.transitiveDependencies tc0
  roots = [ (m.entityInfo, root) | m <- modules, MkModule _ _ root <- [m.module'] ]
  sectionInputs = foldMap (Map.keysSet . sectionBinders . (.module')) modules
  kept = steadyNames roots sectionInputs True
  unkept = steadyNames roots sectionInputs False
  disturbers = rulesThat disturbing (map snd roots)
  disturbing = \case
    Record {} -> True
    AppNamed _ _ _ order -> maybe True (any (< 0)) order
    App _ r _ -> getUnique r `elem`
      [ TC.evalAsOfSystemTimeUnique, TC.evalUnderValidTimeUnique, TC.evalUnderRulesEffectiveAtUnique, TC.evalUnderRulesEncodedAtUnique
      , TC.everBetweenUnique, TC.alwaysBetweenUnique, TC.whenLastUnique, TC.whenNextUnique, TC.valueAtUnique ]
    _ -> False
  (readsThrough, tooLongToRead) =
    Map.partition (\(Transform.MkUnfoldable _ rhs) -> Transform.clausesReadThrough rhs) straight
  candidates = concatMap fromModule modules
  straight = Transform.pruneRecursive (Map.fromList [ (u, unf) | (u, (unf, _)) <- candidates ])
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

-- | A drawing of the rule, and it as a formula in the analysis's space. In the
-- one without the normal form the conjunctions are the drafter's own. A
-- guarded chain's rows still carry the negations of the guards before them,
-- which nobody wrote; those copies have no start, and the walk reports a
-- redundant condition only where it has one.
data Drawn = Drawn
  { dBody :: Formula Int
  , dNode :: Node
  }

-- | A part of the rule as written: where it starts, or where the first of its
-- parts does, and how large it is, which tells it from its own first part. A
-- local definition that is used twice is drawn twice, and its parts are at the
-- same places both times. So are the copies of a guard, if they count.
type Place = (SrcPos, Int)

placeOf :: Bool -> Node -> Maybe Place
placeOf copies n = (, nodeCount maxBound n) <$> startOf n
 where
  startOf m = m.start <|> (if copies then m.origin else Nothing) <|> listToMaybe (mapMaybe startOf (parts m.skel))
  parts = \case
    SAnd xs -> xs
    SOr xs -> xs
    SNot x -> [x]
    SImplies a b -> [a, b]
    _ -> []

-- | The rule as written with a piece of its source made TRUE, or made FALSE: in
-- each of the places that use it alone, and in all of them. 'Nothing' where
-- that says no more than the walk did, because one place uses it and the rule
-- answers at every input. A rule that comes to hold a condition it did not have
-- is 'Nothing' too.
type Rewritten = Piece -> Bool -> Maybe ([Maybe Remade], Maybe Remade)

-- | A rule made into another: what it is, and where it answers, if the rule may
-- not answer at every input.
data Remade = Remade
  { rmBody    :: Formula Int
  , rmAnswers :: Maybe (Formula Int)
  }

-- | 'Rewritten', given how to draw a rule, how to tell where one answers, the
-- rule, the rule with its local definitions put in place, that with its names told
-- apart, and the space that its conditions are in.
rewriting :: (Expr Resolved -> Node) -> (Expr Resolved -> Maybe (Maybe (Formula Int))) -> Expr Resolved -> Expr Resolved -> Expr Resolved -> Space -> Rewritten
rewriting draw answers body0 body told space = \p value ->
  let uses = Map.findWithDefault 0 p usedAt
      each | uses > manyUses = [Nothing]
           | otherwise = [ asFormula (fixed p value (== i)) | i <- [0 .. uses - 1] ]
   in case () of
        _ | Set.member p unread -> Just ([Nothing], Nothing)
          | uses > 1 || Set.member p guards || isJust (answers told) -> Just (each, asFormula (fixed p value (const True)))
          | otherwise -> Nothing
 where
  -- an expression, and each answer of it if it is a chain
  piecesOf e = case writtenPart e of
    Nothing -> []
    Just p -> Whole p : [ AnswerOf p i | Just rows <- [GR.normaliseGuarded e], i <- [0 .. length rows.grRows] ]
  pieces = concatMap piecesOf . cosmos
  usedAt = Map.fromListWith (+) (map (, 1 :: Int) (pieces body))
  -- a guard is written once and read again in each later row
  guards = Set.fromList (concat [ pieces test | x <- cosmos body, Just rows <- [GR.normaliseGuarded x], (test, _) <- rows.grRows ])
  -- a definition that is still named with its definitions put in place, as one
  -- passed to @any@ is, is used where its text is not seen, and so is each that
  -- it uses
  unread = Set.fromList (concatMap pieces (Map.elems (Map.restrictKeys definitions (reach (named body)))))
  definitions = Map.fromList
    [ (getUnique n, e)
    | locals <- [ ds | Where _ _ ds <- cosmos body0 ] <> [ ds | LetIn _ ds _ <- cosmos body0 ]
    , LocalDecide _ (MkDecide _ _ (MkAppForm _ n _ _) e) <- locals ]
  named e = Set.intersection (Map.keysSet definitions) (Set.fromList (map getUnique (toListOf (gplate @Resolved) (clearAnno e))))
  reach seen =
    let more = seen <> foldMap named (Map.restrictKeys definitions seen)
     in if more == seen then seen else reach more
  manyUses = 50
  asFormula e =
    let (formula, space') = toBool space (draw e)
     in if space'.spNext == space.spNext then Remade formula <$> sequence (answers e) else Nothing
  -- It stays where it is, beside what makes it TRUE or FALSE: a condition that
  -- is its own at each occurrence is known by how many are before it.
  fixed p value chosen = evalState (go told) (0 :: Int)
   where
    go e
      | Whole q <- p, writtenPart e == Just q = state \i -> (if chosen i then made e else e, i + 1)
      | AnswerOf q row <- p, writtenPart e == Just q = state \i -> (if chosen i then GR.mapAnswer row made e else e, i + 1)
      | otherwise = traverseOf (gplate @(Expr Resolved)) go e
    made e = (if value then Or else And) emptyAnno e (constant value)
  constant value = App emptyAnno (Def (if value then TC.trueUnique else TC.falseUnique) (MkName emptyAnno (NormalName (literalText value)))) []

-- | Where a rule answers, and neither refuses nor stops with an error: what is
-- worked out for it at an input, each part after the one before it and only as
-- far as is needed, all gives a value. Whether a condition that may not give one
-- does, at an input, is a variable of its own ('givesOf'), which a solver may know
-- more of.
-- A CONSIDER gives none where no case of it is met and it has no OTHERWISE.
whereItAnswers :: (Expr Resolved -> Bool) -> Expr Resolved -> State (Reading, Space) (Formula Int)
whereItAnswers mayNotAnswer = go . carameliseExprByUnique
 where
  go e = case e of
    Where _ x _ -> go x
    Not _ x -> go x
    And {} -> inTurn (\x rest -> FOr [FNot x, rest]) (scanAnd e)
    Or {} -> inTurn (\x rest -> FOr [x, rest]) (scanOr e)
    Implies _ p q -> inTurn (\x rest -> FOr [FNot x, rest]) [p, q]
    Inert {} -> pure FTrue
    _ | Just rows <- GR.normaliseGuarded e, not (any (GR.hasEffectfulNode . fst) rows.grRows) ->
          foldr row (maybe (pure FFalse) go rows.grOtherwise) rows.grRows
      | mayNotAnswer e -> value e <&> \case
          FVar v -> FVar (givesOf v)
          _ -> FFalse
      | otherwise -> pure FTrue
  inTurn past = foldr (\x rest -> do
    gives <- go x
    v <- value x
    after' <- rest
    pure (FAnd [gives, past v after'])) (pure FTrue)
  row (test, answer) rest = do
    gives <- go test
    v <- value test
    here <- go answer
    later <- rest
    pure (FAnd [gives, FOr [FNot v, here], FOr [v, later]])
  value x = state \(reading, space) ->
    let (n, reading') = runState (skeletonOf False x) reading
        (formula, space') = toBool space n
     in (formula, (reading', space'))

-- | Something of each site of a skeleton, named as 'analyseBody' names sites.
siteMap :: (Node -> Maybe a) -> Node -> Map Text a
siteMap ofNode = go "body"
 where
  go site n =
    maybe Map.empty (Map.singleton site) (ofNode n) <> children site n.skel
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

varsOf :: Formula v -> [v]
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

-- | What a walk says of a part of the rule.
data Met
  = Wrong (Finding, Formula Int)
  | Needed (Maybe Place) (Checks Bool)
    -- ^ it is needed where it stands, if the check holds
  | CanHold (Maybe Place)
    -- ^ its conditions can all hold there, so it is not "unsat", though it may
    -- still add nothing

-- | What is known of one decision's atoms.
data Known = Known
  { knWords     :: Atom -> Text
  , knDefs      :: Map Int (Formula Int)
    -- ^ 'cmDefs'
  , knListed    :: Set Int
    -- ^ 'cmListed'
  , knRefusals  :: Set Int
    -- ^ the atoms that are a REFUSE, or always come to one
  , knMayNotAnswer :: Bool
    -- ^ there may be inputs at which it refuses, or stops with an error
  , knRuleAt    :: Maybe SrcPos
  }

-- | The checks of one decision, which share one BDD, with the conjunctions met
-- so far that the BDD can satisfy, and those of them that no input can.
data Checking = Checking
  { ckBdd        :: BDQ.SatSession Int
  , ckMet        :: Set BDQ.NodeId
  , ckImpossible :: Set BDQ.NodeId
  }

type Checks = State Checking

-- | Does some input meet all of these? The context comes first, so the checks
-- of one conjunction's parts share it.
sat' :: Known -> [Formula Int] -> Checks Bool
sat' kn = satisfiable . map (lowerFormula kn.knDefs)

satisfiable :: [BDQ.BoolExpr Int] -> Checks Bool
satisfiable es = state \ck -> case BDQ.conjunctionIn es ck.ckBdd of
  (Just n, bdd) | Set.notMember n ck.ckImpossible -> (True, ck { ckBdd = bdd, ckMet = Set.insert n ck.ckMet })
  (_, bdd) -> (False, ck { ckBdd = bdd })

-- A walk over a rule carries what must hold where it is as one formula already
-- compiled, so that a check costs the same however much that is
-- (legalese/l4-ide#1432). Each formula is compiled once.

-- | The formula, compiled.
hold :: Known -> Formula Int -> Checks BDQ.Held
hold kn e = state \ck -> let (h, bdd) = BDQ.holdIn (lowerFormula kn.knDefs e) ck.ckBdd in (h, ck { ckBdd = bdd })

-- | Both.
both :: BDQ.Held -> BDQ.Held -> Checks BDQ.Held
both a b = state \ck -> let (h, bdd) = BDQ.conjoinIn a b ck.ckBdd in (h, ck { ckBdd = bdd })

-- | Does some input meet it? As 'satisfiable' asks of a conjunction.
meets :: BDQ.Held -> Checks Bool
meets h = state \ck ->
  if BDQ.possible h && Set.notMember (BDQ.heldNode h) ck.ckImpossible
    then (True, ck { ckMet = Set.insert (BDQ.heldNode h) ck.ckMet })
    else (False, ck)

-- | For each of these, the context and all the others: each from what comes
-- before it and what comes after it, and not from the others one by one.
besides :: BDQ.Held -> [BDQ.Held] -> Checks [BDQ.Held]
besides ctx hs = do
  before <- running ctx hs
  after <- reverse <$> running BDQ.heldTrue (reverse hs)
  zipWithM both before after
 where
  running acc = \case
    [] -> pure []
    h : rest -> (acc :) <$> (both acc h >>= \acc' -> running acc' rest)

-- | How to learn which of these nodes no input makes TRUE.
type Ask m = [BDQ.Branching Int] -> [BDQ.NodeId] -> m Reply

-- | What the checks find, over atoms in this order, once each \"some input
-- can\" they rest on has been asked about. An answer can lead to other checks,
-- so they are made again until there is nothing new to ask. There are only so
-- many that can be made, so that ends. Also how many were not settled.
settled :: Monad m => Ask m -> [Int] -> Checks a -> m (a, Int)
settled asking order checks = go 0 (Checking (BDQ.newSatSession order) Set.empty Set.empty)
 where
  go unclear before = do
    let (found, after) = runState checks before
        new = Set.toList (after.ckMet Set.\\ before.ckMet)
    answers <- if null new then pure mempty else asking (BDQ.branchesOf after.ckBdd new) new
    let unclear' = unclear + answers.unsettled
    if null answers.impossible
      then pure (found, unclear')
      else go unclear' after { ckImpossible = after.ckImpossible <> Set.fromList answers.impossible }

mkFinding :: Known -> Text -> Bool -> Text -> Node -> Formula Int -> Maybe SrcPos -> Maybe SrcPos -> Text -> Finding
mkFinding kn kind sign site node e0 writtenAt lookAt message =
  Finding
    { findingKind = kind
    , findingSite = site
    , findingAtoms = [ stripBackticks said | (_, said) <- conditions ]
    , findingMessage = message <> readsThroughConstants
    , findingWrittenAt = writtenAt
    , findingAt = writtenAt <|> lookAt <|> kn.knRuleAt
    , findingCondition = clipText 160 (renderCondition snd e)
    , findingPlace = Nothing
    , findingPart = Nothing
    , findingConstants = readsThroughConstants
    , findingOnce = False
    }
 where
  e = inWords kn.knWords node e0
  -- each once, as it is first written there
  conditions = nubOrdOn fst (varsOf e)
  -- A sentence naming each constant read through inside the reported
  -- condition whose value, read where it stands, is the finding's sign: FALSE
  -- for a finding that something can never hold, TRUE for one that something
  -- always holds. A finding through a constant is often what the drafter
  -- meant, and this lets a reader see that the cause may be the constant.
  readsThroughConstants =
    mconcat
      [ " (it reads through " <> said
          <> (if Set.member v kn.knListed then ", which is the constant " else ", whose meaning is ")
          <> literalText b <> ")"
      | (v, said) <- conditions
      , Just meaning <- [Map.lookup v kn.knDefs]
      , Just b <- [constantMeaning meaning]
      , any (\positive -> (b == positive) == sign) (Map.findWithDefault [] v (polarities e0))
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

-- | The cases a rule chooses between, in order, each its test, the cases
-- within that test and those within its answer; and those within what is left
-- (@OTHERWISE@).
data Cases a = Cases [(a, [Cases a], [Cases a])] [Cases a]
  deriving stock (Functor, Foldable, Traversable)

-- | An expression and all within it.
cosmos :: Expr Resolved -> [Expr Resolved]
cosmos e = e : concatMap cosmos (toListOf (gplate @(Expr Resolved)) e)

chooses :: Expr Resolved -> Bool
chooses = isJust . GR.normaliseGuarded

-- | Where the test of a case is written. That of a @WHEN@ is made up, and is
-- where what it matches is.
testStart :: Expr Resolved -> Maybe SrcPos
testStart test = writtenStart test <|> case test of
  Equals _ _ (App _ option []) -> (.start) <$> rangeOf option
  Equals _ _ (Lit _ option) -> (.start) <$> rangeOf option
  Equals _ _ option -> writtenStart option
  _ -> Nothing

-- | What a rule chooses between, given the rule as written and with its local
-- definitions put in place. A function in it is read by itself, because what it
-- is applied to is not known there. So is each local definition if one could
-- not be put in, because that one may use the others. The names in the cases are
-- told apart first, because a case is read without what it stands under.
casesOf :: Expr Resolved -> Expr Resolved -> State Reading [Cases (Expr Resolved)]
casesOf written body = do
  whole <- tellNamesApart body
  byThemselves <- if null (definitions body) then pure [] else definitions <$> tellNamesApart written
  pure (concatMap reading (whole : byThemselves))
 where
  reading e = concatMap choices (e : [ inner | Lam _ _ inner <- cosmos e ])
  definitions e =
    [ inner
    | locals <- [ ds | Where _ _ ds <- cosmos e ] <> [ ds | LetIn _ ds _ <- cosmos e ]
    , LocalDecide _ (MkDecide _ _ _ inner) <- locals ]
  choices = \case
    Lam {} -> []
    Where _ inner _ -> choices inner
    LetIn _ _ inner -> choices inner
    x | Just rows <- GR.normaliseGuarded x, not (any (GR.hasEffectfulNode . fst) rows.grRows) ->
          [Cases [ (test, choices test, choices b) | (test, b) <- rows.grRows ] (maybe [] choices rows.grOtherwise)]
      | otherwise -> concatMap choices (toListOf (gplate @(Expr Resolved)) x)

-- | The test of a case: where it is written, what it is, and where it gives a
-- value ('whereItAnswers').
data Test = Test
  { tsStart :: Maybe SrcPos
  , tsDrawn :: Drawn
  , tsGives :: Formula Int
  }

-- | The cases no input gets to: none meets the test there, or every one that
-- does was taken by a case before it, or stopped the rule there. An @OTHERWISE@ no input gets to is not
-- one of them: it is how a rule says that its cases are all there are.
--
-- A local definition that is used twice is read twice, and so is a clause that
-- there is more than one way to get to. Its case is never reached only if no
-- use of it gets there, and is then reported once. A case whose place in the
-- text cannot be told may be reached in another copy, so nothing is said of it.
neverReached :: Known -> [Cases Test] -> Checks [Finding]
neverReached kn cases0 = reported . concat <$> traverse (go "body" []) (zip [0 ..] cases0)
 where
  reported met = nubOrdOn (.findingWrittenAt)
    [ f | (Just start, Just f) <- met, start `Set.notMember` reached ]
   where reached = Set.fromList [ start | (Just start, Nothing) <- met ]

  -- where each test met is written, and what is wrong with it there
  go :: Text -> [Formula Int] -> (Int, Cases Test) -> Checks [(Maybe SrcPos, Maybe Finding)]
  go within ctx (n, Cases arms rest) = do
    let site = within <> ".choice[" <> tshow n <> "]"
        failed = [ FNot t.tsDrawn.dBody | (t, _, _) <- arms ]
    each <- for (zip3 [0 :: Int ..] arms (inits [ t | (t, _, _) <- arms ])) \(i, (t, within', inner), earlier) -> do
      let here = site <> ".case[" <> tshow i <> "]"
          before = [ FNot e.tsDrawn.dBody | e <- earlier ]
          start = t.tsStart
          test = t.tsDrawn.dBody
          finding message = [ (start, Just (mkFinding kn "never-reached" False here t.tsDrawn.dNode test start Nothing (message <> ", so this case is never reached"))) | interesting test ]
          meeting e = sat' kn (ctx <> [test, e])
          coming = "every input that " <> (if null ctx then "" else "comes to these cases and ") <> "meets this test"
      inTest <- if null within' then pure [] else do
        asked <- sat' kn (ctx <> before)
        if asked then concat <$> traverse (go (here <> ".test") (ctx <> before)) (zip [0 ..] within') else pure []
      possible <- sat' kn (ctx <> [test])
      free <- if possible then sat' kn (ctx <> before <> [test]) else pure False
      (inTest <>) <$> case (possible, free) of
        (False, _) -> pure (finding ("no input " <> (if null ctx then "" else "that gets here ") <> "meets this test"))
        (_, False) -> do
          stops <- meeting (stoppedIn earlier)
          takes <- if stops then meeting (takenIn earlier) else pure True
          pure $ finding case (stops, takes) of
            (False, _) -> "the cases before it take every input that meets this test"
            (_, True) -> coming <> " is taken by a case before it, or stops the rule first, with an error or a refusal"
            _ -> coming <> " stops the rule first, with an error or a refusal"
        _ -> ((start, Nothing) :) . concat <$> traverse (go here (ctx <> before <> [test])) (zip [0 ..] inner)
    left <- sat' kn (ctx <> failed)
    others <- if left then concat <$> traverse (go (site <> ".otherwise") (ctx <> failed)) (zip [0 ..] rest) else pure []
    pure (concat each <> others)

  -- what becomes of an input at these tests, one after the other: one of them is
  -- met, or one gives no value
  takenIn = foldr (\t rest -> FAnd [t.tsGives, FOr [t.tsDrawn.dBody, rest]]) FFalse
  stoppedIn = foldr (\t rest -> FOr [FNot t.tsGives, FAnd [FNot t.tsDrawn.dBody, rest]]) FFalse

-- | What is wrong with a BOOLEAN rule, and whether it comes to a REFUSE at
-- every input.
--
-- A finding on a part of a local definition that is used twice, or of a guard
-- that what is left to the cases after it depends on too, counts only if the
-- part is needed at none of those places, and is then reported once. So it is
-- with the last clauses of a rule written as clauses: they are read again in
-- each way of getting to them. The places are not only those drawn: a
-- definition can be used inside what is read as one condition too. So each such
-- finding is tried on the rule itself ('tried'), which also tells whether the
-- rule still answers wherever it does now.
analyseBody :: Known -> Maybe (Formula Int) -> Rewritten -> Drawn -> Drawn -> Checks (Bool, [Finding])
analyseBody known answersAt rewritten normal written = do
  -- it may refuse, or raise: then what is found holds where it answers
  fails <- maybe (pure False) (meets <=< hold known . FNot) answersAt
  analyseAnswers known { knMayNotAnswer = known.knMayNotAnswer || fails } answersAt rewritten normal written

-- | 'analyseBody', once it is known whether the rule may not answer.
analyseAnswers :: Known -> Maybe (Formula Int) -> Rewritten -> Drawn -> Drawn -> Checks (Bool, [Finding])
analyseAnswers kn answersAt rewritten normal written = do
    whole <- sat BDQ.heldTrue body
    if not whole
      then pure $ (False,)
        [ mkFinding kn "unsat" False "body" normal.dNode body Nothing (lookFor written.dNode)
            "no input makes this rule TRUE: a requirement nobody can meet"
        ]
      else do
        neverSaid <- neverAnswering
        top <- topTautology
        found <- tried =<< counted =<< walk Normalised normal [] [] "body" body
        -- The limbs the normal form reports dead, for the walk over the rule
        -- as written not to report the same condition again.
        let deadLimbs = [ (f.findingSite, e) | (f, e) <- found, f.findingKind == "dead-branch" ]
        asWritten <- tried =<< counted =<< walk AsWritten written deadLimbs [] "body" written.dBody
        pure (neverSaid, top <> map fst found <> map fst asWritten)
 where
  body = normal.dBody

  counted met0 = do
    let met = map asEach met0
        -- "no input gets to this case" is so only if it is in each copy of it
        asEach = \case
          Wrong (f, e) | f.findingKind == "dead-branch", Just message <- (`Map.lookup` reached) =<< f.findingPart -> Wrong (f { findingMessage = message }, e)
          m -> m
        reached = Map.fromList [ (p, f.findingMessage) | Wrong (f, _) <- met0, Just p <- [f.findingPart], neverTrue `Text.isInfixOf` f.findingMessage ]
        found = nubOrdOn (\(f, _) -> (f.findingKind, maybe (Left f.findingSite) Right f.findingPart)) (nubOrdOn (\(f, _) -> (f.findingKind, maybe (Left f.findingSite) Right f.findingPlace)) [ fe | Wrong fe <- met ])
        needed = Map.fromListWith (flip (<>)) [ (p, [check]) | Needed (Just p) check <- met ]
        holding = Set.fromList [ p | CanHold (Just p) <- met ]
    flip filterM found \(f, _) -> case f.findingPlace of
      Just p | f.findingKind == "unsat" && Set.member p holding -> pure False
             | Just checks <- Map.lookup p needed -> not <$> anyCheck checks
      _ -> pure True

  -- "The rule reads the same without it" is tried on the rule: what the
  -- finding is about is taken out wherever it is used, which leaves the rule
  -- as it was, or the finding does not hold. Where each of the places that use
  -- it can do without it and not all of them, as the c of (a AND c) AND (b AND
  -- c) can where the source has it once, the rule may need it once, and the
  -- finding says so. It does not say that the rule does: that the two differ is
  -- known of the conditions, and not that an input makes them so.
  --
  -- Of a part whose place in the text cannot be told it is not known where else
  -- it is used, so nothing is said of it.
  tried = fmap catMaybes . traverse \(f, e) -> case takenOut f of
    Nothing -> pure (Just (f, e))
    Just Nothing -> pure Nothing
    Just (Just (piece, value)) -> case rewritten piece value of
     Nothing -> pure (Just (f, e))
     Just (each, everywhere) -> do
       goes <- unchanged everywhere
       repeated <- if goes || f.findingKind == "dead-branch" then pure False else allChecks (map unchanged each)
       pure case (goes, repeated) of
         (True, _) -> Just (f, e)
         (_, True) -> Just (f { findingOnce = True, findingMessage = onceOnly <> f.findingConstants }, e)
         _ -> Nothing
  neverTrue = "this case never makes the rule TRUE; the rule reads the same with FALSE as its answer"
  onceOnly = answering kn "any one of the places that use it can do without it, but the rule may still need it once"
  -- for a finding that says a part can go, the part, if its place can be told,
  -- and what it is when it is not there: TRUE beside an AND, FALSE beside an OR
  takenOut f
    | f.findingKind == "dead-branch" = made False
    | f.findingKind == "vacuous-guard", isJust f.findingWrittenAt = made (".and[" `Text.isInfixOf` lastStep f.findingSite)
    | otherwise = Nothing
   where made value = Just (second (value ==) <$> f.findingPart)
  lastStep = ("." <>) . snd . Text.breakOnEnd "."
  -- A condition that the rule did not have before is not known to be anything.
  -- A part can also keep another from being worked out, which would refuse or
  -- raise: then the rule answers at inputs at which it would not without it.
  unchanged = \case
    Nothing -> pure False
    Just new -> allChecks
      ([ not <$> sat BDQ.heldTrue (FAnd [written.dBody, FNot new.rmBody])
       , not <$> sat BDQ.heldTrue (FAnd [FNot written.dBody, new.rmBody]) ]
       <> [ not <$> sat BDQ.heldTrue (FAnd [now, FNot still]) | Just now <- [answersAt], Just still <- [new.rmAnswers] ])

  sat ctx e = hold kn e >>= both ctx >>= meets

  isSeam FImplies {} = True
  isSeam _ = False

  topTautology
    | isSeam body || not (interesting body) = pure []
    | otherwise = do
        holdsSomewhereFalse <- sat BDQ.heldTrue (FNot body)
        pure
          [ mkFinding kn "unreachable-outcome" True "body" normal.dNode body Nothing (lookFor written.dNode)
              (answering kn (if kn.knMayNotAnswer
                then "it is TRUE, never FALSE: its conditions do not affect the answer"
                else "TRUE for every input: its conditions do not affect the answer"))
          | not holdsSomewhereFalse ]

  -- A rule's TRUE is an answer only where it is TRUE whatever is put for the
  -- REFUSEs in it. A rule that can answer neither TRUE nor FALSE is said to
  -- never answer, and that is all: a REFUSE is not modelled, it is one more
  -- opaque condition, so no finding comes of it (REFUSES, option D, accepted by
  -- Meng 2026-12-26).
  neverAnswering
    | Set.null kn.knRefusals = pure False
    | otherwise = do
        let answers e = satisfiable [ lowerFormula (Map.map (given b) kn.knDefs) (given b e) | b <- [True, False] ]
            given b = mapFormula \case
              FVar v | Set.member v kn.knRefusals -> if b then FTrue else FFalse
              x -> x
        answersTrue <- answers body
        answersFalse <- if answersTrue then pure True else answers (FNot body)
        pure (not answersFalse)

  -- One walk over one drawing. Below an unsatisfiable conjunction, a dead limb
  -- or an unsatisfiable scope everything is entailed, so the walk stops there.
  walk
    :: Pass -> Drawn -> [(Text, Formula Int)] -> [Formula Int] -> Text
    -> Formula Int -> Checks [Met]
  walk pass drawn dead ctx0 site0 e0 = do
    held <- traverse (hold kn) ctx0 >>= foldM both BDQ.heldTrue
    go [] held site0 e0
   where
    normalised = pass == Normalised
    starts = if normalised then Map.empty else siteMap (.start) drawn.dNode
    places = siteMap (placeOf normalised) drawn.dNode
    pieces = siteMap nodePart drawn.dNode
    looks = siteMap lookFor drawn.dNode
    nodes = siteMap Just drawn.dNode
    placeAt site = Map.lookup site places
    finding kind sign site e message =
      Wrong ((mkFinding kn kind sign site (Map.findWithDefault drawn.dNode site nodes) e (Map.lookup site starts) (Map.lookup site looks) message)
        { findingPlace = placeAt site, findingPart = Map.lookup site pieces }, e)
    met site fs = if null fs then [Needed (placeAt site) (pure True)] else fs
    -- the parts of what is under a NOT, each needed if some input meets it
    under ctx site e = Needed (placeAt site) (sat ctx e) : case e of
      FNot x -> under ctx (site <> ".not") x
      FAnd xs -> concat [ under ctx (site <> ".and[" <> tshow i <> "]") x | (i, x) <- zip [0 :: Int ..] xs ]
      FOr xs -> concat [ under ctx (site <> ".or[" <> tshow i <> "]") x | (i, x) <- zip [0 :: Int ..] xs ]
      _ -> []
    unsat ctx e = not <$> sat ctx e
    -- A limb that can never hold, or, where nobody wrote it as one, as the
    -- clauses after one that is left, those within it that somebody did.
    deadParts site e
      | Map.member site pieces = do
          -- an input can get there though the rule is not TRUE for it, because of
          -- what is beside the case, so what is beside it is left out of this
          unmet <- traverse (unsat BDQ.heldTrue . FAnd) (toGetTo =<< flip (,) e <$> Map.lookup site nodes)
          pure
            [ (finding "dead-branch" False site e (answering kn case unmet of
                Nothing -> "can never hold here; the rule reads the same without it"
                Just True -> "no input gets to this case; the rule reads the same without it"
                Just False -> neverTrue)) ]
      | otherwise = within e
     where
      within = \case
        FAnd es -> concat <$> sequence [ deadWithin (site <> ".and[" <> tshow i <> "]") x | (i, x) <- zip [0 :: Int ..] es ]
        FOr es -> concat <$> sequence [ deadParts (site <> ".or[" <> tshow i <> "]") x | (i, x) <- zip [0 :: Int ..] es, interesting x ]
        _ -> pure []
    deadWithin site = \case
      e@FAnd {} | Map.notMember site pieces -> deadParts site e
      FOr es -> concat <$> sequence [ deadParts (site <> ".or[" <> tshow i <> "]") x | (i, x) <- zip [0 :: Int ..] es, interesting x ]
      _ -> pure []
    -- what an input has to meet to get to the answer of this row, if it is one
    toGetTo (n, e) = case (n.row, n.skel, e) of
      (Just True, SAnd xs, FAnd es) | (answer, x) : _ <- reverse (zip xs es) -> Just (init es <> fromMaybe [] (toGetTo (answer, x)))
      (Just _, _, _) -> Just [e]
      _ -> Nothing
    -- the findings, where every check holds; the checks are made in order, and
    -- only until one fails
    when' checks fs = (\ok -> if ok then fs else []) <$> allChecks checks

    -- Only CONTINGENT entailment is reported: a condition true on its own
    -- (@y OR NOT y@) is a different defect.
    contingent e = sat BDQ.heldTrue (FNot e)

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
            , hold kn d >>= (`unsat` ei)
            , hold kn (FNot d) >>= (`unsat` FNot ei)
            ]
        | (ds, d) <- dead ]
    seamPart = takeWhile (`elem` ["body", "scope", "requirement"]) . Text.splitOn "."

    go :: [Int] -> BDQ.Held -> Text -> Formula Int -> Checks [Met]
    go nv ctx site = \case
      e@(FAnd es) -> sat ctx e >>= \case
        False -> pure
          [ finding "unsat" False site e "these can never all hold at once here: a double bind"
          | normalised ]
        True -> do
         beside <- traverse (hold kn) es >>= besides ctx
         fmap (CanHold (placeAt site) :) . fmap concat . for (zip3 [0 :: Int ..] es beside) $ \(i, ei, ctx') -> do
          let arm = site <> ".and[" <> tshow i <> "]"
          entailed <- when'
            [ pure (not normalised)
            , pure (Map.member arm starts)
            , not <$> allChecks [pure (underOddNot site), reportedDead nv site ei]
            , pure (interesting ei)
            , contingent ei
            , unsat ctx' (FNot ei)
            ]
            [ finding "vacuous-guard" True arm ei
                (answering kn "already implied by the conditions beside it, so it excludes nothing") ]
          (met arm entailed <>) <$> go nv ctx' arm ei
      FOr es -> do
       -- the context with every other alternative denied, for the rule as written
       denied <- if normalised then pure (ctx <$ es) else traverse (hold kn . FNot) es >>= besides ctx
       fmap concat . for (zip3 [0 :: Int ..] es denied) $ \(i, ei, others) -> do
        let arm = site <> ".or[" <> tshow i <> "]"
        covered <- when'
          [ pure (not normalised)
          , pure (Map.member arm starts)
          , pure (interesting ei)
          , pure (length es > 1)
          , sat ctx ei
          , sat ctx (FNot (FOr es))
          , unsat others ei
          ]
          [ finding "vacuous-guard" False arm ei
              (answering kn "already covered by the alternatives beside it, so it admits nothing new") ]
        isDead <- allChecks [pure (interesting ei), unsat ctx ei]
        ((if isDead then covered else met arm covered) <>) <$>
          if isDead
            then if normalised then deadParts arm ei else pure []
            else go nv ctx arm ei
      FImplies scope req -> sat ctx scope >>= \case
        False -> pure
          [ finding "vacuous-guard" False (site <> ".scope") scope
              (answering kn "the scope can never hold, so the rule reaches nobody (TRUE only vacuously)")
          | normalised ]
        True -> do
          inside <- hold kn scope >>= both ctx
          breach <- when'
            [ pure normalised
            , pure (interesting req)
            , unsat inside req
            ]
            [ finding "unreachable-outcome" False site (FAnd [scope, req])
                (answering kn "nobody in scope can meet the requirement: everyone it reaches is in breach") ]
          implied <- when'
            [ pure normalised
            , pure (interesting req)
            , contingent req
            , unsat inside (FNot req)
            ]
            [ finding "unreachable-outcome" True site (FImplies scope req)
                (answering kn "the scope already implies the requirement, so the requirement adds nothing") ]
          inScope <- go nv ctx (site <> ".scope") scope
          inRequirement <- go nv inside (site <> ".requirement") req
          pure (concat [breach, implied, inScope, inRequirement])
      -- Under a negation the polarity flips, and "dead branch" would come to
      -- mean its own opposite, so the normal form's walk stops. A redundant
      -- condition is looked for under it, in the same context.
      FNot e
        | normalised -> pure (under ctx (site <> ".not") e)
        | otherwise -> go (nubOrd (varsOf e)) ctx (site <> ".not") e
      FVar _ -> pure []
      FTrue -> pure []
      FFalse -> pure []

-- | A finding that says a condition adds nothing reads the rule as if deleting
-- it left what the rule answers as it was. A rule that may refuse can refuse
-- for some inputs and answer for others, and deleting a condition can change
-- which, so for such a rule the finding holds where the rule answers: it says
-- so. That covers two findings more, which say what the rule evaluates to and
-- which a refusal makes false (REFUSES, option D, accepted by Meng 2026-12-26,
-- condition 2; which seven findings, decided by Claude, pending Meng's review).
-- So it is with a rule that may stop with an error, as one that divides by an
-- input does where that is 0.
answering :: Known -> Text -> Text
answering kn msg
  | kn.knMayNotAnswer = "where the rule answers, " <> msg
  | otherwise = msg

-- | Every check holds: made in order, and only until one fails.
allChecks :: Monad m => [m Bool] -> m Bool
allChecks = foldr (\c rest -> c >>= \ok -> if ok then rest else pure False) (pure True)

-- | Some check holds: made in order, and only until one does.
anyCheck :: Monad m => [m Bool] -> m Bool
anyCheck = foldr (\c rest -> c >>= \ok -> if ok then pure True else rest) (pure False)

-- | A condition in L4's own connectives, each atom by its label.
renderCondition :: (v -> Text) -> Formula v -> Text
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

verifyJson :: Text -> VerifyReport -> Aeson.Value
verifyJson file vr =
  Aeson.object
    [ "file" .= file
    , "ok" .= (total == 0 && null vr.leftOut && not (mayRefuseFails vr))
    , "failOnMayRefuse" .= vr.config.failOnMayRefuse
    , "leftOut" .= leftOutJson vr.leftOut
    , "coalesceAtoms" .= vr.config.coalesceAtoms
    , "conditionsCompared" .= vr.compared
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
          , "mayRefuse" .= length [ () | r <- reports, not (null r.drRefusals) ]
          , "placeholders" .= length [ () | r <- reports, not (null r.drPlaceholders) ]
          , "constants" .= length [ () | a <- analysed, isJust a.anConstant ]
          ]
    ]
 where
  reports = vr.decisionReports
  total = findingCount vr
  nested = vr.nestedNotVisited
  analysed = [ a | r <- reports, Right a <- [r.drResult] ]

-- | The kind of a finding, as the text report names it.
kindWord :: Finding -> Text
kindWord f = case f.findingKind of
  "unsat" -> "unsat"
  "dead-branch" -> "dead branch"
  "vacuous-guard"
    | ".scope" `Text.isSuffixOf` f.findingSite -> "vacuous"
    | f.findingOnce -> "repeated"
    | otherwise -> "redundant"
  "unreachable-outcome" -> "unreachable"
  "never-reached" -> "never reached"
  other -> other

verifyText :: Style -> Text -> VerifyReport -> Text
verifyText style file vr =
  Text.unlines $
    [ line | vr.config.surface.heading, line <- [ bold style "l4 verify" <> "  " <> file, "" ] ]
      <> map ("  " <>) (leftOutLines style vr.leftOut)
      <> [ "" | not (null vr.leftOut) ]
      <> intercalate [""] (map decisionLines withFindings)
      <> [ "" | not (null withFindings) ]
      <> [ "  " <> summary ]
      <> map (("  " <>) . dim style) notes
 where
  reports = vr.decisionReports
  total = findingCount vr
  nested = vr.nestedNotVisited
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
    "never-reached" -> yellow style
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
        <> " not return BOOLEAN and ha" <> (if length nonBoolean == 1 then "s" else "ve") <> " no cases" | not (null nonBoolean) ]
      <> [ countOf contracts "contract" <> " among them: " <> vr.config.surface.contractsReader
             <> " lists what each #TRACE of a contract leaves owed" | contracts > 0 ]
      <> [ "skipped " <> r.drName <> ": " <> why | r <- reports, Left (Refused why) <- [r.drResult] ]
      <> [ "constant, not checked: " <> Text.intercalate ", " [ r.drName <> " (" <> literalText b <> ")" | (r, b) <- constants ]
         | not (null constants) ]
      <> [ "not read through in " <> r.drName <> ": " <> why | r <- reports, why <- r.drUnfolding.leftOpaque ]
      <> [ countOf nested "decision" <> " nested in a WHERE " <> (if nested == 1 then "was" else "were")
             <> " not checked on " <> (if nested == 1 then "its" else "their") <> " own" | nested > 0 ]
      <> [ vr.config.surface.option "no-coalesce-atoms" <> ": every occurrence of a condition is its own atom, so only findings that need none repeated are shown"
         | not vr.config.coalesceAtoms ]
      <> [ r.drName <> (if either (const False) (.anSilent) r.drResult then " never answers, it always REFUSEs: " else " may REFUSE: ") <> Text.intercalate "; " (map oneLine r.drRefusals) | r <- reports, not (null r.drRefusals) ]
      <> [ r.drName <> " reaches a rule not yet written (TBD): " <> Text.intercalate "; " (map oneLine r.drPlaceholders) | r <- reports, not (null r.drPlaceholders) ]
      <> [ vr.config.surface.option "fail-on-may-refuse" <> " is set, so the run fails." | mayRefuseFails vr ]
      <> [ "z3 could not say of " <> countOf r.drUnsettled "combination" <> " of conditions in " <> r.drName <> " whether an input meets it, so a finding can be missed (try " <> vr.config.surface.option "effort" <> " " <> tshow (10 * vr.config.effort) <> ")" | r <- reports, r.drUnsettled > 0 ]
      <> [ countOf r.drAlone "condition" <> " in " <> r.drName <> " read" <> (if r.drAlone == 1 then "s" else "") <> " the record or the clock, or use" <> (if r.drAlone == 1 then "s" else "")
             <> " something that is not followed, so " <> (if r.drAlone == 1 then "it" else "each") <> " is taken by itself wherever it stands"
         | vr.config.coalesceAtoms, r <- reports, r.drAlone > 0 ]
      <> [ (if vr.compared then "" else
              "each condition stands alone here, so that two about one number can exclude each other is not seen" <> (if vr.config.coalesceAtoms then " (install z3, or set Z3_EXE)" else "") <> "; ")
            <> "no findings is not a proof" <> maybe "" (\h -> " (" <> h <> ")") vr.config.surface.helpHint ]
  nonBoolean = [ isContract | r <- reports, Left (NoConditions isContract) <- [r.drResult] ]
  contracts = length (filter id nonBoolean)
  constants = [ (r, b) | r <- reports, Right a <- [r.drResult], Just b <- [a.anConstant] ]

-- | Strip the backticks L4 uses to quote identifiers containing spaces.
stripBackticks :: Text -> Text
stripBackticks t = fromMaybe t (Text.stripPrefix "`" t >>= Text.stripSuffix "`")

tshow :: Show a => a -> Text
tshow = Text.pack . show
