-- | @l4 verify FILE@ — drafting-consistency analysis over the boolean skeleton
-- of each @DECIDE@, using the query planner's ROBDD.
--
-- == What it looks for
--
-- Four families, all of them statements about the /propositional structure/ of
-- a @DECIDE@, none of them about arithmetic or about the world:
--
-- [@unsat@] A conjunction (the whole decision, or one nested @AND@ read in the
--   context that reaches it) that no assignment of its atoms satisfies. A
--   decision whose body is @unsat@ is TRUE for nobody. A decision whose body is
--   the literal @FALSE@ is not reported: it is listed as a constant.
--
-- [@dead-branch@] A disjunct of an @OR@ that is unsatisfiable in its context:
--   the rule reads identically with it deleted.
--
-- [@vacuous-guard@] Either the scope of a seam (@scope IMPLIES requirement@) is
--   unsatisfiable, so the rule reaches nobody; or a condition the drafter
--   wrote is already entailed by its siblings (or an alternative already
--   covered by the others), so it excludes (admits) nothing. The second kind is
--   read off the rule AS WRITTEN, not off the normal form, because the normal
--   form manufactures conjuncts nobody wrote.
--
-- [@unreachable-outcome@] One of a rule's two outcomes cannot be reached.
--
-- == How it reaches the ROBDD
--
-- @
-- Decide -> L4.Analysis.Skeleton.skeletonOf           -- AND/OR/NOT over atoms
--        -> BoolExpr Int                              -- atoms numbered by term
--        -> L4.Decision.BooleanDecisionQuery.satisfiableIn
-- @
--
-- A reduced ordered BDD is the constant @0@ node if and only if the formula is
-- unsatisfiable, so each check answers with no search. One decision's checks
-- share one BDD, in which each part of the rule is compiled once.
--
-- Carved from @unstable@, where it reads the ladder diagram. Here it reads the
-- skeleton in "L4.Analysis.Skeleton", which reads a rule as that ladder does,
-- and keys atoms by their term, so that two atoms are one proposition only when
-- they are the same term.
--
-- The analysis is "LSP.L4.Analysis.Verify", which the language server's
-- @l4/verify@ request runs too; this module is the command around it.
module L4.Cli.Verify
  ( VerifyOptions (..)
  , verifyOptionsParser
  , verifyCmd
  , propositionalBound
  ) where

import Base
import qualified Base.Text as Text
import qualified Data.Aeson as Aeson
import qualified Data.ByteString.Lazy.Char8 as BSL8
import Options.Applicative hiding (style)
import System.Exit (ExitCode (..), exitWith)

import qualified LSP.Core.Shake as Shake
import qualified LSP.L4.Rules as Rules

import LSP.L4.Analysis.Solver (lookForZ3)
import LSP.L4.Analysis.Verify

import L4.EvaluateLazy (EvalConfig (..))

import L4.Cli.Common
import L4.Cli.Style

----------------------------------------------------------------------------
-- The honest bound
----------------------------------------------------------------------------

-- | What a clean run does and does not prove: the @--help@ footer.
propositionalBound :: String
propositionalBound =
  unlines
    [ "WHAT IT FINDS"
    , ""
    , "  unsat         conditions that can never all hold at once; on a whole"
    , "                rule, a requirement nobody can meet"
    , "  dead branch   an alternative that can never hold where it stands"
    , "  vacuous       a scope nobody is in, so the rule reaches nobody"
    , "  redundant     a condition its neighbours already imply, or an"
    , "                alternative the others already cover"
    , "  unreachable   an outcome no input can reach"
    , "  never reached a case of an IF, BRANCH or CONSIDER that no input gets to,"
    , "                in a rule that returns something other than BOOLEAN"
    , ""
    , "WHAT A CLEAN RUN PROVES, AND WHAT IT DOES NOT"
    , ""
    , "  AND, OR, NOT, IMPLIES and IF / BRANCH / CONSIDER are read. Every other"
    , "  condition is TRUE or FALSE, and z3 says which of them can hold together:"
    , "  never `amount > 5000' and `amount < 1000', nor a < b, b < c and c < a."
    , "  What z3 cannot work out, such as what a text function gives, is taken to"
    , "  be possible, and so is what it gives up on: the report names the rule,"
    , "  and --effort 10 makes it try ten times as hard. Without z3 (Z3_EXE, else"
    , "  the z3 beside l4, else z3 on PATH) each condition stands alone, and the"
    , "  report says so. Two conditions are one only when they are the same term"
    , "  (--no-coalesce-atoms makes every occurrence its own, and does not ask z3,"
    , "  which can only hide findings). Findings are sound; no findings is not a"
    , "  proof of consistency."
    , ""
    , "  A REFUSE is not modelled: it is read as one more condition that can be"
    , "  TRUE or FALSE, and no finding comes of it. A rule that has a REFUSE in"
    , "  it, or in a rule it uses, is named with the reason, also where no input"
    , "  gets to it (l4 prove --all shows an input that does), and a rule that can"
    , "  answer nothing is said to never answer."
    , ""
    , "  Calls to other BOOLEAN rules, in this file or one it imports, are read"
    , "  through: the called rule's meaning is used, though findings are"
    , "  reported only at this rule's own conditions. A recursive rule, or one"
    , "  too large to read through, is one condition like any other, and is named."
    , "  WHERE and LET definitions are put in place first. A definition nested"
    , "  in a WHERE is not checked as a rule of its own; the report counts them."
    , ""
    , "  A redundant condition is looked for in the rule as written: the normal"
    , "  form the other checks read makes up clauses nobody wrote. In a guarded"
    , "  chain, only what each row's THEN, the ELSE and the OTHERWISE say is"
    , "  checked for it, not the tests. A condition used in several places, as"
    , "  one in a WHERE definition can be, is reported only if none of them needs"
    , "  it. If any one can do without it, and perhaps not all, it is called"
    , "  \"repeated\", and the rule may still need it once."
    , ""
    , "  A rule whose body is the literal TRUE or FALSE is a constant, and is not"
    , "  checked. A rule that returns something else is checked for cases"
    , "  no input gets to, and is skipped if it has none. An OTHERWISE no input"
    , "  gets to is not reported."
    , ""
    , "  It runs none of the rules it reads, so --max-open, --max-steps,"
    , "  --eval-timeout and --max-eval-memory-mb, which the other commands take,"
    , "  have nothing to bound here. They are accepted so that a script that"
    , "  passes them keeps working."
    , ""
    , "EXIT STATUS"
    , ""
    , "  0  no findings"
    , "  1  the file or an option could not be used, or part of the file has an"
    , "     error (the rest is still reported), or a rule may REFUSE and"
    , "     --fail-on-may-refuse is set"
    , "  2  at least one finding"
    ]

----------------------------------------------------------------------------
-- Options
----------------------------------------------------------------------------

-- | What @--format@ takes.
data Format = AsText | AsJson
  deriving stock (Eq)

data VerifyOptions = VerifyOptions
  { verifyFile      :: FilePath
  , verifyJson      :: Bool
  , verifyFormat    :: Maybe Format
    -- ^ @--format@, which @--json@ also says
  , verifyOutput    :: Maybe FilePath
  , verifyFailOnMayRefuse :: Bool
  , verifyFixedNow  :: FixedNowOpt
  , verifyDecisions :: [Text]
  , verifyCoalesce  :: Bool
  , verifyMaxNodes  :: Int
  , verifyEffort    :: Int
  , verifyColor     :: ColorMode
  , verifyLimits    :: EvalLimits
    -- ^ accepted and used to load the file, as the other commands take them;
    -- this command runs no rule
  }

verifyOptionsParser :: Parser VerifyOptions
verifyOptionsParser = VerifyOptions
  <$> strArgument (metavar "FILE" <> help "Path to the .l4 file to verify")
  <*> switch (long "json" <> help "Emit a JSON report instead of text; the same as --format json")
  <*> optional
        ( option formatReader
            ( long "format"
           <> metavar "FMT"
           <> help "Output format: text|json (default: text)"
            )
        )
  <*> optional
        ( strOption
            ( long "output"
           <> short 'o'
           <> metavar "FILE"
           <> help "Write to FILE instead of stdout"
            )
        )
  <*> switch
        ( long "fail-on-may-refuse"
       <> help "Exit 1 if any rule may refuse (a REFUSE is in reach of it), whether or not it was analysed. By default a rule that may refuse is marked in the report and leaves the exit status alone"
        )
  <*> fixedNowParser
  <*> many
        ( fmap Text.pack $ strOption
            ( long "decision"
           <> metavar "NAME"
           <> help "Check only this decision (repeatable; default: every one)"
            )
        )
  <*> flag True False
        ( long "no-coalesce-atoms"
       <> help "Treat every occurrence of a condition as its own atom (weaker: can only hide findings)"
        )
  <*> option (eitherReader (readPositive "--max-nodes"))
        ( long "max-nodes"
       <> metavar "N"
       <> value 4096
       <> showDefault
       <> help "Skip a decision whose normal form has more than N nodes"
        )
  <*> option (eitherReader (readPositive "--effort"))
        ( long "effort"
       <> metavar "N"
       <> value 1
       <> showDefault
       <> help "Let z3 try N times as hard before it gives up on a combination of conditions"
        )
  <*> colorOption
  <*> evalLimitsParser
 where
  formatReader = eitherReader \ input -> case Text.toLower (Text.pack input) of
    "text" -> Right AsText
    "json" -> Right AsJson
    other -> Left ("Invalid format: " <> Text.unpack other <> " (expected text|json)")
  readPositive name s = case reads s of
    [(n, "")] | n > 0 -> Right n
    _ -> Left (name <> " must be a positive whole number, not " <> s)


----------------------------------------------------------------------------
-- Entry point
----------------------------------------------------------------------------

verifyCmd :: VerifyOptions -> IO ()
verifyCmd opts = do
  evalConfig <- withEvalLimits opts.verifyLimits . (\c -> c { safeMode = True }) =<< makeEvalConfig opts.verifyFixedNow
  when (opts.verifyJson && opts.verifyFormat == Just AsText) do
    Text.hPutStrLn stderr "l4 verify: --json and --format text ask for different formats"
    exitWith (ExitFailure 1)
  let json = opts.verifyJson || opts.verifyFormat == Just AsJson
  -- a report written to a file carries no colour
  style <- if json || isJust opts.verifyOutput then pure plainStyle else resolveStyle opts.verifyColor
  let stop why = do
        Text.hPutStrLn stderr ("l4 verify: " <> why)
        exitWith (ExitFailure 1)
      file = Text.pack opts.verifyFile
      cfg = VerifyConfig
        { decisions = opts.verifyDecisions
        , coalesceAtoms = opts.verifyCoalesce
        , maxNodes = opts.verifyMaxNodes
        , effort = opts.verifyEffort
        , failOnMayRefuse = opts.verifyFailOnMayRefuse
        , surface = cliSurface
        }
  loadForAnalysis evalConfig opts.verifyFile (Shake.use Rules.TypeCheck) >>= \case
    Left errs -> do
      putDiagnostics errs
      stop (file <> " could not be checked, as it cannot be read as L4, so nothing was verified")
    Right (errs, tc) -> do
      case unknownDecisions cfg tc of
        [] -> pure ()
        unknown -> stop ("no decision named " <> Text.intercalate ", " unknown <> " in " <> file)
      source <- readSource opts.verifyFile
      solver <- lookForZ3 >>= either stop pure
      report <- verifyModule cfg solver source tc
      noteLeftOut "l4 verify" opts.verifyFile errs report.leftOut
      if json
        then do
          let bytes = Aeson.encode (verifyJson file report)
          maybe (BSL8.putStrLn bytes) (\ out -> BSL8.writeFile out (bytes <> "\n")) opts.verifyOutput
        else do
          let text = verifyText style file report
          maybe (Text.putStr text) (\ out -> Text.writeFile out text) opts.verifyOutput
      exitWith $ case (report.leftOut, mayRefuseFails report, findingCount report) of
        (_ : _, _, _) -> ExitFailure 1
        (_, True, _) -> ExitFailure 1
        (_, _, 0) -> ExitSuccess
        _ -> ExitFailure 2
