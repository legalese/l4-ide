{-# LANGUAGE LambdaCase #-}
module L4.DirectiveFilter
  ( filterIdeDirectives
  ) where

import Base
import L4.Syntax

-- | Remove IDE-specific directives from a module AST.
--
-- Filters out:
--   - LazyEval (#EVAL)
--   - LazyEvalTrace (#EVALTRACE)
--   - Check (#CHECK)
--   - Contract (#TRACE)
--   - Assert (#ASSERT)
--   - AssertRefused (#ASSERT REFUSED)
--
-- Keeps every declaration (DECIDE, DECLARE, ASSUME, etc.).
--
-- @l4 batch@ and the REPL print a module through this filter, add a directive
-- of their own and run the text; the service drops the same directives from
-- the source before it runs an export. A directive defines nothing the rest of
-- the module can refer to, so a #TRACE left in would only run once per case,
-- ahead of the answer asked for, and could turn that case into a refusal or an
-- error that is the trace's and not the rule's.
filterIdeDirectives :: Module n -> Module n
filterIdeDirectives (MkModule anno imports section) =
  MkModule anno imports (filterSection section)

filterSection :: Section n -> Section n
filterSection (MkSection anno lvl heading decls) =
  MkSection anno lvl heading (mapMaybe filterTopDecl decls)

filterTopDecl :: TopDecl n -> Maybe (TopDecl n)
filterTopDecl = \case
  Directive _ d | isIdeDirective d -> Nothing
  Section anno s -> Just $ Section anno (filterSection s)
  other -> Just other

-- | Every directive is one; the match is total so that a new directive is a
-- compile error here until someone decides whether a module that is run again
-- keeps it.
isIdeDirective :: Directive n -> Bool
isIdeDirective = \case
  LazyEval{}      -> True   -- #EVAL
  LazyEvalTrace{} -> True   -- #EVALTRACE
  Check{}         -> True   -- #CHECK
  Contract{}      -> True   -- #TRACE
  Assert{}        -> True   -- #ASSERT
  AssertRefused{} -> True   -- #ASSERT REFUSED
