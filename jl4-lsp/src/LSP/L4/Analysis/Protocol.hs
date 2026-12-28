{-# LANGUAGE DataKinds #-}
-- | The language server's analysis requests: @l4/verify@, @l4/coverage@,
-- @l4/prove@ and @l4/obligations@. Each runs the analysis the @l4@ command of
-- the same name runs (for @l4/obligations@ that is @l4 lts@), on the file as
-- the server has it (unsaved edits included), and answers with the command's
-- JSON report and its text report, uncoloured.
-- That is so on main. On unstable, since the sync of 2026-12-19 (D1 of
-- legalese/l4-ide#1121), the reports of @l4 coverage@ and @l4 prove@ are their
-- own, and so are their analyses; "the command" below means main's for those.
-- @l4/verify@ is @l4 verify@ again (decided by Claude 2026-12-26, pending Meng's
-- review): one analysis, "LSP.L4.Analysis.Verify", which the command prints and
-- the request answers with, held to each other by l4-lsp-test.
-- The verdicts of @l4/prove@ are the command's: both ask "L4.Prove.Engine".
-- @l4/obligations@ lists with "L4.Lts.List", as @l4 lts@ does, under the same
-- refusal of a file that reads the norm log.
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

import LSP.L4.Analysis.Coverage (CoverageConfig (..), defaultCoverageConfig)
import LSP.L4.Analysis.Obligations (ObligationsConfig (..), defaultObligationsConfig)
import LSP.L4.Analysis.Prove (ProveConfig (..), defaultProveConfig)
import LSP.L4.Analysis.Report (serverSurface)
import LSP.L4.Analysis.Solver (SolverKind (..), kindName, readSolverKind, twiceNamed)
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
  , coalesceAtoms :: Maybe Bool
    -- ^ 'False' for @--no-coalesce-atoms@
  , failOnMayRefuse :: Maybe Bool
    -- ^ 'True' for @--fail-on-may-refuse@: the report's @ok@ is false, as the
    -- command's exit status is 1, where a rule may refuse, analysed or not (the name is
    -- decided by Claude 2026-12-26, pending Meng's review)
  }

instance Aeson.FromJSON VerifyParams where
  parseJSON = Aeson.withObject "VerifyParams" \o ->
    VerifyParams <$> o .: "textDocument" <*> o .:? "decisions" <*> o .:? "maxNodes" <*> o .:? "coalesceAtoms" <*> o .:? "failOnMayRefuse"

-- | @l4/coverage@: as @l4 coverage@.
data CoverageParams = CoverageParams
  { textDocument :: TextDocumentIdentifier
  , decisions    :: Maybe [Text]
    -- ^ the @--decision@ names; none means every decision
  , showAll      :: Maybe Bool
    -- ^ @--all@, named @all@ in JSON
  , timeout      :: Maybe Int
    -- ^ @--timeout@, in seconds
  }

instance Aeson.FromJSON CoverageParams where
  parseJSON = Aeson.withObject "CoverageParams" \o ->
    CoverageParams <$> o .: "textDocument" <*> o .:? "decisions" <*> o .:? "all" <*> o .:? "timeout"

-- | @l4/prove@: as @l4 prove@, without @--emit-smt@, which writes files.
data ProveParams = ProveParams
  { textDocument :: TextDocumentIdentifier
  , timeout      :: Maybe Int
    -- ^ @--timeout@, in seconds
  , solvers      :: Maybe [Text]
    -- ^ @--solver@, in order: at most two of @z3@, @cvc5@ and @axeyum@; without
    -- it, those of the reader's setting
  }

instance Aeson.FromJSON ProveParams where
  parseJSON = Aeson.withObject "ProveParams" \o ->
    ProveParams <$> o .: "textDocument" <*> o .:? "timeout" <*> o .:? "solvers"

-- | @l4/obligations@: as @l4 lts@ on the file's own @#TRACE@s. There is no
-- parameter for @--contract@: a request reads the file as the client has it,
-- and a client that wants another contract listed writes a @#TRACE@ of it.
data ObligationsParams = ObligationsParams
  { textDocument :: TextDocumentIdentifier
  , steps        :: Maybe Bool
    -- ^ @--steps@
  }

instance Aeson.FromJSON ObligationsParams where
  parseJSON = Aeson.withObject "ObligationsParams" \o ->
    ObligationsParams <$> o .: "textDocument" <*> o .:? "steps"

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
  nodes <- case p.maxNodes of
    Nothing -> Right def.maxNodes
    Just n | n > 0 -> Right n
    Just n -> Left ("maxNodes must be a positive whole number, not " <> tshow n)
  pure VerifyConfig
    { decisions = fromMaybe [] p.decisions
    , coalesceAtoms = fromMaybe def.coalesceAtoms p.coalesceAtoms
    , maxNodes = nodes
    , failOnMayRefuse = fromMaybe def.failOnMayRefuse p.failOnMayRefuse
    , surface = def.surface
    }

coverageConfigFrom :: CoverageParams -> Either Text CoverageConfig
coverageConfigFrom p = do
  let def = defaultCoverageConfig serverSurface
  secs <- timeoutFrom def.timeout p.timeout
  pure CoverageConfig
    { decisions = fromMaybe [] p.decisions
    , showAll = fromMaybe def.showAll p.showAll
    , timeout = secs
    , surface = def.surface
    }

-- | A request that names no solver has those of the reader's setting
-- ('LSP.L4.Analysis.Prove.settingSolvers').
proveConfigFrom :: Either Text [SolverKind] -> ProveParams -> Either Text ProveConfig
proveConfigFrom setting p = do
  let def = defaultProveConfig serverSurface
  secs <- timeoutFrom def.timeout p.timeout
  kinds <- traverse (first Text.pack . readSolverKind [Z3, Cvc5, Axeyum] . Text.unpack) (fromMaybe [] p.solvers)
  for_ (twiceNamed kinds) \k -> Left ("solvers names " <> kindName k <> " twice")
  when (length kinds > 2) $ Left "solvers names three, and at most two are asked"
  pure ProveConfig
    { timeout = secs
    , total = def.total
    , solvers = if null kinds then setting else Right kinds
    , surface = def.surface
    }

obligationsConfigFrom :: ObligationsParams -> Either Text ObligationsConfig
obligationsConfigFrom p = Right ObligationsConfig {showSteps = fromMaybe defaultObligationsConfig.showSteps p.steps}

-- | A timeout as @--timeout@ takes it: whole seconds from 1 to 86400.
timeoutFrom :: Int -> Maybe Int -> Either Text Int
timeoutFrom def = \case
  Nothing -> Right def
  Just n | n > 0 && n <= 86400 -> Right n
  Just n -> Left ("timeout must be a whole number of seconds between 1 and 86400, not " <> tshow n)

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

-- | What @l4/proveAssertion@ answers: the verdict's word (proved, vacuous,
-- refuted, unknown or DEFECT), the verdict as plain text, and the assertion's range.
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
