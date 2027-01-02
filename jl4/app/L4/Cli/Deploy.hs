-- | @l4 deploy@, @l4 redeploy@, @l4 undeploy@, @l4 deployments@ — manage
-- deployments on Legalese Cloud or a self-hosted jl4-service, the way the
-- VS Code extension's Deployments tab does.
--
-- @deploy@ creates and refuses to touch an existing deployment;
-- @redeploy@ updates and refuses to create one. An update goes through
-- the service's compatibility gate (@PUT@), which rejects changes that
-- would break existing integrations; @redeploy --force@ overwrites past
-- it (@POST@), as the extension does once you confirm the breaking change.
-- The service also refuses an update of any rule file while it keeps
-- contracts of the deployment, and @redeploy --apply-to-kept-contracts@
-- applies that one.
--
-- The upload is the file plus its transitive imports, flat by file name,
-- checked locally first by the rule @l4 check@ applies, so a file that
-- @l4 check@ refuses is never uploaded. It does not include the standard
-- libraries the file imports (prelude, daydate, …): a deployment resolves its
-- IMPORTs against its own files and the standard library built into the
-- service, as the extension's upload does.
module L4.Cli.Deploy
  ( DeployOptions(..)
  , deployOptionsParser
  , redeployOptionsParser
  , deployCmd
  , redeployCmd
  , UndeployOptions(..)
  , undeployOptionsParser
  , undeployCmd
  , DeploymentsOptions(..)
  , deploymentsOptionsParser
  , deploymentsCmd
  ) where

import Base.Text (Text)
import qualified Base.Text as Text
import qualified Codec.Archive.Zip as Zip
import Control.Concurrent (threadDelay)
import Control.Exception (IOException, try)
import Control.Monad (forM, forM_, unless, when)
import qualified Data.Aeson as Aeson
import qualified Data.Aeson.Key as Key
import qualified Data.Aeson.KeyMap as KeyMap
import qualified Data.ByteString.Lazy as BSL
import qualified Data.ByteString.Lazy.Char8 as BSL8
import Data.Char (isAscii, isAlphaNum)
import Data.List (sortOn)
import qualified Data.Map.Strict as Map
import Data.Maybe (fromMaybe, isJust, mapMaybe)
import qualified Data.Set as Set
import qualified Data.Text.Encoding as TE
import qualified Data.Vector as Vector
import Data.Time.Clock.POSIX (getPOSIXTime)
import Network.HTTP.Client (RequestBody(..), method)
import Network.HTTP.Client.MultipartFormData (formDataBody, partBS, partContentType, partFileRequestBody)
import Options.Applicative
import System.Directory (doesFileExist, makeAbsolute)
import System.Exit (exitFailure)
import System.FilePath (dropExtension, isAbsolute, takeFileName)
import System.IO (hFlush, hIsTerminalDevice, stderr, stdin)

import qualified LSP.Core.Shake as Shake
import qualified LSP.L4.Rules as Rules
import Language.LSP.Protocol.Types
  ( NormalizedUri
  , fromNormalizedFilePath
  , normalizedFilePathToUri
  , uriToNormalizedFilePath
  )
import qualified L4.Export as Export
import L4.Syntax (Module(..))

import L4.Cli.Cloud
import L4.Cli.Common (FixedNowOpt(..), hasBlockingError, makeEvalConfig, putDiagnostics, runOneshotWithDiagnostics)

----------------------------------------------------------------------------
-- Options
----------------------------------------------------------------------------

data DeployOptions = DeployOptions
  { file        :: FilePath
  , name        :: Maybe Text
  , description :: Maybe Text
  , force       :: Bool
  , applyToKept :: Bool
  , noWait      :: Bool
  , jsonOut     :: Bool
  , target      :: TargetOptions
  }

deployOptionsParser :: Parser DeployOptions
deployOptionsParser = commonDeployOptions (pure False) (pure False)

redeployOptionsParser :: Parser DeployOptions
redeployOptionsParser = commonDeployOptions
  ( switch
      ( long "force"
     <> help "Apply the update even if it breaks existing integrations (removed or changed functions)"
      )
  )
  ( switch
      ( long "apply-to-kept-contracts"
     <> help "Apply the update even if the service keeps contracts of the deployment: each of them, its past too, is then read under the new rules"
      )
  )

commonDeployOptions :: Parser Bool -> Parser Bool -> Parser DeployOptions
commonDeployOptions forceP applyToKeptP = DeployOptions
  <$> strArgument (metavar "FILE" <> help "The .l4 file to deploy (its imports are included)")
  <*> optional (strOption
        ( long "name"
       <> metavar "NAME"
       <> help "Deployment name (default: the file name, e.g. tax-rules for tax-rules.l4)"
        ))
  <*> optional (strOption
        ( long "description"
       <> metavar "TEXT"
       <> help "Intended use, shown to integrators and AI agents (kept when omitted on redeploy)"
        ))
  <*> forceP
  <*> applyToKeptP
  <*> switch (long "no-wait" <> help "Return once the upload is accepted, without waiting for it to compile")
  <*> switch (long "json" <> help "Print the result as JSON")
  <*> targetOptionsParser

data UndeployOptions = UndeployOptions
  { name    :: Text
  , yes     :: Bool
  , target  :: TargetOptions
  }

undeployOptionsParser :: Parser UndeployOptions
undeployOptionsParser = UndeployOptions
  <$> strArgument (metavar "NAME" <> help "The deployment to delete")
  <*> switch (long "yes" <> help "Don't ask for confirmation (required when not run from a terminal)")
  <*> targetOptionsParser

data DeploymentsOptions = DeploymentsOptions
  { jsonOut :: Bool
  , target  :: TargetOptions
  }

deploymentsOptionsParser :: Parser DeploymentsOptions
deploymentsOptionsParser = DeploymentsOptions
  <$> switch (long "json" <> help "Print the service's JSON")
  <*> targetOptionsParser

----------------------------------------------------------------------------
-- deploy / redeploy
----------------------------------------------------------------------------

data Mode = Create | Update

deployCmd :: DeployOptions -> IO ()
deployCmd = publish Create

redeployCmd :: DeployOptions -> IO ()
redeployCmd = publish Update

publish :: Mode -> DeployOptions -> IO ()
publish mode opts = do
  when (opts.force && opts.applyToKept) $ die
    "--force and --apply-to-kept-contracts do not go together: --force replaces the deployment, and the service refuses that while it keeps contracts of it."
  depName <- either die pure $ deploymentName opts.file opts.name
  files <- bundle opts.file
  t <- resolveTarget opts.target

  existing <- lookupDeployment t depName
  case (mode, existing) of
    (Create, Just _) -> die $
      "'" <> depName <> "' already exists in " <> t.label <> ".\n"
        <> "Update it with `l4 redeploy " <> Text.pack opts.file <> nameFlag opts <> "`."
    (Update, Nothing) -> die $
      "There is no deployment '" <> depName <> "' in " <> t.label <> ".\n"
        <> "Create it with `l4 deploy " <> Text.pack opts.file <> nameFlag opts <> "`."
    _ -> pure ()

  note $ verb <> " '" <> depName <> "' to " <> t.label <> ": "
    <> Text.intercalate ", " (map (Text.pack . fst) files)

  now <- round <$> getPOSIXTime
  let zipBytes = Zip.fromArchive $ foldr Zip.addEntryToArchive Zip.emptyArchive
        [ Zip.toEntry n now c | (n, c) <- files ]
      overwrite = case mode of
        Create -> True
        Update -> opts.force
      (httpMethod, path) =
        if overwrite then ("POST", listPath t) else ("PUT", deploymentPath t depName)
      parts =
        [ (partFileRequestBody "sources" "sources.zip" (RequestBodyLBS zipBytes))
            { partContentType = Just "application/zip" } ]
        <> [ partBS "id" (TE.encodeUtf8 depName) | overwrite ]
        <> [ partBS "applyToKeptContracts" "true" | opts.applyToKept ]
        <> [ partBS "description" (TE.encodeUtf8 d)
           | Just d <- [Text.strip <$> opts.description <|> keptDescription], not (Text.null d) ]
      -- PUT keeps the stored description when none is sent; the POST
      -- behind --force replaces it, so carry it over.
      keptDescription
        | overwrite = existing >>= objectField "metadata" >>= textField "description"
        | otherwise = Nothing
  req <- newRequest t httpMethod path >>= formDataBody parts
  resp <- send t req { method = httpMethod }
  let accepted = decodeObject resp.body
      -- an update that is refused for the contracts that are kept says so at
      -- once, in the shape in which a job would
      keptInTheWay = if isSuccess resp then Nothing else accepted >>= objectField "keptContracts"
  unless (isSuccess resp || isJust keptInTheWay) $
    die (verb <> " failed: " <> errorMessage resp)

  let updateId = accepted >>= textField "updateId"
      result status extra = Aeson.object $
        [ "deployment" Aeson..= depName
        , "target"     Aeson..= t.baseUrl
        , "status"     Aeson..= (status :: Text)
        , "files"      Aeson..= map fst files
        , "updateId"   Aeson..= updateId
        ] <> extra

  (outcome, JobNotes notices kept) <-
    if isJust keptInTheWay
      then pure (Left (fromMaybe (errorMessage resp) (accepted >>= textField "error")), JobNotes Nothing keptInTheWay)
    else if opts.noWait
      then pure (Right "accepted", noNotes)
      else case updateId of
        Just job -> do
          note "Compiling…"
          waitForJob t depName job
        -- No job: the sources are identical to what's deployed (or an
        -- older service). Fall back to the deployment's own status.
        Nothing
          | (accepted >>= textField "status") == Just "ready" -> pure (Right "unchanged", noNotes)
          | otherwise -> do
              note "Compiling…"
              (, noNotes) <$> waitForDeployment t depName

  case outcome of
    Left err -> do
      let hint = case mode of
            -- refused for the contracts that are kept, which --force cannot pass
            Update | isJust kept ->
              "\nWith this command, the first is `l4 deploy " <> Text.pack opts.file <> " --name NEW-NAME`, and the second `l4 redeploy "
                <> Text.pack opts.file <> nameFlag opts <> " --apply-to-kept-contracts`."
            -- --force cannot pass either while contracts are kept
            Update | opts.applyToKept, "Update rejected" `Text.isPrefixOf` err ->
              "\nWhile the service keeps contracts of this deployment, an update that breaks callers is not applied to it. Deploy the new rules under another name: `l4 deploy "
                <> Text.pack opts.file <> " --name NEW-NAME`."
            Update | not opts.force, "Update rejected" `Text.isPrefixOf` err ->
              "\nTo apply it anyway, run `l4 redeploy " <> Text.pack opts.file <> nameFlag opts <> " --force`."
            _ -> ""
      if opts.jsonOut
        then BSL8.putStrLn (Aeson.encode (result "rejected" ["error" Aeson..= err, "notices" Aeson..= notices, "keptContracts" Aeson..= kept]))
        else do
          note (err <> hint)
          -- a changed default is reported beside a rejection too, so the
          -- caller sees every change in the upload at once
          mapM_ note (renderDefaultNotices False (fromMaybe [] notices))
      exitFailure
    Right "accepted" ->
      if opts.jsonOut
        then BSL8.putStrLn (Aeson.encode (result "accepted" []))
        else Text.putStrLn $
          "Accepted '" <> depName <> "'"
            <> maybe "" (\j -> " (job " <> j <> ")") updateId
            <> ". Check on it with `l4 deployments`."
    Right status -> do
      deployed <- getDeployment t depName
      let meta = deployed >>= objectField "metadata"
          fns = maybe [] (mapMaybe (textField "name") . arrayField "functions") meta
          version = meta >>= textField "deploymentVersion"
          url = Text.pack (t.baseUrl <> deploymentPath t depName)
          -- The @exports the service left out because the export check refuses
          -- them (a service built before it left them out sends none), each with
          -- its file, and whether an @export whose name matches it is served,
          -- so the name still answers. The exit status stays 0: the
          -- deployment is live, with the rest of its rules.
          refused =
            [ ( n
              , fromMaybe "" (textField "file" r)
              , objectBool "nameServed" r
              , mapMaybe (\case Aeson.String s -> Just s; _ -> Nothing) (arrayValues "reasons" r) )
            | r <- maybe [] (arrayField "refusedExports") meta
            , Just n <- [textField "name" r]
            ]
      if opts.jsonOut
        then BSL8.putStrLn $ Aeson.encode $ result status
          [ "version"   Aeson..= version
          , "functions" Aeson..= fns
          , "url"       Aeson..= url
          , "notices"   Aeson..= notices
          , "keptContracts" Aeson..= kept
          , "refused"   Aeson..=
              [ Aeson.object (["name" Aeson..= n] <> ["file" Aeson..= f | not (Text.null f)] <> ["nameServed" Aeson..= True | served] <> ["reasons" Aeson..= rs])
              | (n, f, served, rs) <- refused ]
          ]
        else do
          Text.putStrLn $
            (if status == "unchanged" then "'" <> depName <> "' is already up to date" else "Deployed '" <> depName <> "'")
              <> maybe "" (\v -> " (version " <> v <> ")") version
              <> case fns of
                   [] -> "."
                   _ -> " with " <> plural (length fns) "function" <> ":"
          mapM_ (Text.putStrLn . ("  " <>)) fns
          mapM_ Text.putStrLn (renderDefaultNotices True (fromMaybe [] notices))
          mapM_ (Text.putStrLn . renderKept) kept
          unless (null refused) $ do
            Text.putStrLn $ "Left out " <> plural (length refused) "function"
              <> " that cannot be deployed (`l4 check` warns about "
              <> (if length refused == 1 then "it" else "them") <> "):"
            forM_ refused \(n, f, served, rs) -> do
              Text.putStrLn ("  " <> n <> (if Text.null f then "" else " (" <> f <> ")"))
              mapM_ (Text.putStrLn . ("    " <>)) rs
              when served $
                Text.putStrLn ("    `" <> n <> "` is still served, by an @export whose name matches it.")
          Text.putStrLn ("API: " <> url)
  where
    verb = case mode of
      Create -> "Deploying"
      Update -> "Redeploying"

nameFlag :: DeployOptions -> Text
nameFlag opts = maybe "" (\n -> " --name " <> n) opts.name

-- | The deployment name: @--name@, or the file name made safe (as the
-- extension's sidebar does). jl4-service allows @[A-Za-z0-9_-]@, ≤ 36.
deploymentName :: FilePath -> Maybe Text -> Either Text Text
deploymentName fp explicit
  | Text.null n = Left "The deployment name is empty. Pass --name."
  | Text.length n > 36 = Left ("'" <> n <> "' is longer than 36 characters. Pass a shorter --name.")
  | not (Text.all validChar n) = Left ("'" <> n <> "' may only contain letters, digits, - and _.")
  | n `elem` ["health", "deployments", "openapi.json"] = Left ("'" <> n <> "' is reserved. Pass another --name.")
  | otherwise = Right n
  where
    n = case explicit of
      Just e -> Text.strip e
      Nothing -> Text.map (\c -> if validChar c then c else '-') (Text.pack (dropExtension (takeFileName fp)))
    validChar c = isAscii c && (isAlphaNum c || c == '-' || c == '_')

-- | Check the file as @l4 check@ does, and collect it plus its transitive
-- imports as (name in the zip, contents), root first.
bundle :: FilePath -> IO [(FilePath, BSL.ByteString)]
bundle fp = do
  absFp <- makeAbsolute fp
  present <- doesFileExist absFp
  unless present $ die ("No such file: " <> Text.pack fp)
  evalConfig <- makeEvalConfig (FixedNowOpt Nothing)
  (errs, diags, (mTc, exportErrs)) <- runOneshotWithDiagnostics evalConfig absFp \nfp -> do
    let uri = normalizedFilePathToUri nfp
    _ <- Shake.addVirtualFileFromFS nfp
    exportErrs <- Shake.use Rules.ExportCheck uri
    mtc <- Shake.use Rules.SuccessfulTypeCheck uri
    pure (mtc, fromMaybe [] exportErrs)
  -- The rule of @l4 check@: the file typechecks and no blocking Error was
  -- published anywhere in its import closure. The entry file's own result can
  -- look fine when a file it imports is broken, when an IMPORT finds no module,
  -- or when imports form a cycle. A refused @export is a warning, so it does
  -- not stop the upload: jl4-service leaves it out and deploys the rest.
  tc <- case mTc of
    Just tc | tc.success, not (hasBlockingError diags) -> pure tc
    _ -> do
      putDiagnostics errs
      die (Text.pack fp <> " doesn't typecheck; fix it before deploying (see `l4 check`).")
  -- Say so before the upload, so that it is said with --no-wait too.
  let refused = filter Export.isRefusal exportErrs
  unless (null refused) $ do
    note "These rules cannot be deployed (`l4 check` warns about them):"
    forM_ refused \e -> mapM_ (note . ("  " <>)) (Export.prettyExportError e)

  let paths = absFp : mapMaybe moduleFile (drop 1 (flatten tc))
  -- A standard library the typechecker took from the copies built into l4 has
  -- no file on disk and a URI that is not a file's ('moduleFile' is Nothing),
  -- so it is not in 'paths' and is not uploaded.
  files <- fmap concat $ forM (dedupe paths) \p ->
    if isAbsolute p
      then pure . (p,) <$> BSL.readFile p
      else [] <$ note ("Skipping " <> Text.pack p <> ": not found")

  let byName = Map.fromListWith (flip (<>)) [ (takeFileName p, [p]) | (p, _) <- files ]
  case [ (n, ps) | (n, ps@(_ : _ : _)) <- Map.toList byName ] of
    [] -> pure ()
    clashes -> die $ Text.unlines $
      "These imported files share a name, but the upload is flat (as from VS Code). Rename one of each:"
        : [ "  " <> Text.pack n <> ": " <> Text.intercalate ", " (map Text.pack ps) | (n, ps) <- clashes ]
  pure [ (takeFileName p, c) | (p, c) <- files ]
  where
    moduleUri :: Rules.TypeCheckResult -> NormalizedUri
    moduleUri r = case r.module' of MkModule _ u _ -> u
    moduleFile r = fromNormalizedFilePath <$> uriToNormalizedFilePath (moduleUri r)
    -- The dependency tree visits a module once per import path; keep the
    -- first (pre-order), as the LSP's l4/getExportedFunctions does.
    flatten root = snd (go Set.empty root)
      where
        go seen r
          | moduleUri r `Set.member` seen = (seen, [])
          | otherwise =
              let step (s, acc) d = let (s', xs) = go s d in (s', acc <> xs)
                  (seenN, deps) = foldl step (Set.insert (moduleUri r) seen, []) r.dependencies
              in (seenN, r : deps)
    dedupe = go Set.empty
      where
        go _ [] = []
        go s (x : xs)
          | x `Set.member` s = go s xs
          | otherwise = x : go (Set.insert x s) xs

-- | The deployment's status (without functions), or Nothing if there's
-- no such deployment.
lookupDeployment :: Target -> Text -> IO (Maybe Aeson.Object)
lookupDeployment t depName = do
  r <- send t =<< newRequest t "GET" (deploymentPath t depName <> "?functions=none")
  if r.status == 404
    then pure Nothing
    else if isSuccess r
      then pure (Just (fromMaybe mempty (decodeObject r.body)))
      else die ("Could not look up '" <> depName <> "' in " <> t.label <> ": " <> errorMessage r)

getDeployment :: Target -> Text -> IO (Maybe Aeson.Object)
getDeployment t depName = do
  r <- send t =<< newRequest t "GET" (deploymentPath t depName)
  pure (if isSuccess r then decodeObject r.body else Nothing)

-- | What a job says beside its outcome.
data JobNotes = JobNotes
  (Maybe [Aeson.Value])  -- ^ its notices, see 'waitForJob'
  (Maybe Aeson.Object)
  -- ^ the contracts of the deployment that the service keeps and that the
  -- update puts under other rules, or would (@keptContracts@). 'Nothing' when
  -- the service did not speak of any; @--json@ has @null@ for it

noNotes :: JobNotes
noNotes = JobNotes Nothing Nothing

-- | Poll a deploy/update job until it's applied (Right) or rejected (Left),
-- with the job's notes. Its notices are the published defaults the upload
-- changed (U2 option B, 2026-11-17: reported, never blocking). 'Nothing' is a service that
-- did not say (an older one sends no @notices@ key, and a job that was not
-- polled has none to read); @Just []@ is a service that said there were none.
-- @--json@ carries the difference as @null@ and @[]@, so that a script reading
-- @.notices@ does not take "the service did not say" for "nothing changed".
waitForJob :: Target -> Text -> Text -> IO (Either Text Text, JobNotes)
waitForJob t depName job = poll \n -> do
  r <- send t =<< newRequest t "GET" (updatePath t depName job)
  if r.status == 404 && n == 0
    then Just . (, noNotes) <$> waitForDeployment t depName -- a service without job polling
    else do
      unless (isSuccess r) $ pollFailed t depName r
      let o = decodeObject r.body
          notices = case o >>= KeyMap.lookup "notices" of
            Just (Aeson.Array a) -> Just (Vector.toList a)
            _ -> Nothing
          notes = JobNotes notices (o >>= objectField "keptContracts")
      pure $ case o >>= textField "status" of
        Just "applied" -> Just (Right "deployed", notes)
        Just "rejected" -> Just (Left (fromMaybe "The update was rejected." (o >>= textField "error")), notes)
        _ -> Nothing

-- | The lines that report the changed defaults of an upload; none when there
-- are none. A notice is @{"kind":"default-changed","function":...,
-- "input":...,"old":...,"new":...}@; one of another kind, or one that does not
-- have that shape, is left out rather than guessed at. @applied@ says whether
-- the update went ahead.
renderDefaultNotices :: Bool -> [Aeson.Value] -> [Text]
renderDefaultNotices applied notices =
  case mapMaybe render notices of
    [] -> []
    ls -> heading (length ls) : ls
 where
  heading n
    | applied =
        "Changed " <> (if n == 1 then "default" else "defaults")
          <> " (reported, not blocking): a caller that leaves "
          <> (if n == 1 then "it" else "them") <> " out now gets "
          <> (if n == 1 then "the new value" else "the new values") <> "."
    | otherwise =
        "The upload also changes " <> plural n "default"
          <> " (reported, not a reason for the rejection):"
  render = \case
    Aeson.Object o
      | textField "kind" o == Just "default-changed"
      , Just fn <- textField "function" o
      , Just input <- textField "input" o
      , Just old <- KeyMap.lookup "old" o
      , Just new <- KeyMap.lookup "new" o ->
          Just ("  " <> fn <> ", input " <> input <> ": " <> showValue old <> " -> " <> showValue new)
    _ -> Nothing
  showValue = TE.decodeUtf8 . BSL.toStrict . Aeson.encode

-- | The line that names the kept contracts that an applied update put under
-- other rules. The service names the first hundred and counts them all.
renderKept :: Aeson.Object -> Text
renderKept o = case KeyMap.lookup "held" o of
  Just (Aeson.Number n) ->
    "The service keeps " <> plural (round n) "contract" <> " of this deployment, now read under the new rules, past and all: "
      <> Text.intercalate ", " names <> (if round n > length names then ", …" else "") <> "."
  _ -> "Which contracts the service keeps of this deployment is not known. Any that it keeps are now read under the new rules."
 where
  names = [ i | Aeson.String i <- arrayValues "instances" o ]

-- | Poll the deployment itself until it's ready or failed.
waitForDeployment :: Target -> Text -> IO (Either Text Text)
waitForDeployment t depName = poll \_ -> do
  r <- send t =<< newRequest t "GET" (deploymentPath t depName <> "?functions=none")
  unless (isSuccess r) $ pollFailed t depName r
  let o = decodeObject r.body
  pure $ case o >>= textField "status" of
    Just "ready" -> Just (Right "deployed")
    Just "failed" -> Just (Left ("Compilation failed: " <> fromMaybe "no details" (o >>= textField "error")))
    _ -> Nothing

-- | Call @step@ every second or two until it answers, for up to 10 minutes.
poll :: (Int -> IO (Maybe a)) -> IO a
poll step = go 0
  where
    go n
      | n >= 400 = die "Still compiling after 10 minutes. Check on it later with `l4 deployments`."
      | otherwise = step n >>= \case
          Just a -> pure a
          Nothing -> threadDelay (if n < 10 then 1000000 else 2000000) >> go (n + 1)

pollFailed :: Target -> Text -> ApiResponse -> IO a
pollFailed t depName r = die $
  "Lost track of '" <> depName <> "' in " <> t.label <> " (" <> errorMessage r <> ").\n"
    <> "The upload was accepted; check on it with `l4 deployments`."

----------------------------------------------------------------------------
-- undeploy
----------------------------------------------------------------------------

undeployCmd :: UndeployOptions -> IO ()
undeployCmd opts = do
  t <- resolveTarget opts.target
  -- No lookup first: Legalese Cloud answers lookups from a read model that
  -- can lag a minute behind a recent undeploy/redeploy of the same name,
  -- while DELETE reaches the service itself.
  unless opts.yes do
    tty <- hIsTerminalDevice stdin
    unless tty $
      die "Refusing to undeploy without confirmation. Pass --yes."
    note $ "This deletes '" <> opts.name <> "' from " <> t.label
      <> ". Anything calling it will stop working."
    Text.hPutStr stderr "Type the deployment name to confirm: "
    hFlush stderr
    answer <- try @IOException Text.getLine
    when (fmap Text.strip answer /= Right opts.name) $
      die "Not confirmed; nothing was deleted."
  r <- send t =<< newRequest t "DELETE" (deploymentPath t opts.name)
  when (r.status == 404) $
    die ("There is no deployment '" <> opts.name <> "' in " <> t.label <> ".")
  unless (isSuccess r) $
    die ("Undeploy failed: " <> errorMessage r)
  Text.putStrLn ("Undeployed '" <> opts.name <> "' from " <> t.label <> ".")

----------------------------------------------------------------------------
-- deployments
----------------------------------------------------------------------------

deploymentsCmd :: DeploymentsOptions -> IO ()
deploymentsCmd opts = do
  t <- resolveTarget opts.target
  r <- send t =<< newRequest t "GET" (listPath t)
  unless (isSuccess r) $
    die ("Could not list deployments in " <> t.label <> ": " <> errorMessage r)
  let deployments = case Aeson.decode r.body of
        Just (Aeson.Array a) -> [ o | Aeson.Object o <- Vector.toList a ]
        Just (Aeson.Object o) -> arrayField "deployments" o
        _ -> []
  if opts.jsonOut
    then BSL8.putStrLn (Aeson.encode deployments)
    else if null deployments
      then note ("No deployments in " <> t.label <> ".")
      else do
        note ("Deployments in " <> t.label <> ":")
        let row o =
              let meta = objectField "metadata" o
              in [ fromMaybe "?" (textField "id" o)
                 , fromMaybe "?" (textField "status" o)
                 , fromMaybe "" (meta >>= textField "deploymentVersion")
                 , maybe "" (Text.pack . show . length . arrayField "functions") meta
                 , oneLine (fromMaybe "" (meta >>= textField "description"))
                 ]
            rows = ["NAME", "STATUS", "VERSION", "FUNCTIONS", "DESCRIPTION"]
              : sortOn (map Text.toLower) (map row deployments)
            widths = map (maximum . map Text.length) (transposeRows rows)
            render cells = Text.stripEnd $ Text.intercalate "  " $
              zipWith (\w c -> Text.justifyLeft w ' ' c) widths cells
        mapM_ (Text.putStrLn . render) rows
  where
    transposeRows rows = foldr (zipWith (:)) (repeat []) rows
    oneLine d =
      let s = Text.unwords (Text.words d)
      in if Text.length s > 60 then Text.take 59 s <> "…" else s

----------------------------------------------------------------------------
-- JSON helpers
----------------------------------------------------------------------------

decodeObject :: BSL.ByteString -> Maybe Aeson.Object
decodeObject b = case Aeson.decode b of
  Just (Aeson.Object o) -> Just o
  _ -> Nothing

textField :: Text -> Aeson.Object -> Maybe Text
textField k o = KeyMap.lookup (Key.fromText k) o >>= \case
  Aeson.String s -> Just s
  _ -> Nothing

objectField :: Text -> Aeson.Object -> Maybe Aeson.Object
objectField k o = case KeyMap.lookup (Key.fromText k) o of
  Just (Aeson.Object x) -> Just x
  _ -> Nothing

arrayValues :: Text -> Aeson.Object -> [Aeson.Value]
arrayValues k o = case KeyMap.lookup (Key.fromText k) o of
  Just (Aeson.Array a) -> Vector.toList a
  _ -> []

-- | A boolean field, false when it is absent (as a service leaves out a flag
-- that is false) or not a boolean.
objectBool :: Text -> Aeson.Object -> Bool
objectBool k o = KeyMap.lookup (Key.fromText k) o == Just (Aeson.Bool True)

arrayField :: Text -> Aeson.Object -> [Aeson.Object]
arrayField k o = case KeyMap.lookup (Key.fromText k) o of
  Just (Aeson.Array a) -> [ x | Aeson.Object x <- Vector.toList a ]
  _ -> []

plural :: Int -> Text -> Text
plural 1 w = "1 " <> w
plural n w = Text.pack (show n) <> " " <> w <> "s"
