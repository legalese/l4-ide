-- | The command line of @l4@, as a function of the 'Extensions' added to it.
--
-- Dispatches on a subcommand; if the first positional argument is a bare
-- filepath instead of a known subcommand name, falls through to @l4 run@
-- so legacy invocations like @l4 foo.l4@ (and @jl4-cli foo.l4@ from older
-- scripts) keep working. Unlike @l4 run@, it takes one file only
-- ('bareRunOptionsParser').
--
-- The executable @l4@ is @mainWith noExtensions@ (@jl4/l4/Main.hs@). Another
-- package can build an executable that is @l4@ plus its own commands, export
-- formats and @explore --emit@ targets; see "L4.Cli.Extensions".
--
-- Started under the name @jl4-lsp@ (a link to it, or a copy), the program is the
-- language server, which @l4 lsp@ runs too. That holds for an executable that
-- extends @l4@ as well, because the name is read in 'mainWith'.
module L4.Cli.Main (mainWith) where

import Control.Applicative ((<|>))
import Control.Exception (evaluate)
import GHC.IO.Encoding (setLocaleEncoding, utf8)
import Options.Applicative
  ( CommandFields
  , Mod
  , Parser
  , ParserInfo
  , command
  , commandGroup
  , customExecParser
  , footer
  , footerDoc
  , fullDesc
  , header
  , helper
  , info
  , metavar
  , progDesc
  , prefs
  , showHelpOnEmpty
  , subparser
  )
import qualified Data.List as List
import qualified Data.Text as Text
import qualified Options.Applicative as Options
-- An internal module; the same signature of 'mkCommand' is exported by
-- optparse-applicative 0.18.1.0 and 0.19.0.0 (read in both, 2026-10-30).
import Options.Applicative.Builder.Internal (mkCommand)
import qualified Options.Applicative.Help.Pretty as Pretty
import System.Environment (getProgName)
import System.IO (hSetEncoding, stdin, stdout, stderr)

import LSP.L4.BuildInfo (buildInfoLine)
import LSP.L4.Server (ServerOptions, lspMain, serveLsp, serverOptionsParser)
import LSP.L4.SolverProcess (endingSolvers)

import L4.Cli.Ast (AstOptions, astCmd, astOptionsParser)
import L4.Cli.Batch (BatchOptions, batchCmd, batchOptionsParser)
import L4.Cli.Blawx (BlawxOptions, blawxCmd, blawxExportOptionsParser, blawxImportOptionsParser)
import L4.Cli.Catala (CatalaOptions, catalaCmd, catalaOptionsParser)
import L4.Cli.Check (CheckOptions, checkCmd, checkOptionsParser)
import L4.Cli.Deploy
  ( DeployOptions
  , DeploymentsOptions
  , UndeployOptions
  , deployCmd
  , deployOptionsParser
  , deploymentsCmd
  , deploymentsOptionsParser
  , redeployCmd
  , redeployOptionsParser
  , undeployCmd
  , undeployOptionsParser
  )
import L4.Cli.Docassemble (DocassembleOptions, docassembleCmd, docassembleOptionsParser)
import L4.Cli.Explore (ExploreCliOptions, exploreCmd, exploreOptionsParser)
import L4.Cli.Export (ExportOptions, exportBpmnOptionsParser, exportCmd, exportDmnMarkdownOptionsParser, exportDmnOptionsParser)
import L4.Cli.Extensions (ExtCommand (..), Extensions (..), checkExtensions, extensionLabel)
import L4.Cli.Format (FormatOptions, formatCmd, formatOptionsParser)
import L4.Cli.Install (InstallOptions, installCmd, installOptionsParser)
import L4.Cli.Lint (LintOptions, lintCmd, lintOptionsParser)
import L4.Cli.ListExports (ListExportsOptions, listExportsCmd, listExportsOptionsParser)
import L4.Cli.Lts (LtsOptions, ltsCmd, ltsOptionsParser)
import L4.Cli.Nlg (NlgOptions, nlgCmd, nlgOptionsParser)
import L4.Cli.Ontology (OntologyOptions, ontologyCmd, ontologyOptionsParser)
import L4.Cli.OpenFisca (OpenFiscaOptions, openFiscaCmd, openFiscaOptionsParser)
import L4.Cli.CoverageReport (CoverageOptions, coverageBound, coverageCmd, coverageOptionsParser)
import L4.Cli.Prove (ProveOptions, proveBound, proveCmd, proveOptionsParser)
import L4.Cli.Render (RenderOptions, renderCmd, renderOptionsParser)
import L4.Cli.Run (RunOptions, bareRunOptionsParser, runCmd, runOptionsParser)
import L4.Cli.StateGraph (StateGraphOptions, stateGraphCmd, stateGraphOptionsParser)
import L4.Cli.Trace (TraceOptions, traceCmd, traceOptionsParser)
import L4.Cli.Verify (VerifyOptions, propositionalBound, verifyCmd, verifyLimitsNote, verifyOptionsParser)
import L4.Cli.Yscript (YscriptOptions, yscriptCmd, yscriptOptionsParser)

----------------------------------------------------------------------------
-- Top-level command
----------------------------------------------------------------------------

data Command
  = CmdRun        RunOptions
  | CmdCheck      CheckOptions
  | CmdFormat     FormatOptions
  | CmdAst        AstOptions
  | CmdBatch      BatchOptions
  | CmdListExports ListExportsOptions
  | CmdTrace      TraceOptions
  | CmdStateGraph StateGraphOptions
  | CmdOntology   OntologyOptions
  | CmdRender     RenderOptions
  | CmdExport     ExportOptions
  | CmdOpenFisca  OpenFiscaOptions
  | CmdBlawx      BlawxOptions
  | CmdCatala     CatalaOptions
  | CmdDocassemble DocassembleOptions
  | CmdNlg        NlgOptions
  | CmdLts        LtsOptions
  | CmdExplore    ExploreCliOptions
  | CmdVerify     VerifyOptions
  | CmdProve      ProveOptions
  | CmdCoverage   CoverageOptions
  | CmdYscript    YscriptOptions
  | CmdDeploy     DeployOptions
  | CmdRedeploy   DeployOptions
  | CmdUndeploy   UndeployOptions
  | CmdDeployments DeploymentsOptions
  | CmdInstall    InstallOptions
  | CmdLint       LintOptions
  | CmdLsp        ServerOptions
  | CmdExtension  (IO ())

commandParser :: Extensions -> Parser Command
commandParser exts =
  -- Forcing `checked` forces the name checks of both lists. The export formats
  -- are otherwise read only by `l4 export`, and a clash among them would stop
  -- only that.
  checked `seq`
      (checked
  -- Backward-compat fallthrough: `l4 foo.l4 [--flags]` = `l4 run foo.l4 [--flags]`.
  -- Must come after `subparser` so a well-typed subcommand name wins.
  <|> (CmdRun <$> bareRunOptionsParser))
  where
    checked = exportFormats `seq` checkedSubparser (extensionLabel exts) "command" subcommandSet
    subcommandSet =
         command "run"
           (info (helper <*> (CmdRun <$> runOptionsParser))
             (progDesc "Typecheck and evaluate L4 files (prints diagnostics + #EVAL results)"))
      <> command "check"
           (info (helper <*> (CmdCheck <$> checkOptionsParser))
             (progDesc "Typecheck L4 files only (fast path; no evaluation)"))
      <> command "format"
           (info (helper <*> (CmdFormat <$> formatOptionsParser))
             (progDesc "Print an L4 file to stdout exactly as written"))
      <> command "ast"
           (info (helper <*> (CmdAst <$> astOptionsParser))
             (progDesc "Dump the parsed AST of an L4 file"))
      <> command "batch"
           (info (helper <*> (CmdBatch <$> batchOptionsParser))
             -- "NDJSON" here is the OUTPUT default (--output-format); the input
             -- side reads json|yaml|csv and has no ndjson reader. The summary
             -- used to say just "NDJSON streaming", which read as if
             -- `--input-format ndjson` were available (smucclaw/l4-ide#932).
             (progDesc "Evaluate an @export function against many input rows (json|yaml|csv in, NDJSON streaming out)"))
      <> command "list-exports"
           (info (helper <*> (CmdListExports <$> listExportsOptionsParser))
             (progDesc "List the @export functions of each file, one JSON line a file, with the value of each that takes no input (a contract's named facts, read by a script)"
               <> footer "One line a file: {\"schema\":1,\"file\":...,\"ok\":...,\"diagnostics\":[...],\"exports\":[...]}. Each export has name, description, default, returns, params and status (success, needs input, error, refused, undetermined, not exportable); a success has value. Only the file's own @export functions are listed, not those of a module it imports. Exit status: 0 if every file checked and no export came to error or undetermined; 1 otherwise."))
      <> command "trace"
           (info (helper <*> (CmdTrace <$> traceOptionsParser))
             (progDesc "Render #EVALTRACE evaluation traces as GraphViz (dot|png|svg)"))
      <> command "state-graph"
           (info (helper <*> (CmdStateGraph <$> stateGraphOptionsParser))
             (progDesc "Extract regulative-rule state transition graphs as GraphViz DOT"))
      <> command "ontology"
           (info (helper <*> (CmdOntology <$> ontologyOptionsParser))
             (progDesc "The types and actors (PARTY clauses and their events) of an L4 file and its imports, as JSON"))
      <> command "render"
           (info (helper <*> (CmdRender <$> renderOptionsParser))
             (progDesc "Render an L4 file to a formatted document (html|text|json|plan)"))
      <> command "nlg"
           (info (helper <*> (CmdNlg <$> nlgOptionsParser))
             (progDesc "Linearize a module's directives to natural-language prose (the .nlg golden payload)"))
      <> command "lts"
           (info (helper <*> (CmdLts <$> ltsOptionsParser))
             (progDesc "List, for every #TRACE, what is owed now, what would discharge it, what would breach it, and the next deadline"))
      <> command "explore"
           (info (helper <*> (CmdExplore <$> exploreOptionsParser exts.extEmitTargets))
             ( progDesc "Every position a contract can reach, as an explicit labelled transition system, ending in a coverage line"
             <> footer "Exit status: 0 complete, and every property named holds; 1 the file or an option failed, or an emitted file could not be written; 2 an act was refused (a variable whose type has no finite set of values) or a candidate could not be tried; 3 the depth or state bound stopped it; 4 a property is violated; 5 a property's verdict is unknown (every liveness property: run the emitted model). No sample is ever tried in a refused act's place."
             ))
      -- Every subcommand carries `helper` (measured 2026-10-30 on nineteen, and
      -- 2026-12-03 on all 22: `l4 <cmd> --help` exits 0 for each), so
      -- `explore` and `verify` can deliver their honesty about their own limits
      -- through `footer`. A caveat nobody can reach is not a caveat.
      <> command "verify"
           (info (helper <*> (CmdVerify <$> verifyOptionsParser))
             (progDesc "Look for unsatisfiable rules, dead branches, vacuous guards and unreachable outcomes in the boolean decision skeleton"
               <> footerDoc (Just (verbatim (propositionalBound <> "\n" <> verifyLimitsNote)))))
      <> command "prove"
           (info (helper <*> (CmdProve <$> proveOptionsParser))
             (progDesc "Prove or refute, with an SMT solver (z3, then cvc5 where z3 gives no answer, if it is installed), each #ASSERT the evaluator cannot decide because it reads a section GIVEN"
               <> footerDoc (Just (verbatim proveBound))))
      <> command "coverage"
           (info (helper <*> (CmdCoverage <$> coverageOptionsParser))
             (progDesc "List the buckets of every decision of a file (each combination of its separate conditions), with an input that realises each one and L4's answer there, and the buckets nothing can realise"
               <> footerDoc (Just (verbatim coverageBound))))
      <> command "export"
           (info (helper <*> exportFormats)
             (progDesc "Write an L4 module out in another notation: an interchange document, a runnable program, or an interview. Run `l4 export --help` for the formats, `l4 export FORMAT --help` for each one's options"))
      <> command "import"
           (info (helper <*> importFormats)
             (progDesc "Read another notation into L4 source. Run `l4 import --help` for the formats"))
      <> command "deploy"
           (info (helper <*> (CmdDeploy <$> deployOptionsParser))
             (progDesc "Deploy an L4 file and its imports as a new deployment (Legalese Cloud, or --server)"))
      <> command "redeploy"
           (info (helper <*> (CmdRedeploy <$> redeployOptionsParser))
             (progDesc "Update an existing deployment; refuses breaking changes unless --force"))
      <> command "undeploy"
           (info (helper <*> (CmdUndeploy <$> undeployOptionsParser))
             (progDesc "Delete a deployment"))
      <> command "deployments"
           (info (helper <*> (CmdDeployments <$> deploymentsOptionsParser))
             (progDesc "List deployments"))
      <> command "install"
           (info (helper <*> (CmdInstall <$> installOptionsParser))
             (progDesc "Install a companion tool: `l4 install legalese` (the Legalese Cloud CLI)"))
      <> command "lint"
           (info (helper <*> (CmdLint <$> lintOptionsParser))
             (progDesc "Semantic linter, advisory: it checks what a module means, not its style or layout. Today it runs one check: that the \"subject to\" and \"notwithstanding\" phrases a decision cites are honoured by the decisions it calls"))
      <> command "lsp"
           (info (helper <*> (CmdLsp <$> serverOptionsParser))
             (progDesc "Run the language server, which editors start and talk to"))
      -- Added by an extension, after the built-in ones (empty in the community build).
      <> foldMap extensionCommand exts.extCommands

    -- One subcommand per foreign notation (CLI-SURFACE-SPEC C1). Each was a
    -- top-level verb, or a `--to` value on `l4 export`, until 2026-09-24.
    -- Adding a backend adds one entry here, and `l4 export --help` is the
    -- catalogue of every notation L4 can write.
    exportFormats =
      checkedSubparser (extensionLabel exts) "export format"
        (  metavar "FORMAT"
        <> commandGroup "Formats:"
        <> command "dmn"
             (info (helper <*> (CmdExport <$> exportDmnOptionsParser))
               (progDesc "DMN 1.3 XML decision model, with a fidelity report"))
        <> command "dmn-md"
             (info (helper <*> (CmdExport <$> exportDmnMarkdownOptionsParser))
               (progDesc "dmnmd markdown decision tables, with a fidelity report"))
        <> command "bpmn"
             (info (helper <*> (CmdExport <$> exportBpmnOptionsParser))
               (progDesc "BPMN 2.0 XML process for one regulative rule, with a fidelity report"))
        <> command "openfisca"
             (info (helper <*> (CmdOpenFisca <$> openFiscaOptionsParser))
               (progDesc "A runnable OpenFisca Python module of the decision-rule subset"))
        <> command "blawx"
             (info (helper <*> (CmdBlawx <$> blawxExportOptionsParser))
               (progDesc "A Blawx project (.blawx YAML + s(CASP) dump) of the decision-rule subset"))
        <> command "catala"
             (info (helper <*> (CmdCatala <$> catalaOptionsParser))
               (progDesc "A literate Catala module of the constitutive subset"))
        <> command "docassemble"
             (info (helper <*> (CmdDocassemble <$> docassembleOptionsParser))
               (progDesc "A docassemble interview (YAML) of the decision-rule subset, with a fidelity report"))
        <> command "yscript"
             (info (helper <*> (CmdYscript <$> yscriptOptionsParser))
               (progDesc "AustLII DataLex yscript for the pure-propositional-logic subset (one-way, no fidelity report)"))
        <> foldMap extensionCommand exts.extExports
        )

    importFormats =
      subparser
        (  metavar "FORMAT"
        <> commandGroup "Formats:"
        <> command "blawx"
             (info (helper <*> (CmdBlawx <$> blawxImportOptionsParser))
               (progDesc "Lift a .blawx project to L4 source"))
        )

-- | A footer that keeps the line breaks it was written with.
--
-- @footer@ takes a String and runs it through optparse-applicative's
-- @paragraph@, which is @fillSep . words@: every newline becomes a space and
-- the whole thing reflows into one wall of prose. For a caveat with five
-- separately-quotable paragraphs that is a real loss — the text report and the
-- @--help@ footer are the same string and must read the same way, because the
-- run receipt points a reader at @--help@ for the full statement.
verbatim :: String -> Pretty.Doc
verbatim = Pretty.vsep . fmap Pretty.pretty . lines

-- | An extension's subcommand, as a built-in one is declared.
extensionCommand :: ExtCommand -> Mod CommandFields Command
extensionCommand c = command c.ecName (CmdExtension <$> c.ecInfo)

-- | 'subparser', except that a name given twice is an error. With optparse-
-- applicative's own rule, the first of two commands of one name wins and the
-- other is unreachable without a word, which is how an extension would lose
-- to a built-in. The error is raised when the parser is first read, which
-- 'mainWith' does before it reads an argument. @who@ names the extension and
-- @what@ the kind of thing, for the message.
checkedSubparser :: String -> String -> Mod CommandFields a -> Parser a
checkedSubparser who what m = case [ n | n <- names, length (filter (== n) names) > 1 ] of
  [] -> subparser m
  n : _ -> errorWithoutStackTrace
    ("two " <> what <> "s are named `" <> n <> "`: a name added by " <> who <> " cannot be one that a built-in or another extension already has")
  where
    names = map fst (snd (mkCommand m))

commandInfo :: Extensions -> ParserInfo Command
commandInfo exts = info (helper <*> versionOption exts <*> commandParser exts)
  ( fullDesc
  <> header "l4 — the L4 computational-law CLI"
  <> progDesc "Typecheck, evaluate, format, visualize and deploy .l4 files, and export them to (or import them from) other notations. Run `l4 <command> --help` for per-command options."
  <> footer "Part of the L4 tool family from Legalese.com"
  )

-- | @l4 --version@: one line naming the build, @dev@ for a local build
-- ("LSP.L4.BuildInfo"). It is an option of @l4@ itself and not a subcommand,
-- because @l4 version@ already means the file called @version@ (the
-- fall-through to @l4 run@ above). An extension's edition follows the line,
-- as in @dev (enterprise edition)@, so that its executable says which it is.
versionOption :: Extensions -> Parser (a -> a)
versionOption exts =
  Options.infoOption (Text.unpack buildInfoLine <> maybe "" (\ e -> " (" <> e <> " edition)") exts.extEdition)
    (Options.long "version" <> Options.help "Print the version of this build and exit")

-- | Run the command line: the built-in commands, and the 'Extensions' added to them.
--
-- Under a name that begins @jl4-lsp@ it is the language server instead, with
-- its own options and none of the commands. It is the first thing read, before
-- the checks of the extensions below, which concern the command line and not the
-- server.
mainWith :: Extensions -> IO ()
mainWith exts = do
  name <- getProgName
  if "jl4-lsp" `List.isPrefixOf` name then lspMain else commandLineWith exts

-- | The command line of @l4@: 'mainWith' when the program was not started as the
-- language server.
commandLineWith :: Extensions -> IO ()
commandLineWith exts = do
  -- Force UTF-8 everywhere. On Windows, GHC's default locale encoding is
  -- whatever the user codepage happens to be (CP1252 / CP437 / CP850 …),
  -- which means two independent disasters:
  --
  --   1. `Text.readFile` in LSP.Core.Shake decodes `.l4` source as the
  --      system codepage, so `§` (bytes 0xC2 0xA7) comes back as "┬º"
  --      and the parser bails with `unexpected '┬'`.
  --   2. `putStrLn`-family writes to stdout/stderr run their Text through
  --      the same codepage, so echoing a `§` back as part of a diagnostic
  --      crashes with `hPutChar: cannot encode character '\167'`.
  --
  -- `setLocaleEncoding` fixes (1) by making *new* handles UTF-8 by
  -- default. The three explicit `hSetEncoding` calls fix (2) by
  -- overriding the standard handles, which were already opened by the
  -- runtime before `main` started and so inherited the original locale.
  setLocaleEncoding utf8
  hSetEncoding stdin  utf8
  hSetEncoding stdout utf8
  hSetEncoding stderr utf8

  -- The faults of the extensions stop the program before an argument is read,
  -- so that `--version` and `--help` stop too (L4.Cli.Extensions). The second
  -- reads the parser, which holds the check against the built-in names.
  case checkExtensions exts of
    [] -> pure ()
    problems -> errorWithoutStackTrace (List.intercalate "\n" problems)
  _ <- evaluate (commandParser exts)

  cmd <- customExecParser (prefs showHelpOnEmpty) (commandInfo exts)
  case cmd of
    CmdRun        opts -> runCmd        opts
    CmdCheck      opts -> checkCmd      opts
    CmdFormat     opts -> formatCmd     opts
    CmdAst        opts -> astCmd        opts
    CmdBatch      opts -> batchCmd      opts
    CmdListExports opts -> listExportsCmd opts
    CmdTrace      opts -> traceCmd      opts
    CmdStateGraph opts -> stateGraphCmd opts
    CmdOntology   opts -> ontologyCmd   opts
    CmdRender     opts -> renderCmd     opts
    CmdExport     opts -> exportCmd     opts
    CmdOpenFisca  opts -> openFiscaCmd  opts
    CmdBlawx      opts -> blawxCmd      opts
    -- The three commands that ask a solver keep its signal handlers in place
    -- from start to end ('endingSolvers'). @l4@ is linked with @-threaded@, where
    -- the runtime can lose a signal that comes just as a handler is put in place
    -- or taken away, which would otherwise happen around every solver started.
    CmdCatala     opts -> endingSolvers (catalaCmd opts)
    CmdDocassemble opts -> docassembleCmd opts
    CmdNlg        opts -> nlgCmd        opts
    CmdLts        opts -> ltsCmd        opts
    CmdExplore    opts -> exploreCmd    exts.extEmitTargets opts
    CmdVerify     opts -> verifyCmd     opts
    CmdProve      opts -> endingSolvers (proveCmd opts)
    CmdCoverage   opts -> endingSolvers (coverageCmd opts)
    CmdYscript    opts -> yscriptCmd    opts
    CmdDeploy     opts -> deployCmd     opts
    CmdRedeploy   opts -> redeployCmd   opts
    CmdUndeploy   opts -> undeployCmd   opts
    CmdDeployments opts -> deploymentsCmd opts
    CmdInstall    opts -> installCmd    opts
    CmdLint       opts -> lintCmd       opts
    CmdLsp        opts -> serveLsp      opts
    CmdExtension  act  -> act

-- Silence unused-imports warning when we only import Options for types
-- indirectly via re-exports.
_unusedOptions :: Options.Parser ()
_unusedOptions = pure ()
