{-# LANGUAGE DataKinds #-}
{-# LANGUAGE ViewPatterns #-}
{-# LANGUAGE LambdaCase #-}
{-# LANGUAGE PatternSynonyms #-}

module LSP.L4.Handlers where

import Control.Concurrent (forkIO)
import Control.Concurrent.QSem (QSem, newQSem, signalQSem, waitQSem)
import Control.Exception (bracket_)
import Control.Concurrent.Strict (Chan, writeChan)
import Control.Exception.Safe (MonadCatch, MonadMask, MonadThrow, SomeException, displayException, handleAny)
import Control.Lens ((^.), (<&>))
import qualified Control.Monad.Extra as Extra
import Control.Monad.Reader (MonadReader (..))
import Control.Monad.Trans.Reader (ReaderT)
import Data.Monoid (Ap (..))
import Data.Tuple (swap)
import Control.DeepSeq (NFData)
import UnliftIO (MonadUnliftIO, atomically, evaluateDeep, STM, MonadIO(..))
import qualified StmContainers.Map as STM
import Control.Applicative
import Control.Monad.Except (runExceptT, throwError, MonadError(..), ExceptT(..))
import Control.Monad.Trans.Maybe
import qualified Control.Monad.Trans.Reader as ReaderT
import qualified Data.Aeson as Aeson
import qualified Data.Aeson.Text as Aeson
import Data.Foldable (traverse_)
import qualified Data.HashMap.Strict as HashMap
import qualified Data.List as List
import qualified Data.Map as Map
import qualified Data.Maybe as Maybe
import qualified Data.Set as Set
import Data.Text (Text)
import qualified Base.Text as Text
import qualified Data.Text.Lazy as LazyText
import qualified Data.Text.Mixed.Rope as Rope
import GHC.Generics
import GHC.TypeLits (Symbol)
import Data.Proxy (Proxy (..))
import System.FilePath (takeExtension)
import Development.IDE.Graph (Action, actionCatch)
import L4.FindReferences (lookupReference)
import LSP.L4.Base
import LSP.L4.Config
import LSP.L4.Rules hiding (Log (..))
import LSP.L4.SemanticTokens (srcPosToPosition)

import LSP.Core.FileStore hiding (Log (..))
import qualified LSP.Core.FileStore as FileStore
import LSP.Core.OfInterest hiding (Log (..))
import LSP.Core.Service hiding (Log (..))
import LSP.Core.Shake hiding (Log (..))
import qualified LSP.Core.Shake as Shake
import LSP.Core.Types.Diagnostics
import LSP.Core.Types.Location
import qualified LSP.L4.Viz.Ladder as Ladder
import qualified LSP.L4.Viz.CustomProtocol as Ladder
import LSP.L4.Viz.CustomProtocol (LadderRequestParams)
import LSP.Logger
import qualified Language.LSP.Protocol.Lens as J
import Language.LSP.Protocol.Message
import Language.LSP.Protocol.Types
import qualified Language.LSP.Protocol.Types as LSP
import Language.LSP.Server hiding (notificationHandler, requestHandler)
import qualified Language.LSP.Server as LSP
import Language.LSP.VFS (VFS)
import LSP.L4.Actions
import LSP.L4.DocumentSymbols (documentSymbols)
import LSP.L4.EmbeddedLibrary
import qualified LSP.L4.BlockingErrors as BlockingErrors
import qualified LSP.L4.Inspector as Inspector
import qualified LSP.L4.Analysis.Coverage as Coverage
import qualified LSP.L4.Analysis.Load as Load
import qualified LSP.L4.Analysis.Obligations as Obligations
import qualified LSP.L4.Analysis.Protocol as Analysis
import qualified LSP.L4.Analysis.Prove as Prove
import LSP.L4.Analysis.Report (plainStyle)
import qualified LSP.L4.Analysis.Solver as Solver
import qualified LSP.L4.Analysis.Verify as Verify
import qualified LSP.L4.DutyTree as DutyTree
import L4.EvaluateLazy (EvalConfig)
import L4.Lts.WhatIf (Trace (..), tracesOf)
import qualified L4.EvaluateLazy as EL
import qualified L4.Export as Export
import qualified L4.Export.Shape as Shape
import qualified L4.Export.Document as ExportDoc
import qualified L4.Ontology as Ontology
import qualified L4.Export.Render as ExportRender
import qualified L4.Nlg as Nlg

data ReactorMessage
  = ReactorNotification (IO ())
  | forall m . ReactorRequest (LspId m) (IO ()) (TResponseError m -> IO ())

type ReactorChan = Chan ReactorMessage

data ServerState =
  ServerState
    { reactor :: ReactorChan
    , requestReceived :: SomeLspId -> IO ()
      -- ^ note a request as received, before the reactor has it, so that a
      -- @$/cancelRequest@ for it, which can come before the reactor starts it,
      -- is not lost
    , ideState :: IdeState
    }

newtype ServerM c a = ServerM { runServerT :: ReaderT ServerState (LspT c IO) a }
  deriving (Semigroup, Monoid) via (Ap (ServerM c) a)
  -- ^ 'Ap' lifts the @'Monoid' a@ through the @'Applicative' ('ServerM' c)@
  deriving newtype (Functor, Applicative, Monad, MonadReader ServerState)
  deriving newtype (MonadLsp c, MonadCatch, MonadIO, MonadMask, MonadThrow, MonadUnliftIO)

runServerM :: ServerState -> ServerM c a -> LspM c a
runServerM st m = ReaderT.runReaderT m.runServerT st


data Log
  = LogOpenedTextDocument !Uri
  | LogModifiedTextDocument !Uri
  | LogSavedTextDocument !Uri
  | LogClosedTextDocument !Uri
  | LogFileStore FileStore.Log
  | LogMultipleDecideClauses !Uri
  | LogHandlingCustomRequest !Uri !Text          -- ^ Uri CustomMethodName
  | LogSuppliedTooManyArguments [Aeson.Value]
  | LogExecutingCommand !Text
  | LogFileCheckedFailed !Uri !Text
  | LogShake Shake.Log
  deriving (Show)

instance Pretty Log where
  pretty = \ case
    LogOpenedTextDocument uri ->  "Opened text document:" <+> pretty (getUri uri)
    LogModifiedTextDocument uri -> "Modified text document:" <+> pretty (getUri uri)
    LogSavedTextDocument uri -> "Saved text document:" <+> pretty (getUri uri)
    LogClosedTextDocument uri -> "Closed text document:" <+> pretty (getUri uri)
    LogMultipleDecideClauses uri -> "Document contains multiple decide clauses:" <+> pretty (getUri uri)
    LogSuppliedTooManyArguments args -> "Visualization command was passed too many arguments, this is a bug:" <+> pretty (Aeson.encodeToLazyText args)
    LogExecutingCommand cmd -> "Executing command:" <+> pretty cmd
    LogFileCheckedFailed uri msg -> "Could not report the check of" <+> pretty (getUri uri) <> ":" <+> pretty msg
    LogFileStore msg -> pretty msg
    LogShake msg -> pretty msg
    LogHandlingCustomRequest uri method -> "Handling custom request:" <+> pretty (getUri uri) <+> pretty method

-- ----------------------------------------------------------------------------
-- Helper Functions
-- ----------------------------------------------------------------------------

-- | Check if a URI represents an L4 file (.l4 or .jl4 extension, or no extension for in-memory models)
isL4File :: Uri -> Bool
isL4File uri = 
  let ext = takeExtension (Text.unpack $ getUri uri)
  in ext `elem` [".l4", ".jl4", ""]

-- ----------------------------------------------------------------------------
-- Reactor
-- ----------------------------------------------------------------------------

requestHandler
  :: forall (m :: Method ClientToServer Request) c .
     SMethod m
  -> (IdeState -> MessageParams m -> ServerM c (Either (TResponseError m) (MessageResult m)))
  -> Handlers (ServerM c)
requestHandler m k = LSP.requestHandler m $ \TRequestMessage{_method,_id,_params} resp -> do
  st <- (ask :: ServerM c ServerState)
  env <- LSP.getLspEnv
  let resp' :: Either (TResponseError m) (MessageResult m) -> LspM c ()
      resp' = flip (\s -> ReaderT.runReaderT s.runServerT) st . resp

  liftIO $ st.requestReceived (SomeLspId _id)
  liftIO $ writeChan st.reactor $ ReactorRequest _id (LSP.runLspT env $ resp' =<< runServerM st (k st.ideState _params)) (LSP.runLspT env . resp' . Left)

notificationHandler
  :: forall (m :: Method ClientToServer Notification) c .
     SMethod m
  -> (IdeState -> VFS -> MessageParams m -> ServerM c ())
  -> Handlers (ServerM c)
notificationHandler m k = LSP.notificationHandler m $ \TNotificationMessage{_params,_method} -> do
  st <- ask
  env <- LSP.getLspEnv
  -- Take a snapshot of the VFS state on every notification
  -- We only need to do this here because the VFS state is only updated
  -- on notifications
  vfs <- LSP.getVirtualFiles
  liftIO $ writeChan st.reactor $ ReactorNotification (LSP.runLspT env $ runServerM st $ k st.ideState vfs _params)

-- ----------------------------------------------------------------------------
-- What a check found
-- ----------------------------------------------------------------------------

-- | After a change to a document, report the check of that document and of each
-- open document that imports it, in a background thread so as not to block the
-- reactor.
--
-- The importers need this because 'LSP.L4.LanguageServer.kick' re-checks every
-- open file after any change, and their published diagnostics do follow, but
-- without it a client hears nothing else: no directive results, and no way to
-- tell that a file was checked again and nothing changed.
scheduleFileChecked :: Recorder (WithPriority Log) -> IdeState -> Uri -> ServerM Config ()
scheduleFileChecked recorder ide doc = do
  env <- LSP.getLspEnv
  liftIO $ Extra.void $ forkIO $ do
    let nuri = toNormalizedUri doc
    reportFileChecked recorder env ide doc
    importers <-
      logFileCheckedFailure recorder doc [] $
        runAction "l4/fileChecked.importers" ide do
          open <- HashMap.keys <$> getFilesOfInterestUntracked
          Extra.filterM (fmap (nuri `elem`) . BlockingErrors.importClosure) (filter (/= nuri) open)
    traverse_ (reportFileChecked recorder env ide . fromNormalizedUri) importers

-- | Wait until a document's checking and evaluation have finished, then push
-- its directive results and @l4/fileChecked@, in that order.
--
-- All of this runs in one 'Action', for two reasons. A session cannot start while
-- an action of the session before it runs, so the diagnostics read here cannot
-- be those of a newer version than the check that was waited for, which they
-- could be if they were read after 'runAction' returned. And it keeps the
-- notifications of consecutive sessions in order. An edit that cancels the
-- session runs the whole action again in the next one, so a client may hear of a
-- version twice, but it always hears.
--
-- Nothing that goes wrong before the last step may cost the client its
-- @l4/fileChecked@: a client that waits for it would hang. A rule that failed
-- is no problem, since 'use' just answers 'Nothing'. Any other exception on the
-- way to the directive results is logged here, and 'actionCatch' lets the
-- cancellation of the session through.
reportFileChecked
  :: Recorder (WithPriority Log)
  -> LSP.LanguageContextEnv Config
  -> IdeState
  -> Uri
  -> IO ()
reportFileChecked recorder env ide doc =
  logFileCheckedFailure recorder doc () $ runAction "l4/fileChecked" ide do
    actionCatch (pushDirectiveResults env doc) \(e :: SomeException) ->
      logWith recorder Error $ LogFileCheckedFailed doc (Text.pack (displayException e))
    (version, diagnostics) <- liftIO $ atomically $ getFileDiagnostics (shakeExtras ide) nuri
    liftIO $ LSP.runLspT env $
      sendNotification
        (SMethod_CustomMethod (Proxy @Inspector.FileCheckedMethodName))
        (Aeson.toJSON Inspector.FileCheckedParams
          { uri = getUri doc
          , version
          , diagnostics = map (.fdLspDiagnostic) diagnostics
          })
 where
  nuri = toNormalizedUri doc

logFileCheckedFailure :: Recorder (WithPriority Log) -> Uri -> a -> IO a -> IO a
logFileCheckedFailure recorder doc fallback =
  handleAny \e -> do
    logWith recorder Error $ LogFileCheckedFailed doc (Text.pack (displayException e))
    pure fallback

-- | Wait for evaluation to complete, then push all directive results to the
-- client as a @l4/directiveResultsUpdated@ notification.
pushDirectiveResults :: LSP.LanguageContextEnv Config -> Uri -> Action ()
pushDirectiveResults env doc = do
  let nuri = toNormalizedUri doc
  -- Wait for EvaluateLazy (also blocks on SuccessfulTypeCheck transitively).
  -- If type-checking fails, mEvalResults is Nothing and we send nothing,
  -- leaving inspector sections frozen at their last valid state (matching WASM behaviour).
  mEvalResults <- use EvaluateLazy nuri
  mTcResult    <- use SuccessfulTypeCheck nuri
  mRope        <- getFileContents nuri
  case mEvalResults of
    Nothing -> pure ()
    Just evalResults -> do
      -- `body` carries the directive's full source span (the inclusive
      -- [startLine, endLine] slice joined by '\n'), so multi-line
      -- directives stay distinguishable. Render sites truncate to one
      -- line when a header is wanted.
      let getLines startLine endLine = case mRope of
            Nothing   -> ""
            Just rope ->
              let ls = Text.lines (Rope.toText rope)
                  s  = max 1 startLine
                  e  = min (length ls) endLine
              in if s <= e
                 then Text.intercalate "\n" (take (e - s + 1) (drop (s - 1) ls))
                 else ""
          conFields    = maybe mempty (extractConstructorFieldNames . (.entityInfo)) mTcResult
          evalUpdates  = Maybe.mapMaybe (Inspector.evalDirectiveToUpdateItem conFields getLines) evalResults
          checkUpdates =
            [ Inspector.DirectiveUpdateItem
                { directiveId = Text.pack (show startLine) <> ":" <> Text.pack (show colNo)
                , prettyText  = Text.intercalate "\n" (prettyCheckErrorWithContext info)
                , success     = Just True
                , body        = getLines startLine endLine
                }
            | Just tcResult <- [mTcResult]
            , info <- checkDirectiveResults tcResult.infos
            , Just (MkSrcRange (MkSrcPos startLine colNo) (MkSrcPos endLine _) _ _) <- [rangeOf info]
            ]
      -- Rendered here, not when the message is encoded: an exception in a
      -- result would otherwise surface in the thread that writes to the client.
      params <- evaluateDeep $ Aeson.toJSON Inspector.DirectiveResultsUpdatedParams
        { uri     = getUri doc
        , results = evalUpdates <> checkUpdates
        }
      liftIO $ LSP.runLspT env $
        sendNotification (SMethod_CustomMethod (Proxy @Inspector.DirectiveResultsUpdatedMethodName)) params

-- ----------------------------------------------------------------------------
-- Handlers
-- ----------------------------------------------------------------------------

handlers :: EvalConfig -> AnalysisSlots -> Prove.ProofCache -> Recorder (WithPriority Log) -> Handlers (ServerM Config)
handlers evalConfig slots proofs recorder =
  mconcat
    [ -- We need these notifications handlers to declare that we handle these requests
      notificationHandler SMethod_Initialized $ \ide _ _ -> do
        liftIO $ shakeSessionInit (cmapWithPrio LogShake recorder) ide
    , -- Handling of the virtual file system
      notificationHandler SMethod_TextDocumentDidOpen $ \ide vfs msg -> do
        let
          doc = msg ^. J.textDocument . J.uri
          version = msg ^. J.textDocument . J.version
          nuri = toNormalizedUri doc
        -- Only process .l4 files
        Extra.when (isL4File doc) $ do
          liftIO $ do
            atomically $ updatePositionMapping ide (VersionedTextDocumentIdentifier doc version) []
            -- We don't know if the file actually exists, or if the contents match those on disk
            -- For example, vscode restores previously unsaved contents on open
            setFileModified (VFSModified vfs) ide nuri $
              addFileOfInterest ide nuri Modified{firstOpen=True}
            logWith recorder Debug $ LogOpenedTextDocument doc
          scheduleFileChecked recorder ide doc
    , notificationHandler SMethod_TextDocumentDidChange $ \ide vfs msg -> do
        let
          doc = msg ^. J.textDocument . J.uri
          nuri = toNormalizedUri doc
          version = msg ^. J.textDocument . J.version
          changes = msg ^. J.contentChanges
        -- Only process .l4 files
        Extra.when (isL4File doc) $ do
          liftIO $ do
            atomically $ updatePositionMapping ide (VersionedTextDocumentIdentifier doc version) changes
            setFileModified (VFSModified vfs) ide nuri $
              addFileOfInterest ide nuri Modified{firstOpen=False}
            logWith recorder Debug $ LogModifiedTextDocument doc
          scheduleFileChecked recorder ide doc
    , notificationHandler SMethod_TextDocumentDidSave $ \ide vfs msg -> do
        let
          doc = msg ^. J.textDocument . J.uri
          nuri = toNormalizedUri doc
        -- Only process .l4 files
        Extra.when (isL4File doc) $ do
          liftIO $ do
            setFileModified (VFSModified vfs) ide nuri $
              addFileOfInterest ide nuri OnDisk
            logWith recorder Debug $ LogSavedTextDocument doc
          scheduleFileChecked recorder ide doc
    , notificationHandler SMethod_TextDocumentDidClose $ \ide vfs msg -> liftIO $ do
        let
          doc = msg ^. J.textDocument . J.uri
          uri = toNormalizedUri doc
        let herald = "Closed text document: " <> getUri doc
        setSomethingModified (VFSModified vfs) ide (Text.unpack herald) $ do
          scheduleGarbageCollection ide
          deleteFileOfInterest ide uri
        logWith recorder Debug $ LogClosedTextDocument doc

    , notificationHandler SMethod_SetTrace $ \_ _ _msg -> do
        pure ()
    , -- Subscribe to notification changes
      notificationHandler SMethod_WorkspaceDidChangeConfiguration mempty
    , requestHandler SMethod_TextDocumentDefinition $ \ide params -> do
        let
          pos :: Position
          pos = params ^. J.position
          uri = params ^. J.textDocument . J.uri
          nuri = LSP.toNormalizedUri uri
        mTypeCheckedModule <- liftIO $ runAction "gotoDefinition" ide $
          useWithStale TypeCheck nuri
        let mloc = uncurry (gotoDefinition pos) =<< mTypeCheckedModule
        pure $ Right case mloc of
          Nothing  -> InR $ InR Null
          Just loc -> InL $ Definition (InL loc)
    , requestHandler SMethod_TextDocumentHover $ \ide params -> do
        let
          doc :: Uri
          doc = params ^. J.textDocument . J.uri
          pos :: Position
          pos = params ^. J.position
          nuri = LSP.toNormalizedUri doc
        mh <- findHover ide nuri pos
        proof <- liftIO $ proveHover slots proofs evalConfig ide nuri pos
        pure $ Right $ case withProof proof mh of
          Nothing  -> InR Null
          Just h ->   InL h
    , requestHandler SMethod_WorkspaceExecuteCommand $ \ide params -> do
        let ExecuteCommandParams _ cid xdata = params

        logWith recorder Debug $ LogExecutingCommand cid
        runExceptT case lookup cid (map swap l4CmdNames) of
          Just CmdVisualize -> do
            -- Arguments: [verDocId] (auto-refresh), [verDocId, srcPos, simplify],
            -- or [verDocId, srcPos, simplify, {"expandCalls": true}]
            -- ('decodeVisualiseArgs', 'VisualiseOptions' in LSP.L4.Actions).
            let decodeXdata
                  | Just ((Aeson.fromJSON -> Aeson.Success verTextDocId) :  args) <- xdata
                  = case decodeVisualiseArgs args of
                      Left err -> defaultResponseError err
                      Right msrcPos -> do
                        mtcRes <- liftIO $ runAction "l4.visualize" ide $ use TypeCheck $ toNormalizedUri verTextDocId._uri
                        visualise mtcRes (atomically $ getMostRecentVisualisation ide, atomically . setMostRecentVisualisation ide) verTextDocId msrcPos
                  | otherwise = defaultResponseError $ "Failed to decode request data: " <> LazyText.toStrict (Aeson.encodeToLazyText xdata)
            decodeXdata

          Just CmdStateGraph -> do
            let decodeXdata
                  | Just ((Aeson.fromJSON -> Aeson.Success verTextDocId) : [GFromJSON srcPos]) <- xdata
                  = do
                    mtcRes <- liftIO $ runAction "l4.stateGraph" ide $ use TypeCheck $ toNormalizedUri verTextDocId._uri
                    stateGraphAtPos mtcRes verTextDocId srcPos
                  | otherwise = defaultResponseError $ "Failed to decode request data: " <> LazyText.toStrict (Aeson.encodeToLazyText xdata)
            decodeXdata

          -- NOTE: certain actions reset the state of the visualisation, like clicking it away, in these
          -- cases we don't want to continue rerendering
          Just CmdResetVisualization -> do
            atomically $ clearMostRecentVisualisation ide
            pure (InR Null)
          Nothing -> defaultResponseError ("Unknown command: " <> cid)
    , requestHandler SMethod_TextDocumentCodeAction $ \ide params -> do
        let
          uri = toNormalizedUri $ params ^. J.textDocument . J.uri
          rng = params ^. J.range
        diags <- atomically $ do
          activeFileDiagnosticsInRange (shakeExtras ide) uri rng
        casDeclaration <- Extra.mapMaybeM (outOfScopeDeclarationQuickFix ide) diags
        casConfusable  <- Extra.mapMaybeM (outOfScopeConfusableQuickFix ide) diags
        let casLexFix = concatMap lexErrorCodeActions diags
            casNbsp    = Maybe.mapMaybe nbspCodeAction diags
        casStraighten <- straightenWholeFileCodeAction ide uri diags
        pure $ Right $ InL $ fmap InR $
          casDeclaration <> casConfusable <> casLexFix <> casNbsp <> casStraighten
    , requestHandler SMethod_TextDocumentSemanticTokensFull $ \ide req -> do
        let
          SemanticTokensParams _ _ doc = req
          uri = doc ^. J.uri

        tokens <- liftIO $ runAction "semanticTokens" ide $
          use GetRelSemanticTokens (toNormalizedUri uri)
        case tokens of
          Nothing -> do
            pure $
              Left $
                TResponseError
                  { _code = InL LSPErrorCodes_RequestFailed
                  , _message = "Internal error, failed to produce semantic tokens for " <> Text.textShow uri.getUri
                  , _xdata = Nothing
                  }

          Just semanticTokensData -> do
            pure $
              Right $
                InL $
                  SemanticTokens
                    { _resultId = Nothing
                    , _data_ = semanticTokensData
                    }
    , requestHandler SMethod_TextDocumentCompletion $ \ide params -> do
        let LSP.TextDocumentIdentifier uri = params ^. J.textDocument
        liftIO (runAction "completions" ide $ getUriContents $ toNormalizedUri uri) >>= \ case
          Nothing -> pure (Right (InL []))
          Just rope -> do
            (typeCheck, _positionMapping) <- liftIO $ runAction "typecheck" ide $
              useWithStale_ TypeCheck (toNormalizedUri uri)

            let items = completions rope (toNormalizedUri uri) typeCheck (params ^. J.position)

            pure (Right (InL items))
    , requestHandler SMethod_TextDocumentCodeLens $ \ide params -> do
        verTextDocId <- liftIO $ runAction "codeLens.getVersionedTextDocId" ide $
          FileStore.getVersionedTextDoc $ params ^. J.textDocument

        typeCheck <- liftIO $ runAction "typecheck" ide $
          use_ TypeCheck (toNormalizedUri verTextDocId._uri)

        let
          -- "Decision graph" above every boolean DECIDE the ladder can
          -- draw, and "Show state graph" above every regulative one; both
          -- live in "LSP.L4.Actions" so a test can call them. The two never
          -- stack (R13, LTS-VISUALISER.md §8). "Duty tree" stands above every
          -- rule that returns a contract, beside the state graph's.
          visualizeDecides :: [CodeLens] =
            decisionGraphCodeLenses verTextDocId typeCheck
              <> stateGraphCodeLenses verTextDocId typeCheck
              <> dutyTreeCodeLenses verTextDocId typeCheck

          mkRenderResultCodeLens srcPos label = CodeLens
            { _command = Just Command
              { _title = "Track result"
              , _command = "l4.renderResult"
              , _arguments = Just [Aeson.toJSON verTextDocId, Aeson.toJSON (Generically srcPos), Aeson.toJSON label]
              }
            , _range = pointRange $ srcPosToPosition srcPos
            , _data_ = Nothing
            }

          -- the #TRACEs by where they start, each with its place among them
          traces = Map.fromList
            [ (r.start, i) | (i, t) <- zip [0 ..] (tracesOf typeCheck.module'), Just r <- [rangeOfNode t.trDirective] ]

          directiveToCodeLens :: TopDecl Resolved -> [CodeLens]
          directiveToCodeLens = \case
            Directive _ d ->
              case rangeOfNode d of
                Just node ->
                  mkRenderResultCodeLens node.start (directiveLabel d)
                    : [ dutyTreeLens verTextDocId node.start Nothing (Just i) | Contract {} <- [d], Just i <- [Map.lookup node.start traces] ]
                _ -> []
            _ -> []

          -- foldTopDecls only visits the top-level section; directives can be
          -- nested inside §§ sub-sections, so we recurse through all sections.
          collectFromSection :: Section Resolved -> [CodeLens]
          collectFromSection (MkSection _ _ _ _ topDecls) = concatMap collectFromTopDecl topDecls

          collectFromTopDecl :: TopDecl Resolved -> [CodeLens]
          collectFromTopDecl td = directiveToCodeLens td ++ case td of
            Section _ s -> collectFromSection s
            _           -> []

          renderResultDirectives :: [CodeLens] =
            let MkModule _ _ section = typeCheck.module'
            in collectFromSection section

        pure (Right (InL (visualizeDecides <> renderResultDirectives)))
    , requestHandler SMethod_TextDocumentReferences $ \ide params -> do
        let doc :: Uri = params ^. J.textDocument . J.uri
            pos :: SrcPos = lspPositionToSrcPos $ params ^. J.position
            nuri :: NormalizedUri = toNormalizedUri doc

        refs <- liftIO $ runAction "getReferences" ide do
          revDeps <- use_ GetReverseDependencies nuri
          mconcat <$> uses_ GetReferences (nuri : revDeps)

        let locs = map (\range -> Location (fromNormalizedUri range.moduleUri) (srcRangeToLspRange (Just range))) $ lookupReference nuri pos refs
        pure (Right (InL locs))
    , requestHandler SMethod_TextDocumentDocumentSymbol $ \ide params -> do
        let uri = params ^. J.textDocument . J.uri
            nuri = toNormalizedUri uri

        mTypeCheck <- liftIO $ runAction "documentSymbol" ide $
          useWithStale TypeCheck nuri

        let docSymbols = case mTypeCheck of
              Nothing -> []
              Just (typeCheck, _positionMapping) -> documentSymbols typeCheck

        pure (Right (InR (InL docSymbols)))

    -- custom requests
    , requestHandler (SMethod_CustomMethod (Proxy @Ladder.EvalAppMethodName)) $ \ide params ->
        liftIO $ runVizHandlerM $ withVizRequestContext recorder (Proxy @Ladder.EvalAppMethodName) params ide $
          \evalParams tcRes recentViz -> do
            let vizConfig = Ladder.getVizConfig . (.vizState) $ recentViz
            -- A module whose imports did not all typecheck is not evaluated,
            -- as a module with errors of its own is not ('evaluable'), and the
            -- ladder is told why.
            evalDeps <- liftIO $ runAction "l4/evalApp" ide $
              use SuccessfulTypeCheck vizConfig.moduleUri >>= \case
                Just tc | not (evaluable tc) ->
                  pure (Left "A module this file imports has errors, so nothing is evaluated; the error on its IMPORT names it.")
                _ -> maybe (Left ("Failed to get evaluation dependencies for " <> (fromNormalizedUri vizConfig.moduleUri).getUri)) Right
                  <$> use (AttachCallStack [vizConfig.moduleUri] GetLazyEvaluationDependencies) vizConfig.moduleUri
            case evalDeps of
              Left why -> throwError $ TResponseError
                { _code = InR ErrorCodes_InvalidRequest
                , _message = why
                , _xdata = Nothing
                }
              Right (evalEnv, _) -> do
                result <- MkVizHandler $ evalApp evalConfig tcRes.entityInfo (evalEnv, tcRes.module') evalParams recentViz
                logWith recorder Debug $
                  LogHandlingCustomRequest evalParams.verDocId._uri
                  ("Eval result: " <> Text.textShow result)
                pure result

    , requestHandler (SMethod_CustomMethod (Proxy @Ladder.InlineExprsMethodName)) $ \ide params ->
        liftIO $ runVizHandlerM $ withVizRequestContext recorder (Proxy @Ladder.InlineExprsMethodName) params ide $
          \(ieParams :: Ladder.InlineExprsRequestParams) _tcRes recentViz ->
            MkVizHandler $
              case renderAfterInlining recentViz.vizState recentViz.decide ieParams.uniques of
                Right (postInliningDecide, vizProgramInfo, vizState, rawInfo) -> do
                  -- Update RecentlyVisualized's decide with the latest vizState and postInliningDecide,
                  -- so that they can be used for further l4/inlineExprs requests.
                  -- (The usecase here: think of a Decide with multiple inline-able Uniques,
                  -- and where user does the inlining in stages.)
                  -- IMPT: The state synchronization / managing of state (re the stuff in RecentlyVisualized etc) feels potentially complicated:
                  -- I definitely have NOT thought through it carefully.
                  liftIO $ atomically $ setMostRecentVisualisation ide $ recentViz {vizState = vizState, decide = postInliningDecide, ladderInfo = rawInfo}
                  -- Already in the atomId namespace of "Decision graph".
                  pure $ Aeson.toJSON vizProgramInfo
                Left vizError ->
                  defaultResponseError $ Text.unlines
                    [ "Could not visualize:"
                    , getUri ieParams.verDocId._uri
                    , Ladder.prettyPrintVizError vizError
                    ]

    , requestHandler (SMethod_CustomMethod (Proxy @Ladder.QueryPlanMethodName)) $ \ide params ->
        liftIO $ runVizHandlerM $ withVizRequestContext recorder (Proxy @Ladder.QueryPlanMethodName) params ide $
          \(qpParams :: Ladder.QueryPlanRequestParams) _tcRes recentViz -> do
            -- A rule that may refuse to answer gets no plan: the answer is the
            -- decline decided when its decision graph was drawn ('drawnDecline').
            -- Any other is planned from the ladder last drawn, not drawn again
            -- (see 'queryPlanForRecent').
            let result = case recentViz.decline of
                  Just declined -> Aeson.toJSON declined
                  Nothing -> Aeson.toJSON (queryPlanForRecent recentViz qpParams.fnName (Map.toList qpParams.bindings))
            MkVizHandler $ do
              logWith recorder Debug $
                LogHandlingCustomRequest qpParams.verDocId._uri
                  ("Query plan for: " <> qpParams.fnName)
              pure result

    , requestHandler (SMethod_CustomMethod (Proxy @Inspector.EvalDirectiveResultMethodName)) $ \ide params -> do
        let parseParams :: Aeson.Value -> Maybe Inspector.EvalDirectiveResultParams
            parseParams v = case Aeson.fromJSON v of
              Aeson.Success p -> Just p
              _               -> Nothing

        case parseParams params of
          Nothing -> pure $ Left $ TResponseError
            { _code = InR ErrorCodes_InvalidParams
            , _message = "Failed to parse evalDirectiveResult params"
            , _xdata = Nothing
            }
          Just reqParams -> do
            let nuri = toNormalizedUri reqParams.verDocId._uri
                targetPos = reqParams.srcPos

            (mResults, mTcResult') <- liftIO $ runAction "l4/evalDirectiveResult" ide $ do
              mEval <- use EvaluateLazy nuri
              mTc   <- use SuccessfulTypeCheck nuri
              pure (mEval, mTc)

            case mResults of
              Nothing -> pure $ Left $ TResponseError
                { _code = InR ErrorCodes_InvalidRequest
                , _message = "No evaluation results available"
                , _xdata = Nothing
                }
              Just results -> do
                let conFields = maybe mempty (extractConstructorFieldNames . (.entityInfo)) mTcResult'
                    matchesPos (EL.MkEvalDirectiveResult rng _ _ _ _ _ _ _) = fmap (.start) rng == Just targetPos
                    matchingResult = List.find matchesPos results
                case matchingResult of
                  Just evalRes@(EL.MkEvalDirectiveResult (Just rng) _ _ _ _ _ _ _) ->
                    pure $ Right $ Aeson.toJSON $
                      Inspector.evalDirectiveToResult conFields reqParams.directiveType rng evalRes
                  Just _ -> pure $ Left $ TResponseError
                    { _code = InR ErrorCodes_InvalidRequest
                    , _message = "Directive result at the given position has no source range"
                    , _xdata = Nothing
                    }
                  Nothing | reqParams.directiveType == "#CHECK" -> do
                    -- #CHECK results come from the type checker (CheckInfo), not the evaluator.
                    -- Look for a CheckInfo item on the same line as the target position.
                    mTcResult <- liftIO $ runAction "l4/evalDirectiveResult/#CHECK" ide $
                      use SuccessfulTypeCheck nuri
                    case mTcResult of
                      Nothing -> pure $ Left $ TResponseError
                        { _code = InR ErrorCodes_InvalidRequest
                        , _message = "No type check result available for #CHECK"
                        , _xdata = Nothing
                        }
                      Just tcResult ->
                        let matchesCheckPos err = fmap (.start) (rangeOf err) == Just targetPos
                            mInfo = List.find matchesCheckPos (checkDirectiveResults tcResult.infos)
                        in case mInfo of
                          Nothing -> pure $ Left $ TResponseError
                            { _code = InR ErrorCodes_InvalidRequest
                            , _message = "No #CHECK result found at the given position"
                            , _xdata = Nothing
                            }
                          Just info -> case rangeOf info of
                            Nothing -> pure $ Left $ TResponseError
                              { _code = InR ErrorCodes_InvalidRequest
                              , _message = "#CHECK result at the given position has no source range"
                              , _xdata = Nothing
                              }
                            Just rng ->
                              pure $ Right $ Aeson.toJSON $ Inspector.DirectiveResult
                                { directiveType = "#CHECK"
                                , prettyText = Text.intercalate "\n" (prettyCheckErrorWithContext info)
                                , success = Just True
                                , structuredValue = Nothing
                                , range = rng
                                }
                  Nothing -> pure $ Left $ TResponseError
                    { _code = InR ErrorCodes_InvalidRequest
                    , _message = "No directive result found at the given position"
                    , _xdata = Nothing
                    }

    , requestHandler (SMethod_CustomMethod (Proxy @EmbeddedLibraryMethodName)) $ \_ide params ->
        pure case Aeson.fromJSON params of
          Aeson.Error err -> Left $ TResponseError
            { _code = InR ErrorCodes_InvalidParams
            , _message = "Failed to parse l4/embeddedLibrary params: " <> Text.pack err
            , _xdata = Nothing
            }
          Aeson.Success reqParams -> case embeddedLibraryResponse reqParams of
            Nothing -> Left $ TResponseError
              { _code = InR ErrorCodes_InvalidParams
              , _message = "Not an embedded library: " <> reqParams.uri
              , _xdata = Nothing
              }
            Just response -> Right $ Aeson.toJSON response
    , requestHandler (SMethod_CustomMethod (Proxy @Inspector.GetExportedFunctionsMethodName)) $ \_ide params -> do
        let parseParams :: Aeson.Value -> Maybe Inspector.GetExportedFunctionsParams
            parseParams v = case Aeson.fromJSON v of
              Aeson.Success p -> Just p
              _               -> Nothing

        case parseParams params of
          Nothing -> pure $ Left $ TResponseError
            { _code = InR ErrorCodes_InvalidParams
            , _message = "Failed to parse getExportedFunctions params"
            , _xdata = Nothing
            }
          Just reqParams -> do
            let nuri = toNormalizedUri reqParams.verDocId._uri

            -- ExportCheck is run here too, so that its diagnostics are among
            -- the ones read below whether or not the editor has kicked it yet.
            (mTcResult, closure) <- liftIO $ runAction "l4/getExportedFunctions" _ide $
              (,) <$> use TypeCheck nuri
                  <*> BlockingErrors.importClosure nuri
                  <* use ExportCheck nuri
            -- Read after the action: the rules it ran have published their
            -- diagnostics for every file in the closure by now.
            diags <- liftIO $ atomically $ getDiagnostics _ide
            let
                diagErrors =
                  [ Inspector.BlockingError
                      { uri = getUri (fromNormalizedUri fd.fdFilePath)
                      , line = fromIntegral fd.fdLspDiagnostic._range._start._line + 1
                      , message = Text.strip fd.fdLspDiagnostic._message
                      }
                  -- The engine's own errors (a raw exception, or "depends on
                  -- itself", which an IMPORT that finds no module also
                  -- causes) say less than the parser's and the typechecker's,
                  -- so they go last.
                  | fd <- uncurry (<>) $ List.partition
                      (\fd -> fd.fdLspDiagnostic._source `notElem` [Just "jl4", Just "compiler"])
                      (BlockingErrors.blockingErrorsIn closure diags)
                  ]
                -- A diagnostic is stored once per rule that published it, and
                -- a typecheck runs once per import path that reaches it.
                blockingErrors = List.nub diagErrors

            case mTcResult of
              -- The file does not parse, or is on a ring of imports: nothing
              -- to export, and that error is the reason Deploy is off.
              Nothing -> pure $ Right $ Aeson.toJSON Inspector.GetExportedFunctionsResponse
                { functions = []
                , importedFiles = []
                , blockingErrors
                }
              Just tcResult -> do
                let -- `tc.dependencies` is the transitive-import *tree*, so a
                    -- module reachable via more than one path (a diamond import
                    -- graph: here safe-obligations → safe-governance → safe-core,
                    -- with safe-core also pulled in elsewhere) is otherwise
                    -- walked once per path, duplicating its declares, exports
                    -- and import URIs. Flatten the tree to each module exactly
                    -- once, deduping by module URI — NOT by function name: L4
                    -- permits distinct functions to share a name, so name-based
                    -- dedup would wrongly collapse two different exports.
                    moduleUri tc = case tc.module' of MkModule _ u _ -> u
                    -- Pre-order walk (root first, then deps in import order),
                    -- skipping any module URI already visited.
                    flatten seen tc
                      | moduleUri tc `Set.member` seen = (seen, [])
                      | otherwise =
                          let seen0 = Set.insert (moduleUri tc) seen
                              visitDep (s, acc) d =
                                let (s', xs) = flatten s d in (s', acc <> xs)
                              (seenN, deps) =
                                List.foldl' visitDep (seen0, []) tc.dependencies
                          in (seenN, tc : deps)
                    uniqueTcs = snd (flatten Set.empty tcResult)
                    -- An @export that cannot be published ("L4.Export".'Export.checkExports',
                    -- the same check as the editor's diagnostics with the source
                    -- "export") is left out of the list.
                    shapeDeclares = foldMap (Shape.moduleDeclares . (.module')) uniqueTcs
                    summaries =
                      concatMap
                        (\tc ->
                          let env = Shape.shapeEnvFromDeclares shapeDeclares tc.entityInfo
                              exportErrs = Export.checkExports env (map (.module') uniqueTcs) tc.module'
                          in map (Inspector.exportedFunctionToSummary env)
                               ( Export.withoutRefused exportErrs
                               $ Export.enrichReturnTypes tc.entityInfo
                               $ Export.getExportedFunctions tc.module' ))
                        uniqueTcs
                    -- importUris excludes the root module (head of uniqueTcs).
                    importUris =
                      map (getUri . fromNormalizedUri . moduleUri)
                        (drop 1 uniqueTcs)
                    response = Inspector.GetExportedFunctionsResponse
                      { functions = summaries
                      , importedFiles = importUris
                      , blockingErrors
                      }
                pure $ Right $ Aeson.toJSON response
    , requestHandler (SMethod_CustomMethod (Proxy @Ladder.ExportDocumentMethodName)) $ \_ide params -> do
        let parseParams :: Aeson.Value -> Maybe Ladder.ExportDocumentParams
            parseParams v = case Aeson.fromJSON v of
              Aeson.Success p -> Just p
              _               -> Nothing
        case parseParams params of
          Nothing -> pure $ Left $ TResponseError
            { _code = InR ErrorCodes_InvalidParams
            , _message = "Failed to parse exportDocument params"
            , _xdata = Nothing }
          Just reqParams -> do
            let nuri = toNormalizedUri reqParams.verDocId._uri
            -- The token stream alongside the type-check result, for the same
            -- reason `l4 render` reads it: the document's language — the HTML
            -- wrapper's @lang@, and the AKN Expression FRBR URIs — comes from the
            -- module's declared @\@lang@, which lives in the tokens, unless the
            -- request names one (@lang@, which the Render tab's language picker
            -- sets, as @--lang@ does for the CLI).
            (mTc, mToks) <- liftIO $ runAction "l4/exportDocument" _ide $
              (,) <$> use TypeCheck nuri <*> use GetLexTokens nuri
            case mTc of
              Nothing -> pure $ Left $ TResponseError
                { _code = InR ErrorCodes_InvalidRequest
                , _message = "No type check result available"
                , _xdata = Nothing }
              Just tcResult -> do
                let -- An unticked import is hidden, not dropped: it stays in the
                    -- dependency list, so the main document's rules keep reading
                    -- its @nlg sentences and its records, as they do in `l4 render`.
                    -- Only its own text is left out, and references to it read as
                    -- plain prose names.
                    hidden = Map.fromList
                      [ (toNormalizedUri (Uri u), ExportDoc.Hidden) | u <- reqParams.excludeModules ]
                    rawDeps = drop 1 (flattenExportModules tcResult)
                    declaredLang =
                      Maybe.fromMaybe defaultModuleLang (declaredModuleLang . fst =<< mToks)
                    requestedLang = MkLangTag <$> reqParams.lang
                    (docLang, _unsupported) =
                      Nlg.documentLanguage declaredLang requestedLang (tcResult.module' : rawDeps)
                    ecfg = ExportDoc.defaultExportConfig
                      { ExportDoc.dropUnused = not reqParams.includeUnused
                      , ExportDoc.moduleDispositions = hidden
                      , ExportDoc.mixfixHeadings =
                          ExportDoc.mixfixHeadingsFromRegistry tcResult.mixfixRegistry
                      , ExportDoc.mixfixPatterns =
                          ExportDoc.mixfixPatternsFromRegistry tcResult.mixfixRegistry
                        -- The words THIS file chooses for its modals (@\@modals@),
                        -- read off its own token stream as `l4 render` does, so a
                        -- module it imports cannot change them.
                      , ExportDoc.modalWords =
                          maybe noModalWords (declaredModalWords . fst) mToks
                      }
                    rcfg = ExportRender.MkRenderConfig
                             { ExportRender.numberSections = reqParams.numberSections
                             , ExportRender.numberClauses = reqParams.numberClauses
                             , ExportRender.toc = reqParams.toc
                             , ExportRender.sourceLinks = maybe mempty (ExportRender.sourceLinksFrom . fst) mToks
                             , ExportRender.docLang = docLang }
                    -- The same preparation as `l4 render`: a herald written after a
                    -- rule's last input is moved onto the rule, then the language
                    -- is chosen, in the imports too.
                    (docModule, docDeps) = Nlg.prepareModules requestedLang tcResult.module' rawDeps
                    doc = ExportDoc.buildDocument ecfg docModule docDeps
                    -- What the Render tab offers to switch to: the languages
                    -- of the file's own wordings, not of its imports, whose
                    -- English would otherwise be offered for every file.
                    languages = Nlg.moduleLanguages declaredLang tcResult.module'
                    langText (MkLangTag t) = t
                    content = case reqParams.format of
                      "text" -> ExportRender.renderText rcfg doc
                      "akn"  -> ExportRender.renderAkn rcfg doc
                      "json" -> ""
                      _      -> ExportRender.renderHtml rcfg doc
                pure $ Right $ Aeson.object
                  [ "format"    Aeson..= reqParams.format
                  , "content"   Aeson..= content
                  , "ir"        Aeson..= doc
                  , "languages" Aeson..= map langText languages
                  , "lang"      Aeson..= langText docLang
                  ]
    , requestHandler (SMethod_CustomMethod (Proxy @Ladder.ExportPlanMethodName)) $ \_ide params -> do
        let parseParams :: Aeson.Value -> Maybe Ladder.ExportPlanParams
            parseParams v = case Aeson.fromJSON v of
              Aeson.Success p -> Just p
              _               -> Nothing
        case parseParams params of
          Nothing -> pure $ Left $ TResponseError
            { _code = InR ErrorCodes_InvalidParams
            , _message = "Failed to parse exportPlan params"
            , _xdata = Nothing }
          Just reqParams -> do
            let nuri = toNormalizedUri reqParams.verDocId._uri
            mTc <- liftIO $ runAction "l4/exportPlan" _ide $ use TypeCheck nuri
            case mTc of
              Nothing -> pure $ Left $ TResponseError
                { _code = InR ErrorCodes_InvalidRequest
                , _message = "No type check result available"
                , _xdata = Nothing }
              Just tcResult -> do
                let deps = drop 1 (flattenExportModules tcResult)
                    (planModule, planDeps) = Nlg.prepareModules Nothing tcResult.module' deps
                    plan = ExportDoc.buildPlan ExportDoc.defaultExportConfig planModule planDeps
                pure $ Right $ Aeson.toJSON plan
      -- The Ontology view: the file's types and the actors of its PARTY clauses,
      -- with the files it imports. A file with errors still answers, with what
      -- checked (@ok@ false), so the view can say so and keep its last picture.
    , requestHandler (SMethod_CustomMethod (Proxy @Ladder.OntologyMethodName)) $ \_ide params -> do
        case Aeson.fromJSON params of
          Aeson.Error _ -> pure $ Left $ TResponseError
            { _code = InR ErrorCodes_InvalidParams
            , _message = "Failed to parse ontology params"
            , _xdata = Nothing }
          Aeson.Success (reqParams :: Ladder.OntologyParams) -> do
            let nuri = toNormalizedUri reqParams.verDocId._uri
            mTc <- liftIO $ runAction "l4/ontology" _ide $ use TypeCheck nuri
            case mTc of
              Nothing -> pure $ Left $ TResponseError
                { _code = InR ErrorCodes_InvalidRequest
                , _message = "No type check result available"
                , _xdata = Nothing }
              Just tcResult -> pure $ Right $ Aeson.object
                [ "ok"       Aeson..= tcResult.success
                , "ontology" Aeson..= Ontology.extractOntology (ontologyModules tcResult)
                ]
      -- The analyses of `l4 verify`, `l4 coverage`, `l4 prove` and `l4 lts`, on
      -- the file as this server has it. Each is called on purpose, never on an
      -- edit: what it finds is a question about the rules, often about the text
      -- they formalize, for the reader to weigh (see "LSP.L4.Analysis.Protocol").
    , requestHandler (SMethod_CustomMethod (Proxy @Analysis.VerifyMethodName)) $ \ide params ->
        analysisRequest slots Analysis.verifyConfigFrom params \(p :: Analysis.VerifyParams) cfg -> do
          let nuri = toNormalizedUri p.textDocument._uri
          (mTc, mToks) <- runAction "l4/verify" ide $
            (,) <$> use TypeCheck nuri <*> use GetLexTokens nuri
          case mTc of
            Just tc -> case Verify.unknownDecisions cfg tc of
              [] -> Solver.lookForZ3 >>= \case
                Left why -> pure (Left (Failed why))
                Right msolver -> do
                  r <- Verify.verifyModule cfg msolver (snd <$> mToks) tc
                  let file = uriLabel nuri
                  pure (Right (Analysis.AnalysisResult (Verify.verifyJson file r) (Verify.verifyText plainStyle file r)))
              unknown -> pure (Left (BadParams (noDecisionNamed unknown)))
            Nothing -> pure (Left (NotRead "verified"))
    , requestHandler (SMethod_CustomMethod (Proxy @Analysis.CoverageMethodName)) $ \ide params ->
        analysisRequest slots Analysis.coverageConfigFrom params \(p :: Analysis.CoverageParams) cfg -> do
          let nuri = toNormalizedUri p.textDocument._uri
          (mLoaded, mToks) <- runAction "l4/coverage" ide $
            (,) <$> Load.load safely nuri <*> use GetLexTokens nuri
          case mLoaded of
            Just loaded -> case Coverage.unknownCoverDecisions cfg loaded of
              [] -> Solver.lookForZ3 >>= \case
                Left why -> pure (Left (Failed why))
                Right msolver -> do
                  r <- Coverage.coverModule cfg Coverage.CoverageInputs
                    { evalConfig = safely
                    , loaded = loaded
                    , solver = msolver
                    , source = snd <$> mToks
                    }
                  let file = uriLabel nuri
                  pure (Right (Analysis.AnalysisResult (Coverage.coverageJson file r) (Coverage.coverageText plainStyle file r)))
              unknown -> pure (Left (BadParams (noDecisionNamed unknown)))
            Nothing -> pure (Left (NotRead "covered"))
    , requestHandler (SMethod_CustomMethod (Proxy @Analysis.ProveMethodName)) $ \ide params ->
        analysisRequest slots Analysis.proveConfigFrom params \(p :: Analysis.ProveParams) cfg -> do
          let nuri = toNormalizedUri p.textDocument._uri
          (mLoaded, mToks) <- runAction "l4/prove" ide $
            (,) <$> Load.load safely nuri <*> use GetLexTokens nuri
          case mLoaded of
            Just loaded -> do
              r <- Prove.proveModule cfg Prove.ProveInputs
                { evalConfig = safely, loaded = loaded, source = snd <$> mToks }
              let file = uriLabel nuri
              pure case r of
                Left why -> Left (Failed why)
                Right rep -> Right (Analysis.AnalysisResult (Prove.proveJson file rep) (Prove.proveText plainStyle file rep))
            Nothing -> pure (Left (NotRead "proved"))
      -- A contract is run once more for every act and deadline tried, so an
      -- outbound call in it would be made as often: safe mode makes none.
    , requestHandler (SMethod_CustomMethod (Proxy @Analysis.ObligationsMethodName)) $ \ide params ->
        analysisRequest slots Analysis.obligationsConfigFrom params \(p :: Analysis.ObligationsParams) cfg -> do
          mLoaded <- runAction "l4/obligations" ide $
            Load.load safely (toNormalizedUri p.textDocument._uri)
          case mLoaded of
            Just loaded | Just why <- Obligations.obligationsRefusal loaded -> pure (Left (Failed why))
            Just loaded -> Obligations.listObligations cfg safely loaded <&> \case
              Left why -> Left (BadParams why)
              Right r -> Right (Analysis.AnalysisResult (Obligations.obligationsJson r) (Obligations.obligationsText r))
            Nothing -> pure (Left (NotRead "listed"))
      -- The editor's: the Duty tree view, of a contract rule or a #TRACE. The
      -- #TRACE is run again for each of its events, so safe mode here too.
    , requestHandler (SMethod_CustomMethod (Proxy @DutyTree.DutyTreeMethodName)) $ \ide params ->
        analysisRequest slots Right params \(p :: DutyTree.DutyTreeParams) _ -> do
          let nuri = toNormalizedUri p.textDocument._uri
          (mLoaded, version) <- runAction "l4/dutyTree" ide $
            (,) <$> Load.load safely nuri <*> FileStore.getVersionedTextDoc p.textDocument
          case mLoaded of
            Just loaded -> DutyTree.dutyTree safely version loaded p <&> \case
              Left (DutyTree.Unread why) -> Left (ForNow why)
              Left (DutyTree.Refused why) -> Left (Failed why)
              Right tree -> Right tree
            Nothing -> pure (Left (ForNow (notRead "drawn")))
      -- The editor's: the Inspector re-proves an #ASSERT it tracks after an
      -- edit, while it is on screen, and cancels a proof an edit has made
      -- out of date.
    , requestHandler (SMethod_CustomMethod (Proxy @Analysis.ProveAssertionMethodName)) $ \ide params ->
        case Aeson.fromJSON params of
          Aeson.Error why -> pure (Left (TResponseError (InR ErrorCodes_InvalidParams) (Text.pack why) Nothing))
          Aeson.Success (p :: Analysis.ProveAssertionParams) -> do
            let nuri = toNormalizedUri p.textDocument._uri
                cfg = Prove.trackedProveConfig
            found <- liftIO $ proveAssertionWith slots proofs evalConfig ide nuri cfg (\r -> r.start == p.srcPos)
            pure $ Right case found of
              Nothing -> Aeson.Null
              Just (r, v, asked) -> Aeson.toJSON Analysis.ProveAssertionResult
                { verdict = Prove.verdictWord v
                , text = Prove.proofNote "The Inspector" cfg v asked
                , range = r
                }
    ]
 where
  -- An analysis must not act on the world: FETCH and POST make no request.
  safely = evalConfig { EL.safeMode = True }

-- | Why an analysis request has no report.
data AnalysisFailure
  = BadParams Text
    -- ^ a parameter the command would refuse as an option, or a decision the
    -- file does not have
  | NotRead Text
    -- ^ the file cannot be read as L4 at all; what was not done
  | Failed Text
    -- ^ the analysis could not run, such as a solver that cannot be used
  | ForNow Text
    -- ^ the file may be half typed, and this says nothing of what it will be:
    -- a view may leave what it showed before. The error's data is
    -- @{"unread": true}@, which is how the view knows.

-- | How many analyses may run at once (@jl4-lsp --max-analyses@). Each holds
-- a slot from loading its file to its report; a request that finds none free
-- waits for one, in the order the requests came, and can be cancelled while it
-- waits. A slot is given back however its analysis ends, cancelled included.
newtype AnalysisSlots = AnalysisSlots QSem

newAnalysisSlots :: Int -> IO AnalysisSlots
newAnalysisSlots n = AnalysisSlots <$> newQSem (max 1 n)

withAnalysisSlot :: AnalysisSlots -> IO a -> IO a
withAnalysisSlot (AnalysisSlots q) = bracket_ (waitQSem q) (signalQSem q)

-- | One analysis request: its parameters read and held to the command's
-- bounds, then, in one of the 'AnalysisSlots', the analysis. Parameters it
-- cannot use are refused at once, without waiting for a slot. The analysis
-- loads what it reads in the build graph only once it has its slot, so that it
-- reads the file as it is then, and runs on this request's own thread (each
-- request has one): a long run holds up no other request, and cancelling the
-- request stops it, solver and all.
--
-- The result is computed in full before the slot is given back. An analysis
-- that hands back a report still to be worked out (@l4/verify@'s is pure) would
-- otherwise do its work after the request had returned: while the answer is
-- encoded, on the thread that sends every message to the client, holding up
-- all of them, out of reach of a cancel, and holding no slot.
analysisRequest
  :: forall p cfg r (m :: Method ClientToServer Request) c. (Aeson.FromJSON p, Aeson.ToJSON r, NFData r, MessageResult m ~ Aeson.Value, ErrorData m ~ Aeson.Value)
  => AnalysisSlots
  -> (p -> Either Text cfg)
  -> Aeson.Value
  -> (p -> cfg -> IO (Either AnalysisFailure r))
  -> ServerM c (Either (TResponseError m) Aeson.Value)
analysisRequest slots toConfig params run = case Aeson.fromJSON params of
  Aeson.Error why -> pure (Left (failure (BadParams (Text.pack why))))
  Aeson.Success p -> case toConfig p of
    Left why -> pure (Left (failure (BadParams why)))
    Right cfg -> liftIO (withAnalysisSlot slots (run p cfg >>= traverse evaluateDeep)) >>= \case
      Left why -> pure (Left (failure why))
      Right result -> pure (Right (Aeson.toJSON result))
 where
  failure = \case
    BadParams why -> TResponseError (InR ErrorCodes_InvalidParams) why Nothing
    NotRead what -> TResponseError (InL LSPErrorCodes_RequestFailed) (notRead what) Nothing
    Failed why -> TResponseError (InL LSPErrorCodes_RequestFailed) why Nothing
    ForNow why -> TResponseError (InL LSPErrorCodes_RequestFailed) why (Just (Aeson.object ["unread" Aeson..= True]))

-- | That a file cannot be read as L4 at all, and what was not done for it.
notRead :: Text -> Text
notRead what = "the file cannot be read as L4, so nothing was " <> what <> ": fix its first error, and ask again"

noDecisionNamed :: [Text] -> Text
noDecisionNamed names = "no decision named " <> Text.intercalate ", " names

-- | A file as an analysis report names it.
uriLabel :: NormalizedUri -> Text
uriLabel = getUri . fromNormalizedUri

-- | Flatten the transitive-import tree to each module exactly once (root
-- first), deduping by module URI — the shape 'L4.Export.Document.buildDocument'
-- expects.
flattenExportModules :: TypeCheckResult -> [Module Resolved]
flattenExportModules root = map (.module') (snd (go Set.empty root))
 where
  muri tc = case tc.module' of MkModule _ u _ -> u
  go seen tc
    | muri tc `Set.member` seen = (seen, [])
    | otherwise =
        let seen0 = Set.insert (muri tc) seen
            (seenN, deps) =
              List.foldl' (\(s, acc) d -> let (s', xs) = go s d in (s', acc <> xs)) (seen0, []) tc.dependencies
        in (seenN, tc : deps)

activeFileDiagnosticsInRange :: ShakeExtras -> NormalizedUri -> Range -> STM [FileDiagnostic]
activeFileDiagnosticsInRange extras nfu rng = do
  mDiags <- STM.lookup nfu (publishedDiagnostics extras)
  pure
    [ diag
    | Just diags <- [mDiags]
    , diag <- diags
    , rangesOverlap rng (diag ^. fdLspDiagnosticL . J.range)
    ]

-- ----------------------------------------------------------------------------
-- LSP Hover
-- ----------------------------------------------------------------------------

findHover :: IdeState -> NormalizedUri -> Position -> ServerM Config (Maybe Hover)
findHover ide fileUri pos = runMaybeT $ refHover <|> tyHover
  where
  refHover = do
    refs <- MaybeT $ liftIO $ runAction "refHover" ide $
      use ResolveReferenceAnnotations fileUri
    hoistMaybe $ referenceHover pos refs

  tyHover = do
    (m, positionMapping) <- MaybeT $ liftIO $ runAction "typeHover" ide $
      useWithStale TypeCheck fileUri

    hoistMaybe $ typeHover pos fileUri m positionMapping

-- | On an @#ASSERT@ that reads an ASSUME, the verdict of @l4 prove@ on it,
-- asked with 'Prove.hoverProveConfig' (a few seconds for all of it) in an analysis
-- slot, so that hovers start no more solvers at once than the analyses may.
-- Only a hover asks; nothing is proved on an edit. Moving the pointer away
-- cancels the hover, and with it the solver. 'Nothing' anywhere else, and
-- for a file that does not check, whose errors are what it shows.
proveHover :: AnalysisSlots -> Prove.ProofCache -> EvalConfig -> IdeState -> NormalizedUri -> Position -> IO (Maybe (Text, Range))
proveHover slots proofs evalConfig ide nuri pos = do
  let at = lspPositionToSrcPos pos
      cfg = Prove.hoverProveConfig
  found <- proveAssertionWith slots proofs evalConfig ide nuri cfg (inRange at)
  pure $ flip fmap found \(r, v, asked) ->
    (Prove.hoverText cfg v asked, srcRangeToLspRange (Just r))

-- | The verdict on the first @#ASSERT@ in the file whose range passes the
-- test, as 'Prove.proveOne' gives it, proved in an analysis slot. 'Nothing'
-- when there is none, when the evaluator decides it, or when the file, or a
-- file it imports, does not check. It looks for the @#ASSERT@ in the checked
-- module before loading anything more.
proveAssertionWith
  :: AnalysisSlots -> Prove.ProofCache -> EvalConfig -> IdeState -> NormalizedUri
  -> Prove.ProveConfig -> (SrcRange -> Bool)
  -> IO (Maybe (SrcRange, Prove.Verdict, Maybe Prove.Asked))
proveAssertionWith slots proofs evalConfig ide nuri cfg at = do
  mtc <- runAction "prove.assert" ide $ use SuccessfulTypeCheck nuri
  case mtc of
    Just tc | tc.success, tc.importsOk, Prove.hasAssertion tc at -> do
      (mLoaded, mToks) <- runAction "prove.one" ide $
        (,) <$> Load.load safely nuri <*> use GetLexTokens nuri
      case mLoaded of
        Nothing -> pure Nothing
        Just loaded ->
          -- what the verdict says is worked out here, in the slot, not while
          -- the answer is sent (see 'analysisRequest')
          withAnalysisSlot slots $ traverse settled =<< Prove.proveOne proofs cfg Prove.ProveInputs
            { evalConfig = safely, loaded = loaded, source = snd <$> mToks } at
    _ -> pure Nothing
 where
  safely = evalConfig { EL.safeMode = True }
  settled found@(_, v, asked) = found <$ evaluateDeep (Prove.proofNote "" cfg v asked)

-- | A hover with the proof's verdict on top, over what the hover said already.
withProof :: Maybe (Text, Range) -> Maybe Hover -> Maybe Hover
withProof Nothing mh = mh
withProof (Just (t, r)) mh = Just case mh of
  Just (Hover (InL (MarkupContent kind said)) hr) -> Hover (InL (MarkupContent kind (t <> "\n\n---\n\n" <> said))) hr
  _ -> Hover (InL (MarkupContent MarkupKind_Markdown t)) (Just r)

-- ----------------------------------------------------------------------------
-- LSP Code Actions
-- ----------------------------------------------------------------------------

-- | The out-of-scope quick fix: for a name no definition supplies, declare
-- it — a term as a @GIVEN@ of the nearest @§@ heading or of the enclosing
-- rule, a type as a bodiless @DECLARE@ above the declaration that uses it.
-- The edit is computed by 'outOfScopeFix' in "LSP.L4.Actions", where it is
-- testable without an IDE; this handler only fetches the checked module and
-- its tokens and wraps the result as a 'CodeAction'. (Before 2026-09-06 it
-- inserted an @ASSUME@, and was named @outOfScopeAssumeQuickFix@ until
-- 2026-10-07; until then, too, a type got the term's @GIVEN@.)
outOfScopeDeclarationQuickFix :: IdeState -> FileDiagnostic -> ServerM Config (Maybe CodeAction)
outOfScopeDeclarationQuickFix ide fd = case fd ^. messageOfL @CheckErrorWithContext of
  Nothing -> pure Nothing
  Just ctx -> case ctx.kind of
    OutOfScopeError name ty -> do
      mInputs <- liftIO $ runAction "codeAction.outOfScope" ide $ do
        mTypeCheck <- use TypeCheck nuri
        mLex       <- use GetLexTokens nuri
        pure ((,) <$> mTypeCheck <*> mLex)
      pure $ do
        (typeCheck, (tokens, _)) <- mInputs
        fix <- outOfScopeFix tokens typeCheck.module' name ty
        Just $ CodeAction
          { _title = fix.title
          , _kind = Just CodeActionKind_QuickFix
          , _diagnostics = Just [fd ^. fdLspDiagnosticL]
          , _isPreferred = Nothing
          , _disabled = Nothing
          , _edit = Just WorkspaceEdit
            { _changeAnnotations = Nothing
            , _documentChanges = Nothing
            , _changes = Just $ Map.singleton uri [fix.edit]
            }
          , _command = Nothing
          , _data_ = Nothing
          }
    _ -> pure Nothing
  where
    nuri = fd ^. fdFilePathL

    uri :: Uri
    uri = fromNormalizedUri nuri

-- | The out-of-scope did-you-mean quick fix: when a name no definition
-- supplies differs from one that IS in scope only in a confusable
-- character — a curly quote pasted from Word into one spelling and not the
-- other, either direction — offer to replace it with the in-scope spelling.
-- The match is computed by 'Actions.confusableDidYouMeanFix', pure and
-- testable without an IDE; this handler only gathers the candidate names in
-- scope at the reference (the same set 'Actions.completions' would offer
-- there) and wraps the result as a 'CodeAction'.
outOfScopeConfusableQuickFix :: IdeState -> FileDiagnostic -> ServerM Config (Maybe CodeAction)
outOfScopeConfusableQuickFix ide fd = case fd ^. messageOfL @CheckErrorWithContext of
  Nothing -> pure Nothing
  Just ctx -> case ctx.kind of
    OutOfScopeError name _ty -> do
      mTypeCheck <- liftIO $ runAction "codeAction.outOfScopeConfusable" ide $
        use TypeCheck nuri
      pure $ do
        typeCheck <- mTypeCheck
        range <- rangeOf name
        let refRaw = rawNameToText (rawName name)
            inScopeRaw = inScopeRawNamesAt range.start typeCheck
        fix <- confusableDidYouMeanFix range refRaw inScopeRaw
        pure (quickFixToCodeAction True [fd ^. fdLspDiagnosticL] uri fix)
    _ -> pure Nothing
  where
    nuri = fd ^. fdFilePathL

    uri :: Uri
    uri = fromNormalizedUri nuri

-- | Every quick-fix 'CodeAction' a confusable-character lexer error's
-- 'PError' carries (see 'Actions.lexErrorQuickFixes'): a paired-quote fix
-- first when there is one, then — for a dash — its two spellings in the
-- order 'L4.SmartPunctuation.dashReplacementFor' picks for that dash's own
-- position, or, for every other confusable, just the single-character
-- replacement. The first is preferred.
lexErrorCodeActions :: FileDiagnostic -> [CodeAction]
lexErrorCodeActions fd = case fd ^. messageOfL @PError of
  Nothing -> []
  Just pErr ->
    [ quickFixToCodeAction (i == 0) [fd ^. fdLspDiagnosticL] (fromNormalizedUri (fd ^. fdFilePathL)) fix
    | (i, fix) <- zip [0 :: Int ..] (lexErrorQuickFixes pErr)
    ]

-- | The NBSP lint's one code action, from 'Actions.nbspQuickFix'.
nbspCodeAction :: FileDiagnostic -> Maybe CodeAction
nbspCodeAction fd = do
  nl <- fd ^. messageOfL @NbspLint
  pure $ quickFixToCodeAction True [fd ^. fdLspDiagnosticL] (fromNormalizedUri (fd ^. fdFilePathL)) (nbspQuickFix nl.range)

-- | The whole-file "Straighten all smart punctuation" action, offered once
-- per request rather than once per diagnostic — megaparsec stops lexing at
-- the FIRST error, so a document with several confusables shows only one
-- lexer diagnostic even though 'straightenDocumentQuickFix' would repair
-- more than that. Gated on there being at least one smart-punctuation
-- diagnostic already in view (a lexer 'PError' with fixes, or an 'NbspLint'
-- warning) in the requested range, so this does not fetch and re-lex the
-- whole file on every unrelated code-action request.
straightenWholeFileCodeAction :: IdeState -> NormalizedUri -> [FileDiagnostic] -> ServerM Config [CodeAction]
straightenWholeFileCodeAction ide nuri diags
  | not relevant = pure []
  | otherwise = do
      mRope <- liftIO $ runAction "codeAction.straightenWholeFile" ide $ getFileContents nuri
      pure $ Maybe.maybeToList $ do
        rope <- mRope
        fix <- straightenDocumentQuickFix nuri (Rope.toText rope)
        pure (quickFixToCodeAction False [] (fromNormalizedUri nuri) fix)
  where
    relevant = any isSmartPunctuationDiagnostic diags

    isSmartPunctuationDiagnostic fd =
      case fd ^. messageOfL @PError of
        Just pErr | not (null pErr.fixes) -> True
        _ -> case fd ^. messageOfL @NbspLint of
          Just _  -> True
          Nothing -> False

-- | Turn a pure 'Actions.QuickFix' into an LSP 'CodeAction' over one file.
-- The shared tail of every smart-punctuation code action above.
quickFixToCodeAction :: Bool -> [Diagnostic] -> Uri -> QuickFix -> CodeAction
quickFixToCodeAction preferred diagnostics uri fix =
  CodeAction
    { _title = fix.title
    , _kind = Just CodeActionKind_QuickFix
    , _diagnostics = if null diagnostics then Nothing else Just diagnostics
    , _isPreferred = if preferred then Just True else Nothing
    , _disabled = Nothing
    , _edit = Just WorkspaceEdit
      { _changeAnnotations = Nothing
      , _documentChanges = Nothing
      , _changes = Just $ Map.singleton uri fix.edits
      }
    , _command = Nothing
    , _data_ = Nothing
    }

data L4Cmd
  = CmdVisualize
  | CmdResetVisualization
  | CmdStateGraph
  deriving stock (Eq, Show, Enum, Bounded)

-- | @l4.visualize@ takes an optional fourth argument, @{"expandCalls": true}@,
-- for call expansions; see 'decodeVisualiseArgs' and 'VisualiseOptions'.
l4CmdNames :: [(L4Cmd, Text)]
l4CmdNames =
  [ (CmdVisualize, "l4.visualize")
  , (CmdResetVisualization, "l4.resetvisualization")
  , (CmdStateGraph, "l4.stateGraph")
  ]

-- | Given an 'Aeson.Value', matches successfully, if decoding via @a@'s 'Generic' instance is successful
pattern GFromJSON :: forall a. (Generic a, Aeson.GFromJSON Aeson.Zero (Rep a)) => forall. a -> Aeson.Value
pattern GFromJSON a <- (Aeson.fromJSON -> Aeson.Success (Generically a))

-------------------------------------------------------------------------
-- VizHandler
-------------------------------------------------------------------------

-- TODO: Add logging service that wraps Handlers' logWith
-- | Monad for handling custom viz requests
newtype VizHandler (method :: Symbol) a = MkVizHandler
  (ExceptT
    (TResponseError (Method_CustomMethod @ClientToServer @Request method))
    IO a)
  deriving newtype (Functor, Applicative, Monad, MonadError (TResponseError (Method_CustomMethod @ClientToServer @Request method)), MonadIO)

runVizHandlerM :: Ladder.CustomMethod method => VizHandler method a -> IO (Either (TResponseError (Method_CustomMethod @ClientToServer @Request method)) a)
runVizHandlerM (MkVizHandler m) = runExceptT m

-------------------------------------------------------------------------
-- withVizRequestContext
-------------------------------------------------------------------------

withVizRequestContext
  :: forall (method :: Symbol) a params.
       ( Ladder.CustomMethod method
       , LadderRequestParams params )
  => Recorder (WithPriority Log)
  -> Proxy method
  -> MessageParams ('Method_CustomMethod method)
  -> IdeState
  -> (params -> TypeCheckResult -> Shake.RecentlyVisualised -> VizHandler method a)
  -- ^ the core handler
  -> VizHandler method a
withVizRequestContext recorder method params ide handlerKont = do
  decodedParams <- guardDecodeParams @method params
  let verDocId = decodedParams.verDocId
  logWith recorder Debug $ LogHandlingCustomRequest verDocId._uri (Ladder.getMethodName method)

  mtcRes <- liftIO $ runAction (Text.unpack $ Ladder.getMethodName method) ide $ use TypeCheck $ toNormalizedUri verDocId._uri
  mRecentViz <- liftIO $ atomically $ getMostRecentVisualisation ide

  -- The following two cases should be impossible,
  -- since the verTxtDocId that the client sends us in the custom request
  -- corresponds to the one that it got when it was first requested to render the VizExpr.
  case (mtcRes, mRecentViz) of
    (Nothing, _) -> throwError $ TResponseError
      { _code = InR ErrorCodes_InvalidRequest
      , _message = "Failed to get type check for " <> Text.textShow verDocId._uri
      , _xdata = Nothing
      }
    (_, Nothing) -> throwError $ TResponseError
      { _code = InR ErrorCodes_InvalidRequest
      , _message = "No recent visualisation found, when trying to handle " <> Ladder.getMethodName method <> ". This case should be impossible."
      , _xdata = Nothing
      }
    (Just tcRes, Just recentViz) -> do
      _ <- checkVizVersion decodedParams recentViz
      handlerKont decodedParams tcRes recentViz

-------------------------------------------------------------------------
-- Helpers for withVizRequestContext
-------------------------------------------------------------------------

{- | Helper: Check that the client's verTxtDocId matches the server's.
  Note that the client will have already received
  the verTxtDocId in the original 'please render this VizExpr' request -}
checkVizVersion
  :: forall (method :: Symbol) params.
     (Ladder.CustomMethod method,
      LadderRequestParams params)
  => params
  -> Shake.RecentlyVisualised
  -> VizHandler method ()
checkVizVersion reqParams recentViz = do
  let vizConfig = Ladder.getVizConfig . (.vizState) $ recentViz
      clientVerDocId = Ladder.fromLspVerDocId reqParams.verDocId
  if clientVerDocId == vizConfig.verDocId
    then pure ()
    else throwError $ TResponseError
      { _code = InL LSPErrorCodes_ContentModified
      , _message = "Document version mismatch. Client version: " <> Text.textShow (reqParams.verDocId)._version <>
          ", server version: " <> Text.textShow clientVerDocId
      , _xdata = Nothing
      }
      -- TODO: Have the client update accordingly when it gets this error code,
      -- if it doesn't alr do so automatically

-- | Helper to handle JSON decoding errors when decoding params of custom requests
guardDecodeParams
  :: forall (method :: Symbol) a.
     (Ladder.CustomMethod method, LadderRequestParams a)
  => MessageParams ('Method_CustomMethod method)
  -> VizHandler method a
guardDecodeParams params =
  case Aeson.fromJSON params :: Aeson.Result a of
    Aeson.Error err ->
      throwError $ TResponseError
        { _code = InR ErrorCodes_InvalidRequest
        , _message = "Invalid params for " <> Ladder.getMethodName (Proxy @method) <> ": " <> Text.pack err
        , _xdata = Nothing
        }
    Aeson.Success decodedParams ->
      pure decodedParams
