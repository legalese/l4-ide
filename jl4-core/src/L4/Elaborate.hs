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
-- The evaluator expands each update when it reaches it ('construction'), so a
-- module without one pays nothing. The service holds an evaluation to a memory
-- limit, and walking the whole module before each one was enough to break it.
--
-- A translator to another system calls 'elaborateUpdates' on the module it is
-- handed, as its first step.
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
-- The evaluator discharges the module first and expands updates afterwards, as
-- it reaches them. Discharge turns a reference to a rule that reads a section
-- input into a call, and a base that is a call is bound once; the other way
-- round the call would be made once for each carried field.
module L4.Elaborate
  ( elaborateUpdates
  , elaborateExprs
  , construction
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
  rewrite e@Update{} = do
    i <- get
    put (i + 1)
    let name = "_updateBase" <> Text.pack (show i)
    pure (fromMaybe e (construction name (MkUnique sort_ i uri) e))
  rewrite e = pure e

-- | The construction one update means, leaving any update inside it as it is.
-- The name and 'Unique' are for what holds the base, if it has to be bound.
-- 'Nothing' for anything but an update the checker resolved.
construction :: Text -> Unique -> Expr Resolved -> Maybe (Expr Resolved)
construction holder unique = \ case
  Update ann base nes (Just target) -> Just (wrap (AppNamed ann ctor rows order))
   where
    written = Map.fromList [ (getUnique r, ne) | ne@(MkNamedExpr _ r _) <- nes ]
    carries = any (\ (u, _) -> not (Map.member u written)) target.fields
    ctor = reference target.constructor
    rows = map row target.fields
    order = Just [0 .. length rows - 1]
    row field@(u, _) = Map.findWithDefault (carried field) u written

    -- A field the author did not write: @f IS <base>'s f@. The evaluator reads
    -- a projection as the field's selector applied to the record, and the
    -- selector has the same 'Unique' as the constructor's parameter.
    carried field =
      MkNamedExpr emptyAnno (reference field) (Proj emptyAnno self (reference field))

    -- The carried fields are projections OF THE BASE, so a base that is not
    -- already a name would be repeated once for each of them, and with it any
    -- @FETCH@, @POST@ or ledger write it performs. Bind it once instead
    -- (RECORD-UPDATE-SPEC R3.1, obligation 1):
    --
    -- > (spouseOf bob) BUT WITH age IS 31
    -- > -- becomes
    -- > LET b BE spouseOf bob IN Person WITH name IS b's name, age IS 31, …
    --
    -- @App _ n []@ is a name, and needs no binding: after discharge, a rule
    -- that has to be given anything is no longer one. Nor does a base nothing
    -- is carried from, since nothing projects it.
    (wrap, self) = case base of
      App _ _ [] -> (id, base)
      _ | not carries -> (id, base)
        | otherwise -> (LetIn emptyAnno [binding], App emptyAnno holderName [])
    -- The leading underscore cannot be written in source.
    holderName = Def unique (MkName emptyAnno (NormalName holder))
    binding =
      LocalDecide emptyAnno
        (MkDecide emptyAnno
          (MkTypeSig emptyAnno (MkGivenSig emptyAnno []) Nothing)
          (MkAppForm emptyAnno holderName [] Nothing)
          base)
  _ -> Nothing
 where
  reference (u, raw) =
    let n = MkName emptyAnno raw
    in Ref n u n
