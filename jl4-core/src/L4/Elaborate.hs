-- | Elaborate record update: @alice BUT WITH age IS 31@ becomes the total
-- construction the rest of the compiler already understands.
--
-- The surface and the AST node are @specs\/todo\/RECORD-UPDATE-SPEC.md@ R2 and
-- R3; this module is R3.1. An 'L4.Syntax.Update' survives type checking, so the
-- printers re-emit what the author wrote and the editor hovers it, and this
-- pass then rewrites it into an ordinary, /total/ 'L4.Syntax.AppNamed':
--
-- > older MEANS alice BUT WITH age IS 31
-- > -- elaborates to:
-- > older MEANS Person WITH name IS alice's name, age IS 31, email IS alice's email
--
-- so that whatever evaluates or translates the module sees a shape it already
-- handles.
--
-- == Who runs it
--
-- Whatever gives a module a meaning calls 'elaborateUpdates' on the module it is
-- handed, as its first step: the evaluator ('L4.EvaluateLazy') and each of the
-- translators to another system. No caller of those has to know about updates,
-- and a module with none in it comes back untouched.
--
-- Whatever shows a module to a person takes it as written: the printers, the
-- editor, @l4 format@, @l4 nlg@ and @l4 render@.
--
-- A new consumer of a checked module that looks at the shape of an expression
-- has to make the same choice. Most such code ends in a catch-all case, so
-- forgetting is not a compile error.
--
-- == Why this is not 'L4.Desugar'
--
-- Running it inside the type checker, beside
-- 'L4.Desugar.desugarComputedFields', would mean that the checked module no
-- longer held what the author wrote: hovering @BUT@ would find nothing, and
-- @l4 batch@ would print the construction instead of the change.
--
-- == Order against 'L4.Discharge'
--
-- The evaluator discharges first and elaborates second. Discharge turns a
-- reference to a rule that reads a section input into a call, and elaboration
-- binds a base that is a call once; the other way round the call would be made
-- once for each carried field.
module L4.Elaborate
  ( elaborateUpdates
  , elaborateExprs
  ) where

import Base
import qualified Base.Map as Map
import qualified Base.Text as Text

import qualified Optics

import L4.Annotation (emptyAnno)
import L4.Syntax

-- | Rewrite every record update in a checked module into the construction it
-- means.
--
-- Bottom-up, so a nested update — in a field value, or as the base of another
-- update — is already a plain construction by the time its parent is rewritten.
--
-- A module with no update in it is returned unchanged and not rebuilt. Running
-- it on a module that has already been elaborated changes nothing.
--
-- An update the checker could not resolve carries no 'UpdateTarget' and is left
-- as it stands: that module has a type error and is not going to be run.
elaborateUpdates :: Module Resolved -> Module Resolved
elaborateUpdates m@(MkModule _ moduleUri _)
  | not (any hasUpdate (Optics.toListOf (Optics.gplate @(Expr Resolved)) m)) = m
  | otherwise =
      evalState
        (Optics.traverseOf (Optics.gplate @(Expr Resolved)) (elaborate 'u' moduleUri) m)
        0

-- | 'elaborateUpdates' for expressions a caller holds apart from their module.
-- The names it makes are marked so that they cannot meet the module's own.
elaborateExprs :: Traversable t => t (Expr Resolved) -> t (Expr Resolved)
elaborateExprs es
  | not (any hasUpdate es) = es
  | otherwise = evalState (traverse (elaborate 'v' apart) es) 0
  where
    apart = toNormalizedUri (Uri "jl4-elaborate:")

hasUpdate :: Expr Resolved -> Bool
hasUpdate = Optics.anyOf (Optics.cosmosOf (Optics.gplate @(Expr Resolved))) \ case
  Update {} -> True
  _         -> False

-- | Elaborate every update in one expression, numbering the names it makes.
elaborate :: Char -> NormalizedUri -> Expr Resolved -> State Int (Expr Resolved)
elaborate sort_ uri = Optics.transformMOf (Optics.gplate @(Expr Resolved)) rewrite
 where
  rewrite :: Expr Resolved -> State Int (Expr Resolved)
  rewrite (Update ann base nes (Just target)) = do
    let
      written = Map.fromList [ (getUnique r, ne) | ne@(MkNamedExpr _ r _) <- nes ]
      carries = any (\ (u, _) -> not (Map.member u written)) target.fields
    -- With no field to carry, nothing projects the base, so there is nothing to
    -- bind: an update that writes every field is a plain construction.
    (wrap, self) <- if carries then bindBase base else pure (id, base)
    let
      row field@(u, _) = Map.findWithDefault (carried self field) u written
      rows = map row target.fields
    pure $ wrap (AppNamed ann (reference target.constructor) rows (Just [0 .. length rows - 1]))
  rewrite e = pure e

  -- A field the author did not write: @f IS <base>'s f@. The evaluator reads a
  -- projection as the field's selector applied to the record, and the selector
  -- has the same 'Unique' as the constructor's parameter.
  carried self field =
    MkNamedExpr emptyAnno (reference field) (Proj emptyAnno self (reference field))

  reference (u, raw) =
    let n = MkName emptyAnno raw
    in Ref n u n

  -- The carried fields are projections OF THE BASE, so a base that is not
  -- already a name would be repeated once for each of them, and with it any
  -- @FETCH@, @POST@ or ledger write it performs. Bind it once instead
  -- (RECORD-UPDATE-SPEC R3.1, obligation 1):
  --
  -- > (spouseOf bob) BUT WITH age IS 31
  -- > -- becomes
  -- > LET b BE spouseOf bob IN Person WITH name IS b's name, age IS 31, …
  --
  -- @App _ n []@ is a name, and the only shape that needs no binding: after
  -- discharge, a rule that has to be given anything is no longer one.
  bindBase :: Expr Resolved -> State Int (Expr Resolved -> Expr Resolved, Expr Resolved)
  bindBase b@(App _ _ []) = pure (id, b)
  bindBase b = do
    i <- get
    put (i + 1)
    let
      -- The leading underscore cannot be written in source.
      nm = MkName emptyAnno (NormalName ("_updateBase" <> Text.pack (show i)))
      d  = Def (MkUnique sort_ i uri) nm
      decl =
        LocalDecide emptyAnno
          (MkDecide emptyAnno
            (MkTypeSig emptyAnno (MkGivenSig emptyAnno []) Nothing)
            (MkAppForm emptyAnno d [] Nothing)
            b)
    pure (LetIn emptyAnno [decl], App emptyAnno d [])
