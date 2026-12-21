{-# LANGUAGE PatternSynonyms #-}
-- | @l4 prove FILE@ — decide, with an SMT solver, the @#ASSERT@s the evaluator
-- cannot (VERIFICATION-BACKEND-LOWERING-SPEC, Phase 1).
--
-- An @#ASSERT@ that reads a section @GIVEN@ is a statement about every value
-- of it, so evaluation, which needs a value, cannot decide it: it reports
-- "assertion could not be evaluated". This command lowers each such assertion
-- to SMT-LIB2 ("L4.Prove.Lower"), asks a solver whether its negation has a
-- solution, and reports one of three verdicts (R-V8):
--
-- [@proved@] the negation is unsatisfiable: the assertion holds for every
--   value of what it reads, within the fragment. A proof of an implication
--   whose premises no input satisfies is marked vacuous ('premisesOf').
-- [@refuted@] the solver found values at which it does not hold, and the
--   evaluator, run at those values, agrees (R-V5).
-- [@unknown@] with its reason: out of fragment, a timeout, or the solver's own
--   @unknown@.
--
-- and, outside the three, @ENCODING DEFECT@: the solver and the evaluator
-- disagree. That is a bug in this command, and it is reported as one rather
-- than resolved in either oracle's favour (R-V5): on @sat@, a model at which
-- the evaluator says the assertion holds; on @unsat@, a sample point at which
-- it does not.
--
-- The solver is a subprocess reading SMT-LIB2 text, never a library (R-V6):
-- @Z3_EXE@ if set, else the @z3@ in the folder that holds this program, else
-- @z3@ on @PATH@ ('locateSolver'). A missing solver is a named failure,
-- because the verdicts were the thing asked for.
--
-- Where z3 gives no answer (a timeout, a failure to start, or its own
-- @unknown@), cvc5 is given the same script, if it is installed: @CVC5_EXE@
-- if set, else @cvc5@ on @PATH@ (smucclaw/l4-ide#1098). A z3 that starts and
-- then prints nothing it can read, a crash among them, is an encoding defect
-- as before, and cvc5 is not asked. Its answers are checked by the evaluator
-- as z3's are; without it, the run is z3's alone. @--solver@ chooses the
-- solvers and their order.
module L4.Cli.Prove
  ( ProveOptions (..)
  , proveOptionsParser
  , proveCmd
  , proveBound
  , Solver (..)
  , findZ3
  , samplePointsUpTo
  , readTimeoutSeconds
  , inSafeMode
  ) where

import Base
import qualified Base.Text as Text
import Control.Exception (IOException, try)
import Crypto.Hash (Digest, SHA256, hash)
import Data.Aeson ((.=))
import qualified Data.Aeson as Aeson
import qualified Data.Aeson.Key as Key
import qualified Data.ByteString.Lazy.Char8 as BL
import qualified Data.IntSet as IntSet
import qualified Data.Map.Strict as Map
import Data.Ratio (denominator, numerator)
import qualified Data.Set as Set
import qualified Data.Text.Encoding as TextEnc
import Options.Applicative
import System.Directory (canonicalizePath, createDirectoryIfMissing, doesFileExist, findExecutablesInDirectories)
import System.Environment (getExecutablePath, lookupEnv)
import System.Exit (ExitCode (..), exitWith)
import System.FilePath (getSearchPath, takeBaseName, takeDirectory, (</>))
import System.Process (readProcessWithExitCode)
import System.Timeout (timeout)

import qualified LSP.Core.Shake as Shake
import qualified LSP.L4.Rules as Rules
import Language.LSP.Protocol.Types (normalizedFilePathToUri)

import L4.Annotation (emptyAnno, rangeOf)
import L4.Evaluate.ValueLazy (Environment, NF (..))
import L4.EvaluateLazy.Machine (pattern ValBool)
import L4.EvaluateLazy
  ( AssertionOutcome (..)
  , EvalConfig (..)
  , EvalDirectiveResult (..)
  , EvalDirectiveValue (..)
  , ReductionOutcome (..)
  , execEvalExprInContextOfModule
  , prettyAssertionOutcome
  )
import L4.EvaluateLazy.Exceptions (EvalException (..), InternalEvalException (..), UserEvalException (..), isLimitStop, prettyEvalException, prettyRefusal)
import L4.Export (AssumeRewrite (..), rewriteModuleAssumes)
import qualified L4.Safety as Safety
import L4.Parser.SrcSpan (SrcPos (..), SrcRange (..), prettySrcRange)
import L4.Print (prettyLayout)
import L4.Prove.Lower
import L4.Prove.Sample (combineValues)
import L4.Prove.Smt
import L4.Syntax
import qualified L4.TypeCheck as TC
import L4.TypeCheck.Environment (dateFromDMYUnique, falseUnique, impliesUnique, trueUnique)

import L4.Cli.Common

----------------------------------------------------------------------------
-- The honest bound
----------------------------------------------------------------------------

-- | What a run does and does not establish; the @--help@ footer.
proveBound :: String
proveBound =
  unlines
    [ "WHAT A VERDICT MEANS, AND WHAT IT DOES NOT"
    , ""
    , "  Only an #ASSERT the evaluator could not decide is sent to the solver:"
    , "  one that reads a section GIVEN (or an ASSUME) and therefore states"
    , "  something about every value of it. An #ASSERT the evaluator decided"
    , "  is listed with the evaluator's answer and is not proved again."
    , ""
    , "  `proved' is relative to the fragment: BOOLEAN, NUMBER (exact"
    , "  rationals), DATE (below), records and enumerations, MAYBE and types"
    , "  of your own that take parameters (below), IF / BRANCH / CONSIDER, the"
    , "  arithmetic and comparison operators, ROUND / FLOOR / CEILING (exact),"
    , "  and calls to other DECIDEs, which are unfolded. A point at which the"
    , "  assertion would RAISE (a division by zero, say) counts against it."
    , "  STRING, LIST, recursion, lambdas, transcendental functions and"
    , "  regulative rules are refused by name, as unknown."
    , ""
    , "  A DATE is a day, a month and a year of the Gregorian calendar, in ANY"
    , "  year (L4's dates have no first or last one, so none is assumed): every"
    , "  date the solver chooses is a real one, and DATE_FROM_DMY raises, which"
    , "  counts against the assertion, unless its three arguments are whole"
    , "  numbers that make a date. DATE_DAY, DATE_MONTH, DATE_YEAR, EQUALS and"
    , "  the comparisons of daydate.l4 (read by year, month and day) are"
    , "  lowered, and so are rules built from them, `add months` among them."
    , "  A day number is lowered too: DATE_SERIAL and DATE_FROM_SERIAL (which"
    , "  floors its number, as the evaluator's does), and so a difference of"
    , "  two dates, a date some days after another, `Day`, and `Date` and `YMD`"
    , "  of a day, a month and a year. `Date` is read in closed form, for every"
    , "  month, where it and every definition it reaches are five definitions"
    , "  of daydate.l4: each prints as they do (with a plain natural-language"
    , "  annotation in square brackets, one with no [, backtick, double quote"
    , "  or backslash in it, and the white space between words left out; a"
    , "  name or a string is compared exactly), and each name in it is one the"
    , "  definition defines itself, one of the five, or one of a short fixed"
    , "  list of built-in names, written as declared (a name that stands for a"
    , "  section GIVEN, an ASSUME or a field is not accepted, whatever the text"
    , "  reads). Any other `Date` is read as it is written, as a rule is:"
    , "  refused as recursion if it still reaches"
    , "  `Months since year start to days`, which calls itself once for each"
    , "  month, and read as written if it does not. l4 run"
    , "  stops at a recursion depth that a month of about 500,000 reaches in"
    , "  `Date`; that stop is not a counterexample here, and a claim false only"
    , "  at such a month is unknown. The clock (TODAY), text read as a date,"
    , "  the ledger's questions and the sorts TIME and DATETIME are refused by"
    , "  name, as unknown."
    , ""
    , "  A REFUSE the assertion reaches, of a sort the proof reads, in a rule of"
    , "  this file or of an imported one (the library's `YMD` has one, for a day,"
    , "  month and year that make no date), is a point at which the assertion is"
    , "  not decided: a point at which the evaluator refuses is not reported as a"
    , "  counterexample. A claim that holds only where no REFUSE is reached has"
    , "  to say so in its premises, or the answer is unknown, naming the point"
    , "  and the rule's own sentence (it can be refuted instead, where the"
    , "  solver's one counterexample is a point that refuses nothing). A REFUSE"
    , "  in a branch not taken, in a second operand of AND, OR or IMPLIES that is"
    , "  not evaluated, or in a local nothing uses, does not count; one in a"
    , "  field of a record that a rule returns or is given is the limit below. A"
    , "  REFUSE has no type of its own: it takes one from where it is used (the"
    , "  other arm of an IF, an operand, a parameter, a field and a declared type"
    , "  are examples), and where nothing there says it (an occurrence of a local"
    , "  that is a REFUSE and is compared there only with itself, or with"
    , "  NOTHING, whatever other occurrences say) it is refused by name; so is a"
    , "  CONSIDER with a NOTHING or JUST pattern whose subject has no type yet,"
    , "  the reason naming the pattern."
    , ""
    , "  A record, or a JUST, whose field or payload can raise or refuse (a"
    , "  division, a REFUSE) and that is returned from a rule, passed to one or"
    , "  held in a field of another record, is counted by the solver as undefined"
    , "  as a whole, where `l4 run' reads only what the claim reads. Where the"
    , "  claim reads another field of it, or only the head, and does not keep"
    , "  away from the point at which that part raises or refuses, the line is an"
    , "  ENCODING DEFECT (a known limit) where the evaluator says the claim holds"
    , "  there, refuted with a note where it finds the claim false there, and"
    , "  unknown where it refuses there; where the premises keep away from it,"
    , "  proved. It counts more points as undefined than L4 does, so it can cost"
    , "  a verdict, and does not by itself make a claim proved. Where an IF,"
    , "  BRANCH or CONSIDER has a REFUSE anywhere in one of its arms (the whole"
    , "  arm, or a field of the record it builds) or in a local an arm names, and"
    , "  its arms are otherwise built in place by one constructor, the record is"
    , "  read field by field."
    , ""
    , "  A MAYBE of a number, a BOOLEAN, a DATE, a choice, a record or another"
    , "  MAYBE can be an input, a field, a rule's answer or an argument: NOTHING"
    , "  and JUST x are read as the evaluator builds them, CONSIDER matches"
    , "  them, and EQUALS compares two as `l4 run' does. A MAYBE DATE the"
    , "  solver chooses holds a real date. A counterexample prints as L4,"
    , "  `m = JUST OF 2' or `m = NOTHING'. A JUST whose contents do not show"
    , "  their own type (JUST NOTHING, a JUST of a REFUSE) is refused by name"
    , "  wherever it stands, even beside a value that tells it, and so is a"
    , "  NOTHING whose type this command cannot tell from where it is used."
    , ""
    , "  A type of your own with parameters (DECLARE Pair a b HAS ...) is read at"
    , "  each instance the file uses, each instance a datatype of its own: a Pair"
    , "  of NUMBER, BOOLEAN and a Pair of BOOLEAN, NUMBER are two. A constructor"
    , "  is read at the instance its arguments give; one with no fields takes the"
    , "  instance its position says, or is refused by name where nothing does."
    , "  A rule defined for any type (GIVEN a IS A TYPE), the prelude's isJust"
    , "  and fromMaybe among them, is read at each type a call gives it, and"
    , "  refused by name where the arguments do not say. More than 128"
    , "  instances of types with parameters are refused by name."
    , ""
    , "  Every counterexample has been replayed through the evaluator, which"
    , "  agreed. Every proof has been spot-checked by the evaluator at up to"
    , "  64 sample points, which are not every value there is. Each input, and"
    , "  each field of a record, has a list of values: for a number, zero and a"
    , "  half, the smallest and the largest number the rule writes, the rest of"
    , "  them spread across their range, then other fractions and the whole"
    , "  numbers beside them; for a choice, its options in turn. One rule"
    , "  combines the lists. It takes every combination when there are at most"
    , "  64, and otherwise 64 points that give each input its first values (58"
    , "  with two or three inputs, 44 with four or five, 22 with six or seven)."
    , "  For up to seven inputs they also give two inputs with one list the"
    , "  same value and different values, and give every two inputs each pair"
    , "  of their first 3, 5 or 7 values; with eight or more inputs every input"
    , "  may take the same value at every point. A number or an option of a"
    , "  choice past an input's first values is not tried; the documentation"
    , "  says what is and is not promised. Where the values given to the"
    , "  evaluator come to a million parts it stops adding points, and the row"
    , "  says so and names any constructor that no point used."
    , "  Where the evaluator says something else (a counterexample that holds,"
    , "  a proof that fails at a point), the line is an ENCODING DEFECT: a bug"
    , "  in this command, or one of the limits in the documentation, and never"
    , "  a fact about the rules."
    , ""
    , "  An #ASSERT that is an implication at its outermost form, p IMPLIES q"
    , "  or IF p THEN q ELSE TRUE, holds at every point where p does not, so a"
    , "  sample point there checks nothing. Its proved line says at how many"
    , "  points p held. Where it held at none, the solvers are asked one more"
    , "  question, whether p can hold at all: if not, the line is marked"
    , "  `vacuous: no input satisfies the premises'; if so, or if no solver can"
    , "  say, it says `the spot check reached no point where the premises"
    , "  hold'. A solver's input at which they hold is replayed: the evaluator"
    , "  must agree that they hold there, and is then asked about the whole"
    , "  assertion there; a disagreement is an ENCODING DEFECT. Otherwise the"
    , "  verdict is proved, and the exit status is as for any proof. An"
    , "  #ASSERT the evaluator finds TRUE whose premises it finds FALSE is"
    , "  decided, and marked vacuous too. --emit-smt writes the question"
    , "  about the premises to a file of its own, ending -premises.smt2."
    , "  Only those two forms are read: not IF p THEN TRUE ELSE q, not"
    , "  NOT p OR q, and not an implication deeper inside the assertion or"
    , "  inside a rule it calls."
    , ""
    , "  --json prints one JSON object a line, one for each #ASSERT, in place"
    , "  of the report: the position, the verdict (proved, vacuous, refuted,"
    , "  unknown, encoding defect, decided), the solver that answered, the"
    , "  counterexample as a list of inputs with each number an exact"
    , "  fraction, the reason, the spot check's counts and the SHA-256 of the"
    , "  script sent. The exit status is the same. An #ASSERT REFUSED has no"
    , "  record. The documentation gives the schema."
    , ""
    , "  Not attempted: the well-definedness obligations that no #ASSERT"
    , "  asks for (every division, every CONSIDER), the #ASSERTs of imported"
    , "  files, and #ASSERT REFUSED. Decisions in other modules are unfolded"
    , "  but were not covered by the safety check, which reads only this file;"
    , "  the `not attempted:' line names them."
    , ""
    , "  A backstop stops an assertion whose question, written out in full, would"
    , "  be enormous: it is unknown, \"too large to send to a solver\". What"
    , "  reaches it is a CONSIDER whose subject is itself a CONSIDER, eight deep"
    , "  (six do not): each arm reads its subject again, and a subject written"
    , "  inline is written out each time. A chain of WHERE or LET names, nested"
    , "  ROUNDs, nested calls and the comparison of two deeply nested records are"
    , "  written down once or in one step, and did not reach it in the cases"
    , "  measured (a chain of 30 names, each the one before used twice, among"
    , "  them). A record nested so deep that its smallest value has more than"
    , "  half a million parts leaves the evaluator nothing it can check a proof"
    , "  against: that is unknown too."
    , ""
    , "  z3 is given 2048 MB of memory. A z3 that crashes, is killed, stops with"
    , "  a status other than 0 and 1, prints nothing or runs out of memory has"
    , "  given no answer, whatever it printed first: the assertion is unknown,"
    , "  with the reason in the row, unless the second solver (below) answers."
    , "  cvc5's exit statuses have not been measured, so its output is read"
    , "  whatever its status, and it has given no answer when it prints"
    , "  nothing, prints what cannot be read, says unknown, or runs out of"
    , "  memory. The question that used up z3's memory is the one given to"
    , "  cvc5, whose memory is not limited."
    , ""
    , "  Two solvers. z3 (Z3_EXE, else the z3 in the folder that holds l4,"
    , "  links followed, else z3 on PATH) is asked first. Where it"
    , "  gives no answer (a timeout, a crash, running out of memory, or its own"
    , "  unknown), cvc5 (CVC5_EXE, else"
    , "  cvc5 on PATH) is given the same script and the same --timeout, if it"
    , "  is installed, and the row says which solver answered. Its answers are"
    , "  checked by the evaluator as z3's are, and output from it that cannot"
    , "  be read counts as no answer. Without cvc5, a last line counts any"
    , "  obligations z3 gave no answer to, which were not retried. A CVC5_EXE"
    , "  set to a file that does not exist stops the run, as a Z3_EXE does,"
    , "  even if z3 would have answered everything. --solver chooses the"
    , "  solvers and their order; a solver it names must be found. An"
    , "  obligation no solver answers takes up to --timeout per solver asked,"
    , "  and as long as a solver takes to stop when it is told to."
    , ""
    , "  Exit status: 0 nothing refuted, unknown or in defect (every obligation"
    , "  proved, and every #ASSERT the evaluator decided came out TRUE or was a"
    , "  REFUSE, the rule's own answer, on which `l4 run' also exits 0); 1 the"
    , "  file, an option, z3 or a solver --solver names could not be used, or"
    , "  Z3_EXE or CVC5_EXE names a file that does not exist, or an evaluation"
    , "  went past --eval-timeout or --max-eval-memory-mb (the run stops there,"
    , "  after the report, in which every obligation the solver answered is"
    , "  unknown, those before the stop included, because the evaluator's check"
    , "  of a solver's answer runs after every evaluation; one whose question"
    , "  the solver rejected is still an encoding defect, and the status is 1"
    , "  even then); 2 an obligation refuted, or an #ASSERT the evaluator"
    , "  itself found FALSE or that raised; 3 an obligation unknown and none of"
    , "  those; 4 an encoding defect, when no evaluation went past a limit."
    ]

----------------------------------------------------------------------------
-- Options
----------------------------------------------------------------------------

data ProveOptions = ProveOptions
  { proveFile     :: FilePath
  , proveTimeout  :: Int
  , proveEmitSmt  :: Maybe FilePath
  , proveSolvers  :: [SolverKind]
    -- ^ as given to @--solver@, in order; empty for the default
  , proveJson     :: Bool
    -- ^ one JSON record per @#ASSERT@ instead of the report
  , proveFixedNow :: FixedNowOpt
  , proveLimits   :: EvalLimits
  }

proveOptionsParser :: Parser ProveOptions
proveOptionsParser = ProveOptions
  <$> strArgument (metavar "FILE" <> help "Path to the .l4 file")
  <*> option (eitherReader readTimeoutSeconds)
        ( long "timeout"
       <> metavar "SECONDS"
       <> value 10
       <> showDefault
       <> help "Give each solver this long per obligation (1 to 86400); past it that solver has no answer, and the verdict is unknown (timeout) if no solver had one"
        )
  <*> optional
        ( strOption
            ( long "emit-smt"
           <> metavar "DIR"
           <> help "Write each obligation's SMT-LIB2 script to DIR and stop, without running a solver"
            )
        )
  <*> many
        ( option (eitherReader readSolverKind)
            ( long "solver"
           <> metavar "NAME"
           <> help "Ask this solver, z3 or cvc5; give two to ask both in that order, the second only where the first gave no answer (default: z3, then cvc5 if it is installed)"
            )
        )
  <*> switch
        ( long "json"
       <> help "Print one JSON object a line, one for each #ASSERT, instead of the report; the exit status is the same (the schema is in the documentation)"
        )
  <*> fixedNowParser
  <*> evalLimitsParser

----------------------------------------------------------------------------
-- The solver (R-V6): text in, text out, behind one record
----------------------------------------------------------------------------

data Solver = Solver
  { solverName    :: Text
    -- ^ @z3@ or @cvc5@, as the report names it
  , solverVersion :: Text
  , solverRun     :: Int -> Text -> IO (Either Text Text)
    -- ^ seconds, script; 'Left' names a timeout or a crash
  }

-- | The solvers @l4 prove@ can ask (smucclaw/l4-ide#1098).
data SolverKind = Z3 | Cvc5
  deriving stock (Eq, Show)

kindName :: SolverKind -> Text
kindName = \case
  Z3 -> "z3"
  Cvc5 -> "cvc5"

-- | The variable that names a solver's executable.
kindEnv :: SolverKind -> Text
kindEnv = \case
  Z3 -> "Z3_EXE"
  Cvc5 -> "CVC5_EXE"

-- | How each solver is told to read SMT-LIB2 on standard input. cvc5 1.4.2
-- reads it so, and answers as it does given the script as a file (measured
-- 2026-11-25 on every script of the l4 prove fixtures). @--dag-thresh=0@
-- makes cvc5 print each model value in full: by default it abbreviates a
-- part that occurs twice with @let@, which 'liftModelValue' does not read,
-- so a counterexample whose two fields hold equal records was unknown. On
-- the 26 scripts of the l4 prove fixtures, the flag changes that one model
-- and no other byte of output (measured 2026-11-25).
kindArgs :: SolverKind -> [String]
kindArgs = \case
  Z3 -> ["-smt2", "-in", "-memory:" <> show z3MemoryMB]
  Cvc5 -> ["--lang=smt2", "--dag-thresh=0"]

-- | The memory z3 may use, in megabytes: a question large enough to need more
-- is unknown, "the solver ran out of memory". z3 stops itself at the limit,
-- prints @(error "out of memory")@ and exits with status 101 (measured on
-- z3 4.16.0: with `-memory:8` on a three-line script, and with `-memory:2048`
-- on the question that took z3 past 4 GB in under seven seconds, where it
-- stopped after 2.9 s at a footprint of 2,041 MB).
-- cvc5 is given no limit: no flag for one is known here (decided by Claude
-- 2026-12-04, pending Meng's review: the number, and answering unknown).
z3MemoryMB :: Int
z3MemoryMB = 2048

-- | z3 at its memory limit prints @(error "out of memory")@, on standard error
-- (and the row reads it there); on standard output is read too. cvc5, when it
-- cannot allocate, dies of @std::bad_alloc@ (status 134, on standard error);
-- that is read as running out of memory too.
outOfMemory :: Text -> Bool
outOfMemory t = Text.isInfixOf "(error \"out of memory\")" t || Text.isInfixOf "std::bad_alloc" t

memoryText :: SolverKind -> Text
memoryText Z3 = "the solver ran out of memory (limit " <> tshow z3MemoryMB <> " MB)"
memoryText Cvc5 = "the solver ran out of memory (l4 prove gives it no limit)"

-- | What to say of a solver that has given no answer, though it ran: it
-- crashed, was killed, stopped at a limit it enforces on itself, or printed
-- nothing. @out@ is what it printed on standard output, @err@ on standard error.
describeExit :: ExitCode -> String -> String -> Text
describeExit code err out =
  "the solver " <> what <> printed <> (if Text.null why then "" else ": " <> why)
 where
  what = case code of
    ExitFailure n | n < 0 -> "was killed by signal " <> tshow (negate n)
                  | otherwise -> "exited with status " <> tshow n
    ExitSuccess -> "exited normally"
  printed | Text.null (Text.strip (Text.pack out)) = " and printed nothing"
          | otherwise = " after printing part of an answer"
  why = Text.take 200 (oneLine (Text.pack err))

-- | Did the solver stop on a signal, or with a status that is neither 0 nor 1?
-- z3 exits 1 after the @(error ...)@ it prints beside an @unsat@ (the script's
-- closing get-value has no model to read, measured on z3 4.16.0), so 0 and 1
-- are statuses of a solver that answered; 101 is its out-of-memory status, and
-- 134 and 139 are an abort and a segmentation fault.
stoppedAbnormally :: ExitCode -> Bool
stoppedAbnormally = \case
  ExitSuccess -> False
  ExitFailure n -> n < 0 || n >= 2

readSolverKind :: String -> Either String SolverKind
readSolverKind = \case
  "z3" -> Right Z3
  "cvc5" -> Right Cvc5
  other -> Left ("unknown solver " <> other <> ": the solvers are z3 and cvc5")

-- | Where a solver is: its variable first (a path that does not exist is a
-- hard failure, 'Left'), then, for z3, the one shipped beside this program,
-- then its name on @PATH@ ('Right' 'Nothing' when it is in neither place).
-- The middle step is #978's (main), carried by the sync of 2026-12-19.
locateSolver :: SolverKind -> IO (Either Text (Maybe FilePath))
locateSolver k = do
  configured <- lookupEnv (Text.unpack (kindEnv k))
  case configured of
    Just p | not (null p) -> do
      ok <- doesFileExist p
      pure (if ok then Right (Just p) else Left (kindEnv k <> " is set to " <> Text.pack p <> ", which does not exist"))
    _ -> do
      let name = Text.unpack (kindName k)
      shipped <- case k of
        Z3 -> besideProgram name
        Cvc5 -> pure Nothing
      Right <$> maybe (onPath name) (pure . Just) shipped

-- | The executable of this name in the folder that holds this program, with
-- links followed: the VS Code extension ships the z3 that l4-ide pins
-- (@etc/z3.pin@) beside @l4@ and @jl4-lsp@, so that the l4 a link on @PATH@
-- points to finds it too. That folder is the installer's, not the user's,
-- unlike the current directory.
besideProgram :: String -> IO (Maybe FilePath)
besideProgram name =
  try (getExecutablePath >>= canonicalizePath) >>= \case
    Left (_ :: IOException) -> pure Nothing
    Right exe -> listToMaybe <$> findExecutablesInDirectories [takeDirectory exe] name

-- | The first executable of this name in a directory on @PATH@, and nowhere
-- else (with @.exe@ added on Windows). Not 'System.Directory.findExecutable':
-- on Windows that also looks in the current folder, so a @z3.exe@ left in a
-- folder of rules would be run by whoever runs @l4 prove@ there (from main's
-- #938).
onPath :: String -> IO (Maybe FilePath)
onPath name = do
  dirs <- getSearchPath
  listToMaybe <$> findExecutablesInDirectories dirs name

-- | @--timeout@: a whole number of seconds from 1 to 86400. 0 timed every
-- obligation out at once, and a negative number meant no limit (from main's
-- #938, for @l4 prove@ and @l4 coverage@).
readTimeoutSeconds :: String -> Either String Int
readTimeoutSeconds s = case reads s of
  [(n, "")] | n >= 1 && n <= 86400 -> Right n
  _ -> Left ("timeout must be a whole number of seconds between 1 and 86400, not " <> s)

-- | The evaluator of @l4 prove@, @l4 verify@ and @l4 coverage@ makes no
-- @FETCH@ or @POST@ request: a replayed counterexample or a sample point is
-- not a run of the rule (from main's #938).
inSafeMode :: EvalConfig -> EvalConfig
inSafeMode cfg = cfg { safeMode = True }

-- | Ask the solver at this path for its version, and wrap it.
openSolver :: SolverKind -> FilePath -> IO (Either Text Solver)
openSolver k exe = do
  r <- try (readProcessWithExitCode exe ["--version"] "")
  case r of
    Left (e :: IOException) -> pure (Left ("could not run " <> Text.pack exe <> ": " <> Text.pack (show e)))
    Right (_, out, _) -> pure $ Right Solver
      { solverName = kindName k
      , solverVersion = Text.strip (Text.pack (takeWhile (/= '\n') out))
      , solverRun = \secs script -> do
          -- the time limit is the driver's, not a solver option: the script
          -- stays portable (R-V6), and killing the process is solver-agnostic
          res <- timeout (secs * 1000000) (try (readProcessWithExitCode exe (kindArgs k) (Text.unpack script)))
          pure case res of
            Nothing -> Left ("timeout after " <> Text.pack (show secs) <> "s")
            Just (Left (e :: IOException)) -> Left ("the solver failed: " <> Text.pack (show e))
            Just (Right (code, out', err'))
              -- How z3 stopped is read before what it printed, since a solver
              -- that died has not answered, whatever it got as far as printing:
              -- `sat` and then a crash is not a `sat`, `unsat` and then a crash
              -- is not an `unsat`, and part of a model is no model.
              -- (Decided by Claude 2026-12-04, pending Meng's review: for z3, a
              -- crash, a status other than 0 and 1, and an exit with status 0
              -- that prints nothing are each no answer, and the next solver is
              -- asked.)
              -- This is z3's rule, measured on z3 4.16.0 (it exits 1 after
              -- `unsat`). cvc5's exit statuses are UNMEASURED here, so cvc5 is
              -- read as it was before the rule: a failure status with nothing
              -- printed is no answer, and what is printed is read as it is,
              -- whatever the status (what cannot be read, or says unknown, or
              -- is nothing at status 0, is no answer by 'readReply'). If a real
              -- cvc5 exits with some other status after `unsat`, that is how it
              -- would be answered.
              | outOfMemory (Text.pack err') || outOfMemory (Text.pack out') -> Left (memoryText k)
              | k == Z3, stoppedAbnormally code -> Left (describeExit code err' out')
              | Text.null (Text.strip (Text.pack out')), k == Z3 || code /= ExitSuccess -> Left (describeExit code err' out')
              | otherwise -> Right (Text.pack out')
      }

-- | @Z3_EXE@ first (a path that does not exist is a hard failure), then the
-- z3 beside this program ('besideProgram'), then @z3@ on @PATH@.
findZ3 :: IO (Either Text Solver)
findZ3 = locateSolver Z3 >>= \case
  Left why -> pure (Left why)
  Right Nothing -> pure (Left "no SMT solver found: set Z3_EXE or put z3 on PATH")
  Right (Just exe) -> openSolver Z3 exe

-- | The solvers a run asks, in order: the first about every obligation, the
-- second only about those the first gave no answer to.
data Chain = Chain
  { chFirst  :: Solver
  , chSecond :: Maybe Second
  }

data Second = Second
  { scGet  :: IO (Either Text Solver)
    -- ^ the solver, found the first time it is needed; 'Left' says why it
    -- cannot be asked, in the words of the report's last line
  , scPeek :: IO (Maybe (Either Text Solver))
    -- ^ what 'scGet' found, without looking
  }

-- | The solvers for @--solver@'s list. Each named solver must be found. With
-- no @--solver@, z3 must be found and cvc5 is optional: it is looked for only
-- once an obligation needs it, so a run z3 answers starts no cvc5, but a
-- @CVC5_EXE@ that names nothing is a hard failure at once, as @Z3_EXE@'s is
-- (decided by Claude 2026-11-25, pending Meng's review).
resolveChain :: [SolverKind] -> IO (Either Text Chain)
resolveChain = \case
  [] -> do
    mz3 <- findZ3
    mcvc5 <- locateSolver Cvc5
    case (mz3, mcvc5) of
      (Left why, _) -> pure (Left why)
      (_, Left why) -> pure (Left why)
      (Right z3, Right mexe) -> do
        ref <- newIORef Nothing
        let find' = case mexe of
              Nothing -> pure (Left ("none found (set " <> kindEnv Cvc5 <> " or put cvc5 on PATH)"))
              Just exe -> first (\why -> "none (" <> why <> ")") <$> openSolver Cvc5 exe
            get' = readIORef ref >>= \case
              Just found -> pure found
              Nothing -> do
                found <- find'
                writeIORef ref (Just found)
                pure found
        pure (Right (Chain z3 (Just (Second get' (readIORef ref)))))
  kinds -> do
    found <- traverse named kinds
    pure case sequence found of
      Left why -> Left why
      Right (s : more) -> Right (Chain s (case more of
        (s2 : _) -> Just (Second (pure (Right s2)) (pure (Just (Right s2))))
        [] -> Nothing))
      Right [] -> Left "no solver was named"
 where
  named k = locateSolver k >>= \case
    Left why -> pure (Left why)
    Right Nothing -> pure (Left ("--solver " <> kindName k <> " was asked for, but no " <> kindName k
                                 <> " was found: set " <> kindEnv k <> " or put " <> kindName k <> " on PATH"))
    Right (Just exe) -> openSolver k exe

-- | A solver named twice in @--solver@'s list.
twiceNamed :: [SolverKind] -> Maybe SolverKind
twiceNamed ks = listToMaybe [ k | (k, n) <- [ (k, length (filter (== k) ks)) | k <- nub ks ], n > 1 ]

----------------------------------------------------------------------------
-- Results
----------------------------------------------------------------------------

data Verdict
  = Proved Proof
  | Refuted [(Text, Text)] [(FreeVar, Expr Resolved)] Text
    -- ^ the counterexample as printed, its values, and what the evaluator said there
  | Unknown Text
  | Defect Text
  | Decided Bool Bool Text
    -- ^ not an obligation: the evaluator's own answer; whether that answer
    -- fails the file (FALSE, or a raise); and whether it holds only because
    -- its premises ('premisesOf') evaluate to FALSE

-- | A proof, and what the evaluator's spot check of it found.
data Proof = Proof
  { pfPoints   :: Int
    -- ^ sample points the evaluator agreed at
  , pfSkipped  :: [Text]
    -- ^ the constructors no sample value could use because every value built
    -- with one is too large
  , pfStopped  :: Maybe [Text]
    -- ^ where the check stopped adding points because the values given to the
    -- evaluator came to 'sampleBudget' parts, the constructors that no point used
  , pfPremises :: Premises
  }

-- | What the spot check says about the premises of an assertion that has them
-- ('premisesOf'). A sample point at which the premises do not hold checks
-- nothing, since the assertion is TRUE there whatever its conclusion says, so
-- a proof whose check met no point where they hold must not read as checked.
data Premises
  = NoPremises
    -- ^ the assertion is not of a form 'premisesOf' reads
  | PremisesMet Int
    -- ^ the sample points at which they hold: at least one
  | PremisesUnmet (Maybe Text) Reach
    -- ^ none: the SHA-256 of the question then asked of a solver, whether
    -- they hold anywhere ('Nothing' if it could not be written), and its answer

-- | Whether the premises of an assertion hold anywhere, as a solver answered.
data Reach
  = Unreachable Text
    -- ^ nowhere, said this solver: the proof is vacuous
  | Reachable Text [(FreeVar, Expr Resolved)] PointCheck
    -- ^ somewhere, said this solver, but at no sample point; the solver's
    -- point, where the evaluator agrees that the premises hold (with the first
    -- sample value of each input the premises do not read), and what the
    -- evaluator said of the assertion there
  | ReachUnsettled Text
    -- ^ no solver said, and why

-- | What the evaluator said of the assertion at the point where a solver
-- found the premises hold.
data PointCheck
  = PointAgreed
    -- ^ TRUE: the claim was checked at one point where the premises hold
  | PointUnchecked Text
    -- ^ it was not asked, or stopped at a limit, and why

data Row = Row
  { rowRange  :: Maybe SrcRange
  , rowText   :: Text
  , rowResult :: Verdict
  , rowAsked  :: Maybe Asked
    -- ^ 'Nothing' for an #ASSERT no solver was asked about
  , rowScript :: Maybe Text
    -- ^ the SHA-256 of the script of an obligation, as @--emit-smt@ writes it
  }

-- | The solvers an obligation reached, in the order asked: those that gave no
-- answer, with why, and then the one that answered, if one did, with what it
-- said (@sat@ or @unsat@).
data Asked = Asked
  { askedNoAnswer :: [(Text, Text)]
  , askedBy       :: Maybe (Text, Text)
  }

----------------------------------------------------------------------------
-- Entry point
----------------------------------------------------------------------------

proveCmd :: ProveOptions -> IO ()
proveCmd opts = do
  evalConfig <- withEvalLimits opts.proveLimits . inSafeMode =<< makeEvalConfig opts.proveFixedNow
  guardRunStop "l4 prove" evalConfig (proveWith opts evalConfig)

-- | 'proveCmd' under the limits its flags set (ruled by Meng 2026-11-21, extending L2).
proveWith :: ProveOptions -> EvalConfig -> IO ()
proveWith opts evalConfig = do
  for_ (twiceNamed opts.proveSolvers) \k -> do
    Text.hPutStrLn stderr ("l4 prove: --solver " <> kindName k <> " is given twice")
    exitWith (ExitFailure 1)
  (errs, diags, res) <- runOneshotWithDiagnostics evalConfig opts.proveFile \nfp -> do
    let uri = normalizedFilePathToUri nfp
    _ <- Shake.addVirtualFileFromFS nfp
    mtc <- Rules.useEvaluableTypeCheck uri
    meval <- Shake.use Rules.EvaluateLazy uri
    imports <- fromMaybe [] <$> Shake.use Rules.GetImports uri
    deps <- catMaybes <$> Shake.uses Rules.GetLazyEvaluationDependenciesFile (map (.moduleUri) imports)
    pure (mtc, meval, mconcat (map fst deps))
  -- The evaluator's own diagnostics include "assertion could not be evaluated"
  -- for every obligation, which is the question this command answers, so they
  -- are shown only when the file could not be checked at all.
  case res of
    (Nothing, _, _) -> putDiagnostics errs
    _ -> pure ()
  case res of
    (Just tc, Just evals, importEnv) -> do
      refuseUnlessClosureChecks "l4 prove" diags
      let mods = tc.module' : map (.module') (Rules.transitiveDependencies tc)
          env = mkProveEnv mods (tc.entityInfo <> foldMap (.entityInfo) (Rules.transitiveDependencies tc))
          directives = _foldNodeType (: []) tc.module' :: [Directive Resolved]
          asserts = [ (rangeOf ann, e) | Assert ann e <- directives ]
          refusedCount = length [ () | AssertRefused {} <- directives ]
          decideNames = Map.fromList
            [ (getUnique r, nameToText (getOriginal r))
            | m <- mods, MkDecide _ _ (MkAppForm _ r _ _) _ <- foldTopLevelDecides (: []) m ]
          outcomes = Map.fromList [ (r, d.result) | d <- evals, Just r <- [d.range] ]
          safety = safetyIssues tc
          ownDecides = Set.fromList [ getUnique r | MkDecide _ _ (MkAppForm _ r _ _) _ <- foldTopLevelDecides (: []) tc.module' ]
          MkModule _ entryUri _ = tc.module'
          -- the calls of DATE_FROM_DMY in this file, by where they are: the safety
          -- analysis's L6 names one by its range (see 'classify')
          -- (a walk down every expression: the fold finds those a declaration holds
          -- and not those inside them, and a call is as often inside a condition as a body)
          dateCalls = Set.fromList
            [ rg | top <- _foldNodeType (: []) tc.module' :: [Expr Resolved]
                 , e@(App _ c _) <- Safety.universeExpr top
                 , getUnique c == dateFromDMYUnique, Just rg <- [rangeOf e] ]
          lowered = [ (r, e, classify entryUri env outcomes safety dateCalls r e) | (r, e) <- asserts ]
      case opts.proveEmitSmt of
        Just dir -> do
          let cannotWrite (e :: IOException) = do
                Text.hPutStrLn stderr ("l4 prove: cannot write the scripts to " <> Text.pack dir <> ": "
                                       <> oneLine (Text.pack (show e)))
                exitWith (ExitFailure 1)
          either cannotWrite pure =<< try (createDirectoryIfMissing True dir)
          -- Named by line AND column, since `;` puts two #ASSERTs on one line.
          -- A name this run has already written is a hard failure: a script
          -- silently overwritten is a question a second solver never sees.
          -- An obligation whose assertion has premises ('premisesOf') also
          -- gets the question whether they can hold, which a run asks only
          -- when no sample point meets them, under a name of its own.
          let named r suffix = dir </> (takeBaseName opts.proveFile <> "-" <> posOf r <> suffix <> ".smt2")
              obligationTargets = [ (named r "", scriptText r ob) | (r, _, Right ob) <- lowered ]
              premisesTargets =
                [ (named r "-premises", premisesScript r gob)
                | (r, e, Right _) <- lowered, Just g <- [premisesOf e], Right gob <- [lowerSatisfiable env g] ]
              targets = obligationTargets <> premisesTargets
              clashes = [ f | (f, n) <- Map.toList (Map.fromListWith (+) [ (f, 1 :: Int) | (f, _) <- targets ]), n > 1 ]
          unless (null clashes) $ do
            Text.hPutStrLn stderr ("l4 prove: two obligations would be written to the same file, so neither was written: "
                                   <> Text.intercalate ", " (map Text.pack clashes))
            exitWith (ExitFailure 1)
          written <- for targets \(f, script) -> do
            either cannotWrite pure =<< try (Text.writeFile f script)
            pure f
          for_ written \f -> Text.putStrLn ("wrote " <> Text.pack f)
          Text.putStrLn $
            tshow (length obligationTargets) <> " obligation script(s)"
              <> (if null premisesTargets then "" else " and " <> tshow (length premisesTargets) <> " premises script(s)")
              <> " written; no solver was run"
        Nothing -> do
          needSolver <- pure (any (\(_, _, c) -> isRight' c) lowered)
          mchain <- if needSolver then resolveChain opts.proveSolvers else pure (Left "")
          case mchain of
            Left why | needSolver -> do
              Text.hPutStrLn stderr ("l4 prove: " <> why)
              exitWith (ExitFailure 1)
            _ -> pure ()
          rows <- for lowered \(r, e, c) -> do
            -- the question about the premises is written only if it is asked
            let premises = (\g -> (g, lowerSatisfiable env g)) <$> premisesOf e
            (v, asked) <- case c of
              -- An assertion the evaluator found TRUE whose premises it finds
              -- FALSE holds vacuously, and says so.
              Left v@(Decided False False what)
                | Just (Assertion Holds) <- r >>= (`Map.lookup` outcomes)
                , Just g <- premisesOf e -> do
                    pg <- evalExprIn evalConfig tc importEnv g []
                    pure case pg of
                      EvFalse -> (Decided False True (what <> ", vacuously: its premises are FALSE"), Nothing)
                      _ -> (v, Nothing)
              Left v -> pure (v, Nothing)
              Right ob -> case mchain of
                Right chain -> fmap Just <$> solve opts evalConfig tc importEnv chain r e ob premises
                Left _ -> pure (Unknown "no solver", Nothing)
            pure (Row r (oneLine (prettyLayout e)) v asked (either (const Nothing) (Just . sha256 . scriptText r) c))
          let crossModule =
                nubOrd [ u | (_, _, Right ob) <- lowered, u <- Set.toList ob.obReached, not (Set.member u ownDecides) ]
              crossNames = [ Map.findWithDefault "?" u decideNames | u <- crossModule ]
          if opts.proveJson
            then for_ rows \row -> BL.putStrLn (Aeson.encode (rowJson opts.proveFile (fieldNamesOf mods) (givenAtOf mods) row))
            else do
              solverLines <- either (const (pure [])) (solverFooter rows) mchain
              Text.putStr (render opts rows refusedCount crossNames solverLines)
          exitWith (exitFor rows)
    _ -> exitWith (ExitFailure 1)
 where
  isRight' = \case Right _ -> True; Left _ -> False
  posOf = maybe "0-0" (\rg -> show rg.start.line <> "-" <> show rg.start.column)

-- | Is this @#ASSERT@ an obligation, and if so, its lowering.
classify
  :: NormalizedUri -> ProveEnv -> Map SrcRange EvalDirectiveValue -> Map Unique [Safety.SafetyIssue]
  -> Set SrcRange -> Maybe SrcRange -> Expr Resolved -> Either Verdict Obligation
classify entryUri env outcomes safety dateCalls mr e = case outcome of
  Just (Assertion Holds) -> Left (Decided False False "by evaluation: assertion satisfied")
  Just (Assertion Fails) -> Left (Decided True False "by evaluation: assertion failed")
  Just (Assertion a@(FailsBecause _)) -> Left (Decided True False ("by evaluation: " <> oneLine (prettyAssertionOutcome a)))
  -- a refusal is a designed outcome, exit 0, as under `l4 run`
  Just (Assertion (Refused r)) -> Left (Decided False False ("by evaluation: refused: " <> oneLine (Text.unlines (prettyRefusal r))))
  -- An error that is not "waiting for an input" is the evaluator's answer
  -- whatever the assertion reads (R-V3: every other way of being stuck stays
  -- Errored), so it is not re-proved.
  -- A limit is not the evaluator's answer: it stopped before it had one
  -- (decided by Claude 2026-11-21, pending Meng's review: L2 extension, choice 2).
  Just (Assertion (Errored exc))
    | isLimitStop exc ->
        Left (Unknown ("the evaluator stopped at a limit before it could decide it: "
                       <> oneLine (Text.unlines (prettyEvalException exc))))
  Just (Assertion (Errored exc)) ->
    Left (Decided True False ("not an obligation: the evaluator reports an error: "
                   <> oneLine (Text.unlines (prettyEvalException exc))))
  Just (Assertion _)
    | null reads' -> Left (Unknown "the evaluator could not decide it, and it reads no section GIVEN")
    | otherwise -> lowerChecked
  Just (Reduction _) -> Left (Unknown "the evaluator reported this #ASSERT as an #EVAL")
  Nothing -> Left (Unknown "the evaluator reported no result for this #ASSERT")
 where
  outcome = mr >>= \r -> Map.lookup r outcomes
  reads' = assumesReadBy env e
  lowerChecked = case lowerObligation env e of
    Left why -> Left (Unknown why)
    Right ob -> case (duplicateDeclarations ob.obCommands, refusalsIn ob <> importedBinders ob) of
      -- a duplicate binder is shadowed silently by the solver, so it is a
      -- defect in this command whatever the solver would answer
      (ds@(_ : _), _) -> Left (Defect ("the emitted script declares " <> Text.intercalate ", " ds <> " twice"))
      (_, why : _) -> Left (Unknown why)
      ([], []) -> Right ob
  -- The replay rebinds the entry module's ASSUMEs only, so a binder another
  -- module declares could not be given its model value: refuse it here
  -- rather than report the replay's failure as an encoding defect.
  importedBinders ob =
    [ "out of fragment: `" <> fv.fvName <> "` is a section GIVEN of an imported module"
    | fv <- ob.obFree, fv.fvUnique.moduleUri /= entryUri ]
  -- R-V4: analyzeSafety's clauses are side conditions where the lowering
  -- already encodes them as definedness (division, MODULO, a CONSIDER with no
  -- matching branch, and the TOTAL a caller inherits from one, and a REFUSE,
  -- which is a point where the question is not decided, and so is reported, from
  -- the replay, as unknown: 'EvRefused'), and named refusals otherwise. L6, a
  -- date or time built from a value that may not make
  -- one, is such a side condition for DATE_FROM_DMY, whose lowering is defined
  -- only where the call makes a date (the same clause for the TIME and DATETIME
  -- constructors, which the lowering refuses, stays a refusal): the issue is
  -- told by the range of the call, which is the range of a DATE_FROM_DMY of
  -- this file ('dateCalls'). Without this, no rule of this file that builds a
  -- date from a number could be proved at all.
  refusalsIn ob =
    [ "out of fragment: " <> plainIssue i
    | u <- Set.toList ob.obReached
    , i <- Map.findWithDefault [] u safety
    , i.safClause `notElem` ["L1", "L3", "L4", "TOTAL", "REFUSE"]
    , not (i.safClause == "L6" && maybe False (`Set.member` dateCalls) i.safRange)
    ]

-- | What the safety analysis found, in the words of a rule author. The analysis
-- names its clauses by code and its details by the evaluator's exceptions
-- (`L12`, `BlackholeForced`), which mean nothing to a reader of a report; the
-- analysis is shared and keeps those words, so the translation is made here.
-- A clause not listed already reads plainly (an I/O operation, a ledger read or
-- write, a REFUSE with its author's own sentence). The analysis is also used to
-- export a decision table, and some of its details name that export (L9, the
-- clock's) or an evaluator exception (L9, L11): those are put in words here too.
-- The test of every clause that this command can print is in
-- tests-cli/CliTest/Prove.hs ("says each clause it can refuse a rule by").
plainIssue :: Safety.SafetyIssue -> Text
plainIssue i = case i.safClause of
  "L5" -> "a square root, logarithm or inverse sine or cosine, which has no answer for some inputs"
  "L6" -> "a date or time built from a value that may not make one"
  "L7" -> "an equality between values that hold a function, which L4 cannot compare"
  "L8" -> "a conversion to text of a value that has no text form"
  "L12" -> "the local definitions of a WHERE or LET refer to each other in a circle, so none of them can be worked out"
  "TERMINATES" -> "a rule that calls itself, or another rule that calls it back, and cannot be shown to stop"
  "L9" -> "a question about the ledger over a period of time (EVER BETWEEN, ALWAYS BETWEEN, WHEN LAST, WHEN NEXT, VALUE AT), which can fail at run time"
  "L11" -> "a field read from a choice whose options do not all have that field, which fails for the options that lack it"
  "DETERMINISTIC" -> "reads the clock or the time zone, so its answer can differ from one day to the next"
  "PURE" | "UserError" `Text.isInfixOf` i.safDetail -> "a JSON decoding, which fails on text that is not valid JSON"
  _ -> i.safDetail

-- | 'Safety.analyzeSafety' over this module, with the checker's own
-- exhaustiveness warnings, extracted as @l4 export dmn@ extracts them.
safetyIssues :: Rules.TypeCheckResult -> Map Unique [Safety.SafetyIssue]
safetyIssues tc =
  Safety.analyzeSafety
    Safety.MkSafetyInput
      { Safety.siMissingRanges =
          [ r | e@(TC.MkCheckErrorWithContext (TC.CheckWarning (TC.PatternMatchesMissing _ _)) _) <- tc.infos
              , Just r <- [rangeOf e] ]
      , Safety.siClauseMatrixRanges =
          [ r | e@(TC.MkCheckErrorWithContext (TC.CheckWarning (TC.PatternClausesMissing {})) _) <- tc.infos
              , Just r <- [rangeOf e] ]
      , Safety.siNonexhaustive = Safety.nonexhaustiveDecides decides
      , Safety.siEnumFields = Map.empty
      , Safety.siComponentTypes = Map.empty
      , Safety.siSubst = tc.substitution
      , Safety.siUri = uri
      }
    (Safety.buildCallGraph decides (_foldNodeType (: []) tc.module') [])
    decides
 where
  decides = foldTopLevelDecides (: []) tc.module'
  MkModule _ uri _ = tc.module'

----------------------------------------------------------------------------
-- Solving, and the two-oracle check (R-V5)
----------------------------------------------------------------------------

scriptText :: Maybe SrcRange -> Obligation -> Text
scriptText mr ob =
  "; l4 prove: the negation of the #ASSERT at " <> maybe "?" prettySrcRange mr <> "\n"
    <> renderScript ob.obCommands

-- | The question whether the premises of the @#ASSERT@ here hold anywhere.
premisesScript :: Maybe SrcRange -> Obligation -> Text
premisesScript mr ob =
  "; l4 prove: whether the premises of the #ASSERT at " <> maybe "?" prettySrcRange mr <> " can hold\n"
    <> renderScript ob.obCommands

-- | The SHA-256 of a script's UTF-8 text, in lower-case hexadecimal.
sha256 :: Text -> Text
sha256 t = Text.pack (show (hash (TextEnc.encodeUtf8 t) :: Digest SHA256))

-- | The premises of an assertion that is an implication at its outermost
-- form: @p IMPLIES q@, or @IF p THEN q ELSE TRUE@. Nothing deeper is read: an
-- implication under an AND, or in the body of a rule the assertion calls, has
-- premises this does not see, and its proof's spot check reads as any other.
-- (Decided by Claude 2026-12-14, pending Meng's review: the outermost form
-- only, as the narrowest rule that covers the case reported.)
premisesOf :: Expr Resolved -> Maybe (Expr Resolved)
premisesOf = \case
  Implies _ p _ -> Just p
  App _ r [p, _] | getUnique r == impliesUnique -> Just p
  IfThenElse _ p _ els | isTrue els -> Just p
  _ -> Nothing
 where
  isTrue = \case
    App _ r [] -> getUnique r == trueUnique
    _ -> False

-- | What a solver's output says about an obligation.
data Reply
  = NoAnswer Text      -- ^ a timeout, a failure to start, @unknown@, and so on
  | Unreadable Text    -- ^ output that cannot be read: an encoding defect
  | GotUnsat
  | GotSat [SExpr]     -- ^ the @get-value@ pairs

-- | Read a solver's output. Strictness goes by the order asked, not by the
-- solver. The first solver asked, z3 unless @--solver@ says otherwise, is
-- read as strictly as z3 was before there was a second (smucclaw/l4-ide#1098):
-- output it cannot read is an encoding defect. A solver asked second is
-- asked only because the first gave no answer, so output from it that cannot
-- be read is no answer either, and never turns an unknown into a defect; only
-- its first expressions need parse, since what follows an @unsat@ is the
-- error a solver prints for the script's @get-value@. An answer from it that
-- the evaluator disagrees with is still a defect (decided by Claude
-- 2026-11-25, pending Meng's review).
readReply :: Bool -> Obligation -> Either Text Text -> Reply
readReply strict ob = \case
  Left why -> NoAnswer why
  Right txt ->
    let (exprs, stopped) = parseSExprsPrefix txt
        unreadable why later
          | strict = Unreadable why
          | otherwise = NoAnswer ("could not read its output: " <> later)
        shown = clip (oneLine txt)
    in case (stopped, exprs) of
      -- (what a solver prints about running out of memory never gets here:
      -- 'solverRun' reads standard output and standard error for it first)
      (Just perr, _) | strict -> Unreadable ("could not read the solver's output (" <> perr <> "): " <> oneLine txt)
      (_, answer : rest) -> case readCheckSat answer of
        Just CsUnsat -> GotUnsat
        Just CsUnknown -> NoAnswer (maybe "the solver said unknown" ("the solver said unknown; likely cause: " <>) ob.obNonLinear)
        Just CsSat -> case rest of
          (SList pairs : _) -> GotSat pairs
          _ -> unreadable ("the solver said sat but gave no values: " <> oneLine txt) ("it said sat but gave no values: " <> shown)
        Nothing -> unreadable ("unexpected solver output: " <> oneLine txt) shown
      (Nothing, []) -> unreadable "the solver printed nothing" "it printed nothing"
      (Just perr, []) -> unreadable perr ("(" <> perr <> ") " <> shown)
 where
  clip t = if Text.length t > 300 then Text.take 300 t <> " ..." else t

solve
  :: ProveOptions -> EvalConfig -> Rules.TypeCheckResult -> Environment -> Chain
  -> Maybe SrcRange -> Expr Resolved -> Obligation
  -> Maybe (Expr Resolved, Either Text Obligation)
  -> IO (Verdict, Asked)
solve opts evalConfig tc importEnv chain mr e ob premises = askSolver True chain.chFirst []
 where
  -- Ask one solver; on no answer, the next, with the same script and the
  -- whole --timeout. An obligation no solver answers is unknown for the
  -- first solver's reason, and the report adds the others'.
  askSolver isFirst solver gaveUp = do
    out <- solver.solverRun opts.proveTimeout (scriptText mr ob)
    let answered said v = (v, Asked gaveUp (Just (solver.solverName, said)))
    case readReply isFirst ob out of
      NoAnswer why -> next isFirst (gaveUp <> [(solver.solverName, why)])
      Unreadable why -> pure (answered "output that could not be read" (Defect why))
      GotUnsat -> answered "unsat" <$> sampleCheck
      GotSat pairs -> answered "sat" <$> replay pairs

  next wasFirst gaveUp = case chain.chSecond of
    Just sc | wasFirst -> sc.scGet >>= \case
      Right solver -> askSolver False solver gaveUp
      Left _ -> pure (noVerdict gaveUp)
    _ -> pure (noVerdict gaveUp)

  noVerdict gaveUp = (Unknown (maybe "no solver gave an answer" snd (listToMaybe gaveUp)), Asked gaveUp Nothing)

  replay pairs = do
    let values = modelValues pairs
        lifted = liftModel ob values
    case lifted of
      -- a model that is not a real date is not a counterexample, and is not to
      -- be moved to the nearest date: the encoding promised there was none
      Left (ModelNotADate v) -> pure (Defect ("the solver's model holds a date that is not a date of the calendar: " <> v))
      Left (ModelUnreadable why) -> pure (Unknown why)
      Right binding -> do
        r <- evalAt binding
        let shown = printedValues binding
            typed = binding
            -- what the solver's own model says about the assertion: the script
            -- asks for the two parts of the negated assertion, and the
            -- evaluator has to give the same answer as they do
            said k = case Map.lookup k values of
              Just (Atom "true") -> Just True
              Just (Atom "false") -> Just False
              _ -> Nothing
            says = case (said "l4.defined", said "l4.goal") of
              (Just False, _) -> Just SaysRaises
              (Just True, Just False) -> Just SaysFalse
              (Just True, Just True) -> Just SaysHolds
              _ -> Nothing
            agrees want = maybe True (== want) says
            claim = case says of
              Just SaysRaises -> "raises"
              Just SaysHolds -> "holds"
              _ -> "is FALSE"
            mismatch what = Defect ("the solver says the assertion " <> claim <> " at " <> showBinding shown
                                    <> ", but the evaluator " <> what)
        pure case r of
          -- The assertion fails there, which is what a counterexample is. Where
          -- the solver reached the failure as a raise and L4 reaches it as
          -- FALSE, the encoding was stricter than L4, which cannot hide a
          -- failure, so it is a counterexample with a note. The one reason known
          -- is that a record is read whole, not field by field, once it is
          -- passed to a rule (a documented limit); where the script holds no
          -- record, the note does not say it is that, as a wrong reason would
          -- send a reader to look for a record that is not there.
          -- The reverse, the solver counting it defined where L4 raises, is
          -- an encoding too lenient, which could prove too much: a defect.
          -- (Decided by Claude 2026-12-04, pending Meng's review: this split of
          -- a disagreement into a refutation with a note and a defect.)
          EvFalse | Just SaysHolds <- says -> mismatch "says it is FALSE there"
                  | Just SaysRaises <- says ->
                      Refuted shown typed ("the evaluator agrees: the assertion is FALSE there (the solver counted it as raising: "
                        <> (if Map.null ob.obDatatypes
                              then "this command reads it more strictly than L4 does, which cannot hide a failure"
                              else "this command reads a record more strictly than L4 does, see the limits")
                        <> ")")
                  | otherwise -> Refuted shown typed "the evaluator agrees: the assertion is FALSE there"
          EvRaised msg | agrees SaysRaises -> Refuted shown typed ("the evaluator agrees: the assertion raises there: " <> msg)
                       | otherwise -> mismatch ("says it raises there: " <> msg)
          -- Where the solver counted the assertion as undefined, say so: it is
          -- the known case when a record is read whole there, and a bug in this
          -- command when it is not, and the row should let a reader tell which
          -- to look for.
          EvTrue | Just SaysRaises <- says ->
                     Defect ("the solver counted the assertion as undefined at " <> showBinding shown
                             <> ", but the evaluator says it holds there; where a record is read whole this is the known case in the limits, and otherwise a bug in this command")
                 | otherwise ->
                     Defect ("the solver says the assertion fails at " <> showBinding shown
                             <> ", but the evaluator says it holds there")
          -- A rule's own REFUSE, as the library's `YMD` has when its day, month and
          -- year make no date: the solver counted the assertion as undefined there,
          -- and the evaluator refuses. A refusal is a rule's designed answer, neither
          -- TRUE nor FALSE (R-V4), so it is not a counterexample; it is not a
          -- failure of the encoding either. The verdict is unknown, saying where, and
          -- is never proved: a proof is of what holds at every point. Where the
          -- solver said anything else about the point, the two disagree.
          -- (Decided by Claude 2026-12-18, pending Meng's review.)
          EvRefused msg
            | agrees SaysRaises ->
                Unknown ("the assertion is refused, not decided, at " <> showBinding shown
                         <> " (a refusal is a rule's own answer, neither TRUE nor FALSE, so it is not a counterexample): " <> msg)
            | otherwise -> mismatch ("refuses there: " <> msg)
          EvOther what -> Defect ("the solver says the assertion fails at " <> showBinding shown
                                  <> ", but the evaluator " <> what)
          EvStopped msg -> Unknown ("the solver says the assertion fails at " <> showBinding shown
                                    <> ", but the evaluator stopped at a limit there before it could say: " <> msg)

  -- unsat: the encoding says the assertion holds everywhere, so the evaluator
  -- must say TRUE at every point it is asked about. A point where it does not
  -- is an over-constrained encoding, which would otherwise prove everything.
  sampleCheck = do
    let (kept, stoppedEarly) = withinBudget (samplePoints [ (fv, proofSamples ob fv.fvSort) | fv <- ob.obFree ])
        points = [ [ (fv, v.svExpr) | (fv, v) <- p ] | p <- kept ]
        usedCtors = IntSet.unions [ v.svCtors | p <- kept, (_, v) <- p ]
        unused = nubOrd [ n | (no, n) <- usable, not (IntSet.member no usedCtors) ]
    bad <- firstBad Nothing points
    case bad of
      -- Decided by Claude 2026-12-04, pending Meng's review: a proof the budget
      -- cut short stays proved, with the row saying so and naming what no point
      -- used, as for a constructor too large to build; the solver's proof
      -- stands, and the check is the spot check it is for every proof.
      Nothing | not (null points) ->
        either id (Proved . Proof (length points) skipped (if stoppedEarly then Just unused else Nothing))
          <$> premisesCheck points
      _ -> pure case bad of
        -- A proof the evaluator was never asked to check is not a proof: with no
        -- point to ask at, the check would pass with nothing to fail. A type has no
        -- sample value only when its smallest value is too large for the evaluator
        -- ('proofSampleValues'; a type with no value at all is refused earlier).
        Nothing ->
          Unknown ("the smallest value of the type of "
                   <> eachOf [ "`" <> fv.fvName <> "`" | fv <- ob.obFree, null (proofSampleValues ob fv.fvSort) ]
                   <> " is too large for the evaluator to check a proof against, so the proof was not checked")
        Just (shown, Right what) -> Defect ("the solver proved it, but at " <> showBinding shown <> " the evaluator " <> what)
        Just (shown, Left msg) -> Unknown ("the solver proved it, but at " <> showBinding shown
                                           <> " the evaluator stopped at a limit before it could check it: " <> msg)

  -- At how many of the points the premises hold, and, where at none, whether
  -- they hold anywhere: one more question, asked of the solvers in the order
  -- the obligation was. The answer qualifies the proof and never changes it:
  -- premises that hold nowhere make the assertion true everywhere, which is
  -- what the solver proved. Output from a solver that cannot be read is no
  -- answer here, whichever solver gave it, since no verdict rests on it.
  -- (Decided by Claude 2026-12-14, pending Meng's review: one question, only
  -- when no point meets the premises, and a top-level implication only.)
  --
  -- A solver's point where the premises hold is replayed, as a counterexample
  -- is (R-V5): the evaluator must agree that they hold there, and then the
  -- assertion is evaluated there too, so the claim is checked at one point
  -- where the premises hold. A disagreement either way is an encoding defect
  -- ('Left'), as for the obligation's own answer (decided by Claude 2026-12-14,
  -- pending Meng's review, on review of the first version).
  premisesCheck points = case premises of
    Nothing -> pure (Right NoPremises)
    Just (g, question) -> do
      held <- length . filter isTrue <$> traverse (evalExprAt g) points
      if held > 0 then pure (Right (PremisesMet held)) else case question of
        Left why -> pure (Right (PremisesUnmet Nothing (ReachUnsettled ("the question could not be written: " <> why))))
        Right gob -> do
          let script = premisesScript mr gob
          fmap (PremisesUnmet (Just (sha256 script))) <$> askPremises script g gob True chain.chFirst []
   where
    isTrue = \case EvTrue -> True; _ -> False

  askPremises script g gob isFirst solver gaveUp = do
    out <- solver.solverRun opts.proveTimeout script
    case readReply False gob out of
      GotUnsat -> pure (Right (Unreachable solver.solverName))
      GotSat pairs -> replayPremises solver.solverName g gob pairs
      NoAnswer why -> nextPremises script g gob isFirst (gaveUp <> [(solver.solverName, why)])
      Unreadable why -> nextPremises script g gob isFirst (gaveUp <> [(solver.solverName, why)])

  nextPremises script g gob wasFirst gaveUp = case chain.chSecond of
    Just sc | wasFirst -> sc.scGet >>= \case
      Right solver -> askPremises script g gob False solver gaveUp
      Left _ -> pure (Right (unsettled gaveUp))
    _ -> pure (Right (unsettled gaveUp))
   where
    unsettled gu = ReachUnsettled (Text.intercalate "; " [ n <> " gave no answer: " <> why | (n, why) <- gu ])

  replayPremises by g gob pairs = case liftModel gob (modelValues pairs) of
    Left (ModelNotADate v) -> pure (Left (Defect (by <> "'s model holds a date that is not a date of the calendar: " <> v)))
    Left (ModelUnreadable why) -> pure (Right (Reachable by [] (PointUnchecked why)))
    Right binding -> do
      let shown = showBinding (printedValues binding)
          stopped msg = PointUnchecked ("the evaluator stopped at a limit there: " <> msg)
      rg <- evalExprAt g binding
      case rg of
        EvTrue -> do
          -- the inputs the assertion reads and the premises do not take their
          -- first sample value
          let theirs = Set.fromList [ fv.fvUnique | fv <- gob.obFree ]
              rest = [ fv | fv <- ob.obFree, not (Set.member fv.fvUnique theirs) ]
              others = [ (fv, v.svExpr) | fv <- rest, v : _ <- [proofSamples ob fv.fvSort] ]
              point = binding <> others
              shownPoint = showBinding (printedValues point)
          if length others < length rest
            then pure (Right (Reachable by binding (PointUnchecked "an input the premises do not read has no value small enough to check")))
            else do
              ra <- evalExprAt e point
              pure case ra of
                EvTrue -> Right (Reachable by point PointAgreed)
                EvStopped msg -> Right (Reachable by point (stopped msg))
                EvFalse -> Left (Defect ("the solver proved it, but at " <> shownPoint <> ", where the premises hold, the evaluator says it is FALSE"))
                EvRaised msg -> Left (Defect ("the solver proved it, but at " <> shownPoint <> ", where the premises hold, the evaluator says it raises: " <> msg))
                EvRefused msg -> Left (Defect ("the solver proved it, but at " <> shownPoint <> ", where the premises hold, the evaluator refuses: " <> msg))
                EvOther what -> Left (Defect ("the solver proved it, but at " <> shownPoint <> ", where the premises hold, the evaluator " <> what))
        EvStopped msg -> pure (Right (Reachable by binding (stopped msg)))
        EvFalse -> pure (Left (Defect (by <> " says the premises hold at " <> shown <> ", but the evaluator says they are FALSE there")))
        EvRaised msg -> pure (Left (Defect (by <> " says the premises hold at " <> shown <> ", but the evaluator says they raise there: " <> msg)))
        EvRefused msg -> pure (Left (Defect (by <> " says the premises hold at " <> shown <> ", but the evaluator refuses there: " <> msg)))
        EvOther what -> pure (Left (Defect (by <> " says the premises hold at " <> shown <> ", but the evaluator " <> what)))

  -- the constructors left out of the check for size, named in the row
  skipped = nubOrd [ nameToText (getOriginal r) | fv <- ob.obFree, r <- tooLargeConstructors ob fv.fvSort ]

  -- every constructor the sorts of the inputs reach that a sample value can
  -- use, and those a set of points used
  usable = [ c | fv <- ob.obFree, c <- usableConstructorNumbers ob fv.fvSort ]

  -- The first point the evaluator disagrees at. A point it stopped at is
  -- not a disagreement, so the check goes on past it, and reports the first
  -- such point only when no later one disagrees.
  firstBad stop [] = pure (fmap (fmap Left) stop)
  firstBad stop (p : ps) = do
    r <- evalAt p
    let shown = printedValues p
    case r of
      EvTrue -> firstBad stop ps
      EvStopped msg -> firstBad (maybe (Just (shown, msg)) Just stop) ps
      EvFalse -> pure (Just (shown, Right "says it is FALSE"))
      EvRaised msg -> pure (Just (shown, Right ("says it raises: " <> msg)))
      EvRefused msg -> pure (Just (shown, Right ("refuses: " <> msg)))
      EvOther what -> pure (Just (shown, Right what))

  evalAt = evalExprAt e

  evalExprAt = evalExprIn evalConfig tc importEnv

-- | Bind each ASSUME to its value by replacing it with a definition at its
-- own address (as @l4 batch@ and the service do), then evaluate an expression
-- once against that module.
evalExprIn
  :: EvalConfig -> Rules.TypeCheckResult -> Environment -> Expr Resolved -> [(FreeVar, Expr Resolved)] -> IO EvalAt
evalExprIn evalConfig tc importEnv ex binding = do
    let byUnique = Map.fromList [ (fv.fvUnique, x) | (fv, x) <- binding ]
        bind (MkAssume _ tySig appForm@(MkAppForm _ r _ _) _ _) =
          case Map.lookup (getUnique r) byUnique of
            Nothing -> KeepAssume
            Just x -> ReplaceAssume (Decide emptyAnno (MkDecide emptyAnno tySig appForm x))
        bound = rewriteModuleAssumes bind tc.module'
    res <- execEvalExprInContextOfModule evalConfig tc.entityInfo ex (importEnv, bound)
    pure case res of
      Nothing -> EvOther "returned no result"
      Just d -> case d.result of
        Reduction (Reduced (MkNF (ValBool True))) -> EvTrue
        Reduction (Reduced (MkNF (ValBool False))) -> EvFalse
        Reduction (Reduced _) -> EvOther "returned a value that is not BOOLEAN"
        Reduction (ReducedErrored exc)
          | isLimitStop exc || isDepthStop exc -> EvStopped (oneLine (Text.unlines (prettyEvalException exc)))
          -- A defect of the evaluator, which the lowering cannot model and an
          -- assertion cannot be said to raise: only errors a rule's author can
          -- cause (dividing by zero, a CONSIDER with no branch) count as raising.
          -- DATE_FROM_DMY of a day, a month or a year that is not a whole number
          -- stops evaluation as a type error of the evaluator's, but it is the
          -- rule's author who can cause it, as 30 February is, and the lowering
          -- says the call is not defined there: it counts as raising
          | InternalEvalException (RuntimeTypeError msg) <- exc, "DATE_FROM_DMY expects integer" `Text.isPrefixOf` msg ->
              EvRaised msg
          | InternalEvalException _ <- exc ->
              EvOther ("hits an internal error there: " <> oneLine (Text.unlines (prettyEvalException exc)))
          | otherwise -> EvRaised (oneLine (Text.unlines (prettyEvalException exc)))
        Reduction (ReducedRefused r) -> EvRefused (oneLine (Text.unlines (prettyRefusal r)))
        Reduction (ReducedUndetermined _) -> EvOther "still cannot decide it there, so this command missed an input"
        Assertion _ -> EvOther "returned an assertion outcome for an expression"

-- | Whether the evaluator stopped at its limit of recursion depth, which it
-- reaches in the library's @Date@ at a month of about 500,000 (it evaluates
-- the rule that counts the days before a month by calling it once for each
-- month; 'L4.Prove.Lower' reads that rule in closed form, for every month). That is
-- the evaluator's limit and not an answer about the assertion, so the replay of
-- a point it stops at says so ('EvStopped': the verdict is unknown, never a
-- counterexample and never a defect), as it does for the budgets of 'isLimitStop'.
-- It is not a 'isLimitStop' stop of the evaluator's own, which @l4 coverage@ and
-- @l4 trace@ read, and this is the one place that reads it so.
-- (Decided by Claude 2026-12-18, pending Meng's review.)
isDepthStop :: EvalException -> Bool
isDepthStop = \case
  UserEvalException (StackOverflow _) -> True
  _ -> False

-- | A solver's @get-value@ pairs, by symbol without its bars.
modelValues :: [SExpr] -> Map Text SExpr
modelValues pairs = Map.fromList [ (unbar s, v) | SList [Atom s, v] <- pairs ]

unbar :: Text -> Text
unbar = Text.dropAround (== '|')

-- | A value of each input of an obligation, out of a solver's model.
liftModel :: Obligation -> Map Text SExpr -> Either ModelError [(FreeVar, Expr Resolved)]
liftModel ob values = for ob.obFree \fv -> case Map.lookup (unbar fv.fvSymbol) values of
  Nothing -> Left (ModelUnreadable ("the solver gave no value for " <> fv.fvName))
  Just v -> (fv,) <$> liftModelValue ob fv.fvSort v

-- | Values as the report prints them: exactly, so that they reproduce.
printedValues :: [(FreeVar, Expr Resolved)] -> [(Text, Text)]
printedValues binding = [ (fv.fvName, oneLine (prettyLayout (exactValue x))) | (fv, x) <- binding ]

-- | What the evaluator said at one point. 'EvStopped' is a limit (a count,
-- time or memory), which is not an answer about the assertion.
data EvalAt = EvTrue | EvFalse | EvRaised Text | EvRefused Text | EvOther Text | EvStopped Text

-- | What the solver's own values for the two parts of the assertion say about
-- its model: the assertion raises (it is not defined there), is FALSE
-- (defined, and its goal does not hold), or holds (which no model of the
-- negation can say).
data SolverSays = SaysRaises | SaysFalse | SaysHolds
  deriving stock (Eq)

-- | The proof check's points, 'pointLimit' at most: one for each row of
-- 'combineRows', a value of each input at its position in the row.
-- What the points hold, and what is and is not guaranteed of them, is written
-- at "L4.Prove.Sample", which also combines the fields of a record and so is
-- the one combiner of the check.
samplePoints :: [(FreeVar, [SampleValue])] -> [[(FreeVar, SampleValue)]]
samplePoints vars = [ zip (map fst vars) row | row <- combineValues pointLimit (map snd vars) ]

-- | The most points the check asks the evaluator at.
pointLimit :: Int
pointLimit = 64

-- | At most @limit@ points of the product of the sample sets: all of it when it
-- is that small, otherwise a deterministic spread across it. `l4 coverage` and
-- the Catala witness gate take their points from here, and their goldens must
-- not move, so it keeps the rule and the order it always had; the proof check
-- does not use it ('samplePoints' combines by "L4.Prove.Sample").
samplePointsUpTo :: Integer -> [(FreeVar, [Expr Resolved])] -> [[(FreeVar, Expr Resolved)]]
samplePointsUpTo limit vars
  | any (null . snd) vars = []
  | total <= limit = [ pick (mixedRadix k) | k <- [0 .. total - 1] ]
  | otherwise = nubOrdOn (map (prettyLayout . snd)) [ pick (spread k) | k <- [0 .. limit - 1] ]
 where
  sizes = [ toInteger (length xs) | (_, xs) <- vars ]
  total = product sizes
  pick ixs = [ (fv, xs !! fromInteger i) | ((fv, xs), i) <- zip vars ixs ]
  mixedRadix k = snd (mapAccumL (\q n -> (q `div` n, q `mod` n)) k sizes)
  spread k = [ (k * 7919 + toInteger j * 104729 + (k * k * 31)) `mod` n | (j, n) <- zip [0 :: Int ..] sizes ]

-- | The points up to the one that takes the parts handed to the evaluator past
-- 'sampleBudget', and whether some were left out. The evaluator takes time in
-- proportion to what it is given: for two records eighteen levels deep, two
-- fields at each level, 64 points took 16.8 s and one point 1.3 s. A check at a
-- few points of a huge record is what the budget leaves.
--
-- Past the budget a point is kept only if it is the first to use some
-- constructor, and small: its parts, with those of every other point kept past
-- the budget, come to at most 'extraBudget'. So the budget never costs a choice
-- an option that is cheap to try (a choice whose first option holds a record of
-- two hundred thousand parts and whose second is a number: the second is still
-- tried), and still bounds what the check costs: a choice of sixteen options,
-- each a record of four hundred thousand parts, is checked at three points, not
-- sixteen. The points are never printed or walked: their sizes and constructors
-- come with the values.
-- (Decided by Claude 2026-12-04, pending Meng's review: the budget, the small
-- extra for a point that first uses a constructor, and its size.)
withinBudget :: [[(FreeVar, SampleValue)]] -> ([[(FreeVar, SampleValue)]], Bool)
withinBudget pts = (kept, length kept < length pts)
 where
  kept = go 0 0 IntSet.empty pts
  go :: Int -> Int -> IntSet.IntSet -> [[(FreeVar, SampleValue)]] -> [[(FreeVar, SampleValue)]]
  go _ _ _ [] = []
  go used extra seen (p : ps)
    | used < sampleBudget = keep used extra
    | not (IntSet.null (IntSet.difference ctors seen)), extra + size <= extraBudget = keep used (extra + size)
    | otherwise = go used extra seen ps
   where
    size = sum [ v.svSize | (_, v) <- p ]
    ctors = IntSet.unions [ v.svCtors | (_, v) <- p ]
    keep u e = p : go (u + size) e (IntSet.union seen ctors) ps

-- | The most parts, in all the points of one proof's check, that the evaluator
-- is given before the check stops adding points.
sampleBudget :: Int
sampleBudget = 1000000

-- | The parts that points kept past 'sampleBudget', for using a constructor no
-- earlier point used, may come to in all.
extraBudget :: Int
extraBudget = 100000

-- | "@x@", "each of @x@ and @y@", "each of @x@, @y@ and @z@".
eachOf :: [Text] -> Text
eachOf names = case reverse names of
  [] -> ""
  [one] -> one
  final : revInit -> "each of " <> Text.intercalate ", " (reverse revInit) <> " and " <> final

showBinding :: [(Text, Text)] -> Text
showBinding xs = Text.intercalate ", " [ n <> " = " <> v | (n, v) <- xs ]

oneLine :: Text -> Text
oneLine = Text.unwords . Text.words

----------------------------------------------------------------------------
-- The report
----------------------------------------------------------------------------

-- | The report's last lines about the solvers: the first one's version, as
-- before there was a second, and a line about the second only when an
-- obligation reached it, so that a run the first solver answers throughout
-- reads exactly as it did (decided by Claude 2026-11-25, pending Meng's
-- review).
solverFooter :: [Row] -> Chain -> IO [Text]
solverFooter rows chain = do
  let reached = length [ () | r <- rows, Just a <- [r.rowAsked], not (null a.askedNoAnswer) ]
      firstName = chain.chFirst.solverName
      obligations n = tshow n <> " obligation" <> (if n == 1 then "" else "s")
  secondLines <- case chain.chSecond of
    Just sc | reached > 0 -> flip fmap sc.scPeek \case
      Just (Right s) ->
        [ "second solver: " <> s.solverVersion <> ", asked where " <> firstName <> " gave no answer: " <> obligations reached ]
      Just (Left why) ->
        [ "second solver: " <> why <> ", so " <> obligations reached <> " " <> firstName <> " gave no answer to "
            <> (if reached == 1 then "was" else "were") <> " not retried" ]
      Nothing -> []
    _ -> pure []
  pure (("solver: " <> chain.chFirst.solverVersion) : secondLines)

render :: ProveOptions -> [Row] -> Int -> [Text] -> [Text] -> Text
render opts rows refusedCount crossNames solverLines =
  Text.unlines $
    [ "l4 prove: " <> Text.pack opts.proveFile ]
    <> concatMap renderRow rows
    <> [ coverage
       , "not attempted: well-definedness obligations that no #ASSERT asks for"
           <> "; #ASSERTs in imported files"
           <> (if refusedCount > 0 then "; " <> tshow refusedCount <> " #ASSERT REFUSED" else "")
           <> (if null crossNames then ""
               else "; imported rules followed without the safety check, which reads only this file (" <> Text.intercalate ", " (map quote crossNames) <> ")")
       ]
    <> solverLines
 where
  renderRow r = verdictLines r <> map ("      " <>) (maybe [] (attribution r.rowResult) r.rowAsked)
  verdictLines r = case r.rowResult of
    Proved p ->
      [ line "proved " <> "  (" <> spotCheck p
          <> (if null p.pfSkipped then ""
              else "; no value built with " <> Text.intercalate ", " (map quote p.pfSkipped) <> " was small enough to check")
          <> (case p.pfStopped of
                Nothing -> ""
                Just unused ->
                  "; it stopped adding points when the values given to the evaluator came to a million parts"
                    <> (if null unused then "" else ", and no point used " <> Text.intercalate ", " (map quote unused)))
          <> ")" ]
    Refuted cex _ said ->
      [ line "refuted"
      , "      counterexample: " <> showBinding cex
      , "      " <> said ]
    Unknown why -> [ line "unknown", "      " <> why ]
    Defect why -> [ line "ENCODING DEFECT", "      " <> why ]
    Decided _ _ what -> [ line "decided", "      " <> what ]
   where
    line verdict = "  " <> verdict <> "  " <> maybe "?" prettySrcRange r.rowRange <> "  #ASSERT " <> r.rowText
  -- What the spot check of a proof establishes. Where the assertion has
  -- premises and no point met them, the evaluator was never asked about the
  -- conclusion, so the row does not say that it agreed.
  spotCheck p = case p.pfPremises of
    NoPremises -> agreed
    PremisesMet k -> agreed <> ", " <> tshow k <> " of them where the premises hold"
    PremisesUnmet _ (Unreachable by) ->
      "vacuous: no input satisfies the premises, " <> by <> " found; none of the "
        <> tshow p.pfPoints <> " sample point" <> plural p.pfPoints <> " met them"
    PremisesUnmet _ (Reachable by point PointAgreed) ->
      "the spot check reached no point where the premises hold: none of the " <> tshow p.pfPoints
        <> " sample point" <> plural p.pfPoints <> " met them; " <> by <> " found one that does, at "
        <> showBinding (printedValues point) <> ", and the evaluator agreed there, so the claim was checked at one point where the premises hold"
    PremisesUnmet _ (Reachable by _ (PointUnchecked why)) ->
      "the spot check reached no point where the premises hold: none of the " <> tshow p.pfPoints
        <> " sample point" <> plural p.pfPoints <> " met them; " <> by <> " found that some input does, but the claim was not checked there: " <> why
    PremisesUnmet _ (ReachUnsettled why) ->
      "the spot check reached no point where the premises hold: none of the " <> tshow p.pfPoints
        <> " sample point" <> plural p.pfPoints <> " met them, and whether any input does is not known: " <> why
   where
    agreed = "the evaluator agreed at " <> tshow p.pfPoints <> " sample point" <> plural p.pfPoints
  -- Which solver answered, when it was not the first asked; or, when none
  -- did, the reasons of all but the first, whose reason is the verdict's.
  attribution v a = case (a.askedNoAnswer, a.askedBy) of
    ([], _) -> []
    (gaveUp, Just (by, said)) ->
      [ lead v by said <> " after "
          <> Text.intercalate "; " [ n <> " gave no answer: " <> why | (n, why) <- gaveUp ] ]
    (_ : later, Nothing) -> [ n <> ", asked next, gave no answer either: " <> why | (n, why) <- later ]
  -- An answer that leaves the verdict unknown (a model the evaluator cannot
  -- be given, or a limit it stopped at) settled nothing, so the row says
  -- what the solver said, and the line above it why that is no verdict.
  lead v by said = case v of
    Proved _ -> "proved by " <> by
    Refuted _ _ _ -> "refuted by " <> by
    Unknown _ -> by <> " said " <> said
    _ -> "answered by " <> by
  coverage =
    "coverage: " <> tshow (length rows) <> " #ASSERT: "
      <> tshow decided <> " decided by evaluation" <> (if decidedVacuous > 0 then " (" <> tshow decidedVacuous <> " vacuous)" else "")
      <> ", not re-proved; "
      <> tshow sent <> " obligation" <> plural sent <> ": "
      <> tshow proved <> " proved" <> (if vacuousCount > 0 then " (" <> tshow vacuousCount <> " vacuous)" else "")
      <> ", " <> tshow refuted <> " refuted, " <> tshow unknown <> " unknown"
      <> (if defects > 0 then ", " <> tshow defects <> " ENCODING DEFECT" else "")
  decided = count \case Decided {} -> True; _ -> False
  decidedVacuous = count \case Decided _ True _ -> True; _ -> False
  proved  = count \case Proved _ -> True; _ -> False
  vacuousCount = count isVacuous
  refuted = count \case Refuted _ _ _ -> True; _ -> False
  unknown = count \case Unknown _ -> True; _ -> False
  defects = count \case Defect _ -> True; _ -> False
  sent = proved + refuted + unknown + defects
  count p = length (filter (p . (.rowResult)) rows)
  plural n = if n == 1 then "" else "s"
  quote t = "`" <> t <> "`"

exitFor :: [Row] -> ExitCode
exitFor rows
  | has \case Defect _ -> True; _ -> False = ExitFailure 4
  | has \case Refuted _ _ _ -> True; _ -> False = ExitFailure 2
  -- an #ASSERT the evaluator itself found FALSE, or that raised, fails the
  -- file as a refutation does, so `l4 prove f && deploy` cannot pass it
  | has \case Decided True _ _ -> True; _ -> False = ExitFailure 2
  | has \case Unknown _ -> True; _ -> False = ExitFailure 3
  | otherwise = ExitSuccess
 where
  has p = any (p . (.rowResult)) rows

-- | A proof whose premises no input satisfies.
isVacuous :: Verdict -> Bool
isVacuous = \case
  Proved p | PremisesUnmet _ (Unreachable _) <- p.pfPremises -> True
  _ -> False

-- | An assertion that holds only because its premises never do: a vacuous
-- proof, or an assertion the evaluator found TRUE whose premises it found FALSE.
holdsVacuously :: Verdict -> Bool
holdsVacuously = \case
  Decided _ v _ -> v
  v -> isVacuous v

tshow :: Show a => a -> Text
tshow = Text.pack . show

----------------------------------------------------------------------------
-- The JSON records (--json)
----------------------------------------------------------------------------

-- | The names of each constructor's fields, so that a counterexample's record
-- reads by field.
fieldNamesOf :: [Module Resolved] -> Map Unique [Text]
fieldNamesOf mods = Map.fromList
  [ (getUnique c, [ nameToText (getOriginal f) | MkTypedName _ f _ _ _ <- fs ])
  | m <- mods
  , MkDeclare _ _ (MkAppForm _ t _ _) td <- _foldNodeType (: []) m
  , (c, fs) <- case td of
      RecordDecl _ mc fs -> [(fromMaybe t mc, fs)]
      EnumDecl _ cds -> [ (c, fs) | MkConDecl _ c fs <- cds ]
      _ -> []
  ]

-- | One @#ASSERT@ as a JSON object. The schema is documented in
-- doc/concepts/reviewing/proving-assertions.md ("Machine-readable output");
-- a change here is a change there.
rowJson :: FilePath -> Map Unique [Text] -> Map Unique SrcRange -> Row -> Aeson.Value
rowJson file fields givenAt r = Aeson.object
  [ "file" .= file
  , "line" .= fmap (\rg -> rg.start.line) r.rowRange
  , "column" .= fmap (\rg -> rg.start.column) r.rowRange
  , "end_line" .= fmap (\rg -> rg.end.line) r.rowRange
  , "end_column" .= fmap (\rg -> rg.end.column) r.rowRange
  , "assert" .= r.rowText
  , "verdict" .= verdict
  , "solver" .= (r.rowAsked >>= \a -> fst <$> a.askedBy)
  , "no_answer" .= [ Aeson.object ["solver" .= n, "reason" .= why] | Just a <- [r.rowAsked], (n, why) <- a.askedNoAnswer ]
  , "witness" .= case r.rowResult of
      Refuted _ typed _ -> Just (pointJson typed)
      _ -> Nothing
  , "reason" .= reason
  , "fails" .= case r.rowResult of
      Decided fails _ _ -> Just fails
      _ -> Nothing
  , "vacuous" .= holdsVacuously r.rowResult
  , "spot_check" .= case r.rowResult of
      Proved p -> Just (Aeson.object
        [ "sampled" .= p.pfPoints
        , "guard_satisfied" .= case p.pfPremises of
            NoPremises -> Nothing
            PremisesMet k -> Just k
            PremisesUnmet _ _ -> Just 0
        , "agreed" .= p.pfPoints
        ])
      _ -> Nothing
  , "premises" .= case r.rowResult of
      Proved p -> case p.pfPremises of
        NoPremises -> Nothing
        PremisesMet _ -> Just (premisesJson (Just True) Nothing Nothing Nothing Nothing Nothing)
        PremisesUnmet sha (Unreachable by) -> Just (premisesJson (Just False) (Just by) sha Nothing Nothing Nothing)
        PremisesUnmet sha (Reachable by point PointAgreed) ->
          Just (premisesJson (Just True) (Just by) sha Nothing (Just point) (Just True))
        PremisesUnmet sha (Reachable by point (PointUnchecked why)) ->
          Just (premisesJson (Just True) (Just by) sha (Just why) (if null point then Nothing else Just point) (Just False))
        PremisesUnmet sha (ReachUnsettled why) -> Just (premisesJson Nothing Nothing sha (Just why) Nothing Nothing)
      _ -> Nothing
  , "smt_sha256" .= r.rowScript
  ]
 where
  verdict :: Text
  verdict = case r.rowResult of
    v@(Proved _) | isVacuous v -> "vacuous"
    Proved _ -> "proved"
    Refuted {} -> "refuted"
    Unknown _ -> "unknown"
    Defect _ -> "encoding defect"
    Decided {} -> "decided"
  reason :: Maybe Text
  reason = case r.rowResult of
    v@(Proved _) | isVacuous v -> Just "no input satisfies the premises"
    Proved _ -> Nothing
    Refuted _ _ said -> Just said
    Unknown why -> Just why
    Defect why -> Just why
    Decided _ _ what -> Just what
  premisesJson
    :: Maybe Bool -> Maybe Text -> Maybe Text -> Maybe Text -> Maybe [(FreeVar, Expr Resolved)] -> Maybe Bool -> Aeson.Value
  premisesJson satisfiable by sha why point checked = Aeson.object
    [ "satisfiable" .= satisfiable, "solver" .= by, "smt_sha256" .= sha, "reason" .= why
    , "witness" .= fmap pointJson point, "checked" .= checked ]
  -- Inputs in the report's order, each with what tells apart two of one
  -- name (a section GIVEN of each of two sections, say): the name the
  -- solver knew it by, and where it is declared.
  pointJson :: [(FreeVar, Expr Resolved)] -> Aeson.Value
  pointJson point = Aeson.toJSON
    [ Aeson.object
        [ "name" .= fv.fvName
        , "symbol" .= fv.fvSymbol
        , "line" .= fmap (\rg -> rg.start.line) at
        , "column" .= fmap (\rg -> rg.start.column) at
        , "value" .= valueJson fields x
        ]
    | (fv, x) <- point, let at = Map.lookup fv.fvUnique givenAt ]

-- | Where each module-level ASSUME (a section GIVEN among them) is declared.
givenAtOf :: [Module Resolved] -> Map Unique SrcRange
givenAtOf mods = Map.fromList
  [ (getUnique r, rg)
  | m <- mods, MkAssume _ _ (MkAppForm _ r _ _) _ _ <- _foldNodeType (: []) m, Just rg <- [rangeOf r] ]

-- | A value of a counterexample: a BOOLEAN as itself, a NUMBER as an exact
-- fraction in lowest terms, and a record or a choice by its constructor, with
-- its fields by name. Its input is what 'liftModelValue' or a sample value
-- builds: a numeric literal, TRUE, FALSE, or a constructor applied to one
-- such value per field. The two fallbacks below are not reached by those; they
-- keep the function total (fields by position where the names are not known,
-- and the printed source of anything else) rather than fail on a value that a
-- later change to the model reader might build.
valueJson :: Map Unique [Text] -> Expr Resolved -> Aeson.Value
valueJson fields = go
 where
  go = \case
    Lit _ (NumericLit _ q) -> Aeson.object ["num" .= numerator q, "den" .= denominator q]
    App _ c []
      | getUnique c == trueUnique -> Aeson.Bool True
      | getUnique c == falseUnique -> Aeson.Bool False
    -- a date: its day, month and year, each a whole number (the solver's and
    -- the check's dates are always built so)
    App _ c [d, m, y] | getUnique c == dateFromDMYUnique ->
      Aeson.object [ "date" .= Aeson.object [ "day" .= whole d, "month" .= whole m, "year" .= whole y ] ]
    App _ c args -> Aeson.object
      ( ("constructor" .= nameToText (getOriginal c))
      : [ "fields" .= case Map.lookup (getUnique c) fields of
            Just ns | length ns == length args -> Aeson.object [ Key.fromText n .= go a | (n, a) <- zip ns args ]
            _ -> Aeson.toJSON (map go args)
        | not (null args) ]
      )
    other -> Aeson.String (oneLine (prettyLayout other))
  whole = \case
    Lit _ (NumericLit _ q) | denominator q == 1 -> Aeson.toJSON (numerator q)
    other -> go other
