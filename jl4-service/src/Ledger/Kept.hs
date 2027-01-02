-- | New rules for a deployment whose contracts are kept
-- (legalese/l4-ide#1632, OPERATIONAL-LOWERING-SPEC D-O9).
--
-- A kept contract is its rows, and every request reads them under the rules
-- that are deployed then. So new rules change what its past came to, and not
-- only what comes next. Until a contract keeps the rules it was made under,
-- an update is refused while the deployment keeps a contract and any rule
-- file differs, unless the caller insists. Decided by Claude 2027-01-02,
-- pending Meng's review.
--
-- The files are compared as text and nothing is evaluated. Which contracts
-- would come to another answer is therefore not known, and the refusal says
-- so. A comment is enough for a refusal: L4 reads the layout of a file, so that
-- only a comment differs is not something that a comparison of texts can promise.
--
-- A finished contract counts too. Its position is worked out from its rows with
-- the live rules at every request ('L4.Ledger.Append.positionOf'), so other rules
-- can open it again.
--
-- What is compared is what the ledger reads, the @.l4@ files of the
-- deployment ('BundleStore.loadBundle' loads no others). The file names count,
-- because an @IMPORT@ goes by them. A library that is built into the service
-- is no file of the deployment: a new version of the service can change it,
-- and nothing here sees that.
module Ledger.Kept
  ( KeptReport (..)
  , FileDifference (..)
  , How (..)
  , keptUnderOtherRules
  , differences
  , refusalText
  , reportFields
  , namedAtMost
  ) where

import Data.Aeson ((.=))
import qualified Data.Aeson as Aeson
import qualified Data.Aeson.Text as Aeson
import Data.Map.Strict (Map)
import qualified Data.Map.Strict as Map
import Data.Text (Text)
import qualified Data.Text as Text
import qualified Data.Text.Lazy as Lazy
import System.FilePath (normalise, takeExtension)

import qualified BundleStore
import BundleStore (BundleStore)
import Ledger.Service (LedgerService, instancesHeld, saidBy, trySync)

-- | The contracts that an update would put under other rules. There is one only
-- when something stands in the way: a contract is kept, or may be, and a file
-- differs, or may.
data KeptReport = MkKeptReport
  { contracts :: !(Either Text [Text])
    -- ^ their names, finished ones included, or why they could not be listed
  , files     :: !(Either Text [FileDifference])
    -- ^ what differs, or why the stored files could not be read
  }
  deriving stock (Show, Eq)

data FileDifference = MkFileDifference
  { file :: !FilePath
  , how  :: !How
  }
  deriving stock (Show, Eq)

data How
  = Added
  | Removed
  | Changed !Int ![Text] ![Text]
    -- ^ the first line that differs, and there the old lines and the new ones,
    -- a few of each and each cut to a length
  deriving stock (Show, Eq)

-- | What stands in the way of these files becoming the rules of the
-- deployment. 'Nothing' when no contract is kept, when no rule file differs,
-- and when the service has no ledger.
--
-- It holds for as long as no instance is made and no other rules are saved, so
-- the answer that counts is asked for under 'Ledger.Service.creationLock'.
keptUnderOtherRules :: Maybe LedgerService -> BundleStore -> Text -> Map FilePath Text -> IO (Maybe KeptReport)
keptUnderOtherRules Nothing _ _ _ = pure Nothing
keptUnderOtherRules (Just ldg) store deployment new = instancesHeld ldg deployment >>= \ case
  Right [] -> pure Nothing
  contracts -> do
    stored <- trySync (BundleStore.loadBundle store deployment)
    pure case stored of
      Left e -> Just MkKeptReport {contracts, files = Left (saidBy e)}
      Right (old, _) -> case differences old new of
        [] -> Nothing
        ds -> Just MkKeptReport {contracts, files = Right ds}

-- | How the rule files of two bundles differ, in the order of their names.
differences :: Map FilePath Text -> Map FilePath Text -> [FileDifference]
differences old new =
  [ MkFileDifference {file, how} | (file, how) <- Map.toAscList (Map.mergeWithKey both (only Removed) (only Added) (rules old) (rules new)) ]
  where
    -- the name that a file has once it is stored: @.\/a.l4@ is @a.l4@
    rules = Map.mapKeys normalise . Map.filterWithKey \ p _ -> takeExtension p == ".l4"
    only = Map.map . const
    both _ a b = if a == b then Nothing else Just (firstDifference a b)

-- | Where two texts that are not the same first differ.
firstDifference :: Text -> Text -> How
firstDifference old new = Changed (same + 1) (shown gone) (shown come)
  where
    (same, oldRest, newRest) = dropSame (Text.splitOn "\n" old) (Text.splitOn "\n" new)
    -- without the lines at the end that are the same, so that a line put in
    -- does not show the ones that it moved
    (_, goneBack, comeBack) = dropSame (reverse oldRest) (reverse newRest)
    (gone, come) = (reverse goneBack, reverse comeBack)

    dropSame (a : as) (b : bs) | a == b = let (n, xs, ys) = dropSame as bs in (n + 1 :: Int, xs, ys)
    dropSame as bs = (0, as, bs)

    shown = zipWith cut (skipped : repeat 0) . take 3
    -- where the first two lines are long and begin alike, they are shown from
    -- shortly before the place where they part
    skipped = case (gone, come) of
      (a : _, b : _) | Just (alike, _, _) <- Text.commonPrefixes a b -> max 0 (Text.length alike - 60)
      _ -> 0
    cut n l = (if n > 0 then "…" else "") <> Text.take 160 rest <> (if Text.length rest > 160 then "…" else "")
      where rest = Text.drop n l

-- | How many contracts the fields name. All are counted.
namedAtMost :: Int
namedAtMost = 100

-- | The report as the service sends it, without the files for a caller that may
-- not see them.
reportFields :: Bool -> KeptReport -> Aeson.Value
reportFields showFiles r = Aeson.object $
  [ "held" .= either (const Nothing) (Just . length) r.contracts
  , "instances" .= either (const []) (take namedAtMost) r.contracts ]
  <> [ "files" .= either (const []) (map fileFields) r.files | showFiles ]
  <> [ "notKnown" .= whys | let whys = unknowns showFiles r, not (null whys) ]
  where
    fileFields d = Aeson.object $ ("file" .= d.file) : case d.how of
      Added -> ["difference" .= ("added" :: Text)]
      Removed -> ["difference" .= ("removed" :: Text)]
      Changed line old new -> ["difference" .= ("changed" :: Text), "line" .= line, "old" .= old, "new" .= new]

-- | What could not be read. Why a stored file could not be names the file, so
-- it is left out for a caller that may not see the files.
unknowns :: Bool -> KeptReport -> [Text]
unknowns showFiles r =
  [ "which contracts are kept: " <> why | Left why <- [r.contracts] ]
  <> [ "what the update changes, because the stored files could not be read" <> (if showFiles then ": " <> why else "") | Left why <- [r.files] ]

-- | Why the update is refused and what to do instead, for a person: the new
-- rules under another name first, which touches no contract, and insisting
-- second, with what it costs. The first argument says whether the caller may see
-- the files.
refusalText :: Bool -> KeptReport -> Text
refusalText showFiles r = Text.intercalate "\n" $
  [ "Update refused: this deployment " <> either (const "may keep contracts") (("keeps " <>) . counted) r.contracts
      <> ", and the update " <> either (const "may change") (const "changes") r.files <> " its rules. Nothing has been saved."
  , "Any difference in a rule file counts, a comment too." ]
  <> [ "Not known: " <> why <> "." | why <- unknowns showFiles r ]
  <> concat [ "What differs:" : concatMap fileLines ds | showFiles, Right ds <- [r.files] ]
  <> [ "The ordinary way is to deploy the new rules under another name. The contracts kept here then go on under the old ones."
     , "To put the new rules here all the same, send applyToKeptContracts=true with them: "
         <> either (const "every contract that is kept here is") (\ names -> counted names <> " (" <> few names <> ") " <> (if length names == 1 then "is" else "are")) r.contracts
         <> " then read under them, the past too, and can come to another answer or to none. Which would has not been worked out." ]
  where
    few names = Text.intercalate ", " (take 5 names) <> (if length names > 5 then ", and " <> Text.pack (show (length names - 5)) <> " more" else "")
    fileLines d = case d.how of
      Added -> ["  " <> Text.pack d.file <> " is added"]
      Removed -> ["  " <> Text.pack d.file <> " is removed"]
      Changed line old new -> ("  " <> Text.pack d.file <> " is changed, first at line " <> Text.pack (show line) <> ":")
        : map ("    old " <>) (map quoted old) <> map ("    new " <>) (map quoted new)
    -- as JSON writes it, so that a tab or a space at the end can be seen
    quoted = Lazy.toStrict . Aeson.encodeToLazyText

counted :: [Text] -> Text
counted names = Text.pack (show (length names)) <> " contract" <> (if length names == 1 then "" else "s")
