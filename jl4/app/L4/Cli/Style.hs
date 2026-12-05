-- | Colour and layout for the human-readable reports of the analysis commands
-- (@l4 prove@, @l4 verify@, @l4 coverage@).
--
-- Colour is a reading aid only: every report says the same words with it and
-- without it, so a script, a golden file and a reader with no colour lose
-- nothing. JSON output is never coloured.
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
  , Style
  , resolveStyle
  , plainStyle
    -- * Painting
  , bold
  , dim
  , red
  , green
  , yellow
  , cyan
  , magenta
  , paint
    -- * Layout
  , padRight
  , countOf
  , plural
  , oneLine
  , clipText
  , showRange
    -- * Source text
  , readSource
  , sourceSnippet
  , writtenText
  ) where

import Base.Text (Text)
import qualified Base.Text as Text
import Control.Exception (IOException, try)
import Control.Monad (guard)
import Data.Maybe (listToMaybe)
import L4.Analysis.Skeleton (writtenStart)
import L4.Annotation (rangeOf)
import L4.Desugar (carameliseExpr)
import L4.Parser.SrcSpan (SrcPos (..), SrcRange (..))
import L4.Syntax (Expr (..), Resolved)
import qualified Options.Applicative as Options
import System.Environment (lookupEnv)
import System.IO (hIsTerminalDevice, stdout)
import qualified System.Info as Info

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

-- | Whether to write escape codes.
newtype Style = Style Bool

plainStyle :: Style
plainStyle = Style False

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

-- | Wrap a text in an SGR code, when colour is on.
paint :: Text -> Style -> Text -> Text
paint code (Style on) t
  | on && not (Text.null t) = "\ESC[" <> code <> "m" <> t <> "\ESC[0m"
  | otherwise = t

bold, dim, red, green, yellow, cyan, magenta :: Style -> Text -> Text
bold = paint "1"
dim = paint "2"
red = paint "31"
green = paint "32"
yellow = paint "33"
cyan = paint "36"
magenta = paint "35"

-- | Pad to a width, counting the visible characters only.
padRight :: Int -> Text -> Text
padRight n t = t <> Text.replicate (n - visibleLength t) " "

visibleLength :: Text -> Int
visibleLength = Text.length . stripEscapes
 where
  stripEscapes t = case Text.breakOn "\ESC[" t of
    (before, rest)
      | Text.null rest -> before
      | otherwise -> before <> stripEscapes (Text.drop 1 (Text.dropWhile (/= 'm') rest))

-- | @3 decisions@, @1 decision@.
countOf :: Int -> Text -> Text
countOf n w = Text.pack (show n) <> " " <> plural n w

plural :: Int -> Text -> Text
plural n w = if n == 1 then w else w <> "s"

-- | Whitespace, newlines included, collapsed to single spaces.
oneLine :: Text -> Text
oneLine = Text.unwords . Text.words

-- | At most @n@ characters, the rest replaced by @...@.
clipText :: Int -> Text -> Text
clipText n t = if Text.length t > n then Text.stripEnd (Text.take (n - 3) t) <> "..." else t

-- | @12:3@: where a range starts, which is what a reader looks for. The file
-- is in the report's heading.
showRange :: Maybe SrcRange -> Text
showRange = maybe "?" \r -> Text.pack (show r.start.line) <> ":" <> Text.pack (show r.start.column)

-- | The file's text, if it can still be read.
readSource :: FilePath -> IO (Maybe Text)
readSource fp = either (\(_ :: IOException) -> Nothing) Just <$> try (Text.readFile fp)

-- | The text a range covers, on one line, with each line's @--@ comment
-- dropped. 'Nothing' when the range does not fit the text, which then is not
-- the text that was checked.
sourceSnippet :: Text -> SrcRange -> Maybe Text
sourceSnippet src r
  | r.start.line < 1 || r.end.line < r.start.line || r.end.line > length ls = Nothing
  | otherwise = case picked of
      [] -> Nothing
      _ -> Just (oneLine (Text.unwords (map dropComment picked)))
 where
  ls = Text.lines src
  rows = take (r.end.line - r.start.line + 1) (drop (r.start.line - 1) ls)
  picked = case rows of
    [only] -> [Text.take (r.end.column - r.start.column) (Text.drop (r.start.column - 1) only)]
    (firstRow : rest) ->
      Text.drop (r.start.column - 1) firstRow
        : (init' rest <> [Text.take (r.end.column - 1) (lastOr "" rest)])
    [] -> []
  init' xs = if null xs then [] else init xs
  lastOr d xs = if null xs then d else last xs
  -- a comment starts at a -- outside a string and outside a quoted name
  dropComment t = Text.pack (uncommented Nothing (Text.unpack t))
  uncommented quote = \case
    [] -> []
    '-' : '-' : _ | Nothing <- quote -> []
    '\\' : c : cs | Just '"' <- quote -> '\\' : c : uncommented quote cs
    c : cs
      | Nothing <- quote, c == '"' || c == '`' -> c : uncommented (Just c) cs
      | Just q <- quote, c == q -> c : uncommented Nothing cs
      | otherwise -> c : uncommented quote cs

-- | A condition in its author's words, on one line: the source from its first
-- word ('writtenStart', since its range can start at a bracket or at a NOT
-- handed down to it) to the end of its range. That range can run on past the
-- condition to a keyword of the rule around it (@UNLESS@, @AND@ on the next
-- line), which is trimmed. 'Nothing' when what is left is not clearly the
-- condition's own text: brackets that do not pair up, a leading connective,
-- or a leading NOT the condition does not start with. The caller then prints
-- the condition instead.
writtenText :: Text -> Expr Resolved -> Maybe Text
writtenText src e = do
  r <- rangeOf e
  p <- writtenStart e
  guard (p >= r.start && p <= r.end)
  t <- sourceSnippet src (MkSrcRange p r.end r.length r.moduleUri)
  let ws = reverse (dropWhile (`elem` connectives) (reverse (Text.words t)))
  firstWord <- listToMaybe ws
  guard (firstWord `notElem` connectives || (firstWord == "NOT" && startsWithNot (carameliseExpr e)))
  let t' = Text.unwords ws
  guard (Text.count "(" t' == Text.count ")" t')
  pure t'
 where
  connectives = ["AND", "OR", "NOT", "IMPLIES", "IF", "THEN", "ELSE", "UNLESS", "WHEN", "OTHERWISE", "BRANCH", "&&", "||", "=>"]
  startsWithNot = \case
    Not {} -> True
    And _ x _ -> startsWithNot x
    Or _ x _ -> startsWithNot x
    Implies _ x _ -> startsWithNot x
    _ -> False
