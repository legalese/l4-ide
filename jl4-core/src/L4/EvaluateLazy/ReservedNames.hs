-- | The names under which the machine keeps what a duty carries with it: when it
-- began, the instants of the one it follows, whose act led to it. They are bound in
-- its environment and live in no name table, so no program can spell, shadow or
-- capture one. What each is for is said at its definition; how a hand-off binds
-- them is said in "L4.EvaluateLazy.Machine".
module L4.EvaluateLazy.ReservedNames where

import Base

import L4.Syntax

-- | The three uniques. Sort @l@ is used nowhere else (@b@ builtins, @c@
-- checker, @d@ discharge, @e@ evaluator, @s@ the barrier's sentinels).
lifecycleScopeUnique, lifecycleOutlastsGroupUnique, lifecycleJoinUnique, lifecycleDeadlineUnique, lifecycleArmingUnique, lifecycleOriginUnique, lifecycleInstantUnique, lifecycleClockUnique, lifecycleArmedUnique, lifecycleResumedUnique, lifecyclePausedUnique, lifecycleHandedUnique, lifecycleFixedDueUnique, lifecycleFixedOpenUnique, lifecycleGroupWithinUnique, lifecycleGroupFromUnique, lifecycleGroupDeadlineUnique, lifecycleActorUnique :: Unique
lifecycleJoinUnique     = MkUnique 'l' 1 lifecycleUri
lifecycleDeadlineUnique = MkUnique 'l' 2 lifecycleUri
lifecycleArmingUnique   = MkUnique 'l' 3 lifecycleUri
-- | NORM-LOG-SPEC N8: the norm log writer's parent link, bound beside the
-- anchors so that it travels exactly as they do ('bindLifecycle',
-- 'rebindLifecycle', 'operandHandoff'). Not an anchor: no program can read it.
lifecycleOriginUnique   = MkUnique 'l' 4 lifecycleUri
-- | NORM-LOG-SPEC N4 (P2): @THE TIME OF THE ACTION@, bound for the evaluation of a
-- @PROVIDED@ guard only ('instantCarrier'), to the stamp of the event the
-- guard is matched against. Not a hand-off position: 'bindLifecycle' neither
-- sets nor deletes it, because a guard is not an obligation's continuation.
lifecycleInstantUnique  = MkUnique 'l' 5 lifecycleUri
-- | Time Units U4: a residual's own clock, bound when its event stream runs
-- out (@Contract1@ at 'ValNil'), and read by the printer: the display copy of
-- a dated trace ('L4.EvaluateLazy.datedDisplayResidual') and, since
-- legalese/l4-ide#1135, the clock line of a number trace
-- ('L4.EvaluateLazy.numberTraceClock'); and by the machine when the
-- obligation is applied to more events, whose deadline counts from it
-- ('ResumeDuty'). Not an anchor: no program can read it.
lifecycleClockUnique    = MkUnique 'l' 6 lifecycleUri
-- | The same clock, once the obligation has been handed off to as another
-- rule's continuation ('rearmed'): its own clock starts there, so this one only
-- says when the call that left it ended ('ResumeHeld').
lifecyclePausedUnique   = MkUnique 'l' 9 lifecycleUri
-- | Bound in the environment of a compound that was handed off to as the next
-- step of a contract ('rebindLifecycle'), and read by 'operandHandoff'. What it
-- is bound to means nothing.
lifecycleHandedUnique   = MkUnique 'l' 10 lifecycleUri
-- | The edges of a waiting obligation's window that are dates ('Fixed').
lifecycleFixedDueUnique  = MkUnique 'l' 11 lifecycleUri
lifecycleFixedOpenUnique = MkUnique 'l' 12 lifecycleUri
-- | What a member of an @EVERY … ONCE ALL HAVE@ carries of its group, for the
-- readers of a residual, which does not print the join line: the duration of the
-- @ONCE@ line's @WITHIN@ and the instant it counts from, if one is written, both
-- as they were written; and, once an event has come, what THE DEADLINE names so
-- far in what follows the join, if that mentions it ('dueInGroup').
lifecycleGroupWithinUnique   = MkUnique 'l' 13 lifecycleUri
lifecycleGroupFromUnique     = MkUnique 'l' 14 lifecycleUri
lifecycleGroupDeadlineUnique = MkUnique 'l' 15 lifecycleUri
-- | Bound in what is shown of a prohibition in such a group whose own window ends
-- after the group's deadline ('dueInGroup'). It is shown as due by the group's
-- deadline either way, and only one that is over by then is kept.
lifecycleOutlastsGroupUnique = MkUnique 'l' 17 lifecycleUri
-- | When an obligation still waiting at the end of its events was armed, and,
-- with the step log on, the activation that log gave it ('leaveResidual').
-- Read, and taken out again, when the obligation is applied to more events.
-- Apart from 'lifecycleArmingUnique', which under a @HENCE@ or @LEST@ is when
-- the obligation this one continues was entered. Not anchors: no program can
-- read them.
lifecycleArmedUnique    = MkUnique 'l' 7 lifecycleUri
lifecycleResumedUnique  = MkUnique 'l' 8 lifecycleUri
-- | The party who was acting when a waiting obligation was armed: the one whose
-- act, or whose missed deadline, led to it, and whose ledger a bare @RECALL@ in
-- it reads. Not there if nobody was ('leaveResidual', 'actingAs').
lifecycleActorUnique    = MkUnique 'l' 16 lifecycleUri

-- | Bound in the environment of a compound that stood open when its events ran out
-- ('leftOpen'), to the mark by which 'startCompound' knows it again. Not there
-- once it is the next step of another contract, where it begins anew.
lifecycleScopeUnique    = MkUnique 'l' 19 lifecycleUri

-- | The contract that @EVALTRACE@ was given, in its own body ('evalContractVal'),
-- so that a run is known for one whatever name @EVALTRACE@ was called by
-- ('enterInnerRun').
ranContractUnique :: Unique
ranContractUnique = MkUnique 'l' 18 lifecycleUri

-- | 'Standing', in the environment of a duty. The endings are
-- numbered, and each mark is a name of its own: 'm' for an ending round the duty,
-- 'o' for one in whose part it is owed for a failure (bound to the party who
-- failed), 'i' for the number of the compound the environment is of.
lifecycleEndedUnique :: Unique
lifecycleEndedUnique   = MkUnique 'l' 21 lifecycleUri

-- | On what is kept of a part that has ended, until it is armed again for the
-- events after that: it is the same norm in the log, and is not armed anew there.
lifecycleKeptUnique :: Unique
lifecycleKeptUnique    = MkUnique 'l' 22 lifecycleUri

endingUnique :: Char -> Int -> Unique
endingUnique kind n = MkUnique kind n lifecycleUri

lifecycleUri :: NormalizedUri
lifecycleUri = toNormalizedUri (Uri "jl4:lifecycle")
