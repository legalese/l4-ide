{-# LANGUAGE ViewPatterns #-}
module Main (main) where

import Base
import Control.Monad.Trans.Maybe
import Data.Char (isAlphaNum)
import qualified Data.Aeson as Aeson
import qualified Data.Aeson.Encode.Pretty as AP
import qualified Data.ByteString.Lazy.Char8 as BL
import qualified Data.Text.Encoding as TE
import qualified Data.List as List
import qualified L4.Annotation as JL4
import qualified L4.EvaluateLazy as JL4Lazy
import L4.TracePolicy (lspDefaultPolicy)
import L4.EvaluateLazy.GraphVizOptions (defaultGraphVizOptions)
import L4.Export (ExportedFunction (..))
import qualified L4.Export as Export
import qualified L4.Export.Document as Doc
import qualified L4.Export.Render as Render
import qualified L4.Export.Shape as Shape
import qualified L4.JsonSchema as JsonSchema
import qualified L4.Nlg as Nlg
import L4.DirectiveFilter (filterIdeDirectives)
import qualified L4.Ontology as Ontology
import L4.Parser (PError (..), execProgramParser, execProgramParserUnmemoised)
import qualified L4.Parser.SrcSpan as JL4
import L4.Print (prettyLayout)
import L4.Syntax
import qualified L4.TypeCheck as JL4

import qualified Paths_jl4
import qualified Paths_jl4_core

import qualified Base.Text as Text
import qualified LSP.Core.Shake as Shake
import LSP.Core.Types.Diagnostics (FileDiagnostic (..))
import LSP.L4.Oneshot (oneshotL4ActionAndDiagnostics, oneshotL4ActionAndErrors)
import qualified LSP.L4.Rules as Rules
import Language.LSP.Protocol.Types
import Optics (gplate, toListOf)
import System.Environment (lookupEnv, setEnv)
import System.FilePath
import System.FilePath.Glob
import System.IO.Silently
import Test.Hspec
import Test.Hspec.Golden
import Text.Read (readMaybe)
import qualified Regex.Text as RE
import qualified Data.CharSet as CharSet
import qualified System.OsPath as OsPath
import LSP.L4.Rules

import qualified Hover
import qualified KeywordList
import qualified SemanticTokens

main :: IO ()
main = do
  dataDir <- Paths_jl4.getDataDir
  dataDirCore <- Paths_jl4_core.getDataDir
  -- Make the golden suite self-sufficient under a bare `cabal test`: point
  -- library resolution at the bundled core libraries unless the caller has
  -- already chosen a store. Without this, examples that IMPORT a library (e.g.
  -- actus-library-test) fail locally because embedded transitive resolution is
  -- incomplete. CI already exports JL4_LIBRARY_PATH, so this only restores
  -- local/CI parity; an explicit setting is respected.
  mLibEnv <- lookupEnv "JL4_LIBRARY_PATH"
  case mLibEnv of
    Just _  -> pure ()
    Nothing -> setEnv "JL4_LIBRARY_PATH" (dataDirCore </> "libraries")
  envFixed <- JL4Lazy.readFixedNowEnv
  let fallbackNow =
        fromMaybe (error "Internal: invalid fallback timestamp for JL4 tests")
                  (JL4Lazy.parseFixedNow "2025-01-31T15:45:30Z")
  let chosenNow = maybe (Just fallbackNow) Just envFixed
  let tracePolicy = lspDefaultPolicy defaultGraphVizOptions
  evalConfig <- JL4Lazy.resolveEvalConfig chosenNow tracePolicy
  let examplesRoot = dataDir </> "examples"
  okFiles <- sort <$> globDir1 (compile "ok/**/*.l4") examplesRoot
  librariesFiles <- sort <$> globDir1 (compile "*.l4") (dataDirCore </> "libraries")
  legalFiles <- sort <$> globDir1 (compile "legal/**/*.l4") examplesRoot
  tcFailsFiles <- sort <$> globDir1 (compile "not-ok/tc/**/*.l4") examplesRoot
  nlgFailsFiles <- sort <$> globDir1 (compile "not-ok/nlg/**/*.l4") examplesRoot
  semanticTokenFiles <- sort <$> globDir1 (compile "lsp/semantic-tokens/**/*.l4") examplesRoot
  hoverFiles <- sort <$> globDir1 (compile "lsp/hover/**/*.l4") examplesRoot
  ontologyFiles <- sort <$> globDir1 (compile "ontology/*.l4") examplesRoot
  hspec do
    describe "corpus sanity (every glob matched something)" $ do
      let corpusNonEmpty nm xs = it (nm <> " corpus is non-empty") $ xs `shouldSatisfy` (not . null)
      corpusNonEmpty "ok"              okFiles
      corpusNonEmpty "libraries"       librariesFiles
      corpusNonEmpty "legal"           legalFiles
      corpusNonEmpty "tc-fails"        tcFailsFiles
      corpusNonEmpty "nlg-fails"       nlgFailsFiles
      corpusNonEmpty "semantic-tokens" semanticTokenFiles
      corpusNonEmpty "hover"           hoverFiles
      corpusNonEmpty "ontology"        ontologyFiles
    describe "ok files" $ tests evalConfig (True, True) (okFiles <> legalFiles <> librariesFiles) examplesRoot
    -- The legal examples are what a reader of a rendered document sees. A change
    -- to the wording shows here as a diff, line by line, across all of them.
    describe "rendered documents" $
      forM_ legalFiles $ \inputFile ->
        it (makeRelative examplesRoot inputFile) $
          jl4RenderGolden evalConfig (takeDirectory inputFile </> "tests") inputFile
    -- Invariant: exactprint is the identity on the source for every parseable
    -- corpus file. This is the single guard against the whole class of
    -- format-mangling bugs (mixfix/event reordering, dropped TIMEZONE/DECIDE
    -- tokens, duplicated UNLESS, re-escaped unicode). Unlike the per-file
    -- ".ep.golden" test — which blesses whatever exactprint currently emits, so
    -- it silently records mangled output — this compares against the verbatim
    -- source and so cannot bless a regression.
    describe "exactprint identity (source round-trips l4 format)" $
      forM_ (okFiles <> legalFiles <> librariesFiles) $ \inputFile ->
        it (makeRelative examplesRoot inputFile) $
          jl4ExactPrintIdentity evalConfig inputFile
    -- Invariant: the *other* printer round-trips too. `l4 batch` (and the REPL)
    -- reconstruct a module by running the typechecked AST through
    -- 'filterIdeDirectives' and 'prettyLayout', then re-parsing the result; if
    -- that text does not parse, the command fails before it evaluates anything
    -- (smucclaw/l4-ide#932). Unlike exactprint this path has no golden at all,
    -- so it is asserted as a property over the whole corpus rather than on a
    -- fixture: exactly the files the "ok files" block typechecks. The files in
    -- 'readBackPending' are known not to read back yet, and are listed by name.
    describe "prettyLayout round-trip (filter -> print -> parse; #932)" $ do
      -- An entry for a file that is not in the corpus is never consulted, so it
      -- would never be reported either.
      it "has an entry in readBackPending only for a file of the corpus" $
        [ file
        | (file, _) <- readBackPending
        , file `notElem` map (corpusKey examplesRoot) (okFiles <> legalFiles <> librariesFiles)
        ] `shouldBe` []
      -- The entries are written with /, and a path made on Windows has \ in it.
      -- The roots are the harness's own, which are absolute on the host: a path
      -- that starts with / and has no drive letter is relative on Windows, so
      -- "/x/examples" would test another platform's paths there.
      it "names a file of the corpus with / whichever separators its path has" $ do
        let exampleFile = examplesRoot </> "ok" </> "mixfix-basic.l4"
            libraryFile = dataDirCore </> "libraries" </> "time.l4"
            backslashes = map \ c -> if c == '/' then '\\' else c
        corpusKey examplesRoot exampleFile `shouldBe` "ok/mixfix-basic.l4"
        corpusKey examplesRoot (backslashes exampleFile) `shouldBe` "ok/mixfix-basic.l4"
        corpusKey (backslashes examplesRoot) exampleFile `shouldBe` "ok/mixfix-basic.l4"
        corpusKey examplesRoot libraryFile `shouldBe` "jl4-core/libraries/time.l4"
        corpusKey examplesRoot (backslashes libraryFile) `shouldBe` "jl4-core/libraries/time.l4"
        corpusKey "examples" "examples\\legal\\library-card.l4" `shouldBe` "legal/library-card.l4"
      -- The leaked-name check builds what it forbids with the printer, so a seed
      -- that needs backticks is named too.
      it "names a leaked inference variable, with the backticks its seed needs" $ do
        let rendered seed = prettyLayout (InfVar JL4.emptyAnno (NormalName seed) 2 :: Type' Resolved)
        leakedRenderings [rendered "the thing"] "GIVEN x IS A `the thing`2" `shouldBe` ["`the thing`2"]
        leakedRenderings [rendered "1st"] "DECIDE f IS `1st`2" `shouldBe` ["`1st`2"]
        leakedRenderings [rendered "x"] "DECIDE f IS x2" `shouldBe` ["x2"]
        -- not as a whole word: an identifier that ends in the same characters, or goes on
        leakedRenderings [rendered "x"] "DECIDE s2 IS x22 PLUS x2x" `shouldBe` []
      forM_ (okFiles <> legalFiles <> librariesFiles) $ \inputFile ->
        it (makeRelative examplesRoot inputFile) $
          case lookup (corpusKey examplesRoot inputFile) readBackPending of
            Nothing -> jl4PrettyLayoutRoundTrip evalConfig inputFile
            Just name ->
              stillFails name (lookup (corpusKey examplesRoot inputFile) ambiguousBesidePending)
                (jl4PrettyLayoutReadBack evalConfig inputFile)
    -- Invariant: the parser's memo of bracketed groups changes nothing
    -- (MATRYOSHKA, smucclaw/l4-ide#1017). 'L4.Parser.memoGroup' replays a
    -- group's first parse wherever the group is reached again, which is exact
    -- only while the invariants documented there hold. If one breaks, the memo
    -- replays a wrong syntax tree or a wrong error SILENTLY: the file still
    -- parses, or still fails, and nothing else need move. So every file the
    -- blocks in this suite read, those that fail to parse included, is parsed
    -- with the memo on and off, and the two answers must be equal to the
    -- token. jl4-core-test's NestedParenParserSpec does the same on deeper
    -- and broken nests, which the corpus has few of.
    describe "parser memo changes nothing (memo on = memo off; #1017)" $
      forM_ (okFiles <> legalFiles <> librariesFiles <> tcFailsFiles <> nlgFailsFiles <> semanticTokenFiles <> hoverFiles) $ \inputFile ->
        it (makeRelative examplesRoot inputFile) $
          jl4ParserMemoChangesNothing inputFile
    describe "tc fails" $ tests evalConfig (False, True) tcFailsFiles examplesRoot
    describe "nlg fails" $ tests evalConfig (True, False) nlgFailsFiles examplesRoot
    describe "lsp" $ SemanticTokens.semanticTokenTests evalConfig semanticTokenFiles examplesRoot
    describe "lsp hover" $ Hover.hoverTests evalConfig hoverFiles examplesRoot
    -- What the Ontology view of VS Code and the web editor draws: a change to
    -- the types or actors it finds shows here as a diff.
    describe "ontology" $
      forM_ ontologyFiles $ \inputFile ->
        it (makeRelative examplesRoot inputFile) $
          jl4OntologyGolden evalConfig (takeDirectory inputFile </> "tests") inputFile
    KeywordList.keywordListTests dataDir
  where
    tests evalConfig (tcOk, nlgOk) files root =
      forM_ files $ \inputFile -> do
        let testCase = makeRelative root inputFile
        let goldenDir = takeDirectory inputFile </> "tests"
        describe testCase $ do
          it "parses and checks" $
            l4Golden evalConfig tcOk goldenDir inputFile
          it "exactprints" $
            jl4ExactPrintGolden evalConfig goldenDir inputFile
          it "natural language annotations" $
            jl4NlgAnnotationsGolden evalConfig nlgOk goldenDir inputFile
          it "json schema" $
            jl4JsonSchemaGolden evalConfig goldenDir inputFile

l4Golden :: JL4Lazy.EvalConfig -> Bool -> String -> String -> IO (Golden String)
l4Golden evalConfig isOk dir inputFile = do
  (output, _) <- capture (checkFile evalConfig isOk inputFile)
  scrubLibPath <- mkLibraryPathScrubber
  let normalize = scrubLibPath . normalizeWhitespaceString . stripAnsiCodesString
  pure
    Golden
      { output = normalize output
      , encodePretty = show
      , writeToFile = writeFile
      , readFromFile = fmap normalize . readFile
      , goldenFile = dir </> (takeFileName inputFile -<.> "golden")
      , actualFile = Just (dir </> (takeFileName inputFile -<.> "actual"))
      , failFirstTime = True
      }

-- | Build a scrubber that replaces the (absolute, machine-specific)
-- @JL4_LIBRARY_PATH@ prefix with a stable @$JL4_LIBRARY_PATH@ token, so goldens
-- that capture import-resolution logs like @Found on filesystem: <abspath>@ are
-- portable across machines and CI. In jl4-test @JL4_LIBRARY_PATH@ is always set
-- (see 'main'), so a library import is always resolved from the filesystem at
-- that path; the only environment-dependent part of the log is the prefix.
-- No-op when the variable is unset or empty, or is a drive or the root, which
-- would replace every separator in the output. A separator at the end of the
-- value is not part of the prefix, since the log joins the file name to the
-- directory with one.
--
-- A golden that captures an import resolved from somewhere else (a corpus file
-- importing its neighbour, say) would need its own prefix scrubbed as well.
mkLibraryPathScrubber :: IO (String -> String)
mkLibraryPathScrubber = do
  mp <- lookupEnv "JL4_LIBRARY_PATH"
  pure $ case mp of
    Just (dropTrailingPathSeparator -> p) | not (null p), not (isDrive p) ->
      Text.unpack . Text.replace (Text.pack p) "$JL4_LIBRARY_PATH" . Text.pack
    _ -> id

jl4ExactPrintGolden :: JL4Lazy.EvalConfig -> String -> String -> IO (Golden Text)
jl4ExactPrintGolden evalConfig dir inputFile = do
  (errs, moutput) <- oneshotL4ActionAndErrors evalConfig inputFile \nfp -> do
    let uri = normalizedFilePathToUri nfp
    _ <- Shake.addVirtualFileFromFS nfp
    Shake.use Rules.ExactPrint uri

  -- NOTE: we sort the output, because the traces are concurrent and might not be in order
  -- Strip ANSI codes and normalize whitespace for cross-platform consistency
  let output = normalizeWhitespace $ stripAnsiCodes $ fromMaybe (sanitizeFilePaths $ mconcat errs) moutput

  pure
    Golden
      { output
      , encodePretty = Text.unpack
      , writeToFile = Text.writeFile
      , readFromFile = fmap (normalizeWhitespace . stripAnsiCodes) . Text.readFile
      , goldenFile = dir </> (takeFileName inputFile -<.> "ep.golden")
      , actualFile = Just (dir </> (takeFileName inputFile -<.> "ep.actual"))
      , failFirstTime = True
      }

-- | Assert @exactprint (parse f) == f@: the exact-printer reproduces the source
-- byte-for-byte. Runs the same 'Rules.ExactPrint' rule that @l4 format@ uses and
-- compares to the verbatim file contents (no whitespace normalisation — that is
-- the whole point). On mismatch we report the first differing line so failures
-- stay legible instead of dumping the whole file.
jl4ExactPrintIdentity :: JL4Lazy.EvalConfig -> FilePath -> IO ()
jl4ExactPrintIdentity evalConfig inputFile = do
  (errs, moutput) <- oneshotL4ActionAndErrors evalConfig inputFile \nfp -> do
    let uri = normalizedFilePathToUri nfp
    _ <- Shake.addVirtualFileFromFS nfp
    Shake.use Rules.ExactPrint uri
  src <- Text.readFile inputFile
  case moutput of
    Nothing ->
      expectationFailure $
        "exactprint produced no output for " <> inputFile <> ":\n"
          <> Text.unpack (Text.unlines errs)
    Just out
      | out == src -> pure ()
      | otherwise ->
          expectationFailure $
            "exactprint is not the identity for " <> inputFile
              <> firstDiff (Text.lines src) (Text.lines out)
  where
    firstDiff ss os =
      let n      = max (length ss) (length os)
          pad xs = xs <> replicate (n - length xs) ""
          diffs  = [ (i, s, o)
                   | (i, s, o) <- zip3 [1 :: Int ..] (pad ss) (pad os)
                   , s /= o ]
      in case diffs of
        [] -> " (line contents match; differ only in trailing newline / length: "
                <> show (length ss) <> " vs " <> show (length os) <> " lines)"
        ((i, s, o) : _) ->
          "\n  first difference at line " <> show i
            <> "\n  source:    " <> show s
            <> "\n  exactprint:" <> show o

-- | The files of the corpus whose printed text does not read back yet, each
-- with the canonical name of the mixfix function it calls. The checker resolves
-- such a call to the function's canonical name (@_ plus _@), the printer writes
-- that name, and nothing defines it, so the printed module fails with "I could
-- not find a definition for the identifier". A later change that prints a mixfix
-- call as it was written takes the files off this list, and 'stillFails' makes
-- it do so.
--
-- An entry holds every canonical mixfix error of its file, and not only the one
-- it names: @ok/infix-under-connective@ is listed for @_ exceeds by at least _@
-- and holds @_ SCALEDBY _@ and @_ lies from _ up to _@ with it. A fault that the
-- checker can report only against a function's own signature, an argument count
-- or two arguments in the wrong order, cannot show while the function's name is
-- unresolved.
readBackPending :: [(FilePath, Text)]
readBackPending =
  [ ("ok/infix-under-connective.l4", "_ exceeds by at least _")
  , ("ok/ladder-helper-calls.l4", "_ is in good standing")
  , ("ok/mixfix-basic.l4", "_ plus _")
  , ("ok/mixfix-cross-module-postfix-def.l4", "_ is even")
  , ("ok/mixfix-cross-module-ternary-def.l4", "_ added to _ should equal _")
  , ("ok/mixfix-input-after-a-line-break.l4", "_ years after _")
  , ("ok/mixfix-inputs-in-a-row.l4", "_ lies within _ _")
  , ("ok/mixfix-inputs-on-later-lines.l4", "_ limited by _ _ _")
  , ("ok/mixfix-later-word-as-a-nearer-name.l4", "whole months from _ counted _")
  , ("ok/mixfix-multiline.l4", "_ squared")
  , ("ok/mixfix-over.l4", "_ over _")
  , ("ok/mixfix-rule-ending-in-a-word.l4", "_ plus _ days")
  , ("ok/mixfix-with-variables.l4", "_ mixadd _")
  , ("ok/mixfix-words-lined-up.l4", "_ plus _")
  , ("ok/nested-where-local-postfix.l4", "_ squared")
  , ("ok/nested-where-shadowed-infix.l4", "_ income _")
  , ("ok/nested-where-shadowed-multiword-mixfix.l4", "_ capped at _")
  , ("ok/postfix-with-variables.l4", "_ squared")
  , ("ok/regulative-exactly-advice-reads-back.l4", "_ plus _")
  , ("ok/regulative-exactly-call-keeps-keyword.l4", "_ mixed with blue")
  , ("ok/regulative-reference-mixfix-call.l4", "_ plus _")
  , ("legal/library-card.l4", "_ has overdue books")
  , ("jl4-core/libraries/time.l4", "_ plus hours _")
  ]

-- | For a file of 'readBackPending', a name that is ambiguous in its printed text
-- because the mixfix function it is given to is unresolved. @Blue@ is a
-- constructor and the first word of a rule there, and it is the type that
-- @_ mixed with _@ takes that says which one is meant.
ambiguousBesidePending :: [(FilePath, Text)]
ambiguousBesidePending =
  [ ("ok/regulative-exactly-call-keeps-keyword.l4", "Blue") ]

-- | The name a file of the corpus goes by in 'readBackPending': its path under
-- the examples root, or, for a library, @jl4-core/libraries/@ and its name,
-- written with @/@ on every platform. 'makeRelative' and '</>' write a @\\@ on
-- Windows and the entries are written with @/@, so the paths are read with @/@
-- and the key is written with @/@.
corpusKey :: FilePath -> FilePath -> FilePath
corpusKey examplesRoot inputFile =
  slashes $
    if isRelative rel
      then rel
      else "jl4-core/libraries" </> takeFileName file
  where
    rel = makeRelative (slashes examplesRoot) file
    file = slashes inputFile
    slashes = map \ c -> if c == '\\' then '/' else c

-- | An example for a file that is known not to read back, because it calls the
-- mixfix function with the given canonical name.
--
-- It is pending only for the one failure the entry stands for: the printed
-- module parses and fails to check, every error it has is a canonical mixfix
-- name that nothing defines, and the entry's name is one of them. The one
-- exception is the ambiguity of a name given for the file in
-- 'ambiguousBesidePending', which follows from such an error. Any other
-- failure, a second one beside the mixfix ones included, fails the example, as
-- does a file that now reads back, so that the entry has to be taken off the
-- list and a fault does not hide behind it.
stillFails :: Text -> Maybe Text -> IO (Maybe ReadBackFault) -> IO ()
stillFails name ambiguous check =
  check >>= \ case
    Nothing ->
      expectationFailure "this file now reads back: delete it from readBackPending in jl4/tests/Main.hs"
    Just (NoCheck _ errors)
      | Just names <- traverse unresolvedMixfixName (filter (not . follows) errors)
      , name `elem` names ->
          pendingWith ("calls a mixfix function: the printed module names `" <> Text.unpack name <> "`, which nothing defines")
    Just fault ->
      expectationFailure $
        "this file is in readBackPending as calling `" <> Text.unpack name
          <> "` and failing in no other way, but it fails like this:\n" <> renderReadBackFault fault
  where
    follows (code, message) =
      code == "check/ambiguous-identifier"
        && isJust ambiguous
        && ambiguous == listToMaybe (Text.words (snd (Text.breakOnEnd "multiple definitions for the identifier" message)))

-- | The canonical mixfix name that a checker error says nothing defines, if
-- that is what the error says: @_ plus _@, @_ squared@, @Blue _ tinted@,
-- @myif _ mythen _ myelse _@. An input is a word @_@ of its own.
unresolvedMixfixName :: (Text, Text) -> Maybe Text
unresolvedMixfixName (code, message)
  | code == "check/unknown-identifier"
  , (_, found) <- Text.breakOn "I could not find a definition for the identifier" message
  , not (Text.null found)
  , _ : name : _ <- Text.splitOn "`" found
  , "_" `elem` Text.words name
  = Just name
  | otherwise = Nothing

-- | Assert that the parser answers the same on a file with its memo of
-- bracketed groups on ('execProgramParser', what the tools run) and off: the
-- same syntax tree and warnings when the file parses, and
-- the same errors, message and position, when it does not.
jl4ParserMemoChangesNothing :: FilePath -> IO ()
jl4ParserMemoChangesNothing inputFile = do
  src <- Text.readFile inputFile
  let uri = toNormalizedUri (filePathToUri inputFile)
      memoOn = execProgramParser uri src
      memoOff = execProgramParserUnmemoised uri src
  when (memoOn /= memoOff) $
    expectationFailure $
      "the parser's memo changed its answer on " <> inputFile <> case (memoOn, memoOff) of
        (Left on, Left off) ->
          "\n  memo on:\n" <> errors on <> "\n  memo off:\n" <> errors off
        _ ->
          -- A syntax tree is too big to print whole; show where the two
          -- first differ.
          let shownOn = show memoOn
              shownOff = show memoOff
              differAt = length (takeWhile id (List.zipWith (==) shownOn shownOff))
              excerpt shown = take 400 (drop (max 0 (differAt - 200)) shown)
          in  "\n  first difference at character " <> show differAt <> " of the shown answers"
                <> "\n  memo on:  " <> excerpt shownOn
                <> "\n  memo off: " <> excerpt shownOff
  where
    errors errs = unlines [show e.range <> "\n" <> Text.unpack e.message | e <- toList errs]

-- | Assert @parse (prettyLayout (filterIdeDirectives (typecheck f)))@ succeeds:
-- the AST pretty-printer emits source the layout parser accepts. This is the
-- exact pipeline of @jl4/app/L4/Cli/Batch.hs@ (typecheck, filter, print, write
-- the text to @<file>.batchN.l4@, re-run the front end on it), so a failure here
-- is a failure of @l4 batch@ on that file. It asserts, per file, that the
-- printed text holds no generated name, that it re-parses, and that it
-- re-type-checks.
jl4PrettyLayoutRoundTrip :: JL4Lazy.EvalConfig -> FilePath -> IO ()
jl4PrettyLayoutRoundTrip evalConfig inputFile =
  jl4PrettyLayoutReadBack evalConfig inputFile
    >>= traverse_ (expectationFailure . renderReadBackFault)

-- | Why the text printed from a file does not read back.
data ReadBackFault
  = NoModule [Text]
  -- ^ the file itself did not check; the log of its check
  | LeakedNames [Text]
  -- ^ generated names in the printed text
  | NoParse String Text
  -- ^ the parser's errors, and the printed lines they point at
  | NoCheck [Text] [(Text, Text)]
  -- ^ the log of the check of the printed module, and the code and message of
  -- each error it reported

renderReadBackFault :: ReadBackFault -> String
renderReadBackFault = \ case
  NoModule errs ->
    "typecheck produced no module:\n" <> Text.unpack (Text.unlines errs)
  LeakedNames leaked ->
    "prettyLayout leaked an inference variable (gensym)"
      <> "\n--- leaked ---\n"
      <> unlines [ "  " <> Text.unpack v | v <- leaked ]
  NoParse perrs excerpt ->
    "prettyLayout output did NOT re-parse"
      <> "\n--- parser errors ---\n"
      <> perrs
      <> "\n--- printed (offending lines) ---\n"
      <> Text.unpack excerpt
  NoCheck logs _ ->
    "prettyLayout output re-parsed but did NOT type-check"
      <> "\n--- checker errors ---\n"
      <> Text.unpack (Text.unlines (map sanitizeFilePaths logs))

-- | Print the checked module of a file as @l4 batch@ does and read it back:
-- 'Nothing' when the text holds no generated name, parses and checks.
jl4PrettyLayoutReadBack :: JL4Lazy.EvalConfig -> FilePath -> IO (Maybe ReadBackFault)
jl4PrettyLayoutReadBack evalConfig inputFile = do
  (errs, mtc) <- oneshotL4ActionAndErrors evalConfig inputFile \nfp -> do
    let uri = normalizedFilePathToUri nfp
    _ <- Shake.addVirtualFileFromFS nfp
    Shake.use Rules.SuccessfulTypeCheck uri
  case mtc of
    Nothing -> pure (Just (NoModule errs))
    Just tc -> do
      let printed = prettyLayout (filterIdeDirectives tc.module')
          printUri = toNormalizedUri (Uri "file:///pretty-layout-roundtrip")
      -- Debugging affordance: prettyLayout output for a corpus module runs to
      -- thousands of columns, so the inline excerpt in a failure is rarely
      -- enough to diagnose a layout failure. Point JL4_PRETTY_DUMP_DIR at a
      -- scratch directory to get the whole emitted module written out for
      -- inspection (it is then a plain .l4 file you can run `l4 check` on), as
      -- `<dir>/<path of the file, with / written as %>.pl.l4`.
      mDump <- lookupEnv "JL4_PRETTY_DUMP_DIR"
      for_ mDump $ \d ->
        Text.writeFile (d </> concatMap (\c -> if c == '/' then "%" else [c]) inputFile <> ".pl.l4") printed
      -- Second affordance, for the property this one does NOT assert:
      -- EVALUATION equality. `JL4_EVALDIFF=1` writes the UNFILTERED print (the
      -- directives kept, so `#EVAL`/`#ASSERT` still fire) next to each source
      -- file, at `<file>.evaldiff.l4`. Next to it, and not in a scratch dir,
      -- because a printed module has to resolve the same IMPORTs. Then run both
      -- with the same JL4_FIXED_NOW and compare the `Result:` blocks, and then
      -- delete every `*.evaldiff.l4`: they are inside the corpus globs, and a
      -- later run would try to golden them.
      mEvalDiff <- lookupEnv "JL4_EVALDIFF"
      for_ mEvalDiff $ \_ ->
        Text.writeFile (inputFile <> ".evaldiff.l4") (prettyLayout tc.module')
      -- No gensym may reach the output. Every inference variable in the
      -- type-checked module is rendered by the 'Type'' printer, which we call
      -- to name the forbidden strings precisely rather than pattern-matching on
      -- "looks like an identifier ending in digits" — which would
      -- false-positive on `identity1`, `const1a`, `s24`.
      let leaked = leakedInfVars tc.module' printed
      if not (null leaked)
        then pure (Just (LeakedNames leaked))
        else case execProgramParser printUri printed of
          Left perrs ->
            pure (Just (NoParse (show perrs) (offending printed perrs)))
          -- Parsing is necessary but not sufficient: `l4 batch` re-runs the
          -- whole front end on the printed text, and a printer that drops
          -- brackets can produce source that parses into a DIFFERENT tree.
          -- (`f OF x AND y` re-parses as `f OF (x AND y)`.) So the printed
          -- module must also type-check, from the ORIGINAL file's directory,
          -- exactly as batch places its `<file>.batchN.l4`.
          Right _ -> do
            let virtualPath = inputFile <> ".prettylayout.l4"
            (errs2, diags2, mtc2) <- oneshotL4ActionAndDiagnostics evalConfig virtualPath \_nfp -> do
              let uri2 = normalizedFilePathToUri (toNormalizedFilePath virtualPath)
              _ <- Shake.addVirtualFile (toNormalizedFilePath virtualPath) printed
              Shake.use Rules.SuccessfulTypeCheck uri2
            pure case mtc2 of
              Just tc2 | tc2.success -> Nothing
              _ -> Just (NoCheck errs2 (errorsOf diags2))
  where
    -- The code and message of each error among the diagnostics of a check.
    errorsOf diags =
      [ (code, d._message)
      | fd <- diags
      , let d = fd.fdLspDiagnostic
      , d._severity == Just DiagnosticSeverity_Error
      , let code = case d._code of
              Just (InR c) -> c
              _ -> ""
      ]
    -- Show only the lines the parser complained about (plus one of context);
    -- prettyLayout output for a corpus module is thousands of columns wide.
    offending printed perrs =
      let ls    = zip [1 :: Int ..] (Text.lines printed)
          rows  = [ r | r <- errorRows (show perrs), r > 0 ]
          keep  = [ (i, l) | (i, l) <- ls
                  , any (\r -> i >= r - contextBefore && i <= r + contextAfter) rows ]
          shown = if null keep then take 5 ls else keep
      in Text.unlines [ Text.pack (show i) <> " | " <> Text.take 400 l | (i, l) <- shown ]
    contextBefore = 18 :: Int
    contextAfter  = 3 :: Int
    -- Pull "line N" style row numbers out of the rendered error; a miss just
    -- means we print the head of the document instead.
    errorRows s =
      [ n | w <- words (map (\c -> if c `elem` (":,()" :: String) then ' ' else c) s)
          , Just n <- [readMaybe w] ]

-- | The renderings of every inference variable in @m@ that occur as a whole
-- word in @printed@.
--
-- 'L4.Print' renders @InfVar _ raw uniq@ as its seed and its number, with
-- backticks round the seed when it needs them: @A74@, @`the thing`2@,
-- @`1st`8@. Each rendering is built with that printer, so it is the exact string
-- forbidden whatever the seed is. See 'leakedRenderings' for what counts as
-- leaked.
leakedInfVars :: Module Resolved -> Text -> [Text]
leakedInfVars m printed =
  leakedRenderings
    [ prettyLayout (InfVar JL4.emptyAnno raw uniq :: Type' Resolved)
    | InfVar _ raw uniq <- toListOf (gplate @(Type' Resolved)) m
    ]
    printed

-- | The @renderings@ that occur in @printed@ as a whole word: with no
-- identifier character right before or right after. That keeps a legitimate
-- identifier that merely ends in the same characters (@identity1@, @const1a@,
-- @s24@) from counting, and catches a gensym wherever it appears (input
-- annotation, GIVETH, nested type).
leakedRenderings :: [Text] -> Text -> [Text]
leakedRenderings renderings printed =
  List.nub [ v | v <- renderings, any (standsAlone v) (Text.breakOnAll v printed) ]
  where
    standsAlone v (preceding, matched) =
      maybe True (not . isTokenChar . snd) (Text.unsnoc preceding)
        && maybe True (not . isTokenChar . fst) (Text.uncons (Text.drop (Text.length v) matched))
    isTokenChar c = isAlphaNum c || c == '_'

jl4NlgAnnotationsGolden :: JL4Lazy.EvalConfig -> Bool -> String -> FilePath -> IO (Golden Text)
jl4NlgAnnotationsGolden evalConfig isOk dir inputFile = do
  (errs, moutput) <- oneshotL4ActionAndErrors evalConfig inputFile \nfp -> do
    let uri = normalizedFilePathToUri nfp
    _ <- Shake.addVirtualFileFromFS nfp
    Shake.use Rules.SuccessfulTypeCheck uri
  let output_ = case moutput of
        Nothing -> "Cannot linearize module that doesn't typecheck\n"
        Just checkResult ->
          -- The SAME function @l4 nlg@ calls (see its module header). Both sides
          -- used to spell the payload out and a comment asked the reader to keep
          -- them in step; they now cannot diverge. The dependencies ride along:
          -- a heralded call in a directive can name a rule an imported module
          -- defines, and its sentence is read from there.
          let deps = map (.module') (Rules.transitiveDependencies checkResult)
          in Text.unlines $ Nlg.linearizeDirectives Nothing checkResult.module' deps
  -- Strip ANSI codes and normalize whitespace for cross-platform consistency
  let output = normalizeWhitespace $ stripAnsiCodes $
        if isOk
          then output_
          else output_ <> "\n" <> Text.unlines (fmap (Text.strip . sanitizeFilePaths) errs)
  pure
    Golden
      { output
      , encodePretty = Text.unpack
      , writeToFile = Text.writeFile
      , readFromFile = fmap (normalizeWhitespace . stripAnsiCodes) . Text.readFile
      , goldenFile = dir </> takeFileName inputFile -<.> "nlg.golden"
      , actualFile = Just (dir </> takeFileName inputFile -<.> "nlg.actual")
      , failFirstTime = True
      }

-- | What @l4 render --format text@ prints for a file, then what it left out: every
-- definition appears exactly once, or is named here.
jl4RenderGolden :: JL4Lazy.EvalConfig -> String -> FilePath -> IO (Golden Text)
jl4RenderGolden evalConfig dir inputFile = do
  (_, moutput) <- oneshotL4ActionAndErrors evalConfig inputFile \nfp -> do
    let uri = normalizedFilePathToUri nfp
    _ <- Shake.addVirtualFileFromFS nfp
    Shake.use Rules.SuccessfulTypeCheck uri
  let output = normalizeWhitespace $ case moutput of
        Nothing -> "Cannot render a module that doesn't typecheck\n"
        Just checkResult ->
          let rawDeps = map (.module') (Rules.transitiveDependencies checkResult)
              cfg = Doc.defaultExportConfig
                { Doc.moduleDispositions = Doc.hiddenImports (const False) rawDeps
                , Doc.mixfixHeadings = Doc.mixfixHeadingsFromRegistry checkResult.mixfixRegistry
                }
              (mainModule, deps) = Nlg.prepareModules Nothing checkResult.module' rawDeps
              doc = Doc.buildDocument cfg mainModule deps
          in Render.renderText Render.defaultRenderConfig doc
               <> coverageNote (Doc.buildPlan cfg mainModule deps) doc
  pure
    Golden
      { output
      , encodePretty = Text.unpack
      , writeToFile = Text.writeFile
      , readFromFile = fmap normalizeWhitespace . Text.readFile
      , goldenFile = dir </> takeFileName inputFile -<.> "render.golden"
      , actualFile = Just (dir </> takeFileName inputFile -<.> "render.actual")
      , failFirstTime = True
      }

-- | What @l4 ontology@ prints for a file, with each module's URI cut to its
-- file name, so the golden is the same on every machine.
jl4OntologyGolden :: JL4Lazy.EvalConfig -> String -> FilePath -> IO (Golden Text)
jl4OntologyGolden evalConfig dir inputFile = do
  (_, moutput) <- oneshotL4ActionAndErrors evalConfig inputFile \nfp -> do
    let uri = normalizedFilePathToUri nfp
    _ <- Shake.addVirtualFileFromFS nfp
    Shake.use Rules.SuccessfulTypeCheck uri
  let output = case moutput of
        Nothing -> "Cannot draw the ontology of a module that doesn't typecheck\n"
        Just checkResult ->
          TE.decodeUtf8 (BL.toStrict (AP.encodePretty (fileNames (Aeson.toJSON
            (Ontology.extractOntology (Rules.ontologyModules checkResult)))))) <> "\n"
  pure
    Golden
      { output
      , encodePretty = Text.unpack
      , writeToFile = Text.writeFile
      , readFromFile = Text.readFile
      , goldenFile = dir </> takeFileName inputFile -<.> "ontology.golden"
      , actualFile = Just (dir </> takeFileName inputFile -<.> "ontology.actual")
      , failFirstTime = True
      }
 where
  fileNames = \case
    Aeson.String t
      | any (`Text.isPrefixOf` t) ["file:", "jl4-embedded:"] -> Aeson.String (last (Text.splitOn "/" t))
    Aeson.Object o -> Aeson.Object (fmap fileNames o)
    Aeson.Array a -> Aeson.Array (fmap fileNames a)
    v -> v

-- | Which of a module's definitions a document does not show once.
coverageNote :: Doc.ExportPlan -> Doc.Document -> Text
coverageNote plan doc =
  "\n\nCoverage\n" <> Text.unlines
    ( [ "left out: " <> u.planHeading | u <- units, u.planId `notElem` shown ]
   <> [ "shown twice: " <> u.planHeading | u <- units, length (filter (== u.planId) shown) > 1 ]
    )
 where
  units = [ u | m <- plan.planModules, m.planModuleIsMain, u <- m.planUnits ]
  shown = concatMap sectionIds doc.docSections
  sectionIds s = [ b.blockId | g <- s.sectionGroups, b <- g.groupBlocks ] <> concatMap sectionIds s.sectionSubs

jl4JsonSchemaGolden :: JL4Lazy.EvalConfig -> String -> FilePath -> IO (Golden String)
jl4JsonSchemaGolden evalConfig dir inputFile = do
  (_, moutput) <- oneshotL4ActionAndErrors evalConfig inputFile \nfp -> do
    let uri = normalizedFilePathToUri nfp
    _ <- Shake.addVirtualFileFromFS nfp
    Shake.use Rules.SuccessfulTypeCheck uri
  let output = case moutput of
        Nothing -> "Cannot generate schema for module that doesn't typecheck\n"
        Just checkResult ->
          let exports = Export.getExportedFunctions checkResult.module'
              defaultExport = selectDefaultExport exports
          in case defaultExport of
               Nothing -> "No @export annotations found in file\n"
               Just export ->
                 case JsonSchema.generateJsonSchema (schemaShapeEnv checkResult) export of
                  Left (input, why) ->
                    "No schema: the input `" <> Text.unpack input <> "` is " <> Text.unpack (Shape.unsendableWhat why) <> "\n"
                  Right schema ->
                 -- NOT 'BL.unpack'. 'Data.ByteString.Lazy.Char8.unpack' maps
                 -- each BYTE to a 'Char', and 'AP.encodePretty' returns UTF-8
                 -- bytes — so every non-ASCII character arrived here as its
                 -- individual bytes, and 'writeFile' then re-encoded each of
                 -- those as UTF-8. Double encoding: source @ä@ (@c3 a4@) was
                 -- stored as @c3 83 c2 a4@, i.e. @Ã¤@.
                 --
                 -- It survived because it ROUND-TRIPS. 'readFromFile' was
                 -- 'readFile', which decodes UTF-8 and so undid the damage
                 -- symmetrically; golden and actual agreed and the suite stayed
                 -- green while the file on disk held mojibake. The @.ep.golden@
                 -- beside it, written from 'Text', held the same source text
                 -- correctly — which is the control that makes this visible.
                 -- smucclaw/l4-ide#962.
                    Text.unpack (TE.decodeUtf8 (BL.toStrict (AP.encodePretty schema))) ++ "\n"
  pure
    Golden
      { output
      , encodePretty = id
      , writeToFile = writeFile
      , readFromFile = readFile
      , goldenFile = dir </> takeFileName inputFile -<.> "schema.golden"
      , actualFile = Just (dir </> takeFileName inputFile -<.> "schema.actual")
      , failFirstTime = True
      }

selectDefaultExport :: [ExportedFunction] -> Maybe ExportedFunction
selectDefaultExport exports =
  case List.find (.exportIsDefault) exports of
    Just e -> Just e
    Nothing -> listToMaybe exports

-- | What the export check reads types from, as jl4-schema builds it: the
-- declarations of the module and of every module it imports.
schemaShapeEnv :: Rules.TypeCheckResult -> Shape.ShapeEnv
schemaShapeEnv tc =
  Shape.shapeEnvFromDeclares
    (foldMap (Shape.moduleDeclares . (.module')) (tc : Rules.transitiveDependencies tc))
    tc.entityInfo

-- ----------------------------------------------------------------------------
-- Test helpers
-- ----------------------------------------------------------------------------

sanitizeFilePaths :: Text -> Text
sanitizeFilePaths = stripAnsiCodes . RE.replaceAll regex
  where
  mkFileName (Text.null -> hadNoWhiteSpace) (Text.unpack -> fp)
    = Text.pack $ (if hadNoWhiteSpace then id else (' ' :)) case OsPath.decodeUtf . OsPath.takeFileName =<< OsPath.encodeUtf fp of
      Just p | not (null p) -> p
      _ -> fp

  regex = mkFileName <$> RE.manyTextOf CharSet.space <* RE.text "file://" <*>
      RE.manyTextOf (CharSet.not $ CharSet.space `CharSet.union` CharSet.singleton ':')

-- | Strip ANSI color codes from text output
-- Handles both proper ANSI codes (\x1b[...m) and literal bracket codes
stripAnsiCodes :: Text -> Text
stripAnsiCodes text =
  -- First strip proper ANSI codes with escape character
  let text' = Text.pack $ stripAnsiCodesGo $ Text.unpack text
  -- Then strip literal bracket codes and any colored spaces pattern
  in foldr (\code -> Text.replace code "") text'
       ["[42m    [0m", "[41m    [0m", "[42m", "[41m", "[36m", "[32m", "[31m", "[0m", "[42m ", "[41m "]

-- | Strip ANSI codes from String (for Golden tests using String type)
stripAnsiCodesString :: String -> String
stripAnsiCodesString str =
  let str' = stripAnsiCodesGo str
  -- Strip literal bracket codes
  in foldl (\s code -> replaceString code "" s) str'
       ["[42m    [0m", "[41m    [0m", "[42m", "[41m", "[36m", "[32m", "[31m", "[0m", "[42m ", "[41m "]
  where
    replaceString :: String -> String -> String -> String
    replaceString _ _ [] = []
    replaceString old new s@(x:xs)
      | old `List.isPrefixOf` s = new ++ replaceString old new (drop (length old) s)
      | otherwise = x : replaceString old new xs

-- | Core ANSI stripping logic for proper escape sequences
stripAnsiCodesGo :: String -> String
stripAnsiCodesGo [] = []
stripAnsiCodesGo ('\x1b':'[':rest) = stripAnsiCodesGo (drop 1 $ dropWhile (/= 'm') rest)
stripAnsiCodesGo (c:cs) = c : stripAnsiCodesGo cs

-- | Normalize whitespace only on diagnostic label lines.
-- This is a targeted fix for cross-platform prettyprinter differences
-- without affecting L4's whitespace-sensitive output.
normalizeWhitespace :: Text -> Text
normalizeWhitespace = Text.unlines . map normalizeLine . Text.lines
  where
    normalizeLine line
      | isDiagnosticLabel line = normalizeSpaces line
      | otherwise = line
    -- Only normalize lines that look like diagnostic labels
    isDiagnosticLabel line = any (`Text.isPrefixOf` Text.stripStart line) diagnosticLabels
    diagnosticLabels = ["File:", "Hidden:", "Range:", "Source:", "Severity:", "Code:", "Message:"]
    normalizeSpaces line =
      let (indent, rest) = Text.span (== ' ') line
      in indent <> Text.unwords (Text.words rest)

-- | String version of targeted whitespace normalization
normalizeWhitespaceString :: String -> String
normalizeWhitespaceString = unlines . map normalizeLine . lines
  where
    normalizeLine line
      | isDiagnosticLabel line = normalizeSpaces line
      | otherwise = line
    isDiagnosticLabel line = any (`List.isPrefixOf` dropWhile (== ' ') line) diagnosticLabels
    diagnosticLabels = ["File:", "Hidden:", "Range:", "Source:", "Severity:", "Code:", "Message:"]
    normalizeSpaces line =
      let (indent, rest) = span (== ' ') line
      in indent ++ unwords (words rest)

checkFile :: JL4Lazy.EvalConfig -> Bool -> FilePath -> IO ()
checkFile evalConfig isOk file = do
  (errs, isJust ->  success) <- oneshotL4ActionAndErrors evalConfig file \nfp -> runMaybeT do
      let uri = normalizedFilePathToUri nfp
      _        <- lift   $ Shake.addVirtualFileFromFS nfp
      _        <- MaybeT $ Shake.use GetParsedAst uri        <* liftIO (Text.putStrLn "Parsing successful")
      checked  <- MaybeT $ Shake.use SuccessfulTypeCheck uri <* liftIO (Text.putStrLn "Typechecking successful")
      -- The export check is a rule of its own, not part of the typecheck, so a
      -- refused @export does not fail the typecheck above (see L4.Export).
      exports  <- MaybeT $ Shake.use ExportCheck uri
      results' <- MaybeT $ Shake.use EvaluateLazy uri
      when (not (null results')) $ liftIO $ Text.putStrLn "Evaluation successful"
      let msgs  =    map typeErrorToMessage checked.infos
                  <> map exportErrorToMessage exports
                  <> map evalLazyDirectiveResultToMessage results'
          formatted = foldMap (sanitizeFilePaths . renderMessage) $ sortOn fst msgs
      liftIO $ Text.putStr formatted
  -- NOTE: if we're okay, we don't expect any errors, if we are not, we do expect them
  success `shouldBe` isOk
  unless success do
    Text.putStr $ foldMap sanitizeFilePaths errs

 where
  typeErrorToMessage err = (JL4.rangeOf err, JL4.prettyCheckErrorWithContext err)
  -- The first line says which kind of problem it is, as the editor's
  -- diagnostic source ("export") does.
  exportErrorToMessage err =
    ( Export.exportErrorRange err
    , case Export.prettyExportError err of
        l : ls -> ("[export warning] " <> l) : ls
        [] -> []
    )
  evalLazyDirectiveResultToMessage res@(JL4Lazy.MkEvalDirectiveResult r _ _) =
    (r, Text.lines (JL4Lazy.prettyEvalDirectiveResult res))
  renderMessage (r, txt) = cliErrorMessage r txt

cliErrorMessage :: Maybe JL4.SrcRange -> [Text] -> Text
cliErrorMessage mrange msg =
  Text.unlines
    ( JL4.prettySrcRangeM  mrange <> ":"
        : map ("  " <>) msg
    )
