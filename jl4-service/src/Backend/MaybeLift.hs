{-# LANGUAGE OverloadedStrings #-}
-- | The types the generated wrapper reads a request's inputs as
--
-- Each input is declared as a MAYBE, so that one that is missing, or sent as
-- null, decodes to NOTHING.
--
-- Example:
--   Original: DECLARE Inputs HAS x IS A BOOLEAN, y IS A NUMBER
--   Lifted:   DECLARE MaybeInputs HAS x IS A MAYBE BOOLEAN, y IS A MAYBE NUMBER
--
-- This allows JSON like {"x": true} (with y missing) to decode successfully,
-- with y becoming NOTHING.
module Backend.MaybeLift
  ( liftTypeToMaybe
  , stringConversionFn
  ) where

import Base
import L4.Print (prettyLayout)
import L4.Syntax (Type'(..), Resolved, getUnique)
import L4.TypeCheck.Environment (dateUnique, datetimeUnique, maybeUnique, timeUnique)

-- | The function the wrapper reads an input with when the input is sent as a
-- string that stands for something else: TODATE for a DATE, TOTIME for a TIME,
-- TODATETIME for a DATETIME, and the same for a MAYBE of one.
--
-- Nothing for every other type, one with a DATE further in among them: a
-- LIST OF DATE, or a record that is given DATE as its type, is decoded by
-- JSONDECODE, which reads the dates in it by their type. The wrapper has no
-- string to convert there, so TODATE applied to it does not check.
--
-- 'liftTypeToMaybe' declares an input as a MAYBE STRING exactly when this
-- gives a function, so the wrapper converts strings and nothing else.
stringConversionFn :: Type' Resolved -> Maybe Text
stringConversionFn ty = case ty of
  TyApp _ n [inner] | getUnique n == maybeUnique -> conversion inner
  _ -> conversion ty
  where
    conversion (TyApp _ n [])
      | getUnique n == dateUnique     = Just "TODATE"
      | getUnique n == timeUnique     = Just "TOTIME"
      | getUnique n == datetimeUnique = Just "TODATETIME"
    conversion _ = Nothing

-- | The type the wrapper declares an input as
--
-- The type is read from the type itself, and not from the text it prints as: a
-- type argument that has arguments of its own is printed in brackets
-- (@LIST OF (MAYBE OF NUMBER)@), and a reading of the text by its prefixes
-- (@MAYBE @, @LIST OF @) took the bracketed element as a type of another kind.
-- The built-in types are told apart by their uniques, as
-- "Backend.CodeGen" tells them apart.
--
-- For DATE, TIME and DATETIME, and a MAYBE of one:
--   MAYBE STRING, which CodeGen converts ('stringConversionFn')
--
-- For any other MAYBE:
--   The type as it is, since the value is passed to the rule as it is.
--
-- For any other type:
--   MAYBE the type, bracketed when it has arguments of its own. Only the input
--   as a whole is wrapped: the wrapper unwraps that one MAYBE and passes on what
--   is inside, so the inside has to be what the rule takes. A LIST OF NUMBER is
--   a MAYBE (LIST OF NUMBER), and not a list of MAYBE NUMBER, which a rule that
--   takes a LIST OF NUMBER does not accept. A null in a list or in a record's
--   field is read by the JSON decoder: NOTHING where the type is a MAYBE, and an
--   error where it is not.
liftTypeToMaybe :: Type' Resolved -> Text
liftTypeToMaybe ty
  | isJust (stringConversionFn ty) = "MAYBE STRING"
  | TyApp _ n [_] <- ty, getUnique n == maybeUnique = prettyLayout ty
  -- A type of more than one word is bracketed: @MAYBE EITHER OF STRING, NUMBER@
  -- and @MAYBE Box OF NUMBER@ do not parse.
  | otherwise = "MAYBE " <> bracketed ty

-- | A type as one argument of MAYBE: bracketed, unless it is a name.
bracketed :: Type' Resolved -> Text
bracketed ty = case ty of
  TyApp _ _ (_ : _) -> brackets
  Fun {} -> brackets
  Forall {} -> brackets
  _ -> prettyLayout ty
  where
    brackets = "(" <> prettyLayout ty <> ")"
