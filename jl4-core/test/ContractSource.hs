{-# LANGUAGE OverloadedStrings #-}

-- | What the specs of the deontic step log and of @l4 lts@ share in the way of
-- source text: a clock to pin, two parties and two actions, and a module
-- around a contract named @c@.
module ContractSource
  ( fixedNow
  , prologue
  , module'
  ) where

import qualified Data.Text as Text

import Data.Time (UTCTime (..), fromGregorian, secondsToDiffTime)

fixedNow :: UTCTime
fixedNow = UTCTime (fromGregorian 2026 1 1) (secondsToDiffTime 0)

-- | Two parties and two actions, for the contracts the specs write.
prologue :: [Text.Text]
prologue =
  [ "DECLARE Person IS ONE OF Alice, Bob"
  , "DECLARE Action IS ONE OF"
  , "  deliver"
  , "  pay HAS amount IS A NUMBER"
  , ""
  ]

-- | A module: the prologue, a contract named @c@, and the directives.
module' :: [Text.Text] -> [Text.Text] -> Text.Text
module' contract rest = Text.unlines $ prologue <> ["GIVETH DEONTIC Person Action"] <> contract <> [""] <> rest
