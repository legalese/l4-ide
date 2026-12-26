-- | The verdicts of @l4 prove@ in the editor: the language server's
-- @l4/prove@ request, its hover on an @#ASSERT@ and the Inspector.
--
-- "L4.Prove.Engine" decides, as it does for the @l4 prove@ command and for the
-- web editor, so the three give one verdict on one assertion; what the verdicts
-- mean is said there and in @jl4/app/L4/Cli/Prove.hs@. This module is what is the
-- server's own: how long a reader waits, the solvers' answers that it keeps between
-- edits, and the words and the JSON of its reports.
--
-- An @#ASSERT@ that the evaluator decides is not proved again, whatever it reads:
-- one over a section @GIVEN@ with a default is decided at the default.
--
-- A request gives each step the time it was asked with, as the command does. A
-- hover has two seconds for everything and the Inspector five ('total'), or six
-- each where the reader's setting has Axeyum asked ('settingSolvers'), and a
-- verdict that they had no time for says what was left out.
-- The evaluator runs in safe mode, so @FETCH@ and @POST@ make no request.
module LSP.L4.Analysis.Prove
  ( ProveConfig (..)
  , defaultProveConfig
  , ProveInputs (..)
  , loadProveInputs
  , proveInput
  , ProveReport (..)
  , proveModule
  , proveJson
  , proveText
    -- * One assertion, for the editor
  , settingSolvers
  , hoverProveConfig
  , trackedProveConfig
  , hasAssertion
  , ProofCache
  , newProofCache
  , proveOne
  , Verdict
  , Asked
  , verdictWord
  , proofNote
  , hoverText
  ) where

import Base
import qualified Base.Text as Text
import qualified Data.Aeson as Aeson
import qualified Data.Aeson.Key as Key
import Data.Char (isAlphaNum, toUpper)
import Data.Functor ((<&>))
import qualified Data.Map.Strict as Map
import System.Exit (ExitCode (..))

import Development.IDE.Graph (Action)
import qualified LSP.Core.Shake as Shake
import qualified LSP.L4.Rules as Rules

import L4.Annotation (rangeOf)
import L4.Evaluate.ValueLazy (Environment)
import L4.EvaluateLazy (EvalConfig (..), EvalDirectiveResult)
import L4.Parser.SrcSpan (SrcPos (..), SrcRange (..), prettySrcRange)
import L4.Print (prettyLayout)
import L4.Prove.Engine hiding (ProveConfig (..), oneLine, render)
import qualified L4.Prove.Engine as Engine
import L4.Syntax

import LSP.L4.Analysis.Report
import LSP.L4.Analysis.Solver

----------------------------------------------------------------------------
-- Configuration, inputs and a run
----------------------------------------------------------------------------

data ProveConfig = ProveConfig
  { timeout :: Int
    -- ^ seconds for each solver, and for each other step, per obligation
  , total   :: Maybe Int
    -- ^ seconds for everything about one obligation ('Engine.pcTotal')
  , solvers :: Either Text [SolverKind]
    -- ^ the solvers to ask, in order; empty for z3, then cvc5 if installed; or
    -- why the ones that were asked for cannot be known
  , surface :: Surface
  }

defaultProveConfig :: Surface -> ProveConfig
defaultProveConfig s = ProveConfig
  { timeout = commandSeconds
  , total = Nothing
  , solvers = Right []
  , surface = s
  }

-- | The solvers that the setting @jl4.prove.solver@ asks for, where a request does
-- not name any: by default those that @l4 prove@ asks, and with @axeyum@ those of
-- @l4 prove --solver axeyum@. Another word is not guessed at: every assertion that
-- needs a solver says what is wrong with it.
settingSolvers :: Text -> Either Text [SolverKind]
settingSolvers = \case
  "default" -> Right []
  "axeyum" -> Right [Axeyum]
  other -> Left ("the setting jl4.prove.solver is \"" <> other <> "\", and it can be \"default\" or \"axeyum\"")

-- | Is Axeyum, which is experimental, among the solvers asked for?
asksAxeyum :: ProveConfig -> Bool
asksAxeyum cfg = either (const False) (Axeyum `elem`) cfg.solvers

isAxeyum :: Solver -> Bool
isAxeyum s = s.solverName == kindName Axeyum

-- | The solvers a run asks, found and started.
chainFor :: ProveConfig -> IO (Either Text Chain)
chainFor cfg = either (pure . Left) (resolveChain cfg.surface) cfg.solvers

-- | What @l4 prove@ gives each step, unless it is told otherwise.
commandSeconds :: Int
commandSeconds = 10

-- | What a run reads: the checked module, its directives' results, the
-- environment its imports evaluate to, the evaluator's configuration (safe
-- mode is the caller's to set), and the text that was checked.
data ProveInputs = ProveInputs
  { evalConfig  :: EvalConfig
  , checked     :: Rules.TypeCheckResult
  , evaluations :: [EvalDirectiveResult]
  , importEnv   :: Environment
  , source      :: Maybe Text
  }

-- | The checked module, its directives' results and its imports'
-- environment. The imports of a file that did not check cannot be asked
-- for: the rule behind them fails, and takes the run with it. A file whose
-- imports did not all check is not evaluated either, so that what the caller
-- shows is their errors, not "could not be evaluated" for every #ASSERT.
loadProveInputs :: NormalizedUri -> Action (Maybe Rules.TypeCheckResult, Maybe [EvalDirectiveResult], Environment)
loadProveInputs uri = do
  mtc <- Shake.use Rules.SuccessfulTypeCheck uri
  case mtc of
    Just tc | tc.success && tc.importsOk -> do
      meval <- Shake.use Rules.EvaluateLazy uri
      imports <- Rules.dependencyImports uri
      deps <- catMaybes <$> Shake.uses Rules.GetLazyEvaluationDependenciesFile (map (.moduleUri) imports)
      pure (mtc, meval, mconcat (map fst deps))
    _ -> pure (mtc, Nothing, mempty)

-- | What the engine reads, of a file that the language server's rules checked
-- and evaluated; for the command too.
proveInput :: Rules.TypeCheckResult -> [EvalDirectiveResult] -> Environment -> ProveInput
proveInput tc evals env = ProveInput
  { piModule = tc.module'
  , piImports = map (.module') deps
  , piEntityInfo = tc.entityInfo
  , piAllEntityInfo = tc.entityInfo <> foldMap (.entityInfo) deps
  , piInfos = tc.infos
  , piSubstitution = tc.substitution
  , piEvaluations = evals
  , piImportEnv = env
  }
 where
  deps = Rules.transitiveDependencies tc

prepared :: ProveInputs -> Prepared
prepared inp = prepare (proveInput inp.checked inp.evaluations inp.importEnv)

-- | An evaluation of a counterexample, or at a sample point, has the time of a
-- step and the memory that @l4 prove@ gives one: one that is stopped is not an
-- answer about the assertion.
engineConfig :: ProveConfig -> ProveInputs -> Engine.ProveConfig
engineConfig cfg inp = Engine.ProveConfig
  { pcTimeout = cfg.timeout
  , pcTotal = cfg.total
  , pcEvalConfig = inp.evalConfig { directiveSeconds = Just cfg.timeout, directiveMegabytesInUse = Just 2048 }
  , pcDigest = const ""  -- (no report here gives a script's SHA-256)
  }

data ProveReport = ProveReport
  { config       :: ProveConfig
  , rows         :: [Row]
  , refusedCount :: Int
    -- ^ @#ASSERT REFUSED@s, which are not proved
  , crossNames   :: [Text]
    -- ^ rules from imported files that obligations read
  , solverInfo   :: Maybe SolverReport
  }

-- | Decide every @#ASSERT@. 'Left' when a solver is needed and cannot be used,
-- in a sentence for the reader.
proveModule :: ProveConfig -> ProveInputs -> IO (Either Text ProveReport)
proveModule cfg inp = do
  let p = prepared inp
  mchain <- if needsSolver p then fmap Just <$> chainFor cfg else pure (Right Nothing)
  for mchain \chain -> do
    rs <- proveRows (engineConfig cfg inp) chain p
    info <- traverse (solverReport rs) chain
    pure ProveReport
      { config = cfg
      , rows = [ r { rowText = assertionText inp.source r.rowRange e } | (r, (_, e, _)) <- zip rs p.prLowered ]
      , refusedCount = p.prRefusedCount
      , crossNames = crossModuleNames p
      , solverInfo = info
      }

proveJson :: Text -> ProveReport -> Aeson.Value
proveJson file r = reportJson file r.rows r.refusedCount r.crossNames r.solverInfo

proveText :: Style -> Text -> ProveReport -> Text
proveText style file r = render style file r.config.surface r.rows r.refusedCount r.crossNames r.solverInfo

----------------------------------------------------------------------------
-- One assertion, for the editor
----------------------------------------------------------------------------

-- | What a hover asks with: two seconds for everything, so that it answers
-- while it is still wanted. z3 is asked first, and has one of them. (Of the 2,737
-- scripts of our tests, z3 settled 2,719 within a second, 2026-12-25.) The time is
-- counted from the first question: finding the solver, and its giving its version,
-- come before.
--
-- Axeyum is asked up to three questions about one assertion, and with less than
-- three seconds one or two of them are left out ("L4.Prove.Restate"), so where the
-- setting names it a hover has six for everything, three of them for the solver.
-- (Of the 615 assertions of our files that it is asked about, it settled 537 in ten
-- seconds, 536 in three and about 514 in two; Axeyum b7cecdf420, 2026-12-26.)
hoverProveConfig :: Either Text [SolverKind] -> ProveConfig
hoverProveConfig asked = cfg { timeout = secs, total = Just secs }
 where
  cfg = (defaultProveConfig serverSurface) { solvers = asked }
  secs = if asksAxeyum cfg then axeyumSeconds else 2

-- | What the Inspector asks with, for an @#ASSERT@ it tracks: five seconds,
-- as it asks after an edit, while the author reads on; with Axeyum, a hover's six.
trackedProveConfig :: Either Text [SolverKind] -> ProveConfig
trackedProveConfig asked = cfg { timeout = secs, total = Just secs }
 where
  cfg = (defaultProveConfig serverSurface) { solvers = asked }
  secs = if asksAxeyum cfg then axeyumSeconds else 5

axeyumSeconds :: Int
axeyumSeconds = 6

-- | Is there an @#ASSERT@ whose range passes the test? Cheap: it reads the
-- checked module only, so that a hover anywhere else starts nothing.
hasAssertion :: Rules.TypeCheckResult -> (SrcRange -> Bool) -> Bool
hasAssertion tc at = any (\(mr, _) -> maybe False at mr) asserts
 where
  asserts = [ (rangeOf ann, ()) | Assert ann _ <- _foldNodeType (: []) tc.module' :: [Directive Resolved] ]

-- | What solvers answered, by the solver and the script, without the script's
-- first line, which names a position. The Inspector re-proves what it tracks
-- after each edit, and most edits are elsewhere: the solver is then not asked
-- again. Its answer alone is kept, and not the verdict: a script does not say all
-- that the evaluator reads (a rule that raises and one that refuses have the same
-- one), so the evaluator checks the answer again each time, in the file as it is.
-- Only @sat@ and @unsat@ are kept, as a timeout may not happen again. It holds
-- 'cacheSize' answers, and starts again empty when full.
--
-- Axeyum's answers are not kept: it is an experiment, whose program its user
-- builds, and a new build, put where the old one was, may answer otherwise.
newtype ProofCache = ProofCache (IORef (Map (Text, Text) Text))

newProofCache :: IO ProofCache
newProofCache = ProofCache <$> newIORef Map.empty

cacheSize :: Int
cacheSize = 256

-- | The solver, asked only what it has not answered before.
remembering :: ProofCache -> Solver -> Solver
remembering _ solver | isAxeyum solver = solver
remembering (ProofCache cache) solver = solver
  { solverRun = \secs script -> do
      let key = (solver.solverName, Text.unlines (drop 1 (Text.lines script)))
      Map.lookup key <$> readIORef cache >>= \case
        Just said -> pure (Right said)
        Nothing -> do
          out <- solver.solverRun secs script
          case out of
            Right said | answered said ->
              atomicModifyIORef' cache \m -> (Map.insert key said (if Map.size m >= cacheSize then Map.empty else m), ())
            _ -> pure ()
          pure out
  }
 where
  -- (after an @unsat@ a solver prints an error for the script's @get-value@; after
  -- a @sat@, an error in the place of the values is no answer to keep)
  answered said = case take 1 (Text.words said) of
    ["unsat"] -> True
    ["sat"] -> not ("(error" `Text.isInfixOf` said)
    _ -> False

-- | The verdict on the first @#ASSERT@ whose range passes the test and that the
-- evaluator does not decide, as 'proveModule' would decide it, with its range.
-- 'Nothing' where there is none: the evaluator's own result is shown for one
-- that it decides. Only that assertion is sent to a solver. The 'Asked' is
-- 'Nothing' when no solver was.
proveOne :: ProofCache -> ProveConfig -> ProveInputs -> (SrcRange -> Bool) -> IO (Maybe (SrcRange, Verdict, Maybe Asked))
proveOne cache cfg inp at = for (undecidedWhere at (prepared inp)) \(r, one) ->
  (\(v, asked) -> (r, v, asked)) <$>
    if not (needsSolver one) then verdict Nothing one else chainFor cfg >>= \case
      Left why -> pure (Unknown ("no solver was asked: " <> why), Nothing)
      Right chain -> verdict (Just Chain
        { chFirst = remembering cache chain.chFirst
        , chSecond = (\sc -> sc { scGet = fmap (remembering cache) <$> sc.scGet, scPeek = fmap (fmap (remembering cache)) <$> sc.scPeek }) <$> chain.chSecond
        }) one
 where
  verdict chain one = proveRows (engineConfig cfg inp) chain one <&> \case
    row : _ -> (row.rowResult, row.rowAsked)
    [] -> (Unknown "there was no result for this #ASSERT", Nothing)

-- | A verdict as a hover shows it: 'proofNote' in a code block of plain text.
-- VS Code shows the evaluator's result on an @#ASSERT@ above it, as a
-- problem, with an icon and in the editor's font; markdown has the editor's
-- font only in a code block, so the verdict, its icon in front, is one.
hoverText :: ProveConfig -> Verdict -> Maybe Asked -> Text
hoverText cfg v masked = plainBlock (proofNote cfg v masked)

-- | A verdict in a few paragraphs of plain text, the first written as the
-- evaluator writes its own result ("assertion satisfied"), after an icon:
-- what the assertion is, then what that rests on, and which solver gave it
-- when the first gave no answer; where time was short, for what; and, where the
-- reader's setting has Axeyum asked, that it is an experiment.
proofNote :: ProveConfig -> Verdict -> Maybe Asked -> Text
proofNote cfg v masked =
  Text.intercalate "\n\n" $ filter (not . Text.null) $
    headline : lead : map sentence (rest <> attributionNotes (Row Nothing "" v masked Nothing)) <> [short, experimental]
 where
  headline = case v of
    Proved {} | holdsVacuously v -> "\x26A0\xFE0F assertion is proved, but only because its premises never hold"
              | otherwise -> "\x2705 assertion is proved"
    Refuted {} -> "\x274C assertion is refuted"
    Unknown _ -> "\x2754 assertion is undecided"
    Defect _ -> "\x26A0\xFE0F assertion is undecided"
    Decided o _ _ -> case o of
      OHolds -> "\x2705 assertion satisfied"
      OFails -> "\x274C assertion failed"
      OError -> "\x26A0\xFE0F assertion could not be evaluated"
      ORefused -> "\x2754 assertion refused"
  (lead, rest) = case v of
    Proved p
      | holdsVacuously v -> ("No input meets its premises, so it says nothing about any case.", proofCheckNotes p)
      | PremisesUnmet {} <- p.pfPremises -> (holds <> ".", proofCheckNotes p)
      | otherwise ->
          ( holds <> "; the evaluator agreed at " <> countWord p.pfPoints "point"
              <> (case p.pfPremises of PremisesMet k -> ", " <> tshow k <> " of them where its premises hold."; _ -> ".")
          , proofCheckNotes p )
    Refuted cex _ said -> ("Counterexample: " <> showBinding cex, [said])
    Unknown why -> (sentence why, [])
    Defect why -> ("A bug in l4 prove, please report it: " <> why, [])
    Decided _ _ what -> (sentence what, [])
  holds = "No value of what it reads makes it FALSE or makes it RAISE"
  -- a reader is told that there is more to be had, and where
  short = case (cfg.total, masked) of
    (Just secs, Just a)
      | not (null a.askedCut) || (undecided && any (("timeout" `Text.isPrefixOf`) . snd) a.askedNoAnswer) ->
          "There were " <> tshow secs <> " seconds for all of this"
            <> (if null a.askedCut then "" else ", and not enough of them for " <> Text.intercalate ", or for " (nubOrd a.askedCut))
            <> ". `l4 prove" <> (if asksAxeyum cfg then " --solver axeyum" else "") <> "` gives each step " <> tshow commandSeconds <> "."
    _ -> ""
  experimental
    | asksAxeyum cfg = "The setting `jl4.prove.solver` asks for Axeyum, which is an experimental solver."
    | otherwise = ""
  undecided = case v of Unknown _ -> True; _ -> False
  countWord n w = tshow n <> " " <> w <> (if n == 1 then "" else "s")
  sentence t = case Text.uncons t of
    Just (c, more) -> Text.cons (toUpper c) more
    Nothing -> t

-- | Text in a fenced code block of plain text, whose fence is longer than any
-- run of backticks in it: L4's quoted names hold backticks.
plainBlock :: Text -> Text
plainBlock t = fence <> "text\n" <> t <> "\n" <> fence
 where
  fence = Text.replicate (max 3 (longest + 1)) "`"
  longest = maximum (0 : [ Text.length g | g <- Text.group t, "`" `Text.isPrefixOf` g ])

----------------------------------------------------------------------------
-- The reports
----------------------------------------------------------------------------

-- | An @#ASSERT@ as its author wrote it, on one line, without the keyword;
-- as the pretty-printer gives it when the source cannot be read.
assertionText :: Maybe Text -> Maybe SrcRange -> Expr Resolved -> Text
assertionText source mr e =
  fromMaybe (oneLine (prettyLayout e)) do
    src <- source
    r <- mr
    t <- sourceSnippet src r
    let body = Text.strip (fromMaybe t (Text.stripPrefix "#ASSERT" (Text.stripStart t)))
    guard (not (Text.null body))
    pure body

-- | The solvers a run asked: the first one's version, and the second one's
-- only when an obligation reached it. Axeyum's says that it is an experiment.
data SolverReport = SolverReport
  { srFirst   :: Text
  , srFirstName :: Text
  , srSecond  :: Maybe (Either Text Text)
    -- ^ the second solver's version, or why it could not be asked
  , srReached :: Int
    -- ^ obligations the first solver gave no answer to
  }

solverReport :: [Row] -> Chain -> IO SolverReport
solverReport rows chain = do
  let reached = length [ () | r <- rows, Just a <- [r.rowAsked], not (null a.askedNoAnswer) ]
  secondSolver <- case chain.chSecond of
    Just sc | reached > 0 -> fmap (fmap (fmap version)) sc.scPeek
    _ -> pure Nothing
  pure (SolverReport (version chain.chFirst) chain.chFirst.solverName secondSolver reached)
 where
  version s = shortVersion s <> (if isAxeyum s then ", an experimental solver" else "")

-- | The verdict word of a row, as both reports name it.
verdictWord :: Verdict -> Text
verdictWord v = case v of
  Proved {} | holdsVacuously v -> "vacuous"
            | otherwise -> "proved"
  Refuted {} -> "refuted"
  Unknown _ -> "unknown"
  Defect _ -> "DEFECT"
  Decided o _ _ -> case o of
    OHolds -> "holds"
    OFails -> "fails"
    OError -> "error"
    ORefused -> "refused"

-- | What a proof's check left out, if anything: constructors too large for
-- any value built with them to be tried; where the check stopped adding points
-- at its budget, the constructors no point used; and where no point met the
-- premises, what is known of them.
proofCheckNotes :: Proof -> [Text]
proofCheckNotes p =
  [ "the check tried no value built with " <> quotedList p.pfSkipped <> ": each is too large"
  | not (null p.pfSkipped) ]
  <> case p.pfStopped of
       Nothing -> []
       Just unused ->
         [ "the check stopped adding points at a million parts"
             <> (if null unused then "" else "; no point used " <> quotedList unused) ]
  <> case p.pfPremises of
       PremisesUnmet {} -> [ proofNotes p { pfSkipped = [], pfStopped = Nothing } ]
       _ -> []
 where
  quotedList ns = Text.intercalate ", " [ "`" <> n <> "`" | n <- ns ]

render :: Style -> Text -> Surface -> [Row] -> Int -> [Text] -> Maybe SolverReport -> Text
render style file surface rows refusedCount crossNames solvers =
  Text.unlines $
    [ line | surface.heading, line <- [ bold style "l4 prove" <> "  " <> file, "" ] ]
    <> (if null rows then [ "  " <> dim style "no #ASSERT in this file" ] else concatMap renderRow rows)
    <> [ "" | not (null rows) ]
    <> [ "  " <> summary | not (null rows) ]
    <> map (("  " <>) . dim style) notes
 where
  locWidth = maximum (4 : map (Text.length . showRange . (.rowRange)) rows)
  textWidth = 96
  indent = Text.replicate (2 + 8 + 2 + locWidth + 2) " "

  renderRow r =
    ( "  " <> padRight 8 (paintVerdict r.rowResult (verdictWord r.rowResult))
        <> "  " <> dim style (padRight locWidth (showRange r.rowRange))
        <> "  " <> clipText textWidth ("#ASSERT " <> r.rowText) )
    : map (indent <>) (details r.rowResult <> map (dim style) (attributionNotes r))

  paintVerdict v = case v of
    Proved {} | holdsVacuously v -> bold style . yellow style
              | otherwise -> bold style . green style
    Refuted {} -> bold style . red style
    Unknown _ -> yellow style
    Defect _ -> bold style . magenta style
    Decided o _ _ -> case o of
      OHolds -> green style
      OFails -> red style
      OError -> red style
      ORefused -> cyan style

  details = \case
    Proved p -> map (dim style) (proofCheckNotes p)
    Refuted cex _ said ->
      [ "counterexample: " <> bold style (showBinding cex), dim style said ]
    Unknown why -> [ dim style why ]
    Defect why -> [ "a bug in l4 prove, please report it: " <> why ]
    Decided OHolds _ _ -> []
    Decided _ _ what -> [ dim style what ]


  summary =
    bold style (countOf (length rows) "#ASSERT") <> ": " <> Text.intercalate ", " parts
  parts =
    [ paint' (tshow n <> " " <> w) | (n, w, paint') <- solverCounts, n > 0 ]
      <> [ dim style (tshow evaluated <> " decided by the evaluator")
             <> (if evalFailed > 0 then " (" <> red style (tshow evalFailed <> if evalFailed == 1 then " fails" else " fail") <> ")" else "")
         | evaluated > 0 ]
  solverCounts =
    [ (proved, "proved", green style), (empty', "vacuous", yellow style), (refuted, "refuted", red style)
    , (unknown, "unknown", yellow style), (defects, "DEFECT", magenta style) ]

  notes =
    [ "skipped: " <> countOf refusedCount "#ASSERT REFUSED" <> " (" <> surface.evaluatorName <> " checks those)" | refusedCount > 0 ]
    <> [ "rules from imported files, read without checking them for errors they can raise: " <> Text.intercalate ", " (map quote crossNames)
       | not (null crossNames) ]
    <> maybe [] solverLines solvers

  solverLines s =
    ("solver: " <> s.srFirst)
      : case s.srSecond of
          Just (Right v) ->
            [ "second solver: " <> v <> ", asked where " <> s.srFirstName <> " gave no answer: " <> countOf s.srReached "obligation" ]
          Just (Left why) ->
            [ "second solver: " <> why <> ", so " <> countOf s.srReached "obligation" <> " " <> s.srFirstName
                <> " gave no answer to " <> (if s.srReached == 1 then "was" else "were") <> " not retried" ]
          Nothing -> []

  empty' = count \v -> case v of Proved {} -> holdsVacuously v; _ -> False
  proved = count (\case Proved {} -> True; _ -> False) - empty'
  refuted = count \case Refuted {} -> True; _ -> False
  unknown = count \case Unknown _ -> True; _ -> False
  defects = count \case Defect _ -> True; _ -> False
  evaluated = count \case Decided {} -> True; _ -> False
  evalFailed = count \case Decided o _ _ -> o `elem` [OFails, OError]; _ -> False
  count p = length (filter (p . (.rowResult)) rows)
  quote t = "`" <> t <> "`"

reportJson :: Text -> [Row] -> Int -> [Text] -> Maybe SolverReport -> Aeson.Value
reportJson file rows refusedCount crossNames solvers =
  Aeson.object
    [ "file" Aeson..= file
    , "ok" Aeson..= (exitFor rows == ExitSuccess)
    , "assertions" Aeson..= map rowJson rows
    , "refusedAssertionsSkipped" Aeson..= refusedCount
    , "unfoldedFromImports" Aeson..= crossNames
    , "solvers" Aeson..= maybe [] solverJson solvers
    , "summary" Aeson..= Aeson.object
        [ Key.fromText w Aeson..= length [ () | r <- rows, Text.toLower (verdictWord r.rowResult) == w ]
        | w <- ["proved", "vacuous", "refuted", "unknown", "defect", "holds", "fails", "error", "refused"] ]
    ]
 where
  rowJson r =
    Aeson.object $
      [ "range" Aeson..= fmap prettySrcRange r.rowRange
      , "line" Aeson..= fmap (\rg -> rg.start.line) r.rowRange
      , "assertion" Aeson..= r.rowText
      , "verdict" Aeson..= Text.toLower (verdictWord r.rowResult)
      ]
      <> verdictFields r.rowResult
      <> maybe [] askedFields r.rowAsked
  verdictFields = \case
    Proved p ->
      [ "samplePointsChecked" Aeson..= p.pfPoints ]
      <> [ "detail" Aeson..= Text.intercalate "; " ns | let ns = proofCheckNotes p, not (null ns) ]
    Refuted cex _ said ->
      [ "counterexample" Aeson..= Aeson.object [ Key.fromText (quoteName n) Aeson..= v | (n, v) <- cex ]
      , "detail" Aeson..= said ]
    Unknown why -> [ "detail" Aeson..= why ]
    Defect why -> [ "detail" Aeson..= why ]
    Decided _ _ what -> [ "detail" Aeson..= what ]
  askedFields a =
    [ "answeredBy" Aeson..= fmap fst a.askedBy
    , "noAnswerFrom" Aeson..= [ Aeson.object [ "solver" Aeson..= n, "reason" Aeson..= why ] | (n, why) <- a.askedNoAnswer ]
    ]
  solverJson s =
    [ Aeson.object [ "version" Aeson..= s.srFirst, "role" Aeson..= ("first" :: Text) ] ]
    <> case s.srSecond of
         Just (Right v) -> [ Aeson.object [ "version" Aeson..= v, "role" Aeson..= ("second" :: Text), "asked" Aeson..= s.srReached ] ]
         _ -> []

-- | A counterexample, each name as the author would write it: in backticks
-- unless it is one word.
showBinding :: [(Text, Text)] -> Text
showBinding xs = Text.intercalate ", " [ quoteName n <> " = " <> v | (n, v) <- xs ]

quoteName :: Text -> Text
quoteName n
  | not (Text.null n) && Text.all (\c -> isAlphaNum c || c == '_' || c == '\'') n = n
  | otherwise = "`" <> n <> "`"

tshow :: Show a => a -> Text
tshow = Text.pack . show
