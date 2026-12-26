module L4.Evaluate.ValueLazy where

import Base
import Control.Concurrent (ThreadId)
import Data.Time (Day, UTCTime)
import Data.Time.LocalTime (TimeOfDay)
import L4.Syntax
import L4.Evaluate.Operators (BinOp)

-- | Public addresses. These must be globally unique, therefore
-- we for now include the URI.
--
data Address = MkAddress !NormalizedUri !Int
  deriving stock (Eq, Generic, Ord, Show)
  deriving anyclass NFData

-- | A reference pairs a public address with a pointer to a thunk.
--
data Reference =
  MkReference
    { address :: !Address
    , pointer :: !(IORef Thunk)
    }
  deriving stock Generic
  deriving anyclass NFData

instance Show Reference where
  show reference = show reference.address

data Thunk =
    Unevaluated !(Set ThreadId) (Expr Resolved) !Environment
  | WHNF WHNF
  deriving stock Show

type Environment = Map Unique Reference

type WHNF = Value Reference

data NF = MkNF (Value NF) | Omitted
  deriving stock (Generic, Show)
  deriving anyclass NFData

data Value a =
    ValNumber Rational
  | ValString Text
  | ValDate Day
  | ValTime !TimeOfDay                 -- ^ Wall-clock time (local, no date/tz)
  | ValDateTime !UTCTime !Text         -- ^ UTC instant + IANA timezone name
  | ValNil
  | ValCons a a
  | ValClosure (GivenSig Resolved) (Expr Resolved) Environment
  | ValObligation Environment (Either RExpr (Value a)) (RAction Resolved) (Either (Maybe RExpr) (Value a)) RExpr (Maybe RExpr)
  | ValROp Environment RBinOp (Either RExpr (Value a)) (Either RExpr (Value a))
  | ValNullaryBuiltinFun NullaryBuiltinFun
  | ValUnaryBuiltinFun UnaryBuiltinFun
  | ValBinaryBuiltinFun BinOp
  | ValTernaryBuiltinFun TernaryBuiltinFun
  | ValPartialTernary TernaryBuiltinFun a             -- Ternary with 1 arg applied
  | ValPartialTernary2 TernaryBuiltinFun a a          -- Ternary with 2 args applied
  | ValUnappliedConstructor Resolved
  | ValConstructor Resolved [a]
  | ValAssumed Resolved
  | ValEnvironment Environment
  | ValBreached (ReasonForBreach a)
  deriving stock (Show, Functor, Foldable, Traversable)

data RBinOp = ValROr | ValRAnd
  deriving stock Show

instance NFData RBinOp where
  rnf ValROr = ()
  rnf ValRAnd = ()

-- | When a failure took effect, and when it came to light.
--
-- The two differ whenever a miss comes to light late: a deadline of 5 that an
-- event at 10 reveals took effect at 5 and came to light at 10. A compound
-- breach is dated by when its operands' failures took effect, never by when
-- they came to light ('datingOperand').
data Timing = Timing
  { effective :: Rational
    -- ^ for a declared breach, the clock of the hand-off that reached it
  , observed  :: Rational
    -- ^ the stamp of the event on which the machine saw the failure; for a
    -- declared breach with no such event, its hand-off clock
  }
  deriving stock (Generic, Show)
  deriving anyclass NFData

-- | Why a contract is in breach. A breach names one failure.
--
-- A missed deadline names the event that revealed it (its party, action and
-- stamp), the party that owed the action, the action, and the deadline; and it
-- carries the instant it took effect. A declared breach names whom @BREACH BY@
-- named, if anyone, and its @BECAUSE@, if any, and carries its 'Timing' once
-- a run has reached it, which is when it is applied to the clock and events of
-- the hand-off that led to it; one evaluated outside any run, or whose hand-off
-- clock was not a number, has none.
data ReasonForBreach a
  = DeadlineMissed a a Rational a (RAction Resolved) Rational Rational
    -- ^ revealing event's party, action and stamp (when the miss came to
    -- light); the party that owed the action, the action, and the deadline
    -- missed (a violated prohibition's own stamp); and when it took effect:
    -- the deadline, floored at the obligation's entry (one entered after its
    -- deadline fails when it is entered, whatever events come first), and a
    -- violating act's stamp
  | ExplicitBreach (Maybe a) (Maybe a) (Maybe Timing)
    -- ^ optional party, optional reason, and its timing once a run has given
    -- it one
  deriving stock (Generic, Show, Functor, Foldable, Traversable)
  deriving anyclass NFData

-- | When the breach took effect, if it has an instant.
breachEffective :: ReasonForBreach a -> Maybe Rational
breachEffective = \ case
  DeadlineMissed _ _ _ _ _ _ effective -> Just effective
  ExplicitBreach _ _ mt                -> (.effective) <$> mt

-- | When the breach came to light, if it has an instant: the stamp of the
-- event that revealed it.
breachObserved :: ReasonForBreach a -> Maybe Rational
breachObserved = \ case
  DeadlineMissed _ _ stamp _ _ _ _ -> Just stamp
  ExplicitBreach _ _ mt            -> (.observed) <$> mt

-- | Is this a declared breach that no run has given an instant yet?
isUntimed :: ReasonForBreach a -> Bool
isUntimed = \ case
  ExplicitBreach _ _ Nothing -> True
  _                          -> False

-- | A declared breach's timing, where it has none. A timing already given is
-- kept, so the instant a breach was first reached is not overwritten by an
-- enclosing hand-off.
stampDeclared :: Timing -> ReasonForBreach a -> ReasonForBreach a
stampDeclared t = \ case
  ExplicitBreach mp mr Nothing -> ExplicitBreach mp mr (Just t)
  reason                       -> reason

-- | The operands of a compound.
data Operand = LeftOperand | RightOperand
  deriving stock (Eq, Show)

-- | Which operand's breach a @RAND@ or @ROR@ is, once both operands are
-- breached, and whether the two took effect at the same instant.
--
-- A @RAND@ is lost at the EARLIER of its operands' effective instants, because
-- the first failure already loses the conjunction. An @ROR@ is lost at the
-- LATER, because that is when its last alternative missed its chance. The
-- compound's breach is the breach of the operand that fixes that instant, so
-- it names one failure and is dated by it. When the two took effect together,
-- the one that came to light first is named (the failure shown first), and if
-- they came to light together too, the left operand's, for a @RAND@ and for an
-- @ROR@. For an @ROR@ the left operand follows Meng's ruling S4 of 2026-12-16,
-- recorded on @unstable@ in @specs/todo/NORM-LOG-SPEC.md@ section 6.1,
-- condition (2): "sides whose failures took effect at the same instant are all
-- named, left first"; this names one failure, so it names the first of them
-- (@specs/as-built/eval-breach.md@, "When a compound breach happened").
--
-- A declared breach whose hand-off clock was not a number has no instant. It
-- comes before every instant, and ties only with another that has none; as if
-- it were in effect from the start, as a @BREACH@ at the top of a run is.
--
-- The instants are totally ordered, and so are the pairs of an effective and an
-- observed instant, so a @RAND@ takes the operand that took effect earliest, an
-- @ROR@ the one that took effect latest, the one shown first of those that took
-- effect together, and the leftmost of those, and a chain of one operator gives
-- the same breach however it is bracketed:
-- @(a OP b) OP c@ and @a OP (b OP c)@ are the same operand. @BreachClocksSpec@
-- checks it over both bracketings of three operands, ties included, through
-- @l4@'s evaluator and with the instants given directly.
datingOperand :: RBinOp -> ReasonForBreach a -> ReasonForBreach a -> (Operand, Bool)
datingOperand op l r = case compare (breachEffective l) (breachEffective r) of
  LT -> (whenLeftIsEarlier, False)
  GT -> (whenLeftIsLater, False)
  EQ -> case compare (breachObserved l) (breachObserved r) of
    LT -> (LeftOperand, True)
    GT -> (RightOperand, True)
    EQ -> (LeftOperand, True)
  where
    whenLeftIsEarlier = case op of ValRAnd -> LeftOperand;  ValROr -> RightOperand
    whenLeftIsLater   = case op of ValRAnd -> RightOperand; ValROr -> LeftOperand

-- | The breach of a compound whose operands are both breached
-- ('datingOperand').
combineBreach :: RBinOp -> ReasonForBreach a -> ReasonForBreach a -> ReasonForBreach a
combineBreach op l r = case fst (datingOperand op l r) of
  LeftOperand  -> l
  RightOperand -> r

data NullaryBuiltinFun
  = NullaryTodaySerial
  | NullaryNowSerial
  | NullaryTimezone          -- ^ Returns document IANA timezone name from TemporalContext
  | NullaryCurrentTime       -- ^ Returns current local TIME (requires TIMEZONE IS)
  deriving stock (Show)

data UnaryBuiltinFun
  = UnaryIsInteger
  | UnaryRound
  | UnaryCeiling
  | UnaryFloor
  | UnaryPercent
  | UnarySqrt            -- NUMBER → NUMBER (square root)
  | UnaryLn              -- NUMBER → NUMBER (natural log, positive domain)
  | UnaryLog10           -- NUMBER → NUMBER (base-10 log, positive domain)
  | UnarySin             -- NUMBER → NUMBER (sine)
  | UnaryCos             -- NUMBER → NUMBER (cosine)
  | UnaryTan             -- NUMBER → NUMBER (tangent)
  | UnaryAsin            -- NUMBER → NUMBER (arcsine, [-1,1] domain)
  | UnaryAcos            -- NUMBER → NUMBER (arccosine, [-1,1] domain)
  | UnaryAtan            -- NUMBER → NUMBER (arctangent)
  -- String unary functions
  | UnaryStringLength    -- STRING → NUMBER
  | UnaryToUpper         -- STRING → STRING
  | UnaryToLower         -- STRING → STRING
  | UnaryTrim            -- STRING → STRING
  -- IO/JSON functions from main
  | UnaryFetch
  | UnaryEnv
  | UnaryJsonEncode
  | UnaryJsonDecode
  | UnaryDateValue
  | UnaryDateSerial
  | UnaryDateFromSerial
  | UnaryDateDay
  | UnaryDateMonth
  | UnaryDateYear
  | UnaryTimeValue
  | UnaryToString        -- α → STRING (runtime-restricted to supported types)
  | UnaryToNumber        -- STRING → MAYBE NUMBER
  | UnaryToDate          -- STRING → MAYBE DATE (uses runtime type info)
  -- TIME builtins
  | UnaryTimeHour         -- TIME → NUMBER
  | UnaryTimeMinute       -- TIME → NUMBER
  | UnaryTimeSecond       -- TIME → NUMBER
  | UnaryTimeToSerial     -- TIME → NUMBER (fraction of day)
  | UnaryTimeFromSerial   -- NUMBER → TIME
  | UnaryToTime           -- STRING → TIME (parse "HH:MM:SS")
  -- DATETIME builtins
  | UnaryDatetimeDate     -- DATETIME → DATE (local date via stored tz)
  | UnaryDatetimeTime     -- DATETIME → TIME (local time via stored tz)
  | UnaryDatetimeSerial   -- DATETIME → NUMBER (UTC-based serial)
  | UnaryDatetimeTzName   -- DATETIME → STRING (IANA timezone name)
  | UnaryToDatetime       -- STRING → DATETIME (parse ISO-8601)
  deriving stock (Show)

-- | Does the machine read the type the checker gave a call of this function?
-- A call is passed that type ('L4.EvaluateLazy.Machine.forwardExpr') and the
-- machine reads it in 'L4.EvaluateLazy.Machine.runBuiltin' for the functions
-- below that answer 'True'. 'UnaryJsonDecode' decodes by it. 'UnaryToDate'
-- reads it and gives the same date whatever it is, so its 'True' cannot be
-- told from 'False' by any program. The key an expression is
-- given to tell applications apart ('L4.EvaluateLazy.Machine.referenceKey')
-- holds the type of a call of those and no other. There is no catch-all
-- here, so that a function added to 'UnaryBuiltinFun' cannot be left out of
-- the key unseen: whoever adds one has to say.
unaryReadsExpectedType :: UnaryBuiltinFun -> Bool
unaryReadsExpectedType = \ case
  UnaryJsonDecode -> True
  UnaryToDate -> True
  UnaryIsInteger -> False
  UnaryRound -> False
  UnaryCeiling -> False
  UnaryFloor -> False
  UnaryPercent -> False
  UnarySqrt -> False
  UnaryLn -> False
  UnaryLog10 -> False
  UnarySin -> False
  UnaryCos -> False
  UnaryTan -> False
  UnaryAsin -> False
  UnaryAcos -> False
  UnaryAtan -> False
  UnaryStringLength -> False
  UnaryToUpper -> False
  UnaryToLower -> False
  UnaryTrim -> False
  UnaryFetch -> False
  UnaryEnv -> False
  UnaryJsonEncode -> False
  UnaryDateValue -> False
  UnaryDateSerial -> False
  UnaryDateFromSerial -> False
  UnaryDateDay -> False
  UnaryDateMonth -> False
  UnaryDateYear -> False
  UnaryTimeValue -> False
  UnaryToString -> False
  UnaryToNumber -> False
  UnaryTimeHour -> False
  UnaryTimeMinute -> False
  UnaryTimeSecond -> False
  UnaryTimeToSerial -> False
  UnaryTimeFromSerial -> False
  UnaryToTime -> False
  UnaryDatetimeDate -> False
  UnaryDatetimeTime -> False
  UnaryDatetimeSerial -> False
  UnaryDatetimeTzName -> False
  UnaryToDatetime -> False

data TernaryBuiltinFun
  = TernarySubstring     -- STRING → NUMBER → NUMBER → STRING
  | TernaryReplace       -- STRING → STRING → STRING → STRING
  | TernaryPost          -- from main
  | TernaryDateFromDMY   -- NUMBER → NUMBER → NUMBER → DATE
  -- TIME/DATETIME constructors
  | TernaryTimeFromHMS      -- NUMBER → NUMBER → NUMBER → TIME
  | TernaryDatetimeFromDTZ  -- DATE → TIME → STRING → DATETIME
  deriving stock (Show)

-- | This is a non-standard instance because environments can be recursive, hence we must
-- not actually force the environments ...
instance NFData a => NFData (Value a) where
  rnf :: Value a -> ()
  rnf (ValNumber i)               = rnf i
  rnf (ValDate d)                 = rnf d
  rnf (ValTime t)                 = rnf t
  rnf (ValDateTime u tz)          = rnf u `seq` rnf tz
  rnf (ValROp env op a b)     = env `seq` op `deepseq` a `deepseq` b `deepseq` ()
  rnf (ValString t)               = rnf t
  rnf ValNil                      = ()
  rnf (ValCons r1 r2)             = rnf r1 `seq` rnf r2
  rnf (ValClosure given expr env) = env `seq` rnf given `seq` rnf expr
  rnf (ValNullaryBuiltinFun r)    = rnf r
  rnf (ValUnaryBuiltinFun r)      = rnf r
  rnf (ValBinaryBuiltinFun r)     = rnf r
  rnf (ValTernaryBuiltinFun r)    = rnf r
  rnf (ValPartialTernary r a)     = rnf r `seq` rnf a
  rnf (ValPartialTernary2 r a b)  = rnf r `seq` rnf a `seq` rnf b
  rnf (ValUnappliedConstructor r) = rnf r
  rnf (ValConstructor r vs)       = rnf r `seq` rnf vs
  rnf (ValAssumed r)              = rnf r
  rnf (ValEnvironment env)        = env `seq` ()
  rnf (ValBreached ev)            = rnf ev `seq` ()
  rnf (ValObligation env p a t f l) = env `seq` p `deepseq` a `deepseq` t `deepseq` f `deepseq` l `deepseq` ()

type MaybeEvaluated = MaybeEvaluated' RExpr

type MaybeEvaluated' a = Either a WHNF

type RExpr = Expr Resolved

instance NFData NullaryBuiltinFun where
  rnf :: NullaryBuiltinFun -> ()
  rnf NullaryTodaySerial = ()
  rnf NullaryNowSerial = ()
  rnf NullaryTimezone = ()
  rnf NullaryCurrentTime = ()

instance NFData UnaryBuiltinFun where
  rnf :: UnaryBuiltinFun -> ()
  rnf UnaryIsInteger = ()
  rnf UnaryRound = ()
  rnf UnaryCeiling = ()
  rnf UnaryFloor = ()
  rnf UnaryPercent = ()
  rnf UnarySqrt = ()
  rnf UnaryLn = ()
  rnf UnaryLog10 = ()
  rnf UnarySin = ()
  rnf UnaryCos = ()
  rnf UnaryTan = ()
  rnf UnaryAsin = ()
  rnf UnaryAcos = ()
  rnf UnaryAtan = ()
  rnf UnaryStringLength = ()
  rnf UnaryToUpper = ()
  rnf UnaryToLower = ()
  rnf UnaryTrim = ()
  rnf UnaryToString = ()
  rnf UnaryToNumber = ()
  rnf UnaryToDate = ()
  rnf UnaryFetch = ()
  rnf UnaryEnv = ()
  rnf UnaryJsonEncode = ()
  rnf UnaryJsonDecode = ()
  rnf UnaryDateValue = ()
  rnf UnaryDateSerial = ()
  rnf UnaryDateFromSerial = ()
  rnf UnaryDateDay = ()
  rnf UnaryDateMonth = ()
  rnf UnaryDateYear = ()
  rnf UnaryTimeValue = ()
  rnf UnaryTimeHour = ()
  rnf UnaryTimeMinute = ()
  rnf UnaryTimeSecond = ()
  rnf UnaryTimeToSerial = ()
  rnf UnaryTimeFromSerial = ()
  rnf UnaryToTime = ()
  rnf UnaryDatetimeDate = ()
  rnf UnaryDatetimeTime = ()
  rnf UnaryDatetimeSerial = ()
  rnf UnaryDatetimeTzName = ()
  rnf UnaryToDatetime = ()

instance NFData TernaryBuiltinFun where
  rnf :: TernaryBuiltinFun -> ()
  rnf TernarySubstring = ()
  rnf TernaryReplace = ()
  rnf TernaryPost = ()
  -- new temporals
  rnf TernaryDateFromDMY = ()
  rnf TernaryTimeFromHMS = ()
  rnf TernaryDatetimeFromDTZ = ()

-- | Get the constructor name as Text from a Resolved name.
--
-- It stays here, beside the values it names, and not with the JSON instances
-- that also use it: code outside this package imports it from this module.
resolvedNameText :: Resolved -> Text
resolvedNameText = rawNameToText . rawName . getOriginal

-- NOTE: the ToJSON instances for 'NF', 'Value' and 'ReasonForBreach' (used by
-- @l4 batch --json@) live in "L4.Evaluate.ValueLazyJSON". They render the
-- obligation action via 'L4.Print.prettyLayout', and "L4.Print" imports this
-- module, so keeping them here would create an import cycle.
