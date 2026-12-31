-- | Where to put text that a tool adds to a file.
--
-- @l4 batch@ and the service run a rule by adding a few definitions and an
-- @#EVAL@ to the text of its file. That text names what the rule names: the
-- types of its inputs, and the rule itself. An IMPORT under a § heading brings
-- its names into scope in that section only, so the text has to stand in the
-- rule's own section to read every name as the rule does. At the end of the
-- file it would stand in the last section.
module L4.SectionText (splitInSectionOf) where

import Base
import qualified Base.Text as Text
import L4.Annotation (HasSrcRange (..))
import L4.Parser.SrcSpan (SrcPos (..), SrcRange (..))
import L4.Syntax

-- | Cut the text of a file in two, so that what is put between the parts is in
-- the section of the definition at the given place: before the next § heading
-- after the definition, or at the end of the file when no heading follows.
--
-- Nothing is cut in a file with no IMPORT under a heading, where a name means
-- the same in every section: the second part is then empty.
splitInSectionOf
  :: Maybe SrcPos    -- ^ where the definition is in the module that was checked
  -> Module n        -- ^ the module that was checked
  -> Maybe (Module m)
    -- ^ what the text parses to: the same module again, or for text printed
    -- from that module, which has places of its own, the parse of the text.
    -- The sections are the same and in the same order.
  -> Text
  -> (Text, Text)
splitInSectionOf definition checked parsed text = fromMaybe (text, Text.empty) do
  guard (not (null (sectionImportDecls checked)))
  at <- definition
  next <- listToMaybe . drop (length (takeWhile (<= at) (sectionStarts checked))) . sectionStarts =<< parsed
  pure (cutBefore next text)

-- | Where each § heading of a module is, in the order of the file.
sectionStarts :: Module n -> [SrcPos]
sectionStarts (MkModule _ _ (MkSection _ _ _ decls)) = concatMap starts decls
  where
    starts = \ case
      Section _ s@(MkSection _ _ _ ds) -> maybe [] (\ r -> [r.start]) (rangeOf s) <> concatMap starts ds
      _ -> []

-- | Cut a text before the line of a place, or at the place itself where
-- something else is before it on its line. The first part ends its line.
cutBefore :: SrcPos -> Text -> (Text, Text)
cutBefore at text =
  case splitAt (at.line - 1) (Text.splitOn "\n" text) of
    (before, line : after)
      | Text.null (Text.strip lead) -> (Text.unlines before, Text.intercalate "\n" (line : after))
      | otherwise                   -> (Text.unlines (before <> [lead]), Text.intercalate "\n" (rest : after))
      where (lead, rest) = Text.splitAt (at.column - 1) line
    (_, []) -> (text, Text.empty)
