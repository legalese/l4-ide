{-# LANGUAGE ExplicitNamespaces #-}
{-# LANGUAGE OverloadedStrings #-}
{-# LANGUAGE OverloadedRecordDot #-}
{-# LANGUAGE PatternSynonyms #-}
{-# LANGUAGE TupleSections #-}

-- | What the editor sees when an IMPORT has a folder in front of the module
-- name, as in IMPORT `rules/helpers` (smucclaw/l4-ide#1036): the folder is
-- dropped and the module is looked for by its name alone, which until
-- 2026-12-04 happened with no diagnostic at all. Now a Warning on the IMPORT
-- line says so. Decided by Claude 2026-12-04, pending Meng's review.
--
-- These run the real Shake rules, as the language server does, on files in a
-- scratch folder, with JL4_LIBRARY_PATH unset and an empty XDG store, as
-- "SkippedVariantDiagnosticSpec" does.
module FolderIgnoredDiagnosticSpec (spec) where

import Control.Exception (bracket)
import Control.Monad (forM_)
import qualified Data.Text as T
import qualified Data.Text.IO as T
import System.Directory (createDirectoryIfMissing, getTemporaryDirectory, removePathForcibly)
import System.Environment (lookupEnv, setEnv, unsetEnv)
import System.FilePath (takeDirectory, (</>))

import Language.LSP.Protocol.Types
  ( CodeDescription (..)
  , Diagnostic (..)
  , DiagnosticSeverity (..)
  , Position (..)
  , Range (..)
  , Uri (..)
  , normalizedFilePathToUri
  , type (|?) (..)
  )

import L4.EvaluateLazy (resolveEvalConfig)
import L4.EvaluateLazy.GraphVizOptions (defaultGraphVizOptions)
import L4.TracePolicy (lspDefaultPolicy)
import qualified LSP.Core.Shake as Shake
import LSP.Core.Types.Diagnostics (FileDiagnostic (..))
import LSP.L4.Oneshot (oneshotL4ActionAndDiagnostics)
import LSP.L4.Rules (pattern TypeCheck)

import Test.Hspec

-- | Check @main.l4@ in a fresh folder holding @files@, which may sit in
-- subfolders, and hand back every diagnostic published.
diagnosticsOf :: String -> [(FilePath, T.Text)] -> IO [Diagnostic]
diagnosticsOf name files = do
  tmp <- getTemporaryDirectory
  let dir = tmp </> "jl4-folder-ignored-spec" </> name
      xdg = tmp </> "jl4-folder-ignored-spec" </> "xdg-empty"
  removePathForcibly dir
  createDirectoryIfMissing True dir
  createDirectoryIfMissing True xdg
  forM_ files $ \ (f, body) -> do
    createDirectoryIfMissing True (takeDirectory (dir </> f))
    T.writeFile (dir </> f) body
  withEnv [("JL4_LIBRARY_PATH", Nothing), ("XDG_DATA_HOME", Just xdg)] $ do
    evalConfig <- resolveEvalConfig Nothing (lspDefaultPolicy defaultGraphVizOptions)
    (_, diags, _) <- oneshotL4ActionAndDiagnostics evalConfig (dir </> "main.l4") \nfp -> do
      let uri = normalizedFilePathToUri nfp
      _ <- Shake.addVirtualFileFromFS nfp
      Shake.use TypeCheck uri
    pure [ d | FileDiagnostic{fdLspDiagnostic = d} <- diags ]

-- | Run with these variables set or unset, restoring them afterwards.
withEnv :: [(String, Maybe String)] -> IO a -> IO a
withEnv vars act = bracket save restore (const (mapM_ set vars >> act))
  where
    save = traverse (\ (k, _) -> (k,) <$> lookupEnv k) vars
    restore = mapM_ set
    set (k, v) = maybe (unsetEnv k) (setEnv k) v

warnings, errors :: [Diagnostic] -> [Diagnostic]
warnings ds = [ d | d <- ds, d._severity == Just DiagnosticSeverity_Warning ]
errors ds = [ d | d <- ds, d._severity == Just DiagnosticSeverity_Error ]

-- | The warning's text for IMPORT `rules/helpers`.
helpersWarning :: T.Text
helpersWarning = T.unlines
  [ "This IMPORT is read as `helpers`: L4 ignores the folder `rules` in front of the module name, and looks for `helpers` where it looks for any module."
  , "Importing from a folder is not built yet."
  , "Write the IMPORT with the module name alone, `helpers`, and keep `helpers.l4` in the project's root folder or beside the importing file."
  ]

-- | The one warning in @ds@, with its stable code, link and range; fails on
-- none or on more than one.
theWarning :: [Diagnostic] -> IO Diagnostic
theWarning ds = case warnings ds of
  [d] -> do
    d._code `shouldBe` Just (InR "import/folder-ignored")
    d._codeDescription `shouldBe`
      Just CodeDescription { _href = Uri "https://legalese.com/l4/reference/errors#import-folder-ignored" }
    d._source `shouldBe` Just "import"
    pure d
  other -> expectationFailure ("expected exactly one warning, got " <> show (map (._message) other)) >> fail "unreachable"

spec :: Spec
spec = describe "a folder in front of a module name in an IMPORT (#1036)" $ do
  -- The flat upload: the file sits beside main.l4, not in the folder the
  -- IMPORT names. It still checks, with the warning.
  it "is a Warning on the IMPORT line when the module is found beside the file" $ do
    ds <- diagnosticsOf "flat"
      [ ("helpers.l4", "DECIDE helperMarker IS 1\n")
      , ("main.l4", "IMPORT `rules/helpers`\n#EVAL helperMarker\n")
      ]
    d <- theWarning ds
    d._message `shouldBe` helpersWarning
    d._range `shouldBe` Range (Position 0 0) (Position 0 22)
    map (._message) (errors ds) `shouldBe` []

  -- The case the warning exists for: the IMPORT names the file in the
  -- folder, and gets the other one, with nothing else said.
  it "is raised when a file of that name sits both beside the file and in the folder" $ do
    ds <- diagnosticsOf "both"
      [ ("helpers.l4", "DECIDE helperMarker IS 1\n")
      , ("rules/helpers.l4", "DECIDE helperMarker IS 2\n")
      , ("main.l4", "IMPORT `rules/helpers`\n#EVAL helperMarker\n")
      ]
    d <- theWarning ds
    d._message `shouldBe` helpersWarning
    map (._message) (errors ds) `shouldBe` []

  -- The file is only in the folder: the shortened name finds nothing, and
  -- the not-found error is the one it always was, beside the warning.
  it "is raised beside the not-found error when the module is only in the folder" $ do
    ds <- diagnosticsOf "only-in-folder"
      [ ("rules/helpers.l4", "DECIDE helperMarker IS 2\n")
      , ("main.l4", "IMPORT `rules/helpers`\n")
      ]
    d <- theWarning ds
    d._message `shouldBe` helpersWarning
    case errors ds of
      [e] -> T.lines e._message `shouldSatisfy` \ ls -> take 1 ls == ["I could not find a module with this name: helpers"]
      other -> expectationFailure ("expected exactly one error, got " <> show (map (._message) other))

  it "names the whole folder when it has several levels" $ do
    ds <- diagnosticsOf "deep"
      [ ("helpers.l4", "DECIDE helperMarker IS 1\n")
      , ("main.l4", "IMPORT `../shared/rules/helpers`\n#EVAL helperMarker\n")
      ]
    d <- theWarning ds
    T.lines d._message `shouldSatisfy` \ ls ->
      take 1 ls == ["This IMPORT is read as `helpers`: L4 ignores the folder `../shared/rules` in front of the module name, and looks for `helpers` where it looks for any module."]

  -- The controls: no folder, no warning.
  it "is absent for a module name alone" $ do
    ds <- diagnosticsOf "control-bare"
      [ ("helpers.l4", "DECIDE helperMarker IS 1\n")
      , ("main.l4", "IMPORT helpers\n#EVAL helperMarker\n")
      ]
    map (._message) (warnings ds) `shouldBe` []

  it "is absent for a backticked name with a hyphen" $ do
    ds <- diagnosticsOf "control-hyphen"
      [ ("my-helpers.l4", "DECIDE helperMarker IS 1\n")
      , ("main.l4", "IMPORT `my-helpers`\n#EVAL helperMarker\n")
      ]
    map (._message) (warnings ds) `shouldBe` []

  -- Out of scope, pinned so a change to it is seen: the extension is dropped
  -- too, and says nothing.
  it "is absent for a name written with its .l4 extension" $ do
    ds <- diagnosticsOf "control-extension"
      [ ("helpers.l4", "DECIDE helperMarker IS 1\n")
      , ("main.l4", "IMPORT `helpers.l4`\n#EVAL helperMarker\n")
      ]
    map (._message) (warnings ds) `shouldBe` []

  -- The importer's own folder, written out: still a folder in front of the
  -- name, and the search covers that folder anyway, which is why the message
  -- does not say the folder is skipped.
  it "is raised for the importer's own folder, written as ./" $ do
    ds <- diagnosticsOf "dot-slash"
      [ ("helpers.l4", "DECIDE helperMarker IS 1\n")
      , ("main.l4", "IMPORT `./helpers`\n#EVAL helperMarker\n")
      ]
    d <- theWarning ds
    T.lines d._message `shouldSatisfy` \ ls ->
      take 1 ls == ["This IMPORT is read as `helpers`: L4 ignores the folder `.` in front of the module name, and looks for `helpers` where it looks for any module."]
    map (._message) (errors ds) `shouldBe` []

  -- A name that ends in a folder separator shortens to nothing; it gets the
  -- not-found error and no warning about a module named ``.
  it "is absent for a name that ends in a folder separator" $ do
    ds <- diagnosticsOf "trailing-slash"
      [ ("main.l4", "IMPORT `rules/`\n")
      ]
    [ d._message | d <- ds, d._code == Just (InR "import/folder-ignored") ] `shouldBe` []
    case errors ds of
      [e] -> T.lines e._message `shouldSatisfy` \ ls -> take 1 ls == ["I could not find a module with this name: "]
      other -> expectationFailure ("expected exactly one error, got " <> show (map (._message) other))
