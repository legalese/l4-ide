{-# LANGUAGE TemplateHaskell #-}
-- | The z3 that l4 is tested with, as @etc/z3.pin@ said when this was built,
-- and the line @l4 prove@ adds where an older one ran out of time.
module L4.Prove.Pin
  ( pinnedZ3
  , pinVersion
  , z3Version
  , olderZ3Line
  ) where

import Base
import qualified Base.Text as Text
import Control.Applicative ((<|>))
import Data.Char (isDigit)

import L4.API.EmbeddedLibraries.TH (embedIfThere)

-- | The @version@ line of @etc/z3.pin@; 'Nothing' where the build had no such
-- file (a source distribution, or a build of this package's folder alone).
-- jl4-core.cabal lists @z3.pin@, a link to that file, so that an edit to the
-- pin builds this again. (Cabal refuses a path out of the package there.)
-- A source distribution carries that link as a copy of the pin, which is read
-- where @../etc/z3.pin@ is not there; @../etc/z3.pin@ comes first because,
-- where git makes no links, @z3.pin@ holds only the link's text.
pinnedZ3 :: Maybe [Int]
pinnedZ3 = ($(embedIfThere "../etc/z3.pin") >>= pinVersion) <|> ($(embedIfThere "z3.pin") >>= pinVersion)

-- | The version a pin file gives.
pinVersion :: String -> Maybe [Int]
pinVersion text =
  listToMaybe [ v | ["version", s] <- map Text.words (Text.lines (Text.pack text)), Just v <- [numbers s] ]

-- | The version in what z3 answers to @--version@:
-- @Z3 version 4.15.4 - 64 bit@.
z3Version :: Text -> Maybe [Int]
z3Version said = case Text.words said of
  "Z3" : "version" : s : _ -> numbers s
  _ -> Nothing

-- | @4.15.4@ as its components.
numbers :: Text -> Maybe [Int]
numbers = traverse component . Text.splitOn "."
 where
  component s
    | Text.null s || Text.length s > 9 || not (Text.all isDigit s) = Nothing
    | otherwise = Just (read (Text.unpack s))

-- | What to say of a z3, by its @--version@ answer, that ran out of time:
-- nothing unless it is older than the pinned one and both versions are read.
olderZ3Line :: Maybe [Int] -> Text -> Maybe Text
olderZ3Line pinned said = do
  want <- pinned
  have <- z3Version said
  let width = max (length want) (length have)
      padded v = take width (v <> repeat 0)
      shown = Text.intercalate "." . map (Text.pack . show)
  guard (padded have < padded want)
  pure $ "z3 " <> shown have <> " is older than " <> shown want
    <> ", the version l4 is tested with; a newer z3 may settle what this one ran out of time on"
