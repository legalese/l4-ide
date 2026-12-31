-- | The conditions of a decision: what it branches on, in the order they are
-- written.
--
-- They are gathered from the whole body: the test of each @IF@ and @BRANCH@,
-- whether each pattern of a @CONSIDER@ matches, and what a BOOLEAN decision or
-- answer is made of; in the answers too, in what is worked out with an answer,
-- and in the @WHERE@ and @LET@ definitions these read. Each is kept with what
-- it needs from around it: the local definitions it reads, and the pattern
-- that binds a name it reads.
--
-- One in a local definition that has inputs, or in a function written out in
-- place, is asked again for each value that is given, so an input of the
-- decision need not make it TRUE or FALSE. It is told apart ('Apart').
--
-- "LSP.L4.Analysis.Coverage" counts them. Where there are too many it counts
-- fewer: those outside the answers, or the conditions as written ('rungsOf').
module L4.Coverage.Rungs
  ( Condition (..)
  , LiteralArm (..)
  , Place (..)
  , conditionsOf
  , rungsOf
    -- * Outside the decision
  , ConditionKey
  , conditionKey
  , conditionReads
  , inScope
  , inJust
  , meaningOf
  ) where

import Base
import qualified Data.Map.Strict as Map
import qualified Data.Set as Set
import qualified Data.Text as Text
import Optics (gplate, toListOf)

import L4.Analysis.Skeleton (AtomKey, atomKey)
import L4.Annotation (emptyAnno, rangeOf)
import L4.Parser.SrcSpan (SrcRange)
import L4.Desugar (carameliseExprByUnique, carameliseNodeByUnique)
import L4.Syntax
import qualified L4.TypeCheck.Environment as TC
import qualified L4.Viz.GuardedRows as GR

-- | A condition a decision branches on.
data Condition = Condition
  { around   :: [Around]
    -- ^ what it needs from around it, outermost first
  , expr     :: Expr Resolved
  , matches  :: Maybe (Expr Resolved, Pattern Resolved)
    -- ^ for an arm of a CONSIDER, what is looked at and the arm's pattern
  , literalArm :: Maybe LiteralArm
    -- ^ for a WHEN that names a number or a text, where to say it is
  , place    :: Place
  }

-- | Where a WHEN that names a number or a text is, and that number or text as
-- it is written. Its condition is the comparison the WHEN makes, which is
-- written nowhere.
data LiteralArm = LiteralArm (Maybe SrcRange) (Expr Resolved)

-- | Where in the decision a condition is.
data Place
  = Ahead
    -- ^ in no answer
  | InAnswer
    -- ^ in what some other condition leads to
  | Apart
    -- ^ in a part that is given inputs of its own
  deriving stock (Eq, Ord)

-- | What gives a meaning to a name a condition reads.
data Around
  = Locals [LocalDecl Resolved]
  | Matching (Expr Resolved) (Pattern Resolved)

-- | A condition, keeping only what it needs from around it.
condition :: [Around] -> Place -> Maybe (Expr Resolved, Pattern Resolved) -> Expr Resolved -> Condition
condition sc at m e = Condition { around = fst (needed sc e), expr = e, matches = m, literalArm = Nothing, place = at }

-- | What an expression needs from around it, and every name it then reads.
needed :: [Around] -> Expr Resolved -> ([Around], Set Unique)
needed sc e = foldr keep ([], names e) sc
 where
  keep a (kept, reads') = case a of
    Locals ds
      | null (Map.restrictKeys bodies reads') -> (kept, reads')
      | otherwise -> (a : kept, closed reads')
     where
      bodies = Map.fromList [ (getUnique n, names b) | LocalDecide _ (MkDecide _ _ (MkAppForm _ n _ _) b) <- ds ]
      closed us =
        let more = us <> fold (Map.restrictKeys bodies us)
         in if Set.size more == Set.size us then us else closed more
    Matching scrut p
      | any (`Set.member` reads') (bound p) -> (a : kept, reads' <> names scrut)
      | otherwise -> (kept, reads')
  names = Set.fromList . map getUnique . toList

-- | The names a pattern gives a meaning to.
bound :: Pattern Resolved -> [Unique]
bound p = [ u | Def u _ <- toListOf (gplate @Resolved) p ]

-- | The names a condition reads, itself or through what is around it.
conditionReads :: Condition -> Set Unique
conditionReads c = snd (needed c.around c.expr)

-- | Conditions are one if they are the same term over the same names, whatever
-- a pattern in them calls what it binds.
--
-- This is the one place a condition is read as it is written, with @a PLUS b@
-- for the function that stands for: which function that is depends on the types,
-- as adding to a DATE is not adding to a NUMBER, and what is evaluated and
-- solved has to keep it.
type ConditionKey = AtomKey

conditionKey :: Condition -> ConditionKey
conditionKey c = atomKey (over (gplate @Resolved) numbered whole)
 where
  whole = carameliseExprByUnique (foldr (\case Matching s p -> matching s p Nothing; Locals _ -> id) c.expr c.around)
  places = Map.fromList (zip (nubOrd ([ u | Matching _ p <- c.around, u <- bound p ] <> maybe [] (bound . snd) c.matches)) [1 :: Int ..])
  numbered r = case Map.lookup (getUnique r) places of
    Just n -> OutOfScope TC.trueUnique (MkName emptyAnno (NormalName (Text.pack (show n))))
    Nothing -> r

-- | A condition as an expression that means the same outside the decision. It
-- gives no value where a pattern it stands under does not match.
inScope :: Condition -> Expr Resolved
inScope c = foldr (\case Locals ds -> LetIn emptyAnno ds; Matching s p -> matching s p Nothing) c.expr c.around

-- | ... in a JUST, or NOTHING where a pattern it stands under does not match.
inJust :: Condition -> Expr Resolved
inJust c = foldr (\case Locals ds -> LetIn emptyAnno ds; Matching s p -> matching s p (Just nothing)) (App emptyAnno TC.justRef [c.expr]) c.around
 where nothing = App emptyAnno TC.nothingRef []

matching :: Expr Resolved -> Pattern Resolved -> Maybe (Expr Resolved) -> Expr Resolved -> Expr Resolved
matching scrut p other e = Consider emptyAnno scrut (MkBranch emptyAnno (When emptyAnno p) e : [ MkBranch emptyAnno (Otherwise emptyAnno) o | Just o <- [other] ])

-- | What a condition that only names a local definition stands for.
meaningOf :: Condition -> Maybe (Expr Resolved)
meaningOf c = case c.expr of
  App _ r [] -> definitionIn c.around r
  _ -> Nothing

definitionIn :: [Around] -> Resolved -> Maybe (Expr Resolved)
definitionIn sc r = case definitionOf sc r of
  Just ([], e) -> Just e
  _ -> Nothing

-- | A local definition: its inputs, and what it is.
definitionOf :: [Around] -> Resolved -> Maybe ([Resolved], Expr Resolved)
definitionOf sc r = listToMaybe
  [ (inputs, e) | Locals ds <- sc, LocalDecide _ (MkDecide _ _ (MkAppForm _ r' inputs _) e) <- ds, getUnique r' == getUnique r ]

-- | Every condition of a decision's body, given whether it returns a BOOLEAN. A
-- decision that branches on nothing has none.
conditionsOf :: Bool -> Expr Resolved -> [Condition]
conditionsOf boolean = (`evalState` Set.empty) . answer [] Ahead boolean
 where
  -- a body or an answer: one that only names a local definition is that
  -- definition, each looked into once, and once more where it is read apart
  answer :: [Around] -> Place -> Bool -> Expr Resolved -> State (Set (Bool, Unique)) [Condition]
  answer sc at isTest e0 = case e0 of
    Where _ e ds -> answer (sc <> [Locals ds]) at isTest e
    LetIn _ ds e -> answer (sc <> [Locals ds]) at isTest e
    App _ r [] | isJust (definitionIn sc r) -> opened sc at isTest r
    e | isTest -> test sc at e
      | otherwise -> within sc at e

  opened sc at isTest r = case definitionOf sc r of
    Just (inputs, e) -> do
      let at' = if null inputs then at else Apart
          this = (at' == Apart, getUnique r)
      seen <- get
      if Set.member this seen then pure [] else put (Set.insert this seen) >> answer sc at' isTest e
    Nothing -> pure []

  -- what is TRUE or FALSE: what AND, OR, NOT and IMPLIES join, each by itself
  test :: [Around] -> Place -> Expr Resolved -> State (Set (Bool, Unique)) [Condition]
  test sc at e0 = case carameliseNodeByUnique e0 of
    Where _ e ds -> test (sc <> [Locals ds]) at e
    LetIn _ ds e -> test (sc <> [Locals ds]) at e
    And _ a b -> both a b
    Or _ a b -> both a b
    Implies _ a b -> both a b
    Not _ a -> test sc at a
    Inert {} -> pure []
    Refuse {} -> pure []
    App _ r [] | getUnique r `elem` [TC.trueUnique, TC.falseUnique] -> pure []
    _ | Just choice <- choiceOf True e0 -> choosing sc at True choice
      | otherwise -> pure [condition sc at Nothing e0]
   where both a b = (<>) <$> test sc at a <*> test sc at b

  -- what is neither: the choices in it
  within :: [Around] -> Place -> Expr Resolved -> State (Set (Bool, Unique)) [Condition]
  within sc at e = case e of
    Where {} -> answer sc at False e
    LetIn {} -> answer sc at False e
    Lam _ _ body -> within sc Apart body
    _ | Just choice <- choiceOf False e -> choosing sc at False choice
      -- what is in it reads names that only it gives a meaning to
      | contract e -> concat <$> traverse (opened sc at False) [ r | r <- toList e, isJust (definitionIn sc r) ]
    App _ r _ -> (<>) <$> opened sc at False r <*> parts
    _ -> parts
   where parts = concat <$> traverse (within sc at) (toListOf (gplate @(Expr Resolved)) e)

  choosing sc at isTest choice = (<>) <$> (concat <$> traverse arm choice.arms) <*> maybe (pure []) (\(more, e) -> answer (sc <> more) (max at InAnswer) isTest e) choice.rest
   where
    arm (Test c, e) = (<>) <$> test sc at c <*> answer sc (max at InAnswer) isTest e
    arm (Compare written c, e) = (<>) . map (\k -> k { literalArm = Just written }) <$> test sc at c <*> answer sc (max at InAnswer) isTest e
    arm (Match scrut p, e) = (condition sc at (Just (scrut, p)) (isMatch scrut p) :) <$> answer (sc <> [Matching scrut p]) (max at InAnswer) isTest e

  contract = \case
    Regulative {} -> True
    RAnd {} -> True
    ROr {} -> True
    Event {} -> True
    Breach {} -> True
    _ -> False

-- | The conditions of a decision as they are written: the parts of an UNLESS
-- chain, the test of each arm, or the whole of any other BOOLEAN body, and not
-- those in an answer.
rungsOf :: Bool -> Expr Resolved -> [Condition]
rungsOf boolean = go Set.empty []
 where
  go seen sc = \case
    Where _ e ds -> go seen (sc <> [Locals ds]) e
    LetIn _ ds e -> go seen (sc <> [Locals ds]) e
    App _ r [] | Just e <- definition r -> go (Set.insert (getUnique r) seen) sc e
    e | boolean, (base, provisos@(_ : _)) <- peelProvisos e -> map (whole sc) (base : provisos)
      | Just choice <- choiceOf False e -> map (rung . fst) choice.arms
      | boolean -> [ whole sc e | isNothing (GR.literalBool e) ]
      | otherwise -> snd (foldl' next (seen, []) (toList e))
   where
    whole around' = condition around' Ahead Nothing
    rung = \case
      Test c -> whole sc c
      Compare written c -> (whole sc c) { literalArm = Just written }
      Match s p -> condition sc Ahead (Just (s, p)) (isMatch s p)
    next (seen', acc) r = case definition r of
      Just e | Set.notMember (getUnique r) seen' ->
        let seen'' = Set.insert (getUnique r) seen' in (seen'', acc <> go seen'' sc e)
      _ -> (seen', acc)
    definition r = if Set.member (getUnique r) seen then Nothing else definitionIn sc r

-- | A choice between cases: what leads to each, and what is left when nothing
-- does, with what gives a meaning to a name only that reads.
data Choice = Choice
  { arms :: [(Lead, Expr Resolved)]
  , rest :: Maybe ([Around], Expr Resolved)
  }

data Lead
  = Test (Expr Resolved)
  -- | the comparison a WHEN of a number or a text makes
  | Compare LiteralArm (Expr Resolved)
  | Match (Expr Resolved) (Pattern Resolved)

-- | An @IF@, a @BRANCH@ or a @CONSIDER@ as a choice. A @CONSIDER@ of literals is
-- one of equalities. So is one between the values of an enum where the answers
-- are conditions too, as the same may be asked in an @EQUALS@ there.
choiceOf :: Bool -> Expr Resolved -> Maybe Choice
choiceOf isTest e = case e of
  MultiWayIf _ guards oth -> Just (Choice [ (Test c, b) | MkGuardedExpr _ c b <- guards ] (Just ([], oth)))
  IfThenElse _ c t f -> Just (Choice [(Test c, t)] (Just ([], f)))
  Consider ann scrut branches
    | (firsts, [MkBranch _ (Otherwise _) oth]) <- splitAt (length branches - 1) branches
    , Just literals@(_ : _) <- traverse literal firsts ->
        Just (Choice [ (Compare written (Equals ann scrut (Lit ann l)), b) | (written, l, b) <- literals ] (Just ([], oth)))
    | isTest, Just rows <- GR.normaliseGuarded e -> Just (Choice [ (Test c, b) | (c, b) <- rows.grRows ] (([],) <$> rows.grOtherwise))
    | otherwise -> case patterns scrut branches of
        Choice [] Nothing -> Nothing
        choice -> Just choice
  _ -> Nothing
 where
  literal = \case
    MkBranch arm (When _ (PatLit written l)) b -> Just (LiteralArm (rangeOf arm) (Lit written l), l, b)
    _ -> Nothing
  -- what comes after a pattern that matches everything is never read
  patterns scrut = \case
    MkBranch _ (When _ p) b : more -> case p of
      -- its name is given a meaning around the answer: as a CONSIDER of that one
      -- arm the answer would be the same choice again, without end
      PatVar {} -> Choice [] (Just ([Matching scrut p], b))
      _ -> let c = patterns scrut more in c { arms = (Match scrut p, b) : c.arms }
    MkBranch _ (Otherwise _) b : _ -> Choice [] (Just ([], b))
    [] -> Choice [] Nothing

-- | Whether what is looked at matches a pattern, whatever comes before it.
isMatch :: Expr Resolved -> Pattern Resolved -> Expr Resolved
isMatch scrut p = matching scrut p (Just (App emptyAnno TC.falseRef [])) (App emptyAnno TC.trueRef [])

-- | @c AND NOT d1 AND NOT d2 …@ as @(c, [d1, d2, …])@.
peelProvisos :: Expr Resolved -> (Expr Resolved, [Expr Resolved])
peelProvisos e = case carameliseNodeByUnique e of
  And _ a b | Not _ d <- carameliseNodeByUnique b -> second (<> [d]) (peelProvisos a)
  _ -> (e, [])
