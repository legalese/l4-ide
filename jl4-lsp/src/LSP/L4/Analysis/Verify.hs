-- | Drafting-consistency analysis over the boolean skeleton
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
-- == A rule that may refuse
--
-- A refusal is not a value this analysis models: a @REFUSE@ is one more opaque
-- atom. So a rule that can only refuse or be FALSE has no finding, and a report
-- that said no more would list it as one with nothing wrong with it. A rule
-- that may refuse ('L4.Refusal.refusalReasonsApart': a @REFUSE@ is written in
-- it, in a local definition of it, or in a rule it calls, in this file or any
-- file it imports) is therefore analysed exactly as any other, and
-- /marked/: the report names each reason it may refuse with, and says its
-- silence holds "where it answers". A rule that is not analysed and may
-- refuse is marked as well, and keeps the reason it was not analysed. The
-- prelude's @TBD@ is set apart: a rule whose only refusal in reach is @TBD@ is
-- not marked, and every decision that reaches @TBD@ is warned of instead.
-- 'failOnMayRefuse' makes a marked rule fail the run, as a finding does.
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
  , mayRefuseCount
  , verifyFails
  , verifyJson
  , verifyText
  ) where

import Base
import qualified Base.Text as Text
import Control.Applicative ((<|>))
import qualified Data.Aeson as Aeson
import Data.Aeson ((.=))
import qualified Data.Map.Strict as Map
import qualified Data.Set as Set

import qualified LSP.L4.Rules as Rules

import L4.Analysis.Skeleton
import qualified L4.Decision.BooleanDecisionQuery as BDQ
import L4.Parser.SrcSpan (SrcPos (..), SrcRange (..))
import L4.Print (prettyLayout)
import L4.Refusal (Refusals (..), placeholderDefinitions, refusalReasonsApart)
import L4.Syntax
import qualified L4.Transform as Transform
import qualified L4.TypeCheck as TC
import qualified L4.Viz.GuardedRows as GR
import L4.Annotation (Anno_ (..), getAnno, rangeOf)

import LSP.L4.Analysis.Report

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
  , failOnMayRefuse :: Bool
    -- ^ whether a rule that may refuse fails the run, as a finding does; by
    -- default it does not
  , surface       :: Surface
  }

defaultVerifyConfig :: Surface -> VerifyConfig
defaultVerifyConfig s = VerifyConfig
  { decisions = []
  , coalesceAtoms = True
  , maxNodes = 4096
  , failOnMayRefuse = False
  , surface = s
  }

-- | One run: a report per decision, and the decisions nested in a @WHERE@
-- that were not visited.
data VerifyReport = VerifyReport
  { config           :: VerifyConfig
  , decisionReports  :: [DecisionReport]
  , nestedNotVisited :: Int
  }

-- | Check the module's decisions. The source is the text that was checked,
-- for conditions to be quoted in their author's words.
verifyModule :: VerifyConfig -> Maybe Text -> Rules.TypeCheckResult -> VerifyReport
verifyModule cfg source tc =
  VerifyReport
    { config = cfg
    , decisionReports = analyseModule cfg source tc
    , nestedNotVisited = nestedNotVisited tc
    }

-- | The names the configuration asks for that name no decision of the module.
unknownDecisions :: VerifyConfig -> Rules.TypeCheckResult -> [Text]
unknownDecisions cfg tc =
  [ n | n <- cfg.decisions, not (any (\k -> n == k || n == stripBackticks k) known) ]
 where
  known = map decideName (topLevelDecides tc)

findingCount :: VerifyReport -> Int
findingCount vr = length (concatMap reportFindings vr.decisionReports)

-- | How many decisions may refuse ('drMayRefuse'), whether or not they were
-- analysed: the switch is about whether a rule may refuse, which is read off
-- what is written, and not about whether this command could analyse it.
mayRefuseCount :: VerifyReport -> Int
mayRefuseCount vr = length [() | r <- vr.decisionReports, not (null r.drMayRefuse)]

-- | How many decisions reach a placeholder ('drPlaceholders'), whatever became
-- of them.
placeholderCount :: [DecisionReport] -> Int
placeholderCount reports = length [() | r <- reports, not (null r.drPlaceholders)]

-- | Whether the run fails: a finding fails it, and so does a rule that may
-- refuse where 'failOnMayRefuse' is set.
verifyFails :: VerifyReport -> Bool
verifyFails vr = findingCount vr > 0 || (vr.config.failOnMayRefuse && mayRefuseCount vr > 0)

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
  , drMayRefuse :: [Text]
    -- ^ The reasons the decision may refuse with, in alphabetical order: the
    -- messages of the @REFUSE@s that evaluating it may reach
    -- ('refusalReasonsApart'), the prelude's @TBD@ excluded. Non-empty marks
    -- the decision as one that MAY REFUSE. An analysed one is analysed as any
    -- other, and never reported clean. One that was not analysed keeps the
    -- reason it was not, and carries the mark as well, so that the switch that
    -- fails on a rule that may refuse is not turned off by the rule growing
    -- past @--max-nodes@ or not returning a boolean.
  , drPlaceholders :: [Text]
    -- ^ The reasons of the placeholders the decision reaches, which are set
    -- apart from its refusals: the prelude's @TBD@ ('placeholderDefinitions').
    -- Whatever became of the decision, analysed or not, it carries the warning.
    -- Empty for nearly every decision.
  }

-- | Why a decision was not analysed. Never silently dropped: a decision this
-- command cannot read is a hole in what a clean run means.
data Skip
  = NotBoolean Bool
    -- ^ and whether it is a contract: a rule that returns DEONTIC
  | Refused Text

skipText :: Skip -> Text
skipText = \case
  NotBoolean _ -> "it does not return a BOOLEAN"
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
        ]
          <> mayRefuseFields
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
        ]
          <> ["constant" .= literalText b | Just b <- [a.anConstant]]
          <> mayRefuseFields
          <> placeholdersField
   where
    -- Present only on a decision that may refuse, with the reasons it may
    -- refuse with, so that a reader testing the field for truth is not told
    -- that a decision that cannot refuse may.
    mayRefuseFields = concat [["mayRefuse" .= True, "refusals" .= d.drMayRefuse] | not (null d.drMayRefuse)]
    -- Present only on a decision that reaches a placeholder, and a list of its
    -- reasons, as "refusals" is on one that may refuse.
    placeholdersField = ["placeholders" .= d.drPlaceholders | not (null d.drPlaceholders)]

reportFindings :: DecisionReport -> [Finding]
reportFindings d = either (const []) (.anFindings) d.drResult

----------------------------------------------------------------------------
-- Analysis, per module
----------------------------------------------------------------------------

analyseModule :: VerifyConfig -> Maybe Text -> Rules.TypeCheckResult -> [DecisionReport]
analyseModule cfg source tc =
  [ analyseDecide cfg source tc callees (refusalsOf decide) decide
  | decide <- topLevelDecides tc
  , wanted (decideName decide)
  ]
 where
  callees = unfoldableRules tc
  -- Whether a decision may refuse is read off what is written in it and in
  -- what it calls, in this file or any module it imports, directly or not
  -- ('refusalReasonsApart' is given every module reached, as its Haddock asks).
  -- The prelude's TBD is set apart. Applied once, it builds its map of the
  -- definitions once for the whole file.
  mods = tc.module' : map (.module') (Rules.transitiveDependencies tc)
  refusalsOf = refusalReasonsApart (placeholderDefinitions libraryFile mods) mods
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
decideName (MkDecide _ _ (MkAppForm _ n _ _) _) = prettyLayout (getOriginal n)

decideAt :: Decide Resolved -> Maybe SrcPos
decideAt (MkDecide _ _ (MkAppForm ann _ _ _) _) = (.start) <$> rangeOf ann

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

-- | The library file a module is, where no other file can take its place: the
-- copy compiled into the binary (@jl4-embedded:/prelude.l4@), or a file in a
-- checkout's @jl4-core/libraries@ (where @JL4_LIBRARY_PATH@ points in CI). Not
-- @project:/prelude.l4@: the editor resolves that name to the user's own file
-- first. A copy of the libraries that @JL4_LIBRARY_PATH@ names elsewhere, or
-- the data directory's, is none, so a @TBD@ in it is an ordinary refusal.
libraryFile :: NormalizedUri -> Maybe Text
libraryFile u =
  Text.stripPrefix "jl4-embedded:/" t <|> case Text.breakOnEnd marker t of
    (before, file) | not (Text.null before) -> Just file
    _ -> Nothing
 where
  t = (fromNormalizedUri u).getUri
  marker = "/jl4-core/libraries/"

-- | Analyse one decision. 'Refusals' says what it may refuse with, and is read
-- lazily. A decision that may refuse is analysed exactly as one that cannot,
-- and its findings are reported; it is marked ('drMayRefuse'), because a
-- refusal is not a value this analysis models, so that "no findings" of such a
-- rule would read as a clean bill. A decision that is not analysed keeps the
-- reason it was not, and is marked as well. What a decision reaches of the
-- placeholders that are set apart is no refusal here: it goes on the report of
-- every decision that reaches one ('drPlaceholders').
--
-- Most findings are read off the normal form, whose conditions need not
-- exist in the source; a redundant condition is read off the rule as written
-- ('Written'). Local bindings are put in first. A call to another BOOLEAN
-- rule is one atom, but not an opaque one: 'callMeanings' works out what it
-- means, and every satisfiability check uses that meaning.
analyseDecide
  :: VerifyConfig -> Maybe Text -> Rules.TypeCheckResult -> Callees -> Refusals -> Decide Resolved -> DecisionReport
analyseDecide cfg source tc callees refusals decide@(MkDecide _ _ _ body0)
  | not (returnsBoolean tc body0) = skipped (NotBoolean (returnType tc body0 == Just TC.contractUnique))
  | otherwise = case Transform.inlineLocalBindingsForDrawing body0 of
      Nothing ->
        skipped (Refused "it is written as clauses too long to read through")
      Just body
        -- counted before the skeleton is drawn, which would build all of it
        | not (normalFormWithin cfg.maxNodes body) -> tooBig
        | Transform.writtenAsClauses decide
        , SAtom _ a <- normalised.skel
        , Consider leafAnn _ _ <- a.expr
        , Just PmConsider {} <- view annPmSynthetic leafAnn ->
            skipped (Refused notBrokenDown)
        | nodes > cfg.maxNodes -> tooBig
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
              , drMayRefuse = mayRefuse
              , drPlaceholders = placeholders
              }
       where
        tooBig = skipped (Refused ("its normal form has more than " <> tshow cfg.maxNodes
                                   <> " nodes (" <> cfg.surface.option "max-nodes" <> "); it grows exponentially with the width of an OR of ANDs"))
        normalised = normal body
        nodes = nodeCount cfg.maxNodes normalised
        occurrences = atomsOf normalised
        space0 = emptySpace cfg.coalesceAtoms
        (bodyExpr, space1) = toBool space0 normalised
        order = spaceOrder space1
        meanings
          | cfg.coalesceAtoms = callMeanings cfg callees name space1
          | otherwise = noMeanings space1
        space2 = meanings.cmSpace
        writtenNode = skeletonOf (SkelOptions False (name <> "/written")) body
        (writtenExpr, space3) = toBool space2 writtenNode
        written = Written writtenExpr (siteStarts writtenNode)
        analysisOrder = spaceOrder space3
        labels = spaceLabels source space3
        positions = spacePositions space3
        findings =
          analyseBody (not (null mayRefuse)) labels positions analysisOrder meanings.cmDefs meanings.cmListed
            (decideAt decide) bodyExpr written
 where
  name = decideName decide
  mayRefuse = Set.toList refusals.reasons
  placeholders = Set.toList refusals.apart
  constant = GR.literalBool body0
  normal = skeletonOf (SkelOptions True (name <> "/normal"))
  skipped why = DecisionReport name (decideAt decide) (Left why) noUnfolding mayRefuse placeholders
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

callMeanings :: VerifyConfig -> Callees -> Text -> Space -> CallMeanings
callMeanings cfg callees name sp0 =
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
       in if nodeCount cfg.maxNodes node > cfg.maxNodes
            then Left ("its meaning has more than " <> tshow cfg.maxNodes <> " nodes (" <> cfg.surface.option "max-nodes" <> ")")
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

-- | The findings of one rule. Whether it may refuse changes the wording of the
-- seven findings that say something of what the rule answers ('answering'), and
-- nothing else.
analyseBody
  :: Bool -> Map Int Text -> Map Int SrcPos -> [Int] -> Map Int (Formula Int) -> Set Int
  -> Maybe SrcPos -> Formula Int -> Written -> [Finding]
analyseBody mayRefuse labels positions order defs listed ruleAt body written =
  evalState analysis (BDQ.newSatSession order)
 where
  -- A finding that says a condition adds nothing says it of a rule that always
  -- answers: it reads the rule as if deleting the condition left what it
  -- answers as it was. A rule that may refuse can refuse for some inputs and
  -- answer for others, and deleting a condition can change which, so for such
  -- a rule the finding holds where the rule answers. This covers "excludes
  -- nothing", "admits nothing new", "reads the same without it", "adds
  -- nothing" and "do not affect the answer", and two findings more that say
  -- what the rule evaluates to and which a refusal makes false: a scope
  -- nobody is in ("TRUE only vacuously") and a rule whose every case is in
  -- breach. A finding that no input makes the rule TRUE, or that conditions
  -- cannot all hold at once, holds of a rule that refuses as much as of one
  -- that does not, and keeps its wording.
  answering :: Text -> Text
  answering msg
    | mayRefuse = "where the rule answers, " <> msg
    | otherwise = msg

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
              (answering "TRUE for every input: its conditions do not affect the answer")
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
                (answering "already implied by the conditions beside it, so it excludes nothing") ]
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
              (answering "already covered by the alternatives beside it, so it admits nothing new") ]
        isDead <- allChecks [pure (interesting ei), unsat ctx ei]
        (covered <>) <$>
          if isDead
            then pure
              [ finding "dead-branch" False arm ei
                  (answering "can never hold here; the rule reads the same without it")
              | normalised ]
            else go nv ctx arm ei
      FImplies scope req -> sat ctx scope >>= \case
        False -> pure
          [ finding "vacuous-guard" False (site <> ".scope") scope
              (answering "the scope can never hold, so the rule reaches nobody (TRUE only vacuously)")
          | normalised ]
        True -> do
          breach <- when'
            [ pure normalised
            , pure (interesting req)
            , unsat (ctx <> [scope]) req
            ]
            [ finding "unreachable-outcome" False site (FAnd [scope, req])
                (answering "nobody in scope can meet the requirement: everyone it reaches is in breach") ]
          implied <- when'
            [ pure normalised
            , pure (interesting req)
            , contingent req
            , unsat (ctx <> [scope]) (FNot req)
            ]
            [ finding "unreachable-outcome" True site (FImplies scope req)
                (answering "the scope already implies the requirement, so the requirement adds nothing") ]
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

verifyJson :: Text -> VerifyReport -> Aeson.Value
verifyJson file vr =
  Aeson.object
    [ "file" .= file
    , "ok" .= not (verifyFails vr)
    , "coalesceAtoms" .= vr.config.coalesceAtoms
    , "failOnMayRefuse" .= vr.config.failOnMayRefuse
    , "decisions" .= reports
    , "summary"
        .= Aeson.object
          [ "decisions" .= length reports
          , "analysed" .= length analysed
          , "skipped" .= (length reports - length analysed)
          , "findings" .= total
          , -- Decisions that may refuse, analysed or not: marked, with the
            -- reasons they may refuse with, and never reported clean. Not a
            -- finding, and so not counted in "findings".
            "mayRefuse" .= mayRefuseCount vr
          , -- Decisions that reach a placeholder: the prelude's TBD.
            "placeholders" .= placeholderCount reports
          , "byKind" .= Map.fromListWith (+) [ (f.findingKind, 1 :: Int) | f <- concatMap reportFindings reports ]
          , "mergedAtomOccurrences" .= sum [ a.anAtoms - a.anAtomClasses | a <- analysed ]
          , "callsReadThrough" .= sum [ r.drUnfolding.readThrough | r <- reports ]
          , "callsLeftOpaque" .= sum [ length r.drUnfolding.leftOpaque | r <- reports ]
          , "nestedNotVisited" .= nested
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
    | otherwise -> "redundant"
  "unreachable-outcome" -> "unreachable"
  other -> other

verifyText :: Style -> Text -> VerifyReport -> Text
verifyText style file vr =
  Text.unlines $
    [ line | vr.config.surface.heading, line <- [ bold style "l4 verify" <> "  " <> file, "" ] ]
      <> intercalate [""] (map decisionLines withBlock)
      <> [ "" | not (null withBlock) ]
      <> [ "  " <> summary ]
      <> map (("  " <>) . dim style) notes
 where
  reports = vr.decisionReports
  total = findingCount vr
  nested = vr.nestedNotVisited
  analysed = [ a | r <- reports, Right a <- [r.drResult] ]
  -- the decisions that get a block of their own: one with a finding, one that
  -- may refuse, one that reaches a placeholder
  withFindings = [ (r, fs) | r <- reports, let fs = reportFindings r, not (null fs) ]
  withBlock =
    [ (r, fs)
    | r <- reports
    , let fs = reportFindings r
    , not (null fs) || not (null r.drMayRefuse) || not (null r.drPlaceholders)
    ]
  mayRefuse = mayRefuseCount vr
  placeholders = placeholderCount reports
  kindWidth = maximum (0 : [ Text.length (kindWord f) | (_, fs) <- withBlock, f <- fs ])
  locWidth = maximum (0 : [ Text.length (showPos f.findingAt) | (_, fs) <- withBlock, f <- fs ])
  indent = Text.replicate (4 + kindWidth + 2 + locWidth + 2) " "

  -- A decision's block: its line, the reasons it may refuse with, its
  -- findings, and a warning for each placeholder it reaches, whatever became of
  -- it. A decision that may refuse is marked, and never listed as clean: its
  -- silence is silence "where it answers".
  decisionLines (r, fs) =
    ("  " <> bold style r.drName <> headLine r fs)
      : [ "    may refuse with: " <> shownAsLiteral why | why <- r.drMayRefuse ]
      <> concatMap findingLines fs
      <> [ "    warning: reaches a placeholder (TBD), which refuses with " <> shownAsLiteral why
         | why <- r.drPlaceholders ]
  headLine r fs
    | null r.drMayRefuse = dim style ("  " <> headline r fs)
    | otherwise = "  " <> yellow style "MAY REFUSE" <> dim style ("; " <> headline r fs)
  headline r fs = case r.drResult of
    Left _ -> "not analysed"
    Right _
      | not (null fs) -> countOf (length fs) "finding"
      | null r.drMayRefuse -> "no findings"
      | otherwise -> "no findings where it answers"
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
             then
               -- never "clean" while a rule that may refuse is in the report
               if mayRefuse == 0 then green style "no findings" else yellow style "no findings where it answers"
             else red style (countOf total "finding") <> " in " <> countOf (length withFindings) "decision" )
  notes =
    [ countOf mayRefuse "decision" <> " may refuse: "
        <> (if mayRefuse == 1 then "it is marked above with its reasons, and is not reported as clean." else "each is marked above with its reasons, and none is reported as clean.")
        <> (if vr.config.failOnMayRefuse then " " <> vr.config.surface.option "fail-on-may-refuse" <> " is set, so the run fails." else "")
    | mayRefuse > 0 ]
      <> [ "TBD, the placeholder for a rule not yet written, is reached by " <> countOf placeholders "decision"
             <> " above; each is named there." | placeholders > 0 ]
      <> [ "skipped " <> countOf (length nonBoolean) "decision" <> " that do" <> (if length nonBoolean == 1 then "es" else "")
        <> " not return BOOLEAN" | not (null nonBoolean) ]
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
      <> [ "a propositional check: conditions are opaque atoms, so silence is not a proof" <> maybe "" (\h -> " (" <> h <> ")") vr.config.surface.helpHint ]
  nonBoolean = [ isContract | r <- reports, Left (NotBoolean isContract) <- [r.drResult] ]
  contracts = length (filter id nonBoolean)
  constants = [ (r, b) | r <- reports, Right a <- [r.drResult], Just b <- [a.anConstant] ]

-- | A refusal message shown the way a string literal is written, so that a quote
-- or a line break in it cannot run into the sentence round it.
shownAsLiteral :: Text -> Text
shownAsLiteral r = "\"" <> Text.concatMap escape r <> "\""
 where
  escape = \case
    '"' -> "\\\""
    '\\' -> "\\\\"
    '\n' -> "\\n"
    '\r' -> "\\r"
    '\t' -> "\\t"
    c -> Text.singleton c

-- | Strip the backticks L4 uses to quote identifiers containing spaces.
stripBackticks :: Text -> Text
stripBackticks t = fromMaybe t (Text.stripPrefix "`" t >>= Text.stripSuffix "`")

tshow :: Show a => a -> Text
tshow = Text.pack . show
