{-# LANGUAGE OverloadedStrings #-}

-- | The WebMCP script and the MCP endpoint name a rule's inputs the same way.
--
-- The script is a second copy of the tool surface, in JavaScript, and the names
-- it gives the inputs of a rule must be the names @tools/list@ gives them: a
-- client that follows one schema is read by the rule through the other's reverse
-- map. The two sanitisers are written twice and differed for a letter outside the
-- Basic Multilingual Plane (the script cut a name at 60 UTF-16 units where the
-- endpoint cuts at 60 characters, and hashed the units, so a name came out
-- different, or with a lone surrogate).
--
-- This runs the generated script under @node@ against a stub of the browser's
-- @modelContext@ and of @fetch@, and compares the property names of each tool it
-- registers with 'Shared.sanitizeParameters', which @tools/list@ uses. It is
-- skipped (pending) where @node@ is not on the PATH, unless the environment
-- variable @CI@ is set: a CI run without @node@ would otherwise skip it silently,
-- so there it fails and says why.
--
-- The same goes for the names of the tools themselves: every name is one that
-- Anthropic's rule @^[a-zA-Z0-9_-]{1,64}$@ accepts, whatever the deployment ids
-- (the service takes up to 128 characters of them); no two functions whose
-- names are the same once sanitized share a tool name; and the script and the
-- endpoint give each function the same one. Not covered (legalese/l4-ide#1296):
-- a deployment id or a function name that starts with a digit, where the two
-- do not yet agree; a function whose sanitized name is a fixed tool's, which
-- only the script gives a suffix; and a suffixed name that is another
-- function's plain name, which both give to two tools.
module WebMcpParitySpec (spec) where

import Test.Hspec

import qualified Data.Aeson as Aeson
import qualified Data.Aeson.Key as Aeson.Key
import qualified Data.Aeson.KeyMap as Aeson.KeyMap
import qualified Data.ByteString.Lazy as LBS
import qualified Data.ByteString.Lazy.Char8 as LBS8
import Control.Monad (forM_)
import Data.Char (isAscii, isAlphaNum, toLower)
import Data.Foldable (toList)
import qualified Data.List as List
import qualified Data.Map.Strict as Map
import Data.Text (Text)
import qualified Data.Text as Text
import qualified Data.Text.Encoding as Text.Encoding
import System.Directory (findExecutable)
import System.Exit (ExitCode (..))
import System.FilePath ((</>))
import System.IO.Temp (withSystemTempDirectory)
import System.Environment (lookupEnv)
import System.Process (readProcessWithExitCode)

import L4.FunctionSchema (Parameter (..), Parameters (..))
import McpServer (buildToolNames)
import Shared (sanitizeParameters)
import Types (FunctionSummary (..))
import WebMCPPage (RawJs (..), renderOrgWebMCPScript)

-- | Runs the script against the deployments it is given, and prints, for each tool
-- it registers, its name and the property names of its input schema. Output is
-- ASCII (non-ASCII is written as \u escapes), so that the locale cannot change it.
harness :: Text
harness = Text.unlines
  [ "import fs from 'node:fs';"
  , "import vm from 'node:vm';"
  , "const [scriptPath, depsPath] = process.argv.slice(2);"
  , "const src = fs.readFileSync(scriptPath, 'utf8');"
  , "const deployments = JSON.parse(fs.readFileSync(depsPath, 'utf8'));"
  , "const tools = [];"
  , "const doc = {"
  , "  modelContext: { registerTool(def) { tools.push(def); } },"
  , "  currentScript: { src: 'http://localhost:1/.webmcp/embed.js', getAttribute: (k) => ({ 'data-tools': 'rules' })[k] ?? null },"
  , "  createElement: () => ({}), head: { appendChild() {} }, documentElement: { appendChild() {} }, querySelector: () => null,"
  , "};"
  , "let done; const ready = new Promise((r) => { done = r; });"
  , "const win = { location: { origin: 'http://localhost:1' }, dispatchEvent: (e) => { if (e.type === 'webmcp-ready' || e.type === 'webmcp-error') done(e); } };"
  , "const sandbox = {"
  , "  document: doc, window: win, navigator: {}, URL, console: { error() {}, log() {} },"
  , "  CustomEvent: class { constructor(t, o) { this.type = t; this.detail = o && o.detail; } },"
  , "  encodeURIComponent, setTimeout,"
  , "  fetch: async () => ({ ok: true, status: 200, json: async () => deployments }),"
  , "};"
  , "const guard = setTimeout(() => { console.log('{\"error\":\"timeout\"}'); process.exit(0); }, 20000);"
  , "guard.unref();"
  , "vm.createContext(sandbox);"
  , "vm.runInContext(src, sandbox);"
  , "const ev = await ready;"
  , "const ascii = (s) => s.replace(/[\\u0080-\\uffff]/g, (c) => '\\\\u' + c.charCodeAt(0).toString(16).padStart(4, '0'));"
  , "if (ev.type !== 'webmcp-ready') { console.log(ascii(JSON.stringify({ error: String(ev.detail && ev.detail.error) }))); process.exit(0); }"
  , "console.log(ascii(JSON.stringify(tools.map((t) => ({ name: t.name, description: t.description, properties: Object.keys(t.inputSchema.properties) })))));"
  ]

-- | Runs the script against one deployment with a rule @fa@, calls the rule's
-- tool once for each answer it is given (a status and a body, as the service's
-- @/evaluation@ would send them), and prints whether each tool result is an
-- error, in order.
evalHarness :: Text
evalHarness = Text.unlines
  [ "import fs from 'node:fs';"
  , "import vm from 'node:vm';"
  , "const [scriptPath, depsPath, answersPath] = process.argv.slice(2);"
  , "const src = fs.readFileSync(scriptPath, 'utf8');"
  , "const deployments = JSON.parse(fs.readFileSync(depsPath, 'utf8'));"
  , "const answers = JSON.parse(fs.readFileSync(answersPath, 'utf8'));"
  , "const tools = [];"
  , "let current = null;"
  , "const doc = {"
  , "  modelContext: { registerTool(def) { tools.push(def); } },"
  , "  currentScript: { src: 'http://localhost:1/.webmcp/embed.js', getAttribute: (k) => ({ 'data-tools': 'rules' })[k] ?? null },"
  , "  createElement: () => ({}), head: { appendChild() {} }, documentElement: { appendChild() {} }, querySelector: () => null,"
  , "};"
  , "let done; const ready = new Promise((r) => { done = r; });"
  , "const win = { location: { origin: 'http://localhost:1' }, dispatchEvent: (e) => { if (e.type === 'webmcp-ready' || e.type === 'webmcp-error') done(e); } };"
  , "const sandbox = {"
  , "  document: doc, window: win, navigator: {}, URL, console: { error() {}, log() {} },"
  , "  CustomEvent: class { constructor(t, o) { this.type = t; this.detail = o && o.detail; } },"
  , "  encodeURIComponent, setTimeout,"
  , "  fetch: async (url) => String(url).endsWith('/evaluation')"
  , "    ? { ok: current.status >= 200 && current.status < 300, status: current.status, json: async () => current.body }"
  , "    : { ok: true, status: 200, json: async () => deployments },"
  , "};"
  , "const guard = setTimeout(() => { console.log('{\"error\":\"timeout\"}'); process.exit(0); }, 20000);"
  , "guard.unref();"
  , "vm.createContext(sandbox);"
  , "vm.runInContext(src, sandbox);"
  , "const ev = await ready;"
  , "if (ev.type !== 'webmcp-ready') { console.log(JSON.stringify({ error: String(ev.detail && ev.detail.error) })); process.exit(0); }"
  , "const tool = tools.find((t) => t.name === 'fa');"
  , "const results = [];"
  , "for (const a of answers) { current = a; const r = await tool.execute({}, {}); results.push(r.isError === true); }"
  , "console.log(JSON.stringify(results));"
  ]

-- | A rule's inputs, spelt as given: all strings, all optional.
paramsOf :: [Text] -> Parameters
paramsOf names = MkParameters
  { parameterMap = Map.fromList [ (n, strParam) | n <- names ]
  , required = []
  }
 where
  strParam = Parameter "string" Nothing Nothing [] "" Nothing Nothing Nothing Nothing Nothing Nothing Nothing

-- | The names that stress the two sanitisers: a letter outside the BMP (U+20000)
-- placed where the 60-character cut falls, two names that collide once cut (so that
-- both are given a hash suffix), non-ASCII BMP letters that become plain ones and
-- that do not, a dot, and plain names.
trickyNames :: [Text]
trickyNames =
  [ Text.replicate 58 "a" <> "\x20000" <> "b"     -- 60 characters, 61 UTF-16 units
  , Text.replicate 59 "a" <> "\x20000"            -- cut inside the pair, in UTF-16 units
  , Text.replicate 59 "x" <> "\x20000" <> "1"     -- these two are the same name once cut,
  , Text.replicate 59 "x" <> "\x20000" <> "2"     -- and each takes a hash of its own spelling
  , "presumption\x03A9"
  , "\x03A9mega"
  , "dotted.name."
  , "has capacity"
  , "Geb\x00FChr f\x00FCr eine \x00C4nderung"   -- accents become plain letters
  , "Gr\x00F6\x00DF\&e"                         -- the sharp s has no accent to drop: it is ss
  , "\x05D4\x05D0\x05DD \x05D4\x05E9\x05D5\x05DB\x05E8 \x05D6\x05DB\x05D0\x05D9"   -- Hebrew: a code from the whole name
  , "VAT \x05DE\x05E1\x05E4\x05E8"            -- a code after the plain part
  , "\x00BD der Miete"                           -- a character whose decomposition is not a letter
  ]

-- | Whether the environment says this is a CI run: @CI@ set to anything but empty,
-- @false@ or @0@ (GitHub Actions sets it to @true@).
ciIsSet :: IO Bool
ciIsSet = do
  v <- lookupEnv "CI"
  pure $ case v of
    Just s -> map toLower s `notElem` ["", "false", "0"]
    Nothing -> False

spec :: Spec
spec = do
  inputNamesSpec
  toolNamesSpec

inputNamesSpec :: Spec
inputNamesSpec = describe "WebMCP script and MCP endpoint (property names)" do
  it "name a rule's inputs the same way, including letters outside the BMP and hash suffixes" do
    mNode <- findExecutable "node"
    inCI <- ciIsSet
    case mNode of
      Nothing
        | inCI -> expectationFailure
            "node is not on the PATH, and CI is set: this test runs the generated WebMCP script under node, and a CI run without it would skip the check silently. Install node (actions/setup-node) in the job."
        | otherwise -> pendingWith "node is not on the PATH"
      Just node -> withSystemTempDirectory "webmcp-parity" \dir -> do
        let params = paramsOf trickyNames
            RawJs js = renderOrgWebMCPScript Nothing
            deployments = Aeson.toJSON
              [ Aeson.object
                  [ "id" Aeson..= ("d" :: Text)
                  , "status" Aeson..= ("ready" :: Text)
                  , "metadata" Aeson..= Aeson.object
                      [ "functions" Aeson..=
                          [ Aeson.object
                              [ "name" Aeson..= ("fa" :: Text)
                              , "description" Aeson..= ("" :: Text)
                              , "parameters" Aeson..= params
                              , "returnType" Aeson..= ("BOOLEAN" :: Text)
                              ]
                          ]
                      ]
                  ]
              ]
            expected = case sanitizeParameters params of
              Aeson.Object o | Just (Aeson.Object ps) <- Aeson.KeyMap.lookup "properties" o ->
                List.sort (map Aeson.Key.toText (Aeson.KeyMap.keys ps) <> ["presumption"])
              _ -> []
        LBS.writeFile (dir </> "embed.js") js
        LBS.writeFile (dir </> "deployments.json") (Aeson.encode deployments)
        LBS.writeFile (dir </> "harness.mjs") (LBS.fromStrict (Text.Encoding.encodeUtf8 harness))
        (code, out, err) <- readProcessWithExitCode node [dir </> "harness.mjs", dir </> "embed.js", dir </> "deployments.json"] ""
        code `shouldBe` ExitSuccess
        case Aeson.decode (LBS8.pack out) :: Maybe [Aeson.Value] of
          Just [Aeson.Object tool] -> do
            Aeson.KeyMap.lookup "name" tool `shouldBe` Just (Aeson.String "fa")
            let got = case Aeson.KeyMap.lookup "properties" tool of
                  Just (Aeson.Array ps) -> List.sort [ t | Aeson.String t <- toList ps ]
                  _ -> []
            -- every name the endpoint lists, the script lists; and no more
            got `shouldBe` expected
            -- and each is a whole string: no lone surrogate (which Aeson reads back as U+FFFD)
            filter (Text.any (== '\xFFFD')) got `shouldBe` []
          other -> expectationFailure ("the script registered no single tool: " <> show other <> "\nstderr: " <> err)

  -- A refusal is an answer (ruled 2026-11-02, on #762): the service answers it
  -- with a 200 tagged Refused, and the script, which marks a tool result as an
  -- error for a status that is not 2xx or a body tagged Error, hands it back as
  -- a tool result with no error. An evaluation that stops with an error is a
  -- 422 tagged Error, and is an error result still.
  it "returns a refusal as a tool result with no error, and an evaluation that stopped with an error as an error" do
    mNode <- findExecutable "node"
    inCI <- ciIsSet
    case mNode of
      Nothing
        | inCI -> expectationFailure
            "node is not on the PATH, and CI is set: this test runs the generated WebMCP script under node, and a CI run without it would skip the check silently. Install node (actions/setup-node) in the job."
        | otherwise -> pendingWith "node is not on the PATH"
      Just node -> withSystemTempDirectory "webmcp-refusal" \dir -> do
        let RawJs js = renderOrgWebMCPScript Nothing
            deployments = Aeson.toJSON
              [ Aeson.object
                  [ "id" Aeson..= ("d" :: Text)
                  , "status" Aeson..= ("ready" :: Text)
                  , "metadata" Aeson..= Aeson.object
                      [ "functions" Aeson..=
                          [ Aeson.object
                              [ "name" Aeson..= ("fa" :: Text)
                              , "description" Aeson..= ("" :: Text)
                              , "parameters" Aeson..= paramsOf []
                              , "returnType" Aeson..= ("BOOLEAN" :: Text)
                              ]
                          ]
                      ]
                  ]
              ]
            answer :: Int -> Aeson.Value -> Aeson.Value
            answer status body = Aeson.object ["status" Aeson..= status, "body" Aeson..= body]
            refusal = Aeson.object
              [ "tag" Aeson..= ("Refused" :: Text)
              , "contents" Aeson..= Aeson.object
                  [ "tag" Aeson..= ("EvaluatorRefused" :: Text), "contents" Aeson..= ("not modelled" :: Text), "presumed" Aeson..= ([] :: [Text]) ]
              , "report" Aeson..= ("default" :: Text)
              ]
            stopped = Aeson.object
              [ "tag" Aeson..= ("Error" :: Text)
              , "contents" Aeson..= Aeson.object
                  [ "tag" Aeson..= ("InterpreterError" :: Text), "contents" Aeson..= ("Parameter 'x': missing required parameter" :: Text) ]
              , "report" Aeson..= ("default" :: Text)
              ]
            answered = Aeson.object
              [ "tag" Aeson..= ("SimpleResponse" :: Text)
              , "contents" Aeson..= Aeson.object ["result" Aeson..= Aeson.object ["value" Aeson..= True], "presumed" Aeson..= ([] :: [Text])]
              , "report" Aeson..= ("default" :: Text)
              ]
            answers = [answer 200 refusal, answer 422 stopped, answer 200 answered]
        LBS.writeFile (dir </> "embed.js") js
        LBS.writeFile (dir </> "deployments.json") (Aeson.encode deployments)
        LBS.writeFile (dir </> "answers.json") (Aeson.encode answers)
        LBS.writeFile (dir </> "harness.mjs") (LBS.fromStrict (Text.Encoding.encodeUtf8 evalHarness))
        (code, out, _) <- readProcessWithExitCode node [dir </> "harness.mjs", dir </> "embed.js", dir </> "deployments.json", dir </> "answers.json"] ""
        code `shouldBe` ExitSuccess
        -- isError, for the refusal, the error and the answer in turn
        (Aeson.decode (LBS8.pack out) :: Maybe [Bool]) `shouldBe` Just [False, True, False]

-- ----------------------------------------------------------------------------
-- The names of the tools
-- ----------------------------------------------------------------------------

-- | A function with no inputs: here only its name counts.
summaryOf :: Text -> FunctionSummary
summaryOf name = FunctionSummary
  { fsName = name
  , fsDescription = ""
  , fsParameters = MkParameters { parameterMap = Map.empty, required = [] }
  , fsReturnType = "BOOLEAN"
  , fsReturnSchema = Nothing
  , fsSection = Nothing
  , fsSourceFile = Nothing
  }

-- | A letter with no plain form: Hebrew.
hebrew :: Text
hebrew = "\x05D4\x05D0\x05DD\x05D4\x05E9\x05D5\x05DB\x05E8"

-- | Deployments, each with the names of the functions it exports. The service
-- takes deployment ids of up to 128 characters of letters, digits, @-@ and @_@
-- (@ControlPlane.maxDeploymentIdLength@), so these go as far as that. No id
-- and no function name starts with a digit: the script puts @_@ before a tool
-- name and before a deployment id that does, and the endpoint does neither, so
-- the two would name such a tool differently (legalese/l4-ide#1296).
nameCases :: [(String, [(Text, [Text])])]
nameCases =
  [ ( "ids that agree in their first 60 characters"
    , [ (Text.replicate 70 "a" <> "1", ["pay"])
      , (Text.replicate 70 "a" <> "2", ["pay"])
      ] )
  , ( "ids that agree in all but their last of 128 characters"
    , [ (Text.replicate 127 "b" <> "1", ["pay", "refund"])
      , (Text.replicate 127 "b" <> "2", ["pay"])
      , (Text.replicate 127 "b" <> "3", ["pay"])
      ] )
  , ( "a Hebrew name from two deployments whose ids agree in 55 characters"
    , [ (Text.replicate 55 "c" <> "1", [hebrew])
      , (Text.replicate 55 "c" <> "2", [hebrew])
      ] )
  , ( "a Hebrew name and two names that collide, in deployments whose ids agree in 50 characters"
    , [ (Text.replicate 50 "d" <> "x", [hebrew, "section 33D(1)", "section 33D-1"])
      , (Text.replicate 50 "d" <> "y", [hebrew])
      ] )
  , ( "two functions of one deployment that collide"
    , [ ("rules", ["section 33D(1)", "section 33D-1"]) ] )
  , ( "two functions that collide, and the same name in another deployment"
    , [ ("alpha", ["section 33D(1)", "section 33D-1"])
      , ("beta", ["section 33D(1)"])
      ] )
  , ( "two functions that collide, in deployments whose ids agree in 100 characters"
    , [ (Text.replicate 100 "e" <> "1", ["section 33D(1)", "section 33D-1"])
      , (Text.replicate 100 "e" <> "2", ["section 33D(1)"])
      ] )
  , ( "ids in Hebrew"
    , [ ("\x05D0\x05D1\x05D2", ["pay"])
      , ("\x05D0\x05D1\x05D3", ["pay"])
      ] )
  , ( "ids that are the same once their accents are gone"
    , [ ("Geb\x00FChr-1", ["pay"])
      , ("Gebuhr-1", ["pay"])
      ] )
  , ( "functions with long names"
    , [ (Text.replicate 50 "f" <> "1", [Text.replicate 90 "n"])
      , (Text.replicate 50 "f" <> "2", [Text.replicate 90 "n"])
      ] )
  , ( "one id that starts the other"
    , [ ("contract", ["pay"])
      , ("contract-v2", ["pay"])
      ] )
  ]

-- | The name each function is given by 'buildToolNames', which @tools/list@ uses.
endpointNames :: [(Text, [Text])] -> Map.Map (Text, Text) Text
endpointNames deployments = Map.fromList
  [ ((deployId, fn.fsName), name)
  | (name, deployId, fn) <- buildToolNames [ (d, summaryOf f) | (d, fs) <- deployments, f <- fs ]
  ]

-- | Anthropic's rule for a tool name: @^[a-zA-Z0-9_-]{1,64}$@.
isToolName :: Text -> Bool
isToolName n =
  Text.length n >= 1 && Text.length n <= 64
    && Text.all (\c -> isAscii c && (isAlphaNum c || c == '_' || c == '-')) n

-- | The deployments as the control plane lists them, for the script.
deploymentsJson :: [(Text, [Text])] -> Aeson.Value
deploymentsJson deployments = Aeson.toJSON
  [ Aeson.object
      [ "id" Aeson..= d
      , "status" Aeson..= ("ready" :: Text)
      , "metadata" Aeson..= Aeson.object
          [ "functions" Aeson..=
              [ Aeson.object
                  [ "name" Aeson..= f
                  , "description" Aeson..= ("" :: Text)
                  , "parameters" Aeson..= MkParameters { parameterMap = Map.empty, required = [] }
                  , "returnType" Aeson..= ("BOOLEAN" :: Text)
                  ]
              | f <- fs
              ]
          ]
      ]
  | (d, fs) <- deployments
  ]

-- | The name the script gives each function, read from the description it
-- registers the tool with: @L4 Rule: <description> [<deployment>/<function>]@, and
-- the description is the function's name here.
scriptNames :: FilePath -> [(Text, [Text])] -> IO (Either String (Map.Map (Text, Text) Text))
scriptNames node deployments = withSystemTempDirectory "webmcp-names" \dir -> do
  let RawJs js = renderOrgWebMCPScript Nothing
  LBS.writeFile (dir </> "embed.js") js
  LBS.writeFile (dir </> "deployments.json") (Aeson.encode (deploymentsJson deployments))
  LBS.writeFile (dir </> "harness.mjs") (LBS.fromStrict (Text.Encoding.encodeUtf8 harness))
  (code, out, err) <- readProcessWithExitCode node [dir </> "harness.mjs", dir </> "embed.js", dir </> "deployments.json"] ""
  pure $ case (code, Aeson.decode (LBS8.pack out) :: Maybe [Aeson.Value]) of
    (ExitSuccess, Just tools) ->
      fmap Map.fromList (mapM toolEntry tools)
    _ -> Left ("the script did not run: " <> show code <> "\n" <> out <> "\n" <> err)
 where
  toolEntry (Aeson.Object tool)
    | Just (Aeson.String name) <- Aeson.KeyMap.lookup "name" tool
    , Just (Aeson.String description) <- Aeson.KeyMap.lookup "description" tool
    , Just key <- originOf description
    = Right (key, name)
  toolEntry other = Left ("a tool without a name or an origin: " <> show other)
  -- "L4 Rule: <name> [<deployment>/<name>]": the deployment ends at the last "/" before the name
  originOf description =
    let inner = Text.dropEnd 1 (snd (Text.breakOnEnd " [" description))
        (deployment, rest) = Text.breakOn "/" inner
    in if Text.null rest then Nothing else Just (deployment, Text.drop 1 rest)

toolNamesSpec :: Spec
toolNamesSpec = describe "the names of the tools" do
  forM_ nameCases \(label, deployments) -> describe label do
    it "are all names that the rule ^[a-zA-Z0-9_-]{1,64}$ accepts, and no two are the same" do
      let names = endpointNames deployments
          functions = Map.fromList [ ((d, f), ()) | (d, fs) <- deployments, f <- fs ]
      Map.keys names `shouldBe` Map.keys functions
      filter (not . isToolName) (Map.elems names) `shouldBe` []
      length (List.nub (Map.elems names)) `shouldBe` Map.size names

    it "are the names the script gives" do
      mNode <- findExecutable "node"
      inCI <- ciIsSet
      case mNode of
        Nothing
          | inCI -> expectationFailure
              "node is not on the PATH, and CI is set: this test runs the generated WebMCP script under node, and a CI run without it would skip the check silently. Install node (actions/setup-node) in the job."
          | otherwise -> pendingWith "node is not on the PATH"
        Just node -> do
          fromScript <- scriptNames node deployments
          case fromScript of
            Left e -> expectationFailure e
            Right names -> do
              names `shouldBe` endpointNames deployments
              filter (not . isToolName) (Map.elems names) `shouldBe` []
