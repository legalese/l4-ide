module Main where

import Base.Text (Text)
import qualified Base.Text as Text
import qualified Data.Aeson.Encode.Pretty as AesonPretty
import qualified Data.ByteString.Lazy.Char8 as BL
import qualified Data.List as List
import Data.Maybe (fromMaybe)
import GHC.IO.Encoding (setLocaleEncoding, utf8)
import Language.LSP.Protocol.Types (normalizedFilePathToUri, toNormalizedFilePath)
import Options.Applicative
import System.Directory (getCurrentDirectory)
import System.Exit (ExitCode (..), exitWith)
import System.IO (hPutStrLn, hSetEncoding, stderr, stdin, stdout)

import qualified LSP.Core.Shake as Shake
import qualified LSP.L4.Rules as Rules
import LSP.L4.Oneshot (oneshotL4Action)
import LSP.Logger

import L4.EvaluateLazy (resolveEvalConfig)
import L4.TracePolicy (apiDefaultPolicy)
import L4.Export (ExportedFunction (..), getExportedFunctions, prettyExportError, refusalsOf)
import qualified L4.Export.Shape as Shape
import L4.JsonSchema (RefusalKind (..), SchemaRefusal (..), danglingRefs, generateJsonSchema, schemaContextFor)

data Options = MkOptions
  { file :: !FilePath
  , functionName :: !(Maybe Text)
  , output :: !(Maybe FilePath)
  }

optionsParser :: Parser Options
optionsParser =
  MkOptions
    <$> strArgument (metavar "L4FILE" <> help "L4 source file to generate schema from")
    <*> optional (strOption (long "function" <> short 'f' <> metavar "NAME" <> help "Specific exported function to generate schema for"))
    <*> optional (strOption (long "output" <> short 'o' <> metavar "FILE" <> help "Output file (stdout if omitted)"))

optionsConfig :: ParserInfo Options
optionsConfig =
  info
    (helper <*> optionsParser)
    ( fullDesc
        <> progDesc "Generate JSON Schema from an L4 program's exported functions"
        <> header "jl4-schema - JSON Schema generator for L4"
    )

main :: IO ()
main = do
  -- As `l4` does (jl4/app/L4/Cli/Main.hs): the runtime opens the standard handles, and
  -- reads a file, in the encoding of the locale, so under a C or POSIX locale a
  -- `ß` or a `§` in a type's name, or in a file name, would stop the refusal
  -- that names it from printing, or the module from being read. A refusal is
  -- what this tool says; it must be able to say any name.
  setLocaleEncoding utf8
  hSetEncoding stdin utf8
  hSetEncoding stdout utf8
  hSetEncoding stderr utf8
  options <- execParser optionsConfig
  curDir <- getCurrentDirectory
  recorder <- cmapWithPrio pretty <$> makeDefaultStderrRecorder Nothing
  evalConfig <- resolveEvalConfig Nothing apiDefaultPolicy

  result <- oneshotL4Action recorder evalConfig curDir \_ -> do
    let nfp = toNormalizedFilePath options.file
        uri = normalizedFilePathToUri nfp
    _ <- Shake.addVirtualFileFromFS nfp
    -- A file whose imports were not all found, or do not all check, is refused as
    -- `l4 check` refuses it (legalese/l4-ide#1485).
    mtc <- Rules.useCheckedTypeCheck uri
    case mtc of
      Nothing -> pure Nothing
      Just tcRes
        | not tcRes.success -> pure Nothing
        | otherwise -> do
            exportErrs <- Shake.use Rules.ExportCheck uri
            -- What the check reads types from, so the schema is the shape it gives.
            let declares = foldMap (Shape.moduleDeclares . (.module')) (tcRes : Rules.transitiveDependencies tcRes)
                env = Shape.shapeEnvFromDeclares declares tcRes.entityInfo
            pure $ Just (tcRes, env, fromMaybe [] exportErrs)

  case result of
    Nothing -> do
      hPutStrLn stderr "Error: Failed to parse or typecheck L4 file"
      exitWith (ExitFailure 1)
    Just (tcRes, env, exportErrs) -> do
      let exports = getExportedFunctions tcRes.module'
      if null exports
        then do
          hPutStrLn stderr "Error: No @export annotations found in file"
          exitWith (ExitFailure 2)
        else do
          let selectedExport = selectExport options.functionName exports
          case selectedExport of
            Nothing -> do
              hPutStrLn stderr $ "Error: Export not found: " <> maybe "(default)" Text.unpack options.functionName
              hPutStrLn stderr $ "Available exports: " <> List.intercalate ", " (map (Text.unpack . (.exportName)) exports)
              exitWith (ExitFailure 2)
            -- What the check refuses is not published, so it has no schema.
            Just export | refused@(_ : _) <- refusalsOf exportErrs export -> do
              mapM_ (hPutStrLn stderr . Text.unpack) (concatMap prettyExportError refused)
              exitWith (ExitFailure 1)
            Just export -> do
              -- Every declaration of the module and of everything it imports,
              -- keyed by the unique of its name (L4.JsonSchema.schemaContextFor),
              -- for a refusal of two types of one name; the JSON forms are the
              -- ones the export check gives ('env').
              let ctx = schemaContextFor tcRes.module' (map (.module') (Rules.transitiveDependencies tcRes))
              case generateJsonSchema ctx env export of
                Left refusal -> case refusal.kind of
                  Refused -> do
                    -- 3: the schema was refused, and the message says why.
                    hPutStrLn stderr $ "Error: " <> Text.unpack refusal.message
                    exitWith (ExitFailure 3)
                  Internal -> do
                    -- 4: the generator reached a state it is built not to
                    -- reach. It is its own bug, and must not pass for a
                    -- refusal of the file.
                    hPutStrLn stderr $ "Internal error: " <> Text.unpack refusal.message
                    exitWith (ExitFailure 4)
                Right schema
                  | not (null (danglingRefs schema)) -> do
                      -- 4, again: a reference with no definition behind it. The
                      -- generator is not meant to be able to write one, so this
                      -- is its own bug, and it must not pass for a schema.
                      hPutStrLn stderr "Internal error: the schema has references with no definition:"
                      mapM_ (hPutStrLn stderr . ("  " <>) . Text.unpack) (danglingRefs schema)
                      exitWith (ExitFailure 4)
                  | otherwise -> do
                      let jsonOutput = AesonPretty.encodePretty schema
                      case options.output of
                        Nothing -> BL.putStrLn jsonOutput
                        Just outFile -> BL.writeFile outFile jsonOutput

selectExport :: Maybe Text -> [ExportedFunction] -> Maybe ExportedFunction
selectExport Nothing exports =
  case List.find (.exportIsDefault) exports of
    Just e -> Just e
    Nothing -> case exports of
      [] -> Nothing
      (x : _) -> Just x
selectExport (Just name) exports =
  List.find (\e -> e.exportName == name) exports

data Log = IdeLog Rules.Log

instance Pretty Log where
  pretty (IdeLog l) = "Ide:" <+> pretty l
