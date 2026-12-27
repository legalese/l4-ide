{-# LANGUAGE TemplateHaskell #-}
{-# LANGUAGE OverloadedStrings #-}
-- | Embedded L4 core libraries.
--
-- This module uses Template Haskell to embed the contents of L4 library files
-- at compile time. This allows the API to resolve IMPORT statements
-- for core libraries without needing filesystem access.
--
-- The libraries named in the splice below are read from @libraries/@ (the
-- @data-files@ of @jl4-core.cabal@) during compilation.
--
-- __Adding a library file? Add its name to the list in the splice below, in
-- the same commit.__ The list, not a listing of the folder, decides what is
-- embedded. A build that reuses an earlier @dist-newstyle@ does not notice a
-- new file in the folder, and would keep an old listing (measured on an
-- incremental build; the pull-request checks and the release's WASM build
-- restore one from a cache, judging by their cache keys, not by a replayed
-- run); it does notice a change to this module's text,
-- so a new name is embedded by every build. Measured 2026-12-04, when
-- @periods.l4@ was added (Time Units U1): an incremental build left a new
-- file out of a folder listing. A file in the folder whose name is missing
-- here fails @embeds exactly the library files@ in jl4-core's tests, and a
-- name with no file fails to compile. An edit to a listed file is embedded
-- by the next @cabal build@ (measured 2026-12-04 with Cabal 3.16, and for
-- WASM with wasm32-wasi-cabal 3.14.2) because
-- jl4-core.cabal also lists the files under @extra-source-files@
-- ('L4.API.EmbeddedLibraries.TH'), and @embeds each library's current text@
-- fails when it is not. See @jl4-core/libraries/README.md@.
--
-- @since 0.1
module L4.API.EmbeddedLibraries
  ( embeddedLibraries
  , embeddedLibraryNames
  , lookupEmbeddedLibrary
  ) where

import Data.Text (Text)
import qualified Data.Text as Text
import qualified Data.Map.Strict as Map
import Data.Map.Strict (Map)
import System.Directory (doesFileExist, getCurrentDirectory)
import System.FilePath ((</>))
import Language.Haskell.TH.Syntax (runIO)

import qualified Paths_jl4_core

-- Import TH helpers from separate module (GHC stage restriction)
import L4.API.EmbeddedLibraries.TH (embedLibraries)

-- | List of embedded library names (without .l4 extension).
embeddedLibraryNames :: [Text]
embeddedLibraryNames = Map.keys embeddedLibraries

-- | Look up an embedded library by name.
-- The name should be without the .l4 extension (e.g., "prelude", "math").
lookupEmbeddedLibrary :: Text -> Maybe Text
lookupEmbeddedLibrary = flip Map.lookup embeddedLibraries

-- | Embedded libraries as a Map from name to source code.
-- The name is without the .l4 extension.
-- This is computed at compile time using Template Haskell.
embeddedLibraries :: Map Text Text
embeddedLibraries = Map.fromList $ map (\(n, c) -> (Text.pack n, Text.pack c)) $(do
  -- Every library file, by name without .l4. Add a new file's name here.
  let names =
        [ "actus", "actus-core", "actus-daycount", "actus-events", "actus-schedule"
        , "actus-state", "actus-terms", "calendar", "currency", "date-compat", "datetime"
        , "daydate", "excel-date", "hierarchy", "holdings", "jurisdiction", "lasting"
        , "legal-persons", "llm", "math", "negation-as-failure", "periods"
        , "prelude", "stretches", "time", "timezone"
        ]

  -- Get the data directory at compile time
  dataDir <- runIO Paths_jl4_core.getDataDir
  let libDir = dataDir </> "libraries"
  
  -- Check if directory exists by looking for prelude.l4
  libDirExists <- runIO $ doesFileExist (libDir </> "prelude.l4")
  
  if libDirExists
    then embedLibraries libDir names
    else do
      -- Fallback: try relative path for development
      let devLibDir = "libraries"
      devExists <- runIO $ doesFileExist (devLibDir </> "prelude.l4")
      if devExists
        then embedLibraries devLibDir names
        else do
          -- Try jl4-core/libraries for building from repo root
          let repoLibDir = "jl4-core" </> "libraries"
          repoExists <- runIO $ doesFileExist (repoLibDir </> "prelude.l4")
          if repoExists
            then embedLibraries repoLibDir names
            -- FAIL. This used to be `[| [] |]`, which turned "I cannot find the
            -- standard library" at BUILD time into a binary that ships without
            -- one and only fails when a user writes `IMPORT prelude`. A
            -- stdlib-less build is never intentional, so it is a build error.
            --
            -- If you are seeing this: the usual cause is that `data-files` in
            -- jl4-core.cabal has been silently disabled by a section inserted
            -- above it, so the sdist carries no .l4 files and a store build
            -- (`cabal install`) has nothing to embed. Check with
            -- `cabal check` and `cabal sdist jl4-core --list-only | grep '\.l4$'`.
            else do
              cwd <- runIO getCurrentDirectory
              fail $ unlines
                [ "L4.API.EmbeddedLibraries: found no standard library to embed."
                , "Probed, in order:"
                , "  1. " ++ (dataDir </> "libraries") ++ "   (Cabal datadir)"
                , "  2. " ++ devLibDir  ++ "   (relative to cwd)"
                , "  3. " ++ repoLibDir ++ "   (relative to cwd)"
                , "cwd was: " ++ cwd
                , ""
                , "A binary built from this would answer \"Module not found: prelude\""
                , "for every IMPORT. Refusing to build it."
                , "Most likely cause: jl4-core.cabal's `data-files` field has been"
                , "disabled by a section appearing above it, so the sdist ships no"
                , "libraries. Verify with:"
                , "  cabal check"
                , "  cabal sdist jl4-core --list-only | grep '\\.l4$'"
                ]
  )
