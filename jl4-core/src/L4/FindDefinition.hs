-- | Computing info for "go to definition"
module L4.FindDefinition where

import Base
import Control.Applicative ((<|>))
import L4.Annotation
import L4.Lexer (PosToken (..), TokenType (..))
import L4.Parser.SrcSpan (SrcPos(..), SrcRange(..), inRange)
import L4.Syntax
import L4.TypeCheck

findDefinition :: ToResolved a => SrcPos -> a -> Maybe SrcRange
findDefinition pos a = do
  resolved <- find matches allResolved
  let original = getOriginal resolved
  -- The original defining name may have had its source annotation cleared
  -- (e.g. synthetic record constructors created by the type checker for
  -- DECLARE HAS records). In that case, fall back to finding any Def
  -- with the same raw name that does have a source range.
  rangeOf original <|> findDefByName (rawName original)
  where
    allResolved = toResolved a

    matches :: Resolved -> Bool
    matches r = any (inRange pos) (writtenAt (getName r))

    findDefByName :: RawName -> Maybe SrcRange
    findDefByName rn = do
      Def _ defName <- find (isDefWithName rn) allResolved
      rangeOf defName

    isDefWithName :: RawName -> Resolved -> Bool
    isDefWithName rn (Def _ n) = rawName n == rn && isJust (rangeOf n)
    isDefWithName _ _          = False

-- | Where a name is written: its range and, for the name of a mixfix call,
-- each keyword after the first, which the name holds as a hidden cluster of
-- names ('L4.TypeCheck.keywordsOnName'). Its other hidden clusters, such as
-- an @\@nlg@ annotation, are not words of the name.
writtenAt :: Name -> [SrcRange]
writtenAt n =
  maybeToList (rangeOf n) <>
    [ r
    | AnnoCsn _ c <- (getAnno n).payload
    , not (isCsnClusterVisible c)
    , not (null c.payload.tokens)
    , all (isName . (.payload)) c.payload.tokens
    , Just r <- [c.payload.range]
    ]
  where
    isName = \ case
      TIdentifiers _ -> True
      _ -> False
