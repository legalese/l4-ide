-- | Lower an 'L4.StateGraph.StateGraph' to the BPMN IR, with layout.
--
-- == The shape of the mapping
--
-- The load-bearing observation is that __a transition is the task, and the
-- states are its endpoints__. A state in the extracted automaton is a moment
-- between obligations, not a thing anyone does; the obligation is the edge. So
-- an ordinary intermediate state contributes no BPMN element at all — it is
-- just the point where one task's outgoing flow meets the next task.
--
-- Concretely, for each state:
--
-- * 'L4.StateGraph.InitialState' contributes a @\<startEvent\>@;
-- * a junction ('L4.StateGraph.AllOf' \/ 'L4.StateGraph.OneOf') contributes a
--   diverging @\<parallelGateway\>@ or @\<exclusiveGateway\>@;
-- * its @HENCE@ transition contributes a @\<task\>@ and that task's normal
--   outgoing @\<sequenceFlow\>@;
-- * its @LEST@ transition contributes an /interrupting/ @\<boundaryEvent\>@ on
--   that task, plus the flow out of it — which is the one line of the mapping
--   table that is genuinely satisfying, because \"if the obligation is not
--   discharged, go here instead\" is exactly what boundary events are for;
-- * 'L4.StateGraph.TerminalFulfilled' contributes a plain @\<endEvent\>@ and
--   'L4.StateGraph.TerminalBreach' one carrying an @\<errorEventDefinition\>@.
--
-- Those elements form a small chain per state (start → gateway → task → end,
-- taking only the parts that exist), wired together internally; everything else
-- is a flow from one state's chain to another's.
--
-- == Where we refuse to guess
--
-- Three places, all reported rather than silent:
--
-- 1. A deadline that is not an ISO 8601 duration and has no unit we can read
--    becomes a /conditional/ boundary event carrying the raw text, never a
--    timer carrying a duration we made up (@P-DEADLINE@). A bare number is
--    read as days only because 'AssumeDays' says so, and says so out loud
--    (@P-DEADLINE-UNIT@).
-- 2. An @RAND@ gets a converging @\<parallelGateway\>@ only when every branch
--    is /proved/ to deliver exactly one token, unconditionally. Reachability is
--    not that proof and asserting it is how this exporter used to emit
--    deadlocks; see 'addJoin'. Where the proof fails we leave the branches
--    unjoined and say so (@P-NOJOIN@).
--
--    Whether that costs the reader anything depends on the graph, so the note
--    does not pretend otherwise. Where no branch can breach, a BPMN instance
--    does end only once every token is consumed, so \"all of\" still holds
--    implicitly. Where one can, it does not: @BREACH@ is an error end event,
--    and an uncaught top-level error terminates the instance rather than
--    consuming one token and waiting for the siblings. @P-NOJOIN@ says which
--    case applies.
-- 3. A prohibition is not an activity. It is still drawn as a task, because
--    BPMN has no other shape for it, and the loss is reported as @F1@ at
--    'Blocking' severity. Its /deadline/, by contrast, is drawn faithfully:
--    BPMN's interrupting boundary event is exactly the race @SHANT@ needs,
--    provided the two arms are wired the way the L4 runtime resolves them and
--    not the way they look. See 'raceArms'.
-- 4. Three shapes the 'L4.StateGraph' types permit and today's extractor never
--    produces — several @HENCE@ arms from one state (@P-MULTI-HENCE@), a
--    junction that is also an obligation (@P-JUNCTION-OBLIGATION@), and a cycle
--    (@P-CYCLE@) — are detected and reported without being drawn, because
--    there is no honest shape to draw instead. See 'multiHenceFindings'.
module L4.Bpmn.Lower
  ( stateGraphToBpmn
  , bpmnDefaultNotes
  ) where

import Base
import qualified Base.Text as Text
import Control.Applicative ((<|>))
import Data.Char (isAlpha, isAlphaNum, isAscii, isDigit)
import qualified Data.Map.Strict as Map
import qualified Data.Set as Set

import L4.Bpmn.IR
import L4.Interchange.Fidelity
import L4.Interchange.Typically
  ( DefaultKind (..), DefaultSite (..), classifyDefault, decideDefaultSites, describeDefault
  , describeSite )
import L4.StateGraph
import L4.Syntax
  ( AppForm (..), Decide (..), DeonticModal (..), Module (..), Resolved, Section (..)
  , TopDecl (..), getUnique )

--------------------------------------------------------------------------------
-- Entry point
--------------------------------------------------------------------------------

-- | Lower a state graph to a BPMN 2.0 process, its diagram, and its fidelity
-- report. Pure and deterministic: every identifier is derived from state and
-- transition ids, so the same graph always yields byte-identical XML.
stateGraphToBpmn :: BpmnOptions -> StateGraph -> BpmnExport
stateGraphToBpmn opts sg =
  BpmnExport
    { bxDefinitionsId = "Definitions_" <> slug
    , bxCollaboration = collab
    , bxProcess =
        BpmnProcess
          { procId = processId
          , procName = sg.sgName
          , procLanes = lanes
          , procNodes = allNodes
          , procFlows = allFlows
          }
    , bxDiagram = diagram
    , bxHasError = any isErrorEnd allNodes
    , bxHasEscalation = any isEscalationEnd allNodes
    , bxFidelity = foldl' (flip addNote) (emptyReport "BPMN 2.0") findings
    }
 where
  slug = ncName sg.sgName
  processId = "Process_" <> slug

  ------------------------------------------------------------------
  -- Indexes over the source graph
  ------------------------------------------------------------------

  outs :: Map StateId [Transition]
  outs =
    Map.fromListWith
      (flip (<>))
      [(t.transFrom, [t]) | t <- sg.sgTransitions]

  outOf :: StateId -> [Transition]
  outOf sid = Map.findWithDefault [] sid outs

  pickType :: TransitionType -> StateId -> Maybe Transition
  pickType ty sid = listToMaybe [t | t <- outOf sid, t.transType == ty]

  henceOf, lestOf :: StateId -> Maybe Transition
  henceOf = pickType HenceTransition
  lestOf = pickType LestTransition

  defaultsOf :: StateId -> [Transition]
  defaultsOf sid = [t | t <- outOf sid, t.transType == DefaultTransition]

  succsOf :: Map StateId [StateId]
  succsOf = Map.map (map (.transTo)) outs

  ------------------------------------------------------------------
  -- Pass 1: one chain of nodes per state
  ------------------------------------------------------------------

  chains :: [(StateId, StateChain)]
  chains = [(s.stateId, chainFor s) | s <- sg.sgStates]

  chainOf :: StateId -> Maybe StateChain
  chainOf sid = lookup sid chains

  chainFor :: ContractState -> StateChain
  chainFor s =
    StateChain
      { scNodes = nodes
      , scBoundary = boundary
      , scFindings =
          taskFindings
            <> quantifierFindings
            <> branchGuardFindings
            <> boundaryFindings
            <> undrawnDeadlineFindings
            <> danglingFindings
      }
   where
    sid = s.stateId
    tag = Text.pack (show sid)
    obligation = henceOf sid <|> lestOf sid

    startNodes =
      [ FlowNode
        { nodeId = "Start_" <> tag
        , nodeName = ""
        , nodeKind = StartEvent
        , nodeDoc = Nothing
        , nodeLane = Nothing
        , nodeMultiInstance = Nothing
        , nodeParent = Nothing
        , nodeLoopCollection = Nothing
        }
      | s.stateType == InitialState
      ]

    -- 'Unspecified' is a placeholder, not a decision: no edge exists yet, and
    -- @gatewayDirection@ is a claim about edges. 'withGatewayDirections'
    -- overwrites every one of these once the flows are known.
    gatewayNodes =
      [ FlowNode
        { nodeId = "Split_" <> tag
        , nodeName = fanName s.stateFan
        , nodeKind = Gateway (fanGateway s.stateFan) Unspecified
        , nodeDoc = Just (fanDoc s.stateConstruct exhaustive s.stateFan)
        , nodeLane = Nothing
        , nodeMultiInstance = Nothing
        , nodeParent = Nothing
        , nodeLoopCollection = Nothing
        }
      | s.stateFan /= Linear
      ]

    taskNodes = case obligation of
      Nothing -> []
      Just t ->
        [ FlowNode
            { nodeId = "Task_" <> tag
            , nodeName = taskName t.transLabel
            , nodeKind = Task
            , nodeDoc =
                Just
                  ( restateRule t.transLabel
                      <> taskArmNote t.transLabel.labelModal
                      <> quantifierDoc t.transLabel
                  )
            , nodeLane = t.transLabel.labelParty
            , nodeMultiInstance = multiInstanceFor t.transLabel
            , nodeParent = Nothing
            , -- A BARRIER's task is the multi-instance activity itself and
              -- takes the collection here. A fork's does not keep it:
              -- 'addForkScope' moves both the marker and the collection up to
              -- the scope, because there the activity that runs once per
              -- member is the box and not this task.
              nodeLoopCollection =
                loopCollectionFor sg.sgName =<< t.transLabel.labelQuantifier
            }
        ]

    endNodes =
      [ FlowNode
        { nodeId = "End_" <> tag
        , nodeName = s.stateName
        , nodeKind = EndEvent (if s.stateType == TerminalBreach then ErrorEnd else PlainEnd)
        , nodeDoc = Nothing
        , nodeLane = Nothing
        , nodeMultiInstance = Nothing
        , nodeParent = Nothing
        , nodeLoopCollection = Nothing
        }
      | s.stateType == TerminalFulfilled || s.stateType == TerminalBreach
      ]

    -- A state with nothing to contribute and nowhere to go: the extractor met
    -- an expression it could not classify. Draw the path as ending rather than
    -- leaving a node the emitter would have to invent a shape for.
    danglingNodes =
      [ FlowNode
        { nodeId = "End_" <> tag
        , nodeName = s.stateName
        , nodeKind = EndEvent PlainEnd
        , nodeDoc = Just "no outgoing transition in the source state graph"
        , nodeLane = Nothing
        , nodeMultiInstance = Nothing
        , nodeParent = Nothing
        , nodeLoopCollection = Nothing
        }
      | null startNodes && null gatewayNodes && null taskNodes && null endNodes
      ]

    nodes = startNodes <> gatewayNodes <> taskNodes <> endNodes <> danglingNodes

    modal = obligation >>= (.transLabel.labelModal)
    -- The act's own WITHIN, else the join line's: 'memberDeadline' is the
    -- evaluator's rule for when a member's obligation expires, and the timer
    -- below draws that expiry. Reading 'labelDeadline' alone drew a rule whose
    -- only WITHIN sat on its ONCE line as having no trigger at all.
    deadline = obligation >>= (memberDeadline . (.transLabel))
    -- the same edge, when it is a calendar period (Time Units U1)
    deadlinePeriod = obligation >>= (memberDeadlinePeriod . (.transLabel))

    -- The deadline hangs off the task as an interrupting boundary event. The
    -- trigger is the same for every modal — the WITHIN running out — because
    -- that is the event BPMN is being asked to draw. What differs by modal is
    -- /which arm the timer leads to/, and that is settled in 'transitionFlows',
    -- not here. See 'raceArms'.
    --
    -- Note the deadline comes from the obligation's own label (WITHIN lives on
    -- the HENCE edge), not from the LEST edge, whose label is the one-word
    -- caption L4.StateGraph.lestArmWording derives for that arm.
    (boundary, boundaryFindings) = case (lestOf sid, taskNodes) of
      (Just lestT, host : _) ->
        let bid = "Boundary_" <> tag
            (trigger, finds) = boundaryTrigger opts modal bid lestT.transLabel.labelAction deadlinePeriod deadline
         in ( Just
                FlowNode
                  { nodeId = bid
                  , nodeName = triggerName modal deadline trigger lestT.transLabel.labelAction
                  , nodeKind = Boundary host.nodeId trigger
                  , nodeDoc = Just (boundaryDoc modal deadline)
                  , nodeLane = host.nodeLane
                  , nodeMultiInstance = Nothing
                  , nodeParent = Nothing
                  , nodeLoopCollection = Nothing
                  }
            , finds
            )
      _ -> (Nothing, [])

    -- What is left is DO, which requires an explicit HENCE/LEST and so offers
    -- no target to infer. Its WITHIN is drawn nowhere, and a temporal
    -- constraint disappearing in silence is what this report exists to prevent.
    undrawnDeadlineFindings =
      [ MkFidelityNote
        { code = "P-DEADLINE-UNDRAWN"
        , severity = Lossy
        , element = tn.nodeId
        , range = Nothing
        , message =
            "The deadline \8216"
              <> d
              <> "\8217 is not drawn anywhere: this obligation has no LEST and \
                 \no inferable target for its expiry, so there is no boundary \
                 \event to carry it."
        , lost =
            "the deadline as a drawn constraint; it survives only in the \
            \element's <documentation>"
        }
      | isNothing boundary
      , Just d <- [deadline]
      , tn <- take 1 taskNodes
      ]

    taskFindings = case (obligation, taskNodes) of
      (Just t, tn : _) -> modalityFinding tn t.transLabel <> guardFindings tn t.transLabel <> openingFindings tn t.transLabel
      _ -> []

    quantifierFindings = case (obligation, taskNodes) of
      (Just t, tn : _) -> quantifierNotes tn t.transLabel
      _ -> []

    -- The @IF@ (or @CONSIDER@) that chose between arms. This is the branch-edge counterpart of
    -- @F4@: @F4@ accounts for a @PROVIDED@ on one obligation, this accounts
    -- for the condition on a gateway's outgoing flow. Both end as opaque text
    -- in a @conditionExpression@ and both are reported, because a guard that
    -- an engine cannot evaluate is exactly the loss a reader needs to be told
    -- about — and until the extractor could see an @IF@-headed rule at all,
    -- there was no shape here to report on.
    branchGuardFindings =
      [ note
      | gw <- take 1 gatewayNodes
      , guards@(_ : _) <- [mapMaybe (.transLabel.labelGuard) (defaultsOf sid)]
      , note <- case Map.lookup sid wiredGateways of
          Just (Right wg) -> [wiredNote gw wg]
          Just (Left why) -> [opaqueNote gw guards, noDmnNote gw why]
          Nothing -> [opaqueNote gw guards]
      ]

    -- What wrote this gateway's arms, in the words 'opaqueNote' uses: a
    -- @CONSIDER@ is no @IF@\/@ELSE@ chain, though both are exclusive and
    -- exhaustive, and the note names the one the reader wrote.
    source = case s.stateConstruct of
      Just "CONSIDER" -> "CONSIDER"
      _ -> "IF/ELSE chain"

    -- Whether the arms end in a catch-all. An @IF@ always does (its @ELSE@);
    -- a @CONSIDER@ does with an @OTHERWISE@ or a bare-variable arm, and then
    -- the arm has no condition of its own ('bgOwn'). Without one, whether the
    -- arms cover every case is a fact about the TYPE the @CONSIDER@ matches on
    -- (@l4 check@ warns @lint\/non-exhaustive-match@ when they do not), and the
    -- graph does not carry the type. So the note and the gateway's
    -- documentation claim exhaustiveness when it is shown, and say nothing
    -- either way when it is not: "may not cover every case" is as wrong of a
    -- CONSIDER that lists every constructor as "exhaust the cases" is of
    -- `WHEN 1 ... WHEN 2 ...` (the second review, R1).
    exhaustive =
      any
        (maybe False (isNothing . (.bgOwn)) . (.transLabel.labelBranch))
        (defaultsOf sid)

    opaqueNote gw guards =
      MkFidelityNote
        { code = "P-BRANCHGUARD"
        , severity = Lossy
        , element = gw.nodeId
        , range = Nothing
        , message =
            "The gateway's arms are selected by \8216"
              <> Text.intercalate "\8217, \8216" guards
              <> "\8217, written into each outgoing flow as an opaque \
                 \conditionExpression: "
              <> if exhaustive
                then
                  "BPMN has no way to say that these exhaust the cases and \
                  \cannot overlap, which is what the L4 "
                    <> source
                    <> " they came from does say."
                else
                  "BPMN has no way to say that these cannot overlap, which is \
                  \what the L4 "
                    <> source
                    <> " they came from does say. It has no OTHERWISE, so \
                       \whether its arms cover every case depends on the type \
                       \it matches on, which this diagram does not carry."
        , lost =
            (if exhaustive then "exhaustiveness and mutual exclusion" else "mutual exclusion, and exhaustiveness, where the arms have it,")
              <> " as properties of the \
                 \gateway — and whatever decision structure backed each \
                 \condition, for which DMN, not BPMN, is the right home"
        }

    -- The endgame §8.3 named, reached. Advisory, not Lossy: the arms no longer
    -- carry law text an engine has to guess at, and the structure behind them
    -- is in the sibling artifact rather than nowhere. What it does NOT claim is
    -- that nothing was lost — the residual is stated, because a note that says
    -- "fixed" where a reader can still be surprised is worse than none.
    wiredNote gw wg =
      MkFidelityNote
        { code = "P-DMNWIRED"
        , severity = Advisory
        , element = gw.nodeId
        , range = Nothing
        , message =
            "The gateway's arms are decided by the DMN decision \8216"
              <> wg.wgCall.dmcLabel
              <> "\8217 (id "
              <> wg.wgCall.dmcElementId
              <> ") in model \8216"
              <> wg.wgCall.dmcModel
              <> "\8217, invoked by the businessRuleTask in front of it; each \
                 \outgoing flow now tests that decision's answer ("
              <> wg.wgShape
              <> " shape) rather than restating the L4 guard, which moves to \
                 \the flow's <documentation>."
        , lost =
            "nothing an engine needs, but the arms' exhaustiveness and mutual \
            \exclusion are now properties of the DMN table's hit policy rather \
            \than of this gateway, and BPMN still has no way to say so here"
        }

    -- Why a gateway that HAS a DMN to wire to was not wired to it. Lossy in its
    -- own right: the reader was entitled to the linkage and did not get it, and
    -- the reason is the thing that would otherwise be silent.
    noDmnNote gw why =
      MkFidelityNote
        { code = "P-NODMN"
        , severity = Lossy
        , element = gw.nodeId
        , range = Nothing
        , message =
            "This gateway's guards were NOT delegated to the emitted DMN: "
              <> why
              <> ". The conditionExpressions above stay opaque L4 text."
        , lost =
            "the BPMN\8594DMN linkage for this gateway; the decision structure \
            \behind these guards is somewhere in the DMN artifact, but nothing \
            \in this file says where"
        }

    danglingFindings =
      [ MkFidelityNote
        { code = "P-DANGLING"
        , severity = Advisory
        , element = n.nodeId
        , range = Nothing
        , message =
            "The state \8216"
              <> s.stateName
              <> "\8217 has no outgoing transition in the source graph, so the \
                 \path is drawn as ending here rather than left dangling."
        , lost = "nothing the source said; this is an artefact of extraction"
        }
      | n <- danglingNodes
      ]

  ------------------------------------------------------------------
  -- Node bookkeeping
  ------------------------------------------------------------------

  baseNodes :: [FlowNode]
  baseNodes =
    concat [c.scNodes <> maybeToList c.scBoundary | (_, c) <- chains]

  -- Which state each node came from; needed to tell a flow that leaves a
  -- parallel branch from one that merely happens to end at the same place.
  nodeState :: Map Text StateId
  nodeState =
    Map.fromList
      [ (n.nodeId, sid)
      | (sid, c) <- chains
      , n <- c.scNodes <> maybeToList c.scBoundary
      ]

  -- Where an edge from ANOTHER state lands when it arrives here.
  --
  -- A @\<startEvent\>@ is instance creation, not a re-entry point, and BPMN
  -- gives it no incoming sequence flow. So an arrival skips it and lands on the
  -- node it flows to — which for the initial state is the gateway or task
  -- 'chainFor' already put after it, and which is where the loop belongs
  -- anyway: the renewal re-tests the guards, it does not re-start the process.
  --
  -- This is not a stylistic preference. @HENCE \<this rule\>@ (a
  -- @TargetNamed@ landing on the memoised start state — @wireTarget@ in
  -- "L4.StateGraph") is the shape that first pointed an edge back at
  -- the initial state, and drawing it at @Start_0@ produced a file that
  -- @etc\/check-bpmn-soundness.mjs@ refuses to play ("no start event to put a
  -- token on") and that jBPM refuses to parse outright: /A start node
  -- [Start_0, null] may not have an incoming connection!/ Two independent
  -- engines, one defect.
  --
  -- The fallback keeps the start node when the chain has nothing else in it, so
  -- that an arrival is still drawn rather than silently dropped. An edge the
  -- reader cannot see is worse than one a checker will complain about; today no
  -- such chain exists, because a state anything can point back at has an
  -- obligation or a fan, and either adds a node after the start event.
  entryOf :: StateId -> Maybe Text
  entryOf sid =
    chainOf sid >>= \c ->
      (.nodeId)
        <$> (listToMaybe (dropWhile ((== StartEvent) . (.nodeKind)) c.scNodes)
               <|> listToMaybe c.scNodes)

  nodeOfKind :: (NodeKind -> Bool) -> StateId -> Maybe Text
  nodeOfKind p sid =
    chainOf sid >>= \c -> listToMaybe [n.nodeId | n <- c.scNodes, p n.nodeKind]

  taskOf, gatewayOf :: StateId -> Maybe Text
  taskOf = nodeOfKind (== Task)
  gatewayOf = nodeOfKind \case Gateway _ _ -> True; _ -> False

  boundaryOf :: StateId -> Maybe Text
  boundaryOf sid = chainOf sid >>= \c -> (.nodeId) <$> c.scBoundary

  ------------------------------------------------------------------
  -- Pass 2: flows
  ------------------------------------------------------------------

  -- Inside one state's chain: start → gateway → task → end, for whichever
  -- parts exist.
  chainFlows :: [Edge]
  chainFlows =
    [ plainEdge a.nodeId b.nodeId Nothing
    | (_, c) <- chains
    , (a, b) <- zip c.scNodes (drop 1 c.scNodes)
    ]

  transitionFlows :: [Edge]
  transitionFlows = concatMap perState sg.sgStates
   where
    -- Every transition gets a flow, not just the one whose label named the
    -- task. Today's extractor emits at most one HENCE and one LEST per state,
    -- so the difference is invisible; taking only the first would silently drop
    -- an edge if that ever changed, and a lost edge is a lie the reader cannot
    -- see.
    perState s =
      let sid = s.stateId
          (henceSrc, lestSrc) = raceArms (modalAt sid) (taskOf sid) (boundaryOf sid)
          hence =
            [ plainEdge src tgt t.transLabel.labelGuard
            | t <- outOf sid
            , t.transType == HenceTransition
            , Just src <- [henceSrc]
            , Just tgt <- [entryOf t.transTo]
            ]
          lest =
            [ plainEdge src tgt Nothing
            | t <- outOf sid
            , t.transType == LestTransition
            , Just src <- [lestSrc]
            , Just tgt <- [entryOf t.transTo]
            ]
          -- A branch edge out of a junction carries a guard when the junction
          -- came from an @IF@ or a @CONSIDER@ rather than from @RAND@ \/ @ROR@, and that guard
          -- is the whole reason the gateway is readable: without it the
          -- diagram says "pick an arm", then does the work, and only then
          -- tests the condition that decided which arm applied. Dropping it
          -- (which is what this did until 2026-07-27) turns a fact-driven
          -- exclusive gateway into a free choice.
          --
          -- Where the gateway is wired to a DMN decision (§8.3) the guard is
          -- rewritten into a test over that decision's output and the L4 text
          -- moves to the flow's <documentation>. 'armEdge' is the only place
          -- that choice is made, so a wired and an unwired arm cannot end up
          -- disagreeing about which text is which.
          branches =
            [ armEdge sid src tgt i t
            | (i, t) <- zip [0 ..] (defaultsOf sid)
            , Just src <- [gatewayOf sid <|> lastChainNode sid]
            , Just tgt <- [entryOf t.transTo]
            ]
       in hence <> lest <> branches

    lastChainNode sid = chainOf sid >>= \c -> (.nodeId) <$> listToMaybe (reverse c.scNodes)

    modalAt sid = (henceOf sid <|> lestOf sid) >>= (.transLabel.labelModal)

  -- Ids are assigned only after the join pass, so that a flow the join
  -- rewrote is not left carrying the id of the node it used to point at.
  numberFlows :: [Edge] -> [SequenceFlow]
  numberFlows = go Set.empty
   where
    go _ [] = []
    go used (e : rest) =
      let wanted = "Flow_" <> e.edFrom <> "__" <> e.edTo
          fid = disambiguate used wanted (1 :: Int)
       in SequenceFlow
            { flowId = fid
            , flowName = ""
            , flowFrom = e.edFrom
            , flowTo = e.edTo
            , flowCondition = e.edCond
            , flowDoc = e.edDoc
            }
            : go (Set.insert fid used) rest
    disambiguate used wanted n
      | not (Set.member wanted used) = wanted
      | otherwise = disambiguate used (wanted <> "_" <> Text.pack (show n)) (n + 1)

  ------------------------------------------------------------------
  -- Pass 3: the DMN wiring (PROCESS-TRACK.md §8.3)
  ------------------------------------------------------------------

  -- What each guarded gateway resolved to, when a 'DmnWiring' was supplied:
  -- 'Right' a call and its arm conditions, or 'Left' the reason it was refused.
  -- Absent from the map means the question does not arise — no wiring in hand,
  -- or a gateway that did not come from an @IF@ or @CONSIDER@ and so has no
  -- guard to delegate.
  --
  -- __The refusal is the design, not a fallback.__ Every way this can fail ends
  -- here rather than in a guessed decision name, which is why a dangling
  -- @businessRuleTask@ cannot be emitted: there is no code path that mints one
  -- from anything but a 'WiredDecision' the DRG actually contains.
  wiredGateways :: Map StateId (Either Text WiredGateway)
  wiredGateways =
    Map.fromList
      [ (s.stateId, wireGateway w s.stateId)
      | w <- maybeToList opts.optWiring
      , s <- sg.sgStates
      , isJust (gatewayOf s.stateId)
      , any (isJust . (.transLabel.labelBranch)) (defaultsOf s.stateId)
      ]

  -- Two shapes, in priority order, and a refusal below them.
  --
  -- __Verdict before guard, and the order is load-bearing.__ The Reg CF
  -- reporting rule's second arm is guarded by @`annual cycles` AT MOST 0@,
  -- which is a comparison and not a call, so it has no decision of its own and
  -- the guard shape cannot resolve it. The verdict shape does not need it to:
  -- §16's verdict lowering has already consumed that atom as a /column/ of the
  -- decision table, and what the gateway reads is the table's answer. Trying
  -- the guard shape first would refuse a rule the verdict shape wires cleanly.
  wireGateway :: DmnWiring -> StateId -> Either Text WiredGateway
  wireGateway w sid = case verdictShape w arms of
    Right wg -> Right wg
    Left vWhy -> case guardShape w arms of
      Right wg -> Right wg
      Left gWhy -> Left (vWhy <> "; and " <> gWhy)
   where
    arms = defaultsOf sid

  -- Design V: the rule's OWN decide is an enumerated-string decision, so each
  -- arm becomes a comparison against the verdict that arm produces.
  --
  -- The arm↔row correspondence is __checked, not assumed__. Both sequences come
  -- from the same @IF@ chain in the same order, so a positional zip would be
  -- right today; but "right today" is how an exporter starts emitting a
  -- confidently mislabelled arm the day one side reorders. Each arm's own
  -- condition must equal its row's recorded L4 guard, and the trailing @ELSE@
  -- must line up with the table's @OTHERWISE@ row. Any mismatch refuses the
  -- whole gateway rather than wiring the arms that happened to agree.
  verdictShape :: DmnWiring -> [Transition] -> Either Text WiredGateway
  verdictShape w arms = do
    u <- maybe (Left "the rule has no DECIDE to look up") Right sg.sgDecide
    wd <-
      maybe (Left "the rule's own DECIDE is not an emitted DMN decision") Right $
        Map.lookup u w.dwDecisions
    rows <-
      maybe
        ( Left
            ( "`" <> wd.wdName
                <> "` is emitted, but not as a decision table with an enumerated \
                   \string output, so it has no verdicts for the arms to compare against"
            )
        )
        Right
        wd.wdVerdict
    unless (length rows == length arms) $
      Left
        ( "`" <> wd.wdName <> "` has " <> Text.textShow (length rows) <> " rule(s) against the \
          \gateway's " <> Text.textShow (length arms) <> " arm(s)"
        )
    conds <- traverse (uncurry (armVerdict wd)) (zip arms rows)
    pure MkWiredGateway {wgCall = callTo w wd, wgConds = conds, wgShape = "verdict"}
   where
    armVerdict wd t row = do
      bg <-
        maybe (Left "an arm did not come from an IF chain") Right t.transLabel.labelBranch
      case (bg.bgOwn, row.vrGuard) of
        (Just a, Just g)
          | a.gaText == g -> Right (test wd row)
        (Nothing, Just "OTHERWISE") -> Right (test wd row)
        _ ->
          Left
            ( "the arm guarded by \8216"
                <> fromMaybe "OTHERWISE" (fmap (.gaText) bg.bgOwn)
                <> "\8217 does not line up with the decision table row for \8216"
                <> fromMaybe "(no guard)" row.vrGuard
                <> "\8217"
            )
    test wd row = wd.wdFeelName <> " = " <> row.vrOutput

  -- Design G: every conjunct of every arm applies the SAME emitted boolean
  -- decision, so each arm becomes that decision's variable, negated or not.
  --
  -- __One decision per gateway, in v1.__ A @businessRuleTask@ invokes one
  -- decision; an @IF@ chain whose arms test two different predicates would need
  -- two tasks and a rule for ordering them, and nothing in the corpus asks for
  -- that yet. Refusing says so instead of emitting the first of two and
  -- silently leaving the other guard unbacked.
  guardShape :: DmnWiring -> [Transition] -> Either Text WiredGateway
  guardShape w arms = do
    atomss <-
      for arms \t ->
        branchGuardAtoms
          <$> maybe (Left "an arm did not come from an IF chain") Right t.transLabel.labelBranch
    for_ (concat atomss) \(_, a) ->
      when (isNothing a.gaDecide) $
        Left
          ( "the guard \8216" <> a.gaText
              <> "\8217 is not a bare application of a DECIDE, so no single decision backs it"
          )
    u <- case nubOrd [u | (_, a) <- concat atomss, Just u <- [a.gaDecide]] of
      [u] -> Right u
      [] -> Left "the gateway's arms carry no guard at all"
      us ->
        Left
          ( "the gateway's arms test " <> Text.textShow (length us)
              <> " different decisions, and one businessRuleTask invokes one decision"
          )
    -- __One decide is not yet one question.__ A 'Unique' says which @DECIDE@ a
    -- guard applies, not what it applies it TO, and the conditions below map
    -- every atom onto the same decision variable. So @conforms a@ in one arm
    -- and @conforms b@ in the next — one decide, two questions — would lower
    -- the second arm to @not(conforms) and conforms@, a contradiction asserting
    -- that a perfectly reachable obligation can never be reached. (Measured, on
    -- the fixture in @jl4\/tests\/BpmnExport.hs@, before this check existed.)
    --
    -- The DMN tiering rule happens to prevent the CLI reaching this today: two
    -- call sites lift the decide to a @businessKnowledgeModel@, which is never
    -- in the wiring table. That is a fact about the /other/ backend, and a
    -- silently wrong diagram is not a thing to leave resting on one.
    case nubOrd [a.gaText | (_, a) <- concat atomss] of
      [_] -> Right ()
      qs ->
        Left
          ( "the gateway's arms apply one decision to " <> Text.textShow (length qs)
              <> " different arguments (\8216"
              <> Text.intercalate "\8217, \8216" qs
              <> "\8217), which are different questions, and one businessRuleTask \
                 \answers one"
          )
    wd <-
      maybe (Left "the guard's DECIDE is not an emitted DMN decision") Right $
        Map.lookup u w.dwDecisions
    unless wd.wdBoolean $
      Left ("`" <> wd.wdName <> "` is not boolean, so an arm cannot test it directly")
    conds <- for atomss \as -> case as of
      [] -> Left "one arm carries no guard at all"
      _ -> Right (Text.intercalate " and " [readAs wd neg | (neg, _) <- as])
    pure MkWiredGateway {wgCall = callTo w wd, wgConds = conds, wgShape = "guard"}
   where
    readAs wd neg
      | neg = "not(" <> wd.wdFeelName <> ")"
      | otherwise = wd.wdFeelName

  callTo :: DmnWiring -> WiredDecision -> DmnCall
  callTo w wd =
    MkDmnCall
      { dmcNamespace = w.dwNamespace
      , dmcModel = w.dwModel
      , dmcDecision = wd.wdFeelName
      , dmcLabel = wd.wdName
      , dmcElementId = wd.wdId
      }

  wiredAt :: StateId -> Maybe WiredGateway
  wiredAt sid = either (const Nothing) Just =<< Map.lookup sid wiredGateways

  -- The id of the @businessRuleTask@ standing in front of a wired gateway.
  decideIdFor :: StateId -> Text
  decideIdFor sid = "Decide_" <> Text.pack (show sid)

  -- One arm's edge. Wired: the trivial test, with the L4 text demoted to
  -- documentation. Unwired: exactly what it always was.
  armEdge :: StateId -> Text -> Text -> Int -> Transition -> Edge
  armEdge sid src tgt i t = case wiredAt sid of
    Just wg
      | Just cond <- listToMaybe (drop i wg.wgConds) ->
          MkEdge
            { edFrom = src
            , edTo = tgt
            , edCond = Just cond
            , edDoc = t.transLabel.labelGuard
            }
    _ -> plainEdge src tgt t.transLabel.labelGuard

  -- Insert each wired gateway's @businessRuleTask@ and route every arrival
  -- through it.
  --
  -- __After the join pass, deliberately.__ 'addJoin' redirects arrivals onto a
  -- converging gateway it has just created, and one of those arrivals may be
  -- the flow into a gateway being wired here. Running last means "every edge
  -- that ends at this gateway" is a question with a final answer; running first
  -- would leave a join pointing straight past the decision task at the gateway
  -- behind it.
  --
  -- The @HENCE \<this rule\>@ renewal loop goes through the task too, and that
  -- is the semantics, not a side effect: each cycle re-asks the decision. The
  -- gateway's own arity changes as a result — Reg CF's reporting gateway was
  -- 2-in\/3-out and becomes 1-in\/3-out — and 'withGatewayDirections', which
  -- runs after this, restates @gatewayDirection@ accordingly.
  wireDecisions :: ([FlowNode], [Edge]) -> ([FlowNode], [Edge])
  wireDecisions = foldl' one `flip` [s.stateId | s <- sg.sgStates]
   where
    one (nodes, edges) sid = case (wiredAt sid, gatewayOf sid) of
      (Just wg, Just gw) ->
        let did = decideIdFor sid
            node =
              FlowNode
                { nodeId = did
                , nodeName = wg.wgCall.dmcLabel
                , nodeKind = BusinessRule wg.wgCall
                , nodeDoc = Just (decideDoc wg.wgCall)
                , nodeLane = Nothing
                , nodeMultiInstance = Nothing
                , nodeParent = Nothing
                , nodeLoopCollection = Nothing
                }
            redirect e
              | e.edTo == gw = e {edTo = did}
              | otherwise = e
         in ( nodes <> [node]
            , map redirect edges <> [plainEdge did gw Nothing]
            )
      _ -> (nodes, edges)

  ------------------------------------------------------------------
  -- Joins for RAND
  ------------------------------------------------------------------

  allFlows = numberFlows scopedEdges

  -- Last, because @gatewayDirection@ is the one attribute that describes the
  -- rest of the file rather than its own node: it cannot be settled until every
  -- edge — including the ones 'addJoin' redirects and the ones 'wireDecisions'
  -- reroutes — is final.
  allNodes :: [FlowNode]
  allNodes = withGatewayDirections allFlows scopedNodes

  ------------------------------------------------------------------
  -- Pass 4: a fork becomes a multi-instance scope
  ------------------------------------------------------------------

  -- Runs after every other rewrite, because it needs the graph the file will
  -- actually contain: 'addJoin' moves edges and 'wireDecisions' reroutes them,
  -- and a pass that partitions nodes into "inside the scope" and "outside" has
  -- to partition the final ones. It runs before 'numberFlows', so the edges it
  -- adds are numbered with the rest, and before 'withGatewayDirections', so any
  -- gateway it moves is still described by its final edges.
  (scopedNodes, scopedEdges, scopeFindings) =
    foldl' addForkScope (wiredNodes, wiredEdges, []) forkRoots

  statesById :: Map StateId ContractState
  statesById = Map.fromList [(s.stateId, s) | s <- sg.sgStates]

  typeOfState :: StateId -> Maybe StateType
  typeOfState sid = (.stateType) <$> Map.lookup sid statesById

  isTerminalState :: StateId -> Bool
  isTerminalState sid = case typeOfState sid of
    Just TerminalFulfilled -> True
    Just TerminalBreach -> True
    _ -> False

  -- The quantifier of a state's obligation, when its join line is a fork.
  forkAt :: StateId -> Maybe Quantifier
  forkAt sid = do
    t <- henceOf sid <|> lestOf sid
    q <- t.transLabel.labelQuantifier
    j <- q.quantJoin
    case j.joinKind of
      Fork -> Just q
      Barrier _ -> Nothing

  forkModalAt :: StateId -> Maybe DeonticModal
  forkModalAt sid = (henceOf sid <|> lestOf sid) >>= (.transLabel.labelModal)

  forkRoots :: [StateId]
  forkRoots = [sid | (sid, _) <- chains, isJust (forkAt sid)]

  -- Every state a member's own run can reach, stopping at the terminals.
  --
  -- This is the region that moves inside the scope: the member's obligation and
  -- its continuation. The terminals are excluded because they are SHARED — one
  -- @Fulfilled@ circle for the whole graph — and a shared node cannot be inside
  -- one instance. Arrivals at them from within the region are re-pointed at
  -- ends of the scope's own instead.
  forkRegion :: StateId -> Set StateId
  forkRegion root = go (Set.singleton root) [root]
   where
    go seen [] = seen
    go seen (x : xs) =
      let nexts =
            [ y
            | y <- Map.findWithDefault [] x succsOf
            , not (isTerminalState y)
            , not (Set.member y seen)
            ]
       in go (foldr Set.insert seen nexts) (nexts <> xs)

  -- | Rewrite one fork's obligation and continuation into a multi-instance
  -- sub-process.
  --
  -- __It refuses rather than approximating.__ Everything it cannot draw is
  -- checked before anything is moved, and on any of those the flat drawing is
  -- kept and @P-FORK@ is filed, naming which check failed. That is why @P-FORK@
  -- is emitted HERE and not with the other quantifier notes: a fidelity note
  -- has to describe the file that was emitted, and until this pass has run
  -- nothing knows which of the two shapes that is.
  addForkScope
    :: ([FlowNode], [Edge], [FidelityNote])
    -> StateId
    -> ([FlowNode], [Edge], [FidelityNote])
  addForkScope (ns, es, fs) root = case refusal of
    Just why -> (ns, es, fs <> flatForkNotes why)
    Nothing -> (rewritten, es', fs <> scopeNotes)
   where
    tag = Text.pack (show root)
    scopeId = "Scope_" <> tag
    innerStartId = "StartScope_" <> tag
    innerEndId = "EndScope_" <> tag
    innerThrowId = "EscScope_" <> tag
    escBoundaryId = "BoundaryEsc_" <> tag

    region = forkRegion root
    mq = forkAt root

    stateOfNode n = Map.lookup n.nodeId nodeState

    -- The nodes that move inside. A start event does not: it is instance
    -- creation for the PROCESS, and the scope gets one of its own below.
    innerIds :: Set Text
    innerIds =
      Set.fromList
        [ n.nodeId
        | n <- ns
        , Just sid <- [stateOfNode n]
        , Set.member sid region
        , n.nodeKind /= StartEvent
        ]

    isInner x = Set.member x innerIds

    -- The shared terminal of each kind, as a node id.
    terminalNodeOf :: StateType -> Maybe Text
    terminalNodeOf ty =
      listToMaybe
        [ n.nodeId
        | n <- ns
        , EndEvent _ <- [n.nodeKind]
        , Just sid <- [stateOfNode n]
        , typeOfState sid == Just ty
        ]

    fulfilledId = terminalNodeOf TerminalFulfilled
    breachId = terminalNodeOf TerminalBreach

    -- Edges leaving the region for somewhere that is not a shared terminal.
    escapes =
      [ e
      | e <- es
      , isInner e.edFrom
      , not (isInner e.edTo)
      , Just e.edTo /= fulfilledId
      , Just e.edTo /= breachId
      ]

    -- Where the outside flows in.
    entries = nubOrd [e.edTo | e <- es, not (isInner e.edFrom), isInner e.edTo]

    -- A state inside the region that something outside the region also reaches
    -- is shared, and cannot be copied into one instance without being taken
    -- away from whoever else reaches it.
    intruders =
      [ t.transTo
      | t <- sg.sgTransitions
      , Set.member t.transTo region
      , t.transTo /= root
      , not (Set.member t.transFrom region)
      ]

    refusal :: Maybe Text
    refusal
      | isNothing mq = Just "this state's obligation is not a fork"
      | Set.null innerIds =
          Just "the fork's obligation produced no activity to enclose"
      | not (null intruders) =
          Just
            "the continuation is reached from outside the fork as well as from \
            \inside it, so it is shared between the members and something else, \
            \and a sub-process would take it away from that other path"
      | not (null escapes) =
          Just
            "the continuation leaves the fork for somewhere that is neither \
            \Fulfilled nor Breach, and a sequence flow cannot cross a \
            \sub-process border"
      | length entries /= 1 =
          Just
            ( "the fork's activity is entered from "
                <> Text.pack (show (length entries))
                <> " places, and a sub-process has exactly one start event"
            )
      | otherwise = Nothing

    -- Guarded by 'refusal', which rejects any count but one.
    entry = fromMaybe scopeId (listToMaybe entries)

    -- Does any path inside end in breach? Only then is there anything to
    -- escalate, and only then is the boundary that catches it drawn.
    throwsBreach = any (\e -> isInner e.edFrom && Just e.edTo == breachId) es

    ------------------------------------------------------------------
    -- nodes
    ------------------------------------------------------------------

    memberLane = case [n.nodeLane | n <- ns, n.nodeId == entry] of
      (l : _) -> l
      [] -> Nothing

    rewritten = filter keep (map reparent ns) <> newNodes

    -- | THE FORK GETS ITS OWN TOP-LEVEL TERMINALS, and does not borrow the
    -- shared ones.
    --
    -- Both of the graph's terminals mean something different on this path, so
    -- sharing them is not an economy, it is a category error:
    --
    -- * __Breach.__ An error end event does not consume one token and leave the
    --   rest running: it ends every active thread in its process, which
    --   includes the instances still going. A breach that correctly escaped one
    --   instance without interrupting its siblings would kill them one flow
    --   later, and a duty another member had already earned would vanish. So
    --   the fork's breach end is a PLAIN end (@P-FORK-BREACH-UNMARKED@). But a
    --   breach terminal that a NON-fork path also reaches still has to
    --   terminate for that path — under @RAND@ one operand's breach is the
    --   whole contract's — so the two cannot be the same element.
    -- * __Fulfilled.__ With the continuation inside, this flow is taken when
    --   every run has ENDED, whichever way each ended. Calling that
    --   @Fulfilled@ asserts a fold this file does not compute
    --   (@P-FORK-VERDICT@), and a non-fork path arriving at the same circle
    --   does mean fulfilled.
    --
    -- __An earlier cut demoted the shared terminals in place, guarded by \"only
    -- when the fork is their sole feeder\".__ That is correct on every golden in
    -- the corpus and wrong the moment anything else breaches: measured on a
    -- @RAND@ of a fork beside a @PARTY@ obligation, both @LEST BREACH@, the
    -- guard simply did not fire and the file kept 409 markings that could
    -- complete only by terminating. A correctness cliff hidden behind a
    -- condition that happens to hold everywhere you have looked is worse than
    -- the bug it patches, because the goldens say it is fixed. Giving the fork
    -- its own elements has no condition to get wrong.
    --
    -- Whatever the fork stops feeding is then dropped if nothing else feeds it,
    -- because an end event with no incoming flow is a dead node and the gate
    -- says so.
    keep n = n.nodeId `notElem` orphanedTerminals

    orphanedTerminals =
      [ t
      | t <- catMaybes [fulfilledId, breachId]
      , not (any ((== t) . (.edTo)) es')
      ]

    groupEndId = "EndGroup_" <> tag
    breachOutId = "EndBreach_" <> tag

    -- No apostrophe: it would be XML-escaped into the one attribute a reader
    -- sees on the shape. No verdict either — see 'forkVerdictNote'.
    groupEndName = "every run has ended"

    -- Inside the scope the act is performed ONCE, by this member. The
    -- multi-instance marker moves to the scope; leaving it on the task as well
    -- would say each member performs the act as many times as there are
    -- members.
    reparent n
      | isInner n.nodeId =
          n
            { nodeParent = Just scopeId
            , nodeMultiInstance = Nothing
            , nodeLoopCollection = Nothing
            }
      | otherwise = n

    newNodes =
      [ FlowNode
          { nodeId = scopeId
          , nodeName = scopeName
          , nodeKind = MultiInstanceScope
          , nodeDoc = Just scopeDoc
          , nodeLane = memberLane
          , nodeMultiInstance = Nothing
          , nodeParent = Nothing
          , nodeLoopCollection = loopCollectionFor sg.sgName =<< mq
          }
      , FlowNode
          { nodeId = groupEndId
          , nodeName = groupEndName
          , nodeKind = EndEvent PlainEnd
          , nodeDoc =
              Just
                "every member's instance has ended, whichever way each ended. \
                \Not the same statement as the rule being fulfilled: see \
                \P-FORK-VERDICT."
          , nodeLane = Nothing
          , nodeMultiInstance = Nothing
          , nodeParent = Nothing
          , nodeLoopCollection = Nothing
          }
      , FlowNode
          { nodeId = innerStartId
          , nodeName = ""
          , nodeKind = StartEvent
          , nodeDoc = Just "one instance per member of the cast"
          , nodeLane = Nothing
          , nodeMultiInstance = Nothing
          , nodeParent = Just scopeId
          , nodeLoopCollection = Nothing
          }
      , FlowNode
          { nodeId = innerEndId
          , nodeName = "Fulfilled"
          , nodeKind = EndEvent PlainEnd
          , nodeDoc =
              Just
                "this member is done. The instance of every other member is \
                \unaffected: that is what UPON EACH says, and what enclosing the \
                \continuation here is for."
          , nodeLane = Nothing
          , nodeMultiInstance = Nothing
          , nodeParent = Just scopeId
          , nodeLoopCollection = Nothing
          }
      ]
        <> concat
          [ [ FlowNode
               { nodeId = innerThrowId
               , nodeName = "Breach"
               , nodeKind = EndEvent EscalationEnd
               , nodeDoc =
                   Just
                     "this member breached. Raised as an escalation and not as \
                     \an error: an error event is interrupting in BPMN 2.0, so \
                     \an error thrown here would cancel the instance of every \
                     \other member, which the rule does not say."
               , nodeLane = Nothing
               , nodeMultiInstance = Nothing
               , nodeParent = Just scopeId
               , nodeLoopCollection = Nothing
               }
           , FlowNode
               { nodeId = breachOutId
               , nodeName = "Breach"
               , nodeKind = EndEvent PlainEnd
               , nodeDoc =
                   Just
                     "a member breached. A plain end and not an error end: an \
                     \error end event ends every active thread in the process, \
                     \so it would cancel the instances of the members who did \
                     \not breach. See P-FORK-BREACH-UNMARKED."
               , nodeLane = Nothing
               , nodeMultiInstance = Nothing
               , nodeParent = Nothing
               , nodeLoopCollection = Nothing
               }
           , FlowNode
               { nodeId = escBoundaryId
               , nodeName = escalationCatchName
               , nodeKind = Boundary scopeId CatchEscalation
               , nodeDoc =
                   Just
                     "catches a breach raised by one member, without \
                     \interrupting the group: every other member remains bound, \
                     \and a second breach is caught here too."
               , nodeLane = memberLane
               , nodeMultiInstance = Nothing
               , nodeParent = Nothing
               , nodeLoopCollection = Nothing
               }
            ]
          | throwsBreach
          ]

    scopeName = maybe "each member" (\q -> "each " <> castWords q) mq

    scopeDoc =
      "One instance per member of the cast, all live at once. The join line is \
      \UPON EACH, so everything this box contains — the act, its deadline, and \
      \what follows it — belongs to ONE member and runs once per member."

    ------------------------------------------------------------------
    -- edges
    ------------------------------------------------------------------

    es' = map reroute es <> newEdges

    reroute e
      | isInner e.edFrom && isInner e.edTo = e
      | isInner e.edTo = e {edTo = scopeId}
      | isInner e.edFrom, Just e.edTo == fulfilledId = e {edTo = innerEndId}
      | isInner e.edFrom, Just e.edTo == breachId = e {edTo = innerThrowId}
      | otherwise = e

    newEdges =
      [plainEdge innerStartId entry Nothing]
        <> [plainEdge scopeId groupEndId Nothing]
        <> [plainEdge escBoundaryId breachOutId Nothing | throwsBreach]

    ------------------------------------------------------------------
    -- findings
    ------------------------------------------------------------------

    scopeNotes = forkJoinNote <> forkLaneNote <> forkVerdictNote <> forkUnmarkedNote

    forkJoinNote =
      [ MkFidelityNote
          { code = "P-FORK-JOIN"
          , severity = Lossy
          , element = scopeId
          , range = Nothing
          , message =
              "The diagram says: this sub-process completes when every \
              \member's instance has, and only then is its outgoing flow \
              \taken. UPON EACH gives each member an independent run and the \
              \group never regroups. What the wait IS faithful to is the \
              \rule's own verdict \8212 the runtime folds the members with \
              \RAND, so the rule is fulfilled only once every member's run is, \
              \which is exactly what this flow waits for. What it is not \
              \faithful to is timing: anything drawn after this box happens \
              \after the LAST member, where the rule lets each member's own \
              \consequences run as that member acts. Note also that a member's \
              \continuation does not end inside the instance on every path \
              \\8212 its breach arm leaves, through the escalation and the \
              \boundary \8212 so \8216everything is enclosed\8217 holds of the \
              \ordinary path only."
          , lost =
              "the timing of anything drawn after this box, which the rule \
              \attaches to each member and the diagram attaches to the last of \
              \them; not the rule-level verdict, which the wait gets right"
          }
      ]

    -- The one thing about a fork that BPMN cannot express without inventing
    -- data, stated rather than drawn. The exporter declines elsewhere for the
    -- same reason: P-NOJOIN declines a gateway it cannot prove, P-CAST declines
    -- a loopCardinality, and 'MultiInstanceScope' has no slot for
    -- @CompleteOnFirst@.
    forkVerdictNote =
      [ MkFidelityNote
          { code = "P-FORK-VERDICT"
          , severity = Lossy
          , element = groupEndId
          , range = Nothing
          , message =
              "The rule's own verdict is not drawn. Each member's run ends \
              \inside the sub-process, at that member's own Fulfilled or \
              \Breach, and the rule is fulfilled only if EVERY member's is \
              \(the runtime folds the members with RAND). BPMN can take the \
              \sub-process's outgoing flow when every instance has ended, \
              \which is what this file draws and what the end event is now \
              \named for \8212 but it cannot make that terminal depend on how \
              \they ended without a variable this exporter does not invent. So \
              \the terminal says the runs are over and says nothing about the \
              \outcome."
          , lost =
              "the fold over the members: whether the rule as a whole was \
              \fulfilled or breached, which the per-member ends carry \
              \individually and nothing here aggregates"
          }
      ]

    -- Filed only where the demotion actually happened, so it cannot claim a
    -- loss on a file that kept its error end.
    forkUnmarkedNote =
      [ MkFidelityNote
          { code = "P-FORK-BREACH-UNMARKED"
          , severity = Advisory
          , element = breachOutId
          , range = Nothing
          , message =
              "This breach end carries no errorEventDefinition, where a \
              \single-party rule's would. One here would be read by an engine \
              \as ending the whole process, and so would cancel the instances \
              \of every member who has not breached \8212 a member's failure is \
              \that member's, and the others stay bound. The end event is still \
              \named Breach and is still reached only by a member's breach; \
              \what it no longer carries is the machine-readable marking."
          , lost =
              "the breach as an error an engine can catch, at the one place \
              \catching it would do more harm than not"
          }
      | throwsBreach
      ]

    forkLaneNote =
      [ MkFidelityNote
          { code = "P-FORK-LANES"
          , severity = Advisory
          , element = scopeId
          , range = Nothing
          , message =
              "The parties inside this sub-process are not drawn as lane \
              \bands. A lane partitions the flow elements of the process it \
              \sits in, and these are one level down; naming them from the \
              \outer laneSet would be a reference across a boundary the \
              \notation does not have. Each enclosed element still names its \
              \party in its own <documentation>. The box itself sits in ONE \
              \band, the members\8217, which is the wrong band for any enclosed \
              \act somebody else performs: a continuation owed by a \
              \counterparty is drawn inside the members\8217 lane."
          , lost =
              "the party bands inside the scope, not the parties themselves; \
              \and the box\8217s own band, which is right for the members and \
              \wrong for whoever owes their continuation"
          }
      | isJust memberLane || any (isJust . (.nodeLane)) [n | n <- ns, isInner n.nodeId]
      ]

    -- The shape this pass did NOT draw, described as it was before it existed.
    flatForkNotes why =
      [ MkFidelityNote
          { code = "P-FORK"
          , severity = Lossy
          , element = fromMaybe scopeId (listToMaybe (Set.toList innerIds))
          , range = Nothing
          , message =
              "The diagram says: what follows this activity happens once, \
              \after the last instance completes. The rule says: the join line \
              \is UPON EACH, and what follows fires once per member, as that \
              \member completes. This exporter draws a fork as a multi-instance \
              \sub-process enclosing the continuation, which does say \
              \once-per-member — but not here, because "
                <> why
                <> "."
          , lost =
              "the per-member firing of the continuation; what is drawn fires \
              \once, for the group"
          }
      | isJust mq
      ]
        <> [ MkFidelityNote
               { code = "P-FORK-CANCEL"
               , severity = Lossy
               , element = fromMaybe scopeId (listToMaybe (Set.toList innerIds))
               , range = Nothing
               , message =
                   "And drawn flat, the timer on the activity is interrupting \
                   \and cancels EVERY instance: a member who has already acted \
                   \has already started their own continuation, which another \
                   \member's failure does not touch. So an obligation that \
                   \arose in L4 is absent from the diagram, and a party who \
                   \breached it is drawn as owing nothing. Enclosing the fork \
                   \is what removes this, and it is what could not be done \
                   \here."
               , lost =
                   "every continuation spawned before the timer fired, and the \
                   \breaches of those continuations"
               }
           | isJust mq
           -- Not on a prohibition: there the timer is the COMPLIANCE arm and
           -- cancelling every instance when it fires is right.
           , forkModalAt root /= Just DMustNot
           ]

  (wiredNodes, wiredEdges) = wireDecisions (rawNodes, joinedEdges)

  (rawNodes, joinedEdges, joinFindings) =
    foldl' addJoin (baseNodes, chainFlows <> transitionFlows, []) allOfJunctions

  allOfJunctions :: [StateId]
  allOfJunctions = [s.stateId | s <- sg.sgStates, s.stateFan == AllOf]

  -- The id a junction's converging gateway gets, if it gets one.
  joinIdFor :: StateId -> Text
  joinIdFor j = "Join_" <> Text.pack (show j)

  reachFrom :: StateId -> Set StateId
  reachFrom = go Set.empty . pure
   where
    go seen [] = seen
    go seen (s : rest)
      | Set.member s seen = go seen rest
      | otherwise = go (Set.insert s seen) (Map.findWithDefault [] s succsOf <> rest)

  -- A converging parallel gateway waits for one token on __every__ incoming
  -- flow. So the thing that has to be proved before drawing one is not that the
  -- branches /reach/ a common point — reachability is far too weak — but that
  -- each branch delivers __exactly one token, unconditionally__.
  --
  -- The distinction is the whole bug. An earlier version counted rewired edges
  -- and required two or more, which passes happily for a branch containing an
  -- interrupting boundary event (@cancelActivity="true"@ makes its two arms
  -- mutually exclusive: two edges, one token), a @ROR@ (an exclusive gateway:
  -- n edges, one token). Each of those
  -- emits a join that waits forever for a token nothing will ever send, and the
  -- emitted BPMN deadlocks — a strictly worse failure than not drawing the
  -- gateway at all, because a reader can see a missing gateway and cannot see a
  -- token that never arrives.
  --
  -- So: one unconditional edge per branch, or decline. Declining costs little,
  -- and 'P-NOJOIN' says so.
  --
  -- __A failed proof has exactly one honest outcome, and it is 'P-NOJOIN'.__
  -- There was once a second: under the edge-counting join this replaced, an
  -- enclosing junction could draw its gateway first and rewrite this one's
  -- arrivals to it, leaving nothing here to join — a benign outcome, reported
  -- as folded, at 'Advisory', saying nothing was lost.
  --
  -- That cannot happen under a token proof, and the reason is worth keeping
  -- rather than rediscovering. Folding needs the enclosing junction to have
  -- drawn its join /while sharing this one's join target/ — and sharing the
  -- target is precisely what gives the enclosing junction's branch two arrivals
  -- and makes its own proof fail first. The two conditions exclude each other.
  -- So do not reintroduce a \"nothing was lost\" note here on the strength of an
  -- arrival that points at some gateway: an arrival redirected to a join is
  -- equally consistent with a junction this one /contains/ having claimed it,
  -- and in that direction the conjunction here really is undrawn and really is
  -- a loss. 'P-NOJOIN' at 'Lossy' is safe in every case; an Advisory that
  -- misfires is the one note a reader stops reading after.
  addJoin ::
    ([FlowNode], [Edge], [FidelityNote]) ->
    StateId ->
    ([FlowNode], [Edge], [FidelityNote])
  addJoin (nodes, edges, finds) junction =
    case (joinTarget, joinTarget >>= entryOf) of
      (Just r, Just tgt)
        | not disjointBranches -> declineWith overlapReason
        | otherwise -> case tokenProof r tgt of
            Left reason -> declineWith reason
            Right proven ->
              let jid = joinIdFor junction
                  claimed = Set.fromList [(e.edFrom, e.edTo) | e <- proven]
                  redirect e
                    | Set.member (e.edFrom, e.edTo) claimed = e {edTo = jid}
                    | otherwise = e
                  joinNode =
                    FlowNode
                      { nodeId = jid
                      , nodeName = ""
                      , nodeKind = Gateway ParallelGateway Unspecified
                      , nodeDoc =
                          Just
                            "every branch of the RAND must complete; each \
                            \delivers exactly one token"
                      , nodeLane = Nothing
                      , nodeMultiInstance = Nothing
                      , nodeParent = Nothing
                      , nodeLoopCollection = Nothing
                      }
               in ( nodes <> [joinNode]
                  , map redirect edges <> [plainEdge jid tgt Nothing]
                  , finds
                  )
      _ -> declineWith cannotReason
   where
    branches = map (.transTo) (defaultsOf junction)

    declineWith reason = (nodes, edges, finds <> [noJoinFinding reason])

    interiorOf r b = Set.delete r (reachFrom b)

    nodesInside interior nid =
      maybe False (`Set.member` interior) (Map.lookup nid nodeState)

    -- Edges by which one branch arrives at the join point.
    arrivalsOf r tgt b =
      let interior = interiorOf r b
       in [e | e <- edges, e.edTo == tgt, nodesInside interior e.edFrom]

    -- Exactly one unconditional arrival per branch, or the reason it failed.
    tokenProof r tgt = traverse (check . arrivalsOf r tgt) branches
     where
      check = \case
        [e] | isNothing e.edCond -> Right e
        [_] ->
          Left
            "one of its branches reaches the join through a conditional flow, \
            \which may never fire, so a parallel join could wait for a token \
            \that is never sent"
        [] -> Left "one of its branches never reaches the join point at all"
        several ->
          Left
            ( "one of its branches reaches the join by "
                <> Text.pack (show (length several))
                <> " different routes — an interrupting boundary event or a \
                   \ROR — of which at most one will fire, whereas a parallel \
                   \join would wait for every one of them"
            )

    exitsOf b = Set.filter (\s -> null (Map.findWithDefault [] s succsOf)) (reachFrom b)

    joinTarget = case map exitsOf branches of
      exits@(e : _)
        | length branches >= 2
        , all (== e) exits
        , [r] <- Set.toList e ->
            Just r
      _ -> Nothing

    -- Branch subgraphs that overlap anywhere but the join point would make the
    -- rewrite ambiguous; refuse rather than draw something we cannot justify.
    disjointBranches =
      let interiors = [interiorOf r b | b <- branches, r <- maybeToList joinTarget]
       in and
            [ Set.null (Set.intersection a b)
            | (i, a) <- zip [0 :: Int ..] interiors
            , (j, b) <- zip [0 :: Int ..] interiors
            , i < j
            ]

    overlapReason =
      "two of its branches share intermediate states, so which arrival belongs \
      \to which branch is ambiguous"

    cannotReason
      | length branches < 2 = "it has fewer than two branches"
      | otherwise =
          "its branches do not all stop at one common state — at least one can \
          \reach an outcome the others cannot, typically BREACH"

    -- Whether declining actually costs the reader anything depends on whether a
    -- branch can breach, so the note must not assert the same thing either way.
    someBranchBreaches =
      or
        [ s.stateType == TerminalBreach
        | b <- branches
        , sid <- Set.toList (reachFrom b)
        , s <- sg.sgStates
        , s.stateId == sid
        ]

    noJoinFinding reason =
      MkFidelityNote
        { code = "P-NOJOIN"
        , severity = Lossy
        , element = fromMaybe ("state " <> Text.pack (show junction)) (gatewayOf junction)
        , range = Nothing
        , message =
            "No converging parallel gateway was drawn for this RAND because "
              <> reason
              <> ". A join that waits for a token nothing will send is a \
                 \deadlock, which is worse than an undrawn conjunction."
        , lost =
            "the conjunction as a drawn gateway"
              <> if someBranchBreaches
                then
                  " — and do not assume it survives implicitly. An instance does \
                  \end only once every token is consumed, but a branch here can \
                  \reach BREACH, whose error end abandons its siblings rather \
                  \than waiting for them."
                else
                  ". No branch here can breach, so every token is still \
                  \consumed before the instance ends and the conjunction does \
                  \hold — it is simply not drawn."
        }

  ------------------------------------------------------------------
  -- Lanes
  ------------------------------------------------------------------

  -- 'nubOrd' keeps first occurrences, so lane order is source order.
  parties :: [Text]
  parties = nubOrd [p | n <- allNodes, Just p <- [n.nodeLane]]

  -- A lane partitions the flow elements of the process it sits in, and a node
  -- inside a 'MultiInstanceScope' is one level down. Naming it from the outer
  -- laneSet is a reference across a boundary the notation does not have; the
  -- XSD would not catch it, because flowNodeRef is a bare IDREF. See
  -- @P-FORK-LANES@, which tells the reader what the file therefore does not say.
  laneable :: [FlowNode]
  laneable = [n | n <- allNodes, isNothing n.nodeParent]

  unassigned :: [Text]
  unassigned = [n.nodeId | n <- laneable, isNothing n.nodeLane]

  lanes :: [BpmnLane]
  lanes
    | null parties = []
    | otherwise = partyLanes <> defaultLane
   where
    -- A party whose every node moved inside a scope has no flow elements left
    -- at this level, and an empty band is worse than no band: it draws a lane
    -- for a party the diagram no longer shows doing anything, which reads as
    -- "this party has nothing to do" rather than "their act is drawn one level
    -- down". @P-FORK-LANES@ is what tells the reader the difference.
    partyLanes =
      [ BpmnLane
        { laneId = "Lane_" <> Text.pack (show i) <> "_" <> ncName p
        , laneName = p
        , laneNodes = members
        }
      | (i, p) <- zip [1 :: Int ..] parties
      , let members = [n.nodeId | n <- laneable, n.nodeLane == Just p]
      , not (null members)
      ]
    defaultLane =
      [ BpmnLane
        { laneId = "Lane_unassigned"
        , laneName = "(unassigned)"
        , laneNodes = unassigned
        }
      | not (null unassigned)
      ]

  collab
    | null lanes = Nothing
    | otherwise =
        Just
          Collaboration
            { collabId = "Collaboration_" <> slug
            , participantId = "Participant_" <> slug
            , participantName = sg.sgName
            }

  ------------------------------------------------------------------
  -- Layout
  ------------------------------------------------------------------

  diagram =
    layoutDiagram
      LayoutInput
        { liPlaneOf = maybe processId (.collabId) collab
        , liPool = fmap (.participantId) collab
        , liLanes = lanes
        , liNodes = allNodes
        , liFlows = allFlows
        }

  ------------------------------------------------------------------
  -- Findings
  ------------------------------------------------------------------

  findings =
    concat [c.scFindings | (_, c) <- chains]
      <> joinFindings
      <> multiHenceFindings
      <> junctionObligationFindings
      <> cycleFindings
      -- Before the two process-wide notes, so the element-level notes stay
      -- together: this one is about an end event, and F2/F5 are about the whole
      -- diagram. It cannot go back where it was built before — in the chain pass,
      -- next to its barrier's own notes — because the element it names is not
      -- known until every node pass has run.
      <> barrierBreachFindings
      <> [bearerFinding | not (null parties)]
      <> [ruleVersionFinding]
      <> scopeFindings
      & retargetToScope
      & dedupNotes

  -- @F6@: ONE note per breach end event, built here and not in the chain pass,
  -- because every fact it needs is a fact about the EMITTED FILE. See
  -- 'quantifiedBreachNote' for the three ways the earlier version was wrong, all
  -- of them a consequence of predicting those facts from the state graph instead.
  --
  --  * WHICH ELEMENT: read off the flow leaving the @LEST@ arm's own source, so
  --    it is an id the file really has. Outside a fork that is @End_\<state\>@, as
  --    before; inside one the terminal has been absorbed and the arm points at
  --    the scope's throwing end instead.
  --  * HOW MANY NOTES: one per element. Two barriers whose arms converge on one
  --    end event are one loss with two causes, not two losses.
  --  * SHARED WITH WHAT: counted on the flows INTO that element, and the other
  --    arms are named, with the lane each sits in.
  barrierBreachFindings :: [FidelityNote]
  barrierBreachFindings =
    concat
      [ quantifiedBreachNote elt own others
      | (elt, srcs) <- Map.toList barrierBreachArms
      , let mine = Set.fromList srcs
      , let (own, others) = armsInto elt mine
      ]

  -- The barrier states whose @LEST@ reaches @BREACH@, grouped by the end event
  -- their arms actually reach, each carrying the sources of its own arms so those
  -- are not reported as somebody else's.
  barrierBreachArms :: Map Text [Text]
  barrierBreachArms =
    Map.fromListWith
      (<>)
      [ (elt, [src])
      | s <- sg.sgStates
      , let sid = s.stateId
      , Just ob <- [henceOf sid <|> lestOf sid]
      , isBarrierLabel ob.transLabel
      , isJust (taskOf sid)
      , Just lestT <- [lestOf sid]
      , typeOfState lestT.transTo == Just TerminalBreach
      , Just src <- [breachArmSource sid]
      , Just elt <- [breachArmTarget sid src lestT.transTo]
      ]

  -- Where a state's @LEST@ arm LEAVES. 'raceArms' is the one place that choice is
  -- made — a prohibition's breach leaves the task and its compliance the boundary,
  -- every other modal the other way round — so asking it here is what keeps this
  -- from disagreeing with the flow that was drawn.
  breachArmSource :: StateId -> Maybe Text
  breachArmSource sid =
    snd
      ( raceArms
          ((henceOf sid <|> lestOf sid) >>= (.transLabel.labelModal))
          (taskOf sid)
          (boundaryOf sid)
      )

  -- The element that arm ends at, in the emitted file. One outgoing flow is the
  -- unambiguous case and is every case in the corpus. Where the source has
  -- several, the original terminal name settles it if it survived; otherwise this
  -- returns Nothing and NO note is filed, because a note naming an element the
  -- file does not have is worse than a missing note — a reader cannot even tell it
  -- is wrong.
  breachArmTarget :: StateId -> Text -> StateId -> Maybe Text
  breachArmTarget _sid src terminal =
    case nubOrd [f.flowTo | f <- allFlows, f.flowFrom == src] of
      [sole] -> Just sole
      targets
        | orig `elem` targets -> Just orig
        | otherwise -> Nothing
   where
    orig = "End_" <> Text.pack (show terminal)

  -- Every arm into an element, split into this note's own barrier arms and the
  -- rest, with the lane of each. A boundary event carries its host's lane, so
  -- this names the party whose promise the arm belongs to.
  --
  -- Both halves are reported, and the OWN half is why: two barriers converging on
  -- one breach end are ONE note, and a note saying \"the whole group's\" over an
  -- event two groups reach is the same overclaim as saying it over an event a
  -- single party also reaches. Measured 2026-09-21 on a probe of two RAND'd
  -- barriers: one element, two arms, both of them a group's.
  armsInto :: Text -> Set Text -> ([(Text, Maybe Text)], [(Text, Maybe Text)])
  armsInto elt mine =
    partition (\(src, _) -> Set.member src mine) $
      [ (src, laneOf src)
      | src <- nubOrd [f.flowFrom | f <- allFlows, f.flowTo == elt]
      ]
   where
    laneOf n = listToMaybe [ln | x <- allNodes, x.nodeId == n, Just ln <- [x.nodeLane]]

  -- Two notes that are equal in every field render as two IDENTICAL blocks in
  -- the report, which tells a reader nothing the first one did not, and makes a
  -- count of the notes wrong. They were not hypothetical: a note keyed on a
  -- TERMINAL rather than on the state that reaches it is filed once per reaching
  -- state, so two barriers whose @LEST@ arms converge on one breach end filed
  -- @F6@ twice, byte for byte (measured 2026-09-21 on a probe:
  -- @grep -c '\[F6\] lossy — End_3'@ was 2, against exactly one
  -- @endEvent id=\"End_3\"@ in the XML).
  --
  -- __That is no longer what makes @F6@ single__, and the distinction matters if
  -- this is ever edited: 'barrierBreachFindings' now files one note per END EVENT,
  -- so the repeat does not arise. A dedup that HIDES a double emission is a
  -- backstop, not a fix — it would have gone on hiding the same defect for any
  -- note whose two copies happened to differ in a word. This stays as the backstop
  -- it is.
  --
  -- Deduplicating on the WHOLE note, not on @(code, element)@: two notes that
  -- differ in a word are two different things to tell the reader, and collapsing
  -- them would be a silent edit. Only an exact repeat is dropped, which by
  -- construction cannot change what the report says. First occurrence wins, so
  -- emission order — the thing 'addNote' is careful about — is preserved.
  dedupNotes :: [FidelityNote] -> [FidelityNote]
  dedupNotes = go []
   where
    go _ [] = []
    go seen (n : ns)
      | n `elem` seen = go seen ns
      | otherwise = n : go (n : seen) ns

  -- A note about the multi-instance activity has to name the element that
  -- carries the marker. @P-CAST@ is built in the chain pass, against the task,
  -- and for a fork the marker and the collection end up on the SCOPE — so the
  -- note pointed a reader at an element where neither is. Re-pointed once the
  -- nesting is known, which is the only place it can be.
  retargetToScope :: [FidelityNote] -> [FidelityNote]
  retargetToScope = map go
   where
    parentOf =
      Map.fromList [(n.nodeId, pid) | n <- allNodes, Just pid <- [n.nodeParent]]
    go note
      | note.code `elem` ["P-CAST"]
      , Just pid <- Map.lookup note.element parentOf =
          note {element = pid}
      | otherwise = note

  ------------------------------------------------------------------
  -- Shapes the types permit that today's extractor cannot reach
  ------------------------------------------------------------------

  -- 'L4.StateGraph' currently emits at most one @HENCE@ and one @LEST@ per
  -- state, never a junction that is also an obligation, and never a back edge.
  -- The /types/ permit all three, and this module is written against the types,
  -- not against one afternoon's extractor. Each of the three lowers to
  -- something that reads as a claim the source does not make, so each is
  -- detected here and named.
  --
  -- __Detected, not rendered.__ There is no honest shape to draw instead — the
  -- whole difficulty is that BPMN's notation already spends its unconditional
  -- outgoing flows on \"and\" — so inventing one is exactly how this exporter
  -- would start lying. The note is the deliverable. It is also cheap insurance:
  -- the day someone teaches the extractor a new shape, the report says what
  -- happened instead of the diagram quietly saying something else.

  -- Two @HENCE@ arms leave the /same/ task, both unconditional. BPMN reads
  -- several unconditional outgoing sequence flows as an implicit parallel split
  -- — the AND-split you get for free by drawing nothing — so a choice between
  -- continuations is drawn as \"both happen\". That is the AllOf\/OneOf
  -- confusion this whole track exists to fix, reappearing one level down where
  -- no gateway marks it.
  multiHenceFindings =
    [ MkFidelityNote
      { code = "P-MULTI-HENCE"
      , severity = Blocking
      , element = fromMaybe ("state " <> Text.pack (show s.stateId)) (taskOf s.stateId)
      , range = Nothing
      , message =
          "This state has "
            <> Text.pack (show (length hs))
            <> " HENCE transitions. All of them leave the same task with no \
               \condition on any of them, and BPMN reads several unconditional \
               \outgoing flows as an implicit parallel split — so the diagram \
               \says every continuation happens, where the source offered a \
               \choice. Only the first HENCE named the task, so the others also \
               \lost their party, action and deadline."
      , lost =
          "the choice between the continuations, and every label but the \
          \first's; an exclusive gateway would draw the choice, but nothing in \
          \the source says which arm wins, so drawing one would invent the \
          \answer"
      }
    | s <- sg.sgStates
    , let hs = [t | t <- outOf s.stateId, t.transType == HenceTransition]
    , length hs > 1
    ]

  -- A junction state contributes a diverging gateway; an obligation state
  -- contributes a task; and 'chainFlows' wires a state's own nodes in order, so
  -- a state that is both hangs the task off the gateway. The gateway then has
  -- one more outgoing arm than the junction has branches, and that extra arm is
  -- the obligation — drawn as a sibling of the branches rather than as their
  -- precondition.
  junctionObligationFindings =
    [ MkFidelityNote
      { code = "P-JUNCTION-OBLIGATION"
      , severity = Blocking
      , element = fromMaybe ("state " <> Text.pack (show s.stateId)) (gatewayOf s.stateId)
      , range = Nothing
      , message =
          "This state is both a "
            <> fanName s.stateFan
            <> " junction and an obligation, so it draws a diverging gateway \
               \and a task, and the task hangs off the gateway. The gateway \
               \therefore has one arm more than the junction has branches: \
               \under \8216all of\8217 the obligation is drawn as one more \
               \concurrent branch, under \8216one of\8217 as one more \
               \alternative. Neither is what the source says."
      , lost =
          "the obligation's place in the order — that it governs the junction \
          \rather than racing it"
      }
    | s <- sg.sgStates
    , s.stateFan /= Linear
    , any
        (\t -> t.transType == HenceTransition || t.transType == LestTransition)
        (outOf s.stateId)
    ]

  -- Some state can get back to itself. BPMN draws loops perfectly well; this
  -- LAYOUT does not, because it ranks a node by its longest path from the start
  -- and a node on a cycle has no such thing.
  cycleFindings =
    [ MkFidelityNote
      { code = "P-CYCLE"
      , severity = Lossy
      , element = processId
      , range = Nothing
      , message =
          "The state graph has a cycle ("
            <> Text.intercalate ", " (map stateNameOf onACycle)
            <> "). BPMN can draw a loop, but this layout places a node by its \
               \longest path from the start and a node on a cycle has none, so \
               \inside the loop a node further right no longer means a moment \
               \further on: the positions are wherever the relaxation ran out \
               \of fuel."
      , lost =
          "the reading that left-to-right is time, which is the only thing the \
          \horizontal axis was carrying"
      }
    | not (null onACycle)
    ]

  -- A state is on a cycle when one of its successors can get back to it.
  onACycle :: [StateId]
  onACycle =
    [ s.stateId
    | s <- sg.sgStates
    , any (Set.member s.stateId . reachFrom) (Map.findWithDefault [] s.stateId succsOf)
    ]

  stateNameOf sid =
    fromMaybe
      (Text.pack (show sid))
      (listToMaybe [s.stateName | s <- sg.sgStates, s.stateId == sid])

  bearerFinding =
    MkFidelityNote
      { code = "F2"
      , severity = Lossy
      , element = processId
      , range = Nothing
      , message =
          -- The lanes the file actually contains, not every party the graph
          -- mentions. A party whose only act moved inside a 'MultiInstanceScope'
          -- has no band at this level ('partyLanes' drops the empty one), and
          -- listing it here would send a reader looking for a lane that is not
          -- in the document. @P-FORK-LANES@ is what accounts for the difference.
          "A lane says who performs the work, where L4's PARTY says who owes \
          \the obligation, and this diagram can only show the first (lanes \
          \here: "
            <> Text.intercalate ", " [p | p <- parties, p `elem` map (.laneName) lanes]
            <> ")."
      , lost =
          "the bearer, as distinct from the performer — the two come apart \
          \whenever an agent acts for a principal"
      }

  ruleVersionFinding =
    MkFidelityNote
      { code = "F5"
      , severity = Advisory
      , element = processId
      , range = Nothing
      , message =
          "BPMN has no as-of date, so any threshold or deadline that does \
          \appear in this diagram is a value someone must remember to edit when \
          \the rule changes."
      , lost =
          "asking the same question as of a different rule date, which the L4 \
          \source can still answer"
      }

isErrorEnd :: FlowNode -> Bool
isErrorEnd n = case n.nodeKind of
  EndEvent ErrorEnd -> True
  _ -> False

isEscalationEnd :: FlowNode -> Bool
isEscalationEnd n = case n.nodeKind of
  EndEvent EscalationEnd -> True
  _ -> False

-- | Restate every gateway's @gatewayDirection@ as what its edges actually say.
--
-- @gatewayDirection@ is not a caption on a shape: BPMN 2.0 §10.5.1 Table 10.100
-- makes it a constraint the rest of the file has to satisfy, and a file whose
-- gateway declares a direction its own sequence flows contradict is malformed
-- even though no schema validator will say so — the attribute is a plain
-- enumeration in the XSD, so @bpmn-moddle@ and Xerces both wave it through.
--
-- The pass that creates a gateway cannot know the answer, because it runs
-- before any edge exists, and 'addJoin' moves edges afterwards. Guessing there
-- is what shipped @regcf-reporting.bpmn@ with @Diverging@ on a gateway holding
-- two incoming flows: the @HENCE \<this rule\>@ renewal loop hands the fan-out
-- gateway a second arrival, and a guess made one pass earlier had no way to
-- learn about it.
--
-- So the only place this can be decided correctly is here, once 'allFlows' is
-- final. It is total: every gateway is rewritten, so no earlier guess survives.
withGatewayDirections :: [SequenceFlow] -> [FlowNode] -> [FlowNode]
withGatewayDirections flows = map redirect
 where
  incoming = tally (.flowTo)
  outgoing = tally (.flowFrom)

  tally :: (SequenceFlow -> Text) -> Map Text Int
  tally f = Map.fromListWith (+) [(f fl, 1) | fl <- flows]

  arity m nid = Map.findWithDefault 0 nid m

  redirect n = case n.nodeKind of
    Gateway kind _ ->
      n
        { nodeKind =
            Gateway kind (gatewayFlowFor (arity incoming n.nodeId) (arity outgoing n.nodeId))
        }
    _ -> n

-- | The direction BPMN 2.0 §10.5.1 Table 10.100 permits for a gateway with this
-- many incoming and outgoing sequence flows.
--
-- @Diverging@ requires multiple outgoing and forbids multiple incoming;
-- @Converging@ is its mirror; a gateway with multiple of both is @Mixed@ (which
-- §10.5.2 permits, whatever any one engine makes of it); and a gateway with
-- multiple of neither can only be @Unspecified@, the XSD default, since the
-- other three all /require/ a multiplicity it does not have.
--
-- @Mixed@ stays emitted even though jBPM rejects the value (@unable to parse
-- xml : … Unknown gateway direction: Mixed@), because avoiding the /value/
-- cannot buy acceptance of the /shape/: all four attribute values were run
-- against @regcf-reporting.bpmn@'s 2-in\/3-out gateway on 2026-08-01
-- (jbpm-bpmn2 7.74.1.Final, @etc\/check-bpmn-kie.sh@) and all four are
-- rejected — @Unspecified@ with @Unknown gateway direction: Unspecified@,
-- @Diverging@ with @cannot have more than one incoming connection!@,
-- @Converging@ with @cannot have more than one outgoing connection!@. jBPM
-- implements a gateway as either a split or a join, chosen by this attribute,
-- and has no node for a gateway that is both; only a structural rewrite
-- (splitting the node into a converging→diverging pair) could satisfy it, and
-- that is not attribute-level work. Meanwhile @Mixed@ is the one value
-- @etc\/check-bpmn-soundness.mjs@ can hold against the edges — @Unspecified@
-- it skips — so the truthful value is also the checkable one. See
-- @specs\/todo\/lexipedia-superset\/PROCESS-TRACK.md@ §8.1 class (a) and
-- @jl4\/examples\/bpmn\/unsound\/README.md@.
gatewayFlowFor :: Int -> Int -> GatewayFlow
gatewayFlowFor ins outs = case (ins > 1, outs > 1) of
  (True, True) -> Mixed
  (True, False) -> Converging
  (False, True) -> Diverging
  (False, False) -> Unspecified

-- | A sequence flow before it has an id. Ids are assigned last, after the join
-- pass has finished moving targets around and the wiring pass has finished
-- inserting nodes in front of gateways.
--
-- A record rather than the tuple it used to be, because it grew a second
-- @Maybe Text@ and two adjacent optional strings of different meanings is a
-- footgun a field name costs nothing to remove.
data Edge = MkEdge
  { edFrom :: !Text
  , edTo :: !Text
  , -- | the @conditionExpression@ to emit
    edCond :: !(Maybe Text)
  , -- | @documentation@: the L4 guard text, where 'edCond' has replaced it
    edDoc :: !(Maybe Text)
  }
  deriving stock (Eq, Show)

-- | An edge carrying whatever guard the source graph gave it, with no
-- documentation — the shape every edge had before the DMN wiring existed.
plainEdge :: Text -> Text -> Maybe Text -> Edge
plainEdge src tgt cond =
  MkEdge {edFrom = src, edTo = tgt, edCond = cond, edDoc = Nothing}

-- | A guarded gateway that resolved to a DMN decision: the call to make, and
-- one condition per outgoing arm, in arm order.
data WiredGateway = MkWiredGateway
  { wgCall :: DmnCall
  , wgConds :: [Text]
  , -- | @"verdict"@ or @"guard"@ — which of §8.3's two shapes matched, for the
    -- fidelity note. A reader who is told only "wired" cannot tell whether the
    -- arms compare against an enumerated answer or test a boolean, and those
    -- discharge different amounts of @P-BRANCHGUARD@.
    wgShape :: Text
  }
  deriving stock (Eq, Show)

-- | What a @businessRuleTask@'s @\<documentation\>@ says.
--
-- The engine reads the three @dataInput@s; a person reads this. It names the
-- element id as well as the decision, because the id is what a reader searches
-- the sibling @.dmn@ for and it is not otherwise anywhere in the BPMN file.
decideDoc :: DmnCall -> Text
decideDoc c =
  "Delegated to the DMN decision \8216"
    <> c.dmcLabel
    <> "\8217 (id "
    <> c.dmcElementId
    <> ") in model \8216"
    <> c.dmcModel
    <> "\8217. The gateway's outgoing flows test this decision's answer; the L4 \
       \guard each of them came from is on the flow itself."

-- | The nodes one state contributes, in drawing order.
data StateChain = StateChain
  { scNodes :: [FlowNode]
  , scBoundary :: Maybe FlowNode
  , scFindings :: [FidelityNote]
  }

--------------------------------------------------------------------------------
-- Labels
--------------------------------------------------------------------------------

fanGateway :: FanKind -> GatewayKind
fanGateway = \case
  AllOf -> ParallelGateway
  _ -> ExclusiveGateway

fanName :: FanKind -> Text
fanName = \case
  AllOf -> "all of"
  OneOf -> "one of"
  Ends -> "until"
  Linear -> ""

-- | The gateway's own @\<documentation\>@. A @OneOf@ junction is a @ROR@, an
-- @IF@ or a @CONSIDER@, and only the first is the obliged party's choice; the
-- wording for an @IF@ is left as it was (it says @ROR@, which is wrong, and is
-- pinned by the goldens), and a @CONSIDER@ gets its own, since this change is
-- what puts one on the page.
--
-- A @CONSIDER@'s says "exactly one arm applies" only when its arms end in a
-- catch-all, which is what makes that true; without one it says what is true
-- either way (the second review, R1).
fanDoc :: Maybe Text -> Bool -> FanKind -> Text
fanDoc construct exhaustive = \case
  AllOf -> "RAND: every branch is entered"
  OneOf
    | construct == Just "CONSIDER", exhaustive ->
        "CONSIDER: exactly one arm applies, the one the value matches"
    | construct == Just "CONSIDER" ->
        "CONSIDER: the arm the value matches applies; the arms may or may not cover every value"
    | otherwise -> "ROR: exactly one branch is entered"
  Ends -> "UNTIL or EXPIRES: the part runs until it is ended"
  Linear -> ""

modalWord :: DeonticModal -> Text
modalWord = \case
  DMust -> "MUST"
  DMay -> "MAY"
  DMustNot -> "SHANT"
  DDo -> "DO"

-- | The task's label. The modal keyword is kept in the /name/ deliberately:
-- BPMN cannot draw the difference between an obligation and a permission, so
-- the only place the distinction can survive at all is the text. See
-- @F1@ — this mitigates the loss, it does not repair it.
taskName :: TransitionLabel -> Text
taskName l = case l.labelModal of
  Nothing -> nonEmpty' l.labelAction
  Just m -> modalWord m <> " " <> nonEmpty' l.labelAction
 where
  nonEmpty' t = if Text.null (Text.strip t) then "(unnamed action)" else t

-- | For a prohibition, completing the task /is/ the violation, which is the
-- opposite of what an activity normally means. Say so on the element, since the
-- notation cannot.
taskArmNote :: Maybe DeonticModal -> Text
taskArmNote (Just DMustNot) =
  " \8212 completing this activity means the prohibited act was performed, which is the LEST arm"
taskArmNote _ = ""

-- | The source rule, restated for @\<documentation\>@.
--
-- An @EVERY@ subject already begins with its own keyword, so it is not
-- prefixed @PARTY@; and its join line is part of the rule, so it is restated
-- too — it is the one clause that says whether what follows fires once or
-- once per member.
restateRule :: TransitionLabel -> Text
restateRule l =
  Text.intercalate " " $
    catMaybes
      [ fmap subjectWords l.labelParty
      , fmap modalWord l.labelModal
      , Just l.labelAction
      , fmap ("AFTER " <>) l.labelOpening
      , fmap closingClause l.labelDeadline
      , fmap ("PROVIDED " <>) l.labelGuard
      , joinWords <$> (l.labelQuantifier >>= (.quantJoin))
      ]
 where
  subjectWords p = case l.labelQuantifier of
    Just _ -> p
    Nothing -> "PARTY " <> p

-- | The window's closing edge as a clause: a @WITHIN@'s label is its body,
-- a @BEFORE@'s carries its own keyword ('L4.StateGraph.extractDeonton'), and
-- the join line's deadline is rendered the same way, so a date is never
-- restated as a duration.
closingClause :: Text -> Text
closingClause d
  | "BEFORE " `Text.isPrefixOf` d = d
  | otherwise                     = "WITHIN " <> d

-- | A join line as the source spells it.
joinWords :: JoinLabel -> Text
joinWords j =
  ( case j.joinKind of
      Barrier th -> "ONCE " <> th
      Fork -> "UPON EACH"
  )
    <> maybe "" ((" " <>) . closingClause) j.joinDeadline

-- | What the @\<documentation\>@ of an @EVERY@'s task adds after the restated
-- rule: what the multi-instance marker means here, and — for a fork — what it
-- cannot mean.
--
-- The barrier sentence is gated on the modal, because the completion rule of
-- a multi-instance activity is the barrier only for an obligation. It was
-- once emitted unconditionally, on a @SHANT@ whose drawing exonerated a
-- breach and on a @MAY@ whose drawing manufactured a duty; an assurance in the
-- same breath as the report is the failure mode the report exists to prevent.
quantifierDoc :: TransitionLabel -> Text
quantifierDoc l = case l.labelQuantifier of
  Nothing -> ""
  Just q ->
    " \8212 one instance per member of the cast, each bound to \8216"
      <> q.quantVar
      <> "\8217; the cast is fixed only when the rule runs, so the activity \
         \carries no cardinality (P-CAST)."
      <> case (.joinKind) <$> q.quantJoin of
        Nothing -> ""
        Just (Barrier th) -> case l.labelModal of
          Just DMustNot ->
            " ONCE " <> th <> ": for a prohibition one member's act is the \
            \breach, so the activity completes on the FIRST instance to \
            \complete (completionCondition nrOfCompletedInstances >= 1) and \
            \its completion is the LEST arm."
          Just DMay ->
            " ONCE " <> th <> ": what follows arises only if every member \
            \exercises the permission; a member whose permission lapses ends \
            \the rule as fulfilled with nothing following, which is where the \
            \timer on this activity routes."
          _ ->
            " ONCE " <> th <> ": the outgoing flow fires once, when every \
            \instance has completed \8212 which is what a parallel multi-instance \
            \activity's completion means, so this barrier is drawn faithfully."
        Just Fork ->
          " UPON EACH: what follows fires once per member, as that member \
          \completes. Everything after this act is drawn INSIDE a multi-instance \
          \sub-process, so each member gets their own copy of it and their own \
          \deadline; the box, not this task, carries the multi-instance marker. \
          \What the enclosure adds and the rule does not have is a \
          \synchronisation at the end of the box (P-FORK-JOIN)."

-- | How an @EVERY@'s activity completes. Keyed on the MODAL as well as on the
-- quantifier: the positional pattern in 'L4.StateGraph.extractDeonton' guards
-- against a field going unread, and nothing guards the modal × join product
-- but this function and the goldens cut per cell from
-- @jl4\/examples\/bpmn\/modals.l4@.
multiInstanceFor :: TransitionLabel -> Maybe MultiInstance
multiInstanceFor l = case l.labelQuantifier of
  Nothing -> Nothing
  Just _ -> Just $ case l.labelModal of
    Just DMustNot -> CompleteOnFirst
    _ -> CompleteWhenAll

-- | Is this obligation's join line a fork?
--
-- Read off the label rather than passed down, because the notes that need it
-- are built in the chain pass, before 'addForkScope' has decided anything.
isForkLabel :: TransitionLabel -> Bool
isForkLabel l = case l.labelQuantifier >>= (.quantJoin) of
  Just j -> case j.joinKind of Fork -> True; Barrier _ -> False
  Nothing -> False

-- | The cast word, or a neutral one when the @EVERY@ is bare.
--
-- \"member\" rather than a guess at the party type's name: `EVERY p` ranges over
-- every value of the party type and names no subset, so there is no word to
-- borrow.
castWords :: Quantifier -> Text
castWords q = fromMaybe "member" q.quantCast

-- | The collection a multi-instance activity loops over, when the rule gives
-- something to name it after.
--
-- Emitted whenever the @EVERY@ has an @IN@ roll — and named for the RULE, not
-- for the roll. @loopDataInputRef@ names a process variable and the file claims
-- nothing about its contents, which is only true while the name does not imply
-- an answer. The roll is not the cast (see 'L4.StateGraph.quantCast'): a roll
-- of three can arm a cast of two, so a variable called @everyone@ invites
-- seeding it with the roll and turns \"supply this\" into a false statement of
-- who is bound. @\<rule\>_cast@ cannot be seeded by reflex, and @P-CAST@ says in
-- prose what belongs in it.
--
-- With no @IN@ roll there is nothing to point at: the cast is every value of
-- the party type, which is a set the source never enumerates.
-- The name carries the member VARIABLE as well as the rule, because a rule can
-- hold more than one @EVERY@ — @EVERY d IN board … HENCE (EVERY s IN
-- shareholders …)@ — and a name derived from the rule alone gave both of them
-- one variable. The file stayed well formed and an engine would have armed both
-- casts from one list, while the two @P-CAST@ notes named two different rolls
-- for it. Nothing checked that, and no corpus file has the shape; found by
-- review, 2026-09-19.
--
-- Still not named for the roll: @\<rule\>_\<var\>_cast@ says which binder it
-- fills, not what goes in it.
loopCollectionFor :: Text -> Quantifier -> Maybe LoopCollection
loopCollectionFor ruleName q = do
  _ <- q.quantRoll
  pure
    LoopCollection
      { loopVariable = ncName ruleName <> "_" <> ncName q.quantVar <> "_cast"
      , loopItem = q.quantVar
      }

-- | The boundary event's name — the words a reader sees on the diagram, with no
-- @\<documentation\>@ open.
--
-- The fallback is the @LEST@ edge's own label, which
-- 'L4.StateGraph.lestArmWording' derives from the modal and the deadline. For
-- every modal but one that is exactly the right caption, and this function
-- simply uses it.
--
-- __The prohibition clause below is not a correction of that label.__ It is
-- there because on a @SHANT@ this boundary event is a /different arm/ from the
-- @LEST@ edge it was built out of: 'raceArms' sends the timer to __HENCE__,
-- because for a prohibition the deadline expiring with the act not performed is
-- compliance. So the boundary is named after an event the state graph gives no
-- caption to — the @LEST@ edge's caption belongs to the task, not to this node.
-- Borrowing it here would draw the compliance arm labelled \"violation\", which
-- is the same falsehood in a smaller font.
--
-- This was checked rather than argued: deleting the clause leaves
-- @offering.bpmn@'s two prohibition boundaries reading \"after P30D\" and
-- \"after P365D\", dropping the \", not performed\" that says which arm they
-- are, and renames the untimed one to \"violation\". See smucclaw\/l4-ide#927,
-- which proposed the deletion on the theory that it was compensating for a
-- modal-blind label; it was not.
--
-- The deadline is passed separately from the trigger because a boundary event
-- has one either way: with no @WITHIN@ at all, 'boundaryTrigger' still emits a
-- conditional trigger, and naming that one \"deadline passes\" would assert a
-- deadline the rule does not have — the same rule 'L4.StateGraph.lestArmWording'
-- follows on the other arm. With no @WITHIN@ this arm has no trigger at all,
-- which is what 'L4.StateGraph.noTriggerWording' says; the name and the
-- condition ('fallbackCondition') must agree on that, because they sit on the
-- same element and a reader who opens one has already read the other.
triggerName :: Maybe DeonticModal -> Maybe Text -> BoundaryTrigger -> Text -> Text
triggerName (Just DMustNot) mDue trigger _ = case trigger of
  TimerAfter iso -> "after " <> iso <> ", not performed"
  WhenCondition _
    | isJust mDue -> "deadline passes, not performed"
    -- No WITHIN: the compliance arm this node draws is reached by the deadline
    -- passing, and there is no deadline. Measured — @SHANT smoke LEST …@ with
    -- no WITHIN, run to @WAITUNTIL 1000@, leaves the prohibition standing as a
    -- residual and never reaches HENCE. This used to read "the act is not
    -- performed", naming an event that never fires.
    | otherwise -> noTriggerWording
  CatchEscalation -> escalationCatchName
triggerName _ _ trigger fallback = case trigger of
  TimerAfter iso -> "after " <> iso
  WhenCondition _ -> if Text.null (Text.strip fallback) then "otherwise" else fallback
  CatchEscalation -> escalationCatchName

-- | The caption on the escalation boundary of a 'MultiInstanceScope'.
--
-- It is deliberately NOT one member's wording. Every arm this function
-- otherwise names belongs to a single obligation — \"after P7D\", \"violation\" —
-- because outside a scope there is one. This node is attached to the group and
-- fires once per instance that throws, so a caption naming a member would be
-- read as naming THE member, and there is no such member: the boundary cannot
-- tell you which tenant breached, only that one did. Saying less is the only
-- thing available that is true.
--
-- The same shortfall on the top-level arm is what every-each reported for the
-- barrier: a quantified breach ends in the one shared @Error_breach@, which
-- names no party either.
escalationCatchName :: Text
escalationCatchName = "a member breached"

-- | Which node each arm of the obligation leaves from: @(HENCE source, LEST
-- source)@, given the task and the deadline's boundary event.
--
-- __For a prohibition the two arms are raced the other way round.__ An
-- interrupting boundary event is a race between \"the activity completed\" and
-- \"the trigger fired\", and for @SHANT@ the L4 runtime races them like this
-- (@L4.EvaluateLazy.Machine@):
--
-- * the deadline expires with the act not performed ⇒ /\"Prohibition was
--   RESPECTED\"/ ⇒ __HENCE__;
-- * the act is performed ⇒ /\"Prohibition violated\"/ ⇒ __LEST__.
--
-- So the timer leads to the fulfilment arm and the task's own completion —
-- which is what performing the forbidden act /is/ — leads to the breach arm.
-- Wiring it the obvious way round, as this exporter originally did, draws a
-- diagram that says \"wait long enough and you are in breach\" when the rule
-- says the opposite. Nothing about this needs a fidelity note: BPMN expresses
-- the race natively, and confessing a loss that did not occur would be its own
-- kind of inaccuracy.
--
-- Every other modal reaches LEST by the deadline running out, so for them the
-- obvious wiring is the correct one.
raceArms ::
  Maybe DeonticModal ->
  -- | the task
  Maybe Text ->
  -- | the deadline's boundary event, if any
  Maybe Text ->
  (Maybe Text, Maybe Text)
raceArms (Just DMustNot) task bnd = (bnd <|> task, task)
raceArms _ task bnd = (task, bnd)

-- | Documentation for the deadline's boundary event, which for a prohibition
-- marks compliance rather than failure.
--
-- The no-@WITHIN@ rows do not describe a deadline, because there is not one.
-- Three of the four modals reach this node only by the clock running out, so
-- with no @WITHIN@ the node is drawn (BPMN needs somewhere for the arm to leave
-- from) but nothing can ever trigger it — see 'L4.StateGraph.noTriggerWording'
-- for the trace. Saying \"the deadline passes\" there was a straightforward
-- falsehood; a @\<documentation\>@ string is the one place with room to say why
-- the node is inert instead.
boundaryDoc :: Maybe DeonticModal -> Maybe Text -> Text
boundaryDoc (Just DMustNot) (Just d) =
  "the deadline passes "
    <> parenthesised d
    <> " with the prohibited act not performed: the prohibition is respected, so this is the HENCE arm"
 where
  -- an applied duration arrives already bracketed ('L4.StateGraph.edgeText'),
  -- and "(( … ))" is not what a reader should see
  parenthesised x
    | oneGroup x = x
    | otherwise = "(" <> x <> ")"
  oneGroup x = case Text.unpack x of
    '(' : rest -> closesAtEnd (1 :: Int) rest
    _ -> False
  closesAtEnd 0 cs = null cs
  closesAtEnd _ [] = False
  closesAtEnd n (c : cs) = case c of
    '(' -> closesAtEnd (n + 1) cs
    ')' -> closesAtEnd (n - 1) cs
    _ -> closesAtEnd n cs
boundaryDoc (Just DMustNot) Nothing =
  "the prohibition is respected once its deadline passes with the act not \
  \performed, so this is the HENCE arm — but the rule sets no WITHIN, so \
  \nothing reaches it: a prohibition with no deadline is discharged by neither \
  \the clock nor the act"
-- A permission is not an obligation and does not fail to be discharged: it
-- LAPSES, and the rule then ends fulfilled. Before 2026-09-17 a bare permission
-- never reached this function — L4.Bpmn.Lower synthesised its own timer node
-- with its own wording — so the sentence below only had to cover the other
-- modals. Now that L4.StateGraph draws the lapse as a real LEST edge, this is
-- the node that carries it, and it has to say so.
--
-- Both equations below carry the BEFORE guard, because a BEFORE label supplies
-- its OWN preposition ('closingClause'): "not exercised BEFORE date", never
-- "not exercised within BEFORE date" (adversarial pass of 2026-09-16, G8). The
-- guard and the permission wording arrived on separate branches and are both
-- needed — taking either side of that merge alone would have restored the other
-- one's defect.
boundaryDoc (Just DMay) (Just d)
  | "BEFORE " `Text.isPrefixOf` d =
      "the permission lapses: it is not exercised " <> d <> ", so the rule ends fulfilled"
  | otherwise =
      "the permission lapses: it is not exercised within " <> d <> ", so the rule ends fulfilled"
boundaryDoc (Just DMay) Nothing =
  "the permission would lapse when its deadline passed unexercised — but the \
  \rule sets no WITHIN, so nothing reaches this arm"
boundaryDoc _ (Just d)
  | "BEFORE " `Text.isPrefixOf` d = "LEST: the obligation is not discharged " <> d
  | otherwise                     = "LEST: the obligation is not discharged within " <> d
boundaryDoc _ Nothing =
  "LEST: the obligation is not discharged — but the rule sets no WITHIN, and \
  \for every modal but SHANT this arm is reached only by the deadline passing, \
  \so nothing reaches it"

--------------------------------------------------------------------------------
-- Deadlines
--------------------------------------------------------------------------------

-- | Choose the boundary event's trigger, and say what it cost.
boundaryTrigger ::
  BpmnOptions ->
  -- | the obligation's modal, which decides /which arm/ this node is: for a
  -- @SHANT@ 'raceArms' puts it on HENCE, so it must not be given the LEST
  -- edge's caption. See 'fallbackCondition'.
  Maybe DeonticModal ->
  Text ->
  -- | the LEST edge's own label — 'L4.StateGraph.lestArmWording', e.g.
  -- @timeout@, @violation@, @lapses@
  Text ->
  -- | the same @WITHIN@, when it is a calendar period written as one of the
  -- period words ('L4.StateGraph.memberDeadlinePeriod')
  Maybe CalendarPeriod ->
  -- | the obligation's @WITHIN@ text, if any
  Maybe Text ->
  (BoundaryTrigger, [FidelityNote])
boundaryTrigger opts modal elemId lestLabel mperiod = \case
  -- Time Units U1, condition 7: a period of days or weeks from the @periods@
  -- library is drawn as a timer, as a bare number is; any other period from
  -- it gets no timer and a blocking note. A word of the same spelling that
  -- some other module defines is not the library's, and falls through to the
  -- text, which no reading below turns into a timer: it prints as an
  -- application, @(days OF 2)@.
  Just raw
    | Just p <- mperiod
    , Just "periods.l4" <- libraryOf p.periodModule ->
        periodTrigger p raw
  -- The same word from a file named periods.l4 that the caller did not take
  -- for the library: said as what it is, so that the reader is sent to the
  -- file and not to the deadline, whose unit is plain to read.
  Just raw
    | Just p <- mperiod
    , "/periods.l4" `Text.isSuffixOf` (fromNormalizedUri p.periodModule).getUri ->
        ( WhenCondition raw
        , [ note
              "P-DEADLINE-PERIOD"
              Blocking
              ( "Deadline "
                  <> quoted raw
                  <> " applies `"
                  <> p.periodWord
                  <> "` from "
                  <> (fromNormalizedUri p.periodModule).getUri
                  <> ", which was not taken for the periods library, so it is \
                     \not read as a calendar period, and the boundary event \
                     \carries the text verbatim as a condition rather than a \
                     \timer. When exporting with `l4 export bpmn`, a periods.l4 \
                     \is the library only when it is the copy compiled into \
                     \`l4`, or a file in the JL4_LIBRARY_PATH folder whose text \
                     \is that copy's and whose imports are library files too, \
                     \and in either case only when it type-checks with the \
                     \modules it imports."
              )
              "the deadline as a machine-checkable timer"
          ]
        )
  Nothing ->
    ( WhenCondition (fallbackCondition modal lestLabel)
    , [ note
          "P-DEADLINE"
          Blocking
          "This LEST has no deadline, and BPMN has no untriggered boundary \
          \event, so it is drawn as a conditional boundary event rather than a \
          \timer. Nothing can fire it: for every modal but SHANT this arm is \
          \reached only by the deadline passing, and for SHANT this node is the \
          \compliance arm, which is likewise reached only by the deadline \
          \passing."
          "the trigger as something an engine could evaluate"
      ]
    )
  Just raw -> case parseDuration opts.optDeadlineUnit raw of
    Parsed iso -> (TimerAfter iso, [])
    ParsedAsDays iso ->
      ( TimerAfter iso
      , [ note
            "P-DEADLINE-UNIT"
            Advisory
            ( "Deadline "
                <> quoted raw
                <> " names no unit: a bare number after WITHIN counts days on \
                   \a #TRACE that starts at a date, and on one that starts at a \
                   \number it counts whatever that clock counts. It is read here \
                   \as days ("
                <> iso
                <> "), following the commonest convention in the corpus, where \
                   \event clocks are day counts (libraries/daydate.l4, `Day` \
                   \AKA `Date to days`). A model stamping events in abstract \
                   \ticks will need this edited."
            )
            "certainty about the unit — if this model's clock is not days, the \
            \duration needs editing"
        ]
      )
    Unparsed -> (WhenCondition raw, [unparsedNote raw])
 where
  -- The three shapes 'parseDuration' cannot read, each said as what it is
  -- (adversarial pass of 2026-09-16, R1-2: an anchored deadline used to be
  -- reported as a missing unit, which is not what is wrong with it).
  unparsedNote raw
    -- A BEFORE date (R-X5, EVERY-EACH-QUANTIFIER-SPEC §5.1.2) is an instant,
    -- not a duration with a unit to read; the label carries the keyword so
    -- this arm can see it ('L4.StateGraph.extractDeonton').
    | "BEFORE " `Text.isPrefixOf` raw =
        note
          "P-DEADLINE"
          Blocking
          ( "Deadline "
              <> quoted raw
              <> " is a date, an absolute instant, and this exporter draws a \
                 \timer only from a duration \8212 it does not compute a \
                 \timeDate from L4's calendar \8212 so the boundary event \
                 \carries the text verbatim as a condition rather than a timer."
          )
          "the deadline as a machine-checkable timer; the date survives only \
          \in the condition's text"
    -- An anchored WITHIN (R-Q7, §5.1.1): the unit may well be readable; what
    -- this exporter cannot do is resolve the anchor.
    | Just anchor <- deadlineAnchor raw =
        note
          "P-DEADLINE"
          Blocking
          ( "Deadline "
              <> quoted raw
              <> " is anchored: the duration counts from "
              <> anchor
              <> ", and this exporter does not resolve anchors \8212 not even \
                 \where the anchor is the instant this activity starts \8212 so \
                 \the boundary event carries the text verbatim as a condition \
                 \rather than a timer."
          )
          "the deadline as a machine-checkable timer; the anchor survives only \
          \in the condition's text"
    | otherwise =
        note
          "P-DEADLINE"
          Blocking
          ( "Deadline "
              <> quoted raw
              <> " is not an ISO 8601 duration and no unit could be read from \
                 \it, so the boundary event carries the text verbatim as a \
                 \condition rather than a timer carrying a duration we \
                 \invented."
          )
          "the deadline as a machine-checkable timer"
  libraryOf u = case opts.optLibraryModules of
    CompiledInLibrary  -> Text.stripPrefix "jl4-embedded:/" (fromNormalizedUri u).getUri
    LibraryModulesAt m -> Map.lookup u m
  -- Condition 7 of card U1 (EVERY-EACH-QUANTIFIER-SPEC, "U1, marked accept,
  -- option B"): days and weeks map to a timer as a bare number does, with an
  -- advisory note; months and years get no timer and a blocking note, because
  -- no engine's timer has been measured against the month-end rule. A week
  -- is drawn as seven days, @P21D@ for three, because a bare number's timer
  -- is days and XML Schema's duration has no week designator. A period of
  -- no days ends on the day it is counted from, and a timer of zero fires
  -- at once, so it gets no timer either.
  -- It matches the unit, which is plural however the word was written
  -- (@1 day@, @3 day@ and @3 days@ alike), never the word itself.
  periodTrigger p raw = case (p.periodUnit, p.periodCount) of
    (w, Just 0) | w `elem` ["days", "weeks"] ->
      ( WhenCondition raw
      , [ note
            "P-DEADLINE-PERIOD"
            Blocking
            ( "Deadline "
                <> quoted raw
                <> " is a calendar period of no days from the periods library. \
                   \L4 counts an act stamped with the date it is counted from as \
                   \in time, and a timer of zero fires at once, so the boundary \
                   \event carries the text verbatim as a condition rather than a \
                   \timer."
            )
            "the deadline as a machine-checkable timer"
        ]
      )
    ("days", Just n)  -> periodTimer raw ("P" <> Text.pack (show n) <> "D")
    ("weeks", Just n) -> periodTimer raw ("P" <> Text.pack (show (7 * n)) <> "D")
    (w, _) | w `elem` ["months", "years"] ->
      ( WhenCondition raw
      , [ note
            "P-DEADLINE-PERIOD"
            Blocking
            ( "Deadline "
                <> quoted raw
                <> " is a calendar period of "
                <> w
                <> " from the periods library. L4 counts it on the calendar, to \
                   \the same day of the month, or to the month's last day when \
                   \that month has no such day, and no engine's timer has been \
                   \measured against that rule, so the boundary event carries \
                   \the text verbatim as a condition rather than a timer."
            )
            "the deadline as a machine-checkable timer"
        ]
      )
    _ ->
      ( WhenCondition raw
      , [ note
            "P-DEADLINE-PERIOD"
            Blocking
            ( "Deadline "
                <> quoted raw
                <> " is a calendar period from the periods library whose count \
                   \is not a whole number written out, so no duration can be read \
                   \from it, and the boundary event carries the text verbatim as \
                   \a condition rather than a timer."
            )
            "the deadline as a machine-checkable timer"
        ]
      )
  periodTimer raw iso =
    ( TimerAfter iso
    , [ note
          "P-DEADLINE-PERIOD"
          Advisory
          ( "Deadline "
              <> quoted raw
              <> " is a calendar period from the periods library, drawn here as "
              <> iso
              <> ". L4 counts it only on a trace that starts at a date, in whole \
                 \days: the day it counts from is not counted, and an act stamped \
                 \with its last day's date is in time. A timer runs that many \
                 \24-hour days from the moment the activity starts, so whether an \
                 \act on the last day still beats it depends on the engine and on \
                 \when in the day the activity started."
          )
          "the period's last day as the deadline: L4 compares the act's stamp \
          \with the start of that day, and the timer fires when its time has run"
      ]
    )
  note c sev msg what =
    MkFidelityNote
      { code = c
      , severity = sev
      , element = elemId
      , range = Nothing
      , message = msg
      , lost = what
      }
  quoted t = "\8216" <> t <> "\8217"

-- | The @\<condition\>@ on a boundary event that has no deadline to time on.
--
-- For every modal but one this is the @LEST@ edge's own caption, because that is
-- the arm this node draws. A prohibition is the exception, for the same reason
-- 'triggerName' has one: 'raceArms' puts a @SHANT@'s boundary on the __HENCE__
-- arm, so the @LEST@ caption belongs to the task, not to this node. It used to
-- land here anyway, and the result was a single element whose @name@ read \"the
-- act is not performed\" and whose @condition@ read \"violation\" — the two
-- halves of one node asserting opposite arms.
--
-- The word both halves now use is 'L4.StateGraph.noTriggerWording', which is
-- also true of this node in a way \"violation\" never was: with no @WITHIN@ the
-- prohibition's compliance arm has nothing to fire it.
fallbackCondition :: Maybe DeonticModal -> Text -> Text
fallbackCondition (Just DMustNot) _ = noTriggerWording
fallbackCondition _ lestLabel
  | Text.null (Text.strip lestLabel) = "the obligation is not discharged"
  | otherwise = lestLabel

data DurationResult
  = -- | An ISO 8601 duration we could read off the text.
    Parsed Text
  | -- | A bare number, read as days under 'AssumeDays'.
    ParsedAsDays Text
  | Unparsed

-- | Turn L4 deadline text into an ISO 8601 duration.
--
-- L4's @WITHIN@ takes an expression, and 'L4.StateGraph.labelDeadline' is that
-- expression pretty-printed — usually a bare number, sometimes a whole
-- expression like @terms's defaultAfterDays@ that no amount of parsing will
-- turn into a duration, and sometimes an anchored form, @5 OF THE JOIN@,
-- whose anchor nothing here resolves ('deadlineAnchor' tells that case
-- apart, so the note can say which it met).
parseDuration :: DeadlineUnitPolicy -> Text -> DurationResult
parseDuration policy raw
  | Text.null t = Unparsed
  | isIso t = Parsed t
  | isNat t = case policy of
      AssumeDays -> ParsedAsDays ("P" <> t <> "D")
      RefuseToGuess -> Unparsed
  | Just iso <- numberWithUnit t = Parsed iso
  | otherwise = Unparsed
 where
  t = Text.strip raw

isNat :: Text -> Bool
isNat t = not (Text.null t) && Text.all isDigit t

-- | The anchor of an anchored closing edge — @WITHIN d OF anchor@ (R-Q7,
-- EVERY-EACH-QUANTIFIER-SPEC §5.1.1) — read off the label text: the words
-- after the first @OF@ that stands outside every bracket and outside every
-- backticked name.
--
-- The label is the source form ('L4.StateGraph.edgeText'), which brackets an
-- applied duration — @(f OF x) OF THE JOIN@, @(2 TIMES 7) OF THE ARMING@ —
-- so an @OF@ at bracket depth zero is the anchor and only the anchor; the
-- @OF@ of an unanchored application, @(f OF x)@, sits inside its brackets.
-- A backticked name is one word whatever it contains ('L4.Lexer' reads
-- @`days OF grace`@ as one identifier): its @OF@ is no anchor and its
-- brackets count for nothing ('labelWords'). Without that, @WITHIN `days OF
-- grace`@ was reported as anchored at @grace`@ (adversarial pass of
-- 2026-09-16, round 2, R2-SEM-2).
-- A @BEFORE@ has no anchor: it is a date, not a duration from anything.
deadlineAnchor :: Text -> Maybe Text
deadlineAnchor raw
  | "BEFORE " `Text.isPrefixOf` t = Nothing
  | otherwise = go (0 :: Int) (labelWords t)
 where
  t = Text.strip raw
  go _ [] = Nothing
  go 0 ("OF" : rest@(_ : _)) = Just (Text.unwords rest)
  go d (w : rest) = go (d + bracketDepth w) rest

-- | 'Text.words', except that a backtick-quoted identifier is one word,
-- backticks included — @(`period OF` OF 3) OF THE ARMING@ splits as @(@,
-- @`period OF`@, @OF@, @3)@, @OF@, @THE@, @ARMING@. An unpaired backtick
-- quotes to the end of the text; none reaches a label, because the lexer
-- refuses a quoted identifier with no closing backtick ('L4.Lexer').
labelWords :: Text -> [Text]
labelWords = concat . zipWith segment (cycle [False, True]) . Text.splitOn "`"
 where
  segment quoted s
    | quoted = ["`" <> s <> "`"]
    | otherwise = Text.words s

-- | How many brackets a label word opens, net; none for a backticked name.
bracketDepth :: Text -> Int
bracketDepth w
  | "`" `Text.isPrefixOf` w = 0
  | otherwise = Text.count "(" w - Text.count ")" w

-- | Already a duration: @P30D@, @PT2H@, @P1M@ …
--
-- Deliberately conservative rather than a full ISO 8601 grammar: it must start
-- with @P@, end with a unit designator, contain a digit, and contain nothing
-- else. @P30@ (no designator) is rejected, which is the point — accepting it
-- would put a string Camunda cannot parse into a @\<timeDuration\>@.
isIso :: Text -> Bool
isIso t =
  Text.isPrefixOf "P" t
    && Text.length t >= 3
    && Text.all (\c -> isDigit c || c `elem` ("PYMWDTHS" :: String)) t
    && Text.any isDigit t
    && Text.last t `elem` ("YMWDHS" :: String)

-- | @\"30 days\"@, @\"2 weeks\"@, @\"1 month\"@, @\"3 hours\"@ …
numberWithUnit :: Text -> Maybe Text
numberWithUnit t = do
  let (digits, rest) = Text.span isDigit t
  guard (not (Text.null digits))
  let unit = Text.toLower (Text.strip rest)
  designator <- lookup (Text.dropWhileEnd (== 's') unit) unitTable
  pure $ case designator of
    (True, d) -> "PT" <> digits <> d
    (False, d) -> "P" <> digits <> d
 where
  unitTable =
    [ ("second", (True, "S"))
    , ("minute", (True, "M"))
    , ("hour", (True, "H"))
    , ("day", (False, "D"))
    , ("week", (False, "W"))
    , ("month", (False, "M"))
    , ("year", (False, "Y"))
    ]

--------------------------------------------------------------------------------
-- Findings raised while building nodes
--------------------------------------------------------------------------------

-- | What a quantified breach costs: BUILT 2026-09-21, discharging the TODO this
-- comment replaced (owed by the lts-diagrams session on the blame set's merge;
-- @EVERY-EACH-QUANTIFIER-SPEC.md@ §6.1.1, @LTS-VISUALISER.md@ §4.9).
--
-- A barrier's @LEST@ fires ONCE, for the group
-- (@barrierFinish@, @L4.EvaluateLazy.Machine@), and since R-T3 the runtime hands
-- that firing a NON-EMPTY LIST of failures rather than one party: one entry per
-- failed obligation, undeduplicated, each entry naming what was failed and not
-- merely who (@Failure@, @Blame@ and @ReasonForBreach@ in
-- @L4.Evaluate.ValueLazy@). The
-- diagram has ONE end event for the whole group. BPMN has no shape for a set of
-- parties on an end event, so this is a loss of the notation — an @F@ code —
-- rather than something more Haskell could recover.
--
-- 'Lossy', not 'Blocking': the breach itself IS drawn, and drawn in the right
-- place. What is gone is who caused it.
--
-- __THREE ways this note was wrong about its ELEMENT rather than about the
-- loss__, all three found by review on 2026-09-21 with no golden covering any of
-- them. All three are answered by WHERE it is now built: 'barrierBreachFindings'
-- in 'stateGraphToBpmn' runs after every node and edge pass, so it reads the
-- emitted file rather than predicting it.
--
--  * it was keyed on the TERMINAL and built once per state that reaches it, so two
--    barriers whose @LEST@ arms converge on one breach end filed it TWICE, byte
--    for byte. It is now built once per END EVENT: the arms are collected, the
--    elements deduplicated, and one note is filed per element. 'dedupNotes' would
--    also have hidden this, and does not have to.
--  * a breach terminal is not private to the group. Under @RAND@ one operand's
--    breach is the whole contract's, and a barrier whose @HENCE@ obliges somebody
--    who can breach in turn shares the terminal too — which is
--    @tenancy-barrier@'s own shape, where @End_3@ is reached from the tenants'
--    deadline AND from the landlord's. Saying "this is where the whole group's
--    breach arrives" and stopping there told the reader that event was the
--    group's. Sharing is now counted on the EMITTED FLOWS into the element, and
--    the note names the other arms and whose lane each sits in, in both its
--    message and its @lost@ — a reader of the @lost@ line alone was told the only
--    thing hidden was which members breached, when in that file it is also
--    hidden whether a member breached at all rather than the landlord.
--  * the element id was DERIVED as @End_\<state id\>@, which is the terminal's
--    name only outside a fork's scope. A barrier nested inside a fork's @HENCE@
--    has its breach terminal absorbed by 'addForkScope' — the arm is re-pointed
--    to @EscScope_\<root\>@ and the terminal is dropped as an orphan — so the
--    shipped report named an element that is not in the file, the dangling-
--    reference class @etc\/check-bpmn-dmn-refs.mjs@ exists for. The element is
--    now read off the emitted flow leaving the @LEST@ arm's own source
--    ('raceArms'), so it cannot be a name the file does not have; where that
--    cannot be identified unambiguously, NO note is filed rather than a wrong
--    one.
--
-- __Scoped to the barrier, deliberately.__ A fork's @LEST@ fires per member, so
-- at each firing the blame is a singleton and the loss is a different one —
-- WHICH member, not which set. That loss is currently stated in prose rather
-- than as a note: 'escalationCatchName' names the boundary \"a member breached\"
-- precisely because it cannot say which, and the caption's own comment says so.
-- Whether it also deserves a note is a ruling nobody has made; filing @F6@ on a
-- fork would claim a set-shaped loss the fork does not have.
quantifiedBreachNote ::
  -- | the end event the arms reach, as the emitted file names it
  Text ->
  -- | the BARRIER arms that end there: each element and its lane
  [(Text, Maybe Text)] ->
  -- | every other arm that ends there: each element and its lane
  [(Text, Maybe Text)] ->
  [FidelityNote]
quantifiedBreachNote breachEnd ownArms others =
  [ MkFidelityNote
      { code = "F6"
      , severity = Lossy
      , element = breachEnd
      , range = Nothing
      , message =
          "This is where the whole group's breach arrives, however it arose and \
          \whoever caused it. The rule can be more specific: when a group \
          \obligation fails, the run works out which members failed and lists \
          \them \8212 one entry for each failure, so a member who failed in two \
          \ways is named twice, and each entry says what that member owed and \
          \when it was due. BPMN has no way to put a list of parties on an end \
          \event, so this diagram records that the group breached and stops \
          \there."
            <> if manyGroups
              then
                " It does not even say WHICH group: more than one group \
                \obligation in this rule ends here ("
                  <> armList ownArms
                  <> ")."
              else ""
            <> if shared
              then
                " And in this diagram it is not even only the group's: "
                  <> armList others
                  <> (if length others == 1 then " also ends" else " also end")
                  <> " at this very event, so a reader who clicks here cannot \
                     \tell that it was the group at all."
              else ""
      , lost =
          "which members breached, and how each of them did. This event looks \
          \the same whether one member fell short or all of them, so a reader \
          \of the diagram cannot tell who to chase; only the rule's own run \
          \can answer that."
            <> if manyGroups
              then
                " Nor which GROUP: the arms of "
                  <> armList ownArms
                  <> " all end here, and the event distinguishes none of them."
              else ""
            <> if shared
              then
                " And here a larger thing is hidden, which this note used to \
                \leave out: whether the group breached AT ALL. The same event \
                \is also reached from "
                  <> armList others
                  <> ", so a reader cannot tell a member's shortfall from "
                  <> whose
                  <> "."
              else ""
      }
  ]
 where
  shared = not (null others)
  manyGroups = length ownArms > 1
  -- Named as the reader will find them: the element, and whose band it sits in
  -- when the diagram has lanes at all. A boundary event takes its host's lane
  -- ('boundary' in 'stateGraphToBpmn'), so this is the party whose promise the
  -- arm belongs to.
  armList as = commaList [describeArm a | a <- as]
  describeArm (elt, mLane) = elt <> maybe "" (\ln -> " (" <> ln <> ")") mLane
  whose = case [ln | (_, Just ln) <- others] of
    [] -> "another promise's in this rule"
    lns -> "a shortfall of " <> commaList lns
  commaList [] = ""
  commaList [x] = x
  commaList [x, y] = x <> " and " <> y
  commaList (x : xs) = x <> ", " <> commaList xs

-- | Is this label a quantified obligation whose join is a BARRIER?
--
-- Not the negation of 'isForkLabel': that one answers False for a label with no
-- join at all, which is right for its callers and wrong here.
isBarrierLabel :: TransitionLabel -> Bool
isBarrierLabel l = case l.labelQuantifier >>= (.quantJoin) of
  Just j -> case j.joinKind of Barrier _ -> True; Fork -> False
  Nothing -> False

-- | What an @EVERY@ costs in BPMN, in notes that fire independently.
--
-- @P-CAST@ is 'Advisory' because the quantifier itself is drawn faithfully —
-- a parallel multi-instance activity is one act per member, all live at once
-- — and what is forfeited is a target-side capability: an engine cannot run
-- the activity until someone supplies the cardinality the source never fixed.
--
-- @P-PROHIBITION-FIRST@ is 'Advisory': the completion condition on a @SHANT@
-- is derived from the source (one act breaches), and the note exists so a
-- reader knows why this activity completes differently from its neighbours.
--
-- @P-FORK@ and @P-FORK-CANCEL@ are 'Lossy' because the drawing says something
-- the rule does not: one continuation, after the group, where the source
-- fires it per member; and every instance cancelled when the timer fires,
-- where the source lets a member who has already acted keep the continuation
-- that act spawned. The second is the fork's largest loss — an obligation
-- that arose in L4 is absent from the diagram, and the party who breached it
-- is exonerated — and it was unnamed until the review of 2026-09-15.
--
-- Both are written "the diagram says X; the rule says Y", because 'Lossy'
-- reads as "something is missing" and invites filling it in from the source,
-- whereas here the reader has to DISBELIEVE what is drawn.
--
-- @P-JOIN-DEADLINE@ fires only when the act has a deadline of its own,
-- because otherwise the join's deadline is the one on the boundary timer —
-- see 'L4.StateGraph.memberDeadline'. Under a BARRIER it is 'Lossy', for the
-- reason @P-DEADLINE-UNDRAWN@ is: a constraint the drafter wrote and the
-- runtime enforces is drawn nowhere. Under a FORK it is 'Advisory', because
-- the runtime does not enforce it either (@joinStateDue@ in Machine.hs is
-- @Nothing@ for @JoinUpon@; measured 2026-09-15, a fork with
-- @UPON EACH WITHIN 3@ and a last act on day 20 is FULFILLED): nothing is
-- lost between source and diagram, but the clause is dead in both, and the
-- reader should learn that rather than be told BPMN dropped it.
quantifierNotes :: FlowNode -> TransitionLabel -> [FidelityNote]
quantifierNotes n l = case l.labelQuantifier of
  Nothing -> []
  Just q ->
    [ MkFidelityNote
        { code = "P-CAST"
        , severity = Advisory
        , element = n.nodeId
        , range = Nothing
        , message =
            "The obligation binds every member of a cast (\8216"
              <> fromMaybe "EVERY" l.labelParty
              <> "\8217), drawn as a parallel multi-instance activity with no \
                 \loopCardinality: L4 fixes the cast only when the rule runs, so \
                 \this file cannot say how many instances there are."
              <> maybe
                ""
                ( \roll ->
                    " The activity loops over a process variable an engine must \
                    \supply. THE ROLL IS NOT THE CAST, so read this before \
                    \seeding it: the source draws from \8216"
                      <> roll
                      <> "\8217, and then narrows"
                      <> maybe
                        ""
                        (\c -> " to those built by \8216" <> c <> "\8217")
                        q.quantCast
                      <> ( if isJust q.quantFilter
                             then " and again by the WHO condition"
                             else ""
                         )
                      <> ". The variable is named for the rule and not for \8216"
                      <> roll
                      <> "\8217 for exactly that reason: seeding it with the roll \
                         \would arm instances the rule does not."
                )
                q.quantRoll
        , lost = case q.quantRoll of
            Just _ ->
              "the cardinality as something an engine could read: WHO is in \
              \the cast, which only the rule's own run can answer. The file \
              \declares the variable and loops over it, so an engine accepts \
              \it and runs it over whatever is put in it (measured \
              \2026-09-19, jbpm-bpmn2 7.74.1: compiles and completes, where \
              \the same golden without a collection was rejected outright on \
              \2026-09-15; seeded with three members the continuation fires \
              \three times). Note what an UNSEEDED run does NOT show: the \
              \collection is empty, so the activity completes at once and \
              \nothing inside it runs."
            Nothing ->
              "the cast as something an engine could read at all. This rule \
              \has no IN roll \8212 it ranges over a type, narrowed by a WHO \
              \condition \8212 so there is no list for the file to point at, \
              \and no loopDataInputRef is emitted. jbpm-bpmn2 7.74.1 rejects \
              \such a file outright (\8216ForEach has no collection \
              \expression\8217, measured 2026-09-15); supplying one means \
              \writing down a membership the source states as a predicate."
        }
    ]
      <> [ MkFidelityNote
             { code = "P-PROHIBITION-FIRST"
             , severity = Advisory
             , element = n.nodeId
             , range = Nothing
             , message =
                 "This activity completes on the FIRST instance to complete \
                 \(completionCondition nrOfCompletedInstances >= 1), not the last: \
                 \under a prohibition one member's act is the breach, so one act \
                 \has to reach the LEST arm. The condition is read off the rule, \
                 \not chosen."
             , lost =
                 "nothing the rule says; but an engine that ignores \
                 \completionCondition would wait for every member to offend"
             }
         | Just DMustNot <- [l.labelModal]
         -- NOT on a fork. 'multiInstanceFor' does say @CompleteOnFirst@ for a
         -- prohibition, but a fork's activity is the SCOPE, and 'addForkScope'
         -- clears the marker on everything it encloses — so the file contains
         -- no @completionCondition@ at all and this note described an
         -- attribute that was not there. The shape is right (each member
         -- offends severally, and completing the scope on the first act would
         -- cancel the others); it was the note that was wrong, and it
         -- contradicted the task's own @\<documentation\>@ two elements away.
         , not (isForkLabel l)
         ]
      <> [ MkFidelityNote
             { code = "P-PROHIBITION-EMPTY"
             , severity = Lossy
             , element = n.nodeId
             , range = Nothing
             , message =
                 "The diagram says: with an EMPTY cast this activity completes \
                 \at once \8212 a multi-instance activity over an empty \
                 \collection does \8212 and its completion is the breach arm, \
                 \so the rule ends BREACHED with nobody having done anything. \
                 \The rule says the opposite: an empty cast is FULFILLED, \
                 \because nobody is bound and so nothing is forbidden \
                 \(measured: startBarrier joins at its arming, and the \
                 \\8216nobody\8217 trace in ok/every/run-roll.l4 and the empty \
                 \roll in run-in.l4 both run to FULFILLED). The \
                 \completion condition is right for every non-empty cast and \
                 \inverts on the empty one, which is the case an engine reaches \
                 \first if nobody supplies the collection."
             , lost =
                 "the empty cast, which the diagram breaches and the rule \
                 \fulfils \8212 and it is REACHABLE: jbpm-bpmn2 7.74.1 runs \
                 \this file unseeded and reports ABORTED via the breach end"
             }
         | Just DMustNot <- [l.labelModal]
         , not (isForkLabel l)
         ]
      -- P-FORK and P-FORK-CANCEL used to be filed here, unconditionally, for
      -- every fork. They are now filed by 'addForkScope' and only when it has
      -- REFUSED to draw the scope, because the shape they describe is the one
      -- this exporter emits only in that case. Filing them from here would
      -- have reported a loss against a file that does not have it, which is
      -- the same class of error as not reporting one that does.
      <> [ MkFidelityNote
             { code = "P-JOIN-DEADLINE"
             , severity = case j.joinKind of Barrier _ -> Lossy; Fork -> Advisory
             , element = n.nodeId
             , range = Nothing
             , message = case j.joinKind of
                 Barrier _ ->
                   "The join line's own deadline \8216"
                     <> jd
                     <> "\8217 is not drawn: the boundary timer carries the act's \8216"
                     <> ad
                     <> "\8217, which is what expires a member, and this exporter draws \
                        \one timer per obligation. The rule does enforce it: a barrier \
                        \fails when it has passed and not everyone is done."
                 Fork ->
                   "The join line's own deadline \8216"
                     <> jd
                     <> "\8217 is not drawn \8212 and the L4 runtime does not enforce it \
                        \on a fork either (a fork has no join event to check it at; \
                        \only the act's \8216"
                     <> ad
                     <> "\8217 expires a member). Nothing is lost between source and \
                        \diagram; the clause is dead in both."
             , lost = case j.joinKind of
                 Barrier _ ->
                   "the deadline on the joined state as a drawn constraint; it \
                   \survives only in the element's <documentation>"
                 Fork ->
                   "nothing the runtime honours; but the drafter wrote a deadline \
                   \that neither the run nor the diagram applies"
             }
         | Just j <- [q.quantJoin]
         , Just jd <- [j.joinDeadline]
         , Just ad <- [l.labelDeadline]
         ]

modalityFinding :: FlowNode -> TransitionLabel -> [FidelityNote]
modalityFinding n l =
  [ MkFidelityNote
      { code = "F1"
      , severity = Blocking
      , element = n.nodeId
      , range = Nothing
      , message = message
      , lost = what
      }
  ]
 where
  (message, what) = case l.labelModal of
    Just DMustNot ->
      ( "A prohibition is not an activity at all and BPMN has no negative \
        \shape for one, so read literally this diagram instructs the reader \
        \to perform the very act the rule forbids."
      , "the difference between a required act and a forbidden one; only the \
        \SHANT in the label and the <documentation> say otherwise, and neither \
        \has any notational force"
      )
    Just DMay ->
      ( "A permission is drawn as a task, so the diagram reads as an \
        \instruction to perform it."
      , "the difference between what a party may do and what it must do; BPMN \
        \cannot mark an activity optional"
      )
    _ ->
      ( "MUST, MAY and SHANT all draw as a task, so nothing here makes \
        \skipping this one a breach and skipping another one fine."
      , "the deontic modality, which survives in the label and the \
        \<documentation> but has no notational force"
      )

-- | The window's opening edge (EVERY-EACH-QUANTIFIER-SPEC §5.1.2, 2026-09-16)
-- is not drawn: the task is enabled as soon as the token reaches it, and
-- an act before the window opens — a nullity in L4 (R-X6) — is a completion
-- in BPMN. That much is true of every @AFTER@.
--
-- What the opening does to the CLOSING edge depends on the closing edge's
-- shape, and the note says which shape it met (adversarial pass of
-- 2026-09-16, R1-1; before it, every @AFTER@ got the re-anchor sentence):
--
-- * a bare @WITHIN@ on the act counts from the instant the window opens
--   (re-anchor, §5.1.2.2), not from the task's start — so the boundary
--   timer, drawn from the task's start, is measured from the wrong point;
--
-- * a @BEFORE@ is an absolute instant the opening does not move;
--
-- * an anchored @WITHIN@ (@OF THE JOIN@, @OF THE DEADLINE@, @OF THE ARMING@,
--   @OF instant@) counts from its anchor, not from the opening (§5.1.2.2);
--   what the boundary event makes of the anchor is @P-DEADLINE@'s to say;
--
-- * a join line's @WITHIN@ demoted to the member — the act has an @AFTER@
--   and no @WITHIN@ of its own, so 'memberDeadline' is the join's — bounds
--   every member from the @EVERY@'s arming and does not re-anchor on the
--   act's opening (R-T2; @memberDueExpr@ hands it over @OF THE ARMING@).
--   The multi-instance activity is enabled at that arming, so a timer drawn
--   from it is measured from the right point;
--
-- * no closing edge: the window opens and never closes.
openingFindings :: FlowNode -> TransitionLabel -> [FidelityNote]
openingFindings n l = case l.labelOpening of
  Nothing -> []
  Just o ->
    [ MkFidelityNote
        { code = "P-WINDOW-OPENING"
        , severity = Blocking
        , element = n.nodeId
        , range = Nothing
        , message =
            "This obligation's window opens AFTER \8216"
              <> o
              <> "\8217, and BPMN has no way to hold a task closed until then: \
                 \the activity is enabled as soon as it is reached, so an act \
                 \the rule would treat as a nullity (performed before the window \
                 \opened) reads here as a completion. "
              <> closingSentence
        , lost = closingLost
        }
    ]
 where
  openingOnly = "the opening edge; it survives only in the <documentation>"
  (closingSentence, closingLost) = case l.labelDeadline of
    Just d
      | "BEFORE " `Text.isPrefixOf` d ->
          ( "The closing edge is a BEFORE date, an absolute instant the \
            \opening does not move; the boundary event carries it as written."
          , openingOnly
          )
      | Just a <- deadlineAnchor d ->
          ( "The closing edge is anchored OF "
              <> a
              <> " and counts from that anchor, not from the opening; what \
                 \the boundary event makes of the anchor is P-DEADLINE's to say."
          , openingOnly
          )
      | otherwise ->
          ( "A bare WITHIN beside the AFTER counts from the instant the \
            \window opens, so the boundary timer, if one is drawn, is \
            \measured from the wrong point too."
          , "the opening edge, and the point the closing edge is measured from; \
            \both survive only in the <documentation>"
          )
    Nothing
      | Just _ <- memberDeadline l ->
          ( "The closing edge is the join line's WITHIN, which bounds every \
            \member from the EVERY's arming and does not re-anchor on the \
            \act's opening; the activity is enabled at that arming, so the \
            \boundary timer is measured from the right point."
          , openingOnly
          )
      | otherwise ->
          ( "There is no closing edge: the window opens and never closes."
          , openingOnly
          )

guardFindings :: FlowNode -> TransitionLabel -> [FidelityNote]
guardFindings n l = case l.labelGuard of
  Nothing -> []
  Just g ->
    [ MkFidelityNote
        { code = "F4"
        , severity = Lossy
        , element = n.nodeId
        , range = Nothing
        , message =
            "The PROVIDED condition \8216"
              <> g
              <> "\8217 becomes an opaque conditionExpression on the task's \
                 \outgoing flow, because BPMN has no activity precondition."
        , lost =
            "whatever decision structure backed the guard — DMN would be its \
            \right home, and the DMN/BPMN link is an association, not a \
            \semantics"
        }
    , MkFidelityNote
        { code = "F3"
        , severity = Blocking
        , element = n.nodeId
        , range = Nothing
        , message =
            "This obligation can fail to become applicable at all, and BPMN \
            \has only one kind of \8216did not happen\8217."
        , lost =
            "the difference between an obligation that was never reached and \
            \one that was discharged"
        }
    ]

--------------------------------------------------------------------------------
-- Layout
--------------------------------------------------------------------------------

-- | Everything the layout pass needs, so it can be read on its own.
data LayoutInput = LayoutInput
  { liPlaneOf :: Text
  , liPool :: Maybe Text
  , liLanes :: [BpmnLane]
  , liNodes :: [FlowNode]
  , liFlows :: [SequenceFlow]
  }

taskSlotWidth, rowHeight, lanePadTop, lanePadBottom, minLaneHeight :: Int
taskSlotWidth = 100
rowHeight = 120
lanePadTop = 20
lanePadBottom = 20
minLaneHeight = 140

-- | The gutter is the empty strip to the right of each rank's column, and every
-- vertical run in the drawing happens in one. Its width is /derived/, not
-- fixed: it has to hold one channel per flow that turns in it, and below
-- thirteen channels the minimum already does, which is why @layerWidth@ comes
-- out at its historical 180 for every graph anyone has drawn so far.
--
-- Fixing the width instead and clamping the channels into it is the same bug
-- one level down: past the point where they fit, flows land on the same x and
-- draw as a single line, which is exactly what per-flow channels exist to
-- prevent. A wider drawing is the only honest alternative.
minGutterWidth, minChannelGap, gutterInset :: Int
minGutterWidth = 80
minChannelGap = 4
gutterInset = 14

-- | How far a sub-process box is drawn outside its contents, and the extra it
-- gets at the bottom so that a boundary event hanging off an inner task stays
-- inside it.
scopePad, scopePadBottomExtra :: Int
scopePad = 24
scopePadBottomExtra = 20

poolX, poolY, laneLabelWidth, laneLeftPad, poolRightPad :: Int
poolX = 130
poolY = 80
laneLabelWidth = 30
laneLeftPad = 40
poolRightPad = 60

-- | A layered left-to-right assignment from the longest-path ranking, banded by
-- lane. State graphs are small, so this is enough; nothing here is trying to be
-- a graph-drawing engine.
layoutDiagram :: LayoutInput -> Diagram
layoutDiagram li =
  Diagram
    { diagPlaneOf = li.liPlaneOf
    , diagShapes = poolShape <> laneShapes <> nodeShapes
    , diagEdges = edges
    }
 where
  nodes = li.liNodes
  byId = Map.fromList [(n.nodeId, n) | n <- nodes]

  ------------------------------------------------------------------
  -- ranking
  ------------------------------------------------------------------

  preds :: Map Text [Text]
  preds =
    Map.fromListWith (flip (<>)) $
      [(f.flowTo, [f.flowFrom]) | f <- li.liFlows]
        <> [(n.nodeId, [host]) | n <- nodes, Boundary host _ <- [n.nodeKind]]

  -- Relaxation rather than a topological sort: it reaches the longest-path
  -- ranking on a DAG and merely produces a squashed drawing on a cycle, where
  -- a topological sort would have to fail.
  ranks :: Map Text Int
  ranks = go (length nodes) (Map.fromList [(n.nodeId, 0) | n <- nodes])
   where
    go 0 acc = acc
    go fuel acc =
      let next = Map.mapWithKey (\k _ -> rankOf acc k) acc
       in if next == acc then acc else go (fuel - 1 :: Int) next
    rankOf acc k = case Map.lookup k byId of
      Just n | Boundary host _ <- n.nodeKind -> Map.findWithDefault 0 host acc
      _ -> case Map.findWithDefault [] k preds of
        [] -> 0
        ps -> 1 + maximum [Map.findWithDefault 0 p acc | p <- ps]

  rankOfNode n = Map.findWithDefault 0 n.nodeId ranks
  maxRank = maximum (0 : map rankOfNode nodes)

  ------------------------------------------------------------------
  -- lanes and rows
  ------------------------------------------------------------------

  laneIndex :: Map Text Int
  laneIndex =
    Map.fromList
      [ (nid, i)
      | (i, lane) <- zip [0 ..] li.liLanes
      , nid <- lane.laneNodes
      ]

  -- A node inside a scope is not in any lane — a lane may only name the flow
  -- elements of its own process ('laneable' in 'stateGraphToBpmn') — so for
  -- LAYOUT it bands with the scope that contains it. Without this it would fall
  -- to the default of lane 0, which is a band chosen by accident: correct only
  -- when the scope happens to sit in the first lane.
  laneOf n = Map.findWithDefault 0 (fromMaybe n.nodeId n.nodeParent) laneIndex
  laneCount = max 1 (length li.liLanes)

  isBoundary n = case n.nodeKind of Boundary _ _ -> True; _ -> False
  isScope n = n.nodeKind == MultiInstanceScope

  -- Boundary events sit on their host's border and so take no row of their own.
  -- Neither does a scope: it is drawn AROUND its children, which do, so giving
  -- it a row of its own would reserve a second empty band beside the one its
  -- contents already occupy.
  placed = filter (\n -> not (isBoundary n) && not (isScope n)) nodes

  rowOf :: Map Text Int
  rowOf =
    Map.fromList
      [ (n.nodeId, r)
      | lane <- [0 .. laneCount - 1]
      , rank <- [0 .. maxRank]
      , (r, n) <- zip [0 ..] [n | n <- placed, laneOf n == lane, rankOfNode n == rank]
      ]

  -- Both of these are memoised into maps, and that is not premature.
  --
  -- Written as plain recursive functions they compose into a cubic: 'laneTop'
  -- sums 'laneHeight' over every preceding lane, 'laneHeight' scans every
  -- placed node once per rank, and the bounds pass calls 'laneTop' afresh for
  -- every node. It is invisible in a three-lane fixture and it is invisible at
  -- one lane — @laneTop 0@ sums an empty list and never calls 'laneHeight' at
  -- all — so a golden suite of small many-ranked graphs cannot see it. At 400
  -- nodes across 5 lanes it was ~11 seconds; memoised, ~0.15.
  -- One pass over the nodes: how many share each (lane, rank) cell, then the
  -- busiest cell in each lane. The old form rescanned every node once per
  -- (lane, rank) pair.
  laneRowsOf :: Map Int Int
  laneRowsOf =
    Map.fromListWith
      max
      ([(l, 1) | l <- [0 .. laneCount - 1]] <> [(lane, n) | ((lane, _), n) <- Map.toList perCell])
   where
    perCell :: Map (Int, Int) Int
    perCell = Map.fromListWith (+) [((laneOf n, rankOfNode n), 1) | n <- placed]

  laneRows lane = Map.findWithDefault 1 lane laneRowsOf

  -- A lane holding a scope has to be tall enough for the BOX as well as for
  -- the rows inside it: the box is its children's bounding rectangle grown by
  -- 'scopePad' on every side, and without the allowance its bottom edge would
  -- be drawn across the lane below.
  laneScopeExtra :: Int -> Int
  laneScopeExtra l
    | any (\n -> isScope n && laneOf n == l) nodes = 2 * scopePad + scopePadBottomExtra
    | otherwise = 0

  laneHeightOf :: Map Int Int
  laneHeightOf =
    Map.fromList
      [ ( l
        , max
            minLaneHeight
            (lanePadTop + laneRows l * rowHeight + lanePadBottom + laneScopeExtra l)
        )
      | l <- [0 .. laneCount - 1]
      ]

  laneHeight lane = Map.findWithDefault minLaneHeight lane laneHeightOf

  -- Running totals, computed once, rather than a fresh prefix sum per node.
  laneTopOf :: Map Int Int
  laneTopOf =
    Map.fromList (zip [0 ..] (scanl (+) poolY [laneHeight l | l <- [0 .. laneCount - 1]]))

  laneTop lane = Map.findWithDefault poolY lane laneTopOf

  contentX0 = poolX + laneLabelWidth + laneLeftPad
  poolWidth =
    laneLabelWidth + laneLeftPad + maxRank * layerWidth + taskSlotWidth + poolRightPad
  poolHeight = sum [laneHeight l | l <- [0 .. laneCount - 1]]

  ------------------------------------------------------------------
  -- bounds
  ------------------------------------------------------------------

  boundsOf :: Map Text Bounds
  boundsOf = Map.fromList (plainList <> scopeList <> map onBorder (filter isBoundary nodes))
   where
    plainList = map plain placed
    plainMap = Map.fromList plainList

    -- A scope is sized from what it holds, never from the 'nodeWidth' table.
    -- Only its PLACED children are measured: a boundary event hanging off an
    -- inner task is positioned from that task and reaches at most half its own
    -- height below it, which 'scopePadBottomExtra' covers without needing the
    -- boundary's bounds to exist first — and they do not yet, because this is
    -- where they are being computed.
    scopeList =
      [ (n.nodeId, scopeBounds n)
      | n <- nodes
      , isScope n
      ]

    -- KNOWN, cosmetic, not fixed: the scope's two EXTERNAL edges are routed by
    -- the ordinary waypoint code, which knows nothing about the box, so both
    -- cut across it — the flow in enters at the box's left edge from a node
    -- inside its x-range, and the flow out leaves at the right edge and doubles
    -- back. Visible in any modeller; harmless to every checker, since jBPM
    -- ignores BPMNDI entirely and bpmn-moddle only asks that a shape exists.
    -- Routing around a container is a layout feature, not a fix to this
    -- function.
    scopeBounds n = case kidBounds of
      [] -> Bounds contentX0 (laneTop (laneOf n) + lanePadTop) (nodeWidth n.nodeKind) (nodeHeight n.nodeKind)
      bs ->
        let x0 = minimum [b.bx | b <- bs]
            y0 = minimum [b.by | b <- bs]
            x1 = maximum [b.bx + b.bw | b <- bs]
            y1 = maximum [b.by + b.bh | b <- bs]
         in Bounds
              { bx = x0 - scopePad
              , by = y0 - scopePad
              , bw = x1 - x0 + 2 * scopePad
              , bh = y1 - y0 + 2 * scopePad + scopePadBottomExtra
              }
     where
      kidBounds =
        [ b
        | k <- nodes
        , k.nodeParent == Just n.nodeId
        , Just b <- [Map.lookup k.nodeId plainMap]
        ]

    plain n =
      let w = nodeWidth n.nodeKind
          h = nodeHeight n.nodeKind
          row = Map.findWithDefault 0 n.nodeId rowOf
          slotTop = laneTop (laneOf n) + lanePadTop + row * rowHeight
       in ( n.nodeId
          , Bounds
              { bx = contentX0 + rankOfNode n * layerWidth + (taskSlotWidth - w) `div` 2
              , by = slotTop + (nodeHeight Task - h) `div` 2
              , bw = w
              , bh = h
              }
          )
    -- Hung on the bottom edge of the host, towards its right.
    onBorder n =
      let w = nodeWidth n.nodeKind
          h = nodeHeight n.nodeKind
          host = case n.nodeKind of Boundary hid _ -> hid; _ -> n.nodeId
          -- A boundary hangs off a task, or off a SCOPE — the escalation catch
          -- of a multi-instance sub-process is attached to the box itself — so
          -- both tables have to be in scope here.
          hb =
            fromMaybe (Bounds contentX0 poolY taskSlotWidth (nodeHeight Task)) $
              lookup host (plainList <> scopeList)
       in ( n.nodeId
          , Bounds
              { bx = hb.bx + hb.bw - w - 10
              , by = hb.by + hb.bh - (h `div` 2)
              , bw = w
              , bh = h
              }
          )

  nodeShapes =
    [ Shape
      { shapeId = "Shape_" <> n.nodeId
      , shapeOf = n.nodeId
      , shapeKind = if isScope n then ExpandedShape else PlainShape
      , shapeBounds = b
      }
    | n <- nodes
    , Just b <- [Map.lookup n.nodeId boundsOf]
    ]

  poolShape =
    [ Shape
      { shapeId = "Shape_" <> pid
      , shapeOf = pid
      , shapeKind = PoolShape
      , shapeBounds = Bounds {bx = poolX, by = poolY, bw = poolWidth, bh = poolHeight}
      }
    | Just pid <- [li.liPool]
    ]

  laneShapes =
    [ Shape
      { shapeId = "Shape_" <> lane.laneId
      , shapeOf = lane.laneId
      , shapeKind = LaneShape
      , shapeBounds =
          Bounds
            { bx = poolX + laneLabelWidth
            , by = laneTop i
            , bw = poolWidth - laneLabelWidth
            , bh = laneHeight i
            }
      }
    | not (null li.liPool)
    , (i, lane) <- zip [0 ..] li.liLanes
    ]

  ------------------------------------------------------------------
  -- edges
  ------------------------------------------------------------------

  edges =
    [ EdgeGeom
      { edgeId = "Edge_" <> f.flowId
      , edgeOf = f.flowId
      , edgeWaypoints = waypoints f
      }
    | f <- li.liFlows
    ]

  -- Every vertical run happens in the gutter BETWEEN two rank columns, never
  -- inside one.
  --
  -- Nodes occupy @[contentX0 + rank*layerWidth, +taskSlotWidth]@, so the
  -- @layerWidth - taskSlotWidth@ strip to the right of each column is
  -- guaranteed empty. Routing every turn into that strip makes a
  -- segment-through-node crossing impossible by construction rather than by
  -- luck — which matters, because the previous router dropped a boundary
  -- event's outflow straight down at @task.bx + 72@, inside the very column
  -- every task at that rank occupies, and ran it the full height of the pool.
  --
  -- Each flow gets its own channel within the gutter so that parallel flows do
  -- not land on the same x and draw as a single merged line. That is only a
  -- claim about collisions if the channels fit, so the gutter is sized to hold
  -- them — see 'minGutterWidth' — and 'layerWidth' follows from it rather than
  -- the other way round.
  gutterWidth =
    max minGutterWidth (2 * gutterInset + widestChannel * minChannelGap + 4)
  layerWidth = taskSlotWidth + gutterWidth

  -- The vertical run goes in the gutter immediately BEFORE the target's
  -- column, so the horizontal approach into a shared node is as short as
  -- possible. Several flows converging on one end event will still meet, but
  -- they meet at its doorstep rather than sharing a long merged line.
  gutterRankOf f =
    let sr = maybe 0 rankOfNode (Map.lookup f.flowFrom byId)
        tr = maybe 0 rankOfNode (Map.lookup f.flowTo byId)
     in max sr (tr - 1)

  -- A flow occupies up to two gutters — the one it leaves through and the one
  -- it arrives through — so grouping by either alone lets two flows collide in
  -- the gutter they happen to share. Assign greedily instead: each flow takes
  -- the lowest channel index unused in /every/ gutter it touches. That is a
  -- two-line graph colouring, deterministic in flow order, and collision-free
  -- by construction rather than by choosing a big enough step.
  channelIndexOf :: Map Text Int
  channelIndexOf = snd (foldl' claim (Map.empty :: Map Int (Set Int), Map.empty) li.liFlows)
   where
    claim (used, acc) f =
      let gs = nubOrd [rankOfFlowSource f, gutterRankOf f]
          taken = Set.unions [Map.findWithDefault Set.empty g used | g <- gs]
          -- the list is infinite and 'taken' is finite, so this always yields
          i = fromMaybe 0 (listToMaybe [k | k <- [0 :: Int ..], not (Set.member k taken)])
          used' = foldl' (\m g -> Map.insertWith Set.union g (Set.singleton i) m) used gs
       in (used', Map.insert f.flowId i acc)

  rankOfFlowSource f = maybe 0 rankOfNode (Map.lookup f.flowFrom byId)

  -- How many channels the busiest gutter turned out to need. 'gutterWidth' is
  -- derived from this, so a wide fan widens the drawing instead of stacking
  -- flows on one x.
  widestChannel = maximum (0 : Map.elems channelIndexOf)

  -- Spread whatever indices were needed across the gutter's usable width, but
  -- never closer together than 'minChannelGap' — which is the case the gutter
  -- was widened for, so the two together mean the last channel always lands
  -- inside the gutter and no clamp is needed. Deliberately no clamp: if this
  -- arithmetic is ever wrong the tests see a crossing, where a clamp would have
  -- turned it into two flows silently sharing a line.
  channelStep =
    max minChannelGap ((gutterWidth - 2 * gutterInset) `div` max 1 widestChannel)

  channelOf :: Map Text Int
  channelOf = Map.map (\i -> gutterInset + i * channelStep) channelIndexOf

  -- x of the free strip immediately right of a rank's column. Nodes never live
  -- here, so a vertical run in it cannot cross one.
  gutterX rank channel = contentX0 + rank * layerWidth + taskSlotWidth + channel

  -- The free HORIZONTAL band, for the same reason the gutter is the free
  -- vertical one. Every node is centred in an 80px slot inside a 120px row, so
  -- the remainder of the row is empty across the whole width of the pool. A
  -- long horizontal run at some node's centre line, by contrast, will sooner or
  -- later meet a node that shares that centre line — which is how a flow ended
  -- up drawn straight through the task two columns along.
  corridorBelow n =
    let lane = laneOf n
        row = Map.findWithDefault 0 n.nodeId rowOf
        slotTop = laneTop lane + lanePadTop + row * rowHeight
     in slotTop + nodeHeight Task + (rowHeight - nodeHeight Task) `div` 2

  waypoints f =
    let sb = Map.lookup f.flowFrom boundsOf
        tb = Map.lookup f.flowTo boundsOf
        src = Map.lookup f.flowFrom byId
        tgt = Map.lookup f.flowTo byId
        channel = Map.findWithDefault gutterInset f.flowId channelOf
        sRank = maybe 0 rankOfNode src
        gxOut = gutterX sRank channel
        gxIn = gutterX (gutterRankOf f) channel
        -- the corridor below whichever of the two sits higher up the page
        corridor = case (src, tgt) of
          (Just a, Just b) ->
            Just (corridorBelow (if fromMaybe 0 (fmap (.by) sb) <= fromMaybe 0 (fmap (.by) tb) then a else b))
          _ -> Nothing
     in case (sb, tb) of
          (Just s, Just t) ->
            let depart =
                  if maybe False isBoundary src
                    then -- a boundary event sits on its host's bottom border,
                    -- so it steps clear downwards before turning
                      Point (s.bx + s.bw `div` 2) (s.by + s.bh)
                    else Point (s.bx + s.bw) (centreY s)
                arrive = Point t.bx (centreY t)
             in ensureTwo s t . dedupe $
                  [depart] <> viaCorridor corridor gxOut gxIn depart arrive <> [arrive]
          _ -> [Point 0 0, Point 0 0]

  centreY b = b.by + b.bh `div` 2

  -- Out into the gutter, along the free corridor when the two columns are not
  -- adjacent, then into the gutter beside the target. Every turn happens where
  -- nothing is drawn, so a crossing is impossible by construction rather than
  -- unlikely in practice.
  viaCorridor corridor gxOut gxIn depart arrive
    | gxOut == gxIn = [Point gxOut depart.ptY, Point gxOut arrive.ptY]
    | otherwise = case corridor of
        Nothing -> [Point gxOut depart.ptY, Point gxOut arrive.ptY, Point gxIn arrive.ptY]
        Just cy ->
          [ Point gxOut depart.ptY
          , Point gxOut cy
          , Point gxIn cy
          , Point gxIn arrive.ptY
          ]

  dedupe (p : q : rest) | p == q = dedupe (q : rest)
  dedupe (p : rest) = p : dedupe rest
  dedupe [] = []

  ensureTwo s t ps
    | length ps >= 2 = ps
    | otherwise =
        [ Point (s.bx + s.bw `div` 2) (s.by + s.bh `div` 2)
        , Point (t.bx + t.bw `div` 2) (t.by + t.bh `div` 2)
        ]

--------------------------------------------------------------------------------
-- Identifiers
--------------------------------------------------------------------------------

-- | Coerce arbitrary text into an XML @NCName@, which is what a BPMN id has to
-- be. Deterministic and total; collisions are avoided by the caller, which
-- always prefixes a state id or an index.
ncName :: Text -> Text
ncName raw =
  case Text.uncons cleaned of
    Nothing -> "_"
    Just (c, _)
      | isAlpha c || c == '_' -> cleaned
      | otherwise -> "_" <> cleaned
 where
  cleaned = Text.take 40 (Text.map keep raw)
  keep c
    | isAscii c && (isAlphaNum c || c == '-' || c == '_' || c == '.') = c
    | otherwise = '_'

--------------------------------------------------------------------------------
-- TYPICALLY
--------------------------------------------------------------------------------

-- | The @P-TYPICALLY@ notes a process owes for the @TYPICALLY@ defaults its rule
-- depends on: the rule's own @GIVEN@s, and the section @GIVEN@s, @ASSUME@s and
-- record fields it reads or handles, through any rule it reaches, plus a
-- reached rule's @GIVEN@ when a call leaves it to the default. What counts, and
-- why, is 'decideDefaultSites'.
--
-- BPMN has no default for a process variable, and this exporter does not even
-- carry the variable: a @PROVIDED@ condition becomes an opaque
-- @conditionExpression@ (@F4@), which reads whatever the process instance holds.
-- So the source's presumption ("if nothing says otherwise, this is TRUE") has no
-- form in the artifact, and a process instance that never set the variable does
-- not get it. That is a loss, and a note is how a reader finds out
-- (TYPICALLY-ONE-BEHAVIOUR-SPEC ruling T5: "map or say").
--
-- Separate from 'stateGraphToBpmn' because the graph has forgotten the module:
-- it knows which @DECIDE@ it came from ('sgDecide') and nothing about the
-- binders that decide reads. A hand-built graph (no @sgDecide@) owes none.
--
-- The first argument is the modules the checked one imports: an imported
-- @ASSUME@ or record field that the rule's condition names is read exactly as a
-- local one is, and its default is lost the same way.
bpmnDefaultNotes :: [Module Resolved] -> Module Resolved -> StateGraph -> [FidelityNote]
bpmnDefaultNotes imports modul sg = case sg.sgDecide of
  Nothing -> []
  Just u ->
    [ MkFidelityNote
        { code     = "P-TYPICALLY"
        , severity = Lossy
        , element  = s.name
        , range    = s.range
        , message  = if s.kind == DefaultOnRuleGiven && s.ownerUnique /= Just u
                     then describeSite s <> " carries TYPICALLY " <> describeDefault (classifyDefault s.value)
                       <> ", and a call this process reaches leaves `" <> s.name <> "` to that default: "
                       <> "BPMN prints a call as it is written, so nothing in the process says "
                       <> describeDefault (classifyDefault s.value)
                     else describeSite s <> " carries TYPICALLY " <> describeDefault (classifyDefault s.value)
                       <> ", and BPMN has no default for a process variable: "
                       <> (case (s.kind, s.owner) of
                             (k, Just r) | k == DefaultOnRecordField || k == DefaultOnConstructorField ->
                               "a condition that reads `" <> s.name <> "` of a `" <> r <> "` (by name, or "
                                 <> "by taking the record apart) reads whatever the process instance holds, "
                                 <> "so an instance that holds a `" <> r <> "` without it"
                             _ ->
                               "a condition that tests `" <> s.name <> "` reads whatever the process "
                                 <> "instance holds, so an instance that never set it")
                       <> " does not get " <> describeDefault (classifyDefault s.value)
        , lost     = "the presumption: the source says an unsupplied `" <> s.name
                       <> "` is " <> describeDefault (classifyDefault s.value)
                       <> ", and the process says nothing"
        }
    | d@(MkDecide _ _ (MkAppForm _ n _ _) _) <- decidesOf modul
    , getUnique n == u
    , s <- decideDefaultSites imports modul d
    ]
 where
  decidesOf (MkModule _ _ sect) = goSection sect
  goSection (MkSection _ _ _ _ decls) = concatMap goDecl decls
  goDecl = \case
    Decide _ d -> [d]
    Section _ sub -> goSection sub
    _ -> []
