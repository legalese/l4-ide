{-# LANGUAGE PatternSynonyms #-}
-- | @l4 coverage FILE [--decision NAME]… [--all] [--json]@ — the buckets of
-- every decision of a file, with a witness for each one the evaluator can
-- realise and a proof for each one nothing can.
--
-- The verb, the flags, the exit statuses, the layout of the report, its
-- coverage line and the limits in its @--help@ footer were ruled by Meng on
-- 2026-11-12 (TALLYSTICK; CATALA-EXPORT-SPEC §8.4, "A standalone report"),
-- as they were printed in the example run he ruled on.
-- Two things came after that run and were ruled separately, later the same
-- day (CROSSWORD; the same section): the row for a bucket whose inputs give
-- different answers, and the line that names the inputs no condition reads,
-- with its paragraph in the footer and its @inputsNoConditionReads@ key in
-- the JSON.
--
-- A decision's cover points are the leaves of the conditions it branches on,
-- and a bucket is one combination of their truth values ("L4.Cli.Coverage",
-- which also backs @l4 export catala@'s witness gate, and does not need
-- Catala). Each bucket is one of three things, and the report says which:
--
-- [witnessed] some input realises it, found among a fixed set of candidates
--   (or, where none realises it, given by the solver) and confirmed by the
--   evaluator, which also gives the decision's answer there;
-- [proved impossible] no input realises it, which the solver (z3, @Z3_EXE@,
--   else beside this program, else @PATH@) proved;
-- [undecided] neither, with the reason: no solver, a timeout, a solver
--   answer of @unknown@, an input at which L4 raises an error that a rule can
--   cause (quoted, with the input).
--
-- A decision whose leaves cannot all be taken separately is covered at rung
-- level, the conditions as written, and the report says so and says why. A
-- decision that cannot be covered at all is named, with the reason.
--
-- Exit status, so that a script cannot read an incomplete run as complete: 0
-- when every decision is covered at leaf level and every bucket is witnessed
-- or proved impossible; 1 when the file does not type-check, an option names
-- no decision, Z3_MEMORY_MB is not a number of megabytes, or --eval-timeout or
-- --max-eval-memory-mb stopped the run, whatever else it found; 2 when some bucket is undecided; 3 when none is,
-- but some decision is covered only at rung level or not at all.
module L4.Cli.CoverageReport
  ( CoverageOptions (..)
  , coverageOptionsParser
  , coverageCmd
  , coverageBound
  ) where

import Base
import qualified Base.Text as Text
import qualified Data.Aeson as Aeson
import Data.Aeson ((.=))
import qualified Data.Aeson.Key as Key
import qualified Data.Aeson.Encode.Pretty as AesonPretty
import qualified Data.ByteString.Lazy.Char8 as BSL8
import qualified Data.Map.Strict as Map
import qualified Data.Set as Set
import Options.Applicative
import System.Exit (ExitCode (..), exitWith)

import qualified LSP.Core.Shake as Shake
import qualified LSP.L4.Rules as Rules
import Language.LSP.Protocol.Types (normalizedFilePathToUri)

import L4.Annotation (rangeOf)
import L4.Coverage.RungsOurs (considerRungs, rungsOf)
import L4.Parser.SrcSpan (SrcRange, prettySrcRange)
import L4.Print (extractConstructorFieldNames, prettyLayout, prettyLayoutNF)
import L4.Syntax
import qualified L4.TypeCheck as TC

import L4.Cli.Common
import L4.EvaluateLazy (EvalConfig)
import L4.Cli.CoverageEngine
import L4.Cli.ProveShared (Solver (..), inSafeMode, readTimeoutSeconds, z3IfAny)

----------------------------------------------------------------------------
-- The honest bound
----------------------------------------------------------------------------

-- | What a run does and does not establish; the @--help@ footer.
coverageBound :: String
coverageBound =
  unlines
    [ "WHAT THIS COVERS, AND WHAT IT DOES NOT"
    , ""
    -- The WHENs of a CONSIDER, and the sentences about the CONSIDERs that are
    -- not covered, at the end of the paragraph that begins "A call to another
    -- rule", came after the ruled run (smucclaw/l4-ide#1094): decided by
    -- Claude 2026-11-25, pending Meng's review.
    , "  The cover points of a decision are the separate yes-or-no conditions in"
    , "  the conditions it branches on (an UNLESS chain, a BRANCH or IF, the"
    , "  WHENs of a CONSIDER, or the body of a BOOLEAN decision): `a OR b' is"
    , "  two, a condition used twice is one. A bucket is one combination of"
    , "  their truth values; with n cover points there are 2^n buckets, and"
    , "  past 12 the decision is covered by its conditions as written instead."
    , ""
    -- The candidates and the solver's witnesses in the next paragraph, and the
    -- first sentence of the one after it, were corrected on 2026-11-25 to say
    -- what the search does, not what was ruled (CATALA-EXPORT-SPEC, "A
    -- standalone report"): decided by Claude 2026-11-25, pending Meng's review.
    , "  WITNESSED means an input realises the bucket and the evaluator agrees."
    , "  Each input is tried at a fixed set of candidates, the same for every"
    , "  input of its type: for a number, zero and each number in the"
    , "  conditions or in the rules they call, with one either side of it (so"
    , "  zero alone where there is none); both truth values; every constructor,"
    , "  over its fields' candidates, two levels deep. If some input's type has"
    , "  no value within two levels (a record nested three deep, say), there"
    , "  are no candidates at all, not even for a BOOLEAN. A bucket keeps the"
    , "  first 8 inputs that realise it, and only a bucket that no candidate"
    , "  realises takes its witness from the solver, whose row says so. PROVED"
    , "  IMPOSSIBLE is the solver's claim alone: nothing else checks it."
    , "  UNDECIDED is neither, with its reason, and is never counted as"
    , "  covered. The claims of PROVED IMPOSSIBLE, and the witnesses that the"
    , "  solver finds for a combination no candidate realises, do depend on"
    , "  which solver is installed."
    , ""
    , "  A DATE is a day, a month and a year, and the solver chooses only dates"
    , "  of the Gregorian calendar, in any year, as the evaluator reads one. A"
    , "  date input is tried at 29 February 2000 and 1 January of year 0, the"
    , "  dates the rule writes as DATE_FROM_DMY and the day either side of each,"
    , "  and a fixed list of dates about leap days, the ends of months and"
    , "  years, 1900 and 2000, and year 0 and the years before it (19 dates in"
    , "  all where the rule writes none). Read: the DATE sort, DATE_FROM_DMY,"
    , "  DATE_DAY, DATE_MONTH, DATE_YEAR, the order and equality of two dates,"
    , "  and day numbers: DATE_SERIAL, DATE_FROM_SERIAL, the library's Date, a"
    , "  date plus days and the days between two dates. A call of an operator"
    , "  is read back as the operator only where the call is of the built-in"
    , "  that the checker chose (the comparisons __GEQ__, __LEQ__,"
    , "  __LT__, __GT__ and __EQUALS__, the arithmetic __PLUS__,"
    , "  __MINUS__, __TIMES__, __DIVIDE__ and __MODULO__, the connectives"
    , "  __AND__, __OR__, __IMPLIES__ and __NOT__, and __CONS__),"
    , "  and not from its name alone: a definition of the same name, whether a"
    , "  rule of the file, a local one, a function value or a library's"
    , "  overload, is a different function, and a call of it stays a call. A"
    , "  call of a rule of the file or of a library is lowered by the rule's"
    , "  body (a file's own order of dates is read as that order, and not as"
    , "  the calendar's; one at TIME is refused by its type); the call is"
    , "  still one cover point, and the body gives it none of its own. A call"
    , "  of a local definition that takes parameters, or of a function value,"
    , "  is refused by name, whether or not the decision reads a date, unless"
    , "  the same condition is written out earlier in the decision, which"
    , "  makes the two one cover point; the decision is covered by its"
    , "  conditions as written, or not covered where those are refused too. A"
    , "  decision that reaches the clock, text read as a date, TIME or DATETIME"
    , "  is not covered, and the reason names it."
    , ""
    -- The next paragraph came after the example run that was ruled on, and
    -- was ruled separately (CROSSWORD).
    , "  An input that no condition reads is tried at the same values as the"
    , "  other inputs, so a bucket whose answer varies with such an input may"
    , "  show one answer; the report names those inputs. When the inputs that"
    , "  realise one bucket give different answers, the row says so and shows"
    , "  an input for each answer."
    , ""
    , "  A call to another rule is one cover point: its conditions are not"
    , "  cover points, though its numbers are among the candidates."
    , "  A condition inside the result of an arm, or a condition that raises at"
    , "  an input where an earlier condition of its rung already decides it,"
    , "  is not a cover point; the second keeps the decision at rung level."
    , "  The check is made only at the candidate inputs at which every rung"
    , "  has a value, so it misses an input that is not a candidate, and a"
    , "  guard in one rung at an input where another rung raises."
    -- The next sentences, on a condition that raises behind an earlier
    -- arm, came after the ruled run as well (CATALA-EXPORT-SPEC, "Refined for
    -- a raise behind an earlier arm"): decided by Claude 2026-11-25, pending
    -- Meng's review.
    , "  Where a condition raises at an input that an earlier arm decides, the"
    , "  report looks for another candidate that takes the same arm; if there"
    , "  is none, the decision is covered at rung level or not at all, and the"
    , "  reason names the input. It checks only the candidates it tried, and,"
    , "  unless --max-steps is none, a check that goes over it (even for a"
    , "  condition that L4 skips there), or that needs too many slow"
    , "  evaluations, leaves the decision at rung level or not covered; an"
    , "  input it did not try can still leave a bucket wrongly proved"
    , "  impossible."
    , "  A decision that is not BOOLEAN and whose body is a CONSIDER is covered"
    , "  only when each WHEN names a number, an option without fields, or"
    , "  EXACTLY a value, and any OTHERWISE comes last; any other is named as"
    , "  not covered. The solver cannot read text, lists, a MAYBE or any other"
    , "  type that takes a parameter, so a decision with an input of one of"
    , "  those, read or not, or a condition that works on one, such as a"
    , "  CONSIDER over text or with a WHEN NOTHING, is not covered. A decision"
    , "  that reads an ASSUME is not covered, since a witness cannot supply one."
    , ""
    , "  A candidate input is not tried where, evaluated on its own, it takes"
    , "  more than --max-steps steps (default 100000; none removes the limit),"
    , "  or holds a value that does so with the other inputs at their first"
    , "  values. Candidates are evaluated at most 16 at a time with that many"
    , "  steps for all of them together, and one by one, each with that many,"
    , "  where that is not enough. Three counts of evaluations that went over"
    , "  the bound each stop what they count, in one search of a decision (the"
    , "  leaf level and, where it is read, the rung level each have one): the"
    , "  look for values that go over it stops after 16, and the values it had"
    , "  not looked at are not tried; the trying of candidates and the replay"
    , "  of the solver's witnesses stop after 8 (the look for values and the"
    , "  answers are not counted in these, and nor is the replay of a witness"
    , "  that the solver gave again in a window); and the answers at witnesses"
    , "  stop being worked out after 40 (the answer at a witness given again is"
    , "  not counted again). What is left is not tried, or undecided,"
    , "  never proved impossible. A witness whose answer takes more than the"
    , "  bound, or is not worked out for that reason, is left out of its"
    , "  bucket, and a witnessed bucket's row says how many were. At leaf"
    , "  level, a decision in which a candidate is not tried and a condition"
    , "  after the first of a rung may raise (it is more than literals,"
    , "  inputs, AND, OR, NOT, comparisons, PLUS, MINUS, TIMES, and DIVIDED BY"
    , "  a numeric literal other than 0, so a call, a date comparison"
    , "  included, and MODULO may) is read at rung level. A combination that"
    , "  no tried candidate realises goes to the solver. A solver's witness"
    , "  that takes more than the bound to evaluate, or whose answer does, is"
    , "  asked for again once, with each number held in a window about zero"
    , "  (a number in a record, too), and the combination is undecided only"
    , "  where that witness goes over the bound too, the solver says unknown"
    , "  or runs out of time there, a count was spent before it was asked"
    , "  for, or no number has a window with a witness. The bound and the"
    , "  counts limit what goes over"
    , "  the bound, and not a run's total: --eval-timeout and"
    , "  --max-eval-memory-mb limit one evaluation."
    , ""
    , "  Exit status: 0 every decision covered at leaf level and every"
    , "  bucket witnessed or proved impossible; 1 the file does not"
    , "  type-check, an option names no decision, Z3_MEMORY_MB is not a"
    , "  number of megabytes, or --eval-timeout or --max-eval-memory-mb"
    , "  stopped the run, whatever else it found; 2 some bucket undecided;"
    , "  3 none undecided, but some decision"
    , "  covered only at rung level or not at all."
    ]

----------------------------------------------------------------------------
-- Options
----------------------------------------------------------------------------

data CoverageOptions = CoverageOptions
  { covFile      :: FilePath
  , covDecisions :: [Text]
  , covAll       :: Bool
  , covJson      :: Bool
  , covTimeout   :: Int
  , covFixedNow  :: FixedNowOpt
  , covLimits    :: EvalLimits
  }

coverageOptionsParser :: Parser CoverageOptions
coverageOptionsParser = CoverageOptions
  <$> strArgument (metavar "FILE" <> help "Path to the .l4 file")
  <*> many (strOption
        ( long "decision"
       <> metavar "NAME"
       <> help "Cover only this decision (repeat for several); the default is every DECIDE of the file that branches on a condition"
        ))
  <*> switch
        ( long "all"
       <> help "List every witness of every bucket, and every bucket proved impossible, not the first witness and the first few"
        )
  <*> switch (long "json" <> help "Write the report as JSON to standard output; the coverage line goes to standard error")
  <*> option (eitherReader readTimeoutSeconds)
        ( long "timeout"
       <> metavar "SECONDS"
       <> value 10
       <> showDefault
       <> help "Give the solver this long for each question (1 to 86400; a bucket can need several); past it the bucket is undecided"
        )
  <*> fixedNowParser
  <*> evalLimitsParserStepsDefault coverageStepBound
        (". Here a candidate input that goes over on its own is not tried, and the report counts it (candidates are tried at most 16 at a time with N"
         <> " for all of them, and a search of a decision stops after 8 evaluations that went over); a solver's witness that goes over is asked for"
         <> " again once, with its numbers held in a window about zero, and leaves its combination undecided only where that one goes over too, the"
         <> " solver says unknown or runs out of time, a count was spent before it was asked for, or no number has a window with a witness; and a"
         <> " witness whose answer goes over is left out of its bucket, which a witnessed bucket's row says")

-- | The most steps one candidate input may take to evaluate in @l4 coverage@, when @--max-steps@ does not say
-- (decided by Claude 2026-12-22, pending Meng's review: about 3 times the most that a decision of the corpus that is not a
-- runaway needed for one input, item 10 of the amendment "@l4 coverage@ reads day numbers" in VERIFICATION-BACKEND-LOWERING-SPEC).
-- A step count, and not a time or an amount of memory, so that a report does not depend on the load of the machine.
coverageStepBound :: Int
coverageStepBound = stepBoundDefault

-- | The step bound a run has: its @--max-steps@, or the default; 'Nothing' for @--max-steps none@.
stepBoundOf :: CoverageOptions -> Maybe Int
stepBoundOf opts = case opts.covLimits.limitSteps of
  Nothing -> Just coverageStepBound
  Just n -> n

-- | The limits a run evaluates under: the flags, and the step bound.
limitsOf :: CoverageOptions -> EvalLimits
limitsOf opts = lims { limitSteps = Just (stepBoundOf opts) }
 where
  lims = opts.covLimits

-- | What the report says of the candidate inputs that it did not try, where it says it: in the decision, in the
-- coverage line, and in the JSON, in these words (decided by Claude 2026-12-22, pending Meng's review). It gives each reason
-- that some candidate was left out for, and no other: that the candidate, or a value in it, took more than the bound; that
-- the search had already had 'stopBudget' evaluations that did, so it tried no more; that the look for values that did
-- had already found 'probeBudget', so it did not look at a value in the candidate. The counts are of the candidates left out
-- for the one and the other, and the rest are the first.
notTried :: Int -> Int -> Int -> Int -> Text
notTried bound n byBudget byProbe =
  count n "candidate input" <> " not tried, because " <> Text.intercalate ", or because " reasons
 where
  pron = if n == 1 then "it" else "them"
  reasons =
    [ "evaluating " <> pron <> ", or a value in " <> pron <> ", took more than " <> tshow bound <> " steps (--max-steps)"
    | n - byBudget - byProbe > 0 ]
    <> [ tshow stopBudget <> " evaluations of its search already had" | byBudget > 0 ]
    <> [ "the search for the values that go over the bound had already found " <> tshow probeBudget
         <> ", and did not look at a value in " <> pron | byProbe > 0 ]

-- | What the report says of the witnesses whose answer was not worked out: they went over the bound, or the answers that did had
-- spent their count. In the decision; the coverage line and the row say it shorter. It is of the witnesses of witnessed buckets
-- ('leftOutIn'); those of a combination that is undecided because none of its witnesses has an answer are said in its row.
leftOutNote :: Int -> Int -> Text
leftOutNote n bound =
  "Inputs left out of witnessed buckets: L4's answer at them was not worked out (it took more than " <> tshow bound
    <> " steps, or " <> tshow answerBudget <> " answers had already gone over that bound; --max-steps): " <> tshow n

-- | The witnesses of a witnessed bucket whose answer was not worked out; none for any other bucket.
leftOutIn :: BucketStatus ans -> Int
leftOutIn = \case
  Witnessed _ n -> n
  _ -> 0

-- | The witnesses that a decision left out of its witnessed buckets.
leftOutOf :: Cover Text -> Int
leftOutOf c = sum [ leftOutIn b.bkStatus | b <- c.cvBuckets ]

----------------------------------------------------------------------------
-- Entry point
----------------------------------------------------------------------------

-- | What one decision came to.
data Outcome
  = Covered (Cover Text)
  | NotCovered Text

data Entry = Entry
  { enName   :: Text
  , enRange  :: Maybe SrcRange
  , enParams :: [Text]
  , enUnread :: [Text]
    -- ^ the inputs no cover point mentions: no bucket depends on them, and a
    -- bucket keeps only its first inputs, so the answer can vary with them
    -- where the report shows one
  , enResult :: Outcome
  }

coverageCmd :: CoverageOptions -> IO ()
coverageCmd opts = do
  evalConfig <- withEvalLimits (limitsOf opts) . inSafeMode =<< makeEvalConfig opts.covFixedNow
  guardRunStop "l4 coverage" evalConfig (coverageWith opts evalConfig)

-- | 'coverageCmd' under the limits its flags set (ruled by Meng 2026-11-21, extending L2).
coverageWith :: CoverageOptions -> EvalConfig -> IO ()
coverageWith opts evalConfig = do
  (errs, diags, res) <- runOneshotWithDiagnostics evalConfig opts.covFile \nfp -> do
    let uri = normalizedFilePathToUri nfp
    _ <- Shake.addVirtualFileFromFS nfp
    mtc <- Rules.useEvaluableTypeCheck uri
    imports <- fromMaybe [] <$> Shake.use Rules.GetImports uri
    deps <- catMaybes <$> Shake.uses Rules.GetLazyEvaluationDependenciesFile (map (.moduleUri) imports)
    pure (mtc, mconcat (map fst deps))
  case res of
    (Nothing, _) -> do
      putDiagnostics errs
      exitWith (ExitFailure 1)
    (Just tc, importEnv) -> do
      refuseUnlessClosureChecks "l4 coverage" diags
      let all' = decideTargets tc
          wanted = opts.covDecisions
          unknown = [ n | n <- wanted, n `notElem` map fst all' ]
      unless (null unknown) $ do
        hPutStrLn stderr ("l4 coverage: no decision named " <> Text.unpack (Text.intercalate ", " unknown)
                          <> " in " <> opts.covFile)
        exitWith (ExitFailure 1)
      let chosen = [ t | t@(n, _) <- all', null wanted || n `elem` wanted ]
      msolver <- z3IfAny "l4 coverage"
      let fields = extractConstructorFieldNames tc.entityInfo
          ce = CoverEnv
            { ceEval = evalConfig, ceTc = tc, ceImportEnv = importEnv
            , ceSolver = msolver, ceSolverSecs = opts.covTimeout
            , ceAnswer = \nf -> Just (Text.strip (prettyLayoutNF fields nf))
            , ceFallbackOnUndecided = False
            , ceReadDates = True
            , ceStepBound = stepBoundOf opts
            , ceLostBound = stepBoundOf opts }
      entries <- for chosen \(name, mt) -> case mt of
        Left why -> pure (Entry name Nothing [] [] (NotCovered why))
        Right (rng, params, target) -> do
          r <- coverTarget ce target
          pure (Entry name rng params (either (const []) (unreadBy target) r) (either (NotCovered . (.ucWhy)) Covered r))
      let (silent, shown) = partitionEntries (null wanted) entries
          solverNote = fmap (.solverVersion) msolver
          line = coverageLine (stepBoundOf opts) solverNote (length silent) shown
          status = statusOf shown
      if opts.covJson
        then do
          BSL8.putStrLn (AesonPretty.encodePretty' jsonConfig (reportJson opts solverNote (length silent) shown line))
          Text.hPutStrLn stderr line
        else do
          Text.putStr (Text.unlines (renderReport opts shown))
          Text.putStrLn line
      exitWith status

-- | The inputs of a target that none of a cover's points mentions.
-- Naming them in the report is ruled (CROSSWORD; CATALA-EXPORT-SPEC §8.4).
unreadBy :: CoverTarget -> Cover Text -> [Text]
unreadBy t c =
  [ nameToText (getOriginal n) | (n, _) <- t.ctParams, not (Set.member (getUnique n) mentioned) ]
 where
  mentioned = Set.fromList [ getUnique r | p <- c.cvPoints, r <- toList p.cpExpr ]

-- | Without @--decision@, a decision with no condition to branch on is not
-- listed one by one (a file's arithmetic helpers would drown the report); it
-- is counted on the coverage line. A decision named by @--decision@ is always
-- listed, with its reason.
partitionEntries :: Bool -> [Entry] -> ([Entry], [Entry])
partitionEntries unfiltered es
  | unfiltered = ([ e | e <- es, isNoCondition e ], [ e | e <- es, not (isNoCondition e) ])
  | otherwise = ([], es)
 where
  isNoCondition e = case e.enResult of
    NotCovered why -> why == noConditionReason
    _ -> False

noConditionReason :: Text
noConditionReason = "it branches on no condition"

-- | Why a non-BOOLEAN decision whose body is a @CONSIDER@ is not covered,
-- given the first arm 'considerRungs' could not read as one condition. It
-- names the CONSIDER, so that it is never mistaken for a rule that branches
-- on nothing (smucclaw/l4-ide#1094). Its wording was decided by Claude on
-- 2026-11-25, pending Meng's review.
considerRefusal :: BranchLhs Resolved -> Text
considerRefusal lhs = case lhs of
  Otherwise _ -> "its body is a CONSIDER whose OTHERWISE is not its last arm, so the arms after it are never reached; " <> covered
  When _ pat -> "its body is a CONSIDER whose `WHEN " <> oneLine (prettyLayout pat) <> "` is not one yes-or-no condition; " <> covered
 where
  covered = "this report covers a CONSIDER only when each WHEN names a number, an option without fields, or EXACTLY a value, and any OTHERWISE comes last"
  oneLine = Text.unwords . Text.words

-- | Every top-level DECIDE of the module, by name, with what covering it needs
-- or why it cannot be covered.
decideTargets
  :: Rules.TypeCheckResult
  -> [(Text, Either Text (Maybe SrcRange, [Text], CoverTarget))]
decideTargets tc =
  [ (nameText fnRes, build d)
  | d@(MkDecide _ _ (MkAppForm _ fnRes _ _) _) <- foldTopLevelDecides (: []) tc.module' ]
 where
  mods = tc.module' : map (.module') (Rules.transitiveDependencies tc)
  nameText = nameToText . getOriginal
  assumeUniques = Set.fromList
    [ getUnique n | m <- mods, MkAssume _ _ (MkAppForm _ n _ _) _ _ <- _foldNodeType (: []) m :: [Assume Resolved] ]
  refsOf = Map.fromList
    [ (getUnique fn, Set.fromList (map getUnique (toList body)))
    | m <- mods, MkDecide _ _ (MkAppForm _ fn _ _) body <- foldTopLevelDecides (: []) m ]
  reaches seen [] = seen
  reaches seen (u : us)
    | Set.member u seen = reaches seen us
    | otherwise = reaches (Set.insert u seen) (Set.toList (Map.findWithDefault Set.empty u refsOf) <> us)
  readsAssume fn = not (Set.null (Set.intersection assumeUniques (reaches Set.empty [getUnique fn])))

  build d@(MkDecide _ (MkTypeSig _ (MkGivenSig _ givens) mGiveth) (MkAppForm _ fnRes appArgs _) body) =
    case rungsOf (isBoolean mGiveth) body of
      Nothing | not (isBoolean mGiveth), Just (Left lhs) <- considerRungs body -> Left (considerRefusal lhs)
              | wrapped body -> Left "its body is wrapped in WHERE or LET, which this report does not look inside unless the decision is BOOLEAN"
              | otherwise -> Left noConditionReason
      Just [] -> Left noConditionReason
      Just rungs
        | readsAssume fnRes -> Left "it reads an ASSUME, which a witness input cannot supply"
        | otherwise -> Right
            ( rangeOf d
            , [ nameToText (getOriginal n) | MkOptionallyTypedName _ n _ _ <- givens ]
            , CoverTarget
                { ctName = fnRes, ctDecide = d
                , ctParams = [ (n, ty) | MkOptionallyTypedName _ n ty _ <- givens ]
                , ctAppArgs = appArgs, ctRungs = rungs, ctReadsAssumes = False } )
  isBoolean = \case
    Just (MkGivethSig _ (TyApp _ r [])) -> getUnique r == TC.booleanUnique
    _ -> False
  wrapped = \case
    Where {} -> True
    LetIn {} -> True
    _ -> False

----------------------------------------------------------------------------
-- Status and the coverage line
----------------------------------------------------------------------------

statusOf :: [Entry] -> ExitCode
statusOf es
  | any undecided covers = ExitFailure 2
  | any coarse es = ExitFailure 3
  -- a run that covered nothing is not a complete one: the line says so, and
  -- so does the status
  | null covers = ExitFailure 3
  | otherwise = ExitSuccess
 where
  covers = [ c | Entry { enResult = Covered c } <- es ]
  undecided = hasUndecided
  coarse e = case e.enResult of
    NotCovered _ -> True
    Covered c -> c.cvLevel /= LeafLevel

-- | The coverage line, in the house style of @l4 explore@: what was covered,
-- and in capitals what was not.
coverageLine :: Maybe Int -> Maybe Text -> Int -> [Entry] -> Text
coverageLine bound solver silent es = "Coverage: " <> Text.intercalate "; " (filter (not . Text.null) (
  if null covers
    then [ "NOTHING COVERED" ] <> skipped <> unlisted
    else
      [ count (length covers) "decision" <> " covered (" <> count points "cover point" <> ", " <> count buckets "bucket" <> ")"
      , tshow witnessed <> " witnessed by " <> count witnesses "input" <> ", at most " <> tshow perCombination <> " per bucket"
      , tshow impossible <> " proved impossible" <> (if impossible > 0 then maybe " (no solver)" (\ v -> " by " <> solverName v <> ", whose claim it is alone") solver else "")
      , if undecided == 0 then "nothing undecided" else "UNDECIDED " <> tshow undecided
      , if notTriedTotal == 0 then "" else notTried (fromMaybe 0 bound) notTriedTotal byBudgetTotal byProbeTotal
      , if leftOutTotal == 0 then "" else count leftOutTotal "input" <> (if leftOutTotal == 1 then " left out of a witnessed bucket, its answer not worked out" else " left out of witnessed buckets, answers not worked out") <> " (--max-steps)"
      , case [ e | e@Entry { enResult = Covered c } <- es, c.cvLevel /= LeafLevel ] of
          [] -> "every decision at leaf level"
          rs -> "AT RUNG LEVEL: " <> Text.intercalate ", " [ "`" <> e.enName <> "`" | e <- rs ]
      ] <> skipped <> unlisted <>
      [ "a call to another rule is one cover point, and conditions inside an arm's result are not cover points" ])) <> "."
 where
  skipped = [ case [ e | e@Entry { enResult = NotCovered _ } <- es ] of
                [] -> "nothing skipped"
                ns -> "NOT COVERED: " <> Text.intercalate ", " [ "`" <> e.enName <> "`" | e <- ns ] ]
  unlisted = [ count silent "decision" <> " with no condition to branch on not listed" | silent > 0 ]
  covers = [ c | Entry { enResult = Covered c } <- es ]
  points = sum [ length c.cvPoints | c <- covers ]
  buckets = sum [ length c.cvBuckets | c <- covers ]
  statuses = [ b.bkStatus | c <- covers, b <- c.cvBuckets ]
  witnessed = length [ () | Witnessed _ _ <- statuses ]
  witnesses = sum [ length rs | Witnessed rs _ <- statuses ]
  notTriedTotal = sum [ c.cvDropped | c <- covers ]
  byBudgetTotal = sum [ c.cvByBudget | c <- covers ]
  byProbeTotal = sum [ c.cvByProbe | c <- covers ]
  leftOutTotal = sum (map leftOutIn statuses)
  impossible = length [ () | Impossible <- statuses ]
  undecided = length [ () | Undecided _ <- statuses ]
  -- "Z3 version 4.16.0 - 64 bit" is more than a reader needs
  solverName v = Text.strip (Text.replace " - 64 bit" "" v)

count :: Int -> Text -> Text
count n w = tshow n <> " " <> w <> (if n == 1 then "" else "s")

tshow :: Show a => a -> Text
tshow = Text.pack . show

----------------------------------------------------------------------------
-- The text report
----------------------------------------------------------------------------

renderReport :: CoverageOptions -> [Entry] -> [Text]
renderReport opts es =
  ["l4 coverage: " <> Text.pack opts.covFile] <> concatMap (("" :) . renderEntry opts) es <> [""]

renderEntry :: CoverageOptions -> Entry -> [Text]
renderEntry opts e = case e.enResult of
  NotCovered why ->
    ["Decision `" <> e.enName <> "`" <> at e.enRange, "  NOT COVERED: " <> why <> "."]
  Covered c ->
    [ "Decision `" <> e.enName <> "`" <> at e.enRange ]
    <> [ "  Inputs: " <> Text.intercalate ", " (map name' e.enParams) | not (null e.enParams) ]
    -- The words in brackets were corrected on 2026-11-25 from "tried at one
    -- value only", which holds only for a number where no condition mentions
    -- one, and reworded on 2026-12-23 as Meng ruled (card R1 of the Coverage Fix
    -- Rulings bench: take the recommendation).
    <> [ "  Inputs no condition reads (tried at the same values as the other inputs, so the answers below may vary with them): "
           <> Text.intercalate ", " e.enUnread
       | not (null e.enUnread) ]
    <> levelLine c
    <> [ "  " <> notTried (fromMaybe 0 (stepBoundOf opts)) c.cvDropped c.cvByBudget c.cvByProbe <> "." | c.cvDropped > 0 ]
    <> [ "  " <> leftOutNote (leftOutOf c) (fromMaybe 0 (stepBoundOf opts)) <> "." | leftOutOf c > 0 ]
    <> [ "  Cover points (" <> tshow (length c.cvPoints) <> "):" ]
    <> [ "    " <> pointId i <> "  " <> padTo textWidth p.cpText <> maybe "" (("  " <>) . prettySrcRange) p.cpRange
       | (i, p) <- zip [0 :: Int ..] c.cvPoints ]
    <> [ "" ]
    <> [ "  Buckets (" <> bucketSummary c <> "):" ]
    <> [ "    " <> Text.unwords (map (padTo 2 . pointId) [0 .. length c.cvPoints - 1]) <> "   status" ]
    <> concatMap (bucketLines opts e.enParams) (shownBuckets opts c)
    <> omitted opts c
 where
  textWidth = maximum (1 : [ Text.length p.cpText | Covered c' <- [e.enResult], p <- c'.cvPoints ])
  name' n = n
  at = maybe "" (\ r -> "  (" <> prettySrcRange r <> ")")
  levelLine c = case c.cvLevel of
    LeafLevel -> []
    RungLevel why ->
      [ "  AT RUNG LEVEL: the cover points below are the conditions as written, not the separate"
      , "  conditions inside them: " <> why <> "." ]

pointId :: Int -> Text
pointId i = "c" <> tshow i

padTo :: Int -> Text -> Text
padTo n t = t <> Text.replicate (n - Text.length t) " "

bucketSummary :: Cover Text -> Text
bucketSummary c =
  tshow (length c.cvBuckets) <> " combinations: " <> tshow w <> " witnessed, " <> tshow i <> " proved impossible, "
    <> (if u == 0 then "none undecided" else tshow u <> " UNDECIDED")
 where
  ss = [ b.bkStatus | b <- c.cvBuckets ]
  w = length [ () | Witnessed _ _ <- ss ]
  i = length [ () | Impossible <- ss ]
  u = length [ () | Undecided _ <- ss ]

-- | Impossible buckets are listed in full only with @--all@: a nine-band rate
-- table has 502 of them, and they are one claim, not 502.
impossibleShown :: Int
impossibleShown = 16

shownBuckets :: CoverageOptions -> Cover Text -> [Bucket Text]
shownBuckets opts c = [ b | b <- sorted, keep b ]
 where
  sorted = sortOn (.bkAssignment) c.cvBuckets
  impossibles = [ b.bkAssignment | b <- sorted, Impossible <- [b.bkStatus] ]
  kept = Set.fromList (take impossibleShown impossibles)
  keep b = case b.bkStatus of
    Impossible -> opts.covAll || Set.member b.bkAssignment kept
    _ -> True

omitted :: CoverageOptions -> Cover Text -> [Text]
omitted opts c
  | opts.covAll || n <= impossibleShown = []
  | otherwise =
      [ "    ... and " <> tshow (n - impossibleShown) <> " more proved impossible (--all lists them, --json carries them)" ]
 where
  n = length [ () | Bucket _ Impossible <- c.cvBuckets ]

bucketLines :: CoverageOptions -> [Text] -> Bucket Text -> [Text]
bucketLines opts params b = case b.bkStatus of
  Impossible ->
    [ row <> "   proved impossible: no input makes these conditions hold together" ]
  Undecided why ->
    [ row <> "   UNDECIDED: " <> why ]
  Witnessed rows left -> case distinct [ r.rowAnswer | r <- rows ] of
    [one] ->
      (row <> "   witnessed by " <> count (length rows) "input" <> "; L4 answers " <> one <> leftClause left)
        : [ "          " <> witnessText params r | r <- (if opts.covAll then rows else take 1 rows) ]
    answers ->
      -- the answer varies inside the bucket (it depends on more than the
      -- conditions decide), so it is not one value: say so, and show an input
      -- for each value (all of them with --all).
      (row <> "   witnessed by " <> count (length rows) "input" <> "; L4's answer DIFFERS across them: "
         <> count (length answers) "different value" <> " (" <> Text.intercalate ", " (take 3 answers)
         <> (if length answers > 3 then ", ..." else "") <> ")" <> leftClause left)
        : [ "          " <> witnessText params r
          | r <- if opts.covAll then rows else firstOfEach rows ]
 where
  row = "    " <> Text.unwords (map (padTo 2 . (\ x -> if x then "T" else "F")) b.bkAssignment)
  -- the witnesses of the bucket that the row does not show, because their answer was not worked out
  leftClause n
    | n == 0 = ""
    | otherwise = ", and " <> count n "more input" <> " whose answer was not worked out (--max-steps)"
  distinct = foldr (\ x acc -> x : filter (/= x) acc) []
  -- the first witness for each distinct answer, in order, at most three
  firstOfEach rs = take 3 [ r | (k, r) <- zip [0 :: Int ..] rs, r.rowAnswer `notElem` map (.rowAnswer) (take k rs) ]

witnessText :: [Text] -> Row Text -> Text
witnessText params r =
  Text.intercalate ", " [ n <> " = " <> v | (n, v) <- zip (params <> repeat "_") r.rowArgsText ]
    <> " gives " <> r.rowAnswer
    <> (if r.rowFromSolver then " (found by the solver: no candidate input realises this bucket)" else "")

----------------------------------------------------------------------------
-- JSON
----------------------------------------------------------------------------

jsonConfig :: AesonPretty.Config
jsonConfig = AesonPretty.defConfig { AesonPretty.confIndent = AesonPretty.Spaces 2, AesonPretty.confCompare = compare }

reportJson :: CoverageOptions -> Maybe Text -> Int -> [Entry] -> Text -> Aeson.Value
reportJson opts solver silent es line = Aeson.object
  ( [ "file" .= opts.covFile
    , "solver" .= solver
    , "decisions" .= map entryJson es
    , "withoutCondition" .= silent
    , "coverage" .= line
    ]
    -- only where there are some: a report of a run that dropped none is as it was
    <> [ "candidatesNotTried" .= total | total > 0 ]
    <> [ "stepLimit" .= stepBoundOf opts | total > 0 || leftOutAll > 0 ]
    <> [ "witnessesLeftOut" .= leftOutAll | leftOutAll > 0 ] )
 where
  total = sum [ c.cvDropped | Entry { enResult = Covered c } <- es ]
  leftOutAll = sum [ leftOutOf c | Entry { enResult = Covered c } <- es ]

entryJson :: Entry -> Aeson.Value
entryJson e = case e.enResult of
  NotCovered why -> Aeson.object
    [ "name" .= e.enName, "range" .= fmap prettySrcRange e.enRange, "covered" .= False, "why" .= why ]
  Covered c -> Aeson.object
    ( [ "name" .= e.enName
    , "range" .= fmap prettySrcRange e.enRange
    , "covered" .= True
    , "level" .= (case c.cvLevel of LeafLevel -> "leaf" :: Text; RungLevel _ -> "rung")
    , "levelReason" .= (case c.cvLevel of LeafLevel -> Nothing; RungLevel why -> Just why)
    , "inputs" .= e.enParams
    , "inputsNoConditionReads" .= e.enUnread
    , "coverPoints" .=
        [ Aeson.object [ "id" .= pointId i, "text" .= p.cpText, "atomId" .= p.cpAtomId, "range" .= fmap prettySrcRange p.cpRange ]
        | (i, p) <- zip [0 :: Int ..] c.cvPoints ]
    , "buckets" .= [ bucketJson e.enParams b | b <- sortOn (.bkAssignment) c.cvBuckets ]
    ]
    <> [ "candidatesNotTried" .= c.cvDropped | c.cvDropped > 0 ]
    <> [ "stopBudgetSpent" .= True | c.cvBudgetSpent ]
    <> [ "probeBudgetSpent" .= True | c.cvProbeSpent ]
    <> [ "witnessesLeftOut" .= leftOutOf c | leftOutOf c > 0 ]
    )

bucketJson :: [Text] -> Bucket Text -> Aeson.Value
bucketJson params b = Aeson.object (("assignment" .= b.bkAssignment) : case b.bkStatus of
  Impossible -> [ "status" .= ("proved impossible" :: Text) ]
  Undecided why -> [ "status" .= ("undecided" :: Text), "why" .= why ]
  Witnessed rows left ->
    [ "status" .= ("witnessed" :: Text)
    , "witnesses" .=
        [ Aeson.object
            [ "inputs" .= Aeson.object [ Key.fromText n .= v | (n, v) <- zip params r.rowArgsText ]
            , "answer" .= r.rowAnswer
            , "foundBySolver" .= r.rowFromSolver ]
        | r <- rows ]
    ] <> [ "witnessesLeftOut" .= left | left > 0 ])
