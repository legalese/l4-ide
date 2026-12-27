-- | The analyses: each of jl4-lsp's @l4/verify@, @l4/coverage@, @l4/prove@
-- and @l4/obligations@ reports what its @l4@ command (the one of the same
-- name, and @l4 lts@ for the last) reports with @--json@, on every fixture of
-- that command's own tests. Both run one engine ("LSP.L4.Analysis.Verify" and
-- the rest); this holds the two doors to it together, so neither can grow a
-- check, a default or a field the other lacks.
--
-- Where the doors differ by design, the difference is read past, and nothing
-- else is: the server names the file by its URI and the command by the path
-- it was given, and each names an option as its reader can set it, the
-- command by its flag (@--max-nodes@) and the server by its parameter
-- (@maxNodes@). A file the command will not analyse, the server refuses too.
module Agreement.Analyses
  ( analysesSpec
  ) where

import Control.Monad (forM_)
import qualified Data.Aeson as Aeson
import qualified Data.Aeson.KeyMap as KeyMap
import Data.List (isPrefixOf, isSuffixOf, sort)
import qualified Data.Text as T
import qualified Data.Text.Encoding as TE
import System.Directory (doesDirectoryExist, listDirectory, makeAbsolute)
import System.FilePath (takeDirectory, (</>))
import Test.Hspec

import Agreement.Lsp
import Agreement.Process (runIn)

-- | The analyses, by name, command, method, where the command's fixtures are,
-- under @jl4@, and which of the files there are fixtures. @l4 verify@ has two
-- places: its own folder, and the @verify-*.l4@ files that sit among the
-- command-line fixtures (the rules that may refuse, and the files they import).
--
-- The last two fields are the command's own options and the request's own
-- parameters, beside the file: the switch that fails a run on a rule that may
-- refuse is compared too, on the files that have such rules.
analyses :: [(String, String, T.Text, FilePath, FilePath -> Bool, [String], [(Aeson.Key, Aeson.Value)])]
analyses =
  [ ("verify", "verify", "l4/verify", "tests-cli" </> "fixtures" </> "verify", const True, [], [])
  , ("verify, rules that may refuse", "verify", "l4/verify", "tests-cli" </> "fixtures", ("verify-" `isPrefixOf`), [], [])
  , ("verify, rules that may refuse, with --fail-on-may-refuse", "verify", "l4/verify", "tests-cli" </> "fixtures", ("verify-" `isPrefixOf`), ["--fail-on-may-refuse"], [("failOnMayRefuse", Aeson.Bool True)])
  , ("coverage", "coverage", "l4/coverage", "tests-cli" </> "fixtures" </> "coverage", const True, [], [])
  , ("prove", "prove", "l4/prove", "tests-cli" </> "fixtures" </> "prove", const True, [], [])
  , ("lts", "lts", "l4/obligations", "examples" </> "lts", const True, [], [])
  ]

analysesSpec :: Maybe FilePath -> FilePath -> Spec
analysesSpec ml4 root =
  describe "each analysis of jl4-lsp reports what its l4 command reports with --json" do
    forM_ analyses \(name, cmd, method, dir, wanted, cmdOpts, params) -> describe name do
      files <- runIO (filter wanted <$> fixturesOf (root </> "jl4" </> dir))
      it "has fixtures to compare" do
        files `shouldNotBe` []
      forM_ files \f -> it f do
        case ml4 of
          Just l4 -> do
            file <- makeAbsolute (root </> "jl4" </> dir </> f)
            (_, out, _) <- runIn (takeDirectory file) l4 ([cmd, "--json"] <> cmdOpts <> [file]) ""
            answer <- withLspSession l4 file \sess ->
              sess.request method (Aeson.object (("textDocument" Aeson..= Aeson.object ["uri" Aeson..= sess.uri]) : params))
            let fromCli = Aeson.decodeStrict (TE.encodeUtf8 out) :: Maybe Aeson.Value
                fromLsp = answer >>= (`objField` "result") >>= (`objField` "report")
                refused = (answer >>= (`objField` "error")) /= Nothing
            case fromCli of
              Just cli -> fmap readPast fromLsp `shouldBe` Just (readPast cli)
              -- the command printed no report: the file is not one it
              -- analyses, and the server must refuse it as well
              Nothing -> refused `shouldBe` True
          Nothing -> pendingWith "found no l4 binary"

-- | The fixtures of one command: its folder's own files, not the folders of
-- files they import.
fixturesOf :: FilePath -> IO [FilePath]
fixturesOf dir = do
  exists <- doesDirectoryExist dir
  if exists
    then sort . filter (".l4" `isSuffixOf`) <$> listDirectory dir
    else pure []

-- | A report without what differs between the doors by design.
readPast :: Aeson.Value -> Aeson.Value
readPast = \case
  Aeson.Object o -> Aeson.Object (KeyMap.map optionNames (KeyMap.delete "file" o))
  v -> v
 where
  optionNames = \case
    Aeson.String t -> Aeson.String (T.replace "(maxNodes)" "(--max-nodes)" t)
    Aeson.Object o -> Aeson.Object (KeyMap.map optionNames o)
    Aeson.Array a -> Aeson.Array (fmap optionNames a)
    v -> v
