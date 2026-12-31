-- | Evaluation exceptions, extracted into a leaf module so that both the
-- machine ('L4.EvaluateLazy.Machine') and the trace machinery
-- ('L4.EvaluateLazy.Trace') can depend on them without an import cycle.
module L4.EvaluateLazy.Exceptions
( EvalException (..)
, InternalEvalException (..)
, UserEvalException (..)
, Unmatched (..)
, Refusal (..)
, evalExceptionCode
, prettyEvalException
, prettyRefusal
, refusalMarker
, parseRefusalMarker
, maximumStackSize
, maximumFrameDepth
, maximumObligations
)
where

import Base
import qualified Base.Text as Text
import Control.Exception (Exception)
import qualified Data.Aeson as Aeson
import qualified Data.Aeson.Types as Aeson
import L4.Evaluate.ValueLazy
import L4.Evaluate.Operators
import L4.Print
import L4.Annotation (emptyAnno)
import L4.Syntax
import L4.Utils.Ratio

data EvalException =
    InternalEvalException InternalEvalException
  | UserEvalException UserEvalException
  | RefusalException Refusal
    -- ^ The program REFUSED: it declined to answer, with the reason the author
    -- wrote. This is a THIRD TOP-LEVEL ARM rather than another
    -- 'UserEvalException' constructor, and deliberately so: it makes every
    -- total match over 'EvalException' a compile error until it decides
    -- whether a refusal is an error, and it keeps refusals out of
    -- 'prettyEvalException'\'s internal-error banner. A refusal is not a
    -- defect in the program and not an unknown fact the boundary can supply;
    -- it is a determinate outcome of its own kind.
  deriving stock (Generic, Show)
  deriving anyclass NFData

-- | The payload of a refusal: the author's reason for declining to answer.
--
-- The reason is a string literal in the source ('L4.Syntax.Refuse'), so it is
-- statically known and can be reported without running the program.
newtype Refusal =
  MkRefusal
    { message :: Text
    }
  deriving stock (Generic, Show)
  deriving anyclass NFData

-- | Render a refusal for a user. Deliberately does NOT say "error". Every line
-- of the reason is indented under the heading, and an empty reason is one
-- line that holds only the indent.
prettyRefusal :: Refusal -> [Text]
prettyRefusal r = "The model refuses to answer:" : map indentSingle (Text.splitOn "\n" r.message)

-- | A refusal as a JSON value, for a surface that reports one in the place of
-- an answer or an error: @{"kind": "refused", "reason": ...}@. jl4-service
-- writes this value at each of its three doors, so a client of the service
-- reads a refusal the same way at each, and the ladder's evaluation carries
-- it as the data of its error response. @l4 batch@ and @l4 run --json@ write
-- a refusal in shapes of their own.
refusalMarker :: Refusal -> Aeson.Value
refusalMarker r = Aeson.object ["kind" Aeson..= ("refused" :: Text), "reason" Aeson..= r.message]

-- | Read the value 'refusalMarker' writes.
parseRefusalMarker :: Aeson.Value -> Aeson.Parser Refusal
parseRefusalMarker = Aeson.withObject "refusal" \o -> do
  kind <- o Aeson..: "kind"
  if kind == ("refused" :: Text)
    then MkRefusal <$> o Aeson..: "reason"
    else fail ("expected a refusal, whose kind is \"refused\", got the kind " <> show kind)

-- | Thrown as a (synchronous) IO exception by the evaluation machine and
-- caught at directive boundaries; see 'L4.EvaluateLazy.Machine'.
instance Exception EvalException

data InternalEvalException =
    RuntimeScopeError Resolved -- internal
  | RuntimeTypeError Text -- internal
  | PrematureGC -- internal
  | DanglingPointer -- internal
  | UnhandledPatternMatch -- internal
  deriving stock (Generic, Show)
  deriving anyclass NFData

-- | What a CONSIDER could not match, as its message shows it.
data Unmatched
  = UnmatchedValue NF
    -- ^ the scrutinee as far as it is known
  | UnmatchedWaitUntil (Maybe Text)
    -- ^ an event that is a WAITUNTIL, with its time as it is written where
    -- the time is known: no party or action of the types a rule declares is
    -- its party or its action (legalese/l4-ide#1308)
  | UnmatchedWaitUntilPart Text
    -- ^ the party or the action of a WAITUNTIL: @party@ or @action@
  deriving stock (Generic, Show)
  deriving anyclass NFData

data UserEvalException =
    BlackholeForced (Expr Resolved)
  | EqualityOnUnsupportedType WHNF WHNF
  | NonExhaustivePatterns (Maybe PmGroup) Unmatched
    -- ^ A CONSIDER had no branch for its scrutinee. The group, when the
    -- CONSIDER was generated from the clauses of a multi-clause definition
    -- ('PmConsider'), so that the message is about the clauses the drafter
    -- wrote. What it could not match is in 'Unmatched'.
  | MissingField RawName RawName NF
    -- ^ A field was read of a value that does not have it: the field, the one
    -- constructor that has it, and the value as far as it is known.
  | WaitUntilPartUsed Text Text
    -- ^ A rule used the party or the action of a WAITUNTIL (@party@ or
    -- @action@) as a value of the type it declares for it, and as what
    -- (legalese/l4-ide#1163).
  | StackOverflow Int
    -- ^ The frame limit that was reached: 'maximumFrameDepth', unless
    -- @JL4_MAX_FRAME_DEPTH@ set another.
  | TooManyObligations Int
    -- ^ More of a contract's obligations were in force at once than this.
  | DivisionByZero BinOp
  | NotAnInteger BinOp Rational
  | Stuck Resolved -- ^ stores the term we got stuck on
  | UserError Text -- ^ general user-facing error (e.g. missing TIMEZONE declaration)
  | RequestNotMade Text
    -- ^ A FETCH or a POST, whichever it says, where none is made ('safeMode'). It
    -- says nothing of the rule that asks for it.
  | ValueTooDeep
    -- ^ An @#ASSERT REFUSED@ of a value that goes deeper than a directive
    -- reads ('maximumStackSize'): whether it refuses below that depth is not
    -- known, so the assertion is undecided.
  deriving stock (Generic, Show)
  deriving anyclass NFData

-- | The stable diagnostic code of an exception that stopped a directive. See
-- 'L4.TypeCheck.Types.checkErrorCode' for what a code promises. No wildcard, so
-- that a new exception has to be given a code.
evalExceptionCode :: EvalException -> Text
evalExceptionCode = \ case
  InternalEvalException internal -> case internal of
    RuntimeScopeError {}  -> "eval/internal-error"
    RuntimeTypeError {}   -> "eval/internal-error"
    PrematureGC           -> "eval/internal-error"
    DanglingPointer       -> "eval/internal-error"
    UnhandledPatternMatch -> "eval/internal-error"
  UserEvalException user -> case user of
    BlackholeForced {}           -> "eval/infinite-loop"
    EqualityOnUnsupportedType {} -> "eval/unsupported-equality"
    NonExhaustivePatterns {}     -> "eval/non-exhaustive-patterns"
    MissingField {}              -> "eval/missing-field"
    WaitUntilPartUsed {}         -> "eval/waituntil-part-used"
    StackOverflow _              -> "eval/stack-overflow"
    TooManyObligations _         -> "eval/too-many-obligations"
    DivisionByZero {}            -> "eval/division-by-zero"
    NotAnInteger {}              -> "eval/not-an-integer"
    Stuck {}                     -> "eval/stuck"
    UserError {}                 -> "eval/user-error"
    RequestNotMade {}            -> "eval/request-not-made"
    ValueTooDeep                 -> "eval/value-too-deep"
  RefusalException {} -> "eval/refused"

prettyEvalException :: EvalException -> [Text]
prettyEvalException (InternalEvalException exc) = wrapInternal (prettyInternalEvalException exc)
  where
    wrapInternal :: [Text] -> [Text]
    wrapInternal msgs = [ "Internal error:" ] <> msgs <> [ "Please report this as a bug." ]
prettyEvalException (UserEvalException exc)     = prettyUserEvalException exc
prettyEvalException (RefusalException r)       = prettyRefusal r

prettyInternalEvalException :: InternalEvalException -> [Text]
prettyInternalEvalException = \ case
  RuntimeScopeError r ->
    indentMany r
    <> [ "is not in scope." ]
  RuntimeTypeError err ->
    [ "I encountered a type error during evaluation:" ]
    <> [ indentSingle err ]
  PrematureGC ->
    [ "Trying to access an address that has already been garbage-collected." ]
  DanglingPointer ->
    [ "Trying to access an address that is not on the abstract machine heap." ]
  UnhandledPatternMatch ->
    [ "Unhandled pattern match failure." ]

indentSingle :: Text -> Text
indentSingle = ("  " <>)

-- | The lines that show what a CONSIDER could not match, indented.
unmatchedLines :: Unmatched -> [Text]
unmatchedLines = \ case
  UnmatchedValue v            -> indentMany v
  UnmatchedWaitUntil time     -> [ indentSingle (waitUntilAsWritten time) ]
  UnmatchedWaitUntilPart part -> [ indentSingle ("the " <> part <> " of a WAITUNTIL") ]

-- | A WAITUNTIL with its time, where the time is known.
waitUntilAsWritten :: Maybe Text -> Text
waitUntilAsWritten = maybe "WAITUNTIL" ("WAITUNTIL " <>)

indentMany :: LayoutPrinter a => a -> [Text]
indentMany = map ind . Text.lines .  prettyLayout
  where
    ind = ("  " <>)

prettyUserEvalException :: UserEvalException -> [Text]
prettyUserEvalException = \ case
  BlackholeForced expr ->
    [ "Infinite loop detected while trying to evaluate:"
    , prettyLayout expr ]
  EqualityOnUnsupportedType v1 v2 ->
    [ "Trying to check equality on types that do not support it"
    , "These were the values you tried to compare:" ]
    <> indentMany v1
    <> indentMany v2
  NonExhaustivePatterns Nothing (UnmatchedWaitUntil time) ->
    [ "The event " <> waitUntilAsWritten time <> " reached a CONSIDER that has no branch for it."
    , "A WAITUNTIL is an event that nobody acted in: its party and its action are not any party or action of yours, so a branch that names one of them does not match it, and one that names its time matches only that time."
    , "Add a branch that takes the party, the action and the time as names (WHEN EVENT party action time), or a catch-all OTHERWISE branch."
    ]
  NonExhaustivePatterns Nothing (UnmatchedWaitUntilPart part) ->
    [ "The event is a WAITUNTIL: nobody acted in it, so it has no " <> part <> " for a CONSIDER to match."
    , "Add a catch-all OTHERWISE branch to the CONSIDER of the " <> part <> "."
    ]
  NonExhaustivePatterns Nothing val ->
    [ "The value" ]
    <> unmatchedLines val
    <> [ "reached a CONSIDER that has no branch for it."
       , "Add a WHEN branch for this case, or a catch-all OTHERWISE branch."
       , "If the CONSIDER has a warning, it lists the branches still needed."
       ]
  -- Only the last clause's generated CONSIDERs have no OTHERWISE, so a
  -- generated CONSIDER that runs out of branches is always in the last
  -- clause, after every earlier clause has failed to match.
  NonExhaustivePatterns (Just g) val
    | g.clauseCount == 1 ->
        [ "The only clause of " <> h <> " does not match these inputs."
        , "The value it could not match is" ]
        <> unmatchedLines val
        <> [ "Add a clause for this case." ]
    | otherwise ->
        [ "No clause of " <> h <> " matches these inputs."
        , "The value that the last clause could not match is" ]
        <> unmatchedLines val
        <> [ "Add a clause for this case, or end the clauses with one that matches every input." ]
    where
      h = quotedName (MkName emptyAnno g.groupHead)
  -- The value's constructor says which case it is; its fields say nothing
  -- about the one that is missing.
  MissingField field con val ->
    case val of
      MkNF (ValConstructor r _) ->
        [ quotedName (getActual r) <> " has no field " <> quoted field <> ": only " <> quoted con <> " has." ]
      _ ->
        [ "The value" ]
        <> indentMany val
        <> [ "has no field " <> quoted field <> ": only " <> quoted con <> " has." ]
    <> [ "Use a CONSIDER with a branch for " <> quoted con <> ", and say what the answer is for the others." ]
    where
      quoted = quotedName . MkName emptyAnno
  WaitUntilPartUsed part purpose ->
    [ "The event is a WAITUNTIL: nobody acted in it, so it has no " <> part <> " to use as " <> purpose <> "."
    , "Use the " <> part <> " only where a test that it EQUALS one of yours has come out TRUE, which it never does for a WAITUNTIL."
    ]
  StackOverflow depth ->
    [ "Stack overflow: "
    , "Recursion depth of " <> Text.textShow depth
    , "exceeded." ]
  TooManyObligations most ->
    [ "More than " <> Text.textShow most <> " obligations would be in force at once, so this stops here."
    , "A HENCE or LEST that leads back to two obligations can double them each time round."
    , "If the contract is meant to have more, give `l4 lts` or `l4 run` a higher --max-obligations." ]
  DivisionByZero op ->
    [ "Division by zero in the operation:"
    , prettyLayout op
    ]
  NotAnInteger op num ->
    [ "Expected an Integer but got the fractional number: " ]
    <> [ prettyRatio num ]
    <> [ "During the evaluation of the operation:"
       , prettyLayout op
       ]
  Stuck r ->
    [ "I could not continue evaluating, because I needed to know the value of" ]
    <> indentMany r
    <> [ "but it is an assumed term." ]
  UserError msg ->
    [ msg ]
  RequestNotMade verb ->
    [ "This needs a request (" <> verb <> "), and no request is made here." ]
  ValueTooDeep ->
    [ "The value goes deeper than a directive reads, so whether it refuses below that depth is not known." ]

-- | Depth cutoff when converting WHNF results to normal form (deeper parts
-- of the result are 'Omitted').
maximumStackSize :: Int
maximumStackSize = 200

-- | Maximum number of frames on the abstract machine's stack, as a backstop
-- against runaway recursion. (The historical 200-frame limit was never
-- actually enforced due to an accounting bug, so legitimate deeply-recursive
-- programs relied on an effectively unbounded stack; this bound is therefore
-- deliberately generous.) The environment variable @JL4_MAX_FRAME_DEPTH@
-- sets another, so that a test can reach the limit without a million frames.
maximumFrameDepth :: Int
maximumFrameDepth = 1_000_000

-- | How many obligations of a contract may be in force at once. A contract that
-- people wrote to be kept has a handful; one whose obligations double each time
-- round has millions after a few dozen, and no list of them can be read, or
-- held in memory.
maximumObligations :: Int
maximumObligations = 2_000
