-- | @l4 lts FILE [--steps] [--json] [--contract NAME]...@ — for every
-- @#TRACE@ in the file, what the contract owes after the trace's events,
-- what would discharge it, what would breach it, and the next deadline.
-- A plain list, for a reader who does not program.
--
-- This is the P2a′ list baseline of
-- @specs/todo/lexipedia-superset/LTS-VISUALISER.md@ (§1.1a, §7.2). The verb
-- is named for the view it is the first rendering of — the LTS
-- (labelled transition system) view of §2.3 — so that the picture, if
-- §7.3's gate ever lets one be built, lands on the same verb as a format
-- flag rather than as a second command a reader has to know to look for.
--
-- Every answer is the evaluator's: the list is "L4.Lts.List" over
-- "L4.Lts.WhatIf"'s replay, and this module only loads the file and
-- prints. Exits 1 on a typecheck failure or an unknown @--contract@; exits
-- 0 with a note when the file has nothing to list.
module L4.Cli.Lts
  ( LtsOptions (..)
  , ltsOptionsParser
  , ltsCmd
  ) where

import Base (catMaybes, for)
import qualified Base.Set as Set
import qualified Base.Text as Text
import qualified Data.Aeson as Aeson
import qualified Data.Aeson.Encode.Pretty as AesonPretty
import qualified Data.ByteString.Lazy.Char8 as BL
import qualified Data.Text.IO as TIO
import Options.Applicative
import System.Exit (exitFailure, exitSuccess)
import System.IO (hPutStrLn, stderr)

import qualified LSP.Core.Shake as Shake
import qualified LSP.L4.Rules as Rules
import Language.LSP.Protocol.Types (normalizedFilePathToUri)

import L4.Lts.Explore (readsNormLogRefusal)
import L4.Lts.List
import L4.Lts.WhatIf (Rig (..), Trace (..), closedInWith, tracesOf)
import L4.Print (prettyLayout)
import L4.Syntax (Module, Resolved, moduleReadsNormLog)

import L4.Cli.Common
import L4.Cli.Explore (importedModules)
import L4.EvaluateLazy (EvalConfig (..), skipLedgerDisplay)

----------------------------------------------------------------------------
-- Options
----------------------------------------------------------------------------

data LtsOptions = LtsOptions
  { ltsFile      :: FilePath
  , ltsSteps     :: Bool
  , ltsJson      :: Bool
  , ltsContracts :: [Text.Text]
  , ltsFixedNow  :: FixedNowOpt
  , ltsLimits    :: EvalLimits
  , ltsMemory    :: Maybe Int
    -- ^ @--max-memory-mb@: the most an evaluation may keep, 'Nothing' for no limit (legalese/l4-ide#1433)
  }

ltsOptionsParser :: Parser LtsOptions
ltsOptionsParser = LtsOptions
  <$> strArgument (metavar "FILE" <> help "Path to the .l4 file with #TRACE directives")
  <*> switch (long "steps" <> help "Also print the step log: what the contract did with each event, in order. Its entries are not what --max-steps counts")
  <*> switch (long "json" <> help "Print the same answers as JSON, one object per trace")
  <*> many (strOption
        ( long "contract"
        <> metavar "NAME"
        <> help "List this rule, at the top level or under a § heading, at its outset (as `#TRACE NAME AT 0 WITH` with no events) instead of the file's own #TRACE directives; repeatable"
        ))
  <*> fixedNowParser
  <*> evalLimitsParserNoting ". These steps are units of work, not the entries of the step log that --steps prints"
  <*> memoryLimitParser "Stop any one evaluation that keeps more than MB megabytes of memory, as one that works out an input that never ends does: what it was working out is listed as not tried, with the evaluator's reason, and the rest is listed; none removes the limit"

----------------------------------------------------------------------------
-- Entry point
----------------------------------------------------------------------------

ltsCmd :: LtsOptions -> IO ()
ltsCmd opts = do
  limited <- withEvalLimits opts.ltsLimits =<< makeEvalConfig opts.ltsFixedNow
  warnWithoutMemoryStatistics "l4 lts" opts.ltsMemory
  let evalConfig = limited {directiveMegabytesInUse = opts.ltsMemory}
  guardRunStop "l4 lts" evalConfig (ltsWith opts evalConfig)

-- | 'ltsCmd' under the limits its flags set (ruled by Meng 2026-11-21, extending L2).
ltsWith :: LtsOptions -> EvalConfig -> IO ()
ltsWith opts evalConfig = do
  (errs, mLoaded) <- runOneshot (skipLedgerDisplay evalConfig) opts.ltsFile \nfp -> do
    let uri = normalizedFilePathToUri nfp
    _ <- Shake.addVirtualFileFromFS nfp
    mTc <- Rules.useEvaluableTypeCheck uri
    case mTc of
      Nothing -> pure Nothing
      Just tcRes -> do
        -- The base environment is the imports' heaps, exactly as the
        -- EvaluateLazy rule assembles it; the module's own heap is built by
        -- the replay, per candidate.
        imports <- Shake.use_ Rules.GetImports uri
        deps <- Shake.uses (Shake.AttachCallStack [uri] Rules.GetLazyEvaluationDependencies) (map (.moduleUri) imports)
        let env = mconcat (fst <$> catMaybes deps)
        -- every module imported, transitively, so that a deadline naming an
        -- imported rule is held to what that rule reads, as in l4 explore
        imported <- importedModules (Set.singleton uri) (map (.moduleUri) imports)
        pure $ Just
          ( MkRig
              { rigConfig = skipLedgerDisplay evalConfig
              , rigEntityInfo = tcRes.entityInfo
              , rigEnv = env
              , rigModule = tcRes.module'
              }
          , imported )
  case mLoaded of
    Nothing -> do
      putDiagnostics errs
      hPutStrLn stderr "Type checking failed — nothing to list"
      exitFailure
    Just (rig, imported) | any moduleReadsNormLog (rig.rigModule : imported) -> do
      -- the what-if replays candidates the way the explorer does, and a read of the norm log is
      -- answered inside a run that its replay does not start: it listed "could not be tried" with
      -- a reason that was not the true one (review of #893, 2026-12-26)
      hPutStrLn stderr (Text.unpack (readsNormLogRefusal "l4 lts"))
      exitFailure
    Just (rig, imported) -> do
      (rig', traces) <- selectTraces rig opts.ltsContracts
      let closed = closedInWith imported rig'
      reports <- fmap catMaybes $ for traces \tr -> do
        mr <- reportOfWith closed rig' tr
        case mr of
          Nothing -> do
            hPutStrLn stderr ("A #TRACE produced no result and is not listed: " <> Text.unpack (prettyLayout tr.trContract))
            pure Nothing
          Just r -> pure (Just r)
      if opts.ltsJson
        then BL.putStrLn (AesonPretty.encodePretty' jsonConfig (Aeson.toJSON (map (reportJson opts.ltsSteps) reports)))
        else case reports of
          [] -> TIO.putStrLn "Nothing to list: the file has no #TRACE directive. Add one (`#TRACE c AT 0 WITH`) or name a rule with --contract."
          _  -> TIO.putStr (Text.intercalate "\n" (map (renderReport opts.ltsSteps) reports))
      exitSuccess

-- | The file's own traces, or the fresh positions asked for with
-- @--contract@. An unknown name is an error, not a silent empty list.
selectTraces :: Rig -> [Text.Text] -> IO (Rig, [Trace])
selectTraces rig [] = pure (rig, tracesOf rig.rigModule)
selectTraces rig names = go rig.rigModule [] names
  where
    go :: Module Resolved -> [Trace] -> [Text.Text] -> IO (Rig, [Trace])
    go m acc [] = pure (rig {rigModule = m}, reverse acc)
    go m acc (n : ns) = case freshTrace rig.rigEntityInfo m n of
      Left why -> do
        hPutStrLn stderr ("--contract: " <> Text.unpack why)
        exitFailure
      Right (m', tr) -> go m' (tr : acc) ns

jsonConfig :: AesonPretty.Config
jsonConfig = AesonPretty.defConfig {AesonPretty.confIndent = AesonPretty.Spaces 2, AesonPretty.confCompare = compare}
