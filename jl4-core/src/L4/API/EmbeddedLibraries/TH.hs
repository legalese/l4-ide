{-# LANGUAGE TemplateHaskell #-}
-- | Template Haskell helpers for embedding L4 libraries.
--
-- This module is separate from 'L4.API.EmbeddedLibraries' to satisfy
-- GHC's stage restriction (TH helpers must be defined in a separate module
-- from where they're used in splices).
--
-- @since 0.1
module L4.API.EmbeddedLibraries.TH
  ( embedLibraries
  , embedOneLibrary
  ) where

import Control.Monad (filterM, unless)
import Data.List (intercalate)
import Language.Haskell.TH
import Language.Haskell.TH.Syntax (addDependentFile)
import System.Directory (doesFileExist)
import System.FilePath ((</>), (<.>), takeBaseName)

-- | Embed the named libraries, each the file @\<name\>.l4@ in the directory.
-- Returns an expression of type @[(String, String)]@.
--
-- The names come from the source of "L4.API.EmbeddedLibraries", not from a
-- listing of the folder, because a build notices a change to that source and
-- does not notice a new file in the folder. A listed name with no file is a
-- compile error.
embedLibraries :: FilePath -> [String] -> Q Exp
embedLibraries libDir names = do
  missing <- runIO $ filterM (\n -> not <$> doesFileExist (libDir </> n <.> "l4")) names
  unless (null missing) $
    fail $
      "L4.API.EmbeddedLibraries lists libraries with no file in "
        <> libDir <> ": " <> intercalate ", " missing
        <> ". Remove the name, or restore the file."
  libs <- mapM (embedOneLibrary libDir . (<.> "l4")) names
  listE (map pure libs)

-- | Template Haskell helper to embed a single library file.
-- Returns an expression of type @(String, String)@.
embedOneLibrary :: FilePath -> FilePath -> Q Exp
embedOneLibrary libDir fileName = do
  let name = takeBaseName fileName
      path = libDir </> fileName

  -- Register the file, so that GHC compiles "L4.API.EmbeddedLibraries" again
  -- when its text changes. That governs GHC only: Cabal decides first whether
  -- to call GHC at all, and it does after an edit to a library because
  -- jl4-core.cabal lists the library files under @extra-source-files@ as well
  -- as @data-files@. A binary built before the edit keeps the old copy; while
  -- developing the stdlib, set @JL4_LIBRARY_PATH@ to your worktree's
  -- @jl4-core/libraries@, which outranks the embed with no rebuild. See
  -- jl4-core/libraries/README.md.
  addDependentFile path

  -- Read file contents at compile time
  contents <- runIO $ readFile path

  -- Create the tuple expression: (name, contents)
  [| (name, contents) |]
