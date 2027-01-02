{-# LANGUAGE OverloadedStrings #-}

-- | @jl4-service --check-store DIR@: compile every deployment stored in a
-- directory the way a restart does, say for each whether what worked before
-- still works, and exit.
--
-- A rollout switches the binary that a store is served by. A restart compiles
-- every stored deployment afresh ("DeploymentLoader.loadAllAndRegister"), so a
-- deployment that the new binary refuses (it type-checks differently, a library
-- it imported has changed, it no longer fits the compile limits) is failed only
-- once the new binary is serving. This runs that same compile first, with the
-- new binary and the store it is about to serve, and reports it.
--
-- It reads the store and writes nothing to it: no directory is created, no
-- stale @.tmp@ directory is cleaned up, no @metadata.json@ is backfilled, no
-- metadata cache is saved. It starts no server. The logs go to stderr, so
-- stdout holds the report alone.
--
-- A deployment that holds an @IMPORT@ below a @§@ heading compiles here, as it
-- does at a restart, which lets it through; a new deploy of the same files is
-- refused. The report names each such @IMPORT@ beside the deployment, so that
-- an @ok@ is not read as saying that the files would be accepted again.
--
-- A restart takes a deployment that compiles although part of it no longer
-- works, so compiling is not all that is asked:
--
-- * A function that was served before and is not served any more fails the
--   check. The metadata cache (@metadata-cache.json@) says what was served: the
--   service writes it after every compile, so it is the record of the program
--   that served the store last. With no cache, a function that is refused now
--   fails the check, and the report says that it is not recorded whether it was
--   served before.
-- * A name that a file reads and never declares, such as one that the standard
--   library no longer has, fails the check when a function or a contract needs
--   it ("UndeclaredReach"), unless the cache shows that it was not declared
--   before either. Where the cache cannot tell, it fails, and the report says so.
--
-- What did not work before is listed too, and does not fail the check.
--
-- Exit status: 0 if no deployment failed (including a store with none), 1 if any
-- did, 2 if the check could not be made (the directory is not there, or cannot
-- be read) or the command line is wrong.
module CheckStore (
  runCheckStore,
  checkStoreReport,
  Check (..),
  CheckReport (..),
  FunctionNotServed (..),
  UndeclaredUse (..),
  checkFailed,
  renderText,
  renderJson,
  reportExitCode,
) where

import qualified BundleStore
import DeploymentLoader (CheckedDeployment (..), checkDeployments)
import Logging (Logger, newLoggerTo)
import Options (Options (..))
import Shared (resolveFunctionName)
import Types (DeploymentMetadata (..), FileEntry (..), FunctionSummary (..), RefusedExport (..))
import UndeclaredReach (UndeclaredName (..))

import Control.Applicative ((<|>))
import Control.DeepSeq (NFData)
import Control.Exception (IOException, try)
import Data.Aeson (Value, decode, encode, object, (.=))
import qualified Data.ByteString.Lazy.Char8 as LBS
import Data.List (mapAccumL, sort)
import qualified Data.Map.Strict as Map
import Data.Maybe (isNothing, listToMaybe)
import Data.Text (Text)
import qualified Data.Text as Text
import qualified Data.Text.IO as Text.IO
import GHC.Generics (Generic)
import L4.FunctionSchema (Parameters (..))
import System.Directory (doesDirectoryExist, doesFileExist)
import System.Exit (ExitCode (..))
import System.FilePath ((</>))
import System.IO (stderr, hPutStrLn)

-- | What the check found for one deployment.
data Check = Check
  { checkId :: !Text
  , checkResult :: !(Either Text Int)
  -- ^ The number of functions it publishes, or why it does not compile. One
  -- that compiles can still have failed the check: ask 'checkFailed'.
  , checkBundleCbor :: !Bool
  -- ^ Whether a @bundle.cbor@ lies beside its sources. An older build left one
  -- after every compile. This build does not read it, and the check does not
  -- touch it.
  , checkUnderHeadings :: ![(FilePath, Maybe Int, Text)]
  -- ^ Each @IMPORT@ below a @§@ heading in its sources: the file, the line and
  -- the module's name ('DeploymentLoader.importsUnderHeadingsIn'). Such an
  -- @IMPORT@ is not read, and a restart compiles the deployment without the
  -- error a new deploy of it would be refused for. Whether the deployment
  -- compiles does not depend on them, so they are listed for a failed
  -- deployment too.
  , checkNotServed :: ![FunctionNotServed]
  -- ^ The functions that it does not serve: each one it served before, and each
  -- one that is refused. Empty for a deployment that does not compile.
  , checkUndeclared :: ![UndeclaredUse]
  -- ^ The names that its files read and never declare, with what needs them.
  -- Empty for a deployment that does not compile.
  }
  deriving stock (Eq, Show)

-- | A function that a restart would not serve.
data FunctionNotServed = FunctionNotServed
  { nsName :: !Text
  , nsFile :: !(Maybe Text)
  , nsReasons :: ![Text]
  -- ^ Why it is refused ('reReasons'). Empty if it is not among the refused
  -- ones: then the files no longer publish it.
  , nsAnsweredBy :: !(Maybe (Text, Maybe Text))
  -- ^ Another function, and its file, that a call by this name would now get.
  , nsServedBefore :: !(Maybe Bool)
  -- ^ Whether the metadata cache lists it as served. 'Nothing': there is no
  -- cache.
  }
  deriving stock (Eq, Show, Generic)
  deriving anyclass (NFData)

-- | A name that a file reads and never declares, compared with the metadata
-- cache.
data UndeclaredUse = UndeclaredUse
  { uuName :: !UndeclaredName
  , uuBefore :: !(Maybe Bool)
  -- ^ Whether it was so before too. 'Nothing': the cache cannot tell.
  , uuFails :: !Bool
  -- ^ Whether it fails the check: something needs the name that, as far as the
  -- cache shows, worked before.
  }
  deriving stock (Eq, Show, Generic)
  deriving anyclass (NFData)

-- | Whether a deployment failed the check: it does not compile, or something in
-- it that worked before would stop working.
checkFailed :: Check -> Bool
checkFailed c = case c.checkResult of
  Left _ -> True
  Right _ -> any notServedFails c.checkNotServed || any (.uuFails) c.checkUndeclared

-- | A function that was not served before is no loss.
notServedFails :: FunctionNotServed -> Bool
notServedFails f = f.nsServedBefore /= Just False

data CheckReport = CheckReport
  { reportStore :: !FilePath
  , reportChecks :: ![Check]
  -- ^ In the order of the deployments' ids.
  }
  deriving stock (Eq, Show)

-- | Check the store at a directory. 'Left' says why the check could not be
-- made at all.
--
-- The store is opened as a path, not with 'BundleStore.initStore', which would
-- create the directory, and 'BundleStore.cleanupStore' is not run, which would
-- delete the @.tmp@ directories of an interrupted deploy.
checkStoreReport :: Logger -> Options -> FilePath -> IO (Either Text CheckReport)
checkStoreReport logger options dir = do
  isDirectory <- doesDirectoryExist dir
  if not isDirectory
    then pure (Left ("not a directory: " <> Text.pack dir))
    else do
      let store = BundleStore.BundleStore dir
      deploymentIds <- try (BundleStore.listDeployments store)
      case deploymentIds of
        Left (e :: IOException) -> pure (Left ("cannot read " <> Text.pack dir <> ": " <> Text.pack (show e)))
        Right deployIds -> do
          let ids = sort deployIds
          results <- checkDeployments logger options store (compareWithCache store) ids
          checks <- mapM (withBundleCbor dir) results
          pure (Right (CheckReport dir checks))
  where
    withBundleCbor root checked = do
      present <- doesFileExist (root </> Text.unpack checked.cdId </> "bundle.cbor")
      let (notServed, undeclared) = either (const ([], [])) (.comparedWithCache) checked.cdResult
      pure Check
        { checkId = checked.cdId
        , checkResult = (.functionCount) <$> checked.cdResult
        , checkBundleCbor = present
        , checkUnderHeadings = checked.cdUnders
        , checkNotServed = notServed
        , checkUndeclared = undeclared
        }

-- | What the report keeps of a deployment that compiles.
data Compared = Compared
  { functionCount :: !Int
  , comparedWithCache :: !([FunctionNotServed], [UndeclaredUse])
  }
  deriving stock (Generic)
  deriving anyclass (NFData)

-- | Compare a compiled deployment with its metadata cache, which is only read.
-- A cache that does not decode counts as none, as it does for the service.
compareWithCache :: BundleStore.BundleStore -> Text -> (Map.Map Text f, DeploymentMetadata, [UndeclaredName]) -> IO Compared
compareWithCache store deployId (functions, now, undeclared) = do
  cached <- fmap (withSourceFiles deployId) . (>>= decode) <$> BundleStore.loadMetadataCache store deployId
  pure Compared
    { functionCount = Map.size functions
    , comparedWithCache = (functionsNotServed cached now, undeclaredUses cached now undeclared)
    }

-- | A cache's functions, each with its file. The cache does not write the file
-- beside the function: it lists the files, in the order of their functions, and
-- with each the names it publishes ('Compiler.compileBundle').
withSourceFiles :: Text -> DeploymentMetadata -> DeploymentMetadata
withSourceFiles deployId meta = meta { metaFunctions = snd (mapAccumL place filesOf meta.metaFunctions) }
  where
    filesOf = Map.fromListWith (flip (<>))
      [ (name, [file])
      | entry <- meta.metaFiles
      , Just file <- [Text.stripPrefix ("/deployments/" <> deployId <> "/files/") entry.fePath]
      , name <- entry.feExports
      ]
    -- two files can publish one name, and the cache then holds both functions
    place left f = case Map.lookup f.fsName left of
      Just (file : others) -> (Map.insert f.fsName others left, f { fsSourceFile = Just file })
      _ -> (left, f)

-- | The functions that are not served: first those that the cache lists, then the
-- refused ones that it does not list.
functionsNotServed :: Maybe DeploymentMetadata -> DeploymentMetadata -> [FunctionNotServed]
functionsNotServed cached now =
  [ FunctionNotServed
      { nsName = f.fsName
      , nsFile = f.fsSourceFile <|> listToMaybe (map (.reFile) (refusals f))
      , nsReasons = concatMap (.reReasons) (refusals f)
      , nsAnsweredBy = answering f.fsName
      , nsServedBefore = Just True
      }
  | f <- Map.elems before
  , not (stillServed f)
  ]
    <> [ FunctionNotServed
          { nsName = r.reName
          , nsFile = Just r.reFile
          , nsReasons = r.reReasons
          , nsAnsweredBy = answering r.reName
          , nsServedBefore = False <$ cached
          }
       | r <- now.metaRefusedExports
       , not (any (`isThat` r) (Map.elems before))
       ]
  where
    -- by name, the one of several functions with that name that answers: the
    -- last, as in the map the service calls from
    byName fs = Map.fromList [ (f.fsName, f) | f <- fs ]
    before = maybe Map.empty (byName . (.metaFunctions)) cached
    served = byName now.metaFunctions
    refusals f = filter (isThat f) now.metaRefusedExports
    sameFile a b = isNothing a || isNothing b || a == b
    isThat f r = f.fsName == r.reName && sameFile f.fsSourceFile (Just r.reFile)
    -- Two names can differ and be one name in a URL. So a call by the name of a
    -- function that is gone may be answered, and by another function: only one
    -- that was not there before can be the same one under a new spelling.
    stillServed f = case Map.lookup f.fsName served of
      Just g -> sameFile f.fsSourceFile g.fsSourceFile
      Nothing -> case resolveFunctionName f.fsName (Map.keys served) of
        [n] | Just g <- Map.lookup n served -> Map.notMember n before && sameFile f.fsSourceFile g.fsSourceFile
        _ -> False
    answering name = case resolveFunctionName name (Map.keys served) of
      [n] -> (\ g -> (g.fsName, g.fsSourceFile)) <$> Map.lookup n served
      _ -> Nothing

-- | Whether each undeclared name was undeclared before.
--
-- The cache does not list such names, but it can show one. A compile publishes an
-- undeclared name as one more input of every function of the file that reads it
-- ('unAsInput'), so if a function of that file has an input of that name which
-- is not its own, the name was undeclared then, and if it has not, the name was
-- declared. That tells nothing when the cache was made from other sources, when
-- no function of that file was published, or when the name's type is not one that
-- is published so (a function, for example).
undeclaredUses :: Maybe DeploymentMetadata -> DeploymentMetadata -> [UndeclaredName] -> [UndeclaredUse]
undeclaredUses cached now undeclared =
  [ UndeclaredUse
      { uuName = if contractsRefusedBefore u && not (null u.unFunctions) then u {unContracts = []} else u
      , uuBefore = before u
      , uuFails =
          (before u /= Just True && not (null u.unFunctions && (null u.unContracts || contractsRefusedBefore u)))
            || (not (null u.unImporters) && not (leftOutBefore u.unFile))
      }
  | u <- undeclared
  ]
  where
    -- the ledger refuses a contract file with any such name, so where one of its
    -- names was undeclared before, another takes no contract away
    contractsRefusedBefore u = u.unStopsContracts && leftOutBefore u.unFile
    -- an imported file was left out before too if any name it reads was undeclared
    leftOutBefore file = or [ before u == Just True | u <- undeclared, u.unFile == file ]
    before u
      | or published = Just True
      | u.unAsInput, not (null published) = Just False
      | otherwise = Nothing
      where
        published =
          [ u.unName `Map.member` f.fsParameters.parameterMap
          | Just meta <- [cached]
          , meta.metaVersion == now.metaVersion
          , f <- meta.metaFunctions
          , f.fsName `elem` u.unWitnesses
          , f.fsSourceFile == Just u.unFile
          ]

-- | The report, one line for each deployment and then a summary.
--
-- A line is its id, @ok@ or @failed@, and the number of functions or the error,
-- separated by tabs. An error can span lines; it is joined onto one here, and
-- the JSON report keeps it as it is. A deployment with an @IMPORT@ below a
-- @§@ heading says so after its function count, naming each one by file, line
-- and module. What is not served and what is not declared comes last, what fails
-- the check first.
renderText :: CheckReport -> [Text]
renderText report = map line report.reportChecks <> [summary]
  where
    line c = Text.intercalate "\t" [c.checkId, status c, detail c <> undersNote c <> cborNote c <> partsNote c]
    status c = if checkFailed c then "failed" else "ok"
    partsNote c = case failing c <> passing c of
      [] -> ""
      sentences -> ". " <> Text.unwords (Text.words (Text.unwords sentences))
    detail c = case c.checkResult of
      Right n -> Text.pack (show n) <> (if n == 1 then " function" else " functions")
      Left err -> Text.unwords (Text.words err)
    undersNote c = case c.checkUnderHeadings of
      [] -> ""
      unders ->
        "; " <> Text.pack (show (length unders)) <> (if length unders == 1 then " IMPORT" else " IMPORTs")
          <> " below a § heading, not read, which a new deploy would refuse: "
          <> Text.intercalate ", " (map where_ unders)
    where_ (file, mline, modName) =
      Text.pack file <> maybe "" (\ l -> " line " <> Text.pack (show l)) mline <> " (" <> modName <> ")"
    cborNote c
      | c.checkBundleCbor = " (bundle.cbor present, written by an unknown build)"
      | otherwise = ""
    total = length report.reportChecks
    failed = length (filter checkFailed report.reportChecks)
    summary
      | total == 0 = "0 deployments"
      | otherwise =
          Text.pack (show total) <> (if total == 1 then " deployment: " else " deployments: ")
            <> Text.pack (show (total - failed)) <> " ok, " <> Text.pack (show failed) <> " failed"

-- | What fails the check in a deployment that compiles, in sentences, and what
-- does not.
failing, passing :: Check -> [Text]
failing c =
  [ notServedSentence f | f <- c.checkNotServed, notServedFails f ]
    <> [ undeclaredSentence u | u <- c.checkUndeclared, u.uuFails ]
passing c =
  [ notServedSentence f | f <- c.checkNotServed, not (notServedFails f) ]
    <> [ undeclaredSentence u | u <- c.checkUndeclared, not u.uuFails ]

notServedSentence :: FunctionNotServed -> Text
notServedSentence f = ended (quoted f.nsName <> what <> because) <> instead
  where
    refused = not (null f.nsReasons)
    what = case f.nsServedBefore of
      Just True
        | refused -> " was served before and is refused now"
        | otherwise -> " was served before and is not published now"
      Just False -> " is refused, and was not served before"
      Nothing -> " is refused, and whether it was served before is not recorded"
    because
      | refused = ": " <> Text.intercalate "; " f.nsReasons
      | otherwise = ""
    instead = case f.nsAnsweredBy of
      Just (name, file) -> " A call by that name now gets " <> quoted name <> maybe "" (" of " <>) file <> "."
      Nothing -> ""
    ended t = if "." `Text.isSuffixOf` t then t else t <> "."

undeclaredSentence :: UndeclaredUse -> Text
undeclaredSentence u = Text.unwords (u.uuName.unReason : needs <> [before])
  where
    needs =
      [ calls u.uuName.unFunctions "the name" | not (null u.uuName.unFunctions) ]
        <> [ calls u.uuName.unImporters ("something that " <> u.uuName.unFile <> " defines") | not (null u.uuName.unImporters) ]
        <> [ contracts u.uuName.unContracts | not (null u.uuName.unContracts) ]
    before
      | null needs = "No published function and no contract needs it."
      | not u.uuFails = "That was so before too, so it does not fail the check."
      | u.uuBefore == Just False = "That was not so before."
      | otherwise = "Whether that was so before is not recorded."
    calls names what = case names of
      [name] -> "A call of " <> quoted name <> " may fail, because it can need " <> what <> "."
      _ -> "Calls of " <> listed names <> " may fail, because they can need " <> what <> "."
    contracts names
      | u.uuName.unStopsContracts = "The instance ledger cannot run " <> theContracts names <> "."
      | otherwise = "The instance ledger cannot go on with " <> theContracts names <> " where it needs the name."
    theContracts names = case names of
      [name] -> "the contract " <> quoted name
      _ -> "the contracts " <> listed names

quoted :: Text -> Text
quoted name = "`" <> name <> "`"

listed :: [Text] -> Text
listed names = case reverse (map quoted names) of
  lastOne : others@(_ : _) -> Text.intercalate ", " (reverse others) <> " and " <> lastOne
  one -> Text.concat one

-- | The report as one JSON document.
--
-- @status@ is the verdict. A deployment that compiles and failed has its
-- @functions@ and an @error@ that says what would stop working, in the words of
-- the text report; @functionsNotServed@ and @undeclaredNames@ hold the same facts
-- as fields, and those that do not fail the check.
--
-- @bundleCbor.writtenBy@ is @null@ whenever a file is present: nothing in the
-- file says which build wrote it yet.
renderJson :: CheckReport -> Value
renderJson report = object
  [ "store" .= report.reportStore
  , "deployments" .= map entry report.reportChecks
  , "summary" .= object
      [ "total" .= total
      , "ok" .= (total - failed)
      , "failed" .= failed
      ]
  ]
  where
    total = length report.reportChecks
    failed = length (filter checkFailed report.reportChecks)
    entry c = object
      [ "id" .= c.checkId
      , "status" .= (if checkFailed c then "failed" else "ok" :: Text)
      , "functions" .= either (const Nothing) Just c.checkResult
      , "error" .= case c.checkResult of
          Left err -> Just err
          Right _ | checkFailed c -> Just (Text.unwords (failing c))
          Right _ -> Nothing
      , "functionsNotServed" .=
          [ object
              [ "name" .= f.nsName
              , "file" .= f.nsFile
              , "reasons" .= f.nsReasons
              , "servedBefore" .= f.nsServedBefore
              , "answeredBy" .= ((\ (name, file) -> object ["name" .= name, "file" .= file]) <$> f.nsAnsweredBy)
              ]
          | f <- c.checkNotServed
          ]
      , "undeclaredNames" .=
          [ object
              [ "name" .= u.uuName.unName
              , "file" .= u.uuName.unFile
              , "reason" .= u.uuName.unReason
              , "functions" .= (u.uuName.unFunctions <> u.uuName.unImporters)
              , "contracts" .= u.uuName.unContracts
              , "undeclaredBefore" .= u.uuBefore
              , "failsCheck" .= u.uuFails
              ]
          | u <- c.checkUndeclared
          ]
      , "importsBelowHeading" .=
          [ object ["file" .= file, "line" .= mline, "module" .= modName]
          | (file, mline, modName) <- c.checkUnderHeadings
          ]
      , "bundleCbor" .= object
          [ "present" .= c.checkBundleCbor
          , "writtenBy" .= (Nothing :: Maybe Text)
          ]
      ]

-- | 0 if no deployment failed, 1 if any did.
reportExitCode :: CheckReport -> ExitCode
reportExitCode report
  | any checkFailed report.reportChecks = ExitFailure 1
  | otherwise = ExitSuccess

-- | Run the check for @--check-store DIR@, print the report, and give the exit
-- status. The caller exits with it.
runCheckStore :: Options -> FilePath -> IO ExitCode
runCheckStore options dir = do
  logger <- newLoggerTo stderr options.debug
  result <- checkStoreReport logger options dir
  case result of
    Left why -> do
      hPutStrLn stderr ("jl4-service --check-store: " <> Text.unpack why)
      pure (ExitFailure 2)
    Right report -> do
      if options.checkJson
        then LBS.putStrLn (encode (renderJson report))
        else mapM_ Text.IO.putStrLn (renderText report)
      pure (reportExitCode report)
