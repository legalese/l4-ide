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
import qualified Data.Aeson as Aeson
import qualified Data.ByteString.Lazy.Char8 as BL
import qualified Data.Map.Strict as Map
import qualified Data.Text.Encoding as TextEnc
import Options.Applicative
import System.Directory (canonicalizePath, createDirectoryIfMissing, doesFileExist, findExecutablesInDirectories)
import System.Environment (getExecutablePath, lookupEnv)
import System.Exit (ExitCode (..), exitWith)
import System.FilePath (getSearchPath, takeBaseName, takeDirectory, (</>))

import qualified LSP.Core.Shake as Shake
import qualified LSP.L4.Rules as Rules
import LSP.L4.SolverProcess (runSolver)
import Language.LSP.Protocol.Types (normalizedFilePathToUri)

import L4.EvaluateLazy (EvalConfig (..))
import L4.Parser.SrcSpan (SrcPos (..), SrcRange (..))
import L4.Prove.Engine
import L4.Prove.Restate (restatements, restating)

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
    , "  Where no solver settles it, the same points are tried without one: if"
    , "  the assertion fails at one of them it is refuted, and the row says that"
    , "  the counterexample was found by trying values, not by a solver. The trial"
    , "  ends at the first point where the evaluator stops at a limit, and after"
    , "  about --timeout seconds in all."
    , "  If it fails at none of them, the question is asked once more in parts:"
    , "  the claim, as if every value it reads existed; whether each rule it"
    , "  reads gives a value for every input of its types; and whether anything"
    , "  else in it can fail. Only where all are proved is it proved, and the"
    , "  row says so; where only the claim is, it is unknown, and the row names"
    , "  the rules that are open. --emit-smt writes the parts to DIR/parts."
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
    , "  with the reason in the row, unless the second solver (below) answers"
    , "  or a trial of values refutes it."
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
    , "  as long again for the trial of values, as long again where it is asked"
    , "  in parts, and as long as a solver takes to stop when it is told to."
    , ""
    , "  A third solver, axeyum, is experimental and is asked only where"
    , "  --solver names it (AXEYUM_EXE, else l4-axeyum and then axeyum on PATH)."
    , "  It is sent each question in an equivalent form, after a narrower one"
    , "  about everyday values, of which only a counterexample counts, and a"
    , "  wider one in which a whole number may be a fraction, of which only a"
    , "  proof does; --timeout is for all three. Through l4-axeyum it is given"
    , "  2048 MB of memory, as z3 is. A question that cannot be put in"
    , "  that form is sent as it is, and only a counterexample to it counts."
    , "  Lines under a verdict give what axeyum says its answer rests on, and"
    , "  --json has them as solver_notes. --emit-smt also writes the questions"
    , "  axeyum is sent, ending -axeyum-whole, -everyday and -wider.smt2;"
    , "  the SHA-256 in --json is that of the question before it was restated."
    , ""
    , "  Exit status: 0 nothing refuted, unknown or in defect (every obligation"
    , "  proved, and every #ASSERT the evaluator decided came out TRUE or was a"
    , "  REFUSE, the rule's own answer, on which `l4 run' also exits 0); 1 the"
    , "  file, an option, z3 or a solver --solver names could not be used, or"
    , "  Z3_EXE or CVC5_EXE names a file that does not exist (or AXEYUM_EXE,"
    , "  where --solver names axeyum), or an evaluation other than a trial's"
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
  , proveMemory   :: Maybe Int
    -- ^ the most memory one evaluation may use, in megabytes; 'Nothing' for no limit
  }

proveOptionsParser :: Parser ProveOptions
proveOptionsParser = ProveOptions
  <$> strArgument (metavar "FILE" <> help "Path to the .l4 file")
  <*> option (eitherReader readTimeoutSeconds)
        ( long "timeout"
       <> metavar "SECONDS"
       <> value 10
       <> showDefault
       <> help "Give each solver this long per obligation (1 to 86400); past it that solver has no answer, and the verdict is unknown (timeout) if no solver had one and a trial of values does not refute it"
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
           <> help "Ask this solver: z3, cvc5 or axeyum. Give two to ask both in that order, the second only where the first gave no answer (default: z3, then cvc5 if it is installed; axeyum, which is experimental, only when named)"
            )
        )
  <*> switch
        ( long "json"
       <> help "Print one JSON object a line, one for each #ASSERT, instead of the report; the exit status is the same (the schema is in the documentation)"
        )
  <*> fixedNowParser
  <*> evalLimitsParser
  <*> option (eitherReader readMemoryMB)
        ( long "max-memory-mb"
       <> metavar "MB|none"
       <> value (Just evaluatorMemoryMB)
       <> showDefaultWith (maybe "none" show)
       <> help "Stop any one evaluation that uses more than MB megabytes of memory: an #ASSERT stopped so is unknown, and the others are answered; none removes the limit"
        )

-- | The memory one evaluation may use before @l4 prove@ stops it, in megabytes,
-- unless @--max-memory-mb@ says otherwise (legalese/l4-ide#1322): a rule that
-- calls itself for ever took 5 GB in 11 seconds, well before the limit on steps
-- stopped it. As much as a solver gets. The number is assumed, not ruled.
evaluatorMemoryMB :: Int
evaluatorMemoryMB = 2048

readMemoryMB :: String -> Either String (Maybe Int)
readMemoryMB s = case reads s of
  _ | s == "none" -> Right Nothing
  [(n, "")] | n > 0 -> Right (Just n)
  _ -> Left ("expected a whole number above 0, or none, got " <> show s)

----------------------------------------------------------------------------
-- The solver (R-V6): text in, text out, behind one record
----------------------------------------------------------------------------

-- | The solvers @l4 prove@ can ask (smucclaw/l4-ide#1098).
data SolverKind = Z3 | Cvc5 | Axeyum
  deriving stock (Eq, Show)

kindName :: SolverKind -> Text
kindName = \case
  Z3 -> "z3"
  Cvc5 -> "cvc5"
  Axeyum -> "axeyum"

-- | The variable that names a solver's executable.
kindEnv :: SolverKind -> Text
kindEnv = \case
  Z3 -> "Z3_EXE"
  Cvc5 -> "CVC5_EXE"
  Axeyum -> "AXEYUM_EXE"

-- | How each solver is told to read SMT-LIB2 on standard input. cvc5 1.4.2
-- reads it so, and answers as it does given the script as a file (measured
-- 2026-11-25 on every script of the l4 prove fixtures). @--dag-thresh=0@
-- makes cvc5 print each model value in full: by default it abbreviates a
-- part that occurs twice with @let@, which 'liftModelValue' does not read,
-- so a counterexample whose two fields hold equal records was unknown. On
-- the 26 scripts of the l4 prove fixtures, the flag changes that one model
-- and no other byte of output (measured 2026-11-25).
--
-- Axeyum is told the seconds it has, a tenth less than the limit kept here.
-- It shares its time out by that: of 817 restated scripts, told nothing, it had
-- not answered 13 when it was stopped at 4 s, to which it said sat when told 3 s.
-- (Two others it proved inside the 4 s and not when told 3. Measured at
-- b7cecdf420, 2026-12-23.) The driver of experiments/axeyum also needs to know, to
-- give a proof without its certificate when that is not ready in time.
--
-- The other two are given two seconds more than the limit kept here, which so
-- decides nothing while @l4@ is there to keep it. It is for when @l4@ is ended
-- by SIGKILL, which it cannot catch ("LSP.L4.SolverProcess"): the solver then
-- stops itself (legalese/l4-ide#1275).
kindArgs :: SolverKind -> Maybe Int -> Int -> [String]
kindArgs k limit secs = case k of
  Z3 -> ["-smt2", "-in"] <> [ "-memory:" <> show mb | Just mb <- [limit] ] <> ["-T:" <> show (secs + 2)]
  Cvc5 -> ["--lang=smt2", "--dag-thresh=0", "--tlimit=" <> show ((secs + 2) * 1000)]
  Axeyum -> ["-", "--timeout-ms", show (secs * 900)] <> foldMap axeyumMemory limit

-- | How Axeyum is told the memory it may use. Its driver (experiments/axeyum) knows
-- this flag; a driver built before the flag, and Axeyum's own command at b7cecdf420,
-- refuse it, and so give no version when it is there ('openSolver').
-- What fills the memory can be the certificate of a proof already found: two
-- questions of the l4 prove fixtures were proved within 0.3 s, and making the
-- certificates took 4 GB in the second after (2026-12-24). The driver then gives
-- the proof without its certificate.
axeyumMemory :: Int -> [String]
axeyumMemory mb = ["--memory-limit-mb", show mb]

-- | The memory z3 may use, and Axeyum, in megabytes: a question that needs more
-- is unknown, "the solver ran out of memory". z3 stops itself at the limit,
-- prints @(error "out of memory")@ and exits with status 101 (measured on
-- z3 4.16.0: with `-memory:8` on a three-line script, and with `-memory:2048`
-- on the question that took z3 past 4 GB in under seven seconds, where it
-- stopped after 2.9 s at a footprint of 2,041 MB).
-- cvc5 is given no limit: no flag for one is known here (decided by Claude
-- 2026-12-04, pending Meng's review: the number, and answering unknown).
solverMemoryMB :: Int
solverMemoryMB = 2048

-- | z3 at its memory limit prints @(error "out of memory")@, on standard error
-- (and the row reads it there); on standard output is read too. Axeyum's driver
-- does the same. cvc5, when it cannot allocate, dies of @std::bad_alloc@ (status
-- 134, on standard error); that is read as running out of memory too.
outOfMemory :: Text -> Bool
outOfMemory t = Text.isInfixOf "(error \"out of memory\")" t || Text.isInfixOf "std::bad_alloc" t

memoryText :: Maybe Int -> Text
memoryText = \case
  Just mb -> "the solver ran out of memory (limit " <> tshow mb <> " MB)"
  Nothing -> "the solver ran out of memory (l4 prove gives it no limit)"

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

-- | Did the solver stop on a signal, or with a status it does not end with when
-- it has answered? Then it has not answered, whatever it printed.
-- z3 exits 1 after the @(error ...)@ it prints beside an @unsat@ (the script's
-- closing get-value has no model to read, measured on z3 4.16.0), so 0 and 1
-- are statuses of a solver that answered; 101 is its out-of-memory status, and
-- 134 and 139 are an abort and a segmentation fault. Axeyum's own command exits
-- 3 in the place of z3's 1 (measured at b7cecdf420), and the driver in
-- experiments/axeyum exits 0, or 2 or 3 having printed nothing; a Rust program
-- that panics exits 101. cvc5's are not measured, and are not read.
stoppedAbnormally :: SolverKind -> ExitCode -> Bool
stoppedAbnormally k = \case
  ExitSuccess -> False
  ExitFailure n -> case k of
    Z3 -> n < 0 || n >= 2
    Axeyum -> n < 0 || n > 3
    Cvc5 -> False

readSolverKind :: String -> Either String SolverKind
readSolverKind = \case
  "z3" -> Right Z3
  "cvc5" -> Right Cvc5
  "axeyum" -> Right Axeyum
  other -> Left ("unknown solver " <> other <> ": the solvers are z3, cvc5 and axeyum")

-- | Where a solver is: its variable first (a path that does not exist is a
-- hard failure, 'Left'), then, for z3, the one shipped beside this program,
-- then its name ('pathNames') on @PATH@ ('Right' 'Nothing' when it is in neither place).
-- The middle step is #978's (main), carried by the sync of 2026-12-19.
locateSolver :: SolverKind -> IO (Either Text (Maybe FilePath))
locateSolver k = do
  configured <- lookupEnv (Text.unpack (kindEnv k))
  case configured of
    Just p | not (null p) -> do
      ok <- doesFileExist p
      pure (if ok then Right (Just p) else Left (kindEnv k <> " is set to " <> Text.pack p <> ", which does not exist"))
    _ -> do
      shipped <- case k of
        Z3 -> besideProgram "z3"
        _ -> pure Nothing
      Right . listToMaybe . catMaybes . (shipped :) <$> traverse onPath (pathNames k)

-- | What each solver's program is called. For Axeyum, the driver that
-- experiments/axeyum builds comes first, since it says more about an answer
-- than Axeyum's own command does.
pathNames :: SolverKind -> [String]
pathNames = \case
  Axeyum -> ["l4-axeyum", "axeyum"]
  k -> [Text.unpack (kindName k)]

-- | The executable of this name in the folder that holds this program, with
-- links followed: the VS Code extension ships the z3 that l4-ide pins
-- (@etc/z3.pin@) beside @l4@, so that the l4 a link on @PATH@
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

-- | How long a solver has to say its version: long, as a first start can be
-- slow (Axeyum in WebAssembly, or a machine that is busy).
versionSeconds :: Int
versionSeconds = 60

-- | Ask the solver at this path for its version, and wrap it.
openSolver :: SolverKind -> FilePath -> IO (Either Text Solver)
openSolver k exe = do
  -- a solver that gives its version with the memory flag before it takes the flag
  withFlag <- if k == Axeyum then versionAfter (axeyumMemory solverMemoryMB) else versionAfter []
  let refused = k == Axeyum && case withFlag of
        Right (Just (_, out, _)) -> null (words out)
        _ -> False
      limit = case k of
        Z3 -> Just solverMemoryMB
        Cvc5 -> Nothing
        Axeyum | refused -> Nothing
               | otherwise -> Just solverMemoryMB
  r <- if refused then versionAfter [] else pure withFlag
  case r of
    Left (e :: IOException) -> pure (Left ("could not run " <> Text.pack exe <> ": " <> Text.pack (show e)))
    Right Nothing -> pure (Left ("could not run " <> Text.pack exe <> ": it did not answer --version within " <> Text.pack (show versionSeconds) <> " s"))
    Right (Just (_, out, _)) -> let
      version = Text.strip (Text.pack (takeWhile (/= '\n') out))
     in pure $ Right $ asked Solver
      { solverName = kindName k
      , solverVersion = case version of
          -- Axeyum's own command had no @--version@ at b7cecdf420
          "" | k == Axeyum -> "Axeyum, which did not give its version"
          v -> v
      , solverRun = \secs script -> do
          -- the time limit is the driver's, not a solver option: the script
          -- stays portable (R-V6), and killing the process is solver-agnostic
          res <- try (runSolver secs exe (kindArgs k limit secs) (Text.unpack script))
          pure case res of
            Right Nothing -> Left ("timeout after " <> Text.pack (show secs) <> "s")
            Left (e :: IOException) -> Left ("the solver failed: " <> Text.pack (show e))
            Right (Just (code, out', err'))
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
              | outOfMemory (Text.pack err') || outOfMemory (Text.pack out') -> Left (memoryText limit)
              | stoppedAbnormally k code -> Left (describeExit code err' out')
              -- Axeyum's driver gives its reason for an `unknown` on standard error
              | k == Axeyum, "unknown" `Text.isPrefixOf` Text.pack out', not (null (words err')) ->
                  Left ("the solver said unknown: " <> oneLine (Text.pack err'))
              | Text.null (Text.strip (Text.pack out')), k == Z3 || code /= ExitSuccess -> Left (describeExit code err' out')
              | otherwise -> Right (Text.pack out')
      }
 where
  versionAfter :: [String] -> IO (Either IOException (Maybe (ExitCode, String, String)))
  versionAfter flags = try (runSolver versionSeconds exe (flags <> ["--version"]) "")
  -- Axeyum settles more of these scripts when whole numbers are put over Int, so
  -- it is sent an equivalent script ("L4.Prove.Restate", which has the figures).
  asked s = case k of
    Axeyum -> restating s
    _ -> s

-- | @Z3_EXE@ first (a path that does not exist is a hard failure), then the
-- z3 beside this program ('besideProgram'), then @z3@ on @PATH@.
findZ3 :: IO (Either Text Solver)
findZ3 = locateSolver Z3 >>= \case
  Left why -> pure (Left why)
  Right Nothing -> pure (Left "no SMT solver found: set Z3_EXE or put z3 on PATH")
  Right (Just exe) -> openSolver Z3 exe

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
                                 <> " was found: set " <> kindEnv k <> " or put " <> Text.pack (concat (take 1 (pathNames k))) <> " on PATH"))
    Right (Just exe) -> openSolver k exe

-- | A solver named twice in @--solver@'s list.
twiceNamed :: [SolverKind] -> Maybe SolverKind
twiceNamed ks = listToMaybe [ k | (k, n) <- [ (k, length (filter (== k) ks)) | k <- nub ks ], n > 1 ]
----------------------------------------------------------------------------
-- Entry point
----------------------------------------------------------------------------

proveCmd :: ProveOptions -> IO ()
proveCmd opts = do
  limited <- withEvalLimits opts.proveLimits . inSafeMode =<< makeEvalConfig opts.proveFixedNow
  let evalConfig = limited {directiveMegabytesInUse = opts.proveMemory}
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
      let deps = Rules.transitiveDependencies tc
          prepared = prepare ProveInput
            { piModule = tc.module'
            , piImports = map (.module') deps
            , piEntityInfo = tc.entityInfo
            , piAllEntityInfo = tc.entityInfo <> foldMap (.entityInfo) deps
            , piInfos = tc.infos
            , piSubstitution = tc.substitution
            , piEvaluations = evals
            , piImportEnv = importEnv
            }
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
          -- Beside each goes what Axeyum is sent in its place, if Axeyum is named.
          let named r suffix = dir </> (takeBaseName opts.proveFile <> "-" <> posOf r <> suffix <> ".smt2")
              obligationTargets = [ (named r "", script) | (r, script) <- obligationScripts prepared ]
              premisesTargets = [ (named r "-premises", script) | (r, script) <- premisesScripts prepared ]
              restatedTargets =
                [ (named r (suffix <> "-axeyum-" <> Text.unpack form), restated)
                | Axeyum `elem` opts.proveSolvers
                , (suffix, scripts) <- [("", obligationScripts prepared), ("-premises", premisesScripts prepared)]
                , (r, script) <- scripts, (form, restated) <- restatements script ]
              -- the questions it is asked in where it is not settled whole, in a
              -- folder of their own, since there may be many
              partTargets =
                [ (dir </> "parts" </> (takeBaseName opts.proveFile <> "-" <> posOf r <> "-" <> twoDigits n <> suffix <> ".smt2"), text)
                | (r, scripts) <- partScripts prepared, (n, script) <- zip [1 :: Int ..] scripts
                , (suffix, text) <- ("", script) : [ ("-axeyum-" <> Text.unpack form, restated) | Axeyum `elem` opts.proveSolvers, (form, restated) <- restatements script ] ]
              twoDigits n = if n < 10 then "0" <> show n else show n
              targets = obligationTargets <> premisesTargets <> restatedTargets <> partTargets
              clashes = [ f | (f, n) <- Map.toList (Map.fromListWith (+) [ (f, 1 :: Int) | (f, _) <- targets ]), n > 1 ]
          unless (null clashes) $ do
            Text.hPutStrLn stderr ("l4 prove: two obligations would be written to the same file, so neither was written: "
                                   <> Text.intercalate ", " (map Text.pack clashes))
            exitWith (ExitFailure 1)
          unless (null partTargets) $ either cannotWrite pure =<< try (createDirectoryIfMissing True (dir </> "parts"))
          written <- for targets \(f, script) -> do
            either cannotWrite pure =<< try (Text.writeFile f script)
            pure f
          for_ written \f -> Text.putStrLn ("wrote " <> Text.pack f)
          unless (null partTargets) $ Text.putStrLn $
            tshow (length partTargets) <> " script(s) written under parts/, for what is asked in parts where it is not settled whole"
          Text.putStrLn $
            tshow (length obligationTargets) <> " obligation script(s)"
              <> (if null premisesTargets then "" else " and " <> tshow (length premisesTargets) <> " premises script(s)")
              <> " written"
              <> (if null restatedTargets then "" else ", and " <> tshow (length restatedTargets) <> " restated for axeyum")
              <> "; no solver was run"
        Nothing -> do
          mchain <- if needsSolver prepared then Just <$> resolveChain opts.proveSolvers else pure Nothing
          chain <- for mchain \case
            Left why -> do
              Text.hPutStrLn stderr ("l4 prove: " <> why)
              exitWith (ExitFailure 1)
            Right chain -> pure chain
          rows <- proveRows (ProveConfig opts.proveTimeout evalConfig sha256) chain prepared
          if opts.proveJson
            then for_ (rowsJson sha256 opts.proveFile prepared rows) \v -> BL.putStrLn (Aeson.encode v)
            else do
              solverLines <- maybe (pure []) (solverFooter rows) chain
              Text.putStr (render opts.proveFile rows prepared.prRefusedCount (crossModuleNames prepared) solverLines)
          exitWith (exitFor rows)
    _ -> exitWith (ExitFailure 1)
 where
  posOf = maybe "0-0" (\rg -> show rg.start.line <> "-" <> show rg.start.column)

-- | The SHA-256 of a script's UTF-8 text, in lower-case hexadecimal.
sha256 :: Text -> Text
sha256 t = Text.pack (show (hash (TextEnc.encodeUtf8 t) :: Digest SHA256))

tshow :: Show a => a -> Text
tshow = Text.pack . show
