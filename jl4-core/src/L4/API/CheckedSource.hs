-- | A text with its check, for the functions of "L4.API" that ask something of
-- one text: its diagnostics, results, lenses, hovers, ladders. An editor asks
-- them all of one text before the text changes, and each starts from the same
-- check.
module L4.API.CheckedSource
  ( CheckedSource (..)
  , checkedSource
    -- * Keeping the last one
  , LastChecked
  , newLastChecked
  , checkedOnce
  , editorSource
  ) where

import Base
import System.IO.Unsafe (unsafePerformIO)
import L4.API.VirtualFS (TypeCheckWithDepsResult, checkWithImportsLocated, emptyVFS)
import L4.Parser.SrcSpan (SrcRange)

data CheckedSource = MkCheckedSource
  { text :: !Text
  , check :: Either (Maybe SrcRange, [Text]) TypeCheckWithDepsResult
    -- ^ 'checkWithImportsLocated' of the text, with no project files. Lazy:
    -- worked out when first read, and then kept with the text.
  }

checkedSource :: Text -> CheckedSource
checkedSource source = MkCheckedSource { text = source, check = checkWithImportsLocated emptyVFS source }

-- | Room for one 'CheckedSource'. One is enough for an editor, whose questions
-- come in runs about one text, and it bounds what a long session holds on to.
newtype LastChecked = MkLastChecked (IORef (Maybe CheckedSource))

newLastChecked :: IO LastChecked
newLastChecked = MkLastChecked <$> newIORef Nothing

-- | 'checkedSource', or the last one if it is of the same text. The texts are
-- compared in full, and the check depends on nothing but the text, so the
-- answer is the same either way.
checkedOnce :: LastChecked -> Text -> IO CheckedSource
checkedOnce (MkLastChecked ref) source =
  readIORef ref >>= \case
    Just kept | kept.text == source -> pure kept
    _ -> do
      let fresh = checkedSource source
      writeIORef ref (Just fresh)
      pure fresh

-- | 'checkedOnce' for the functions exported to JavaScript, which share one
-- 'LastChecked'. Only they use it: everything else checks what it is given,
-- when it is given it.
editorSource :: Text -> IO CheckedSource
editorSource = checkedOnce lastOfEditor

lastOfEditor :: LastChecked
lastOfEditor = unsafePerformIO newLastChecked
{-# NOINLINE lastOfEditor #-}
