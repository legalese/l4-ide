-- | @l4 list-exports FILE...@ — list the @\@export@ functions of each file's
-- own module, with the value of each one that takes no input.
--
-- The reader is a script over a directory of contracts, so the output is one
-- JSON object a line, one line a file, in the order the files were given:
--
-- > {"schema":1,"file":"a.l4","ok":true,"diagnostics":[],"exports":[ ... ]}
--
-- A file that does not check has @"ok":false@, its diagnostics and no
-- exports, and the exit status is 1. Each export is
--
-- > {"name":..,"description":..,"default":..,"returns":..,"params":[..],"status":..}
--
-- and, by @"status"@: @success@ adds @"value"@, which is what
-- @l4 batch FILE -i rows.json -e NAME@ prints under @"result"@ with @[{}]@ as
-- its rows; @needs input@ has parameters and no value; @error@, @refused@ and
-- @undetermined@ say why there is none; @not exportable@ is an export the
-- export check refuses (an input or a result with no JSON form), which @l4 batch@
-- refuses to run too. A @reason@ is text in both of its uses.
--
-- The exit status is 0 if every file was read and checks and no export came to
-- @error@ or @undetermined@, the two that fail @l4 batch@; a @refused@ or
-- @needs input@ export leaves it at 0. It is 1 otherwise, and the lines of the
-- other files are still printed.
--
-- Only the file's own @\@export@s are listed: a module it imports has its own.
-- The zero-input ones are evaluated together, in one evaluation of the file
-- with a @#EVAL@ appended for each, under the limits and the clock of
-- @l4 run@ and @l4 batch@ ('evalLimitsParser', 'fixedNowParser'), and in safe
-- mode, as @l4 prove@, @l4 verify@ and @l4 coverage@ evaluate.
--
-- Decided by Claude 2026-12-21, pending Meng's review: a command of its own,
-- named @list-exports@, one line a file, with the exit status above.
-- Rejected: a flag of @l4 batch@, which takes one file and a file of rows, has
-- the rows it is asked for and writes a line a row, where a scan of a corpus
-- wants a line a file and no rows; @l4 exports@, one letter from @l4 export@,
-- which takes a FORMAT, so that a slip of the finger would turn a usage error
-- into a command that runs; and a field of @l4 check --json@, because @l4
-- check@ is the fast path that never evaluates. Given several files it shares
-- a session as @l4 check@ does ('overSeveralFiles').
module L4.Cli.ListExports
  ( ListExportsOptions (..)
  , listExportsOptionsParser
  , listExportsCmd
  ) where

import Base.Text (Text)
import qualified Base.Text as Text
import qualified Data.Aeson as Aeson
import qualified Data.Aeson.Encoding as Encoding
import qualified Data.Aeson.Key as Key
import qualified Data.Aeson.KeyMap as KeyMap
import qualified Data.ByteString.Lazy.Char8 as BSL8
import Control.Monad.IO.Class (liftIO)
import Data.List.NonEmpty (NonEmpty)
import qualified Data.List.NonEmpty as NonEmpty
import qualified Data.Set as Set
import Data.Maybe (fromMaybe)
import Options.Applicative
import System.Directory (doesPathExist)

import Development.IDE.Graph (Action)
import qualified LSP.Core.Shake as Shake
import qualified LSP.L4.Rules as Rules
import Language.LSP.Protocol.Types
  ( Diagnostic (..)
  , DiagnosticSeverity (..)
  , NormalizedFilePath
  , NormalizedUri
  , fromNormalizedFilePath
  , normalizedFilePathToUri
  , toNormalizedFilePath
  )
import LSP.Core.Types.Diagnostics (FileDiagnostic (..))
import LSP.Core.Types.Location (normalizeFilePath)
import qualified LSP.L4.SharedSession as SharedSession

import L4.Cli.Batch (quoteIdent)
import L4.Cli.Common
import L4.Cli.ProveShared (inSafeMode)
import L4.Cli.Run (limitField)
import L4.DirectiveFilter (filterIdeDirectives)
import L4.EvaluateLazy
  ( EvalConfig (..)
  , EvalDirectiveResult (..)
  , EvalDirectiveValue (..)
  , ReductionOutcome (..)
  , Refusal (..)
  , evalDirectiveResultToJsonWithFields
  , failedIfCut
  , prettyEvalException
  , undeterminedJson
  )
import L4.Export
  ( ExportError
  , ExportedFunction (..)
  , ExportedParam (..)
  , enrichParamTypes
  , enrichReturnTypes
  , getExportedFunctions
  , prettyExportError
  , refusalsOf
  )
import L4.Print (ConstructorFieldNames, extractConstructorFieldNames, prettyLayout, prettyTypeForDisplay, restoreMixfixPatterns)

----------------------------------------------------------------------------
-- Options
----------------------------------------------------------------------------

data ListExportsOptions = ListExportsOptions
  { leFiles    :: NonEmpty FilePath
  , leFixedNow :: FixedNowOpt
  , leLimits   :: EvalLimits
  }

listExportsOptionsParser :: Parser ListExportsOptions
listExportsOptionsParser = ListExportsOptions
  <$> filesParser "Path to the .l4 file whose @export functions to list. Give several to list them in one run, one line each, which checks a module that several of them import once"
  <*> fixedNowParser
  <*> evalLimitsParser

----------------------------------------------------------------------------
-- Entry point
----------------------------------------------------------------------------

listExportsCmd :: ListExportsOptions -> IO ()
listExportsCmd opts = do
  -- Evaluated in safe mode, as @l4 prove@, @l4 verify@ and @l4 coverage@ do:
  -- no @FETCH@ or @POST@ request is made.
  evalConfig <- withEvalLimits opts.leLimits . inSafeMode . (\ c -> c { readWholeAnswer = True }) =<< makeEvalConfig opts.leFixedNow
  -- The paths of the files given, which no copy of a file may be named as
  -- ('copyPaths').
  let given = Set.fromList [ fromNormalizedFilePath (normalizeFilePath f) | f <- NonEmpty.toList opts.leFiles ]
  -- One run stop for all the files, as for @l4 run@: a time or memory limit
  -- stops the command, says so on the error output and fails; an export the
  -- run had not reached is reported on its line as not evaluated.
  guardRunStop "l4 list-exports" evalConfig $
    overSeveralFiles "l4 list-exports" True evalConfig opts.leFiles (lookAtFile given) reportFile \ file why ->
      putLine file False [why] []

-- | What the pipeline made of one file.
data Looked = Looked
  { lookedCheck   :: Maybe Rules.TypeCheckResult
    -- ^ the file's check, if it can be evaluated ('Rules.useEvaluableTypeCheck')
  , lookedRefused :: [ExportError]
    -- ^ what the export check refuses
  , lookedEval    :: Evaluation
  }

-- | The evaluation of the exports of a file that take no input.
data Evaluation
  = NothingToEvaluate
  | Evaluated [Either Text (EvalDirectiveResult, Rules.TypeCheckResult)]
    -- ^ one for each export that is evaluated, in the order the file writes
    -- them: its result and the check of the copy it was evaluated in, which
    -- names the fields of the constructors the value is written with, or the
    -- first diagnostic of the copy if the copy did not check

-- | The exports of the file's own module, with the types the checker worked
-- out filled in.
exportsOf :: Rules.TypeCheckResult -> [ExportedFunction]
exportsOf tc = enrichParamTypes tc.entityInfo (enrichReturnTypes tc.entityInfo (getExportedFunctions tc.module'))

-- | Does the export need no input, and have a result that has a JSON form?
-- Those are the ones that are evaluated.
isEvaluated :: [ExportError] -> ExportedFunction -> Bool
isEvaluated refused ex = null ex.exportParams && null (refusalsOf refused ex)

-- | What the command asks of the pipeline about one file: the check (so that it
-- can be evaluated), what the export check refuses, as @l4 batch@ asks, and the
-- evaluation of the exports that take no input.
--
-- The evaluation is of a copy of the file, in the session of the file, so that
-- the modules it imports are checked and evaluated once for all the files that
-- import them. The copy holds every export's @#EVAL@, and is evaluated once. A
-- copy of the whole may not check where one of its exports alone would: a name
-- that the file's own definition and an import's both give is ambiguous only
-- where it is used, and every @#EVAL@ uses its name. So when it does not check,
-- each export is evaluated in a copy of its own, as @l4 batch@ evaluates each,
-- and the export that does not check says why.
lookAtFile :: Set.Set FilePath -> NormalizedFilePath -> Action Looked
lookAtFile given nfp = do
  let uri = normalizedFilePathToUri nfp
  _ <- Shake.addVirtualFileFromFS nfp
  refused <- fromMaybe [] <$> Shake.use Rules.ExportCheck uri
  mTc <- Rules.useEvaluableTypeCheck uri
  evaluation <- case mTc of
    Nothing -> pure NothingToEvaluate
    Just tc -> case [ ex.exportName | ex <- exportsOf tc, isEvaluated refused ex ] of
      [] -> pure NothingToEvaluate
      names -> do
        paths <- liftIO (copyPaths given (fromNormalizedFilePath nfp) (1 + length names))
        whole <- evaluateCopy (head' paths) tc names
        case (whole, names) of
          (Right answered, _) -> pure (Evaluated (map Right answered))
          (Left why, [_]) -> pure (Evaluated [Left why])
          (Left _, _) -> Evaluated <$> sequence
            [ either Left (Right . head') <$> evaluateCopy path tc [name]
            | (path, name) <- zip (drop 1 paths) names
            ]
  pure Looked { lookedCheck = mTc, lookedRefused = refused, lookedEval = evaluation }
  where
    head' = \ case
      x : _ -> x
      [] -> error "l4 list-exports: no path for a copy"

-- | Paths for the copies of a file that are evaluated, @FILE.exports.l4@ and,
-- if that is taken, @FILE.exports.1.l4@ and so on: @n@ of them, none of them a
-- file that was given or a path that exists. A copy is a virtual file, which a
-- session reads before the disk, so a copy named as a real file would stand in
-- for it.
copyPaths :: Set.Set FilePath -> FilePath -> Int -> IO [FilePath]
copyPaths given file = go (0 :: Int)
  where
    go _ 0 = pure []
    go k left = do
      let path = file <> ".exports" <> (if k == 0 then "" else "." <> show k) <> ".l4"
      taken <- if path `Set.member` given then pure True else doesPathExist path
      if taken then go (k + 1) left else (path :) <$> go (k + 1) (left - 1 :: Int)

-- | Evaluate a copy of the module that has the given exports' @#EVAL@s: the
-- result of each, with the check of the copy, or the first diagnostic of the
-- copy if it did not check or did not give a result for each.
evaluateCopy :: FilePath -> Rules.TypeCheckResult -> [Text] -> Action (Either Text [(EvalDirectiveResult, Rules.TypeCheckResult)])
evaluateCopy path tc names = do
  let copy    = toNormalizedFilePath path
      copyUri = normalizedFilePathToUri copy
  _ <- Shake.addVirtualFile copy (evaluationProgram tc names)
  results <- Shake.use Rules.EvaluateLazy copyUri
  checked <- Shake.use Rules.SuccessfulTypeCheck copyUri
  case (results, checked) of
    (Just rs, Just c) | length rs >= length names ->
      pure (Right [ (r, c) | r <- drop (length rs - length names) rs ])
    _ -> Left <$> firstDiagnostic copyUri

-- | What the checker said first about a module, an error before anything else.
firstDiagnostic :: NormalizedUri -> Action Text
firstDiagnostic uri = do
  byModule <- SharedSession.diagnosticsAsAlone uri
  let own    = [ d.fdLspDiagnostic | (u, ds) <- byModule, u == uri, d <- ds ]
      errors = [ d | d <- own, d._severity == Just DiagnosticSeverity_Error ]
  pure $ case errors <> own of
    d : _ -> Text.strip d._message
    []    -> "the copy of the file that is evaluated for this command gave no result for this export, and no diagnostic"

-- | The file as @l4 batch@ prints it, less its @#EVAL@, @#ASSERT@ and the like
-- ('filterIdeDirectives'), so that a directive of the file's own neither costs
-- time here nor stops the run before the exports are reached, with one @#EVAL@
-- appended for each export. The results to read are the last ones, as @l4
-- batch@ reads the last result as the row's: the file's @#TRACE@ and
-- @#CONTRACT@ are kept and come first.
evaluationProgram :: Rules.TypeCheckResult -> [Text] -> Text
evaluationProgram tc names = Text.unlines $
  [ prettyLayout (filterIdeDirectives (restoreMixfixPatterns tc.mixfixRegistry tc.module'))
  , ""
  , "-- ========== GENERATED =========="
  , ""
  ] <> [ "#EVAL " <> quoteIdent name | name <- names ]

-- | Print the line of one file, and say whether the file leaves the exit
-- status at 0: it checked and no export of it is an @error@ or
-- @undetermined@, which are the two that fail @l4 batch@ (a refusal does not).
reportFile :: FilePath -> FileRun Looked -> IO Bool
reportFile file (errs, diags, looked) = case looked.lookedCheck of
  Just tc | not (hasBlockingError diags) -> do
    let refused = looked.lookedRefused
        exports = exportsOf tc
        answers = case looked.lookedEval of
          NothingToEvaluate -> []
          Evaluated outcomes ->
            [ either (\why -> Answer "error" [("error", val why)] True)
                     (\ (r, c) -> answerOf (extractConstructorFieldNames c.entityInfo) r)
                     outcome
            | outcome <- outcomes
            ]
        entries = walk exports answers
        walk [] _ = []
        walk (ex : rest) as
          | not (null (refusalsOf refused ex)) =
              (ex, notExportable (concatMap prettyExportError (refusalsOf refused ex))) : walk rest as
          | not (null ex.exportParams) = (ex, needsInput) : walk rest as
          | (a : more) <- as = (ex, a) : walk rest more
          | otherwise = (ex, notEvaluated) : walk rest []
    putLine file True errs (map (uncurry entry) entries)
    pure (not (any ((.failsRun) . snd) entries))
  _ -> do
    putLine file False errs []
    pure False

----------------------------------------------------------------------------
-- What an export came to
----------------------------------------------------------------------------

-- | What one export came to: its @"status"@, the keys that go with it, and
-- whether it fails the command.
data Answer = Answer
  { status  :: Text
  , extra   :: [(Key.Key, Encoding.Encoding)]
  , failsRun :: Bool
  }

needsInput :: Answer
needsInput = Answer "needs input" [] False

notExportable :: [Text] -> Answer
notExportable why = Answer "not exportable" [("reason", val (Text.intercalate "\n" why))] False

-- | The answer for an export that was due one and has none to read. It is for
-- two cases that the evaluation does not give today and the types allow: the
-- result of an @#EVAL@ that is an assertion's, and a walk through the exports
-- that has run out of answers ('evaluateCopy' hands on one answer for each
-- export it was asked for, or a diagnostic). It is here so that either is an
-- @error@ on that export, which fails the run, and is never a value made up.
notEvaluated :: Answer
notEvaluated = Answer "error" [("error", val ("the evaluation of the file gave no result for this export" :: Text))] True

-- | The answer a @#EVAL@ gave, in the words of the statuses of @l4 batch@: its
-- value is what @l4 batch@ prints under @"result"@ ('evalDirectiveResultToJsonWithFields').
answerOf :: ConstructorFieldNames -> EvalDirectiveResult -> Answer
answerOf fields r0 = case r.result of
  Reduction (Reduced _) ->
    let written = case evalDirectiveResultToJsonWithFields fields r of
          Aeson.Object o -> o
          _ -> mempty
        notes = [ ("notes", val n) | Just n <- [KeyMap.lookup "notes" written] ]
    in Answer "success"
         ([ ("value", val (fromMaybe Aeson.Null (KeyMap.lookup "result" written))) ] <> notes)
         False
  Reduction (ReducedRefused ref) ->
    Answer "refused" [ ("reason", val ref.message) ] False
  Reduction (ReducedErrored exc) ->
    Answer "error"
      ([ ("error", val (Text.intercalate "\n" (prettyEvalException exc))) ]
        <> [ (k, val v) | (k, v) <- limitField exc ])
      True
  -- what it waits on, as every JSON surface of L4 says it
  Reduction o@(ReducedUndetermined _) ->
    Answer "undetermined"
      [ ("undetermined", val (fromMaybe Aeson.Null (undeterminedJson (Reduction o)))) ]
      True
  Assertion _ -> notEvaluated
  where
    -- an answer cut short at a limit is an error on that export, not a
    -- value with a null where the rest of a list should be
    -- and so is an answer that holds a fact nobody supplied: undetermined,
    -- not a value with the text @<assumed:late>@ in it (legalese/l4-ide#1605)
    r = waitsOnUnknown (failedIfCut r0)

----------------------------------------------------------------------------
-- The line of one file
----------------------------------------------------------------------------

-- | The line of one file. The keys are in the order a reader meets them, which
-- is why this is built as an encoding and not as a 'Aeson.Value', whose keys
-- are sorted.
putLine :: FilePath -> Bool -> [Text] -> [Encoding.Encoding] -> IO ()
putLine file ok errs exports =
  BSL8.putStrLn $ Encoding.encodingToLazyByteString $ object
    [ ("schema", val (1 :: Int))
    , ("file", val file)
    , ("ok", val ok)
    , ("diagnostics", val errs)
    , ("exports", Encoding.list id exports)
    ]

entry :: ExportedFunction -> Answer -> Encoding.Encoding
entry ex ans = object $
  [ ("name", val ex.exportName)
  , ("description", val ex.exportDescription)
  , ("default", val ex.exportIsDefault)
  , ("returns", typeOrNull ex.exportReturnType)
  , ("params", Encoding.list param ex.exportParams)
  , ("status", val ans.status)
  ] <> ans.extra
  where
    param p = object $
      [ ("name", val p.paramName)
      , ("type", typeOrNull p.paramType)
      , ("description", val (fromMaybe "" p.paramDescription))
      ]
    typeOrNull = maybe Encoding.null_ (val . prettyTypeForDisplay)

object :: [(Key.Key, Encoding.Encoding)] -> Encoding.Encoding
object = Encoding.pairs . foldMap (uncurry Encoding.pair)

val :: Aeson.ToJSON a => a -> Encoding.Encoding
val = Aeson.toEncoding
