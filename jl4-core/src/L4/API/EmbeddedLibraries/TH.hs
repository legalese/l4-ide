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
  , embedIfThere
  ) where

import Control.Monad (filterM, unless)
import Data.List (intercalate)
import Language.Haskell.TH
import Language.Haskell.TH.Syntax (addDependentFile, makeRelativeToProject)
import System.Directory (doesFileExist)
import System.FilePath ((</>), (<.>), takeBaseName)

-- | Embed the named libraries, each the file @\<name\>.l4@ in the directory.
-- Returns an expression of type @[(String, String)]@.
--
-- The names come from the source of 'L4.API.EmbeddedLibraries', never from a
-- listing of the folder: a build notices a change to that source, and does
-- not notice a new file in the folder (measured 2026-12-04; see
-- 'embedOneLibrary'). A listed name with no file is a compile error.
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
  -- when its text changes: GHC records it in that module's interface with a
  -- content hash.
  --
  -- That governs GHC, not Cabal, which decides first whether to call GHC at
  -- all. Measured 2026-12-04 (GHC 9.10.3, Cabal 3.16, a warm dist-newstyle):
  -- with @libraries/*.l4@ under @data-files@ only, an edit to a library left
  -- @cabal build@ "Up to date", never calling GHC (first measured
  -- 2026-10-13); with them under @extra-source-files@ too, as jl4-core.cabal
  -- now lists them, an edit makes Cabal build jl4-core and GHC compile this
  -- module again. A NEW file matching the glob still leaves Cabal
  -- "Up to date", with or without @-fforce-recomp@ on the module, which is
  -- why 'embedLibraries' takes its names from the source. For WASM,
  -- wasm32-wasi-cabal 3.14.2 measured the same: an edit rebuilds, a new file
  -- does not. While developing
  -- the stdlib, @JL4_LIBRARY_PATH@ pointed at your worktree's
  -- @jl4-core/libraries@ still outranks the embed in import resolution. See
  -- jl4-core/libraries/README.md and LIBRARY-RESOLUTION-SHADOW-SPEC §3.4.
  addDependentFile path

  -- Read file contents at compile time
  contents <- runIO $ readFile path

  -- Create the tuple expression: (name, contents)
  [| (name, contents) |]

-- | A file's text, by its path from the package's folder, or 'Nothing' where
-- the build has no such file. Returns an expression of type @Maybe String@.
-- What is said of rebuilding in 'embedOneLibrary' holds here too.
embedIfThere :: FilePath -> Q Exp
embedIfThere relative = do
  path <- makeRelativeToProject relative
  there <- runIO (doesFileExist path)
  if not there
    then [| Nothing |]
    else do
      addDependentFile path
      contents <- runIO $ readFile path
      [| Just contents |]
