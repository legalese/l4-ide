{-# LANGUAGE PatternSynonyms #-}
-- | The enabled set and its discharging \/ breaching partition, in the
-- REPLAY form.
--
-- This is P2c of @specs/todo/lexipedia-superset/LTS-VISUALISER.md@, under
-- §2.4's ruling: anything counterfactual — what an event WOULD do — is
-- obtained by running the evaluator on the hypothetical, never by walking
-- the residual and re-deriving the machine's modal routing. So this module
-- contains no rule of the form "a @SHANT@ inverts polarity" or "a @MAY@
-- expiry routes to @LEST@"; it contains a way to append an event to a
-- @#TRACE@ and read what came back. It is @STATEFUL-CONTRACT-DEPLOYMENT@
-- §6.5's endpoints 22 (@what_if@) and 24 (@what_if_tick@), driven from
-- §6.4's endpoint 18 (the shapes to try), with 19\/20 as a classification
-- of 22's result rather than a projection of their own.
--
-- == What a candidate is
--
-- A candidate is read from the position's residual, which is data the
-- evaluator already computed:
--
-- * for every obligation in force, the act that is its own @(party, action)@
--   shape, stamped at the position's clock — the party as the machine
--   forced it, the action pattern instantiated ('patternExpr'); and
-- * for every distinct live deadline, a clock tick to just past it — a
--   @WAITUNTIL@, the machine's own no-party event, stamped by 'tickPast'
--   so that no other live deadline lies between.
--
-- An action pattern that BINDS a variable (@pay amount@ with no @EXACTLY@)
-- names a SET of acts rather than one act, and since 2026-09-21 the what-if
-- answers for the set by replaying one act drawn from it ('BoundAct'). What
-- the replay establishes and what the rule's own text establishes are kept
-- apart there; nothing about the machine's routing is re-derived.
--
-- A shape the what-if still cannot instantiate — one that NAMES a local the
-- residual holds unforced and the replay cannot resolve (@Receipt … amount@
-- in a @HENCE@ under @UPON EACH@, the member's @amount@ never having been
-- compared; a rule @GIVEN@ nothing has read yet), a party the machine
-- never forced and whose expression mentions a local it cannot read, a
-- binder of a type this module can build no value of — is still listed, as
-- 'Left' with the reason. It is not silently dropped: an enabled set that
-- omitted it would say "nothing else can happen". The unforced-local one is
-- told from a module-level name STATICALLY ('openLocals'), before any
-- replay: the replay evaluates the hypothetical in the module's top-level
-- environment, whose keys 'position' records ('posReplayScope'), so a name
-- the obligation closed over that is not among them can only fail there —
-- and until 2026-09-19 it did, surfacing the evaluator's own "Internal
-- error: amount is not in scope" as the reason (LTS-VISUALISER §7.3,
-- every-each round 2 O2). That refusal is unchanged, and it is a different
-- case from a bound variable: there the what-if cannot even say what the
-- set is.
--
-- == Cost
--
-- One full replay per candidate: the module's top-level heap is rebuilt and
-- every prior event re-scrutinised before the hypothetical is. For a trace
-- of /n/ events and /k/ live obligations with /d/ distinct deadlines that
-- is /k + d/ evaluations of /n + 1/ events each. Nothing is cached across
-- candidates. This is what §2.4 accepts in exchange for having no second
-- semantics; R11 records what it says about @STATEFUL@ §6.4's promise.
module L4.Lts.WhatIf
  ( -- * The rig: a checked module and a @#TRACE@ in it
    Rig (..)
  , Trace (..)
  , tracesOf
  , decidesOf
  , ruleNamed
  , withoutDirectives
  , isContractType
    -- * The position: the trace as written, replayed
  , Position (..)
  , Pending (..)
  , Stamp (..)
  , position
  , positionWith
  , placementsOf
  , stampsOf
  , placeOne
  , literalStamp
  , obligationsOf
  , carryBreach
  , outsetPosition
    -- * Hypotheticals
  , Hypothetical (..)
  , hypotheticalExpr
  , Candidate (..)
  , CandidateKind (..)
  , StepRef (..)
  , stepRefOf
  , stepRefs
  , BoundAct (..)
  , BoundScope (..)
  , candidatesOf
  , candidatesWith
  , tickPast
  , deadlineOf
  , outlastsGroup
  , carriedInstant
  , CarriedParty (..)
  , carriedParty
  , openingOf
    -- * A deadline written as a name or an expression
  , Closed (..)
  , closedIn
  , closedInWith
  , literalOnly
  , evalInModule
  , candidateParty
  , outcomeValue
  , Operand (..)
  , operandOf
  , RunRead (..)
  , ModuleReads (..)
  , moduleReads
  , moduleReadsAtDefaults
  , runReadRules
  , reachableRules
  , subExprs
  , namesIn
    -- * The replay
  , whatIf
  , tryCandidate
  , tryCandidateFrom
  , stepEvent
  , confirmTick
  , confirmAct
  , confirmProposed
  , eventTaken
  , classify
  , newSteps
  , Verdict (..)
  , PassOver (..)
  , Outcome (..)
  , EnabledSet (..)
  , enabledSet
  , enabledSetWith
  , enabledSetUpTo
  , discharging
  , breaching
  , advancing
  , passedOver
  , untried
    -- * Instantiating a shape
  , patternExpr
  , patternBinders
  , binderTypes
  , fillBinders
  , closedAction
  , actionReads
  , openLocals
  , reifyExpr
  , reifyNF
  , reifyRef
  , reifyValue
  , waitingNorms
  ) where

import Base
import Control.Exception (handle)
import Data.Char (isAlpha, isAlphaNum)
import qualified Base.Map as Map
import qualified Base.Set as Set
import qualified Base.Text as Text
import qualified Optics
import Language.LSP.Protocol.Types (uriToFilePath)
import System.FilePath (takeBaseName, takeFileName)

import L4.Annotation (emptyAnno, getAnno, rangeOf)
import L4.Discharge (Binder (..), implicitSupplySites, sectionBinders)
import L4.Evaluate.ValueLazy hiding (Blame)
import L4.EvaluateLazy
  ( EvalConfig
  , EvalDirectiveResult (..)
  , DatedDisplay (..)
  , EvalDirectiveValue (..)
  , EntityInfo
  , ReductionOutcome (..)
  , execEvalModuleWithDeonticLog
  , isDatedResult
  , placeTimesIn
  , prettyEvalException
  , prettyReductionOutcome
  , prettyRefusal
  )
import L4.EvaluateLazy.DeonticStep (BreachSummary (..), Branch (..), DeonticStep (..), EventKey (..), FailureSummary (..), JoinNote (..), JoinResult (..), MemberOf (..), NamedParty (..), NormKey (..), Scrutiny (..), StepOutcome (..))
import L4.EvaluateLazy.ContractFrame (Lifecycle (..))
import L4.EvaluateLazy.Endings (anyoneRef, isAnyone)
import L4.EvaluateLazy.Exceptions (LimitStopped (..))
import L4.EvaluateLazy.PartyKey (maximumPartyParts, partyKey)
import L4.EvaluateLazy.Machine (pattern ValFulfilled, anchorInstant, eventTimeExpr, eventsInRunOrder, lifecycleArmedUnique, lifecycleClockUnique, lifecycleGroupFromUnique, lifecycleGroupWithinUnique, lifecycleOf, lifecycleOutlastsGroupUnique)
import L4.Lts.Marking
import L4.Instant (isDatedStart)
import L4.Parser.SrcSpan (SrcPos (..), SrcRange (..))
import L4.Print (prettyLayout)
import L4.Syntax
import qualified L4.TypeCheck as TypeCheck
import L4.Utils.Ratio (denominator, numerator, prettyRatio, writtenExactly)

-- | Everything one replay needs.
data Rig = MkRig
  { rigConfig     :: !EvalConfig
  , rigEntityInfo :: !EntityInfo
  , rigEnv        :: !Environment
    -- ^ the base environment, as 'execEvalModuleWithEnv' takes it
  , rigModule     :: !(Module Resolved)
  }

-- | A @#TRACE c AT t WITH evs@ directive, as the module carries it.
data Trace = MkTrace
  { trDirective :: !(Directive Resolved)
    -- ^ the directive itself, which is how the replay finds it again
  , trContract  :: !(Expr Resolved)
  , trStart     :: !(Expr Resolved)
  , trEvents    :: ![Expr Resolved]
  }
  deriving stock (Eq, Show)

-- | Every @#TRACE@ in the module, in source order.
tracesOf :: Module Resolved -> [Trace]
tracesOf (MkModule _ _ section) = sectionTraces section
  where
    sectionTraces (MkSection _ _ _ _ decls) = concatMap declTraces decls
    declTraces = \ case
      Directive _ d@(Contract _ c t evs) ->
        [MkTrace {trDirective = d, trContract = c, trStart = t, trEvents = evs}]
      Section _ s -> sectionTraces s
      _ -> []

-- | Every @DECIDE@ in a section and the sections under it, in source order.
decidesOf :: Section Resolved -> [Decide Resolved]
decidesOf (MkSection _ _ _ _ decls) = concatMap go decls
  where
    go = \ case
      Decide _ d  -> [d]
      Section _ s -> decidesOf s
      _           -> []

-- | The rule a @--contract NAME@ names, as a reference to it: a rule that takes
-- no inputs, at the top level or under a @§@ heading at any depth. The name is
-- matched as written, without backticks: @the tenancy@ finds @`the tenancy`
-- MEANS …@. @l4 lts@ ("L4.Lts.List.freshTrace") and @l4 explore@
-- ("L4.Lts.Explore.startNamed") both look a name up here, so they find the
-- same rule, and refuse the same names in the same words
-- (before smucclaw/l4-ide#1106 @l4 lts@ looked only at the top
-- level and said "no top-level rule named …" of a rule under a @§@).
--
-- Rules in two sections: a bare name that more than one section defines is
-- refused, each candidate listed by the spelling the language prints for it
-- (@First.`the duty`@, 'TypeCheck.qualifiedOwner') and the line it is defined
-- on, since two sections of one heading print alike, with the way to pick one
-- (ruled by Meng 2026-11-29, card S2 of Explore Deadline Rulings, option C0
-- with a hint). Where every rule of the name is positively not a contract,
-- the refusal gives each rule's type and line instead (below). A rule at the
-- top level wins over rules of the name under a heading when they have the
-- same type, as the language ranks a mention of it by nearness among rules of
-- one type. A rule in a section with no heading is as near as a top-level
-- rule (the section adds nothing to a qualified name), so two of them, or one
-- beside a top-level rule, are refused too; where the rules are of one type
-- the language calls the name ambiguous (ruled by Meng 2026-11-29, card S2:
-- a rule in each of two sections, and root and section resolve as the
-- language does). A top-level contract beside a number declared with @GIVETH@
-- in a section with no heading is refused too, since both count as at the top
-- level (below) and only one may, where the language takes the contract
-- (decided by Claude 2026-11-30, pending Meng's review). A qualified
-- spelling of @--contract@ itself is not built, and is to be ruled separately.
--
-- The rest is decided by Claude 2026-11-30, pending Meng's review, and is
-- checked against the language (a @#TRACE NAME AT 0 WITH@ before the first
-- section) shape by shape. It refuses more than the ruling does, never takes
-- a rule the ruling would not, and is built so that anything it is unsure of
-- is handed on as before or refused:
--
-- * One rule of the name is taken, as on unstable, unless the checker's type
--   for it, after the checker's own expansion of a type synonym
--   ('expandSynonyms'), is positively not a contract: a number, a text, a
--   record, a function. Then it is refused, with its type and line, where
--   unstable handed it to the evaluator. A type the checker left open is
--   not evidence, and the rule is taken.
-- * Several rules of the name are refused when every one is positively not
--   a contract (each listed with its type and line), and when it is not so
--   that all of the following hold: exactly one is at the top level (a
--   section with no heading adds nothing to the path, so its rule counts as a
--   top-level one; two rules at the top level outside any section were taken
--   first, as on unstable, before this); every one declares its type with @GIVETH@, because the
--   language reads a rule whose type is not yet inferred as matching any;
--   every one is a contract; and every one has the same declared type as the
--   language groups them by, its unexpanded type key ('TypeCheck.typeKey'),
--   since the language ranks by nearness only among rules of one type
--   (@doc/reference/syntax/sections.md@). Only then is the top-level one
--   taken.
-- * An imported rule of the name is not looked at: a local rule is taken
--   where the language calls the mention ambiguous (a known limit, as on
--   unstable).
--
-- This is the only lookup of a @--contract@ name. Its callers are @l4 lts@
-- and @l4 explore@ ("L4.Cli.Lts", "L4.Cli.Explore"); the service, the MCP
-- tools and the language server do not call it. It takes the checker's entity
-- information, which holds each rule's type.
--
-- A rule under a @§@ whose heading has a @GIVEN@ is found too, and does take
-- no inputs of its own: a section @GIVEN@ is an @ASSUME@ in that section
-- ("L4.Desugar.desugarSectionGivens"), not an input the rule is applied to.
ruleNamed :: EntityInfo -> Module Resolved -> Text -> Either Text (Expr Resolved)
ruleNamed info (MkModule _ _ section) wanted =
  case candidates of
    [] -> Left ("no rule named `" <> wanted <> "` that takes no inputs")
    [c] | kindOf c == NotContract -> Left (notAContract wanted candidates)
        | otherwise -> Right (reference c)
    cs | all ((== NotContract) . kindOf) cs -> Left (notAContract wanted cs)
       | [c] <- [ c | c <- cs, null c.names ]
       , all (isJust . (.declared)) cs
       , all ((== IsContract) . kindOf) cs
       , all (\ o -> fmap TypeCheck.typeKey o.declared == fmap TypeCheck.typeKey c.declared) cs
       -> Right (reference c)
       | otherwise -> Left (ambiguousRules info wanted cs)
  where
    reference c = Var emptyAnno (Ref c.name c.unique c.name)
    candidates =
      [ MkNamedRule
          { names = stack, unique = u, name = n
          , ty = resultTypeOf info u
          , declared = case tysig of
              MkTypeSig _ _ (Just (MkGivethSig _ t)) -> Just t
              MkTypeSig _ _ Nothing -> Nothing }
      | (stack, MkDecide _ tysig (MkAppForm _ (Def u n) [] _) _) <- decidesUnder [] section
      , nameToText n == wanted ]
    kindOf c = maybe Unclear (kindOfType info) c.ty

-- | A rule that a @--contract@ name may mean, with the sections it is declared
-- under, outermost first, each as every name it can be called by: its heading
-- and then its @AKA@ names (a section with no heading adds none, as in the
-- language's own qualified names); its type as the checker settled it, and as
-- its @GIVETH@ declares it, when it has one.
data NamedRule = MkNamedRule
  { names    :: [[Text]]
  , unique   :: Unique
  , name     :: Name
  , ty       :: Maybe (Type' Resolved)
  , declared :: Maybe (Type' Resolved)
  }

-- | The headings of the sections a rule is declared under, outermost first.
headingsOfRule :: NamedRule -> [Text]
headingsOfRule c = concatMap (take 1) c.names

-- | The type of a rule that takes no inputs, as the checker recorded it.
resultTypeOf :: EntityInfo -> Unique -> Maybe (Type' Resolved)
resultTypeOf info u = case Map.lookup u info of
  Just (_, TypeCheck.KnownTerm t _) -> Just (strip t)
  _ -> Nothing
  where
    strip = \ case
      Forall _ _ t -> strip t
      Fun _ [] t   -> strip t
      t            -> t

-- | What a rule's type says about whether the rule is a contract.
data Kindness
  = IsContract
  | NotContract
    -- ^ positive evidence: a type constructor the checker knows, other than
    -- @DEONTIC@, or a function
  | Unclear
    -- ^ an inference variable, a type variable, anything else
  deriving stock (Eq)

-- | The type with the checker's own expansion of a type synonym, as
-- 'L4.TypeCheck' expands one where it has to look through it (the
-- synonym's body, its parameters replaced by the arguments), a bounded number
-- of times.
expandSynonyms :: EntityInfo -> Type' Resolved -> Type' Resolved
expandSynonyms info = go (16 :: Int)
  where
    go 0 t = t
    go k t = case t of
      TyApp _ r ts
        | Just (_, TypeCheck.KnownType _ params (Just body)) <- Map.lookup (getUnique r) info
        -> go (k - 1) (TypeCheck.substituteType (Map.fromList (zipWith (\ p x -> (getUnique p, x)) params ts)) body)
      _ -> t

-- | Whether a type is a contract type, @DEONTIC party action@ however spelt
-- (@PROVISION@ is the same constructor, and a synonym is looked through), a
-- type that is none, or neither known.
kindOfType :: EntityInfo -> Type' Resolved -> Kindness
kindOfType info t = case expandSynonyms info t of
  e | TypeCheck.isContractType e -> IsContract
  TyApp _ r _
    | getUnique r == TypeCheck.contractUnique -> Unclear
    | Just (_, TypeCheck.KnownType {}) <- Map.lookup (getUnique r) info -> NotContract
  Fun {} -> NotContract
  _ -> Unclear

-- | The refusal of a name that has no contract: its type and line, for each
-- rule of the name, as the checker prints a type.
notAContract :: Text -> [NamedRule] -> Text
notAContract wanted = \ case
  [c] -> "`" <> wanted <> "` is not a contract: its type is " <> typeAt c <> "."
  cs -> "`" <> wanted <> "` is not a contract: its rules have the types " <> Text.intercalate ", " (map typeAt cs) <> "."
  where
    typeAt c = maybe "unknown" prettyLayout c.ty <> " (line " <> lineOfRule c <> ")"

isContractType :: EntityInfo -> Type' Resolved -> Bool
isContractType info t = kindOfType info t == IsContract

-- | The line a rule is defined on.
lineOfRule :: NamedRule -> Text
lineOfRule c = maybe "?" (\ r -> Text.pack (show r.start.line)) (rangeOf c.name)

-- | 'decidesOf', each rule with the names of the sections it is declared
-- under, as the checker pushes them on its section stack ('withSectionStack').
decidesUnder :: [[Text]] -> Section Resolved -> [([[Text]], Decide Resolved)]
decidesUnder stack (MkSection _ _ _ _ decls) = concatMap go decls
  where
    go = \ case
      Decide _ d -> [(stack, d)]
      Section _ s@(MkSection _ mname maka _ _) ->
        decidesUnder (stack <> foldMap (\ r -> [spelling r : akaNames maka]) mname) s
      _ -> []
    spelling r = rawNameToText (rawName (getOriginal r))
    akaNames = \ case
      Just (MkAka _ ns) -> map spelling ns
      Nothing -> []

-- | The refusal of a bare name that more than one rule has: each candidate,
-- and the way to pick one.
ambiguousRules :: EntityInfo -> Text -> [NamedRule] -> Text
ambiguousRules info wanted cs = Text.intercalate "\n" $
  [ "`" <> wanted <> "` names more than one rule that takes no inputs, so I cannot tell which you mean:" ]
  <> [ "  " <> spelt c <> " (line " <> lineOfRule c <> ")" | c <- cs ]
  <> hint
  where
    spelt c = prettyLayout (TypeCheck.qualifiedOwner (headingsOfRule c) c.name)
    -- every spelling a rule can be written by: the checker registers one for
    -- each combination of the names of the sections it is under, a heading or
    -- an AKA name of each ('TypeCheck.qualifiedAliases')
    spellings c = [ prettyLayout (TypeCheck.qualifiedOwner q c.name) | q <- sequence c.names ]
    -- the example names a rule by a spelling no other candidate has, under its
    -- heading or an AKA name, which picks it whatever the types. The language
    -- also picks by type (a #TRACE wants a contract), and by nearness among
    -- rules it reads as one type, a rule with no GIVETH among them; this
    -- lookup models neither, so the other lines of the hint make no claim
    -- about what a #TRACE cannot pick (measured 2026-11-30: a contract and a
    -- number under one heading, picked by type; a top-level contract with no
    -- GIVETH beside a section's of the same type, picked by nearness)
    -- (a rule at the top level has no qualified spelling, and a rule that is
    -- positively no contract is not offered, as the #TRACE would not run it)
    alone =
      [ c | c <- cs, not (null c.names), maybeContract c
          , spelt c `notElem` concat [ spellings o | o <- cs, o.unique /= c.unique ] ]
    -- a rule that is not positively a non-contract: the example may name it,
    -- and a rename picks it, where renaming a number does not make --contract
    -- take it
    maybeContract c = maybe True ((/= NotContract) . kindOfType info) c.ty
    -- the rules that answer to a rule's spelling, itself included
    twinsOf c = [ o | o <- cs, spelt c `elem` spellings o ]
    twinGroups = foldr (\ (s, g) acc -> if any (\ (_, g') -> map (.unique) g == map (.unique) g') acc then acc else (s, g) : acc) []
      [ (spelt c, g) | c <- cs, not (null c.names), let g = twinsOf c, length g > 1 ]
    rename =
      [ s <> " names more than one of these rules (" <> linesOf twins <> "): to be sure of picking one of those, give it another name."
      | (s, twins) <- twinGroups ]
    -- the rules with no qualified name that a rename can make --contract take
    top = [ c | c <- cs, null c.names, maybeContract c ]
    topNote
      | [c] <- top = [ "The rule at " <> linesOf [c] <> " has no qualified name: to be sure of picking it, give it another name." ]
      | not (null top) = [ "The rules at " <> linesOf top <> " have no qualified name: to be sure of picking one of them, give it another name." ]
      | otherwise = []
    linesOf rs = case reverse (map lineOfRule rs) of
      [l] -> "line " <> l
      last' : earlier -> "lines " <> Text.intercalate ", " (reverse earlier) <> " and " <> last'
      [] -> ""
    hint = case alone of
      c : _ -> [ "To pick one, put a #TRACE with its qualified name before the first section heading (for example #TRACE " <> spelt c <> " AT 0 WITH) and run the command without --contract, or give one of the rules another name." ] <> rename <> topNote
      [] -> [ "To be sure of picking one, give one of the rules another name." ]

-- | A module with no directives: whoever runs it adds the one it wants
-- answered ("L4.Lts.Explore"'s replays, 'evalInModule').
withoutDirectives :: Module Resolved -> Module Resolved
withoutDirectives (MkModule a uri section) = MkModule a uri (go section)
  where
    go (MkSection sa sn saka sg decls) = MkSection sa sn saka sg (mapMaybe keep decls)
    keep = \ case
      Directive _ _ -> Nothing
      Section sa s  -> Just (Section sa (go s))
      other         -> Just other

-- | The trace as written, replayed: the residual and its marking, the steps
-- the run logged, and the contract clock the residual is relative to.
data Position = MkPosition
  { posResult   :: !EvalDirectiveResult
  , posSteps    :: ![DeonticStep]
    -- ^ the steps of the trace's own run ('dsOwn'), which say where it stands
  , posAllSteps :: ![DeonticStep]
    -- ^ and of every other run it needed too, in the order they were taken
  , posResidual :: !(Maybe (Value NF))
    -- ^ 'Nothing' when the directive errored or refused
  , posContext  :: !MarkingContext
  , posMarking  :: ![NormPlacement]
  , posClock    :: !Rational
    -- ^ the stamp of the last event scrutinised (else the @AT@): the clock
    -- every 'Remaining' countdown in the marking counts from
  , posClockKnown :: !Bool
    -- ^ 'False' only on a dated trace (Time Units U4) that nothing dates: no
    -- event was taken and its start could not be worked out (a section
    -- GIVEN has no value when a trace runs). 'posClock' is then 0, standing
    -- for that start, and every instant counts from it
  , posPending :: ![Pending]
    -- ^ what a BREACHED position is still waiting on, which its own residual
    -- no longer says ('carryBreach'); likewise what a position that is not
    -- breached still has running that its residual does not hold: on a side of
    -- an @ROR@ the machine dropped (legalese/l4-ide#1217), or on the other
    -- side of one it has fulfilled, which it runs one after the other when a
    -- side holds a refusal (@sibling-reads/ror-in-rand-swapped.l4@); empty for
    -- every other position
  , posUnread :: ![NormKey]
    -- ^ norms the log shows waiting behind a breach that no obligation the
    -- explorer holds accounts for: usually armed after the breach, so no
    -- position before it had them, or left running by an earlier call whose
    -- answer is what is explored ('outsetPosition')
  , posNamed :: ![Rational]
    -- ^ the stamps of the trace as written (its start and its events) that the
    -- file writes as a name or a computation and not as a number: the start as
    -- the evaluator gave it ('namedStamps'), and an event's time as the run
    -- works it out ('stampsOf'); a stamp that is not worked out is not
    -- here. They are read once for a trace and carried to every position a
    -- hypothetical leads to, so that the clock does not wait on the evaluator
    -- again for each candidate
  , posStamps :: ![Stamp]
    -- ^ one for each event the position's trace has been given, in the order the
    -- events are written: the time the run places it by, and the time it stands
    -- for ('Stamp'). Read once for a trace and carried to every position a
    -- hypothetical leads to, as 'posNamed' is, so that the clock, which is the
    -- time of the last event in the order the run takes them, does not wait on
    -- the evaluator again for each candidate (legalese/l4-ide#1348)
  , posReplayScope :: !(Set Unique)
    -- ^ the names the replay resolves when it evaluates a hypothetical: the
    -- module's own top-level bindings, as the replay's own pass built them
    -- ('replay' returns that heap; only its keys are kept), and the
    -- imports' ('rigEnv'). Builtins are known by their sort and are not
    -- listed. A local an obligation closed over — a pattern-bound or
    -- @GIVEN@-bound name — is not among them, which is how 'openLocals'
    -- tells the two apart without a second resolver.
  }

-- | An obligation a breached position is still waiting on. @A RAND B@ with @A@
-- breached is decided at once (the normal form of its value holds the blame
-- and nothing of @B@: the machine keeps @B@ beside it, for a run in more than
-- one call, and the normal form drops it, 'L4.Evaluate.ValueLazy.ValHeld'),
-- and yet the evaluator goes on scrutinising @B@ against every later
-- event, and later time adds its blame (smucclaw/l4-ide#1087). @B@'s
-- obligations are not in the breached position's residual, so they are carried
-- from the position the breach came of ('carryBreach').
data Pending = MkPending
  { pdRaw :: !(RawObligation NF)
    -- ^ as the position that held it had it, with its countdown moved to the
    -- clock of the position it is carried to, so that every reader of an
    -- obligation in force ('deadlineOf', 'openingOf', 'renderLive') reads it
    -- as it would read a live one
  , pdKey :: !NormKey
    -- ^ the log's own name for it, activation included, which is how a later
    -- position's log is held to still show the same obligation waiting
  }

-- | The obligations a position is waiting on: those of its residual, and those
-- carried ('carryBreach').
obligationsOf :: Position -> [RawObligation NF]
obligationsOf pos = maybe [] liveObligations pos.posResidual <> map (.pdRaw) pos.posPending

-- | The position a replay reached from this one, with what a breach left
-- standing carried over.
--
-- A position whose residual is @ValBreached@ is touched, and one that is not
-- breached and not fulfilled when the machine is still running something that
-- its residual does not hold (below). What is still waiting is what the log says: the 'Waiting' steps of the child. Each is held
-- to be an obligation of this position (its own residual's, or one it had
-- carried) by site, ACTIVATION and bearer, the activation so that a norm that
-- re-entered its site after the old one was taken is not mistaken for it, and
-- a bearer that one side has not forced yet agreeing with any. A waiting norm
-- that no obligation here accounts for is, usually, one armed after the breach,
-- by the continuation of one that was taken (the right side's @HENCE@): the
-- position before never held it. It can also be a member of an @EVERY@ that the
-- position did not hold as an obligation of its own (measured 2026-11-23 on
-- @every/run-lest.l4@). Either way no act or tick can be built for it, and it
-- is listed in 'posUnread' to be named, never dropped.
--
-- A residual that is not breached can be missing duties as well
-- (legalese/l4-ide#1217). When one side of an @ROR@ is lost the machine drops
-- it from the value but goes on running what is waiting in it, because its
-- later failures join the @ROR@'s breach if it is decided at that instant
-- (@(carol RAND duty dave) ROR erin@: after carol's act, dave's duty is due on
-- day 5 whatever erin does). The log says so: a norm is waiting that no live
-- obligation of the residual accounts for. Those are carried from the position
-- before, as for a breach, and the rest listed unread. Nothing is done unless
-- every live obligation of the residual has a waiting step of its own, so that
-- a norm left over is not one of those. The same happens to the other side of
-- an @ROR@ that has been fulfilled, when the machine runs the sides one after
-- the other (a refusal held by one side), and what it still waits on is carried.
--
-- What this does not carry (legalese/l4-ide#1225): the members of an @EVERY@ on
-- a lost side, and every duty when the residual's own obligations cannot all
-- be matched to a step (two uses of one rule for one party). They are named
-- unread where a site has more steps waiting than the residual has live
-- obligations. A duty the losing act itself armed was never held by the
-- position before, and is listed unread.
--
-- The carried obligation's countdown is moved to the child's clock from its
-- absolute deadline and opening, read at the clock they were counted from. A
-- deadline that cannot be read is carried as it was and reported by whoever
-- offers its tick. A deadline written as a name or an expression is read
-- through the 'Closed' reader, as 'deadlineOf' reads it anywhere else: carried
-- unread, its expression would be counted afresh from the child's clock, and
-- the deadline would land late by the gap.
carryBreach :: Closed -> Position -> Position -> IO Position
carryBreach closed parent child = case child.posResidual of
  Just (ValBreached _) -> do
    knownHere <- known parent
    carried <- for knownHere \ (raw, key) -> do
      moved <- retime closed parent child.posClock raw
      pure (MkPending {pdRaw = moved, pdKey = key})
    let waiting = waitingNorms child.posSteps
        still = [ p | p <- carried, any (sameKey p.pdKey) waiting ]
        unread = [ k | k <- waiting, not (any (\ p -> sameKey p.pdKey k) still) ]
    pure child {posPending = still, posUnread = unread}
  Just ValFulfilled -> pure child
  Just residual -> do
    let live = liveObligations residual
    mine <- matchKeys [ (raw, keysFor child raw) | raw <- live ]
    let waiting = nubBy sameActivation (waitingNorms child.posSteps)
        -- a member of an @EVERY@ is the join's to carry (it has its own
        -- handling and, for a breach, its own note above), so only a norm that
        -- is not a member is taken here
        stranded = [ k | k <- waiting, isNothing k.nkMember, not (any (sameKey k . snd) mine) ]
        -- what is left over that is not carried is still named (legalese/l4-ide#1225): wherever a site has more steps
        -- waiting than the residual has live obligations, something is running there that the residual does not hold,
        -- and which of the steps it is cannot always be told, so all of the site's are named
        -- only where the log holds a failure or a decided ROR, which is how a side comes to be lost or dropped: a barrier
        -- that is beside neither has more members waiting than the residual lists them as live, and it is not named.
        -- The gate is a heuristic: a barrier beside a lost side whose own LEST has fired has members that no longer run,
        -- and they are named all the same (loud, exit 2, not a wrong answer)
        failed = or [ True | s <- child.posSteps, isFailure s.dsOutcome ]
        liveSites = [ (renderLive child.posContext raw).lnSite | raw <- live ]
        beyond = [ k | failed, k <- waiting
                     , length [ () | w <- waiting, w.nkSite == k.nkSite ] > length [ () | site <- liveSites, site == k.nkSite ] ]
        members = [ k | k <- beyond, isJust k.nkMember ]
    if length mine /= length live
      then pure child {posUnread = beyond}
      else if null stranded
        then pure child {posUnread = members}
        else do
          knownHere <- known parent
          carried <- for [ (raw, key) | (raw, key) <- knownHere, any (sameKey key) stranded ] \ (raw, key) -> do
            moved <- retime closed parent child.posClock raw
            pure (MkPending {pdRaw = moved, pdKey = key})
          let unread = [ k | k <- stranded, not (any (\ p -> sameKey p.pdKey k) carried) ]
          pure child {posPending = carried, posUnread = unread <> [ k | k <- members, not (any (sameActivation k) unread) ]}
  Nothing -> pure child
  where
    known pos = case pos.posResidual of
      Just (ValBreached _) -> pure [ (p.pdRaw, p.pdKey) | p <- pos.posPending ]
      Just residual -> do
        own <- matchKeys [ (raw, keysFor pos raw) | raw <- liveObligations residual ]
        pure (own <> [ (p.pdRaw, p.pdKey) | p <- pos.posPending ])
      Nothing -> pure []
    -- the 'Waiting' steps a raw obligation is the subject of: its site, and its
    -- bearer when the position has forced it
    keysFor pos raw =
      let live = renderLive pos.posContext raw
          waits = [ k | k <- waitingNorms pos.posSteps, k.nkSite == live.lnSite ]
      in case live.lnBearer of
           KnownParty name -> [ k | k <- waits, maybe True (== name) k.nkBearerName ]
           UnforcedParty _ -> waits
    sameKey a b = sameActivation a b && bearerAgrees a b
    sameActivation a b = a.nkSite == b.nkSite && a.nkActivation == b.nkActivation
    isFailure = \ case
      Breached _     -> True
      Matched ToBreach -> True
      Expired ToBreach _ -> True
      -- a barrier whose join deadline passed, or whose member failed, and that breaches
      JoinExpired ToBreach _ -> True
      JoinFailed ToBreach -> True
      -- an ROR decided on one side: the other is dropped from the value and may still run
      Joined ValROr _ -> True
      _ -> False
    bearerAgrees a b = case (a.nkBearerName, b.nkBearerName) of
      (Just x, Just y) -> x == y
      _                -> True
    -- Each obligation is given the waiting step that is its own, when that can be
    -- told. 'keysFor' lists the steps an obligation could be the subject of: its
    -- site, and its bearer when the position has forced it, so a bearer that was
    -- not yet forced agrees with any, and so does a step with no name yet (one
    -- armed after an event, which no event has been compared against). Two uses of
    -- one rule share their site, so each has both uses' steps among its candidates.
    --
    -- A step whose name is KNOWN and is another party's than the obligation's
    -- bearer is not a candidate: this is what tells apart two uses with different
    -- bearers when one of them is not forced yet. It holds because the machine
    -- names a step only once it has forced the party, and a name is then the
    -- party's value; an unforced party reads back as the variable that holds it
    -- (@who@), which is not the name of a step unless a rule input is named like
    -- a constructor, and then the step is merely not ruled out and the result is
    -- loud, not wrong. A name that is missing is no evidence and a name that is
    -- there is. It is applied only to names that
    -- are plain words on both sides (an enumeration's constructor), where the
    -- machine and the explorer print a party alike; a party printed otherwise is
    -- not told apart this way, and keeps its candidates.
    --
    -- What this relies on is that every live obligation has a waiting step of its
    -- own. The machine logs one for each norm still running when the events end
    -- (@P2b@ in @L4.EvaluateLazy.Machine@, with the deontic log on, as it is for
    -- the explorer), so it holds by construction. A waiting step that is nobody's
    -- here can exist: the obligations of a lost @ROR@ side still run
    -- (legalese/l4-ide#1217). Such a step is excluded by its bearer when that is
    -- known, and otherwise leaves its site with more than one candidate, which is
    -- not carried. Comparing the number of live obligations at a site with the
    -- number of steps still waiting there is not the test: it refused carries
    -- that were right (the @stale@ contract of
    -- @jl4/examples/explore/breach-order/breach-order.l4@, pinned in block 14 of
    -- @LtsExploreSpec@).
    --
    -- An obligation whose only remaining candidate is a step takes it, and the
    -- step is no longer a candidate of the others, which may leave one of them with
    -- a single candidate in turn. A step that two obligations are both left with,
    -- and nothing else, goes to neither, and neither is carried; and an obligation
    -- with several candidates is not carried either: a step with no name yet could
    -- be the bearer's, and a guess pairs two uses of the same party the wrong way
    -- round, which gives an act the run does not accept (legalese/l4-ide#1191, the
    -- review of 2026-12-22). An obligation that is not carried is named unread,
    -- where its act or tick would have been drawn.
    matchKeys :: [(RawObligation NF, [NormKey])] -> IO [(RawObligation NF, NormKey)]
    matchKeys pending0 = do
      withBearer <- for pending0 \ (raw, ks) -> (\ t -> (raw, ks, t)) <$> bearerText raw
      let candidates =
            [ (i, raw, [ k | k <- ks, not (differs t k) ])
            | (i, (raw, ks, t)) <- zip [0 :: Int ..] withBearer ]
      pure (map (\ (_, raw, k) -> (raw, k)) (sortOn (\ (i, _, _) -> i) (go [] candidates)))
      where
        sameExact a b = a.nkSite == b.nkSite && a.nkActivation == b.nkActivation
        differs t k = case (t, k.nkBearerName) of
          (Just a, Just b) -> isWord a && isWord b && a /= b
          _ -> False
        isWord x = case Text.uncons x of
          Just (c, rest) -> isAlpha c && Text.all (\ ch -> isAlphaNum ch || ch == '_') rest
          Nothing -> False
        go _ [] = []
        go taken pending =
          let avail ks = [ k | k <- ks, not (any (sameExact k) taken) ]
              soles = [ (i, raw, k) | (i, raw, ks) <- pending, [k] <- [avail ks] ]
              claims k = length [ () | (_, _, k') <- soles, sameExact k k' ]
              firm = [ f | f@(_, _, k) <- soles, claims k == 1 ]
              clashing = [ c | c@(_, _, k) <- soles, claims k > 1 ]
          in if null firm
               then []
               else firm
                 <> go ([ k | (_, _, k) <- firm <> clashing ] <> taken)
                       [ p | p@(i, _, _) <- pending, i `notElem` [ j | (j, _, _) <- firm <> clashing ] ]
        -- the party as the machine renders a bearer, when the obligation's environment gives it
        bearerText raw = do
          party <- either (fmap Just . reifyExpr raw.roEnv) (reifyNF . MkNF) raw.roParty
          pure (prettyLayout <$> party)

-- | The norms the log says are waiting. A step an earlier call logged for a
-- norm that this one went on with ('nkResumes') says where that call ended,
-- and is left out: the norm's own later steps say what became of it.
waitingNorms :: [DeonticStep] -> [NormKey]
waitingNorms steps =
  [ k | s <- steps, Waiting <- [s.dsOutcome], Just k <- [s.dsNorm], (k.nkSite, k.nkActivation) `Set.notMember` resumed ]
  where
    resumed = Set.fromList [ (k.nkSite, a) | s <- steps, Just k <- [s.dsNorm], Just a <- [k.nkResumes] ]

-- | The position a contract starts from, with what is waiting there and is not
-- in its residual named ('posUnread'). A contract that is what an earlier
-- @EVALTRACE@ returned can stand in breach, or have lost a side of an @ROR@,
-- with duties still running that its answer does not say
-- ('L4.Evaluate.ValueLazy.ValHeld'), and so can one that is born with a
-- @BREACH@ beside a duty. There is no position before it to carry them from
-- ('carryBreach'), so no act or tick can be built for them.
outsetPosition :: Closed -> Position -> IO Position
outsetPosition closed pos = carryBreach closed pos {posResidual = Nothing, posPending = []} pos

-- | An obligation, with the countdowns it counted from one clock moved to
-- count from another: the deadline and the opening are read as instants at the
-- first ('deadlineOf', 'openingOf') and written back as remaining at the
-- second. One whose deadline is not known is left as it was. The first clock
-- is the position's the obligation was read in.
retime :: Closed -> Position -> Rational -> RawObligation NF -> IO (RawObligation NF)
retime closed from dest raw
  | origin == dest = pure raw
  | otherwise = do
      due <- deadlineOf closed from raw
      open <- openingOf closed from raw
      let opensLater = case open of
            Just (Right o) | o > dest -> Just o
            _                      -> Nothing
          opens' = case open of
            Just (Right _) -> Right (fmap (\ o -> ValNumber (o - dest)) opensLater)
            _              -> raw.roOpens
          due' = case due of
            Right d -> Right (ValNumber (d - fromMaybe dest opensLater))
            Left _  -> raw.roDue
      pure raw {roOpens = opens', roDue = due'}
  where
    origin = from.posClock

-- | Replay the trace as written. A start or a stamp the file writes as a name
-- is worked out by the evaluator ('namedStamps', with 'closedIn').
position :: Rig -> Trace -> IO (Maybe Position)
position rig = positionWith (closedIn rig) rig

-- | 'position', with the stamps that are not numbers read by the reader given.
-- 'literalOnly' works nothing out, so the position's clock is then the
-- literal stamps and what the log says, as it was before a name was read
-- ('enabledSet' gives it, for the durable ledger).
positionWith :: Closed -> Rig -> Trace -> IO (Maybe Position)
positionWith closed rig tr = do
  replayed <- replay rig tr []
  startNamed <- namedStamps closed [tr.trStart]
  stamps <- stampsOf closed tr.trStart tr.trEvents
  let named = startNamed <> namedOf tr.trEvents stamps
  traverse atItsOwnClock (positionFrom rig tr [] named stamps replayed)

-- | Everything here takes an obligation's countdowns to run from the
-- position's clock. One does not: a duty that an earlier @EVALTRACE@ left
-- waiting, in a trace that starts later than that call ended and has taken no
-- event yet. It counts from where that call ended (legalese/l4-ide#1273), which
-- the residual keeps ('lifecycleClockUnique'). So its edges are written again as
-- the position's clock has them: what is left is less by the time between the
-- two, and can be less than nothing; and a @WITHIN@ or an @AFTER@ that no event
-- has measured yet is said to count from that instant (@WITHIN 5 OF 2@).
--
-- An @AFTER@ written as a name or an expression is said to count from that
-- instant too, whether or not anything has worked it out yet: it is not known
-- here until something has, and is then counted from the right place
-- ('openingOf', 'deadlineOf'). Only an @AFTER@ that is a date is left alone,
-- because it counts from nothing.
atItsOwnClock :: Position -> IO Position
atItsOwnClock pos = case pos.posResidual of
  Just v | any stands (liveObligations v) -> do
    v' <- go v
    pure pos {posResidual = Just v', posMarking = markingOf pos.posContext v'}
  _ -> pure pos
  where
    stands raw = Map.member lifecycleClockUnique raw.roEnv
    go = \ case
      ValObligation env party act opens due hence lest -> do
        clock <- keptClock env
        pure case clock of
          Just at | at /= pos.posClock ->
            let (opens', due') = from at opens due in ValObligation env party act opens' due' hence lest
          _ -> ValObligation env party act opens due hence lest
      ValROp env op l r -> ValROp env op <$> traverse go l <*> traverse go r
      v -> pure v
    keptClock env = carriedInstant env lifecycleClockUnique
    from at opens due =
      ( case opens of
          Right (Just (ValNumber o)) -> Right (if o > gap then Just (ValNumber (o - gap)) else Nothing)
          Left (Just (MkOpening ann o Nothing)) | not (isDate o) -> Left (Just (MkOpening ann o (Just instant)))
          _ -> opens
      , case (due, opens) of
          -- what is left counts from the opening while the window is closed
          (Right (ValNumber r), Right (Just (ValNumber o))) | o > gap -> Right (ValNumber r)
                                                            | otherwise -> Right (ValNumber (o + r - gap))
          (Right (ValNumber r), _) -> Right (ValNumber (r - gap))
          (Left (Just (MkDeadline ann d Nothing)), Left Nothing)  -> Left (Just (MkDeadline ann d (Just instant)))
          (Left (Just (MkDeadline ann d Nothing)), Right Nothing) -> Left (Just (MkDeadline ann d (Just instant)))
          _ -> due )
      where
        gap = pos.posClock - at
        isDate e = case view annInfo (getAnno e) of
          Just (TypeInfo (TyApp _ n []) _) -> getUnique n == TypeCheck.dateUnique
          _ -> False
        instant = AnchorAt emptyAnno (Lit emptyAnno (NumericLit emptyAnno at))

-- | The position a replay of the trace, with these events appended, stands
-- at. 'position' is this with nothing appended; 'tryCandidateFrom' is this
-- with the hypothetical appended, read off the same replay that classified
-- it. The stamps the file writes as names, worked out already ('namedStamps'),
-- are handed in, and so is a 'Stamp' for each event of the trace and of the
-- appended ones, in the order they are written (the two lists run together).
--
-- A trace that starts at a number stands where the run does. For a contract that
-- has not ended that is the clock its live obligations end at, which the run's
-- log has: the clock of the steps that say "no more events; still waiting"
-- ('Waiting'), one for each obligation that is live when the events run out. The
-- run's clock is read there, and not from the order of the log or the text of the
-- trace, because the machine does not log the events in the order it takes them
-- when an alternative is held apart from the other (@ROR@, the log of the first
-- alternative over every event and then the second's, legalese/l4-ide#1351):
-- the last event in the log can be one the live alternative looked at long
-- before. A @WAITUNTIL@ written after a later event moves it back, as it does
-- the run's, an event given as an expression whose time the text does not show
-- (a rule that names an event) has its time, and so does one whose time reads
-- something outside the run that the run has (a ledger). Every live obligation has
-- looked at every event, so they end at one clock; the latest is taken if ever
-- they do not. A contract that ended early is looked at no further: an
-- event written after the end is in the text only, and the clock is the later of
-- the time of the last event written, in the run's order ('eventsInRunOrder'),
-- and the time of the last event the run looked at (the stamp of the last event a
-- step of its own log is for, a re-offered look not counted), so that it stands
-- where it ended or at that event if that is later. That is the one rule for
-- this clock, here (legalese/l4-ide#1348). Before the run has looked at an event
-- (a trace with no event) an obligation stands where it was left, and the clock
-- is not read from it: a duty an earlier call left at 2 stands at 2 in a trace
-- that begins at 4 (legalese/l4-ide#1273). The clock is then read as an ended
-- contract's is, from the last event written and the last one looked at, and a
-- trace with no event, or none the log has a step for, stands at the largest of
-- the stamps, the start and the clocks that the trace's own run logged, as it
-- did. The same is done for a live contract whose log has no waiting step with a
-- clock; no such case has been found with an event.
positionFrom :: Rig -> Trace -> [Expr Resolved] -> [Rational] -> [Stamp] -> (Environment, Maybe (EvalDirectiveResult, [DeonticStep])) -> Maybe Position
positionFrom rig tr extra named stamps (topLevel, mres) = flip fmap mres \ (res, allSteps) ->
  let steps = filter (.dsOwn) allSteps
      ctx = contextOf steps
      residual = case res.result of
        Reduction (Reduced (MkNF v)) -> Just v
        _                            -> Nothing
      literalStamps = mapMaybe literalStamp (tr.trStart : tr.trEvents <> extra) <> named
      loggedClocks  = mapMaybe (.dsClock) steps
      -- A dated trace (Time Units U4) writes its start and stamps as DATEs,
      -- none of them a literal, and the machine runs it on their serials. So
      -- its clock is read from the run: the stamp of every event the log
      -- shows taken, as the machine lowered it, and, for the start, the
      -- clock the residual stands at ('DatedDisplay.displayClock'), beside
      -- the hypothetical's own stamp, which is a serial already. A number
      -- trace is read exactly as before.
      datedStamps = case res.dated of
        Just d | isDatedResult res.dated -> Just $
          mapMaybe literalStamp extra
          <> loggedClocks
          <> [ e.ekStamp | s <- steps, Just e <- [s.dsEvent] ]
          <> maybeToList d.displayClock
        _ -> Nothing
      -- the time of the last event in the order the run takes them, as the trace
      -- is written, when the stamps are the events' own
      lastWritten
        | length stamps == length tr.trEvents + length extra
        , st : _ <- reverse (eventsInRunOrder [ (x.stPlace, x) | x <- stamps ]) = st.stTime
        | otherwise = Nothing
      -- the time of the last event the run looked at, from its log: a look at an
      -- event that an obligation handed on is not a look at a later event
      lastLooked = listToMaybe
        [ e.ekStamp | s <- reverse steps, s.dsScrutiny /= Reoffered, Just e <- [s.dsEvent] ]
      -- a contract that is done: fulfilled, or in breach
      ended = case residual of
        Just ValFulfilled     -> True
        Just (ValBreached _)  -> True
        _                     -> False
      -- the clock the live obligations end at: where the run's log says "no more
      -- events; still waiting", the latest if they differ
      endClock = case [ c | s <- steps, Waiting <- [s.dsOutcome], Just c <- [s.dsClock] ] of
        [] -> Nothing
        cs -> Just (maximum cs)
      -- only once the run has looked at an event: before that an obligation stands
      -- where it was left, which can be earlier than the trace's start (a duty an
      -- earlier call left, and a trace that begins later than the call ended)
      numberClock = case (ended, endClock, lastLooked) of
        (False, Just c, Just _) -> Just c
        _ -> case (lastWritten, lastLooked) of
          (Just w, Just l) -> Just (max w l)
          (w, l)           -> maybe l Just w
  in MkPosition
      { posResult   = res
      , posSteps    = steps
      , posAllSteps = allSteps
      , posResidual = residual
      , posContext  = ctx
      , posMarking  = maybe [] (markingOf ctx) residual
      -- no floor: a trace that starts below 0 has its clock below 0. A trace
      -- with no stamp that can be read at all (a start the evaluator could not
      -- work out either, no event yet) is read as 0, which is the one case left
      -- where the clock is a guess; "L4.Lts.Explore" reads such a start first
      -- and hands the replay a literal
      , posClock    = case (datedStamps, numberClock) of
          (Nothing, Just at) -> at
          _ -> case fromMaybe (literalStamps <> loggedClocks) datedStamps of
            [] -> 0
            ss -> maximum ss
      , posClockKnown = maybe True (not . null) datedStamps
      , posPending  = []
      , posUnread   = []
      , posNamed    = named
      , posStamps   = stamps
      , posReplayScope = Map.keysSet topLevel <> Map.keysSet rig.rigEnv
      }

-- | What the evaluator says each of these stamps is, for those the file does
-- not write as a number: a trace's start, written as a name or a computation
-- (@`start`@, @`start` PLUS 2@). Each is run as an @#EVAL@ in the module, beside
-- no other directive ('evalInModule'), under the counted budgets of a
-- directive and no tighter bound: a start is a number that the clock begins
-- from, which a clock that goes without it would guess as 0, so it is worked out
-- however long it takes, as it was before an event's time was held to the
-- bound the run puts on one ('stampsOf'; legalese/l4-ide#1349, decided by
-- Claude 2026-12-25, pending Meng's review). One that does not come to a
-- number is left out, and the clock then goes without it. A stamp that is a date
-- belongs to a dated trace, whose clock is read from the run ('positionFrom'),
-- and is not run here. With 'literalOnly' nothing is run.
namedStamps :: Closed -> [Expr Resolved] -> IO [Rational]
namedStamps closed stamps = case closed.clEval of
  Nothing -> pure []
  Just ev -> fmap catMaybes $ for [ x | x <- stamps, isNothing (literalStamp x), not (isDatedStart x) ] \ x ->
    ev x >>= pure . \ case
      Right (ValNumber r) -> Just r
      _                   -> Nothing

-- | The times of the events that the file writes as a name or a computation, as
-- the run works them out ('posNamed'), from the events' 'Stamp's.
namedOf :: [Expr Resolved] -> [Stamp] -> [Rational]
namedOf events stamps =
  [ v | (e, st) <- zip events stamps, Just at <- [stampExpr e], isNothing (literalStamp at), Just v <- [st.stTime] ]

-- | What one event of a trace stands for: the time the run places it by when it
-- puts the trace's events in order ('placementsOf'), and the time it stands for,
-- which is the clock when it is the last of them. A @WAITUNTIL@ is placed by
-- nothing and stands for its time, worked out as a placed time is. An event
-- whose time the run cannot work out before the events (it fails, goes over its
-- own bound, needs an effect or a ledger) stands for no time, and the clock goes
-- without it (legalese/l4-ide#1349).
data Stamp = MkStamp
  { stPlace :: !(Maybe Rational)
  , stTime  :: !(Maybe Rational)
  }
  deriving stock (Eq, Show)

-- | The time the run places each event of a trace by ('eventsInRunOrder'), in
-- the order the events are given. Which events are placed, and by what, is
-- 'eventTimeExpr''s to say, as it is for the run: an event's time that is a
-- number written out is its own placement, and one that is a name or an
-- expression is what the run works it out to ('clPlace', which does it as the
-- run does, so that a time the run cannot place is not placed here either).
-- 'Nothing' for a @WAITUNTIL@ and for an event given as any other expression, and
-- for every event of a trace that starts at a date, whose events run as they are
-- written.
placementsOf :: Closed -> Expr Resolved -> [Expr Resolved] -> IO [Maybe Rational]
placementsOf closed start events
  | isDatedStart start = pure (map (const Nothing) events)
  | otherwise = for events \ e -> case eventTimeExpr e of
      Nothing -> pure Nothing
      Just at -> case literalStamp at of
        Just r -> pure (Just r)
        Nothing -> maybe (pure Nothing) ($ at) closed.clPlace

-- | What the run places one time by, worked out from outside a run
-- ('L4.EvaluateLazy.placeTimesIn'): in the module's own environment and on the
-- configuration the rig carries, with the opt-in time and memory limits the
-- command was given.
placeOne :: Rig -> Expr Resolved -> IO (Maybe Rational)
placeOne rig at = do
  let MkModule a uri (MkSection sa sn saka sg decls) = withoutDirectives rig.rigModule
      carrier = Directive emptyAnno (LazyEval emptyAnno (Lit emptyAnno (NumericLit emptyAnno 0)))
      m' = MkModule a uri (MkSection sa sn saka sg (decls <> [carrier]))
  worked <- placeTimesIn rig.rigConfig rig.rigEntityInfo rig.rigEnv m' [at]
  pure (listToMaybe worked >>= id)

-- | The 'Stamp' of each event of a trace, in the order the events are given.
-- The time an event stands for is read where it is a literal, and for a name or
-- a computation as the run works it out ('clPlace', under the bound the run puts
-- on a time: one that is not worked out is left out of the clock, and the
-- time of a trace's start is not read here, 'namedStamps'); with 'literalOnly'
-- nothing is worked out.
stampsOf :: Closed -> Expr Resolved -> [Expr Resolved] -> IO [Stamp]
stampsOf closed start events = do
  placed <- placementsOf closed start events
  for (zip events placed) \ (e, place) -> do
    time <- case stampExpr e of
      Nothing -> pure Nothing
      Just at -> case literalStamp at of
        Just r -> pure (Just r)
        -- the time the run places the event by is the time worked out, by the
        -- same function: it is not worked out again, and one that was not
        -- worked out is not worked out the second time
        Nothing | placementTried e -> pure place
                | otherwise -> maybe (pure Nothing) ($ at) closed.clPlace
    pure (MkStamp {stPlace = place, stTime = time})
  where
    -- an event whose time 'placementsOf' tried to work out: one the run places
    -- by its time, on a trace that is not dated
    placementTried e = not (isDatedStart start) && isJust (eventTimeExpr e)

-- | The expression that gives an authored event its stamp: the time the run
-- places it by ('eventTimeExpr'), or the argument of a @WAITUNTIL t@.
stampExpr :: Expr Resolved -> Maybe (Expr Resolved)
stampExpr e = case eventTimeExpr e of
  Just at -> Just at
  Nothing -> case e of
    App _ f [at] | getUnique f == TypeCheck.waitUntilUnique -> Just at
    _ -> Nothing

-- | The stamp an authored event carries, when it is a literal: its time
-- ('stampExpr') or a bare number (the @AT@ itself).
literalStamp :: Expr Resolved -> Maybe Rational
literalStamp = \ case
  Lit _ (NumericLit _ r) -> Just r
  e -> stampExpr e >>= literalStamp

-- | The 'Stamp' of an event whose time is a literal, as a hypothetical's is: an
-- act is placed by its time, a @WAITUNTIL@ by nothing.
literalStampOf :: Expr Resolved -> Stamp
literalStampOf e = MkStamp
  { stPlace = eventTimeExpr e >>= literalStamp
  , stTime = literalStamp e
  }

-- | An event that has not happened.
data Hypothetical
  = Act
      { hyParty  :: !(Expr Resolved)
      , hyAction :: !(Expr Resolved)
      , hyAt     :: !Rational
      }
    -- ^ endpoint 22: @PARTY p DOES a AT t@
  | Tick { hyAt :: !Rational }
    -- ^ endpoint 24: nothing happens until @t@ — a @WAITUNTIL t@
  deriving stock (Eq, Show)

-- | The hypothetical as an authored event would be, ready to append.
hypotheticalExpr :: Hypothetical -> Expr Resolved
hypotheticalExpr = \ case
  Act p a t -> Event emptyAnno (MkEvent emptyAnno p a (stamp t) False)
  Tick t    -> App emptyAnno TypeCheck.waitUntilRef [stamp t]
  where
    stamp t = Lit emptyAnno (NumericLit emptyAnno t)

-- | Where a candidate came from.
data CandidateKind
  = ActBy !LiveNorm
    -- ^ the act that is this obligation's own @(party, action)@ shape
  | TickPast !Rational ![LiveNorm]
    -- ^ a tick past this deadline (absolute, on the contract clock), and the
    -- obligations whose countdown ends there
  | NoTick !LiveNorm
    -- ^ this obligation's deadline could not be read ('deadlineOf' says
    -- why: its @WITHIN@ reads something only a run works out, or working it
    -- out failed), so no tick is offered for it; listed rather than dropped
  deriving stock (Eq, Show)

data Candidate = MkCandidate
  { cdKind         :: !CandidateKind
  , cdHypothetical :: !(Either Text Hypothetical)
    -- ^ 'Left' names why the shape could not be instantiated
  , cdShape        :: !(Maybe (Expr Resolved))
    -- ^ for an act, the action as far as the residual could instantiate it
    -- ('patternExpr' then 'reifyExpr'), kept for NAMING the candidate even
    -- when 'cdHypothetical' is 'Left' because a local in it is still open
    -- ('closedAction'): a refused @Receipt theLandlord t amount@ under a
    -- fork still says which member @t@ is. A pattern that BINDS keeps its
    -- binder standing by its own name here, so the shape is the SET's:
    -- @Pay (Tenant OF "Alice") (Landlord OF "Ms Ng") amount@. 'Nothing'
    -- when the pattern has no expression form at all (a list pattern), and
    -- for a tick.
  , cdBound        :: !(Maybe BoundAct)
    -- ^ when the action pattern binds: what the set is, and the witness the
    -- hypothetical carries. 'Nothing' for every other candidate.
  , cdRefused      :: !(Maybe Text)
    -- ^ why the act's value could not be worked out ('workedOperand'), in one
    -- line: the act is refused with it, a bound one included, and is not replayed
  , cdStep         :: !(Maybe StepRef)
    -- ^ for an act, which obligation of the position it was built for, as the
    -- position's own steps name it ('stepRefs'). 'Nothing' for a tick, and for
    -- an act whose obligation the steps do not single out
  , cdObligation   :: !(Maybe Int)
    -- ^ for an act, the place of its obligation among the position's live
    -- obligations ('obligationsOf'), which is how the explorer finds the
    -- obligation again: not by its 'LiveNorm', which two uses of one rule
    -- share (legalese/l4-ide#1170). 'Nothing' for a tick.
  , cdTickOf       :: ![Int]
    -- ^ for a 'TickPast', the places ('cdObligation') of the obligations whose
    -- countdown ends there, one for each norm of its 'cdKind' and in its order;
    -- for a 'NoTick', the place of its obligation; empty for an act. How a
    -- report finds the act and the deadline of each of two obligations that
    -- 'LiveNorm' does not tell apart (legalese/l4-ide#1166)
  }
  deriving stock (Eq, Show)

-- | An obligation of the position, as the machine's steps name it: the place its
-- action is written, and which entry into that place it is ('NormKey.nkSite',
-- 'NormKey.nkActivation'). It is not its party's name: one rule used for two
-- obligations writes both at one place, and two parties can print alike and
-- differ.
data StepRef = MkStepRef
  { srSite       :: !(Maybe SrcRange)
  , srActivation :: !Int
  }
  deriving stock (Eq, Ord, Show)

-- | The 'StepRef' a step of the log is for.
stepRefOf :: NormKey -> StepRef
stepRefOf k = MkStepRef {srSite = k.nkSite, srActivation = k.nkActivation}

-- | The 'StepRef' of each obligation the position is waiting on, given as the
-- norms of 'obligationsOf' in its order, read off the position's steps.
--
-- Every obligation in force at the end of a trace logged one 'Waiting' step,
-- when the events ran out, and it carries the obligation's key. The step does
-- not say which obligation it belongs to beyond its place, so the pairing is
-- made by order: every operand of an @RAND@ or @ROR@ takes each event, the end
-- of the events included, left first (Note [Operands in step] in
-- "L4.EvaluateLazy.Machine"), and an @ROR@ held off the in-step path runs its
-- left alternative over every event first. Either way the 'Waiting' steps of
-- the obligations at one place come in the order the residual holds those
-- obligations in, and the /i/-th obligation at a place is paired with the
-- /i/-th 'Waiting' step there.
--
-- That holds only when the two have the same length. An obligation can have
-- logged a 'Waiting' step and not be in force at the end: the alternative of an
-- @ROR@ whose other alternative was fulfilled goes with its compound. Then a
-- place has more 'Waiting' steps than obligations in force, which of them
-- belongs to which cannot be told from the steps, and none of the obligations
-- at that place is paired: they get 'Nothing'. An obligation the position
-- carried from the one before it ('posPending') is paired by the key it was
-- carried with, and its step is not among those the others are paired from.
-- A member of an @EVERY@ is not paired at all: the members of one place differ
-- in their party, which is how they are told apart ('confirmAct').
stepRefs :: Position -> [LiveNorm] -> [Maybe StepRef]
stepRefs pos norms = go Map.empty liveNorms <> [ Just (stepRefOf p.pdKey) | p <- pos.posPending ]
  where
    liveNorms = take (length (maybe [] liveObligations pos.posResidual)) norms
    carried = Set.fromList [ stepRefOf p.pdKey | p <- pos.posPending ]
    waiting :: Map.Map (Maybe SrcRange) [Int]
    waiting = Map.fromListWith (flip (<>))
      [ (k.nkSite, [k.nkActivation])
      | k <- waitingNorms pos.posSteps, isNothing k.nkMember, not (Set.member (stepRefOf k) carried) ]
    inForce :: Map.Map (Maybe SrcRange) Int
    inForce = Map.fromListWith (+) [ (n.lnSite, 1) | n <- liveNorms, isNothing n.lnMember ]
    go _ [] = []
    go seen (n : ns)
      | isJust n.lnMember = Nothing : go seen ns
      | otherwise =
          let rank = Map.findWithDefault 0 n.lnSite seen
              acts = Map.findWithDefault [] n.lnSite waiting
              ref
                | length acts == Map.findWithDefault 0 n.lnSite inForce
                , Just a <- listToMaybe (drop rank acts) = Just (MkStepRef n.lnSite a)
                | otherwise = Nothing
          in ref : go (Map.insertWith (+) n.lnSite (1 :: Int) seen) ns

-- | An action pattern that BINDS a variable describes a SET of acts rather
-- than one act. The what-if answers for the set by replaying ONE act drawn
-- from it, and this is what it knows about the set.
--
-- __What is checked and what is asserted are different things__, and that
-- split is the reason this is a type rather than a sentence in the
-- renderer. CHECKED, by the replay, exactly as any other candidate is: that
-- the act carrying 'baWitness' in the binder's place is TAKEN by an
-- obligation in force, and what the machine then does with the whole
-- contract. ASSERTED, from the rule's own text: that the binder matches
-- whatever the event carries. That second one is the language's pattern
-- semantics — a 'PatVar' binds, it does not test — and not a second reading
-- of the deontic machine, which is what §2.4 forbids. A @PROVIDED@ guard
-- that NAMES the binder does test it; then 'baGuard' carries the guard, as
-- the rule wrote it with whatever the residual has already computed read
-- back into it, and the assertion narrows to "any value for which this
-- holds".
--
-- A witness the contract passes over confirms nothing about the set, and
-- 'confirmBound' turns that outcome into an 'Untried' rather than let it
-- read as the contract's answer for every value.
data BoundAct = MkBoundAct
  { baScope   :: !BoundScope
  , baModal   :: !DeonticModal
    -- ^ the obligation's own modal. An act drawn from the set of a @MUST@
    -- is being asked what would DISCHARGE it; the same act under a
    -- @SHANT@ is being asked what would BREACH it, and one sentence for
    -- both tells a prohibition's reader the opposite of what the rule
    -- does ('witnessPassedOver')
  , baBinders :: ![Resolved]
    -- ^ the variables the pattern binds, in source order
  , baGuard   :: !(Maybe Text)
    -- ^ the @PROVIDED@ guard, when it names a binder: read through the
    -- residual's heap ('reifyExpr') and printed, so the promissory note's
    -- threshold arrives as the number the machine computed rather than as
    -- the name of the expression that computes it
  , baWitness :: !(Either Text [(Resolved, Expr Resolved)])
    -- ^ the value each binder takes in the act that was replayed, or why no
    -- act could be built
  }
  deriving stock (Eq, Show)

-- | Where in the action a binder sits, which is what the set is: the whole
-- act, or this act with one operand free.
data BoundScope
  = BoundWholeAction
    -- ^ the binder IS the action (@PARTY B MUST return@): any act by the
    -- bearer matches
  | BoundArgument
    -- ^ the binder is an operand (@Pay t theLandlord amount@): this act,
    -- with any value in that place
  deriving stock (Eq, Show)

-- | Read the candidates off the position. In 'IO' because instantiating an
-- @EXACTLY e@ reads the residual's heap ('reifyExpr').
--
-- Each candidate's 'LiveNorm' is rendered ('renderLive') from the very
-- 'RawObligation' its act is built from, so the label and the act cannot
-- come apart; the position's 'posMarking' is not consulted here.
--
-- A deadline is read as the reader given to 'candidatesWith' reads it.
-- 'candidatesOf' gives 'literalOnly', which works nothing out, so its
-- callers read deadlines as they did before smucclaw/l4-ide#1107: the durable
-- ledger ("L4.Ledger.Replay"), whose due ticks would otherwise change, opted
-- in to nothing. @l4 lts@ gives 'closedIn' ('enabledSetWith'), and @l4
-- explore@ its own cached one.
--
-- The ledger reads a deadline at two call sites, and each is on
-- 'literalOnly'. This function, which @Replay.replay@ calls, dates the due
-- ticks and the position's @nextDeadline@ ('L4.Ledger.Append.positionOf'
-- takes it from the replay), so the service's @deadlinePassed@, which it
-- says only of a @nextDeadline@ it has, is @false@ of a deadline written as
-- a name until an event. 'enabledSet', which @Replay.positionAt@ calls,
-- words the position's enabled set and its @deadlineNotKnown@, and so says
-- "not known here" of a deadline @l4 lts@ now dates. The position's reply is
-- one for the route and for the MCP tool (@positionReply@). Reading both
-- sites as @l4 lts@ does means changing both.
--
-- That the ledger stays literal-only at both is ruled by Meng 2026-11-29
-- (card S4, Explore Deadline Rulings, option A): the target is that it reads as @l4 lts@ does,
-- to land, or be ruled out, before the instance ledger first reaches @main@.
candidatesOf :: Rig -> Trace -> Position -> IO [Candidate]
candidatesOf = candidatesWith literalOnly

candidatesWith :: Closed -> Rig -> Trace -> Position -> IO [Candidate]
candidatesWith closed rig tr pos = case pos.posResidual of
  Nothing -> pure []
  Just _ -> do
    let raws   = obligationsOf pos
        paired = [ (raw, renderLive pos.posContext raw) | raw <- raws ]
        refs   = stepRefs pos (map snd paired)
        known  = actionReads closed rig
        -- a last day is nobody's to do, and what any party may do is tried with a
        -- party that the contract is waiting for
        doable = [ act | act@(_, (_, live), _) <- zip3 [0 :: Int ..] paired refs, live.lnEnding /= Just LastDayCounts ]
        somebody = listToMaybe [ raw | (_, (raw, _), _) <- doable, not (isAnyone raw.roParty) ]
    acts <- for doable \ (ix, (raw, live), ref) -> do
      party <- case (isAnyone raw.roParty, somebody) of
        (False, _)      -> candidateParty closed known pos.posReplayScope raw
        (True, Just of') -> candidateParty closed known pos.posReplayScope of'
        (True, Nothing) -> pure (Left "any party may do this, and the contract is waiting for no party to try it with")
      let work = workedOperands closed known pos.posReplayScope rig.rigEntityInfo raw.roEnv
      (shape, refused) <- patternExpr raw.roEnv raw.roAction.action >>= \ case
        Left why -> pure (Left why, Nothing)
        Right s  -> (\ (e, r) -> (Right (exactNumbers e), r)) <$> work s
      bound <- boundActOf rig tr (fmap fst . work) raw.roEnv raw.roAction
      let hyp = do
            p <- party
            s <- shape
            maybe (Right ()) Left refused
            filled <- case bound of
              Nothing -> Right s
              Just b  -> case b.baWitness of
                Left why -> Left (noWitness b why)
                Right vs -> Right (fillBinders vs s)
            a <- closedAction known pos.posReplayScope raw.roEnv (exactNumbers filled)
            pure Act {hyParty = p, hyAction = a, hyAt = pos.posClock}
      pure MkCandidate
        { cdKind = ActBy live
        , cdHypothetical = hyp
        , cdShape = either (const Nothing) Just shape
        , cdBound = bound
        , cdRefused = refused
        , cdStep = ref
        , cdObligation = Just ix
        , cdTickOf = [] }
    dues <- for (zip [0 :: Int ..] paired) \ (ix, (raw, live)) -> (ix, live,) <$> deadlineOf closed pos raw
    let deadlines =
          Map.fromListWith (<>) [ (d, [(ix, live)]) | (ix, live, Right d) <- dues ]
        ticks =
          [ MkCandidate
              { cdKind = TickPast d (reverse (map snd ixns))
              -- never earlier than the clock: a deadline the clock has
              -- already passed is revealed by an event at the clock
              , cdHypothetical = Right (Tick (max pos.posClock (tickPast (Map.keys deadlines) d)))
              , cdShape = Nothing
              , cdBound = Nothing
              , cdRefused = Nothing
              , cdStep = Nothing
              , cdObligation = Nothing
              , cdTickOf = reverse (map fst ixns) }
          | (d, ixns) <- Map.toList deadlines ]
        noTicks =
          [ MkCandidate {cdKind = NoTick live, cdHypothetical = Left why, cdShape = Nothing, cdBound = Nothing, cdRefused = Nothing, cdStep = Nothing, cdObligation = Nothing, cdTickOf = [ix]}
          | (ix, live, Left why) <- dues, isNothing live.lnEnding ]
    pure (acts <> ticks <> noTicks)

-- | The absolute deadline of an obligation in force, on the contract clock: its
-- own, or, for a member of an @EVERY … ONCE ALL HAVE@, the group's, if that comes
-- first and no event has come yet. Once one has, the residual holds the earlier
-- of the two ('L4.EvaluateLazy.Machine.dueInGroup').
deadlineOf :: Closed -> Position -> RawObligation NF -> IO (Either Text Rational)
deadlineOf closed pos raw = do
  own <- ownDeadlineOf closed pos raw
  maybe own (min <$> own <*>) <$> groupDeadlineOf closed pos raw

-- | Is this a prohibition in a group with a deadline of its own, and does its own
-- window end after that? 'deadlineOf' is the group's deadline then, as it is when
-- both end together. But a prohibition that is over by then has been kept, and
-- one that is not makes the group fail, so the two positions are not one
-- (legalese/l4-ide#1311).
outlastsGroup :: Closed -> Position -> RawObligation NF -> IO Bool
outlastsGroup closed pos raw
  | raw.roAction.modal /= DMustNot = pure False
  | Map.member lifecycleOutlastsGroupUnique raw.roEnv = pure True
  | otherwise = groupDeadlineOf closed pos raw >>= \ case
      Just (Right d) -> either (const False) (> d) <$> ownDeadlineOf closed pos raw
      _              -> pure False

-- | The deadline of the group that this is a member of, if it has one and no
-- event has come yet.
groupDeadlineOf :: Closed -> Position -> RawObligation NF -> IO (Maybe (Either Text Rational))
groupDeadlineOf closed pos raw =
  case (raw.roDue, Map.lookup lifecycleGroupWithinUnique raw.roEnv) of
    (Left (Just _), Just within) -> do
      duration <- unread "the WITHIN on the ONCE line" within
      from <- case Map.lookup lifecycleGroupFromUnique raw.roEnv of
        Just rf -> unread "the anchor of the WITHIN on the ONCE line" rf
        Nothing -> Right . fromMaybe pos.posClock <$> carriedInstant raw.roEnv lifecycleArmedUnique
      pure (Just ((+) <$> from <*> duration))
    _ -> pure Nothing
  where
    unread what rf = readIORef rf.pointer >>= \ case
      WHNF v             -> pure (known what v)
      WHNFWhen _ v _ _   -> pure (known what v)
      Unevaluated _ e env -> case closed.clEval of
        Nothing -> reifyExpr env e >>= pure . \ case
          Lit _ (NumericLit _ r) -> Right r
          _ -> Left (what <> " was never evaluated and is not a literal, so the deadline is not known here")
        Just ev -> closedDeadline ev closed.clReads pos raw {roEnv = env} what e >>= pure . \ case
          Right (ValNumber r) -> Right r
          Right (ValDate d)   -> anchorInstant (ValDate d)
          Right other         -> Left (what <> " is " <> notANumber other <> ", so the deadline is not known here")
          Left why            -> Left why
    known what v = first (const (what <> " is not a number, so the deadline is not known here")) (anchorInstant v)

-- | An instant the machine left in an obligation's environment.
carriedInstant :: Environment -> Unique -> IO (Maybe Rational)
carriedInstant env u = case Map.lookup u env of
  Nothing -> pure Nothing
  Just rf -> readIORef rf.pointer >>= pure . \ case
    WHNF v           -> either (const Nothing) Just (anchorInstant v)
    WHNFWhen _ v _ _ -> either (const Nothing) Just (anchorInstant v)
    Unevaluated{}    -> Nothing

-- | A party the machine left in an obligation's environment: as its ledger is
-- keyed when all of it can be read without evaluating anything more
-- ('WholeParty'), and otherwise the value itself ('PartialParty'), for the
-- caller to write by what it holds. A field nothing has evaluated that is a
-- number or a text written out is read as that number or text, which is what
-- evaluating it gives: a party printed from the heap holds the address of such
-- a field, which is new each time round (legalese/l4-ide#1358).
data CarriedParty
  = WholeParty Text
  | PartialParty WHNF

carriedParty :: Environment -> Unique -> IO (Maybe CarriedParty)
carriedParty env u = case Map.lookup u env of
  Nothing -> pure Nothing
  Just rf -> readIORef rf.pointer >>= \ case
    WHNF party -> Just . maybe (PartialParty party) (WholeParty . partyKey) <$> readWholeWritten party
    _          -> pure Nothing

-- | 'L4.EvaluateLazy.PartyKey.readWhole', which also reads a field that nothing
-- has evaluated and that is a literal number or text. Evaluates nothing.
readWholeWritten :: WHNF -> IO (Maybe (Value NF))
readWholeWritten value = do
  seen <- newIORef (0 :: Int)
  let go v = sequenceA <$> traverse field v
      field rf = do
        n <- readIORef seen
        writeIORef seen $! n + 1
        if n > maximumPartyParts then pure Nothing else readIORef rf.pointer >>= \ case
          WHNF w           -> fmap MkNF <$> go w
          -- a value that holds while what it read is unchanged, and is worked out again when
          -- the ledger has changed: not the field's value, whoever the party turns out to be
          WHNFWhen {}      -> pure Nothing
          -- the placeholder a recorded part holds for a reader that evaluates nothing
          -- is not a text anyone wrote ('laterPlaceholder')
          Unevaluated _ e _ | isLaterPlaceholder e -> pure Nothing
          Unevaluated _ (Lit _ (NumericLit _ r)) _ -> pure (Just (MkNF (ValNumber r)))
          Unevaluated _ (Lit _ (StringLit _ t)) _  -> pure (Just (MkNF (ValString t)))
          Unevaluated {}   -> pure Nothing
  go value

-- | The absolute deadline an obligation in force has of its own, on the contract clock.
--
-- A residual @WITHIN@ is a number once the obligation has scrutinised an
-- event (@Contract5@ rewrites it as @deadline - stamp@, relative to that
-- event, which is then the position's clock). One that has seen NO event
-- still holds its expression, anchored at its arming time — which is the
-- position's clock too: an obligation is armed either at the trace's @AT@
-- (and then there were no events, so the clock is the @AT@) or by the match
-- of an event (and an obligation armed by any event but the last would
-- have scrutinised the later ones). So both cases add to 'posClock'. That
-- is reasoning from the machine, checked on the fixtures (an unforced
-- @WITHIN@ appeared only in a fresh position and in a fork continuation
-- armed by the last event), not a proof. If it is wrong the tick lands
-- short of the real deadline by the gap and reveals nothing — which
-- 'confirmTick' turns into an 'Untried' naming this function, so the
-- failure is loud. The expression is read after 'reifyExpr'; if it is still
-- not a literal — a name (@WITHIN `ten days`@) or arithmetic (@WITHIN 5
-- PLUS 5@) — it is worked out by the evaluator when it is CLOSED, and is
-- otherwise not known here, the reason saying why ('closedDeadline'; since
-- smucclaw/l4-ide#1107: before it any such @WITHIN@ was "never
-- evaluated and is not a literal", and its breach was never explored).
--
-- An ANCHORED unforced @WITHIN d OF …@ (R-Q7B\/C) is absolute: the anchor's
-- instant plus @d@, not the clock plus @d@. The anchor is read the way the
-- machine resolves it at @Contract4@, without re-deriving it (§2.4): a
-- lifecycle anchor is the binding the enclosing obligation's hand-off left
-- in this environment ('lifecycleOf', from the machine), THE ARMING with no
-- enclosing obligation being this obligation's own arming — the clock, by
-- the reasoning above; an @OF e@ is the value @e@ names; and either is
-- lowered by the machine's own 'anchorInstant'. An @OF e@ that is not yet
-- forced is worked out as the @WITHIN@'s duration is, when it is closed; a
-- lifecycle position this hand-off does not have, or an @OF e@ that is not
-- closed, leaves the deadline unknown, and the reason says which.
--
-- The window's OPENING edge (@AFTER@, EVERY-EACH-QUANTIFIER-SPEC §5.1.2,
-- read here since 2026-09-17) moves the origin in two ways, both the
-- machine's: a residual due is REMAINING from the instant the @WITHIN@
-- runs from, which while the window has still to open is the opening, not
-- the clock (@relativeDue@ at @Contract5@; the residual's 'roOpens' then
-- holds the time still to run until it) — so the opening is added back
-- first, exactly as @Contract4@ does at the next scrutiny; and a bare
-- unforced @WITHIN@ beside an @AFTER@ re-anchors on the opening (§5.1.2.2,
-- R-X5 as amended), so its origin is the opening's instant — the
-- @AFTER@'s anchor (or the clock) plus its offset, read as 'openingOf'
-- reads them ('unforcedOpening'). An @AFTER@ that is not closed leaves the
-- deadline unknown.
ownDeadlineOf :: Closed -> Position -> RawObligation NF -> IO (Either Text Rational)
ownDeadlineOf closed pos raw = case raw.roDue of
  Right (ValNumber r) -> pure $ case raw.roOpens of
    Right (Just (ValNumber untilOpen)) -> Right (clock + untilOpen + r)
    Right (Just other) -> Left ("the residual opening is not a number: " <> Text.pack (show other))
    _ -> Right (clock + r)
  Right other         -> pure (Left ("the residual deadline is not a number: " <> Text.pack (show other)))
  Left Nothing
    | raw.roToLastDay, raw.roAction.modal `elem` [DMust, DDo] -> pure (Left "no WITHIN of its own: it is due on the last day, whose passing is tried for itself")
    | otherwise       -> pure (Left "no WITHIN: the obligation has no deadline to tick past")
  Left (Just (MkDeadline _ e anchor)) -> do
    duration <- case closed.clEval of
      Nothing -> reifyExpr raw.roEnv e >>= pure . \ case
        Lit _ (NumericLit _ r) -> Right r
        _ -> Left "the WITHIN was never evaluated and is not a literal, so its deadline is not known here"
      Just ev -> closedDeadline ev closed.clReads pos raw "the WITHIN" e >>= pure . \ case
        Right (ValNumber r) -> Right r
        Right other -> Left ("the WITHIN is " <> notANumber other <> ", so its deadline is not known here")
        Left why -> Left why
    origin <- case anchor of
      Nothing -> openingInstant
      Just a  -> anchorInstantOf clock raw (closedAnchor <$> closed.clEval) a
    pure ((+) <$> origin <*> duration)
  -- a BEFORE date (EVERY-EACH-QUANTIFIER-SPEC §5.1.2, R-X5) is lowered by
  -- the machine at Contract5, from an application (@YMD …@), not a literal.
  -- One that needs no event is worked out as a closed @WITHIN@ is, and lowered as
  -- the machine lowers it, on a trace of dates and on one of numbers alike
  -- ('anchorInstant': a DATE by its serial); one that reads what a run
  -- supplies stays unknown, and the reason says what (Time Units U4, condition 3;
  -- number traces since legalese/l4-ide#1650: 'L4.Lts.Explore' replays a dated
  -- trace on numbers).
  Left (Just (MkBefore _ e))
    | Just ev <- closed.clEval ->
        closedDeadline ev closed.clReads pos raw "the BEFORE date" e >>= pure . \ case
          Right (ValNumber r) -> Right r
          Right (ValDate d)   -> anchorInstant (ValDate d)
          Right other -> Left ("the BEFORE date is " <> notANumber other <> ", so its deadline is not known here")
          Left why -> Left why
    | otherwise ->
        pure (Left "the BEFORE date was never evaluated, so its deadline is not known here")
  where
    clock = pos.posClock
    -- an OF e the residual did not force, worked out as the duration is; an
    -- instant is a NUMBER or a DATE, as the machine lowers an anchor
    closedAnchor ev e = closedDeadline ev closed.clReads pos raw "the anchor of the WITHIN" e >>= pure . \ case
      Right (ValNumber r) -> Right r
      Right (ValDate d)   -> anchorInstant (ValDate d)
      Right other -> Left ("the anchor of the WITHIN is " <> notANumber other <> ", so its deadline is not known here")
      Left why -> Left why
    -- what a bare WITHIN counts from: the window's opening when the act
    -- has one that is still to open, the clock otherwise
    openingInstant = case raw.roOpens of
      Left Nothing  -> pure (Right clock)
      Right Nothing -> pure (Right clock)
      Right (Just (ValNumber untilOpen)) -> pure (Right (clock + untilOpen))
      Right (Just other) -> pure (Left ("the residual opening is not a number: " <> Text.pack (show other)))
      Left (Just o) -> unforcedOpening closed pos raw "deadline" o

-- | The instant an anchor names, read the way the machine resolves it at
-- @Contract4@ (§2.4: not re-derived): a lifecycle anchor is the binding the
-- enclosing obligation's hand-off left in the obligation's environment, THE
-- ARMING with no enclosing obligation being the obligation's own arming (the
-- clock), an @OF e@ is the value @e@ names. An @OF e@ that the residual has
-- not forced is handed to the reader given, when there is one ('deadlineOf'
-- passes the 'Closed' one for the closing edge); without one, only a literal
-- is read.
anchorInstantOf
  :: Rational -> RawObligation NF -> Maybe (Expr Resolved -> IO (Either Text Rational))
  -> Anchor Resolved -> IO (Either Text Rational)
anchorInstantOf clock raw unforced = \ case
  AnchorJoin _     -> lifecyclePosition "THE JOIN" (lifecycle >>= (.join))
  AnchorDeadline _ -> lifecyclePosition "THE DEADLINE" (lifecycle >>= (.deadline))
  AnchorArming _   -> maybe (pure (Right clock)) (lifecyclePosition "THE ARMING" . Just) ((.armed) <$> lifecycle)
  AnchorAt _ e     -> case e of
    -- @OF (THE JOIN)@, a lifecycle value as the whole anchor (§2.6 B1),
    -- names what the bare noun does
    Lifecycle _ LifecycleJoin     -> lifecyclePosition "THE JOIN" (lifecycle >>= (.join))
    Lifecycle _ LifecycleDeadline -> lifecyclePosition "THE DEADLINE" (lifecycle >>= (.deadline))
    Lifecycle _ LifecycleArming   -> maybe (pure (Right clock)) (lifecyclePosition "THE ARMING" . Just) ((.armed) <$> lifecycle)
    Var _ r | Just rf <- Map.lookup (getUnique r) raw.roEnv -> readIORef rf.pointer >>= \ case
      WHNF v           -> pure (anchorInstant v)
      WHNFWhen _ v _ _ -> pure (anchorInstant v)
      Unevaluated{}    -> case unforced of
        Just readIt -> readIt e
        Nothing     -> pure (Left "the anchor was never forced, so the deadline is not known here")
    _ -> case unforced of
      Just readIt -> readIt e
      Nothing -> reifyExpr raw.roEnv e >>= pure . \ case
        Lit _ (NumericLit _ r) -> Right r
        _ -> Left "the anchor of the WITHIN is not a literal, so its deadline is not known here"
  where
    lifecycle = lifecycleOf raw.roEnv
    lifecyclePosition name = \ case
      Nothing -> pure (Left (name <> " names a position the enclosing obligation's hand-off did not have, so the deadline is not known here"))
      Just rf -> instantOf name rf
    instantOf name rf = readIORef rf.pointer >>= pure . \ case
      WHNF v           -> anchorInstant v
      WHNFWhen _ v _ _ -> anchorInstant v
      Unevaluated{}    -> Left (name <> " was never forced, so the deadline is not known here")

-- | The absolute instant the obligation's window opens at (@AFTER@):
-- 'Nothing' when it has no opening edge, 'Left' with the reason when it has
-- one whose instant is not known here. Read as 'deadlineOf' reads the same
-- edge: a residual opening is the time still to run, counted from the clock;
-- an unforced one is an offset from its anchor, or from the clock, or a DATE,
-- which counts from nothing. One written as a name or an expression is worked
-- out by the evaluator when it is closed ('Closed'), as a @WITHIN@ is
-- (legalese/l4-ide#1650).
openingOf :: Closed -> Position -> RawObligation NF -> IO (Maybe (Either Text Rational))
openingOf closed pos raw = case raw.roOpens of
  Left Nothing  -> pure Nothing
  Right Nothing -> pure Nothing
  Right (Just (ValNumber untilOpen)) -> pure (Just (Right (pos.posClock + untilOpen)))
  Right (Just other) -> pure (Just (Left ("the residual opening is not a number: " <> Text.pack (show other))))
  Left (Just o) -> Just <$> unforcedOpening closed pos raw "opening" o

-- | The instant an @AFTER@ that no event has measured yet opens the window at. @edge@ is
-- what is not known when it cannot be read: the opening, or the deadline that counts from it.
unforcedOpening :: Closed -> Position -> RawObligation NF -> Text -> Opening Resolved -> IO (Either Text Rational)
unforcedOpening closed pos raw edge (MkOpening _ offset mAnchor) = do
  off <- case closed.clEval of
    Nothing -> reifyExpr raw.roEnv offset >>= pure . \ case
      Lit _ (NumericLit _ r) -> Right (Right r)
      _ -> Left ("the AFTER was never evaluated and is not a literal (a date, or a computed offset), so its " <> edge <> " is not known here")
    Just ev -> closedDeadline ev closed.clReads pos raw "the AFTER" offset >>= pure . \ case
      Right (ValNumber r) -> Right (Right r)
      Right (ValDate d)   -> Left <$> anchorInstant (ValDate d)
      Right other -> Left ("the AFTER is " <> notANumber other <> ", so its " <> edge <> " is not known here")
      Left why    -> Left (Text.replace "its deadline is not known here" ("its " <> edge <> " is not known here") why)
  case off of
    Left why         -> pure (Left why)
    Right (Left day) -> pure (Right day)
    Right (Right r)  -> fmap (+ r) <$> maybe (pure (Right pos.posClock)) (anchorInstantOf pos.posClock raw (worked <$> closed.clEval)) mAnchor
  where
    -- an OF e that the residual did not force, as the WITHIN's is
    worked ev e = closedDeadline ev closed.clReads pos raw "the anchor of the AFTER" e >>= pure . \ case
      Right (ValNumber r) -> Right r
      Right (ValDate d)   -> anchorInstant (ValDate d)
      Right other -> Left ("the anchor of the AFTER is " <> notANumber other <> ", so its " <> edge <> " is not known here")
      Left why    -> Left (Text.replace "its deadline is not known here" ("its " <> edge <> " is not known here") why)

----------------------------------------------------------------------------
-- A deadline written as a name or an expression
----------------------------------------------------------------------------

-- | How a deadline that the residual still holds as an expression is worked
-- out: a @WITHIN `ten days`@, a @WITHIN 5 PLUS 5@, an @OF `the start of
-- term`@ (smucclaw/l4-ide#1107). The machine itself works such a @WITHIN@
-- out at the first event the obligation looks at (@Contract4@); before that
-- the residual holds the expression, and the what-if needs the number to
-- offer the tick that would breach it.
--
-- The rule, decided by Claude 2026-11-25, pending Meng's review, for every
-- item of this list but the section @GIVEN@, which is ruled (below): the
-- expression, with what the residual has forced read back into it
-- ('reifyExpr'), is worked out ONLY when it is CLOSED, meaning that nowhere
-- in it ('namesIn': every name, at every node) does it name
--
-- * a local the replay cannot resolve ('openRefs': a @GIVEN@, a @WHERE@
--   local, a pattern-bound value the residual holds unforced);
-- * a lifecycle value (@THE JOIN@, @THE DEADLINE@, @THE ARMING@);
-- * something a run supplies and one @#EVAL@ in the module does not see as
--   the run does ('RunRead'): a ledger (a @RECALL@ of its own) or a section
--   @GIVEN@ that something may supply (below);
-- * a rule of the module, or of a module it imports, that reads one of
--   those, directly or through another ('runReadRules').
--
-- A closed expression means the same in every run, so one @#EVAL@ of it in
-- the module ('evalInModule') is the evaluator's own answer for it, which
-- §2.4 asks for: nothing here re-derives arithmetic. Anything not closed is
-- not known here, and the reason says what it reads. The tick the answer
-- leads to is still held to 'confirmTick'.
--
-- Three of those are easy to miss, and an @#EVAL@ gets each wrong: a
-- @RECALL@ written in the @WITHIN@ itself, a rule reached by a named call or
-- a genitive ('namesIn'), and a section @GIVEN@, which is not a module
-- constant. "L4.Discharge" makes a section @GIVEN@ a parameter of every rule
-- that reads it UNDER THE GIVEN'S OWN UNIQUE, which is also a top-level name
-- ('posReplayScope'), so a check on scope alone lets it through, and an
-- @#EVAL@ reads it at its @TYPICALLY@ default: under @`the duty` WITH `the
-- period` IS 10 PLUS 10@ the run's deadline is 20 and the @#EVAL@'s 30. On
-- unstable, @l4 explore@ works an @OF@ anchor that reads one out so, and gets
-- 35 where the run has 20 (measured 2026-11-25, the 30 as an @#EVAL@ on
-- unstable). A call of a rule that reads one, evaluated outside the run as
-- the residual holds it, with the @GIVEN@ already passed, stops with the
-- evaluator's internal error ("given signatures' values' lengths do not
-- match"), the discharged call meeting a second discharge (on unstable the
-- replay of the act @pay (`the total` OF 20)@ gives it).
--
-- A read of a section @GIVEN@ is open (ruled by Meng 2026-11-29, card S1 of Explore Deadline Rulings, option B) unless nothing supplies it: it has a @TYPICALLY@ default
-- and no @WITH@ in the module or in any module it imports names it
-- ('moduleReadsAtDefaults', 'mrAtDefault'), in which case a run reads the
-- default and so does the worked out expression ('openGivens'). That is
-- module-wide: one @WITH@ keeps every read of the @GIVEN@ open, a rule that
-- supplies it itself, and a rule of the module that does not reach the
-- @WITH@, and so leaves unknown the deadline of a rule whose @GIVEN@ nothing
-- supplies, which its default gives a run too. A @GIVEN@ with no default
-- stays open, and so does a deadline that reaches a @GIVEN@ through a rule
-- ('mrRules'), whatever supplies it: a known limit of this build, loud
-- (untried), which the ruling does not name (its fifth condition names acts
-- only) and which is therefore decided by Claude 2026-11-30, pending Meng's
-- review; 'moduleReadsAtDefaults' says why.
--
-- The rules of the modules the file imports are read too, when the caller
-- passes them ('closedInWith'; @l4 lts@ and @l4 explore@ do, from the type
-- checker's resolved modules, as @l4 explore@ already did for its @RECALL@
-- sites). The rig holds the imports as heaps, not as source, so without
-- them a deadline naming an imported rule that reads a ledger, the clock,
-- the world outside the file or a section @GIVEN@ would be worked out
-- outside a run: an imported @fromMaybe 10 (RECALL `period`)@ as 10, and an
-- imported @TODAY@ reader, the standard library's @`Today serial`@ among
-- them, as 8 or 5 by @--fixed-now@ (measured 2026-11-25, each as an @#EVAL@
-- on unstable).
data Closed = MkClosed
  { clEval  :: Maybe (Expr Resolved -> IO (Either Text (Value NF)))
    -- ^ the evaluator's answer for a closed expression, or what stopped it;
    -- 'Nothing' to work nothing out ('literalOnly')
  , clOperand :: Maybe (Expr Resolved -> IO Operand)
    -- ^ the same for an operand of an act ('workedOperand'), which tells what
    -- failed from what is only undecided; 'Nothing' to work nothing out
  , clReads :: ModuleReads
    -- ^ what in the module a run supplies: 'moduleReads'
  , clPlace :: Maybe (Expr Resolved -> IO (Maybe Rational))
    -- ^ what the run would place an event by when its time is this expression
    -- and not a number written out ('placeOne'); 'Nothing' for a time the run
    -- does not place before its events, and 'Nothing' here to work nothing out
    -- ('literalOnly'). It is also how the time of an event is read for the
    -- clock when it is written as a name ('stampsOf'): a time that is not worked
    -- out is left out. A deadline and a trace's start are read by 'clEval', which
    -- is not held to that bound (legalese/l4-ide#1349)
  }

-- | What an operand of an act came to when it was worked out in the module.
data Operand
  = Worked (Value NF)
  | Failed Text
    -- ^ it failed (an error of the evaluator, a refusal, a stop at a limit), in one line:
    -- the act is refused with it, as the replay would be, once
  | Open
    -- ^ it is not known (an assumed term, an unknown): the replay is what says

operandOf :: Maybe ReductionOutcome -> Operand
operandOf = \ case
  Just (Reduced (MkNF v))   -> Worked v
  Just (ReducedErrored exc) -> Failed (onOneLine (prettyEvalException exc))
  Just (ReducedRefused ref) -> Failed (onOneLine (prettyRefusal ref))
  _                         -> Open
  where
    onOneLine = Text.unwords . concatMap Text.words

-- | The reader for one rig, with no cache: one @#EVAL@ for each deadline
-- read. It reads the rules of the rig's own module only; 'closedInWith'
-- reads those of the modules it imports too.
closedIn :: Rig -> Closed
closedIn = closedInWith []

-- | 'closedIn', reading the rules of these imported modules as well, so a
-- deadline that names one of them is held to what it reads ('runReadRules').
closedInWith :: [Module Resolved] -> Rig -> Closed
closedInWith imported rig = MkClosed
  { clEval = Just (fmap outcomeValue . evalInModule rig)
  , clOperand = Just (fmap operandOf . evalInModule rig)
  , clReads = moduleReadsAtDefaults rig.rigModule imported
  , clPlace = Just (placeOne rig)
  }

-- | The reader that works nothing out: a deadline the residual holds as an
-- expression is known only when it is a literal, word for word as before
-- smucclaw/l4-ide#1107 ('candidatesOf', 'enabledSet'). The durable ledger's
-- due ticks and the service's @/position@ read with it (ruled by Meng
-- 2026-11-29, card S4 of Explore Deadline Rulings; 'candidatesOf' says why).
literalOnly :: Closed
literalOnly = MkClosed {clEval = Nothing, clOperand = Nothing, clReads = noModuleReads, clPlace = Nothing}

-- | What an expression reads that a run supplies, so that one @#EVAL@ of it
-- in the module, outside any run, would not see it as the run does.
data RunRead
  = ReadsLedger
    -- ^ a @RECALL@: outside a run the ledger is empty
  | ReadsSectionGiven Name (Maybe Text)
    -- ^ a section @GIVEN@, which a @WITH@ supplies in a run; outside one it
    -- is its @TYPICALLY@ default, or nothing. With the name of the imported
    -- file that declares it, when it is not the module's own: only a @WITH@
    -- inside that file can supply it, and the module itself gets
    -- @check/not-a-function@ for trying
  | ReadsClock Text
    -- ^ the clock, as written: @TODAY@, @NOW@, @CURRENTTIME@, and @RULES
    -- EFFECTIVE DATE@, which falls back to today. The machine reads the
    -- system time of the run it is in, so two runs on two days differ, and
    -- @--fixed-now@ pins only the one command
  | ReadsOutside Text
    -- ^ the world outside the file, as written: @FETCH@, @ENV@, @POST@
  deriving stock (Eq, Show)

-- | What in a module and its imports a run supplies ('RunRead'), read off
-- their source.
data ModuleReads = MkModuleReads
  { mrSectionGivens :: Map Unique (Maybe Text)
    -- ^ every section @GIVEN@ of the module and of the modules the caller
    -- gave as its imports ("L4.Discharge".'sectionBinders'), an imported one
    -- with the name of the file that declares it ('ReadsSectionGiven'); the
    -- imports of a reader that is given none ('literalOnly', 'closedIn') are
    -- not among them
  , mrRules         :: Map Unique RunRead
    -- ^ 'runReadRules'
  , mrSectionRules  :: Map Unique RunRead
    -- ^ the rules that read a section @GIVEN@, directly or through another,
    -- each with the first it reads; an action is held to these
    -- ('closedAction'), and 'mrRules' may name another read first
  , mrLocals        :: Map Unique Text
    -- ^ what each name the module binds locally is, for a reason: 'localKinds'
  , mrAtDefault     :: Set Unique
    -- ^ the section @GIVEN@s that a read NAMING THEM is a read of their
    -- @TYPICALLY@ default ('moduleReadsAtDefaults'); empty for every other
    -- reader, which holds open the section @GIVEN@s of the module and of the
    -- imports it was given, and none of an import it was not given
  , mrUnsupplied    :: Set Unique
    -- ^ the section @GIVEN@s that no @WITH@ in the module or its imports
    -- names, with a @TYPICALLY@ default or without ('moduleReadsAtDefaults'),
    -- which is what a party is held to ('candidateParty'): a run takes such a
    -- @GIVEN@ as the module does, so the party is the same in the run and in
    -- the replay, or the replay stops loudly. Empty for every other reader
  , mrPartyRules    :: Map Unique RunRead
    -- ^ the rules that read a section @GIVEN@ that is not among
    -- 'mrUnsupplied', directly or through another, each with the first it
    -- reads: what a party that names a rule is held to. 'mrSectionRules' for
    -- every reader that has no 'mrUnsupplied'
  }

noModuleReads :: ModuleReads
noModuleReads = MkModuleReads {mrSectionGivens = Map.empty, mrRules = Map.empty, mrSectionRules = Map.empty, mrLocals = Map.empty, mrAtDefault = Set.empty, mrUnsupplied = Set.empty, mrPartyRules = Map.empty}

-- | 'ModuleReads' of a module, with the modules it imports: their rules and
-- section @GIVEN@s count as the module's own do. A unique carries its
-- module's URI, so the rules of two modules cannot be taken for each other.
moduleReads :: Module Resolved -> [Module Resolved] -> ModuleReads
moduleReads m imported = MkModuleReads
  { mrSectionGivens = givens
  , mrRules = runReadRules givens rules
  , mrSectionRules = sectionRules
  , mrLocals = localKinds m
  , mrAtDefault = Set.empty
  , mrUnsupplied = Set.empty
  , mrPartyRules = sectionRules }
  where
    sectionRules = rulesReaching (\ body -> listToMaybe [ ReadsSectionGiven (getOriginal r) f | r <- namesIn body, Just f <- [Map.lookup (getUnique r) givens] ]) rules
    -- the module's own last, so that it wins should it be among the imports
    givens = Map.fromList
      ([ (u, Just (moduleFileName i)) | i <- imported, u <- Map.keys (sectionBinders i) ]
       <> [ (u, Nothing) | u <- Map.keys (sectionBinders m) ])
    rules = reachableRules m imported

-- | 'moduleReads', with the section @GIVEN@s that nothing supplies read at
-- their @TYPICALLY@ default, which is what a run does with them (ruled by
-- Meng 2026-11-29, card S1 of Explore Deadline Rulings, option B, "conservative and module-wide").
--
-- A @GIVEN@ is read at its default when it HAS one, and no @WITH@ anywhere in
-- the module, or in any module it imports, names it: the test is
-- 'implicitSupplySites' over each of them, in every place a @WITH@ can sit
-- (a rule, a @WHERE@ or @LET@, an @#EVAL@ or @#TRACE@).
--
-- The match is not the one the ruling names, "the name-matching helper at
-- Discharge.hs:431" ('L4.Discharge.suppliesBinder'). It matches a @WITH@'s
-- name by unique, or by unqualified spelling against EVERY binder, without
-- that helper's condition that the spelling be the only one in the read-set.
-- So it counts a supply wherever the helper would, and also where the helper
-- declines to guess: of two sections that each declare @foo@, a @WITH foo@
-- keeps both open. The difference can only make a read untried, which is loud;
-- decided by Claude 2026-11-30, pending Meng's review. It is there because
-- the helper alone, with a @WITH foo IS foo@ in the second of two such
-- sections, read the first @foo@ at its default and passed the awaited act
-- over in silence (explore-actions/section-siblings.l4).
--
-- A qualified spelling in a @WITH@ (@Terms.foo IS 5@) parses, and the type
-- checker refuses it (@check/not-a-function@ when the callee takes no inputs,
-- @check/unknown-identifier@ when it does), so it never reaches a checked
-- module and the scan. It is module-wide on purpose: one @WITH@ for the name
-- keeps every read of the @GIVEN@ open, in a rule it does not reach too,
-- since the cost of a @WITH@ that supplies nothing the run reads is an
-- untried act, and the cost of one missed is a silent wrong answer
-- (@l4 explore@ draws no pay edge, with nothing untried and exit 0, where the
-- run is fulfilled by the supplied amount).
--
-- Only a read of the @GIVEN@ that NAMES it is of the default ('mrAtDefault').
-- A rule that reads one, which a deadline or an act names, is held open as
-- before ('mrRules', 'mrSectionRules'): outside a run, the call of such a
-- rule as the residual holds it, with the @GIVEN@ already passed, stops with
-- the evaluator's internal error, so it is not tried. That is a known limit
-- of this build and loud (untried); the ruling names acts only, and the
-- deadline half is kept as it was, decided by Claude 2026-11-30, pending
-- Meng's review.
--
-- The caller says it has given EVERY module the module imports, transitively:
-- 'importsGiven' checks it against the @IMPORT@s of the module and of each
-- module given, and reads nothing at its default if one is missing. A caller
-- that gathers no imports ('moduleReads', 'closedIn' of a module that imports)
-- therefore reads none of the module's own defaults, which stay held open, and
-- holds none of an import's section @GIVEN@s open either, so a read of an
-- imported @GIVEN@ is tried at its default there, silently wrong where the
-- import supplies it with a @WITH@ (LtsListSpec case 9c, for the service's
-- position, which is such a caller).
-- The reader that works nothing out ('literalOnly', the service's
-- @\/position@) does not call this: it holds open the section @GIVEN@s of its
-- own module and none of its imports' (see 'actionReads').
moduleReadsAtDefaults :: Module Resolved -> [Module Resolved] -> ModuleReads
moduleReadsAtDefaults m imported
  | importsGiven m imported = withUnsupplied m imported (unsuppliedIn modules) base {mrAtDefault = atDefault}
  | otherwise = base
  where
    base = moduleReads m imported
    modules = m : imported
    atDefault = Set.fromList
      [ u
      | md <- modules
      , (u, b) <- Map.toList (sectionBinders md)
      , isJust b.typically
      , not (isSupplied modules (u, b)) ]

-- | Whether a @WITH@ in these modules names a section @GIVEN@, by its unique or,
-- as 'moduleReadsAtDefaults' says, by its spelling.
isSupplied :: [Module Resolved] -> (Unique, Binder) -> Bool
isSupplied modules (u, b) = Set.member u suppliedUniques || Set.member (spelling b.resolved) suppliedSpellings
  where
    supplied = [ r | md <- modules, (_, r) <- implicitSupplySites md ]
    suppliedUniques = Set.fromList (map getUnique supplied)
    suppliedSpellings = Set.fromList (map spelling supplied)
    spelling = unqualifiedNameToText . getOriginal

-- | The section @GIVEN@s of these modules that no @WITH@ in them names, with a
-- default or without: what a party is not held to ('partyOpenGivens').
unsuppliedIn :: [Module Resolved] -> Set Unique
unsuppliedIn modules = Set.fromList
  [ u | md <- modules, (u, b) <- Map.toList (sectionBinders md), not (isSupplied modules (u, b)) ]

-- | A reader's 'ModuleReads' with the section @GIVEN@s it knows no @WITH@ for
-- ('mrUnsupplied') and the rules a party is held to ('mrPartyRules').
withUnsupplied :: Module Resolved -> [Module Resolved] -> Set Unique -> ModuleReads -> ModuleReads
withUnsupplied m imported unsupplied base = known {mrPartyRules = partyRules}
  where
    known = base {mrUnsupplied = unsupplied}
    partyRules = rulesReaching (\ body -> listToMaybe [ rr | rr@ReadsSectionGiven {} <- directReads (partyOpenGivens known) body ]) (reachableRules m imported)

-- | Whether these are every module that the module imports, and every module
-- those import: each @IMPORT@ of the module and of each of them names, by its
-- base name as the language server resolves it ('takeBaseName' of the name
-- written), the file of one of them (the base name of the module's uri, with
-- its percent-escapes undone, so that @IMPORT `my lib`@ meets @my%20lib.l4@).
-- The resolved module does not keep the uri an @IMPORT@ found ('MkImport' has
-- the place for it, and the checker leaves it empty, measured 2026-11-29), so
-- the names are compared. A name that none of them has, which includes a
-- module that is missing from a list the caller did not gather, fails it; two
-- files of one name in different places could not be told apart, which can
-- only make a caller that gathered both of them think it has the one it
-- lacks, and the language server resolves an import to one file by name
-- alone.
importsGiven :: Module Resolved -> [Module Resolved] -> Bool
importsGiven m imported = all covered (m : imported)
  where
    have = Set.fromList [ takeBaseName (uriPath uri) | MkModule _ uri _ <- imported ]
    covered md = and
      [ Set.member (takeBaseName (Text.unpack (nameToText (getOriginal n)))) have
      | MkImport _ n _ <- Optics.toListOf (Optics.gplate @(Import Resolved)) md ]

-- | The file path a module's uri names, with its percent-escapes undone
-- (@my%20lib.l4@ is @my lib.l4@), or the text of the uri when it is not a
-- file uri (an embedded library).
uriPath :: NormalizedUri -> FilePath
uriPath uri = fromMaybe (Text.unpack (fromNormalizedUri uri).getUri) (uriToFilePath (fromNormalizedUri uri))

-- | The section @GIVEN@s a read of which is open: all but those read at their
-- default ('mrAtDefault').
openGivens :: ModuleReads -> Map Unique (Maybe Text)
openGivens known = Map.withoutKeys known.mrSectionGivens known.mrAtDefault

-- | The section @GIVEN@s a party that reads one is held to: all but those no
-- @WITH@ names ('mrUnsupplied'). A party that is such a @GIVEN@ itself, or a call
-- on one, is the same party in a run as in the module (the @GIVEN@ has its
-- default, or nothing supplies it and the replay stops loudly); where a @WITH@
-- may supply it, the replay at the default is another party's.
partyOpenGivens :: ModuleReads -> Map Unique (Maybe Text)
partyOpenGivens known = Map.withoutKeys known.mrSectionGivens known.mrUnsupplied

-- | A module's file name without its directory, as a source range prints it
-- ("L4.Parser.SrcSpan".'prettySrcRange'), with the uri's percent-escapes
-- undone ('uriPath').
moduleFileName :: Module Resolved -> Text
moduleFileName (MkModule _ uri _) = Text.pack (takeFileName (uriPath uri))

-- | Every rule of the module, and every rule of its imports that the module
-- reaches by name, directly or through another: its name, its inputs and
-- its body. The imports' other rules are not read, which keeps the prelude
-- out of the way of a file that names a few of its functions.
reachableRules :: Module Resolved -> [Module Resolved] -> [(Resolved, [Resolved], Expr Resolved)]
reachableRules m imported = rulesOf m <> go seeds Set.empty
  where
    rulesOf (MkModule _ _ section) =
      [ (name, args, body) | MkDecide _ _ (MkAppForm _ name args _) body <- decidesOf section ]
    pool = Map.fromList [ (getUnique name, r) | r@(name, _, _) <- concatMap rulesOf imported ]
    seeds = map getUnique (Optics.toListOf (Optics.gplate @Resolved) m)
    go [] _ = []
    go (u : us) seen
      | Set.member u seen = go us seen
      | Just r@(_, _, body) <- Map.lookup u pool =
          r : go (map getUnique (namesIn body) <> us) (Set.insert u seen)
      | otherwise = go us (Set.insert u seen)

-- | What each name the module binds locally is, in the words of the reason a
-- deadline that reads it is given ('closedDeadline'): an input of a rule (a
-- @GIVEN@, of a rule or of a definition under a @WHERE@), a name a @WHERE@ or
-- a @LET@ defines, or a value an event carried (bound by the act an
-- obligation names, @PARTY Alice MUST Pay n@). A name bound any other way (a
-- lambda's input, a @CONSIDER@ pattern) is not here, and the reason calls it
-- a name local to the rule. (Until review of smucclaw/l4-ide#1107 every one of
-- them was "an input of the rule, or a name local to it".)
localKinds :: Module Resolved -> Map Unique Text
localKinds m = Map.fromList (events <> definitions <> inputs)
  where
    everywhere :: forall a. Optics.GPlate a a => [a] -> [a]
    everywhere = concatMap (Optics.toListOf (Optics.cosmosOf (Optics.gplate @a)))
    decides = everywhere (Optics.toListOf (Optics.gplate @(Decide Resolved)) m)
    inputs =
      [ (getUnique n, "an input of the rule")
      | MkDecide _ (MkTypeSig _ (MkGivenSig _ otns) _) (MkAppForm _ _ args _) _ <- decides
      , n <- [ o | MkOptionallyTypedName _ o _ _ <- otns ] <> args ]
    definitions =
      [ (getUnique n, "a name the rule defines with WHERE or LET")
      | LocalDecide _ (MkDecide _ _ (MkAppForm _ n _ _) _) <- everywhere (Optics.toListOf (Optics.gplate @(LocalDecl Resolved)) m) ]
    events =
      [ (getUnique n, "a value an event carried")
      | act <- everywhere (Optics.toListOf (Optics.gplate @(RAction Resolved)) m)
      , PatVar _ n <- Optics.toListOf (Optics.cosmosOf (Optics.gplate @(Pattern Resolved))) act.action ]

-- | What an expression itself reads that a run supplies, in the order met:
-- first what a construct of its own reads (a @RECALL@, a @FETCH@, an @ENV@, a
-- @POST@), then a name that is a section @GIVEN@ or a builtin that reads the
-- clock or the world ('namesIn'). The clock and the world are open by a
-- choice decided by Claude 2026-11-25, pending Meng's review: an @#EVAL@
-- answers for the day and the environment the command ran in, so a @WITHIN@
-- of @(DATE_SERIAL TODAY) MODULO 7 PLUS 3@ comes out 8 under one
-- @--fixed-now@ and 5 under another. The builtins that only switch the time
-- an expression is read at (@EVAL UNDER VALID TIME@, @EVER BETWEEN@ and their
-- kin) are not open on their own: they take the time as an argument.
directReads :: Map Unique (Maybe Text) -> Expr Resolved -> [RunRead]
directReads givens e =
  [ r | x <- subExprs e, Just r <- [construct x] ]
  <> [ r | n <- namesIn e, Just r <- [named n] ]
  where
    construct = \ case
      ReadCell {} -> Just ReadsLedger
      Fetch {}    -> Just (ReadsOutside "FETCH")
      Env {}      -> Just (ReadsOutside "ENV")
      Post {}     -> Just (ReadsOutside "POST")
      _           -> Nothing
    named r
      | Just f <- Map.lookup u givens = Just (ReadsSectionGiven (getOriginal r) f)
      | u `elem` clock = Just (ReadsClock spelt)
      | u `elem` outside = Just (ReadsOutside spelt)
      | otherwise = Nothing
      where
        u = getUnique r
        spelt = unqualifiedNameToText (getOriginal r)
    clock =
      [ TypeCheck.todaySerialUnique, TypeCheck.nowSerialUnique
      , TypeCheck.currentTimeUnique, TypeCheck.rulesEffectiveDateUnique ]
    outside = [TypeCheck.fetchUnique, TypeCheck.envUnique, TypeCheck.postUnique]

-- | The rules among these ('reachableRules') whose answer depends on the run
-- they are forced in, not on the modules alone, each with what it reads
-- ('RunRead'): those that read a ledger, a section @GIVEN@, the clock or the
-- world, directly or by naming one that does ('namesIn').
-- An @#EVAL@ outside a run does not see what a run supplies, so a deadline
-- that names one of them is not worked out ('Closed').
runReadRules :: Map Unique (Maybe Text) -> [(Resolved, [Resolved], Expr Resolved)] -> Map Unique RunRead
runReadRules givens = rulesReaching (listToMaybe . directReads givens)

-- | The rules among these whose body has what @direct@ finds, or that name
-- one that does, directly or through another, each with what was found.
rulesReaching :: (Expr Resolved -> Maybe a) -> [(Resolved, [Resolved], Expr Resolved)] -> Map Unique a
rulesReaching found decides = grow direct
  where
    rules = [ (getUnique name, body, map getUnique (namesIn body)) | (name, _, body) <- decides ]
    direct = Map.fromList [ (u, r) | (u, body, _) <- rules, Just r <- [found body] ]
    grow known =
      let reached = Map.fromList
            [ (u, r)
            | (u, _, names) <- rules
            , not (Map.member u known)
            , r : _ <- [ [ r' | n <- names, Just r' <- [Map.lookup n known] ] ]
            ]
      in if Map.null reached then known else grow (known <> reached)

-- | One @#EVAL@ of an expression in the module, after every directive the
-- module carries is taken out ('withoutDirectives'), so that the one result
-- is this expression's. Run on the rig's own configuration, so its limits
-- apply, and a stop at one is recorded as any other run's is.
evalInModule :: Rig -> Expr Resolved -> IO (Maybe ReductionOutcome)
evalInModule rig e = do
  let MkModule a uri (MkSection sa sn saka sg decls) = withoutDirectives rig.rigModule
      m' = MkModule a uri (MkSection sa sn saka sg (decls <> [Directive emptyAnno (LazyEval emptyAnno e)]))
  (_, results) <- execEvalModuleWithDeonticLog rig.rigConfig rig.rigEntityInfo rig.rigEnv m'
  pure case results of
    ((res, _) : _) | Reduction o <- res.result -> Just o
    _ -> Nothing

-- | What an 'evalInModule' came to: the value, or the evaluator's own words
-- for why there is none, on one line, since they end up inside a reason.
outcomeValue :: Maybe ReductionOutcome -> Either Text (Value NF)
outcomeValue = \ case
  Just (Reduced (MkNF v))      -> Right v
  Just (Reduced Omitted)       -> Left "the evaluator omitted it"
  Just (ReducedRefused ref)    -> Left (oneLine (prettyRefusal ref))
  Just (ReducedErrored exc)    -> Left (oneLine (prettyEvalException exc))
  Just o@(ReducedUndetermined _) -> Left (oneLine [prettyReductionOutcome o])
  Nothing                      -> Left "the evaluator gave no answer"
  where
    oneLine = Text.unwords . concatMap Text.words

-- | Every name an expression mentions, at every node: a variable, the head of
-- an application whether its arguments are positional or named (@`f` WITH x
-- IS 1@), the rule a genitive applies (@Bob's `period for`@), and any other
-- place a constructor of 'Expr' or of what it holds keeps a name, in the
-- order a generic traversal meets them. It is generic on purpose: one that
-- matches only variables and positional applications, as @l4 explore@'s
-- kept answers did on unstable, does not see a rule that reads a ledger
-- named with @WITH@ or as a genitive, and a deadline naming it would be
-- worked out against an empty ledger. A constructor added to 'Expr' later
-- cannot hide a name from it.
namesIn :: Expr Resolved -> [Resolved]
namesIn = Optics.toListOf (Optics.gplate @Resolved)

-- | The expression of a deadline the residual has not forced, worked out when
-- it is closed ('Closed'): its value, or why it is not known here. @what@
-- names the expression for the reason ("the WITHIN", "the anchor of the
-- WITHIN"). A literal, after what the residual forced is read back, is its own
-- value and is not evaluated.
closedDeadline
  :: (Expr Resolved -> IO (Either Text (Value NF))) -> ModuleReads
  -> Position -> RawObligation NF -> Text -> Expr Resolved -> IO (Either Text (Value NF))
closedDeadline eval known pos raw what e = do
  e' <- reifyExpr raw.roEnv e
  case e' of
    Lit _ (NumericLit _ r) -> pure (Right (ValNumber r))
    _ | (v : _) <- openRefs pos.posReplayScope raw.roEnv e' ->
          pure (Left (what <> " reads " <> quoted v <> ", " <> Map.findWithDefault "a name local to the rule" (getUnique v) known.mrLocals <> ", which the contract has not worked out yet, so its deadline is not known here"))
      | not (null [ () | Lifecycle {} <- subExprs e' ]) ->
          pure (Left (what <> " is not a literal, so its deadline is not known here"))
      -- a rule first, so that the reason names what the rule wrote: after
      -- "L4.Discharge" a call of a rule that reads a section GIVEN passes
      -- the GIVEN too, which the rule's author did not write
      | ((v, rr) : _) <- [ (r, rr) | r <- namesIn e', Just rr <- [Map.lookup (getUnique r) known.mrRules] ] ->
          pure (Left (what <> " reads " <> quoted v <> ", which reads " <> runReadText False rr <> inARun))
      | (rr : _) <- directReads (openGivens known) e' ->
          pure (Left (what <> " reads " <> runReadText True rr <> inARun))
      | otherwise -> eval e' >>= pure . \ case
          Right v  -> Right v
          Left why -> Left ("working out " <> what <> " failed (" <> why <> "), so its deadline is not known here")
  where
    quoted r = "`" <> unqualifiedNameToText (getOriginal r) <> "`"
    inARun = ", so it is worked out only in a run and its deadline is not known here"

-- | What a 'RunRead' is, for a reason line: @written@ when the deadline
-- itself has it, rather than a rule it names. A section @GIVEN@ an imported
-- file declares is said to be that file's: the file the reason is read in
-- cannot supply it with a @WITH@ (review of smucclaw/l4-ide#1107, measured
-- 2026-11-25: it gets @check/not-a-function@).
runReadText :: Bool -> RunRead -> Text
runReadText written = \ case
  ReadsLedger | written   -> "a ledger with RECALL"
              | otherwise -> "a ledger"
  ReadsSectionGiven n Nothing -> "`" <> unqualifiedNameToText n <> "`, a section GIVEN, which a WITH can supply"
  ReadsSectionGiven n (Just f) -> "`" <> unqualifiedNameToText n <> "`, a section GIVEN of " <> f <> ", which a WITH can supply only inside that file"
  ReadsClock t -> "the clock (" <> t <> ")"
  ReadsOutside t -> "the world outside the file (" <> t <> ")"

-- | 'openLocals' over every name in the expression ('namesIn'), not only its
-- variables: a local applied as a function (@`f` 3@, @`f` WITH x IS 3@) is
-- one too. The deadline's check uses this; an action's ('closedAction') asks
-- 'openLocals' first, whose refusal the list's consumers key on, and this
-- only for a local it applies.
openRefs :: Set Unique -> Environment -> Expr Resolved -> [Resolved]
openRefs scope env e =
  [ r
  | r <- namesIn e
  , let u = getUnique r
  , Map.member u env
  , u.sort /= 'b'
  , not (Set.member u scope)
  ]

-- | A value that is not a number, for a reason line.
notANumber :: Value NF -> Text
notANumber v = "not a number but " <> Text.unwords (Text.words (prettyLayout (MkNF v)))

-- | The stamp that reveals the expiry of deadline @d@ and of no later one:
-- the machine expires on @stamp > deadline@, so a tick AT @d@ shows
-- nothing, and a tick one unit past @d@ shows @d@'s expiry and not that of a
-- deadline a unit later (measured 2026-11-22: deadlines 3 and 4, a tick at 4
-- breaches the first alone, a tick at 5 both). Contract time is discrete
-- (T2), so one unit past @d@ is the answer; it is only when the next live
-- deadline is LESS than a unit away, which a whole-numbered contract does not
-- have, that the tick goes half-way to it. (Until smucclaw/l4-ide#1081 it
-- went half-way whenever the next deadline was less than TWO units away, so
-- two deadlines a unit apart gave the tick @d + 0.5@.)
tickPast :: [Rational] -> Rational -> Rational
tickPast deadlines d = d + minimum (1 : [ gap / 2 | d' <- deadlines, let gap = d' - d, gap > 0, gap < 1 ])

-- | What the evaluator said the hypothetical does. Only the machine's own
-- terminals are read: @FULFILLED@ discharges, @BREACHED@ breaches, and
-- anything else is the next position, with its marking — unless the
-- machine's own steps say no obligation took the act ('PassedOver').
data Verdict
  = Discharging
  | Breaching !Blame
  | Advancing ![NormPlacement]
  | PassedOver !PassOver
    -- ^ the replay reduced to a position, but the steps it caused are all
    -- pass-overs: nothing matched, expired or concluded a join. The
    -- position is the one we started from. See 'confirmAct'.
  | Untried !Text
    -- ^ the candidate could not be instantiated, or the replay errored or
    -- refused; the text says which
  deriving stock (Eq, Show)

-- | Why an act was passed over, as the machine's step for the candidate's
-- own obligation recorded it ('StepOutcome').
data PassOver
  = GuardFalse     -- ^ the act matched but its @PROVIDED@ came out false
  | TooEarly !Rational
    -- ^ the act matched but came before the window opened (@AFTER@,
    -- EVERY-EACH-QUANTIFIER-SPEC §5.1.2, R-X6): a nullity, the obligation
    -- stands; carries the instant the window opens
  | WrongAct       -- ^ not the act awaited
  | WrongParty
    -- ^ not this party's to do. An act is built with its own obligation's
    -- party, so 'confirmAct' gives no 'PassedOver' this reason: a step that says
    -- so makes the act 'Untried'
  | NoTaker
    -- ^ no step carried a pass-over reason at all: the log records no
    -- obligation matching, expiring or passing over this act. Listed, so
    -- that an act nobody took never reads as moving things along.
  deriving stock (Eq, Show)

data Outcome = MkOutcome
  { ocCandidate :: !Candidate
  , ocVerdict   :: !Verdict
  , ocSteps     :: ![DeonticStep]
    -- ^ the steps the hypothetical caused: the replay's, less one occurrence
    -- of each step the position's log already had ('newSteps')
  }

-- | Endpoint 22 \/ 24: append the hypothetical and run.
whatIf :: Rig -> Trace -> Position -> Hypothetical -> IO (Verdict, [DeonticStep])
whatIf rig tr pos hyp = verdictOf pos . snd <$> replay rig tr [hypotheticalExpr hyp]

-- | What a replay with the hypothetical appended says, before the
-- candidate's self-checks ('tryCandidate').
verdictOf :: Position -> Maybe (EvalDirectiveResult, [DeonticStep]) -> (Verdict, [DeonticStep])
verdictOf pos = \ case
  Nothing -> (Untried "the replay produced no result", [])
  Just (res, allSteps) -> (classify (contextOf steps) res, newSteps pos.posSteps steps)
    where steps = filter (.dsOwn) allSteps

-- | One candidate, tried: 'whatIf' on its hypothetical, with the tick's
-- stamp checked against what the machine did with it.
--
-- A 'TickPast' candidate's stamp is derived HERE ('deadlineOf', 'tickPast')
-- from the machine's timing rule — anchor plus @WITHIN@, expiry on a stamp
-- strictly past it — and §2.4 forbids trusting a derivation the evaluator
-- has not confirmed. So a tick is held to reveal an expiry: the steps it
-- caused must contain an 'Expired' or a 'JoinExpired'. If they do not, the
-- arithmetic disagreed with the machine (an anchor read from the wrong
-- clock would land the tick short by the gap) and the outcome is 'Untried'
-- saying so, rather than an 'Advancing' that looks like a genuine advance
-- and lets 'breaching' return @[]@ for a deadline that does breach.
tryCandidate :: Rig -> Trace -> Position -> Candidate -> IO Outcome
tryCandidate rig tr pos cand = fst <$> tryCandidateFrom rig tr pos cand

-- | 'tryCandidate', and beside it the position the hypothetical leads to,
-- read off the SAME replay that classified it: the trace with the
-- hypothetical appended, as 'position' would replay it. 'Nothing' when the
-- candidate was not run or the replay produced no result.
--
-- This is what iterating the what-if needs ("L4.Lts.Explore"): the next
-- position is the evaluator's own answer for the longer trace, so nothing
-- about it is predicted, and asking for it costs no second replay. The
-- position is returned whatever the verdict; a caller that reads it after
-- a 'PassedOver' or an 'Untried' is reading a run the classification has
-- already said moved nothing, or did not happen.
tryCandidateFrom :: Rig -> Trace -> Position -> Candidate -> IO (Outcome, Maybe Position)
tryCandidateFrom rig tr pos cand = case cand.cdHypothetical of
  Left why -> pure (MkOutcome {ocCandidate = cand, ocVerdict = Untried why, ocSteps = []}, Nothing)
  Right hyp -> do
    let extra = [hypotheticalExpr hyp]
    replayed <- replay rig tr extra
    let (verdict, steps) = verdictOf pos (snd replayed)
        whole = maybe [] (filter (.dsOwn) . snd) (snd replayed)
        verdict' = confirmBound cand.cdBound
                     (confirmAct cand.cdKind cand.cdStep steps (confirmTick cand.cdKind hyp steps whole verdict))
    pure (MkOutcome {ocCandidate = cand, ocVerdict = verdict', ocSteps = steps}, positionFrom rig tr extra pos.posNamed (pos.posStamps <> map literalStampOf extra) replayed)

-- | One event of a history appended to the trace and replayed: the steps it
-- caused (those after the position's own) and the position it leads to, read
-- off the same replay. It is 'tryCandidateFrom' for an event that is not a
-- candidate: a @#TRACE@'s own event, which "L4.Lts.Explore" replays before it
-- explores, and which nothing is checked against.
stepEvent :: Closed -> Rig -> Trace -> Position -> Expr Resolved -> IO ([DeonticStep], Maybe Position)
stepEvent closed rig tr pos e = do
  replayed <- replay rig tr [e]
  -- an event written with a stamp that is a name is worked out as the trace's
  -- own are ('position'); the trace's stamps are the position's
  stamps <- stampsOf closed tr.trStart [e]
  pure (snd (verdictOf pos (snd replayed)), positionFrom rig tr [e] (pos.posNamed <> namedOf [e] stamps) (pos.posStamps <> stamps) replayed)

-- | The act's self-check; see 'tryCandidate'. The candidate set is read off
-- the residual before the guard is asked (spec §1.1b, G9: the shapes are an
-- over-approximation of what the contract accepts), so an act whose
-- @PROVIDED@ comes out false is a candidate, and the replay reports it as
-- 'Advancing' to a marking that is the position's own. That would read as
-- moving things along. So an 'ActBy' outcome is held to the steps it
-- caused: if none of them is a match, an expiry, a breach or a join
-- terminal — if every one is a pass-over — the verdict is 'PassedOver'
-- with the reason, read from the machine's steps rather than decided here.
--
-- Which step's reason: the one its own obligation logged for the hypothetical
-- event. Under an @RAND@\/@ROR@ every obligation scrutinises the same event and
-- logs its own pass-over, in the machine's order, so the first reason in the log
-- is not always the candidate's. The step is found by its key: the place the
-- action is written and the entry into it ('StepRef'), which the candidate
-- carries ('stepRefs'). The party's name does not tell obligations apart: one
-- rule used for two obligations writes both at one place, a party the residual
-- holds unforced has no name to compare, and two parties can print alike and
-- differ. The steps read here are the replay's less those the position's log
-- already had ('newSteps'), so they hold the reason for the hypothetical event
-- and not the reasons the same obligations had for the trace's earlier events,
-- which the replay reads again once it parts from the position's log (and,
-- under an @ROR@ held apart from its other alternative, reads again further on
-- than the point where the logs part); an obligation's reason is the last of
-- its steps that gives one, which is the hypothetical's, the last event.
--
-- The act is built with its own obligation's party, so that obligation's step
-- says the party matched. If it says it did not, the run did not take the act
-- as that party's though the act was built by it, and the list has no reason to
-- give for it: the act is 'Untried', with a sentence that says what is known.
--
-- A candidate with no key, or whose key no pass-over step has, was not told
-- from the others by the steps. The reasons its place gives are then read, those
-- of the steps that name its party first (all of the place's, when the party is
-- unforced and has no name to compare), then all of the place's, then all of
-- the log's, and the first of those that gives any decides. The act has that
-- reason when they agree. When they do not, no one of them is known to be its
-- own, and it is 'Untried' with a sentence that says so; no reason anywhere is
-- 'NoTaker'. (The name of a party is recorded on a step where the party
-- comparison forced its fields: all of them on a match, which the candidate's
-- own comparison is, and up to the first difference on a mismatch, so a step
-- with the candidate's name at its place is the candidate's or another's of
-- the same party.)
--
-- A 'Joined' step does not count as the act being taken: it is the
-- compound reporting where it stands after both sides looked, and under an
-- @ROR@ with nothing matched it says "still open" — which is exactly the
-- pass-over case. The join terminals ('JoinReleased', 'JoinExpired',
-- 'JoinFailed', 'JoinStalled') do count: they are the @EVERY@ join
-- concluding.
confirmAct :: CandidateKind -> Maybe StepRef -> [DeonticStep] -> Verdict -> Verdict
confirmAct kind ref steps verdict = case (kind, verdict) of
  (ActBy n, Advancing _) | not (eventTaken steps) -> notTaken n
  -- a position that is already breached stays breached whatever it is told
  -- (the obligations it still waits on, 'carryBreach'), so "breached" says
  -- nothing about whether the act was taken
  (ActBy n, Breaching _) | not (eventTaken steps) -> notTaken n
  _ -> verdict
  where
    notTaken n = case ref >>= \ r -> snd <$> Map.lookup r latest of
      Just WrongParty -> Untried partyNotTaken
      Just why        -> PassedOver why
      Nothing         -> chosenReason n
    latest = passOverReasons steps
    chosenReason n =
      let atSite = [ (k, why) | (k, why) <- Map.elems latest, k.nkSite == n.lnSite ]
          own = case n.lnBearer of
            KnownParty name -> [ why | (k, why) <- atSite, k.nkBearerName == Just name ]
            UnforcedParty _ -> map snd atSite
      in case filter (not . null) (map nub [own, map snd atSite, map snd (Map.elems latest)]) of
           []                 -> PassedOver NoTaker
           ([WrongParty] : _) -> Untried partyNotTaken
           ([why] : _)        -> PassedOver why
           _                  -> Untried cannotTell

-- | What is known of an act that was not taken, when the steps at its rule give
-- more than one reason and do not say which is its own obligation's.
cannotTell :: Text
cannotTell = "no obligation took it, but the list cannot tell this act's obligation from another of the same rule, and they give different reasons"

-- | What is known of an act that its own obligation's step passed over as not
-- by its party, when the act was built with that party.
partyNotTaken :: Text
partyNotTaken = "the act was built with this obligation's own party, and the run did not take it as that party's, so the list has no reason to give"

-- | 'confirmAct' for an act that is not a candidate: one proposed from
-- outside, whose obligation nobody named in advance (the operational
-- ledger's @appendIf@, OPERATIONAL-LOWERING-SPEC §3.2). An 'Advancing' is
-- 'PassedOver' when no obligation took the act ('actTaken'), with the reason of
-- the one that came closest to taking it ('closestReason'), since there is no
-- candidate to say which obligation is asked.
--
-- A lapse that the act's run shows does not count as the act being taken,
-- whoever's the duty was. So an act that nobody asked for is passed over
-- although another's deadline went by before it, and so is an act that comes
-- after its own deadline, as it is where the ledger could read that deadline and
-- wrote a row for it first (legalese/l4-ide#1700). The position after the act is
-- the one after the lapse all the same. A lapse that breaches or fulfils the
-- contract stays the verdict: where the deadline could not be read there is no
-- row of its own to say so.
confirmProposed :: [DeonticStep] -> Verdict -> Verdict
confirmProposed steps verdict = case verdict of
  Advancing _ | not (actTaken steps) -> PassedOver (closestReason steps)
  _ -> verdict

-- | Why nobody took the act, when it is not known which obligation it was meant
-- for. Each obligation says why it did not take it, and the answer is the one the
-- sender can use most. The machine compares the party first, so every reason but
-- "not this party's" is said by an obligation of the sender, or by a line for any
-- party (@UNTIL ANY PARTY DOES terminate@).
--
-- First come the duties and permissions for an act that they name, the sender's own
-- and, for its own act, a line for any party: one whose @PROVIDED@ came out false,
-- then one whose window is not open yet, then one of the sender's for another act. A
-- condition comes before a window, because the log does not say whether the window of
-- the first is open, and an act put right now costs less than one put off until the
-- time of another duty is over. Then the sender's bans, in the same order: a ban's
-- window or condition is nothing to wait for or to meet. Then what names no act, of
-- the sender's: it matches every act, and a lasting duty has such lines only to keep
-- its time. Then "not this party's", and last what is left of the lines for any party.
--
-- The order the obligations are written in does not count; of two windows, the one
-- that opens first is named (legalese/l4-ide#1700).
closestReason :: [DeonticStep] -> PassOver
closestReason steps = case sortOn fst [ (farness k why, why) | (k, why) <- Map.elems (passOverReasons steps) ] of
  (_, why) : _ -> why
  []           -> NoTaker
  where
    farness :: NormKey -> PassOver -> (Int, Int, Rational)
    farness k why = (rank k why, kind why, case why of { TooEarly open -> open; _ -> 0 })
    rank :: NormKey -> PassOver -> Int
    rank k why
      | why `elem` [WrongParty, NoTaker]              = 3
      | forAnyParty k, not namesAct || why == WrongAct = 4
      | not namesAct                                  = 2
      | k.nkModal == DMustNot                         = 1
      | otherwise                                     = 0
      where namesAct = isJust k.nkActionHead
    kind :: PassOver -> Int
    kind = \ case { GuardFalse -> 0; TooEarly _ -> 1; WrongAct -> 2; WrongParty -> 3; NoTaker -> 4 }
    forAnyParty k = any (== Just anyPartyText) [k.nkBearer, k.nkBearerName, k.nkBearerSource]
    anyPartyText = prettyLayout (App emptyAnno anyoneRef [] :: Expr Resolved)

-- | Each obligation's reason for passing the act over, by its key: the last of
-- its steps that gives one, which is the one for the last event ('confirmAct').
passOverReasons :: [DeonticStep] -> Map.Map StepRef (NormKey, PassOver)
passOverReasons steps = Map.fromList
  [ (stepRefOf k, (k, why)) | s <- steps, Just k <- [s.dsNorm], Just why <- [passOverReason s] ]

-- | Did an obligation take the act? The machine takes an event off the trace in
-- one place only (@Contract10@), and logs it there as 'Matched', also when what
-- takes it is a continuation that began at a lapse the act's own run showed.
actTaken :: [DeonticStep] -> Bool
actTaken = any \ s -> case s.dsOutcome of
  Matched _ -> True
  _         -> False

-- | Did the event change anything: did any of these steps match it, expire on it,
-- breach on it, or conclude an @EVERY@ join? That is more than an act being taken
-- ('actTaken'): time passes with an act too. 'confirmAct' reads pass-over as
-- "none did". A 'Joined' step does not count; see 'confirmAct'.
eventTaken :: [DeonticStep] -> Bool
eventTaken = any \ s -> case s.dsOutcome of
  Matched _       -> True
  Expired _ _     -> True
  Breached _      -> True
  JoinReleased    -> True
  JoinExpired _ _ -> True
  JoinFailed _    -> True
  JoinStalled     -> True
  Joined _ _      -> False
  Waiting         -> False
  DroppedByEnd         -> False
  PartyMismatch   -> False
  ActionMismatch  -> False
  GuardFailed     -> False
  EarlyAct _      -> False

-- | Why a step passed its event over, when it says.
passOverReason :: DeonticStep -> Maybe PassOver
passOverReason s = case s.dsOutcome of
  GuardFailed    -> Just GuardFalse
  EarlyAct open  -> Just (TooEarly open)
  ActionMismatch -> Just WrongAct
  PartyMismatch  -> Just WrongParty
  _              -> Nothing

-- | The bound act's self-check; see 'tryCandidate' and 'BoundAct'. An act
-- completed with a witness is being asked about a SET, and everything the
-- outcome says about the set rests on the witness having been TAKEN. A
-- witness the contract passed over — the @PROVIDED@ the set is narrowed by
-- came out false for that value, say — establishes nothing about the other
-- values, so the outcome is 'Untried', naming the witness and what became
-- of it, rather than a 'PassedOver' that would read as the contract's
-- answer for every value.
--
-- The other verdicts stand as the machine gave them: an act that was taken
-- was taken, whatever the value in the binder.
confirmBound :: Maybe BoundAct -> Verdict -> Verdict
confirmBound mb verdict = case (mb, verdict) of
  (Just b, PassedOver _) | Right vs <- b.baWitness -> Untried (witnessPassedOver b vs)
  _ -> verdict

-- | Why a bound act with a passed-over witness is reported as untried.
--
-- The sentence's last clause is the obligation's own question, which the
-- modal decides: for a @MUST@ the unanswered question is what would
-- DISCHARGE it, and for a @SHANT@ it is what would BREACH it — doing an
-- act a prohibition's @PROVIDED@ accepts is the breach, so "discharge"
-- there names the opposite of what the rule does ('outcomeWord').
witnessPassedOver :: BoundAct -> [(Resolved, Expr Resolved)] -> Text
witnessPassedOver b vs = Text.concat
  [ bindsClause b
  , maybe "" (\ g -> ", which the condition " <> g <> " tests") b.baGuard
  , "; the one value tried, " <> valuesText vs
  , ", was passed over, so what would " <> outcomeWord b.baModal
  , " it is not confirmed here"
  ]

-- | What an act drawn from the set would do to the obligation it is drawn
-- from: a prohibition is breached by the act its condition accepts, and
-- every other modal is discharged by it.
outcomeWord :: DeonticModal -> Text
outcomeWord = \ case
  DMustNot -> "breach"
  _        -> "discharge"

-- | The refusal for a bound variable whose set the what-if can name but
-- cannot check, because no value of the binder's own type could be built
-- from what the module declares. The set is still described — that is a
-- fact of the rule's text — and the sentence says plainly that nothing was
-- replayed, so it is never read as the machine's word.
--
-- This is deliberately NOT 'cannotChoose'. That sentence belongs to the
-- other refusal, a name the residual holds unforced ('openLocals'), which
-- is unchanged: there the what-if cannot even say what the set is.
noWitness :: BoundAct -> Text -> Text
noWitness b why = Text.concat
  [ bindsClause b
  , ", so "
  , reach
  , "; no witness could be built to check that ("
  , why
  , "), so nothing was replayed"
  ]
  where
    -- "match THIS OBLIGATION", never bare "match": the set is read off one
    -- norm's own pattern and says nothing about the others in force at the
    -- position, one of which may forbid a member of it
    reach = case (b.baScope, b.baGuard, b.baBinders) of
      (_, Just _, _)              -> "any values the condition accepts would match this obligation"
      (BoundWholeAction, _, _)    -> "any act by this party would match this obligation"
      (BoundArgument, _, [_])     -> "any value in that place would match this obligation"
      (BoundArgument, _, _)       -> "any values in those places would match this obligation"

-- | @the rule binds `amount`@, the opening both sentences above share.
bindsClause :: BoundAct -> Text
bindsClause b = "the rule binds " <> Text.intercalate " and " (map binderText b.baBinders)

-- | A binder, spelled as the rule wrote it and without its section — the
-- same spelling 'cannotChoose' uses, and the one the action printed beside
-- it uses.
binderText :: Resolved -> Text
binderText r = "`" <> unqualifiedNameToText (getOriginal r) <> "`"

-- | @`amount` = 0@, for as many binders as the pattern has.
valuesText :: [(Resolved, Expr Resolved)] -> Text
valuesText vs = Text.intercalate ", " [ binderText r <> " = " <> prettyLayout e | (r, e) <- vs ]

-- | The tick's self-check; see 'tryCandidate'. Only a 'TickPast' is held to
-- it; an act is the machine's to route however it likes.
--
-- It is given the steps the tick caused, and the replay's own steps, all of
-- them. An expiry is read from the steps the tick caused. The end of a group is
-- read from the whole log: the group's verdict (@JoinFailed@, @JoinStalled@) is
-- there whether the tick gave it or the position had it already, as it does
-- for a group that was lost before the tick, and what shows the tick ended the
-- group is that none of its members still waits at the end of the log. Read
-- from the steps the tick caused, that depended on the order the machine logs
-- a group's verdict and its members' last looks in. Only the groups of the
-- norms the tick is computed from count: the verdict of another group, over
-- before the tick, says nothing of the tick.
confirmTick :: CandidateKind -> Hypothetical -> [DeonticStep] -> [DeonticStep] -> Verdict -> Verdict
confirmTick kind hyp steps replayed verdict = case (kind, hyp) of
  (TickPast _ _, Tick _) | Untried _ <- verdict -> verdict   -- the replay already said why
  (TickPast d lives, Tick t)
    | not (any revealsExpiry steps || any (endsGroup [ f.faJoinSite | l <- lives, Just f <- [l.lnMember] ]) replayed) -> Untried $
        "the tick to " <> prettyRatio t <> " past the deadline computed as " <> prettyRatio d
        <> " revealed no expiry: deadlineOf's arithmetic did not agree with the machine"
  _ -> verdict
  where
    -- a barrier that was lost already, or that is only a permission, says of its
    -- own deadline that it is over, and nobody in it waits after that; 'sites'
    -- are those of the groups the tick's own norms are members of
    endsGroup sites s = case s.dsOutcome of
      JoinFailed _ -> endsOwn sites s
      JoinStalled  -> endsOwn sites s
      _            -> False
    endsOwn sites s = let site = s.dsNorm >>= (.nkSite) in site `elem` sites && nobodyWaitsIn site
    nobodyWaitsIn site = null
      [ () | w <- replayed, Waiting <- [w.dsOutcome], Just m <- [w.dsNorm >>= (.nkMember)], m.moJoinSite == site ]
    revealsExpiry s = case s.dsOutcome of
      Expired _ _     -> True
      JoinExpired _ _ -> True
      Waiting         -> False
      DroppedByEnd         -> False
      PartyMismatch   -> False
      ActionMismatch  -> False
      GuardFailed     -> False
      EarlyAct _      -> False
      Matched _       -> False
      Breached _      -> False
      Joined _ _      -> False
      JoinReleased    -> False
      JoinFailed _    -> False
      JoinStalled     -> False

-- | The steps a hypothetical caused: the replay's log, less one occurrence of
-- each step the position's log already had.
--
-- This is a multiset difference and not a comparison of prefixes, because the
-- two logs do not stay in step. The machine runs the left operand of an @RAND@
-- or @ROR@ over every event, and only then the right one, when the @ROR@ is
-- held apart from its other alternative (one alternative can reach a
-- @REFUSE@, or reads an input that is not known), so a hypothetical that
-- changes what the left operand does changes the middle of the log, and
-- everything the right operand did before is still there, further on. A
-- prefix comparison would count that history as the hypothetical's, and read
-- an earlier event's step as the act being taken. A step carries its norm, its
-- activation and its clock, so two steps that agree in those are the same
-- thing happening, and a hypothetical that repeats an earlier event still
-- leaves its own step standing, because only one occurrence is removed. The
-- replay's order is kept.
--
-- The steps the two logs start with in common are dropped first, which is the
-- same answer and does not compare each of a long log's steps with every one
-- of the other's; what is left is compared as multisets ('sameStep').
newSteps :: [DeonticStep] -> [DeonticStep] -> [DeonticStep]
newSteps before after = go (map sameStep hadMore) [ (sameStep s, s) | s <- afterMore ]
  where
    shared = length (takeWhile id (zipWith (\ b a -> sameStep b == sameStep a) before after))
    hadMore = drop shared before
    afterMore = drop shared after
    go _ [] = []
    go had ((k, s) : rest) = case removeFirst k had of
      Just had' -> go had' rest
      Nothing   -> s : go had rest
    removeFirst k = \ case
      []                 -> Nothing
      h : hs | h == k    -> Just hs
             | otherwise -> (h :) <$> removeFirst k hs

-- | A step without the texts the log peeks at: the event's action and party,
-- the norm's bearer, and the party and the reason that a breach in the outcome
-- names (blamed, missed by, or declared). The log never forces what it
-- prints, so each says how much had been evaluated when the step was logged,
-- which differs between a run and a longer run of the same trace, so the same
-- look at an event can be logged with different texts in the replay and in the
-- position's run (an act that holds a value is such an event: the third trace
-- of @jl4/examples/lts/guarded-ror.l4@ is listed as moving things along when
-- steps are compared as they are logged). The place of the obligation, its
-- activation, its modal, the stamp, the clock and the rest of the outcome
-- stay: that a declared breach named a party stays too, as 'PartyNamed'
-- against 'NobodyNamed'.
sameStep :: DeonticStep -> DeonticStep
sameStep s = s
  { dsEvent = (\ e -> e {ekParty = Nothing, ekPartyName = Nothing, ekAction = Nothing, ekActionNF = Nothing}) <$> s.dsEvent
  , dsNorm = (\ k -> k {nkBearer = Nothing, nkBearerName = Nothing}) <$> s.dsNorm
  , dsOutcome = case s.dsOutcome of
      Breached b -> Breached (unnamed b)
      Joined c n -> Joined c (n {jnResult = case n.jnResult of { JoinBreached b -> JoinBreached (unnamed b); r -> r }})
      o          -> o
  }
  where
    unnamed b = b {bsBlame = Nothing, bsBlameName = Nothing, bsFailures = map failure b.bsFailures}
    failure = \ case
      MissedSummary _ what deadline -> MissedSummary Nothing what deadline
      DeclaredSummary (PartyNamed _) _ _ -> DeclaredSummary (PartyNamed Nothing) Nothing False
      DeclaredSummary NobodyNamed _ _ -> DeclaredSummary NobodyNamed Nothing False

classify :: MarkingContext -> EvalDirectiveResult -> Verdict
classify ctx res = case res.result of
  Reduction (Reduced (MkNF v)) -> case v of
    ValFulfilled  -> Discharging
    ValBreached r -> Breaching (blameOf r)
    _             -> Advancing (markingOf ctx v)
  Reduction (Reduced Omitted)      -> Untried "the residual was omitted"
  Reduction (ReducedRefused ref)   -> Untried (Text.unlines (prettyRefusal ref))
  Reduction (ReducedErrored exc)   -> Untried (Text.unlines (prettyEvalException exc))
  -- as the Stuck it used to be (UNKNOWN-EVALUATION-SPEC §4.7.4)
  Reduction o@(ReducedUndetermined _) -> Untried (prettyReductionOutcome o)
  Assertion _                      -> Untried "not a #TRACE"

-- | The enabled set: every candidate, tried.
data EnabledSet = MkEnabledSet
  { esPosition :: !Position
  , esOutcomes :: ![Outcome]
  }

enabledSet :: Rig -> Trace -> IO (Maybe EnabledSet)
enabledSet = enabledSetWith literalOnly

-- | 'enabledSet', with deadlines read by the reader given ('candidatesWith'),
-- and the start and the stamps of the events that the file writes as names
-- ('positionWith'). 'enabledSet' works out neither, as the durable ledger's
-- reads are ruled to be literal-only ('candidatesOf').
enabledSetWith :: Closed -> Rig -> Trace -> IO (Maybe EnabledSet)
enabledSetWith closed rig tr = positionWith closed rig tr >>= \ case
  Nothing -> pure Nothing
  Just pos -> do
    cands <- candidatesWith closed rig tr pos
    outcomes <- for cands (tryCandidate rig tr pos)
    pure (Just MkEnabledSet {esPosition = pos, esOutcomes = outcomes})

-- | 'enabledSetWith' of a position that has at most this many obligations in
-- force. 'Left' how many it has where there are more, and nothing is tried
-- there.
enabledSetUpTo :: Closed -> Int -> Rig -> Trace -> IO (Maybe (Either Int EnabledSet))
enabledSetUpTo closed most rig tr = positionWith closed rig tr >>= traverse \ pos ->
  case length pos.posMarking of
    n | n > most -> pure (Left n)
    _ -> do
      cands <- candidatesWith closed rig tr pos
      outcomes <- for cands (tryCandidate rig tr pos)
      pure (Right MkEnabledSet {esPosition = pos, esOutcomes = outcomes})

-- | Endpoint 19: the candidates that lead to @FULFILLED@.
discharging :: EnabledSet -> [Outcome]
discharging es = [ o | o <- es.esOutcomes, Discharging <- [o.ocVerdict] ]

-- | Endpoint 20: the candidates that lead to @BREACHED@.
breaching :: EnabledSet -> [Outcome]
breaching es = [ o | o <- es.esOutcomes, Breaching _ <- [o.ocVerdict] ]

-- | The rest of endpoint 18: the candidates that lead to another position.
-- An act the steps say nobody took is not among them ('confirmAct'); it is
-- 'passedOver'.
advancing :: EnabledSet -> [Outcome]
advancing es = [ o | o <- es.esOutcomes, Advancing _ <- [o.ocVerdict] ]

-- | The acts the contract would not take: listed, tried, and passed over by
-- every obligation in force. The position does not change.
passedOver :: EnabledSet -> [Outcome]
passedOver es = [ o | o <- es.esOutcomes, PassedOver _ <- [o.ocVerdict] ]

-- | The shapes that were listed but could not be run.
untried :: EnabledSet -> [Outcome]
untried es = [ o | o <- es.esOutcomes, Untried _ <- [o.ocVerdict] ]

-- | Run the module with every directive dropped except this trace, which
-- gets the extra events appended. The directive is found by equality with
-- the one the module carries. Beside the result, the module's own top-level
-- heap as this run built it — the environment the hypothetical was
-- evaluated in, over 'rigEnv' and the builtins ('posReplayScope').
replay :: Rig -> Trace -> [Expr Resolved] -> IO (Environment, Maybe (EvalDirectiveResult, [DeonticStep]))
replay rig tr extra = do
  let MkModule a uri section = rig.rigModule
      m' = MkModule a uri (rewrite section)
  (topLevel, results) <- execEvalModuleWithDeonticLog rig.rigConfig rig.rigEntityInfo rig.rigEnv m'
  pure (topLevel, listToMaybe results)
  where
    rewrite (MkSection a n aka given decls) = MkSection a n aka given (mapMaybe keep decls)
    keep = \ case
      Directive a d
        | d == tr.trDirective, Contract ca c t evs <- d ->
            Just (Directive a (Contract ca c t (evs <> extra)))
        | otherwise -> Nothing
      Section a s -> Just (Section a (rewrite s))
      other -> Just other

-- | An action pattern as an event's action would be written: every
-- expression operand read through the residual's heap ('reifyExpr'), and
-- every BINDER left standing as its own name. A pattern that binds
-- therefore yields the SET's shape — @Pay (Tenant OF "Alice") (Landlord OF
-- "Ms Ng") amount@ — and it is 'patternBinders' that says which names are
-- open and 'candidatesOf' that fills them with a witness ('BoundAct') or
-- refuses. Whether what is left still names a local the replay cannot
-- resolve is 'closedAction''s question, asked by 'candidatesOf' on the
-- whole instantiated action, since a constructor pattern's operands are
-- each read here on their own.
--
-- Until 2026-09-21 a 'PatVar' was refused outright here, which is what put
-- the only discharging act of three of the proxy's four contracts under
-- "What could not be tried" (LTS-VISUALISER §7.7 point 2).
patternExpr :: Environment -> Pattern Resolved -> IO (Either Text (Expr Resolved))
patternExpr env = \ case
  PatVar _ v -> pure (Right (Var emptyAnno v))
  PatLit _ l -> pure (Right (Lit emptyAnno l))
  PatExpr _ e -> Right <$> reifyExpr env e
  PatApp _ con ps -> do
    args <- traverse (patternExpr env) ps
    pure (App emptyAnno con <$> sequence args)
  PatCons _ _ _ -> pure (Left "the action is a list pattern, which the what-if does not instantiate")

-- | The variables an action pattern binds, in source order, each with where
-- it sits: a 'PatVar' at the top IS the action, one under a constructor is
-- an operand. This reads the pattern's shape and nothing else.
patternBinders :: Pattern Resolved -> [(BoundScope, Resolved)]
patternBinders = go BoundWholeAction
  where
    go scope = \ case
      PatVar _ v    -> [(scope, v)]
      PatApp _ _ ps -> concatMap (go BoundArgument) ps
      PatCons _ a b -> go BoundArgument a <> go BoundArgument b
      PatLit _ _    -> []
      PatExpr _ _   -> []

-- | What the what-if knows about a binding action pattern: the set, and one
-- act drawn from it to try. 'Nothing' when the pattern binds nothing, which
-- is every other candidate.
boundActOf :: Rig -> Trace -> (Expr Resolved -> IO (Expr Resolved)) -> Environment -> RAction Resolved -> IO (Maybe BoundAct)
boundActOf rig tr work env act = case patternBinders act.action of
  [] -> pure Nothing
  bs -> do
    let types = binderTypes rig.rigEntityInfo act.action
    guardText <- for (guardOn (map (getUnique . snd) bs) act.provided) \ g ->
      prettyLayout <$> reifyExpr env g
    values <- for bs \ (scope, v) ->
      fmap (v,) <$> witnessFor rig tr work env act.provided (Map.lookup (getUnique v) types) scope v
    pure $ Just MkBoundAct
      { baScope   = if any ((== BoundWholeAction) . fst) bs then BoundWholeAction else BoundArgument
      , baModal   = act.modal
      , baBinders = map snd bs
      , baGuard   = guardText
      , baWitness = sequence values
      }

-- | The witness in the binders' places.
fillBinders :: [(Resolved, Expr Resolved)] -> Expr Resolved -> Expr Resolved
fillBinders vs = Optics.transformOf (Optics.gplate @(Expr Resolved)) subst
  where
    table = [ (getUnique r, e) | (r, e) <- vs ]
    subst e = case e of
      Var _ r -> fromMaybe e (lookup (getUnique r) table)
      _       -> e

-- | A value for the binder to take in the ONE act the what-if replays.
-- Three sources, in this order, and no others — a value the module never
-- mentions would be a guess, and §2.4's whole point is that the what-if
-- guesses nothing:
--
--   1. the other side of a comparison in the @PROVIDED@ guard that has the
--      binder as a whole operand ('guardOther'), read through the
--      residual's heap: for @price >= 20@ that is @20@, and for the
--      promissory note's @is money at least equal within error `Amount
--      Transferred` `Next Payment Due Amount With Penalty`@ it is the
--      'Money' the machine has already computed. Nothing here decides
--      whether the guard then HOLDS — a @price > 20@ whose threshold is 20
--      is passed over on the replay and 'confirmBound' says so;
--   2. else the simplest value of the binder's declared type
--      ('binderTypes'): @0@ for a @NUMBER@, @\"\"@ for a @STRING@, and the
--      first constructor that takes no fields for a declared type;
--   3. else, for a binder that IS the whole action and so has no declared
--      type to read, an act the module itself writes in this @#TRACE@
--      ('authoredAct').
--
-- Nothing is inferred about the type; the type checker's own record of it
-- is read, and where it kept none the what-if says so rather than invent a
-- value.
--
-- Route 1's value is held to the binder's declared type ('fitsType') before
-- it is taken. 'guardOther' reads the guard's SHAPE, and in an application
-- the two argument places need not be the same type, so the operand beside
-- the binder can be a value the binder could never hold. The replay does
-- not type-check a hypothetical, so an unchecked witness reaches the
-- reader either as the evaluator's internal error — the one text
-- @doc/reference/regulative/lts-list.md@ promises the list never shows —
-- or, silently and therefore worse, as the contract's answer for a value
-- the contract was never given. A value that does not fit falls to route 2
-- rather than being shipped.
witnessFor :: Rig -> Trace -> (Expr Resolved -> IO (Expr Resolved)) -> Environment -> Maybe (Expr Resolved) -> Maybe (Type' Resolved) -> BoundScope -> Resolved -> IO (Either Text (Expr Resolved))
witnessFor rig tr work env mprovided mty scope v = do
  fromGuard <- case mprovided >>= guardOther (getUnique v) of
    Nothing -> pure Nothing
    Just e  -> do
      e' <- reifyExpr env e >>= work
      let usable = closedValue rig.rigEntityInfo e'
            && all (\ ty -> fitsType rig.rigEntityInfo ty e') mty
      pure (if usable then Just e' else Nothing)
  pure case fromGuard of
    Just e  -> Right e
    Nothing -> case mty of
      Just ty -> simplestOfType rig.rigEntityInfo ty
      Nothing -> case scope of
        BoundArgument -> Left ("no declared type was recorded for " <> binderText v)
        BoundWholeAction -> case authoredAct tr of
          Just a  -> Right a
          Nothing -> Left "this #TRACE writes no act of its own to try"

-- | The guard, when it names one of these binders: only then does it
-- narrow the set, and only then is it worth printing beside it.
guardOn :: [Unique] -> Maybe (Expr Resolved) -> Maybe (Expr Resolved)
guardOn us mg = do
  g <- mg
  let named = [ getUnique r | Var _ r <- subExprs g ]
  guard (any (`elem` us) named)
  pure g

-- | The other side of a comparison in which the binder appears as a whole
-- operand. This reads the guard's SHAPE — syntax, not semantics: it does
-- not evaluate the guard, decide whether it holds, or solve it. The value
-- it finds is a candidate for the replay to judge.
guardOther :: Unique -> Expr Resolved -> Maybe (Expr Resolved)
guardOther u g = listToMaybe (mapMaybe beside (subExprs g))
  where
    beside = \ case
      Equals _ a b      -> pick a b
      Leq    _ a b      -> pick a b
      Geq    _ a b      -> pick a b
      Lt     _ a b      -> pick a b
      Gt     _ a b      -> pick a b
      App    _ _ [a, b] -> pick a b
      _                 -> Nothing
    pick a b
      | isBinder a = Just b
      | isBinder b = Just a
      | otherwise  = Nothing
    isBinder = \ case
      Var _ r -> getUnique r == u
      _       -> False

-- | An expression and every expression inside it.
subExprs :: Expr Resolved -> [Expr Resolved]
subExprs = Optics.toListOf (Optics.cosmosOf (Optics.gplate @(Expr Resolved)))

-- | Is this a value the replay can carry with no environment of its own —
-- built only from literals, lists and constructor applications?
-- 'reifyExpr' substitutes what the heap has FORCED and leaves everything
-- else as written, so this is how a threshold the machine has computed is
-- told from the name of one it has not.
closedValue :: EntityInfo -> Expr Resolved -> Bool
closedValue info = \ case
  Lit  _ _    -> True
  List _ es   -> all (closedValue info) es
  App  _ r es -> isConstructor info r && all (closedValue info) es
  _           -> False

isConstructor :: EntityInfo -> Resolved -> Bool
isConstructor info r = case Map.lookup (getUnique r) info of
  Just (_, TypeCheck.KnownTerm _ Constructor) -> True
  _                                           -> False

-- | An act the module itself writes for this contract: the action of the
-- first authored @PARTY … DOES a AT t@ in this very @#TRACE@. A @#TRACE@ is
-- type-checked against its contract, so such an action IS an act of the
-- contract's own action type — which is what makes it a witness the what-if
-- did not invent. Read only for a binder that is the whole action, where
-- there is no constructor to read a declared type from.
authoredAct :: Trace -> Maybe (Expr Resolved)
authoredAct tr = listToMaybe [ a | Event _ (MkEvent _ _ a _ _) <- tr.trEvents ]

-- | The declared type of each variable an action pattern binds, where the
-- pattern says what it is: a binder in an argument position fills one of
-- its constructor's declared fields, and that field's type is the type
-- checker's own (the constructor's @'TypeCheck.KnownTerm' _ 'Constructor'@
-- entry in the 'EntityInfo').
--
-- A binder that IS the whole action has no such wrapper and is not in here.
-- Measured 2026-09-21, which is why this reads the constructor rather than
-- the binder: a pattern binder reaches NEITHER the module-level
-- 'EntityInfo' the rig carries (@doCheckProgram@ returns the top-level
-- environment, not the reader-local scope @inferPatternVar@'s @makeKnown@
-- opens) NOR its own annotation (@inferPatternVar@ builds the 'PatVar' with
-- a bare @mkAnno@, and only 'PatApp' and 'PatCons' are stamped by
-- @setAnnResolvedType@).
binderTypes :: EntityInfo -> Pattern Resolved -> Map Unique (Type' Resolved)
binderTypes info = Map.fromList . go
  where
    go = \ case
      PatApp _ con ps ->
        [ (getUnique v, ty) | (PatVar _ v, ty) <- zip ps (argTypes con) ] <> concatMap go ps
      PatCons _ a b -> go a <> go b
      PatVar _ _    -> []
      PatLit _ _    -> []
      PatExpr _ _   -> []
    argTypes con = case Map.lookup (getUnique con) info of
      Just (_, TypeCheck.KnownTerm t Constructor) -> [ ty | MkOptionallyNamedType _ _ ty <- funArgs t ]
      _                                           -> []
    funArgs = \ case
      Forall _ _ t -> funArgs t
      Fun _ args _ -> args
      _            -> []

-- | Does this value sit in that declared type, as far as its SHAPE can
-- say? Used to hold 'witnessFor''s guard route to the binder's own type.
--
-- It is a head check and nothing more: @NUMBER@ wants a numeric literal,
-- @STRING@ a string literal, and a declared type wants an application of
-- one of its own constructors — the same three cases 'simplestOfType'
-- builds, read in the other direction. Where either side is one this
-- cannot read it ABSTAINS and returns 'True', because refusing on a type
-- it cannot read would close the guard route for values it has no reason
-- to doubt (the promissory note's @Money@ witness among them). So a
-- 'False' here is a mismatch the shape actually showed, never a guess.
fitsType :: EntityInfo -> Type' Resolved -> Expr Resolved -> Bool
fitsType info ty e = case ty of
  TyApp _ r []
    | getUnique r == TypeCheck.numberUnique -> case e of
        Lit _ (NumericLit _ _) -> True
        _                      -> False
    | getUnique r == TypeCheck.stringUnique -> case e of
        Lit _ (StringLit _ _) -> True
        _                     -> False
    | otherwise -> case headSymbol e of
        Nothing -> True
        Just c  -> maybe True ((getUnique r ==) . getUnique) (constructorResult info c)
  _ -> True
  where
    headSymbol = \ case
      App _ c _ -> Just c
      Var _ c   -> Just c
      _         -> Nothing

-- | The type a name builds, when the name is a constructor at all.
-- 'Nothing' for everything else, which is 'fitsType''s abstain.
constructorResult :: EntityInfo -> Resolved -> Maybe Resolved
constructorResult info c = case Map.lookup (getUnique c) info of
  Just (_, TypeCheck.KnownTerm cty Constructor) -> resultHead cty
  _                                             -> Nothing
  where
    resultHead = \ case
      Forall _ _ t -> resultHead t
      Fun _ _ res  -> resultHead res
      TyApp _ r [] -> Just r
      _            -> Nothing

-- | The simplest value of a type, from what the module declares. 'Left'
-- says which part could not be answered, and that sentence reaches the
-- reader inside 'noWitness'.
simplestOfType :: EntityInfo -> Type' Resolved -> Either Text (Expr Resolved)
simplestOfType info = \ case
  TyApp _ r []
    | getUnique r == TypeCheck.numberUnique -> Right (Lit emptyAnno (NumericLit emptyAnno 0))
    | getUnique r == TypeCheck.stringUnique -> Right (Lit emptyAnno (StringLit emptyAnno ""))
    | otherwise -> case nullaryConstructors info r of
        (c : _) -> Right (App emptyAnno c [])
        []      -> Left ("`" <> unqualifiedNameToText (getOriginal r) <> "` declares nothing that takes no fields")
  _ -> Left "its type is not one a value can be built of here"

-- | Every constructor of this type that takes no fields, in the order the
-- type checker allocated them, which within a @DECLARE@ is the order they
-- are written.
nullaryConstructors :: EntityInfo -> Resolved -> [Resolved]
nullaryConstructors info ty =
  [ Def u n
  | (u, (n, TypeCheck.KnownTerm (TyApp _ r []) Constructor)) <- Map.toList info
  , getUnique r == getUnique ty
  ]

-- | The refusal wording for a name the what-if would have to supply and
-- cannot: a local the residual holds unforced ('openLocals').
--
-- Until 2026-09-21 a pattern's own variable ('PatVar') was refused with
-- this same sentence, on the reading that to the reader they were the same
-- fact. They are not, and that is what §7.7 point 2 measured: a bound
-- variable leaves the what-if able to say what the SET of discharging acts
-- IS ('BoundAct'), where an unforced local leaves it unable to say even
-- that. The bound case now has its own sentences ('noWitness',
-- 'witnessPassedOver') and usually has no refusal at all; this one is
-- unchanged, wording included, because the list's consumers key on it
-- (`etc/lts-reader-proxy/RESULTS.md` §3.1).
--
-- The name is spelled as the rule wrote it, without its section. A local
-- declared under a @§@ — a @WHERE@'s @y@ — resolves to a section-qualified
-- name, and until 2026-09-19 the refusal printed that (\`inner.y\`) beside
-- an action printed by 'prettyLayout' as @pay OF (y PLUS 1)@, so the two
-- halves of one line spelled one name two ways.
cannotChoose :: Name -> Text
cannotChoose v = "the action binds `" <> unqualifiedNameToText v <> "`, which the what-if cannot choose"

-- | The refusal wording for a function local to the rule that the action
-- applies (@pay (f 3)@, with @f@ an input of the rule or a @WHERE@ local),
-- which the replay cannot resolve and the residual cannot read back: a
-- function is not a value 'reifyRef' can spell. Until review of
-- smucclaw/l4-ide#1107 such an act reached the replay, and its reason was
-- the evaluator's "Internal error: f is not in scope. Please report this as
-- a bug." (measured 2026-11-25, on unstable as on #1107).
appliesLocal :: Name -> Text
appliesLocal f = "the action applies `" <> unqualifiedNameToText f <> "`, a function local to the rule, which the what-if cannot supply"

-- | An instantiated action the replay can evaluate, or the reason it
-- cannot: the first local it still names that the residual holds unforced
-- and the replay's scope does not resolve. Asked BEFORE the replay, so the
-- refusal is the what-if's own sentence and never the evaluator's
-- "Internal error: amount is not in scope" (which is what a replay of such
-- an action produced until 2026-09-19).
--
-- Nor may it read a section @GIVEN@ the residual has not forced, itself or
-- through a rule ('actionReads'), the rule a deadline is held to too
-- ('closedDeadline'). "L4.Discharge" makes the @GIVEN@ a parameter under
-- its own unique, which is also a top-level name, so 'openLocals' passes it,
-- and the replay, which evaluates the act in the module's scope, read its
-- @TYPICALLY@ default and not what a @WITH@ supplied: under @`the deal`
-- MEANS `the duty` WITH `the price` IS 10 PLUS 10@ the act @pay `the price`@
-- was tried as @pay 30@ and passed over, so @l4 explore@ drew no pay edge
-- and @l4 lts@ said it was not the act awaited, where the run is fulfilled
-- by @pay 20@ (measured 2026-11-25, on unstable as on #1107; through a rule,
-- the replay stopped with an internal error instead). The cost is an act
-- whose @GIVEN@ nothing supplies, in a module in which a @WITH@ elsewhere
-- names it, which the replay would have tried at the default the run uses
-- too: it is untried as well. Where the @GIVEN@ has a default and no @WITH@
-- in the module or in any module it imports names it, the act is tried at
-- the default, as the run takes it ('openGivens'); an act that reaches the
-- @GIVEN@ through a rule is untried whatever supplies it, a known limit that
-- the ruling's fifth condition names for an act. Ruled by Meng 2026-11-29
-- (card S1, Explore Deadline Rulings, option B), for a deadline as for an act,
-- except that a deadline through a rule is untried by a choice of Claude's,
-- decided 2026-11-30, pending Meng's review ('moduleReadsAtDefaults').
closedAction :: ModuleReads -> Set Unique -> Environment -> Expr Resolved -> Either Text (Expr Resolved)
closedAction known scope env e = case openLocals scope env e of
  (v : _) -> Left (cannotChoose v)
  []
    -- a local named where 'openLocals' does not look, the head of an
    -- application (@f 3@, @`twice` WITH y IS 3@): 'cannotChoose' would say
    -- the act binds it, which it does not
    | (f : _) <- openRefs scope env e -> Left (appliesLocal (getOriginal f))
    | Map.null known.mrSectionGivens -> Right e
    -- a rule first, as for a deadline: after "L4.Discharge" a call of a rule
    -- that reads a section GIVEN passes the GIVEN too, which the act did not
    -- spell
    | ((r, g) : _) <- [ (r, g) | r <- names, Just g <- [Map.lookup (getUnique r) known.mrSectionRules] ] ->
        Left ("the action reads " <> quoted r <> ", which reads " <> runReadText False g <> inARun)
    | ((r, f) : _) <- [ (r, f) | r <- names, Just f <- [Map.lookup (getUnique r) (openGivens known)] ] ->
        Left ("the action reads " <> runReadText True (ReadsSectionGiven (getOriginal r) f) <> inARun)
    | otherwise -> Right e
  where
    names = namesIn e
    quoted r = "`" <> unqualifiedNameToText (getOriginal r) <> "`"
    inARun = ", so the act is known only in a run and the what-if cannot try it"

-- | What an action is held to ('closedAction'): the reader's 'ModuleReads'
-- when it has them, and, when it works nothing out ('literalOnly', which
-- @/position@ and the durable ledger read with), those of the rig's own
-- module alone ('moduleReads' with no imports, not 'moduleReadsAtDefaults').
--
-- So the service's position holds open every section @GIVEN@ of the deployed
-- file itself, and does not try it at its default, a @WITH@ for it or not.
-- That is new in this PR: on unstable the position tried such an act at its
-- default. Card S1 of Explore Deadline Rulings, condition 4, leaves @/position@ as the PR has it.
-- It holds none of an import's open: an act that reads a section @GIVEN@ of
-- an imported file is tried at its default there, as on unstable, and where
-- the imported file supplies the @GIVEN@ with a @WITH@ the awaited act is
-- passed over with nothing untried (measured, "LtsListSpec" case 9c), where
-- @l4 lts@ and @l4 explore@, which give the imports, hold it untried.
--
-- A party is held to less ('partyOpenGivens'): to the module's own section
-- @GIVEN@s that a @WITH@ in the module names. A @WITH@ for one can sit only in the
-- module itself (an importing file cannot supply an import's, and an import
-- cannot see this module's), so scanning the module alone is exact for them.
-- On @unstable@ the position offered the act of a party that is a call on a
-- @GIVEN@ with a default and no @WITH@ (measured 2026-12-23, "LedgerRoutesSpec",
-- @partyGivenSpec@), and holding it open as an act's is would take that answer
-- away.
actionReads :: Closed -> Rig -> ModuleReads
actionReads closed rig = case closed.clEval of
  Just _  -> closed.clReads
  Nothing -> withUnsupplied rig.rigModule [] (unsuppliedIn [rig.rigModule]) (moduleReads rig.rigModule [])

-- | The names in an expression that the replay cannot resolve and the
-- residual cannot supply: each @Var@ whose unique the obligation's
-- environment holds — a local it closed over, still there after
-- 'reifyExpr' because it is unforced or unspellable — and that is neither
-- a module top-level name nor an import (the replay's scope,
-- 'posReplayScope') nor a builtin (sort @\'b\'@, minted by
-- "L4.TypeCheck.Environment.TH"). In source order, once per occurrence.
--
-- A @Var@ the environment does NOT hold is left alone: it is bound inside
-- the expression itself (a @WHERE@ local, a lambda's input), or it is
-- genuinely broken — and a genuinely broken one must reach the replay and
-- fail there, loudly, as 'Untried' with the evaluator's own message. This
-- function narrows only the case it can name with confidence.
openLocals :: Set Unique -> Environment -> Expr Resolved -> [Name]
openLocals scope env e =
  [ getOriginal r
  | Var _ r <- Optics.toListOf (Optics.cosmosOf (Optics.gplate @(Expr Resolved))) e
  , let u = getUnique r
  , Map.member u env
  , u.sort /= 'b'
  , not (Set.member u scope)
  ]

-- | Substitute what the residual's heap has already forced. A @Var@ bound
-- in the obligation's environment to a forced value becomes that value's
-- literal form ('reifyRef'), so an @EXACTLY t@ under an @EVERY@ names the
-- member; anything unforced, or not a value this can spell, is left as
-- written and resolves — or fails, loudly, as 'Untried' — when the replay
-- evaluates it in the module's environment ('closedAction' catches the
-- unforced-local case first). Every @Var@ in the expression is visited,
-- under any operator: until 2026-09-19 only the arguments of an @App@ were,
-- so @Deliver Tenant (p's landlord) what@ kept its @p@ under the projection
-- unread even when the residual had forced it, and the replay then failed
-- on a name it could have been handed as a literal (measured:
-- @ok/regulative-reference-expressions.l4@'s @projection operand@, one
-- mismatched event in, listed "Internal error: p is not in scope" before
-- and discharging after).
reifyExpr :: Environment -> Expr Resolved -> IO (Expr Resolved)
reifyExpr env = Optics.transformMOf (Optics.gplate @(Expr Resolved)) \ case
  Var a r -> case Map.lookup (getUnique r) env of
    Just rf -> fromMaybe (Var a r) <$> reifyRef rf
    Nothing -> pure (Var a r)
  other -> pure other

-- | The party of a candidate act, as an expression the replay can evaluate in
-- the module's environment, where a name local to the rule is not in scope.
--
-- What the residual forced is read back, as 'reifyExpr' does. A party that
-- names a local of the rule that the residual holds /unforced/ (@PARTY who@, or
-- @PARTY (other who)@, with @who@ bound to the call @other Bob@ that the
-- rule was handed) used to stay a bare name, and the replay then failed on it
-- with the evaluator's own "Internal error: who is not in scope"
-- (legalese/l4-ide#1193). The name is now replaced by the expression it is
-- bound to, read back in that binding's own environment, to a depth of 8 (a
-- chain of rules each handing the next a call on its own input) and to
-- 1000 replacements in all (the read-back shares nothing, so a chain that
-- hands on several calls over several inputs would otherwise grow as their
-- number to the power of the depth).
--
-- What it does not read back is refused with a reason, as an action's is
-- ('closedAction'), and not left for the replay to fail on: a name still
-- unforced when the depth or the budget is spent, a function the rule holds
-- (applied in the party, where 'reifyExpr' never looks: an application's head
-- is a name, not an expression), and a closure.
--
-- A call that reads a section @GIVEN@ a @WITH@ may supply, directly or through
-- a rule, is refused too, whether or not a name was replaced: the replay works
-- the call out in the module, at the @GIVEN@'s default, and an act spelled by
-- the default's party is not the run's (an act that is the run's own is then
-- missing, and the graph says nothing untried). A party written in place
-- (@PARTY (other payer)@, @payer@ a section @GIVEN@) is such a call with no name replaced,
-- legalese/l4-ide#1255. Where the contract has already forced the @GIVEN@ the
-- read-back above has put its value in the call, and nothing is left to read.
-- The @GIVEN@s that count are those a @WITH@ names anywhere in the module or
-- its imports ('partyOpenGivens'), the module-wide test the ruling for an act
-- uses (card S1 of Explore Deadline Rulings). Not those 'openGivens' adds, a
-- @GIVEN@ with no default that no @WITH@ names: for an act that is untried
-- because the replay cannot take its value, but a party that is such a @GIVEN@
-- itself is drawn under its own name, the one party a run can have there, and a
-- call on one stops loudly (decided by Claude 2026-12-23, pending Meng's
-- review). A rule that reads such a @GIVEN@ is held to the same set
-- ('mrPartyRules'). Its name is in the reason where the call does not carry
-- the @GIVEN@ (a rule of an imported file, or one the contract has forced the
-- @GIVEN@ of); inside the module a call carries it, and the reason names the
-- @GIVEN@ alone. Through a rule the act stays untried whatever the contract
-- has worked out, a known limit of this build that the ruling for an act
-- names. A rule that fixes the @GIVEN@ with a @WITH@ of its own counts as
-- reading it, and so does a @GIVEN@ of another section that a @WITH@ names by
-- spelling ('moduleReadsAtDefaults'), as for an act.
--
-- Where what is left is a closed call that reads no ledger, rule that reads
-- one, or clock, it is worked out, so that the act is spelled by who does it
-- (@PARTY Ann@, not @PARTY other OF Bob@), as an act of a party that was
-- forced is. Otherwise the act is drawn under the call, which the replay works
-- out in the run (a ledger it reads is the run's), and which is labelled by
-- the call: an actor named for @--fair@ is matched on the head of that label.
candidateParty :: Closed -> ModuleReads -> Set Unique -> RawObligation NF -> IO (Either Text (Expr Resolved))
candidateParty closed known scope raw =
  -- a number in the party is written as the act's are ('exactNumbers'), so that a printed path replays
  fmap exactNumbers <$> readParty closed known scope raw

readParty :: Closed -> ModuleReads -> Set Unique -> RawObligation NF -> IO (Either Text (Expr Resolved))
readParty closed known scope raw = case raw.roParty of
  Right nf -> maybe (Left "the party was never forced and could not be read back") Right <$> reifyValue reifyNF nf
  Left e0 -> do
    MkReadBack e stuckNames big didReplace <- readBackNames scope raw.roEnv e0
    let givenReads = [ rr | rr@ReadsSectionGiven {} <- directReads (partyOpenGivens known) e ]
        ruleReads = [ (n, rr) | n <- namesIn e, Just rr <- [Map.lookup (getUnique n) known.mrPartyRules] ]
    case () of
      _ | big -> pure (Left "the party is handed a call too large to read back here, so the act cannot be tried here")
        | (r : _) <- stuckNames ->
            pure (Left ("the party reads `" <> unqualifiedNameToText (getOriginal r) <> "`, "
                        <> Map.findWithDefault "a name local to the rule" (getUnique r) known.mrLocals
                        <> ", which the contract has not worked out yet, so the act cannot be tried here"))
        | (rr : _) <- givenReads ->
            pure (Left ("the party reads " <> runReadText True rr <> ", so it is worked out only in a run and the act cannot be tried here"))
        | ((n, rr) : _) <- ruleReads ->
            pure (Left ("the party reads `" <> unqualifiedNameToText (getOriginal n) <> "`, which reads " <> runReadText False rr <> ", so it is worked out only in a run and the act cannot be tried here"))
        | didReplace, Just ev <- closed.clEval, closedCall e -> do
            -- the evaluator's own stop at a limit is not this act's: the replay will meet it again
            -- and say so as an untried act, where the stop would end the exploration
            worked <- handle (\ (LimitStopped _) -> pure Nothing) $ ev e >>= \ case
              Right v -> reifyValue reifyNF v
              Left _  -> pure Nothing
            pure (Right (fromMaybe e worked))
        | otherwise -> pure (Right e)
  where
    closedCall = closedCallIn known

-- | Is this expression worked out the same outside a run as in one? Only where a
-- run supplies nothing it reads: no ledger, no rule that reads one, no clock.
closedCallIn :: ModuleReads -> Expr Resolved -> Bool
closedCallIn known e =
  null [ () | r <- namesIn e, Just _ <- [Map.lookup (getUnique r) known.mrRules] ]
  && null (directReads (openGivens known) e)
  && null [ () | Lifecycle {} <- subExprs e ]

-- | What 'readBackNames' found.
data ReadBack = MkReadBack
  { rbExpr     :: Expr Resolved
    -- ^ the expression, each name the residual holds replaced by what it was bound to
  , rbStuck    :: [Resolved]
    -- ^ the names left that the replay cannot find: a local with nothing to read
    -- back, and a function the rule holds, applied; the last found first
  , rbTooBig   :: Bool
    -- ^ the read-back was stopped by its budget
  , rbReplaced :: Bool
    -- ^ a name was replaced by the expression it was bound to
  }

-- | An expression of an obligation, with the names local to the rule read back
-- (legalese/l4-ide#1193): a name the residual forced is replaced by its value,
-- and one it holds unforced by the expression it is bound to, read back in that
-- binding's own environment, to a depth of 8 and to 1000 replacements in all.
-- 'candidateParty' reads a party so, and 'workedOperands' an operand of an act.
readBackNames :: Set Unique -> Environment -> Expr Resolved -> IO ReadBack
readBackNames scope env0 e0 = do
    open <- newIORef []
    tooBig <- newIORef False
    budget <- newIORef (1000 :: Int)
    replaced <- newIORef False
    let stuck r = modifyIORef' open (r :)
        go :: Int -> Environment -> Expr Resolved -> IO (Expr Resolved)
        go depth env e = do
          e' <- Optics.transformMOf (Optics.gplate @(Expr Resolved)) (step depth env) e
          -- a name left that the replay cannot find: a function the rule holds, applied
          mapM_ stuck (openRefs scope env e')
          pure e'
        step depth env = \ case
          Var a r -> case Map.lookup (getUnique r) env of
            Nothing -> pure (Var a r)
            Just rf -> reifyRef rf >>= \ case
              Just x -> pure x
              Nothing
                | isLocal (getUnique r) ->
                    readIORef rf.pointer >>= \ case
                      -- the placeholder a recorded part holds is no party that anyone wrote
                      -- ('laterPlaceholder', legalese/l4-ide#1376)
                      Unevaluated _ e' env' | depth > 0, not (isLaterPlaceholder e') -> do
                        n <- readIORef budget
                        if n <= 0
                          then writeIORef tooBig True *> pure (Var a r)
                          else do
                            writeIORef budget (n - 1)
                            writeIORef replaced True
                            go (depth - 1) env' e'
                      _ -> stuck r *> pure (Var a r)
                | otherwise -> pure (Var a r)
          other -> pure other
        isLocal u = u.sort /= 'b' && not (Set.member u scope)
    e <- go 8 env0 e0
    MkReadBack e <$> readIORef open <*> readIORef tooBig <*> readIORef replaced

-- | The operands of an act that name a local of the rule, worked out where the
-- obligation holds them, so that @MUST pay price@, with @price@ an input the
-- contract has not looked at, is the act @pay OF 1000@ and not one that
-- "binds" a name (legalese/l4-ide#1415, which main's #1410 fixed by working the
-- operand out in the obligation's own environment).
--
-- It reads the names back as a party's are ('readBackNames') and, where what is
-- left is a closed call ('closedCallIn'), works it out ('clEval'), so the act is
-- spelled by its value and not by the sum that came to it. A call that reads a
-- ledger, a rule that reads one or the clock is left as the read-back wrote it,
-- for the run to work out.
--
-- An operand that cannot be worked out comes back with the reason, and the act
-- is refused with it at once (a value that divides by zero, a user error, an
-- evaluation stopped at a limit) instead of being replayed to fail the same way
-- at every instant tried. An operand that cannot be read back (a local with
-- nothing to read, such as a date a first act forced) comes back as far as it
-- was read, so that what 'closedAction' says is about the name that is the
-- obstacle: a function the rule holds, applied to an input, is the function's
-- doing and not the input's. The reader that works nothing out ('literalOnly')
-- reads nothing, and 'closedAction' refuses every such operand in its own words.
--
-- A constructor's operands are worked out each on its own; a name that stands
-- for the whole act (@MUST `the act`@) is worked out whole.
workedOperands :: Closed -> ModuleReads -> Set Unique -> EntityInfo -> Environment -> Expr Resolved -> IO (Expr Resolved, Maybe Text)
workedOperands closed known scope info env = go
  where
    go e = case e of
      App a r es | isConstructor info r -> do
        worked <- traverse go es
        pure (App a r (map fst worked), listToMaybe (mapMaybe snd worked))
      _ | null (openRefs scope env e) -> pure (e, Nothing)
        | otherwise -> workedOperand closed known scope env e

workedOperand :: Closed -> ModuleReads -> Set Unique -> Environment -> Expr Resolved -> IO (Expr Resolved, Maybe Text)
workedOperand closed known scope env e0 = case closed.clOperand of
  Nothing -> pure (e0, Nothing)
  Just operand -> do
    rb <- readBackNames scope env e0
    let variables = Set.fromList [ getUnique r | Var _ r <- Optics.toListOf (Optics.cosmosOf (Optics.gplate @(Expr Resolved))) e0 ]
        appliedHeads = [ r | r <- openRefs scope env e0, not (Set.member (getUnique r) variables) ]
    case () of
      _ | rb.rbTooBig -> pure (e0, Nothing)
        -- as far as it was read, where every name that is left is the obligation's own, so
        -- that 'closedAction' can say which; a name of another rule's environment is not
        -- one it can see, and the replay would meet it
        | not (null rb.rbStuck) ->
            if all (\ r -> Map.member (getUnique r) env) rb.rbStuck
              then pure (rb.rbExpr, Nothing)
              -- as written, which names the input before the function that is applied to it, where
              -- 'closedAction' would say that the act binds the input: a function the rule holds is
              -- the obstacle, whatever the input was handed
              else pure (e0, appliesLocal . getOriginal <$> listToMaybe appliedHeads)
        | not rb.rbReplaced -> pure (e0, Nothing)
        | not (closedCallIn known rb.rbExpr) -> pure (rb.rbExpr, Nothing)
        | otherwise -> operand rb.rbExpr >>= \ case
            Failed why -> pure (rb.rbExpr, Just ("the value of " <> prettyLayout e0 <> " could not be worked out; the evaluator says: " <> why))
            Open -> pure (rb.rbExpr, Nothing)
            Worked v -> do
              worked <- reifyValue reifyNF v
              pure (fromMaybe rb.rbExpr worked, Nothing)

-- | A number with no terminating decimal written as the division it is, in an act
-- that is listed: written as a number it would print through a 'Double' as another
-- number, which the contract passes over, and the act named would not be the act
-- tried. The replay works the division out to the same number.
exactNumbers :: Expr Resolved -> Expr Resolved
exactNumbers = Optics.transformOf (Optics.gplate @(Expr Resolved)) \ case
  Lit _ (NumericLit _ r) | not (writtenExactly r) ->
    DividedBy emptyAnno (Lit emptyAnno (NumericLit emptyAnno (fromInteger (numerator r)))) (Lit emptyAnno (NumericLit emptyAnno (fromInteger (denominator r))))
  e -> e

-- | A forced reference, spelled as an expression; 'Nothing' if it is not
-- forced, or not spellable.
reifyRef :: Reference -> IO (Maybe (Expr Resolved))
reifyRef rf = readIORef rf.pointer >>= \ case
  WHNF v           -> reifyValue reifyRef v
  WHNFWhen _ v _ _ -> reifyValue reifyRef v
  Unevaluated{}    -> pure Nothing

-- | A normal form, spelled as an expression.
reifyNF :: NF -> IO (Maybe (Expr Resolved))
reifyNF = \ case
  Omitted -> pure Nothing
  MkNF v  -> reifyValue reifyNF v

-- | The value shapes an event can carry: numbers, strings, constructors
-- (nullary ones as @App c []@, the machine's own spelling for a sentinel
-- party) and lists. A closure, a date or a builtin has no literal form.
reifyValue :: (a -> IO (Maybe (Expr Resolved))) -> Value a -> IO (Maybe (Expr Resolved))
reifyValue sub = \ case
  ValNumber r -> pure (Just (Lit emptyAnno (NumericLit emptyAnno r)))
  ValString s -> pure (Just (Lit emptyAnno (StringLit emptyAnno s)))
  ValNil -> pure (Just (List emptyAnno []))
  ValCons x xs -> do
    mx  <- sub x
    mxs <- sub xs
    pure do
      x'  <- mx
      xs' <- mxs
      case xs' of
        List a es -> Just (List a (x' : es))
        _         -> Nothing
  ValConstructor r args -> fmap (App emptyAnno r) . sequence <$> traverse sub args
  ValUnappliedConstructor r -> pure (Just (App emptyAnno r []))
  _ -> pure Nothing
