{-# LANGUAGE OverloadedRecordDot, PatternSynonyms, TupleSections #-}
-- | Type-check a source text the way the language server does, and return the
-- checked module with the identifier of its document.
module CheckSource (checkSource, checkSourceBeside, checkSourceEvaluated) where

import Data.Foldable (for_)
import qualified Data.Text as T
import qualified Data.Text.IO as T
import System.Directory (createDirectoryIfMissing, getTemporaryDirectory)
import System.FilePath (takeDirectory, (</>))

import Language.LSP.Protocol.Types (VersionedTextDocumentIdentifier (..), fromNormalizedUri, normalizedFilePathToUri)

import L4.EvaluateLazy (EvalConfig, resolveEvalConfig)
import L4.Evaluate.ValueLazy (Environment)
import L4.EvaluateLazy.GraphVizOptions (defaultGraphVizOptions)
import L4.TracePolicy (lspDefaultPolicy)
import qualified LSP.Core.Shake as Shake
import LSP.L4.Oneshot (oneshotL4ActionAndErrors)
import LSP.L4.Rules (GetLazyEvaluationDependencies (..), TypeCheckResult, pattern TypeCheck)

-- | Check @source@ as a file called @stem.l4@. Two sources checked under different
-- stems are two documents (two URIs), as two files are.
checkSource :: String -> T.Text -> IO (VersionedTextDocumentIdentifier, TypeCheckResult)
checkSource = checkSourceBeside []

-- | 'checkSource', with other files beside it (by stem) for it to IMPORT.
checkSourceBeside :: [(String, T.Text)] -> String -> T.Text -> IO (VersionedTextDocumentIdentifier, TypeCheckResult)
checkSourceBeside others stem source = do
  tmp <- getTemporaryDirectory
  let dir = tmp </> "jl4-lsp-test-check-source"
      path = dir </> (stem <> ".l4")
  createDirectoryIfMissing True (takeDirectory path)
  for_ others \ (s, t) -> T.writeFile (dir </> (s <> ".l4")) t
  T.writeFile path source
  evalConfig <- resolveEvalConfig Nothing (lspDefaultPolicy defaultGraphVizOptions)
  (_, mRes) <- oneshotL4ActionAndErrors evalConfig path \nfp -> do
    let uri = normalizedFilePathToUri nfp
    _   <- Shake.addVirtualFileFromFS nfp
    mTc <- Shake.use TypeCheck uri
    pure $ fmap (VersionedTextDocumentIdentifier (fromNormalizedUri uri) 0,) mTc
  maybe (fail ("fixture " <> stem <> " did not type-check")) pure mRes

-- | 'checkSourceBeside', with what its rules are evaluated with: the
-- evaluation settings and the environment of the files it imports.
checkSourceEvaluated :: [(String, T.Text)] -> String -> T.Text -> IO (VersionedTextDocumentIdentifier, TypeCheckResult, EvalConfig, Environment)
checkSourceEvaluated others stem source = do
  tmp <- getTemporaryDirectory
  let dir = tmp </> "jl4-lsp-test-check-source"
      path = dir </> (stem <> ".l4")
  createDirectoryIfMissing True (takeDirectory path)
  for_ others \ (s, t) -> T.writeFile (dir </> (s <> ".l4")) t
  T.writeFile path source
  evalConfig <- resolveEvalConfig Nothing (lspDefaultPolicy defaultGraphVizOptions)
  (_, mRes) <- oneshotL4ActionAndErrors evalConfig path \nfp -> do
    let uri = normalizedFilePathToUri nfp
    _   <- Shake.addVirtualFileFromFS nfp
    mTc <- Shake.use TypeCheck uri
    mDeps <- Shake.use (Shake.AttachCallStack [uri] GetLazyEvaluationDependencies) uri
    pure $ (\ tc (env, _) -> (VersionedTextDocumentIdentifier (fromNormalizedUri uri) 0, tc, evalConfig, env)) <$> mTc <*> mDeps
  maybe (fail ("fixture " <> stem <> " did not type-check")) pure mRes
