-- | An @l4 prove@ question asked apart: the claim, and that what it reads exists.
--
-- "L4.Prove.Lower" asks both at once: @not (and defined goal)@, where @goal@ is
-- what the assertion says and @defined@ that working it out raises nowhere. A
-- claim about the date some months after another is then also a claim that there
-- is such a date, for each place it is read, and a solver may settle either and
-- not both together. This module writes the two as questions of their own, and
-- the second as one for each rule that can fail: for every input of its types,
-- does the rule give a value, and, where that is a date or holds one, a real one?
--
-- If each is @unsat@, the assertion holds, as it does where the question as
-- "L4.Prove.Lower" writes it is:
--
-- * The claim's question is @not goal@, under the same assertions about the
--   inputs, so its @unsat@ is that @goal@ holds for every input.
-- * A rule's question is about /every/ value of its parameters' types that is a
--   real date where it is a date ('ptReal'), and about every value of what the
--   rule reads without being handed it, a section @GIVEN@ or an @ASSUME@: those
--   stay the constants they are in the script, with nothing said of them but that
--   their dates are real. What an assertion's premises say is not said there.
-- * Once that is proved, "the rule gives a value for these arguments" may be said
--   by what is enough for it: that the arguments exist, and that their dates are
--   real ('strengthen'). It is only ever put where something that implies a part
--   makes a whole that implies the whole, so that what is proved implies what was
--   asked. Where a rule is not proved, what the script said of it stays.
-- * A rule's question may use what was proved of the rules it calls, which come
--   before it in the script, and of no other: the questions are asked in that
--   order, and each is written from what was proved before it. A rule that calls
--   itself is no part of a script.
-- * A script leaves the functions between a date and its day number undefined, and
--   states what is true of the evaluator's calendar where it reads one
--   ('dayNumberDeclarations'). What is proved of every calendar that satisfies the
--   statements in one question is then true of that calendar, so what the
--   questions say together is said of that one, and the statements in each may
--   differ.
--
-- Nothing here knows a rule by its name: each is read from the definition the
-- script has for it, which is that of the library the file imports.
module L4.Prove.Apart
  ( Apart (..)
  , RuleQuestion (..)
  , Known
  , nothingKnown
  , apart
  ) where

import Base
import Data.Either (fromRight)
import qualified Data.Map.Strict as Map
import qualified Data.Set as Set
import qualified Data.Text as Text

import L4.Prove.LowerOurs
import L4.Prove.Smt

data Apart = Apart
  { apClaim :: [SExpr]
    -- ^ the script whose @unsat@ is that the claim holds for every input,
    -- wherever a value that does not exist is read as any value
  , apRules :: [RuleQuestion]
    -- ^ the rules that the assertion reaches, each after those it calls
  , apExists :: Known -> Maybe [SExpr]
    -- ^ the script whose @unsat@ is that working the assertion out raises
    -- nowhere, given what is known of the rules; 'Nothing' where that is enough
  }

data RuleQuestion = RuleQuestion
  { rqRule :: Text
    -- ^ its name
  , rqAsk :: Known -> (Maybe [SExpr], Known, Known)
    -- ^ given what is known of the rules before it: the script whose @unsat@ is
    -- that it gives a value for every input, and what is known then, and what is
    -- if it is not proved. No script, where it follows from what is known.
  }

-- | What was proved of the rules so far.
data Known = Known
  { knExists :: !(Set Text)
    -- ^ the companions of the rules that always give a value
  , knReal   :: !(Set Text)
    -- ^ the rules whose value is a real date, or holds only real ones, where the
    -- dates of its arguments are
  }

nothingKnown :: Known
nothingKnown = Known Set.empty Set.empty

-- | A rule, as the script defines it.
data Rule = Rule
  { rlName      :: !Text
  , rlSymbol    :: !Text
  , rlCompanion :: !Text
  , rlParams    :: ![(Text, SExpr)]   -- ^ with their sorts
  , rlExisting  :: ![Text]            -- ^ the companion's own: does each argument exist?
  , rlSort      :: !SExpr
  , rlValue     :: !SExpr
  , rlExists    :: !SExpr
  , rlFacts     :: !(Maybe Text)
  }

-- | The two halves of a question; 'Left' says why it is not asked apart.
apart :: Parts -> Either Text Apart
apart parts = do
  when (parts.ptDefined == Atom "true") $ Left "nothing in it can fail"
  let defines = [ (f, (ps, s, b)) | SList [Atom "define-fun", Atom f, SList ps, s, b] <- parts.ptHead ]
      byName = Map.fromList defines
      paramsOf ps = [ (p, s) | SList [Atom p, s] <- ps ]
  rules <- sequence
    [ case Map.lookup sym byName of
        Just (ps, s, value) | (own, existing) <- splitAt (length ps) (paramsOf cps), own == paramsOf ps, all ((== Atom "Bool") . snd) existing ->
          Right Rule { rlName = Map.findWithDefault sym sym parts.ptRules, rlSymbol = sym, rlCompanion = f, rlParams = own, rlExisting = map fst existing
                     , rlSort = s, rlValue = value, rlExists = body, rlFacts = factsOf sym byName }
        _ -> Left ("no value for " <> f)
    | (f, (cps, _, body)) <- defines, Just sym <- [companionOf f] ]
  let table = Map.fromList [ (r.rlCompanion, r) | r <- rules ]
      bySymbol = Map.fromList [ (r.rlSymbol, r) | r <- rules ]
      companions = Map.keysSet table
      cx known = Cx { cxRules = table, cxValues = bySymbol, cxKnown = known, cxReal = parts.ptReal }
  -- a value that reads whether something exists would change with what is said of it
  for_ defines \(f, (_, _, b)) -> when (isNothing (companionOf f) && mentions companions b) $ Left "a value that depends on whether another exists"
  when (mentions companions parts.ptGoal) $ Left "a value that depends on whether another exists"
  -- each companion reads "does this argument exist?" only where 'strengthen' may
  -- put something that is enough for it; so do the assertion's own words
  for_ rules \r -> strengthen (cx nothingKnown) (Set.fromList r.rlExisting) r.rlExists
  _ <- strengthen (cx nothingKnown) Set.empty parts.ptDefined
  let everything = Known { knExists = companions, knReal = Map.keysSet bySymbol }
  -- (whether it can be said depends on where it stands, not on what is known, so
  -- that these two settle every later 'said')
  for_ rules \r -> strengthen (cx everything) (Set.fromList r.rlExisting) r.rlExists
  _ <- strengthen (cx everything) Set.empty parts.ptDefined
  let said known existing e = fromRight e (strengthen (cx known) existing e)
      -- the script's definitions, with what is known said in each companion
      definitions known =
        [ case c of
            SList [Atom "define-fun", Atom f, ps, s, b] | Just r <- Map.lookup f table ->
              SList [Atom "define-fun", Atom f, ps, s, said known (Set.fromList r.rlExisting) b]
            _ -> c
        | c <- parts.ptHead ]
      question known constants facts assertion =
        reaching (definitions known <> constants) (parts.ptInputs <> facts)
          <> [assertion, SList [Atom "check-sat"]]
       where
        reaching cmds asserted = needed (cmds <> asserted) assertion
      questionOf r = RuleQuestion
        { rqRule = r.rlName
        , rqAsk = \known ->
            let body = said known (Set.fromList r.rlExisting) r.rlExists
                real = requires (cx known) Map.empty r.rlSort r.rlValue
                dated = isJust (parts.ptReal r.rlSort (Atom r.rlSymbol))
                proved = Known
                  { knExists = Set.insert r.rlCompanion known.knExists
                  , knReal = if dated then Set.insert r.rlSymbol known.knReal else known.knReal }
                own = if null r.rlParams && null r.rlExisting then Atom r.rlCompanion
                      else SList (Atom r.rlCompanion : map (Atom . fst) r.rlParams <> map (const (Atom "true")) r.rlExisting)
                constants = [ SList [Atom "declare-const", Atom p, s] | (p, s) <- r.rlParams ]
                dates = [ w | (p, s) <- r.rlParams, Just w <- [parts.ptReal s (Atom p)] ]
                facts = map (\w -> SList [Atom "assert", w]) dates
                  <> [ SList [Atom "assert", if null r.rlParams then Atom f else SList (Atom f : map (Atom . fst) r.rlParams)] | Just f <- [r.rlFacts] ]
                script = question known constants facts
                  (SList [Atom "assert", SList [Atom "not", allOf (own : maybeToList real)]])
            in (if follows (map Atom r.rlExisting <> dates) (allOf (body : maybeToList real)) then Nothing else Just script, proved, known)
        }
      made = Apart
        { apClaim = question nothingKnown [] parts.ptFacts (SList [Atom "assert", SList [Atom "not", parts.ptGoal]])
        , apRules = map questionOf rules
        , apExists = \known -> case said known Set.empty parts.ptDefined of
            e | follows [] e -> Nothing
              | otherwise -> Just (question known [] parts.ptFacts (SList [Atom "assert", SList [Atom "not", e]]))
        }
      -- what is known where nothing is asked: is that enough?
      free (known, asked) q = case q.rqAsk known of
        (script, known', _) -> (known', asked || isJust script)
      (known0, any0) = foldl' free (nothingKnown, False) made.apRules
  when (not any0 && isNothing (made.apExists known0)) $ Left "nothing in it can fail"
  pure made
 where
  -- is it no more than what is supposed, and that the dates of the inputs are real?
  follows supposed = \case
    SList (Atom "and" : es) -> all (follows supposed) es
    Atom "true" -> True
    e -> e `elem` supposed || SList [Atom "assert", e] `elem` parts.ptInputs
  factsOf sym byName = let f = "|l4fact_" <> fromMaybe sym (Text.stripPrefix "|l4_" sym) in if Map.member f byName then Just f else Nothing
  companionOf f = ("|l4_" <>) <$> Text.stripPrefix "|l4def_" f

-- | The commands an assertion needs, in order: what it mentions, and what that
-- does. An assertion about a constant is needed where the constant is.
needed :: [SExpr] -> SExpr -> [SExpr]
needed cmds assertion = [ c | (c, k) <- zip cmds keep, k ]
 where
  keep = map wanted cmds
  wanted = \case
    SList (Atom h : Atom f : _) | h `elem` ["define-fun", "declare-const", "declare-fun"] -> Set.member f reached
    SList [Atom "assert", e] -> about e
    _ -> True
  -- an assertion is kept with the first constant or function of the script that
  -- it mentions, so that none that says something of what is asked is dropped
  about e = any (`Set.member` reached) (Set.toList (Set.intersection constants (atoms e)))
  constants = Set.fromList [ f | SList (Atom h : Atom f : _) <- cmds, h `elem` ["declare-const", "declare-fun"] ]
  definitions = Map.fromList [ (f, atoms c) | c@(SList (Atom h : Atom f : _)) <- cmds, h `elem` ["define-fun", "declare-const", "declare-fun"] ]
  reached = grow (Set.intersection (Map.keysSet definitions) (atoms assertion))
  grow known =
    let more = Set.unions (known : [ Set.intersection (Map.keysSet definitions) (Map.findWithDefault Set.empty f definitions) | f <- Set.toList known ])
        -- what the assertions about these constants mention
        said = Set.unions (more : [ Set.intersection (Map.keysSet definitions) as | SList [Atom "assert", e] <- cmds, let as = atoms e, not (Set.null (Set.intersection (Set.intersection constants more) as)) ])
    in if said == known then known else grow said

atoms :: SExpr -> Set Text
atoms = \case
  Atom a -> Set.singleton a
  SList es -> Set.unions (map atoms es)

mentions :: Set Text -> SExpr -> Bool
mentions names = \case
  Atom a -> Set.member a names
  SList es -> any (mentions names) es

-- | All of these, where one that is itself all of several is as if they stood here.
allOf :: [SExpr] -> SExpr
allOf es = case nubOrd (concatMap flat es) of
  [] -> Atom "true"
  [e] -> e
  es' -> SList (Atom "and" : es')
 where
  flat = \case
    SList (Atom "and" : inner) -> concatMap flat inner
    Atom "true" -> []
    e -> [e]

data Cx = Cx
  { cxRules  :: Map Text Rule    -- ^ by companion
  , cxValues :: Map Text Rule    -- ^ by symbol
  , cxKnown  :: Known
  , cxReal   :: SExpr -> SExpr -> Maybe SExpr
  }

-- | Say by what is enough for it that a rule gives a value, wherever the term
-- says so of a rule for which that is known. What comes back implies the term:
-- it is put only in a positive place, one where a stronger thing makes the whole
-- stronger (under @and@ and @or@, what follows from a condition, the two arms of a
-- case), and 'Left' says there is another. The names (does this argument exist?, and
-- the name of a term in which something was put) may stand in such places only too.
strengthen :: Cx -> Set Text -> SExpr -> Either Text SExpr
strengthen cx = go Map.empty
 where
  -- a term in which nothing is put comes back as it was written, so that one that
  -- says nothing of whether a value exists may stand anywhere
  go env names e = (\e' -> if e' == e then e else tidy e') <$> said env names e
  said env names e = case e of
    Atom a | Just r <- known a -> pure (enough env r [] [])
           | otherwise -> pure e
    SList (Atom h : es) | h `elem` ["and", "or"] -> SList . (Atom h :) <$> traverse (go env names) es
    SList [Atom "=>", p, q] -> do
      untouched names p
      q' <- go env names q
      pure (SList [Atom "=>", p, q'])
    SList [Atom "ite", c, p, q] -> do
      untouched names c
      p' <- go env names p
      q' <- go env names q
      pure (SList [Atom "ite", c, p', q'])
    SList [Atom "let", SList bs, b] -> do
      bs' <- for bs \case
        SList [Atom n, v] -> (n, v,) <$> go env names v
        _ -> Left "a let that cannot be read"
      let changed = Set.fromList [ n | (n, v, v') <- bs', v /= v' || mentions names v ]
          bound = Set.fromList [ n | (n, _, _) <- bs' ]
          env' = Map.fromList [ (n, v) | (n, v, _) <- bs', not (Map.member n env) ] <> Map.withoutKeys env bound
      b' <- go env' (Set.union changed (Set.difference names bound)) b
      pure (SList [Atom "let", SList [ SList [Atom n, v'] | (n, _, v') <- bs' ], b'])
    SList (Atom f : es) | Just r <- Map.lookup f cx.cxRules -> do
      let (given, existing) = splitAt (length r.rlParams) es
      for_ given (untouched names)
      existing' <- traverse (go env names) existing
      pure (if isJust (known f) then enough env r given existing' else SList (Atom f : given <> existing'))
    _ -> untouched names e >> pure e
  known f = if Set.member f cx.cxKnown.knExists then Map.lookup f cx.cxRules else Nothing
  untouched names e = when (mentions (Set.union names (Map.keysSet cx.cxRules)) e) $
    Left "whether a value exists is read in a place where it cannot be said by what is enough for it"
  enough env r given existing = allOf (existing <> [ w | (a, (_, s)) <- zip given r.rlParams, Just w <- [requires cx env s a] ])
  tidy = \case
    SList (Atom "and" : es) -> allOf es
    SList (Atom "or" : es) | Atom "true" `elem` es -> Atom "true"
    SList [Atom "=>", _, Atom "true"] -> Atom "true"
    SList [Atom "ite", _, p, q] | p == q -> p
    e -> e

-- | What is enough for a value of this sort to be a real date, or to hold only
-- real ones: nothing for a sort that holds none, and for the value of a rule that
-- is known to give a real one, what is enough for its arguments. The names of
-- local values are read as what they are bound to.
requires :: Cx -> Map Text SExpr -> SExpr -> SExpr -> Maybe SExpr
requires cx env srt e = case cx.cxReal srt e of
  Nothing -> Nothing
  Just plain -> case e of
    Atom a | Just v <- Map.lookup a env -> case requires cx (Map.delete a env) srt v of
               Nothing -> Nothing
               Just _ -> Just plain
           | isMade a -> Nothing
    SList [Atom "ite", c, p, q] -> case (requires cx env srt p, requires cx env srt q) of
      (Nothing, Nothing) -> Nothing
      (p', q') -> Just (SList [Atom "ite", c, fromMaybe (Atom "true") p', fromMaybe (Atom "true") q'])
    SList [Atom "let", bs, b] -> (\b' -> SList [Atom "let", bs, b']) <$> requires cx (forget bs env) srt b
    SList (Atom f : as) | isMade f, Just r <- Map.lookup f cx.cxValues ->
      case [ w | (a, (_, s)) <- zip as r.rlParams, Just w <- [requires cx env s a] ] of
        [] -> Nothing
        ws -> Just (allOf ws)
    _ -> Just plain
 where
  isMade f = Set.member f cx.cxKnown.knReal
  forget bs m = case bs of
    SList ps -> foldl' (\m' -> \case { SList [Atom n, _] -> Map.delete n m'; _ -> m' }) m ps
    _ -> m
