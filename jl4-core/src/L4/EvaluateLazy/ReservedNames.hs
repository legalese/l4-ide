-- | The names under which the machine keeps what a duty carries with it: when it
-- began, the instants of the one it follows, whose act led to it. They are bound in
-- its environment and live in no name table, so no program can spell, shadow or
-- capture one. What each is for is said at its definition; how a hand-off binds
-- them is said in "L4.EvaluateLazy.Machine".
module L4.EvaluateLazy.ReservedNames
  ( Reserved (..)
  , reserved
  , lifecycleJoinUnique
  , lifecycleDeadlineUnique
  , lifecycleArmingUnique
  , lifecycleOriginUnique
  , lifecycleInstantUnique
  , lifecycleClockUnique
  , lifecyclePausedUnique
  , lifecycleHandedUnique
  , lifecycleFixedDueUnique
  , lifecycleFixedOpenUnique
  , lifecycleGroupWithinUnique
  , lifecycleGroupFromUnique
  , lifecycleGroupDeadlineUnique
  , lifecycleOutlastsGroupUnique
  , lifecycleArmedUnique
  , lifecycleResumedUnique
  , lifecycleActorUnique
  , lifecycleScopeUnique
  , ranContractUnique
  , lifecycleEndedUnique
  , lifecycleKeptUnique
  , endingUnique
  ) where

import Base

import L4.Syntax

-- | Every one of these names, one constructor each. Each is made by 'reserved', which
-- has a case for each, so a new name needs a constructor here; a function over them
-- that is written without a catch-all then does not compile until it says what it does
-- with the new one.
--
-- The marks of an ending ('endingUnique') are numbered as the contract runs, so they
-- are not in this list. A new kind of them is not noticed by the compiler.
data Reserved
  = ReservedJoin
  | ReservedDeadline
  | ReservedArming
  | ReservedOrigin
  | ReservedInstant
  | ReservedClock
  | ReservedArmed
  | ReservedResumed
  | ReservedPaused
  | ReservedHanded
  | ReservedFixedDue
  | ReservedFixedOpen
  | ReservedGroupWithin
  | ReservedGroupFrom
  | ReservedGroupDeadline
  | ReservedActor
  | ReservedOutlastsGroup
  | ReservedRanContract
  | ReservedScope
  | ReservedEnded
  | ReservedKept
  deriving stock (Eq, Ord, Show, Enum, Bounded)

reserved :: Reserved -> Unique
reserved = \ case
  ReservedJoin          -> l 1
  ReservedDeadline      -> l 2
  ReservedArming        -> l 3
  ReservedOrigin        -> l 4
  ReservedInstant       -> l 5
  ReservedClock         -> l 6
  ReservedArmed         -> l 7
  ReservedResumed       -> l 8
  ReservedPaused        -> l 9
  ReservedHanded        -> l 10
  ReservedFixedDue      -> l 11
  ReservedFixedOpen     -> l 12
  ReservedGroupWithin   -> l 13
  ReservedGroupFrom     -> l 14
  ReservedGroupDeadline -> l 15
  ReservedActor         -> l 16
  ReservedOutlastsGroup -> l 17
  ReservedRanContract   -> l 18
  ReservedScope         -> l 19
  ReservedEnded         -> l 21
  ReservedKept          -> l 22
  where l n = MkUnique 'l' n lifecycleUri

-- | The first three are what THE JOIN, THE DEADLINE and THE ARMING read. Sort @l@ is
-- used nowhere else (@b@ builtins, @c@ checker, @d@ discharge, @e@ evaluator, @s@ the
-- barrier's sentinels).
lifecycleScopeUnique, lifecycleOutlastsGroupUnique, lifecycleJoinUnique, lifecycleDeadlineUnique, lifecycleArmingUnique, lifecycleOriginUnique, lifecycleInstantUnique, lifecycleClockUnique, lifecycleArmedUnique, lifecycleResumedUnique, lifecyclePausedUnique, lifecycleHandedUnique, lifecycleFixedDueUnique, lifecycleFixedOpenUnique, lifecycleGroupWithinUnique, lifecycleGroupFromUnique, lifecycleGroupDeadlineUnique, lifecycleActorUnique :: Unique
lifecycleJoinUnique     = reserved ReservedJoin
lifecycleDeadlineUnique = reserved ReservedDeadline
lifecycleArmingUnique   = reserved ReservedArming
-- | NORM-LOG-SPEC N8: the norm log writer's parent link, bound beside the
-- anchors so that it travels exactly as they do ('bindLifecycle',
-- 'rebindLifecycle', 'operandHandoff'). Not an anchor: no program can read it.
lifecycleOriginUnique   = reserved ReservedOrigin
-- | NORM-LOG-SPEC N4 (P2): @THE TIME OF THE ACTION@, bound for the evaluation of a
-- @PROVIDED@ guard only ('instantCarrier'), to the stamp of the event the
-- guard is matched against. Not a hand-off position: 'bindLifecycle' neither
-- sets nor deletes it, because a guard is not an obligation's continuation.
lifecycleInstantUnique  = reserved ReservedInstant
-- | Time Units U4: a residual's own clock, bound when its event stream runs
-- out (@Contract1@ at 'ValNil'), and read by the printer: the display copy of
-- a dated trace ('L4.EvaluateLazy.datedDisplayResidual') and, since
-- legalese/l4-ide#1135, the clock line of a number trace
-- ('L4.EvaluateLazy.numberTraceClock'); and by the machine when the
-- obligation is applied to more events, whose deadline counts from it
-- ('ResumeDuty'). Not an anchor: no program can read it.
lifecycleClockUnique    = reserved ReservedClock
-- | The same clock, once the obligation has been handed off to as another
-- rule's continuation ('rearmed'): its own clock starts there, so this one only
-- says when the call that left it ended ('ResumeHeld').
lifecyclePausedUnique   = reserved ReservedPaused
-- | Bound in the environment of a compound that was handed off to as the next
-- step of a contract ('rebindLifecycle'), and read by 'operandHandoff'. What it
-- is bound to means nothing.
lifecycleHandedUnique   = reserved ReservedHanded
-- | The edges of a waiting obligation's window that are dates ('Fixed').
lifecycleFixedDueUnique  = reserved ReservedFixedDue
lifecycleFixedOpenUnique = reserved ReservedFixedOpen
-- | What a member of an @EVERY … ONCE ALL HAVE@ carries of its group, for the
-- readers of a residual, which does not print the join line: the duration of the
-- @ONCE@ line's @WITHIN@ and the instant it counts from, if one is written, both
-- as they were written; and, once an event has come, what THE DEADLINE names so
-- far in what follows the join, if that mentions it ('dueInGroup').
lifecycleGroupWithinUnique   = reserved ReservedGroupWithin
lifecycleGroupFromUnique     = reserved ReservedGroupFrom
lifecycleGroupDeadlineUnique = reserved ReservedGroupDeadline
-- | Bound in what is shown of a prohibition in such a group whose own window ends
-- after the group's deadline ('dueInGroup'). It is shown as due by the group's
-- deadline either way, and only one that is over by then is kept.
lifecycleOutlastsGroupUnique = reserved ReservedOutlastsGroup
-- | When an obligation still waiting at the end of its events was armed, and,
-- with the step log on, the activation that log gave it ('leaveResidual').
-- Read, and taken out again, when the obligation is applied to more events.
-- Apart from 'lifecycleArmingUnique', which under a @HENCE@ or @LEST@ is when
-- the obligation this one continues was entered. Not anchors: no program can
-- read them.
lifecycleArmedUnique    = reserved ReservedArmed
lifecycleResumedUnique  = reserved ReservedResumed
-- | The party who was acting when a waiting obligation was armed: the one whose
-- act, or whose missed deadline, led to it, and whose ledger a bare @RECALL@ in
-- it reads. Not there if nobody was ('leaveResidual', 'actingAs').
lifecycleActorUnique    = reserved ReservedActor

-- | Bound in the environment of a compound that stood open when its events ran out
-- ('leftOpen'), to the mark by which 'startCompound' knows it again. Not there
-- once it is the next step of another contract, where it begins anew.
lifecycleScopeUnique    = reserved ReservedScope

-- | The contract that @EVALTRACE@ was given, in its own body ('evalContractVal'),
-- so that a run is known for one whatever name @EVALTRACE@ was called by
-- ('enterInnerRun').
ranContractUnique :: Unique
ranContractUnique = reserved ReservedRanContract

-- | 'Standing', in the environment of a duty. The endings are
-- numbered, and each mark is a name of its own: 'm' for an ending round the duty,
-- 'o' for one in whose part it is owed for a failure (bound to the party who
-- failed), 'i' for the number of the compound the environment is of.
lifecycleEndedUnique :: Unique
lifecycleEndedUnique   = reserved ReservedEnded

-- | On what is kept of a part that has ended, until it is armed again for the
-- events after that: it is the same norm in the log, and is not armed anew there.
lifecycleKeptUnique :: Unique
lifecycleKeptUnique    = reserved ReservedKept

-- | The mark of an ending, by its kind and its number. The kinds are @m@, @o@ and @i@
-- ('lifecycleEndedUnique' says what they are); @l@ is not one, that is the sort of the
-- names above.
endingUnique :: Char -> Int -> Unique
endingUnique kind n = MkUnique kind n lifecycleUri

lifecycleUri :: NormalizedUri
lifecycleUri = toNormalizedUri (Uri "jl4:lifecycle")
