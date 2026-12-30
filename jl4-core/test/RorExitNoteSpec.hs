{-# LANGUAGE OverloadedRecordDot #-}
{-# LANGUAGE OverloadedStrings #-}
-- | The note that says what an @ROR@ fulfilled by a side that lapsed unused took with it.
--
-- An @ROR@ is fulfilled when one of its sides is, and a permission that nobody used is
-- fulfilled when its time is over. Where another side would be a breach if it stood alone
-- and nobody acted, its failure falls away with the @ROR@. @l4 run@ says so beside the
-- answer ('L4.EvaluateLazy.Machine.rorExitNote'), in three cases: the other side's duty is
-- still open, was missed before the permission lapsed, or was missed and the remedy after
-- it is still open. The note changes no value; the program with @LEST FULFILLED@ written on
-- the permission gives the same answer and says nothing.
module RorExitNoteSpec (spec) where

import Data.Foldable (for_)
import qualified Data.Text as Text
import Data.Time (UTCTime (..), fromGregorian, secondsToDiffTime)
import Test.Hspec

import L4.API.VirtualFS (vfsFromList, checkWithImports)
import L4.EvaluateLazy
import L4.EvaluateLazy.Machine (emptyEnvironment)
import L4.Import.Resolution (TypeCheckWithDepsResult (..))
import L4.Print (prettyLayout)
import L4.TracePolicy (apiDefaultPolicy)

-- | The answer the one directive gave, and its notes.
data Ran = MkRan {value :: Text.Text, notes :: [Text.Text]}
  deriving stock (Eq, Show)

run :: Text.Text -> IO Ran
run src = case checkWithImports (vfsFromList []) src of
  Left errs -> fail ("typecheck failed: " <> show errs)
  Right r -> do
    cfg <- resolveEvalConfig (Just (UTCTime (fromGregorian 2026 1 1) (secondsToDiffTime 0))) apiDefaultPolicy
    (_, results) <- execEvalModuleWithEnv cfg r.tcdEntityInfo emptyEnvironment r.tcdModule
    case results of
      [res] -> pure case res.result of
        Reduction (Reduced nf)       -> MkRan (prettyLayout nf) res.notes
        Reduction (ReducedErrored e) -> MkRan (Text.unwords (Text.words (Text.unlines (prettyEvalException e)))) res.notes
        other                        -> MkRan (Text.pack (show other)) res.notes
      _ -> fail ("expected one directive, got " <> show (length results))

-- | One contract, and one trace over it.
program :: Text.Text -> [Text.Text] -> Text.Text
program = programOf "Party"

-- | The same, over the party type named.
programOf :: Text.Text -> Text.Text -> [Text.Text] -> Text.Text
programOf partyType contract events = Text.unlines $
  [ "DECLARE Party IS ONE OF Landlord, Tenant"
  , "DECLARE Person HAS name IS A STRING"
  , "DECLARE Act IS ONE OF terminate, repair, compensate"
  , "GIVETH A DEONTIC " <> partyType <> " Act"
  , "`whole` MEANS"
  , "  " <> contract
  , "#TRACE `whole` AT 0 WITH"
  ]
  <> map ("  " <>) (events <> ["(WAITUNTIL 100)"])

-- | The same contract, run in two calls: the first ends at the given day, and the second goes
-- on from its answer.
programCut :: Text.Text -> Int -> Text.Text
programCut contract cut = Text.unlines
  [ "DECLARE Party IS ONE OF Landlord, Tenant"
  , "DECLARE Person HAS name IS A STRING"
  , "DECLARE Act IS ONE OF terminate, repair, compensate"
  , "GIVETH A DEONTIC Party Act"
  , "`whole` MEANS"
  , "  " <> contract
  , "#TRACE (EVALTRACE `whole` 0 (LIST (WAITUNTIL " <> tshow cut <> "))) AT " <> tshow cut <> " WITH"
  , "  (WAITUNTIL 100)"
  ]
  where tshow = Text.pack . show

-- | A note without its line references (@at line 6@, @(line 6)@): a call that goes on from an
-- earlier call's answer does not know where its @ROR@ was written.
withoutLines :: Text.Text -> Text.Text
withoutLines t = foldl (\ acc n -> let k = Text.pack (show (n :: Int)) in
  Text.replace (" line " <> k) "" (Text.replace (" (line " <> k <> ")") "" (Text.replace (" at line " <> k) "" acc))) t [300, 299 .. 1]

-- | The notes that are about an @ROR@ that a lapse fulfilled.
exitNotes :: Ran -> [Text.Text]
exitNotes o = [ n | n <- o.notes, "was fulfilled at" `Text.isInfixOf` n ]

permission, duty, missedDuty, dutyWithRemedy :: Text.Text -> Text.Text
permission within = "(PARTY Landlord MAY terminate WITHIN " <> within <> ")"
duty within = "(PARTY Landlord MUST repair WITHIN " <> within <> ")"
missedDuty = duty
dutyWithRemedy within = "(PARTY Landlord MUST repair WITHIN " <> within <> " LEST PARTY Tenant MUST compensate WITHIN 30)"

-- | The same contract with the permission's lapse meant: its @LEST@ is @FULFILLED@.
meant :: Text.Text -> Text.Text
meant = Text.replace " MAY terminate WITHIN 5)" " MAY terminate WITHIN 5 LEST FULFILLED)" . Text.replace " MAY terminate WITHIN 20)" " MAY terminate WITHIN 20 LEST FULFILLED)"

spec :: Spec
spec = describe "the note at l4 run for an ROR fulfilled by a side in which nobody acted" $ do
  let open       = permission "5" <> " ROR " <> duty "20"
      missed     = permission "20" <> " ROR " <> missedDuty "5"
      remedy     = permission "20" <> " ROR " <> dutyWithRemedy "5"
  it "case 1, open: names the duty that was still open" $ do
    o <- run (program open [])
    exitNotes o `shouldSatisfy` \ case
      [n] -> all (`Text.isInfixOf` n) ["The ROR at line 6 was fulfilled at 5", "a permission at line 6 that nobody used", "the duty of Landlord to repair by 20", "fell away with it"]
      _   -> False
  it "case 2, missed: names the duty that was missed, and its day" $ do
    o <- run (program missed [])
    exitNotes o `shouldSatisfy` \ case
      [n] -> all (`Text.isInfixOf` n) ["was fulfilled at 20", "the duty of Landlord to repair by 5", "which was missed at 5", "fell away with it"]
      _   -> False
  it "case 3, in its remedy: names the missed duty and the remedy that was running" $ do
    o <- run (program remedy [])
    exitNotes o `shouldSatisfy` \ case
      [n] -> all (`Text.isInfixOf` n) ["was fulfilled at 20", "which was missed at 5", "whose remedy, the duty of Tenant to compensate by 35", "was still open"]
      _   -> False
  it "changes no answer: the same contract with LEST FULFILLED written gives the same value, and no note" $
    for_ [open, missed, remedy] \ contract -> do
      said <- run (program contract [])
      meantTo <- run (program (meant contract) [])
      (contract, said.value) `shouldBe` (contract, meantTo.value)
      (contract, exitNotes said /= []) `shouldBe` (contract, True)
      (contract, exitNotes meantTo) `shouldBe` (contract, [])
  it "is silent where an act settled the ROR first, even if the permission would have lapsed later" $ do
    for_ [(open, "PARTY Landlord DOES repair AT 3"), (missed, "PARTY Landlord DOES repair AT 3"), (remedy, "PARTY Landlord DOES repair AT 3")] \ (contract, act) -> do
      o <- run (program contract [act])
      (contract, exitNotes o) `shouldBe` (contract, [])
  it "is silent where every side is a permission, and where an act on the permission settled it" $ do
    o <- run (program (permission "5" <> " ROR (PARTY Landlord MAY repair WITHIN 20)") [])
    exitNotes o `shouldBe` []
    o' <- run (program open ["PARTY Landlord DOES terminate AT 3"])
    exitNotes o' `shouldBe` []
  it "says a party that is a record as it is written, and otherwise in the same words as for a party that is a name" $ do
    named <- run (program open [])
    recorded <- run (programOf "Person" (Text.replace "Landlord" "(Person \"Alice\")" open) [])
    let sentence = fmap (Text.replace "the duty of Landlord" "the duty of PARTY") (exitNotes named)
        sentence' = fmap (Text.replace "the duty of Person OF \"Alice\"" "the duty of PARTY") (exitNotes recorded)
    (sentence, length sentence') `shouldBe` (sentence', 1)
  it "names the same duty and the same days when the run is cut in two calls" $ do
    for_ [("case 1, open" :: Text.Text, open, 3 :: Int), ("case 2, missed", missed, 5), ("case 3, in its remedy", remedy, 5)] \ (label, contract, cut) -> do
      one <- run (program contract [])
      two <- run (programCut contract cut)
      (label, two.value) `shouldBe` (label, one.value)
      (label, length (exitNotes two)) `shouldBe` (label, 1)
      (label, map withoutLines (exitNotes two)) `shouldBe` (label, map withoutLines (exitNotes one))
