-- | Lower one @#ASSERT@ to an SMT-LIB2 proof obligation for @l4 prove@
-- (VERIFICATION-BACKEND-LOWERING-SPEC, Phase 1).
--
-- == The fragment (R-V7)
--
-- @BOOLEAN@ is @Bool@ and @NUMBER@ is @Real@, which is faithful rather than
-- approximate because an L4 number is an exact rational. A @DECLARE@d record or
-- enumeration (not parametric, not opaque) is an SMT datatype. A @DECIDE@ the
-- assertion reaches, in this module or an imported one, is a @define-fun@, so
-- the solver unfolds the call graph (R-V2). @MODULO@ is floor-modulo and
-- @ROUND@ is banker's rounding, both exact through @to_int@, because those are
-- the evaluator's conventions and SMT-LIB's own @mod@ and @to_int@ are neither.
-- @MAYBE@ of a sort it reads is a datatype of @NOTHING@ and @JUST@ of a value, one
-- for each sort it is asked of ('maybeSort'), and so is each instance of a type of the
-- user's that takes parameters ('parametricSort'); a rule defined for any type is read
-- at each type a call gives it ('callPolymorphic').
-- Everything else is refused BY NAME ('Refusal'), and the refusal is the
-- @unknown (out of fragment: …)@ verdict R-V8 asks for: strings, lists,
-- transcendental functions, recursion, lambdas,
-- local definitions with parameters, and anything regulative.
--
-- == Dates
--
-- A @DATE@ is a day, a month and a year, as one datatype, so that a date inside
-- a record, or returned by a rule, is a single term. Its three fields are
-- whole numbers (SMT @Int@), read as Reals where a rule reads them ('dayField'
-- and the other accessors do the cast). What the script says of a date itself
-- (that it is a real one, and the order of two) is said of the Ints, never
-- through the casts, and where a script reaches a date, a FLOOR of a quotient by
-- a whole number, and a MODULO by one, are written in the Ints too where the
-- number is a literal or a name for one ('positiveIntegerConstant'). As the
-- scripts were written before, saying what a date is and the order of two through
-- @to_real@, and such a quotient as @to_int@, z3 4.8.12, the one Ubuntu 24.04
-- packages, gave no answer in 60 s on six of the date fixtures' obligation
-- scripts and took 10.7 s on a seventh; written as now, it settled every script
-- of the date fixtures there then in at most 0.2 s (measured 2026-12-18, on the
-- arm64 build of that package; the fixtures that read day numbers came after, and
-- their longest script took 0.57 s of CPU time on it, measured later the same day:
-- item 8 of the amendment of 2026-12-18 to R-V7 of the verification spec has the
-- table).
-- The evaluator
-- accepts every whole number as a year (@DATE_FROM_DMY 1 1 -5000@ is a date),
-- so the encoding bounds none: a bound would turn an assertion that is false at
-- a year before 1 into a proof. Every date the solver is free to choose, as an
-- input or as a field of one at any depth, is made a real one ('wfDate': whole
-- numbers, a month from 1 to 12, a day that month has in that year by the
-- Gregorian rule), and @DATE_FROM_DMY@ is defined only where its three
-- arguments are whole numbers that make a date, as the evaluator's is, so a
-- point where it raises is a counterexample like any other.
-- Dates are ordered by (year, month, day), which is the evaluator's order
-- ('compareOp'). The triple stays a date's primary form, and a day number is
-- introduced only where a rule does day arithmetic: @DATE_SERIAL@ is a function
-- of a date and @DATE_FROM_SERIAL@ of a day number, two UNINTERPRETED functions
-- about which a script states what the calendar satisfies ('dayNumberDeclarations'
-- says what, and why that is sound however many times, and at whatever
-- arguments, a rule that reads one is called). Two dates are still compared
-- field by field, with no day number, where both operands of a comparison are
-- day numbers of dates ('dayNumberOperands'). The clock, text read as a date and
-- the ledger's questions are refused by name ('dateRefusals').
-- A year window is NOT used: the evaluator has no first or last year, and nothing
-- here bounds the dates a solver may choose, so nothing here prints a window. If one
-- is ever added, every result obtained under it must print it, whether or not a
-- flag asked for it (Meng's ruling of 2026-12-17 13:34Z on an override flag, with
-- that condition decided by Claude 2026-12-18, pending review: see R-V7 of the
-- verification spec).
-- The library's @Date day month year@ is lowered in closed form where it and every
-- definition it reaches are the library's: each has the library's printed text, and
-- each name in it is bound to a binder it defines itself, to a definition checked in
-- turn or to a builtin on a fixed list ('isLibraryDate'): its own body calls a rule
-- that calls itself. Any other @Date@ is read as it is
-- written, as a rule is: a refusal as recursion if it still reaches that rule, and
-- as written if it does not.
-- A REFUSE of a sort this module reads (the library's @YMD@ has one, for a DATE, and so
-- can a rule of the user's) is a point where the question is not defined, and a solver's
-- model there is reported @unknown@, and not @refuted@ ('L4.Cli.Prove'): see "Refusals"
-- below.
-- @l4 prove@ reads a DATE and a day number. The lowering that @l4 coverage@ and the Catala
-- witness gate share ('lowerAtoms') is asked which of the two it may read ('AtomDates'): @l4
-- coverage@ reads a DATE, and the Catala witness gate refuses it, so that what it reports does not
-- move. Neither reads a day number (@DATE_SERIAL@ outside the comparison of two dates, @DATE_FROM_SERIAL@,
-- the library's @Date@ and so its @YMD@): each is refused by name, as it was. Where @l4 coverage@
-- reads a DATE, the script says what @l4 prove@'s says of one (every date the solver chooses is a
-- real one, a FLOOR and a MODULO by a literal are written in the Ints, the sample points include the
-- dates a rule writes), and no more: a script of @l4 coverage@ holds none of the symbols that
-- 'dayNumberDeclarations' declares.
--
-- == Refusals
--
-- A @REFUSE@ is a point where the question is not decided. It is lowered as a term
-- that is not defined, as a division by zero is ('refusedTerm'), so everything that
-- makes the lowering of a division lazy makes a REFUSE lazy too: a REFUSE in a branch
-- not taken, in the operand of @AND@, @OR@ or @IMPLIES@ that is not evaluated, or in a
-- local nothing uses, does not make the assertion undefined. Its value is the
-- placeholder of its sort ('placeholderOf'), which no verdict can see: the goal sent
-- to the solver is @not (defined and holds)@, and the placeholder reaches the goal only
-- where @defined@ is false. The placeholder of a datatype with fields is one constant of
-- the preamble, named where it is used. A REFUSE arm of an IF, BRANCH or CONSIDER that
-- takes the sort of an arm built by a known constructor stands in its place as that
-- constructor with its head not reached ('deadLike'), so that the other arm's fields
-- keep their own definedness. The checker types a REFUSE with a variable its context
-- fixes and does not keep it, so the term has a pending sort ('Pending') that joins
-- with any sort ('asSort', 'unifyTwo', 'unifyAll'); where nothing fixes it the lowering
-- refuses by name. A model at which the assertion is not defined is replayed, and the
-- evaluator's refusal there is reported @unknown@, where its raising is @refuted@.
-- @l4 coverage@ and the Catala witness gate ('lowerAtoms') refuse a REFUSE as they did
-- ('lsAtoms').
--
-- == Definedness
--
-- L4 raises where SMT-LIB is total (@x / 0@ is just some real to a solver), so
-- every lowered term carries a second, Boolean term saying whether evaluation
-- of it would raise. @AND@, @OR@ and @IMPLIES@ short-circuit left to right, and
-- the definedness of each follows that order. A call is call-by-name, which is
-- what L4's laziness amounts to for pure code: every @define-fun@ has a
-- companion over the same parameters plus one @Bool@ per parameter (that
-- argument's definedness), consulted only where the body reads the parameter.
-- The goal sent to the solver is @not (defined and holds)@, so a point at which
-- the assertion RAISES is a counterexample too, and the evaluator's replay of
-- it is expected to raise.
--
-- A field read straight out of a constructor needs only that field defined,
-- as in L4. A record that reaches a projection any other way (passed to
-- another rule, say) is treated as if every field were read: a record built
-- from an argument that raises is undefined there even when nothing reads that
-- field. That can only make the encoding report a counterexample the
-- evaluator rejects, which R-V5's replay reports loudly as an encoding defect;
-- it cannot hide one.
module L4.Prove.Lower
  ( ProveEnv
  , mkProveEnv
  , Sort (..)
  , FreeVar (..)
  , CtorDef (..)
  , Obligation (..)
  , lowerObligation
  , lowerSatisfiable
  , AtomSpace (..)
  , AtomDates (..)
  , AtomForm (..)
  , lowerAtoms
  , assumesReadBy
  , liftModelValue
  , ModelError (..)
  , modelErrorText
  , exactValue
  , sampleValues
  , SampleValue (..)
  , usableConstructorNumbers
  , proofSamples
  , proofSampleValues
  , tooLargeConstructors
  , goalSymbol
  , definedSymbol
  , sameSymbol
  , normalisedText
  , proveDecides
  , libraryDatesOf
  , libraryDateBuiltins
  , libraryDatesBuiltinsUsed
  , libraryDateDefinitions
  , normalisedDefinition
  ) where

import Base
import Control.Applicative ((<|>))
import qualified Data.IntSet as IntSet
import qualified Data.Map.Lazy as MapLazy
import qualified Data.Map.Strict as Map
import qualified Data.Sequence as Seq
import qualified Data.Set as Set
import Data.Char (isSpace)
import Data.Ord (comparing)
import Data.Ratio (denominator, numerator)
import qualified Data.Text as Text
import Optics (gplate, toListOf)

import L4.Elaborate (elaborateExprs, elaborateUpdates)
import L4.Print (prettyLayout)
import L4.Prove.Sample
import L4.Prove.Smt
import L4.Syntax
import L4.TypeCheck.Types (CheckEntity (..), EntityInfo)
import qualified L4.TypeCheck.Environment as TC
import L4.Annotation (emptyAnno)

----------------------------------------------------------------------------
-- What the lowering can see
----------------------------------------------------------------------------

-- | The definitions an obligation may reach: the module's own and every
-- imported module's, keyed by 'Unique'.
data ProveEnv = ProveEnv
  { peDecides  :: !(Map Unique (Decide Resolved))
  , peAssumes  :: !(Map Unique (Assume Resolved))
  , peTypes    :: !(Map Unique (Declare Resolved))
  , peCtors    :: !(Map Unique (Unique, Resolved, [Type' Resolved]))
    -- ^ constructor → its type, itself, and its fields' types
  , peSels     :: !(Map Unique (Unique, Unique, Int))
    -- ^ field selector → its type, its constructor, and its position
  , peEntities :: !EntityInfo
  , peDateLibrary :: !(Set Unique)
    -- ^ the definitions that are the library's @Date day month year@, with every
    -- definition it reaches the library's own ('isLibraryDate')
  , peOwnOperators :: Set Text
    -- ^ the operators that the ladder diagram reads back by name ('readBackOperator') of which the
    -- modules define something harmful ('ownOperators'). Lazy, so that an
    -- environment that is not asked pays nothing, and then built once.
  }

-- | The definitions of an environment, the outermost @Decide@s of its modules
-- ('foldTopLevelDecides', see 'resolvesToKnown' for what that takes). For the
-- tests of the recognition of the library's @Date@.
proveDecides :: ProveEnv -> Map Unique (Decide Resolved)
proveDecides env = env.peDecides

-- | The heads of the definitions among these that are the library's @Date day
-- month year@ ('isLibraryDate'). For the tests, which rewrite a definition and
-- ask whether it is still recognised.
libraryDatesOf :: Map Unique (Decide Resolved) -> Set Unique
libraryDatesOf decides = Set.fromList
  [ getUnique r
  | d@(MkDecide _ _ (MkAppForm _ r [_, _, _] _) _) <- Map.elems decides
  , nameOf r == "Date"
  , isLibraryDate decides d
  ]

-- | The names of the operators that 'carameliseNode' reads back ('readBackOperator') of which the
-- modules of the environment define something that is not harmless: where one is, the ladder
-- diagram's read-back nodes of that operator are refused where a date is read, in the places that
-- 'refuseOwnOperator' lists.
--
-- For the four orders (@__GEQ__@, @__LEQ__@, @__LT__@, @__GT__@) and @__EQUALS__@, which the lowering
-- reads at the sort of dates, a defining occurrence of the name is harmless only if it is a top-level
-- definition of two parameters (the type parameters it takes, as in @GIVEN a IS A TYPE@, are not
-- parameters here) and
--
-- * for an order, its body is exactly the same comparison of the day numbers of its two parameters, in
--   order, as the library's @Day a AT LEAST Day b@ ('dayNumberOfIn'; the library's own four are, so a
--   file that imports @daydate@ and defines no other has none, and a copy of one in a file is the
--   same), or
-- * for any of the five, one of its two parameters has a declared type that cannot be a date
--   ('typeMayBeDate': a number, a record, @MAYBE NUMBER@, a TIME, @SET OF a@; the prelude's four orders
--   over @MAYBE NUMBER@, its @__EQUALS__@ over @SET OF a@, and the four of @time@ and @datetime@ are such), so
--   the checker cannot have chosen it for two dates.
--
-- A parameter with no declared type and a type that is not known may be a date, a synonym that takes
-- no arguments counts by what it names (@DECLARE Money IS A NUMBER@ cannot be one, a synonym of
-- a record cannot, one of a DATE can), and a synonym that takes arguments (@DECLARE Const a IS A
-- NUMBER@, over @Const OF DATE@) is taken to be possibly a date whatever it stands for.
--
-- For the other operators (@__PLUS__@, @__MINUS__@, @__TIMES__@, @__DIVIDE__@, @__MODULO__@, @__AND__@,
-- @__OR__@, @__IMPLIES__@, @__CONS__@, @__NOT__@) only a defining occurrence that is not a top-level
-- definition counts, and a top-level definition of any number of parameters is left alone: the
-- checker reports a top-level definition for the built-in sorts as ambiguous with the built-in
-- one, a top-level definition for anything else is lowered as the built-in's node and refused
-- there (arithmetic on a non-NUMBER, a non-BOOLEAN condition), and the libraries define
-- @__PLUS__@ and @__MINUS__@ over DATE and over @SET OF a@, and @__MINUS__@ over TIME, at the top level.
--
-- Every other defining occurrence of an order or of @__EQUALS__@ counts, whatever its type, because its
-- types are not read, and so does one of any of the names that is not a top-level definition. They are
-- found by walking every module (@toList@ over the 'Module' gives each 'Resolved' in it,
-- and a 'Def' of one of the names is a defining occurrence), so it does not matter which form binds
-- the name; a local of a WHERE or a LET, a lambda, a parameter and a pattern are each pinned in
-- 'ProveSmtSpec'.
--
-- (Decided by Claude 2026-12-19, pending Meng's review: a refusal by name from the defining
-- occurrences of the name, over reading the overload from the checker, which does not keep it in the
-- tree, and over a reading of the forms a definition may take, which a re-attack showed to be
-- incomplete. The parameter test is kept for a top-level definition of two parameters because
-- without it a file that imports the prelude, as 52 of the 61 files under jl4/examples that write
-- @IS A DATE@ do, would have every comparison of dates refused; 'ProveSmtSpec' pins both directions
-- and @coverage-dates/prelude-ladder.l4@ pins the prelude's case.)
ownOperators :: [Module Resolved] -> Map Unique (Declare Resolved) -> Map Unique (Decide Resolved) -> Set Text
ownOperators mods types decides = Set.fromList
  [ name
  | (name, calendar) <- judged <> [ (n, Nothing) | n <- others ]
  , any (not . harmless name calendar) (definitionsOf name)
  ]
 where
  -- the operators read at the sort of dates, and for an order the built-in comparison of numbers
  -- that the calendar's is made of
  judged =
    [ ("__GEQ__", Just TC.geqNumberUnique), ("__LEQ__", Just TC.leqNumberUnique)
    , ("__LT__", Just TC.ltNumberUnique), ("__GT__", Just TC.gtNumberUnique)
    , ("__EQUALS__", Nothing) ]
  -- the other operators that 'readBackOperator' knows
  others =
    [ "__PLUS__", "__MINUS__", "__TIMES__", "__DIVIDE__", "__MODULO__", "__AND__", "__OR__"
    , "__IMPLIES__", "__CONS__", "__NOT__" ]
  -- every defining occurrence of each of the names, in every module, once
  defining = nubOrdOn getUnique
    [ r | m <- mods, r@(Def _ _) <- toList m, nameOf r `elem` (map fst judged <> others) ]
  definitionsOf name = [ r | r <- defining, nameOf r == name ]
  harmless name calendar r
    | name `elem` others = Map.member (getUnique r) decides
    | otherwise = case Map.lookup (getUnique r) decides of
        Just (MkDecide _ (MkTypeSig _ (MkGivenSig _ givens) _) (MkAppForm _ _ args _) body)
          | [a, b] <- [ ty | MkOptionallyTypedName _ _ ty _ <- givens, not (isKind ty) ] ->
              not (maybeDate a && maybeDate b)
                || (case (calendar, drop (length args - 2) args) of
                      (Just numberUnique, [p1, p2]) -> calendarOrder name numberUnique p1 p2 body
                      _ -> False)
        _ -> False
  isKind = \case Just (Type _) -> True; _ -> False
  -- a parameter that is not declared may be a date
  maybeDate = maybe True typeMayBeDate
  typeMayBeDate = \case
    TyApp _ r args
      | u == TC.dateUnique -> True
      | null args, u `elem` [TC.numberUnique, TC.booleanUnique, TC.stringUnique, TC.timeUnique, TC.datetimeUnique] -> False
      | Just (MkDeclare _ _ _ (SynonymDecl _ t)) <- Map.lookup u types -> not (null args) || typeMayBeDate t
      | Just _ <- Map.lookup u types -> False   -- a record, an enumeration, an opaque type
      | null args -> True                       -- a type that is not known
      | otherwise -> False                      -- a type applied to arguments: MAYBE NUMBER, SET OF a
      where u = getUnique r
    _ -> True
  calendarOrder name numberUnique p1 p2 body = case comparison name numberUnique body of
    Just (x, y)
      | Just (App _ q1 []) <- dayNumberOfIn decides x, getUnique q1 == getUnique p1
      , Just (App _ q2 []) <- dayNumberOfIn decides y, getUnique q2 == getUnique p2 -> True
    _ -> False
  -- the comparison of the same name, as a call of its built-in over numbers or as its node
  comparison name numberUnique = \case
    App _ g [x, y] | getUnique g == numberUnique -> Just (x, y)
    Geq _ x y | name == "__GEQ__" -> Just (x, y)
    Leq _ x y | name == "__LEQ__" -> Just (x, y)
    Lt _ x y | name == "__LT__" -> Just (x, y)
    Gt _ x y | name == "__GT__" -> Just (x, y)
    _ -> Nothing

-- | The date that an expression is the day number of: @DATE_SERIAL x@, or a call of any rule whose
-- body is exactly @DATE_SERIAL@ of its one parameter, gives @x@ ('dayNumberOperands').
dayNumberOfIn :: Map Unique (Decide Resolved) -> Expr Resolved -> Maybe (Expr Resolved)
dayNumberOfIn decides = \case
  App _ f [x]
    | getUnique f == TC.dateSerialUnique -> Just x
    | Just (MkDecide _ _ (MkAppForm _ _ [p] _) (App _ g [App _ q []])) <- Map.lookup (getUnique f) decides
    , getUnique g == TC.dateSerialUnique, getUnique q == getUnique p -> Just x
  _ -> Nothing

-- | The builtins that the library's five definitions refer to, found in the
-- definitions of these, so empty where none is recognised. 'libraryDateBuiltins'
-- is what they are claimed to be, and a test compares the two.
libraryDatesBuiltinsUsed :: Map Unique (Decide Resolved) -> Set Unique
libraryDatesBuiltinsUsed decides = Set.unions
  [ used
  | d@(MkDecide _ _ (MkAppForm _ r [_, _, _] _) _) <- Map.elems decides
  , nameOf r == "Date"
  , Just used <- [libraryDateBuiltinsUsed decides d]
  ]

-- A record update is elaborated first, so that it is read as the construction
-- it means (RECORD-UPDATE-SPEC R3.1); 'lowerObligation' and 'lowerAtoms' do the
-- same to the expressions they are given.
mkProveEnv :: [Module Resolved] -> EntityInfo -> ProveEnv
mkProveEnv mods0 entities = ProveEnv
  { peDecides = decides
  , peAssumes = Map.fromList
      [ (getUnique r, a)
      | m <- mods
      , a@(MkAssume _ _ (MkAppForm _ r _ _) _ _) <- _foldNodeType (: []) m
      ]
  , peTypes = Map.fromList [ (getUnique r, d) | (r, d) <- declares ]
  , peCtors = Map.fromList
      [ (getUnique c, (getUnique t, c, [ ty | MkTypedName _ _ ty _ _ <- fs ]))
      | (t, c, fs) <- ctors
      ]
  , peSels = Map.fromList
      [ (getUnique f, (getUnique t, getUnique c, i))
      | (t, c, fs) <- ctors
      , (i, MkTypedName _ f _ _ Nothing) <- zip [0 ..] fs
      ]
  , peEntities = entities
  , peDateLibrary = libraryDatesOf decides
  , peOwnOperators = ownOperators mods (Map.fromList [ (getUnique r, d) | (r, d) <- declares ]) decides
  }
 where
  mods = map elaborateUpdates mods0
  decides = Map.fromList
    [ (getUnique r, d)
    | m <- mods
    , d@(MkDecide _ _ (MkAppForm _ r _ _) _) <- foldTopLevelDecides (: []) m
    ]
  declares =
    [ (r, d)
    | m <- mods
    , d@(MkDeclare _ _ (MkAppForm _ r _ _) _) <- _foldNodeType (: []) m
    ]
  ctors =
    [ (t, c, fs)
    | (t, MkDeclare _ _ _ td) <- declares
    , (c, fs) <- case td of
        RecordDecl _ mc fs -> [(fromMaybe t mc, fs)]
        EnumDecl _ cds     -> [ (c, fs) | MkConDecl _ c fs <- cds ]
        _                  -> []
    ]

-- | The module-level @ASSUME@s (section @GIVEN@ binders among them) that an
-- expression reads, through every definition it reaches. This is R-V3's
-- syntactic handle: an @#ASSERT@ is a proof obligation because of what it
-- reads, not because evaluating it happened to get stuck.
assumesReadBy :: ProveEnv -> Expr Resolved -> [Unique]
assumesReadBy env e0 = go Set.empty Set.empty [e0] []
 where
  go _ _ [] acc = reverse acc
  go seenD seenA (e : es) acc =
    let refs = [ getUnique r | r <- toList e ]
        newA = [ u | u <- refs, Map.member u env.peAssumes, not (Set.member u seenA) ]
        newD = nubOrd [ u | u <- refs, Map.member u env.peDecides, not (Set.member u seenD) ]
        bodies = [ b | u <- newD, Just (MkDecide _ _ _ b) <- [Map.lookup u env.peDecides] ]
    in go (seenD <> Set.fromList newD) (seenA <> Set.fromList newA) (es <> bodies) (reverse (nubOrd newA) <> acc)

----------------------------------------------------------------------------
-- What an obligation is
----------------------------------------------------------------------------

data Sort = SBool | SReal | SDate | SData !Unique | SPending !Pending
  deriving stock (Eq, Ord, Show)

-- | What the datatype made for an instance of a type that takes a parameter is.
-- Each instance is a datatype of its own, under a 'Unique' of sort @p@ (which no
-- other part of L4 makes) and a number, so that it cannot be a user type's: a
-- @MAYBE NUMBER@ and a @MAYBE DATE@ are two sorts, and so are @Pair NUMBER BOOLEAN@
-- and @Pair BOOLEAN NUMBER@.
-- (Decided by Claude 2026-12-18, pending Meng's review: the key, which is the
-- parameters' sorts, and not the type's name or a hash of it, which can clash.)
data InstInfo
  = InstMaybe !Sort
  | InstApplied !Unique ![Sort]
  deriving stock (Eq, Ord, Show)

-- | The sort of a term whose sort its own text does not say, which the position
-- it is in does. Only a 'Term' has one: no input, no field of a datatype and no
-- parameter ever does, and one that is left when the lowering is done is a refusal
-- by name ('mentionsPending'), never a script.
--
-- A @REFUSE@ has no sort of its own (the checker types it with a fresh variable
-- that its context fixes, and leaves that variable out of the tree), and so is the
-- term of the sort 'PRefused', which becomes any sort a sibling, an operand or a
-- declared type asks for ('asSort'). Its value is then the placeholder of that sort
-- ('placeholderOf').
-- (Decided by Claude 2026-12-18, pending Meng's review: a sort that joins with any
-- other, as the sort of a REFUSE, over the sort the rule's declared type gives
-- alone, which a REFUSE inside an IF, an operand or a record field does not have.)
--
-- A constructor with no fields of a type that takes a parameter (@NOTHING@, and an
-- option of a user's @DECLARE Option a@ that holds nothing) is the same: its type is
-- an instance of that type, which its context fixes (the other arm of an IF, the other
-- side of an EQUALS, the declared type of a rule or of a field), and it is the term of
-- the sort 'PCtor' of the type until one does. A pending sort joins with another
-- pending sort ('PRefused' with 'PCtor' is 'PCtor': a REFUSE of an instance is the
-- placeholder of that instance, which is found when its sort is), and a 'PCtor'
-- joins with an instance of its type only; 'PRefused' with any sort.
data Pending = PRefused | PCtor !Unique
  deriving stock (Eq, Ord, Show)

-- | A free variable of the obligation: one @ASSUME@ the assertion reads.
data FreeVar = FreeVar
  { fvUnique :: !Unique
  , fvName   :: !Text
  , fvSort   :: !Sort
  , fvSymbol :: !Text
  }
  deriving stock (Eq, Show)

data CtorDef = CtorDef
  { cdResolved  :: !Resolved
  , cdSymbol    :: !Text
  , cdFields    :: ![Sort]
  , cdSelectors :: ![Text]
  }
  deriving stock (Eq, Show)

data Obligation = Obligation
  { obCommands  :: ![SExpr]
    -- ^ the whole script, from @set-option@ to @get-value@
  , obFree      :: ![FreeVar]
  , obDatatypes :: !(Map Unique [CtorDef])
  , obNonLinear :: !(Maybe Text)
    -- ^ the first product of two non-constant terms, if any, so that a
    -- solver's @unknown@ can be reported with its likely reason
  , obLiterals  :: ![Rational]
    -- ^ every numeric literal reached, for R-V5's sample points
  , obReached   :: !(Set Unique)
    -- ^ every DECIDE the obligation unfolds
  , obDates     :: ![(Integer, Integer, Integer)]
    -- ^ every date written as @DATE_FROM_DMY@ of three whole literals (a day, a
    -- month and a year, whether or not they make a date), for R-V5's sample points
  }

-- | The symbols the script defines for the goal and its definedness, so the
-- caller can read them back from @get-value@. They start @l4.@, which no
-- user symbol does ('userSymbol' always puts @l4_@ or a longer prefix first).
goalSymbol, definedSymbol :: Text
goalSymbol    = "|l4.goal|"
definedSymbol = "|l4.defined|"

----------------------------------------------------------------------------
-- The lowering monad
----------------------------------------------------------------------------

-- | A lowered term: its value, whether evaluating it raises ('def', which
-- for a record means every field is defined, as a strict reading would have
-- it), and, for a term known to be built by one constructor, whether its head
-- is reached ('hdef') and each field's own definedness ('fdefs'). L4 evaluates
-- only the fields it reads, so a projection out of a known constructor needs
-- only its own field defined (STARGAZY audit of #784: `(R x (1 DIVIDED BY
-- 0))'s a` was undefined here, and a true assertion could not be proved).
-- Where the constructor is not known, 'fdefs' is 'Nothing' and a projection
-- falls back to 'def', which can only make the encoding more cautious.
data Term = TermF
  { val   :: !SExpr
  , def   :: !SExpr
  , srt   :: !Sort
  , hdef  :: !SExpr
  , fdefs :: !(Maybe (Text, [SExpr]))
  }

-- | A term with nothing known about its fields.
term :: SExpr -> SExpr -> Sort -> Term
term v d s = TermF v d s d Nothing

data LState = LState
  { lsSymbols   :: !(Map Unique Text)
  , lsSpellings :: !(Map Text Int)
  , lsTypeOrder :: ![Unique]                 -- registration order, newest first
  , lsTypes     :: !(Map Unique [CtorDef])
  , lsFuns      :: ![SExpr]                  -- define-funs, newest first
  , lsFunsDone  :: !(Map (Unique, [Sort]) Defined)
    -- ^ what each unfolded definition is called, and its sorts, by the definition and
    -- the sorts its type parameters stand for (none, for a rule that takes none)
  , lsActive    :: ![Unique]                 -- the call path being lowered
  , lsFree      :: ![FreeVar]                -- newest first
  , lsNonLinear :: !(Maybe Text)
  , lsLiterals  :: !(Set Rational)
  , lsSteps     :: !Int                      -- work done so far (see 'maxSteps')
  , lsFresh     :: !Int                      -- the last number given to a let-bound name
  , lsGroups    :: !Int                      -- the last number given to a WHERE / LET group
  , lsShared    :: !(Map (Int, Unique) Term) -- the locals of a group already lowered, by group
  , lsBound     :: !(Map Int [[(Text, SExpr)]])
    -- ^ what each group's locals were bound to, newest local first: the
    -- let-bindings that its WHERE / LET puts around its result
  , lsDates     :: !Bool
    -- ^ a DATE is reached, so the script declares the sort of dates and what
    -- reads one: a script that reaches none is what it was before dates
  , lsNoDates   :: !Bool
    -- ^ DATE is refused ('lowerAtoms', 'AtomsRefuseDates')
  , lsNoDays    :: !Bool
    -- ^ a day number is refused ('lowerAtoms'): @DATE_SERIAL@ and @DATE_FROM_SERIAL@ outside
    -- the comparison of two dates, and the library's @Date@ and what reaches it, are read
    -- as written, and so refused by name
  , lsAtoms     :: !Bool
    -- ^ what @l4 coverage@ and the Catala witness gate may lower, which is what
    -- they could before a REFUSE was, and before a MAYBE or a parametric type was
    -- ('lowerAtoms'): each of the three stops the lowering. (Dates are asked
    -- of 'lowerAtoms' by its caller: 'lsNoDates', 'lsNoDays'.)
  , lsReadBack  :: !Bool
    -- ^ the expressions are those that the ladder diagram read back ('AtomsReadBack'),
    -- in which a call of an operator of any definition is the built-in's node, which
    -- 'refuseOwnOperator' refuses where it is lowered through 'lowerExpr' and at the places it lists
  , lsInstKeys  :: !(Map InstInfo Unique)
    -- ^ the datatype of each instance of a type that takes a parameter, by what it is
  , lsInstOf    :: !(Map Unique InstInfo)
    -- ^ and what each such datatype is an instance of
  , lsPh        :: !(Map Sort Text)
    -- ^ the constant that is the placeholder of a sort that is a datatype with fields
    -- ('placeholderOf'): written once in the preamble and named wherever it is used, so
    -- that a record nested twenty levels deep with two fields at each is not written out
    -- (2^20 parts) at every use
  , lsPhDefs    :: ![(Text, Sort, SExpr)]
    -- ^ the definitions of those constants, newest first
  , lsPending   :: !(Map Text Unique)
    -- ^ the symbol that stands for each constructor with no fields of a type that takes
    -- a parameter, until the instance it is of is known ('pendingCtor'), by symbol
  , lsDateLits  :: !(Set (Integer, Integer, Integer))
    -- ^ the dates written with whole literal arguments
  , lsDays      :: !Bool
    -- ^ a day number is reached, so the script declares what links one to a date
    -- ('dayNumberDeclarations'): a script that reaches none is what it was
  , lsAxioms    :: ![SExpr]
    -- ^ the facts about day numbers that the term being lowered relies on,
    -- newest first, for the scope it is in (the goal, or the body of one rule):
    -- see 'recordFact'
  , lsCautious  :: !Bool
    -- ^ a constructor was given a field that may raise, so some 'def' may
    -- say a record raises where L4, which reads only the fields it needs,
    -- gives a value ('Term'); read by 'lowerAtoms' (from main's #938)
  }

-- | A definition unfolded to a @define-fun@: its symbol, its definedness
-- companion's symbol, its parameters' sorts and its result's, and the symbol of the
-- companion that holds the day-number facts the body relies on, if it has any.
data Defined = Defined
  !Text          -- its symbol
  !Text          -- its definedness companion's symbol
  ![Sort]        -- its parameters' sorts
  !Sort          -- its result's
  !(Maybe Text)  -- the companion that holds the day-number facts, if it has any

type L = StateT LState (Either Text)

refuse :: Text -> L a
refuse = lift . Left

-- | What a name means inside the term being lowered.
data Local
  = LTerm !Term
  | LPending Int (Map Unique Local) !(Expr Resolved)   -- a 0-ary WHERE / LET binding, of this group
    -- The map is LAZY on purpose: it is the binding group itself, tied in a
    -- knot ('withLocals'), and a strict field forced the knot and looped
    -- (audit of #784, finding 2).

data Ctx = Ctx
  { cxLocals    :: !(Map Unique Local)
  , cxExpanding :: !(Set Unique)
  }

-- | The question whether an assertion fails anywhere: the script asserts that
-- it is not (defined and true), so @unsat@ proves it.
lowerObligation :: ProveEnv -> Expr Resolved -> Either Text Obligation
lowerObligation env = lowerAsking env (SList [Atom "not", SList [Atom "and", Atom definedSymbol, Atom goalSymbol]])

-- | The question whether a BOOLEAN expression holds anywhere: the script
-- asserts that it is defined and true, so @unsat@ means no value of what it
-- reads satisfies it. @l4 prove@ asks this of an implication's premises when
-- its spot check met no point at which they hold.
lowerSatisfiable :: ProveEnv -> Expr Resolved -> Either Text Obligation
lowerSatisfiable env = lowerAsking env (SList [Atom "and", Atom definedSymbol, Atom goalSymbol])

lowerAsking :: ProveEnv -> SExpr -> Expr Resolved -> Either Text Obligation
lowerAsking env assertion written = do
  let goal = runIdentity (elaborateExprs (Identity written))
      lower = runStateT (lowerExpr env (Ctx Map.empty Set.empty) goal >>= asSort env SBool)
  once <- lower emptyState
  -- A script that reaches a date writes a FLOOR of a quotient and a MODULO, by a
  -- literal or a name for one, in the Ints throughout ('positiveIntegerConstant'):
  -- whether it reaches one is known only at the end, so it is lowered again.
  -- A script that reaches none is what it was.
  -- The facts a script states about day numbers are instances of what is true of
  -- the evaluator's calendar, written at each place a day number is read or made
  -- ('recordFact'); a comparison of two dates states one more when a script
  -- reaches a day number anywhere, which is known only at the end, so it is
  -- lowered again for that too.
  (t, st) <- if (snd once).lsDates then lower emptyState { lsDates = True, lsDays = (snd once).lsDays } else pure once
  when (t.srt /= SBool) $ Left "the assertion is not BOOLEAN"
  -- the types that hold a date and are chosen by the solver must not contain
  -- themselves: what makes a date a real one is written once for each of them
  _ <- wfPlan st
  let free = reverse st.lsFree
      commands =
        preamble st
        <> wellFormed st
        <> dayFacts st
        <> [ SList [Atom "define-fun", Atom goalSymbol, SList [], Atom "Bool", t.val]
           , SList [Atom "define-fun", Atom definedSymbol, SList [], Atom "Bool", t.def]
           , SList [Atom "assert", assertion]
           , SList [Atom "check-sat"]
           , SList [Atom "get-value", SList (map (Atom . (.fvSymbol)) free <> [Atom definedSymbol, Atom goalSymbol])]
           ]
  let typeName u = sortLabel env st False (SData u)
  case uninhabitedTypes st.lsTypes of
    [] -> pure ()
    (u : _) -> Left ("the type `" <> typeName u <> "` contains itself and has no other form, which the solver cannot represent, so l4 prove does not try")
  -- the size first, which stops counting at the limit: the scan below walks a script that is no bigger
  when (exceedsAtoms commands) $ Left tooLarge
  -- a REFUSE whose sort nothing in the script gave it has no value to write
  when (any mentionsPending commands) $
    Left "out of fragment: a REFUSE or a NOTHING whose type cannot be told from where it is used"
  pure Obligation
    { obCommands  = commands
    , obFree      = free
    , obDatatypes = st.lsTypes
    , obNonLinear = st.lsNonLinear
    , obLiterals  = Set.toList st.lsLiterals
    , obReached   = Set.fromList (map fst (Map.keys st.lsFunsDone))
    , obDates     = Set.toList st.lsDateLits
    }

-- | A sort as a rule author writes it: the name of a type, and, for an instance of a type that
-- takes parameters, the type's name and the sorts of its arguments (@Loop OF NUMBER@).
sortLabel :: ProveEnv -> LState -> Bool -> Sort -> Text
sortLabel env st nested = \case
  SBool -> "BOOLEAN"
  SReal -> "NUMBER"
  SDate -> "DATE"
  SPending _ -> "?"
  SData k -> case Map.lookup k st.lsInstOf of
    Just (InstMaybe a) -> paren ("MAYBE OF " <> sortLabel env st True a)
    Just (InstApplied b ss) -> paren (declared b <> " OF " <> Text.intercalate ", " (map (sortLabel env st True) ss))
    Nothing -> declared k
 where
  paren t = if nested then "(" <> t <> ")" else t
  declared u = case [ nameOf r | Just (MkDeclare _ _ (MkAppForm _ r _ _) _) <- [Map.lookup u env.peTypes] ] of
    n : _ -> n
    [] -> "?"

-- | The types, among those the script declares, that have no value: one is
-- inhabited when some constructor of it has fields that are all inhabited. z3
-- rejects a script that declares one ("datatype is not well-founded"), even
-- when it is only a field of a type that does have values.
uninhabitedTypes :: Map Unique [CtorDef] -> [Unique]
uninhabitedTypes ts = [ u | u <- Map.keys ts, not (Set.member u (grow Set.empty)) ]
 where
  grow acc =
    let acc' = Set.fromList [ u | (u, cds) <- Map.toList ts, any (all (inhabited acc) . (.cdFields)) cds ]
    in if acc' == acc then acc else grow acc'
  inhabited acc = \case
    SData v -> Set.member v acc
    _ -> True

emptyState :: LState
emptyState = LState Map.empty Map.empty [] Map.empty [] Map.empty [] [] Nothing Set.empty 0 0 0 Map.empty Map.empty False False False False False Map.empty Map.empty Map.empty [] Map.empty Set.empty False [] False

-- | A backstop, not the way a large rule is handled: the most work one
-- obligation may take to write down (counted in expressions lowered, and, for
-- the comparison of two records, in the pairs of fields compared), and the
-- most atoms its script may hold. A local definition (WHERE or LET) is bound
-- once in the script and used by name, and so is the argument of a ROUND, so
-- a chain of them stays small however long it is, and the comparison of two
-- records with EQUALS goes no deeper than the first constructor it knows
-- ('equalsDefined'). What reaches a limit is a CONSIDER whose subject is itself
-- a CONSIDER, written inline: each arm reads its subject again, so the subject
-- is written out once for each, and eight deep is over a limit where six is not
-- (the backstop test in the CLI tests). The two constructs that once did,
-- locals and the comparison of two deeply nested records returned by rules, no
-- longer do, and nested calls, ROUNDs inside ROUNDs and twenty-six levels of
-- records do not. The limits stay, instead of a run that fills the memory or
-- outlasts any timeout (the timeout bounds the solver, not the writing of its
-- question).
-- Decided by Claude 2026-12-04, pending Meng's review: the two limits, 2,000,000
-- units of work and 2,000,000 atoms.
-- 'maxSampleNodes', the most parts a sample value may have, is decided by
-- Claude 2026-12-04, pending Meng's review: half a million.
maxSteps, maxAtoms, maxSampleNodes :: Int
maxSteps = 2000000
maxAtoms = 2000000
maxSampleNodes = 500000

tooLarge :: Text
tooLarge = "too large to send to a solver: written out in full, the question would be far bigger than this command will handle"

-- | Spend @n@ units of the work allowance, or refuse.
charge :: Int -> L ()
charge n = do
  used <- gets (.lsSteps)
  when (used + n > maxSteps) $ refuse tooLarge
  modify \st -> st { lsSteps = used + n }

-- | The atoms of an expression, in order.
atomsOf :: SExpr -> [Text]
atomsOf = \case
  Atom x -> [x]
  SList ys -> concatMap atomsOf ys

-- | Does the value name the symbol that stands for a REFUSE?
mentionsRefused :: SExpr -> Bool
mentionsRefused = \case
  Atom x -> x == refusedAtom
  SList ys -> any mentionsRefused ys

-- | Does the command name a symbol that stands for a term whose sort was not told?
mentionsPending :: SExpr -> Bool
mentionsPending = \case
  Atom x -> x == refusedAtom || pendingPrefix `Text.isPrefixOf` x
  SList ys -> any mentionsPending ys

-- | What every symbol that stands for a constructor of a pending sort starts with.
pendingPrefix :: Text
pendingPrefix = "|l4.pending."

-- | Is the script bigger than the limit? It stops counting at the limit, so a
-- script far past it is not walked to its end.
exceedsAtoms :: [SExpr] -> Bool
exceedsAtoms cmds = spendAll maxAtoms cmds < 0
 where
  spendAll b [] = b
  spendAll b (x : xs) | b < 0 = b
                      | otherwise = spendAll (spend b x) xs
  spend b _ | b < 0 = b
  spend b (Atom _) = b - 1
  spend b (SList ys) = spendAll (b - 1) ys

-- | Everything a script declares before its own assertions: options, logic,
-- datatypes, the free constants, and the unfolded definitions.
preamble :: LState -> [SExpr]
preamble st =
  [ SList [Atom "set-option", Atom ":produce-models", Atom "true"]
  , SList [Atom "set-logic", Atom "ALL"]
  ]
  <> (if st.lsDates then dateDeclarations else [])
  <> (if st.lsDays then dayNumberDeclarations else [])
  <> datatypes
  <> [ SList [Atom "define-fun", Atom sym, SList [], sortExpr st srt', e] | (sym, srt', e) <- reverse st.lsPhDefs ]
  <> wfDefinitions st
  <> [ SList [Atom "declare-const", Atom fv.fvSymbol, sortExpr st fv.fvSort] | fv <- reverse st.lsFree ]
  <> reverse st.lsFuns
 where
  datatypes = case reverse st.lsTypeOrder of
    [] -> []
    us ->
      [ SList
          [ Atom "declare-datatypes"
          , SList [ SList [Atom (st.lsSymbols Map.! u), Atom "0"] | u <- us ]
          , SList [ SList (map ctorDecl (Map.findWithDefault [] u st.lsTypes)) | u <- us ]
          ]
      ]
  ctorDecl cd = case cd.cdFields of
    [] -> SList [Atom cd.cdSymbol]
    _  -> SList (Atom cd.cdSymbol : [ SList [Atom s, sortExpr st srt'] | (s, srt') <- zip cd.cdSelectors cd.cdFields ])

-- | A ladder's atoms over a decision's parameters, for §8.4's witness search
-- (R-V10). The parameters are the free constants; everything else is
-- 'lowerObligation''s lowering.
data AtomSpace = AtomSpace
  { asSpace  :: !Obligation
    -- ^ 'obFree' holds the parameters, in order; the datatypes and literals
    -- are what 'sampleValues' draws candidates from. Its commands are unused.
  , asScript :: [Bool] -> Text
    -- ^ the script whose models realise this combination of the atoms'
    -- truth values, every atom defined: @unsat@ means no input does, unless
    -- 'asCautious'
  , asCautious :: !Bool
    -- ^ some atom's definedness is read cautiously (a record built with a
    -- field that may raise, read as raising whole), so an @unsat@ of
    -- 'asScript' may rule out an input L4 gives a value at; 'asUnguarded'
    -- does not (from main's #938)
  , asUnguarded :: [Bool] -> Text
    -- ^ 'asScript' without its definedness: @unsat@ means no input realises
    -- the combination, whatever raises, and a model may be an input at which
    -- an atom raises
  }

-- | What 'lowerAtoms' may read of dates. Neither reads a day number.
data AtomDates
  = AtomsReadDates
    -- ^ @l4 coverage@: the DATE sort, @DATE_FROM_DMY@, @DATE_DAY@, @DATE_MONTH@ and
    -- @DATE_YEAR@, and the order and EQUALS of two dates where both are the day number of a
    -- date ('dayNumberOperands'), which is read with no day number, and where both are
    -- operands of the operator itself (the leaves of the ladder, in 'compareOp'). Of the
    -- expressions that the ladder diagram read back ('AtomsReadBack'), a node of an operator is
    -- refused where the file or a module it imports defines the operator's name harmfully
    -- ('ownOperators': for an order or @__EQUALS__@ as anything but the calendar comparison or a
    -- top-level rule of two parameters one of which cannot be a date, for the others as anything
    -- but a top-level definition), and a date is read, where the node is lowered through 'lowerExpr'
    -- and at the places that 'refuseOwnOperator' lists
  | AtomsRefuseDates
    -- ^ the Catala witness gate: a DATE and each built-in of dates are refused, as
    -- they were, because the Catala lowering has no counterpart for @DATE_FROM_DMY@, the
    -- form a witness date is written in
  deriving stock (Eq, Show)

-- | What 'lowerAtoms' is given: the expressions as the checker wrote them, or as the ladder
-- diagram read them back.
data AtomForm
  = AtomsAsWritten
    -- ^ the rungs of a decision (@l4 coverage@ at rung level): a call is the call of the
    -- definition the checker chose, and a comparison node is the built-in's
  | AtomsReadBack
    -- ^ the leaves of the ladder diagram, which reads a call of an operator back as the built-in's
    -- node by its raw name ('carameliseNode', 'readBackOperator'), whichever definition the checker
    -- chose. Where a date is read, and the file or a module it imports defines one of those names
    -- that is harmful ('ownOperators'), such a node is refused ('refuseOwnOperator': where it is
    -- lowered through 'lowerExpr', and at the places that it lists), since which definition it was
    -- is forgotten.
  deriving stock (Eq, Show)

-- | Each parameter is given by its binding occurrences (a GIVEN name and an
-- app-form argument can be two 'Unique's for one parameter) and its type.
--
-- A script that reaches no date is what it was before dates were read here: it holds
-- none of what a date adds, and is written once. One that reaches a date is written
-- twice, as 'lowerAsking' writes one (whether it reaches a date, and so whether a FLOOR
-- and a MODULO by a literal are written in the Ints, is known only at the end of the
-- first), asserts that every date the solver may choose is a real one ('wellFormed'),
-- and refuses a DATE inside a type that contains itself ('wfPlan'); the dates the rules
-- write are what the sampler draws from ('obDates'). It does not state the facts of day
-- numbers ('dayFacts'), because it reads none ('lsNoDays').
lowerAtoms :: ProveEnv -> AtomDates -> AtomForm -> [([Resolved], Type' Resolved)] -> [Expr Resolved] -> Either Text AtomSpace
lowerAtoms env dates form params written = do
  let atoms = elaborateExprs written
      start = emptyState
        { lsNoDates = dates == AtomsRefuseDates, lsNoDays = True, lsAtoms = True
        , lsReadBack = form == AtomsReadBack }
  once <- runStateT (go atoms) start
  (ts, st) <- if (snd once).lsDates then runStateT (go atoms) start { lsDates = True } else pure once
  -- the types that hold a date and are chosen by the solver must not contain
  -- themselves: what makes a date a real one is written once for each of them
  _ <- wfPlan st
  -- A type that contains itself and has no other form, and a script past the
  -- size limit, are refused here as 'lowerObligation' refuses them (from
  -- main's #938).
  case uninhabitedTypes st.lsTypes of
    [] -> pure ()
    _ : _ -> Left "out of fragment: a type that contains itself and has no other form"
  case duplicateDeclarations (preamble st) of
    [] -> pure ()
    ds -> Left ("encoding defect: the script would declare " <> Text.intercalate ", " ds <> " twice")
  let free = reverse st.lsFree
      commands defined bs =
        preamble st
        <> wellFormed st
        <> [ SList [Atom "assert", sAnd (map (.def) ts)] | defined ]
        <> [ SList [Atom "assert", if b then t.val else SList [Atom "not", t.val]] | (t, b) <- zip ts bs ]
        <> [ SList [Atom "check-sat"]
           , SList [Atom "get-value", SList (map (Atom . (.fvSymbol)) free)] ]
  when (exceedsAtoms (commands True (map (const True) ts))) $ Left tooLarge
  pure AtomSpace
    { asSpace = Obligation [] free st.lsTypes st.lsNonLinear (Set.toList st.lsLiterals) (Set.fromList (map fst (Map.keys st.lsFunsDone))) (Set.toList st.lsDateLits)
    , asScript = renderScript . commands True
    , asCautious = st.lsCautious
    , asUnguarded = renderScript . commands False
    }
 where
  go atoms = do
    bound <- for params \case
      ([], _) -> refuse "out of fragment: a parameter with no name"
      (rs@(r : _), ty) -> do
        srt' <- sortOf env ty
        sym <- symbolFor "l4_" r
        modify \st -> st { lsFree = FreeVar (getUnique r) (nameOf r) srt' sym : st.lsFree }
        pure [ (getUnique r', LTerm (term (Atom sym) tru srt')) | r' <- rs ]
    ts <- for atoms (lowerExpr env (Ctx (Map.fromList (concat bound)) Set.empty))
    unless (all ((== SBool) . (.srt)) ts) $ refuse "out of fragment: a ladder condition that is not BOOLEAN"
    pure ts

sortExpr :: LState -> Sort -> SExpr
sortExpr st = \case
  SBool   -> Atom "Bool"
  SReal   -> Atom "Real"
  SDate   -> Atom dateSort
  SData u -> Atom (st.lsSymbols Map.! u)
  -- never declared: a script that names one is refused before it is sent
  SPending _ -> Atom refusedAtom

----------------------------------------------------------------------------
-- Symbols
----------------------------------------------------------------------------

nameOf :: Resolved -> Text
nameOf = nameToText . getOriginal

-- | The one symbol a 'Unique' has in this script. Two different uniques with
-- one spelling (a shadowed name, the same name in two modules) get @#2@, @#3@
-- … after the second, so the script never conflates them.
symbolFor :: Text -> Resolved -> L Text
symbolFor = symbolWith escapeName "#"

-- | A constructor's symbol, which is always a simple symbol inside its bars,
-- so that its tester can name it bare ('constructorTester'): the name is
-- spelled by 'simpleName', and a second constructor of one spelling (the same
-- choice name in two types) gets @_2@, @_3@ … instead of @#2@. Where a
-- character's spelling begins in 'simpleName''s output, @_@ is followed by
-- @_@ or @u@, never by a digit, so the suffix cannot be read as part of a
-- name and cannot collide with one.
constructorSymbolFor :: Resolved -> L Text
constructorSymbolFor = symbolWith simpleName "_" "l4C_"

symbolWith :: (Text -> Text) -> Text -> Text -> Resolved -> L Text
symbolWith spell sep prefix r = do
  st <- get
  let u = getUnique r
  case Map.lookup u st.lsSymbols of
    Just s -> pure s
    Nothing -> do
      let spelling = prefix <> nameOf r
          n = Map.findWithDefault 0 spelling st.lsSpellings + 1
          -- the suffix cannot be read as part of a spelled name: '#' never
          -- occurs in 'escapeName''s output, and in 'simpleName''s an '_'
          -- where a character's spelling begins is never followed by a digit
          s = "|" <> prefix <> spell (nameOf r) <> (if n == 1 then "" else sep <> Text.pack (show n)) <> "|"
      put st { lsSymbols = Map.insert u s st.lsSymbols
             , lsSpellings = Map.insert spelling n st.lsSpellings }
      pure s

----------------------------------------------------------------------------
-- Sorts
----------------------------------------------------------------------------

sortOf :: ProveEnv -> Type' Resolved -> L Sort
sortOf env = sortOfIn env Map.empty

-- | The sort of a type, where the names in the map are type parameters that stand
-- for a sort: the fields of an instance of a type that takes parameters are sorted
-- with the parameters of that instance in it.
sortOfIn :: ProveEnv -> Map Unique Sort -> Type' Resolved -> L Sort
sortOfIn env tenv = \case
  TyApp _ r []
    | Just s <- Map.lookup u tenv -> pure s
    | u == TC.booleanUnique -> pure SBool
    | u == TC.numberUnique  -> pure SReal
    | u == TC.stringUnique  -> refuse "out of fragment: STRING"
    | u == TC.dateUnique    -> useDates >> pure SDate
    | Just d <- Map.lookup u env.peTypes -> datatypeSort env r d
    | otherwise -> refuse ("out of fragment: the type `" <> nameOf r <> "`")
    where u = getUnique r
  -- A type that takes parameters. Where `l4 coverage` and the Catala witness gate lower
  -- ('lowerAtoms') it is refused before the environment is looked at: they build one for
  -- each decision, and the first look at its types folds every node of every module, which
  -- cost them about 8 times as long on a file of 10 decisions with a type that takes parameters
  -- (measured 2026-12-19, 1.1 s of CPU time before and 9.1 s with the look first).
  TyApp _ r args -> do
    atoms <- gets (.lsAtoms)
    when atoms $ refuse ("out of fragment: the parametric type `" <> nameOf r <> "`")
    case args of
      [t] | getUnique r == TC.maybeUnique -> sortOfIn env tenv t >>= maybeSort
      _ | Just d@(MkDeclare _ (MkTypeSig _ (MkGivenSig _ tparams) _) _ _) <- Map.lookup (getUnique r) env.peTypes
        , not (null tparams), length tparams == length args -> do
            argSorts <- traverse (sortOfIn env tenv) args
            parametricSort env r d argSorts
      _ -> refuse ("out of fragment: the parametric type `" <> nameOf r <> "`")
  Fun {}      -> refuse "out of fragment: a function-typed value"
  Forall {}   -> refuse "out of fragment: a polymorphic definition"
  InfVar {}   -> refuse "out of fragment: a type the checker left undetermined"
  Type {}     -> refuse "out of fragment: a type used as a value"

-- | The sort of @MAYBE@ of a sort: a datatype of two constructors, @NOTHING@ and
-- @JUST@ of a value of the sort, one for each sort it is asked of.
maybeSort :: Sort -> L Sort
maybeSort s = registerInstance (InstMaybe s)
  [ (TC.nothingRef, []), (TC.justRef, [(Text.pack "value", s)]) ]

-- | A datatype for an instance of a type that takes a parameter, once for each
-- instance: its sort, the constructors (resolved as the evaluator builds them: a
-- @MAYBE@'s are the builtins', a user type's are its own, which every instance of
-- it shares), their symbols and their selectors. The symbols start @l4.I@ and a
-- number, so that no user symbol (which starts @l4_@ or a longer prefix with an
-- underscore) can be one, and each part is joined by @_x@, which no 'simpleName'
-- ever writes: a name is spelled with @_@ only as @__@ or @_u@. So two instances never
-- share a constructor or a selector, as the solver would take them for one.
registerInstance :: InstInfo -> [(Resolved, [(Text, Sort)])] -> L Sort
registerInstance info ctors = do
  known <- gets (Map.lookup info . (.lsInstKeys))
  case known of
    Just k -> pure (SData k)
    Nothing -> do
      k <- reserveInstance info
      finishInstance k ctors
      pure (SData k)

-- | The most instances of types that take parameters one script holds, so that a
-- type that holds an instance of itself with a bigger parameter at each step (which
-- would be an instance for ever) is refused by name and not followed.
-- (Decided by Claude 2026-12-18, pending Meng's review: 128.)
maxInstances :: Int
maxInstances = 128

-- | The key and the symbol of an instance, before its fields are sorted: a type
-- that holds an instance of itself finds it registered, and so terminates, as a record
-- that holds itself does in 'datatypeSort'.
reserveInstance :: InstInfo -> L Unique
reserveInstance info = do
  count <- gets (Map.size . (.lsInstKeys))
  when (count >= maxInstances) $
    refuse ("out of fragment: more than " <> Text.pack (show maxInstances) <> " instances of types that take a parameter")
  let n = count + 1
      k = MkUnique 'p' n TC.maybeUnique.moduleUri
  modify \st -> st
    { lsInstKeys = Map.insert info k st.lsInstKeys
    , lsInstOf = Map.insert k info st.lsInstOf
    , lsSymbols = Map.insert k ("|l4.I" <> Text.pack (show n) <> "|") st.lsSymbols
    , lsTypes = Map.insert k [] st.lsTypes
    , lsTypeOrder = k : st.lsTypeOrder }
  pure k

-- | The constructors of a reserved instance.
finishInstance :: Unique -> [(Resolved, [(Text, Sort)])] -> L ()
finishInstance k ctors = do
  let num = Text.pack (show k.unique)
      defs =
        [ CtorDef c ("|l4.I" <> num <> "_xC_x" <> simpleName (nameOf c) <> "|") (map snd fs)
            [ "|l4.I" <> num <> "_xF_x" <> simpleName (nameOf c) <> "_xF_x" <> simpleName f <> "|" | (f, _) <- fs ]
        | (c, fs) <- ctors ]
  modify \st -> st { lsTypes = Map.insert k defs st.lsTypes }

-- | The datatype of an instance of a type of the user's that takes parameters: its
-- fields are sorted with each parameter standing for the sort it is given. A
-- constructor is the one the user declared, so that the evaluator is given it.
-- (Decided by Claude 2026-12-18, pending Meng's review: a type that takes parameters is
-- monomorphised at each instance, each a datatype of its own.)
parametricSort :: ProveEnv -> Resolved -> Declare Resolved -> [Sort] -> L Sort
parametricSort env r (MkDeclare _ (MkTypeSig _ (MkGivenSig _ tparams) _) _ td) argSorts = case td of
  SynonymDecl _ ty -> sortOfIn env tenv ty
  OpaqueDecl _ -> refuse ("out of fragment: the opaque type `" <> nameOf r <> "` (no value of it can be replayed)")
  RecordDecl _ mc fs -> instanceOf [(fromMaybe r mc, fs)]
  EnumDecl _ cds -> instanceOf [ (c, fs) | MkConDecl _ c fs <- cds ]
 where
  tenv = Map.fromList (zip [ getUnique n | MkOptionallyTypedName _ n _ _ <- tparams ] argSorts)
  info = InstApplied (getUnique r) argSorts
  instanceOf cs = do
    known <- gets (Map.lookup info . (.lsInstKeys))
    case known of
      Just k -> pure (SData k)
      Nothing -> do
        k <- reserveInstance info
        defs <- for cs \(c, fs) -> do
          fsorts <- for fs \(MkTypedName _ f ty _ computed) -> do
            when (isJust computed) $
              refuse ("out of fragment: the computed field `" <> nameOf f <> "` of `" <> nameOf r <> "`")
            s <- sortOfIn env tenv ty
            pure (nameOf f, s)
          pure (c, fsorts)
        finishInstance k defs
        pure (SData k)

-- | The type a datatype is an instance of, or the datatype itself when it is a type
-- of the user's that takes no parameter.
baseOf :: LState -> Unique -> Unique
baseOf st k = case Map.lookup k st.lsInstOf of
  Just (InstMaybe _) -> TC.maybeUnique
  Just (InstApplied b _) -> b
  Nothing -> k

datatypeSort :: ProveEnv -> Resolved -> Declare Resolved -> L Sort
datatypeSort env r (MkDeclare _ (MkTypeSig _ (MkGivenSig _ tparams) _) _ td) = do
  let u = getUnique r
  done <- gets (Map.member u . (.lsTypes))
  if done then pure (SData u) else case td of
    _ | not (null tparams) -> refuse ("out of fragment: the parametric type `" <> nameOf r <> "`")
    SynonymDecl _ ty -> sortOf env ty
    OpaqueDecl _ -> refuse ("out of fragment: the opaque type `" <> nameOf r <> "` (no value of it can be replayed)")
    RecordDecl _ mc fs -> register u [(fromMaybe r mc, fs)]
    EnumDecl _ cds -> register u [ (c, fs) | MkConDecl _ c fs <- cds ]
 where
  register u cs = do
    _ <- symbolFor "l4T_" r
    -- registered before the fields are sorted, so a recursive type terminates
    modify \st -> st { lsTypes = Map.insert u [] st.lsTypes, lsTypeOrder = u : st.lsTypeOrder }
    defs <- for cs \(c, fs) -> do
      csym <- constructorSymbolFor c
      fsorts <- for fs \(MkTypedName _ f ty _ computed) -> do
        when (isJust computed) $
          refuse ("out of fragment: the computed field `" <> nameOf f <> "` of `" <> nameOf r <> "`")
        s <- sortOf env ty
        -- one symbol for each field definition: two constructors of one type
        -- may share a field's name, and so may two types of one name that come
        -- from two modules, and the solver would take them for one selector
        sym <- symbolWith escapeName "#" ("l4F_" <> escapeName (nameOf r) <> "#") f
        pure (sym, s)
      pure (CtorDef c csym (map snd fsorts) (map fst fsorts))
    modify \st -> st { lsTypes = Map.insert u defs st.lsTypes }
    pure (SData u)

----------------------------------------------------------------------------
-- Dates
----------------------------------------------------------------------------

-- | The symbols the script declares for dates. They start @l4.@, which no
-- symbol made from an L4 name does ('userSymbol' puts @l4_@ or a longer prefix
-- first).
dateSort, dateCtor, dateMake, dayField, monthField, yearField, validFn, wfDateFn, dateLtFn, dateLeFn :: Text
dateSort   = "|l4.Date|"
-- the constructor, which a model value is read by; a date is BUILT by 'dateMake',
-- which takes three Reals (it says nothing of a day that is no whole number:
-- 'validFn' does, where the lowering builds one)
dateCtor   = "|l4.mk|"
dateMake   = "|l4.mkdate|"
dayField   = "|l4.day|"
monthField = "|l4.month|"
yearField  = "|l4.year|"
validFn    = "|l4.valid|"
wfDateFn   = "|l4.wfdate|"
dateLtFn   = "|l4.datelt|"
dateLeFn   = "|l4.datele|"

-- | Dates are in the script only when the assertion reaches one, so that a
-- script that does not is the one it was.
useDates :: L ()
useDates = do
  refused <- gets (.lsNoDates)
  when refused $ refuse "out of fragment: DATE"
  modify \st -> st { lsDates = True }

-- | The sort of dates, and what the lowering says of them. The year is any whole
-- number, because the evaluator's is; the leap rule is the Gregorian one, on
-- SMT-LIB's @mod@, which is floor-modulo for a divisor above zero, as the
-- evaluator's is, and so a year before zero is read as it is. Everything the
-- script says of a date is said of its Int fields, not through the casts to
-- Real that a rule's reading of them does ('dayField'). A rule's own leap test
-- is written with @mod@ too where its divisors are literals or names for them
-- ('positiveIntegerConstant'); where a divisor is not (a parameter, a WHERE
-- local, a sum), the test stays @to_int@ of a quotient beside this @mod@. z3
-- 4.16.0 and 4.13.0 answered three such tests of divisibility by 4 at once, one
-- of each of those divisors (measured 2026-12-18); on 4.8.12 none is measured.
dateDeclarations :: [SExpr]
dateDeclarations =
  case parseSExprs (Text.unlines
    [ "(declare-datatypes ((" <> dateSort <> " 0)) (((" <> dateCtor <> " (|l4.dayI| Int) (|l4.monthI| Int) (|l4.yearI| Int)))))"
    , "(define-fun " <> dateMake <> " ((d Real) (m Real) (y Real)) " <> dateSort <> " (" <> dateCtor <> " (to_int d) (to_int m) (to_int y)))"
    , "(define-fun " <> dayField <> " ((x " <> dateSort <> ")) Real (to_real (|l4.dayI| x)))"
    , "(define-fun " <> monthField <> " ((x " <> dateSort <> ")) Real (to_real (|l4.monthI| x)))"
    , "(define-fun " <> yearField <> " ((x " <> dateSort <> ")) Real (to_real (|l4.yearI| x)))"
    , "(define-fun |l4.leap| ((y Int)) Bool (or (and (= (mod y 4) 0) (not (= (mod y 100) 0))) (= (mod y 400) 0)))"
    , "(define-fun |l4.dim| ((m Int) (y Int)) Int (ite (= m 2) (ite (|l4.leap| y) 29 28) (ite (or (= m 4) (= m 6) (= m 9) (= m 11)) 30 31)))"
    , "(define-fun |l4.validI| ((d Int) (m Int) (y Int)) Bool (and (<= 1 m) (<= m 12) (<= 1 d) (<= d (|l4.dim| m y))))"
    -- whether DATE_FROM_DMY d m y yields a date: three whole numbers that make one
    , "(define-fun " <> validFn <> " ((d Real) (m Real) (y Real)) Bool (and (is_int d) (is_int m) (is_int y) (|l4.validI| (to_int d) (to_int m) (to_int y))))"
    -- every date the solver chooses: its fields are whole numbers already
    , "(define-fun " <> wfDateFn <> " ((x " <> dateSort <> ")) Bool (|l4.validI| (|l4.dayI| x) (|l4.monthI| x) (|l4.yearI| x)))"
    -- the order of the evaluator's dates: by year, then month, then day
    , "(define-fun " <> dateLtFn <> " ((a " <> dateSort <> ") (b " <> dateSort <> ")) Bool (or (< (|l4.yearI| a) (|l4.yearI| b)) (and (= (|l4.yearI| a) (|l4.yearI| b)) (or (< (|l4.monthI| a) (|l4.monthI| b)) (and (= (|l4.monthI| a) (|l4.monthI| b)) (< (|l4.dayI| a) (|l4.dayI| b)))))))"
    , "(define-fun " <> dateLeFn <> " ((a " <> dateSort <> ") (b " <> dateSort <> ")) Bool (not (" <> dateLtFn <> " b a)))"
    ]) of
    Right cmds -> cmds
    Left why -> error ("L4.Prove.Lower: the declarations of dates do not parse: " <> Text.unpack why)

serialFn, serialIntFn, civilFn, dfcFn, sdefFn, cdefFn, olemmaFn, dmyFn, dmyAxFn :: Text
serialFn    = "|l4.serial|"
serialIntFn = "|l4.serialI|"
civilFn     = "|l4.civil|"
dfcFn       = "|l4.dfcI|"
sdefFn      = "|l4.sdef|"
cdefFn      = "|l4.cdef|"
olemmaFn    = "|l4.olemma|"
dmyFn       = "|l4.dmy|"
dmyAxFn     = "|l4.dmyax|"

-- | What a script that reaches a day number declares, and the facts it may
-- state of one. A day number is @DATE_SERIAL@ of a date, and a date made from one
-- is @DATE_FROM_SERIAL@ of a number.
--
-- 'serialIntFn' is the day number of a date, and 'civilFn' the date of a day
-- number: both are UNINTERPRETED functions, so that the solver reasons about
-- them by what a script says of them and not through the calendar's arithmetic
-- (which, written out in every place, left z3 4.8.12 with no answer to the
-- simplest claims about "a date plus n days": measured 2026-12-18). What a script
-- says of them is 'sdefFn' (at a date whose day number is read) and 'cdefFn' (at
-- a day number a date is made from), each a conjunction of TRUE statements:
--
-- * the day number of a date is a formula of its three fields ('dfcFn') that is
--   equal to Hinnant's @days_from_civil@ plus 719527 for every date, so that
--   1 January 1970 is 719527 as the evaluator's is: the 719527 is not added
--   beside it but inside it (365 days for each year, a leap day for each leap year
--   before it, counted as the multiples of 4, less those of 100, plus those of 400
--   among the years before it, a table of the days before the month, a day more
--   after February in a leap year, and the day, less one). The table, which z3 4.8.12 answered faster than
--   Hinnant's own month arithmetic (measured by the author, 2026-12-18; the data
--   is not kept in the repository), is why it is not written as his is;
-- * the date of any day number is a real date, and its day number is that number;
-- * the date whose day number is the day number of a real date is that date.
--
-- Each is true of the evaluator for EVERY date and every whole number, so the
-- real calendar satisfies a script's facts wherever it states them, and a script
-- that states fewer or more of them is still satisfied by it: a model of the
-- script exists whenever a point of the real question does, so @unsat@ proves,
-- whatever the facts are and wherever they are stated. A fact left out can only
-- let the solver choose a date the calendar would not, which the evaluator's
-- replay of a counterexample reports as an encoding defect, never as a proof.
-- (Why a single constant per @DATE_FROM_SERIAL@ would NOT do: a rule body is
-- shared by every call of the rule, so one constant there would be one date for
-- calls at different day numbers, the facts of two calls would contradict each
-- other, and every claim would be "proved".)
--
-- 'olemmaFn' says that, of two real dates, the earlier by year, month and day has
-- the smaller day number: written beside each comparison of two dates in a script
-- that reaches a day number, so that the order of a date made from a day number
-- is the order of the numbers without the solver working it out through the
-- calendar.
--
-- 'dmyFn' is the library's @Date day month year@ (see 'isLibraryDate'): the date
-- whose day number is that of the first of the month the month number names (a
-- number past 12 counts on into the following years, one below 2 is January), plus
-- the whole part of the day, less one. 'dmyAxFn' adds the fact that, where the day
-- is one that month has, that date is the one written.
-- (Decided by Claude 2026-12-18, pending Meng's review: this encoding, measured on
-- z3 4.8.12 and 4.16.0 against the others listed in the amendment of 2026-12-18 to
-- R-V7 of the verification spec.)
dayNumberDeclarations :: [SExpr]
dayNumberDeclarations =
  case parseSExprs (Text.unlines
    [ "(define-fun " <> dfcFn <> " ((d Int) (m Int) (y Int)) Int (let ((z (- y 1))) (+ (* 365 y) (div z 4) (- (div z 100)) (div z 400) "
        <> daysBeforeMonth <> " (ite (and (> m 2) (|l4.leap| y)) 1 0) d (- 1))))"
    , "(declare-fun " <> serialIntFn <> " (" <> dateSort <> ") Int)"
    , "(declare-fun " <> civilFn <> " (Int) " <> dateSort <> ")"
    , "(define-fun " <> serialFn <> " ((x " <> dateSort <> ")) Real (to_real (" <> serialIntFn <> " x)))"
    , "(define-fun |l4.dfceq| ((x " <> dateSort <> ")) Bool (= (" <> serialIntFn <> " x) (" <> dfcFn <> " (|l4.dayI| x) (|l4.monthI| x) (|l4.yearI| x))))"
    , "(define-fun " <> sdefFn <> " ((x " <> dateSort <> ")) Bool (and (|l4.dfceq| x) (=> (" <> wfDateFn <> " x) (= (" <> civilFn <> " (" <> serialIntFn <> " x)) x))))"
    , "(define-fun " <> cdefFn <> " ((k Int)) Bool (and (" <> wfDateFn <> " (" <> civilFn <> " k)) (= (" <> serialIntFn <> " (" <> civilFn <> " k)) k) (|l4.dfceq| (" <> civilFn <> " k))))"
    , "(define-fun " <> olemmaFn <> " ((a " <> dateSort <> ") (b " <> dateSort <> ")) Bool (and (" <> sdefFn <> " a) (" <> sdefFn <> " b) (=> (and (" <> wfDateFn <> " a) (" <> wfDateFn <> " b)) (and (= (" <> dateLtFn <> " a b) (< (" <> serialIntFn <> " a) (" <> serialIntFn <> " b))) (= (" <> dateLtFn <> " b a) (< (" <> serialIntFn <> " b) (" <> serialIntFn <> " a)))))))"
    , "(define-fun |l4.mrow| ((m Real)) Int (ite (< m 2.0) 1 (to_int m)))"
    , "(define-fun |l4.anchor| ((m Real) (y Real)) " <> dateSort <> " (" <> dateCtor <> " 1 (+ (mod (- (|l4.mrow| m) 1) 12) 1) (+ (to_int y) (div (- (|l4.mrow| m) 1) 12))))"
    , "(define-fun |l4.dmyk| ((d Real) (m Real) (y Real)) Int (+ (" <> serialIntFn <> " (|l4.anchor| m y)) (- (to_int d) 1)))"
    , "(define-fun " <> dmyFn <> " ((d Real) (m Real) (y Real)) " <> dateSort <> " (" <> civilFn <> " (|l4.dmyk| d m y)))"
    , "(define-fun " <> dmyAxFn <> " ((d Real) (m Real) (y Real)) Bool (and (" <> sdefFn <> " (|l4.anchor| m y)) (" <> cdefFn <> " (|l4.dmyk| d m y))"
        <> " (let ((a (|l4.anchor| m y)) (di (to_int d))) (=> (and (<= 1 di) (<= di (|l4.dim| (|l4.monthI| a) (|l4.yearI| a)))) (= (" <> civilFn <> " (|l4.dmyk| d m y)) (" <> dateCtor <> " di (|l4.monthI| a) (|l4.yearI| a)))))))"
    ]) of
    Right cmds -> cmds
    Left why -> error ("L4.Prove.Lower: the declarations of day numbers do not parse: " <> Text.unpack why)
 where
  -- the days of a year before the first of each month, in a year that is not a leap year
  daysBeforeMonth = foldr (\(m, n) rest -> "(ite (= m " <> tshow' m <> ") " <> tshow' n <> " " <> rest <> ")") "334"
    (zip [1 :: Int ..] [0, 31, 59, 90, 120, 151, 181, 212, 243, 273, 304 :: Int])
  tshow' :: Int -> Text
  tshow' = Text.pack . show

-- | State a fact about day numbers of the term being lowered. A fact is a Boolean
-- over the same names the term reads, so that it is written in the scope the term
-- is: the goal's, or the body of one rule, whose facts the rule's companion
-- ('factsCompanion') collects, and each call of the rule states again.
recordFact :: SExpr -> L ()
recordFact f = when (f /= tru) $ modify \st -> st { lsAxioms = f : st.lsAxioms }

-- | Lower in a scope of its own for facts: what @act@ states is given back,
-- oldest first, and what the caller had stated is as it was.
inFactScope :: L a -> L (a, [SExpr])
inFactScope act = do
  outer <- gets (.lsAxioms)
  modify \st -> st { lsAxioms = [] }
  r <- act
  inner <- gets (.lsAxioms)
  modify \st -> st { lsAxioms = outer }
  pure (r, reverse inner)

-- | The goal's facts, asserted: the real calendar satisfies them all.
dayFacts :: LState -> [SExpr]
dayFacts st = case reverse st.lsAxioms of
  [] -> []
  fs -> [SList [Atom "assert", sAnd fs]]

-- | Is this definition the library's @Date day month year@ (daydate.l4, which
-- gives @Date@ two other meanings, over one number and over a DATE; this is the
-- one over three numbers)? @Date@ is the entry to a date for a rule that works in
-- days and months, and `Months since year start to days`, which it calls, calls
-- itself once for each month before the one asked for, so a script cannot say it
-- as it is written: it is recursion. What it computes is the day number of the
-- first of the month the month number names (past 12 it counts on into the
-- following years, below 2 it stays in January) less the day number of the first
-- of January of the year, and the lowering says that in closed form, so that a
-- proof about @Date@ is a proof about the day number of a date
-- ('dayNumberDeclarations'). That is the library's meaning only if the library's
-- definitions are what is reached, so every definition @Date@ reaches must pass
-- two checks, and all five must be reached. The printed text must be one of
-- 'libraryDateDefinitions' (a plain natural-language annotation in square brackets
-- and the white space between words left out, a name or a string compared exactly:
-- 'normalisedText'). And every name in the definition, the whole of it, must be
-- bound to a binder the definition defines itself, to a definition in @decides@ (the
-- outermost @Decide@s of the modules) that passes the same checks, or to a builtin
-- on 'libraryDateBuiltins', by unique ('resolvesToKnown'): the text cannot say what a name is bound to, since
-- two names can print alike (@`y _`@ prints as @y@) and a section @GIVEN@ or an
-- @ASSUME@ is in no printed text. A name or a module does not say what a
-- definition does, and @JL4_LIBRARY_PATH@ can give a different @daydate@. Where any
-- check fails, @Date@ is not read as the library's but as it is written, like any
-- rule: if it still reaches `Months since year start to days` that is a refusal as
-- recursion, by name, and if it does not (a @Date@ that is @DATE_FROM_DMY day month
-- year@, or one of the user's own in a file with no @daydate@) it is lowered as
-- written, and proved and refuted as the evaluator would say.
-- (Decided by Claude 2026-12-18, pending Meng's review: recognition by text and
-- by resolution, over a change to the library, which every rule that calls @Date@
-- would be evaluated through.)
isLibraryDate :: Map Unique (Decide Resolved) -> Decide Resolved -> Bool
isLibraryDate decides = isJust . libraryDateBuiltinsUsed decides

-- | Whether a definition is the library's @Date@ (see 'isLibraryDate'), and if it
-- is, the builtins the five definitions between them refer to.
libraryDateBuiltinsUsed :: Map Unique (Decide Resolved) -> Decide Resolved -> Maybe (Set Unique)
libraryDateBuiltinsUsed decides d0@(MkDecide _ _ (MkAppForm _ r0 _ _) _) =
  case libraryDateDefinitions of
    dateText : _
      | normalisedDefinition d0 == dateText ->
          -- all five are reached: a name that a definition reads and that is not a
          -- definition at all (an ASSUME of a number where `Months in a year` is 12) is
          -- not checked by what it is, so it must not be one that the five need
          reach (Set.singleton (getUnique r0)) [d0] [dateText] Set.empty
    _ -> Nothing
 where
  reach _ [] acc builtins
    | Set.fromList acc == Set.fromList libraryDateDefinitions = Just builtins
    | otherwise = Nothing
  reach seen (d : rest) acc builtins = do
    used <- resolvesToKnown decides d
    let reachedNow = nubOrd [ u | r <- toList d, let u = getUnique r, Map.member u decides, not (Set.member u seen) ]
        ds = [ d' | u <- reachedNow, Just d' <- [Map.lookup u decides] ]
        texts = map normalisedDefinition ds
    if all (`elem` libraryDateDefinitions) texts
      then reach (seen <> Set.fromList reachedNow) (ds <> rest) (texts <> acc) (builtins <> used)
      else Nothing

-- | The builtins that the library's five definitions refer to, each by its unique
-- (never by its name: a name can be written to print as a builtin's). This is
-- exactly the set they use (measured 2026-12-18 on the daydate.l4 of this tree: a
-- test compares it with what the five refer to), and the check below accepts a
-- reference to nothing else that the definitions do not define themselves or reach
-- as a definition of their own:
--
-- * types: @NUMBER@, @BOOLEAN@, @DATE@;
-- * functions: @FLOOR@, @DATE_SERIAL@, @DATE_FROM_SERIAL@, @DATE_FROM_DMY@;
-- * the operators, which the type checker resolves to builtins of their own:
--   @PLUS@, @MINUS@, @TIMES@, @DIVIDED BY@, @MODULO@, @LESS THAN@ (on numbers),
--   @OR@, @AND@, @NOT@ and @EQUALS@.
--
-- (Decided by Claude 2026-12-18, pending Meng's review: a definition that refers
-- to any other builtin, @CEILING@ for @FLOOR@ say, is not the library's.)
libraryDateBuiltins :: Set Unique
libraryDateBuiltins = Set.fromList
  [ TC.numberUnique, TC.booleanUnique, TC.dateUnique
  , TC.floorUnique, TC.dateSerialUnique, TC.dateFromSerialUnique, TC.dateFromDMYUnique
  , TC.plusUnique, TC.minusUnique, TC.timesUnique, TC.divideUnique, TC.moduloUnique
  , TC.ltNumberUnique, TC.orUnique, TC.andUnique, TC.notUnique, TC.equalsUnique
  ]

-- | Does every name in this definition, the whole of it (its inputs and their
-- types, its result type, its head and the names it is also known by, and its
-- body), resolve to one of three things, and if so which builtins does it use?
--
-- 1. a binder that the definition itself defines: its head, its inputs, and every
--    name defined inside it (@WHERE@ and @LET@ names with their inputs);
-- 2. a definition in @decides@, which 'libraryDateBuiltinsUsed' then checks in turn.
--    @decides@ is 'foldTopLevelDecides' of each module, which is
--    @Optics.foldMapOf Optics.gplate@ (Syntax.hs): it takes the outermost @Decide@s,
--    that is, any @Decide@ that is not inside another one, wherever it sits, so it
--    is not only those written at the top of a module or a section. Measured on
--    2026-12-18 with a throwaway unit test: a @Decide@ in a section is taken, so is
--    the name a @LET@ binds in a directive (@#EVAL LET lv BE 1 IN lv@), and neither a
--    @WHERE@ nor a @LET@ local of a rule is. (A @Decide@ nested in an @ASSUME@ or a
--    @DECLARE@ would be taken the same way, by the code; none was built.) That is
--    harmless today: each one taken is checked like any other, by text and by
--    resolution, and none is in scope of the five, whose references resolve to
--    definitions of their own module or an import;
-- 3. a builtin on 'libraryDateBuiltins', by unique.
--
-- A reference to a binder or a definition must also be written as that binder or
-- definition is declared, letter for letter ('rawName'). Anything else is refused:
-- a section @GIVEN@, an @ASSUME@, a field of a record, a name from another module
-- that is not a definition, a builtin that is not on the list, a name that did not
-- resolve. (Decided by Claude 2026-12-18, pending Meng's review: refusing too much
-- is the safe direction, and it costs a copy of the library that reads a section
-- @GIVEN@ or an @ASSUME@ where the library has a definition.)
--
-- Why this closes what the printed text leaves open. Two names can print as the
-- same text (@`y _`@ prints as @y@, 'L4.Print.mixfixHeadKeyword'), and a
-- section @GIVEN@ is in neither the printed text of a definition nor in
-- @decides@, so a reference written @y@ could resolve to one while the text read
-- as the library's. The text says what shape a definition has and what it writes
-- at each place; this says what each name written is bound to. Together: the
-- binders a definition defines are written in its text, once each, and the library's
-- are written under distinct names within a definition (checked of each of the
-- five, 2026-12-18), so a candidate whose text is the library's has binders that
-- print distinct names; every name in it is exactly the declared name of a binder
-- of its own or of a definition checked in turn, or is a builtin by unique; so it
-- is bound to what the library's is, or the check refuses it. What it leaves to the
-- resolver is that a name written as a builtin's is bound to that builtin: builtins
-- are matched by unique and not by the name written beside it. A name that is a
-- builtin's own can be taken from it only by a binder or a definition of that name,
-- and those the check sees; a section @GIVEN@ of such a name is an ambiguity error
-- (tried by the second adversarial pass, 2026-12-18, with @GIVEN FLOOR@).
resolvesToKnown :: Map Unique (Decide Resolved) -> Decide Resolved -> Maybe (Set Unique)
resolvesToKnown decides d = fmap mconcat (traverse one rs)
 where
  rs = toList d
  declared :: Decide Resolved -> Map Unique [RawName]
  declared x = Map.fromListWith (<>) [ (u, [rawName n]) | Def u n <- toList x ]
  own = declared d
  one :: Resolved -> Maybe (Set Unique)
  one = \case
    Def {} -> Just Set.empty
    OutOfScope {} -> Nothing
    Ref w u _
      | Just ns <- Map.lookup u own, rawName w `elem` ns -> Just Set.empty
      | Just t <- Map.lookup u decides, Just ns <- Map.lookup u (declared t), rawName w `elem` ns -> Just Set.empty
      | Set.member u libraryDateBuiltins -> Just (Set.singleton u)
      | otherwise -> Nothing

-- | A definition as 'libraryDateDefinitions' reads it (this is what the text says;
-- what each name in it is bound to is 'resolvesToKnown'): its printed text, with a
-- natural-language annotation (in square brackets) left out and white space
-- between words as one space. A quoted name (between backticks) and a string
-- (between double quotes) are read as what they are, character for character,
-- whatever is in them: a @[@ or a @]@ in a name is a character of the name, and a
-- run of spaces in one is part of it.
--
-- Only a PLAIN annotation is left out: a @[@, then text with none of @[@, a
-- backtick, a double quote or a backslash in it, up to the first @]@. Anything
-- else that begins with a @[@ is not left out: the @[@ stays in the text as a
-- character, and so does what follows, which is read as text; a @[@ with no @]@
-- after it stays too. The library's five definitions have annotations of letters,
-- spaces, @%name%@ and @/@ only (daydate.l4), so they are left out, and every
-- other kind is kept in the text, where the library's has no @[@, @]@, backslash
-- or backtick from an annotation, so that text does not match.
--
-- Why this cannot hide code. The printer writes a @[@ outside a name and a string
-- only to open an annotation ('L4.Print.inlineNlgOf'), and then writes the
-- annotation's text with every @]@ in it as @\\]@ (an escape pair already in the
-- text is stepped over, a lone trailing backslash is doubled), a reference to a
-- name as @%name%@ with the name in backticks if it needs them, and one @]@ to
-- close it ('L4.Print.escapeInlineNlgText'). So a plain annotation, with no
-- backslash and no backtick in it, has no @]@ in it at all: the first @]@ after
-- its @[@ is the printer's closing one, and what is left out lies entirely inside
-- that one annotation. An annotation that is not plain is not left out at all.
-- Inside one that is kept, a @[@ is read again as an opening: it can leave out
-- a plain stretch up to the first @]@ after it, which can only be the closing @]@
-- of the annotation that holds it (a @]@ before that would be escaped, with a
-- backslash, so the stretch would not be plain), so it leaves out text of that
-- annotation and no more; and the @[@ that opened that annotation is in the text,
-- so the text is not the library's. (The first version dropped everything from a
-- @[@ to the next @]@, across names, and a refuter hid a changed Date behind a
-- @[@ in one name and a @]@ in a later one. The second dropped to the first @]@
-- of an annotation, which is the escaped one, so an annotation holding @] ... [@
-- could let text of the annotation stand where code is, and swallow its own
-- closing @]@.)
-- (Decided by Claude 2026-12-18, pending Meng's review: a faithful copy whose
-- annotation has a @[@, a backslash, a backtick or a double quote is not
-- recognised, and its Date is refused as recursion.)
normalisedDefinition :: Decide Resolved -> Text
normalisedDefinition = normalisedText . prettyLayout

-- | 'normalisedDefinition' of a printed text.
normalisedText :: Text -> Text
normalisedText = Text.pack . render . outside . Text.unpack
 where
  outside :: String -> [Piece]
  outside = \case
    [] -> []
    '`' : cs -> let (name, rest) = break (== '`') cs in Chunk ('`' : name <> take 1 rest) : outside (drop 1 rest)
    '"' : cs -> let (str, rest) = quoted cs in Chunk ('"' : str) : outside rest
    '[' : cs
      | (content, ']' : rest) <- break (== ']') cs
      , not (any (`elem` ("[`\"\\" :: String)) content) -> Gap : outside rest
      | otherwise -> Chunk "[" : outside cs
    c : cs
      | isSpace c -> Gap : outside cs
      | otherwise -> Chunk [c] : outside cs
  -- the rest of a string up to and including its closing quote: a backslash
  -- takes the character after it with it, as the printer writes one
  quoted :: String -> (String, String)
  quoted = \case
    [] -> ([], [])
    '\\' : c : cs -> let (str, rest) = quoted cs in ('\\' : c : str, rest)
    '"' : cs -> ("\"", cs)
    c : cs -> let (str, rest) = quoted cs in (c : str, rest)
  render :: [Piece] -> String
  render = dropWhileEnd (== ' ') . dropWhile (== ' ') . collapse
  collapse :: [Piece] -> String
  collapse = \case
    Gap : Gap : ps -> collapse (Gap : ps)
    Gap : ps -> ' ' : collapse ps
    Chunk cs : ps -> cs <> collapse ps
    [] -> []

-- | A piece of a printed text: white space or an annotation (one space between
-- words, however many) or characters that count as they are.
data Piece = Gap | Chunk String

-- | See 'isLibraryDate'.
libraryDateDefinitions :: [Text]
libraryDateDefinitions =
  [ Text.unwords
      [ "GIVEN day IS NUMBER month IS NUMBER year IS NUMBER GIVETH DATE DECIDE Date day month"
      , "year AKA `Days to date` IS DATE_FROM_SERIAL OF (((jan1serial PLUS monthDays) PLUS day)"
      , "MINUS 1) WHERE DECIDE jan1serial IS DATE_SERIAL OF (DATE_FROM_DMY OF 1, 1, year) DECIDE"
      , "monthDays IS `Months since year start to days` OF month, year"
      ]
  , Text.unwords
      [ "GIVEN month IS NUMBER year IS NUMBER GIVETH NUMBER DECIDE `Months since year start to"
      , "days` month year IS IF (month LESS THAN 2) THEN 0 ELSE ((`Days in month` OF m, year)"
      , "PLUS (`Months since year start to days` OF (month MINUS 1), year)) WHERE DECIDE m IS"
      , "(FLOOR OF month) MINUS 1"
      ]
  , Text.unwords
      [ "GIVEN month IS NUMBER year IS NUMBER GIVETH NUMBER DECIDE `Days in month` month year IS"
      , "IF (m EQUALS 4 OR m EQUALS 6 OR m EQUALS 9 OR m EQUALS 11) THEN 30 ELSE (IF (m EQUALS 2)"
      , "THEN (IF (`is leap year` OF y) THEN 29 ELSE 28) ELSE 31) WHERE DECIDE m IS 1 PLUS"
      , "(((FLOOR OF month) MINUS 1) MINUS ((FLOOR OF ((month MINUS 1) DIVIDED BY `Months in a"
      , "year`)) TIMES `Months in a year`)) DECIDE y IS (FLOOR OF year) PLUS (FLOOR OF (month"
      , "DIVIDED BY `Months in a year`))"
      ]
  , Text.unwords
      [ "GIVEN year IS NUMBER GIVETH BOOLEAN DECIDE `is leap year` year IS ((y MODULO 4) EQUALS 0"
      , "AND (NOT (y MODULO 100) EQUALS 0)) OR (y MODULO 400) EQUALS 0 WHERE DECIDE y IS FLOOR OF"
      , "year"
      ]
  , Text.unwords
      [ "DECIDE `Months in a year` IS 12"
      ]
  ]

-- | The whole number a Real is the floor of: a number written out, or the
-- Int a Real was made from, directly, and @to_int@ otherwise.
floorInt :: SExpr -> SExpr
floorInt = \case
  SList [Atom "to_real", x] -> x
  v | Just q <- readRational v -> signedInt (floor q)
  v -> SList [Atom "to_int", v]
 where
  signedInt :: Integer -> SExpr
  signedInt n | n < 0 = SList [Atom "-", intLit (negate n)]
              | otherwise = intLit n

-- | The whole number at least 1 that an expression is written as: a literal, or
-- a name for one (a rule with no inputs whose body is a literal, or another such
-- name, as @`Months in a year`@ in daydate.l4 is). Where a script reaches a date,
-- a FLOOR of a quotient by such a number and a MODULO by one are written in the
-- Ints, by two identities that hold of every real @a@ and every whole @k@ at
-- least 1, so that neither the value nor the definedness of the term changes:
-- @floor (a / k) = (floor a) div k@, and
-- @a mod k = (a - floor a) + ((floor a) mod k)@
-- (the floor-modulo of 'Modulo'; SMT-LIB's @mod@ agrees with it where the
-- divisor is above zero). A divisor that is not such a number, or a script with
-- no date in it, is written as before. (Decided by Claude 2026-12-18, pending
-- Meng's review.)
positiveIntegerConstant :: ProveEnv -> Expr Resolved -> Maybe Integer
positiveIntegerConstant env = go (8 :: Int)
 where
  -- the count stops a name that is written as itself
  go left e
    | left == 0 = Nothing
    | otherwise = case e of
        Lit _ (NumericLit _ q) | denominator q == 1, q >= 1 -> Just (numerator q)
        App _ r []
          | Just (MkDecide _ _ (MkAppForm _ _ [] _) body) <- Map.lookup (getUnique r) env.peDecides ->
              go (left - 1) body
        _ -> Nothing

-- | The two sides and the divisor of a quotient whose divisor is such a number. It matches a read-back
-- node itself, so its caller guards it ('guardReadBack').
quotientByConstant :: ProveEnv -> Expr Resolved -> Maybe (Expr Resolved, Expr Resolved, Integer)
quotientByConstant env = \case
  DividedBy _ a b -> withConstant a b
  App _ r [a, b] | getUnique r == TC.divideUnique -> withConstant a b
  _ -> Nothing
 where
  withConstant a b = (a, b,) <$> positiveIntegerConstant env b

-- | An SMT-LIB @Int@ literal that is not below zero.
intLit :: Integer -> SExpr
intLit = Atom . Text.pack . show

-- | Put a term in place of a name in the term that reads it, bound once where
-- it is not already a name or a number, so that a long term is written once.
bindOnce :: SExpr -> (SExpr -> SExpr) -> L SExpr
bindOnce v f
  | isName v = pure (f v)
  | otherwise = do
      k <- gets ((+ 1) . (.lsFresh))
      modify \st -> st { lsFresh = k }
      let sym = "|l4.q" <> Text.pack (show k) <> "|"
      pure (SList [Atom "let", SList [SList [Atom sym, v]], f (Atom sym)])
 where
  isName = \case
    Atom _ -> True
    c -> isConstant c

-- | The types that hold a date, directly or through a field.
datedTypes :: Map Unique [CtorDef] -> Set Unique
datedTypes ts = grow Set.empty
 where
  grow acc =
    let acc' = Set.fromList [ u | (u, cds) <- Map.toList ts, any (any (holdsDate acc) . (.cdFields)) cds ]
    in if acc' == acc then acc else grow acc'
  holdsDate acc = \case
    SDate -> True
    SData v -> Set.member v acc
    _ -> False

-- | The types that hold a date and that a value the solver chooses can be of,
-- each after the ones it holds, or a refusal when one holds itself: what makes
-- a value of it well formed is written once for the type, and a type that
-- contains itself would need that written in terms of itself.
wfPlan :: LState -> Either Text [Unique]
wfPlan st = reverse . snd <$> foldM (visit Set.empty) (Set.empty, []) roots
 where
  dated = datedTypes st.lsTypes
  roots = nubOrd [ u | fv <- st.lsFree, SData u <- [fv.fvSort], Set.member u dated ]
  held u = nubOrd [ v | cd <- Map.findWithDefault [] u st.lsTypes, SData v <- cd.cdFields, Set.member v dated ]
  visit path (done, out) u
    | Set.member u done = Right (done, out)
    | Set.member u path = Left "out of fragment: a DATE inside a type that contains itself"
    | otherwise = do
        (done', out') <- foldM (visit (Set.insert u path)) (done, out) (held u)
        Right (Set.insert u done', u : out')

-- | What makes a value of this sort a real date, or a record of real dates:
-- 'Nothing' of a sort that holds none.
wfOf :: LState -> Sort -> SExpr -> Maybe SExpr
wfOf st srt' e = case srt' of
  SDate -> Just (SList [Atom wfDateFn, e])
  SData u | Set.member u (datedTypes st.lsTypes) -> Just (SList [Atom (wfName st u), e])
  _ -> Nothing

wfName :: LState -> Unique -> Text
wfName st u = "|l4.wf." <> Text.dropAround (== '|') (Map.findWithDefault "?" u st.lsSymbols) <> "|"

-- | For each such type, a function of a value that says its dates are real. A
-- field of a constructor is read only when the value is built by that
-- constructor, so the claim is guarded by its tester, as a field read is.
wfDefinitions :: LState -> [SExpr]
wfDefinitions st = case wfPlan st of
  Left _ -> []   -- 'lowerAsking' refuses first
  Right us -> map define us
 where
  v = Atom "|l4.v|"
  define u =
    let cds = Map.findWithDefault [] u st.lsTypes
        clause cd =
          let fields = [ w | (sel, f) <- zip cd.cdSelectors cd.cdFields, Just w <- [wfOf st f (SList [Atom sel, v])] ]
          in case cds of
               [_] -> sAnd fields
               _   -> sImplies (constructorTester cd.cdSymbol v) (sAnd fields)
    in SList [ Atom "define-fun", Atom (wfName st u)
             , SList [SList [v, sortExpr st (SData u)]], Atom "Bool", sAnd (map clause cds) ]

-- | The claim that every date the solver chose is a real one: an input of the
-- assertion that is a date, or holds one at any depth. The solver is free to
-- choose nothing else: a date that is computed is built by @DATE_FROM_DMY@,
-- whose definedness says it is a real one.
wellFormed :: LState -> [SExpr]
wellFormed st =
  [ SList [Atom "assert", w] | fv <- reverse st.lsFree, Just w <- [wfOf st fv.fvSort (Atom fv.fvSymbol)] ]

-- | What @l4 prove@ refuses by name of what reads the clock, or builds a date from
-- text, the ledger, or another time: every built-in whose type mentions a DATE
-- and that is not lowered, with what to say of it. (@DATE_SERIAL@ and
-- @DATE_FROM_SERIAL@ are lowered since 2026-12-18, see 'dayNumberDeclarations';
-- where day numbers are refused ('lowerAtoms'), they are refused with these. These
-- are refused by name wherever 'lowerAtoms' lowers, whatever dates it reads.)
dateRefusals :: [(Unique, Text)]
dateRefusals =
  [ (TC.dateFromTextUnique, "DATEVALUE (text read as a date)")
  , (TC.todaySerialUnique, "TODAY (it reads the clock)")
  , (TC.rulesEffectiveDateUnique, "RULES EFFECTIVE DATE (it is the date the rules are applied at)")
  , (TC.datetimeDateUnique, "DATETIME_DATE")
  , (TC.datetimeFromDTZUnique, "DATETIME_FROM_DTZ")
  , (TC.everBetweenUnique, "EVER BETWEEN (a question about the ledger over a period of time)")
  , (TC.alwaysBetweenUnique, "ALWAYS BETWEEN (a question about the ledger over a period of time)")
  , (TC.whenLastUnique, "WHEN LAST (a question about the ledger over a period of time)")
  , (TC.whenNextUnique, "WHEN NEXT (a question about the ledger over a period of time)")
  , (TC.valueAtUnique, "VALUE AT (a question about the ledger over a period of time)")
  , (TC.evalAsOfSystemTimeUnique, "EVAL AS OF SYSTEM TIME")
  , (TC.evalUnderValidTimeUnique, "EVAL UNDER VALID TIME")
  , (TC.evalUnderRulesEffectiveAtUnique, "EVAL UNDER RULES EFFECTIVE AT")
  , (TC.evalUnderRulesEncodedAtUnique, "EVAL UNDER RULES ENCODED AT")
  , (TC.periodCountedByUnique, "PERIOD_COUNTED_BY")
  ]

-- | A day, a month and a year that are three whole numbers, as written: for a
-- date the rule writes, to be one of the check's sample values.
wholeLiteral :: SExpr -> Maybe Integer
wholeLiteral e = case readRational e of
  Just r | denominator r == 1 -> Just (numerator r)
  _ -> Nothing

----------------------------------------------------------------------------
-- Terms
----------------------------------------------------------------------------

tru, fls :: SExpr
tru = Atom "true"
fls = Atom "false"

-- | Smart constructors that keep the definedness terms readable: most of them
-- are @true@, and an @and@ of @true@s is noise in a golden.
sAnd :: [SExpr] -> SExpr
sAnd xs = case nubOrd (filter (/= tru) xs) of
  []  -> tru
  [x] -> x
  ys | fls `elem` ys -> fls
     | otherwise -> SList (Atom "and" : ys)

sImplies :: SExpr -> SExpr -> SExpr
sImplies a b
  | b == tru  = tru
  | a == tru  = b
  | otherwise = SList [Atom "=>", a, b]

sOr :: SExpr -> SExpr -> SExpr
sOr a b
  | a == tru || b == tru = tru
  | otherwise = SList [Atom "or", a, b]

sIte :: SExpr -> SExpr -> SExpr -> SExpr
sIte c t e
  | t == e    = t
  | otherwise = SList [Atom "ite", c, t, e]

sApp :: Text -> [SExpr] -> SExpr
sApp f [] = Atom f
sApp f xs = SList (Atom f : xs)

-- | What stands for the value of a REFUSE until its sort is known: a symbol no
-- script declares, so that a script it reached would be rejected, and 'lowerAsking'
-- refuses before it is (the scan for 'refusedAtom').
refusedAtom :: Text
refusedAtom = "|l4.refused|"

-- | A REFUSE. It is a point where the question is not decided, so it is not
-- defined: whatever reads it, where L4 would evaluate it, raises a refusal, which
-- is said as a division by zero is said (@def@ is false), reported differently
-- ('L4.Cli.Prove': a raise is refuted, a refusal is unknown) and given its
-- value only by the position that learns its sort ('asSort'). Its value is never
-- observable, because the script asks for @defined AND goal@. Like every term of the
-- sort 'PRefused', its value is exactly 'refusedAtom', and what is built from two of
-- them (an IF whose arms both refuse, a CONSIDER) is again exactly that. (A term of
-- the sort 'PCtor' is not: its symbol is one of @|l4.pending.N|@.)
refusedTerm :: Term
refusedTerm = TermF (Atom refusedAtom) fls (SPending PRefused) fls Nothing

isPending :: Sort -> Bool
isPending = \case
  SPending _ -> True
  _ -> False

-- | A constructor with no fields of a type that takes a parameter (@NOTHING@ is the
-- first), as a term of the sort 'PCtor' of the type: defined, and standing for itself
-- until the position it is in tells which instance it is of ('asSort'). The symbol
-- is one the script never declares ('pendingPrefix'), one for each constructor.
pendingCtor :: Unique -> Unique -> L Term
pendingCtor base ctor = do
  known <- gets (Map.toList . (.lsPending))
  sym <- case [ a | (a, c) <- known, c == ctor ] of
    a : _ -> pure a
    [] -> do
      let a = pendingPrefix <> Text.pack (show (length known + 1)) <> "|"
      modify \st -> st { lsPending = Map.insert a ctor st.lsPending }
      pure a
  pure (TermF (Atom sym) tru (SPending (PCtor base)) tru Nothing)

-- | What two pending sorts are in one position: a REFUSE is any, and the
-- constructors of a type are that type's.
joinPending :: Pending -> Pending -> Maybe Pending
joinPending a b = case (a, b) of
  (PRefused, x) -> Just x
  (x, PRefused) -> Just x
  (PCtor x, PCtor y) | x == y -> Just a
  _ -> Nothing

-- | Give a term of a pending sort the sort its position needs: a REFUSE's value
-- becomes the placeholder of that sort ('placeholderOf'), a constructor's the constructor
-- of the instance it stands for, and their definedness stays what it was. A pending sort
-- takes another pending sort when they join ('joinPending'). A term of
-- any other sort is not touched, and a check of its sort is the caller's.
asSort :: ProveEnv -> Sort -> Term -> L Term
asSort _ s t = case (t.srt, s) of
  (SPending p, SPending q) -> case joinPending p q of
    Just j -> pure t { srt = SPending j }
    Nothing -> refuse "out of fragment: a value whose type cannot be told from where it is used"
  (SPending PRefused, _)
    | t.val == Atom refusedAtom -> do
        ph <- placeholderOf s
        pure t { val = ph, srt = s }
  (SPending (PCtor base), SData k) -> do
    -- A local of a pending sort is bound by name where it is used more than once ('shareLocal'), so
    -- what has to be rewritten is the value of the term and the value of each binding it names,
    -- directly or through another: each binding once, however often it is named (a chain of locals
    -- that each name the one before twice is as long as the chain, not twice as long at each step).
    st0 <- get
    let bindings = Map.fromList [ b | gs <- Map.elems st0.lsBound, g <- gs, b <- g ]
        namesOf seen = \case
          [] -> seen
          a : as
            | Set.member a seen -> namesOf seen as
            | Just e <- Map.lookup a bindings -> namesOf (Set.insert a seen) (atomsOf e <> as)
            | otherwise -> namesOf seen as
        named = Set.toList (namesOf Set.empty (atomsOf t.val))
    -- the placeholder of the instance, where a REFUSE was joined with a constructor
    ph <- if mentionsRefused t.val || any (mentionsRefused . (bindings Map.!)) named
            then Just <$> placeholderOf s else pure Nothing
    st <- get
    let ctors = Map.findWithDefault [] k st.lsTypes
        -- a symbol of a constructor, or the placeholder a REFUSE is, at this instance
        swap = \case
          Atom a
            | a == refusedAtom -> ph
            | Just cu <- Map.lookup a st.lsPending ->
                listToMaybe [ Atom cd.cdSymbol | cd <- ctors, getUnique cd.cdResolved == cu, null cd.cdFields ]
          Atom a -> Just (Atom a)
          SList xs -> SList <$> traverse swap xs
    if baseOf st k /= base
      then refuse "out of fragment: a value built by a constructor of one type where another is expected"
      else case (swap t.val, traverse (\n -> (,) n <$> swap (bindings Map.! n)) named) of
        (Just v, Just rewritten) -> do
          let new = Map.fromList rewritten
          unless (null rewritten) $
            modify \st' -> st' { lsBound = Map.map (map (map (\(sy, e) -> (sy, Map.findWithDefault e sy new)))) st'.lsBound }
          pure t { val = v, srt = s
                 , fdefs = case (v, t.val) of
                     (Atom c, Atom a) | Map.member a st.lsPending -> Just (c, [])
                     _ -> Nothing }
        _ -> refuse "out of fragment: a value built by a constructor that its type does not have with no fields"
  (SPending _, _) -> refuse "out of fragment: a REFUSE or a NOTHING whose type cannot be told from where it is used"
  _ -> pure t

-- | Two terms that stand in one position, of one sort (the arms of an IF, the two
-- sides of an EQUALS): a pending one takes the other's sort. Two of different
-- sorts are the refusal this is told.
unifyTwo :: ProveEnv -> Text -> Term -> Term -> L (Term, Term)
unifyTwo env why a b
  | a.srt == b.srt = pure (a, b)
  | SPending p <- a.srt, SPending q <- b.srt = case joinPending p q of
      Just j -> (,) <$> asSort env (SPending j) a <*> asSort env (SPending j) b
      Nothing -> refuse why
  | isPending a.srt = (\a' -> (deadLike a b a', b)) <$> asSort env b.srt a
  | isPending b.srt = (\b' -> (a, deadLike b a b')) <$> asSort env a.srt b
  | otherwise = refuse why

-- | A REFUSE that has taken the sort of a term built by a known constructor stands in its
-- place as that constructor with no field defined and its head not reached, so that
-- a join of the two keeps what the other builds: a field of the join is defined where
-- the other arm is taken and its field is, and the REFUSE arm adds nothing to what
-- reading a field of it needs (it is not defined at all). The placeholder it is given
-- as a value is never read where this is false.
-- (Decided by Claude 2026-12-19, pending Meng's review, on a finding of the adversarial passes.)
deadLike :: Term -> Term -> Term -> Term
deadLike before sibling after
  | before.srt == SPending PRefused, Just (c, fds) <- sibling.fdefs = after { fdefs = Just (c, map (const fls) fds) }
  | otherwise = after

-- | Terms that stand in one position (the arms of a CONSIDER), of one sort.
unifyAll :: ProveEnv -> Text -> [Term] -> L [Term]
unifyAll env why ts = case nubOrd [ t.srt | t <- ts, not (isPending t.srt) ] of
  [] -> case foldM joinPending PRefused [ p | SPending p <- map (.srt) ts ] of
    Just j -> traverse (asSort env (SPending j)) ts
    Nothing -> refuse why
  [s] -> do
    -- a REFUSE among them stands in the place of the first of the others that is built by a known constructor
    let sibling = listToMaybe [ t | t <- ts, not (isPending t.srt), isJust t.fdefs ]
    for ts \t -> do
      t' <- asSort env s t
      pure (maybe t' (\sib -> deadLike t sib t') sibling)
  _ -> refuse why

-- | A value of a sort for a REFUSE to stand for, which the script says nothing
-- of that it does not say of every value of the sort: a date is a real one (1
-- January of the year 0: the facts the script states of a date it reaches are
-- true of it), a record is built from placeholders of its fields, an enumeration
-- is its first option, and a type that holds itself is built by its first
-- constructor whose fields do not, as 'uninhabitedTypes' reads a type to have a value
-- at all. It is never observable: it can reach the goal only where the term it
-- stands for is not defined, and the script asks for @defined AND goal@.
placeholderOf :: Sort -> L SExpr
placeholderOf srt' = do
  r <- go Set.empty srt'
  maybe (refuse "out of fragment: a REFUSE of a type that has no value that does not contain itself") pure r
 where
  go :: Set Unique -> Sort -> L (Maybe SExpr)
  go seen = \case
    SBool -> pure (Just fls)
    SReal -> pure (Just (realLit 0))
    SDate -> pure (Just (SList [Atom dateCtor, Atom "1", Atom "1", Atom "0"]))
    s'@(SData u) -> do
      known <- gets (Map.lookup s' . (.lsPh))
      case known of
        Just sym -> pure (Just (Atom sym))
        Nothing
          | Set.member u seen -> pure Nothing
          | otherwise -> do
              ctors <- gets (Map.findWithDefault [] u . (.lsTypes))
              firstCtor s' (Set.insert u seen) ctors
    SPending _ -> pure Nothing
  -- the first constructor whose fields all have a placeholder
  firstCtor _ _ [] = pure Nothing
  firstCtor s' seen (cd : rest) = do
    args <- traverse (go seen) cd.cdFields
    case sequence args of
      Nothing -> firstCtor s' seen rest
      Just xs -> case sApp cd.cdSymbol xs of
        -- a constructor with no fields is its own name
        e@(Atom _) -> pure (Just e)
        e -> do
          n <- gets ((+ 1) . Map.size . (.lsPh))
          let sym = "|l4.ph" <> Text.pack (show n) <> "|"
          modify \st -> st { lsPh = Map.insert s' sym st.lsPh, lsPhDefs = (sym, s', e) : st.lsPhDefs }
          pure (Just (Atom sym))

-- | The sort each type parameter of a type is, as far as a field of type @ty@ that holds a
-- value of sort @s@ tells: a parameter is the sort of a field that is of it, and a field
-- of an instance of a type that takes parameters (a @MAYBE a@, a @Pair a b@) tells
-- those of its arguments. A sort that is pending tells nothing, and a parameter told two
-- different sorts is refused by name.
matchType :: [Unique] -> Type' Resolved -> Sort -> Map Unique Sort -> L (Map Unique Sort)
matchType tvs ty s m = case ty of
  TyApp _ v []
    | v' `elem` tvs -> case (s, Map.lookup v' m) of
        (SPending _, _) -> pure m
        (_, Nothing) -> pure (Map.insert v' s m)
        (_, Just s') | s' == s -> pure m
                     | otherwise -> refuse "out of fragment: a type parameter that two fields give two different types"
    where v' = getUnique v
  TyApp _ r args | SData k <- s -> do
    inst <- gets (Map.lookup k . (.lsInstOf))
    case inst of
      Just (InstMaybe a) | getUnique r == TC.maybeUnique, [t] <- args -> matchType tvs t a m
      Just (InstApplied b sorts) | getUnique r == b, length sorts == length args ->
        foldM (\acc (t, a) -> matchType tvs t a acc) m (zip args sorts)
      _ -> pure m
  _ -> pure m

-- | The sort of a type by its 'Unique': the type is registered if it is not.
typeSort :: ProveEnv -> Unique -> L Sort
typeSort env u = case Map.lookup u env.peTypes of
  Just d@(MkDeclare _ _ (MkAppForm _ tr _ _) _) -> datatypeSort env tr d
  Nothing -> refuse "out of fragment: a type the lowering does not know"

-- | The value of @IF c THEN a ELSE b@ (and of one arm of a BRANCH). Where the two arms are
-- built by the same constructor and @keep@ is true, each field keeps its own definedness
-- ('fdefs'): a field is defined where its arm is taken and it is defined there, and the
-- head is reached where the condition is defined and the arm's head is.
joinArms :: Bool -> Term -> Term -> Term -> Term
joinArms keep tc tt te = case (tt.fdefs, te.fdefs) of
  (Just (c1, f1), Just (c2, f2)) | keep, c1 == c2, length f1 == length f2 ->
    TermF (sIte tc.val tt.val te.val) whole tt.srt
          (sAnd [tc.def, sIte tc.val tt.hdef te.hdef])
          (Just (c1, zipWith (sIte tc.val) f1 f2))
  _ -> term (sIte tc.val tt.val te.val) whole tt.srt
 where whole = sAnd [tc.def, sIte tc.val tt.def te.def]

-- | Might this expression refuse: is a @REFUSE@ in it, or in a local it names, or is a
-- local it names one of a pending sort?
mayRefuse :: Ctx -> Expr Resolved -> Bool
mayRefuse cx e = any isRefuse (universeOf e) || any viaLocal (toList e)
 where
  isRefuse = \case Refuse {} -> True; _ -> False
  viaLocal r = case Map.lookup (getUnique r) cx.cxLocals of
    Just (LPending _ _ le) -> any isRefuse (universeOf le)
    Just (LTerm t) -> isPending t.srt
    Nothing -> False

-- | An expression and every expression inside it.
universeOf :: Expr Resolved -> [Expr Resolved]
universeOf e = e : concatMap universeOf (toListOf (gplate @(Expr Resolved)) e)

lowerExpr :: ProveEnv -> Ctx -> Expr Resolved -> L Term
lowerExpr env cx e = do
  charge 1
  guardReadBack env e
  lowerNode env cx e

-- | The operator whose name 'carameliseNode' reads a call back as this node of ('isBuiltinBinary',
-- 'isBuiltinUnary': the keys of @builtinBinFunctions@ and @builtinUnaryFunctions@ in "L4.Desugar").
readBackOperator :: Expr Resolved -> Maybe Text
readBackOperator = \case
  Plus {}      -> Just "__PLUS__"
  Minus {}     -> Just "__MINUS__"
  Times {}     -> Just "__TIMES__"
  DividedBy {} -> Just "__DIVIDE__"
  Modulo {}    -> Just "__MODULO__"
  Lt {}        -> Just "__LT__"
  Leq {}       -> Just "__LEQ__"
  Gt {}        -> Just "__GT__"
  Geq {}       -> Just "__GEQ__"
  And {}       -> Just "__AND__"
  Or {}        -> Just "__OR__"
  Implies {}   -> Just "__IMPLIES__"
  Cons {}      -> Just "__CONS__"
  Equals {}    -> Just "__EQUALS__"
  Not {}       -> Just "__NOT__"
  _            -> Nothing

-- | The refusal for a node that is read back ('refuseOwnOperator'), named by its constructor. Every
-- place that matches such a node and lowers what is below it by itself, instead of lowering the node
-- through 'lowerExpr', must call this on the node first; the sites are listed in
-- 'refuseOwnOperator'.
guardReadBack :: ProveEnv -> Expr Resolved -> L ()
guardReadBack env e = for_ (readBackOperator e) (refuseOwnOperator env)

-- | The ladder diagram reads a call of one of the operators of 'readBackOperator' back as the
-- built-in's node by its raw name ('carameliseNode'), whichever definition the checker chose,
-- and forgets which it was. Where a date is read, and the file defines something of that name
-- that is not harmless ('ownOperators'), a node of it is refused where it is lowered. A @NOT@, @AND@, @OR@
-- or @IMPLIES@ that the ladder draws as its structure is never lowered (the leaves below it are), so
-- nothing is refused for it, and its leaves are read as written.
--
-- What this guarantees is stated by where it is made: in 'lowerExpr', for every expression that is
-- lowered as an expression (a node is dispatched in 'lowerNode', which only 'lowerExpr' calls), and in
-- each place that matches a read-back node itself and lowers what is below it without lowering the node,
-- through 'guardReadBack'. The places in this module, besides 'lowerNode' and 'readBackOperator', that
-- match or build a node of the constructors of 'readBackOperator' were read one by one (2026-12-19):
--
-- * 'quotientByConstant' matches a quotient (the node, and the checker's call of the built-in), and its
--   caller, the FLOOR branch of 'lowerBuiltin', lowers the two sides of the quotient itself: it is
--   guarded there, and it is the one place found that lowers the sides of a matched node itself;
-- * 'ownOperators' ('comparison') matches the four orders in the body of a definition and lowers nothing;
-- * the table of built-in operators and the case of @NOT@ in 'lowerBuiltin' build the node and lower it
--   through 'lowerExpr';
-- * the FLOOR branch builds the quotient node that it has matched, to guard it;
-- * 'exactValue' builds a node to print a model value and lowers nothing.
--
-- (@L4.Coverage.Rungs@ matches @And@ and @Not@ in the written conditions, to split them into rungs; it
-- lowers nothing.) The list is a reading of this module, not a proof. A match added later that lowers the
-- operands of such a node itself is not covered by this.
-- A script that reaches no date is what it was ('lsDates', which the second pass starts with where the
-- first reached a date), and so are the rungs as the checker wrote them ('AtomsAsWritten'), where a
-- call is the call of the definition chosen.
-- (Decided by Claude 2026-12-19, pending Meng's review: the refusal is conservative, and covers a
-- node that was not read back but sits in the body of a rule that a read-back leaf calls.)
refuseOwnOperator :: ProveEnv -> Text -> L ()
refuseOwnOperator env name = do
  guarded <- gets (\st -> st.lsAtoms && st.lsReadBack && st.lsDates)
  when (guarded && Set.member name env.peOwnOperators) $
    refuse ("out of fragment: this file defines its own `" <> name <> "`")

lowerNode :: ProveEnv -> Ctx -> Expr Resolved -> L Term
lowerNode env cx = \case
  And _ a b -> do
    ta <- bool a; tb <- bool b
    pure (term (SList [Atom "and", ta.val, tb.val]) (sAnd [ta.def, sImplies ta.val tb.def]) SBool)
  Or _ a b -> do
    ta <- bool a; tb <- bool b
    pure (term (SList [Atom "or", ta.val, tb.val]) (sAnd [ta.def, sOr ta.val tb.def]) SBool)
  Implies _ a b -> do
    ta <- bool a; tb <- bool b
    pure (term (SList [Atom "=>", ta.val, tb.val]) (sAnd [ta.def, sImplies ta.val tb.def]) SBool)
  Not _ a -> do
    ta <- bool a
    pure (term (SList [Atom "not", ta.val]) ta.def SBool)
  Equals _ a b -> do
    dates <- dayNumberOperands a b
    case dates of
      -- the day numbers of two dates are equal when the dates are
      Just (da, db) -> pure (term (SList [Atom "=", da.val, db.val]) (sAnd [da.def, db.def]) SBool)
      Nothing -> do
        ta0 <- go a; tb0 <- go b
        (ta, tb) <- unifyTwo env "out of fragment: EQUALS between two different types" ta0 tb0
        when (isPending ta.srt) $ refuse "out of fragment: EQUALS between two values whose type cannot be told"
        d <- equalsDefined Set.empty ta tb
        pure (term (SList [Atom "=", ta.val, tb.val]) d SBool)
  Leq _ a b -> compareOp "<=" a b
  Geq _ a b -> compareOp ">=" a b
  Lt  _ a b -> compareOp "<" a b
  Gt  _ a b -> compareOp ">" a b
  Plus  _ a b -> arith "+" a b
  Minus _ a b -> arith "-" a b
  Times _ a b -> do
    ta <- real a; tb <- real b
    unless (isConstant ta.val || isConstant tb.val) $
      modify \st -> st { lsNonLinear = st.lsNonLinear <|> Just "a product of two non-constant terms" }
    pure (term (SList [Atom "*", ta.val, tb.val]) (sAnd [ta.def, tb.def]) SReal)
  DividedBy _ a b -> do
    ta <- real a; tb <- real b
    unless (isConstant tb.val) $
      modify \st -> st { lsNonLinear = st.lsNonLinear <|> nonConstantDivisor ta }
    pure (term (SList [Atom "/", ta.val, tb.val])
                (sAnd [ta.def, tb.def, nonZero tb.val]) SReal)
  Modulo _ a b -> do
    ta <- real a; tb <- real b
    dates <- gets (.lsDates)
    -- floor-modulo, sign follows the divisor, as Haskell's 'mod' (R-V7)
    value <- case positiveIntegerConstant env b of
      -- in the Ints where the script reaches a date ('positiveIntegerConstant')
      Just k | dates -> bindOnce ta.val \x ->
        let whole = SList [Atom "to_int", x]
            fraction = SList [Atom "-", x, SList [Atom "to_real", whole]]
        in SList [Atom "+", fraction, SList [Atom "to_real", SList [Atom "mod", whole, intLit k]]]
      _ -> do
        let q = SList [Atom "to_real", SList [Atom "to_int", SList [Atom "/", ta.val, tb.val]]]
        pure (SList [Atom "-", ta.val, SList [Atom "*", tb.val, q]])
    pure (term value (sAnd [ta.def, tb.def, isInt ta.val, isInt tb.val, nonZero tb.val]) SReal)
  Percent _ a -> do
    ta <- real a
    pure (term (SList [Atom "/", ta.val, realLit 100]) ta.def SReal)
  Lit _ (NumericLit _ r) -> do
    modify \st -> st { lsLiterals = Set.insert r st.lsLiterals }
    pure (term (realLit r) tru SReal)
  Lit _ (StringLit _ _) -> refuse "out of fragment: a STRING literal"
  -- statute text kept beside the logic: the identity of the connective it sits
  -- in, as the evaluator reads it
  Inert _ _ ctx -> pure (term (case ctx of InertCtxOr -> fls; _ -> tru) tru SBool)
  IfThenElse _ c t e -> do
    tc <- bool c; tt0 <- go t; te0 <- go e
    (tt, te) <- unifyTwo env "out of fragment: IF arms of different types" tt0 te0
    pure (joinArms True tc tt te)
  MultiWayIf _ guards dflt -> do
    td <- go dflt
    -- the arms keep what each builds, as an IF's do, where one of them refuses: elsewhere
    -- the join is what it was (a script of a file with no REFUSE is the script it was)
    let keep = any (mayRefuse cx) (dflt : [ e | MkGuardedExpr _ _ e <- guards ])
    foldrM (\(MkGuardedExpr _ c e) acc0 -> do
              tc <- bool c; te0 <- go e
              (te, acc) <- unifyTwo env "out of fragment: BRANCH arms of different types" te0 acc0
              pure (joinArms keep tc te acc))
           td guards
  Consider _ scrut branches -> lowerConsider env cx scrut branches
  Where _ body locals -> withLocals locals body
  LetIn _ locals body -> withLocals locals body
  Proj _ e f -> do
    te0 <- go e
    -- a REFUSE read for a field is of the type that has the field
    te <- case (te0.srt, Map.lookup (getUnique f) env.peSels) of
      (SPending _, Just (tyU, _, _)) -> typeSort env tyU >>= \s -> asSort env s te0
      _ -> pure te0
    st0 <- get
    case Map.lookup (getUnique f) env.peSels of
      Just (tyU, ctorU, i) | SData k <- te.srt, baseOf st0 k == tyU -> do
        ctors <- gets (Map.findWithDefault [] k . (.lsTypes))
        case [ cd | cd <- ctors, getUnique cd.cdResolved == ctorU ] of
          [cd] | i < length cd.cdFields -> do
            -- a field read on the wrong constructor of a multi-constructor type raises
            let tester = case ctors of
                  [_] -> tru
                  _   -> constructorTester cd.cdSymbol te.val
                fieldDef = case te.fdefs of
                  Just (c, fds) | c == cd.cdSymbol, i < length fds -> sAnd [te.hdef, fds !! i]
                  Just _ -> fls
                  Nothing -> sAnd [te.def, tester]
            pure (term (SList [Atom (cd.cdSelectors !! i), te.val]) fieldDef (cd.cdFields !! i))
          _ -> refuse ("out of fragment: the field `" <> nameOf f <> "`")
      _ -> refuse ("out of fragment: the field `" <> nameOf f <> "`")
  App _ r args -> lowerApp env cx r args
  AppNamed _ r nargs (Just order)
    | all (>= 0) order, sort order == [0 .. length nargs - 1] ->
        lowerApp env cx r [ e | (_, MkNamedExpr _ _ e) <- sortOn fst (zip order nargs) ]
  AppNamed _ r _ _ -> refuse ("out of fragment: a named application of `" <> nameOf r <> "` that supplies a section GIVEN")
  Lam {}        -> refuse "out of fragment: a lambda (higher-order code)"
  List {}       -> refuse "out of fragment: LIST"
  Cons {}       -> refuse "out of fragment: LIST"
  RAnd {}       -> refuse "out of fragment: a regulative expression"
  ROr {}        -> refuse "out of fragment: a regulative expression"
  Regulative {} -> refuse "out of fragment: a regulative expression"
  Event {}      -> refuse "out of fragment: a regulative expression"
  Fetch {}      -> refuse "out of fragment: FETCH performs I/O"
  Env {}        -> refuse "out of fragment: ENV reads the environment"
  -- A REFUSE is a point where the question is not decided: it is not defined, as a
  -- division by zero is not, and its value is the placeholder of whatever sort
  -- its position gives it ('refusedTerm'). Where @l4 coverage@ and the Catala
  -- witness gate lower, it stops the lowering as before.
  Refuse {} -> do
    atoms <- gets (.lsAtoms)
    if atoms then refuse "out of fragment: this kind of expression" else pure refusedTerm
  Post {}       -> refuse "out of fragment: POST performs I/O"
  Record {}     -> refuse "out of fragment: a ledger write"
  ReadCell {}   -> refuse "out of fragment: a ledger read"
  _             -> refuse "out of fragment: this kind of expression"
 where
  go = lowerExpr env cx
  bool e = do
    t <- go e >>= asSort env SBool
    if t.srt == SBool then pure t else refuse "out of fragment: a non-BOOLEAN condition"
  real e = do
    t <- go e >>= asSort env SReal
    if t.srt == SReal then pure t else refuse "out of fragment: arithmetic on a non-NUMBER"
  compareOp op a b = do
    dates <- dayNumberOperands a b
    case dates of
      -- the day numbers of two dates are ordered as the dates are
      Just (da, db) -> do
        days <- gets (.lsDays)
        when days $ recordFact (SList [Atom olemmaFn, da.val, db.val])
        pure (term (dateCompare op da.val db.val) (sAnd [da.def, db.def]) SBool)
      Nothing -> do
        ta0 <- go a
        if ta0.srt == SDate
          -- two dates, in the order the evaluator gives them (year, month, day). A comparison
          -- that is read back as its operator ('carameliseNode', which the ladder diagram
          -- applies to the conditions `l4 coverage` takes as cover points) is no longer the
          -- call of the overload at DATE that 'dayNumberOperands' recognises, and which overload it
          -- was is forgotten: it is the calendar's order where no definition of this name is
          -- anything else ('refuseOwnOperator', in 'lowerExpr', for every node that is lowered through it, and so in every branch)
          then do
            tb <- go b >>= asSort env SDate
            unless (tb.srt == SDate) $ refuse "out of fragment: a comparison of a DATE and a non-DATE"
            days <- gets (.lsDays)
            when days $ recordFact (SList [Atom olemmaFn, ta0.val, tb.val])
            pure (term (dateCompare op ta0.val tb.val) (sAnd [ta0.def, tb.def]) SBool)
          else do
            ta <- asSort env SReal ta0
            unless (ta.srt == SReal) $ refuse "out of fragment: arithmetic on a non-NUMBER"
            tb <- real b
            pure (term (SList [Atom op, ta.val, tb.val]) (sAnd [ta.def, tb.def]) SBool)

  -- The comparison of two dates is not a built-in. daydate.l4 gives each of
  -- @<=@, @<@, @>=@, @>@ an overload at DATE, and each is the comparison of
  -- the two dates' day numbers: @Day a AT MOST Day b@, where @Day@ is
  -- @DATE_SERIAL@. A day number can be read ('dayNumberDeclarations'), but what
  -- links one to a calendar date is the slow part, so where both operands are
  -- the day numbers of dates no day number is read at all. The
  -- order of day numbers is the order of the dates they number: DATE_SERIAL is
  -- STRICTLY INCREASING in (year, month, day) order on valid dates (it is the
  -- number of days since a fixed date, 'dayNumberFromDay', so one day later is
  -- one more), hence also injective, and equal day numbers mean equal triples.
  -- That is all the soundness of this rests on. So where BOTH operands of a
  -- comparison (@<@, @<=@, @>@, @>=@) or of an EQUALS (which NOT negates:
  -- L4 has no operator for "is not") are exactly the day number of a date, the
  -- comparison is the comparison of the dates, by year, month and day. The
  -- operands are recognised by what they ARE, and not by the name of the rule
  -- that wraps them: @DATE_SERIAL x@, or a call of any rule whose body is
  -- exactly @DATE_SERIAL@ of its one parameter. Anything else that reads a day
  -- number (a sum of two, a comparison with a number) is lowered as a number,
  -- through the day-number functions (it was refused before 2026-12-18).
  -- (Decided by Claude 2026-12-17, pending Meng's review: this recognition,
  -- which the brief for dates did not foresee, since it took the comparison of
  -- two dates to be a built-in.)
  dayNumberOperands a b = do
    noDates <- gets (.lsNoDates)
    case (dayNumberOf a, dayNumberOf b) of
      (Just x, Just y) | not noDates -> do
        useDates
        dx <- lowerExpr env cx x >>= asSort env SDate
        dy <- lowerExpr env cx y >>= asSort env SDate
        unless (dx.srt == SDate && dy.srt == SDate) $
          refuse "out of fragment: DATE_SERIAL of a non-DATE"
        pure (Just (dx, dy))
      _ -> pure Nothing
  dayNumberOf = dayNumberOfIn env.peDecides
  dateCompare op x y = case op of
    "<"  -> SList [Atom dateLtFn, x, y]
    "<=" -> SList [Atom dateLeFn, x, y]
    ">"  -> SList [Atom dateLtFn, y, x]
    _    -> SList [Atom dateLeFn, y, x]
  arith op a b = do
    ta <- real a; tb <- real b
    pure (term (SList [Atom op, ta.val, tb.val]) (sAnd [ta.def, tb.def]) SReal)
  nonZero x = SList [Atom "not", SList [Atom "=", x, realLit 0]]
  isInt x = SList [Atom "is_int", x]
  nonConstantDivisor _ = Just "a division by a non-constant term"

  -- A local is lowered where it is first used, once, and bound in the script
  -- by a let around the whole WHERE / LET: every use is then a name, not a copy
  -- of the local's expression, which would double the script at each local that
  -- is built from the one before and used twice (see 'shareLocal'). Its
  -- definedness is charged where it is USED, as before: a use is the name of
  -- the local's definedness, and a local nothing uses is never lowered, so it
  -- cannot make the assertion raise.
  withLocals locals body = do
    gid <- gets ((+ 1) . (.lsGroups))
    modify \st -> st { lsGroups = gid }
    let pending = Map.fromList
          [ (getUnique r, LPending gid locals' e)
          | LocalDecide _ (MkDecide _ _ (MkAppForm _ r [] _) e) <- locals
          ]
        locals' = pending <> cx.cxLocals
    for_ locals \case
      LocalDecide _ (MkDecide _ _ (MkAppForm _ r (_ : _) _) _) ->
        refuse ("out of fragment: the local definition `" <> nameOf r <> "` takes parameters")
      LocalAssume _ (MkAssume _ _ (MkAppForm _ r _ _) _ _) ->
        refuse ("out of fragment: the local ASSUME `" <> nameOf r <> "`")
      _ -> pure ()
    (t, facts) <- inFactScope (lowerExpr env cx { cxLocals = locals' } body)
    bound <- gets (reverse . Map.findWithDefault [] gid . (.lsBound))
    -- a fact that reads a local reads its name, which the let of this group binds
    for_ facts \f -> recordFact (if null bound then f else wrapShared bound f)
    modify \st -> st { lsBound = Map.delete gid st.lsBound
                     , lsShared = Map.filterWithKey (\(g, _) _ -> g /= gid) st.lsShared }
    pure (if null bound then t else mapTermExprs (wrapShared bound) t)


isConstant :: SExpr -> Bool
isConstant = isJust . readRational

-- | Every expression a term holds, so that a let can be put round all of them.
mapTermExprs :: (SExpr -> SExpr) -> Term -> Term
mapTermExprs f t = case t.fdefs of
  Nothing -> let d = f t.def in TermF (f t.val) d t.srt d Nothing
  Just (c, fds) -> TermF (f t.val) (f t.def) t.srt (f t.hdef) (Just (c, map f fds))

-- | Bind a local that has just been lowered, and give back the term that stands
-- for it at each use: its value, its definedness, and for a record built by one
-- constructor its head's and each field's definedness, as names. A part that is
-- already a name or a number is not bound, so that a constant stays a constant
-- for the checks that look for one. The bindings are kept, oldest last, for the
-- WHERE / LET that owns the local ('wrapShared').
shareLocal :: Int -> Unique -> Term -> L Term
shareLocal gid u t = do
  k <- gets ((+ 1) . (.lsFresh))
  modify \st -> st { lsFresh = k }
  let name c i = "|l4." <> c <> Text.pack (show k) <> maybe "" (\n -> "." <> Text.pack (show n)) (i :: Maybe Int) <> "|"
      share c sym | isSmall c = ([], c)
                  | otherwise = ([(sym, c)], Atom sym)
      -- the value of a term whose sort is not told yet is bound too: a use that tells the sort
      -- rewrites the binding with it ('asSort'), so that it is written once
      (bv, v') = share t.val (name "v" Nothing)
      (bd, d') = share t.def (name "d" Nothing)
      (bh, h', fdefs') = case t.fdefs of
        Nothing -> ([], d', Nothing)
        Just (c, fds) ->
          let (bh0, h0) = share t.hdef (name "h" Nothing)
              fs = [ share fd (name "f" (Just i)) | (i, fd) <- zip [0 ..] fds ]
          in (bh0 <> concatMap fst fs, h0, Just (c, map snd fs))
      shared = TermF v' d' t.srt h' fdefs'
      binds = bv <> bd <> bh
  modify \st -> st { lsShared = Map.insert (gid, u) shared st.lsShared
                   , lsBound = if null binds then st.lsBound else Map.insertWith (<>) gid [binds] st.lsBound }
  pure shared
 where
  isSmall = \case
    Atom _ -> True
    c -> isConstant c

-- | Put the let-bindings of a WHERE / LET round one expression of its result,
-- keeping only those the expression needs, directly or through another binding
-- it needs, in the order they were made (each binding refers only to earlier
-- ones, or to names bound further out).
wrapShared :: [[(Text, SExpr)]] -> SExpr -> SExpr
wrapShared groups c = foldr wrap c (needed (symbolsIn c) (reverse groups) [])
 where
  wrap bs acc = SList [Atom "let", SList [ SList [Atom sym, e] | (sym, e) <- bs ], acc]
  needed _ [] acc = acc
  needed want (g : gs) acc =
    case [ b | b@(sym, _) <- g, Set.member sym want ] of
      [] -> needed want gs acc
      bs -> needed (want <> foldMap (symbolsIn . snd) bs) gs (bs : acc)

symbolsIn :: SExpr -> Set Text
symbolsIn = go Set.empty
 where
  go acc = \case
    Atom a -> Set.insert a acc
    SList xs -> foldl' go acc xs

lowerConsider :: ProveEnv -> Ctx -> Expr Resolved -> [Branch Resolved] -> L Term
lowerConsider env cx scrut branches = do
  ts <- lowerExpr env cx scrut
  arms0 <- for branches \(MkBranch _ lhs body) -> case lhs of
    Otherwise _ -> do
      tb <- lowerExpr env cx body
      pure (tru, tru, tb)
    When _ pat -> do
      m <- lowerPattern env ts pat
      tb <- lowerExpr env cx { cxLocals = Map.fromList [ (u, LTerm t) | (u, t) <- m.pmBinds ] <> cx.cxLocals } body
      pure (m.pmTest, m.pmDef, tb)
  case arms0 of
    [] -> refuse "out of fragment: a CONSIDER with no branches"
    _ -> do
      -- the branches are of one sort, which a branch that is a REFUSE takes from the others
      bodies <- unifyAll env "out of fragment: CONSIDER branches of different types" [ tb | (_, _, tb) <- arms0 ]
      let arms = zipWith (\(test, pdef, _) tb -> (test, pdef, tb)) arms0 bodies
          -- the branches keep what each builds where one of them refuses, as an IF's do
          keep = any (mayRefuse cx) [ body | MkBranch _ _ body <- branches ]
          known = listToMaybe [ (c, fds) | tb <- bodies, Just (c, fds) <- [tb.fdefs] ]
      -- no branch matched: the value is immaterial, and evaluation raises
      let unmatched = case bodies of
            t0 : _ -> TermF t0.val fls t0.srt fls (if keep then fmap (\(c, fds) -> (c, map (const fls) fds)) known else Nothing)
            [] -> refusedTerm   -- not reached: there is a branch
          -- an arm is tried only when the ones before it did not match, and
          -- trying it raises if it needs a part of the subject that raises:
          -- the subject itself is evaluated only by a pattern that looks at
          -- it (a plain variable, or OTHERWISE, binds it unevaluated), and a
          -- body that uses the variable evaluates it then
          step (test, pdef, tb) acc = case (tb.fdefs, acc.fdefs) of
            (Just (c1, f1), Just (c2, f2)) | keep, c1 == c2, length f1 == length f2 ->
              TermF (sIte test tb.val acc.val) (sAnd [pdef, sIte test tb.def acc.def]) tb.srt
                    (sAnd [pdef, sIte test tb.hdef acc.hdef]) (Just (c1, zipWith (sIte test) f1 f2))
            _ -> term (sIte test tb.val acc.val) (sAnd [pdef, sIte test tb.def acc.def]) tb.srt
      pure (foldr step unmatched arms)

-- | What a pattern says about a scrutinee: whether it matches, whether trying
-- it raises (the evaluator looks only at what the pattern asks for), and what
-- it binds.
data PatternMatch = PatternMatch
  { pmTest  :: !SExpr
  , pmDef   :: !SExpr
  , pmBinds :: ![(Unique, Term)]
  }

lowerPattern :: ProveEnv -> Term -> Pattern Resolved -> L PatternMatch
lowerPattern env t0 pat = do
  -- a subject that is a REFUSE has the sort of the constructor the pattern names
  t <- case (t0.srt, pat) of
    (SPending _, PatApp _ c [])
      | getUnique c == TC.trueUnique || getUnique c == TC.falseUnique -> asSort env SBool t0
    (SPending _, PatApp _ c _)
      | Just (tyU, _, _) <- Map.lookup (getUnique c) env.peCtors -> typeSort env tyU >>= \s -> asSort env s t0
    _ -> pure t0
  lowerPatternAt env t pat

lowerPatternAt :: ProveEnv -> Term -> Pattern Resolved -> L PatternMatch
lowerPatternAt env t = \case
  PatVar _ r -> pure (PatternMatch tru tru [(getUnique r, t)])
  PatApp _ c []
    | getUnique c == TC.trueUnique, t.srt == SBool -> pure (PatternMatch t.val t.def [])
    | getUnique c == TC.falseUnique, t.srt == SBool -> pure (PatternMatch (SList [Atom "not", t.val]) t.def [])
  PatApp _ c subs -> do
    st <- get
    let cu = getUnique c
        -- the type the constructor is of: a MAYBE's, or the user type's
        home | cu == TC.nothingUnique || cu == TC.justUnique = Just TC.maybeUnique
             | otherwise = (\(tyU, _, _) -> tyU) <$> Map.lookup cu env.peCtors
        -- the datatype the subject is, when it is an instance of that type
        subject = case (home, t.srt) of
          (Just h, SData k) | baseOf st k == h -> Just k
          _ -> Nothing
    case subject of
      Just k -> do
        let ctors = Map.findWithDefault [] k st.lsTypes
        case [ cd | cd <- ctors, getUnique cd.cdResolved == cu ] of
          [cd] -> do
            when (length subs /= length cd.cdFields) $ refuse "out of fragment: a constructor pattern of the wrong arity"
            let test = case ctors of
                  [_] -> tru
                  _   -> constructorTester cd.cdSymbol t.val
            inner <- for (zip3 [0 ..] subs cd.cdFields) \(i, p, _) ->
              lowerPattern env (fieldOf cd i t) p
            -- the constructor is looked at first, then each sub-pattern in turn,
            -- and the first one that does not match ends the matching
            let rest = foldr (\m acc -> sAnd [m.pmDef, sImplies m.pmTest acc]) tru inner
            pure (PatternMatch (sAnd (test : map (.pmTest) inner))
                               (sAnd [t.hdef, sImplies test rest])
                               (concatMap (.pmBinds) inner))
          _ -> refuse ("out of fragment: the pattern `" <> nameOf c <> "`")
      Nothing -> refuse ("out of fragment: the pattern `" <> nameOf c <> "`")
  PatCons {} -> refuse "out of fragment: a LIST pattern"
  PatExpr {} -> refuse "out of fragment: an expression pattern"
  PatLit {}  -> refuse "out of fragment: a literal pattern"

-- | Field @i@ of a term that is built by the constructor @cd@, where that is
-- what it is (the caller's test says so): its value, and when evaluating it
-- raises. Where the term's own fields are known, only that field counts;
-- otherwise the whole term must be defined, which can only be more cautious.
fieldOf :: CtorDef -> Int -> Term -> Term
fieldOf cd i t = term (SList [Atom (cd.cdSelectors !! i), t.val]) fieldDef (cd.cdFields !! i)
 where
  fieldDef = case t.fdefs of
    Just (c, fds) | c == cd.cdSymbol, i < length fds -> fds !! i
    Just _ -> fls
    Nothing -> t.def

-- | When @a EQUALS b@ raises. The evaluator looks at both sides to their first
-- constructor, and when the two are the same constructor compares the fields
-- one pair at a time, left to right, stopping at the first pair that differs,
-- so a field after that is never looked at. The types in @seen@ are being
-- compared already, further out, and are read strictly.
equalsDefined :: Set Unique -> Term -> Term -> L SExpr
equalsDefined seen a b = case a.srt of
  -- two terms that are defined all the way down have nothing that can raise
  _ | a.def == tru, b.def == tru -> pure tru
  -- Where nothing is known about the fields of either side, the walk below can
  -- say no more than that both sides are defined, and spends a charge for each
  -- pair of fields to say it. A term with no known fields has its head
  -- reached when it is defined ('hdef' is 'def': 'term', 'mapTermExprs' and
  -- 'shareLocal' all make it so), and 'fieldOf' of such a term is defined when
  -- the whole is and again has no known fields; so every field pair below is
  -- defined exactly when both sides are, and the whole is @a.def AND b.def@.
  -- (Decided by Claude 2026-12-04, pending Meng's review: the guard. Without
  -- it, two records seventeen levels deep that a rule returned were written out
  -- to the backstop and the question was reported as too large.)
  SData _ | isNothing a.fdefs, isNothing b.fdefs -> pure (sAnd [a.def, b.def])
  SData u | not (Set.member u seen) -> do
    -- a pair of records costs a pair of fields: charged as it is written out.
    -- Only a record built by a constructor right here has known fields, and
    -- what is below it has none, so the walk goes one level (the guard above).
    charge 16
    ctors <- gets (Map.findWithDefault [] u . (.lsTypes))
    let same cd = case ctors of
          [_] -> tru
          _   -> sAnd [constructorTester cd.cdSymbol a.val, constructorTester cd.cdSymbol b.val]
    perCtor <- for [ cd | cd <- ctors, not (null cd.cdFields) ] \cd -> do
      pairs <- for (zip [0 ..] cd.cdFields) \(i, _) -> do
        let fa = fieldOf cd i a
            fb = fieldOf cd i b
        d <- equalsDefined (Set.insert u seen) fa fb
        pure (d, SList [Atom "=", fa.val, fb.val])
      pure (sImplies (same cd) (foldr (\(d, eq) acc -> sAnd [d, sImplies eq acc]) tru pairs))
    pure (sAnd (a.hdef : b.hdef : perCtor))
  _ -> pure (sAnd [a.def, b.def])

lowerApp :: ProveEnv -> Ctx -> Resolved -> [Expr Resolved] -> L Term
lowerApp env cx r args
  | Just bound <- Map.lookup u cx.cxLocals, null args = case bound of
      LTerm t -> pure t
      LPending gid env' e -> do
        done <- gets (Map.lookup (gid, u) . (.lsShared))
        case done of
          Just shared -> pure shared
          Nothing
            | Set.member u cx.cxExpanding ->
                refuse ("out of fragment: the local definition `" <> nameOf r <> "` refers to itself, directly or through other local definitions")
            | otherwise -> do
                t <- lowerExpr env Ctx { cxLocals = env', cxExpanding = Set.insert u cx.cxExpanding } e
                shareLocal gid u t
  | u == TC.trueUnique, null args = pure (term tru tru SBool)
  | u == TC.falseUnique, null args = pure (term fls tru SBool)
  | Just a <- Map.lookup u env.peAssumes = freeVar a
  | Just (tyU, c, _) <- Map.lookup u env.peCtors = construct tyU c
  | Just _ <- Map.lookup u env.peSels, [e] <- args = lowerExpr env cx (Proj emptyAnno e r)
  | Just d <- Map.lookup u env.peDecides = do
      noDates <- gets (.lsNoDates)
      noDays <- gets (.lsNoDays)
      case args of
        -- the closed form of the library's Date is a day number: where one is refused,
        -- Date is read as it is written, and so refused where it reaches DATE_FROM_SERIAL
        [a, b, c] | Set.member u env.peDateLibrary, not noDates, not noDays -> libraryDate a b c
        _ -> callDecide d
  | otherwise = builtin
 where
  u = getUnique r

  freeVar (MkAssume _ _ (MkAppForm _ ar ps _) mty _) = do
    unless (null ps && null args) $
      refuse ("out of fragment: the ASSUME `" <> nameOf ar <> "` takes parameters")
    ty <- maybe (refuse ("out of fragment: the ASSUME `" <> nameOf ar <> "` has no declared type")) pure mty
    s <- sortOf env ty
    sym <- symbolFor "l4_" ar
    known <- gets (any ((== u) . (.fvUnique)) . (.lsFree))
    unless known $
      modify \st -> st { lsFree = FreeVar u (nameOf ar) s sym : st.lsFree }
    pure (term (Atom sym) tru s)

  construct tyU c = case Map.lookup tyU env.peTypes of
    -- a type that takes parameters: an instance of it, which the fields tell
    Just d@(MkDeclare _ (MkTypeSig _ (MkGivenSig _ tparams) _) (MkAppForm _ tr _ _) _) | not (null tparams) -> do
      atoms <- gets (.lsAtoms)
      if atoms then void (datatypeSort env tr d) >> refuse ("out of fragment: the constructor `" <> nameOf c <> "`")
      else constructParametric tyU c d tr [ getUnique n | MkOptionallyTypedName _ n _ _ <- tparams ]
    _ -> constructOf tyU c

  -- A constructor of a type that takes parameters. Each parameter is the sort of the
  -- fields that are of it, found from what the constructor is given ('matchType'); a
  -- parameter no field tells (a constructor with no fields, or none that holds it)
  -- makes the term one of a pending sort when the constructor has no fields, which
  -- its position fixes, and is refused by name otherwise.
  constructParametric tyU c d tr tvs = do
    let fieldTys = case Map.lookup u env.peCtors of
          Just (_, _, tys) -> tys
          Nothing -> []
    when (length args /= length fieldTys) $
      refuse ("out of fragment: `" <> nameOf c <> "` applied to the wrong number of fields")
    ts0 <- traverse (lowerExpr env cx) args
    bound <- foldM (\m (ty, t) -> matchType tvs ty t.srt m) Map.empty (zip fieldTys ts0)
    case traverse (`Map.lookup` bound) tvs of
      Just argSorts -> do
        srt' <- parametricSort env tr d argSorts
        constructIn srt' c ts0
      Nothing
        | null args -> pendingCtor tyU u
        | otherwise ->
            refuse ("out of fragment: the type arguments of `" <> nameOf tr <> "` cannot be told from what `" <> nameOf c <> "` is built from")

  constructOf tyU c = do
    srt' <- case Map.lookup tyU env.peTypes of
      Just d@(MkDeclare _ _ (MkAppForm _ tr _ _) _) -> datatypeSort env tr d
      Nothing -> refuse ("out of fragment: the constructor `" <> nameOf c <> "`")
    ts0 <- traverse (lowerExpr env cx) args
    constructIn srt' c ts0

  -- the term of a constructor of a datatype, given the terms of its fields
  constructIn srt' c ts0 = do
    let tyK = case srt' of SData k -> k; _ -> u
    ctors <- gets (Map.findWithDefault [] tyK . (.lsTypes))
    case [ cd | cd <- ctors, getUnique cd.cdResolved == u ] of
      [cd] -> do
        when (length args /= length cd.cdFields) $
          refuse ("out of fragment: `" <> nameOf c <> "` applied to the wrong number of fields")
        -- a field that is a REFUSE has the sort the constructor gives it
        ts <- zipWithM (asSort env) cd.cdFields ts0
        unless (map (.srt) ts == cd.cdFields) $
          refuse ("out of fragment: `" <> nameOf c <> "` applied to fields of the wrong type")
        -- building a record never raises; reading a field raises only if that
        -- field's own expression does
        when (any ((/= tru) . (.def)) ts) $ modify \st -> st { lsCautious = True }
        pure (TermF (sApp cd.cdSymbol (map (.val) ts)) (sAnd (map (.def) ts)) srt'
                    tru (Just (cd.cdSymbol, map (.def) ts)))
      _ -> refuse ("out of fragment: the constructor `" <> nameOf c <> "`")

  callDecide d@(MkDecide _ _ (MkAppForm _ dr params _) _) = do
    when (length params /= length args) $
      refuse ("out of fragment: `" <> nameOf dr <> "` applied to " <> Text.pack (show (length args))
              <> " of its " <> Text.pack (show (length params)) <> " parameters")
    atoms <- gets (.lsAtoms)
    if atoms then callMonomorphic d else case Map.lookup u env.peEntities of
      Just (_, KnownTerm (Forall _ tvs (Fun _ ps _)) _) | length ps == length params ->
        callPolymorphic d dr tvs [ ty | MkOptionallyNamedType _ _ ty <- ps ]
      _ -> callMonomorphic d

  -- A rule that is defined for any type of a parameter (@GIVEN a IS A TYPE@): each type
  -- the call gives the parameter is a rule of its own, as if it were written for that
  -- type, so a call at two types is two @define-fun@s. The types are found from the
  -- arguments ('matchType'); one that no argument tells (a parameter the answer alone holds),
  -- or that two arguments tell differently, is refused by name.
  -- (Decided by Claude 2026-12-18, pending Meng's review: instantiate at the call, and
  -- refuse where the arguments do not say, over reading the types from the checker, which does
  -- not keep them in the tree.)
  callPolymorphic d dr tvs paramTys = do
    ts0 <- traverse (lowerExpr env cx) args
    let tvu = map getUnique tvs
    bound <- foldM (\m (ty, t) -> matchType tvu ty t.srt m) Map.empty (zip paramTys ts0)
    case traverse (`Map.lookup` bound) tvu of
      Nothing ->
        refuse ("out of fragment: the types of the polymorphic definition `" <> nameOf dr <> "` cannot be told from what it is called with")
      Just sorts -> do
        Defined sym dsym psorts resSort facts <- defineDecideAt env d (Map.fromList (zip tvu sorts)) sorts
        ts <- zipWithM (asSort env) psorts ts0
        unless (map (.srt) ts == psorts) $
          refuse ("out of fragment: a call to `" <> nameOf dr <> "` with arguments of types it does not take")
        for_ facts \fsym -> recordFact (sApp fsym (map (.val) ts))
        pure (term (sApp sym (map (.val) ts)) (sApp dsym (map (.val) ts <> map (.def) ts)) resSort)

  callMonomorphic d = do
    Defined sym dsym psorts resSort facts <- defineDecide env d
    -- an argument that is a REFUSE has the sort of the parameter it is given to
    ts <- zipWithM (\s a -> lowerExpr env cx a >>= asSort env s) psorts args
    -- what the rule relies on of day numbers, at these arguments
    for_ facts \fsym -> recordFact (sApp fsym (map (.val) ts))
    pure (term (sApp sym (map (.val) ts)) (sApp dsym (map (.val) ts <> map (.def) ts)) resSort)

  -- The library's @Date day month year@ (see 'isLibraryDate'): its body goes
  -- through a day number and through a rule that calls itself, once for each
  -- month, which is refused as recursion; here it is the date whose day number
  -- is that of the first of the month the month number names, plus the whole
  -- part of the day, less one ('dayNumberDeclarations'). The lowering raises where
  -- its year is not a whole number (the first thing the library's Date does is
  -- DATE_FROM_DMY 1 1 year) and nowhere else: a day or a month that is a fraction
  -- is floored. The evaluator itself stops, for a month of about a million, at its
  -- recursion depth, where this has a value; the replay counts that as a limit
  -- and not as a raise ('L4.Cli.Prove', isDepthStop).
  libraryDate a b c = do
    useDates
    modify \st -> st { lsDays = True }
    td <- realArg a; tm <- realArg b; ty <- realArg c
    recordFact (SList [Atom dmyAxFn, td.val, tm.val, ty.val])
    pure (term (SList [Atom dmyFn, td.val, tm.val, ty.val])
               (sAnd [td.def, tm.def, ty.def, SList [Atom "is_int", ty.val]]) SDate)

  -- The checker resolves an infix operator to a call of its built-in; read it
  -- back as the operator, so there is one lowering of each.
  -- Where dates are refused (the Catala witness gate; 'lowerAtoms'), or day numbers
  -- are (it and `l4 coverage`), a built-in of dates is refused as any other call is, as
  -- it was before dates were lowered: what the gate reports does not move. Which is refused follows what
  -- each is asked to read: DATE_FROM_DMY and the three that read a field of a date
  -- where a DATE is, the two of day numbers where a day number is, and, wherever
  -- the lowering is the one of `l4 coverage` and the gate ('lsAtoms'), every built-in
  -- that reads the clock, text, the ledger or another time ('dateRefusals').
  builtin = do
    noDates <- gets (.lsNoDates)
    noDays <- gets (.lsNoDays)
    atoms <- gets (.lsAtoms)
    if (noDates && u `elem` [TC.dateFromDMYUnique, TC.dateDayUnique, TC.dateMonthUnique, TC.dateYearUnique])
       || (noDays && u `elem` [TC.dateSerialUnique, TC.dateFromSerialUnique])
       || (atoms && u `elem` map fst dateRefusals)
      then refuse ("out of fragment: a call to `" <> nameOf r <> "`")
      -- Where MAYBE is fenced off ('lowerAtoms') NOTHING and JUST are calls to a
      -- built-in the lowering does not read, as they were.
      else if not atoms && u == TC.nothingUnique && null args then pendingCtor TC.maybeUnique TC.nothingUnique
      else if not atoms && u == TC.justUnique then justTerm
      else lowerBuiltin

  -- JUST of a value: a MAYBE of the sort of the value, and the value is its field.
  -- Building one never raises, as building a record does not; reading what is in it
  -- raises only if the value does ('fdefs'). A value that is a REFUSE or a NOTHING has
  -- no sort of its own, so what it would be a MAYBE of is not told.
  justTerm = case args of
    [x] -> do
      tx <- lowerExpr env cx x
      when (isPending tx.srt) $
        refuse "out of fragment: a JUST of a value whose type cannot be told from where it is used"
      srt' <- maybeSort tx.srt
      ctors <- gets (Map.findWithDefault [] (case srt' of SData k -> k; _ -> u) . (.lsTypes))
      case [ cd | cd <- ctors, getUnique cd.cdResolved == TC.justUnique ] of
        [cd] -> pure (TermF (sApp cd.cdSymbol [tx.val]) tx.def srt' tru (Just (cd.cdSymbol, [tx.def])))
        _ -> refuse "out of fragment: a call to `JUST`"
    _ -> refuse ("out of fragment: a call to `" <> nameOf r <> "`")

  lowerBuiltin
    | [a, b] <- args, Just op <- lookup u binaryOps = lowerExpr env cx (op emptyAnno a b)
    | [a] <- args, u == TC.notUnique = lowerExpr env cx (Not emptyAnno a)
    | u `elem` [TC.ltStringUnique, TC.leqStringUnique, TC.gtStringUnique, TC.geqStringUnique] =
        refuse "out of fragment: comparison of STRINGs"
    | u `elem` [TC.ltBoolUnique, TC.leqBoolUnique, TC.gtBoolUnique, TC.geqBoolUnique] =
        refuse "out of fragment: an ordering comparison of BOOLEANs"
    | [x] <- args, u == TC.floorUnique = do
        dates <- gets (.lsDates)
        case quotientByConstant env x of
          -- in the Ints where the script reaches a date ('positiveIntegerConstant')
          Just (a, b, k) | dates -> do
            -- the quotient is matched here and its sides lowered here, so the node is not lowered
            -- by 'lowerExpr': it is guarded as the node it is ('guardReadBack')
            guardReadBack env (DividedBy emptyAnno a b)
            ta <- realArg a; tb <- realArg b
            pure (term (SList [Atom "to_real", SList [Atom "div", SList [Atom "to_int", ta.val], intLit k]])
                       (sAnd [ta.def, tb.def, SList [Atom "not", SList [Atom "=", tb.val, realLit 0]]]) SReal)
          _ -> unary x \v -> SList [Atom "to_real", SList [Atom "to_int", v]]
    | [x] <- args, u == TC.ceilingUnique = unary x \v ->
        SList [Atom "-", SList [Atom "to_real", SList [Atom "to_int", SList [Atom "-", v]]]]
    | [x] <- args, u == TC.roundUnique = do
        t <- lowerExpr env cx x >>= asSort env SReal
        unless (t.srt == SReal) $ refuse ("out of fragment: `" <> nameOf r <> "` of a non-NUMBER")
        -- bankers writes its argument out five times: bind it once
        v <- if isSmallVal t.val then pure (bankers t.val) else do
          k <- gets ((+ 1) . (.lsFresh))
          modify \st -> st { lsFresh = k }
          let sym = "|l4.r" <> Text.pack (show k) <> "|"
          pure (SList [Atom "let", SList [SList [Atom sym, t.val]], bankers (Atom sym)])
        pure (term v t.def SReal)
    | [x] <- args, u == TC.isIntegerUnique = do
        t <- lowerExpr env cx x >>= asSort env SReal
        unless (t.srt == SReal) $ refuse "out of fragment: ISINTEGER of a non-NUMBER"
        pure (term (SList [Atom "is_int", t.val]) t.def SBool)
    | [d, m, y] <- args, u == TC.dateFromDMYUnique = do
        useDates
        td <- realArg d; tm <- realArg m; ty <- realArg y
        case (wholeLiteral td.val, wholeLiteral tm.val, wholeLiteral ty.val) of
          (Just dn, Just mn, Just yn) -> modify \st -> st { lsDateLits = Set.insert (dn, mn, yn) st.lsDateLits }
          _ -> pure ()
        -- it raises unless all three are whole numbers that make a date; three whole literals that make
        -- one are defined, which is what 'validDate' says of them as the script's 'validFn' does, so that a
        -- record that holds a date written out is not read cautiously ('lsCautious') for the sake of a
        -- date that is there
        let written = (,,) <$> wholeLiteral td.val <*> wholeLiteral tm.val <*> wholeLiteral ty.val
            real = case written of
              Just (dn, mn, yn) -> validDate dn mn yn && all ((== tru) . (.def)) [td, tm, ty]
              Nothing -> False
        pure (term (SList [Atom dateMake, td.val, tm.val, ty.val])
                   (if real then tru else sAnd [td.def, tm.def, ty.def, SList [Atom validFn, td.val, tm.val, ty.val]]) SDate)
    | [x] <- args, Just field <- lookup u [ (TC.dateDayUnique, dayField), (TC.dateMonthUnique, monthField), (TC.dateYearUnique, yearField) ] = do
        useDates
        t <- lowerExpr env cx x >>= asSort env SDate
        unless (t.srt == SDate) $ refuse ("out of fragment: `" <> nameOf r <> "` of a non-DATE")
        pure (term (SList [Atom field, t.val]) t.def SReal)
    -- the day number of a date, and the date of a day number: see 'dayNumberDeclarations'
    | [x] <- args, u == TC.dateSerialUnique = do
        useDates
        modify \st -> st { lsDays = True }
        t <- lowerExpr env cx x >>= asSort env SDate
        unless (t.srt == SDate) $ refuse "out of fragment: DATE_SERIAL of a non-DATE"
        -- a date made from a day number, or by `Date`, already has the facts of its
        -- day number stated where it was made
        case t.val of
          SList (Atom f : _) | f `elem` [civilFn, dmyFn] -> pure ()
          _ -> recordFact (SList [Atom sdefFn, t.val])
        pure (term (SList [Atom serialFn, t.val]) t.def SReal)
    | [x] <- args, u == TC.dateFromSerialUnique = do
        useDates
        modify \st -> st { lsDays = True }
        t <- realArg x
        -- the evaluator's floor, and total: any number is the day number of a date
        let k = floorInt t.val
        recordFact (SList [Atom cdefFn, k])
        pure (term (SList [Atom civilFn, k]) t.def SDate)
    | Just why <- lookup u dateRefusals = refuse ("out of fragment: " <> why)
    | u `elem` transcendental =
        refuse ("out of fragment: the transcendental function `" <> nameOf r <> "`, whose results are not in general rational")
    | otherwise = refuse ("out of fragment: a call to `" <> nameOf r <> "`")

  isSmallVal = \case
    Atom _ -> True
    c -> isConstant c

  realArg e = do
    t <- lowerExpr env cx e >>= asSort env SReal
    if t.srt == SReal then pure t else refuse "out of fragment: arithmetic on a non-NUMBER"

  unary x f = do
    t <- lowerExpr env cx x >>= asSort env SReal
    unless (t.srt == SReal) $ refuse ("out of fragment: `" <> nameOf r <> "` of a non-NUMBER")
    pure (term (f t.val) t.def SReal)

  -- Haskell 'round': half to even. f = floor (x + 1/2) is right except at an
  -- exact half whose upper neighbour is odd, where the even one is f - 1.
  bankers v =
    let h  = SList [Atom "+", v, realLit (1 / 2)]
        f  = SList [Atom "to_int", h]
        isHalf = SList [Atom "=", SList [Atom "to_real", f], h]
        odd' = SList [Atom "not", SList [Atom "=", SList [Atom "mod", f, Atom "2"], Atom "0"]]
    in SList [Atom "to_real", SList [Atom "ite", SList [Atom "and", isHalf, odd'], SList [Atom "-", f, Atom "1"], f]]

  binaryOps =
    [ (TC.andUnique, And), (TC.orUnique, Or), (TC.impliesUnique, Implies)
    , (TC.equalsUnique, Equals)
    , (TC.plusUnique, Plus), (TC.minusUnique, Minus), (TC.timesUnique, Times)
    , (TC.divideUnique, DividedBy), (TC.moduloUnique, Modulo)
    , (TC.ltNumberUnique, Lt), (TC.leqNumberUnique, Leq)
    , (TC.gtNumberUnique, Gt), (TC.geqNumberUnique, Geq)
    ]

  transcendental =
    [ TC.sqrtUnique, TC.lnUnique, TC.log10Unique, TC.sinUnique, TC.cosUnique, TC.tanUnique
    , TC.asinUnique, TC.acosUnique, TC.atanUnique, TC.exponentUnique ]

-- | Emit a DECIDE as a @define-fun@ and its definedness companion, once.
defineDecide :: ProveEnv -> Decide Resolved -> L Defined
defineDecide env d = defineDecideAt env d Map.empty []

-- | A definition at the sorts its type parameters stand for (none, for a rule that takes
-- none), each such instance a @define-fun@ of its own: the symbol of the first is the
-- rule's own, and the next ones are numbered after it with @#i@, which no name's spelling
-- ('escapeName') can contain.
defineDecideAt :: ProveEnv -> Decide Resolved -> Map Unique Sort -> [Sort] -> L Defined
defineDecideAt env (MkDecide _ _ (MkAppForm _ dr params _) body) tenv instSorts = do
  let u = getUnique dr
  st0 <- get
  case Map.lookup (u, instSorts) st0.lsFunsDone of
    Just done -> pure done
    Nothing -> do
      when (length [ () | (u', ss) <- Map.keys st0.lsFunsDone, u' == u, not (null ss) ] >= maxInstances) $
        refuse ("out of fragment: more than " <> Text.pack (show maxInstances) <> " instances of the polymorphic definition `" <> nameOf dr <> "`")
      when (u `elem` st0.lsActive) $
        refuse ("out of fragment: recursion in `" <> nameOf dr <> "` ("
                <> Text.intercalate " → " (map nameAt (reverse (u : takeWhile (/= u) st0.lsActive) <> [u])) <> ")")
      (paramTys, resultTy) <- case Map.lookup u env.peEntities of
        Just (_, KnownTerm (Fun _ ps res) _) | length ps == length params, null instSorts ->
          pure ([ ty | MkOptionallyNamedType _ _ ty <- ps ], Just res)
        Just (_, KnownTerm (Forall _ _ (Fun _ ps res)) _) | length ps == length params, not (null instSorts) ->
          pure ([ ty | MkOptionallyNamedType _ _ ty <- ps ], Just res)
        Just (_, KnownTerm Forall {} _) -> refuse ("out of fragment: the polymorphic definition `" <> nameOf dr <> "`")
        Just (_, KnownTerm ty _) | null params -> pure ([], Just ty)
        _ -> refuse ("out of fragment: the definition `" <> nameOf dr <> "` has no known type")
      sym0 <- symbolFor "l4_" dr
      let sym | null instSorts = sym0
              | otherwise =
                  let nth = 1 + length [ () | (u', ss) <- Map.keys st0.lsFunsDone, u' == u, not (null ss) ]
                  in Text.dropWhileEnd (== '|') sym0 <> "#i" <> Text.pack (show nth) <> "|"
      -- the companion's name is the definition's own, under its own prefix
      let dsym = "|l4def_" <> fromMaybe sym (Text.stripPrefix "|l4_" sym)
      sorts <- traverse (sortOfIn env tenv) paramTys
      let psyms = [ userSymbol "l4p_" (nameOf p) | p <- params ]
          pdsyms = [ userSymbol "l4pd_" (nameOf p) | p <- params ]
          locals = Map.fromList
            [ (getUnique p, LTerm (term (Atom ps) (Atom pd) s))
            | (p, ps, pd, s) <- zip4 params psyms pdsyms sorts ]
      modify \st -> st { lsActive = u : st.lsActive }
      atoms <- gets (.lsAtoms)
      (t, facts) <- inFactScope $ case body of
        -- Where REFUSE is fenced off ('lowerAtoms': `l4 coverage` and the Catala witness
        -- gate), a rule that is a REFUSE and takes no input stops the
        -- lowering as it did before a REFUSE was lowered: with the reason for its
        -- declared sort if that is one the lowering cannot read (a STRING, and a DATE
        -- where dates are refused), and with "this kind of expression" otherwise.
        Refuse {} | null params, atoms -> do
          _ <- maybe (refuse "out of fragment: this kind of expression") (sortOfIn env tenv) resultTy
          refuse "out of fragment: this kind of expression"
        _ -> do
          t0 <- lowerExpr env (Ctx locals Set.empty) body
          -- A body that is a REFUSE in every branch has no sort of its own: the
          -- rule's declared result type gives it one.
          case t0.srt of
            SPending _ -> do
              s <- maybe (refuse "out of fragment: a REFUSE whose type is not known") (sortOfIn env tenv) resultTy
              asSort env s t0
            _ -> pure t0
      st1 <- get
      let decl = [ SList [Atom ps, sortExpr st1 s] | (ps, s) <- zip psyms sorts ]
          ddecl = decl <> [ SList [Atom pd, Atom "Bool"] | pd <- pdsyms ]
          factsSym = "|l4fact_" <> fromMaybe sym (Text.stripPrefix "|l4_" sym)
          funs = [ SList [Atom "define-fun", Atom dsym, SList ddecl, Atom "Bool", t.def]
                 , SList [Atom "define-fun", Atom sym, SList decl, sortExpr st1 t.srt, t.val] ]
                 <> [ SList [Atom "define-fun", Atom factsSym, SList decl, Atom "Bool", sAnd facts] | not (null facts) ]
          done = Defined sym dsym sorts t.srt (if null facts then Nothing else Just factsSym)
      put st1 { lsActive = drop 1 st1.lsActive
              , lsFuns = funs <> st1.lsFuns
              , lsFunsDone = Map.insert (u, instSorts) done st1.lsFunsDone }
      pure done
 where
  nameAt v = maybe "?" (\(MkDecide _ _ (MkAppForm _ r _ _) _) -> nameOf r) (Map.lookup v env.peDecides)

----------------------------------------------------------------------------
-- From solver values back to L4, and sample points (R-V5)
----------------------------------------------------------------------------

-- | Turn a @get-value@ value into an L4 expression the evaluator can be given.
liftModelValue :: Obligation -> Sort -> SExpr -> Either ModelError (Expr Resolved)
liftModelValue ob = goV
 where
  unreadable = Left . ModelUnreadable
  goV srt' v = case (srt', v) of
    (SBool, Atom "true")  -> Right (App emptyAnno TC.trueRef [])
    (SBool, Atom "false") -> Right (App emptyAnno TC.falseRef [])
    (SReal, _) -> case readRational v of
      Just r  -> Right (Lit emptyAnno (NumericLit emptyAnno r))
      Nothing -> unreadable ("model value not a rational: " <> renderSExpr v)
    -- the solver's date is a day, a month and a year, and is a date of the
    -- calendar by what the script asserts of every date it chooses: one that
    -- is not is the encoding's defect, never to be moved to the nearest one
    (SDate, SList [Atom c, d, m, y]) | sameSymbol c dateCtor -> do
      parts <- for [d, m, y] \p -> case readRational p of
        Just r -> Right r
        Nothing -> unreadable ("model value not a rational: " <> renderSExpr p)
      case [ numerator r | r <- parts, denominator r == 1 ] of
        [dn, mn, yn] | validDate dn mn yn ->
          Right (App emptyAnno TC.dateFromDMYRef [ Lit emptyAnno (NumericLit emptyAnno (fromInteger n)) | n <- [dn, mn, yn] ])
        _ -> Left (ModelNotADate (renderSExpr v))
    (SData tyU, Atom c) -> ctor tyU c []
    (SData tyU, SList (Atom c : xs)) -> ctor tyU c xs
    _ -> unreadable ("cannot read the model value " <> renderSExpr v)
  -- A solver may print a symbol without the bars it was declared with; in
  -- SMT-LIB @|s|@ and @s@ are one symbol when @s@ needs no quoting.
  ctor tyU c xs = case [ cd | cd <- Map.findWithDefault [] tyU ob.obDatatypes, sameSymbol cd.cdSymbol c ] of
    [cd] | length xs == length cd.cdFields -> do
      args <- zipWithM goV cd.cdFields xs
      Right (App emptyAnno cd.cdResolved args)
    _ -> unreadable ("cannot read the model value " <> c)

-- | Why a model value cannot be given to the evaluator.
data ModelError
  = ModelUnreadable !Text
    -- ^ it is not a value of its sort that this reader knows
  | ModelNotADate !Text
    -- ^ it is a date that is not one: three numbers that make no date of the
    -- calendar, which the script's assertions about every date the solver chooses
    -- make impossible, so it is the encoding's defect
  deriving stock (Eq, Show)

-- | A 'ModelError' in a line of a report.
modelErrorText :: ModelError -> Text
modelErrorText = \case
  ModelUnreadable why -> why
  ModelNotADate v -> "the model's date is not a date of the calendar: " <> v

sameSymbol :: Text -> Text -> Bool
sameSymbol a b = Text.dropAround (== '|') a == Text.dropAround (== '|') b

-- | A value with every number that has no short decimal form written as a
-- division, so that printing it with 'L4.Print.prettyLayout' gives L4 source
-- that means exactly this value (@4 DIVIDED BY 3@, not @1.3333333333333333@)
-- and a printed counterexample reproduces under @l4 run@ (audit of #784,
-- finding 4). A number with at most six decimal places prints exactly as it is.
exactValue :: Expr Resolved -> Expr Resolved
exactValue = \case
  Lit a (NumericLit b r)
    | not (shortDecimal r) ->
        DividedBy a (Lit a (NumericLit b (fromInteger (numerator r))))
                    (Lit a (NumericLit b (fromInteger (denominator r))))
  App a c args -> App a c (map exactValue args)
  e -> e
 where
  shortDecimal r = any (\k -> denominator (r * 10 ^ k) == 1) [0 .. 6 :: Int]

-- | One value of a sort for @l4 prove@'s check of a proof, with what the check
-- needs to know of it without looking inside: its size in parts, and the
-- constructors it is built with, as numbers ('constructorNumbers'), both worked
-- out as it is built, from those of its fields, so a value of a million parts
-- costs nothing to measure.
-- The expression itself is not looked at until the evaluator is asked.
-- (The constructors are numbers and not 'Unique's because a set of the latter,
-- made at every part of a value of two hundred thousand, cost six seconds: a
-- comparison of two names is not cheap.)
data SampleValue = SampleValue
  { svSize  :: !Int
  , svCtors :: !IntSet.IntSet
  , svExpr  :: Expr Resolved
  }

-- | A small, deterministic set of values of a sort: both Booleans; for a
-- number, each literal the obligation reaches, one either side of it, and 0;
-- for a datatype, every constructor over its fields' samples (to depth 2,
-- every combination of them while there are at most 256). This is for `l4
-- coverage` and the Catala witness search, whose goldens it must not move, so
-- it keeps the order and the field combination it always had.
sampleValues :: Obligation -> Sort -> [Expr Resolved]
sampleValues ob = map (.svExpr) . samplesOver False ob (nubOrd (0 : concat [ [r, r - 1, r + 1] | r <- ob.obLiterals ]))

-- | A small, deterministic set of values of a sort, for @l4 prove@'s check of
-- an @unsat@ answer: the evaluator is asked at these values, and must say
-- TRUE at each.
-- Both Booleans; for a number, 'numberOrder' of the numbers the rule writes;
-- for a datatype, the values of its constructors taken in turn ('roundRobin'),
-- so that every constructor has had one before any has a second, each the
-- constructor over its fields' values, combined as 'combineRows' combines the
-- inputs of an assertion (to depth 2, at most 256 of them; below that, see
-- 'samplesOver').
-- The guarantees of the combination, and what is not guaranteed, are written
-- at "L4.Prove.Sample".
-- (Decided by Claude 2026-12-04, pending Meng's review: the order of values and
-- the combination are the ones of that module, and the three variants of a deep
-- value below.)
-- | A number for each constructor of each datatype of the obligation, which is
-- how 'svCtors' names them. A datatype is part of the key: the two instances of a type
-- that takes a parameter (a @MAYBE NUMBER@ and a @MAYBE DATE@) share their
-- constructors, and a value built with one is not a value built with the other.
constructorNumbers :: Obligation -> Map (Unique, Unique) Int
constructorNumbers ob =
  Map.fromList (zip [ (u, getUnique cd.cdResolved) | (u, cds) <- Map.toList ob.obDatatypes, cd <- cds ] [0 ..])

proofSamples :: Obligation -> Sort -> [SampleValue]
proofSamples ob = samplesOver True ob (numberOrder ob.obLiterals)

proofSampleValues :: Obligation -> Sort -> [Expr Resolved]
proofSampleValues ob = map (.svExpr) . proofSamples ob

-- | The constructors a sort reaches that no sample value can use, because
-- every value built with one has more than 'maxSampleNodes' parts. Only the
-- outermost are named: a constructor that can be built only inside one of
-- these is not listed again. A proof over such a sort was checked without
-- them, and the report says so.
tooLargeConstructors :: Obligation -> Sort -> [Resolved]
tooLargeConstructors ob srt = nubOrdOn getUnique [ cd.cdResolved | (True, _, cd) <- reachedConstructors ob srt ]

-- | Every constructor a sort reaches, through its fields, that is not too large
-- for a sample value ('tooLargeConstructors' names those, and what can be built
-- only inside them is not reached here either), as the number 'svCtors' names it by
-- and its name. The report names those of them that no point of a check that stopped
-- early used. A constructor of two instances of one type is two, with one name.
usableConstructorNumbers :: Obligation -> Sort -> [(Int, Text)]
usableConstructorNumbers ob srt =
  nubOrd [ (Map.findWithDefault (-1) (u, getUnique cd.cdResolved) numbers, nameOf cd.cdResolved)
         | (False, u, cd) <- reachedConstructors ob srt ]
 where numbers = constructorNumbers ob

-- | The constructors a sort reaches, depth first, each type visited once (a
-- record whose two fields have one type is not walked twice, which for a record
-- eighteen levels deep is 262,144 times, and took seconds), each with whether
-- every value built with it is too large. A constructor that is too large is
-- listed and not entered.
reachedConstructors :: Obligation -> Sort -> [(Bool, Unique, CtorDef)]
reachedConstructors ob = reverse . snd . go (Set.empty, [])
 where
  go acc@(seen, out) = \case
    SData u
      | Set.member u seen -> acc
      | otherwise -> foldl' (step u) (Set.insert u seen, out) (Map.findWithDefault [] u ob.obDatatypes)
    _ -> acc
  step u (seen, out) cd
    | everyValueTooLarge cd = (seen, (True, u, cd) : out)
    | otherwise = foldl' go (seen, (False, u, cd) : out) cd.cdFields
  everyValueTooLarge cd = ctorSize sizes cd > maxSampleNodes
  ctors u = Map.findWithDefault [] u ob.obDatatypes
  -- the fewest parts of any value of each type, found by relaxing from
  -- "more than the limit" (which also stands for a type with no value, and
  -- the lowering has refused those before a sample is asked for)
  sizes = iterate relax (Map.map (const (maxSampleNodes + 1)) ob.obDatatypes) !! (Map.size ob.obDatatypes + 1)
  relax m = Map.mapWithKey (\u _ -> minimum (maxSampleNodes + 1 : map (ctorSize m) (ctors u))) m
  ctorSize m c = min (maxSampleNodes + 1) (1 + sum [ sizeOf m f | f <- c.cdFields ])
  sizeOf m = \case
    SData v -> Map.findWithDefault (maxSampleNodes + 1) v m
    _ -> 1

-- | The values themselves. With @deep@ (the check of a proof), a datatype
-- nested more than two deep still gets values, up to three per constructor
-- ('smallestOf'), so that the check always has a point to ask at, and fields
-- and options are combined by "L4.Prove.Sample"; without it (the Catala witness
-- search), such a datatype gets only its constructors with no fields, and its
-- fields are combined as they always were ('legacyDiagonal'), so that search and
-- the goldens built from it do not change.
samplesOver :: Bool -> Obligation -> [Rational] -> Sort -> [SampleValue]
samplesOver deep ob numbers = toList . goS (2 :: Int)
 where
  -- Each value comes with its size, in parts, and one of more than
  -- 'maxSampleNodes' is left out: a record of twenty levels with two fields at
  -- each has a smallest value of 1,572,863 parts, which the evaluator took four
  -- seconds and a gigabyte and a half to compare with itself (measured before
  -- the limit existed). A type left with no value at all makes the proof
  -- unknown (see "L4.Cli.Prove"), never proved.
  --
  -- The values of a sort come as a sequence, made once for each sort and depth
  -- however many records hold it: the inner choice of a choice of choices is the
  -- same for every option of the outer one, and a list of it made again for each
  -- of them took time and memory in proportion to the square of the options.
  goS :: Int -> Sort -> Seq.Seq SampleValue
  goS depth = \case
    SBool -> boolValues
    SReal -> numberValues
    SDate -> dateValues
    SData u -> memoS MapLazy.! (max 0 (min 2 depth), u)
    SPending _ -> Seq.empty   -- no input has one
  boolValues = Seq.fromList [leaf TC.trueRef, leaf TC.falseRef]
  numberValues = Seq.fromList [ SampleValue 1 IntSet.empty (Lit emptyAnno (NumericLit emptyAnno r)) | r <- numbers ]
  -- a date is written as the evaluator is given it: DATE_FROM_DMY of three numbers
  dateValues = Seq.fromList [ SampleValue 1 IntSet.empty (dateExpr t) | t <- dateOrder ob.obDates ]
  dateExpr (d, m, y) =
    App emptyAnno TC.dateFromDMYRef [ Lit emptyAnno (NumericLit emptyAnno (fromInteger n)) | n <- [d, m, y] ]
  -- lazy: a value is made only when something asks for its sort. Every sort
  -- 'goS' is asked for is a key: a datatype is registered in 'obDatatypes' before
  -- its fields are sorted, and what 'sortOf' returns for one is that registered
  -- type (a synonym is already the sort of what it names).
  memoS = MapLazy.fromList [ ((d, u), build d u) | d <- [0 .. 2], u <- Map.keys ob.obDatatypes ]
  build depth u
    | depth <= 0, deep = Seq.fromList (concat [ smallestOf j u | j <- [0 .. 2] ])
    | depth <= 0 = Seq.fromList [ SampleValue 1 (IntSet.singleton no) (App emptyAnno cd.cdResolved []) | (no, cd) <- numberedCtors u, null cd.cdFields ]
    -- The constructors take turns, so that every one has had a value before
    -- any has a second: a check that keeps the first few values of a list
    -- (the 64 points) still reaches every option of a choice, and so does a
    -- budget that leaves out only what is too large to try ('withinBudget').
    -- Only for the check of a proof: the candidates of `l4 coverage` and of the
    -- Catala witness gate keep their order, and the goldens built from it.
    | deep =
        Seq.fromList $ roundRobin
          [ [ v | v <- map (ctorValue no cd) (combineSeqs 256 (map (goS (depth - 1)) cd.cdFields))
                , v.svSize <= maxSampleNodes ]
          | (no, cd) <- numberedCtors u ]
    | otherwise =
        Seq.fromList $ concat
          [ [ v | v <- map (ctorValue no cd) (legacyDiagonal (map (goS (depth - 1)) cd.cdFields))
                , v.svSize <= maxSampleNodes ]
          | (no, cd) <- numberedCtors u ]
  leaf ref = SampleValue 1 IntSet.empty (App emptyAnno ref [])
  ctorValue no cd fs =
    SampleValue
      (1 + sum (map (.svSize) fs))
      (IntSet.insert no (IntSet.unions (map (.svCtors) fs)))
      (App emptyAnno cd.cdResolved (map (.svExpr) fs))
  -- every combination of the fields' samples while there are at most 256;
  -- past that, one per sample of the longest field, each field shifted by its
  -- position, so that every sample of every field still appears
  -- (the combination `l4 coverage` and the Catala witness search have always
  -- used, and the check of a proof used before "L4.Prove.Sample")
  legacyDiagonal :: [Seq.Seq SampleValue] -> [[SampleValue]]
  legacyDiagonal [] = [[]]
  legacyDiagonal fields
    | any Seq.null fields = []
    | product (map (toInteger . Seq.length) fields) <= 256 = sequence (map toList fields)
    | otherwise =
        [ [ Seq.index xs ((k + j) `mod` Seq.length xs) | (j, xs) <- zip [0 ..] fields ]
        | k <- [0 .. maximum (map Seq.length fields) - 1] ]
  -- Below the depth that gets every combination, a few values per
  -- constructor: each field is the smallest value of its own type (a type with
  -- no value of its own, such as a record that contains itself, leaves its
  -- constructor out).
  -- Without these, a record nested three deep had no sample values at all,
  -- and neither had anything that contained it.
  -- The smallest value comes in up to three variants, the j-th of which puts
  -- the j-th number of the list in every number, and a truth value that
  -- alternates, so that a number held three records deep is checked at three
  -- values and not one: three for a constructor that reaches a number, two for
  -- one that reaches only a truth value, one for one that reaches neither.
  -- (Decided by Claude 2026-12-04, pending Meng's review: three variants.)
  smallestOf j u = [ v | (cd, v) <- smallestCtors j Set.empty u, j < variants cd ]
  variants cd
    | any (reaches (\x -> x == SReal || x == SDate)) cd.cdFields = 3 :: Int
    | any (reaches (== SBool)) cd.cdFields = 2
    | otherwise = 1
  -- does the sort reach a sort of this kind, through fields? Each type is
  -- visited once: a record whose two fields have one type is not walked twice.
  reaches :: (Sort -> Bool) -> Sort -> Bool
  reaches p = fst . walk Set.empty
   where
    walk seen = \case
      SData v
        | Set.member v seen -> (False, seen)
        | otherwise ->
            foldl' (\(found, sn) f -> if found then (True, sn) else walk sn f)
                   (False, Set.insert v seen) (concatMap (.cdFields) (ctors v))
      srt -> (p srt, seen)
  smallest j seen = \case
    SBool -> [leaf (if even j then TC.trueRef else TC.falseRef)]
    SReal -> [ SampleValue 1 IntSet.empty (Lit emptyAnno (NumericLit emptyAnno r)) | r <- take 1 (drop j numbers) ]
    SDate -> take 1 (drop j (toList dateValues))
    SData u
      | Set.member u seen -> []
      | otherwise -> map snd (smallestCtors j seen u)
    SPending _ -> []
  smallestCtors j seen u =
    [ (cd, v)
    | (no, cd) <- numberedCtors u
    , let fields = perField (smallest j (Set.insert u seen)) cd.cdFields
    , all (not . null) fields
    , let v = ctorValue no cd [ minimumBy (comparing (.svSize)) f | f <- fields ]
    , v.svSize <= maxSampleNodes ]
  -- The values of each distinct sort among a record's fields are made once, so
  -- that a record whose two fields have one type holds one value in both, and a
  -- record eighteen levels deep, two fields at each, is eighteen values and not
  -- a quarter of a million: a value is its size and its constructors, worked
  -- out as it is built, and the evaluator is the only one to walk it in full.
  -- Without this, every candidate point of a type of forty large options was
  -- built part by part, and held, before the budget chose three.
  -- (The sorts are made distinct before their values are: a thunk for each field
  -- would be made twice, and the walk doubled at every level. And the table is
  -- lazy: a strict one makes the values of every field before the first is
  -- looked at, which defeats the stop at the first field that has none, and a
  -- type built from two others, each from two more, is built as often as its
  -- parts, though everything above a size is left out as soon as the first of
  -- its fields is.)
  perField :: (Sort -> [a]) -> [Sort] -> [[a]]
  perField f srts = map (table MapLazy.!) srts
   where table = MapLazy.fromList [ (srt, f srt) | srt <- nubOrd srts ]
  ctors u = map snd (numberedCtors u)
  numberedCtors u = Map.findWithDefault [] u numbered
  -- each constructor with its number, found once for the whole obligation
  numbered = Map.mapWithKey (\u cds -> [ (numberOf u cd, cd) | cd <- cds ]) ob.obDatatypes
  numberOf u cd = Map.findWithDefault 0 (u, getUnique cd.cdResolved) numberMap
  numberMap = constructorNumbers ob
