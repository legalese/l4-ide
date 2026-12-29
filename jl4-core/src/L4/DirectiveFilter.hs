{-# LANGUAGE LambdaCase #-}
module L4.DirectiveFilter
  ( filterIdeDirectives
  , filterEveryDirective
  ) where

import Base
import L4.Syntax

-- | Remove IDE-specific directives from a module AST.
--
-- Filters out:
--   - LazyEval (#EVAL)
--   - LazyEvalTrace (#EVALTRACE)
--   - Check (#CHECK)
--   - Assert (#ASSERT)
--   - AssertRefused (#ASSERT REFUSED)
--
-- Keeps:
--   - Contract (#CONTRACT) - may have semantic meaning
--   - All other declarations (DECIDE, DECLARE, ASSUME, etc.)
filterIdeDirectives :: Module n -> Module n
filterIdeDirectives (MkModule anno imports section) =
  MkModule anno imports (filterSection section)

filterSection :: Section n -> Section n
filterSection (MkSection anno lvl heading mgiven decls) =
  MkSection anno lvl heading mgiven (mapMaybe filterTopDecl decls)

filterTopDecl :: TopDecl n -> Maybe (TopDecl n)
filterTopDecl = \case
  Directive _ d | isIdeDirective d -> Nothing
  Section anno s -> Just $ Section anno (filterSection s)
  other -> Just other

isIdeDirective :: Directive n -> Bool
isIdeDirective = \case
  LazyEval{}      -> True   -- #EVAL
  LazyEvalTrace{} -> True   -- #EVALTRACE
  Check{}         -> True   -- #CHECK
  Assert{}        -> True   -- #ASSERT
  AssertRefused{} -> True   -- #ASSERT REFUSED
  Contract{}      -> False  -- Keep #CONTRACT

-- | Remove every directive from a module AST, @#CONTRACT@ and @#TRACE@
-- included, which 'filterIdeDirectives' keeps. For a check that must evaluate
-- nothing of the file's own, whatever it holds: those directives are evaluated
-- by any evaluation of the module, and may fetch, post or fail.
filterEveryDirective :: Module n -> Module n
filterEveryDirective (MkModule anno imports section) =
  MkModule anno imports (dropSection section)

dropSection :: Section n -> Section n
dropSection (MkSection anno lvl heading mgiven decls) =
  MkSection anno lvl heading mgiven (mapMaybe dropTopDecl decls)

dropTopDecl :: TopDecl n -> Maybe (TopDecl n)
dropTopDecl = \case
  Directive{} -> Nothing
  Section anno s -> Just $ Section anno (dropSection s)
  other -> Just other
