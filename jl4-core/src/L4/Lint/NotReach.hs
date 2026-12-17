-- | Reading written tokens off an annotation.
--
-- This module held the refusal of the single-line @NOT a AND b@ (SET-OPERATORS-SPEC
-- §18.1, R-NOT-1, built in §18.3). R-NOT-2 (§18.4, ruled 2026-12-17) retired
-- it: @NOT@ binds tighter than @AND@ and @OR@ now, so that spelling has one
-- reading, @(NOT a) AND b@, and nothing to refuse. What a reader can still
-- miss, a @NOT@ with a connective on a deeper later line, is a transition
-- warning raised by the parser ('L4.Parser.noteNotReachChange', code
-- @lint/not-reach-changed@), not by a pass over the tree.
--
-- The two helpers that remain are used by "L4.Desugar", which reads a bracket
-- or a keyword off a node's annotation to tell how an expression was written.
-- The module keeps its name so that citations of the refusal find the account
-- of its retirement.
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
  ) where

import L4.Annotation
import L4.Lexer (PosToken (..), TSymbols (..), TokenType (..))
import L4.Syntax (Anno)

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
