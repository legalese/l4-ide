{-# LANGUAGE PatternSynonyms #-}
-- | The marking: what a regulative residual says is live, read off the value
-- the evaluator returned.
--
-- It defines no second semantics: every placement here is a reading of a
-- value shape the machine has already decided on, and nothing here predicts
-- what an event would do. Predictions are "L4.Lts.WhatIf", which gets them by
-- running the evaluator.
--
-- == Provenance of the lifecycle vocabulary
--
-- * 'Created' and 'InEffect' are Symboleo's lifecycle states @Create@ and
--   @InEffect@ (Sharifi et al., RE 2020, Fig. 2), @Create@ past-participled to
--   match its siblings. 'Created' is the distinction between a norm the
--   machine has not entered and one it has discharged; a @#TRACE@'s residual
--   on this evaluator holds none (see below).
-- * 'Violated' is Anderson\/Meyer's violation atom: the machine concluded a
--   breach. Symboleo's state for the same thing is @Violation@.
-- * 'Lapsed' is this module's own coinage: an @ROR@ alternative that is
--   definitively lost while the compound is not violated. Symboleo has one
--   lifecycle per obligation instance; an alternative there is either a
--   separate obligation (simply in @Violation@) or a disjunct of one
--   obligation's consequent, and neither encoding has a state for "this
--   disjunct is lost but the obligation stands". Its @Discharge@ and
--   @Unsuccessful Termination@ are both cancellations without breach and would
--   erase the blame this carries.
--
-- == Loud and silent
--
-- The fold is total over 'Value' — a non-regulative value marks as @[]@ — so
-- its failures are silent by construction; the reader must know them:
--
-- * A residual the machine has not reduced further is read as it stands. An
--   @RAND@ or @ROR@ operand that is still an unevaluated expression is
--   'Created', not an obligation in force. Only a compound no event has
--   reached has one, as @#EVAL@ prints it: this evaluator applies both
--   operands of a compound to a @#TRACE@'s events in turn (the left over every
--   event, then the right), so a @#TRACE@'s residual never holds one, and a
--   list of a trace never shows one.
-- * The machine reduces an @ROR@ whose operands are both missed deadlines to a
--   breach, and leaves any other @ROR@ of two breaches as it is, so that an
--   @ROR@ whose alternatives all end in an explicit @BREACH@ comes back as a
--   compound of breaches. A compound that cannot be met and that the machine
--   did not reduce (an @ROR@ of breaches, or an @RAND@ with one as a part) is
--   read as that, 'UnreducedBreaches', and not as a compound the contract
--   survives: this module does not reduce it. It is read so only as the whole
--   of the residual. Inside a compound that survives, the same shape is a lost
--   alternative ('Lapsed'), and the contract stands by another.
-- * A deadline the residual still holds as written ('UnforcedDeadline') has
--   not been worked out: the machine works a @WITHIN@ out at the first event
--   an obligation looks at.
module L4.Lts.Marking
  ( -- * The marking
    NormPlacement (..)
  , markingOf
  , placementText
    -- * The pieces
  , LiveNorm (..)
  , Bearer (..)
  , Countdown (..)
  , Blame (..)
  , BlameEntry (..)
  , blameOf
  , unreducedBreaches
  , modalWord
    -- * The raw walk
  , RawObligation (..)
  , liveObligations
  , renderLive
  ) where

import Base
import qualified Base.Text as Text

import L4.Annotation (HasSrcRange (..))
import L4.Evaluate.ValueLazy
import L4.EvaluateLazy.Machine (pattern ValFulfilled)
import L4.Parser.SrcSpan (SrcRange)
import L4.Print (LayoutPrinter, prettyLayout)
import L4.Syntax
import L4.Utils.Ratio (prettyRatio)

-- | One place on the norm plane, with its lifecycle state.
data NormPlacement
  = Created
      { crSite   :: !(Maybe SrcRange)
        -- ^ where the branch is written: @rangeOf@ the unforced expression
      , crSource :: !Text
        -- ^ the branch as the residual prints it
      }
    -- ^ Symboleo's @Create@: a branch the machine has not entered, a @Left
    -- rexpr@ operand of a 'ValROp'
  | InEffect !LiveNorm
    -- ^ Symboleo's @InEffect@: a 'ValObligation' the machine is holding
    -- against the event stream
  | Violated !Blame
    -- ^ Anderson\/Meyer: a 'ValBreached' the machine concluded
  | Lapsed !Blame
    -- ^ a breached operand of a surviving @ROR@. The alternative is gone; the
    -- compound is not violated. Drawing this as a violation would be wrong
  | UnreducedBreaches ![Blame]
    -- ^ an @ROR@ every alternative of which is breached, which the evaluator
    -- returned as it stands and did not reduce to a breach. It is neither a
    -- contract that stands (no alternative is live) nor a breach the
    -- evaluator concluded, so it is reported as what it is: the breaches, in
    -- the order written
  deriving stock (Eq, Show, Generic)
  deriving anyclass NFData

-- | An obligation in force, as the residual holds it.
data LiveNorm = MkLiveNorm
  { lnSite   :: !(Maybe SrcRange)
    -- ^ @rangeOf@ the 'RAction'
  , lnBearer :: !Bearer
  , lnModal  :: !DeonticModal
  , lnAction :: !Text
    -- ^ the action pattern, pretty-printed
  , lnDue    :: !Countdown
  , lnHence  :: !Text
    -- ^ the @HENCE@ as the residual prints it
  , lnLest   :: !(Maybe Text)
  }
  deriving stock (Eq, Show, Generic)
  deriving anyclass NFData

-- | The party, as far as the machine has forced it. A @PARTY p@ obligation
-- evaluates @p@ lazily, so a norm that never met an event may still hold the
-- expression.
data Bearer
  = KnownParty !Text       -- ^ the forced value, pretty-printed
  | UnforcedParty !Text    -- ^ the expression, pretty-printed
  deriving stock (Eq, Show, Generic)
  deriving anyclass NFData

-- | The residual @WITHIN@, on the contract clock: a step counter, not dense
-- time. The machine decrements it per event scrutinised.
data Countdown
  = NoDeadline
  | UnforcedDeadline !Text
    -- ^ the @WITHIN@ duration as written, never evaluated
  | Remaining !Rational
    -- ^ what is left, relative to the last event seen
  deriving stock (Eq, Show, Generic)
  deriving anyclass NFData

-- | What a breach value blames, as the residual carries it
-- ('ReasonForBreach'). Everything is pretty-printed: the marking is a list.
data Blame = MkBlame
  { blParty    :: !(Maybe Text)
    -- ^ who breached; 'Nothing' for a bare @BREACH@
  , blAction   :: !(Maybe Text)
    -- ^ what the revealing event was (a @DeadlineMissed@ names it)
  , blStamp    :: !(Maybe Rational)
    -- ^ when; 'Nothing' for an @ExplicitBreach@, which carries no time
  , blObliged  :: !(Maybe Text)
    -- ^ the obligation missed, as @MUST …@
  , blSite     :: !(Maybe SrcRange)
    -- ^ @rangeOf@ the missed 'RAction'
  , blDeadline :: !(Maybe Rational)
  , blReason   :: !(Maybe Text)
    -- ^ the @BECAUSE@, when written; for a missed deadline, what revealed it
  , blModal    :: !(Maybe DeonticModal)
    -- ^ the modal of the obligation missed; 'Nothing' for a declared breach.
    -- A @SHANT@ is not missed but done: the breach is the act
  , blNamed    :: ![BlameEntry]
    -- ^ every failure the breach names, in order; this evaluator's breach
    -- names exactly one
  , blAnchor   :: !Int
    -- ^ which of 'blNamed' the scalars above describe
  }
  deriving stock (Eq, Show, Generic)
  deriving anyclass NFData

-- | One failed obligation a breach names, pretty-printed.
data BlameEntry = MkBlameEntry
  { beParty    :: !(Maybe Text)   -- ^ the party, if the entry names one
  , beObliged  :: !(Maybe Text)   -- ^ the obligation missed, as @MUST …@; 'Nothing' for a declared breach
  , beDeadline :: !(Maybe Rational)
  , beReason   :: !(Maybe Text)   -- ^ the @BECAUSE@, for a declared breach
  }
  deriving stock (Eq, Show, Generic)
  deriving anyclass NFData

-- | The marking of a residual: a fold, total over 'Value'.
--
-- The shapes: @FULFILLED@ marks nothing; a breach is 'Violated'; an
-- obligation is 'InEffect'; a compound is the union of its operands' markings,
-- except that an unentered operand is 'Created' and a breached operand of an
-- @ROR@ is 'Lapsed' (an @RAND@ never holds a breached operand, so the arm is
-- @ROR@-only by construction). Everything else is not regulative and marks
-- nothing. The one exception is the residual as a whole: a compound that can no
-- longer be met, which the machine did not reduce, is one 'UnreducedBreaches'
-- ('unreducedBreaches').
markingOf :: LayoutPrinter a => Value a -> [NormPlacement]
markingOf v
  -- a compound that cannot be met, which the machine did not reduce, is read
  -- as a whole, and only here: inside one that survives, the same shape is a
  -- lost alternative ('walk')
  | Just bs <- unreducedBreaches v = [UnreducedBreaches bs]
  | otherwise = walk v
  where
    walk = \ case
      ValFulfilled -> []
      ValBreached r -> [Violated (blameOf r)]
      o@ValObligation {} -> map (InEffect . renderLive) (liveObligations o)
      ValROp _ op l r -> operand op l <> operand op r
      _ -> []
    operand _ (Left rexpr) = [Created {crSite = rangeOf rexpr, crSource = prettyLayout rexpr}]
    operand ValROr (Right (ValBreached r)) = [Lapsed (blameOf r)]
    operand ValROr (Right w@ValROp {})
      | Just rs <- lostBreaches w = map (Lapsed . blameOf) rs
    operand _ (Right w) = walk w

-- | The breaches of a compound that can no longer be met, which the evaluator
-- did not reduce to one breach, in the order written; 'Nothing' for anything
-- else. A compound is lost when every alternative of an @ROR@ is lost, or when
-- any part of an @RAND@ is. A single breach is not this: it is the evaluator's
-- own conclusion, and 'markingOf' reads it as 'Violated'.
--
-- The evaluator reduces what its own arms reach: two missed deadlines, and an
-- @RAND@ with a breach for an operand. It does not reduce an @ROR@ of
-- breaches of other kinds, so an @RAND@ with such an @ROR@ for a part is not
-- reduced either. This reads those shapes and decides nothing the evaluator
-- did not: each breach listed is a value it returned.
unreducedBreaches :: LayoutPrinter a => Value a -> Maybe [Blame]
unreducedBreaches = \ case
  v@ValROp {} -> map blameOf <$> lostBreaches v
  _ -> Nothing

lostBreaches :: Value a -> Maybe [ReasonForBreach a]
lostBreaches = \ case
  ValBreached r -> Just [r]
  ValROp _ ValROr (Right l) (Right r) -> (<>) <$> lostBreaches l <*> lostBreaches r
  ValROp _ ValRAnd (Right l) (Right r) -> case (lostBreaches l, lostBreaches r) of
    (Just a, Just b)  -> Just (a <> b)
    (Just a, Nothing) -> Just a
    (Nothing, Just b) -> Just b
    (Nothing, Nothing) -> Nothing
  _ -> Nothing

-- | The 'InEffect' reading of one obligation. 'markingOf' uses it for every
-- 'ValObligation' it meets, and "L4.Lts.WhatIf" uses it on the
-- 'RawObligation' a candidate is built from, so the 'LiveNorm' a candidate
-- carries is rendered from the same value the candidate's act is — not paired
-- up with the marking afterwards.
renderLive :: LayoutPrinter a => RawObligation a -> LiveNorm
renderLive raw = MkLiveNorm
  { lnSite   = rangeOf raw.roAction
  , lnBearer = either (UnforcedParty . prettyLayout) (KnownParty . prettyLayout) raw.roParty
  , lnModal  = raw.roAction.modal
  , lnAction = prettyLayout raw.roAction.action
  , lnDue    = countdown raw.roDue
  , lnHence  = prettyLayout raw.roHence
  , lnLest   = prettyLayout <$> raw.roLest
  }
  where
    countdown = \ case
      Left Nothing         -> NoDeadline
      Left (Just d)        -> UnforcedDeadline (prettyLayout d)
      Right (ValNumber t)  -> Remaining t
      Right other          -> UnforcedDeadline (prettyLayout other)

-- | A 'ValObligation' as the residual holds it, unrendered, for a consumer
-- that needs the value and not its text — "L4.Lts.WhatIf" builds its
-- candidates from these. The walk is the same as 'markingOf''s: it yields
-- exactly the obligations that mark 'InEffect', in the same order.
data RawObligation a = MkRawObligation
  { roEnv    :: !Environment
  , roParty  :: !(Either RExpr (Value a))
  , roAction :: !(RAction Resolved)
  , roDue    :: !(Either (Maybe RExpr) (Value a))
  , roHence  :: !RExpr
  , roLest   :: !(Maybe RExpr)
  }

-- | The obligations in force, in marking order.
liveObligations :: Value a -> [RawObligation a]
liveObligations = \ case
  ValObligation env party act due hence lest ->
    [MkRawObligation {roEnv = env, roParty = party, roAction = act, roDue = due, roHence = hence, roLest = lest}]
  ValROp _ _ l r -> operand l <> operand r
  _ -> []
  where
    operand = either (const []) liveObligations

-- | What a breach names. A missed deadline names the party that owed it, the
-- obligation, its deadline, and the event that revealed the miss; a declared
-- breach names whom its @BY@ names and its @BECAUSE@, when it has them.
blameOf :: LayoutPrinter a => ReasonForBreach a -> Blame
blameOf = \ case
  DeadlineMissed evParty evAction stamp party act deadline -> MkBlame
    { blParty    = Just (prettyLayout party)
    , blAction   = Just (prettyLayout evAction)
    , blStamp    = Just stamp
    , blObliged  = Just (prettyLayout act)
    , blSite     = rangeOf act
    , blDeadline = Just deadline
    , blReason   = Just ("revealed by " <> prettyLayout evParty <> " doing " <> prettyLayout evAction)
    , blModal    = Just act.modal
    , blNamed    = [MkBlameEntry
        { beParty = Just (prettyLayout party), beObliged = Just (prettyLayout act)
        , beDeadline = Just deadline, beReason = Nothing }]
    , blAnchor   = 0
    }
  ExplicitBreach mParty mReason -> MkBlame
    { blParty    = prettyLayout <$> mParty
    , blAction   = Nothing
    , blStamp    = Nothing
    , blObliged  = Nothing
    , blSite     = Nothing
    , blDeadline = Nothing
    , blReason   = prettyLayout <$> mReason
    , blModal    = Nothing
    , blNamed    = [MkBlameEntry
        { beParty = prettyLayout <$> mParty, beObliged = Nothing
        , beDeadline = Nothing, beReason = prettyLayout <$> mReason }]
    , blAnchor   = 0
    }

-- | One line per place.
placementText :: NormPlacement -> Text
placementText = \ case
  Created {crSource} -> "created, not entered: " <> crSource
  InEffect n -> Text.unwords $
    [ "in effect:", bearerText n.lnBearer, modalWord n.lnModal, n.lnAction ]
    <> dueText n.lnDue
  Violated b -> "violated: " <> blameText b
  Lapsed b -> "lapsed (alternative lost, compound stands): " <> blameText b
  UnreducedBreaches bs -> "every alternative breached, the evaluator has not reduced them: " <> Text.intercalate "; " (map blameText bs)
  where
    bearerText = \ case
      KnownParty t    -> t
      UnforcedParty t -> t
    dueText = \ case
      NoDeadline         -> []
      UnforcedDeadline t -> ["WITHIN", t]
      Remaining r        -> ["WITHIN", prettyRatio r]
    blameText b = Text.unwords $ catMaybes
      [ b.blParty
      , ("missed " <>) <$> b.blObliged
      , (\ d -> "due " <> prettyRatio d) <$> b.blDeadline
      , (\ t -> "at " <> prettyRatio t) <$> b.blStamp
      , ("because " <>) <$> b.blReason
      ]

-- | A modal as the source spells it (@SHANT@ for @MUST NOT@).
modalWord :: DeonticModal -> Text
modalWord = \ case
  DMust    -> "MUST"
  DMay     -> "MAY"
  DMustNot -> "SHANT"
  DDo      -> "DO"
