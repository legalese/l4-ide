-- | @l4 check FILE...@ — fast typecheck without evaluating @#EVAL@ directives.
--
-- Intended for CI lint, pre-commit hooks, and editor "is this valid?"
-- checks. Skips the `EvaluateLazy` Shake rule entirely, so files with
-- expensive @#EVAL@ bodies still check in milliseconds. Given several files,
-- it checks a module that several of them import once ('overSeveralFiles').
module L4.Cli.Check
  ( CheckOptions(..)
  , checkOptionsParser
  , checkCmd
  ) where

import qualified Data.Aeson as Aeson
import qualified Data.Aeson.Key as Key
import qualified Data.ByteString.Lazy.Char8 as BSL8
import Data.List.NonEmpty (NonEmpty (..))
import Base.Text (Text)
import qualified Base.Text as Text
import Options.Applicative
import System.Exit (exitFailure, exitSuccess)
import System.IO (stderr)

import Development.IDE.Graph (Action)
import qualified LSP.Core.Shake as Shake
import qualified LSP.L4.Rules as Rules
import Language.LSP.Protocol.Types (NormalizedFilePath, normalizedFilePathToUri)

import L4.Cli.Common

----------------------------------------------------------------------------
-- Options
----------------------------------------------------------------------------

data CheckOptions = CheckOptions
  { checkFiles    :: NonEmpty FilePath
  , checkJsonOut  :: Bool
  , checkMemory   :: Int
    -- ^ @--max-memory@
  , checkFixedNow :: FixedNowOpt
  }

checkOptionsParser :: Parser CheckOptions
checkOptionsParser = CheckOptions
  <$> filesParser "Path to the .l4 file to typecheck. Give several to check them in one run, which checks a module that several of them import once"
  <*> switch (long "json" <> help "Emit a JSON envelope instead of human text; with several files, one envelope a line")
  <*> maxMemoryOption
  <*> fixedNowParser

----------------------------------------------------------------------------
-- Entry point
----------------------------------------------------------------------------

checkCmd :: CheckOptions -> IO ()
checkCmd opts = do
  evalConfig <- withMaxMemory opts.checkMemory False <$> makeEvalConfig opts.checkFixedNow
  case opts.checkFiles of
    file :| [] -> do
      run <- runOneshotWithDiagnostics evalConfig file checkFile
      passed <- report file run
      if passed then exitSuccess else exitFailure
    files ->
      overSeveralFiles "l4 check" opts.checkJsonOut evalConfig files checkFile report \ file why ->
        if opts.checkJsonOut
          then putEnvelope file False [why]
          else Text.hPutStrLn stderr why
  where
    report = reportCheck opts.checkJsonOut

-- | What @l4 check@ asks of the pipeline about one file.
checkFile :: NormalizedFilePath -> Action (Maybe Rules.TypeCheckResult)
checkFile nfp = do
  let uri = normalizedFilePathToUri nfp
  _ <- Shake.addVirtualFileFromFS nfp
  -- The export check warns about an @export that cannot be deployed. It is a
  -- rule of its own, not part of the typecheck, so it is asked for here.
  _ <- Shake.use Rules.ExportCheck uri
  Shake.use Rules.SuccessfulTypeCheck uri

-- | Print what checking one file found, and say whether it passed.
reportCheck :: Bool -> FilePath -> FileRun (Maybe Rules.TypeCheckResult) -> IO Bool
reportCheck jsonOut file (errs, diags, mTc) = do
  let typecheckOk = case mTc of
        Just tc | tc.success -> True
        _                    -> False
      -- The entry file's own typecheck can look successful even when the
      -- import closure is broken (e.g. a 2-/3-module import cycle, whose
      -- engine error attaches to a transitively-imported file). So also
      -- require that no blocking (non-#EVAL) Error diagnostic was produced
      -- anywhere in the closure.
      overallOk = typecheckOk && not (hasBlockingError diags)

  if jsonOut
    then putEnvelope file overallOk errs
    else do
      putDiagnostics errs
      if overallOk
        then Text.putStrLn "Check succeeded."
        else
          -- Failed typecheck with no captured diagnostics: make sure the
          -- user sees *something* before we exit non-zero.
          case errs of
            [] -> Text.hPutStrLn stderr "Check failed (file may be empty, unparseable, or not found)"
            _  -> pure ()
  pure overallOk

-- | The @--json@ object of one file.
putEnvelope :: FilePath -> Bool -> [Text] -> IO ()
putEnvelope file ok errs =
  BSL8.putStrLn $ Aeson.encode $ Aeson.object
    [ Key.fromString "file"        Aeson..= file
    , Key.fromString "ok"          Aeson..= ok
    , Key.fromString "diagnostics" Aeson..= diagnosticsToJson errs
    ]
