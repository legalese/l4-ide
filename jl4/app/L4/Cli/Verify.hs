-- | @l4 verify FILE@ — drafting-consistency analysis over the boolean decision
-- skeleton, using the query planner's ROBDD.
--
-- This module is the command: its options, its limit flags, and reading the
-- file and printing the report. The analysis, and the two reports it makes
-- (text and JSON), are "LSP.L4.Analysis.Verify", which the language server's
-- @l4/verify@ request runs too (decided by Claude 2026-12-26, pending Meng's
-- review): see there for what it looks for and how it reaches the ROBDD.
module L4.Cli.Verify
  ( VerifyOptions (..)
  , VerifyFormat (..)
  , verifyOptionsParser
  , verifyCmd
  , propositionalBound
  , verifyLimitsNote
  ) where

import Base
import qualified Base.Text as Text
import qualified Data.Aeson as Aeson
import qualified Data.ByteString.Lazy.Char8 as BSL8
import Options.Applicative
import System.Exit (ExitCode (..), exitSuccess, exitWith)

import qualified LSP.Core.Shake as Shake
import qualified LSP.L4.Rules as Rules
import Language.LSP.Protocol.Types (filePathToUri, normalizedFilePathToUri)

import LSP.L4.Analysis.Report (cliSurface)
import LSP.L4.Analysis.Verify

import L4.Cli.Common
import L4.Cli.Prove (inSafeMode)
import L4.EvaluateLazy (EvalConfig)

----------------------------------------------------------------------------
-- The limit flags
----------------------------------------------------------------------------

-- | The @--help@ footer's note on the four limit flags (decided by Claude
-- 2026-11-21, pending Meng's review). The command takes them, as every command
-- that evaluates does (ruled by Meng 2026-11-21, extending L2), but it only type-checks and reads
-- the ladder: nothing here applies a function, so no count can fire.
verifyLimitsNote :: String
verifyLimitsNote =
  unlines
    [ "THE LIMIT FLAGS"
    , ""
    , "  --max-open, --max-steps, --eval-timeout and --max-eval-memory-mb are"
    , "  accepted here as on the l4 commands that work out values, but they"
    , "  never stop anything here: this command reads each rule's AND/OR"
    , "  shape and works out no values."
    ]

----------------------------------------------------------------------------
-- Options
----------------------------------------------------------------------------

data VerifyFormat = VfText | VfJson
  deriving (Eq, Show)

data VerifyOptions = VerifyOptions
  { verifyFile      :: FilePath
  , verifyFormat    :: VerifyFormat
  , verifyOutput    :: Maybe FilePath
  , verifyDecisions :: [Text]
  , verifyCoalesce  :: Bool
  , verifyMaxNodes  :: Int
  , verifyFailOnMayRefuse :: Bool
  -- ^ @--fail-on-may-refuse@: a rule that may refuse fails the run, with exit
  -- status 1, as a finding does (the option's name decided by Claude 2026-12-26,
  -- pending Meng's review; that there is a switch is REFUSES D, accepted by Meng
  -- 2026-12-26)
  , verifyFixedNow  :: FixedNowOpt
  , verifyLimits    :: EvalLimits
  }

verifyFormatReader :: ReadM VerifyFormat
verifyFormatReader = eitherReader \input ->
  case Text.toLower (Text.pack input) of
    "text" -> Right VfText
    "json" -> Right VfJson
    other  -> Left $ "Invalid format: " <> Text.unpack other <> " (expected text|json)"

verifyOptionsParser :: Parser VerifyOptions
verifyOptionsParser = VerifyOptions
  <$> strArgument (metavar "FILE" <> help "Path to the .l4 file to verify")
  <*> option verifyFormatReader
        ( long "format"
       <> metavar "FMT"
       <> value VfText
       <> showDefaultWith (const "text")
       <> help "Output format: text|json"
        )
  <*> optional
        ( strOption
            ( long "output"
           <> short 'o'
           <> metavar "FILE"
           <> help "Write to FILE instead of stdout"
            )
        )
  <*> many
        ( fmap Text.pack $ strOption
            ( long "decision"
           <> metavar "NAME"
           <> help "Analyse only this decision (repeatable; default: every boolean DECIDE)"
            )
        )
  <*> flag True False
        ( long "no-coalesce-atoms"
       <> help "Treat every leaf OCCURRENCE as its own variable instead of merging identical leaves by atomId. Strictly weaker; see the bound printed below"
        )
  -- A bound below 1 refuses every rule, and the size is told before anything
  -- else ('analyseDecide'), so it would hide every other reason a rule is not
  -- analysed. The editor's request refuses it too ('verifyConfigFrom').
  <*> option maxNodesReader
        ( long "max-nodes"
       <> metavar "N"
       <> value 4096
       <> showDefault
       <> help "Skip a decision whose ladder exceeds N nodes (N at least 1). The AND/OR normal form is exponential in the width of a disjunction of conjunctions, so this is a refusal, not a tuning knob"
        )
  <*> switch
        ( long "fail-on-may-refuse"
       <> help "Exit 1 if any rule may refuse (a REFUSE is in reach of it), whether or not it was analysed, as for a finding. By default a rule that may refuse is marked in the report and leaves the exit status alone"
        )
  <*> fixedNowParser
  <*> evalLimitsParser
  where
    maxNodesReader = eitherReader \ input -> case reads input of
      [(n, "")] | n > (0 :: Int) -> Right n
      _ -> Left ("expected a whole number above 0, got " <> show input)


----------------------------------------------------------------------------
-- Entry point
----------------------------------------------------------------------------

verifyCmd :: VerifyOptions -> IO ()
verifyCmd opts = do
  evalConfig <- withEvalLimits opts.verifyLimits . inSafeMode =<< makeEvalConfig opts.verifyFixedNow
  guardRunStop "l4 verify" evalConfig (verifyWith opts evalConfig)

-- | 'verifyCmd' under the limits its flags set (ruled by Meng 2026-11-21, extending L2).
verifyWith :: VerifyOptions -> EvalConfig -> IO ()
verifyWith opts evalConfig = do
  (errs, diags, mTc) <- runOneshotWithDiagnostics evalConfig opts.verifyFile \nfp -> do
    let uri = normalizedFilePathToUri nfp
    _ <- Shake.addVirtualFileFromFS nfp
    Shake.use Rules.SuccessfulTypeCheck uri

  case mTc of
    Nothing -> do
      putDiagnostics errs
      exitWith (ExitFailure 1)
    Just tc -> do
      refuseUnlessClosureChecks "l4 verify" diags
      putDiagnostics errs
      let cfg = VerifyConfig
            { decisions = opts.verifyDecisions
            , coalesceAtoms = opts.verifyCoalesce
            , maxNodes = opts.verifyMaxNodes
            , failOnMayRefuse = opts.verifyFailOnMayRefuse
            , surface = cliSurface
            }
      -- A --decision that names no decision of the file is an error, as in
      -- l4 coverage: it used to print an empty report and exit 0 (from main's
      -- #938).
      let unknownNames = unknownDecisions cfg tc
      unless (null unknownNames) $ do
        hPutStrLn stderr ("l4 verify: no decision named " <> Text.unpack (Text.intercalate ", " unknownNames)
                          <> " in " <> opts.verifyFile)
        exitWith (ExitFailure 1)
      let report = verifyModule cfg (filePathToUri opts.verifyFile) tc
          file = Text.pack opts.verifyFile
      emit opts case opts.verifyFormat of
        VfJson -> Left (Aeson.encode (verifyJson file report))
        VfText -> Right (verifyText file report)
      if verifyFails report then exitWith (ExitFailure 1) else exitSuccess

emit :: VerifyOptions -> Either BSL8.ByteString Text -> IO ()
emit opts = \case
  Left bytes -> case opts.verifyOutput of
    Just f  -> BSL8.writeFile f (bytes <> "\n")
    Nothing -> BSL8.putStrLn bytes
  Right txt -> case opts.verifyOutput of
    Just f  -> Text.writeFile f txt
    Nothing -> Text.putStr txt
