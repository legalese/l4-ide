{-# LANGUAGE DataKinds #-}
-- | The language server's analysis requests: @l4/verify@, @l4/coverage@,
-- @l4/prove@ and @l4/obligations@. Each runs the analysis the @l4@ command of
-- the same name runs (for @l4/obligations@ that is @l4 lts@), on the file as
-- the server has it (unsaved edits included), and answers with the command's
-- JSON report and its text report, uncoloured.
--
-- The parameters are the command's options, named as JSON names them, and are
-- held to the same bounds: a value the command would refuse is refused here,
-- with the same reason.
--
-- @l4/proveAssertion@ is the editor's: it proves the one @#ASSERT@ the
-- Inspector tracks, as @l4/prove@ would.
module LSP.L4.Analysis.Protocol
  ( -- * Methods
    VerifyMethodName
  , CoverageMethodName
  , ProveMethodName
  , ObligationsMethodName
  , ProveAssertionMethodName
    -- * Parameters
  , VerifyParams (..)
  , CoverageParams (..)
  , ProveParams (..)
  , ObligationsParams (..)
  , verifyConfigFrom
  , coverageConfigFrom
  , proveConfigFrom
  , obligationsConfigFrom
  , ProveAssertionParams (..)
    -- * Result
  , AnalysisResult (..)
  , ProveAssertionResult (..)
  ) where

import Base
import qualified Base.Text as Text
import Data.Aeson ((.:), (.:?), (.=))
import qualified Data.Aeson as Aeson
import Language.LSP.Protocol.Types (TextDocumentIdentifier)
import L4.Parser.SrcSpan (SrcPos, SrcRange)

import LSP.L4.Inspector (parseSrcPos, srcRangeToJson)

import L4.Prove.Lower (maxDepth)

import LSP.L4.Analysis.Coverage (CoverageConfig (..), defaultCoverageConfig)
import LSP.L4.Analysis.Obligations (ObligationsConfig (..), defaultObligationsConfig)
import LSP.L4.Analysis.Prove (ProveConfig (..), defaultProveConfig)
import LSP.L4.Analysis.Report (serverSurface)
import LSP.L4.Analysis.Solver (kindName, readSolverKind, twiceNamed)
import LSP.L4.Analysis.Verify (VerifyConfig (..), defaultVerifyConfig)

type VerifyMethodName = "l4/verify"
type CoverageMethodName = "l4/coverage"
type ProveMethodName = "l4/prove"
type ObligationsMethodName = "l4/obligations"
type ProveAssertionMethodName = "l4/proveAssertion"

-- | @l4/verify@: as @l4 verify@.
data VerifyParams = VerifyParams
  { textDocument  :: TextDocumentIdentifier
  , decisions     :: Maybe [Text]
    -- ^ the @--decision@ names; none means every decision
  , maxNodes      :: Maybe Int
    -- ^ @--max-nodes@
  , effort        :: Maybe Int
    -- ^ @--effort@
  , coalesceAtoms :: Maybe Bool
    -- ^ 'False' for @--no-coalesce-atoms@
  , failOnMayRefuse :: Maybe Bool
    -- ^ 'True' for @--fail-on-may-refuse@: the report's @ok@ is false where a
    -- rule may refuse, analysed or not, as the command's exit status is 1
  }

instance Aeson.FromJSON VerifyParams where
  parseJSON = Aeson.withObject "VerifyParams" \o ->
    VerifyParams <$> o .: "textDocument" <*> o .:? "decisions" <*> o .:? "maxNodes" <*> o .:? "effort" <*> o .:? "coalesceAtoms" <*> o .:? "failOnMayRefuse"

-- | @l4/coverage@: as @l4 coverage@.
data CoverageParams = CoverageParams
  { textDocument :: TextDocumentIdentifier
  , decisions    :: Maybe [Text]
    -- ^ the @--decision@ names; none means every decision
  , showAll      :: Maybe Bool
    -- ^ @--all@, named @all@ in JSON
  , timeout      :: Maybe Int
    -- ^ @--timeout@, in seconds
  , depth        :: Maybe Int
    -- ^ @--depth@
  }

instance Aeson.FromJSON CoverageParams where
  parseJSON = Aeson.withObject "CoverageParams" \o ->
    CoverageParams <$> o .: "textDocument" <*> o .:? "decisions" <*> o .:? "all" <*> o .:? "timeout" <*> o .:? "depth"

-- | @l4/prove@: as @l4 prove@, without @--emit-smt@, which writes files.
data ProveParams = ProveParams
  { textDocument :: TextDocumentIdentifier
  , timeout      :: Maybe Int
    -- ^ @--timeout@, in seconds
  , solvers      :: Maybe [Text]
    -- ^ @--solver@, in order: @z3@ and @cvc5@
  , depth        :: Maybe Int
    -- ^ @--depth@
  , everyRule    :: Maybe Bool
    -- ^ @--all@, named @all@ in JSON
  }

instance Aeson.FromJSON ProveParams where
  parseJSON = Aeson.withObject "ProveParams" \o ->
    ProveParams <$> o .: "textDocument" <*> o .:? "timeout" <*> o .:? "solvers" <*> o .:? "depth" <*> o .:? "all"

-- | @l4/obligations@: as @l4 lts@. There is no
-- parameter for @--contract@: a request reads the file as the client has it,
-- and a client that wants another contract listed writes a @#TRACE@ of it.
data ObligationsParams = ObligationsParams
  { textDocument :: TextDocumentIdentifier
  , steps        :: Maybe Bool
    -- ^ @--steps@
  , everyContract :: Maybe Bool
    -- ^ @--all@, named @all@ in JSON
  }

instance Aeson.FromJSON ObligationsParams where
  parseJSON = Aeson.withObject "ObligationsParams" \o ->
    ObligationsParams <$> o .: "textDocument" <*> o .:? "steps" <*> o .:? "all"

-- | @l4/proveAssertion@: the @#ASSERT@ that starts at @srcPos@ (1-based, as
-- @l4/evalDirectiveResult@ takes it).
data ProveAssertionParams = ProveAssertionParams
  { textDocument :: TextDocumentIdentifier
  , srcPos       :: SrcPos
  }

instance Aeson.FromJSON ProveAssertionParams where
  parseJSON = Aeson.withObject "ProveAssertionParams" \o ->
    ProveAssertionParams <$> o .: "textDocument" <*> (parseSrcPos =<< o .: "srcPos")

-- | The configuration a request asks for, or why it cannot be used. Each is
-- built whole rather than updated from its default: four records here have a
-- @timeout@ or @decisions@ field, so an update would be ambiguous.
verifyConfigFrom :: VerifyParams -> Either Text VerifyConfig
verifyConfigFrom p = do
  let def = defaultVerifyConfig serverSurface
  let positive name usual = \case
        Nothing -> Right usual
        Just n | n > 0 -> Right n
        Just n -> Left (name <> " must be a positive whole number, not " <> tshow n)
  nodes <- positive "maxNodes" def.maxNodes p.maxNodes
  tries <- positive "effort" def.effort p.effort
  pure VerifyConfig
    { decisions = fromMaybe [] p.decisions
    , coalesceAtoms = fromMaybe def.coalesceAtoms p.coalesceAtoms
    , maxNodes = nodes
    , effort = tries
    , failOnMayRefuse = fromMaybe def.failOnMayRefuse p.failOnMayRefuse
    , surface = def.surface
    }

coverageConfigFrom :: CoverageParams -> Either Text CoverageConfig
coverageConfigFrom p = do
  let def = defaultCoverageConfig serverSurface
  secs <- timeoutFrom def.timeout p.timeout
  deep <- depthFrom def.depth p.depth
  pure CoverageConfig
    { decisions = fromMaybe [] p.decisions
    , showAll = fromMaybe def.showAll p.showAll
    , timeout = secs
    , depth = deep
    , allocationLimit = def.allocationLimit
    , surface = def.surface
    }

proveConfigFrom :: ProveParams -> Either Text ProveConfig
proveConfigFrom p = do
  let def = defaultProveConfig serverSurface
  secs <- timeoutFrom def.timeout p.timeout
  kinds <- traverse (first Text.pack . readSolverKind . Text.unpack) (fromMaybe [] p.solvers)
  for_ (twiceNamed kinds) \k -> Left ("solvers names " <> kindName k <> " twice")
  deep <- depthFrom def.depth p.depth
  pure ProveConfig
    { timeout = secs
    , depth = deep
    , everyRule = fromMaybe def.everyRule p.everyRule
    , solvers = kinds
    , solverFirst = def.solverFirst
    , memoryCap = def.memoryCap
    , surface = def.surface
    }

obligationsConfigFrom :: ObligationsParams -> Either Text ObligationsConfig
obligationsConfigFrom p = Right ObligationsConfig
  { showSteps = fromMaybe def.showSteps p.steps
  , contracts = []
  , everyContract = fromMaybe def.everyContract p.everyContract
  , ahead = def.ahead
  , surface = def.surface
  }
 where
  def = defaultObligationsConfig serverSurface

-- | A timeout as @--timeout@ takes it: whole seconds from 1 to 86400.
timeoutFrom :: Int -> Maybe Int -> Either Text Int
timeoutFrom def = \case
  Nothing -> Right def
  Just n | n > 0 && n <= 86400 -> Right n
  Just n -> Left ("timeout must be a whole number of seconds between 1 and 86400, not " <> tshow n)

-- | A depth as @--depth@ takes it: from 1 to 'maxDepth'.
depthFrom :: Int -> Maybe Int -> Either Text Int
depthFrom def = \case
  Nothing -> Right def
  Just n | n > 0 && n <= maxDepth -> Right n
  Just n -> Left ("depth must be a whole number between 1 and " <> tshow maxDepth <> ", not " <> tshow n)

-- | What every analysis request answers: the report, as the command's
-- @--json@ gives it, and the same report as text.
data AnalysisResult = AnalysisResult
  { report :: Aeson.Value
  , text   :: Text
  }

-- | A result is computed in full while its analysis holds its slot, on its
-- request's own thread: see @analysisRequest@ in the server's handlers.
instance NFData AnalysisResult where
  rnf r = rnf r.report `seq` rnf r.text

instance Aeson.ToJSON AnalysisResult where
  toJSON r = Aeson.object ["report" .= r.report, "text" .= r.text]

-- | What @l4/proveAssertion@ answers: the verdict's word (proved, refuted,
-- unknown or DEFECT), the verdict as plain text, and the assertion's range.
-- It answers null when no @#ASSERT@ starts there, when the evaluator decides
-- the one that does, or when the file does not check.
data ProveAssertionResult = ProveAssertionResult
  { verdict :: Text
  , text    :: Text
  , range   :: SrcRange
  }

instance Aeson.ToJSON ProveAssertionResult where
  toJSON r = Aeson.object ["verdict" .= r.verdict, "text" .= r.text, "range" .= srcRangeToJson r.range]

tshow :: Show a => a -> Text
tshow = Text.pack . show
