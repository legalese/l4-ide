{-# LANGUAGE BlockArguments #-}
{-# LANGUAGE LambdaCase #-}
{-# LANGUAGE OverloadedRecordDot #-}
{-# LANGUAGE OverloadedStrings #-}
{-# LANGUAGE RecordWildCards #-}

-- | The ladder that the service sends says what L4 says (legalese/l4-ide#1641,
-- #1640).
--
-- Random rules over a few inputs are written out as L4 and evaluated with
-- @#EVAL@ on every set of answers. For each, the ladder that
-- 'buildDecisionQueryCacheFromCompiled' draws is taken, the value of each of its
-- leaves under those answers is worked out, and two readers of the ladder are
-- held to what the evaluator said:
--
--   * the query plan, here, on every full set of answers and on some partial ones;
--   * the picture, in @ts-shared/ladder-core/test/ladder-truth.test.ts@, from the
--     fixture that this module writes and checks.
--
-- The rules have AND, OR, NOT, IMPLIES, plain words of the text, @REFUSE@, a named
-- rule that always refuses, of the file and of an import (the prelude's @TBD@), TRUE
-- and FALSE, IF, BRANCH, CONSIDER, some with a case missing, at which L4 stops with an
-- error, WHERE, and calls with inputs of a rule that cannot refuse.
--
-- What they leave out, because the ladder does not say there what L4 says:
--
--   * a guard that may refuse in front of an answer that is the constant FALSE: such
--     a row has no branch of its own, and its guard is drawn only where a later row
--     has another answer ('genE');
--   * a CONSIDER that takes a value apart and names what is in it, with a refusal
--     inside: one box, which is asked about;
--   * a WHERE definition that refuses on some answers only: one box, which is asked
--     about ('genRule');
--   * a call with inputs of a rule that may refuse, or always does: one box, which is
--     asked about.
--
-- Here and in what the generator keeps apart, a CONSIDER with a case missing is one that
-- may refuse: the reason is the sentence on its box ("L4.Viz.MissingCases").
--
-- What they leave out for no such reason, so that nothing here speaks for it:
-- comparisons, but those the drawing makes of a CONSIDER; inputs that are not BOOLEAN,
-- but @kind@; a comparison with a refusal inside it; a named rule without inputs that
-- can be answered; calls with named inputs; rules written as DECIDE clauses, as a LET
-- or with a section's GIVEN; the same test written twice, but for a bare input; and the
-- editor's ladder, with its calls drawn open and its simplified form.
--
-- The generator is its own small one and not QuickCheck's, so that the fixture
-- changes only when this file or the ladder does.
--
-- @JL4_LADDER_TRUTH_RULES=5000 JL4_LADDER_TRUTH_OUT=rules.jsonl@ runs more rules and
-- writes them somewhere else; the TypeScript test reads them back with
-- @LADDER_TRUTH_FILE=rules.jsonl@.
module LadderTruthSpec (spec) where

import Control.Monad (forM, replicateM, unless, when)
import Control.Monad.State.Strict (State, evalState, get, put, runState, state)
import Control.Monad.Trans.Except (runExceptT)
import qualified Data.Aeson as Aeson
import qualified Data.Aeson.Encoding as Encoding
import qualified Data.Aeson.Key as Key
import qualified Data.Aeson.KeyMap as KeyMap
import Data.Bits (shiftR, xor)
import qualified Data.ByteString.Lazy as LBS
import qualified Data.ByteString.Lazy.Char8 as LBS8
import Data.Either (rights)
import Data.Foldable (toList)
import qualified Data.List as List
import qualified Data.Map.Strict as Map
import Data.Maybe (fromMaybe, isJust, isNothing, mapMaybe)
import Data.Text (Text)
import qualified Data.Text as Text
import qualified Data.Text.IO as Text
import Data.Word (Word64)
import System.Directory (createDirectoryIfMissing, doesFileExist)
import System.Environment (lookupEnv)
import System.FilePath ((</>))
import System.IO.Temp (withSystemTempDirectory)
import Text.Read (readMaybe)

import Language.LSP.Protocol.Types (normalizedFilePathToUri)

import Backend.Api (FnArguments (..), FnLiteral (..))
import qualified Backend.DecisionQueryPlan as Service
import Backend.Jl4 (CompiledModule (..), precompileModule)
import L4.EvaluateLazy
  ( EvalDirectiveResult (..)
  , EvalDirectiveValue (..)
  , ReductionOutcome (..)
  , prettyEvalDirectiveResult
  , resolveEvalConfig
  )
import L4.EvaluateLazy.GraphVizOptions (defaultGraphVizOptions)
import L4.Syntax
import L4.TracePolicy (lspDefaultPolicy)
import L4.Viz.MissingCases (noMissingCases)
import qualified LSP.Core.Shake as Shake
import LSP.L4.Oneshot (oneshotL4ActionAndErrors)
import qualified LSP.L4.Rules as Rules
import qualified LSP.L4.Viz.VizExpr as V

import Test.Hspec

-- ----------------------------------------------------------------------------
-- Rules
-- ----------------------------------------------------------------------------

data E
  = Input Int             -- ^ one of the BOOLEAN inputs, @a@ to @e@
  | Const Bool
  | Words Int             -- ^ plain words of the text
  | Refusal Int           -- ^ @REFUSE "…"@
  | Named Int             -- ^ the name of a rule that always refuses
  | Imported              -- ^ the name of a rule of the prelude that always refuses
  | Call E E              -- ^ a call of a rule of two BOOLEAN inputs that cannot refuse
  | CallKind              -- ^ a call of a rule of the input @kind@ that cannot refuse
  | Local' Int             -- ^ the name of a WHERE definition
  | Not' E
  | And' [E]
  | Or' [E]
  | Implies' E E
  | If E E E
  | Branch' [(E, E)] E
  | Kind [(Int, E)] (Maybe E)  -- ^ CONSIDER over the input @kind@
  | Flag Int E E          -- ^ CONSIDER a BOOLEAN input: WHEN TRUE, WHEN FALSE
  deriving (Show, Eq)

data Rule = Rule
  { ruleName :: Text
  , inputs :: Int         -- ^ how many BOOLEAN inputs
  , hasKind :: Bool       -- ^ and the input @kind@, one of three
  , body :: E
  , locals :: [E]
  }

inputNames :: [Text]
inputNames = ["a", "b", "c", "d", "e"]

kinds :: [Text]
kinds = ["Red", "Green", "Blue"]

-- | What the reasons say; the named rules are @not modelled 0@ and so on.
reason, namedReason :: Int -> Text
reason i = "reason " <> Text.pack (show i)
namedReason i = "named reason " <> Text.pack (show i)

-- | What the prelude's @TBD@ refuses with.
importedReason :: Text
importedReason = "TBD: this rule has not been written yet"

-- | What the ladder says of a CONSIDER over @kind@ that has branches for these only.
missingReason :: [Int] -> Maybe Text
missingReason covered = case [k | (i, k) <- zip [0 ..] kinds, i `notElem` covered] of
  [] -> Nothing
  ks -> Just ("L4 has no answer for this case: " <> Text.intercalate " or " ks)

-- | Every sentence of that kind that the generator can come to.
missingReasons :: [Text]
missingReasons = mapMaybe missingReason [[0], [0, 1]]

-- | What the evaluator is read as saying where it stops for want of a branch: it names
-- the value, and not the CONSIDER.
stopped :: Text
stopped = "no branch"

render :: E -> Text
render = \case
  Input i -> inputNames !! i
  Const True -> "TRUE"
  Const False -> "FALSE"
  Words i -> "\"words " <> Text.pack (show i) <> "\""
  Refusal i -> "(REFUSE \"" <> reason i <> "\")"
  Named i -> "`not modelled " <> Text.pack (show i) <> "`"
  Imported -> "TBD"
  Call x y -> "(`one of the two` OF " <> render x <> ", " <> render y <> ")"
  CallKind -> "(`is a warm colour` OF kind)"
  Local' i -> localName i
  Not' x -> "(NOT " <> render x <> ")"
  And' xs -> group " AND " xs
  Or' xs -> group " OR " xs
  Implies' x y -> "(" <> render x <> " IMPLIES " <> render y <> ")"
  If c t e -> "(IF " <> render c <> " THEN " <> render t <> " ELSE " <> render e <> ")"
  Branch' rows o ->
    "(BRANCH "
      <> Text.unwords ["IF " <> render g <> " THEN " <> render x | (g, x) <- rows]
      <> " OTHERWISE " <> render o <> ")"
  Kind arms o -> consider "kind" [(kinds !! k, x) | (k, x) <- arms] o
  Flag i t f -> consider (inputNames !! i) [("TRUE", t), ("FALSE", f)] Nothing
 where
  group op xs = "(" <> Text.intercalate op (map render xs) <> ")"
  consider scrutinee arms o =
    "(CONSIDER " <> scrutinee <> " "
      <> Text.intercalate ", "
          ( ["WHEN " <> p <> " THEN " <> render x | (p, x) <- arms]
              <> ["OTHERWISE " <> render x | Just x <- [o]]
          )
      <> ")"

localName :: Int -> Text
localName i = "`local " <> Text.pack (show i) <> "`"

renderRule :: Rule -> Text
renderRule r =
  Text.unlines $
    [ "GIVEN " <> Text.intercalate "\n      " givens
    , "GIVETH A BOOLEAN"
    , "@export"
    , "DECIDE `" <> r.ruleName <> "` " <> Text.unwords (map fst (params r)) <> " IF " <> top r.body
    ]
      <> case r.locals of
        [] -> []
        ls -> ["  WHERE"] <> ["    " <> localName i <> " MEANS " <> render x | (i, x) <- zip [0 ..] ls]
 where
  givens = [n <> " IS A " <> t | (n, t) <- params r]
  -- Without the outer brackets, so that a top-level IMPLIES is one.
  top e = let t = render e in fromMaybe t (Text.stripPrefix "(" t >>= Text.stripSuffix ")")

params :: Rule -> [(Text, Text)]
params r = [(n, "BOOLEAN") | n <- take r.inputs inputNames] <> [("kind", "Kind") | r.hasKind]

preamble :: Text
preamble =
  Text.unlines $
    [ "IMPORT prelude", ""
    , "DECLARE Kind IS ONE OF " <> Text.intercalate ", " kinds, ""
    , "GIVEN p IS A BOOLEAN", "      q IS A BOOLEAN", "GIVETH A BOOLEAN"
    , "DECIDE `one of the two` p q IF (p AND NOT q) OR (q AND NOT p)", ""
    , "GIVEN k IS A Kind", "GIVETH A BOOLEAN"
    , "DECIDE `is a warm colour` k IF k EQUALS Red", ""
    ]
      <> concat
        [ ["GIVETH A BOOLEAN", "`not modelled " <> Text.pack (show i) <> "` MEANS REFUSE \"" <> namedReason i <> "\"", ""]
        | i <- [0, 1 :: Int]
        ]

-- ----------------------------------------------------------------------------
-- Answers
-- ----------------------------------------------------------------------------

data Answers = Answers { bools :: [Bool], kind :: Int }

answerSets :: Rule -> [Answers]
answerSets r =
  [Answers bs k | bs <- replicateM r.inputs [True, False], k <- if r.hasKind then [0 .. 2] else [0]]

written :: Rule -> Answers -> [Text]
written r a = map (\b -> if b then "TRUE" else "FALSE") a.bools <> [kinds !! a.kind | r.hasKind]

-- | A rule as L4 evaluates it: left to right, and a refusal is a throw.
model :: Rule -> Answers -> E -> Either Text Bool
model r a = go True
 where
  -- The flag is what plain words are worth here.
  go w = \case
    Input i -> Right (a.bools !! i)
    Const b -> Right b
    Words _ -> Right w
    Refusal i -> Left (reason i)
    Named i -> Left (namedReason i)
    Imported -> Left importedReason
    Call x y -> (/=) <$> go True x <*> go True y
    CallKind -> Right (a.kind == 0)
    Local' i -> go True (r.locals !! i)
    Not' x -> not <$> go True x
    And' xs -> foldr (\x rest -> go True x >>= \v -> if v then rest else Right False) (Right True) xs
    Or' xs -> foldr (\x rest -> go False x >>= \v -> if v then Right True else rest) (Right False) xs
    Implies' x y -> go True x >>= \v -> if v then go True y else Right True
    If c t e -> go True c >>= \v -> go True (if v then t else e)
    Branch' rows o -> foldr (\(g, x) rest -> go True g >>= \v -> if v then go True x else rest) (go True o) rows
    Kind arms o -> case lookup a.kind arms of
      Just x -> go True x
      Nothing -> maybe (Left (fromMaybe "" (missingReason (map fst arms)))) (go True) o
    Flag i t f -> go True (if a.bools !! i then t else f)

-- | What a leaf of the drawing is worth under the answers, by its label.
-- 'Nothing' for one that has no value: a refusal.
leafValue :: Rule -> Answers -> Text -> Maybe Bool
leafValue r a label =
  case lookup label known of
    Just v -> v
    -- A part of the rule drawn as one box, labelled with its own text.
    Nothing | x : _ <- [x | x <- parts =<< (r.body : r.locals), bare (render x) == bare label] ->
      either (const Nothing) Just (model r a x)
    Nothing -> error ("LadderTruthSpec: a leaf this test does not know: " <> Text.unpack label)
 where
  known =
    zip inputNames (map Just a.bools)
      <> [ (n <> op <> p, Just (v == (p == "TRUE")))
         | (n, v) <- zip inputNames a.bools, p <- ["TRUE", "FALSE"], op <- equals ]
      <> [("kind" <> op <> k, Just (a.kind == i)) | (i, k) <- zip [0 ..] kinds, op <- equals]
      <> [ (q n, either (const Nothing) Just (model r a (Local' i)))
         | i <- [0 .. length r.locals - 1], let n = localName i, q <- [id, Text.filter (/= '`')] ]
      <> [(q ("`not modelled " <> Text.pack (show i) <> "`"), Nothing) | i <- [0, 1 :: Int], q <- [id, Text.filter (/= '`')]]
      <> [("REFUSE \"" <> reason i <> "\"", Nothing) | i <- [0 .. 9]]
      <> [("TBD", Nothing)]
      <> [(m, Nothing) | m <- missingReasons]
  equals = [" EQUALS ", " = "]
  bare = Text.filter (`notElem` (" \n()`," :: String))

-- ----------------------------------------------------------------------------
-- The generator
-- ----------------------------------------------------------------------------

type Gen = State Word64

-- | splitmix64.
next :: Gen Word64
next = do
  s0 <- get
  let s = s0 + 0x9E3779B97F4A7C15
      z1 = (s `xor` (s `shiftR` 30)) * 0xBF58476D1CE4E5B9
      z2 = (z1 `xor` (z1 `shiftR` 27)) * 0x94D049BB133111EB
  put s
  pure (z2 `xor` (z2 `shiftR` 31))

below :: Int -> Gen Int
below n = (\w -> fromIntegral (w `mod` fromIntegral n)) <$> next

frequency :: [(Int, Gen a)] -> Gen a
frequency xs = below (sum (map fst xs)) >>= pick xs
 where
  pick ((n, g) : rest) i | i < n || null rest = g
                         | otherwise = pick rest (i - n)
  pick [] _ = error "frequency: empty"

genRule :: Text -> Gen Rule
genRule name = do
  hasKind <- (== 0) <$> below 4
  inputs <- if hasKind then (+ 1) <$> below 3 else (+ 1) <$> below 5
  -- A WHERE definition either always refuses or never does.
  nLocals <- frequency [(5, pure 0), (1, pure 1), (1, pure 2)]
  let ctx0 = Ctx inputs hasKind 0 False
  locals <- replicateM nLocals $
    frequency [(1, Refusal <$> below 10), (5, genE ctx0 2)]
  depth <- (+ 1) <$> below 3
  let ctx = Ctx inputs hasKind nLocals True
  body <- frequency [(4, genE ctx depth), (1, Implies' <$> genE ctx (depth - 1) <*> genE ctx (depth - 1))]
  -- A body that is one leaf is drawn as it is; one that is words alone is not a rule.
  pure Rule {ruleName = name, ..}

data Ctx = Ctx { nInputs :: Int, ctxKind :: Bool, nLocals :: Int, mayRefuse :: Bool }

genE :: Ctx -> Int -> Gen E
genE c depth
  | depth <= 0 = leaf
  | otherwise =
      frequency $
        [ (3, leaf)
        , (6, And' <$> items)
        , (6, Or' <$> items)
        , (2, Not' <$> frequency [(6, sub), (1, onlyWords)])
        , (1, Implies' <$> sub <*> sub)
        , (2, row >>= \(g, x) -> If g x <$> sub)
        , (1, Branch' <$> (below 2 >>= \n -> replicateM (n + 1) row) <*> sub)
        , (1, below c.nInputs >>= \i -> Flag i <$> sub <*> sub)
        , (2, Call <$> given <*> given)
        ]
          <> [(2, genKind) | c.ctxKind]
          <> [(3, genMissing) | c.ctxKind, c.mayRefuse]
          <> [(1, pure CallKind) | c.ctxKind]
 where
  sub = genE c (depth - 1)
  -- What a call is given: an input or its opposite, so that the call cannot refuse.
  given = (Input <$> below c.nInputs) >>= \i -> frequency [(4, pure i), (1, pure (Not' i))]
  -- See the module header: a row whose answer is the constant FALSE is not always
  -- drawn, its guard included, so a guard that may refuse gets another answer.
  row = do
    g <- sub
    x <- sub
    pure (g, if x == Const False && mentionsRefusal g then Input 0 else x)
  genKind = do
    n <- (+ 1) <$> below 3
    arms <- forM (take n [0 .. 2]) (\k -> (,) k <$> sub)
    o <- if n == 3 then pure Nothing else Just <$> sub
    pure (Kind arms o)
  -- One or two of the three kinds, and nothing for the rest.
  genMissing = do
    n <- (+ 1) <$> below 2
    arms <- forM (take n [0 .. 2]) (\k -> (,) k <$> sub)
    pure (Kind arms Nothing)
  -- Words may stand under a NOT only in a group: NOT takes a BOOLEAN.
  onlyWords = frequency [(1, pure And'), (1, pure Or')] <*> replicateM 2 (Words <$> below 10)
  -- Two to four parts, some of them words of the text, now and then all.
  items = do
    n <- (+ 2) <$> below 3
    allWords <- (== 0) <$> below 25
    replicateM n (frequency ([(2, Words <$> below 10)] <> [(7, sub) | not allWords]))
  leaf =
    frequency $
      [ (12, Input <$> below c.nInputs)
      , (1, Const . (== 0) <$> below 2)
      ]
        <> [(2, Refusal <$> below 10) | c.mayRefuse]
        <> [(1, Named <$> below 2) | c.mayRefuse]
        <> [(1, pure Imported) | c.mayRefuse]
        <> [(4, Local' <$> below c.nLocals) | c.nLocals > 0]

-- | An expression and everything inside it.
parts :: E -> [E]
parts e = e : concatMap parts case e of
  Not' x -> [x]
  And' xs -> xs
  Or' xs -> xs
  Implies' x y -> [x, y]
  If x y z -> [x, y, z]
  Branch' rows o -> o : concat [[g, x] | (g, x) <- rows]
  Kind arms o -> toList o <> map snd arms
  Flag _ x y -> [x, y]
  Call x y -> [x, y]
  _ -> []

mentionsRefusal :: E -> Bool
mentionsRefusal = any isRefusal . parts
 where
  isRefusal = \case
    Refusal _ -> True
    Named _ -> True
    Imported -> True
    Local' _ -> True  -- it may be one that always refuses
    Kind arms o -> isNothing o && length arms < length kinds
    _ -> False

genRules :: Int -> [Rule]
genRules n =
  evalState (forM [1 .. n] \i -> genRule ("rule " <> Text.pack (show i))) 20270101

-- ----------------------------------------------------------------------------
-- What L4 and the ladder say
-- ----------------------------------------------------------------------------

-- | One rule, drawn and evaluated.
data Drawn = Drawn
  { rule :: Rule
  , cache :: Service.CachedDecisionQuery
  , ladder :: V.FunDecl
  , atoms :: [(Text, Text)]
  -- ^ label and atomId of every leaf that is drawn, constants left out
  , said :: [(Answers, Either Text Bool)]
  -- ^ every set of answers, and what the evaluator says
  }

-- | The rules, in modules of fifty.
drawn :: [Rule] -> IO [Drawn]
drawn = drawnWith id

-- | The same, with the compiled module changed before it is drawn.
drawnWith :: (CompiledModule -> CompiledModule) -> [Rule] -> IO [Drawn]
drawnWith change rules = rights . concat <$> mapM one (chunks rules)
 where
  chunks [] = []
  chunks xs = let (a, b) = splitAt 50 xs in a : chunks b
  one rs = do
    let source = preamble <> Text.unlines (map renderRule rs)
        evals = Text.unlines
          [ "#EVAL `" <> r.ruleName <> "` " <> Text.unwords (written r a) | r <- rs, a <- answerSets r ]
    values <- evaluated (source <> evals)
    length values `shouldBe` sum (map (length . answerSets) rs)
    compiled <- precompileModule "ladder-truth.l4" source Map.empty (NormalName (head' rs).ruleName)
      >>= either (fail . ("does not compile: " <>) . Text.unpack) pure
    let decides = Map.fromList
          [ (rawNameToText (rawName (getActual n)), d)
          | d@(MkDecide _ _ (MkAppForm _ n _ _) _) <- foldTopLevelDecides (: []) compiled.compiledModule ]
    zipWithSplit rs values \r vs -> do
      decide <- maybe (fail "no such rule") pure (Map.lookup r.ruleName decides)
      built <- runExceptT (Service.buildDecisionQueryCacheFromCompiled 10000 r.ruleName (change compiled) {compiledDecide = decide} source)
      -- 'Left' for a rule past the service's limit on the size of a drawing.
      pure $ flip fmap built \cached ->
        let fn = cached.ladderInfo.funDecl
        in Drawn
          { rule = r, cache = cached, ladder = fn
          , atoms = List.nub (leavesOf fn.body)
          , said = [(a, which r a v) | (a, v) <- zip (answerSets r) vs] }
  -- Where the evaluator stopped for want of a branch, the sentence of the CONSIDER it
  -- stopped at, which is this test's own reading of the rule; that the evaluator did stop
  -- there and not elsewhere is what the evaluator says.
  which r a = \case
    Left s | s == stopped, Left m <- model r a r.body, m `elem` missingReasons -> Left m
    v -> v
  zipWithSplit [] _ _ = pure []
  zipWithSplit (r : rs) vs k = do
    let (mine, rest) = splitAt (length (answerSets r)) vs
    (:) <$> k r mine <*> zipWithSplit rs rest k
  head' = \case
    x : _ -> x
    [] -> error "no rules"

evaluated :: Text -> IO [Either Text Bool]
evaluated source =
  withSystemTempDirectory "ladder-truth" \dir -> do
    let path = dir </> "ladder-truth.l4"
    Text.writeFile path source
    evalConfig <- resolveEvalConfig Nothing (lspDefaultPolicy defaultGraphVizOptions)
    (errs, mRes) <- oneshotL4ActionAndErrors evalConfig path \nfp -> do
      _ <- Shake.addVirtualFileFromFS nfp
      Shake.use Rules.EvaluateLazy (normalizedFilePathToUri nfp)
    maybe (fail (Text.unpack (Text.unlines errs))) (mapM reading) mRes
 where
  reading res = case res.result of
    Reduction (ReducedRefused _) -> pure (Left (reasonIn (prettyEvalDirectiveResult res)))
    _ -> case Text.strip (prettyEvalDirectiveResult res) of
      "TRUE" -> pure (Right True)
      "FALSE" -> pure (Right False)
      other | "reached a CONSIDER that has no branch for it" `Text.isInfixOf` other -> pure (Left stopped)
      other -> fail ("neither TRUE, FALSE nor a refusal: " <> Text.unpack other)
  -- The reason is one of this module's own, so the one the text holds is it.
  reasonIn t =
    case [x | x <- importedReason : map namedReason [0, 1] <> map reason [0 .. 9], x `Text.isInfixOf` t] of
      x : _ -> x
      [] -> t

-- | The boxes that the plan can ask about. A call is one, its inputs are drawn beside it
-- and are not.
leavesOf :: V.IRExpr -> [(Text, Text)]
leavesOf = \case
  V.And _ xs -> concatMap leavesOf xs
  V.Or _ xs -> concatMap leavesOf xs
  V.Not _ x -> leavesOf x
  V.Implies _ p q _ -> leavesOf p <> leavesOf q
  V.UBoolVar _ nm _ _ atomId _ _ _ -> [(nm.label, atomId)]
  V.App _ nm _ atomId _ -> [(nm.label, atomId)]
  V.TrueE {} -> []
  V.FalseE {} -> []
  V.InertE {} -> []

-- ----------------------------------------------------------------------------
-- The plan
-- ----------------------------------------------------------------------------

-- | Where the plan and the evaluator disagree, in words.
planFaults :: Drawn -> [String]
planFaults d =
  [ "full answers: " <> explain given a (show outcome) (show (plan a))
  | (given, outcome) <- d.said
  , let a = knownUnder [given]
  , plan a /= outcomeOf outcome
  ]
    <> [ "partial answers: " <> explain given a (show (List.nub [o | (_, o) <- group])) (show said)
       | mask <- masks
       , group@((given, _) : _) <- groupsOf mask
       , let a = knownUnder (map fst group)
             said = plan a
       , not (all (agrees said . outcomeOf . snd) group)
       ]
 where
  -- what the plan settles: the value, and whether it surely refuses
  plan a =
    let r = Service.queryPlan d.rule.ruleName d.cache FnArguments
              { fnEvalBackend = Nothing
              , fnArguments = Map.fromList [(k, Just (FnLitBool v)) | (k, v) <- a]
              , presumption = Nothing }
    in (r.determined, isJust r.refusal)
  outcomeOf = either (const (Nothing, True)) (\b -> (Just b, False))
  agrees (Nothing, False) _ = True
  agrees s o = s == o
  -- every leaf that has one value under all of these answers
  knownUnder as =
    [ (atomId, v)
    | (label, atomId) <- d.atoms
    , Just v <- [same (map (\x -> leafValue d.rule x label) as)]
    ]
  same (x : xs) | all (== x) xs = x
  same _ = Nothing
  groupsOf mask =
    Map.elems (Map.fromListWith (flip (<>)) [(hidden mask a, [(a, o)]) | (a, o) <- d.said])
  hidden mask a = [b | (b, True) <- zip (map fromEnum a.bools <> [a.kind]) mask]
  -- none known, and each input alone unknown, and each alone known
  masks =
    let n = d.rule.inputs + 1
    in replicate n False : [[(i == j) == w | j <- [1 .. n]] | i <- [1 .. n], w <- [True, False]]
  explain given a l4 p =
    Text.unpack (renderRule d.rule) <> "  on " <> Text.unpack (Text.unwords (written d.rule given))
      <> " (leaves " <> show a <> ")\n  L4: " <> l4 <> "\n  plan: " <> p

-- ----------------------------------------------------------------------------
-- The fixture
-- ----------------------------------------------------------------------------

fixturePath :: FilePath
fixturePath = ".." </> "ts-shared" </> "ladder-core" </> "test" </> "fixtures" </> "ladder-truth.jsonl"

-- | One line: the rule, its ladder, the atomIds of its leaves, and per set of
-- answers the answers, the value of each leaf (@T@, @F@, or @-@ for one that has
-- none) and what L4 says (@T@, @F@, or the reason it refuses with).
fixtureLine :: Drawn -> LBS.ByteString
fixtureLine d =
  Encoding.encodingToLazyByteString $ Encoding.pairs $
    Encoding.pair "rule" (Aeson.toEncoding (renderRule d.rule))
      <> Encoding.pair "atoms" (Aeson.toEncoding (map snd d.atoms))
      <> Encoding.pair "cases" (Aeson.toEncoding
          [ [ Text.pack (concatMap flag a.bools <> [c | d.rule.hasKind, c <- show a.kind])
            , Text.pack (concatMap (maybe "-" flag . leafValue d.rule a . fst) d.atoms)
            , either id (Text.pack . flag) o ]
          | (a, o) <- d.said ])
      <> Encoding.pair "ladder" (Aeson.toEncoding (renumbered (Aeson.toJSON d.ladder)))
 where
  flag b = if b then "T" else "F"

-- | The drawing with its node ids and its uniques numbered from 0 in the order
-- they are met, so that a name added to the language moves none of them.
renumbered :: Aeson.Value -> Aeson.Value
renumbered v0 = fst (runState (go v0) (Map.empty, Map.empty))
 where
  go = \case
    Aeson.Object o -> Aeson.Object . KeyMap.fromList <$> mapM field (List.sortOn (Key.toText . fst) (KeyMap.toList o))
    Aeson.Array xs -> Aeson.Array <$> traverse go xs
    v -> pure v
  field (k, v) = (,) k <$> case (k, v) of
    ("unique", Aeson.Number n) -> Aeson.Number <$> state \(us, is) -> let (n', us') = number n us in (n', (us', is))
    ("id", Aeson.Number n) -> Aeson.Number <$> state \(us, is) -> let (n', is') = number n is in (n', (us, is'))
    _ -> go v
  number n m = case Map.lookup n m of
    Just n' -> (n', m)
    Nothing -> let n' = fromIntegral (Map.size m) in (n', Map.insert n n' m)

spec :: Spec
spec = describe "what the service's ladder says is what L4 says" do
  more <- runIO ((>>= readMaybe) <$> lookupEnv "JL4_LADDER_TRUTH_RULES")
  out <- runIO (lookupEnv "JL4_LADDER_TRUTH_OUT")
  let rules = genRules (fromMaybe 120 more)
  ds <- runIO (drawn rules)

  it "every rule is drawn" do
    length ds `shouldBe` length rules

  it "the rules are evaluated as this test reads them" do
    [ (Text.unpack (renderRule d.rule), written d.rule a, o)
      | d <- ds, (a, o) <- d.said, model d.rule a d.rule.body /= o ]
      `shouldBe` []

  it "the rules reach every answer: TRUE, FALSE and a refusal" do
    let outcomes = [o | d <- ds, (_, o) <- d.said]
    (any (== Right True) outcomes, any (== Right False) outcomes, any (either (const True) (const False)) outcomes)
      `shouldBe` (True, True, True)
    [m | m <- missingReasons, Left m `elem` outcomes] `shouldSatisfy` (not . null)

  -- The same rules, drawn without what the checker found.
  it "without the missing cases the query plan settles what L4 does not say" do
    bare <- drawnWith (\compiled -> compiled {compiledMissingCases = noMissingCases}) rules
    [() | d <- bare, _ <- take 1 (planFaults d)] `shouldSatisfy` (not . null)

  it "the query plan settles only what L4 says, and all of it on a full set of answers" do
    let faults = [f | d <- ds, f <- take 1 (planFaults d)]
    unless (null faults) $
      expectationFailure (show (length faults) <> " of " <> show (length ds) <> " rules:\n" <> unlines (take 3 faults))

  it "the fixture that the picture is tested on is the ladder of these rules" do
    let text = LBS8.unlines (map fixtureLine ds)
        path = fromMaybe fixturePath out
    there <- doesFileExist path
    committed <- if there && not (isJust out) then LBS.fromStrict . LBS.toStrict <$> LBS.readFile path else pure ""
    when (committed /= text) do
      createDirectoryIfMissing True (".." </> "ts-shared" </> "ladder-core" </> "test" </> "fixtures")
      LBS.writeFile (if isJust out then path else if there then path <> ".actual" else path) text
      unless (isJust out) $ expectationFailure
        (path <> if there then " differs; see the .actual file beside it" else " was missing and has been written")
