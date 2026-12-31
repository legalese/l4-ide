-- | Which definitions can be trusted to give an answer, so that a proof about
-- them means something.
--
-- @l4 prove@ hands an @#ASSERT@ to a solver, which reasons about a /model/ of
-- the rules: pure functions that always return a value.
-- A rule that does not fit that picture, because evaluating it can raise,
-- loop, read the clock or touch the outside world, can make the model say
-- "this assertion holds at every input" about a program that does something
-- else at some input.
-- So before an assertion is called proved, each rule it reaches is asked
-- whether it is /certified/ safe: total (it returns for every input), pure
-- (no I\/O) and deterministic (the same inputs give the same answer).
--
-- Everything here is a /measurement/ of the module.
-- It produces a list of reasons per rule ('SafetyIssue'), and a rule absent
-- from the answer is certified.
-- The reasons are named by clause, and the clause tags are part of the
-- interface: "L4.Cli.Prove" lets the lowering's own definedness terms stand
-- in for @L1@, @L3@, @L4@ and @TOTAL@, and refuses on every other clause.
--
-- __The wording obligation.__
-- A rule that is not certified is not thereby shown to be partial.
-- Several clauses are refusals to certify (an analysis that was suppressed,
-- a recursion whose termination could not be shown structurally), not proofs
-- of misbehaviour, and their text says "could not be certified", never
-- "is partial".
module L4.Safety
  ( CallGraph
  , buildCallGraph
  , SafetyInput (..)
  , SafetyIssue (..)
  , analyzeSafety
  ) where

import Base
import qualified Base.Text as Text
import Data.Graph (SCC (..), stronglyConnComp)
import qualified Data.Map.Strict as Map
import qualified Data.Set as Set
import Optics (gplate, toListOf)

import L4.Annotation (Anno_ (..), getAnno)
import L4.Desugar (carameliseExpr)
import L4.Parser.SrcSpan (SrcRange (..))
import L4.Syntax
import qualified L4.TypeCheck as TC

------------------------------------------------------------------------
-- The call graph
------------------------------------------------------------------------

-- | Which definitions each definition's body calls, among the definitions of
-- the module.
newtype CallGraph = MkCallGraph
  { cgCallees :: Map Unique (Set Unique)
    -- ^ keyed by CALLER; a recursive definition is its own callee
  }

-- | The call graph of a module's top-level definitions.
-- A call to anything else (a builtin, a definition of another module) is not
-- an edge: see 'analyzeSafety' for what that leaves unseen.
--
-- The bodies are read caramelised, as 'analyzeSafety' reads them: the checker
-- turns @a EQUALS b@ into an application of the builtin @__EQUALS__@, and the
-- two readings must agree about what is a call.
buildCallGraph :: [Decide Resolved] -> CallGraph
buildCallGraph decides =
  MkCallGraph $ Map.fromListWith Set.union
    [ (getUnique (decideResolvedA d), Set.fromList (calledIn (carameliseExpr (decideBodyA d))))
    | d <- decides
    ]
 where
  decideUniques = Set.fromList (map (getUnique . decideResolvedA) decides)
  calledIn body =
    [ u
    | e <- universeExpr body
    , Just f <- [applied e]
    , let u = getUnique f
    , Set.member u decideUniques
    ]
  applied = \case
    App _ f _        -> Just f
    AppNamed _ f _ _ -> Just f
    _                -> Nothing

------------------------------------------------------------------------
-- The safety analysis
------------------------------------------------------------------------

-- | Whether a position is certain to be evaluated ('StrictPos') or only when
-- an enclosing conditional selects it ('LazyPos': a @THEN@\/@ELSE@ arm of an
-- @IF@, a guarded branch of a @BRANCH@, a @CONSIDER@ arm body).
-- Once lazy, always lazy: a strict sub-position of a lazy arm is still only
-- reached when the arm is.
data Strictness = StrictPos | LazyPos
  deriving stock (Eq, Ord, Show)

-- | What the safety analysis needs from the checker and the module, none of
-- which the @Module Resolved@ alone carries.
data SafetyInput = MkSafetyInput
  { siMissingRanges  :: ![SrcRange]
    -- ^ source ranges of the checker's @PatternMatchesMissing@ warnings (L1's
    -- first disjunct).
  , siClauseMatrixRanges :: ![SrcRange]
    -- ^ source ranges (clause-head hulls) of the checker's
    -- @PatternClausesMissing@ warnings: L1's other channel, at the level of
    -- a definition, for multi-clause pattern-matching definitions.
    -- Kept separate from 'siMissingRanges': 'considerIssues' matches those
    -- against CONSIDER ranges, which a clause-head hull would never sit
    -- inside (the desugarer's CONSIDERs are rangeless), so reuse would
    -- silently not fire; and a definition-level check over the SHARED list
    -- would double-report every ordinary partial CONSIDER, whose warning
    -- range also sits inside its definition.
  , siSubst          :: !TC.Substitution
  , siUri            :: !NormalizedUri
  }

-- | One reason a definition could not be certified safe.
data SafetyIssue = MkSafetyIssue
  { safClause :: !Text            -- ^ e.g. @"L3"@, @"PURE"@, @"TERMINATES"@
  , safRange  :: !(Maybe SrcRange)
  , safDetail :: !Text
  }

-- | Certify each definition safe, or collect the clauses that refused.
--
-- The clauses:
--
-- [@L1@] a @CONSIDER@ that can match no arm: the checker reported it
--   non-exhaustive, or its analysis was suppressed (a literal or expression
--   pattern) and it has no @OTHERWISE@; or a multi-clause definition with a
--   clause missing.
-- [@L3@, @L4@] an operation that raises on some operands: division by a
--   divisor that is not a nonzero literal, @MODULO@ of a non-integer,
--   @TO THE POWER OF@, a @SPLIT@ with a delimiter that may be empty.
-- [@L5@, @L6@] @SQRT@, @LN@ and the like outside their domain; a date or
--   time constructor or projection that can raise.
-- [@L7@] @EQUALS@ at a type that contains a function or a @DEONTIC@ type.
-- [@L8@] @AS STRING@ at a type that is not a primitive.
-- [@L12@] @WHERE@\/@LET@ locals that depend on one another in a cycle.
-- [@TERMINATES@] a recursion whose termination could not be shown
--   structurally, or a mutual recursion.
-- [@REFUSE@] a @REFUSE@, directly or through a call.
-- [@PURE@] @FETCH@, @POST@, @ENV@, @JSON DECODE@.
-- [@DETERMINISTIC@] a read of the clock or the timezone.
-- [@TOTAL@] a call to a definition that could not itself be certified,
--   propagated to its callers.
--
-- @TOTAL@ is the GREATEST fixed point over the call graph.
-- The least solution says that @sum@ is total if @sum@ is total, which
-- certifies nothing, and rejects @sum@, @map@, @filter@ and every
-- list-touching definition.
-- It is computed over the call graph's condensation, callees before callers
-- ('stronglyConnComp' emits SCCs reverse topologically sorted, so every
-- component only calls into components already folded).
-- Source order proves nothing here: forward references are legal L4, and a
-- fold in source order would certify any caller defined before its
-- uncertified callee.
-- Within the condensation, a singleton component takes its local clauses plus
-- one @TOTAL@ issue per uncertified callee; a self-loop is discharged (or
-- refused) by the structural termination check; and a cyclic component of
-- size > 1 is MUTUAL recursion, which @TERMINATES@ rejects on every member:
-- a refusal to certify, not a proof of divergence.
--
-- __Known gap, stated rather than glossed__: cross-module callees.
-- The call graph holds the definitions of one module, so a definition of an
-- imported module that is called but not certified is invisible here.
-- @l4 prove@ says so in its report ('L4.Cli.Prove').
--
-- @StackOverflow@ has no syntactic image and is not an independent clause: it
-- is a resource bound.
-- Certification claims definedness for well-founded evaluation, not
-- evaluation under a fixed frame budget.
-- And a reference to an @ASSUME@d term is deliberately NOT partial: reading
-- one raises @Stuck@, but that is the /input/ channel, and counting it would
-- reject every assertion @l4 prove@ exists to decide.
analyzeSafety
  :: SafetyInput
  -> CallGraph
  -> [Decide Resolved]
  -> Map Unique [SafetyIssue]   -- ^ a definition absent from the map is certified safe
analyzeSafety inp cg decides =
  foldl' step Map.empty sccs   -- condensation order: callees before callers
 where
  byUnique = Map.fromList [(getUnique (decideResolvedA d), d) | d <- decides]

  calleesOf :: Unique -> [Unique]
  calleesOf u = Set.toList (Map.findWithDefault Set.empty u cg.cgCallees)

  sccs :: [SCC (Decide Resolved)]
  sccs = stronglyConnComp
    [ (d, u, calleesOf u)
    | d <- decides
    , let u = getUnique (decideResolvedA d)
    ]

  step acc = \case
    AcyclicSCC d  -> record acc d (singleIssues acc d)
    -- a one-member cycle is SELF-recursion; 'selfRecursionIssues' (inside
    -- 'decideIssues') discharges or refuses it structurally
    CyclicSCC [d] -> record acc d (singleIssues acc d)
    CyclicSCC ds  ->
      let cycleUs = Set.fromList [getUnique (decideResolvedA d) | d <- ds]
      in foldl'
           ( \a d ->
               record a d
                 ( decideIssues d
                     <> [mutualIssue cycleUs d]
                     -- callees INSIDE the cycle are excluded: every member
                     -- already carries the TERMINATES issue above, and at
                     -- this point none of them is in @a@ yet
                     <> calleeIssues a cycleUs d
                 )
           )
           acc ds

  record acc d is =
    if null is then acc else Map.insert (getUnique (decideResolvedA d)) is acc

  singleIssues acc d = decideIssues d <> calleeIssues acc Set.empty d

  -- the TOTAL conjunct: @forall c in calls(d). TOTAL(c)@, read off the
  -- accumulator, which the condensation order guarantees already holds every
  -- callee's verdict (minus the exclusions the caller passes)
  calleeIssues :: Map Unique [SafetyIssue] -> Set Unique -> Decide Resolved -> [SafetyIssue]
  calleeIssues acc excluded d =
    [ calleeIssue c (Map.findWithDefault [] c acc)
    | let u = getUnique (decideResolvedA d)
    , c <- calleesOf u
    , c /= u
    , not (Set.member c excluded)
    , Map.member c acc
    ]
   where
    -- The refusal set propagates as a REFUSE clause carrying the callee's own
    -- reason, not as a bare TOTAL clause: the reader of a note on a CALLER
    -- learns which refusal it inherited, and a caller that is uncertified
    -- ONLY because of an inherited refusal is not also reported as
    -- uncertified for totality, so one cause raises one note.
    calleeIssue c is = case [i | i <- is, i.safClause == "REFUSE"] of
      (i : _) ->
        MkSafetyIssue
          { safClause = "REFUSE"
          , safRange  = Nothing
            -- A TRAIL, not a nest. Written as
            -- @calls `f`, which can refuse — calls `g`, which can refuse — <the
            -- author's sentence>@, so a caller three hops from a refusal reads
            -- as a path to it rather than as three levels of parentheses whose
            -- depth grows with the call graph.
          , safDetail =
              "calls `" <> calleeName c <> "`, which can refuse \8212 "
                <> fromMaybe i.safDetail (Text.stripPrefix "refuses: " i.safDetail)
          }
      [] ->
        MkSafetyIssue
          { safClause = "TOTAL"
          , safRange  = Nothing
          , safDetail =
              "calls `" <> calleeName c <> "`, which could not itself be certified total"
          }
    calleeName c = maybe "?" decideNameA (Map.lookup c byUnique)

  -- Mutual recursion is rejected: no structural measure spans a cycle of
  -- definitions. Worded as a refusal to certify, never as a proof.
  mutualIssue :: Set Unique -> Decide Resolved -> SafetyIssue
  mutualIssue cycleUs d =
    MkSafetyIssue
      { safClause = "TERMINATES"
      , safRange  = (getAnno d).range
      , safDetail =
          "mutually recursive with "
            <> Text.intercalate ", "
                 [ "`" <> maybe "?" decideNameA (Map.lookup u' byUnique) <> "`"
                 | u' <- Set.toList (Set.delete (getUnique (decideResolvedA d)) cycleUs)
                 ]
            <> "; mutual recursion could not be certified terminating (there is no \
               \structural measure that spans a cycle of definitions)"
      }

  decideIssues :: Decide Resolved -> [SafetyIssue]
  decideIssues d@(MkDecide dAnn _ _ rawBody) =
    let body = carameliseExpr rawBody
    in
         -- L1, definition-level channel: the checker's clause-matrix warning
         -- for a multi-clause pattern-matching definition. Worded as the
         -- run-time consequence.
         [ MkSafetyIssue "L1" dAnn.range
             "the checker reports this multi-clause definition non-exhaustive \
             \(a clause is missing; NonExhaustivePatterns at run time)"
         | maybe False (\dr -> any (rangeWithin dr) inp.siClauseMatrixRanges) dAnn.range
         ]
         <> selfRecursionIssues d body
         <> walkIssues StrictPos body

  ----------------------------------------------------------------------
  -- LOCALLY-TOTAL, PURE, DETERMINISTIC: one strictness-tracking walk
  ----------------------------------------------------------------------

  -- Partial OPERATIONS (L3–L6) are rejected only in strict positions: an
  -- @IF d EQUALS 0 THEN 0 ELSE n / d@ in ONE definition is accepted (the guard
  -- and the division travel together), and the same division is rejected when
  -- the guard lives in a different definition.
  walkIssues :: Strictness -> Expr Resolved -> [SafetyIssue]
  walkIssues s e = case e of
    -- A REFUSE withdraws certification.
    --
    -- __Position-independent, unlike L3–L6, and that is the point.__ Those
    -- clauses fire only in a strict position because a guard travelling with
    -- the operation makes them safe. A refusal has no such guard: it does not
    -- raise on some inputs, it declines on the ones that reach it, and every
    -- refusal the corpus writes lives in an @OTHERWISE@ arm, a 'LazyPos' here.
    -- Gating this on 'StrictPos' would therefore see none of them.
    Refuse _ msg ->
      [ issue "REFUSE" e ("refuses: " <> refuseMessageText msg) ]
    IfThenElse _ c t f ->
      walkIssues s c <> walkIssues LazyPos t <> walkIssues LazyPos f
    MultiWayIf _ gexprs oth ->
      concat [walkIssues s g <> walkIssues LazyPos b | MkGuardedExpr _ g b <- gexprs]
        <> walkIssues LazyPos oth
    Consider _ scrut brs ->
      considerIssues s e brs
        <> walkIssues s scrut
        <> concat [walkIssues LazyPos body | MkBranch _ _ body <- brs]
    Where _ body decls ->
      localGroupIssues e decls <> walkIssues s body <> concatMap (localIssuesOf s) decls
    LetIn _ decls body ->
      localGroupIssues e decls <> walkIssues s body <> concatMap (localIssuesOf s) decls
    DividedBy _ a b ->
      [ issue "L3" e "a division whose divisor is not a nonzero numeric literal can raise DivisionByZero"
      | s == StrictPos, not (nonzeroLiteral b)
      ]
        <> walkIssues s a <> walkIssues s b
    Modulo _ a b ->
      [issue "L4" e "MODULO can raise NotAnInteger" | s == StrictPos]
        <> walkIssues s a <> walkIssues s b
    Equals _ a b ->
      [ issue "L7" e "EQUALS at a type that contains a function or DEONTIC type raises EqualityOnUnsupportedType"
      | s == StrictPos
      , any (typeHasFunctionComponent . operandType) [a, b]
      ]
        <> walkIssues s a <> walkIssues s b
    AsString _ a ->
      [ issue "L8" e "AS STRING at a non-primitive type raises UserError"
      | s == StrictPos, not (primitiveOperand a)
      ]
        <> walkIssues s a
    App _ f es ->
      builtinAppIssues s e (getUnique f) es
        <> concatMap (walkIssues s) es
    Post _ a b c ->
      issue "PURE" e "POST performs I/O"
        : concatMap (walkIssues s) [a, b, c]
    _ -> concatMap (walkIssues s) (toListOf (gplate @(Expr Resolved)) e)

  builtinAppIssues :: Strictness -> Expr Resolved -> Unique -> [Expr Resolved] -> [SafetyIssue]
  builtinAppIssues s e u es
    | s == StrictPos, u == TC.exponentUnique =
        [issue "L4" e "TO THE POWER OF can produce NaN/Infinity"]
    | s == StrictPos, u == TC.splitUnique
    , not (case es of (_ : delim : _) -> nonEmptyStringLiteral delim; _ -> False) =
        [issue "L4" e "SPLIT with a non-literal or empty delimiter raises at run time"]
    | s == StrictPos, u `elem` [TC.sqrtUnique, TC.lnUnique, TC.log10Unique, TC.asinUnique, TC.acosUnique] =
        [issue "L5" e "SQRT/LN/LOG10/ASIN/ACOS can produce NaN outside their domain"]
    | s == StrictPos
    , u `elem` [TC.dateFromDMYUnique, TC.timeFromHMSUnique, TC.datetimeFromDTZUnique]
    , not (all isLiteralExpr es) =
        [issue "L6" e "a date/time constructor with a non-literal argument can raise UserError"]
    | s == StrictPos, u == TC.datetimeFromTextUnique, not (all isLiteralExpr (drop 1 es)) =
        [issue "L6" e "DATETIME_FROM_TEXT with a non-literal time zone can raise UserError"]
    | s == StrictPos, u `elem` [TC.datetimeDateUnique, TC.datetimeTimeUnique] =
        [issue "L6" e "the DATE/TIME projections off a DATETIME can raise UserError"]
    -- the checker turns FETCH and ENV into applications of builtins, so they
    -- are met here; POST stays an expression of its own, and is met above
    | u == TC.fetchUnique =
        [issue "PURE" e "FETCH performs I/O"]
    | u == TC.envUnique =
        [issue "PURE" e "ENV reads the environment"]
    | u `elem` [TC.todaySerialUnique, TC.nowSerialUnique, TC.currentTimeUnique, TC.timezoneUnique] =
        [issue "DETERMINISTIC" e "reads the clock/timezone, so its answer can differ from one day to the next"]
    | u == TC.jsonDecodeUnique =
        [issue "PURE" e "JSON DECODE can raise UserError"]
    | otherwise = []

  -- L1, both disjuncts, positioned: a CONSIDER in a strict position that the
  -- checker reported missing arms on, OR whose analysis was suppressed (a
  -- literal or expression pattern) and which has no OTHERWISE arm.
  -- The don't-know direction matters: a suppressed analysis emits no warning,
  -- so warnings alone cannot certify.
  considerIssues :: Strictness -> Expr Resolved -> [Branch Resolved] -> [SafetyIssue]
  considerIssues s whole brs
    | s /= StrictPos = []
    | reportedMissing =
        [issue "L1" whole "the checker reports this CONSIDER non-exhaustive (NonExhaustivePatterns at run time)"]
    | suppressed && not hasOtherwise =
        [issue "L1" whole "this CONSIDER's exhaustiveness analysis was suppressed (opaque or literal patterns) and it has no OTHERWISE arm, so it could not be certified total"]
    | otherwise = []
   where
    mrange = (getAnno whole).range
    reportedMissing = case mrange of
      Nothing -> False
      Just r  -> any (rangeWithin r) inp.siMissingRanges
    suppressed = any branchOpaque brs
    hasOtherwise = any (\(MkBranch _ lhs _) -> case lhs of Otherwise _ -> True; When _ _ -> False) brs
    branchOpaque (MkBranch _ lhs _) = case lhs of
      Otherwise _ -> False
      When _ p    -> patOpaque p
    patOpaque = \case
      PatLit {}       -> True
      PatExpr {}      -> True
      PatVar {}       -> False
      PatApp _ _ ps   -> any patOpaque ps
      PatCons _ a b   -> patOpaque a || patOpaque b

  -- A checker warning attributed to this CONSIDER: its range sits inside the
  -- CONSIDER's own range, in the same module.
  rangeWithin :: SrcRange -> SrcRange -> Bool
  rangeWithin outer r =
    r.moduleUri == outer.moduleUri
      && r.start >= outer.start
      && r.end <= outer.end

  -- L12: WHERE/LET locals whose right-hand sides form a dependency cycle
  -- among themselves force a BlackholeForced.
  localGroupIssues :: Expr Resolved -> [LocalDecl Resolved] -> [SafetyIssue]
  localGroupIssues whole decls =
    [ issue "L12" whole "the WHERE/LET locals form a dependency cycle among themselves (BlackholeForced)"
    | hasCycle
    ]
   where
    locals =
      [ (getUnique n, refsOf b)
      | LocalDecide _ (MkDecide _ _ (MkAppForm _ n _ _) b) <- decls
      ]
    localSet = Set.fromList (map fst locals)
    refsOf b = Set.fromList
      [ getUnique r
      | r@Ref {} <- toList b
      , Set.member (getUnique r) localSet
      ]
    edges = Map.fromList locals
    hasCycle = any (dfs Set.empty) (map fst locals)
     where
      dfs path n
        | Set.member n path = True
        | otherwise =
            any (dfs (Set.insert n path))
              (Set.toList (Map.findWithDefault Set.empty n edges))

  localIssuesOf :: Strictness -> LocalDecl Resolved -> [SafetyIssue]
  localIssuesOf s = \case
    LocalDecide _ (MkDecide _ _ _ b) -> walkIssues s (carameliseExpr b)
    LocalAssume _ _                  -> []

  ----------------------------------------------------------------------
  -- TERMINATES: the structural check
  ----------------------------------------------------------------------

  -- A self-recursive @f@ structurally terminates if there is a parameter
  -- position @k@ such that every recursive call passes, in position @k@, a
  -- variable bound by a @FOLLOWED BY@ pattern of a @CONSIDER@ whose scrutinee
  -- is transitively parameter @k@. That certifies @foldr@\/@map@\/@filter@\/
  -- @sum@ and the shape of a function that folds a list automatically;
  -- @NUMBER@-measure recursion (@f (n - 1)@) is rejected, which is a
  -- don't-know, not a proof of divergence, and the wording says so.
  selfRecursionIssues :: Decide Resolved -> Expr Resolved -> [SafetyIssue]
  selfRecursionIssues d body
    | null selfCalls = []
    | structurallyTerminates = []
    | otherwise =
        [ MkSafetyIssue "TERMINATES" (getAnno d).range
            "self-recursion could not be certified structurally terminating (no parameter position decreases through a FOLLOWED BY pattern on every recursive call)"
        ]
   where
    selfU = getUnique (decideResolvedA d)
    -- The positions of a call's arguments, which hold the value arguments
    -- only: a type parameter (@a IS A TYPE@) is a binder of the @GIVEN@ with
    -- no argument, so counting it would shift every position by one and match
    -- each argument with the parameter after the one it is passed to.
    params = [ p | (p, mty) <- decideParams d, not (isTypeParameter mty) ]
    isTypeParameter = \ case
      Just (Type _) -> True
      _             -> False

    allExprs = universeExpr body

    selfCalls =
      [es | App _ f es <- allExprs, getUnique f == selfU]

    structurallyTerminates = any positionOk (zip [0 :: Int ..] params)

    positionOk (k, p) = all (argDecreases k) selfCalls
     where
      -- S grows to a fixpoint: the parameter itself, then the TAIL binders of
      -- every CONSIDER whose scrutinee is already in S (recursing on the tail
      -- of a tail is still a decrease).
      decreasing = grow (Set.singleton (getUnique p))
      grow s =
        let s' = Set.union s (Set.fromList (tailBindersOf s))
        in if Set.size s' == Set.size s then s else grow s'
      tailBindersOf s =
        [ getUnique tb
        | Consider _ scrut brs <- allExprs
        , Just su <- [scrutVar scrut]
        , Set.member su s
        , MkBranch _ (When _ (PatCons _ _ tailPat)) _ <- brs
        , tb <- patBinders tailPat
        ]
      argDecreases k' es = case drop k' es of
        (App _ v [] : _) ->
          Set.member (getUnique v) (Set.delete (getUnique p) decreasing)
        _ -> False

    scrutVar = \case
      App _ v [] -> Just (getUnique v)
      _          -> Nothing

    patBinders = \case
      PatVar _ n     -> [n]
      PatApp _ _ ps  -> concatMap patBinders ps
      PatCons _ a b  -> patBinders a <> patBinders b
      PatExpr _ _    -> []
      PatLit _ _     -> []

  ----------------------------------------------------------------------
  -- Type plumbing
  ----------------------------------------------------------------------

  operandType :: Expr Resolved -> Maybe (Type' Resolved)
  operandType e = case (getAnno e).extra.resolvedInfo of
    Just (TypeInfo ty _) -> Just (TC.applyFinalSubstitution inp.siSubst inp.siUri ty)
    _                    -> Nothing

  primitiveOperand :: Expr Resolved -> Bool
  primitiveOperand e = case operandType e of
    Just (TyApp _ r []) ->
      getUnique r `elem`
        [ TC.numberUnique, TC.stringUnique, TC.booleanUnique
        , TC.dateUnique, TC.timeUnique, TC.datetimeUnique
        ]
    _ -> False

  -- L7's walk: a function or DEONTIC type anywhere in a type's arguments.
  -- It does not look inside the fields of a declared record, so a record with
  -- a function field is not caught here; @l4 prove@ cannot lower such a
  -- record in the first place, because it refuses a function-typed value.
  typeHasFunctionComponent :: Maybe (Type' Resolved) -> Bool
  typeHasFunctionComponent = maybe False go
   where
    go = \case
      Fun {} -> True
      TyApp _ r ts -> getUnique r == TC.contractUnique || any go ts
      Forall _ _ ty -> go ty
      _ -> False

  nonzeroLiteral :: Expr Resolved -> Bool
  nonzeroLiteral = \case
    Lit _ (NumericLit _ r) -> r /= 0
    _                      -> False

  nonEmptyStringLiteral :: Expr Resolved -> Bool
  nonEmptyStringLiteral = \case
    Lit _ (StringLit _ t) -> not (Text.null t)
    _                     -> False

  isLiteralExpr :: Expr Resolved -> Bool
  isLiteralExpr = \case
    Lit _ _ -> True
    _       -> False

  issue :: Text -> Expr Resolved -> Text -> SafetyIssue
  issue clause e detail = MkSafetyIssue clause (getAnno e).range detail

-- | A @REFUSE@\'s message, as a note says it.
--
-- The type checker requires a STRING literal, so the second arm is
-- unreachable from a module that type-checks. It exists so that relaxing the
-- grammar later degrades to a placeholder rather than to a partial function.
refuseMessageText :: Expr Resolved -> Text
refuseMessageText = \case
  Lit _ (StringLit _ t) -> t
  _                     -> "(a refusal message this analysis could not read)"

-- | Every expression node, the node itself included.
universeExpr :: Expr Resolved -> [Expr Resolved]
universeExpr e = e : concatMap universeExpr (toListOf (gplate @(Expr Resolved)) e)

------------------------------------------------------------------------
-- Shared helpers
------------------------------------------------------------------------

-- | A definition's @GIVEN@ binders with their declared types, positional.
decideParams :: Decide Resolved -> [(Resolved, Maybe (Type' Resolved))]
decideParams (MkDecide _ (MkTypeSig _ (MkGivenSig _ otns) _) _ _) =
  [(n, mty) | MkOptionallyTypedName _ n mty <- otns]

decideResolvedA :: Decide Resolved -> Resolved
decideResolvedA (MkDecide _ _ (MkAppForm _ n _ _) _) = n

decideNameA :: Decide Resolved -> Text
decideNameA = nameToText . getOriginal . decideResolvedA

decideBodyA :: Decide Resolved -> Expr Resolved
decideBodyA (MkDecide _ _ _ b) = b
