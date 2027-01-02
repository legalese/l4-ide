{-# LANGUAGE OverloadedStrings #-}

-- | @jl4-service --check-store DIR@ ("CheckStore"): compile what a store holds,
-- the way a restart does, and say which deployments compile, before a rollout
-- switches the binary that serves the store.
--
-- What is pinned here is what an operator relies on: the report names every
-- deployment that does not compile, with its error; the exit status separates
-- "all compile" (0), "one does not" (1) and "could not check" (2); the limits a
-- restart compiles under apply; and the store is not written, byte for byte,
-- down to an old @bundle.cbor@ and the staging directory of an interrupted
-- deploy.
--
-- A deployment that compiles can still lose something in a restart: a function
-- that the new program refuses, or one that needs a name which is gone. Those
-- cases are checked against the restart itself ('restarted'): what the report
-- names as broken is called on the restored deployment, and so is what it does
-- not name.
module CheckStoreSpec (spec) where

import Test.Hspec

import Backend.Api (EvalBackend (JL4), EvaluatorError (..), FnLiteral (..), Presumption (PresumeSoft), RunFunction (..), TraceLevel (TraceNone))
import BundleStore (StoredMetadata (..), initStore, saveBundle, saveMetadataCache)
import CheckStore
import Compiler (compileBundle, computeVersion)
import DeploymentLoader (loadAllAndRegister)
import IntegrationSpec (testOptions)
import Logging (Logger, newLoggerTo)
import Options (Options (..), buildOpts, hostFromEnv, parseOptionsPure)
import Shared (encodeMetadataCache)
import qualified BundleStore
import TestData (nameClashJL4, qualifiesJL4)
import TestStoreDir (withStoreDir)
import Types (DeploymentId (..), DeploymentMetadata (..), DeploymentState (..), ValidatedFunction (..))
import UndeclaredReach (UndeclaredName (..))

import Control.Concurrent.STM (newTVarIO, readTVarIO)
import Control.Exception (bracket)
import Control.Monad (forM, forM_)
import Control.Monad.Trans.Except (runExceptT)
import qualified Data.Aeson as Aeson
import qualified Data.Aeson.Key as Key
import qualified Data.Aeson.KeyMap as KeyMap
import qualified Data.ByteString as BS
import Data.List (sort)
import Data.Map.Strict (Map)
import qualified Data.Map.Strict as Map
import qualified Data.Set as Set
import Data.Text (Text)
import qualified Data.Text as Text
import System.Directory
  ( createDirectoryIfMissing
  , doesDirectoryExist
  , listDirectory
  )
import System.Environment (lookupEnv, setEnv, unsetEnv)
import System.Exit (ExitCode (..))
import System.FilePath ((</>), makeRelative)
import System.IO (IOMode (WriteMode), withFile)

-- | A source that type-checks.
good :: [(FilePath, Text)]
good = [("qualifies.l4", qualifiesJL4)]

-- | A source that does not type-check, and one that does not parse.
illTyped, unparseable :: [(FilePath, Text)]
illTyped = [("qualifies.l4", Text.replace "walks AND eats AND drinks" "walks AND eats AND 5" qualifiesJL4)]
unparseable = [("qualifies.l4", qualifiesJL4 <> "\nDECIDE ( IS\n")]

-- | A deployment as an older build may have stored it: two IMPORTs below a
-- heading, one of a module that exists and one of a module that does not.
-- Neither is read. A new deploy of these files is refused (import/under-heading),
-- and a restart lets them through.
underHeading :: [(FilePath, Text)]
underHeading =
  [ ( "main.l4"
    , Text.unlines
        [ "§ Rates"                        -- 1
        , ""                               -- 2
        , "IMPORT rates"                   -- 3
        , "IMPORT `no such module`"        -- 4
        , ""                               -- 5
        , "@export Works out a number"     -- 6
        , "GIVEN x IS A NUMBER"            -- 7
        , "GIVETH A NUMBER"                -- 8
        , "DECIDE worked x IS x TIMES 2"   -- 9
        ]
    )
  , ("rates.l4", "DECIDE `the rate` IS 2\n")
  ]

-- | A source whose inputs collide once their names are sanitised, so that the
-- compiler raises an error instead of refusing it.
colliding :: [(FilePath, Text)]
colliding = [("clash.l4", nameClashJL4)]

-- | A store holding the given deployments as a deploy leaves them, with
-- @metadata.json@ as a deploy writes it. The directory is made, and given to
-- the action.
withStore :: [(Text, [(FilePath, Text)])] -> (FilePath -> IO a) -> IO a
withStore deployments act = withStoreDir "check-store" \dir -> do
  store <- initStore dir
  forM_ deployments \(deployId, sources) -> do
    let sourceMap = Map.fromList sources
    saveBundle store deployId sourceMap StoredMetadata
      { smVersion = computeVersion sourceMap
      , smCreatedAt = "2026-01-01T00:00:00Z"
      , smDescription = Nothing
      , smServiceVersion = Nothing
      , smDeploymentVersion = Nothing
      }
  act dir

-- | Every file and directory under a path, with the bytes of each file.
snapshot :: FilePath -> IO (Map FilePath (Maybe BS.ByteString))
snapshot root = Map.fromList <$> go root
  where
    go dir = do
      entries <- listDirectory dir
      fmap concat $ forM entries \entry -> do
        let path = dir </> entry
            rel = makeRelative root path
        isDirectory <- doesDirectoryExist path
        if isDirectory
          then ((rel, Nothing) :) <$> go path
          else do
            bytes <- BS.readFile path
            pure [(rel, Just bytes)]

-- | The check, as the command runs it, with the log thrown away.
check :: Options -> FilePath -> IO (Either Text CheckReport)
check options dir = withFile "/dev/null" WriteMode \h -> do
  logger <- newLoggerTo h False :: IO Logger
  checkStoreReport logger options dir

-- | The report of a store that can be checked.
report :: Options -> FilePath -> IO CheckReport
report options dir = check options dir >>= either (\why -> fail ("the check could not be made: " <> Text.unpack why)) pure

-- | The entries of a JSON report's @deployments@, and its @summary@.
deploymentsOf :: Aeson.Value -> [Aeson.Object]
deploymentsOf doc =
  [ o
  | Aeson.Object d <- [doc]
  , Just (Aeson.Array ds) <- [KeyMap.lookup "deployments" d]
  , Aeson.Object o <- foldr (:) [] ds
  ]

summaryOf :: Aeson.Value -> Maybe Aeson.Value
summaryOf doc = case doc of
  Aeson.Object d -> KeyMap.lookup "summary" d
  _ -> Nothing

failureOf :: CheckReport -> Text -> Maybe Text
failureOf r deployId = case [res | c <- r.reportChecks, c.checkId == deployId, Left res <- [c.checkResult]] of
  [err] -> Just err
  _ -> Nothing

-- | The undeclared names of every deployment of a report.
undeclaredIn :: CheckReport -> [UndeclaredUse]
undeclaredIn r = concatMap (.checkUndeclared) r.reportChecks

-- | The objects in an array that an object holds under a key.
objectsIn :: Aeson.Key -> Aeson.Object -> [Aeson.Object]
objectsIn key o = [x | Just (Aeson.Array xs) <- [KeyMap.lookup key o], Aeson.Object x <- foldr (:) [] xs]

-- | Leave the metadata cache in a stored deployment that a program which read its
-- files as the first sources say would have left. The cache names the version of
-- the second, as it does when only the program has changed.
servedBy :: FilePath -> Text -> [(FilePath, Text)] -> [(FilePath, Text)] -> IO ()
servedBy dir deployId then_ stored = withFile "/dev/null" WriteMode \h -> do
  logger <- newLoggerTo h False
  compileBundle logger deployId (Map.fromList then_) >>= \case
    Left why -> fail ("the deployment as it was before does not compile: " <> Text.unpack why)
    Right (_, meta) ->
      saveMetadataCache (BundleStore.BundleStore dir) deployId
        (encodeMetadataCache meta {metaVersion = computeVersion (Map.fromList stored)})

-- | The functions of a deployment after a restart. The restart writes to the
-- store.
restarted :: FilePath -> Text -> IO (Map Text ValidatedFunction)
restarted dir deployId = do
  loaded <- newTVarIO Map.empty
  withFile "/dev/null" WriteMode \h -> do
    logger <- newLoggerTo h False
    loadAllAndRegister logger testOptions loaded (BundleStore.BundleStore dir) [deployId]
  Map.lookup (DeploymentId deployId) <$> readTVarIO loaded >>= \case
    Just (DeploymentReady fns _) -> pure fns
    _ -> fail "the restart did not take the deployment"

-- | The functions that the report names for an undeclared name are the ones with
-- a call, of those given, that a restart answers with that fault, and the ones
-- listed here, which may fail as far as the report knows and do not. Every other
-- call is answered.
agreesWithRestart :: FilePath -> Text -> [Text] -> [(Text, [(Text, FnLiteral)])] -> CheckReport -> Expectation
agreesWithRestart dir deployId besides calls r = do
  fns <- restarted dir deployId
  sort (Map.keys fns) `shouldBe` Set.toList (Set.fromList (map fst calls))
  broken <- forM calls \(name, args) -> do
    answer <- case Map.lookup JL4 . (.fnEvaluator) =<< Map.lookup name fns of
      Nothing -> fail ("no such function: " <> Text.unpack name)
      Just f -> runExceptT (f.runFunction [(k, Just v) | (k, v) <- args] Nothing TraceNone False PresumeSoft)
    case answer of
      Right _ -> pure []
      Left (InterpreterError why) | "never declare" `Text.isInfixOf` why -> pure [name]
      Left other -> fail (Text.unpack name <> ": " <> show other)
  let named = concat [u.uuName.unFunctions <> u.uuName.unImporters | c <- r.reportChecks, c.checkId == deployId, u <- c.checkUndeclared]
  Set.fromList named `shouldBe` Set.fromList (concat broken <> besides)
  filter (`elem` concat broken) besides `shouldBe` []

-- | Functions that read @base fee@, which the file never declares, in several
-- ways, and two that do not.
usesOwnName :: Text
usesOwnName = Text.unlines
  [ "DECLARE Person HAS"
  , "  age IS A NUMBER"
  , "  charge IS A NUMBER MEANS age PLUS `base fee`"
  , ""
  , "GIVETH A NUMBER"
  , "`helper` MEANS `base fee` PLUS 1"
  , ""
  , exported "direct" "x" "NUMBER" "x PLUS `base fee`"
  , exported "through a helper" "x" "NUMBER" "x PLUS `helper`"
  , exported "through a local" "x" "NUMBER" "x PLUS y\n  WHERE y MEANS `base fee` TIMES 2"
  , exported "in one branch" "x" "NUMBER" "IF x GREATER THAN 10 THEN `base fee` ELSE x"
  , exported "through a computed field" "p" "Person" "p's charge"
  , exported "only in a local that nothing reads" "x" "NUMBER" "x\n  WHERE y MEANS `base fee` TIMES 2"
  , exported "not at all" "x" "NUMBER" "x PLUS 1"
  ]

-- | A published rule of one input that gives a number.
exported :: Text -> Text -> Text -> Text -> Text
exported name input ty = exportedTo name [(input, ty)] "NUMBER"

exportedTo :: Text -> [(Text, Text)] -> Text -> Text -> Text
exportedTo name inputs result body = Text.unlines
  [ "@export " <> name
  , "GIVEN " <> Text.intercalate "\n      " [input <> " IS A " <> ty | (input, ty) <- inputs]
  , "GIVETH A " <> result
  , "`" <> name <> "` " <> Text.unwords (map fst inputs) <> " MEANS"
  , "  " <> body
  ]

-- | A file that reads @base fee@ in one rule and never declares it, a sound file
-- that imports it, and the published functions of a third.
faultyLibrary, soundMiddle, usesLibrary :: Text
faultyLibrary = Text.unlines
  [ "DECLARE Person HAS"
  , "  age IS A NUMBER"
  , ""
  , "DECLARE Colour IS ONE OF"
  , "  red"
  , "  green"
  , ""
  , "GIVETH A NUMBER"
  , "`the rate` MEANS 2"
  , ""
  , "GIVETH A NUMBER"
  , "`the fee` MEANS `base fee` PLUS 1"
  ]
soundMiddle = Text.unlines
  [ "IMPORT lib"
  , ""
  , "DECLARE Box HAS"
  , "  owner IS A Person"
  , "  tint IS A Colour"
  , "  size IS A NUMBER"
  , ""
  , "DECLARE Tin HAS"
  , "  lid IS A MAYBE Colour"
  , "  weight IS A NUMBER"
  , ""
  , "DECLARE Item IS ONE OF"
  , "  Paint HAS c IS A Colour"
  , "  Wood"
  , ""
  , "DECLARE Crate HAS"
  , "  volume IS A NUMBER"
  , "  cost IS A NUMBER MEANS volume TIMES `the rate`"
  , ""
  , "DECLARE Pair a HAS"
  , "  held IS AN a"
  , "  count IS A NUMBER"
  , ""
  , "GIVEN a IS A TYPE"
  , "      x IS AN a"
  , "      y IS AN a"
  , "GIVETH A BOOLEAN"
  , "`same` x y MEANS x EQUALS y"
  , ""
  , "GIVETH A NUMBER"
  , "`mid rate` MEANS `the rate` PLUS 1"
  , ""
  , "GIVETH A NUMBER"
  , "`mid own` MEANS 3"
  ]
usesLibrary = Text.unlines
  [ "IMPORT prelude"
  , "IMPORT lib"
  , "IMPORT mid"
  , ""
  , exported "a rule" "x" "NUMBER" "x TIMES `the rate`"
  , exported "a rule through a sound file" "x" "NUMBER" "x PLUS `mid rate`"
  , exported "a rule of the sound file" "x" "NUMBER" "x PLUS `mid own`"
  , exportedTo "makes a record" [("x", "NUMBER")] "Person" "Person WITH age IS x"
  , exported "reads a field" "p" "Person" "p's age"
  , exportedTo "compares a value" [("c", "Colour")] "BOOLEAN" "c EQUALS red"
  , exportedTo "takes a value and leaves it" [("c", "Colour"), number] "NUMBER" "x"
  , exportedTo "gives a value back" [("c", "Colour")] "Colour" "c"
  , exportedTo "takes a record and leaves it" [("p", "Person"), number] "NUMBER" "x"
  , exportedTo "gives a record back" [("p", "Person")] "Person" "p"
  , exportedTo "takes an optional value and leaves it" [("m", "MAYBE Colour"), number] "NUMBER" "x"
  , exported "looks at an optional value" "m" "MAYBE Colour" (whether "m")
  , exported "looks at a list" "cs" "LIST OF Colour"
      "CONSIDER cs\n  WHEN EMPTY THEN 0\n  WHEN c FOLLOWED BY rest THEN 1"
  , exported "reads beside a value" "b" "Box" "b's size"
  , exported "passes a box on" "b" "Box" "`one` b"
  , "GIVEN b IS A Box"
  , "GIVETH A NUMBER"
  , "`one` b MEANS 1"
  , ""
  , exported "reads beside an optional value" "t" "Tin" "t's weight"
  , exported "reads the optional value" "t" "Tin" (whether "t's lid")
  , exportedTo "gives a tin back" [("t", "Tin")] "Tin" "t"
  , exportedTo "compares two boxes" [("b", "Box"), ("c", "Box")] "BOOLEAN" "b EQUALS c"
  , exportedTo "looks for a record in a list" [("p", "Person"), ("ps", "LIST OF Person")] "BOOLEAN" "elem p ps"
  , exportedTo "encodes a record" [("p", "Person")] "STRING" "JSONENCODE p"
  , exportedTo "looks for a number beside a record" [("t", "Tin"), ("ns", "LIST OF NUMBER")] "BOOLEAN" "elem (t's weight) ns"
  , exportedTo "asks whether there is one" [("m", "MAYBE Person")] "BOOLEAN" "m EQUALS NOTHING"
  , exported "passes over a value with otherwise" "i" "Item" "CONSIDER i\n  WHEN Wood THEN 1\n  OTHERWISE 2"
  , exported "reads a field that is worked out with a rule" "k" "Crate" "k's cost"
  , exported "reads beside a field that is worked out" "k" "Crate" "k's volume"
  , exported "reads beside one in a pair" "q" "PAIR OF NUMBER, Colour" "fst q"
  , exported "reads beside one in a record of any type" "r" "Pair OF Colour" "r's count"
  , exportedTo "hands a comparison on by its name" [("ps", "LIST OF Person"), ("qs", "LIST OF Person")] "LIST OF BOOLEAN" "zipWith `same` ps qs"
  , exportedTo "compares two read out of a text" [("s", "STRING")] "BOOLEAN"
      "found EQUALS found\n  WHERE\n    GIVETH AN EITHER STRING Person\n    found MEANS JSONDECODE s"
  , exported "nothing of it" "x" "NUMBER" "x PLUS 1"
  ]
  where
    number = ("x", "NUMBER")
    whether e = "CONSIDER " <> e <> "\n  WHEN JUST c THEN 1\n  WHEN NOTHING THEN 2"

-- | The parties and acts of a contract, and a contract with the given name and
-- time limit.
parties :: Text
parties = "DECLARE Actor IS ONE OF Alice, Bob\n\nDECLARE Act IS ONE OF pay, deliver\n\n"

contract :: Text -> Text -> Text
contract name period = Text.unlines
  [ "GIVETH A DEONTIC Actor Act"
  , "`" <> name <> "` MEANS"
  , "  PARTY Alice"
  , "  MUST pay"
  , "  WITHIN " <> period
  , "  HENCE FULFILLED"
  , ""
  ]

spec :: Spec
spec = describe "jl4-service --check-store" do
  describe "a store that holds deployments that do not compile" do
    let deployments =
          [ ("good", good)
          , ("ill-typed", illTyped)
          , ("unparseable", unparseable)
          , ("colliding", colliding)
          , ("bad-metadata", good)
          ]
        broken dir = BS.writeFile (dir </> "bad-metadata" </> "metadata.json") "{ this is not metadata"

    it "reports each of them with its error, and the good one as ok" do
      withStore deployments \dir -> do
        broken dir
        r <- report testOptions dir
        map (.checkId) r.reportChecks `shouldBe` ["bad-metadata", "colliding", "good", "ill-typed", "unparseable"]
        [c.checkId | c <- r.reportChecks, Right _ <- [c.checkResult]] `shouldBe` ["good"]
        failureOf r "ill-typed" `shouldSatisfy` maybe False ("is expected to be of type" `Text.isInfixOf`)
        failureOf r "unparseable" `shouldSatisfy` maybe False ("unexpected (" `Text.isInfixOf`)
        failureOf r "colliding" `shouldSatisfy` maybe False ("collision after sanitization" `Text.isInfixOf`)
        failureOf r "bad-metadata" `shouldSatisfy` maybe False ("Failed to decode metadata" `Text.isInfixOf`)

    it "puts each failure on one line of the text report, with its id, and ends with a summary" do
      withStore deployments \dir -> do
        broken dir
        r <- report testOptions dir
        let ls = renderText r
        length ls `shouldBe` 6
        forM_ (init ls) \l -> length (Text.splitOn "\t" l) `shouldBe` 3
        [Text.splitOn "\t" l !! 1 | l <- init ls] `shouldBe` ["failed", "failed", "ok", "failed", "failed"]
        last ls `shouldBe` "5 deployments: 1 ok, 4 failed"
        ls !! 3 `shouldSatisfy` ("ill-typed\tfailed\t" `Text.isPrefixOf`)
        ls !! 3 `shouldSatisfy` ("is expected to be of type" `Text.isInfixOf`)
        -- an error that spans lines is joined onto one
        forM_ ls \l -> Text.any (== '\n') l `shouldBe` False

    it "exits 1" do
      withStore deployments \dir -> do
        r <- report testOptions dir
        reportExitCode r `shouldBe` ExitFailure 1

    it "gives the report as one JSON document, with each error as it is" do
      withStore deployments \dir -> do
        broken dir
        r <- report testOptions dir
        let doc = renderJson r
            ds = deploymentsOf doc
            entry n = case drop n ds of
              o : _ -> o
              [] -> KeyMap.empty
            field k o = KeyMap.lookup (Key.fromText k) o
        length ds `shouldBe` 5
        field "id" (entry 2) `shouldBe` Just (Aeson.String "good")
        field "status" (entry 2) `shouldBe` Just (Aeson.String "ok")
        field "error" (entry 2) `shouldBe` Just Aeson.Null
        field "functions" (entry 2) `shouldBe` Just (Aeson.Number 1)
        field "status" (entry 3) `shouldBe` Just (Aeson.String "failed")
        field "functions" (entry 3) `shouldBe` Just Aeson.Null
        field "error" (entry 3) `shouldSatisfy` \case
          Just (Aeson.String err) -> "is expected to be of type" `Text.isInfixOf` err
          _ -> False
        summaryOf doc `shouldBe`
          Just (Aeson.object ["total" Aeson..= (5 :: Int), "ok" Aeson..= (1 :: Int), "failed" Aeson..= (4 :: Int)])

  describe "a store in which every deployment compiles" do
    it "exits 0, and says how many functions each publishes" do
      withStore [("first", good), ("second", good)] \dir -> do
        r <- report testOptions dir
        reportExitCode r `shouldBe` ExitSuccess
        [c.checkResult | c <- r.reportChecks] `shouldBe` [Right 1, Right 1]
        renderText r `shouldBe`
          [ "first\tok\t1 function"
          , "second\tok\t1 function"
          , "2 deployments: 2 ok, 0 failed"
          ]

  describe "a deployment with an IMPORT below a § heading" do
    -- A restart compiles it without the error that a new deploy is refused
    -- for, so it is ok; the report says which IMPORTs it holds, so that the ok
    -- is not read as saying that a new deploy of the same files would be accepted.
    it "is ok, and the report names each IMPORT by file, line and module, in the text and in the JSON" do
      withStore [("plain", good), ("under", underHeading)] \dir -> do
        r <- report testOptions dir
        reportExitCode r `shouldBe` ExitSuccess
        [c.checkResult | c <- r.reportChecks] `shouldBe` [Right 1, Right 1]
        [c.checkUnderHeadings | c <- r.reportChecks] `shouldBe`
          [[], [("main.l4", Just 3, "rates"), ("main.l4", Just 4, "`no such module`")]]
        renderText r `shouldBe`
          [ "plain\tok\t1 function"
          , "under\tok\t1 function; 2 IMPORTs below a § heading, not read, which a new deploy would refuse: main.l4 line 3 (rates), main.l4 line 4 (`no such module`)"
          , "2 deployments: 2 ok, 0 failed"
          ]
        let listed = [KeyMap.lookup "importsBelowHeading" o | o <- deploymentsOf (renderJson r)]
        listed `shouldBe`
          [ Just (Aeson.toJSON ([] :: [Aeson.Value]))
          , Just (Aeson.toJSON
              [ Aeson.object ["file" Aeson..= ("main.l4" :: Text), "line" Aeson..= (3 :: Int), "module" Aeson..= ("rates" :: Text)]
              , Aeson.object ["file" Aeson..= ("main.l4" :: Text), "line" Aeson..= (4 :: Int), "module" Aeson..= ("`no such module`" :: Text)]
              ])
          ]

    it "is listed for a deployment that fails for another reason too, and a file that does not parse is passed over" do
      let illBody = Text.stripEnd (Text.replace "walks AND eats AND drinks" "walks AND eats AND 5" qualifiesJL4)
          -- the IMPORT is the fourth line after the body: a blank, the heading, a blank, the IMPORT
          below body = body <> "\n\n§ Rates\n\nIMPORT rates\n"
          importLine body = length (Text.lines body) + 4
          rates' = ("rates.l4", "DECIDE `the rate` IS 2\n")
          failing = [("qualifies.l4", below illBody), rates']
          unparsed = [("qualifies.l4", below (qualifiesJL4 <> "\nDECIDE ( IS")), rates']
      withStore [("failing", failing), ("unparsed", unparsed)] \dir -> do
        r <- report testOptions dir
        reportExitCode r `shouldBe` ExitFailure 1
        failureOf r "failing" `shouldSatisfy` maybe False ("is expected to be of type" `Text.isInfixOf`)
        failureOf r "unparsed" `shouldSatisfy` maybe False ("unexpected (" `Text.isInfixOf`)
        [(c.checkId, c.checkUnderHeadings) | c <- r.reportChecks] `shouldBe`
          [("failing", [("qualifies.l4", Just (importLine illBody), "rates")]), ("unparsed", [])]

  describe "a function that was served before" do
    let second ty = "@export The second\nGIVEN f IS A " <> ty <> "\nGIVETH A NUMBER\n`second` f MEANS 2\n"
        first = "@export The first\nGIVEN x IS A NUMBER\nGIVETH A NUMBER\n`first` x MEANS x PLUS 1\n\n"
        two = [("two.l4", first <> second "FUNCTION FROM NUMBER TO NUMBER")]
        twoBefore = [("two.l4", first <> second "NUMBER")]

    it "fails the check, by name and with the reasons, when the program refuses it now" do
      withStore [("good", good), ("two", two)] \dir -> do
        servedBy dir "two" twoBefore two
        r <- report testOptions dir
        reportExitCode r `shouldBe` ExitFailure 1
        [(c.checkId, c.checkResult, checkFailed c) | c <- r.reportChecks] `shouldBe` [("good", Right 1, False), ("two", Right 1, True)]
        [(f.nsName, f.nsFile, f.nsServedBefore) | c <- r.reportChecks, f <- c.checkNotServed] `shouldBe` [("second", Just "two.l4", Just True)]
        renderText r !! 1 `shouldSatisfy` ("two\tfailed\t1 function. `second` was served before and is refused now: " `Text.isPrefixOf`)
        last (renderText r) `shouldBe` "2 deployments: 1 ok, 1 failed"
        -- in the JSON, every field there was, and the function with its reasons
        let entry = last (deploymentsOf (renderJson r))
        KeyMap.lookup "status" entry `shouldBe` Just (Aeson.String "failed")
        KeyMap.lookup "functions" entry `shouldBe` Just (Aeson.Number 1)
        KeyMap.lookup "error" entry `shouldSatisfy` \case
          Just (Aeson.String err) -> "`second` was served before and is refused now: " `Text.isPrefixOf` err
          _ -> False
        [(KeyMap.lookup "name" f, KeyMap.lookup "servedBefore" f) | f <- objectsIn "functionsNotServed" entry]
          `shouldBe` [(Just (Aeson.String "second"), Just (Aeson.Bool True))]
        [not (null reasons) | f <- objectsIn "functionsNotServed" entry, Just (Aeson.Array reasons) <- [KeyMap.lookup "reasons" f]]
          `shouldBe` [True]
        -- and a restart serves the other function alone
        Map.keys <$> restarted dir "two" `shouldReturn` ["first"]

    it "is a note, and no failure, when the program before refused it too" do
      withStore [("two", two)] \dir -> do
        servedBy dir "two" two two
        r <- report testOptions dir
        reportExitCode r `shouldBe` ExitSuccess
        renderText r !! 0 `shouldSatisfy` ("two\tok\t1 function. `second` is refused, and was not served before: " `Text.isPrefixOf`)
        [KeyMap.lookup "error" o | o <- deploymentsOf (renderJson r)] `shouldBe` [Just Aeson.Null]

    it "fails the check when there is no cache to compare with, or none that can be read, and the report says so" do
      withStore [("none", two), ("unreadable", two)] \dir -> do
        BS.writeFile (dir </> "unreadable" </> "metadata-cache.json") "{ not a cache"
        r <- report testOptions dir
        reportExitCode r `shouldBe` ExitFailure 1
        forM_ (init (renderText r)) \l ->
          l `shouldSatisfy` ("`second` is refused, and whether it was served before is not recorded: " `Text.isInfixOf`)
        [f.nsServedBefore | c <- r.reportChecks, f <- c.checkNotServed] `shouldBe` [Nothing, Nothing]

    it "fails the check when the files no longer publish it, and nothing refuses it" do
      let now = [("two.l4", first <> Text.replace "@export The second\n" "" (second "NUMBER"))]
      withStore [("two", now)] \dir -> do
        servedBy dir "two" twoBefore now
        r <- report testOptions dir
        reportExitCode r `shouldBe` ExitFailure 1
        renderText r !! 0 `shouldBe` "two\tfailed\t1 function. `second` was served before and is not published now."

    it "fails the check when a function of the same name in another file would answer in its place" do
      let other = ("one.l4", "@export Another\nGIVEN f IS A NUMBER\nGIVETH A NUMBER\n`second` f MEANS 3\n")
      withStore [("two", other : two)] \dir -> do
        servedBy dir "two" (other : twoBefore) (other : two)
        r <- report testOptions dir
        reportExitCode r `shouldBe` ExitFailure 1
        [(f.nsName, f.nsFile, f.nsAnsweredBy) | c <- r.reportChecks, f <- c.checkNotServed]
          `shouldBe` [("second", Just "two.l4", Just ("second", Just "one.l4"))]
        renderText r !! 0 `shouldSatisfy` (" A call by that name now gets `second` of one.l4." `Text.isSuffixOf`)

    it "does not fail the check when everything that was served is served" do
      withStore [("two", twoBefore)] \dir -> do
        servedBy dir "two" twoBefore twoBefore
        r <- report testOptions dir
        renderText r `shouldBe` ["two\tok\t2 functions", "1 deployment: 1 ok, 0 failed"]

  describe "a name that a file reads and never declares" do
    let uses = [("uses.l4", usesOwnName)]
        declared = [("uses.l4", "GIVETH A NUMBER\n`base fee` MEANS 3\n\n" <> usesOwnName)]
        reaching = ["direct", "through a helper", "through a local", "in one branch", "through a computed field"]

    it "fails the check, naming the functions that reach it and no other, when it was declared before" do
      withStore [("uses", uses)] \dir -> do
        servedBy dir "uses" declared uses
        r <- report testOptions dir
        reportExitCode r `shouldBe` ExitFailure 1
        [(u.uuName.unName, u.uuName.unFile, sort u.uuName.unFunctions, u.uuBefore, u.uuFails) | u <- undeclaredIn r]
          `shouldBe` [("base fee", "uses.l4", sort reaching, Just False, True)]
        let l = renderText r !! 0
        l `shouldSatisfy` ("uses\tfailed\t7 functions. `base fee` is read in uses.l4 and never declared, so it has no value, even when the call gives it one. " `Text.isPrefixOf`)
        l `shouldSatisfy` ("That was not so before." `Text.isSuffixOf`)
        length (Text.splitOn "\t" l) `shouldBe` 3
        agreesWithRestart dir "uses" []
          [ ("direct", [("x", FnLitInt 1)])
          , ("through a helper", [("x", FnLitInt 1)])
          , ("through a local", [("x", FnLitInt 1)])
          , ("in one branch", [("x", FnLitInt 1)])
          , ("in one branch", [("x", FnLitInt 20)])
          , ("through a computed field", [("p", FnObject [("age", FnLitInt 1)])])
          , ("only in a local that nothing reads", [("x", FnLitInt 1)])
          , ("not at all", [("x", FnLitInt 1)])
          ] r

    it "is a note, and no failure, when the cache shows that it was not declared before either" do
      withStore [("uses", uses)] \dir -> do
        servedBy dir "uses" uses uses
        r <- report testOptions dir
        reportExitCode r `shouldBe` ExitSuccess
        [(u.uuBefore, u.uuFails) | u <- undeclaredIn r] `shouldBe` [(Just True, False)]
        renderText r !! 0 `shouldSatisfy` ("That was so before too, so it does not fail the check." `Text.isSuffixOf`)

    it "fails the check when the cache cannot tell: there is none, or it was made from other files, or the name is a function" do
      let gone = [("uses.l4", "IMPORT prelude\n\n@export Uses it\nGIVEN x IS A NUMBER\nGIVETH A NUMBER\n`uses it` x MEANS `no longer in the library` x\n")]
      withStore [("function", gone), ("none", uses), ("other-files", uses)] \dir -> do
        servedBy dir "function" gone gone
        servedBy dir "other-files" uses declared
        r <- report testOptions dir
        [checkFailed c | c <- r.reportChecks] `shouldBe` [True, True, True]
        [(u.uuName.unName, u.uuBefore) | u <- undeclaredIn r]
          `shouldBe` [("no longer in the library", Nothing), ("base fee", Nothing), ("base fee", Nothing)]
        forM_ (init (renderText r)) (`shouldSatisfy` ("Whether that was so before is not recorded." `Text.isSuffixOf`))

    it "is a note, and no failure, when no published function and no contract needs it" do
      let unused = [("uses.l4", "@export Needs nothing\nGIVEN x IS A NUMBER\nGIVETH A NUMBER\n`alone` x MEANS x\n\nGIVETH A NUMBER\n`unused` MEANS `base fee` PLUS 1\n")]
      withStore [("unused", unused)] \dir -> do
        r <- report testOptions dir
        reportExitCode r `shouldBe` ExitSuccess
        renderText r !! 0 `shouldSatisfy` ("No published function and no contract needs it." `Text.isSuffixOf`)
        [KeyMap.lookup "failsCheck" u | o <- deploymentsOf (renderJson r), u <- objectsIn "undeclaredNames" o] `shouldBe` [Just (Aeson.Bool False)]
        agreesWithRestart dir "unused" [] [("alone", [("x", FnLitInt 1)])] r

    it "takes everything its file defines from the files that import it, and the report names every function that can hold any of that" do
      let imports = [("lib.l4", faultyLibrary), ("main.l4", usesLibrary), ("mid.l4", soundMiddle)]
          red = FnLitString "red"
          person = FnObject [("age", FnLitInt 3)]
          box = FnObject [("owner", person), ("tint", red), ("size", FnLitInt 4)]
          tin = FnObject [("lid", red), ("weight", FnLitInt 4)]
      withStore [("imports", imports)] \dir -> do
        r <- report testOptions dir
        reportExitCode r `shouldBe` ExitFailure 1
        [(u.uuName.unName, u.uuName.unFile, u.uuName.unFunctions) | u <- undeclaredIn r] `shouldBe` [("base fee", "lib.l4", [])]
        renderText r !! 0 `shouldSatisfy` ("`base fee` is read in lib.l4 and never declared, so lib.l4 is not evaluated for a file that imports it, and nothing it defines has a value there. Declare it in lib.l4 and deploy again. " `Text.isInfixOf`)
        agreesWithRestart dir "imports"
          ["takes a record and leaves it", "takes an optional value and leaves it", "passes a box on", "reads beside an optional value", "looks for a number beside a record", "asks whether there is one"]
          [ ("a rule", [("x", FnLitInt 1)])
          , ("a rule through a sound file", [("x", FnLitInt 1)])
          , ("a rule of the sound file", [("x", FnLitInt 1)])
          , ("makes a record", [("x", FnLitInt 1)])
          , ("reads a field", [("p", person)])
          , ("compares a value", [("c", red)])
          , ("takes a value and leaves it", [("c", red), ("x", FnLitInt 1)])
          , ("gives a value back", [("c", red)])
          , ("takes a record and leaves it", [("p", person), ("x", FnLitInt 1)])
          , ("gives a record back", [("p", person)])
          , ("takes an optional value and leaves it", [("m", red), ("x", FnLitInt 1)])
          , ("looks at an optional value", [("m", red)])
          , ("looks at a list", [("cs", FnArray [red])])
          , ("reads beside a value", [("b", box)])
          , ("passes a box on", [("b", box)])
          , ("reads beside an optional value", [("t", tin)])
          , ("reads the optional value", [("t", tin)])
          , ("gives a tin back", [("t", tin)])
          , ("compares two boxes", [("b", box), ("c", box)])
          , ("looks for a record in a list", [("p", person), ("ps", FnArray [person])])
          , ("encodes a record", [("p", person)])
          , ("looks for a number beside a record", [("t", tin), ("ns", FnArray [FnLitInt 4])])
          , ("asks whether there is one", [("m", person)])
          , ("passes over a value with otherwise", [("i", FnObject [("Paint", FnObject [("c", red)])])])
          , ("reads a field that is worked out with a rule", [("k", FnObject [("volume", FnLitInt 2)])])
          , ("reads beside a field that is worked out", [("k", FnObject [("volume", FnLitInt 2)])])
          , ("reads beside one in a pair", [("q", FnObject [("fst", FnLitInt 1), ("snd", red)])])
          , ("reads beside one in a record of any type", [("r", FnObject [("held", red), ("count", FnLitInt 1)])])
          , ("hands a comparison on by its name", [("ps", FnArray [person]), ("qs", FnArray [person])])
          , ("compares two read out of a text", [("s", FnLitString "{\"age\": 3}")])
          , ("nothing of it", [("x", FnLitInt 1)])
          ] r

    it "stops the contracts of its own file, and of a file that imports it those that read the name itself" do
      let rate = "GIVETH A NUMBER\n`the rate` MEANS 2\n\n"
          fee = "GIVETH A NUMBER\n`the fee` MEANS `base fee` PLUS 1\n\n"
      withStore
        [ ("imported", [("lib.l4", rate <> fee), ("main.l4", "IMPORT lib\n\n" <> parties <> contract "sale" "`the fee`" <> contract "hire" "`the rate`")])
        , ("own", [("main.l4", parties <> fee <> contract "sale" "5")])
        , ("unneeded", [("lib.l4", rate <> fee), ("main.l4", "IMPORT lib\n\n" <> parties <> contract "hire" "`the rate`")])
        ] \dir -> do
        r <- report testOptions dir
        [(c.checkId, checkFailed c, [u.uuName.unContracts | u <- c.checkUndeclared]) | c <- r.reportChecks]
          `shouldBe` [("imported", True, [["sale"]]), ("own", True, [["sale"]]), ("unneeded", False, [[]])]
        renderText r !! 0 `shouldSatisfy` ("The instance ledger cannot go on with the contract `sale` where it needs the name." `Text.isInfixOf`)
        renderText r !! 1 `shouldSatisfy` ("The instance ledger cannot run the contract `sale`." `Text.isInfixOf`)

    it "takes no contract away where the ledger refused the contract file before too" do
      let reads' name n = "GIVETH A NUMBER\n`" <> name <> "` MEANS `" <> n <> "` PLUS 1\n\n"
          free = exported "free" "x" "NUMBER" "x PLUS 1"
          old = [("main.l4", parties <> reads' "one" "gone long ago" <> "GIVETH A NUMBER\n`base fee` MEANS 3\n\n" <> reads' "two" "base fee" <> contract "sale" "5" <> free)]
          new = [("main.l4", parties <> reads' "one" "gone long ago" <> reads' "two" "base fee" <> contract "sale" "5" <> free)]
      withStore [("main", new)] \dir -> do
        servedBy dir "main" old new
        r <- report testOptions dir
        [(u.uuName.unName, u.uuName.unContracts, u.uuBefore, u.uuFails) | u <- undeclaredIn r]
          `shouldBe` [("gone long ago", ["sale"], Just True, False), ("base fee", ["sale"], Just False, False)]
        reportExitCode r `shouldBe` ExitSuccess

    it "is found without a change to the store" do
      withStore [("uses", uses)] \dir -> do
        servedBy dir "uses" declared uses
        snapBefore <- snapshot dir
        _ <- report testOptions dir
        snapshot dir `shouldReturn` snapBefore

  describe "an empty store" do
    it "exits 0 and says there are no deployments" do
      withStore [] \dir -> do
        r <- report testOptions dir
        reportExitCode r `shouldBe` ExitSuccess
        renderText r `shouldBe` ["0 deployments"]

  describe "a store that cannot be checked" do
    it "is an error, not a failed deployment, and the missing directory is not created" do
      withStoreDir "check-store-missing" \missing -> do
        r <- check testOptions missing
        r `shouldSatisfy` either ("not a directory" `Text.isInfixOf`) (const False)
        doesDirectoryExist missing `shouldReturn` False

  describe "the limits of a restart" do
    it "fails a deployment that does not compile within --compile-timeout" do
      -- A timeout of zero is over before the compile starts.
      withStore [("slow", good)] \dir -> do
        r <- report testOptions {compileTimeout = 0} dir
        failureOf r "slow" `shouldSatisfy` maybe False ("timed out or exceeded memory limit" `Text.isInfixOf`)
        reportExitCode r `shouldBe` ExitFailure 1

  describe "the store" do
    let leftOver dir = do
          -- what an older build left beside the sources, and what an interrupted
          -- deploy leaves, in a store whose metadata.json predates versioning
          BS.writeFile (dir </> "good" </> "bundle.cbor") "what an older build wrote"
          createDirectoryIfMissing True (dir </> "interrupted.tmp" </> "sources")
          BS.writeFile (dir </> "interrupted.tmp" </> "sources" </> "half.l4") "DECIDE half"

    it "is byte for byte what it was, a bundle.cbor and a staging directory included" do
      withStore [("good", good), ("ill-typed", illTyped)] \dir -> do
        leftOver dir
        snapBefore <- snapshot dir
        _ <- report testOptions dir
        snapAfter <- snapshot dir
        snapAfter `shouldBe` snapBefore
        -- the check can tell: loading the same store, as a restart does, writes
        -- the backfilled version into metadata.json and a metadata cache
        loaded <- newTVarIO Map.empty
        withFile "/dev/null" WriteMode \h -> do
          logger <- newLoggerTo h False
          loadAllAndRegister logger testOptions loaded (BundleStore.BundleStore dir) ["good"]
        state <- readTVarIO loaded
        (case Map.lookup (DeploymentId "good") state of
           Just (DeploymentReady _ _) -> True
           _ -> False)
          `shouldBe` True
        loadedSnapshot <- snapshot dir
        loadedSnapshot `shouldNotBe` snapBefore

    it "says that a bundle.cbor is there, and not which build wrote it" do
      withStore [("good", good), ("plain", good)] \dir -> do
        leftOver dir
        r <- report testOptions dir
        let ls = renderText r
        ls !! 0 `shouldSatisfy` ("(bundle.cbor present, written by an unknown build)" `Text.isInfixOf`)
        ls !! 1 `shouldSatisfy` (not . Text.isInfixOf "bundle.cbor")
        let cbor = [KeyMap.lookup "bundleCbor" o | o <- deploymentsOf (renderJson r)]
        cbor `shouldBe`
          [ Just (Aeson.object ["present" Aeson..= True, "writtenBy" Aeson..= Aeson.Null])
          , Just (Aeson.object ["present" Aeson..= False, "writtenBy" Aeson..= Aeson.Null])
          ]
        -- and the file is still there, still saying what it said
        BS.readFile (dir </> "good" </> "bundle.cbor") `shouldReturn` "what an older build wrote"

  describe "the command line" do
    it "gives a usage error status 2 with --check-store, where the server's stays 1" do
      info <- buildOpts
      let status args = case parseOptionsPure "jl4-service" info args of
            Left (Right (_, code)) -> Just code
            _ -> Nothing
      status ["--check-store", "d", "--no-such-option"] `shouldBe` Just (ExitFailure 2)
      status ["--no-such-option"] `shouldBe` Just (ExitFailure 1)
      status ["--help"] `shouldBe` Just ExitSuccess
      -- --json is a way of printing the check, and means nothing without it
      status ["--json"] `shouldBe` Just (ExitFailure 2)
      status ["--check-store", "d", "--json"] `shouldBe` Nothing

    describe "--host" do
      -- What the service listens on, as the options read it, with JL4_HOST set
      -- to the given value (or unset) for the parse and put back afterwards.
      let hostFor env args = withEnvVar "JL4_HOST" env do
            info <- buildOpts
            pure case parseOptionsPure "jl4-service" info args of
              Right opts -> Just opts.host
              Left _ -> Nothing

      it "listens on every interface unless told otherwise, as the service did before the option" do
        hostFor Nothing [] `shouldReturn` Just "*"

      it "takes the address to listen on" do
        hostFor Nothing ["--host", "127.0.0.1"] `shouldReturn` Just "127.0.0.1"

      it "refuses an empty --host, which listened on every interface on macOS" do
        info <- buildOpts
        let refused = case parseOptionsPure "jl4-service" info ["--host", ""] of
              Left (Right (message, code)) ->
                Just (code, "needs an address" `Text.isInfixOf` Text.pack message)
              _ -> Nothing
        refused `shouldBe` Just (ExitFailure 1, True)

      it "reads JL4_HOST, and the command line wins over it" do
        hostFor (Just "127.0.0.1") [] `shouldReturn` Just "127.0.0.1"
        hostFor (Just "127.0.0.1") ["--host", "*"] `shouldReturn` Just "*"

      -- Not through the environment: base's setEnv with an empty value removes
      -- the variable, so a test that set JL4_HOST to "" would read the unset case.
      it "counts an empty JL4_HOST as unset" do
        hostFromEnv (Just "") `shouldBe` "*"
        hostFromEnv Nothing `shouldBe` "*"
        hostFromEnv (Just "127.0.0.1") `shouldBe` "127.0.0.1"

-- | Run an action with an environment variable set to a value, or unset, and
-- put it back as it was.
withEnvVar :: String -> Maybe String -> IO a -> IO a
withEnvVar name value act = bracket (lookupEnv name) restore \_ -> set value >> act
  where
    set = maybe (unsetEnv name) (setEnv name)
    restore = set
