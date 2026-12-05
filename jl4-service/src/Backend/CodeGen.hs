{-# LANGUAGE OverloadedStrings #-}
module Backend.CodeGen
  ( generateEvalWrapper
  , GeneratedCode(..)
  , AnswerShape(..)
  , RequiredInput(..)
  , stringConversionFn
  -- Exported for testing
  , inputFieldName
  , transformJsonKeys
  , escapeAsL4String
  ) where

import Base
import qualified Data.Aeson as Aeson
import qualified Data.Aeson.Key as AesonKey
import qualified Data.Aeson.KeyMap as AesonKeyMap
import qualified Data.Text as Text
import qualified Data.Text.Lazy as TL
import qualified Data.Text.Lazy.Encoding as TL
import L4.Lexer (showStringLit)
import L4.Print (quoteIfNeeded)
import L4.Syntax (Type'(..), Resolved, getUnique)
import L4.TypeCheck.Environment (booleanUnique, dateUnique, timeUnique, datetimeUnique, maybeUnique)
import Backend.Api (TraceLevel(..))
import Backend.MaybeLift (liftTypeToMaybe)

-- | Determine if a type needs string→value conversion from JSON input.
-- Returns the conversion function name (e.g. "TODATE", "TOTIME", "TODATETIME")
-- or Nothing if no conversion is needed.
stringConversionFn :: Type' Resolved -> Maybe Text
stringConversionFn ty = coreConversion (unwrapMaybe ty)
  where
    coreConversion (TyApp _ name [])
      | getUnique name == dateUnique     = Just "TODATE"
      | getUnique name == timeUnique     = Just "TOTIME"
      | getUnique name == datetimeUnique = Just "TODATETIME"
    coreConversion _ = Nothing
    -- Unwrap MAYBE layers to get to the core type
    unwrapMaybe :: Type' Resolved -> Type' Resolved
    unwrapMaybe (TyApp _ _ [inner]) = unwrapMaybe inner
    unwrapMaybe t = t

-- | Check if a type is MAYBE X (one level)
isMaybeType :: Type' Resolved -> Bool
isMaybeType (TyApp _ name [_]) = getUnique name == maybeUnique
isMaybeType _ = False

-- | Quote an identifier with backticks unless it is a plain identifier: a
-- letter followed by letters, digits and underscores, as the lexer reads one.
-- A space is not the only character that needs them: @self-employed@ unquoted
-- lexes as @self - employed@. Every name this module generates goes through
-- here, including the variables it names after an input.
quoteIdent :: Text -> Text
quoteIdent = quoteIfNeeded

-- | Prefix for InputArgs field names to avoid collision with source identifiers.
-- The generated InputArgs record creates accessor functions, which would otherwise
-- collide with GIVEN parameter names in the original source file.
-- We use a suffix approach: "name" -> "name (input)" to keep field names readable
-- while avoiding conflicts.
inputFieldName :: Text -> Text
inputFieldName name = name <> " (input)"

-- | Quote an InputArgs field name (which has been prefixed)
quoteInputField :: Text -> Text
quoteInputField = quoteIdent . inputFieldName

-- | Create a safe unwrapped variable name, backtick-quoted unless it is a
-- plain identifier, like `unwrapped_tranche number` or `unwrapped_net-income`
unwrappedVar :: Text -> Text
unwrappedVar name = quoteIdent ("unwrapped_" <> name)

-- | The placeholder for a BOOLEAN input the request did not supply.
-- It is an assumed term, so it costs nothing unless the rule reads it; if the
-- rule does read it, evaluation stops and names it. It used to be FALSE, which
-- answered the question for the caller (smucclaw/l4-ide#992).
notSuppliedTerm :: Text -> Text
notSuppliedTerm name = quoteIdent (name <> " (not supplied)")

-- | The variable a BOOLEAN input is bound to: its value, or its placeholder.
suppliedVar :: Text -> Text
suppliedVar name = quoteIdent ("supplied_" <> name)

-- | One ASSUME per BOOLEAN input, declaring its placeholder.
placeholderAssumes :: [((Text, Type' Resolved), Bool, Bool, Maybe Text, Bool)] -> [Text]
placeholderAssumes paramInfo =
  [ "ASSUME " <> notSuppliedTerm name <> " IS A BOOLEAN"
  | ((name, _), True, _, _, _) <- paramInfo
  ]

-- | The expression passed for one input, once the LET bindings and the
-- nested CONSIDER are in scope.
paramValueExpr :: (Text, Bool, Maybe Text, Bool) -> Text
paramValueExpr (name, isBoolean, convFn, isM)
  | isBoolean = suppliedVar name
  -- Originally MAYBE: pass field value directly (it's already MAYBE X)
  | isM, Just _ <- convFn = maybeConvertedVar name
  | isM       = "(args's " <> quoteInputField name <> ")"
  | Just _ <- convFn = convertedVar name
  | otherwise = unwrappedVar name

-- | The LET bindings an input needs before the call: a BOOLEAN binds its value
-- or its placeholder, and a MAYBE DATE/TIME/DATETIME binds its converted value.
-- Each right-hand side is given relative to its LET.
inputLetBindings :: [((Text, Type' Resolved), Bool, Bool, Maybe Text, Bool)] -> [(Text, [Text])]
inputLetBindings = mapMaybe binding
  where
    binding ((name, _), isB, _, convFn, isM)
      | isB =
          Just ( suppliedVar name
               , [ "CONSIDER args's " <> quoteInputField name
                 , "  WHEN JUST " <> unwrappedVar name <> " THEN " <> unwrappedVar name
                 , "  WHEN NOTHING THEN " <> notSuppliedTerm name
                 ] )
      | isM, Just fn <- convFn =
          Just ( maybeConvertedVar name
               , [ "CONSIDER args's " <> quoteInputField name
                 , "  WHEN JUST " <> unwrappedVar name <> " THEN " <> fn <> " " <> unwrappedVar name
                 , "  WHEN NOTHING THEN NOTHING"
                 ] )
      | otherwise = Nothing

-- | Nest LET bindings around a body, each body one level deeper than its LET.
-- L4's layout rule rejects a body at its LET's own column, so a flat chain does
-- not parse.
nestLets :: Int -> [(Text, [Text])] -> (Int -> [Text]) -> [Text]
nestLets level [] body = body level
nestLets level ((var, rhs) : rest) body =
  let indentStr = Text.replicate level "  "
  in [indentStr <> "LET " <> var <> " ="]
     ++ map ((indentStr <> "  ") <>) rhs
     ++ [indentStr <> "IN"]
     ++ nestLets (level + 1) rest body

-- | Result of code generation
data GeneratedCode = GeneratedCode
  { generatedWrapper :: Text
    -- ^ The L4 code to append after the filtered source
  , answerShape :: AnswerShape
    -- ^ How the wrapper's #EVAL delivers the function's answer
  , requiredInputs :: [RequiredInput]
    -- ^ The inputs the wrapper cannot go on without, in the order it unwraps
    -- them: every one that is neither a BOOLEAN nor a MAYBE. When one of them
    -- is absent, or is a DATE, TIME or DATETIME string that does not parse,
    -- the wrapper answers NOTHING without calling the function.
  }
  deriving (Show, Eq)

-- | How a generated wrapper's #EVAL delivers the function's answer.
data AnswerShape
  = WrappedInJust
    -- ^ @JUST answer@; or @NOTHING@, without calling the function, for the
    -- reasons given at 'requiredInputs'
  | Bare
    -- ^ the answer itself: a function with no inputs has nothing to decode
  deriving (Show, Eq)

-- | An input the wrapper cannot go on without.
data RequiredInput = RequiredInput
  { inputName :: Text
  , isRuleGiven :: Bool
    -- ^ one of the rule's own GIVENs, rather than an ASSUME
  , parsedAs :: Maybe Text
    -- ^ DATE, TIME or DATETIME, when the wrapper parses the input from a string
  }
  deriving (Show, Eq)

-- | Whether the wrapper unwraps an input with a nested CONSIDER, and so answers
-- NOTHING when it is absent: every input that is neither a BOOLEAN nor a MAYBE.
isRequiredInput :: ((Text, Type' Resolved), Bool, Bool, Maybe Text, Bool) -> Bool
isRequiredInput (_, isB, _, _, isM) = not isB && not isM

-- | The inputs for which 'isRequiredInput' holds.
requiredInputsOf :: [((Text, Type' Resolved), Bool, Bool, Maybe Text, Bool)] -> [RequiredInput]
requiredInputsOf ps =
  [ RequiredInput name isGiven (Text.drop 2 <$> convFn)  -- "TODATE" parses a DATE
  | p@((name, _), _, isGiven, convFn, _) <- ps, isRequiredInput p ]

-- | Generate L4 wrapper code for JSONDECODE-based evaluation
--
-- Uses deep Maybe lifting: ALL parameters are wrapped in MAYBE types,
-- allowing JSON null/missing values to decode to NOTHING.
--
-- A BOOLEAN parameter that decodes to NOTHING is bound to its placeholder
-- assumed term ('notSuppliedTerm'): a rule that never reads it still
-- short-circuits to an answer, and a rule that does read it stops and names it.
--
-- For non-BOOLEAN parameters, NOTHING propagates as an omitted/unknown value.
--
-- ASSUME params are injected as LET bindings before the function call,
-- shadowing any global ASSUME declarations with the provided values.
generateEvalWrapper
  :: Text                         -- ^ Target function name
  -> [(Text, Type' Resolved)]     -- ^ GIVEN parameter names and types (passed as function args)
  -> [(Text, Type' Resolved)]     -- ^ ASSUME parameter names and types (injected as LET bindings)
  -> Aeson.Value                  -- ^ Input arguments as JSON object
  -> TraceLevel                   -- ^ Whether to generate EVAL or EVALTRACE
  -> Either Text GeneratedCode
generateEvalWrapper funName givenParams assumeParams inputJson traceLevel = do
  let allParams = givenParams <> assumeParams
  -- Handle zero-parameter functions: no wrapper needed, just eval directly
  if null allParams
    then Right GeneratedCode
      { generatedWrapper = Text.unlines
          [ ""
          , "-- ========== GENERATED WRAPPER =========="
          , ""
          , generateSimpleEval funName traceLevel
          ]
      , answerShape = Bare
      , requiredInputs = []
      }
    else
      -- Deep Maybe lifting: all parameters get MAYBE types
      let -- Check if a type is exactly BOOLEAN (not LIST OF BOOLEAN, etc.)
          -- Compare unique symbolically rather than via string comparison
          isBooleanType :: Type' Resolved -> Bool
          isBooleanType (TyApp _ name []) = getUnique name == booleanUnique
          isBooleanType _ = False
          -- Annotate GIVEN params with (type info, isBoolean, isGiven, convFn, isMaybe)
          givenParamInfo = map (\(name, ty) -> ((name, ty), isBooleanType ty, True, stringConversionFn ty, isMaybeType ty)) givenParams
          -- Annotate ASSUME params with (type info, isBoolean, isGiven, convFn, isMaybe)
          assumeParamInfo = map (\(name, ty) -> ((name, ty), isBooleanType ty, False, stringConversionFn ty, isMaybeType ty)) assumeParams
          allParamInfo = givenParamInfo <> assumeParamInfo
      in Right GeneratedCode
      { generatedWrapper = Text.unlines $
          [ ""
          , "-- ========== GENERATED WRAPPER (Deep Maybe Lifting) =========="
          ] ++
          placeholderAssumes allParamInfo ++
          [ ""
          , generateInputRecordLifted allParams
          , ""
          , generateDecoder
          , ""
          , generateJsonPayload inputJson
          , ""
          , generateEvalDirectiveLiftedWithAssumes funName givenParamInfo assumeParamInfo traceLevel
          ]
      , answerShape = WrappedInJust
      , requiredInputs = requiredInputsOf allParamInfo
      }

-- | Generate simple EVAL/EVALTRACE for zero-parameter functions
generateSimpleEval :: Text -> TraceLevel -> Text
generateSimpleEval funName traceLevel =
  case traceLevel of
    TraceNone -> "#EVAL " <> funName
    TraceFull -> "#EVALTRACE " <> funName

-- | Generate DECLARE for input record with ALL parameters lifted to MAYBE
-- This enables uniform handling of null/missing JSON values
--
-- One field per line, each indented, with no separating commas: a leading @, @
-- after a field whose type is an application (@MAYBE OF NUMBER@) does not parse
-- ("incorrect indentation"), because the next line's comma is read as another
-- argument of the type. That failed every request to a function with such an
-- input before another input, which is why a MAYBE written out, or a synonym
-- for one, could not be followed by another input on the wrapper path.
generateInputRecordLifted :: [(Text, Type' Resolved)] -> Text
generateInputRecordLifted params = Text.unlines $
  ["DECLARE InputArgs HAS"] ++
  map formatField (zip [0::Int ..] params)
  where
    formatField (_idx, (name, ty)) =
      let indent = "  " :: Text
          -- Lift ALL types to MAYBE
          tyText = liftTypeToMaybe ty
          -- Use prefixed field names to avoid collision with source identifiers
          quotedFieldName = quoteInputField name
      in indent <> quotedFieldName <> " IS A " <> tyText

-- | Generate typed decoder function
generateDecoder :: Text
generateDecoder = Text.unlines
  [ "GIVEN jsn IS A STRING"
  , "GIVETH AN EITHER STRING InputArgs"
  , "decodeArgs jsn MEANS JSONDECODE jsn"
  ]

-- | Generate JSON payload as L4 string literal
-- Transforms JSON keys to match the renamed InputArgs field names
generateJsonPayload :: Aeson.Value -> Text
generateJsonPayload json =
  "DECIDE inputJson IS " <> escapeAsL4String (transformJsonKeys json)

-- | Transform JSON object keys to match InputArgs field names
-- Adds " (input)" suffix to all top-level keys to match the collision-avoiding
-- field names in the generated InputArgs record.
transformJsonKeys :: Aeson.Value -> Aeson.Value
transformJsonKeys (Aeson.Object obj) =
  Aeson.Object $ AesonKeyMap.fromList $ map transformPair $ AesonKeyMap.toList obj
  where
    transformPair (key, val) =
      (AesonKey.fromText (inputFieldName (AesonKey.toText key)), val)
transformJsonKeys other = other

-- | Escape JSON value as an L4 string literal
-- Uses L4's own showStringLit which handles all escape sequences correctly
-- (backslashes, quotes, control characters, etc.)
escapeAsL4String :: Aeson.Value -> Text
escapeAsL4String val =
  let jsonText = TL.toStrict $ TL.decodeUtf8 $ Aeson.encode val
  in showStringLit jsonText

-- | Generate EVAL or EVALTRACE with deep Maybe lifting, handling both GIVEN and ASSUME params.
--
-- GIVEN params are passed as function arguments.
-- ASSUME params are injected as LET bindings before the function call.
--
-- Type signature: [((name, type), isBoolean, isGiven, convFn, isMaybe)]
-- convFn: Just "TODATE"/"TOTIME"/"TODATETIME" if type needs string->value conversion, Nothing otherwise
-- isMaybe=True means the parameter's original type is already MAYBE X, so we
-- should NOT unwrap the value (pass it directly as MAYBE X to the function).
generateEvalDirectiveLiftedWithAssumes
  :: Text
  -> [((Text, Type' Resolved), Bool, Bool, Maybe Text, Bool)]  -- ^ GIVEN params: ((name, type), isBoolean, isGiven=True, convFn, isMaybe)
  -> [((Text, Type' Resolved), Bool, Bool, Maybe Text, Bool)]  -- ^ ASSUME params: ((name, type), isBoolean, isGiven=False, convFn, isMaybe)
  -> TraceLevel
  -> Text
generateEvalDirectiveLiftedWithAssumes funName givenParamInfo assumeParamInfo traceLevel =
  let directive = case traceLevel of
        TraceNone -> "#EVAL"
        TraceFull -> "#EVALTRACE"

      -- All params for unwrapping
      allParams = givenParamInfo <> assumeParamInfo

      -- Params that need CONSIDER unwrapping:
      -- non-boolean AND not originally-MAYBE (isMaybe=False)
      nonBoolNonMaybeParams = filter isRequiredInput allParams

      -- Generate argument expressions for GIVEN params only (in original order)
      givenArgExprs = map snd $ sortOn fst $
        [(idx, paramValueExpr (name, isB, convFn, isM))
        | (idx, ((name, _), isB, _, convFn, isM)) <- zip [0 :: Int ..] givenParamInfo]

      -- Build function call with only GIVEN params as arguments
      -- Quote function name if it contains spaces
      quotedFunName = quoteIdent funName
      functionCall = if null givenArgExprs
        then quotedFunName
        else quotedFunName <> " " <> Text.unwords givenArgExprs

      -- Wrap function call with LET bindings for ASSUME params
      wrapWithAssumes :: Text -> Text
      wrapWithAssumes innerExpr = foldr wrapOne innerExpr assumeParamInfo
        where
          wrapOne ((name, _), isB, _, convFn, isM) expr =
            let quotedName = quoteIdent name
                valueExpr = paramValueExpr (name, isB, convFn, isM)
            in "LET " <> quotedName <> " = " <> valueExpr <> " IN " <> expr

      -- The innermost expression (wrapped function call in JUST)
      innerCall = "JUST (" <> wrapWithAssumes functionCall <> ")"

      -- After the decode: LET bindings for BOOLEAN and MAYBE DATE/TIME/DATETIME
      -- params, then a nested CONSIDER for params that need unwrapping, then the call.
      body level
        | null nonBoolNonMaybeParams = [Text.replicate level "  " <> innerCall]
        | otherwise = generateNestedConsiderWithAssumes nonBoolNonMaybeParams functionCall assumeParamInfo level

  in Text.unlines $
       [ directive
       , "  CONSIDER decodeArgs inputJson"
       , "    WHEN RIGHT args THEN"
       ] ++
       nestLets 3 (inputLetBindings allParams) body ++
       [ "    WHEN LEFT error THEN NOTHING"
       ]

-- | Generate nested CONSIDER for unwrapping non-boolean, non-MAYBE values,
-- with LET bindings for ASSUME params at the innermost level.
-- For types needing conversion (DATE/TIME/DATETIME), adds an additional CONSIDER
-- to convert string -> typed value via TODATE/TOTIME/TODATETIME.
generateNestedConsiderWithAssumes
  :: [((Text, Type' Resolved), Bool, Bool, Maybe Text, Bool)]  -- ^ Params to unwrap (non-boolean, non-MAYBE)
  -> Text                                                       -- ^ Function call (GIVEN args only)
  -> [((Text, Type' Resolved), Bool, Bool, Maybe Text, Bool)]  -- ^ ASSUME params for LET bindings
  -> Int                                                        -- ^ Indentation level
  -> [Text]
generateNestedConsiderWithAssumes [] functionCall assumeParamInfo indent =
  let indentStr = Text.replicate indent "  "
      -- Wrap function call with LET bindings for ASSUME params
      wrapWithAssumes :: Text -> Text
      wrapWithAssumes innerExpr = foldr wrapOne innerExpr assumeParamInfo
        where
          wrapOne ((name, _), isB, _, convFn, isM) expr =
            let quotedName = quoteIdent name
                valueExpr = paramValueExpr (name, isB, convFn, isM)
            in "LET " <> quotedName <> " = " <> valueExpr <> " IN " <> expr
  in [indentStr <> "JUST (" <> wrapWithAssumes functionCall <> ")"]
generateNestedConsiderWithAssumes (((name, _), _, _, convFn, _):rest) functionCall assumeParamInfo indent =
  let indentStr = Text.replicate indent "  "
      quotedFieldName = quoteInputField name
  in case convFn of
     Just fn ->
       -- Type needs string->value conversion: unwrap MAYBE STRING, then convert
       [ indentStr <> "CONSIDER args's " <> quotedFieldName
       , indentStr <> "  WHEN JUST " <> unwrappedVar name <> " THEN"
       , indentStr <> "    CONSIDER " <> fn <> " " <> unwrappedVar name
       , indentStr <> "      WHEN JUST " <> convertedVar name <> " THEN"
       ] ++
       generateNestedConsiderWithAssumes rest functionCall assumeParamInfo (indent + 4) ++
       [ indentStr <> "      WHEN NOTHING THEN NOTHING  -- parse failed"
       , indentStr <> "  WHEN NOTHING THEN NOTHING"
       ]
     Nothing ->
       -- No conversion needed: just unwrap the MAYBE
       [ indentStr <> "CONSIDER args's " <> quotedFieldName
       , indentStr <> "  WHEN JUST " <> unwrappedVar name <> " THEN"
       ] ++
       generateNestedConsiderWithAssumes rest functionCall assumeParamInfo (indent + 2) ++
       [ indentStr <> "  WHEN NOTHING THEN NOTHING"
       ]

-- | Create a variable name for converted values (DATE/TIME/DATETIME from string)
convertedVar :: Text -> Text
convertedVar name = quoteIdent ("converted_" <> name)

-- | Create a variable name for MAYBE converted values
-- Used when the original type is MAYBE DATE/TIME/DATETIME (string->value conversion preserving MAYBE)
maybeConvertedVar :: Text -> Text
maybeConvertedVar name = quoteIdent ("maybeConverted_" <> name)
