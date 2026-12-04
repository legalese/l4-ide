-- | Basic tests for the L4 MLIR compiler.
--
-- Tests the MLIR IR construction and emission (no external toolchain needed).
-- Integration tests that require mlir-opt / wasmtime are separate.
module Main (main) where

import qualified Data.Text as Text
import System.Exit (ExitCode (..), exitFailure, exitSuccess)
import System.Directory (findExecutable)
import System.Environment (lookupEnv)
import System.FilePath ((</>))
import System.IO.Temp (withSystemTempDirectory)
import System.Process (proc, readCreateProcessWithExitCode)

import qualified Data.Text as T
import qualified Data.Text.IO as TIO

import L4.MLIR.IR
import L4.MLIR.Emit (renderMLIR)
import L4.MLIR.Dialect.Func
import L4.MLIR.Dialect.Arith
import L4.MLIR.Dialect.SCF
import L4.MLIR.Runtime.Builtins (builtinDeclarations)
import L4.MLIR.Lower (lowerProgramWithInfo, lowerProgramWithDiagnostics)
import L4.MLIR.Pipeline (compileToMLIR)
import L4.MLIR.Schema (bundleExports, applyDiagnostics, encodeBundle, FunctionExport)

import qualified Data.Aeson as Aeson
import qualified Data.Aeson.Key as Aeson.Key
import qualified Data.Aeson.KeyMap as Aeson.KeyMap

import qualified Data.ByteString.Lazy as LBS
import qualified Data.Text.Encoding as TE
import qualified Control.Exception as E
import qualified Data.Map.Strict as Map
import qualified Data.Set as Set

import qualified L4.Lexer as Lexer
import qualified L4.Print as Print

import L4.API.VirtualFS (checkWithImports, checkWithImportsAndUri, emptyVFS, vfsFromList)
import L4.Import.Resolution (TypeCheckWithDepsResult(..), ResolvedImport(..))
import L4.TypeCheck (applyFinalSubstitution)
import L4.TypeCheck.Types (CheckResult(..), EntityInfo)

-- | 'L4.Import.Resolution.typecheckWithDependencies' leaves the main
-- module's @entityInfo@ un-substituted (it applies the substitution
-- only to imported modules), so test consumers like
-- 'enrichReturnTypes' would see 'InfVar' rather than the resolved
-- 'TyApp' for a @MEANS@-binding's inferred return type. The
-- production pipeline (LSP rules) substitutes via
-- 'applyFinalSubstitution' — mirror that here.
substitutedEntityInfo :: TypeCheckWithDepsResult -> EntityInfo
substitutedEntityInfo r =
  applyFinalSubstitution r.tcdSubstitution r.tcdUri r.tcdEntityInfo

-- | A party and an action whose names need backticks in L4 source are baked
-- into the schema as their PLAIN names, as bare strings a runtime that predates
-- the tag reads correctly, with @partyKind@ \/ @actionKind@ = @"name"@ beside
-- them so the new runtime can backtick them again in the trace's source text.
-- jl4-service spells them plain in an answer (@Backend.Jl4.partyText@ \/
-- @actionText@). Until 2026-10-13 the action was baked as source, backticks
-- included, because the reference printed it that way. An action that carries
-- a value stays rule source, with no kind key.
testDeonticNamesPlain :: IO Bool
testDeonticNamesPlain = do
  let src = T.unlines
        [ "DECLARE Party IS ONE OF `the seller`"
        , "DECLARE Action IS ONE OF `deliver the goods`"
        , ""
        , "@export Demo obligation"
        , "GIVETH A DEONTIC OF Party, Action"
        , "`demo` MEANS"
        , "    PARTY `the seller`"
        , "    MUST `deliver the goods`"
        , "    WITHIN 10"
        , "    HENCE FULFILLED"
        ]
  case schemaWithDiagnostics src of
    Left errs -> do
      putStrLn $ "\n    typecheck failed: " <> show errs
      pure False
    Right json -> do
      let checks :: [(String, Bool)]
          checks =
            [ ("party is a plain string",  T.isInfixOf "\"party\":\"the seller\"" json)
            , ("action is a plain string", T.isInfixOf "\"action\":\"deliver the goods\"" json)
            , ("party is tagged a name",   T.isInfixOf "\"partyKind\":\"name\"" json)
            , ("action is tagged a name",  T.isInfixOf "\"actionKind\":\"name\"" json)
            ]
      let failures = [name | (name, ok) <- checks, not ok]
      case failures of
        [] -> pure True
        _  -> do
          putStrLn $ "\n    failing checks: " <> show failures
          putStrLn $ "    json: " <> T.unpack (T.take 600 json)
          pure False

-- | The party of an explicit @BREACH BY@ is baked as its PLAIN name, as
-- jl4-service answers it, not as rule source with backticks: @lest.by@ is
-- @the borrower@, and the BECAUSE text stays the rule source it is.
testDeonticBreachByPlain :: IO Bool
testDeonticBreachByPlain = do
  let src = T.unlines
        [ "DECLARE Party IS ONE OF `the borrower`"
        , "DECLARE Action IS ONE OF `repay loan`"
        , ""
        , "@export Demo obligation"
        , "GIVETH A DEONTIC OF Party, Action"
        , "`demo` MEANS"
        , "    PARTY `the borrower`"
        , "    MUST `repay loan`"
        , "    WITHIN 30"
        , "    HENCE FULFILLED"
        , "    LEST BREACH BY `the borrower` BECAUSE \"not repaid\""
        ]
  case schemaWithDiagnostics src of
    Left errs -> do
      putStrLn $ "\n    typecheck failed: " <> show errs
      pure False
    Right json -> do
      let checks :: [(String, Bool)]
          checks =
            [ ("by is a plain name",    T.isInfixOf "\"by\":\"the borrower\"" json)
            , ("by is tagged a name",   T.isInfixOf "\"byKind\":\"name\"" json)
            , ("because is rule source", T.isInfixOf "\"because\":\"\\\"not repaid\\\"\"" json)
            ]
      let failures = [name | (name, ok) <- checks, not ok]
      case failures of
        [] -> pure True
        _  -> do
          putStrLn $ "\n    failing checks: " <> show failures
          putStrLn $ "    json: " <> T.unpack (T.take 600 json)
          pure False

-- | The tag of a @BREACH BY@ party survives a read and a write of the bundle,
-- and a bundle without it (compiled before the key existed) reads as it always
-- did: the party is source, and is written back without the key.
testDeonticBreachByRoundTrip :: IO Bool
testDeonticBreachByRoundTrip = do
  let src = T.unlines
        [ "DECLARE Party IS ONE OF `the borrower`"
        , "DECLARE Action IS ONE OF `repay loan`"
        , ""
        , "@export Demo obligation"
        , "GIVETH A DEONTIC OF Party, Action"
        , "`demo` MEANS"
        , "    PARTY `the borrower`"
        , "    MUST `repay loan`"
        , "    WITHIN 30"
        , "    HENCE FULFILLED"
        , "    LEST BREACH BY `the borrower` BECAUSE \"not repaid\""
        ]
      stripKey k v = case v of
        Aeson.Object o -> Aeson.Object (Aeson.KeyMap.map (stripKey k) (Aeson.KeyMap.delete (Aeson.Key.fromText k) o))
        Aeson.Array a  -> Aeson.Array (fmap (stripKey k) a)
        other          -> other
      rewrite :: Aeson.Value -> Either String T.Text
      rewrite v = do
        fe <- case v of
          Aeson.Object o | Just (Aeson.Object fns) <- Aeson.KeyMap.lookup "functions" o
                         , Just f <- Aeson.KeyMap.lookup "demo" fns -> Right f
          _ -> Left "no function demo in the bundle"
        fx <- either (Left . ("decode: " <>)) Right (decodeExport (Aeson.encode fe))
        pure (TE.decodeUtf8 (LBS.toStrict (Aeson.encode fx)))
      decodeExport :: LBS.ByteString -> Either String FunctionExport
      decodeExport = Aeson.eitherDecode
  case schemaWithDiagnostics src of
    Left errs -> do
      putStrLn $ "\n    typecheck failed: " <> show errs
      pure False
    Right json ->
      case Aeson.eitherDecode (LBS.fromStrict (TE.encodeUtf8 json)) of
        Left err -> putStrLn ("\n    bundle is not JSON: " <> err) >> pure False
        Right v -> case (rewrite v, rewrite (stripKey "byKind" v)) of
          (Right kept, Right older) -> do
            let checks :: [(String, Bool)]
                checks =
                  [ ("the tag survives a round trip",      T.isInfixOf "\"byKind\":\"name\"" kept)
                  , ("the party is still the plain name",  T.isInfixOf "\"by\":\"the borrower\"" kept)
                  , ("an older bundle reads without it",   T.isInfixOf "\"by\":\"the borrower\"" older)
                  , ("and is written back without it",     not (T.isInfixOf "byKind" older))
                  ]
                failures = [name | (name, ok) <- checks, not ok]
            if null failures then pure True else do
              putStrLn $ "\n    failing checks: " <> show failures
              pure False
          (a, b) -> putStrLn ("\n    " <> show (either id (const "ok") a, either id (const "ok") b)) >> pure False

-- | An action that carries a value is not a name: it is baked as the rule
-- source it is, as @Backend.Jl4.actionText@ prints it, with no @actionKind@;
-- only a bare name is baked plain and tagged.
testDeonticValueActionIsSource :: IO Bool
testDeonticValueActionIsSource = do
  let src = T.unlines
        [ "DECLARE Party IS ONE OF Alice"
        , "DECLARE Action IS ONE OF say HAS text IS A STRING"
        , ""
        , "@export Demo obligation"
        , "GIVETH A DEONTIC OF Party, Action"
        , "`demo` MEANS"
        , "    PARTY Alice"
        , "    MUST say \"pay\""
        , "    WITHIN 10"
        , "    HENCE FULFILLED"
        ]
  case schemaWithDiagnostics src of
    Left errs -> do
      putStrLn $ "\n    typecheck failed: " <> show errs
      pure False
    Right json -> do
      let want = "\"action\":\"say \\\"pay\\\"\""
      if T.isInfixOf want json && not (T.isInfixOf "\"actionKind\"" json)
        then pure True
        else do
          putStrLn $ "\n    expected " <> T.unpack want
          putStrLn $ "    json: " <> T.unpack (T.take 600 json)
          pure False

-- | The WASM runtime backticks a name in its trace's source text the way
-- L4's printer does ('Print.quoteIfNeeded'), and for that it carries its own copy
-- of the reserved words: the lexer's keywords, except those the grammar also
-- accepts as a name ('Print.keywordsUsableAsNames'). Read the copy out of the
-- runtime and compare it with the lexer's set, so a keyword added to the lexer
-- fails here until it is added to the runtime.
testReservedWordsInSync :: IO Bool
testReservedWordsInSync = do
  let paths = ["runtime/jl4-runtime.mjs", "jl4-mlir/runtime/jl4-runtime.mjs"]
      firstReadable [] = pure Nothing
      firstReadable (p : ps) = do
        r <- E.try (TIO.readFile p) :: IO (Either E.IOException T.Text)
        either (const (firstReadable ps)) (pure . Just) r
  mJs <- firstReadable paths
  case mJs of
    Nothing -> do
      putStrLn $ "\n    cannot read the runtime from " <> show paths
      pure False
    Just js -> do
      let between a b t = fst (T.breakOn b (snd (T.breakOn a t)))
          section = between "BEGIN L4_RESERVED_WORDS" "END L4_RESERVED_WORDS" js
          -- the words are the odd-numbered pieces between double quotes
          quoted t = [w | (i, w) <- zip [0 :: Int ..] (T.splitOn "\"" t), odd i]
          inRuntime = Set.fromList (quoted section)
          inLexer =
            Set.fromList (Map.keys Lexer.keywords)
              `Set.difference` Set.fromList Print.keywordsUsableAsNames
      if not (Set.null inRuntime) && inRuntime == inLexer
        then pure True
        else do
          putStrLn $ "\n    in the lexer, not the runtime: " <> show (Set.toList (inLexer `Set.difference` inRuntime))
          putStrLn $ "    in the runtime, not the lexer: " <> show (Set.toList (inRuntime `Set.difference` inLexer))
          pure False

main :: IO ()
main = do
  results <- sequence
    [ test "type emission"                     testTypeEmission
    , test "simple function"                   testSimpleFunction
    , test "if-then-else"                      testIfThenElse
    , test "builtin declarations"              testBuiltins
    , test "arithmetic ops"                    testArithOps
    , test "@export ASSUMEs become args"       testExportAssumePromotion
    , test "internal callers pass ASSUMEs on"  testInternalCallFillsAssumes
    , test "helper-read ASSUME threads through" testHelperReadAssumeThreaded
    , test "schema picks up imported DECLAREs" testSchemaUsesImportedDeclares
    , test "deontic contract baked into schema" testDeonticSchemaBaked
    , test "deontic party/action names are plain, tagged" testDeonticNamesPlain
    , test "deontic value-carrying action stays source" testDeonticValueActionIsSource
    , test "WASM trace reserved words match the lexer" testReservedWordsInSync
    , test "deontic BREACH BY party is plain" testDeonticBreachByPlain
    , test "deontic BREACH BY tag round-trips" testDeonticBreachByRoundTrip
    , test "plain fn stays supported"          testPlainFunctionSupported
    , test "REFUSE marks the export unsupported" testRefuseUnsupported
    , test "jl4-mlir run declines an unsupported export" testRunDeclinesUnsupported
    , test "an EVENT input is left out of the schema" $
        testExportRefused
          ["GIVEN e IS AN EVENT Party Act", "GIVETH A NUMBER", "`refused` MEANS 1"]
    , test "a function-typed input is left out of the schema" $
        testExportRefused
          ["GIVEN f IS A FUNCTION FROM NUMBER TO BOOLEAN", "GIVETH A NUMBER", "`refused` MEANS 1"]
    , test "a DEONTIC input is left out of the schema" $
        testExportRefused
          ["GIVEN d IS A DEONTIC Party Act", "GIVETH A NUMBER", "`refused` MEANS 1"]
    , test "an export of a record with a function field is left out of the schema" $
        testExportRefused
          ["GIVEN r IS A Rule", "GIVETH A NUMBER", "`refused` MEANS 1"]
    , test "a generic export is left out of the schema" $
        testExportRefused
          ["GIVEN a IS A TYPE", "      x IS AN a", "GIVETH AN a", "`refused` MEANS x"]
    , test "a MAYBE of a DEONTIC result is left out of the schema" $
        testExportRefused
          ["GIVETH A MAYBE (DEONTIC Party Act)", "`refused` MEANS NOTHING"]
    , test "a LIST of a DEONTIC result is left out of the schema" $
        testExportRefused
          ["GIVETH A LIST OF (DEONTIC Party Act)", "`refused` MEANS LIST (PARTY alice MUST ping WITHIN 3)"]
    , test "an EITHER with a DEONTIC result is left out of the schema" $
        testExportRefused
          ["GIVETH AN EITHER NUMBER (DEONTIC Party Act)", "`refused` MEANS LEFT 1"]
    , test "a synonym for a DEONTIC result is left out of the schema" $
        testExportRefused
          ["GIVETH A `Duty`", "`refused` MEANS PARTY alice MUST ping WITHIN 3"]
    , test "a DEONTIC result is compiled, as the service deploys it" testDeonticResultCompiled
    , test "a rule the check has nothing to say about is compiled" testPlainExportCompiled
    , test "deontic REFUSE after HENCE is unsupported" $
        testDeonticRefuse False ["MUST `pay`", "WITHIN 10", "HENCE REFUSE \"after payment\""]
    , test "deontic REFUSE after LEST is unsupported" $
        testDeonticRefuse False ["MUST `pay`", "WITHIN 10", "LEST REFUSE \"after a miss\""]
    , test "deontic REFUSE in a HENCE branch is unsupported" $
        testDeonticRefuse False ["MUST `pay`", "WITHIN 10", "HENCE IF `late` THEN REFUSE \"late payment\" ELSE FULFILLED"]
    , test "deontic HENCE branch with no REFUSE stays supported" $
        testDeonticRefuse True ["MUST `pay`", "WITHIN 10", "HENCE IF `late` THEN BREACH ELSE FULFILLED"]
    , test "deontic REFUSE in PROVIDED is unsupported" $
        testDeonticRefuse False ["MUST `pay` PROVIDED REFUSE \"no guard modelled\"", "WITHIN 10"]
    , test "deontic REFUSE in WITHIN is unsupported" $
        testDeonticRefuse False ["MUST `pay`", "WITHIN REFUSE \"no deadline modelled\""]
    , test "REFUSE in a called definition is unsupported" $
        testExportMark refuseMark [] (feeInYear oldFeeRefuses "`the old fee`")
    -- The lowering has no image of an EITHER (review of #779, 2026-11-17):
    -- a rule that answered n for RIGHT n answered 0 for {"RIGHT": [5]} and for
    -- 5, so an EITHER in the signature marks the export unsupported.
    , test "an EITHER input is unsupported" $
        testExportMark eitherMark [] (eitherExport ["GIVEN e IS AN EITHER STRING NUMBER"] "GIVETH A NUMBER" "`fee` e MEANS\n  CONSIDER e\n  WHEN RIGHT n THEN n\n  OTHERWISE 50")
    , test "an EITHER in a MAYBE input is unsupported" $
        testExportMark eitherMark [] (eitherExport ["GIVEN e IS A MAYBE (EITHER STRING NUMBER)"] "GIVETH A NUMBER" "`fee` e MEANS 1")
    , test "an EITHER in a record field of an input is unsupported" $
        testExportMark eitherMark [] (eitherExport ["GIVEN b IS A Claim"] "GIVETH A NUMBER" "`fee` b MEANS 1")
    , test "an EITHER behind a synonym in a list input is unsupported" $
        testExportMark eitherMark [] (eitherExport ["GIVEN es IS A LIST OF Amount"] "GIVETH A NUMBER" "`fee` es MEANS 1")
    , test "an EITHER result is unsupported" $
        testExportMark eitherMark [] (eitherExport ["GIVEN n IS A NUMBER"] "GIVETH AN EITHER STRING NUMBER" "`fee` n MEANS RIGHT n")
    , test "an export with no EITHER beside a record that holds one stays supported" $
        testExportMark Nothing [] (eitherExport ["GIVEN n IS A NUMBER"] "GIVETH A NUMBER" "`fee` n MEANS n")
    -- The runtime reads no tagged constructor, {"Card": {its fields}}, nor the
    -- oneOf of a type with both kinds (HATBOX, MULLET, 2026-11-18).
    , test "a constructor that carries data in an input is unsupported" $
        testExportMark taggedMark [] (taggedExport ["GIVEN p IS A Payment"] "GIVETH A NUMBER" "`fee` p MEANS 1")
    , test "a constructor that carries data in a result is unsupported" $
        testExportMark taggedMark [] (taggedExport ["GIVEN n IS A NUMBER"] "GIVETH A Payment" "`fee` n MEANS Cash")
    -- A type whose only constructor is named like it and carries fields is a
    -- record everywhere else; the lowering does not take it for one, so it
    -- stays unsupported, with a reason that names it (review of #779,
    -- 2026-11-20), and one that carries nothing stays supported.
    , test "a type whose only constructor is named like it, in an input, is unsupported for itself" $
        testExportMark recordLikeMark [] (taggedExport ["GIVEN r IS A `Deposit Refund`"] "GIVETH A NUMBER" "`fee` r MEANS r's amount")
    , test "a type whose only constructor is named like it, as the result, is unsupported for itself" $
        testExportMark recordLikeMark [] (taggedExport ["GIVEN n IS A NUMBER"] "GIVETH A `Deposit Refund`" "`fee` n MEANS `Deposit Refund` n")
    , test "a fieldless type whose only constructor is named like it stays supported" $
        testExportMark Nothing [] (taggedExport ["GIVEN u IS A Unit"] "GIVETH A NUMBER" "`fee` u MEANS 1")
    , test "an enumeration whose constructors carry nothing stays supported" $
        testExportMark Nothing [] (taggedExport ["GIVEN c IS A Colour"] "GIVETH A Colour" "`fee` c MEANS c")
    , test "a called definition with no REFUSE stays supported" $
        testExportMark Nothing [] (feeInYear oldFeeIsFifty "`the old fee`")
    , test "REFUSE two calls away is unsupported" $
        testExportMark refuseMark []
          (feeInYear (oldFeeRefuses <> ["", "GIVEN y IS A NUMBER", "GIVETH A NUMBER", "`the old fee in year` y MEANS `the old fee`"])
                     "`the old fee in year` y")
    , test "REFUSE in the second of two called definitions is unsupported" $
        testExportMark refuseMark []
          (feeInYear (firstFeeIsFifty <> [""] <> oldFeeRefuses) "`the first fee` PLUS `the old fee`")
    , test "REFUSE in the first of two called definitions is unsupported" $
        testExportMark refuseMark []
          (feeInYear (oldFeeRefuses <> [""] <> firstFeeIsFifty) "`the first fee` PLUS `the old fee`")
    , test "REFUSE in a definition called WITH named inputs is unsupported" $
        testExportMark refuseMark []
          (feeInYear ["GIVEN n IS A NUMBER", "GIVETH A NUMBER", "`the old fee for` n MEANS REFUSE \"fees before 2000 are not encoded\""]
                     "`the old fee for` WITH n IS y")
    , test "REFUSE in a computed field the export reads is unsupported" $
        testExportMark refuseMark [] adultFieldRefuses
    , test "REFUSE in a WHERE definition is unsupported" $
        testExportMark refuseMark []
          (feeInYear [] "`the old fee`" <> ["  WHERE", "    `the old fee` MEANS REFUSE \"fees before 2000 are not encoded\""])
    , test "REFUSE in a LET in the export's body is unsupported" $
        testExportMark refuseMark []
          (feeInYear [] "LET x MEANS REFUSE \"fees before 2000 are not encoded\" IN x PLUS 1")
    , test "REFUSE in the last clause of a clause group is unsupported" $
        testExportMark refuseMark []
          (feeInYear (oldFeeClauses "50" "REFUSE \"other years are not encoded\"") "`the old fee` y")
    , test "REFUSE in the first clause of a clause group is unsupported" $
        testExportMark refuseMark []
          (feeInYear (oldFeeClauses "REFUSE \"year zero is not encoded\"" "50") "`the old fee` y")
    , test "a clause group with no REFUSE stays supported" $
        testExportMark Nothing []
          (feeInYear (oldFeeClauses "50" "60") "`the old fee` y")
    , test "REFUSE in a definition called by its AKA name is unsupported" $
        testExportMark refuseMark []
          (feeInYear ["GIVETH A NUMBER", "`the old fee` AKA `the fee before 2000` MEANS REFUSE \"fees before 2000 are not encoded\""]
                     "`the fee before 2000`")
    , test "REFUSE reached through mutual recursion is unsupported" $
        testExportMark refuseMark [] parityRefusesBelowZero
    , test "a recursive definition with no REFUSE stays supported" $
        testExportMark Nothing [] factorialExport
    , test "REFUSE in a definition named by HENCE is unsupported" $
        testExportMark refuseMark [] (deonticHenceNamed ["REFUSE \"what follows payment is not modelled\""])
    -- main expects this supported; unstable's deontic extractor does not
    -- represent a HENCE that names a definition, so it routes the export to
    -- jl4-service (the 2026-11 sync keeps that). What matters here is that the
    -- reason is not a REFUSE one.
    , test "a definition named by HENCE with no REFUSE is not marked for a refusal" $
        testExportMark (Just "DEONTIC contract could not be extracted") [] (deonticHenceNamed ["FULFILLED"])
    , test "REFUSE in an imported definition is unsupported" $
        testExportMark refuseMark [("fees", T.unlines oldFeeRefuses)]
          ("IMPORT fees" : "" : feeInYear [] "`the old fee`")
    , test "an imported definition with no REFUSE stays supported" $
        testExportMark Nothing [("fees", T.unlines oldFeeIsFifty)]
          ("IMPORT fees" : "" : feeInYear [] "`the old fee`")
    , test "an export that calls YMD from the daydate library is unsupported" $
        testExportMark refuseMark [] (dateExport "YMD year month day")
    , test "the same export with its date built by Date stays supported" $
        testExportMark Nothing [] (dateExport "Date day month year")
    , test "REFUSE two imports away, through a module imported twice, is unsupported" $
        testExportMark refuseMark importDiamond
          ("IMPORT older" : "IMPORT newer" : "" : feeInYear [] "`the old fee in year` y")
    , test "REFUSE beside another unsupported construct names both reasons" $
        testExportMark (Just (refuseReason <> "; lambda / higher-order function not supported by the WASM backend")) []
          [ "IMPORT prelude"
          , ""
          , "@export Mixed"
          , "GIVEN n IS A NUMBER"
          , "GIVETH A NUMBER"
          , "`mixed` n MEANS"
          , "    IF n > 0"
          , "    THEN sum (map (GIVEN x YIELD x PLUS 1) (LIST n))"
          , "    ELSE REFUSE \"not modelled\""
          ]
    , test "state graph baked into schema"     testStateGraphBaked
    , test "no state graph for plain fn"       testNoStateGraphForPlainFn
    , test "traceMeta pretty-print baked"      testTraceMetaBaked
    , test "<fn>$trace symbol emitted"         testTraceSymbolEmitted
    , test "traceMeta nodes populated"         testTraceMetaNodes
    , test "AND/OR/IMPLIES marked special"     testTraceSpecialMarkers
    , test "fnValue node + enter_fn/exit_fn"   testTraceFnValueAndContext
    , test "NOT-range disambiguation"          testTraceNotRangeDisambiguation
    , test "returnType enriched from EntityInfo" testReturnTypeEnrichedFromEntityInfo
    , test "bare-head param typed from EntityInfo" testBareHeadParamTyped
    , test "string CONSIDER emits __l4_str_eq" testStringPatternStrEq
    , test "EITHER CONSIDER → supported dispatch" testEitherConsiderSupported
    , test "user LEFT/RIGHT enum → supported:false" testUserEitherShadowUnsupported
    , test "enum-with-data return → supported:false" testDataEnumReturnUnsupported
    , test "record-of-enum-with-data return → supported:false" testRecordOfDataEnumReturnUnsupported
    , test "MAYBE enum-with-data return → supported:false" testMaybeDataEnumReturnUnsupported
    , test "inferred (no GIVETH) enum-with-data return → supported:false" testInferredDataEnumReturnUnsupported
    , test "LIST OF NUMBER return → supported:false" testListOfScalarReturnUnsupported
    , test "LIST OF nullary-enum return → supported:false" testListOfEnumReturnUnsupported
    , test "record-with-list-field return → supported:false" testRecordWithListFieldReturnUnsupported
    , test "decodable record (scalar+enum) return → supported:true" testDecodableRecordReturnSupported
    , test "EXACTLY CONSIDER → supported:false"  testPatExprUnsupported
    , test "overload collision → supported:false" testOverloadCollisionUnsupported
    , test "same-arity overloads → distinct symbols" testOverloadSameArityDispatch
    , test "local WHERE helpers → distinct symbols"  testLocalHelperDistinctSymbols
    , test "unsupported helper → caller unsupported" testDiagnosticPropagatesToCaller
    , test "NUMBER == (InfoMap miss) → __l4_rat_cmp" testNumberCmpInfoMapMiss
    , test "STRING == (InfoMap miss) → __l4_str_eq"  testStringEqInfoMapMiss
    , test "STRING ordered < → __l4_str_cmp"         testStringOrderedStrCmp
    , test "tyvar-return cmp → supported:false"      testUnresolvableCmpUnsupported
    , test "helper-result NUMBER cmp → __l4_rat_cmp" testHelperResultNumberCmp
    , test "WHERE-local vs constant → __l4_rat_cmp"  testWhereLocalVsConstantCmp
    , test "helper-result STRING == → __l4_str_eq"   testHelperResultStringEq
    , test "deontic unextractable contract → supported:false" testDeonticUnextractableRefused
    , test "deontic PROVIDED guard → supported:false" testDeonticProvidedRefused
    , test "deontic computed deadline → supported:false" testDeonticComputedDeadlineRefused
    , test "deontic literal deadline → supported:true" testDeonticLiteralDeadlineSupported
    ]
  if and results
    then do
      putStrLn $ "\nAll " <> show (length results) <> " tests passed."
      exitSuccess
    else do
      putStrLn $ "\nFailed: " <> show (length (filter not results)) <> " of " <> show (length results)
      exitFailure

test :: String -> IO Bool -> IO Bool
test name action = do
  putStr $ "  " <> name <> "... "
  result <- action
  putStrLn $ if result then "ok" else "FAIL"
  pure result

-- | A file that declares the types the export check refuses, and one
-- @\@export@ with these lines.
exportFixture :: [T.Text] -> T.Text
exportFixture rule =
  T.unlines $
    [ "DECLARE Party IS ONE OF alice, bob"
    , "DECLARE Act IS ONE OF ping, pong"
    , "DECLARE Rule HAS test IS A FUNCTION FROM NUMBER TO BOOLEAN"
    , "DECLARE `Duty` IS A DEONTIC Party Act"
    , ""
    , "@export The rule"
    ]
      <> rule

-- | 'compileToMLIR' on a file holding this source: 'Nothing' when it compiles,
-- or its errors.
compileFixture :: T.Text -> IO (Maybe [T.Text])
compileFixture src =
  withSystemTempDirectory "jl4-mlir-export" \dir -> do
    let file = dir </> "fixture.l4"
    TIO.writeFile file src
    either Just (const Nothing) <$> compileToMLIR file

testExportRefused :: [T.Text] -> IO Bool
testExportRefused rule = do
  let src = exportFixture rule <> T.unlines ["", "@export Another", "GIVEN p IS A Party", "GIVETH A Party", "`same` MEANS p"]
  compiled <- compileFixture src
  case (compiled, schemaWithDiagnostics src) of
    (Nothing, Right json) | exportedNames json == ["same"] -> pure True
    (c, j) -> do
      putStrLn $ "\n    compiled: " <> show c <> "\n    exports: " <> show (exportedNames <$> j)
      pure False

-- | The names of the functions a schema publishes.
exportedNames :: T.Text -> [T.Text]
exportedNames json = case Aeson.decodeStrict (TE.encodeUtf8 json) of
  Just (Aeson.Object o)
    | Just (Aeson.Object fns) <- Aeson.KeyMap.lookup "functions" o -> map Aeson.Key.toText (Aeson.KeyMap.keys fns)
  _ -> []

-- | The JS runtime evaluates a contract from the schema (README, known gaps),
-- and the service deploys a rule whose result is a DEONTIC itself, so neither
-- refuses it.
testDeonticResultCompiled :: IO Bool
testDeonticResultCompiled =
  compileFixture (exportFixture ["GIVETH A DEONTIC Party Act", "`the duty` MEANS PARTY alice MUST ping WITHIN 3"]) >>= \case
    Nothing -> pure True
    Just errs -> do
      putStrLn $ "\n    refused: " <> show errs
      pure False

testPlainExportCompiled :: IO Bool
testPlainExportCompiled =
  compileFixture (exportFixture ["GIVEN p IS A Party", "GIVETH A Party", "`same` MEANS p"]) >>= \case
    Nothing -> pure True
    Just errs -> do
      putStrLn $ "\n    refused: " <> show errs
      pure False

-- | Test that MLIR types render correctly.
testTypeEmission :: IO Bool
testTypeEmission = do
  let mlir = renderMLIR $ MLIRModule
        { moduleOps = [funcFunc "test_types"
            [(0, FloatType 64), (1, IntegerType 1), (2, PointerType)]
            [FloatType 64]
            (Region [Block 0
              [(0, FloatType 64), (1, IntegerType 1), (2, PointerType)]
              [funcReturn [SSAValue 0] [FloatType 64]]])]
        }
  -- Check that the output contains expected type strings
  pure $ Text.isInfixOf "f64" mlir
      && Text.isInfixOf "i1" mlir
      && Text.isInfixOf "!llvm.ptr" mlir

-- | Test a simple function definition.
testSimpleFunction :: IO Bool
testSimpleFunction = do
  let mlir = renderMLIR $ MLIRModule
        { moduleOps =
            [ funcFunc "add_numbers"
                [(0, FloatType 64), (1, FloatType 64)]
                [FloatType 64]
                (Region [Block 0
                  [(0, FloatType 64), (1, FloatType 64)]
                  [ arithAddf 2 (SSAValue 0) (SSAValue 1)
                  , funcReturn [SSAValue 2] [FloatType 64]
                  ]])
            ]
        }
  pure $ Text.isInfixOf "func.func @add_numbers" mlir
      && Text.isInfixOf "arith.addf" mlir
      && Text.isInfixOf "func.return" mlir

-- | Test if-then-else lowering via scf.if.
testIfThenElse :: IO Bool
testIfThenElse = do
  let thenRegion = Region [Block 0 []
        [ arithConstantFloat 10 42.0
        , scfYield [SSAValue 10] [FloatType 64]
        ]]
      elseRegion = Region [Block 0 []
        [ arithConstantFloat 11 0.0
        , scfYield [SSAValue 11] [FloatType 64]
        ]]
      mlir = renderMLIR $ MLIRModule
        { moduleOps =
            [ funcFunc "conditional"
                [(0, IntegerType 1)]
                [FloatType 64]
                (Region [Block 0
                  [(0, IntegerType 1)]
                  [ scfIf [1] (SSAValue 0) thenRegion elseRegion [FloatType 64]
                  , funcReturn [SSAValue 1] [FloatType 64]
                  ]])
            ]
        }
  pure $ Text.isInfixOf "scf.if" mlir
      && Text.isInfixOf "scf.yield" mlir

-- | Test that builtin runtime declarations generate valid MLIR.
testBuiltins :: IO Bool
testBuiltins = do
  let mlir = renderMLIR $ MLIRModule { moduleOps = builtinDeclarations }
  pure $ Text.isInfixOf "__l4_pow" mlir
      && Text.isInfixOf "__l4_str_concat" mlir
      && Text.isInfixOf "__l4_alloc" mlir

-- | Test arithmetic operation generation.
testArithOps :: IO Bool
testArithOps = do
  let mlir = renderMLIR $ MLIRModule
        { moduleOps =
            [ funcFunc "math_ops"
                [(0, FloatType 64), (1, FloatType 64)]
                [FloatType 64]
                (Region [Block 0
                  [(0, FloatType 64), (1, FloatType 64)]
                  [ arithAddf 2 (SSAValue 0) (SSAValue 1)
                  , arithSubf 3 (SSAValue 2) (SSAValue 1)
                  , arithMulf 4 (SSAValue 3) (SSAValue 0)
                  , arithDivf 5 (SSAValue 4) (SSAValue 1)
                  , arithCmpf 6 OGT (SSAValue 5) (SSAValue 0)
                  , funcReturn [SSAValue 5] [FloatType 64]
                  ]])
            ]
        }
  pure $ Text.isInfixOf "arith.addf" mlir
      && Text.isInfixOf "arith.subf" mlir
      && Text.isInfixOf "arith.mulf" mlir
      && Text.isInfixOf "arith.divf" mlir

-- | Lower an L4 source string to MLIR text, going through the real
-- typecheck + lowering pipeline. The SUBSTITUTED entityInfo is threaded
-- in (mirroring the production pipeline), so the lowering's bundle-wide
-- 'funcL4Types' map sees resolved types for MEANS-binding constants.
lowerSource :: T.Text -> Either [T.Text] T.Text
lowerSource src =
  case checkWithImports emptyVFS src of
    Left errs -> Left errs
    Right r -> Right (renderMLIR (lowerProgramWithInfo r.tcdInfoMap (substitutedEntityInfo r) r.tcdModule []))

-- | Lower a source and render its schema JSON *with* per-function
-- lowering diagnostics applied (the @supported@ / @unsupportedReason@
-- flags). Mirrors what 'L4.MLIR.Pipeline' does.
schemaWithDiagnostics :: T.Text -> Either [T.Text] T.Text
schemaWithDiagnostics src =
  case checkWithImports emptyVFS src of
    Left errs -> Left errs
    Right r ->
      let (_mlir, diags) = lowerProgramWithDiagnostics r.tcdInfoMap (substitutedEntityInfo r) r.tcdModule []
          bundle = applyDiagnostics diags (bundleExports "test.wasm" "test" r.tcdInfoMap (substitutedEntityInfo r) r.tcdModule [])
      in Right (TE.decodeUtf8 (LBS.toStrict (encodeBundle bundle)))

-- | M6: a DEONTIC function is now SUPPORTED — the runtime handles
-- the contract via a JS interpreter that walks the schema's
-- @deonticContract@ tree. The schema must (a) mark it @supported:
-- true@, (b) carry the regulative AST as @deonticContract@ so the
-- runtime can walk it, and (c) flag @isDeontic: true@ so callers
-- know to send @startTime@ + @events@.
testDeonticSchemaBaked :: IO Bool
testDeonticSchemaBaked = do
  let src = T.unlines
        [ "DECLARE Party IS ONE OF `alice`"
        , "DECLARE Action IS ONE OF `pay`"
        , ""
        , "@export Demo obligation"
        , "GIVETH A DEONTIC OF Party, Action"
        , "`demo` MEANS"
        , "    PARTY `alice`"
        , "    MUST `pay`"
        , "    WITHIN 10"
        , "    HENCE FULFILLED"
        ]
  case schemaWithDiagnostics src of
    Left errs -> do
      putStrLn $ "\n    typecheck failed: " <> show errs
      pure False
    Right json -> do
      let checks :: [(String, Bool)]
          checks =
            [ ("isDeontic",    T.isInfixOf "\"isDeontic\":true" json)
            , ("supported",    T.isInfixOf "\"supported\":true" json)
            , ("deonticContract key", T.isInfixOf "\"deonticContract\":" json)
            , ("OBLIGATION kind",     T.isInfixOf "\"kind\":\"OBLIGATION\"" json)
            , ("MUST modal",          T.isInfixOf "\"modal\":\"MUST\"" json)
            , ("deadline string",     T.isInfixOf "\"deadline\":\"10\"" json)
            , ("party serialized",    T.isInfixOf "\"party\":" json)
            , ("action serialized",   T.isInfixOf "\"action\":" json)
            , ("FULFILLED kind",      T.isInfixOf "\"kind\":\"FULFILLED\"" json)
            ]
      let failures = [name | (name, ok) <- checks, not ok]
      case failures of
        [] -> pure True
        _  -> do
          putStrLn $ "\n    failing checks: " <> show failures
          putStrLn $ "    json: " <> T.unpack (T.take 600 json)
          pure False

-- | Ledger #8: a DEONTIC function whose regulative body we CANNOT reduce
-- to a 'deonticContract' tree (here the IF guard is a helper-call
-- application @`ready` s@, which 'exprToGuard' does not represent) must
-- refuse LOUDLY at schema-build time: @supported: false@, a reason that
-- names the DEONTIC-extraction gap, and NO @deonticContract@ key. Without
-- the guard the export would ship @supported: true@ with a null contract —
-- the runtime's null-contract guard would then throw at evaluate time, and
-- if the (separate) lowering diagnostic on the helper were ever fixed the
-- export would silently claim to be evaluable when it is not. This mirrors
-- @ceo-performance-award@'s @Eligible Service Requirement@.
testDeonticUnextractableRefused :: IO Bool
testDeonticUnextractableRefused = do
  let src = T.unlines
        [ "DECLARE Party IS ONE OF `alice`"
        , "DECLARE Action IS ONE OF `pay`"
        , "DECLARE State HAS `flag` IS A BOOLEAN"
        , ""
        , "GIVEN `s` IS A State"
        , "GIVETH A BOOLEAN"
        , "`ready` MEANS `s`'s `flag`"
        , ""
        , "@export Demo obligation"
        , "GIVEN `s` IS A State"
        , "GIVETH A DEONTIC OF Party, Action"
        , "`demo` MEANS"
        , "    IF   `ready` `s`"
        , "    THEN PARTY `alice`"
        , "         MUST `pay`"
        , "         WITHIN 10"
        , "         HENCE FULFILLED"
        , "    ELSE FULFILLED"
        ]
  case schemaWithDiagnostics src of
    Left errs -> do
      putStrLn $ "\n    typecheck failed: " <> show errs
      pure False
    Right json -> do
      let checks :: [(String, Bool)]
          checks =
            [ ("isDeontic",            T.isInfixOf "\"isDeontic\":true" json)
            , ("supported:false",      T.isInfixOf "\"supported\":false" json)
            , ("reason names DEONTIC", T.isInfixOf "DEONTIC contract could not be extracted" json)
            , ("no deonticContract",   not (T.isInfixOf "\"deonticContract\":" json))
            ]
      let failures = [name | (name, ok) <- checks, not ok]
      case failures of
        [] -> pure True
        _  -> do
          putStrLn $ "\n    failing checks: " <> show failures
          putStrLn $ "    json: " <> T.unpack (T.take 700 json)
          pure False

-- | An action carrying a PROVIDED guard cannot be interpreted by the
-- WASM runtime (it never evaluates the guard, so it would silently drop
-- it and answer as if the guard were always true). Extraction must fail
-- closed → @supported:false@, routing to the jl4-service fallback.
testDeonticProvidedRefused :: IO Bool
testDeonticProvidedRefused = do
  let src = T.unlines
        [ "DECLARE Party IS ONE OF `alice`"
        , "DECLARE Action IS ONE OF `pay`"
        , ""
        , "@export Provided demo"
        , "GIVEN `allowed` IS A BOOLEAN"
        , "GIVETH A DEONTIC OF Party, Action"
        , "`demo` MEANS"
        , "    PARTY `alice`"
        , "    MUST `pay` PROVIDED `allowed`"
        , "    WITHIN 10"
        , "    HENCE FULFILLED"
        , "    LEST BREACH"
        ]
  assertDeonticRefused src

-- | A non-literal (computed / aliased) deadline pretty-prints to a
-- non-numeric string; the runtime's @Number(deadline)@ turns it into NaN
-- so no obligation ever lapses (FULFILLED where the reference says
-- BREACH). Extraction must fail closed → @supported:false@.
testDeonticComputedDeadlineRefused :: IO Bool
testDeonticComputedDeadlineRefused = do
  let src = T.unlines
        [ "DECLARE Party IS ONE OF `the borrower`"
        , "DECLARE `Repay Action` IS ONE OF `repay loan`"
        , ""
        , "`Deadline Days` MEANS 7 PLUS 7"
        , ""
        , "@export Computed deadline demo"
        , "GIVETH A DEONTIC Party `Repay Action`"
        , "`repayment` MEANS"
        , "    PARTY `the borrower`"
        , "    MUST `repay loan`"
        , "    WITHIN `Deadline Days`"
        , "    HENCE FULFILLED"
        , "    LEST BREACH BY `the borrower` BECAUSE \"late\""
        ]
  assertDeonticRefused src

-- | Positive control: a plain obligation with a literal numeric deadline
-- and no PROVIDED guard extracts cleanly and stays @supported:true@ with
-- a @deonticContract@ tree. Guards against the fail-closed logic
-- over-refusing the shipped-corpus shape.
testDeonticLiteralDeadlineSupported :: IO Bool
testDeonticLiteralDeadlineSupported = do
  let src = T.unlines
        [ "DECLARE Party IS ONE OF `alice`"
        , "DECLARE Action IS ONE OF `pay`"
        , ""
        , "@export Plain demo"
        , "GIVETH A DEONTIC OF Party, Action"
        , "`demo` MEANS"
        , "    PARTY `alice`"
        , "    MUST `pay`"
        , "    WITHIN 10"
        , "    HENCE FULFILLED"
        , "    LEST BREACH"
        ]
  case schemaWithDiagnostics src of
    Left errs -> do
      putStrLn $ "\n    typecheck failed: " <> show errs
      pure False
    Right json -> do
      let checks :: [(String, Bool)]
          checks =
            [ ("isDeontic",         T.isInfixOf "\"isDeontic\":true" json)
            , ("supported:true",    T.isInfixOf "\"supported\":true" json)
            , ("has deonticContract", T.isInfixOf "\"deonticContract\":" json)
            ]
      let failures = [name | (name, ok) <- checks, not ok]
      case failures of
        [] -> pure True
        _  -> do
          putStrLn $ "\n    failing checks: " <> show failures
          putStrLn $ "    json: " <> T.unpack (T.take 700 json)
          pure False

-- | Shared assertion: a DEONTIC export whose contract cannot be
-- faithfully extracted must be @supported:false@ with the DEONTIC
-- refusal reason and no @deonticContract@ tree.
assertDeonticRefused :: T.Text -> IO Bool
assertDeonticRefused src =
  case schemaWithDiagnostics src of
    Left errs -> do
      putStrLn $ "\n    typecheck failed: " <> show errs
      pure False
    Right json -> do
      let checks :: [(String, Bool)]
          checks =
            [ ("isDeontic",            T.isInfixOf "\"isDeontic\":true" json)
            , ("supported:false",      T.isInfixOf "\"supported\":false" json)
            , ("reason names DEONTIC", T.isInfixOf "DEONTIC contract could not be extracted" json)
            , ("no deonticContract",   not (T.isInfixOf "\"deonticContract\":" json))
            ]
      let failures = [name | (name, ok) <- checks, not ok]
      case failures of
        [] -> pure True
        _  -> do
          putStrLn $ "\n    failing checks: " <> show failures
          putStrLn $ "    json: " <> T.unpack (T.take 700 json)
          pure False

-- | A plain decidable function lowers cleanly, so it must stay
-- @supported: true@ and emit no unsupported flag. (M1a negative control)
testPlainFunctionSupported :: IO Bool
testPlainFunctionSupported = do
  let src = T.unlines
        [ "@export Adult check"
        , "GIVEN `age` IS A NUMBER"
        , "GIVETH A BOOLEAN"
        , "DECIDE `is_adult` IF `age` >= 18"
        ]
  case schemaWithDiagnostics src of
    Left errs -> do
      putStrLn $ "\n    typecheck failed: " <> show errs
      pure False
    Right json ->
      pure $ T.isInfixOf "\"supported\":true" json
          && not (T.isInfixOf "\"supported\":false" json)

-- | REFUSE has no WASM image: the compiled module has no way to stop with a
-- reason, and lowering it to a value would answer where the program declined.
-- So an export that contains one in its body is marked @supported: false@,
-- and the WASM backend does not run it ('testRunDeclinesUnsupported').
testRefuseUnsupported :: IO Bool
testRefuseUnsupported = do
  let src = T.unlines
        [ "@export Direct refusal"
        , "GIVEN `age` IS A NUMBER"
        , "GIVETH A NUMBER"
        , "`direct` `age` MEANS IF `age` >= 18 THEN 1 ELSE REFUSE \"not modelled\""
        ]
  case schemaWithDiagnostics src of
    Left errs -> do
      putStrLn $ "\n    typecheck failed: " <> show errs
      pure False
    Right json -> do
      let ok = T.isInfixOf "\"supported\":false" json
            && T.isInfixOf "REFUSE" json
            && not (T.isInfixOf "\"supported\":true" json)
      if ok then pure () else putStrLn $ "\n    json: " <> T.unpack (T.take 500 json)
      pure ok

-- | A REFUSE anywhere in a DEONTIC export's body marks the export
-- @supported: false@, wherever in the obligation it sits. The lowering does not
-- enter a regulative body, and the runtime walks the schema's
-- @deonticContract@, which holds no refusal: a HENCE or LEST it cannot read
-- is left out and reads as FULFILLED or BREACH, PROVIDED is not carried, and
-- WITHIN is carried as printed text and read as a number. Each would answer
-- where the program refuses.
--
-- The clauses follow @PARTY `alice`@ in a rule that takes a BOOLEAN @late@.
-- With @wantSupported@ the case is the control: the same shape with no
-- REFUSE stays supported.
testDeonticRefuse :: Bool -> [T.Text] -> IO Bool
testDeonticRefuse wantSupported clauses = do
  let src = T.unlines $
        [ "DECLARE Party IS ONE OF `alice`"
        , "DECLARE Action IS ONE OF `pay`"
        , ""
        , "@export Demo obligation"
        , "GIVEN `late` IS A BOOLEAN"
        , "GIVETH A DEONTIC OF Party, Action"
        , "`demo` `late` MEANS"
        , "    PARTY `alice`"
        ]
        <> map ("    " <>) clauses
  case schemaWithDiagnostics src of
    Left errs -> do
      putStrLn $ "\n    typecheck failed: " <> show errs
      pure False
    Right json -> do
      let refused = T.isInfixOf "\"supported\":false" json
            && T.isInfixOf "\"unsupportedReason\":\"REFUSE is not supported by the WASM backend\"" json
            && not (T.isInfixOf "\"supported\":true" json)
          supported = T.isInfixOf "\"supported\":true" json
            && not (T.isInfixOf "\"supported\":false" json)
          ok = if wantSupported then supported else refused
      if ok then pure () else putStrLn $ "\n    json: " <> T.unpack (T.take 800 json)
      pure ok

-- | @jl4-mlir run@ does not run an export the schema marks
-- @supported: false@. It names the schema's reason on stderr, prints no
-- answer, and exits 1, before it reads the request or the @.wasm@; so the
-- schema alone is the fixture. The control is a supported export in the same
-- schema: the CLI goes on to read its request, and stops at the malformed one.
--
-- The binary is @JL4_MLIR_BIN@ if set, else the @jl4-mlir@ that @cabal test@
-- puts on PATH (@build-tool-depends@). Not finding one fails the test.
testRunDeclinesUnsupported :: IO Bool
testRunDeclinesUnsupported = do
  let src = T.unlines
        [ "@export Direct refusal"
        , "GIVEN `age` IS A NUMBER"
        , "GIVETH A NUMBER"
        , "`direct` `age` MEANS IF `age` >= 18 THEN 1 ELSE REFUSE \"not modelled\""
        , ""
        , "@export Adult check"
        , "GIVEN `age` IS A NUMBER"
        , "GIVETH A BOOLEAN"
        , "DECIDE `adult` IF `age` >= 18"
        ]
  fromEnv <- lookupEnv "JL4_MLIR_BIN"
  onPath <- findExecutable "jl4-mlir"
  case (maybe onPath Just fromEnv, schemaWithDiagnostics src) of
    (Nothing, _) -> do
      putStrLn "\n    no jl4-mlir binary: set JL4_MLIR_BIN or run under cabal test"
      pure False
    (_, Left errs) -> do
      putStrLn $ "\n    typecheck failed: " <> show errs
      pure False
    (Just bin, Right json) -> withSystemTempDirectory "jl4-mlir-run" \dir -> do
      writeFile (dir </> "test.schema.json") (T.unpack json)
      let run fn input =
            readCreateProcessWithExitCode
              (proc bin ["run", dir </> "test.wasm", "-f", fn]) input
          declineText = "direct is not evaluated by the WASM backend: " <> T.unpack refuseReason
      (code, out, err) <- run "direct" "{\"arguments\": {\"age\": 3}}"
      (ctlCode, _, ctlErr) <- run "adult" "not json"
      let checks :: [(String, Bool)]
          checks =
            [ ("exits 1", code == ExitFailure 1)
            , ("prints no answer", null out)
            , ("names the schema's reason", declineText `isPrefixOfS` err)
            , ("sends the caller to jl4-service", "Evaluate it with jl4-service." `isInfixOfS` err)
            , ("stops at the decline", lines err == [declineText <> ". Evaluate it with jl4-service."])
            , ("control: a supported export is not declined", not ("not evaluated by the WASM backend" `isInfixOfS` ctlErr))
            , ("control: a supported export reaches its request", "Invalid JSON request" `isInfixOfS` ctlErr && ctlCode /= ExitSuccess)
            ]
          failures = [name | (name, ok) <- checks, not ok]
      if null failures
        then pure True
        else do
          putStrLn $ "\n    failing checks: " <> show failures
          putStrLn $ "    exit: " <> show code <> "; stdout: " <> show out <> "; stderr: " <> show err
          putStrLn $ "    control stderr: " <> show ctlErr
          pure False
  where
    isPrefixOfS a b = T.pack a `T.isPrefixOf` T.pack b
    isInfixOfS a b = T.pack a `T.isInfixOf` T.pack b

-- | The reason the schema gives an export from which evaluation may reach a
-- REFUSE.
refuseReason :: T.Text
refuseReason = "REFUSE is not supported by the WASM backend"

-- | The mark an export that may reach a REFUSE gets, and no other.
refuseMark :: Maybe T.Text
refuseMark = Just refuseReason

-- | The schema's mark on a module's one export is the one expected:
-- 'Nothing' for @supported: true@, @Just reason@ for @supported: false@ with
-- exactly that reason. The module may import the given modules (name and
-- source), and the lowering and the schema both receive every module it
-- imports, directly or not, as 'L4.MLIR.Pipeline' passes them.
--
-- A REFUSE reached through a name is the house style, one named definition
-- per refusal, so these cases follow names: through calls, a WHERE, a LET,
-- an AKA, recursion, a regulative rule's HENCE, and imports.
testExportMark :: Maybe T.Text -> [(T.Text, T.Text)] -> [T.Text] -> IO Bool
testExportMark want imports srcLines =
  case checkWithImportsAndUri (vfsFromList imports) "main" (T.unlines srcLines) of
    Left errs -> do
      putStrLn $ "\n    the module did not check: " <> show errs
      pure False
    Right r
      | not r.tcdSuccess -> do
          putStrLn $ "\n    the module has type errors: " <> show (length r.tcdErrors)
          pure False
      | otherwise -> do
          let deps = map (\ri -> ri.riTypeChecked.program) r.tcdResolvedImports
              (_mlir, diags) = lowerProgramWithDiagnostics r.tcdInfoMap (substitutedEntityInfo r) r.tcdModule deps
              bundle = applyDiagnostics diags
                (bundleExports "test.wasm" "test" r.tcdInfoMap (substitutedEntityInfo r) r.tcdModule deps)
              json = TE.decodeUtf8 (LBS.toStrict (encodeBundle bundle))
          case theExportMark json of
            Left err -> do
              putStrLn $ "\n    " <> err
              pure False
            Right (ok, reason) -> do
              -- The reason is found anywhere in the joined reasons: unstable's
              -- lowering also lifts a helper's diagnostics to its callers
              -- (applyDiagnostics), which appends "; depends on ..." after the
              -- REFUSE reason, and an unmarshallable result's own reason comes
              -- before the reasons #779 gives for the signature ('buildExport'
              -- in L4.MLIR.Schema joins them all with "; ").
              let got = if ok then Nothing else Just (maybe "" id reason)
                  good = case (want, got) of
                    (Nothing, Nothing) -> reason == Nothing
                    (Just w, Just g)   -> w `T.isInfixOf` g
                    _                  -> False
              if good then pure () else
                putStrLn $ "\n    wanted " <> show want <> ", got supported=" <> show ok <> " reason=" <> show reason
              pure good

-- | The @supported@ flag and the @unsupportedReason@ of a schema's one export.
theExportMark :: T.Text -> Either String (Bool, Maybe T.Text)
theExportMark json = case Aeson.decodeStrict (TE.encodeUtf8 json) of
  Just (Aeson.Object top)
    | Just (Aeson.Object fns) <- Aeson.KeyMap.lookup "functions" top
    , [Aeson.Object f] <- Aeson.KeyMap.elems fns
    , Just (Aeson.Bool ok) <- Aeson.KeyMap.lookup "supported" f ->
        Right (ok, case Aeson.KeyMap.lookup "unsupportedReason" f of
                     Just (Aeson.String reason) -> Just reason
                     _ -> Nothing)
  _ -> Left ("expected a schema with one export, got: " <> T.unpack (T.take 400 json))

-- | The mark an export with a constructor that carries data in its signature gets.
taggedMark :: Maybe T.Text
taggedMark = Just "a constructor that carries data, in an input or the result, is not supported by the WASM backend"

-- | A module that declares a type with a constructor that carries data, an
-- enumeration, a type whose only constructor is named like it, with fields and
-- without, then an export with these inputs, this GIVETH and this definition.
taggedExport :: [T.Text] -> T.Text -> T.Text -> [T.Text]
taggedExport givens giveth def =
  [ "DECLARE Payment IS ONE OF"
  , "  Cash"
  , "  Card HAS `card fee` IS A NUMBER"
  , "DECLARE Colour IS ONE OF Red, Green"
  , "DECLARE `Deposit Refund` IS ONE OF"
  , "  `Deposit Refund` HAS amount IS A NUMBER"
  , "DECLARE Unit IS ONE OF Unit"
  , ""
  , "@export The fee"
  ]
    <> givens
    <> [giveth, def]

-- | The mark an export with a type whose only constructor is named like it and
-- carries fields gets.
recordLikeMark :: Maybe T.Text
recordLikeMark = Just "a type whose only constructor is named like it and carries fields, read as a record, in an input or the result, is not supported by the WASM backend"

-- | The mark an export with an EITHER in its signature gets.
eitherMark :: Maybe T.Text
eitherMark = Just "EITHER in an input or the result is not supported by the WASM backend"

-- | A module that declares a record and a synonym that hold an EITHER, then
-- an export with these inputs, this GIVETH and this definition.
eitherExport :: [T.Text] -> T.Text -> T.Text -> [T.Text]
eitherExport givens giveth def =
  [ "DECLARE Amount IS AN EITHER STRING NUMBER"
  , "DECLARE Claim HAS amount IS AN Amount"
  , ""
  , "@export The fee"
  ]
    <> givens
    <> [giveth, def]

-- | A module with the given definitions, then an export that answers 100
-- from the year 2000 and otherwise the given expression.
feeInYear :: [T.Text] -> T.Text -> [T.Text]
feeInYear defs before2000 =
  defs <>
  [ ""
  , "@export The fee in a year"
  , "GIVEN y IS A NUMBER"
  , "GIVETH A NUMBER"
  , "`the fee in year` y MEANS"
  , "    IF y >= 2000"
  , "    THEN 100"
  , "    ELSE " <> before2000
  ]

-- | A module that imports @daydate@, from the embedded libraries, and exports
-- a rule that gives the date built as given from its three inputs. @YMD@
-- refuses a date that does not exist, and the export reaches that refusal
-- through the import; @Date@ rolls the date forward and cannot refuse.
dateExport :: T.Text -> [T.Text]
dateExport built =
  [ "IMPORT daydate"
  , ""
  , "@export The date a payment is due"
  , "GIVEN year IS A NUMBER"
  , "      month IS A NUMBER"
  , "      day IS A NUMBER"
  , "GIVETH A DATE"
  , "`due` year month day MEANS " <> built
  ]

-- | A named refusal, one definition per reason.
oldFeeRefuses :: [T.Text]
oldFeeRefuses =
  [ "GIVETH A NUMBER"
  , "`the old fee` MEANS REFUSE \"fees before 2000 are not encoded\""
  ]

-- | A clause group of two clauses, for year 0 and for any other year. The
-- parser compiles a group into one definition whose later clauses sit in a
-- LET definition inside its body, so a REFUSE in the last clause is one
-- written in a LET.
oldFeeClauses :: T.Text -> T.Text -> [T.Text]
oldFeeClauses yearZero otherYears =
  [ "GIVEN n IS A NUMBER"
  , "GIVETH A NUMBER"
  , "DECIDE `the old fee` 0 IS " <> yearZero
  , "DECIDE `the old fee` n IS " <> otherYears
  ]

-- | The control: the same name, with a value.
oldFeeIsFifty :: [T.Text]
oldFeeIsFifty =
  [ "GIVETH A NUMBER"
  , "`the old fee` MEANS 50"
  ]

-- | A second called definition, with a value. The two sibling cases put it
-- before and after the refusal in the source, because the walk reads the
-- names a body holds in the order of their Uniques, which need not be the
-- order they are written in, and a walk that read only the first of them
-- would pass one of the two orders.
firstFeeIsFifty :: [T.Text]
firstFeeIsFifty =
  [ "GIVETH A NUMBER"
  , "`the first fee` MEANS 50"
  ]

-- | An export that reads a computed field, whose MEANS refuses for a minor.
adultFieldRefuses :: [T.Text]
adultFieldRefuses =
  [ "DECLARE Person HAS"
  , "    `age`   IS A NUMBER"
  , "    `adult` IS A BOOLEAN"
  , "        MEANS IF `age` >= 18 THEN TRUE ELSE REFUSE \"minors are not modelled\""
  , ""
  , "@export Whether a person is an adult"
  , "GIVEN p IS A Person"
  , "GIVETH A BOOLEAN"
  , "`is adult` p MEANS p's `adult`"
  ]

-- | @base@ holds the refusal, @older@ and @newer@ each import it, and the
-- main module imports both and calls @older@.
importDiamond :: [(T.Text, T.Text)]
importDiamond =
  [ ("base", T.unlines oldFeeRefuses)
  , ("older", T.unlines
      [ "IMPORT base"
      , ""
      , "GIVEN y IS A NUMBER"
      , "GIVETH A NUMBER"
      , "`the old fee in year` y MEANS `the old fee`"
      ])
  , ("newer", T.unlines
      [ "IMPORT base"
      , ""
      , "GIVETH A NUMBER"
      , "`the new fee` MEANS 100"
      ])
  ]

-- | Two definitions that call each other; the second refuses below zero.
parityRefusesBelowZero :: [T.Text]
parityRefusesBelowZero =
  [ "GIVEN n IS A NUMBER"
  , "GIVETH A BOOLEAN"
  , "`is even` n MEANS IF n EQUALS 0 THEN TRUE ELSE `is odd` (n - 1)"
  , ""
  , "GIVEN n IS A NUMBER"
  , "GIVETH A BOOLEAN"
  , "`is odd` n MEANS"
  , "    IF n < 0 THEN REFUSE \"negative numbers are not modelled\""
  , "    ELSE IF n EQUALS 0 THEN FALSE ELSE `is even` (n - 1)"
  , ""
  , "@export Parity"
  , "GIVEN n IS A NUMBER"
  , "GIVETH A BOOLEAN"
  , "`parity` n MEANS `is even` n"
  ]

-- | The control for recursion: a definition that calls itself, with no
-- REFUSE anywhere, so the walk has to end without finding one.
factorialExport :: [T.Text]
factorialExport =
  [ "GIVEN n IS A NUMBER"
  , "GIVETH A NUMBER"
  , "`factorial` n MEANS IF n <= 0 THEN 1 ELSE n * `factorial` (n - 1)"
  , ""
  , "@export The factorial"
  , "GIVEN n IS A NUMBER"
  , "GIVETH A NUMBER"
  , "`the factorial of` n MEANS `factorial` n"
  ]

-- | A deontic export whose HENCE names a definition with the given body.
deonticHenceNamed :: [T.Text] -> [T.Text]
deonticHenceNamed body =
  [ "DECLARE Party IS ONE OF `alice`"
  , "DECLARE Action IS ONE OF `pay`"
  , ""
  , "GIVETH A DEONTIC OF Party, Action"
  , "`what follows payment` MEANS"
  ]
  <> map ("    " <>) body <>
  [ ""
  , "@export Demo obligation"
  , "GIVETH A DEONTIC OF Party, Action"
  , "`demo` MEANS"
  , "    PARTY `alice`"
  , "    MUST `pay`"
  , "    WITHIN 10"
  , "    HENCE `what follows payment`"
  ]

-- | A top-level regulative function yields a precomputed state graph in
-- the schema, with Graphviz DOT rendered at compile time by the same
-- pure function jl4-service uses. (M3)
testStateGraphBaked :: IO Bool
testStateGraphBaked = do
  let src = T.unlines
        [ "DECLARE Party IS ONE OF `alice`"
        , "DECLARE Action IS ONE OF `pay`"
        , ""
        , "@export Demo obligation"
        , "GIVETH A DEONTIC OF Party, Action"
        , "`demo` MEANS"
        , "    PARTY `alice`"
        , "    MUST `pay`"
        , "    WITHIN 10"
        , "    HENCE FULFILLED"
        ]
  case checkWithImports emptyVFS src of
    Left errs -> do
      putStrLn $ "\n    typecheck failed: " <> show errs
      pure False
    Right r -> do
      let bundle = bundleExports "test.wasm" "test" r.tcdInfoMap (substitutedEntityInfo r) r.tcdModule []
          json = TE.decodeUtf8 (LBS.toStrict (encodeBundle bundle))
      pure $ T.isInfixOf "\"stateGraphs\"" json
          && T.isInfixOf "\"name\":\"demo\"" json
          && T.isInfixOf "digraph" json

-- | M5 slice 2A: every exported function's schema entry carries a
-- @traceMeta@ block with the function name, body, and parameter
-- references pre-rendered via 'L4.Print.prettyLayout' — the exact
-- strings jl4-service's interpreter uses inside @Reasoning.exampleCode@.
-- The runtime consumes these to synthesise a trace tree at request time
-- without re-implementing the pretty-printer in JavaScript.
testTraceMetaBaked :: IO Bool
testTraceMetaBaked = do
  let src = T.unlines
        [ "@export Is eligible check"
        , "GIVEN `years of service` IS A NUMBER"
        , "GIVETH A BOOLEAN"
        , "DECIDE `is eligible` IF `years of service` >= 3"
        ]
  case checkWithImports emptyVFS src of
    Left errs -> do
      putStrLn $ "\n    typecheck failed: " <> show errs
      pure False
    Right r -> do
      let bundle = bundleExports "test.wasm" "test" r.tcdInfoMap (substitutedEntityInfo r) r.tcdModule []
          json = TE.decodeUtf8 (LBS.toStrict (encodeBundle bundle))
      -- The backticked function name (matches jl4-service's prettyLayout
      -- of the AppForm head): a multi-word name is wrapped in backticks.
      let okFnName = T.isInfixOf "\"fnName\":\"`is eligible`\"" json
      -- The body comes out as `<lhs> AT LEAST <rhs>` after prelude
      -- operator rendering. Spot-check that the source-level operator
      -- name and the backticked parameter reference appear; full byte
      -- equality is what the parity harness's trace sub-matrix tracks
      -- downstream as later slices land.
      let okBody = T.isInfixOf "AT LEAST" json
                && T.isInfixOf "`years of service`" json
      let okParams = T.isInfixOf "\"params\":[\"years of service\"]" json
      pure (okFnName && okBody && okParams)

-- | M5 slice 2C: every export carries a @traceMeta.nodes@ array with
-- one 'TraceNode' per traceable subexpression — pre-rendered via
-- 'L4.Print.prettyLayout' and tagged with a 'resultKind' the runtime
-- uses to render @Result: …@ lines. The walk skips 'Lit' and zero-arg
-- @App@ (the 'Var' pattern), mirroring jl4-service's
-- @simplifyEvalTrace@ pruning.
testTraceMetaNodes :: IO Bool
testTraceMetaNodes = do
  -- An IF body with a numeric arithmetic branch — that gives us three
  -- traceable subexpressions: the IfThenElse itself, the Geq guard, and
  -- the Plus body. Skipped: the Lit 0 / Lit 1 / Lit 2 (Lit) and the
  -- Var 'age' references (zero-arg App).
  let src = T.unlines
        [ "@export Bonus point"
        , "GIVEN `age` IS A NUMBER"
        , "GIVETH A NUMBER"
        , "DECIDE `bonus` IS IF `age` >= 18 THEN `age` PLUS 1 ELSE 0"
        ]
  case checkWithImports emptyVFS src of
    Left errs -> do
      putStrLn $ "\n    typecheck failed: " <> show errs
      pure False
    Right r -> do
      let bundle = bundleExports "test.wasm" "test" r.tcdInfoMap (substitutedEntityInfo r) r.tcdModule []
          json = TE.decodeUtf8 (LBS.toStrict (encodeBundle bundle))
      -- IfThenElse → kind 0 (NUMBER, via InfoMap on the whole expression).
      -- Geq → kind 1 (BOOLEAN). Plus → kind 0.
      let okIf  = T.isInfixOf "\"id\":0" json && T.isInfixOf "IF " json
          okGeq = T.isInfixOf "AT LEAST" json
                && T.isInfixOf "\"resultKind\":1" json
          okAdd = T.isInfixOf "PLUS" json
                && T.isInfixOf "\"resultKind\":0" json
      pure (okIf && okGeq && okAdd)

-- | M5 slice 2B: every lowered Decide gets a second @func.func@ named
-- @<fn>$trace@ that brackets the body with per-subexpression
-- @__l4_trace_enter(id)@ / @__l4_trace_exit(boxed, kind)@. The runtime
-- calls into this when the request asks for @?trace=full@; the untraced
-- @<fn>@ stays the fast path.
testTraceSymbolEmitted :: IO Bool
testTraceSymbolEmitted = do
  let src = T.unlines
        [ "@export Adult check"
        , "GIVEN `age` IS A NUMBER"
        , "GIVETH A BOOLEAN"
        , "DECIDE `is_adult` IF `age` >= 18"
        ]
  case lowerSource src of
    Left errs -> do
      putStrLn $ "\n    typecheck failed: " <> show errs
      pure False
    Right mlir ->
      -- Both symbols must exist, and the trace clone must contain the
      -- runtime calls. The trace exit's kind byte for BOOLEAN is 1.0.
      pure $ T.isInfixOf "func.func @is_adult(" mlir
          && T.isInfixOf "func.func @is_adult$trace(" mlir
          && T.isInfixOf "@__l4_trace_enter" mlir
          && T.isInfixOf "@__l4_trace_exit"  mlir

-- | M5 slice 4A: AND/OR/IMPLIES (and direct App "__AND__" and so on)
-- nodes get a @"special"@ marker in the schema so the runtime knows to
-- apply short-circuit filtering. This is the mechanism that keeps
-- `is-eligible` byte-identical.
testTraceSpecialMarkers :: IO Bool
testTraceSpecialMarkers = do
  let src = T.unlines
        [ "@export Both"
        , "GIVEN `age` IS A NUMBER"
        , "GIVETH A BOOLEAN"
        , "DECIDE `ok` IS `age` >= 18 AND `age` <= 65"
        , ""
        , "@export Either"
        , "GIVEN `age` IS A NUMBER"
        , "GIVETH A BOOLEAN"
        , "DECIDE `young or old` IS `age` < 18 OR `age` > 65"
        , ""
        , "@export Implication"
        , "GIVEN `age` IS A NUMBER"
        , "GIVETH A BOOLEAN"
        , "DECIDE `adult if over 18` IS `age` > 18 IMPLIES `age` >= 18"
        ]
  case schemaWithDiagnostics src of
    Left errs -> do
      putStrLn $ "\n    typecheck failed: " <> show errs
      pure False
    Right json ->
      pure $ T.isInfixOf "\"special\":\"AND\"" json
          && T.isInfixOf "\"special\":\"OR\"" json
          && T.isInfixOf "\"special\":\"IMPLIES\"" json

-- | An @MEANS@ / @DECIDE … IS@ binding without an explicit @GIVETH@
-- must still surface a concrete 'returnType' in the schema; otherwise
-- the runtime unmarshals NUMBER results as raw f64 (rational handles)
-- and a call like @squared 1@ comes back as @5e-324@ rather than @1@.
-- 'bundleExports' threads the typechecker's 'EntityInfo' so
-- 'enrichReturnTypes' can fill in the missing GIVETH.
testReturnTypeEnrichedFromEntityInfo :: IO Bool
testReturnTypeEnrichedFromEntityInfo = do
  let src = T.unlines
        [ "@export default Cube of a number"
        , "GIVEN n IS A NUMBER"
        , "cubed n MEANS n * n * n"
        ]
  case schemaWithDiagnostics src of
    Left errs -> do
      putStrLn $ "\n    typecheck failed: " <> show errs
      pure False
    Right json -> do
      let ok = T.isInfixOf "\"returnType\":\"NUMBER\"" json
      if ok then pure ()
            else putStrLn $ "\n    missing NUMBER returnType. got:\n    " <> T.unpack json
      pure ok

-- | M5 slice 4T: a @NOT P@ expression and its inner @P@ may collapse
-- into the same 'SrcRange' at parse time. The rangeMap is now keyed by
-- '(SrcRange, exprDisambiguator)', so both get distinct trace nodes
-- and the wrapper can look up each by its own AST shape. Verify the
-- schema has BOTH a NOT node AND a separate PROJ-tagged node for an
-- expression like @NOT req's flag@.
testTraceNotRangeDisambiguation :: IO Bool
testTraceNotRangeDisambiguation = do
  let src = T.unlines
        [ "DECLARE LoanRequest HAS"
        , "    `flag` IS A BOOLEAN"
        , ""
        , "@export Check"
        , "GIVEN req IS A LoanRequest"
        , "GIVETH A BOOLEAN"
        , "DECIDE `ok` IS NOT req's `flag`"
        ]
  case schemaWithDiagnostics src of
    Left errs -> do
      putStrLn $ "\n    typecheck failed: " <> show errs
      pure False
    Right json ->
      -- The NOT subtree must exist as one node; the inner PROJ subtree
      -- as another. If the rangeMap collapsed them, the PROJ node would
      -- be missing from the schema (its 'tnSpecial' would be absent).
      -- The NOT node is identified by its source text: it carries no
      -- @special@ marker since the connectives stopped needing a
      -- synthetic IF sub-tree (UNKNOWN-EVALUATION-SPEC §8 step 2).
      pure $ T.isInfixOf "\"exampleCode\":\"NOT req's flag\"" json
          && T.isInfixOf "\"special\":\"PROJ\"" json

-- | M5 slice 4A: every `<fn>$trace` clone calls @__l4_trace_enter_fn@
-- (with the fn's wasm symbol) at entry and @__l4_trace_exit_fn@ at
-- return, AND emits a fn-value @__l4_trace_enter/exit@ pair so the
-- runtime sees [fn-value, body] frames per call. Without this, nested
-- calls would resolve node IDs against the WRONG function's metadata.
testTraceFnValueAndContext :: IO Bool
testTraceFnValueAndContext = do
  let src = T.unlines
        [ "@export Adult check"
        , "GIVEN `age` IS A NUMBER"
        , "GIVETH A BOOLEAN"
        , "DECIDE `is_adult` IF `age` >= 18"
        ]
  case lowerSource src of
    Left errs -> do
      putStrLn $ "\n    typecheck failed: " <> show errs
      pure False
    Right mlir ->
      pure $ T.isInfixOf "func.func @is_adult$trace(" mlir
          && T.isInfixOf "@__l4_trace_enter_fn" mlir
          && T.isInfixOf "@__l4_trace_exit_fn"  mlir

-- | A plain (non-regulative) function has no state graph, so the schema
-- carries an empty stateGraphs array. (M3 negative control)
testNoStateGraphForPlainFn :: IO Bool
testNoStateGraphForPlainFn = do
  let src = T.unlines
        [ "@export Adult check"
        , "GIVEN `age` IS A NUMBER"
        , "GIVETH A BOOLEAN"
        , "DECIDE `is_adult` IF `age` >= 18"
        ]
  case checkWithImports emptyVFS src of
    Left errs -> do
      putStrLn $ "\n    typecheck failed: " <> show errs
      pure False
    Right r -> do
      let bundle = bundleExports "test.wasm" "test" r.tcdInfoMap (substitutedEntityInfo r) r.tcdModule []
          json = TE.decodeUtf8 (LBS.toStrict (encodeBundle bundle))
      pure $ T.isInfixOf "\"stateGraphs\":[]" json

-- | How many @f64@ parameters @func.func \@name(...)@ declares, or
-- 'Nothing' when no such function is emitted. SSA value ids are numbered
-- module-globally (@%0@ belongs to whichever function is lowered first),
-- so assertions on a signature must count parameters rather than spell
-- out ids.
f64Arity :: T.Text -> T.Text -> Maybe Int
f64Arity name mlir =
  case T.breakOn open mlir of
    (_, rest)
      | T.null rest -> Nothing
      | otherwise ->
          let sig = T.takeWhile (/= ')') (T.drop (T.length open) rest)
          in Just (T.count ": f64" sig)
  where
    open = "func.func @" <> name <> "("

-- | Verify that an @export-decorated DECIDE with a referenced ASSUME
-- emits a function whose argument count matches GIVEN + ASSUME.
testExportAssumePromotion :: IO Bool
testExportAssumePromotion = do
  let src = T.unlines
        [ "ASSUME `age` IS A NUMBER"
        , ""
        , "@export Check adult status"
        , "GIVEN `threshold` IS A NUMBER"
        , "GIVETH A BOOLEAN"
        , "DECIDE `is_adult` IF `age` >= `threshold`"
        ]
  case lowerSource src of
    Left errs -> do
      putStrLn $ "\n    typecheck failed: " <> show errs
      pure False
    Right mlir ->
      -- Exported function must take two f64 args (threshold + age).
      pure $ f64Arity "is_adult" mlir == Just 2

-- | When an internal (non-@export) function calls an @export function
-- that has ASSUME-derived args, the caller reads the ASSUME transitively,
-- so it takes the ASSUME as an extra parameter of its own and passes it
-- on — the call site must never pass too few args, and no longer needs
-- the ASSUME's extern to fill the gap.
testInternalCallFillsAssumes :: IO Bool
testInternalCallFillsAssumes = do
  let src = T.unlines
        [ "ASSUME `age` IS A NUMBER"
        , ""
        , "@export Core rule"
        , "GIVEN `threshold` IS A NUMBER"
        , "GIVETH A BOOLEAN"
        , "DECIDE `is_adult` IF `age` >= `threshold`"
        , ""
        , "GIVETH A BOOLEAN"
        , "DECIDE `adult_at_18` IF `is_adult` OF 18"
        ]
  case lowerSource src of
    Left errs -> do
      putStrLn $ "\n    typecheck failed: " <> show errs
      pure False
    Right mlir ->
      -- adult_at_18 takes age as its (only) parameter, calls is_adult with
      -- two args, and does not fall back to the @age extern.
      pure $ f64Arity "adult_at_18" mlir == Just 1
          && T.isInfixOf "func.call @is_adult" mlir
          && not (T.isInfixOf "func.call @age()" mlir)
          && Text.isInfixOf "arith.cmpf" mlir

-- | An @export whose /helper/ reads an ASSUME: the export's ABI takes the
-- ASSUME (matching the schema's transitive read-set), the helper takes it
-- too, and the export passes its parameter through rather than calling
-- the extern — so the host-supplied value is the one the helper sees.
testHelperReadAssumeThreaded :: IO Bool
testHelperReadAssumeThreaded = do
  let src = T.unlines
        [ "ASSUME `age` IS A NUMBER"
        , ""
        , "GIVETH A BOOLEAN"
        , "DECIDE `is_adult` IF `age` >= 18"
        , ""
        , "@export Helper reads the ASSUME"
        , "GIVEN `licensed` IS A BOOLEAN"
        , "GIVETH A BOOLEAN"
        , "DECIDE `may_drive` IF `is_adult` AND `licensed`"
        ]
  case lowerSource src of
    Left errs -> do
      putStrLn $ "\n    typecheck failed: " <> show errs
      pure False
    Right mlir ->
      pure $ f64Arity "may_drive" mlir == Just 2
          && f64Arity "is_adult" mlir == Just 1
          && T.isInfixOf "func.call @is_adult" mlir
          && not (T.isInfixOf "func.call @age()" mlir)

-- | When the @export-ed function's parameter type is DECLAREd in an
-- IMPORTed module (not in the main file), the schema must still expand
-- the record's fields. Regression test for the ASEAN Cosmetic Directive
-- case where Information.l4 imports Declarations.l4 and the schema came
-- out as bare {"type":"object"}.
testSchemaUsesImportedDeclares :: IO Bool
testSchemaUsesImportedDeclares = do
  let declarations = T.unlines
        [ "DECLARE Widget HAS"
        , "    `serial`  IS A STRING"
        , "    `weight`  IS A NUMBER"
        ]
      info = T.unlines
        [ "IMPORT declarations"
        , ""
        , "@export Inspect a widget"
        , "GIVEN w IS A Widget"
        , "GIVETH A BOOLEAN"
        , "DECIDE `widget ok` IS w's weight > 0"
        ]
      vfs = vfsFromList [("declarations", declarations)]
  case checkWithImportsAndUri vfs "info" info of
    Left errs -> do
      putStrLn $ "\n    typecheck failed: " <> show errs
      pure False
    Right tc -> do
      let mainMod = tc.tcdModule
          depMods = map (\ri -> ri.riTypeChecked.program) tc.tcdResolvedImports
          bundle  = bundleExports "info.wasm" "test" tc.tcdInfoMap (substitutedEntityInfo tc) mainMod depMods
          json    = TE.decodeUtf8 (LBS.toStrict (encodeBundle bundle))
      -- The two field names must appear in the schema — they only show
      -- up if the imported DECLARE was reachable from typeToParameter.
      let ok = T.isInfixOf "\"serial\"" json
            && T.isInfixOf "\"weight\"" json
            && T.isInfixOf "\"propertyOrder\"" json
      unless ok $
        putStrLn $ "\n    schema missing imported fields. got:\n    " <> T.unpack json
      pure ok
  where
    unless b act = if b then pure () else act

-- | A CONSIDER on a STRING with string-literal WHEN patterns must
-- compile each branch test to a @__l4_str_eq@ runtime call (content
-- equality), not an unconditional always-match. Regression test: the
-- @PatLit String@ case used to return @trueI1@, so the first WHEN
-- branch always matched regardless of the scrutinee. Mirrors the
-- @jl4/examples/ok/consider-primitives.l4@ @`classify string`@ fixture
-- but inlined so no IMPORT is needed.
testStringPatternStrEq :: IO Bool
testStringPatternStrEq = do
  let src = T.unlines
        [ "@export Classify a string"
        , "GIVEN s IS A STRING"
        , "GIVETH A NUMBER"
        , "`classify string` MEANS"
        , "  CONSIDER s"
        , "    WHEN \"a\" THEN 1"
        , "    WHEN \"b\" THEN 2"
        , "    OTHERWISE 0"
        ]
  case lowerSource src of
    Left errs -> do
      putStrLn $ "\n    typecheck failed: " <> show errs
      pure False
    Right mlir -> do
      let ok = T.isInfixOf "@__l4_str_eq" mlir
      unless ok $
        putStrLn "\n    expected a __l4_str_eq call for the string-literal patterns"
      pure ok
  where
    unless b act = if b then pure () else act

-- | A CONSIDER over the EITHER builtin (payload-carrying LEFT / RIGHT
-- constructor patterns) must compile @supported:true@ and lower to a
-- real tag dispatch — NOT refuse with "could not be resolved to an enum
-- tag". EITHER a b is a payload-CARRYING ADT (like MAYBE), represented
-- as a 2-slot [tag, payload] record: LEFT tagged 0.0, RIGHT tagged 1.0,
-- payload in slot 1. This is the ledger #10 fix; the four orchestrator
-- helpers (isViolation/getConfidence/getAllTests/extractText) used to
-- refuse on exactly these patterns.
--
-- The source both CONSTRUCTS the EITHER (via a helper that returns
-- @RIGHT n@ / @LEFT "neg"@) and DESTRUCTURES it, so it exercises the
-- construction path (@__l4_alloc@ 2-slot record) and the pattern path
-- (@scf.if@ tag dispatch + payload bind) together.
testEitherConsiderSupported :: IO Bool
testEitherConsiderSupported = do
  let src = T.unlines
        [ "GIVEN n IS A NUMBER"
        , "GIVETH AN EITHER STRING NUMBER"
        , "`classify` MEANS"
        , "  IF n GREATER THAN 0 THEN RIGHT n ELSE LEFT \"neg\""
        , ""
        , "@export Either dispatch"
        , "GIVEN n IS A NUMBER"
        , "GIVETH A NUMBER"
        , "`either dispatch` MEANS"
        , "  CONSIDER `classify` n"
        , "    WHEN RIGHT v THEN v TIMES 2"
        , "    WHEN LEFT s THEN 0 MINUS STRINGLENGTH s"
        ]
  case (lowerSource src, schemaWithDiagnostics src) of
    (Left errs, _) -> do
      putStrLn $ "\n    typecheck/lower failed: " <> show errs
      pure False
    (_, Left errs) -> do
      putStrLn $ "\n    schema failed: " <> show errs
      pure False
    (Right mlir, Right json) -> do
      let noRefuse = not (T.isInfixOf "could not be resolved to an enum tag" json)
          supported = T.isInfixOf "\"supported\":true" json
          dispatched = T.isInfixOf "scf.if" mlir
          constructed = T.isInfixOf "__l4_alloc" mlir
          ok = noRefuse && supported && dispatched && constructed
      unless ok $ do
        putStrLn "\n    expected supported:true EITHER dispatch (no enum-tag refusal)."
        putStrLn $ "    noRefuse=" <> show noRefuse <> " supported=" <> show supported
          <> " scf.if=" <> show dispatched <> " __l4_alloc=" <> show constructed
        putStrLn $ "    json: " <> T.unpack (T.take 400 json)
      pure ok
  where
    unless b act = if b then pure () else act

-- | Regression guard for the ledger #10 shadow refutation. A user DECLAREs
-- an @ONE OF@ enum whose constructors are named LEFT / RIGHT and CARRY a
-- payload (@RIGHT HAS rv IS A NUMBER@ / @LEFT HAS lv IS A NUMBER@), then
-- destructures it in a CONSIDER. The builtin-EITHER lowering must NOT
-- intercept these by constructor NAME: the user enum is a different type
-- from the prelude EITHER, its constructor is lowered as a bare tag with no
-- payload slot, and reading slot 1 as if it were EITHER's [tag, payload]
-- record yields a SILENT WRONG answer (jl4-service: rev-dispatch(5)=1005;
-- the buggy WASM returned -995 at supported:true — the cardinal sin).
--
-- The fix gives user-declared constructors priority over the builtin string
-- cases (via 'isUserConstructor'), and — because construction discards the
-- payload of an enum-with-data / record constructor — REFUSES to destructure
-- one. So the export must ship @supported:false@ (→ the proxy routes to the
-- reference evaluator, which returns the correct answer) rather than compute.
testUserEitherShadowUnsupported :: IO Bool
testUserEitherShadowUnsupported = do
  let src = T.unlines
        [ "IMPORT prelude"
        , ""
        , "DECLARE Rev IS ONE OF"
        , "  RIGHT HAS rv IS A NUMBER"
        , "  LEFT  HAS lv IS A NUMBER"
        , ""
        , "GIVEN n IS A NUMBER"
        , "GIVETH A Rev"
        , "`mk rev` MEANS"
        , "  IF n GREATER THAN 0 THEN RIGHT n ELSE LEFT n"
        , ""
        , "@export rev dispatch"
        , "GIVEN n IS A NUMBER"
        , "GIVETH A NUMBER"
        , "`rev dispatch` MEANS"
        , "  CONSIDER `mk rev` n"
        , "    WHEN LEFT  a THEN a MINUS 1000"
        , "    WHEN RIGHT b THEN b PLUS 1000"
        ]
  case schemaWithDiagnostics src of
    Left errs -> do
      putStrLn $ "\n    typecheck failed: " <> show errs
      pure False
    Right json -> do
      let ok = T.isInfixOf "\"supported\":false" json
            && T.isInfixOf "payload-carrying user constructor" json
      unless ok $
        putStrLn $ "\n    expected supported:false for the user LEFT/RIGHT enum. got:\n    "
          <> T.unpack (T.take 700 json)
      pure ok
  where
    unless b act = if b then pure () else act

-- | Fail-closed guard for the enum-with-data ABI-return silent-wrong. An
-- @\@export@ whose GIVETH return type is a payload-carrying enum
-- (@ONE OF … HAS …@) cannot be marshalled across the f64 ABI: construction
-- lowers a constructor like @RIGHT n@ to a BARE enum tag (the payload is
-- discarded), so the WASM return carries only the tag while jl4-service
-- returns the full @{"RIGHT":{"rv":n}}@ value — a SILENT WRONG at
-- @supported:true@ (@mk rev 5@ → WASM @0@ vs service @{"RIGHT":{"rv":5}}@).
-- The export must therefore ship @supported:false@ so the proxy routes it to
-- the reference evaluator. This is name-independent (not a LEFT/RIGHT
-- artefact); nullary enums and records marshal faithfully and stay supported.
testDataEnumReturnUnsupported :: IO Bool
testDataEnumReturnUnsupported = do
  let src = T.unlines
        [ "IMPORT prelude"
        , ""
        , "DECLARE Res IS ONE OF"
        , "  FOO HAS fv IS A NUMBER"
        , "  BAR HAS bv IS A NUMBER"
        , ""
        , "@export make res"
        , "GIVEN n IS A NUMBER"
        , "GIVETH A Res"
        , "`make res` MEANS"
        , "  IF n GREATER THAN 0 THEN FOO n ELSE BAR n"
        ]
  case schemaWithDiagnostics src of
    Left errs -> do
      putStrLn $ "\n    typecheck failed: " <> show errs
      pure False
    Right json -> do
      let ok = T.isInfixOf "\"supported\":false" json
            && T.isInfixOf "enum-with-data" json
            && T.isInfixOf "cannot be marshalled" json
      unless ok $
        putStrLn $ "\n    expected supported:false for the enum-with-data return. got:\n    "
          <> T.unpack (T.take 700 json)
      pure ok
  where
    unless b act = if b then pure () else act

-- | Regression: the fail-closed ABI-return guard keys on the ENRICHED
-- return type (via 'typeToRetSchema'), not the written GIVETH head type,
-- so an enum-with-data nested inside the return type is caught too. Here
-- the export returns a RECORD one of whose fields is an enum-with-data:
-- 'typeToRetSchema' returns 'Nothing' for the whole record, and the
-- export must refuse (a syntactic-GIVETH check would see only @Wrapper@,
-- a record, and wave it through — the original blocker).
testRecordOfDataEnumReturnUnsupported :: IO Bool
testRecordOfDataEnumReturnUnsupported = do
  let src = T.unlines
        [ "IMPORT prelude"
        , ""
        , "DECLARE Rev IS ONE OF"
        , "  RIGHT HAS rv IS A NUMBER"
        , "  LEFT HAS lv IS A NUMBER"
        , ""
        , "DECLARE Wrapper HAS"
        , "  inner IS A Rev"
        , "  note IS A NUMBER"
        , ""
        , "@export mk wrapper"
        , "GIVEN n IS A NUMBER"
        , "GIVETH A Wrapper"
        , "`mk wrapper` MEANS"
        , "  Wrapper WITH"
        , "    inner IS (IF n GREATER THAN 0 THEN RIGHT n ELSE LEFT n)"
        , "    note IS n"
        ]
  expectUnsupportedMarshal "record-of-enum-with-data" src

-- | Regression: an enum-with-data wrapped in @MAYBE@ (or @LIST OF@) also
-- yields @typeToRetSchema = Nothing@ and must refuse. Before the fix the
-- MAYBE envelope decoded fine but the payload collapsed to a bare tag —
-- well-formed-looking JSON that silently lost data.
testMaybeDataEnumReturnUnsupported :: IO Bool
testMaybeDataEnumReturnUnsupported = do
  let src = T.unlines
        [ "IMPORT prelude"
        , ""
        , "DECLARE Rev IS ONE OF"
        , "  FOO HAS fv IS A NUMBER"
        , "  BAR HAS bv IS A NUMBER"
        , ""
        , "@export mk revmaybe"
        , "GIVEN n IS A NUMBER"
        , "GIVETH A MAYBE Rev"
        , "`mk revmaybe` MEANS JUST (FOO n)"
        ]
  expectUnsupportedMarshal "MAYBE enum-with-data" src

-- | Regression: an export with NO explicit @GIVETH@ whose body's inferred
-- type is an enum-with-data. The old syntactic-GIVETH guard saw no GIVETH
-- and waved it through; the enriched-return guard sees the inferred @Rev@
-- and refuses.
testInferredDataEnumReturnUnsupported :: IO Bool
testInferredDataEnumReturnUnsupported = do
  let src = T.unlines
        [ "IMPORT prelude"
        , ""
        , "DECLARE Rev IS ONE OF"
        , "  FOO HAS fv IS A NUMBER"
        , "  BAR HAS bv IS A NUMBER"
        , ""
        , "@export mk rev noret"
        , "GIVEN n IS A NUMBER"
        , "`mk rev noret` MEANS"
        , "  IF n GREATER THAN 0 THEN FOO n ELSE BAR n"
        ]
  expectUnsupportedMarshal "inferred enum-with-data" src

-- | Blocker regression (refutation): a @LIST OF NUMBER@ return decodes fine
-- in NEITHER the schema path (the production 'unmarshalWithSchema' has no list
-- case → returns @undefined@) NOR the scalar fallback (it then ships raw f64
-- pointer bits). Before the fix 'typeToRetSchema' returned @Just (RSList …)@,
-- so the guard passed it at supported:true — a silent wrong. Must refuse.
testListOfScalarReturnUnsupported :: IO Bool
testListOfScalarReturnUnsupported = do
  let src = T.unlines
        [ "IMPORT prelude"
        , ""
        , "@export three numbers"
        , "GIVEN n IS A NUMBER"
        , "GIVETH A LIST OF NUMBER"
        , "`three numbers` MEANS LIST n, n PLUS 1, n PLUS 2"
        ]
  expectUnsupportedMarshal "LIST OF NUMBER" src

-- | Blocker regression: a @LIST OF@ nullary-enum return. The enum itself is
-- decodable (RSEnum), but the enclosing list is not — the guard must look
-- INSIDE the list, not just at its element schema.
testListOfEnumReturnUnsupported :: IO Bool
testListOfEnumReturnUnsupported = do
  let src = T.unlines
        [ "IMPORT prelude"
        , ""
        , "DECLARE Colour IS ONE OF Red, Green, Blue"
        , ""
        , "@export three colours"
        , "GIVEN n IS A NUMBER"
        , "GIVETH A LIST OF Colour"
        , "`three colours` MEANS LIST Blue, Green, Red"
        ]
  expectUnsupportedMarshal "LIST OF nullary-enum" src

-- | Blocker regression (MOST realistic): a record whose field is a list.
-- 'unmarshalRecord' decodes the record envelope but the list field collapses
-- to @null@ — well-formed-looking JSON that silently loses the list. The
-- guard must recurse into record fields, not just the top-level return.
testRecordWithListFieldReturnUnsupported :: IO Bool
testRecordWithListFieldReturnUnsupported = do
  let src = T.unlines
        [ "IMPORT prelude"
        , ""
        , "DECLARE Bag HAS"
        , "  items IS A LIST OF NUMBER"
        , "  label IS A NUMBER"
        , ""
        , "@export mk bag"
        , "GIVEN n IS A NUMBER"
        , "GIVETH A Bag"
        , "`mk bag` MEANS"
        , "  Bag WITH"
        , "    items IS (LIST n, n PLUS 1, n PLUS 2)"
        , "    label IS n"
        ]
  expectUnsupportedMarshal "record-with-list-field" src

-- | Positive control (guards against over-refusal): a record whose fields are
-- all list-free decodables — a scalar and a nullary-enum — stays
-- @supported:true@. Proves the new list guard is TARGETED at lists and does
-- not flip every record/enum return to unsupported.
testDecodableRecordReturnSupported :: IO Bool
testDecodableRecordReturnSupported = do
  let src = T.unlines
        [ "IMPORT prelude"
        , ""
        , "DECLARE Colour IS ONE OF Red, Green, Blue"
        , ""
        , "DECLARE Tag HAS"
        , "  hue IS A Colour"
        , "  n IS A NUMBER"
        , ""
        , "@export mk tag"
        , "GIVEN n IS A NUMBER"
        , "GIVETH A Tag"
        , "`mk tag` MEANS"
        , "  Tag WITH"
        , "    hue IS Blue"
        , "    n IS n"
        ]
  case schemaWithDiagnostics src of
    Left errs -> do
      putStrLn $ "\n    [decodable-record] typecheck failed: " <> show errs
      pure False
    Right json -> do
      let ok = T.isInfixOf "\"supported\":true" json
            && not (T.isInfixOf "\"supported\":false" json)
      if ok then pure True else do
        putStrLn $ "\n    [decodable-record] expected supported:true. got:\n    "
          <> T.unpack (T.take 700 json)
        pure False

-- | Shared assertion for the ABI-return refusal tests: schema must carry
-- @supported:false@ with the marshalling diagnostic.
expectUnsupportedMarshal :: String -> T.Text -> IO Bool
expectUnsupportedMarshal label src =
  case schemaWithDiagnostics src of
    Left errs -> do
      putStrLn $ "\n    [" <> label <> "] typecheck failed: " <> show errs
      pure False
    Right json -> do
      let ok = T.isInfixOf "\"supported\":false" json
            && T.isInfixOf "cannot be marshalled" json
      if ok then pure True else do
        putStrLn $ "\n    [" <> label <> "] expected supported:false. got:\n    "
          <> T.unpack (T.take 700 json)
        pure False

-- | A CONSIDER whose WHEN guard is a computed expression (@EXACTLY
-- <expr>@, parsed to 'PatExpr') cannot be evaluated as a guard by the
-- WASM backend. It used to always-match (return @trueI1@) and ship as
-- @supported:true@; now the enclosing function must be flagged
-- @supported:false@ so the proxy routes it to a fallback evaluator.
testPatExprUnsupported :: IO Bool
testPatExprUnsupported = do
  let src = T.unlines
        [ "@export Compute"
        , "GIVEN n IS A NUMBER"
        , "GIVETH A NUMBER"
        , "`compute` MEANS"
        , "  CONSIDER n"
        , "    WHEN EXACTLY 3 THEN 6"
        , "    OTHERWISE 0"
        ]
  case schemaWithDiagnostics src of
    Left errs -> do
      putStrLn $ "\n    typecheck failed: " <> show errs
      pure False
    Right json -> do
      let ok = T.isInfixOf "\"supported\":false" json
            && T.isInfixOf "computed-expression pattern" json
      unless ok $
        putStrLn $ "\n    expected supported:false for the EXACTLY pattern. got:\n    "
          <> T.unpack (T.take 600 json)
      pure ok
  where
    unless b act = if b then pure () else act

-- | Two genuinely-different top-level definitions that share a name AND
-- an arity (ad-hoc overloads distinguished only by parameter type — the
-- real case is @daydate@'s four arity-1 @Date@ overloads) mangle to one
-- WASM symbol. The dedup post-pass silently keeps only the FIRST body;
-- we now detect the collision during lowering and flag the export
-- @supported:false@ instead of silently dispatching to the wrong body.
-- A third definition at a DIFFERENT arity forces name mangling on, so
-- the arity-1 pair actually collides on @blend__$1@.
testOverloadCollisionUnsupported :: IO Bool
testOverloadCollisionUnsupported = do
  let src = T.unlines
        [ "@export Blend"
        , "GIVEN x IS A NUMBER"
        , "GIVETH A NUMBER"
        , "`blend` MEANS x PLUS 1"
        , ""
        , "GIVEN s IS A STRING"
        , "GIVETH A NUMBER"
        , "`blend` MEANS 2"
        , ""
        , "GIVEN x IS A NUMBER"
        , "      y IS A NUMBER"
        , "GIVETH A NUMBER"
        , "`blend` MEANS x PLUS y"
        ]
  case schemaWithDiagnostics src of
    Left errs -> do
      putStrLn $ "\n    typecheck failed: " <> show errs
      pure False
    Right json -> do
      let ok = T.isInfixOf "\"supported\":false" json
            && T.isInfixOf "overload collision" json
      unless ok $
        putStrLn $ "\n    expected supported:false for the colliding overload. got:\n    "
          <> T.unpack (T.take 700 json)
      pure ok
  where
    unless b act = if b then pure () else act

-- | Two NON-exported helpers sharing a name AND arity but differing in argument
-- type (NUMBER vs STRING) must lower to DISTINCT WASM symbols so each call site
-- dispatches to the right body — the same-arity-overload fix. (Contrast
-- 'testOverloadCollisionUnsupported', where the colliding overload is @export'd
-- and so stays API-ambiguous → supported:false.) Without the fix both bodies
-- collapse to one @blend@ symbol and the dedup drops one.
testOverloadSameArityDispatch :: IO Bool
testOverloadSameArityDispatch = do
  let src = T.unlines
        [ "GIVEN x IS A NUMBER"
        , "GIVETH A NUMBER"
        , "`blend` MEANS x PLUS 1"
        , ""
        , "GIVEN s IS A STRING"
        , "GIVETH A NUMBER"
        , "`blend` MEANS 2"
        , ""
        , "@export Use both overloads"
        , "GIVEN n IS A NUMBER"
        , "      t IS A STRING"
        , "GIVETH A NUMBER"
        , "`use both` MEANS (`blend` n) PLUS (`blend` t)"
        ]
  case lowerSource src of
    Left errs -> do
      putStrLn $ "\n    typecheck/lower failed: " <> show errs
      pure False
    Right mlir -> do
      -- Both overload bodies must survive, under distinct disambiguated symbols.
      let ok = T.isInfixOf "blend__ov0" mlir && T.isInfixOf "blend__ov1" mlir
      unless' ok $
        putStrLn $ "\n    expected distinct blend__ov0/blend__ov1 symbols. got:\n    "
          <> T.unpack (T.take 700 mlir)
      pure ok
  where
    unless' b act = if b then pure () else act

-- | A bare-head DECIDE (@DECIDE factorial x IS …@, no GIVEN) must get its
-- param type from the typechecker's inferred Fun type ('enrichParamTypes'),
-- not default to @{"type":"object"}@. The object default made 'marshalArg'
-- treat the JSON number as a struct → pointer 0.0 → which, read as a
-- rational-pool handle, aliased the interned literal 0 — so factorial
-- returned 1 for EVERY input while claiming supported:true. The last of the
-- parity hunt's silent wrong answers (ledger #9 in PARITY-HUNT-LOG.md).
testBareHeadParamTyped :: IO Bool
testBareHeadParamTyped = do
  let src = T.unlines
        [ "@export default Factorial of a number"
        , "DECIDE factorial x IS"
        , "  IF x EQUALS 0"
        , "  THEN 1"
        , "  ELSE x * factorial (x - 1)"
        ]
  case schemaWithDiagnostics src of
    Left errs -> do
      putStrLn $ "\n    typecheck failed: " <> show errs
      pure False
    Right json -> do
      let ok = T.isInfixOf "\"x\":{\"type\":\"number\"}" json
            && not (T.isInfixOf "\"x\":{\"type\":\"object\"}" json)
      unless' ok $
        putStrLn $ "\n    expected bare-head param x typed number via EntityInfo. got:\n    "
          <> T.unpack (T.take 700 json)
      pure ok
  where
    unless' b act = if b then pure () else act

-- | Two DIFFERENT functions, each with its own recursive WHERE helper that
-- happens to share the name @go@ AND its arity, must lower to DISTINCT WASM
-- symbols. Local helper names are scoped in L4 but flat once lambda-lifted,
-- so before the fix both lifted to the bare symbol @go@ and the arity-only
-- mangle collapsed them into ONE body — whichever won. This is not
-- hypothetical: @prelude@ defines ten separate @go@ helpers, and @count@'s
-- won, so @sum [2,3,4]@ returned 3 (the LENGTH) and @product [2,3,4]@
-- returned 4. Here @adder@'s @go@ sums and @multiplier@'s @go@ multiplies;
-- if they collapse, one of the two bodies is silently gone.
testLocalHelperDistinctSymbols :: IO Bool
testLocalHelperDistinctSymbols = do
  let src = T.unlines
        [ "@export Sum a list"
        , "GIVEN xs IS A LIST OF NUMBER"
        , "GIVETH A NUMBER"
        , "`adder` MEANS go 0 xs"
        , "  WHERE"
        , "    go acc l MEANS"
        , "      CONSIDER l"
        , "      WHEN EMPTY THEN acc"
        , "      WHEN x FOLLOWED BY rest THEN go (acc PLUS x) rest"
        , ""
        , "@export Multiply a list"
        , "GIVEN xs IS A LIST OF NUMBER"
        , "GIVETH A NUMBER"
        , "`multiplier` MEANS go 1 xs"
        , "  WHERE"
        , "    go acc l MEANS"
        , "      CONSIDER l"
        , "      WHEN EMPTY THEN acc"
        , "      WHEN x FOLLOWED BY rest THEN go (acc TIMES x) rest"
        ]
  case lowerSource src of
    Left errs -> do
      putStrLn $ "\n    typecheck/lower failed: " <> show errs
      pure False
    Right mlir -> do
      -- Each lifted helper gets its own numbered symbol, so BOTH the adding
      -- body (__l4_rat_add) and the multiplying body (__l4_rat_mul) survive.
      let ok = T.isInfixOf "go__loc0" mlir
            && T.isInfixOf "go__loc1" mlir
            && T.isInfixOf "__l4_rat_add" mlir
            && T.isInfixOf "__l4_rat_mul" mlir
      unless' ok $
        putStrLn $ "\n    expected distinct go__loc0/go__loc1 helpers keeping both\n\
                   \    the add and the mul body. got:\n    "
          <> T.unpack (T.take 700 mlir)
      pure ok
  where
    unless' b act = if b then pure () else act

-- | An exported function that transitively calls an unsupported HELPER must
-- itself be marked @supported: false@ — call-graph diagnostic propagation.
--
-- 'markUnsupported' keys a diagnostic on the *enclosing* function, but
-- 'applyDiagnostics' only downgrades entries in @bundleExports@. A helper is
-- not an export, so without propagation the export stayed @supported: true@
-- and the proxy ran a WASM module that cannot evaluate it — the helper's
-- fail-closed FALSE surfaced as a silently WRONG answer instead of a refusal.
--
-- Here @risky@ uses an @EXACTLY@ computed pattern (unsupported by the WASM
-- backend; see 'testPatExprUnsupported'), and the exported @gate@ only
-- reaches it through @middle@, so the diagnostic must travel two hops up
-- the call graph. (Ordered STRING comparison used to be the vehicle here,
-- but it now compiles through @__l4_str_cmp@ — ledger #7 — so this test
-- switched to a construct that still legitimately refuses.)
testDiagnosticPropagatesToCaller :: IO Bool
testDiagnosticPropagatesToCaller = do
  let src = T.unlines
        [ "GIVEN a IS A NUMBER"
        , "GIVETH A NUMBER"
        , "`risky` MEANS"
        , "  CONSIDER a"
        , "    WHEN EXACTLY 3 THEN 6"
        , "    OTHERWISE 0"
        , ""
        , "GIVEN a IS A NUMBER"
        , "GIVETH A NUMBER"
        , "`middle` MEANS `risky` a"
        , ""
        , "@export Gate"
        , "GIVEN a IS A NUMBER"
        , "GIVETH A NUMBER"
        , "`gate` MEANS `middle` a"
        ]
  case schemaWithDiagnostics src of
    Left errs -> do
      putStrLn $ "\n    typecheck failed: " <> show errs
      pure False
    Right json -> do
      let ok = T.isInfixOf "\"supported\":false" json
            && T.isInfixOf "depends on" json
      unless' ok $
        putStrLn $ "\n    expected the export to inherit its helper's diagnostic. got:\n    "
          <> T.unpack (T.take 700 json)
      pure ok
  where
    unless' b act = if b then pure () else act

-- | Regression for the @lowerCmp@ rational-handle bug. The 'InfoMap' we
-- read is not run through the final substitution, so 'typeOfExpr' returns
-- @Just (InfVar …)@ for a bare NUMBER @Var@ — neither NUMBER nor STRING.
-- The fix must NOT let that 'InfVar' short-circuit the resolution: it
-- falls through to 'bindingL4Types', recovers the param's NUMBER type, and
-- routes the comparison through @__l4_rat_cmp@. A NUMBER is a rational-pool
-- /handle/, so a raw @arith.cmpf@ on it would compare handle bit-patterns
-- and almost always yield the wrong boolean. (Equality is used here so the
-- arithmetic-shape fallback can't rescue it — only the type resolution can.)
testNumberCmpInfoMapMiss :: IO Bool
testNumberCmpInfoMapMiss = do
  let src = T.unlines
        [ "@export Compare"
        , "GIVEN a IS A NUMBER"
        , "      b IS A NUMBER"
        , "GIVETH A BOOLEAN"
        , "`g` MEANS a EQUALS b"
        ]
  case lowerSource src of
    Left errs -> do
      putStrLn $ "\n    typecheck failed: " <> show errs
      pure False
    Right mlir -> do
      let ok = T.isInfixOf "@__l4_rat_cmp" mlir
            && not (bareCmpf mlir)
      unless ok $
        putStrLn "\n    expected __l4_rat_cmp (not a raw arith.cmpf on handles)"
      pure ok
  where
    unless b act = if b then pure () else act

-- | Regression for the STRING half of the same bug. A STRING is a
-- string-pool /pointer/; equality must go through @__l4_str_eq@ (content
-- equality). Before the fix, 'typeOfExpr' returned @Just (InfVar …)@ for
-- the STRING params and the old @isStringExpr@ (which trusted that @Just@
-- and had no 'bindingL4Types' fallback) reported "not a string", so
-- @a EQUALS b@ lowered to @arith.cmpf oeq@ on the two pointer
-- bit-patterns — wrong for equal-content strings interned at different
-- addresses. The fix recovers STRING from 'bindingL4Types' and emits
-- @__l4_str_eq@.
testStringEqInfoMapMiss :: IO Bool
testStringEqInfoMapMiss = do
  let src = T.unlines
        [ "@export Compare"
        , "GIVEN a IS A STRING"
        , "      b IS A STRING"
        , "GIVETH A BOOLEAN"
        , "`g` MEANS a EQUALS b"
        ]
  case lowerSource src of
    Left errs -> do
      putStrLn $ "\n    typecheck failed: " <> show errs
      pure False
    Right mlir -> do
      let ok = T.isInfixOf "@__l4_str_eq" mlir
            && not (bareCmpf mlir)
      unless ok $
        putStrLn "\n    expected __l4_str_eq (not a raw arith.cmpf on string pointers)"
      pure ok
  where
    unless b act = if b then pure () else act

-- | Ordered comparison on STRING (@<@) lowers through @__l4_str_cmp@
-- (content ordering, lexicographic by Unicode code point to match
-- jl4-core's Data.Text Ord). The runtime returns -1.0\/0.0\/1.0 and the
-- source predicate is re-applied against 0.0 — exactly like the NUMBER
-- path uses @__l4_rat_cmp@. There must be NO bare @arith.cmpf@ on the raw
-- string-pool pointers (that would order addresses, not contents).
testStringOrderedStrCmp :: IO Bool
testStringOrderedStrCmp = do
  let src = T.unlines
        [ "@export Compare"
        , "GIVEN a IS A STRING"
        , "      b IS A STRING"
        , "GIVETH A BOOLEAN"
        , "`g` MEANS a LESS THAN b"
        ]
  case lowerSource src of
    Left errs -> do
      putStrLn $ "\n    typecheck failed: " <> show errs
      pure False
    Right mlir -> do
      let ok = T.isInfixOf "@__l4_str_cmp" mlir
            && not (bareCmpf mlir)
      unless ok $
        putStrLn $ "\n    expected __l4_str_cmp (not a raw arith.cmpf on string pointers). got:\n    "
          <> T.unpack (T.take 700 mlir)
      pure ok
  where
    unless b act = if b then pure () else act

-- | When neither operand's type can be resolved by any source, the
-- compiler must fail loud rather than emit a raw @arith.cmpf@ on values
-- that might be pool handles or pointers. Since the bundle-wide
-- 'funcL4Types' map landed, a MONOMORPHIC helper's call result classifies
-- by its checked return type (see 'testHelperResultStringEq'), so the
-- unresolvable case needs a POLYMORPHIC helper: @echo : Forall a. a -> a@
-- has a type-variable return slot, which is syntactically a nullary
-- 'TyApp' — trusting it as a raw-f64 comparison key would emit an
-- @arith.cmpf@ on string-pool pointers at THIS instantiation. The
-- conservative 'classifyGroundType' must refuse it, and the export is
-- flagged @supported:false@. (This is the tyvar-hazard guard, tested
-- directly.)
testUnresolvableCmpUnsupported :: IO Bool
testUnresolvableCmpUnsupported = do
  let src = T.unlines
        [ "GIVEN a IS A TYPE"
        , "      x IS AN a"
        , "GIVETH AN a"
        , "`echo` MEANS x"
        , ""
        , "@export Compare"
        , "GIVEN a IS A STRING"
        , "      b IS A STRING"
        , "GIVETH A BOOLEAN"
        , "`g` MEANS (`echo` OF a) EQUALS (`echo` OF b)"
        ]
  case schemaWithDiagnostics src of
    Left errs -> do
      putStrLn $ "\n    typecheck failed: " <> show errs
      pure False
    Right json -> do
      let ok = T.isInfixOf "\"supported\":false" json
            && T.isInfixOf "could not be resolved" json
      unless ok $
        putStrLn $ "\n    expected supported:false for the unresolvable comparison. got:\n    "
          <> T.unpack (T.take 700 json)
      pure ok
  where
    unless b act = if b then pure () else act

-- | Ledger #6 — a comparison whose operands are helper CALL RESULTS.
-- 'funcSigs' only records MLIR types (all f64 under the uniform ABI), so
-- this used to be unclassifiable and refused. The bundle-wide
-- 'funcL4Types' map recovers the callee's checked NUMBER return type, and
-- the comparison routes through @__l4_rat_cmp@ — never a raw @arith.cmpf@
-- on the two rational-pool handles. Both operands are calls, so no
-- literal or param can rescue the classification: this exercises the
-- entity-map path itself.
testHelperResultNumberCmp :: IO Bool
testHelperResultNumberCmp = do
  let src = T.unlines
        [ "GIVEN x IS A NUMBER"
        , "GIVETH A NUMBER"
        , "`double` MEANS x TIMES 2"
        , ""
        , "@export Compare helper results"
        , "GIVEN a IS A NUMBER"
        , "      b IS A NUMBER"
        , "GIVETH A BOOLEAN"
        , "`g` MEANS (`double` OF a) GREATER THAN (`double` OF b)"
        ]
  case lowerSource src of
    Left errs -> do
      putStrLn $ "\n    typecheck failed: " <> show errs
      pure False
    Right mlir -> do
      let ok = T.isInfixOf "@__l4_rat_cmp" mlir
            && not (bareCmpf mlir)
      unless ok $
        putStrLn "\n    expected __l4_rat_cmp for helper-result NUMBER comparison"
      pure ok
  where
    unless b act = if b then pure () else act

-- | The daydate @is weekend@ shape that kept @is-a-weekday@ refusing
-- (ledger #6): a zero-arg WHERE local bound to a helper call, compared
-- against a zero-arg top-level MEANS constant. Neither side is a literal
-- or a typed param — the local has no recorded source type and the
-- constant has no GIVETH — so classification must come from the entity
-- map (the constant's INFERRED NUMBER type, and/or the local's), routing
-- the comparison through @__l4_rat_cmp@.
testWhereLocalVsConstantCmp :: IO Bool
testWhereLocalVsConstantCmp = do
  let src = T.unlines
        [ "`saturday` MEANS 6"
        , ""
        , "GIVEN days IS A NUMBER"
        , "GIVETH A NUMBER"
        , "`weekday of` MEANS days MODULO 7"
        , ""
        , "@export Is it saturday"
        , "GIVEN days IS A NUMBER"
        , "GIVETH A BOOLEAN"
        , "`probe` MEANS w EQUALS saturday"
        , "  WHERE"
        , "    w MEANS `weekday of` days"
        ]
  case lowerSource src of
    Left errs -> do
      putStrLn $ "\n    typecheck failed: " <> show errs
      pure False
    Right mlir -> do
      let ok = T.isInfixOf "@__l4_rat_cmp" mlir
            && not (bareCmpf mlir)
      unless ok $
        putStrLn "\n    expected __l4_rat_cmp for WHERE-local vs zero-arg constant"
      pure ok
  where
    unless b act = if b then pure () else act

-- | The monomorphic sibling of 'testUnresolvableCmpUnsupported' — and its
-- pre-'funcL4Types' fixture, verbatim. A STRING-returning helper's call
-- result now classifies via the entity map, so equality on two such
-- results compiles through @__l4_str_eq@ (content equality) instead of
-- refusing — and crucially not through a raw @arith.cmpf@ on the two
-- string-pool pointers.
testHelperResultStringEq :: IO Bool
testHelperResultStringEq = do
  let src = T.unlines
        [ "GIVEN x IS A STRING"
        , "GIVETH A STRING"
        , "`echo` MEANS x"
        , ""
        , "@export Compare"
        , "GIVEN a IS A STRING"
        , "      b IS A STRING"
        , "GIVETH A BOOLEAN"
        , "`g` MEANS (`echo` OF a) EQUALS (`echo` OF b)"
        ]
  case lowerSource src of
    Left errs -> do
      putStrLn $ "\n    typecheck failed: " <> show errs
      pure False
    Right mlir -> do
      let ok = T.isInfixOf "@__l4_str_eq" mlir
            && not (bareCmpf mlir)
      unless ok $
        putStrLn "\n    expected __l4_str_eq for helper-result STRING equality"
      pure ok
  where
    unless b act = if b then pure () else act

-- | True when the MLIR contains a raw @arith.cmpf@ that is NOT part of a
-- type-guaranteed comparison path (@__l4_rat_cmp@, @__l4_str_eq@ and
-- @__l4_str_cmp@ all legitimately follow up with an @arith.cmpf@ against a
-- constant to turn their f64 result into an @i1@). Used to assert the
-- rational-handle / string-pointer bug is gone.
bareCmpf :: T.Text -> Bool
bareCmpf mlir =
  T.isInfixOf "arith.cmpf" mlir
    && not (T.isInfixOf "@__l4_rat_cmp" mlir)
    && not (T.isInfixOf "@__l4_str_eq" mlir)
    && not (T.isInfixOf "@__l4_str_cmp" mlir)
