{-# LANGUAGE PatternSynonyms #-}

-- | @l4 export catala FILE@ — compile the constitutive subset of an L4 file to a
-- literate Catala @.catala_en@ module.
--
-- Selection, lowering and emission live in @jl4-core@ ('L4.Catala.Lower' /
-- 'L4.Catala.Emit') so the CLI and any future LSP/service surface share one
-- implementation; this module handles option parsing, loading + type checking
-- the file, writing the output — and one job that only the CLI can do:
-- /populating the expected values of the emitted test blocks from L4's own
-- evaluator/ (R7, §8.7). The oracle is L4, so a mismatch under @clerk test@
-- fails rather than self-accepts, which is exactly what @clerk test --reset@
-- would not give us.
--
-- Catala requires a module's @> Module \<Name\>@ header to equal the file's
-- basename /with its first letter capitalised/ — not a CamelCasing of it.
-- Checked against catala 1.2.1: @flat_tax.catala_en@ wants @Flat_tax@ and
-- rejects @FlatTax@ ("Rename the module to Flat_tax"), while
-- @helper2.catala_en@ is happy with @Helper2@. So when @-o@ names an output
-- file the module name is that basename capitalised, and a basename that
-- cannot /be/ a Catala module name — one holding a @-@, a @.@ or a space — is
-- rejected here rather than by the toolchain later. Without @-o@ the output
-- goes to stdout and the name comes from the L4 source's basename.
module L4.Cli.Catala
  ( CatalaOptions(..)
  , catalaOptionsParser
  , catalaCmd
  ) where

import Base (Map, Text)
import Data.Char (isAlpha, isAlphaNum, isAscii, toUpper)
import qualified Base.Text as Text
import Data.Ratio (denominator, numerator)
import qualified Data.Map.Strict as Map
import Data.Time.Calendar (Day, toGregorian)
import Text.Printf (printf)
import Options.Applicative
import System.Exit (exitFailure, exitSuccess)
import System.FilePath (takeBaseName)
import System.IO (hPutStrLn, stderr)

import qualified LSP.Core.Shake as Shake
import qualified LSP.L4.Rules as Rules
import Language.LSP.Protocol.Types (normalizedFilePathToUri)

import L4.Catala.Emit (renderModule)
import L4.Catala.IR (CatModule (..), CatSegment (..), CatTestCli (..), catIdent, catUpper)
import L4.Catala.Lower (LowerOptions (..), lowerModuleWith, renderLowerError)
import L4.Evaluate.ValueLazy (NF (..), Value (..))
import L4.EvaluateLazy (EvalDirectiveResult (..), EvalDirectiveValue (..), AssertionOutcome (..), ReductionOutcome (..))
import L4.EvaluateLazy.Machine (pattern ValBool)
import L4.Parser.SrcSpan (SrcRange)
import L4.Print (ConstructorFieldNames, extractConstructorFieldNames, prettyLayoutNF)
import L4.Syntax (Module (..), Resolved, getUnique, rawName, rawNameToText, getOriginal)
import qualified L4.TypeCheck.Environment as TC

import L4.Cli.CatalaWitness (witnessGates)
import L4.Cli.Common
import L4.Cli.Prove (z3IfAny)

data CatalaOptions = CatalaOptions
  { catFile        :: FilePath
  , catOutput      :: Maybe FilePath
  , catBooleanOnly :: Bool
  , catFixedNow    :: FixedNowOpt
  }

catalaOptionsParser :: Parser CatalaOptions
catalaOptionsParser = CatalaOptions
  <$> strArgument (metavar "FILE" <> help "Path to the .l4 file to compile to Catala")
  <*> optional
        ( strOption
            ( long "output"
           <> short 'o'
           <> metavar "FILE"
           <> help "Write the generated .catala_en to FILE instead of stdout"
            )
        )
  <*> switch
        ( long "boolean-only"
       <> help "Emit only the Mode A boolean rendering; no exception ladders, no equivalence grids"
        )
  <*> fixedNowParser

catalaCmd :: CatalaOptions -> IO ()
catalaCmd opts = do
  evalConfig <- makeEvalConfig opts.catFixedNow
  (errs, (mTc, mEval, importEnv)) <- runOneshot evalConfig opts.catFile \nfp -> do
    let uri = normalizedFilePathToUri nfp
    _ <- Shake.addVirtualFileFromFS nfp
    tc   <- Shake.use Rules.SuccessfulTypeCheck uri
    eval <- Shake.use Rules.EvaluateLazy uri
    imports <- maybe [] id <$> Shake.use Rules.GetImports uri
    deps <- Shake.uses Rules.GetLazyEvaluationDependenciesFile (map (.moduleUri) imports)
    pure (tc, eval, mconcat [ fst d | Just d <- deps ])

  case mTc of
    Nothing -> do
      putDiagnostics errs
      exitFailure
    Just tc -> do
      -- Surface non-fatal diagnostics, but proceed: a clean type-check is the
      -- precondition that matters for lowering.
      putDiagnostics errs
      let fields = extractConstructorFieldNames tc.entityInfo
      -- §8.4's witness gate (R-V10). The candidates and the evaluator decide
      -- the witnesses; the solver only proves the remaining combinations
      -- impossible, so without one a ladder that has any keeps the grid.
      (gates, vetoes, gateNotes) <-
        if opts.catBooleanOnly
          then pure (Map.empty, Map.empty, [])
          else do
            msolver <- z3IfAny "l4 export catala"
            witnessGates evalConfig tc importEnv msolver 10
              (catalaJson fields) (Text.strip . prettyLayoutNF fields)
      mapM_ (\w -> hPutStrLn stderr ("l4 export catala: " <> Text.unpack w)) gateNotes
      let lowerOpts = LowerOptions { loBooleanOnly = opts.catBooleanOnly, loWitnessGates = gates, loLadderVetoes = vetoes }
      case lowerModuleWith lowerOpts (importClosure tc) tc.module' of
        Left lerrs -> do
          putDiagnostics
            ( "l4 export catala: cannot compile these decisions to Catala:"
            : map (("  - " <>) . renderLowerError) lerrs
            )
          exitFailure
        Right m0 -> do
          let oracle       = evalOracle (fromMaybe [] mEval)
              (m1, tNotes) = fillTests fields oracle m0
          case nameFor opts.catOutput m1 of
            Left err -> do
              putDiagnostics ["l4 export catala: " <> err]
              exitFailure
            Right m -> do
              -- Warnings are advice, not failure: fallbacks and elisions must
              -- be visible (R4, R11), but they do not stop emission.
              mapM_ (\w -> hPutStrLn stderr ("l4 export catala: " <> Text.unpack w))
                    (m.modWarnings <> tNotes)
              let out = renderModule m
              case opts.catOutput of
                Just f  -> Text.writeFile f out
                Nothing -> Text.putStr out
              exitSuccess
 where
  fromMaybe d = maybe d id

  -- @-o Benefit.catala_en@ fixes the module name; keep the document's own
  -- top-level heading in step with it so the artifact does not name itself two
  -- different things.
  nameFor Nothing  m = Right m
  nameFor (Just f) m = case catalaModuleName base of
    Just nm -> Right m { modName = nm, modSegments = retitle nm m.modSegments }
    Nothing -> Left (badBase base)
   where base = Text.pack (takeBaseName f)

  badBase base =
    "-o " <> base <> ": Catala requires a module's name to be the file's basename with its first \
    \letter capitalised, and `" <> base <> "` cannot be a Catala module name (only letters, digits \
    \and `_`, starting with a letter). Write to a file whose basename is a valid one — e.g. `"
    <> Text.filter (\c -> isAscii c && (isAlphaNum c || c == '_')) base <> ".catala_en`."

  retitle nm (SegProse (l : ls) : rest)
    | "# " `Text.isPrefixOf` l = SegProse (("# " <> nm) : ls) : rest
  retitle _ segs = segs

-- | Every transitively imported module, deduplicated by URI.
--
-- The lowering needs these because the typechecker resolves a name to whichever
-- module declares it, and it does not care which: an exported decision's
-- @GIVETH@ can be a record declared in an imported file, and its body can call a
-- helper declared there. Scanning only the entry module found neither, and the
-- symptom did not say so — a type declared next door was reported as "outside
-- the v1 Catala fragment (§6)", which reads as a language limit rather than a
-- missing scan.
--
-- The same list as 'L4.Cli.Common.transitiveDeps': each module once, in the
-- order a depth-first walk of the imports meets it.
importClosure :: Rules.TypeCheckResult -> [Module Resolved]
importClosure tc = map (.module') (Rules.transitiveDependencies tc)

-- | The module name Catala will demand for a file with this basename, or
-- 'Nothing' when no module can live in a file so named.
catalaModuleName :: Text -> Maybe Text
catalaModuleName base = case Text.uncons base of
  Just (h, rest)
    | isAscii h, isAlpha h, Text.all identChar rest -> Just (Text.cons (toUpper h) rest)
  _ -> Nothing
 where
  identChar c = isAscii c && (isAlphaNum c || c == '_')

-- ---------------------------------------------------------------------------
-- R7: the expected blocks are filled from L4's evaluator
-- ---------------------------------------------------------------------------

-- | Directive results, keyed by the source range the lowering recorded.
evalOracle :: [EvalDirectiveResult] -> Map SrcRange EvalDirectiveValue
evalOracle rs = Map.fromList [ (r, res.result) | res <- rs, Just r <- [res.range] ]

-- | Replace each bound (empty) @catala-test-cli@ block with the value L4
-- computed for the directive it came from.
--
-- A directive whose value has no Catala rendering — a string (R11), a closure,
-- an evaluation that raised — loses its expected block rather than acquiring a
-- wrong one, and says so on stderr. A block with no expectation is still a
-- meaningful test to @clerk test@ (it re-runs the scope and fails on an error),
-- so the scope itself stays.
fillTests
  :: ConstructorFieldNames -> Map SrcRange EvalDirectiveValue -> CatModule
  -> (CatModule, [Text])
fillTests fields oracle m =
  ( m { modSegments = concatMap fst filled }, concatMap snd filled )
 where
  filled = map onSegment m.modSegments

  onSegment seg = case seg of
    SegTestCli t | Just rng <- t.tcBinding, null t.tcOutput ->
      case Map.lookup rng oracle of
        Nothing ->
          ([], [ note t "L4 produced no value for it (was the directive evaluated?)" ])
        Just (Reduction (ReducedErrored _)) ->
          ([], [ note t "evaluating it in L4 raised" ])
        Just (Assertion (Errored _)) ->
          ([], [ note t "evaluating it in L4 raised" ])
        -- as the Stuck it used to be (UNKNOWN-EVALUATION-SPEC §4.7.4)
        Just (Reduction (ReducedUndetermined _)) ->
          ([], [ note t "evaluating it in L4 raised" ])
        Just (Assertion (Undetermined _)) ->
          ([], [ note t "evaluating it in L4 raised" ])
        -- A refusal is not an oracle either, and it is not a raise: say which,
        -- so a reader of the run does not go hunting for a crash.
        Just (Reduction (ReducedRefused _)) ->
          ([], [ note t "L4 REFUSES to answer it, so there is no expected output" ])
        Just (Assertion (Refused _)) ->
          ([], [ note t "L4 REFUSES to answer it, so there is no expected output" ])
        Just (Assertion (FailsBecause _)) ->
          ([], [ note t "the L4 assertion behind it did not hold" ])
        Just (Assertion Holds) -> verdictSeg t True
        Just (Assertion Fails) -> verdictSeg t False
        Just (Reduction (Reduced v)) -> case catalaJson fields v of
          Nothing   -> ([], [ note t "its value has no Catala JSON rendering" ])
          Just json -> ([ SegTestCli t { tcOutput = [ wrap json ] }
                        , humanBlock (prettyLayoutNF fields v) ], [])
    _ -> ([seg], [])

  verdictSeg t b =
    ( [ SegTestCli t { tcOutput = [ wrap (if b then "true" else "false") ] }
      , humanBlock (if b then "TRUE" else "FALSE") ]
    -- R7's oracle is L4, so a false #ASSERT is transcribed faithfully as
    -- `{"result":false}` and `clerk test` passes on it — which reads, to
    -- anyone scanning the run, as "the source's assertion holds". It does
    -- not, and that has to be said out loud.
    , [ "the L4 assertion behind `" <> t.tcCommand <> "` is FALSE in L4 itself. The emitted "
        <> "block expects `false` and will pass, because R7 tests L4/Catala agreement and "
        <> "not the assertion — fix the assertion in the L4 source."
      | not b ] )

  wrap v = "{\"result\":" <> v <> "}"
  note t why = "no expected output for `" <> t.tcCommand <> "`: " <> why

  -- §8.7's disclosed cost and its mitigation: a JSON expected block is exact
  -- but not legible (`{"result":"1/4"}`), so the same value goes beside it in
  -- prose. It is prose, not a second ` ```catala-test-cli ` fence, precisely so
  -- that it is documentation and not a second thing for `clerk test` to
  -- compare. The rendering is L4's own — L4 is the oracle, and reproducing
  -- Catala's pretty printer would mean running Catala to find out what to
  -- expect, which is the self-comparison R7 exists to avoid.
  humanBlock v = SegProse [ "L4 computes that as: `" <> Text.strip v <> "`." ]

-- | Render an L4 normal form the way @catala interpret -F json@ prints the
-- corresponding Catala value.
--
-- The shapes were read off the real toolchain, Catala built from upstream commit
-- fdf4ccd5 (it reports 1.2.1, but it is not the 1.2.1 release, which prints
-- numbers as decimals and fails these tests; see the Catala page under doc):
-- numbers are exact rationals rendered as strings (@\"1000\"@, @\"5/2\"@,
-- @\"1/3\"@), booleans are JSON booleans, dates are @\"YYYY-MM-DD\"@ (see 'catalaDate'), a
-- payload-free constructor is its own name, a constructor with a payload is a
-- one-key object, a record is an object keyed by its (mangled) field names, and
-- a list is an array. Using JSON rather than the human renderer is R7's
-- amendment: the pretty printer writes @1,000.0@ where L4 writes @1000@, and
-- there is no reason to solve a canonicalisation problem we can decline to have.
-- | A date as @catala interpret -F json@ prints it: the year as C's @%04d@
-- writes it, then the month and the day. For the years 0000 to 9999 that is
-- ISO 8601; for year -4 Catala prints @-004@ where ISO 8601 writes @-0004@,
-- and the test block must hold what Catala prints.
catalaDate :: Day -> Text
catalaDate d = Text.pack (printf "%04d-%02d-%02d" y m dd)
 where
  (y, m, dd) = toGregorian d

catalaJson :: ConstructorFieldNames -> NF -> Maybe Text
catalaJson fields = goNF
 where
  goNF Omitted    = Nothing
  goNF (MkNF val) = goVal val

  goVal = \case
    ValBool b     -> Just (if b then "true" else "false")
    ValNumber r   -> Just (quoted (rational r))
    ValDate d     -> Just (quoted (catalaDate d))
    ValNil        -> Just "[]"
    v@(ValCons _ _) -> listJson v
    ValConstructor r vs
      | u == TC.nothingUnique, null vs -> Just (quoted "Absent")
      | u == TC.justUnique, [x] <- vs  -> object1 "Present" x
      | Just names <- Map.lookup u fields
      , length names == length vs
      , not (null vs) ->
          (\ps -> "{" <> Text.intercalate "," ps <> "}")
            <$> sequenceA [ (\j -> quoted (catIdent n) <> ":" <> j) <$> goNF x
                          | (n, x) <- zip names vs ]
      | null vs   -> Just (quoted (catUpper (conName r)))
      | [x] <- vs -> object1 (catUpper (conName r)) x
      where u = getUnique r
    _ -> Nothing

  object1 c x = (\j -> "{" <> quoted c <> ":" <> j <> "}") <$> goNF x

  listJson v = (\xs -> "[" <> Text.intercalate "," xs <> "]") <$> traverse goNF (spine v)
  spine (ValCons hd tl) = hd : case tl of
    MkNF v -> spine v
    Omitted -> []
  spine _ = []

-- | The /defining/ name of a constructor, which is what 'L4.Catala.Lower'
-- mangles when it emits the enumeration case.
conName :: Resolved -> Text
conName = rawNameToText . rawName . getOriginal

quoted :: Text -> Text
quoted t = "\"" <> t <> "\""

-- | Catala's JSON decimals are exact rationals: @n@ when the denominator is 1,
-- @n/d@ otherwise, in lowest terms — which is what 'Rational' already holds.
rational :: Rational -> Text
rational r
  | d == 1    = tshow n
  | otherwise = tshow n <> "/" <> tshow d
 where
  n = numerator r
  d = denominator r

tshow :: Show a => a -> Text
tshow = Text.pack . show
