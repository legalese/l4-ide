-- | Reading written tokens off an annotation, and the refusal of an
-- unbracketed label after @NOT@.
--
-- This module held the refusal of the single-line @NOT a AND b@ (SET-OPERATORS-SPEC
-- §18.1, R-NOT-1, built in §18.3). R-NOT-2 (§18.4, ruled 2026-12-17) retired
-- it: @NOT@ binds tighter than @AND@ and @OR@ now, so that spelling has one
-- reading, @(NOT a) AND b@, and nothing to refuse. What a reader can still
-- miss, a @NOT@ with a connective on a deeper later line, is a transition
-- warning raised by the parser ('L4.Parser.noteNotReachChange', code
-- @lint/not-reach-changed@), not by a pass over the tree.
--
-- It holds one refusal again, 'detectUnbracketedNotLabels' (§18.4.2, Q2
-- re-ruled 2026-12-20): a string label after @NOT@ must be in a bracket with
-- what it labels, @NOT ("(3)" ... x)@. Without one, the tight @NOT@ negates the
-- label alone, an inert string that is true in an @AND@ and false in an @OR@,
-- so @NOT "(3)" ... x@ checks and is @FALSE@ whatever @x@ is. Nobody writes a
-- label to negate it, so the checker refuses the spelling rather than run it.
--
-- The helpers 'bracketed' and 'writtenTokens' are also used by "L4.Desugar",
-- which reads a bracket or a keyword off a node's annotation to tell how an
-- expression was written. The module keeps its name so that citations of the
-- old refusal find the account of its retirement.
--
-- A node's 'Anno' lists, in source order, holes for its children and clusters
-- for its own tokens. A binary node is @[hole l, cluster op, hole r]@; a
-- bracketed node has the brackets INLINED around that ('L4.Parser.paren' via
-- 'inlineAnnoHole'), so it is @[cluster "(", hole l, cluster op, hole r,
-- cluster ")"]@. There is no @Paren@ constructor. Only clusters the user
-- actually wrote ('Visible') count: a hidden cluster was inserted by a tool.
module L4.Lint.NotReach
  ( bracketed
  , writtenTokens
  , NotLabelSite (..)
  , detectUnbracketedNotLabels
  ) where

import Base
import qualified Optics

import L4.Annotation
import L4.Lexer (PosToken (..), TKeywords (..), TSymbols (..), TokenType (..), displayTokenType)
import L4.Parser.SrcSpan
import L4.Syntax

-- | One refused @NOT@: a written, unbracketed @NOT@ over a string label, as
-- the left operand of a connective (§18.4.2).
data NotLabelSite = MkNotLabelSite
  { range      :: SrcRange
    -- ^ From the @NOT@ keyword to the end of the label.
  , connective :: Text
    -- ^ The connective after the label, as written: @...@, @AND@, @..@, @OR@, @UNLESS@, ...
  , reading    :: Expr Name
    -- ^ The connective node as it parses: @(NOT "(3)") ... x@.
  , fixed      :: Expr Name
    -- ^ The same with the bracket the ruling asks for: @NOT ("(3)" ... x)@.
  }
  deriving stock (Eq, Show, Generic)
  deriving anyclass NFData

-- | Every refused @NOT@ in the module, sub-expressions included.
--
-- Refused: a 'Not' with a written @NOT@ keyword and no bracket of its own,
-- whose operand is a string literal (bracketed or not: @NOT ("(3)") ... x@ is
-- the same trap), standing as the LEFT operand of @AND@, @OR@, @IMPLIES@,
-- @RAND@ or @ROR@ (their spellings @...@, @..@, @&&@, @||@ and @=>@, and
-- @UNLESS@, which parses to an @AND@). That is the shape the label rule of
-- 2026-12-17 read, so every program that rule accepted is refused or means
-- what it meant.
--
-- Not refused: @NOT ("(3)" ... x)@, the idiom; @(NOT "(3)") ... x@, which
-- spells the tight reading out; and a @NOT "(3)"@ with no connective after it,
-- which is a type error already. A @NOT@ the parser made for a bare @UNLESS@
-- carries no @NOT@ keyword and is not this trap.
detectUnbracketedNotLabels :: Module Name -> [NotLabelSite]
detectUnbracketedNotLabels m = mapMaybe site (allExprs m)
 where
  allExprs =
    concatMap (Optics.toListOf (Optics.cosmosOf (Optics.gplate @(Expr Name))))
      . Optics.toListOf (Optics.gplate @(Expr Name))
  site e = case e of
    And ann l r     -> binary (And ann) ann l r
    Or ann l r      -> binary (Or ann) ann l r
    Implies ann l r -> binary (Implies ann) ann l r
    RAnd ann l r    -> binary (RAnd ann) ann l r
    ROr ann l r     -> binary (ROr ann) ann l r
    _               -> Nothing
   where
    binary mk ann l r = do
      Not nann lbl@(Lit _ (StringLit _ _)) <- Just l
      notRange <- notKeyword nann
      guard (not (bracketed nann))
      lblEnd <- lastWrittenEnd lbl
      pure MkNotLabelSite
        { range = notRange { end = lblEnd, length = lblEnd.column - notRange.start.column }
        , connective = maybe "AND" displayTokenType (connectiveToken ann)
        , reading = e
        , fixed = Not emptyAnno (mk lbl r)
        }

-- | The written @NOT@ keyword of a 'Not' node, if there is one.
notKeyword :: Anno -> Maybe SrcRange
notKeyword ann =
  listToMaybe
    [ tok.range
    | tok <- writtenTokens ann
    , tok.payload == TKeywords TKNot
    ]

-- | The keyword of a binary node: the first token the user wrote after the
-- first child.
connectiveToken :: Anno -> Maybe TokenType
connectiveToken ann =
  case dropWhile (not . isHole) ann.payload of
    _ : rest ->
      listToMaybe
        [ tok.payload
        | AnnoCsn _ c <- rest
        , tok <- writtenClusterTokens c
        ]
    [] -> Nothing

-- | The end of the last token written for a literal: its closing quote, or its
-- closing bracket if the label is in brackets.
lastWrittenEnd :: Expr Name -> Maybe SrcPos
lastWrittenEnd = \ case
  Lit ann (StringLit sann _) ->
    case [ tok.range.end | tok <- writtenTokens ann <> writtenTokens sann ] of
      []   -> Nothing
      ends -> Just (foldr1 later ends)
  _ -> Nothing
 where
  later a b = if (a.line, a.column) >= (b.line, b.column) then a else b

-- | Does the node open with a bracket of its own, before its first child?
bracketed :: Anno -> Bool
bracketed ann =
  any opensBracket (takeWhile (not . isHole) ann.payload)
 where
  opensBracket (AnnoCsn _ c) = any ((== TSymbols TPOpen) . (.payload)) (writtenClusterTokens c)
  opensBracket AnnoHole{}    = False

isHole :: AnnoElement_ t -> Bool
isHole AnnoHole{} = True
isHole AnnoCsn{}  = False

writtenTokens :: Anno -> [PosToken]
writtenTokens ann = concat [ writtenClusterTokens c | AnnoCsn _ c <- ann.payload ]

writtenClusterTokens :: CsnCluster_ PosToken -> [PosToken]
writtenClusterTokens c
  | c.payload.visibility == Visible = c.payload.tokens
  | otherwise = []
