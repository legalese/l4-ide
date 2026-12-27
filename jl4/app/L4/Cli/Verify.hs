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
import Language.LSP.Protocol.Types (normalizedFilePathToUri)

import LSP.L4.Analysis.Verify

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
    , ""
    , "A RULE THAT MAY REFUSE"
    , ""
    , "  A refusal is not a value this analysis models: a REFUSE is one more"
    , "  opaque atom, so a rule that can only refuse or be FALSE has no finding,"
    , "  and would pass for a rule with nothing wrong with it. So a rule that may"
    , "  refuse is analysed as any other, its findings are reported, and it is"
    , "  MARKED, and never reported clean: it is listed as MAY REFUSE with each"
    , "  reason, and its silence reads \"no findings where it answers\". In the JSON"
    , "  report its entry has mayRefuse and a refusals list, and summary.mayRefuse"
    , "  counts these rules."
    , ""
    , "  A rule may refuse if a REFUSE is written in it, or in a rule it calls,"
    , "  in this file or in any file it imports, directly or through another."
    , "  That is read off what is written, so a REFUSE that no input reaches"
    , "  still marks the rule. A rule that writes a date with YMD from the"
    , "  daydate library may refuse, even where the date is valid, as"
    , "  `YMD 2026 5 1' is, because YMD refuses an out-of-range month"
    , "  or day and this reads what is written; it is analysed and marked like"
    , "  any other. A rule that is not analysed and may refuse (it does not return"
    , "  BOOLEAN, it is too large, or it is written as clauses the analysis cannot"
    , "  break down) keeps the reason it was not analysed, and is marked too."
    , ""
    , "  Removing a condition can change when such a rule refuses, so a finding"
    , "  that a condition adds nothing, admits nothing new, or can be deleted, or"
    , "  that says what the rule evaluates to, holds \"where the rule answers\" and"
    , "  nowhere else."
    , ""
    , "  By default a marked rule leaves the exit status alone, so read the marks"
    , "  as well as the exit status. --fail-on-may-refuse makes a marked rule"
    , "  fail the run with exit status 2, as a finding does."
    , ""
    , "  The prelude's TBD, a placeholder for a rule not yet written, is set"
    , "  apart: a rule whose only refusal in reach is TBD is not marked, and is"
    , "  analysed with TBD as one more opaque leaf. Every decision that reaches"
    , "  TBD, analysed or not, gets a warning that names it, counted in"
    , "  summary.placeholders. A rule with another refusal in reach is marked,"
    , "  and its reasons do not list TBD. TBD is the prelude's only when the"
    , "  prelude is the copy built into l4, or one in a directory named"
    , "  jl4-core/libraries, as in a checkout of the L4 source. A copy of the"
    , "  prelude that l4 loads from another directory, such as one"
    , "  JL4_LIBRARY_PATH names, is not recognised: its TBD counts as an"
    , "  ordinary refusal, and the rule that"
    , "  reaches it is marked. A TBD of a file's own, or a REFUSE worded like the"
    , "  prelude's, is a refusal like any other."
    , ""
    , "WHAT A CLEAN RUN PROVES, AND WHAT IT DOES NOT"
    , ""
    , "  The check is PROPOSITIONAL. Each condition that is not AND, OR, NOT,"
    , "  IMPLIES or IF / BRANCH / CONSIDER over booleans is an opaque atom:"
    , "  `amount > 5000' and `amount > 1000' are unrelated, so no numeric, date"
    , "  or string contradiction is visible. Two atoms are one proposition only"
    , "  when they are the same term (--no-coalesce-atoms makes every occurrence"
    , "  its own, which can only hide findings). Findings are sound; silence is"
    , "  not a proof of consistency."
    , ""
    , "  Calls to other BOOLEAN rules, in this file or one it imports, are read"
    , "  through: the called rule's meaning is used, though findings are"
    , "  reported only at this rule's own conditions. A recursive rule, or one"
    , "  too large to read through, stays an opaque atom and is named."
    , "  WHERE and LET definitions are put in place first. A definition nested"
    , "  in a WHERE is not checked as a rule of its own; the report counts them."
    , ""
    , "  A redundant condition is looked for in the rule as written: the normal"
    , "  form the other checks read makes up clauses nobody wrote. In a guarded"
    , "  chain, only what each row's THEN, the ELSE and the OTHERWISE say is"
    , "  checked for it, not the tests. A condition in a local definition used"
    , "  more than once can be reported because another use repeats it."
    , ""
    , "  A rule whose body is the literal TRUE or FALSE is a constant, and is not"
    , "  checked. A rule that does not return BOOLEAN is skipped."
    , ""
    , "EXIT STATUS"
    , ""
    , "  0  no findings"
    , "  1  the file or an option could not be used"
    , "  2  at least one finding, or, with --fail-on-may-refuse, a rule that may"
    , "     refuse"
    ]

----------------------------------------------------------------------------
-- Options
----------------------------------------------------------------------------

data VerifyOptions = VerifyOptions
  { verifyFile      :: FilePath
  , verifyJson      :: Bool
  , verifyDecisions :: [Text]
  , verifyCoalesce  :: Bool
  , verifyMaxNodes  :: Int
  , verifyFailOnMayRefuse :: Bool
  , verifyColor     :: ColorMode
  }

verifyOptionsParser :: Parser VerifyOptions
verifyOptionsParser = VerifyOptions
  <$> strArgument (metavar "FILE" <> help "Path to the .l4 file to verify")
  <*> switch (long "json" <> help "Emit a JSON report instead of text")
  <*> many
        ( fmap Text.pack $ strOption
            ( long "decision"
           <> metavar "NAME"
           <> help "Check only this decision (repeatable; default: every BOOLEAN DECIDE)"
            )
        )
  <*> flag True False
        ( long "no-coalesce-atoms"
       <> help "Treat every occurrence of a condition as its own atom (weaker: can only hide findings)"
        )
  <*> option (eitherReader readNodes)
        ( long "max-nodes"
       <> metavar "N"
       <> value 4096
       <> showDefault
       <> help "Skip a decision whose normal form has more than N nodes"
        )
  <*> switch
        ( long "fail-on-may-refuse"
       <> help "Exit 2 if any rule may refuse (a REFUSE is in reach of it), whether or not it was analysed, as for a finding. By default a rule that may refuse is marked in the report and leaves the exit status alone"
        )
  <*> colorOption
 where
  readNodes s = case reads s of
    [(n, "")] | n > 0 -> Right n
    _ -> Left ("--max-nodes must be a positive whole number, not " <> s)


----------------------------------------------------------------------------
-- Entry point
----------------------------------------------------------------------------

verifyCmd :: VerifyOptions -> IO ()
verifyCmd opts = do
  evalConfig <- makeEvalConfig (FixedNowOpt Nothing)
  style <- if opts.verifyJson then pure plainStyle else resolveStyle opts.verifyColor
  (errs, diags, mTc) <- runOneshotWithDiagnostics evalConfig opts.verifyFile \nfp -> do
    let uri = normalizedFilePathToUri nfp
    _ <- Shake.addVirtualFileFromFS nfp
    Shake.use Rules.SuccessfulTypeCheck uri
  case mTc of
    Just tc | tc.success && not (hasBlockingError diags) -> do
      let cfg = VerifyConfig
            { decisions = opts.verifyDecisions
            , coalesceAtoms = opts.verifyCoalesce
            , maxNodes = opts.verifyMaxNodes
            , failOnMayRefuse = opts.verifyFailOnMayRefuse
            , surface = cliSurface
            }
          unknown = unknownDecisions cfg tc
      unless (null unknown) $ do
        Text.hPutStrLn stderr ("l4 verify: no decision named " <> Text.intercalate ", " unknown <> " in " <> Text.pack opts.verifyFile)
        exitWith (ExitFailure 1)
      source <- readSource opts.verifyFile
      let report = verifyModule cfg source tc
          file = Text.pack opts.verifyFile
      if opts.verifyJson
        then BSL8.putStrLn (Aeson.encode (verifyJson file report))
        else Text.putStr (verifyText style file report)
      exitWith (if verifyFails report then ExitFailure 2 else ExitSuccess)
    _ -> do
      putDiagnostics errs
      Text.hPutStrLn stderr ("l4 verify: " <> Text.pack opts.verifyFile <> " could not be checked, so nothing was verified")
      exitWith (ExitFailure 1)
