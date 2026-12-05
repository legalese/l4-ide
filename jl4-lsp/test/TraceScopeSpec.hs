-- | @l4 run@ shows the directives of its entry file and of no other module, so
-- it asks the rules to collect traces for that file alone ('traceOnlyIn'). A
-- trace costs time and memory in proportion to the work a directive does, and
-- one collected for an imported module's @#EVALTRACE@ was thrown away.
--
-- These examples ask whether a directive HAS a trace, which does not depend on
-- how fast the machine is. The first of them is the control: with the field
-- left at its default the imported module's @#EVALTRACE@ does collect one, so
-- the other two would not pass if the policy had stopped applying anywhere.
module TraceScopeSpec (spec) where

import Data.Maybe (fromMaybe, isJust)
import qualified Data.Text as T
import System.FilePath ((<.>), (</>))

import Language.LSP.Protocol.Types (normalizedFilePathToUri)

import L4.EvaluateLazy (EvalConfig (..), EvalDirectiveResult (..), resolveEvalConfig)
import L4.EvaluateLazy.GraphVizOptions (defaultGraphVizOptions)
import L4.TracePolicy (lspDefaultPolicy)
import LSP.Core.Types.Location (normalizeFilePath)
import qualified LSP.Core.Shake as Shake
import LSP.L4.Oneshot (oneshotL4ActionAndDiagnostics)
import LSP.L4.Rules (EvaluateLazy (..), GetLazyEvaluationDependenciesFile (..))

import ImportOnceSpec (fun, withTree)
import Test.Hspec

-- | For each directive of the entry file, then of the module it imports, in
-- file order: does it carry a trace?
tracesCollected :: Maybe Bool -> IO ([Bool], [Bool])
tracesCollected scoped = withTree "trace-scope" files \dir -> do
  let entry = dir </> "tentry" <.> "l4"
      entryUri = normalizedFilePathToUri (normalizeFilePath entry)
      libUri = normalizedFilePathToUri (normalizeFilePath (dir </> "tlib" <.> "l4"))
  cfg0 <- resolveEvalConfig Nothing (lspDefaultPolicy defaultGraphVizOptions)
  let cfg = case scoped of
        Just True -> cfg0 {traceOnlyIn = Just entryUri}
        _ -> cfg0
  (_logs, _diags, (entryResults, libResults)) <- oneshotL4ActionAndDiagnostics cfg entry \nfp -> do
    let uri = normalizedFilePathToUri nfp
    _ <- Shake.addVirtualFileFromFS nfp
    ours <- Shake.use EvaluateLazy uri
    theirs <- Shake.use GetLazyEvaluationDependenciesFile libUri
    pure (fromMaybe [] ours, maybe [] snd theirs)
  pure (map (isJust . (.trace)) entryResults, map (isJust . (.trace)) libResults)
 where
  files =
    [ ("tlib", fun "twice" "x PLUS x" <> "#EVALTRACE twice 3\n")
    , ("tentry", "IMPORT tlib\n\n" <> fun "thrice" "x PLUS x PLUS x" <> T.unlines ["#EVALTRACE thrice 3", "#EVAL thrice 3"])
    ]

spec :: Spec
spec = describe "an #EVALTRACE in a module the entry file imports" $ do
  it "collects a trace when the config does not name an entry module (the control)" $ do
    (entryTraces, libTraces) <- tracesCollected Nothing
    -- #EVALTRACE, then #EVAL, which never collects one under this policy
    entryTraces `shouldBe` [True, False]
    libTraces `shouldBe` [True]

  it "collects none when the config names the entry module" $ do
    (_, libTraces) <- tracesCollected (Just True)
    libTraces `shouldBe` [False]

  it "leaves the entry file's own #EVALTRACE as it was" $ do
    (entryTraces, _) <- tracesCollected (Just True)
    entryTraces `shouldBe` [True, False]
