-- | Colour and layout for the text reports of the analyses (verify, coverage
-- and prove), shared by the @l4@ commands and the language server.
--
-- Colour is a reading aid only: every report says the same words with it and
-- without it, so a script, a golden file, a model reading a tool result and a
-- reader with no colour lose nothing. JSON is never coloured. When to colour
-- a terminal is the CLI's to decide ("L4.Cli.Style"); the language server's
-- reports are always plain. On unstable (D1 of legalese/l4-ide#1121) the
-- commands write reports of their own, and take from this module only
-- 'cliSurface', to start a solver with; there is no "L4.Cli.Style".
module LSP.L4.Analysis.Report
  ( -- * Style
    Style (..)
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
    -- * Where a report is shown
  , Surface (..)
  , cliSurface
  , serverSurface
    -- * Source text
  , readSource
  , sourceSnippet
  , writtenText
  , writtenWords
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

-- | Whether to write escape codes.
newtype Style = Style Bool

plainStyle :: Style
plainStyle = Style False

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

-- | Where a report is shown, and so how it names what its reader can do. The
-- CLI has flags (@--all@) and @--help@; the language server has request
-- parameters (@all@), and its reader, often a model, can use no flag. An
-- option is named here by its CLI flag without the dashes.
data Surface = Surface
  { option   :: Text -> Text
    -- ^ how to name an option to the reader
  , helpHint :: Maybe Text
    -- ^ where the reader finds what the analysis does and does not establish,
    -- if there is such a place to point to
  , evaluatorName :: Text
    -- ^ what evaluates a file's directives, for a report that leaves some
    -- to it
  , contractsReader :: Text
    -- ^ what reads a contract (a rule that returns DEONTIC), for a report that
    -- passes contracts over
  , startSeconds :: Int
    -- ^ how long a solver has to say its version, which is how it is found to
    -- work: a command waits for a slow first start (a machine that is busy), and
    -- an editor does not
  , heading  :: Bool
    -- ^ whether the report starts with the analysis's name and the file, as
    -- a command's output does; a tool result has its own heading
  }

-- | The @l4@ commands: options are flags, and @--help@ explains the bounds.
cliSurface :: Surface
cliSurface = Surface
  { option = ("--" <>)
  , helpHint = Just "see --help"
  , evaluatorName = "l4 run"
  , contractsReader = "l4 lts"
  , startSeconds = 60
  , heading = True
  }

-- | The language server's requests (@l4/verify@, @l4/coverage@, @l4/prove@):
-- options are the request's parameters, named as the request names them.
serverSurface :: Surface
serverSurface = Surface
  { option = \case
      "max-nodes" -> "maxNodes"
      "no-coalesce-atoms" -> "coalesceAtoms: false"
      "all" -> "all: true"
      "decision" -> "decisions"
      "fail-on-may-refuse" -> "failOnMayRefuse: true"
      "solver" -> "the solver"
      other -> other
  , helpHint = Nothing
  , evaluatorName = "evaluating the file"
  , contractsReader = "the obligations analysis"
  , startSeconds = 10
  , heading = False
  }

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
  t <- writtenUpToBrackets src e
  guard (Text.count "(" t == Text.count ")" t)
  pure t

-- | 'writtenText', with its own brackets made whole. Its first word can stand in
-- a bracket that ends within it, as in @(n PLUS 1) EQUALS m@, and what it ends
-- with can be the end of a bracket around it.
writtenWords :: Text -> Expr Resolved -> Maybe Text
writtenWords src e = whole <$> writtenUpToBrackets src e
 where
  whole t =
    let text = Text.dropWhileEnd (`elem` [')', ' ']) t
        depths = scanl (+) 0 [ if c == '(' then 1 else -1 :: Int | c <- Text.unpack text, c `elem` ['(', ')'] ]
        before = negate (minimum depths)
     in Text.replicate before "(" <> text <> Text.replicate (last depths + before) ")"

-- | The text of a condition, which can have a bracket in it that does not pair up.
writtenUpToBrackets :: Text -> Expr Resolved -> Maybe Text
writtenUpToBrackets src e = do
  r <- rangeOf e
  p <- writtenStart e
  guard (p >= r.start && p <= r.end)
  t <- sourceSnippet src (MkSrcRange p r.end r.length r.moduleUri)
  let ws = reverse (dropWhile (`elem` connectives) (reverse (Text.words t)))
  firstWord <- listToMaybe ws
  guard (firstWord `notElem` connectives || (firstWord == "NOT" && startsWithNot (carameliseExpr e)))
  pure (Text.unwords ws)
 where
  connectives = ["AND", "OR", "NOT", "IMPLIES", "IF", "THEN", "ELSE", "UNLESS", "WHEN", "OTHERWISE", "BRANCH", "&&", "||", "=>"]
  startsWithNot = \case
    Not {} -> True
    And _ x _ -> startsWithNot x
    Or _ x _ -> startsWithNot x
    Implies _ x _ -> startsWithNot x
    _ -> False
