-- | What @l4 run@ asks of the rules and of the handles it writes to, checked
-- inside the process.
--
-- The rest of this suite runs the binary and sees only what it prints. Some of
-- what @l4 run@ does prints nothing. It shows the results of the file it is
-- given and of no other module, so it asks the rules to collect no trace for an
-- @#EVALTRACE@ in a module the file imports; whether they do changes only the
-- time and memory a run takes (about 1.3 GB for a rule that calls itself
-- 100,000 times). These examples build the config the way 'runCmd' does
-- ('runEvalConfig') and run the real rules under it, so they fail if
-- 'makeRunEvalConfig' stops asking.
module RunConfigSpec (spec) where

import qualified Data.ByteString as BS
import Data.Maybe (fromMaybe, isJust)
import qualified Data.Text as T
import qualified Data.Text.Encoding as TE
import System.FilePath ((</>))
import System.IO (Newline (..))
import Test.Hspec

import Language.LSP.Protocol.Types (fromNormalizedUri, getUri, normalizedFilePathToUri)

import qualified LSP.Core.Shake as Shake
import LSP.L4.Rules (EvaluateLazy (..), GetLazyEvaluationDependenciesFile (..), ImportResult (..), dependencyImports)
import L4.EvaluateLazy (EvalConfig (..), EvalDirectiveResult (..))
import L4.Limits (usualLimits)

import L4.Cli.Common (FixedNowOpt (..), TraceTextMode (..), encodeLines, runOneshotWithDiagnostics)
import L4.Cli.Run (RunOptions (..), runEvalConfig)

-- | Imports @run-evaltrace.l4@ (an @#EVAL@ and an @#EVALTRACE@) and has an
-- @#EVALTRACE@ of its own.
importer :: FilePath
importer = "tests-cli" </> "fixtures" </> "run-evaltrace-importer.l4"

runOptions :: RunOptions
runOptions = RunOptions
  { runFile = importer
  , runJsonOut = False
  , runTrace = TraceTextFull
  , runLimits = usualLimits
  , runFixedNow = FixedNowOpt Nothing
  }

-- | Run the rules over 'importer' under the config @l4 run@ builds from the
-- options, changed by @adjust@. For each directive of the file itself, then of
-- the module it imports, in file order: does it carry a trace?
tracesUnder :: (EvalConfig -> EvalConfig) -> RunOptions -> IO ([Bool], [Bool])
tracesUnder adjust opts = do
  cfg <- adjust <$> runEvalConfig opts
  (_errs, _diags, (own, theirs)) <- runOneshotWithDiagnostics cfg opts.runFile \nfp -> do
    let uri = normalizedFilePathToUri nfp
    _ <- Shake.addVirtualFileFromFS nfp
    own <- Shake.use EvaluateLazy uri
    imports <- dependencyImports uri
    let fixture = [i.moduleUri | i <- imports, "/run-evaltrace.l4" `T.isSuffixOf` getUri (fromNormalizedUri i.moduleUri)]
    theirs <- Shake.uses GetLazyEvaluationDependenciesFile fixture
    pure (fromMaybe [] own, concatMap (maybe [] snd) theirs)
  pure (map (isJust . (.trace)) own, map (isJust . (.trace)) theirs)

spec :: Spec
spec = do
  describe "the config l4 run evaluates a file under" $ do
    it "keeps no trace for an #EVALTRACE in a module the file imports, and keeps the file's own" $ do
      (own, theirs) <- tracesUnder id runOptions
      own `shouldBe` [True]
      -- the imported module's #EVAL, then its #EVALTRACE
      theirs `shouldBe` [False, False]

    -- The control: the imported #EVALTRACE does collect a trace when nothing
    -- names the file, so the example above is not passing by accident.
    it "keeps the imported module's trace once the config no longer names the file (the control)" $ do
      (_, theirs) <- tracesUnder (\cfg -> cfg {traceOnlyIn = Nothing}) runOptions
      theirs `shouldBe` [False, True]

    it "keeps no trace at all under --trace none" $ do
      (own, theirs) <- tracesUnder id runOptions {runTrace = TraceTextNone}
      own `shouldBe` [False]
      theirs `shouldBe` [False, False]

    it "keeps no trace at all under --json, which prints none" $ do
      (own, theirs) <- tracesUnder id runOptions {runJsonOut = True}
      own `shouldBe` [False]
      theirs `shouldBe` [False, False]

  -- On Windows the standard handles write each newline as CR LF, and so must
  -- what @l4@ writes as bytes itself ('hPutLines').
  describe "encodeLines" $ do
    it "writes each newline as CR LF for CRLF, inside a line and after it" $
      encodeLines CRLF ["a\nb", "", "ü"] `shouldBe` TE.encodeUtf8 "a\r\nb\r\n\r\nü\r\n"

    it "writes each newline as LF for LF" $
      encodeLines LF ["a\nb", "", "ü"] `shouldBe` TE.encodeUtf8 "a\nb\n\nü\n"

    it "puts a CR before every LF of a long text" $ do
      let line = T.replicate 3001 "x"
          bytes = encodeLines CRLF (replicate 40 (T.intercalate "\n" (replicate 9 line)))
          lfs = BS.elemIndices 10 bytes
      length lfs `shouldBe` 40 * 9
      all (\i -> i > 0 && BS.index bytes (i - 1) == 13) lfs `shouldBe` True
