-- | @l4 ontology FILE@ — the ontology of an L4 file and the files it imports,
-- as JSON: its types, and the actors of its PARTY clauses with their events.
-- It is what the Ontology view in VS Code and the web editor draws.
--
-- Output goes to stdout; redirect with @>@. Exits 1 on typecheck failure.
module L4.Cli.Ontology
  ( OntologyOptions(..)
  , ontologyOptionsParser
  , ontologyCmd
  ) where

import qualified Data.Aeson.Encode.Pretty as Aeson
import qualified Data.ByteString.Lazy.Char8 as BSL
import Options.Applicative
import System.Exit (exitFailure)
import System.IO (hPutStrLn, stderr)

import qualified LSP.Core.Shake as Shake
import qualified LSP.L4.Rules as Rules
import qualified L4.Ontology as Ontology
import Language.LSP.Protocol.Types (normalizedFilePathToUri)

import L4.Cli.Common

newtype OntologyOptions = OntologyOptions
  { ontologyFile :: FilePath
  }

ontologyOptionsParser :: Parser OntologyOptions
ontologyOptionsParser = OntologyOptions
  <$> strArgument (metavar "FILE" <> help "Path to the .l4 file")

ontologyCmd :: OntologyOptions -> IO ()
ontologyCmd opts = do
  evalConfig <- makeEvalConfig (FixedNowOpt Nothing)
  (errs, mTc) <- runOneshot evalConfig opts.ontologyFile \nfp -> do
    let uri = normalizedFilePathToUri nfp
    _ <- Shake.addVirtualFileFromFS nfp
    Shake.use Rules.SuccessfulTypeCheck uri
  case mTc of
    Just tcRes | tcRes.success ->
      BSL.putStrLn (Aeson.encodePretty (Ontology.extractOntology (Rules.ontologyModules tcRes)))
    _ -> do
      putDiagnostics errs
      hPutStrLn stderr "Type checking failed — cannot extract the ontology"
      exitFailure
