-- | Colour for the reports of the analysis commands (@l4 prove@, @l4 verify@,
-- @l4 coverage@): when to colour a terminal. The reports themselves, and the
-- layout they share with the language server's, are
-- "LSP.L4.Analysis.Report", re-exported here.
--
-- When to colour ('ColorMode'):
--
-- * @--color always@ and @--color never@ decide it;
-- * @--color auto@ (the default) colours when standard output is a terminal,
--   @NO_COLOR@ is unset or empty (<https://no-color.org>), and @TERM@ is not
--   @dumb@. On Windows, @auto@ also needs a terminal that is known to read the
--   escape codes (Windows Terminal sets @WT_SESSION@; Git Bash and other
--   POSIX-like shells set @TERM@), since a legacy console prints them raw.
module L4.Cli.Style
  ( -- * Choosing
    ColorMode (..)
  , colorOption
  , resolveStyle
    -- * The shared report layout
  , module LSP.L4.Analysis.Report
  ) where

import qualified Options.Applicative as Options
import System.Environment (lookupEnv)
import System.IO (hIsTerminalDevice, stdout)
import qualified System.Info as Info

import LSP.L4.Analysis.Report

data ColorMode = ColorAuto | ColorAlways | ColorNever
  deriving stock (Eq, Show)

-- | @--color WHEN@, shared by the analysis commands.
colorOption :: Options.Parser ColorMode
colorOption =
  Options.option (Options.eitherReader readMode)
    ( Options.long "color"
   <> Options.metavar "WHEN"
   <> Options.value ColorAuto
   <> Options.showDefaultWith (const "auto")
   <> Options.help "Colour the report: auto (when writing to a terminal and NO_COLOR is not set), always, or never"
    )
 where
  readMode = \case
    "auto" -> Right ColorAuto
    "always" -> Right ColorAlways
    "never" -> Right ColorNever
    other -> Left ("unknown --color " <> other <> ": expected auto, always or never")

resolveStyle :: ColorMode -> IO Style
resolveStyle = \case
  ColorAlways -> pure (Style True)
  ColorNever -> pure (Style False)
  ColorAuto -> do
    tty <- hIsTerminalDevice stdout
    noColor <- maybe False (not . null) <$> lookupEnv "NO_COLOR"
    term <- lookupEnv "TERM"
    wt <- lookupEnv "WT_SESSION"
    let dumb = term == Just "dumb"
        windowsOk
          | Info.os == "mingw32" = maybe False (not . null) wt || maybe False (not . null) term
          | otherwise = True
    pure (Style (tty && not noColor && not dumb && windowsOk))
