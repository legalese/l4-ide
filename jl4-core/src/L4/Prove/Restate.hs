{-# LANGUAGE MultiWayIf #-}
-- | Restate an @l4 prove@ script over whole numbers, for a solver that settles
-- more that way, without changing what the script asks.
--
-- "L4.Prove.Lower" writes every NUMBER as a @Real@ and reaches whole numbers
-- through @to_int@, @is_int@ and @to_real@. z3 handles that well. Axeyum settles
-- more of it when it is put over @Int@: of the 337 questions of L4's tests and
-- five encodings of real law that use @to_int@ or @is_int@, it answered 124 as
-- they are written, and settles 316 as 'restating' asks them, with 4.5 s for
-- each either way. As written it answers the other 514 nearly all: 492. It
-- prints each field of a value of a datatype and not the value itself, so the
-- fields are what is asked for. (All measured at Axeyum b7cecdf420, 2026-12-23,
-- but for the 316, 2026-12-25; experiments/axeyum/README.md has more, with z3
-- beside it.)
--
-- No step here loses a case, so @unsat@ of the restated script is @unsat@ of the
-- original (with what step 9 knows of the calendar). A model of one gives a model of the other too, but for the two steps
-- that say so (5 and 6), and what a model says is run through the evaluator:
--
-- 1. The @define-fun@s are unfolded, so that every term is closed.
-- 2. Each floor gets a name: @(to_int t)@ becomes a new @Int@ constant @k@ with
--    @to_real k <= t < to_real k + 1@, and @(is_int t)@ becomes @t = to_real k@.
--    Every real has exactly one floor, so exactly one @k@ exists.
-- 3. Where the assertions entail @x = to_real k@ for a constant @x@, @x@ is
--    replaced by @to_real k@.
-- 4. A comparison of two terms built from @to_real@, numerals, @+@, @-@, @*@ by
--    a constant, division by a constant and @ite@ is multiplied out into one of
--    @Int@ terms, and the floor of such a term is a @div@ by a positive number,
--    which in SMT-LIB is the floor.
--    A product with, or a division by, a rate that depends on a case, one of
--    several numbers written out, is in each case one with a number: @(* a (ite p
--    2.0 3.0))@ is @(ite p (* 2.0 a) (* 3.0 a))@, in which no unknown is
--    multiplied by another.
-- 5. A constant of a one-constructor type becomes one constant per field. One of
--    a type with a choice of @n@ constructors becomes the fields of each and
--    @n - 1@ Booleans, the first true one saying which constructor it holds (the
--    last, if none is), so that every assignment is exactly one constructor.
--    Testers, field reads and equalities are carried out on these, and no
--    datatype is left. (A field read of a constructor the value does not hold is
--    any value of the field's type here, one new constant for each value that is
--    read, where SMT-LIB asks that equal values give equal ones, however written.
--    That can add a model, which the evaluator's replay would report as a
--    disagreement (an ENCODING DEFECT) and never as a counterexample, and cannot
--    remove one, so it cannot make a proof.) An uninterpreted function of or to a
--    one-constructor type is one of, or several to, its fields.
-- 6. A division whose divisor may be zero says so: @(/ a b)@ becomes @(ite (= b
--    0) o (/ a b))@, @o@ being a new constant for each @a@, and so for @div@ and
--    @mod@. SMT-LIB leaves the value of a division by zero open, one for each
--    numerator, and a solver that has settled on one would say @unsat@ where
--    another value would do. (Two numerators that are equal and written
--    differently get two constants, which can add a model, as in 5. Step 10 may
--    write one numerator in two ways, in the branches of a case.)
-- 7. The @get-value@ asks for fields, and the reply is put back together, so
--    the caller reads an answer to the script it wrote. Every constant has a
--    plain name, and one that no assertion mentions is given a value here, as it
--    may take any.
--
-- 8. A script that would be too large with every term written out in full has a
--    @define-fun@ for each term it says more than once. What is said is the same.
--
-- 9. Where the assertions entail @x = v@ for a constant @x@ and a number (or
--    truth value) @v@ written out, @v@ is put for @x@ and what follows is worked
--    out: comparisons, whole-number arithmetic, floors, the case that is taken. That
--    can give another constant its value, and so on. An application of an
--    uninterpreted function to numbers written out is treated the same way, but
--    its equation is still asserted, since the function may be applied to
--    something equal. A claim about one day, "if the notice is given on 1 March
--    2024, then ...", becomes arithmetic that way.
--    The date of a day number that is known ("L4.Prove.Lower", 'civilFn') is
--    looked up in the evaluator's calendar. Where a script uses that function, it
--    also states what makes this date the only one, so nothing is added to it.
--
-- 10. What the assertions say of the range of a whole number is used ('ranged'). A
--    date's month is from 1 to 12, so the year that a rule reaches by adding six
--    months to a date and dividing by 12 is this one or the next: a quotient that
--    can be one of a few numbers is written as a case for each. A comparison that
--    the ranges settle is settled, sums are written with like terms together, and
--    in the branch of a case whose condition gives a term a value, that is its
--    value. The ranges used are asserted beside what is left.
--
-- A script this cannot restate (too large once unfolded, a recursive type, a
-- choice given to an uninterpreted function, a command it does not know) is
-- 'Left' with the reason. 'restating' then sends it as written, and does not
-- count an @unsat@ to it as a proof: a script as written may hold a term whose
-- value SMT-LIB leaves open (the field read of 5, the division of 6), which no
-- restated script does. A @sat@ still counts, since the evaluator replays it.
--
-- 'narrowed' is another question, whose @sat@ alone means anything: the same
-- script with each number a hundredth part of a whole one, and each number in an
-- everyday range. A search in a small range is a shorter one: of the 476
-- counterexamples Axeyum gave, 31 came from here and not from the restated script
-- alone in 4.5 s (as above). A model of it is a model of the original; its @unsat@
-- says nothing, and 'restating' drops it.
--
-- 'widened' is a third question, whose @unsat@ alone means anything: the
-- restated script with every whole number made a @Real@, and only some of what
-- follows from its being whole said of it: that it is at least 1 from 0, or 0, and
-- so for any whole numeral below 10^12 that it is itself compared with, and for
-- another one, where there are few ('maxPaired'); and what it leaves when it is
-- divided. Every model of the original is a model of it, and
-- it has others, so its @unsat@ is a proof and its @sat@ says nothing. It is a
-- question about real numbers alone, which suits a rule that rounds down once,
-- inside arithmetic that does not. Axeyum proves 84 claims this way, 17 of which
-- it does not prove from the restated script alone in 4.5 s (as above). It is not
-- only for Axeyum: z3 4.15.4 gives no answer in 10 s to one claim about a rates
-- rebate as written, and settles it at once in this form (2026-12-23).
--
-- Nothing here is trusted by a verdict of @refuted@, which the evaluator checks;
-- @proved@ rests on 'restate' or 'widened', as it does on "L4.Prove.Lower".
module L4.Prove.Restate
  ( Restated (..)
  , restate
  , narrowed
  , widened
  , restating
  , restatements
  ) where

import Base
import Control.Applicative ((<|>))
import qualified Data.IntMap.Strict as IntMap
import Data.Char (isDigit)
import Data.IntMap.Strict (IntMap)
import qualified Data.IntSet as IntSet
import qualified Data.Map.Strict as Map
import Data.Ratio (denominator, numerator)
import qualified Data.Set as Set
import qualified Data.Text as Text
import Data.Time.Calendar (Day (..), DayOfMonth, MonthOfYear, Year, addDays, toGregorian)
import GHC.Clock (getMonotonicTime)

import L4.Instant (dayNumberFromDay)
import L4.Prove.Engine (Solver (..))
import L4.Prove.LowerOurs (civilFn, dayPart, monthPart, yearPart)
import L4.Prove.Smt

data Restated = Restated
  { rsScript :: Text
  , rsReply  :: Text -> Either Text Text
    -- ^ what a solver printed for 'rsScript', as an answer to the original
    -- script; 'Left' why it cannot be one
  }

-- | A solver that is given each script restated, where it can be: first
-- 'narrowed', for a fifth of the time, where only @sat@ counts, then 'widened',
-- for as long, where only @unsat@ does, and then as a whole, for what is left
-- of it. With a second to spend only the whole question is asked, and with two
-- the wider one is left out, since each takes a second at least. A script that
-- cannot be restated is sent as written, and only its @sat@ counts.
--
-- What it said to an earlier question can take away its later @unsat@, which is
-- then no answer, with the reason: a @sat@ to the everyday question for which it
-- would not give the values, since the two contradict each other (and what it said
-- is the reason where it says unknown to the whole), and a proof of
-- the wider question that its own checker rejected.
restating :: Solver -> Solver
restating s = s
  { solverRun = \secs script -> case restate script of
      Left why -> (>>= asWritten why) <$> s.solverRun secs script
      Right r -> do
        start <- getMonotonicTime
        -- (a counterexample is no use to a question that asks for no values)
        (saidEveryday, everyday) <- if "(get-value" `Text.isInfixOf` script then early 2 secs (narrowed script) else pure notAsked
        case everyday of
          Right found | says "sat" found -> pure (Right found)
          _ -> do
            let claimed = either (const False) (says "sat") saidEveryday
            (saidWider, wider) <- if claimed then pure notAsked else early 3 secs (widened script)
            case wider of
              Right proof | says "unsat" proof -> pure (Right (proof
                <> "; note: asked in a wider form, which lets a whole number be a fraction and so allows cases that cannot arise\n"))
              _ -> do
                now <- getMonotonicTime
                let left = max 1 (secs - round (now - start))
                answer <- (>>= r.rsReply) <$> s.solverRun left r.rsScript
                pure case answer of
                  Right txt
                    | says "unsat" txt, claimed ->
                        Left "it contradicted itself: it said sat to the question asked of everyday values only, and unsat to the question asked of every value"
                    | says "unsat" txt, Left why <- saidWider, "CERTIFICATE REJECTED" `Text.isInfixOf` why ->
                        Left ("it said unsat, which is not counted as a proof here: its own checker had rejected its proof of a wider form of the question (" <> why <> ")")
                    -- a proof rests on the restatement too, so its row says so
                    | says "unsat" txt -> Right (txt <> "; note: asked in an equivalent form\n")
                  Right txt | says "sat" txt -> answer
                  Left why | "it said sat" `Text.isPrefixOf` why -> answer
                  -- neither is to be forgotten where it gave no answer to the whole,
                  -- or it would be asked in parts ("L4.Prove.Apart") and believed
                  _ | claimed -> Left "it said sat to the question asked of everyday values only, but would not give the values"
                    | Left why <- saidWider, "CERTIFICATE REJECTED" `Text.isInfixOf` why ->
                        Left ("it said unsat to a wider form of the question, and its own checker rejected that proof (" <> why <> ")")
                  -- the limit was on all the questions together
                  Left why | "timeout after " `Text.isPrefixOf` why -> Left ("timeout after " <> Text.pack (show secs) <> "s")
                  _ -> answer
  }
 where
  asWritten why txt = case parseSExprsPrefix txt of
    (Atom "unsat" : _, _) ->
      Left ("it said unsat, which is not counted as a proof here: the question could not be put in the form this solver is asked in (" <> why <> ")")
    (Atom "sat" : rest, _) | not (hasValues rest) -> Left (withoutValues txt)
    _ -> Right txt
  hasValues = \case
    SList pairs@(_ : _) : _ -> length [ () | SList [_, _] <- pairs ] == length pairs
    _ -> False
  -- what it said to a question asked for a fifth of the time, if there are this
  -- many seconds in all, and that read as an answer to the original
  early least secs = \case
    Right r | secs >= least -> (\said -> (said, said >>= r.rsReply)) <$> s.solverRun (max 1 (secs `div` 5)) r.rsScript
    _ -> pure notAsked
  notAsked = (Left "not asked", Left "not asked")

-- | Is this what the solver said first? (Not a prefix test: the reader of the
-- answer, in "L4.Prove.Engine", takes whole words.)
says :: Text -> Text -> Bool
says word txt = case parseSExprsPrefix txt of
  (Atom first' : _, _) -> first' == word
  _ -> False

-- | The scripts 'restating' sends in place of this one, each with a name for it.
-- None where the script is sent as written.
restatements :: Text -> [(Text, Text)]
restatements script = [ (name, r.rsScript) | (name, by) <- [("whole", restate), ("everyday", narrowed), ("wider", widened)], Right r <- [by script] ]

withoutValues :: Text -> Text
withoutValues txt =
  "it said sat, but would not give the values that make a counterexample: " <> Text.take 200 (Text.unwords (Text.words txt))

----------------------------------------------------------------------------
-- Terms, each distinct one held once
----------------------------------------------------------------------------

data Node
  = NAtom !Text
  | NApp ![Int]
  | NChoice ![(Text, Int, [Int])]
    -- ^ a value of a type with a choice of constructors: for each, whether it is
    -- the one held, and its fields. No solver is sent one.
  deriving stock (Eq, Ord)

data St = St
  { table    :: !(Map Node Int)
  , nodes    :: !(IntMap Node)
  , sizes    :: !(IntMap Int)      -- ^ characters when printed, roughly
  , steps    :: !Int
  , calls    :: !(Map (Text, [Int]) Int)
  , built    :: !(Map (Text, [Int]) Int)
    -- ^ what 'build' and 'tester' made of these, so that a value many terms
    -- share is looked into once
  , floors   :: !(IntMap Int)      -- ^ a real term, and the constant that is its floor
  , order    :: ![(Int, Int)]      -- ^ the same, latest first
  , opens    :: ![(Text, Text, Int)]
    -- ^ constants for a field read of a constructor that does not have it, with
    -- their sorts, latest first
  , wholes   :: !(IntMap (Maybe (Whole, Integer)))
  , normed   :: !(IntMap Int)
  , mixed    :: !(IntMap Bool)
  , entails  :: !(Map (Int, Bool) (Set (Int, Bool)))
  }

type M = StateT St (Either Text)

-- | An Int term, or an integer known.
data Whole = Known !Integer | Term !Int

-- | The day of a day number, as the evaluator counts them.
dayOfNumber :: Integer -> Day
dayOfNumber n = addDays (n - dayNumberFromDay start) start where start = ModifiedJulianDay 0

-- | The parts of a date, under the names of the fields of a script's dates.
dateParts :: [(Text, (Year, MonthOfYear, DayOfMonth) -> Integer)]
dateParts =
  [ (dayPart, \(_, _, d) -> toInteger d), (monthPart, \(_, m, _) -> toInteger m), (yearPart, \(y, _, _) -> y) ]

-- | How far unfolding may go, and how much may be printed, before the script is
-- sent as written instead (assumed, not ruled: chosen to be well under a second).
maxSteps, maxSize :: Int
maxSteps = 150000
maxSize = 1000000

-- | Count work done, and give up past 'maxSteps'.
tick :: Int -> M ()
tick n = do
  st <- get
  when (st.steps + n > maxSteps) (throwError "too large once its definitions are unfolded")
  put st { steps = st.steps + n }

intern :: Node -> M Int
intern n = do
  st <- get
  case Map.lookup n st.table of
    Just i -> pure i
    Nothing -> do
      let i = Map.size st.table
          size = case n of
            NAtom t -> Text.length t
            NApp xs -> min maxSize (2 + sum [ 1 + IntMap.findWithDefault 0 x st.sizes | x <- xs ])
            NChoice _ -> maxSize
      put st { table = Map.insert n i st.table, nodes = IntMap.insert i n st.nodes, sizes = IntMap.insert i size st.sizes }
      pure i

atom :: Text -> M Int
atom = intern . NAtom

app :: Text -> [Int] -> M Int
app h xs = atom h >>= \f -> intern (NApp (f : xs))

node :: Int -> M Node
node i = gets \st -> st.nodes IntMap.! i

-- | A term's head symbol and arguments.
viewTerm :: Int -> M (Maybe Text, [Int])
viewTerm i = node i >>= \case
  NAtom t -> pure (Just t, [])
  NApp [] -> pure (Nothing, [])
  NApp (f : xs) -> node f >>= \case
    NAtom t -> pure (Just t, xs)
    _ -> pure (Nothing, xs)
  NChoice _ -> pure (Nothing, [])

toSExpr :: IntMap Node -> Int -> SExpr
toSExpr ns = go where
  go i = case ns IntMap.! i of
    NAtom t -> Atom t
    NApp xs -> SList (map go xs)
    NChoice _ -> Atom "?"

-- | A name for each larger term that these say more than once, with its
-- definition, and how to print a term with those names.
sharing :: Map Text Text -> IntMap Node -> IntMap Int -> [Int] -> ([SExpr], Int -> SExpr)
sharing sorts ns sizes roots = ([ SList [Atom "define-fun", Atom n, SList [], Atom (sortIs i), whole' i] | (i, n) <- IntMap.toAscList names ], out)
 where
  parts i = case ns IntMap.! i of
    NApp xs -> xs
    _ -> []
  -- how many terms say each
  uses = snd (foldl' visit (IntSet.empty, IntMap.empty) roots)
  visit (seen, m) i
    | IntSet.member i seen = (seen, IntMap.insertWith (+) i (1 :: Int) m)
    | otherwise = foldl' visit (IntSet.insert i seen, IntMap.insertWith (+) i 1 m) (parts i)
  -- a term's parts were made before it, so each name is defined before it is used
  names = IntMap.fromList [ (i, "l4d" <> Text.pack (show i)) | (i, n) <- IntMap.toList uses, n > 1, IntMap.findWithDefault 0 i sizes > 40, isApplication i ]
  isApplication i = case ns IntMap.! i of
    NApp (_ : _ : _) -> True
    _ -> False
  out i = maybe (whole' i) Atom (IntMap.lookup i names)
  whole' i = case ns IntMap.! i of
    NAtom t -> Atom t
    NApp xs -> SList (map out xs)
    NChoice _ -> Atom "?"
  sortIs i = case ns IntMap.! i of
    NAtom t | t `elem` ["true", "false"] -> "Bool"
            | Just s <- Map.lookup t sorts -> s
            | Text.any (== '.') t -> "Real"
            | otherwise -> "Int"
    NApp (f : xs) | NAtom h <- ns IntMap.! f -> if
      | Just s <- Map.lookup h sorts -> s
      | h `elem` ["to_real", "/"] -> "Real"
      | h `elem` ["to_int", "div", "mod"] -> "Int"
      | h `elem` ["+", "-", "*"], x : _ <- xs -> sortIs x
      | h == "ite", [_, x, _] <- xs -> sortIs x
      | otherwise -> "Bool"
    _ -> "Bool"

-- | Is there a constructor or a choice left in the term, or anything made of one?
anyDatatype :: Env -> Int -> M Bool
anyDatatype env = \t -> evalStateT (go t) IntMap.empty
 where
  go :: Int -> StateT (IntMap ()) M Bool
  go t = gets (IntMap.member t) >>= \case
    True -> pure False
    False -> do
      modify' (IntMap.insert t ())
      lift (node t) >>= \case
        NAtom a -> pure (Set.member (bare a) env.ctors || Map.member (bare a) env.sels)
        NApp xs -> anyOf xs
        NChoice _ -> pure True
  anyOf = \case
    [] -> pure False
    x : xs -> go x >>= \b -> if b then pure True else anyOf xs

-- | The atoms of a set of terms.
atomsOf :: [Int] -> M (Set Int)
atomsOf ts = execStateT (traverse_ go ts) IntMap.empty >>= \seen ->
  Set.fromList . catMaybes <$> for (IntMap.keys seen) \i -> node i >>= \case
    NAtom _ -> pure (Just i)
    _ -> pure Nothing
 where
  go :: Int -> StateT (IntMap ()) M ()
  go t = gets (IntMap.member t) >>= \case
    True -> pure ()
    False -> do
      modify' (IntMap.insert t ())
      lift (node t) >>= \case
        NApp xs -> traverse_ go xs
        _ -> pure ()

memo :: (St -> IntMap a) -> (IntMap a -> St -> St) -> Int -> M a -> M a
memo field store i act = gets (IntMap.lookup i . field) >>= \case
  Just r -> pure r
  Nothing -> do
    r <- act
    modify' \st -> store (IntMap.insert i r (field st)) st
    pure r

----------------------------------------------------------------------------
-- The script's own declarations
----------------------------------------------------------------------------

data Env = Env
  { funs   :: Map Text ([Text], SExpr)
  , consts :: Map Text Int                  -- ^ a constant, as the term it became
  , types  :: Map Text [(Text, [(Text, Text)])]
    -- ^ a datatype's constructors, each with its selectors and their sorts
  , ctors  :: Set Text
  , sels   :: Map Text (Text, Int)          -- ^ a selector's constructor and position
  , opaque :: Map Text (Text, [Text], Text)
    -- ^ an uninterpreted function: a plain name for it, and its sorts
  , calendar :: Map Text (Integer -> Integer)
    -- ^ the day, the month and the year of a day number, under the plain names
    -- of the function that a script has for its date
  }

bare :: Text -> Text
bare = Text.dropAround (== '|')

isTrue, isFalse :: Int -> M Bool
isTrue i = (== NAtom "true") <$> node i
isFalse i = (== NAtom "false") <$> node i

bool :: Bool -> M Int
bool b = atom (if b then "true" else "false")

-- | A term of the script, unfolded and closed.
term :: Env -> Map Text Int -> SExpr -> M Int
term env bound e = do
  tick 1
  case e of
    Atom t
      | Just i <- Map.lookup t bound -> pure i
      | Just ([], body) <- Map.lookup t env.funs -> call t [] [] body
      | Just i <- Map.lookup t env.consts -> pure i
      | otherwise -> atom t
    SList [Atom "let", SList bs, body] -> do
      vs <- for bs \case
        SList [Atom n, v] -> (n,) <$> term env bound v
        _ -> throwError "a let it cannot read"
      term env (Map.fromList vs <> bound) body
    SList (Atom f : as) -> do
      xs <- traverse (term env bound) as
      case Map.lookup f env.funs of
        Just (ps, body) | length ps == length xs -> call f ps xs body
        _ | Just (g, ss, s) <- Map.lookup f env.opaque, length ss == length xs -> do
              parts <- concat <$> zipWithM (fieldValues env []) ss xs
              -- (a function of types without a field has nothing left to be given)
              fst <$> assemble env [] g s (\name _ -> if null parts then atom name else app name parts)
          | otherwise -> build env f xs
    SList [SList [Atom "_", Atom "is", Atom c], x] -> term env bound x >>= tester env c
    _ -> throwError ("a term it cannot read: " <> Text.take 80 (renderSExpr e))
 where
  call f ps xs body = gets (Map.lookup (f, xs) . (.calls)) >>= \case
    Just r -> pure r
    Nothing -> do
      r <- term env (Map.fromList (zip ps xs)) body
      modify' \st -> st { calls = Map.insert (f, xs) r st.calls }
      pure r

-- | A value of a one-constructor type as the values of its fields, all the way
-- down; any other value as itself.
fieldValues :: Env -> [Text] -> Text -> Int -> M [Int]
fieldValues env seen s x = tick 1 >> case Map.lookup s env.types of
  Nothing -> pure [x]
  Just _ | s `elem` seen -> throwError "a recursive type"
  Just [(_, fs)] -> concat <$> for fs \(f, fsort) -> build env f [x] >>= fieldValues env (s : seen) fsort
  Just _ -> throwError "a choice given to an uninterpreted function"

-- | A value of a type made of parts named after @n@, and those parts' names and
-- sorts, for a type that is, all the way down, of one constructor.
assemble :: Env -> [Text] -> Text -> Text -> (Text -> Text -> M Int) -> M (Int, [(Text, Text)])
assemble env seen n s leaf = tick 1 >> case Map.lookup s env.types of
  Nothing -> (, [(n, s)]) <$> leaf n s
  Just _ | s `elem` seen -> throwError "a recursive type"
  Just [(c, fs)] -> do
    parts <- for (zip [0 :: Int ..] fs) \(k, (_, fsort)) -> assemble env (s : seen) (n <> "f" <> Text.pack (show k)) fsort leaf
    i <- if null fs then atom c else app c (map fst parts)
    pure (i, concatMap snd parts)
  Just _ -> throwError "a choice returned by an uninterpreted function"

-- | Does the value hold this constructor?
tester :: Env -> Text -> Int -> M Int
tester env c x = once ("is " <> c, [x]) $ tick 1 >> node x >>= \case
 NChoice cs | t : _ <- [ t | (k, t, _) <- cs, bare k == bare c ] -> pure t
 _ -> viewTerm x >>= \case
  (Just k, _) | Set.member (bare k) env.ctors -> bool (bare k == bare c)
  (Just "ite", [p, a, b]) -> do
    a' <- tester env c a
    b' <- tester env c b
    build env "ite" [p, a', b']
  _ -> do
    h <- app "_" =<< traverse atom ["is", bareIfSimple c]
    intern (NApp [h, x])

-- | An application, with what its arguments settle carried out.
build :: Env -> Text -> [Int] -> M Int
build env f xs = once (f, xs) (buildNew env f xs)

-- | Do this the first time only.
once :: (Text, [Int]) -> M Int -> M Int
once key act = gets (Map.lookup key . (.built)) >>= \case
  Just r -> pure r
  Nothing -> do
    r <- act
    modify' \st -> st { built = Map.insert key r st.built }
    pure r

buildNew :: Env -> Text -> [Int] -> M Int
buildNew env f xs = tick (1 + length xs) >> case (f, xs) of
  ("to_int", [t]) -> viewTerm t >>= \case
    (Just "to_real", [i]) -> pure i
    _ -> floorOf t
  ("is_int", [t]) -> viewTerm t >>= \case
    (Just "to_real", [_]) -> bool True
    (Just n, []) | Just q <- readRational (Atom n) -> bool (denominator q == 1)
    _ -> do
      k <- app "to_real" . pure =<< floorOf t
      app "=" [t, k]
  ("and", _) -> junction "and" True
  ("or", _) -> junction "or" False
  ("not", [a]) -> do
    t <- isTrue a
    n <- isFalse a
    if t then bool False else if n then bool True else app f xs
  ("=>", [a, b]) -> do
    ta <- isTrue a
    fa <- isFalse a
    tb <- isTrue b
    if ta then pure b else if fa || tb then bool True else app f xs
  ("ite", [p, a, b]) -> do
    t <- isTrue p
    n <- isFalse p
    ta <- isTrue a
    fa <- isFalse a
    tb <- isTrue b
    fb <- isFalse b
    np <- if t || n then pure p else app "not" [p]
    if | t || a == b -> pure a
       | n -> pure b
       | ta && fb -> pure p
       | fa && tb -> pure np
       | ta -> build env "or" [p, b]
       | fa -> build env "and" [np, b]
       | tb -> build env "or" [np, a]
       | fb -> build env "and" [p, a]
       | otherwise -> app f xs
  ("=", [a, b])
    | a == b -> bool True
    | otherwise -> do
       na <- node a
       nb <- node b
       case (na, nb) of
        (NChoice cs, _) -> sameChoice cs b
        (_, NChoice cs) -> sameChoice cs a
        _ -> do
         va <- viewTerm a
         vb <- viewTerm b
         case (va, vb) of
          -- an equality of values that hold constructors, through an ite
          ((Just "ite", [p, x, y]), (Just d, _)) | isCtor d -> through p x y b
          ((Just d, _), (Just "ite", [p, x, y])) | isCtor d -> through p x y a
          ((Just "ite", [p, x, y]), (Just "ite", _)) -> do
            choice <- holdsChoice a
            if choice then through p x y b else app f xs
          ((Just c, as), (Just d, bs)) | isCtor c, isCtor d ->
            if bare c /= bare d then bool False else do
              es <- zipWithM (\x y -> build env "=" [x, y]) as bs
              build env "and" es
          _ -> app f xs
  -- a product with a rate that depends on a case is, in each case, a product
  -- with a number; and so for what is divided by one
  ("*", [a, b]) -> do
    na <- isNumeral a
    nb <- isNumeral b
    ca <- numbered a
    cb <- numbered b
    if | cb, not na -> inEachCase b \n -> build env "*" [n, a]
       | ca, not nb -> inEachCase a \n -> build env "*" [n, b]
       | otherwise -> folded
  ("/", [a, b]) -> numbered b >>= \cb -> if cb then inEachCase b \n -> app "/" [a, n] else app f xs
  _ | f `elem` ["+", "-", "div", "mod"] -> folded
  (_, [k]) | Just field <- Map.lookup f env.calendar -> integer k >>= \case
    Just n -> int (Known (field n))
    Nothing -> app f xs
  (_, [x]) | Just (c, n) <- Map.lookup (bare f) env.sels -> node x >>= \case
   NChoice cs | fs : _ <- [ fs | (k, _, fs) <- cs, bare k == c ], n < length fs -> pure (fs !! n)
   _ -> viewTerm x >>= \case
    (Just k, as) | bare k == c, n < length as -> pure (as !! n)
    -- a field read of a constructor that does not have it
    (Just k, _) | isCtor k, Just fsort <- fieldSort c n -> anyValue fsort `catchError` \_ -> app f xs
    (Just "ite", [p, a, b]) -> do
      a' <- build env f [a]
      b' <- build env f [b]
      build env "ite" [p, a', b']
    _ -> app f xs
  _ -> app f xs
 where
  -- whole numbers written out
  folded = if null xs then app f xs else traverse integer xs >>= \ns -> case (f, sequence ns) of
    ("+", Just ks) -> int (Known (sum ks))
    ("-", Just [k]) -> int (Known (negate k))
    ("-", Just (k : ks)) -> int (Known (k - sum ks))
    ("*", Just ks) -> int (Known (product ks))
    ("div", Just [n, d]) | d > 0 -> int (Known (n `div` d))
    ("mod", Just [n, d]) | d > 0 -> int (Known (n `mod` d))
    _ -> app f xs
  -- is it a choice between numbers written out?
  numbered t = viewTerm t >>= \case
    (Just "ite", [_, x, y]) -> (&&) <$> numbers x <*> numbers y
    _ -> pure False
  numbers t = tick 1 >> isNumeral t >>= \n -> if n then pure True else numbered t
  inEachCase t act = viewTerm t >>= \case
    (Just "ite", [p, x, y]) -> do
      x' <- inEachCase x act
      y' <- inEachCase y act
      build env "ite" [p, x', y']
    _ -> act t
  isCtor c = Set.member (bare c) env.ctors
  fieldSort c n = listToMaybe [ fsort | cs <- Map.elems env.types, (k, fs) <- cs, bare k == c, (_, fsort) <- take 1 (drop n fs) ]
  anyValue fsort = do
    at <- gets (length . (.opens))
    (v, leaves) <- expand Everywhere env [] ("l4f" <> Text.pack (show at)) fsort
    modify' \st -> st { opens = reverse leaves <> st.opens }
    pure v
  -- is an ite one between values that hold constructors?
  holdsChoice t = tick 1 >> node t >>= \case
    NChoice _ -> pure True
    _ -> viewTerm t >>= \case
      (Just "ite", [_, x, y]) -> holdsChoice x >>= \b -> if b then pure True else holdsChoice y
      (Just h, _) -> pure (isCtor h)
      _ -> pure False
  through p x y z = do
    x' <- build env "=" [x, z]
    y' <- build env "=" [y, z]
    build env "ite" [p, x', y']
  -- equal choices hold one constructor, with equal fields
  sameChoice cs other = viewTerm other >>= \case
    (Just "ite", [p, x, y]) -> do
      self <- intern (NChoice cs)
      through p x y self
    _ -> do
      ds <- for cs \(c, held, fs) -> do
        there <- tester env c other
        gone <- isFalse there
        if gone then pure there else do
          es <- for (zip [0 :: Int ..] fs) \(n, x) ->
            case [ g | (g, (k, m)) <- Map.toList env.sels, k == bare c, m == n ] of
              g : _ -> build env g [other] >>= \y -> build env "=" [x, y]
              [] -> throwError "a field without a selector"
          build env "and" (held : there : es)
      build env "or" ds
  junction name unit = do
    u <- bool unit
    z <- bool (not unit)
    let ys = nubOrd (filter (/= u) xs)
    if z `elem` ys then pure z else case ys of
      [] -> pure u
      [y] -> pure y
      _ -> app name ys

-- | Is it a number written out? (One divided by another is one too, if the other is not 0.)
isNumeral :: Int -> M Bool
isNumeral t = gets \st -> isJust (readRational (toSExpr st.nodes t))

-- | The integer an Int term is, where it is written out.
integer :: Int -> M (Maybe Integer)
integer t = viewTerm t >>= \case
  (Just n, []) | digits n -> pure (numerator <$> readRational (Atom n))
  (Just "-", [x]) -> viewTerm x >>= \case
    (Just n, []) | digits n -> pure (negate . numerator <$> readRational (Atom n))
    _ -> pure Nothing
  _ -> pure Nothing
 where
  digits n = not (Text.null n) && Text.all isDigit n

-- | The Int term that is the floor of a Real term. Whole numbers added to it are
-- added to its floor, so that @x@ and @x + 1@ share one name.
floorOf :: Int -> M Int
floorOf t = viewTerm t >>= \case
  (Just "+", xs@(_ : _ : _)) -> do
    ws <- for xs \x -> (x,) <$> whole x
    case (concat [ [ n | Just (n, 1) <- [w] ] | (_, w) <- ws ], [ x | (x, w) <- ws, not (isWhole w) ]) of
      ([], _) -> named t
      (ns, rest) -> do
        base <- case rest of
          [] -> pure []
          [r] -> (: []) <$> named r
          _ -> app "+" rest >>= named >>= \k -> pure [k]
        is <- traverse int ns
        case base <> is of
          [i] -> pure i
          is' -> app "+" is'
  _ -> named t
 where
  isWhole = \case
    Just (_, 1) -> True
    _ -> False
  named = nameFloor

-- | The Int constant that is the floor of a Real term.
nameFloor :: Int -> M Int
nameFloor t = gets (IntMap.lookup t . (.floors)) >>= \case
  Just k -> pure k
  Nothing -> do
    n <- gets (length . (.order))
    k <- atom ("l4k" <> Text.pack (show n))
    modify' \st -> st { floors = IntMap.insert t k st.floors, order = (t, k) : st.order }
    pure k

----------------------------------------------------------------------------
-- Arithmetic over whole numbers
----------------------------------------------------------------------------

int :: Whole -> M Int
int = \case
  Term i -> pure i
  Known n | n >= 0 -> atom (Text.pack (show n))
          | otherwise -> app "-" . pure =<< atom (Text.pack (show (negate n)))

scale :: Integer -> Whole -> M Whole
scale k = \case
  Known n -> pure (Known (k * n))
  Term i | k == 1 -> pure (Term i)
         | k == 0 -> pure (Known 0)
         | otherwise -> do
             c <- int (Known k)
             Term <$> app "*" [c, i]

-- | A Real term that is an Int term over a positive integer, as those two.
whole :: Int -> M (Maybe (Whole, Integer))
whole t = memo (.wholes) (\m st -> st { wholes = m }) t $ viewTerm t >>= \case
  (Just n, []) -> pure ((\q -> (Known (numerator q), denominator q)) <$> readRational (Atom n))
  (Just "to_real", [i]) -> viewTerm i >>= \case
    (Just n, []) | Just q <- readRational (Atom n) -> pure (Just (Known (numerator q), denominator q))
    _ -> pure (Just (Term i, 1))
  (Just "+", xs) -> sums "+" xs
  (Just "-", xs) -> sums "-" xs
  (Just "*", xs) -> traverse whole xs >>= \ws -> case sequence ws of
    Just ps
      | [] <- rest -> pure (Just (Known c, d))
      | [i] <- rest -> do
          r <- scale c (Term i)
          pure (Just (r, d))
     where
      rest = [ i | (Term i, _) <- ps ]
      c = product [ n | (Known n, _) <- ps ]
      d = product (map snd ps)
    _ -> pure Nothing
  (Just "/", [a, b]) -> do
    wa <- whole a
    wb <- whole b
    case (wa, wb) of
      (Just (n, d), Just (Known m, k)) | m /= 0 -> do
        n' <- scale (signum m * k) n
        pure (Just (n', d * abs m))
      _ -> pure Nothing
  (Just "ite", [p, a, b]) -> do
    wa <- whole a
    wb <- whole b
    case (wa, wb) of
      (Just x, Just y) -> do
        (d, ns) <- common [x, y]
        is <- traverse int ns
        r <- app "ite" (p : is)
        pure (Just (Term r, d))
      _ -> pure Nothing
  _ -> pure Nothing
 where
  common ps = do
    let d = foldl' lcm 1 (map snd ps)
    ns <- for ps \(n, k) -> scale (d `div` k) n
    pure (d, ns)
  sums op xs = traverse whole xs >>= \ws -> case sequence ws of
    Just ps@(_ : _) -> do
      (d, ns) <- common ps
      case [ n | Known n <- ns ] of
        ks | length ks == length ns -> pure (Just (Known (fold1 op ks), d))
        _ -> do
          is <- traverse int ns
          r <- app op is
          pure (Just (Term r, d))
    _ -> pure Nothing
  fold1 op = \case
    [n] | op == "-" -> negate n
    n : ns | op == "-" -> n - sum ns
    ns -> sum ns

-- | Does the term hold a Real part?
hasReal :: Int -> M Bool
hasReal t = memo (.mixed) (\m st -> st { mixed = m }) t $ viewTerm t >>= \case
  (Just n, []) -> pure (Text.any (== '.') n && isJust (readRational (Atom n)))
  (Just h, _) | h == "to_real" || h == "/" -> pure True
  (_, xs) -> anyM' xs
 where
  anyM' = \case
    [] -> pure False
    x : xs -> hasReal x >>= \b -> if b then pure True else anyM' xs

-- | Every comparison of whole-number Real terms, as one of Int terms.
norm :: Env -> Int -> M Int
norm env t = memo (.normed) (\m st -> st { normed = m }) t $ node t >>= \case
  NAtom _ -> pure t
  NChoice _ -> pure t
  NApp (f : xs) -> do
    xs' <- traverse (norm env) xs
    node f >>= \case
      NAtom op | [a, b] <- xs', Just cmp <- lookup op comparisons -> do
        real <- (||) <$> hasReal a <*> hasReal b
        ws <- if real then (,) <$> whole a <*> whole b else pure (Nothing, Nothing)
        case ws of
          (Just (n, d), Just (m, k)) -> do
            let l = lcm d k
            n' <- scale (l `div` d) n
            m' <- scale (l `div` k) m
            case (n', m') of
              (Known p, Known q) -> bool (cmp p q)
              _ -> do
                is <- traverse int [n', m']
                app op is
          _ -> (,) <$> integer a <*> integer b >>= \case
            (Just p, Just q) -> bool (cmp p q)
            _ | a == b, op `elem` ["=", "<=", ">="] -> bool True
              | otherwise -> app op xs'
      NAtom op -> build env op xs'
      _ -> intern (NApp (f : xs'))
  NApp [] -> pure t
 where
  comparisons = [("<", (<)), ("<=", (<=)), (">", (>)), (">=", (>=)), ("=", (==))] :: [(Text, Integer -> Integer -> Bool)]

-- | The terms, with every division whose divisor is not known to be other than
-- zero made to say so, and the constants that stand for its value there, with
-- their sorts. For terms that 'norm' has seen.
openDivisions :: Env -> [Int] -> M ([Int], [(Text, Text, Int)])
openDivisions env ts = do
  (ts', (_, opened)) <- runStateT (traverse go ts) (IntMap.empty, Map.empty)
  pure (ts', Map.elems opened)
 where
  go :: Int -> StateT (IntMap Int, Map (Text, Int) (Text, Text, Int)) M Int
  go t = gets (IntMap.lookup t . fst) >>= \case
    Just r -> pure r
    Nothing -> do
      r <- lift (viewTerm t) >>= \case
        (Just f, [a, b]) | Just zero <- lookup f [("/", "0.0"), ("div", "0"), ("mod", "0")] -> do
          a' <- go a
          b' <- go b
          divided <- lift (app f [a', b'])
          lift (whole b) >>= \case
            Just (Known n, _) | n /= 0 -> pure divided
            _ -> do
              o <- openValue f a'
              isZero <- lift (atom zero >>= \z -> app "=" [b', z] >>= norm env)
              lift (build env "ite" [isZero, o, divided])
        _ -> lift (node t) >>= \case
          NApp xs -> traverse go xs >>= lift . intern . NApp
          _ -> pure t
      modify' (first (IntMap.insert t r))
      pure r
  openValue f a = gets (Map.lookup (f, a) . snd) >>= \case
    Just (_, _, o) -> pure o
    Nothing -> do
      n <- gets (Map.size . snd)
      let name = "l4o" <> Text.pack (show n)
      o <- lift (atom name)
      modify' (second (Map.insert (f, a) (name, if f == "/" then "Real" else "Int", o)))
      pure o

-- | The atoms that hold wherever the term does, each with its sign.
entailed :: Bool -> Int -> M (Set (Int, Bool))
entailed pos t = gets (Map.lookup (t, pos) . (.entails)) >>= \case
  Just r -> pure r
  Nothing -> do
    r <- viewTerm t >>= \case
      (Just "not", [a]) -> entailed (not pos) a
      (Just "and", xs@(_ : _)) -> (if pos then Set.unions else meet) <$> traverse (entailed pos) xs
      (Just "or", xs@(_ : _)) -> (if pos then meet else Set.unions) <$> traverse (entailed pos) xs
      (Just "=>", [a, b]) -> do
        ea <- entailed (not pos) a
        eb <- entailed pos b
        pure ((if pos then meet else Set.unions) [ea, eb])
      _ -> pure (Set.singleton (t, pos))
    tick (Set.size r)
    modify' \st -> st { entails = Map.insert (t, pos) r st.entails }
    pure r
 where
  meet = \case
    [] -> Set.empty
    s : ss -> foldl' Set.intersection s ss

----------------------------------------------------------------------------
-- The whole script
----------------------------------------------------------------------------

-- | How a value the script asks for is put back together: from a term's value,
-- or a constructor and its fields; or, where there is a choice of constructors,
-- the first whose tester is true.
data Shape
  = Value Int
  | Over Int Text                 -- ^ an Int term's value, divided by a numeral
  | Built Text [Shape]
  | Choice [(Int, Text, [Shape])]

-- | The script put over whole numbers: an equivalent question.
restate :: Text -> Either Text Restated
restate = restateFor Everywhere

-- | The script put over whole numbers and asked only of everyday values. A
-- @sat@ answers the original; an @unsat@ does not.
narrowed :: Text -> Either Text Restated
narrowed = restateFor Everyday

-- | The restated script with every whole number made a real one, and some of
-- what is true only of whole numbers said of each. An @unsat@ answers the
-- original; a @sat@ does not. 'Left' where there is no whole number to widen,
-- since the question would be the restated one again.
widened :: Text -> Either Text Restated
widened script = do
  whole' <- restate script
  cmds <- parseSExprs whole'.rsScript
  let ints = [ n | SList [Atom "declare-const", Atom n, Atom "Int"] <- cmds ]
      functions = [ f | SList (Atom "declare-fun" : Atom f : _) <- cmds ]
      heading = takeWhile ("; " `Text.isPrefixOf`) (Text.lines whole'.rsScript) <> ["; widened: a whole number may be a fraction"]
      real = \case
        Atom "Int" -> Atom "Real"
        SList xs -> SList (map real xs)
        other -> other
  ((defined, claims), quotients) <- flip runStateT Map.empty do
    ds <- sequence [ SList . ([Atom "define-fun", Atom d, SList [], real s] <>) . (: []) <$> widen functions e
                   | SList [Atom "define-fun", Atom d, SList [], s, e] <- cmds, "l4d" `Text.isPrefixOf` d ]
    (ds,) <$> traverse (widen functions) [ e | SList [Atom "assert", e] <- cmds ]
  let found = Map.elems quotients
      wholes = ints <> [ q | (q, _) <- found ]
      -- true of any two whole numbers: one is less than the other by 1 at least, or is not less
      apart a b = SList [Atom "or", SList [Atom "<=", SList [Atom "+", a, Atom "1.0"], b], SList [Atom "<=", b, a]]
      pairs = if length wholes > maxPaired then [] else [ (Atom a, Atom b) | a <- wholes, b <- wholes, a /= b ]
      -- the whole numbers that one is compared with in so many words, and 0
      compared = Map.fromListWith Set.union [ (a, Set.singleton n) | e <- defined <> claims, (a, n) <- comparisons e ]
      facts = concatMap snd found
        <> [ f | a <- wholes, n <- Set.toList (Set.insert 0 (Set.filter small (Map.findWithDefault Set.empty a compared)))
               , f <- [ apart (Atom a) (decimal n), apart (decimal n) (Atom a) ] ]
        <> [ apart a b | (a, b) <- pairs ]
      out = Text.unlines heading <> renderScript
        ( [ c | c@(SList (Atom h : _)) <- cmds, h `elem` ["set-option", "set-logic"] ]
          <> [ real c | c@(SList (Atom h : _)) <- cmds, h `elem` ["declare-const", "declare-fun"] ]
          <> [ SList [Atom "declare-const", Atom q, Atom "Real"] | (q, _) <- found ]
          <> defined
          <> [ SList [Atom "assert", e] | e <- facts <> claims ]
          <> [ SList [Atom "check-sat"] ] )
  when (null wholes) (Left "no whole number in it")
  when (Text.length out >= maxSize) (Left "too large to print")
  pure Restated { rsScript = out, rsReply = onlyUnsat }
 where
  small n = abs n < 10 ^ (12 :: Int)
  decimal n = if n < 0 then SList [Atom "-", Atom (Text.pack (show (negate n)) <> ".0")] else Atom (Text.pack (show n) <> ".0")
  comparisons = \case
    SList [Atom op, Atom a, n] | op `elem` ["=", "<", "<=", ">", ">="], Just q <- readRational n, denominator q == 1 -> [(a, numerator q)]
    SList [Atom op, n, Atom a] | op `elem` ["=", "<", "<=", ">", ">="], Just q <- readRational n, denominator q == 1 -> [(a, numerator q)]
    SList es -> concatMap comparisons es
    Atom _ -> []
  onlyUnsat txt = case reply [] Map.empty [] txt of
    Right t | says "unsat" t -> Right t
    _ -> Left "a wider question that has an answer says nothing of the narrower one"

-- | How many whole numbers 'widened' compares each with each, at most (assumed,
-- not ruled): past it, each is compared only with 0 and the numerals beside it.
maxPaired :: Int
maxPaired = 8

-- | A term of a restated script, over reals. Each quotient of a division of
-- whole numbers by a positive one becomes a constant, kept with what is true of
-- it: for whole @n@ and @q@, @(div n d)@ is the @q@ with @d q <= n <= d q + d - 1@.
widen :: [Text] -> SExpr -> StateT (Map Text (Text, [SExpr])) (Either Text) SExpr
widen functions = go
 where
  go = \case
    Atom t | Text.all isDigit t, not (Text.null t) -> pure (Atom (t <> ".0"))
           | otherwise -> pure (Atom t)
    SList [Atom "to_real", x] -> go x
    SList [Atom op, n, d] | op `elem` ["div", "mod"] -> case readRational d of
      Just k | k > 0, denominator k == 1 -> do
        n' <- go n
        let key = renderSExpr (SList [n', d])
            times q = SList [Atom "*", decimal (numerator k), Atom q]
        q <- gets (Map.lookup key) >>= \case
          Just (q, _) -> pure q
          Nothing -> do
            q <- gets (("l4q" <>) . Text.pack . show . Map.size)
            modify' (Map.insert key (q,
              [ SList [Atom "<=", times q, n']
              , SList [Atom "<=", n', SList [Atom "+", times q, decimal (numerator k - 1)]] ]))
            pure q
        pure (if op == "div" then Atom q else SList [Atom "-", n', times q])
      _ -> throwError "a division by a number that is not a positive whole one"
    SList (Atom h : xs) | h `elem` heads || h `elem` functions -> SList . (Atom h :) <$> traverse go xs
    other -> throwError ("a term that has no wider form: " <> Text.take 60 (renderSExpr other))
  decimal n = Atom (Text.pack (show n) <> ".0")
  heads = ["and", "or", "not", "=>", "ite", "=", "distinct", "<", "<=", ">", ">=", "+", "-", "*", "/"] :: [Text]

data Range = Everywhere | Everyday
  deriving stock (Eq)

restateFor :: Range -> Text -> Either Text Restated
restateFor range script = do
  cmds <- parseSExprs script
  let types = Map.fromList
        [ (n, map ctorOf cs)
        | SList [Atom "declare-datatypes", SList ns, SList css] <- cmds, (SList (Atom n : _), SList cs) <- zip ns css ]
      ctorOf = \case
        SList (Atom c : fs) -> (c, [ (f, renderSExpr s) | SList [Atom f, s] <- fs ])
        other -> (renderSExpr other, [])
      cons = concat (Map.elems types)
      functions = Map.fromList
        [ (f, ("l4u" <> Text.pack (show (n :: Int)), map renderSExpr ss, renderSExpr s))
        | (n, (f, ss, s)) <- zip [0 ..] [ (f, ss, s) | SList [Atom "declare-fun", Atom f, SList ss@(_ : _), s] <- cmds ] ]
      env0 = Env
        { funs = Map.fromList
            [ (f, ([ p | SList [Atom p, _] <- ps ], body)) | SList [Atom "define-fun", Atom f, SList ps, _, body] <- cmds ]
        , consts = Map.empty
        , types = types
        , ctors = Set.fromList (map (bare . fst) cons)
        , opaque = functions
        , sels = Map.fromList [ (bare f, (bare c, i)) | (c, fs) <- cons, (i, (f, _)) <- zip [0 ..] fs ]
        , calendar = Map.fromList
            [ (g <> "f" <> Text.pack (show at), part . toGregorian . dayOfNumber)
            | Just (g, ["Int"], s) <- [Map.lookup civilFn functions]
            , Just [(_, fs)] <- [Map.lookup s types]
            , (at, (f, "Int")) <- zip [0 :: Int ..] fs
            , Just part <- [lookup f dateParts] ]
        }
  for_ cmds \case
    SList (Atom c : _) | c `elem` known -> pure ()
    other -> Left ("a command it does not know: " <> Text.take 60 (renderSExpr other))
  evalStateT (run range heading cmds env0) (St Map.empty IntMap.empty IntMap.empty 0 Map.empty Map.empty IntMap.empty [] [] IntMap.empty IntMap.empty IntMap.empty Map.empty)
 where
  -- which #ASSERT the script is about, and what was done to it
  heading = Text.unlines (takeWhile ("; " `Text.isPrefixOf`) (Text.lines script)
    <> [ if range == Everyday then "; restated, and asked only of everyday values" else "; restated in an equivalent form" ])
  known =
    [ "set-option", "set-logic", "declare-datatypes", "declare-const", "declare-fun", "define-fun"
    , "assert", "check-sat", "get-value" ]

run :: Range -> Text -> [SExpr] -> Env -> M Restated
run range heading cmds env0 = do
  -- 5. a constant of a one-constructor type, by its fields
  expanded <- for (zip [0 :: Int ..] [ (n, renderSExpr s) | Just (n, s) <- map constant cmds ]) \(at, (n, s)) -> do
    (i, leaves) <- expand range env0 [] ("l4x" <> Text.pack (show at)) s
    pure ((n, s, i), leaves)
  let env = env0 { consts = Map.fromList [ (n, i) | ((n, _, i), _) <- expanded ] }
      sortsOf = Map.fromList [ (n, s) | ((n, s, _), _) <- expanded ]
      wanted = [ n | SList [Atom "get-value", SList ts] <- cmds, Atom n <- ts ]
  functions <- fmap concat $ for (Map.elems env.opaque) \(g, ss, s) -> do
    from <- concat <$> for ss \a -> map snd . snd <$> assemble env [] "a" a (\name _ -> atom name)
    into <- snd <$> assemble env [] g s (\name _ -> atom name)
    pure [ SList [Atom "declare-fun", Atom name, SList (map Atom from), Atom t] | (name, t) <- into ]
  asserted <- traverse (term env Map.empty) [ e | SList [Atom "assert", e] <- cmds ]
  asked <- for wanted \n -> term env Map.empty (Atom n) >>= \i -> pure (n, i)
  -- 3. a constant the assertions make whole
  -- (none, where there is too much to go through: that loses no answer)
  facts <- (Set.unions <$> traverse (entailed True) asserted) `catchError` \_ -> pure Set.empty
  floorNames <- gets (.floors)
  let constantIds = Set.fromList [ i | (_, leaves) <- expanded, (_, _, i) <- leaves ]
  makeWhole <- fmap (IntMap.fromList . catMaybes) $ for (Set.toList facts) \case
    (f, True) -> viewTerm f >>= \case
      (Just "=", [a, b]) | (x, k) : _ <- [ (x, k) | (x, k) <- [(a, b), (b, a)], Set.member x constantIds, IntMap.member x floorNames ] -> do
        r <- app "to_real" [floorNames IntMap.! x]
        pure (if r == k then Just (x, k) else Nothing)
      _ -> pure Nothing
    _ -> pure Nothing
  let replace = substitute env makeWhole
  named <- gets (reverse . (.order))
  floorTerms <- for named \(t, k) -> (, k) <$> (replace t >>= norm env)
  asserted1 <- traverse (replace >=> norm env) asserted
  -- 9. what the assertions say has one value
  let before = Settled { sdPins = IntMap.empty, sdFloors = floorTerms, sdClaims = asserted1, sdKept = [] }
      constantId i = Set.member i constantIds || i `elem` map snd named
      applied f = f `elem` [ n | SList (Atom "declare-fun" : Atom n : _) <- functions ]
  Settled { sdPins = pins, sdFloors = floorsLeft, sdClaims = claims0, sdKept = kept } <-
    settle env constantId applied before `catchError` \_ -> pure before
  let settled = replace >=> putValues env pins
  -- 2 and 4. what each floor is
  floorBounds0 <- (<> kept) . concat <$> for [ (t, IntMap.findWithDefault k k pins) | (t, k) <- floorsLeft ] \(t', k) -> do
    rk <- app "to_real" [k]
    if t' == rk then pure [] else whole t' >>= \case
      Just (n, d) -> do
        i <- int n
        q <- if d == 1 then pure i else int (Known d) >>= \c -> app "div" [i, c]
        pure <$> app "=" [k, q]
      Nothing -> do
        one <- atom "1.0"
        next <- app "+" [rk, one]
        lo <- app "<=" [rk, t']
        hi <- app "<" [t', next]
        pure [lo, hi]
  parts <- for [ (n, i) | (n, i) <- asked, Map.member n env.funs ] \(n, i) -> (n,) <$> settled i
  -- 10. what the range of a whole number settles (none, where there is too much to
  -- go through, and what it takes is not counted: the script is restated either way)
  spent <- gets (.steps)
  fieldReads <- gets (.opens)
  let wholeNumbers = Set.fromList (map snd named <> [ i | (_, leaves) <- expanded, (_, "Int", i) <- leaves ] <> [ i | (_, "Int", i) <- fieldReads ])
      wholeFunctions = Set.fromList [ f | SList [Atom "declare-fun", Atom f, _, Atom "Int"] <- functions ]
  (floorBounds, claims, definitionsOfParts) <-
    (ranged env wholeNumbers wholeFunctions floorBounds0 claims0 (map snd parts)
      `catchError` \_ -> pure (floorBounds0, claims0, map snd parts)) <* modify' \st -> st { steps = spent }
  -- 6. the divisions that may be by zero
  (said, opened) <- openDivisions env (floorBounds <> claims <> definitionsOfParts)
  let (floorFacts, others) = splitAt (length floorBounds) said
      (asserted', definitions) = splitAt (length claims) others
      defined = zip (map fst parts) definitions
  -- 7. what to ask for
  shapes <- for asked \(n, i) ->
    if Map.member n env.funs then (n,) . Value <$> atom n
    else (n,) <$> (replace i >>= substitute env pins >>= \j -> shape env [] j (Map.findWithDefault "" n sortsOf))
  -- the everyday range: a whole number a script declares is a part of a date,
  -- and any other number is a number of hundredths
  bounds <- if range == Everywhere then pure [] else
    concat <$> for [ (n, i) | (_, leaves) <- expanded, (n, s, i) <- leaves, s /= "Bool" ] \(n, i) -> do
      let (lo, hi) = if "h" `Text.isSuffixOf` n then (-10000000, 10000000) else (0, 2400)
      l <- int (Known lo)
      h <- int (Known hi)
      traverse (app "<=" >=> settled) [[l, i], [i, h]]
  left <- or <$> traverse (anyDatatype env) said
  when left (throwError "a value of a type of the file's own is left in it")
  -- a constant that nothing said mentions may take any value
  mentioned <- atomsOf said
  let queries = nubOrd (concatMap (queriesOf . snd) shapes)
  literal <- Map.fromList . catMaybes <$> for queries \q -> do
    e <- gets \st -> toSExpr st.nodes q
    pure (if e `elem` [Atom "true", Atom "false"] || isJust (readRational e) then Just (q, e) else Nothing)
  let questions = filter (`Map.notMember` literal) queries
  st <- get
  let printed = asserted' <> floorFacts <> map snd defined
      size i = IntMap.findWithDefault 0 i st.sizes
      gone = Set.fromList (IntMap.keys makeWhole <> IntMap.keys pins)
      floorName k = renderSExpr (toSExpr st.nodes k)
      sorts = Map.fromList
        ( [ (n, s) | (_, leaves) <- expanded, (n, s, _) <- leaves ]
          <> [ (floorName k, "Int") | (_, k) <- named ]
          <> [ (n, s) | (n, s, _) <- opened <> st.opens ]
          <> [ (f, s) | SList [Atom "declare-fun", Atom f, _, Atom s] <- functions ] )
      -- 8. a script that would be too large with every term written out in full
      -- has a name for each term it says more than once
      (shared, out)
        | sum (map size printed) < maxSize = ([], toSExpr st.nodes)
        | otherwise = sharing sorts st.nodes st.sizes (bounds <> printed)
  let commands =
        [ c | c@(SList (Atom h : _)) <- cmds, h `elem` ["set-option", "set-logic"] ]
          <> functions
          <> [ constantOf n s i | (_, leaves) <- expanded, (n, s, i) <- leaves, not (Set.member i gone) ]
          <> [ constantOf (floorName k) "Int" k | (_, k) <- named, not (Set.member k gone) ]
          <> [ constantOf n s o | (n, s, o) <- opened <> reverse st.opens ]
          <> shared
          <> [ SList [Atom "assert", out a] | a <- bounds <> floorFacts <> asserted' ]
          <> [ SList [Atom "define-fun", Atom n, SList [], Atom "Bool", out i] | (n, i) <- defined ]
          <> [ SList [Atom "check-sat"] ]
          <> [ SList [Atom "get-value", SList (map out questions)] | not (null questions) ]
      constantOf n s i = case lookup s [("Bool", "false"), ("Int", "0"), ("Real", "0.0")] of
        Just v | not (Set.member i mentioned) -> SList [Atom "define-fun", Atom n, SList [], Atom s, Atom v]
        _ -> SList [Atom "declare-const", Atom n, Atom s]
      written = renderScript commands
  when (Text.length written >= maxSize) (throwError "too large to print")
  pure Restated { rsScript = heading <> written, rsReply = reply questions literal shapes }
 where
  constant = \case
    SList [Atom "declare-const", Atom n, s] -> Just (n, s)
    SList [Atom "declare-fun", Atom n, SList [], s] -> Just (n, s)
    _ -> Nothing

-- | A constant of this name and type, as the constants it is put as, with their
-- sorts (step 5 of the head of this file).
expand :: Range -> Env -> [Text] -> Text -> Text -> M (Int, [(Text, Text, Int)])
expand range env seen n s = tick 1 >> case Map.lookup s env.types of
  Just _ | s `elem` seen -> throwError "a recursive type"
  Just [(c, fs)] -> do
    parts <- fieldsOf (s : seen) n fs
    i <- if null fs then atom c else app c (map fst parts)
    pure (i, concatMap snd parts)
  Just cs@(_ : _) -> do
    parts <- for (zip [0 :: Int ..] cs) \(k, (_, fs)) -> fieldsOf (s : seen) (n <> "c" <> Text.pack (show k)) fs
    flags <- for (zip [0 :: Int ..] (drop 1 cs)) \(k, _) -> let b = n <> "b" <> Text.pack (show k) in (b,) <$> atom b
    -- the k-th constructor is held where the k-th flag is the first true one
    held <- for (zip [0 :: Int ..] cs) \(k, _) -> do
      off <- for (take k flags) \(_, b) -> build env "not" [b]
      build env "and" (off <> [ b | (_, b) <- take 1 (drop k flags) ])
    i <- intern (NChoice [ (c, h, map fst ps) | ((c, _), h, ps) <- zip3 cs held parts ])
    pure (i, [ (b, "Bool", x) | (b, x) <- flags ] <> concatMap (concatMap snd) parts)
  _ | s == "Real", range == Everyday -> do
        let hundredths = n <> "h"
        i <- atom hundredths
        r <- app "to_real" [i]
        c <- atom "100.0"
        (, [(hundredths, "Int", i)]) <$> app "/" [r, c]
    | otherwise -> do
        i <- atom n
        pure (i, [(n, s, i)])
 where
  fieldsOf seen' m fs = for (zip [0 :: Int ..] fs) \(k, (_, fsort)) -> expand range env seen' (m <> "f" <> Text.pack (show k)) fsort

-- | The assertions of a script once a term that they give one value is that
-- value: 'sdPins' says which, and what is left of the floors and the claims.
data Settled = Settled
  { sdPins   :: IntMap Int
  , sdFloors :: [(Int, Int)]
    -- ^ a Real term, and the constant that is its floor
  , sdClaims :: [Int]
  , sdKept   :: [Int]
    -- ^ equations to go on asserting
  }

-- | The term with those values in it, worked out: a value can settle a
-- comparison, that a branch, and that an argument for which there is a value.
putValues :: Env -> IntMap Int -> Int -> M Int
putValues env pins
  | IntMap.null pins = norm env
  | otherwise = go (12 :: Int)
 where
  go rounds t = do
    t' <- substitute env pins t >>= norm env
    if t' == t || rounds == 0 then pure t' else go (rounds - 1) t'

-- | Put its value for each constant that the assertions say has one, work out
-- what that settles, and again for what follows from it. An application of an
-- uninterpreted function to numerals is treated the same way, but its equation
-- is kept, since the function may be applied to terms that turn out equal to
-- those numerals.
settle :: Env -> (Int -> Bool) -> (Text -> Bool) -> Settled -> M Settled
settle env constant applied = go (12 :: Int)
 where
  go rounds sd = do
    facts <- Set.unions <$> traverse (entailed True) sd.sdClaims
    found <- IntMap.fromList . catMaybes <$> traverse value (Set.toList facts)
    let new = IntMap.difference found sd.sdPins
    if IntMap.null new || rounds == 0 then pure sd else do
      kept <- fmap catMaybes $ for (IntMap.toList new) \(t, v) ->
        if constant t then pure Nothing else Just <$> app "=" [t, v]
      (pins, floors, clash) <- foldM floorStep (sd.sdPins <> new, [], []) sd.sdFloors
      claims <- traverse (putValues env pins) sd.sdClaims
      go (rounds - 1) Settled { sdPins = pins, sdFloors = reverse floors, sdClaims = clash <> claims, sdKept = nubOrd (sd.sdKept <> kept) }
  -- In the order they were named, so that one inside another comes first. A
  -- floor may have a value by now that the claims gave it, which is gone from
  -- them: where its term has another, no input is left.
  floorStep (pins, left, clash) (t, k) = do
    t' <- putValues env pins t
    whole t' >>= \case
      Just (Known n, d) -> do
        v <- int (Known (n `div` d))
        differs <- if IntMap.findWithDefault v k pins == v then pure [] else (: []) <$> bool False
        pure (IntMap.insert k v pins, left, differs <> clash)
      _ -> pure (pins, (t', k) : left, clash)
  value (f, holds) = viewTerm f >>= \case
    (Just _, []) | constant f -> Just . (f,) <$> bool holds
    (Just "=", [a, b]) | holds -> do
      la <- isValue a
      lb <- isValue b
      ca <- settles a
      cb <- settles b
      pure if | lb && ca -> Just (a, b)
              | la && cb -> Just (b, a)
              | otherwise -> Nothing
    _ -> pure Nothing
  isValue t = viewTerm t >>= \case
    (Just "to_real", [i]) -> isJust <$> integer i
    _ -> isNumeral t
  settles t | constant t = pure True
            | otherwise = viewTerm t >>= \case
                (Just f, xs@(_ : _)) | applied f -> and <$> traverse isValue xs
                _ -> pure False

----------------------------------------------------------------------------
-- What is known of the range of a whole number
----------------------------------------------------------------------------

-- | The least and the greatest that a whole number may be, where there is one.
type Span = (Maybe Integer, Maybe Integer)

-- | A sum of whole-number terms, each with a factor that is not 0, and a number.
data Sum = Sum !Integer !(IntMap Integer)

-- | What is known where a term is read.
data Ranges = Knows
  { knSpans :: !(IntMap Span)   -- ^ of a constant
  , knSums  :: !(IntMap Sum)    -- ^ a constant that is the sum of others
  }

-- | What was made of each term under the same 'Ranges', and its range.
type Ranged = StateT (IntMap Int, IntMap Span) M

plusSum :: Sum -> Sum -> Sum
plusSum (Sum a xs) (Sum b ys) = Sum (a + b) (IntMap.filter (/= 0) (IntMap.unionWith (+) xs ys))

timesSum :: Integer -> Sum -> Sum
timesSum 0 _ = Sum 0 IntMap.empty
timesSum k (Sum a xs) = Sum (k * a) (IntMap.map (k *) xs)

plusSpan :: Span -> Span -> Span
plusSpan (a, b) (c, d) = ((+) <$> a <*> c, (+) <$> b <*> d)

timesSpan :: Integer -> Span -> Span
timesSpan k (a, b)
  | k >= 0 = ((k *) <$> a, (k *) <$> b)
  | otherwise = ((k *) <$> b, (k *) <$> a)

-- | The number a sum of nothing but a number is.
constantSum :: Sum -> Maybe Integer
constantSum (Sum n xs) = if IntMap.null xs then Just n else Nothing

-- | Work the assertions out with what they say of the range of each whole number
-- (step 10 of the head of this file). What is said of a floor comes first, each
-- before what reads it; then the claims, and then terms that are read where all
-- of these hold.
ranged :: Env -> Set Int -> Set Text -> [Int] -> [Int] -> [Int] -> M ([Int], [Int], [Int])
ranged env ints functions floors claims others = do
  facts <- Set.toList . Set.unions <$> traverse (entailed True) claims
  spans <- IntMap.fromListWith within . concat <$> traverse limit facts
  said <- concat <$> for (IntMap.toList spans) \(x, (lo, hi)) -> do
    l <- for lo \n -> int (Known n) >>= \i -> app "<=" [i, x]
    h <- for hi \n -> int (Known n) >>= \i -> app "<=" [x, i]
    pure (catMaybes [l, h])
  (floors', known) <- foldM floorStep ([], Knows { knSpans = spans, knSums = IntMap.empty }) floors
  (claims', others') <- flip evalStateT (IntMap.empty, IntMap.empty) $
    (,) <$> traverse (simple known) claims <*> traverse (simple known) others
  pure (said <> reverse floors', claims', others')
 where
  within (a, b) (c, d) = (furthest max a c, furthest min b d)
  furthest pick a b = case (a, b) of
    (Just x, Just y) -> Just (pick x y)
    _ -> a <|> b

  isConstant x = Set.member x ints

  -- what one of the facts says of the range of a constant
  limit (f, holds) = viewTerm f >>= \case
    (Just op, [a, b]) | Just (up, strict) <- lookup op orders -> do
      na <- integer a
      nb <- integer b
      -- a <= b, or a < b, or the negation, b < a, or b <= a
      let (lower, upper, strictly) = if up == holds then ((a, na), (b, nb), strict == holds) else ((b, nb), (a, na), strict == holds)
          less = if strictly then 1 else 0
      pure case (lower, upper) of
        ((_, Just n), (x, Nothing)) | isConstant x -> [(x, (Just (n + less), Nothing))]
        ((x, Nothing), (_, Just n)) | isConstant x -> [(x, (Nothing, Just (n - less)))]
        _ -> []
    _ -> pure []
  -- is it an order that goes up, and does it leave out equality?
  orders = [("<=", (True, False)), ("<", (True, True)), (">=", (False, False)), (">", (False, True))] :: [(Text, (Bool, Bool))]

  -- An equation for a floor is worked out with what is known without it.
  floorStep (done, known) f = do
    ((f', learnt), _) <- runStateT (equation known f) (IntMap.empty, IntMap.empty)
    pure (f' : done, learnt)
  equation known f = lift (viewTerm f) >>= \case
    (Just "=", [k, e]) | isConstant k -> do
      e' <- simple known e
      s <- sumOf known e'
      size <- lift (gets (IntMap.findWithDefault 0 e' . (.sizes)))
      (lo, hi) <- spanOfSum known s
      f' <- lift (app "=" [k, e'])
      pure (f', Knows
        { knSpans = IntMap.insertWith within k (lo, hi) known.knSpans
        , knSums = if size < maxSummed then IntMap.insert k s known.knSums else known.knSums })
    _ -> (, known) <$> simple known f

  isInt :: Int -> M Bool
  isInt t | isConstant t = pure True
          | otherwise = tick 1 >> viewTerm t >>= \case
    (Just n, []) -> pure (Text.all isDigit n && not (Text.null n))
    (Just h, xs)
      | h `elem` ["div", "mod", "to_int"] -> pure True
      | h `elem` ["+", "-", "*"] -> allM isInt xs
      | h == "ite", [_, a, _] <- xs -> isInt a
      | otherwise -> pure (Set.member h functions)
    _ -> pure False
  allM p = \case
    [] -> pure True
    x : xs -> p x >>= \b -> if b then allM p xs else pure False

  sumOf :: Ranges -> Int -> Ranged Sum
  sumOf known t
    | Just s <- IntMap.lookup t known.knSums = pure s
    | otherwise = lift (tick 1 >> integer t) >>= \case
        Just n -> pure (Sum n IntMap.empty)
        Nothing -> lift (viewTerm t) >>= \case
          (Just "+", xs@(_ : _)) -> foldl1 plusSum <$> traverse (sumOf known) xs
          (Just "-", [x]) -> timesSum (-1) <$> sumOf known x
          (Just "-", x : xs@(_ : _)) -> do
            s <- sumOf known x
            foldl' plusSum s . map (timesSum (-1)) <$> traverse (sumOf known) xs
          (Just "*", [x, y]) -> do
            sx <- sumOf known x
            sy <- sumOf known y
            pure if | Just n <- constantSum sx -> timesSum n sy
                    | Just n <- constantSum sy -> timesSum n sx
                    | otherwise -> itself
          _ -> pure itself
   where itself = Sum 0 (IntMap.singleton t 1)

  fromSum (Sum n xs) = do
    ts <- for (IntMap.toList xs) \(x, k) -> scale k (Term x) >>= int
    c <- if n == 0 then pure [] else (: []) <$> int (Known n)
    case ts <> c of
      [] -> int (Known 0)
      [t] -> pure t
      ts' -> app "+" ts'

  spanOfSum :: Ranges -> Sum -> Ranged Span
  spanOfSum known (Sum n xs) =
    foldl' plusSpan (Just n, Just n) <$> for (IntMap.toList xs) \(x, k) -> timesSpan k <$> spanOf known x

  spanOf :: Ranges -> Int -> Ranged Span
  spanOf known t
    | Just s <- IntMap.lookup t known.knSpans = pure s
    | otherwise = gets (IntMap.lookup t . snd) >>= \case
        Just s -> pure s
        Nothing -> do
          s <- lift (tick 1 >> integer t) >>= \case
            Just n -> pure (Just n, Just n)
            Nothing -> lift (viewTerm t) >>= \case
              (Just "ite", [_, a, b]) -> do
                (a1, a2) <- spanOf known a
                (b1, b2) <- spanOf known b
                pure (min <$> a1 <*> b1, max <$> a2 <*> b2)
              (Just op, [x, y]) | op `elem` ["div", "mod"] -> lift (integer y) >>= \case
                Just d | d > 0 -> do
                  (lo, hi) <- sumOf known x >>= spanOfSum known
                  pure case (op, lo, hi) of
                    ("div", _, _) -> ((`div` d) <$> lo, (`div` d) <$> hi)
                    (_, Just l, Just h) | l >= 0, h < d -> (lo, hi)
                    _ -> (Just 0, Just (d - 1))
                _ -> pure (Nothing, Nothing)
              (Just op, _ : _) | op `elem` ["+", "-", "*"] -> sumOf known t >>= \case
                Sum 0 xs | IntMap.toList xs == [(t, 1)] -> pure (Nothing, Nothing)
                s' -> spanOfSum known s'
              _ -> pure (Nothing, Nothing)
          modify' (second (IntMap.insert t s))
          pure s

  simple :: Ranges -> Int -> Ranged Int
  simple known t = gets (IntMap.lookup t . fst) >>= \case
    Just r -> pure r
    Nothing -> do
      r <- lift (tick 1 >> viewTerm t) >>= \case
        (Just "ite", [p, a, b]) -> do
          p' <- simple known p
          a' <- simple known a
          b' <- simple known b
          -- where the condition gives a term a value, that is its value in this branch
          a'' <- given p' >>= \case
            Just (x, n) -> do
              v <- lift (int (Known n))
              changed <- lift (substitute env (IntMap.singleton x v) a')
              if changed == a' then pure a' else simple known changed
            Nothing -> pure a'
          lift (build env "ite" [p', a'', b'])
        (Just f, xs@(_ : _)) -> traverse (simple known) xs >>= apply f
        -- a floor that is a number written out
        _ | Just n <- constantSum =<< IntMap.lookup t known.knSums -> lift (int (Known n))
          | otherwise -> pure t
      modify' (first (IntMap.insert t r))
      pure r
   where
    given p = lift (viewTerm p) >>= \case
      (Just "=", [a, b]) -> lift (allM isInt [a, b]) >>= \whole' -> if not whole' then pure Nothing else
        difference a b >>= \case
          Sum n xs | [(x, k)] <- IntMap.toList xs, abs k == 1 -> pure (Just (x, negate (k * n)))
          _ -> pure Nothing
      _ -> pure Nothing
    difference a b = plusSum <$> sumOf known a <*> (timesSum (-1) <$> sumOf known b)
    apply f xs = do
      whole' <- lift (allM isInt xs)
      case (f, xs) of
        _ | not whole' -> lift (build env f xs)
        (_, [a, b]) | Just decided <- lookup f comparisons -> do
          s <- difference a b >>= spanOfSum known
          case decided s of
            Just answer -> lift (bool answer)
            Nothing -> lift (build env f xs)
        (_, _) | f `elem` ["+", "-", "*"] -> lift (app f xs) >>= sumOf known >>= lift . fromSum
        (_, [n, d]) | f `elem` ["div", "mod"] -> do
          s <- sumOf known n
          range <- spanOfSum known s
          lift (integer d) >>= \case
            Just k | k > 0, (Just lo, Just hi) <- range, let first' = lo `div` k; last' = hi `div` k, last' - first' <= maxCases -> do
              n' <- lift (fromSum s)
              lowest <- lift (int (Known first'))
              q <- foldM (\lower c -> do
                from <- lift (int (Known (k * c)))
                it <- lift (int (Known c))
                atLeast <- lift (app "<=" [from, n'])
                lift (app "ite" [atLeast, it, lower])) lowest [first' + 1 .. last']
              if f == "div" then pure q else do
                sq <- sumOf known q
                lift (fromSum (plusSum s (timesSum (negate k) sq)))
            _ -> lift (build env f xs)
        _ -> lift (build env f xs)
    -- what the range of the difference of two numbers says of a comparison of them
    comparisons =
      [ ("=", \(lo, hi) -> if maybe False (> 0) lo || maybe False (< 0) hi then Just False else if lo == Just 0 && hi == Just 0 then Just True else Nothing)
      , ("<=", \(lo, hi) -> if maybe False (<= 0) hi then Just True else if maybe False (> 0) lo then Just False else Nothing)
      , ("<", \(lo, hi) -> if maybe False (< 0) hi then Just True else if maybe False (>= 0) lo then Just False else Nothing)
      , (">=", \(lo, hi) -> if maybe False (>= 0) lo then Just True else if maybe False (< 0) hi then Just False else Nothing)
      , (">", \(lo, hi) -> if maybe False (> 0) lo then Just True else if maybe False (<= 0) hi then Just False else Nothing)
      ] :: [(Text, Span -> Maybe Bool)]

-- | A quotient of a number in a known range is written as one of its cases where
-- there are this many or fewer besides the least; and a floor that is a sum
-- shorter than this many characters is put for its name in other sums. (Assumed,
-- not ruled.)
maxCases :: Integer
maxCases = 3

maxSummed :: Int
maxSummed = 200

queriesOf :: Shape -> [Int]
queriesOf = \case
  Value i -> [i]
  Over i _ -> [i]
  Built _ ss -> concatMap queriesOf ss
  Choice cs -> concat [ t : concatMap queriesOf ss | (t, _, ss) <- cs ]

shape :: Env -> [Text] -> Int -> Text -> M Shape
shape env seen i s = tick 1 >> case Map.lookup s env.types of
  Nothing -> viewTerm i >>= \case
    (Just "to_real", [k]) -> pure (Value k)
    (Just "/", [a, b]) -> (,) <$> viewTerm a <*> viewTerm b >>= \case
      ((Just "to_real", [k]), (Just d, [])) -> pure (Over k d)
      _ -> pure (Value i)
    _ -> pure (Value i)
  Just _ | s `elem` seen -> throwError "a recursive type"
  Just cs -> viewTerm i >>= \case
    (Just k, _) | Just (c, fs) <- find ((== bare k) . bare . fst) cs -> fields c fs
    _ | [(c, fs)] <- cs -> fields c fs
      | otherwise -> Choice <$> for cs \(c, fs) -> do
          t <- tester env c i
          fields c fs >>= \case
            Built _ ss -> pure (t, c, ss)
            other -> pure (t, c, [other])
 where
  fields c fs = Built c <$> for fs \(f, fsort) -> build env f [i] >>= \x -> shape env (s : seen) x fsort

substitute :: Env -> IntMap Int -> Int -> M Int
substitute env m
  | IntMap.null m = pure
  | otherwise = \t -> evalStateT (go t) IntMap.empty
 where
  go :: Int -> StateT (IntMap Int) M Int
  go t = case IntMap.lookup t m of
    Just r -> pure r
    Nothing -> gets (IntMap.lookup t) >>= \case
      Just r -> pure r
      Nothing -> do
        -- a term with those values in it may be one that has a value itself
        r <- fmap (\r -> IntMap.findWithDefault r r m) $ lift (node t) >>= \case
          NApp (f : xs) -> do
            xs' <- traverse go xs
            lift $ node f >>= \case
              NAtom op -> build env op xs'
              _ -> intern (NApp (f : xs'))
          NChoice cs -> do
            cs' <- for cs \(c, h, fs) -> (c,,) <$> go h <*> traverse go fs
            lift (intern (NChoice cs'))
          _ -> pure t
        modify' (IntMap.insert t r)
        pure r

-- | A solver's reply to the restated script, as one to the original.
reply :: [Int] -> Map Int SExpr -> [(Text, Shape)] -> Text -> Either Text Text
reply questions literal shapes txt = case parseSExprsPrefix txt of
  (Atom "sat" : rest, _) -> case rest of
    _ | null questions -> Right (sat Map.empty)
    SList pairs : _ | values@(_ : _) <- [ v | SList [_, v] <- pairs ], length values == length questions ->
      Right (sat (Map.fromList (zip questions values)))
    _ -> Left (withoutValues txt)
   where
    sat vs = "sat\n" <> renderSExpr (SList [ SList [Atom n, value (vs <> literal) s] | (n, s) <- shapes ]) <> "\n"
  -- with what the solver says the answer rests on
  (Atom "unsat" : _, _) -> Right (Text.unlines ("unsat" : filter ("; note: " `Text.isPrefixOf`) (Text.lines txt)))
  _ -> Right txt
 where
  value vs = \case
    Value i -> Map.findWithDefault (Atom "?") i vs
    Over i d -> maybe (Atom "?") (\v -> SList [Atom "/", v, Atom d]) (Map.lookup i (vs :: Map Int SExpr))
    Built c [] -> Atom c
    Built c ss -> SList (Atom c : map (value vs) ss)
    Choice cs -> case [ (c, ss) | (t, c, ss) <- cs, Map.lookup t vs == Just (Atom "true") ] of
      (c, ss) : _ -> value vs (Built c ss)
      [] -> Atom "?"
