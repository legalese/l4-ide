-- | The running form of the lines that end a part of a contract, @UNTIL@ and
-- @EXPIRES@ (specs/todo/UNTIL-SPEC.md).
--
-- An ending line runs as a permission beside the part: its act is waited for, and
-- what the act leads to ends the part. A last day is a permission of nobody's,
-- which lapses when the day is over. A notice leads to such a count, and to the next
-- notice. The names below stand in what 'endingLines' writes and in no environment,
-- so no file can use them.
--
-- "L4.EvaluateLazy.Machine" runs this form, and "L4.Print" and "L4.Lts.Marking" read
-- it back as the ending line it is.
module L4.EvaluateLazy.Endings
  ( -- * Writing it
    endingLines
  , untilRef, anyoneRef, nobodyRef, isAnyone
    -- * Reading it
  , endsPart
  , CountKind (..), countKind, isCount
  , isNotice
  , asksNobody
  , isLate
  , EndingView (..), WithdrawalView (..), viewEndings
  , canBeEnded
  ) where

import Base
import L4.Annotation (emptyAnno)
import L4.Evaluate.ValueLazy
import L4.Syntax

untilRef, anyoneRef, nobodyRef, endsPartRef, endsPartAnyoneRef, lastDayRef, noticedDayRef, noticesRef, lateRef :: Resolved
untilRef      = endingName 1 "UNTIL"
anyoneRef     = endingName 2 "ANY PARTY"
nobodyRef     = endingName 3 "nobody"
endsPartRef   = endingName 4 "the part ends"
lastDayRef    = endingName 5 "the last day is over"
noticedDayRef = endingName 6 "the last day of a notice is over"
noticesRef    = endingName 7 "another notice"
lateRef       = endingName 8 "too late to withdraw"
endsPartAnyoneRef = endingName 9 "the part ends, whoever acts"

-- | @ANY PARTY@, as a running ending line holds it.
isAnyone :: Either RExpr (Value a) -> Bool
isAnyone = \ case
  Left (App _ r [])              -> r `is` anyoneRef
  Right (ValConstructor r [])    -> r `is` anyoneRef
  _                              -> False

endingName :: Int -> Text -> Resolved
endingName n t = Def (MkUnique 'u' n (toNormalizedUri (Uri "jl4:endings"))) (MkName emptyAnno (NormalName t))

is :: Resolved -> Resolved -> Bool
is a b = getUnique a == getUnique b

-- | The ending lines of a part, each as it runs. What follows an ending is what its
-- own line says, or else what stands under the part.
endingLines :: [Ending Resolved] -> Maybe (Expr Resolved) -> [RExpr]
endingLines ends shared = concatMap line ends
  where
    line = \ case
      EndsUpon ann acts own -> [ power a (App ann (endsBy a.actor) (follows own)) | a <- acts ]
      EndsOnDay ann day Nothing _ own -> [count ann day (App ann lastDayRef (follows own))]
      EndsOnDay ann day (Just notice) back own ->
        let counted = count ann day (App ann noticedDayRef (follows own))
            running = maybe counted (\ w -> App ann untilRef [counted, withdrawal w]) back
        in [ Where ann (Var ann noticesRef)
               [ LocalDecide ann (MkDecide ann (MkTypeSig ann (MkGivenSig ann []) Nothing) (MkAppForm ann noticesRef [] Nothing)
                   (power notice (RAnd ann running (Var ann noticesRef)))) ] ]
    follows own = maybe (toList shared) pure own
    endsBy = \ case
      OneParty {} -> endsPartRef
      AnyParty {} -> endsPartAnyoneRef
    power a next = Regulative a.anno ((permission a) {hence = Just next} :: Deonton Resolved)
    -- once its time is over, a withdrawal does nothing but be noted
    withdrawal w = Regulative w.anno ((permission w)
      { hence = Just (App w.anno endsPartRef [])
      , lest  = Just (Regulative w.anno ((permission w) {opens = Nothing, due = Nothing, hence = Just (Var w.anno lateRef)} :: Deonton Resolved)) } :: Deonton Resolved)
    permission MkEndingAct {anno, actor, action, opens, due} = MkDeonton
      { anno, subject = Party anno (party actor), action = MkAction {anno = action.anno, modal = DMay, action = action.action, provided = action.provided}
      , opens, due, until = Nothing, join = Nothing, hence = Nothing, lest = Nothing }
    party = \ case
      OneParty _ p -> p
      AnyParty a   -> Var a anyoneRef
    count ann day leadsTo = Regulative ann MkDeonton
      { anno = ann, subject = Party ann (Var ann nobodyRef)
      , action = MkAction {anno = ann, modal = DMay, action = PatVar ann noticesRef, provided = Nothing}
      , opens = Nothing, due = Just (dayOf day), until = Nothing, join = Nothing, hence = Nothing, lest = Just leadsTo }
    dayOf = \ case
      OnDay a e       -> MkDeadline a (Lit a (NumericLit a 0)) (Just (AnchorAt a e))
      AfterLength a e -> MkDeadline a e Nothing

-- | Does this end the part, and what follows then?
endsPart :: RExpr -> Maybe (Maybe RExpr)
endsPart = \ case
  App _ f next | f `is` endsPartRef || f `is` endsPartAnyoneRef -> Just (listToMaybe next)
  _ -> Nothing

-- | Who set a last day: the contract, or a notice.
data CountKind = FixedDay | NoticedDay
  deriving stock (Eq, Show)

-- | Is this what the count of a last day leads to, and what follows then?
countKind :: RExpr -> Maybe (CountKind, Maybe RExpr)
countKind = \ case
  App _ f next
    | f `is` lastDayRef    -> Just (FixedDay, listToMaybe next)
    | f `is` noticedDayRef -> Just (NoticedDay, listToMaybe next)
  _ -> Nothing

isCount :: Maybe RExpr -> Bool
isCount = isJust . (countKind =<<)

-- | What a notice leads to: its count, and more notices.
isNotice :: RExpr -> Bool
isNotice = isJust . noticeOf

-- | An act that leads here is asked of nobody, so it is not the party in breach doing
-- what a remedy asks (UNTIL-SPEC §2, rule 4): a notice, and an ending by @ANY PARTY@.
asksNobody :: RExpr -> Bool
asksNobody e = isNotice e || case e of
  App _ f _ -> f `is` endsPartAnyoneRef
  _         -> False

noticeOf :: RExpr -> Maybe RExpr
noticeOf = \ case
  RAnd _ running (App _ f []) | f `is` noticesRef -> Just running
  _ -> Nothing

-- | A withdrawal that comes after its time.
isLate :: RExpr -> Bool
isLate = \ case
  App _ f [] -> f `is` lateRef
  _          -> False

-- | Does this contract, as it stands, have a part that a line of its own can end?
-- What a name leads to is seen once it has begun.
canBeEnded :: Value a -> Bool
canBeEnded = \ case
  ValROp _ ValRUntil _ _ -> True
  ValROp _ _ l r -> side l || side r
  ValHeld answer whole -> canBeEnded answer || canBeEnded whole
  _ -> False
  where
    side = either written canBeEnded
    written = \ case
      Ended {}   -> True
      RAnd _ a b -> written a || written b
      ROr _ a b  -> written a || written b
      Regulative _ d -> isJust d.until
      _          -> False

-- * Reading it back

-- | An ending line of a running contract, for whoever shows it.
data EndingView a
  = AsWritten (Ending Resolved)
    -- ^ the contract has not begun
  | WaitsForAct (Value a) (Maybe RExpr)
    -- ^ the permission, and what follows the ending
  | WaitsForNotice (Value a) LastDay' (Maybe (Deonton Resolved)) (Maybe RExpr)
    -- ^ the permission to give notice, the last day as written, how it can be
    -- withdrawn, and what follows the ending
  | Counts (Value a) (Maybe (WithdrawalView a)) (Maybe RExpr)
    -- ^ a last day that is set, whose deadline is the day; whether the notice can
    -- still be withdrawn; and what follows the ending
type LastDay' = Deadline Resolved

data WithdrawalView a = CanWithdraw (Value a) | NotStartedYet (Deonton Resolved)

-- | The ending lines on the right of a running 'ValRUntil'.
viewEndings :: Either RExpr (Value a) -> [EndingView a]
viewEndings = \ case
  Left (Ended _ ends _ shared) -> [ AsWritten (withNext shared e) | e <- ends ]
  Left _ -> []
  Right v -> case v of
    ValHeld _ whole -> viewEndings (Right whole)
    ValROp _ ValROr a b  -> viewEndings a <> viewEndings b
    ValROp _ ValRAnd a b -> viewEndings a <> viewEndings b
    ValROp _ ValRUntil (Right counted) back
      | ValObligation _ _ _ _ _ _ (Just leadsTo) <- counted, Just (_, next) <- countKind leadsTo ->
          [Counts counted (withdrawalOf back) next]
    ValObligation _ _ _ _ _ followup lest
      | Just next <- endsPart followup -> [WaitsForAct v next]
      | Just running <- noticeOf followup, Just (day, back, next) <- countIn running -> [WaitsForNotice v day back next]
      | Just (_, next) <- countKind =<< lest -> [Counts v Nothing next]
    _ -> []
  where
    withNext shared = \ case
      EndsUpon a acts own                 -> EndsUpon a acts (maybe shared Just own)
      EndsOnDay a day notice back own     -> EndsOnDay a day notice back (maybe shared Just own)
    withdrawalOf = \ case
      Right w@(ValObligation _ _ _ _ _ followup _) | isJust (endsPart followup) -> Just (CanWithdraw w)
      Left (Regulative _ d) -> Just (NotStartedYet d)
      _ -> Nothing
    countIn = \ case
      App _ f [counted, Regulative _ w] | f `is` untilRef -> (\ (day, _, next) -> (day, Just w, next)) <$> countIn counted
      Regulative _ MkDeonton {due = Just day, lest = Just leadsTo} | Just (_, next) <- countKind leadsTo -> Just (day, Nothing, next)
      _ -> Nothing
