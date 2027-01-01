-- | Basic tests for the L4 MLIR compiler.
--
-- Tests the MLIR IR construction and emission (no external toolchain needed).
-- Integration tests that require mlir-opt / wasmtime are separate.
module Main (main) where

import Control.Monad (when)
import Data.List (sort)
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
import L4.MLIR.Marshal (FnLiteral (..))
import L4.MLIR.Pipeline (compileToMLIR)
import L4.MLIR.Schema (DeonticExpr (..), bundleExports, applyDiagnostics, encodeBundle, patternToDeonticExpr)
import L4.Syntax (Decide (..), Deonton (..), Expr (..), Module (..), RAction (..), Section (..), TopDecl (..))

import qualified Data.Aeson as Aeson
import qualified Data.Aeson.Key as Aeson.Key
import qualified Data.Aeson.KeyMap as Aeson.KeyMap

import qualified Data.ByteString.Lazy as LBS
import qualified Data.Text.Encoding as TE
import qualified Control.Exception as E
import qualified Data.Map.Strict as Map
import qualified Data.Set as Set

import qualified L4.Lexer as Lexer

import qualified Data.ByteString.Char8 as B8
import qualified Data.Time.Zones as TZ
import Data.Time.Format.ISO8601 (iso8601Show)
import L4.EvaluateLazy.Machine (readDatetime)
import Data.Time.Zones.All (TZLabel, toTZName, tzByLabel)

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

-- | The WASM runtime backticks a name in its trace's source text the way
-- L4's printer does ('Print.quoteIfNeeded'), and for that it carries its own copy
-- of the reserved words: the lexer's keywords, all of them (the printer leaves
-- `LIST` bare only at the head of a type, which the runtime never prints). Read
-- the copy out of the runtime and compare it with the lexer's set, so a keyword
-- added to the lexer fails here until it is added to the runtime.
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
          inLexer = Set.fromList (Map.keys Lexer.keywords)
      if not (Set.null inRuntime) && inRuntime == inLexer
        then pure True
        else do
          putStrLn $ "\n    in the lexer, not the runtime: " <> show (Set.toList (inLexer `Set.difference` inRuntime))
          putStrLn $ "    in the runtime, not the lexer: " <> show (Set.toList (inRuntime `Set.difference` inLexer))
          pure False

-- | The WASM runtime reads a DATETIME from text with its own copy of the time
-- zone list the interpreter reads one with (@knownTZ@, jl4-core/src/L4/Print.hs)
-- and of which of those zones change their clocks during 2037
-- (@zoneDataEndsEarly@, jl4-core/src/L4/EvaluateLazy/Machine.hs), between the
-- BEGIN GENERATED and END GENERATED markers of runtime/jl4-runtime.mjs. Read
-- the copy out of the runtime and compare it with the list the program is built
-- with, so a tzdata update that adds or moves a zone fails here until the block
-- is regenerated (jl4-mlir/scripts/known-zones.hs).
testZoneListInSync :: IO Bool
testZoneListInSync = do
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
          section = between "BEGIN GENERATED" "END GENERATED" js
          (knownPart, changingPart) = T.breakOn "const ZONE_NAMES_CHANGING_IN_2037" section
          -- the names are the words of the odd-numbered pieces between double quotes
          quotedWords t = Set.fromList (concatMap T.words [w | (i, w) <- zip [0 :: Int ..] (T.splitOn "\"" t), odd i])
          labels = [minBound .. maxBound] :: [TZLabel]
          nameOf = T.pack . B8.unpack . toTZName
          startOf2037 = 2114380800 :: Int
          endOf2037 = 2145916800 :: Int
          changes l =
            let offsets = [TZ.diffForPOSIX (tzByLabel l) (fromIntegral t) | t <- [startOf2037, startOf2037 + 86400 .. endOf2037 - 1] ++ [endOf2037 - 1]]
             in or (zipWith (/=) offsets (drop 1 offsets))
          knownHere = Set.fromList (map nameOf labels)
          changingHere = Set.fromList [nameOf l | l <- labels, changes l]
          knownRuntime = quotedWords knownPart
          changingRuntime = quotedWords changingPart
          report what here runtime = do
            putStrLn $ "\n    " <> what <> ": in the program's list, not the runtime: " <> show (take 10 (Set.toList (here `Set.difference` runtime)))
            putStrLn $ "    " <> what <> ": in the runtime, not the program's list: " <> show (take 10 (Set.toList (runtime `Set.difference` here)))
      if not (Set.null knownRuntime) && knownRuntime == knownHere && changingRuntime == changingHere
        then pure True
        else do
          if knownRuntime == knownHere then pure () else report "zone names" knownHere knownRuntime
          if changingRuntime == changingHere then pure () else report "zones that change their clocks in 2037" changingHere changingRuntime
          putStrLn "    regenerate the block: cabal exec -v0 -- runghc jl4-mlir/scripts/known-zones.hs"
          pure False

-- | The interpreter's answers that the compiled backend's reader test is run
-- against, @test/fixtures/datetime-reader.expected.json@, are written by hand
-- from a built @l4@ (scripts/gen-datetime-expected.mjs). This fails when the
-- file disagrees with 'readDatetime', the interpreter's reader, so that
-- @cabal test all@ catches a file gone stale when that reader changes (a pull
-- request that changes only jl4-core runs no node test).
testExpectedAnswersInSync :: IO Bool
testExpectedAnswersInSync = do
  let paths = ["test/fixtures/datetime-reader.expected.json", "jl4-mlir/test/fixtures/datetime-reader.expected.json"]
      firstReadable [] = pure Nothing
      firstReadable (p : ps) = do
        r <- E.try (LBS.readFile p) :: IO (Either E.IOException LBS.ByteString)
        either (const (firstReadable ps)) (pure . Just) r
  mBytes <- firstReadable paths
  case mBytes >>= Aeson.decode of
    Just (Aeson.Object top) | Just (Aeson.Object docs) <- Aeson.KeyMap.lookup "documents" top
                            , Just (Aeson.Array days) <- Aeson.KeyMap.lookup "zoneClockDays" top
                            , Just (Aeson.Object clocks) <- Aeson.KeyMap.lookup "zoneClocks" top -> do
      let answerOf documentZone text = case readDatetime documentZone text of
            Left _ -> "refused"
            Right (utc, zone) -> T.pack (iso8601Show utc) <> " " <> zone
          str (Aeson.String t) = Just t
          str _ = Nothing
          zoneOf z = if T.null z then Nothing else Just z
          documentRows =
            [ (z, text, want)
            | (zk, Aeson.Object doc) <- Aeson.KeyMap.toList docs
            , let z = Aeson.Key.toText zk
            , section <- ["read", "readByTheInterpreterOnly"]
            , Just (Aeson.Object rows) <- [Aeson.KeyMap.lookup (Aeson.Key.fromText section) doc]
            , (tk, v) <- Aeson.KeyMap.toList rows
            , Just want <- [str v]
            , let text = Aeson.Key.toText tk
            ]
          dayList = [d | Just d <- map str (foldr (:) [] days)]
          clockRows =
            [ (text, want)
            | (zk, Aeson.Array wants) <- Aeson.KeyMap.toList clocks
            , let z = Aeson.Key.toText zk
            , (d, Just want) <- zip dayList (map str (foldr (:) [] wants))
            , let text = d <> "T12:00:00[" <> z <> "]"
            ]
          wrongDocs = [(z, text, want, got) | (z, text, want) <- documentRows, let got = answerOf (zoneOf z) text, got /= want]
          wrongClocks = [(text, want, got) | (text, want) <- clockRows, let got = T.takeWhile (/= ' ') (answerOf Nothing text), got /= want]
      if not (null documentRows) && not (null clockRows) && null wrongDocs && null wrongClocks
        then pure True
        else do
          putStrLn $ "\n    rows read: " <> show (length documentRows) <> " document rows, " <> show (length clockRows) <> " zone clock rows"
          mapM_ (\(z, text, want, got) -> putStrLn $ "    document " <> show z <> ": " <> show text <> " is " <> show got <> ", the file says " <> show want) (take 5 wrongDocs)
          mapM_ (\(text, want, got) -> putStrLn $ "    zone clock " <> show text <> " is " <> show got <> ", the file says " <> show want) (take 5 wrongClocks)
          putStrLn "    regenerate the file: node jl4-mlir/scripts/gen-datetime-expected.mjs --l4 <l4>"
          pure False
    _ -> do
      putStrLn $ "\n    cannot read or decode the expected answers from " <> show paths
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
    , test "an action that names an input maps as the name" testActionNamingAnInput
    , test "WASM trace reserved words match the lexer" testReservedWordsInSync
    , test "WASM runtime time zone list matches the interpreter's" testZoneListInSync
    , test "the compiled reader's expected answers are the interpreter's" testExpectedAnswersInSync
    , test "plain fn stays supported"          testPlainFunctionSupported
    , test "a number too long to write out is refused" $ pure $
        Aeson.decode "1e999999999" == (Nothing :: Maybe FnLiteral)
          && Aeson.decode "15e2" == Just (FnLitInt 1500)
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
    , test "a DEONTIC result is left out of the schema" $
        testExportRefused
          ["GIVETH A DEONTIC Party Act", "`refused` MEANS PARTY alice MUST ping WITHIN 3"]
    -- An ASSUME of the file is an input of an @export that reads it, itself or
    -- through another rule of the file, so the schema publishes both. The export
    -- check refuses an @export that reads an ASSUME that an imported module
    -- declares, itself or through a rule. The bundle leaves it out, as
    -- jl4-service leaves it out of a deployment ('withoutRefused'), and the
    -- file still compiles.
    , test "an export that reaches an ASSUME of the file through another rule is published, as one that reads it directly is" $
        testExportNames []
          [ "ASSUME rate IS A NUMBER"
          , ""
          , "GIVEN n IS A NUMBER"
          , "GIVETH A NUMBER"
          , "`scaled` n MEANS n TIMES rate"
          , ""
          , "@export Reach it through a helper"
          , "GIVEN n IS A NUMBER"
          , "GIVETH A NUMBER"
          , "`via` n MEANS `scaled` n"
          , ""
          , "@export Read it directly"
          , "GIVEN n IS A NUMBER"
          , "GIVETH A NUMBER"
          , "`direct` n MEANS n PLUS rate"
          ]
          ["direct", "via"]
    , test "an export that reaches an ASSUME that an imported module declares through another rule is left out of the schema" $
        testExportNames
          [ ( "lib"
            , T.unlines
                [ "ASSUME rate IS A NUMBER"
                , ""
                , "GIVEN n IS A NUMBER"
                , "GIVETH A NUMBER"
                , "`scaled` n MEANS n TIMES rate"
                ]
            )
          ]
          [ "IMPORT lib"
          , ""
          , "GIVEN n IS A NUMBER"
          , "GIVETH A NUMBER"
          , "`through the file` n MEANS `scaled` n"
          , ""
          , "@export Reach it through a rule of the import"
          , "GIVEN n IS A NUMBER"
          , "GIVETH A NUMBER"
          , "`via` n MEANS `scaled` n"
          , ""
          , "@export Reach it through a rule of the file"
          , "GIVEN n IS A NUMBER"
          , "GIVETH A NUMBER"
          , "`via the file` n MEANS `through the file` n"
          , ""
          , "@export Read none"
          , "GIVEN n IS A NUMBER"
          , "GIVETH A NUMBER"
          , "`same` n MEANS n PLUS 1"
          ]
          ["same"]
    , test "an export that reads an ASSUME that an imported module declares is left out of the schema" $
        testExportNames [("lib", "ASSUME rate IS A NUMBER\n")]
          [ "IMPORT lib"
          , ""
          , "@export Read it from the import"
          , "GIVEN n IS A NUMBER"
          , "GIVETH A NUMBER"
          , "`via` n MEANS n PLUS rate"
          , ""
          , "@export Read none"
          , "GIVEN n IS A NUMBER"
          , "GIVETH A NUMBER"
          , "`same` n MEANS n PLUS 1"
          ]
          ["same"]
    , test "a rule the check has nothing to say about is compiled" testPlainExportCompiled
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
    , test "WHERE definitions → each after what it uses"  testLocalDefinitionOrder
    , test "EQUALS of two lists in a helper → supported:false"  testListEqualsInHelper
    , test "a field two records share, in the second of them" $
        testPlacesRead [0] [] (twoRecords <> readTree "t's age")
    , test "a field two records share, in the first of them" $
        testPlacesRead [1] [] (twoRecords <> ["GIVEN t IS A Building", "GIVETH A NUMBER", "`compute` t MEANS t's age"])
    , test "a field read by its name alone" $
        testPlacesRead [1] [] (twoRecords <> readTree "height")
    , test "a field read written as a call" $
        testPlacesRead [1] [] (twoRecords <> readTree "height OF t")
    , test "a field of a field" $
        testPlacesRead [2, 0] [] $ twoRecords <>
          [ "DECLARE Yard HAS", "  label IS A STRING", "  home IS A Building", "  oak IS A Tree", ""
          , "GIVEN y IS A Yard", "GIVETH A NUMBER", "`compute` y MEANS y's oak's age" ]
    , test "a field of what a WHEN binds" $
        testPlacesRead [0, 1, 0] [] (twoRecords <>
          [ "GIVEN ts IS A LIST OF Tree", "GIVETH A NUMBER", "`compute` ts MEANS", "  CONSIDER ts"
          , "    WHEN first FOLLOWED BY rest THEN first's age", "    WHEN EMPTY THEN 0" ])
    , test "a field of an imported record" $
        testPlacesRead [1] [("sizes", T.unlines ["DECLARE Crate HAS", "  weight IS A NUMBER", "  height IS A NUMBER"])] $
          "IMPORT sizes" : twoRecords <> ["GIVEN c IS A Crate", "GIVETH A NUMBER", "`compute` c MEANS c's height"]
    , test "a field that is worked out → supported:false, by name" $
        testExportMark (notStoredMark "area") [] $
          plotWith ["  area IS A NUMBER MEANS width TIMES depth"] <> exportOfPlot "p's area"
    , test "a rule read with 's → supported:false, by name" $
        testExportMark (notStoredMark "area") [] $
          plotWith [] <> areaRule <> exportOfPlot "p's area"
    , test "the same rule as a call stays supported" $
        testExportMark Nothing [] $
          plotWith [] <> areaRule <> exportOfPlot "area p"
    , test "a helper that reads a field that is worked out → caller unsupported" $
        testExportMark (notStoredMark "area") [] $
          plotWith ["  area IS A NUMBER MEANS width TIMES depth"] <> exportOfPlot "`half the area` p" <>
          ["", "GIVEN p IS A Plot", "GIVETH A NUMBER", "`half the area` p MEANS p's area DIVIDED BY 2"]
    , test "a field of one choice of a ONE OF → supported:false" $
        testExportMark (Just "the field 'side' belongs to one choice of a ONE OF") []
          [ "DECLARE Shape IS ONE OF", "  Circle HAS radius IS A NUMBER", "  Square HAS side IS A NUMBER", ""
          , "@export", "GIVEN n IS A NUMBER", "GIVETH A NUMBER", "`compute` n MEANS (Square n)'s side" ]
    , test "a rule called WITH its inputs is a call" testCalledWithInputs
    , test "a choice two types share has the number of its own type" $
        testComputeBody ["arith.constant 2.0 "] ["arith.constant 1.0 "] [] $ twoLights <>
          ["GIVEN l IS A Light", "GIVETH A BOOLEAN", "`compute` l MEANS l EQUALS amber"]
    , test "the same in a WHEN" $
        testComputeBody ["arith.constant 2.0 "] [] [] $ twoLights <>
          [ "GIVEN l IS A Light", "GIVETH A BOOLEAN", "`compute` l MEANS", "  CONSIDER l"
          , "    WHEN amber THEN TRUE", "    OTHERWISE FALSE" ]
    , test "a choice named NOTHING is not the built-in" $
        testComputeBody ["arith.constant 1.0 "] ["call"] []
          ["DECLARE Found IS ONE OF something, NOTHING", "GIVETH A Found", "`compute` MEANS NOTHING"]
    , test "a rule of the file named count is called" $
        testComputeBody ["@count("] ["@__l4_list_count"] []
          [ "GIVEN n IS A NUMBER", "GIVETH A NUMBER", "count n MEANS n PLUS 1", ""
          , "GIVEN n IS A NUMBER", "GIVETH A NUMBER", "`compute` n MEANS count n" ]
    , test "a rule of an import is called beside an exported one of its name" $
        testComputeBody ["@fee__ov0("] ["@fee("]
          [("fees", T.unlines ["GIVEN n IS A NUMBER", "GIVETH A NUMBER", "fee n MEANS n TIMES 2"])]
          [ "IMPORT fees", "@export The fee", "GIVEN s IS A BOOLEAN", "GIVETH A NUMBER", "fee s MEANS IF s THEN 70 ELSE 80", ""
          , "GIVEN n IS A NUMBER", "GIVETH A NUMBER", "`compute` n MEANS fee n" ]
    , test "a local helper is handed an input with a rule's name" $
        testComputeBody ["@add__loc0(%"] ["@fee("] []
          [ "GIVEN n IS A NUMBER", "GIVETH A NUMBER", "fee n MEANS n", ""
          , "GIVEN fee IS A NUMBER", "GIVETH A NUMBER", "`compute` fee MEANS add 2", "  WHERE", "    add k MEANS k PLUS fee" ]
    , test "a declared type named Date is given back as what it is" testDeclaredDate
    , test "a number inside JUST is compared" $
        testComputeBody ["@__l4_rat_cmp", "-> (i1)"] [] [] $ maybeNumber "JUST 3"
    , test "a choice inside JUST is compared" $
        testComputeBody ["arith.constant 2.0 ", "-> (i1)"] [] []
          [ "DECLARE Light IS ONE OF green, unlit, amber", "GIVEN m IS A MAYBE Light", "GIVETH A BOOLEAN", "`compute` m MEANS"
          , "  CONSIDER m", "    WHEN JUST amber THEN TRUE", "    OTHERWISE FALSE" ]
    , test "both parts of FOLLOWED BY are compared" $
        testComputeBody ["@__str_0", "@__str_1", "@__l4_str_eq", "-> (i1)"] [] []
          [ "GIVEN xs IS A LIST OF STRING", "GIVETH A BOOLEAN", "`compute` xs MEANS", "  CONSIDER xs"
          , "    WHEN \"a\" FOLLOWED BY \"b\" FOLLOWED BY r THEN TRUE", "    OTHERWISE FALSE" ]
    , test "a name inside a pattern is not compared" $
        testComputeBody [] ["-> (i1)"] [] $ maybeNumber "JUST x"
    , test "a value that no branch fits is an error" $
        testComputeBody ["@__l4_no_branch()"] [] []
          ["GIVEN m IS A MAYBE NUMBER", "GIVETH A NUMBER", "`compute` m MEANS", "  CONSIDER m", "    WHEN JUST x THEN x"]
    , test "a definition that may have no branch is worked out where it is used" $
        testComputeBody ["scf.if", "@v__loc0("] [] []
          [ "GIVEN m IS A MAYBE NUMBER", "GIVETH A NUMBER", "`compute` m MEANS IF m EQUALS NOTHING THEN 0 ELSE v", "  WHERE"
          , "    v MEANS CONSIDER m WHEN JUST x THEN x" ]
    , test "definitions that stand in each other are each compiled once" $
        testFunctionInputs [("v30__loc29", 1)] $ ["@export", "GIVEN n IS A NUMBER", "GIVETH A NUMBER", "`compute` n MEANS " <> nested 1]
    , test "one that has a branch for every value is worked out once" $
        testComputeBody [] ["__loc0("] []
          [ "DECLARE Hue IS ONE OF red, amber", "GIVEN h IS A Hue", "GIVETH A NUMBER", "`compute` h MEANS v PLUS v", "  WHERE"
          , "    v MEANS", "      CONSIDER h", "        WHEN red THEN 1", "        WHEN amber THEN 2" ]
    , test "EQUALS of two records is refused" $
        testRefused "comparison of two values that are not" $ onePlot <> ["GIVETH A BOOLEAN", "`compute` p MEANS p EQUALS Plot 1 2"]
    , test "EQUALS of two lists is refused" $
        testRefused "comparison of two values that are not" ["@export", "GIVEN xs IS A LIST OF NUMBER", "GIVETH A BOOLEAN", "`compute` xs MEANS xs EQUALS LIST 3"]
    , test "EQUALS of two values of any one type is refused" $
        testRefused "comparison of two values that are not"
          [ "GIVEN a IS A TYPE, x IS AN a, y IS AN a", "GIVETH A BOOLEAN", "same x y MEANS x EQUALS y"
          , "@export", "GIVEN n IS A NUMBER", "GIVETH A BOOLEAN", "`compute` n MEANS same n 3" ]
    , test "EQUALS with EMPTY is compiled" $
        testComputeBody ["arith.cmpf oeq"] [] [] ["GIVEN xs IS A LIST OF NUMBER", "GIVETH A BOOLEAN", "`compute` xs MEANS xs EQUALS EMPTY"]
    , test "TOSTRING of a BOOLEAN is refused" $
        testRefused "TOSTRING of a value that is not a NUMBER" ["@export", "GIVEN b IS A BOOLEAN", "GIVETH A STRING", "`compute` b MEANS TOSTRING b"]
    , test "TOSTRING of a NUMBER is compiled" $
        testComputeBody ["@__l4_to_string("] [] [] ["GIVEN n IS A NUMBER", "GIVETH A STRING", "`compute` n MEANS TOSTRING n"]
    , test "JSONENCODE of a record is refused" $
        testRefused "JSONENCODE of a value that is not a NUMBER" $ onePlot <> ["GIVETH A STRING", "`compute` p MEANS JSONENCODE p"]
    , test "JSONDECODE to a text is refused" $
        testRefused "JSONDECODE to a type that is not NUMBER" (decodes "STRING")
    , test "JSONDECODE to a NUMBER is compiled" $
        testComputeBody ["@__l4_json_decode("] [] [] (decodes "NUMBER")
    , test "a MAYBE inside a list, in an input, is refused" $
        testRefused "a MAYBE inside a LIST or a MAYBE" ["@export", "GIVEN ms IS A LIST OF (MAYBE NUMBER)", "GIVETH A NUMBER", "`compute` ms MEANS 1"]
    , test "a sum inside a pattern is refused" $
        testRefused "computed-expression pattern" $ "@export" : maybeNumber "JUST (1 PLUS 2)"
    , test "a choice with a value inside a pattern is refused" $
        testRefused "payload-carrying user constructor"
          [ "DECLARE Shape IS ONE OF", "  Dot", "  Square HAS side IS A NUMBER", "@export", "GIVEN n IS A NUMBER", "GIVETH A BOOLEAN"
          , "`compute` n MEANS", "  CONSIDER JUST (Square n)", "    WHEN JUST (Square 3) THEN TRUE", "    OTHERWISE FALSE" ]
    , test "unsupported helper → caller unsupported" testDiagnosticPropagatesToCaller
    , test "NUMBER == (InfoMap miss) → __l4_rat_cmp" testNumberCmpInfoMapMiss
    , test "STRING == (InfoMap miss) → __l4_str_eq"  testStringEqInfoMapMiss
    , test "STRING ordered < → __l4_str_cmp"         testStringOrderedStrCmp
    , test "tyvar-return cmp → supported:false"      testUnresolvableCmpUnsupported
    , test "helper-result NUMBER cmp → __l4_rat_cmp" testHelperResultNumberCmp
    , test "WHERE-local vs constant → __l4_rat_cmp"  testWhereLocalVsConstantCmp
    , test "helper-result STRING == → __l4_str_eq"   testHelperResultStringEq
    , test "bracketed-expression CONSIDER → supported:false" $
        testComputedPatternUnsupported [ "`the limit` MEANS 5", "" ]
          [ "GIVEN n IS A NUMBER", "GIVETH A NUMBER", "`compute` MEANS"
          , "  CONSIDER n"
          , "    WHEN (`the limit` PLUS 1) THEN 6"
          , "    OTHERWISE 0" ]
    , test "a computed pattern in the last branch → supported:false" $
        testComputedPatternUnsupported [ "`the limit` MEANS 5", "" ]
          [ "GIVEN n IS A NUMBER", "GIVETH A NUMBER", "`compute` MEANS"
          , "  CONSIDER n"
          , "    WHEN 4 THEN 5"
          , "    WHEN (`the limit` PLUS 1) THEN 6" ]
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

-- | A module that imports the given modules (name and source) and has these
-- lines: the names that the schema of its bundle publishes, as the export check
-- leaves them. A module with no import is compiled as well, as it is where it is
-- compiled that the file must still stand.
testExportNames :: [(T.Text, T.Text)] -> [T.Text] -> [T.Text] -> IO Bool
testExportNames imports srcLines want =
  case checkWithImportsAndUri (vfsFromList imports) "main" src of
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
              names = exportedNames (TE.decodeUtf8 (LBS.toStrict (encodeBundle bundle)))
          compiled <- if null imports then compileFixture src else pure Nothing
          if sort names == sort want && compiled == Nothing
            then pure True
            else do
              putStrLn $ "\n    exports: " <> show names <> ", wanted " <> show want <> "\n    compiled: " <> show compiled
              pure False
 where
  src = T.unlines srcLines

-- | The names of the functions a schema publishes.
exportedNames :: T.Text -> [T.Text]
exportedNames json = case Aeson.decodeStrict (TE.encodeUtf8 json) of
  Just (Aeson.Object o)
    | Just (Aeson.Object fns) <- Aeson.KeyMap.lookup "functions" o -> map Aeson.Key.toText (Aeson.KeyMap.keys fns)
  _ -> []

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

-- | An action that is a name of an input of the rule is a reference, and it
-- maps as the name does: a parameter reference, as a 'PatVar' does. An @EXACTLY@
-- before the name is the same pinned name. A name that is only an action stays a
-- bare name. A name of a value the file defines is rule source, since the
-- runtime would look a parameter reference for it up in the arguments and not
-- find it. An action that carries a pinned name or expression is rule source,
-- spelled as the command line spells it.
--
-- Contract rules are left out of a bundle, so this goes through
-- 'patternToDeonticExpr' itself.
testActionNamingAnInput :: IO Bool
testActionNamingAnInput =
  case checkWithImportsAndUri emptyVFS "main" source of
    Left errs -> do
      putStrLn $ "\n    the module did not check: " <> show errs
      pure False
    Right r
      | not r.tcdSuccess -> do
          putStrLn $ "\n    the module has type errors: " <> show (length r.tcdErrors)
          pure False
      | otherwise -> do
          let MkModule _ _ (MkSection _ _ _ _ decls) = r.tcdModule
              got = [ patternToDeonticExpr (`elem` ["chosen", "price"]) deonton.action.action
                    | Decide _ (MkDecide _ _ _ (Regulative _ deonton)) <- decls
                    ]
              want =
                [ DEParam "chosen"
                , DEParam "chosen"
                , DEName "pay"
                , DELiteral "payment price"
                , DELiteral "payment (price PLUS 50)"
                , DELiteral "fixed"
                ]
          when (got /= want) $
            putStrLn $ "\n    expected " <> show want <> "\n    got      " <> show got
          pure (got == want)
  where
    source = T.unlines
      [ "DECLARE Party IS ONE OF Buyer"
      , "DECLARE Act IS ONE OF"
      , "  pay"
      , "  payment HAS amount IS A NUMBER"
      , ""
      , "GIVEN chosen IS AN Act"
      , "GIVETH A DEONTIC Party Act"
      , "`names an input` chosen MEANS"
      , "  PARTY Buyer MUST chosen WITHIN 1"
      , ""
      , "GIVEN chosen IS AN Act"
      , "GIVETH A DEONTIC Party Act"
      , "`pins an input` chosen MEANS"
      , "  PARTY Buyer MUST (EXACTLY chosen) WITHIN 1"
      , ""
      , "GIVETH A DEONTIC Party Act"
      , "`names an action` MEANS"
      , "  PARTY Buyer MUST pay WITHIN 1"
      , ""
      , "GIVEN price IS A NUMBER"
      , "GIVETH A DEONTIC Party Act"
      , "`names an input in an argument` price MEANS"
      , "  PARTY Buyer MUST payment price WITHIN 1"
      , ""
      , "GIVEN price IS A NUMBER"
      , "GIVETH A DEONTIC Party Act"
      , "`brackets an expression in an argument` price MEANS"
      , "  PARTY Buyer MUST payment (price PLUS 50) WITHIN 1"
      , ""
      , "fixed MEANS pay"
      , ""
      , "GIVETH A DEONTIC Party Act"
      , "`names a value of the file` MEANS"
      , "  PARTY Buyer MUST fixed WITHIN 1"
      ]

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
-- the arity-1 pair actually collides on @blend__$1@. Both of the pair are
-- exported, since a rule that is not has a symbol of its own.
testOverloadCollisionUnsupported :: IO Bool
testOverloadCollisionUnsupported = do
  let src = T.unlines
        [ "@export Blend"
        , "GIVEN x IS A NUMBER"
        , "GIVETH A NUMBER"
        , "`blend` MEANS x PLUS 1"
        , ""
        , "@export Blend of a text"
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
-- 'testOverloadCollisionUnsupported', where both are @export'd and so callers
-- could mean either → supported:false.) Without the fix both bodies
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

-- | L4 lets a definition of a WHERE use one that is written below it. Lowered
-- as written, @firstOfMonth@ called a symbol that nothing defines, and the
-- compiled rule stopped with "unresolved runtime symbol". 'Date' of @daydate@
-- has this shape. The second helper hands on @n@, which its own body does not
-- mention: lowered without it, the whole file did not compile.
testLocalDefinitionOrder :: IO Bool
testLocalDefinitionOrder = do
  let src = T.unlines
        [ "@export Uses above definitions"
        , "GIVEN n IS A NUMBER"
        , "GIVETH A NUMBER"
        , "`order` n MEANS outer firstOfMonth"
        , "  WHERE"
        , "    GIVEN a IS A NUMBER"
        , "    GIVETH A NUMBER"
        , "    outer a MEANS inner (a TIMES 100)"
        , "    firstOfMonth MEANS monthsOn TIMES 2"
        , "    GIVEN b IS A NUMBER"
        , "    GIVETH A NUMBER"
        , "    inner b MEANS b PLUS n"
        , "    monthsOn MEANS n MINUS 1"
        ]
  case lowerSource src of
    Left errs -> do
      putStrLn $ "\n    typecheck/lower failed: " <> show errs
      pure False
    Right mlir -> do
      let calls   = [ T.takeWhile (/= '(') c | (_, c) <- T.breakOnAll "call @" mlir ]
          callsTo = length . (`filter` calls) . T.isInfixOf
          params  = [ T.count "f64" (T.takeWhile (/= ')') f)
                    | (_, f) <- T.breakOnAll "func.func @outer__loc" mlir ]
          ok = callsTo "monthsOn" == 0 && callsTo "firstOfMonth" == 0
            && callsTo "inner__loc" > 0 && not (null params) && all (== 2) params
      if ok then pure () else putStrLn $
        "\n    expected no call to a value, and outer with two parameters. calls: "
          <> show calls <> ", parameters: " <> show params
      pure ok

-- | A helper that is handed two lists and compares them is refused: with the
-- type of its own first input, a STRING, it compared them as texts.
testListEqualsInHelper :: IO Bool
testListEqualsInHelper = do
  let src = T.unlines
        [ "@export Compares two inputs in a helper"
        , "GIVEN l IS A LIST OF NUMBER"
        , "      m IS A LIST OF NUMBER"
        , "GIVETH A BOOLEAN"
        , "`same` l m MEANS `are they` \"late\""
        , "  WHERE"
        , "    GIVEN word IS A STRING"
        , "    GIVETH A BOOLEAN"
        , "    `are they` word MEANS l EQUALS m"
        ]
  case schemaWithDiagnostics src of
    Left errs -> do
      putStrLn $ "\n    typecheck failed: " <> show errs
      pure False
    Right json | T.isInfixOf "\"supported\":false" json -> pure True
               | otherwise -> do
      putStrLn $ "\n    expected a refusal. got:\n    " <> T.unpack (T.take 700 json)
      pure False

-- | Two records with the same two fields, in opposite orders.
twoRecords :: [T.Text]
twoRecords =
  [ "DECLARE Building HAS", "  height IS A NUMBER", "  age IS A NUMBER", ""
  , "DECLARE Tree HAS", "  age IS A NUMBER", "  height IS A NUMBER", "" ]

readTree :: T.Text -> [T.Text]
readTree body = ["GIVEN t IS A Tree", "GIVETH A NUMBER", "`compute` t MEANS " <> body]

-- | The places that the rule @compute@ reads in memory, in order, are the ones
-- expected. A field of a record is read at its place in the declaration.
testPlacesRead :: [Int] -> [(T.Text, T.Text)] -> [T.Text] -> IO Bool
testPlacesRead want imports srcLines =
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
              mlir = renderMLIR (lowerProgramWithInfo r.tcdInfoMap (substitutedEntityInfo r) r.tcdModule deps)
              body = fst (T.breakOn "return" (snd (T.breakOn "func.func @compute(" mlir)))
              -- Each read takes its offset in bytes from the constant above it.
              offsets = [ T.takeWhile (/= ' ') (snd (T.breakOnEnd "arith.constant " before))
                        | (before, _) <- T.breakOnAll " = llvm.getelementptr" body ]
              good = offsets == map (T.pack . show . (* 8)) want
          if good then pure () else putStrLn $ "\n    wanted the places " <> show want <> ", got the offsets " <> show offsets
          pure good

-- | Two types that share a choice, at different places.
twoLights :: [T.Text]
twoLights = ["DECLARE Colour IS ONE OF red, amber", "DECLARE Light IS ONE OF green, unlit, amber", ""]

-- | The body of the compiled rule @compute@ has each of the first texts, and
-- none of the second.
testComputeBody :: [T.Text] -> [T.Text] -> [(T.Text, T.Text)] -> [T.Text] -> IO Bool
testComputeBody wanted unwanted imports srcLines =
  case checkWithImportsAndUri (vfsFromList imports) "main" (T.unlines srcLines) of
    Right r | r.tcdSuccess -> do
      let deps = map (\ri -> ri.riTypeChecked.program) r.tcdResolvedImports
          mlir = renderMLIR (lowerProgramWithInfo r.tcdInfoMap (substitutedEntityInfo r) r.tcdModule deps)
          body = fst (T.breakOn "func.func" (T.drop 9 (snd (T.breakOn "func.func @compute(" mlir))))
          good = not (T.null body) && all (`T.isInfixOf` body) wanted && not (any (`T.isInfixOf` body) unwanted)
      if good then pure () else putStrLn $ "\n    wanted " <> show wanted <> " and not " <> show unwanted <> " in\n" <> T.unpack body
      pure good
    Right r -> False <$ putStrLn ("\n    the module has type errors: " <> show (length r.tcdErrors))
    Left errs -> False <$ putStrLn ("\n    the module did not check: " <> show errs)

-- | Thirty definitions, each in the one before it, that may have no branch.
nested :: Int -> T.Text
nested i
  | i > 30 = "(CONSIDER n WHEN 0 THEN 1)"
  | otherwise = "(LET v" <> T.pack (show i) <> " BE " <> nested (i + 1) <> " IN v" <> T.pack (show i) <> ")"

-- | Each of these functions is compiled with this many inputs.
testFunctionInputs :: [(T.Text, Int)] -> [T.Text] -> IO Bool
testFunctionInputs want srcLines = case lowerSource (T.unlines srcLines) of
  Left errs -> False <$ putStrLn ("\n    typecheck/lower failed: " <> show errs)
  Right mlir -> do
    let inputs name = T.count "%" (T.takeWhile (/= ')') (snd (T.breakOn ("func.func @" <> name <> "(") mlir)))
        got = [ (name, inputs name) | (name, _) <- want ]
    if got == want then pure () else putStrLn ("\n    wanted " <> show want <> ", got " <> show got)
    pure (got == want)

-- | A record, and the start of an exported rule that is given one.
onePlot :: [T.Text]
onePlot = ["DECLARE Plot HAS", "  width IS A NUMBER", "  depth IS A NUMBER", "@export", "GIVEN p IS A Plot"]

-- | A rule that reads a text as a value of this type.
decodes :: T.Text -> [T.Text]
decodes ty =
  [ "@export", "GIVEN s IS A STRING", "GIVETH A BOOLEAN", "`compute` s MEANS", "  CONSIDER d", "    WHEN RIGHT x THEN TRUE", "    OTHERWISE FALSE"
  , "  WHERE", "    GIVETH AN EITHER STRING " <> ty, "    d MEANS JSONDECODE s" ]

-- | An exported rule @compute@ is refused, in these words.
testRefused :: T.Text -> [T.Text] -> IO Bool
testRefused words_ srcLines = case schemaWithDiagnostics (T.unlines srcLines) of
  Left errs -> False <$ putStrLn ("\n    typecheck failed: " <> show errs)
  Right json -> do
    let good = all (`T.isInfixOf` json) ["\"supported\":false", words_]
    if good then pure () else putStrLn ("\n    not refused in the words " <> show words_ <> ": " <> T.unpack (T.take 600 json))
    pure good

-- | A rule that asks whether a MAYBE NUMBER matches this pattern.
maybeNumber :: T.Text -> [T.Text]
maybeNumber pat =
  [ "GIVEN m IS A MAYBE NUMBER", "GIVETH A BOOLEAN", "`compute` m MEANS", "  CONSIDER m"
  , "    WHEN " <> pat <> " THEN TRUE", "    OTHERWISE FALSE" ]

-- | A record that the file declares under the name of a built-in type is given
-- back with its fields, and a synonym of that name as the type it stands for.
testDeclaredDate :: IO Bool
testDeclaredDate = do
  record  <- givesBack ["DECLARE Date HAS", "  day IS A NUMBER", "  month IS A NUMBER"] "Date n 2" "\"fieldOrder\""
  synonym <- givesBack ["DECLARE Date IS A STRING"] "\"first\"" "\"string\""
  pure (record && synonym)
  where
    givesBack declared body want = case schemaWithDiagnostics (T.unlines (declared <> ["", "@export Compute", "GIVEN n IS A NUMBER", "GIVETH A Date", "`compute` n MEANS " <> body])) of
      Left errs -> False <$ putStrLn ("\n    typecheck failed: " <> show errs)
      Right json -> do
        let given = T.take 60 (snd (T.breakOn "\"returnSchema\"" json))
            good = want `T.isInfixOf` given && not ("\"date\"" `T.isInfixOf` given)
        if good then pure () else putStrLn ("\n    wanted a result of " <> T.unpack want <> ", got " <> T.unpack given)
        pure good

-- | A record of a width and a depth, with these fields after them.
plotWith :: [T.Text] -> [T.Text]
plotWith more = ["DECLARE Plot HAS", "  width IS A NUMBER", "  depth IS A NUMBER"] <> more <> [""]

-- | A rule over that record.
areaRule :: [T.Text]
areaRule = ["GIVEN p IS A Plot", "GIVETH A NUMBER", "area p MEANS p's width TIMES p's depth", ""]

exportOfPlot :: T.Text -> [T.Text]
exportOfPlot body = ["@export Compute", "GIVEN p IS A Plot", "GIVETH A NUMBER", "`compute` p MEANS " <> body]

-- | The mark an export gets that reads, with @'s@, what no record stores.
notStoredMark :: T.Text -> Maybe T.Text
notStoredMark name = Just $ "the field '" <> name <> "' is worked out, or is a rule read with 's, "
  <> "which the WASM backend cannot read in this form; write it as a call"

-- | A rule called WITH its inputs is a call, with each input at its own
-- position, whatever the order they are written in. It used to be built as a
-- record of the inputs, whose address was then read as the answer.
testCalledWithInputs :: IO Bool
testCalledWithInputs = do
  let src = T.unlines
        [ "GIVEN a IS A NUMBER, b IS A NUMBER"
        , "GIVETH A NUMBER"
        , "`less` a b MEANS a MINUS b"
        , ""
        , "GIVEN x IS A NUMBER, y IS A NUMBER"
        , "GIVETH A NUMBER"
        , "`compute` x y MEANS `less` WITH b IS y, a IS x"
        ]
  case lowerSource src of
    Left errs -> do
      putStrLn $ "\n    typecheck/lower failed: " <> show errs
      pure False
    Right mlir -> do
      let (params, body) = T.breakOn ")" (T.drop 1 (snd (T.breakOn "(" (snd (T.breakOn "func.func @compute(" mlir)))))
          args = T.takeWhile (/= ')') (T.drop 1 (snd (T.breakOn "(" (snd (T.breakOn "func.call @less" body)))))
          ok = not (T.null args) && map T.strip (T.splitOn "," args) == map (T.takeWhile (/= ':') . T.strip) (T.splitOn "," params)
      if ok then pure () else putStrLn $
        "\n    wanted a call of `less` with the inputs in order " <> show params <> ", got " <> show args
      pure ok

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

-- | A @CONSIDER@ whose @WHEN@ compares the scrutinee with a computed value,
-- written @EXACTLY expr@ or as an expression in brackets (both parse to
-- 'PatExpr'), cannot be evaluated as a guard by the WASM backend. It used to
-- always match (return @trueI1@) and ship as @supported: true@, so every input
-- took that branch; now the enclosing function is flagged @supported: false@,
-- so the proxy routes it to a fallback evaluator. The first argument is what
-- the file has above the exported rule, the second the rule, from its @GIVEN@.
testComputedPatternUnsupported :: [T.Text] -> [T.Text] -> IO Bool
testComputedPatternUnsupported before body = do
  let src = T.unlines (before <> ("@export Compute" : body))
  case schemaWithDiagnostics src of
    Left errs -> do
      putStrLn $ "\n    typecheck failed: " <> show errs
      pure False
    Right json -> do
      let ok = T.isInfixOf "\"supported\":false" json
            && T.isInfixOf "computed-expression pattern" json
      unless ok $
        putStrLn $ "\n    expected supported:false for the computed pattern. got:\n    "
          <> T.unpack (T.take 600 json)
      pure ok
  where
    unless b act = if b then pure () else act
