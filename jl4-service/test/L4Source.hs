{-# LANGUAGE TemplateHaskellQuotes #-}

-- | A quasi-quoter for L4 programs in tests: @[l4|...|]@ is the text between
-- the bars, exactly as written.
module L4Source (l4) where

import Data.String (fromString)
import Language.Haskell.TH.Quote (QuasiQuoter (..))

l4 :: QuasiQuoter
l4 =
  QuasiQuoter
    { quoteExp = \source -> [|fromString source|]
    , quotePat = unsupported "pattern"
    , quoteType = unsupported "type"
    , quoteDec = unsupported "declaration"
    }
 where
  unsupported context _ = fail ("[l4|...|] cannot be used as a " <> context)
