{-# LANGUAGE OverloadedStrings #-}
-- | Virtual File System and import resolution for the L4 API.
--
-- This module provides import resolution using:
--
-- * Embedded core libraries (bundled at compile time from @libraries/*.l4@)
-- * VFS (Virtual File System) provided by the caller
--
-- The resolution order is: embedded libraries first, then VFS.
--
-- == Usage
--
-- @
-- -- Provide files via VFS
-- let vfs = vfsFromList [("helper", helperSource)]
-- result <- checkWithImports vfs mainSource
-- @
--
-- @since 0.1
module L4.API.VirtualFS
  ( -- * Virtual File System
    VFS
  , emptyVFS
  , vfsLookup
  , vfsInsert
  , vfsFromList
  , vfsKeys
    -- * Embedded Libraries (re-exported)
  , embeddedLibraries
  , embeddedLibraryNames
  , lookupEmbeddedLibrary
    -- * Type Checking with Imports
  , checkWithImports
  , checkWithImportsLocated
  , checkLocatedAs
  , checkWithImportsAndUri
    -- * Re-exports from shared resolution
  , TypeCheckWithDepsResult(..)
  , ResolvedImport(..)
  , extractImportNames
  , moduleNameToProjectUri
  ) where

import Base
import qualified Base.Text as Text
import qualified Data.Map.Lazy as LazyMap
import qualified Data.Map.Strict as Map
import Control.Applicative ((<|>))
import qualified Data.Set as Set
import L4.Parser.SrcSpan (SrcRange)

-- Re-export embedded libraries
import L4.API.EmbeddedLibraries (embeddedLibraries, embeddedLibraryNames, lookupEmbeddedLibrary)

-- Use shared resolution logic
import L4.Import.Resolution
  ( ModuleLookup
  , SharedImports
  , extractImportNames
  , resolveImports
  , moduleNameToProjectUri
  , typecheckWithDependenciesKnowingLocated
  , TypeCheckWithDepsResult(..)
  , ResolvedImport(..)
  )

-- ----------------------------------------------------------------------------
-- Virtual File System
-- ----------------------------------------------------------------------------

-- | Virtual File System for storing project files.
-- Files are indexed by module name (e.g., "helper" not "helper.l4").
newtype VFS = VFS { unVFS :: Map Text Text }
  deriving stock (Eq, Show)

-- | Empty VFS.
emptyVFS :: VFS
emptyVFS = VFS Map.empty

-- | Look up a file in the VFS by module name.
vfsLookup :: Text -> VFS -> Maybe Text
vfsLookup moduleName (VFS m) =
  -- Try both with and without .l4 extension
  Map.lookup moduleName m
  <|> Map.lookup (moduleName <> ".l4") m
  <|> Map.lookup (fromMaybe moduleName (Text.stripSuffix ".l4" moduleName)) m

-- | Insert or update a file in the VFS.
vfsInsert :: Text -> Text -> VFS -> VFS
vfsInsert moduleName contents (VFS m) = VFS (Map.insert moduleName contents m)

-- | Create a VFS from a list of (moduleName, contents) pairs.
vfsFromList :: [(Text, Text)] -> VFS
vfsFromList = VFS . Map.fromList

-- | Get all module names in the VFS.
vfsKeys :: VFS -> [Text]
vfsKeys (VFS m) = Map.keys m

-- ----------------------------------------------------------------------------
-- Module Lookup for API
-- ----------------------------------------------------------------------------

-- | Create a module lookup function.
-- Checks embedded libraries first, then VFS.
apiModuleLookup :: VFS -> ModuleLookup Identity
apiModuleLookup vfs modName = Identity $
  lookupEmbeddedLibrary modName `mplus` vfsLookup modName vfs

-- | The embedded libraries, each resolved as an import of that library alone.
-- A library imports only libraries, and 'apiModuleLookup' finds the embedded
-- one before any project file of the same name, so a library's own check
-- depends on nothing but the text embedded in this program: it is a constant,
-- worked out when the library is first imported.
--
-- It does not matter which libraries a file imported before it. A module's
-- environment holds all that its imports' environments hold ('extendEnv' only
-- adds to them), and modules are merged with left-biased unions
-- ('unionImportedCheckEnv'), so merging what an import itself imports, after
-- it, changes nothing.
sharedLibraries :: SharedImports
sharedLibraries modName = join (Map.lookup modName resolvedLibraries)

-- | A top-level value, so that it is kept, and a lazy map: a library is
-- resolved when it is looked up, from the entries of the libraries it imports.
-- 'Nothing' for a library that does not resolve: importing it then goes the
-- usual way, which reports why.
resolvedLibraries :: Map Text (Maybe (ResolvedImport, [ResolvedImport]))
resolvedLibraries = LazyMap.mapWithKey (\name _ -> resolveLibrary name) embeddedLibraries
 where
  resolveLibrary name =
    -- its own imports come from this map; the library itself is resolved here
    case runIdentity (resolveImports (othersThan name) (Identity . lookupEmbeddedLibrary) Set.empty Map.empty [name]) of
      Right (this : transitive) -> Just (this, transitive)
      _ -> Nothing
  othersThan name other
    | other == name = Nothing
    | otherwise = sharedLibraries other
{-# NOINLINE resolvedLibraries #-}

-- ----------------------------------------------------------------------------
-- Type Checking with Imports
-- ----------------------------------------------------------------------------

-- | Type-check a module with import resolution.
--
-- This function:
-- 1. Parses the main source
-- 2. Extracts IMPORT statements
-- 3. Recursively resolves imports (from embedded libs + VFS)
-- 4. Type-checks all modules in dependency order
--
-- Returns 'Left' with error messages if resolution/parsing fails,
-- 'Right' with the type-check result otherwise.
checkWithImports :: VFS -> Text -> Either [Text] TypeCheckWithDepsResult
checkWithImports vfs source =
  checkWithImportsAndUri vfs "main" source

-- | 'checkWithImports', where an import error also carries the range of the
-- @IMPORT@ it belongs to, when that is known. The web playground's check
-- comes this way, so it names the spelling as 'checkWithImports' does
-- (smucclaw/l4-ide#1080).
checkWithImportsLocated :: VFS -> Text -> Either (Maybe SrcRange, [Text]) TypeCheckWithDepsResult
checkWithImportsLocated vfs source =
  checkLocatedAs vfs "main" source

-- | Type-check with a specific module name.
checkWithImportsAndUri :: VFS -> Text -> Text -> Either [Text] TypeCheckWithDepsResult
checkWithImportsAndUri vfs moduleName source =
  either (Left . snd) Right (checkLocatedAs vfs moduleName source)

-- | Both entry points above, so that the names offered by the not-found hint
-- are decided in one place.
checkLocatedAs :: VFS -> Text -> Text -> Either (Maybe SrcRange, [Text]) TypeCheckWithDepsResult
checkLocatedAs vfs moduleName source =
  let uri = moduleNameToProjectUri moduleName
      lookup' = apiModuleLookup vfs
      -- The module being checked is never offered as a spelling of what it
      -- imports: it would import itself. Its name is passed on its own, so
      -- that the error can say so ('selfImportHint').
      known = filter (/= moduleName) (apiKnownModuleNames vfs)
      Identity result = typecheckWithDependenciesKnowingLocated sharedLibraries known (Just moduleName) lookup' uri source
  in result

-- | Every module name 'apiModuleLookup' can find: the embedded stdlib's and the
-- VFS's, each without its @.l4@. They feed only the not-found hint, which names
-- the ones that differ from a missing import only in capital letters
-- (smucclaw/l4-ide#1080); lookups stay exact.
apiKnownModuleNames :: VFS -> [Text]
apiKnownModuleNames vfs =
  embeddedLibraryNames <> [ fromMaybe k (Text.stripSuffix ".l4" k) | k <- vfsKeys vfs ]
