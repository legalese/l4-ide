{-# LANGUAGE OverloadedStrings #-}
-- | Deep Maybe lifting for partial evaluation
--
-- Transforms types by wrapping them in MAYBE at every level, enabling
-- uniform handling of missing/null values in JSON input.
--
-- Example:
--   Original: DECLARE Inputs HAS x IS A BOOLEAN, y IS A NUMBER
--   Lifted:   DECLARE MaybeInputs HAS x IS A MAYBE BOOLEAN, y IS A MAYBE NUMBER
--
-- This allows JSON like {"x": true} (with y missing) to decode successfully,
-- with y becoming NOTHING.
module Backend.MaybeLift
  ( liftTypeToMaybe
  ) where

import Base
import L4.Print (prettyLayout)
import L4.Syntax (Type'(..), Resolved, getUnique)
import L4.TypeCheck.Environment
  ( booleanUnique, dateUnique, datetimeUnique, listUnique, maybeUnique, numberUnique, stringUnique, timeUnique )

-- | Lift a type to MAYBE, handling primitives and complex types
--
-- The type is read from the type itself, and not from the text it prints as: a
-- type argument that has arguments of its own is printed in brackets
-- (@LIST OF (MAYBE OF NUMBER)@), and a reading of the text by its prefixes
-- (@MAYBE @, @LIST OF @) took the bracketed element as a type of another kind.
-- The built-in types are told apart by their uniques, as
-- "Backend.CodeGen" tells them apart.
--
-- For primitives (BOOLEAN, NUMBER, STRING):
--   lift BOOLEAN = MAYBE BOOLEAN
--
-- For DATE, TIME and DATETIME:
--   MAYBE STRING, which CodeGen converts (TODATE, TOTIME, TODATETIME)
--
-- For records, enumerations and any other type:
--   MAYBE the type, bracketed when it has arguments of its own; the JSON
--   decoder handles the nulls of a record's fields.
--
-- For lists:
--   LIST OF a becomes MAYBE (LIST OF (lift a))
--
-- For already-MAYBE types:
--   Don't double-wrap. The value is passed to the rule as it is, so the type
--   stays what the rule takes, except that MAYBE DATE, MAYBE TIME and MAYBE
--   DATETIME are read as MAYBE STRING.
--   MAYBE BOOLEAN stays as MAYBE BOOLEAN
--   MAYBE (LIST OF BOOLEAN) stays as it is
liftTypeToMaybe :: Type' Resolved -> Text
liftTypeToMaybe ty = case ty of
  -- DATE, TIME and DATETIME are read as a STRING: JSON has none of them, and
  -- CodeGen adds the conversion (TODATE, TOTIME, TODATETIME) when it unwraps the
  -- value.
  TyApp _ n [] | isTemporal n -> "MAYBE STRING"
  -- Primitive types - wrap in MAYBE
  TyApp _ n [] | isPrimitive n -> "MAYBE " <> prettyLayout ty
  -- LIST OF - wrap list and lift element type
  TyApp _ n [element] | getUnique n == listUnique ->
    "MAYBE (LIST OF (" <> liftTypeToMaybe element <> "))"
  -- Already wrapped in MAYBE
  TyApp _ n [inner] | getUnique n == maybeUnique -> case inner of
    TyApp _ m [] | isTemporal m -> "MAYBE STRING"
    _ -> prettyLayout ty
  -- Other types (records, enums, custom types) - just wrap in MAYBE
  -- The JSON decoder will handle field-level nulls. A type of more than one
  -- word is bracketed: @MAYBE EITHER OF STRING, NUMBER@ and @MAYBE Box OF
  -- NUMBER@ do not parse.
  _ -> "MAYBE " <> bracketed ty
  where
    isPrimitive n = getUnique n `elem` [booleanUnique, numberUnique, stringUnique]
    isTemporal n = getUnique n `elem` [dateUnique, timeUnique, datetimeUnique]

-- | A type as one argument of MAYBE: bracketed, unless it is a name.
bracketed :: Type' Resolved -> Text
bracketed ty = case ty of
  TyApp _ _ (_ : _) -> brackets
  Fun {} -> brackets
  Forall {} -> brackets
  _ -> prettyLayout ty
  where
    brackets = "(" <> prettyLayout ty <> ")"
