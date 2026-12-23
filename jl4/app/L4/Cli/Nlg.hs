-- | @l4 nlg FILE@ — linearize a module's directives to natural-language prose.
--
-- This is deliberately a thin wrapper: the payload is 'L4.Nlg.linearizeDirectives',
-- which is the same function @jl4-test@'s @jl4NlgAnnotationsGolden@ calls to
-- write @\<stem\>.nlg.golden@.
--
-- Sameness with the golden producer is the whole point of the command, and it is
-- load-bearing rather than incidental: it lets anyone regenerate an
-- @.nlg.golden@ without running the whole golden suite, and compare it with the
-- committed one. @l4-cli-test@ pins the equality on two corpus modules.
--
-- __Both sides used to spell the payload out__, and this comment asked whoever
-- edited one to remember the other. They now call one function, so the invariant
-- is held by the compiler instead of by the reader. That mattered as soon as
-- there were three rewrites to apply in order rather than one.
--
-- @--lang@ rides on the same function, so the flag cannot drift from the golden
-- either: 'L4.Nlg.selectLanguage' 'Nothing' is the identity, and the flag only
-- moves an already-attached rendering into the slot the payload already reads.
-- Producing a bilingual document SET is then two runs of this command differing
-- in one argument, which is the point of the flag.
--
-- Two post-processing steps the golden producer applies are deliberately NOT
-- applied here, because on this payload both are the identity:
--
--   * @stripAnsiCodes@ — the linearizer emits no escape sequences;
--   * @normalizeWhitespace@ — it rewrites only lines beginning @File:@,
--     @Hidden:@, @Range:@, @Source:@, @Severity:@, @Code:@ or @Message:@, which
--     are diagnostic labels and never appear in linearized prose.
--
-- The golden producer also appends a rendered-diagnostics block when the module
-- does /not/ typecheck. This command instead exits 1 with the diagnostics on
-- stderr and writes nothing, because a CLI that prints prose for a broken module
-- is a CLI that gets used to regenerate a golden from a broken module.
module L4.Cli.Nlg
  ( NlgOptions(..)
  , nlgOptionsParser
  , nlgCmd
  ) where

import Base
import qualified Base.Text as Text
import Options.Applicative
import qualified Data.Set as Set
import System.Exit (exitFailure, exitSuccess)

import qualified LSP.Core.Shake as Shake
import qualified LSP.L4.Rules as Rules
import Language.LSP.Protocol.Types (normalizedFilePathToUri)

import L4.Lexer (LangTag (..), ModalWords, noModalWords)
import qualified L4.Nlg as Nlg
import qualified L4.Parser as Parser
import L4.Syntax

import L4.Cli.Common

----------------------------------------------------------------------------
-- Options
----------------------------------------------------------------------------

data NlgOptions = NlgOptions
  { nlgFile     :: FilePath
  , nlgOutput   :: Maybe FilePath
  , nlgLang     :: Maybe LangTag
  , nlgFixedNow :: FixedNowOpt
  }

nlgOptionsParser :: Parser NlgOptions
nlgOptionsParser = NlgOptions
  <$> strArgument (metavar "FILE" <> help "Path to the .l4 file to linearize")
  <*> optional
        ( strOption
            ( long "output"
           <> short 'o'
           <> metavar "FILE"
           <> help "Write to FILE instead of stdout"
            )
        )
  <*> langOption "node"
  <*> fixedNowParser

----------------------------------------------------------------------------
-- Entry point
----------------------------------------------------------------------------

nlgCmd :: NlgOptions -> IO ()
nlgCmd opts = do
  evalConfig <- makeEvalConfig opts.nlgFixedNow
  -- The token stream as well as the type-check result: the words a module
  -- chooses for its modals are an @\@modals@ line, which the resolved AST does
  -- not keep ('Parser.declaredModalWords'). As in @l4 render@, only this file's
  -- own tokens are read, so a module it imports cannot change them.
  (errs, (mTc, mToks)) <- runOneshot evalConfig opts.nlgFile \nfp -> do
    let uri = normalizedFilePathToUri nfp
    _ <- Shake.addVirtualFileFromFS nfp
    (,) <$> Shake.use Rules.SuccessfulTypeCheck uri
        <*> Shake.use Rules.GetLexTokens uri

  case mTc of
    Nothing -> do
      putDiagnostics errs
      exitFailure
    Just tc -> do
      putDiagnostics errs
      let ws = maybe noModalWords (Parser.declaredModalWords . fst) mToks
          (payload, misses) = linearizeModule ws opts.nlgLang tc.module' (dedupModules (transitiveDeps tc))
      reportMisses opts.nlgLang misses
      case opts.nlgOutput of
        Just f  -> Text.writeFile f payload
        Nothing -> Text.putStr payload
      exitSuccess

-- | The payload. Byte-identical to @jl4NlgAnnotationsGolden@'s @output_@ when
-- no language is requested — 'Nlg.selectLanguage' 'Nothing' is the identity,
-- so that holds by construction rather than by care.
--
-- The dependencies ride along because a heralded call in a directive can name
-- a rule an imported module defines ('Nlg.linearizeDirectives').
linearizeModule :: ModalWords -> Maybe LangTag -> Module Resolved -> [Module Resolved] -> (Text, Set.Set Text)
linearizeModule ws mlang mod' deps =
  first Text.unlines (Nlg.linearizeDirectivesWith ws mlang mod' deps)

-- | Say, once, which frame words stayed English because the language's
-- phrasebook has no entry for them ('L4.Nlg.localize'). A gap is reported
-- rather than silently filled with English. The output itself is unchanged,
-- so this goes to stderr and the exit code stays 0.
reportMisses :: Maybe LangTag -> Set.Set Text -> IO ()
reportMisses mlang misses = case (mlang, Set.toList misses) of
  (Just (MkLangTag t), ws@(_ : _)) -> Text.hPutStrLn stderr $
    "l4 nlg: " <> Text.pack (show (length ws)) <> " frame word(s) have no " <> t
      <> " rendering and stay English: " <> Text.intercalate ", " ws
  _ -> pure ()
