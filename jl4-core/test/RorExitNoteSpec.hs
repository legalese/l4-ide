{-# LANGUAGE OverloadedRecordDot #-}
{-# LANGUAGE OverloadedStrings #-}
-- | The note that says what an @ROR@ fulfilled by a side that lapsed unused took with it.
--
-- An @ROR@ is fulfilled when one of its sides is, and a permission that nobody used is
-- fulfilled when its time is over. Where the other side would end in a breach on its own,
-- with nothing more done, its failure falls away with the @ROR@. @l4 run@ says so beside the
-- answer ('L4.EvaluateLazy.Machine.rorExitNote'), in three cases: the other side's duty is
-- still open, was missed before the permission lapsed, or was missed and the remedy after
-- it is still open. Whether the side would end in a breach is asked of the machine
-- ('L4.EvaluateLazy.Machine.askAlone'), so here it is compared with a run of that side. The
-- note changes no value; the program with @LEST FULFILLED@ written on the permission gives
-- the same answer and says nothing.
module RorExitNoteSpec (spec) where

import Control.Exception (AllocationLimitExceeded, try)
import Data.Foldable (for_)
import Data.IORef (newIORef)
import qualified Data.Text as Text
import Data.Time (UTCTime (..), fromGregorian, secondsToDiffTime)
import Test.Hspec

import L4.API.VirtualFS (vfsFromList, checkWithImports)
import L4.EvaluateLazy
import L4.EvaluateLazy.Machine (emptyEnvironment)
import L4.Import.Resolution (TypeCheckWithDepsResult (..))
import L4.Print (prettyLayout)
import L4.TracePolicy (apiDefaultPolicy)

-- | The answer the one directive gave, its notes, and what it recorded.
data Ran = MkRan {value :: Text.Text, notes :: [Text.Text], recorded :: Text.Text}
  deriving stock (Eq, Show)

run :: Text.Text -> IO Ran
run = runWith id

-- | The same, under another configuration.
runWith :: (EvalConfig -> EvalConfig) -> Text.Text -> IO Ran
runWith change src = case checkWithImports (vfsFromList []) src of
  Left errs -> fail ("typecheck failed: " <> show errs)
  Right r -> do
    cfg <- change <$> resolveEvalConfig (Just (UTCTime (fromGregorian 2026 1 1) (secondsToDiffTime 0))) apiDefaultPolicy
    (_, results) <- execEvalModuleWithEnv cfg r.tcdEntityInfo emptyEnvironment r.tcdModule
    case results of
      [res] -> pure $ (\ v -> MkRan v res.notes (foldMap prettyLedger res.shownLedger)) case res.result of
        Reduction (Reduced nf)       -> prettyLayout nf
        Reduction (ReducedErrored e) -> Text.unwords (Text.words (Text.unlines (prettyEvalException e)))
        other                        -> Text.pack (show other)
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

-- | A note without the line of its @ROR@: a call that goes on from an earlier call's answer
-- does not know where that was written. It does know the lines of the permission and the duty.
withoutRorLine :: Text.Text -> Text.Text
withoutRorLine n = maybe n (("The ROR" <>) . Text.dropWhile (`elem` ['0' .. '9'])) (Text.stripPrefix "The ROR at line " n)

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
      (label, map withoutRorLine (exitNotes two)) `shouldBe` (label, map withoutRorLine (exitNotes one))
  it "says it of a side exactly where that side ends in a breach on its own, with nothing more done" $
    for_ sides \ (other, acts) -> do
      beside <- run (program (permission "20" <> " ROR (" <> other <> ")") acts)
      alone <- run (program ("(" <> other <> ")") acts)
      (other, beside.value) `shouldBe` (other, "FULFILLED")
      (other, length (exitNotes beside)) `shouldBe` (other, if "BREACHED" `Text.isInfixOf` alone.value then 1 else 0)
  it "names every duty that was missed, and calls a duty the remedy only of the one it is the LEST of" $ do
    both <- run (program (permission "20" <> " ROR (" <> duty "5" <> " RAND (PARTY Tenant MUST compensate WITHIN 5))") [])
    exitNotes both `shouldSatisfy` \ case
      [n] -> "the duty of Landlord to repair by 5 (line 6), which was missed at 5, and the duty of Tenant to compensate by 5 (line 6), which was missed at 5," `Text.isInfixOf` n && not ("remedy" `Text.isInfixOf` n)
      _   -> False
    performed <- run (program (permission "20" <> " ROR (PARTY Landlord MUST repair WITHIN 3 LEST PARTY Tenant MUST compensate WITHIN 10 HENCE PARTY Tenant MUST terminate WITHIN 30)") ["PARTY Tenant DOES compensate AT 5"])
    exitNotes performed `shouldSatisfy` \ case
      [n] -> "the duty of Tenant to terminate by 35" `Text.isInfixOf` n && not (any (`Text.isInfixOf` n) ["remedy", "missed"])
      _   -> False
  it "names a duty that was missed inside a RAND, in one call" $ do
    o <- run (program (permission "20" <> " ROR (" <> duty "5" <> " RAND (PARTY Tenant MUST compensate WITHIN 30))") [])
    exitNotes o `shouldSatisfy` \ case
      [n] -> "the duty of Landlord to repair by 5 (line 6), which was missed at 5, fell away" `Text.isInfixOf` n
      _   -> False
  it "is silent where the kept ban or the lapsed permission was not what fulfilled the side" $ do
    afterBan <- run (program ("(PARTY Tenant SHANT repair WITHIN 5 HENCE PARTY Tenant MUST compensate WITHIN 5) ROR " <> duty "20") ["PARTY Tenant DOES compensate AT 7"])
    (afterBan.value, exitNotes afterBan) `shouldBe` ("FULFILLED", [])
    inRand <- run (program ("(" <> permission "5" <> " RAND (PARTY Tenant MUST compensate WITHIN 10)) ROR " <> duty "20") ["PARTY Tenant DOES compensate AT 8"])
    (inRand.value, exitNotes inRand) `shouldBe` ("FULFILLED", [])
  it "leaves nothing behind of the run that asks: no record, no note, no other answer" $ do
    -- alone, the other side would record that the repair was late, and an ROR in it would settle
    let whole next = "(" <> permission "20" <> " ROR (PARTY Landlord MUST repair WITHIN 25 LEST RECORD `late` IS 7 HENCE " <> next <> ")) RAND (PARTY Tenant MUST terminate WITHIN 90)"
        tenant = "PARTY Tenant MUST compensate WITHIN 9"
    plain <- run (program (whole tenant) [])
    nested <- run (program (whole ("((" <> permission "5" <> " ROR (" <> tenant <> ")) RAND (" <> tenant <> "))")) [])
    for_ [plain, nested] \ o -> do
      o.recorded `shouldBe` ""
      Text.unwords (Text.words o.value) `shouldSatisfy` ("which was at 90" `Text.isSuffixOf`)
    (length (exitNotes plain), length plain.notes, nested.notes) `shouldBe` (1, 1, [])
  it "puts back what it worked out under a name that the run uses later" $ do
    -- alone, the other side makes the commitment under a name; then the run makes it itself
    let other = "(PARTY Landlord MUST repair WITHIN 25 LEST RECORD `late` IS 7 HENCE PARTY Landlord MUST compensate WITHIN making)"
        whole = "(" <> permission "20" <> " ROR " <> other <> ") RAND (PARTY Landlord MUST terminate WITHIN 90 LEST RECORD `late` IS 1 HENCE PARTY Landlord MUST repair WITHIN making)"
          <> "\nGIVEN m IS A MAYBE NUMBER\nGIVETH A NUMBER\nrecorded m MEANS CONSIDER m\n  WHEN JUST n THEN n\n  WHEN NOTHING THEN 0"
          <> "\nGIVETH A NUMBER\nmaking MEANS COMMIT `made` IS 2"
    o <- run (program whole [])
    length (exitNotes o) `shouldBe` 1
    Text.unwords (Text.words o.value) `shouldSatisfy` ("which was at 92" `Text.isSuffixOf`)
    o.recorded `shouldSatisfy` \ r -> Text.count "late" r == 1 && Text.count "made" r == 1
  it "is silent in a file that reads the record anywhere, whoever's it is, and speaks where nothing reads it" $ do
    let recalled how = program (permission "5" <> " ROR " <> duty "20" <> "\nelsewhere MEANS " <> how) []
    for_ ["RECALL `flag`", "RECALL ALL `flag`", "RECALL OFFICIAL's `flag`", "RECALL Landlord's `flag`"] \ how -> do
      o <- run (recalled how)
      (how, o.value, exitNotes o) `shouldBe` (how, "FULFILLED", [])
    o <- run (recalled "7")
    length (exitNotes o) `shouldBe` 1
  it "is silent about a side that has an ROR of its own, open or still to begin, and speaks of that ROR" $ do
    let choice = "(PARTY Tenant MUST compensate WITHIN 10) ROR (PARTY Tenant MAY repair)"
    for_
      [ "(" <> duty "30" <> " RAND (" <> choice <> "))"
      , "(PARTY Landlord MUST repair WITHIN 8 LEST (" <> duty "30" <> " RAND (" <> choice <> ")))"
      , "(PARTY Landlord MUST repair WITHIN 25 LEST (" <> duty "30" <> " RAND (" <> choice <> ")))"
      , duty "5" <> " ROR (PARTY Tenant MUST compensate WITHIN 8)" ] \ other -> do
        o <- run (program (permission "20" <> " ROR " <> other) [])
        (other, o.value, exitNotes o) `shouldBe` (other, "FULFILLED", [])
    inner <- run (program (duty "5" <> " ROR (" <> permission "20" <> " ROR (PARTY Tenant MUST compensate WITHIN 8))") [])
    exitNotes inner `shouldSatisfy` \ case
      [n] -> "the duty of Tenant to compensate by 8" `Text.isInfixOf` n && not ("repair" `Text.isInfixOf` n)
      _   -> False
  it "says nothing of a side that never ends, and the run goes on" $ do
    o <- run (endless 1)
    (o.value, o.notes) `shouldBe` ("FULFILLED", [])
  it "says once that it has stopped looking, and the run goes on" $ do
    o <- run (endless 300)
    o.value `shouldBe` "FULFILLED"
    o.notes `shouldSatisfy` \ case
      [n] -> "More RORs were fulfilled by a side in which nobody acted, and L4 did not look" `Text.isPrefixOf` n
      _   -> False
  it "does not turn an answer into a stop where the caller has set a limit, and still says what it can" $ do
    -- run on alone without limit, these sides would allocate many times what is allowed here
    o <- runWith (\ c -> c {directiveMegabytes = Just 40}) (endless 250)
    o.value `shouldBe` "FULFILLED"
    said <- runWith (\ c -> c {directiveMegabytes = Just 40}) (program open [])
    length (exitNotes said) `shouldBe` 1
  it "needs no more memory than the same contract without the note" $ do
    let one lest = "GIVEN n IS A NUMBER\nGIVETH A DEONTIC Party Action\nmany MEANS IF n EQUALS 0 THEN FULFILLED ELSE ((PARTY Landlord MAY terminate WITHIN 1" <> lest <> ") ROR (PARTY Landlord MUST repair WITHIN 30)) RAND (many (n MINUS 1))"
        -- a limit on what the directive allocates, and one on the thread, which the service sets
        onDirective mb = pure \ c -> c {directiveMegabytes = Just mb}
        onThread mb = newIORef False >>= \ hit -> pure \ c -> c {allocationLimit = Just (MkAllocationLimit (fromIntegral mb * 1_048_576) hit)}
        answers limited lest mb = do
          change <- limited mb
          tried <- try (runWith change (program ("many 200\n" <> one lest) []))
          pure case tried of
            Left (_ :: AllocationLimitExceeded) -> (False, 0)
            Right o                             -> (o.value == "FULFILLED", length (exitNotes o))
        least limited lest mb = answers limited lest mb >>= \ (ok, _) -> if ok then pure mb else least limited lest (mb + 1)
    for_ [("directive" :: Text.Text, onDirective), ("thread", onThread)] \ (label, limited) -> do
      without <- least limited " LEST FULFILLED" (4 :: Int)
      with <- least limited "" 4
      (_, said) <- answers limited "" with
      (label, said) `shouldSatisfy` ((> 0) . snd)
      (label, with, without) `shouldSatisfy` \ (_, w, wo) -> w <= wo + 1
  it "asks nothing where the step log is taken, which reads no notes" $ do
    let steps src = case checkWithImports (vfsFromList []) src of
          Left errs -> fail ("typecheck failed: " <> show errs)
          Right r -> do
            cfg <- resolveEvalConfig (Just (UTCTime (fromGregorian 2026 1 1) (secondsToDiffTime 0))) apiDefaultPolicy
            (_, results) <- execEvalModuleWithDeonticLog cfg r.tcdEntityInfo emptyEnvironment r.tcdModule
            pure [ (fst res).notes | res <- results ]
    steps (program open []) `shouldReturn` [[]]
  it "makes no request to see how a side would end" $ do
    -- the variable is not read, so the end of the side is not known
    o <- run (program (permission "20" <> " ROR (PARTY Landlord MUST repair WITHIN 25 LEST IF ENV \"L4_ROR_EXIT_NOTE\" EQUALS \"x\" THEN FULFILLED ELSE BREACH)") [])
    (o.value, exitNotes o) `shouldBe` ("FULFILLED", [])
  it "is silent about a side that asks the norm log what became of a duty" $ do
    o <- run (program (permission "8" <> " ROR (PARTY Tenant MUST repair WITHIN 30 LEST (IF OUTSTANDING (PARTY Landlord MAY terminate) AS OF 3 THEN BREACH ELSE FULFILLED))") [])
    (o.value, exitNotes o) `shouldBe` ("FULFILLED", [])
  it "does not start what follows a term that the ROR is in" $ do
    -- after the term the tenant owes something, but that is no duty of the other side
    o <- run (program "EXPIRES ON 18 HENCE (PARTY Tenant MUST compensate WITHIN 9)\n    ((PARTY Landlord MAY terminate WITHIN 5) ROR (PARTY Landlord MUST repair WITHIN 30))" [])
    exitNotes o `shouldBe` []

-- | Other sides of an @ROR@ whose permission lapses at 20, with the acts of the trace: those
-- that end in a breach when nothing more is done, and those that do not.
sides :: [(Text.Text, [Text.Text])]
sides = map (, [])
  [ "PARTY Landlord MUST repair WITHIN 25"
  , "PARTY Landlord MUST repair WITHIN 25 LEST BREACH"
  , "PARTY Landlord MUST repair WITHIN 25 LEST FULFILLED"
  , "PARTY Landlord MUST repair WITHIN 5 LEST FULFILLED"
  , "PARTY Landlord MUST repair WITHIN 25 LEST PARTY Tenant MAY compensate WITHIN 5"
  , "PARTY Landlord MUST repair WITHIN 25 LEST PARTY Tenant SHANT compensate WITHIN 5"
  , "PARTY Landlord MUST repair WITHIN 25 LEST PARTY Tenant MUST compensate WITHIN 5"
  , "PARTY Landlord MUST repair WITHIN 5 LEST PARTY Tenant MUST compensate WITHIN 30 LEST FULFILLED"
  , "PARTY Landlord MUST repair WITHIN 5 LEST PARTY Tenant SHANT compensate WITHIN 30"
  , "PARTY Landlord MUST repair"
  , "PARTY Landlord MUST repair LEST BREACH"
  , "(PARTY Landlord MUST repair WITHIN 25 LEST FULFILLED) RAND (PARTY Tenant MUST compensate WITHIN 30)"
  , "(PARTY Landlord MUST repair WITHIN 25) ROR (PARTY Tenant MAY compensate WITHIN 30)"
  , "(PARTY Landlord MUST repair) RAND (PARTY Tenant MUST compensate WITHIN 30)"
  , "IF 1 EQUALS 2 THEN PARTY Landlord MUST repair WITHIN 25 ELSE FULFILLED"
  ] <>
  [ ("PARTY Landlord MUST repair WITHIN 5 LEST PARTY Tenant SHANT compensate WITHIN 30", ["PARTY Tenant DOES compensate AT 10"])
  , ("PARTY Landlord MUST repair WITHIN 5 LEST PARTY Tenant MUST compensate WITHIN 30 LEST FULFILLED", ["PARTY Tenant DOES terminate AT 10"])
  ]

-- | This many @ROR@s in step, each with a permission that lapses at 5 beside a duty that starts
-- again each time it is missed.
endless :: Int -> Text.Text
endless n = Text.unlines
  [ "DECLARE Party IS ONE OF Landlord, Tenant"
  , "DECLARE Act IS ONE OF terminate, repair"
  , "GIVETH A DEONTIC Party Act"
  , "again MEANS PARTY Landlord MUST repair WITHIN 9 LEST again"
  , "GIVEN n IS A NUMBER"
  , "GIVETH A DEONTIC Party Act"
  , "each n MEANS IF n EQUALS 0 THEN FULFILLED ELSE ((PARTY Landlord MAY terminate WITHIN 5) ROR again) RAND (each (n MINUS 1))"
  , "#TRACE each " <> Text.pack (show n) <> " AT 0 WITH"
  , "  (WAITUNTIL 6)"
  ]
